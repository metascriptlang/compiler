// @stdout: 3 5 -1 n t f
// @stdout: 4 null 7 -5 10
// @stdout: 8 9 hit

function pick(a: number | null, b: number | null): number {
	if (a == null) return b ?? -1;
	return a + (b ?? 0);
}

function widen(x: number): number | null {
	return x > 0 ? x : null;
}

function bump(x: int32 | null): int32 | null {
	if (x == null) return null;
	return x + 1;
}

function label(b: boolean | null): string {
	if (b == null) return "n";
	return b ? "t" : "f";
}

function guarded(a: number | null): number {
	try {
		if (a == null) throw new Error("none");
		return a + 1;
	} catch (e) {
		return -5;
	}
}

function summed(n: int32): int32 {
	let cur: int32 | null = n;
	let sum: int32 = 0;
	while (cur != null) {
		sum += cur;
		cur = cur > 1 ? cur - 1 : null;
	}
	return sum;
}

function counter(): () => number {
	let c: number | null = 8;
	return (): number => c ?? 0;
}

function firstHit(xs: number[], limit: number): string {
	let best: number | null = null;
	for (const v of xs) if (best == null || v > best) best = v;
	return best != null && best > limit ? "hit" : "miss";
}

console.log(`${pick(null, 3)} ${pick(2, 3)} ${pick(null, null)} ${label(null)} ${label(true)} ${label(false)}`);
console.log(`${bump(3)} ${bump(null)} ${guarded(null) == -5 ? 7 : 0} ${guarded(null)} ${summed(4)}`);
console.log(`${counter()()} ${widen(9)} ${firstHit([1, 5, 2], 3)}`);
