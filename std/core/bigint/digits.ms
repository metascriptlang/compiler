@include("runtime/core/mulWide.h");

extern function msMulHi64(a: uint64, b: uint64): uint64;
extern function cClz64(value: uint64): int32 from "__builtin_clzll";

const HALF_DIGIT_BASE: uint64 = 4294967296;
const HALF_DIGIT_MASK: uint64 = 4294967295;
const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;

@inline
export function countLeadingZeros(value: uint64): int32 {
	if (value == 0) return 64;
	return cClz64(value);
}

@inline
export function digitAdd2(a: uint64, b: uint64, ref carry: uint64): uint64 {
	const result = a + b;
	carry = result < a ? 1 : 0;
	return result;
}

@inline
export function digitAdd3(
	a: uint64,
	b: uint64,
	c: uint64,
	ref carry: uint64,
): uint64 {
	let result = a + b;
	let carryOut: uint64 = result < a ? 1 : 0;
	result += c;
	if (result < c) carryOut += 1;
	carry = carryOut;
	return result;
}

@inline
export function digitSub(a: uint64, b: uint64, ref borrow: uint64): uint64 {
	const result = a - b;
	borrow = result > a ? 1 : 0;
	return result;
}

@inline
export function digitSub2(
	a: uint64,
	b: uint64,
	borrowIn: uint64,
	ref borrowOut: uint64,
): uint64 {
	let result = a - b;
	let borrowed: uint64 = result > a ? 1 : 0;
	if (result < borrowIn) borrowed += 1;
	result -= borrowIn;
	borrowOut = borrowed;
	return result;
}

@inline
export function digitMul(a: uint64, b: uint64, ref high: uint64): uint64 {
	high = msMulHi64(a, b);
	return a * b;
}

@inline
export function digitDiv(high: uint64, low: uint64, divisor: uint64): uint64 {
	const shift = countLeadingZeros(divisor);
	const shiftBits = shift as uint64;
	const normalizedDivisor = divisor << shiftBits;
	const vn1 = normalizedDivisor >> 32;
	const vn0 = normalizedDivisor & HALF_DIGIT_MASK;
	const lowShift = ((64 - shift) & 63) as uint64;
	const shiftIsZeroMask: uint64 = shift == 0 ? 0 : ALL_ONES;
	const un32 = (high << shiftBits) | ((low >> lowShift) & shiftIsZeroMask);
	const un10 = low << shiftBits;
	const un1 = un10 >> 32;
	const un0 = un10 & HALF_DIGIT_MASK;
	let q1 = un32 / vn1;
	let rhat = un32 - q1 * vn1;
	while (q1 >= HALF_DIGIT_BASE || q1 * vn0 > rhat * HALF_DIGIT_BASE + un1) {
		q1 -= 1;
		rhat += vn1;
		if (rhat >= HALF_DIGIT_BASE) break;
	}
	const un21 = un32 * HALF_DIGIT_BASE + un1 - q1 * normalizedDivisor;
	let q0 = un21 / vn1;
	rhat = un21 - q0 * vn1;
	while (q0 >= HALF_DIGIT_BASE || q0 * vn0 > rhat * HALF_DIGIT_BASE + un0) {
		q0 -= 1;
		rhat += vn1;
		if (rhat >= HALF_DIGIT_BASE) break;
	}
	return q1 * HALF_DIGIT_BASE + q0;
}

export function normalizedLength(digits: Readonly<Span<uint64>>): int32 {
	let length = digits.length;
	while (length > 0 && digits[length - 1] == 0) length -= 1;
	return length;
}

export function compareNoNormalize(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): int32 {
	const difference = left.length - right.length;
	if (difference != 0) return difference;
	let i = left.length - 1;
	while (i >= 0 && left[i] == right[i]) i -= 1;
	if (i < 0) return 0;
	return left[i] > right[i] ? 1 : -1;
}

export function compare(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): int32 {
	return compareNoNormalize(
		left[0..normalizedLength(left)],
		right[0..normalizedLength(right)],
	);
}

export function greaterThanOrEqual(
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): boolean {
	return compare(left, right) >= 0;
}

export function isDigitNormalized(digits: Readonly<Span<uint64>>): boolean {
	return digits.length == 0 || digits[digits.length - 1] != 0;
}

