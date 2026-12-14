#ifndef MS_MAILBOX_H
#define MS_MAILBOX_H

#include <stdint.h>
#include <stdatomic.h>
#include <stdbool.h>
#include "runtime/drc.h"
#include "runtime/core/stringRep.h"

typedef struct msMessage {
    _Atomic(struct msMessage*) next;
    int32_t kind;
    void* replyFuture;
    char data[];
} msMessage;

_Static_assert(sizeof(msString) == 2 * sizeof(uint64_t), "an msString fills two message slots");

typedef struct msMpscQueue {
    _Atomic(msMessage*) head;
    msMessage* tail;
} msMpscQueue;

msMessage* msMsgAllocSized(int32_t kind, void* replyFut, int argCount);
msMessage* msMsgAlloc(int32_t kind, void* replyFut);
void msMsgFree(msMessage* m);
void msMsgSetPtr(msMessage* m, int idx, void* val);
void* msMsgGetPtr(msMessage* m, int idx);
void msMsgSetDouble(msMessage* m, int idx, double val);
void msMpscInit(msMpscQueue* q);
void msMpscDestroy(msMpscQueue* q);
bool msMpscPush(msMpscQueue* q, msMessage* msg);
bool msMpscPushChain(msMpscQueue* q, msMessage* first, msMessage* last);
msMessage* msMpscPop(msMpscQueue* q);
bool msMpscIsEmpty(msMpscQueue* q);
bool msMpscMarkEmpty(msMpscQueue* q);

#endif
