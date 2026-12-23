#pragma once

#include "LGSpring.h"

namespace lg27 {

struct Point {
  float x = 0.0f;
  float y = 0.0f;
};

struct Give {
  float lift = 16.0f;
  float stiffness = 2000.0f;
  float inside = 0.25f;
  Timing held{0.262f, 0.625f};
  Timing free{0.4f, 0.375f};
  float glow = 1.0f;
  float glowAround = 1.0f;
};

struct FingerLight {
  bool active = false;
  float amount = 0.0f;
  float fill = 0.0f;
  float x = 0.0f;
  float y = 0.0f;
  float radius = 40.0f;
};

Give giveOf(float width, float height);
Give menuGive(float width, float height);

class Bend {
public:
  Spring scaleX{1.0f, {0.3f, 1.0f}};
  Spring scaleY{1.0f, {0.3f, 1.0f}};
  Spring x{0.0f, {0.3f, 1.0f}};
  Spring y{0.0f, {0.3f, 1.0f}};

  void to(float sx, float sy, float dx, float dy, Timing timing);
  virtual bool step(float dt);
  virtual ~Bend() = default;
};

class Flex : public Bend {
public:
  bool held() const { return hasFrom_; }

  void press(Point at, float width, float height, bool isMouse, bool reducedMotion = false);
  void press(Point at, float width, float height, bool isMouse, const Give& customGive, bool reducedMotion = false);
  void move(Point at, bool reducedMotion = false);
  void release();
  FingerLight light() const;
  bool step(float dt) override;

private:
  Spring glow_{0.0f, {0.1f, 1.0f}};
  Spring around_{0.0f, {0.1f, 1.0f}};
  Spring spread_{1.0f, {0.5f, 1.0f}};
  Spring glowX_{0.0f, {0.15f, 1.0f}};
  Spring glowY_{0.0f, {0.15f, 1.0f}};
  Give give_{};
  float width_ = 44.0f;
  float height_ = 44.0f;
  bool hasFrom_ = false;
  Point from_{0.0f, 0.0f};
  float pull_ = 1.0f;
  float lift_ = 0.0f;
};

class Drift : public Bend {
public:
  void follow(Point at, float width, float height, bool held, float dt, bool reducedMotion = false);

private:
  void sample(Point at, float dt);

  bool hasAt_ = false;
  Point at_{0.0f, 0.0f};
  bool hasVelocity_ = false;
  Point velocity_{0.0f, 0.0f};
  Point speeding_{0.0f, 0.0f};
  float still_ = 0.0f;
};

} // namespace lg27
