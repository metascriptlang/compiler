// @stdout: gen=1,4,5,6,100,7, async=15567
// note: a labelled continue and break out of a for-of reach the loop they name when the loop body suspends, in a generator and in an async function.
function* gen(): Iterator<int32> {
	outer: for (const row of [[1, 2, 3], [4, 5, 6], [7, 8, 9]]) {
		for (const x of row) {
			if (x == 2) continue outer;
			if (x == 8) break outer;
			yield x;
		}
		yield 100;
	}
}

async function tick(x: int32): Promise<int32> { return x; }

async function run(): Promise<int32> {
	let acc: int32 = 0;
	outer: for (const row of [[1, 2, 3], [4, 5, 6], [7, 8, 9]]) {
		for (const x of row) {
			const v = await tick(x);
			if (v == 2) continue outer;
			if (v == 8) break outer;
			acc = acc * 10 + v;
		}
		acc = acc + 100;
	}
	return acc;
}

let out = "";
for (const v of gen()) { out = out + v.toString() + ","; }
const r = await run();
console.log(`gen=${out} async=${r}`);
