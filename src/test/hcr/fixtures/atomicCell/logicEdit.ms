import { Atomic } from "std/atomic";

let hits = Atomic.create<int32>(0);

export function bump(): int32 {
	return hits.fetchAdd(1 as int32) + 1;
}
export function bumpMany(n: int32): int32 {
	for (let i = 0; i < n; i++) hits.fetchAdd(1 as int32);
	return 0;
}
export function read(): int32 {
	return hits.load();
}
export function version(): string {
	return "v2";
}
