// @stdout: w1
// @stdout: j1
// @stdout: w2
// @stdout: j2
import { w } from "./asyncOrderThenWasm";

function j(): void {
	Promise.resolve(0).then(() => { console.log("j1"); }).then(() => { console.log("j2"); });
}

w();
j();
await Promise.resolve(0);
await Promise.resolve(0);
await Promise.resolve(0);
await Promise.resolve(0);
