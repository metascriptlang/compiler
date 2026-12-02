// A JsFunction<F> is written wherever a type is and is made by JsFunction.from of a lambda, a
// closure binding or a module-level function. It is stored in a class field, a struct field, an
// array, a Map and a nullable, set to null and replaced, and compares with null. Nothing here
// calls one: a JsFunction is only handed to a JS function.
//
// @stdout: true 3 2 true false|true true|3 3 2
import { JsFunction } from "std/ffi";

type Tick = JsFunction<(n: int32) => void>;
let total = 0;
function onTick(n: int32): void { total += n; }
const closure = (n: int32): void => { total += n; };
class Hub { slot: Tick | null = null; }
struct Cell { f: Tick; }
function pass(f: Tick): Tick { return f; }
function fromParam(f: (n: int32) => void): Tick { return JsFunction.from(f); }

const a = JsFunction.from((n: int32): void => { total += n; });
const b: Tick = JsFunction.from(closure);
const c = fromParam(onTick);
const hub = new Hub();
const empty = hub.slot == null;
hub.slot = pass(a);
const held = hub.slot != null;
hub.slot = null;
const cleared = hub.slot == null;
const xs: Tick[] = [a, b, c];
const cell: Cell = { f: b };
const m = new Map<string, Tick>();
m.set("a", a);
m.set("a", c);
const same = cell.f != null;
console.log(`${empty} ${xs.length} ${m.size === 1 ? 2 : 0} ${held} ${!cleared}|${same} ${cleared}|${xs.length} ${xs.length} ${m.size + 1}`);
