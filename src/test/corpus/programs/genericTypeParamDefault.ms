// @stdout: x
// @stdout: 3
// @stdout: 3
// @stdout: 0
// @stdout: 2 s
// @stdout: 2 7
// @stdout: 0 0 0
// @stdout: hi
// A type parameter left out takes its default; a default may name a parameter before it.
type Pair<T, E = string> = { a: T; b: E };
interface Holder<T = int32> { value: T; }
class Box<T = int32> {
	value: T;
	constructor(value: T) { this.value = value; }
}
type Chain<T, U = T[]> = { head: T; rest: U };
function make<T = int32>(): T[] { return []; }
function emptyOf<T, U = T[]>(first: T): U[] { return []; }

const p: Pair<int32> = { a: 1, b: "x" };
console.log(p.b);
const h: Holder = { value: 3 };
console.log(h.value);
const b: Box = new Box(3);
console.log(b.value);
const a = make();
console.log(a.length);

const c: Chain<int32> = { head: 1, rest: [2, 3] };
const s: Box<string> = new Box<string>("s");
console.log(c.rest.length, s.value);

const over: Pair<int32, int32> = { a: 2, b: 7 };
console.log(over.a, over.b);

console.log(emptyOf(1).length, emptyOf<int32>(1).length, emptyOf<int32, string>(1).length);
const named: Box<string> = new Box("hi");
console.log(named.value);
