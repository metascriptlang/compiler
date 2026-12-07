// Corpus runner — the scriptc-frame spine (msc run src/test/corpus/run.ms).
//
// Every programs/*.ms (or programs/*/main.ms) is a standalone program whose
// contract lives in its directive head:
//
//   // @maxrss: <MB>       -> RSS cells: build+run on the c and danger lanes,
//                             /usr/bin/time -l, assert exit + signal + peak RSS;
//                             plus a js cell (unless @skip-js) — same
//                             build+run+byte-compare as a parity cell, only
//                             the RSS bound stays native-only (node's heap is
//                             not comparable to C RSS)
//   // @stdout: <substr>   -> merged output must contain <substr>; every @stdout
//                             line is checked (parity programs mostly omit it)
//   // @exit: <n>          -> expected exit code (default 0)
//   // @xfail(<lane>): why -> known-fail for that lane; an XPASS is a red, so the directive goes as soon as the lane passes
//   // @serial             -> contention-sensitive (actor/spawn): its run cells
//                             execute alone, after the parallel drain
//   // @skip-js: why       -> no JS lane; the skip list is the JS backend worklist
//   // @maxrcops: <n>    -> SAN cell: rc helper calls (inc + dec, owner and SHARE)
//                             stay at or under <n>; the cell detail prints the counts
//   // @maxroots: <n>    -> SAN cell: cycle-root registrations stay at or under <n>
//   // @maxatomics(<host>) <n> -> danger cell: atomic instructions in the binary
//                             (objdump) stay at or under <n> on that host
//                             (`darwin-arm64`, `linux-x86_64`); a budgeted
//                             program without one for this host fails; record
//                             with MSCORPUS_ATOMICS_RECORD=1 (atomics/<host>/*.tsv);
//                             a toolchain change moves the count: re-record, and
//                             the tsv diff names the functions that moved
//
// Programs WITHOUT @maxrss are parity programs: run through C, Raiser and (unless
// @skip-js) JS-on-node, outputs byte-compared. No golden files.
//
// Scheduling: builds run BUILD_SLOTS-wide on the spawn pool and each finished
// binary runs in a background slot (shell `&` / a detached .bat plus sentinel
// files, so there is no PARALOCK surface in the runner itself). Builds were
// serial until the fp-keyed artifact cache stopped letting sibling msc
// processes fight over one shared std module: they swapped the .c under each
// other's cc and deleted each other's .o (cache.ms writeCSource /
// invalidateCompileCache, cc.ms compileCFile). Worker w of BUILD_SLOTS builds jobs
// w, w+BUILD_SLOTS, ... (no job has two takers: a claim file removed by two
// threads at once reports success to both on Windows, measured 2026-10-10: 8
// threads won 400 claims about 1900 times), so cell launches on the main thread never
// idle a build slot, while builds are reported IN INPUT
// ORDER, so progress lines, the tally and the parity grouping are byte-for-
// byte what the serial loop produced; only the wall clock moves. Progress
// streams to stderr unbuffered; stdout carries the final summary.
//
//   MSC=./msc msc run src/test/corpus/run.ms
//   MSCORPUS_FILTER=leak MSC=./msc msc run src/test/corpus/run.ms
//   MSCORPUS_BUILD_JOBS=N  # parallel builds     (default: CPU count)
//   MSCORPUS_JOBS=N        # parallel run slots  (default: 4, unchanged)
//
// MSCORPUS_SELFTEST=1 runs selftest/ instead of programs/: each fixture breaks one
// directive on purpose and names the red it must produce (`// @selftest-red <substr>`
// on one of its FAIL lines, or `// @selftest-red none` for a fixture that must stay green); a fixture that stays green, or that is red for another
// reason, fails the run. With MSCORPUS_SAN=1 it runs the SAN-lane fixtures in selftest-san/,
// with MSCORPUS_TSAN=1 every fixture in selftest-tsan/ (no threaded list).
//
// MSCORPUS_TSAN=1 runs the TSan lane: each program the last MSCORPUS_SAN=1 run of the
// same candidate saw start a pool thread (out/corpus/threaded.txt, keyed to the
// compiler's path and checksum and the program selection; any other list fails loud),
// built --sanitize=thread and run; pass = exit + @stdout + no ThreadSanitizer report.
//
// MSCORPUS_RAISER_CHUNKS=1 compiles each raiser cell through `--via-chunks`: one chunk per
// module, linked into the module the VM runs; its output is compared as any raiser cell's.
// MSCORPUS_RAISER_ARTIFACT=1 goes further, through `--via-artifact`: the chunks are saved as a
// program artifact and the module the VM runs is the one those bytes load back as.
//
// MSCORPUS_SAN=1 runs the SAN lane instead: every program built once
// (drc) with ASan + slab-off + the DRC ledger, asserting exit + @stdout +
// no ASan report + no DOUBLE-DESTROY + per-type ledger balance. Balance
// rule: fail iff alloc - destroy differs from the declared @ledger-slack,
// except that a program with a non-zero @exit exempts its destroy=0 rows. The
// LEDGER row carries hooks=0|1 (destroyFn present); a red row names a type
// without a destroy hook, whose destroy count is 0 by construction. @maxrss is NOT asserted under
// ASan (shadow memory inflates RSS). ASan on this platform has no leak
// sanitizer — the ledger IS the leak signal in this lane.

import {
	argv,
	cmdExists,
	env,
	exec,
	execFileCapture,
	execFileResult,
	exit,
	findOnPath,
	platform,
} from "std/process";
import { readFile, writeFile, readDir, exists, ensureDir, remove, isDir } from "std/fs";
import { writeStderr } from "std/io";
import { isNotFound } from "std/io/errors";
import { sleepAsync } from "std/core/promise";

const SELFTEST = envOr("MSCORPUS_SELFTEST", "") == "1";
const PROG_DIR = !SELFTEST ? "src/test/corpus/programs/" : envOr("MSCORPUS_SAN", "") == "1" ? "src/test/corpus/selftest-san/" : envOr("MSCORPUS_TSAN", "") == "1" ? "src/test/corpus/selftest-tsan/" : "src/test/corpus/selftest/";
const OUT_DIR = "out/corpus/";

// Windows has no POSIX shell, so every place this runner reaches for one is a
// platform fork. They are collected here rather than sprinkled through the
// code: the cell launcher (launchCell), the poll sleep, the peak-RSS reader
// and the staleness probe. The helper both forks need is wintime.c, built
// once per run — see ensureWintime.
const IS_WIN = platform == "windows";

// cmd.exe will not execute a command token written with forward slashes:
// `out/corpus/bin/x.exe` fails with "'out' is not recognized" while
// `out\corpus\bin\x.exe` runs. Redirect targets are less picky, but the whole
// path is converted so there is one rule to remember.
function winPath(p: string): string {
	return IS_WIN ? p.replaceAll("/", "\\") : p;
}

// cmd.exe has no /dev/null and does not fail softly about it: redirecting there
// aborts the command with "The system cannot find the path specified" before
// the program runs, which reads as an empty result rather than an error.
const NULLDEV = IS_WIN ? "nul" : "/dev/null";

function envOr(name: string, dflt: string): string {
	const v = env.get(name);
	return v == "" ? dflt : v;
}
// The compiler UNDER TEST — distinct from the one running this harness.
// Defaults to ./msc (the freshly built binary in the repo root) so a run right
// after a self-host build measures what was just built, together with the
// repo's own std/ and runtime/ (a compiler resolves those relative to its own
// location). Falls back to the installed msc on PATH, and MSC=<path> overrides.
// The chosen binary is printed in the header — never silent.
function resolveMsc(): string {
	const explicit = env.get("MSC");
	if (explicit != "") { return explicit; }
	// The candidate is `msc.exe` on Windows. Probing only "./msc" there finds
	// nothing and falls through to the INSTALLED compiler on PATH — the runner
	// would then silently grade a build nobody just made.
	if (IS_WIN && exists("./msc.exe")) { return "./msc.exe"; }
	if (exists("./msc")) { return "./msc"; }
	return "msc";
}
const MSC = resolveMsc();
// The same cmd.exe rule that applies to cell binaries applies to the compiler
// itself, and the default candidate is exactly the shape it rejects: a relative
// forward-slash path. `./msc.exe build …` fails with "'.' is not recognized"
// before msc ever starts, so every cell reports "build failed" for a reason
// that has nothing to do with the compiler. MSC keeps the spelling the user
// sees (header, exists() probe); MSC_CMD is the one that goes on a command line.
const MSC_CMD = IS_WIN ? "\"" + winPath(MSC) + "\"" : MSC;
const FILTER = envOr("MSCORPUS_FILTER", "");
// std/os exports cpuCount(), but importing it here fails on Windows: msc's
// header inliner does not evaluate preprocessor conditionals, so the
// POSIX-only and Apple-only includes inside runtime/os.h's #ifdef _WIN32
// #else arm get resolved anyway ('unistd.h' file not found, 'mach/mach.h'
// file not found). Probe the way the rest of this file probes its host, and
// fall back to 4 rather than guessing high.
function detectCpus(): int32 {
	if (IS_WIN) {
		const n = envOr("NUMBER_OF_PROCESSORS", "0").parseInt() as int32;
		return n > 0 ? n : 4;
	}
	const n = shellOut("getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null").parseInt() as int32;
	return n > 0 ? n : 4;
}
const CPUS: int32 = detectCpus();

// BUILD_SLOTS is derived from the core count rather than fixed: a build is
// ~90% single-threaded front-end work (graph load, check, transform,
// codegen), so one build leaves a many-core box almost idle. It stops AT the
// core count because the spawn pool has exactly that many workers -- asking
// for more only queues, it adds no concurrency -- and because every child msc
// opens a pool of its own. Measured on 16C/32T: 60 one-lane builds on a cold
// cache went 93.1s serial, 19.4s at 16, 14.8s at 32, and 48 regressed into
// build failures.
//
// RUN_SLOTS deliberately keeps its historical default of 4 for assertsRss cells,
// whole processes under measurement where @maxrss asserts a bound on one; how
// many of them share the machine is a separate axis from how many BUILDS run,
// and it should be changed on its own evidence, not as a side effect of this.
// A probe at 4 vs 16 moved the two RSS cells in the `string` subset by less
// than the run-to-run noise, so raising it looks safe -- but the corpus has 71
// @maxrss programs and that probe covered two.
function slotDefault(name: string, dflt: int32, cap: int32): int32 {
	const v = env.get(name);
	if (v != "") { return v.parseInt() as int32; }
	let n = dflt;
	if (n < 1) { n = 1; }
	if (n > cap) { n = cap; }
	return n;
}
const BUILD_SLOTS = slotDefault("MSCORPUS_BUILD_JOBS", CPUS, CPUS);
const RUN_SLOTS = slotDefault("MSCORPUS_JOBS", 4, CPUS);
const FREE_RUN_SLOTS: int32 = BUILD_SLOTS / 2 > RUN_SLOTS ? BUILD_SLOTS / 2 : RUN_SLOTS;
const SAN = envOr("MSCORPUS_SAN", "") == "1";
const TSAN = envOr("MSCORPUS_TSAN", "") == "1";
// One cell per program and no parity: the SAN and TSan lanes.
const SOLO = SAN || TSAN;
// 8M ledger-set entries: ASan quarantines freed addresses (no reuse), so the
// finalized-pointer set degrades to append-only under slab-off — the default
// 1M overflows on 3M-iteration churn programs. Overflow still aborts LOUDLY.
const SAN_PASSC = "-O0 -g -fsanitize=address -Wno-error=incompatible-pointer-types -DMS_SLAB_MAX=0 -DMS_DRC_LEDGER -DMS_LEDGER_SET_SIZE=8388608u";
// -pthread on Windows: the DRC ledger's pthread_mutex (runtime/drc.c) needs
// winpthreads linked explicitly under a mingw-targeting clang (zig cc bundles
// it implicitly, llvm-mingw and scoop's MinGW gcc do not). --stack gives the
// 16 MB main-thread stack a prepared Windows executable gets, which a named clang does not.
const SAN_PASSL = "-fsanitize=address" + (IS_WIN ? " -pthread -Wl,--stack,16777216" : "");

