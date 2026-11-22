/*
 * The Emscripten (browser WASM) dispatcher's host glue; the loop is std/core/promise/dispatchWasm.cms.
 * What stays C is what MetaScript cannot say: emscripten_sleep (JSPI suspends the wasm stack in it),
 * the host import msb_wake, the exported msb_pump and the _Noreturn refusal.
 */
#ifdef MSOS_EMCC

#include "dispatch.h"
#include <emscripten.h>
#include <stdio.h>
#include <stdlib.h>

int64_t msMonoTimeMs(void) {
    return (int64_t)(emscripten_get_now());
}

_Noreturn void msHostWaitRefused(const char* what) {
    fprintf(stderr, "%s in wasm-placed code cannot finish: the JS side runs the event loop only "
        "between boundary calls, so await the value instead\n", what);
    abort();
}

#ifdef MSOS_HOST_PUMPED
__attribute__((import_module("env"), import_name("msb_wake"))) void msb_wake(int32_t delayMs);

bool msHostPumped(void) { return true; }
void msHostWake(int32_t delayMs) { msb_wake(delayMs); }

void msSleepMs(int ms) {
    (void)ms;
    msHostWaitRefused("a synchronous sleep");
}

void msEmccIdle(int32_t ms) {
    (void)ms;
    msHostWaitRefused("a synchronous sleep");
}

int32_t msb_pump_step(void);
EMSCRIPTEN_KEEPALIVE int32_t msb_pump(void) { return msb_pump_step(); }
#else
bool msHostPumped(void) { return false; }
void msHostWake(int32_t delayMs) { (void)delayMs; }

void msSleepMs(int ms) {
    emscripten_sleep(ms);
}

/* The loop's idle wait: not msSleepMs, so a program that never names a sleep or a timer links no JSPI. */
void msEmccIdle(int32_t ms) {
    emscripten_sleep(ms);
}
#endif

#endif /* MSOS_EMCC */
