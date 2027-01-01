// Metal shaders for the Boulder Opal wallpaper, compiled at runtime (no Xcode needed).
// The same maths as playground/boulder-opal.html.
//
// Performance design (zero per-frame procedural noise, zero thread-local array spills):
//   1. boulder_bake_stone runs ONCE per screen (and when style / pool / vein / seed change) at
//      full resolution into three 8-bit textures:
//        - base:  unscaled fixed-lit ironstone RGB + active flag (0 = plain static rock!)
//        - geo:   rockMask, opalDepth, bodyMixBase, hairlineOpal
//        - spark: micro-glitter normal/mask/hue (in opal) or matrix pinfire normal/gate/hue (in rock)
//   2. boulder_bake_fields runs ONCE at half resolution into three smooth bilinear textures:
//        - L1:    rolling broadflash lattice normal xy, rollMask, linear-encoded base hue sp1
//        - L2:    feathered parallax crystal normal xy, feather mask, linear-encoded base hue sp2
//        - nopal: gentle opal surface normal xy (for delicate glassy sheen)
//   3. boulder_show runs ONLY while the cursor moves (0% GPU at rest), using FP16 (half) math,
//      a constant-memory spectrum table, and multiply-chain specular exponents. Plain rock pixels
//      (~75% of the display) exit after a single texture read and one multiply.

let boulderOpalShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; };

vertex VOut boulder_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

struct BoulderU {
    float texW, texH, scale, ptScale;          // drawable pixels, backing scale, 1.5 / scale
    float seedX, seedY, geoMode, macroScale;
    float subScale, rockGrainAmp, milkyAmt, milkyRim;
    float poolBias, veinBoost, specMode, hueOffset;
    float hueSpan, rollAmp, featherAmp, glintAmp;
    float rockPinfire, polishOpal, lightX, lightY;    // light in screen pixels (top-left origin)
    float hoverSize, hoverBright, hoverShift, lightZ;
    float fireGain, polish, parallax, ambient;
    float hueShift, stoneLight, pinScale, milkyScale;
    float4 rockDark;
    float4 rockMid;
    float4 rockLight;
    float4 rockWarm;
    float4 potchDark;
    float4 potchMilky;
};

// Constant-memory diffraction spectrum tables (4 styles x 8 stops; zero register spill on AMD/Intel)
constant half3 kOpalSpec[32] = {
    // Mode 0: Lightning Ironstone
    half3(0.02h, 0.10h, 0.92h), half3(0.00h, 0.52h, 1.00h), half3(0.00h, 0.95h, 0.52h), half3(0.10h, 1.00h, 0.16h),
    half3(0.96h, 0.78h, 0.00h), half3(1.00h, 0.36h, 0.00h), half3(0.85h, 0.06h, 0.14h), half3(0.02h, 0.10h, 0.92h),
    // Mode 1: Breccia Blue-Emerald
    half3(0.04h, 0.12h, 0.96h), half3(0.02h, 0.36h, 1.00h), half3(0.00h, 0.84h, 0.88h), half3(0.00h, 0.98h, 0.38h),
    half3(0.32h, 1.00h, 0.10h), half3(1.00h, 0.62h, 0.00h), half3(1.00h, 0.28h, 0.02h), half3(0.04h, 0.12h, 0.96h),
    // Mode 2: Spiderweb Cobalt
    half3(0.04h, 0.08h, 0.85h), half3(0.03h, 0.22h, 1.00h), half3(0.02h, 0.52h, 1.00h), half3(0.00h, 0.92h, 0.74h),
    half3(0.00h, 1.00h, 0.36h), half3(1.00h, 0.52h, 0.00h), half3(0.18h, 0.08h, 0.92h), half3(0.04h, 0.08h, 0.85h),
    // Mode 3: Ochre Fire Matrix
    half3(0.05h, 0.16h, 1.00h), half3(0.00h, 0.84h, 0.96h), half3(0.00h, 0.98h, 0.34h), half3(1.00h, 0.74h, 0.00h),
    half3(1.00h, 0.30h, 0.00h), half3(1.00h, 0.04h, 0.36h), half3(0.46h, 0.08h, 0.98h), half3(0.05h, 0.16h, 1.00h)
};

