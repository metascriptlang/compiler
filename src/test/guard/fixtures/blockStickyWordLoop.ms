@exportName("guardMapMul")
export function mapMul(values: int32[]): int32[] {
	return values.values().map((x) => x * 2).toArray();
}

@exportName("guardMapSub")
export function mapSub(values: int32[]): int32[] {
	return values.values().map((x) => x - 7).toArray();
}

@exportName("guardMapInt16")
export function mapInt16(values: int16[]): int16[] {
	return values.values().map((x) => x + 300).toArray();
}

const values: int32[] = [];
for (let i: int32 = 0; i < 4096; i++) values.push(i % 1000);
const small: int16[] = [];
for (let i: int16 = 0; i < 4096; i++) small.push(i % 100);
console.log(mapMul(values).length, mapSub(values).length, mapInt16(small).length);
