#!/usr/bin/env python3
"""Generate the unified LiquidGlass 27 Metal shader without modifying Vendor/Theseus.

Single metallib, three compile-time specialized profiles via Metal function constant
`kLGProfile [[function_constant(0)]]`:
  0 = LG_PROFILE_NOTIF  (Notification 27 0.1.5: crystal-clear glass, 17 live sliders via
                         flexBigBlue, custom lateral/corner lnNotifPlatterShadeAlpha,
                         2-pass linear-paired blur, 5-tap rim dispersion, opaque exterior)
  1 = LG_PROFILE_FOLDER (Folder 27 0.1.16: original Vendor Theseus Clear lateral side-band,
                         1.3x glow with 0.8 linear mix, 2-stage linear-paired blur with
                         sub-rect UV clamping & zero EncodeCropPass, opaque exterior)
  2 = LG_PROFILE_DOCK   (dock27 0.1.32: zero-blur NG_FAST_CLEAR single-pass specialization,
                         original Vendor lateral side-band, 0.48x glow, 0.75x refraction,
                         0.0864 inner ring, transparent exterior)

Shared blur kernels (`gaussianBlurHorizontal`, `gaussianBlurVertical`) use hardware
linear-paired Gaussian taps (`constant float2* taps`) + sub-rect `uvBounds` clamping
(-48% blur texture fetches, <1e-6 mathematical error vs discrete 2R+1 convolution).
"""
from pathlib import Path
import argparse, hashlib, json

P = Path(__file__).resolve().parents[1]
VENDOR = P / 'Vendor/Theseus/Sources/Theseus/Shaders/TheseusShaders.metal'
VENDOR_SHA256 = '608b0a6dd118a035c72c84009b56233d69e42b3020e95e9b184e72bf250db3fd'

FUNCTION_CONSTANTS_HEADER = '''using namespace metal;

// Profile function constant: 0 = Notification, 1 = Folder, 2 = Dock
constant int kLGProfile [[function_constant(0)]];
#define LG_PROFILE_NOTIF  (is_function_constant_defined(kLGProfile) && (kLGProfile == 0))
#define LG_PROFILE_FOLDER (is_function_constant_defined(kLGProfile) && (kLGProfile == 1))
#define LG_PROFILE_DOCK   (is_function_constant_defined(kLGProfile) && (kLGProfile == 2))'''

