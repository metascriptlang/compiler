import { JsFunction } from "std/ffi";
import { Tick, KeptBus, jsLater } from "./jsFunctionKeptSitesApi";

const owners: Tick[] = [];
let bus: KeptBus | null = null;

function listener(name: string): Tick {
	const h = JsFunction.from((n: int32): void => {
		console.log(`${name} ${n}`);
	});
	owners.push(h);
	return h;
}

@wasm
export function build(): void {
	const made = new KeptBus(listener("ctor"));
	made.on(listener("member"));
	made.both((n: int32): void => {
		console.log(`lent ${n}`);
	}, listener("both"));
	bus = KeptBus.make(listener("static"));
	bus.on(listener("static member"));
	made.fire(1);
	const b = bus;
	if (b != null) b.fire(2);
}

@wasm
export async function later(): Promise<int32> {
	return await jsLater(listener("later"));
}
