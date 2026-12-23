#include "LGRecipe.h"

#include <algorithm>
#include <cmath>

namespace lg27 {

namespace {

constexpr float kPi = 3.14159265358979323846f;

inline float clamp01(float v) { return std::min(1.0f, std::max(0.0f, v)); }
inline float lerp(float a, float b, float t) { return a + (b - a) * t; }

RecipeVector baseNone() {
  RecipeVector r{};
  r.fill(0.0f);
  at(r, RecipeField::InnerHeight) = 1.0f;
  at(r, RecipeField::OuterHeight) = 1.0f;
  at(r, RecipeField::BlurDepth) = -10.0f;
  at(r, RecipeField::BlurAt0) = 1.0f;
  at(r, RecipeField::BlurAt1) = 1.0f;
  at(r, RecipeField::BlurAt2) = 1.0f;
  at(r, RecipeField::BlurAt3) = 1.0f;
  at(r, RecipeField::FaceWhite) = 1.0f;
  at(r, RecipeField::FaceSaturation) = 1.0f;
  at(r, RecipeField::MaxLuma) = 1.0f;
  at(r, RecipeField::BleedWhite) = 1.0f;
  at(r, RecipeField::BleedSaturation) = 1.0f;
  at(r, RecipeField::RingBlur) = 1.0f;
  at(r, RecipeField::RingMask) = 1.0f;
  at(r, RecipeField::ShadowRadius) = 1.0f;
  at(r, RecipeField::ShadowOffset) = 8.0f;
  at(r, RecipeField::ShadowAlpha) = 1.0f;
  at(r, RecipeField::RimAmount) = 0.4f;
  at(r, RecipeField::RimSpread) = (5.0f * kPi) / 12.0f;
  at(r, RecipeField::HighlightSpread) = (80.0f * kPi) / 180.0f;
  at(r, RecipeField::HighlightSaturation) = 1.1765f;
  at(r, RecipeField::HighlightGain) = 0.9118f;
  at(r, RecipeField::HighlightLift) = 0.1471f;
  at(r, RecipeField::FringeAngle) = kPi / 2.0f;
  at(r, RecipeField::FringeBand) = 1.0f;
  at(r, RecipeField::WarpHeight) = 1.0f;
  at(r, RecipeField::ContentHeight) = 1.0f;
  at(r, RecipeField::GlowGain) = 1.67f;
  at(r, RecipeField::Opacity) = 1.0f;
  at(r, RecipeField::Sharp) = 1.0f;
  return r;
}

void applyRim(RecipeVector& r, float pixelRatio) {
  float pixel = 1.0f / std::max(pixelRatio, 1.0f);
  if (pixel < 0.5f) {
    at(r, RecipeField::RimHeight) = 1.6f * pixel;
    at(r, RecipeField::RimOffset) = -1.6f * pixel;
    at(r, RecipeField::RimBias) = -0.3f;
  } else {
    at(r, RecipeField::RimHeight) = pixel;
    at(r, RecipeField::RimOffset) = -pixel;
    at(r, RecipeField::RimBias) = -0.25f;
  }
}

float highlightSpreadFor(float side) {
  return lerp((80.0f * kPi) / 180.0f, kPi / 2.0f, clamp01((side - 96.0f) / 96.0f));
}

RecipeVector makeRegular(float side, bool dark, float pixelRatio) {
  float large = clamp01((side - 64.0f) / 96.0f);
  RecipeVector r = baseNone();
  applyRim(r, pixelRatio);

  at(r, RecipeField::InnerAmount) = -std::min(side / 2.0f, 60.0f);
  at(r, RecipeField::InnerHeight) = std::min(side / 4.0f, 20.0f);
  at(r, RecipeField::OuterAmount) = std::max(16.0f, side / 4.0f);
  at(r, RecipeField::OuterHeight) = std::max(16.0f, side / 5.0f);
  at(r, RecipeField::OuterOpacity) = 0.6f;

  at(r, RecipeField::Blur) = 5.0f;
  at(r, RecipeField::BlurDepth) = -side / 2.0f;
  at(r, RecipeField::BlurAt0) = 0.8f * large;
  at(r, RecipeField::BlurAt1) = 0.4f * large;
  at(r, RecipeField::BlurAt2) = 0.5f;
  at(r, RecipeField::BlurAt3) = 1.0f;

  at(r, RecipeField::FillBlur) = 8.0f;
  at(r, RecipeField::FillDarken) = dark ? 0.9f : 0.0f;
  at(r, RecipeField::FillLighten) = dark ? 0.0f : 0.9f;
  at(r, RecipeField::FillNormal) = 0.5f;

  at(r, RecipeField::FaceWhite) = dark ? 1.125f : 1.03f;
  at(r, RecipeField::FaceBlack) = dark ? 0.125f : 0.4f;
  at(r, RecipeField::FaceSaturation) = dark ? 1.3f : 1.2f;
  at(r, RecipeField::FaceVeil) = dark ? 0.0f : 0.2f;
  at(r, RecipeField::MaxLuma) = dark ? std::max(0.35f, 0.6f * (1.0f - large)) : 0.94f;

  at(r, RecipeField::Bleed) = 0.35f * side;
  at(r, RecipeField::BleedBlur) = large > 0.0f ? std::min(0.35f * side, 160.0f) : 0.0f;
  at(r, RecipeField::BleedOpacity) = (dark ? 0.8f : 0.5f) * large;
  at(r, RecipeField::BleedWhite) = dark ? 0.5f : 1.0f;
  at(r, RecipeField::BleedBlack) = dark ? 0.125f : 0.9f;
  at(r, RecipeField::BleedSaturation) = dark ? 1.0f : 1.2f;
  at(r, RecipeField::BleedDarkens) = dark ? 0.0f : 1.0f;

  at(r, RecipeField::Ovalization) = large > 0.0f ? 0.5f : 0.0f;

  at(r, RecipeField::RingWidth) = 4.0f;
  at(r, RecipeField::RingBlur) = 5.0f;
  at(r, RecipeField::RingOffset) = 8.0f;
  at(r, RecipeField::RingOpacity) = 0.06f;
  at(r, RecipeField::RingMask) = 1.0f;

  at(r, RecipeField::ShadowOpacity) = lerp(0.04f, dark ? 0.6f : 0.4f, large);
  at(r, RecipeField::ShadowRadius) = lerp(4.0f, 24.0f, large);
  at(r, RecipeField::ShadowAlpha) = 0.3f;

  at(r, RecipeField::RimSpread) = dark ? (5.0f * kPi) / 12.0f : (106.0f * kPi) / 180.0f;
  at(r, RecipeField::Highlight) = 1.0f;
  at(r, RecipeField::HighlightSpread) = highlightSpreadFor(side);
  at(r, RecipeField::GlowGain) = dark ? 4.0f : 1.67f;
  at(r, RecipeField::Sharp) = 0.0f;
  return r;
}

RecipeVector makeClear(float side, float pixelRatio) {
  RecipeVector r = baseNone();
  applyRim(r, pixelRatio);

  at(r, RecipeField::InnerAmount) = -std::min(0.65f * side, 60.0f);
  at(r, RecipeField::InnerHeight) = std::min(0.36f * side, 20.0f);
  at(r, RecipeField::OuterAmount) = 0.2f * side;
  at(r, RecipeField::OuterHeight) = 0.125f * side;

  at(r, RecipeField::Blur) = 0.75f;
  at(r, RecipeField::BlurDepth) = -side / 2.0f;
  at(r, RecipeField::BlurAt0) = 1.0f;
  at(r, RecipeField::BlurAt1) = 0.5f;
  at(r, RecipeField::BlurAt2) = 0.5f;
  at(r, RecipeField::BlurAt3) = 1.0f;

  at(r, RecipeField::FaceWhite) = 1.08f;
  at(r, RecipeField::FaceBlack) = 0.125f;
  at(r, RecipeField::FaceSaturation) = 1.06f;

  at(r, RecipeField::RingMask) = 0.0f;
  at(r, RecipeField::ShadowAlpha) = 0.1f;

  at(r, RecipeField::Highlight) = 1.0f;
  at(r, RecipeField::HighlightSpread) = highlightSpreadFor(side);
  at(r, RecipeField::HighlightSaturation) = 1.3333f;
  at(r, RecipeField::HighlightGain) = 1.2667f;
  at(r, RecipeField::HighlightLift) = 0.2f;
  return r;
}

RecipeVector makeLifted(float side, Material kind, bool dark, float pixelRatio) {
  bool knob = (kind != Material::Lens);
  RecipeVector r = baseNone();
  float rimBias = 0.0f;
  {
    RecipeVector tmp = baseNone();
    applyRim(tmp, pixelRatio);
    rimBias = at(tmp, RecipeField::RimBias);
  }

  at(r, RecipeField::InnerAmount) = -std::min((knob ? 0.3f : 0.15f) * side, 60.0f);
  at(r, RecipeField::InnerHeight) = std::min((knob ? 0.18f : 0.1f) * side, 20.0f);
  at(r, RecipeField::FaceBlack) = knob ? 0.1f : 0.0f;
  at(r, RecipeField::BleedDarkens) = dark ? 0.0f : 1.0f;

  at(r, RecipeField::RingWidth) = 4.0f;
  at(r, RecipeField::RingBlur) = 3.0f;
  at(r, RecipeField::RingOffset) = 8.0f;
  at(r, RecipeField::RingOpacity) = knob ? (dark ? 0.4f : 0.15f) : 0.1f;
  at(r, RecipeField::RingMask) = 0.0f;

  at(r, RecipeField::ShadowOpacity) = knob ? 0.0018f : 0.001f;
  at(r, RecipeField::ShadowRadius) = 8.0f;
  at(r, RecipeField::ShadowOffset) = 7.0f;

  at(r, RecipeField::RimAmount) = 0.5f;
  at(r, RecipeField::RimHeight) = 1.0f;
  at(r, RecipeField::RimSpread) = (2.0f * kPi) / 3.0f;
  at(r, RecipeField::RimOffset) = -2.0f / std::max(pixelRatio, 1.0f);
  at(r, RecipeField::RimBias) = rimBias;

  at(r, RecipeField::Highlight) = 1.0f;
  at(r, RecipeField::HighlightSpread) = highlightSpreadFor(side);

  at(r, RecipeField::Fringe) = knob ? 0.0f : side / 19.0f;
  at(r, RecipeField::FringeAngle) = -kPi / 12.0f;
  at(r, RecipeField::FringeBand) = 14.0f;

  at(r, RecipeField::WarpAmount) = (kind == Material::Thumb) ? 0.0f : 9.0f;
  at(r, RecipeField::WarpHeight) = 36.0f;

  at(r, RecipeField::LabelAmount) = -17.5f;
  at(r, RecipeField::LabelHeight) = 11.2f;
  at(r, RecipeField::ContentAmount) = knob ? 0.0f : -0.2f * side;
  at(r, RecipeField::ContentHeight) = knob ? 1.0f : 0.16f * side;
  return r;
}

} // namespace

RecipeVector makeRecipe(Material material, const RecipeOptions& options) {
  switch (material) {
    case Material::Regular:
      return makeRegular(options.side, options.dark, options.pixelRatio);
    case Material::Clear:
      return makeClear(options.side, options.pixelRatio);
    case Material::Lens:
    case Material::Knob:
    case Material::Thumb:
      return makeLifted(options.side, material, options.dark, options.pixelRatio);
  }
  return baseNone();
}

RecipeVector loweredRecipe(Material liftedMaterial) {
  RecipeVector r = baseNone();
  switch (liftedMaterial) {
    case Material::Knob:
      at(r, RecipeField::Blur) = 6.0f;
      at(r, RecipeField::WarpAmount) = 50.0f;
      at(r, RecipeField::WarpHeight) = 36.0f;
      break;
    case Material::Thumb:
      at(r, RecipeField::Blur) = 6.0f;
      break;
    default:
      break;
  }
  return r;
}

RecipeVector mixRecipes(const RecipeVector& from, const RecipeVector& to, float amount) {
  if (amount <= 0.0f) return from;
  if (amount >= 1.0f) return to;
  RecipeVector out{};
  for (size_t i = 0; i < kRecipeLength; ++i) {
    out[i] = from[i] + (to[i] - from[i]) * amount;
  }
  return out;
}

float recipeOutset(const RecipeVector& recipe) {
  float shadow = at(recipe, RecipeField::ShadowOpacity) > 0.002f
                     ? at(recipe, RecipeField::ShadowRadius) * 1.7f +
                           at(recipe, RecipeField::ShadowOffset)
                     : 0.0f;
  float ring = (at(recipe, RecipeField::RingMask) < 1.0f &&
                at(recipe, RecipeField::RingOpacity) > 0.0f)
                   ? at(recipe, RecipeField::RingBlur) * 2.0f +
                         at(recipe, RecipeField::RingOffset) +
                         at(recipe, RecipeField::RingWidth)
                   : 0.0f;
  return std::ceil(std::max({shadow, ring, 2.0f}));
}

float recipeReach(const RecipeVector& recipe) {
  float bleed = at(recipe, RecipeField::BleedOpacity) > 0.0f ? at(recipe, RecipeField::Bleed) : 0.0f;
  float outer = at(recipe, RecipeField::OuterOpacity) > 0.0f ? at(recipe, RecipeField::OuterAmount) : 0.0f;
  float blurred = std::max({at(recipe, RecipeField::Blur),
                            at(recipe, RecipeField::FillBlur),
                            at(recipe, RecipeField::BleedBlur) * 0.5f});
  return std::max(bleed, outer) + 2.0f * blurred + 2.0f;
}

float backdropDensity(const RecipeVector& recipe, float pixelRatio) {
  if (at(recipe, RecipeField::Sharp) > 0.5f) return pixelRatio;
  return at(recipe, RecipeField::BlurAt0) > 0.4f ? 0.75f
                                                 : std::min(1.5f, std::max(1.0f, pixelRatio));
}

float pageDensity(const RecipeVector& recipe, float pixelRatio) {
  float density = backdropDensity(recipe, pixelRatio);
  return density < 1.0f ? 2.0f * density : density;
}

} // namespace lg27