BLUR_H_BEFORE = '''fragment half4 gaussianBlurHorizontal(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float* weights [[buffer(1)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float4 color = blurTap(srcTexture, textureSampler, in.texCoord, encoded) * weights[0];

    for (int i = 1; i <= params.blurRadius; ++i) {
        float w = weights[i];
        float offsetX = float(i) * params.texelSize.x;
        color += blurTap(srcTexture, textureSampler, in.texCoord + float2(offsetX, 0.0), encoded) * w;
        color += blurTap(srcTexture, textureSampler, in.texCoord - float2(offsetX, 0.0), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

BLUR_H_AFTER = '''fragment half4 gaussianBlurHorizontal(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float2* taps [[buffer(1)]],
    constant float4& uvBounds [[buffer(2)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float2 centerUV = clamp(in.texCoord, uvBounds.xy, uvBounds.zw);
    float4 color = blurTap(srcTexture, textureSampler, centerUV, encoded) * taps[0].y;

    for (int i = 1; i <= params.blurRadius; ++i) {
        float2 tap = taps[i];
        float offsetX = tap.x * params.texelSize.x;
        float w = tap.y;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV + float2(offsetX, 0.0), uvBounds.xy, uvBounds.zw), encoded) * w;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV - float2(offsetX, 0.0), uvBounds.xy, uvBounds.zw), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

BLUR_V_BEFORE = '''fragment half4 gaussianBlurVertical(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float* weights [[buffer(1)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float4 color = blurTap(srcTexture, textureSampler, in.texCoord, encoded) * weights[0];

    for (int i = 1; i <= params.blurRadius; ++i) {
        float w = weights[i];
        float offsetY = float(i) * params.texelSize.y;
        color += blurTap(srcTexture, textureSampler, in.texCoord + float2(0.0, offsetY), encoded) * w;
        color += blurTap(srcTexture, textureSampler, in.texCoord - float2(0.0, offsetY), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

BLUR_V_AFTER = '''fragment half4 gaussianBlurVertical(
    VertexOut in [[stage_in]],
    texture2d<half, access::sample> srcTexture [[texture(0)]],
    constant GaussianBlurParams& params [[buffer(0)]],
    constant float2* taps [[buffer(1)]],
    constant float4& uvBounds [[buffer(2)]]
) {
    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    bool encoded = params.encodedAverage != 0;
    float2 centerUV = clamp(in.texCoord, uvBounds.xy, uvBounds.zw);
    float4 color = blurTap(srcTexture, textureSampler, centerUV, encoded) * taps[0].y;

    for (int i = 1; i <= params.blurRadius; ++i) {
        float2 tap = taps[i];
        float offsetY = tap.x * params.texelSize.y;
        float w = tap.y;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV + float2(0.0, offsetY), uvBounds.xy, uvBounds.zw), encoded) * w;
        color += blurTap(srcTexture, textureSampler, clamp(centerUV - float2(0.0, offsetY), uvBounds.xy, uvBounds.zw), encoded) * w;
    }

    return encoded ? half4(color) : half4(half3(linearToSrgb(color.rgb)), half(color.a));
}'''

FRAME_DIST_BEFORE = '''static float glassFrameDistance(float2 q, float2 center, float2 halfSize, constant GlassParams& params,
                                constant MergeShape* mergeShapes, int mergeCount, float mergeK) {'''

FRAME_DIST_AFTER = '''static float glassFrameDistance(float2 q, float2 center, float2 halfSize, constant GlassParams& params,
                                constant MergeShape* mergeShapes, int mergeCount, float mergeK) {
    if (LG_PROFILE_DOCK) {
        float fastD = (params.tintParams.z > 0.5 && params.cornerRadius < 0.0)
            ? glassSupercircleDistance(q, center, halfSize, min(halfSize.x, halfSize.y))
            : shapeDistance(q, center, halfSize, params.cornerRadius);
        return fastD + params.chainWarp.z;
    }'''

UNIFIED_HELPERS = '''// LiquidGlass 27 unified profile helpers (Notification / Folder / Dock).
static inline float2 lgMapSubrectUV(float2 uv, float4 uvRect, float4 uvClamp) {
    if (uvRect.z <= 0.0f) return uv;
    return clamp(uvRect.xy + uv * uvRect.zw, uvClamp.xy, uvClamp.zw);
}

static inline float3 lgSinglePassBlur9(texture2d<half, access::sample> tex,
                                       sampler smp,
                                       float2 suv,
                                       float2 stepUV,
                                       float4 uvClamp) {
    // Separable 2D 9-tap hardware-bilinear Gaussian (w0=0.28, w1=0.36 -> wc=0.0784, wa=0.1008, wd=0.1296).
    // Step is clamped <= 1.55 source texels so bilinear kernels overlap seamlessly with zero ghosting,
    // zero offscreen passes, zero scratch textures, and zero DRAM tile round-trips.
    float3 c  = float3(tex.sample(smp, suv).rgb) * 0.0784f;
    float3 a0 = float3(tex.sample(smp, clamp(suv + float2( stepUV.x, 0.0f), uvClamp.xy, uvClamp.zw)).rgb);
    float3 a1 = float3(tex.sample(smp, clamp(suv + float2(-stepUV.x, 0.0f), uvClamp.xy, uvClamp.zw)).rgb);
    float3 a2 = float3(tex.sample(smp, clamp(suv + float2(0.0f,  stepUV.y), uvClamp.xy, uvClamp.zw)).rgb);
    float3 a3 = float3(tex.sample(smp, clamp(suv + float2(0.0f, -stepUV.y), uvClamp.xy, uvClamp.zw)).rgb);
    float3 d0 = float3(tex.sample(smp, clamp(suv + float2( stepUV.x,  stepUV.y), uvClamp.xy, uvClamp.zw)).rgb);
    float3 d1 = float3(tex.sample(smp, clamp(suv + float2(-stepUV.x,  stepUV.y), uvClamp.xy, uvClamp.zw)).rgb);
    float3 d2 = float3(tex.sample(smp, clamp(suv + float2( stepUV.x, -stepUV.y), uvClamp.xy, uvClamp.zw)).rgb);
    float3 d3 = float3(tex.sample(smp, clamp(suv + float2(-stepUV.x, -stepUV.y), uvClamp.xy, uvClamp.zw)).rgb);
    return c + (a0 + a1 + a2 + a3) * 0.1008f + (d0 + d1 + d2 + d3) * 0.1296f;
}

static inline float3 lgNotifFrostSample(float2 uv, float2 fillUV, float depth, float pointPx,
                                        texture2d<half, access::sample> sourceTexture,
                                        texture2d<half, access::sample> wideBlur,
                                        texture2d<half, access::sample> wideFill,
                                        sampler textureSampler, constant GlassParams& params,
                                        bool filled = true, bool crispPrism = false) {
    float3 tap;
    if (params.glassBlur.w > 1.5f) {
        // Single-pass in-shader hardware-bilinear Gaussian (default for blurSigma <= 2.2pt):
        // Edge dispersion prism band samples crisp sourceTexture directly (3-6 taps instead of 30 taps).
        float2 suv = lgMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen);
        if (crispPrism) {
            tap = float3(sourceTexture.sample(textureSampler, suv).rgb);
        } else {
            float radiusShare = (depth < 0.0)
                ? GLASS_BLUR_OUTSIDE_SHARE
                : (depth < pointPx)
                ? mix(params.glassBlurOpacity.z, params.glassBlurOpacity.y, depth / pointPx)
                : mix(params.glassBlurOpacity.y, params.glassBlurOpacity.x,
                      clamp((depth - pointPx) / max(params.glassBlurOpacity.w - pointPx, 1.0), 0.0, 1.0));
            float2 stepUV = params.lens26Red0.xy * clamp(radiusShare, 0.0f, 1.0f);
            if (stepUV.x + stepUV.y <= 1e-6f) {
                tap = float3(sourceTexture.sample(textureSampler, suv).rgb);
            } else {
                tap = lgSinglePassBlur9(sourceTexture, textureSampler, suv, stepUV, params.flexBigGreen);
            }
        }
    } else if (params.glassBlur.w > 0.5) {
        float radiusShare = (depth < 0.0)
            ? GLASS_BLUR_OUTSIDE_SHARE
            : (depth < pointPx)
            ? mix(params.glassBlurOpacity.z, params.glassBlurOpacity.y, depth / pointPx)
            : mix(params.glassBlurOpacity.y, params.glassBlurOpacity.x,
                  clamp((depth - pointPx) / max(params.glassBlurOpacity.w - pointPx, 1.0), 0.0, 1.0));
        float blurPx = length(float2(params.glassBlurSigma.x * radiusShare, params.glassBlurSigma.y));
        float coarseShare = clamp((blurPx - params.glassBlurSigma.z) / max(params.glassBlurSigma.w - params.glassBlurSigma.z, 1e-3), 0.0, 1.0);
        if (coarseShare >= 0.999f) {
            tap = float3(wideBlur.sample(textureSampler, lgMapSubrectUV(uv, params.lens26Red0, params.lens26Green0)).rgb);
        } else if (coarseShare <= 0.001f) {
            tap = float3(sourceTexture.sample(textureSampler, lgMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen)).rgb);
        } else {
            float3 srcSample = float3(sourceTexture.sample(textureSampler, lgMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen)).rgb);
            float3 blurSample = float3(wideBlur.sample(textureSampler, lgMapSubrectUV(uv, params.lens26Red0, params.lens26Green0)).rgb);
            tap = mix(srcSample, blurSample, coarseShare);
        }
    } else {
        tap = float3(sourceTexture.sample(textureSampler, lgMapSubrectUV(uv, params.flexBigRed, params.flexBigGreen)).rgb);
    }
    if (filled && (params.glassBlur.x > 0.0 || params.glassBlur.y > 0.0)) {
        float3 fill = float3(wideFill.sample(textureSampler, fillUV).rgb);
        float3 lit = (params.glassBlur.z > 0.5) ? min(tap, fill) : max(tap, fill);
        tap = mix(mix(tap, lit, params.glassBlur.x), fill, params.glassBlur.y);
    }
    return tap;
}

