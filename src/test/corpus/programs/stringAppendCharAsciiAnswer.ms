// Appending a one-byte literal (`s += "x"`) where the destination must grow or copy reports the
// UTF-16 length of its bytes whether the destination carries a cached ASCII answer, carries none,
// is a non-ASCII literal, or is empty.
//
// @stdout: unchecked len=3 bytes=4 last=120
// @stdout: literal len=2 bytes=3 last=113

function grow(first: int32, count: int32): string {
	let s = "";
	for (let j: int32 = 0; j < count; j++) s += String.fromCharCode(first + (j % 26));
	return s;
}

function report(tag: string, s: string): void {
	console.log(tag + " len=" + s.length + " bytes=" + s.byteLength() + " last=" + s.charCodeAt(s.length - 1));
}

function main(): void {
	let unchecked = ["ж", "z"].join("");
	unchecked += "x";
	report("unchecked", unchecked);

	let literal = "ж";
	literal += "q";
	report("literal", literal);

	let empty = "";
	empty += "a";
	empty += "b";
	report("empty", empty);

	let ascii = grow(97, 4);
	ascii.length;
	for (let i = 0; i < 9; i++) ascii += "z";
	report("ascii", ascii);
	console.log("ascii charAt " + ascii.charAt(5));

	let uncheckedAscii = ["a", "b"].join("");
	uncheckedAscii += "c";
	uncheckedAscii += "é";
	report("uncheckedAscii", uncheckedAscii);

	let known = grow(0x430, 3);
	known.length;
	for (let i = 0; i < 6; i++) known += "y";
	report("known", known);
}

main();
