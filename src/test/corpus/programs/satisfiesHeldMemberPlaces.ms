// @stdout: 18 9
// @stdout: 14
// @stdout: 7
// @stdout: 4
// @stdout: 3 9
// @stdout: 18
// @stdout: 20
// @stdout: 10
// note: a member `{…} satisfies T` keeps is a place as well as a value: a field read through a receiver typed as a union of two objects, a read after a branch that narrowed it, and a plain object's read after its own narrowing all print the value, and an `out` or `ref` argument of a kept member writes into the field (the last three lines; TypeScript has no `out` or `ref`, so those are the C result, the same on every lane). The first five lines are accepted by tsc 5.9.2 and printed by node.
type T = { v: string | number };
interface A { v: string | number; a: number }
interface B { v: string | number; b: number }
function pick(): boolean { return true; }

const it = { v: 7 } satisfies T;
const plain: T = { v: "s" };
const j = pick() ? it : plain;
j.v = 9;
console.log(it.v * 2, j.v);

const x: A = { v: 7, a: 1 };
const y: B = { v: "p", b: 2 };
const k = pick() ? x : y;
if (typeof k.v == "number") {
	console.log(k.v * 2);
}
console.log(k.v);

const m: T = { v: 3 };
if (typeof m.v == "number") {
	console.log(m.v + 1);
}
console.log(m.v, `${it.v}`);

function setN(out x: number): void { x = 9; }
function setR(ref x: number): void { x = x + 1; }
const held = { v: 7 } satisfies T;
setN(held.v);
console.log(held.v * 2);
setR(held.v);
console.log(held.v * 2);
type W = { t: T };
const w = { t: { v: 3 } } satisfies W;
function setFive(out x: number): void { x = 5; }
setFive(w.t.v);
console.log(w.t.v * 2);
