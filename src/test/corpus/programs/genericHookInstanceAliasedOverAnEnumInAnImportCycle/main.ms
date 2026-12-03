// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: result 1 drops 1
// note: a member of an import cycle declares an enum and a type alias of a generic class with a generic onDestroy over a function type of that enum, and the other member spells the same instance through an import alias of the enum. Both spellings are one instance with one hook.
import { Box, dropped } from "./box";
import { Color, install } from "./api";

function once(): int32 {
	return install(new Box<(c: Color) => Color>((c: Color): Color => c));
}

const result = once();
console.log(`result ${result} drops ${dropped()}`);
