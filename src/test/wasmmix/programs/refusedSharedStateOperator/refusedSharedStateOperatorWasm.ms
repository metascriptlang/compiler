let count: int32 = 0;

struct V { x: int32; }

function `+`(a: V, b: V): V {
	count += 1;
	return { x: a.x + b.x };
}

@wasm
export function sum(): int32 {
	const a: V = { x: 1 };
	const b: V = { x: 2 };
	return (a + b).x;
}

export function peek(): int32 {
	return count;
}
