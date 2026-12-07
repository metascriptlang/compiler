let base = 40;
let add = (n: int32): int32 => base + n;

@wasm
export function f(): int32 {
	return add(2);
}

export function peek(): int32 {
	return base;
}
