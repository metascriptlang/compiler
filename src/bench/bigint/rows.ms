// Run one binary at a time: a parallel job moves every number.
// Language-level bigint only, as a user program writes it: no kernel import.

const RING = 8;
const TARGET_MS = 400.0;

const X128 = 0x1234567890abcdef1234567890abcdefn;
const Y128 = 0xfedcba0987654321fedcba0987654321n;
const X256 = 0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdefn;
const Y256 = 0xfedcba0987654321fedcba0987654321fedcba0987654321fedcba0987654321n;
const MODULUS = (1n << 255n) - 19n;
const A4096 = (1n << 4095n) - 12345n;
const B4096 = (1n << 4094n) + 67891n;
const A8192 = (1n << 8191n) - 12345n;

function ringOf(base: bigint, sign: bigint): bigint[] {
	const out: bigint[] = [];
	for (let j = 0; j < RING; j++) out.push(base + sign * BigInt(j));
	return out;
}

function emptyRing(): bigint[] {
	const out: bigint[] = [];
	for (let j = 0; j < RING; j++) out.push(0n);
	return out;
}

function foldRing(ring: bigint[]): bigint {
	let sum = 0n;
	for (let j = 0; j < RING; j++) sum = BigInt.asUintN(64, sum * 1000003n + BigInt.asUintN(64, ring[j]));
	return sum;
}

function pad(text: string, width: number): string {
	let out = text;
	while (out.length < width) out = out + " ";
	return out;
}

function row(name: string, run: (n: int32) => void, checksum: () => bigint): void {
	run(RING);
	let n: int32 = RING;
	let ms = 0.0;
	while (true) {
		const start = performance.now();
		run(n);
		ms = performance.now() - start;
		if (ms >= 20.0) break;
		n = n * 4;
	}
	const scaled = Math.ceil(n * TARGET_MS / ms / RING) * RING;
	const finalN = (scaled < RING ? RING : scaled) as int32;
	const start = performance.now();
	run(finalN);
	ms = performance.now() - start;
	console.log(
		pad(name, 14) +
			pad("n=" + finalN.toString(), 12) +
			pad((ms * 1e6 / finalN).toFixed(1) + " ns", 16) +
			"checksum " + checksum().toString(16),
	);
}

function rowAdd(): void {
	const xs = ringOf(X128, 1n);
	const ys = ringOf(Y128, 1n);
	const rs = emptyRing();
	row(
		"add128",
		(n: int32) => { for (let i = 0; i < n; i++) rs[i & 7] = xs[i & 7] + ys[i & 7]; },
		() => foldRing(rs),
	);
}

function rowMulMod(): void {
	const xs = ringOf(X256, 1n);
	const ys = ringOf(Y256, 1n);
	const rs = emptyRing();
	row(
		"mulmod256",
		(n: int32) => { for (let i = 0; i < n; i++) rs[i & 7] = (xs[i & 7] * ys[i & 7]) % MODULUS; },
		() => foldRing(rs),
	);
}

function rowMul(): void {
	const xs = ringOf(A4096, 1n);
	const ys = ringOf(B4096, 1n);
	const rs = emptyRing();
	row(
		"mul4096",
		(n: int32) => { for (let i = 0; i < n; i++) rs[i & 7] = xs[i & 7] * ys[i & 7]; },
		() => foldRing(rs),
	);
}

function rowDiv(): void {
	const xs = ringOf(A8192, -1n);
	const ys = ringOf(B4096, 1n);
	const rs = emptyRing();
	row(
		"div8192",
		(n: int32) => { for (let i = 0; i < n; i++) rs[i & 7] = xs[i & 7] / ys[i & 7]; },
		() => foldRing(rs),
	);
}

function rowToString(): void {
	const xs = ringOf(A8192, 1n);
	const texts: string[] = [];
	for (let j = 0; j < RING; j++) texts.push("");
	row(
		"toString8192",
		(n: int32) => { for (let i = 0; i < n; i++) texts[i & 7] = xs[i & 7].toString(); },
		() => {
			let sum = 0;
			for (let j = 0; j < RING; j++) sum += texts[j].length + texts[j].charCodeAt(texts[j].length - 1);
			return BigInt(sum);
		},
	);
}

function rowParse(): void {
	const texts: string[] = [];
	for (const x of ringOf(A8192, 1n)) texts.push(x.toString());
	const rs = emptyRing();
	row(
		"parse8192",
		(n: int32) => { for (let i = 0; i < n; i++) rs[i & 7] = BigInt(texts[i & 7]); },
		() => foldRing(rs),
	);
}

rowAdd();
rowMulMod();
rowMul();
rowDiv();
rowToString();
rowParse();
