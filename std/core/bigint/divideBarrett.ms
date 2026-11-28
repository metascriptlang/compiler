import {
	add,
	addAndReturnCarry,
	addAndReturnOverflow,
	addDigitInPlace,
	compare,
	countLeadingZeros,
	digitDiv,
	digitSub2,
	greaterThanOrEqual,
	subtractAndReturnBorrow,
	subtractDigitInPlace,
} from "./digits";
import { BURNIKEL_THRESHOLD, divideBurnikelZiegler } from "./divideBurnikel";
import {
	divideSchoolbook,
	divideSingle,
	putAt,
	shiftLeftBits,
	shiftRightBits,
} from "./divideSchoolbook";
import { multiply } from "./multiply";

export const BARRETT_THRESHOLD: int32 = 13310;
export const NEWTON_INVERSION_THRESHOLD: int32 = 50;

const INVERT_NEWTON_EXTRA_SPACE: int32 = 5;
const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;

export function divideBarrettScratchSpace(dividendLength: int32): int32 {
	return dividendLength + 2;
}

export function invertNewtonScratchSpace(length: int32): int32 {
	return 3 * length + 2 * INVERT_NEWTON_EXTRA_SPACE;
}

export function invertScratchSpace(length: int32): int32 {
	return length < NEWTON_INVERSION_THRESHOLD
		? 2 * length
		: invertNewtonScratchSpace(length);
}

export function invertBasecase(
	inverse: Span<uint64>,
	value: Readonly<Span<uint64>>,
	scratch: Span<uint64>,
): void {
	const n = value.length;
	const x = scratch[0 .. 2 * n];
	let borrow: uint64 = 0;
	for (let i: int32 = 0; i < n; i++) x[i] = 0;
	for (let i = n; i < 2 * n; i++) {
		x[i] = digitSub2(0, value[i - n], borrow, borrow);
	}
	if (n < BURNIKEL_THRESHOLD) {
		divideSchoolbook(inverse, inverse[0 .. 0], x, value);
	} else {
		divideBurnikelZiegler(inverse, inverse[0 .. 0], x, value);
	}
}

export function invertNewton(
	inverse: Span<uint64>,
	value: Readonly<Span<uint64>>,
	scratch: Span<uint64>,
): void {
	const vn = value.length;
	const uOffset = vn + INVERT_NEWTON_EXTRA_SPACE;
	const basecaseBits = (NEWTON_INVERSION_THRESHOLD - 1) * 64;
	let k = vn * 64;
	const targetFractionBits = new Array<int32>(32);
	let iteration: int32 = -1;
	while (k > basecaseBits) {
		iteration += 1;
		targetFractionBits[iteration] = k;
		k = (k - 1) / 2 + 1;
	}
	const initialDigits = k / 64 + 1;
	invertBasecase(inverse, value[vn - initialDigits .. vn], scratch);
	inverse[initialDigits] = inverse[initialDigits] + 1;
	let zLength = initialDigits + 1;
	while (true) {
		const z = inverse[0 .. zLength];
		multiply(scratch[0 .. 2 * zLength], z, z);
		const s = scratch[0 .. 2 * zLength - 1];
		const truncatedDigits = (2 * k + 2) / 64 + 1;
		const tLength = vn < truncatedDigits ? vn : truncatedDigits;
		const t = value[vn - tLength .. vn];
		const fractionDigits = (2 * k) / 64 + 1;
		const productLength = s.length + tLength;
		multiply(scratch[uOffset .. uOffset + productLength], s, t);
		const uLength = 1 + fractionDigits;
		const uStart = uOffset + productLength - uLength;
		const u = scratch[uStart .. uStart + uLength];
		const w = scratch[0 .. uLength];
		const paddingDigits = uLength - zLength;
		for (let i: int32 = 0; i < paddingDigits; i++) w[i] = 0;
		shiftLeftBits(w[paddingDigits .. uLength], z, 1);
		if (uLength > vn) {
			const from = uLength - vn - 1;
			const borrow = subtractAndReturnBorrow(
				inverse[0 .. vn],
				w[from .. from + vn],
				u[from .. from + vn],
			);
			const integerPart = w[uLength - 1] - u[uLength - 1] - borrow;
			if (integerPart == 2) {
				for (let i: int32 = 0; i < vn; i++) inverse[i] = ALL_ONES;
			}
			return;
		}
		zLength = uLength;
		subtractAndReturnBorrow(inverse[0 .. zLength], w, u);
		k = targetFractionBits[iteration];
		iteration -= 1;
	}
}

