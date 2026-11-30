// @exit: 1
// @stdout: findLastIndex visits
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: `findLastIndex` over an array whose callback removes the next index stops the program as a failed run-time check, inside a `try` too.

const words: string[] = ["a", "b", "c", "d"];
try {
	words.findLastIndex((w: string, i: number): boolean => {
		console.log("findLastIndex visits " + w);
		while (words.length > 1) words.pop();
		return false;
	});
	console.log("not reached");
} catch (e) {
	console.log("caught " + e.message);
}
console.log("after");
