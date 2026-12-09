// @stdout: 7 9 | 8 | 7 1 | 12 12 | 0
// note: a ref of a scalar part of a struct held by its address (a ref parameter, a nested part of one, the `this` of an Atomic method reached from a class field, a local and a ref parameter) writes the struct itself at the part's offset and width, as C's `&p->x` does, and leaves no copy behind
import { Atomic } from "std/atomic";

struct Pt { x: int32; y: uint8; }
struct Pair { a: Pt; n: int64; }
class Hits { before: int32 = 1; n: Atomic<int32> = Atomic.create<int32>(0); }

function bump(ref v: int32): void { v += 5; }
function bumpByte(ref v: uint8): void { v = (v + 8) as uint8; }
function viaRef(ref p: Pt): void { bump(p.x); bumpByte(p.y); }
function nested(ref q: Pair): void { bump(q.a.x); }
function addTo(ref a: Atomic<int32>, k: int32): int32 {
	a.fetchAdd(k);
	return a.load();
}
function wrapByte(ref a: Atomic<uint8>): uint8 {
	a.fetchAdd(255 as uint8);
	return a.load();
}

function main(): void {
	let p: Pt = { x: 2, y: 1 };
	viaRef(p);
	let pair: Pair = { a: { x: 3, y: 0 }, n: 4 };
	nested(pair);
	const h = new Hits();
	h.n.fetchAdd(3 as int32);
	h.n.fetchAdd(4 as int32);
	let a = Atomic.create<int32>(10);
	const added = addTo(a, 2 as int32);
	let b = Atomic.create<uint8>(1);
	console.log(`${p.x} ${p.y}`, "|", `${pair.a.x}`, "|", `${h.n.load()} ${h.before}`, "|", `${added} ${a.load()}`, "|", `${wrapByte(b)}`);
}
main();
