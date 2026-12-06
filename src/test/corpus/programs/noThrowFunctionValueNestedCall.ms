// A call through a NoThrow<F> value whose argument is itself a call.
//
// @stdout: 55

type Step = NoThrow<CFunction<(n: int32) => int32>>;
function inc(n: int32): int32 { return n + 1; }
function twice(n: int32): int32 { return n * 2; }

const local: Step = inc;
const cast = twice as Step;
console.log(`${local(cast(27))}`);
