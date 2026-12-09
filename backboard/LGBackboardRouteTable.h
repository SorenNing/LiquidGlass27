#pragma once
#include <atomic>
#include <stddef.h>
#include <stdint.h>
#include "LGGlassIPC.h"

// 4104 published filter atoms (512 notif x 4 + 512 folder x 4 + 2 dock x 4);
// no deletion during process lifetime. Load factor ~25% in 16384 slots keeps
// negative system Gaussian-filter lookups lock-free and O(1).
class LGBackboardRouteTable {
    static constexpr size_t kCapacity = 16384;
    std::atomic<uint64_t> slots_[kCapacity]{};
public:
    bool insert(uint32_t atom, uint32_t slotId, bool dark, LGGlassProfile profile, bool *isNew) {
        if (isNew) *isNew = false;
        if (!atom || slotId >= 65536U) return false;
        const uint64_t packed = uint64_t(atom)
            | (uint64_t(slotId) << 32)
            | (uint64_t(dark ? 1U : 0U) << 48)
            | (uint64_t(uint8_t(profile) & 0x3U) << 49);
        const size_t start = size_t(atom ^ (atom >> 16)) & (kCapacity - 1);
        for (size_t n = 0; n < kCapacity; ++n) {
            auto &slot = slots_[(start + n) & (kCapacity - 1)];
            uint64_t old = slot.load(std::memory_order_relaxed);
            while (!old || uint32_t(old) == atom) {
                const bool fresh = !old;
                if (slot.compare_exchange_weak(old, packed, std::memory_order_release,
                                               std::memory_order_relaxed)) {
                    if (isNew) *isNew = fresh;
                    return true;
                }
            }
        }
        return false;
    }

    bool lookup(uint32_t atom, uint32_t *slotId = nullptr, bool *dark = nullptr,
                LGGlassProfile *profile = nullptr) const {
        if (!atom) return false;
        const size_t start = size_t(atom ^ (atom >> 16)) & (kCapacity - 1);
        for (size_t n = 0; n < kCapacity; ++n) {
            const uint64_t packed = slots_[(start + n) & (kCapacity - 1)].load(std::memory_order_acquire);
            if (!packed) return false;
            if (uint32_t(packed) != atom) continue;
            if (slotId) *slotId = uint32_t((packed >> 32) & 0xFFFFU);
            if (dark) *dark = bool((packed >> 48) & 1U);
            if (profile) *profile = (LGGlassProfile)((packed >> 49) & 0x3U);
            return true;
        }
        return false;
    }
};
static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "compositor route reads must be lock-free");
