// @stdout: closure 7 8 | after 9 8 | through 12
// note: a struct a closure captures lives in the closure's environment, which is a cell: a ref to it is the address of that cell's memory and the closure and the callee see the same struct

struct Pt { x: int32; y: int32; }

function bumpX(ref p: Pt, by: int32): void { p.x += by; }

function main(): void {
	let p: Pt = { x: 1, y: 8 };
	const add = (by: int32): void => { p.x += by; };
	add(6);
	const first = `closure ${p.x} ${p.y}`;
	bumpX(p, 2);
	const second = `after ${p.x} ${p.y}`;
	add(3);
	console.log(first, "|", second, "|", `through ${p.x}`);
}
main();
