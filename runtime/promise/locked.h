/*
 * The park and spin primitives of the ticket lock in std/core/promise/locked.cms
 * (the lock, the holder bookkeeping and the Locked<T> entry points are std), kept
 * here as the macros and inline calls that awaitGroup.h and runtime/core/system.c
 * still call by name.
 */
#ifndef MS_LOCKED_H
#define MS_LOCKED_H

#include <stdint.h>
#include <stdbool.h>

/* ===== Atomic primitives ===== */

#if defined(__GNUC__) || defined(__clang__)
  #define msAtomicLoad(p) __atomic_load_n(p, __ATOMIC_SEQ_CST)
  #if defined(__x86_64__) || defined(__i386__)
    #define msCpuRelax() __builtin_ia32_pause()
  #elif defined(__aarch64__)
    #define msCpuRelax() __asm__ volatile("yield")
  #else
    #define msCpuRelax() ((void)0)
  #endif
#elif defined(_MSC_VER)
  #include <intrin.h>
  #define msAtomicLoad(p) (*(volatile int*)(p))
  #define msCpuRelax() _mm_pause()
#else
  /* Fallback: non-atomic (single-threaded only) */
  #define msAtomicLoad(p) (*(p))
  #define msCpuRelax() ((void)0)
#endif

/* ===== Address-keyed park (Tier 1: adaptive spin→park) ===== */
#if defined(__APPLE__) && !defined(MSOS_BARE)
  #define MS_ULOCK_CMP_WAIT 1u
  #define MS_ULOCK_WAKE_ALL 0x00000100u
  extern int __ulock_wait(uint32_t op, void* addr, uint64_t val, uint32_t timeout_us);
  extern int __ulock_wake(uint32_t op, void* addr, uint64_t wake);
  static inline void msFutexWait(void* addr, int expected) {
    __ulock_wait(MS_ULOCK_CMP_WAIT, addr, (uint32_t)expected, 0);
  }
  static inline void msFutexWakeAll(void* addr) {
    __ulock_wake(MS_ULOCK_CMP_WAIT | MS_ULOCK_WAKE_ALL, addr, 0);
  }
  static inline void msFutexWaitUs(void* addr, int expected, uint32_t us) {
    __ulock_wait(MS_ULOCK_CMP_WAIT, addr, (uint32_t)expected, us);
  }
#elif defined(__linux__) && !defined(MSOS_BARE)
  #include <limits.h>
  #include <unistd.h>
  #include <sys/syscall.h>
  #include <linux/futex.h>
  #include <time.h>
  static inline void msFutexWait(void* addr, int expected) {
    syscall(SYS_futex, addr, FUTEX_WAIT_PRIVATE, expected, (void*)0, (void*)0, 0);
  }
  static inline void msFutexWakeAll(void* addr) {
    syscall(SYS_futex, addr, FUTEX_WAKE_PRIVATE, INT_MAX, (void*)0, (void*)0, 0);
  }
  static inline void msFutexWaitUs(void* addr, int expected, uint32_t us) {
    struct timespec ts = { (time_t)(us / 1000000u), (long)(us % 1000000u) * 1000L };
    syscall(SYS_futex, addr, FUTEX_WAIT_PRIVATE, expected, &ts, (void*)0, 0);
  }
#elif defined(_WIN32) && !defined(MSOS_BARE)
  /* Defined once in runtime/core/system.c, so this header needs no <windows.h>
   * and every file shares one WaitOnAddress/WakeByAddressAll resolution. */
  void msFutexWait(void* addr, int expected);
  void msFutexWakeAll(void* addr);
  void msFutexWaitUs(void* addr, int expected, uint32_t us);
#else
  static inline void msFutexWait(void* addr, int expected) { (void)addr; (void)expected; msCpuRelax(); }
  static inline void msFutexWakeAll(void* addr) { (void)addr; }
  static inline void msFutexWaitUs(void* addr, int expected, uint32_t us) { (void)addr; (void)expected; (void)us; msCpuRelax(); }
#endif

#endif /* MS_LOCKED_H */
