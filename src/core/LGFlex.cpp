#include "LGFlex.h"

#include <algorithm>
#include <cmath>

namespace lg27 {

namespace {
constexpr float kMouseShare = 0.5f;
}

Give giveOf(float width, float height) {
  float t = clampf((std::min(width, height) - 44.0f) / 116.0f);
  float u = clampf((std::max(width, height) - 44.0f) / 116.0f);
  bool small = std::max(width, height) < 120.0f;
  return Give{
      small ? 16.0f : mixf(16.0f, 4.0f, t),
      small ? 2000.0f : mixf(6000.0f, 24000.0f, t),
      0.25f,
      {mixf(0.262f, 0.314f, u), 0.625f},
      {mixf(0.4f, 0.36f, u), mixf(0.375f, 0.6f, u)},
      small ? 1.0f : mixf(1.0f, 0.0f, t),
      small ? 1.0f : mixf(0.3f, 0.2f, t),
  };
}

Give menuGive(float width, float height) {
  return Give{
      0.0f,
      6000.0f,
      40.0f / std::max({width, height, 1.0f}),
      {0.15f, 0.5f},
      {0.6f, 0.5f},
      0.0f,
      0.5f,
  };
}

void Bend::to(float sx, float sy, float dx, float dy, Timing timing) {
  scaleX.to(sx, timing);
  scaleY.to(sy, timing);
  x.to(dx, timing);
  y.to(dy, timing);
}

bool Bend::step(float dt) {
  bool m0 = scaleX.step(dt, 1e-5f);
  bool m1 = scaleY.step(dt, 1e-5f);
  bool m2 = x.step(dt, 0.01f);
  bool m3 = y.step(dt, 0.01f);
  return m0 || m1 || m2 || m3;
}

void Flex::press(Point at, float width, float height, bool isMouse, bool reducedMotion) {
  press(at, width, height, isMouse, giveOf(width, height), reducedMotion);
}

void Flex::press(Point at, float width, float height, bool isMouse, const Give& customGive, bool reducedMotion) {
  give_ = customGive;
  pull_ = isMouse ? kMouseShare : 1.0f;
  lift_ = give_.lift * (isMouse ? kMouseShare * std::min(1.0f, std::min(width, height) / 44.0f) : 1.0f);
  width_ = width;
  height_ = height;
  hasFrom_ = true;
  from_ = at;
  if (around_.value < 0.01f) {
    glowX_.jump(at.x);
    glowY_.jump(at.y);
  }
  spread_.jump(1.0f);
  glow_.to(1.0f, {0.1f, 1.0f});
  around_.to(1.0f, {0.1f, 1.0f});
  move(at, reducedMotion);
}

void Flex::move(Point at, bool reducedMotion) {
  if (!hasFrom_) return;
  float insideX = clampf(at.x, 0.0f, width_);
  float insideY = clampf(at.y, 0.0f, height_);
  float dx = at.x - from_.x;
  float dy = at.y - from_.y;

  glowX_.to(insideX);
  glowY_.to(insideY);

  if (std::hypot(dx, dy) > 50.0f) {
    around_.to(0.5f, {0.5f, 1.0f});
    spread_.to(2.0f);
  }

  if (reducedMotion) return;

  auto pull = [&](float total, float within) {
    return (pull_ * (std::abs(total) - (1.0f - give_.inside) * std::abs(within))) / give_.stiffness;
  };
  float pullX = pull(dx, insideX - from_.x);
  float pullY = pull(dy, insideY - from_.y);
  float grown = 1.0f + lift_ / std::max({width_, height_, 1.0f});
  float signX = (dx > 0.0f) ? 1.0f : ((dx < 0.0f) ? -1.0f : 0.0f);
  float signY = (dy > 0.0f) ? 1.0f : ((dy < 0.0f) ? -1.0f : 0.0f);

  to(grown + pullX - pullY,
     grown + pullY - pullX,
     width_ * signX * pullX,
     height_ * signY * pullY,
     give_.held);
}

void Flex::release() {
  hasFrom_ = false;
  to(1.0f, 1.0f, 0.0f, 0.0f, give_.free);
  glow_.to(0.0f, {0.5f, 1.0f});
  around_.to(0.0f, {0.5f, 1.0f});
  spread_.to(4.0f);
}

FingerLight Flex::light() const {
  if (glow_.value < 0.002f && around_.value < 0.002f) {
    return FingerLight{};
  }
  return FingerLight{
      true,
      give_.glowAround * around_.value,
      give_.glow * glow_.value,
      glowX_.value,
      glowY_.value,
      (std::min(160.0f, 1.5f * std::min(width_, height_)) * 0.5f) * spread_.value,
  };
}

bool Flex::step(float dt) {
  bool m0 = glow_.step(dt, 0.002f);
  bool m1 = around_.step(dt, 0.002f);
  bool m2 = spread_.step(dt, 0.002f);
  bool m3 = glowX_.step(dt, 0.002f);
  bool m4 = glowY_.step(dt, 0.002f);
  bool base = Bend::step(dt);
  return base || m0 || m1 || m2 || m3 || m4;
}

void Drift::follow(Point at, float width, float height, bool held, float dt, bool reducedMotion) {
  if (reducedMotion) return;
  still_ += dt;
  if (still_ < 0.0033f) return;
  sample(at, still_);
  still_ = 0.0f;

  float t = clampf((std::min(width, height) - 37.0f) / 33.0f);
  float strength = mixf(2000.0f, 2500.0f, t);
  float movement = mixf(10.0f, 100.0f, t);
  float least = mixf(0.9f, 0.75f, t);
  float most = mixf(1.1f, 1.15f, t);

  auto limitLow = [&](float size) { return std::max(least, 1.0f - movement / std::max(size, 1.0f)); };
  auto limitHigh = [&](float size) { return std::min(most, 1.0f + movement / std::max(size, 1.0f)); };

  float lowX = limitLow(width);
  float highX = limitHigh(width);
  float lowY = limitLow(height);
  float highY = limitHigh(height);

  float a = speeding_.x / strength;
  float b = speeding_.y / strength;
  float xx = softLimit(1.0f + a * (highX - 1.0f), lowX, highX);
  float xy = softLimit(1.0f + a * (lowY - 1.0f), lowY, highY);
  float yy = softLimit(1.0f + b * (highY - 1.0f), lowY, highY);
  float yx = softLimit(1.0f + b * (lowX - 1.0f), lowX, highX);

  float vx = hasVelocity_ ? velocity_.x : 0.0f;
  float vy = hasVelocity_ ? velocity_.y : 0.0f;
  float wayX = (vx < 0.0f) ? -1.0f : 1.0f;
  float wayY = (vy < 0.0f) ? -1.0f : 1.0f;

  to(xx + yx - 1.0f,
     xy + yy - 1.0f,
     ((1.0f - xx) * width * wayX) * 0.5f,
     ((1.0f - yy) * height * wayY) * 0.5f,
     {mixf(0.444f, 0.5f, t), held ? mixf(0.56f, 0.9f, t) : mixf(0.56f, 1.0f, t)});
}

void Drift::sample(Point at, float dt) {
  if (dt > 0.05f || !hasAt_) {
    hasAt_ = true;
    at_ = at;
    hasVelocity_ = false;
    speeding_ = {0.0f, 0.0f};
    return;
  }
  Point last = at_;
  at_ = {mixf(last.x, at.x, 0.3f), mixf(last.y, at.y, 0.3f)};
  Point raw{(at_.x - last.x) / dt, (at_.y - last.y) / dt};
  Point before = velocity_;
  if (hasVelocity_) {
    velocity_ = {mixf(before.x, raw.x, 0.3f), mixf(before.y, raw.y, 0.3f)};
  } else {
    velocity_ = raw;
    hasVelocity_ = true;
  }
  auto change = [&](float now, float then) { return (std::abs(now) - std::abs(then)) / dt; };
  Point sp{change(velocity_.x, before.x), change(velocity_.y, before.y)};
  speeding_ = {mixf(speeding_.x, sp.x, 0.3f), mixf(speeding_.y, sp.y, 0.3f)};
}

} // namespace lg27
