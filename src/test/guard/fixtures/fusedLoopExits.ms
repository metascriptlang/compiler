@exportName("guardTakeChain")
export function takeChain(values: int32[]): int32 {
	let total: int32 = 0;
	for (const x of values.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0).take(1000)) total += x;
	return total;
}

@exportName("guardBreakChain")
export function breakChain(values: int32[]): int32 {
	let total: int32 = 0;
	for (const x of values.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0)) {
		if (x > 100) break;
		total += x;
	}
	return total;
}

@exportName("guardSmallBodyTakeChain")
export function smallBodyTakeChain(values: int32[]): int32 {
	let acc: int32 = 1;
	for (const x of values.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0).take(1000)) {
		acc = ((acc ^ (x + 0)) + 3) & 1048575;
		acc = ((acc ^ (x + 1)) + 5) & 1048575;
		acc = ((acc ^ (x + 2)) + 7) & 1048575;
	}
	return acc;
}

@exportName("guardLargeBodyTakeChain")
export function largeBodyTakeChain(values: int32[]): int32 {
	let acc: int32 = 1;
	for (const x of values.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0).take(1000)) {
		acc = ((acc ^ (x + 0)) + 3) & 1048575;
		acc = ((acc ^ (x + 1)) + 5) & 1048575;
		acc = ((acc ^ (x + 2)) + 7) & 1048575;
		acc = ((acc ^ (x + 3)) + 9) & 1048575;
		acc = ((acc ^ (x + 4)) + 11) & 1048575;
		acc = ((acc ^ (x + 5)) + 13) & 1048575;
		acc = ((acc ^ (x + 6)) + 15) & 1048575;
		acc = ((acc ^ (x + 7)) + 17) & 1048575;
		acc = ((acc ^ (x + 8)) + 19) & 1048575;
		acc = ((acc ^ (x + 9)) + 21) & 1048575;
		acc = ((acc ^ (x + 10)) + 23) & 1048575;
		acc = ((acc ^ (x + 11)) + 25) & 1048575;
	}
	return acc;
}

@exportName("guardFilterChain")
export function filterChain(values: int32[]): int32 {
	let total: int32 = 0;
	for (const x of values.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0)) total += x;
	return total;
}

@exportName("guardWhileLoop")
export function whileLoop(values: int32[]): int32 {
	let total: int32 = 0;
	let i: int32 = 0;
	while (i < values.length) {
		if (values[i] > 100) break;
		total += values[i];
		i += 1;
	}
	return total;
}

@exportName("guardPlainForOf")
export function plainForOf(values: int32[]): int32 {
	let total: int32 = 0;
	for (const v of values) total += v;
	return total;
}

const data: int32[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
console.log(takeChain(data), breakChain(data), smallBodyTakeChain(data), largeBodyTakeChain(data), filterChain(data), whileLoop(data), plainForOf(data));
