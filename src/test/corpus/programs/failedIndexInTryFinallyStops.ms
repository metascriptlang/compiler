// @exit: 1
// @stdout: before
// @xfail(danger): --danger drops bound checks, so the out-of-range index is undefined behaviour there, not an index error
// note: a standalone run stops at a failed check without running the `finally` blocks of the frames it abandons, on every backend; only a guest its host keeps alive runs them (NIM-REF RT-34; the guest, NIM-REF RT-59).
function read(xs: number[], i: int32): number {
	try {
		return xs[i];
	} finally {
		console.log("inner finally");
	}
}

function main(): void {
	const xs: number[] = [1, 2, 3];
	console.log("before");
	try {
		console.log(`${read(xs, 5)}`);
	} catch (e) {
		console.log("caught");
	} finally {
		console.log("outer finally");
	}
	console.log("after");
}

main();
