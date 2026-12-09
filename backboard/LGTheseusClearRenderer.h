#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <simd/simd.h>
#include <stddef.h>
#include <stdint.h>
#include "LGGlassIPC.h"
#include "LGGlassPrefs.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LGTheseusBlurParams {
    simd_float2 texelSize;
    int32_t blurRadius;
    int32_t encodedAverage;
} LGTheseusBlurParams;

typedef struct LGTheseusQuadVertex {
    simd_float2 position;
    simd_float2 texCoord;
} LGTheseusQuadVertex;

typedef struct LGTheseusMergeShape {
    simd_float2 center;
    simd_float2 halfSize;
    float cornerRadius;
    float pad0;
    float pad1;
    float pad2;
} LGTheseusMergeShape;

typedef struct LGTheseusGlassParams {
    simd_float2 viewSize;
    float cornerRadius;
    float opacity;
    float edgeWidth;
    float iorFactor;
    float luminanceLift;
    float rimGlow;
    float lensRiseStart;
    float lensRiseEnd;
    float specularIntensity;
    float specularFocus;
    float lensFrost;
    float lensContour;
    float oppositeFalloff;
    float chromaticSpread;
    float mirrorMode;
    float bodyPole;
    simd_float2 stretchScale;
    simd_float2 shapePadding;
    float interiorSharpness;
    float magCenterY;
    simd_float4 tint;
    simd_float4 farSpecularColor;
    simd_float4 nearSpecularColor;
    simd_float4 tintWeights;
    simd_float4 mergeParams;
    simd_float4 lensLight;
    simd_float4 lensFall;
    simd_float4 bodyParams;
    simd_float4 tintParams;
    simd_float4 lensRim;
    simd_float4 lensRim2;
    simd_float4 lensRim3;
    simd_float4 lensRim4;
    simd_float4 lensRim5;
    simd_float4 lensRim6;
    simd_float4 lensRim7;
    simd_float4 lensRim8;
    simd_float4 lensRim9;
    simd_float4 shapeEdge;
    simd_float4 chainWarp;
    simd_float4 chainItems;
    simd_float4 chainSplit;
    simd_float4 chainInner;
    simd_float4 tintModel;
    simd_float4 glassRim;
    simd_float4 glassShadow;
    simd_float4 glassHighlight;
    simd_float4 glassScale;
    simd_float4 glassBlur;
    simd_float4 glassBlurOpacity;
    simd_float4 glassBlurSigma;
    simd_float4 glassFace;
    simd_float4 glassFaceFill;
    simd_float4 glassOuter;
    simd_float4 glassTintRed;
    simd_float4 glassTintGreen;
    simd_float4 glassTintBlue;
    simd_float4 bodyCurve[4];
    simd_float4 bodyCurveInfo;
    simd_float4 lens26;
    simd_float4 lens26Face;
    simd_float4 lens26BlurDistance;
    simd_float4 lens26BlurOpacity;
    simd_float4 lens26Blur;
    simd_float4 lens26Aberration;
    simd_float4 lens26AberrationAngle;
    simd_float4 lens26Shadow;
    simd_float4 lens26ShadowOffset;
    simd_float4 lens26Key0;
    simd_float4 lens26Key1;
    simd_float4 lens26Line;
    simd_float4 lens26Red0;
    simd_float4 lens26Green0;
    simd_float4 lens26Blue0;
    simd_float4 lens26Red1;
    simd_float4 lens26Green1;
    simd_float4 lens26Blue1;
    simd_float4 lens26Items;
    simd_float4 flexGlow;
    simd_float4 flexGlowCenter;
    simd_float4 flexBigRed;
    simd_float4 flexBigGreen;
    simd_float4 flexBigBlue;
} LGTheseusGlassParams;

#ifdef __cplusplus
static_assert(sizeof(LGTheseusBlurParams) == 16, "GaussianBlurParams must be 16 bytes");
static_assert(sizeof(LGTheseusQuadVertex) == 16, "QuadVertex must be 16 bytes");
static_assert(sizeof(LGTheseusMergeShape) == 32, "MergeShape must be 32 bytes");
static_assert(offsetof(LGTheseusGlassParams, tint) == 96, "GlassParams.tint must be at offset 96");
static_assert(sizeof(LGTheseusGlassParams) == 1152, "GlassParams must be 1152 bytes");
#endif

// LG_SURFACE_MAPPING_BEGIN
#if defined(__clang__)
#if __has_feature(nullability)
#define LG_NULLABLE _Nullable
#else
#define LG_NULLABLE
#endif
#else
#define LG_NULLABLE
#endif

typedef enum LGTheseusSurfaceStatus {
    LGTheseusSurfaceInvalid,
    LGTheseusSurfaceNeedsRegion,
    LGTheseusSurfaceLocal
} LGTheseusSurfaceStatus;

