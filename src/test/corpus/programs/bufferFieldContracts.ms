// note: a field read or write outside the buffer or the integer width throws a RangeError and writes nothing; search, fill and copy bounds follow Node v24 (digests taken from Node, kMaxLength read as the int32 bound of NIM-REF RT-43)
// @stdout: bounds entries=1800 digest=694692821
// @stdout: byteLength rejects=96 rejectedMessages=96 accepted=24 outside=24 unexpected=0 untouched=true
// @stdout: search entries=264 digest=62614122
// @stdout: ranges entries=224 digest=563105091
// @stdout: strings entries=2880 digest=303732533

let log = "";
let entries: int32 = 0;

function note(value: number): void {
	log += `${value},`;
	entries += 1;
}

function noteBytes(value: Buffer): void {
	for (let i: int32 = 0; i < value.byteLength; i++) log += `${value.byteAt(i)}.`;
	log += ";";
	entries += 1;
}

function section(name: string): void {
	let digest: number = 0;
	for (let i: int32 = 0; i < log.length; i++) digest = (digest * 131 + log.charCodeAt(i)) % 1000000007;
	console.log(`${name} entries=${entries} digest=${digest}`);
	log = "";
	entries = 0;
}

function patterned(length: int32, salt: int32): Buffer {
	const value = Buffer.alloc(length);
	for (let i: int32 = 0; i < length; i++) value[i] = ((i * 73 + salt * 19 + 11) & 255) as uint8;
	return value;
}

const OFFSETS: number[] = [-9, -1, -0.5, 0, 0.75, 2.5, 3, 4, 5, 6, 7, 8, 9, 100, 4611686018427387904];

function attempt(call: () => number): void {
	try {
		note(call());
	} catch (error) {
		log += `${error.message};`;
		entries += 1;
	}
}

function attemptVoid(call: () => void): void {
	try {
		call();
	} catch (error) {
		log += `${error.message};`;
	}
}

function attemptText(call: () => string): void {
	try {
		log += `${call()};`;
	} catch (error) {
		log += `${error.message};`;
	}
	entries += 1;
}

function checkFieldBounds(): void {
	for (const length of [0, 1, 4, 8]) {
		const value = patterned(length, 1);
		for (const at of OFFSETS) {
			attempt(() => value.readUInt8(at));
			attempt(() => value.readInt8(at));
			attempt(() => value.readUInt16LE(at));
			attempt(() => value.readInt16BE(at));
			attempt(() => value.readUInt32BE(at));
			attempt(() => value.readInt32LE(at));
			attempt(() => value.readFloatLE(at));
			attempt(() => value.readDoubleBE(at));
			attemptText(() => `${value.readBigUInt64LE(at)} ${value.readBigInt64BE(at)}`);
			for (const width of [1, 2, 6]) {
				attempt(() => value.readUIntLE(at, width));
				attempt(() => value.readIntBE(at, width));
			}
			const out = patterned(length, 2);
			attempt(() => out.writeUInt8(511, at));
			attempt(() => out.writeUInt8(255, at));
			attempt(() => out.writeInt16LE(-2, at));
			attempt(() => out.writeUInt32BE(4294967296 + 258, at));
			attempt(() => out.writeUInt32BE(258, at));
			attempt(() => out.writeDoubleLE(1.25, at));
			attempt(() => out.writeFloatBE(-3.5, at));
			attempt(() => out.writeBigInt64LE(-3n, at));
			for (const width of [1, 3, 6]) {
				attempt(() => out.writeUIntBE(258, at, width));
				attempt(() => out.writeIntLE(-258, at, width));
			}
			const slot = Math.trunc(at);
			if (slot >= 0 && slot < out.length) out[slot] = 300 % 256;
			noteBytes(out);
		}
	}
	section("bounds");
}

function checkSearchBounds(): void {
	const empty = Buffer.alloc(0);
	const hay = patterned(12, 3);
	const needle = Buffer.alloc(3);
	hay.copyTo(needle, 0, 4, 7);
	for (const from of [-20, -1, 0, 3.9, 4, 5, 9, 10, 11, 12, 1000]) {
		for (const byte of [hay.byteAt(4), hay.byteAt(11), 256 + hay.byteAt(0), -1]) {
			note(hay.indexOf(byte, from));
			note(hay.lastIndexOf(byte, from));
			note(empty.indexOf(byte, from));
			note(empty.lastIndexOf(byte, from));
		}
		note(hay.indexOfBuffer(needle, from));
		note(hay.lastIndexOfBuffer(needle, from));
		note(hay.indexOfBuffer(empty, from));
		note(hay.lastIndexOfBuffer(empty, from));
		note(empty.indexOfBuffer(empty, from));
		note(empty.lastIndexOfBuffer(needle, from));
		note(needle.indexOfBuffer(hay, from));
		note(needle.lastIndexOfBuffer(hay, from));
	}
	section("search");
}

