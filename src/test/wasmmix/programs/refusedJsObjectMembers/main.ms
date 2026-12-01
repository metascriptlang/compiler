// @columns: mixed
// @mixed-error: 'Mine' extends 'Event', a JS class declared for JS only: a class wasm-placed code builds cannot extend a JS class
// @mixed-error: 'Meter.size' is an accessor of a JS class, and a JS class declares fields and methods only
// @mixed-error: 'Event.NONE' is a static field of a JS class, and wasm-placed code reaches a static method only
import { built, constant, sized } from "./refusedJsObjectMembersWasm";

console.log(built(), constant(), sized());
