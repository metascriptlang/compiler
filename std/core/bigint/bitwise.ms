import { addDigitInPlace, digitSub, digitSub2 } from "./digits";

const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;
const MAX_DIGIT_SHIFT: uint64 = 1073741823;

export struct RightShiftLength {
	length: int32;
	mustRoundDown: boolean;
}

function minLength(
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): int32 {
	return x.length < y.length ? x.length : y.length;
}

function digitsForBits(n: int32): int32 {
	if (n < 1) throw new Error("internal: digitsForBits: n below 1");
	return (n - 1) / 64 + 1;
}

function requireLength(
	result: Span<uint64>,
	length: int32,
	name: string,
): void {
	if (result.length < length) {
		throw new Error("internal: " + name + ": result too short");
	}
}

export function bitwiseAndPosPosResultLength(
	xLength: int32,
	yLength: int32,
): int32 {
	return xLength < yLength ? xLength : yLength;
}

export function bitwiseAndNegNegResultLength(
	xLength: int32,
	yLength: int32,
): int32 {
	return (xLength > yLength ? xLength : yLength) + 1;
}

export function bitwiseAndPosNegResultLength(positiveLength: int32): int32 {
	return positiveLength;
}

export function bitwiseOrResultLength(xLength: int32, yLength: int32): int32 {
	return xLength > yLength ? xLength : yLength;
}

export function bitwiseXorPosPosResultLength(
	xLength: int32,
	yLength: int32,
): int32 {
	return xLength > yLength ? xLength : yLength;
}

export function bitwiseXorNegNegResultLength(
	xLength: int32,
	yLength: int32,
): int32 {
	return xLength > yLength ? xLength : yLength;
}

export function bitwiseXorPosNegResultLength(
	xLength: int32,
	yLength: int32,
): int32 {
	return (xLength > yLength ? xLength : yLength) + 1;
}

