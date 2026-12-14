// @stdout: mismatches 0 stops 28575 fast blocks 69559
// @stdout: edge mismatches 0
// @skip-js: binds the C fixture guardFuzz.c, which drives the runtime's block-reduction helpers
// note: a fixed-seed differential fuzz of the block guard: per block, msSumTry, msDotFits and the plain sum, and the
// sticky block's msBlockMagnitude and msBlockRangeFits over both term magnitudes, |x| and x ^ (x >> 31), against the
// checked loop, every width and += / -=; equal value when nothing overflows, the same stop element when something does;
// and each width's msSticky add, sub and mul, with variable and constant operands, against the overflow builtin; and
// fixed blocks of INT32_MIN and INT64_MIN terms, whose magnitude fills the guard's word to its top bit.

@compile("./guardFuzz.c");

import { msTestBlockReduceMismatches, msTestBlockReduceStops, msTestBlockReduceFastBlocks, msTestBlockReduceEdgeMismatches } from "./guardFuzz.h";

function main(): void {
	const bad = msTestBlockReduceMismatches(4000);
	console.log(`mismatches ${bad} stops ${msTestBlockReduceStops()} fast blocks ${msTestBlockReduceFastBlocks()}`);
	console.log(`edge mismatches ${msTestBlockReduceEdgeMismatches()}`);
}

main();
