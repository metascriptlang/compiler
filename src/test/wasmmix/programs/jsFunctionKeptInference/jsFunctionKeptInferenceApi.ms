import { JsFunction } from "std/ffi";

export type Tick = JsFunction<(n: int32) => void>;

when (js) {
	export extern function jsRecord(slot: string, f: Tick): void
		from "(((globalThis.keptSlots ??= {})[#] = #), 0)";
	export extern function jsFire(slot: string, n: int32): void
		from "(globalThis.keptSlots[#](#))";
	export extern function jsNow(f: Tick): void from "((f) => f(7))(#)";
}
