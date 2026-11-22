// Iterator.range yields start + step * k for k = 0, 1, ... until the value reaches end, and the
// sequence is the same whether the loop tests the value each turn or counts a trip count worked
// out once. Each line is count|first|last|sum of one range: integer steps both ways, 0.1 steps,
// a step landing on end, 2^52 and 2^53 starts, start == end, and 1.2 to 2.2 by 0.1, where
// (end - start) / step is 10.000000000000002 and the range still has 10 values.
//
// @stdout: up 5|0|4|10
// @stdout: down 5|5|1|15
// @stdout: by3 4|0|9|18
// @stdout: neg4 3|10|2|18
// @stdout: tenth 10|0|0.9|4.500000000000001
// @stdout: tenthInc 11|0|1|5.500000000000001
// @stdout: land 2|0|3|3
// @stdout: landInc 4|0|9|18
// @stdout: p52 4|4503599627370496|4503599627370499|18014398509481988
// @stdout: p52Inc 5|4503599627370496|4503599627370500|22517998136852490
// @stdout: p53 3|9007199254740992|9007199254740994|27021597764222976
// @stdout: eq 0|none|none|0
// @stdout: eqInc 1|3|3|3
// @stdout: zeroInc 1|3|3|3
// @stdout: back 4|1|0.3999999999999999|2.8
// @stdout: backInc 4|1|0.3999999999999999|2.8
// @stdout: off 10|1.2|2.1|16.5
// @stdout: offInc 11|1.2|2.2|18.7
// @stdout: off01 100|1.2|2.19|169.5
// @stdout: inf 1,2,3,4,5
// @stdout: infStart 9007199254740992,9007199254740994,9007199254740996
// @exit: 0

function sum(label: string, it: Iterator<number>): void {
	let n = 0;
	let first = "none";
	let last = "none";
	let total: number = 0;
	for (const x of it) {
		if (n == 0) first = x.toString();
		last = x.toString();
		total += x;
		n++;
	}
	console.log(`${label} ${n}|${first}|${last}|${total}`);
}

sum("up", Iterator.range(0, 5));
sum("down", Iterator.range(5, 0));
sum("by3", Iterator.range(0, 10, 3));
sum("neg4", Iterator.range(10, 0, -4));
sum("tenth", Iterator.range(0, 1, 0.1));
sum("tenthInc", Iterator.range(0, 1, { step: 0.1, inclusive: true }));
sum("land", Iterator.range(0, 6, 3));
sum("landInc", Iterator.range(0, 9, { step: 3, inclusive: true }));
sum("p52", Iterator.range(4503599627370496, 4503599627370500, 1));
sum("p52Inc", Iterator.range(4503599627370496, 4503599627370500, { step: 1, inclusive: true }));
sum("p53", Iterator.range(9007199254740992, 9007199254740996, 1));
sum("eq", Iterator.range(3, 3));
sum("eqInc", Iterator.range(3, 3, { inclusive: true }));
sum("zeroInc", Iterator.range(3, 3, { step: 0, inclusive: true }));
sum("back", Iterator.range(1, 0.3, -0.2));
sum("backInc", Iterator.range(1, 0.2, { step: -0.2, inclusive: true }));
sum("off", Iterator.range(1.2, 2.2, 0.1));
sum("offInc", Iterator.range(1.2, 2.2, { step: 0.1, inclusive: true }));
sum("off01", Iterator.range(1.2, 2.2, 0.01));
console.log(`inf ${Iterator.range(1, Infinity).take(5).toArray().join(",")}`);
console.log(`infStart ${Iterator.range(9007199254740992, Infinity, 2).take(3).toArray().join(",")}`);
