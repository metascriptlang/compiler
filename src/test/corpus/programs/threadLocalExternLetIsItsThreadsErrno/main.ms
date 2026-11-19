// @serial
// @skip-js: `extern let` binds C's errno; the JS backend has no C linkage
// @xfail(raiser): the module has no Raiser tier; it runs on C
// @stdout: main 34
// @stdout: tasks 64 kept 64
// note: C's errno is one value per thread, and `@threadLocal extern let` says so, which lets a
//   spawned thunk write it: without the decorator the write is refused as a mutable variable
//   captured by spawn. The C compiler takes the name as the header spells it, a macro on every
//   platform here, so a declaration emitted for it would not compile. A task writes its own
//   code and reads it back while 63 others write theirs; it runs to its end on one thread, so
//   what it reads back never depends on which thread ran it. The main thread's value is read
//   before any task starts, because a task the main thread runs while it waits writes its copy.

import { fail, lastError, kept } from "./lib";

fail(34);
console.log(`main ${lastError()}`);
console.log(`tasks 64 kept ${await kept(64)}`);
