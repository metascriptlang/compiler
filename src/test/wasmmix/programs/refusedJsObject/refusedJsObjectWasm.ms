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
	const u = jsUrl(s);
	return u instanceof URL;
}

@wasm
export function cast(s: string): string {
	const u: unknown = jsUrl(s);
	return jsHost(u as URL);
}