static inline uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
static inline uint hash2i(int2 p, uint seed) {
    return pcg(uint(p.x) * 73856093u ^ pcg(uint(p.y) * 19349663u ^ seed));
}
static inline float u01(uint h) { return float(h & 0x00FFFFFFu) * (1.0 / 16777216.0); }

static float gnoise(float2 p, uint seed) {
    float2 i = floor(p), f = p - i;
    int2 z = int2(i);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a0 = u01(hash2i(z, seed)) * 6.2831853;
    float a1 = u01(hash2i(z + int2(1, 0), seed)) * 6.2831853;
    float a2 = u01(hash2i(z + int2(0, 1), seed)) * 6.2831853;
    float a3 = u01(hash2i(z + int2(1, 1), seed)) * 6.2831853;
    float v0 = dot(float2(cos(a0), sin(a0)), f);
    float v1 = dot(float2(cos(a1), sin(a1)), f - float2(1.0, 0.0));
    float v2 = dot(float2(cos(a2), sin(a2)), f - float2(0.0, 1.0));
    float v3 = dot(float2(cos(a3), sin(a3)), f - float2(1.0, 1.0));
    return mix(mix(v0, v1, u.x), mix(v2, v3, u.x), u.y);
}

static float vnoise(float2 p, uint seed) {
    float2 i = floor(p), f = p - i;
    int2 z = int2(i);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(u01(hash2i(z, seed)), u01(hash2i(z + int2(1, 0), seed)), u.x),
        mix(u01(hash2i(z + int2(0, 1), seed)), u01(hash2i(z + int2(1, 1), seed)), u.x),
        u.y
    );
}

static float fbm2(float2 p, uint seed) {
    float s = 0.5 * gnoise(p, seed);
    p = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6)) * p + float2(3.17, 1.91);
    return s + 0.25 * gnoise(p, seed + 1013u);
}

static float fbm3(float2 p, uint seed) {
    float s = 0.0, a = 0.5;
    float2x2 r = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6));
    for (int i = 0; i < 3; i++) {
        s += a * gnoise(p, seed + uint(i) * 1013u);
        p = r * p + float2(3.17, 1.91);
        a *= 0.5;
    }
    return s;
}

static float fbm4(float2 p, uint seed) {
    float s = 0.0, a = 0.5;
    float2x2 r = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6));
    for (int i = 0; i < 4; i++) {
        s += a * gnoise(p, seed + uint(i) * 1013u);
        p = r * p + float2(3.17, 1.91);
        a *= 0.5;
    }
    return s;
}

static float ridged3(float2 p, uint seed) {
    float s = 0.0, a = 0.55, w = 1.0;
    float2x2 r = float2x2(float2(1.65, 1.15), float2(-1.15, 1.65));
    for (int i = 0; i < 3; i++) {
        float n = clamp(1.0 - abs(gnoise(p, seed + uint(i) * 1319u) * 1.65), 0.0, 1.0);
        n = n * n * w;
        w = clamp(n * 1.8, 0.15, 1.0);
        s += a * n;
        p = r * p + float2(4.13, -2.71);
        a *= 0.5;
    }
    return s;
}

struct Voro { float edge; uint id; float2 cellPos; };

static Voro voronoiEdge(float2 p, float jitter, uint seed) {
    int2 ip = int2(floor(p));
    float2 fp = p - float2(ip);
    float md = 1e9;
    float2 mr = float2(0.0);
    int2 mg = int2(0);
    uint bid = 0u;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            uint h = hash2i(ip + int2(i, j), seed);
            float2 o = float2(0.5) + jitter * (float2(u01(h), u01(pcg(h))) - 0.5);
            float2 r = float2(float(i), float(j)) + o - fp;
            float d = dot(r, r);
            if (d < md) { md = d; mr = r; mg = int2(i, j); bid = h; }
        }
    }
    float edge = 1e9;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            int2 g = mg + int2(i, j);
            if (g.x == mg.x && g.y == mg.y) continue;
            uint h = hash2i(ip + g, seed);
            float2 o = float2(0.5) + jitter * (float2(u01(h), u01(pcg(h))) - 0.5);
            float2 r = float2(g) + o - fp;
            float2 diff = r - mr;
            float len = length(diff);
            if (len > 1e-5) edge = min(edge, dot(0.5 * (mr + r), diff) / len);
        }
    }
    return Voro{ edge, bid, -mr };
}

