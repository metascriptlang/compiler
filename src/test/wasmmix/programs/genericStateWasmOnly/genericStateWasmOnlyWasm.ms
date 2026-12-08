let count: int32 = 0;

function g<T>(x: T): int32 {
	count += 1;
	return count;
}

class G<T> {
	v: int32;
	constructor() {
		count += 10;
		this.v = count;
	}
	m(): int32 {
		count += 100;
		return count;
	}
}

@wasm
export function make(): int32 {
	const a = g<int32>(1);
	const b = g<string>("a");
	const k = new G<int32>();
	return a + b + k.v + k.m();
}