export function isBitNormalized(digits: Readonly<Span<uint64>>): boolean {
	if (digits.length == 0) {
		throw new Error("internal: isBitNormalized of empty digits");
	}
	return (digits[digits.length - 1] >> 63) == 1;
}

export function bitLength(digits: Readonly<Span<uint64>>): int32 {
	if (digits.length == 0) {
		throw new Error("internal: bitLength of empty digits");
	}
	return digits.length * 64 - countLeadingZeros(digits[digits.length - 1]);
}

export function addAndReturnOverflow(
	result: Span<uint64>,
	addend: Readonly<Span<uint64>>,
): uint64 {
	const addendLength = normalizedLength(addend);
	if (addendLength == 0) return 0;
	if (result.length < addendLength) {
		throw new Error("internal: addAndReturnOverflow destination too short");
	}
	let carry: uint64 = 0;
	let i: int32 = 0;
	while (i < addendLength) {
		result[i] = digitAdd3(result[i], addend[i], carry, carry);
		i += 1;
	}
	while (i < result.length && carry != 0) {
		result[i] = digitAdd2(result[i], carry, carry);
		i += 1;
	}
	return carry;
}

export function subAndReturnBorrow(
	result: Span<uint64>,
	subtrahend: Readonly<Span<uint64>>,
): uint64 {
	const subtrahendLength = normalizedLength(subtrahend);
	if (subtrahendLength == 0) return 0;
	if (result.length < subtrahendLength) {
		throw new Error("internal: subAndReturnBorrow destination too short");
	}
	let borrow: uint64 = 0;
	let i: int32 = 0;
	while (i < subtrahendLength) {
		result[i] = digitSub2(result[i], subtrahend[i], borrow, borrow);
		i += 1;
	}
	while (i < result.length && borrow != 0) {
		result[i] = digitSub(result[i], borrow, borrow);
		i += 1;
	}
	return borrow;
}

export function addDigitInPlace(digits: Span<uint64>, addend: uint64): void {
	let carry = addend;
	for (let i: int32 = 0; i < digits.length; i++) {
		digits[i] = digitAdd2(digits[i], carry, carry);
		if (carry == 0) return;
	}
	throw new Error("internal: addDigitInPlace carried past the top digit");
}

export function subtractDigitInPlace(
	digits: Span<uint64>,
	subtrahend: uint64,
): void {
	let borrow = subtrahend;
	for (let i: int32 = 0; i < digits.length; i++) {
		digits[i] = digitSub(digits[i], borrow, borrow);
		if (borrow == 0) return;
	}
	throw new Error("internal: subtractDigitInPlace borrowed past the top digit");
}

export function addAndReturnCarry(
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): uint64 {
	if (result.length < right.length || left.length < right.length) {
		throw new Error("internal: addAndReturnCarry destination too short");
	}
	let carry: uint64 = 0;
	for (let i: int32 = 0; i < right.length; i++) {
		result[i] = digitAdd3(left[i], right[i], carry, carry);
	}
	return carry;
}

export function subtractAndReturnBorrow(
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): uint64 {
	if (result.length < right.length || left.length < right.length) {
		throw new Error("internal: subtractAndReturnBorrow destination too short");
	}
	let borrow: uint64 = 0;
	for (let i: int32 = 0; i < right.length; i++) {
		result[i] = digitSub2(left[i], right[i], borrow, borrow);
	}
	return borrow;
}

export function add(
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): void {
	const longer = left.length < right.length ? right : left;
	const shorter = left.length < right.length ? left : right;
	if (result.length < longer.length) {
		throw new Error("internal: add destination too short");
	}
	let i: int32 = 0;
	let carry: uint64 = 0;
	while (i < shorter.length) {
		result[i] = digitAdd3(longer[i], shorter[i], carry, carry);
		i += 1;
	}
	while (i < longer.length) {
		result[i] = digitAdd2(longer[i], carry, carry);
		i += 1;
	}
	while (i < result.length) {
		result[i] = carry;
		carry = 0;
		i += 1;
	}
}

