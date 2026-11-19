when (js) {
	extern function jsTick(): int32
		from "(globalThis.jsTicks = (globalThis.jsTicks ?? 0) + 1)";
	extern function jsHalf(n: int32): int32 from "(# / 2)";
	extern function jsMaybe(n: int32): int32 | null
		from "((n) => n > 1 ? 'two' : n == 1 ? null : undefined)(#)";
	extern function jsLabel(n: int32): string from "((n) => n > 1 ? n : 'one')(#)";
}

@wasm
export function half(n: int32): int32 {
	return jsHalf(n);
}

@wasm
export function bump(xs: Span<int32>): int32 {
	xs[0] = xs[0] + 1;
	return jsTick();
}

@wasm
export function add(ref sum: int32, n: int32): int32 {
	sum += n;
	return jsTick();
}

@wasm
export function tick(): int32 {
	return jsTick();
}

@wasm
export function labelled(n: int32): string {
	return jsLabel(n);
}

@wasm
export function maybe(n: int32): int32 {
	return jsMaybe(n) ?? -1;
}
