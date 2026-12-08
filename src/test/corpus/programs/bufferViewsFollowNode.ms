// note: slice and subarray (NaN reads 0), copy (bounds floored, NaN and an infinity read 0, a negative bound is a RangeError), compare, from, alloc, concat, byteLength and isEncoding give Node v24's result; kMaxLength is Buffer's int32 bound (NIM-REF RT-43).
// @stdout: slice(-6) = 10,11,12,13,14 subarray(-6) = 10,11,12,13,14
// @stdout: slice(1, -6) =  subarray(-4, -6) = 
// @stdout: slice(-5) = 10,11,12,13,14 subarray(-5) = 10,11,12,13,14
// @stdout: slice(1, -5) =  subarray(-4, -5) = 
// @stdout: slice(-2) = 13,14 subarray(-2) = 13,14
// @stdout: slice(1, -2) = 11,12 subarray(-4, -2) = 11,12
// @stdout: slice(-1.5) = 14 subarray(-1.5) = 14
// @stdout: slice(1, -1.5) = 11,12,13 subarray(-4, -1.5) = 11,12,13
// @stdout: slice(-0.5) = 10,11,12,13,14 subarray(-0.5) = 10,11,12,13,14
// @stdout: slice(1, -0.5) =  subarray(-4, -0.5) = 
// @stdout: slice(0) = 10,11,12,13,14 subarray(0) = 10,11,12,13,14
// @stdout: slice(1, 0) =  subarray(-4, 0) = 
// @stdout: slice(0.5) = 10,11,12,13,14 subarray(0.5) = 10,11,12,13,14
// @stdout: slice(1, 0.5) =  subarray(-4, 0.5) = 
// @stdout: slice(1) = 11,12,13,14 subarray(1) = 11,12,13,14
// @stdout: slice(1, 1) =  subarray(-4, 1) = 
// @stdout: slice(2.5) = 12,13,14 subarray(2.5) = 12,13,14
// @stdout: slice(1, 2.5) = 11 subarray(-4, 2.5) = 11
// @stdout: slice(4) = 14 subarray(4) = 14
// @stdout: slice(1, 4) = 11,12,13 subarray(-4, 4) = 11,12,13
// @stdout: slice(5) =  subarray(5) = 
// @stdout: slice(1, 5) = 11,12,13,14 subarray(-4, 5) = 11,12,13,14
// @stdout: slice(6) =  subarray(6) = 
// @stdout: slice(1, 6) = 11,12,13,14 subarray(-4, 6) = 11,12,13,14
// @stdout: slice(NaN) = 10,11,12,13,14 subarray(NaN) = 10,11,12,13,14
// @stdout: slice(1, NaN) =  subarray(-4, NaN) = 
// @stdout: slice(Infinity) =  subarray(Infinity) = 
// @stdout: slice(1, Infinity) = 11,12,13,14 subarray(-4, Infinity) = 11,12,13,14
// @stdout: slice(-Infinity) = 10,11,12,13,14 subarray(-Infinity) = 10,11,12,13,14
// @stdout: slice(1, -Infinity) =  subarray(-4, -Infinity) = 
// @stdout: copy(t, 0, 0, 5) = 4 [10,11,12,13]
// @stdout: copy(t, 1, 0, 5) = 3 [0,10,11,12]
// @stdout: copy(t, 3, 1, 2) = 1 [0,0,0,11]
// @stdout: copy(t, 4, 0, 5) = 0 [0,0,0,0]
// @stdout: copy(t, 5, 0, 5) = 0 [0,0,0,0]
// @stdout: copy(t, -1, 0, 5) = throws RangeError: The value of "targetStart" is out of range. It must be >= 0. Received -1 [0,0,0,0]
// @stdout: copy(t, 0, -1, 5) = throws RangeError: The value of "sourceStart" is out of range. It must be >= 0 && <= 5. Received -1 [0,0,0,0]
// @stdout: copy(t, 0, 6, 5) = throws RangeError: The value of "sourceStart" is out of range. It must be >= 0 && <= 5. Received 6 [0,0,0,0]
// @stdout: copy(t, 0, 5, 5) = 0 [0,0,0,0]
// @stdout: copy(t, 0, 2, 1) = 0 [0,0,0,0]
// @stdout: copy(t, 0, 0, -1) = throws RangeError: The value of "sourceEnd" is out of range. It must be >= 0. Received -1 [0,0,0,0]
// @stdout: copy(t, 0, 0, 100) = 4 [10,11,12,13]
// @stdout: copy(t, 1.5, 0.5, 3.5) = 3 [0,10,11,12]
// @stdout: copy(t, NaN, 0, 5) = 4 [10,11,12,13]
// @stdout: copy(t, 0, NaN, 5) = 4 [10,11,12,13]
// @stdout: copy(t, 0, 0, NaN) = 0 [0,0,0,0]
// @stdout: copy(t, Infinity, 0, 5) = 4 [10,11,12,13]
// @stdout: copy(t, 0, 0, Infinity) = 0 [0,0,0,0]
// @stdout: compare([], []) = 0
// @stdout: compare([1], []) = 1
// @stdout: compare([], [1]) = -1
// @stdout: compare([1,2], [1,3]) = -1
// @stdout: compare([1,3], [1,2]) = 1
// @stdout: compare([1,2], [1,2,0]) = -1
// @stdout: compare([255], [0]) = 1
// @stdout: compare([1,2], [1,2]) = 0
// @stdout: fromArray([1,2,3]) = 1,2,3
// @stdout: fromArray([256,257,-1]) = 0,1,255
// @stdout: fromArray([2.7,-0.5,-1.5]) = 2,0,255
// @stdout: fromArray([NaN,Infinity,-Infinity]) = 0,0,0
// @stdout: fromArray([1e+300,4294967298,-4294967298]) = 0,2,254
// @stdout: fromArray([]) = 
// @stdout: alloc(0) = 0
// @stdout: alloc(1) = 1
// @stdout: alloc(3) = 3
// @stdout: alloc(2.5) = 2
// @stdout: alloc(-1) = throws RangeError: The value of "size" is out of range. It must be >= 0 && <= 2147483647. Received -1
// @stdout: alloc(NaN) = throws RangeError: The value of "size" is out of range. It must be >= 0 && <= 2147483647. Received NaN
// @stdout: alloc(Infinity) = throws RangeError: The value of "size" is out of range. It must be >= 0 && <= 2147483647. Received Infinity
// @stdout: concat(0) = 
// @stdout: concat(1) = 1
// @stdout: concat(3) = 1,2,3
// @stdout: from(buffer) copies = 10 99
// @stdout: byteLength("abc", utf8) = 3
// @stdout: byteLength("abc", utf-8) = 3
// @stdout: byteLength("abc", UTF8) = 3
// @stdout: byteLength("abc", latin1) = 3
// @stdout: byteLength("abc", binary) = 3
// @stdout: byteLength("abc", ascii) = 3
// @stdout: byteLength("abc", utf16le) = 6
// @stdout: byteLength("abc", ucs2) = 6
// @stdout: byteLength("abc", hex) = 1
// @stdout: byteLength("abc", base64) = 2
// @stdout: byteLength("é€", utf8) = 5
// @stdout: byteLength("é€", utf-8) = 5
// @stdout: byteLength("é€", UTF8) = 5
// @stdout: byteLength("é€", latin1) = 2
// @stdout: byteLength("é€", binary) = 2
// @stdout: byteLength("é€", ascii) = 2
// @stdout: byteLength("é€", utf16le) = 4
// @stdout: byteLength("é€", ucs2) = 4
// @stdout: byteLength("é€", hex) = 1
// @stdout: byteLength("é€", base64) = 1
// @stdout: byteLength("😀", utf8) = 4
// @stdout: byteLength("😀", utf-8) = 4
// @stdout: byteLength("😀", UTF8) = 4
// @stdout: byteLength("😀", latin1) = 2
// @stdout: byteLength("😀", binary) = 2
// @stdout: byteLength("😀", ascii) = 2
// @stdout: byteLength("😀", utf16le) = 4
// @stdout: byteLength("😀", ucs2) = 4
// @stdout: byteLength("😀", hex) = 1
// @stdout: byteLength("😀", base64) = 1
// @stdout: byteLength("\ud800x", utf8) = 4
// @stdout: byteLength("\ud800x", utf-8) = 4
// @stdout: byteLength("\ud800x", UTF8) = 4
// @stdout: byteLength("\ud800x", latin1) = 2
// @stdout: byteLength("\ud800x", binary) = 2
// @stdout: byteLength("\ud800x", ascii) = 2
// @stdout: byteLength("\ud800x", utf16le) = 4
// @stdout: byteLength("\ud800x", ucs2) = 4
// @stdout: byteLength("\ud800x", hex) = 1
// @stdout: byteLength("\ud800x", base64) = 1
// @stdout: isEncoding(utf8) = true
// @stdout: isEncoding(UTF-8) = true
// @stdout: isEncoding(Utf8) = true
// @stdout: isEncoding(hex) = true
// @stdout: isEncoding(HEX) = true
// @stdout: isEncoding(base64) = true
// @stdout: isEncoding(base64url) = true
// @stdout: isEncoding(latin1) = true
// @stdout: isEncoding(binary) = true
// @stdout: isEncoding(ascii) = true
// @stdout: isEncoding(ucs2) = true
// @stdout: isEncoding(ucs-2) = true
// @stdout: isEncoding(utf16le) = true
// @stdout: isEncoding(utf-16le) = true
// @stdout: isEncoding(nope) = false
// @stdout: isEncoding() = false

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

