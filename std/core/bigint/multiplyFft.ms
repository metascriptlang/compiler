import {
	countLeadingZeros,
	digitAdd2,
	digitAdd3,
	digitSub,
	digitSub2,
} from "./digits";

export const FFT_INNER_THRESHOLD: int32 = 200;

const LOG2_DIGIT_BITS: int32 = 6;
const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;
const NOTHING_ZERO: int32 = 0x7FFFFFFF;

// The modulus is 2^(64 * k) + 1 with k one less than the length of the digits: the top digit of a
// reduced value is 0, or 1 above k zero digits.

function modFnHelper(x: Ptr<uint64>, length: int32, high: uint64): void {
	if (high >> 63 == 0) {
		let borrow = high;
		x[length - 1] = 0;
		for (let i: int32 = 0; i < length; i++) {
			x[i] = digitSub(x[i], borrow, borrow);
			if (borrow == 0) break;
		}
	} else {
		let carry = 0 - high;
		x[length - 1] = 0;
		for (let i: int32 = 0; i < length; i++) {
			x[i] = digitAdd2(x[i], carry, carry);
			if (carry == 0) break;
		}
	}
}

export function modFn(x: Ptr<uint64>, length: int32): void {
	const k = length - 1;
	let high = x[k];
	if (high == 0) return;
	modFnHelper(x, length, high);
	high = x[k];
	if (high == 0) return;
	modFnHelper(x, length, high);
	high = x[k];
	if (high == ALL_ONES) modFnHelper(x, length, high);
}

export function modFnDoubleWidth(
	dest: Ptr<uint64>,
	source: Readonly<Ptr<uint64>>,
	length: int32,
): void {
	const k = length - 1;
	let borrow: uint64 = 0;
	for (let i: int32 = 0; i < k; i++) {
		dest[i] = digitSub2(source[i], source[i + k], borrow, borrow);
	}
	dest[k] = digitSub2(0, source[2 * k], borrow, borrow);
	modFn(dest, length);
}

export function sumDiff(
	sum: Ptr<uint64>,
	diff: Ptr<uint64>,
	a: Readonly<Ptr<uint64>>,
	b: Readonly<Ptr<uint64>>,
	length: int32,
): void {
	let carry: uint64 = 0;
	let borrow: uint64 = 0;
	for (let i: int32 = 0; i < length; i++) {
		const ai = a[i];
		const bi = b[i];
		sum[i] = digitAdd3(ai, bi, carry, carry);
		diff[i] = digitSub2(ai, bi, borrow, borrow);
	}
	modFn(sum, length);
	modFn(diff, length);
}

function shiftModFnLarge(
	result: Ptr<uint64>,
	input: Readonly<Ptr<uint64>>,
	shiftDigits: int32,
	bitsShift: int32,
	k: int32,
): void {
	const digitShift = shiftDigits - k;
	let borrow: uint64 = 0;
	if (bitsShift == 0) {
		let carry: uint64 = 1;
		for (let i: int32 = 0; i < digitShift; i++) {
			result[i] = digitAdd2(input[i + k - digitShift], carry, carry);
		}
		result[digitShift] = digitSub(input[k] + carry, input[0], borrow);
		for (let i = digitShift + 1; i < k; i++) {
			result[i] = digitSub2(0, input[i - digitShift], borrow, borrow);
		}
	} else {
		const up = bitsShift as uint64;
		const down = (64 - bitsShift) as uint64;
		let addCarry: uint64 = 1;
		let inputCarry = input[k - digitShift - 1] >> down;
		for (let i: int32 = 0; i < digitShift; i++) {
			const d = input[i + k - digitShift];
			const summand = (d << up) | inputCarry;
			result[i] = digitAdd2(summand, addCarry, addCarry);
			inputCarry = d >> down;
		}
		const top = input[k];
		const topPart = (top << up) | inputCarry;
		let topCarry = top >> down;
		const sum = digitAdd2(addCarry, topPart, addCarry);
		topCarry += addCarry;
		const lowest = input[0];
		result[digitShift] = digitSub(sum, lowest << up, borrow);
		inputCarry = lowest >> down;
		if (digitShift + 1 < k) {
			const second = input[1];
			const subtrahend = (second << up) | inputCarry;
			result[digitShift + 1] = digitSub2(topCarry, subtrahend, borrow, borrow);
			inputCarry = second >> down;
		}
		for (let i = digitShift + 2; i < k; i++) {
			const d = input[i - digitShift];
			const subtrahend = (d << up) | inputCarry;
			result[i] = digitSub2(0, subtrahend, borrow, borrow);
			inputCarry = d >> down;
		}
	}
	result[k] = 0;
	if (borrow != 1) {
		borrow = 1;
		for (let i: int32 = 0; i < k; i++) {
			result[i] = digitSub(result[i], borrow, borrow);
			if (borrow == 0) break;
		}
		if (borrow != 0) {
			for (let i: int32 = 0; i < k; i++) result[i] = 0;
			result[k] = 1;
		}
	}
}

