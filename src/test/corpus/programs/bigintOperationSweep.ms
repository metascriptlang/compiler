// @stdout: add 76159a58872ce12487086af88da15106937533d768f0ae80becb90e9f4f06003
// @stdout: sub f24c5b3254a61305b3c67c56750cf5d2200ccb612b6e1da5b2ef9ca48d9a08dd
// @stdout: mul de711222e7b631b9083d51134dbc2b4a9e4f68bb798720eb4c23147d320dc20a
// @stdout: div 86a0996cb044f6a32f67528026ce0bc38c9564e95314a51512abcb4884367bb1
// @stdout: rem 15f0c7dc4e1f996ec8d8fe8c4c1f600ee2782ac1e004e30b94a0d43b8f8c60a2
// @stdout: pow ebbb3b3b57cf9c350eb103e752ddd7d0618331ed85af7a2256a5cddb5a3626cf
// @stdout: neg_not 673efce2ee0e1dcf10e6ca9742446dd70eb368cc034d6faaa1a826bf6ca1053e
// @stdout: cmp 2cde3aea2d4d3150ae79eed1aa9b91c5d75efa6649b138e04ba811d0880b96e
// @stdout: wrap 3afdc60aa17e05b46de50748b3bd9d9ca4d60d716c3ef1da8be5f34258868c88
// @stdout: bits 197f8050d7038c3d4039856ec2685ff018b864340344d7204aaf6fe6aff4ed8c
// @stdout: shift cc22e8b74cf1bf3afb5e3e2a13791eee29e18c9c367354df587c0980e359877c
// @stdout: radix c99d146df4eaac698818583c489cb0c442e2aa107b419d51384c72c9cd455e56
// @stdout: parse 9222afd794c3f4bb8c3c9326a4c360718b5439a536d95472d5e804009c115310
// @stdout: number 3d112aa0bfcb4d5acfa40deea98e824837dcb59e36065ca69966153b1eb21d64
// @stdout: int64 dcad92576c8055fb1e8a06e0ae14d617878420eb85aee3dc9db06d1b7fc85f0d
// @stdout: div0 RangeError: Division by zero
// @stdout: rem0 RangeError: Division by zero
// @stdout: negative exponent RangeError
// @stdout: bad text SyntaxError: Cannot convert 12x to a BigInt
// @stdout: fraction RangeError: The number 1.5 cannot be converted to a BigInt because it is not an integer
// @stdout: spot ffffffffffffffffffffffffffffffff -21267647932558653966460912964485513216 -2 -1 -9223372036854775808
// note: every bigint operation over deterministic operands folded into one checksum per family; the node BigInt run is the oracle and the C, danger, Raiser and SAN cells must print the same lines.

let seed: uint32 = 2463534242;
function next(): uint32 {
	seed = seed ^ (seed << 13);
	seed = seed ^ (seed >> 17);
	seed = seed ^ (seed << 5);
	return seed;
}

const FAMILIES = 15;
const sums: bigint[] = [];
for (let i = 0; i < FAMILIES; i++) sums.push(0n);

function mix(family: int32, value: bigint): void {
	sums[family] = BigInt.asUintN(256, sums[family] * 1000003n + value);
}

function mixFlag(family: int32, flag: boolean): void {
	mix(family, flag ? 1n : 0n);
}

function mixText(family: int32, text: string): void {
	let h = 7;
	for (let i = 0; i < text.length; i++) h = (h * 31 + text.charCodeAt(i)) % 1000003;
	mix(family, BigInt(h));
}

function below(limit: uint32): int32 {
	return (next() % limit) as int32;
}

function randomDigits(radix: int32, count: int32): string {
	let text = "";
	for (let i = 0; i < count; i++) {
		const d = below(radix as uint32);
		text += "0123456789abcdef".charAt(d);
	}
	return text;
}

function randomOperand(): bigint {
	const kind = below(4);
	const count = below(80) + 1;
	const negative = (next() & 1) == 1;
	const magnitude = kind == 0 ? BigInt("0x" + randomDigits(16, count)) : BigInt(randomDigits(10, count));
	return negative ? -magnitude : magnitude;
}

