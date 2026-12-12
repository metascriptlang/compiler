let count: int32 = 0;

class A {
	bump(): int32 {
		count += 1;
		return count;
	}
}

export function each(f: (a: A) => void): void {
	f(new A());
}

@wasm
export function make(): int32 {
	return new A().bump();
}
