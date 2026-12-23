#pragma once

#include <array>

namespace lg27 {

// 3x4 color matrix (3 rows of vec4: r, g, b, bias) matching @glass-hq/liquid-glass color.ts.
using ColorMatrix = std::array<float, 12>;

ColorMatrix toneMatrix(float white, float black, float saturation, float veil);
ColorMatrix tintMatrix(float red, float green, float blue, bool dark);

} // namespace lg27
