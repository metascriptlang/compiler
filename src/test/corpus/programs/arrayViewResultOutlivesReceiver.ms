// @stdout: 1,2,3 1,2,3 3,2,1 0,0,0
// note: the result of an array mutator is a view of its receiver, and a view that is stored, returned or passed on becomes an owned value: it stays valid after the receiver's variable is gone, after the temporary receiver of the statement is released, and after the function that sorted it returned. Run under SAN, a dangling view is a use-after-free.
class Holder { items: number[] = []; }

function keep(h: Holder): void {
	const tmp: number[] = [3, 1, 2];
	h.items = tmp.sort();
}

function make(): number[] {
	const tmp: number[] = [3, 1, 2];
	return tmp.sort();
}

function flip(a: number[]): number[] {
	return a.reverse();
}

function zero(a: number[]): number[] {
	const z = a.fill(0);
	return z;
}

const h = new Holder();
keep(h);
const made = make();
const src: number[] = [1, 2, 3];
const flipped = flip(src.slice());
const zeroed = zero(src.slice());
console.log(`${h.items.join(",")} ${made.join(",")} ${flipped.join(",")} ${zeroed.join(",")}`);
