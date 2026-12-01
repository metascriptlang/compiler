import { Event, EventTarget, AbortSignal, AbortController, jsTarget } from "./jsObjectExtendsApi";

@wasm
export function walk(): string {
	const c = new AbortController();
	const t: EventTarget = c.signal;
	const s = t as AbortSignal;
	const before = s.aborted;
	c.abort();
	return `${t instanceof AbortSignal} ${t instanceof EventTarget} ${new EventTarget() instanceof AbortSignal} ${before} ${s.aborted} ${t == s} ${t.dispatchEvent(new Event("x"))}`;
}

@wasm
export function down(): string {
	const t = jsTarget();
	const s = t as AbortSignal;
	return `${t == s} ${s.aborted}`;
}

@wasm
export function aborted(t: EventTarget): boolean {
	return (t as AbortSignal).aborted;
}

@wasm
export function viaBase(s: AbortSignal): string {
	return `${s.dispatchEvent(new Event("y"))} ${s instanceof EventTarget}`;
}
