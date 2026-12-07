function seed(): int32 {
	return 40;
}

let base = seed();
const add = (n: int32): int32 => base + n;

@wasm
export function f(): int32 {
	return add(2);
}

export function jsAdd(): int32 {
	return add(1);
}
