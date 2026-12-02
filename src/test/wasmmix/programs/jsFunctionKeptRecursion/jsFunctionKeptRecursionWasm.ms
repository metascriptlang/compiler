import { JsFunction } from "std/ffi";
import { Tick, jsStore, jsAgain } from "./jsFunctionKeptRecursionApi";

let held: Tick | null = null;

@wasm
export function install(): void {
	const h = JsFunction.from((n: int32): void => {
		console.log(`depth ${n}`);
		if (n > 0) jsAgain(n - 1);
	});
	held = h;
	jsStore(h);
}
