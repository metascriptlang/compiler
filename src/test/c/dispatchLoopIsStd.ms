// The threaded dispatcher's callback ring and blocking waits are std/core/promise/dispatch.cms, not
// runtime/promise/dispatchFull.c: the std module's C defines their C-ABI names and the kept C does not.
// Runtime behaviour: corpus `callbackRingKeepsOrderAcrossWrapAndGrowth`, `syncAwaitResumesBehindQueuedCallbacks`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PORTED = ["msDequeLen", "msDispatcherCallSoon", "msProcessCallbacks", "msPoll", "msNothingCanSettle",
	"msRunUntilNothingCanSettle", "msWaitFor", "msWaitForReady", "msRunForever"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function dispatchModuleC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/dispatchLoopIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZdispatchOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit for std/core/promise/dispatch.cms";
}

test "dispatchLoopIsStd: the std module's C defines the ring and the waits" {
	const c = dispatchModuleC();
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesIn(c, name), `${name} is not defined by std/core/promise/dispatch.cms`;
}

test "dispatchLoopIsStd: the kept dispatcher C defines none of them" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
}
