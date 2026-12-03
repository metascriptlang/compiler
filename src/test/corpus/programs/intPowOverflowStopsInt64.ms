// @exit: 1
// @stdout: kept 4052555153018976267
// @stdout: over- or underflow
// @xfail(danger): --danger drops the overflow check on C, so the power wraps in C instead of stopping
// note: an int64 power that fits is kept and one past the type's bound stops with the overflow message on C and JS, as the checked multiply it is built from does.

function pow(a: int64, b: int64): int64 { return a ** b; }

console.log(`kept ${pow(3, 39)}`);
console.log(`unreachable ${pow(3, 41)}`);
