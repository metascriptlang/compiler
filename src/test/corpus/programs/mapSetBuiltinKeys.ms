// Parity program — Map<int64, int64>, Set<int64> and Map<float64, int64>, the instances whose probe and hash the Raiser
// runs natively: set, overwrite, get of a missing key, delete, clear, size, iteration order after delete-then-set,
// two maps side by side, a zero and negative zero as one key, NaN as one key, and a map dropped after a rehash.
// @stdout: size=3 a=10 b=21 miss=-1
// @stdout: order=2,1,3 deleted=true again=false size=2
// @stdout: other=5 first=-1 cleared=0 afterClear=-1
// @stdout: grown=2000 g0=0 g1999=3998 evens=1000 dropped
// @stdout: set=3 has2=false has9=false order=3,1,4 neg=true big=true
// @stdout: float zero=7 nan=1 half=7 neg0=7
// @stdout: narrow a=b c=c miss=- flags=2,1 chars=2
// @exit: 0

function order(m: Map<int64, int64>): string {
	const out: string[] = [];
	for (const k of m.keys()) out.push(k.toString());
	return out.join(",");
}

function main(): void {
	const m = new Map<int64, int64>();
	m.set(1, 10);
	m.set(2, 20);
	m.set(3, 30);
	m.set(2, 21);
	console.log(`size=${m.size} a=${m.get(1) ?? -1} b=${m.get(2) ?? -1} miss=${m.get(99) ?? -1}`);
	m.delete(2);
	m.set(2, 22);
	m.delete(2);
	m.set(2, 23);
	m.delete(1);
	m.set(1, 11);
	m.delete(1);
	m.delete(3);
	m.set(1, 1);
	m.set(3, 3);
	m.set(2, 2);
	console.log(`order=${order(m)} deleted=${m.delete(2)} again=${m.delete(2)} size=${m.size}`);
	const other = new Map<int64, int64>();
	other.set(7, 5);
	other.set(-1, -1);
	console.log(`other=${other.get(7) ?? -1} first=${other.get(-1) ?? 0} cleared=${(() => { m.clear(); return m.size; })()} afterClear=${m.get(1) ?? -1}`);
	const big = new Map<int64, int64>();
	for (let i: int64 = 0; i < 2000; i += 1) big.set(i, i * 2);
	let evens = 0;
	for (let i: int64 = 0; i < 2000; i += 2) { if (big.delete(i)) evens += 1; }
	for (let i: int64 = 0; i < 2000; i += 2) big.set(i, i * 2);
	console.log(`grown=${big.size} g0=${big.get(0) ?? -1} g1999=${big.get(1999) ?? -1} evens=${evens} dropped`);

	const s = new Set<int64>();
	s.add(3);
	s.add(1);
	s.add(2);
	s.add(1);
	s.add(4);
	s.delete(2);
	const items: string[] = [];
	for (const k of s) items.push(k.toString());
	s.add(-9223372036854775807 - 1);
	s.add(9223372036854775807);
	console.log(`set=${items.length} has2=${s.has(2)} has9=${s.has(9)} order=${items.join(",")} neg=${s.has(-9223372036854775807 - 1)} big=${s.has(9223372036854775807)}`);

	const f = new Map<float64, int64>();
	const zero: float64 = 0.0;
	f.set(zero, 1);
	f.set(-zero, 1);
	f.set(zero / zero, 1);
	f.set(zero / zero, 1);
	f.set(0.5, 7);
	f.set(-0.0, 7);
	console.log(`float zero=${f.get(0.0) ?? 0} nan=${f.get(zero / zero) ?? 0} half=${f.get(0.5) ?? 0} neg0=${f.get(-0.0) ?? 0}`);
	const names = new Map<int32, string>();
	names.set(1, "a");
	names.set(1, "b");
	names.set(-5, "c");
	const flags = new Map<boolean, int64>();
	flags.set(true, 1);
	flags.set(false, 2);
	flags.set(true, 1);
	const chars = new Set<char>();
	chars.add(65 as char);
	chars.add(66 as char);
	chars.add(65 as char);
	console.log(`narrow a=${names.get(1) ?? "-"} c=${names.get(-5) ?? "-"} miss=${names.get(2) ?? "-"} flags=${flags.get(false) ?? 0},${flags.get(true) ?? 0} chars=${chars.size}`);
}
main();
