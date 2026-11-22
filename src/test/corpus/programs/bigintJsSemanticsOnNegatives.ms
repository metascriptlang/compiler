// @stdout: div 767858 | mod 723187 | and 557715 | or 313843 | xor 475257 | shl 939510 | shr 504181 | wrap 518629 | unary 539864
// note: digests of node-computed BigInt results: division truncates and % takes the dividend's sign, & | ^ ~ read negatives as infinite two's complement, >> floors, a negative count reverses a shift, asIntN/asUintN wrap; operands cross one limb (2^64) and 2^130.

function digestOf(text: string, seed: number): number {
	let h = seed;
	for (let i = 0; i < text.length; i++) h = (h * 31 + text.charCodeAt(i)) % 1000003;
	return h;
}

const as: bigint[] = [-13n, -8n, -1n, 0n, 5n, 13n, -(2n ** 64n) - 3n, 2n ** 64n + 3n, -(2n ** 130n), 2n ** 130n - 1n];
const bs: bigint[] = [-7n, -3n, -2n, 1n, 3n, 7n, 2n ** 65n + 1n, -(2n ** 65n) - 1n];
const counts: bigint[] = [-130n, -64n, -3n, -1n, 0n, 1n, 3n, 64n, 70n];
const widths: int64[] = [0, 1, 8, 64, 70];

function fold(f: (a: bigint, b: bigint) => bigint, ys: bigint[]): number {
	let h: number = 7;
	for (const a of as) for (const b of ys) h = digestOf(f(a, b).toString(), h);
	return h;
}

let wrap: number = 7;
let unary: number = 7;
for (const a of as) {
	for (const w of widths) {
		wrap = digestOf(BigInt.asIntN(w, a).toString(), wrap);
		wrap = digestOf(BigInt.asUintN(w, a).toString(), wrap);
	}
	unary = digestOf((~a).toString(), unary);
	unary = digestOf((-a).toString(), unary);
}

console.log(
	`div ${fold((a, b) => a / b, bs)} | mod ${fold((a, b) => a % b, bs)} | and ${fold((a, b) => a & b, bs)} | or ${fold((a, b) => a | b, bs)} | xor ${fold((a, b) => a ^ b, bs)} | shl ${fold((a, b) => a << b, counts)} | shr ${fold((a, b) => a >> b, counts)} | wrap ${wrap} | unary ${unary}`,
);
