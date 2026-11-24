// A self-append of several parts (`s = s + a + b`, one in-place append of every part) reports the
// UTF-16 length and code units of its bytes whether the destination and each part carry a cached
// ASCII answer, carry none, are a literal, are empty, or are the destination itself.
//
// @stdout: fits len=12 bytes=13 last=1078
// @stdout: alias2 len=41 bytes=44 last=105

function id(s: string): string { return s; }

function grow(first: int32, count: int32): string {
	let s = "";
	for (let j: int32 = 0; j < count; j++) s += String.fromCharCode(first + (j % 26));
	return s;
}

function report(tag: string, s: string): void {
	console.log(tag + " len=" + s.length + " bytes=" + s.byteLength() + " last=" + s.charCodeAt(s.length - 1));
}

function main(): void {
	const uncheckedWide = ["ж", "z"].join("");
	const uncheckedAscii = ["a", "b"].join("");

	let fits = grow(97, 9);
	fits.length;
	fits = fits + id("q") + uncheckedWide + id("");
	report("fits0", fits);
	fits = grow(97, 9);
	fits.length;
	fits = fits + uncheckedAscii + ["ж"].join("");
	report("fits", fits);

	let ascii = grow(97, 9);
	ascii.length;
	ascii = ascii + uncheckedAscii + uncheckedAscii;
	report("ascii", ascii);
	console.log("ascii charAt " + ascii.charAt(10));

	let wideFirst = ["ж", "y"].join("");
	wideFirst = wideFirst + grow(97, 3) + grow(97, 3);
	report("wideFirst", wideFirst);

	let lit = "lit";
	lit = lit + uncheckedWide + "-";
	report("lit", lit);
	console.log("literal intact " + "lit".length);

	let empty = id("");
	empty = empty + uncheckedWide + grow(97, 2);
	report("empty", empty);

	let alias = grow(97, 9);
	alias.length;
	alias = alias + uncheckedWide + alias;
	report("alias", alias);
	alias = alias + "é" + alias;
	report("alias2", alias);

	let quiet = grow(97, 4);
	quiet = quiet + id("") + id("");
	report("quiet", quiet);

	let litAlias = "ab";
	litAlias = litAlias + "-" + litAlias;
	report("litAlias", litAlias);
}

main();
