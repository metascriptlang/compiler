let count: int32 = 0;

class G<T> {
	v: int32;
	constructor() {
		count += 1;
		this.v = count;
	}
}

@wasm
export function make(): int32 {
	const g = new G<int32>();
	return g.v;
}

export function peek(): int32 {
	return count;
}
