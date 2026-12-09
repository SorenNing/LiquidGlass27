#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#define LG_PREFS_SNAPSHOT_PATH "/var/mobile/Library/Accessibility/lg27-prefs.bin"
#define LG_PREFS_MAGIC         0x4C473237u /* 'LG27' */
#define LG_PREFS_VERSION       2u

#define LG_NOTIF_GPU_PREFS_BYTES  22u
#define LG_FOLDER_GPU_PREFS_BYTES 7u
#define LG_DOCK_GPU_PREFS_BYTES   6u

// Unified prefs v2:
// - 3 independent module switches (enableNotification / enableFolder / enableDock)
// - 27 Notification sliders (22 GPU + 5 SpringBoard), all [0..100], centered default 50
// - 8 Folder sliders (7 GPU + 1 SpringBoard), independent from Notification & Dock
// - 7 Dock sliders (6 GPU + 1 SpringBoard), independent from Notification & Folder
typedef struct LGGlassPrefs {
    uint32_t magic;
    uint32_t version;
    uint32_t generation;
    // Per-module switches (0 = off, 1 = on; all default 1)
    uint8_t enableNotification;
    uint8_t enableFolder;
    uint8_t enableDock;
    uint8_t reservedFlag;

    // --- Notification GPU sliders (22 contiguous bytes) ---
    uint8_t blurStrength;             // 1. 模糊强度
    uint8_t blurOpacity;              // 2. 中心模糊混合
    uint8_t edgeBlurOpacity;          // 3. 边缘模糊混合
    uint8_t glassThickness;           // 4. 玻璃厚度（一键联动）
    uint8_t innerRefraction;          // 5. 内向折射强度
    uint8_t innerRefractionHeight;    // 6. 内向折射弯曲弧度
    uint8_t outerRefraction;          // 7. 外向折射强度
    uint8_t outerRefractionThickness; // 8. 外向折射厚度
    uint8_t edgeWidth;                // 9. 边缘折射过渡宽度
    uint8_t chromaticSpread;          // 10. 彩虹色散强度
    uint8_t chromaticBand;            // 11. 彩虹色散带宽
    uint8_t glassOpacity;             // 12. 玻璃整体通透度
    uint8_t faceLift;                 // 13. 玻璃面提亮
    uint8_t colorSaturation;          // 14. 色彩鲜明度
    uint8_t faceFillTint;             // 15. 玻璃雾面底色（左暗·中透·右白）
    uint8_t colorTemp;                // 16. 玻璃色温偏移（左冷·中原生·右暖）
    uint8_t edgeGlowStrength;         // 17. 边缘白光强度
    uint8_t edgeGlowWidth;            // 18. 边缘白光宽窄
    uint8_t lightAngle;               // 19. 高光入射角度
    uint8_t highlightBoost;           // 20. 高光亮度增益
    uint8_t edgeDarkStrength;         // 21. 左右与圆角暗边
    uint8_t innerSoftShade;           // 22. 内部柔和暗晕

    // --- Notification SpringBoard sliders (5 bytes) ---
    uint8_t rearStackOpacity;         // 23. 折叠后卡暗度
    uint8_t rearStackBorder;          // 24. 折叠后卡描边亮度
    uint8_t shadowOpacity;            // 25. 外部投影深浅
    uint8_t shadowRadius;             // 26. 外部投影扩散半径
    uint8_t shadowOffsetY;            // 27. 外部投影向下偏移

    // --- Folder GPU sliders (7 contiguous bytes) ---
    uint8_t folderThickness;          // 1. 玻璃厚度
    uint8_t folderBlurStrength;       // 2. 模糊强度
    uint8_t folderRefraction;         // 3. 折射强度
    uint8_t folderEdgeGlow;           // 4. 边缘白光强度
    uint8_t folderGlowWidth;          // 5. 边缘白光宽窄
    uint8_t folderLightAngle;         // 6. 高光入射角度
    uint8_t folderFaceTint;           // 7. 玻璃雾面底色
    // --- Folder SpringBoard slider (1 byte) ---
    uint8_t folderShadowOpacity;      // 8. 外部投影深浅

    // --- Dock GPU sliders (6 contiguous bytes) ---
    uint8_t dockThickness;            // 1. 玻璃厚度
    uint8_t dockRefraction;           // 2. 折射强度
    uint8_t dockEdgeGlow;             // 3. 边缘白光强度
    uint8_t dockGlowWidth;            // 4. 边缘白光宽窄
    uint8_t dockLightAngle;           // 5. 高光入射角度
    uint8_t dockInnerShadow;          // 6. 内部阴影与暗边
    // --- Dock SpringBoard slider (1 byte) ---
    uint8_t dockShadowOpacity;        // 7. 外部投影深浅

    uint8_t reserved[2];
} LGGlassPrefs;

