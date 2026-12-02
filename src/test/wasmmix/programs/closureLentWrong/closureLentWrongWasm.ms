export enum Color { Red, Green, Blue }

when (js) {
	extern class Item {}
	extern function jsMisuse(f: (s: string | null, c: Color, i: Item) => void): string
		from "((f) => { const out = []; for (const args of [[5, 0, {}], ['x', 9, {}], ['x', 'q', {}], ['x', 1, null], [null, 2, {}]]) { try { f(...args); out.push('ok'); } catch (e) { out.push(e.name + ': ' + e.message); } } return out.join('\\n'); })(#)";
}

@wasm
export function misuse(): string {
	return jsMisuse((s: string | null, c: Color, i: Item): void => {});
}
