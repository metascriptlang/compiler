// Parity program — `@exportName` on a struct gives its C type that name verbatim and the layout the
// declaration spells (fields in order, C alignment): a C view of the same bytes, with its own
// offset and size static asserts, reads what MetaScript wrote and writes what MetaScript reads.
// Axes: a module-level and a local value, written by each side and read by the other, a value
// made in another module, and `sizeof Pair` against C's.
//
// @skip-js: the C view binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: 24 true
// @stdout: 1000005005 1000005005
// @stdout: 3000001021 true
// @exit: 0

@include("./pairLayout.h");

import { Pair, pairSum } from "./pair";

extern function corpusPairSizeC(): int64;
extern function corpusPairSumC(p: Ptr<void>): int64;
extern function corpusPairFillC(p: Ptr<void>, k: int32): void;

console.log(`${sizeof Pair} ${sizeof Pair == corpusPairSizeC()}`);

let written: Pair = { tag: 5, big: 1000005000, small: 0, flag: false };
console.log(`${pairSum(written)} ${corpusPairSumC(written as Ptr<void>)}`);

let filled: Pair = { tag: 0, big: 0, small: 0, flag: false };
corpusPairFillC(filled as Ptr<void>, 3);
console.log(`${pairSum(filled)} ${pairSum(filled) == corpusPairSumC(filled as Ptr<void>)}`);
