import { Crate, jsCrate, jsWeight } from "./jsObjectHeldApi";

when (js) {
	extern class Bag {}
	extern function jsBag(label: string): Bag from "({ label: #, hits: 0 })";
	extern function jsHit(b: Bag): int32 from "(++(#).hits)";
	extern function jsLabel(b: Bag): string from "(#).label";
	extern function jsFind(label: string): Bag | null
		from "((l) => l == 'none' ? null : { label: l, hits: 0 })(#)";
	extern function jsLabelOr(b: Bag | null, other: string): string
		from "((b, o) => b == null ? o : b.label)(#, #)";
	extern function jsShared(): Bag
		from "(globalThis.jsObjectHeldShared ??= { label: 'shared', hits: 0 })";
	extern function jsSame(a: Bag, b: Bag): boolean from "(# === #)";
	extern function jsRefuse(b: Bag): int32
		from "((b) => { throw new Error('no ' + b.label); })(#)";
	extern function jsLater(label: string): Promise<Bag>
		from "new Promise((done) => setTimeout(() => done({ label: #, hits: 0 }), 1))";
	extern function jsLaterShared(): Promise<Bag | null>
		from "Promise.resolve(globalThis.jsObjectHeldShared ?? null)";
}

let kept: Bag | null = null;

@wasm
export function hitThrice(label: string): string {
	const bag = jsBag(label);
	jsHit(bag);
	jsHit(bag);
	return `${jsLabel(bag)} ${jsHit(bag)}`;
}

@wasm
export function keep(label: string): void {
	kept = jsBag(label);
}

@wasm
export function hitKept(): string {
	const bag = kept;
	if (bag == null) return "nothing kept";
	return `${jsLabel(bag)} ${jsHit(bag)}`;
}

@wasm
export function dropKept(): void {
	kept = null;
}

@wasm
export function lined(n: int32): string {
	const bags: Bag[] = [];
	for (let i = 0; i < n; i += 1) bags.push(jsBag(`b${i}`));
	let out = "";
	for (const bag of bags) {
		jsHit(bag);
		out += jsLabel(bag);
	}
	return `${out} ${jsHit(bags[0])}`;
}

@wasm
export function found(label: string): string {
	const bag = jsFind(label);
	return `${bag == null ? "absent" : jsLabel(bag)} ${jsLabelOr(bag, "nobody")} ${jsLabelOr(null, "null")}`;
}

@wasm
export function shared(): string {
	const a = jsShared();
	const b = jsShared();
	jsHit(a);
	return `${jsSame(a, b)} ${jsSame(a, jsBag("other"))} ${jsHit(b)}`;
}

@wasm
export function refused(label: string): string {
	const bag = jsBag(label);
	try {
		return `${jsRefuse(bag)}`;
	} catch (e) {
		return `caught [${e.message}] ${jsHit(bag)}`;
	}
}

@wasm
export function churn(n: int32): int32 {
	let last = 0;
	for (let i = 0; i < n; i += 1) {
		const bag = jsBag("churn");
		last = jsHit(bag) + i;
	}
	return last;
}

@wasm
export function same(): string {
	const a = jsShared();
	const b = jsShared();
	const other = jsBag("other");
	const seen = new Map<Bag, int32>();
	seen.set(a, 7);
	const bags: Bag[] = [other, a];
	return `${a == b} ${a != other} ${seen.get(b) ?? -1} ${seen.has(other)} ${bags.includes(b)} ${bags.indexOf(b)}`;
}

@wasm
export function crated(weight: int32): int32 {
	const crate: Crate = jsCrate(weight);
	return jsWeight(crate) + 1;
}

@wasm
export async function later(label: string): Promise<string> {
	const bag = await jsLater(label);
	const again = await jsLaterShared();
	return `${jsLabel(bag)} ${jsHit(bag)} ${again == jsShared()} ${again == bag}`;
}
