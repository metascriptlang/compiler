// Buffer text codecs with the decoding rules of Node's Buffer: hex stops at the first pair that is
// not two hex digits; base64 takes both alphabets, skips any other byte and stops at `=`.

import { hexDigitValue, encodeBase64 } from "../encoding";
import { EncodingBytes, EncodingIndex, EncodingText, newEncodingOutput, freshEncodingOutputBytes } from "../encoding/output";
import { encodeBase64Bytes, decodeBase64Bytes } from "../encoding/base64";

const equalsSign: uint8 = 61;

export const kMaxLength: number = 2147483647;

export const utf8Encoding: int32 = 0;
export const hexEncoding: int32 = 1;
export const base64Encoding: int32 = 2;
export const base64UrlEncoding: int32 = 3;
export const latin1Encoding: int32 = 4;
export const asciiEncoding: int32 = 5;
export const ucs2Encoding: int32 = 6;

export function encodingOf(name: string): int32 {
	if (name == "utf8") return utf8Encoding;
	if (name == "hex") return hexEncoding;
	if (name == "base64") return base64Encoding;
	if (name.equalsIgnoreCase("utf8") || name.equalsIgnoreCase("utf-8")) return utf8Encoding;
	if (name.equalsIgnoreCase("hex")) return hexEncoding;
	if (name.equalsIgnoreCase("base64")) return base64Encoding;
	if (name.equalsIgnoreCase("base64url")) return base64UrlEncoding;
	if (name.equalsIgnoreCase("latin1") || name.equalsIgnoreCase("binary")) return latin1Encoding;
	if (name.equalsIgnoreCase("ascii")) return asciiEncoding;
	if (name.equalsIgnoreCase("ucs2") || name.equalsIgnoreCase("ucs-2") ||
			name.equalsIgnoreCase("utf16le") || name.equalsIgnoreCase("utf-16le")) {
		return ucs2Encoding;
	}
	return -1;
}

export function textEncoding(name: string): int32 {
	return name.length == 0 ? utf8Encoding : sliceEncoding(name);
}

export function sliceEncoding(name: string): int32 {
	const encoding = encodingOf(name);
	if (encoding < 0) throw new TypeError(`Unknown encoding: ${name}`);
	return encoding;
}

export function encodedLength(text: string, encoding: int32): number {
	if (encoding == latin1Encoding || encoding == asciiEncoding) return text.length;
	if (encoding == ucs2Encoding) return text.length * 2;
	if (encoding == hexEncoding) return Math.floor(text.length / 2);
	if (encoding == base64Encoding || encoding == base64UrlEncoding) {
		let n = text.length;
		if (n > 0 && text.charCodeAt(n - 1) == 61) n -= 1;
		if (n > 1 && text.charCodeAt(n - 1) == 61) n -= 1;
		return Math.floor(n * 3 / 4);
	}
	return text.byteLength;
}

@inline
function isContinuation(byte: uint8): boolean {
	return (byte & 0xC0) == 0x80;
}

@inline
function sequenceWidth(lead: uint8): int64 {
	if (lead < 0xC0) return 1;
	if (lead < 0xE0) return 2;
	return lead < 0xF0 ? 3 : 4;
}

@inline
export function isEncodedSurrogate(text: Readonly<Span<uint8>>, at: int64, end: int64): boolean {
	return text[at] == 0xED && at + 2 < end && (text[at + 1] & 0xE0) == 0xA0;
}

export function utf8Fit(text: Readonly<Span<uint8>>, limit: int64): int64 {
	const length = text.length as int64;
	if (length <= limit) return length;
	let start = limit;
	while (start > 0 && limit - start < 3 && isContinuation(text[start])) start -= 1;
	return start + sequenceWidth(text[start]) <= limit ? limit : start;
}

function codePointAt(text: Readonly<Span<uint8>>, at: int64, width: int64): int32 {
	const lead = text[at] as int32;
	if (width == 1) return lead;
	const second = (text[at + 1] & 0x3F) as int32;
	if (width == 2) return ((lead & 0x1F) << 6) | second;
	const third = (text[at + 2] & 0x3F) as int32;
	if (width == 3) return ((lead & 0x0F) << 12) | (second << 6) | third;
	return ((lead & 0x07) << 18) | (second << 12) | (third << 6) | ((text[at + 3] & 0x3F) as int32);
}

