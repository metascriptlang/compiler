import { Key } from "./jsObjectKeyedApi";

const tags = new Map<Key, int32>();

@wasm
export function tag(k: Key, n: int32): void {
	tags.set(k, n);
}

@wasm
export function tagOf(k: Key): int32 {
	return tags.get(k) ?? -1;
}

@wasm
export function untag(k: Key): boolean {
	return tags.delete(k);
}

@wasm
export function same(a: Key, b: Key | null): boolean {
	return a == b;
}
