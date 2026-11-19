// @stdout: box 1.5 1.5
// @stdout: x true
// @stdout: box
// @stdout: box
// @stdout: 2.5 s
// @stdout: a bag
// @stdout: true 1.5 1.5
// @stdout: bad bad
// @stdout: 1.5
// @stdout: box
// @stdout: 1.5
// @stdout: s
// @stdout: box
// @stdout: s
// @stdout: bag
// @stdout: bag
// @stdout: 3.5
// @stdout: box 1.5 1.5
// @stdout: true 3.5 3.5 bad bad
// @stdout: box
// @stdout: box
// @stdout: 2.5 s
// note: `satisfies` and `as const satisfies` against an instance of a generic object type or generic union keep the literal members as they do against a plain object type, and the value reaches Readonly of the instance. Covered: a generic alias, a generic interface, the target written with the enclosing function's type parameter, a literal-union type argument, a generic discriminated union with `as const`, and each of these held in a local across a `yield` and an `await`.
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

function* each<T>(v: T): Iterator<T> {
	const held = { value: v, tag: "box" } satisfies Box<T>;
	yield held.value;
	const kept: "box" = held.tag;
	console.log(kept);
	yield held.value;
}

function* tags(): Iterator<string> {
	const held = { value: 1.5, tag: "bag" } satisfies Box<number>;
	const res = { ok: true, value: 3.5 } satisfies Res<number>;
	yield held.tag;
	const kept: "bag" = held.tag;
	yield kept;
	yield show(res);
}

async function later<T>(v: T): Promise<T> { return v; }

async function wrapLater<T>(v: T): Promise<T> {
	const held = { value: v, tag: "box" } satisfies Box<T>;
	const w = await later(held.value);
	const kept: "box" = held.tag;
	console.log(kept);
	return w;
}

async function acrossAwait(): Promise<void> {
	const held = { value: 1.5, tag: "box" } satisfies Box<number>;
	const res = { ok: true, value: 3.5 } satisfies Res<number>;
	const err = { ok: false, error: "bad" } as const satisfies Res<number>;
	await later(0);
	const kept: "box" = held.tag;
	console.log(kept, held.value, readN(held));
	const ok: true = res.ok;
	const msg: "bad" = err.error;
	console.log(ok, res.value, show(res), msg, show(err));
	console.log(await wrapLater(2.5), await wrapLater("s"));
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
for (const x of each(1.5)) console.log(x);
for (const x of each("s")) console.log(x);
for (const x of tags()) console.log(x);
acrossAwait();
