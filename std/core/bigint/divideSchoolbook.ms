import {
	addAndReturnCarry,
	countLeadingZeros,
	digitDiv,
	digitMul,
	normalizedLength,
	subtractAndReturnBorrow,
} from "./digits";
import { multiplySingle } from "./multiply";

const ALL_ONES: uint64 = 0xFFFFFFFFFFFFFFFF;

export function clearFrom(digits: Span<uint64>, start: int32): void {
	for (let i = start; i < digits.length; i++) {
		digits[i] = 0;
	}
}

export function copyInto(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
): void {
	for (let i: int32 = 0; i < digits.length; i++) {
		result[i] = digits[i];
	}
	clearFrom(result, digits.length);
}

export function putAt(
	result: Span<uint64>,
	digits: Readonly<Span<uint64>>,
	count: int32,
): void {
	const length = digits.length < count ? digits.length : count;
	for (let i: int32 = 0; i < length; i++) result[i] = digits[i];
	for (let i = length; i < count; i++) result[i] = 0;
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