static inline half3 opalSpectrum(half t, int modeBase) {
    t = fract(t);
    half x = t * 7.0h;
    int i = clamp(int(floor(x)), 0, 6);
    half f = x - half(i);
    f = f * f * (3.0h - 2.0h * f);
    return mix(kOpalSpec[modeBase + i], kOpalSpec[modeBase + i + 1], f);
}

// MARK: Pass 1A — Full-res static stone & fracture geometry (runs ONCE)
struct StoneBakeOut {
    float4 base  [[color(0)]]; // rgb = unscaled fixed-lit rock, a = activeFlag (>0 if opal/vein/pinfire)
    float4 geo   [[color(1)]]; // r = rockMask, g = opalDepth, b = bodyMixBase, a = hairlineOpal
    float4 spark [[color(2)]]; // rg = packed normal xy, b = gate/mask, a = base hue
};

fragment StoneBakeOut boulder_bake_stone(VOut in [[stage_in]], constant BoulderU& u [[buffer(0)]]) {
    float2 pxGL = float2(in.pos.x, u.texH - in.pos.y);
    float2 p = pxGL * u.ptScale + float2(u.seedX, u.seedY);

    float wf1 = fbm4(p * 0.0020 + float2(2.3, -1.5), 101u);
    float wf2 = fbm4(p * 0.0020 + float2(-3.8, 5.1), 211u);

    float2 j1 = float2(fbm3(p * u.macroScale * 2.1 + float2(3.7, -2.1), 503u),
                       fbm3(p * u.macroScale * 2.1 + float2(-5.2, 4.8), 607u)) * 0.36;
    float2 c1 = float2(fbm3(p * u.macroScale * 9.0, 709u),
                       fbm3(p * u.macroScale * 9.0 + float2(11.3, -7.1), 811u)) * 0.07;
    Voro vM = voronoiEdge(p * u.macroScale + j1 + c1, 0.90, 1009u);

    float2 j2 = float2(fbm3(p * u.subScale * 2.2 + float2(-1.4, 6.3), 1103u),
                       fbm3(p * u.subScale * 2.2 + float2(8.9, -3.5), 1201u)) * 0.32;
    float2 c2 = float2(fbm2(p * u.subScale * 8.5 + float2(2.1, -4.4), 1307u),
                       fbm2(p * u.subScale * 8.5 + float2(-6.7, 3.2), 1409u)) * 0.07;
    Voro vS = voronoiEdge(p * u.subScale + j2 + c2, 0.92, 2003u);

    float rockSD = 1.0, hairline = 0.0, hairlineOpal = 0.0;
    float cellVar = u01(pcg(vM.id ^ 0x55AAu));
    float subVar  = u01(pcg(vS.id ^ 0xAA55u));

    // Only evaluate the fault/window FBM fields used by the active style
    if (u.geoMode < 0.5) {
        float f1 = abs(fbm4(float2(p.x * 0.88 + p.y * 0.45, -p.x * 0.38 + p.y * 0.92) * 0.0020 + 1.35 * float2(wf1, wf2), 307u));
        float f2 = abs(fbm4(float2(p.x * 0.48 - p.y * 0.85,  p.x * 0.85 + p.y * 0.50) * 0.0026 + float2(1.25 * wf2 + 6.2, -1.25 * wf1 - 2.4), 353u));
        float f3 = abs(fbm3(p * 0.0044 + float2(1.55 * wf1 - 4.1, -1.40 * wf2 + 3.3), 389u));
        float wv = (0.65 + 0.70 * (0.5 + fbm2(p * 0.0055, 719u))) * (1.0 + u.poolBias * 3.0);
        float d1 = f1 - 0.036 * wv, d2 = f2 - 0.024 * wv, d3 = f3 - 0.014 * wv;
        float crinkle = 0.008 * fbm3(p * 0.032, 733u);
        float veinSD = min(min(d1, d2 * 1.15), d3 * 1.45) + crinkle;
        float junc = 1.0 - smoothstep(0.02, 0.14, min(f1, f2));
        rockSD = min(veinSD * 1.8, vM.edge - 0.042 * junc * junc);
        float hGate = smoothstep(0.10, 0.60, fbm3(p * 0.007 + float2(1.1, -2.2), 2903u) + 0.52);
        float h1 = (1.0 - smoothstep(0.002, 0.015, vM.edge)) * hGate;
        float h2 = (1.0 - smoothstep(0.002, 0.013, vS.edge)) * (1.0 - smoothstep(0.02, 0.18, min(f1, f2)));
        hairline = max(h1, h2 * 0.90);
        hairlineOpal = hairline * (1.0 - smoothstep(0.01, 0.12, min(f1, f2))) * 0.85;
    } else if (u.geoMode < 1.5) {
        float bandF = abs(fbm3(float2(p.x * 0.72 + p.y * 0.68, -p.x * 0.65 + p.y * 0.75) * 0.0014 + 0.95 * float2(wf1, wf2), 409u));
        float brecciaZone = 1.0 - smoothstep(0.05, 0.32, bandF);
        float pool = smoothstep(0.56, 0.78, 0.5 + fbm3(p * 0.0022 + float2(wf1, -wf2), 457u));
        float flood = clamp(0.76 * brecciaZone + 0.55 * pool + u.poolBias, 0.0, 1.0);
        float oM = 0.006 + 0.105 * pow(flood, 1.45) * (0.60 + 0.80 * cellVar);
        float oS = 0.003 + 0.088 * pow(flood, 1.55) * (0.55 + 0.85 * subVar);
        rockSD = min(vM.edge - oM, (vS.edge - oS) * (u.macroScale / u.subScale) * 1.15);
        float eye = smoothstep(0.68, 0.88, pool * (0.4 + 0.6 * brecciaZone));
        rockSD -= eye * 0.22 * (subVar < 0.70 ? 1.0 : 0.0);
        hairline = (1.0 - smoothstep(0.002, 0.015, vS.edge)) * (1.0 - flood) * 0.75;
        hairlineOpal = hairline * 0.60;
    } else if (u.geoMode < 2.5) {
        float f1 = abs(fbm4(float2(p.x * 0.88 + p.y * 0.45, -p.x * 0.38 + p.y * 0.92) * 0.0020 + 1.35 * float2(wf1, wf2), 307u));
        float f2 = abs(fbm4(float2(p.x * 0.48 - p.y * 0.85,  p.x * 0.85 + p.y * 0.50) * 0.0026 + float2(1.25 * wf2 + 6.2, -1.25 * wf1 - 2.4), 353u));
        float f3 = abs(fbm3(p * 0.0044 + float2(1.55 * wf1 - 4.1, -1.40 * wf2 + 3.3), 389u));
        float bandF = abs(fbm3(float2(p.x * 0.72 + p.y * 0.68, -p.x * 0.65 + p.y * 0.75) * 0.0014 + 0.95 * float2(wf1, wf2), 409u));
        float brecciaZone = 1.0 - smoothstep(0.05, 0.32, bandF);
        float webCore = clamp(0.80 * (1.0 - smoothstep(0.04, 0.26, min(f1, f2))) + 0.50 * brecciaZone + u.poolBias, 0.0, 1.0);
        float oM = 0.003 + 0.082 * pow(webCore, 1.65);
        float oS = 0.002 + 0.072 * pow(webCore, 1.75) * (0.50 + 0.95 * subVar);
        rockSD = min(min(vM.edge - oM, (vS.edge - oS) * (u.macroScale / u.subScale) * 1.15), (f3 - 0.012 * webCore) * 1.4);
        float h1 = (1.0 - smoothstep(0.002, 0.015, vS.edge)) * smoothstep(0.12, 0.62, webCore);
        hairline = h1 * 0.95;
        hairlineOpal = h1 * 0.88;
    } else {
        float winN = 0.5 + fbm4(float2(p.x * 0.88 - p.y * 0.42, p.x * 0.42 + p.y * 0.88) * 0.0022 + 1.35 * float2(wf1, wf2), 419u);
        float jagg = 0.08 * fbm3(p * 0.024, 733u);
        float sdWin = ((0.61 - u.poolBias) - (winN + jagg)) * 0.85;
        float rimZ = smoothstep(0.45 - u.poolBias, 0.66 - u.poolBias, winN);
        float sdS = (vS.edge - (0.008 + 0.070 * rimZ * (0.5 + 0.8 * subVar))) * (u.macroScale / u.subScale) * 1.15;
        rockSD = min(sdWin, sdS);
        float hGate = smoothstep(0.08, 0.58, fbm3(p * 0.009, 2903u) + 0.54);
        hairline = max((1.0 - smoothstep(0.003, 0.020, vM.edge)) * hGate,
                       (1.0 - smoothstep(0.003, 0.017, vS.edge)) * hGate * 0.88);
        hairlineOpal = hairline * smoothstep(0.32 - u.poolBias * 0.5, 0.60 - u.poolBias * 0.5, winN) * 0.82;
    }
    hairlineOpal = clamp(hairlineOpal * u.veinBoost, 0.0, 1.0);

    float rockMask = smoothstep(-0.004, 0.007, rockSD);
    float opalDepth = clamp(-rockSD * 8.0, 0.0, 1.0);

    // Rock albedo + granular mineral grit + fixed studio stone lighting (pre-baked unscaled!)
    float grit1 = fbm3(p * 0.20 + float2(1.1, -2.3), 4001u);
    float grit2 = fbm2(p * 0.52 + float2(-3.2, 1.7), 4057u);
    float grain = u01(hash2i(int2(p), 4111u)) - 0.5;
    float mottle = 0.5 + 0.5 * fbm4(p * 0.0065 + float2(4.2, 1.9), 4211u);
    float clastTone = 0.5 * u01(pcg(vM.id)) + 0.5 * u01(pcg(vS.id));

    float3 rc = mix(u.rockDark.rgb, u.rockMid.rgb, clamp(0.25 + 0.75 * clastTone, 0.0, 1.0));
    rc = mix(rc, u.rockWarm.rgb, smoothstep(0.36, 0.80, mottle) * 0.78);
    rc = mix(rc, u.rockLight.rgb, smoothstep(0.12, 0.52, grit1 + 0.42 * grit2) * u.rockGrainAmp);
    float speck = (grain > 0.39 ? 0.12 : (grain < -0.39 ? -0.09 : 0.0)) * u.rockGrainAmp;
    rc += float3(speck, speck * 0.78, speck * 0.50);
    float edgeBevel = smoothstep(0.0, 0.032, rockSD);
    rc *= (0.58 + 0.42 * edgeBevel) * (1.0 - 0.84 * hairline * (1.0 - 0.55 * hairlineOpal));

    float rnx = (fbm2((p + float2(1.2, 0.0)) * 0.19, 4337u) - fbm2((p - float2(1.2, 0.0)) * 0.19, 4337u)) * 0.56 * u.rockGrainAmp;
    float rny = (fbm2((p + float2(0.0, 1.2)) * 0.19, 4337u) - fbm2((p - float2(0.0, 1.2)) * 0.19, 4337u)) * 0.56 * u.rockGrainAmp;
    float3 Nrock = normalize(float3(float2(rnx, rny) + vS.cellPos * 0.15 * (1.0 - edgeBevel), 1.0));
    float3 Lstone = normalize(float3(-0.28, 0.35, 0.89));
    float3 Hstone = normalize(Lstone + float3(0.0, 0.0, 1.0));
    float diffUnit = 0.34 + 0.66 * max(dot(Nrock, Lstone), 0.0);
    float sheenUnit = pow(max(dot(Nrock, Hstone), 0.0), 22.0) * 0.045 * (1.0 - 0.7 * hairline);
    float3 litRockUnit = clamp(rc * diffUnit + float3(sheenUnit, sheenUnit * 0.94, sheenUnit * 0.86), 0.0, 1.0);

    float bodyMixBase = 0.0;
    float4 sparkOut = float4(0.5, 0.5, 0.0, 0.0);
    float active = 0.0;

    if (rockMask < 0.992 || hairlineOpal > 0.008) {
        float cloud = 0.5 + 0.5 * fbm4(p * 0.012 + float2(2.2 * wf1, -2.0 * wf2), 5003u);
        float rimHug = (1.0 - smoothstep(0.0, 0.42, opalDepth)) * u.milkyRim;
        bodyMixBase = clamp(u.milkyAmt * (0.32 + 0.68 * cloud) + rimHug, 0.0, 0.88);
        float3 N3 = normalize(float3((vnoise(p * 0.23, 6401u) - 0.5) * 2.2,
                                     (vnoise(p * 0.23 + float2(19.3, -11.7), 6421u) - 0.5) * 2.2, 0.62));
        float spMask = smoothstep(0.62, 0.92, vnoise(p * 0.20 + float2(7.1, 3.9), 6449u));
        float spHue  = vnoise(p * 0.14, 6469u);
        sparkOut = float4(N3.xy * 0.5 + 0.5, spMask, spHue);
        active = 1.0;
    } else if (u.rockPinfire > 0.0) {
        float pGate = smoothstep(0.77, 0.93, vnoise(p * 0.13 + float2(3.1, -4.7), 7703u));
        if (pGate > 0.008) {
            float3 rn = normalize(float3((vnoise(p * 0.13, 7717u) - 0.5) * 2.0,
                                         (vnoise(p * 0.13 + float2(13.7, -8.2), 7727u) - 0.5) * 2.0, 0.70));
            float pHue = vnoise(p * 0.07, 7741u);
            sparkOut = float4(rn.xy * 0.5 + 0.5, pGate, pHue);
            active = 0.5;
        }
    }

    StoneBakeOut out;
    out.base  = float4(litRockUnit, active);
    out.geo   = float4(rockMask, opalDepth, bodyMixBase, hairlineOpal);
    out.spark = sparkOut;
    return out;
}

