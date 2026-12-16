// Parity program — an `@exportName` function that returns a struct has the prototype its C callers declare: the
// struct comes back by value, not through a hidden result pointer. Axes: a 16-byte, a 4-byte and a 24-byte struct
// (registers and memory on both arm64 and x86-64), each called from C by that prototype and from MetaScript in its
// own module, from another module, through its extern declaration, and through a lambda held as a closure. A C function
// that returns such a struct is called the same way, inside a function and at module level. Taking the function itself as a value is
// refused (c exportedStructEmit).
//
// @skip-js: the C caller binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: C 409 5 678
// @stdout: same 409 5 678
// @stdout: other 409 5 678
// @stdout: closure 209
// @stdout: extern 409 5 678 | 125 236
// @exit: 0

import { corpusExretPairFromC, corpusExretTinyFromC, corpusExretWideFromC } from "./caller.h";
import { Pair, Tiny, Wide, makePair, makeTiny, makeWide, pairCode, wideCode, sameModule } from "./exported";

console.log(`C ${corpusExretPairFromC(4)} ${corpusExretTinyFromC(5)} ${corpusExretWideFromC(6)}`);
console.log(`same ${sameModule()}`);
console.log(`other ${pairCode(makePair(4))} ${makeTiny(5).kind} ${wideCode(makeWide(6))}`);

const closure: (kind: int32) => Pair = (kind: int32): Pair => makePair(kind);
console.log(`closure ${pairCode(closure(2))}`);

extern function corpusExretMakePair(kind: int32): Pair;
extern function corpusExretMakeTiny(kind: int32): Tiny;
extern function corpusExretMakeWide(a: int64): Wide;
extern function corpusExretWideMadeByC(a: int64): Wide;

function madeByC(a: int64): int64 {
	const w = corpusExretWideMadeByC(a);
	return w.a * 100 + (w.b - 2) * 10 + w.c;
}

function throughExterns(): string {
	const pair = corpusExretMakePair(4);
	const tiny = corpusExretMakeTiny(5);
	const wide = corpusExretMakeWide(6);
	return `${pairCode(pair)} ${tiny.kind} ${wideCode(wide)}`;
}

const topWide = corpusExretWideMadeByC(2);
console.log(`extern ${throughExterns()} | ${madeByC(1)} ${topWide.a * 100 + (topWide.b - 2) * 10 + topWide.c}`);
