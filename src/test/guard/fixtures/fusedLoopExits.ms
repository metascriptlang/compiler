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
console.log(takeChain(data), breakChain(data), filterChain(data), whileLoop(data), plainForOf(data));
