import { JsFunction } from "std/ffi";

export type Tick = JsFunction<(n: int32) => void>;

when (js) {
	export extern function jsRecord(slot: string, f: Tick): void
		from "(((globalThis.keptSlots ??= {})[#] = #), 0)";
	export extern function jsRecordToo(slot: string, f: Tick): void
		from "(((globalThis.keptSlots ??= {})[#] = #), 0)";
	export extern function jsSame(a: string, b: string): boolean
		from "(globalThis.keptSlots[#] === globalThis.keptSlots[#])";
	export extern function jsFire(slot: string, n: int32): void
		from "(globalThis.keptSlots[#](#))";
	export extern function jsListen(f: Tick): void
		from "((globalThis.keptListeners ??= []).push(#), 0)";
	export extern function jsUnlisten(f: Tick): void
		from "((f) => { const l = globalThis.keptListeners; const at = l.indexOf(f); if (at >= 0) l.splice(at, 1); })(#)";
	export extern function jsEmit(n: int32): void
		from "((n) => { for (const f of globalThis.keptListeners) f(n); })(#)";
	export extern function jsListening(): int32 from "(globalThis.keptListeners.length)";
}