typedef struct LGSurfaceRect {
    uint64_t x, y, w, h;
} LGSurfaceRect;

typedef struct LGTheseusSurfaceMapping {
    float widthPx, heightPx, pixelsPerPoint;
    bool cropSource;
    uint64_t cropX, cropY, cropW, cropH;
    uint64_t dstX, dstY;
    bool coversFullDestination;
    float fullWidthPx, fullHeightPx;
    float clipOffsetX, clipOffsetY;
    bool isClipped;
} LGTheseusSurfaceMapping;

static inline bool LGDockDimensionMatches(uint64_t a, uint64_t b) {
    if (a < 2ULL || b < 2ULL) return false;
    uint64_t diff = a > b ? (a - b) : (b - a);
    uint64_t limit = (a > b ? a : b) / 2ULL;
    return diff <= 128ULL || diff <= limit;
}

static inline LGTheseusSurfaceStatus LGTheseusResolveSurfaceRectsWithOrigin(
    uint64_t srcTexW, uint64_t srcTexH, const LGSurfaceRect * LG_NULLABLE srcRectIn,
    uint64_t dstTexW, uint64_t dstTexH, const LGSurfaceRect * LG_NULLABLE dstRectIn,
    LGGlassProfile profile, bool hasWorldOrigin, int32_t dstWorldX, int32_t dstWorldY,
    const LGGeometryState * LG_NULLABLE geometry, LGTheseusSurfaceMapping * LG_NULLABLE out) {
    if (out) *out = (LGTheseusSurfaceMapping){0, 0, 0, false, 0, 0, 0, 0, 0, 0, false, 0, 0, 0, 0, false};
    if (!srcTexW || !srcTexH || !dstTexW || !dstTexH ||
        srcTexW > 8192ULL || srcTexH > 8192ULL ||
        dstTexW > 8192ULL || dstTexH > 8192ULL) return LGTheseusSurfaceInvalid;

    LGSurfaceRect srcRect = srcRectIn ? *srcRectIn : (LGSurfaceRect){0, 0, srcTexW, srcTexH};
    LGSurfaceRect dstRect = dstRectIn ? *dstRectIn : (LGSurfaceRect){0, 0, dstTexW, dstTexH};
    if (!srcRect.w || !srcRect.h || !dstRect.w || !dstRect.h ||
        srcRect.x > srcTexW || srcRect.w > srcTexW - srcRect.x ||
        srcRect.y > srcTexH || srcRect.h > srcTexH - srcRect.y ||
        dstRect.x > dstTexW || dstRect.w > dstTexW - dstRect.x ||
        dstRect.y > dstTexH || dstRect.h > dstTexH - dstRect.y) return LGTheseusSurfaceInvalid;

    const uint64_t sW = srcRect.w, sH = srcRect.h;
    const uint64_t dW = dstRect.w, dH = dstRect.h;
    const bool exactMatch = (sW == dW && sH == dH);
    const uint64_t diffW = sW >= dW ? (sW - dW) : (dW - sW);
    const uint64_t diffH = sH >= dH ? (sH - dH) : (dH - sH);
    const uint64_t minW = sW < dW ? sW : dW;
    const uint64_t minH = sH < dH ? sH : dH;
    const uint64_t maxW_pair = sW > dW ? sW : dW;
    const uint64_t maxH_pair = sH > dH ? sH : dH;
    const bool closePair = exactMatch || (
        diffW <= 128ULL && diffH <= 128ULL &&
        maxW_pair * 2ULL <= minW * 3ULL && maxH_pair * 2ULL <= minH * 3ULL);
    if (!closePair) return LGTheseusSurfaceNeedsRegion;

    const uint64_t cropW = minW;
    const uint64_t cropH = minH;
    const uint64_t cropX = srcRect.x + (sW - cropW) / 2ULL;
    const uint64_t cropY = srcRect.y + (sH - cropH) / 2ULL;
    const bool cropSource = (cropX != 0ULL || cropY != 0ULL || cropW != srcTexW || cropH != srcTexH);
    const bool coversFullDestination =
        (dstRect.x == 0ULL && dstRect.y == 0ULL && dW == dstTexW && dH == dstTexH);

    float w = (float)dW;
    float h = (float)dH;
    float fullW = w;
    float fullH = h;
    float clipOffX = 0.0f;
    float clipOffY = 0.0f;
    bool isClipped = false;
    float scale = 3.0f;

    if (geometry && geometry->valid) {
        float gw = geometry->widthPt, gh = geometry->heightPt;
        if (!isfinite(gw) || !isfinite(gh) || gw < 1.0f || gh < 1.0f ||
            !isfinite(geometry->cornerRadiusPt) || geometry->cornerRadiusPt < 0.0f)
            return LGTheseusSurfaceInvalid;

        float geomScale = 3.0f;
        if (isfinite(geometry->screenScale) && geometry->screenScale >= 1.0f && geometry->screenScale <= 4.0f) {
            geomScale = geometry->screenScale;
        }

        if (w < 2.0f || h < 2.0f)
            return LGTheseusSurfaceNeedsRegion;
        if (!exactMatch && (sW < 2ULL || sH < 2ULL || dW < 2ULL || dH < 2ULL))
            return LGTheseusSurfaceNeedsRegion;

        // Hard guard against full-screen display framebuffers (portrait or landscape).
        const bool srcFullScreen = (srcTexW >= 1150ULL && srcTexH >= 2400ULL) ||
                                   (srcTexW >= 2400ULL && srcTexH >= 1150ULL);
        const bool dstFullScreen = (dstTexW >= 1150ULL && dstTexH >= 2400ULL) ||
                                   (dstTexW >= 2400ULL && dstTexH >= 1150ULL);
        if (srcFullScreen || dstFullScreen)
            return LGTheseusSurfaceNeedsRegion;

        float maxW = fmaxf(gw * geomScale * 1.35f + 64.0f, 1280.0f);
        float maxH = fmaxf(gh * geomScale * 1.35f + 64.0f, 1280.0f);
        // Active rendered sub-rect must always fit geometry bounds; backing pool
        // textures (e.g. 1354x750 / 1206x318 carrying a 192x192 small folder) are
        // permitted up to 2048px when valid sub-rects are present and not full-screen.
        const bool hasSubRects = (srcRectIn != NULL && dstRectIn != NULL);
        const float maxBackingW = hasSubRects ? fmaxf(maxW, 2048.0f) : maxW;
        const float maxBackingH = hasSubRects ? fmaxf(maxH, 2048.0f) : maxH;
        if (w > maxW || h > maxH ||
            (float)srcTexW > maxBackingW || (float)srcTexH > maxBackingH ||
            (float)dstTexW > maxBackingW || (float)dstTexH > maxBackingH)
            return LGTheseusSurfaceNeedsRegion;

        float sx = w / gw;
        float sy = h / gh;
        float minAxisScale = fminf(sx, sy);
        float maxAxisScale = fmaxf(sx, sy);
        if (!isfinite(minAxisScale) || !isfinite(maxAxisScale) || maxAxisScale < 0.15f)
            return LGTheseusSurfaceNeedsRegion;

        // Without calibrated screen-space worldOrigin, reject degenerate thin slivers.
        // With calibrated worldOrigin, allow valid screen-edge clipped slices down to 2px
        // as long as at least one axis maintains normal geometry scale (or App Library pod).
        const bool isAppLibraryPod = (profile == LGProfileFolder &&
                                      gw >= 140.0f && gw <= 220.0f && fabsf(gw - gh) <= 4.0f);
        const float expectedPodScale = (maxAxisScale > geomScale * 0.55f) ? geomScale : (geomScale * 0.5f);
        const bool singleAxisClip = (minAxisScale < maxAxisScale * 0.96f) && (maxAxisScale >= 0.40f);
        const bool dualAxisPodClip = hasWorldOrigin && isAppLibraryPod &&
                                     (w + 2.0f < gw * expectedPodScale || h + 2.0f < gh * expectedPodScale);

        if (!hasWorldOrigin) {
            if ((w < 16.0f && gw > 8.0f) || (h < 16.0f && gh > 8.0f))
                return LGTheseusSurfaceNeedsRegion;
            if (minAxisScale < 0.15f && (w < 32.0f || h < 32.0f))
                return LGTheseusSurfaceNeedsRegion;
        } else {
            if (w < 16.0f && h < 16.0f && gw > 8.0f && gh > 8.0f)
                return LGTheseusSurfaceNeedsRegion;
            if (!singleAxisClip && !dualAxisPodClip &&
                ((w < 16.0f && gw > 8.0f) || (h < 16.0f && gh > 8.0f)))
                return LGTheseusSurfaceNeedsRegion;
        }

        scale = dualAxisPodClip ? expectedPodScale : fminf(maxAxisScale, geomScale);

        if (singleAxisClip || dualAxisPodClip) {
            float expectedW = gw * scale;
            float expectedH = gh * scale;
            bool clipX = (w + 2.0f < expectedW);
            bool clipY = (h + 2.0f < expectedH);
            if (clipX || clipY) {
                fullW = clipX ? expectedW : w;
                fullH = clipY ? expectedH : h;
                if (clipX) {
                    clipOffX = (hasWorldOrigin && dstWorldX <= 4) ? fmaxf(fullW - w, 0.0f) : 0.0f;
                }
                if (clipY) {
                    clipOffY = (hasWorldOrigin && dstWorldY <= 4) ? fmaxf(fullH - h, 0.0f) : 0.0f;
                }
                isClipped = true;
            }
        }
    } else {
        if (!exactMatch && (sW < 2ULL || sH < 2ULL || dW < 2ULL || dH < 2ULL))
            return LGTheseusSurfaceNeedsRegion;
    }

    if (!isfinite(scale) || scale < 0.15f || scale > 4.0f)
        return LGTheseusSurfaceNeedsRegion;
    if (out) {
        *out = (LGTheseusSurfaceMapping){
            w, h, scale, cropSource, cropX, cropY, cropW, cropH,
            dstRect.x, dstRect.y, coversFullDestination,
            fullW, fullH, clipOffX, clipOffY, isClipped
        };
    }
    return LGTheseusSurfaceLocal;
}

