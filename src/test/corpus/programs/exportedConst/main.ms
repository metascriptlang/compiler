// Parity program — `@exportName` on a `const` of static data defines a C `const` object under that name with
// a braced initializer, so C reads the table through its own declaration. The table's type is a header
// struct, so the definition and the header's `extern const` agree: a function-pointer field that C calls, a
// null one it tests, and an integer it reads, a cstring field C measures, and a sized array of header structs that C declares as
// `extern const corpusRow corpusRows[3]` and sums, and a flags integer that is an `|` of two header macros, written as `extern const` names. MetaScript reads the same values.
//
// @skip-js: the C view binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: 22 7 6 5000000000
// @stdout: 5 66 20
// @stdout: 17
// @exit: 0

@include("./constLayout.h");

import { corpusInfo, corpusRow } from "./constLayout.h";

extern function corpusInfoCallC(x: int32): int32;
extern function corpusInfoOtherC(x: int32): int32;
extern function corpusInfoBigC(): int64;
extern function corpusNameLenC(): int64;
extern function corpusRowsSumC(): int64;
extern function corpusFlagsC(): int64;
extern const corpusFlagA: int64;
extern const corpusFlagB: int64;

function triple(n: int32): int32 { return n * 3; }

@exportName("corpusInfoTable") const info: corpusInfo = { weight: 7, hook: triple, other: triple, big: 5000000000, name: "Error", flags: corpusFlagA | corpusFlagB };
@exportName("corpusRows") const rows: corpusRow[3] = [{ tag: 1, big: 10 }, { tag: 2, big: 20 }, { tag: 3, big: 30 }];

console.log(`${corpusInfoCallC(5)} ${info.weight} ${corpusInfoOtherC(2)} ${corpusInfoBigC()}`);
console.log(`${corpusNameLenC()} ${corpusRowsSumC()} ${rows[1].big}`);
console.log(`${corpusFlagsC()}`);
