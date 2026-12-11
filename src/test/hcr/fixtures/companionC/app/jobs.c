#include "jobs.h"
static int32_t bumps = 0;
int32_t hcrJobsDrain(void) { return 7; }
int32_t hcrJobsBump(void) { bumps += 1; return bumps; }