// `result` and `input` are two places of k + 1 digits. Digits of `input` from `zeroAbove` up to
// k - 1 are zero and are not read.
export function shiftModFn(
	result: Ptr<uint64>,
	input: Readonly<Ptr<uint64>>,
	powerOfTwo: int32,
	k: int32,
	zeroAbove: int32 = NOTHING_ZERO,
): void {
	let digitShift = powerOfTwo / 64;
	const bitsShift = powerOfTwo % 64;
	while (digitShift >= 2 * k) digitShift -= 2 * k;
	if (digitShift >= k) {
		return shiftModFnLarge(result, input, digitShift, bitsShift, k);
	}
	let borrow: uint64 = 0;
	const kept = k - digitShift;
	if (bitsShift == 0) {
		let i: int32 = 1;
		let cap = kept < zeroAbove ? kept : zeroAbove;
		while (i < cap) {
			result[i + digitShift] = input[i];
			i++;
		}
		while (i < kept) {
			result[i + digitShift] = 0;
			i++;
		}
		cap = k < zeroAbove ? k : zeroAbove;
		while (i < cap) {
			result[i - kept] = digitSub2(0, input[i], borrow, borrow);
			i++;
		}
		while (i < k) {
			result[i - kept] = digitSub(0, borrow, borrow);
			i++;
		}
		result[digitShift] = digitSub2(input[0], input[k], borrow, borrow);
	} else {
		const up = bitsShift as uint64;
		const down = (64 - bitsShift) as uint64;
		let carry: uint64 = 0;
		let i: int32 = 0;
		let cap = kept < zeroAbove ? kept : zeroAbove;
		while (i < cap) {
			const d = input[i];
			result[i + digitShift] = (d << up) | carry;
			carry = d >> down;
			i++;
		}
		while (i < kept) {
			result[i + digitShift] = carry;
			carry = 0;
			i++;
		}
		cap = k < zeroAbove ? k : zeroAbove;
		while (i < cap) {
			const d = input[i];
			result[i - kept] = digitSub2(0, (d << up) | carry, borrow, borrow);
			carry = d >> down;
			i++;
		}
		if (i < k) {
			result[i - kept] = digitSub2(0, carry, borrow, borrow);
			carry = 0;
			i++;
		}
		while (i < k) {
			result[i - kept] = digitSub(0, borrow, borrow);
			i++;
		}
		const top = input[k];
		result[digitShift] = digitSub2(
			result[digitShift],
			(top << up) | carry,
			borrow,
			borrow,
		);
	}
	result[k] = 0;
	for (let i = digitShift + 1; i <= k && borrow > 0; i++) {
		result[i] = digitSub(result[i], borrow, borrow);
	}
	if (borrow > 0) {
		let carry: uint64 = 1;
		for (let i: int32 = 0; i <= k; i++) {
			result[i] = digitAdd2(result[i], carry, carry);
			if (carry == 0) break;
		}
		result[k] = digitAdd2(result[k], 1, carry);
	}
}

// m: the transform has n = 2^m parts. k: digits of the modulus exponent of a part. s: digits of
// an operand a part takes. r: the shift, in bits, of the transform's root.
export struct FftParameters {
	m: int32;
	k: int32;
	n: int32;
	s: int32;
	r: int32;
}

function roundUp(value: int64, multiple: int64): int64 {
	return (value + multiple - 1) & ~(multiple - 1);
}

