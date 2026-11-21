import { Handle } from "std/ffi";

when (js) {
	extern function jsDrop(): int32 from "(globalThis.noJsHeld.release(), 1)";
	extern function jsTick(): int32
		from "(globalThis.noJsTicks = (globalThis.noJsTicks ?? 0) + 1)";
}

export class Counter {
	n: int32 = 0;
}

@wasm
export function open(start: int32): Handle<Counter> {
	const c = new Counter();
	c.n = start;
	return Handle.retain(c);
}

@wasm
export function bump(h: Handle<Counter>, by: int32): int32 {
	const c = h.value();
	c.n += by;
	return c.n;
}

function dropHeld(): int32 {
	return jsDrop();
}

@wasm
export function bumpThenDrop(h: Handle<Counter>, by: int32): int32 {
	const c = h.value();
	c.n += by;
	dropHeld();
	return c.n;
}

@wasm
export function ticks(): int32 {
	return jsTick();
}
