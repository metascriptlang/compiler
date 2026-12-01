// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
// note: clear during a for-of is a size change like a delete

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
for (const [k, _v] of m) {
	console.log(`visited ${k}`);
	m.clear();
}
console.log("SHOULD-NOT-REACH");
