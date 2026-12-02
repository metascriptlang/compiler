import { JsFunction } from "std/ffi";
import { Color, Wide, KPaint, KWide, jsKeepPaint, jsKeepWide } from "./jsFunctionKeptEnumTwoApi";

let kPaint: KPaint | null = null;
let kWide: KWide | null = null;

@wasm
export function install(): void {
	const p = JsFunction.from((c: Color, m: Color | null): Color => m == null ? c : m);
	const w = JsFunction.from((x: Wide): Wide | null => x == Wide.Low ? Wide.High : null);
	kPaint = p;
	kWide = w;
	jsKeepPaint(p);
	jsKeepWide(w);
}