// The danger and san lanes ask for clang by name. That is not a preference on
// macOS — `--danger` defaults to --lto=thin and native-macOS zig + any LTO is
// rejected outright (toolchain.ms), so clang is the only vehicle that reaches
// LTO there. But a box with zig and no clang (a stock Windows install) would
// turn every one of those cells into a build failure that says nothing about
// the compiler under test. Drop the flag there instead: msc then notes
// "--danger builds without LTO for zig cc targeting windows" and the lane runs
// with -O3 minus whole-program DCE. The header prints which of the two it is,
// so a weakened lane is never silent.
// Presence on PATH is NOT the same question as "can this driver compile here".
// A stock Windows scoop install ships an MSVC-targeting clang with no MSVC and
// no MinGW headers behind it: a two-line hello.c dies before reaching generated
// code, or accepts libc headers but lacks the pthread surface used by the native
// runtime. Ask the driver the question the lane actually asks of it: compile a
// hello world with the platform headers the runtime requires.
function ccUsable(cc: string, flags: string = ""): boolean {
	if (!cmdExists(cc)) { return false; }
	const dir = OUT_DIR + "ccprobe/";
	ensureDir(dir);
	const src = dir + "probe.c";
	const bin = dir + "probe-" + cc + (flags == "" ? "" : "-flags") + (IS_WIN ? ".exe" : "");
	const threadHeader = IS_WIN ? "#include <pthread.h>\n" : "";
	writeFile(src, "#include <string.h>\n#include <stdlib.h>\n" + threadHeader + "int main(void) { return (int)strlen(\"\"); }\n");
	// A stale probe binary from an earlier run would read as success even if
	// this driver just failed, so the artifact must not pre-exist the compile.
	if (exists(bin)) { remove(bin); }
	const r = runCapture(cc + (flags == "" ? "" : " " + flags) + " " + winPath(src) + " -o " + winPath(bin));
	return r.exitCode == 0 && exists(bin);
}
// Keep the Windows-GNU resource names local: Scoop LLVM 23 ships these
// compiler-rt libraries under the MSVC filenames (measured 2026-09-30).
const SAN_SHIM = OUT_DIR + "asan-shim/";
let SAN_WIN_LIBS = "";

function sanWindowsClang(): string {
	if (!IS_WIN || !cmdExists("clang")) { return ""; }
	const res = shellOut("clang -print-resource-dir");
	if (res == "" || !isDir(res)) { return ""; }
	const libs = res + "/lib/windows/";
	const dyn = libs + "clang_rt.asan_dynamic-x86_64.lib";
	const thunk = libs + "clang_rt.asan_dynamic_runtime_thunk-x86_64.lib";
	if (!exists(dyn) || !exists(thunk)) { return ""; }
	const gnu = SAN_SHIM + "lib/x86_64-w64-windows-gnu/";
	if (!exists(gnu + "libclang_rt.asan_dynamic.dll.a")) {
		ensureDir(SAN_SHIM);
		shellOut("xcopy /E /I /Y \"" + winPath(res) + "\" \"" + winPath(SAN_SHIM) + "\"");
		if (!exists(SAN_SHIM + "include/mm_malloc.h")) { return ""; }
		ensureDir(gnu);
		shellOut("copy /Y \"" + winPath(dyn) + "\" \"" + winPath(gnu + "libclang_rt.asan_dynamic.a") + "\"");
		shellOut("copy /Y \"" + winPath(dyn) + "\" \"" + winPath(gnu + "libclang_rt.asan_dynamic.dll.a") + "\"");
		shellOut("copy /Y \"" + winPath(thunk) + "\" \"" + winPath(gnu + "libclang_rt.asan_dynamic_runtime_thunk.a") + "\"");
		if (!exists(gnu + "libclang_rt.asan_dynamic.dll.a")) { return ""; }
	}
	const flags = "--target=x86_64-w64-mingw32 -resource-dir " + winPath(SAN_SHIM.endsWith("/") ? SAN_SHIM.slice(0, SAN_SHIM.length - 1) : SAN_SHIM);
	const pdir = OUT_DIR + "asanprobe/";
	ensureDir(pdir);
	writeFile(pdir + "uaf.c", "int main(void){int a[4]={0};int*p=a;{int b[4]={1,2,3,4};p=b;}return p[3];}\n");
	const bin = pdir + "uaf" + (IS_WIN ? ".exe" : "");
	if (exists(bin)) { remove(bin); }
	const cr = runCapture("clang " + flags + " -fsanitize=address -pthread " + winPath(pdir + "uaf.c") + " -o " + winPath(bin));
	if (cr.exitCode != 0 || !exists(bin)) { return ""; }
	shellOut("copy /Y \"" + winPath(libs + "clang_rt.asan_dynamic-x86_64.dll") + "\" \"" + winPath(pdir) + "\"");
	const cleanSrc = pdir + "control.c";
	const cleanBin = pdir + "control.exe";
	writeFile(cleanSrc, "#include <stdio.h>\nint main(void){volatile int a[2]={20,22};printf(\"asan-control=%d\\n\",a[0]+a[1]);return 0;}\n");
	if (exists(cleanBin)) { remove(cleanBin); }
	const cleanBuild = runCapture("clang " + flags + " -fsanitize=address -pthread " + winPath(cleanSrc) + " -o " + winPath(cleanBin));
	if (cleanBuild.exitCode != 0 || !exists(cleanBin)) { return ""; }
	const cleanRun = runCapture(winPath(cleanBin));
	if (cleanRun.exitCode != 0 || cleanRun.output.trim() != "asan-control=42") { return ""; }
	const rr = runCapture(winPath(bin));
	if (rr.exitCode == 0 || !rr.output.contains("ERROR: AddressSanitizer: stack-use-after-scope")) { return ""; }
	SAN_WIN_LIBS = libs;
	return flags;
}


const NATIVE_BUNDLE = env.get("MSC_NATIVE_TOOLCHAIN") != "";
const BUNDLE_COMPILES_SAN = NATIVE_BUNDLE && !IS_WIN;
const HAS_CLANG = NATIVE_BUNDLE || ccUsable("clang");
const DANGER_CC = NATIVE_BUNDLE ? "" : HAS_CLANG ? " --cc=clang" : "";
// Same winpthreads gap as SAN_PASSL (see above): a mingw-targeting clang
// needs -pthread spelled out on the link line, zig cc bundles it implicitly.
// Only when clang actually drives the lane — the zig fallback path is fine.
const DANGER_PASSL = (IS_WIN && HAS_CLANG) ? " --passL=-pthread" : "";
// And the same generated-C warning class SAN_PASSC downgrades: mingw clang
// makes -Wincompatible-pointer-types a hard error (protocol-receiver upcasts
// in method calls), zig cc keeps it a warning.
const DANGER_PASSC_FLAG = (IS_WIN && HAS_CLANG) ? "-Wno-error=incompatible-pointer-types" : "";

// A debug build's per-thread cost is the toolchain's, not the program's: zig's UBSan runtime holds a
// 256 KB thread-local signal stack, so a pool of one worker per CPU grows RSS with the host
// (26 MB on 96 CPUs against 12 MB on 26). An RSS cell sizes its pool as an 8-CPU host would.
const RSS_POOL_WORKERS = 8;

function rssPassC(spec: Readonly<Spec>, platform: string): string {
	if (spec.maxRssMb < 0.0) { return platform == "" ? "" : " --passC=" + platform; }
	const define = "-DMS_POOL_WORKERS=" + RSS_POOL_WORKERS;
	return " --passC=\"" + (platform == "" ? define : platform + " " + define) + "\"";
}

// SAN lane needs a driver that links the ASan runtime itself. zig cc 0.16
// targeting linux-gnu compiles -fsanitize=address objects fine but its link
// step cannot find the runtime (ld.lld: undefined __asan_init) — a
// driver-level gap, not a flag we can add from here. clang and gcc both
// self-link it. Prefer clang (parity with the danger lane), fall back to
// gcc (stock Linux), and only then go driverless (managed zig), which is
// correct on the hosts where that combination is known to work.
const SAN_WIN = SAN ? sanWindowsClang() : "";
const SAN_CC = !SAN || BUNDLE_COMPILES_SAN ? "" : SAN_WIN != "" ? " --cc=clang" : ccUsable("clang", SAN_PASSL) ? " --cc=clang" : (ccUsable("gcc", SAN_PASSL) ? " --cc=gcc" : "");

const EXIT_SAN_HOST_BLOCKED = 77;

// The bundle takes ASan as --sanitize=address: named only in --passC, the debug build's own UBSan flags stay on
// and clang refuses its minimal runtime beside ASan.
function sanBuildCmd(entry: string, bin: string): string {
	if (BUNDLE_COMPILES_SAN) {
		return MSC_CMD + " build " + entry + " --sanitize=address --passC=\"" + SAN_PASSC.replace("-fsanitize=address ", "") + "\" --output=" + bin;
	}
	const extra = SAN_WIN != "" ? " " + SAN_WIN : "";
	return MSC_CMD + " build " + entry + SAN_CC + " --passC=\"" + SAN_PASSC + extra + "\" --passL=\"" + SAN_PASSL + extra + "\" --output=" + bin;
}

function asanLinkGap(): string {
	const dir = OUT_DIR + "sanprobe/";
	ensureDir(dir);
	const src = dir + "p.ms";
	const bin = dir + "p" + (IS_WIN ? ".exe" : "");
	writeFile(src, "console.log(\"ok\");\n");
	if (exists(bin)) { remove(bin); }
	const r = runCapture(sanBuildCmd(src, bin));
	if (r.exitCode == 0 && exists(bin)) { return ""; }
	const undefinedAsan = firstLineContaining(r.output, "__asan_");
	if (undefinedAsan != "") { return undefinedAsan; }
	return firstLineContaining(r.output, "-lasan");
}