/**
 * 2^(128 * value.length) / value for a bit-normalized `value`, exact or off by one: the low `value.length` digits
 * go to `inverse` (one digit longer, for temporary use), above them stands an implied digit 1.
 */
export function invert(
	inverse: Span<uint64>,
	value: Readonly<Span<uint64>>,
	scratch: Span<uint64>,
): void {
	const vn = value.length;
	if (vn >= NEWTON_INVERSION_THRESHOLD) {
		return invertNewton(inverse, value, scratch);
	}
	if (vn == 1) {
		const d = value[0];
		inverse[0] = digitDiv(~d, ALL_ONES, d);
		inverse[1] = 0;
		return;
	}
	invertBasecase(inverse, value, scratch);
	if (inverse[vn] == 1) {
		for (let i: int32 = 0; i < vn; i++) inverse[i] = ALL_ONES;
		inverse[vn] = 0;
	}
}

/** `inverse` is invert() of the top `dividend.length - divisor.length` digits of the bit-normalized `divisor`, without its temporary digit. */
export function divideBarrettWithInverse(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
	inverse: Readonly<Span<uint64>>,
	scratch: Span<uint64>,
): void {
	const bLength = divisor.length;
	const iLength = inverse.length;
	if (
		iLength == 0 ||
		iLength != dividend.length - bLength ||
		iLength > bLength ||
		quotient.length <= iLength ||
		remainder.length < bLength ||
		scratch.length < divideBarrettScratchSpace(dividend.length)
	) {
		throw new Error("internal: divideBarrettWithInverse operand lengths");
	}
	const a1 = dividend[bLength .. dividend.length];
	const k = scratch[0 .. 2 * iLength];
	multiply(k, a1, inverse);
	const q = quotient[0 .. iLength + 1];
	add(q, k[iLength .. 2 * iLength], a1);
	const p = scratch[0 .. dividend.length + 1];
	multiply(p, divisor, q);
	const borrow = subtractAndReturnBorrow(remainder, dividend, p[0 .. bLength]);
	for (let i = bLength; i < remainder.length; i++) remainder[i] = 0;
	let rHigh = dividend[bLength] - p[bLength] - borrow;
	if (rHigh >> 63 == 1) {
		let qSub: uint64 = 0;
		while (true) {
			rHigh += addAndReturnCarry(remainder, remainder, divisor);
			qSub += 1;
			if (rHigh == 0) break;
		}
		subtractDigitInPlace(q, qSub);
	} else {
		let qAdd: uint64 = 0;
		while (rHigh != 0 || greaterThanOrEqual(remainder, divisor)) {
			rHigh -= subtractAndReturnBorrow(remainder, remainder, divisor);
			qAdd += 1;
		}
		addDigitInPlace(q, qAdd);
	}
	for (let i = iLength + 1; i < quotient.length; i++) quotient[i] = 0;
}