@inline
function putUnit(bytes: EncodingBytes, at: int64, unit: int32, step: int64): int64 {
	bytes[at] = (unit & 0xFF) as uint8;
	if (step == 2) bytes[at + 1] = ((unit >> 8) & 0xFF) as uint8;
	return at + step;
}

export function writeText(text: Readonly<Span<uint8>>, bytes: EncodingBytes, at: int64, limit: int64, encoding: int32): int64 {
	if (encoding == utf8Encoding) {
		const count = utf8Fit(text, limit);
		let i: int64 = 0;
		while (i < count) {
			if (isEncodedSurrogate(text, i, count)) {
				bytes[at + i] = 0xEF;
				bytes[at + i + 1] = 0xBF;
				bytes[at + i + 2] = 0xBD;
				i += 3;
			} else {
				bytes[at + i] = text[i];
				i += 1;
			}
		}
		return count;
	}
	const step: int64 = encoding == ucs2Encoding ? 2 : 1;
	const length = text.length as int64;
	const end = at + limit;
	let i: int64 = 0;
	let k = at;
	while (i < length && k + step <= end) {
		const natural = sequenceWidth(text[i]);
		const width = i + natural <= length ? natural : 1;
		const point = codePointAt(text, i, width);
		if (point < 0x10000) {
			k = putUnit(bytes, k, point, step);
		} else {
			k = putUnit(bytes, k, 0xD7C0 + (point >> 10), step);
			if (k + step > end) break;
			k = putUnit(bytes, k, 0xDC00 | (point & 0x3FF), step);
		}
		i += width;
	}
	return k - at;
}

@checks(false)
@inline
function unitAt(data: Readonly<Span<uint8>>, index: int64): int32 {
	return (data[index << 1] as int32) | ((data[(index << 1) + 1] as int32) << 8);
}

@checks(false)
@inline
function pairsAt(data: Readonly<Span<uint8>>, index: int64, units: int64): boolean {
	const unit = unitAt(data, index);
	return unit >= 0xD800 && unit < 0xDC00 && index + 1 < units && (unitAt(data, index + 1) & 0xFC00) == 0xDC00;
}

@checks(false)
export function ucs2Text(data: Readonly<Span<uint8>>): string {
	const units = (data.length as int64) >> 1;
	let size: int64 = 0;
	let i: int64 = 0;
	while (i < units) {
		const unit = unitAt(data, i);
		if (pairsAt(data, i, units)) {
			size += 4;
			i += 2;
		} else {
			size += unit < 0x80 ? 1 : unit < 0x800 ? 2 : 3;
			i += 1;
		}
	}
	let result = newEncodingOutput(size);
	const bytes = freshEncodingOutputBytes(result);
	let at: int64 = 0;
	i = 0;
	while (i < units) {
		let point = unitAt(data, i);
		if (pairsAt(data, i, units)) {
			point = 0x10000 + ((point - 0xD800) << 10) + (unitAt(data, i + 1) - 0xDC00);
			bytes[at] = (0xF0 | (point >> 18)) as uint8;
			bytes[at + 1] = (0x80 | ((point >> 12) & 0x3F)) as uint8;
			bytes[at + 2] = (0x80 | ((point >> 6) & 0x3F)) as uint8;
			bytes[at + 3] = (0x80 | (point & 0x3F)) as uint8;
			at += 4;
			i += 2;
		} else if (point < 0x80) {
			bytes[at] = point as uint8;
			at += 1;
			i += 1;
		} else if (point < 0x800) {
			bytes[at] = (0xC0 | (point >> 6)) as uint8;
			bytes[at + 1] = (0x80 | (point & 0x3F)) as uint8;
			at += 2;
			i += 1;
		} else {
			bytes[at] = (0xE0 | (point >> 12)) as uint8;
			bytes[at + 1] = (0x80 | ((point >> 6) & 0x3F)) as uint8;
			bytes[at + 2] = (0x80 | (point & 0x3F)) as uint8;
			at += 3;
			i += 1;
		}
	}
	when (c) { return result; } else { return result.asString(); }
}

