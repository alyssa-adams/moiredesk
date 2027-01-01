"""GLSL 330 Core shaders for the Boulder Opal wallpaper.

Exact port of Sources/BoulderOpalShaders.swift & playground/boulder-opal.html:
  1. BAKE_STONE_FS:  full-res static stone, fractures, fixed rock lighting, spark/pinfire map
  2. BAKE_FIELDS_FS: half-res smooth Bragg crystal orientation fields (L1, L2, Nopal)
  3. SHOW_FS:        zero-noise live cursor hover pass with 1-tap early-out on plain rock
"""

_NOISE_GLSL = """
uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
uint hash2i(ivec2 p, uint seed) {
    return pcg(uint(p.x) * 73856093u ^ pcg(uint(p.y) * 19349663u ^ seed));
}
float u01(uint h) { return float(h & 0x00FFFFFFu) * (1.0 / 16777216.0); }

float gnoise(vec2 p, uint seed) {
    vec2 i = floor(p), f = p - i;
    ivec2 z = ivec2(i);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a0 = u01(hash2i(z, seed)) * 6.2831853;
    float a1 = u01(hash2i(z + ivec2(1, 0), seed)) * 6.2831853;
    float a2 = u01(hash2i(z + ivec2(0, 1), seed)) * 6.2831853;
    float a3 = u01(hash2i(z + ivec2(1, 1), seed)) * 6.2831853;
    float v0 = dot(vec2(cos(a0), sin(a0)), f);
    float v1 = dot(vec2(cos(a1), sin(a1)), f - vec2(1.0, 0.0));
    float v2 = dot(vec2(cos(a2), sin(a2)), f - vec2(0.0, 1.0));
    float v3 = dot(vec2(cos(a3), sin(a3)), f - vec2(1.0, 1.0));
    return mix(mix(v0, v1, u.x), mix(v2, v3, u.x), u.y);
}

float vnoise(vec2 p, uint seed) {
    vec2 i = floor(p), f = p - i;
    ivec2 z = ivec2(i);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(u01(hash2i(z, seed)), u01(hash2i(z + ivec2(1, 0), seed)), u.x),
        mix(u01(hash2i(z + ivec2(0, 1), seed)), u01(hash2i(z + ivec2(1, 1), seed)), u.x),
        u.y
    );
}

float fbm2(vec2 p, uint seed) {
    float s = 0.5 * gnoise(p, seed);
    p = mat2(1.6, 1.2, -1.2, 1.6) * p + vec2(3.17, 1.91);
    return s + 0.25 * gnoise(p, seed + 1013u);
}

float fbm3(vec2 p, uint seed) {
    float s = 0.0, a = 0.5;
    mat2 r = mat2(1.6, 1.2, -1.2, 1.6);
    for (int i = 0; i < 3; i++) {
        s += a * gnoise(p, seed + uint(i) * 1013u);
        p = r * p + vec2(3.17, 1.91);
        a *= 0.5;
    }
    return s;
}

float fbm4(vec2 p, uint seed) {
    float s = 0.0, a = 0.5;
    mat2 r = mat2(1.6, 1.2, -1.2, 1.6);
    for (int i = 0; i < 4; i++) {
        s += a * gnoise(p, seed + uint(i) * 1013u);
        p = r * p + vec2(3.17, 1.91);
        a *= 0.5;
    }
    return s;
}

float ridged3(vec2 p, uint seed) {
    float s = 0.0, a = 0.55, w = 1.0;
    mat2 r = mat2(1.65, 1.15, -1.15, 1.65);
    for (int i = 0; i < 3; i++) {
        float n = clamp(1.0 - abs(gnoise(p, seed + uint(i) * 1319u) * 1.65), 0.0, 1.0);
        n = n * n * w;
        w = clamp(n * 1.8, 0.15, 1.0);
        s += a * n;
        p = r * p + vec2(4.13, -2.71);
        a *= 0.5;
    }
    return s;
}
"""


