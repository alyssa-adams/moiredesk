// Metal shaders for the moiré wallpaper, compiled at runtime (no Xcode needed).
// The same maths as playground/index.html.
//
// Once per screen, moire_field stores each pixel's band value (the swirled noise x bands, a
// 32-bit float) and moire_color draws the still background from it. moire_overlay runs per frame
// on a square around the cursor and reads the same texture through the same bandAt(), so the
// expensive noise is never recomputed and the overlay matches the background exactly.
//
// Spin style: moire_spin_step adds each spot's extra turn near the cursor into a 32-bit texture
// (kept as a fraction of a cycle, so it never loses precision), and moire_spin_show redraws the
// whole screen every frame with the whole-screen turn plus that extra turn. With no turn at all
// it gives exactly moire_color's picture.
//
// Colour: the palette is blended in sRGB, OKLab or OKLCh, darkened halfway between colours
// (gap), then graded (mid-tones, contrast, brightness, saturation) as the very last step of
// every style, as in the playground.
//
// Not in the playground: palEdge, for colours picked in the Colours window. They are shown as
// picked (no grading), so the grading's strong contrast is not there to make flat bands of
// them; with palEdge each colour is flat instead, with a ramp that wide (in colour steps) to
// the next. It is one line, marked [palEdge]: MoireGPU leaves that line out if the source does
// not compile with it.

let moireShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; };

vertex VOut moire_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

struct MoireU {
    float originX, originY, scale, unit;      // screen's top-left in global points (y up); px per pt; pattern size
    float bands, warp, sat, palN;
    float palSmooth, palShift, phase, radius; // radius in pixels
    float soft, hover, cursorX, cursorY;      // cursor in screen pixels (top-left origin)
    float offX, offY, texW, texH;             // overlay's top-left in screen pixels; base texture size
    float shape, cWidth, reach, cSoft;        // 0 circle, 1 contours; bands; pixels; softness
    float edgeAA, pad0, pad1, pad2;           // smooth edge width for wide stripes (pixels)
    float style, lightI, lightX, lightY;      // 0 shift, 1 opal; light strength 0...1; light in screen pixels
    float oSize, oPlay, oSpread, oBump;       // light radius (pixels); play of colour; rings; relief
    float oHeight, oSheen, oShine, oContour;  // light height; sheen; sheen sharpness; follows the band
    float gradK, pad3, pad4, pad5;            // band slope per pixel -> field slope per pattern unit
    float blend, gap, contrast, bright;       // colour: blend mode 0/1/2; dark between colours; grading
    float gamma, spinG, palEdge, pad7;        // mid-tones; the whole-screen turn (cycles, 0...1); picked colours' edges
};

// One spin step: add amount * exp(-3 (d/size)²) cycles to each pixel of a rectangle
struct SpinStep {
    float x0, y0, cx, cy;                     // rectangle's top-left; cursor (screen pixels, top-left origin)
    float invSize, amount, w, h;              // 1 / size in pixels; cycles at the cursor; rectangle size
};

static inline uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
static inline float luma(float3 c) { return clamp(dot(c, float3(0.299, 0.587, 0.114)), 0.0, 1.0); }

static float2 grad(int2 z) {
    float a = float(pcg(uint(z.x) * 73856093u ^ pcg(uint(z.y) * 19349663u))) * (6.2831853 / 4294967296.0);
    return float2(cos(a), sin(a));
}
static float gnoise(float2 p) {
    float2 i = floor(p), f = p - i;
    int2 z = int2(i);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = dot(grad(z), f), b = dot(grad(z + int2(1, 0)), f - float2(1.0, 0.0));
    float c = dot(grad(z + int2(0, 1)), f - float2(0.0, 1.0)), d = dot(grad(z + int2(1, 1)), f - float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
static float fbm(float2 p) {
    float s = 0.0, a = 0.5;
    float2x2 r = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6));
    for (int i = 0; i < 4; i++) { s += a * gnoise(p); p = r * p + 3.1; a *= 0.5; }
    return s;
}
static float field(float2 p, float warp) {
    float2 q = float2(fbm(p), fbm(p + float2(5.2, 1.3)));
    return fbm(p + warp * q);
}

// OKLab (Björn Ottosson) to sRGB, for blending at even lightness or round the colour wheel
static float3 oklabToSrgb(float3 c) {
    float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
    float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
    float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
    l = l * l * l; m = m * m * m; s = s * s * s;
    float3 lin = clamp(float3( 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                              -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                              -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), 0.0, 1.0);
    return mix(lin * 12.92, 1.055 * pow(lin, float3(1.0 / 2.4)) - 0.055, step(float3(0.0031308), lin));
}

