#import "LGTheseusClearRenderer.h"
#include "LGExactCache.h"
#ifndef LG_TESTING
#include "LGEmbeddedShaderMetallib.inc"
#endif
#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>
#import <os/lock.h>
#include <atomic>
#include <math.h>
#include <pthread.h>
#include <string.h>
#include <vector>

namespace {

static constexpr float kTintSpectrum = 0.5f;
static constexpr float kClearFullBlurSigmaPt = 1.31f;
static constexpr float kClearDetailShare = 0.5f;
static constexpr float kClearCoarseShare = 1.0f;
static constexpr float kBlurSoftnessPt = 0.33f;

static os_unfair_lock gRenderLock = OS_UNFAIR_LOCK_INIT;
static id<MTLDevice> gDevice = nil;
static id<MTLLibrary> gEmbeddedLibrary = nil;
static bool gEmbeddedAttempted = false;
static id<MTLBuffer> gQuadBuffer = nil;
static id<MTLBuffer> gZeroMergeBuffer = nil;
static id<MTLTexture> gClear1x1 = nil;
static pthread_key_t gBlurPassKey;
static pthread_key_t gFinalPassKey;
static pthread_key_t gDockPassKey;
static NSMutableDictionary<NSString *, id> *gPipelinesByFormat = nil;

static void ReleaseCFPassDesc(void *ptr) {
    if (ptr) CFRelease(ptr);
}

static void EnsurePassKeysInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pthread_key_create(&gBlurPassKey, ReleaseCFPassDesc);
        pthread_key_create(&gFinalPassKey, ReleaseCFPassDesc);
        pthread_key_create(&gDockPassKey, ReleaseCFPassDesc);
    });
}

static MTLRenderPassDescriptor *ThreadLocalBlurPassDesc(void) {
    EnsurePassKeysInit();
    void *raw = pthread_getspecific(gBlurPassKey);
    if (raw) return (__bridge MTLRenderPassDescriptor *)raw;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pthread_setspecific(gBlurPassKey, (__bridge_retained void *)pass);
    return pass;
}

static MTLRenderPassDescriptor *ThreadLocalFinalPassDesc(void) {
    EnsurePassKeysInit();
    void *raw = pthread_getspecific(gFinalPassKey);
    if (raw) return (__bridge MTLRenderPassDescriptor *)raw;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pthread_setspecific(gFinalPassKey, (__bridge_retained void *)pass);
    return pass;
}

static MTLRenderPassDescriptor *ThreadLocalDockPassDesc(void) {
    EnsurePassKeysInit();
    void *raw = pthread_getspecific(gDockPassKey);
    if (raw) return (__bridge MTLRenderPassDescriptor *)raw;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pthread_setspecific(gDockPassKey, (__bridge_retained void *)pass);
    return pass;
}

struct PipelineSet {
    id<MTLRenderPipelineState> blurH;
    id<MTLRenderPipelineState> blurV;
    id<MTLRenderPipelineState> compositeNotif;
    id<MTLRenderPipelineState> compositeFolder;
    id<MTLRenderPipelineState> compositeDock;
};

struct RenderUniformSet {
    LGTheseusGlassParams glass;
    int32_t detailRadius;
    float detailSigma;
    int32_t coarseRadius;
    float coarseSigma;
};

struct CachedWeights {
    int32_t radius;
    float sigma;
    int32_t pairCount;
    id<MTLBuffer> buffer;
};

struct CachedDockUniformBuffer {
    bool valid;
    LGRenderUniformKey key;
    uint64_t used;
    id<MTLBuffer> buffer;
};

struct PooledTexture {
    NSUInteger width;
    NSUInteger height;
    MTLPixelFormat format;
    bool inUse;
    uint64_t lastUsed;
    id<MTLTexture> texture;
};

struct ActiveCmdScratch {
    uintptr_t cmdKey;
    uint64_t entryId;
    NSUInteger width;
    NSUInteger height;
    MTLPixelFormat format;
    id<MTLTexture> texA;
    id<MTLTexture> texB;
    id<MTLTexture> texC;
};

static std::vector<CachedWeights> *gWeightsCache = nullptr;
static std::vector<PooledTexture> *gTexturePool = nullptr;
static std::vector<ActiveCmdScratch> *gActiveCmdScratch = nullptr;
static LGExactCache<LGRenderUniformKey, RenderUniformSet, 64> gUniformCache;
static CachedDockUniformBuffer gDockUniformBuffers[4] = {};
static uint64_t gDockUniformSeq = 0;
static PipelineSet gLastPipelines{};
static id<MTLLibrary> gPipelineLibrary = nil;
static MTLPixelFormat gLastScratchFormat = MTLPixelFormatInvalid;
static MTLPixelFormat gLastDestFormat = MTLPixelFormatInvalid;
static uint64_t gPoolFrameSeq = 0;
static uint64_t gCmdScratchSeq = 0;
static std::atomic<uint64_t> gRendererEpoch{1};
static pthread_key_t gThreadFastCacheKey;
static constexpr size_t kMaxPoolTextures = 48;
static constexpr size_t kMaxActiveCmdEntries = 32;

struct TLRenderFastCache {
    uint64_t epoch = 0;
    uintptr_t deviceKey = 0;
    uintptr_t explicitLibKey = 0;
    MTLPixelFormat scratchFormat = MTLPixelFormatInvalid;
    MTLPixelFormat destFormat = MTLPixelFormatInvalid;
    PipelineSet pipes{};
    id<MTLBuffer> quadBuffer = nil;
    id<MTLBuffer> zeroMergeBuffer = nil;
    id<MTLTexture> clearTex = nil;
    LGExactCache<LGRenderUniformKey, RenderUniformSet, 32> uniforms;
};

static void ReleaseTLRenderFastCache(void *ptr) {
    delete static_cast<TLRenderFastCache *>(ptr);
}

static TLRenderFastCache *ThreadLocalRenderFastCache(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pthread_key_create(&gThreadFastCacheKey, ReleaseTLRenderFastCache);
    });
    auto *cache = static_cast<TLRenderFastCache *>(pthread_getspecific(gThreadFastCacheKey));
    if (!cache) {
        cache = new TLRenderFastCache();
        pthread_setspecific(gThreadFastCacheKey, cache);
    }
    return cache;
}

struct ScopedUnfairLock {
    os_unfair_lock *lock;
    explicit ScopedUnfairLock(os_unfair_lock *l) : lock(l) { os_unfair_lock_lock(lock); }
    ~ScopedUnfairLock() { os_unfair_lock_unlock(lock); }
};

static NSUInteger BucketSize64(NSUInteger dim) {
    if (dim < 64u) return 64u;
    return (dim + 63u) & ~(NSUInteger)63u;
}

static void ClearDockUniformBuffersLocked(void) {
    for (auto &slot : gDockUniformBuffers) {
        slot.valid = false;
        slot.used = 0;
        slot.buffer = nil;
    }
    gDockUniformSeq = 0;
}

static void ResetDeviceCacheLocked(id<MTLDevice> device) {
    if (gDevice == device) return;
    gRendererEpoch.fetch_add(1, std::memory_order_release);
    gDevice = device;
    gEmbeddedLibrary = nil;
    gEmbeddedAttempted = false;
    gQuadBuffer = nil;
    gZeroMergeBuffer = nil;
    gClear1x1 = nil;
    gPipelinesByFormat = [NSMutableDictionary dictionary];
    gUniformCache.clear();
    ClearDockUniformBuffersLocked();
    gLastPipelines = {};
    gPipelineLibrary = nil;
    gLastScratchFormat = gLastDestFormat = MTLPixelFormatInvalid;
    if (gWeightsCache) gWeightsCache->clear();
    if (gTexturePool) gTexturePool->clear();
    if (gActiveCmdScratch) gActiveCmdScratch->clear();
    gPoolFrameSeq = 0;
}

