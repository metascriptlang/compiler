import { Handle } from "std/ffi";

class Gauge {
	n: int32 = 0;
}

struct Point {
	x: int32;
	y: int32;
}

when (js) {
	extern function jsNull(f: ((i: int32) => void) | null): int32 from "((f) => 1)(#)";
	extern function jsMode(f: (ref i: int32) => void): int32 from "((f) => 1)(#)";
	extern function jsMore(f: (g: () => void) => void): int32 from "((f) => 1)(#)";
	extern function jsSpan(f: (s: Span<int32>) => void): int32 from "((f) => 1)(#)";
	extern function jsVec(f: (v: Vec<int32>) => void): int32 from "((f) => 1)(#)";
	extern function jsStruct(f: (p: Point) => void): int32 from "((f) => 1)(#)";
	extern function jsAsync(f: (i: int32) => Promise<void>): int32 from "((f) => 1)(#)";
	extern function jsReturns(f: () => () => void): int32 from "((f) => 1)(#)";
	extern function jsHandle(f: (h: Handle<Gauge>) => void): int32 from "((f) => 1)(#)";
	extern function jsAwaited(f: (i: int32) => void): Promise<int32> from "((f) => Promise.resolve(1))(#)";
}

@wasm
export function nulled(): int32 {
	return jsNull((i: int32): void => {});
}

@wasm
export function moded(): int32 {
	return jsMode((ref i: int32): void => {});
}

@wasm
export function more(): int32 {
	return jsMore((g: () => void): void => {});
}

@wasm
export function spanned(): int32 {
	return jsSpan((s: Span<int32>): void => {});
}

@wasm
export function vecced(): int32 {
	return jsVec((v: Vec<int32>): void => {});
}

@wasm
export function structed(): int32 {
	return jsStruct((p: Point): void => {});
}

@wasm
export function asynced(): int32 {
	return jsAsync(async (i: int32): Promise<void> => {});
}

@wasm
export function returned(): int32 {
	return jsReturns((): (() => void) => (): void => {});
}

@wasm
export async function awaited(): Promise<int32> {
	return await jsAwaited((i: int32): void => {});
}

@wasm
export function handled(): int32 {
	return jsHandle((h: Handle<Gauge>): void => {});
}
