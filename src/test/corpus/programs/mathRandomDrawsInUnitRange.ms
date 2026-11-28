// `Math.random()` returns a float64 in [0, 1) on every backend, and two draws differ: called
// directly, and called inside a function that turns the draw into a retry's jitter.
//
// @stdout: plain true true true|scaled true|jitter true true true
// @exit: 0

function inUnit(x: number): boolean {
	return x >= 0 && x < 1;
}

function retryDelay(attempt: number, jitter: number): number {
	return Math.min(30000, 250 * Math.pow(2, attempt)) * (0.5 + jitter / 2);
}

function jitteredDelay(attempt: number): number {
	return retryDelay(attempt, Math.random());
}

function allInUnit(count: int32): boolean {
	for (let i = 0; i < count; i++) {
		if (!inUnit(Math.random())) return false;
	}
	return true;
}

function allDelaysInWindow(count: int32): boolean {
	for (let i = 0; i < count; i++) {
		const d = jitteredDelay(3);
		if (d < 1000 || d > 2000) return false;
	}
	return true;
}

const a = Math.random();
const b = Math.random();
const first = jitteredDelay(3);
const second = jitteredDelay(3);

console.log([
	`plain ${inUnit(a) && inUnit(b)} ${a != b} ${allInUnit(10000)}`,
	`scaled ${Math.floor(Math.random() * 10) >= 0}`,
	`jitter ${first >= 1000 && first <= 2000} ${first != second} ${allDelaysInWindow(10000)}`,
].join("|"));
