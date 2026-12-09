#pragma once

#include <math.h>
#include <stdbool.h>

typedef struct {
    double x, y, width, height;
} LGStackRect;

static inline bool LGValidStackRect(LGStackRect rect) {
    return isfinite(rect.x) && isfinite(rect.y) &&
        isfinite(rect.width) && isfinite(rect.height) &&
        rect.width > 2.0 && rect.height > 2.0 &&
        isfinite(rect.x + rect.width) && isfinite(rect.y + rect.height);
}

// Geometry predicate for iOS 17 notification stacks (both single-app grouped stacks
// and multi-app Lock Screen "Stack" mode, covering equal-height, shorter-behind-taller,
// AND taller-behind-shorter rear cards peeking below, flush, or tucked behind front).
// Caller must also verify shared root NCNotificationListView membership and that
// frontCell draws visually above rearCell at their lowest common ancestor CALayer.
static inline bool LGStackCoversRear(LGStackRect front, LGStackRect rear) {
    if (!LGValidStackRect(front) || !LGValidStackRect(rear)) return false;
    const double width = fmin(front.width, rear.width);
    const double height = fmin(front.height, rear.height);
    const double deltaX = (rear.x + rear.width * 0.5) - (front.x + front.width * 0.5);
    if (fabs(deltaX) > fmax(12.0, width * 0.12) ||
        rear.width < front.width * 0.55 ||
        rear.width > front.width * 1.10) {
        return false;
    }

    const double horizontal = fmin(front.x + front.width, rear.x + rear.width) - fmax(front.x, rear.x);
    const double vertical = fmin(front.y + front.height, rear.y + rear.height) - fmax(front.y, rear.y);
    return horizontal >= width * 0.72 && vertical >= height * 0.30;
}
