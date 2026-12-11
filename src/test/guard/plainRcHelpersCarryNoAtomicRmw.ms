// An rc operation on a header nothing shares is a plain load and store; only the SHARE helpers
// (msAtomicIncRef, msAtomicDecRefIsLast) keep a read-modify-write, and the collector's colour and count code (msOrcCollect) is plain.
// Law: paper/ULTRALOCK.md M3 ("Every rc op is plain except on an Arc/Locked header").
//
// WHY MACHINE CODE: `rc` is `_Atomic`, so `+=` and `fetch_sub` on it compile to a seq_cst RMW
// (ldaddal on arm64, lock add on x86-64) while the C reads as plain; the emitted-name guards
// (refArrayElementFamily) cannot see that. The fixture's helper bodies are compiled with
// `msc cc -O2 -S`, the bundle clang msc builds with (with the emitted std/core/system/drc units for msOrcCollect and
// msRootsAdoptOrphans), for the host and for x86-64
// and scanned for atomic instructions.
//
// RED MEANS an owner helper in runtime/drc.h went back to `+=`, `-=`, `|=`, `atomic_fetch_*` or a
// seq_cst store on `rc`, or a SHARE helper lost its RMW. Compiler under test: $MSC, else `./msc`;
// the runtime read is the one beside it. A host whose clang has no ThreadSanitizer (LLVM has none for
// Windows) prints GUARD-SKIP after the assembly checks pass, which the runner reports as unscored.

