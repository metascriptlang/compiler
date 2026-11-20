export enum Color { Red, Green, Blue }
export enum Wide { Low = -1, High = 300 }

when (js) {
	extern function jsShade(c: Color): int32 from "(# * 10)";
	extern function jsNext(c: Color): Color from "((# + 1) % 3)";
	extern function jsFlip(w: Wide): Wide from "(# === -1 ? 300 : -1)";
	extern function jsMaybe(c: Color | null): Color | null from "((c) => c === null ? 2 : null)(#)";
}

@wasm
export function shade(c: Color): int32 {
	return jsShade(c);
}

@wasm
export function cycle(c: Color): Color {
	return jsNext(jsNext(c));
}

@wasm
export function flipped(w: Wide): Wide {
	return jsFlip(w);
}

@wasm
export function maybe(c: Color | null): Color | null {
	return jsMaybe(c);
}