// The js lane runs its binary through `node`. Without node installed the cell
// launches, fails to start, and reports a red that is about the HOST, not the
// backend — worse than no lane at all, because it looks like a JS-backend bug.
// Skip the lane instead and say so in the header. The build half still exercises
// the JS backend on every other host, so this only costs the runtime compare.
const HAS_NODE = cmdExists("node");

interface Spec {
	name: string;
	entry: string;
	maxRssMb: float64;
	stdoutSubs: string[];
	expectExit: int32;
	xfailLanes: string[];
	serial: boolean;
	skipJs: boolean;
	skipRaiser: boolean;
	skipWindows: string;
	slackTypes: string[];
	slackNs: int32[];
	atomicHosts: string[];
	atomicMax: int32[];
	selftestRed: string;
	maxRcOps: int32;
	maxRoots: int32;
	unknownDirectives: string[];
}

interface Cell {
	spec: Spec;
	lane: string;
	bin: string;
	dir: string;
	launched: boolean;
	launchedAtMs: float64;
	pid: string;
	finished: boolean;
	pass: boolean;
	detail: string;
	sanLibs: string;
}

interface RunOut { exitCode: int32; signal: int32; output: string; }

interface Tally { fails: int32; xfails: int32; xpasses: int32; passes: int32; }

function runCapture(cmd: string): RunOut {
	const r = exec(cmd);
	if (r.ok) { return { exitCode: 0, signal: 0, output: r.value }; }
	const e = r.error;
	return { exitCode: e.exitCode as int32, signal: e.signal as int32, output: e.output + e.errorOutput };
}

function progress(line: string): void {
	writeStderr(line + "\n");
}

// Main thread only: build workers print through progress, and module state stays on this thread.
const redLines: string[] = [];
const skippedOnThisHost: string[] = [];

function progressRed(line: string): void {
	redLines.push(line);
	progress(line);
}

function readFileOr(path: string, dflt: string): string {
	const deadline = performance.now() + 2000;
	while (true) {
		const r = readFile(path);
		if (r.ok) { return r.value; }
		if (isNotFound(r.error)) { return dflt; }
		if (performance.now() >= deadline) {
			progress(`  !! cannot read ${path}: ${r.error.message}`);
			return dflt;
		}
		progress(`  · read of ${path} failed (${r.error.message}), retrying`);
		pollSleep("0.05", 50);
	}
}

function shellOut(cmd: string): string {
	return runCapture(cmd).output.trim();
}

// The Windows side of every POSIX-shell assumption in this file: background
// launch, sub-second sleep, peak RSS, file mtime. Source + the measurements
// behind each mode: src/test/corpus/wintime.c. Built once per run because it is
// 150 lines of C and a stale copy would be worse than a rebuild.
const WINTIME = OUT_DIR + "wintime.exe";

function ensureWintime(): boolean {
	if (!IS_WIN) { return true; }
	const r = runCapture(MSC_CMD + " cc -O2 src/test/corpus/wintime.c -o " + WINTIME + " -lpsapi");
	if (exists(WINTIME)) { return true; }
	progress("  !! cannot build " + WINTIME + " — the Windows runner needs it for cell launch, sleep and RSS:");
	progress("     " + r.output.trim());
	return false;
}

// POSIX `sleep` takes fractional SECONDS and does not exist on Windows at all;
// wintime takes whole milliseconds. Both spellings of the same wait are passed
// in rather than converted, so neither platform reads a rounded number.
function pollSleep(posixSecs: string, winMs: int32): void {
	if (IS_WIN) { runCapture(winPath(WINTIME) + " --sleep-ms " + winMs); return; }
	runCapture("sleep " + posixSecs);
}

// Main thread only. A poll that spawns its own sleep takes process starts from
// the builds it waits on: this host starts about 12 a second from one launcher
// and 30 from eight (measured 2026-10-10), and every exec here is two of them.
function nap(ms: int32): void {
	await sleepAsync(ms);
}

// A binary older than the tree reports the PREVIOUS compiler's behaviour as
// today's result — indistinguishable from a real product bug, and the more
// sessions share the tree the likelier it gets (docs/TESTGAP.md T8).
function stalenessWarning(): string {
	// `command -v` is a POSIX shell builtin; findOnPath is the portable form and
	// is what std/process itself uses. `stat` does not exist on Windows either —
	// wintime --mtime prints the same Unix seconds `git log %ct` does.
	const path = MSC.contains("/") || MSC.contains("\\") ? MSC : findOnPath(MSC);
	if (path == "" || !exists(path)) { return ""; }
	const mtime = IS_WIN
		? shellOut(winPath(WINTIME) + " --mtime \"" + winPath(path) + "\"")
		: shellOut("stat -c %Y '" + path + "' 2>/dev/null || stat -f %m '" + path + "' 2>/dev/null");
	// The two git calls run on BOTH platforms, so every shell-ism in them has to
	// be spelled portably — and each of these was measured failing on cmd.exe:
	// `2>/dev/null` makes cmd reject the whole line ("cannot find the path"),
	// and single quotes are not quote characters there, so `':!src/test'` and
	// `%h' '%s` reach git with the quotes embedded (exit 128, both). Double
	// quotes mean the same thing to sh and to cmd, so they are used throughout.
	const commit = shellOut("git log -1 --format=%ct -- src std runtime \":!src/test\" 2>" + NULLDEV);
	if (mtime == "" || commit == "") { return ""; }
	const age = (commit.parseInt() - mtime.parseInt()) / 60;
	if (age <= 0) { return ""; }
	const when = shellOut("git log -1 --format=\"%h %s\" -- src std runtime \":!src/test\" 2>" + NULLDEV);
	return "STALE COMPILER: " + path + " is " + age.toString() + " min older than the last commit touching src/std/runtime (excl. src/test) (" + when + ") — every verdict below describes the OLD compiler; rebuild before believing any red";
}

function laneUniverse(spec: Spec): string[] {
	const lanes: string[] = ["c", "danger", "san", "tsan"];
	if (!spec.skipRaiser) { lanes.push("raiser"); }
	if (!spec.skipJs) { lanes.push("js"); lanes.push("esm"); }
	return lanes;
}

function listHas(items: string[], v: string): boolean {
	for (const s of items) { if (s == v) { return true; } }
	return false;
}

function joinWith(items: string[], sep: string): string {
	let out = "";
	for (const s of items) { out = out == "" ? s : out + sep + s; }
	return out;
}

function commaList(text: string): string[] {
	const out: string[] = [];
	for (const item of text.split(",")) { if (item != "") { out.push(item); } }
	return out;
}

const ONLY: string[] = commaList(envOr("MSCORPUS_ONLY", ""));
const LANES: string[] = commaList(envOr("MSCORPUS_LANES", ""));
const RAISER = envOr("MSCORPUS_RAISER", "") == "1" || listHas(LANES, "raiser");
const RAISER_FLAGS = envOr("MSCORPUS_RAISER_ARTIFACT", "") == "1" ? " --via-artifact" : envOr("MSCORPUS_RAISER_CHUNKS", "") == "1" ? " --via-chunks" : "";
const PARITY_LANES: string[] = ["c", "danger", "js", "esm", "raiser"];

function narrowingError(specs: Spec[]): string {
	for (const lane of LANES) {
		if (!listHas(PARITY_LANES, lane)) { return "MSCORPUS_LANES names '" + lane + "'; the parity lanes are " + joinWith(PARITY_LANES, "/"); }
	}
	if (SAN && TSAN) { return "MSCORPUS_SAN and MSCORPUS_TSAN are separate runs: the TSan lane reads the list the SAN run writes"; }
	if (SOLO && LANES.length > 0) { return "MSCORPUS_LANES narrows the parity run; the SAN and TSan lanes build one cell per program"; }
	for (const name of ONLY) {
		let found = false;
		for (const spec of specs) { if (spec.name == name) { found = true; } }
		if (!found && !listHas(skippedOnThisHost, name)) { return "MSCORPUS_ONLY names '" + name + "', which is not a corpus program" + (FILTER != "" ? " matching MSCORPUS_FILTER=" + FILTER : ""); }
	}
	return "";
}

function keepChosenLanes(jobs: BuildJob[]): BuildJob[] {
	if (LANES.length == 0) { return jobs; }
	const out: BuildJob[] = [];
	for (const job of jobs) { if (listHas(LANES, job.lane)) { out.push(job); } }
	return out;
}

// A directive that cannot apply is a lie the runner used to keep (T9):
// @xfail naming an impossible lane fails loud, and so does a `// @` line the runner does not parse. @skip-js applies to every
// program — @maxrss ones included, since they get a js cell alongside the
// RSS cells (2026-09-01 audit) — so it is never inert anymore.
function validateDirectives(specs: Spec[], t: Tally): void {
	for (const spec of specs) {
		for (const line of spec.unknownDirectives) {
			progressRed("  ✗ " + spec.name + " [directives] — unknown directive '" + line + "': the runner would ignore it");
			t.fails = t.fails + 1;
		}
		const lanes = laneUniverse(spec);
		for (const lane of spec.xfailLanes) {
			if (!listHas(lanes, lane)) {
				progressRed("  ✗ " + spec.name + " [directives] — @xfail(" + lane + ") can never fire; this program's lanes are " + joinWith(lanes, "/"));
				t.fails = t.fails + 1;
			}
		}
	}
}

// ---- directive head ----

function directiveValue(line: string, key: string): string {
	const prefix = "// " + key + ":";
	if (line.indexOf(prefix) == 0) { return line.slice(prefix.length, line.length).trim(); }
	return "";
}

const VALUE_DIRECTIVES = ["@maxrss:", "@stdout:", "@maxrcops:", "@maxroots:", "@exit:"];
const LANE_DIRECTIVES = ["@xfail(", "@ledger-slack(", "@maxatomics("];
const FLAG_DIRECTIVES = ["@serial", "@skip-js", "@skip-raiser", "@skip-windows", "@selftest-red"];

function knownDirective(line: string): boolean {
	const body = line.slice(3, line.length);
	for (const d of VALUE_DIRECTIVES) { if (body.indexOf(d) == 0) { return true; } }
	for (const d of LANE_DIRECTIVES) { if (body.indexOf(d) == 0) { return true; } }
	for (const d of FLAG_DIRECTIVES) {
		if (body.indexOf(d) != 0) { continue; }
		const next = body.length > d.length ? body.charCodeAt(d.length) : 32;
		if (next == 32 || next == 58) { return true; }
	}
	return false;
}

