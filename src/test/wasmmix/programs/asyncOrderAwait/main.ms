// @stdout: w1
// @stdout: j1
// @stdout: w2
// @stdout: j2
import { w } from "./asyncOrderAwaitWasm";

async function j(): Promise<void> {
	await Promise.resolve(0);
	console.log("j1");
	await Promise.resolve(0);
	console.log("j2");
}

const p = w();
const q = j();
await p;
await q;
