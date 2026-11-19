export enum Mode {
	Off,
	On,
}

when (js) {
	extern function jsMode(m: Mode): int32 from "(# + 1)";
	extern function jsJoin(parts: string[]): int32 from "(#).join(',').length";
	extern function jsTitle(n: int32): string | null from "String(#)";
	function jsSide(): int32 {
		return 1;
	}
}

@wasm
export function joined(n: int32): int32 {
	const parts: string[] = ["a", "b"];
	return jsJoin(parts) + n;
}

@wasm
export function titled(n: int32): int32 {
	return (jsTitle(n) ?? "").length;
}

@wasm
export function sided(): int32 {
	return jsSide();
}

@wasm
export function moded(): int32 {
	return jsMode(Mode.On);
}
