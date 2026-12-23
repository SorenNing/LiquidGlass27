#include "LGColor.h"

#include <algorithm>
#include <cmath>

namespace lg27 {

namespace {

constexpr std::array<float, 3> kLumaWeights = {0.2126f, 0.7152f, 0.0722f};

inline float clamp01(float v) { return std::min(1.0f, std::max(0.0f, v)); }

std::array<float, 3> shifted(const std::array<float, 3>& color,
                             float vividness,
                             float lightness) {
  float high = std::max({color[0], color[1], color[2]});
  float low = std::min({color[0], color[1], color[2]});
  float light = (high + low) * 0.5f;
  float chroma = high - low;
  auto range = [](float at) { return 1.0f - std::abs(2.0f * at - 1.0f); };
  float goal = light * lightness;
  float scale = (vividness * range(goal)) / std::max(range(light), 1e-6f);
  return {
      goal + (chroma > 0.0f ? (color[0] - light) * scale : 0.0f),
      goal + (chroma > 0.0f ? (color[1] - light) * scale : 0.0f),
      goal + (chroma > 0.0f ? (color[2] - light) * scale : 0.0f),
  };
}

} // namespace

ColorMatrix toneMatrix(float white, float black, float saturation, float veil) {
  float keep = 1.0f - veil;
  ColorMatrix matrix{};
  for (int row = 0; row < 3; ++row) {
    for (int col = 0; col < 3; ++col) {
      matrix[row * 4 + col] =
          keep * (kLumaWeights[col] * (white - black - saturation) +
                  (row == col ? saturation : 0.0f));
    }
    matrix[row * 4 + 3] = keep * black + veil;
  }
  return matrix;
}

ColorMatrix tintMatrix(float red, float green, float blue, bool dark) {
  std::array<float, 3> color = {red, green, blue};
  float high = std::max({color[0], color[1], color[2]});
  float low = std::min({color[0], color[1], color[2]});
  ColorMatrix matrix{};
  matrix.fill(0.0f);

  if (high - low < 1.0f / 512.0f) {
    float white = std::max(high + (1.0f - high) * 0.8f, 1.0f / 256.0f);
    float black = std::min(high * 0.2f, 255.0f / 256.0f);
    for (int row = 0; row < 3; ++row) {
      matrix[row * 5] = 0.25f / white / (1.0f - black);
      matrix[row * 4 + 3] = ((0.75f * high) / white + 1.0f - 1.0f / white) / (1.0f - black);
    }
    return matrix;
  }

  constexpr float from = 0.15f;
  float to = dark ? 0.75f : 1.0f;
  std::array<float, 3> deep = dark ? color : shifted(color, 1.2f, 0.6f);
  if (!dark) {
    for (float& c : deep) c = clamp01(c);
  }
  std::array<float, 3> pale = dark ? shifted(color, 0.95f, 1.1f) : color;

  for (int row = 0; row < 3; ++row) {
    float slope = (pale[row] - deep[row]) / (to - from);
    for (int col = 0; col < 3; ++col) {
      matrix[row * 4 + col] = slope * kLumaWeights[col];
    }
    matrix[row * 4 + 3] = deep[row] - slope * from;
  }
  return matrix;
}

} // namespace lg27
