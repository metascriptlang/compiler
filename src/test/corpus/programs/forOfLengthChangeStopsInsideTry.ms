// @exit: 1
// @stdout: before
// @stdout: visit 1
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a length change inside a for-of ends the program as an index out of bounds does (failedIndexInTryStops): no `catch` sees it, the `finally` around it does not run, and nothing after it prints.

function grow(xs: int32[]): void {
	try {
		for (const x of xs) {
			console.log("visit " + String(x));
			xs.push(x + 10);
		}
	} catch (e) {
		console.log("caught");
	} finally {
		console.log("finally");
	}
}

console.log("before");
try {
	grow([1, 2]);
} catch (e) {
	console.log("caught outer");
}
console.log("after");
