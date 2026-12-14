// A checked int32 sum block ORs the magnitude of its terms into one word per block, through msTermMagnitudeU32 of
// runtime/core/checkedArith.h, and the loop vectorizes it as an OR reduction. Compiled at -O2 for arm64, the
// optimized IR of the three loop functions in fixtures/blockMagnitudeLoop.ms holds a vector abs (abs, or: 2 NEON ops
// per vector); compiled for an AVX-512 x86 (znver5) it holds the sign shift of x ^ (x >> 31) (shift, then xor and or
// in one vpternlogd: 2 ops per vector, measured faster on Zen 5 than vpabsd, or); on both, no vector freeze.
//
// RED MEANS the helper that turns the OR word into a bound (msBlockMagnitude) tests its argument for zero before
// counting leading zeros again, and the optimizer froze the OR reduction to keep that test defined; or
// msTermMagnitude_ no longer picks |x| where the vector unit has an abs and no three-input logic op, or no longer
// picks x ^ (x >> 31) where AVX-512 folds its xor into the or.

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
	const targets: string[][] = [
		["arm64", "@llvm.abs.v", "--os=linux", "--cpu=arm64"],
		["x86-64 AVX-512", "ashr <", "--os=linux", "--cpu=x86_64", "-march=znver5"],
	];
	for (const t of targets) {
		if (source == "") break;
		const ll = `${dir}/fixture.${t[1] == "ashr <" ? "x86" : "arm64"}.ll`;
		const cc = execFileResult(msc, ["cc"].concat(t.slice(2)).concat(["-O2", "-w", "-DNDEBUG", `-I${include}`, "-S", "-emit-llvm", source, "-o", ll]), dir);
		if (cc.exitCode != 0) {
			report(`cc for ${t[0]} failed: ${cc.output}${cc.errorOutput}`);
			continue;
		}
		const ir = try readFile(ll) catch "";
		for (const name of functions) {
			const body = definition(ir, name);
			if (body == "") report(`${name} is not defined in the optimized IR for ${t[0]}`);
			else if (!body.includes(t[1])) report(`${name}'s magnitude loop for ${t[0]} has no ${t[1]}, so it did not vectorize the magnitude that target should pick`);
			else if (body.includes("freeze <")) report(`${name}'s loop for ${t[0]} freezes a vector: ${body.split("\n").filter((l: string): boolean => l.includes("freeze <"))[0].trim()}`);
		}
	}
}

if (failed > 0) exit(1);
console.log("GUARD-OK");
