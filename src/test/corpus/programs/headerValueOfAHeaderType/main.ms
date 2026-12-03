// @xfail(raiser): the Raiser refuses a C function of its header: the generated native bridge carries numbers, booleans and C string arguments, not this parameter or result type (card .inbox/compiler/2026-10-27-raiser-has-no-host-bridge-for-a-user-c-header-import)
// Parity program — a C variable of a header's type holds that type and does not name it, so the
// type keeps its own C name wherever the header is imported.
// Axes: a const of an anonymous typedef struct the program never reads, and a variable of a
// tagged struct it does read.
//
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
// @stdout: 2.5 8
// @exit: 0

import { valOf, spanOf, Val, wholeRange } from "./val.h";

const v: Val = { value: 2.5, unit: 1 };
console.log(`${valOf(v)} ${spanOf(wholeRange)}`);
