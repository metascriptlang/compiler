import { JsFunction } from "std/ffi";

class Tally {
	total: int32 = 0;
}

@wasm
export function unpassed(n: int32): int32 {
	const t = new Tally();
	const h = JsFunction.from((k: int32): void => {
		t.total += k;
	});
	t.total = n;
	return t.total;
}

@wasm
export function dropped(n: int32): int32 {
	let h: JsFunction<(k: int32) => int32> | null = JsFunction.from((k: int32): int32 => k + n);
	h = null;
	return n;
}
