// @stdout: field 11 12
// @stdout: fieldMutable 11 12
// @stdout: fieldNullish 11 12
// @stdout: fieldNested 11 12
// @stdout: slice 11 12
// @stdout: sliceStmt 11 12
// @stdout: chars 49 50
// @stdout: viaView 11 12
// @stdout: viewStruct 11 12
// @stdout: viewStructNested 11 12
// @stdout: bytes 49 50
// @stdout: localField 11 12
// @stdout: localViewStruct 11 12

class Box { items: uint8[] = []; }
struct Holder { data: Readonly<Span<uint8>>; }

function keyOf(value: int32): uint8[] {
	return [1, 2, (value & 255) as uint8];
}

function maybeKey(value: int32, none: boolean): uint8[] | null {
	return none ? null : keyOf(value);
}

function textOf(value: int32): string {
	return `a${value}`;
}

function boxOf(value: int32): Box {
	const box = new Box();
	box.items = keyOf(value);
	return box;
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

function lastOfHolder(held: Holder): int32 {
	churn();
	const end = held.data;
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function field(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? [] : boxOf(i + 10).items);
}

function fieldMutable(i: int32): int32 {
	const empty = i > 100;
	return lastOfMutable(empty ? [] : boxOf(i + 10).items);
}

function fieldNullish(i: int32): int32 {
	return lastOf(maybeKey(i, true) ?? boxOf(i + 10).items);
}

function fieldNested(i: int32): int32 {
	const empty = i > 100;
	const never = i > 200;
	return lastOf(empty ? [] : never ? [] : boxOf(i + 10).items);
}

function slice(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? [] : keyOf(i + 10)[0..3]);
}

function sliceStmt(i: int32): int32 {
	const empty = i > 100;
	const r = lastOf(empty ? [] : keyOf(i + 10)[0..3]);
	return r;
}

function chars(i: int32): int32 {
	const empty = i > 100;
	return lastChar(empty ? "" : textOf(i + 10)[1..3]);
}

function viaView(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? [] : holding(keyOf(i + 10)).data);
}

function viewStruct(i: int32): int32 {
	const empty = i > 100;
	const none: Holder = { data: [] };
	return lastOfHolder(empty ? none : holding(keyOf(i + 10)));
}

function viewStructNested(i: int32): int32 {
	const empty = i > 100;
	const never = i > 200;
	const none: Holder = { data: [] };
	return lastOfHolder(empty ? none : never ? none : holding(keyOf(i + 10)));
}

function bytes(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? [] : textOf(i + 10).asBytes());
}

function localField(i: int32): int32 {
	const empty = i > 100;
	const box = boxOf(i + 10);
	return lastOf(empty ? [] : box.items);
}

function localViewStruct(i: int32): int32 {
	const empty = i > 100;
	const kept = keyOf(i + 10);
	const none: Holder = { data: [] };
	return lastOfHolder(empty ? none : holding(kept));
}

console.log("field", field(1), field(2));
console.log("fieldMutable", fieldMutable(1), fieldMutable(2));
console.log("fieldNullish", fieldNullish(1), fieldNullish(2));
console.log("fieldNested", fieldNested(1), fieldNested(2));
console.log("slice", slice(1), slice(2));
console.log("sliceStmt", sliceStmt(1), sliceStmt(2));
console.log("chars", chars(1), chars(2));
console.log("viaView", viaView(1), viaView(2));
console.log("viewStruct", viewStruct(1), viewStruct(2));
console.log("viewStructNested", viewStructNested(1), viewStructNested(2));
console.log("bytes", bytes(1), bytes(2));
console.log("localField", localField(1), localField(2));
console.log("localViewStruct", localViewStruct(1), localViewStruct(2));
