// @stdout: doubled 0,2,4,6 4
// @stdout: names s0,s1,s2
// @stdout: empty 0
// @stdout: from length 6,7 1
// @stdout: captured 10,11,12
// @stdout: map still 2,3 k1
// note: Array.from({ length: n }, fn) builds the array the map function returns for each index, as TypeScript's ArrayLike overload does; a map literal and a Map source still pick their own overloads.
function name(i: number): string {
	return "s" + i;
}

const n = 4;
const doubled = Array.from({ length: n }, (_, i) => i * 2);
console.log("doubled", doubled.join(","), doubled.length);
console.log("names", Array.from({ length: 3 }, (_, i) => name(i)).join(","));
console.log("empty", Array.from({ length: 0 }, (_, i) => i).length);

const src: int32[] = [5, 6];
console.log("from length", Array.from({ length: src.length }, (_, i) => src[i] + 1).join(","), Array.from({ length: 1 }, () => 1).length);

const base = 10;
console.log("captured", Array.from({ length: 3 }, (_, i) => base + i).join(","));

const m = new Map<string, int32>();
m.set("k", 1);
console.log("map still", Array.from(src, (x) => x - 3).join(","), Array.from(m, ([k, v]) => k + v).join(","));
