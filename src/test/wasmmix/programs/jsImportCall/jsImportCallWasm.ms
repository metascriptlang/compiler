import { jsClamp } from "./jsImportCallApi";

when (js) {
	extern function jsHypot(a: float64, b: float64): float64
		from "Math.hypot(#, #)";
	extern function jsIsInteger(x: float64): boolean from "Number.isInteger";
	extern function jsRepeatLength(s: string, n: int32): int32
		from "(#).repeat(#).length";
	extern function jsUpperCode(s: string): int32
		from "(#).toUpperCase().codePointAt(0)";
	extern function jsDouble(x: int64): int64 from "(# * 2n)";
	extern function jsLength(s: string | null): int32 from "(#?.length ?? -1)";
	extern function jsFail(label: string): int32
		from "(() => { throw new RangeError('bad ' + #); })()";
	extern function jsNote(s: string): void
		from "(globalThis.jsImportNotes = (globalThis.jsImportNotes ?? '') + #)";
	extern function jsNotesLength(): int32
		from "(globalThis.jsImportNotes.length)";
	extern function jsSum(xs: Readonly<Span<float64>>): float64
		from "((s) => { let t = 0; for (let i = 0; i < s.len; i += 1) t += s.base[s.off + i]; return t; })(#)";
	extern function jsTitle(n: int32): string from "String(#)";
	extern function jsShout(s: string): string from "(#).toUpperCase()";
	extern function jsBlank(): string from "('')";
	extern function jsFind(s: string, part: string): string | null
		from "((#).match(#)?.[0] ?? null)";
	extern function jsHalved(n: int32): int32 | null
		from "((n) => n % 2 == 0 ? n / 2 : null)(#)";
	extern function answer(): int32 from "(40 + 2)";
} else {
	function answer(): int32 {
		return 42;
	}
}

function distance(a: float64, b: float64): float64 {
	return jsHypot(a, b);
}

@wasm
export function measure(a: float64, b: float64): float64 {
	return distance(a, b);
}

@wasm
export function whole(x: float64): boolean {
	return jsIsInteger(x);
}

@wasm
export function describe(s: string, n: int32): string {
	const absent: string | null = null;
	return `${jsRepeatLength(s, n)} ${jsUpperCode(s)} ${jsClamp(n, 0, 2)} `
		+ `${jsDouble(5000000000)} ${jsLength(s)} ${jsLength(absent)} ${answer()}`;
}

@wasm
export function mapped(value: int32, f: (x: int32) => int32): int32 {
	return jsClamp(f(value), 0, 100);
}

@wasm
export function summed(n: int32): float64 {
	let xs: Vec<float64> = [];
	for (let i = 0; i < n; i += 1) xs.push((i as float64) + 0.5);
	return jsSum(xs);
}

@wasm
export function recover(label: string): string {
	try {
		return `ok ${jsFail(label)}`;
	} catch (e) {
		return `caught [${e.message}]`;
	}
}

@wasm
export function uncaught(label: string): int32 {
	return jsFail(label) + 1;
}

@wasm
export function note(s: string): int32 {
	jsNote(s);
	jsNote("é✓");
	return jsNotesLength();
}

@wasm
export function titled(n: int32, s: string): string {
	return `${jsTitle(n)}|${jsShout(s)}|${jsBlank()}|${jsShout(jsTitle(n + 1)).length}`;
}

@wasm
export function found(s: string): string {
	return `${jsFind(s, "b+") ?? "none"} ${jsFind(s, "z") ?? "none"} `
		+ `${jsHalved(4) ?? -1} ${jsHalved(3) ?? -1}`;
}
