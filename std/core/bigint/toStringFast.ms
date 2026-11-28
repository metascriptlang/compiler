import {
	bitLength,
	compareNoNormalize,
	countLeadingZeros,
	normalizedLength,
} from "./digits";
import {
	divideBarrettScratchSpace,
	divideBarrettWithInverse,
	invert,
	invertScratchSpace,
} from "./divideBarrett";
import {
	divideSchoolbook,
	divideSingle,
	shiftLeftBits,
	shiftRightBits,
} from "./divideSchoolbook";
import { multiply } from "./multiply";

export const TO_STRING_FAST_THRESHOLD: int32 = 43;

// ceil(log2(radix) * 32) for each radix.
const MAX_BITS_PER_CHAR: Readonly<int32[]> = [
	0,
	0,
	32,
	51,
	64,
	75,
	83,
	90,
	96,
	102,
	107,
	111,
	115,
	119,
	122,
	126,
	128,
	131,
	134,
	136,
	139,
	141,
	143,
	145,
	147,
	149,
	151,
	153,
	154,
	156,
	158,
	159,
	160,
	162,
	163,
	165,
	166,
];
const BITS_PER_CHAR_MULTIPLIER: int32 = 32;
const DIGIT_BITS: int32 = 64;

/** An upper bound on the characters a value of `bits` bits takes in `radix`, without its sign. */
export function textCapacity(bits: int64, radix: int32): int64 {
	const minBitsPerChar = (MAX_BITS_PER_CHAR[radix] - 1) as int64;
	return (
		(bits * BITS_PER_CHAR_MULTIPLIER + minBitsPerChar - 1) / minBitsPerChar
	);
}

/** A lower bound on the bits of a value written with `chars` significant characters in `radix`. */
export function textMinimumBits(chars: int64, radix: int32): int64 {
	return (
		((chars - 1) * (MAX_BITS_PER_CHAR[radix] - 1)) / BITS_PER_CHAR_MULTIPLIER
	);
}

function digitPow(base: uint64, exponent: int32): uint64 {
	let result: uint64 = 1;
	let factor = base;
	let rest = exponent;
	while (rest > 0) {
		if ((rest & 1) == 1) result *= factor;
		rest = rest >> 1;
		factor *= factor;
	}
	return result;
}

function digitChar(value: uint64): uint8 {
	return (value < 10 ? 48 + value : 87 + value) as uint8;
}

class Level {
	charCount: int32;
	shift: int32;
	divisor: uint64[];
	inverse: uint64[];
	inverseLength: int32;

	constructor(charCount: int32, divisor: uint64[]) {
		this.charCount = charCount;
		this.shift = 0;
		this.divisor = divisor;
		this.inverse = new Array<uint64>(0);
		this.inverseLength = 0;
	}
}

function leftShiftDivisor(level: Level): void {
	const divisor: Span<uint64> = level.divisor;
	level.shift = countLeadingZeros(divisor[divisor.length - 1]);
	shiftLeftBits(divisor, divisor, level.shift);
}

function computeInverse(level: Level, dividendLength: int32): void {
	const divisor: Readonly<Span<uint64>> = level.divisor;
	const inverseLength =
		dividendLength != 0 ? dividendLength - divisor.length : divisor.length;
	if (inverseLength < 1 || inverseLength > divisor.length) {
		throw new Error("internal: to-string inverse length");
	}
	const scratch = new Array<uint64>(invertScratchSpace(inverseLength));
	const storage = new Array<uint64>(inverseLength + 1);
	invert(
		storage,
		divisor[divisor.length - inverseLength .. divisor.length],
		scratch,
	);
	level.inverse = storage;
	level.inverseLength = inverseLength;
}

function createLevels(
	baseDivisor: uint64,
	baseCharCount: int32,
	targetBitLength: int64,
): Level[] {
	const levels: Level[] = [];
	const base = new Array<uint64>(1);
	base[0] = baseDivisor;
	let level = new Level(baseCharCount, base);
	while ((bitLength(level.divisor) as int64) * 2 - 1 <= targetBitLength) {
		const previous = level;
		const factor: Readonly<Span<uint64>> = previous.divisor;
		const square = new Array<uint64>(factor.length * 2);
		multiply(square, factor, factor);
		const length = normalizedLength(square);
		const divisor = new Array<uint64>(length);
		for (let i: int32 = 0; i < length; i++) divisor[i] = square[i];
		level = new Level(previous.charCount * 2, divisor);
		leftShiftDivisor(previous);
		computeInverse(previous, 0);
		levels.push(previous);
	}
	leftShiftDivisor(level);
	levels.push(level);
	return levels;
}

function basecaseLast(
	digit: uint64,
	radix: int32,
	out: Span<uint8>,
	at: int32,
): int32 {
	let rest = digit;
	let cursor = at;
	if (radix == 10) {
		while (rest != 0) {
			cursor -= 1;
			out[cursor] = (48 + (rest % 10)) as uint8;
			rest = rest / 10;
		}
		return cursor;
	}
	const base = radix as uint64;
	while (true) {
		cursor -= 1;
		out[cursor] = digitChar(rest % base);
		rest = rest / base;
		if (rest == 0) break;
	}
	return cursor;
}

function fillWithZeros(
	levels: Level[],
	index: int32,
	chunkChars: int32,
	rightBoundary: int32,
	out: Span<uint8>,
	at: int32,
	isLastOnLevel: boolean,
): int32 {
	if (isLastOnLevel) return at;
	const chars = index < 0 ? chunkChars : levels[index].charCount * 2;
	const end = rightBoundary - chars;
	let cursor = at;
	while (cursor > end) {
		cursor -= 1;
		out[cursor] = 48;
	}
	return cursor;
}

