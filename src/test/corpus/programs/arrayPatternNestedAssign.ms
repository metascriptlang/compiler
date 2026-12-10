// @stdout: closed rows
// @stdout: assign 1 5 6 7
// @stdout: closed inner
// @stdout: assign nested iterator 1 2 3
function* rows(): Iterator<int32[]> {
	try {
		yield [1];
		yield [5, 6];
		yield [7];
	} finally {
		console.log("closed rows");
	}
}

function* threes(): Iterator<int32> {
	try {
		yield 1;
		yield 2;
		yield 3;
	} finally {
		console.log("closed inner");
	}
}

function* wrapped(): Iterator<Iterator<int32>> {
	yield threes();
}

let first: int32[] = [];
let x = 0;
let y = 0;
let z = 0;
[first, [x, y], [z]] = rows();
console.log("assign", first[0], x, y, z);

let p = 0;
let q = 0;
let r = 0;
[[p, q, r]] = wrapped();
console.log("assign nested iterator", p, q, r);