static inline uint8_t LGClampSliderValue(int value) {
    if (value < 0) return 0;
    if (value > 100) return 100;
    return (uint8_t)value;
}

static inline void LGResetNotificationPrefs(LGGlassPrefs *p) {
    if (!p) return;
    p->blurStrength = 50;
    p->blurOpacity = 50;
    p->edgeBlurOpacity = 50;
    p->glassThickness = 50;
    p->innerRefraction = 50;
    p->innerRefractionHeight = 50;
    p->outerRefraction = 50;
    p->outerRefractionThickness = 50;
    p->edgeWidth = 50;
    p->chromaticSpread = 50;
    p->chromaticBand = 50;
    p->glassOpacity = 50;
    p->faceLift = 50;
    p->colorSaturation = 50;
    p->faceFillTint = 50;
    p->colorTemp = 50;
    p->edgeGlowStrength = 50;
    p->edgeGlowWidth = 50;
    p->lightAngle = 50;
    p->highlightBoost = 50;
    p->edgeDarkStrength = 50;
    p->innerSoftShade = 50;
    p->rearStackOpacity = 50;
    p->rearStackBorder = 50;
    p->shadowOpacity = 50;
    p->shadowRadius = 50;
    p->shadowOffsetY = 50;
}

static inline void LGResetFolderPrefs(LGGlassPrefs *p) {
    if (!p) return;
    p->folderThickness = 50;
    p->folderBlurStrength = 50;
    p->folderRefraction = 50;
    p->folderEdgeGlow = 50;
    p->folderGlowWidth = 50;
    p->folderLightAngle = 50;
    p->folderFaceTint = 50;
    p->folderShadowOpacity = 50;
}

static inline void LGResetDockPrefs(LGGlassPrefs *p) {
    if (!p) return;
    p->dockThickness = 50;
    p->dockRefraction = 50;
    p->dockEdgeGlow = 50;
    p->dockGlowWidth = 50;
    p->dockLightAngle = 50;
    p->dockInnerShadow = 50;
    p->dockShadowOpacity = 50;
}

static inline LGGlassPrefs LGDefaultPrefs(void) {
    LGGlassPrefs p;
    memset(&p, 0, sizeof(p));
    p.magic = LG_PREFS_MAGIC;
    p.version = LG_PREFS_VERSION;
    p.generation = 0;
    p.enableNotification = 1;
    p.enableFolder = 1;
    p.enableDock = 1;
    LGResetNotificationPrefs(&p);
    LGResetFolderPrefs(&p);
    LGResetDockPrefs(&p);
    return p;
}

static inline void LGSanitizePrefs(LGGlassPrefs *p) {
    if (!p) return;
    p->magic = LG_PREFS_MAGIC;
    p->version = LG_PREFS_VERSION;
    p->enableNotification = p->enableNotification ? 1 : 0;
    p->enableFolder = p->enableFolder ? 1 : 0;
    p->enableDock = p->enableDock ? 1 : 0;
    uint8_t *sliders = &p->blurStrength;
    const size_t count = (size_t)(&p->dockShadowOpacity - &p->blurStrength) + 1u;
    for (size_t i = 0; i < count; ++i) {
        if (sliders[i] > 100u) sliders[i] = 100u;
    }
}

