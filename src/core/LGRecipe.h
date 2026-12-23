#pragma once

#include <array>
#include <cstddef>

namespace lg27 {

// Exact 71-field optical recipe vector ported 1:1 from @glass-hq/liquid-glass (src/optics/recipe.ts).
// Lengths are in points (pt).
enum class RecipeField : size_t {
  // The ray through the bevel: how far it is bent, and how wide the bevel is.
  InnerAmount = 0,
  InnerHeight,
  // A second ray, mixed in over the last point of the edge.
  OuterAmount,
  OuterHeight,
  OuterOpacity,
  // Blur of the bent backdrop: a radius, and its share at four depths from the edge.
  Blur,
  BlurDepth,
  BlurAt0,
  BlurAt1,
  BlurAt2,
  BlurAt3,
  // An unbent, blurred fill that lifts (light) or lowers (dark) the backdrop's contrast.
  FillBlur,
  FillDarken,
  FillLighten,
  FillNormal,
  // The face's tone: luma is mapped to black..white, chroma is scaled, white is laid over.
  FaceWhite,
  FaceBlack,
  FaceSaturation,
  FaceVeil,
  MaxLuma,
  // Colour bleeding in from beyond the edge, on large glass.
  Bleed,
  BleedBlur,
  BleedOpacity,
  BleedWhite,
  BleedBlack,
  BleedSaturation,
  BleedDarkens,
  // How far refraction leans from the edge's normal towards the centre.
  Ovalization,
  // The soft inner shadow.
  RingWidth,
  RingBlur,
  RingOffset,
  RingOpacity,
  RingMask,
  // The drop shadow.
  ShadowOpacity,
  ShadowRadius,
  ShadowOffset,
  ShadowRed,
  ShadowGreen,
  ShadowBlue,
  ShadowAlpha,
  // The hairline around the edge, from the left and right.
  RimAmount,
  RimHeight,
  RimSpread,
  RimOffset,
  RimBias,
  // The highlight along the top and bottom.
  Highlight,
  HighlightSpread,
  // It brightens what is under it: chroma and luma scaled, then lifted.
  HighlightSaturation,
  HighlightGain,
  HighlightLift,
  // Lenses only: colour fringes; how what is behind them is drawn in from around;
  // and how the control's own labels bend, once by themselves and once with the glass.
  Fringe,
  FringeAngle,
  FringeBand,
  WarpAmount,
  WarpHeight,
  LabelAmount,
  LabelHeight,
  ContentAmount,
  ContentHeight,
  // Colour wash (straight rgb and amount), light under a finger, and the whole's opacity.
  TintRed,
  TintGreen,
  TintBlue,
  TintAmount,
  // How much the light under a finger multiplies what is there, up to white.
  GlowGain,
  Glow,
  GlowFill,
  GlowX,
  GlowY,
  GlowRadius,
  Opacity,
  // 1 where the backdrop is drawn at the display's own resolution.
  Sharp,

  Count
};

constexpr size_t kRecipeLength = static_cast<size_t>(RecipeField::Count);
static_assert(kRecipeLength == 71, "Recipe vector length must match @glass-hq/liquid-glass (71)");

using RecipeVector = std::array<float, kRecipeLength>;

enum class Material {
  Regular = 0,
  Clear = 1,
  Lens = 2,
  Knob = 3,
  Thumb = 4,
};

struct RecipeOptions {
  float side;       // Shorter side of the shape in points.
  bool dark;        // Dark appearance flag.
  float pixelRatio; // Display scale (e.g. 3.0 on iPhone).
};

inline float& at(RecipeVector& r, RecipeField f) { return r[static_cast<size_t>(f)]; }
inline float at(const RecipeVector& r, RecipeField f) { return r[static_cast<size_t>(f)]; }

RecipeVector makeRecipe(Material material, const RecipeOptions& options);
RecipeVector loweredRecipe(Material liftedMaterial);
RecipeVector mixRecipes(const RecipeVector& from, const RecipeVector& to, float amount);

float recipeOutset(const RecipeVector& recipe);
float recipeReach(const RecipeVector& recipe);
float backdropDensity(const RecipeVector& recipe, float pixelRatio);
float pageDensity(const RecipeVector& recipe, float pixelRatio);

} // namespace lg27
