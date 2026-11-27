import {
	addAndReturnCarry,
	addAndReturnOverflow,
	compare,
	compareNoNormalize,
	countLeadingZeros,
	digitDiv,
	digitMul,
	normalizedLength,
	subtractAndReturnBorrow,
} from "./digits";
import { multiplySingle } from "./multiply";

const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;

function clearFrom(digits: Span<uint64>, start: int32): void {
	for (let i = start; i < digits.length; i++) {
		digits[i] = 0;
	}
}

function copyInto(result: Span<uint64>, digits: Readonly<Span<uint64>>): void {
	for (let i: int32 = 0; i < digits.length; i++) {
		result[i] = digits[i];
	}
	clearFrom(result, digits.length);
}

export function shiftLeftBits(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	shift: int32,
): void {
	if (shift == 0) return copyInto(result, digits);
	const left = shift as uint64;
	const right = (64 - shift) as uint64;
	let carry: uint64 = 0;
	for (let i: int32 = 0; i < digits.length; i++) {
		const d = digits[i];
		result[i] = (d << left) | carry;
		carry = d >> right;
	}
	if (digits.length < result.length) {
		result[digits.length] = carry;
		clearFrom(result, digits.length + 1);
	}
}

export function shiftRightBits(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	shift: int32,
): void {
	const view = digits[0 .. normalizedLength(digits)];
	if (shift == 0) return copyInto(result, view);
	if (view.length == 0) return clearFrom(result, 0);
	const right = shift as uint64;
	const left = (64 - shift) as uint64;
	let carry = view[0] >> right;
	for (let i: int32 = 0; i + 1 < view.length; i++) {
		const d = view[i + 1];
		result[i] = (d << left) | carry;
		carry = d >> right;
	}
	result[view.length - 1] = carry;
	clearFrom(result, view.length);
}

export function divideSingle(
	quotient: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: uint64,
): uint64 {
	const length = dividend.length;
	let remainder: uint64 = 0;
	let start = length;
	if (dividend[length - 1] < divisor) {
		start = length - 1;
		remainder = dividend[length - 1];
	}
	if (quotient.length == 0) {
		let i = start;
		while (i > 0) {
			i -= 1;
			const low = dividend[i];
			remainder = low - digitDiv(remainder, low, divisor) * divisor;
		}
		return remainder;
	}
	let i = start;
	while (i > 0) {
		i -= 1;
		const low = dividend[i];
		const q = digitDiv(remainder, low, divisor);
		remainder = low - q * divisor;
		quotient[i] = q;
	}
	clearFrom(quotient, start);
	return remainder;
}

function productGreaterThan(
	factor1: uint64,
	factor2: uint64,
	high: uint64,
	low: uint64,
): boolean {
	let resultHigh: uint64 = 0;
	const resultLow = digitMul(factor1, factor2, resultHigh);
	return resultHigh > high || (resultHigh == high && resultLow > low);
}

export function divideSchoolbook(
	quotient: Span<uint64>,
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
): void {
	const n = divisor.length;
	const m = dividend.length - n;
	const qhatv = new Array<uint64>(n + 1);
	const shift = countLeadingZeros(divisor[n - 1]);
	const v = new Array<uint64>(n);
	shiftLeftBits(v, divisor, shift);
	const u = new Array<uint64>(dividend.length + 1);
	shiftLeftBits(u, dividend, shift);
	const vn1 = v[n - 1];
	const vn2 = v[n - 2];
	let j = m;
	while (j >= 0) {
		let qhat = ALL_ONES;
		const ujn = u[j + n];
		if (ujn != vn1) {
			const ujn1 = u[j + n - 1];
			qhat = digitDiv(ujn, ujn1, vn1);
			let rhat = ujn1 - qhat * vn1;
			const ujn2 = u[j + n - 2];
			while (productGreaterThan(qhat, vn2, rhat, ujn2)) {
				qhat -= 1;
				const prevRhat = rhat;
				rhat += vn1;
				if (rhat < prevRhat) break;
			}
		}
		if (qhat == 0) {
			clearFrom(qhatv, 0);
		} else {
			multiplySingle(qhatv, v, qhat);
		}
		let c = subtractAndReturnBorrow(
			u[j .. j + n + 1],
			u[j .. j + n + 1],
			qhatv,
		);
		if (c != 0) {
			c = addAndReturnCarry(u[j .. j + n], u[j .. j + n], v);
			u[j + n] = u[j + n] + c;
			qhat -= 1;
		}
		if (quotient.length != 0) {
			if (j >= quotient.length) {
				if (qhat != 0) {
					throw new Error("internal: divideSchoolbook: quotient too short");
				}
			} else {
				quotient[j] = qhat;
			}
		}
		j -= 1;
	}
	if (remainder.length != 0) shiftRightBits(remainder, u, shift);
	clearFrom(quotient, m + 1);
}