static id<MTLLibrary> EnsureLibraryLocked(id<MTLDevice> device, id<MTLLibrary> explicitLibrary) {
    if (explicitLibrary) return explicitLibrary;
    if (gEmbeddedLibrary) return gEmbeddedLibrary;
    if (gEmbeddedAttempted) return nil;
    gEmbeddedAttempted = true;
#ifndef LG_TESTING
    dispatch_data_t data = dispatch_data_create(kLGEmbeddedMetallib, kLGEmbeddedMetallibSize,
                                                nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    NSError *err = nil;
    gEmbeddedLibrary = [device newLibraryWithData:data error:&err];
#else
    (void)device;
#endif
    return gEmbeddedLibrary;
}

static id<MTLBuffer> EnsureQuadBufferLocked(id<MTLDevice> device) {
    if (gQuadBuffer) return gQuadBuffer;
    static const LGTheseusQuadVertex verts[4] = {
        { simd_make_float2(-1.0f, -1.0f), simd_make_float2(0.0f, 1.0f) },
        { simd_make_float2( 1.0f, -1.0f), simd_make_float2(1.0f, 1.0f) },
        { simd_make_float2(-1.0f,  1.0f), simd_make_float2(0.0f, 0.0f) },
        { simd_make_float2( 1.0f,  1.0f), simd_make_float2(1.0f, 0.0f) },
    };
    gQuadBuffer = [device newBufferWithBytes:verts
                                      length:sizeof(verts)
                                     options:MTLResourceStorageModeShared];
    return gQuadBuffer;
}

static id<MTLBuffer> EnsureZeroMergeBufferLocked(id<MTLDevice> device) {
    if (gZeroMergeBuffer) return gZeroMergeBuffer;
    static const LGTheseusMergeShape kZeroMergeShapes[8] = {};
    gZeroMergeBuffer = [device newBufferWithBytes:kZeroMergeShapes
                                           length:sizeof(kZeroMergeShapes)
                                          options:MTLResourceStorageModeShared];
    return gZeroMergeBuffer;
}

static id<MTLTexture> EnsureClearTextureLocked(id<MTLDevice> device) {
    if (gClear1x1) return gClear1x1;
    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:1
                                                          height:1
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (!tex) return nil;
    uint32_t zero = 0;
    [tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&zero bytesPerRow:4];
    gClear1x1 = tex;
    return gClear1x1;
}

static id<MTLRenderPipelineState> BuildPipeline(id<MTLDevice> device,
                                                id<MTLFunction> vert,
                                                id<MTLFunction> frag,
                                                MTLPixelFormat format,
                                                BOOL blending) {
    if (!vert || !frag) return nil;
    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.vertexFunction = vert;
    desc.fragmentFunction = frag;
    desc.colorAttachments[0].pixelFormat = format;
    if (blending) {
        desc.colorAttachments[0].blendingEnabled = YES;
        desc.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        desc.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
        desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    } else {
        desc.colorAttachments[0].blendingEnabled = NO;
    }
    NSError *err = nil;
    return [device newRenderPipelineStateWithDescriptor:desc error:&err];
}

static id<MTLFunction> MakeProfiledFragment(id<MTLLibrary> library, int profileValue) {
    MTLFunctionConstantValues *fc = [[MTLFunctionConstantValues alloc] init];
    [fc setConstantValue:&profileValue type:MTLDataTypeInt atIndex:0];
    NSError *err = nil;
    id<MTLFunction> fn = [library newFunctionWithName:@"glassRenderFragment"
                                       constantValues:fc
                                                error:&err];
    if (!fn) {
        fn = [library newFunctionWithName:@"glassRenderFragment"];
    }
    return fn;
}

static bool EnsurePipelinesLocked(id<MTLDevice> device,
                                  id<MTLLibrary> library,
                                  MTLPixelFormat scratchFormat,
                                  MTLPixelFormat destFormat,
                                  PipelineSet *out) {
    if (gPipelineLibrary == library &&
        gLastScratchFormat == scratchFormat &&
        gLastDestFormat == destFormat &&
        gLastPipelines.blurH && gLastPipelines.blurV &&
        gLastPipelines.compositeNotif && gLastPipelines.compositeFolder &&
        gLastPipelines.compositeDock) {
        *out = gLastPipelines;
        return true;
    }
    NSString *key = [NSString stringWithFormat:@"%p:%lu:%lu",
                     (__bridge void *)library,
                     (unsigned long)scratchFormat,
                     (unsigned long)destFormat];
    NSArray *cached = gPipelinesByFormat[key];
    if (cached.count == 5) {
        out->blurH = cached[0];
        out->blurV = cached[1];
        out->compositeNotif = cached[2];
        out->compositeFolder = cached[3];
        out->compositeDock = cached[4];
        gPipelineLibrary = library;
        gLastScratchFormat = scratchFormat;
        gLastDestFormat = destFormat;
        gLastPipelines = *out;
        return true;
    }

    id<MTLFunction> vert = [library newFunctionWithName:@"vertexPassthrough"];
    id<MTLFunction> blurH = [library newFunctionWithName:@"gaussianBlurHorizontal"];
    id<MTLFunction> blurV = [library newFunctionWithName:@"gaussianBlurVertical"];
    id<MTLFunction> fragNotif = MakeProfiledFragment(library, (int)LGProfileNotification);
    id<MTLFunction> fragFolder = MakeProfiledFragment(library, (int)LGProfileFolder);
    id<MTLFunction> fragDock = MakeProfiledFragment(library, (int)LGProfileDock);
    if (!vert || !blurH || !blurV || !fragNotif || !fragFolder || !fragDock) return false;

    out->blurH = BuildPipeline(device, vert, blurH, scratchFormat, NO);
    out->blurV = BuildPipeline(device, vert, blurV, scratchFormat, NO);
    out->compositeNotif = BuildPipeline(device, vert, fragNotif, destFormat, NO);
    out->compositeFolder = BuildPipeline(device, vert, fragFolder, destFormat, NO);
    // Dock shader writes exact (0,0,0,0) outside rounded pill and (rgb,1) inside;
    // disabling blending eliminates TBDR read-modify-write and makes DontCare load safe.
    out->compositeDock = BuildPipeline(device, vert, fragDock, destFormat, NO);
    if (!out->blurH || !out->blurV || !out->compositeNotif ||
        !out->compositeFolder || !out->compositeDock) return false;

    gPipelinesByFormat[key] = @[out->blurH, out->blurV, out->compositeNotif,
                                out->compositeFolder, out->compositeDock];
    gPipelineLibrary = library;
    gLastScratchFormat = scratchFormat;
    gLastDestFormat = destFormat;
    gLastPipelines = *out;
    return true;
}

static id<MTLBuffer> WeightsBufferLocked(id<MTLDevice> device, int32_t radius, float sigma, int32_t *outPairCount) {
    if (!gWeightsCache) gWeightsCache = new std::vector<CachedWeights>();
    for (const auto &entry : *gWeightsCache) {
        if (entry.radius == radius && fabsf(entry.sigma - sigma) < 1e-5f) {
            if (outPairCount) *outPairCount = entry.pairCount;
            return entry.buffer;
        }
    }
    int32_t clamped = radius > 32 ? 32 : (radius < 0 ? 0 : radius);
    int32_t maxPairs = clamped > 0 ? ((clamped + 1) / 2) : 0;
    std::vector<simd_float2> taps((size_t)(maxPairs + 1), simd_make_float2(0.0f, 0.0f));
    int32_t pairCount = LGTheseusComputeLinearBlurTaps(clamped, sigma, taps.data());
    id<MTLBuffer> buf = [device newBufferWithBytes:taps.data()
                                            length:(size_t)(pairCount + 1) * sizeof(simd_float2)
                                           options:MTLResourceStorageModeShared];
    if (!buf) return nil;
    if (gWeightsCache->size() >= 24) gWeightsCache->erase(gWeightsCache->begin());
    gWeightsCache->push_back({radius, sigma, pairCount, buf});
    if (outPairCount) *outPairCount = pairCount;
    return buf;
}

static id<MTLTexture> CheckoutBucketedScratchLocked(id<MTLDevice> device,
                                                    NSUInteger minWidth,
                                                    NSUInteger minHeight,
                                                    MTLPixelFormat format,
                                                    bool exactBucket = false) {
    if (!gTexturePool) gTexturePool = new std::vector<PooledTexture>();
    const NSUInteger bw = BucketSize64(minWidth);
    const NSUInteger bh = BucketSize64(minHeight);
    ++gPoolFrameSeq;

    PooledTexture *best = nullptr;
    NSUInteger bestArea = NSUIntegerMax;
    for (auto &slot : *gTexturePool) {
        bool dimsMatch = exactBucket
            ? (slot.width == bw && slot.height == bh)
            : (slot.width >= bw && slot.height >= bh &&
               slot.width <= bw + 256u && slot.height <= bh + 256u);
        if (!slot.inUse && slot.format == format && dimsMatch) {
            NSUInteger area = slot.width * slot.height;
            if (area < bestArea) {
                bestArea = area;
                best = &slot;
            }
        }
    }
    if (best) {
        best->inUse = true;
        best->lastUsed = gPoolFrameSeq;
        return best->texture;
    }

    if (gTexturePool->size() >= kMaxPoolTextures) {
        size_t evictIdx = SIZE_MAX;
        uint64_t oldest = UINT64_MAX;
        for (size_t i = 0; i < gTexturePool->size(); ++i) {
            if (!(*gTexturePool)[i].inUse && (*gTexturePool)[i].lastUsed < oldest) {
                oldest = (*gTexturePool)[i].lastUsed;
                evictIdx = i;
            }
        }
        if (evictIdx != SIZE_MAX) {
            gTexturePool->erase(gTexturePool->begin() + (ptrdiff_t)evictIdx);
        }
    }

    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                           width:bw
                                                          height:bh
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    desc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (!tex) return nil;
    if (gTexturePool->size() < kMaxPoolTextures) {
        gTexturePool->push_back({bw, bh, format, true, gPoolFrameSeq, tex});
    }
    return tex;
}

static void CheckinScratchLocked(id<MTLTexture> t0, id<MTLTexture> t1, id<MTLTexture> t2) {
    if (!gTexturePool) return;
    for (auto &slot : *gTexturePool) {
        if ((t0 && slot.texture == t0) ||
            (t1 && slot.texture == t1) ||
            (t2 && slot.texture == t2)) {
            slot.inUse = false;
        }
    }
}

static void ReleaseActiveCmdScratch(uint64_t entryId, id<MTLTexture> t0, id<MTLTexture> t1, id<MTLTexture> t2) {
    ScopedUnfairLock guard(&gRenderLock);
    if (gActiveCmdScratch && entryId) {
        for (size_t i = 0; i < gActiveCmdScratch->size(); ++i) {
            if ((*gActiveCmdScratch)[i].entryId == entryId) {
                gActiveCmdScratch->erase(gActiveCmdScratch->begin() + (ptrdiff_t)i);
                break;
            }
        }
    }
    CheckinScratchLocked(t0, t1, t2);
}

static RenderUniformSet BuildRenderUniformSet(const LGRenderUniformKey &k) {
    RenderUniformSet out{};
    if (k.profile == LGProfileNotification) {
        LGTheseusComputeBlurSpecForProfile(LGProfileNotification, k.blurScale, &k.prefs,
                                           nullptr, nullptr, &out.coarseRadius, &out.coarseSigma);
        out.detailRadius = 0;
        out.detailSigma = 0.0f;
        LGTheseusBuildParamsForProfile(LGProfileNotification, k.width, k.height, k.radius,
                                       k.scale, k.isDark, k.continuousCapsule,
                                       out.coarseRadius > 0, &k.prefs, &out.glass);
    } else if (k.profile == LGProfileFolder) {
        LGTheseusComputeBlurSpecForProfile(LGProfileFolder, k.blurScale, &k.prefs,
                                           nullptr, nullptr,
                                           &out.coarseRadius, &out.coarseSigma);
        out.detailRadius = 0;
        out.detailSigma = 0.0f;
        LGTheseusBuildParamsForProfile(LGProfileFolder, k.width, k.height, k.radius,
                                       k.scale, k.isDark, k.continuousCapsule,
                                       out.coarseRadius > 0, &k.prefs, &out.glass);
    } else {
        out.detailRadius = 0;
        out.detailSigma = 0.0f;
        out.coarseRadius = 0;
        out.coarseSigma = 0.0f;
        LGTheseusBuildParamsForProfile(LGProfileDock, k.width, k.height, k.radius,
                                       k.scale, k.isDark, k.continuousCapsule,
                                       false, &k.prefs, &out.glass);
    }
    return out;
}

static id<MTLBuffer> EnsureDockUniformBufferLocked(id<MTLDevice> device,
                                                   const LGRenderUniformKey &key,
                                                   LGTheseusGlassParams *outFallback) {
    for (auto &slot : gDockUniformBuffers) {
        if (slot.valid && slot.buffer && slot.key == key) {
            slot.used = ++gDockUniformSeq;
            return slot.buffer;
        }
    }
    const RenderUniformSet &set = gUniformCache.get(key, BuildRenderUniformSet);
    if (outFallback) *outFallback = set.glass;

    CachedDockUniformBuffer *victim = &gDockUniformBuffers[0];
    for (auto &slot : gDockUniformBuffers) {
        if (!slot.valid || !slot.buffer) {
            victim = &slot;
            break;
        }
        if (slot.used < victim->used) victim = &slot;
    }
    id<MTLBuffer> buf = [device newBufferWithBytes:&set.glass
                                            length:sizeof(set.glass)
                                           options:MTLResourceStorageModeShared];
    if (!buf) return nil;
    victim->valid = true;
    victim->key = key;
    victim->used = ++gDockUniformSeq;
    victim->buffer = buf;
    return buf;
}

static bool EncodeSubrectBlurPass(id<MTLCommandBuffer> commandBuffer,
                                  id<MTLRenderPipelineState> pipeline,
                                  id<MTLTexture> srcTex,
                                  id<MTLTexture> dstTex,
                                  NSUInteger outW,
                                  NSUInteger outH,
                                  float u0, float v0, float u1, float v1,
                                  simd_float4 uvBounds,
                                  simd_float2 texelSize,
                                  id<MTLBuffer> tapsBuffer,
                                  int32_t pairCount) {
    if (!srcTex || !dstTex || !outW || !outH) return false;
    MTLRenderPassDescriptor *pass = ThreadLocalBlurPassDesc();
    pass.colorAttachments[0].texture = dstTex;
    id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:pass];
    pass.colorAttachments[0].texture = nil;
    if (!enc) return false;

    MTLViewport vp = { 0.0, 0.0, (double)outW, (double)outH, 0.0, 1.0 };
    [enc setViewport:vp];

    const LGTheseusQuadVertex verts[4] = {
        { simd_make_float2(-1.0f, -1.0f), simd_make_float2(u0, v1) },
        { simd_make_float2( 1.0f, -1.0f), simd_make_float2(u1, v1) },
        { simd_make_float2(-1.0f,  1.0f), simd_make_float2(u0, v0) },
        { simd_make_float2( 1.0f,  1.0f), simd_make_float2(u1, v0) },
    };
    LGTheseusBlurParams blurParams;
    blurParams.texelSize = texelSize;
    blurParams.blurRadius = pairCount;
    blurParams.encodedAverage = 1;

    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:verts length:sizeof(verts) atIndex:0];
    [enc setFragmentTexture:srcTex atIndex:0];
    [enc setFragmentBytes:&blurParams length:sizeof(blurParams) atIndex:0];
    [enc setFragmentBuffer:tapsBuffer offset:0 atIndex:1];
    [enc setFragmentBytes:&uvBounds length:sizeof(uvBounds) atIndex:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return true;
}

} // namespace

