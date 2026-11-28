// note: toString(encoding, start, end) reads its range as Node v24 does (truncated, NaN as 0, a negative end empty, the encoding checked only for a non-empty range), and write(string, offset, length, encoding) refuses a bound that is not a finite integer in range.
// @stdout: toString(utf8, 0, 8) = "hié€!"
// @stdout: toString(utf8, 1, 3) = "i�"
// @stdout: toString(utf8, -1, 3) = "hi�"
// @stdout: toString(utf8, 2, -1) = ""
// @stdout: toString(utf8, 3, 2) = ""
// @stdout: toString(utf8, 8, 9) = ""
// @stdout: toString(utf8, 9, 10) = ""
// @stdout: toString(utf8, 0, 100) = "hié€!"
// @stdout: toString(utf8, 1.5, 4.5) = "ié"
// @stdout: toString(utf8, NaN, 4) = "hié"
// @stdout: toString(utf8, 2, NaN) = ""
// @stdout: toString(utf8, -Infinity, Infinity) = "hié€!"
// @stdout: toString(utf8, Infinity, 8) = ""
// @stdout: toString(utf8, 0, 0) = ""
// @stdout: toString(hex, 0, 8) = "6869c3a9e282ac21"
// @stdout: toString(hex, 1, 3) = "69c3"
// @stdout: toString(hex, -1, 3) = "6869c3"
// @stdout: toString(hex, 2, -1) = ""
// @stdout: toString(hex, 3, 2) = ""
// @stdout: toString(hex, 8, 9) = ""
// @stdout: toString(hex, 9, 10) = ""
// @stdout: toString(hex, 0, 100) = "6869c3a9e282ac21"
// @stdout: toString(hex, 1.5, 4.5) = "69c3a9"
// @stdout: toString(hex, NaN, 4) = "6869c3a9"
// @stdout: toString(hex, 2, NaN) = ""
// @stdout: toString(hex, -Infinity, Infinity) = "6869c3a9e282ac21"
// @stdout: toString(hex, Infinity, 8) = ""
// @stdout: toString(hex, 0, 0) = ""
// @stdout: toString(base64, 0, 8) = "aGnDqeKCrCE="
// @stdout: toString(base64, 1, 3) = "acM="
// @stdout: toString(base64, -1, 3) = "aGnD"
// @stdout: toString(base64, 2, -1) = ""
// @stdout: toString(base64, 3, 2) = ""
// @stdout: toString(base64, 8, 9) = ""
// @stdout: toString(base64, 9, 10) = ""
// @stdout: toString(base64, 0, 100) = "aGnDqeKCrCE="
// @stdout: toString(base64, 1.5, 4.5) = "acOp"
// @stdout: toString(base64, NaN, 4) = "aGnDqQ=="
// @stdout: toString(base64, 2, NaN) = ""
// @stdout: toString(base64, -Infinity, Infinity) = "aGnDqeKCrCE="
// @stdout: toString(base64, Infinity, 8) = ""
// @stdout: toString(base64, 0, 0) = ""
// @stdout: toString(base64url, 0, 8) = "aGnDqeKCrCE"
// @stdout: toString(base64url, 1, 3) = "acM"
// @stdout: toString(base64url, -1, 3) = "aGnD"
// @stdout: toString(base64url, 2, -1) = ""
// @stdout: toString(base64url, 3, 2) = ""
// @stdout: toString(base64url, 8, 9) = ""
// @stdout: toString(base64url, 9, 10) = ""
// @stdout: toString(base64url, 0, 100) = "aGnDqeKCrCE"
// @stdout: toString(base64url, 1.5, 4.5) = "acOp"
// @stdout: toString(base64url, NaN, 4) = "aGnDqQ"
// @stdout: toString(base64url, 2, NaN) = ""
// @stdout: toString(base64url, -Infinity, Infinity) = "aGnDqeKCrCE"
// @stdout: toString(base64url, Infinity, 8) = ""
// @stdout: toString(base64url, 0, 0) = ""
// @stdout: toString(latin1, 0, 8) = "hiÃ©â¬!"
// @stdout: toString(latin1, 1, 3) = "iÃ"
// @stdout: toString(latin1, -1, 3) = "hiÃ"
// @stdout: toString(latin1, 2, -1) = ""
// @stdout: toString(latin1, 3, 2) = ""
// @stdout: toString(latin1, 8, 9) = ""
// @stdout: toString(latin1, 9, 10) = ""
// @stdout: toString(latin1, 0, 100) = "hiÃ©â¬!"
// @stdout: toString(latin1, 1.5, 4.5) = "iÃ©"
// @stdout: toString(latin1, NaN, 4) = "hiÃ©"
// @stdout: toString(latin1, 2, NaN) = ""
// @stdout: toString(latin1, -Infinity, Infinity) = "hiÃ©â¬!"
// @stdout: toString(latin1, Infinity, 8) = ""
// @stdout: toString(latin1, 0, 0) = ""
// @stdout: toString(ascii, 0, 8) = "hiC)b\u0002,!"
// @stdout: toString(ascii, 1, 3) = "iC"
// @stdout: toString(ascii, -1, 3) = "hiC"
// @stdout: toString(ascii, 2, -1) = ""
// @stdout: toString(ascii, 3, 2) = ""
// @stdout: toString(ascii, 8, 9) = ""
// @stdout: toString(ascii, 9, 10) = ""
// @stdout: toString(ascii, 0, 100) = "hiC)b\u0002,!"
// @stdout: toString(ascii, 1.5, 4.5) = "iC)"
// @stdout: toString(ascii, NaN, 4) = "hiC)"
// @stdout: toString(ascii, 2, NaN) = ""
// @stdout: toString(ascii, -Infinity, Infinity) = "hiC)b\u0002,!"
// @stdout: toString(ascii, Infinity, 8) = ""
// @stdout: toString(ascii, 0, 0) = ""
// @stdout: toString(utf16le, 0, 8) = "楨꧃苢↬"
// @stdout: toString(utf16le, 1, 3) = "썩"
// @stdout: toString(utf16le, -1, 3) = "楨"
// @stdout: toString(utf16le, 2, -1) = ""
// @stdout: toString(utf16le, 3, 2) = ""
// @stdout: toString(utf16le, 8, 9) = ""
// @stdout: toString(utf16le, 9, 10) = ""
// @stdout: toString(utf16le, 0, 100) = "楨꧃苢↬"
// @stdout: toString(utf16le, 1.5, 4.5) = "썩"
// @stdout: toString(utf16le, NaN, 4) = "楨꧃"
// @stdout: toString(utf16le, 2, NaN) = ""
// @stdout: toString(utf16le, -Infinity, Infinity) = "楨꧃苢↬"
// @stdout: toString(utf16le, Infinity, 8) = ""
// @stdout: toString(utf16le, 0, 0) = ""
// @stdout: toString(ucs2, 0, 8) = "楨꧃苢↬"
// @stdout: toString(ucs2, 1, 3) = "썩"
// @stdout: toString(ucs2, -1, 3) = "楨"
// @stdout: toString(ucs2, 2, -1) = ""
// @stdout: toString(ucs2, 3, 2) = ""
// @stdout: toString(ucs2, 8, 9) = ""
// @stdout: toString(ucs2, 9, 10) = ""
// @stdout: toString(ucs2, 0, 100) = "楨꧃苢↬"
// @stdout: toString(ucs2, 1.5, 4.5) = "썩"
// @stdout: toString(ucs2, NaN, 4) = "楨꧃"
// @stdout: toString(ucs2, 2, NaN) = ""
// @stdout: toString(ucs2, -Infinity, Infinity) = "楨꧃苢↬"
// @stdout: toString(ucs2, Infinity, 8) = ""
// @stdout: toString(ucs2, 0, 0) = ""
// @stdout: toString(binary, 0, 8) = "hiÃ©â¬!"
// @stdout: toString(binary, 1, 3) = "iÃ"
// @stdout: toString(binary, -1, 3) = "hiÃ"
// @stdout: toString(binary, 2, -1) = ""
// @stdout: toString(binary, 3, 2) = ""
// @stdout: toString(binary, 8, 9) = ""
// @stdout: toString(binary, 9, 10) = ""
// @stdout: toString(binary, 0, 100) = "hiÃ©â¬!"
// @stdout: toString(binary, 1.5, 4.5) = "iÃ©"
// @stdout: toString(binary, NaN, 4) = "hiÃ©"
// @stdout: toString(binary, 2, NaN) = ""
// @stdout: toString(binary, -Infinity, Infinity) = "hiÃ©â¬!"
// @stdout: toString(binary, Infinity, 8) = ""
// @stdout: toString(binary, 0, 0) = ""
// @stdout: toString(UTF-8, 0, 8) = "hié€!"
// @stdout: toString(UTF-8, 1, 3) = "i�"
// @stdout: toString(UTF-8, -1, 3) = "hi�"
// @stdout: toString(UTF-8, 2, -1) = ""
// @stdout: toString(UTF-8, 3, 2) = ""
// @stdout: toString(UTF-8, 8, 9) = ""
// @stdout: toString(UTF-8, 9, 10) = ""
// @stdout: toString(UTF-8, 0, 100) = "hié€!"
// @stdout: toString(UTF-8, 1.5, 4.5) = "ié"
// @stdout: toString(UTF-8, NaN, 4) = "hié"
// @stdout: toString(UTF-8, 2, NaN) = ""
// @stdout: toString(UTF-8, -Infinity, Infinity) = "hié€!"
// @stdout: toString(UTF-8, Infinity, 8) = ""
// @stdout: toString(UTF-8, 0, 0) = ""
// @stdout: toString(nope, 0, 8) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, 1, 3) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, -1, 3) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, 2, -1) = ""
// @stdout: toString(nope, 3, 2) = ""
// @stdout: toString(nope, 8, 9) = ""
// @stdout: toString(nope, 9, 10) = ""
// @stdout: toString(nope, 0, 100) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, 1.5, 4.5) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, NaN, 4) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, 2, NaN) = ""
// @stdout: toString(nope, -Infinity, Infinity) = throws TypeError: Unknown encoding: nope
// @stdout: toString(nope, Infinity, 8) = ""
// @stdout: toString(nope, 0, 0) = ""
// @stdout: write("abcé", 0, 6, utf8) = 5 [97,98,99,195,169,0]
// @stdout: write("abcé", 2, 6, utf8) = 3 [0,0,97,98,99,0]
// @stdout: write("abcé", 2, 2, utf8) = 2 [0,0,97,98,0,0]
// @stdout: write("abcé", 5, 6, utf8) = 1 [0,0,0,0,0,97]
// @stdout: write("abcé", 6, 0, utf8) = 0 [0,0,0,0,0,0]
// @stdout: write("abcé", 6, 6, utf8) = 0 [0,0,0,0,0,0]
// @stdout: write("abcé", 7, 0, utf8) = throws RangeError: The value of "offset" is out of range. It must be >= 0 && <= 6. Received 7 [0,0,0,0,0,0]
// @stdout: write("abcé", -1, 2, utf8) = throws RangeError: The value of "offset" is out of range. It must be >= 0 && <= 6. Received -1 [0,0,0,0,0,0]
// @stdout: write("abcé", 0, -1, utf8) = throws RangeError: The value of "length" is out of range. It must be >= 0 && <= 6. Received -1 [0,0,0,0,0,0]
// @stdout: write("abcé", 0, 7, utf8) = throws RangeError: The value of "length" is out of range. It must be >= 0 && <= 6. Received 7 [0,0,0,0,0,0]
// @stdout: write("abcé", 1.5, 2, utf8) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received 1.5 [0,0,0,0,0,0]
// @stdout: write("abcé", 0, 2.5, utf8) = throws RangeError: The value of "length" is out of range. It must be an integer. Received 2.5 [0,0,0,0,0,0]
// @stdout: write("abcé", NaN, 2, utf8) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received NaN [0,0,0,0,0,0]
// @stdout: write("abcé", 0, NaN, utf8) = throws RangeError: The value of "length" is out of range. It must be an integer. Received NaN [0,0,0,0,0,0]
// @stdout: write("abcé", Infinity, 1, utf8) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received Infinity [0,0,0,0,0,0]
// @stdout: write("", 1, 4, utf8) = 0 [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, utf8) = 2 [0,97,98,0,0,0]
// @stdout: write("é€", 1, 4, utf8) = 2 [0,195,169,0,0,0]
// @stdout: write("6162zz63", 1, 4, utf8) = 4 [0,54,49,54,50,0]
// @stdout: write("YWJj", 1, 4, utf8) = 4 [0,89,87,74,106,0]
// @stdout: write("\ud800z", 1, 4, utf8) = 4 [0,239,191,189,122,0]
// @stdout: write("", 1, 4, hex) = 0 [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, hex) = 1 [0,171,0,0,0,0]
// @stdout: write("é€", 1, 4, hex) = 0 [0,0,0,0,0,0]
// @stdout: write("6162zz63", 1, 4, hex) = 2 [0,97,98,0,0,0]
// @stdout: write("YWJj", 1, 4, hex) = 0 [0,0,0,0,0,0]
// @stdout: write("\ud800z", 1, 4, hex) = 0 [0,0,0,0,0,0]
// @stdout: write("", 1, 4, base64) = 0 [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, base64) = 1 [0,105,0,0,0,0]
// @stdout: write("é€", 1, 4, base64) = 0 [0,0,0,0,0,0]
// @stdout: write("6162zz63", 1, 4, base64) = 4 [0,235,94,182,207,0]
// @stdout: write("YWJj", 1, 4, base64) = 3 [0,97,98,99,0,0]
// @stdout: write("\ud800z", 1, 4, base64) = 0 [0,0,0,0,0,0]
// @stdout: write("", 1, 4, latin1) = 0 [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, latin1) = 2 [0,97,98,0,0,0]
// @stdout: write("é€", 1, 4, latin1) = 2 [0,233,172,0,0,0]
// @stdout: write("6162zz63", 1, 4, latin1) = 4 [0,54,49,54,50,0]
// @stdout: write("YWJj", 1, 4, latin1) = 4 [0,89,87,74,106,0]
// @stdout: write("\ud800z", 1, 4, latin1) = 2 [0,0,122,0,0,0]
// @stdout: write("", 1, 4, ascii) = 0 [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, ascii) = 2 [0,97,98,0,0,0]
// @stdout: write("é€", 1, 4, ascii) = 2 [0,233,172,0,0,0]
// @stdout: write("6162zz63", 1, 4, ascii) = 4 [0,54,49,54,50,0]
// @stdout: write("YWJj", 1, 4, ascii) = 4 [0,89,87,74,106,0]
// @stdout: write("\ud800z", 1, 4, ascii) = 2 [0,0,122,0,0,0]
// @stdout: write("", 1, 4, utf16le) = 0 [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, utf16le) = 4 [0,97,0,98,0,0]
// @stdout: write("é€", 1, 4, utf16le) = 4 [0,233,0,172,32,0]
// @stdout: write("6162zz63", 1, 4, utf16le) = 4 [0,54,0,49,0,0]
// @stdout: write("YWJj", 1, 4, utf16le) = 4 [0,89,0,87,0,0]
// @stdout: write("\ud800z", 1, 4, utf16le) = 4 [0,0,216,122,0,0]
// @stdout: write("", 1, 4, nope) = throws TypeError: Unknown encoding: nope [0,0,0,0,0,0]
// @stdout: write("ab", 1, 4, nope) = throws TypeError: Unknown encoding: nope [0,0,0,0,0,0]
// @stdout: write("é€", 1, 4, nope) = throws TypeError: Unknown encoding: nope [0,0,0,0,0,0]
// @stdout: write("6162zz63", 1, 4, nope) = throws TypeError: Unknown encoding: nope [0,0,0,0,0,0]
// @stdout: write("YWJj", 1, 4, nope) = throws TypeError: Unknown encoding: nope [0,0,0,0,0,0]
// @stdout: write("\ud800z", 1, 4, nope) = throws TypeError: Unknown encoding: nope [0,0,0,0,0,0]