/** `dividend` is longer than `divisor`, and `quotient` is two digits longer than their difference: one is for temporary use. */
export function divideBarrett(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
): void {
	const bLength = divisor.length;
	const shift = countLeadingZeros(divisor[bLength - 1]);
	const dividendZeros = countLeadingZeros(dividend[dividend.length - 1]);
	const aLength = dividend.length + (shift > dividendZeros ? 1 : 0);
	const shiftedDivisor = new Array<uint64>(shift == 0 ? 0 : bLength);
	const shiftedDividend = new Array<uint64>(shift == 0 ? 0 : aLength);
	let a = dividend;
	let b = divisor;
	if (shift != 0) {
		shiftLeftBits(shiftedDivisor, divisor, shift);
		shiftLeftBits(shiftedDividend, dividend, shift);
		a = shiftedDividend;
		b = shiftedDivisor;
	}
	const barrettLength = aLength <= 2 * bLength ? aLength : 2 * bLength;
	const iLength = barrettLength - bLength;
	const inverseStorage = new Array<uint64>(iLength + 1);
	const invertSpace = invertScratchSpace(iLength);
	const divideSpace = divideBarrettScratchSpace(barrettLength);
	const scratch = new Array<uint64>(
		invertSpace > divideSpace ? invertSpace : divideSpace,
	);
	invert(inverseStorage, b[bLength - iLength .. bLength], scratch);
	const inverse = inverseStorage[0 .. iLength];
	if (aLength <= 2 * bLength) {
		divideBarrettWithInverse(quotient, remainder, a, b, inverse, scratch);
		shiftRightBits(remainder, remainder, shift);
		return;
	}
	const n = bLength;
	const t = (aLength - 1) / n + 1;
	const z = new Array<uint64>(2 * n);
	putAt(z, a[n * (t - 2) .. aLength], 2 * n);
	const qi = new Array<uint64>(n + 1);
	const ri = new Array<uint64>(n);
	divideBarrettWithInverse(qi, ri, z, b, inverse, scratch);
	const target = quotient[n * (t - 2) .. quotient.length];
	const copied = n + 1 < target.length ? n + 1 : target.length;
	for (let j = copied; j < n + 1; j++) {
		if (qi[j] != 0) {
			throw new Error("internal: divideBarrett: quotient too short");
		}
	}
	putAt(target, qi[0 .. copied], target.length);
	for (let i = t - 3; i >= 0; i--) {
		putAt(z[n .. 2 * n], ri, n);
		putAt(z, a[n * i .. aLength], n);
		divideBarrettWithInverse(qi, ri, z, b, inverse, scratch);
		putAt(quotient[n * i .. n * i + n], qi, n);
	}
	shiftRightBits(remainder, ri, shift);
}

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

function agrees(a: uint64[], b: uint64[]): boolean {
	const q = new Array<uint64>(a.length - b.length + 2);
	const r = new Array<uint64>(b.length);
	divideBarrett(q, r, a, b);
	const schoolQ = new Array<uint64>(a.length - b.length + 1);
	const schoolR = new Array<uint64>(b.length);
	if (b.length == 1) {
		schoolR[0] = divideSingle(schoolQ, a, b[0]);
	} else {
		divideSchoolbook(schoolQ, schoolR, a, b);
	}
	if (compare(q, schoolQ) != 0 || compare(r, schoolR) != 0) return false;
	const product = new Array<uint64>(q.length + b.length);
	multiply(product, q, b);
	if (addAndReturnOverflow(product, r) != 0) return false;
	return compare(product, a) == 0 && compare(r, b) < 0;
}

function sweepFailures(
	divisorTop: uint64,
	dividendTop: uint64,
	seed: uint64,
): int32 {
	let state = seed;
	let failures: int32 = 0;
	for (const bLength of [1, 2, 3, 49, 50, 51, 99, 100, 130]) {
		for (const aLength of [
			bLength + 1,
			bLength + 2,
			2 * bLength - 1,
			2 * bLength,
			2 * bLength + 1,
			3 * bLength,
			3 * bLength + 1,
			7 * bLength + 2,
		]) {
			if (aLength <= bLength) continue;
			const b = operand(bLength, divisorTop, state);
			const a = operand(aLength, dividendTop, state);
			if (!agrees(a, b)) failures += 1;
		}
	}
	return failures;
}

test "barrett: agrees with schoolbook for one-digit, basecase and Newton inverses, divisor top bit set" {
	assert sweepFailures(TOP_BIT | 0x1234, ALL_ONES, 0x9e3779b97f4a7c15) == 0;
	assert sweepFailures(ALL_ONES, 0x7fffffffffffffff, 0xc2b2ae3d27d4eb4f) == 0;
	assert sweepFailures(TOP_BIT, 1, 0x94d049bb133111eb) == 0;
}

