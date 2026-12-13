// @stdout: 3 13 0 3 5
// @stdout: Infinity Infinity Infinity NaN NaN
// @stdout: Infinity Infinity 0 0
// @stdout: true true true true
// @stdout: 7 0 3 3 5
function spread(xs: float64[]): float64 {
	return Math.hypot(...xs);
}

function combine(f: (x: number, y: number) => number, x: number, y: number): number {
	return f(x, y);
}

const none: float64[] = [];
console.log(Math.hypot(1.0, 2.0, 2.0), Math.hypot(3, 4, 12), Math.hypot(), Math.hypot(-3), Math.hypot(3, 4));
console.log(Math.hypot(NaN, Infinity, 1), Math.hypot(1, -Infinity, NaN), Math.hypot(Infinity), Math.hypot(1, NaN, 2), Math.hypot(NaN));
console.log(1 / Math.hypot(-0.0, -0.0, 0.0), 1 / Math.hypot(-0.0), Math.hypot(0, 0, 0), spread(none));
const big = Math.hypot(1e200, 1e200, 1e200) / 1e200;
const tiny = Math.hypot(1e-200, 1e-200, 1e-200) / 1e-200;
console.log(big > 1.732 && big < 1.7321, tiny > 1.732 && tiny < 1.7321, Math.hypot(1e300, 1e300, 0) < Infinity, Math.hypot(5e-324, 5e-324, 5e-324) > 0);
console.log(spread([2, 3, 6]), spread([-0.0]), Math.hypot(1, ...[2, 2]), Math.hypot(...[-2, -1, 2]), combine(Math.hypot, 3, 4));
