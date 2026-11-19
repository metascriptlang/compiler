@threadLocal export let hits: int64;
export function bump(): int32 {
	hits += 1;
	return hits as int32;
}
export function set(n: int32): void {
	hits = n as int64;
}
export function version(): string {
	return "v3";
}