BAKE_STONE_FS = f"""#version 330 core
{_NOISE_GLSL}
uniform vec2 uSeed;
uniform float uPtScale, uGeoMode, uMacroScale, uSubScale, uRockGrainAmp;
uniform float uMilkyAmt, uMilkyRim, uPoolBias, uVeinBoost, uRockPinfire;
uniform vec3 uRockDark, uRockMid, uRockLight, uRockWarm;

layout(location = 0) out vec4 oBase;
layout(location = 1) out vec4 oGeo;
layout(location = 2) out vec4 oSpark;

struct Voro {{ float edge; uint id; vec2 cellPos; }};

Voro voronoiEdge(vec2 p, float jitter, uint seed) {{
    ivec2 ip = ivec2(floor(p));
    vec2 fp = p - vec2(ip);
    float md = 1e9;
    vec2 mr = vec2(0.0);
    ivec2 mg = ivec2(0);
    uint bid = 0u;
    for (int j = -1; j <= 1; j++) {{
        for (int i = -1; i <= 1; i++) {{
            uint h = hash2i(ip + ivec2(i, j), seed);
            vec2 o = vec2(0.5) + jitter * (vec2(u01(h), u01(pcg(h))) - 0.5);
            vec2 r = vec2(float(i), float(j)) + o - fp;
            float d = dot(r, r);
            if (d < md) {{ md = d; mr = r; mg = ivec2(i, j); bid = h; }}
        }}
    }}
    float edge = 1e9;
    for (int j = -1; j <= 1; j++) {{
        for (int i = -1; i <= 1; i++) {{
            ivec2 g = mg + ivec2(i, j);
            if (g == mg) continue;
            uint h = hash2i(ip + g, seed);
            vec2 o = vec2(0.5) + jitter * (vec2(u01(h), u01(pcg(h))) - 0.5);
            vec2 r = vec2(g) + o - fp;
            vec2 diff = r - mr;
            float len = length(diff);
            if (len > 1e-5) edge = min(edge, dot(0.5 * (mr + r), diff) / len);
        }}
    }}
    return Voro(edge, bid, -mr);
}}

void main() {{
    vec2 p = gl_FragCoord.xy * uPtScale + uSeed;

    float wf1 = fbm4(p * 0.0020 + vec2(2.3, -1.5), 101u);
    float wf2 = fbm4(p * 0.0020 + vec2(-3.8, 5.1), 211u);

    vec2 j1 = vec2(fbm3(p * uMacroScale * 2.1 + vec2(3.7, -2.1), 503u),
                   fbm3(p * uMacroScale * 2.1 + vec2(-5.2, 4.8), 607u)) * 0.36;
    vec2 c1 = vec2(fbm3(p * uMacroScale * 9.0, 709u),
                   fbm3(p * uMacroScale * 9.0 + vec2(11.3, -7.1), 811u)) * 0.07;
    Voro vM = voronoiEdge(p * uMacroScale + j1 + c1, 0.90, 1009u);

    vec2 j2 = vec2(fbm3(p * uSubScale * 2.2 + vec2(-1.4, 6.3), 1103u),
                   fbm3(p * uSubScale * 2.2 + vec2(8.9, -3.5), 1201u)) * 0.32;
    vec2 c2 = vec2(fbm2(p * uSubScale * 8.5 + vec2(2.1, -4.4), 1307u),
                   fbm2(p * uSubScale * 8.5 + vec2(-6.7, 3.2), 1409u)) * 0.07;
    Voro vS = voronoiEdge(p * uSubScale + j2 + c2, 0.92, 2003u);

    float rockSD = 1.0, hairline = 0.0, hairlineOpal = 0.0;
    float cellVar = u01(pcg(vM.id ^ 0x55AAu));
    float subVar  = u01(pcg(vS.id ^ 0xAA55u));

    if (uGeoMode < 0.5) {{
        float f1 = abs(fbm4(vec2(p.x * 0.88 + p.y * 0.45, -p.x * 0.38 + p.y * 0.92) * 0.0020 + 1.35 * vec2(wf1, wf2), 307u));
        float f2 = abs(fbm4(vec2(p.x * 0.48 - p.y * 0.85,  p.x * 0.85 + p.y * 0.50) * 0.0026 + vec2(1.25 * wf2 + 6.2, -1.25 * wf1 - 2.4), 353u));
        float f3 = abs(fbm3(p * 0.0044 + vec2(1.55 * wf1 - 4.1, -1.40 * wf2 + 3.3), 389u));
        float wv = (0.65 + 0.70 * (0.5 + fbm2(p * 0.0055, 719u))) * (1.0 + uPoolBias * 3.0);
        float d1 = f1 - 0.036 * wv, d2 = f2 - 0.024 * wv, d3 = f3 - 0.014 * wv;
        float crinkle = 0.008 * fbm3(p * 0.032, 733u);
        float veinSD = min(min(d1, d2 * 1.15), d3 * 1.45) + crinkle;
        float junc = 1.0 - smoothstep(0.02, 0.14, min(f1, f2));
        rockSD = min(veinSD * 1.8, vM.edge - 0.042 * junc * junc);
        float hGate = smoothstep(0.10, 0.60, fbm3(p * 0.007 + vec2(1.1, -2.2), 2903u) + 0.52);
        float h1 = (1.0 - smoothstep(0.002, 0.015, vM.edge)) * hGate;
        float h2 = (1.0 - smoothstep(0.002, 0.013, vS.edge)) * (1.0 - smoothstep(0.02, 0.18, min(f1, f2)));
        hairline = max(h1, h2 * 0.90);
        hairlineOpal = hairline * (1.0 - smoothstep(0.01, 0.12, min(f1, f2))) * 0.85;
    }} else if (uGeoMode < 1.5) {{
        float bandF = abs(fbm3(vec2(p.x * 0.72 + p.y * 0.68, -p.x * 0.65 + p.y * 0.75) * 0.0014 + 0.95 * vec2(wf1, wf2), 409u));
        float brecciaZone = 1.0 - smoothstep(0.05, 0.32, bandF);
        float pool = smoothstep(0.56, 0.78, 0.5 + fbm3(p * 0.0022 + vec2(wf1, -wf2), 457u));
        float flood = clamp(0.76 * brecciaZone + 0.55 * pool + uPoolBias, 0.0, 1.0);
        float oM = 0.006 + 0.105 * pow(flood, 1.45) * (0.60 + 0.80 * cellVar);
        float oS = 0.003 + 0.088 * pow(flood, 1.55) * (0.55 + 0.85 * subVar);
        rockSD = min(vM.edge - oM, (vS.edge - oS) * (uMacroScale / uSubScale) * 1.15);
        float eye = smoothstep(0.68, 0.88, pool * (0.4 + 0.6 * brecciaZone));
        rockSD -= eye * 0.22 * (subVar < 0.70 ? 1.0 : 0.0);
        hairline = (1.0 - smoothstep(0.002, 0.015, vS.edge)) * (1.0 - flood) * 0.75;
        hairlineOpal = hairline * 0.60;
    }} else if (uGeoMode < 2.5) {{
        float f1 = abs(fbm4(vec2(p.x * 0.88 + p.y * 0.45, -p.x * 0.38 + p.y * 0.92) * 0.0020 + 1.35 * vec2(wf1, wf2), 307u));
        float f2 = abs(fbm4(vec2(p.x * 0.48 - p.y * 0.85,  p.x * 0.85 + p.y * 0.50) * 0.0026 + vec2(1.25 * wf2 + 6.2, -1.25 * wf1 - 2.4), 353u));
        float f3 = abs(fbm3(p * 0.0044 + vec2(1.55 * wf1 - 4.1, -1.40 * wf2 + 3.3), 389u));
        float bandF = abs(fbm3(vec2(p.x * 0.72 + p.y * 0.68, -p.x * 0.65 + p.y * 0.75) * 0.0014 + 0.95 * vec2(wf1, wf2), 409u));
        float brecciaZone = 1.0 - smoothstep(0.05, 0.32, bandF);
        float webCore = clamp(0.80 * (1.0 - smoothstep(0.04, 0.26, min(f1, f2))) + 0.50 * brecciaZone + uPoolBias, 0.0, 1.0);
        float oM = 0.003 + 0.082 * pow(webCore, 1.65);
        float oS = 0.002 + 0.072 * pow(webCore, 1.75) * (0.50 + 0.95 * subVar);
        rockSD = min(min(vM.edge - oM, (vS.edge - oS) * (uMacroScale / uSubScale) * 1.15), (f3 - 0.012 * webCore) * 1.4);
        float h1 = (1.0 - smoothstep(0.002, 0.015, vS.edge)) * smoothstep(0.12, 0.62, webCore);
        hairline = h1 * 0.95;
        hairlineOpal = h1 * 0.88;
    }} else {{
        float winN = 0.5 + fbm4(vec2(p.x * 0.88 - p.y * 0.42, p.x * 0.42 + p.y * 0.88) * 0.0022 + 1.35 * vec2(wf1, wf2), 419u);
        float jagg = 0.08 * fbm3(p * 0.024, 733u);
        float sdWin = ((0.61 - uPoolBias) - (winN + jagg)) * 0.85;
        float rimZ = smoothstep(0.45 - uPoolBias, 0.66 - uPoolBias, winN);
        float sdS = (vS.edge - (0.008 + 0.070 * rimZ * (0.5 + 0.8 * subVar))) * (uMacroScale / uSubScale) * 1.15;
        rockSD = min(sdWin, sdS);
        float hGate = smoothstep(0.08, 0.58, fbm3(p * 0.009, 2903u) + 0.54);
        hairline = max((1.0 - smoothstep(0.003, 0.020, vM.edge)) * hGate,
                       (1.0 - smoothstep(0.003, 0.017, vS.edge)) * hGate * 0.88);
        hairlineOpal = hairline * smoothstep(0.32 - uPoolBias * 0.5, 0.60 - uPoolBias * 0.5, winN) * 0.82;
    }}
    hairlineOpal = clamp(hairlineOpal * uVeinBoost, 0.0, 1.0);

    float rockMask = smoothstep(-0.004, 0.007, rockSD);
    float opalDepth = clamp(-rockSD * 8.0, 0.0, 1.0);

    float grit1 = fbm3(p * 0.20 + vec2(1.1, -2.3), 4001u);
    float grit2 = fbm2(p * 0.52 + vec2(-3.2, 1.7), 4057u);
    float grain = u01(hash2i(ivec2(p), 4111u)) - 0.5;
    float mottle = 0.5 + 0.5 * fbm4(p * 0.0065 + vec2(4.2, 1.9), 4211u);
    float clastTone = 0.5 * u01(pcg(vM.id)) + 0.5 * u01(pcg(vS.id));

    vec3 rc = mix(uRockDark, uRockMid, clamp(0.25 + 0.75 * clastTone, 0.0, 1.0));
    rc = mix(rc, uRockWarm, smoothstep(0.36, 0.80, mottle) * 0.78);
    rc = mix(rc, uRockLight, smoothstep(0.12, 0.52, grit1 + 0.42 * grit2) * uRockGrainAmp);
    float speck = (grain > 0.39 ? 0.12 : (grain < -0.39 ? -0.09 : 0.0)) * uRockGrainAmp;
    rc += vec3(speck, speck * 0.78, speck * 0.50);
    float edgeBevel = smoothstep(0.0, 0.032, rockSD);
    rc *= (0.58 + 0.42 * edgeBevel) * (1.0 - 0.84 * hairline * (1.0 - 0.55 * hairlineOpal));

    float rnx = (fbm2((p + vec2(1.2, 0.0)) * 0.19, 4337u) - fbm2((p - vec2(1.2, 0.0)) * 0.19, 4337u)) * 0.56 * uRockGrainAmp;
    float rny = (fbm2((p + vec2(0.0, 1.2)) * 0.19, 4337u) - fbm2((p - vec2(0.0, 1.2)) * 0.19, 4337u)) * 0.56 * uRockGrainAmp;
    vec3 Nrock = normalize(vec3(vec2(rnx, rny) + vS.cellPos * 0.15 * (1.0 - edgeBevel), 1.0));
    vec3 Lstone = normalize(vec3(-0.28, 0.35, 0.89));
    vec3 Hstone = normalize(Lstone + vec3(0.0, 0.0, 1.0));
    float diffUnit = 0.34 + 0.66 * max(dot(Nrock, Lstone), 0.0);
    float sheenUnit = pow(max(dot(Nrock, Hstone), 0.0), 22.0) * 0.045 * (1.0 - 0.7 * hairline);
    vec3 litRockUnit = clamp(rc * diffUnit + vec3(sheenUnit, sheenUnit * 0.94, sheenUnit * 0.86), 0.0, 1.0);

    float bodyMixBase = 0.0;
    vec4 sparkOut = vec4(0.5, 0.5, 0.0, 0.0);
    float active = 0.0;

    if (rockMask < 0.992 || hairlineOpal > 0.008) {{
        float cloud = 0.5 + 0.5 * fbm4(p * 0.012 + vec2(2.2 * wf1, -2.0 * wf2), 5003u);
        float rimHug = (1.0 - smoothstep(0.0, 0.42, opalDepth)) * uMilkyRim;
        bodyMixBase = clamp(uMilkyAmt * (0.32 + 0.68 * cloud) + rimHug, 0.0, 0.88);
        vec3 N3 = normalize(vec3((vnoise(p * 0.23, 6401u) - 0.5) * 2.2,
                                 (vnoise(p * 0.23 + vec2(19.3, -11.7), 6421u) - 0.5) * 2.2, 0.62));
        float spMask = smoothstep(0.62, 0.92, vnoise(p * 0.20 + vec2(7.1, 3.9), 6449u));
        float spHue  = vnoise(p * 0.14, 6469u);
        sparkOut = vec4(N3.xy * 0.5 + 0.5, spMask, spHue);
        active = 1.0;
    }} else if (uRockPinfire > 0.0) {{
        float pGate = smoothstep(0.77, 0.93, vnoise(p * 0.13 + vec2(3.1, -4.7), 7703u));
        if (pGate > 0.008) {{
            vec3 rn = normalize(vec3((vnoise(p * 0.13, 7717u) - 0.5) * 2.0,
                                     (vnoise(p * 0.13 + vec2(13.7, -8.2), 7727u) - 0.5) * 2.0, 0.70));
            float pHue = vnoise(p * 0.07, 7741u);
            sparkOut = vec4(rn.xy * 0.5 + 0.5, pGate, pHue);
            active = 0.5;
        }}
    }}

    oBase  = vec4(litRockUnit, active);
    oGeo   = vec4(rockMask, opalDepth, bodyMixBase, hairlineOpal);
    oSpark = sparkOut;
}}
"""


