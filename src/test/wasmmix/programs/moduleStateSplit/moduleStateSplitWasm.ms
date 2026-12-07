let hits: int32 = 1;

@wasm
export function hit(): int32 {
	hits += 1;
	return hits;
}
