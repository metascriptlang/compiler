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

function callsWith(text: string, fn: string, arg: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(fn) && line.contains(arg)) return true;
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
	assert callsWith(c, "lockedAcquire_", "(queueGate__"), "moduleEval.cms does not take its queue gate";
	assert callsWith(c, "lockedRelease_", "(queueGate__"), "moduleEval.cms does not release its queue gate";
	const kept = readFile(`${cwd()}/runtime/promise/moduleEvalMs.h`);
	assert kept.ok;
	assert !(kept.ok ? kept.value : "").contains("msTicketLock"), "runtime/promise/moduleEvalMs.h still holds a ticket lock";
}

const IO_ACCOUNTING = ["msWorkerIoPending", "msSettleWorkerWork"];
const IO_ACCOUNTING_THREAD_LOCALS = ["msWorkerTakenWork"];
const DISPATCH_PROGRAM = [["prog.ms", "function work(): int32 { return 1; }\nconst v = await spawn(() => work());\nawait sleepAsync(1);\nconsole.log(`${v}`);\n"]];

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
	for (const name of ["msWorkerIoStarted", "msWorkerIoDone"]) assert !definesThreadLocal(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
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
	assert c.contains("ticketAcquire__SstdZcoreZpromiseZlockedOcms_u0((&(timerLock__"), "dispatch.cms does not take its timer lock";
	assert c.contains("ticketRelease__SstdZcoreZpromiseZlockedOcms_u0((&(timerLock__"), "dispatch.cms does not release its timer lock";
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

const LOOP_API = ["msSetActorPollHook", "msSetActorIdleHook", "msSetActorParkReadyHook", "msSetActorIdleCap", "msIsLoopThread",
	"msTryClaimLoopThread", "msClaimLoopThread", "msSettleWorkerIo", "msIoOpsAdd", "msWorkerEnginePoll", "msGetDispatcher", "msHasDispatcher",
	"msGetDispatcherSelectorFd", "msLoopHasReadyWork", "msAdjustTimeout", "msRunOnce", "msMainLoopIdle", "msDestroyDispatcher"];
const LOOP_THREAD_LOCALS = ["msLoopDispatcher", "msLoopOwnWoken", "msWorkerIoStarted", "msWorkerIoDone"];
const WINDOWS_HALF = "/* ===== Platform-Specific Cross-Thread Signaling ===== */";

test "dispatchLoopIsStd: the loop's hooks, loop claim, run-once, get and destroy are std, its thread-locals the module's" {
	const c = moduleC("ZpromiseZloopOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of LOOP_API) assert definesIn(c, name), `${name} is not defined by std/core/promise/loop.cms`;
	for (const name of LOOP_THREAD_LOCALS) assert definesThreadLocal(c, name), `${name} is not a thread-local defined by std/core/promise/loop.cms`;
}

test "dispatchLoopIsStd: the kept dispatcher C defines none of the loop and holds no loop state" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	const split = text.indexOf(WINDOWS_HALF);
	assert split >= 0, "the Windows half marker moved";
	const shared = text.slice(0, split);
	for (const name of LOOP_API) assert !definesIn(shared, name), `${name} is still defined outside the Windows half of runtime/promise/dispatchFull.c`;
	for (const name of LOOP_THREAD_LOCALS) assert !definesThreadLocal(text, name), `${name} is still defined by runtime/promise/dispatchFull.c`;
	for (const left of ["msActorPollHook", "msActorIdleHook", "msActorParkReadyHook", "msActorIdleCapMs", "msLoopThread", "gWorkerIoOps", "msMainIoOps", "msIoEnginePollFn", "msIoEngineFd", "gDispatcher", "tlOwnLoopWoken", "tlWorkerChannel"]) {
		assert !text.contains(left), `${left} is left in runtime/promise/dispatchFull.c`;
	}
}

test "dispatchLoopIsStd: the idle cap, the loop claim and the worker io count are Atomic cells" {
	const c = moduleC("ZpromiseZloopOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	assert c.contains("_Atomic int32_t value;"), "no Atomic<int32> cell in std/core/promise/loop.cms";
	assert c.contains("_Atomic int64_t value;"), "loopThread is not an Atomic<int64> cell";
	assert !c.contains("_Atomic int32_t actorIdleCapMs") && !c.contains("_Atomic int32_t workerIoOps"), "a cell is a bare C atomic again";
}

const CHANNEL_API = ["msEnsureWakePipe", "msLoopCompletionQueue", "msWorkerTimers", "msWorkerTimerHeapAfter", "msCompletionQueuePushOwned",
	"msCompletionQueuePushReleaseBatch", "msCompletionQueuePushOrphanNote", "msCompletionQueuePushEnvRelease", "msPostEnvRelease", "msGetWakePipeFd",
	"msActorWakeEventLoop", "msCompletionQueueDrain", "msCompletionQueueDrainAll", "msWorkerLoopPending", "msWorkerLoopPump", "msWorkerTimerDelayMs",
	"msDispatcherWatchIoEngine", "msDispatcherCloseIo"];

test "dispatchLoopIsStd: the loop channel, its pushes, wake pipe, drains and pump are std, the channel thread-local the module's" {
	const c = moduleC("ZpromiseZloopU43hannelOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of CHANNEL_API) assert definesIn(c, name), `${name} is not defined by std/core/promise/loopChannel.cms`;
	assert definesThreadLocal(c, "msLoopWorkerChannel"), "msLoopWorkerChannel is not a thread-local defined by std/core/promise/loopChannel.cms";
	assert c.contains("struct msLoopChannel {"), "the channel is not the module's own struct";
	assert c.contains("pthread_once("), "the channel is not opened once";
}

test "dispatchLoopIsStd: the channel's own-loop test is inline, with no call to msIsLoopThread" {
	const c = moduleC("ZpromiseZloopU43hannelOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	assert !c.contains("msIsLoopThread("), "the channel module calls msIsLoopThread out of line";
	assert c.contains("lockedSelf__SstdZcoreZpromiseZlockedOcms_u0()"), "the channel module does not compare the loop thread inline";
}

test "dispatchLoopIsStd: no call of the channel module tests the error flag, as no call of the C did" {
	const c = moduleC("ZpromiseZloopU43hannelOcms.c", DISPATCH_PROGRAM);
	assert !c.startsWith("error:"), c;
	assert !c.contains("MS_UNLIKELY(msErr)"), "a push, drain or wake in the channel module tests msErr: a message queued while a thrown error is in flight is dropped";
}

function callsWithoutFlagTest(c: string, name: string): boolean {
	const lines = c.split("\n");
	let seen = false;
	for (let i = 0; i < lines.length; i++) {
		if (!lines[i].contains(`${name}(`) || !lines[i].trim().startsWith(name)) continue;
		seen = true;
		if (i + 1 < lines.length && lines[i + 1].contains("MS_UNLIKELY(msErr)")) return false;
	}
	return seen;
}

test "dispatchLoopIsStd: a callback handed to C is a NoThrow parameter, with no Ptr<void> cast and no header shim, and its call tests no error flag" {
	const loopC = moduleC("ZpromiseZloopOcms.c", DISPATCH_PROGRAM);
	assert !loopC.startsWith("error:"), loopC;
	assert callsWithoutFlagTest(loopC, "msOnThreadDestruction"), "msOnThreadDestruction is not called directly, or its call tests msErr";
	const channelC = moduleC("ZpromiseZloopU43hannelOcms.c", DISPATCH_PROGRAM);
	assert !channelC.startsWith("error:"), channelC;
	assert !channelC.contains("msLoopOnce("), "the channel is opened through the msLoopOnce shim";
	assert callsWithoutFlagTest(channelC, "pthread_once"), "pthread_once is not called directly, or its call tests msErr";
	assert callsWithoutFlagTest(channelC, "msLoopNoteIoEngine"), "msLoopNoteIoEngine is not called directly, or its call tests msErr";
	const header = readFile(`${cwd()}/runtime/promise/dispatchMs.h`);
	assert header.ok;
	const headerText = header.ok ? header.value : "";
	assert !headerText.contains("msLoopOnce") && !headerText.contains("msLoopChannelInit"), "runtime/promise/dispatchMs.h still holds the msLoopOnce shim";
	for (const file of ["loop", "loopChannel"]) {
		const source = readFile(`${cwd()}/std/core/promise/${file}.cms`);
		assert source.ok;
		const text = source.ok ? source.value : "";
		assert !text.contains("threadDestroy as Ptr<void>") && !text.contains("poll as Ptr<void>)") && !text.contains("poll: Ptr<void>"), `std/core/promise/${file}.cms hands a callback to C as Ptr<void>`;
	}
}

test "dispatchLoopIsStd: the kept dispatcher C holds no loop channel and defines the channel names only in its Windows half" {
	const kept = readFile(`${cwd()}/runtime/promise/dispatchFull.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	const split = text.indexOf(WINDOWS_HALF);
	assert split >= 0, "the Windows half marker moved";
	const shared = text.slice(0, split);
	for (const name of CHANNEL_API) assert !definesIn(shared, name), `${name} is still defined outside the Windows half of runtime/promise/dispatchFull.c`;
	assert text.slice(split + WINDOWS_HALF.length, text.length).trim().startsWith("#ifdef _WIN32"), "the half after the marker is not the Windows half";
	assert !text.contains("/* POSIX:"), "a POSIX half is left in runtime/promise/dispatchFull.c";
	for (const left of ["msLoopChannel", "gMainChannel", "gWorkerChannels", "gQueueOnce", "gCompletionQueueInited", "msMpsc"]) {
		assert !text.contains(left), `${left} is left in runtime/promise/dispatchFull.c`;
	}
}