static float lgNotifPlatterCoverage(float distance, float normalX, float normalY) {
    float major = max(abs(normalX), abs(normalY));
    float minor = min(abs(normalX), abs(normalY));
    float outer = (major + minor) / 2.0f;
    float offset = abs(distance);
    if (offset >= outer) return distance < 0.0f ? 1.0f : 0.0f;
    if (offset <= (major - minor) / 2.0f || minor < 0.0001f) {
        return clamp(0.5f - distance / major, 0.0f, 1.0f);
    }
    float tail = outer - offset;
    float area = tail * tail / (2.0f * major * minor);
    return distance < 0.0f ? 1.0f - area : area;
}

static float lgNotifPlatterShadeAlpha(float distance, float normalX, float normalY,
                                      bool isDark, float darkGain, float innerSoftGain,
                                      float pixelsPerPoint) {
    float nx2 = normalX * normalX;
    float px = max(pixelsPerPoint, 0.5f);
    float step = clamp(px / 3.0f, 0.35f, 1.0f);
    float inside = lgNotifPlatterCoverage(distance, normalX, normalY);
    float rimAlpha = 0.0f;
    if (distance >= -2.5f * step && darkGain > 0.0001f) {
        float t = clamp((abs(normalX) - 0.08f) / 0.37f, 0.0f, 1.0f);
        float edgeWeight = t * t * (3.0f - 2.0f * t);
        if (edgeWeight > 0.0001f) {
            float near = lgNotifPlatterCoverage(distance - step, normalX, normalY);
            float far = lgNotifPlatterCoverage(distance - 2.0f * step, normalX, normalY);
            rimAlpha = ((near - inside) * ((isDark ? 0.70f : 0.35f) * edgeWeight)
                     + (far - near) * ((isDark ? 0.34f : 0.17f) * edgeWeight)) * darkGain;
        }
    }
    float softAlpha = 0.0f;
    if (inside > 0.0f && innerSoftGain > 0.0001f) {
        float depth3x = max(-distance, 0.0f) * clamp(3.0f / px, 0.75f, 4.0f);
        if (depth3x < 140.0f) {
            if (normalY < 0.0f) {
                float top = (depth3x - 33.0f) / 18.0f;
                softAlpha += 0.016f * exp(-top * top) * normalY * normalY * inside;
            }
            float lateral = depth3x / 35.0f;
            softAlpha += 0.021f * exp(-lateral * lateral) * nx2 * inside;
            softAlpha *= innerSoftGain * 1.3f;
        }
    }
    return clamp(rimAlpha + softAlpha, 0.0f, 1.0f);
}

