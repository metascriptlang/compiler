// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: deep 1000 acc 8 | wide 1 2 3 4 5 6 7 8 | unwound 1000 acc 11
// @stdout: destroyed 400
// @stdout: through a function value 400 then 10 acc 14
let destroyed = 0;
class Probe { n: int32 = 0; }
function onDestroy(this p: Probe): void { destroyed += 1; }

struct Counter { n: int32; }

function bump(p: Ptr<Counter>, k: int32): void {
	p[].n = p[].n + k;
}

function descend(n: int32, p: Ptr<Counter>): int32 {
	if (n == 0) {
		bump(p, 3);
		return 0;
	}
	const a = n * 2;
	const b = a + 1;
	const below = descend(n - 1, p);
	return below + 1 + (b - b);
}

function wideFrame(seed: int32): int32 {
	const a0 = seed; const a1 = a0 + 1; const a2 = a1 + 1; const a3 = a2 + 1; const a4 = a3 + 1; const a5 = a4 + 1; const a6 = a5 + 1; const a7 = a6 + 1;
	if (seed < 0) return a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7;
	return a7 - 6;
}

let acc: Counter = { n: 5 };
const pointer = acc as Ptr<Counter>;
const depth = descend(1000, pointer);
const afterFirst = pointer[].n;
const again = descend(1000, pointer);
const wide = [0, 1, 2, 3, 4, 5, 6, 7].map((i: int32): int32 => wideFrame(i)).join(" ");
console.log(`deep ${depth} acc ${afterFirst} | wide ${wide} | unwound ${again} acc ${pointer[].n}`);

function dropAtDepth(n: int32): int32 {
	if (n == 0) return 0;
	const probe = new Probe();
	probe.n = n;
	return dropAtDepth(n - 1) + probe.n - n + 1;
}

dropAtDepth(400);
console.log(`destroyed ${destroyed}`);

function viaStep(n: int32, step: (k: int32) => int32): int32 {
	if (n == 0) return 0;
	const a = n * 3;
	return step(n - 1) + 1 + (a - a);
}

function stepDown(k: int32): int32 {
	return viaStep(k, stepDown);
}

const throughValue = stepDown(400);
const afterValue = descend(10, pointer);
console.log(`through a function value ${throughValue} then ${afterValue} acc ${pointer[].n}`);
