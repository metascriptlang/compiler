// @stdout: name:a name:b|kept|name:c name:d
// @xfail(raiser): the Raiser refuses a C function of its header: the generated native bridge carries numbers, booleans and C string arguments, not this parameter or result type (card .inbox/compiler/2026-10-27-raiser-has-no-host-bridge-for-a-user-c-header-import)
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
// A `const char *` a C function returns imports as cstring, a pointer the C side keeps. It becomes
// a string only where `as string` copies it, so a later call that rewrites the buffer, or a free,
// cannot change the string the author holds. Axes: a shared static buffer rewritten per call
// (const and function return), a heap buffer freed after the copy (read under ASan).
import { corpus1272Name, corpus1272Make, corpus1272Free } from "./held.h";

const a = corpus1272Name("a") as string;
const b = corpus1272Name("b") as string;
const heap = corpus1272Make("kept");
const kept = heap as string;
corpus1272Free(heap);
function named(s: string): string { return corpus1272Name(s) as string; }
const c = named("c");
const d = named("d");
console.log(`${a} ${b}|${kept}|${c} ${d}`);
