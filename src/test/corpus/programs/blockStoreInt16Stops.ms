// @exit: 1
// @stdout: 4096 32767 -32468 -4
// @stdout: over- or underflow
// @xfail(danger): --danger drops the overflow check on C, so the sum wraps instead of stopping
// @skip-js: JS numbers do not overflow at 2^15, so the sum is exact there
// note: a mapped toArray `x + 300` over int16 stores through sticky blocks of 1024, keeps the exact values at both
// ends of the range, then stops where one element passes MAX - 300 inside a block whose other elements all fit.

function raised(xs: int16[]): int16[] {
	return xs.values().map((x) => x + 300).toArray();
}

const xs: int16[] = [];
for (let i: int16 = 0; i < 4096; i++) xs.push((i % 7) - 304);
xs[5] = 32467;
xs[1500] = -32768;
const a = raised(xs);
console.log(a.length, a[5], a[1500], a[4095]);
xs[3000] = 32468;
const b = raised(xs);
console.log("unreachable", b.length);
