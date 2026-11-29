// Parity program — Maps and Sets of every scalar width, sign and float kind (NaN and -0 keys included) whose get, has and set of an
// existing key the Raiser runs as one native call: overwrite and insert interleaved, the guard flag clear after every set,
// a value read back through an overwritten entry, a missing key between hits, and iteration order unchanged by an overwrite.
// @stdout: ints sum=806 size=4 order=1,2,3,4 writing=false
// @stdout: floats half=true quarter=false missing=none size=3
// @stdout: mixed a=-2.25 over=9.5 size=2
// @stdout: set has1=true has9=false size=2
// @stdout: narrow neg=-301 pos=1 size=2
// @stdout: wide big=255 zero=2 has=true size=2
// @stdout: float32 a=0.75 z=2 size=2
// @stdout: nan v=2 size=1
// @stdout: uint32 has=true missing=false size=1
// @exit: 0
// @skip-js: C-only by design, not a backend gap: the `writing` flag is the C and Raiser map's guard state; js binds Map to the native global, which has no such field.

import { Map, Set } from "std/core/struct";

function main(): void {
	const m = new Map<int64, int64>();
	let writingSeen = false;
	for (let i: int64 = 1; i <= 4; i += 1) {
		m.set(i, i * 10);
		m.set(i, i * 100);
		if (m.writing) writingSeen = true;
	}
	m.set(2, 6);
	const order: string[] = [];
	for (const k of m.keys()) order.push(k.toString());
	console.log(`ints sum=${(m.get(1) ?? 0) + (m.get(2) ?? 0) + (m.get(3) ?? 0) + (m.get(4) ?? 0)} size=${m.size} order=${order.join(",")} writing=${writingSeen}`);
	const f = new Map<float64, boolean>();
	f.set(0.5, false);
	f.set(0.25, false);
	f.set(0.5, true);
	f.set(-0.0, true);
	console.log(`floats half=${f.get(0.5) ?? false} quarter=${f.get(0.25) ?? true} missing=${f.get(9.0) == null ? "none" : "some"} size=${f.size}`);
	const x = new Map<int32, float64>();
	x.set(1, 1.5);
	x.set(-2, -2.25);
	x.set(-2, -2.25);
	x.set(1, 9.5);
	console.log(`mixed a=${x.get(-2) ?? 0.0} over=${x.get(1) ?? 0.0} size=${x.size}`);
	const s = new Set<int64>();
	s.add(1);
	s.add(1);
	s.add(2);
	console.log(`set has1=${s.has(1)} has9=${s.has(9)} size=${s.size}`);
	const n = new Map<int8, int16>();
	n.set(-5, -300);
	n.set(7, 1);
	n.set(-5, -301);
	console.log(`narrow neg=${n.get(-5) ?? 0} pos=${n.get(7) ?? 0} size=${n.size}`);
	const big = ~(0 as uint64);
	const w = new Map<uint64, uint8>();
	w.set(big, 1);
	w.set(0, 2);
	w.set(big, 255);
	console.log(`wide big=${w.get(big) ?? 0} zero=${w.get(0) ?? 0} has=${w.has(big)} size=${w.size}`);
	const g = new Map<float32, float32>();
	g.set(1.5, 0.25);
	g.set(0.0, 1.0);
	g.set(1.5, 0.75);
	g.set(-0.0, 2.0);
	console.log(`float32 a=${g.get(1.5) ?? 0} z=${g.get(-0.0) ?? 0} size=${g.size}`);
	const zero: float64 = 0.0;
	const nan = zero / zero;
	const q = new Map<float64, int64>();
	q.set(nan, 1);
	q.set(nan, 2);
	console.log(`nan v=${q.get(nan) ?? 0} size=${q.size}`);
	const u = new Set<uint32>();
	u.add(4000000000);
	u.add(4000000000);
	console.log(`uint32 has=${u.has(4000000000)} missing=${u.has(4000000001)} size=${u.size}`);
}
main();