function parseSpec(name: string, entry: string): Spec {
	const spec: Spec = {
		name, entry,
		maxRssMb: -1.0, stdoutSubs: [], expectExit: 0,
		xfailLanes: [], serial: false, skipJs: false, skipRaiser: false, skipWindows: "",
		slackTypes: [], slackNs: [],
		atomicHosts: [], atomicMax: [], selftestRed: "",
		maxRcOps: -1, maxRoots: -1, unknownDirectives: [],
	};
	const src = readFileOr(entry, "");
	const lines = src.split("\n");
	for (const line of lines) {
		const t = line.trim();
		if (t != "" && t.indexOf("//") != 0) { break; }
		const rss = directiveValue(t, "@maxrss");
		if (rss != "") { spec.maxRssMb = rss.parseInt() as float64; }
		const sub = directiveValue(t, "@stdout");
		if (sub != "") { spec.stdoutSubs.push(sub); }
		const rcOps = directiveValue(t, "@maxrcops");
		if (rcOps != "") { spec.maxRcOps = rcOps.parseInt() as int32; }
		const roots = directiveValue(t, "@maxroots");
		if (roots != "") { spec.maxRoots = roots.parseInt() as int32; }
		const ec = directiveValue(t, "@exit");
		if (ec != "") { spec.expectExit = ec.parseInt() as int32; }
		if (t.indexOf("// @") == 0 && !knownDirective(t)) { spec.unknownDirectives.push(t); }
		if (t.indexOf("// @serial") == 0) { spec.serial = true; }
		if (t.indexOf("// @selftest-red ") == 0) { spec.selftestRed = t.slice(17, t.length).trim(); }
		if (t.indexOf("// @skip-js") == 0) { spec.skipJs = true; }
		if (t.indexOf("// @skip-raiser") == 0) { spec.skipRaiser = true; }
		if (t.indexOf("// @skip-windows: ") == 0) { spec.skipWindows = t.slice(18, t.length).trim(); }
		if (t.indexOf("// @xfail(") == 0) {
			const close = t.indexOf(")");
			if (close > 10) { spec.xfailLanes.push(t.slice(10, close)); }
		}
		if (t.indexOf("// @ledger-slack(") == 0) {
			const close = t.indexOf(")");
			if (close > 17) {
				spec.slackTypes.push(t.slice(17, close));
				spec.slackNs.push(t.slice(close + 2, t.length).trim().parseInt() as int32);
			}
		}
		if (t.indexOf("// @maxatomics(") == 0) {
			const close = t.indexOf(")");
			if (close > 15) {
				spec.atomicHosts.push(t.slice(15, close));
				spec.atomicMax.push(t.slice(close + 2, t.length).trim().parseInt() as int32);
			}
		}
	}
	return spec;
}

function entryNumber(name: string): int32 {
	const dash = name.indexOf("-");
	if (dash <= 0) { return -1; }
	for (let i = 0; i < dash; i += 1) {
		const code = name.charCodeAt(i);
		if (code < 48 || code > 57) { return -1; }
	}
	return name.slice(0, dash).parseInt() as int32;
}

function entryBefore(left: string, right: string): boolean {
	const leftNumber = entryNumber(left);
	const rightNumber = entryNumber(right);
	if (leftNumber >= 0 && rightNumber < 0) { return true; }
	if (leftNumber < 0 && rightNumber >= 0) { return false; }
	if (leftNumber >= 0 && leftNumber != rightNumber) { return leftNumber < rightNumber; }
	let i = 0;
	while (i < left.length && i < right.length) {
		const a = left.charCodeAt(i);
		const b = right.charCodeAt(i);
		if (a != b) { return a < b; }
		i += 1;
	}
	return left.length < right.length;
}

function sortEntries(items: string[]): string[] {
	const out: string[] = [];
	for (const s of items) { out.push(s); }
	for (let i = 0; i < out.length; i = i + 1) {
		let min = i;
		for (let j = i + 1; j < out.length; j = j + 1) {
			if (entryBefore(out[j], out[min])) { min = j; }
		}
		if (min != i) { const tmp = out[i]; out[i] = out[min]; out[min] = tmp; }
	}
	return out;
}

function discoverSpecs(): Spec[] {
	const specs: Spec[] = [];
	for (const e of sortEntries(readDir(PROG_DIR))) {
		const full = PROG_DIR + e;
		let name = e;
		let entry = full;
		if (isDir(full)) {
			if (name.slice(name.length - 1, name.length) == "/") { name = name.slice(0, name.length - 1); }
			entry = full + "/main.ms";
			if (!exists(entry)) { continue; }
		} else {
			const dotMs = e.length - 3;
			if (dotMs <= 0 || e.slice(dotMs, e.length) != ".ms") { continue; }
			name = e.slice(0, dotMs);
		}
		if (FILTER != "" && !name.contains(FILTER)) { continue; }
		if (ONLY.length > 0 && !listHas(ONLY, name)) { continue; }
		const spec = parseSpec(name, entry);
		if (IS_WIN && spec.skipWindows != "") { skippedOnThisHost.push(name); progress("  - " + name + " skipped on Windows: " + spec.skipWindows); continue; }
		specs.push(spec);
	}
	return specs;
}

// ---- cells ----

function makeCell(spec: Spec, lane: string, bin: string): Cell {
	const dir = OUT_DIR + "cells/" + spec.name + "." + lane + "/";
	return { spec, lane, bin, dir, launched: false, launchedAtMs: 0.0, pid: "", finished: false, pass: false, detail: "", sanLibs: SAN_WIN_LIBS };
}

function isXfail(c: Cell): boolean {
	for (const l of c.spec.xfailLanes) { if (l == c.lane) { return true; } }
	return false;
}

// parse peak RSS (MB) from `/usr/bin/time -l` output (macOS prints BYTES) or GNU `time -v` (KILOBYTES)
function parseRssMB(output: string): float64 {
	const lines = output.split("\n");
	for (const line of lines) {
		if (line.contains("Maximum resident set size (kbytes):")) {
			return (line.slice(line.indexOf(":") + 1, line.length).trim().parseInt() as float64) / 1024.0;
		}
		if (line.contains("maximum resident set size")) {
			const idx = line.indexOf("maximum");
			const numStr = line.slice(0, idx).trim();
			return (numStr.parseInt() as float64) / 1048576.0;
		}
	}
	return -1.0;
}

// ---- launch / finish ----

// The source→output mapping belongs to the compiler: re-deriving it here would
// duplicate project-root discovery and resolve to nothing the moment the two
// disagree, so the entry module is read back out of the emitted manifest. A
// miss returns a path that does not exist, which node reports loudly — an
// empty argument would open a REPL and hang the cell instead.
function esmEntryJs(c: Readonly<Cell>): string {
	const missing = c.bin + "/_manifest.missing.js";
	const manifest = readFileOr(c.bin + "/_manifest.json", "");
	const entryKey = "\"entry\": \"";
	const ei = manifest.indexOf(entryKey);
	if (ei < 0) { return missing; }
	const afterEntry = manifest.slice(ei + entryKey.length, manifest.length);
	const entryEnd = afterEntry.indexOf("\"");
	if (entryEnd < 0) { return missing; }
	const entrySrc = afterEntry.slice(0, entryEnd);
	const outKey = "\"out\": \"";
	for (const line of manifest.split("\n")) {
		if (!line.contains("\"source\": \"" + entrySrc + "\"")) { continue; }
		const oi = line.indexOf(outKey);
		if (oi < 0) { return missing; }
		const afterOut = line.slice(oi + outKey.length, line.length);
		const outEnd = afterOut.indexOf("\"");
		if (outEnd < 0) { return missing; }
		return c.bin + "/" + afterOut.slice(0, outEnd);
	}
	return missing;
}

// The cell body, in whichever shell this platform has. Both spellings run the
// binary with its output redirected, then publish the exit code through a
// temp-file rename so a half-written sentinel is never observed.
function cellInner(c: Readonly<Cell>, q: (p: string) => string): string {
	const bin = q(c.bin);
	if (c.lane == "san") {
		// detect_leaks=0: the DRC LEDGER is this lane's leak signal (by design —
		// module-level RC values legitimately survive exit, probe-verified; see
		// @ledger-slack). LSan (default-on with gcc/clang ASan on Linux) reports
		// those exit survivors as leaks and would mask the real verdict behind
		// host-dependent noise — macOS never runs LSan here, so this restores
		// lane parity rather than weakening it.
		// Windows: `VAR=v cmd` is sh syntax — inside the cell .bat it must be a
		// `set` line, else cmd.exe treats ASAN_OPTIONS as the command (exit 9009).
		if (IS_WIN) {
			return (c.sanLibs == "" ? "" : "set \"PATH=" + winPath(c.sanLibs) + ";%PATH%\"\r\n") + "set \"ASAN_OPTIONS=detect_leaks=0\"\r\n" + bin + " > " + q(c.dir + "stdout.log") + " 2> " + q(c.dir + "err.log");
		}
		return "ASAN_OPTIONS=detect_leaks=0 " + bin + " > " + q(c.dir + "stdout.log") + " 2> " + q(c.dir + "err.log");
	}
	if (c.lane == "tsan") {
		return bin + " > " + q(c.dir + "stdout.log") + " 2> " + q(c.dir + "err.log");
	}
	if (c.lane == "js") {
		return "node " + bin + " > " + q(c.dir + "out.log") + " 2>&1";
	}
	if (c.lane == "esm") {
		return "node " + q(esmEntryJs(c)) + " > " + q(c.dir + "out.log") + " 2>&1";
	}
	if (c.lane == "raiser") {
		// The native cell of an @maxrss program keeps stdout apart from stderr, so its output
		// is compared as stdout; the Raiser cell takes the same split.
		const stderrTo = c.spec.maxRssMb >= 0.0 ? "2> " + q(c.dir + "err.log") : "2>&1";
		const run = MSC_CMD + " run --target=raiser" + RAISER_FLAGS + " " + q(c.bin) + " > " + q(c.dir + "out.log") + " " + stderrTo;
		const sink = q(c.dir + "toolchain.log");
		return IS_WIN ? "del /q " + sink + " 2>nul\r\nset \"MSC_DIAGNOSTICS=" + winPath(c.dir) + "toolchain.log\"\r\n" + run : "rm -f " + sink + "; MSC_DIAGNOSTICS=" + sink + " " + run;
	}
	if (c.spec.maxRssMb >= 0.0) {
		// wintime prints the `time -l` RSS line to stderr, same as macOS.
		const timer = IS_WIN ? q(WINTIME) + " " : platform == "linux" ? "/usr/bin/time -v " : "/usr/bin/time -l ";
		return timer + bin + " > " + q(c.dir + "stdout.log") + " 2> " + q(c.dir + "time.log");
	}
	return bin + " > " + q(c.dir + "out.log") + " 2>&1";
}

function posixQuote(p: string): string { return p; }
function winQuote(p: string): string { return "\"" + winPath(p) + "\""; }

function launchCell(c: Cell): void {
	c.launchedAtMs = performance.now();
	c.pid = startCellProcess(c);
	c.launched = true;
}

function clearDone(c: Readonly<Cell>): void {
	const deadline = performance.now() + 5000;
	while (exists(c.dir + "done")) {
		remove(c.dir + "done");
		if (!exists(c.dir + "done")) { return; }
		if (performance.now() >= deadline) {
			writeStderr(`  !! cannot remove ${c.dir}done — a stale exit code will be read as this run's verdict\n`);
			return;
		}
		pollSleep("0.05", 50);
	}
}

