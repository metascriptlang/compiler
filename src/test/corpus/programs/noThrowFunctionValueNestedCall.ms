// A call through a NoThrow<F> value whose argument is itself a call.
//
// @xfail(raiser): the Raiser stops at module init with "Move at instruction 12 of __init_78 copies R5 (W) to R4 (R) across register classes" for a call through a NoThrow value that takes a call as its argument (measured on m1m, 2026-12-06; the same call through CFunction<F> runs)
// @stdout: 55

type Step = NoThrow<CFunction<(n: int32) => int32>>;
function inc(n: int32): int32 { return n + 1; }
function twice(n: int32): int32 { return n * 2; }

const local: Step = inc;
const cast = twice as Step;
console.log(`${local(cast(27))}`);