import { execFileResult, cwd, exit, env, platform } from "std/process";
import { removeAll, ensureDir, readFile, writeFile, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const mscDir = msc.substring(0, msc.lastIndexOf("/"));
const runtimeRoot = mscDir != "" && exists(`${mscDir}/runtime/drc.h`) ? mscDir : root;
const dir = `${root}/out/guardPlainRc`;
const owners = ["rcPinOwnerInc", "rcPinOwnerDec", "rcPinOwnerOrcInc", "rcPinOwnerOrcDec", "rcPinOwnerMark", "rcPinIsAscii"];
const shares = ["rcPinShareInc", "rcPinShareDec"];
const targets = platform == "darwin" ? [["host", ""], ["x86_64", "--os=linux --cpu=x86_64"]] : [["host", ""]];
const lockCall = platform == "windows" ? "AcquireSRWLockExclusive" : "pthread_mutex_lock";
const atomicMarks = ["ldadd", "ldclr", "ldset", "ldeor", "swp", "ldaxr", "ldxr", "stlxr", "stxr", "stlr", "cas", "ldar", "dmb", "lock", "xchg", "xadd", "cmpxchg", "mfence"];

let failed = 0;

function report(msg: string): void {
	console.log(`GUARD-FAIL ${msg}`);
	failed = failed + 1;
}

function body(listing: string, name: string): string {
	let out = "";
	let inside = false;
	for (const line of listing.split("\n")) {
		const t = line.trim();
		if (t.startsWith(`_${name}:`) || t.startsWith(`${name}:`)) {
			inside = true;
			continue;
		}
		if (!inside) continue;
		if (t.startsWith(".cfi_endproc") || t.startsWith(".size") || t.includes("-- End function")) break;
		if (!t.startsWith(".") && !t.startsWith(";") && !t.startsWith("#")) out += `${t}\n`;
	}
	return out;
}

function atomicIn(text: string): string {
	for (const line of text.split("\n")) {
		for (const mark of atomicMarks) {
			if (line.startsWith(mark)) return line;
		}
	}
	return "";
}
function listingOf(cell: string, label: string, flag: string, source: string, name: string): string {
	const args = ["cc", "-O2", "-std=c11", "-S", "-D_GNU_SOURCE", `-I${runtimeRoot}`, `-I${runtimeRoot}/runtime`, source, "-o", `${cell}/${name}.s`];
	if (flag != "") for (const f of flag.split(" ")) args.push(f);
	const built = execFileResult(msc, args, cell);
	if (built.exitCode != 0) {
		report(`${label}: msc cc failed on ${name}: ${built.output}${built.errorOutput}`);
		return "";
	}
	const read = readFile(`${cell}/${name}.s`);
	return read.ok ? read.value : "";
}

// The collector, the root registry and the orphan-roots lock are std/core/system/drc modules: emit a program's C
// once, then compile the unit of the named module.
function drcUnitListing(cell: string, label: string, unit: string): string {
	const probe = `${cell}/drcUnits`;
	if (!exists(`${probe}/main.ms`)) {
		ensureDir(probe);
		writeFile(`${probe}/main.ms`, "console.log(1);\n");
		const built = execFileResult(msc, ["build", "main.ms", "--release", "--emit=c"], probe);
		if (built.exitCode != 0) {
			report(`${label}: the drc unit probe did not emit: ${built.output}${built.errorOutput}`);
			return "";
		}
	}
	const source = `${probe}/out/release/SstdZcoreZsystemZdrcZ${unit}Ocms.c`;
	if (exists(source)) return listingOf(cell, label, "", source, unit);
	report(`${label}: no emitted C unit for std/core/system/drc/${unit}`);
	return "";
}

for (const [label, flag] of targets) {
	const cell = `${dir}/${label}`;
	removeAll(cell);
	ensureDir(cell);
	const helpers = listingOf(cell, label, flag, `${root}/src/test/guard/fixtures/rcHelperShapes.c`, "shapes");
	for (const name of owners) {
		const text = body(helpers, name);
		if (text == "") report(`${label}: ${name} not found in the assembly`);
		else if (atomicIn(text) != "") report(`${label}: ${name} has an atomic instruction: ${atomicIn(text)}`);
	}
	for (const name of shares) {
		const text = body(helpers, name);
		if (text == "") report(`${label}: ${name} not found in the assembly`);
		else if (atomicIn(text) == "") report(`${label}: ${name} lost its read-modify-write`);
	}
	if (flag == "") {
		const collector = body(drcUnitListing(cell, label, "collect"), "msOrcCollect");
		if (collector == "") report(`${label}: msOrcCollect not found in the assembly`);
		else if (atomicIn(collector) != "") report(`${label}: msOrcCollect has an atomic instruction: ${atomicIn(collector)}`);
		else if (collector.includes(lockCall) || collector.includes("msOrphanRootsAcquire")) report(`${label}: msOrcCollect takes the orphan-roots lock`);
		const adoption = body(drcUnitListing(cell, label, "registry"), "msRootsAdoptOrphans");
		if (adoption == "") report(`${label}: msRootsAdoptOrphans not found in the assembly`);
		else if (!adoption.includes("msOrphanRootsAcquire")) report(`${label}: msRootsAdoptOrphans lost the lock that hands roots across threads`);
		const acquire = body(drcUnitListing(cell, label, "lock"), "msOrphanRootsAcquire");
		if (acquire == "") report(`${label}: msOrphanRootsAcquire not found in the assembly`);
		else if (!acquire.includes(lockCall)) report(`${label}: msOrphanRootsAcquire takes no ${lockCall}`);
	}
}

const probeDir = `${dir}/race`;
removeAll(probeDir);
ensureDir(probeDir);
function clangHasTsan(): boolean {
	writeFile(`${probeDir}/empty.c`, "int main(void) { return 0; }\n");
	return execFileResult("clang", ["-fsanitize=thread", `${probeDir}/empty.c`, "-o", `${probeDir}/empty`], probeDir).exitCode == 0;
}

let raceUnscored = "";
const probeBuilt = execFileResult("clang", ["-O1", "-std=c11", "-pthread", "-fsanitize=thread", "-DRC_RACE_PROBE_MAIN", `-I${runtimeRoot}`, `-I${runtimeRoot}/runtime`, `${root}/src/test/guard/fixtures/rcRaceProbe.c`, "-o", `${probeDir}/probe`], probeDir);
if (probeBuilt.exitCode != 0) {
	if (clangHasTsan()) report(`race probe: clang failed: ${probeBuilt.output}${probeBuilt.errorOutput}`);
	else raceUnscored = "the race probe needs ThreadSanitizer, which this host's clang lacks for its target";
} else {
	const probeRun = execFileResult(`${probeDir}/probe`, [], probeDir);
	if (!`${probeRun.output}${probeRun.errorOutput}`.includes("ThreadSanitizer: data race")) report("race probe: two threads on msIncRef of one cell raised no TSan report, so owner races are invisible to TSan");
}

if (failed > 0) exit(1);
console.log(raceUnscored != "" ? `GUARD-SKIP ${raceUnscored}` : "GUARD-OK");
