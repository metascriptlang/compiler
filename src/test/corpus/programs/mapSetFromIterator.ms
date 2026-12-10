// @stdout: map 2 2 a:1,b:2
// @stdout: set 2 3,4
// @stdout: literal 2 2 b
// @stdout: chain 1 8,8
// @stdout: spread 1,2,3 0,1,2,3,9 6
function* pairs(): Iterator<[string, int32]> {
	yield ["a", 1];
	yield ["b", 2];
}

function* nums(): Iterator<int32> {
	yield 3;
	yield 3;
	yield 4;
}

const fromPairs = new Map(pairs());
const fromNums = new Set(nums());
console.log("map", fromPairs.size, fromPairs.get("b"), Array.from(fromPairs.entries(), ([k, v]) => `${k}:${v}`).join(","));
console.log("set", fromNums.size, Array.from(fromNums).join(","));

const literal = new Map([["p", 1], ["q", 2]]);
const keys = new Set(["b", "b", "c"]);
console.log("literal", literal.size, keys.size, keys.values().toArray()[0]);

const chained = new Set(nums().filter((x) => x > 3).map((x) => x * 2));
const big = new Map(fromPairs.entries().filter(([k, v]) => v > 1).map(([k, v]) => [k, v * 4] as [string, int32]));
console.log("chain", big.size, Array.from(chained).concat(Array.from(big.values())).join(","));

function* gen(): Iterator<int32> {
	yield 1;
	yield 2;
	yield 3;
}
function sum(...xs: int32[]): int32 {
	let t: int32 = 0;
	for (const x of xs) t += x;
	return t;
}
const a = [0, ...gen(), 9];
console.log("spread", [...gen()].join(","), a.join(","), sum(...gen()));
