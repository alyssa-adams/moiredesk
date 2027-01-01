"""GLSL 330 Core shaders for the swirling colour moiré wallpaper.

Exact port of Sources/MoireShaders.swift:
  - MOIRE_FIELD_FS:     computes swirled noise * bands into R32F band texture once per screen
  - MOIRE_SPIN_STEP_FS: ping-pong R32F pass adding Gaussian extra-turn around the cursor
  - MOIRE_SPIN_SHOW_FS: recolours band + spinG + extra with sRGB/OKLab/OKLCh blending, palEdge,
                        edgeAA, and grading
"""

_MOIRE_COLOR_COMMON = """
uniform vec2 uRes;
uniform float uPalN, uPalSmooth, uPalShift, uPalEdge, uEdgeAA;
uniform float uBlend, uGap, uContrast, uBright, uGamma, uSat;
uniform vec4 uPal[8];
uniform vec4 uLab[8];

vec3 oklabToSrgb(vec3 c) {
    float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
    float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
    float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
    l = l * l * l; m = m * m * m; s = s * s * s;
    vec3 lin = clamp(vec3( 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                          -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                          -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), 0.0, 1.0);
    return mix(lin * 12.92, 1.055 * pow(lin, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), lin));
}

vec3 blendPal(int a, int b, float f) {
    if (uBlend < 0.5) return mix(uPal[a].rgb, uPal[b].rgb, f);
    vec3 A = uLab[a].xyz, B = uLab[b].xyz;
    if (uBlend < 1.5) return oklabToSrgb(mix(A, B, f));
    float ca = length(A.yz), cb = length(B.yz);
    if (ca < 1e-4 && cb < 1e-4) return oklabToSrgb(mix(A, B, f));
    float ha = atan(A.z, A.y), hb = atan(B.z, B.y);
    if (ca < 1e-4) ha = hb;
    if (cb < 1e-4) hb = ha;
    float dh = hb - ha;
    dh -= 6.2831853 * floor((dh + 3.14159265) / 6.2831853);
    float h = ha + dh * f, c = mix(ca, cb, f);
    return oklabToSrgb(vec3(mix(A.x, B.x, f), c * cos(h), c * sin(h)));
}

vec3 pal(float h, float w) {
    float n = uPalN;
    float t = fract(h + uPalShift) * n;
    float i = floor(t), f = t - i, f0 = f;
    float hard = w > 1e-4 ? clamp((f - 0.5) / w + 0.5, 0.0, 1.0) : step(0.5, f);
    f = mix(hard, f, uPalSmooth);
    if (uPalEdge > 0.0) f = clamp((f0 - 0.5) / max(uPalEdge, w) + 0.5, 0.0, 1.0);
    int a = clamp(int(i), 0, int(n) - 1);
    int b = (a + 1) % int(n);
    vec3 c = blendPal(a, b, f);
    float d = sin(3.14159265 * f0);
    return c * (1.0 - uGap * d * d);
}

vec3 grade(vec3 c) {
    c = pow(max(c, vec3(0.0)), vec3(1.0 / max(0.05, uGamma)));
    c = (c - 0.5) * uContrast + 0.5 + uBright;
    c = mix(vec3(dot(c, vec3(0.299, 0.587, 0.114))), c, uSat);
    return clamp(c, 0.0, 1.0);
}

float edgeWidth(sampler2D bandTex, ivec2 q, float v) {
    if (uEdgeAA <= 0.0) return 0.0;
    int mx = int(uRes.x) - 1, my = int(uRes.y) - 1;
    float vx = texelFetch(bandTex, ivec2(q.x < mx ? q.x + 1 : q.x - 1, q.y), 0).r;
    float vy = texelFetch(bandTex, ivec2(q.x, q.y < my ? q.y + 1 : q.y - 1), 0).r;
    float g = length(vec2(vx - v, vy - v)) * uPalN;
    return g * uEdgeAA * (1.0 - smoothstep(0.25, 0.5, g));
}
"""


MOIRE_FIELD_FS = """#version 330 core
uniform vec2 uOrigin;   // screen's bottom-left in global points (y up)
uniform float uScale, uUnit, uBands, uWarp;
out float oBand;

uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
vec2 grad(ivec2 z) {
    float a = float(pcg(uint(z.x) * 73856093u ^ pcg(uint(z.y) * 19349663u))) * (6.2831853 / 4294967296.0);
    return vec2(cos(a), sin(a));
}
float gnoise(vec2 p) {
    vec2 i = floor(p), f = p - i;
    ivec2 z = ivec2(i);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = dot(grad(z), f);
    float b = dot(grad(z + ivec2(1, 0)), f - vec2(1.0, 0.0));
    float c = dot(grad(z + ivec2(0, 1)), f - vec2(0.0, 1.0));
    float d = dot(grad(z + ivec2(1, 1)), f - vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
float fbm(vec2 p) {
    float s = 0.0, a = 0.5;
    mat2 r = mat2(1.6, 1.2, -1.2, 1.6);
    for (int i = 0; i < 4; i++) { s += a * gnoise(p); p = r * p + 3.1; a *= 0.5; }
    return s;
}
float field(vec2 p, float warp) {
    vec2 q = vec2(fbm(p), fbm(p + vec2(5.2, 1.3)));
    return fbm(p + warp * q);
}

void main() {
    vec2 pt = uOrigin + gl_FragCoord.xy / uScale;
    oBand = field(pt / uUnit, uWarp) * uBands;
}
"""


MOIRE_SPIN_STEP_FS = """#version 330 core
uniform sampler2D uExtra;
uniform vec2 uCursor;   // bottom-left pixel coordinates
uniform float uInvSize, uAmount;
out float oExtra;

void main() {
    ivec2 q = ivec2(gl_FragCoord.xy);
    float e = texelFetch(uExtra, q, 0).r;
    vec2 d = (gl_FragCoord.xy - uCursor) * uInvSize;
    float d2 = dot(d, d);
    if (d2 < 12.0 && uAmount > 0.0) {
        e += uAmount * exp(-3.0 * d2);
        e = e - floor(e);
    }
    oExtra = e;
}
"""


MOIRE_SPIN_SHOW_FS = f"""#version 330 core
uniform sampler2D uBand, uExtra;
uniform float uSpinG;
{_MOIRE_COLOR_COMMON}
out vec4 o;

void main() {{
    ivec2 q = clamp(ivec2(gl_FragCoord.xy), ivec2(0), ivec2(uRes) - ivec2(1));
    float v = texelFetch(uBand, q, 0).r;
    float e = texelFetch(uExtra, q, 0).r;
    o = vec4(grade(pal(fract(v) + uSpinG + e, edgeWidth(uBand, q, v))), 1.0);
}}
"""
