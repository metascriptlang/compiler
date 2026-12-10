// @stdout: total 0,1,3,7
// @stdout: first
// @stdout: got A
// @stdout: end B
// @stdout: true
// @stdout: 10
// @stdout: inner got 1
// @stdout: 11
// @stdout: inner got 2
// @stdout: closed inner
// @stdout: 12
// @stdout: outer got 3
// @stdout: closed outer
// @stdout: true
// @stdout: a=none b=7
// @stdout: closed inner
// @stdout: closed outer
// @stdout: 1
// @stdout: plain resumed
function* total(): Generator<int32, void, int32> {
	let sum: int32 = 0;
	while (true) {
		const x: int32 = yield sum;
		sum += x;
	}
}

function* echo(): Generator<string, void, string> {
	const a: string = yield "first";
	const b: string = yield "got " + a;
	console.log("end " + b);
}

function* inner(): Generator<int32, void, int32> {
	try {
		const p: int32 = yield 10;
		console.log("inner got " + p);
		const q: int32 = yield 11;
		console.log("inner got " + q);
	} finally {
		console.log("closed inner");
	}
}

function* outer(): Generator<int32, void, int32> {
	try {
		yield* inner();
		const r: int32 = yield 12;
		console.log("outer got " + r);
	} finally {
		console.log("closed outer");
	}
}

function* optional(): Generator<int32, void, int32 | null> {
	const a: int32 | null = yield 1;
	const b: int32 | null = yield 2;
	console.log("a=" + (a == null ? "none" : "" + a) + " b=" + (b == null ? "none" : "" + b));
}

function* plain(): Generator<int32, void, null> {
	const seen = yield 1;
	console.log("plain resumed");
}

const g = total();
const sums: int32[] = [];
sums.push(g.next(100).value);
sums.push(g.next(1).value);
sums.push(g.next(2).value);
sums.push(g.next(4).value);
console.log("total " + sums.join(","));

const e = echo();
console.log(e.next("DISCARDED").value);
console.log(e.next("A").value);
console.log(e.next("B").done);

const w = outer();
console.log(w.next(0).value);
console.log(w.next(1).value);
console.log(w.next(2).value);
console.log(w.next(3).done);

const o = optional();
o.next(null);
o.next(null);
o.next(7);

const early = outer();
early.next(0);
if (early.return != null) early.return();

for (const v of plain()) console.log(v);
