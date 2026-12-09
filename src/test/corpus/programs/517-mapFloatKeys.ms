// Parity program — a float key compares by SameValueZero, as a TypeScript Map does: a lookup of
// NaN finds the NaN entry, and a second insert of NaN overwrites it. 0 and -0 stay one key. A NaN
// field inside a struct key still compares by `==` and never matches. Covers Map, HashMap, Set
// and HashSet, float32, an alias of number, a Map literal, a key reached through a generic.
//
// @stdout: map=true,3,3,true,4,5 keys=1.5,0 each=0 hashmap=true,1 set=true,2,true,true,1 hashset=true,1 float32=true,1 alias=true,1 literal=true,1 generic=1,1 struct=false,2 cleared=0,true
// @exit: 0

type Meters = number;

struct Reading { at: number; }

function render(ks: number[]): string {
	let out = "";
	for (const k of ks) {
		let part = k.toString();
		if (k != k) {
			part = "NaN";
		} else if (k == 0) {
			part = "0";
		}
		out = out == "" ? part : out + "," + part;
	}
	return out;
}

function sum(vs: int32[]): int32 {
	let total: int32 = 0;
	for (const v of vs) total = total + v;
	return total;
}

function sizeAfterTwice<K>(k: K): number {
	const m = new Map<K, int32>();
	m.set(k, 1);
	m.set(k, 2);
	return m.size;
}

function main(): void {
	const nan = Number.NaN;

	const m = new Map<number, int32>();
	m.set(1.5, 1);
	m.set(nan, 2);
	m.set(nan, 3);
	m.set(-0.0, 4);
	const found = `${m.has(nan)},${m.get(nan) ?? -1},${m.size},${m.delete(nan)},${m.get(0.0) ?? -1},${sum(m.values().toArray())}`;
	let nanVisits: int32 = 0;
	m.forEach((v: int32, k: number) => {
		if (k != k) nanVisits = nanVisits + 1;
	});

	const hm = new HashMap<number, int32>();
	hm.set(nan, 1);
	hm.set(nan, 2);

	const s = new Set<number>();
	s.add(nan);
	s.add(nan);
	s.add(-0.0);
	let setNaNs: int32 = 0;
	for (const v of s.toItems()) {
		if (v != v) setNaNs = setNaNs + 1;
	}

	const hs = new HashSet<number>();
	hs.add(nan);
	hs.add(nan);

	const f32 = new Map<float32, int32>();
	f32.set(nan as float32, 1);
	f32.set(nan as float32, 2);

	const meters = new Set<Meters>();
	meters.add(nan);
	meters.add(nan);

	const literal: Map<number, int32> = {};
	literal.set(nan, 1);
	literal.set(nan, 2);

	const readings = new Map<Reading, int32>();
	readings.set({ at: nan }, 1);
	readings.set({ at: nan }, 2);

	console.log(`map=${found} keys=${render(m.keys().toArray())} each=${nanVisits} hashmap=${hm.has(nan)},${hm.size} set=${s.has(nan)},${s.size},${s.delete(nan)},${s.has(0.0)},${setNaNs} hashset=${hs.has(nan)},${hs.size} float32=${f32.has(nan as float32)},${f32.size} alias=${meters.has(nan)},${meters.size} literal=${literal.has(nan)},${literal.size} generic=${sizeAfterTwice(nan)},${sizeAfterTwice(1.5)} struct=${readings.has({ at: nan })},${readings.size} cleared=${clearedSize(m)}`);
}

function clearedSize(m: Map<number, int32>): string {
	m.clear();
	const empty = m.size;
	m.set(2.5, 1);
	return `${empty},${m.has(2.5)}`;
}

main();