void LGTheseusComputeBlurSpecForProfile(LGGlassProfile profile,
                                        float pixelsPerPoint,
                                        const LGGlassPrefs *prefs,
                                        int32_t *outDetailRadius,
                                        float *outDetailSigmaPx,
                                        int32_t *outCoarseRadius,
                                        float *outCoarseSigmaPx) {
    float scale = fminf(fmaxf(pixelsPerPoint, 0.25f), 4.0f);
    if (profile == LGProfileDock) {
        if (outDetailRadius) *outDetailRadius = 0;
        if (outDetailSigmaPx) *outDetailSigmaPx = 0.0f;
        if (outCoarseRadius) *outCoarseRadius = 0;
        if (outCoarseSigmaPx) *outCoarseSigmaPx = 0.0f;
        return;
    }

    if (profile == LGProfileNotification) {
        LGGlassPrefs p = prefs ? *prefs : LGDefaultPrefs();
        LGSanitizePrefs(&p);
        float fullSigmaPt = LGPrefsBlurSigmaPt(&p) * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
        if (fullSigmaPt <= 0.01f) {
            if (outDetailRadius) *outDetailRadius = 0;
            if (outDetailSigmaPx) *outDetailSigmaPx = 0.0f;
            if (outCoarseRadius) *outCoarseRadius = 0;
            if (outCoarseSigmaPx) *outCoarseSigmaPx = 0.0f;
            return;
        }
        float coarseSigmaPt = hypotf(fullSigmaPt * kClearCoarseShare, kBlurSoftnessPt);
        float coarseSigmaPx = coarseSigmaPt * scale;
        int32_t coarseRadius = (int32_t)ceilf(coarseSigmaPx * 2.5f);
        if (coarseRadius < 1) coarseRadius = 1;
        if (coarseRadius > 24) coarseRadius = 24;
        float coarseEffectiveSigma = fmaxf(coarseSigmaPx, 0.01f);
        if (outDetailRadius) *outDetailRadius = 0;
        if (outDetailSigmaPx) *outDetailSigmaPx = 0.0f;
        if (outCoarseRadius) *outCoarseRadius = coarseRadius;
        if (outCoarseSigmaPx) *outCoarseSigmaPx = coarseEffectiveSigma;
        return;
    }

    // LGProfileFolder: unified single-stage 2-pass linear-paired blur (matches Notification 27)
    LGGlassPrefs p = prefs ? *prefs : LGDefaultPrefs();
    LGSanitizePrefs(&p);
    float fullSigmaPt = LGPrefsFolderBlurSigmaPt(&p) * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
    if (fullSigmaPt <= 0.01f) {
        if (outDetailRadius) *outDetailRadius = 0;
        if (outDetailSigmaPx) *outDetailSigmaPx = 0.0f;
        if (outCoarseRadius) *outCoarseRadius = 0;
        if (outCoarseSigmaPx) *outCoarseSigmaPx = 0.0f;
        return;
    }
    float coarseSigmaPt = hypotf(fullSigmaPt * kClearCoarseShare, kBlurSoftnessPt);
    float coarseSigmaPx = coarseSigmaPt * scale;
    int32_t coarseRadius = (int32_t)ceilf(coarseSigmaPx * 2.5f);
    if (coarseRadius < 1) coarseRadius = 1;
    if (coarseRadius > 24) coarseRadius = 24;
    float coarseEffectiveSigma = fmaxf(coarseSigmaPx, 0.01f);

    if (outDetailRadius) *outDetailRadius = 0;
    if (outDetailSigmaPx) *outDetailSigmaPx = 0.0f;
    if (outCoarseRadius) *outCoarseRadius = coarseRadius;
    if (outCoarseSigmaPx) *outCoarseSigmaPx = coarseEffectiveSigma;
}

