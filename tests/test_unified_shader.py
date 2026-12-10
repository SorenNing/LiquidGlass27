#!/usr/bin/env python3
"""Verify unified LiquidGlass 27 Metal shader generation & linear-paired Gaussian blur math."""
from pathlib import Path
import importlib.util, math, tempfile

P = Path(__file__).resolve().parents[1]


def main():
    spec = importlib.util.spec_from_file_location('unified_shader', P / 'tools/unified-shader.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)

    with tempfile.TemporaryDirectory() as td:
        out = Path(td) / 'TheseusLiquidGlass27.metal'
        proof = mod.build(out)
        text = out.read_text()

        assert proof['unifiedSingleMetallib'] is True
        assert proof['vendorUnmodified'] is True
        assert proof['linearPairedBlurTaps'] is True
        assert 'constant int kLGProfile [[function_constant(0)]];' in text
        assert '#define LG_PROFILE_NOTIF' in text
        assert '#define LG_PROFILE_FOLDER' in text
        assert '#define LG_PROFILE_DOCK' in text
        assert 'constant float2* taps [[buffer(1)]]' in text
        assert 'constant float4& uvBounds [[buffer(2)]]' in text
        assert 'lgMapSubrectUV' in text
        assert 'lgNotifFrostSample' in text
        assert 'lgFolderFrostSample' not in text, 'Folder must share unified 2-pass lgNotifFrostSample'
        assert 'lgNotifPlatterShadeAlpha' in text
        assert 'lgHalfResBackdropClamped' not in text, '25-tap 5x5 backdrop loop must stay removed'
        assert 'if (LG_PROFILE_NOTIF || LG_PROFILE_FOLDER)' in text, 'Missing specialized low-power Notif/Folder fast path'
        assert 'FAST INTERIOR SHORT-CIRCUIT' in text, 'Missing interior fast short-circuit'
        assert 'lgSinglePassBlur9' in text, 'Missing single-pass 9-tap hardware-bilinear Gaussian'
        assert 'depth3xCheck < 68.0f' in text, 'Notification interior short-circuit threshold must be tightened to 68px'
        assert 'crispPrism' in text, 'Edge dispersion prism must use crisp single-tap sampling'
        assert 'float2 lgClipSize = (params.lens26Blue1.z > 0.5)' in text
        assert 'float2 toUV = params.stretchScale / max(lgClipSize, float2(1.0));' in text
        assert 'params.lens26Blue0.x' in text
        assert 'params.lens26Blue0.y' in text
        assert 'params.lens26Blue0.w' in text
        assert 'lnApplyAdaptiveLegibilityVeil' not in text
        assert 'float glowGain = params.flexBigBlue.y;' in text
        assert 'float glowMix  = clamp(params.flexBigBlue.z, 0.0f, 1.0f);' in text
        assert '1.3f' in text
        # Verify no undefined identifier regressions in taps line
        assert '((LG_PROFILE_NOTIF && params.glassRim.x > 0.0) ? 5 : LENS_SPECTRUM_TAPS)' in text
        # Verify balanced braces
        assert text.count('{') == text.count('}'), 'Unbalanced braces in generated Metal shader'
        assert text.count('(') == text.count(')'), 'Unbalanced parens in generated Metal shader'

    # Verify linear-paired Gaussian blur taps match discrete 2R+1 convolution to < 1e-6 (including Folder R=32)
    max_err = 0.0
    for radius, sigma in ((1, 0.6), (4, 1.5), (9, 3.0), (12, 4.0), (24, 8.0), (32, 10.5)):
        raw_w = [math.exp(-(i * i) / (2.0 * sigma * sigma)) for i in range(radius + 1)]
        norm = raw_w[0] + 2.0 * sum(raw_w[1:])
        w = [x / norm for x in raw_w]
        taps = [(0.0, w[0])]
        i = 1
        while i <= radius:
            if i + 1 <= radius:
                ws = w[i] + w[i + 1]
                off = (i * w[i] + (i + 1) * w[i + 1]) / ws
                taps.append((off, ws))
                i += 2
            else:
                taps.append((float(i), w[i]))
                i += 1
        assert abs((taps[0][1] + 2.0 * sum(wt for _, wt in taps[1:])) - 1.0) < 1e-6
        sig = [math.sin(k * 0.37) + 0.5 * math.cos(k * 0.81) for k in range(160)]
        c = 80
        disc = w[0] * sig[c] + sum(w[k] * (sig[c + k] + sig[c - k]) for k in range(1, radius + 1))

        def lin(x):
            lo = int(math.floor(x))
            t = x - lo
            return sig[lo] * (1.0 - t) + sig[lo + 1] * t

        paired = taps[0][1] * sig[c] + sum(wt * (lin(c + off) + lin(c - off)) for off, wt in taps[1:])
        err = abs(disc - paired)
        max_err = max(max_err, err)
        assert err < 1e-6, f'Linear blur diverged at R={radius}: {err}'

    print(f'UNIFIED SHADER OK: 3 profiles specialized, balanced syntax, linear blur max_err={max_err:.2e}')


if __name__ == '__main__':
    main()
