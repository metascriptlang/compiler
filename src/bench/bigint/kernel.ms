// Run one binary at a time: a parallel job moves every number.

import { add as addDigits } from "std/core/bigint/digits";
import { multiply, multiplySchoolbook } from "std/core/bigint/multiply";
import { divide, modulo } from "std/core/bigint/divide";
import {
	bitwiseAndPosPos,
	leftShift,
	leftShiftResultLength,
	rightShift,
	rightShiftResultLength,
} from "std/core/bigint/bitwise";

const PAIRS = 8;
const TARGET_MS = 400.0;
const SHIFT_BITS: uint64 = 1001;
const SHIFT_BIG = 1001n;
const HALF = 32n;

let rng: uint64 = 0x2545F4914F6CDD1D;

function nextDigit(): uint64 {
	let x = rng;
	x = x ^ (x << 13);
	x = x ^ (x >> 7);
	x = x ^ (x << 17);
	rng = x;
	return x;
}

function operands(count: int32): uint64[][] {
	const out: uint64[][] = [];
	for (let p = 0; p < PAIRS; p++) {
		const digits = new Array<uint64>(count);
		for (let i = 0; i < count; i++) digits[i] = nextDigit();
		digits[count - 1] = (digits[count - 1] >> 3) | 1;
		out.push(digits);
	}
	return out;
}

function bigOf(digits: uint64[]): bigint {
	let acc = 0n;
	for (let i = digits.length - 1; i >= 0; i--) {
		acc = (acc << HALF) + BigInt((digits[i] >> 32) as number);
		acc = (acc << HALF) + BigInt((digits[i] & 0xFFFFFFFF) as number);
	}
	return acc;
}

function bigsOf(values: uint64[][]): bigint[] {
	const out: bigint[] = [];
	for (const digits of values) out.push(bigOf(digits));
	return out;
}

function bigRing(): bigint[] {
	const out: bigint[] = [];
	for (let p = 0; p < PAIRS; p++) out.push(0n);
	return out;
}

function kernelRing(length: int32): uint64[][] {
	const out: uint64[][] = [];
	for (let p = 0; p < PAIRS; p++) out.push(new Array<uint64>(length));
	return out;
}

function digitOfBig(value: bigint, at: int32): uint64 {
	const moved = value >> BigInt(at * 64);
	const low = Number(BigInt.asUintN(32, moved));
	const high = Number(BigInt.asUintN(32, moved >> HALF));
	return ((high as uint64) << 32) | (low as uint64);
}

function sumBig(ring: bigint[], at: int32): uint64 {
	let sum: uint64 = 0;
	for (let p = 0; p < PAIRS; p++) sum = sum ^ digitOfBig(ring[p], at);
	return sum;
}

function sumKernel(ring: uint64[][], at: int32): uint64 {
	let sum: uint64 = 0;
	for (let p = 0; p < PAIRS; p++) sum = sum ^ ring[p][at];
	return sum;
}

function pad(text: string, width: number): string {
	let out = text;
	while (out.length < width) out = out + " ";
	return out;
}

function measure(run: (n: int32) => void): number[] {
	run(PAIRS);
	let n: int32 = PAIRS;
	let ms = 0.0;
	while (true) {
		const start = performance.now();
		run(n);
		ms = performance.now() - start;
		if (ms >= 20.0) break;
		n = n * 4;
	}
	const scaled = Math.ceil(n * TARGET_MS / ms / PAIRS) * PAIRS;
	const finalN = (scaled < PAIRS ? PAIRS : scaled) as int32;
	const start = performance.now();
	run(finalN);
	ms = performance.now() - start;
	return [finalN, ms * 1e6 / finalN];
}

function row(
	name: string,
	runBig: (n: int32) => void,
	runKernel: (n: int32) => void,
	sumOfBig: () => uint64,
	sumOfKernel: () => uint64,
): void {
	const big = measure(runBig);
	const bigSum = sumOfBig();
	const kernel = measure(runKernel);
	const kernelSum = sumOfKernel();
	console.log(
		pad(name, 26) +
			pad("big n=" + big[0].toString(), 14) +
			pad(big[1].toFixed(1) + " ns", 14) +
			pad("kernel n=" + kernel[0].toString(), 17) +
			pad(kernel[1].toFixed(1) + " ns", 14) +
			"sum big " + bigSum.toString() +
			" kernel " + kernelSum.toString() +
			(bigSum == kernelSum ? " agree" : " DISAGREE"),
	);
}

function rowAdd(): void {
	const xs = operands(2);
	const ys = operands(2);
	const xb = bigsOf(xs);
	const yb = bigsOf(ys);
	const rb = bigRing();
	const rk = kernelRing(3);
	row(
		"add 2+2 digits",
		(n: int32) => { for (let i = 0; i < n; i++) rb[i & 7] = xb[i & 7] + yb[i & 7]; },
		(n: int32) => { for (let i = 0; i < n; i++) addDigits(rk[i & 7], xs[i & 7], ys[i & 7]); },
		() => sumBig(rb, 0),
		() => sumKernel(rk, 0),
	);
}