void LGTheseusComputeGaussianWeights(int32_t radius, float sigma, float *outWeights) {
    if (!outWeights) return;
    if (radius <= 0 || sigma <= 0.0f || !isfinite(sigma)) {
        outWeights[0] = 1.0f;
        return;
    }
    float invTwoSigmaSq = 1.0f / (2.0f * sigma * sigma);
    for (int32_t i = 0; i <= radius; ++i) {
        float x = (float)i;
        outWeights[i] = expf(-(x * x) * invTwoSigmaSq);
    }
    float sum = outWeights[0];
    for (int32_t i = 1; i <= radius; ++i) sum += outWeights[i] * 2.0f;
    float invSum = sum > 0.0f ? (1.0f / sum) : 1.0f;
    for (int32_t i = 0; i <= radius; ++i) outWeights[i] *= invSum;
}

int32_t LGTheseusComputeLinearBlurTaps(int32_t radius, float sigma, simd_float2 *outTaps) {
    if (!outTaps) return 0;
    if (radius <= 0 || sigma <= 0.0f || !isfinite(sigma)) {
        outTaps[0] = simd_make_float2(0.0f, 1.0f);
        return 0;
    }
    int32_t clamped = radius > 32 ? 32 : radius;
    float w[33] = {};
    LGTheseusComputeGaussianWeights(clamped, sigma, w);
    outTaps[0] = simd_make_float2(0.0f, w[0]);
    int32_t pairs = 0;
    for (int32_t i = 1; i <= clamped; i += 2) {
        if (i + 1 <= clamped) {
            float w0 = w[i];
            float w1 = w[i + 1];
            float wSum = w0 + w1;
            float offset = (wSum > 1e-8f) ? (((float)i * w0 + (float)(i + 1) * w1) / wSum) : (float)i;
            outTaps[++pairs] = simd_make_float2(offset, wSum);
        } else {
            outTaps[++pairs] = simd_make_float2((float)i, w[i]);
        }
    }
    return pairs;
}

