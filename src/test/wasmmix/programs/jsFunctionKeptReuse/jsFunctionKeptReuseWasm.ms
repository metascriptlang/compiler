import { JsFunction } from "std/ffi";
import { Tick, jsRecord } from "./jsFunctionKeptReuseApi";

class Tally {
	id: int32 = 0;
}

function make(id: int32): Tick {
	const t = new Tally();
	t.id = id;
	return JsFunction.from((n: int32): void => {
		console.log(`tally ${t.id} got ${n}`);
	});
}

let held: Tick | null = null;

@wasm
export function replaceOwner(slot: string, id: int32): void {
	held = make(id);
	const h = held;
	if (h != null) jsRecord(slot, h);
}

@wasm
export function dropOwner(): void {
	held = null;
}
