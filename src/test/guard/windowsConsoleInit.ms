// A Windows build sets stdin, stdout and stderr to binary mode in the console module's init and takes the
// line lock from the OS: no runtime C holds either, so a lone `\n` stays `\n` and println serializes.
// RED MEANS the line lock is a module variable instead of a const Locked gate, the binary-mode
// constructor or msLineLock moved back into runtime C, or the console module stopped taking the
// lock around a line.
import { cwd, env, execFileResult } from "std/process";
import { ensureDir, readFile, removeAll, writeFile } from "std/fs";

const root = cwd();
const compilerEnv = env.get("MSC");
const compiler = compilerEnv != "" ? compilerEnv : `${root}/msc`;
const dir = `${root}/out/guardWindowsConsoleInit`;
removeAll(dir);
if (!ensureDir(dir).ok || !writeFile(`${dir}/main.ms`, "console.log(\"hello\");\n").ok) {
	throw new Error(`cannot prepare ${dir}`);
}
const built = execFileResult(compiler, ["build", "main.ms", "--os=windows", "--emit=c"], dir);
if (!built.started || built.exitCode != 0) {
	throw new Error(`windows emit failed: ${built.output}${built.errorOutput}`);
}
const emitted = readFile(`${dir}/out/debug/SstdZcoreZsystemZconsoleOcms.c`);
if (!emitted.ok) throw new Error("the console module's C was not emitted");
const c = emitted.value;
for (const wanted of [
	"_setmode(_fileno(stdin), _O_BINARY);",
	"_setmode(_fileno(stdout), _O_BINARY);",
	"_setmode(_fileno(stderr), _O_BINARY);",
	"msLockedAcquire(",
	"msLockedRelease(",
]) {
	if (!c.includes(wanted)) throw new Error(`console module C lacks ${wanted}`);
}
if (c.includes("SRWLOCK")) throw new Error("the line lock is a module variable again, not a Locked gate");
if (c.includes("msLineLockTake") || c.includes("msLineLockRelease")) {
	throw new Error("the console module still calls the runtime C line lock");
}
const runtimeC = readFile(`${root}/runtime/core/system.c`);
if (!runtimeC.ok || runtimeC.value.includes("msLineLock") || runtimeC.value.includes("_O_BINARY")) {
	throw new Error("runtime/core/system.c still holds the line lock or the binary-mode constructor");
}
console.log("GUARD-OK");
