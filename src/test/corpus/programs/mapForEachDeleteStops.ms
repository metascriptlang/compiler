// @exit: 1
// @stdout: visited a
// @stdout: Error: unreachable: the size of the map changed while iterating over it
// note: deleting a key inside Map.forEach stops the program as the for-of walk does

const m = new Map<string, int32>();
m.set("a", 1);
m.set("b", 2);
m.forEach((_v: int32, k: string): void => {
	console.log(`visited ${k}`);
	m.delete("b");
});
console.log("SHOULD-NOT-REACH");
