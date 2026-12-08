// @stdout: 2 0 0
// @stdout: 2 44 7
// @stdout: 2 255 7
// @stdout: The value of "end" is out of range. It must be >= 0 && <= 2. Received 5
// @stdout: 2 0 0
// @stdout: The value of "end" is out of range. It must be >= 0 && <= 3. Received 9
// @stdout: 3 0 0 0
// @stdout: The value of "offset" is out of range. It must be >= 0 and <= 1. Received 9
// @stdout: 2 0 0
// @stdout: 4 97 100
// A byte write never grows a Buffer, on every backend: a fill past the end throws Node's RangeError and writes nothing, a write past the end keeps the length, `as uint8` keeps
// the value modulo 256, and writeUInt8 throws Node's RangeError. An indexed store outside the buffer or at a fractional
// index stops like an array index does (std/core/typed/index.cms, fractionalNumberIndexWriteStops), so it has no line here.
const b = Buffer.alloc(2);
console.log(b.length, b[0], b[1]);
const big: int32 = 300;
b[0] = big as uint8;
b[1] = 7;
console.log(b.length, b[0], b[1]);
const minus: int32 = -1;
b[0] = minus as uint8;
console.log(b.length, b[0], b[1]);

const filled = Buffer.alloc(2);
try {
	filled.fillBuffer(Buffer.fromArray([7]), 0, 5);
} catch (e) {
	console.log((e as Error).message);
}
console.log(filled.length, filled[0], filled[1]);

const text = Buffer.alloc(3);
try {
	text.fillString("ab", 1, 9, "utf8");
} catch (e) {
	console.log((e as Error).message);
}
console.log(text.length, text[0], text[1], text[2]);

const word = Buffer.alloc(2);
try {
	word.writeUInt8(1, 9);
} catch (e) {
	console.log((e as Error).message);
}
console.log(word.length, word[0], word[1]);

const latin = Buffer.alloc(4);
latin.write("abcdefgh", 0, 4, "latin1");
console.log(latin.length, latin[0], latin[3]);
