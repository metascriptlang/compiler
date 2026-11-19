// @stdout: box 1.5 1.5
// @stdout: x true
// @stdout: box
// @stdout: box
// @stdout: 2.5 s
// @stdout: a bag
// @stdout: true 1.5 1.5
// @stdout: bad bad
// note: `satisfies` and `as const satisfies` against an instance of a generic object type or generic union keep the literal members as they do against a plain object type, and the value reaches Readonly of the instance. Covered: a generic alias, a generic interface, the target written with the enclosing function's type parameter, a literal-union type argument, a generic discriminated union with `as const`.
type Box<T> = { value: T; tag: "box" | "bag" };
interface Pair<A, B> { first: A; second: B }
type Res<T> = { ok: true; value: T } | { ok: false; error: string };

function readN(b: Readonly<Box<number>>): number { return b.value; }
function show(r: Readonly<Res<number>>): string { return r.ok ? r.value.toString() : r.error; }

function wrap<T>(v: T): T {
	const b = { value: v, tag: "box" } satisfies Box<T>;
	const t: "box" = b.tag;
	console.log(t);
	return b.value;
}

const b = { value: 1.5, tag: "box" } satisfies Box<number>;
const t: "box" = b.tag;
console.log(t, b.value, readN(b));
const p = { first: "x", second: true } satisfies Pair<string, boolean>;
const y: true = p.second;
console.log(p.first, y);
console.log(wrap(2.5), wrap("s"));
const lit = { value: "a", tag: "bag" } satisfies Box<"a" | "b">;
const v: "a" = lit.value;
const g: "bag" = lit.tag;
console.log(v, g);
const r = { ok: true, value: 1.5 } satisfies Res<number>;
const o: true = r.ok;
console.log(o, r.value, show(r));
const e = { ok: false, error: "bad" } as const satisfies Res<number>;
const m: "bad" = e.error;
console.log(m, show(e));
