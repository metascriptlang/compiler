// The held-spawn list, the await-slot settle and the spawn submits are std/core/promise/spawn.cms, not
// runtime/promise/thread.h: the std module's C defines their C-ABI names and the kept header only declares them.
// Runtime behaviour: corpus `spawnArrayJoinsAtEveryExit`, `421-spawnSleepTimer`, `425-spawnMoveListAsync`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PORTED = ["msAwaitSlotSettle", "msSpawnHeldCreate", "msSpawnHeldKeep", "msSpawnHeldSubmit", "msSpawnIntoHeldSubmit", "msSpawnHeldSettle",
	"msSpawn", "msSpawnInto", "msSpawnTaskSubmit", "msSpawnSlotSubmit"];

const PROGRAM = "function work(n: int32): int32 { return n * 2; }\n"
	+ "async function main(): Promise<void> {\n\tconst rs = [spawn(() => work(4)), spawn(() => work(5))];\n\tconsole.log(`${await Promise.all(rs)}`);\n}\n"
	+ "const v = await spawn(() => work(3));\nconsole.log(`${v}`);\nawait main();\n";

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function moduleC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/spawnHeldIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZspawnOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZpromiseZspawnOcms.c";
}

test "spawnHeldIsStd: the std module's C defines the held list and the slot settle" {
	const c = moduleC();
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesIn(c, name), `${name} is not defined by std/core/promise/spawn.cms`;
}

test "spawnHeldIsStd: the kept thread header defines none of it" {
	const kept = readFile(`${cwd()}/runtime/promise/thread.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !text.contains(`static inline void* ${name}(`) && !text.contains(`static inline void ${name}(`), `${name} is still defined by runtime/promise/thread.h`;
	assert !text.contains("msSpawnHeld;"), "the msSpawnHeld struct is still in runtime/promise/thread.h";
}