function trailingZeros(value: int64): int32 {
	const bits = value as uint64;
	return 63 - countLeadingZeros(bits & (0 - bits));
}

function bitCount(value: int64): int32 {
	return 64 - countLeadingZeros(value as uint64);
}

function computeParameters(digits: int64, m: int32): FftParameters {
	const bits = digits * 64;
	const n = (1 as int64) << (m as int64);
	const nhalf = n >> 1;
	let s = (bits + n - 1) >> (m as int64);
	s = roundUp(s, 64);
	let k = m + 2 * s + 1;
	k = roundUp(k, nhalf);
	let r = k >> ((m - 1) as int64);
	const threshold =
		k + 1 >= FFT_INNER_THRESHOLD * 64 ? 3 + LOG2_DIGIT_BITS : LOG2_DIGIT_BITS;
	let zeros = trailingZeros(k);
	while (zeros < threshold) {
		k += (1 as int64) << (zeros as int64);
		r = k >> ((m - 1) as int64);
		zeros = trailingZeros(k);
	}
	return {
		m: 0,
		k: (k / 64) as int32,
		n: n as int32,
		s: (s / 64) as int32,
		r: r as int32,
	};
}

export function computeParametersInner(digits: int64): FftParameters {
	const maxM = trailingZeros(digits);
	let m = bitCount(digits) - 4;
	if (maxM < m) m = maxM;
	const bits = digits * 64;
	const n = (1 as int64) << (m as int64);
	const s = bits >> (m as int64);
	let k = m + 2 * s + 1;
	k = roundUp(k, n);
	k = roundUp(k, 64);
	return {
		m,
		k: (k / 64) as int32,
		n: n as int32,
		s: (s / 64) as int32,
		r: (k >> (m as int64)) as int32,
	};
}

function shouldDecrementM(
	current: FftParameters,
	next: FftParameters,
	afterNext: FftParameters,
): boolean {
	if (current.k == 64 && next.k >= 112) return false;
	if (current.s < 6) return true;
	const factor = (afterNext.k as number) / (current.k as number);
	if (
		(current.s == 6 && factor < 3.85) ||
		(current.s == 7 && factor < 3.73) ||
		(current.s == 8 && factor < 3.55) ||
		(current.s == 9 && factor < 3.50) ||
		factor < 3.4
	) {
		return true;
	}
	if (
		current.k >= 160 && current.k < 250 && computeParametersInner(next.k).k < 28
	) {
		return true;
	}
	return false;
}

export function getParameters(digits: int64): FftParameters {
	let m = bitCount(digits) - 3;
	if (m < LOG2_DIGIT_BITS) m = LOG2_DIGIT_BITS;
	let current = computeParameters(digits, m);
	let next = computeParameters(digits, m - 1);
	while (m > 2) {
		const afterNext = computeParameters(digits, m - 2);
		if (!shouldDecrementM(current, next, afterNext)) break;
		m--;
		current = next;
		next = afterNext;
	}
	return { m, k: current.k, n: current.n, s: current.s, r: current.r };
}

export struct FftContainer {
	n: int32;
	k: int32;
	length: int32;
	storage: uint64[];
	temp: uint64[];
}

export function fftContainer(n: int32, k: int32): FftContainer {
	return {
		n,
		k,
		length: k + 1,
		storage: new Array<uint64>(n * (k + 1)),
		temp: new Array<uint64>(2 * (k + 1)),
	};
}

@inline
export function partAt(this c: FftContainer, i: int32): Ptr<uint64> {
	const all: Span<uint64> = c.storage;
	return all[i * c.length .. (i + 1) * c.length] as Ptr<uint64>;
}

@inline
export function tempPtr(this c: FftContainer): Ptr<uint64> {
	const all: Span<uint64> = c.temp;
	return all as Ptr<uint64>;
}

function copyAndZeroExtend(
	dest: Ptr<uint64>,
	source: Readonly<Ptr<uint64>>,
	digitsToCopy: int32,
	total: int32,
): void {
	for (let i: int32 = 0; i < digitsToCopy; i++) dest[i] = source[i];
	for (let i = digitsToCopy; i < total; i++) dest[i] = 0;
}