// MARK: Pass 1B — Half-res smooth opal Bragg crystal fields (runs ONCE)
struct FieldsBakeOut {
    float4 l1    [[color(0)]]; // rg = N1.xy, b = rollMask, a = linear-encoded sp1
    float4 l2    [[color(1)]]; // rg = N2.xy, b = feather,  a = linear-encoded sp2
    float2 nopal [[color(2)]]; // rg = Nopal.xy
};

fragment FieldsBakeOut boulder_bake_fields(VOut in [[stage_in]], constant BoulderU& u [[buffer(0)]]) {
    float2 pxFull = in.pos.xy * 2.0;
    float2 pxGL = float2(pxFull.x, u.texH - pxFull.y);
    float2 p = pxGL * u.ptScale + float2(u.seedX, u.seedY);

    float wx = fbm3(p * 0.0065 + float2(1.7, -2.3), 6001u);
    float wy = fbm3(p * 0.0065 + float2(-4.1, 3.5), 6011u);
    float2 w = float2(wx, wy);
    float3 N1 = normalize(float3(
        fbm3(p * 0.011 + 1.5 * w + float2(2.0, -1.0), 6101u) * 1.55,
        fbm3(p * 0.011 + 1.5 * float2(wy, -wx) + float2(-3.0, 4.0), 6113u) * 1.55,
        0.75
    ));
    float rollMask = smoothstep(0.22, 0.78, 0.5 + 0.5 * fbm3(p * 0.013 + 2.0 * w, 6121u));
    float sp1 = 0.5 + fbm3(p * 0.0075 + 1.8 * w, 6131u) * 1.35;

    float2 fw = float2(fbm2(p * 0.016 + float2(5.2, -2.9), 6203u),
                       fbm2(p * 0.016 + float2(-1.8, 6.1), 6217u));
    float3 N2 = normalize(float3(
        fbm3(p * 0.025 + 1.8 * fw, 6229u) * 1.95,
        fbm3(p * 0.025 + 1.8 * float2(-fw.y, fw.x) + float2(7.1, -3.3), 6247u) * 1.95,
        0.65
    ));
    float feather = smoothstep(0.32, 0.80, ridged3(p * 0.021 + 1.2 * fw, 6263u));
    float sp2 = 0.5 + fbm2(p * 0.013 + 1.3 * fw + float2(3.4, -4.1), 6277u) * 1.45;

    float onx = (fbm2((p + float2(2.0, 0.0)) * 0.045, 6311u) - fbm2((p - float2(2.0, 0.0)) * 0.045, 6311u)) * 0.16;
    float ony = (fbm2((p + float2(0.0, 2.0)) * 0.045, 6311u) - fbm2((p - float2(0.0, 2.0)) * 0.045, 6311u)) * 0.16;
    float3 Nopal = normalize(float3(onx, ony, 1.0));

    FieldsBakeOut out;
    out.l1    = float4(N1.xy * 0.5 + 0.5, rollMask, clamp((sp1 + 0.5) * 0.5, 0.0, 1.0));
    out.l2    = float4(N2.xy * 0.5 + 0.5, feather,  clamp((sp2 + 0.5) * 0.5, 0.0, 1.0));
    out.nopal = Nopal.xy * 0.5 + 0.5;
    return out;
}

