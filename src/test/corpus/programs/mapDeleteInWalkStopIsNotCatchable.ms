// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
// note: the stop is not an exception: a catch around the walk does not see it and a finally does not run

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
try {
	for (const [k, _v] of m) {
		console.log(`visited ${k}`);
		m.delete("b");
	}
} catch (e) {
	console.log("CAUGHT");
} finally {
	console.log("FINALLY");
}
