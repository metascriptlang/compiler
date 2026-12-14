// Parity program — a Map of a scalar key and a scalar value that inserts past its first capacity, overwrites, deletes and reinserts
// agrees with a model of parallel arrays for every key class (int, unsigned, float32, number, boolean) and value class, and a NaN key,
// 0.0 and -0.0 are one entry each. The Raiser serves each set, get and has of such a Map as one kernel call at the call site.
// @stdout: churn number/int32 bad=0
// @stdout: churn int32/number bad=0
// @stdout: churn uint8/boolean bad=0
// @stdout: churn float32/number bad=0
// @stdout: churn boolean/int32 bad=0
// @stdout: churn number/boolean bad=0
// @stdout: special nan=2 zero=5 size=2 missing=none
// @exit: 0

function churn<K, V>(n: int32, mk: (i: int32) => K, mv: (i: int32) => V): int32 {
	const m = new Map<K, V>();
	const keys: K[] = [];
	const vals: V[] = [];
	const live: boolean[] = [];
	let bad: int32 = 0;
	for (let i = 0; i < n; i += 1) { keys.push(mk(i)); vals.push(mv(i)); live.push(true); m.set(keys[i], vals[i]); }
	if (m.size != n) bad += 1;
	for (let i = 0; i < n; i += 3) { vals[i] = mv(i + 1); m.set(keys[i], vals[i]); }
	if (m.size != n) bad += 1;
	let alive: int32 = n;
	for (let i = 0; i < n; i += 2) { if (m.delete(keys[i])) alive -= 1; live[i] = false; }
	for (let i = 0; i < n; i += 4) { vals[i] = mv(i + 2); m.set(keys[i], vals[i]); if (!live[i]) alive += 1; live[i] = true; }
	if (m.size != alive) bad += 1;
	for (let i = 0; i < n; i += 1) {
		const got = m.get(keys[i]);
		if (m.has(keys[i]) != live[i]) bad += 1;
		if (live[i]) { if (got === null || got != vals[i]) bad += 1; }
		else if (got !== null) bad += 1;
	}
	return bad;
}

console.log(`churn number/int32 bad=${churn<number, int32>(700, (i: int32): number => i * 7919 - 100, (i: int32): int32 => i * 3)}`);
console.log(`churn int32/number bad=${churn<int32, number>(300, (i: int32): int32 => -i * 17, (i: int32): number => i * 0.5)}`);
console.log(`churn uint8/boolean bad=${churn<uint8, boolean>(200, (i: int32): uint8 => i as uint8, (i: int32): boolean => i % 2 == 0)}`);
console.log(`churn float32/number bad=${churn<float32, number>(260, (i: int32): float32 => i * 0.25 as float32, (i: int32): number => i + 0.125)}`);
console.log(`churn boolean/int32 bad=${churn<boolean, int32>(2, (i: int32): boolean => i == 0, (i: int32): int32 => i + 7)}`);
console.log(`churn number/boolean bad=${churn<number, boolean>(500, (i: int32): number => i * 0.5 - 40.0, (i: int32): boolean => i % 3 == 0)}`);

const zero: number = 0.0;
const nan = zero / zero;
const s = new Map<number, int32>();
s.set(nan, 1);
s.set(0.0, 3);
s.set(-0.0, 5);
s.set(nan, 2);
s.set(1.5, 9);
s.delete(1.5);
console.log(`special nan=${s.get(nan) ?? -1} zero=${s.get(0.0) ?? -1} size=${s.size} missing=${s.get(1.5) == null ? "none" : "some"}`);
