import { JsFunction } from "std/ffi";

export enum Color { Red, Green, Blue }

export type KPaint = JsFunction<(c: Color, m: Color | null) => Color>;

when (js) {
	export extern function jsKeepPaint(f: KPaint): void from "(globalThis.ke_paint = #)";
	export extern function jsBadEnums(): string
		from "(() => { const out = []; for (const args of [[9, null], ['q', null], [1, 7]]) { try { globalThis.ke_paint(...args); out.push('ok'); } catch (e) { out.push(e.name + ': ' + e.message); } } return out.join('\\n'); })()";
}
