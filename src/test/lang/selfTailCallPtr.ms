// A self tail call whose Ptr argument addresses a local array (C only: a pointer cannot be indexed on JS)
//
// Symptom:    `return tail((half as Span<uint64>) as Ptr<uint64>, n + 1, depth - 1)` read `half`
//             after the iteration destroyed it.
// Root cause: the tail-call gate asked only whether the parameter holds a view, and a Ptr is not one.
// Fix:        the gate asks whether the parameter may hold an address (checker/types.ms mayHoldAddress).

function readPtr(p: Ptr<uint64>, n: int32): uint64 {
	let s: uint64 = 0;
	for (let i: int32 = 0; i < n; i++) s += p[i];
	return s + (n as uint64);
}

function tailPtr(p: Ptr<uint64>, n: int32, depth: int32): uint64 {
	if (depth == 0) return readPtr(p, n);
	const half: uint64[] = new Array<uint64>(n + 1);
	for (let i: int32 = 0; i < n; i++) half[i] = p[i] / 2 + 1;
	return tailPtr((half as Span<uint64>) as Ptr<uint64>, n + 1, depth - 1);
}

function controlPtr(p: Ptr<uint64>, n: int32, depth: int32): uint64 {
	if (depth == 0) return readPtr(p, n);
	const half: uint64[] = new Array<uint64>(n + 1);
	for (let i: int32 = 0; i < n; i++) half[i] = p[i] / 2 + 1;
	const r = controlPtr((half as Span<uint64>) as Ptr<uint64>, n + 1, depth - 1);
	return r;
}

function run(start: uint64[]): uint64 {
	const sp: Span<uint64> = start;
	return tailPtr(sp as Ptr<uint64>, 3, 3);
}

function runControl(start: uint64[]): uint64 {
	const sp: Span<uint64> = start;
	return controlPtr(sp as Ptr<uint64>, 3, 3);
}

test "a tail call passing a Ptr to a local array reads the live array" {
	const start: uint64[] = [8, 16, 32];
	assert run(start) == runControl(start);
	assert run(start) == 18;
}
