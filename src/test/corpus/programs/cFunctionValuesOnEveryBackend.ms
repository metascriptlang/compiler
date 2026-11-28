// A CFunction<F> value written in `.ms` behaves as F on every backend: a binding, a parameter,
// an array element, a generic instance and a struct field typed `CFunction<F> | null` hold a
// module-level function and call it; the field compares with null, takes null back and falls
// back through `??`; a CFunction flows into a closure-typed parameter.
//
// @stdout: 10 6 5 6 10|4 true 8|true 10

type Unary = CFunction<(n: int32) => int32>;
struct Box { f: Unary | null; k: int32; }

function twice(n: int32): int32 { return n * 2; }
function inc(n: int32): int32 { return n + 1; }
function same<T>(x: T): T { return x; }
function viaParam(f: Unary, n: int32): int32 { return f(n); }
function viaClosure(f: (n: int32) => int32, n: int32): int32 { return f(n); }

const bound: Unary = twice;
const table: Unary[] = [twice, inc];
const generic: Unary = same;
let box: Box = { f: inc, k: 3 };
const before = box.f !== null ? box.f(box.k) : -1;
box.f = null;
const after = box.f === null;
const fallback: Unary = box.f ?? twice;
let maybe: Unary | null = null;
const empty = maybe === null;
maybe = inc;
const filled = maybe !== null ? maybe(9) : -1;
console.log(`${bound(5)} ${table[1](5)} ${generic(5)} ${viaParam(inc, 5)} ${viaClosure(bound, 5)}|${before} ${after} ${fallback(4)}|${empty} ${filled}`);
