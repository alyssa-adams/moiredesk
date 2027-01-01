"""GLSL 330 Core shaders for the Melt screensaver.

Exact port of Sources/MeltShaders.swift (with OpenGL bottom-up coordinates):
  - MELT_INIT_FS:    copies full-res screenshot into simulation state + marks all pixels pristine
  - MELT_COLUMNS_FS: precomputes per-column waterfall strength, streakiness, start time
  - MELT_STEP_FS:    advances melt simulation (gravity, drag, wobble, tearing, dithered 8-bit speed)
  - MELT_SHOW_FS:    composites full-res untouched pixels, falling desktop paint, and live
                     tiny-pixel TV static + sparkling frost + sunlit suncatcher rainbow prisms
                     (supporting both default rainbow and 1..8 user-picked custom colours)
"""

_MELT_COMMON = """#version 330 core
uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
float rnd(uint a, uint b) { return float(pcg(a ^ pcg(b))) * (1.0 / 4294967296.0); }
float luma(vec3 c) { return clamp(dot(c, vec3(0.299, 0.587, 0.114)), 0.0, 1.0); }
float vnoise(float x, uint seed) {
    float i = floor(x), f = x - i, s = f * f * (3.0 - 2.0 * f);
    return mix(rnd(uint(int(i)), seed), rnd(uint(int(i) + 1), seed), s);
}
"""


MELT_INIT_FS = _MELT_COMMON + """
uniform sampler2D uOrig;
uniform vec2 uSimRes;
layout(location = 0) out vec4 oState;
layout(location = 1) out vec4 oExtra;

void main() {
    vec3 c = texture(uOrig, gl_FragCoord.xy / uSimRes).rgb;
    oState = vec4(c, 1.0);
    oExtra = vec4(0.0, 1.0, 0.0, 1.0);
}
"""


MELT_COLUMNS_FS = _MELT_COMMON + """
uniform float uSeed, uWfSpacing, uWfCover, uWfEdge, uWfStagger, uDelay, uDripVar;
out vec4 oCol;

void main() {
    float x = floor(gl_FragCoord.x) + 0.5;
    uint sd = uint(uSeed);
    float n = 0.7 * vnoise(x / uWfSpacing, 51u + sd) + 0.3 * vnoise(x / (uWfSpacing * 0.37), 52u + sd);
    float th = mix(0.85, 0.15, uWfCover);
    float wf = smoothstep(th - uWfEdge, th + uWfEdge, n);
    float colVar = mix(1.0, rnd(uint(x), 37u + sd), uDripVar);
    float start = uDelay + vnoise(x / uWfSpacing, 53u + sd) * uWfStagger;
    oCol = vec4(wf, colVar, start, 1.0);
}
"""


