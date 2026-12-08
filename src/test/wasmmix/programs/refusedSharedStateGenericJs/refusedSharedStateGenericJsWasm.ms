let count: int32 = 0;
export function g<T>(x: T): int32 { count += 1; return count; }

@wasm
export function make(): int32 {
	count += 1;
	return count;
}