static inline half3 unpackNormalH(half2 enc) {
    half2 xy = enc * 2.0h - 1.0h;
    return half3(xy, sqrt(max(1.0h - dot(xy, xy), 0.0h)));
}

static inline half pow8(half x)  { half x2 = x * x; half x4 = x2 * x2; return x4 * x4; }
static inline half pow11(half x) { half x2 = x * x; half x4 = x2 * x2; return x4 * x4 * x2 * x; }
static inline half pow15(half x) { half x2 = x * x; half x4 = x2 * x2; return x4 * x4 * x4 * x2 * x; }
static inline half pow26(half x) { half x2 = x * x; half x4 = x2 * x2; half x8 = x4 * x4; return x8 * x8 * x8 * x2; }
static inline half pow220(half x) {
    half x2 = x * x; half x4 = x2 * x2; half x8 = x4 * x4;
    half x16 = x8 * x8; half x28 = x16 * x8 * x4;
    half x56 = x28 * x28; half x112 = x56 * x56;
    return x112 * x112;   // x^224 — crisp specular without transcendental pow()
}

// MARK: Pass 2 — Zero-noise FP16 live cursor hover shader (1-tap early-out on plain rock!)
fragment half4 boulder_show(VOut in [[stage_in]],
                            constant BoulderU& u [[buffer(0)]],
                            texture2d<half> baseTex  [[texture(0)]],
                            texture2d<half> geoTex   [[texture(1)]],
                            texture2d<half> sparkTex [[texture(2)]],
                            texture2d<half> l1Tex    [[texture(3)]],
                            texture2d<half> l2Tex    [[texture(4)]],
                            texture2d<half> nopalTex [[texture(5)]]) {
    uint2 q = uint2(clamp(int2(in.pos.xy), int2(0), int2(int(u.texW) - 1, int(u.texH) - 1)));
    half4 base = baseTex.read(q);

    // Fast path 1: ~75% of screen pixels are plain static rock -> 1 read, 1 multiply, done!
    half3 litRock = base.rgb * half(u.stoneLight);
    if (base.a < 0.05h) {
        return half4(clamp(litRock, 0.0h, 1.0h), 1.0h);
    }

    // Cursor hover light geometry (float for screen coordinates, half for shading)
    float2 px = in.pos.xy;
    float2 deltaGL = float2(u.lightX - px.x, px.y - u.lightY);   // y-up vector from pixel to cursor
    float rNorm = length(deltaGL) / max(u.texW * u.hoverSize, 1.0);
    half hoverMask = half(exp(-2.2 * rNorm * rNorm));

    float lz = max(u.lightZ, 0.08) * (u.texW * u.ptScale * max(u.hoverSize * 1.4, 0.24));
    half3 Lsky = half3(-0.3396h, 0.3796h, 0.8591h);              // normalize(-0.34, 0.38, 0.86)
    half3 Lcur = half3(normalize(float3(deltaGL * u.ptScale + float2(18.0, -14.0), lz)));
    half3 Ldir = normalize(mix(Lsky, Lcur, hoverMask * half(u.hoverShift)));
    half3 H = normalize(Ldir + half3(0.0h, 0.0h, 1.0h));

    half baseLevel = 0.55h + 0.95h * half(u.ambient);
    half fireLevel = baseLevel * (1.0h + half(u.hoverBright) * hoverMask) * half(u.fireGain);
    int modeBase = clamp(int(u.specMode + 0.5), 0, 3) * 8;

    // Fast path 2: rock pixel with an embedded matrix pinfire spark (skip L1/L2/nopal!)
    if (base.a < 0.75h) {
        half pinStrength = half(u.rockPinfire * u.pinScale);
        if (pinStrength > 0.0h) {
            half4 sp = sparkTex.read(q);
            half3 rn = unpackNormalH(sp.rg);
            half al = max(dot(H, rn), 0.0h);
            half pf = pow15(al) * sp.b * fireLevel * 1.35h;
            litRock += opalSpectrum(sp.a + half(u.hueShift) + (1.0h - al) * 0.65h, modeBase) * (pf * pinStrength);
        }
        return half4(clamp(litRock, 0.0h, 1.0h), 1.0h);
    }

    // Full opal path: crystal pools & fiery crack veins (zero noise calls, constant spectrum table!)
    constexpr sampler lin(coord::normalized, address::clamp_to_edge, filter::linear);
    half4 geo = geoTex.read(q);
    half rockMask = geo.r, opalDepth = geo.g, hairlineOpal = geo.a;
    half bodyMix = clamp(geo.b * half(u.milkyScale), 0.0h, 0.92h);

    float2 invRes = float2(1.0 / u.texW, 1.0 / u.texH);
    float2 uv = px * invRes;

    // Layer 1: Rolling Broadflash Clouds
    half4 l1 = l1Tex.sample(lin, uv);
    half3 N1 = unpackNormalH(l1.rg);
    half align1 = max(dot(H, N1), 0.0h);
    half flash1 = pow8(align1) * (0.30h + 0.70h * l1.b);
    half sp1 = l1.a * 2.0h - 0.5h;
    half hue1 = half(u.hueOffset + u.hueShift) + sp1 * half(u.hueSpan) + (1.0h - dot(Ldir, N1)) * 0.90h;
    half3 colRoll = opalSpectrum(hue1, modeBase) * flash1;

    // Layer 2: Feathered Parallax Crystal Flames (hardware bilinear parallax sample)
    float2 par = -float2(Ldir.xy) * (u.parallax * (0.30 + 0.70 * float(opalDepth)));
    float2 uvPar = float2(px.x + par.x / u.ptScale, px.y - par.y / u.ptScale) * invRes;
    half4 l2 = l2Tex.sample(lin, uvPar);
    half3 N2 = unpackNormalH(l2.rg);
    half align2 = max(dot(H, N2), 0.0h);
    half flash2 = pow11(align2) * l2.b;
    half sp2 = l2.a * 2.0h - 0.5h;
    half hue2 = half(u.hueOffset + u.hueShift + 0.22) + sp2 * half(u.hueSpan * 1.15) + (1.0h - dot(Ldir, N2)) * 0.95h;
    half3 colFeather = opalSpectrum(hue2, modeBase) * flash2;

    // Layer 3: Micro-Glitter Sparkles
    half4 sp = sparkTex.read(q);
    half3 N3 = unpackNormalH(sp.rg);
    half align3 = max(dot(H, N3), 0.0h);
    half flash3 = pow26(align3) * sp.b;
    half hue3 = half(u.hueOffset + u.hueShift) + sp.a * 1.1h + (1.0h - align3) * 0.7h;
    half3 colGlint = opalSpectrum(hue3, modeBase) * flash3;

    half3 fire = (colRoll * half(u.rollAmp)
                + colFeather * (half(u.featherAmp) * (0.48h + 0.52h * opalDepth))
                + colGlint * half(u.glintAmp)) * fireLevel;
    half fMax = max(fire.r, max(fire.g, fire.b));
    if (fMax > 0.001h) fire *= (fMax / (1.0h + 0.78h * fMax)) / fMax;

    // Delicate glassy opal luster
    half3 Nopal = unpackNormalH(nopalTex.sample(lin, uv).rg);
    half specO = pow220(max(dot(Nopal, H), 0.0h)) * 0.20h * half(u.polishOpal * u.polish) * (0.15h + 0.85h * hoverMask);

    half bodyLift = 0.72h + 0.28h * half(u.ambient) + 0.22h * half(u.hoverBright) * hoverMask;
    half3 potchD = half3(u.potchDark.rgb);
    half3 opalBody = mix(potchD, half3(u.potchMilky.rgb), bodyMix)
                   * ((0.36h + 0.64h * smoothstep(0.0h, 0.22h, opalDepth)) * bodyLift);
    half fMag2 = max(fire.r, max(fire.g, fire.b));
    half3 litOpal = opalBody * (1.0h - 0.50h * clamp(fMag2, 0.0h, 1.0h)) + fire * 1.12h + half3(specO);

    if (hairlineOpal > 0.008h && rockMask > 0.1h) {
        litRock = mix(litRock, potchD * 1.2h + fire * 1.28h, clamp(hairlineOpal * 0.90h, 0.0h, 0.92h));
    }
    half3 col = mix(litOpal, litRock, rockMask);
    return half4(clamp(col, 0.0h, 1.0h), 1.0h);
}
"""#
