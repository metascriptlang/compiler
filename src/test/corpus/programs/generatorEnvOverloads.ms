// @stdout: 3,4|30,40|3,4|30,40|3,30,4,40|7,8|70,80|9,27|2|5|1
const out: string[] = [];

class A { v: int32; w: int32; constructor(v: int32, w: int32) { this.v = v; this.w = w; } }
class B { v: int8; w: int8; constructor(v: int8, w: int8) { this.v = v; this.w = w; } }

function* items(c: A): Iterator<int32> { yield c.v; yield c.w; }
function* items(c: B): Iterator<int32> { yield (c.v as int32); yield (c.w as int32); }

function* toItems(this c: A): Iterator<int32> { yield c.v; yield c.w; }
function* toItems(this c: B): Iterator<int32> { yield (c.v as int32); yield (c.w as int32); }

function* spread(c: A): Iterator<int32> {
	const k: int32 = c.v * 3;
	const j: int32 = c.w;
	yield c.v;
	yield k + j - j;
}
function* spread(c: B): Iterator<int32> { yield (c.v as int32); }

function f(a: int8): int32 {
	let l0: int32 = 5;
	return ((q: int8): int32 => l0)(a);
}
function f(a: float64): int32 {
	return ((q: int8): int32 => (a as int32))(1 as int8);
}

function forOf(it: Iterator<int32>): string {
	const parts: string[] = [];
	for (const x of it) parts.push(x.toString());
	return parts.join(",");
}
function drain(it: Iterator<int32>): string {
	const parts: string[] = [];
	for (let r = it.next(); !r.done; r = it.next()) parts.push(r.value.toString());
	return parts.join(",");
}

const parts: string[] = [];
for (const x of items(new A(3, 4))) parts.push(x.toString());
out.push(parts.join(","));
const partsB: string[] = [];
for (const x of items(new B(30, 40))) partsB.push(x.toString());
out.push(partsB.join(","));

out.push(drain(items(new A(3, 4))));
out.push(drain(items(new B(30, 40))));

const ia = items(new A(3, 4));
const ib = items(new B(30, 40));
const woven: string[] = [];
woven.push(ia.next().value.toString());
woven.push(ib.next().value.toString());
woven.push(ia.next().value.toString());
woven.push(ib.next().value.toString());
out.push(woven.join(","));

const extA: string[] = [];
for (const x of new A(7, 8).toItems()) extA.push(x.toString());
out.push(extA.join(","));
const extB: string[] = [];
for (const x of new B(70, 80).toItems()) extB.push(x.toString());
out.push(extB.join(","));

const sa: string[] = [];
for (const x of spread(new A(9, 1))) sa.push(x.toString());
const sb: string[] = [];
for (const x of spread(new B(2, 0))) sb.push(x.toString());
out.push(sa.join(","));
out.push(sb.join(","));
out.push(f(1 as int8).toString());
out.push(f(1.5).toString());
console.log(out.join("|"));
