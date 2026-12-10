#!/usr/bin/env python3
"""Compile & run native C++17 verification for IPC, Prefs, Slots, RouteTable, DockAppearance, StackGeometry & SurfaceMapping."""
from pathlib import Path
import shutil, subprocess, tempfile

P = Path(__file__).resolve().parents[1]


def extract_surface_mapping():
    hdr = (P / 'backboard/LGTheseusClearRenderer.h').read_text()
    start = hdr.index('// LG_SURFACE_MAPPING_BEGIN')
    end = hdr.index('// LG_SURFACE_MAPPING_END')
    return hdr[start:end]


HARNESS = r'''
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "LGGlassIPC.h"
#include "LGGlassPrefs.h"
#include "LGGlassSlots.h"
#include "LGDockAppearance.h"
#include "LGStackGeometry.h"
#include "LGBackboardRouteTable.h"
#include "LGExactCache.h"

SURFACE_MAPPING_CODE

int main(void) {
    // 1. IPC pack/unpack across all 3 profiles
    {
        uint64_t p1 = LGPackGeometryState(360.0f, 82.5f, 24.0f, 3.0f, true, false);
        LGGeometryState g1 = LGUnpackGeometryState(p1);
        assert(g1.valid && fabsf(g1.widthPt - 360.0f) < 0.1f && fabsf(g1.heightPt - 82.5f) < 0.1f);
        assert(fabsf(g1.cornerRadiusPt - 24.0f) < 0.1f && fabsf(g1.screenScale - 3.0f) < 0.01f);
        assert(g1.isDark && !g1.continuousCapsule);

        uint64_t p2 = LGPackGeometryState(378.0f, 94.0f, 47.0f, 3.0f, false, true);
        LGGeometryState g2 = LGUnpackGeometryState(p2);
        assert(g2.valid && !g2.isDark && g2.continuousCapsule);
        assert(!LGUnpackGeometryState(0ULL).valid);
    }

    // 2. Prefs v2 defaults, 3 module toggles, 42 independent sliders (27 Notif + 8 Folder + 7 Dock)
    {
        LGGlassPrefs p = LGDefaultPrefs();
        assert(p.version == LG_PREFS_VERSION);
        assert(p.enableNotification == 1 && p.enableFolder == 1 && p.enableDock == 1);
        // Notification defaults == 0.1.6 crystal-clear liquid glass calibrated
        assert(fabsf(LGPrefsBlurSigmaPt(&p) - 1.31f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeWidthPt(&p) - 9.5f) < 1e-4f);
        assert(fabsf(LGPrefsFaceBlackLift(&p) - 0.098f) < 1e-4f);
        assert(fabsf(LGPrefsFaceWhiteGain(&p) - 1.10f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeGlowGain(&p) - 1.22f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeGlowMix(&p) - 0.80f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeGlowWidthScale(&p) - 0.95f) < 1e-4f);
        assert(fabsf(LGPrefsHighlightGain(&p) - 1.24f) < 1e-4f);
        assert(fabsf(LGPrefsHighlightBias(&p) - 0.19f) < 1e-4f);
        assert(fabsf(LGPrefsInnerSoftShadeGain(&p) - 0.90f) < 1e-4f);
        assert(fabsf(LGPrefsShadowOpacity(&p) - 0.022f) < 1e-5f);
        assert(fabsf(LGPrefsShadowRadiusPt(&p) - 4.0f) < 1e-4f);
        assert(fabsf(LGPrefsShadowOffsetYPt(&p) - 6.0f) < 1e-4f);
        assert(fabsf(LGPrefsGlassThicknessScale(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsChromaticSplitPt(&p) - 1.45f) < 1e-4f);
        assert(fabsf(LGPrefsChromaticBandPt(&p) - 8.5f) < 1e-4f);
        assert(fabsf(LGPrefsGlassVisibilityBlend(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsRearStackOpacityScale(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsRearStackFillAlpha(&p, false) - 0.15f) < 1e-4f);
        assert(fabsf(LGPrefsRearStackFillAlpha(&p, true) - 0.17f) < 1e-4f);
        assert(fabsf(LGPrefsRearStackBorderAlpha(&p, false) - 0.28f) < 1e-4f);
        assert(fabsf(LGPrefsRearStackBorderAlpha(&p, true) - 0.24f) < 1e-4f);
        // Folder defaults == 0.1.3 parity
        assert(fabsf(LGPrefsFolderThicknessScale(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsFolderBlurSigmaPt(&p) - 1.31f) < 1e-4f);
        assert(fabsf(LGPrefsFolderRefractionScale(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsFolderGlowGain(&p) - 1.3f) < 1e-4f);
        assert(fabsf(LGPrefsFolderGlowMix(&p) - 0.8f) < 1e-4f);
        assert(fabsf(LGPrefsFolderShadowOpacity(&p) - 0.0156f) < 1e-5f);
        // Dock defaults == 0.1.3 parity
        assert(fabsf(LGPrefsDockThicknessScale(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsDockRefractionScale(&p) - 0.75f) < 1e-5f);
        assert(fabsf(LGPrefsDockGlowGain(&p) - 1.0f) < 1e-5f);
        assert(fabsf(LGPrefsDockGlowMix(&p) - 0.48f) < 1e-4f);
        assert(fabsf(LGPrefsDockInnerShadow(&p) - 0.06f * 1.8f * 0.8f) < 1e-5f);
        assert(fabsf(LGPrefsDockShadowScale(&p) - 1.0f) < 1e-5f);

        // Sanitize clamp across all 42 sliders
        p.blurStrength = 250;
        p.folderBlurStrength = 200;
        p.dockShadowOpacity = 180;
        p.enableFolder = 7;
        LGSanitizePrefs(&p);
        assert(p.blurStrength == 100 && p.folderBlurStrength == 100 && p.dockShadowOpacity == 100);
        assert(p.enableFolder == 1);

        // Profile independence in LGRenderUniformKey & per-scope resets
        LGGlassPrefs a = LGDefaultPrefs();
        LGGlassPrefs b = LGDefaultPrefs();
        b.folderBlurStrength = 90;
        b.dockEdgeGlow = 10;
        LGRenderUniformKey kNotifA{LGProfileNotification, 400, 100, 23.5f, 3.0f, 1.5f, false, false, a};
        LGRenderUniformKey kNotifB{LGProfileNotification, 400, 100, 23.5f, 3.0f, 1.5f, false, false, b};
        assert(kNotifA == kNotifB);
        LGRenderUniformKey kFolderA{LGProfileFolder, 192, 192, 14.375f, 3.0f, 1.5f, false, false, a};
        LGRenderUniformKey kFolderB{LGProfileFolder, 192, 192, 14.375f, 3.0f, 1.5f, false, false, b};
        assert(!(kFolderA == kFolderB));
        b.folderBlurStrength = 50;
        LGRenderUniformKey kFolderB2{LGProfileFolder, 192, 192, 14.375f, 3.0f, 1.5f, false, false, b};
        assert(kFolderA == kFolderB2);
        LGRenderUniformKey kDockA{LGProfileDock, 1062, 280, 41.0f, 3.0f, 0.0f, false, false, a};
        LGRenderUniformKey kDockB{LGProfileDock, 1062, 280, 41.0f, 3.0f, 0.0f, false, false, b};
        assert(!(kDockA == kDockB));

        LGGlassPrefs c = LGDefaultPrefs();
        c.colorTemp = 80;
        c.folderThickness = 75;
        c.dockThickness = 25;
        LGResetFolderPrefs(&c);
        assert(c.folderThickness == 50 && c.colorTemp == 80 && c.dockThickness == 25);
        LGResetDockPrefs(&c);
        assert(c.dockThickness == 50 && c.colorTemp == 80);
        LGResetNotificationPrefs(&c);
        assert(c.colorTemp == 50);
    }

    // 3. Slots allocator
    {
        bool used[LG_NOTIF_SLOT_COUNT] = {};
        uint32_t s = 0;
        for (uint32_t i = 0; i < LG_NOTIF_SLOT_COUNT; ++i) {
            assert(LGSlotAcquire(used, LG_NOTIF_SLOT_COUNT, &s) && s == i);
        }
        assert(!LGSlotAcquire(used, LG_NOTIF_SLOT_COUNT, &s));
        LGSlotRelease(used, LG_NOTIF_SLOT_COUNT, 77);
        assert(LGSlotAcquire(used, LG_NOTIF_SLOT_COUNT, &s) && s == 77);
    }

    // 4. Dock appearance black-flash guard
    {
        LGDockAppearanceState st = LGDockAppearanceBegin(10.0, 1.0);
        assert(LGDockAppearanceHolds(st, 10.2, true, 0.0));
        assert(!LGDockAppearanceHolds(st, 11.2, true, 0.0));
        assert(!LGDockAppearanceHolds(st, 10.2, false, 0.0));
        assert(LGDockRenderDark(true, true, false) == true);
        assert(LGDockRenderDark(false, false, true) == true);
    }

    // 5. Stack geometry (normal, flush, tucked, taller rear card above/below, separate non-overlapping)
    {
        LGStackRect front = {16, 100, 360, 80};
        LGStackRect rearNormal = {28, 110, 336, 80};
        LGStackRect rearFlush  = {28, 100, 336, 80};
        LGStackRect rearTucked = {36, 104, 320, 68};
        LGStackRect rearTall   = {28, 108, 336, 139};
        // Tall 4-line notification stacked behind shorter 1-line front card (rear.y well above front.y)
        LGStackRect frontShort = {16, 650, 360, 72};
        LGStackRect rearTallBehindShort = {28, 592, 336, 140};
        LGStackRect rearDepth2 = {40, 668, 312, 72};
        LGStackRect nextCard   = {16, 192, 360, 80};
        LGStackRect aboveCard  = {16, 10, 360, 80};
        assert(LGStackCoversRear(front, rearNormal));
        assert(LGStackCoversRear(front, rearFlush));
        assert(LGStackCoversRear(front, rearTucked));
        assert(LGStackCoversRear(front, rearTall));
        assert(LGStackCoversRear(frontShort, rearTallBehindShort));
        assert(LGStackCoversRear(frontShort, rearDepth2));
        assert(!LGStackCoversRear(front, nextCard));
        assert(!LGStackCoversRear(front, aboveCard));
    }

    // 6. Unified 16384-slot lock-free RouteTable across all 4104 atoms (Notif + Folder + Dock)
    {
        LGBackboardRouteTable table;
        uint32_t atom = 1000;
        size_t inserted = 0;
        for (uint32_t slot = 0; slot < LG_MAX_SLOTS; ++slot) {
            LGGlassProfile prof = (slot < LG_FOLDER_SLOT_BASE) ? LGProfileNotification
                                : (slot < LG_DOCK_SLOT_MAIN) ? LGProfileFolder
                                : LGProfileDock;
            for (unsigned v = 0; v < 4; ++v) {
                bool isNew = false;
                bool dark = (v >= 2);
                assert(table.insert(++atom, slot, dark, prof, &isNew) && isNew);
                ++inserted;
            }
        }
        assert(inserted == (size_t)LG_MAX_SLOTS * 4);
        // Verify lookup accuracy for all 3 profiles
        uint32_t gotSlot = 0; bool gotDark = false; LGGlassProfile gotProf = LGProfileNotification;
        assert(table.lookup(1001, &gotSlot, &gotDark, &gotProf));
        assert(gotSlot == 0 && !gotDark && gotProf == LGProfileNotification);
        uint32_t folderAtom = 1000 + LG_FOLDER_SLOT_BASE * 4 + 3;
        assert(table.lookup(folderAtom, &gotSlot, &gotDark, &gotProf));
        assert(gotSlot == LG_FOLDER_SLOT_BASE && gotDark && gotProf == LGProfileFolder);
        uint32_t dockAtom = 1000 + LG_DOCK_SLOT_MAIN * 4 + 4;
        assert(table.lookup(dockAtom, &gotSlot, &gotDark, &gotProf));
        assert(gotSlot == LG_DOCK_SLOT_MAIN && gotDark && gotProf == LGProfileDock);
        assert(!table.lookup(999999));
    }

    // 7. Surface mapping (exact, pooled, closing zoom, fullscreen reject, sliver reject)
    {
        LGGeometryState notifGeom = LGUnpackGeometryState(LGPackGeometryState(360.0f, 84.0f, 24.0f, 3.0f, true, false));
        LGTheseusSurfaceMapping m{};
        assert(LGTheseusResolveSurface(540, 126, 540, 126, &notifGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.coversFullDestination && !m.cropSource);

        // Reject fullscreen framebuffer
        assert(LGTheseusResolveSurface(1290, 2796, 1290, 2796, &notifGeom, &m) == LGTheseusSurfaceNeedsRegion);
        // Reject thin sliver
        assert(LGTheseusResolveSurface(4, 192, 4, 192, &notifGeom, &m) == LGTheseusSurfaceNeedsRegion);

        // Pooled folder sub-rect 256x256 with active 205x205
        LGGeometryState folderGeom = LGUnpackGeometryState(LGPackGeometryState(64.0f, 64.0f, 14.375f, 3.0f, false, false));
        LGSurfaceRect active = {0, 0, 205, 205};
        assert(LGTheseusResolveSurfaceRects(256, 256, &active, 256, 256, &active, &folderGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.cropSource && !m.coversFullDestination && m.cropW == 205 && m.cropH == 205);

        // Real-device pooled atlas backing (1354x750 -> 1206x318) carrying exact 192x192 / 194x194 small folder
        LGSurfaceRect sfSrc = {0, 0, 192, 192};
        LGSurfaceRect sfDst = {0, 0, 194, 194};
        assert(LGTheseusResolveSurfaceRects(1354, 750, &sfSrc, 1206, 318, &sfDst, &folderGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.cropSource && !m.coversFullDestination && m.cropW == 192 && m.cropH == 192);
        // Fullscreen framebuffer must STILL be hard-rejected even with small sub-rects
        assert(LGTheseusResolveSurfaceRects(1290, 2796, &sfSrc, 1290, 2796, &sfDst, &folderGeom, &m) == LGTheseusSurfaceNeedsRegion);

        // 0.1.3 Screen-clip-aware full-geometry mapping tests:
        // (a) App Library pod (170x170 @3x -> 510x510) clipped at RIGHT edge (387x510, dstWorldX=903)
        LGGeometryState podGeom = LGUnpackGeometryState(LGPackGeometryState(170.0f, 170.0f, 23.0f, 3.0f, true, false));
        LGSurfaceRect podRight = {0, 0, 387, 510};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(512, 512, &podRight, 512, 512, &podRight,
               LGProfileFolder, true, 903, 600, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullWidthPx - 510.0f) < 1.0f && fabsf(m.fullHeightPx - 510.0f) < 1.0f);
        assert(fabsf(m.clipOffsetX) < 0.5f && fabsf(m.clipOffsetY) < 0.5f);

        // (b) App Library pod clipped at BOTTOM edge (510x210, dstWorldY=2586) and thin 2px edge (510x2)
        LGSurfaceRect podBottom = {0, 0, 510, 210};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(510, 210, &podBottom, 510, 210, &podBottom,
               LGProfileFolder, true, 60, 2586, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullWidthPx - 510.0f) < 1.0f && fabsf(m.fullHeightPx - 510.0f) < 1.0f);
        assert(fabsf(m.clipOffsetY) < 0.5f);
        LGSurfaceRect podThinBottom = {0, 0, 510, 2};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(510, 2, &podThinBottom, 510, 2, &podThinBottom,
               LGProfileFolder, true, 60, 2794, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullHeightPx - 510.0f) < 1.0f && fabsf(m.clipOffsetY) < 0.5f);

        // (c) App Library pod clipped at BOTH BOTTOM & RIGHT (240x310, dstWorldX=1050, dstWorldY=2486)
        LGSurfaceRect podCorner = {0, 0, 240, 310};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(256, 320, &podCorner, 256, 320, &podCorner,
               LGProfileFolder, true, 1050, 2486, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullWidthPx - 510.0f) < 1.0f && fabsf(m.fullHeightPx - 510.0f) < 1.0f);
        assert(fabsf(m.clipOffsetX) < 0.5f && fabsf(m.clipOffsetY) < 0.5f);

        // (d) App Library pod clipped at TOP edge (510x120, dstWorldY=0) -> clipOffsetY = 390
        LGSurfaceRect podTop = {0, 0, 510, 120};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(510, 120, &podTop, 510, 120, &podTop,
               LGProfileFolder, true, 60, 0, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullHeightPx - 510.0f) < 1.0f && fabsf(m.clipOffsetY - 390.0f) < 1.0f);

        // (d2) 0.5x low-power App Library pod (170x170 @3x -> 255x255 unclipped, 194x255 right clip, 120x155 corner clip)
        LGSurfaceRect podHalfUnclipped = {0, 0, 255, 255};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(256, 256, &podHalfUnclipped, 256, 256, &podHalfUnclipped,
               LGProfileFolder, true, 60, 400, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(!m.isClipped && fabsf(m.pixelsPerPoint - 1.5f) < 0.05f && fabsf(m.fullWidthPx - 255.0f) < 1.0f);
        LGSurfaceRect podHalfRight = {0, 0, 194, 255};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(256, 256, &podHalfRight, 256, 256, &podHalfRight,
               LGProfileFolder, true, 903, 600, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.pixelsPerPoint - 1.5f) < 0.05f && fabsf(m.fullWidthPx - 255.0f) < 1.0f);
        LGSurfaceRect podHalfCorner = {0, 0, 120, 155};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(128, 160, &podHalfCorner, 128, 160, &podHalfCorner,
               LGProfileFolder, true, 1050, 2486, &podGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.pixelsPerPoint - 1.5f) < 0.05f &&
               fabsf(m.fullWidthPx - 255.0f) < 1.0f && fabsf(m.fullHeightPx - 255.0f) < 1.0f);

        // (e) Small folder (64x64 @3x -> 192x192) clipped at LEFT edge (18x192, dstWorldX=0) -> clipOffsetX = 174
        LGSurfaceRect sfLeft = {0, 0, 18, 192};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(64, 192, &sfLeft, 64, 192, &sfLeft,
               LGProfileFolder, true, 0, 400, &folderGeom, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullWidthPx - 192.0f) < 1.0f && fabsf(m.clipOffsetX - 174.0f) < 1.0f);

        // (f) Notification card (402x94.6875, 0.485x backdrop -> 585x138) clipped at bottom (585x8, dstWorldY=2788)
        LGGeometryState nCard = LGUnpackGeometryState(LGPackGeometryState(402.0f, 94.6875f, 23.5f, 3.0f, false, false));
        LGSurfaceRect nClip = {0, 0, 585, 8};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(585, 8, &nClip, 585, 8, &nClip,
               LGProfileNotification, true, 14, 2788, &nCard, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullWidthPx - 585.0f) < 1.0f && fabsf(m.fullHeightPx - 137.8f) < 1.5f);
        assert(fabsf(m.clipOffsetY) < 0.5f);

        // (g) Lockscreen quick-action button (50x50 -> 75x75) clipped at top (75x10, dstWorldY=0) -> clipOffsetY = 65
        LGGeometryState qBtn = LGUnpackGeometryState(LGPackGeometryState(50.0f, 50.0f, 25.0f, 3.0f, true, true));
        LGSurfaceRect qClip = {0, 0, 75, 10};
        assert(LGTheseusResolveSurfaceRectsWithOrigin(75, 10, &qClip, 75, 10, &qClip,
               LGProfileNotification, true, 1000, 0, &qBtn, &m) == LGTheseusSurfaceLocal);
        assert(m.isClipped && fabsf(m.fullHeightPx - 75.0f) < 1.0f && fabsf(m.clipOffsetY - 65.0f) < 1.0f);

        // Dock dimension matcher
        assert(LGDockDimensionMatches(1074, 1074));
        assert(LGDockDimensionMatches(1074, 1138));
        assert(!LGDockDimensionMatches(1, 1074));
    }

    printf("BACKEND SURFACE, IPC, PREFS, SLOTS, DOCK, STACK & 4104-ATOM ROUTE TABLE OK\n");
    return 0;
}
'''


def main():
    cxx = shutil.which('clang++') or shutil.which('g++') or shutil.which('c++')
    assert cxx, 'No host C++ compiler found'
    code = HARNESS.replace('SURFACE_MAPPING_CODE', extract_surface_mapping())
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / 'test_surface.cpp'
        exe = Path(td) / 'test_surface'
        src.write_text(code)
        subprocess.run([
            cxx, '-std=c++17', '-Wall', '-Wextra', '-Werror',
            f'-I{P / "src"}', f'-I{P / "backboard"}',
            str(src), '-lm', '-o', str(exe),
        ], check=True)
        subprocess.run([str(exe)], check=True)


if __name__ == '__main__':
    main()
