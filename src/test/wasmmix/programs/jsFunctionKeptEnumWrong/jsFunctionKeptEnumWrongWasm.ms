import { JsFunction } from "std/ffi";
import { Color, KPaint, jsKeepPaint } from "./jsFunctionKeptEnumWrongApi";

let kPaint: KPaint | null = null;

@wasm
export function install(): void {
	const p = JsFunction.from((c: Color, m: Color | null): Color => m == null ? c : m);
	kPaint = p;
	jsKeepPaint(p);
}