export function bitwiseAndPosPos(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(result, pairs, "bitwiseAndPosPos");
	let i: int32 = 0;
	while (i < pairs) {
		result[i] = x[i] & y[i];
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function bitwiseAndNegNeg(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(
		result,
		bitwiseOrResultLength(x.length, y.length),
		"bitwiseAndNegNeg",
	);
	let xBorrow: uint64 = 1;
	let yBorrow: uint64 = 1;
	let i: int32 = 0;
	while (i < pairs) {
		result[i] =
			digitSub(x[i], xBorrow, xBorrow) | digitSub(y[i], yBorrow, yBorrow);
		i += 1;
	}
	while (i < x.length) {
		result[i] = digitSub(x[i], xBorrow, xBorrow);
		i += 1;
	}
	while (i < y.length) {
		result[i] = digitSub(y[i], yBorrow, yBorrow);
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
	addDigitInPlace(result, 1);
}

export function bitwiseAndPosNeg(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(result, x.length, "bitwiseAndPosNeg");
	let borrow: uint64 = 1;
	let i: int32 = 0;
	while (i < pairs) {
		result[i] = x[i] & ~digitSub(y[i], borrow, borrow);
		i += 1;
	}
	while (i < x.length) {
		result[i] = x[i];
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function bitwiseOrPosPos(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(
		result,
		bitwiseOrResultLength(x.length, y.length),
		"bitwiseOrPosPos",
	);
	let i: int32 = 0;
	while (i < pairs) {
		result[i] = x[i] | y[i];
		i += 1;
	}
	while (i < x.length) {
		result[i] = x[i];
		i += 1;
	}
	while (i < y.length) {
		result[i] = y[i];
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function bitwiseOrNegNeg(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(result, pairs, "bitwiseOrNegNeg");
	let xBorrow: uint64 = 1;
	let yBorrow: uint64 = 1;
	let i: int32 = 0;
	while (i < pairs) {
		result[i] =
			digitSub(x[i], xBorrow, xBorrow) & digitSub(y[i], yBorrow, yBorrow);
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
	addDigitInPlace(result, 1);
}

export function bitwiseOrPosNeg(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(result, y.length, "bitwiseOrPosNeg");
	let borrow: uint64 = 1;
	let i: int32 = 0;
	while (i < pairs) {
		result[i] = digitSub(y[i], borrow, borrow) & ~x[i];
		i += 1;
	}
	while (i < y.length) {
		result[i] = digitSub(y[i], borrow, borrow);
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
	addDigitInPlace(result, 1);
}

export function bitwiseXorPosPos(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	let shorter = x;
	let longer = y;
	if (y.length < x.length) {
		shorter = y;
		longer = x;
	}
	const pairs = shorter.length;
	requireLength(result, longer.length, "bitwiseXorPosPos");
	let i: int32 = 0;
	while (i < pairs) {
		result[i] = shorter[i] ^ longer[i];
		i += 1;
	}
	while (i < longer.length) {
		result[i] = longer[i];
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function bitwiseXorNegNeg(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(
		result,
		bitwiseOrResultLength(x.length, y.length),
		"bitwiseXorNegNeg",
	);
	let xBorrow: uint64 = 1;
	let yBorrow: uint64 = 1;
	let i: int32 = 0;
	while (i < pairs) {
		result[i] =
			digitSub(x[i], xBorrow, xBorrow) ^ digitSub(y[i], yBorrow, yBorrow);
		i += 1;
	}
	while (i < x.length) {
		result[i] = digitSub(x[i], xBorrow, xBorrow);
		i += 1;
	}
	while (i < y.length) {
		result[i] = digitSub(y[i], yBorrow, yBorrow);
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function bitwiseXorPosNeg(
	result: Span<uint64>,
	x: Readonly<Span<uint64>>,
	y: Readonly<Span<uint64>>,
): void {
	const pairs = minLength(x, y);
	requireLength(
		result,
		bitwiseOrResultLength(x.length, y.length),
		"bitwiseXorPosNeg",
	);
	let borrow: uint64 = 1;
	let i: int32 = 0;
	while (i < pairs) {
		result[i] = x[i] ^ digitSub(y[i], borrow, borrow);
		i += 1;
	}
	while (i < x.length) {
		result[i] = x[i];
		i += 1;
	}
	while (i < y.length) {
		result[i] = digitSub(y[i], borrow, borrow);
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
	addDigitInPlace(result, 1);
}

function digitShiftOf(shift: uint64): int32 {
	const wide = shift >> 6;
	if (wide > MAX_DIGIT_SHIFT) {
		throw new Error("internal: shift past the digit count limit");
	}
	return wide as int32;
}

export function leftShiftResultLength(
	digits: Readonly<Span<uint64>>,
	shift: uint64,
): int32 {
	if (digits.length == 0) {
		throw new Error("internal: leftShiftResultLength: no digits");
	}
	const bitsShift = shift & 63;
	let length = digits.length + digitShiftOf(shift);
	if (bitsShift != 0 && digits[digits.length - 1] >> (64 - bitsShift) != 0) {
		length += 1;
	}
	return length;
}

export function leftShift(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	shift: uint64,
): void {
	const digitShift = digitShiftOf(shift);
	const bitsShift = shift & 63;
	requireLength(result, digits.length + digitShift, "leftShift");
	let i: int32 = 0;
	while (i < digitShift) {
		result[i] = 0;
		i += 1;
	}
	if (bitsShift == 0) {
		while (i < digits.length + digitShift) {
			result[i] = digits[i - digitShift];
			i += 1;
		}
		while (i < result.length) {
			result[i] = 0;
			i += 1;
		}
		return;
	}
	const back = 64 - bitsShift;
	let carry: uint64 = 0;
	while (i < digits.length + digitShift) {
		const d = digits[i - digitShift];
		result[i] = (d << bitsShift) | carry;
		carry = d >> back;
		i += 1;
	}
	if (carry != 0) {
		result[i] = carry;
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
}

export function rightShiftResultLength(
	digits: Readonly<Span<uint64>>,
	negative: boolean,
	shift: uint64,
): RightShiftLength {
	const wide = shift >> 6;
	if (wide >= (digits.length as uint64)) {
		return { length: 0, mustRoundDown: false };
	}
	const digitShift = wide as int32;
	const bitsShift = shift & 63;
	let length = digits.length - digitShift;
	let mustRoundDown = false;
	if (negative) {
		const mask = ((1 as uint64) << bitsShift) - 1;
		if ((digits[digitShift] & mask) != 0) {
			mustRoundDown = true;
		} else {
			let i: int32 = 0;
			while (i < digitShift) {
				if (digits[i] != 0) {
					mustRoundDown = true;
					break;
				}
				i += 1;
			}
		}
	}
	if (mustRoundDown && bitsShift == 0) {
		if (digits[digits.length - 1] == ALL_ONES) length += 1;
	}
	return { length, mustRoundDown };
}

export function rightShift(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	shift: uint64,
	mustRoundDown: boolean,
): void {
	const wide = shift >> 6;
	if (wide >= (digits.length as uint64)) {
		throw new Error("internal: rightShift: shift past the digits");
	}
	const digitShift = wide as int32;
	const bitsShift = shift & 63;
	requireLength(result, digits.length - digitShift, "rightShift");
	let i: int32 = 0;
	if (bitsShift == 0) {
		while (i < digits.length - digitShift) {
			result[i] = digits[i + digitShift];
			i += 1;
		}
	} else {
		const back = 64 - bitsShift;
		let carry = digits[digitShift] >> bitsShift;
		while (i < digits.length - digitShift - 1) {
			const d = digits[i + digitShift + 1];
			result[i] = (d << back) | carry;
			carry = d >> bitsShift;
			i += 1;
		}
		result[i] = carry;
		i += 1;
	}
	while (i < result.length) {
		result[i] = 0;
		i += 1;
	}
	if (mustRoundDown) addDigitInPlace(result, 1);
}

function truncateToNBits(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	n: int32,
): void {
	const needed = digitsForBits(n);
	requireLength(result, needed, "truncateToNBits");
	const last = needed - 1;
	let i: int32 = 0;
	while (i < last) {
		result[i] = digits[i];
		i += 1;
	}
	let msd = digits[last];
	const bits = n % 64;
	if (bits != 0) {
		const drop = (64 - bits) as uint64;
		msd = (msd << drop) >> drop;
	}
	result[last] = msd;
}

function truncateAndSubFromPowerOfTwo(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	n: int32,
): void {
	const needed = digitsForBits(n);
	requireLength(result, needed, "truncateAndSubFromPowerOfTwo");
	const last = needed - 1;
	const haveX = last < digits.length ? last : digits.length;
	let borrow: uint64 = 0;
	let i: int32 = 0;
	while (i < haveX) {
		result[i] = digitSub2(0, digits[i], borrow, borrow);
		i += 1;
	}
	while (i < last) {
		result[i] = digitSub(0, borrow, borrow);
		i += 1;
	}
	let msd: uint64 = last < digits.length ? digits[last] : 0;
	const bits = n % 64;
	if (bits == 0) {
		result[last] = digitSub2(0, msd, borrow, borrow);
		return;
	}
	const drop = (64 - bits) as uint64;
	msd = (msd << drop) >> drop;
	const minuendMsd = (1 as uint64) << (bits as uint64);
	const resultMsd = digitSub2(minuendMsd, msd, borrow, borrow);
	result[last] = resultMsd & (minuendMsd - 1);
}

export function asIntNResultLength(
	digits: Readonly<Span<uint64>>,
	negative: boolean,
	n: int32,
): int32 {
	const needed = digitsForBits(n);
	if (digits.length < needed) return -1;
	if (digits.length > needed) return needed;
	const topDigit = digits[needed - 1];
	const compareDigit = (1 as uint64) << (((n - 1) % 64) as uint64);
	if (topDigit < compareDigit) return -1;
	if (topDigit > compareDigit) return needed;
	if (!negative) return needed;
	for (let i: int32 = needed - 2; i >= 0; i--) {
		if (digits[i] != 0) return needed;
	}
	return -1;
}

export function asIntN(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	negative: boolean,
	n: int32,
): boolean {
	const needed = digitsForBits(n);
	const topDigit = digits[needed - 1];
	const compareDigit = (1 as uint64) << (((n - 1) % 64) as uint64);
	const hasBit = (topDigit & compareDigit) == compareDigit;
	if (!hasBit) {
		truncateToNBits(result, digits, n);
		return negative;
	}
	truncateAndSubFromPowerOfTwo(result, digits, n);
	if (!negative) return true;
	if ((topDigit & (compareDigit - 1)) != 0) return false;
	for (let i: int32 = needed - 2; i >= 0; i--) {
		if (digits[i] != 0) return false;
	}
	return true;
}

export function asUintNPosResultLength(
	digits: Readonly<Span<uint64>>,
	n: int32,
): int32 {
	const needed = digitsForBits(n);
	if (digits.length < needed) return -1;
	if (digits.length > needed) return needed;
	const bitsInTopDigit = n % 64;
	if (bitsInTopDigit == 0) return -1;
	const topDigit = digits[needed - 1];
	if (topDigit >> (bitsInTopDigit as uint64) == 0) return -1;
	return needed;
}

export function asUintNPos(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	n: int32,
): void {
	truncateToNBits(result, digits, n);
}

export function asUintNNegResultLength(n: int32): int32 {
	return digitsForBits(n);
}

export function asUintNNeg(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	n: int32,
): void {
	truncateAndSubFromPowerOfTwo(result, digits, n);
}

const SENTINEL: uint64 = 0xDEADBEEFDEADBEEF;
const SWEEP_SEED: uint64 = 0x9E3779B97F4A7C15;
const AND = 0;
const OR = 1;
const XOR = 2;

const KA: uint64[] = [0xFFFFFFFFFFFFFFFF, 0x8000000000000000, 0x5];
const KB: uint64[] = [0x0123456789ABCDEF, 0xFEDCBA9876543210];
const KC: uint64[] = [0xFFFFFFFFFFFFFFFF];
const KD: uint64[] = [0x0, 0x0, 0x1];

function edgeMagnitudes(): uint64[][] {
	return [
		[1],
		[2],
		[0xFFFFFFFFFFFFFFFF],
		[0x8000000000000000],
		[0x7FFFFFFFFFFFFFFF],
		[0x0, 0x1],
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		[0x0, 0x8000000000000000],
		[0xFFFFFFFFFFFFFFFF, 0x1],
		[0x0, 0x0, 0x1],
		[0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
		[0x1, 0x0, 0x8000000000000000],
	];
}

const EDGE_AMOUNTS: Readonly<int32[]> = [0, 1, 63, 64, 65, 127, 128, 129, 300];

struct Signed {
	negative: boolean;
	mag: uint64[];
}

function filled(length: int32, value: uint64): uint64[] {
	const out: uint64[] = [];
	for (let i: int32 = 0; i < length; i++) {
		out.push(value);
	}
	return out;
}

function trimmed(digits: uint64[]): uint64[] {
	let length = digits.length;
	while (length > 0 && digits[length - 1] == 0) length -= 1;
	const out: uint64[] = [];
	for (let i: int32 = 0; i < length; i++) {
		out.push(digits[i]);
	}
	return out;
}

function bitAt(digits: uint64[], bit: int32): boolean {
	return ((digits[bit / 64] >> ((bit % 64) as uint64)) & 1) == 1;
}

function setBit(digits: uint64[], bit: int32): void {
	digits[bit / 64] =
		digits[bit / 64] | ((1 as uint64) << ((bit % 64) as uint64));
}

function toTwos(mag: uint64[], negative: boolean, width: int32): uint64[] {
	const v = filled(width, 0);
	for (let i: int32 = 0; i < mag.length; i++) {
		v[i] = mag[i];
	}
	if (negative) {
		let carry: uint64 = 1;
		for (let i: int32 = 0; i < width; i++) {
			const sum = ~v[i] + carry;
			carry = carry == 1 && sum == 0 ? 1 : 0;
			v[i] = sum;
		}
	}
	return v;
}

function fromTwos(v: uint64[]): Signed {
	const negative = bitAt(v, v.length * 64 - 1);
	const mag = filled(v.length, 0);
	let carry: uint64 = 1;
	for (let i: int32 = 0; i < v.length; i++) {
		if (negative) {
			const sum = ~v[i] + carry;
			carry = carry == 1 && sum == 0 ? 1 : 0;
			mag[i] = sum;
		} else {
			mag[i] = v[i];
		}
	}
	return { negative, mag: trimmed(mag) };
}

function sameSigned(a: Signed, b: Signed): boolean {
	const am = trimmed(a.mag);
	const bm = trimmed(b.mag);
	if (am.length != bm.length) return false;
	for (let i: int32 = 0; i < am.length; i++) {
		if (am[i] != bm[i]) return false;
	}
	return am.length == 0 || a.negative == b.negative;
}

function modelBitwise(
	op: int32,
	x: uint64[],
	xNeg: boolean,
	y: uint64[],
	yNeg: boolean,
): Signed {
	const width = (x.length > y.length ? x.length : y.length) + 1;
	const a = toTwos(x, xNeg, width);
	const b = toTwos(y, yNeg, width);
	const r = filled(width, 0);
	for (let i: int32 = 0; i < width; i++) {
		if (op == AND) r[i] = a[i] & b[i];
		else if (op == OR) r[i] = a[i] | b[i];
		else r[i] = a[i] ^ b[i];
	}
	return fromTwos(r);
}

function kernelBitwise(
	op: int32,
	x: uint64[],
	xNeg: boolean,
	y: uint64[],
	yNeg: boolean,
): Signed {
	if (!xNeg && !yNeg) {
		let length = bitwiseOrResultLength(x.length, y.length);
		if (op == AND) length = bitwiseAndPosPosResultLength(x.length, y.length);
		if (op == XOR) length = bitwiseXorPosPosResultLength(x.length, y.length);
		const r = filled(length, SENTINEL);
		if (op == AND) bitwiseAndPosPos(r, x, y);
		else if (op == OR) bitwiseOrPosPos(r, x, y);
		else bitwiseXorPosPos(r, x, y);
		return { negative: false, mag: trimmed(r) };
	}
	if (xNeg && yNeg) {
		let length = bitwiseOrResultLength(x.length, y.length);
		if (op == AND) length = bitwiseAndNegNegResultLength(x.length, y.length);
		if (op == XOR) length = bitwiseXorNegNegResultLength(x.length, y.length);
		const r = filled(length, SENTINEL);
		if (op == AND) bitwiseAndNegNeg(r, x, y);
		else if (op == OR) bitwiseOrNegNeg(r, x, y);
		else bitwiseXorNegNeg(r, x, y);
		return { negative: op != XOR, mag: trimmed(r) };
	}
	const pos = xNeg ? y : x;
	const neg = xNeg ? x : y;
	let length = bitwiseOrResultLength(pos.length, neg.length);
	if (op == AND) length = bitwiseAndPosNegResultLength(pos.length);
	if (op == XOR) length = bitwiseXorPosNegResultLength(pos.length, neg.length);
	const r = filled(length, SENTINEL);
	if (op == AND) bitwiseAndPosNeg(r, pos, neg);
	else if (op == OR) bitwiseOrPosNeg(r, pos, neg);
	else bitwiseXorPosNeg(r, pos, neg);
	return { negative: op != AND, mag: trimmed(r) };
}

function modelShiftLeft(x: uint64[], xNeg: boolean, shift: int32): Signed {
	const width = x.length + shift / 64 + 2;
	const v = toTwos(x, xNeg, width);
	const out = filled(width, 0);
	for (let j: int32 = 0; j + shift < width * 64; j++) {
		if (bitAt(v, j)) setBit(out, j + shift);
	}
	return fromTwos(out);
}

function kernelShiftLeft(x: uint64[], xNeg: boolean, shift: int32): Signed {
	const amount = shift as uint64;
	const r = filled(leftShiftResultLength(x, amount), SENTINEL);
	leftShift(r, x, amount);
	return { negative: xNeg, mag: trimmed(r) };
}

function modelShiftRight(x: uint64[], xNeg: boolean, shift: int32): Signed {
	const width = x.length + 1;
	const v = toTwos(x, xNeg, width);
	const sign = bitAt(v, width * 64 - 1);
	const out = filled(width, 0);
	for (let j: int32 = 0; j < width * 64; j++) {
		const source = j + shift;
		if (source < width * 64 ? bitAt(v, source) : sign) setBit(out, j);
	}
	return fromTwos(out);
}

function kernelShiftRight(x: uint64[], xNeg: boolean, shift: int32): Signed {
	const amount = shift as uint64;
	const info = rightShiftResultLength(x, xNeg, amount);
	if (info.length == 0) {
		return xNeg ? { negative: true, mag: [1] } : { negative: false, mag: [] };
	}
	const r = filled(info.length, SENTINEL);
	rightShift(r, x, amount, info.mustRoundDown);
	return { negative: xNeg, mag: trimmed(r) };
}

function modelTruncate(
	x: uint64[],
	xNeg: boolean,
	n: int32,
	signed: boolean,
): Signed {
	const needed = (n - 1) / 64 + 1;
	const width = (x.length > needed ? x.length : needed) + 1;
	const v = toTwos(x, xNeg, width);
	const out = filled(width, 0);
	const extension = signed && bitAt(v, n - 1);
	for (let j: int32 = 0; j < width * 64; j++) {
		if (j < n ? bitAt(v, j) : extension) setBit(out, j);
	}
	return fromTwos(out);
}

function kernelAsIntN(x: uint64[], xNeg: boolean, n: int32): Signed {
	const length = asIntNResultLength(x, xNeg, n);
	if (length < 0) return { negative: xNeg, mag: x };
	const r = filled(length, SENTINEL);
	const negative = asIntN(r, x, xNeg, n);
	return { negative, mag: trimmed(r) };
}

function kernelAsUintN(x: uint64[], xNeg: boolean, n: int32): Signed {
	if (xNeg) {
		const r = filled(asUintNNegResultLength(n), SENTINEL);
		asUintNNeg(r, x, n);
		return { negative: false, mag: trimmed(r) };
	}
	const length = asUintNPosResultLength(x, n);
	if (length < 0) return { negative: false, mag: x };
	const r = filled(length, SENTINEL);
	asUintNPos(r, x, n);
	return { negative: false, mag: trimmed(r) };
}

function nextRandom(ref state: uint64): uint64 {
	let s = state;
	s = s ^ (s << 13);
	s = s ^ (s >> 7);
	s = s ^ (s << 17);
	state = s;
	return s;
}

function randomDigit(ref state: uint64): uint64 {
	const pick = nextRandom(state) % 12;
	if (pick == 0) return 0;
	if (pick == 1) return 1;
	if (pick == 2 || pick == 3) return 0xFFFFFFFFFFFFFFFF;
	if (pick == 4) return 0x8000000000000000;
	if (pick == 5) return 0x7FFFFFFFFFFFFFFF;
	if (pick == 6) return 0xFFFFFFFFFFFFFFFE;
	return nextRandom(state);
}

function randomMagnitude(ref state: uint64, allowEmpty: boolean): uint64[] {
	let length = 1 + (nextRandom(state) % 6) as int32;
	if (allowEmpty && nextRandom(state) % 16 == 0) length = 0;
	const out: uint64[] = [];
	for (let i: int32 = 0; i < length; i++) {
		out.push(randomDigit(state));
	}
	if (length > 0 && out[length - 1] == 0) {
		out[length - 1] = nextRandom(state) % 2 == 0 ? 1 : 0xFFFFFFFFFFFFFFFF;
	}
	return out;
}

function randomAmount(ref state: uint64, limit: int32): int32 {
	if (nextRandom(state) % 4 == 0) {
		return EDGE_AMOUNTS[(nextRandom(state) % 8) as int32];
	}
	return (nextRandom(state) % (limit as uint64)) as int32;
}

function randomBitCount(ref state: uint64, limit: int32): int32 {
	if (nextRandom(state) % 3 == 0) {
		return EDGE_AMOUNTS[1 + (nextRandom(state) % 7) as int32];
	}
	return 1 + (nextRandom(state) % (limit as uint64)) as int32;
}

function bitwiseDisagreement(
	op: int32,
	x: uint64[],
	xNeg: boolean,
	y: uint64[],
	yNeg: boolean,
): boolean {
	return !sameSigned(
		kernelBitwise(op, x, xNeg, y, yNeg),
		modelBitwise(op, x, xNeg, y, yNeg),
	);
}

function sweepBitwise(op: int32, cases: int32): int32 {
	let state = SWEEP_SEED + (op as uint64);
	for (let c: int32 = 0; c < cases; c++) {
		const xNeg = c % 4 == 1 || c % 4 == 2;
		const yNeg = c % 4 == 1 || c % 4 == 3;
		const x = randomMagnitude(state, !xNeg);
		const y = randomMagnitude(state, !yNeg);
		if (bitwiseDisagreement(op, x, xNeg, y, yNeg)) return c;
	}
	return -1;
}

function sweepShift(left: boolean, cases: int32): int32 {
	let state = SWEEP_SEED + ((left ? 11 : 12) as uint64);
	for (let c: int32 = 0; c < cases; c++) {
		const xNeg = c % 2 == 1;
		const x = randomMagnitude(state, false);
		const amount = randomAmount(state, x.length * 64 + 130);
		const kernel = left
			? kernelShiftLeft(x, xNeg, amount)
			: kernelShiftRight(x, xNeg, amount);
		const model = left
			? modelShiftLeft(x, xNeg, amount)
			: modelShiftRight(x, xNeg, amount);
		if (!sameSigned(kernel, model)) return c;
	}
	return -1;
}

function sweepTruncate(signed: boolean, cases: int32): int32 {
	let state = SWEEP_SEED + ((signed ? 21 : 22) as uint64);
	for (let c: int32 = 0; c < cases; c++) {
		const xNeg = c % 2 == 1;
		let x = randomMagnitude(state, false);
		const n = randomBitCount(state, x.length * 64 + 70);
		if (c % 6 == 5) {
			x = filled((n - 1) / 64 + 3, 0);
			setBit(x, n - 1);
			setBit(x, n + ((nextRandom(state) % 70) as int32));
			x = trimmed(x);
		}
		const kernel = signed
			? kernelAsIntN(x, xNeg, n)
			: kernelAsUintN(x, xNeg, n);
		if (!sameSigned(kernel, modelTruncate(x, xNeg, n, signed))) return c;
	}
	return -1;
}

function knownBitwise(
	op: int32,
	x: uint64[],
	xNeg: boolean,
	y: uint64[],
	yNeg: boolean,
	mag: uint64[],
	negative: boolean,
): boolean {
	const expected: Signed = { negative, mag };
	return (
		sameSigned(kernelBitwise(op, x, xNeg, y, yNeg), expected) &&
		sameSigned(modelBitwise(op, x, xNeg, y, yNeg), expected) &&
		sameSigned(kernelBitwise(op, y, yNeg, x, xNeg), expected)
	);
}

function knownShift(
	left: boolean,
	x: uint64[],
	xNeg: boolean,
	amount: int32,
	mag: uint64[],
	negative: boolean,
): boolean {
	const expected: Signed = { negative, mag };
	if (left) {
		return (
			sameSigned(kernelShiftLeft(x, xNeg, amount), expected) &&
			sameSigned(modelShiftLeft(x, xNeg, amount), expected)
		);
	}
	return (
		sameSigned(kernelShiftRight(x, xNeg, amount), expected) &&
		sameSigned(modelShiftRight(x, xNeg, amount), expected)
	);
}

function knownTruncate(
	signed: boolean,
	x: uint64[],
	xNeg: boolean,
	n: int32,
	mag: uint64[],
	negative: boolean,
): boolean {
	const expected: Signed = { negative, mag };
	const kernel = signed ? kernelAsIntN(x, xNeg, n) : kernelAsUintN(x, xNeg, n);
	return (
		sameSigned(kernel, expected) &&
		sameSigned(modelTruncate(x, xNeg, n, signed), expected)
	);
}

function edgeBitwiseDisagreements(op: int32): int32 {
	let bad = 0;
	const edges = edgeMagnitudes();
	for (const x of edges) {
		for (const y of edges) {
			for (let signs: int32 = 0; signs < 4; signs++) {
				const xNeg = signs == 1 || signs == 2;
				const yNeg = signs == 1 || signs == 3;
				if (bitwiseDisagreement(op, x, xNeg, y, yNeg)) bad += 1;
			}
		}
		const zero: uint64[] = [];
		if (bitwiseDisagreement(op, zero, false, x, false)) bad += 1;
		if (bitwiseDisagreement(op, x, false, zero, false)) bad += 1;
		if (bitwiseDisagreement(op, zero, false, x, true)) bad += 1;
	}
	return bad;
}

test "and matches the model on edge operands in every sign pairing" {
	assert edgeBitwiseDisagreements(AND) == 0;
}

test "or matches the model on edge operands in every sign pairing" {
	assert edgeBitwiseDisagreements(OR) == 0;
}

test "xor matches the model on edge operands in every sign pairing" {
	assert edgeBitwiseDisagreements(XOR) == 0;
}

test "and agrees with the model on 4000 swept operand pairs" {
	assert sweepBitwise(AND, 4000) == -1;
}

test "or agrees with the model on 4000 swept operand pairs" {
	assert sweepBitwise(OR, 4000) == -1;
}

test "xor agrees with the model on 4000 swept operand pairs" {
	assert sweepBitwise(XOR, 4000) == -1;
}

test "and known answers hold for the kernel, the model and swapped operands" {
	assert knownBitwise(
		AND,
		KA,
		false,
		KB,
		false,
		[0x0123456789ABCDEF, 0x8000000000000000],
		false,
	);
	assert knownBitwise(
		AND,
		KA,
		true,
		KB,
		true,
		[0xFFFFFFFFFFFFFFFF, 0xFEDCBA9876543210, 0x5],
		true,
	);
	assert knownBitwise(
		AND,
		KB,
		false,
		KA,
		true,
		[0x1, 0x7EDCBA9876543210],
		false,
	);
	assert knownBitwise(AND, KD, true, KC, true, KD, true);
}

test "or known answers hold for the kernel, the model and swapped operands" {
	assert knownBitwise(
		OR,
		KB,
		false,
		KA,
		false,
		[0xFFFFFFFFFFFFFFFF, 0xFEDCBA9876543210, 0x5],
		false,
	);
	assert knownBitwise(
		OR,
		KB,
		true,
		KA,
		true,
		[0x0123456789ABCDEF, 0x8000000000000000],
		true,
	);
	assert knownBitwise(OR, KA, false, KB, true, [0x1, 0x7EDCBA9876543210], true);
	assert knownBitwise(OR, KC, true, KD, true, KC, true);
}

test "xor known answers hold for the kernel, the model and swapped operands" {
	assert knownBitwise(
		XOR,
		KA,
		false,
		KC,
		false,
		[0x0, 0x8000000000000000, 0x5],
		false,
	);
	assert knownBitwise(
		XOR,
		KA,
		true,
		KB,
		true,
		[0xFEDCBA9876543210, 0x7EDCBA9876543210, 0x5],
		false,
	);
	assert knownBitwise(
		XOR,
		KB,
		false,
		KD,
		true,
		[0xFEDCBA9876543211, 0x0123456789ABCDEF],
		true,
	);
	assert knownBitwise(
		XOR,
		KC,
		true,
		KD,
		true,
		[0x1, 0xFFFFFFFFFFFFFFFF],
		false,
	);
}

test "left shift over edge operands and amounts matches the model" {
	let bad = 0;
	for (const x of edgeMagnitudes()) {
		for (const amount of EDGE_AMOUNTS) {
			if (
				!sameSigned(
					kernelShiftLeft(x, false, amount),
					modelShiftLeft(x, false, amount),
				)
			) bad += 1;
			if (
				!sameSigned(
					kernelShiftLeft(x, true, amount),
					modelShiftLeft(x, true, amount),
				)
			) bad += 1;
		}
	}
	assert bad == 0;
}

test "right shift over edge operands and amounts matches the model" {
	let bad = 0;
	for (const x of edgeMagnitudes()) {
		for (const amount of EDGE_AMOUNTS) {
			if (
				!sameSigned(
					kernelShiftRight(x, false, amount),
					modelShiftRight(x, false, amount),
				)
			) bad += 1;
			if (
				!sameSigned(
					kernelShiftRight(x, true, amount),
					modelShiftRight(x, true, amount),
				)
			) bad += 1;
		}
	}
	assert bad == 0;
}

test "left shift agrees with the model on 3000 swept operands and amounts" {
	assert sweepShift(true, 3000) == -1;
}

test "right shift agrees with the model on 3000 swept operands and amounts" {
	assert sweepShift(false, 3000) == -1;
}

test "left shift known answers include the carry digit and whole-digit moves" {
	assert knownShift(true, KA, false, 1, [0xFFFFFFFFFFFFFFFE, 0x1, 0xB], false);
	assert knownShift(true, KC, true, 65, [0x0, 0xFFFFFFFFFFFFFFFE, 0x1], true);
	assert knownShift(
		true,
		KA,
		false,
		64,
		[0x0, 0xFFFFFFFFFFFFFFFF, 0x8000000000000000, 0x5],
		false,
	);
	assert knownShift(
		true,
		KB,
		false,
		127,
		[0x0, 0x8000000000000000, 0x0091A2B3C4D5E6F7, 0x7F6E5D4C3B2A1908],
		false,
	);
	assert knownShift(true, KC, false, 0, KC, false);
}

test "right shift known answers round negatives down and grow on all-ones" {
	assert knownShift(
		false,
		KA,
		false,
		1,
		[0x7FFFFFFFFFFFFFFF, 0xC000000000000000, 0x2],
		false,
	);
	assert knownShift(
		false,
		KA,
		true,
		1,
		[0x8000000000000000, 0xC000000000000000, 0x2],
		true,
	);
	assert knownShift(false, KA, true, 64, [0x8000000000000001, 0x5], true);
	assert knownShift(false, KC, true, 1, [0x8000000000000000], true);
	assert knownShift(false, KC, true, 64, [0x1], true);
	assert knownShift(false, KB, true, 63, [0xFDB97530ECA86421, 0x1], true);
	assert knownShift(false, KD, true, 127, [0x2], true);
	assert knownShift(false, KA, false, 200, [], false);
	assert knownShift(false, KA, true, 200, [0x1], true);
}

test "asIntN over edge operands and bit counts matches the model" {
	let bad = 0;
	for (const x of edgeMagnitudes()) {
		for (const n of EDGE_AMOUNTS) {
			if (n == 0) continue;
			if (
				!sameSigned(kernelAsIntN(x, false, n), modelTruncate(x, false, n, true))
			) bad += 1;
			if (
				!sameSigned(kernelAsIntN(x, true, n), modelTruncate(x, true, n, true))
			) bad += 1;
		}
	}
	assert bad == 0;
}

test "asUintN over edge operands and bit counts matches the model" {
	let bad = 0;
	for (const x of edgeMagnitudes()) {
		for (const n of EDGE_AMOUNTS) {
			if (n == 0) continue;
			if (
				!sameSigned(
					kernelAsUintN(x, false, n),
					modelTruncate(x, false, n, false),
				)
			) bad += 1;
			if (
				!sameSigned(kernelAsUintN(x, true, n), modelTruncate(x, true, n, false))
			) bad += 1;
		}
	}
	assert bad == 0;
}

test "asIntN agrees with the model on 3000 swept cases with minimums" {
	assert sweepTruncate(true, 3000) == -1;
}

test "asUintN agrees with the model on 3000 swept cases" {
	assert sweepTruncate(false, 3000) == -1;
}

test "asIntN known answers sign-extend, keep the minimum and report unchanged" {
	assert knownTruncate(true, KA, false, 1, [0x1], true);
	assert knownTruncate(true, KA, false, 64, [0x1], true);
	assert knownTruncate(true, KA, true, 65, [0xFFFFFFFFFFFFFFFF], true);
	assert knownTruncate(
		true,
		KB,
		true,
		127,
		[0xFEDCBA9876543211, 0x0123456789ABCDEF],
		false,
	);
	assert knownTruncate(
		true,
		KB,
		false,
		128,
		[0xFEDCBA9876543211, 0x0123456789ABCDEF],
		true,
	);
	assert knownTruncate(
		true,
		[0x8000000000000000],
		true,
		64,
		[0x8000000000000000],
		true,
	);
	assert knownTruncate(
		true,
		[0x8000000000000000],
		false,
		64,
		[0x8000000000000000],
		true,
	);
	assert knownTruncate(true, [0xC], true, 3, [0x4], true);
}

test "asIntN of a longer value that truncates to -2^(n-1) stays negative" {
	assert knownTruncate(
		true,
		[0x8000000000000000, 0x3],
		true,
		64,
		[0x8000000000000000],
		true,
	);
	assert knownTruncate(
		true,
		[0x0, 0x8000000000000000, 0x7],
		true,
		128,
		[0x0, 0x8000000000000000],
		true,
	);
}

test "asUintN known answers reduce negatives modulo 2^n and report unchanged" {
	assert knownTruncate(false, KA, false, 1, [0x1], false);
	assert knownTruncate(false, KA, true, 65, [0x1, 0x1], false);
	assert knownTruncate(
		false,
		KB,
		true,
		127,
		[0xFEDCBA9876543211, 0x0123456789ABCDEF],
		false,
	);
	assert knownTruncate(false, KB, false, 128, KB, false);
	assert knownTruncate(false, KC, true, 64, [0x1], false);
	assert knownTruncate(false, [0x0, 0x1], true, 64, [], false);
	assert knownTruncate(false, KA, false, 200, KA, false);
}

test "a result shorter than the operation needs is refused loudly" {
	const short: uint64[] = [0];
	let refused = false;
	try {
		bitwiseAndNegNeg(short, KB, KB);
	} catch (e) {
		refused = true;
	}
	assert refused;
}
