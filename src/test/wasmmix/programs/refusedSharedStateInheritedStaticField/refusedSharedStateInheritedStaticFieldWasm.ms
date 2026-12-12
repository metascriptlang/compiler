class A {
	static n: int32 = 0;
}

export class B extends A {}

@wasm
export function make(): int32 {
	A.n += 1;
	return A.n;
}
