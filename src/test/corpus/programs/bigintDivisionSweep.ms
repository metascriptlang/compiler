// @stdout: failures 0
// note: truncating division and remainder of random signed operands whose divisors sit below, at and above 57 64-bit digits, where the C kernel leaves schoolbook division; every quotient and remainder is checked by q * b + r == a and |r| < |b|, and the checksum lines must be the same on every backend, node's BigInt being the oracle.

const mask = 0xFFFFFFFFFFFFFFFFn;
let state = 0x9e3779b97f4a7c15n;

function next(): bigint {
	state = state ^ ((state << 13n) & mask);
	state = state ^ (state >> 7n);
	state = state ^ ((state << 17n) & mask);
	return state;
}

function word(): string {
	const kind = next() >> 61n;
	if (kind == 0n) return "0000000000000000";
	if (kind == 1n) return "ffffffffffffffff";
	return next().toString(16).padStart(16, "0");
}

function random(bits: number): bigint {
	const words = Math.ceil(bits / 64);
	const parts: string[] = [];
	for (let i = 0; i < words; i++) parts.push(word());
	const value = BigInt("0x" + parts.join("")) >> BigInt(words * 64 - bits);
	return value | (1n << BigInt(bits - 1));
}

let failures = 0;

function sweep(divisorBits: number, rounds: number): void {
	let h = 0xcbf29ce484222325n;
	let cases = 0;
	for (let round = 0; round < rounds; round++) {
		for (const extra of [
			0,
			1,
			64,
			divisorBits - 7,
			divisorBits,
			2 * divisorBits + 13,
			5 * divisorBits,
		]) {
			let a = random(divisorBits + extra);
			let b = random(divisorBits);
			if ((next() & 1n) == 1n) a = -a;
			if ((next() & 2n) == 2n) b = -b;
			const q = a / b;
			const r = a % b;
			const rSize = r < 0n ? -r : r;
			const bSize = b < 0n ? -b : b;
			if (
				q * b + r != a || rSize >= bSize || (r != 0n && r < 0n != a < 0n)
			) failures += 1;
			h = ((h ^ BigInt.asUintN(64, q)) * 1099511628211n) & mask;
			h = ((h ^ BigInt.asUintN(64, r)) * 1099511628211n) & mask;
			h =
				((h ^ BigInt.asUintN(64, q >> BigInt(Math.floor(extra / 2)))) *
					1099511628211n) &
				mask;
			cases += 1;
		}
	}
	console.log(`${divisorBits} ${cases} ${h.toString(16)}`);
}

sweep(3584, 6);
sweep(3648, 10);
sweep(3712, 10);
sweep(7400, 4);
sweep(14848, 1);
console.log(`failures ${failures}`);