export function hexCapacity(text: Readonly<Span<uint8>>): int64 {
	return (text.length as int64) / 2;
}

export function base64Capacity(text: Readonly<Span<uint8>>): int64 {
	let n = text.length as int64;
	if (n > 0 && text[n - 1] == equalsSign) n -= 1;
	if (n > 1 && text[n - 1] == equalsSign) n -= 1;
	return (n * 3) >> 2;
}

when (c) {
	extern function markAscii(text: string): void from "msStringMarkAscii";

	@inline
	function hexInvalid(byte: uint8): int32 {
		const b = byte as int32;
		return (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102) ? 0 : 1;
	}

	function decodeHexBlocks(text: Readonly<Ptr<uint8>>, out: Ptr<uint8>, count: int64): int64 {
		const chunk: int64 = 16;
		let k: int64 = 0;
		while (k + chunk <= count) {
			const end = k + chunk;
			let bad: int32 = 0;
			for (let j = k << 1; j < end << 1; j++) bad |= hexInvalid(text[j]);
			if (bad != 0) break;
			for (let j = k; j < end; j++) {
				const hi = text[j << 1] as int32;
				const lo = text[(j << 1) | 1] as int32;
				out[j] = ((((hi & 15) + 9 * (hi >> 6)) << 4) | ((lo & 15) + 9 * (lo >> 6))) as uint8;
			}
			k = end;
		}
		return k;
	}
}

/** The bytes `write` may fill from `offset`: Node's RangeError when `offset` or `length` is not an integer in 0..total, else `length` clamped to the room left. */
export function writeRoom(total: int64, offset: number, length: number): int64 {
	needIndex("offset", offset, total as number);
	needIndex("length", length, total as number);
	const room = total - (offset as int64);
	return (length as int64) < room ? length as int64 : room;
}

/** Node's `validateInteger(value, name, 0, max)`: a RangeError unless `value` is a finite integer in 0..max. */
export function needIndex(name: string, value: number, max: number): void {
	if (!(Math.floor(value) == value && value - value == 0)) throw outOfRange(name, "an integer", receivedText(value));
	if (!(value >= 0 && value <= max)) throw outOfRange(name, `>= 0 && <= ${max}`, receivedText(value));
}

/** Whether `fill` writes `offset..end` of `length` bytes, after Node's RangeError for either bound. */
@noinline
export function fillsRange(offset: number, end: number, length: number): boolean {
	needIndex("offset", offset, kMaxLength);
	needIndex("end", end, length);
	return offset < end;
}

@noinline
export function invalidFillText(value: string): TypeError {
	return invalidValue(quotedText(value));
}

@noinline
export function invalidFillBuffer(): TypeError {
	return invalidValue("<Buffer >");
}

function invalidValue(shown: string): TypeError {
	const cut = shown.length > 128 ? `${shown.slice(0, 128)}...` : shown;
	return new TypeError(`The argument 'value' is invalid. Received ${cut}`);
}

const hexUpper = "0123456789ABCDEF";
const hexLower = "0123456789abcdef";

function escapedUnit(unit: int32): string {
	if (unit == 8) return "\\b";
	if (unit == 9) return "\\t";
	if (unit == 10) return "\\n";
	if (unit == 12) return "\\f";
	if (unit == 13) return "\\r";
	if (unit == 39) return "\\'";
	if (unit == 92) return "\\\\";
	return `\\x${hexUpper.charAt(unit >> 4)}${hexUpper.charAt(unit & 15)}`;
}

/** A string as Node's `util.inspect` shows it: quoted, with control units and lone surrogates escaped. */
export function quotedText(text: string): string {
	let quote: int32 = 39;
	if (text.includes("'")) {
		if (!text.includes("\"")) quote = 34;
		else if (!text.includes("`") && !text.includes("${")) quote = 96;
	}
	let out = "";
	let last: int32 = 0;
	let i: int32 = 0;
	while (i < text.length) {
		const unit = text.charCodeAt(i);
		if ((unit == 39 && quote == 39) || unit == 92 || unit < 32 || (unit > 126 && unit < 160)) {
			out += `${text.slice(last, i)}${escapedUnit(unit)}`;
			last = i + 1;
		} else if (unit >= 0xD800 && unit <= 0xDFFF) {
			const paired = unit <= 0xDBFF && i + 1 < text.length && text.charCodeAt(i + 1) >= 0xDC00 && text.charCodeAt(i + 1) <= 0xDFFF;
			if (paired) i += 1;
			else {
				out += `${text.slice(last, i)}\\u${hexLower.charAt(unit >> 12)}${hexLower.charAt((unit >> 8) & 15)}${hexLower.charAt((unit >> 4) & 15)}${hexLower.charAt(unit & 15)}`;
				last = i + 1;
			}
		}
		i += 1;
	}
	const mark = String.fromCharCode(quote);
	return `${mark}${out}${text.slice(last, text.length)}${mark}`;
}

