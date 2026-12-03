import { JsFunction } from "std/ffi";

type Tick = JsFunction<(n: int32) => void>;

when (js) {
	extern class Holder {
		fn: Tick;
	}
	extern function jsNull(f: Tick | null): int32 from "((f) => 1)(#)";
	extern function jsReturns(): Tick from "(() => {})";
	extern function jsLentIn(f: (g: Tick) => void): int32 from "((f) => 1)(#)";
	extern function jsKeptIn(f: JsFunction<(g: Tick) => void>): int32 from "((f) => 1)(#)";
	extern function jsAsyncKept(f: JsFunction<(i: int32) => Promise<void>>): int32 from "((f) => 1)(#)";
	extern function jsHolder(): Holder from "({})";
}

const owner: Tick = JsFunction.from((n: int32): void => {});

@wasm
export function nulled(): int32 {
	return jsNull(owner);
}

@wasm
export function returned(): int32 {
	jsReturns();
	return 1;
}

@wasm
export function inLent(): int32 {
	return jsLentIn((g: Tick): void => {});
}

@wasm
export function inKept(): int32 {
	return jsKeptIn(JsFunction.from((g: Tick): void => {}));
}

@wasm
export function asynced(): int32 {
	return jsAsyncKept(JsFunction.from(async (i: int32): Promise<void> => {}));
}

@wasm
export function written(): int32 {
	const h = jsHolder();
	h.fn = owner;
	return 1;
}

@wasm
export function read(): int32 {
	const h = jsHolder();
	const f = h.fn;
	return 1;
}

@wasm
export function taking(f: Tick): int32 {
	return 1;
}

@wasm
export function giving(): Tick {
	return owner;
}
