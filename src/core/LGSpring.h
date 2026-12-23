#pragma once

#include <algorithm>
#include <cmath>

namespace lg27 {

struct Timing {
  float response;
  float damping;
};

class Spring {
public:
  float value = 0.0f;
  float target = 0.0f;
  float velocity = 0.0f;
  Timing timing{0.3f, 1.0f};

  Spring() = default;
  Spring(float initialValue, Timing initialTiming)
      : value(initialValue), target(initialValue), velocity(0.0f), timing(initialTiming) {}

  void to(float newTarget, Timing newTiming, float impulse = 0.0f);
  void to(float newTarget);
  void jump(float newValue);
  bool step(float dt, float rest = 1e-3f);
};

inline float clampf(float v, float low = 0.0f, float high = 1.0f) {
  return std::min(high, std::max(low, v));
}

inline float mixf(float from, float to, float amount) {
  return from + (to - from) * amount;
}

float rubberBand(float distance, float pull = 1.0f);
float softLimit(float value, float low, float high);

} // namespace lg27
