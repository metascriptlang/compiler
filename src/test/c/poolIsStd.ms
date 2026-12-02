// The thread pool's thread-destruction handlers, thread-exit arming and scheduler wake registry are
// std/core/promise/pool.cms, not runtime/promise/pool.c: the std module's C defines their C-ABI names
// and the kept C does not. Runtime behaviour: corpus `poolThreadDestructionRunsLastRegisteredFirst`,
// `spawnArrayJoinsAtEveryExit`, `exitHookTakesNull`. The await group and the await-slot pool are
// std/core/promise/awaitGroup.cms too, except the group's Windows implementation and the wasm
// targets' code, which stay in runtime/promise/awaitGroup.c behind its two guards. Runtime
// behaviour: corpus `asyncSpawnGroupLoopCompletes`, `spawnGroupDestroysSecondError`, `422-spawnTimeoutWait`.

import { execFileResult, cwd, env, platform } from "std/process";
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

const GROUP = ["msAwaitGroupInit", "msAwaitGroupFree", "msAwaitGroupCompleteSlot", "msAwaitGroupFailSlot", "msAwaitGroupCheckFailed",
	"msAwaitGroupBlocking", "msAwaitGroupBlockingWithDeadline", "msAwaitGroupExpire", "msAwaitGroupArmDeadline", "msAwaitGroupDisarmDeadline"];
const SLOT = ["msAwaitSlotCreate", "msAwaitSlotRelease"];
const GROUP_GUARD_OPEN = "#if defined(_WIN32) || defined(MSOS_WASM) || defined(MSOS_EMCC)";
const GROUP_GUARD_CLOSE = "#endif /* _WIN32 || MSOS_WASM || MSOS_EMCC */";
const SLOT_GUARD_OPEN = "#if defined(MSOS_WASM) || defined(MSOS_EMCC)\n/* ===== msAwaitSlot";
const SLOT_GUARD_CLOSE = "#endif /* MSOS_WASM || MSOS_EMCC */";

function without(text: string, open: string, close: string): string {
	const from = text.indexOf(open);
	if (from < 0) return "error: no `" + open + "` in runtime/promise/awaitGroup.c";
	const to = text.indexOf(close, from);
	if (to < 0) return "error: no `" + close + "` in runtime/promise/awaitGroup.c";
	return text.slice(0, from) + text.slice(to + close.length);
}

test "poolIsStd: the std module's C defines the await group and the slot pool" {
	const c = moduleC("ZpromiseZawaitU47roupOcms.c", SPAWN_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of SLOT) assert definesIn(c, name), `${name} is not defined by std/core/promise/awaitGroup.cms`;
	if (platform != "windows") {
		for (const name of GROUP) assert definesIn(c, name), `${name} is not defined by std/core/promise/awaitGroup.cms`;
	}
	assert c.contains("slotPool__"), "the slot pool is not a thread-local of std/core/promise/awaitGroup.cms";
}

test "poolIsStd: the kept await-group C defines the group and the slot pool only for Windows and wasm" {
	const kept = readFile(`${cwd()}/runtime/promise/awaitGroup.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	const rest = without(without(text, GROUP_GUARD_OPEN, GROUP_GUARD_CLOSE), SLOT_GUARD_OPEN, SLOT_GUARD_CLOSE);
	assert !rest.startsWith("error:"), rest;
	for (const name of GROUP) assert !definesIn(rest, name), `${name} is defined by runtime/promise/awaitGroup.c outside the Windows and wasm guard`;
	for (const name of SLOT) assert !definesIn(rest, name), `${name} is defined by runtime/promise/awaitGroup.c outside the wasm guard`;
	assert !rest.contains("msSlotPool"), "the slot pool is left in runtime/promise/awaitGroup.c outside the wasm guard";
}
