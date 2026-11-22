#pragma once
#include <stdint.h>
typedef struct __attribute__((aligned(64))) { int32_t a; } OverAligned64;
typedef struct __attribute__((aligned(128))) { int32_t a; } OverAligned128;
static inline int32_t overAlignedMod64(const void* p) { return (int32_t)((uintptr_t)p % 64); }
static inline int32_t overAlignedMod128(const void* p) { return (int32_t)((uintptr_t)p % 128); }
