let count: int32 = 0;

class C {
	constructor() {
		count += 1;
	}
}

@wasm
export function make(): int32 {
	const c = new C();
	return 1;
}

export function peek(): int32 {
	return count;
}
