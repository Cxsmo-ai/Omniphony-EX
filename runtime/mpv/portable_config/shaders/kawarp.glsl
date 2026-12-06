//!PARAM kw_warp
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 2.0
1.0

//!PARAM kw_time
//!TYPE DYNAMIC float
0.0

//!PARAM kw_scale
//!TYPE DYNAMIC float
//!MINIMUM 0.1
//!MAXIMUM 4.0
1.0

//!PARAM kw_sat
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 4.0
1.25

//!PARAM kw_contrast
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 3.0
1.25

//!PARAM kw_bright
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 2.0
0.80

//!PARAM kw_dither
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 0.1
0.012

//!PARAM kw_blur
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.25

//!PARAM kw_tint_r
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.05

//!PARAM kw_tint_g
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.05

//!PARAM kw_tint_b
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.10

//!PARAM kw_tint_alpha
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 0.95
0.55

//!PARAM kw_orb_alpha
//!TYPE DYNAMIC float
//!MINIMUM 0.0
//!MAXIMUM 0.6
0.16

//!HOOK MAIN
//!BIND HOOKED
//!DESC Kawarp-AGSL Domain Warp + Color + Dither (Audio-Only Cover Backdrop)

vec3 kw_m289_3(vec3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
vec2 kw_m289_2(vec2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
vec3 kw_permute(vec3 x) { return kw_m289_3(((x * 34.0) + 1.0) * x); }

float kw_snoise(vec2 v) {
    vec4 C = vec4(0.211324865405187, 0.366025403784439,
                 -0.577350269189626, 0.024390243902439);
    vec2 i = floor(v + dot(v, C.yy));
    vec2 x0 = v - i + dot(i, C.xx);
    vec2 i1 = (x0.x > x0.y) ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
    vec4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = kw_m289_2(i);
    vec3 p = kw_permute(kw_permute(i.y + vec3(0.0, i1.y, 1.0)) + i.x + vec3(0.0, i1.x, 1.0));
    vec3 m = max(0.5 - vec3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    vec3 x = 2.0 * fract(p * C.www) - 1.0;
    vec3 h = abs(x) - 0.5;
    vec3 ox = floor(x + 0.5);
    vec3 a0 = x - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    vec3 g;
    g.x = a0.x * x0.x + h.x * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

float kw_hash13(vec3 seed) {
    vec3 q = fract(seed * 0.1031);
    q += dot(q, q.zyx + 31.32);
    return fract((q.x + q.y) * q.z);
}

vec4 hook() {
    vec2 uv0 = HOOKED_pos;
    vec2 uv = clamp((uv0 - 0.5) / max(0.1, kw_scale) + 0.5, 0.0, 1.0);

    float t = kw_time * 0.05;
    vec2 c = uv - 0.5;
    float centerWeight = 1.0 - smoothstep(0.0, 0.7, length(c));
    float n1 = kw_snoise(uv * 0.35 + vec2(t, t * 0.7));
    float n2 = kw_snoise(uv * 0.35 + vec2(-t * 0.8, t * 0.5) + vec2(50.0, 50.0));
    float n3 = kw_snoise(uv * 0.9 + vec2(t * 1.2, -t) + vec2(100.0, 0.0));
    float n4 = kw_snoise(uv * 0.9 + vec2(-t, t * 1.1) + vec2(0.0, 100.0));
    vec2 warp = vec2(n1 * 0.65 + n3 * 0.35, n2 * 0.65 + n4 * 0.35) * centerWeight;
    vec2 wuv = clamp(uv + warp * (kw_warp * 0.25), 0.0, 1.0);

    vec3 col = HOOKED_tex(wuv).rgb;
    if (kw_blur > 0.001) {
        float r = kw_blur * 0.022;
        vec3 acc = col * 0.20;
        acc += HOOKED_tex(clamp(wuv + vec2( r,  0.0), 0.0, 1.0)).rgb * 0.10;
        acc += HOOKED_tex(clamp(wuv + vec2(-r,  0.0), 0.0, 1.0)).rgb * 0.10;
        acc += HOOKED_tex(clamp(wuv + vec2( 0.0,  r), 0.0, 1.0)).rgb * 0.10;
        acc += HOOKED_tex(clamp(wuv + vec2( 0.0, -r), 0.0, 1.0)).rgb * 0.10;
        float r2 = r * 0.7071;
        acc += HOOKED_tex(clamp(wuv + vec2( r2,  r2), 0.0, 1.0)).rgb * 0.10;
        acc += HOOKED_tex(clamp(wuv + vec2(-r2,  r2), 0.0, 1.0)).rgb * 0.10;
        acc += HOOKED_tex(clamp(wuv + vec2( r2, -r2), 0.0, 1.0)).rgb * 0.10;
        acc += HOOKED_tex(clamp(wuv + vec2(-r2, -r2), 0.0, 1.0)).rgb * 0.10;
        col = acc;
    }
    vec2 c2 = uv0 - 0.5;
    col *= 1.0 - dot(c2, c2) * 0.3;

    float gray = dot(col, vec3(0.299, 0.587, 0.114));
    col = mix(vec3(gray), col, kw_sat);

    col = (col - 0.5) * kw_contrast + 0.5;
    col *= kw_bright;

    col = mix(col, vec3(kw_tint_r, kw_tint_g, kw_tint_b), clamp(kw_tint_alpha, 0.0, 0.95));

    if (kw_orb_alpha > 0.001) {
        float wamp = 0.08 * clamp(kw_warp, 0.0, 2.0);
        vec2 o1 = vec2(0.28 + wamp * sin(kw_time * 0.45), 0.42 + wamp * cos(kw_time * 0.35));
        vec2 o2 = vec2(0.72 + wamp * cos(kw_time * 0.30), 0.58 + wamp * sin(kw_time * 0.40));
        float g1 = exp(-dot(uv0 - o1, uv0 - o1) * 7.5);
        float g2 = exp(-dot(uv0 - o2, uv0 - o2) * 6.5);
        col += vec3(0.40, 0.60, 1.00) * (g1 * kw_orb_alpha);
        col += vec3(0.85, 0.40, 1.00) * (g2 * kw_orb_alpha * 0.85);
    }

    float n = kw_hash13(vec3(floor(uv0 * HOOKED_size), floor(kw_time * 60.0)));
    col += (n - 0.5) * kw_dither;
    return vec4(clamp(col, 0.0, 1.0), 1.0);
}
