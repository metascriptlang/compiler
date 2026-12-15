// @stdout: computed 12 5
// @stdout: called 12 5
// @stdout: slice 14 5
// @stdout: checked 2 8 9
struct Entry {
	key: uint8[];
	value: uint8[];
}

function entries(): Entry[] {
	const out: Entry[] = [];
	out.push({ key: [1, 2, 3, 4], value: [5] });
	out.push({ key: [6, 7, 8, 9], value: [10] });
	return out;
}

function lastAt(rows: Entry[]): int32 {
	return rows.length - 1;
}

function grow(rows: Entry[], key: Readonly<Span<uint8>>): uint8 {
	const first = key[0];
	rows[rows.length - 1].key.push(first);
	return first + key[0];
}

function checkedKey(key: Readonly<Span<uint8>>): void {
	if (key.length != 4) {
		throw new Error("a key of " + String(key.length) + " bytes");
	}
}

function tail(key: Readonly<Span<uint8>>): Vec<uint8> {
	checkedKey(key);
	let out: Vec<uint8> = [];
	for (let i = 2; i < 4; i++) { out.push(key[i]); }
	return out;
}

function report(name: string, rows: Entry[], read: uint8): void {
	const grown = rows[rows.length - 1].key.length;
	console.log(name + " " + String(read) + " " + String(grown));
}

function run(): void {
	const computed = entries();
	report("computed", computed, grow(computed, computed[computed.length - 1].key));
	const called = entries();
	report("called", called, grow(called, called[lastAt(called)].key));
	const sliced = entries();
	report("slice", sliced, grow(sliced, sliced[sliced.length - 1].key[1..3]));
	const rows = entries();
	let position: Vec<uint8> = [];
	if (rows.length > 0) { position = tail(rows[rows.length - 1].key); }
	console.log("checked " + String(position.length) + " " + String(position[0]) + " " + String(position[1]));
}

run();
