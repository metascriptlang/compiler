// @stdout: 2 100 3 20 3000
// note: generic overloads of a static extension are instantiated from their arguments, in the module that declares them and in one that imports them; a `T` parameter that is not the receiver stays unbound until the call binds it.
import { Box, Wrap, from } from "./lib";

struct Crate { n: int32; }
function from<T>(this typeof Crate, arr: T[]): int32 { return arr.length as int32; }
function from<T>(this typeof Crate, x: T): int32 { return 20; }
function from<T>(this typeof Crate, x: T, y: T): int32 { return 3000; }

const w: Wrap<string> = { v: "a" };
console.log(Box.from([4, 5]), Box.from(w), Crate.from([1, 2, 3]), Crate.from("s"), Crate.from("a", "b"));
