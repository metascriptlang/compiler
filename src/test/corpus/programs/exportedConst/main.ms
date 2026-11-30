// Parity program — `@exportName` on a `const` of static data defines a C `const` object under that name with
// a braced initializer, so C reads the table through its own declaration. The table's type is a header
// struct, so the definition and the header's `extern const` agree: a function-pointer field that C calls, a
// null one it tests, and an integer it reads. MetaScript reads the same values.
//
// @skip-js: the C view binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: 22 7 6 5000000000
// @exit: 0

@include("./constLayout.h");

import { corpusInfo } from "./constLayout.h";

extern function corpusInfoCallC(x: int32): int32;
extern function corpusInfoOtherC(x: int32): int32;
extern function corpusInfoBigC(): int64;

function triple(n: int32): int32 { return n * 3; }

@exportName("corpusInfoTable") const info: corpusInfo = { weight: 7, hook: triple, other: triple, big: 5000000000 };

console.log(`${corpusInfoCallC(5)} ${info.weight} ${corpusInfoOtherC(2)} ${corpusInfoBigC()}`);
