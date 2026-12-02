import { JsFunction } from "std/ffi";
import { Tick, jsRecord } from "./jsFunctionKeptCollectorApi";

class Tally {
	id: int32 = 0;
}

function onDestroy(this t: Tally): void {
	console.log(`tally ${t.id} released`);
}

class Ring {
	other: Ring | null = null;
}

function share(slot: string, h: Tick | null): void {
	if (h != null) jsRecord(slot, h);
}

let held: Tick | null = null;

@wasm
export function keepHeld(): void {
	const t = new Tally();
	t.id = 1;
	held = JsFunction.from((n: int32): void => {
		console.log(`tally ${t.id} got ${n}`);
	});
	const h = held;
	if (h != null) jsRecord("held", h);
}

@wasm
export function dropHeld(): void {
	held = null;
}

@wasm
export function selfReferencing(): void {
	const t = new Tally();
	t.id = 2;
	let me: Tick | null = null;
	me = JsFunction.from((n: int32): void => {
		console.log(`tally ${t.id} got ${n}, owner ${me != null}`);
	});
	share("cycle", me);
}

@wasm
export function cycles(n: int32): int32 {
	let made = 0;
	for (let i = 0; i < n; i += 1) {
		const a = new Ring();
		const b = new Ring();
		a.other = b;
		b.other = a;
		made += 2;
	}
	return made;
}