/** Node's `copy` reading of a bound: an integer as is, a fraction floored, NaN and an infinity as 0. */
export function copyBound(value: number): number {
	return value - value == 0 ? Math.floor(value) + 0 : 0;
}

@noinline
export function copyBoundError(name: string, max: number, value: number): RangeError {
	return outOfRange(name, max < 0 ? ">= 0" : `>= 0 && <= ${max}`, receivedText(value));
}

/** Node's `toString` reading of a range start: truncated, 0 below 0 and for NaN, the length past it. */
export function textStart(start: number, length: number): number {
	if (start >= length) return length;
	const whole = Math.trunc(start);
	return whole > 0 ? whole : 0;
}

/** Node's `toString` reading of a range end: truncated, NaN as 0, the length past it. */
export function textEnd(end: number, length: number): number {
	if (end > length) return length;
	const whole = Math.trunc(end);
	return whole == whole ? whole + 0 : 0;
}

/** The byte Node's search reads from a number: the low byte of `value >>> 0`. */
/** The byte a number fill or search value stores: its low byte, NaN and infinities 0. */
@inline
export function lowByte(value: number): uint8 {
	if (value >= 0 && value <= 9007199254740991) return ((value as int64) & 255) as uint8;
	return farLowByte(value);
}

@noinline
function farLowByte(value: number): uint8 {
	return (searchByte(value) as int64) as uint8;
}

export function searchByte(value: number): number {
	const rest = Math.trunc(value % 256);
	if (rest != rest) return 0;
	return rest < 0 ? rest + 256 : rest + 0;
}

/** Where Node's search starts in `length` bytes for a needle of `needleLength`, or -1 when nothing can match. */
export function searchStart(byteOffset: number, length: number, needleLength: number, forward: boolean): number {
	let offset = forward ? 0 : length;
	if (byteOffset > 2147483647) offset = 2147483647;
	else if (byteOffset < -2147483648) offset = -2147483648;
	else if (byteOffset == byteOffset) offset = Math.trunc(byteOffset) + 0;
	if (offset < 0) {
		if (offset + length >= 0) return offset + length;
		return forward || needleLength == 0 ? 0 : -1;
	}
	if (offset + needleLength <= length) return offset;
	if (needleLength == 0) return length;
	return forward ? -1 : length - 1;
}

function outOfRange(name: string, rule: string, received: string): RangeError {
	return new RangeError(`The value of "${name}" is out of range. It must be ${rule}. Received ${received}`);
}

function groupedDigits(text: string): string {
	const start = text.startsWith("-") ? 1 : 0;
	let end = text.length;
	let groups = "";
	while (end >= start + 4) {
		groups = `_${text.slice(end - 3, end)}${groups}`;
		end -= 3;
	}
	return `${text.slice(0, end)}${groups}`;
}

export function receivedText(value: number): string {
	const text = `${value}`;
	const wide = (value > 4294967296 || value < -4294967296) && value - value == 0;
	return wide && Math.floor(value) == value ? groupedDigits(text) : text;
}

@inline
export function fieldFits(offset: number, max: number): boolean {
	return offset >= 0 && offset <= max && Math.floor(offset) == offset;
}

@inline
export function needBytes(length: number, offset: number, width: number): void {
	const max = length - width;
	if (!fieldFits(offset, max)) badOffset(offset, max);
}

@noinline
export function badOffset(offset: number, max: number): never {
	throw offsetError(offset, max);
}

