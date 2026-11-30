#include <stdint.h>

double msTimeNow(void);

static inline double hcrHeaderNow(void) {
	return msTimeNow();
}
