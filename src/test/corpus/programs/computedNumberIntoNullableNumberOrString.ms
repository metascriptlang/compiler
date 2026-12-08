// @stdout: 0 7|7 2|7|7|5|6|7
// note: a number computed at run time, not a literal, stored into a `number | string | null` slot holds that number on every backend: an optional field of an object literal (through a ternary and through a spread), a local assigned from an expression, a declaration from a float local, an int32 source, a class field and an `as` into the nullable union
interface Box {
	left?: number | string | null;
	top?: number | string | null;
}

function placed(centre: [float64, float64] | null, half: float64): Box {
	return { left: centre === null ? 0 : half - centre[0] };
}

function moved(base: Box, x: float64, y: float64): Box {
	const top = x - y;
	return { ...base, left: x - 3, top: top };
}

function assigned(half: float64): number | string | null {
	let v: number | string | null = null;
	v = half - 3;
	return v;
}

function declared(half: float64): number | string | null {
	const h = half - 3;
	const v: number | string | null = h;
	return v;
}

function counted(n: int32): number | string | null {
	let v: number | string | null = "none";
	v = n + 1;
	return v;
}

function cast(half: float64): number | string | null {
	let v: number | string | null = null;
	v = (half - 3) as number | string | null;
	return v;
}

class Slot {
	v: number | string | null = null;
}

function stored(s: Slot, x: float64): void {
	s.v = x * 2;
}

const a = placed(null, 10);
const b = placed([3, 4], 10);
const m = moved({ top: "t" }, 10, 8);
const slot = new Slot();
stored(slot, 3);
console.log(`${a.left} ${b.left}|${m.left} ${m.top}|${assigned(10)}|${declared(10)}|${counted(4)}|${slot.v}|${cast(10)}`);
