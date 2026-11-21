let kept: Vec<string> = [];

@wasm
export function shout(ws: Vec<string>, mark: string): Vec<string> {
	const out: Vec<string> = [];
	for (const w of ws) out.push(w + mark);
	return out;
}

@wasm
export function lengths(ws: Vec<string>): Vec<int32> {
	const out: Vec<int32> = [];
	for (const w of ws) out.push(w.length);
	return out;
}

@wasm
export function count(ws: Vec<string> | null): int32 {
	if (ws == null) { return -1; }
	return ws.length;
}

@wasm
export function words(n: int32): Vec<string> | null {
	if (n < 0) { return null; }
	const out: Vec<string> = [];
	for (let i = 0; i < n; i += 1) out.push(`w${i}`);
	return out;
}

@wasm
export function keep(sink ws: Vec<string>): int32 {
	kept = ws;
	return kept.length;
}

@wasm
export function stashed(): Vec<string> {
	return kept;
}
