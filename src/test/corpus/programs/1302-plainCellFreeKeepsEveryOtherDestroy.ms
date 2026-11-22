// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: plain 3000 sum 4498500
// @stdout: hook 2000 destroyed 2000
// @stdout: ref 2000 inner destroyed 2000
// @stdout: cycle 1000 collected 1000
// @stdout: edge 1000 reads 1000
// note: dropping the last reference to a class of only numeric slots frees its cell directly; a class with a destroy hook, one holding a reference whose class has a hook, a cycle member, and a plain class an Unowned edge points at still run the full release. Each is allocated and dropped in a loop with its count printed.

import { collectCycles } from "std/runtime";
class Plain { x: int32; y: int32; constructor(x: int32, y: int32) { this.x = x; this.y = y; } }

let hookDestroyed: int32 = 0;
class Hooked { n: int32; constructor(n: int32) { this.n = n; } }
function onDestroy(this h: Hooked): void { hookDestroyed += 1; }

class Outer { inner: Hooked; constructor(n: int32) { this.inner = new Hooked(n); } }

let cycleDestroyed: int32 = 0;
class Ring { n: int32; next: Ring | null = null; constructor(n: int32) { this.n = n; } }
function onDestroy(this r: Ring): void { cycleDestroyed += 1; }

class Target { v: int32; constructor(v: int32) { this.v = v; } }
class Edge { up: Unowned<Target>; constructor(t: Target) { this.up = t; } }

let sum: int32 = 0;
for (let i: int32 = 0; i < 3000; i += 1) {
	const p = new Plain(i, i);
	sum += p.x + p.y - i;
}
console.log(`plain 3000 sum ${sum}`);

const before = hookDestroyed;
for (let i: int32 = 0; i < 2000; i += 1) {
	const h = new Hooked(i);
	sum += h.n - h.n;
}
console.log(`hook 2000 destroyed ${hookDestroyed - before}`);

const beforeInner = hookDestroyed;
for (let i: int32 = 0; i < 2000; i += 1) {
	const o = new Outer(i);
	sum += o.inner.n - o.inner.n;
}
console.log(`ref 2000 inner destroyed ${hookDestroyed - beforeInner}`);

for (let i: int32 = 0; i < 1000; i += 1) {
	const a = new Ring(i);
	const b = new Ring(i);
	a.next = b;
	b.next = a;
}
collectCycles();
console.log(`cycle 1000 collected ${cycleDestroyed / 2}`);

let reads: int32 = 0;
for (let i: int32 = 0; i < 1000; i += 1) {
	const t = new Target(i);
	const e = new Edge(t);
	reads += e.up.v - i + 1;
}
console.log(`edge 1000 reads ${reads}`);
