#ifndef FOREIGN_THREAD_ACTOR_H
#define FOREIGN_THREAD_ACTOR_H
#include <stdint.h>
int32_t msTestActorOnForeignThread(void);
void msTestExpectActorAbort(int32_t onSpare);
int32_t msTestSendOnForeignThread(void);
int32_t foreignActorWork(void);
int32_t foreignSendWork(void);
#endif
