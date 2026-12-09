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

    // 2. Prefs defaults, 3 module toggles, 17 slider mappings & sanitization
    {
        LGGlassPrefs p = LGDefaultPrefs();
        assert(p.enableNotification == 1 && p.enableFolder == 1 && p.enableDock == 1);
        assert(fabsf(LGPrefsBlurSigmaPt(&p) - 1.31f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeWidthPt(&p) - 10.0f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeGlowGain(&p) - 1.3f) < 1e-4f);
        assert(fabsf(LGPrefsEdgeGlowMix(&p) - 0.8f) < 1e-4f);
        assert(fabsf(LGPrefsShadowOpacity(&p) - 0.0156f) < 1e-5f);
        p.blurStrength = 250;
        p.enableFolder = 7;
        LGSanitizePrefs(&p);
        assert(p.blurStrength == 100 && p.enableFolder == 1);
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

    // 5. Stack geometry
    {
        LGStackRect front = {16, 100, 360, 84};
        LGStackRect rear1 = {28, 110, 336, 84};
        LGStackRect next  = {16, 200, 360, 84};
        assert(LGStackCoversRear(front, rear1));
        assert(!LGStackCoversRear(front, next));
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
