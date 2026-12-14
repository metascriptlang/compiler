// The growth of the array of tasks a thread is running and the configured worker count are std/core/promise/pool.cms,
// not runtime/promise/pool.c: the std module's C defines msPoolRunsGrow and reads the build's MS_POOL_WORKERS itself.
// The kept C keeps msPoolRunQueued (it publishes the address of its stack frame in a thread-local, which the checker's
// escape rule refuses), the thread-local slots and the hooks a C compiler flag selects. Runtime behaviour: corpus
// `poolThreadDestructionRunsLastRegisteredFirst`, `asyncSpawnGroupLoopCompletes`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function poolModuleC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/poolRunsGrowIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n");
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

test "poolRunsGrowIsStd: the std module's C defines the growth and reads the configured worker count from the macro" {
	const c = poolModuleC();
	assert !c.startsWith("error:"), c;
	assert definesIn(c, "msPoolRunsGrow"), "msPoolRunsGrow is not defined by std/core/promise/pool.cms";
	assert c.contains("MS_POOL_WORKERS"), "std/core/promise/pool.cms does not read MS_POOL_WORKERS";
	assert !c.contains("msPoolConfiguredWorkers("), "std/core/promise/pool.cms still calls msPoolConfiguredWorkers";
}

test "poolRunsGrowIsStd: the kept pool C holds neither" {
	const kept = readFile(`${cwd()}/runtime/promise/pool.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	assert !definesIn(text, "msPoolRunsGrow"), "msPoolRunsGrow is still defined by runtime/promise/pool.c";
	assert !text.contains("msPoolConfiguredWorkers"), "msPoolConfiguredWorkers is still in runtime/promise/pool.c";
	assert text.contains("msPoolRunsGrow();"), "msPoolRunQueued no longer grows its array through msPoolRunsGrow";
}
