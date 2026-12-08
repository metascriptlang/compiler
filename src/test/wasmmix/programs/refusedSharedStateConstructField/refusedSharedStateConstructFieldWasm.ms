let count: int32 = 0;

function tick(): int32 {
	count += 1;
	return count;
}

class Base {
	n: int32 = 0;
}

class C extends Base {
	v: int32 = tick();
}

@wasm
export function make(): int32 {
	const c = new C();
	return c.n + 1;
}

export function peek(): int32 {
	return count;
}