export function divide(
	quotient: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
): void {
	const dividendLength = normalizedLength(dividend);
	const divisorLength = normalizedLength(divisor);
	if (divisorLength == 0) throw new Error("internal: divide: zero divisor");
	const a = dividend[0 .. dividendLength];
	const b = divisor[0 .. divisorLength];
	const order = compareNoNormalize(a, b);
	if (order < 0) return clearFrom(quotient, 0);
	if (order == 0) {
		quotient[0] = 1;
		return clearFrom(quotient, 1);
	}
	if (divisorLength == 1) {
		divideSingle(quotient, a, b[0]);
		return;
	}
	divideSchoolbook(quotient, quotient[0 .. 0], a, b);
}

export function modulo(
	remainder: Span<uint64>,
	dividend: Readonly<Span<uint64>>,
	divisor: Readonly<Span<uint64>>,
): void {
	const dividendLength = normalizedLength(dividend);
	const divisorLength = normalizedLength(divisor);
	if (divisorLength == 0) throw new Error("internal: modulo: zero divisor");
	const a = dividend[0 .. dividendLength];
	const b = divisor[0 .. divisorLength];
	const order = compareNoNormalize(a, b);
	if (order < 0) return copyInto(remainder, a);
	if (order == 0) return clearFrom(remainder, 0);
	if (divisorLength == 1) {
		remainder[0] = divideSingle(remainder[0 .. 0], a, b[0]);
		return clearFrom(remainder, 1);
	}
	divideSchoolbook(remainder[0 .. 0], remainder, a, b);
}

export function divideResultLength(
	dividendLength: int32,
	divisorLength: int32,
): int32 {
	return dividendLength - divisorLength + 1;
}

export function moduloResultLength(divisorLength: int32): int32 {
	return divisorLength;
}

const FILL: uint64 = 0xdeadbeefdeadbeef;

function raised(run: () => void): string {
	try {
		run();
	} catch (error) {
		return error.message;
	}
	return "";
}

function filled(length: int32): uint64[] {
	const digits = new Array<uint64>(length);
	for (let i: int32 = 0; i < length; i++) digits[i] = FILL;
	return digits;
}

function quotientLength(a: uint64[], b: uint64[]): int32 {
	const aLength = normalizedLength(a);
	const bLength = normalizedLength(b);
	return aLength >= bLength ? divideResultLength(aLength, bLength) : 1;
}

function expectDivision(
	a: uint64[],
	b: uint64[],
	quotient: uint64[],
	remainder: uint64[],
): boolean {
	const q = new Array<uint64>(quotientLength(a, b));
	divide(q, a, b);
	const r = new Array<uint64>(moduloResultLength(b.length));
	modulo(r, a, b);
	if (compare(q, quotient) != 0 || compare(r, remainder) != 0) return false;
	const aLength = normalizedLength(a);
	const bLength = normalizedLength(b);
	if (bLength < 2 || aLength < bLength) return true;
	const bothQ = new Array<uint64>(aLength - bLength + 1);
	const bothR = new Array<uint64>(bLength);
	divideSchoolbook(bothQ, bothR, a[0 .. aLength], b[0 .. bLength]);
	if (compare(bothQ, quotient) != 0 || compare(bothR, remainder) != 0) {
		return false;
	}
	const onlyQ = new Array<uint64>(aLength - bLength + 1);
	divideSchoolbook(
		onlyQ,
		new Array<uint64>(0),
		a[0 .. aLength],
		b[0 .. bLength],
	);
	const onlyR = new Array<uint64>(bLength);
	divideSchoolbook(
		new Array<uint64>(0),
		onlyR,
		a[0 .. aLength],
		b[0 .. bLength],
	);
	return compare(onlyQ, quotient) == 0 && compare(onlyR, remainder) == 0;
}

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
		else if (kind == 1) digits[i] = 0xFFFFFFFFFFFFFFFF;
		else if (kind == 2) digits[i] = 0x8000000000000000;
		else if (kind == 3) digits[i] = 1;
		else digits[i] = next(state);
	}
	return digits;
}

