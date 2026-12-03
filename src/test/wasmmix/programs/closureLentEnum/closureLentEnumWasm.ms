export enum Color { Red, Green, Blue }
export enum Wide { Low = -1, High = 300 }

when (js) {
	extern function jsPaint(f: (c: Color, m: Color | null) => Color): string
		from "((f) => [f(0, null), f(2, 1)].join(','))(#)";
	extern function jsWide(f: (w: Wide) => Wide): string
		from "((f) => f(-1) + ',' + f(300))(#)";
	extern function jsMaybeColor(f: (c: Color) => Color | null): string
		from "((f) => String(f(1)) + ' ' + String(f(0)))(#)";
	extern function jsPlain(f: (n: int32) => int32): string
		from "((f) => String(f(5)))(#)";
}

@wasm
export function painted(): string {
	return jsPaint((c: Color, m: Color | null): Color => m == null ? c : m);
}

@wasm
export function widened(): string {
	return jsWide((w: Wide): Wide => w == Wide.Low ? Wide.High : Wide.Low);
}

@wasm
export function maybeColor(): string {
	return jsMaybeColor((c: Color): Color | null => c == Color.Red ? null : c);
}

@wasm
export function plain(): string {
	return jsPlain((n: int32): int32 => n + 1);
}