export function subtract(
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	right: Readonly<Span<uint64>>,
): void {
	const leftLength = normalizedLength(left);
	const rightLength = normalizedLength(right);
	if (result.length < leftLength || leftLength < rightLength) {
		throw new Error("internal: subtract destination too short");
	}
	let i: int32 = 0;
	let borrow: uint64 = 0;
	while (i < rightLength) {
		result[i] = digitSub2(left[i], right[i], borrow, borrow);
		i += 1;
	}
	while (i < leftLength) {
		result[i] = digitSub(left[i], borrow, borrow);
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function addSigned(
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	leftNegative: boolean,
	right: Readonly<Span<uint64>>,
	rightNegative: boolean,
): boolean {
	if (leftNegative == rightNegative) {
		add(result, left, right);
		return leftNegative;
	}
	if (greaterThanOrEqual(left, right)) {
		subtract(result, left, right);
		return leftNegative;
	}
	subtract(result, right, left);
	return !leftNegative;
}

export function subtractSigned(
	result: Span<uint64>,
	left: Readonly<Span<uint64>>,
	leftNegative: boolean,
	right: Readonly<Span<uint64>>,
	rightNegative: boolean,
): boolean {
	if (leftNegative != rightNegative) {
		add(result, left, right);
		return leftNegative;
	}
	if (greaterThanOrEqual(left, right)) {
		subtract(result, left, right);
		return leftNegative;
	}
	subtract(result, right, left);
	return !leftNegative;
}

export function addOne(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
): void {
	if (result.length < digits.length) {
		throw new Error("internal: addOne destination too short");
	}
	let carry: uint64 = 1;
	let i: int32 = 0;
	while (carry > 0 && i < digits.length) {
		result[i] = digitAdd2(digits[i], carry, carry);
		i += 1;
	}
	if (carry > 0) {
		if (i >= result.length) {
			throw new Error("internal: addOne carried past the destination");
		}
		result[i] = carry;
		i += 1;
	}
	while (i < digits.length) {
		result[i] = digits[i];
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function subtractOne(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
): void {
	if (result.length < digits.length) {
		throw new Error("internal: subtractOne destination too short");
	}
	let borrow: uint64 = 1;
	let i: int32 = 0;
	while (borrow > 0) {
		if (i >= digits.length) throw new Error("internal: subtractOne of zero");
		result[i] = digitSub(digits[i], borrow, borrow);
		i += 1;
	}
	while (i < digits.length) {
		result[i] = digits[i];
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function addResultLength(xLength: int32, yLength: int32): int32 {
	return (xLength > yLength ? xLength : yLength) + 1;
}

export function addSignedResultLength(
	xLength: int32,
	yLength: int32,
	sameSign: boolean,
): int32 {
	if (sameSign) return addResultLength(xLength, yLength);
	return xLength > yLength ? xLength : yLength;
}

export function subtractResultLength(xLength: int32, yLength: int32): int32 {
	return xLength;
}

export function subtractSignedResultLength(
	xLength: int32,
	yLength: int32,
	sameSign: boolean,
): int32 {
	if (sameSign) return xLength > yLength ? xLength : yLength;
	return addResultLength(xLength, yLength);
}

const MAX_DIGIT: uint64 = 0xFFFFFFFFFFFFFFFF;
const TOP_BIT: uint64 = 0x8000000000000000;

function same(actual: uint64[], expected: uint64[]): boolean {
	if (actual.length != expected.length) return false;
	for (let i: int32 = 0; i < actual.length; i++) {
		if (actual[i] != expected[i]) return false;
	}
	return true;
}

function refuses(run: () => void): boolean {
	try {
		run();
	} catch (e) {
		return true;
	}
	return false;
}

function reconstructs(high: uint64, low: uint64, divisor: uint64): boolean {
	const quotient = digitDiv(high, low, divisor);
	const remainder = low - quotient * divisor;
	if (remainder >= divisor) return false;
	let productHigh: uint64 = 0;
	const productLow = digitMul(quotient, divisor, productHigh);
	const sum = productLow + remainder;
	const carry: uint64 = sum < productLow ? 1 : 0;
	return sum == low && productHigh + carry == high;
}

function nextRandom(state: uint64): uint64 {
	let x = state;
	x = x ^ (x << 13);
	x = x ^ (x >> 7);
	x = x ^ (x << 17);
	return x;
}

test "countLeadingZeros pins zero, one, the top bit and all ones" {
	assert countLeadingZeros(0) == 64;
	assert countLeadingZeros(1) == 63;
	assert countLeadingZeros(TOP_BIT) == 0;
	assert countLeadingZeros(MAX_DIGIT) == 0;
}

test "countLeadingZeros of bit k is 63 minus k" {
	for (let k: int32 = 0; k < 64; k++) {
		const bit = (1 as uint64) << (k as uint64);
		assert countLeadingZeros(bit) == 63 - k;
		assert countLeadingZeros(bit | (bit - 1)) == 63 - k;
	}
}

test "digitAdd2 carries out of the top and only then" {
	let carry: uint64 = 9;
	assert digitAdd2(MAX_DIGIT, 1, carry) == 0 && carry == 1;
	assert digitAdd2(MAX_DIGIT, 0, carry) == MAX_DIGIT && carry == 0;
	assert digitAdd2(2, 3, carry) == 5 && carry == 0;
}

test "digitAdd3 carries from the first addition alone" {
	let carry: uint64 = 9;
	assert digitAdd3(MAX_DIGIT, 1, 0, carry) == 0 && carry == 1;
}

test "digitAdd3 carries from the second addition alone" {
	let carry: uint64 = 9;
	assert digitAdd3(1, 0, MAX_DIGIT, carry) == 0 && carry == 1;
}

test "digitAdd3 carries twice when both additions overflow" {
	let carry: uint64 = 9;
	assert digitAdd3(MAX_DIGIT, MAX_DIGIT, MAX_DIGIT, carry) == MAX_DIGIT - 2;
	assert carry == 2;
	assert digitAdd3(1, 2, 3, carry) == 6 && carry == 0;
}

test "digitSub borrows exactly when the subtrahend is larger" {
	let borrow: uint64 = 9;
	assert digitSub(0, 1, borrow) == MAX_DIGIT && borrow == 1;
	assert digitSub(5, 3, borrow) == 2 && borrow == 0;
	assert digitSub(5, 5, borrow) == 0 && borrow == 0;
}

test "digitSub2 borrows from the subtrahend alone" {
	let borrow: uint64 = 9;
	assert digitSub2(0, 1, 0, borrow) == MAX_DIGIT && borrow == 1;
}

test "digitSub2 borrows from the incoming borrow alone" {
	let borrow: uint64 = 9;
	assert digitSub2(0, 0, 1, borrow) == MAX_DIGIT && borrow == 1;
	assert digitSub2(5, 5, 1, borrow) == MAX_DIGIT && borrow == 1;
	assert digitSub2(3, 1, 1, borrow) == 1 && borrow == 0;
}

test "digitSub2 borrows once when both parts just cover the minuend" {
	let borrow: uint64 = 9;
	assert digitSub2(0, MAX_DIGIT, 1, borrow) == 0 && borrow == 1;
}

test "digitMul gives the high word of max times max" {
	let high: uint64 = 0;
	assert digitMul(MAX_DIGIT, MAX_DIGIT, high) == 1;
	assert high == MAX_DIGIT - 1;
}

test "digitMul carries between half digits of mixed products" {
	let high: uint64 = 0;
	assert digitMul(4294967296, 4294967296, high) == 0 && high == 1;
	assert digitMul(4294967295, 4294967297, high) == MAX_DIGIT && high == 0;
	assert digitMul(4294967296, 0xFFFFFFFF00000000, high) == 0;
	assert high == 4294967295;
}

test "digitDiv of a bit-normalized divisor" {
	assert digitDiv(1, 0, TOP_BIT) == 2;
	assert reconstructs(TOP_BIT - 1, MAX_DIGIT, TOP_BIT);
	assert digitDiv(TOP_BIT - 1, MAX_DIGIT, TOP_BIT) == MAX_DIGIT;
}

test "digitDiv of a divisor whose top bit is clear" {
	assert digitDiv(1, 0, 3) == 6148914691236517205;
	assert reconstructs(1, 0, 3);
	assert reconstructs(5, 12345, 7);
	assert reconstructs(1, 99, 0x0000000100000001);
}

test "digitDiv with a zero shift is the divisor's top bit set" {
	assert reconstructs(0, MAX_DIGIT, MAX_DIGIT);
	assert digitDiv(0, 100, TOP_BIT + 1) == 0;
	assert reconstructs(TOP_BIT, 5, TOP_BIT + 1);
}

test "digitDiv with the largest legal high word returns the largest quotient" {
	assert digitDiv(2, MAX_DIGIT, 3) == MAX_DIGIT;
	assert digitDiv(MAX_DIGIT - 1, MAX_DIGIT, MAX_DIGIT) == MAX_DIGIT;
	assert reconstructs(MAX_DIGIT - 1, MAX_DIGIT, MAX_DIGIT);
}

test "digitDiv reconstructs its dividend over a seeded sweep" {
	let state: uint64 = 88172645463325252;
	let failures: int32 = 0;
	for (let n: int32 = 0; n < 20000; n++) {
		state = nextRandom(state);
		const low = state;
		state = nextRandom(state);
		const divisor = (state >> ((nextRandom(state) % 64))) | 1;
		state = nextRandom(state);
		const high = state % divisor;
		if (!reconstructs(high, low, divisor)) failures += 1;
	}
	assert failures == 0;
}

test "normalizedLength drops leading zero digits only" {
	assert normalizedLength([0, 0]) == 0;
	assert normalizedLength([1, 0, 0]) == 1;
	assert normalizedLength([0, 1]) == 2;
	assert normalizedLength([]) == 0;
}

test "compare ignores leading zero digits" {
	assert compare([1, 0, 0], [1]) == 0;
	assert compare([1, 0], [2]) < 0;
	assert compare([0, 1], [5, 0, 0]) > 0;
	assert compare([0, 0], []) == 0;
	assert greaterThanOrEqual([7, 0], [7]);
	assert !greaterThanOrEqual([6], [0, 1]);
}

test "compareNoNormalize counts a leading zero digit" {
	assert compareNoNormalize([1, 0], [1]) > 0;
	assert compareNoNormalize([1], [1, 0]) < 0;
	assert compareNoNormalize([1, 2], [1, 3]) < 0;
	assert compareNoNormalize([4, 3], [1, 3]) > 0;
	assert compareNoNormalize([4, 3], [4, 3]) == 0;
}

test "isDigitNormalized is true for no digits and for a nonzero top digit" {
	assert isDigitNormalized([]);
	assert isDigitNormalized([0, 1]);
	assert !isDigitNormalized([1, 0]);
}

test "isBitNormalized reads the top bit of the top digit" {
	assert isBitNormalized([0, TOP_BIT]);
	assert !isBitNormalized([MAX_DIGIT, 1]);
	assert refuses((): void => { isBitNormalized([]); });
}

test "bitLength counts from the highest set bit of the top digit" {
	assert bitLength([1]) == 1;
	assert bitLength([0, 1]) == 65;
	assert bitLength([MAX_DIGIT]) == 64;
	assert bitLength([0, TOP_BIT]) == 128;
	assert refuses((): void => { bitLength([]); });
}

test "add carries across every digit and grows by one" {
	const result: uint64[] = [7, 7, 7, 7, 7];
	add(result, [MAX_DIGIT, MAX_DIGIT, MAX_DIGIT, MAX_DIGIT], [1]);
	assert same(result, [0, 0, 0, 0, 1]);
}

test "add is symmetric in the operand lengths" {
	const forward: uint64[] = [7, 7, 7, 7, 7];
	const backward: uint64[] = [7, 7, 7, 7, 7];
	const longer: uint64[] = [MAX_DIGIT, MAX_DIGIT, 3, MAX_DIGIT];
	const shorter: uint64[] = [1, 1];
	add(forward, longer, shorter);
	add(backward, shorter, longer);
	assert same(forward, [0, 1, 4, MAX_DIGIT, 0]);
	assert same(backward, forward);
}

test "subtract borrows across every digit and zero-fills the rest" {
	const result: uint64[] = [7, 7, 7, 7, 7];
	subtract(result, [0, 0, 0, 0, 1], [1]);
	assert same(result, [MAX_DIGIT, MAX_DIGIT, MAX_DIGIT, MAX_DIGIT, 0]);
}

test "subtract normalizes both operands before sizing the destination" {
	const result: uint64[] = [7];
	subtract(result, [5, 0, 0], [3, 0]);
	assert same(result, [2]);
}

test "adding then subtracting an unequal-length operand restores it" {
	let state: uint64 = 2463534242;
	let failures: int32 = 0;
	for (let n: int32 = 0; n < 300; n++) {
		state = nextRandom(state);
		const xLength = (state % 6) as int32 + 1;
		state = nextRandom(state);
		const yLength = (state % 6) as int32 + 1;
		const x: uint64[] = [];
		const y: uint64[] = [];
		for (let i: int32 = 0; i < xLength; i++) {
			state = nextRandom(state);
			x.push(n % 3 == 0 ? MAX_DIGIT : state);
		}
		for (let i: int32 = 0; i < yLength; i++) {
			state = nextRandom(state);
			y.push(n % 3 == 0 ? MAX_DIGIT : state);
		}
		const sumLength = addResultLength(xLength, yLength);
		const sum: uint64[] = [];
		const back: uint64[] = [];
		for (let i: int32 = 0; i < sumLength; i++) {
			sum.push(0);
			back.push(0);
		}
		add(sum, x, y);
		subtract(back, sum, y);
		const original: uint64[] = [];
		for (let i: int32 = 0; i < sumLength; i++) {
			original.push(i < xLength ? x[i] : 0);
		}
		if (!same(back, original)) failures += 1;
	}
	assert failures == 0;
}

test "addAndReturnOverflow carries out and ignores addend leading zeros" {
	const result: uint64[] = [MAX_DIGIT, MAX_DIGIT];
	assert addAndReturnOverflow(result, [1, 0, 0]) == 1;
	assert same(result, [0, 0]);
	const untouched: uint64[] = [4, 5];
	assert addAndReturnOverflow(untouched, [0, 0]) == 0;
	assert same(untouched, [4, 5]);
}

test "subAndReturnBorrow borrows out and ignores subtrahend leading zeros" {
	const result: uint64[] = [0, 0];
	assert subAndReturnBorrow(result, [1, 0, 0]) == 1;
	assert same(result, [MAX_DIGIT, MAX_DIGIT]);
	const untouched: uint64[] = [4, 5];
	assert subAndReturnBorrow(untouched, [0]) == 0;
	assert same(untouched, [4, 5]);
}

test "addAndReturnCarry adds exactly the digits of the shorter operand" {
	const result: uint64[] = [9, 9, 9];
	assert addAndReturnCarry(result, [MAX_DIGIT, MAX_DIGIT, 3], [1, 1]) == 1;
	assert same(result, [0, 1, 9]);
}

test "subtractAndReturnBorrow subtracts only the shorter operand's digits" {
	const result: uint64[] = [9, 9, 9];
	assert subtractAndReturnBorrow(result, [0, 5, 3], [1, 2]) == 0;
	assert same(result, [MAX_DIGIT, 2, 9]);
	assert subtractAndReturnBorrow(result, [0, 0], [1, 0]) == 1;
	assert same(result, [MAX_DIGIT, MAX_DIGIT, 9]);
}

test "the carry and borrow forms work in place on one array" {
	const sum: uint64[] = [MAX_DIGIT, 2, 3];
	assert addAndReturnCarry(sum, sum, [1, 1]) == 0;
	assert same(sum, [0, 4, 3]);
	const difference: uint64[] = [0, 4, 3];
	assert subtractAndReturnBorrow(difference, difference, [1, 1]) == 0;
	assert same(difference, [MAX_DIGIT, 2, 3]);
}

test "addDigitInPlace ripples a carry through all-ones digits" {
	const digits: uint64[] = [MAX_DIGIT, MAX_DIGIT, 0];
	addDigitInPlace(digits, 1);
	assert same(digits, [0, 0, 1]);
	assert refuses((): void => { addDigitInPlace([MAX_DIGIT], 1); });
}

test "subtractDigitInPlace ripples a borrow through zero digits" {
	const digits: uint64[] = [0, 0, 1];
	subtractDigitInPlace(digits, 1);
	assert same(digits, [MAX_DIGIT, MAX_DIGIT, 0]);
	assert refuses((): void => { subtractDigitInPlace([0], 1); });
}

test "addSigned matches signed addition on every sign pair and order" {
	let failures: int32 = 0;
	for (const leftNegative of [false, true]) {
		for (const rightNegative of [false, true]) {
			for (const swap of [false, true]) {
				const leftValue: int64 = swap ? 3 : 5;
				const rightValue: int64 = swap ? 5 : 3;
				const expected = (leftNegative ? -leftValue : leftValue) +
					(rightNegative ? -rightValue : rightValue);
				const result: uint64[] = [0, 0];
				const negative = addSigned(
					result,
					[leftValue as uint64],
					leftNegative,
					[rightValue as uint64],
					rightNegative,
				);
				const magnitude = (expected < 0 ? -expected : expected) as uint64;
				if (negative != (expected < 0) || !same(result, [magnitude, 0])) {
					failures += 1;
				}
			}
		}
	}
	assert failures == 0;
}

test "subtractSigned matches signed subtraction on every sign pair and order" {
	let failures: int32 = 0;
	for (const leftNegative of [false, true]) {
		for (const rightNegative of [false, true]) {
			for (const swap of [false, true]) {
				const leftValue: int64 = swap ? 3 : 5;
				const rightValue: int64 = swap ? 5 : 3;
				const expected = (leftNegative ? -leftValue : leftValue) -
					(rightNegative ? -rightValue : rightValue);
				const result: uint64[] = [0, 0];
				const negative = subtractSigned(
					result,
					[leftValue as uint64],
					leftNegative,
					[rightValue as uint64],
					rightNegative,
				);
				const magnitude = (expected < 0 ? -expected : expected) as uint64;
				if (negative != (expected < 0) || !same(result, [magnitude, 0])) {
					failures += 1;
				}
			}
		}
	}
	assert failures == 0;
}

test "addOne on all-ones grows a digit" {
	const result: uint64[] = [7, 7, 7];
	addOne(result, [MAX_DIGIT, MAX_DIGIT]);
	assert same(result, [0, 0, 1]);
}

test "addOne copies the untouched digits and zero-fills the rest" {
	const result: uint64[] = [7, 7, 7, 7];
	addOne(result, [4, 5]);
	assert same(result, [5, 5, 0, 0]);
}

test "subtractOne on a power of two borrows through the zero digits" {
	const result: uint64[] = [7, 7, 7];
	subtractOne(result, [0, 0, 1]);
	assert same(result, [MAX_DIGIT, MAX_DIGIT, 0]);
	const small: uint64[] = [7, 7];
	subtractOne(small, [5, 9]);
	assert same(small, [4, 9]);
}

test "subtractOne refuses zero" {
	assert refuses((): void => { subtractOne([0, 0], [0, 0]); });
}

test "every vector function refuses a destination that is too short" {
	const one: uint64[] = [0];
	const two: uint64[] = [1, 1];
	assert refuses((): void => { add(one, two, two); });
	assert refuses((): void => { subtract(one, two, two); });
	assert refuses((): void => { subtract([0, 0], [1], two); });
	assert refuses((): void => { addAndReturnOverflow(one, two); });
	assert refuses((): void => { subAndReturnBorrow(one, two); });
	assert refuses((): void => { addAndReturnCarry(one, two, two); });
	assert refuses((): void => { addAndReturnCarry([0, 0], one, two); });
	assert refuses((): void => { subtractAndReturnBorrow(one, two, two); });
	assert refuses((): void => { subtractAndReturnBorrow([0, 0], one, two); });
	assert refuses((): void => { addOne(one, two); });
	assert refuses((): void => { addOne([0, 0], [MAX_DIGIT, MAX_DIGIT]); });
	assert refuses((): void => { subtractOne(one, two); });
}

test "result lengths follow the operand lengths and signs" {
	assert addResultLength(2, 3) == 4;
	assert addSignedResultLength(2, 3, true) == 4;
	assert addSignedResultLength(2, 3, false) == 3;
	assert subtractResultLength(5, 2) == 5;
	assert subtractSignedResultLength(2, 3, true) == 3;
	assert subtractSignedResultLength(2, 3, false) == 4;
}
