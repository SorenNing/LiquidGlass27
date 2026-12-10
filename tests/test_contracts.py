#!/usr/bin/env python3
"""Unified LiquidGlass 27 contract & regression guard suite."""
from pathlib import Path
import hashlib, importlib.util, json, plistlib, re, tempfile

P = Path(__file__).resolve().parents[1]
VENDOR = P / 'Vendor/Theseus/Sources/Theseus/Shaders/TheseusShaders.metal'
VENDOR_SHA256 = '608b0a6dd118a035c72c84009b56233d69e42b3020e95e9b184e72bf250db3fd'


def main():
    assert hashlib.sha256(VENDOR.read_bytes()).hexdigest() == VENDOR_SHA256, 'Vendor shader modified!'

    # Control & config checks
    ctrl = dict(line.split(': ', 1) for line in (P / 'control').read_text().splitlines() if ': ' in line)
    assert ctrl['Package'] == 'com.ning.liquidglass27'
    assert ctrl['Name'] == 'LiquidGlass 27'
    assert ctrl['Version'] == '0.1.6'
    assert ctrl['Author'] == 'Ning' and ctrl['Maintainer'] == 'Ning'
    conflicts = {c.strip() for c in ctrl['Conflicts'].split(',')}
    for old in ('com.ning.liquidnotification', 'com.ning.notificationplatterglass',
                'com.ning.glassfolder', 'com.ning.glassswitchdock'):
        assert old in conflicts, f'Missing Conflicts entry: {old}'

    cfg = json.loads((P / 'packaging/config.json').read_text())
    assert cfg['package'] == 'com.ning.liquidglass27'
    assert cfg['version'] == '0.1.6'
    assert cfg['author'] == 'Ning' and cfg['maintainer'] == 'Ning'

    # Filter plists
    sb_filter = plistlib.loads((P / 'src/Filter.plist').read_bytes())
    bb_filter = plistlib.loads((P / 'backboard/Filter.plist').read_bytes())
    assert sb_filter == {'Filter': {'Bundles': ['com.apple.springboard']}}
    assert bb_filter == {'Filter': {'Bundles': ['com.apple.backboardd']}}

    # Prefs plist & controller checks (3-card Root + 3 detail pages with numbered LGSliderCell)
    assert not list((P / 'prefs').rglob('*.png')), 'No PNG icons allowed in prefs'
    root_plist = plistlib.loads((P / 'prefs/Resources/Root.plist').read_bytes())
    groups = [it for it in root_plist['items'] if it.get('cell') == 'PSGroupCell']
    switches = [it for it in root_plist['items'] if it.get('cell') == 'PSSwitchCell']
    links = [it for it in root_plist['items'] if it.get('cell') == 'PSLinkCell']
    assert len(groups) == 3, f'Expected 3 root cards, got {len(groups)}'
    assert len(switches) == 3, f'Expected 3 switches, got {len(switches)}'
    assert {s['key'] for s in switches} == {'enableNotification', 'enableFolder', 'enableDock'}
    assert len(links) == 3, f'Expected 3 detail page links, got {len(links)}'
    assert {l['detail'] for l in links} == {
        'LGNotificationDetailController',
        'LGFolderDetailController',
        'LGDockDetailController',
    }
    prefs_mm = (P / 'prefs/LGPrefsController.mm').read_text()
    all_slider_keys = set()
    for fname, expected_cnt in [('Notification.plist', 27), ('Folder.plist', 8), ('Dock.plist', 7)]:
        sub = plistlib.loads((P / 'prefs/Resources' / fname).read_bytes())
        sub_sliders = [it for it in sub['items'] if it.get('cell') == 'PSSliderCell']
        assert len(sub_sliders) == expected_cnt, f'{fname}: expected {expected_cnt} sliders, got {len(sub_sliders)}'
        for idx, sl in enumerate(sub_sliders, 1):
            assert sl.get('cellClass') == 'LGSliderCell', f'{fname} slider {idx} must use LGSliderCell'
            assert str(sl.get('label', '')).startswith(f'{idx}. '), f'{fname} slider {idx} missing numbered title'
            key = sl['key']
            assert key not in all_slider_keys, f'Duplicate slider key across profiles: {key}'
            assert f'"{key}"' in prefs_mm, f'Slider key {key} missing from LGPrefsController.mm'
            all_slider_keys.add(key)
    assert len(all_slider_keys) == 42
    info_plist = plistlib.loads((P / 'prefs/Resources/Info.plist').read_bytes())
    assert info_plist['CFBundleShortVersionString'] == '0.1.6'
    assert info_plist['NSPrincipalClass'] == 'LGPrefsController'
    assert 'NSMutableArray *_specifiers' not in prefs_mm
    assert '[self valueForKey:@"_specifiers"]' in prefs_mm
    assert '@implementation LGSliderCell' in prefs_mm

    # Single constructor per process
    sb_ctors = [f.name for f in (P / 'src').glob('*.mm') if '__attribute__((constructor))' in f.read_text()]
    bb_ctors = [f.name for f in (P / 'backboard').glob('*.mm') if '__attribute__((constructor))' in f.read_text()]
    assert sb_ctors == ['LGTweakEntry.mm'], f'Expected single SpringBoard constructor, got {sb_ctors}'
    assert bb_ctors == ['LGBackboardRegister.mm'], f'Expected single backboardd constructor, got {bb_ctors}'

    # Single CABackdropLayer hook installer across entire SpringBoard frontend
    backdrop_hook_files = [f.name for f in (P / 'src').glob('*.mm')
                           if 'LGInstallBackdropSetter' in f.read_text()]
    assert backdrop_hook_files == ['LGCommon.mm'], f'Duplicate CABackdropLayer hooks: {backdrop_hook_files}'

    # Notification 0.1.5 + 0.1.3 stack, EvenOdd cutout & visibility-restore guards
    nh = (P / 'src/LGNotificationHooks.mm').read_text()
    npv = (P / 'src/LGNotificationPlatterView.mm').read_text()
    nag = (P / 'src/LGNotificationActionGlass.mm').read_text()
    for banned in ('LNNativeStackDepthKey', 'LNDimmingStackDepthKey', 'hasNativeStack'):
        assert banned not in nh, f'Regression: banned stack heuristic {banned} found'
    assert 'lg_setRearStackCutoutRect:' in nh and 'lg_setRearStackCutoutRect:' in npv
    assert 'kCAFillRuleEvenOdd' in npv
    assert '_visualStylingProviderForRecipe:category:andUserInterfaceStyle:' in npv
    assert '- (void)setHidden:(BOOL)hidden' in npv, 'Missing setHidden: visibility restore in NotificationPlatterView'
    assert '- (void)setAlpha:(CGFloat)alpha' in npv, 'Missing setAlpha: visibility restore in NotificationPlatterView'
    assert 'win.hidden || win.alpha <= 0.01' not in npv, 'Regression: deactivating on win.hidden kills lockscreen camera/notifications'
    assert 'CGRectIntersectsRect(frame, visibleBounds)' not in nh, 'Regression: offscreen stack reset causes triple-glass whiteout'
    assert 'LNUpdateViewportCulling' not in nh, 'Regression: per-scroll viewport culling causes flicker/stutter'
    assert '"isGrouped"' not in nh, 'Regression: gating stack detection on isGrouped breaks multi-app Lock Screen Stack mode'
    assert 'CGRectInset(_rearCutoutRect, 0.5, 0.5)' not in npv, 'Regression: shrinking cutout hole leaks rear fill into front card backdrop'
    assert 'LNRefreshStackListNow' not in nh, 'Regression: synchronous LNRefreshStackListNow causes 120Hz scroll stutter'
    assert 'LNIsActionControlView' in nh, 'Missing O(1) Class pointer filter in LNMaterialLayout'
    assert 'anyVertOverlap' in nh, 'Missing O(N) disjoint pre-check in LNRefreshStackList'
    assert 'LGNotifSetIfChanged(layer, @"reducesCaptureBitDepth", @NO);' in npv, 'Regression: reducesCaptureBitDepth=@YES forces 5-bit BGR5A1 banding!'
    assert 'LGRefreshAllTrackedActionGlass' in nag and 'LGRefreshAllTrackedActionGlass' in nh
    assert '@selector(setEnabled:)' in nag, 'Missing setEnabled: hook on CSQuickActionsButton'

    # Folder 0.1.6: 10-bit BGRA10_XR (zero 5-bit BGR5A1) + tiered 0.667x/0.5x + single-pass blur
    fm = (P / 'src/LGFolderModule.mm').read_text()
    assert 'LGSmallFolderBackdropView' in fm
    assert 'SBHLibraryCategoryPodBackgroundView' in fm
    assert 'LGPrefsFolderShadowOpacity' in fm
    assert 'gLGFolderRefreshVariant' in fm
    assert 'inputNormalizeEdges' not in fm and 'inputHardEdges' not in fm
    assert 'layerUsesGlobalGroupNamespace' not in fm
    assert '@"layerUsesCoreImageFilters"' in fm and '@"windowServerAware"' in fm
    assert 'incomingIsStockOrNil' in fm, 'Missing small-folder anti-detach guard in LGSmallSetBgViewHook'
    assert 'NSBundleDidLoadNotification' in fm, 'Missing lazy bundle load hook retry for App Library'
    assert 'LGFolderSetIfChanged(layer, @"reducesCaptureBitDepth", @NO);' in fm, 'Regression: reducesCaptureBitDepth=@YES forces 5-bit BGR5A1 banding!'
    assert 'lock.targetReducesBitDepth = NO;' in fm, 'Folder lock must keep 10-bit capture bit depth'
    assert 'LGIsSmallFolderView(view) ? (2.0 / 3.0) : 0.5' in fm, 'Folder must use tiered 0.667x small / 0.5x large scale'
    assert 'binding.cachedRefreshVariant == gLGFolderRefreshVariant' in fm, 'Folder must have O(1) steady-state fast path'

    # Dock 0.1.6: native 1.0x 10-bit BGRA10_XR single-pass (matches standalone dock27 0.1.32)
    dm = (P / 'src/LGDockModule.mm').read_text()
    assert 'LGDockAppearanceBegin' in dm
    assert 'SBDockView' in dm and 'SBFloatingDockPlatterView' in dm
    assert '(isDark ? 0.14 : 0.10) * 1.8 * 0.8' in dm
    assert 'LGPrefsDockShadowScale' in dm
    assert 'inputNormalizeEdges' not in dm and 'inputHardEdges' not in dm
    assert '@"layerUsesCoreImageFilters"' in dm and '@"windowServerAware"' in dm
    assert '[layer setValue:@YES forKey:@"ignoresScreenClip"]' in dm, 'Dock must keep ignoresScreenClip=@YES'
    assert '[layer setValue:@1.0 forKey:@"scale"]' in dm, 'Dock must use native 1.0x capture scale'
    assert '[layer setValue:@NO forKey:@"reducesCaptureBitDepth"]' in dm, 'Regression: reducesCaptureBitDepth=@YES forces 5-bit BGR5A1 banding!'
    assert 'kHasDirectEnabled' in dm, 'Dock must re-verify enabled==YES on backdrop layer'

    # Unified renderer & backboard guards
    rend = (P / 'backboard/LGTheseusClearRenderer.mm').read_text()
    bbr = (P / 'backboard/LGBackboardRender.mm').read_text()
    assert 'LGTheseusComputeLinearBlurTaps' in rend
    assert 'EncodeCropPass(' not in rend
    assert 'detailTex' not in rend, 'Folder must use unified blur without 3rd detailTex scratch'
    assert 'useSinglePassBlur' in rend and 'kSinglePassMaxSigmaPt' in rend, 'Missing single-pass in-shader blur dispatch'
    assert '1.55f' in rend, 'Single-pass blur step must be clamped <= 1.55px for zero ghosting'
    assert 'ThreadLocalRenderFastCache' in rend, 'Missing lock-free thread-local renderer fast cache'
    assert 'notify_register_dispatch(name,' in bbr, 'Backboard slot geometry must use push dispatch (zero per-frame notify_check)'
    assert 'notify_check(' not in bbr, 'Regression: per-frame notify_check syscall in backboardd render thread'
    assert 'compositeNotif' in rend and 'compositeFolder' in rend and 'compositeDock' in rend
    assert 'BuildPipeline(device, vert, fragDock, destFormat, NO)' in rend, 'Dock pipeline must disable blending for DontCare safety'
    assert 'LGPrefsDockInnerShadow' in rend
    assert '0.06f * 1.8f * 0.8f' in (P / 'src/LGGlassPrefs.h').read_text()
    assert 'LGPrefsDockRefractionScale' in rend
    assert 'LGEmbeddedShaderMetallib.inc' in rend
    assert 'kClearDetailShare = 0.5f;' in rend
    assert 'kClearCoarseShare = 1.0f;' in rend
    assert 'kBlurSoftnessPt = 0.33f;' in rend
    assert 'kMaxPoolTextures = 48;' in rend
    assert 'if (gTexturePool->size() < kMaxPoolTextures)' in rend
    assert 'gCachedPackedGeometry' in bbr, 'Backboard slot geometry cache must be lock-free atomic'
    assert 'LGTheseusResolveSurfaceRectsWithOrigin' in bbr, 'Backboard must pass calibrated worldOrigin for screen-clip mapping'
    assert 'LGTheseusRenderDockToDestinationWithPrefs' in bbr, 'Backboard must pass independent Dock prefs'
    assert 'params.lens26Blue1' in rend, 'Renderer must upload screen-clip offset & clipped size to shader'
    assert 'outParams->lens26Blue0' in rend, 'Renderer must upload glow width / light angle / visibility blend'
    assert 'ThreadLocalBlurPassDesc' in rend and 'ThreadLocalFinalPassDesc' in rend and 'ThreadLocalDockPassDesc' in rend, 'Renderer must use zero-lock thread-local MTLRenderPassDescriptor'

    spec = importlib.util.spec_from_file_location('unified_shader', P / 'tools/unified-shader.py')
    us = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(us)
    with tempfile.TemporaryDirectory() as tmp:
        out_metal = Path(tmp) / 'check.metal'
        us.build(out_metal)
        metal_src = out_metal.read_text()
    metal_entries = set(re.findall(r'^\s*(?:vertex|fragment|kernel)\s+\S+\s+(\w+)\s*\(', metal_src, re.M))
    renderer_lookups = set(re.findall(r'newFunctionWithName:@"([^"]+)"', rend))
    assert renderer_lookups, 'Renderer must look up Metal entry points'
    missing_entries = renderer_lookups - metal_entries
    assert not missing_entries, f'Renderer looks up non-existent Metal entry points: {missing_entries} (have {metal_entries})'

    # Workflow manual-only guard
    wf = (P / '.github/workflows/build-manual.yml').read_text()
    assert 'workflow_dispatch:' in wf
    assert 'push:' not in wf and 'pull_request:' not in wf
    assert 'macos-15-intel' in wf

    print('CONTRACTS OK: LiquidGlass 27 0.1.6 unified single-engine invariants verified')


if __name__ == '__main__':
    main()
