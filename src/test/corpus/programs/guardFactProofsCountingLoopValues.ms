// @stdout: 4 4 0 0 1 1028 197121 5
// note: a counting loop's own step and the difference of its bound and its counter carry no check and give the values a checked one gives.

function rev64(width: int64): int64 {
	let sum: int64 = 0;
	for (let i: int64 = 0; i < width; i++) {
		sum = sum ^ (width - 1 - i);
	}
	return sum;
}

function rev32(width: int32): int32 {
	let sum: int32 = 0;
	for (let i: int32 = 0; i < width; i++) {
		sum = sum ^ (width - 1 - i);
	}
	return sum;
}

function load(s: Readonly<Span<uint8>>, width: int64, big: boolean): int64 {
	let v: int64 = 0;
	for (let i: int64 = 0; i < width; i++) {
		const b = big ? s[width - 1 - i] : s[i];
		v = v | ((b as int64) << (i << 3));
	}
	return v;
}

function main(): void {
	const a: uint8[] = [1, 2, 3, 4];
	console.log(rev64(5), rev32(5), rev64(0), rev32(-3), rev64(2), load(a, 2, true) + load(a, 1, false) * 2 + 768, load(a, 3, false), rev32(3) + rev64(4) + 2);
}

main();
