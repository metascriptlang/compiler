import { C } from "./refusedSharedStateCrossState";

@wasm
export function make(): int32 {
	const c = new C();
	return 1;
}
