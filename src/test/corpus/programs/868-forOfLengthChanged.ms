// @exit: 1
// @ledger-slack(int32_tArrayRefCell) 1
// @stdout: break finished 1, | rebind finished 1,2,3, | same-length rebind finished 1,2,3,
// @stdout: last visit 1
// @stdout: last visit 2
// @stdout: last visit 3
// @stdout: Error: unreachable: the length of the array changed while iterating over it
// note: for-of over an array checks the length after each element, the last one included, and stops the program when the body changed it, as Nim's items asserts for seq; a break leaves before the check. The loop used to fix the length once and then read past the end (C: index error, JS: undefined) or skip the pushed elements. Rebinding the iterated T[] variable leaves the loop on the array it started, as TypeScript's for-of holds it (NIM-REF TR-26); the loop used to read through the rebinding and raise, or mix the two arrays when their lengths matched (1,8,9). The stop after a continue, through a field and through a Vec has a program each (forOfLengthChangeAfterContinueStops, forOfFieldLengthChangeStops, forOfVecLengthChangeStops).

function last(): void {
	const arr: int32[] = [1, 2, 3];
	try {
		for (const x of arr) { console.log("last visit " + String(x)); if (x == 3) arr.push(4); }
	} catch (e) {
		console.log("last caught");
	}
}

function viaBreak(): string {
	const arr: int32[] = [1, 2, 3];
	let seen = "";
	try {
		for (const x of arr) { seen = seen + String(x) + ","; arr.push(9); break; }
	} catch (e) {
		return "break raised after " + seen;
	}
	return "break finished " + seen;
}

function rebind(): string {
	let arr: int32[] = [1, 2, 3];
	let seen = "";
	try {
		for (const x of arr) { seen = seen + String(x) + ","; arr = [7, 8, 9, 10]; }
	} catch (e) {
		return "rebind raised after " + seen;
	}
	return "rebind finished " + seen;
}

function sameLengthRebind(): string {
	let arr: int32[] = [1, 2, 3];
	let seen = "";
	try {
		for (const x of arr) { seen = seen + String(x) + ","; arr = [7, 8, 9]; }
	} catch (e) {
		return "same-length rebind raised after " + seen;
	}
	return "same-length rebind finished " + seen;
}

console.log([viaBreak(), rebind(), sameLengthRebind()].join(" | "));
last();
console.log("not reached");
