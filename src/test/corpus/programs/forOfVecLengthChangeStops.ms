// @exit: 1
// @stdout: visit 1
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a for-of over a Vec checks its length after each element as over an array, so a pop stops the program (868-forOfLengthChanged has the cases that finish).

let v: Vec<int32> = [1, 2, 3];
try {
	for (const x of v) { console.log("visit " + String(x)); v.pop(); }
} catch (e) {
	console.log("caught");
}
console.log("not reached");
