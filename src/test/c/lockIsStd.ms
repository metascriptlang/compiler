// The ticket lock of a Locked<T> cell is std/core/promise/locked.cms, not runtime/promise/locked.h: the std
// module's C takes the tickets with the memory orders the header's builtins had, and the header keeps the
// futex, cpu-relax and atomic macros that awaitGroup.h and runtime/core/system.c still call.
// Runtime behaviour: corpus `lockedSharedCounter`, `paralockNested`; instructions and contention: docs/STD-PORTS.md.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const PROGRAM = "const g: Locked<int32> = new Locked<int32>(0);\nlockedUpdate(g, (v: int32): int32 => v + 1);\nconsole.log(`${lockedRead(g, (v: int32): int32 => v)}`);\n";

function programC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/lockIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, PROGRAM);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("progOms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending progOms.c";
}

function bodyOf(c: string, name: string): string {
	let inside = false;
	let body = "";
	for (const line of c.split("\n")) {
		if (!inside && line.startsWith("static inline ") && line.contains(` ${name}`) && line.endsWith(") {")) inside = true;
		if (inside) {
			body += line + "\n";
			if (line == "}") return body;
		}
	}
	return "";
}

function count(text: string, part: string): int32 {
	return text.split(part).length - 1;
}

const SEQ = "MemoryOrder__SstdZatomicZindexOms_SequentiallyConsistent)";
const RELAXED = "MemoryOrder__SstdZatomicZindexOms_Relaxed)";

test "lockIsStd: the std module takes and passes the ticket with the header's memory orders" {
	const c = programC();
	assert !c.startsWith("error:"), c;
	const acquire = bodyOf(c, "ticketAcquire__SstdZcoreZpromiseZlockedOcms");
	assert acquire != "", "std/core/promise/locked.cms does not define ticketAcquire";
	assert count(acquire, "Atomic_fetchAdd_") == 1 && count(acquire, `${SEQ};`) == 2, "the ticket is not one seq_cst fetch_add and one seq_cst nowServing load";
	assert count(acquire, "msFutexWait(") == 1 && count(acquire, "msCpuRelax();") == 1, "the park or the relax is missing from ticketAcquire";
	const release = bodyOf(c, "ticketRelease__SstdZcoreZpromiseZlockedOcms");
	assert release != "", "std/core/promise/locked.cms does not define ticketRelease";
	assert count(release, "Atomic_load_") == 3 && count(release, "Atomic_store_") == 1 && count(release, SEQ) == 4, "release is not seq_cst on its three loads and its store";
	assert release.contains("msFutexWakeAll("), "release does not wake the parked waiters";
}

test "lockIsStd: the holder is relaxed, as the header's __ATOMIC_RELAXED accesses were" {
	const c = programC();
	assert !c.startsWith("error:"), c;
	const acquire = bodyOf(c, "acquireAt__SstdZcoreZpromiseZlockedOcms");
	const release = bodyOf(c, "releaseAt__SstdZcoreZpromiseZlockedOcms");
	const held = bodyOf(c, "heldHere__SstdZcoreZpromiseZlockedOcms");
	assert acquire != "" && release != "" && held != "", "std/core/promise/locked.cms does not define the holder bookkeeping of the Locked entry points";
	assert c.contains("lockedAcquire_") && c.contains("lockedRelease_") && c.contains("lockedHeldHere_"), "the program does not reach the Locked entry points of std/core/promise/locked.cms";
	assert count(acquire, `${RELAXED};`) == 1 && count(release, `${RELAXED};`) == 1 && count(held, `${RELAXED};`) == 1, "the holder is not one relaxed access per entry point";
	assert !c.contains("msLockedAcquire(") && !c.contains("msLockedHeldHere(") && !c.contains("msLockedRelease("), "the program still calls the header's entry points";
}

test "lockIsStd: the header keeps no ticket lock and no entry point" {
	const kept = readFile(`${cwd()}/runtime/promise/locked.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const gone of ["msTicketLock", "msLockedAcquire", "msLockedRelease", "msLockedHeldHere", "msLockedSelf", "msAtomicFetchAdd", "msAtomicStore"]) assert !text.contains(gone), `runtime/promise/locked.h still holds ${gone}`;
	for (const kept2 of ["msFutexWait", "msFutexWakeAll", "msFutexWaitUs", "msCpuRelax", "msAtomicLoad"]) assert text.contains(kept2), `runtime/promise/locked.h lost ${kept2}, which awaitGroup.h or runtime/core/system.c calls`;
	const system = readFile(`${cwd()}/runtime/core/system.h`);
	assert system.ok && !(system.ok ? system.value : "").contains("msLockedAcquire"), "runtime/core/system.h still stubs the entry points";
}
