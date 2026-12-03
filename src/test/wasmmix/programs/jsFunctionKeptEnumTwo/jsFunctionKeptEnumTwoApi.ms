import { JsFunction } from "std/ffi";

export enum Color { Red, Green, Blue }
export enum Wide { Low = -1, High = 300 }

export type KPaint = JsFunction<(c: Color, m: Color | null) => Color>;
export type KWide = JsFunction<(w: Wide) => Wide | null>;

when (js) {
	export extern function jsKeepPaint(f: KPaint): void from "(globalThis.ke_paint = #)";
	export extern function jsKeepWide(f: KWide): void from "(globalThis.ke_wide = #)";
	export extern function jsCallEnums(): string
		from "(() => { const g = globalThis; return [g.ke_paint(0, null), g.ke_paint(2, 1), g.ke_wide(-1), g.ke_wide(300)].map(String).join(','); })()";
}
