// @columns: js, mixed
// @stdout: 3
// @stdout: each 0
// @stdout: each 1
when (js) {
	extern function jsEach(n: int32, f: (i: int32) => void): void from "((n, f) => { for (let i = 0; i < n; i++) f(i); })(#, #)";
}

@wasm
export function add(x: int32, y: int32): int32 {
	return x + y;
}

console.log(`${add(1, 2)}`);
jsEach(2, (i: int32): void => {
	console.log(`each ${i}`);
});