function productPlus(
	quotient: uint64[],
	divisor: uint64[],
	remainder: uint64[],
): uint64[] {
	const product = new Array<uint64>(quotient.length + divisor.length);
	for (let k: int32 = 0; k < divisor.length; k++) {
		if (divisor[k] == 0) continue;
		const partial = new Array<uint64>(quotient.length + 1);
		multiplySingle(partial, quotient, divisor[k]);
		addAndReturnOverflow(product[k .. product.length], partial);
	}
	addAndReturnOverflow(product, remainder);
	return product;
}

test "a quotient times the divisor plus the remainder rebuilds the dividend and the remainder stays under the divisor over a biased sweep" {
	let state: uint64 = 0x9e3779b97f4a7c15;
	let cases: int32 = 0;
	let failures: int32 = 0;
	for (let c: int32 = 0; c < 4000; c++) {
		const aCount = ((next(state) % 14) as int32) + 1;
		const bCount = ((next(state) % 8) as int32) + 1;
		const a = biasedDigits(aCount, state);
		const b = biasedDigits(bCount, state);
		if (normalizedLength(b) == 0) b[0] = 1;
		const q = new Array<uint64>(quotientLength(a, b));
		divide(q, a, b);
		const r = new Array<uint64>(moduloResultLength(b.length));
		modulo(r, a, b);
		cases += 1;
		if (compare(productPlus(q, b, r), a) != 0 || compare(r, b) >= 0) {
			failures += 1;
		}
	}
	assert cases == 4000;
	assert failures == 0;
}

test "divideSingle divides when the top dividend digit is at least the divisor" {
	const quotient = new Array<uint64>(3);
	const remainder = divideSingle(
		quotient,
		[0x0123456789abcdef, 0xfedcba9876543210, 0xff],
		0xf0,
	);
	assert remainder == 0xf;
	assert quotient[0] == 0x0136b06e70b742;
	assert quotient[1] == 0x110fda60a2a059cf;
	assert quotient[2] == 1;
}

test "divideSingle starts under the top digit when it is below the divisor and the quotient may be one digit short" {
	const dividend: uint64[] = [0x0123456789abcdef, 0xfedcba9876543210, 0xff];
	const quotient = new Array<uint64>(2);
	const remainder = divideSingle(quotient, dividend, 0x1000000000000007);
	assert remainder == 0x91a2b3c506e6b7;
	assert quotient[0] == 0xedcba987653c2108;
	assert quotient[1] == 0xfff;
}

test "divideSingle with an empty quotient returns the remainder in both branches" {
	const dividend: uint64[] = [0x0123456789abcdef, 0xfedcba9876543210, 0xff];
	assert divideSingle(new Array<uint64>(0), dividend, 0xf0) == 0xf;
	assert divideSingle(new Array<uint64>(0), dividend, 0x1000000000000007) ==
		0x91a2b3c506e6b7;
}

test "divideSingle zero fills a quotient longer than the dividend in both branches" {
	const dividend: uint64[] = [0x0123456789abcdef, 0xfedcba9876543210, 0xff];
	const high = filled(5);
	divideSingle(high, dividend, 0xf0);
	assert high[2] == 1 && high[3] == 0 && high[4] == 0;
	const low = filled(5);
	divideSingle(low, dividend, 0x1000000000000007);
	assert low[1] == 0xfff && low[2] == 0 && low[3] == 0 && low[4] == 0;
}

test "divideSingle of a one-digit dividend under the divisor leaves a zero quotient and the dividend" {
	const quotient = filled(2);
	assert divideSingle(quotient, [5], 7) == 5;
	assert quotient[0] == 0 && quotient[1] == 0;
}

