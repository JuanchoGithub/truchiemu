#include <metal_stdlib>
#include "internal/ShaderTypes.h.metal"
using namespace metal;

// ============================================================
// CRT Mattias — Metal port of crt-mattias.glsl
//
// Original: "CRT Emulation" by Mattias
// https://www.shadertoy.com/view/lsB3DV
//
// Features: curved screen geometry, crawling scanlines, per-channel
// chroma blur, vignette, film grain, and subtle flicker.
//
// Port notes:
// - GLSL gl_FragCoord is bottom-left origin; Metal position is top-left.
//   The y-axis is flipped for the row-parity term (o).
// - GLSL vTexCoord is bottom-to-top [0,1], matching Metal's texCoord
//   from vertexPassthrough (uvs {0,1},{1,1},{0,0},{1,0}).
// - Assumes TextureSize == InputSize (no texture padding), as the
//   original bounds-checks uv against [0,1].
// ============================================================

struct MattiasCRTUniforms {
    float curvature;      // 0.0 … 1.0  (screen curvature)
    float scanSpeed;      // 0.0 … 10.0 (scanline crawl speed)
    float time;           // animation time (seconds)
    float texSizeX;       // texture width  (pixels)
    float texSizeY;       // texture height (pixels)
    float outputW;        // output width   (pixels)
    float outputH;        // output height  (pixels)
    float sourceW;        // source width   (pixels)
    float sourceH;        // source height  (pixels)
    float sourceAspect;   // sourceW / sourceH
};

static inline float3 mattiasSample(texture2d<float> tex, sampler s, float2 tc) {
    return pow(tex.sample(s, tc).rgb, float3(2.2));
}

static inline float mattiasRand(float2 co) {
    float a = 12.9898;
    float b = 78.233;
    float c = 43758.5453;
    float dt = dot(co, float2(a, b));
    float sn = fmod(dt, 3.14);
    return fract(sin(sn) * c);
}

static inline float2 mattiasCurveCentered(float2 uv) {
    // Input: centered [-1, 1] coordinates. Output: centered [-1, 1].
    // Applies barrel curvature symmetrically so the result is circular
    // in screen space when the caller has pre-scaled X by the aspect ratio.
    uv *= 1.1;
    uv.x *= 1.0 + pow(abs(uv.y) / 5.0, 2.0);
    uv.y *= 1.0 + pow(abs(uv.x) / 4.0, 2.0);
    uv *= 0.92;
    return uv;
}

static inline float3 mattiasBlur(texture2d<float> tex, sampler s,
                                 float2 tc, float offs,
                                 float2 iResolution, float2 TextureSize, float2 InputSize) {
    float2 scale = float2(1.0 / (iResolution.x * TextureSize.x / InputSize.x),
                          1.0 / (iResolution.y * TextureSize.y / InputSize.y));
    float4 xoffs = offs * float4(-2.0, -1.0, 1.0, 2.0) * scale.x;
    float4 yoffs = offs * float4(-2.0, -1.0, 1.0, 2.0) * scale.y;
    tc = tc * InputSize / TextureSize;

    float3 color = float3(0.0);
    color += mattiasSample(tex, s, tc + float2(xoffs.x, yoffs.x)) * 0.00366;
    color += mattiasSample(tex, s, tc + float2(xoffs.y, yoffs.x)) * 0.01465;
    color += mattiasSample(tex, s, tc + float2(0.0, yoffs.x)) * 0.02564;
    color += mattiasSample(tex, s, tc + float2(xoffs.z, yoffs.x)) * 0.01465;
    color += mattiasSample(tex, s, tc + float2(xoffs.w, yoffs.x)) * 0.00366;

    color += mattiasSample(tex, s, tc + float2(xoffs.x, yoffs.y)) * 0.01465;
    color += mattiasSample(tex, s, tc + float2(xoffs.y, yoffs.y)) * 0.05861;
    color += mattiasSample(tex, s, tc + float2(0.0, yoffs.y)) * 0.09524;
    color += mattiasSample(tex, s, tc + float2(xoffs.z, yoffs.y)) * 0.05861;
    color += mattiasSample(tex, s, tc + float2(xoffs.w, yoffs.y)) * 0.01465;

    color += mattiasSample(tex, s, tc + float2(xoffs.x, 0.0)) * 0.02564;
    color += mattiasSample(tex, s, tc + float2(xoffs.y, 0.0)) * 0.09524;
    color += mattiasSample(tex, s, tc + float2(0.0, 0.0)) * 0.15018;
    color += mattiasSample(tex, s, tc + float2(xoffs.z, 0.0)) * 0.09524;
    color += mattiasSample(tex, s, tc + float2(xoffs.w, 0.0)) * 0.02564;

    color += mattiasSample(tex, s, tc + float2(xoffs.x, yoffs.z)) * 0.01465;
    color += mattiasSample(tex, s, tc + float2(xoffs.y, yoffs.z)) * 0.05861;
    color += mattiasSample(tex, s, tc + float2(0.0, yoffs.z)) * 0.09524;
    color += mattiasSample(tex, s, tc + float2(xoffs.z, yoffs.z)) * 0.05861;
    color += mattiasSample(tex, s, tc + float2(xoffs.w, yoffs.z)) * 0.01465;

    color += mattiasSample(tex, s, tc + float2(xoffs.x, yoffs.w)) * 0.00366;
    color += mattiasSample(tex, s, tc + float2(xoffs.y, yoffs.w)) * 0.01465;
    color += mattiasSample(tex, s, tc + float2(0.0, yoffs.w)) * 0.02564;
    color += mattiasSample(tex, s, tc + float2(xoffs.z, yoffs.w)) * 0.01465;
    color += mattiasSample(tex, s, tc + float2(xoffs.w, yoffs.w)) * 0.00366;

    return color;
}

