import { JsFunction } from "std/ffi";

export enum Color { Red, Green, Blue }

export type KPaint = JsFunction<(c: Color) => Color>;
export type KPlain = JsFunction<(n: int32) => int32>;

when (js) {
	export extern function jsKeepPaint(f: KPaint): void from "(globalThis.ke_paint = #)";
	export extern function jsKeepPlain(f: KPlain): void from "(globalThis.ke_plain = #)";
	export extern function jsCallBoth(): string
		from "(() => { const g = globalThis; return [g.ke_paint(2), g.ke_plain(5)].join(','); })()";
}
