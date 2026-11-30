// @exit: 1
// @xfail(js): 2026-12-02-a-map-changed-at-the-same-size-during-a-for-of-stops-on-c-and-finishes-on-js: js walks the native Map, which finishes a walk whose map kept its size
// @xfail(esm): 2026-12-02-a-map-changed-at-the-same-size-during-a-for-of-stops-on-c-and-finishes-on-js: as the js cell
// @stdout: visited a
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: deleting one key and adding another keeps the map's size and grows its entry log, and the keys walk stops at its next step with the array message

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
for (const k of m.toItems()) {
	console.log(`visited ${k}`);
	m.delete("b");
	m.set("z", 9);
}
console.log("SHOULD-NOT-REACH");
