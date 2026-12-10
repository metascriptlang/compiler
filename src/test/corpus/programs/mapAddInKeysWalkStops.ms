// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
// note: adding a key while a for-of walks the map's keys stops the program with the map message, not the array one

const m = new Map<string, int32>();
m.set("a", 1);
for (const k of m.keys()) {
	console.log(`visited ${k}`);
	m.set("z", 9);
}
console.log("SHOULD-NOT-REACH");
