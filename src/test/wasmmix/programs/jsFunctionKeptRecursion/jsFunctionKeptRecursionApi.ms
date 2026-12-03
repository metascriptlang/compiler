import { JsFunction } from "std/ffi";

export type Tick = JsFunction<(n: int32) => void>;

when (js) {
	export extern function jsStore(f: Tick): void from "(globalThis.keptStored = #)";
	export extern function jsAgain(n: int32): void from "(globalThis.keptStored(#))";
	export extern function jsFire(n: int32): void from "(globalThis.keptStored(#))";
}
