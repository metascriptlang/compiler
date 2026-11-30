#include <stdint.h>
#include "kept.h"

int32_t hcrKeptNow(void) {
	return hcrHeaderNow() > 0 ? 1 : 0;
}