test "shiftLeftBits shifts into an extra digit and zero fills beyond it" {
	const result = filled(4);
	shiftLeftBits(result, [0x8000000000000001, 3], 4);
	assert result[0] == 0x10 && result[1] == 0x38 && result[2] == 0;
	assert result[3] == 0;
}

test "shiftLeftBits shifts in place when result and digits share storage" {
	const shared: uint64[] = [0x8000000000000001, 3, 0];
	shiftLeftBits(shared, shared, 4);
	assert shared[0] == 0x10 && shared[1] == 0x38 && shared[2] == 0;
}

test "shiftLeftBits by zero copies the digits and zero fills the rest" {
	const result = filled(3);
	shiftLeftBits(result, [7, 9], 0);
	assert result[0] == 7 && result[1] == 9 && result[2] == 0;
}

test "shiftRightBits shifts the normalized digits and zero fills beyond them" {
	const result = filled(5);
	shiftRightBits(result, [0x123456789abcdef1, 0xfedcba9876543215, 0, 0], 4);
	assert result[0] == 0x5123456789abcdef;
	assert result[1] == 0x0fedcba987654321;
	assert result[2] == 0 && result[3] == 0 && result[4] == 0;
}

test "shiftRightBits shifts in place when result and digits share storage" {
	const shared: uint64[] = [0x123456789abcdef1, 0xfedcba9876543215, 0, 0];
	shiftRightBits(shared, shared, 4);
	assert shared[0] == 0x5123456789abcdef;
	assert shared[1] == 0x0fedcba987654321;
	assert shared[2] == 0 && shared[3] == 0;
}

test "shiftRightBits by zero copies the normalized digits and an all-zero input clears the result" {
	const result = filled(3);
	shiftRightBits(result, [7, 9, 0], 0);
	assert result[0] == 7 && result[1] == 9 && result[2] == 0;
	const cleared = filled(2);
	shiftRightBits(cleared, [0, 0], 5);
	assert cleared[0] == 0 && cleared[1] == 0;
}

test "divideSchoolbook with a quotient one digit short keeps a zero top quotient digit" {
	const quotient = new Array<uint64>(2);
	divideSchoolbook(
		quotient,
		new Array<uint64>(0),
		[1, 2, 3, 4],
		[5, 0x8000000000000000],
	);
	assert quotient[0] == 5 && quotient[1] == 8;
}

test "divideSchoolbook zero fills a quotient and a remainder longer than needed" {
	const quotient = filled(5);
	const remainder = filled(4);
	divideSchoolbook(
		quotient,
		remainder,
		[0, 0, 0, 0x8000000000000000],
		[0xFFFFFFFFFFFFFFFF, 0x8000000000000000],
	);
	assert quotient[0] == 5 && quotient[1] == 0xfffffffffffffffe;
	assert quotient[2] == 0 && quotient[3] == 0 && quotient[4] == 0;
	assert remainder[0] == 5 && remainder[1] == 0x7ffffffffffffff9;
	assert remainder[2] == 0 && remainder[3] == 0;
}

test "divide zero fills a quotient longer than the result and modulo a longer remainder" {
	const dividend: uint64[] = [
		0x9e3779b97f4a7c15,
		0xbf58476d1ce4e5b9,
		0x94d049bb133111eb,
		0x2545f4914f6cdd1d,
	];
	const divisor: uint64[] = [0x1122334455667788, 0x00000001deadbeef];
	const quotient = filled(6);
	divide(quotient, dividend, divisor);
	assert quotient[3] == 0 && quotient[4] == 0 && quotient[5] == 0;
	const remainder = filled(4);
	modulo(remainder, dividend, divisor);
	assert remainder[2] == 0 && remainder[3] == 0;
}

test "divide of a dividend smaller than the divisor clears the whole quotient" {
	const quotient = filled(3);
	divide(quotient, [7, 8], [1, 2, 3]);
	assert quotient[0] == 0 && quotient[1] == 0 && quotient[2] == 0;
}

test "divide of equal values writes one and zero fills the rest" {
	const quotient = filled(3);
	divide(quotient, [7, 8, 0], [7, 8]);
	assert quotient[0] == 1 && quotient[1] == 0 && quotient[2] == 0;
}

