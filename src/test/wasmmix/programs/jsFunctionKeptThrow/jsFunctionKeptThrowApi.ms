import { JsFunction } from "std/ffi";

export type KThrow = JsFunction<(i: int32) => void>;

when (js) {
	export extern function jsBoom(): void from "((() => { throw new Error('outer'); })())";
	export extern function jsKeepThrow(slot: string, f: KThrow): void
		from "(((globalThis.kt ??= {})[#] = #), 0)";
	export extern function jsCatch(slot: string, i: int32): string
		from "((s, i) => { try { globalThis.kt[s](i); return 'none'; } catch (e) { return 'js caught ' + e.message; } })(#, #)";
}
