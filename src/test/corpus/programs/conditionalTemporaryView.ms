// @stdout: card 11 12
// @stdout: swapped 11 12
// @stdout: both 11 12
// @stdout: nested 11 12
// @stdout: nullish 11 12
// @stdout: fallback 11 12
// @stdout: mutable 11 12
// @stdout: twice 11021 12022
// @stdout: local 11 12
// @stdout: array 11 12

function keyOf(value: int32): uint8[] {
	return [1, 2, (value & 255) as uint8];
}

function maybeKey(value: int32, none: boolean): uint8[] | null {
	return none ? null : keyOf(value);
}

function churn(): void {
	const rows: uint8[][] = [];
	for (let i = 0; i < 1000; i += 1) rows.push([9, 9, 9]);
}

function lastOf(end: Readonly<Span<uint8>>): int32 {
	churn();
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function lastOfMutable(end: Span<uint8>): int32 {
	churn();
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function lastOfArray(end: uint8[]): int32 {
	churn();
	return end.length == 0 ? -1 : end[end.length - 1] as int32;
}

function card(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? [] : keyOf(i + 10));
}

function swapped(i: int32): int32 {
	const empty = i > 100;
	return lastOf(!empty ? keyOf(i + 10) : []);
}

function both(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? keyOf(i) : keyOf(i + 10));
}

function nested(i: int32): int32 {
	const empty = i > 100;
	const never = i > 200;
	return lastOf(empty ? [] : never ? [] : keyOf(i + 10));
}

function nullish(i: int32): int32 {
	return lastOf(maybeKey(i + 10, false) ?? []);
}

function fallback(i: int32): int32 {
	return lastOf(maybeKey(i + 10, true) ?? keyOf(i + 10));
}

function mutable(i: int32): int32 {
	const empty = i > 100;
	return lastOfMutable(empty ? [] : keyOf(i + 10));
}

function twice(i: int32): int32 {
	const empty = i > 100;
	return lastOf(empty ? [] : keyOf(i + 10)) * 1000 + lastOf(empty ? [] : keyOf(i + 20));
}

function local(i: int32): int32 {
	const empty = i > 100;
	const kept = keyOf(i + 10);
	return lastOf(empty ? [] : kept);
}

function array(i: int32): int32 {
	const empty = i > 100;
	return lastOfArray(empty ? [] : keyOf(i + 10));
}

console.log("card", card(1), card(2));
console.log("swapped", swapped(1), swapped(2));
console.log("both", both(1), both(2));
console.log("nested", nested(1), nested(2));
console.log("nullish", nullish(1), nullish(2));
console.log("fallback", fallback(1), fallback(2));
console.log("mutable", mutable(1), mutable(2));
console.log("twice", twice(1), twice(2));
console.log("local", local(1), local(2));
console.log("array", array(1), array(2));
