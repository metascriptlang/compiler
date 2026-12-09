// @stdout: first 2 | second 3 12
// @stdout: after 3 12 | other 2
// note: the checker refuses a ref or out parameter of an async routine on every backend, so the shape that parks is a scalar struct local of an async routine whose address a call takes before and after each await; the local lives in the suspended frame and the callee writes reach it

struct Pt { x: int32; y: int32; }

function bump(ref p: Pt): void {
	p.x += 1;
}

function setY(this ref p: Pt, y: int32): void {
	p.y = y;
}

async function slowBump(): Promise<Pt> {
	let a: Pt = { x: 1, y: 0 };
	bump(a);
	const first = a.x;
	await Promise.resolve(1);
	bump(a);
	a.setY(12);
	await Promise.resolve(2);
	console.log(`first ${first} | second ${a.x} ${a.y}`);
	return a;
}

async function other(): Promise<int32> {
	let b: Pt = { x: 0, y: 0 };
	await Promise.resolve(3);
	bump(b);
	await Promise.resolve(4);
	bump(b);
	return b.x;
}

async function main(): Promise<void> {
	const pa = slowBump();
	const pb = other();
	const a = await pa;
	const b = await pb;
	console.log(`after ${a.x} ${a.y}`, "|", `other ${b}`);
}
main();
