#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <math.h>

#define LG_PREFS_DOMAIN                "com.ning.liquidglass27"
#define LG_PREFS_CHANGED_NOTIFY        "com.ning.liquidglass27/changed"
#define LG_BACKBOARD_READY_STATE       "com.ning.liquidglass27.backboard.ready"
#define LG_BACKBOARD_READY_NOTIFY      "com.ning.liquidglass27/BackboardReady"
#define LG_BACKBOARD_SAFEMODE_NOTIFY   "com.ning.liquidglass27/BackboarddSafeMode"
#define LG_RENDER_DIAGNOSTIC_PATH      "/var/mobile/Library/Accessibility/lg27-render-state.json"

// Unified bounded slot space shared across one backboardd Metal engine:
//   [0 .. 511]     Notification 27 platters / banners / Live Activities / actions
//   [512 .. 1023]  Folder 27 small folders / expanded folders / App Library pods
//   [1024]         dock27 main Home Screen Dock (SBDockView)
//   [1025]         dock27 Floating Dock (SBFloatingDockPlatterView)
#define LG_NOTIF_SLOT_BASE             0U
#define LG_NOTIF_SLOT_COUNT            512U
#define LG_FOLDER_SLOT_BASE            512U
#define LG_FOLDER_SLOT_COUNT           512U
#define LG_DOCK_SLOT_MAIN              1024U
#define LG_DOCK_SLOT_FLOATING          1025U
#define LG_MAX_SLOTS                   1026U

#define LG_STATE_SLOT_PREFIX           "com.ning.liquidglass27.geometry.v1."

#define LG_GUARD_PATH                  "/var/mobile/Library/Accessibility/lg27-backboardd-guard.bin"
#define LG_IDENTITY_PROBE_PATH         "/var/mobile/Library/Accessibility/lg27-gaussian-identity-state.bin"

#define LG_FILTER_PREFIX               "com.ning.liquidglass27.theseus."
// Filter names:
//   Notification: com.ning.liquidglass27.theseus.n.<0..511>.<light|dark>.<v0|v1>
//   Folder:       com.ning.liquidglass27.theseus.f.<0..511>.<light|dark>.<v0|v1>
//   Dock:         com.ning.liquidglass27.theseus.d.<dock|floating>.<light|dark>[.v1]

#define LG_READY_OFF                   0ULL
#define LG_READY_IDENTITY_HOOKED       1ULL
#define LG_READY_PROBE_FALLBACK        3ULL

#define LG_STATE_MAGIC                 0xC7U

typedef enum LGGlassProfile : uint8_t {
    LGProfileNotification = 0,
    LGProfileFolder = 1,
    LGProfileDock = 2,
} LGGlassProfile;

typedef struct LGGeometryState {
    float widthPt;
    float heightPt;
    float cornerRadiusPt;
    float screenScale;
    bool isDark;
    bool continuousCapsule;
    bool valid;
} LGGeometryState;

static inline uint16_t LGClampFixed16(float value, float minVal, float maxVal) {
    if (!isfinite(value)) value = minVal;
    if (value < minVal) value = minVal;
    if (value > maxVal) value = maxVal;
    long scaled = lroundf(value * 16.0f);
    if (scaled < 0) scaled = 0;
    if (scaled > 65535) scaled = 65535;
    return (uint16_t)scaled;
}

static inline uint64_t LGPackGeometryState(float widthPt, float heightPt, float cornerRadiusPt,
                                           float screenScale, bool isDark, bool continuousCapsule) {
    if (!isfinite(widthPt) || !isfinite(heightPt) || widthPt < 1.0f || heightPt < 1.0f) return 0ULL;
    float halfShort = fminf(widthPt, heightPt) * 0.5f;
    if (!isfinite(cornerRadiusPt) || cornerRadiusPt < 0.0f) cornerRadiusPt = 0.0f;
    if (cornerRadiusPt > halfShort) cornerRadiusPt = halfShort;
    if (!isfinite(screenScale) || screenScale < 1.0f) screenScale = 2.0f;
    if (screenScale > 4.0f) screenScale = 4.0f;

    uint64_t wBits = (uint64_t)LGClampFixed16(widthPt, 1.0f, 4095.0f);
    uint64_t hBits = (uint64_t)LGClampFixed16(heightPt, 1.0f, 4095.0f);
    uint64_t rBits = (uint64_t)LGClampFixed16(cornerRadiusPt, 0.0f, 2047.5f);
    uint64_t darkBit = isDark ? 1ULL : 0ULL;
    uint64_t capBit = continuousCapsule ? 1ULL : 0ULL;
    long sScaled = lroundf(screenScale * 4.0f);
    if (sScaled < 4) sScaled = 4;
    if (sScaled > 16) sScaled = 16;
    uint64_t sBits = (uint64_t)(sScaled & 0x3F);

    return (wBits)
         | (hBits << 16)
         | (rBits << 32)
         | (darkBit << 48)
         | (capBit << 49)
         | (sBits << 50)
         | ((uint64_t)LG_STATE_MAGIC << 56);
}

static inline LGGeometryState LGUnpackGeometryState(uint64_t packed) {
    LGGeometryState out = {0.0f, 0.0f, 0.0f, 2.0f, false, false, false};
    if (((packed >> 56) & 0xFFU) != LG_STATE_MAGIC) return out;
    float w = (float)(packed & 0xFFFFU) / 16.0f;
    float h = (float)((packed >> 16) & 0xFFFFU) / 16.0f;
    float r = (float)((packed >> 32) & 0xFFFFU) / 16.0f;
    float s = (float)((packed >> 50) & 0x3FU) / 4.0f;
    if (w < 1.0f || h < 1.0f || s < 1.0f || s > 4.0f) return out;
    float halfShort = fminf(w, h) * 0.5f;
    if (r > halfShort) r = halfShort;
    out.widthPt = w;
    out.heightPt = h;
    out.cornerRadiusPt = r;
    out.screenScale = s;
    out.isDark = ((packed >> 48) & 1ULL) != 0ULL;
    out.continuousCapsule = ((packed >> 49) & 1ULL) != 0ULL;
    out.valid = true;
    return out;
}
