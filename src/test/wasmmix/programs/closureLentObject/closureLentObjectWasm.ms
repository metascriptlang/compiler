when (js) {
	extern class Item {}
	extern function jsItem(label: string): Item from "({ label: #, hits: 0 })";
	extern function jsLabel(b: Item): string from "(#).label";
	extern function jsSame(a: Item, b: Item): boolean from "(# === #)";
	extern function jsHit(b: Item): int32 from "(++(#).hits)";
	extern function jsEachItem(labels: string, f: (b: Item) => void): void
		from "((s, f) => { for (const l of s.split(',')) f({ label: l, hits: 0 }); })(#, #)";
	extern function jsSameTwice(f: (a: Item, b: Item) => boolean): boolean
		from "((f) => { const o = { label: 'x' }; return f(o, o) && !f(o, { label: 'x' }); })(#)";
	extern function jsMaybeItem(f: (b: Item | null) => string): string
		from "((f) => f(null) + '|' + f({ label: 'v' }))(#)";
	extern function jsFetch(f: (label: string) => Item): string
		from "((f) => f('q').label)(#)";
	extern function jsFetchMaybe(f: (n: int32) => Item | null): string
		from "((f) => (f(0) === null ? 'null' : 'obj') + ' ' + f(1).label)(#)";
	extern function jsRoundTrip(f: (b: Item) => Item): boolean
		from "((f) => { const o = { label: 'r' }; return f(o) === o; })(#)";
	extern function jsSeen(f: (b: Item) => void): int32
		from "((f) => { const o = { label: 's', hits: 0 }; f(o); f(o); return o.hits; })(#)";
}

let kept: Item | null = null;

@wasm
export function walk(labels: string): string {
	let out = "";
	jsEachItem(labels, (b: Item): void => {
		out += `${jsLabel(b)};`;
	});
	return out;
}

@wasm
export function sameTwice(): boolean {
	return jsSameTwice((a: Item, b: Item): boolean => jsSame(a, b));
}

@wasm
export function maybeItem(): string {
	return jsMaybeItem((b: Item | null): string => b == null ? "none" : jsLabel(b));
}

@wasm
export function fetched(): string {
	return jsFetch((label: string): Item => jsItem(`${label}!`));
}

@wasm
export function fetchedMaybe(): string {
	return jsFetchMaybe((n: int32): Item | null => n == 0 ? null : jsItem("n1"));
}

@wasm
export function roundTrip(): boolean {
	return jsRoundTrip((b: Item): Item => b);
}

@wasm
export function seen(): int32 {
	return jsSeen((b: Item): void => {
		jsHit(b);
	});
}

@wasm
export function keepFirst(labels: string): void {
	jsEachItem(labels, (b: Item): void => {
		if (kept == null) kept = b;
	});
}

@wasm
export function keptLabel(): string {
	const b = kept;
	return b == null ? "nothing kept" : `${jsLabel(b)} ${jsHit(b)}`;
}

@wasm
export function dropKept(): void {
	kept = null;
}
