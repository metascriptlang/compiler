import { factor } from "./droppedGlobalTeardownHelper";

class Key {
	label: string = "key";
}

const KEY = new Key();

export function isKey(k: Key | null): boolean {
	return k === KEY;
}

export function keyLabel(): string {
	return KEY.label;
}

@wasm
export function twice(n: int32): int32 {
	return n * factor();
}
