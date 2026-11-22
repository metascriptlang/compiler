const guard = 238;

function bytesOf(value: number, width: number, bigEndian: boolean): number[] {
	const out: number[] = [];
	let rest = value;
	for (let i = 0; i < width; i++) {
		out.push(rest % 256);
		rest = Math.floor(rest / 256);
	}
	if (bigEndian) out.reverse();
	return out;
}

function expectField(buf: Buffer, offset: number, expected: number[]): boolean {
	if (buf.readUInt8(offset - 1) != guard || buf.readUInt8(offset + expected.length) != guard) return false;
	for (let i = 0; i < expected.length; i++) if (buf.readUInt8(offset + i) != expected[i]) return false;
	return true;
}

const samples: number[] = [0, 1, 127, 128, 255, 256, 32767, 32768, 65535, 305419896, 2147483647, 2147483648, 4294967295, 1103823438081, 281474976710655];

test "variable-width fields of 1 to 6 bytes write their bytes and read back at every offset" {
	for (let width = 1; width <= 6; width++) {
		const modulus = Math.pow(2, 8 * width);
		for (const value of samples) {
			if (value >= modulus) continue;
			const signed = value >= modulus / 2 ? value - modulus : value;
			for (let offset = 1; offset + width < 24; offset++) {
				for (const bigEndian of [false, true]) {
					const buf = Buffer.alloc(24);
					buf.fill(guard);
					const end = bigEndian ? buf.writeUIntBE(value, offset, width) : buf.writeUIntLE(value, offset, width);
					assert end == offset + width;
					assert expectField(buf, offset, bytesOf(value, width, bigEndian));
					assert (bigEndian ? buf.readUIntBE(offset, width) : buf.readUIntLE(offset, width)) == value;
					assert (bigEndian ? buf.readIntBE(offset, width) : buf.readIntLE(offset, width)) == signed;
					buf.fill(guard);
					if (bigEndian) buf.writeIntBE(signed, offset, width);
					else buf.writeIntLE(signed, offset, width);
					assert expectField(buf, offset, bytesOf(value, width, bigEndian));
				}
			}
		}
	}
}

test "fixed-width integer fields write their bytes and read back at every offset" {
	const fixed = [
		{ width: 2, bigEndian: false, write: (b: Buffer, v: number, o: number) => b.writeUInt16LE(v, o), read: (b: Buffer, o: number) => b.readUInt16LE(o), readSigned: (b: Buffer, o: number) => b.readInt16LE(o), writeSigned: (b: Buffer, v: number, o: number) => b.writeInt16LE(v, o) },
		{ width: 2, bigEndian: true, write: (b: Buffer, v: number, o: number) => b.writeUInt16BE(v, o), read: (b: Buffer, o: number) => b.readUInt16BE(o), readSigned: (b: Buffer, o: number) => b.readInt16BE(o), writeSigned: (b: Buffer, v: number, o: number) => b.writeInt16BE(v, o) },
		{ width: 4, bigEndian: false, write: (b: Buffer, v: number, o: number) => b.writeUInt32LE(v, o), read: (b: Buffer, o: number) => b.readUInt32LE(o), readSigned: (b: Buffer, o: number) => b.readInt32LE(o), writeSigned: (b: Buffer, v: number, o: number) => b.writeInt32LE(v, o) },
		{ width: 4, bigEndian: true, write: (b: Buffer, v: number, o: number) => b.writeUInt32BE(v, o), read: (b: Buffer, o: number) => b.readUInt32BE(o), readSigned: (b: Buffer, o: number) => b.readInt32BE(o), writeSigned: (b: Buffer, v: number, o: number) => b.writeInt32BE(v, o) },
	];
	for (const f of fixed) {
		const modulus = Math.pow(2, 8 * f.width);
		for (const value of samples) {
			if (value >= modulus) continue;
			const signed = value >= modulus / 2 ? value - modulus : value;
			for (let offset = 1; offset + f.width < 24; offset++) {
				const buf = Buffer.alloc(24);
				buf.fill(guard);
				assert f.write(buf, value, offset) == offset + f.width;
				assert expectField(buf, offset, bytesOf(value, f.width, f.bigEndian));
				assert f.read(buf, offset) == value;
				assert f.readSigned(buf, offset) == signed;
				buf.fill(guard);
				f.writeSigned(buf, signed, offset);
				assert expectField(buf, offset, bytesOf(value, f.width, f.bigEndian));
			}
		}
	}
}

test "single-byte fields round-trip at every offset" {
	const one: number[] = [200];
	const two: number[] = [253];
	for (let offset = 1; offset < 23; offset++) {
		const buf = Buffer.alloc(24);
		buf.fill(guard);
		buf.writeUInt8(200, offset);
		assert buf.readUInt8(offset) == 200 && buf.readInt8(offset) == -56 && expectField(buf, offset, one);
		buf.writeInt8(-3, offset);
		assert buf.readUInt8(offset) == 253 && buf.readInt8(offset) == -3 && expectField(buf, offset, two);
	}
}

test "float and double fields use the written byte order at every offset" {
	const doubleBE: number[] = [63, 185, 153, 153, 153, 153, 153, 154];
	const floatBE: number[] = [61, 204, 204, 205];
	for (let offset = 1; offset + 8 < 24; offset++) {
		const buf = Buffer.alloc(24);
		buf.fill(guard);
		buf.writeDoubleBE(0.1, offset);
		assert expectField(buf, offset, doubleBE) && buf.readDoubleBE(offset) == 0.1;
		buf.fill(guard);
		buf.writeDoubleLE(0.1, offset);
		assert expectField(buf, offset, doubleBE.slice().reverse()) && buf.readDoubleLE(offset) == 0.1;
		buf.fill(guard);
		buf.writeFloatBE(0.1, offset);
		assert expectField(buf, offset, floatBE) && buf.readFloatBE(offset) == 0.10000000149011612;
		buf.fill(guard);
		buf.writeFloatLE(0.1, offset);
		assert expectField(buf, offset, floatBE.slice().reverse()) && buf.readFloatLE(offset) == 0.10000000149011612;
	}
}

test "a field outside the buffer throws and leaves the bytes alone" {
	const buf = Buffer.alloc(4);
	buf.fill(guard);
	let threw = 0;
	try { buf.writeUInt32BE(1, 1); } catch (e) { threw++; }
	try { buf.readInt16LE(3); } catch (e) { threw++; }
	try { buf.readDoubleBE(0); } catch (e) { threw++; }
	try { buf.writeUInt16LE(65536, 0); } catch (e) { threw++; }
	try { buf.readUInt8(1.5); } catch (e) { threw++; }
	assert threw == 5;
	assert buf.readUInt8(0) == guard && buf.readUInt8(3) == guard;
}
