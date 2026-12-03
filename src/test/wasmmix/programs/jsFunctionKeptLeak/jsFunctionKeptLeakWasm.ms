import { JsFunction } from "std/ffi";
import { Tick, jsStore } from "./jsFunctionKeptLeakApi";

class Tally {
	total: int32 = 0;
}

let held: Tick | null = null;

@wasm
export function keep(): void {
	const t = new Tally();
	held = JsFunction.from((n: int32): void => {
		t.total += n;
		console.log(`total ${t.total}`);
	});
	const h = held;
	if (h != null) jsStore(h);
}
