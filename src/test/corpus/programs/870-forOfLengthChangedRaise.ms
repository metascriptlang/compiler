// @exit: 1
// @stdout: string finished 97,98,99, | same-length string finished 97,98,99,
// @stdout: visit b
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: a length change of a for-of array is a failed run-time check, as an index out of bounds is: it stops the program with the length message, a `catch` around the loop does not see it, and nothing after it runs. A for-of over a string iterates the string it started with, as TS does, since a string cannot change in place. The loop used to read past the end or skip what was added.

function grownString(): string {
	let s = "abc";
	let seen = "";
	try {
		for (const ch of s) { seen = seen + String(ch.charCodeAt(0)) + ","; s = s + "d"; }
	} catch (e) {
		return "string raised after " + seen;
	}
	return "string finished " + seen;
}

function sameLengthString(): string {
	let s = "abc";
	let seen = "";
	try {
		for (const ch of s) { seen = seen + String(ch.charCodeAt(0)) + ","; s = "xyz"; }
	} catch (e) {
		return "same-length string raised after " + seen;
	}
	return "same-length string finished " + seen;
}

console.log(grownString() + " | " + sameLengthString());

const names: string[] = ["a", "b", "c"];
try {
	for (const n of names) {
		console.log("visit " + n);
		if (n == "b") names.pop();
	}
	console.log("not reached");
} catch (e) {
	console.log("caught " + e.message);
}
console.log("after the loop");
