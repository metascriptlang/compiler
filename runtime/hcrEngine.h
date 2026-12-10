#ifndef MS_HCR_ENGINE_H
#define MS_HCR_ENGINE_H

#include "runtime/hcr.h"
#include "runtime/core/system.h"

void msHcrLaunch(const char* dir, const char* stem);
msString msHcrLaunchDir(void);
msString msHcrLaunchStem(void);

int32_t msHcrGuardRun(msClosure body);
int32_t msHcrGuardInit(void* raw);
int32_t msHcrGuardProbe(void* raw);
msString msHcrGuardText(void);
void msHcrDefer(const char* moduleId, const char* name, void* init, void* deinit);
int32_t msHcrDeferredPending(const char* moduleId);

static inline int32_t msHcrCallInitStatus(void* raw) {
	((void (*)(void))raw)();
	return msErrTake() ? 1 : 0;
}

#endif
