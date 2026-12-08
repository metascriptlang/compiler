// note: fill, fillByte, fillString and fillBuffer give Node v24's result: an offset outside 0..kMaxLength or an end outside 0..length is a RangeError, offset >= end writes nothing, an empty string fills zeros, a string or Buffer that decodes to no byte is a TypeError; kMaxLength is Buffer's int32 bound (NIM-REF RT-43).
// @stdout: fill(7, -1) = throws RangeError: The value of "offset" is out of range. It must be >= 0 && <= 2147483647. Received -1 [9,9,9,9,9]
// @stdout: fillByte(7, -1, 5) = throws RangeError: The value of "offset" is out of range. It must be >= 0 && <= 2147483647. Received -1 [9,9,9,9,9]
// @stdout: fill(7, 0) = 7,7,7,7,7
// @stdout: fillByte(7, 0, 5) = 7,7,7,7,7
// @stdout: fill(7, 1) = 9,7,7,7,7
// @stdout: fillByte(7, 1, 5) = 9,7,7,7,7
// @stdout: fill(7, 1.5) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received 1.5 [9,9,9,9,9]
// @stdout: fillByte(7, 1.5, 5) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received 1.5 [9,9,9,9,9]
// @stdout: fill(7, 2) = 9,9,7,7,7
// @stdout: fillByte(7, 2, 5) = 9,9,7,7,7
// @stdout: fill(7, 4) = 9,9,9,9,7
// @stdout: fillByte(7, 4, 5) = 9,9,9,9,7
// @stdout: fill(7, 5) = 9,9,9,9,9
// @stdout: fillByte(7, 5, 5) = 9,9,9,9,9
// @stdout: fill(7, 6) = 9,9,9,9,9
// @stdout: fillByte(7, 6, 5) = 9,9,9,9,9
// @stdout: fill(7, 100) = 9,9,9,9,9
// @stdout: fillByte(7, 100, 5) = 9,9,9,9,9
// @stdout: fill(7, NaN) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received NaN [9,9,9,9,9]
// @stdout: fillByte(7, NaN, 5) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received NaN [9,9,9,9,9]
// @stdout: fill(7, Infinity) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received Infinity [9,9,9,9,9]
// @stdout: fillByte(7, Infinity, 5) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received Infinity [9,9,9,9,9]
// @stdout: fill(7, -Infinity) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received -Infinity [9,9,9,9,9]
// @stdout: fillByte(7, -Infinity, 5) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received -Infinity [9,9,9,9,9]
// @stdout: fill(7, 1, -1) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received -1 [9,9,9,9,9]
// @stdout: fillByte(7, 1, -1) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received -1 [9,9,9,9,9]
// @stdout: fill(7, 1, 0) = 9,9,9,9,9
// @stdout: fillByte(7, 1, 0) = 9,9,9,9,9
// @stdout: fill(7, 1, 1) = 9,9,9,9,9
// @stdout: fillByte(7, 1, 1) = 9,9,9,9,9
// @stdout: fill(7, 1, 1.5) = throws RangeError: The value of "end" is out of range. It must be an integer. Received 1.5 [9,9,9,9,9]
// @stdout: fillByte(7, 1, 1.5) = throws RangeError: The value of "end" is out of range. It must be an integer. Received 1.5 [9,9,9,9,9]
// @stdout: fill(7, 1, 2) = 9,7,9,9,9
// @stdout: fillByte(7, 1, 2) = 9,7,9,9,9
// @stdout: fill(7, 1, 4) = 9,7,7,7,9
// @stdout: fillByte(7, 1, 4) = 9,7,7,7,9
// @stdout: fill(7, 1, 5) = 9,7,7,7,7
// @stdout: fillByte(7, 1, 5) = 9,7,7,7,7
// @stdout: fill(7, 1, 6) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received 6 [9,9,9,9,9]
// @stdout: fillByte(7, 1, 6) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received 6 [9,9,9,9,9]
// @stdout: fill(7, 1, 100) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received 100 [9,9,9,9,9]
// @stdout: fillByte(7, 1, 100) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received 100 [9,9,9,9,9]
// @stdout: fill(7, 1, NaN) = throws RangeError: The value of "end" is out of range. It must be an integer. Received NaN [9,9,9,9,9]
// @stdout: fillByte(7, 1, NaN) = throws RangeError: The value of "end" is out of range. It must be an integer. Received NaN [9,9,9,9,9]
// @stdout: fill(7, 1, Infinity) = throws RangeError: The value of "end" is out of range. It must be an integer. Received Infinity [9,9,9,9,9]
// @stdout: fillByte(7, 1, Infinity) = throws RangeError: The value of "end" is out of range. It must be an integer. Received Infinity [9,9,9,9,9]
// @stdout: fill(7, 1, -Infinity) = throws RangeError: The value of "end" is out of range. It must be an integer. Received -Infinity [9,9,9,9,9]
// @stdout: fillByte(7, 1, -Infinity) = throws RangeError: The value of "end" is out of range. It must be an integer. Received -Infinity [9,9,9,9,9]
// @stdout: fill(7, 3, 1) = 9,9,9,9,9
// @stdout: fill(7) = 7,7,7,7,7
// @stdout: fill(258, 1, 3) = 9,2,2,9,9
// @stdout: fillByte(258, 1, 3) = 9,2,2,9,9
// @stdout: fill(-1, 1, 3) = 9,255,255,9,9
// @stdout: fillByte(-1, 1, 3) = 9,255,255,9,9
// @stdout: fill(2.7, 1, 3) = 9,2,2,9,9
// @stdout: fillByte(2.7, 1, 3) = 9,2,2,9,9
// @stdout: fill(-0.5, 1, 3) = 9,0,0,9,9
// @stdout: fillByte(-0.5, 1, 3) = 9,0,0,9,9
// @stdout: fill(NaN, 1, 3) = 9,0,0,9,9
// @stdout: fillByte(NaN, 1, 3) = 9,0,0,9,9
// @stdout: fill(Infinity, 1, 3) = 9,0,0,9,9
// @stdout: fillByte(Infinity, 1, 3) = 9,0,0,9,9
// @stdout: fill(1e+300, 1, 3) = 9,0,0,9,9
// @stdout: fillByte(1e+300, 1, 3) = 9,0,0,9,9
// @stdout: fillString("ab", 0, 5, utf8) = 97,98,97,98,97
// @stdout: fillBuffer([1,2], 0, 5) = 1,2,1,2,1
// @stdout: fillString("ab", 1, 4, utf8) = 9,97,98,97,9
// @stdout: fillBuffer([1,2], 1, 4) = 9,1,2,1,9
// @stdout: fillString("ab", -1, 5, utf8) = throws RangeError: The value of "offset" is out of range. It must be >= 0 && <= 2147483647. Received -1 [9,9,9,9,9]
// @stdout: fillBuffer([1,2], -1, 5) = throws RangeError: The value of "offset" is out of range. It must be >= 0 && <= 2147483647. Received -1 [9,9,9,9,9]
// @stdout: fillString("ab", 1, 6, utf8) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received 6 [9,9,9,9,9]
// @stdout: fillBuffer([1,2], 1, 6) = throws RangeError: The value of "end" is out of range. It must be >= 0 && <= 5. Received 6 [9,9,9,9,9]
// @stdout: fillString("ab", 1.5, 4, utf8) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received 1.5 [9,9,9,9,9]
// @stdout: fillBuffer([1,2], 1.5, 4) = throws RangeError: The value of "offset" is out of range. It must be an integer. Received 1.5 [9,9,9,9,9]
// @stdout: fillString("ab", 3, 1, utf8) = 9,9,9,9,9
// @stdout: fillBuffer([1,2], 3, 1) = 9,9,9,9,9
// @stdout: fillString("ab", 5, 5, utf8) = 9,9,9,9,9
// @stdout: fillBuffer([1,2], 5, 5) = 9,9,9,9,9
// @stdout: fillString("ab", 0, NaN, utf8) = throws RangeError: The value of "end" is out of range. It must be an integer. Received NaN [9,9,9,9,9]
// @stdout: fillBuffer([1,2], 0, NaN) = throws RangeError: The value of "end" is out of range. It must be an integer. Received NaN [9,9,9,9,9]
// @stdout: fillString("", 0, 5, utf8) = 0,0,0,0,0
// @stdout: fillString("", 0, 5, hex) = 0,0,0,0,0
// @stdout: fillString("", 0, 5, base64) = 0,0,0,0,0
// @stdout: fillString("", 0, 5, latin1) = 0,0,0,0,0
// @stdout: fillString("", 0, 5, ascii) = 0,0,0,0,0
// @stdout: fillString("", 0, 5, utf16le) = 0,0,0,0,0
// @stdout: fillString("a", 0, 5, utf8) = 97,97,97,97,97
// @stdout: fillString("a", 0, 5, hex) = throws TypeError: The argument 'value' is invalid. Received 'a' [9,9,9,9,9]
// @stdout: fillString("a", 0, 5, base64) = throws TypeError: The argument 'value' is invalid. Received 'a' [9,9,9,9,9]
// @stdout: fillString("a", 0, 5, latin1) = 97,97,97,97,97
// @stdout: fillString("a", 0, 5, ascii) = 97,97,97,97,97
// @stdout: fillString("a", 0, 5, utf16le) = 97,0,97,0,97
// @stdout: fillString("é", 0, 5, utf8) = 195,169,195,169,195
// @stdout: fillString("é", 0, 5, hex) = throws TypeError: The argument 'value' is invalid. Received 'é' [9,9,9,9,9]
// @stdout: fillString("é", 0, 5, base64) = throws TypeError: The argument 'value' is invalid. Received 'é' [9,9,9,9,9]
// @stdout: fillString("é", 0, 5, latin1) = 233,233,233,233,233
// @stdout: fillString("é", 0, 5, ascii) = 233,233,233,233,233
// @stdout: fillString("é", 0, 5, utf16le) = 233,0,233,0,233
// @stdout: fillString("€", 0, 5, utf8) = 226,130,172,226,130
// @stdout: fillString("€", 0, 5, hex) = throws TypeError: The argument 'value' is invalid. Received '€' [9,9,9,9,9]
// @stdout: fillString("€", 0, 5, base64) = throws TypeError: The argument 'value' is invalid. Received '€' [9,9,9,9,9]
// @stdout: fillString("€", 0, 5, latin1) = 172,172,172,172,172
// @stdout: fillString("€", 0, 5, ascii) = 172,172,172,172,172
// @stdout: fillString("€", 0, 5, utf16le) = 172,32,172,32,172
// @stdout: fillString("zz", 0, 5, utf8) = 122,122,122,122,122
// @stdout: fillString("zz", 0, 5, hex) = throws TypeError: The argument 'value' is invalid. Received 'zz' [9,9,9,9,9]
// @stdout: fillString("zz", 0, 5, base64) = 207,207,207,207,207
// @stdout: fillString("zz", 0, 5, latin1) = 122,122,122,122,122
// @stdout: fillString("zz", 0, 5, ascii) = 122,122,122,122,122
// @stdout: fillString("zz", 0, 5, utf16le) = 122,0,122,0,122
// @stdout: fillString("6162", 0, 5, utf8) = 54,49,54,50,54
// @stdout: fillString("6162", 0, 5, hex) = 97,98,97,98,97
// @stdout: fillString("6162", 0, 5, base64) = 235,94,182,235,94
// @stdout: fillString("6162", 0, 5, latin1) = 54,49,54,50,54
// @stdout: fillString("6162", 0, 5, ascii) = 54,49,54,50,54
// @stdout: fillString("6162", 0, 5, utf16le) = 54,0,49,0,54
// @stdout: fillString("YWI=", 0, 5, utf8) = 89,87,73,61,89
// @stdout: fillString("YWI=", 0, 5, hex) = throws TypeError: The argument 'value' is invalid. Received 'YWI=' [9,9,9,9,9]
// @stdout: fillString("YWI=", 0, 5, base64) = 97,98,97,98,97
// @stdout: fillString("YWI=", 0, 5, latin1) = 89,87,73,61,89
// @stdout: fillString("YWI=", 0, 5, ascii) = 89,87,73,61,89
// @stdout: fillString("YWI=", 0, 5, utf16le) = 89,0,87,0,73
// @stdout: fillString("\ud800", 0, 5, utf8) = 239,191,189,239,191
// @stdout: fillString("\ud800", 0, 5, hex) = throws TypeError: The argument 'value' is invalid. Received '\ud800' [9,9,9,9,9]
// @stdout: fillString("\ud800", 0, 5, base64) = throws TypeError: The argument 'value' is invalid. Received '\ud800' [9,9,9,9,9]
// @stdout: fillString("\ud800", 0, 5, latin1) = 0,0,0,0,0
// @stdout: fillString("\ud800", 0, 5, ascii) = 0,0,0,0,0
// @stdout: fillString("\ud800", 0, 5, utf16le) = 0,216,0,216,0
// @stdout: fillBuffer([], 0, 5) = throws TypeError: The argument 'value' is invalid. Received <Buffer > [9,9,9,9,9]
// @stdout: fillString("ab", 0, 5, nope) = throws TypeError: Unknown encoding: nope [9,9,9,9,9]

