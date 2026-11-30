#include <stdint.h>

double msTimeNow(void);

int32_t hcrKeptNow(void) {
	return msTimeNow() > 0 ? 1 : 0;
}
