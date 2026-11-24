// @stdout: 9 2 | 8 9 | 7 6 | 5 2
const TABLE: uint8[4] = [6, 7, 8, 9];

function throughLet(): string {
	let t: uint8[4] = [1, 2, 3, 4];
	(t as Span<uint8>)[0] = 9;
	return `${t[0]} ${t[1]}`;
}

function readOnlyOfTable(): string {
	const r = TABLE as Readonly<Span<uint8>>;
	return `${r[2]} ${(TABLE as Readonly<Span<uint8>>)[3]}`;
}

function readOnlyOfConst(): string {
	const c: uint8[2] = [7, 6];
	const r = c as Readonly<Span<uint8>>;
	return `${r[0]} ${r[1]}`;
}

function heapArrayUnderConst(): string {
	const a: uint8[] = [1, 2];
	(a as Span<uint8>)[0] = 5;
	return `${a[0]} ${a[1]}`;
}

console.log(`${throughLet()} | ${readOnlyOfTable()} | ${readOnlyOfConst()} | ${heapArrayUnderConst()}`);