void LGTheseusBuildParamsForProfile(LGGlassProfile profile,
                                    float widthPx,
                                    float heightPx,
                                    float radiusPt,
                                    float pixelsPerPoint,
                                    bool isDark,
                                    bool continuousCapsule,
                                    bool hasCoarseBlur,
                                    const LGGlassPrefs *prefs,
                                    LGTheseusGlassParams *outParams) {
    if (!outParams) return;
    memset(outParams, 0, sizeof(*outParams));

    float scale = fminf(fmaxf(pixelsPerPoint, 0.5f), 4.0f);
    float wPx = fmaxf(widthPx, 1.0f);
    float hPx = fmaxf(heightPx, 1.0f);
    float shortSidePt = fminf(wPx, hPx) / scale;
    float clampedRadiusPt = fminf(fmaxf(radiusPt, 0.01f), shortSidePt * 0.5f);
    float dropShadowSigmaPt = 0.699f * fminf(fmaxf(4.0f + (shortSidePt - 64.0f) * 5.0f / 24.0f, 4.0f), 24.0f);

    if (profile == LGProfileNotification) {
        LGGlassPrefs p = prefs ? *prefs : LGDefaultPrefs();
        LGSanitizePrefs(&p);
        float thick = LGPrefsGlassThicknessScale(&p);
        float outerThick = LGPrefsOuterThicknessScale(&p);
        float fullSigmaPt = LGPrefsBlurSigmaPt(&p) * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
        float detailSigmaPt = hypotf(fullSigmaPt * kClearDetailShare, kBlurSoftnessPt);
        float coarseSigmaPt = hypotf(fullSigmaPt * kClearCoarseShare, kBlurSoftnessPt);
        // 0.1.6 crystal-clear liquid glass: rich prism refraction + clean dark/light contrast
        // without milky haze (paired with single-pass in-shader Gaussian for zero-pass thermal relief).
        float innerAmountPt = fminf(0.62f * shortSidePt, 54.0f) * LGPrefsInnerRefractionScale(&p) * thick;
        float innerHeightPt = fminf(0.30f * shortSidePt, 18.0f) * LGPrefsInnerRefractionHeightScale(&p) * thick;
        float outerAmountPt = fmaxf(15.0f, shortSidePt * 0.24f) * LGPrefsOuterRefractionScale(&p) * thick;
        float outerHeightPt = fmaxf(14.0f, shortSidePt * 0.19f) * outerThick * thick;
        float outerBandPt = fminf(fminf(11.0f, shortSidePt * 0.24f) * outerThick * thick, shortSidePt * 0.46f);
        float blackLift = LGPrefsFaceBlackLift(&p) * (isDark ? 0.755f : 1.0f);
        float fillR = 0.0f, fillG = 0.0f, fillB = 0.0f, fillA = 0.0f;
        LGPrefsFaceFillRGBA(&p, isDark, &fillR, &fillG, &fillB, &fillA);
        bool blurEnabled = (hasCoarseBlur && fullSigmaPt > 0.01f && (p.blurOpacity > 0 || p.edgeBlurOpacity > 0));
        float hlGain = LGPrefsHighlightGain(&p);
        float hlBias = LGPrefsHighlightBias(&p);
        float lightSin = 0.0f, lightCos = 1.0f;
        LGMapLightAngleSinCos(p.lightAngle, &lightSin, &lightCos);

        outParams->viewSize = simd_make_float2(wPx, hPx);
        outParams->cornerRadius = -clampedRadiusPt * scale;
        outParams->opacity = 1.0f;
        outParams->edgeWidth = LGPrefsEdgeWidthPt(&p) * scale * thick;
        outParams->iorFactor = 1.2f;
        outParams->luminanceLift = LGPrefsLuminanceLift(&p);
        outParams->rimGlow = 0.3f;
        outParams->lensRiseStart = 0.05f;
        outParams->lensRiseEnd = 0.19f;
        outParams->specularIntensity = 0.5f;
        outParams->specularFocus = 0.55f;
        outParams->lensFrost = 0.5f;
        outParams->lensContour = isDark ? 0.23f : 0.235f;
        outParams->oppositeFalloff = 0.6f;
        outParams->chromaticSpread = 2.0f;
        outParams->mirrorMode = 0.0f;
        outParams->bodyPole = isDark ? 0.1125f : 0.99f;
        outParams->stretchScale = simd_make_float2(1.0f, 1.0f);
        outParams->shapePadding = simd_make_float2(0.0f, 0.0f);
        outParams->tintWeights = simd_make_float4(1.0f, 0.0f, 0.5f, 0.0f);
        outParams->farSpecularColor = simd_make_float4(0.0f, 0.0f, 0.0f, 0.7f);
        outParams->nearSpecularColor = simd_make_float4(1.0f, 1.0f, 1.0f, 0.7f);
        outParams->mergeParams = simd_make_float4(0.0f, 12.0f * scale, 1.0f, 45.0f * scale);
        outParams->lensLight = simd_make_float4(isDark ? 0.12f : 0.22f, 0.12f, 2.0f, 1.0f);
        outParams->lensFall = simd_make_float4(0.37f, 0.08f, isDark ? 0.12f : 0.10f, 18.7f * scale);
        outParams->bodyParams = simd_make_float4(0.0f, 0.0f, 0.95f, 1.11f);
        outParams->tintParams = simd_make_float4(isDark ? 0.146f : 0.0f,
                                                 isDark ? 0.872f : 0.0f,
                                                 continuousCapsule ? 1.0f : 0.0f, 0.75f);
        outParams->lensRim = simd_make_float4(1.0f, 0.7071f, 18.0f, 30.0f);
        outParams->lensRim2 = simd_make_float4(0.0f, 0.0f, 2.833f * scale, isDark ? 0.0f : 0.012f);
        outParams->lensRim4 = simd_make_float4(-1.0f, 0.0f, 0.0f, 0.0f);
        outParams->lensRim5 = simd_make_float4(0.0f, 0.0f, 0.5f, 0.0f);
        outParams->lensRim6 = simd_make_float4(0.0f, -1.0f, 0.0f, 0.0f);
        outParams->lensRim7 = simd_make_float4(1.0f, 1.0f, 1.0f, 0.0f);
        outParams->lensRim9 = simd_make_float4(0.27f, 0.7f, 6.0f, 1.0f);
        outParams->shapeEdge = simd_make_float4(0.0f, 0.0f, 1.0f, 0.0f);
        outParams->chainWarp = simd_make_float4(0.0f, 36.0f * scale, 0.8f * scale, 1.0f);
        outParams->chainItems = simd_make_float4(0.0f, 0.0f, 11.2f * scale, 0.5f);
        outParams->chainSplit = simd_make_float4(LGPrefsChromaticSplitPt(&p) * scale,
                                                 LGPrefsChromaticBandPt(&p) * scale,
                                                 LGPrefsChromaticFadePt(&p) * scale, 2.0f);
        outParams->chainInner = simd_make_float4(innerAmountPt * scale, innerHeightPt * scale, 0.0f, 0.0f);
        outParams->tintModel = isDark
            ? simd_make_float4(0.0f, 0.0f, 0.103f, 0.146f)
            : simd_make_float4(0.221f, 0.141f, 0.0f, 0.0f);
        outParams->glassRim = simd_make_float4(1.0f, 1.30900f, 0.0f, 0.0f);
        outParams->glassShadow = simd_make_float4(0.06f, 0.0f, dropShadowSigmaPt * scale, 8.03f * scale);
        outParams->glassHighlight = simd_make_float4(hlGain, hlGain * 0.8312f, hlBias, isDark ? 0.0f : 1.0f);
        outParams->glassScale = simd_make_float4(scale, 0.0f, 0.0f, 0.0f);
        outParams->glassBlur = simd_make_float4(0.0f, 0.0f, isDark ? 1.0f : 0.0f, blurEnabled ? 1.0f : 0.0f);
        outParams->glassBlurOpacity = simd_make_float4(LGPrefsBlurOpacityCenter(&p),
                                                       LGPrefsBlurOpacityEdge(&p),
                                                       LGPrefsBlurOpacityEdge(&p),
                                                       (shortSidePt * 0.5f) * scale);
        outParams->glassBlurSigma = simd_make_float4(fullSigmaPt * scale,
                                                     kBlurSoftnessPt * scale,
                                                     detailSigmaPt * scale,
                                                     coarseSigmaPt * scale);
        outParams->glassFace = simd_make_float4(blackLift,
                                                LGPrefsFaceWhiteGain(&p),
                                                LGPrefsColorSaturation(&p), 1.0f);
        outParams->glassFaceFill = simd_make_float4(fillR, fillG, fillB, fillA);
        outParams->glassOuter = simd_make_float4(outerAmountPt * scale,
                                                 outerHeightPt * scale,
                                                 LGPrefsOuterRefractionShare(&p),
                                                 outerBandPt * scale);
        outParams->glassTintRed = simd_make_float4(0.3125f, 0.0f, 0.0f, -0.25f);
        outParams->glassTintGreen = simd_make_float4(0.0f, 0.3125f, 0.0f, -0.25f);
        outParams->glassTintBlue = simd_make_float4(0.0f, 0.0f, 0.3125f, -0.25f);
        outParams->bodyCurveInfo = simd_make_float4(0.0f, 0.0f, 1.0f, 0.0f);
        outParams->lens26Items = simd_make_float4(11.2f * scale, 0.0f, 0.0f, 0.0f);
        outParams->lens26Blue0 = simd_make_float4(LGPrefsEdgeGlowWidthScale(&p),
                                                  lightSin, lightCos,
                                                  LGPrefsGlassVisibilityBlend(&p));
        outParams->flexBigBlue = simd_make_float4(LGPrefsEdgeDarkGain(&p),
                                                  LGPrefsEdgeGlowGain(&p),
                                                  LGPrefsEdgeGlowMix(&p),
                                                  LGPrefsInnerSoftShadeGain(&p));
        return;
    }

    // Shared base for LGProfileFolder (0.1.16) and LGProfileDock (0.1.32), each using independent prefs.
    LGGlassPrefs p = prefs ? *prefs : LGDefaultPrefs();
    LGSanitizePrefs(&p);
    const float fThick = (profile == LGProfileFolder) ? LGPrefsFolderThicknessScale(&p) : 1.0f;
    const float fRef = (profile == LGProfileFolder) ? LGPrefsFolderRefractionScale(&p) : 1.0f;
    const float rawBlurPt = (profile == LGProfileFolder) ? LGPrefsFolderBlurSigmaPt(&p) : kClearFullBlurSigmaPt;
    float fullSigmaPt = rawBlurPt * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
    float detailSigmaPt = hypotf(fullSigmaPt * kClearDetailShare, kBlurSoftnessPt);
    float coarseSigmaPt = hypotf(fullSigmaPt * kClearCoarseShare, kBlurSoftnessPt);
    float innerAmountPt = fminf(0.65f * shortSidePt, 60.0f) * fRef * fThick;
    float innerHeightPt = fminf(0.36f * shortSidePt, 20.0f) * fThick;
    float outerAmountPt = fmaxf(16.0f, shortSidePt * 0.25f) * fRef * fThick;
    float outerHeightPt = fmaxf(16.0f, shortSidePt * 0.2f) * fThick;

    outParams->viewSize = simd_make_float2(wPx, hPx);
    outParams->cornerRadius = -clampedRadiusPt * scale;
    outParams->opacity = 1.0f;
    outParams->edgeWidth = 10.0f * scale * fThick;
    outParams->iorFactor = 1.2f;
    outParams->luminanceLift = 31.0f / 255.0f;
    outParams->rimGlow = 0.3f;
    outParams->lensRiseStart = 0.05f;
    outParams->lensRiseEnd = 0.19f;
    outParams->specularIntensity = 0.5f;
    outParams->specularFocus = 0.55f;
    outParams->lensFrost = 0.5f;
    outParams->lensContour = isDark ? 0.23f : 0.235f;
    outParams->oppositeFalloff = 0.6f;
    outParams->chromaticSpread = 2.0f;
    outParams->mirrorMode = 0.0f;
    outParams->bodyPole = isDark ? 0.1125f : 0.99f;
    outParams->stretchScale = simd_make_float2(1.0f, 1.0f);
    outParams->shapePadding = simd_make_float2(0.0f, 0.0f);
    outParams->farSpecularColor = simd_make_float4(0.0f, 0.0f, 0.0f, 0.7f);
    outParams->nearSpecularColor = simd_make_float4(1.0f, 1.0f, 1.0f, 0.7f);
    outParams->tintWeights = simd_make_float4(1.0f, 0.0f, 0.5f, 0.0f);
    outParams->mergeParams = simd_make_float4(0.0f, 12.0f * scale, 1.0f, 45.0f * scale);
    outParams->lensLight = simd_make_float4(isDark ? 0.12f : 0.22f, 0.12f, 2.0f, 1.0f);
    outParams->lensFall = simd_make_float4(0.37f, 0.08f, isDark ? 0.12f : 0.10f, 18.7f * scale);
    outParams->bodyParams = simd_make_float4(0.0f, 0.0f, 0.95f, 1.11f);
    outParams->tintParams = simd_make_float4(isDark ? 0.146f : 0.0f,
                                             isDark ? 0.872f : 0.0f,
                                             continuousCapsule ? 1.0f : 0.0f,
                                             0.75f);
    outParams->lensRim = simd_make_float4(1.0f, 0.7071f, 18.0f, 30.0f);
    outParams->lensRim2 = simd_make_float4(0.0f, 0.0f, 2.833f * scale, isDark ? 0.0f : 0.012f);
    outParams->lensRim4 = simd_make_float4(-1.0f, 0.0f, 0.0f, 0.0f);
    outParams->lensRim5 = simd_make_float4(0.0f, 0.0f, 0.5f, 0.0f);
    outParams->lensRim6 = simd_make_float4(0.0f, -1.0f, 0.0f, 0.0f);
    outParams->lensRim7 = simd_make_float4(1.0f, 1.0f, 1.0f, 0.0f);
    outParams->lensRim9 = simd_make_float4(0.27f, 0.7f, 6.0f, 1.0f);
    outParams->shapeEdge = simd_make_float4(0.0f, 0.0f, 1.0f, 0.0f);
    outParams->chainWarp = simd_make_float4(0.0f, 36.0f * scale, 0.8f * scale, 1.0f);
    outParams->chainItems = simd_make_float4(0.0f, 0.0f, 11.2f * scale, 0.5f);
    outParams->chainSplit = simd_make_float4(0.0f, 9.0f * scale, 3.0f * scale, 2.0f);
    outParams->chainInner = simd_make_float4(innerAmountPt * scale, innerHeightPt * scale, 0.0f, 0.0f);
    outParams->tintModel = isDark
        ? simd_make_float4(0.0f, 0.0f, 0.103f, 0.146f)
        : simd_make_float4(0.221f, 0.141f, 0.0f, 0.0f);
    outParams->glassRim = simd_make_float4(1.0f, 1.30900f, 0.0f, 0.0f);
    outParams->glassHighlight = simd_make_float4(1.2666f, 1.0528f, 0.2f, isDark ? 0.0f : 1.0f);
    outParams->glassScale = simd_make_float4(scale, 0.0f, 0.0f, 0.0f);
    outParams->glassBlurOpacity = simd_make_float4(1.0f, 0.5f, 0.5f, (shortSidePt * 0.5f) * scale);
    outParams->glassBlurSigma = simd_make_float4(fullSigmaPt * scale,
                                                 kBlurSoftnessPt * scale,
                                                 detailSigmaPt * scale,
                                                 coarseSigmaPt * scale);
    outParams->glassFace = simd_make_float4(0.125f, 1.08f, 1.06f, 1.0f);
    outParams->glassFaceFill = simd_make_float4(0.0f, 0.0f, 0.0f, 0.0f);
    outParams->glassOuter = simd_make_float4(outerAmountPt * scale, outerHeightPt * scale, 0.0f, scale);
    outParams->glassTintRed = simd_make_float4(0.3125f, 0.0f, 0.0f, -0.25f);
    outParams->glassTintGreen = simd_make_float4(0.0f, 0.3125f, 0.0f, -0.25f);
    outParams->glassTintBlue = simd_make_float4(0.0f, 0.0f, 0.3125f, -0.25f);
    outParams->bodyCurveInfo = simd_make_float4(0.0f, 0.0f, 1.0f, 0.0f);
    outParams->lens26Items = simd_make_float4(11.2f * scale, 0.0f, 0.0f, 0.0f);

    if (profile == LGProfileFolder) {
        // Folder 27 0.1.16: original Vendor side-band, 2-stage blur, zero shader shadow (shadow is on unclipped host)
        float fillR = 0.0f, fillG = 0.0f, fillB = 0.0f, fillA = 0.0f;
        LGPrefsFolderFaceFillRGBA(&p, &fillR, &fillG, &fillB, &fillA);
        float lightSin = 0.0f, lightCos = 1.0f;
        LGMapLightAngleSinCos(p.folderLightAngle, &lightSin, &lightCos);
        bool folderBlurEnabled = (hasCoarseBlur && fullSigmaPt > 0.01f);
        outParams->glassFaceFill = simd_make_float4(fillR, fillG, fillB, fillA);
        outParams->glassShadow = simd_make_float4(0.0f, 0.0f, dropShadowSigmaPt * scale, 8.03f * scale);
        outParams->glassBlur = simd_make_float4(0.0f, 0.0f, isDark ? 1.0f : 0.0f, folderBlurEnabled ? 1.0f : 0.0f);
        outParams->lens26Blue0 = simd_make_float4(LGPrefsFolderGlowWidthScale(&p), lightSin, lightCos, 1.0f);
        outParams->flexBigBlue = simd_make_float4(1.0f, LGPrefsFolderGlowGain(&p), LGPrefsFolderGlowMix(&p), 1.0f);
        return;
    }

    // LGProfileDock: exact dock27 0.1.32 optics at v==50, modulated by independent Dock sliders
    const float dThick = LGPrefsDockThicknessScale(&p);
    const float dRef = LGPrefsDockRefractionScale(&p);
    float lightSin = 0.0f, lightCos = 1.0f;
    LGMapLightAngleSinCos(p.dockLightAngle, &lightSin, &lightCos);
    outParams->edgeWidth = 10.0f * scale * dThick;
    outParams->glassShadow = simd_make_float4(0.0f, 0.0f, dropShadowSigmaPt * scale, 8.03f * scale);
    outParams->glassBlur = simd_make_float4(0.0f, 0.0f, isDark ? 1.0f : 0.0f, 0.0f);
    outParams->rimGlow *= 1.6f;
    outParams->specularIntensity *= 1.6f;
    outParams->specularFocus *= 1.6f;
    outParams->lensContour *= 1.6f;
    outParams->lensLight.x *= 1.6f;
    outParams->lensFall.z *= 1.6f;
    outParams->glassHighlight.x *= 1.6f;
    outParams->glassHighlight.y *= 1.6f;
    outParams->glassHighlight.z *= 1.6f;
    outParams->glassShadow.z *= 1.6f;
    outParams->glassShadow.w *= 1.6f;
    outParams->mergeParams.w *= dRef * dThick;
    outParams->chainInner.x *= dRef * dThick;
    outParams->chainInner.y *= dThick;
    outParams->glassOuter.x *= dRef * dThick;
    outParams->glassOuter.y *= dThick;
    outParams->glassShadow.x = LGPrefsDockInnerShadow(&p);
    outParams->lens26Blue0 = simd_make_float4(LGPrefsDockGlowWidthScale(&p), lightSin, lightCos, 1.0f);
    outParams->flexBigBlue = simd_make_float4(1.0f, LGPrefsDockGlowGain(&p), LGPrefsDockGlowMix(&p), 1.0f);
}