function startCellProcess(c: Readonly<Cell>): string {
	ensureDir(c.dir);
	clearDone(c);
	if (!IS_WIN) {
		const inner = cellInner(c, posixQuote);
		return shellOut("set -m; ( " + inner + "; echo $? > " + c.dir + "done.tmp; mv " + c.dir + "done.tmp " + c.dir + "done ) > /dev/null 2>&1 & echo $!");
	}
	// Windows: the cell body goes into a .bat rather than onto the command
	// line. It carries redirects, `%`-expansion and quoted paths, and pushing
	// that through cmd.exe -> wintime -> cmd.exe would need two rounds of
	// escaping; a file needs none.
	//
	// `setlocal enabledelayedexpansion` + !ERRORLEVEL! is load-bearing:
	// %ERRORLEVEL% expands when cmd PARSES the line, i.e. before the program
	// has run, so every cell would report the exit code of the previous
	// statement. Measured — it reported 0 for a cell that exited 5.
	const launched = execFileCapture(winPath(WINTIME), ["--detach", "cmd", "/d", "/s", "/c", writeCellBat(c)]);
	return launched.ok ? launched.value.trim() : "";
}

function writeCellBat(c: Readonly<Cell>): string {
	const bat = c.dir + "cell.bat";
	const inner = cellInner(c, winQuote);
	writeFile(bat,
		"@echo off\r\n" +
		"setlocal enabledelayedexpansion\r\n" +
		inner + "\r\n" +
		"(echo !ERRORLEVEL!)> " + winQuote(c.dir + "done.tmp") + "\r\n" +
		"move /y " + winQuote(c.dir + "done.tmp") + " " + winQuote(c.dir + "done") + " >nul\r\n");
	return winPath(bat);
}

function runsOnBuildWorker(c: Readonly<Cell>): boolean {
	return IS_WIN && !c.spec.serial && !assertsRss(c);
}

function runCellOnWorker(c: Readonly<Cell>): void {
	ensureDir(c.dir);
	clearDone(c);
	if (exists(c.dir + "aborted")) { remove(c.dir + "aborted"); }
	const r = execFileResult(winPath(WINTIME), ["--wait-ms", `${CELL_TIMEOUT_MS as int64}`, "cmd", "/d", "/s", "/c", writeCellBat(c)]);
	if (r.exitCode == 124) {
		writeFile(c.dir + "aborted", `cell TIMEOUT after ${CELL_TIMEOUT_MS / 1000.0}s — no exit; the program hung (process tree killed by wintime's job object on its build worker; rerun the cell binary directly to reproduce)`);
	} else if (r.exitCode != 0 || !r.started) {
		writeFile(c.dir + "aborted", `cell did not start — wintime --wait-ms exited ${r.exitCode}: ${r.errorOutput.trim()}`);
	}
}

function cellDone(c: Readonly<Cell>): boolean {
	return exists(c.dir + "done");
}

// exit-code file: >=128 means signal death through the shell.
//
// The file is published by `move /y done.tmp done` (cmd) / `mv` (posix), so
// exists() flipping true does not mean it can be opened yet: on Windows the
// rename target can still be held (filter driver / on-access scan) for a
// few ms. Measured 2026-09-17 under a parallel build load: 3-4 cells per
// full run read "-1" while the file on disk said "0". Retry before giving
// up; a real read failure still surfaces as -1 after the window.
function readExit(c: Cell): int32 {
	let tries = 0;
	while (true) {
		const r = readFile(c.dir + "done");
		if (r.ok) { return r.value.trim().parseInt() as int32; }
		tries = tries + 1;
		if (tries >= 20) { return -1; }
		nap(50);
	}
}

function finishRssCell(c: Cell): void {
	const rawExit = readExit(c);
	const timeLog = readFileOr(c.dir + "time.log", "");
	const stdoutLog = readFileOr(c.dir + "stdout.log", "");
	const died = rawExit >= 128 || timeLog.contains("terminated abnormally");
	const signal = died ? rawExit - 128 : 0;
	const exitCode = died ? 0 : rawExit;
	const rssMB = parseRssMB(timeLog);

	const exitOk = signal == 0 && !died && exitCode == c.spec.expectExit;
	const missing = missingStdoutLines(c.spec, stdoutLog + timeLog);
	const outOk = missing.length == 0;
	const rssOk = rssMB >= 0.0 && rssMB <= c.spec.maxRssMb;

	let detail = "rss=" + rssMB + "MB exit=" + rawExit;
	if (!exitOk) { detail = detail + " [exit≠" + c.spec.expectExit + " sig=" + signal + "]"; }
	if (!outOk) { detail = detail + missingStdout(missing, c.dir + "stdout.log", stdoutLog); }
	if (!rssOk) { detail = detail + " [RSS>" + c.spec.maxRssMb + "MB]"; }
	c.pass = exitOk && outOk && rssOk;
	c.detail = detail;
	c.finished = true;
}

function missingStdoutLines(spec: Spec, merged: string): string[] {
	const missing: string[] = [];
	for (const sub of spec.stdoutSubs) { if (!merged.contains(sub)) { missing.push(sub); } }
	return missing;
}

function quotedList(items: string[]): string {
	const quoted: string[] = [];
	for (const item of items) { quoted.push("'" + item + "'"); }
	return joinWith(quoted, ", ");
}

const GOT_EXCERPT_BYTES = 400;

function gotExcerpt(seen: string): string {
	const head = seen.length > GOT_EXCERPT_BYTES ? seen.slice(0, GOT_EXCERPT_BYTES) + "…" : seen;
	return "got '" + head.split("\n").join("⏎") + "'";
}

function missingStdout(missing: string[], path: string, seen: string): string {
	const again = readFileOr(path, "");
	let found = 0;
	for (const sub of missing) { if (again.contains(sub)) { found = found + 1; } }
	const note = found > 0 ? `, which has ${found} of ${missing.length}` : "";
	return ` [stdout missing ${quotedList(missing)}; read ${seen.length} bytes of ${path}, a re-read ${again.length}${note}; ${gotExcerpt(seen)}]`;
}

function finishParityCell(c: Cell): void {
	const rawExit = readExit(c);
	const merged = readFileOr(c.dir + "out.log", "");
	const exitOk = rawExit == c.spec.expectExit;
	const missing = missingStdoutLines(c.spec, merged);
	const outOk = missing.length == 0;

	let detail = "exit=" + rawExit;
	if (!outOk) { detail = detail + missingStdout(missing, c.dir + "out.log", merged); }
	c.pass = exitOk && outOk;
	c.detail = detail;
	c.finished = true;
}

function firstLineContaining(text: string, needle: string): string {
	for (const line of text.split("\n")) {
		if (line.contains(needle)) { return line.trim(); }
	}
	return "";
}

// LEDGER <Type> ... alloc=N ... destroy=M (stderr, one line per TypeInfo), then a
// final "LEDGER TOTAL" line that always prints — liveness marker only (sums
// include per-type imbalances excused by slack or a fatal exit, so TOTAL is
// exempt from the balance rule).
// Balance rule: fail iff (alloc - destroy) differs from the program's declared
// @ledger-slack for that type (default 0). Slack is EXACT-match: values still
// alive at exit must be declared per type, and if the compiler ever starts
// destroying them the unused slack goes red like an XPASS. A program with a
// non-zero @exit stops through a fatal path that runs no destructors, so its
// never-destroyed (destroy==0) rows are exempt.
function ledgerSlackFor(spec: Spec, typeName: string): int32 {
	for (let i = 0; i < spec.slackTypes.length; i = i + 1) {
		if (spec.slackTypes[i] == typeName) { return spec.slackNs[i]; }
	}
	return 0;
}

function parseLedgerFailure(err: string, spec: Spec): string {
	for (const slackType of spec.slackTypes) {
		let rows = 0;
		for (const line of err.split("\n")) {
			if (line.startsWith(`LEDGER ${slackType} `)) rows = rows + 1;
		}
		if (rows > 1) return slackType + " @ledger-slack names " + rows + " ledger rows (same-named types of different modules) — slack cannot tell them apart";
	}
	for (const line of err.split("\n")) {
		if (line.indexOf("LEDGER ") != 0) { continue; }
		let typeName = "";
		let alloc = -1;
		let destroy = -1;
		let hooks = true;
		let i = 0;
		for (const tok of line.split(" ")) {
			if (i == 1) { typeName = tok; }
			if (tok.indexOf("alloc=") == 0) { alloc = tok.slice(6, tok.length).parseInt() as int32; }
			if (tok.indexOf("destroy=") == 0) { destroy = tok.slice(8, tok.length).parseInt() as int32; }
			if (tok == "hooks=0") { hooks = false; }
			i = i + 1;
		}
		if (typeName == "TOTAL") { continue; }
		if (destroy <= 0 && spec.expectExit != 0) { continue; }
		const slack = ledgerSlackFor(spec, typeName);
		const diff = alloc - destroy;
		if (diff == slack) { continue; }
		if (slack > 0 && diff == 0) {
			return typeName + " slack unused (declared " + slack + ", diff 0) — global-destroy landed? remove @ledger-slack";
		}
		return typeName + " alloc=" + alloc + " destroy=" + destroy + (hooks ? "" : " (type has no destroy hook)") + (slack > 0 ? " (slack " + slack + ")" : "");
	}
	return "";
}

function finishTsanCell(c: Cell): void {
	const rawExit = readExit(c);
	const errLog = readFileOr(c.dir + "err.log", "");
	const missing = missingStdoutLines(c.spec, readFileOr(c.dir + "stdout.log", "") + errLog);
	const race = firstLineContaining(errLog, "WARNING: ThreadSanitizer");
	let detail = "exit=" + rawExit;
	if (rawExit != c.spec.expectExit) { detail = detail + " [exit≠" + c.spec.expectExit + "]"; }
	if (missing.length > 0) { detail = detail + " [stdout missing " + quotedList(missing) + "]"; }
	if (race != "") { detail = detail + " [" + race + "]"; }
	c.pass = rawExit == c.spec.expectExit && missing.length == 0 && race == "";
	c.detail = detail;
	c.finished = true;
}

function finishSanCell(c: Cell): void {
	const rawExit = readExit(c);
	const stdoutLog = readFileOr(c.dir + "stdout.log", "");
	const errLog = readFileOr(c.dir + "err.log", "");
	const died = rawExit >= 128;
	const exitOk = !died && rawExit == c.spec.expectExit;
	const missing = missingStdoutLines(c.spec, stdoutLog + errLog);
	const outOk = missing.length == 0;
	const asanLine = firstLineContaining(errLog, "AddressSanitizer");
	const doubleLine = firstLineContaining(errLog, "DOUBLE-DESTROY");
	const imbalance = parseLedgerFailure(errLog, c.spec);
	const ledgerLive = errLog.contains("LEDGER ");

	let detail = "exit=" + rawExit;
	if (!ledgerLive) { detail = detail + " [no LEDGER output — instrumentation dropped?]"; }
	if (!exitOk) { detail = detail + " [exit≠" + c.spec.expectExit + "]"; }
	if (!outOk) { detail = detail + " [stdout missing " + quotedList(missing) + "; " + gotExcerpt(stdoutLog) + "]"; }
	if (asanLine != "") { detail = detail + " [" + asanLine + "]"; }
	if (doubleLine != "") { detail = detail + " [" + doubleLine + "]"; }
	if (imbalance != "") { detail = detail + " [ledger " + imbalance + "]"; }
	const overCounts = ledgerCountsOver(c.spec, errLog);
	if (overCounts != "") { detail = detail + " [" + overCounts + "]"; }
	const counts = lastLineContaining(errLog, "LEDGER COUNTS ");
	if (counts != "") { detail = detail + " " + counts.slice(counts.indexOf("LEDGER COUNTS ") + 14, counts.length); }
	c.pass = exitOk && outOk && asanLine == "" && doubleLine == "" && imbalance == "" && overCounts == "" && ledgerLive;
	c.detail = detail;
	c.finished = true;
}

