// @exit: 1
// @xfail(js): 2026-12-02-a-map-changed-at-the-same-size-during-a-for-of-stops-on-c-and-finishes-on-js: js walks the native Map, which finishes a walk whose map kept its size
// @xfail(esm): 2026-12-02-a-map-changed-at-the-same-size-during-a-for-of-stops-on-c-and-finishes-on-js: as the js cell
// @stdout: visited a=1
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: the pairs walk reads the entry log in place as the keys walk does, so a log that grew while the map kept its size stops it the same way

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
for (const [k, v] of m) {
	console.log(`visited ${k}=${v}`);
	m.delete("b");
	m.set("z", 9);
}
console.log("SHOULD-NOT-REACH");
