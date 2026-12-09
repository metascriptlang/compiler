// @stdout: maxBy 10 -1
// @stdout: expr 99
// @stdout: map 6 22.5
// An arrow whose result is an exact widening of the slot's type (int32 into a number comparator or a float64 stage) runs in the loop on C and
// stays a closure on JS with the same printed result.
function* gen(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) yield i;
}

function maxByBlock(n: int32): number {
	const m = gen(n).map((x) => x * 7 % 11).maxBy((a, b) => { return a - b; });
	return m == null ? -1 : m;
}

function maxByExpr(n: int32): number {
	const m = gen(n).maxBy((a, b) => a - b);
	return m == null ? -1 : m;
}

function mapFloat(n: int32, k: int32): number {
	return gen(n).map<int32, float64>((x) => x * k).filter((x) => { return x > 3; }).count();
}

function mapHalf(n: int32): number {
	let t: number = 0;
	for (const v of gen(n).map<int32, float64>((x) => x * 0.5)) t += v;
	return t;
}

console.log("maxBy", maxByBlock(100), maxByBlock(0));
console.log("expr", maxByExpr(100));
console.log("map", mapFloat(10, 1), mapHalf(10));
