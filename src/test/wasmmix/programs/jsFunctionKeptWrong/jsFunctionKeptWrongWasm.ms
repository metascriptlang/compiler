import { JsFunction } from "std/ffi";
import { Item, KMisuse, jsKeepMisuse } from "./jsFunctionKeptWrongApi";

let kept: KMisuse | null = null;

@wasm
export function install(): void {
	const f = JsFunction.from((s: string | null, n: int32, i: Item): void => {});
	kept = f;
	jsKeepMisuse(f);
}