@noinline
export function offsetError(offset: number, max: number): RangeError {
	if (Math.floor(offset) != offset) return outOfRange("offset", "an integer", receivedText(offset));
	if (max < 0) return new RangeError("Attempt to access memory outside buffer bounds");
	return outOfRange("offset", `>= 0 and <= ${max}`, receivedText(offset));
}

@noinline
export function swapSizeError(bits: int32): RangeError {
	return new RangeError(`Buffer size must be a multiple of ${bits}-bits`);
}

@inline
export function needValue(value: number, lo: number, hi: number): void {
	if (value > hi || value < lo) badValue(`>= ${lo} and <= ${hi}`, value);
}

@noinline
function badValue(rule: string, value: number): never {
	throw outOfRange("value", rule, receivedText(value));
}

/** The RangeError of a `width`-byte integer write: the value is checked before the offset, as Node does. */
@noinline
export function writeError(value: number, offset: number, max: number, width: int64, isSigned: boolean): RangeError {
	const lo = fieldLow(width, isSigned);
	const hi = fieldHigh(width, isSigned);
	return value > hi || value < lo ? valueError(lo, hi, value) : offsetError(offset, max);
}

@inline
export function fieldLow(width: int64, isSigned: boolean): number {
	return isSigned ? -(((1 as int64) << ((width << 3) - 1)) as number) : 0;
}

@inline
export function fieldHigh(width: int64, isSigned: boolean): number {
	return (((1 as int64) << ((width << 3) - (isSigned ? 1 : 0))) - 1) as number;
}

@noinline
function valueError(lo: number, hi: number, value: number): RangeError {
	return outOfRange("value", `>= ${lo} and <= ${hi}`, receivedText(value));
}

@inline
export function storedInt(value: number): int64 {
	return value == value ? value as int64 : 0;
}

@inline
export function checkedInt(value: number, lo: number, hi: number): int64 {
	needValue(value, lo, hi);
	return storedInt(value);
}

@noinline
export function badByteLength(byteLength: number): never {
	throw byteLengthError(byteLength);
}

@noinline
export function byteLengthError(byteLength: number): RangeError {
	const rule = Math.floor(byteLength) != byteLength ? "an integer" : ">= 1 and <= 6";
	return outOfRange("byteLength", rule, receivedText(byteLength));
}

@inline
export function widthOrZero(byteLength: number): int64 {
	if (!(byteLength >= 1 && byteLength <= 6)) return 0;
	const width = byteLength as int64;
	return (width as number) == byteLength ? width : 0;
}

export function needWidth(byteLength: number): void {
	if (widthOrZero(byteLength) == 0) badByteLength(byteLength);
}

export function needWideValue(value: number, byteLength: number, isSigned: boolean): void {
	needWidth(byteLength);
	const bits = byteLength * 8;
	const span = Math.pow(2, bits);
	const lo = isSigned ? -span / 2 : 0;
	const hi = isSigned ? span / 2 - 1 : span - 1;
	if (value > hi || value < lo) throw wideValueError(value, byteLength, isSigned);
}

/** The RangeError of a `value` outside the 1..6-byte integer `byteLength` holds. */
@noinline
export function wideValueError(value: number, byteLength: number, isSigned: boolean): RangeError {
	const bits = byteLength * 8;
	const span = Math.pow(2, bits);
	const lo = isSigned ? -span / 2 : 0;
	const hi = isSigned ? span / 2 - 1 : span - 1;
	if (byteLength <= 4) return valueError(lo, hi, value);
	const rule = isSigned ? `>= -(2 ** ${bits - 1}) and < 2 ** ${bits - 1}` : `>= 0 and < 2 ** ${bits}`;
	return outOfRange("value", rule, receivedText(value));
}

when (!bare && !solana) {
	export function needBigValue(value: bigint, isSigned: boolean): void {
		const fits = isSigned
			? value >= -9223372036854775808n && value <= 9223372036854775807n
			: value >= 0n && value <= 18446744073709551615n;
		if (fits) return;
		const rule = isSigned ? ">= -(2n ** 63n) and < 2n ** 63n" : ">= 0n and < 2n ** 64n";
		const text = `${value}`;
		const wide = value > 4294967296n || value < -4294967296n;
		throw outOfRange("value", rule, `${wide ? groupedDigits(text) : text}n`);
	}
}

