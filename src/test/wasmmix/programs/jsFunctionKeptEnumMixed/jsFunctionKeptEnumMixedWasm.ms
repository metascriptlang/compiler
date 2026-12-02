import { JsFunction } from "std/ffi";
import { Color, KPaint, KPlain, jsKeepPaint, jsKeepPlain } from "./jsFunctionKeptEnumMixedApi";

let kPaint: KPaint | null = null;
let kPlain: KPlain | null = null;

@wasm
export function install(): void {
	const p = JsFunction.from((c: Color): Color => c);
	const q = JsFunction.from((n: int32): int32 => n + 1);
	kPaint = p;
	kPlain = q;
	jsKeepPaint(p);
	jsKeepPlain(q);
}
