// The pool names of --os=wasm and --os=emcc are std/core/promise/poolSingle.cms, not a block of runtime/promise/pool.c:
// the std module's C defines them and the kept file defines none. --hcr is refused for both targets
// (toolchain: "does not supply HCR startup"; compile: "no per-module image adapter"), so no unit copies a name kept C calls.
// Runtime behaviour: a spawn program built --os=wasm prints its result under wasmtime.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const STUBS = ["msPoolSubmit", "msPoolRunEdge", "msPoolCompensate", "msPoolCompensateEnd", "msPoolFrameSwap", "msPoolRunningPeek", "msPoolSparesPeek", "msPoolUnwound", "msFutureEdgeAll", "msFutureEdgeSettle", "msFutureEdgeAwait", "msFutureWaitsOn", "msPoolBusyDec", "msPoolBusyInc", "msPoolPendingPeek", "msPoolThreadPeek", "msPoolSetWorkerCount", "msPoolPendingAdd"];

const PROGRAM = "function work(n: int32): int32 { return n * 2; }\nconst v = await spawn(() => work(3));\nconsole.log(`${v}`);\n";

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function moduleC(os: string): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/poolSingleIsStd-${os}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, `--os=${os}`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZpoolU53ingleOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZpromiseZpoolU53ingleOcms.c";
}

function missing(os: string): string {
	const c = moduleC(os);
	if (c.startsWith("error:")) return c;
	for (const name of STUBS) if (!definesIn(c, name)) return `${name} is not defined by std/core/promise/poolSingle.cms on ${os}`;
	if (!c.contains("MS_THREAD_LOCAL MS_BOOL msIsPoolWorker;")) return `msIsPoolWorker is not a thread-local of poolSingle.cms on ${os}`;
	if (!c.contains("MS_THREAD_LOCAL int32_t msPoolWorkerSchedId;")) return `msPoolWorkerSchedId is not a thread-local of poolSingle.cms on ${os}`;
	return "";
}

test "poolSingleIsStd: --os=wasm takes the pool names from the std module" {
	const gap = missing("wasm");
	assert gap == "", gap;
}

test "poolSingleIsStd: --os=emcc takes the pool names from the std module" {
	const gap = missing("emcc");
	assert gap == "", gap;
}

test "poolSingleIsStd: the kept pool.c defines none of them" {
	const kept = readFile(`${cwd()}/runtime/promise/pool.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	assert !text.contains("#if defined(MSOS_WASM)"), "pool.c still has a wasm block";
	assert !text.contains("void msPoolSubmit(") && !text.contains("msPoolBusyInc(void)"), "pool.c still defines the single-thread stubs";
}