/** Decodes hex `text` into `bytes[at..at + limit)`; returns the bytes written. */
export function writeHex(text: Readonly<Span<uint8>>, bytes: EncodingBytes, at: int64, limit: int64): int64 {
	const pairs = hexCapacity(text);
	const count = limit < pairs ? limit : pairs;
	let k: int64 = 0;
	when (c) {
		if (count >= 16) k = decodeHexBlocks(text as Readonly<Ptr<uint8>>, bytes + at, count);
	}
	while (k < count) {
		const hi = hexDigitValue(text[k * 2]);
		const lo = hexDigitValue(text[k * 2 + 1]);
		if (hi < 0 || lo < 0) break;
		bytes[at + k] = ((hi << 4) | lo) as uint8;
		k += 1;
	}
	return k;
}

/** Decodes base64 or base64url `text` into `bytes[at..at + limit)`; returns the bytes written. */
export function writeBase64(text: Readonly<Span<uint8>>, bytes: EncodingBytes, at: int64, limit: int64): int64 {
	when (c) { if (text.length == 0) return 0; }
	return decodeBase64Bytes(text as EncodingText, text.length as EncodingIndex, bytes, at as EncodingIndex, limit as EncodingIndex, false) as int64;
}

@inline
export function encodeBase64Url(data: Readonly<Span<uint8>>): string {
	const length = data.length as int64;
	const rest = length % 3;
	let result = newEncodingOutput(length / 3 * 4 + (rest == 0 ? 0 : rest + 1));
	if (length != 0) encodeBase64Bytes(data as EncodingText, length as EncodingIndex, freshEncodingOutputBytes(result), true);
	when (c) {
		markAscii(result);
		return result;
	} else {
		return result.asString();
	}
}

test "receivedText groups the digits of an integer beyond 2 ** 32" {
	assert receivedText(4294967296) == "4294967296";
	assert receivedText(4294967297) == "4_294_967_297";
	assert receivedText(-5000000000) == "-5_000_000_000";
	assert receivedText(1e21) == "1e_+21";
	assert receivedText(5000000000.5) == "5000000000.5";
}

test "encodingOf takes Node's names in any case" {
	assert encodingOf("UTF-8") == utf8Encoding;
	assert encodingOf("Binary") == latin1Encoding;
	assert encodingOf("UTF-16LE") == ucs2Encoding;
	assert encodingOf("Base64Url") == base64UrlEncoding;
	assert encodingOf("utf9") == -1;
	assert encodingOf("") == -1;
}

test "utf8Fit keeps whole characters" {
	const text = "abé中😀".asBytes();
	assert utf8Fit(text, 3) == 2;
	assert utf8Fit(text, 4) == 4;
	assert utf8Fit(text, 6) == 4;
	assert utf8Fit(text, 7) == 7;
	assert utf8Fit(text, 10) == 7;
	assert utf8Fit(text, 11) == 11;
	assert utf8Fit(text, 99) == 11;
}

test "ucs2Text joins a pair and keeps a lone surrogate" {
	const units: uint8[] = [0x61, 0x00, 0x3D, 0xD8, 0x00, 0xDE, 0x00, 0xD8, 0x62];
	const text = ucs2Text(units);
	assert text.length == 4;
	assert text.charCodeAt(0) == 0x61;
	assert text.charCodeAt(1) == 0xD83D;
	assert text.charCodeAt(2) == 0xDE00;
	assert text.charCodeAt(3) == 0xD800;
}

test "base64url encode is base64 with the url digits and no padding" {
	const data: uint8[] = [];
	for (let n = 0; n < 200; n++) {
		const expected = encodeBase64(data).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
		assert encodeBase64Url(data) == expected;
		data.push(((n * 37 + 11) & 255) as uint8);
	}
}

