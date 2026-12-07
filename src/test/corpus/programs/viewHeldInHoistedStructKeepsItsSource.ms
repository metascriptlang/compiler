// @stdout: grow 2 65 | field 6 65 | replace 5 7 | pop 6 1 | nested 7 65
struct Held {
	s: Readonly<Span<int32>>;
	n: int32;
}

struct Outer {
	h: Held;
	k: int32;
}

class Box {
	a: int32[] = [1];
}

let g: int32[] = [1];
const box = new Box();
let tick: int32 = 0;

function bump(): int32 {
	tick += 1;
	return tick;
}

function churn(): int32 {
	const junk: string[] = [];
	for (let i = 0; i < 64; i++) junk.push("x" + i.toString() + "y");
	return junk.length;
}

function growThenRead(h: Held, x: int32): int32 {
	for (let i = 0; i < 64; i++) g.push(0);
	return h.s[0] + x;
}

function growBoxThenRead(x: int32, h: Held, y: int32): int32 {
	for (let i = 0; i < 64; i++) box.a.push(0);
	return h.s[0] + x + y;
}

function replaceThenRead(h: Held, x: int32): int32 {
	g = [7];
	churn();
	return h.s[0] + x;
}

function popThenRead(h: Held, x: int32): int32 {
	g.pop();
	g.pop();
	churn();
	return h.s[0] + x;
}

function growNestedThenRead(o: Outer, x: int32): int32 {
	for (let i = 0; i < 64; i++) g.push(0);
	return o.h.s[0] + x;
}

function main(): void {
	const grow = `grow ${growThenRead({ s: g, n: 1 }, bump())} ${g.length}`;
	const field = `field ${growBoxThenRead(bump(), { s: box.a, n: 1 }, bump())} ${box.a.length}`;
	g = [1];
	const replace = `replace ${replaceThenRead({ s: g, n: 1 }, bump())} ${g[0]}`;
	g = [1, 5, 6];
	const pop = `pop ${popThenRead({ s: g, n: 1 }, bump())} ${g.length}`;
	g = [1];
	const nested = `nested ${growNestedThenRead({ h: { s: g, n: 1 }, k: 2 }, bump())} ${g.length}`;
	console.log([grow, field, replace, pop, nested].join(" | "));
}

main();
