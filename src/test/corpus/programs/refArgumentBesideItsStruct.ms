// @stdout: local 1 5 | small 1 5 | nested 1 5 | second 1 5 | module 1 5 | other 2 5 2
// @xfail(raiser): the Raiser loses a write through a ref parameter into a struct field (local 1 1); card 2026-11-09-a-ref-write-is-seen-through-a-large-struct-parameter-on-c-only
struct Big { x: int32; a: int64; b: int64; c: int64; d: int64; e: int64; }
struct Small { x: int32; y: int32; }
struct Inner { x: int32; pad: int64; }
struct Outer { inner: Inner; a: int64; b: int64; c: int64; d: int64; }
function big(ref n: int32, p: Big): int32 { n = 5; return p.x; }
function small(ref n: int32, p: Small): int32 { n = 5; return p.x; }
function nested(ref n: int32, p: Outer): int32 { n = 5; return p.inner.x; }
function second(p: Big, ref n: int32): int32 { n = 5; return p.x; }
function other(ref n: int32, p: Big): int32 { n = 5; return p.x; }
let moduleBig: Big = { x: 1, a: 0, b: 0, c: 0, d: 0, e: 0 };
function main(): void {
	const out: string[] = [];
	let b: Big = { x: 1, a: 0, b: 0, c: 0, d: 0, e: 0 };
	out.push(`local ${big(b.x, b)} ${b.x}`);
	let s: Small = { x: 1, y: 0 };
	out.push(`small ${small(s.x, s)} ${s.x}`);
	let o: Outer = { inner: { x: 1, pad: 0 }, a: 0, b: 0, c: 0, d: 0 };
	out.push(`nested ${nested(o.inner.x, o)} ${o.inner.x}`);
	let t: Big = { x: 1, a: 0, b: 0, c: 0, d: 0, e: 0 };
	out.push(`second ${second(t, t.x)} ${t.x}`);
	out.push(`module ${big(moduleBig.x, moduleBig)} ${moduleBig.x}`);
	let u: Big = { x: 1, a: 0, b: 0, c: 0, d: 0, e: 0 };
	let v: Big = { x: 2, a: 0, b: 0, c: 0, d: 0, e: 0 };
	out.push(`other ${other(u.x, v)} ${u.x} ${v.x}`);
	console.log(out.join(" | "));
}
main();