static inline LGGlassPrefs LGLoadPrefs(void) {
    LGGlassPrefs p = LGDefaultPrefs();
    int fd = open(LG_PREFS_SNAPSHOT_PATH, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return p;
    LGGlassPrefs disk;
    ssize_t n = read(fd, &disk, sizeof(disk));
    close(fd);
    if (n == (ssize_t)sizeof(disk) &&
        disk.magic == LG_PREFS_MAGIC &&
        disk.version == LG_PREFS_VERSION) {
        LGSanitizePrefs(&disk);
        return disk;
    }
    return p;
}

static inline bool LGSavePrefs(const LGGlassPrefs *inPrefs) {
    if (!inPrefs) return false;
    LGGlassPrefs clean = *inPrefs;
    LGSanitizePrefs(&clean);
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.%d.tmp", LG_PREFS_SNAPSHOT_PATH, (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return false;
    bool ok = write(fd, &clean, sizeof(clean)) == (ssize_t)sizeof(clean);
    if (ok) fchmod(fd, 0644);
    close(fd);
    if (ok && rename(tmp, LG_PREFS_SNAPSHOT_PATH) == 0) {
        chmod(LG_PREFS_SNAPSHOT_PATH, 0644);
        return true;
    }
    unlink(tmp);
    return false;
}

// Piecewise-linear helper: 0 -> lo, 50 -> mid (default), 100 -> hi.
static inline float LGMapSlider3(uint8_t v, float lo, float mid, float hi) {
    if (v <= 50) {
        float t = (float)v / 50.0f;
        return lo + (mid - lo) * t;
    }
    float t = (float)(v - 50) / 50.0f;
    return mid + (hi - mid) * t;
}

static inline void LGMapLightAngleSinCos(uint8_t v, float *outSin, float *outCos) {
    if (v == 50u) {
        if (outSin) *outSin = 0.0f;
        if (outCos) *outCos = 1.0f;
        return;
    }
    const float rad = ((float)v - 50.0f) * (3.14159265358979323846f / 50.0f);
    if (outSin) *outSin = sinf(rad);
    if (outCos) *outCos = cosf(rad);
}

// --- Notification Optical Mappings (iOS 27.3 LockScreenNotificationsRecipe calibrated at v == 50) ---
// Derived from Apple iOS 27.3 (24C5058a) DesignLibrary.framework:
//   LockScreenNotificationsRecipe = ClearSpec + LockScreenControls.Modifier + Notif.Modifier
//   blurRadius = 3.0pt (sigma = 1.50pt), face black = 0.075, white = 1.15, sat = 1.06,
//   innerAmount = 0.50 * shortSide, innerHeight = 0.18 * shortSide, refined specular glow.
static inline float LGPrefsBlurSigmaPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->blurStrength, 0.0f, 1.50f, 5.24f);
}
static inline float LGPrefsBlurOpacityCenter(const LGGlassPrefs *p) {
    return LGMapSlider3(p->blurOpacity, 0.0f, 1.0f, 1.0f);
}
static inline float LGPrefsBlurOpacityEdge(const LGGlassPrefs *p) {
    return LGMapSlider3(p->edgeBlurOpacity, 0.0f, 0.5f, 1.0f);
}
static inline float LGPrefsGlassThicknessScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->glassThickness, 0.35f, 1.0f, 2.20f);
}
static inline float LGPrefsInnerRefractionScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->innerRefraction, 0.0f, 1.0f, 2.0f);
}
static inline float LGPrefsInnerRefractionHeightScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->innerRefractionHeight, 0.30f, 1.0f, 2.50f);
}
static inline float LGPrefsOuterRefractionShare(const LGGlassPrefs *p) {
    return LGMapSlider3(p->outerRefraction, 0.0f, 0.10f, 0.50f);
}
static inline float LGPrefsOuterRefractionScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->outerRefraction, 0.0f, 1.0f, 2.0f);
}
static inline float LGPrefsOuterThicknessScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->outerRefractionThickness, 0.40f, 1.0f, 2.20f);
}
static inline float LGPrefsEdgeWidthPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->edgeWidth, 2.0f, 8.0f, 18.0f);
}
static inline float LGPrefsChromaticSplitPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->chromaticSpread, 0.0f, 1.10f, 7.0f);
}
static inline float LGPrefsChromaticBandPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->chromaticBand, 3.0f, 7.0f, 22.0f);
}
static inline float LGPrefsChromaticFadePt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->chromaticBand, 1.0f, 2.5f, 7.5f);
}
static inline float LGPrefsGlassVisibilityBlend(const LGGlassPrefs *p) {
    if (p->glassOpacity <= 50u) {
        return LGMapSlider3(p->glassOpacity, 0.0f, 1.0f, 1.0f);
    }
    return 1.0f;
}
static inline float LGPrefsGlassExtraPresenceAlpha(const LGGlassPrefs *p) {
    if (p->glassOpacity <= 50u) return 0.0f;
    return ((float)(p->glassOpacity - 50u) / 50.0f) * 0.22f;
}
static inline float LGPrefsFaceBlackLift(const LGGlassPrefs *p) {
    return LGMapSlider3(p->faceLift, 0.0f, 0.075f, 0.26f);
}
static inline float LGPrefsFaceWhiteGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->faceLift, 0.90f, 1.15f, 1.30f);
}
static inline float LGPrefsLuminanceLift(const LGGlassPrefs *p) {
    return LGMapSlider3(p->faceLift, 0.0f, 19.0f / 255.0f, 64.0f / 255.0f);
}
static inline float LGPrefsColorSaturation(const LGGlassPrefs *p) {
    return LGMapSlider3(p->colorSaturation, 0.0f, 1.06f, 1.85f);
}
static inline void LGPrefsFaceFillRGBA(const LGGlassPrefs *p,
                                       bool isDark,
                                       float *outR, float *outG, float *outB, float *outA) {
    float r = 0.0f, g = 0.0f, b = 0.0f, a = 0.0f;
    if (p->faceFillTint < 50u) {
        a = ((float)(50u - p->faceFillTint) / 50.0f) * 0.42f;
        r = 0.0f; g = 0.0f; b = 0.0f;
    } else if (p->faceFillTint > 50u) {
        a = ((float)(p->faceFillTint - 50u) / 50.0f) * 0.42f;
        r = 1.0f; g = 1.0f; b = 1.0f;
    }
    float extraA = LGPrefsGlassExtraPresenceAlpha(p);
    if (extraA > 0.0001f) {
        float er = isDark ? 0.12f : 0.96f;
        float eg = isDark ? 0.13f : 0.97f;
        float eb = isDark ? 0.16f : 1.00f;
        float tot = a + extraA;
        if (tot > 0.0001f) {
            r = (r * a + er * extraA) / tot;
            g = (g * a + eg * extraA) / tot;
            b = (b * a + eb * extraA) / tot;
            a = fminf(tot, 0.65f);
        }
    }
    if (p->colorTemp != 50u) {
        float ta = (fabsf((float)p->colorTemp - 50.0f) / 50.0f) * 0.24f;
        float tr = (p->colorTemp < 50u) ? 0.46f : 1.00f;
        float tg = (p->colorTemp < 50u) ? 0.78f : 0.84f;
        float tb = (p->colorTemp < 50u) ? 1.00f : 0.56f;
        float tot = a + ta;
        if (tot > 0.0001f) {
            r = (r * a + tr * ta) / tot;
            g = (g * a + tg * ta) / tot;
            b = (b * a + tb * ta) / tot;
            a = fminf(tot, 0.70f);
        }
    }
    *outR = r; *outG = g; *outB = b; *outA = a;
}
static inline float LGPrefsEdgeGlowGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->edgeGlowStrength, 0.0f, 0.85f, 2.40f);
}
static inline float LGPrefsEdgeGlowMix(const LGGlassPrefs *p) {
    return LGMapSlider3(p->edgeGlowStrength, 0.0f, 0.72f, 1.0f);
}
static inline float LGPrefsEdgeGlowWidthScale(const LGGlassPrefs *p) {
    float thickFactor = 1.0f + (LGPrefsGlassThicknessScale(p) - 1.0f) * 0.45f;
    return fminf(fmaxf(LGMapSlider3(p->edgeGlowWidth, 0.35f, 0.72f, 2.40f) * thickFactor, 0.25f), 3.20f);
}
static inline float LGPrefsHighlightGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->highlightBoost, 0.40f, 1.12f, 2.20f);
}
static inline float LGPrefsHighlightBias(const LGGlassPrefs *p) {
    return LGMapSlider3(p->highlightBoost, 0.0f, 0.14f, 0.42f);
}
static inline float LGPrefsEdgeDarkGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->edgeDarkStrength, 0.0f, 1.0f, 2.5f);
}
static inline float LGPrefsInnerSoftShadeGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->innerSoftShade, 0.0f, 0.70f, 2.2f);
}
static inline float LGPrefsRearStackOpacityScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->rearStackOpacity, 0.0f, 1.0f, 2.5f);
}
static inline float LGPrefsRearStackBorderScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->rearStackBorder, 0.0f, 1.0f, 2.5f);
}
static inline float LGPrefsRearStackFillAlpha(const LGGlassPrefs *p, bool isDark) {
    float base = isDark ? 0.14f : 0.11f;
    return fminf(base * LGPrefsRearStackOpacityScale(p), 0.90f);
}
static inline float LGPrefsRearStackBorderAlpha(const LGGlassPrefs *p, bool isDark) {
    float base = isDark ? 0.26f : 0.30f;
    return fminf(base * LGPrefsRearStackBorderScale(p), 0.95f);
}
static inline float LGPrefsShadowOpacity(const LGGlassPrefs *p) {
    return LGMapSlider3(p->shadowOpacity, 0.0f, 0.022f, 0.22f);
}
static inline float LGPrefsShadowRadiusPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->shadowRadius, 0.5f, 4.0f, 24.0f);
}
static inline float LGPrefsShadowOffsetYPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->shadowOffsetY, 0.0f, 6.0f, 20.0f);
}
static inline float LGPrefsShadowRadius(const LGGlassPrefs *p) {
    return LGPrefsShadowRadiusPt(p);
}
static inline float LGPrefsShadowOffsetY(const LGGlassPrefs *p) {
    return LGPrefsShadowOffsetYPt(p);
}

