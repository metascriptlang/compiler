import { JsFunction } from "std/ffi";

export type Tick = JsFunction<(n: int32) => void>;

when (js) {
	export extern function jsRecord(slot: string, f: Tick): void
		from "(((globalThis.keptSlots ??= {})[#] = #), 0)";
	export extern function jsTry(slot: string, n: int32): string
		from "((s, n) => { try { globalThis.keptSlots[s](n); return 'called'; } catch (e) { return e.message; } })(#, #)";
}