// Colour a into colour b: 0 = straight in sRGB (like a CSS gradient), 1 = in OKLab (even
// lightness), 2 = in OKLCh (keeps the colour, the short way round the wheel). L = OKLab palette.
static float3 blendPal(int a, int b, float f, constant MoireU& u, constant float4* P, constant float4* L) {
    if (u.blend < 0.5) return mix(P[a].rgb, P[b].rgb, f);
    float3 A = L[a].xyz, B = L[b].xyz;
    if (u.blend < 1.5) return oklabToSrgb(mix(A, B, f));
    float ca = length(A.yz), cb = length(B.yz);
    if (ca < 1e-4 && cb < 1e-4) return oklabToSrgb(mix(A, B, f));    // two greys: no hue to turn
    float ha = atan2(A.z, A.y), hb = atan2(B.z, B.y);
    if (ca < 1e-4) ha = hb;                    // grey/black/white has no hue: take the other's
    if (cb < 1e-4) hb = ha;
    float dh = hb - ha;
    dh -= 6.2831853 * floor((dh + 3.14159265) / 6.2831853);
    float h = ha + dh * f, c = mix(ca, cb, f);
    return oklabToSrgb(float3(mix(A.x, B.x, f), c * cos(h), c * sin(h)));
}

// Colour scheme: the band phase walks around a loop of up to 8 colours. w = width of a hard
// colour edge in palette steps (one pixel's worth; 0 = a hard pixel step). Not graded yet.
static float3 pal(float h, float w, constant MoireU& u, constant float4* P, constant float4* L) {
    float n = u.palN;
    float t = fract(h + u.palShift) * n;
    float i = floor(t), f = t - i, f0 = f;
    float hard = w > 1e-4 ? clamp((f - 0.5) / w + 0.5, 0.0, 1.0) : step(0.5, f);
    f = mix(hard, f, u.palSmooth);
    if (u.palEdge > 0.0) f = clamp((f0 - 0.5) / max(u.palEdge, w) + 0.5, 0.0, 1.0);   // [palEdge] flat colours, a ramp this wide between them
    int a = clamp(int(i), 0, int(n) - 1);
    int b = (a + 1) % int(n);
    float3 c = blendPal(a, b, f, u, P, L);
    float d = sin(3.14159265 * f0);
    return c * (1.0 - u.gap * d * d);          // darkest halfway between two colours
}

// The last step of every style: mid-tones, contrast round mid-grey, brightness, then saturation
static float3 grade(float3 c, constant MoireU& u) {
    c = pow(max(c, float3(0.0)), float3(1.0 / u.gamma));
    c = (c - 0.5) * u.contrast + 0.5 + u.bright;
    c = mix(float3(dot(c, float3(0.299, 0.587, 0.114))), c, u.sat);
    return clamp(c, 0.0, 1.0);
}

// Each pixel's band value: the swirled noise x bands (not wrapped; its whole part counts bands)
fragment float moire_field(VOut in [[stage_in]], constant MoireU& u [[buffer(0)]]) {
    float2 px = in.pos.xy;
    float2 pt = float2(u.originX + px.x / u.scale, u.originY - px.y / u.scale);
    return field(pt / u.unit, u.warp) * u.bands;
}

static inline int2 clampPx(int2 q, constant MoireU& u) {
    return clamp(q, int2(0), int2(int(u.texW) - 1, int(u.texH) - 1));
}

// Smooth-edge width at pixel q with band value v, from the neighbouring pixels: one pixel's worth
// of palette steps where stripes are wide, fading to 0 (hard pixels, the moiré) where they are fine.
static float edgeWidth(texture2d<float> t, int2 q, float v, constant MoireU& u) {
    if (u.edgeAA <= 0.0) return 0.0;
    int mx = int(u.texW) - 1, my = int(u.texH) - 1;
    float vx = t.read(uint2(q.x < mx ? q.x + 1 : q.x - 1, q.y)).r;
    float vy = t.read(uint2(q.x, q.y < my ? q.y + 1 : q.y - 1)).r;
    float g = length(float2(vx - v, vy - v)) * u.palN;       // palette steps per pixel
    return g * u.edgeAA * (1.0 - smoothstep(0.25, 0.5, g));
}

// The still background
fragment float4 moire_color(VOut in [[stage_in]],
                            constant MoireU& u [[buffer(0)]],
                            constant float4* P [[buffer(1)]],
                            constant float4* L [[buffer(2)]],
                            texture2d<float> band [[texture(0)]]) {
    int2 q = clampPx(int2(in.pos.xy), u);
    float v = band.read(uint2(q)).r;
    return float4(grade(pal(fract(v), edgeWidth(band, q, v, u), u, P, L), u), 1.0);
}

