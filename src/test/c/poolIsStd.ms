// The thread pool's thread-destruction handlers, thread-exit arming and scheduler wake registry are
// std/core/promise/pool.cms, not runtime/promise/pool.c: the std module's C defines their C-ABI names
// and the kept C does not. Runtime behaviour: corpus `poolThreadDestructionRunsLastRegisteredFirst`,
// `spawnArrayJoinsAtEveryExit`, `exitHookTakesNull`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PORTED = ["msSchedWakeRegister", "msSchedWakeUnregisterEngine", "msOnThreadDestruction", "msArmDeferredRelease",
	"msThreadAttach", "msAfterThreadRuns", "msThreadExit"];
const PORTED_STATE = ["msThreadDestructionFns", "msThreadExitRelease", "gSchedWakeEngine", "_tlv_atexit", "pthread_key_create"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function moduleC(suffix: string, files: string[][]): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/poolIsStd/${suffix}`;
	removeAll(at);
	ensureDir(at);
	for (const file of files) writeFile(`${at}/${file[0]}`, file[1]);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith(suffix)) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending " + suffix;
}

const SPAWN_PROGRAM = [["prog.ms", "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n"]];

test "poolIsStd: the std module's C defines the thread-destruction handlers, the exit arming and the wake registry" {
	const c = moduleC("ZpromiseZpoolOcms.c", SPAWN_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesIn(c, name), `${name} is not defined by std/core/promise/pool.cms`;
}

test "poolIsStd: the kept pool C defines none of them and holds none of their state" {
	const kept = readFile(`${cwd()}/runtime/promise/pool.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !definesIn(text, name), `${name} is still defined by runtime/promise/pool.c`;
	for (const name of PORTED_STATE) assert !text.contains(name), `${name} is still in runtime/promise/pool.c`;
}
