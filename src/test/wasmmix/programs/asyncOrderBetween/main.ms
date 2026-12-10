// @stdout: a1
// @stdout: j1
// @stdout: b1
// @stdout: a2
// @stdout: j2
// @stdout: b2
import { a, b } from "./asyncOrderBetweenWasm";

async function j(): Promise<void> {
	await Promise.resolve(0);
	console.log("j1");
	await Promise.resolve(0);
	console.log("j2");
}

const x = a();
const y = j();
const z = b();
await x;
await y;
await z;
