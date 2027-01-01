// Metal shaders for the screensaver's melt, compiled at runtime (no Xcode needed).
// A port of the melt playground's WebGL shaders. Differences:
//   - Metal's y axis points down, so "upstream" (above) is -y here.
//   - The simulation can run at a lower resolution than the screen; spots that have never
//     moved ("pristine") are drawn from the full-resolution screenshot, so text stays sharp
//     until it melts.

import Foundation

let meltShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; };

// One triangle that covers the whole target
vertex VOut melt_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

static inline uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
static inline float rnd(uint a, uint b) { return float(pcg(a ^ pcg(b))) * (1.0 / 4294967296.0); }
static inline float luma(float3 c) { return clamp(dot(c, float3(0.299, 0.587, 0.114)), 0.0, 1.0); }
static inline float vnoise(float x, uint seed) {
    float i = floor(x), f = x - i, s = f * f * (3.0 - 2.0 * f);
    return mix(rnd(uint(int(i)), seed), rnd(uint(int(i) + 1), seed), s);
}

struct StepU {
    float resX, resY, frame, dt, time, delay, buildUp, seed;
    float wfSpacing, wfCover, wfEdge, wfStagger, brightPow, dripVar;
    float gravity, maxSpeed, drag, wobble, smooth;
};

// state: rgb = premultiplied desktop paint colour (0 where fallen away), a = 1 - speed.
// extra: r = hole (1 where desktop has fallen away to reveal the live backdrop behind),
//        g = pristine (never moved: show the full-resolution screenshot).
struct StepOut {
    float4 state [[color(0)]];
    float4 extra [[color(1)]];
};

static inline float speedAt(texture2d<float> st, int2 q, int2 R) {
    return 1.0 - st.read(uint2(clamp(q, int2(0), R - 1))).a;
}

// Per-column values that stay fixed for a whole run, computed once (they only depend on x and
// the seed): r = waterfall strength, g = streak variation, b = start time.
fragment float4 melt_columns(VOut in [[stage_in]], constant StepU& u [[buffer(0)]]) {
    float x = floor(in.pos.x) + 0.5;
    uint sd = uint(u.seed);
    float n = 0.7 * vnoise(x / u.wfSpacing, 51u + sd) + 0.3 * vnoise(x / (u.wfSpacing * 0.37), 52u + sd);
    float th = mix(0.85, 0.15, u.wfCover);
    float wf = smoothstep(th - u.wfEdge, th + u.wfEdge, n);
    float colVar = mix(1.0, rnd(uint(x), 37u + sd), u.dripVar);
    float start = u.delay + vnoise(x / u.wfSpacing, 53u + sd) * u.wfStagger;
    return float4(wf, colVar, start, 1.0);
}

// Copies the screenshot into the simulation (2x2 average when the simulation is half size)
struct InitU { float simW, simH; };
fragment StepOut melt_init(VOut in [[stage_in]],
                           constant InitU& u [[buffer(0)]],
                           texture2d<float> orig [[texture(0)]]) {
    constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
    float3 c = orig.sample(lin, in.pos.xy / float2(u.simW, u.simH)).rgb;
    StepOut o;
    o.state = float4(c, 1.0);
    o.extra = float4(0.0, 1.0, 0.0, 1.0);
    return o;
}

