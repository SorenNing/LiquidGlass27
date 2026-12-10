#import "LGBackboardRender.h"
#import "LGTheseusClearRenderer.h"
#import "LGGlassIPC.h"
#import "LGGlassPrefs.h"
#import "LGDockAppearance.h"
#import <dispatch/dispatch.h>
#import <os/lock.h>
#include <atomic>
#include <notify.h>
#include <string.h>
#include <stdio.h>

namespace {

static LGBackboardRenderBindings gBindings{};
static bool gConfigured = false;
static os_unfair_lock gNotifyLock = OS_UNFAIR_LOCK_INIT;
static std::atomic<int> gStateTokens[LG_MAX_SLOTS]{};
static std::atomic<bool> gStateRegistered[LG_MAX_SLOTS]{};
static std::atomic<bool> gHasCachedGeometry[LG_MAX_SLOTS]{};
static std::atomic<uint64_t> gCachedPackedGeometry[LG_MAX_SLOTS]{};
static int gPrefsToken = -1;
static bool gPrefsRegistered = false;
static bool gHasCachedPrefs = false;
static LGGlassPrefs gCachedPrefs{};
static std::atomic<uint64_t> gPrefsGeneration{0};
static os_unfair_lock gPrefsLock = OS_UNFAIR_LOCK_INIT;
static std::atomic<ptrdiff_t> gSurfaceBoundsOffset{-1};
static os_unfair_lock gBoundsProbeLock = OS_UNFAIR_LOCK_INIT;
static uint32_t gSurfaceCandidateMask = 0u;
static bool gSurfaceCandidatesInitialized = false;

// Self-calibrating CA::OGL::Surface active bounds reader (Folder 27 0.1.16 & Notification 27 0.1.5).
static bool MatchesSurfaceBoundsAt(const void *surface, ptrdiff_t offset,
                                   NSUInteger texW, NSUInteger texH,
                                   LGSurfaceRect *outRect,
                                   int32_t *outWorldX = nullptr,
                                   int32_t *outWorldY = nullptr) {
    if (!surface || offset < 0x08 || texW == 0 || texH == 0 ||
        texW > 8192u || texH > 8192u) return false;
    int32_t f[6] = {};
    memcpy(f, (const char *)surface + offset, sizeof(f));
    if (f[0] != (int32_t)texW || f[1] != (int32_t)texH) return false;
    if (f[2] < -32768 || f[2] > 32768 || f[3] < -32768 || f[3] > 32768) return false;
    if (f[4] <= 0 || f[5] <= 0) return false;
    if (f[4] > (int32_t)texW || f[5] > (int32_t)texH) return false;
    if (outRect) *outRect = {0ULL, 0ULL, (uint64_t)f[4], (uint64_t)f[5]};
    if (outWorldX) *outWorldX = f[2];
    if (outWorldY) *outWorldY = f[3];
    return true;
}

static bool MatchesSurfaceBoundsPairAt(const void *srcSurface, NSUInteger srcTexW, NSUInteger srcTexH,
                                       const void *dstSurface, NSUInteger dstTexW, NSUInteger dstTexH,
                                       ptrdiff_t offset,
                                       LGSurfaceRect *outSrc, LGSurfaceRect *outDst,
                                       int32_t *outSrcWorldX = nullptr, int32_t *outSrcWorldY = nullptr,
                                       int32_t *outDstWorldX = nullptr, int32_t *outDstWorldY = nullptr) {
    LGSurfaceRect s{}, d{};
    int32_t sx = 0, sy = 0, dx = 0, dy = 0;
    if (!MatchesSurfaceBoundsAt(srcSurface, offset, srcTexW, srcTexH, &s, &sx, &sy) ||
        !MatchesSurfaceBoundsAt(dstSurface, offset, dstTexW, dstTexH, &d, &dx, &dy)) {
        return false;
    }
    int64_t diffX = (int64_t)sx - (int64_t)dx;
    int64_t diffY = (int64_t)sy - (int64_t)dy;
    if (diffX < -512 || diffX > 512 || diffY < -512 || diffY > 512) return false;
    if (outSrc) *outSrc = s;
    if (outDst) *outDst = d;
    if (outSrcWorldX) *outSrcWorldX = sx;
    if (outSrcWorldY) *outSrcWorldY = sy;
    if (outDstWorldX) *outDstWorldX = dx;
    if (outDstWorldY) *outDstWorldY = dy;
    return true;
}

static ptrdiff_t ResolveSurfaceBoundsPair(const void *srcSurface, NSUInteger srcTexW, NSUInteger srcTexH,
                                          const void *dstSurface, NSUInteger dstTexW, NSUInteger dstTexH,
                                          ptrdiff_t maxTextureOffset,
                                          LGSurfaceRect *outSrc, LGSurfaceRect *outDst,
                                          int32_t *outSrcWorldX = nullptr, int32_t *outSrcWorldY = nullptr,
                                          int32_t *outDstWorldX = nullptr, int32_t *outDstWorldY = nullptr) {
    *outSrc = {0, 0, (uint64_t)srcTexW, (uint64_t)srcTexH};
    *outDst = {0, 0, (uint64_t)dstTexW, (uint64_t)dstTexH};
    if (outSrcWorldX) *outSrcWorldX = 0;
    if (outSrcWorldY) *outSrcWorldY = 0;
    if (outDstWorldX) *outDstWorldX = 0;
    if (outDstWorldY) *outDstWorldY = 0;
    const ptrdiff_t maxOffset = maxTextureOffset - 24;
    if (!srcSurface || !dstSurface || maxOffset < 0x08) return -1;

    ptrdiff_t locked = gSurfaceBoundsOffset.load(std::memory_order_acquire);
    if (locked >= 0) {
        LGSurfaceRect s{}, d{};
        int32_t sx = 0, sy = 0, dx = 0, dy = 0;
        if (locked <= maxOffset &&
            MatchesSurfaceBoundsPairAt(srcSurface, srcTexW, srcTexH,
                                       dstSurface, dstTexW, dstTexH,
                                       locked, &s, &d, &sx, &sy, &dx, &dy)) {
            *outSrc = s;
            *outDst = d;
            if (outSrcWorldX) *outSrcWorldX = sx;
            if (outSrcWorldY) *outSrcWorldY = sy;
            if (outDstWorldX) *outDstWorldX = dx;
            if (outDstWorldY) *outDstWorldY = dy;
            return locked;
        }
        return -1;
    }

    uint32_t frameMask = 0u;
    uint32_t validSlots = 0u;
    for (ptrdiff_t off = 0x08; off <= maxOffset && validSlots < 31u; off += 4, ++validSlots) {
        if (MatchesSurfaceBoundsPairAt(srcSurface, srcTexW, srcTexH,
                                       dstSurface, dstTexW, dstTexH,
                                       off, nullptr, nullptr)) {
            frameMask |= (1u << validSlots);
        }
    }
    if (!frameMask) return -1;

    ptrdiff_t chosen = -1;
    os_unfair_lock_lock(&gBoundsProbeLock);
    ptrdiff_t again = gSurfaceBoundsOffset.load(std::memory_order_relaxed);
    if (again >= 0) {
        chosen = again;
    } else {
        if (!gSurfaceCandidatesInitialized) {
            gSurfaceCandidateMask = frameMask;
            gSurfaceCandidatesInitialized = true;
        } else {
            uint32_t narrowed = gSurfaceCandidateMask & frameMask;
            gSurfaceCandidateMask = narrowed ? narrowed : frameMask;
        }
        uint32_t mask = gSurfaceCandidateMask;
        if (mask && (mask & (mask - 1u)) == 0u) {
            unsigned bit = (unsigned)__builtin_ctz(mask);
            chosen = (ptrdiff_t)(0x08 + (ptrdiff_t)bit * 4);
            gSurfaceBoundsOffset.store(chosen, std::memory_order_release);
        } else if (mask) {
            unsigned bit = (unsigned)__builtin_ctz(mask);
            chosen = (ptrdiff_t)(0x08 + (ptrdiff_t)bit * 4);
        }
    }
    os_unfair_lock_unlock(&gBoundsProbeLock);

    if (chosen >= 0 && chosen <= maxOffset) {
        LGSurfaceRect s{}, d{};
        int32_t sx = 0, sy = 0, dx = 0, dy = 0;
        if (MatchesSurfaceBoundsPairAt(srcSurface, srcTexW, srcTexH,
                                       dstSurface, dstTexW, dstTexH,
                                       chosen, &s, &d, &sx, &sy, &dx, &dy)) {
            *outSrc = s;
            *outDst = d;
            if (outSrcWorldX) *outSrcWorldX = sx;
            if (outSrcWorldY) *outSrcWorldY = sy;
            if (outDstWorldX) *outDstWorldX = dx;
            if (outDstWorldY) *outDstWorldY = dy;
            return chosen;
        }
    }
    return -1;
}

template <typename T>
static T ReadField(const void *base, ptrdiff_t offset) {
    T value{};
    if (base && offset >= 0) memcpy(&value, (const char *)base + offset, sizeof(value));
    return value;
}

static id ReadObjCField(const void *base, ptrdiff_t offset) {
    uintptr_t raw = ReadField<uintptr_t>(base, offset);
    if (raw < 0x10000u || (raw & 1u)) return nil;
    return (__bridge id)(void *)raw;
}

static LGGlassPrefs ReadCurrentPrefs(void) {
    // Lock-free, syscall-free steady-state hot path on the 120Hz Metal render thread.
    static thread_local uint64_t tlGen = 0;
    static thread_local LGGlassPrefs tlPrefs{};
    uint64_t gen = gPrefsGeneration.load(std::memory_order_acquire);
    if (gen != 0 && tlGen == gen) {
        return tlPrefs;
    }
    os_unfair_lock_lock(&gPrefsLock);
    if (!gPrefsRegistered) {
        int token = -1;
        dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        if (notify_register_dispatch(LG_PREFS_CHANGED_NOTIFY, &token, q, ^(__unused int t) {
            LGGlassPrefs reloaded = LGLoadPrefs();
            os_unfair_lock_lock(&gPrefsLock);
            gCachedPrefs = reloaded;
            gHasCachedPrefs = true;
            gPrefsGeneration.fetch_add(1, std::memory_order_release);
            os_unfair_lock_unlock(&gPrefsLock);
        }) == NOTIFY_STATUS_OK) {
            gPrefsToken = token;
            gPrefsRegistered = true;
        }
    }
    if (!gHasCachedPrefs) {
        gCachedPrefs = LGLoadPrefs();
        gHasCachedPrefs = true;
        if (gPrefsGeneration.load(std::memory_order_relaxed) == 0) {
            gPrefsGeneration.store(1, std::memory_order_release);
        }
    }
    LGGlassPrefs snapshot = gCachedPrefs;
    uint64_t snapshotGen = gPrefsGeneration.load(std::memory_order_acquire);
    os_unfair_lock_unlock(&gPrefsLock);
    if (snapshotGen != 0) {
        tlPrefs = snapshot;
        tlGen = snapshotGen;
    }
    return snapshot;
}

static LGGeometryState ReadSlotGeometry(uint32_t slot) {
    LGGeometryState empty{};
    if (slot >= LG_MAX_SLOTS) return empty;
    // Steady-state 120Hz hot path: pure lock-free atomic read (zero per-frame notify_check syscalls).
    if (gStateRegistered[slot].load(std::memory_order_acquire) &&
        gHasCachedGeometry[slot].load(std::memory_order_acquire)) {
        return LGUnpackGeometryState(gCachedPackedGeometry[slot].load(std::memory_order_relaxed));
    }
    int token = -1;
    os_unfair_lock_lock(&gNotifyLock);
    if (!gStateRegistered[slot].load(std::memory_order_relaxed)) {
        char name[128];
        snprintf(name, sizeof(name), LG_STATE_SLOT_PREFIX "%u", slot);
        int reg = -1;
        dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
        if (notify_register_dispatch(name, &reg, q, ^(int t) {
            uint64_t updated = 0;
            if (notify_get_state(t, &updated) == NOTIFY_STATUS_OK) {
                gCachedPackedGeometry[slot].store(updated, std::memory_order_relaxed);
                gHasCachedGeometry[slot].store(true, std::memory_order_release);
            }
        }) == NOTIFY_STATUS_OK && reg >= 0) {
            uint64_t initial = 0;
            if (notify_get_state(reg, &initial) == NOTIFY_STATUS_OK) {
                gCachedPackedGeometry[slot].store(initial, std::memory_order_relaxed);
                gHasCachedGeometry[slot].store(true, std::memory_order_release);
            }
            gStateTokens[slot].store(reg, std::memory_order_relaxed);
            gStateRegistered[slot].store(true, std::memory_order_release);
            token = reg;
        }
    } else {
        token = gStateTokens[slot].load(std::memory_order_relaxed);
    }
    os_unfair_lock_unlock(&gNotifyLock);
    if (gHasCachedGeometry[slot].load(std::memory_order_acquire)) {
        return LGUnpackGeometryState(gCachedPackedGeometry[slot].load(std::memory_order_relaxed));
    }
    if (token < 0) return empty;
    uint64_t packed = 0;
    if (notify_get_state(token, &packed) == NOTIFY_STATUS_OK) {
        gCachedPackedGeometry[slot].store(packed, std::memory_order_relaxed);
        gHasCachedGeometry[slot].store(true, std::memory_order_release);
        return LGUnpackGeometryState(packed);
    }
    return empty;
}

struct RenderCall {
    void *self;
    void *filter;
    uintptr_t opaque2;
    void *context;
    float opacity;
    void *surface;
    float scale;
    uintptr_t flags;
    uintptr_t tail0;
    uintptr_t tail1;
    uintptr_t tail2;
    bool is14;
    double opaqueD2;
};

static void RunStockPass(const RenderCall &a) {
    if (a.is14 && gBindings.previousRender14) {
        gBindings.previousRender14(a.self, a.filter, a.opaque2, a.context, a.opacity,
                                   a.surface, 0.0f, a.opaqueD2, a.tail0, a.tail1, a.tail2);
    } else if (gBindings.previousRender13) {
        gBindings.previousRender13(a.self, a.filter, a.opaque2, a.context, a.opacity,
                                   a.surface, 0.0f, a.flags, a.tail0, a.tail1, a.tail2);
    }
}

enum LGRenderFailure : unsigned {
    LGNilDestinationSurface, LGNilDestination, LGNilCommandAfterStock,
    LGNilSourceAfterStock, LGNilSourceDevice, LGNilDestinationDevice,
    LGTextureDeviceMismatch, LGCommandDeviceMismatch, LGDimensionMismatch,
    LGSourceUsageMismatch, LGDestinationUsageMismatch, LGStopEncoderUnavailable,
    LGNilCommandAfterStop, LGCommandStateUnavailable, LGEncodeUnavailable,
    LGSharedCommandError, LGEncodedSuccess, LGRegionUnavailable, LGRenderFailureCount
};

struct LGTextureDiagnostic {
    NSUInteger width, height, pixelFormat, usage;
    bool present, hasDevice;
};

struct LGRenderSnapshot {
    LGGlassProfile profile = LGProfileNotification;
    LGTextureDiagnostic source{}, destination{};
    LGSurfaceRect sourceRect{}, destinationRect{};
    ptrdiff_t boundsOffset = -1;
    LGGeometryState geometry{};
    bool commandPresent = false, commandHasDevice = false;
    NSUInteger commandStatus = 0;
};

static LGTextureDiagnostic LGDescribeTexture(id<MTLTexture> texture) {
    return {texture.width, texture.height, texture.pixelFormat, texture.usage,
            texture != nil, texture.device != nil};
}

static NSDictionary *LGTextureReport(const LGTextureDiagnostic &t) {
    return @{ @"present": @(t.present), @"width": @(t.width), @"height": @(t.height),
              @"pixelFormat": @(t.pixelFormat), @"usage": @(t.usage), @"hasDevice": @(t.hasDevice) };
}

static std::atomic<unsigned> gDiagnosticSuccesses[3] = {{0}, {0}, {0}};

static void LGRenderDiagnostic(LGRenderFailure reason, uint32_t slot, LGRenderSnapshot snapshot) {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static uint32_t recorded[LG_MAX_SLOTS] = {};
    static unsigned failures = 0;
    static unsigned successes[3] = {0, 0, 0};
    if (reason >= LGRenderFailureCount || slot >= LG_MAX_SLOTS) return;
    unsigned profIdx = (unsigned)snapshot.profile < 3u ? (unsigned)snapshot.profile : 0u;
    os_unfair_lock_lock(&lock);
    uint32_t bit = 1U << reason;
    unsigned &count = (reason == LGEncodedSuccess) ? successes[profIdx] : failures;
    unsigned limit = (reason == LGEncodedSuccess) ? 4u : 64u;
    bool first = !(recorded[slot] & bit) && count < limit;
    if (first) {
        recorded[slot] |= bit;
        ++count;
        if (reason == LGEncodedSuccess) {
            gDiagnosticSuccesses[profIdx].store(successes[profIdx], std::memory_order_relaxed);
        }
    }
    os_unfair_lock_unlock(&lock);
    if (!first) return;
    double timestamp = [NSDate date].timeIntervalSince1970;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.ning.liquidglass27.diagnostic", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        static NSMutableArray *events;
        if (!events) events = [NSMutableArray array];
        const char *names[] = {
            "destination-surface-unavailable", "destination-texture-unavailable",
            "command-after-stock-unavailable", "source-after-stock-unavailable",
            "source-device-unavailable", "destination-device-unavailable",
            "texture-device-mismatch", "command-device-mismatch", "texture-dimensions",
            "source-usage", "destination-usage", "stop-encoder-unavailable",
            "command-after-stop-unavailable", "command-state-unavailable",
            "encode-unavailable", "shared-command-error", "encoded-success",
            "surface-region-unavailable"
        };
        const char *profNames[] = { "notification", "folder", "dock" };
        const auto &g = snapshot.geometry;
        const auto &sr = snapshot.sourceRect;
        const auto &dr = snapshot.destinationRect;
        [events addObject:@{
            @"profile": @(profNames[profIdx]),
            @"reason": @(names[reason]),
            @"slot": @(slot),
            @"time": @(timestamp),
            @"source": LGTextureReport(snapshot.source),
            @"destination": LGTextureReport(snapshot.destination),
            @"boundsOffset": @(snapshot.boundsOffset),
            @"sourceRect": @{@"x": @(sr.x), @"y": @(sr.y), @"w": @(sr.w), @"h": @(sr.h)},
            @"destinationRect": @{@"x": @(dr.x), @"y": @(dr.y), @"w": @(dr.w), @"h": @(dr.h)},
            @"geometry": @{@"valid": @(g.valid), @"widthPt": @(g.widthPt), @"heightPt": @(g.heightPt),
                @"cornerRadiusPt": @(g.cornerRadiusPt), @"screenScale": @(g.screenScale),
                @"isDark": @(g.isDark), @"continuousCapsule": @(g.continuousCapsule)},
            @"commandPresent": @(snapshot.commandPresent),
            @"commandHasDevice": @(snapshot.commandHasDevice),
            @"commandStatus": @(snapshot.commandStatus)
        }];
        NSDictionary *report = @{@"version": @"0.1.6", @"engine": @"LiquidGlass27-Unified",
                                 @"policy": @"skip-frame-retain-replacement", @"events": events};
        NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        [data writeToFile:@LG_RENDER_DIAGNOSTIC_PATH options:NSDataWritingAtomic error:nil];
    });
}

