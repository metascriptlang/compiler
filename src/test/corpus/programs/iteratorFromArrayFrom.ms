// @stdout: iterator 2,4,6
// @stdout: array 1,2,3 11,12,13
// @stdout: copy 7,8 0,8 true
// @stdout: set 5,6 5,6 10,12
// @stdout: map x1,y2 x1,y2 2
// @stdout: pairs a1,b2
// @stdout: lazy built,m1,m2,f1,f2
// @stdout: first 1
function* gen(): Iterator<int32> {
	yield 1;
	yield 2;
	yield 3;
}

function* pairs(): Iterator<[string, int32]> {
	yield ["a", 1];
	yield ["b", 2];
}

const set = new Set<int32>();
set.add(5);
set.add(6);
const map = new Map<string, int32>();
map.set("x", 1);
map.set("y", 2);

console.log("iterator", Iterator.from(gen()).map((x) => x * 2).toArray().join(","));
console.log("array", Array.from(gen()).join(","), Array.from(gen(), (x) => x + 10).join(","));
const source: int32[] = [7, 8];
const copy = Array.from(source);
copy.push(9);
console.log("copy", source.join(","), Array.from(source, (x, i) => x * i).join(","), Iterator.from(source).toArray().length == 2);
console.log("set", Iterator.from(set).toArray().join(","), Array.from(set).join(","), Array.from(set, (x) => x * 2).join(","));
console.log("map", Array.from(map).map(([k, v]) => k + v).join(","), Array.from(map, ([k, v]) => k + v).join(","), Iterator.from(map).toArray().length);
console.log("pairs", Array.from(pairs()).map((p) => p[0] + p[1]).join(","));

const log: string[] = [];
function* traced(): Iterator<int32> {
	log.push("built");
	for (let i = 1; i <= 2; i++) yield i;
}
const mapped = Array.from(traced(), (x) => {
	log.push(`m${x}`);
	return x;
});
for (const x of mapped) log.push(`f${x}`);
console.log("lazy", log.join(","));
console.log("first", Iterator.from(gen()).find((x) => x > 0));
