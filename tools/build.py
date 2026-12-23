#!/usr/bin/env python3
"""Dual-architecture (roothide arm64e / rootless arm64) builder for LiquidGlass27."""
import argparse
import os
import shutil
import struct
import subprocess
import sys

VERSION = "1.0.1"
PACKAGE_ID = "com.ning.liquidglass27"

CORE_CPP = [
    "src/core/LGRecipe.cpp",
    "src/core/LGColor.cpp",
    "src/core/LGSpring.cpp",
    "src/core/LGFlex.cpp",
]

TWEAK_OBJCXX = [
    "src/config/LGConfig.mm",
    "src/render/LGMetalRenderer.mm",
    "src/render/LGBackdropCapture.mm",
    "src/render/LGGlassSurfaceView.mm",
    "src/render/LGLensController.mm",
    "src/controls/LGSwitchHook.mm",
    "src/controls/LGSliderHook.mm",
    "src/controls/LGSegmentedHook.mm",
    "src/controls/LGTabBarHook.mm",
    "src/controls/LGButtonToolbarHook.mm",
    "src/controls/LGMenuHook.mm",
    "src/controls/LGProgressiveBlurHook.mm",
    "src/Tweak.mm",
]

PREFS_OBJCXX = [
    "src/config/LGConfig.mm",
    "src/prefs/LGPrefsRootController.mm",
]


def run(cmd, env=None):
    print("+", " ".join(cmd))
    subprocess.check_call(cmd, env=env)


