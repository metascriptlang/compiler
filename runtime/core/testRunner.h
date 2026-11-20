/*
 * The C side of `msc test`: the tables codegen emits per module and passes to ms_test_main,
 * the runner's entry points std/test/runner.cms defines, and the primitives its body cannot
 * name itself. Included only in test builds.
 */

#ifndef MS_TEST_RUNNER_H
#define MS_TEST_RUNNER_H

#include "runtime/core/system.h"

typedef struct {
    const char* name;
    const char* group;   /* NULL for ungrouped tests */
    void (*fn)(void);
} MsTestEntry;

typedef struct {
    const char* file_path;
    MsTestEntry* entries;  /* ends with an entry whose fn is NULL */
} MsTestModule;

void msAssertFail(const char* message, const char* file, int32_t line);
int32_t ms_test_main(MsTestModule* modules, int32_t argc, const char** argv);
int32_t ms_test_main_timed(MsTestModule* modules, int32_t argc, const char** argv);

static inline void msTestCall(void* fn) { ((void (*)(void))fn)(); }
static inline bool msTestRaised(void) { return msErr; }
static inline void msTestRaise(void) { msErr = true; }

#endif /* MS_TEST_RUNNER_H */
