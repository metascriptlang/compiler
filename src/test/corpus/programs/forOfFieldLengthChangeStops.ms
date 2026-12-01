// @exit: 1
// @stdout: visit 1
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a for-of over a class field checks the field array's length after each element, so a pop through the field stops the program (868-forOfLengthChanged has the cases that finish).

class Bag { items: int32[]; constructor() { this.items = [1, 2, 3]; } }

const b = new Bag();
try {
	for (const x of b.items) { console.log("visit " + String(x)); b.items.pop(); }
} catch (e) {
	console.log("caught");
}
console.log("not reached");
