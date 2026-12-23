#include "../src/core/LGRecipe.h"
#include "../src/core/LGColor.h"
#include "../src/core/LGSpring.h"
#include "../src/core/LGFlex.h"

#include <cassert>
#include <cmath>
#include <iostream>

using namespace lg27;

int main() {
  // 1. Recipe verification: Regular vs Clear vs Lens/Knob/Thumb
  auto reg = makeRecipe(Material::Regular, {44.0f, false, 3.0f});
  assert(std::abs(at(reg, RecipeField::Blur) - 5.0f) < 1e-4f);
  assert(std::abs(at(reg, RecipeField::FillLighten) - 0.9f) < 1e-4f);
  assert(std::abs(at(reg, RecipeField::Sharp) - 0.0f) < 1e-4f);

  auto clr = makeRecipe(Material::Clear, {44.0f, false, 3.0f});
  assert(std::abs(at(clr, RecipeField::Blur) - 0.75f) < 1e-4f);
  assert(std::abs(at(clr, RecipeField::HighlightGain) - 1.2667f) < 1e-4f);
  assert(std::abs(at(clr, RecipeField::Sharp) - 1.0f) < 1e-4f);

  auto lens = makeRecipe(Material::Lens, {38.0f, false, 3.0f});
  assert(at(lens, RecipeField::Fringe) > 1.9f);
  assert(std::abs(at(lens, RecipeField::LabelAmount) - (-17.5f)) < 1e-4f);
  assert(std::abs(at(lens, RecipeField::LabelHeight) - 11.2f) < 1e-4f);

  auto knobLowered = loweredRecipe(Material::Knob);
  assert(std::abs(at(knobLowered, RecipeField::Blur) - 6.0f) < 1e-4f);
  assert(std::abs(at(knobLowered, RecipeField::WarpAmount) - 50.0f) < 1e-4f);

  auto mixed = mixRecipes(knobLowered, lens, 0.5f);
  assert(std::abs(at(mixed, RecipeField::Blur) - 3.0f) < 1e-4f);

  // 2. Color matrix verification
  auto tone = toneMatrix(1.03f, 0.4f, 1.2f, 0.2f);
  assert(std::abs(tone[3] - (0.8f * 0.4f + 0.2f)) < 1e-4f);
  auto tint = tintMatrix(0.0f, 0.48f, 1.0f, false);
  assert(tint[8] != 0.0f || tint[11] != 0.0f);

  // 3. Spring solver verification
  Spring sp(0.0f, {0.27f, 0.625f});
  sp.to(1.0f, {0.27f, 0.625f}, 0.032f);
  bool moved = false;
  for (int i = 0; i < 120; ++i) {
    if (sp.step(1.0f / 60.0f)) moved = true;
  }
  assert(moved);
  assert(std::abs(sp.value - 1.0f) < 1e-3f);

  // 4. Flex & Drift verification
  Flex flex;
  flex.press({22.0f, 22.0f}, 44.0f, 44.0f, false);
  for (int i = 0; i < 10; ++i) flex.step(1.0f / 60.0f);
  assert(flex.scaleX.value > 1.05f);
  auto light = flex.light();
  assert(light.active && light.fill > 0.5f);
  flex.release();
  for (int i = 0; i < 120; ++i) flex.step(1.0f / 60.0f);
  assert(std::abs(flex.scaleX.value - 1.0f) < 1e-3f);

  Drift drift;
  drift.follow({10.0f, 10.0f}, 58.0f, 38.33f, true, 0.016f);
  drift.follow({30.0f, 10.0f}, 58.0f, 38.33f, true, 0.016f);
  drift.follow({80.0f, 10.0f}, 58.0f, 38.33f, true, 0.016f);
  drift.step(0.016f);

  std::cout << "ALL LG27 CORE TESTS PASSED!\n";
  return 0;
}
