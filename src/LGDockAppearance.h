#ifndef LG_DOCK_APPEARANCE_H
#define LG_DOCK_APPEARANCE_H
#include <stdbool.h>
#include <math.h>

// Event-bounded guard, not a timer, polling loop or general prohibition on hiding.
// System-owned Dock/ancestor alpha and hidden still apply normally.
typedef struct LGDockAppearanceState {
    double until;
    double alpha;
} LGDockAppearanceState;

static inline LGDockAppearanceState LGDockAppearanceBegin(double now, double alpha) {
    LGDockAppearanceState state = {0.0, 0.0};
    if (isfinite(now) && isfinite(alpha) && alpha > 0.01) {
        state.until = now + 1.0;
        state.alpha = fmin(alpha, 1.0);
    }
    return state;
}

static inline bool LGDockAppearanceHolds(LGDockAppearanceState state, double now,
                                         bool dockVisible, double requestedAlpha) {
    return dockVisible && state.alpha > 0.01 && now < state.until &&
           requestedAlpha < state.alpha;
}

static inline bool LGDockRenderDark(bool geometryValid, bool geometryDark, bool routeDark) {
    return geometryValid ? geometryDark : routeDark;
}
#endif