function clearPart(dest: Ptr<uint64>, total: int32): void {
	for (let i: int32 = 0; i < total; i++) dest[i] = 0;
}

export function startDefault(
	this c: FftContainer,
	x: Readonly<Span<uint64>>,
	firstChunkSize: int32,
	theta: int32,
	omega: int32,
): void {
	let remaining = x.length;
	let offset: int32 = 0;
	let chunkSize = firstChunkSize;
	let currentTheta: int32 = 0;
	const temp = c.tempPtr();
	let i: int32 = 0;
	while (i < c.n && remaining > 0) {
		if (remaining < chunkSize) chunkSize = remaining;
		// An operand reduced modulo an outer 2^(64 * n * s) + 1 can hold one digit past n * s.
		if (i == c.n - 1 && remaining == chunkSize + 1) chunkSize++;
		const source = x[offset .. offset + chunkSize] as Readonly<Ptr<uint64>>;
		if (currentTheta != 0) {
			copyAndZeroExtend(temp, source, chunkSize, c.length);
			shiftModFn(c.partAt(i), temp, currentTheta, c.k, chunkSize);
		} else {
			copyAndZeroExtend(c.partAt(i), source, chunkSize, c.length);
		}
		offset += chunkSize;
		remaining -= chunkSize;
		i++;
		currentTheta += theta;
	}
	if (remaining != 0) {
		throw new Error("internal: FFT operand longer than its parts");
	}
	while (i < c.n) {
		clearPart(c.partAt(i), c.length);
		i++;
	}
	c.forward(0, c.n, omega, temp);
}

export function start(
	this c: FftContainer,
	x: Readonly<Span<uint64>>,
	firstChunkSize: int32,
	theta: int32,
	omega: int32,
): void {
	let remaining = x.length;
	if (remaining > (c.n * firstChunkSize) / 2 || remaining < firstChunkSize) {
		return c.startDefault(x, firstChunkSize, theta, omega);
	}
	if (theta != 0) throw new Error("internal: FFT half start with a weight");
	let chunkSize = firstChunkSize;
	const nhalf = c.n / 2;
	const first = x[0 .. chunkSize] as Readonly<Ptr<uint64>>;
	copyAndZeroExtend(c.partAt(0), first, chunkSize, c.length);
	copyAndZeroExtend(c.partAt(nhalf), first, chunkSize, c.length);
	let offset = chunkSize;
	remaining -= chunkSize;
	let i: int32 = 1;
	while (i < nhalf && remaining > 0) {
		if (remaining < chunkSize) chunkSize = remaining;
		const source = x[offset .. offset + chunkSize] as Readonly<Ptr<uint64>>;
		copyAndZeroExtend(c.partAt(i), source, chunkSize, c.length);
		shiftModFn(c.partAt(i + nhalf), c.partAt(i), omega * i, c.k, chunkSize);
		offset += chunkSize;
		remaining -= chunkSize;
		i++;
	}
	while (i < nhalf) {
		clearPart(c.partAt(i), c.length);
		clearPart(c.partAt(i + nhalf), c.length);
		i++;
	}
	c.forwardHalves(0, nhalf, omega, c.tempPtr());
}

// Decimation in frequency: the result is left in bit-reversed order, the order `backward` takes.
function forward(
	this c: FftContainer,
	from: int32,
	count: int32,
	omega: int32,
	temp: Ptr<uint64>,
): void {
	const half = count / 2;
	sumDiff(
		c.partAt(from),
		c.partAt(from + half),
		c.partAt(from),
		c.partAt(from + half),
		c.length,
	);
	for (let j: int32 = 1; j < half; j++) {
		sumDiff(
			c.partAt(from + j),
			temp,
			c.partAt(from + j),
			c.partAt(from + half + j),
			c.length,
		);
		shiftModFn(c.partAt(from + half + j), temp, omega * j, c.k);
	}
	c.forwardHalves(from, half, omega, temp);
}

function forwardHalves(
	this c: FftContainer,
	from: int32,
	half: int32,
	omega: int32,
	temp: Ptr<uint64>,
): void {
	if (half > 1) {
		c.forward(from, half, 2 * omega, temp);
		c.forward(from + half, half, 2 * omega, temp);
	}
}

