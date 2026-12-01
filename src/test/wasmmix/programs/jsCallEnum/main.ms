// @columns: js, mixed
// @stdout: 10
// @stdout: 0
// @stdout: 300 -1
// @stdout: 2 none
// @stdout: 1
// @stdout: 2 none
import { Color, Wide, shade, cycle, flipped, maybe, later, laterMaybe } from "./jsCallEnumWasm";

console.log(`${shade(Color.Green)}`);
console.log(`${cycle(Color.Green) as int32}`);
console.log(`${flipped(Wide.Low) as int32} ${flipped(Wide.High) as int32}`);
const some = maybe(null);
const none = maybe(Color.Red);
console.log(`${some != null ? (some as int32).toString() : "none"} ${none != null ? (none as int32).toString() : "none"}`);
console.log(`${(await later(Color.Green)) as int32}`);
const lateSome = await laterMaybe(Color.Blue);
const lateNone = await laterMaybe(null);
console.log(`${lateSome != null ? (lateSome as int32).toString() : "none"} ${lateNone != null ? (lateNone as int32).toString() : "none"}`);
