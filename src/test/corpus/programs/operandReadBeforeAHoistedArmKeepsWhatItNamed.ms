// @stdout: 101
// @stdout: 202
// @stdout: 305
// @stdout: 403
// @stdout: 5
// @stdout: 501
class Box {
	v: int32;
	constructor(v: int32) { this.v = v; }
}
function pick(a: Box, n: int32): int32 { return a.v * 100 + n; }
function swapIn(ref b: Box): int32 { b = new Box(9); return 1; }
function bump(this ref b: Box): int32 { b = new Box(7); return 3; }

function run(c: boolean, sw: (ref b: Box) => int32): void {
	let b1 = new Box(1);
	console.log(pick(b1, c ? swapIn(b1) : 0));
	let b2 = new Box(2);
	const reset = (): int32 => { b2 = new Box(8); return 2; };
	console.log(pick(b2, c ? reset() : 0));
	let b3 = new Box(3);
	console.log(pick(b3, c ? 5 : 0));
	let b4 = new Box(4);
	console.log(pick(b4, c ? b4.bump() : 0));
	let n = 5;
	const setN = (): int32 => { n = 50; return 0; };
	console.log(n + (c ? setN() : 1));
	let b5 = new Box(5);
	console.log(pick(b5, c ? sw(b5) : 0));
}
run(true, swapIn);
