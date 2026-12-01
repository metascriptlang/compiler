// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
// note: deleting another key while a for-of walks the map stops the program, on every backend, whatever the table's internal compaction threshold

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
m.set("c", 3);
for (const [k, _v] of m) {
	console.log(`visited ${k}`);
	m.delete("c");
}
console.log("SHOULD-NOT-REACH");
