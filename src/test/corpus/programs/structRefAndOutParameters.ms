// @stdout: ref 13 20 | out 5 6 true | whole 7 8 | param 1 2 | alias 30 31
// note: ref and out parameters of a scalar struct write the caller's struct: a part, the whole value, an out filled before the caller reads it, and a by-value parameter that stays a copy

struct Pt { x: int32; y: int32; }
struct Flag { n: uint16; ok: boolean; }

function shift(ref p: Pt, dx: int32): void {
	p.x += dx;
	p.y = p.x + 7;
}

function fill(out p: Pt, out f: Flag, base: int32): void {
	p = { x: base, y: base + 1 };
	f = { n: 3, ok: base > 0 };
}

function replace(ref p: Pt, x: int32, y: int32): void {
	p = { x, y };
}

function copyOf(p: Pt): Pt {
	return { x: p.x, y: p.y };
}

function keeps(p: Pt, ref q: Pt): number {
	q.x = 99;
	return p.x * 10 + p.y;
}

function main(): void {
	let a: Pt = { x: 10, y: 0 };
	shift(a, 3);
	const r = `ref ${a.x} ${a.y}`;
	let p: Pt;
	let f: Flag;
	fill(out p, out f, 5);
	const o = `out ${p.x} ${p.y} ${f.ok}`;
	let w: Pt = { x: 0, y: 0 };
	replace(w, 7, 8);
	const wh = `whole ${w.x} ${w.y}`;
	let one: Pt = { x: 1, y: 2 };
	const seen = keeps(one, one);
	const copied = copyOf(one);
	const pa = `param ${copied.x === 99 ? 1 : 0} ${seen === 12 ? 2 : seen}`;
	let c: Pt = { x: 30, y: 31 };
	const al = `alias ${c.x} ${c.y}`;
	console.log(r, "|", o, "|", wh, "|", pa, "|", al);
}
main();