// Decimation in time. Its first level, pairs of neighbours, is done by the pointwise products.
export function backward(
	this c: FftContainer,
	from: int32,
	count: int32,
	omega: int32,
	temp: Ptr<uint64>,
): void {
	const half = count / 2;
	if (half > 2) {
		c.backward(from, half, 2 * omega, temp);
		c.backward(from + half, half, 2 * omega, temp);
	}
	sumDiff(
		c.partAt(from),
		c.partAt(from + half),
		c.partAt(from),
		c.partAt(from + half),
		c.length,
	);
	for (let j: int32 = 1; j < half; j++) {
		shiftModFn(temp, c.partAt(from + half + j), omega * (count - j), c.k);
		sumDiff(
			c.partAt(from + j),
			c.partAt(from + half + j),
			c.partAt(from + j),
			temp,
			c.length,
		);
	}
}

export function normalizeAndRecombine(
	this c: FftContainer,
	omega: int32,
	m: int32,
	z: Span<uint64>,
	chunkSize: int32,
): void {
	for (let i: int32 = 0; i < z.length; i++) z[i] = 0;
	const temp = c.tempPtr();
	const shift = c.n * omega - m;
	let zIndex: int32 = 0;
	for (let i: int32 = 0; i < c.n; i++) {
		shiftModFn(temp, c.partAt(i), shift, c.k);
		let carry: uint64 = 0;
		let zi = zIndex;
		let j: int32 = 0;
		while (j < c.length && zi < z.length) {
			z[zi] = digitAdd3(z[zi], temp[j], carry, carry);
			j++;
			zi++;
		}
		if (carry != 0) z[zi] = carry;
		zIndex += chunkSize;
	}
}

function shouldBeNegative(
	x: Readonly<Ptr<uint64>>,
	length: int32,
	threshold: uint64,
	s: int32,
): boolean {
	if (x[2 * s] >= threshold) return true;
	for (let i = 2 * s + 1; i < length; i++) {
		if (x[i] > 0) return true;
	}
	return false;
}

export function counterWeightAndRecombine(
	this c: FftContainer,
	theta: int32,
	m: int32,
	z: Span<uint64>,
	s: int32,
): void {
	for (let i: int32 = 0; i < z.length; i++) z[i] = 0;
	const temp = c.tempPtr();
	let zIndex: int32 = 0;
	for (let j: int32 = 0; j < c.n; j++) {
		let shift = -theta * j - m;
		if (shift < 0) shift += 2 * c.n * theta;
		shiftModFn(temp, c.partAt(j), shift, c.k);
		const remaining = z.length - zIndex;
		if (shouldBeNegative(temp, c.length, (j + 1) as uint64, s)) {
			let borrowZ: uint64 = 0;
			let borrowFn: uint64 = 0;
			const lowest = digitSub(1, temp[0], borrowFn);
			z[zIndex] = digitSub(z[zIndex], lowest, borrowZ);
			let i: int32 = 1;
			while (i < c.k && i < remaining) {
				const d = digitSub2(0, temp[i], borrowFn, borrowFn);
				z[zIndex + i] = digitSub2(z[zIndex + i], d, borrowZ, borrowZ);
				i++;
			}
			while (i < c.length && i < remaining) {
				const d = digitSub2(1, temp[i], borrowFn, borrowFn);
				z[zIndex + i] = digitSub2(z[zIndex + i], d, borrowZ, borrowZ);
				i++;
			}
			while (borrowZ > 0 && i < remaining) {
				z[zIndex + i] = digitSub(z[zIndex + i], borrowZ, borrowZ);
				i++;
			}
		} else {
			let carry: uint64 = 0;
			let i: int32 = 0;
			while (i < c.length && i < remaining) {
				z[zIndex + i] = digitAdd3(z[zIndex + i], temp[i], carry, carry);
				i++;
			}
			while (carry > 0 && i < remaining) {
				z[zIndex + i] = digitAdd2(z[zIndex + i], carry, carry);
				i++;
			}
		}
		zIndex += s;
	}
}