// --- Folder Optical Mappings (exact 0.1.3 defaults at v == 50) ---
static inline float LGPrefsFolderThicknessScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->folderThickness, 0.40f, 1.0f, 2.00f);
}
static inline float LGPrefsFolderBlurSigmaPt(const LGGlassPrefs *p) {
    return LGMapSlider3(p->folderBlurStrength, 0.0f, 1.31f, 4.20f);
}
static inline float LGPrefsFolderRefractionScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->folderRefraction, 0.0f, 1.0f, 2.00f);
}
static inline float LGPrefsFolderGlowGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->folderEdgeGlow, 0.0f, 1.3f, 2.60f);
}
static inline float LGPrefsFolderGlowMix(const LGGlassPrefs *p) {
    return LGMapSlider3(p->folderEdgeGlow, 0.0f, 0.8f, 1.00f);
}
static inline float LGPrefsFolderGlowWidthScale(const LGGlassPrefs *p) {
    float thickFactor = 1.0f + (LGPrefsFolderThicknessScale(p) - 1.0f) * 0.45f;
    return fminf(fmaxf(LGMapSlider3(p->folderGlowWidth, 0.35f, 1.0f, 2.40f) * thickFactor, 0.25f), 3.00f);
}
static inline void LGPrefsFolderFaceFillRGBA(const LGGlassPrefs *p,
                                             float *outR, float *outG, float *outB, float *outA) {
    if (p->folderFaceTint < 50u) {
        float t = (float)(50u - p->folderFaceTint) / 50.0f;
        *outR = 0.0f; *outG = 0.0f; *outB = 0.0f; *outA = t * 0.38f;
    } else if (p->folderFaceTint > 50u) {
        float t = (float)(p->folderFaceTint - 50u) / 50.0f;
        *outR = 1.0f; *outG = 1.0f; *outB = 1.0f; *outA = t * 0.38f;
    } else {
        *outR = 0.0f; *outG = 0.0f; *outB = 0.0f; *outA = 0.0f;
    }
}
static inline float LGPrefsFolderShadowOpacity(const LGGlassPrefs *p) {
    return LGMapSlider3(p->folderShadowOpacity, 0.0f, 0.0156f, 0.08f);
}

