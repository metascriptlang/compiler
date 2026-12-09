// @stdout: pairs k1,j2
// @stdout: map k1
// @stdout: tuple pairs 5
// @stdout: length 0,2,4
// note: trying an Iterator candidate for an arrow that destructures its parameter leaves the arrow as written, so a user toItems on string does not turn a tuple parameter into an iteration on JS.
function toItems(this s: string): Iterator<string> {
	return [s].values();
}

const t: [string, int32][] = [["k", 1], ["j", 2]];
console.log("pairs", Array.from(t, ([k, v]) => k + v).join(","));

const m = new Map<string, int32>();
m.set("k", 1);
console.log("map", Array.from(m, ([k, v]) => k + v).join(","));

const sizes = t.map(([k, v]) => k.length + v);
console.log("tuple pairs", sizes.reduce((a, b) => a + b, 0));

console.log("length", Array.from({ length: 3 }, (_, i) => i * 2).join(","));
