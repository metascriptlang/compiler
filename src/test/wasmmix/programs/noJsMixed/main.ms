// @columns: mixed
// @ledger-balanced: Counter
// @stdout: 7
// @stdout: 1
// @stdout: 10
// @stdout: 2
// @stdout: 21
import { Handle } from "std/ffi";
import { Counter, open, bump, bumpThenDrop, ticks } from "./noJsMixedWasm";

when (js) {
	extern function onDrop(drop: () => void): void from "(globalThis.noJsDrop = #)";
}

const a = open(5);
console.log(`${bump(a, 2)}`);
console.log(`${ticks()}`);
onDrop((): void => { a.release(); });
console.log(`${bumpThenDrop(a, 3)}`);
console.log(`${ticks()}`);
const c = open(20);
console.log(`${bump(c, 1)}`);
c.release();
