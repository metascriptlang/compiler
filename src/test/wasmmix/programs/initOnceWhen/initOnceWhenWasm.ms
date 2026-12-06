when (js) {
	const banner: string = "js";
}
const twice = (n: int32): int32 => n * 2;

@wasm
export function f(n: int32): int32 {
	return twice(n);
}
