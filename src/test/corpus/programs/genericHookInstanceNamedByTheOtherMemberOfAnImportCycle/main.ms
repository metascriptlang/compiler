// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: result 5 drops 1
// note: the member of an import cycle that the other member reaches first names the instance of a generic class with a generic onDestroy, and only the entry module makes the object. Its hook runs once.
import { Box, dropped } from "./box";
import { run } from "./user";

function once(): int32 {
	return run(new Box<int32>(4));
}

const result = once();
console.log(`result ${result} drops ${dropped()}`);
