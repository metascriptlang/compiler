// @stdout: left
// @stdout: hit
// @stdout: miss
// @stdout: caught far
// @stdout: outer saw near
// @stdout: done at 1, caught at 7
// @stdout: left at step 2
// @stdout: left at step 1
// @stdout: counted, then far
// note: an && whose right operand makes a fresh string, inside a try, takes the catch on a raise, runs the finally on every way out, and hands a raise of the catch body to the try around it; a value stored before a raise is the one its catch or its finally reads

function pick(text: string, i: int32, word: string): string {
	try {
		if (text.charCodeAt(i) == word.charCodeAt(0) && word == text.slice(i, i + word.length)) return "hit";
		if (i > 2) throw new Error("far");
		return "miss";
	} catch (e) {
		if (i > 4) throw new Error("near");
		return "caught " + e.message;
	} finally {
		console.log("left");
	}
}

function nested(text: string, i: int32, word: string): string {
	try {
		return pick(text, i, word);
	} catch (e) {
		return "outer saw " + e.message;
	}
}

console.log(nested("a-ab", 2, "ab"));
console.log(nested("a-ab", 1, "ab"));
console.log(nested("a-abcd", 4, "ab"));
console.log(nested("a-abcdef", 6, "ab"));

function tally(i: int32): string {
	let step: int32 = 0;
	try {
		step = 7;
		if (i > 2) throw new Error("far");
		step = 1;
		return "done at " + String(step);
	} catch (e) {
		return "caught at " + String(step);
	}
}

function count(i: int32): string {
	let step: int32 = 0;
	try {
		step = 1;
		if (i > 2) throw new Error("far");
		step = 2;
		return "counted";
	} finally {
		console.log(`left at step ${step}`);
	}
}

function counted(i: int32): string {
	try {
		return count(i);
	} catch (e) {
		return e.message;
	}
}

console.log(`${tally(1)}, ${tally(3)}`);
const first = counted(1);
console.log(`${first}, then ${counted(3)}`);