function rowMulMod(): void {
	const xs = operands(4);
	const ys = operands(4);
	const ms = operands(4);
	const xb = bigsOf(xs);
	const yb = bigsOf(ys);
	const mb = bigsOf(ms);
	const rb = bigRing();
	const rk = kernelRing(4);
	const product = new Array<uint64>(8);
	row(
		"mul 4x4 then mod 4",
		(n: int32) => { for (let i = 0; i < n; i++) rb[i & 7] = (xb[i & 7] * yb[i & 7]) % mb[i & 7]; },
		(n: int32) => {
			for (let i = 0; i < n; i++) {
				multiply(product, xs[i & 7], ys[i & 7]);
				modulo(rk[i & 7], product, ms[i & 7]);
			}
		},
		() => sumBig(rb, 0),
		() => sumKernel(rk, 0),
	);
}

function rowMul(xCount: int32, yCount: int32, direct: boolean): void {
	const xs = operands(xCount);
	const ys = operands(yCount);
	const xb = bigsOf(xs);
	const yb = bigsOf(ys);
	const rb = bigRing();
	const rk = kernelRing(xCount + yCount);
	const label = "mul " + xCount.toString() + "x" + yCount.toString() + (direct ? " schoolbook" : "");
	row(
		label,
		(n: int32) => { for (let i = 0; i < n; i++) rb[i & 7] = xb[i & 7] * yb[i & 7]; },
		direct
			? (n: int32) => { for (let i = 0; i < n; i++) multiplySchoolbook(rk[i & 7], xs[i & 7], ys[i & 7]); }
			: (n: int32) => { for (let i = 0; i < n; i++) multiply(rk[i & 7], xs[i & 7], ys[i & 7]); },
		() => sumBig(rb, 0),
		() => sumKernel(rk, 0),
	);
}

function rowDivide(): void {
	const xs = operands(128);
	const ys = operands(64);
	const xb = bigsOf(xs);
	const yb = bigsOf(ys);
	const qb = bigRing();
	const qk = kernelRing(65);
	row(
		"div 128 by 64 digits",
		(n: int32) => { for (let i = 0; i < n; i++) qb[i & 7] = xb[i & 7] / yb[i & 7]; },
		(n: int32) => { for (let i = 0; i < n; i++) divide(qk[i & 7], xs[i & 7], ys[i & 7]); },
		() => sumBig(qb, 0),
		() => sumKernel(qk, 0),
	);
	const rb = bigRing();
	const rk = kernelRing(64);
	row(
		"mod 128 by 64 digits",
		(n: int32) => { for (let i = 0; i < n; i++) rb[i & 7] = xb[i & 7] % yb[i & 7]; },
		(n: int32) => { for (let i = 0; i < n; i++) modulo(rk[i & 7], xs[i & 7], ys[i & 7]); },
		() => sumBig(rb, 0),
		() => sumKernel(rk, 0),
	);
}

function rowShift(): void {
	const xs = operands(64);
	const xb = bigsOf(xs);
	let leftLength: int32 = 0;
	for (const digits of xs) {
		const length = leftShiftResultLength(digits, SHIFT_BITS);
		if (length > leftLength) leftLength = length;
	}
	const lb = bigRing();
	const lk = kernelRing(leftLength);
	row(
		"shl 64 digits by 1001",
		(n: int32) => { for (let i = 0; i < n; i++) lb[i & 7] = xb[i & 7] << SHIFT_BIG; },
		(n: int32) => { for (let i = 0; i < n; i++) leftShift(lk[i & 7], xs[i & 7], SHIFT_BITS); },
		() => sumBig(lb, 15),
		() => sumKernel(lk, 15),
	);
	const rb = bigRing();
	const rk = kernelRing(rightShiftResultLength(xs[0], false, SHIFT_BITS).length);
	row(
		"shr 64 digits by 1001",
		(n: int32) => { for (let i = 0; i < n; i++) rb[i & 7] = xb[i & 7] >> SHIFT_BIG; },
		(n: int32) => { for (let i = 0; i < n; i++) rightShift(rk[i & 7], xs[i & 7], SHIFT_BITS, false); },
		() => sumBig(rb, 0),
		() => sumKernel(rk, 0),
	);
}

function rowAnd(): void {
	const xs = operands(64);
	const ys = operands(64);
	const xb = bigsOf(xs);
	const yb = bigsOf(ys);
	const rb = bigRing();
	const rk = kernelRing(64);
	row(
		"and 64 digits",
		(n: int32) => { for (let i = 0; i < n; i++) rb[i & 7] = xb[i & 7] & yb[i & 7]; },
		(n: int32) => { for (let i = 0; i < n; i++) bitwiseAndPosPos(rk[i & 7], xs[i & 7], ys[i & 7]); },
		() => sumBig(rb, 0),
		() => sumKernel(rk, 0),
	);
}

rowAdd();
rowMulMod();
rowMul(16, 16, false);
rowMul(32, 32, false);
rowMul(64, 64, false);
rowMul(64, 64, true);
rowMul(128, 128, false);
rowMul(128, 40, false);
rowDivide();
rowShift();
rowAnd();
