// @columns: mixed
// A wasm await of a JS promise resumes one job after the JS reaction, not inside it; all-JS prints w7 j1 w-after j2 j3.
// @stdout: j1
// @stdout: w7
// @stdout: j2
// @stdout: w-after
// @stdout: j3
import { w } from "./asyncOrderJsPromiseWasm";

when (js) {
	extern function openGate(n: int32): void from "globalThis.jpOpen(#)";
}

async function j(): Promise<void> {
	await Promise.resolve(0);
	console.log("j1");
	await Promise.resolve(0);
	console.log("j2");
	await Promise.resolve(0);
	console.log("j3");
}

const p = w();
openGate(7);
const q = j();
await p;
await q;