// One melt step
fragment StepOut melt_step(VOut in [[stage_in]],
                           constant StepU& u [[buffer(0)]],
                           texture2d<float> st [[texture(0)]],
                           texture2d<float> ex [[texture(1)]],
                           texture2d<float> cols [[texture(2)]]) {
    constexpr sampler lin(coord::pixel, filter::linear, address::clamp_to_edge);
    int2 R = int2(int(u.resX), int(u.resY));
    int2 p = int2(in.pos.xy);
    uint frame = uint(u.frame), sd = uint(u.seed);
    float x = float(p.x) + 0.5;

    // Waterfalls: bands of neighbouring columns; placement changes with the seed (see melt_columns)
    float4 column = cols.read(uint2(uint(p.x), 0u));
    float wf = column.r, colVar = column.g, start = column.b;
    float lr = clamp((u.time - start) / u.buildUp, 0.0, 1.0);
    lr = lr * lr * (3.0 - 2.0 * lr);

    // Speed of the paint arriving here: the fastest of this pixel and the ones just above
    float own = speedAt(st, p, R);
    float s = own;
    for (int k = 1; k <= 8; k++) {
        if (float(k) > u.maxSpeed * u.dt + 1.0) break;
        s = max(s, speedAt(st, p - int2(0, k), R));
    }
    float vy = s * u.maxSpeed;
    float vx = 0.0;
    if (u.wobble > 0.0) {
        // The wobble's 60 px wavelength is in playground pixels (2240 tall), like every length
        float k = u.resY / 2240.0;
        vx = u.wobble * vy * 2.0 * (vnoise((float(R.y - 1 - p.y) + x * 0.37) / (60.0 * k) + u.time * 0.4, 61u + sd) - 0.5);
    }

    // Fetch from upstream: smooth (blended) or crisp (whole-pixel jumps)
    float2 src = in.pos.xy + float2(-vx, -vy) * u.dt;
    float4 smoothC = st.sample(lin, src);
    float3 c = smoothC.rgb;
    float hole = ex.sample(lin, src).r;
    if (u.smooth < 1.0) {
        float2 jitter = float2(rnd(uint(p.y) + 977u, frame * 2u + 1u), rnd(uint(p.x), frame * 2u + sd));
        int2 cp = clamp(int2(floor(src - 0.5 + jitter)), int2(0), R - 1);
        float4 crisp = st.read(uint2(cp));
        float crispHole = ex.read(uint2(cp)).r;
        c = mix(crisp.rgb, smoothC.rgb, u.smooth);
        hole = mix(crispHole, hole, u.smooth);
    }
    float sp = 1.0 - smoothC.a;
    float pristine = s > 0.0 ? 0.0 : ex.read(uint2(p)).g;

    // Tearing: this spot's paint is moving, but the paint it would pull down is much slower (or
    // past the top edge). Instead of stretching the slow paint, the screen tears open and falls
    // away, revealing the live TV static and suncatcher reflections behind it.
    if (own > 0.05) {
        int2 sq = clamp(int2(floor(src)), int2(0), R - 1);
        bool gap = src.y <= 0.0 || p.y <= 0
                || speedAt(st, sq, R) < 0.3 * own || speedAt(st, p - int2(0, 1), R) < 0.3 * own;
        if (gap) {
            c = float3(0.0);
            hole = 1.0;
            sp = max(sp, own);
        } else if (sq.y <= 0 || speedAt(st, sq - int2(0, 1), R) < 0.3 * own) {
            // just below a gap: take the source pixel whole, so no slow paint blends in
            c = st.read(uint2(sq)).rgb;
            hole = ex.read(uint2(sq)).r;
            sp = speedAt(st, sq, R);
        }
    }

    // Gravity pulls bright paint, and regions that have already torn open, inside waterfalls;
    // dim paint thickens and stops.
    float paintLuma = hole < 0.99 ? luma(c / max(1.0 - hole, 0.01)) : 0.0;
    float gate = wf * colVar * max(powr(paintLuma, u.brightPow), hole) * lr;
    sp += u.gravity / u.maxSpeed * gate * u.dt;
    sp -= u.drag * u.dt * sp * (1.0 - gate);
    sp = clamp(sp, 0.0, 1.0);

    // Store the speed dithered, so slow accelerations still add up in 8 bits
    uint id = uint(p.x) + uint(p.y) * 65521u;
    float q = floor(sp * 255.0 + rnd(id, frame * 5u + 3u)) / 255.0;
    StepOut o;
    o.state = float4(c, 1.0 - clamp(q, 0.0, 1.0));
    o.extra = float4(hole, pristine, 0.0, 1.0);
    return o;
}

