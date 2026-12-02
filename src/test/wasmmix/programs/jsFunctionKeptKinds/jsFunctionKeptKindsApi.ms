import { JsFunction } from "std/ffi";


export type KVoid = JsFunction<(n: int32) => void>;
export type KBool = JsFunction<(b: boolean) => boolean>;
export type KInt = JsFunction<(i: int32) => int32>;
export type KFloat = JsFunction<(x: float64) => float64>;
export type KText = JsFunction<(s: string) => string>;
export type KMaybeText = JsFunction<(s: string | null) => string | null>;
export type KMaybeInt = JsFunction<(x: int32 | null) => int32 | null>;
export type KMaybeBool = JsFunction<(x: float64 | null) => boolean | null>;
export type KItem = JsFunction<(it: Item) => void>;

when (js) {
	export extern class Item {}
	export extern function jsItem(label: string): Item from "({ label: # })";
	export extern function jsLabel(it: Item): string from "(#).label";
	export extern function jsKeepVoid(f: KVoid): void from "(globalThis.kk_void = #)";
	export extern function jsKeepBool(f: KBool): void from "(globalThis.kk_bool = #)";
	export extern function jsKeepInt(f: KInt): void from "(globalThis.kk_int = #)";
	export extern function jsKeepFloat(f: KFloat): void from "(globalThis.kk_float = #)";
	export extern function jsKeepText(f: KText): void from "(globalThis.kk_text = #)";
	export extern function jsKeepMaybeText(f: KMaybeText): void from "(globalThis.kk_mtext = #)";
	export extern function jsKeepMaybeInt(f: KMaybeInt): void from "(globalThis.kk_mint = #)";
	export extern function jsKeepMaybeBool(f: KMaybeBool): void from "(globalThis.kk_mbool = #)";
	export extern function jsKeepItem(f: KItem): void from "(globalThis.kk_item = #)";
	export extern function jsCallAll(): string
		from "(() => { const g = globalThis; return [String(g.kk_void(3)), g.kk_bool(true) + '/' + g.kk_bool(false), g.kk_int(41), g.kk_float(1.5), g.kk_text('ab'), g.kk_mtext(null) + '/' + g.kk_mtext('x'), g.kk_mint(null) + '/' + g.kk_mint(7), g.kk_mbool(null) + '/' + g.kk_mbool(2.5) + '/' + g.kk_mbool(0), String(g.kk_item({ label: 'obj' }))].join(' | '); })()";
}
