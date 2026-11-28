import {
	addAndReturnCarry,
	addAndReturnOverflow,
	compare,
	compareNoNormalize,
	countLeadingZeros,
	normalizedLength,
	subtract,
	subtractAndReturnBorrow,
	subtractDigitInPlace,
} from "./digits";
import {
	clearFrom,
	divideSchoolbook,
	divideSingle,
	putAt,
	shiftLeftBits,
	shiftRightBits,
} from "./divideSchoolbook";
import { multiply } from "./multiply";

export const BURNIKEL_THRESHOLD: int32 = 57;

const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;

function specialCompare(
	aHigh: uint64,
	a: Readonly<Span<uint64>>,
	b: Readonly<Span<uint64>>,
): int32 {
	const bLength = normalizedLength(b);
	const aLength = aHigh == 0 ? normalizedLength(a) : a.length + 1;
	const difference = aLength - bLength;
	if (difference != 0) return difference;
	let i = aLength - 1;
	if (aHigh != 0) {
		if (aHigh > b[i]) return 1;
		if (aHigh < b[i]) return -1;
		i -= 1;
	}
	while (i >= 0 && a[i] == b[i]) i -= 1;
	if (i < 0) return 0;
	return a[i] > b[i] ? 1 : -1;
}

function divideBasecase(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
): void {
	const a = dividend[0 .. normalizedLength(dividend)];
	const b = divisor[0 .. normalizedLength(divisor)];
	const order = compareNoNormalize(a, b);
	if (order <= 0) {
		clearFrom(quotient, 0);
		if (order == 0) {
			clearFrom(remainder, 0);
			quotient[0] = 1;
		} else {
			putAt(remainder, a, remainder.length);
		}
		return;
	}
	if (b.length == 1) {
		remainder[0] = divideSingle(quotient, a, b[0]);
		return;
	}
	divideSchoolbook(quotient, remainder, a, b);
}

function divideThreeHalvesByTwo(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	upper: Readonly<Span<uint64>>,
	lower: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
	scratch: Span<uint64>,
): void {
	const n = divisor.length / 2;
	const a1 = upper[n .. 2 * n];
	const b1 = divisor[n .. 2 * n];
	const b2 = divisor[0 .. n];
	const r1 = remainder[n .. 2 * n];
	let r1High: uint64 = 0;
	if (compare(a1, b1) < 0) {
		divideTwoByOne(quotient, r1, upper, b1, scratch);
	} else {
		for (let i: int32 = 0; i < quotient.length; i++) quotient[i] = ALL_ONES;
		subtract(r1, a1, b1);
		if (normalizedLength(r1) > 0) r1High = r1[0];
		r1High += addAndReturnCarry(r1, upper[0 .. n], b1);
	}
	const product = scratch[0 .. 2 * n];
	multiply(product, quotient, b2);
	putAt(remainder, lower, n);
	while (specialCompare(r1High, remainder, product) < 0) {
		r1High += addAndReturnCarry(remainder, remainder, divisor);
		subtractDigitInPlace(quotient, 1);
	}
	subtractAndReturnBorrow(remainder, remainder, product);
}

function divideTwoByOne(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
	scratch: Span<uint64>,
): void {
	const n = divisor.length;
	if ((n & 1) == 1 || n < BURNIKEL_THRESHOLD) {
		return divideBasecase(quotient, remainder, dividend, divisor);
	}
	const half = n / 2;
	const r1 = new Array<uint64>(n);
	divideThreeHalvesByTwo(
		quotient[half .. n],
		r1,
		dividend[n .. 2 * n],
		dividend[half .. n],
		divisor,
		scratch,
	);
	divideThreeHalvesByTwo(
		quotient[0 .. half],
		remainder,
		r1,
		dividend[0 .. half],
		divisor,
		scratch,
	);
}

