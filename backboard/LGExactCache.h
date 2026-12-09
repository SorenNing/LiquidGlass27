#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "LGGlassIPC.h"
#include "LGGlassPrefs.h"

// Call only while the renderer resource lock is held. Stores immutable uniforms,
// NEVER captured pixels, textures, geometry samples or presentation timestamps.
template <typename Key, typename Value, size_t Capacity>
class LGExactCache {
    struct Entry { Key key{}; Value value{}; uint64_t used = 0; bool valid = false; };
    Entry entries_[Capacity]{};
    uint64_t sequence_ = 0;
    size_t lastHit_ = 0;
public:
    void clear() {
        for (auto &e : entries_) e.valid = false;
        sequence_ = 0;
        lastHit_ = 0;
    }
    template <typename Builder>
    const Value &get(const Key &key, Builder build) {
        if (entries_[lastHit_].valid && entries_[lastHit_].key == key) {
            entries_[lastHit_].used = ++sequence_;
            return entries_[lastHit_].value;
        }
        size_t victimIdx = 0;
        for (size_t i = 0; i < Capacity; ++i) {
            Entry &e = entries_[i];
            if (e.valid && e.key == key) {
                e.used = ++sequence_;
                lastHit_ = i;
                return e.value;
            }
            if (!e.valid || (entries_[victimIdx].valid && e.used < entries_[victimIdx].used)) {
                victimIdx = i;
            }
        }
        Entry &v = entries_[victimIdx];
        v.value = build(key);
        v.key = key;
        v.valid = true;
        v.used = ++sequence_;
        lastHit_ = victimIdx;
        return v.value;
    }
};

static inline uint32_t LGFloatBits(float value) {
    uint32_t bits;
    memcpy(&bits, &value, sizeof(bits));
    return bits;
}

struct LGRenderUniformKey {
    LGGlassProfile profile;
    float width, height, radius, scale, blurScale;
    bool isDark, continuousCapsule;
    LGGlassPrefs prefs;
    bool operator==(const LGRenderUniformKey &o) const {
        if (profile != o.profile ||
            LGFloatBits(width) != LGFloatBits(o.width) ||
            LGFloatBits(height) != LGFloatBits(o.height) ||
            LGFloatBits(radius) != LGFloatBits(o.radius) ||
            LGFloatBits(scale) != LGFloatBits(o.scale) ||
            LGFloatBits(blurScale) != LGFloatBits(o.blurScale) ||
            isDark != o.isDark ||
            continuousCapsule != o.continuousCapsule) {
            return false;
        }
        if (profile == LGProfileNotification) {
            return memcmp(&prefs.blurStrength, &o.prefs.blurStrength, LG_NOTIF_GPU_PREFS_BYTES) == 0;
        }
        if (profile == LGProfileFolder) {
            return memcmp(&prefs.folderThickness, &o.prefs.folderThickness, LG_FOLDER_GPU_PREFS_BYTES) == 0;
        }
        return memcmp(&prefs.dockThickness, &o.prefs.dockThickness, LG_DOCK_GPU_PREFS_BYTES) == 0;
    }
};
