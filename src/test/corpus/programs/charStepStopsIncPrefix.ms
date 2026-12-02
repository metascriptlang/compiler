// @exit: 1
// @stdout: kept 255
// @stdout: over- or underflow
// @xfail(danger): --danger drops the overflow check on C, so the char wraps in C instead of stopping
// note: `++c` read as a value on a char stops when the step leaves 0 .. 255 (above the range); a step onto the bound is kept.

function main(): void {
	let a = 254 as char;
	++a;
	console.log(`kept ${a as int32}`);
	let c = 255 as char;
	const stepped = ++c;
	console.log(`after ${stepped as int32}`);
}

main();
