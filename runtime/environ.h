#ifndef MS_ENVIRON_H
#define MS_ENVIRON_H

extern char** environ;
/* The array setenv moves, read through a C function so a task may call it (a task that reaches a
 * mutable `extern let` is refused), with the read taken under the environment lock of std/process/locks.cms. */
static inline char** msEnviron(void) { return environ; }

#endif
