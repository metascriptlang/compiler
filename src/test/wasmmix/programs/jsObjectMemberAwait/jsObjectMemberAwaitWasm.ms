import { Response, URL } from "./jsObjectMemberAwaitApi";

@wasm
export async function body(s: string): Promise<string> {
	const r = new Response(s);
	const c = r.clone();
	return `${await r.text()} ${await c.text()} ${r.status} ${r.ok}`;
}

@wasm
export function parsed(s: string): string {
	const u = URL.parse(s);
	return u == null ? "no" : u.href;
}

@wasm
export function chained(s: string): string {
	return URL.parse(s)?.href ?? "none";
}
