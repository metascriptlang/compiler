#include "runtime/promise/dispatch.h"
#include "hook.h"
void corpusClearActorExitHook(void) { msSetActorExitHook(NULL); }