test "barrett: agrees with schoolbook when the divisor needs a shift, with and without a longer shifted dividend" {
	assert sweepFailures(1, ALL_ONES, 0x165667b19e3779f9) == 0;
	assert sweepFailures(0x00ffffffffffffff, 1, 0x27d4eb2f165667c5) == 0;
	assert sweepFailures(
		0x4000000000000000,
		0x2000000000000000,
		0x85ebca77c2b2ae63,
	) == 0;
}

test "barrett: the smallest and the largest normalized divisors divide a saturated dividend" {
	for (const bLength of [1, 2, 49, 50, 64, 130]) {
		for (const aLength of [bLength + 1, 2 * bLength, 4 * bLength + 1]) {
			const smallest = new Array<uint64>(bLength);
			smallest[bLength - 1] = TOP_BIT;
			const largest = new Array<uint64>(bLength);
			for (let i: int32 = 0; i < bLength; i++) largest[i] = ALL_ONES;
			const a = new Array<uint64>(aLength);
			for (let i: int32 = 0; i < aLength; i++) a[i] = ALL_ONES;
			assert agrees(a, smallest);
			assert agrees(a, largest);
			a[aLength - 1] = 1;
			assert agrees(a, smallest);
			assert agrees(a, largest);
		}
	}
}

function inverseError(value: uint64[]): int32 {
	const n = value.length;
	const inverse = new Array<uint64>(n + 1);
	invert(inverse, value, new Array<uint64>(invertScratchSpace(n)));
	inverse[n] = 1;
	const one = new Array<uint64>(2 * n + 1);
	one[2 * n] = 1;
	const exact = new Array<uint64>(n + 2);
	if (n == 1) divideSingle(exact, one, value[0]);
	else divideSchoolbook(exact, exact[0 .. 0], one, value);
	if (compare(inverse, exact) == 0) return 0;
	const bumped = new Array<uint64>(n + 2);
	if (compare(inverse, exact) < 0) {
		for (let i: int32 = 0; i <= n; i++) bumped[i] = inverse[i];
		addDigitInPlace(bumped, 1);
		return compare(bumped, exact) == 0 ? -1 : -2;
	}
	for (let i: int32 = 0; i < n + 2; i++) bumped[i] = exact[i];
	addDigitInPlace(bumped, 1);
	return compare(bumped, inverse) == 0 ? 1 : 2;
}

test "barrett: an inverse is exact or off by one on every path" {
	let state: uint64 = 0xd6e8feb86659fd93;
	for (const n of [1, 2, 3, 48, 49, 50, 51, 64, 100, 150, 333]) {
		for (let round: int32 = 0; round < 4; round++) {
			const error = inverseError(
				operand(n, TOP_BIT | (next(state) >> 1), state),
			);
			assert error >= -1 && error <= 1;
		}
		const largest = new Array<uint64>(n);
		for (let i: int32 = 0; i < n; i++) largest[i] = ALL_ONES;
		const high = inverseError(largest);
		assert high >= -1 && high <= 1;
		const smallest = new Array<uint64>(n);
		smallest[n - 1] = TOP_BIT;
		assert inverseError(smallest) == -1;
	}
}

test "barrett: dividing with a precomputed inverse refuses operands of the wrong lengths" {
	let state: uint64 = 0xc4ceb9fe1a85ec53;
	const b = operand(8, TOP_BIT, state);
	const a = operand(12, 1, state);
	const inverse = new Array<uint64>(5);
	const scratch = new Array<uint64>(
		invertScratchSpace(4) + divideBarrettScratchSpace(12),
	);
	invert(inverse, b[4 .. 8], scratch);
	const q = new Array<uint64>(5);
	const r = new Array<uint64>(8);
	divideBarrettWithInverse(q, r, a, b, inverse[0 .. 4], scratch);
	const schoolQ = new Array<uint64>(5);
	const schoolR = new Array<uint64>(8);
	divideSchoolbook(schoolQ, schoolR, a, b);
	assert compare(q, schoolQ) == 0 && compare(r, schoolR) == 0;
	let message = "";
	try {
		divideBarrettWithInverse(q, r, a, b, inverse[0 .. 3], scratch);
	} catch (error) {
		message = error.message;
	}
	assert message == "internal: divideBarrettWithInverse operand lengths";
}
