// @stdout: call 11 12
// @stdout: fresh 0 0
// @stdout: bytes 49 50
// @stdout: viaView 11 12
// @stdout: mutable 11 12
// @stdout: chars 49 50
// @stdout: assigned 11 12
// @stdout: assignedBytes 49 50
// @stdout: local 11 12

struct Holder { data: Readonly<Span<uint8>>; }

function keyOf(value: int32): uint8[] {
	return [1, 2, (value & 255) as uint8];
}

function textOf(value: int32): string {
	return `a${value}`;
}

function holding(data: Readonly<Span<uint8>>): Holder {
	return { data };
}

function churn(): void {
	const rows: uint8[][] = [];
	const names: string[] = [];
	for (let i = 0; i < 1000; i += 1) {
		rows.push([9, 9, 9]);
		names.push("zz" + (i % 7).toString());
	}
}

function lastOf(end: Readonly<Span<uint8>>): int32 {
	churn();
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function lastOfMutable(end: Span<uint8>): int32 {
	churn();
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function lastChar(end: Readonly<Span<char>>): int32 {
	churn();
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function call(i: int32): int32 {
	const empty = i > 100;
	const v: Readonly<Span<uint8>> = empty ? [] : keyOf(i + 10);
	return lastOf(v);
}

function fresh(i: int32): int32 {
	const empty = i > 100;
	const v: Readonly<Span<uint8>> = empty ? [] : new Uint8Array(3);
	return lastOf(v);
}

function bytes(i: int32): int32 {
	const empty = i > 100;
	const v: Readonly<Span<uint8>> = empty ? [] : textOf(i + 10).asBytes();
	return lastOf(v);
}

function viaView(i: int32): int32 {
	const empty = i > 100;
	const v: Readonly<Span<uint8>> = empty ? [] : holding(keyOf(i + 10)).data;
	return lastOf(v);
}

function mutable(i: int32): int32 {
	const empty = i > 100;
	const v: Span<uint8> = empty ? [] : keyOf(i + 10);
	return lastOfMutable(v);
}

function chars(i: int32): int32 {
	const empty = i > 100;
	const v: Readonly<Span<char>> = empty ? "" : textOf(i + 10);
	return lastChar(v);
}

function assigned(i: int32): int32 {
	const empty = i > 100;
	const kept = keyOf(i);
	let v: Readonly<Span<uint8>> = kept;
	v = empty ? [] : keyOf(i + 10);
	return lastOf(v);
}

function assignedBytes(i: int32): int32 {
	const empty = i > 100;
	const kept = textOf(i);
	let v: Readonly<Span<uint8>> = kept.asBytes();
	v = empty ? [] : textOf(i + 10).asBytes();
	return lastOf(v);
}

function local(i: int32): int32 {
	const empty = i > 100;
	const kept = keyOf(i + 10);
	const v: Readonly<Span<uint8>> = empty ? [] : kept;
	return lastOf(v);
}

console.log("call", call(1), call(2));
console.log("fresh", fresh(1), fresh(2));
console.log("bytes", bytes(1), bytes(2));
console.log("viaView", viaView(1), viaView(2));
console.log("mutable", mutable(1), mutable(2));
console.log("chars", chars(1), chars(2));
console.log("assigned", assigned(1), assigned(2));
console.log("assignedBytes", assignedBytes(1), assignedBytes(2));
console.log("local", local(1), local(2));