static inline LGTheseusSurfaceStatus LGTheseusResolveSurfaceRects(
    uint64_t srcTexW, uint64_t srcTexH, const LGSurfaceRect * LG_NULLABLE srcRectIn,
    uint64_t dstTexW, uint64_t dstTexH, const LGSurfaceRect * LG_NULLABLE dstRectIn,
    const LGGeometryState * LG_NULLABLE geometry, LGTheseusSurfaceMapping * LG_NULLABLE out) {
    return LGTheseusResolveSurfaceRectsWithOrigin(
        srcTexW, srcTexH, srcRectIn, dstTexW, dstTexH, dstRectIn,
        LGProfileNotification, false, 0, 0, geometry, out);
}

static inline LGTheseusSurfaceStatus LGTheseusResolveSurface(
    uint64_t srcW, uint64_t srcH, uint64_t dstW, uint64_t dstH,
    const LGGeometryState * LG_NULLABLE geometry, LGTheseusSurfaceMapping * LG_NULLABLE out) {
    return LGTheseusResolveSurfaceRects(srcW, srcH, NULL, dstW, dstH, NULL, geometry, out);
}
// LG_SURFACE_MAPPING_END

NS_ASSUME_NONNULL_BEGIN

void LGTheseusBuildParamsForProfile(LGGlassProfile profile,
                                    float widthPx,
                                    float heightPx,
                                    float radiusPt,
                                    float pixelsPerPoint,
                                    bool isDark,
                                    bool continuousCapsule,
                                    bool hasCoarseBlur,
                                    const LGGlassPrefs * _Nullable prefs,
                                    LGTheseusGlassParams *outParams);

