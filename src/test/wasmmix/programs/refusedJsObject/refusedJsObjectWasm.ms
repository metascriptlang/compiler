when (js) {
	extern class URL {
		href: string;
	}
	extern function jsUrl(s: string): URL from "new URL(#)";
	extern function jsHost(u: URL): string from "(#).host";
}

@wasm
export function hrefOf(s: string): string {
	const u = jsUrl(s);
	return u.href;
}

@wasm
export function tested(s: string): boolean {
	const u: unknown = jsUrl(s);
	return u instanceof URL;
}

@wasm
export function cast(s: string): string {
	const u: unknown = jsUrl(s);
	return jsHost(u as URL);
}

export struct Stamped {
	n: int32;
	at: URL;
}

@wasm
export function swapped(ref u: URL): string {
	return jsHost(u);
}

@wasm
export function stamped(s: Stamped): string {
	return jsHost(s.at);
}

export function hosts(s: string): string {
	let u = jsUrl(s);
	return `${swapped(u)} ${stamped({ n: 1, at: u })}`;
}