const P63 = 1n << 63n;
const P64 = 1n << 64n;
const P127 = 1n << 127n;
const P128 = 1n << 128n;
const operands: bigint[] = [
	0n, 1n, -1n, 2n, -2n, P63, -P63, P64, -P64, P64 - 1n, P63 - 1n, P127, -P127, P128, -P128,
	P128 - 1n, BigInt("1" + "234567890".repeat(33)), -BigInt("9" + "876543210".repeat(33)),
];
while (operands.length < 330) operands.push(randomOperand());

const WIDTHS: int32[] = [1, 8, 31, 32, 63, 64, 65, 127, 128];
const RADICES: int32[] = [2, 8, 10, 16, 36];

function pairs(a: bigint, b: bigint, step: int32): void {
	mix(0, a + b);
	mix(1, a - b);
	mix(2, a * b);
	if (b != 0n) {
		mix(3, a / b);
		mix(4, a % b);
	}
	mixFlag(7, a < b);
	mixFlag(7, a <= b);
	mixFlag(7, a == b);
	mixFlag(7, a != b);
	mixFlag(7, a > b);
	mixFlag(7, a >= b);
	mix(9, a & b);
	mix(9, a | b);
	mix(9, a ^ b);
	if (step < 40) {
		const e = BigInt(step % 6);
		mix(5, a ** e);
	}
	const s = BigInt(below(201));
	mix(10, a << s);
	mix(10, a >> s);
	mix(10, a << -s);
	mix(10, a >> -s);
	const small = below(70);
	mix(10, a << BigInt(small));
	mix(10, a >> BigInt(small));
}

function single(a: bigint, step: int32): void {
	mix(6, -a);
	mix(6, ~a);
	for (const w of WIDTHS) {
		mix(8, BigInt.asIntN(w, a));
		mix(8, BigInt.asUintN(w, a));
	}
	for (const r of RADICES) mixText(11, a.toString(r));
	mixFlag(12, BigInt(a.toString()) == a);
	const abs = a < 0n ? -a : a;
	mixFlag(12, BigInt("0x" + abs.toString(16)) == abs);
	mixFlag(12, BigInt("0b" + abs.toString(2)) == abs);
	mixFlag(12, BigInt("0o" + abs.toString(8)) == abs);
	const d = Number(a);
	mix(13, BigInt(d));
	const frac = d + 0.5;
	mixFlag(13, a < frac);
	mixFlag(13, a > frac);
	mixFlag(13, a <= d);
	mixFlag(13, a >= d);
	mixFlag(13, a < d - 0.5);
	mixFlag(13, a > d - 0.5);
	if (a >= -P63 && a < P63) {
		const i = a as int64;
		mixFlag(14, BigInt(i) == a);
		mix(14, BigInt(i / 3 as int64));
	}
	if (a >= 0n && a < P64) {
		const u = a as uint64;
		mixFlag(14, BigInt(u) == a);
		mix(14, BigInt(u ^ 0x5555 as uint64));
	}
	const x = (next() as number) * 4294967296 + (next() as number);
	mix(14, BigInt(x));
	mix(14, BigInt(-x));
}

for (let i = 0; i < operands.length; i++) {
	single(operands[i], i);
	pairs(operands[i], operands[(i * 7 + 3) % operands.length], i);
	pairs(operands[i], operands[(i + 1) % operands.length], i);
	pairs(operands[i], randomOperand(), i);
}

const names = ["add", "sub", "mul", "div", "rem", "pow", "neg_not", "cmp", "wrap", "bits", "shift", "radix", "parse", "number", "int64"];
for (let i = 0; i < FAMILIES; i++) console.log(`${names[i]} ${sums[i].toString(16)}`);

function failure(label: string, f: () => bigint): void {
	try {
		console.log(`${label} ok ${f().toString(16).length}`);
	} catch (e) {
		console.log(`${label} ${e.name}: ${e.message}`);
	}
}

const zero = operands[0];
const one = operands[1];
failure("div0", () => one / zero);
failure("rem0", () => one % zero);
try {
	console.log(`negative exponent ${(2n ** -one).toString()}`);
} catch (e) {
	console.log(`negative exponent ${e.name}`);
}
failure("bad text", () => BigInt("12x"));
failure("fraction", () => BigInt(1.5));
console.log(`spot ${(P64 * P64 - 1n).toString(16)} ${(-P127 >> 3n).toString()} ${(-5n / 2n).toString()} ${(-5n % 2n).toString()} ${BigInt.asIntN(64, P63).toString()}`);