export function divideBurnikelZiegler(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
): void {
	const s = divisor.length;
	const m = 1 << (64 - countLeadingZeros((s / BURNIKEL_THRESHOLD) as uint64));
	const n = ((s - 1) / m + 1) * m;
	const sigma = countLeadingZeros(divisor[s - 1]);
	const digitShift = n - s;
	const b = new Array<uint64>(n);
	shiftLeftBits(b[digitShift .. n], divisor, sigma);
	for (let i: int32 = 0; i < digitShift; i++) b[i] = 0;
	const top = dividend[dividend.length - 1];
	const extraDigit = countLeadingZeros(top) < sigma + 1 ? 1 : 0;
	const r = dividend.length + digitShift + extraDigit;
	const a = new Array<uint64>(r);
	shiftLeftBits(a[digitShift .. r], dividend, sigma);
	for (let i: int32 = 0; i < digitShift; i++) a[i] = 0;
	const blocks = (r - 1) / n + 1;
	const t = blocks < 2 ? 2 : blocks;
	const z = new Array<uint64>(2 * n);
	putAt(z, a[n * (t - 2) .. r], 2 * n);
	const scratch = new Array<uint64>(n >= BURNIKEL_THRESHOLD ? n : 0);
	const ri = new Array<uint64>(n);
	const qTop = new Array<uint64>(n);
	divideTwoByOne(qTop, ri, z, b, scratch);
	const qTopLength = normalizedLength(qTop);
	if (n * (t - 2) + qTopLength > quotient.length) {
		throw new Error("internal: divideBurnikelZiegler: quotient too short");
	}
	const target = quotient[n * (t - 2) .. quotient.length];
	putAt(target, qTop[0 .. qTopLength], target.length);
	for (let i = t - 3; i >= 0; i--) {
		putAt(z[n .. 2 * n], ri, n);
		putAt(z, a[n * i .. r], n);
		divideTwoByOne(quotient[i * n .. i * n + n], ri, z, b, scratch);
	}
	if (remainder.length != 0) {
		shiftRightBits(remainder, ri[digitShift .. n], sigma);
	}
}

const FILL: uint64 = 0xdeadbeefdeadbeef;
const TOP_BIT: uint64 = 0x8000000000000000;

function next(ref state: uint64): uint64 {
	let x = state;
	x = x ^ (x << 13);
	x = x ^ (x >> 7);
	x = x ^ (x << 17);
	state = x;
	return x;
}

function biasedDigits(count: int32, ref state: uint64): uint64[] {
	const digits = new Array<uint64>(count);
	for (let i: int32 = 0; i < count; i++) {
		const kind = (next(state) >> 61) as int32;
		if (kind == 0) digits[i] = 0;
		else if (kind == 1) digits[i] = ALL_ONES;
		else if (kind == 2) digits[i] = TOP_BIT;
		else if (kind == 3) digits[i] = 1;
		else digits[i] = next(state);
	}
	return digits;
}

function operand(count: int32, top: uint64, ref state: uint64): uint64[] {
	const digits = biasedDigits(count, state);
	digits[count - 1] = top;
	return digits;
}

function rebuilds(
	quotient: uint64[],
	divisor: uint64[],
	remainder: uint64[],
	dividend: uint64[],
): boolean {
	const product = new Array<uint64>(quotient.length + divisor.length);
	multiply(product, quotient, divisor);
	if (addAndReturnOverflow(product, remainder) != 0) return false;
	return compare(product, dividend) == 0 && compare(remainder, divisor) < 0;
}

function agrees(a: uint64[], b: uint64[]): boolean {
	const q = new Array<uint64>(a.length - b.length + 1);
	const r = new Array<uint64>(b.length);
	divideBurnikelZiegler(q, r, a, b);
	const schoolQ = new Array<uint64>(a.length - b.length + 1);
	const schoolR = new Array<uint64>(b.length);
	divideSchoolbook(schoolQ, schoolR, a, b);
	return (
		compare(q, schoolQ) == 0 && compare(r, schoolR) == 0 && rebuilds(q, b, r, a)
	);
}

function sweepFailures(
	divisorTop: uint64,
	dividendTop: uint64,
	seed: uint64,
): int32 {
	let state = seed;
	let failures: int32 = 0;
	for (const bLength of [57, 58, 59, 113, 114, 115, 116, 200, 228, 232, 456]) {
		for (const aLength of [
			bLength,
			bLength + 1,
			2 * bLength - 1,
			2 * bLength,
			2 * bLength + 1,
			3 * bLength,
			5 * bLength + 3,
		]) {
			const b = operand(bLength, divisorTop, state);
			const a = operand(aLength, dividendTop, state);
			if (aLength == bLength && compare(a, b) < 0) {
				for (let i: int32 = 0; i < bLength; i++) a[i] = b[i];
				a[0] = a[0] | 1;
			}
			if (!agrees(a, b)) failures += 1;
		}
	}
	return failures;
}

