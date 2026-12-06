function seed(): int32 {
	return 40;
}

let base = seed();
export const add = (n: int32): int32 => base + n;

@wasm
export function f(): int32 {
	return add(2);
}
