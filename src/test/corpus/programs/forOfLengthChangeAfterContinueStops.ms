// @exit: 1
// @stdout: visit 1
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a continue in a for-of body still reaches the length check after the element, so a push before it stops the program (868-forOfLengthChanged has the cases that finish).

const arr: int32[] = [1, 2, 3];
try {
	for (const x of arr) {
		console.log("visit " + String(x));
		if (x == 1) { arr.push(9); continue; }
	}
} catch (e) {
	console.log("caught");
}
console.log("not reached");
