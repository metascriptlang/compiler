// @columns: js, mixed
// @stdout: 3
when (js) {
	import { Options } from "./jsOnlyStubUnnamedTypes";
	extern function jsWalk(o: Options, f: (i: int32) => void): void from "((o, f) => f(o.depth))(#, #)";
}

@wasm
export function add(x: int32, y: int32): int32 {
	return x + y;
}

console.log(`${add(1, 2)}`);
