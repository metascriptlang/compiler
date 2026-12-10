// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
for (const [k, v] of m.entries()) {
	console.log(`visited ${k}`);
	m.delete("b");
}
console.log("SHOULD-NOT-REACH");
