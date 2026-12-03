import { JsFunction } from "std/ffi";
import { Tick, jsKeepAll } from "./jsFunctionKeptReuseManyApi";

class Tally {
	total: int32 = 0;
}

let held: Tick | null = null;

function make(): Tick {
	const t = new Tally();
	return JsFunction.from((n: int32): void => {
		t.total += n;
	});
}

@wasm
export function churnOwners(n: int32): void {
	for (let i = 0; i < n; i += 1) {
		held = make();
		const h = held;
		if (h != null) jsKeepAll(h);
	}
}

@wasm
export function dropHeld(): void {
	held = null;
}