function thrown(error: Error): string {
	const kind = error instanceof RangeError ? "RangeError" : error instanceof TypeError ? "TypeError" : "Error";
	return `throws ${kind}: ${error.message}`;
}

function bytesAfter(f: (b: Buffer) => void): string {
	const b = Buffer.fromArray([9, 9, 9, 9, 9]);
	try {
		f(b);
		return b.join(",");
	} catch (error) {
		return `${thrown(error as Error)} [${b.join(",")}]`;
	}
}

const RANGE: number[] = [-1, 0, 1, 1.5, 2, 4, 5, 6, 100, NaN, Infinity, -Infinity];
for (const start of RANGE) {
	console.log(`fill(7, ${start}) = ${bytesAfter((b: Buffer) => { b.fill(7, start); })}`);
	console.log(`fillByte(7, ${start}, 5) = ${bytesAfter((b: Buffer) => { b.fillByte(7, start, 5); })}`);
}
for (const end of RANGE) {
	console.log(`fill(7, 1, ${end}) = ${bytesAfter((b: Buffer) => { b.fill(7, 1, end); })}`);
	console.log(`fillByte(7, 1, ${end}) = ${bytesAfter((b: Buffer) => { b.fillByte(7, 1, end); })}`);
}
console.log(`fill(7, 3, 1) = ${bytesAfter((b: Buffer) => { b.fill(7, 3, 1); })}`);
console.log(`fill(7) = ${bytesAfter((b: Buffer) => { b.fill(7); })}`);
for (const value of [258, -1, 2.7, -0.5, NaN, Infinity, 1e300]) {
	console.log(`fill(${value}, 1, 3) = ${bytesAfter((b: Buffer) => { b.fill(value, 1, 3); })}`);
	console.log(`fillByte(${value}, 1, 3) = ${bytesAfter((b: Buffer) => { b.fillByte(value, 1, 3); })}`);
}
const STRING_RANGE: number[][] = [[0, 5], [1, 4], [-1, 5], [1, 6], [1.5, 4], [3, 1], [5, 5], [0, NaN]];
for (const range of STRING_RANGE) {
	const s = range[0];
	const e = range[1];
	console.log(`fillString("ab", ${s}, ${e}, utf8) = ${bytesAfter((b: Buffer) => { b.fillString("ab", s, e, "utf8"); })}`);
	console.log(`fillBuffer([1,2], ${s}, ${e}) = ${bytesAfter((b: Buffer) => { b.fillBuffer(Buffer.fromArray([1, 2]), s, e); })}`);
}
for (const text of ["", "a", "é", "€", "zz", "6162", "YWI=", "\ud800"]) {
	for (const encoding of ["utf8", "hex", "base64", "latin1", "ascii", "utf16le"]) {
		console.log(`fillString(${JSON.stringify(text)}, 0, 5, ${encoding}) = ${bytesAfter((b: Buffer) => { b.fillString(text, 0, 5, encoding); })}`);
	}
}
console.log(`fillBuffer([], 0, 5) = ${bytesAfter((b: Buffer) => { b.fillBuffer(Buffer.alloc(0), 0, 5); })}`);
console.log(`fillString("ab", 0, 5, nope) = ${bytesAfter((b: Buffer) => { b.fillString("ab", 0, 5, "nope"); })}`);