// --- Dock Optical Mappings (exact 0.1.3 defaults at v == 50) ---
static inline float LGPrefsDockThicknessScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->dockThickness, 0.40f, 1.0f, 2.00f);
}
static inline float LGPrefsDockRefractionScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->dockRefraction, 0.0f, 0.75f, 1.80f);
}
static inline float LGPrefsDockGlowGain(const LGGlassPrefs *p) {
    return LGMapSlider3(p->dockEdgeGlow, 0.0f, 1.0f, 2.00f);
}
static inline float LGPrefsDockGlowMix(const LGGlassPrefs *p) {
    return LGMapSlider3(p->dockEdgeGlow, 0.0f, 0.48f, 1.00f);
}
static inline float LGPrefsDockGlowWidthScale(const LGGlassPrefs *p) {
    float thickFactor = 1.0f + (LGPrefsDockThicknessScale(p) - 1.0f) * 0.45f;
    return fminf(fmaxf(LGMapSlider3(p->dockGlowWidth, 0.35f, 1.0f, 2.40f) * thickFactor, 0.25f), 3.00f);
}
static inline float LGPrefsDockInnerShadow(const LGGlassPrefs *p) {
    return LGMapSlider3(p->dockInnerShadow, 0.0f, 0.06f * 1.8f * 0.8f, 0.22f);
}
static inline float LGPrefsDockShadowScale(const LGGlassPrefs *p) {
    return LGMapSlider3(p->dockShadowOpacity, 0.0f, 1.0f, 2.20f);
}
