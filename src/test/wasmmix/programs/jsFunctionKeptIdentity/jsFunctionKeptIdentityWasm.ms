import { JsFunction } from "std/ffi";
import { Tick, jsRecord, jsRecordToo, jsListen, jsUnlisten } from "./jsFunctionKeptIdentityApi";

class Log {
	lines: string = "";
}

const log = new Log();
const owners: Tick[] = [];

@wasm
export function sameOwner(): void {
	const h = JsFunction.from((n: int32): void => {
		log.lines += `h${n};`;
	});
	owners.push(h);
	jsRecord("a", h);
	jsRecord("b", h);
	jsRecordToo("c", h);
}

@wasm
export function oneClosureTwoOwners(): void {
	const f = (n: int32): void => {
		log.lines += `f${n};`;
	};
	const x = JsFunction.from(f);
	const y = JsFunction.from(f);
	owners.push(x);
	owners.push(y);
	jsRecord("x", x);
	jsRecord("y", y);
}

let listener: Tick | null = null;

@wasm
export function listen(): void {
	const h = JsFunction.from((n: int32): void => {
		log.lines += `heard${n};`;
	});
	listener = h;
	jsListen(h);
}

@wasm
export function unlisten(): void {
	const h = listener;
	if (h != null) jsUnlisten(h);
}

@wasm
export function logged(): string {
	const out = log.lines;
	log.lines = "";
	return out;
}