static void ExecuteRender(const RenderCall &a) {
    if (!gConfigured) {
        RunStockPass(a);
        return;
    }
    const LGBackboardRenderLayout &layout = gBindings.layout;
    if (layout.commandBufferOffset < 0 || layout.sourceTextureOffset < 0 ||
        layout.destinationTextureOffset < 0 || layout.contextDestinationOffset < 0) {
        RunStockPass(a);
        return;
    }

    uint32_t atom = a.filter ? ReadField<uint32_t>(a.filter, layout.filterAtomOffset) : 0;
    LGBackboardRoute route{};
    if (!gBindings.lookupRoute || !gBindings.lookupRoute(atom, &route)) {
        RunStockPass(a);
        return;
    }

    // For Notification and Folder, retired slots have geometry.valid == false -> pass through cleanly.
    // For Dock, allow first-frame fallback using route.isDark even before geometry IPC lands.
    LGGeometryState geometry = ReadSlotGeometry(route.slot);
    if (route.profile != LGProfileDock && !geometry.valid) {
        RunStockPass(a);
        return;
    }

    // Run stock pass at scale=0 to let QuartzCore allocate and bind the destination surface.
    RunStockPass(a);

    id<MTLTexture> source = ReadObjCField(a.surface, layout.sourceTextureOffset);
    void *destSurface = ReadField<void *>(a.context, layout.contextDestinationOffset);
    id<MTLTexture> destination = (uintptr_t)destSurface >= 0x10000u
        ? ReadObjCField(destSurface, layout.destinationTextureOffset) : nil;
    id<MTLCommandBuffer> command = ReadObjCField(a.context, layout.commandBufferOffset);

    LGSurfaceRect srcRect{}, dstRect{};
    ptrdiff_t boundsOffset = -1;
    auto buildSnapshot = [&]() -> LGRenderSnapshot {
        LGRenderSnapshot s{};
        s.profile = route.profile;
        s.geometry = geometry;
        s.sourceRect = srcRect;
        s.destinationRect = dstRect;
        s.boundsOffset = boundsOffset;
        s.source = LGDescribeTexture(source);
        s.destination = LGDescribeTexture(destination);
        s.commandPresent = (command != nil);
        s.commandHasDevice = (command.device != nil);
        s.commandStatus = command.status;
        return s;
    };
    auto fail = [&](LGRenderFailure reason) { LGRenderDiagnostic(reason, route.slot, buildSnapshot()); };

    if ((uintptr_t)destSurface < 0x10000u) { fail(LGNilDestinationSurface); return; }
    if (!destination) { fail(LGNilDestination); return; }
    if (!command) { fail(LGNilCommandAfterStock); return; }
    if (!source) { fail(LGNilSourceAfterStock); return; }
    id<MTLDevice> device = source.device;
    if (!device) { fail(LGNilSourceDevice); return; }
    id<MTLDevice> destDevice = destination.device;
    if (!destDevice) { fail(LGNilDestinationDevice); return; }
    if (destDevice != device) { fail(LGTextureDeviceMismatch); return; }
    if (command.device != device) { fail(LGCommandDeviceMismatch); return; }

    const NSUInteger srcW = source.width, srcH = source.height;
    const NSUInteger dstW = destination.width, dstH = destination.height;
    const MTLTextureUsage srcUsage = source.usage;
    if (srcUsage != MTLTextureUsageUnknown &&
        !(srcUsage & MTLTextureUsageShaderRead)) { fail(LGSourceUsageMismatch); return; }
    const MTLTextureUsage dstUsage = destination.usage;
    if (dstUsage != MTLTextureUsageUnknown &&
        !(dstUsage & MTLTextureUsageRenderTarget)) { fail(LGDestinationUsageMismatch); return; }
    if (!gBindings.stopEncoders) { fail(LGStopEncoderUnavailable); return; }

    bool rendered = false;
    if (route.profile == LGProfileDock) {
        if (!LGDockDimensionMatches(srcW, dstW) || !LGDockDimensionMatches(srcH, dstH)) {
            fail(LGDimensionMismatch);
            return;
        }
        gBindings.stopEncoders(a.context);
        command = ReadObjCField(a.context, layout.commandBufferOffset);
        if (!command) { fail(LGNilCommandAfterStop); return; }
        if (command.device != device) { fail(LGCommandDeviceMismatch); return; }
        const MTLCommandBufferStatus cmdStatus = command.status;
        if (cmdStatus != MTLCommandBufferStatusNotEnqueued &&
            cmdStatus != MTLCommandBufferStatusEnqueued) { fail(LGCommandStateUnavailable); return; }

        bool isDark = LGDockRenderDark(geometry.valid, geometry.isDark, route.isDark);
        LGGlassPrefs activePrefs = ReadCurrentPrefs();
        rendered = LGTheseusRenderDockToDestinationWithPrefs(device, nil, command, source, destination,
                                                             &geometry, isDark, &activePrefs);
    } else {
        const ptrdiff_t minTexOff = layout.sourceTextureOffset < layout.destinationTextureOffset
            ? layout.sourceTextureOffset : layout.destinationTextureOffset;
        int32_t srcWorldX = 0, srcWorldY = 0, dstWorldX = 0, dstWorldY = 0;
        boundsOffset = ResolveSurfaceBoundsPair(a.surface, srcW, srcH,
                                                destSurface, dstW, dstH,
                                                minTexOff, &srcRect, &dstRect,
                                                &srcWorldX, &srcWorldY, &dstWorldX, &dstWorldY);
        LGTheseusSurfaceMapping surfaceMapping{};
        LGTheseusSurfaceStatus surfaceStatus = LGTheseusResolveSurfaceRectsWithOrigin(
            srcW, srcH, &srcRect, dstW, dstH, &dstRect,
            route.profile, boundsOffset >= 0, dstWorldX, dstWorldY,
            &geometry, &surfaceMapping);
        if (surfaceStatus != LGTheseusSurfaceLocal) {
            // Silently skip transient 1px screen-edge clipped slivers during paging/scroll
            // instead of serializing diagnostic JSON to disk on every offscreen swipe.
            if (srcRect.w >= 2u && srcRect.h >= 2u && dstRect.w >= 2u && dstRect.h >= 2u) {
                fail(surfaceStatus == LGTheseusSurfaceInvalid ? LGDimensionMismatch : LGRegionUnavailable);
            }
            return;
        }
        gBindings.stopEncoders(a.context);
        command = ReadObjCField(a.context, layout.commandBufferOffset);
        if (!command) { fail(LGNilCommandAfterStop); return; }
        if (command.device != device) { fail(LGCommandDeviceMismatch); return; }
        const MTLCommandBufferStatus cmdStatus = command.status;
        if (cmdStatus != MTLCommandBufferStatusNotEnqueued &&
            cmdStatus != MTLCommandBufferStatusEnqueued) { fail(LGCommandStateUnavailable); return; }

        LGGlassPrefs activePrefs = ReadCurrentPrefs();
        rendered = LGTheseusRenderMappedForProfile(route.profile, device, nil, command,
                                                   source, destination, srcW, srcH,
                                                   &surfaceMapping, &geometry,
                                                   geometry.isDark, &activePrefs);
    }

    if (!rendered) { fail(LGEncodeUnavailable); return; }

    unsigned profIdx = (unsigned)route.profile < 3u ? (unsigned)route.profile : 0u;
    if (gDiagnosticSuccesses[profIdx].load(std::memory_order_relaxed) < 4U) {
        const MTLCommandBufferStatus postStatus = command.status;
        if (postStatus == MTLCommandBufferStatusNotEnqueued ||
            postStatus == MTLCommandBufferStatusEnqueued) {
            LGRenderSnapshot snapshot = buildSnapshot();
            uint32_t slot = route.slot;
            [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                LGRenderSnapshot completedSnapshot = snapshot;
                completedSnapshot.commandStatus = completed.status;
                LGRenderDiagnostic(completed.status == MTLCommandBufferStatusError ? LGSharedCommandError : LGEncodedSuccess,
                                   slot, completedSnapshot);
            }];
        }
    }
}

} // namespace