when (c) {
	import { encodeHex } from "../encoding";
	import { encodeBase64Tail, decodeBase64Tail } from "../encoding/base64";

	function filled(size: int64): uint8[] {
		const bytes: uint8[] = [];
		for (let i: int64 = 0; i < size; i++) bytes.push(0xEE);
		return bytes;
	}

	function written(text: string, room: int64, at: int64, size: int64): string {
		const out = filled(size);
		const span: Span<uint8> = out;
		const count = writeBase64(text.asBytes(), span as Ptr<uint8>, at, room);
		return `${count}:${encodeHex(out)}`;
	}

	function lenient(text: string): string {
		const data = text.asBytes();
		const room = base64Capacity(data);
		const out = filled(room + 1);
		const span: Span<uint8> = out;
		const count = writeBase64(data, span as Ptr<uint8>, 0, room);
		return encodeHex(out.slice(0, count as number));
	}

	function scalarLenient(text: string, room: int64): string {
		const data = text.asBytes();
		const out = filled(room + 1);
		const span: Span<uint8> = out;
		const readable: Readonly<Span<uint8>> = data;
		const count = decodeBase64Tail(readable as EncodingText, 0, data.length as int64, span as Ptr<uint8>, 0, 0, room, false);
		return encodeHex(out.slice(0, count as number));
	}

	test "base64 Buffer decode follows Node's lenient rules" {
		assert lenient("") == "";
		assert lenient("aGVsbG8") == "68656c6c6f";
		assert lenient("aGVsbG8=") == "68656c6c6f";
		assert lenient("aGVsbG8==") == "68656c6c6f";
		assert lenient("aGVs\nbG8=") == "68656c6c6f";
		assert lenient("aGVsbG8=YWJj") == "68656c6c6f";
		assert lenient("aGVsbG8-_w") == "68656c6c6f3eff";
		assert lenient("a") == "";
		assert lenient("ab") == "69";
		assert lenient("!!!!aGVsbG8") == "68656c6c6f";
		assert lenient("aGVs bG8gd29y bGQ=") == "68656c6c6f20776f726c64";
		assert lenient("=aGVs") == "";
		assert lenient("aGV=sbG8") == "6865";
		assert lenient("+/+/") == "fbffbf";
		assert lenient("-_-_") == "fbffbf";
		assert lenient("\u00e9aGVs") == "68656c";
	}

	test "base64 Buffer decode leaves bytes past its room untouched" {
		assert written("aGVsbG8gd29ybGQ=", 4, 2, 10) == "4:eeee68656c6ceeeeeeee";
		assert written("aGVs", 8, 2, 10) == "3:eeee68656ceeeeeeeeee";
		const long = "AAAA".repeat(100);
		for (const room of [0 as int64, 1, 23, 24, 25, 47, 48, 49, 95, 96, 97]) {
			const result = written(long, room, 0, 128);
			assert result.startsWith(`${room}:${"00".repeat(room as int32)}`);
			assert result.endsWith("ee".repeat((128 - room) as int32));
		}
	}

	test "base64 Buffer decode matches the scalar kernel on noisy text" {
		const data: uint8[] = [];
		for (let n = 0; n < 260; n++) {
			const text = encodeBase64(data);
			const length = text.length;
			assert lenient(text) == encodeHex(data);
			for (const at of [0, length / 3, length / 2, length - 1]) {
				const spot = Math.floor(at) as int32;
				if (spot < 0) continue;
				for (const noise of ["\n", "*", "=", "-", "_", "\u00ff"]) {
					const noisy = `${text.slice(0, spot)}${noise}${text.slice(spot + 1)}`;
					const room = base64Capacity(noisy.asBytes());
					assert lenient(noisy) == scalarLenient(noisy, room);
				}
			}
			data.push(((n * 37 + 11) & 255) as uint8);
		}
	}

	function encodedBy(data: uint8[], url: boolean, tailOnly: boolean): string {
		const length = data.length as int64;
		const out = filled(length / 3 * 4 + 4);
		const span: Span<uint8> = out;
		const readable: Readonly<Span<uint8>> = data;
		if (length != 0) {
			if (tailOnly) encodeBase64Tail(readable as EncodingText, 0, length, span as Ptr<uint8>, 0, url);
			else encodeBase64Bytes(readable as EncodingText, length, span as Ptr<uint8>, url);
		}
		return encodeHex(out);
	}

	test "base64 encode matches the scalar tail on both alphabets at every size" {
		const data: uint8[] = [];
		for (let n = 0; n < 400; n++) {
			assert encodedBy(data, false, false) == encodedBy(data, false, true);
			assert encodedBy(data, true, false) == encodedBy(data, true, true);
			data.push(((n * 61 + 7) & 255) as uint8);
		}
	}
}