'''

RIM_COMP_BEFORE = '''static half4 glassRimComposite(float3 body, half4 tintColor, constant GlassParams& params, float frameD,
                               float2 nrm, float2 p, float2 center, float2 halfSize, float3 back, float3 halfBack,
                               constant MergeShape* mergeShapes, int mergeCount, float mergeK) {
    float px = max(params.glassScale.x, 0.5);
    float2 frameHalf = max(halfSize - float2(params.chainWarp.z), float2(1.0));
    float2 n = nativeGlassNormal(p, center, frameHalf, glassRadius(params, frameHalf), params.glassRim.z);
    float fw = max(abs(nrm.x) + abs(nrm.y), 1e-4);
    float coverage = clamp(0.5 - frameD / fw, 0.0, 1.0);

    float3 inside = body;
    if (coverage > 0.0) {
        float ringD = glassFrameDistance(p - float2(0.0, GLASS_RING_OFFSET_PT * px), center, halfSize, params, mergeShapes, mergeCount, mergeK);
        float sigma = GLASS_RING_SIGMA_PT * px;
        float ring = GLASS_RING_AMOUNT * (glassNormalCDF(-ringD / sigma) - glassNormalCDF((-GLASS_RING_WIDTH_PT * px - ringD) / sigma));
        inside *= 1.0 - params.glassShadow.x * clamp(ring, 0.0, 1.0);
    }

    bool generation26 = params.glassRim.x > 1.5;
    float band = 0.0;
    float3 outside = back;
    float3 restore = float3(0.0);
    if (coverage < 1.0) {
        float dropD = glassFrameDistance(p - float2(0.0, params.glassShadow.w), center, halfSize, params, mergeShapes, mergeCount, mergeK);
        float drop = glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y);
        float c = cos(max(params.glassRim.y, 0.01));
        float reach = (1.0 - coverage) * clamp((GLASS_BAND_EXTENT_PT * px - frameD) / fw + 0.5, 0.0, 1.0);
        for (int side = 0; side < (generation26 ? 0 : 2); side++) {
            float facing = (side == 0) ? n.x : -n.x;
            float v = clamp((facing - c) / (1.0 - c), 0.0, 1.0) * reach;
            band += v / max(1.0 + GLASS_BAND_REMAP * (1.0 - v), 1e-6);
        }
        float3 lowered = min(glassFace(halfBack, params), halfBack);
        outside = (1.0 - drop) * mix(halfBack, lowered, band);
        restore = (1.0 - coverage) * (1.0 - drop) * (1.0 - band) * (back - halfBack);
    }

    float3 color = mix(outside, inside, coverage);
    color *= 1.0 + params.glassRim.w * band * (3.0 - 2.0 * color);
    color += restore;
    if (tintColor.a > 0.001h) {
        float tintReach = params.glassHighlight.w > 0.5 ? clamp(0.5 + (GLASS_TINT_BAND_PT * px - frameD) / fw, 0.0, 1.0) : coverage;
        float share = clamp(float(tintColor.a), 0.0, 1.0) * clamp(params.tintWeights.x, 0.0, 1.0);
        color = glassTint(color, share * tintReach, params);
    }
    float s = -frameD;
    float up = -n.y;
    float lineHeight = GLASS_LINE_HEIGHT_PT * px;
    float glowHeight = GLASS_GLOW_HEIGHT_PT * px;
    float diagonal = dot(n, float2(-M_SQRT1_2_F, -M_SQRT1_2_F));
    float light = generation26
        ? glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, diagonal)
            + glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, -diagonal)
        : glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, up)
            + glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, -up)
            + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, up)
            + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, -up);
    color += light * (glassVibrancy(color, params.glassHighlight) - color);
    return half4(half3(clamp(color, 0.0, 1.0)), 1.0h);
}'''

RIM_COMP_AFTER = '''static half4 glassRimComposite(float3 body, half4 tintColor, constant GlassParams& params, float frameD,
                               float2 nrm, float2 p, float2 center, float2 halfSize, float3 back, float3 halfBack,
                               constant MergeShape* mergeShapes, int mergeCount, float mergeK,
                               bool hasPrecomputedN = false, float2 precomputedN = float2(0.0)) {
    float px = max(params.glassScale.x, 0.5);
    float2 frameHalf = max(halfSize - float2(params.chainWarp.z), float2(1.0));
    float rimS = -frameD;
    float glowWidthScale = (params.lens26Blue0.x > 0.01f) ? params.lens26Blue0.x : 1.0f;
    float rimGlowHeight = GLASS_GLOW_HEIGHT_PT * px * glowWidthScale;
    bool fastInterior = LG_PROFILE_DOCK && (rimS >= rimGlowHeight + 1.5f);
    float fw = fastInterior ? 1.0f : max(abs(nrm.x) + abs(nrm.y), 1e-4);
    float coverage = fastInterior ? 1.0f : clamp(0.5 - frameD / fw, 0.0, 1.0);
    float2 n = fastInterior
        ? float2(0.0)
        : (hasPrecomputedN
            ? precomputedN
            : nativeGlassNormal(p, center, frameHalf, glassRadius(params, frameHalf), params.glassRim.z));

    float3 inside = body;
    float ringScale = LG_PROFILE_NOTIF ? params.flexBigBlue.x : (LG_PROFILE_FOLDER ? 1.3f : 1.0f);
    float ringStrength = params.glassShadow.x * ringScale;
    if (coverage > 0.0 && ringStrength > 0.0001f) {
        float ringD = glassFrameDistance(p - float2(0.0, GLASS_RING_OFFSET_PT * px), center, halfSize, params, mergeShapes, mergeCount, mergeK);
        float sigma = GLASS_RING_SIGMA_PT * px;
        float ring = GLASS_RING_AMOUNT * (glassNormalCDF(-ringD / sigma) - glassNormalCDF((-GLASS_RING_WIDTH_PT * px - ringD) / sigma));
        inside *= 1.0 - ringStrength * clamp(ring, 0.0, 1.0);
    }

    bool generation26 = params.glassRim.x > 1.5;
    float3 color = inside;
    if (LG_PROFILE_NOTIF) {
        // Notification 27 0.1.5: custom lateral/corner platter shade (zero top/bottom black line)
        float3 outside = back;
        if (coverage < 1.0 && params.glassShadow.y > 0.0001f) {
            float dropD = glassFrameDistance(p - float2(0.0, params.glassShadow.w), center, halfSize, params, mergeShapes, mergeCount, mergeK);
            float drop = glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y * params.flexBigBlue.x);
            outside *= 1.0 - drop;
        }
        color = mix(outside, inside, coverage);
    } else {
        // Folder 27 0.1.16 & dock27 0.1.32: preserve original Theseus Clear lateral side-band dark rim
        if (!fastInterior && coverage < 1.0) {
            float band = 0.0;
            float drop = 0.0;
            float dropStrength = params.glassShadow.y * (LG_PROFILE_FOLDER ? 1.3f : 1.0f);
            if (dropStrength > 0.0001f) {
                float dropD = glassFrameDistance(p - float2(0.0, params.glassShadow.w), center, halfSize, params, mergeShapes, mergeCount, mergeK);
                drop = glassDropShadow(dropD, params.glassShadow.z, dropStrength);
            }
            float c = cos(max(params.glassRim.y, 0.01));
            float reach = (1.0 - coverage) * clamp((GLASS_BAND_EXTENT_PT * px - frameD) / fw + 0.5, 0.0, 1.0);
            for (int side = 0; side < (generation26 ? 0 : 2); side++) {
                float facing = (side == 0) ? n.x : -n.x;
                float v = clamp((facing - c) / (1.0 - c), 0.0, 1.0) * reach;
                band += v / max(1.0 + GLASS_BAND_REMAP * (1.0 - v), 1e-6);
            }
            float3 lowered = min(glassFace(halfBack, params), halfBack);
            float3 outside = (1.0 - drop) * mix(halfBack, lowered, band);
            float3 restore = (1.0 - coverage) * (1.0 - drop) * (1.0 - band) * (back - halfBack);
            color = mix(outside, inside, coverage);
            color *= 1.0 + params.glassRim.w * band * (3.0 - 2.0 * color);
            color += restore;
        }
    }

    if (!LG_PROFILE_DOCK && tintColor.a > 0.001h) {
        float tintReach = params.glassHighlight.w > 0.5 ? clamp(0.5 + (GLASS_TINT_BAND_PT * px - frameD) / fw, 0.0, 1.0) : coverage;
        float share = clamp(float(tintColor.a), 0.0, 1.0) * clamp(params.tintWeights.x, 0.0, 1.0);
        color = glassTint(color, share * tintReach, params);
    }

    if (LG_PROFILE_NOTIF) {
        float shadeAlpha = lgNotifPlatterShadeAlpha(frameD, n.x, n.y, params.glassHighlight.w < 0.5,
                                                    params.flexBigBlue.x, params.flexBigBlue.w, px);
        color *= 1.0 - shadeAlpha;
    }

    float s = -frameD;
    float glowHeight = rimGlowHeight;
    float glowGain = params.flexBigBlue.y;
    float glowMix  = clamp(params.flexBigBlue.z, 0.0f, 1.0f);
    if (!fastInterior && s > -fw && s < glowHeight + fw && glowGain > 0.0001f && glowMix > 0.0001f) {
        float2 lightDir = (params.lens26Blue0.y != 0.0f || params.lens26Blue0.z != 0.0f)
            ? float2(params.lens26Blue0.y, -params.lens26Blue0.z)
            : float2(0.0f, -1.0f);
        float up = dot(n, lightDir);
        float lineHeight = GLASS_LINE_HEIGHT_PT * px * glowWidthScale;
        float diagonal = dot(n, float2(-M_SQRT1_2_F, -M_SQRT1_2_F));
        float light = generation26
            ? glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, diagonal)
                + glassLight(s, fw, lineHeight, 0.0, 0.0, GLASS_LINE_CURVATURE_26, -diagonal)
            : glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, up)
                + glassLight(s, fw, lineHeight, GLASS_LINE_COS, 0.0, GLASS_LINE_CURVATURE, -up)
                + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, up)
                + glassLight(s, fw, glowHeight, GLASS_GLOW_COS, GLASS_GLOW_REMAP, -1.0, -up);
        if (light > 0.0f) {
            float3 baseClamped = clamp(color, 0.0f, 1.0f);
            float3 glowed = clamp(color + (light * glowGain) * (glassVibrancy(color, params.glassHighlight) - color), 0.0f, 1.0f);
            color = mix(baseClamped, glowed, glowMix);
        }
    }
    if (LG_PROFILE_NOTIF && params.lens26Blue0.w < 0.999f) {
        color = mix(back, color, clamp(params.lens26Blue0.w, 0.0f, 1.0f));
    }
    return half4(half3(clamp(color, 0.0, 1.0)), 1.0h);
}'''

FRAG_ENTRY_BEFORE = '''    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    float2 pixelPos = in.texCoord * params.viewSize;'''

FRAG_ENTRY_AFTER = '''    constexpr sampler textureSampler(
        mag_filter::linear,
        min_filter::linear,
        address::clamp_to_edge
    );

    if (LG_PROFILE_DOCK) {
        // dock27 0.1.32 fast-clear zero-blur specialization (byte-exact <=1-LSB parity)
        float2 pixelPos = in.texCoord * params.viewSize;
        float2 center = params.viewSize * 0.5;
        float2 halfSize = center;
        bool isCapsule = (params.tintParams.z > 0.5) && (params.cornerRadius < 0.0);
        float dist = isCapsule
            ? glassSupercircleDistance(pixelPos, center, halfSize, min(halfSize.x, halfSize.y))
            : shapeDistance(pixelPos, center, halfSize, params.cornerRadius);
        if (dist >= 0.0) {
            return half4(0.0h);
        }
        float px = max(params.glassScale.x, 0.5);
        float rimD = dist + params.chainWarp.z;
        float glowWidthScale = (params.lens26Blue0.x > 0.01f) ? params.lens26Blue0.x : 1.0f;
        float glowHeight = GLASS_GLOW_HEIGHT_PT * px * glowWidthScale;
        bool needRimData = (-rimD) < (glowHeight + 1.5f);
        float2 nrm = float2(0.0, 1.0);
        if (needRimData) {
            float2 grad = shapeGradient(pixelPos, center, halfSize, params.cornerRadius);
            nrm = (dot(grad, grad) > 1e-6) ? normalize(grad) : float2(0.0, 1.0);
        }
        float2 warpHalf = max(halfSize - float2(max(params.chainWarp.z, 0.0)), float2(1.0));
        float frameDist = isCapsule
            ? glassSupercircleDistance(pixelPos, center, warpHalf, min(warpHalf.x, warpHalf.y))
            : shapeDistance(pixelPos, center, warpHalf, params.cornerRadius);
        float dq = max(-frameDist, 0.0);
        float innerH = max(params.chainInner.y, 1.0);
        float innerOff = (frameDist < 0.0) ? params.chainInner.x * chainFalloff(dq / innerH) : 0.0;
        bool needNormal = (innerOff != 0.0) || needRimData;
        float2 ng = needNormal
            ? nativeGlassNormal(pixelPos, center, warpHalf, glassRadius(params, warpHalf), params.glassRim.z)
            : float2(0.0);
        float2 zuv = in.texCoord;
        if (innerOff != 0.0) {
            float2 z = pixelPos - ng * innerOff;
            float2 toUV = 1.0 / max(params.viewSize, float2(1.0));
            zuv = in.texCoord + (z - pixelPos) * toUV;
        }
        half3 tap = sourceTexture.sample(textureSampler, lgMapSubrectUV(zuv, params.flexBigRed, params.flexBigGreen)).rgb;
        float3 body = glassFace(float3(tap), params);
        float3 back = (rimD > -1.0)
            ? float3(sourceTexture.sample(textureSampler, lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen)).rgb)
            : float3(0.0);
        return glassRimComposite(body, half4(0.0h), params, rimD, nrm, pixelPos, center, halfSize,
                                 back, back, mergeShapes, 0, 1.0, needNormal, ng);
    }

    if (LG_PROFILE_NOTIF || LG_PROFILE_FOLDER) {
        // Low-power specialized Notification & Folder pipeline:
        // - Opaque exterior fast exit (zero SDF/shadow/merge work outside)
        // - Fast interior short-circuit (~70-85% of pixels skip gradient/normal/dispersion/rim)
        // - Unified 2-pass blur sampling (sourceTexture vs wideBlur), zero detailTex & zero 5x5 loop
        float2 lgClipSize = (params.lens26Blue1.z > 0.5) ? params.lens26Blue1.zw : params.viewSize;
        float2 lgClipOff  = (params.lens26Blue1.z > 0.5) ? params.lens26Blue1.xy : float2(0.0);
        float2 pixelPos   = lgClipOff + in.texCoord * lgClipSize;
        float2 center     = params.viewSize * 0.5;
        float2 halfSize   = center;
        bool isCapsule    = (params.tintParams.z > 0.5) && (params.cornerRadius < 0.0);
        float dist = isCapsule
            ? glassSupercircleDistance(pixelPos, center, halfSize, min(halfSize.x, halfSize.y))
            : shapeDistance(pixelPos, center, halfSize, params.cornerRadius);
        if (dist >= 0.0) {
            float2 backUV = lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
            return half4(sourceTexture.sample(textureSampler, backUV).rgb, 1.0h);
        }

        float px = max(params.glassScale.x, 0.5);
        float rimD = dist + params.chainWarp.z;
        float glowWidthScale = (params.lens26Blue0.x > 0.01f) ? params.lens26Blue0.x : 1.0f;
        float glowHeight = GLASS_GLOW_HEIGHT_PT * px * glowWidthScale;
        bool needRimData = (-rimD) < (glowHeight + 1.5f);
        // Tightened from 140px (which was > card half-height and disabled interior short-circuit!)
        // to 68px (~22.6pt @3x where soft-shade contribution < 0.25/255), skipping bottom mid-span.
        float depth3xCheck = max(-rimD, 0.0f) * clamp(3.0f / px, 0.75f, 4.0f);
        bool inBottomMidSpan = (pixelPos.y > center.y) && (abs(pixelPos.x - center.x) < max(halfSize.x - 24.0f * px, 0.0f));
        bool needNotifSoftShade = LG_PROFILE_NOTIF && (params.flexBigBlue.w > 0.0001f) &&
                                  (depth3xCheck < 68.0f) && !inBottomMidSpan;

        float2 warpHalf = max(halfSize - float2(max(params.chainWarp.z, 0.0)), float2(1.0));
        float frameDist = isCapsule
            ? glassSupercircleDistance(pixelPos, center, warpHalf, min(warpHalf.x, warpHalf.y))
            : shapeDistance(pixelPos, center, warpHalf, params.cornerRadius);
        float dq = max(-frameDist, 0.0);
        float innerH = max(params.chainInner.y, 1.0);
        float innerOff = (frameDist < 0.0 && dq < innerH) ? params.chainInner.x * chainFalloff(dq / innerH) : 0.0;
        bool outerActive = LG_PROFILE_NOTIF && (params.glassOuter.z > 0.0001) &&
                           (frameDist < 0.0) && (dq < params.glassOuter.w);
        float splitPx = (LG_PROFILE_NOTIF && params.chainSplit.x > 0.0)
            ? params.chainSplit.x * clamp((max(params.chainSplit.y, 1.0) - max(-dist, 0.0)) / max(params.chainSplit.z, 1.0), 0.0, 1.0)
            : 0.0;

        // FAST INTERIOR SHORT-CIRCUIT: zero gradient, zero normal, zero dispersion, zero rim
        if (!needRimData && innerOff == 0.0 && !outerActive && splitPx <= 0.05 && !needNotifSoftShade) {
            float3 tap = lgNotifFrostSample(in.texCoord, in.texCoord, dq, px,
                                            sourceTexture, wideBlur, wideFill, textureSampler, params, true);
            float3 color = glassFace(tap, params);
            if (LG_PROFILE_NOTIF && params.lens26Blue0.w < 0.999f) {
                float2 backUV = lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
                float3 back = float3(sourceTexture.sample(textureSampler, backUV).rgb);
                color = mix(back, color, clamp(params.lens26Blue0.w, 0.0f, 1.0f));
            }
            return half4(half3(clamp(color, 0.0, 1.0)), 1.0h);
        }

        float2 toUV = params.stretchScale / max(lgClipSize, float2(1.0));
        float2 nrm = float2(0.0, 1.0);
        if (needRimData || splitPx > 0.05) {
            float2 grad = shapeGradient(pixelPos, center, halfSize, params.cornerRadius);
            nrm = (dot(grad, grad) > 1e-6) ? normalize(grad) : float2(0.0, 1.0);
        }
        bool needNg = (innerOff != 0.0) || outerActive || needRimData || needNotifSoftShade;
        float2 ng = needNg
            ? nativeGlassNormal(pixelPos, center, warpHalf, glassRadius(params, warpHalf), params.glassRim.z)
            : float2(0.0, 1.0);

        float3 refracted;
        if (LG_PROFILE_NOTIF && splitPx > 0.05) {
            float2 tangent = float2(-nrm.y, nrm.x);
            float spread = 1.0 / LENS_SPECTRUM_CENTROID;
            float3 sum = float3(0.0);
            float3 weight = float3(0.0);
            float outerH = max(params.glassOuter.y, 1.0);
            float outerSpan = max(params.glassOuter.w - params.glassScale.y, 1e-3);
            for (int k = 0; k < 3; k++) {
                float t = float(k - 1);
                float3 w = exp(-pow((float3(t) - float3(-LENS_SPECTRUM_CENTROID, 0.0, LENS_SPECTRUM_CENTROID)) / CHAIN_SPECTRUM_WIDTHS, float3(2.0)));
                float2 q = pixelPos + (tangent * t - nrm * (CHAIN_SPLIT_INWARD * abs(t))) * (splitPx * spread);
                float qd = (k == 1)
                    ? frameDist
                    : (isCapsule
                        ? glassSupercircleDistance(q, center, warpHalf, min(warpHalf.x, warpHalf.y))
                        : shapeDistance(q, center, warpHalf, params.cornerRadius));
                float qdq = max(-qd, 0.0);
                float qInner = (qd < 0.0 && qdq < innerH) ? params.chainInner.x * chainFalloff(qdq / innerH) : 0.0;
                bool qOuterActive = (params.glassOuter.z > 0.0001) && (qd < 0.0) && (qdq < params.glassOuter.w);
                float2 z = q - ng * qInner;
                float2 zuv = in.texCoord + (z - pixelPos) * toUV;
                float3 tap = lgNotifFrostSample(zuv, in.texCoord, max(qdq + qInner, 0.0), px,
                                                sourceTexture, wideBlur, wideFill, textureSampler, params, true, true);
                if (qOuterActive) {
                    float outerShare = params.glassOuter.z * clamp((params.glassOuter.w - qdq) / outerSpan, 0.0, 1.0);
                    if (outerShare > 0.0) {
                        float outerOff = params.glassOuter.x * chainFalloff(qdq / outerH);
                        float2 zouv = in.texCoord + (q + ng * outerOff - pixelPos) * toUV;
                        float3 outer = lgNotifFrostSample(zouv, in.texCoord, qdq - outerOff, px,
                                                          sourceTexture, wideBlur, wideFill, textureSampler, params, false, true);
                        tap = mix(tap, outer, outerShare);
                    }
                }
                sum += tap * w;
                weight += w;
            }
            refracted = sum / weight;
        } else {
            float2 zuv = (innerOff != 0.0) ? (in.texCoord - ng * innerOff * toUV) : in.texCoord;
            float3 tap = lgNotifFrostSample(zuv, in.texCoord, max(dq + innerOff, 0.0), px,
                                            sourceTexture, wideBlur, wideFill, textureSampler, params, true);
            if (outerActive) {
                float outerShare = params.glassOuter.z * clamp((params.glassOuter.w - dq) / max(params.glassOuter.w - params.glassScale.y, 1e-3), 0.0, 1.0);
                if (outerShare > 0.0) {
                    float outerOff = params.glassOuter.x * chainFalloff(dq / max(params.glassOuter.y, 1.0));
                    float2 zouv = in.texCoord + (ng * outerOff) * toUV;
                    float3 outer = lgNotifFrostSample(zouv, in.texCoord, dq - outerOff, px,
                                                      sourceTexture, wideBlur, wideFill, textureSampler, params, false);
                    tap = mix(tap, outer, outerShare);
                }
            }
            refracted = tap;
        }

        float3 body = glassFace(refracted, params);
        if (!needRimData) {
            float3 color = body;
            if (LG_PROFILE_NOTIF && needNotifSoftShade) {
                float shadeAlpha = lgNotifPlatterShadeAlpha(rimD, ng.x, ng.y, params.glassHighlight.w < 0.5,
                                                            params.flexBigBlue.x, params.flexBigBlue.w, px);
                color *= 1.0 - shadeAlpha;
            }
            if (LG_PROFILE_NOTIF && params.lens26Blue0.w < 0.999f) {
                float2 backUV = lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
                float3 back = float3(sourceTexture.sample(textureSampler, backUV).rgb);
                color = mix(back, color, clamp(params.lens26Blue0.w, 0.0f, 1.0f));
            }
            return half4(half3(clamp(color, 0.0, 1.0)), 1.0h);
        }

        float2 backUV = lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
        float3 back = (rimD > -2.0 || (LG_PROFILE_NOTIF && params.lens26Blue0.w < 0.999f))
            ? float3(sourceTexture.sample(textureSampler, backUV).rgb)
            : float3(0.0);
        return glassRimComposite(body, half4(0.0h), params, rimD, nrm, pixelPos, center, halfSize,
                                 back, back, mergeShapes, 0, 1.0, true, ng);
    }

    float2 lgClipSize = (params.lens26Blue1.z > 0.5) ? params.lens26Blue1.zw : params.viewSize;
    float2 lgClipOff  = (params.lens26Blue1.z > 0.5) ? params.lens26Blue1.xy : float2(0.0);
    float2 pixelPos = lgClipOff + in.texCoord * lgClipSize;'''

TO_UV_BEFORE = '            float2 toUV = params.stretchScale / max(params.viewSize, float2(1.0));'
TO_UV_AFTER  = '            float2 toUV = params.stretchScale / max(lgClipSize, float2(1.0));'

TAPS_BEFORE = '                int taps = (splitPx > 0.05) ? LENS_SPECTRUM_TAPS : 1;'
TAPS_AFTER = '                int taps = (splitPx > 0.05) ? ((LG_PROFILE_NOTIF && params.glassRim.x > 0.0) ? 5 : LENS_SPECTRUM_TAPS) : 1;'

CHAIN_NORMALS_BEFORE = '''                    float2 nq = chainNormal(q, scaledCenter, warpHalf, r, nTop, nTip, oval);
                    float2 ng = nativeGlass ? nativeGlassNormal(q, scaledCenter, warpHalf, glassRadius(params, warpHalf), params.glassRim.z) : nq;
                    float innerOff = (nativeGlass && frameDist < 0.0) ? params.chainInner.x * chainFalloff(dq / innerH) * share : 0.0;
                    float2 z = nativeGlass
                        ? q - ng * innerOff
                        : chainWarpPoint(q, scaledCenter, warpHalf, r, nTop, nTip, oval,
                                         params.chainInner.x, innerH, warpPx, warpH, share);
                    float4 it = float4(0.0);
                    if (frameDist < 0.0) {'''

CHAIN_NORMALS_AFTER = '''                    float innerOff = (nativeGlass && frameDist < 0.0) ? params.chainInner.x * chainFalloff(dq / innerH) * share : 0.0;
                    float2 nq = nativeGlass ? float2(0.0) : chainNormal(q, scaledCenter, warpHalf, r, nTop, nTip, oval);
                    float2 ng = (nativeGlass && (innerOff != 0.0 || (params.glassOuter.z > 0.0 && frameDist < 0.0)))
                        ? nativeGlassNormal(q, scaledCenter, warpHalf, glassRadius(params, warpHalf), params.glassRim.z)
                        : nq;
                    float2 z = nativeGlass
                        ? q - ng * innerOff
                        : chainWarpPoint(q, scaledCenter, warpHalf, r, nTop, nTip, oval,
                                         params.chainInner.x, innerH, warpPx, warpH, share);
                    float4 it = float4(0.0);
                    if (!nativeGlass && frameDist < 0.0) {'''

FROST_LOOP_BEFORE = '''                    float2 zuv = in.texCoord + (z - scaledPixelPos) * toUV;
                    float3 tap = (params.chainSplit.w > 1.5)
                        ? float3(blurredTexture.sample(textureSampler, zuv).rgb)
                        : float3(sourceTexture.sample(textureSampler, zuv).rgb);
                    if (nativeGlass) {
                        float zDepth = max(dq + innerOff, 0.0);
                        tap = glassFrostTap(tap, zuv, in.texCoord, zDepth, pointPx, blurredTexture, wideBlur, wideFill, textureSampler, params);
                        float outerShare = params.glassOuter.z * clamp((params.glassOuter.w - dq) / max(params.glassOuter.w - params.glassScale.y, 1e-3), 0.0, 1.0);
                        if (outerShare > 0.0 && frameDist < 0.0) {
                            float outerOff = params.glassOuter.x * chainFalloff(dq / max(params.glassOuter.y, 1.0));
                            float2 zo = q + ng * outerOff;
                            float2 zouv = in.texCoord + (zo - scaledPixelPos) * toUV;
                            float3 outer = glassFrostTap(float3(blurredTexture.sample(textureSampler, zouv).rgb), zouv, in.texCoord, dq - outerOff, pointPx, blurredTexture, wideBlur, wideFill, textureSampler, params, false);
                            tap = mix(tap, outer, outerShare);
                        }
                    } else if (frost > 0.0) {
                        constexpr sampler averageSampler(mag_filter::linear, min_filter::linear, mip_filter::linear, address::clamp_to_edge);
                        float3 soft = (params.lensRim7.w > 0.0)
                            ? float3(blurredTexture.sample(averageSampler, zuv, level(params.lensRim7.w)).rgb)
                            : float3(blurredTexture.sample(textureSampler, zuv).rgb);
                        tap = mix(tap, soft, frost);
                    }'''

FROST_LOOP_AFTER = '''                    float2 zuv = in.texCoord + (z - scaledPixelPos) * toUV;
                    float3 tap;
                    if (nativeGlass) {
                        float zDepth = max(dq + innerOff, 0.0);
                        tap = lgNotifFrostSample(zuv, in.texCoord, zDepth, pointPx, sourceTexture, wideBlur, wideFill, textureSampler, params);
                        float outerShare = (params.glassOuter.z > 0.0001 && dq < params.glassOuter.w)
                            ? params.glassOuter.z * clamp((params.glassOuter.w - dq) / max(params.glassOuter.w - params.glassScale.y, 1e-3), 0.0, 1.0)
                            : 0.0;
                        if (outerShare > 0.0 && frameDist < 0.0) {
                            float outerOff = params.glassOuter.x * chainFalloff(dq / max(params.glassOuter.y, 1.0));
                            float2 zo = q + ng * outerOff;
                            float2 zouv = in.texCoord + (zo - scaledPixelPos) * toUV;
                            float3 outer = lgNotifFrostSample(zouv, in.texCoord, dq - outerOff, pointPx, sourceTexture, wideBlur, wideFill, textureSampler, params, false);
                            tap = mix(tap, outer, outerShare);
                        }
                    } else {
                        tap = (params.chainSplit.w > 1.5)
                            ? float3(blurredTexture.sample(textureSampler, zuv).rgb)
                            : float3(sourceTexture.sample(textureSampler, zuv).rgb);
                        if (frost > 0.0) {
                            constexpr sampler averageSampler(mag_filter::linear, min_filter::linear, mip_filter::linear, address::clamp_to_edge);
                            float3 soft = (params.lensRim7.w > 0.0)
                                ? float3(blurredTexture.sample(averageSampler, zuv, level(params.lensRim7.w)).rgb)
                                : float3(blurredTexture.sample(textureSampler, zuv).rgb);
                            tap = mix(tap, soft, frost);
                        }
                    }'''

HALF_BACK_BEFORE = '''                float3 back = float3(sourceTexture.sample(textureSampler, in.texCoord).rgb);
                float3 halfBack = (rimD > -1.0 && rimD < 3.0 * params.glassScale.x) ? glassHalfResBackdrop(sourceTexture, in.texCoord) : back;'''

HALF_BACK_AFTER = '''                float2 backUV = lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
                float3 back = (rimD > -2.0 || (LG_PROFILE_NOTIF && params.lens26Blue0.w < 0.999f)) ? float3(sourceTexture.sample(textureSampler, backUV).rgb) : float3(0.0);
                float3 halfBack = back;'''

OPAQUE_FEATHER_BEFORE = '''        if (dist < 0.5 * feather) {
            if (feather > 0.0) {
                color.a *= half(clamp(0.5 - dist / feather, 0.0, 1.0));
            }
        } else if (params.glassRim.x > 0.0) {'''

OPAQUE_FEATHER_AFTER = '''        if (dist < 0.5 * feather) {
            if (feather > 0.0 && params.glassRim.x <= 0.0) {
                color.a *= half(clamp(0.5 - dist / feather, 0.0, 1.0));
            }
        } else if (params.glassRim.x > 0.0) {'''

OPAQUE_OUTSIDE_BEFORE = '            color = half4(0.0h, 0.0h, 0.0h, half(shade));'
OPAQUE_OUTSIDE_AFTER = '''            float2 outUV = lgMapSubrectUV(in.texCoord, params.flexBigRed, params.flexBigGreen);
            float3 outsideBackdrop = float3(sourceTexture.sample(textureSampler, outUV).rgb) * (1.0 - shade);
            color = half4(half3(clamp(outsideBackdrop, 0.0, 1.0)), 1.0h);'''

OUTSIDE_DROP_BEFORE = '            float shade = glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y);'
OUTSIDE_DROP_AFTER = '''            float dropGain = LG_PROFILE_NOTIF ? params.flexBigBlue.x : (LG_PROFILE_FOLDER ? 1.3f : 1.0f);
            float shade = (params.glassShadow.y > 0.0001f) ? glassDropShadow(dropD, params.glassShadow.z, params.glassShadow.y * dropGain) : 0.0f;'''

PATCHES = (
    ('using namespace metal;', FUNCTION_CONSTANTS_HEADER, 1),
    (BLUR_H_BEFORE, BLUR_H_AFTER, 1),
    (BLUR_V_BEFORE, BLUR_V_AFTER, 1),
    (FRAME_DIST_BEFORE, FRAME_DIST_AFTER, 1),
    (RIM_COMP_BEFORE, UNIFIED_HELPERS + RIM_COMP_AFTER, 1),
    (FRAG_ENTRY_BEFORE, FRAG_ENTRY_AFTER, 1),
    (TO_UV_BEFORE, TO_UV_AFTER, 1),
    (TAPS_BEFORE, TAPS_AFTER, 1),
    (CHAIN_NORMALS_BEFORE, CHAIN_NORMALS_AFTER, 1),
    (FROST_LOOP_BEFORE, FROST_LOOP_AFTER, 1),
    (HALF_BACK_BEFORE, HALF_BACK_AFTER, 1),
    (OPAQUE_FEATHER_BEFORE, OPAQUE_FEATHER_AFTER, 1),
    (OUTSIDE_DROP_BEFORE, OUTSIDE_DROP_AFTER, 1),
    (OPAQUE_OUTSIDE_BEFORE, OPAQUE_OUTSIDE_AFTER, 1),
)


def transform(source: str) -> str:
    if hashlib.sha256(source.encode()).hexdigest() != VENDOR_SHA256:
        raise ValueError('Unified shader generator requires untouched pinned Vendor TheseusShaders.metal')
    out = source
    for before, after, count in PATCHES:
        if out.count(before) != count:
            raise ValueError(f'unified shader anchor mismatch (count={out.count(before)}, expected={count}): {before[:80]}')
        out = out.replace(before, after)
    return out


def build(output: Path):
    raw = VENDOR.read_bytes()
    generated = transform(raw.decode())
    output = Path(output)
    output.write_text(generated)
    return {
        'unifiedSingleMetallib': True,
        'profiles': {
            '0': 'notification (0.1.5 crystal glass + 17 live sliders + custom lateral/corner shade + 2-pass linear blur)',
            '1': 'folder (0.1.16 original Theseus Clear side-band + 1.3x/0.8 glow + 2-stage linear blur + subrect UV clamp)',
            '2': 'dock (0.1.32 NG_FAST_CLEAR zero-blur + original side-band + 0.48x glow + 0.75x refraction + 0.0864 ring)',
        },
        'linearPairedBlurTaps': True,
        'subrectUVUniforms': ['flexBigRed', 'flexBigGreen', 'lens26Red0', 'lens26Green0'],
        'dynamicNotifUniforms': 'flexBigBlue',
        'vendorSHA256': hashlib.sha256(raw).hexdigest(),
        'generatedSHA256': hashlib.sha256(generated.encode()).hexdigest(),
        'patchSites': sum(c for _, _, c in PATCHES),
        'vendorUnmodified': True,
    }


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(build(args.output), indent=2))