void LGTheseusComputeBlurSpecForProfile(LGGlassProfile profile,
                                        float pixelsPerPoint,
                                        const LGGlassPrefs * _Nullable prefs,
                                        int32_t * _Nullable outDetailRadius,
                                        float * _Nullable outDetailSigmaPx,
                                        int32_t * _Nullable outCoarseRadius,
                                        float * _Nullable outCoarseSigmaPx);

void LGTheseusComputeGaussianWeights(int32_t radius, float sigma, float *outWeights);
int32_t LGTheseusComputeLinearBlurTaps(int32_t radius, float sigma, simd_float2 *outTaps);

BOOL LGTheseusRenderMappedForProfile(LGGlassProfile profile,
                                     id<MTLDevice> device,
                                     id<MTLLibrary> _Nullable explicitLibrary,
                                     id<MTLCommandBuffer> commandBuffer,
                                     id<MTLTexture> sourceTexture,
                                     id<MTLTexture> destinationTexture,
                                     NSUInteger origSrcW,
                                     NSUInteger origSrcH,
                                     const LGTheseusSurfaceMapping *mapping,
                                     const LGGeometryState * _Nullable geometry,
                                     bool isDark,
                                     const LGGlassPrefs * _Nullable prefs);

BOOL LGTheseusRenderDockToDestination(id<MTLDevice> device,
                                      id<MTLLibrary> _Nullable explicitLibrary,
                                      id<MTLCommandBuffer> commandBuffer,
                                      id<MTLTexture> sourceTexture,
                                      id<MTLTexture> destinationTexture,
                                      const LGGeometryState * _Nullable geometry,
                                      bool isDark);

BOOL LGTheseusRenderDockToDestinationWithPrefs(id<MTLDevice> device,
                                               id<MTLLibrary> _Nullable explicitLibrary,
                                               id<MTLCommandBuffer> commandBuffer,
                                               id<MTLTexture> sourceTexture,
                                               id<MTLTexture> destinationTexture,
                                               const LGGeometryState * _Nullable geometry,
                                               bool isDark,
                                               const LGGlassPrefs * _Nullable prefs);

void LGTheseusRendererShutdown(void);

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif
