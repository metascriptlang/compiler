function twice(n: int32): int32 {
	return n * 2;
}

@exportName("corpusExportedTally") export let tally: int32 = 5;
@exportName("corpusExportedDoubled") export let doubled: int32 = twice(21);
@threadLocal @exportName("corpusExportedMark") export let mark: int32;

export function setTally(n: int32): void {
	tally = n;
}

export function setMark(n: int32): void {
	mark = n;
}
