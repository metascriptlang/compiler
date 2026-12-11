let count: int32 = 0;

class A {
	constructor() {
		count += 1;
	}
}

export class B extends A {}

@wasm
export function make(): int32 {
	new B();
	return count;
}
