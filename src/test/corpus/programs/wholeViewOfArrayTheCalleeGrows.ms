// @stdout: global 1 65 | field 1 65 | captured 1 65 | beside 1 65 | besideStore 1 9 | closure 1 65 | strings a 65 | below 1 1 1 | writable 65 65 65 65
let g: int32[] = [1];
let gs: string[] = ["a"];

function growG(): void {
	for (let i = 0; i < 64; i++) g.push(0);
}

function readAfterGrow(s: Readonly<Span<int32>>): int32 {
	growG();
	return s[0];
}

function readAfterGrowing(a: int32[], s: Readonly<Span<int32>>): int32 {
	for (let i = 0; i < 64; i++) a.push(0);
	return s[0];
}

function readAfterCallback(s: Readonly<Span<int32>>, grow: () => void): int32 {
	grow();
	return s[0];
}

function readStringsAfterGrow(s: Readonly<Span<string>>): string {
	for (let i = 0; i < 64; i++) gs.push("b");
	return s[0];
}

function head(xs: int32[]): Borrow<int32[]> {
	return xs;
}

class Box {
	a: int32[] = [1];
}

const box = new Box();

function readAfterGrowBox(s: Readonly<Span<int32>>): int32 {
	for (let i = 0; i < 64; i++) box.a.push(0);
	return s[0];
}

function writeAfterGrow(s: Span<int32>): void {
	growG();
	s[0] = 9;
}

function writeAfterGrowBox(s: Span<int32>): void {
	for (let i = 0; i < 64; i++) box.a.push(0);
	s[0] = 9;
}

function writeAfterGrowing(a: int32[], s: Span<int32>): void {
	for (let i = 0; i < 64; i++) a.push(0);
	s[0] = 9;
}

function readAfterGrowingAndStoring(a: int32[], s: Readonly<Span<int32>>): int32 {
	for (let i = 0; i < 64; i++) a.push(0);
	a[0] = 9;
	return s[0];
}

function main(): void {
	const global = `global ${readAfterGrow(g)} ${g.length}`;
	const field = `field ${readAfterGrowBox(box.a)} ${box.a.length}`;
	const captured: int32[] = [1];
	const viaCaptured = `captured ${readAfterCallback(captured, (): void => { for (let i = 0; i < 64; i++) captured.push(0); })} ${captured.length}`;
	const xs: int32[] = [1];
	const beside = `beside ${readAfterGrowing(xs, xs)} ${xs.length}`;
	const zs: int32[] = [1, 2];
	const besideStore = `besideStore ${readAfterGrowingAndStoring(zs, zs)} ${zs[0]}`;
	g = [1];
	const closure = `closure ${readAfterCallback(g, growG)} ${g.length}`;
	const strings = `strings ${readStringsAfterGrow(gs)} ${gs.length}`;
	g = [1];
	box.a = [1];
	const belowGlobal = readAfterGrow(head(g));
	const belowField = readAfterGrowBox(head(box.a));
	const held: int32[] = [1];
	const belowLocal = readAfterCallback(head(held), (): void => { for (let i = 0; i < 64; i++) held.push(0); });
	const below = `below ${belowGlobal} ${belowField} ${belowLocal}`;
	g = [1];
	box.a = [1];
	const ys: int32[] = [1];
	writeAfterGrow(g);
	writeAfterGrowBox(box.a);
	writeAfterGrowing(ys, ys);
	const gh: int32[] = [1];
	g = gh;
	writeAfterGrow(head(g));
	const writable = `writable ${g.length} ${box.a.length} ${ys.length} ${gh.length}`;
	console.log([global, field, viaCaptured, beside, besideStore, closure, strings, below, writable].join(" | "));
}

main();
