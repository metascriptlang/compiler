// Parity program — a module `const` struct whose `Struct | null` or `int32 | null` field is null, holds a value,
// or sits inside another such field is static data on C, and reads the same on JS and the Raiser.
//
// @stdout: -1 absent
// @stdout: 2 0.5 0.25
// @stdout: 3 absent no id
// @stdout: 4 1 7 id 9
// @stdout: outer 5 absent
// @stdout: outer absent
// @stdout: top absent
// @exit: 0

struct Uv { u: float32; v: float32 }
struct Hit { distance: float32; uv: Uv | null }
struct Pick { hit: Hit; id: int32 | null }
struct Outer { inner: Hit | null }

const MISS: Hit = { distance: -1.0, uv: null };
const AT: Hit = { distance: 2.0, uv: { u: 0.5, v: 0.25 } };
const NONE: Pick = { hit: { distance: 3.0, uv: null }, id: null };
const SOME: Pick = { hit: { distance: 4.0, uv: { u: 1.0, v: 7.0 } }, id: 9 };
const NESTED: Outer = { inner: { distance: 5.0, uv: null } };
const EMPTY: Outer = { inner: null };
const TOP: Uv | null = null;

function hitText(h: Readonly<Hit>): string {
	const uv = h.uv;
	return uv === null ? `${h.distance} absent` : `${h.distance} ${uv.u} ${uv.v}`;
}

function pickText(p: Readonly<Pick>): string {
	const id = p.id;
	return id === null ? `${hitText(p.hit)} no id` : `${hitText(p.hit)} id ${id}`;
}

function outerText(o: Readonly<Outer>): string {
	const inner = o.inner;
	return inner === null ? "outer absent" : `outer ${hitText(inner)}`;
}

console.log(hitText(MISS));
console.log(hitText(AT));
console.log(pickText(NONE));
console.log(pickText(SOME));
console.log(outerText(NESTED));
console.log(outerText(EMPTY));
console.log(TOP === null ? "top absent" : "top present");
