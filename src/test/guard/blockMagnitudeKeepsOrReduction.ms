// A checked int32 sum block ORs the magnitude of its terms into one word per block, and the loop vectorizes it as
// an OR reduction of x ^ (x >> 31). Compiled at -O2, the optimized IR of the three loop functions in
// fixtures/blockMagnitudeLoop.ms holds no vector freeze, which is what keeps the xor and the or of that
// reduction fusable into one instruction per vector on a target with a three-input logic op.
//
// RED MEANS the helper that turns the OR word into a bound (msBlockMagnitude in runtime/core/checkedArith.h) tests
// its argument for zero before counting leading zeros again, and the optimizer froze the OR reduction to
// keep that test defined: entries() then pays 3 vector ops per vector for its check where keys() pays 2.

import { execFileResult, cwd, exit, env } from "std/process";
import { removeAll, ensureDir, readDir, readFile, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const include = mscEnv != "" && mscEnv.includes("/") && exists(`${mscEnv.slice(0, mscEnv.lastIndexOf("/"))}/runtime`) ? mscEnv.slice(0, mscEnv.lastIndexOf("/")) : root;
const dir = `${root}/out/guardBlockMagnitude`;
const fixture = `${root}/src/test/guard/fixtures/blockMagnitudeLoop.ms`;
const functions = ["guardEntries", "guardEntriesMinus", "guardKeys"];

let failed = 0;

function report(msg: string): void {
	console.log(`GUARD-FAIL ${msg}`);
	failed = failed + 1;
}

function definition(ir: string, name: string): string {
	for (const part of ir.split("\ndefine ")) {
		const head = part.split("{")[0];
		if (head.includes(`@${name}(`)) return part.split("\n}")[0];
	}
	return "";
}

removeAll(dir);
ensureDir(dir);

const emit = execFileResult(msc, ["build", fixture, "--release", "--emit=c", `--output=${dir}/fixture.c`], dir);
if (emit.exitCode != 0) {
	report(`emit failed: ${emit.output}${emit.errorOutput}`);
} else {
	let source = "";
	for (const f of readDir(`${dir}/out/release`)) {
		const text = try readFile(`${dir}/out/release/${f}`) catch "";
		if (text.includes("guardEntries")) source = `${dir}/out/release/${f}`;
	}
	if (source == "") report("the fixture's C module was not emitted");
	const cc = source == "" ? emit : execFileResult(msc, ["cc", "-O2", "-w", "-DNDEBUG", `-I${include}`, "-S", "-emit-llvm", source, "-o", `${dir}/fixture.ll`], dir);
	if (cc.exitCode != 0) {
		report(`cc failed: ${cc.output}${cc.errorOutput}`);
	} else if (source != "") {
		const ir = try readFile(`${dir}/fixture.ll`) catch "";
		for (const name of functions) {
			const body = definition(ir, name);
			if (body == "") report(`${name} is not defined in the optimized IR`);
			else if (!body.includes("ashr <")) report(`${name}'s magnitude loop did not vectorize, so the check proves nothing`);
			else if (body.includes("freeze <")) report(`${name}'s loop freezes a vector: ${body.split("\n").filter((l: string): boolean => l.includes("freeze <"))[0].trim()}`);
		}
	}
}

if (failed > 0) exit(1);
console.log("GUARD-OK");
