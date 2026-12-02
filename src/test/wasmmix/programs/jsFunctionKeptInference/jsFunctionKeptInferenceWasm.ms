import { JsFunction } from "std/ffi";
import { Tick, jsRecord, jsNow } from "./jsFunctionKeptInferenceApi";

class Slot {
	f: Tick = JsFunction.from((n) => {
		console.log(`field ${n}`);
	});
}

const slot = new Slot();
const annotated: Tick = JsFunction.from((n) => {
	console.log(`annotated ${n}`);
});

@wasm
export function install(): void {
	jsRecord("a", annotated);
	jsRecord("f", slot.f);
	jsNow(JsFunction.from((n) => {
		console.log(`direct ${n}`);
	}));
}
