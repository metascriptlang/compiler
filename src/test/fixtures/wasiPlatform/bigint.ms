function digits(n: int32): string {
	let s = "9";
	for (let i = 1; i < n; i++) s += String((i * 7 + 3) % 10);
	return s;
}

function digestOf(text: string, seed: number): number {
	let h = seed;
	for (let i = 0; i < text.length; i++) h = (h * 31 + text.charCodeAt(i)) % 1000003;
	return h;
}

function wide(v: int64): int64 { return v; }

function caught(f: () => bigint): string {
	try {
		return `${f()}`;
	} catch (e) {
		return e.message;
	}
}

let h: number = 7;
for (const n of [19, 20, 40, 200]) {
	const b = BigInt(digits(n));
	for (const x of [b, -b]) {
		for (const radix of [7, 10, 16, 36]) h = digestOf(x.toString(radix as int32), h);
	}
	h = digestOf(`${BigInt("0x" + b.toString(16))} ${digits(n) as bigint}`, h);
}
console.log(`${BigInt(digits(20))} ${BigInt(digits(40)).toString(16)} ${h}`);
console.log(`${BigInt(wide(4294967296))} ${BigInt(wide(-2147483649))} ${BigInt(wide(-9223372036854775807) - 1)} ${BigInt(1e21)} ${((1n << 70n) + 5n) as uint64}`);
const count = BigInt(digits(1)) * 477218589n;
console.log(`${caught((): bigint => 1n << count)} ${caught((): bigint => BigInt.asUintN(4294967299, -1n))}`);
