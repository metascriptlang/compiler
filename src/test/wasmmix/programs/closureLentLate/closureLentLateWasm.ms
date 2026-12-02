when (js) {
	extern function jsStash(f: (i: int32) => void): void
		from "(globalThis.closureStashed = #)";
	extern function jsReplay(i: int32): string
		from "((i) => { try { globalThis.closureStashed(i); return 'called'; } catch (e) { return e.message; } })(#)";
}

let ran = 0;

@wasm
export function stash(): void {
	jsStash((i: int32): void => {
		ran += 1;
	});
}

@wasm
export function replay(): string {
	const message = jsReplay(7);
	return `${message} ran ${ran}`;
}
