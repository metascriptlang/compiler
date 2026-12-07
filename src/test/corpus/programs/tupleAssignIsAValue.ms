// @stdout: local 1 50
// @stdout: passed 1 2 | 9 2
// @stdout: returned 7 8 | 70 8
// @stdout: field 3 4 | 30 4
// note: a tuple is a value: writing a copy made by assignment, by passing it, by returning a module-level one or by reading it out of a struct field leaves the original alone (inbox 2026-10-19-raiser-copies-of-tuples-and-fixed-arrays-alias; the fixed-array half is sizedArrayAssignIsAValue)
struct Box { t: [int32, int32]; }

let held: [int32, int32] = [7, 8];

function bumped(t: [int32, int32]): [int32, int32] {
	let c = t;
	c[0] = 9;
	return c;
}

function keep(): [int32, int32] { return held; }

function main(): void {
	const t: [int32, int32] = [1, 2];
	let t2 = t;
	t2[0] = 50;
	console.log(`local ${t[0]} ${t2[0]}`);
	const b = bumped(t);
	console.log(`passed ${t[0]} ${t[1]} | ${b[0]} ${b[1]}`);
	let r = keep();
	r[0] = 70;
	console.log(`returned ${held[0]} ${held[1]} | ${r[0]} ${r[1]}`);
	const s: Box = { t: [3, 4] };
	let u = s.t;
	u[0] = 30;
	console.log(`field ${s.t[0]} ${s.t[1]} | ${u[0]} ${u[1]}`);
}
main();
