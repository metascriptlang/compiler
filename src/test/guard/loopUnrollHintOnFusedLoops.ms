// A fused iterator loop with an exit besides its condition is emitted behind MS_LOOP_UNROLL, because
// clang's runtime unroller skips a loop with a second exit and the loop then runs one element per
// iteration where the same loop with a constant limit in Rust runs eight. A loop with one exit, a
// hand-written while loop and a fused loop whose body outgrows UNROLL_NODE_LIMIT carry no hint, and the
// hint compiles.
//
// RED MEANS the for-of lowering stopped marking a loop that leaves through a jump (hasSecondExit in
// src/transform/lowering/forOfLower.ms), the C codegen stopped writing the macro before the loop it
// marks, or the marker moved onto a loop with a single exit or a large body, where it only grows the code.

import { execFileResult, cwd, exit, env } from "std/process";
import { removeAll, ensureDir, readDir, readFile } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/guardLoopUnroll`;
const fixture = `${root}/src/test/guard/fixtures/fusedLoopExits.ms`;
const hinted = ["guardTakeChain", "guardBreakChain", "guardSmallBodyTakeChain"];
const plain = ["guardLargeBodyTakeChain", "guardFilterChain", "guardWhileLoop", "guardPlainForOf"];

let failed = 0;

function report(msg: string): void {
	console.log(`GUARD-FAIL ${msg}`);
	failed = failed + 1;
}

function definition(source: string, name: string): string {
	const lines = source.split("\n");
	for (let i = 0; i < lines.length; i++) {
		if (!lines[i].startsWith("MS_LIB_EXPORT") || !lines[i].includes(` ${name}(`) || !lines[i].endsWith("{")) continue;
		let end = i;
		while (end < lines.length && lines[end] != "}") end++;
		return lines.slice(i, end).join("\n");
	}
	return "";
}

function hints(body: string): int32 {
	return body.split("MS_LOOP_UNROLL").length - 1;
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
		if (text.includes("guardTakeChain")) source += text;
	}
	if (source == "") report("the fixture's C module was not emitted");
	for (const name of hinted) {
		const body = definition(source, name);
		if (body == "") report(`${name} is not defined in the emitted C`);
		else if (hints(body) != 1) report(`${name} carries ${hints(body)} MS_LOOP_UNROLL, expected 1`);
		else if (!body.split("MS_LOOP_UNROLL\n")[1].trimStart().startsWith("while (1) {")) report(`${name}: MS_LOOP_UNROLL is not on the loop it marks`);
	}
	for (const name of plain) {
		const body = definition(source, name);
		if (body == "") report(`${name} is not defined in the emitted C`);
		else if (hints(body) != 0) report(`${name} carries ${hints(body)} MS_LOOP_UNROLL, expected none`);
	}
}

const build = execFileResult(msc, ["build", fixture, "--release", `--output=${dir}/fixture`], dir);
if (build.exitCode != 0) report(`the hinted fixture does not compile: ${build.output}${build.errorOutput}`);

if (failed > 0) exit(1);
console.log("GUARD-OK");
