#ifndef MS_ENV_LOCK_H
#define MS_ENV_LOCK_H

/* Defined once in runtime/core/system.c: every reader and writer of the process environment takes it,
 * as the reference library's envLock does (readers shared, setenv and unsetenv exclusive). */
#ifdef _WIN32
#include <windows.h>
extern SRWLOCK _msEnvLock;
static inline void msEnvLockRead(void) { AcquireSRWLockShared(&_msEnvLock); }
static inline void msEnvUnlockRead(void) { ReleaseSRWLockShared(&_msEnvLock); }
static inline void msEnvLockWrite(void) { AcquireSRWLockExclusive(&_msEnvLock); }
static inline void msEnvUnlockWrite(void) { ReleaseSRWLockExclusive(&_msEnvLock); }
#elif defined(__EMSCRIPTEN__) || defined(__wasi__) || defined(MSOS_BARE)
static inline void msEnvLockRead(void) {}
static inline void msEnvUnlockRead(void) {}
static inline void msEnvLockWrite(void) {}
static inline void msEnvUnlockWrite(void) {}
#else
#include <pthread.h>
#ifndef __APPLE__
extern char** environ;
/* The array setenv moves: a C function, so a task may call it, with the read taken under msEnvLockRead. */
static inline char** msEnviron(void) { return environ; }
#endif
extern pthread_rwlock_t _msEnvLock;
static inline void msEnvLockRead(void) { pthread_rwlock_rdlock(&_msEnvLock); }
static inline void msEnvUnlockRead(void) { pthread_rwlock_unlock(&_msEnvLock); }
static inline void msEnvLockWrite(void) { pthread_rwlock_wrlock(&_msEnvLock); }
static inline void msEnvUnlockWrite(void) { pthread_rwlock_unlock(&_msEnvLock); }
#endif

#endif
