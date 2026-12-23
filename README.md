# LiquidGlass27

Full native iOS 27 Liquid Glass UIKit engine & tweak (`com.ning.liquidglass27`), faithfully ported 1:1 from `@glass-hq/liquid-glass`.

## Features
- **Exact Optical Engine (`LGRecipe` + `LiquidGlass.metal`)**: 71-field optical recipe vector, 13-tap QuartzCore diamond blur pyramid (`blur.frag`), Apple continuous superellipse SDF, `smin` droplet merging (`GlassGroup`), `uSoft` menu distance-field blur, edge bleed, chromatic dispersion fringes, and finger-following glow.
- **Material Selection**: Global switch between **常规 (`Regular`)** and **透明 (`Clear`)** in native Settings (`LiquidGlass27Prefs.bundle`), plus `Auto` / `Light` / `Dark` appearance modes.
- **Full UIKit Control Suite**:
  - `UISwitch` (`37×24` -> `58×38.33` lifted chromatic lens + lowered blur/warp)
  - `UISlider` (`37×24` -> `57.35×37.2` lifted lens)
  - `UISegmentedControl` (`+24×16` lifted lens + content bending)
  - `UITabBar` (floating liquid glass bar + `GlassGroup` merge + `+16×16` tab lens)
  - `UIButton` & `UIToolbar` (interactive `Flex` press/tilt + finger glow)
  - `ContextMenu` (forced `Regular` readability + distance-field merge)
  - `UINavigationBar` 5-band progressive blur (`lgFrostFragment`)
