// The thread pool's thread-destruction handlers, thread-exit arming and scheduler wake registry are
// std/core/promise/pool.cms, not runtime/promise/pool.c: the std module's C defines their C-ABI names
// and the kept C does not. Runtime behaviour: corpus `poolThreadDestructionRunsLastRegisteredFirst`,
// `spawnArrayJoinsAtEveryExit`, `exitHookTakesNull`. The await group and the await-slot pool are
// std/core/promise/awaitGroup.cms too, on every target but Windows, whose group implementation stays
// in runtime/promise/awaitGroup.c behind its guard. Runtime behaviour: corpus `asyncSpawnGroupLoopCompletes`,
// `spawnGroupDestroysSecondError`, `422-spawnTimeoutWait`.
// The combinators read a future's fields, their input array and their atomic counters in
// std/core/promise/combinator.cms, through views of the C layouts, not through shims of
// runtime/promise/combinatorMs.h. Runtime behaviour: corpus `promiseCombinatorsSettle`,
// `735-promiseAllTyped`, `promiseRaceCrossThread`.
// The then, catch and finally callbacks call the user's handler there too, inside a try. Runtime
// behaviour: corpus `promiseHandlerThrowShapes`, `rejectionReasonIsAnError`, `promiseErrorSharedByFinally`.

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

function moduleC(suffix: string, files: string[][], flags: string[] = []): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/poolIsStd/${suffix}`;
	removeAll(at);
	ensureDir(at);
	for (const file of files) writeFile(`${at}/${file[0]}`, file[1]);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", ...flags, "--output=prog"], at);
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
const GROUP_GUARD_OPEN = "#ifdef _WIN32\nmsAwaitGroup* msAwaitGroupInit";
const GROUP_GUARD_CLOSE = "#endif /* _WIN32 */";
const TIMER_PAIR = ["msAwaitGroupArmDeadline", "msAwaitGroupDisarmDeadline"];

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

test "poolIsStd: the kept await-group C defines the group only for Windows and the slot pool for no target" {
	const kept = readFile(`${cwd()}/runtime/promise/awaitGroup.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	const rest = without(text, GROUP_GUARD_OPEN, GROUP_GUARD_CLOSE);
	assert !rest.startsWith("error:"), rest;
	for (const name of GROUP) assert !definesIn(rest, name), `${name} is defined by runtime/promise/awaitGroup.c outside the Windows guard`;
	for (const name of SLOT) assert !definesIn(text, name), `${name} is still defined by runtime/promise/awaitGroup.c`;
	assert !text.contains("msSlotPool"), "the slot pool is left in runtime/promise/awaitGroup.c";
	assert !text.contains("MSOS_WASM") && !text.contains("MSOS_EMCC"), "runtime/promise/awaitGroup.c still names a wasm target";
}

test "poolIsStd: on the wasm targets the std module defines the group and the slot pool, without the deadline timer pair" {
	for (const os of ["wasm", "emcc"]) {
		const c = moduleC("ZpromiseZawaitU47roupOcms.c", SPAWN_PROGRAM, [`--os=${os}`]);
		assert !c.startsWith("error:"), c;
		for (const name of SLOT) assert definesIn(c, name), `${os}: ${name} is not defined by std/core/promise/awaitGroup.cms`;
		for (const name of GROUP) {
			if (TIMER_PAIR.includes(name)) assert !definesIn(c, name), `${os}: ${name} is defined, the timer it arms does not exist there`;
			else assert definesIn(c, name), `${os}: ${name} is not defined by std/core/promise/awaitGroup.cms`;
		}
	}
}

const COMBINATOR_SHIMS = ["msPromiseArrayCount", "msPromiseArrayAt", "msPromiseHold", "msPromiseRelease", "msPromiseSlots",
	"msPromiseSlotsZeroed", "msPromiseFreeValueOnDestroy", "msPromiseInputRejected", "msPromiseInputError", "msPromiseInputValue",
	"msPromiseCompleteEmpty", "msPromiseCellOnDestroy", "msPromiseLoadAcquire", "msPromiseExchangeAcqRel",
	"msPromiseFetchSubAcqRel", "msPromiseFetchAddAcqRel", "msPromiseVtMake", "msPromiseVtCollect", "msPromiseFirstDeliver", "msPromiseInvokeOk"];
const ALL_PROGRAM = [["prog.ms", "async function one(n: int32): Promise<int32> { return n; }\nconst all = await Promise.all([one(1), one(2)]);\nconsole.log(`${all[0] + all[1]}`);\n"]];

test "poolIsStd: the combinators read the future, the input array and their atomic counters through std views" {
	const c = moduleC("ZpromiseZcombinatorOcms.c", ALL_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of COMBINATOR_SHIMS) assert !c.contains(`${name}(`), `std/core/promise/combinator.cms still calls ${name}`;
	assert c.contains(".base.failed") && c.contains(".base.cancelled"), "a rejected input is not read from the future's base";
	assert c.contains(".base.valueDestructor = "), "the result's value destructor is not set through the future view";
	assert c.contains("_Atomic int32_t remaining;") && c.contains("_Atomic int32_t settled;"), "the shared counters are not atomic fields of the state";
	assert c.contains(".remaining)), 1, memory_order_acq_rel)"), "the last-input test is not an atomic subtract on the state's field";
	const typed = routineC(c, "msPromiseAllTyped");
	assert typed.contains(")).make(") && !typed.contains("msErr"), "the element table's make is not called through its quiet pointer in std: " + typed;
	const done = routineC(c, "allTypedInputDone__SstdZcoreZpromiseZcombinatorOcms_u0");
	assert done.contains(")).collect(") && !done.contains("msErr"), "the element table's collect is not called through its quiet pointer in std: " + done;
	const first = routineC(c, "firstInputDone__SstdZcoreZpromiseZcombinatorOcms_u0");
	assert first.contains(")).deliver(") && !first.contains("msErr"), "the first-settled table's deliver is not called through its quiet pointer in std: " + first;
}

