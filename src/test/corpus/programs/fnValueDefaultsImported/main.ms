// @stdout: 1 1 3
// An imported arrow's default reads its own module's private binding, not the caller's
// local of the same name, and a declaration's default reaches a call through a value that
// holds it: a bound copy and an object field.
import { pick, back } from "./lib";

function run(): int32 {
	const base: int32 = 99;
	return pick() + base * 0;
}
const Untyped = { back: back };
const p = pick;
console.log(run(), p(), Untyped.back()(2.0));
