// @stdout: 4:0,s1,2,s3,
// @stdout: 0,s1,2,s3,
// @stdout: p0:0,s1,p2:2,s3,
// note: the `value` of an `IteratorResult` over a union with a string keeps its string when `r = it.next()` replaces the result: drained at top level, in a generic `drain<T>`, and for a union of a struct and a string.

function* gen(n: int32): Iterator<int32 | string> {
	for (let i: int32 = 0; i < n; i++) { if (i % 2 == 0) { yield i; } else { yield "s" + String(i); } }
}
function drain<T>(it: Iterator<T>): T[] {
	const out: T[] = [];
	let r = it.next();
	while (!r.done) { out.push(r.value); r = it.next(); }
	return out;
}
struct Pt { x: int32; label: string; }
function* gen2(n: int32): Iterator<Pt | string> {
	for (let i: int32 = 0; i < n; i++) { if (i % 2 == 0) { yield { x: i, label: "p" + String(i) }; } else { yield "s" + String(i); } }
}
const it = gen(4);
const out: (int32 | string)[] = [];
let r = it.next();
while (!r.done) { out.push(r.value); r = it.next(); }
let s = String(out.length) + ":";
for (const x of out) { s = s + String(x) + ","; }
console.log(s);
let s2 = "";
for (const x of drain(gen(4))) { s2 = s2 + String(x) + ","; }
console.log(s2);
let s3 = "";
for (const x of drain(gen2(4))) { s3 += typeof x === "string" ? x + "," : x.label + ":" + String(x.x) + ","; }
console.log(s3);
