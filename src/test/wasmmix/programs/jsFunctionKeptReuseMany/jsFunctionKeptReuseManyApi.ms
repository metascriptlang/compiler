import { JsFunction } from "std/ffi";

export type Tick = JsFunction<(n: int32) => void>;

when (js) {
	export extern function jsKeepAll(f: Tick): void from "((globalThis.keptAll ??= []).push(#), 0)";
	export extern function jsSurvivors(): string
		from "(() => { let alive = 0; let dead = 0; for (const f of globalThis.keptAll) { try { f(1); alive += 1; } catch (e) { dead += 1; } } return `alive ${alive} dead ${dead}`; })()";
}