function checkRangeBounds(): void {
	const ranges: number[][] = [[-5, 3], [2, 2], [5, 2], [3, 100], [-1, -1], [1.5, 4.5], [0, 12]];
	for (const range of ranges) {
		const out = patterned(12, 4);
		attemptVoid(() => out.fillByte(258, range[0], range[1]));
		noteBytes(out);
		attemptVoid(() => out.fillBuffer(patterned(1, 5), range[0], range[1]));
		noteBytes(out);
		attemptVoid(() => out.fillBuffer(patterned(5, 6), range[0], range[1]));
		noteBytes(out);
		attemptVoid(() => out.fillBuffer(Buffer.alloc(0), range[0], range[1]));
		noteBytes(out);
		for (const encoding of ["hex", "HEX", "hexadecimal", "base64", "base64url", "utf8", ""]) {
			for (const text of ["a", "QUJD", ""]) {
				attemptVoid(() => out.fillString(text, range[0], range[1], encoding));
				noteBytes(out);
			}
		}
		const target = patterned(8, 7);
		attempt(() => out.copyTo(target, range[0], range[0], range[1]));
		attempt(() => out.copyTo(target, range[1], 0, 12));
		attempt(() => Buffer.alloc(0).copyTo(target, 0, 0, 5));
		attempt(() => out.copyTo(Buffer.alloc(0), 0, 0, 5));
		noteBytes(target);
		attempt(() => target.copyTo(target, 2, 0, 6));
		noteBytes(target);
	}
	section("ranges");
}

function checkWriteBounds(): void {
	const encodings: string[] = ["utf8", "UTF-8", "utf8x", "latin1", "Binary", "ascii", "hex", "Hex", "base64", "base64url", "ucs2", ""];
	const texts: string[] = ["", "héllo€", "QUJDRA==", "00ff7Gab", "Q", "Q="];
	for (const encoding of encodings) {
		for (const text of texts) {
			for (const at of [-1, 0, 2.5, 7, 8]) {
				for (const limit of [-1, 0, 3, 100]) {
					const out = patterned(8, 8);
					attempt(() => out.write(text, at, limit, encoding));
					noteBytes(out);
				}
			}
		}
	}
	section("strings");
}

function checkByteLength(): void {
	const reads: ((value: Buffer, width: number) => number)[] = [
		(value, width) => value.readUIntLE(2, width),
		(value, width) => value.readUIntBE(2, width),
		(value, width) => value.readIntLE(2, width),
		(value, width) => value.readIntBE(2, width),
	];
	const writes: ((value: Buffer, width: number) => number)[] = [
		(value, width) => value.writeUIntLE(1, 2, width),
		(value, width) => value.writeUIntBE(1, 2, width),
		(value, width) => value.writeIntLE(-1, 2, width),
		(value, width) => value.writeIntBE(-1, 2, width),
	];
	let rejects: int32 = 0;
	let rejectedMessages: int32 = 0;
	let accepted: int32 = 0;
	let outside: int32 = 0;
	let unexpected: int32 = 0;
	let untouched = true;
	for (const length of [0, 8]) {
		for (const call of reads.concat(writes)) {
			for (const width of [-1, 0, 7, 2.5, NaN, Infinity]) {
				const value = patterned(length, 9);
				const before = patterned(length, 9);
				try {
					call(value, width);
				} catch (error) {
					rejects += 1;
					if (error.message.startsWith('The value of "byteLength" is out of range. It must be ')) {
						rejectedMessages += 1;
					}
				}
				if (Buffer.compare(value, before) != 0) untouched = false;
			}
			for (const width of [1, 3, 6]) {
				try {
					call(patterned(length, 9), width);
					accepted += 1;
				} catch (error) {
					if (error.message == "Attempt to access memory outside buffer bounds") outside += 1;
					else unexpected += 1;
				}
			}
		}
	}
	console.log(
		`byteLength rejects=${rejects} rejectedMessages=${rejectedMessages} accepted=${accepted} outside=${outside} unexpected=${unexpected} untouched=${untouched}`,
	);
}

checkFieldBounds();
checkByteLength();
checkSearchBounds();
checkRangeBounds();
checkWriteBounds();
