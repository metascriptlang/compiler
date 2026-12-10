#include "bridge.h"
#include <string.h>
static int64_t counter;
int64_t addTwo(int64_t a, int64_t b) { return a + b + counter; }
double halve(double d) { return d / 2; }
int64_t textLen(const char* s) { return (int64_t)strlen(s); }
void bump(void) { counter += 1; }
