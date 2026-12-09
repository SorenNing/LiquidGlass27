#pragma once
#include <stdbool.h>
#include <stdint.h>

static inline bool LGSlotAcquire(bool *used, uint32_t capacity, uint32_t *outSlot) {
    if (!used || !outSlot) return false;
    for (uint32_t i = 0; i < capacity; ++i) {
        if (!used[i]) {
            used[i] = true;
            *outSlot = i;
            return true;
        }
    }
    return false;
}

static inline void LGSlotRelease(bool *used, uint32_t capacity, uint32_t slot) {
    if (used && slot < capacity) used[slot] = false;
}