struct ShowU {
    float outW, outH, t, ramp, hue, hueSpeed, hueScale, chroma, mark;
    float bhSpeed, bhSpread, bhSat, bhBright;
    float tvStatic, tvPixel, tvSpeed;
    float stTone, stContrast, stGrain, stCrackle, stCrackleSharp, stSparkle, stSparkleSpeed;
    float sunDensity, sunStrength, sunSize, sunSoft, sunElong, sunStar, sunStarSize, sunDrift, sunWhite;
};

static float3 spectrum(float h, constant ShowU& u) {
    float3 c = clamp(abs(fract(h + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    c = c * c * (3.0 - 2.0 * c);
    return mix(float3(luma(c)), c, u.bhSat) * u.bhBright;
}

static float3 prismLight(float h, constant ShowU& u) {
    float3 c = spectrum(h, u);
    float lift = clamp(0.55 - luma(c), 0.0, 0.55) * 0.55;
    c = clamp(c + lift, 0.0, 1.0);
    float wMix = clamp(u.sunWhite * 0.72, 0.0, 0.85);
    return mix(c, float3(1.0), wMix) * u.bhBright;
}

static inline float hash2(int2 cell, uint seed) {
    uint n = pcg(uint(cell.x) * 374761393u ^ pcg(uint(cell.y) * 668265263u ^ seed));
    return float(n) * (1.0 / 4294967296.0);
}

// 3x3 crystal suncatcher reflections: elongated diamond rainbow prism beams with white-hot focal stars
static void suncatcherPrisms(float2 p, float t, float baseCells, uint seed, float baseLen, float baseWid,
                             float hueDrift, constant ShowU& u,
                             thread float3& outRgb, thread float& outW, thread float& outStar) {
    outRgb = float3(0.0);
    outW = 0.0;
    outStar = 0.0;
    if (u.sunDensity <= 0.001 || (u.sunStrength <= 0.001 && u.sunStar <= 0.001)) return;
    float sz = max(u.sunSize, 0.15);
    float el = max(u.sunElong, 0.4);
    float lenRaw = baseLen * sqrt(sz) * sqrt(el);
    float widRaw = baseWid * sqrt(sz) / sqrt(el);
    float fit = max(1.0, max(lenRaw, widRaw) / 0.82);
    float cells = baseCells / (sqrt(sz) * fit);
    float lenS = lenRaw / fit;
    float widS = widRaw / fit;
    float softK = 3.0 / max(u.sunSoft, 0.2);
    float starK = 1.0 / max(u.sunStarSize, 0.2);
    float keepThresh = 1.0 - clamp(u.sunDensity, 0.0, 1.0);
    float td = t * u.sunDrift;
    float maxR = max(0.85, (lenS + widS) * (lenS + widS) * 2.2);

    float2 g = p * cells;
    int2 c0 = int2(floor(g));
    float2 f0 = g - float2(c0);
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 cell = c0 + int2(dx, dy);
            uint hA = pcg(uint(cell.x) * 374761393u ^ pcg(uint(cell.y) * 668265263u ^ seed));
            float exists = float(hA & 0xffffu) * (1.0 / 65536.0);
            if (exists <= keepThresh) continue;
            uint hB = pcg(hA ^ 0x9e3779b9u);
            uint hC = pcg(hB ^ 0x85ebca6bu);
            float ox = float(dx) + 0.15 + 0.70 * (float(hA >> 16u) * (1.0 / 65536.0));
            float oy = float(dy) + 0.15 + 0.70 * (float(hB & 0xffffu) * (1.0 / 65536.0));
            float ph = float(hB >> 16u) * (1.0 / 65536.0);
            float freq = 0.11 + 0.19 * (float(hC & 0xffffu) * (1.0 / 65536.0));
            float angJ = float(hC >> 16u) * (1.0 / 65536.0) - 0.5;
            float sw = fract(td * 0.048 + ph) * 6.2831853;
            ox += 0.08 * sin(sw);
            oy += 0.08 * cos(sw * 0.85);
            float2 d = f0 - float2(ox, oy);
            float dCore = dot(d, d);
            if (dCore > maxR) continue;

            float ang = 0.52 + angJ * 0.95 + 0.14 * sin(fract(td * 0.032 + ph) * 6.2831853);
            float ca = cos(ang), sa = sin(ang);
            float2 l = float2(d.x * ca + d.y * sa, -d.x * sa + d.y * ca);
            float phase = fract(td * freq + ph) * 6.2831853;
            float pulse = powr(max(0.0, 0.5 + 0.5 * sin(phase)), 3.2);
            if (pulse < 0.002) continue;

            float ex = l.x / max(lenS, 0.02);
            float ey = l.y / max(widS, 0.02);
            float dFacet = powr(abs(ex) + 1e-4, 2.2) + powr(abs(ey) + 1e-4, 1.8);
            float beam = exp(-dFacet * softK) * pulse;
            if (beam > 0.002) {
                float hPrism = 0.55 + ex * 0.55 + hueDrift + 0.15 * ph;
                float wingSat = clamp((0.55 - 0.35 * u.sunWhite) + 0.45 * abs(ex), 0.15, 1.0);
                float3 cPrism = mix(float3(1.0), prismLight(hPrism, u), wingSat);
                outRgb += cPrism * beam;
                outW += beam;
            }
            if (u.sunStar > 0.001) {
                float dS = dCore * starK * starK;
                float pinpoint = exp(-dS * 480.0);
                float rays = (exp(-abs(l.x) * 110.0 * starK - abs(l.y) * 14.0 * starK)
                            + exp(-abs(l.y) * 110.0 * starK - abs(l.x) * 14.0 * starK))
                           * 0.65 * exp(-dS * 38.0);
                outStar += clamp(pinpoint + rays, 0.0, 1.0) * powr(pulse, 1.5);
            }
        }
    }
}

// Live tiny-pixel TV static + sparkling frost grains + crystal suncatcher rainbow reflections (uv has y up).
static float3 behind(float2 uv, float t, constant ShowU& u) {
    float aspect = u.outW / max(u.outH, 1.0);
    float2 ap = float2(uv.x * aspect, uv.y);

    int2 g1 = int2(floor(ap * u.stGrain));
    int2 g2 = int2(floor(ap * (u.stGrain * 0.5)));

    uint s0 = 0u, s1 = 0u;
    float bf = 0.0;
    if (u.stCrackle > 0.001) {
        float tf = fmod(t * u.stCrackle, 65536.0);
        s0 = uint(floor(tf));
        s1 = (s0 + 1u) & 0xffffu;
        float edge = clamp(u.stCrackleSharp, 0.0, 1.0) * 0.48;
        bf = smoothstep(edge, 1.0 - edge, fract(tf));
    }
    float snowFine = mix(hash2(g1, 11u + s0 * 17u), hash2(g1, 11u + s1 * 17u), bf);
    float snowMed  = mix(hash2(g2, 23u + s0 * 31u), hash2(g2, 23u + s1 * 31u), bf);

    float w1 = 0.5 + 0.5 * sin(uv.x * 4.2 + uv.y * 2.9 - fmod(t * 0.55, 6.2831853)
             + 0.7 * sin(uv.y * 3.4 - uv.x * 2.1 + fmod(t * 0.28, 6.2831853)));
    float w2 = 0.5 + 0.5 * cos(uv.x * 3.0 - uv.y * 4.5 + fmod(t * 0.42, 6.2831853)
             + 0.6 * cos(uv.x * 2.7 + uv.y * 2.3 - fmod(t * 0.22, 6.2831853)));
    float shimmer = clamp(0.35 + 0.85 * w1 * w2, 0.0, 1.15);
    float hueField = fract(t * u.bhSpeed) + (uv.x * 0.55 + uv.y * 0.35) * u.bhSpread
                   + 0.12 * sin(uv.x * 3.0 - uv.y * 2.5 + fmod(t * 0.35, 6.2831853));

    float baseGrey = (u.stTone + u.stContrast * (0.65 * snowFine + 0.35 * snowMed)) * (0.95 + 0.05 * w1) * u.bhBright;
    float tvNoise = 0.5;
    if (u.tvStatic > 0.001) {
        float pxStep = max(1.0, floor(u.tvPixel + 0.5));
        int2 tvCell = int2(floor((uv * float2(u.outW, u.outH)) / pxStep));
        uint tvFrame = 0u;
        if (u.tvSpeed > 0.001) {
            tvFrame = uint(floor(fmod(t * u.tvSpeed, 65536.0)));
        }
        tvNoise = hash2(tvCell, 313u + tvFrame * 7919u);
        baseGrey = clamp(baseGrey + (tvNoise - 0.5) * u.tvStatic, 0.0, 1.0);
    }
    float3 col = float3(baseGrey * 0.988, baseGrey * 0.994, baseGrey);

    if (u.stSparkle > 0.001) {
        float n1 = hash2(g1, 41u);
        float n2 = hash2(g2, 59u);
        float ph1 = hash2(g1, 73u);
        float ph2 = hash2(g2, 89u);
        float hj1 = hash2(g1, 107u);
        float ts = t * u.stSparkleSpeed;
        float p1 = fract(ts * (0.14 + 0.22 * n1) + ph1) * 6.2831853;
        float p2 = fract(ts * (0.10 + 0.18 * n2) + ph2) * 6.2831853;
        float sp1 = powr(max(0.0, 0.5 + 0.5 * sin(p1)), 13.0) * step(0.62, n1);
        float sp2 = powr(max(0.0, 0.5 + 0.5 * sin(p2)), 11.0) * step(0.70, n2);
        float3 rb1 = prismLight(hueField + 0.18 * (hj1 - 0.5), u);
        float sAmt = u.stSparkle / 0.65;
        float m1 = clamp(sp1 * (0.45 + 0.80 * shimmer) * sAmt, 0.0, 0.95);
        float m2 = clamp(sp2 * (0.40 + 0.75 * shimmer) * sAmt, 0.0, 0.90);
        col = mix(col, rb1, m1 * 0.52) + m1 * 0.18;
        col = mix(col, rb1, m2 * 0.48) + m2 * 0.22;
    }

    float3 rgbM, rgbS;
    float wM, wS, starM, starS;
    float drift = fract(t * u.bhSpeed * 0.85);
    suncatcherPrisms(ap, t, 6.2, 101u, 0.58, 0.18, drift, u, rgbM, wM, starM);
    suncatcherPrisms(ap + float2(0.37, 0.23), t, 13.5, 209u, 0.52, 0.18, drift + 0.30, u, rgbS, wS, starS);

    float wSum = wM * 0.85 + wS * 0.75;
    if (wSum > 0.001 && u.sunStrength > 0.001) {
        float wTot = clamp(wSum, 0.0, 1.0);
        float3 prismAvg = (rgbM * 0.85 + rgbS * 0.75) / max(wSum, 1e-4);
        float fineMod = u.tvStatic > 0.001 ? (0.95 + 0.10 * tvNoise) : (0.94 + 0.10 * snowFine);
        float3 beamCol = clamp(prismAvg * fineMod + 0.08 * (0.5 + u.sunWhite), 0.0, 1.0);
        float str = clamp(wTot * u.sunStrength, 0.0, 1.0);
        col = mix(col, beamCol, str) + wTot * u.sunStrength * (0.06 + 0.12 * u.sunWhite);
    }

    col += clamp(starM * 0.95 + starS * 0.90, 0.0, 1.0) * u.sunStar;
    return clamp(col, 0.0, 1.0);
}

// The picture at uv: full-resolution screenshot where untouched, falling desktop paint over
// the live TV static and crystal suncatcher reflections where the melt has torn open.
static inline float3 colorAt(texture2d<float> st, texture2d<float> ex, texture2d<float> orig,
                             sampler s, float2 uv, constant ShowU& u) {
    float2 e = ex.sample(s, uv).rg;
    float hole = e.r, pr = e.g;
    if (pr >= 0.998) return orig.sample(s, uv).rgb;
    if (hole >= 0.998) return behind(float2(uv.x, 1.0 - uv.y), u.t, u);
    float3 m = st.sample(s, uv).rgb;
    if (pr > 0.002) {
        float occ = max(1.0 - hole, 1e-4);
        m += pr * (orig.sample(s, uv).rgb - m / occ);
    }
    if (hole > 0.002) {
        m += hole * behind(float2(uv.x, 1.0 - uv.y), u.t, u);
    }
    return m;
}

static float3 hueRotate(float3 c, float a) {
    const float3x3 toYIQ = float3x3(float3(0.299, 0.596, 0.211), float3(0.587, -0.274, -0.523),
                                    float3(0.114, -0.322, 0.312));
    const float3x3 toRGB = float3x3(float3(1.0, 1.0, 1.0), float3(0.956, -0.272, -1.106),
                                    float3(0.621, -0.647, 1.703));
    float3 y = toYIQ * c;
    float cs = cos(a), sn = sin(a);
    y.yz = float2x2(float2(cs, sn), float2(-sn, cs)) * y.yz;
    return toRGB * y;
}

// Shows the melt over the live backdrop (optional colour fringe and hue waves when non-zero)
fragment float4 melt_show(VOut in [[stage_in]],
                          constant ShowU& u [[buffer(0)]],
                          texture2d<float> st [[texture(0)]],
                          texture2d<float> ex [[texture(1)]],
                          texture2d<float> orig [[texture(2)]]) {
    constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
    float2 uv = in.pos.xy / float2(u.outW, u.outH);
    float dx = u.chroma * u.ramp / u.outW;
    float3 c;
    if (dx > 0.0) {
        c = float3(colorAt(st, ex, orig, lin, uv + float2(dx, 0.0), u).r,
                   colorAt(st, ex, orig, lin, uv, u).g,
                   colorAt(st, ex, orig, lin, uv - float2(dx, 0.0), u).b);
    } else {
        c = colorAt(st, ex, orig, lin, uv, u);
    }
    if (u.hue != 0.0) {
        float2 g = float2(uv.x, 1.0 - uv.y);
        float w = 0.5 + 0.5 * sin((g.y + g.x * 0.4) * u.hueScale * 6.2831853 + fmod(u.t * u.hueSpeed, 6.2831853));
        c = hueRotate(c, u.hue * u.ramp * w * w * 3.14159);
    }

    // A test aid, not used by the app: with mark >= 0 the frame carries a 3-bit code in two
    // 4 x 4 px patches near the bottom-left corner (the code's colour, then its opposite), so
    // that a screenshot of that corner can tell which renderer drew what is on the screen.
    if (u.mark >= 0.0) {
        float2 q = in.pos.xy;
        if (q.y >= u.outH - 8.0 && q.y < u.outH - 4.0 && q.x >= 4.0 && q.x < 12.0) {
            uint code = uint(u.mark);
            float3 bits = float3(float(code & 1u), float((code >> 1) & 1u), float((code >> 2) & 1u));
            c = q.x < 8.0 ? bits : 1.0 - bits;
        }
    }
    return float4(clamp(c, 0.0, 1.0), 1.0);
}
"""#

/// The same shaders with the sparkling static & suncatcher reflections walking round a list of
/// picked colours instead of the rainbow: the colours come to melt_show as buffer 1, ShowU.palN
/// says how many (1...8), and they are shown as they are (bhSat is not applied to them).
///
/// Made from the source above by swapping pieces, so that the rainbow's own source stays intact;
/// the screensaver uses this one only when colours have been picked, and goes back to the rainbow
/// if this one does not compile. nil if a piece is not found (the source above was changed without this).
let meltShaderSourcePicked: String? = {
    let pieces: [(old: String, new: String)] = [
        // 1. ShowU: how many picked colours
        ("    float sunDensity, sunStrength, sunSize, sunSoft, sunElong, sunStar, sunStarSize, sunDrift, sunWhite;\n};",
         "    float sunDensity, sunStrength, sunSize, sunSoft, sunElong, sunStar, sunStarSize, sunDrift, sunWhite;\n    float palN;\n};"),
        // 2. spectrum takes the list and walks round it
        ("static float3 spectrum(float h, constant ShowU& u) {\n"
            + "    float3 c = clamp(abs(fract(h + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);\n"
            + "    c = c * c * (3.0 - 2.0 * c);\n"
            + "    return mix(float3(luma(c)), c, u.bhSat) * u.bhBright;\n"
            + "}",
         "static float3 spectrum(float h, constant ShowU& u, constant float4* P) {\n"
            + "    float n = clamp(u.palN, 1.0, 8.0);\n"
            + "    float x = fract(h) * n;\n"
            + "    float i = min(floor(x), n - 1.0);\n"
            + "    int a = int(i);\n"
            + "    int b = (a + 1) % int(n);\n"
            + "    float f = x - i;\n"
            + "    f = f * f * (3.0 - 2.0 * f);\n"
            + "    return mix(P[a].rgb, P[b].rgb, f) * u.bhBright;\n"
            + "}"),
        // 3. prismLight forwards P to spectrum
        ("static float3 prismLight(float h, constant ShowU& u) {\n"
            + "    float3 c = spectrum(h, u);",
         "static float3 prismLight(float h, constant ShowU& u, constant float4* P) {\n"
            + "    float3 c = spectrum(h, u, P);"),
        // 4. suncatcherPrisms forwards P to prismLight
        ("static void suncatcherPrisms(float2 p, float t, float baseCells, uint seed, float baseLen, float baseWid,\n"
            + "                             float hueDrift, constant ShowU& u,\n"
            + "                             thread float3& outRgb, thread float& outW, thread float& outStar) {",
         "static void suncatcherPrisms(float2 p, float t, float baseCells, uint seed, float baseLen, float baseWid,\n"
            + "                             float hueDrift, constant ShowU& u, constant float4* P,\n"
            + "                             thread float3& outRgb, thread float& outW, thread float& outStar) {"),
        ("float3 cPrism = mix(float3(1.0), prismLight(hPrism, u), wingSat);",
         "float3 cPrism = mix(float3(1.0), prismLight(hPrism, u, P), wingSat);"),
        // 5. behind forwards P to prismLight and suncatcherPrisms
        ("static float3 behind(float2 uv, float t, constant ShowU& u) {",
         "static float3 behind(float2 uv, float t, constant ShowU& u, constant float4* P) {"),
        ("float3 rb1 = prismLight(hueField + 0.18 * (hj1 - 0.5), u);",
         "float3 rb1 = prismLight(hueField + 0.18 * (hj1 - 0.5), u, P);"),
        ("    suncatcherPrisms(ap, t, 6.2, 101u, 0.58, 0.18, drift, u, rgbM, wM, starM);\n"
            + "    suncatcherPrisms(ap + float2(0.37, 0.23), t, 13.5, 209u, 0.52, 0.18, drift + 0.30, u, rgbS, wS, starS);",
         "    suncatcherPrisms(ap, t, 6.2, 101u, 0.58, 0.18, drift, u, P, rgbM, wM, starM);\n"
            + "    suncatcherPrisms(ap + float2(0.37, 0.23), t, 13.5, 209u, 0.52, 0.18, drift + 0.30, u, P, rgbS, wS, starS);"),
        // 6. colorAt forwards P to behind
        ("static inline float3 colorAt(texture2d<float> st, texture2d<float> ex, texture2d<float> orig,\n"
            + "                             sampler s, float2 uv, constant ShowU& u) {\n"
            + "    float2 e = ex.sample(s, uv).rg;\n"
            + "    float hole = e.r, pr = e.g;\n"
            + "    if (pr >= 0.998) return orig.sample(s, uv).rgb;\n"
            + "    if (hole >= 0.998) return behind(float2(uv.x, 1.0 - uv.y), u.t, u);\n"
            + "    float3 m = st.sample(s, uv).rgb;\n"
            + "    if (pr > 0.002) {\n"
            + "        float occ = max(1.0 - hole, 1e-4);\n"
            + "        m += pr * (orig.sample(s, uv).rgb - m / occ);\n"
            + "    }\n"
            + "    if (hole > 0.002) {\n"
            + "        m += hole * behind(float2(uv.x, 1.0 - uv.y), u.t, u);\n"
            + "    }\n"
            + "    return m;\n"
            + "}",
         "static inline float3 colorAt(texture2d<float> st, texture2d<float> ex, texture2d<float> orig,\n"
            + "                             sampler s, float2 uv, constant ShowU& u, constant float4* P) {\n"
            + "    float2 e = ex.sample(s, uv).rg;\n"
            + "    float hole = e.r, pr = e.g;\n"
            + "    if (pr >= 0.998) return orig.sample(s, uv).rgb;\n"
            + "    if (hole >= 0.998) return behind(float2(uv.x, 1.0 - uv.y), u.t, u, P);\n"
            + "    float3 m = st.sample(s, uv).rgb;\n"
            + "    if (pr > 0.002) {\n"
            + "        float occ = max(1.0 - hole, 1e-4);\n"
            + "        m += pr * (orig.sample(s, uv).rgb - m / occ);\n"
            + "    }\n"
            + "    if (hole > 0.002) {\n"
            + "        m += hole * behind(float2(uv.x, 1.0 - uv.y), u.t, u, P);\n"
            + "    }\n"
            + "    return m;\n"
            + "}"),
        // 7. melt_show takes buffer 1 and forwards P to colorAt
        ("fragment float4 melt_show(VOut in [[stage_in]],\n"
            + "                          constant ShowU& u [[buffer(0)]],\n",
         "fragment float4 melt_show(VOut in [[stage_in]],\n"
            + "                          constant ShowU& u [[buffer(0)]],\n"
            + "                          constant float4* P [[buffer(1)]],\n"),
        ("    if (dx > 0.0) {\n"
            + "        c = float3(colorAt(st, ex, orig, lin, uv + float2(dx, 0.0), u).r,\n"
            + "                   colorAt(st, ex, orig, lin, uv, u).g,\n"
            + "                   colorAt(st, ex, orig, lin, uv - float2(dx, 0.0), u).b);\n"
            + "    } else {\n"
            + "        c = colorAt(st, ex, orig, lin, uv, u);\n"
            + "    }",
         "    if (dx > 0.0) {\n"
            + "        c = float3(colorAt(st, ex, orig, lin, uv + float2(dx, 0.0), u, P).r,\n"
            + "                   colorAt(st, ex, orig, lin, uv, u, P).g,\n"
            + "                   colorAt(st, ex, orig, lin, uv - float2(dx, 0.0), u, P).b);\n"
            + "    } else {\n"
            + "        c = colorAt(st, ex, orig, lin, uv, u, P);\n"
            + "    }"),
    ]
    var s = meltShaderSource
    for p in pieces {
        guard s.components(separatedBy: p.old).count == 2 else { return nil }      // there exactly once
        s = s.replacingOccurrences(of: p.old, with: p.new)
    }
    return s
}()