function lastLineContaining(text: string, needle: string): string {
	let found = "";
	for (const line of text.split("\n")) { if (line.contains(needle)) { found = line.trim(); } }
	return found;
}

function ledgerCount(line: string, key: string): int32 {
	const at = line.indexOf(" " + key + "=");
	if (at < 0) { return -1; }
	const rest = line.slice(at + key.length + 2, line.length);
	const end = rest.indexOf(" ");
	return (end < 0 ? rest : rest.slice(0, end)).parseInt() as int32;
}

// The ledger counts every rc helper call and root registration the program made; a
// budget bounds them, so an op the optimizer used to remove comes back as a red.
function ledgerCountsOver(spec: Spec, errLog: string): string {
	if (spec.maxRcOps < 0 && spec.maxRoots < 0) { return ""; }
	const line = lastLineContaining(errLog, "LEDGER COUNTS ");
	if (line == "") { return "no LEDGER COUNTS line, so @maxrcops/@maxroots cannot be checked"; }
	const over: string[] = [];
	const rcOps = ledgerCount(line, "rc_inc") + ledgerCount(line, "rc_dec") + ledgerCount(line, "share_inc") + ledgerCount(line, "share_dec");
	if (spec.maxRcOps >= 0 && rcOps > spec.maxRcOps) { over.push("rc ops " + rcOps + ">" + spec.maxRcOps); }
	const roots = ledgerCount(line, "root_reg");
	if (spec.maxRoots >= 0 && roots > spec.maxRoots) { over.push("root registrations " + roots + ">" + spec.maxRoots); }
	return joinWith(over, ", ");
}

function finishCell(c: Cell): void {
	if (c.lane == "san") { finishSanCell(c); return; }
	if (c.lane == "tsan") { finishTsanCell(c); return; }
	// node lanes of an @maxrss program finish parity-style: no time.log, and
	// the RSS bound is native-only.
	if (isRssCell(c)) { finishRssCell(c); } else { finishParityCell(c); }
	if (c.pass && c.lane == "danger" && c.spec.atomicHosts.length > 0) { checkAtomics(c); }
}

// ---- atomic budget (danger lane) ----

// What counts as an atomic instruction depends on the instruction set, so a budget is
// per host. The tsv beside it names the functions of the recorded count, for the red
// detail only: mangled names carry path hashes that differ between checkouts.
const ATOMIC_HOST = IS_WIN ? "windows" : platform + "-" + runCapture("uname -m").output.trim();
const ATOMICS_DIR = "src/test/corpus/atomics/";
const ATOMICS_RECORD = envOr("MSCORPUS_ATOMICS_RECORD", "") == "1";
const ARM64_ATOMIC_OPS: string[] = ["ldadd", "ldclr", "ldeor", "ldset", "ldsmax", "ldsmin", "ldumax", "ldumin", "swp", "cas", "ldxr", "ldaxr", "stxr", "stlxr", "ldxp", "ldaxp", "stxp", "stlxp", "ldar", "ldapr", "stlr"];

function checkAtomics(c: Cell): void {
	const counts = countAtomics(c.bin);
	if (counts == null) {
		c.pass = false;
		c.detail = c.detail + " [atomics: objdump could not read " + c.bin + "]";
		return;
	}
	let total = 0;
	for (const n of counts.values()) { total += n; }
	const budgetFile = ATOMICS_DIR + ATOMIC_HOST + "/" + c.spec.name + ".tsv";
	if (ATOMICS_RECORD) {
		ensureDir(ATOMICS_DIR + ATOMIC_HOST);
		writeFile(budgetFile, atomicsTsv(counts));
		c.detail = c.detail + ` [atomics recorded: // @maxatomics(${ATOMIC_HOST}) ${total}]`;
		return;
	}
	const at = c.spec.atomicHosts.indexOf(ATOMIC_HOST);
	if (at < 0) {
		c.pass = false;
		c.detail = c.detail + ` [atomics=${total}, no @maxatomics(${ATOMIC_HOST}); record with MSCORPUS_ATOMICS_RECORD=1]`;
		return;
	}
	const max = c.spec.atomicMax[at];
	if (total <= max) {
		c.detail = c.detail + ` atomics=${total}`;
		return;
	}
	c.pass = false;
	c.detail = c.detail + ` [atomics ${total}>${max}: ${atomicsOverBudget(counts, readFileOr(budgetFile, ""))}]`;
}

function countAtomics(bin: string): Map<string, int32> | null {
	const r = execFileCapture("objdump", ["-d", "--no-show-raw-insn", bin]);
	if (!r.ok) { return null; }
	const counts = new Map<string, int32>();
	let fn = "";
	for (const line of r.value.split("\n")) {
		if (line.endsWith(">:")) {
			fn = stableFunctionName(line.slice(line.indexOf("<") + 1, line.length - 2));
			continue;
		}
		const colon = line.indexOf(":");
		if (colon < 0 || fn == "") { continue; }
		if (isAtomicInstruction(line.slice(colon + 1, line.length).trim())) {
			counts.set(fn, (counts.get(fn) ?? 0) + 1);
		}
	}
	return counts;
}

function isAtomicInstruction(text: string): boolean {
	let end = 0;
	while (end < text.length && text.charAt(end) != " " && text.charAt(end) != "\t") { end += 1; }
	const op = text.slice(0, end);
	if (op == "lock" || op == "mfence") { return true; }
	if (op.startsWith("xchg")) { return text.contains("("); }
	for (const prefix of ARM64_ATOMIC_OPS) {
		if (op.startsWith(prefix)) { return true; }
	}
	return false;
}

function stableFunctionName(raw: string): string {
	const llvm = raw.indexOf(".llvm.");
	const name = llvm >= 0 ? raw.slice(0, llvm) : raw;
	const parts: string[] = [];
	for (const part of name.split("_")) { parts.push(isPathHash(part) ? "H" : part); }
	return parts.join("_");
}

function isPathHash(part: string): boolean {
	if (part.length < 5 || part.length > 8) { return false; }
	let digits = 0;
	for (let i = 0; i < part.length; i += 1) {
		const ch = part.charAt(i);
		if (ch >= "0" && ch <= "9") { digits += 1; } else if (ch < "a" || ch > "z") { return false; }
	}
	return digits > 0;
}

function atomicsTsv(counts: Map<string, int32>): string {
	const lines: string[] = [];
	for (const [fn, n] of counts) { lines.push(`${n}\t${fn}`); }
	lines.sort();
	return lines.join("\n") + "\n";
}

interface AtomicGrowth { fn: string; by: int32; }

function atomicsOverBudget(counts: Map<string, int32>, recorded: string): string {
	const before = new Map<string, int32>();
	for (const line of recorded.split("\n")) {
		const tab = line.indexOf("\t");
		if (tab > 0) { before.set(line.slice(tab + 1, line.length), line.slice(0, tab).parseInt() as int32); }
	}
	const grown: AtomicGrowth[] = [];
	for (const [fn, n] of counts) {
		const was = before.get(fn) ?? 0;
		if (n > was) { grown.push({ fn, by: n - was }); }
	}
	grown.sort((a: AtomicGrowth, b: AtomicGrowth): number => b.by - a.by);
	if (grown.length == 0) { return "no function grew against " + (recorded == "" ? "a missing tsv" : "the tsv"); }
	const named = grown.slice(0, 8).map((g: AtomicGrowth): string => `${g.fn} +${g.by}`);
	return named.join(", ") + (grown.length > 8 ? `, and ${grown.length - 8} more` : "");
}

// ---- reporting ----

function reportCell(c: Cell, t: Tally): void {
	const tag = c.spec.name + " [" + c.lane + "]";
	if (isXfail(c)) {
		if (c.pass) {
			t.xpasses = t.xpasses + 1;
			t.fails = t.fails + 1;
			progressRed("  ✗ FAIL " + tag + " — XPASS: the known-fail passes, delete its @xfail(" + c.lane + ") — " + c.detail);
		}
		else { t.xfails = t.xfails + 1; progress("  ▷ xfail " + tag); }
	} else {
		if (c.pass) { t.passes = t.passes + 1; progress("  ✓ " + tag + " — " + c.detail); }
		else { t.fails = t.fails + 1; progressRed("  ✗ FAIL " + tag + " — " + c.detail); }
	}
}

function isRssCell(c: Readonly<Cell>): boolean {
	return c.spec.maxRssMb >= 0.0 && c.lane != "js" && c.lane != "esm" && c.lane != "raiser";
}

function comparableOutputOf(c: Cell): string {
	return isRssCell(c) ? c.dir + "stdout.log" : c.dir + "out.log";
}

function judgeXfailCell(c: Cell, judged: Cell[], t: Tally): void {
	if (c.pass) {
		let basePass = judged.length > 0;
		for (const j of judged) { if (!j.pass) { basePass = false; } }
		if (!basePass) {
			c.pass = false;
			c.detail = c.detail + " [unjudged: no green base lane]";
		} else if (readFileOr(comparableOutputOf(c), "") != readFileOr(comparableOutputOf(judged[0]), "")) {
			c.pass = false;
			c.detail = c.detail + " [output differs from " + judged[0].lane + "]";
		}
	}
	reportCell(c, t);
}

// byte-compare a finished parity group; one extra verdict line per program
function compareParityGroup(group: Cell[], t: Tally): void {
	const cells: Cell[] = [];
	const expected: Cell[] = [];
	for (const c of group) {
		if (isXfail(c)) { expected.push(c); } else { cells.push(c); }
	}
	for (const c of expected) { judgeXfailCell(c, cells, t); }
	if (cells.length < 2) { return; }
	for (const c of cells) {
		if (!c.pass) { return; }
	}
	const base = cells[0];
	const baseOut = readFileOr(comparableOutputOf(base), "");
	let same = true;
	let other = "";
	for (const c of cells) {
		if (c.lane == base.lane) { continue; }
		const o = readFileOr(comparableOutputOf(c), "");
		if (o != baseOut) { same = false; other = c.lane; }
	}
	let lanes = "";
	for (const c of cells) { lanes = lanes == "" ? c.lane : lanes + "↔" + c.lane; }
	const tag = base.spec.name + " [parity]";
	if (same) { t.passes = t.passes + 1; progress("  ✓ " + tag + " — " + lanes + " identical"); }
	else { t.fails = t.fails + 1; progressRed("  ✗ FAIL " + tag + " — " + base.lane + " vs " + other + " outputs differ"); }
}