function thrown(error: Error): string {
	const kind = error instanceof RangeError ? "RangeError" : error instanceof TypeError ? "TypeError" : "Error";
	return `throws ${kind}: ${error.message}`;
}

function cell(f: () => string): string {
	try {
		return f();
	} catch (error) {
		return thrown(error as Error);
	}
}

const text = Buffer.fromArray([104, 105, 0xC3, 0xA9, 0xE2, 0x82, 0xAC, 33]);
const ENCODINGS: string[] = ["utf8", "hex", "base64", "base64url", "latin1", "ascii", "utf16le", "ucs2", "binary", "UTF-8", "nope"];
const RANGES: number[][] = [[0, 8], [1, 3], [-1, 3], [2, -1], [3, 2], [8, 9], [9, 10], [0, 100], [1.5, 4.5], [NaN, 4], [2, NaN], [-Infinity, Infinity], [Infinity, 8], [0, 0]];
for (const encoding of ENCODINGS) {
	for (const range of RANGES) {
		console.log(`toString(${encoding}, ${range[0]}, ${range[1]}) = ${cell(() => JSON.stringify(text.toStringEncoded(encoding, range[0], range[1])))}`);
	}
}

function writeInto(str: string, offset: number, length: number, encoding: string): string {
	const out = Buffer.fromArray([0, 0, 0, 0, 0, 0]);
	const written = cell(() => `${out.write(str, offset, length, encoding)}`);
	return `${written} [${out.join(",")}]`;
}
const WRITES: number[][] = [[0, 6], [2, 6], [2, 2], [5, 6], [6, 0], [6, 6], [7, 0], [-1, 2], [0, -1], [0, 7], [1.5, 2], [0, 2.5], [NaN, 2], [0, NaN], [Infinity, 1]];
for (const args of WRITES) {
	console.log(`write("abcé", ${args[0]}, ${args[1]}, utf8) = ${writeInto("abcé", args[0], args[1], "utf8")}`);
}
for (const encoding of ["utf8", "hex", "base64", "latin1", "ascii", "utf16le", "nope"]) {
	for (const str of ["", "ab", "é€", "6162zz63", "YWJj", "\ud800z"]) {
		console.log(`write(${JSON.stringify(str)}, 1, 4, ${encoding}) = ${writeInto(str, 1, 4, encoding)}`);
	}
}
