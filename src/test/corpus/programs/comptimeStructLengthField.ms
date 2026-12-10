// @stdout: 2 3 5 4 2 3 5 4
// note: a @comptime block runs a routine that builds, passes and reads a struct of scalars whose field is named `length` (alone, beside another field, and nested), and folds to what the same calls give at run time; compiling such a routine for the compile-time VM threw 'value has no packed block shape'.
struct Run { length: uint64; }
struct Window { start: uint64; length: uint64; }
struct Outer { inner: Run; extra: uint64; }

function built(): int32 { const r: Run = { length: 2 }; return r.length as int32; }
function passed(r: Run): int32 { return r.length as int32; }
function beside(): int32 { const w: Window = { start: 2, length: 3 }; return (w.start + w.length) as int32; }
function nested(): int32 { const o: Outer = { inner: { length: 3 }, extra: 1 }; return (o.inner.length + o.extra) as int32; }

const BUILT: int32 = @comptime { built() };
const PASSED: int32 = @comptime { passed({ length: 3 }) };
const BESIDE: int32 = @comptime { beside() };
const NESTED: int32 = @comptime { nested() };

console.log(`${BUILT} ${PASSED} ${BESIDE} ${NESTED} ${built()} ${passed({ length: 3 })} ${beside()} ${nested()}`);
