# LiquidGlass 27 (`com.ning.liquidglass27`) 0.1.0

Unified iOS 27 **Theseus Clear** Metal liquid glass engine combining **Notifications**, **Folders & App Library**, and **Dock** into **one single `backboardd` backend**, **one single `SpringBoard` frontend**, and **one native Settings page** (Author: `Ning`).

## Unified Single-Engine Architecture (Scheme A)
- **Single `backboardd` backend (`LiquidGlass27Backboard.dylib`)**:
  - One embedded `.metallib` compiled from unmodified `Vendor/Theseus/Sources/Theseus/Shaders/TheseusShaders.metal` with Metal function constant `kLGProfile [[function_constant(0)]]`:
    - `0 = LGProfileNotification`: Notification 27 `0.1.5` crystal-clear liquid glass, 17 live sliders (`flexBigBlue`), custom lateral/corner shade, 2-pass linear-paired 32-bit `BGRA8Unorm` blur, 5-tap rim dispersion, opaque exterior.
    - `1 = LGProfileFolder`: Folder 27 `0.1.16` original Theseus Clear lateral/corner dark band, 2-stage linear-paired 32-bit `BGRA8Unorm` blur with sub-rect UV clamping (zero `EncodeCropPass`), opaque exterior, continuous open/close zoom corner radius scaling.
    - `2 = LGProfileDock`: dock27 `0.1.32` zero-blur `NG_FAST_CLEAR` single-pass specialization, original lateral side-band, `0.48×` edge glow, `0.75×` refraction, `0.0864` inner ring, transparent exterior.
  - One QuartzCore filter hook, one 16,384-slot lock-free atomic route table (`4,104` atoms covering `512` Notification slots + `512` Folder slots + `2` Dock slots), one shared 64px-bucketed 32-bit scratch texture pool, one shared linear-paired Gaussian tap cache, and one lock-free `thread_local` prefs cache.
- **Single `SpringBoard` frontend (`LiquidGlass27.dylib`)**:
  - Shared `LGCommon` runtime with one unified `CABackdropLayer` property guard (`LGBackdropLock`), one Darwin notification observer set, and three cleanly isolated modules:
    - `LGNotificationPlatterView` / `LGNotificationHooks` / `LGNotificationActionGlass` (Notification 27 `0.1.5`: 17.2 native `_UILegibilitySettings` + `MTVisualStylingProvider` contrast sync, strict geometry + Z-order stack isolation + `EvenOdd` rear cutout + viewport culling + paused native `MTMaterialView` backdrops).
    - `LGFolderModule` (Folder 27 `0.1.16`: pure `LGSmallFolderBackdropView` via `-setBackgroundView:`, expanded folders, App Library pods).
    - `LGDockModule` (dock27 `0.1.32`: Home Screen & Floating Dock, `LGDockAppearance` dark/light transition black-flash guard, unclipped host drop shadow).
- **Native Settings (`LiquidGlass27Prefs.bundle`)**:
  - 3 independent live module switches (`通知液态玻璃` / `文件夹液态玻璃` / `Dock 液态玻璃`, instant apply without respring) + all 17 Notification live optical sliders + reset button; zero private `_specifiers` ivar linkage, zero `.png` icons.
- **Clean Replacement**: Declares `Conflicts` & `Replaces` for `com.ning.liquidnotification`, `com.ning.notificationplatterglass`, `com.ning.glassfolder`, and `com.ning.glassswitchdock`.