test "modulo of a smaller dividend copies it and zero fills the rest" {
	const remainder = filled(4);
	modulo(remainder, [7, 8, 0], [1, 2, 3]);
	assert remainder[0] == 7 && remainder[1] == 8;
	assert remainder[2] == 0 && remainder[3] == 0;
}

test "modulo of equal values clears the remainder" {
	const remainder = filled(3);
	modulo(remainder, [7, 8], [7, 8, 0]);
	assert remainder[0] == 0 && remainder[1] == 0 && remainder[2] == 0;
}

test "modulo by a single digit writes the remainder and zero fills the rest" {
	const remainder = filled(3);
	modulo(remainder, [0x0123456789abcdef, 0xfedcba9876543210, 0xff], [0xf0]);
	assert remainder[0] == 0xf && remainder[1] == 0 && remainder[2] == 0;
}

test "divide and modulo ignore leading zero digits of both operands" {
	const quotient = new Array<uint64>(3);
	divide(quotient, [100, 0, 0], [7, 0]);
	assert quotient[0] == 14 && quotient[1] == 0 && quotient[2] == 0;
	const remainder = new Array<uint64>(2);
	modulo(remainder, [100, 0, 0], [7, 0]);
	assert remainder[0] == 2 && remainder[1] == 0;
}

test "divideSchoolbook refuses a quotient that would drop a nonzero digit" {
	assert raised(() => {
		divideSchoolbook(
			filled(1),
			new Array<uint64>(0),
			[0, 0, 0, 0x8000000000000000],
			[0xFFFFFFFFFFFFFFFF, 0x8000000000000000],
		);
	}) == "internal: divideSchoolbook: quotient too short";
}

test "divide and modulo refuse a divisor that normalizes to zero" {
	assert raised(() => {
		divide(new Array<uint64>(1), [5], [0, 0]);
	}) == "internal: divide: zero divisor";
	assert raised(() => {
		divide(new Array<uint64>(1), [5], new Array<uint64>(0));
	}) == "internal: divide: zero divisor";
	assert raised(() => {
		modulo(new Array<uint64>(1), [5], [0, 0]);
	}) == "internal: modulo: zero divisor";
}

test "a single-digit divisor at most the top dividend digit divides every dividend digit" {
	assert expectDivision(
		[0x0123456789abcdef, 0xfedcba9876543210, 255],
		[240],
		[0x000136b06e70b742, 0x110fda60a2a059cf, 1],
		[15],
	);
}

test "a single-digit divisor above the top dividend digit starts under the top digit" {
	assert expectDivision(
		[0x0123456789abcdef, 0xfedcba9876543210, 255],
		[0x1000000000000007],
		[0xedcba987653c2108, 4095],
		[0x0091a2b3c506e6b7],
	);
}

test "a single-digit divisor equal to the top dividend digit takes the first branch" {
	assert expectDivision(
		[85, 0xaabbccddeeff0011, 255],
		[255],
		[0x1111111111111111, 0x00ab673412010000, 1],
		[102],
	);
}

test "a single-digit divisor of all ones divides a long dividend" {
	assert expectDivision(
		[
			0xffffffffffffffff,
			0xffffffffffffffff,
			0xffffffffffffffff,
			0x7fffffffffffffff,
			3,
		],
		[0xffffffffffffffff],
		[0x8000000000000003, 0x8000000000000003, 0x8000000000000003, 3],
		[0x8000000000000002],
	);
}

test "a two-digit divisor needing normalization shift 0 divides four digits" {
	assert expectDivision(
		[
			0x9e3779b97f4a7c15,
			0xbf58476d1ce4e5b9,
			0x94d049bb133111eb,
			0x2545f4914f6cdd1d,
		],
		[0x0123456789abcdef, 0x8000000000000001],
		[0x93df1eb12b897a87, 0x4a8be9229ed9ba3a],
		[0xbae59bbcaba5fd0c, 0x7ea55a100642e157],
	);
}