const BOUNDS: number[] = [-6, -5, -2, -1.5, -0.5, 0, 0.5, 1, 2.5, 4, 5, 6, NaN, Infinity, -Infinity];
const base = Buffer.fromArray([10, 11, 12, 13, 14]);
for (const s of BOUNDS) {
	console.log(`slice(${s}) = ${cell(() => base.slice(s).join(","))} subarray(${s}) = ${cell(() => base.subarray(s).join(","))}`);
	console.log(`slice(1, ${s}) = ${cell(() => base.slice(1, s).join(","))} subarray(-4, ${s}) = ${cell(() => base.subarray(-4, s).join(","))}`);
}

function target(): Buffer {
	return Buffer.fromArray([0, 0, 0, 0]);
}
const COPY: number[][] = [
	[0, 0, 5], [1, 0, 5], [3, 1, 2], [4, 0, 5], [5, 0, 5], [-1, 0, 5], [0, -1, 5], [0, 6, 5], [0, 5, 5], [0, 2, 1],
	[0, 0, -1], [0, 0, 100], [1.5, 0.5, 3.5], [NaN, 0, 5], [0, NaN, 5], [0, 0, NaN], [Infinity, 0, 5], [0, 0, Infinity],
];
for (const args of COPY) {
	const t = target();
	const out = cell(() => `${base.copyTo(t, args[0], args[1], args[2])}`);
	console.log(`copy(t, ${args[0]}, ${args[1]}, ${args[2]}) = ${out} [${t.join(",")}]`);
}

