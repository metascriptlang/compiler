// @columns: js, mixed
// @stdout: 3
// @stdout: each 0
// @stdout: each 1
// @stdout: loaded hi k
// @stdout: init 5
// @stdout: helper 0
// @stdout: helper 1
import { helperEach } from "./jsOnlyStubClosureHelper";

when (js) {
	extern function jsEach(n: int32, f: (i: int32) => void): void
		from "((n, f) => { for (let i = 0; i < n; i++) f(i); })(#, #)";
	extern function jsLoad(k: string): Promise<string> from "Promise.resolve('hi ' + #)";
	extern function jsFill(n: int32, f: (i: int32) => int32): int32
		from "((n, f) => f(n))(#, #)";
}

function show(): void {
	jsEach(2, (i: int32): void => {
		console.log(`each ${i}`);
	});
}

async function showLoaded(): Promise<void> {
	console.log(`loaded ${await jsLoad("k")}`);
}

const filled = jsFill(5, (n: int32): int32 => n);

@wasm
export function add(x: int32, y: int32): int32 {
	return x + y;
}

console.log(`${add(1, 2)}`);
show();
await showLoaded();
console.log(`init ${filled}`);
helperEach();
