#include <stdint.h>
#include "x265.h"

// x265_api_get is a versioned macro, which Swift can't import; expose it as a function.
static inline const x265_api *vs_x265_api(void) { return x265_api_get(0); }