BOOL LGTheseusRenderMappedForProfile(LGGlassProfile profile,
                                     id<MTLDevice> device,
                                     id<MTLLibrary> explicitLibrary,
                                     id<MTLCommandBuffer> commandBuffer,
                                     id<MTLTexture> sourceTexture,
                                     id<MTLTexture> destinationTexture,
                                     NSUInteger origSrcW,
                                     NSUInteger origSrcH,
                                     const LGTheseusSurfaceMapping *mappingPtr,
                                     const LGGeometryState *geometry,
                                     bool isDark,
                                     const LGGlassPrefs *prefs) {
    if (!device || !commandBuffer || !sourceTexture || !destinationTexture || !mappingPtr ||
        origSrcW == 0 || origSrcH == 0) return NO;
    if (profile == LGProfileDock) {
        return LGTheseusRenderDockToDestinationWithPrefs(device, explicitLibrary, commandBuffer,
                                                         sourceTexture, destinationTexture,
                                                         geometry, isDark, prefs);
    }

    const LGTheseusSurfaceMapping &mapping = *mappingPtr;
    const float vpW = mapping.widthPx, vpH = mapping.heightPx;
    const float fullW = (mapping.isClipped && mapping.fullWidthPx >= vpW) ? mapping.fullWidthPx : vpW;
    const float fullH = (mapping.isClipped && mapping.fullHeightPx >= vpH) ? mapping.fullHeightPx : vpH;
    const float pixelsPerPoint = mapping.pixelsPerPoint;
    const float shortSidePt = fminf(fullW, fullH) / pixelsPerPoint;
    float radiusPt = shortSidePt * 0.35f;
    bool continuousCapsule = false;
    if (geometry && geometry->valid) {
        radiusPt = geometry->cornerRadiusPt;
        continuousCapsule = geometry->continuousCapsule;
        float geomShortPt = fminf(geometry->widthPt, geometry->heightPt);
        if (!mapping.isClipped && geomShortPt >= 1.0f && shortSidePt > geomShortPt) {
            float zoomFactor = shortSidePt / geomShortPt;
            radiusPt = fminf(geometry->cornerRadiusPt * zoomFactor, fminf(38.0f, shortSidePt * 0.5f));
        }
    }

    const NSUInteger cropX = (NSUInteger)mapping.cropX;
    const NSUInteger cropY = (NSUInteger)mapping.cropY;
    const NSUInteger cropW = (NSUInteger)mapping.cropW;
    const NSUInteger cropH = (NSUInteger)mapping.cropH;
    const bool tinyClipSliver = (cropW < 6u || cropH < 6u);

    LGGlassPrefs activePrefs = prefs ? *prefs : LGDefaultPrefs();
    LGSanitizePrefs(&activePrefs);

    // Single-pass in-shader 9-tap hardware-bilinear Gaussian for sigma <= 2.2pt:
    // covers default Notification (1.31pt) & Folder (1.31pt) with ZERO offscreen blur passes,
    // ZERO scratch texture allocations, ZERO completion handlers, and ZERO 1/4-res blockiness.
    // Heavy blur slider values (> 2.2pt) automatically use crisp half-res 2-pass Gaussian.
    static constexpr float kSinglePassMaxSigmaPt = 2.20f;
    const float rawBlurPt = (profile == LGProfileNotification)
        ? LGPrefsBlurSigmaPt(&activePrefs)
        : LGPrefsFolderBlurSigmaPt(&activePrefs);
    const float effectiveSigmaPt = rawBlurPt * fminf(fmaxf(kTintSpectrum * 2.0f, 0.0f), 1.0f);
    const bool profileWantsBlur = (profile == LGProfileNotification)
        ? (effectiveSigmaPt > 0.01f && (activePrefs.blurOpacity > 0 || activePrefs.edgeBlurOpacity > 0))
        : (effectiveSigmaPt > 0.01f);
    const bool useSinglePassBlur = !tinyClipSliver && profileWantsBlur && (effectiveSigmaPt <= kSinglePassMaxSigmaPt);
    const bool wantTwoPassBlur = !tinyClipSliver && profileWantsBlur && (effectiveSigmaPt > kSinglePassMaxSigmaPt);

    // Crisp half-res blur (never 1/4-res blocky mosaic) when user selects heavy blur > 2.2pt.
    const NSUInteger blurW = (cropW >= 32u) ? ((cropW + 1u) / 2u) : cropW;
    const NSUInteger blurH = (cropH >= 32u) ? ((cropH + 1u) / 2u) : cropH;
    const float blurScaleX = (float)blurW / (float)cropW;
    const float blurScaleY = (float)blurH / (float)cropH;
    const float blurPixelsPerPoint = pixelsPerPoint * 0.5f * (blurScaleX + blurScaleY);

    const MTLPixelFormat destFormat = destinationTexture.pixelFormat;
    const MTLPixelFormat scratchFormat = MTLPixelFormatBGRA8Unorm;
    const uintptr_t cmdKey = (uintptr_t)(__bridge void *)commandBuffer;

    PipelineSet pipes{};
    id<MTLBuffer> quadBuffer = nil;
    id<MTLBuffer> zeroMergeBuffer = nil;
    id<MTLTexture> clearTex = nil;
    id<MTLBuffer> coarseWeights = nil;
    int32_t coarsePairCount = 0;
    id<MTLTexture> scratchA = nil;
    id<MTLTexture> coarseTex = nil;
    uint64_t ownedEntryId = 0;
    const RenderUniformSet *uniformsPtr = nullptr;
    RenderUniformSet uniformsCopy{};
    bool needsBlur = false;

    const LGRenderUniformKey uKey{profile, fullW, fullH, radiusPt, pixelsPerPoint,
                                  wantTwoPassBlur ? blurPixelsPerPoint : 0.0f,
                                  isDark, continuousCapsule, activePrefs};

    // Lock-free steady-state 120Hz fast path for single-pass renders (default Notification & Folder):
    // zero gRenderLock acquisition, zero scratch texture checkout, zero completion handler allocation.
    TLRenderFastCache *tl = ThreadLocalRenderFastCache();
    const uint64_t curEpoch = gRendererEpoch.load(std::memory_order_acquire);
    const uintptr_t devKey = (uintptr_t)(__bridge void *)device;
    const uintptr_t libKey = (uintptr_t)(__bridge void *)explicitLibrary;
    const bool tlHit = !wantTwoPassBlur &&
                       (tl->epoch == curEpoch) &&
                       (tl->deviceKey == devKey) &&
                       (tl->explicitLibKey == libKey) &&
                       (tl->scratchFormat == scratchFormat) &&
                       (tl->destFormat == destFormat) &&
                       tl->quadBuffer && tl->zeroMergeBuffer && tl->clearTex &&
                       tl->pipes.compositeNotif && tl->pipes.compositeFolder;
    if (tlHit) {
        pipes = tl->pipes;
        quadBuffer = tl->quadBuffer;
        zeroMergeBuffer = tl->zeroMergeBuffer;
        clearTex = tl->clearTex;
        uniformsPtr = &tl->uniforms.get(uKey, BuildRenderUniformSet);
        needsBlur = false;
    } else {
        ScopedUnfairLock guard(&gRenderLock);
        ResetDeviceCacheLocked(device);
        id<MTLLibrary> library = EnsureLibraryLocked(device, explicitLibrary);
        if (!library) return NO;
        quadBuffer = EnsureQuadBufferLocked(device);
        zeroMergeBuffer = EnsureZeroMergeBufferLocked(device);
        clearTex = EnsureClearTextureLocked(device);
        if (!quadBuffer || !zeroMergeBuffer || !clearTex) return NO;
        if (!EnsurePipelinesLocked(device, library, scratchFormat, destFormat, &pipes)) return NO;

        uniformsCopy = gUniformCache.get(uKey, BuildRenderUniformSet);
        uniformsPtr = &uniformsCopy;
        needsBlur = wantTwoPassBlur && (uniformsCopy.coarseRadius > 0);

        const uint64_t postEpoch = gRendererEpoch.load(std::memory_order_acquire);
        if (tl->epoch != postEpoch || tl->deviceKey != devKey || tl->explicitLibKey != libKey) {
            tl->uniforms.clear();
        }
        tl->epoch = postEpoch;
        tl->deviceKey = devKey;
        tl->explicitLibKey = libKey;
        tl->scratchFormat = scratchFormat;
        tl->destFormat = destFormat;
        tl->pipes = pipes;
        tl->quadBuffer = quadBuffer;
        tl->zeroMergeBuffer = zeroMergeBuffer;
        tl->clearTex = clearTex;

        if (needsBlur) {
            coarseWeights = WeightsBufferLocked(device, uniformsCopy.coarseRadius, uniformsCopy.coarseSigma, &coarsePairCount);
            if (!coarseWeights) return NO;

            if (gActiveCmdScratch) {
                for (const auto &entry : *gActiveCmdScratch) {
                    if (entry.cmdKey == cmdKey && entry.format == scratchFormat &&
                        entry.width >= blurW && entry.height >= blurH) {
                        scratchA = entry.texA;
                        coarseTex = entry.texB;
                        break;
                    }
                }
            }
            if (!scratchA) {
                NSUInteger reqW = blurW < 320u ? 320u : blurW;
                NSUInteger reqH = blurH < 192u ? 192u : blurH;
                scratchA = CheckoutBucketedScratchLocked(device, reqW, reqH, scratchFormat, false);
                coarseTex = scratchA ? CheckoutBucketedScratchLocked(device, reqW, reqH, scratchFormat, false) : nil;
                if (!scratchA || !coarseTex) {
                    CheckinScratchLocked(scratchA, coarseTex, nil);
                    return NO;
                }
                ownedEntryId = ++gCmdScratchSeq;
                if (!gActiveCmdScratch) gActiveCmdScratch = new std::vector<ActiveCmdScratch>();
                if (gActiveCmdScratch->size() < kMaxActiveCmdEntries) {
                    NSUInteger sharedW = scratchA.width < coarseTex.width ? scratchA.width : coarseTex.width;
                    NSUInteger sharedH = scratchA.height < coarseTex.height ? scratchA.height : coarseTex.height;
                    gActiveCmdScratch->push_back({cmdKey, ownedEntryId, sharedW, sharedH,
                                                  scratchFormat, scratchA, coarseTex, nil});
                }
            }
        }
    }

    if (ownedEntryId) {
        id<MTLTexture> cb0 = scratchA, cb1 = coarseTex;
        [commandBuffer addCompletedHandler:^(__unused id<MTLCommandBuffer> completed) {
            ReleaseActiveCmdScratch(ownedEntryId, cb0, cb1, nil);
        }];
    }

    // Exact source sub-rect UVs + half-texel clamp (zero EncodeCropPass).
    const float srcU0 = (float)cropX / (float)origSrcW;
    const float srcV0 = (float)cropY / (float)origSrcH;
    const float srcUSpan = (float)cropW / (float)origSrcW;
    const float srcVSpan = (float)cropH / (float)origSrcH;
    const float srcU1 = srcU0 + srcUSpan;
    const float srcV1 = srcV0 + srcVSpan;
    const float srcMinU = ((float)cropX + 0.5f) / (float)origSrcW;
    const float srcMinV = ((float)cropY + 0.5f) / (float)origSrcH;
    const float srcMaxU = ((float)(cropX + cropW) - 0.5f) / (float)origSrcW;
    const float srcMaxV = ((float)(cropY + cropH) - 0.5f) / (float)origSrcH;
    const simd_float4 srcBounds = simd_make_float4(srcMinU, srcMinV,
                                                   fmaxf(srcMaxU, srcMinU), fmaxf(srcMaxV, srcMinV));

    simd_float4 blurRect;
    simd_float4 blurBounds;
    id<MTLTexture> tex0 = sourceTexture;
    id<MTLTexture> tex3 = sourceTexture;

    if (needsBlur) {
        // Unified 2-pass linear-paired blur (Notification & Folder): source -> scratchA -> coarseTex
        const float sW = (float)scratchA.width, sH = (float)scratchA.height;
        const float sU1 = (float)blurW / sW, sV1 = (float)blurH / sH;
        const simd_float4 sBounds = simd_make_float4(0.5f / sW, 0.5f / sH,
                                                     fmaxf(((float)blurW - 0.5f) / sW, 0.5f / sW),
                                                     fmaxf(((float)blurH - 0.5f) / sH, 0.5f / sH));
        const simd_float2 vTexel = simd_make_float2(0.0f, srcVSpan / (float)blurH);
        const simd_float2 hTexel = simd_make_float2(1.0f / sW, 0.0f);
        if (!EncodeSubrectBlurPass(commandBuffer, pipes.blurV, sourceTexture, scratchA,
                                   blurW, blurH, srcU0, srcV0, srcU1, srcV1,
                                   srcBounds, vTexel, coarseWeights, coarsePairCount) ||
            !EncodeSubrectBlurPass(commandBuffer, pipes.blurH, scratchA, coarseTex,
                                   blurW, blurH, 0.0f, 0.0f, sU1, sV1,
                                   sBounds, hTexel, coarseWeights, coarsePairCount)) {
            return NO;
        }
        const float bW = (float)coarseTex.width, bH = (float)coarseTex.height;
        const float bMinU = 0.5f / bW, bMinV = 0.5f / bH;
        const float bMaxU = ((float)blurW - 0.5f) / bW, bMaxV = ((float)blurH - 0.5f) / bH;
        blurRect = simd_make_float4(0.0f, 0.0f, (float)blurW / bW, (float)blurH / bH);
        blurBounds = simd_make_float4(bMinU, bMinV, fmaxf(bMaxU, bMinU), fmaxf(bMaxV, bMinV));
        tex0 = sourceTexture;
        tex3 = coarseTex;
    } else if (useSinglePassBlur) {
        const float coarseSigmaPt = hypotf(effectiveSigmaPt * kClearCoarseShare, kBlurSoftnessPt);
        // Clamp step to <= 1.55 source texels so 9-tap hardware-bilinear kernels overlap smoothly
        // with zero 3x3 ghosting/ringing on thin wallpaper details or text.
        const float blurStepPx = fminf(fmaxf(coarseSigmaPt * pixelsPerPoint * 0.72f, 0.65f), 1.55f);
        blurRect = simd_make_float4(blurStepPx / (float)origSrcW,
                                    blurStepPx / (float)origSrcH,
                                    0.0f, 0.0f);
        blurBounds = srcBounds;
        tex0 = sourceTexture;
        tex3 = sourceTexture;
    } else {
        blurRect = simd_make_float4(srcU0, srcV0, srcUSpan, srcVSpan);
        blurBounds = srcBounds;
        tex0 = sourceTexture;
        tex3 = sourceTexture;
    }

    LGTheseusGlassParams params = uniformsPtr->glass;
    params.glassBlur.w = needsBlur ? 1.0f : (useSinglePassBlur ? 2.0f : 0.0f);
    params.flexBigRed = simd_make_float4(srcU0, srcV0, srcUSpan, srcVSpan);
    params.flexBigGreen = srcBounds;
    params.lens26Red0 = blurRect;
    params.lens26Green0 = blurBounds;
    params.lens26Blue1 = mapping.isClipped
        ? simd_make_float4(mapping.clipOffsetX, mapping.clipOffsetY, vpW, vpH)
        : simd_make_float4(0.0f, 0.0f, 0.0f, 0.0f);

    MTLRenderPassDescriptor *finalPass = ThreadLocalFinalPassDesc();
    finalPass.colorAttachments[0].texture = destinationTexture;
    // NEVER clear destinationTexture for Folder or Notification (zero black corner artifacts).
    finalPass.colorAttachments[0].loadAction = mapping.coversFullDestination ? MTLLoadActionDontCare : MTLLoadActionLoad;

    id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:finalPass];
    finalPass.colorAttachments[0].texture = nil;
    if (!enc) return NO;

    MTLViewport viewport = { (double)mapping.dstX, (double)mapping.dstY, (double)vpW, (double)vpH, 0.0, 1.0 };
    [enc setViewport:viewport];

    id<MTLRenderPipelineState> compPipe = (profile == LGProfileFolder)
        ? pipes.compositeFolder : pipes.compositeNotif;
    [enc setRenderPipelineState:compPipe];
    [enc setVertexBuffer:quadBuffer offset:0 atIndex:0];
    id<MTLTexture> textures[5] = { tex0, sourceTexture, clearTex, tex3, clearTex };
    [enc setFragmentTextures:textures withRange:NSMakeRange(0, 5)];
    [enc setFragmentBytes:&params length:sizeof(params) atIndex:0];
    [enc setFragmentBuffer:zeroMergeBuffer offset:0 atIndex:1];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return YES;
}

