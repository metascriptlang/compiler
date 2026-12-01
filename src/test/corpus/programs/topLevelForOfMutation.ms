// Parity program — a top-level for-of keeps its element after the loop body replaces the slot
// it came from, and stops the program when a body changes the array length.
//
// @stdout: a,b,c|zz,b,c
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// @exit: 1

const ps = "a b c".split(" ");
const seen: string[] = [];
for (const w of ps) {
	ps[0] = "zz";
	seen.push(w);
}
console.log([seen.join(","), ps.slice(0, 3).join(",")].join("|"));
try {
	for (const w of ps) { ps.push(w); }
} catch (e) { console.log("caught"); }
console.log("not reached");
