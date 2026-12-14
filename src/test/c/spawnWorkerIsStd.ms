// A pool task's run and settle are std/core/promise/worker.cms, not runtime/promise/thread.h: the threaded pool's unit
// holds its own static copy of each, so a task reaches them with no call into another unit, and the kept header
// keeps only the msSpawnCtx layout the kept C reads.
// Runtime behaviour: corpus `spawnArrayJoinsAtEveryExit`, `421-spawnSleepTimer`, `425-spawnMoveListAsync`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PORTED = ["msSpawnWorkerRun", "msSpawnWorkerSettle"];

const PROGRAM = "function work(n: int32): int32 { return n * 2; }\n"
	+ "const v = await spawn(() => work(3));\nconst s = await spawn((): string => `x${work(4)}`);\nconsole.log(`${v} ${s}`);\n";

function definesCopy(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (line.startsWith("static inline ") && line.contains(` ${name}__SstdZcoreZpromiseZworkerOcms_u0(`) && line.endsWith(") {")) return true;
	}
	return false;
}

function poolC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/spawnWorkerIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZpoolOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZpromiseZpoolOcms.c";
}

test "spawnWorkerIsStd: the pool's unit holds its own copy of the run and the settle" {
	const c = poolC();
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesCopy(c, name), `${name} has no copy in the pool's unit`;
}

test "spawnWorkerIsStd: the kept thread header defines neither" {
	const kept = readFile(`${cwd()}/runtime/promise/thread.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !text.contains(` ${name}(msSpawnCtx* ctx`), `${name} is still defined by runtime/promise/thread.h`;
	assert text.contains("} msSpawnCtx;"), "the msSpawnCtx layout the kept C reads left runtime/promise/thread.h";
}
