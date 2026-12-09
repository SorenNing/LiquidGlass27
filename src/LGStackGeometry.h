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

// Geometry predicate for iOS 17 notification stacks (handles 1st and 2nd rear cards
// tucked behind a front card, whether sticking out below, flush, or tucked slightly
// inside the front card's bottom edge, and across scale down to 0.60x width).
// Caller must also verify NCNotificationListView membership and that frontCell draws above rearCell.
static inline bool LGStackCoversRear(LGStackRect front, LGStackRect rear) {
    if (!LGValidStackRect(front) || !LGValidStackRect(rear)) return false;
    const double width = fmin(front.width, rear.width);
    const double height = fmin(front.height, rear.height);
    const double deltaX = (rear.x + rear.width * 0.5) - (front.x + front.width * 0.5);
    const double tail = (rear.y + rear.height) - (front.y + front.height);
    const double maxTail = fmax(56.0, (rear.height - front.height) + 48.0);
    if (fabs(deltaX) > fmax(6.0, width * 0.08) ||
        rear.width < front.width * 0.60 ||
        rear.width > front.width * 1.06 ||
        rear.y < front.y - 16.0 ||
        tail < -height * 0.75 ||
        tail > maxTail) {
        return false;
    }

    const double horizontal = fmin(front.x + front.width, rear.x + rear.width) - fmax(front.x, rear.x);
    const double vertical = fmin(front.y + front.height, rear.y + rear.height) - fmax(front.y, rear.y);
    return horizontal >= width * 0.75 && vertical >= height * 0.30;
}
