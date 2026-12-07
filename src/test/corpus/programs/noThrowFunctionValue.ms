// A NoThrow<F> value holds a function that raises nothing and is called like F, through a
// field, a parameter, a local, a cast and a closure type, on every backend.
//
// @stdout: 55 110 55 54 33

type Step = NoThrow<CFunction<(n: int32) => int32>>;
struct Counter { step: Step; total: int32; }

function inc(n: int32): int32 { return n + 1; }
function twice(n: int32): int32 { return n * 2; }
function viaParam(f: Step, n: int32): int32 { return f(n); }

let counter: Counter = { step: inc, total: 0 };
for (let i = 1; i <= 10; i += 1) counter.total += counter.step(i) - 1;
const doubled: Step = twice;
let sum = 0;
for (let i = 1; i <= 10; i += 1) sum += viaParam(doubled, i);
const local: Step = inc;
const cast = twice as Step;
const quiet: NoThrow<(n: int32) => int32> = (n: int32): int32 => n * 3;
console.log(`${counter.total} ${sum} ${viaParam(local, 54)} ${cast(27)} ${quiet(11)}`);
