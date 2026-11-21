// @maxrcops: 34000
// @stdout: sink-field 2000 2000 2000 2000 2000 2000 2000 2000
// note: a field of a parameter the routine owns (written sink, inferred sink, a sink struct passed by pointer, one declared in another module, a constructor's sink parameter) is moved out at its last read, as a local's is; a read with a later read of the same field copies, and a borrowed parameter's field copies so the caller's value stays whole.

import { Box, Big, hole, bigs, take, bigOwned, bigInferred } from "./owner";

struct H { b: Box; s: string }

const wholes: H[] = [];

function box(k: int32): Box {
	const b = new Box();
	b.n = k;
	return b;
}
function written(sink h: H): void { take(h.b); }
function inferred(h: H): void {
	wholes.push(h);
	take(h.b);
}
function big(sink h: Big): void { take(h.b); }
function twice(sink h: Big): void {
	take(h.b);
	take(h.b);
}
function borrowed(h: H): void { take(h.b); }
class Keeper {
	kept: Box;
	constructor(sink g: H) { this.kept = g.b; }
}

let nWritten = 0;
let nInferred = 0;
let nBig = 0;
let nTwice = 0;
let nBorrowed = 0;
let nKeeper = 0;
let nOwned = 0;
let nBigInferred = 0;
for (let k: int32 = 0; k < 2000; k++) {
	written({ b: box(k), s: "w" });
	nWritten += hole.pop()!.n == k ? 1 : 0;
	inferred({ b: box(k), s: "i" });
	const whole = wholes.pop()!;
	const got = hole.pop()!;
	nInferred += got === whole.b && got.n == k ? 1 : 0;
	big({ b: box(k), s: "b", a: 1, c: 2, d: 3, e: 4 });
	nBig += hole.pop()!.n == k ? 1 : 0;
	twice({ b: box(k), s: "t", a: 1, c: 2, d: 3, e: 4 });
	const second = hole.pop()!;
	const first = hole.pop()!;
	nTwice += first === second && second.n == k ? 1 : 0;
	const h: H = { b: box(k), s: "o" };
	borrowed(h);
	nBorrowed += hole.pop()! === h.b && h.b.n == k ? 1 : 0;
	const kp = new Keeper({ b: box(k), s: "k" });
	nKeeper += kp.kept.n == k ? 1 : 0;
	bigOwned({ b: box(k), s: "m", a: 1, c: 2, d: 3, e: 4 });
	nOwned += hole.pop()!.n == k ? 1 : 0;
	bigInferred({ b: box(k), s: "n", a: 1, c: 2, d: 3, e: 4 });
	const kept = bigs.pop()!;
	const taken = hole.pop()!;
	nBigInferred += taken === kept.b && taken.n == k ? 1 : 0;
}
console.log(`sink-field ${nWritten} ${nInferred} ${nBig} ${nTwice} ${nBorrowed} ${nKeeper} ${nOwned} ${nBigInferred}`);
