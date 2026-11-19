@threadLocal export let hits: int32;
export function bump(): int32 {
	hits += 1;
	return hits;
}
export function set(n: int32): void {
	hits = n;
}
export function version(): string {
	return "v2";
}