test "poolIsStd: the kept combinator header holds none of those shims" {
	const kept = readFile(`${cwd()}/runtime/promise/combinatorMs.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of COMBINATOR_SHIMS) assert !text.contains(`${name}(`), `${name} is still in runtime/promise/combinatorMs.h`;
}

const HANDLER_SHIMS = ["msPromiseInvokeRun", "msPromiseCallError", "msPromiseCallVoid", "msPromiseThrown", "msPromiseTakeThrown"];
const ROUTINE_KEYWORDS = ["if (", "while (", "for (", "switch ("];

function opensRoutine(line: string): boolean {
	if (!line.endsWith(") {") || line.startsWith(" ") || line.startsWith("\t")) return false;
	for (const keyword of ROUTINE_KEYWORDS) if (line.startsWith(keyword)) return false;
	return true;
}

function routineC(text: string, name: string): string {
	let body = "";
	let inside = false;
	for (const line of text.split("\n")) {
		if (opensRoutine(line)) inside = line.contains(` ${name}(`);
		if (inside) body += line + "\n";
	}
	return body;
}

test "poolIsStd: the then and catch callbacks call the handler in a try and move what it threw into the output future" {
	const c = moduleC("ZpromiseZcombinatorOcms.c", ALL_PROGRAM);
	assert !c.startsWith("error:"), c;
	for (const name of HANDLER_SHIMS) assert !c.contains(`${name}(`), `std/core/promise/combinator.cms still calls ${name}`;
	const thenCb = routineC(c, "msFutureThenCb");
	const catchCb = routineC(c, "msFutureCatchCb");
	assert c.contains(".run)(") && thenCb.contains("callThenHandler__"), "the fulfilled handler's routine is not called through its cast pointer in std: " + thenCb;
	for (const body of [thenCb, catchCb]) {
		assert body.contains("if (MS_UNLIKELY(msErr)) goto __catch_"), "the handler call is not followed by the try's raise test: " + body;
		assert body.contains("msPtrWasMoved(thrown_") && body.contains("msFutureFail("), "the caught value is not moved into the output future: " + body;
		assert !body.contains("msIncRef(thrown_") && !body.contains("msFutureFailShared((*e_1_).output, thrown_"), "the caught value is counted again: " + body;
		const failAt = body.indexOf("msFutureFail(");
		assert !body.slice(failAt, body.indexOf("return;", failAt)).contains("msErr"), "the error flag is read between failing the output future and returning: " + body;
	}
	assert catchCb.contains(".ok)("), "a fulfilled input is not passed on through the quiet per-type pointer in std: " + catchCb;
}

test "poolIsStd: the finally callback rejects the output with what its handler threw, and otherwise forwards the input's result" {
	const c = moduleC("ZpromiseZcombinatorOcms.c", ALL_PROGRAM);
	assert !c.startsWith("error:"), c;
	const finallyCb = routineC(c, "msFutureFinallyCb");
	assert finallyCb.contains(".settledFn)("), "the finally handler is not called through its cast pointer in std: " + finallyCb;
	assert finallyCb.contains("if (MS_UNLIKELY(msErr)) goto __catch_"), "the handler call is not followed by the try's raise test: " + finallyCb;
	assert finallyCb.contains("msPtrWasMoved(thrown_") && finallyCb.contains("msFutureFail("), "what the handler threw is not moved into the output future: " + finallyCb;
	assert !finallyCb.contains("msIncRef(thrown_"), "the caught value is counted again: " + finallyCb;
	const failAt = finallyCb.indexOf("msFutureFail(");
	assert !finallyCb.slice(failAt, finallyCb.indexOf("return;", failAt)).contains("msErr"), "the error flag is read between failing the output future and returning: " + finallyCb;
	assert finallyCb.lastIndexOf("msFutureFailShared(") > failAt && finallyCb.lastIndexOf("msFutureComplete(") > failAt,
		"the input's result is not forwarded on the path without a raise: " + finallyCb;
}

test "poolIsStd: the kept combinator header holds none of the handler-call and error-flag shims" {
	const kept = readFile(`${cwd()}/runtime/promise/combinatorMs.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of HANDLER_SHIMS) assert !text.contains(`${name}(`), `${name} is still in runtime/promise/combinatorMs.h`;
}

test "poolIsStd: the pool's thread-shared counts and flags are Atomic cells, the exported pending count stays a C atomic" {
	const c = moduleC("ZpromiseZpoolOcms.c", SPAWN_PROGRAM);
	assert !c.startsWith("error:"), c;
	assert c.contains("_Atomic int32_t value;") && c.contains("_Atomic bool value;"), "busyCount, threadCount, workerCount and the two flags are not Atomic cells";
	for (const name of ["busyCount", "threadCount", "workerCount", "stealWanted", "starvedReported"]) {
		assert !c.contains(`_Atomic int32_t ${name}`) && !c.contains(`_Atomic bool ${name}`), `${name} is a bare C atomic again`;
	}
	assert c.contains("msPoolPendingCount"), "the pending count that runtime/promise/pool.c reads is not defined by the std module";
}
