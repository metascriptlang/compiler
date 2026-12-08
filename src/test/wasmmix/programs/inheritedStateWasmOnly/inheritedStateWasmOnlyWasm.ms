let count: int32 = 0;

class A {
	bump(): int32 {
		count += 1;
		return count;
	}
}

export class B extends A {
	bump(): int32 {
		return 0;
	}
}

export class C {
	v: int32 = 7;
}

export function mkC(): C {
	return new C();
}

@wasm
export function make(): int32 {
	return new A().bump();
}
