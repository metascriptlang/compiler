// The Windows dispatcher (the completion-port registry, the pushes, the drains, the loop turn) is
// std/core/promise/loopIocp.cms, and runtime/promise/dispatchFull.c no longer exists. The program is
// emitted for the Windows target, so the pin reads the same C on every host.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const IOCP_API = ["msGetDispatcher", "msEnsureWakePipe", "msEnsureLoopChannel", "msActorWakeEventLoop", "msGetWakePipeFd",
	"msCompletionQueuePushOwned", "msCompletionQueuePushEnvRelease", "msCompletionQueuePushReleaseBatch", "msCompletionQueuePushOrphanNote",
	"msPostEnvRelease", "msDispatcherShareIocp", "msDispatcherCompleteEntry", "msCompletionQueueDrain", "msCompletionQueueDrainAll",
	"msLoopCompletionQueue", "msWorkerLoopPump", "msWorkerLoopPending", "msWorkerTimerDelayMs", "msDispatcherWatchIoEngine",
	"msWorkerTimers", "msWorkerTimerHeapAfter", "msIocpTurn", "msDispatcherCloseIo"];
const PROGRAM = "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nawait sleepAsync(1);\nconsole.log(`${v}`);\n";

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function unitC(suffix: string): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/dispatchIocpIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--os=windows", "--cpu=x86_64", "--emit=c", "--output=prog"], at);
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

test "dispatchIocpIsStd: the Windows completion port, its pushes, drains, pump and turn are std" {
	const c = unitC("ZpromiseZloopU49ocpOcms.c");
	assert !c.startsWith("error:"), c;
	for (const name of IOCP_API) assert definesIn(c, name), `${name} is not defined by std/core/promise/loopIocp.cms`;
	assert c.contains("struct msWorkerLoopPort {"), "the worker port is not the module's own struct";
	assert c.contains("GetQueuedCompletionStatusEx("), "the module does not read the completion port";
}

test "dispatchIocpIsStd: no call of the IOCP module tests the error flag, as no call of the C did" {
	const c = unitC("ZpromiseZloopU49ocpOcms.c");
	assert !c.startsWith("error:"), c;
	assert !c.contains("MS_UNLIKELY(msErr)"), "a push, drain or wake in the IOCP module tests msErr: a message queued while a thrown error is in flight is dropped";
}

test "dispatchIocpIsStd: the closure-env release the loops call is std, on the Windows target as on the host" {
	const c = unitC("ZpromiseZloopOcms.c");
	assert !c.startsWith("error:"), c;
	assert definesIn(c, "msReleaseEnvOnLoop"), "msReleaseEnvOnLoop is not defined by std/core/promise/loop.cms";
}

test "dispatchIocpIsStd: runtime/promise/dispatchFull.c holds no code" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	assert !text.contains("_WIN32") && !text.contains("msReleaseEnvOnLoop") && !text.contains("#include"), "runtime/promise/dispatchFull.c holds code again";
}
