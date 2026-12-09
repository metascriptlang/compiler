// A checked int32 element-store block (map(...).toArray()) ORs the overflow of each element into one sticky word
// per block. The word is 32 bits wide, so the loop vectorizes it as a 32-bit-lane OR reduction. Compiled at -O2,
// the optimized IR of the loop functions in fixtures/blockStickyWordLoop.ms carries no vector of bytes through the
// loop.
//
// RED MEANS the sticky word is narrower than the overflow it collects (a one-byte flag): every vector of the
// loop then narrows its overflow lanes to bytes before the OR (vpmovdb on AVX-512), 4 vector ops per vector for
// the check where 3 are enough.

import { execFileResult, cwd, exit, env } from "std/process";
import { removeAll, ensureDir, readDir, readFile, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const include = mscEnv != "" && mscEnv.includes("/") && exists(`${mscEnv.slice(0, mscEnv.lastIndexOf("/"))}/runtime`) ? mscEnv.slice(0, mscEnv.lastIndexOf("/")) : root;
const dir = `${root}/out/guardBlockStickyWord`;
const fixture = `${root}/src/test/guard/fixtures/blockStickyWordLoop.ms`;
const functions = ["guardMapMul", "guardMapSub", "guardMapInt16"];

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
		if (text.includes("guardMapMul")) source = `${dir}/out/release/${f}`;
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
			else if (!body.includes("load <")) report(`${name}'s store loop did not vectorize, so the check proves nothing`);
			else {
				const narrowed = body.split("\n").filter((l: string): boolean => l.includes("phi <") && l.includes(" x i8>"));
				if (narrowed.length > 0) report(`${name}'s loop carries a one-byte vector flag: ${narrowed[0].trim()}`);
			}
		}
	}
}

if (failed > 0) exit(1);
console.log("GUARD-OK");
