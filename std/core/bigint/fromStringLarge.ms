import {
	addAndReturnOverflow,
	addDigitInPlace,
	compare,
	digitAdd2,
	digitMul,
	normalizedLength,
} from "./digits";
import { multiply, multiplySingle } from "./multiply";

export const FROM_STRING_LARGE_THRESHOLD: int32 = 300;

function endOf(length: int32, start: int32, count: int32): int32 {
	return start + count < length ? start + count : length;
}

// Pairs one-digit parts into `paired` and leaves each pair's multiplier where its parts stood.
function pairDigits(
	paired: Span<uint64>,
	parts: Span<uint64>,
	maxMultiplier: uint64,
	lastMultiplier: uint64,
	count: int32,
): int32 {
	let i: int32 = 0;
	while (i + 1 < count) {
		const first = parts[i];
		const second = parts[i + 1];
		const secondMultiplier = i == count - 2 ? lastMultiplier : maxMultiplier;
		let high: uint64 = 0;
		const low = digitMul(first, secondMultiplier, high);
		let carry: uint64 = 0;
		paired[i] = digitAdd2(low, second, carry);
		paired[i + 1] = high + carry;
		if (i > 0) {
			if (i > 2 && secondMultiplier != lastMultiplier) {
				parts[i] = parts[i - 2];
				parts[i + 1] = parts[i - 1];
			} else {
				let multiplierHigh: uint64 = 0;
				parts[i] = digitMul(maxMultiplier, secondMultiplier, multiplierHigh);
				parts[i + 1] = multiplierHigh;
			}
		}
		i += 2;
	}
	if (i < count) {
		paired[i] = parts[i];
		parts[i] = lastMultiplier;
		i += 2;
	}
	return i >> 1;
}

// Pairs parts of `partLength` digits into `paired` and leaves each pair's multiplier where its parts stood.
function pairParts(
	paired: Span<uint64>,
	parts: Span<uint64>,
	multipliers: Readonly<Span<uint64>>,
	count: int32,
	partLength: int32,
): int32 {
	const total = parts.length;
	const pairLength = partLength * 2;
	let i: int32 = 0;
	while (i + 1 < count) {
		const start = i * partLength;
		const next = start + partLength;
		const pairEnd = endOf(total, start, pairLength);
		const secondMultiplier = multipliers[next .. pairEnd];
		const pair = paired[start .. pairEnd];
		multiply(pair, parts[start .. next], secondMultiplier);
		if (addAndReturnOverflow(pair, parts[next .. pairEnd]) != 0) {
			throw new Error("internal: fromStringLarge part overflow");
		}
		if (i > 0) {
			const firstMultiplier = multipliers[start .. next];
			let copied = false;
			if (i > 2) {
				const previous = start - pairLength;
				if (
					compare(
						firstMultiplier,
						multipliers[previous .. previous + partLength],
					) == 0 &&
					compare(
						secondMultiplier,
						multipliers[previous + partLength .. start],
					) == 0
				) {
					copied = true;
					for (let k: int32 = 0; k < pairLength; k++) {
						parts[start + k] = parts[previous + k];
					}
				}
			}
			if (!copied) multiply(
				parts[start .. pairEnd],
				firstMultiplier,
				secondMultiplier,
			);
		}
		i += 2;
	}
	if (i < count) {
		const start = i * partLength;
		const partEnd = endOf(total, start, partLength);
		const pairEnd = endOf(total, start, pairLength);
		for (let k = start; k < partEnd; k++) paired[k] = parts[k];
		for (let k = partEnd; k < pairEnd; k++) paired[k] = 0;
		for (let k = start; k < partEnd; k++) parts[k] = multipliers[k];
		for (let k = partEnd; k < pairEnd; k++) parts[k] = 0;
		i += 2;
	}
	return i >> 1;
}

/**
 * The value of `parts`, most significant first, where each part but the last weighs `maxMultiplier` and the last
 * `lastMultiplier`, into `result`. `parts` is used as working space.
 */
