export enum Color { Red, Green, Blue }

when (js) {
	extern class Item {}
	extern class Tag {}
	extern function jsLabel(b: Item): string from "(#).label";
	extern function jsTagName(t: Tag): string from "(#).name";
	extern function jsMix(f: (c: Color, b: Item, t: Tag | null) => Item | null): string
		from "((f) => { const o = { label: 'm' }; return String(f(2, o, { name: 't' }) === o) + ' ' + String(f(0, o, null)); })(#)";
	extern function jsPick(f: (b: Item, t: Tag) => Color): string
		from "((f) => String(f({ label: 'g' }, { name: 'n' })) + String(f({ label: 'h' }, { name: 'n' })))(#)";
}

@wasm
export function mix(): string {
	let seen = "";
	const out = jsMix((c: Color, b: Item, t: Tag | null): Item | null => {
		seen += `${jsLabel(b)}${t == null ? "-" : jsTagName(t)};`;
		return c == Color.Blue ? b : null;
	});
	return `${seen} ${out}`;
}

@wasm
export function pick(): string {
	return jsPick((b: Item, t: Tag): Color => jsLabel(b) == "g" && jsTagName(t) == "n" ? Color.Green : Color.Blue);
}