// Spin: the whole screen, every frame: the whole-screen turn plus each spot's own extra turn
fragment float4 moire_spin_show(VOut in [[stage_in]],
                                constant MoireU& u [[buffer(0)]],
                                constant float4* P [[buffer(1)]],
                                constant float4* L [[buffer(2)]],
                                texture2d<float> band [[texture(0)]],
                                texture2d<float> extra [[texture(1)]]) {
    int2 q = clampPx(int2(in.pos.xy), u);
    float v = band.read(uint2(q)).r;
    float e = extra.read(uint2(q)).r;
    return float4(grade(pal(fract(v) + u.spinG + e, edgeWidth(band, q, v, u), u, P, L), u), 1.0);
}

// Spin: add the extra turn near the cursor, in place, over a rectangle around it. Kept as a
// fraction of a cycle (only the fraction is ever seen), so it never loses precision.
kernel void moire_spin_step(texture2d<float, access::read_write> extra [[texture(0)]],
                            constant SpinStep& s [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (float(gid.x) >= s.w || float(gid.y) >= s.h) return;
    uint2 q = gid + uint2(uint(s.x0), uint(s.y0));
    if (q.x >= extra.get_width() || q.y >= extra.get_height()) return;
    float2 d = (float2(q) + 0.5 - float2(s.cx, s.cy)) * s.invSize;
    float e = extra.read(q).r + s.amount * exp(-3.0 * dot(d, d));
    extra.write(float4(e - floor(e), 0.0, 0.0, 0.0), q);
}

// Opal: the pattern read as a relief (its field is the height) lit by a light near the cursor.
// Each spot's colours shift with the angle between its slope and the light, so moving the cursor
// glides the colours, and a sheen follows the ridges. Nothing switches on or off at an edge: the
// light fades to nothing at its rim, where the result equals the background exactly.
static float4 opal(float2 px, int2 q, float v, texture2d<float> band, constant MoireU& u, constant float4* P, constant float4* L) {
    float2 lu = (float2(u.lightX, u.lightY) - px) / u.oSize;
    float r = length(lu);
    if (r >= 1.0 || u.lightI <= 0.0) return float4(0.0);
    float b = 1.0 - r * r, k = b * b * u.lightI;               // smooth fall-off, 0 at the rim
    if (u.oContour > 0.0) {
        float vc = band.read(uint2(clampPx(int2(floor(float2(u.cursorX, u.cursorY))), u))).r;
        float t = (v - vc) / u.cWidth;
        k *= mix(1.0, exp(-t * t), u.oContour);
    }
    int mx = int(u.texW) - 1, my = int(u.texH) - 1;
    float vl = band.read(uint2(max(q.x - 1, 0), q.y)).r, vr = band.read(uint2(min(q.x + 1, mx), q.y)).r;
    float vd = band.read(uint2(q.x, max(q.y - 1, 0))).r, vu = band.read(uint2(q.x, min(q.y + 1, my))).r;
    float2 g = float2(vr - vl, vu - vd) * (0.5 * u.gradK);      // slope of the field, per pattern unit
    float3 n = normalize(float3(-g * u.oBump, 1.0));
    float3 h = normalize(normalize(float3(lu, u.oHeight)) + float3(0.0, 0.0, 1.0));
    float c = max(dot(n, h), 0.0);
    float off = k * (u.oPlay * (1.0 - c) + u.oSpread * r);
    float sheen = k * u.oSheen * pow(c, u.oShine);
    float3 col = mix(pal(fract(v) + off, edgeWidth(band, q, v, u), u, P, L), float3(1.0), sheen);
    return float4(grade(col, u), 1.0);
}

// Premultiplied: the shifted colours where the cursor reaches, transparent elsewhere
fragment float4 moire_overlay(VOut in [[stage_in]],
                              constant MoireU& u [[buffer(0)]],
                              constant float4* P [[buffer(1)]],
                              constant float4* L [[buffer(2)]],
                              texture2d<float> band [[texture(0)]]) {
    float2 px = in.pos.xy + float2(u.offX, u.offY);
    float2 c = float2(u.cursorX, u.cursorY);
    float d = length(px - c);
    int2 q = clampPx(int2(floor(px)), u);
    float v = band.read(uint2(q)).r;
    if (u.style > 0.5) return opal(px, q, v, band, u, P, L);
    float near;
    if (u.shape < 0.5) {
        near = 1.0 - smoothstep(u.radius * (1.0 - u.soft), u.radius, d);
    } else {
        // The bands close to the cursor's own band: an ellipse in (distance, band difference),
        // so the area runs along the pattern's contours and narrows towards its far end
        if (d >= u.reach) return float4(0.0);
        float vc = band.read(uint2(clampPx(int2(floor(c)), u))).r;
        float e = length(float2(d / u.reach, (v - vc) / u.cWidth));
        near = 1.0 - smoothstep(1.0 - u.cSoft, 1.0, e);
    }
    near *= u.hover;
    if (near <= 0.0) return float4(0.0);
    return float4(grade(pal(fract(v) + u.phase, edgeWidth(band, q, v, u), u, P, L), u) * near, near);
}
"""#
