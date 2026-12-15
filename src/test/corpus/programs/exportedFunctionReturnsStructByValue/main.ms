// Parity program — an `@exportName` function that returns a struct has the prototype its C callers declare: the
// struct comes back by value, not through a hidden result pointer. Axes: a 16-byte, a 4-byte and a 24-byte struct
// (registers and memory on both arm64 and x86-64), each called from C by that prototype and from MetaScript in its
// own module, from another module, and through a lambda held as a closure; taking the function itself as a value is
// refused (c exportedStructEmit).
//
// @skip-js: the C caller binds C symbols; the JS backend has no C linkage
// @skip-raiser: the Raiser calls no C function outside the host table std registers
// @stdout: C 409 5 678
// @stdout: same 409 5 678
// @stdout: other 409 5 678
// @stdout: closure 209
// @exit: 0

import { corpusExretPairFromC, corpusExretTinyFromC, corpusExretWideFromC } from "./caller.h";
import { Pair, makePair, makeTiny, makeWide, pairCode, wideCode, sameModule } from "./exported";

console.log(`C ${corpusExretPairFromC(4)} ${corpusExretTinyFromC(5)} ${corpusExretWideFromC(6)}`);
console.log(`same ${sameModule()}`);
console.log(`other ${pairCode(makePair(4))} ${makeTiny(5).kind} ${wideCode(makeWide(6))}`);

const closure: (kind: int32) => Pair = (kind: int32): Pair => makePair(kind);
console.log(`closure ${pairCode(closure(2))}`);
