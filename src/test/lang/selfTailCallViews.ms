// A self tail call whose argument views a local of the frame
//
// Symptom:    `return total(half, half, depth - 1)` with `half` a Span over a
//             local array read the array after the iteration destroyed it (C
//             printed garbage, JS 19); an array passed for a Span parameter
//             did not compile on C.
// Root cause: the tail-call loop carries the view across the iteration's scope
//             exit, and the carried temp was typed by the argument (an array)
//             instead of the parameter.
// Fix:        a tail call whose view argument may read a frame local stays
//             recursive, and the temp takes the parameter's type
//             (transform/lowering/tailCallLower.ms).

function total(values: Readonly<Span<uint64>>, owned: Span<uint64>, depth: int32): uint64 {
	if (depth == 0) {
		let sum: uint64 = 0;
		for (let i: int32 = 0; i < values.length; i++) sum += values[i];
		return sum + (owned.length as uint64);
	}
	const half: Span<uint64> = new Array<uint64>(values.length + 1);
	for (let i: int32 = 0; i < values.length; i++) half[i] = values[i] / 2;
	return total(half, half, depth - 1);
}

function totalArray(values: Readonly<Span<uint64>>, owned: Span<uint64>, depth: int32): uint64 {
	if (depth == 0) {
		let sum: uint64 = 0;
		for (let i: int32 = 0; i < values.length; i++) sum += values[i];
		return sum + (owned.length as uint64);
	}
	const half = new Array<uint64>(values.length + 1);
	for (let i: int32 = 0; i < values.length; i++) half[i] = values[i] / 2;
	return totalArray(half, half, depth - 1);
}

function viaParamArray(arr: uint64[], values: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return (values.length as uint64) + values[0];
	return viaParamArray(arr, arr, depth - 1);
}

function dropFirst(values: Readonly<Span<uint64>>, depth: int32): uint64 {
	if (depth == 0) return values[0];
	return dropFirst(values[1..values.length], depth - 1);
}

function dropWhileCounting(values: Readonly<Span<uint64>>, count: int32): int32 {
	if (values.length == 0) return count;
	return dropWhileCounting(values[1..values.length], count + 1);
}

test "a tail call passing a Span over a local array reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert total(start, start, 2) == 19;
}

test "a tail call passing an array for Span parameters reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert totalArray(start, start, 2) == 19;
}

test "a tail call passing an array parameter for a Span parameter compiles and reads it" {
	const start: uint64[] = [8, 16, 32];
	assert viaParamArray(start, start, 3) == 11;
}

test "a tail call passing a slice of a view parameter still runs in constant stack" {
	const big: uint64[] = new Array<uint64>(300000);
	for (let i: int32 = 0; i < big.length; i++) big[i] = (i as uint64);
	assert dropFirst(big, 250000) == 250000;
	assert dropWhileCounting(big, 0) == 300000;
}
