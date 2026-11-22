// @exit: 1
// @stdout: guarded 5
// @xfail(danger): --danger drops bound checks, so the out-of-range index is undefined behaviour there, not an index error
// note: a guard proves its own distance only: a read one element past what it proved stops with an index error, where the read inside it is unchecked.

function read(s: Readonly<Span<uint8>>, at: int32, extra: int32): int32 {
	if (at < 0 || at + 4 > s.length) return -1;
	return s[at + 3 + extra] as int32;
}

function main(): void {
	const a: uint8[] = [1, 2, 3, 4, 5];
	console.log(`guarded ${read(a, 1, 0)}`);
	console.log(`unreachable ${read(a, 1, 1)}`);
}

main();
