import { JsFunction } from "std/ffi";
import { jsStore } from "./jsFunctionKeptApi";

let owner: JsFunction<(n: int32) => void> | null = null;

class Tally {
	total: int32 = 0;
}

@wasm
export function install(): void {
	const tally = new Tally();
	const h = JsFunction.from((n: int32): void => {
		tally.total += n;
		console.log(`tally ${tally.total}`);
	});
	owner = h;
	jsStore(h);
}

@wasm
export function churn(n: int32): int32 {
	let sum = 0;
	for (let i = 0; i < n; i += 1) {
		const t = new Tally();
		t.total = i;
		sum += t.total;
	}
	return sum;
}
