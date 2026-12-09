#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "LGGlassIPC.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LGBackboardRoute {
    uint32_t slot;
    bool isDark;
    LGGlassProfile profile;
} LGBackboardRoute;

typedef struct LGBackboardRenderLayout {
    ptrdiff_t filterAtomOffset;
    ptrdiff_t sourceTextureOffset;
    ptrdiff_t destinationTextureOffset;
    ptrdiff_t contextDestinationOffset;
    ptrdiff_t commandBufferOffset;
} LGBackboardRenderLayout;

typedef void (*LGGaussianRender13Fn)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, uintptr_t flags,
    uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);

typedef void (*LGGaussianRender14Fn)(
    void *self, void *filter, uintptr_t opaque2, void *context, float opacity,
    void *sourceSurface, float scale, double opaqueD2,
    uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);

typedef void (*LGBackboardStopEncodersFn)(void *context);
typedef bool (*LGBackboardLookupRouteFn)(uint32_t atom, LGBackboardRoute *outRoute);

typedef struct LGBackboardRenderBindings {
    LGBackboardRenderLayout layout;
    LGGaussianRender13Fn previousRender13;
    LGGaussianRender14Fn previousRender14;
    LGBackboardStopEncodersFn stopEncoders;
    LGBackboardLookupRouteFn lookupRoute;
} LGBackboardRenderBindings;

LGBackboardRenderLayout LGBackboardLayoutForOS(unsigned major, ptrdiff_t commandBufferOffset);
bool LGBackboardRenderConfigure(const LGBackboardRenderBindings *bindings);
void LGBackboardRender13(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, uintptr_t flags,
                         uintptr_t opaque6, uintptr_t opaque7, uintptr_t opaque8);
void LGBackboardRender14(void *self, void *filter, uintptr_t opaque2, void *context,
                         float opacity, void *sourceSurface, float scale, double opaqueD2,
                         uintptr_t opaque5, uintptr_t opaque6, uintptr_t opaque7);
void LGBackboardRenderShutdown(void);

#ifdef __cplusplus
}
#endif
