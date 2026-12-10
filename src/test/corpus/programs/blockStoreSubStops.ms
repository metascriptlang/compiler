// @exit: 1
// @stdout: 4096 -2147483648 2147483640 -7
// @stdout: over- or underflow
// @xfail(danger): --danger drops the overflow check on C, so the difference wraps instead of stopping
// @skip-js: JS numbers do not overflow at 2^31, so the difference is exact there
// note: a mapped toArray `x - 7` stores through sticky blocks of 1024 in 32-bit lanes, keeps the exact values at both
// ends of the range, then stops where one element drops below MIN + 7 inside a block whose other elements all fit.

function lowered(xs: int32[]): int32[] {
	return xs.values().map((x) => x - 7).toArray();
}

const xs: int32[] = [];
for (let i: int32 = 0; i < 4096; i++) xs.push(i % 7);
xs[5] = -2147483641;
xs[1500] = 2147483647;
const a = lowered(xs);
console.log(a.length, a[5], a[1500], a[4095]);
xs[3000] = -2147483648;
const b = lowered(xs);
console.log("unreachable", b.length);
