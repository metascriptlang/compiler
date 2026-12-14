#ifndef MS_SOLANA_H
#define MS_SOLANA_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#include "runtime/core/string.h"

#define MS_SOL_ACCOUNT_HEADER_SIZE 88ULL
#define MS_SOL_BORROW_OFFSET 4
#define MS_SOL_CLAIMED_RECORD 1

#ifndef MS_SOL_MAX_ACCOUNTS
#define MS_SOL_MAX_ACCOUNTS 255
#endif
_Static_assert(MS_SOL_MAX_ACCOUNTS >= 1 && MS_SOL_MAX_ACCOUNTS <= 255,
    "MS_SOL_MAX_ACCOUNTS is 1 to 255: the runtime numbers an instruction's accounts with one byte");

#ifdef MSOS_SOLANA

static inline msSolanaContext* msSolContext(void) {
    return msSolanaCurrentContext();
}

#else

typedef struct {
    uint64_t input;
    uint64_t result;
    uint64_t arenaPosition;
    uint64_t accountCount;
    uint64_t accountTable;
    uint64_t instructionData;
    uint64_t programId;
    bool err;
    void* currException;
    uint64_t rent[3];
} msSolanaContext;

uint64_t msSolHostContext(void);
uint64_t msSolHostInput(uint64_t size);
void msSolHostEnter(uint64_t input);
void msSolHostLeave(void);
uint64_t msSolHostResult(void);
void msSolHostRaise(uint64_t code, msString text);
uint64_t msSolHostFaultCodeOf(void);
void msSolHostClearFault(void);
msString msSolHostFaultMessage(void);
uint64_t msSolHostLogTotal(void);
msString msSolHostLogAt(uint64_t index);
uint64_t msSolHostInvocationTotal(void);
uint64_t msSolHostInvocationAt(uint64_t index);
void msSolHostSetClock(uint64_t slot, uint64_t epochStart, uint64_t epoch, uint64_t leaderEpoch, uint64_t unixTime);
void msSolHostSetSysvarStatus(uint64_t status);
void msSolHostCopy(uint64_t destination, uint64_t source, uint64_t length);
void msSolHostFill(uint64_t destination, uint8_t value, uint64_t length);
int32_t msSolHostCompare(uint64_t left, uint64_t right, uint64_t length);
uint64_t msSolHostInvokeSigned(uint64_t instruction, uint64_t accountInfos, uint64_t accountInfoCount, uint64_t signers, uint64_t signerCount);
uint64_t msSolHostRentReadTotal(void);

static inline msSolanaContext* msSolContext(void) {
    return (msSolanaContext*)(uintptr_t)msSolHostContext();
}

_Static_assert(offsetof(msSolanaContext, rent) == 72 && sizeof(msSolanaContext) == 96,
    "std/solana/simulatorHost.ms and simulatorContext.ms hold these offsets as constants");

#endif

#ifdef MSOS_SOLANA
/* std/solana/simulatorContext.ms parses the input, through std/solana/kernel.cms. */
uint64_t msSolEntryAccounts(uint64_t input, uint64_t table, uint64_t limit);
uint64_t msSolEntryInstructionData(uint64_t input);

static inline __attribute__((always_inline)) void msSolStart(const uint8_t* input, uint64_t* table, const uint8_t* instructionData) {
    if (!instructionData) instructionData = (const uint8_t*)msSolEntryInstructionData((uint64_t)input);
    msSolanaContext* context = msSolContext();
    context->accountCount = msSolEntryAccounts((uint64_t)input, (uint64_t)table, MS_SOL_MAX_ACCOUNTS);
    context->accountTable = (uint64_t)table;
    context->instructionData = (uint64_t)instructionData;
}
#endif

#endif
