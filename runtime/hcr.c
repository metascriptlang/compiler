#include "runtime/hcr.h"
#include "runtime/hcrEngine.h"
#include "runtime/types.h"
#include "runtime/hcrTls.h"
#include <stddef.h>
#include <stdatomic.h>
#include <string.h>

#if defined(_WIN32) && defined(MS_HCR_CORE)
uint32_t msHcrTlsIndex;
#endif
