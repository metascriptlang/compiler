import { JsFunction } from "std/ffi";
import { KThrow, jsBoom, jsKeepThrow } from "./jsFunctionKeptThrowApi";

let own: KThrow | null = null;
let thru: KThrow | null = null;
let guarded: KThrow | null = null;

@wasm
export function install(): void {
	const a = JsFunction.from((i: int32): void => {
		throw new Error(`boom ${i}`);
	});
	const b = JsFunction.from((i: int32): void => {
		jsBoom();
	});
	const c = JsFunction.from((i: int32): void => {
		try {
			jsBoom();
		} catch (e) {
			console.log(`wasm caught ${e.message}`);
		}
	});
	own = a;
	thru = b;
	guarded = c;
	jsKeepThrow("own", a);
	jsKeepThrow("thru", b);
	jsKeepThrow("guarded", c);
}
