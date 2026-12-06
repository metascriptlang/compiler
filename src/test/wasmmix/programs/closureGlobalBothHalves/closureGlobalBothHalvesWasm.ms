import { factor } from "./closureGlobalBothHalvesHelper";

const scale = (n: int32): int32 => n * factor();

@wasm
export function tripled(n: int32): int32 {
	return scale(n);
}