MELT_STEP_FS = _MELT_COMMON + """
uniform sampler2D uState, uExtra, uCols;
uniform vec2 uRes;
uniform float uFrame, uDt, uTime, uDelay, uBuildUp, uSeed;
uniform float uBrightPow, uGravity, uMaxSpeed, uDrag, uWobble, uSmooth;
layout(location = 0) out vec4 oState;
layout(location = 1) out vec4 oExtra;

float speedAt(ivec2 q, ivec2 R) {
    return 1.0 - texelFetch(uState, clamp(q, ivec2(0), R - ivec2(1)), 0).a;
}

void main() {
    ivec2 R = ivec2(uRes);
    ivec2 p = ivec2(gl_FragCoord.xy);
    uint frame = uint(uFrame), sd = uint(uSeed);
    float x = float(p.x) + 0.5;

    vec4 column = texelFetch(uCols, ivec2(clamp(p.x, 0, R.x - 1), 0), 0);
    float wf = column.r, colVar = column.g, start = column.b;
    float lr = clamp((uTime - start) / max(uBuildUp, 1e-4), 0.0, 1.0);
    lr = lr * lr * (3.0 - 2.0 * lr);

    // Upstream is +y in OpenGL (row 0 = bottom, row R.y-1 = top)
    float own = speedAt(p, R);
    float s = own;
    for (int k = 1; k <= 8; k++) {
        if (float(k) > uMaxSpeed * uDt + 1.0) break;
        s = max(s, speedAt(p + ivec2(0, k), R));
    }
    float vy = s * uMaxSpeed;
    float vx = 0.0;
    if (uWobble > 0.0) {
        float k = uRes.y / 2240.0;
        vx = uWobble * vy * 2.0 * (vnoise((float(p.y) + x * 0.37) / (60.0 * k) + uTime * 0.4, 61u + sd) - 0.5);
    }

    vec2 src = gl_FragCoord.xy + vec2(-vx, vy) * uDt;
    vec4 smoothC = texture(uState, src / uRes);
    vec3 c = smoothC.rgb;
    float hole = texture(uExtra, src / uRes).r;
    if (uSmooth < 1.0) {
        vec2 jitter = vec2(rnd(uint(p.y) + 977u, frame * 2u + 1u), rnd(uint(p.x), frame * 2u + sd));
        ivec2 cp = clamp(ivec2(floor(src - 0.5 + jitter)), ivec2(0), R - ivec2(1));
        vec4 crisp = texelFetch(uState, cp, 0);
        float crispHole = texelFetch(uExtra, cp, 0).r;
        c = mix(crisp.rgb, smoothC.rgb, uSmooth);
        hole = mix(crispHole, hole, uSmooth);
    }
    float sp = 1.0 - smoothC.a;
    float pristine = s > 0.0 ? 0.0 : texelFetch(uExtra, p, 0).g;

    // Only tear open the background static from the top edge of the screen;
    // mid-screen bright pixels over dark regions drip cleanly without spawning
    // static holes inside windows or text.
    if (own > 0.05) {
        ivec2 sq = clamp(ivec2(floor(src)), ivec2(0), R - ivec2(1));
        bool gap = src.y >= uRes.y || p.y >= R.y - 1;
        if (gap) {
            c = vec3(0.0);
            hole = 1.0;
            sp = max(sp, own);
        } else if (sq.y >= R.y - 1) {
            c = texelFetch(uState, sq, 0).rgb;
            hole = texelFetch(uExtra, sq, 0).r;
            sp = speedAt(sq, R);
        }
    }

    float paintLuma = hole < 0.99 ? luma(c / max(1.0 - hole, 0.01)) : 0.0;
    float gate = wf * colVar * max(pow(max(paintLuma, 0.0), uBrightPow), hole) * lr;
    sp += uGravity / max(uMaxSpeed, 1e-4) * gate * uDt;
    sp -= uDrag * uDt * sp * (1.0 - gate);
    sp = clamp(sp, 0.0, 1.0);

    uint id = uint(p.x) + uint(p.y) * 65521u;
    float q = floor(sp * 255.0 + rnd(id, frame * 5u + 3u)) / 255.0;
    oState = vec4(c, 1.0 - clamp(q, 0.0, 1.0));
    oExtra = vec4(hole, pristine, 0.0, 1.0);
}
"""


