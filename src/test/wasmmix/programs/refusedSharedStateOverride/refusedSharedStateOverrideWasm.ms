let count: int32 = 0;

class A {
	m(): int32 {
		return 0;
	}
}

class B extends A {
	m(): int32 {
		count += 1;
		return count;
	}
}

@wasm
export function run(): int32 {
	const a: A = new B();
	return a.m();
}

export function peek(): int32 {
	return count;
}