function nextRandom(state: uint64): uint64 {
	let value = state;
	value ^= value << 13;
	value ^= value >> 7;
	value ^= value << 17;
	return value;
}

function same(left: uint64[], right: uint64[]): boolean {
	if (left.length != right.length) return false;
	for (let i: int32 = 0; i < left.length; i++) {
		if (left[i] != right[i]) return false;
	}
	return true;
}

function randomResidue(k: int32, seed: uint64, used: int32): uint64[] {
	const digits: uint64[] = [];
	let state = seed;
	for (let i: int32 = 0; i <= k; i++) {
		state = nextRandom(state);
		digits.push(i < used ? state : 0);
	}
	return digits;
}

function doubledModFn(x: uint64[]): void {
	const k = x.length - 1;
	let carry: uint64 = 0;
	for (let i: int32 = 0; i <= k; i++) {
		const d = x[i];
		x[i] = (d << 1) | carry;
		carry = d >> 63;
	}
	if (x[k] == 0) return;
	if (x[k] == 2) {
		for (let i: int32 = 0; i < k; i++) x[i] = ALL_ONES;
		x[k] = 0;
		return;
	}
	let lowIsZero = true;
	for (let i: int32 = 0; i < k; i++) {
		if (x[i] != 0) lowIsZero = false;
	}
	if (lowIsZero) return;
	x[k] = 0;
	let borrow: uint64 = 1;
	for (let i: int32 = 0; i < k && borrow != 0; i++) {
		x[i] = digitSub(x[i], borrow, borrow);
	}
}

function shifted(input: uint64[], power: int32, zeroAbove: int32): uint64[] {
	const k = input.length - 1;
	const result: uint64[] = [];
	for (let i: int32 = 0; i <= k; i++) result.push(0xDEADBEEF);
	const target: Span<uint64> = result;
	const source: Span<uint64> = input;
	shiftModFn(
		target as Ptr<uint64>,
		source as Readonly<Ptr<uint64>>,
		power,
		k,
		zeroAbove,
	);
	return result;
}

function shiftsMatchDoubling(input: uint64[], zeroAbove: int32): boolean {
	const k = input.length - 1;
	const expected: uint64[] = [];
	for (let i: int32 = 0; i <= k; i++) expected.push(input[i]);
	for (let power: int32 = 0; power <= 4 * k * 64 + 70; power++) {
		if (!same(shifted(input, power, zeroAbove), expected)) return false;
		doubledModFn(expected);
	}
	return true;
}

test "shiftModFn: every shift up to twice around the modulus equals repeated doubling" {
	for (const k of [1, 2, 3, 4, 7]) {
		for (let n: int32 = 0; n < 3; n++) {
			const seed = ((k * 100 + n) as uint64) + 0x2545F4914F6CDD1D;
			assert shiftsMatchDoubling(randomResidue(k, seed, k), NOTHING_ZERO);
		}
	}
}

test "shiftModFn: zero, one, the largest residue below 2^(64 k) and 2^(64 k) itself" {
	for (const k of [1, 2, 3, 5]) {
		const zero = randomResidue(k, 1, 0);
		const one = randomResidue(k, 1, 0);
		one[0] = 1;
		const ones = randomResidue(k, 1, 0);
		for (let i: int32 = 0; i < k; i++) ones[i] = ALL_ONES;
		const power = randomResidue(k, 1, 0);
		power[k] = 1;
		assert shiftsMatchDoubling(zero, NOTHING_ZERO);
		assert shiftsMatchDoubling(one, NOTHING_ZERO);
		assert shiftsMatchDoubling(ones, NOTHING_ZERO);
		assert shiftsMatchDoubling(power, NOTHING_ZERO);
	}
}

test "shiftModFn: an input whose upper digits are zero gives the same result when told so" {
	for (const k of [2, 3, 5, 8]) {
		for (let used: int32 = 1; used <= k; used++) {
			const seed = ((k * 100 + used) as uint64) + 0x9E3779B97F4A7C15;
			assert shiftsMatchDoubling(randomResidue(k, seed, used), used);
		}
	}
}

