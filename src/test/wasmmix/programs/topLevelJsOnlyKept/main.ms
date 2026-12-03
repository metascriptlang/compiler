// @columns: mixed
// @stdout: total 2
// @stdout: called
// @stdout: total 5
// @stdout: called
// @stdout: 'jsListen' used a function after wasm dropped its last reference to it
import { JsFunction } from "std/ffi";

type Tick = JsFunction<(n: int32) => void>;

when (js) {
	extern function jsListen(f: Tick): void from "(globalThis.onTick = #)";
	extern function jsTick(n: int32): string
		from "((n) => { try { globalThis.onTick(n); return 'called'; } catch (e) { return e.message; } })(#)";
}

let listener: Tick | null = null;

@wasm
export function install(): void {
	let total = 0;
	const h = JsFunction.from((n: int32): void => {
		total += n;
		console.log(`total ${total}`);
	});
	listener = h;
	jsListen(h);
}

@wasm
export function uninstall(): void {
	listener = null;
}

install();
console.log(jsTick(2));
console.log(jsTick(3));
uninstall();
console.log(jsTick(4));