MELT_SHOW_FS = _MELT_COMMON + """
uniform sampler2D uState, uExtra, uOrig;
uniform vec2 uOutRes;
uniform float uT, uRamp, uHue, uHueSpeed, uHueScale, uChroma;
uniform float uBhSpeed, uBhSpread, uBhSat, uBhBright;
uniform float uTvStatic, uTvPixel, uTvSpeed;
uniform float uStTone, uStContrast, uStGrain, uStCrackle, uStCrackleSharp, uStSparkle, uStSparkleSpeed;
uniform float uSunDensity, uSunStrength, uSunSize, uSunSoft, uSunElong, uSunStar, uSunStarSize, uSunDrift, uSunWhite;
uniform float uPalN;
uniform vec4 uPal[8];
out vec4 o;

vec3 spectrum(float h) {
    if (uPalN > 0.5) {
        float n = clamp(uPalN, 1.0, 8.0);
        float x = fract(h) * n;
        float i = min(floor(x), n - 1.0);
        int a = int(i);
        int b = (a + 1) % int(n);
        float f = x - i;
        f = f * f * (3.0 - 2.0 * f);
        return mix(uPal[a].rgb, uPal[b].rgb, f) * uBhBright;
    }
    vec3 c = clamp(abs(fract(h + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    c = c * c * (3.0 - 2.0 * c);
    return mix(vec3(luma(c)), c, uBhSat) * uBhBright;
}

vec3 prismLight(float h) {
    vec3 c = spectrum(h);
    float lift = clamp(0.55 - luma(c), 0.0, 0.55) * 0.55;
    c = clamp(c + lift, 0.0, 1.0);
    float wMix = clamp(uSunWhite * 0.72, 0.0, 0.85);
    return mix(c, vec3(1.0), wMix) * uBhBright;
}

float hash2(ivec2 cell, uint seed) {
    uint n = pcg(uint(cell.x) * 374761393u ^ pcg(uint(cell.y) * 668265263u ^ seed));
    return float(n) * (1.0 / 4294967296.0);
}

void suncatcherPrisms(vec2 p, float t, float baseCells, uint seed, float baseLen, float baseWid,
                      float hueDrift, out vec3 outRgb, out float outW, out float outStar) {
    outRgb = vec3(0.0);
    outW = 0.0;
    outStar = 0.0;
    if (uSunDensity <= 0.001 || (uSunStrength <= 0.001 && uSunStar <= 0.001)) return;
    float sz = max(uSunSize, 0.15);
    float el = max(uSunElong, 0.4);
    float lenRaw = baseLen * sqrt(sz) * sqrt(el);
    float widRaw = baseWid * sqrt(sz) / sqrt(el);
    float fit = max(1.0, max(lenRaw, widRaw) / 0.82);
    float cells = baseCells / (sqrt(sz) * fit);
    float lenS = lenRaw / fit;
    float widS = widRaw / fit;
    float softK = 3.0 / max(uSunSoft, 0.2);
    float starK = 1.0 / max(uSunStarSize, 0.2);
    float keepThresh = 1.0 - clamp(uSunDensity, 0.0, 1.0);
    float td = t * uSunDrift;
    float maxR = max(0.85, (lenS + widS) * (lenS + widS) * 2.2);

    vec2 g = p * cells;
    ivec2 c0 = ivec2(floor(g));
    vec2 f0 = g - vec2(c0);
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            ivec2 cell = c0 + ivec2(dx, dy);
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
            vec2 d = f0 - vec2(ox, oy);
            float dCore = dot(d, d);
            if (dCore > maxR) continue;

            float ang = 0.52 + angJ * 0.95 + 0.14 * sin(fract(td * 0.032 + ph) * 6.2831853);
            float ca = cos(ang), sa = sin(ang);
            vec2 l = vec2(d.x * ca + d.y * sa, -d.x * sa + d.y * ca);
            float phase = fract(td * freq + ph) * 6.2831853;
            float pulse = pow(max(0.0, 0.5 + 0.5 * sin(phase)), 3.2);
            if (pulse < 0.002) continue;

            float ex = l.x / max(lenS, 0.02);
            float ey = l.y / max(widS, 0.02);
            float dFacet = pow(abs(ex) + 1e-4, 2.2) + pow(abs(ey) + 1e-4, 1.8);
            float beam = exp(-dFacet * softK) * pulse;
            if (beam > 0.002) {
                float hPrism = 0.55 + ex * 0.55 + hueDrift + 0.15 * ph;
                float wingSat = clamp((0.55 - 0.35 * uSunWhite) + 0.45 * abs(ex), 0.15, 1.0);
                vec3 cPrism = mix(vec3(1.0), prismLight(hPrism), wingSat);
                outRgb += cPrism * beam;
                outW += beam;
            }
            if (uSunStar > 0.001) {
                float dS = dCore * starK * starK;
                float pinpoint = exp(-dS * 480.0);
                float rays = (exp(-abs(l.x) * 110.0 * starK - abs(l.y) * 14.0 * starK)
                            + exp(-abs(l.y) * 110.0 * starK - abs(l.x) * 14.0 * starK))
                           * 0.65 * exp(-dS * 38.0);
                outStar += clamp(pinpoint + rays, 0.0, 1.0) * pow(pulse, 1.5);
            }
        }
    }
}

vec3 behind(vec2 uv, float t) {
    float aspect = uOutRes.x / max(uOutRes.y, 1.0);
    vec2 ap = vec2(uv.x * aspect, uv.y);

    ivec2 g1 = ivec2(floor(ap * uStGrain));
    ivec2 g2 = ivec2(floor(ap * (uStGrain * 0.5)));

    uint s0 = 0u, s1 = 0u;
    float bf = 0.0;
    if (uStCrackle > 0.001) {
        float tf = mod(t * uStCrackle, 65536.0);
        s0 = uint(floor(tf));
        s1 = (s0 + 1u) & 0xffffu;
        float edge = clamp(uStCrackleSharp, 0.0, 1.0) * 0.48;
        bf = smoothstep(edge, 1.0 - edge, fract(tf));
    }
    float snowFine = mix(hash2(g1, 11u + s0 * 17u), hash2(g1, 11u + s1 * 17u), bf);
    float snowMed  = mix(hash2(g2, 23u + s0 * 31u), hash2(g2, 23u + s1 * 31u), bf);

    float w1 = 0.5 + 0.5 * sin(uv.x * 4.2 + uv.y * 2.9 - mod(t * 0.55, 6.2831853)
             + 0.7 * sin(uv.y * 3.4 - uv.x * 2.1 + mod(t * 0.28, 6.2831853)));
    float w2 = 0.5 + 0.5 * cos(uv.x * 3.0 - uv.y * 4.5 + mod(t * 0.42, 6.2831853)
             + 0.6 * cos(uv.x * 2.7 + uv.y * 2.3 - mod(t * 0.22, 6.2831853)));
    float shimmer = clamp(0.35 + 0.85 * w1 * w2, 0.0, 1.15);
    float hueField = fract(t * uBhSpeed) + (uv.x * 0.55 + uv.y * 0.35) * uBhSpread
                   + 0.12 * sin(uv.x * 3.0 - uv.y * 2.5 + mod(t * 0.35, 6.2831853));

    float baseGrey = (uStTone + uStContrast * (0.65 * snowFine + 0.35 * snowMed)) * (0.95 + 0.05 * w1) * uBhBright;
    float tvNoise = 0.5;
    if (uTvStatic > 0.001) {
        float pxStep = max(1.0, floor(uTvPixel + 0.5));
        ivec2 tvCell = ivec2(floor((uv * uOutRes) / pxStep));
        uint tvFrame = 0u;
        if (uTvSpeed > 0.001) {
            tvFrame = uint(floor(mod(t * uTvSpeed, 65536.0)));
        }
        tvNoise = hash2(tvCell, 313u + tvFrame * 7919u);
        baseGrey = clamp(baseGrey + (tvNoise - 0.5) * uTvStatic, 0.0, 1.0);
    }
    vec3 col = vec3(baseGrey * 0.988, baseGrey * 0.994, baseGrey);

    if (uStSparkle > 0.001) {
        float n1 = hash2(g1, 41u);
        float n2 = hash2(g2, 59u);
        float ph1 = hash2(g1, 73u);
        float ph2 = hash2(g2, 89u);
        float hj1 = hash2(g1, 107u);
        float ts = t * uStSparkleSpeed;
        float p1 = fract(ts * (0.14 + 0.22 * n1) + ph1) * 6.2831853;
        float p2 = fract(ts * (0.10 + 0.18 * n2) + ph2) * 6.2831853;
        float sp1 = pow(max(0.0, 0.5 + 0.5 * sin(p1)), 13.0) * step(0.62, n1);
        float sp2 = pow(max(0.0, 0.5 + 0.5 * sin(p2)), 11.0) * step(0.70, n2);
        vec3 rb1 = prismLight(hueField + 0.18 * (hj1 - 0.5));
        float sAmt = uStSparkle / 0.65;
        float m1 = clamp(sp1 * (0.45 + 0.80 * shimmer) * sAmt, 0.0, 0.95);
        float m2 = clamp(sp2 * (0.40 + 0.75 * shimmer) * sAmt, 0.0, 0.90);
        col = mix(col, rb1, m1 * 0.52) + m1 * 0.18;
        col = mix(col, rb1, m2 * 0.48) + m2 * 0.22;
    }

    vec3 rgbM, rgbS;
    float wM, wS, starM, starS;
    float drift = fract(t * uBhSpeed * 0.85);
    suncatcherPrisms(ap, t, 6.2, 101u, 0.58, 0.18, drift, rgbM, wM, starM);
    suncatcherPrisms(ap + vec2(0.37, 0.23), t, 13.5, 209u, 0.52, 0.18, drift + 0.30, rgbS, wS, starS);

    float wSum = wM * 0.85 + wS * 0.75;
    if (wSum > 0.001 && uSunStrength > 0.001) {
        float wTot = clamp(wSum, 0.0, 1.0);
        vec3 prismAvg = (rgbM * 0.85 + rgbS * 0.75) / max(wSum, 1e-4);
        float fineMod = uTvStatic > 0.001 ? (0.95 + 0.10 * tvNoise) : (0.94 + 0.10 * snowFine);
        vec3 beamCol = clamp(prismAvg * fineMod + 0.08 * (0.5 + uSunWhite), 0.0, 1.0);
        float str = clamp(wTot * uSunStrength, 0.0, 1.0);
        col = mix(col, beamCol, str) + wTot * uSunStrength * (0.06 + 0.12 * uSunWhite);
    }

    col += clamp(starM * 0.95 + starS * 0.90, 0.0, 1.0) * uSunStar;
    return clamp(col, 0.0, 1.0);
}

vec3 colorAt(vec2 uv) {
    vec2 e = texture(uExtra, uv).rg;
    float hole = e.r, pr = e.g;
    if (pr >= 0.998) return texture(uOrig, uv).rgb;
    if (hole >= 0.998) return behind(uv, uT);
    vec3 m = texture(uState, uv).rgb;
    if (pr > 0.002) {
        float occ = max(1.0 - hole, 1e-4);
        m += pr * (texture(uOrig, uv).rgb - m / occ);
    }
    if (hole > 0.002) {
        m += hole * behind(uv, uT);
    }
    return m;
}

vec3 hueRotate(vec3 c, float a) {
    const mat3 toYIQ = mat3(0.299, 0.596, 0.211, 0.587, -0.274, -0.523, 0.114, -0.322, 0.312);
    const mat3 toRGB = mat3(1.0, 1.0, 1.0, 0.956, -0.272, -1.106, 0.621, -0.647, 1.703);
    vec3 y = toYIQ * c;
    float cs = cos(a), sn = sin(a);
    y.yz = mat2(cs, sn, -sn, cs) * y.yz;
    return toRGB * y;
}

void main() {
    vec2 uv = gl_FragCoord.xy / uOutRes;
    float dx = uChroma * uRamp / uOutRes.x;
    vec3 c;
    if (dx > 0.0) {
        c = vec3(colorAt(uv + vec2(dx, 0.0)).r,
                 colorAt(uv).g,
                 colorAt(uv - vec2(dx, 0.0)).b);
    } else {
        c = colorAt(uv);
    }
    if (uHue != 0.0) {
        float w = 0.5 + 0.5 * sin((uv.y + uv.x * 0.4) * uHueScale * 6.2831853 + mod(uT * uHueSpeed, 6.2831853));
        c = hueRotate(c, uHue * uRamp * w * w * 3.14159);
    }
    o = vec4(clamp(c, 0.0, 1.0), 1.0);
}
"""
