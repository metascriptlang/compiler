import { JsFunction } from "std/ffi";

export enum Color { Red, Green, Blue }

export type KPaint = JsFunction<(c: Color, m: Color | null) => Color>;

when (js) {
	export extern function jsKeepPaint(f: KPaint): void from "(globalThis.ke_paint = #)";
	export extern function jsCallEnums(): string
		from "(() => { const g = globalThis; return [g.ke_paint(0, null), g.ke_paint(2, 1)].join(','); })()";
}
