#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t (*LGInternAtomFn)(const char *name);
typedef void (*LGAddFilterFn)(uint32_t atom, const void *descriptor);
typedef void (*LGStopEncodersFn)(void *context);

typedef struct LGBackboardResolvedSymbols {
    LGInternAtomFn internAtom;
    LGAddFilterFn addFilter;
    LGStopEncodersFn stopEncoders;
    const void *gaussianDescriptor;
    const uintptr_t *gaussianVtable;
    const uintptr_t *filterTableSlot;
    int renderSlot;
    int edgeInfoSlot;
    ptrdiff_t commandBufferOffset;
} LGBackboardResolvedSymbols;

uintptr_t LGBackboardStripCode(uintptr_t p);
uintptr_t LGBackboardStripData(uintptr_t p);
void *LGBackboardMakeCallable(uintptr_t p);
bool LGBackboardResolveSymbols(LGBackboardResolvedSymbols *out, unsigned osMajor);
const char *LGBackboardResolverLastError(void);

#ifdef __cplusplus
}
#endif