BAKE_FIELDS_FS = f"""#version 330 core
{_NOISE_GLSL}
uniform vec2 uSeed;
uniform float uPtScale;

layout(location = 0) out vec4 oL1;
layout(location = 1) out vec4 oL2;
layout(location = 2) out vec4 oNopal;

void main() {{
    vec2 p = (gl_FragCoord.xy * 2.0) * uPtScale + uSeed;

    float wx = fbm3(p * 0.0065 + vec2(1.7, -2.3), 6001u);
    float wy = fbm3(p * 0.0065 + vec2(-4.1, 3.5), 6011u);
    vec2 w = vec2(wx, wy);

    vec3 N1 = normalize(vec3(
        fbm3(p * 0.011 + 1.5 * w + vec2(2.0, -1.0), 6101u) * 1.55,
        fbm3(p * 0.011 + 1.5 * vec2(wy, -wx) + vec2(-3.0, 4.0), 6113u) * 1.55,
        0.75
    ));
    float rollMask = smoothstep(0.22, 0.78, 0.5 + 0.5 * fbm3(p * 0.013 + 2.0 * w, 6121u));
    float sp1 = 0.5 + fbm3(p * 0.0075 + 1.8 * w, 6131u) * 1.35;

    vec2 fw = vec2(fbm2(p * 0.016 + vec2(5.2, -2.9), 6203u),
                   fbm2(p * 0.016 + vec2(-1.8, 6.1), 6217u));
    vec3 N2 = normalize(vec3(
        fbm3(p * 0.025 + 1.8 * fw, 6229u) * 1.95,
        fbm3(p * 0.025 + 1.8 * vec2(-fw.y, fw.x) + vec2(7.1, -3.3), 6247u) * 1.95,
        0.65
    ));
    float feather = smoothstep(0.32, 0.80, ridged3(p * 0.021 + 1.2 * fw, 6263u));
    float sp2 = 0.5 + fbm2(p * 0.013 + 1.3 * fw + vec2(3.4, -4.1), 6277u) * 1.45;

    float onx = (fbm2((p + vec2(2.0, 0.0)) * 0.045, 6311u) - fbm2((p - vec2(2.0, 0.0)) * 0.045, 6311u)) * 0.16;
    float ony = (fbm2((p + vec2(0.0, 2.0)) * 0.045, 6311u) - fbm2((p - vec2(0.0, 2.0)) * 0.045, 6311u)) * 0.16;
    vec3 Nopal = normalize(vec3(onx, ony, 1.0));

    oL1    = vec4(N1.xy * 0.5 + 0.5, rollMask, clamp((sp1 + 0.5) * 0.5, 0.0, 1.0));
    oL2    = vec4(N2.xy * 0.5 + 0.5, feather,  clamp((sp2 + 0.5) * 0.5, 0.0, 1.0));
    oNopal = vec4(Nopal.xy * 0.5 + 0.5, 0.0, 1.0);
}}
"""


