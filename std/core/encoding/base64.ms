import { EncodingBytes, EncodingIndex, EncodingText, encodingCursor, putEncodingByte } from "./output";

when (c) {
	@include("runtime/core/base64.h");
	extern function msBase64EncodeBlocks(data: EncodingText, length: int64, out: EncodingBytes, url: int32): int64;
	extern function msBase64DecodeBlocks(text: EncodingText, length: int64, out: EncodingBytes, limit: int64, standardOnly: int32): int64;
}

const stdDigits: uint8[64] = [
	65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80,
	81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 97, 98, 99, 100, 101, 102,
	103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118,
	119, 120, 121, 122, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 43, 47,
];
const urlDigits: uint8[64] = [
	65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80,
	81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 97, 98, 99, 100, 101, 102,
	103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115, 116, 117, 118,
	119, 120, 121, 122, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 45, 95,
];
const standardValues: uint8[256] = [
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 62, 255, 255, 255, 63,
	52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 255, 255, 255, 255, 255, 255,
	255, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
	15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 255, 255, 255, 255, 255,
	255, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40,
	41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
];
const eitherValues: uint8[256] = [
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 62, 255, 62, 255, 63,
	52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 255, 255, 255, 255, 255, 255,
	255, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
	15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 255, 255, 255, 255, 63,
	255, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40,
	41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
];

/** Encodes the first `length` bytes of `data` into `out`: padded with the standard digits, or unpadded with the url digits. */
@inline
export function encodeBase64Bytes(data: EncodingText, length: EncodingIndex, out: EncodingBytes, url: boolean): void {
	let done: EncodingIndex = 0;
	let at: EncodingIndex = 0;
	when (c) {
		done = msBase64EncodeBlocks(data, length, out, url ? 1 : 0);
		if (done != 0) at = done / 3 * 4;
	}
	if (done < length) encodeBase64Tail(data, done, length, out, at, url);
}

/** Encodes `data[from..length)` into `out[at..]`, where `from` is a whole number of 3-byte groups and `at` is its output position. */
@inline
export function encodeBase64Tail(data: EncodingText, from: EncodingIndex, length: EncodingIndex, out: EncodingBytes, at: EncodingIndex, url: boolean): void {
	let dst = encodingCursor(out, at);
	let digits = stdDigits as EncodingText;
	if (url) digits = urlDigits as EncodingText;
	let i = from;
	if (length >= 6) {
		while (i <= length - 6) {
			const word = ((data[i] as uint64) << 40) | ((data[i + 1] as uint64) << 32) | ((data[i + 2] as uint64) << 24) |
				((data[i + 3] as uint64) << 16) | ((data[i + 4] as uint64) << 8) | (data[i + 5] as uint64);
			putEncodingByte(out, dst, 0, digits[(word >> 42) & 63]);
			putEncodingByte(out, dst, 1, digits[(word >> 36) & 63]);
			putEncodingByte(out, dst, 2, digits[(word >> 30) & 63]);
			putEncodingByte(out, dst, 3, digits[(word >> 24) & 63]);
			putEncodingByte(out, dst, 4, digits[(word >> 18) & 63]);
			putEncodingByte(out, dst, 5, digits[(word >> 12) & 63]);
			putEncodingByte(out, dst, 6, digits[(word >> 6) & 63]);
			putEncodingByte(out, dst, 7, digits[word & 63]);
			dst = dst + 8;
			i += 6;
		}
	}
	if (length >= 3 && i <= length - 3) {
		const triple = ((data[i] as uint32) << 16) | ((data[i + 1] as uint32) << 8) | (data[i + 2] as uint32);
		putEncodingByte(out, dst, 0, digits[triple >> 18]);
		putEncodingByte(out, dst, 1, digits[(triple >> 12) & 63]);
		putEncodingByte(out, dst, 2, digits[(triple >> 6) & 63]);
		putEncodingByte(out, dst, 3, digits[triple & 63]);
		dst = dst + 4;
		i += 3;
	}
	const rest = length - i;
	if (rest == 0) return;
	const a = data[i] as int32;
	const b = rest == 2 ? data[i + 1] as int32 : 0;
	putEncodingByte(out, dst, 0, digits[a >> 2]);
	putEncodingByte(out, dst, 1, digits[((a & 3) << 4) | (b >> 4)]);
	if (rest == 2) putEncodingByte(out, dst, 2, digits[(b & 15) << 2]);
	if (!url) {
		if (rest == 1) putEncodingByte(out, dst, 2, 61);
		putEncodingByte(out, dst, 3, 61);
	}
}

/** Decodes `text[0..length)` into `out[at..at + limit)` and returns the bytes written: both alphabets unless `standardOnly`, any other byte skipped, `=` ends the text. */
@inline
export function decodeBase64Bytes(text: EncodingText, length: EncodingIndex, out: EncodingBytes, at: EncodingIndex, limit: EncodingIndex, standardOnly: boolean): EncodingIndex {
	let done: EncodingIndex = 0;
	let written: EncodingIndex = 0;
	when (c) {
		done = msBase64DecodeBlocks(text, length, out + at, limit, standardOnly ? 1 : 0);
		written = done / 64 * 48;
	}
	if (done >= length) return written;
	return decodeBase64Tail(text, done, length, out, at, written, limit, standardOnly);
}

/** Decodes `text[from..length)` into `out[at + written..at + limit)`, after `written` bytes of an earlier part; returns the total written. */
@inline
export function decodeBase64Tail(text: EncodingText, from: EncodingIndex, length: EncodingIndex, out: EncodingBytes, at: EncodingIndex, written: EncodingIndex, limit: EncodingIndex, standardOnly: boolean): EncodingIndex {
	const dst = encodingCursor(out, at);
	let values = eitherValues as EncodingText;
	if (standardOnly) values = standardValues as EncodingText;
	let i = from;
	let k = written;
	if (length >= 4 && limit >= 3) {
		while (i <= length - 4 && k <= limit - 3) {
			const a = values[text[i]] as int32;
			const b = values[text[i + 1]] as int32;
			const c = values[text[i + 2]] as int32;
			const d = values[text[i + 3]] as int32;
			if (((a | b | c | d) & 0x80) != 0) break;
			const group = (a << 18) | (b << 12) | (c << 6) | d;
			putEncodingByte(out, dst, k, (group >> 16) as uint8);
			putEncodingByte(out, dst, k + 1, (group >> 8) as uint8);
			putEncodingByte(out, dst, k + 2, group as uint8);
			i += 4;
			k += 3;
		}
	}
	let phase: int32 = 0;
	let previous: int32 = 0;
	while (i < length && k < limit) {
		const byte = text[i] as int32;
		i += 1;
		const value = values[byte] as int32;
		if ((value & 0x80) != 0) {
			if (byte == 61) break;
			continue;
		}
		if (phase == 0) {
			previous = value;
			phase = 1;
			continue;
		}
		const decoded = phase == 1 ? ((previous & 0x3F) << 2) | (value >> 4)
			: phase == 2 ? ((previous & 0x0F) << 4) | (value >> 2)
			: ((previous & 0x03) << 6) | value;
		putEncodingByte(out, dst, k, decoded as uint8);
		k += 1;
		previous = value;
		if (phase < 3) phase += 1;
		else phase = 0;
	}
	return k;
}
