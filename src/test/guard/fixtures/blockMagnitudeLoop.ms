@exportName("guardEntries")
export function entries(values: int32[]): int32 {
	let total: int32 = 0;
	for (const [i, x] of values.entries()) total += x + ((i as int32) & 1);
	return total;
}

@exportName("guardEntriesMinus")
export function entriesMinus(values: int32[]): int32 {
	let total: int32 = 0;
	for (const [i, x] of values.entries()) total += x - ((i as int32) & 3);
	return total;
}

@exportName("guardKeys")
export function keys(values: int32[]): int32 {
	let total: int32 = 0;
	for (const i of values.keys()) total += values[i];
	return total;
}

const values: int32[] = [];
for (let i: int32 = 0; i < 4096; i++) values.push(i % 1000);
console.log(entries(values), entriesMinus(values), keys(values));
