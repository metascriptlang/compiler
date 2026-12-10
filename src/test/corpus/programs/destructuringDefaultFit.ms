// @stdout: array 7 2 7 2.5
// @stdout: object 1 2 1 2.5
// @stdout: iterator 7 2 7 9
// @stdout: tuple 7 2
// @stdout: param 3 5
// note: a destructuring default fits its element as a parameter default does: a number default into an int32 element is written with its cast, and an int32 default into a number element widens, so the cast and the widening print the same on every backend.

function boom(): number { return 2.5; }
const three: int32 = 3;

const xs: int32[] = [7];
const [a, b = boom() as int32] = xs;
const ns: number[] = [7];
const [c, d = boom()] = ns;
console.log("array", a, b, c, d);

const o: { x: int32, y?: int32 } = { x: 1 };
const { x, y = boom() as int32 } = o;
const on: { x: number, y?: number } = { x: 1 };
const { x: x2, y: y2 = boom() } = on;
console.log("object", x, y, x2, y2);

function* g(): Generator<int32> { yield 7; }
function* gn(): Generator<number> { yield 7; }
const [e, f = boom() as int32] = g();
const [h, i = 9] = gn();
console.log("iterator", e, f, h, i);

const t: [int32, int32 | null] = [7, null];
const [j, k = boom() as int32] = t;
console.log("tuple", j, k);

function take([p, q = three]: number[]): number { return p + q; }
function takeCast({ p, q = boom() as int32 }: { p: int32, q?: int32 }): int32 { return p + q; }
console.log("param", take([0]), takeCast({ p: 3 }));