test "modFn: a value up to three moduli off either way reduces to its residue" {
	const k: int32 = 3;
	const x: uint64[] = [5, 0, 0, 1];
	const view: Span<uint64> = x;
	modFn(view as Ptr<uint64>, k + 1);
	assert same(x, [4, 0, 0, 0]);
	const exact: uint64[] = [0, 0, 0, 1];
	const exactView: Span<uint64> = exact;
	modFn(exactView as Ptr<uint64>, k + 1);
	assert same(exact, [0, 0, 0, 1]);
	const negative: uint64[] = [ALL_ONES - 6, ALL_ONES, ALL_ONES, ALL_ONES];
	const negativeView: Span<uint64> = negative;
	modFn(negativeView as Ptr<uint64>, k + 1);
	assert same(negative, [ALL_ONES - 5, ALL_ONES, ALL_ONES, 0]);
	const twice: uint64[] = [9, 0, 0, 2];
	const twiceView: Span<uint64> = twice;
	modFn(twiceView as Ptr<uint64>, k + 1);
	assert same(twice, [7, 0, 0, 0]);
}

test "getParameters: the transform chosen for 3000 to 33554432 digits" {
	const rows: int32[] = [
		3000,
		8,
		26,
		256,
		12,
		13,
		3001,
		8,
		26,
		256,
		12,
		13,
		4096,
		8,
		34,
		256,
		16,
		17,
		6000,
		8,
		50,
		256,
		24,
		25,
		9999,
		10,
		24,
		1024,
		10,
		3,
		20000,
		9,
		84,
		512,
		40,
		21,
		31250,
		10,
		64,
		1024,
		31,
		8,
		65536,
		10,
		136,
		1024,
		64,
		17,
		100000,
		12,
		64,
		4096,
		25,
		2,
		250000,
		13,
		64,
		8192,
		31,
		1,
		500000,
		13,
		128,
		8192,
		62,
		2,
		1000000,
		14,
		128,
		16384,
		62,
		1,
		2048000,
		14,
		256,
		16384,
		125,
		2,
		4000000,
		15,
		256,
		32768,
		123,
		1,
		16000000,
		16,
		512,
		65536,
		245,
		1,
		33554432,
		15,
		2304,
		32768,
		1024,
		9,
	];
	for (let i: int32 = 0; i < rows.length; i += 6) {
		const p = getParameters(rows[i]);
		assert p.m == rows[i + 1];
		assert p.k == rows[i + 2];
		assert p.n == rows[i + 3];
		assert p.s == rows[i + 4];
		assert p.r == rows[i + 5];
	}
}

test "computeParametersInner: the transform chosen for a modulus of 200 to 12800 digits" {
	const rows: int32[] = [
		200,
		3,
		51,
		8,
		25,
		408,
		204,
		2,
		103,
		4,
		51,
		1648,
		208,
		4,
		27,
		16,
		13,
		108,
		256,
		5,
		17,
		32,
		8,
		34,
		260,
		2,
		131,
		4,
		65,
		2096,
		512,
		6,
		17,
		64,
		8,
		17,
		640,
		6,
		21,
		64,
		10,
		21,
		1024,
		7,
		18,
		128,
		8,
		9,
		2048,
		8,
		20,
		256,
		8,
		5,
		4096,
		9,
		24,
		512,
		8,
		3,
		12800,
		9,
		56,
		512,
		25,
		7,
	];
	for (let i: int32 = 0; i < rows.length; i += 6) {
		const p = computeParametersInner(rows[i]);
		assert p.m == rows[i + 1];
		assert p.k == rows[i + 2];
		assert p.n == rows[i + 3];
		assert p.s == rows[i + 4];
		assert p.r == rows[i + 5];
	}
}

test "getParameters: the parts hold the operands and the modulus holds a sum of products" {
	let digits: int64 = 3000;
	while (digits <= 33554432) {
		const p = getParameters(digits);
		assert (p.n as int64) * p.s >= digits;
		assert (p.k as int64) * 64 >= p.m + 2 * (p.s as int64) * 64 + 1;
		assert ((p.k as int64) * 64) % ((p.n / 2) as int64) == 0;
		assert (p.r as int64) << ((p.m - 1) as int64) == (p.k as int64) * 64;
		assert p.n == 1 << p.m;
		digits += digits / 7 + 1;
	}
}
