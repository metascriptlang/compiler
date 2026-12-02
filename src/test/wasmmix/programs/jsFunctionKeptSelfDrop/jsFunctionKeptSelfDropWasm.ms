import { JsFunction } from "std/ffi";
import { Tick, jsRecord } from "./jsFunctionKeptSelfDropApi";

class Tally {
	id: int32 = 0;
	total: int32 = 0;
}

function onDestroy(this t: Tally): void {
	console.log(`tally ${t.id} released`);
}

let current: Tick | null = null;

function make(id: int32): Tick {
	const t = new Tally();
	t.id = id;
	return JsFunction.from((n: int32): void => {
		console.log("in call");
		current = null;
		t.total += n;
		console.log(`after clear ${t.total}`);
	});
}

function share(slot: string, h: Tick | null): void {
	if (h != null) jsRecord(slot, h);
}

@wasm
export function install(): void {
	current = make(1);
	share("self", current);
}
