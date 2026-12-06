// @stdout: 3 100 | 5 6 3 | caught 1 2
// note: a class's scalar struct field passed by value is a snapshot the callee keeps when it replaces the field, and a raise while building the new value leaves the old one

struct Pt { x: int32; y: int32; }
class H { p: Pt = { x: 1, y: 2 }; }

function replaces(p: Pt, h: H): int32 {
	h.p = { x: 100, y: 200 };
	return p.x + p.y;
}

function sum(p: Pt): int32 {
	return p.x + p.y;
}

function boom(): int32 {
	throw new Error("boom");
}

function show(p: Pt): string {
	return `${p.x} ${p.y}`;
}

function main(): void {
	const h = new H();
	h.p = { x: 1, y: 2 };
	const first = `${replaces(h.p, h)} ${h.p.x}`;
	const g = new H();
	g.p = { x: 5, y: 6 };
	const second = `${show(g.p)} ${sum({ x: 1, y: 2 })}`;
	const k = new H();
	let third = "ok";
	try {
		k.p = { x: 7, y: boom() };
	} catch (e) {
		third = "caught";
	}
	console.log(first, "|", second, "|", third, show(k.p));
}
main();