// ---- build plan ----

interface BuildJob { spec: Spec; lane: string; cmd: string; cell: Cell; }

function planJobs(specs: Spec[]): BuildJob[] {
	const jobs: BuildJob[] = [];
	for (const spec of specs) {
		if (TSAN) {
			const bin = OUT_DIR + "bin/" + spec.name + ".tsan";
			jobs.push({ spec, lane: "tsan", cmd: MSC_CMD + " build " + spec.entry + " --sanitize=thread" + (NATIVE_BUNDLE ? "" : " --cc=clang") + " --output=" + bin, cell: makeCell(spec, "tsan", bin) });
			continue;
		}
		if (SAN) {
			const bin = OUT_DIR + "bin/" + spec.name + ".san";
			jobs.push({ spec, lane: "san", cmd: sanBuildCmd(spec.entry, bin), cell: makeCell(spec, "san", bin) });
			continue;
		}
		const cbin = OUT_DIR + "bin/" + spec.name + ".c";
		jobs.push({ spec, lane: "c", cmd: MSC_CMD + " build " + spec.entry + rssPassC(spec, "") + " --output=" + cbin, cell: makeCell(spec, "c", cbin) });
		const dbin = OUT_DIR + "bin/" + spec.name + ".danger";
		jobs.push({ spec, lane: "danger", cmd: MSC_CMD + " build " + spec.entry + " --danger" + DANGER_CC + rssPassC(spec, DANGER_PASSC_FLAG) + DANGER_PASSL + " --output=" + dbin, cell: makeCell(spec, "danger", dbin) });
		// HAS_NODE, not laneUniverse: the program's DESIGN lanes still
		// include js (so @xfail(js) keeps validating), only this host
		// cannot execute the cell.
		if (!spec.skipJs && HAS_NODE) {
			const jsbin = OUT_DIR + "bin/" + spec.name + ".js";
			jobs.push({ spec, lane: "js", cmd: MSC_CMD + " build " + spec.entry + " --target=js --output=" + jsbin, cell: makeCell(spec, "js", jsbin) });
			// Same program through the module tree: the bundle collapses
			// every module into one scope, so it cannot see a name the
			// declaring and referencing sides spell differently.
			const esmdir = OUT_DIR + "esm/" + spec.name;
			jobs.push({ spec, lane: "esm", cmd: MSC_CMD + " build " + spec.entry + " --target=js --split --output=" + esmdir, cell: makeCell(spec, "esm", esmdir) });
		}
		if (RAISER && !spec.skipRaiser) { jobs.push({ spec, lane: "raiser", cmd: "", cell: makeCell(spec, "raiser", spec.entry) }); }
	}
	return jobs;
}

// ---- scheduler ----

// One build, as it runs on a pool worker. Everything here must be safe off
// the main thread: exec() returns its whole result rather than leaving it in
// shared state, and the only files touched are
// this cell's own dir, so no two workers share a path.
//
// The verdict comes back as a plain int rather than an interface, matching
// the compiler's own spawn dispatchers (compile.ms dispatchCompileJobs):
//   0 = built        1 = built after a flake-retry        2 = build failed
// Reporting stays on the main thread so progress lines keep input order.
//
// Readonly<BuildJob>, not BuildJob: a spawn thunk BORROWS what it captures
// (PARALOCK), so the job arrives as a read-only view. That is the right
// signature anyway -- this function reads the command and the cell dir and
// writes only to the filesystem; every mutation of the Cell happens on the
// main thread once the handle is joined.
const BUILD_OK: int32 = 0;
const BUILD_OK_RETRIED: int32 = 1;
const BUILD_FAILED: int32 = 2;

function builtMarker(job: Readonly<BuildJob>): string {
	return job.cell.dir + "built";
}

function buildOneJob(job: Readonly<BuildJob>): void {
	const code = buildJobVerdict(job);
	const ran = code != BUILD_FAILED && job.cmd != "" && runsOnBuildWorker(job.cell);
	if (ran) { runCellOnWorker(job.cell); }
	publishMarker(builtMarker(job), ran ? `${code} ran\n` : `${code}\n`);
}

// Written in place, never renamed: on Windows a scanner holding the fresh tmp
// open without FILE_SHARE_DELETE failed about 1 in 280 renames (measured
// 2026-10-05) and the lost marker stalled the main thread for good. A marker
// counts only once its closing newline is there.
function publishMarker(path: string, text: string): void {
	const deadline = performance.now() + 5000;
	while (true) {
		const w = writeFile(path, text);
		if (w.ok) { return; }
		if (performance.now() >= deadline) {
			writeStderr(`  !! cannot write ${path}: ${w.error.message} — the main thread waits on it forever\n`);
			return;
		}
		pollSleep("0.05", 50);
	}
}

function buildWorker(jobs: Readonly<BuildJob[]>, first: int32, stride: int32): number {
	let built = 0;
	for (let i: int32 = first; i < jobs.length; i += stride) {
		buildOneJob(jobs[i]);
		built = built + 1;
	}
	return built;
}

function builtText(job: BuildJob): string {
	if (!exists(builtMarker(job))) { return ""; }
	const text = readFileOr(builtMarker(job), "");
	return text.endsWith("\n") ? text : "";
}

function clearBuiltMarkers(jobs: BuildJob[]): void {
	for (let i: int32 = 0; i < jobs.length; i += 1) {
		ensureDir(jobs[i].cell.dir);
		if (exists(builtMarker(jobs[i]))) { remove(builtMarker(jobs[i])); }
	}
}

function buildJobVerdict(job: Readonly<BuildJob>): int32 {
	if (job.cmd == "") { return BUILD_OK; }
	let b = runCapture(job.cmd + " 2>&1");
	const jsLane = job.lane == "js" || job.lane == "esm";
	let builtOk = jsLane ? b.exitCode == 0 : nativeBuildOk(b.output);
	let retried = false;
	if (!builtOk && isToolchainRace(b.output)) {
		retried = true;
		b = runCapture(job.cmd + " 2>&1");
		builtOk = jsLane ? b.exitCode == 0 : nativeBuildOk(b.output);
	}
	if (!builtOk) {
		ensureDir(job.cell.dir);
		writeFile(job.cell.dir + "build.log", "cmd: " + job.cmd + "\n\n" + b.output);
		return BUILD_FAILED;
	}
	return retried ? BUILD_OK_RETRIED : BUILD_OK;
}

// same infra signatures guard/run.ms retries on — a toolchain race is not a verdict
function nativeBuildOk(output: string): boolean {
	return output.contains("Built") || output.contains("Up to date");
}

function isToolchainRace(output: string): boolean {
	return output.contains("_link.rsp': FileNotFound")
		|| output.contains("UnexpectedRemainder")
		|| output.contains("NotLibStub")
		|| output.contains("failed to resolve relocations")
		|| output.contains("failed to deduplicate literals");
}

function activeCount(running: Cell[]): int32 {
	let n = 0;
	for (const c of running) { if (c.launched && !c.finished) { n = n + 1; } }
	return n;
}

function activeInPool(running: Cell[], rss: boolean): int32 {
	let n = 0;
	for (const c of running) { if (c.launched && !c.finished && assertsRss(c) == rss) { n = n + 1; } }
	return n;
}

function assertsRss(c: Readonly<Cell>): boolean {
	return isRssCell(c) && c.lane != "san";
}

// A cell whose sentinel never arrives is a HANG, and a hang must cost one loud
// FAIL — not an eternally green-freeze of the whole run. The default is 100x
// the slowest healthy cell (serial actor churn runs in seconds); the env knob
// exists so a genuinely-slow program can be granted more without weakening
// anyone else's bound. The timed-out cell's process tree is killed: on Windows
// by taskkill, on POSIX as the process group `set -m` gave the cell at launch.
const CELL_TIMEOUT_MS: float64 = envOr("MSCORPUS_CELL_TIMEOUT_MS", "300000").parseInt() as float64;

function cellTimedOut(c: Cell): boolean {
	if (!c.launched || c.finished || cellDone(c)) { return false; }
	return exists(c.dir + "aborted") || performance.now() - c.launchedAtMs > CELL_TIMEOUT_MS;
}

function failCellTimeout(c: Cell, t: Tally): void {
	c.pass = false;
	const secs = ((performance.now() - c.launchedAtMs) / 1000).toString();
	const aborted = readFileOr(c.dir + "aborted", "");
	c.detail = aborted != "" ? aborted : "cell TIMEOUT after " + secs + "s — no exit; the program hung (" + killCellTree(c) + "; rerun the cell binary directly to reproduce)";
	c.finished = true;
	reportCell(c, t);
}

function killCellTree(c: Cell): string {
	if (c.pid == "") { return "no pid recorded, orphan process left running"; }
	if (!IS_WIN) {
		const k = runCapture("kill -s KILL -- -" + c.pid);
		if (k.exitCode != 0) { return "kill of process group " + c.pid + " failed: " + k.output.trim(); }
		return "process group " + c.pid + " killed";
	}
	const r = runCapture("taskkill /T /F /PID " + c.pid);
	if (r.exitCode != 0) { return "taskkill of pid " + c.pid + " failed: " + r.output.trim(); }
	return "process tree " + c.pid + " killed";
}

function drain(running: Cell[], t: Tally, parityDone: Cell[]): void {
	for (const c of running) {
		if (!c.launched || c.finished) { continue; }
		if (cellTimedOut(c)) { failCellTimeout(c, t); continue; }
		if (!cellDone(c)) { continue; }
		settleCell(c, t, parityDone);
	}
}

function settleCell(c: Cell, t: Tally, parityDone: Cell[]): void {
	finishCell(c);
	if (SOLO) { reportCell(c, t); return; }
	if (!isXfail(c)) { reportCell(c, t); }
	parityDone.push(c);
}

function launchQueued(running: Cell[], queued: Cell[], t: Tally, parityDone: Cell[]): void {
	drain(running, t, parityDone);
	let rssFree = RUN_SLOTS - activeInPool(running, true);
	let otherFree = FREE_RUN_SLOTS - activeInPool(running, false);
	let i = 0;
	while (i < queued.length) {
		const c = queued[i];
		const rss = assertsRss(c);
		if (rss && rssFree > 0) {
			rssFree = rssFree - 1;
		} else if (!rss && otherFree > 0) {
			otherFree = otherFree - 1;
		} else {
			i = i + 1;
			continue;
		}
		launchCell(c);
		running.push(c);
		queued.splice(i, 1);
	}
}

