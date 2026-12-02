import { JsFunction } from "std/ffi";
import {
	Item, KVoid, KBool, KInt, KFloat, KText, KMaybeText, KMaybeInt, KMaybeBool, KItem,
	jsLabel, jsKeepVoid, jsKeepBool, jsKeepInt, jsKeepFloat, jsKeepText, jsKeepMaybeText,
	jsKeepMaybeInt, jsKeepMaybeBool, jsKeepItem,
} from "./jsFunctionKeptKindsApi";

let kVoid: KVoid | null = null;
let kBool: KBool | null = null;
let kInt: KInt | null = null;
let kFloat: KFloat | null = null;
let kText: KText | null = null;
let kMaybeText: KMaybeText | null = null;
let kMaybeInt: KMaybeInt | null = null;
let kMaybeBool: KMaybeBool | null = null;
let kItem: KItem | null = null;

@wasm
export function install(): void {
	const v = JsFunction.from((n: int32): void => {
		console.log(`void ${n}`);
	});
	const b = JsFunction.from((x: boolean): boolean => !x);
	const i = JsFunction.from((x: int32): int32 => x + 1);
	const f = JsFunction.from((x: float64): float64 => x * 2);
	const t = JsFunction.from((s: string): string => `<${s}>`);
	const mt = JsFunction.from((s: string | null): string | null => s == null ? null : `${s}!`);
	const mi = JsFunction.from((x: int32 | null): int32 | null => x == null ? null : x * 2);
	const mb = JsFunction.from((x: float64 | null): boolean | null => x == null ? null : x > 1);
	const it = JsFunction.from((o: Item): void => {
		console.log(`item ${jsLabel(o)}`);
	});
	kVoid = v;
	kBool = b;
	kInt = i;
	kFloat = f;
	kText = t;
	kMaybeText = mt;
	kMaybeInt = mi;
	kMaybeBool = mb;
	kItem = it;
	jsKeepVoid(v);
	jsKeepBool(b);
	jsKeepInt(i);
	jsKeepFloat(f);
	jsKeepText(t);
	jsKeepMaybeText(mt);
	jsKeepMaybeInt(mi);
	jsKeepMaybeBool(mb);
	jsKeepItem(it);
}