test "a two-digit divisor needing normalization shift 1 divides four digits" {
	assert expectDivision(
		[
			0x9e3779b97f4a7c15,
			0xbf58476d1ce4e5b9,
			0x94d049bb133111eb,
			0x2545f4914f6cdd1d,
		],
		[0xfedcba9876543210, 0x4a5b6c7d8e9fa0b1],
		[0x6a67b2afa16b5083, 0x80537766cd03779b],
		[0x2602971da5dfdde5, 0x448dee1a0de7ea99],
	);
}

test "a two-digit divisor needing normalization shift 31 divides four digits" {
	assert expectDivision(
		[
			0x9e3779b97f4a7c15,
			0xbf58476d1ce4e5b9,
			0x94d049bb133111eb,
			0x2545f4914f6cdd1d,
		],
		[0x1122334455667788, 0x00000001deadbeef],
		[0xe8b76946d5e896d5, 0xfa082b9bd1521328, 0x0000000013ef1718],
		[0xee79aa53ebbf57ed, 0x00000000887b3f96],
	);
}

test "a two-digit divisor needing normalization shift 63 divides four digits" {
	assert expectDivision(
		[
			0x9e3779b97f4a7c15,
			0xbf58476d1ce4e5b9,
			0x94d049bb133111eb,
			0x2545f4914f6cdd1d,
		],
		[0x0f0f0f0f0f0f0f0f, 1],
		[0x9c3c7cef1871f149, 0x47640a90cccfb5cf, 0x2333d8c2205897f1],
		[0x10d19f30f93311ce],
	);
}

test "a three-digit bit-normalized divisor divides a five-digit dividend" {
	assert expectDivision(
		[
			0xa5a5a5a5a5a5a5a5,
			0x5a5a5a5a5a5a5a5a,
			0xc3c3c3c3c3c3c3c3,
			0x3c3c3c3c3c3c3c3c,
			0x123456789abcdef0,
		],
		[0x1111111111111111, 0x2222222222222222, 0xf000000000000001],
		[0x28c6d4eb80e956ef, 0x136b06e70b742100],
		[0x41f72b4ef28200c6, 0xb3b3029b96e91e15, 0xcb1cc1d9548fdae7],
	);
}

test "equal top digits force the all-ones quotient estimate" {
	assert expectDivision(
		[5, 0, 0x8000000000000000],
		[1, 0x8000000000000000],
		[0xffffffffffffffff],
		[6, 0x7fffffffffffffff],
	);
}

test "the estimate correction loop lowers an estimate that is two too high" {
	assert expectDivision(
		[1, 0x0fef792866836886, 0xffffffffffffffff, 0xffffffffffffffff, 0],
		[0x74e69a5d0dd27a65, 0x8f2c6ec8cc4169a3, 1],
		[0xa1c4b975b5a640da, 0xa42de09a910f3012],
		[0x43f3951fd5ac85ff, 0x03f9f9a0723572b1, 1],
	);
}

test "a quotient estimate one too high is repaired by adding the divisor back" {
	assert expectDivision(
		[0, 0, 0, 0x8000000000000000],
		[0xffffffffffffffff, 0x8000000000000000],
		[5, 0xfffffffffffffffe],
		[5, 0x7ffffffffffffff9],
	);
}

test "add-back also repairs a three-digit divisor without the all-ones estimate" {
	assert expectDivision(
		[0x1703208942740830, 1, 1, 1],
		[0xffffffffffffffff, 0x8000000000000000, 0x8000000000000000],
		[1],
		[0x1703208942740831, 0x8000000000000000, 0x8000000000000000],
	);
}

test "a dividend equal to the divisor gives quotient one and remainder zero" {
	assert expectDivision([7, 8, 9], [7, 8, 9], [1], []);
}

test "a dividend smaller than the divisor gives quotient zero and itself as remainder" {
	assert expectDivision([7, 8], [1, 2, 3], [], [7, 8]);
}

test "a dividend with leading zero digits divides like its normalized value" {
	assert expectDivision([100, 0, 0], [7, 0], [14], [2]);
}

test "divideResultLength is the digit difference plus one and moduloResultLength the divisor length" {
	assert divideResultLength(5, 2) == 4;
	assert divideResultLength(3, 3) == 1;
	assert moduloResultLength(3) == 3;
}
