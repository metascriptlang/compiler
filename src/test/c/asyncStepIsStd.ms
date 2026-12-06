// The threaded dispatcher's async step is std/core/promise/asyncStep.cms, not runtime/promise/dispatchFull.c:
// the std module's C defines the C-ABI names and the kept C does not.
// Runtime behaviour: corpus `asyncEnvFreedOnceAfterRelease`, `asyncAwaitJoins`, `actorAsyncReply`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PORTED = ["msAsyncCurrentChain", "msAsyncCbEnvDrop", "msAsyncCbEnvTrace", "msAsyncCb", "msEnsureOwnerDispatcher", "msAsyncStart"];
const GONE = ["msAsyncCbEnvRelease", "msAsyncStep", "msAsyncStepAs", "msAsyncStepActor"];
const STEP_PROGRAM = "async function step(n: int32): Promise<int32> { await sleepAsync(1); return n + 1; }\nconst v = await step(1);\nconsole.log(`${v}`);\n";

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function stepC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/asyncStepIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, STEP_PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZasyncU53tepOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZpromiseZasyncU53tepOcms.c";
}

test "asyncStepIsStd: the std module's C defines the step's C-ABI names" {
	const c = stepC();
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesIn(c, name), `${name} is not defined by std/core/promise/asyncStep.cms`;
}

test "asyncStepIsStd: the kept dispatcher C defines none of the step" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	for (const name of GONE) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	assert !text.contains("gAsyncChain") && !text.contains("msAsyncCbOps"), "a static of the step is left in runtime/promise/dispatchFull.c";
}

test "asyncStepIsStd: the step keeps the C's shape, one inlined body, one out-of-line actor routine, a thread-local chain, no error-flag test" {
	const c = stepC();
	assert !c.startsWith("error:"), c;
	assert c.contains("static inline __attribute__((always_inline)) void asyncStepAs__"), "the step body is not always-inline";
	assert c.contains("__attribute__((noinline)) MS_LIB_PRIVATE void asyncStepActor__"), "the actor routine is not noinline";
	assert c.contains("MS_THREAD_LOCAL void* asyncChain__"), "the chain is not a thread-local of the module";
	assert !c.contains("msErr"), "a call in the step is followed by an error-flag test the C never made";
}