fragment float4 fragmentMattiasCRT(VertexOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   constant MattiasCRTUniforms &u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);

    float2 iResolution = float2(u.outputW, u.outputH);
    float2 TextureSize = float2(u.texSizeX, u.texSizeY);
    float2 InputSize = float2(u.sourceW, u.sourceH);
    float iTime = u.time;
    float CURVATURE = u.curvature;
    float SCANSPEED = u.scanSpeed;
    float sourceAspect = u.sourceAspect;
    float outputAspect = u.outputW / u.outputH;

    // q: source-space coordinate (bottom-to-top [0,1] like GLSL vTexCoord)
    float2 q = in.texCoord * TextureSize / InputSize;
    float2 uv = q;

    // Aspect-correct UVs before curve distortion so the barrel curve is
    // circular in screen space rather than elliptical in UV space.
    // Without this, retro systems with non-square pixels (e.g. NES 256x240
    // displayed at 4:3) look horizontally stretched / "pressed from top
    // and bottom" because UV space is wider than screen space.
    float aspectCorrection = sourceAspect / outputAspect;
    float2 uvCentered = (uv - 0.5) * 2.0;
    uvCentered.x *= aspectCorrection;
    float2 uvCurved = mix(uvCentered, mattiasCurveCentered(uvCentered), CURVATURE);
    uvCurved.x /= aspectCorrection;
    uv = (uvCurved / 2.0) + 0.5;
    uv = uv * TextureSize / InputSize;

    float3 col;
    float x = sin(0.1 * iTime + uv.y * 21.0)
        * sin(0.23 * iTime + uv.y * 29.0)
        * sin(0.3 + 0.11 * iTime + uv.y * 31.0) * 0.0017;

    // Row-parity offset: Metal position.y is top-left, GLSL fragCoord.y is
    // bottom-left, so flip y to match the original odd/even row phase.
    float fy = u.outputH - in.position.y;
    float o = 2.0 * fmod(fy, 2.0) / iResolution.x;
    x += o;

    uv = uv * TextureSize / InputSize;

    col.r = mattiasBlur(tex, s, float2(uv.x + 0.0009, uv.y + 0.0009), 1.2,
                        iResolution, TextureSize, InputSize).x + 0.005;
    col.g = mattiasBlur(tex, s, float2(uv.x + 0.000, uv.y - 0.0015), 1.2,
                        iResolution, TextureSize, InputSize).y + 0.005;
    col.b = mattiasBlur(tex, s, float2(uv.x - 0.0015, uv.y + 0.000), 1.2,
                        iResolution, TextureSize, InputSize).z + 0.005;
    col.r += 0.2 * mattiasBlur(tex, s, float2(uv.x + 0.0009, uv.y + 0.0009), 2.25,
                               iResolution, TextureSize, InputSize).x - 0.005;
    col.g += 0.2 * mattiasBlur(tex, s, float2(uv.x + 0.000, uv.y - 0.0015), 1.75,
                               iResolution, TextureSize, InputSize).y - 0.005;
    col.b += 0.2 * mattiasBlur(tex, s, float2(uv.x - 0.0015, uv.y + 0.000), 1.25,
                               iResolution, TextureSize, InputSize).z - 0.005;

    float ghs = 0.05;
    col.r += ghs * (1.0 - 0.299)
        * mattiasBlur(tex, s, 0.75 * float2(0.01, -0.027) + float2(uv.x + 0.001, uv.y + 0.001), 7.0,
                      iResolution, TextureSize, InputSize).x;
    col.g += ghs * (1.0 - 0.587)
        * mattiasBlur(tex, s, 0.75 * float2(-0.022, -0.02) + float2(uv.x + 0.000, uv.y - 0.002), 5.0,
                      iResolution, TextureSize, InputSize).y;
    col.b += ghs * (1.0 - 0.114)
        * mattiasBlur(tex, s, 0.75 * float2(-0.02, -0.0) + float2(uv.x - 0.002, uv.y + 0.000), 3.0,
                      iResolution, TextureSize, InputSize).z;

    col = clamp(col * 0.4 + 0.6 * col * col, 0.0, 1.0);

    float vig = 16.0 * uv.x * uv.y * (1.0 - uv.x) * (1.0 - uv.y);
    vig = pow(vig, 0.3);
    col *= vig;

    col *= float3(0.95, 1.05, 0.95);
    col = mix(col, col * col, 0.3) * 3.8;

    float scans = clamp(0.35 + 0.15 * sin(3.5 * (iTime * SCANSPEED) + uv.y * iResolution.y * 1.5),
                        0.0, 1.0);
    float s2 = pow(scans, 0.9);
    col = col * float3(s2);

    col *= 1.0 + 0.0015 * sin(300.0 * iTime);

    col *= 1.0 - 0.15 * float3(clamp((fmod(in.position.x + o, 2.0) - 1.0) * 2.0, 0.0, 1.0));
    col *= float3(1.0) - 0.25 * float3(mattiasRand(uv + 0.0001 * iTime),
                                       mattiasRand(uv + 0.0001 * iTime + 0.3),
                                       mattiasRand(uv + 0.0001 * iTime + 0.5));
    col = pow(col, float3(0.45));

    if (uv.x < 0.0 || uv.x > 1.0) col *= 0.0;
    if (uv.y < 0.0 || uv.y > 1.0) col *= 0.0;

    return float4(col, 1.0);
}
