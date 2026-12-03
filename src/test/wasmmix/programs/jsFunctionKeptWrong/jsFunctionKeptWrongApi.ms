import { JsFunction } from "std/ffi";


export type KMisuse = JsFunction<(s: string | null, n: int32, i: Item) => void>;

when (js) {
	export extern class Item {}
	export extern function jsKeepMisuse(f: KMisuse): void from "(globalThis.kw_misuse = #)";
	export extern function jsMisuse(): string
		from "(() => { const out = []; for (const args of [[5, 0, {}], ['x', 1.5, {}], ['x', 'q', {}], ['x', 1, null], [null, 2, {}]]) { try { globalThis.kw_misuse(...args); out.push('ok'); } catch (e) { out.push(e.name + ': ' + e.message); } } return out.join('\\n'); })()";
}
