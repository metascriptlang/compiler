let hits: int32 = 1;
let count: int32 = 2;

@wasm
export function hit(): int32 {
	hits += 1;
	return hits;
}

export function bump(): int32 {
	count += 1;
	return count;
}

console.log(`count ${count}`);
