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

function moduleC(suffix: string, files: string[][]): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/dispatchLoopIsStd/${suffix}`;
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

test "dispatchLoopIsStd: the std module's C defines the ring and the waits" {
	const c = moduleC("ZpromiseZdispatchOcms.c", [["prog.ms", "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n"]]);
	assert !c.startsWith("error:"), c;
	for (const name of PORTED) assert definesIn(c, name), `${name} is not defined by std/core/promise/dispatch.cms`;
}

test "dispatchLoopIsStd: the kept dispatcher C defines none of them" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PORTED) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
}

test "dispatchLoopIsStd: the module-queue lock is a Locked gate of std/core/promise/moduleEval.cms" {
	const c = moduleC("ZpromiseZmoduleU45valOcms.c", [["prog.ms", "const m = await import(\"./lazy\");\nconsole.log(`${m.hi()}`);\n"], ["lazy.ms", "export function hi(): string { return \"hi\"; }\n"]]);
	assert !c.startsWith("error:"), c;
	assert c.contains("msLockedAcquire(queueGate__"), "moduleEval.cms does not take its queue gate";
	assert c.contains("msLockedRelease(queueGate__"), "moduleEval.cms does not release its queue gate";
	const kept = readFile(`${cwd()}/runtime/promise/moduleEvalMs.h`);
	assert kept.ok;
	assert !(kept.ok ? kept.value : "").contains("msTicketLock"), "runtime/promise/moduleEvalMs.h still holds a ticket lock";
}

const IO_ACCOUNTING = ["msWorkerIoPending", "msSettleWorkerWork"];
const IO_ACCOUNTING_THREAD_LOCALS = ["msWorkerTakenWork", "msWorkerIoStarted", "msWorkerIoDone"];
const DISPATCH_PROGRAM = [["prog.ms", "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n"]];

function definesThreadLocal(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.startsWith("MS_THREAD_LOCAL ") && line.endsWith(` ${name};`)) return true;
	}
	return false;
}

test "dispatchLoopIsStd: the worker io accounting is std, its counters are the module's thread-locals" {
	const c = moduleC("ZpromiseZdispatchOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of IO_ACCOUNTING) assert definesIn(c, name), `${name} is not defined by std/core/promise/dispatch.cms`;
	for (const name of IO_ACCOUNTING_THREAD_LOCALS) assert definesThreadLocal(c, name), `${name} is not a thread-local defined by std/core/promise/dispatch.cms`;
}

test "dispatchLoopIsStd: the kept dispatcher C defines none of the worker io accounting" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of IO_ACCOUNTING) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	for (const name of IO_ACCOUNTING_THREAD_LOCALS) assert !definesThreadLocal(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	assert !text.contains("tlWorkerIoOps") && !text.contains("tlWorkerIoDone") && !text.contains("gWorkerTakenWork"), "a static copy of a counter is left in runtime/promise/dispatchFull.c";
}

const TIMER_API = ["msProcessTimersIn", "msProcessTimers", "msNextTimerDelayMs", "msTimerFiresHere", "msSleepAsync", "msArmGroupTimer",
	"msSetTimeout", "msSetInterval", "msTimerCancelId", "msClearTimeout", "msClearInterval", "msMainTimersLive", "msTimersDestroyMain"];
const TIMER_KEPT_ABSENT = ["msTimerHeapGrow", "msTimerSiftUp", "msTimerSiftDown", "msTimerPush", "msTimerPop", "msTimerDelayFrom", "msTimerArm",
	"msTimerStampActor", "msArmTimer", "msCancelTimerIn", "msCancelTimer"];

test "dispatchLoopIsStd: the timer heap and the arm, cancel and sleep API are std, behind the ticket lock of the module" {
	const c = moduleC("ZpromiseZdispatchOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of TIMER_API) assert definesIn(c, name), `${name} is not defined by std/core/promise/dispatch.cms`;
	assert c.contains("msTicketLockAcquire((&(timerLock__"), "dispatch.cms does not take its timer lock";
	assert c.contains("msTicketLockRelease((&(timerLock__"), "dispatch.cms does not release its timer lock";
}

test "dispatchLoopIsStd: the kept dispatcher C defines no timer and holds no timer state" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of TIMER_API) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	for (const name of TIMER_KEPT_ABSENT) assert !definesIn(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	assert !text.contains("gTimers") && !text.contains("gTimerLock") && !text.contains("gTimerSeq"), "a timer global is left in runtime/promise/dispatchFull.c";
}

test "dispatchLoopIsStd: the timer id counter is an Atomic cell" {
	const c = moduleC("ZpromiseZdispatchOcms.c", [["prog.ms", "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nconsole.log(`${v}`);\n"]]);
	assert !c.startsWith("error:"), c;
	assert c.contains("_Atomic int64_t value;"), "timerSeq is not an Atomic<int64> cell";
	assert !c.contains("_Atomic int64_t timerSeq"), "timerSeq is a bare C atomic again";
}
