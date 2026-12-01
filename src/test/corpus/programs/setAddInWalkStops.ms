// @exit: 1
// @stdout: visited 1
// @stdout: Error: unreachable: the size of the set changed while iterating over it
// note: adding a member while a for-of walks the set stops the program

const s = new Set<int32>();
s.add(1);
s.add(2);
for (const x of s) {
	console.log(`visited ${x}`);
	s.add(x + 10);
}
console.log("SHOULD-NOT-REACH");
