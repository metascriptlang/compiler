// @stdout: failures 0
// note: printing and parsing of random signed values whose sizes sit below, at and above 43 64-bit digits, where the C kernel starts printing by halves, and of decimal strings below, at and above 300 chunks of 19 characters, where it starts parsing by pairs; every value must come back from its own text, powers of ten must print digit for digit, and the checksum lines must be the same on every backend, node's BigInt being the oracle.

const mask = 0xFFFFFFFFFFFFFFFFn;
let state = 0x9e3779b97f4a7c15n;

function next(): bigint {
	state = state ^ ((state << 13n) & mask);
	state = state ^ (state >> 7n);
	state = state ^ ((state << 17n) & mask);
	return state;
}

function word(runs: boolean): string {
	const kind = runs ? next() >> 61n : 7n;
	if (kind < 3n) return "0000000000000000";
	if (kind < 5n) return "ffffffffffffffff";
	return next().toString(16).padStart(16, "0");
}

function random(bits: number, runs: boolean): bigint {
	const words = Math.ceil(bits / 64);
	const parts: string[] = [];
	for (let i = 0; i < words; i++) parts.push(word(runs));
	const value = BigInt("0x" + parts.join("")) >> BigInt(words * 64 - bits);
	return value | (1n << BigInt(bits - 1));
}

function hashed(text: string, seed: number): number {
	let h = seed;
	for (let i = 0; i < text.length; i++) {
		h = (h * 31 + text.charCodeAt(i)) % 1000000007;
	}
	return h;
}

let failures = 0;

function sweep(bits: number, rounds: number): void {
	let h: number = 7;
	let cases = 0;
	for (let round = 0; round < rounds; round++) {
		const size = random(bits, round % 2 == 1);
		const value = round % 3 == 2 ? -size : size;
		for (const radix of [2, 7, 8, 10, 16, 36]) {
			h = hashed(value.toString(radix), h);
		}
		if (BigInt(value.toString()) != value) failures += 1;
		if (BigInt("0b" + size.toString(2)) != size) failures += 1;
		if (BigInt("0o" + size.toString(8)) != size) failures += 1;
		if (BigInt("0x" + size.toString(16)) != size) failures += 1;
		cases += 1;
	}
	console.log(`${bits} ${cases} ${h}`);
}

function powerOfTen(count: int32): void {
	const nines = "9".repeat(count);
	const one = "1" + "0".repeat(count);
	const next = "1" + "0".repeat(count - 1) + "1";
	const power = 10n ** BigInt(count);
	if (BigInt(nines) != power - 1n) failures += 1;
	if (BigInt(one) != power) failures += 1;
	if (BigInt("-" + next) != -power - 1n) failures += 1;
	if ((power - 1n).toString() != nines) failures += 1;
	if (power.toString() != one) failures += 1;
	if ((power + 1n).toString() != next) failures += 1;
	if ((-power).toString() != "-" + one) failures += 1;
	const low = hashed(power.toString(36), 7);
	const high = hashed((power - 1n).toString(7), 7);
	console.log(`10^${count} ${low} ${high}`);
}

sweep(2688, 6);
sweep(2752, 6);
sweep(2753, 6);
sweep(2816, 6);
sweep(18868, 2);
sweep(18880, 2);
sweep(19200, 2);
for (const count of [19, 38, 304, 608, 1216, 2432, 5682, 5700]) {
	powerOfTen(count);
}
console.log(`failures ${failures}`);
