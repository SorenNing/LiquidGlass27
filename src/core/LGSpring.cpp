#include "LGSpring.h"

namespace lg27 {

namespace {
constexpr float kPi = 3.14159265358979323846f;
}

void Spring::to(float newTarget, Timing newTiming, float impulse) {
  timing = newTiming;
  float w = (2.0f * kPi) / std::max(timing.response, 1e-4f);
  velocity += (newTarget - target) * (w * w) * impulse;
  target = newTarget;
}

void Spring::to(float newTarget) {
  to(newTarget, timing, 0.0f);
}

void Spring::jump(float newValue) {
  value = target = newValue;
  velocity = 0.0f;
}

bool Spring::step(float dt, float rest) {
  float w = (2.0f * kPi) / std::max(timing.response, 1e-4f);
  float k = timing.damping * w;
  float x = value - target;
  float b = velocity + k * x;
  float fall = std::exp(-k * dt);

  if (timing.damping < 1.0f) {
    float d = w * std::sqrt(std::max(0.0f, 1.0f - timing.damping * timing.damping));
    float c = std::cos(d * dt);
    float s = std::sin(d * dt);
    float at = x * c + (b / std::max(d, 1e-6f)) * s;
    value = target + fall * at;
    velocity = fall * (b * c - d * x * s - k * at);
  } else {
    float at = x + b * dt;
    value = target + fall * at;
    velocity = fall * (b - k * at);
  }

  if (std::abs(value - target) > rest || std::abs(velocity) > rest * 10.0f) {
    return true;
  }
  jump(target);
  return false;
}

float rubberBand(float distance, float pull) {
  float s = (distance > 0.0f) ? 1.0f : ((distance < 0.0f) ? -1.0f : 0.0f);
  return s * 12.0f * pull * (1.0f - 1.0f / ((0.55f * std::abs(distance)) / 12.0f + 1.0f));
}

float softLimit(float value, float low, float high) {
  float give = (high - low) / 3.0f;
  if (give <= 1e-6f) return clampf(value, low, high);
  if (value < low) return low + give * std::tanh((0.55f * (value - low)) / give);
  if (value > high) return high + give * std::tanh((0.55f * (value - high)) / give);
  return value;
}

} // namespace lg27
