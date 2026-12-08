let count: int32 = 0;

class A {
	static bump(): int32 {
		count += 1;
		return count;
	}
}

export class B extends A {}

@wasm
export function make(): int32 {
	return A.bump();
}
