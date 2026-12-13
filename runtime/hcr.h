#ifndef MS_HCR_H
#define MS_HCR_H

#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>

#if defined(_WIN32)
#include <windows.h>
#define MS_HCR_EXPORT __declspec(dllexport)
#else
#include <dlfcn.h>
#define MS_HCR_EXPORT __attribute__((visibility("default")))
#endif

typedef struct MsHcrCell {
	void* current;
	void* entry;
} MsHcrCell;

#if defined(__GNUC__) || defined(__clang__)
#define MS_HCR_CELL_READ static inline __attribute__((always_inline, no_sanitize("undefined")))
#else
#define MS_HCR_CELL_READ static inline
#endif

MS_HCR_CELL_READ void* msHcrVariableStorage(const MsHcrCell* cell) { return cell->current; }
MS_HCR_CELL_READ int32_t msHcrMoved(const MsHcrCell* cell, void* self) {
	return cell != NULL && cell->current != NULL && cell->current != self ? 1 : 0;
}
MS_HCR_CELL_READ void* msHcrFunctionValue(const MsHcrCell* cell) { return cell->entry != NULL ? cell->entry : cell->current; }

void* msHcrBind(const char* moduleId, const char* symbol, const char* key);
int32_t msHcrModuleBegin(const char* moduleId);
void* msHcrRegisterFunction(const char* moduleId, const char* symbol, const char* key, void* address, int32_t forwards);
int32_t msHcrRegisterVariable(const char* moduleId, const char* symbol, const char* key, uint64_t size, void** out);
void* msHcrBindThreadVariable(const char* moduleId, const char* symbol, const char* key);
void* msHcrThreadVariable(void* cell, int32_t size);
void msHcrStageBegin(void);
void msHcrStageEnd(void);
int32_t msHcrStaged(const char* moduleId);
void msHcrCommit(const char* moduleId);
void msHcrRollback(const char* moduleId);
void msHcrRevert(const char* moduleId);
void msHcrDiscard(const char* moduleId);
void msHcrFinalize(const char* moduleId);
void* msHcrTypeInfo(const char* moduleId, const char* typeName);
void msHcrRestoreTypeInfos(const char* moduleId);
int64_t msHcrLiveCount(const char* moduleId, const char* typeName);
void msHcrSetDeferred(const char* moduleId, void* record);
void* msHcrDeferredRecord(const char* moduleId);
const char* msHcrDeferredId(void* record);
void msHcrCoreInit(void);
void msHcrCoreDeinit(void);

#endif
