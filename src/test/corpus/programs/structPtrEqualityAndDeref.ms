// @stdout: eq true false true true false | x 9 9 | elem 6 8 | field 2 3
// note: a Ptr of a scalar struct compares by the identity of what it points at (a local, an array element, a class field), writes through p[], and the place behind p[] passes to a ref parameter; the address of a struct is never the address of a copy

struct Pt { x: int32; y: int32; }
class Box { p: Pt = { x: 1, y: 1 }; }

function bump(ref p: Pt): void {
	p.x += 1;
}

function setX(p: Ptr<Pt>, v: int32): void {
	p[].x = v;
}

function main(): void {
	let a: Pt = { x: 1, y: 2 };
	let b: Pt = { x: 1, y: 2 };
	const pa = a as Ptr<Pt>;
	const pa2 = a as Ptr<Pt>;
	const pb = b as Ptr<Pt>;
	setX(pa, 7);
	bump(pa2[]);
	bump(pa[]);
	let arr: Pt[2] = [{ x: 5, y: 6 }, { x: 7, y: 8 }];
	const e0 = arr[0] as Ptr<Pt>;
	const e0b = arr[0] as Ptr<Pt>;
	const e1 = arr[1] as Ptr<Pt>;
	bump(e0[]);
	const box = new Box();
	const f = box.p as Ptr<Pt>;
	bump(f[]);
	f[].y = 3;
	const eq = `eq ${pa == pa2} ${pa == pb} ${e0 == e0b} ${pb == pb} ${e0 == e1}`;
	console.log(eq, "|", `x ${a.x} ${b.x + 8}`, "|", `elem ${arr[0].x} ${e1[].y}`, "|", `field ${box.p.x} ${box.p.y}`);
}
main();