function orderAgainstDivisor(
	dividend: Readonly<Span<uint64>>,
	level: Level,
): int32 {
	return compareNoNormalize(dividend, level.divisor);
}

function divideByLevel(
	left: Span<uint64>,
	right: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	level: Level,
	inverseLength: int32,
): void {
	const divisor: Readonly<Span<uint64>> = level.divisor;
	if (inverseLength == 0) {
		divideSchoolbook(left, right, dividend, divisor);
		return;
	}
	if (divisor.length == 1) {
		right[0] = divideSingle(left, dividend, divisor[0]);
		for (let i: int32 = 1; i < right.length; i++) right[i] = 0;
		return;
	}
	if (inverseLength > level.inverseLength) {
		throw new Error("internal: to-string inverse too short");
	}
	const inverse: Readonly<Span<uint64>> = level.inverse;
	const scratch = new Array<uint64>(divideBarrettScratchSpace(dividend.length));
	divideBarrettWithInverse(
		left,
		right,
		dividend,
		divisor,
		inverse[level.inverseLength - inverseLength .. level.inverseLength],
		scratch,
	);
}

// `owned` is `chunk` again when its digits may be shifted in place, else it is empty.
function processLevel(
	levels: Level[],
	index: int32,
	radix: int32,
	chunkChars: int32,
	chunk: Readonly<Span<uint64>>,
	owned: Span<uint64>,
	out: Span<uint8>,
	at: int32,
	isLastOnLevel: boolean,
): int32 {
	const normalized = normalizedLength(chunk);
	if (normalized <= 1) {
		let cursor = at;
		if (normalized == 1) cursor = basecaseLast(chunk[0], radix, out, cursor);
		return fillWithZeros(
			levels,
			index,
			chunkChars,
			at,
			out,
			cursor,
			isLastOnLevel,
		);
	}
	if (index < 0) throw new Error(
		"internal: to-string chunk below the base level",
	);
	const level = levels[index];
	const divisorLength = level.divisor.length;
	if (normalized < divisorLength) {
		const cursor = processLevel(
			levels,
			index - 1,
			radix,
			chunkChars,
			chunk,
			owned,
			out,
			at,
			isLastOnLevel,
		);
		return fillWithZeros(
			levels,
			index,
			chunkChars,
			at,
			out,
			cursor,
			isLastOnLevel,
		);
	}
	const shift = level.shift;
	const grows = shift > countLeadingZeros(chunk[chunk.length - 1]);
	const inPlace = shift != 0 && owned.length != 0 && !grows;
	const copies = shift != 0 && !inPlace;
	const storage = new Array<uint64>(
		copies ? chunk.length + (grows ? 1 : 0) : 0,
	);
	let shifted = chunk;
	if (copies) {
		shiftLeftBits(storage, chunk, shift);
		shifted = storage;
	} else if (inPlace) {
		shiftLeftBits(owned, owned, shift);
		shifted = owned;
	}
	const dividend = shifted[0 .. normalizedLength(shifted)];
	const order = orderAgainstDivisor(dividend, level);
	if (order <= 0) {
		let cursor = at;
		if (order < 0) {
			if (inPlace) shiftRightBits(owned, owned, shift);
			cursor = processLevel(
				levels,
				index - 1,
				radix,
				chunkChars,
				chunk,
				owned,
				out,
				at,
				isLastOnLevel,
			);
		} else {
			cursor = fillWithZeros(levels, index - 1, chunkChars, at, out, at, false);
			cursor -= 1;
			out[cursor] = 49;
		}
		return fillWithZeros(
			levels,
			index,
			chunkChars,
			at,
			out,
			cursor,
			isLastOnLevel,
		);
	}
	const right = new Array<uint64>(divisorLength + 1);
	const inverseLength = dividend.length - divisorLength;
	const left = new Array<uint64>(inverseLength + 1);
	if (inverseLength != 0 && divisorLength != 1 && index == levels.length - 1) {
		computeInverse(level, dividend.length);
	}
	divideByLevel(left, right, dividend, level, inverseLength);
	shiftRightBits(right, right, shift);
	processLevel(
		levels,
		index - 1,
		radix,
		chunkChars,
		right,
		right,
		out,
		at,
		false,
	);
	// Returning this call directly makes it a self tail call, which passes views of locals freed at the jump
	// (compiler inbox 2026-11-28-self-tail-call-passes-views-of-freed-locals).
	const cursor = processLevel(
		levels,
		index - 1,
		radix,
		chunkChars,
		left,
		left,
		out,
		at - level.charCount,
		isLastOnLevel,
	);
	return cursor;
}

/**
 * Writes `digits` (two digits or more, the top one not zero) in `radix`, not a power of two, right to left
 * ending before `out[at]`; returns where its first character stands.
 */
export function fastText(
	out: Span<uint8>,
	at: int32,
	digits: Readonly<Span<uint64>>,
	radix: int32,
): int32 {
	const chunkChars =
		(DIGIT_BITS * BITS_PER_CHAR_MULTIPLIER) / MAX_BITS_PER_CHAR[radix];
	const chunkDivisor = digitPow(radix as uint64, chunkChars);
	const levels = createLevels(
		chunkDivisor,
		chunkChars,
		(digits.length as int64) * DIGIT_BITS,
	);
	const none = new Array<uint64>(0);
	let cursor = processLevel(
		levels,
		levels.length - 1,
		radix,
		chunkChars,
		digits,
		none,
		out,
		at,
		true,
	);
	while (cursor < at - 1 && out[cursor] == 48) cursor += 1;
	return cursor;
}