SHOW_FS = """#version 330 core
uniform sampler2D uBase, uGeo, uSpark, uL1, uL2, uNopal;
uniform vec2 uRes, uLight;
uniform float uPtScale, uHoverSize, uHoverBright, uHoverShift, uLightZ;
uniform float uFireGain, uPolish, uParallax, uAmbient, uHueShift;
uniform float uStoneLight, uPinScale, uMilkyScale;
uniform float uSpecMode, uHueOffset, uHueSpan, uRollAmp, uFeatherAmp, uGlintAmp, uRockPinfire, uPolishOpal;
uniform vec3 uPotchDark, uPotchMilky;
out vec4 o;

const vec3 kOpalSpec[32] = vec3[32](
    // Mode 0: Lightning Ironstone
    vec3(0.02, 0.10, 0.92), vec3(0.00, 0.52, 1.00), vec3(0.00, 0.95, 0.52), vec3(0.10, 1.00, 0.16),
    vec3(0.96, 0.78, 0.00), vec3(1.00, 0.36, 0.00), vec3(0.85, 0.06, 0.14), vec3(0.02, 0.10, 0.92),
    // Mode 1: Breccia Blue-Emerald
    vec3(0.04, 0.12, 0.96), vec3(0.02, 0.36, 1.00), vec3(0.00, 0.84, 0.88), vec3(0.00, 0.98, 0.38),
    vec3(0.32, 1.00, 0.10), vec3(1.00, 0.62, 0.00), vec3(1.00, 0.28, 0.02), vec3(0.04, 0.12, 0.96),
    // Mode 2: Spiderweb Cobalt
    vec3(0.04, 0.08, 0.85), vec3(0.03, 0.22, 1.00), vec3(0.02, 0.52, 1.00), vec3(0.00, 0.92, 0.74),
    vec3(0.00, 1.00, 0.36), vec3(1.00, 0.52, 0.00), vec3(0.18, 0.08, 0.92), vec3(0.04, 0.08, 0.85),
    // Mode 3: Ochre Fire Matrix
    vec3(0.05, 0.16, 1.00), vec3(0.00, 0.84, 0.96), vec3(0.00, 0.98, 0.34), vec3(1.00, 0.74, 0.00),
    vec3(1.00, 0.30, 0.00), vec3(1.00, 0.04, 0.36), vec3(0.46, 0.08, 0.98), vec3(0.05, 0.16, 1.00)
);

vec3 opalSpectrum(float t, int modeBase) {
    t = fract(t);
    float x = t * 7.0;
    int i = clamp(int(floor(x)), 0, 6);
    float f = x - float(i);
    f = f * f * (3.0 - 2.0 * f);
    return mix(kOpalSpec[modeBase + i], kOpalSpec[modeBase + i + 1], f);
}

vec3 unpackN(vec2 enc) {
    vec2 xy = enc * 2.0 - 1.0;
    return vec3(xy, sqrt(max(1.0 - dot(xy, xy), 0.0)));
}

float pow8(float x)  { float x2 = x * x; float x4 = x2 * x2; return x4 * x4; }
float pow11(float x) { float x2 = x * x; float x4 = x2 * x2; return x4 * x4 * x2 * x; }
float pow15(float x) { float x2 = x * x; float x4 = x2 * x2; return x4 * x4 * x4 * x2 * x; }
float pow26(float x) { float x2 = x * x; float x4 = x2 * x2; float x8 = x4 * x4; return x8 * x8 * x8 * x2; }
float pow224(float x) {
    float x2 = x * x; float x4 = x2 * x2; float x8 = x4 * x4;
    float x16 = x8 * x8; float x28 = x16 * x8 * x4;
    float x56 = x28 * x28; float x112 = x56 * x56;
    return x112 * x112;
}

void main() {
    ivec2 q = clamp(ivec2(gl_FragCoord.xy), ivec2(0), ivec2(uRes) - ivec2(1));
    vec4 base = texelFetch(uBase, q, 0);

    // Fast path 1: ~75% of pixels are plain static rock
    vec3 litRock = base.rgb * uStoneLight;
    if (base.a < 0.05) {
        o = vec4(clamp(litRock, 0.0, 1.0), 1.0);
        return;
    }

    vec2 px = gl_FragCoord.xy;
    vec2 deltaGL = uLight - px;
    float rNorm = length(deltaGL) / max(uRes.x * uHoverSize, 1.0);
    float hoverMask = exp(-2.2 * rNorm * rNorm);

    float lz = max(uLightZ, 0.08) * (uRes.x * uPtScale * max(uHoverSize * 1.4, 0.24));
    vec3 Lsky = vec3(-0.3396, 0.3796, 0.8591);
    vec3 Lcur = normalize(vec3(deltaGL * uPtScale + vec2(18.0, -14.0), lz));
    vec3 Ldir = normalize(mix(Lsky, Lcur, hoverMask * uHoverShift));
    vec3 H = normalize(Ldir + vec3(0.0, 0.0, 1.0));

    float baseLevel = 0.55 + 0.95 * uAmbient;
    float fireLevel = baseLevel * (1.0 + uHoverBright * hoverMask) * uFireGain;
    int modeBase = clamp(int(uSpecMode + 0.5), 0, 3) * 8;

    // Fast path 2: rock pixel with embedded matrix pinfire spark
    if (base.a < 0.75) {
        float pinStrength = uRockPinfire * uPinScale;
        if (pinStrength > 0.0) {
            vec4 sp = texelFetch(uSpark, q, 0);
            vec3 rn = unpackN(sp.rg);
            float al = max(dot(H, rn), 0.0);
            float pf = pow15(al) * sp.b * fireLevel * 1.35;
            litRock += opalSpectrum(sp.a + uHueShift + (1.0 - al) * 0.65, modeBase) * (pf * pinStrength);
        }
        o = vec4(clamp(litRock, 0.0, 1.0), 1.0);
        return;
    }

    // Full opal path: crystal pools & fiery crack veins
    vec4 geo = texelFetch(uGeo, q, 0);
    float rockMask = geo.r, opalDepth = geo.g, hairlineOpal = geo.a;
    float bodyMix = clamp(geo.b * uMilkyScale, 0.0, 0.92);
    vec2 uv = px / uRes;

    // Layer 1: Rolling broadflash clouds
    vec4 l1 = texture(uL1, uv);
    vec3 N1 = unpackN(l1.rg);
    float align1 = max(dot(H, N1), 0.0);
    float flash1 = pow8(align1) * (0.30 + 0.70 * l1.b);
    float sp1 = l1.a * 2.0 - 0.5;
    float hue1 = uHueOffset + uHueShift + sp1 * uHueSpan + (1.0 - dot(Ldir, N1)) * 0.90;
    vec3 colRoll = opalSpectrum(hue1, modeBase) * flash1;

    // Layer 2: Feathered parallax crystal flames
    vec2 par = -Ldir.xy * (uParallax * (0.30 + 0.70 * opalDepth));
    vec4 l2 = texture(uL2, (px + par / uPtScale) / uRes);
    vec3 N2 = unpackN(l2.rg);
    float align2 = max(dot(H, N2), 0.0);
    float flash2 = pow11(align2) * l2.b;
    float sp2 = l2.a * 2.0 - 0.5;
    float hue2 = uHueOffset + uHueShift + 0.22 + sp2 * (uHueSpan * 1.15) + (1.0 - dot(Ldir, N2)) * 0.95;
    vec3 colFeather = opalSpectrum(hue2, modeBase) * flash2;

    // Layer 3: Micro-glitter sparkles
    vec4 sp = texelFetch(uSpark, q, 0);
    vec3 N3 = unpackN(sp.rg);
    float align3 = max(dot(H, N3), 0.0);
    float flash3 = pow26(align3) * sp.b;
    float hue3 = uHueOffset + uHueShift + sp.a * 1.1 + (1.0 - align3) * 0.7;
    vec3 colGlint = opalSpectrum(hue3, modeBase) * flash3;

    vec3 fire = (colRoll * uRollAmp
               + colFeather * (uFeatherAmp * (0.48 + 0.52 * opalDepth))
               + colGlint * uGlintAmp) * fireLevel;
    float fMax = max(fire.r, max(fire.g, fire.b));
    if (fMax > 0.001) fire *= (fMax / (1.0 + 0.78 * fMax)) / fMax;

    // Delicate glassy opal luster
    vec3 Nopal = unpackN(texture(uNopal, uv).rg);
    float specO = pow224(max(dot(Nopal, H), 0.0)) * 0.20 * uPolishOpal * uPolish * (0.15 + 0.85 * hoverMask);

    float bodyLift = 0.72 + 0.28 * uAmbient + 0.22 * uHoverBright * hoverMask;
    vec3 opalBody = mix(uPotchDark, uPotchMilky, bodyMix)
                  * ((0.36 + 0.64 * smoothstep(0.0, 0.22, opalDepth)) * bodyLift);
    float fMag2 = max(fire.r, max(fire.g, fire.b));
    vec3 litOpal = opalBody * (1.0 - 0.50 * clamp(fMag2, 0.0, 1.0)) + fire * 1.12 + vec3(specO);

    if (hairlineOpal > 0.008 && rockMask > 0.1) {
        litRock = mix(litRock, uPotchDark * 1.2 + fire * 1.28, clamp(hairlineOpal * 0.90, 0.0, 0.92));
    }
    vec3 col = mix(litOpal, litRock, rockMask);
    o = vec4(clamp(col, 0.0, 1.0), 1.0);
}
"""
