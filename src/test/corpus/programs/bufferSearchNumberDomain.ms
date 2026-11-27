// @stdout: search numbers ok
// @skip-js: the js Buffer is an Array, whose indexOf compares the value as is instead of searching for its byte
// note: a byte search reads its value as Node does, the low byte of the value truncated (NaN, an infinity and a whole multiple of 256 search for 0, wide values wrap), and reads a NaN offset as the start of its direction and an offset past the end as the end, with no RangeError.

function check(name: string, ok: boolean): boolean {
	if (!ok) console.log("FAIL " + name);
	return ok;
}

function main(): void {
	let ok = true;
	const hay = Buffer.fromArray([0, 3, 4, 252, 255, 7, 0]);
	const empty = Buffer.alloc(0);
	const wide: number = 9007199254740996;

	ok = check("valueNonFinite", hay.indexOf(NaN, 1) == 6 && hay.indexOf(Infinity, 1) == 6 && hay.indexOf(-Infinity, 1) == 6) && ok;
	ok = check("valueWide", hay.indexOf(wide, 0) == 2 && hay.indexOf(-wide, 0) == 3 && hay.indexOf(1e300, 1) == 6 && hay.indexOf(-1e300, 1) == 6) && ok;
	ok = check("valueWraps", hay.indexOf(263, 0) == 5 && hay.indexOf(-1, 0) == 4 && hay.indexOf(4294967300, 0) == 2 && hay.indexOf(3.9, 0) == 1 && hay.indexOf(-0.5, 1) == 6) && ok;
	ok = check("lastValue", hay.lastIndexOf(NaN, 5) == 0 && hay.lastIndexOf(Infinity, 6) == 6 && hay.lastIndexOf(wide, 6) == 2 && hay.lastIndexOf(-wide, 6) == 3 && hay.lastIndexOf(263, 6) == 5 && hay.lastIndexOf(1e300, 5) == 0) && ok;
	ok = check("includesValue", hay.includes(Infinity, 1) && hay.includes(-1e300, 1) && !hay.includes(NaN, 7)) && ok;

	ok = check("offsetNaN", hay.indexOf(7, NaN) == 5 && hay.indexOf(0, NaN) == 0 && hay.lastIndexOf(0, NaN) == 6 && hay.lastIndexOf(3, NaN) == 1) && ok;
	ok = check("offsetPastEnd", hay.indexOf(0, Infinity) == -1 && hay.indexOf(0, 1e300) == -1 && hay.indexOf(0, 9007199254740992) == -1 && !hay.includes(0, Infinity)) && ok;
	ok = check("lastOffsetPastEnd", hay.lastIndexOf(0, Infinity) == 6 && hay.lastIndexOf(3, 1e300) == 1 && hay.lastIndexOf(4, 9007199254740992) == 2) && ok;
	ok = check("offsetFraction", hay.indexOf(0, 6.5) == 6 && hay.lastIndexOf(0, 2.5) == 0 && hay.indexOf(0, -Infinity) == 0) && ok;
	ok = check("emptyNonFinite", empty.indexOf(NaN, NaN) == -1 && empty.lastIndexOf(Infinity, Infinity) == -1 && !empty.includes(0, NaN)) && ok;

	console.log(ok ? "search numbers ok" : "search numbers FAILED");
}

main();