LGBackboardRenderLayout LGBackboardLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset) {
    LGBackboardRenderLayout layout{};
    layout.filterAtomOffset = major < 15 ? 0x14 : 0x18;
    layout.sourceTextureOffset = major < 17 ? 0x58 : 0x60;
    layout.destinationTextureOffset = layout.sourceTextureOffset;
    layout.contextDestinationOffset = major == 16 ? 0x110 : ((major >= 18 || major == 15) ? 0x108 : 0xf8);
    layout.commandBufferOffset = commandBufferOffset;
    return layout;
}

bool LGBackboardRenderConfigure(const LGBackboardRenderBindings *bindings) {
    if (!bindings || !bindings->lookupRoute || !bindings->stopEncoders) return false;
    if (!bindings->previousRender13 && !bindings->previousRender14) return false;
    if (bindings->layout.filterAtomOffset < 0 ||
        bindings->layout.sourceTextureOffset < 0 ||
        bindings->layout.destinationTextureOffset < 0 ||
        bindings->layout.contextDestinationOffset < 0 ||
        bindings->layout.commandBufferOffset < 0) return false;
    gBindings = *bindings;
    gConfigured = true;
    return true;
}

void LGBackboardRender13(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, uintptr_t flags,
                         uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8) {
    @autoreleasepool {
        ExecuteRender({self, filter, opaque2, context, opacity, sourceSurface, scale,
                       flags, opaque6, opaque7, opaque8, false, 0.0});
    }
}