def check_macho_subtype(path: str, expect_arm64e: bool):
    with open(path, "rb") as f:
        data = f.read(16)
    magic, cputype, cpusubtype = struct.unpack("<IIi", data[:12])
    sub = cpusubtype & 0xFFFFFFFF
    print(f"Mach-O {os.path.basename(path)}: magic={hex(magic)} cpusubtype={hex(sub)}")
    if expect_arm64e and sub != 0x80000002:
        raise RuntimeError(f"{path} is NOT true arm64e (expected 0x80000002, got {hex(sub)})")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--arch", choices=["arm64", "arm64e"], required=True)
    parser.add_argument("--out-dir", default="build/out")
    args = parser.parse_args()

    is_roothide = (args.arch == "arm64e")
    deb_arch = "iphoneos-arm64e" if is_roothide else "iphoneos-arm64"
    prefix = "" if is_roothide else "var/jb/"

    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    clang = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "-f", "clang++"], text=True).strip()
    target = f"{args.arch}-apple-ios16.0"

    build_dir = os.path.abspath(f"build/{args.arch}")
    stage_dir = os.path.join(build_dir, "stage")
    if os.path.exists(build_dir):
        shutil.rmtree(build_dir)
    os.makedirs(stage_dir, exist_ok=True)
    os.makedirs(args.out_dir, exist_ok=True)

    # 1. Compile Metal shaders -> LiquidGlass27.metallib
    air_path = os.path.join(build_dir, "LiquidGlass.air")
    metallib_path = os.path.join(build_dir, "LiquidGlass27.metallib")
    run([
        "xcrun", "-sdk", "iphoneos", "metal",
        "-c", "src/core/shaders/LiquidGlass.metal",
        "-std=ios-metal2.4",
        "-mios-version-min=16.0",
        "-o", air_path,
    ])
    run(["xcrun", "-sdk", "iphoneos", "metallib", air_path, "-o", metallib_path])

    # Embed metallib directly into the dylib so RootHide/Rootless never fails to locate it
    metallib_cpp = os.path.join(build_dir, "LGMetallibData.cpp")
    raw_bytes = open(metallib_path, "rb").read()
    with open(metallib_cpp, "w", encoding="utf-8") as fp:
        fp.write("#include <stddef.h>\n")
        fp.write('extern "C" const unsigned char kLGMetallibData[] = {\n')
        for i in range(0, len(raw_bytes), 16):
            chunk = ", ".join(f"0x{b:02x}" for b in raw_bytes[i:i+16])
            fp.write(f"  {chunk},\n")
        fp.write("};\n")
        fp.write(f'extern "C" const unsigned int kLGMetallibLength = {len(raw_bytes)};\n')

    # 2. Compile Tweak dylib
    tweak_dylib = os.path.join(build_dir, "LiquidGlass27.dylib")
    common_flags = [
        "-target", target,
        "-isysroot", sdk,
        "-O2", "-fobjc-arc", "-std=c++17",
        "-Wall", "-Wno-unused-parameter",
        "-Isrc",
    ]
    if is_roothide:
        common_flags += ["-fno-ptrauth-objc-class-ro"]

    tweak_link = [
        "-dynamiclib",
        "-framework", "Foundation",
        "-framework", "UIKit",
        "-framework", "QuartzCore",
        "-framework", "CoreGraphics",
        "-framework", "Metal",
        "-Wl,-install_name,@rpath/LiquidGlass27.dylib",
    ]
    # Optional weak Substrate / RootHide linking if headers/libs present
    extra_lib_dirs = []
    for cand in ["/opt/theos/lib", "/usr/local/lib"]:
        if os.path.isdir(cand):
            extra_lib_dirs += ["-L", cand]
    if is_roothide and os.path.exists("/opt/theos/lib/iphone/roothide/libroothide.dylib"):
        tweak_link += ["-L/opt/theos/lib/iphone/roothide", "-Wl,-needed-lroothide"]

    run([clang] + common_flags + [metallib_cpp] + CORE_CPP + TWEAK_OBJCXX + extra_lib_dirs + tweak_link + ["-o", tweak_dylib])
    run(["strip", "-x", tweak_dylib])

    # 3. Compile Preferences Bundle
    prefs_bin = os.path.join(build_dir, "LiquidGlass27Prefs")
    prefs_link = [
        "-bundle",
        "-framework", "Foundation",
        "-framework", "UIKit",
        "-Wl,-undefined,dynamic_lookup",
    ]
    run([clang] + common_flags + PREFS_OBJCXX + prefs_link + ["-o", prefs_bin])
    run(["strip", "-x", prefs_bin])

    # 4. Codesign (ldid or codesign ad-hoc)
    for b in [tweak_dylib, prefs_bin]:
        if shutil.which("ldid"):
            run(["ldid", "-S", b])
        else:
            run(["codesign", "--force", "--sign", "-", b])
        check_macho_subtype(b, expect_arm64e=is_roothide)

    # 5. Stage package tree
    tweak_dir = os.path.join(stage_dir, prefix + "Library/MobileSubstrate/DynamicLibraries")
    res_dir = os.path.join(stage_dir, prefix + "Library/Application Support/LiquidGlass27/LiquidGlass27.bundle")
    prefs_bundle = os.path.join(stage_dir, prefix + "Library/PreferenceBundles/LiquidGlass27Prefs.bundle")
    prefs_loader = os.path.join(stage_dir, prefix + "Library/PreferenceLoader/Preferences")
    debian_dir = os.path.join(stage_dir, "DEBIAN")

    for d in [tweak_dir, res_dir, prefs_bundle, prefs_loader, debian_dir]:
        os.makedirs(d, exist_ok=True)

    shutil.copy2(tweak_dylib, os.path.join(tweak_dir, "LiquidGlass27.dylib"))
    shutil.copy2("packaging/LiquidGlass27.plist", os.path.join(tweak_dir, "LiquidGlass27.plist"))
    shutil.copy2(metallib_path, os.path.join(res_dir, "LiquidGlass27.metallib"))

    shutil.copy2(prefs_bin, os.path.join(prefs_bundle, "LiquidGlass27Prefs"))
    shutil.copy2("src/prefs/Resources/Info.plist", os.path.join(prefs_bundle, "Info.plist"))
    shutil.copy2("src/prefs/Resources/Root.plist", os.path.join(prefs_bundle, "Root.plist"))
    shutil.copy2("src/prefs/entry.plist", os.path.join(prefs_loader, "LiquidGlass27.plist"))

    depends = "mobilesubstrate, preferenceloader"
    if is_roothide:
        depends += ", roothide (>= 0.0.1)"

    control = (
        f"Package: {PACKAGE_ID}\n"
        f"Name: LiquidGlass27\n"
        f"Version: {VERSION}\n"
        f"Architecture: {deb_arch}\n"
        f"Description: Full native iOS 27 Liquid Glass UIKit engine ported 1:1 from @glass-hq/liquid-glass (Regular & Clear modes)\n"
        f"Maintainer: Ning\n"
        f"Author: Ning\n"
        f"Section: Tweaks\n"
        f"Depends: {depends}\n"
    )
    with open(os.path.join(debian_dir, "control"), "w", encoding="utf-8") as fp:
        fp.write(control)

    out_deb = os.path.join(args.out_dir, f"{PACKAGE_ID}_{VERSION}_{deb_arch}.deb")
    run([sys.executable, "tools/mkdeb.py", stage_dir, out_deb])


if __name__ == "__main__":
    main()
