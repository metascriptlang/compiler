when (js) {
	extern class URL {
		constructor(url: string) {}
		readonly href: string;
	}
}

@wasm
export function missing(s: string): string {
	const u = new URL(s);
	return u.nothing;
}