void LGBackboardRender14(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, double opaqueD2,
                         uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7) {
    @autoreleasepool {
        ExecuteRender({self, filter, opaque2, context, opacity, sourceSurface, scale,
                       0, opaque5, opaque6, opaque7, true, opaqueD2});
    }
}

void LGBackboardRenderShutdown(void) {
    gConfigured = false;
    os_unfair_lock_lock(&gNotifyLock);
    for (uint32_t i = 0; i < LG_MAX_SLOTS; ++i) {
        if (gStateRegistered[i].exchange(false, std::memory_order_acq_rel)) {
            int tok = gStateTokens[i].exchange(-1, std::memory_order_acq_rel);
            if (tok >= 0) notify_cancel(tok);
        } else {
            gStateTokens[i].store(-1, std::memory_order_relaxed);
        }
        gHasCachedGeometry[i].store(false, std::memory_order_release);
        gCachedPackedGeometry[i].store(0ULL, std::memory_order_relaxed);
    }
    os_unfair_lock_unlock(&gNotifyLock);
    os_unfair_lock_lock(&gPrefsLock);
    if (gPrefsRegistered && gPrefsToken >= 0) notify_cancel(gPrefsToken);
    gPrefsRegistered = false;
    gPrefsToken = -1;
    gHasCachedPrefs = false;
    gPrefsGeneration.store(0, std::memory_order_release);
    os_unfair_lock_unlock(&gPrefsLock);
    os_unfair_lock_lock(&gBoundsProbeLock);
    gSurfaceBoundsOffset.store(-1, std::memory_order_release);
    gSurfaceCandidateMask = 0u;
    gSurfaceCandidatesInitialized = false;
    os_unfair_lock_unlock(&gBoundsProbeLock);
    LGTheseusRendererShutdown();
    memset(&gBindings, 0, sizeof(gBindings));
}