BOOL LGTheseusRenderDockToDestination(id<MTLDevice> device,
                                      id<MTLLibrary> explicitLibrary,
                                      id<MTLCommandBuffer> commandBuffer,
                                      id<MTLTexture> sourceTexture,
                                      id<MTLTexture> destinationTexture,
                                      const LGGeometryState *geometry,
                                      bool isDark) {
    return LGTheseusRenderDockToDestinationWithPrefs(device, explicitLibrary, commandBuffer,
                                                     sourceTexture, destinationTexture,
                                                     geometry, isDark, nullptr);
}

BOOL LGTheseusRenderDockToDestinationWithPrefs(id<MTLDevice> device,
                                               id<MTLLibrary> explicitLibrary,
                                               id<MTLCommandBuffer> commandBuffer,
                                               id<MTLTexture> sourceTexture,
                                               id<MTLTexture> destinationTexture,
                                               const LGGeometryState *geometry,
                                               bool isDark,
                                               const LGGlassPrefs *prefs) {
    if (!device || !commandBuffer || !sourceTexture || !destinationTexture) return NO;
    if (sourceTexture.usage != MTLTextureUsageUnknown &&
        !(sourceTexture.usage & MTLTextureUsageShaderRead)) return NO;
    if (destinationTexture.usage != MTLTextureUsageUnknown &&
        !(destinationTexture.usage & MTLTextureUsageRenderTarget)) return NO;
    if (commandBuffer.status != MTLCommandBufferStatusNotEnqueued &&
        commandBuffer.status != MTLCommandBufferStatusEnqueued) return NO;

    NSUInteger srcW = sourceTexture.width;
    NSUInteger srcH = sourceTexture.height;
    NSUInteger dstW = destinationTexture.width;
    NSUInteger dstH = destinationTexture.height;
    if (srcW < 2 || srcH < 2 || dstW < 2 || dstH < 2) return NO;

    float vpW = (float)(srcW < dstW ? srcW : dstW);
    float vpH = (float)(srcH < dstH ? srcH : dstH);

    float pixelsPerPoint = 3.0f;
    float radiusPt = fminf(vpW, vpH) / 3.0f * 0.35f;
    bool continuousCapsule = false;
    if (geometry && geometry->valid && geometry->widthPt >= 1.0f && geometry->heightPt >= 1.0f) {
        float sx = vpW / geometry->widthPt;
        float sy = vpH / geometry->heightPt;
        pixelsPerPoint = fminf(fmaxf(0.5f * (sx + sy), 0.5f), 4.0f);
        radiusPt = geometry->cornerRadiusPt;
        continuousCapsule = geometry->continuousCapsule;
    }

    LGGlassPrefs activePrefs = prefs ? *prefs : LGDefaultPrefs();
    LGSanitizePrefs(&activePrefs);

    double originX = dstW > srcW ? (double)(dstW - srcW) * 0.5 : 0.0;
    double originY = dstH > srcH ? (double)(dstH - srcH) * 0.5 : 0.0;
    const LGRenderUniformKey uniformKey{LGProfileDock, vpW, vpH, radiusPt, pixelsPerPoint,
                                        0.0f, isDark, continuousCapsule, activePrefs};
    LGTheseusGlassParams fallbackParams{};
    MTLPixelFormat destFormat = destinationTexture.pixelFormat;

    PipelineSet pipes{};
    id<MTLBuffer> quadBuffer = nil;
    id<MTLBuffer> zeroMergeBuffer = nil;
    id<MTLBuffer> uniformBuffer = nil;
    id<MTLTexture> clearTex = nil;

    {
        ScopedUnfairLock guard(&gRenderLock);
        ResetDeviceCacheLocked(device);
        id<MTLLibrary> library = EnsureLibraryLocked(device, explicitLibrary);
        if (!library) return NO;
        quadBuffer = EnsureQuadBufferLocked(device);
        zeroMergeBuffer = EnsureZeroMergeBufferLocked(device);
        clearTex = EnsureClearTextureLocked(device);
        if (!quadBuffer || !zeroMergeBuffer || !clearTex) return NO;
        if (!EnsurePipelinesLocked(device, library, MTLPixelFormatBGRA8Unorm, destFormat, &pipes)) return NO;
        uniformBuffer = EnsureDockUniformBufferLocked(device, uniformKey, &fallbackParams);
    }

    MTLRenderPassDescriptor *finalPass = ThreadLocalDockPassDesc();
    finalPass.colorAttachments[0].texture = destinationTexture;
    finalPass.colorAttachments[0].loadAction = (dstW == srcW && dstH == srcH)
        ? MTLLoadActionDontCare : MTLLoadActionClear;

    id<MTLRenderCommandEncoder> enc = [commandBuffer renderCommandEncoderWithDescriptor:finalPass];
    finalPass.colorAttachments[0].texture = nil;
    if (!enc) return NO;

    MTLViewport viewport = { originX, originY, (double)vpW, (double)vpH, 0.0, 1.0 };
    [enc setViewport:viewport];

    [enc setRenderPipelineState:pipes.compositeDock];
    [enc setVertexBuffer:quadBuffer offset:0 atIndex:0];
    id<MTLTexture> textures[5] = { sourceTexture, sourceTexture, clearTex, sourceTexture, clearTex };
    [enc setFragmentTextures:textures withRange:NSMakeRange(0, 5)];
    if (uniformBuffer) {
        [enc setFragmentBuffer:uniformBuffer offset:0 atIndex:0];
    } else {
        [enc setFragmentBytes:&fallbackParams length:sizeof(fallbackParams) atIndex:0];
    }
    [enc setFragmentBuffer:zeroMergeBuffer offset:0 atIndex:1];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    return YES;
}

void LGTheseusRendererShutdown(void) {
    ScopedUnfairLock guard(&gRenderLock);
    gRendererEpoch.fetch_add(1, std::memory_order_release);
    gDevice = nil;
    gEmbeddedLibrary = nil;
    gEmbeddedAttempted = false;
    gQuadBuffer = nil;
    gZeroMergeBuffer = nil;
    gClear1x1 = nil;
    gPipelinesByFormat = nil;
    gUniformCache.clear();
    ClearDockUniformBuffersLocked();
    gLastPipelines = {};
    gPipelineLibrary = nil;
    gLastScratchFormat = gLastDestFormat = MTLPixelFormatInvalid;
    if (gTexturePool) gTexturePool->clear();
    if (gWeightsCache) gWeightsCache->clear();
    if (gActiveCmdScratch) gActiveCmdScratch->clear();
    gPoolFrameSeq = 0;
}
