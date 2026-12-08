// A `Ptr` cut from a whole `T[]` and handed to foreign code is the array's own address: the foreign
// routine reads and writes it in place and the caller sees the result, with a MetaScript callback
// the foreign routine runs and without one.
//
// @skip-js: binds libc's qsort and memset; the JS backend has no C linkage
// @skip-raiser: qsort calls back into compiled code, which the Raiser's host bridge does not
// @stdout: 9,7,5,3,1|0,0,0,0|0,0,0,0
// @exit: 0

type Compare = CFunction<(a: Ptr<void>, b: Ptr<void>) => int32>;

extern function qsort(base: Ptr<void>, count: uint64, size: uint64, compare: Compare): void;
extern function memset(p: Ptr<void>, c: int32, n: uint64): Ptr<void>;

function descending(a: Ptr<void>, b: Ptr<void>): int32 {
	return (b as Ptr<int32>)[0] - (a as Ptr<int32>)[0];
}

const known: int32[] = [5, 3, 9, 1, 7];
qsort(known as Span<int32> as Ptr<void>, 5, 4, descending);

const cleared: int32[] = [4, 4, 4, 4];
memset(cleared as Span<int32> as Ptr<void>, 0, 16);

function clearLocal(): string {
	const local: int32[] = [6, 6, 6, 6];
	memset(local as Span<int32> as Ptr<void>, 0, 16);
	return local.join(",");
}

console.log(known.join(",") + "|" + cleared.join(",") + "|" + clearLocal());
