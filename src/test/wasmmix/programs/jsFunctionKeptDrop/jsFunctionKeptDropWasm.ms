import { JsFunction } from "std/ffi";
import { Tick, jsRecord } from "./jsFunctionKeptDropApi";

class Tally {
	id: int32 = 0;
	total: int32 = 0;
}

function onDestroy(this t: Tally): void {
	console.log(`tally ${t.id} released`);
}

function make(id: int32): Tick {
	const t = new Tally();
	t.id = id;
	return JsFunction.from((n: int32): void => {
		t.total += n;
		console.log(`tally ${t.id} got ${n}`);
	});
}

function share(slot: string, h: Tick | null): void {
	if (h != null) jsRecord(slot, h);
}

class Box {
	h: Tick | null = null;
}

const box = new Box();
let held: Tick | null = null;

@wasm
export function makeVariable(): void {
	held = make(1);
	share("v", held);
}

@wasm
export function dropVariable(): void {
	held = null;
}

@wasm
export function makeField(): void {
	box.h = make(2);
	share("f", box.h);
}

@wasm
export function dropField(): void {
	box.h = null;
}

@wasm
export function scoped(): void {
	{
		const h = make(3);
		jsRecord("s", h);
	}
	console.log("scope ended");
}
