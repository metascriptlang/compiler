// A JsFunction<F> owner holds its closure exactly as a value of F does: the object only the
// closure captures is destroyed when the last owner goes, whether the owner sat in a field, an
// array or a map, was set to null, was replaced, or left scope.
//
// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: 0 1 3 4 5 5
import { JsFunction } from "std/ffi";

type Tick = JsFunction<(n: int32) => void>;
let destroyed = 0;
class Cell { n: int32 = 0; }
function onDestroy(this c: Cell): void { destroyed += 1; }
class Hub { slot: Tick | null = null; }

function make(): Tick {
	const c = new Cell();
	return JsFunction.from((n: int32): void => { c.n += n; });
}

function scoped(): int32 {
	const xs: Tick[] = [make(), make()];
	return xs.length as int32;
}

const hub = new Hub();
hub.slot = make();
const afterSet = destroyed;
hub.slot = null;
const afterNull = destroyed;
scoped();
const afterScope = destroyed;
const m = new Map<string, Tick>();
m.set("a", make());
m.set("a", make());
const afterReplace = destroyed;
m.delete("a");
console.log(`${afterSet} ${afterNull} ${afterScope} ${afterReplace} ${destroyed} ${destroyed}`);