function main(): void {
	if (SAN && argv.length > 1) writeThreadedList("");
	ensureDir(OUT_DIR + "bin");
	ensureDir(OUT_DIR + "cells");

	// Before anything else: on Windows the runner cannot launch, sleep or
	// measure without this helper, and a half-working run would report reds
	// that describe the harness rather than the compiler.
	if (!ensureWintime()) { exit(1); }

	const discovered = discoverSpecs();
	const narrowing = narrowingError(discovered);
	if (narrowing != "") { progress("  ✗ " + narrowing); exit(1); }
	const specs = TSAN ? threadedSpecs(discovered) : discovered;
	const jobs = keepChosenLanes(planJobs(specs));

	progress("");
	const mode = SAN ? "SAN lane (ASan + slab-off + DRC ledger, drc)" : TSAN ? "TSan lane (programs the SAN run saw start a thread)" : "parity + RSS lanes";
	progress("Corpus tier — " + specs.length + " programs, " + jobs.length + " builds, " + mode + " (msc=" + MSC + ", build slots=" + BUILD_SLOTS + ", run slots=" + RUN_SLOTS + " measured + " + FREE_RUN_SLOTS + " unmeasured)");

	const t: Tally = { fails: 0, xfails: 0, xpasses: 0, passes: 0 };

	// Every lane this host cannot run at full strength is named here, once. A
	// weakened lane still reports pass/fail, so without this line the summary
	// would read exactly like a full run (docs/TESTGAP.md T9's rule applied to
	// the host rather than to a directive).
	if (!HAS_CLANG) {
		progress("  !! clang missing, or present but unable to compile a hello world here — the danger" + (SAN ? " and san" : "") + " lane(s) build with the auto-detected compiler instead. On this host that means --danger WITHOUT LTO, so whole-program DCE (the class this lane exists to catch) is not exercised");
	}
	if (NATIVE_BUNDLE) {
		progress("  toolchain: prepared bundle " + env.get("MSC_NATIVE_TOOLCHAIN") + " compiles the cells, no --cc pin");
	}
	if (!HAS_NODE && !SOLO) {
		progress("  !! node not found — the js lane is DISABLED on this host; every parity verdict below is C-only (c/danger), so C↔JS backend divergence is not covered");
	}

	if (ONLY.length > 0) {
		progress("  !! MSCORPUS_ONLY — " + specs.length + " named program(s) run, the rest of the corpus does not");
	}
	if (LANES.length > 0) {
		progress("  !! MSCORPUS_LANES — only " + joinWith(LANES, "/") + " cells are built; parity compares those lanes alone");
	}
	if (!RAISER && !SOLO) {
		progress("  !! raiser lane off — no program runs on the Raiser VM; MSCORPUS_RAISER=1 turns it on");
	}

	if (SAN) {
		if (SAN_WIN != "") {
			progress("  san: clang mingw-target through the asan-shim resource dir — probe caught a planted stack-use-after-scope");
		}
		const gap = asanLinkGap();
		if (gap != "") {
			progress("  !! SAN BLOCKED — no C driver on this host links the ASan runtime: " + gap);
			exit(EXIT_SAN_HOST_BLOCKED);
		}
	}

	const stale = stalenessWarning();
	if (stale != "") { progress(""); progress("  !! " + stale); }
	validateDirectives(specs, t);
	progress("");
	const running: Cell[] = [];
	const queued: Cell[] = [];
	const pendingSerial: Cell[] = [];
	const parityDone: Cell[] = [];

	// Builds run BUILD_SLOTS-wide on the spawn pool; finished binaries run in
	// background slots meanwhile. Concurrent msc builds were serialised here
	// until the fp-keyed artifact cache was made safe against sibling
	// processes (cache.ms writeCSource / invalidateCompileCache, cc.ms
	// compileCFile): before that, two builds racing one shared std module
	// swapped the .c under each other's cc and deleted each other's .o.
	//
	// Builds are REPORTED IN INPUT ORDER, so every progress line, every tally and
	// the parity grouping come out exactly as the serial loop produced them —
	// only the wall clock changes. Awaiting the handles from an array (never a
	// handle re-read across iterations) is the shape the affine-Promise rules
	// ask for (PARALOCK R1/E40).
	//
	// "Up to date" = msc's self-skip when the cell binary is already fresh —
	// a success, not a failure (unchanged reruns hit it on every native cell)
	clearBuiltMarkers(jobs);
	const slots: int32 = BUILD_SLOTS < jobs.length ? BUILD_SLOTS : jobs.length as int32;
	const workerJobs: BuildJob[] = [];
	for (const j of jobs) {
		const spec: Spec = { ...j.spec, stdoutSubs: [...j.spec.stdoutSubs], xfailLanes: [...j.spec.xfailLanes], slackTypes: [...j.spec.slackTypes], slackNs: [...j.spec.slackNs], atomicHosts: [...j.spec.atomicHosts], atomicMax: [...j.spec.atomicMax], unknownDirectives: [...j.spec.unknownDirectives] };
		workerJobs.push({ spec, lane: j.lane, cmd: j.cmd, cell: { ...j.cell, spec } });
	}
	const workers: Promise<number>[] = [];
	for (let w: int32 = 0; w < slots; w += 1) {
		const first = w;
		workers.push(spawn(() => buildWorker(workerJobs, first, slots)));
	}
	let ci = 0;
	while (ci < jobs.length) {
		const marker = builtText(jobs[ci]);
		if (marker == "") {
			launchQueued(running, queued, t, parityDone);
			nap(50);
			continue;
		}
		const code = marker.trim().split(" ")[0].parseInt() as int32;
		const job = jobs[ci];
		ci = ci + 1;
		if (code == BUILD_FAILED) {
			job.cell.pass = false;
			job.cell.detail = "build failed — " + job.cell.dir + "build.log";
			job.cell.finished = true;
			reportCell(job.cell, t);
			continue;
		}
		if (code == BUILD_OK_RETRIED) {
			progress("  · flake-retry " + job.spec.name + " [" + job.lane + "]: toolchain race, rebuilt");
		}
		if (job.cmd != "") { progress("  · built " + job.spec.name + " [" + job.lane + "]"); }
		if (marker.contains("ran")) {
			job.cell.launched = true;
			job.cell.launchedAtMs = performance.now();
			running.push(job.cell);
		} else if (job.cell.spec.serial) {
			pendingSerial.push(job.cell);
		} else {
			queued.push(job.cell);
		}
		launchQueued(running, queued, t, parityDone);
	}
	for (const worker of workers) { await worker; }

	// drain the parallel tail
	while (queued.length > 0 || activeCount(running) > 0) {
		nap(100);
		launchQueued(running, queued, t, parityDone);
	}

	// serial cells: one at a time on an otherwise idle machine
	for (const c of pendingSerial) {
		launchCell(c);
		while (!cellDone(c) && !cellTimedOut(c)) { nap(50); }
		if (cellTimedOut(c)) { failCellTimeout(c, t); continue; }
		settleCell(c, t, parityDone);
	}

	// parity byte-compare per program (all lanes finished by now)
	for (const spec of specs) {
		if (SOLO) { continue; }
		const mine: Cell[] = [];
		for (const c of parityDone) { if (c.spec.name == spec.name) { mine.push(c); } }
		compareParityGroup(mine, t);
	}

	progress("");
	if (stale != "") { progress("  !! " + stale); progress(""); }
	const summary = t.passes + " pass · " + t.fails + " fail · " + t.xfails + " xfail · " + t.xpasses + " xpass";
	progress("  " + summary);
	console.log(summary);
	if (SELFTEST) { exit(judgeSelftest(specs)); }
	if (SAN) { writeThreaded(jobs); }
	if (t.fails > 0) { exit(1); }
}

// ---- TSan selection: the programs the SAN run saw start a pool thread ----

// Pool workers are the only threads that run program code; hcr's log pump runs none.
const THREADED_FILE = argv.length > 1 ? argv[1] : OUT_DIR + "threaded.txt";

function writeThreadedList(text: string): void {
	const written = writeFile(THREADED_FILE, text);
	if (!written.ok) {
		throw new Error(`cannot write '${THREADED_FILE}': ${written.error.message}`);
	}
}
const TSAN_EXCLUDED: string[] = ["rootFreedOutsideItsExecutorFailsLoud"];
const TSAN_EXCLUDED_WHY = "frees a root from its own pthread on purpose to prove the M1 abort, a race by design";

// A list belongs to one candidate and one program selection; any other is stale.
function threadedKey(): string {
	return "msc=" + MSC + " cksum=" + runCapture("cksum " + MSC).output.trim().split(" ").slice(0, 2).join(" ") + " only=" + envOr("MSCORPUS_ONLY", "") + " filter=" + FILTER;
}

function writeThreaded(jobs: BuildJob[]): void {
	const names: string[] = [];
	for (const j of jobs) {
		const counts = lastLineContaining(readFileOr(j.cell.dir + "err.log", ""), "LEDGER COUNTS ");
		if (ledgerCount(counts, "thread_start") > 0) { names.push(j.spec.name); }
	}
	writeThreadedList(threadedKey() + "\n" + names.join("\n") + "\n");
	progress("  " + names.length + " program(s) started a thread → " + THREADED_FILE);
}

function threadedSpecs(all: Spec[]): Spec[] {
	if (SELFTEST) { return all; }
	const text = readFileOr(THREADED_FILE, "");
	if (text == "") {
		progress("  ✗ TSan lane: no " + THREADED_FILE + "; run MSCORPUS_SAN=1 with this candidate first");
		exit(1);
	}
	const rows = text.split("\n");
	if (rows[0] != threadedKey()) {
		progress("  ✗ TSan lane: " + THREADED_FILE + " was written for '" + rows[0] + "', not '" + threadedKey() + "'; rerun MSCORPUS_SAN=1 with this candidate");
		exit(1);
	}
	const picked: Spec[] = [];
	for (const spec of all) {
		if (!rows.slice(1).includes(spec.name)) { continue; }
		if (TSAN_EXCLUDED.includes(spec.name)) { progress("  !! TSan lane skips " + spec.name + ": " + TSAN_EXCLUDED_WHY); continue; }
		picked.push(spec);
	}
	return picked;
}

// A directive whose check cannot go red here passes every program that carries it.
function judgeSelftest(specs: Spec[]): int32 {
	let bad = 0;
	for (const spec of specs) {
		const mine = redLines.filter((l: string): boolean => l.contains(" " + spec.name + " ["));
		const clean = spec.selftestRed == "none";
		let verdict = clean ? "clean as declared" : "red as declared";
		if (spec.selftestRed == "") { verdict = "no // @selftest-red line"; }
		else if (clean) { if (mine.length > 0) { verdict = "declared clean, but red: " + mine[0]; } }
		else if (mine.length == 0) { verdict = "stayed green, the directive it breaks is hollow"; }
		else if (!mine.some((l: string): boolean => l.contains(spec.selftestRed))) { verdict = "red for another reason, wanted '" + spec.selftestRed + "'"; }
		if (verdict != "red as declared" && verdict != "clean as declared") { bad = bad + 1; }
		console.log((verdict == "red as declared" || verdict == "clean as declared" ? "ok   " : "BAD  ") + "selftest " + spec.name + ": " + verdict);
	}
	if (specs.length == 0) { bad = bad + 1; console.log("BAD  selftest: no fixtures under " + PROG_DIR); }
	console.log(bad == 0 ? "corpus selftest: ALL AS DECLARED (" + specs.length + " fixtures)" : "corpus selftest: " + bad + " fixture(s) wrong");
	return bad == 0 ? 0 : 1;
}

main();
