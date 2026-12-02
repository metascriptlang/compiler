import { JsFunction } from "std/ffi";

export type Tick = JsFunction<(n: int32) => void>;

when (js) {
	export extern class KeptBus {
		constructor(first: Tick) {}
		extern on(f: Tick): void;
		extern fire(n: number): void;
		extern both(lent: (n: int32) => void, kept: Tick): void;
		static extern make(f: Tick): KeptBus;
	}
	export extern function jsInstall(): void
		from "(globalThis.KeptBus = class { constructor(f) { this.fs = [f]; } on(f) { this.fs.push(f); } fire(n) { for (const f of this.fs) f(n); } both(lent, kept) { lent(1); this.fs.push(kept); } static make(f) { return new globalThis.KeptBus(f); } }, 0)";
	export extern function jsLater(f: Tick): Promise<int32>
		from "((f) => new Promise((done) => setTimeout(() => { f(7); done(1); }, 1)))(#)";
}