export function fromStringLarge(
	result: Span<uint64>,
	parts: Span<uint64>,
	maxMultiplier: uint64,
	lastMultiplier: uint64,
): void {
	const total = parts.length;
	if (total < 2 || result.length < total) {
		throw new Error("internal: fromStringLarge operand lengths");
	}
	const spare: Span<uint64> = new Array<uint64>(total);
	const target = result[0 .. total];
	let count = pairDigits(target, parts, maxMultiplier, lastMultiplier, total);
	let partLength: int32 = 2;
	let turn: int32 = 1;
	while (count > 1) {
		if (turn == 0) {
			count = pairParts(target, parts, spare, count, partLength);
		} else if (turn == 1) {
			count = pairParts(spare, target, parts, count, partLength);
		} else {
			count = pairParts(parts, spare, target, count, partLength);
		}
		partLength *= 2;
		turn = (turn + 1) % 3;
	}
	if (turn == 0) {
		for (let i: int32 = 0; i < total; i++) target[i] = parts[i];
	} else if (turn == 2) {
		for (let i: int32 = 0; i < total; i++) target[i] = spare[i];
	}
	for (let i = total; i < result.length; i++) result[i] = 0;
}

function next(ref state: uint64): uint64 {
	let x = state;
	x = x ^ (x << 13);
	x = x ^ (x >> 7);
	x = x ^ (x << 17);
	state = x;
	return x;
}

function classicValue(
	parts: uint64[],
	maxMultiplier: uint64,
	lastMultiplier: uint64,
): uint64[] {
	const value = new Array<uint64>(parts.length);
	value[0] = parts[0];
	let used: int32 = 1;
	for (let i: int32 = 1; i < parts.length; i++) {
		const scale = i == parts.length - 1 ? lastMultiplier : maxMultiplier;
		multiplySingle(value[0 .. used + 1], value[0 .. used], scale);
		addDigitInPlace(value[0 .. used + 1], parts[i]);
		used += 1;
	}
	return value;
}

function mismatches(
	maxMultiplier: uint64,
	lastMultiplier: uint64,
	seed: uint64,
): int32 {
	let state = seed;
	let failures: int32 = 0;
	for (const count of [
		2,
		3,
		4,
		5,
		6,
		7,
		8,
		9,
		15,
		16,
		17,
		31,
		33,
		299,
		300,
		301,
		333,
		1000,
	]) {
		const parts = new Array<uint64>(count);
		for (let i: int32 = 0; i < count; i++) {
			const limit = i == count - 1 ? lastMultiplier : maxMultiplier;
			const kind = (next(state) >> 61) as int32;
			parts[i] = kind == 0 ? 0 : kind == 1 ? limit - 1 : next(state) % limit;
		}
		if (parts[0] == 0) parts[0] = 1;
		const expected = classicValue(parts, maxMultiplier, lastMultiplier);
		const result = new Array<uint64>(count + 2);
		result[count] = 7;
		result[count + 1] = 7;
		fromStringLarge(result, parts, maxMultiplier, lastMultiplier);
		if (
			compare(result, expected) != 0 || normalizedLength(result) > count
		) failures += 1;
	}
	return failures;
}

test "fromStringLarge: pairing parts gives what multiplying them in one by one gives" {
	assert mismatches(
		10000000000000000000,
		10000000000000000000,
		0x9E3779B97F4A7C15,
	) == 0;
	assert mismatches(10000000000000000000, 10, 0xD1B54A32D192ED03) == 0;
	assert mismatches(10000000000000000000, 1000000000, 0x2545F4914F6CDD1D) == 0;
	assert mismatches(4738381338321616896, 36, 0xBF58476D1CE4E5B9) == 0;
	assert mismatches(12157665459056928801, 3, 0x94D049BB133111EB) == 0;
}

test "fromStringLarge: two parts are the first times the last multiplier plus the last" {
	const parts: uint64[] = [0xFFFFFFFFFFFFFFFF, 5];
	const result = new Array<uint64>(2);
	fromStringLarge(result, parts, 10000000000000000000, 100);
	assert result[0] == 0xFFFFFFFFFFFFFFA1;
	assert result[1] == 99;
}

test "fromStringLarge: fewer than two parts or a short result is refused" {
	let message = "";
	try {
		fromStringLarge(new Array<uint64>(4), new Array<uint64>(1), 10, 10);
	} catch (error) {
		message = error.message;
	}
	assert message == "internal: fromStringLarge operand lengths";
	message = "";
	try {
		fromStringLarge(new Array<uint64>(2), new Array<uint64>(3), 10, 10);
	} catch (error) {
		message = error.message;
	}
	assert message == "internal: fromStringLarge operand lengths";
}
