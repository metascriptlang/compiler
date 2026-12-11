let count: int32 = 0;

class A<T> {
	bump(): int32 {
		count += 1;
		return count;
	}
}

export class B extends A<int32> {}

@wasm
export function make(): int32 {
	return new B().bump();
}