test "burnikel: agrees with schoolbook around 57 divisor digits and at every split depth, divisor top bit set" {
	assert sweepFailures(TOP_BIT | 0x1234, ALL_ONES, 0x9e3779b97f4a7c15) == 0;
	assert sweepFailures(ALL_ONES, 0x7fffffffffffffff, 0xc2b2ae3d27d4eb4f) == 0;
}

test "burnikel: agrees with schoolbook when the divisor needs a normalization shift, with and without the extra dividend digit" {
	assert sweepFailures(1, ALL_ONES, 0x165667b19e3779f9) == 0;
	assert sweepFailures(0x00ffffffffffffff, 1, 0x27d4eb2f165667c5) == 0;
	assert sweepFailures(
		0x4000000000000000,
		0x2000000000000000,
		0x85ebca77c2b2ae63,
	) == 0;
}

test "burnikel: an exact multiple leaves remainder zero and a quotient with zero digits comes back whole" {
	let state: uint64 = 0xd6e8feb86659fd93;
	for (const bLength of [57, 116, 232]) {
		const b = operand(bLength, TOP_BIT | 7, state);
		const q: uint64[] = new Array<uint64>(bLength + 5);
		for (let i: int32 = 0; i < q.length; i++) q[i] =
			i % 3 == 0 ? next(state) : 0;
		q[q.length - 1] = 3;
		const a = new Array<uint64>(q.length + bLength);
		multiply(a, q, b);
		const aLength = normalizedLength(a);
		const exactQ = new Array<uint64>(aLength - bLength + 1);
		const exactR = filled(bLength + 2);
		divideBurnikelZiegler(exactQ, exactR, a[0 .. aLength], b);
		assert compare(exactQ, q) == 0;
		assert normalizedLength(exactR) == 0;
		const r = operand(bLength - 1, 5, state);
		assert addAndReturnOverflow(a, r) == 0;
		const withR = new Array<uint64>(aLength - bLength + 1);
		const gotR = new Array<uint64>(bLength);
		divideBurnikelZiegler(withR, gotR, a[0 .. aLength], b);
		assert compare(withR, q) == 0;
		assert compare(gotR, r) == 0;
	}
}

function filled(length: int32): uint64[] {
	const digits = new Array<uint64>(length);
	for (let i: int32 = 0; i < length; i++) digits[i] = FILL;
	return digits;
}

test "burnikel: saturated halves take the all-ones quotient estimate" {
	let state: uint64 = 0xff51afd7ed558ccd;
	for (const bLength of [58, 116, 232]) {
		const b = new Array<uint64>(bLength);
		for (let i: int32 = 0; i < bLength; i++) b[i] =
			i < bLength / 2 ? next(state) : ALL_ONES;
		const a = new Array<uint64>(2 * bLength);
		for (let i: int32 = 0; i < a.length; i++) a[i] = ALL_ONES;
		a[a.length - 1] = 0x7fffffffffffffff;
		assert agrees(a, b);
		for (let i: int32 = 0; i < bLength / 2; i++) b[i] = 0;
		assert agrees(a, b);
	}
}

test "burnikel: an empty remainder is left alone and a longer quotient and remainder are zero filled" {
	let state: uint64 = 0xc4ceb9fe1a85ec53;
	const b = operand(120, 0x0000000100000000, state);
	const a = operand(400, ALL_ONES, state);
	const q = new Array<uint64>(281);
	const r = new Array<uint64>(120);
	divideBurnikelZiegler(q, r, a, b);
	const onlyQ = filled(290);
	divideBurnikelZiegler(onlyQ, onlyQ[0 .. 0], a, b);
	assert compare(onlyQ, q) == 0;
	for (let i: int32 = 281; i < 290; i++) assert onlyQ[i] == 0;
	const longR = filled(130);
	divideBurnikelZiegler(filled(281), longR, a, b);
	assert compare(longR, r) == 0;
	for (let i: int32 = 120; i < 130; i++) assert longR[i] == 0;
}

test "burnikel: a quotient that cannot hold its top digits is refused" {
	let state: uint64 = 0x2545f4914f6cdd1d;
	const b = operand(60, TOP_BIT, state);
	const a = operand(200, ALL_ONES, state);
	for (const length of [100, 125, 140]) {
		let message = "";
		try {
			divideBurnikelZiegler(
				new Array<uint64>(length),
				new Array<uint64>(60),
				a,
				b,
			);
		} catch (error) {
			message = error.message;
		}
		assert message == "internal: divideBurnikelZiegler: quotient too short";
	}
}
