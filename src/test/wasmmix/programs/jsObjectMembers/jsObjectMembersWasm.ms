import { URL, URLSearchParams } from "./jsObjectMembersApi";

@wasm
export function parts(s: string): string {
	const u = new URL(s);
	return `${u.host} ${u.pathname}`;
}

@wasm
export function moved(s: string): string {
	const u = new URL(s);
	u.pathname = "/moved";
	return u.href;
}

@wasm
export function params(s: string): string {
	const u = new URL(s);
	const q = u.searchParams;
	q.append("added", "yes");
	return `${q.get("a") ?? "none"} ${q.get("nope") ?? "none"} ${q.has("added")} ${q.size} ${u.searchParams.toString()} ${u.href}`;
}

@wasm
export function valid(s: string): boolean {
	return URL.canParse(s);
}

@wasm
export function made(init: string): URLSearchParams {
	const q = new URLSearchParams(init);
	q.append("by", "wasm");
	return q;
}

@wasm
export function sizeOf(q: URLSearchParams): number {
	return q.size;
}

@wasm
export function same(s: string): boolean {
	const u = new URL(s);
	const a = u.searchParams;
	const b = u.searchParams;
	return a == b;
}
