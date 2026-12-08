// @stdout: partial swap cases=71 thrown=71 unchanged=71
// note: swap16, swap32 and swap64 on a length that is not a multiple of the width throw Node's RangeError and leave every byte as it was.

function patterned(length: int32): Buffer {
	const value = Buffer.alloc(length);
	for (let i: int32 = 0; i < length; i++) value[i] = ((i * 73 + 11) & 255) as uint8;
	return value;
}

let cases: int32 = 0;
let thrown: int32 = 0;
let unchanged: int32 = 0;
for (const width of [2, 4, 8]) {
	for (let length: int32 = 1; length <= 33; length++) {
		if (length % width == 0) continue;
		const value = patterned(length);
		try {
			if (width == 2) value.swap16();
			else if (width == 4) value.swap32();
			else value.swap64();
		} catch (error) {
			if (error instanceof RangeError && (error as Error).message == `Buffer size must be a multiple of ${width * 8}-bits`) thrown += 1;
		}
		let same = true;
		for (let i: int32 = 0; i < length; i++) {
			if (value[i] != ((i * 73 + 11) & 255)) same = false;
		}
		if (same) unchanged += 1;
		cases += 1;
	}
}
console.log(`partial swap cases=${cases} thrown=${thrown} unchanged=${unchanged}`);