const PAIRS: number[][][] = [[[], []], [[1], []], [[], [1]], [[1, 2], [1, 3]], [[1, 3], [1, 2]], [[1, 2], [1, 2, 0]], [[255], [0]], [[1, 2], [1, 2]]];
for (const pair of PAIRS) {
	const a = Buffer.fromArray(pair[0]);
	const b = Buffer.fromArray(pair[1]);
	console.log(`compare([${pair[0].join(",")}], [${pair[1].join(",")}]) = ${Buffer.compare(a, b)}`);
}

for (const values of [[1, 2, 3], [256, 257, -1], [2.7, -0.5, -1.5], [NaN, Infinity, -Infinity], [1e300, 4294967298, -4294967298], []]) {
	console.log(`fromArray([${values.join(",")}]) = ${cell(() => Buffer.fromArray(values).join(","))}`);
}
for (const size of [0, 1, 3, 2.5, -1, NaN, Infinity]) {
	console.log(`alloc(${size}) = ${cell(() => `${Buffer.alloc(size).length}`)}`);
}
const lists: Buffer[][] = [[], [Buffer.fromArray([1])], [Buffer.fromArray([1, 2]), Buffer.alloc(0), Buffer.fromArray([3])]];
for (const list of lists) {
	console.log(`concat(${list.length}) = ${Buffer.concatList(list).join(",")}`);
}
const copied = Buffer.from(base);
copied[0] = 99;
console.log(`from(buffer) copies = ${base[0]} ${copied[0]}`);
for (const text of ["abc", "é€", "😀", "\ud800x"]) {
	for (const encoding of ["utf8", "utf-8", "UTF8", "latin1", "binary", "ascii", "utf16le", "ucs2", "hex", "base64"]) {
		console.log(`byteLength(${JSON.stringify(text)}, ${encoding}) = ${cell(() => `${Buffer.byteLength(text, encoding)}`)}`);
	}
}
for (const name of ["utf8", "UTF-8", "Utf8", "hex", "HEX", "base64", "base64url", "latin1", "binary", "ascii", "ucs2", "ucs-2", "utf16le", "utf-16le", "nope", ""]) {
	console.log(`isEncoding(${name}) = ${Buffer.isBufferEncoding(name)}`);
}
