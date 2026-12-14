// The routines that raise a failed future in its reader, drop its error and return what a call lent into it are
// std/core/promise/future.cms, not runtime/core/system.c: the std module's C defines their C-ABI names and the kept C does
// not. Runtime behaviour: corpus `awaitPromiseTwice`, `promiseErrorSharedByFinally`, `rejectionReasonIsAnError`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const MOVED = ["msFutureRaiseFrom", "msFutureDropError", "msFutureReturnLent"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function futureModuleC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/futureFailureIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "async function fail(n: int32): Promise<int32> { if (n > 0) throw new Error(\"no\"); return n; }\nasync function main(): Promise<void> {\n\ttry { await fail(1); } catch (e) { console.log(\"caught\"); }\n}\nawait main();\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZpromiseZfutureOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZpromiseZfutureOcms.c";
}

test "futureFailureIsStd: the std module's C defines the raise, the error drop and the lent return" {
	const c = futureModuleC();
	assert !c.startsWith("error:"), c;
	for (const name of MOVED) assert definesIn(c, name), `${name} is not defined by std/core/promise/future.cms`;
}

test "futureFailureIsStd: the kept system C defines none of them" {
	const kept = readFile(`${cwd()}/runtime/core/system.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of MOVED) assert !text.contains(name), `${name} is still in runtime/core/system.c`;
}
