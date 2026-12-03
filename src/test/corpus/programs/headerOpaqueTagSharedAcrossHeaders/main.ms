// @xfail(raiser): the Raiser refuses a C function of its header: the generated native bridge carries numbers, booleans and C string arguments, not this parameter or result type (card .inbox/compiler/2026-10-27-raiser-has-no-host-bridge-for-a-user-c-header-import)
// Parity program — an incomplete C struct or union that two headers name is one type, so a
// handle one header returns is the handle the other header takes.
// Axes: a struct and a union tag, named through a typedef in one header and bare in the other;
// a handle made through one header in one module and read through the other in another module,
// and one umbrella header that includes both. A typedef declared again in one translation unit
// is pinned in cimport/emit.ms, not here: it loops forever in compilers before the fix, and the
// gate builds this program with the base compiler.
//
// @skip-js: a C header import binds C symbols; the JS backend has no C linkage
// @stdout: 7 9|56
// @exit: 0

import { makeRes, makeCell } from "./a.h";
import { readBoth } from "./reader";
import { viaUmbrella } from "./umbrella";

console.log(`${readBoth(makeRes(7), makeCell(9))}|${viaUmbrella(5)}`);
