// MetaScript Compiler CLI — C compiler wrapper
//
// Invokes clang to compile generated C source into native binaries.

import {
	env,
	cwd,
	cmdExists,
	findOnPath,
	platform,
	execFileCapture,
	execFileResult,
	nonZeroExit,
	notFound,
	pipeError,
	processError,
	signalTerminated,
	spawnFailed,
	ProcessError,
	ProcessErrorKind,
} from "std/process";
import { writeFile, ensureDir, exists, readDir, remove, removeAll, readFileBytes, chmod } from "std/fs";
import { join, dirname, basename } from "std/fs/path";
import { writeStderr } from "std/io";
import { CliOptions, CC_PREPARED, MODE_DEBUG, MODE_DANGER, MODE_RELEASE, DEBUG_UB_CHECKS, debugUbChecks, buildCpu, namesTarget, newCliOptions, applyArgs } from "./options";
import { renameReplace, atomicWriteFile, stopBuild, BUILD_STOPPED, exeSuffix } from "./io";
import { writeTmp } from "../utils/stampDirs";
import { resolveRuntimeDir } from "../utils/path";
import { bundledNativeTool } from "./toolchain";
import { cacheRoot } from "./package/cache";
import { splitCcFlags, quoteCcArg } from "../utils/commandLine";

// -- Runtime resolution --

function resolveRuntime(): string {
	const root = resolveRuntimeDir();
	if (root.length > 0) return join(root, "runtime");
	return "";
}

// -- C compiler detection --
// 0=undetected, 1=clang, 2=gcc, 3=cc (fallback)
let detectedCC = 0;

// -- Solana SBF toolchain detection --
//
// The toolchain is Anza's platform-tools bundle: an LLVM whose clang has the
// `sbf` target registered, plus the `ld.lld` shipped beside it. Stock system
// clang does NOT qualify: it carries `bpf`/`bpfel` (Linux kernel BPF), which is
// a different ABI — no static syscalls, different call convention, different
// memory map. Linking a kernel-BPF object as a Solana program produces an ELF
// the VM rejects, so the probe below matches the `sbf` target by name.
//
// Resolution order: $MSC_SBF_CLANG (escape hatch) → ~/.cache/solana/<ver>/
// platform-tools (where `cargo build-sbf` installs it) → PATH clang.

const SBF_TARGET = "sbpfv3-solana-solana";
const LLD_KEEP_TRAP_CALLEE = "--undefined=abort";
// Every SBF instruction costs one compute unit. LLVM's default keeps a constant that only a failing branch reads
// before that branch, to spare the failing edge a jump; this puts it on the edge, off the path that succeeds.
const SBF_SINK_TO_COLD_EDGES = "-machine-sink-split-probability-threshold=100";
// LLVM folds equal cheap constants into the first one loaded, which sits before the branches that fail; this
// keeps each constant at its own use, where the sinking above can move it (measured: docs/STD-SOLANA.md).
const SBF_KEEP_CONSTANTS_AT_USE = "-csuses-threshold=0";

let _sbfClang = "";
let _sbfClangChecked = false;

function homeDir(): string {
	const h = env.get("HOME");
	if (h != "") return h;
	return env.get("USERPROFILE");
}

// Why this clang cannot compile for SBF; "" when it has the Solana `sbf` backend registered. Reads the
// --print-targets table in-process rather than shelling out to a pipeline:
// `grep` does not exist on Windows and `2>/dev/null` is not cmd.exe syntax, so
// the old probe returned false on every Windows host.
function sbfRefusal(binary: string): string {
	return printedTargetsRefusal(execFileCapture(binary, ["--print-targets"]));
}

function printedTargetsRefusal(printed: Result<string, ProcessError>): string {
	if (!printed.ok) return printed.error.kind == ProcessErrorKind.NotFound ? "was not found" : `could not list its targets: ${printed.error.message}`;
	for (const line of printed.value.split("\n")) {
		// Rows read "    sbf        - SBF new (little endian)". Match the name
		// column exactly so `bpf` and `bpfel` are not mistaken for a hit.
		const name = line.trim().split(" ")[0];
		if (name == "sbf") return "";
	}
	return "has no sbf target";
}

// Ordering for the version dirs below. Plain string comparison ranks "v1.9"
// above "v1.57"; comparing equal-position digit runs by length first restores
// numeric order without parsing.
function isNewerVersionDir(a: string, b: string): boolean {
	const ap = a.split(".");
	const bp = b.split(".");
	const shared = ap.length < bp.length ? ap.length : bp.length;
	for (let i = 0; i < shared; i++) {
		const x = ap[i];
		const y = bp[i];
		if (x.length != y.length) return x.length > y.length;
		if (x != y) return x > y;
	}
	return ap.length > bp.length;
}

// Newest platform-tools under ~/.cache/solana. Entries are version dirs
// ("v1.57"); readDir marks directories with a trailing "/". Any of them that
// sbfRefusal does not refuse can build; the ordering only picks a recent one.
function cachedPlatformToolsClang(): string {
	const home = homeDir();
	if (home == "") return "";
	const cacheRoot = join(home, ".cache/solana");
	if (!exists(cacheRoot)) return "";
	let best = "";
	let bestName = "";
	for (const entry of readDir(cacheRoot)) {
		let name = entry;
		if (name.endsWith("/")) name = name.slice(0, name.length - 1);
		if (name == "") continue;
		const candidate = join(cacheRoot, `${name}/platform-tools/llvm/bin/clang${exeSuffix()}`);
		if (!exists(candidate)) continue;
		if (bestName == "" || isNewerVersionDir(name, bestName)) {
			best = candidate;
			bestName = name;
		}
	}
	return best;
}

export function resolveBpfClang(opts: CliOptions): string {
	if (_sbfClangChecked) return _sbfClang;

	const override = env.get("MSC_SBF_CLANG");
	if (override != "") {
		const refusal = sbfRefusal(override);
		if (refusal != "") {
			writeStderr(`error: MSC_SBF_CLANG=${override} ${refusal}.\n`);
			writeStderr("  → point it at the clang in a platform-tools llvm/bin, or unset it to search ~/.cache/solana and PATH.\n");
			stopBuild(opts);
		}
		_sbfClangChecked = true;
		_sbfClang = override;
		return _sbfClang;
	}
	_sbfClangChecked = true;

	const cached = cachedPlatformToolsClang();
	if (cached != "" && sbfRefusal(cached) == "") {
		_sbfClang = cached;
		return _sbfClang;
	}

	const onPath = findOnPath("clang");
	if (onPath != "" && sbfRefusal(onPath) == "") {
		_sbfClang = onPath;
		return _sbfClang;
	}
	return "";
}

// `ld.lld` from the same LLVM bin/ as the resolved clang. Deliberately not a
// PATH lookup: a system ld.lld is a different LLVM version than the clang that
// produced the objects, and platform-tools always ships the pair together.
export function resolveSbfLinker(opts: CliOptions): string {
	return sbfToolBesideClang(opts, "ld.lld");
}

export function resolveSbfObjcopy(opts: CliOptions): string {
	return sbfToolBesideClang(opts, "llvm-objcopy");
}

function sbfToolBesideClang(opts: CliOptions, tool: string): string {
	const clang = resolveBpfClang(opts);
	if (clang == "") return "";
	const path = join(dirname(clang), `${tool}${exeSuffix()}`);
	if (exists(path)) return path;
	return "";
}

// Linker script for SBPFv3, verbatim from the `link-script` field of
//   rustc --target=sbpfv3-solana-solana --print target-spec-json
// This is the authoritative layout, and it is NOT the same as the `sbf.ld` in
// agave's C SDK — that one is the v0 legacy layout (.text at 0, live .dynamic/
// .dynsym/.rel.dyn) and solana-sbpf rejects it with InvalidProgramHeader. The
// loader expects exactly two PT_LOAD headers: PF_R .rodata at 0x0 and PF_X
// .text at 0x1_0000_0000 (see solana-sbpf src/elf.rs, EXPECTED_PROGRAM_HEADERS).
//
// The /DISCARD/ of .data*/.bss* is what makes "no mutable globals" a hard
// requirement rather than advice: a program that keeps one fails the link with
// "relocation refers to a symbol in a discarded section" (verified) — loud, not
// silent, but still a wall until module-level DCE lands (docs/BARE.md Phase 3b).
const SBPF_LINK_SCRIPT = `PHDRS
{
  rodata PT_LOAD FLAGS(4);
  text PT_LOAD FLAGS(1);
  other PT_NULL FLAGS(0);
}

SECTIONS
{
  .rodata 0x000000000 : SUBALIGN(8) {
    BYTE(0);
    *(.rodata*)
    *(.data.rel.ro*)
    . = ALIGN(8);
  } :rodata
  .text 0x100000000 : {
     *(.text*)
  } :text
  /DISCARD/ : {
      *(.comment*)
      *(.eh_frame*)
      *(*hash*)
      *(.bss*)
      *(.data*)
      *(.rel.dyn*)
      *(.dynamic)
      *(.dynsym)
      *(.dynstr)
    }
}
`;

function sbfCompilerBuiltins(opts: CliOptions): string {
	const clang = resolveBpfClang(opts);
	if (clang == "") return "";
	const libDir = join(dirname(dirname(dirname(clang))), `rust/lib/rustlib/${SBF_TARGET}/lib`);
	if (!exists(libDir)) return "";
	for (const entry of readDir(libDir)) {
		if (entry.startsWith("libcompiler_builtins-") && entry.endsWith(".rlib")) return join(libDir, entry);
	}
	return "";
}

// Link SBF objects into a deployable Solana program (.so).
//
// The previous pipeline (clang -emit-llvm → llvm-link → `sbpf-linker` installed
// via cargo) is gone: objects compiled for the real `sbf` target link directly,
// and ld.lld ships inside platform-tools. --gc-sections drops unreferenced
// functions (verified: strips a dead function, 952 → 880 bytes), rooted at the
// `entrypoint` symbol via --entry.
//
// The deploy artifact is the linked file passed through `llvm-objcopy --strip-all`, as
// `cargo build-sbf` does; the unstripped link stays beside it as `<out>.debug`, the name
// `cargo build-sbf --debug` gives its copy, unless `strip` asks for none.
export function linkSolana(opts: CliOptions, oFiles: string[], outBinary: string, clang: string, lto: string, mode: number, strip: boolean): Result<void, ProcessError> {
	const lld = resolveSbfLinker(opts);
	if (lld == "") {
		return Result.err({
			kind: ProcessErrorKind.NotFound,
			command: "ld.lld",
			exitCode: 0,
			signal: 0,
			output: "",
			errorOutput: "",
			message: "ld.lld not found next to the SBF clang (platform-tools llvm/bin)",
		});
	}
	ensureDir(dirname(outBinary));
	let inputs = oFiles;
	if (sbfLto(lto)) {
		const merged = mergeSbfBitcode(lld, clang, oFiles, outBinary, mode);
		if (!merged.ok) return Result.err(merged.error);
		inputs = [merged.value];
	}
	const scriptPath = `${outBinary}.ld`;
	const w = writeFile(scriptPath, SBPF_LINK_SCRIPT);
	if (!w.ok) {
		return Result.err({
			kind: ProcessErrorKind.SpawnFailed,
			command: "linkSolana",
			exitCode: 1,
			signal: 0,
			output: "",
			errorOutput: "",
			message: `cannot write linker script ${scriptPath}`,
		});
	}
	const objcopy = resolveSbfObjcopy(opts);
	if (objcopy == "") {
		return Result.err({
			kind: ProcessErrorKind.NotFound,
			command: "llvm-objcopy",
			exitCode: 0,
			signal: 0,
			output: "",
			errorOutput: "",
			message: "llvm-objcopy not found next to the SBF clang (platform-tools llvm/bin)",
		});
	}
	const unstripped = `${outBinary}.debug`;
	const args = [
		"--threads=1",
		"-z",
		"notext",
		"--Bdynamic",
		"-shared",
		"--script",
		scriptPath,
		"--entry",
		"entrypoint",
		"--gc-sections",
		"--no-undefined",
		"-o",
		unstripped,
	];
	for (const oFile of inputs) args.push(oFile);
	const builtins = sbfCompilerBuiltins(opts);
	if (builtins != "") args.push(builtins);
	const r = execFileCapture(lld, args);
	if (!r.ok) return Result.err(r.error);
	const stripped = execFileCapture(objcopy, ["--strip-all", unstripped, outBinary]);
	if (!stripped.ok) return Result.err(stripped.error);
	if (strip) {
		const gone = remove(unstripped);
		if (!gone.ok) {
			return Result.err({
				kind: ProcessErrorKind.SpawnFailed,
				command: "linkSolana",
				exitCode: 1,
				signal: 0,
				output: "",
				errorOutput: "",
				message: `cannot remove ${unstripped}`,
			});
		}
	}
	return Result.ok(null);
}

function sbfLto(lto: string): boolean {
	return lto == "thin" || lto == "full";
}

function mergeSbfBitcode(lld: string, clang: string, oFiles: string[], outBinary: string, mode: number): Result<string, ProcessError> {
	const level = mode == MODE_DANGER ? "3" : "2";
	const bitcode = `${outBinary}.lto.bc`;
	const mergeArgs = ["--threads=1", "-shared", "--entry", "entrypoint", LLD_KEEP_TRAP_CALLEE, "--plugin-opt=emit-llvm", `--lto-O${level}`, "-o", bitcode];
	for (const oFile of oFiles) mergeArgs.push(oFile);
	const m = execFileCapture(lld, mergeArgs);
	if (!m.ok) return Result.err(m.error);
	const object = `${outBinary}.lto.o`;
	const c = runCc({ path: clang, args: [] }, ["-target", SBF_TARGET, `-O${level}`, "-fPIC", "-fdata-sections", "-ffunction-sections", "-mllvm", SBF_SINK_TO_COLD_EDGES, "-mllvm", SBF_KEEP_CONSTANTS_AT_USE, "-c", bitcode, "-o", object]);
	if (!c.ok) return Result.err(c.error);
	return Result.ok(object);
}

export function getCompilerName(ccOption: number, ccBinary: string): string {
	// Explicit binary overrides everything (--cc=x86_64-linux-gnu-gcc)
	if (ccBinary != "") return ccBinary;
	if (ccOption == 1) return "clang";
	if (ccOption == 2) return "gcc";
	// Reached only where resolveCC selects no compiler (an SBF build) or before it runs; zig is never chosen
	// here, only by --cc=zig.
	if (detectedCC == 0) {
		if (cmdExists("clang")) {
			detectedCC = 1;
		} else if (cmdExists("gcc")) {
			detectedCC = 2;
		} else {
			detectedCC = 3;
		}
	}
	if (detectedCC == 1) return "clang";
	if (detectedCC == 2) return "gcc";
	return "cc";
}

function isZigCC(cc: string): boolean {
	return cc == "zig cc" || cc.endsWith(" cc");
}

// -- C++ source support: per-file extension detection drives compiler + std-flag
// switch; a sticky flag drives the link-step driver switch so libc++ / libstdc++
// is linked automatically when needed.
//
// IMPORTANT — flag set timing: `_hasCppCompile` MUST be set at directive-
// resolution time (call `markCppCompile` from processCompileDirectives'
// main-thread loop), not just at compile time. Reason: the global content-
// addressed .o cache (cache.ms `tryRestoreFromGlobal`) restores byte-
// identical .o files without invoking compileCFile, so a compile-time-only
// flag-set would miss cache-hit .cpp paths and the linker would default to
// the C driver, losing libc++.

let _hasCppCompile = false;

export function isCppFile(path: string): boolean {
	if (path.endsWith(".cpp")) return true;
	if (path.endsWith(".cxx")) return true;
	if (path.endsWith(".cc"))  return true;
	if (path.endsWith(".c++")) return true;
	if (path.endsWith(".cp"))  return true;
	if (path.endsWith(".C"))   return true;
	if (path.endsWith(".CPP")) return true;
	if (path.endsWith(".mm"))  return true;
	return false;
}

// Public: mark a source path as needing the C++ link driver. Idempotent +
// monotone (once true, stays true). Called from compile.ms at directive
// resolution time so it covers all paths (fresh compile + local cache hit
// + global cache hit + per-build dedup skip).
export function markCppCompile(path: string): void {
	if (isCppFile(path)) _hasCppCompile = true;
}

// Map a C-compiler invocation to its C++ counterpart.
// "zig cc" → "zig c++", "clang" → "clang++", "gcc" → "g++", "cc" → "c++".
// Explicit binaries (e.g. "x86_64-linux-gnu-gcc") get best-effort suffix swap.
function toCppCompiler(cName: string): string {
	if (cName.endsWith(" cc")) return cName.slice(0, cName.length - 2) + "c++";
	if (basename(cName) == "clang") return cName + "++";
	if (basename(cName) == "clang.exe") return cName.slice(0, cName.length - 4) + "++.exe";
	if (cName == "gcc")    return "g++";
	if (cName == "cc")     return "c++";
	if (cName.endsWith("-gcc"))   return cName.slice(0, cName.length - 4) + "-g++";
	if (cName.endsWith("-clang")) return cName + "++";
	return cName;
}

// -- Cross-compilation target triple --
// Builds clang --target flag from os + cpu (e.g. "x86_64-unknown-linux-gnu").
// Returns "" if no cross-compilation is configured.

// Normalize Go-style CPU name to clang triple format.
function normalizeCpu(cpu: string): string {
	if (cpu == "amd64") return "x86_64";
	if (cpu == "arm64") return "aarch64";
	if (cpu == "386") return "i386";
	return cpu;  // riscv64, mips64, etc. pass through
}

// Build cross-compilation target flag.
// zig cc uses "-target x86_64-windows-gnu" (no --target= prefix, no -pc-/-unknown- infixes).
// clang/gcc uses "--target=x86_64-pc-windows-gnu".
// Caller is responsible for only invoking when actually cross-compiling
// (targetOs !== platform || cpuTarget !== "").
export function crossTargetFlag(targetOs: string, cpuTarget: string, abi: string, useZig: boolean): string {
	const cpu = normalizeCpu(buildCpu(targetOs, cpuTarget));
	if (targetOs == "bare" && cpu == "wasm32") {
		return useZig ? "-target wasm32-freestanding" : "--target=wasm32-unknown-unknown";
	}
	if (useZig) {
		// zig cc target format: cpu-os[-abi]
		let zigOs = targetOs;
		if (targetOs == "macos" || targetOs == "darwin") zigOs = "macos";
		if (targetOs == "windows") return `-target ${cpu}-windows-gnu`;
		if (targetOs == "linux") return `-target ${cpu}-linux-${abi == "musl" ? "musl" : "gnu"}`;
		if (targetOs == "android") return `-target ${cpu}-linux-android`;
		return `-target ${cpu}-${zigOs}`;
	}
	// Android/iOS: the toolchain owns the triple + sysroot (NDK API-specific clang
	// wrapper, or Xcode -isysroot). Emitting our own --target shadows the wrapper's
	// API level and breaks libc-header/sysroot resolution.
	if (targetOs == "android" || targetOs == "ios") return "";
	// clang/gcc target format: cpu-vendor-os[-abi]
	let triple = cpu;
	if (targetOs == "linux") {
		triple = `${cpu}-unknown-linux-${abi == "musl" ? "musl" : "gnu"}`;
	} else if (targetOs == "macos" || targetOs == "darwin") {
		triple = `${cpu}-apple-darwin`;
	} else if (targetOs == "windows") {
		triple = `${cpu}-pc-windows-gnu`;
	} else if (targetOs == "freebsd") {
		triple = `${cpu}-unknown-freebsd`;
	} else {
		triple = `${cpu}-unknown-${targetOs}`;
	}
	return `--target=${triple}`;
}

// -- Build mode flags --
// mode: 0=debug, 1=release, 2=danger
// Opt-level only. LTO strategy is a separate axis — see ltoFlags/opts.lto.

export function modeFlags(mode: number): string {
	return match (mode) {
		2 => " -O3 -w -DNDEBUG -ffp-contract=off -fno-strict-aliasing -fwrapv",
		1 => " -O2 -w -DNDEBUG -ffp-contract=off -fno-strict-aliasing",
		_ => " -O0 -g -ffp-contract=off -fno-strict-aliasing",
	};
}

test "a wasm build names its target unless the bundle config owns it" {
	for (const owned of [false, true]) {
		const opts = newCliOptions();
		assert applyArgs(opts, ["--os=wasm"], 0).ok;
		opts.ccConfigOwnsTarget = owned;
		const compile = cliCompileFlags(opts);
		assert compile.contains("-target wasm32-wasi") != owned;
		assert cliLinkFlags(compile, opts).contains("-target wasm32-wasi") != owned;
		assert cliLinkFlags(compile, opts).contains("-Wl,--gc-sections");
	}
}

test "every build mode keeps a*b+c as two roundings" {
	for (const mode of [0, 1, 2]) assert modeFlags(mode).indexOf("-ffp-contract=off") >= 0;
}

test "every build mode lets one memory be read through another type" {
	for (const mode of [0, 1, 2]) assert modeFlags(mode).indexOf("-fno-strict-aliasing") >= 0;
}

test "only --danger drops the signed overflow check, so only --danger asks C to wrap it" {
	assert modeFlags(2).indexOf("-fwrapv") >= 0;
	for (const mode of [0, 1]) assert modeFlags(mode).indexOf("-fwrapv") < 0;
}

test "an emcc link and an object compile of --danger carry the wrap flag" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["--os=emcc", "--danger"], 0).ok;
	assert cliLinkFlags(cliCompileFlags(opts), opts).indexOf("-fwrapv", 0) >= 0;
	const parts = objectCompileArgs(0, "clang -fno-pie", false, 2, "");
	assert parts.ok;
	assert parts.value.lead.includes("-fwrapv");
	const debug = objectCompileArgs(0, "clang -fno-pie", false, 0, "");
	assert debug.ok;
	assert !debug.value.lead.includes("-fwrapv");
}

test "emcc compile and link honor thin and full LTO" {
	for (const lto of ["thin", "full"]) {
		const opts = newCliOptions();
		opts.targetOs = "emcc";
		opts.lto = lto;
		const expected = ltoFlags(lto, "emcc").trim();
		const compile = cliCompileFlags(opts);
		assert compile.includes(expected);
		assert cliLinkFlags(compile, opts).includes(expected);
	}
}

test "emcc leaves LTO disabled when explicitly off" {
	const opts = newCliOptions();
	opts.targetOs = "emcc";
	opts.lto = "off";
	const compile = cliCompileFlags(opts);
	assert !compile.includes("-flto");
	assert !cliLinkFlags(compile, opts).includes("-flto");
}

function acceptsFilePrefixMap(cc: string): boolean {
	if (isZigCC(cc)) return true;
	const words = splitCcFlags(cc);
	const exe = words.ok && words.value.length > 0 ? words.value[0] : cc;
	const name = basename(exe);
	return isGnuGcc(exe) || name == "clang" || name == "clang.exe" || name.endsWith("-clang");
}

export function trimPrefixMapFlags(cc: string, projectRoot: string, supportRoot: string, packagesRoot: string): string[] {
	const flags: string[] = [];
	if (!acceptsFilePrefixMap(cc)) return flags;
	if (projectRoot != "") flags.push(quoteCcArg(`-ffile-prefix-map=${projectRoot}=.`));
	if (supportRoot != "") flags.push(quoteCcArg(`-ffile-prefix-map=${supportRoot}=msc`));
	if (packagesRoot != "") flags.push(quoteCcArg(`-ffile-prefix-map=${packagesRoot}=pkg`));
	return flags;
}

// -- LTO capability + strategy --
// One table, one place: which compiler/target pairs can link with LTO, and
// which should reach for it by default. Both halves of the decision live with
// the compiler, so resolveLto below must run right AFTER resolveCC — parseArgs
// cannot decide this (it runs before the compiler is known).

// GNU gcc (resolved names: "gcc", "x86_64-linux-gnu-gcc", "g++", …). macOS's
// /usr/bin/gcc is a clang shim, but auto-detection never resolves to the name
// "gcc" unless clang and zig are both absent, so this stays accurate.
function isGnuGcc(cc: string): boolean {
	return cc == "gcc" || cc == "g++" || cc.endsWith("-gcc") || cc.endsWith("-g++");
}

// Proven-broken pairs — an LTO link can NEVER succeed here, so even an
// explicit --lto= fails loud:
// - zig → Mach-O: zig replaced LLD with its own Mach-O linker, which has no
//   LTO path; `-fuse-ld=` is silently ignored, so there is no escape hatch.
//   Target-scoped: the linker is picked by object format, not by host.
// - zig → windows-gnu: the LTO link pulls in zigc.lib, whose MinGW math-shim
//   exports (__INF, __QNAN, __SNANL, nanl, …) are weak+hidden in bitcode and
//   get dropped during LTO internalization. A 3-line hello.c reproduces it at
//   every opt level. (Zig 0.16.0.)
export function ltoBroken(cc: string, targetOs: string): boolean {
	if (!isZigCC(cc)) return false;
	if (targetOs == "windows") return true;
	return targetOs == "darwin" || targetOs == "macos";
}

// Practicality on top of possibility: GNU gcc links -flto, but a whole-program link of this tree ran
// 40+ minutes without finishing — never a sane default, still allowed
// explicitly (informed choice, e.g. an overnight CI build).
function ltoDefaultOn(cc: string, targetOs: string): boolean {
	if (ltoBroken(cc, targetOs)) return false;
	if (isGnuGcc(cc)) return false;
	return true;
}

export function resolveLto(opts: CliOptions): void {
	const cc = opts.targetOs == "solana" ? "clang" : getCompilerName(opts.ccCompiler, opts.ccBinary);
	const ccName = isZigCC(cc) ? "zig cc" : cc;
	if (opts.appMode == "staticlib") {
		if (opts.lto != "" && opts.lto != "off") {
			writeStderr(`error: --lto=${opts.lto} cannot build a static library: its archive holds native objects a host's linker reads and the library renames.\n`);
			writeStderr("  → drop --lto.\n");
			stopBuild(opts);
		}
		opts.lto = "off";
		return;
	}
	if (opts.lto == "") {
		const wantsLto = opts.mode == MODE_DANGER || opts.mode == MODE_RELEASE;
		if (wantsLto && ltoDefaultOn(cc, opts.targetOs)) {
			opts.lto = "thin";
		} else {
			opts.lto = "off";
			if (opts.mode == MODE_DANGER) {
				writeStderr(`note: --danger builds without LTO for ${ccName} targeting ${opts.targetOs}.\n`);
			}
		}
		return;
	}
	if (opts.lto != "off" && ltoBroken(cc, opts.targetOs)) {
		const mac = opts.targetOs == "darwin" || opts.targetOs == "macos";
		const hint = mac ? "re-run with --cc=clang, or drop --lto" : "drop --lto";
		writeStderr(`error: ${ccName} cannot link with LTO targeting ${opts.targetOs}.\n`);
		writeStderr(`  → ${hint}.\n`);
		stopBuild(opts);
	}
}

// -- TSan capability --
// Same shape as LTO above. zig → Mach-O: a binary built with
// -fsanitize=thread segfaults at startup (exit 139) even for a 5-line
// pthread_create/join program, so no run through that pair can be trusted.
// Measured on zig 0.16.0 / macOS arm64; other targets are not known broken.
export function tsanBroken(cc: string, targetOs: string): boolean {
	if (!isZigCC(cc)) return false;
	return targetOs == "darwin" || targetOs == "macos";
}

// Runs right after resolveCC, before the header root is read from opts.ccCompiler; zig is only ever an
// explicit --cc=zig, so a proven-broken pair fails loud.
export function wasmSanitizerGap(opts: CliOptions): string {
	const wasm = opts.targetOs == "wasm" || (opts.targetOs == "bare" && opts.cpuTarget == "wasm32");
	if (opts.sanitize == "" || !wasm) return "";
	return `--sanitize=${opts.sanitize} is not available on wasm: a wasm build links no sanitizer runtime.\n  → drop --sanitize, or run the sanitizer on a native build.`;
}

export function resolveSanitizerCC(opts: CliOptions): void {
	const gap = wasmSanitizerGap(opts);
	if (gap != "") {
		writeStderr(`error: ${gap}\n`);
		stopBuild(opts);
	}
	if (!opts.sanitize.split(",").includes("thread")) return;
	if (!tsanBroken(getCompilerName(opts.ccCompiler, opts.ccBinary), opts.targetOs)) return;
	writeStderr(`error: zig cc cannot run --sanitize=thread targeting ${opts.targetOs}.\n`);
	writeStderr(`  → build without --cc=zig, or drop --sanitize=thread.\n`);
	stopBuild(opts);
}

// -- LTO strategy flags --
// Orthogonal to opt-level. Thin = parallel per-function LTO (fast link, ~full
// runtime); full = monolithic whole-program LTO (slow serial link). Rides the
// compile-flag string, which already flows to both compile and link commands.
// Spelling is per-compiler: -flto=thin is an LLVM spelling; GNU gcc calls its
// parallel variant -flto=auto and rejects "thin" outright.
export function ltoFlags(lto: string, cc: string): string {
	if (lto == "thin") return isGnuGcc(cc) ? " -flto=auto" : " -flto=thin";
	if (lto == "full") return " -flto";
	return "";
}

// -- Flag accumulation helpers --

// Append a flag to a space-separated flag string. No-op if flag is empty.
export function appendFlag(base: string, flag: string): string {
	if (flag == "") return base;
	if (base.length > 0) return `${base} ${flag}`;
	return flag;
}

// zig cc panics with a message on signed overflow and its siblings in a -O0 build; the prepared
// toolchain matches it with the compiler-rt runtime its bundle ships: the standalone one (file and line in
// the message, as zig's) on Linux and Windows, the minimal one on macOS, where compiler-rt builds the
// standalone one only as a dylib. A wasm build is forced to release, as zig's is, so it has none.
const CRASH_KEEPS_ITS_SIGNAL = "-DMS_UBSAN_LEAVES_SIGNALS=1";

export function debugUbFlags(opts: CliOptions): string {
	if (opts.ccCompiler != CC_PREPARED || !debugUbChecks(opts)) return "";
	const checks = `-fsanitize=${DEBUG_UB_CHECKS}`;
	if (opts.targetOs == "windows" || opts.targetOs == "linux") return `${checks} -fno-sanitize-recover=undefined ${CRASH_KEEPS_ITS_SIGNAL}`;
	return `${checks} -fsanitize-minimal-runtime -fno-sanitize-recover=undefined`;
}

// zig cc guards every frame that holds an array in a -O0 build that links libc; the prepared toolchain passes
// the same pair. A wasm build is forced to release, so it has none. On Windows clang's MinGW driver links
// libssp.a and libssp_nonshared.a for a protected frame, which the bundle's Windows runtime carries.
export function debugStackProtector(opts: CliOptions): string {
	if (opts.ccCompiler != CC_PREPARED || opts.mode != MODE_DEBUG) return "";
	if (opts.targetOs != "linux" && opts.targetOs != "macos" && opts.targetOs != "darwin" && opts.targetOs != "windows") return "";
	return "-fstack-protector-strong --param ssp-buffer-size=4";
}

export function stripUnwindFlags(opts: CliOptions): string {
	if (!opts.strip || opts.targetOs != "linux" || opts.sanitize != "") return "";
	return "-fno-asynchronous-unwind-tables -fno-unwind-tables";
}

const LIBRARY_HIDES_INTERNALS = "-fvisibility=hidden -DMS_LIB_BUILD";

export function foreignSourceFlags(flags: string): string {
	return flags.replace(LIBRARY_HIDES_INTERNALS, "-DMS_LIB_BUILD");
}

export function cliCompileFlags(opts: CliOptions): string {
	let flags = "";
	// Solana/SBF: completely different flag set, skip everything else.
	// The triple is the Solana one, NOT `bpfel`: bpfel is Linux kernel BPF, a
	// different ABI the Solana VM will not run. `sbpfv3-solana-solana` is the
	// current network target (platform-tools >= v1.53 — earlier releases shipped
	// the name with a different LLVM definition; see the platform-tools README).
	if (opts.targetOs == "solana") {
		flags = appendFlag(flags, `-target ${SBF_TARGET}`);
		flags = appendFlag(flags, "-ffreestanding -fno-builtin");
		flags = appendFlag(flags, "-fPIC");
		flags = appendFlag(flags, "-fvisibility=hidden");
		// Per-symbol sections so the --gc-sections at link time can strip what
		// the program does not reach.
		flags = appendFlag(flags, "-fdata-sections -ffunction-sections");
		flags = appendFlag(flags, `-mllvm ${SBF_SINK_TO_COLD_EDGES}`);
		flags = appendFlag(flags, `-mllvm ${SBF_KEEP_CONSTANTS_AT_USE}`);
		if (sbfLto(opts.lto)) flags = appendFlag(flags, "-flto");
		const rtDir = resolveRuntimeDir();
		if (rtDir != "") flags = appendFlag(appendFlag(flags, "-isystem"), quoteCcArg(`${rtDir}/runtime/freestanding`));
		if (opts.passC != "") flags = appendFlag(flags, opts.passC);
		return flags;
	}
	// Emscripten (browser WASM): emcc handles everything
	if (opts.targetOs == "emcc") {
		flags = appendFlag(flags, ltoFlags(opts.lto, "emcc"));
		if (opts.passC != "") flags = appendFlag(flags, opts.passC);
		return flags;
	}
	// WASM32-WASI: zig cc handles sysroot + libc automatically
	if (opts.targetOs == "wasm") {
		if (!opts.ccConfigOwnsTarget) flags = appendFlag(flags, "-target wasm32-wasi");
		flags = appendFlag(flags, "-fdata-sections -ffunction-sections");
		if (opts.passC != "") flags = appendFlag(flags, opts.passC);
		return flags;
	}
	if (opts.targetOs == "bare" && opts.cpuTarget == "wasm32") {
		const useZig = isZigCC(getCompilerName(opts.ccCompiler, opts.ccBinary));
		flags = appendFlag(flags, crossTargetFlag(opts.targetOs, opts.cpuTarget, opts.abi, useZig));
		flags = appendFlag(flags, "-ffreestanding -fno-builtin -DMS_FREESTANDING_LIBC");
		flags = appendFlag(flags, "-fdata-sections -ffunction-sections");
		const rtDir = resolveRuntimeDir();
		if (rtDir != "") {
			flags = appendFlag(flags, "-isystem");
			flags = appendFlag(flags, quoteCcArg(`${rtDir}/runtime/freestanding/wasm`));
		}
		return appendFlag(flags, opts.passC);
	}
	// Cross-compilation target triple
	// zig cc: -target cpu-os-abi (bundled sysroot, no --target= prefix)
	// clang/gcc: --target=cpu-vendor-os-abi
	// Trigger when actually crossing (target differs from host OS, or CPU explicit).
	// "bare" is freestanding (no OS) — needs target flag only if CPU is set.
	if (!opts.ccConfigOwnsTarget && namesTarget(opts)) {
		const useZig = isZigCC(getCompilerName(opts.ccCompiler, opts.ccBinary));
		const ct = crossTargetFlag(opts.targetOs, opts.cpuTarget, opts.abi, useZig);
		if (ct != "") flags = appendFlag(flags, ct);
	}
	// Linux requires _GNU_SOURCE for POSIX APIs (clock_gettime, getaddrinfo, etc.)
	if (opts.targetOs == "linux") {
		flags = appendFlag(flags, "-D_GNU_SOURCE");
	}
	if (opts.targetOs == "windows" && opts.ccCompiler != CC_PREPARED && !isZigCC(getCompilerName(opts.ccCompiler, opts.ccBinary))) {
		flags = appendFlag(flags, "-D_WIN32_WINNT=0x0A00");
	}
	if (opts.sanitize != "") flags = appendFlag(flags, `-fsanitize=${opts.sanitize}`);
	if (opts.ccCompiler == CC_PREPARED &&
		opts.sanitize.split(",").includes("undefined")) {
		flags = appendFlag(flags, "-fno-sanitize-recover=undefined");
	}
	flags = appendFlag(flags, debugUbFlags(opts));
	flags = appendFlag(flags, debugStackProtector(opts));
	// Linker DCE: place each function/data in its own section so the linker can strip unused ones
	flags = appendFlag(flags, "-fdata-sections");
	flags = appendFlag(flags, "-ffunction-sections");
	if (!opts.isHcr && (opts.appMode == "lib" || opts.appMode == "staticlib")) flags = appendFlag(flags, LIBRARY_HIDES_INTERNALS);
	if (!opts.isHcr && opts.appMode == "lib") flags = appendFlag(flags, "-DMS_LIB_SELF_INIT");
	if (opts.mainPrefix != "") flags = appendFlag(flags, `-DMS_MAIN_PREFIX=${opts.mainPrefix}`);
	flags = appendFlag(flags, stripUnwindFlags(opts));
	// LTO strategy — emitted into the compile flags, which also flow to the link
	// command (allLink = cliLinkFlags(allFlags)); thin bitcode + -flto=thin at
	// link enables the parallel ThinLTO backend. opts.lto is final here:
	// resolveLto ran right after resolveCC.
	flags = appendFlag(flags, ltoFlags(opts.lto, getCompilerName(opts.ccCompiler, opts.ccBinary)));
	if (opts.isHcr || opts.appMode == "lib" || opts.appMode == "staticlib") flags = appendFlag(flags, "-fPIC");
	if (opts.isHcr && !isGnuGcc(getCompilerName(opts.ccCompiler, opts.ccBinary))) flags = appendFlag(flags, "-fdebug-compilation-dir=.");
	const roots = trimRootList(opts);
	if (roots.length > 0) {
		for (const f of trimPrefixMapFlags(getCompilerName(opts.ccCompiler, opts.ccBinary), roots[0], roots[1], roots[2])) flags = appendFlag(flags, f);
	}
	flags = appendFlag(flags, opts.passC);
	return flags;
}

export function trimRootList(opts: CliOptions): string[] {
	if (!opts.trimpath) return [];
	const packages = cacheRoot();
	return [opts.projectRoot, resolveRuntimeDir(), packages != "" ? `${packages}/extracted` : ""];
}

const MACOS_MAIN_THREAD_STACK_16MB = "-Wl,-stack_size,0x1000000";
const WINDOWS_MAIN_THREAD_STACK_16MB = "-Wl,--stack,16777216";

// Build link-phase flags on top of compile flags. A linker takes the last of a repeated option, so
// msc's own defaults come first, then what the program's modules declare, then the command line's passL.
//
// forceExe: the caller needs an executable whatever --app / --hcr say. Only
// cmdTest passes it — the test binary is run via execFile.
export function cliLinkFlags(base: string, opts: CliOptions, forceExe: boolean = false, declared: readonly string[] = []): string {
	// Solana: linkSolana drives ld.lld with its own flag set (linker script,
	// entry symbol, gc-sections) — none of the cc-driver flags apply.
	if (opts.targetOs == "solana") return requestedLast(appendFlag(base, opts.strip ? "debug-copy=off" : "debug-copy=on"), declared, opts.passL);
	// Emscripten: emcc links to .js + .wasm bundle
	if (opts.targetOs == "emcc") {
		let eflags = appendFlag(base, "-sWASM=1 -sALLOW_MEMORY_GROWTH=1");
		eflags = appendFlag(eflags, modeFlags(opts.mode));
		return requestedLast(eflags, declared, opts.passL);
	}
	// WASM: zig cc links with -target wasm32-wasi, strip dead sections + debug info
	if (opts.targetOs == "wasm") {
		let wflags = opts.ccConfigOwnsTarget ? base : appendFlag(base, "-target wasm32-wasi");
		wflags = appendFlag(wflags, "-Wl,--gc-sections -Wl,--strip-all");
		return requestedLast(wflags, declared, opts.passL);
	}
	if (opts.targetOs == "bare" && opts.cpuTarget == "wasm32") {
		let flags = appendFlag(base, "-nostdlib -Wl,--gc-sections");
		if (isZigCC(getCompilerName(opts.ccCompiler, opts.ccBinary))) {
			flags = appendFlag(flags, "-lcompiler_rt");
		}
		if (!forceExe && (opts.appMode == "lib" || opts.appMode == "staticlib")) {
			flags = appendFlag(flags, "-Wl,--no-entry");
		}
		if (opts.strip) flags = appendFlag(flags, "-Wl,--strip-all");
		return requestedLast(flags, declared, opts.passL);
	}
	let flags = base;
	let passL = opts.passL;
	if (opts.strip) flags = appendFlag(flags, "-s");
	if (!forceExe && (opts.isHcr || opts.appMode == "lib")) {
		flags = appendFlag(flags, "-shared");
	}
	if (opts.targetOs == "linux") {
		flags = appendFlag(flags, "-Wl,--gc-sections");
		flags = appendFlag(flags, "-lpthread");
	} else if (opts.targetOs == "windows") {
		flags = appendFlag(flags, "-Wl,--gc-sections");
		flags = appendFlag(flags, "-lws2_32");
		flags = appendFlag(flags, "-lmswsock");
		flags = appendFlag(flags, "-lbcrypt");
		if (!isZigCC(getCompilerName(opts.ccCompiler, opts.ccBinary))) {
			flags = appendFlag(flags, "-Wl,-Bstatic -lpthread");
			if (passL != "") passL = `-Wl,-Bdynamic ${passL} -Wl,-Bstatic`;
		}
		if (opts.ccCompiler == CC_PREPARED && !`${flags} ${passL}`.split(" ").includes("-shared")) flags = appendFlag(flags, WINDOWS_MAIN_THREAD_STACK_16MB);
	} else if (opts.targetOs == "darwin" || opts.targetOs == "macos") {
		flags = appendFlag(flags, "-Wl,-dead_strip");
		if (opts.ccCompiler == CC_PREPARED && !`${flags} ${passL}`.split(" ").includes("-shared")) flags = appendFlag(flags, MACOS_MAIN_THREAD_STACK_16MB);
	}
	return requestedLast(flags, declared, passL);
}

function requestedLast(defaults: string, declared: readonly string[], passL: string): string {
	let flags = defaults;
	for (const flag of declared) flags = appendFlag(flags, flag);
	return appendFlag(flags, passL);
}

test "the link line ends with the command line's passL, after a module's link flags and msc's defaults" {
	for (const os of ["macos", "linux", "windows", "emcc", "wasm", "bare", "solana"]) {
		const opts = newCliOptions();
		opts.targetOs = os;
		opts.ccCompiler = CC_PREPARED;
		if (os == "bare") opts.cpuTarget = "wasm32";
		assert cliLinkFlags("base", opts, false, ["-Lmodule"]).endsWith("-Lmodule"), os;
		opts.passL = "-Lasked";
		const flags = cliLinkFlags("base", opts, false, ["-Lmodule"]);
		assert flags.endsWith(os == "windows" ? "-Lmodule -Wl,-Bdynamic -Lasked -Wl,-Bstatic" : "-Lmodule -Lasked"), `${os}: ${flags}`;
		if (os == "macos" || os == "windows") assert flags.indexOf("stack") < flags.indexOf("-Lmodule"), flags;
	}
}

test "a library passL names on Windows may be a DLL's import library, though msc links winpthread statically before it" {
	const opts = newCliOptions();
	opts.targetOs = "windows";
	opts.ccCompiler = CC_PREPARED;
	opts.passL = "-lfoo";
	const flags = cliLinkFlags("", opts);
	assert flags.lastIndexOf("-B", flags.indexOf("-lfoo")) == flags.indexOf("-Bdynamic -lfoo"), flags;
}

test "a passL that asks for a shared library drops the main-thread stack default" {
	const opts = newCliOptions();
	opts.targetOs = "macos";
	opts.ccCompiler = CC_PREPARED;
	opts.passL = "-shared";
	assert !cliLinkFlags("", opts).contains("-stack_size");
}

test "a prepared macOS executable asks for the 16 MB main-thread stack, a library and other compilers do not" {
	const opts = newCliOptions();
	opts.targetOs = "macos";
	opts.ccCompiler = CC_PREPARED;
	assert cliLinkFlags("", opts).contains("-Wl,-stack_size,0x1000000");
	opts.appMode = "lib";
	assert !cliLinkFlags("", opts).contains("-stack_size");
	assert cliLinkFlags("", opts, true).contains("-Wl,-stack_size,0x1000000");
	opts.appMode = "console";
	opts.ccCompiler = 0;
	opts.ccBinary = "zig cc";
	assert !cliLinkFlags("", opts).contains("-stack_size");
	opts.ccCompiler = CC_PREPARED;
	opts.targetOs = "linux";
	assert !cliLinkFlags("", opts).contains("-stack_size");
}

test "a prepared Windows executable asks for the 16 MB main-thread stack, a library and other compilers do not" {
	const opts = newCliOptions();
	opts.targetOs = "windows";
	opts.ccCompiler = CC_PREPARED;
	assert cliLinkFlags("", opts).contains("-Wl,--stack,16777216");
	opts.appMode = "lib";
	assert !cliLinkFlags("", opts).contains("--stack");
	assert cliLinkFlags("", opts, true).contains("-Wl,--stack,16777216");
	opts.appMode = "console";
	opts.ccCompiler = 0;
	opts.ccBinary = "zig cc";
	assert !cliLinkFlags("", opts).contains("--stack");
}

// -- Build command construction --

export struct ToolCommand {
	path: string;
	args: string[];
}

export function compilerInvocation(ccOption: number, ccBinary: string): Result<ToolCommand, ProcessError> {
	if (ccOption == CC_PREPARED && ccBinary == "") return Result.err(processError(ProcessErrorKind.Unknown, ccBinary, "prepared compiler invocation has no binary"));
	const base = getCompilerName(ccOption, ccBinary);
	if (ccBinary == "") {
		if (isZigCC(base)) return Result.ok({ path: base.slice(0, base.length - 3), args: ["cc"] });
		return Result.ok({ path: base, args: [] });
	}
	if (ccBinary == "emcc" && platform == "windows") return emccInvocation();
	const words = splitCcFlags(ccBinary);
	if (!words.ok) return Result.err(processError(ProcessErrorKind.Unknown, ccBinary, `--cc: ${words.error}`));
	if (words.value.length == 0) return Result.err(processError(ProcessErrorKind.Unknown, ccBinary, "--cc names no compiler"));
	const args: string[] = [];
	for (let i = 1; i < words.value.length; i++) args.push(words.value[i]);
	return Result.ok({ path: words.value[0], args });
}

export struct EmccLookup {
	command: ToolCommand;
	config: string;
}

const EMCC_WIN_NAMES: string[] = ["emcc.exe", "emcc.cmd", "emcc.bat"];

type PathHas = (path: string) => boolean;

function forwardSlashes(path: string): string {
	return path.replaceAll("\\", "/");
}

// emsdk ships emcc as emcc.bat, which CreateProcess does not resolve and which needs cmd /c with its
// quoting; emcc.py run by the emsdk's own python avoids both. `config` is the EM_CONFIG to export, or
// "" when EM_CONFIG is already set or the root has none.
export function findEmcc(
	getEnv: (name: string) => string,
	has: PathHas,
	list: (dir: string) => string[],
): Result<EmccLookup, string> {
	const looked: string[] = [];
	const emsdk = forwardSlashes(getEnv("EMSDK"));
	let scriptDir = "";
	if (emsdk != "") {
		const dir = `${emsdk}/upstream/emscripten`;
		looked.push(`${dir}/emcc.py (EMSDK)`);
		if (has(`${dir}/emcc.py`)) scriptDir = dir;
	}
	if (scriptDir == "") {
		for (const entry of getEnv("PATH").split(";")) {
			const dir = forwardSlashes(entry);
			if (dir == "") continue;
			for (const name of EMCC_WIN_NAMES) {
				if (!has(`${dir}/${name}`)) continue;
				if (name == "emcc.exe") {
					return Result.ok({
						command: { path: `${dir}/${name}`, args: [] },
						config: "",
					});
				}
				looked.push(`${dir}/${name} (PATH, no emcc.py beside it)`);
				if (has(`${dir}/emcc.py`)) scriptDir = dir;
				break;
			}
			if (scriptDir != "") break;
		}
		if (scriptDir == "") {
			looked.push("emcc.exe, emcc.cmd, emcc.bat in every PATH directory");
		}
	}
	if (scriptDir == "") {
		return Result.err(
			`emcc not found for --os=emcc; looked at ${looked.join(", ")}. Set EMSDK to the emsdk root or put emcc on PATH`,
		);
	}
	const root = emsdk != "" ? emsdk : dirname(dirname(scriptDir));
	const python = emsdkPython(getEnv, has, list, root);
	if (python == "") {
		return Result.err(
			`emcc.py found at ${scriptDir} but no emsdk python: looked at EMSDK_PYTHON and ${root}/python/*/python.exe`,
		);
	}
	const config = `${root}/.emscripten`;
	return Result.ok({
		command: { path: python, args: [`${scriptDir}/emcc.py`] },
		config: getEnv("EM_CONFIG") == "" && has(config) ? config : "",
	});
}

function emsdkPython(
	getEnv: (name: string) => string,
	has: PathHas,
	list: (dir: string) => string[],
	root: string,
): string {
	const named = forwardSlashes(getEnv("EMSDK_PYTHON"));
	if (named != "" && has(named)) return named;
	for (const entry of list(`${root}/python`)) {
		const version = entry.endsWith("/") ? entry.slice(0, entry.length - 1) : entry;
		const candidate = `${root}/python/${version}/python.exe`;
		if (has(candidate)) return candidate;
	}
	return "";
}

function emccInvocation(): Result<ToolCommand, ProcessError> {
	const found = findEmcc((name: string) => env.get(name), (path: string) => exists(path), (dir: string) => exists(dir) ? readDir(dir) : []);
	if (!found.ok) return Result.err(processError(ProcessErrorKind.Unknown, "emcc", found.error));
	if (found.value.config != "") env.set("EM_CONFIG", found.value.config);
	return Result.ok(found.value.command);
}

test "emcc is found through EMSDK and run as emsdk python on emcc.py" {
	const files = ["C:/sdk/upstream/emscripten/emcc.py", "C:/sdk/python/3.13_64bit/python.exe", "C:/sdk/.emscripten"];
	const r = findEmcc((name: string) => name == "EMSDK" ? "C:\\sdk" : "", (path: string) => files.includes(path), (dir: string) => ["3.13_64bit/"]);
	assert r.ok;
	assert r.value.command.path == "C:/sdk/python/3.13_64bit/python.exe";
	assert r.value.command.args.join("|") == "C:/sdk/upstream/emscripten/emcc.py";
	assert r.value.config == "C:/sdk/.emscripten";
}

test "emcc.bat on PATH resolves to the emsdk beside it, and an explicit EM_CONFIG is kept" {
	const files = ["C:/sdk/upstream/emscripten/emcc.bat", "C:/sdk/upstream/emscripten/emcc.py", "C:/sdk/python/p/python.exe", "C:/sdk/.emscripten"];
	const r = findEmcc((name: string) => name == "PATH" ? "C:\\bin;C:\\sdk\\upstream\\emscripten" : name == "EM_CONFIG" ? "D:/own" : "", (path: string) => files.includes(path), (dir: string) => ["p"]);
	assert r.ok;
	assert r.value.command.args.join("|") == "C:/sdk/upstream/emscripten/emcc.py";
	assert r.value.config == "";
}

test "emcc not found names every place it looked" {
	const r = findEmcc((name: string) => name == "EMSDK" ? "C:/sdk" : name == "PATH" ? "C:/bin" : "", (path: string) => false, (dir: string) => []);
	assert !r.ok;
	assert r.error.indexOf("C:/sdk/upstream/emscripten/emcc.py", 0) >= 0;
	assert r.error.indexOf("PATH", 0) >= 0;
}

test "an absolute Clang invocation keeps its directory for the C++ driver" {
	assert toCppCompiler("/toolchain with spaces/bin/clang") == "/toolchain with spaces/bin/clang++";
	assert toCppCompiler("C:/toolchain/bin/clang.exe") == "C:/toolchain/bin/clang++.exe";
	assert toCppCompiler("clang") == "clang++";
}

test "prepared C++ commands prepend their config without changing C or explicit compilers" {
	const invocation = `"/prepared with spaces/bin/clang" --no-default-config "--config=/prepared with spaces/runtime/target.cfg"`;
	const c = compilerCommand(CC_PREPARED, invocation, false);
	assert c.ok;
	assert c.value.path == "/prepared with spaces/bin/clang";
	assert c.value.args.join("|") == "--no-default-config|--config=/prepared with spaces/runtime/target.cfg";
	const cpp = compilerCommand(CC_PREPARED, invocation, true);
	assert cpp.ok;
	assert cpp.value.path == "/prepared with spaces/bin/clang++";
	assert cpp.value.args.join("|") == "--no-default-config|--config=/prepared with spaces/runtime/target.cxx.cfg|--config=/prepared with spaces/runtime/target.cfg";
	const explicit = compilerCommand(0, invocation, true);
	assert explicit.ok;
	assert explicit.value.args.join("|") == c.value.args.join("|");
}

test "prepared DLL config pairs and SDK-only C++ commands keep their native shape" {
	const dll = compilerCommand(CC_PREPARED, "/prepared/clang --no-default-config --config=/prepared/target.dll.cfg", true);
	assert dll.ok;
	assert dll.value.args.join("|") == "--no-default-config|--config=/prepared/target.dll.cxx.cfg|--config=/prepared/target.dll.cfg";
	const sdk = compilerCommand(CC_PREPARED, "/prepared/clang --no-default-config", true);
	assert sdk.ok;
	assert sdk.value.path == "/prepared/clang++";
	assert sdk.value.args.join("|") == "--no-default-config";
	assert !compilerInvocation(CC_PREPARED, "").ok;
	assert !compilerCommand(CC_PREPARED, "/prepared/clang --config=/prepared/not-a-config", true).ok;
}

export function compilerCommand(ccOption: number, ccBinary: string, isCpp: boolean): Result<ToolCommand, ProcessError> {
	const r = compilerInvocation(ccOption, ccBinary);
	if (!r.ok) return r;
	return compilerLanguageCommand(ccOption, r.value, isCpp);
}

function compilerLanguageCommand(ccOption: number, command: ToolCommand, isCpp: boolean): Result<ToolCommand, ProcessError> {
	if (!isCpp) return Result.ok(command);
	if (command.args.length > 0 && command.args[0] == "cc") {
		command.args[0] = "c++";
		return Result.ok(command);
	}
	if (ccOption != CC_PREPARED) return Result.ok({ path: toCppCompiler(command.path), args: command.args });
	const args: string[] = [];
	for (const arg of command.args) {
		if (arg.startsWith("--config=")) {
			if (!arg.endsWith(".cfg")) return Result.err(processError(ProcessErrorKind.Unknown, command.path, `prepared C++ config requires a .cfg target: ${arg}`));
			args.push(arg.slice(0, arg.length - 4) + ".cxx.cfg");
		}
		args.push(arg);
	}
	return Result.ok({ path: toCppCompiler(command.path), args });
}


function appendParsedFlags(command: string, args: string[], flags: string): Result<void, ProcessError> {
	const parsed = splitCcFlags(flags);
	if (!parsed.ok) {
		return Result.err(processError(ProcessErrorKind.Unknown, command, parsed.error));
	}
	for (const arg of parsed.value) args.push(arg);
	return Result.ok(null);
}

// Solana platform-tools LLVM prints a frame over 4,096 bytes as "Error: ..." on stderr and
// exits 0; the program then overwrites the next frame at run time.
function reportsSbfError(errorOutput: string): boolean {
	for (const line of errorOutput.split("\n")) {
		if (line.startsWith("Error: ")) return true;
	}
	return false;
}

export const SBF_MAIN_NOINLINE_FLAG = "-DMS_SOL_MAIN_NOINLINE";

export function reportsSbfFrameOverflow(err: ProcessError): boolean {
	return err.errorOutput.contains("overflows the maximum allowed frame space");
}

function runCc(command: Readonly<ToolCommand>, args: string[]): Result<string, ProcessError> {
	if (!args.includes(SBF_TARGET)) return execFileCapture(command.path, args);
	const run = execFileResult(command.path, args);
	if (!run.started) return Result.err(spawnFailed(command.path, "fork/exec failed"));
	if (!run.pipeOk) {
		return Result.err(pipeError(command.path, "failed to drain stdout/stderr from child"));
	}
	if (run.signal != 0) {
		return Result.err(signalTerminated(command.path, run.signal, run.output, run.errorOutput));
	}
	if (run.exitCode != 0) {
		return Result.err(nonZeroExit(command.path, run.exitCode, run.output, run.errorOutput));
	}
	if (reportsSbfError(run.errorOutput)) {
		return Result.err(nonZeroExit(command.path, 1, run.output, run.errorOutput));
	}
	return Result.ok(run.output);
}

// zig cc's own cache pass costs more than clang/lld on a small input: its `-###` plan run
// directly gives the same output faster (WSL 2026-10-03: compile 64→40 ms, link 39→10 ms).
export struct CcPlan {
	exe: string;
	args: string[];
	input: string;
	output: string;
	outputStem: string;
	deps: string;
	implib: string;
	implibStub: string;
}

export const NO_PLAN: CcPlan = { exe: "", args: [], input: "", output: "", outputStem: "", deps: "", implib: "", implibStub: "" };

const IMPLIB_FLAG = "-Wl,--out-implib,";

const PLAN_TAG = "msc-plan-";
let _planDir = "";
const _plans = new HashMap<string, CcPlan>();
let _plansOn = false;

export function driverPlansOn(): boolean {
	return _plansOn;
}

export function useDriverPlans(on: boolean): void {
	_plansOn = on;
}

function planDir(): string {
	if (_planDir != "") return _planDir;
	const temp = env.get("TEMP") != "" ? env.get("TEMP") : env.get("TMPDIR") != "" ? env.get("TMPDIR") : "/tmp";
	_planDir = join(temp, "msc-plan");
	ensureDir(_planDir);
	return _planDir;
}

export function toolchainHeaderRoot(ccOption: number, ccBinary: string): string {
	const command = compilerInvocation(ccOption, ccBinary);
	if (command.ok && ccOption == CC_PREPARED) return dirname(dirname(command.value.path));
	if (!command.ok || !isZigDriver(command.value)) return "";
	let path = command.value.path;
	const found = findOnPath(path);
	if (found != "") path = found;
	return `${dirname(path)}/lib`;
}

test "a prepared bundle owns the headers under its root, an explicit clang owns none" {
	assert toolchainHeaderRoot(CC_PREPARED, `"/prepared with spaces/bin/clang" --no-default-config --config=/prepared/target.cfg`) == "/prepared with spaces";
	assert toolchainHeaderRoot(CC_PREPARED, "") == "";
	assert toolchainHeaderRoot(0, "/usr/bin/clang") == "";
}

function isZigDriver(command: Readonly<ToolCommand>): boolean {
	const name = basename(command.path).toLowerCase();
	return (name == "zig" || name == "zig.exe") && command.args.length > 0 && (command.args[0] == "cc" || command.args[0] == "c++");
}

function targetTriple(args: string[]): string {
	let triple = "";
	for (let i = 0; i < args.length; i += 1) {
		if (args[i].startsWith("--target=")) triple = args[i].slice(9, args[i].length);
		else if (args[i] == "-target" && i + 1 < args.length) triple = args[i + 1];
	}
	if (triple != "") return triple;
	for (const arg of args) {
		if (arg.startsWith("--config=")) triple = basename(arg.slice(9, arg.length));
	}
	return triple;
}

const PREPARED_DWARF_VERSION = 4;

function emitsCodeView(command: Readonly<ToolCommand>, lead: Readonly<string[]>, trail: Readonly<string[]>): boolean {
	const name = basename(command.path).toLowerCase();
	if (!isZigDriver(command) && name.indexOf("clang", 0) < 0) return false;
	const args: string[] = [];
	for (const arg of command.args) args.push(arg);
	for (const arg of lead) args.push(arg);
	for (const arg of trail) args.push(arg);
	const triple = targetTriple(args);
	if (triple == "") return platform == "windows";
	return triple.indexOf("windows", 0) >= 0 || triple.indexOf("mingw", 0) >= 0;
}

function withoutExtension(path: string): string {
	const slash = Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\"));
	const dot = path.lastIndexOf(".");
	return dot > slash ? path.substring(0, dot) : path;
}

function planTokens(line: string): string[] {
	const tokens: string[] = [];
	const n = line.length;
	let i = 0;
	while (i < n) {
		while (i < n && (line.charCodeAt(i) == 32 || line.charCodeAt(i) == 9 || line.charCodeAt(i) == 13)) i += 1;
		if (i >= n) break;
		if (line.charCodeAt(i) != 34) {
			const start = i;
			while (i < n && line.charCodeAt(i) != 32 && line.charCodeAt(i) != 9 && line.charCodeAt(i) != 13) i += 1;
			tokens.push(line.substring(start, i));
			continue;
		}
		i += 1;
		const pieces: string[] = [];
		let start = i;
		while (i < n && line.charCodeAt(i) != 34) {
			if (line.charCodeAt(i) == 92 && i + 1 < n) {
				pieces.push(line.substring(start, i));
				start = i + 1;
				i += 2;
				continue;
			}
			i += 1;
		}
		pieces.push(line.substring(start, i));
		tokens.push(pieces.join(""));
		i += 1;
	}
	return tokens;
}

function adoptDriverObject(tokens: string[], input: string, output: string): void {
	const stem = withoutExtension(basename(input));
	for (let k = 0; k < tokens.length; k += 1) {
		const token = tokens[k];
		if (token == output || token.indexOf(stem, 0) < 0) continue;
		if (token.startsWith("-object-file-name=")) tokens[k] = `-object-file-name=${output}`;
		else if (token.endsWith(`${stem}.obj`) || token.endsWith(`${stem}.o`)) tokens[k] = output;
	}
}

function capturePlan(command: ToolCommand, argv: string[], isLink: boolean, input: string, output: string, outputStem: string, deps: string, implib: string = "", implibStub: string = ""): CcPlan {
	const r = execFileResult(command.path, argv);
	if (!r.started || r.signal != 0) return NO_PLAN;
	const lines: string[] = [];
	for (const raw of `${r.errorOutput}\n${r.output}`.split("\n")) {
		const line = raw.trim();
		const isPlanLine = isLink
			? line.startsWith("ld.lld ") || line.startsWith("lld-link ")
			: line.indexOf("\"-cc1\"", 0) >= 0;
		if (isPlanLine) lines.push(line);
	}
	if (lines.length != 1) return NO_PLAN;
	const tokens = planTokens(lines[0]);
	if (tokens.length < 2) return NO_PLAN;
	if (!isLink) adoptDriverObject(tokens, input, output);
	let inputs = 0;
	let outputs = 0;
	let depFiles = 0;
	for (const token of tokens) {
		if (token.indexOf(PLAN_TAG, 0) < 0) continue;
		if (token == input) inputs += 1;
		else if (token == output) outputs += 1;
		else if (!isLink && token == `-object-file-name=${output}`) continue;
		else if (deps != "" && token == deps) depFiles += 1;
		else if (!isLink && token == basename(input)) continue;
		else if (outputStem != "" && token.indexOf(basename(outputStem), 0) >= 0) continue;
		else if (implibStub != "" && token.indexOf(implibStub, 0) >= 0) continue;
		else return NO_PLAN;
	}
	if (inputs != 1 || (!isLink && outputs != 1) || depFiles != (deps != "" ? 1 : 0)) return NO_PLAN;
	const args: string[] = [];
	for (let k = isLink ? 0 : 1; k < tokens.length; k += 1) args.push(tokens[k]);
	return { exe: isLink ? command.path : tokens[0], args, input, output, outputStem, deps, implib, implibStub };
}

function planArgs(plan: Readonly<CcPlan>, inputs: string[], output: string, deps: string): string[] {
	const args: string[] = [];
	const realStem = withoutExtension(output);
	for (const token of plan.args) {
		if (token == plan.input) {
			for (const input of inputs) args.push(input);
		} else if (token == plan.output) {
			args.push(output);
		} else if (plan.outputStem == "" && token == `-object-file-name=${plan.output}`) {
			args.push(`-object-file-name=${output}`);
		} else if (plan.deps != "" && token == plan.deps) {
			args.push(deps);
		} else if (plan.outputStem == "" && token == basename(plan.input)) {
			args.push(basename(inputs[0]));
		} else if (plan.implibStub != "" && token.indexOf(plan.implibStub, 0) >= 0) {
			args.push(token.split(plan.implibStub).join(plan.implib));
		} else if (plan.outputStem != "" && token.indexOf(basename(plan.outputStem), 0) >= 0) {
			args.push(token.split(plan.outputStem).join(realStem).split(basename(plan.outputStem)).join(basename(realStem)));
		} else {
			args.push(token);
		}
	}
	return args;
}

export function compilePlanFor(cFile: string, hasDeps: boolean, extraFlags: string, mode: number, ccOption: number, ccBinary: string): CcPlan {
	const isCpp = isCppFile(cFile);
	const parts = objectCompileArgs(ccOption, ccBinary, isCpp, mode, extraFlags);
	if (!_plansOn || !parts.ok || !isZigDriver(parts.value.command)) return NO_PLAN;
	const dir = planDir();
	const input = join(dir, `${PLAN_TAG}input${isCpp ? ".cpp" : ".c"}`);
	const output = join(dir, `${PLAN_TAG}output.o`);
	const deps = hasDeps ? join(dir, `${PLAN_TAG}deps.d`) : "";
	const argv = objectCompileArgv(parts.value, input, output, deps);
	const key = `${parts.value.command.path}\n${argv.join("\n")}`;
	const known = _plans.get(key);
	if (known != null) return known;
	writeFile(input, "");
	argv.push("-###");
	const plan = capturePlan(parts.value.command, argv, false, input, output, "", deps);
	_plans.set(key, plan);
	return plan;
}

function linkPlanFor(command: ToolCommand, prefix: string[], flagArgs: string[], outBinary: string): CcPlan {
	if (!_plansOn || !isZigDriver(command)) return NO_PLAN;
	const dir = planDir();
	const input = join(dir, `${PLAN_TAG}input.o`);
	const stem = join(dir, `${PLAN_TAG}output`);
	const output = `${stem}${outBinary.substring(withoutExtension(outBinary).length, outBinary.length)}`;
	const implibStub = join(dir, `${PLAN_TAG}implib.lib`);
	let implib = "";
	const keyArgs: string[] = [];
	const argv: string[] = [];
	for (const arg of prefix) argv.push(arg);
	argv.push(input);
	for (const arg of flagArgs) {
		keyArgs.push(arg);
		if (arg.startsWith(IMPLIB_FLAG)) {
			implib = arg.substring(IMPLIB_FLAG.length, arg.length);
			argv.push(`${IMPLIB_FLAG}${implibStub}`);
		} else {
			argv.push(arg);
		}
	}
	argv.push("-o");
	argv.push(output);
	const key = `${command.path}\n${prefix.join("\n")}\n${keyArgs.join("\n")}\n${output}`;
	const known = _plans.get(key);
	if (known != null) return known;
	writeFile(input, "");
	argv.push("-###");
	const plan = capturePlan(command, argv, true, input, output, stem, "", implib, implib != "" ? implibStub : "");
	_plans.set(key, plan);
	return plan;
}

export function includePrefix(source: string): string {
	let end = 0;
	while (source.indexOf("#include", end) == end) {
		const next = source.indexOf("\n", end);
		if (next < 0) return source.substring(0, source.length);
		end = next + 1;
	}
	return source.substring(0, end);
}

function servesPch(ccOption: number, command: Readonly<ToolCommand>): boolean {
	return isZigDriver(command) || (ccOption == CC_PREPARED && basename(command.path).toLowerCase().indexOf("clang", 0) >= 0);
}

export function buildsPch(ccOption: number, ccBinary: string, mode: number): boolean {
	const parts = objectCompileArgs(ccOption, ccBinary, false, mode, "");
	return parts.ok && servesPch(ccOption, parts.value.command);
}

export function buildPch(header: string, pch: string, depFile: string, extraFlags: string, mode: number, ccOption: number, ccBinary: string): boolean {
	const parts = objectCompileArgs(ccOption, ccBinary, false, mode, extraFlags);
	if (!parts.ok || !servesPch(ccOption, parts.value.command)) return false;
	const args: string[] = [];
	for (const arg of parts.value.lead) args.push(arg);
	const rtDir = resolveRuntime();
	if (rtDir != "") args.push(`-iquote${dirname(dirname(rtDir))}`);
	const tmp = writeTmp(pch, "");
	if (tmp == "") return false;
	if (!isZigDriver(parts.value.command)) args.push("-c");
	args.push("-Xclang");
	args.push("-fno-pch-timestamp");
	args.push("-x");
	args.push("c-header");
	args.push(header);
	args.push("-o");
	args.push(tmp);
	args.push("-MD");
	args.push("-MF");
	args.push(depFile);
	for (const arg of parts.value.trail) args.push(arg);
	if (!runCc(parts.value.command, args).ok) {
		remove(tmp);
		return false;
	}
	if (renameReplace(tmp, pch)) return true;
	remove(tmp);
	return false;
}

export struct ObjectCompileArgs {
	command: ToolCommand;
	lead: string[];
	quote: string;
	trail: string[];
}

export function objectCompileArgs(ccOption: number, ccBinary: string, isCpp: boolean, mode: number, extraFlags: string): Result<ObjectCompileArgs, ProcessError> {
	const resolved = compilerCommand(ccOption, ccBinary, isCpp);
	if (!resolved.ok) return Result.err(resolved.error);
	const command = resolved.value;
	const lead: string[] = [];
	for (const arg of command.args) lead.push(arg);
	lead.push(isCpp ? "-std=c++17" : "-std=gnu11");
	const modeArgs = appendParsedFlags(command.path, lead, modeFlags(mode));
	if (!modeArgs.ok) return Result.err(modeArgs.error);
	const trail: string[] = [];
	const flags = appendParsedFlags(command.path, trail, extraFlags);
	if (!flags.ok) return Result.err(flags.error);
	if (emitsCodeView(command, lead, trail)) {
		if (ccOption == CC_PREPARED && mode == MODE_DEBUG) lead.push("-gcodeview");
		lead.push("-gno-codeview-command-line");
		if (!isZigDriver(command)) lead.push("-mno-incremental-linker-compatible");
	} else if (ccOption == CC_PREPARED &&
		(mode == MODE_DEBUG || trail.includes("-g"))) {
		lead.push(`-gdwarf-${PREPARED_DWARF_VERSION}`);
	}
	return Result.ok({ command, lead, quote: runtimeQuoteDir(), trail });
}

export function objectCompileKey(ccOption: number, ccBinary: string, isCpp: boolean, mode: number, extraFlags: string): string {
	const parts = objectCompileArgs(ccOption, ccBinary, isCpp, mode, extraFlags);
	if (!parts.ok) return `unresolved ${parts.error.message} ${extraFlags}`;
	return `${quoteCcArg(parts.value.command.path)} ${objectArgsText(parts.value)}`;
}

export function objectCompileArgsKey(ccOption: number, ccBinary: string, isCpp: boolean, mode: number, extraFlags: string): string {
	const parts = objectCompileArgs(ccOption, ccBinary, isCpp, mode, extraFlags);
	if (!parts.ok) return `unresolved ${parts.error.message} ${extraFlags}`;
	return `${keyedArgs(parts.value.lead).join(" ")} | ${keyedArgs(parts.value.trail).join(" ")}${compileDirKey(parts.value.lead, parts.value.trail)}`;
}

export function compileDirKey(lead: string[], trail: string[]): string {
	const args = lead.concat(trail);
	const maps: string[] = [];
	let debugInfo = false;
	let fixed = "";
	for (let i = 0; i < args.length; i++) {
		const arg = args[i];
		if (arg.startsWith(PREFIX_MAP)) maps.push(arg.slice(PREFIX_MAP.length, arg.length));
		else if (arg.startsWith(DEBUG_PREFIX_MAP)) maps.push(arg.slice(DEBUG_PREFIX_MAP.length, arg.length));
		else if (arg.startsWith(DEBUG_DIR + "=")) fixed = arg.slice(DEBUG_DIR.length + 1, arg.length);
		else if (arg == DEBUG_DIR && i + 1 < args.length) fixed = args[i + 1];
		else if (arg.startsWith("-g") && arg != "-g0" && !arg.startsWith("-gno-")) debugInfo = true;
	}
	if (!debugInfo) return "";
	return ` | compile-dir ${fixed != "" ? fixed : mappedDir(cwd(), maps)}`;
}

function mappedDir(dir: string, maps: string[]): string {
	for (let i = maps.length - 1; i >= 0; i--) {
		const eq = maps[i].indexOf("=");
		if (eq <= 0) continue;
		const from = maps[i].slice(0, eq);
		const rest = dir.slice(from.length, dir.length);
		if (dir.startsWith(from) && (rest == "" || rest.startsWith("/") || rest.startsWith("\\") || from.endsWith("/"))) return `${maps[i].slice(eq + 1, maps[i].length)}${rest}`;
	}
	return dir;
}

const PREFIX_MAP = "-ffile-prefix-map=";
const DEBUG_PREFIX_MAP = "-fdebug-prefix-map=";
const DEBUG_DIR = "-fdebug-compilation-dir";

function keyedArgs(args: string[]): string[] {
	return withoutIncludeDirs(prefixMapsByToken(args));
}

export function prefixMapsByToken(args: string[]): string[] {
	return args.map((arg: string): string => arg.startsWith(PREFIX_MAP) ? `${PREFIX_MAP}${arg.slice(arg.lastIndexOf("=") + 1, arg.length)}` : arg);
}

const INCLUDE_DIR_KINDS: string[] = ["-iquote", "-isystem", "-idirafter", "-I"];
const PREPROCESSOR_KINDS: string[] = ["-iquote", "-isystem", "-idirafter", "-I", "-D", "-U"];

function argKind(arg: string, kinds: string[]): string {
	for (const kind of kinds) {
		if (arg.startsWith(kind)) return kind;
	}
	return "";
}

function withoutIncludeDirs(args: string[]): string[] {
	return withoutArgKinds(args, INCLUDE_DIR_KINDS);
}

export function withoutPreprocessorArgs(args: string[]): string[] {
	return withoutArgKinds(args, PREPROCESSOR_KINDS);
}

function withoutArgKinds(args: string[], kinds: string[]): string[] {
	const kept: string[] = [];
	for (let i = 0; i < args.length; i++) {
		const kind = argKind(args[i], kinds);
		if (kind == "") {
			kept.push(quoteCcArg(args[i]));
		} else if (args[i] == kind) {
			i = i + 1;
		}
	}
	return kept;
}

function objectArgsText(parts: ObjectCompileArgs): string {
	let text = "";
	for (const arg of parts.lead) text = `${text}${quoteCcArg(arg)} `;
	text = `${text}|`;
	for (const arg of parts.trail) text = `${text} ${quoteCcArg(arg)}`;
	return text;
}

function runtimeQuoteDir(): string {
	const rtDir = resolveRuntime();
	return rtDir != "" ? dirname(dirname(rtDir)) : "";
}

export function objectSearchDirs(ccOption: number, ccBinary: string, isCpp: boolean, mode: number, extraFlags: string): string[] {
	const parts = objectCompileArgs(ccOption, ccBinary, isCpp, mode, extraFlags);
	const quote: string[] = [];
	const angle: string[] = [];
	const system: string[] = [];
	if (!parts.ok) return quote;
	const args: string[] = [];
	for (const arg of parts.value.lead) args.push(arg);
	if (parts.value.quote != "") args.push(`-iquote${parts.value.quote}`);
	for (const arg of parts.value.trail) args.push(arg);
	for (let i = 0; i < args.length; i++) {
		const kind = argKind(args[i], INCLUDE_DIR_KINDS);
		if (kind == "") continue;
		let dir = args[i].slice(kind.length, args[i].length);
		if (dir == "" && i + 1 < args.length) {
			i = i + 1;
			dir = args[i];
		}
		dir = dir.replaceAll("\\", "/");
		while (dir.length > 1 && dir.endsWith("/")) dir = dir.slice(0, dir.length - 1);
		match (kind) {
			"-iquote" => quote.push(dir),
			"-I" => angle.push(dir),
			_ => system.push(dir),
		}
	}
	for (const dir of angle) quote.push(dir);
	for (const dir of system) quote.push(dir);
	return quote;
}

function needsMathLibrary(targetOs: string): boolean {
	const os = targetOs == "bare" ? platform : targetOs;
	return os != "windows" && os != "macos" && os != "darwin";
}

// Compile a .c file to a native binary.
// Returns Result.ok on exit-code 0; Result.err carries gcc/clang stderr.
export function compileC(cFile: string, outBinary: string, extraFlags: string, mode: number, ccOption: number, ccBinary: string, targetOs: string): Result<void, ProcessError> {
	ensureDir(dirname(outBinary));
	const isCpp = isCppFile(cFile);
	if (isCpp) _hasCppCompile = true;
	const resolved = compilerCommand(ccOption, ccBinary, isCpp);
	if (!resolved.ok) return Result.err(resolved.error);
	const flagArgs: string[] = [];
	const parsed = appendParsedFlags(resolved.value.path, flagArgs, extraFlags);
	if (!parsed.ok) return Result.err(parsed.error);
	let command = resolved.value;
	if (ccOption == CC_PREPARED) {
		const native = nativeLinkInvocation(command, targetOs, flagArgs.includes("-shared"));
		if (!native.ok) return Result.err(native.error);
		command = native.value;
	}
	const args = command.args;
	args.push(isCpp ? "-std=c++17" : "-std=gnu11");
	const modeArgs = appendParsedFlags(command.path, args, modeFlags(mode));
	if (!modeArgs.ok) return Result.err(modeArgs.error);
	const rtDir = resolveRuntime();
	if (rtDir != "") args.push(`-iquote${dirname(dirname(rtDir))}`);
	args.push(cFile);
	args.push("-o");
	args.push(outBinary);
	for (const arg of flagArgs) args.push(arg);
	if (needsMathLibrary(targetOs) && !args.includes("-nostdlib") && !args.includes("-nodefaultlibs")) args.push("-lm");
	const r = runCc(command, args);
	if (!r.ok) return Result.err(r.error);
	return Result.ok(null);
}

// Compile a .c file to an object file only (-c flag, no linking).
// Returns Result.ok on exit-code 0; Result.err carries gcc/clang stderr.
function objectCompileArgv(parts: Readonly<ObjectCompileArgs>, cFile: string, oFile: string, depFile: string): string[] {
	const args: string[] = [];
	for (const arg of parts.lead) args.push(arg);
	if (parts.quote != "") args.push(`-iquote${parts.quote}`);
	if (depFile != "") {
		args.push("-MD");
		args.push("-MF");
		args.push(depFile);
		args.push("-MT");
		args.push("native");
	}
	args.push("-c");
	args.push(cFile);
	args.push("-o");
	args.push(oFile);
	for (const arg of parts.trail) args.push(arg);
	return args;
}

function directPchArgs(command: Readonly<ToolCommand>, args: string[], plan: Readonly<CcPlan>, pch: string): string[] {
	if (pch == "" || plan.exe != "" || isZigDriver(command)) return args;
	return ["-include-pch", pch, ...args];
}

export function compileCFile(cFile: string, oFile: string, dependencyFile: string, parts: Readonly<ObjectCompileArgs>, plan: Readonly<CcPlan>, pch: string = ""): Result<void, ProcessError> {
	ensureDir(dirname(oFile));
	const command = parts.command;
	const tmp = writeTmp(oFile, "");
	if (tmp == "") return Result.err(processError(ProcessErrorKind.Unknown, command.path, `cannot create a temp file beside ${oFile}`));
	let depTmp = "";
	if (dependencyFile != "") {
		ensureDir(dirname(dependencyFile));
		depTmp = writeTmp(dependencyFile, "");
		if (depTmp == "") {
			remove(tmp);
			return Result.err(processError(ProcessErrorKind.Unknown, command.path, `cannot create a temp file beside ${dependencyFile}`));
		}
	}
	const args = objectCompileArgv(parts, cFile, tmp, depTmp);
	const objectName = `${withoutExtension(cFile)}.o`;
	if (emitsCodeView(command, parts.lead, parts.trail)) {
		args.push("-Xclang");
		args.push(`-object-file-name=${objectName}`);
	}
	const directArgs = directPchArgs(command, args, plan, pch);
	let r: Result<string, ProcessError> = Result.err(processError(ProcessErrorKind.Unknown, command.path, "not run"));
	let planned = false;
	if (plan.exe != "") {
		const direct = planArgs(plan, [cFile], tmp, depTmp);
		for (let k = 0; k < direct.length; k += 1) {
			if (direct[k] == `-object-file-name=${tmp}`) direct[k] = `-object-file-name=${objectName}`;
		}
		if (pch != "") {
			const withPch: string[] = [direct[0], "-include-pch", pch];
			for (let k = 1; k < direct.length; k += 1) withPch.push(direct[k]);
			r = runCc({ path: plan.exe, args: [] }, withPch);
			planned = r.ok;
		}
		if (!planned) {
			r = runCc({ path: plan.exe, args: [] }, direct);
			planned = r.ok;
		}
	}
	if (!planned) r = runCc(command, directArgs);
	if (!r.ok) {
		remove(tmp);
		if (depTmp != "") remove(depTmp);
		if (env.get("MSC_DEBUG_CC") != "") {
			console.log(`[cc-fail] kind=${r.error.kind} exit=${r.error.exitCode} msg=${r.error.message}`);
			console.log(`[cc-fail] ${command.path} ${args.join(" ")}`);
		}
		return Result.err(r.error);
	}
	if (!renameReplace(tmp, oFile)) {
		remove(tmp);
		if (depTmp != "") remove(depTmp);
		if (exists(oFile)) return Result.ok(null);
		return Result.err(processError(
			ProcessErrorKind.Unknown,
			command.path,
			`failed to publish object ${oFile} (target locked by a concurrent reader?)`
		));
	}
	if (depTmp != "" && !renameReplace(depTmp, dependencyFile)) {
		remove(depTmp);
		return Result.err(processError(ProcessErrorKind.Unknown, command.path, `failed to publish dependencies ${dependencyFile}`));
	}
	return Result.ok(null);
}

const LINK_CMD_LIMIT = 30000;

function commandLength(command: ToolCommand, args: string[]): int32 {
	let length = command.path.length;
	for (const arg of args) length = length + arg.length + 1;
	return length;
}

function responseFileBody(args: string[]): string {
	let body = "";
	for (const arg of args) body = body + quoteCcArg(arg) + "\n";
	return body;
}

interface LinkCommand {
	command: ToolCommand;
	prefix: string[];
	flagArgs: string[];
}

test "written C++ library requests select runtime without guessing from archive or source names" {
	for (const name of ["c++", "stdc++", "c++abi", "supc++"]) {
		assert resolveCppLibraries(["-l" + name], "linux");
		assert resolveCppLibraries(["-l", name], "linux");
		assert resolveCppLibraries(["-l" + name.toUpperCase()], "windows");
		assert resolveCppLibraries(["-l" + name.toUpperCase()], "macos");
		assert resolveCppLibraries(["-l" + name.toUpperCase()], "darwin");
		assert !resolveCppLibraries(["-l" + name.toUpperCase()], "linux");
	}
	assert !resolveCppLibraries(["libc++.a", "client.cpp", "-lcplusplus", "-lc", "-lm"], "linux");
	assert !resolveCppLibraries(["-l"], "windows");
	const canonical = ["-lC++", "-l", "SUPC++", "-lM"];
	assert resolveCppLibraries(canonical, "windows");
	assert canonical.join("|") == "-lc++|-l|c++abi|-lM";
	const gnuNames = ["-lstdc++", "-l", "supc++", "-lc++abi"];
	assert resolveCppLibraries(gnuNames, "linux");
	assert gnuNames.join("|") == "-lc++|-l|c++abi|-lc++abi";
}

test "forwarded linker tokens are not direct C++ runtime requests" {
	assert !resolveCppLibraries(["-Wl,-lc++"], "linux");
	assert !resolveCppLibraries(["-Xlinker", "-lc++"], "linux");
	assert !resolveCppLibraries(["-Xlinker", "-l", "-Xlinker", "c++"], "windows");
}

function resolveCppLibraries(args: string[], targetOs: string): boolean {
	let requested = false;
	const foldCase = targetOs == "windows" || targetOs == "macos" || targetOs == "darwin";
	for (let i = 0; i < args.length; i++) {
		if (args[i] == "-Xlinker") {
			i++;
			continue;
		}
		let name = "";
		let separate = false;
		if (args[i] == "-l" && i + 1 < args.length) {
			i++;
			name = args[i];
			separate = true;
		} else if (args[i].startsWith("-l")) {
			name = args[i].slice(2);
		}
		const written = foldCase ? name.toLowerCase() : name;
		const library = written == "stdc++" ? "c++" : written == "supc++" ? "c++abi" : written;
		if (library == "c++" || library == "c++abi") {
			if (name != library) args[i] = separate ? library : "-l" + library;
			requested = true;
		}
	}
	return requested;
}

function nativeLinkInvocation(command: ToolCommand, targetOs: string, shared: boolean): Result<ToolCommand, ProcessError> {
	if (targetOs != "linux" && targetOs != "windows") return Result.ok(command);
	const args: string[] = [];
	for (const arg of command.args) {
		if (!arg.startsWith("--config=")) {
			args.push(arg);
			continue;
		}
		if (!arg.endsWith(".cfg")) return Result.err(processError(ProcessErrorKind.Unknown, command.path, `prepared link config requires a .cfg target: ${arg}`));
		let stem = arg.slice(0, arg.length - 4);
		if (stem.endsWith(".dll")) stem = stem.slice(0, stem.length - 4);
		else if (stem.endsWith(".so")) stem = stem.slice(0, stem.length - 3);
		args.push(stem + (shared ? targetOs == "windows" ? ".dll.cfg" : ".so.cfg" : ".cfg"));
	}
	return Result.ok({ path: command.path, args });
}

test "prepared link startup follows each link mode instead of the original config" {
	for (const target of ["linux", "windows"]) {
		const suffix = target == "windows" ? ".dll.cfg" : ".so.cfg";
		const shared = linkCommand("-shared", CC_PREPARED, "/prepared/clang --no-default-config --config=/prepared/target.cfg", target);
		assert shared.ok;
		assert shared.value.command.args.includes("--config=/prepared/target" + suffix);
		assert !shared.value.command.args.includes("--config=/prepared/target.cfg");
		const exe = linkCommand("", CC_PREPARED, "/prepared/clang --no-default-config --config=/prepared/target" + suffix, target);
		assert exe.ok;
		assert exe.value.command.args.includes("--config=/prepared/target.cfg");
		assert !exe.value.command.args.includes("--config=/prepared/target" + suffix);
	}
}

test "prepared shared C++ keeps its config order and explicit compilers keep their invocation" {
	const invocation = "/prepared/clang --no-default-config --config=/prepared/target.cfg";
	const cpp = linkCommand("-shared -lc++", CC_PREPARED, invocation, "linux");
	assert cpp.ok;
	const args = cpp.value.command.args;
	assert args.includes("--config=/prepared/target.so.cxx.cfg");
	assert args.includes("--config=/prepared/target.so.cfg");
	assert args.indexOf("--config=/prepared/target.so.cxx.cfg") < args.indexOf("--config=/prepared/target.so.cfg");
	assert cpp.value.flagArgs.includes("-lc++");
	const explicit = linkCommand("-shared", 0, invocation, "linux");
	assert explicit.ok;
	assert explicit.value.command.args.includes("--config=/prepared/target.cfg");
	assert !explicit.value.command.args.includes("--config=/prepared/target.so.cfg");
}

// The sanitizer runtimes of the prepared Linux toolchain call _Unwind_Backtrace, which only its C++ runtime provides; the minimal UBSan runtime does not.
function needsUnwinder(flagArgs: string[], ccOption: number, targetOs: string): boolean {
	if (ccOption != CC_PREPARED || targetOs != "linux" || flagArgs.includes("-shared")) return false;
	if (flagArgs.includes("-fsanitize-minimal-runtime")) return false;
	for (const arg of flagArgs) if (arg.startsWith("-fsanitize=")) return true;
	return false;
}

test "a prepared Linux executable link that names a sanitizer takes the C++ configs and nothing else does" {
	const invocation = "/prepared/clang --no-default-config --config=/prepared/target.cfg";
	for (const flag of ["-fsanitize=address", "-fsanitize=undefined,thread"]) {
		const link = linkCommand(flag, CC_PREPARED, invocation, "linux");
		assert link.ok;
		const args = link.value.command.args;
		assert args.includes("--config=/prepared/target.cxx.cfg");
		assert args.indexOf("--config=/prepared/target.cxx.cfg") < args.indexOf("--config=/prepared/target.cfg");
	}
	for (const other of [linkCommand("-fno-sanitize=all -O2", CC_PREPARED, invocation, "linux"),
		linkCommand("-fsanitize=address -shared", CC_PREPARED, invocation, "linux"),
		linkCommand("-fsanitize=address", CC_PREPARED, invocation, "windows"),
		linkCommand("-fsanitize=address", 0, invocation, "linux")]) {
		assert other.ok;
		assert !other.value.command.args.includes("--config=/prepared/target.cxx.cfg");
		assert !other.value.command.args.includes("--config=/prepared/target.so.cxx.cfg");
	}
}

export function zeroObjectDatesInMachOLinks(targetOs: string): void {
	if (objectFormatOf(targetOs) == ObjectFormat.MachO && env.get("ZERO_AR_DATE") != "1") env.set("ZERO_AR_DATE", "1");
}

test "a Mach-O link runs with ZERO_AR_DATE so its debug map names no object's mtime" {
	const saved = env.get("ZERO_AR_DATE");
	env.delete("ZERO_AR_DATE");
	zeroObjectDatesInMachOLinks("linux");
	assert env.get("ZERO_AR_DATE") == "";
	for (const os of ["macos", "darwin", "ios"]) {
		env.delete("ZERO_AR_DATE");
		zeroObjectDatesInMachOLinks(os);
		assert env.get("ZERO_AR_DATE") == "1";
	}
	if (saved == "") env.delete("ZERO_AR_DATE"); else env.set("ZERO_AR_DATE", saved);
}

function linkCommand(extraFlags: string, ccOption: number, ccBinary: string, targetOs: string): Result<LinkCommand, ProcessError> {
	zeroObjectDatesInMachOLinks(targetOs);
	const base = compilerInvocation(ccOption, ccBinary);
	if (!base.ok) return Result.err(base.error);
	const flagArgs: string[] = [];
	const flags = appendParsedFlags(base.value.path, flagArgs, extraFlags);
	if (!flags.ok) return Result.err(flags.error);
	const cppLibraries = ccOption == CC_PREPARED && resolveCppLibraries(flagArgs, targetOs);
	const needsCpp = _hasCppCompile || cppLibraries || needsUnwinder(flagArgs, ccOption, targetOs);
	let selected = base.value;
	if (ccOption == CC_PREPARED) {
		const native = nativeLinkInvocation(selected, targetOs, flagArgs.includes("-shared"));
		if (!native.ok) return Result.err(native.error);
		selected = native.value;
	}
	const resolved = compilerLanguageCommand(ccOption, selected, needsCpp);
	if (!resolved.ok) return Result.err(resolved.error);
	const command = resolved.value;
	const prefix = command.args;
	const rtDir = resolveRuntime();
	if (rtDir != "") prefix.push(`-iquote${dirname(dirname(rtDir))}`);
	if (needsMathLibrary(targetOs) && !flagArgs.includes("-nostdlib") && !flagArgs.includes("-nodefaultlibs")) flagArgs.push("-lm");
	return Result.ok({ command, prefix, flagArgs });
}

// A prepared debug link to Windows writes CodeView into `<out>.pdb` (the lld MinGW driver
// writes DWARF into the image otherwise); the zig driver rejects `--pdb`, so it keeps DWARF.
export function pdbLinkArg(mode: number, targetOs: string, ccOption: number, outBinary: string): string {
	if (mode != MODE_DEBUG || targetOs != "windows" || ccOption != CC_PREPARED) return "";
	const pdb = `${withoutExtension(outBinary)}.pdb`;
	// The image names its PDB by file name, as zig links it, so the build directory stays out of the executable.
	return `-Wl,--pdb=${pdb},--Xlink=-pdbaltpath:${basename(pdb)}`;
}

function missingDebugInfoTool(tool: string): ProcessError {
	return nonZeroExit(tool, 127, "", `native toolchain: a macOS debug build collects its debug info with ${tool}, which the bundle does not carry\n  → build with --release, or install a bundle that ships it`);
}

test "a missing debug info tool is named, not left as a bare exit code" {
	const missing = missingDebugInfoTool("/b/bin/dsymutil");
	assert missing.exitCode == 127 && missing.errorOutput.contains("/b/bin/dsymutil") && missing.errorOutput.contains("--release");
}

// A prepared debug link to macOS leaves a debug map in the image; `dsymutil` of the bundle turns it
// into `<out>.dSYM`, the step the clang driver runs after a `-g` link. Returns the argv, or [] for no step.
export function dsymutilArgv(mode: number, targetOs: string, ccOption: number, compilerPath: string, outBinary: string): string[] {
	if (mode != MODE_DEBUG || (targetOs != "macos" && targetOs != "darwin") || ccOption != CC_PREPARED) return [];
	const tool = join(dirname(compilerPath), compilerPath.endsWith(".exe") ? "dsymutil.exe" : "dsymutil");
	return [tool, outBinary, "-o", `${outBinary}.dSYM`];
}

// ld64 and ld64.lld ignore `-s` as obsolete, so a macOS strip is a step after the link (the zig
// driver strips inside its own linker). Returns the argv, or [] when the link needs no step.
export function darwinStripArgv(flagArgs: string[], targetOs: string, ccOption: number, ccBinary: string, compilerPath: string, outBinary: string): string[] {
	if ((targetOs != "macos" && targetOs != "darwin") || !flagArgs.includes("-s")) return [];
	if (isZigCC(getCompilerName(ccOption, ccBinary))) return [];
	const tool = ccOption == CC_PREPARED ? join(dirname(compilerPath), "llvm-strip") : "strip";
	return flagArgs.includes("-shared") ? [tool, "-x", outBinary] : [tool, outBinary];
}

export function warmLinkPlan(outBinary: string, extraFlags: string, ccOption: number, ccBinary: string, targetOs: string): void {
	const link = linkCommand(extraFlags, ccOption, ccBinary, targetOs);
	if (link.ok) linkPlanFor(link.value.command, link.value.prefix, link.value.flagArgs, outBinary);
}

export function linkObjects(oFiles: string[], outBinary: string, extraFlags: string, mode: number, ccOption: number, ccBinary: string, targetOs: string): Result<void, ProcessError> {
	ensureDir(dirname(outBinary));
	const link = linkCommand(extraFlags, ccOption, ccBinary, targetOs);
	if (!link.ok) return Result.err(link.error);
	const command = link.value.command;
	const prefix = link.value.prefix;
	const flagArgs = link.value.flagArgs;
	const pdb = pdbLinkArg(mode, targetOs, ccOption, outBinary);
	if (pdb != "") flagArgs.push(pdb);
	const strip = darwinStripArgv(flagArgs, targetOs, ccOption, ccBinary, command.path, outBinary);
	if (strip.length > 0) flagArgs.splice(flagArgs.indexOf("-s"), 1);
	const bulk: string[] = [];
	for (const oFile of oFiles) bulk.push(oFile);
	for (const arg of flagArgs) bulk.push(arg);
	const direct: string[] = [];
	for (const arg of prefix) direct.push(arg);
	for (const arg of bulk) direct.push(arg);
	direct.push("-o");
	direct.push(outBinary);

	let r: Result<string, ProcessError>;
	if (commandLength(command, direct) <= LINK_CMD_LIMIT) {
		const plan = linkPlanFor(command, prefix, flagArgs, outBinary);
		if (plan.exe != "" && runCc({ path: plan.exe, args: [] }, planArgs(plan, oFiles, outBinary, "")).ok) return Result.ok(null);
		r = runCc(command, direct);
	} else {
		const rspPath = `${outBinary}_link.rsp`;
		atomicWriteFile(rspPath, responseFileBody(bulk));
		const responseArgs: string[] = [];
		for (const arg of prefix) responseArgs.push(arg);
		responseArgs.push(`@${rspPath}`);
		responseArgs.push("-o");
		responseArgs.push(outBinary);
		r = runCc(command, responseArgs);
	}
	if (!r.ok) return Result.err(r.error);
	const dsym = dsymutilArgv(mode, targetOs, ccOption, command.path, outBinary);
	if (dsym.length > 0) {
		if (!exists(dsym[0]) && !(platform == "windows" && exists(dsym[0] + ".exe"))) return Result.err(missingDebugInfoTool(dsym[0]));
		const made = execFileCapture(dsym[0], dsym.slice(1, dsym.length));
		if (!made.ok) return Result.err(made.error);
	}
	if (strip.length > 0) {
		const stripped = execFileCapture(strip[0], strip.slice(1, strip.length));
		if (!stripped.ok) return Result.err(stripped.error);
	}
	return Result.ok(null);
}

export function archiveStatic(oFiles: string[], outArchive: string, ccOption: number = 0, ccBinary: string = ""): Result<void, ProcessError> {
	let archiver = "ar";
	if (ccOption == CC_PREPARED) {
		const compiler = compilerInvocation(ccOption, ccBinary);
		if (!compiler.ok) return Result.err(compiler.error);
		const path = compiler.value.path;
		archiver = join(dirname(path), path.endsWith(".exe") ? "llvm-ar.exe" : "llvm-ar");
	}
	ensureDir(dirname(outArchive));
	if (exists(outArchive)) remove(outArchive);
	const args = ["rcs", outArchive];
	for (const oFile of oFiles) args.push(oFile);
	const r = execFileCapture(archiver, args);
	if (!r.ok) return Result.err(r.error);
	return Result.ok(null);
}

enum ObjectFormat { Elf, MachO, Coff }

function objectFormatOf(targetOs: string): ObjectFormat {
	if (targetOs == "darwin" || targetOs == "macos" || targetOs == "ios") return ObjectFormat.MachO;
	if (targetOs == "windows") return ObjectFormat.Coff;
	return ObjectFormat.Elf;
}

export function hiddenDefinitions(listing: string, format: ObjectFormat): string[] {
	const names: string[] = [];
	for (const line of listing.split("\n")) {
		const fields = line.replaceAll("\t", " ").split(" ").filter((f: string): boolean => f != "");
		match (format) {
			ObjectFormat.Elf => {
				if (fields.length >= 8 && (fields[4] == "GLOBAL" || fields[4] == "WEAK") && fields[5] == "HIDDEN" && fields[6] != "UND") names.push(fields[7]);
			},
			ObjectFormat.MachO => {
				if (line.includes("private external") && !line.includes("(undefined)")) names.push(fields[fields.length - 1]);
			},
			ObjectFormat.Coff => {
				for (const field of fields) {
					if (!field.startsWith("-exclude-symbols:")) continue;
					for (const name of field.slice("-exclude-symbols:".length).split(",")) if (name != "") names.push(name);
				}
			},
		};
	}
	return names;
}

const STATIC_LIBRARY_HOST_CALLS = ["msDrainAtExit", "msReportOrphanFailures"];

// Renames in copies, because the objects belong to the object store (NIM-REF RT-60).
export function localiseStaticObjects(oFiles: string[], stageDir: string, tag: string, hostPrefix: string, targetOs: string, cpu: string): Result<string[], string> {
	if (cpu == "wasm32" || targetOs == "wasm" || targetOs == "emcc" || targetOs == "solana") return Result.ok(oFiles);
	const format = objectFormatOf(targetOs);
	const lister = format == ObjectFormat.Elf ? "llvm-readelf" : format == ObjectFormat.MachO ? "llvm-nm" : "llvm-readobj";
	const listTool = bundledNativeTool(lister);
	const objcopy = bundledNativeTool("llvm-objcopy");
	if (listTool == "" || objcopy == "") return Result.err(`a static library renames its internal symbols with the toolchain bundle's ${lister} and llvm-objcopy, and the bundle has none`);
	removeAll(stageDir);
	ensureDir(stageDir);
	const objectList = join(stageDir, "objects.rsp");
	writeFile(objectList, oFiles.map((o: string): string => quoteCcArg(o)).join("\n") + "\n");
	const listArgs = format == ObjectFormat.Elf ? ["--syms", "--wide"] : format == ObjectFormat.MachO ? ["-m"] : ["--coff-directives"];
	listArgs.push(`@${objectList}`);
	const listed = execFileCapture(listTool, listArgs);
	if (!listed.ok) return Result.err(`${lister} could not list the library's symbols: ${listed.error.message}`);
	const underscore = format == ObjectFormat.MachO ? "_" : "";
	const renames = new Map<string, string>();
	for (const name of hiddenDefinitions(listed.value, format)) {
		const bare = underscore != "" && name.startsWith(underscore) ? name.slice(1) : name;
		renames.set(name, `${underscore}${tag}${bare}`);
	}
	if (hostPrefix != "") for (const call of STATIC_LIBRARY_HOST_CALLS) renames.set(`${underscore}${call}`, `${underscore}${hostPrefix}${call}`);
	const mapFile = join(stageDir, "renames.txt");
	let map = "";
	for (const [from, to] of renames) map = `${map}${from} ${to}\n`;
	writeFile(mapFile, map);
	const staged: string[] = [];
	for (let i = 0; i < oFiles.length; i += 1) {
		const out = join(stageDir, `${i}.o`);
		const copied = execFileCapture(objcopy, [`--redefine-syms=${mapFile}`, oFiles[i], out]);
		if (!copied.ok) return Result.err(`llvm-objcopy could not rename the symbols of ${oFiles[i]}: ${copied.error.message}`);
		staged.push(out);
	}
	return Result.ok(staged);
}

test "a static library renames what each object format marks hidden and defined, and keeps its exports" {
	const elf = [
		"     3: 0000000000000000    19 FUNC    GLOBAL DEFAULT     2 libGet",
		"     4: 0000000000000000     4 OBJECT  GLOBAL HIDDEN      4 held",
		"     5: 0000000000000000     0 NOTYPE  GLOBAL HIDDEN    UND helper",
		"     3: 0000000000000000     4 FUNC    WEAK   HIDDEN      2 helper",
	].join("\n");
	assert hiddenDefinitions(elf, ObjectFormat.Elf).join(",") == "held,helper";
	const macho = [
		"0000000000000014 (__DATA,__data) private external _held",
		"                 (undefined) external _helper",
		"0000000000000000 (__TEXT,__text) external _libGet",
		"0000000000000000 (__TEXT,__text) non-external ltmp0",
		"0000000000000000 (__TEXT,__text) private external _helper",
	].join("\n");
	assert hiddenDefinitions(macho, ObjectFormat.MachO).join(",") == "_held,_helper";
	const coff = "Directive(s):  -export:libGet -exclude-symbols:held\nDirective(s):  -exclude-symbols:helper,other";
	assert hiddenDefinitions(coff, ObjectFormat.Coff).join(",") == "held,helper,other";
}

test "prepared Windows configurations keep their platform baseline instead of the external compiler default" {
	const opts = newCliOptions();
	opts.targetOs = "windows";
	opts.ccBinary = "/prepared/clang --config=/prepared/windows.cfg";
	opts.ccCompiler = CC_PREPARED;
	assert !cliCompileFlags(opts).contains("-D_WIN32_WINNT=");
	opts.ccCompiler = 1;
	assert cliCompileFlags(opts).contains("-D_WIN32_WINNT=0x0A00");
}

test "a Windows link through clang, gcc or the prepared toolchain carries winpthread inside the executable" {
	const opts = newCliOptions();
	opts.targetOs = "windows";
	opts.ccCompiler = 1;
	assert cliLinkFlags("", opts).contains("-Wl,-Bstatic -lpthread");
	opts.ccBinary = "/prepared/clang --config=/prepared/windows.cfg";
	opts.ccCompiler = CC_PREPARED;
	assert cliLinkFlags("", opts).contains("-Wl,-Bstatic -lpthread");
	opts.targetOs = "linux";
	opts.ccCompiler = 1;
	opts.ccBinary = "";
	assert !cliLinkFlags("", opts).contains("-Bstatic");
}

test "bare Wasm on Zig retains compiler builtins without libc or startup" {
	const opts = newCliOptions();
	opts.targetOs = "bare";
	opts.cpuTarget = "wasm32";
	opts.appMode = "lib";
	opts.ccCompiler = 0;
	opts.ccBinary = "zig cc";
	const flags = cliLinkFlags("", opts);
	assert flags.contains("-nostdlib");
	assert flags.contains("-lcompiler_rt");
	assert flags.contains("-Wl,--no-entry");
	opts.cpuTarget = "arm64";
	assert !cliLinkFlags("", opts).contains("-lcompiler_rt");
	opts.cpuTarget = "wasm32";
	opts.ccCompiler = CC_PREPARED;
	opts.ccBinary = "/prepared/clang --no-default-config";
	assert !cliLinkFlags("", opts).contains("-lcompiler_rt");
}

function debugUbOptions(os: string, mode: number, sanitize: string): CliOptions {
	const opts = newCliOptions();
	opts.targetOs = os;
	opts.mode = mode;
	opts.sanitize = sanitize;
	opts.ccCompiler = CC_PREPARED;
	opts.ccBinary = "/prepared/clang --config=/prepared/target.cfg";
	return opts;
}

test "a prepared debug build reports signed overflow with the runtime its target has, and nothing else does" {
	const listed = `-fsanitize=${DEBUG_UB_CHECKS}`;
	for (const os of ["macos", "darwin"]) {
		const flags = cliCompileFlags(debugUbOptions(os, MODE_DEBUG, ""));
		assert flags.contains(`${listed} -fsanitize-minimal-runtime -fno-sanitize-recover=undefined`);
	}
	const musl = debugUbOptions("linux", MODE_DEBUG, "");
	musl.abi = "musl";
	for (const standalone of [debugUbOptions("linux", MODE_DEBUG, ""), musl, debugUbOptions("windows", MODE_DEBUG, "")]) {
		const flags = cliCompileFlags(standalone);
		assert flags.contains(`${listed} -fno-sanitize-recover=undefined -DMS_UBSAN_LEAVES_SIGNALS=1`) && !flags.contains("minimal");
	}
	assert !cliCompileFlags(debugUbOptions("wasm", MODE_DEBUG, "")).contains("-fsanitize");
	for (const os of ["linux", "macos", "windows", "wasm"]) {
		for (const mode of [MODE_RELEASE, MODE_DANGER]) assert !cliCompileFlags(debugUbOptions(os, mode, "")).contains("-fsanitize");
	}
	const explicit = cliCompileFlags(debugUbOptions("linux", MODE_DEBUG, "address"));
	assert explicit.contains("-fsanitize=address") && !explicit.contains("minimal") && !explicit.contains(DEBUG_UB_CHECKS);
	assert !explicit.contains("MS_UBSAN_LEAVES_SIGNALS") && !cliCompileFlags(debugUbOptions("macos", MODE_DEBUG, "")).contains("MS_UBSAN_LEAVES_SIGNALS");
	assert !explicit.contains("-fno-sanitize-recover");
	const zig = debugUbOptions("linux", MODE_DEBUG, "");
	zig.ccCompiler = 0;
	assert !cliCompileFlags(zig).contains("-fsanitize");
	assert !cliCompileFlags(debugUbOptions("bare", MODE_DEBUG, "")).contains("-fsanitize");
	for (const app of ["lib", "staticlib"]) {
		const library = debugUbOptions("linux", MODE_DEBUG, "");
		library.appMode = app;
		assert !cliCompileFlags(library).contains("-fsanitize");
	}
}

test "a library hides what it does not export, and a C source of the project keeps its own visibility" {
	for (const app of ["lib", "staticlib"]) {
		const library = debugUbOptions("linux", MODE_DANGER, "");
		library.appMode = app;
		const flags = cliCompileFlags(library);
		assert flags.contains("-fvisibility=hidden") && flags.contains("-DMS_LIB_BUILD");
		const foreign = foreignSourceFlags(flags);
		assert !foreign.contains("-fvisibility=hidden") && foreign.contains("-DMS_LIB_BUILD");
		library.isHcr = true;
		assert !cliCompileFlags(library).contains("-DMS_LIB_BUILD");
	}
	const program = cliCompileFlags(debugUbOptions("linux", MODE_DANGER, ""));
	assert !program.contains("-fvisibility=hidden") && !program.contains("-DMS_LIB_BUILD");
	assert foreignSourceFlags(`${program} -fvisibility=hidden`).contains("-fvisibility=hidden");
}

test "a prepared debug build guards its stack frames on Linux, macOS and Windows, and nothing else does" {
	for (const os of ["linux", "macos", "darwin", "windows"]) {
		assert cliCompileFlags(debugUbOptions(os, MODE_DEBUG, "")).contains("-fstack-protector-strong --param ssp-buffer-size=4");
		assert cliCompileFlags(debugUbOptions(os, MODE_DEBUG, "address")).contains("-fstack-protector-strong");
		for (const mode of [MODE_RELEASE, MODE_DANGER]) assert !cliCompileFlags(debugUbOptions(os, mode, "")).contains("stack-protector");
	}
	const library = debugUbOptions("linux", MODE_DEBUG, "");
	library.appMode = "lib";
	assert cliCompileFlags(library).contains("-fstack-protector-strong");
	for (const os of ["wasm", "bare"]) assert !cliCompileFlags(debugUbOptions(os, MODE_DEBUG, "")).contains("stack-protector");
	const zig = debugUbOptions("linux", MODE_DEBUG, "");
	zig.ccCompiler = 0;
	assert !cliCompileFlags(zig).contains("stack-protector");
}

test "the default math library follows the link target, not the host" {
	for (const os of ["linux", "freebsd", "android", "windows", "macos", "darwin"]) {
		const link = linkCommand("", 1, "", os);
		assert link.ok;
		assert link.value.flagArgs.includes("-lm") == (os == "linux" || os == "freebsd" || os == "android");
	}
}

test "a host-runnable bare link uses the host target's math library policy" {
	const bare = linkCommand("", 1, "", "bare");
	const host = linkCommand("", 1, "", platform);
	assert bare.ok;
	assert host.ok;
	assert bare.value.flagArgs.includes("-lm") == host.value.flagArgs.includes("-lm");
}

test "no-default-library flags suppress implicit math linkage but preserve explicit libraries" {
	for (const flag of ["-nostdlib", "-nodefaultlibs"]) {
		const implicit = linkCommand(flag, 1, "", "linux");
		assert implicit.ok;
		assert !implicit.value.flagArgs.includes("-lm");
		const explicit = linkCommand(flag + " -lm", 1, "", "linux");
		assert explicit.ok;
		assert explicit.value.flagArgs.includes("-lm");
	}
}

test "a release build takes thin LTO where its compiler links it, and leaves it off where it cannot" {
	const resolvedLto = (args: string[]): string => {
		const opts = newCliOptions();
		assert applyArgs(opts, args, 0).ok, args.join(" ");
		resolveLto(opts);
		return opts.lto;
	};
	assert resolvedLto(["--release", "--cc=clang", "--os=linux"]) == "thin";
	assert resolvedLto(["--release", "--cc=clang", "--os=macos"]) == "thin";
	assert resolvedLto(["--release", "--cc=gcc", "--os=linux"]) == "off";
	assert resolvedLto(["--release", "--cc=clang", "--os=linux", "--lto=off"]) == "off";
	assert resolvedLto(["--cc=clang", "--os=linux"]) == "off";
}

test "with no --cc the compiler is never zig, even with zig on PATH and in the MetaScript home" {
	const root = join(resolveRuntimeDir(), `out/noImplicitZig-${performance.now()}`);
	const bin = join(root, "bin");
	assert ensureDir(bin).ok && ensureDir(join(root, ".metascript/zig")).ok;
	const zig = platform == "windows" ? "zig.exe" : "zig";
	assert writeFile(join(bin, zig), "").ok && writeFile(join(join(root, ".metascript/zig"), zig), "").ok;
	if (platform != "windows") assert chmod(join(bin, zig), 493).ok && chmod(join(join(root, ".metascript/zig"), zig), 493).ok;
	const path = env.get("PATH");
	const home = env.get("HOME");
	env.set("PATH", `${bin}${platform == "windows" ? ";" : ":"}${path}`);
	env.set("HOME", root);
	assert findOnPath("zig") != "";
	const saved = detectedCC;
	detectedCC = 0;
	const name = getCompilerName(0, "");
	detectedCC = saved;
	env.set("PATH", path);
	env.set("HOME", home);
	assert !isZigCC(name) && !name.contains("zig");
	remove(join(bin, zig));
	remove(join(join(root, ".metascript/zig"), zig));
}

test "TSan is broken for zig cc on Mach-O only" {
	assert tsanBroken("zig cc", "darwin");
	assert tsanBroken("zig cc", "macos");
	assert !tsanBroken("zig cc", "linux");
	assert !tsanBroken("clang", "darwin");
}

test "an explicit clang with --sanitize=thread on macOS is kept" {
	const clang = newCliOptions();
	assert applyArgs(clang, ["--sanitize=thread", "--cc=clang", "--os=macos"], 0).ok;
	resolveSanitizerCC(clang);
	assert clang.ccCompiler == 1;
}

test "a wasm build refuses every --sanitize by name, and a native one does not" {
	for (const args of [["--os=wasm"], ["--os=bare", "--cpu=wasm32"]]) {
		for (const san of ["address", "undefined", "thread", "undefined,address"]) {
			const opts = newCliOptions();
			assert applyArgs(opts, [`--sanitize=${san}`, ...args], 0).ok;
			assert wasmSanitizerGap(opts).startsWith(`--sanitize=${san} is not available on wasm`);
		}
		const plain = newCliOptions();
		assert applyArgs(plain, args, 0).ok;
		assert wasmSanitizerGap(plain) == "";
	}
	for (const os of ["linux", "macos", "windows", "bare"]) {
		const native = newCliOptions();
		assert applyArgs(native, ["--sanitize=undefined", `--os=${os}`], 0).ok;
		assert wasmSanitizerGap(native) == "";
	}
}

test "a build without thread sanitizing keeps its auto-detected compiler" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["--sanitize=address", "--os=macos"], 0).ok;
	resolveSanitizerCC(opts);
	assert opts.ccCompiler == 0;
}

test "an SBF build with LTO compiles bitcode, and one without LTO native objects" {
	const lto = newCliOptions();
	assert applyArgs(lto, ["--os=solana", "--release"], 0).ok;
	resolveLto(lto);
	assert lto.lto == "thin";
	assert cliCompileFlags(lto).indexOf("-flto", 0) >= 0;
	const plain = newCliOptions();
	assert applyArgs(plain, ["--os=solana"], 0).ok;
	resolveLto(plain);
	assert plain.lto == "off";
	assert cliCompileFlags(plain).indexOf("-flto", 0) < 0;
}

test "an SBF build is freestanding, so a C library header never resolves into the host's libc" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["--os=solana"], 0).ok;
	assert cliCompileFlags(opts).indexOf("-ffreestanding", 0) >= 0;
	const host = newCliOptions();
	assert cliCompileFlags(host).indexOf("-ffreestanding", 0) < 0;
}

test "an SBF build asks the code generator to keep a failing branch's constant on its edge, with and without LTO" {
	for (const args of [["--os=solana", "--release"], ["--os=solana", "--release", "--lto=off"]]) {
		const opts = newCliOptions();
		assert applyArgs(opts, args, 0).ok;
		resolveLto(opts);
		assert cliCompileFlags(opts).indexOf(`-mllvm ${SBF_SINK_TO_COLD_EDGES}`, 0) >= 0;
		assert cliCompileFlags(opts).indexOf(`-mllvm ${SBF_KEEP_CONSTANTS_AT_USE}`, 0) >= 0;
	}
	const host = newCliOptions();
	assert applyArgs(host, ["--release"], 0).ok;
	assert cliCompileFlags(host).indexOf("machine-sink", 0) < 0;
	assert cliCompileFlags(host).indexOf("csuses", 0) < 0;
}

test "an MSC_SBF_CLANG that cannot run stops the build instead of falling through to another clang" {
	const saved = env.get("MSC_SBF_CLANG");
	env.set("MSC_SBF_CLANG", "/nonexistent/clang");
	_sbfClangChecked = false;
	const opts = newCliOptions();
	opts.recoverable = true;
	let stopped = false;
	try {
		resolveBpfClang(opts);
	} catch (e) {
		stopped = e.message == BUILD_STOPPED;
	}
	env.set("MSC_SBF_CLANG", saved);
	assert stopped;
}

test "a clang is refused for SBF, with the reason, unless its target list names sbf" {
	assert printedTargetsRefusal(Result.err(notFound("\"/nonexistent/clang\" --print-targets"))) == "was not found";
	assert sbfRefusal("/nonexistent/clang") == "was not found";
	assert printedTargetsRefusal(Result.ok("  Registered Targets:\n    bpf        - BPF (host endian)\n    bpfel      - BPF (little endian)\n")) == "has no sbf target";
	assert printedTargetsRefusal(Result.ok("  Registered Targets:\n    sbf        - SBF new (little endian)\n")) == "";
}

test "an emcc link runs the build mode's optimizer, as emcc optimizes the wasm only at link" {
	for (const pair of [["", "-O0"], ["--release", "-O2"], ["--danger", "-O3"]]) {
		const opts = newCliOptions();
		const args = pair[0] == "" ? ["--os=emcc"] : ["--os=emcc", pair[0]];
		assert applyArgs(opts, args, 0).ok;
		assert cliLinkFlags(cliCompileFlags(opts), opts).indexOf(pair[1], 0) >= 0;
	}
}

test "a cross build without --cpu targets x86_64, --cpu names the triple's cpu" {
	const other = platform == "linux" ? "windows" : "linux";
	const abi = other == "linux" ? "linux-gnu" : "windows-gnu";
	assert crossTargetFlag(other, "", "", true) == `-target x86_64-${abi}`;
	assert crossTargetFlag(other, "arm64", "", true) == `-target aarch64-${abi}`;
}

test "musl names the third part of a linux target triple for zig and for clang" {
	assert crossTargetFlag("linux", "", "musl", true) == "-target x86_64-linux-musl";
	assert crossTargetFlag("linux", "arm64", "musl", true) == "-target aarch64-linux-musl";
	assert crossTargetFlag("linux", "arm64", "gnu", true) == "-target aarch64-linux-gnu";
	assert crossTargetFlag("linux", "amd64", "musl", false) == "--target=x86_64-unknown-linux-musl";
	assert crossTargetFlag("linux", "arm64", "musl", false) == "--target=aarch64-unknown-linux-musl";
	assert crossTargetFlag("linux", "arm64", "", false) == "--target=aarch64-unknown-linux-gnu";
}

test "--strip drops unwind tables on Linux only, and never under a sanitizer" {
	const unwindOff = "-fno-asynchronous-unwind-tables -fno-unwind-tables";
	const flagsOf = (args: string[]): string => {
		const opts = newCliOptions();
		assert applyArgs(opts, ["build", "a.ms", "--cc=zig cc"].concat(args), 0).ok;
		return cliCompileFlags(opts);
	};
	assert flagsOf(["--os=linux", "--strip"]).contains(unwindOff);
	assert flagsOf(["--os=linux", "--abi=musl", "--strip", "--danger"]).contains(unwindOff);
	assert !flagsOf(["--os=linux"]).contains("unwind-tables");
	assert !flagsOf(["--os=linux", "--strip", "--sanitize=address"]).contains("unwind-tables");
	assert !flagsOf(["--os=macos", "--strip"]).contains("unwind-tables");
	assert !flagsOf(["--os=windows", "--strip"]).contains("unwind-tables");
}

test "--abi=musl asks for a target flag even where os and cpu match the host" {
	const opts = newCliOptions();
	assert applyArgs(opts, ["build", "a.ms", "--os=linux", "--abi=musl", "--cc=zig cc"], 0).ok;
	assert cliCompileFlags(opts).contains("-linux-musl");
}

test "the object cache key names every argument compileCFile passes but the file names" {
	const parts = objectCompileArgs(0, "clang -fno-pie", true, 2, "-DVALUE=\"a b\" -Ivendor");
	assert parts.ok;
	const key = objectCompileKey(0, "clang -fno-pie", true, 2, "-DVALUE=\"a b\" -Ivendor");
	assert key.startsWith(quoteCcArg(parts.value.command.path));
	for (const arg of parts.value.lead) assert key.indexOf(quoteCcArg(arg), 0) >= 0;
	for (const arg of parts.value.trail) assert key.indexOf(quoteCcArg(arg), 0) >= 0;
	assert key.indexOf("-std=c++17", 0) >= 0;
	assert key != objectCompileKey(0, "clang -fno-pie", false, 2, "-DVALUE=\"a b\" -Ivendor");
	assert key != objectCompileKey(0, "clang -fno-pie", true, 2, "-DVALUE=a b -Ivendor");
}

test "a driver plan line splits into quoted, escaped and bare arguments" {
	const quoted = planTokens(" \"/opt/zig/zig\" \"-cc1\" \"-DQ=\\\"x y\\\"\" \"C:\\dir\\a.c\"\r");
	assert quoted.length == 4;
	assert quoted[0] == "/opt/zig/zig";
	assert quoted[2] == "-DQ=\"x y\"";
	assert quoted[3] == "C:\dir\a.c";
	const bare = planTokens("ld.lld --eh-frame-hdr -shared -o /t/msc-plan-output.so /t/msc-plan-input.o -lc");
	assert bare.length == 7;
	assert bare[5] == "/t/msc-plan-input.o";
}

test "a link plan takes every object at the input's place and the output's stem in derived names" {
	const plan: CcPlan = {
		exe: "zig",
		args: ["lld-link", "-OUT:/t/msc-plan-output.dll", "-PDB:/t/msc-plan-output.pdb", "-PDBALTPATH:msc-plan-output.pdb", "/t/msc-plan-input.o", "-lc"],
		input: "/t/msc-plan-input.o",
		output: "/t/msc-plan-output.dll",
		outputStem: "/t/msc-plan-output",
		deps: "",
		implib: "",
		implibStub: "",
	};
	const args = planArgs(plan, ["a.o", "b.o"], "out/app.logic.dll", "");
	assert args.join(" ") == "lld-link -OUT:out/app.logic.dll -PDB:out/app.logic.pdb -PDBALTPATH:app.logic.pdb a.o b.o -lc";
}

test "a link plan writes its import library where the link asked, never where the capture did" {
	const plan: CcPlan = {
		exe: "zig",
		args: ["lld-link", "-DLL", "-OUT:/t/msc-plan-output.dll", "-IMPLIB:/t/msc-plan-implib.lib", "/t/msc-plan-input.o"],
		input: "/t/msc-plan-input.o",
		output: "/t/msc-plan-output.dll",
		outputStem: "/t/msc-plan-output",
		deps: "",
		implib: "out/app.core.lib",
		implibStub: "/t/msc-plan-implib.lib",
	};
	const args = planArgs(plan, ["core.o"], "out/app.core.dll", "");
	assert args.join(" ") == "lld-link -DLL -OUT:out/app.core.dll -IMPLIB:out/app.core.lib core.o";
}

test "a compile plan renames the input, its main-file name, the object and the dependency file" {
	const plan: CcPlan = {
		exe: "/opt/zig/zig",
		args: ["-cc1", "-main-file-name", "msc-plan-input.c", "-dependency-file", "/t/msc-plan-deps.d", "-o", "/t/msc-plan-output.o", "-x", "c", "/t/msc-plan-input.c"],
		input: "/t/msc-plan-input.c",
		output: "/t/msc-plan-output.o",
		outputStem: "",
		deps: "/t/msc-plan-deps.d",
		implib: "",
		implibStub: "",
	};
	const args = planArgs(plan, ["cache/logic.c"], "cache/logic.o.tmp.1", "cache/logic.d.tmp.1");
	assert args.join(" ") == "-cc1 -main-file-name logic.c -dependency-file cache/logic.d.tmp.1 -o cache/logic.o.tmp.1 -x c cache/logic.c";
}

test "a Windows compile plan writes the object zig would have staged in its own temp directory" {
	const tokens = ["-cc1", "-object-file-name=C:/zig/tmp/7a1d-msc-plan-input.obj", "-o", "C:\\zig\\tmp\\7a1d-msc-plan-input.obj", "-x", "c", "C:/t/msc-plan-input.c"];
	adoptDriverObject(tokens, "C:/t/msc-plan-input.c", "C:/t/msc-plan-output.o");
	assert tokens.join(" ") == "-cc1 -object-file-name=C:/t/msc-plan-output.o -o C:/t/msc-plan-output.o -x c C:/t/msc-plan-input.c";
}

test "a precompiled header zig serves from its cache after the header is rewritten still loads" {
	if (!cmdExists("zig")) return;
	const base = env.get("TEMP") != "" ? env.get("TEMP") : "/tmp";
	const dir = `${base}/msc-pch-${performance.now()}`;
	ensureDir(dir);
	const header = `${dir}/prefix.h`;
	const source = `${dir}/use.c`;
	writeFile(header, "#include <string.h>\n");
	writeFile(source, "int size(void) { return (int)strlen(\"abc\"); }\n");
	assert buildPch(header, `${dir}/first.pch`, `${dir}/first.pch.d`, "", 0, 0, "zig cc");
	const nextSecond = (Math.floor(Date.now() / 1000) + 1) * 1000;
	while (Date.now() < nextSecond) {}
	writeFile(header, "#include <string.h>\n");
	assert buildPch(header, `${dir}/second.pch`, `${dir}/second.pch.d`, "", 0, 0, "zig cc");
	const parts = objectCompileArgs(0, "zig cc", false, 0, "");
	assert parts.ok;
	const args = objectCompileArgv(parts.value, source, `${dir}/use.o`, "");
	args.push("-include-pch");
	args.push(`${dir}/second.pch`);
	assert runCc(parts.value.command, args).ok;
	for (const name of ["prefix.h", "use.c", "first.pch", "second.pch", "use.o"]) remove(`${dir}/${name}`);
	remove(dir);
}

export function installedBundleClang(): string {
	const clang = bundledNativeTool("clang");
	return clang != "" ? `${quoteCcArg(clang)} --no-default-config` : "";
}

test "the installed bundle's clang is the bundle msc selects, never another identity in the MetaScript home" {
	if (env.get("MSC_TOOLCHAIN_ARCHIVE") != "" || env.get("MSC_NATIVE_TOOLCHAIN") != "") return;
	const home = join(cwd(), `out/bundleClangProbe-${performance.now()}`);
	const bundle = join(home, ".metascript/msc-toolchain");
	const clang = join(bundle, `bin/clang${platform == "windows" ? ".exe" : ""}`);
	assert ensureDir(join(bundle, "bin")).ok && writeFile(clang, "x").ok;
	const pinned = "a".repeat(64);
	const savedHome = env.get("HOME");
	env.set("HOME", home);
	env.set("MSC_TOOLCHAIN_ARCHIVE", `/nowhere/bundle.tar,${"b".repeat(64)},${pinned}`);
	assert writeFile(join(bundle, "IDENTITY"), `${"c".repeat(64)}\n`).ok;
	const other = installedBundleClang();
	assert writeFile(join(bundle, "IDENTITY"), `${pinned}\n`).ok;
	const same = installedBundleClang();
	env.delete("MSC_TOOLCHAIN_ARCHIVE");
	env.set("HOME", savedHome);
	assert removeAll(home).ok;
	assert other == "";
	assert same.contains(clang);
}

function bundlePchDir(): string {
	const base = env.get("TEMP") != "" ? env.get("TEMP") : "/tmp";
	const dir = `${base}/msc-bundle-pch-${performance.now()}`;
	ensureDir(dir);
	writeFile(`${dir}/prefix.h`, "typedef int word;\n");
	writeFile(`${dir}/use.c`, "word size(void) { return 3; }\n");
	writeFile(`${dir}/link.cfg`, "-nostdlib\n-Xlinker --error-limit=0\n");
	return dir;
}

test "a precompiled header the prepared bundle builds is the one its compile loads" {
	const bundle = installedBundleClang();
	if (bundle == "") return;
	const dir = bundlePchDir();
	const clang = `${bundle} --config=${dir}/link.cfg`;
	assert buildsPch(CC_PREPARED, clang, 0);
	assert buildPch(`${dir}/prefix.h`, `${dir}/prefix.pch`, `${dir}/prefix.pch.d`, "-DWIDE=1", 0, CC_PREPARED, clang);
	const parts = objectCompileArgs(CC_PREPARED, clang, false, 0, "-DWIDE=1");
	assert parts.ok;
	const loaded = compileCFile(`${dir}/use.c`, `${dir}/use.o`, "", parts.value, NO_PLAN, `${dir}/prefix.pch`);
	assert loaded.ok;
	const other = objectCompileArgs(CC_PREPARED, clang, false, 0, "-DWIDE=2");
	assert other.ok;
	assert !compileCFile(`${dir}/use.c`, `${dir}/other.o`, "", other.value, NO_PLAN, `${dir}/prefix.pch`).ok;
	for (const name of ["prefix.h", "use.c", "prefix.pch", "prefix.pch.d", "use.o", "other.o", "link.cfg"]) remove(`${dir}/${name}`);
	remove(dir);
}

test "a prepared compile fails loudly when its precompiled header no longer matches the header" {
	const bundle = installedBundleClang();
	if (bundle == "") return;
	const dir = bundlePchDir();
	const clang = `${bundle} --config=${dir}/link.cfg`;
	assert buildPch(`${dir}/prefix.h`, `${dir}/prefix.pch`, `${dir}/prefix.pch.d`, "", 0, CC_PREPARED, clang);
	writeFile(`${dir}/prefix.h`, "typedef int word;\ntypedef long wide;\n");
	const parts = objectCompileArgs(CC_PREPARED, clang, false, 0, "");
	assert parts.ok;
	assert !compileCFile(`${dir}/use.c`, `${dir}/use.o`, "", parts.value, NO_PLAN, `${dir}/prefix.pch`).ok;
	for (const name of ["prefix.h", "use.c", "prefix.pch", "prefix.pch.d", "use.o", "link.cfg"]) remove(`${dir}/${name}`);
	remove(dir);
}

test "a zig driver with no plan compiles without the precompiled header, a prepared clang with it" {
	const zig = objectCompileArgs(0, "zig cc", false, 0, "");
	const clang = objectCompileArgs(CC_PREPARED, "/prepared/bin/clang --no-default-config", false, 0, "");
	assert zig.ok && clang.ok;
	const args = ["-c", "a.c"];
	assert directPchArgs(zig.value.command, args, NO_PLAN, "/t/p.pch").join(" ") == "-c a.c";
	assert directPchArgs(clang.value.command, args, NO_PLAN, "/t/p.pch").join(" ") == "-include-pch /t/p.pch -c a.c";
	assert directPchArgs(clang.value.command, args, NO_PLAN, "").join(" ") == "-c a.c";
}

test "only a prepared clang or zig builds a precompiled header" {
	assert buildsPch(CC_PREPARED, "/prepared/bin/clang --no-default-config", 0);
	assert buildsPch(0, "zig cc", 0);
	assert !buildsPch(0, "/usr/bin/clang", 0);
	assert !buildsPch(0, "gcc", 0);
}

test "trim mode maps the project root before the support and package roots, which win where nested" {
	for (const cc of ["clang", "zig cc", "gcc", "/opt/llvm/bin/clang", "x86_64-linux-gnu-gcc", "arm-none-eabi-clang"]) {
		const flags = trimPrefixMapFlags(cc, "/work/app", "/opt/msc", "/cache/extracted");
		assert flags.length == 3;
		assert flags[0] == "-ffile-prefix-map=/work/app=.";
		assert flags[1] == "-ffile-prefix-map=/opt/msc=msc";
		assert flags[2] == "-ffile-prefix-map=/cache/extracted=pkg";
	}
	assert trimPrefixMapFlags("clang", "/work/my app", "", "")[0] == "\"-ffile-prefix-map=/work/my app=.\"";
	assert trimPrefixMapFlags("clang", "", "/opt/msc", "").length == 1;
}

test "a debug object key names the compile directory as the build's prefix maps map it" {
	const dir = cwd();
	const cut = Math.max(dir.lastIndexOf("/"), dir.lastIndexOf("\\"));
	const parent = dir.slice(0, cut);
	const leaf = dir.slice(cut, dir.length);
	assert compileDirKey(["-O0", "-g"], []) == ` | compile-dir ${dir}`;
	assert compileDirKey(["-gdwarf-4"], ["-O0"]) == ` | compile-dir ${dir}`;
	assert compileDirKey(["-O2"], []) == "";
	assert compileDirKey(["-O0", "-g", `-ffile-prefix-map=${dir}=.`], []) == " | compile-dir .";
	assert compileDirKey(["-O0", "-g", `-fdebug-prefix-map=${dir}=.`], []) == " | compile-dir .";
	assert compileDirKey(["-g"], [`-ffile-prefix-map=${parent}=up`]) == ` | compile-dir up${leaf}`;
	assert compileDirKey(["-g", "-ffile-prefix-map=/work/a=."], []) == ` | compile-dir ${dir}`;
	assert compileDirKey(["-g", `-ffile-prefix-map=${dir.slice(0, dir.length - 1)}=.`], []) == ` | compile-dir ${dir}`;
	assert compileDirKey(["-g", `-ffile-prefix-map=${dir}=.`, `-ffile-prefix-map=${dir}=pkg`], []) == " | compile-dir pkg";
}

test "a fixed debug compilation directory is the key's directory, whatever the cwd" {
	assert compileDirKey(["-O0", "-g", "-fdebug-compilation-dir=/fixed"], []) == " | compile-dir /fixed";
	assert compileDirKey(["-O0", "-g", "-fdebug-compilation-dir", "/fixed"], []) == " | compile-dir /fixed";
	assert compileDirKey(["-O0"], ["-fdebug-compilation-dir=/fixed"]) == "";
}

test "a flag that only shapes debug info does not key an object by its compile directory" {
	assert compileDirKey(["-O2", "-gno-codeview-command-line"], []) == "";
	assert compileDirKey(["-O2", "-g0"], []) == "";
	assert compileDirKey(["-O0", "-gcodeview", "-gno-codeview-command-line"], ["-g"]) == ` | compile-dir ${cwd()}`;
}

test "an object key names a trimmed root by its token, so two checkouts of one tree share it" {
	const a = keyedArgs(["-O2", "-I/work/a/runtime", "-ffile-prefix-map=/work/a=.", "-ffile-prefix-map=/opt/msc-1=msc"]);
	const b = keyedArgs(["-O2", "-I/work/b/runtime", "-ffile-prefix-map=/work/b=.", "-ffile-prefix-map=/opt/msc-2=msc"]);
	assert a.join(" ") == "-O2 -ffile-prefix-map=. -ffile-prefix-map=msc";
	assert a.join(" ") == b.join(" ");
	assert keyedArgs(["-ffile-prefix-map=/work/a=pkg"]).join(" ") != keyedArgs(["-ffile-prefix-map=/work/a=."]).join(" ");
}

test "a trimmed root with a space in its path keys by its token too" {
	const a = keyedArgs(["-O2", "-I/work/store first/runtime", "-ffile-prefix-map=/work/store first=.", "-DNAME=a b"]);
	const b = keyedArgs(["-O2", "-I/work/store second/runtime", "-ffile-prefix-map=/work/store second=.", "-DNAME=a b"]);
	assert a.join(" ") == "-O2 -ffile-prefix-map=. \"-DNAME=a b\"", a.join(" ");
	assert a.join(" ") == b.join(" ");
}

test "trim mode maps the roots for a compiler named by a command line, the prepared bundle's form" {
	const prepared = "/home/u/.metascript/msc-toolchain/bin/clang --no-default-config --config=/home/u/.metascript/msc-toolchain/runtime/x86_64-linux-gnu.2.31.cfg";
	assert trimPrefixMapFlags(prepared, "/work/app", "/opt/msc", "/cache/extracted").length == 3;
	assert trimPrefixMapFlags("\"/home/my user/bin/clang\" --no-default-config", "/work/app", "", "").length == 1;
	assert trimPrefixMapFlags("/usr/bin/x86_64-linux-gnu-gcc -pipe", "/work/app", "", "").length == 1;
	assert trimPrefixMapFlags("/opt/bin/cl --nologo", "/work/app", "/opt/msc", "").length == 0;
	assert trimPrefixMapFlags("/opt/bin/tool --config=/x/clang", "/work/app", "", "").length == 0;
}

test "trim mode adds no flag for a compiler that may not take it" {
	for (const cc of ["cc", "cl", "cl.exe", "clang-cl", "emcc", "tcc"]) {
		assert trimPrefixMapFlags(cc, "/work/app", "/opt/msc", "/cache/extracted").length == 0;
	}
}

function coffTimeDateStamp(object: Buffer): number {
	const amd64 = object.byteAt(0) == 0x64 && object.byteAt(1) == 0x86;
	const arm64 = object.byteAt(0) == 0x64 && object.byteAt(1) == 0xaa;
	if (object.byteLength < 8 || !(amd64 || arm64)) return 0;
	return object.byteAt(4) + object.byteAt(5) * 0x100 + object.byteAt(6) * 0x10000 + object.byteAt(7) * 0x1000000;
}

test "clang compiling for a Windows target is told to stamp no build time into the object" {
	const windows = objectCompileArgs(0, "clang --target=x86_64-pc-windows-msvc", false, MODE_RELEASE, "");
	assert windows.ok && windows.value.lead.includes("-mno-incremental-linker-compatible");
	const linux = objectCompileArgs(0, "clang --target=x86_64-unknown-linux-gnu", false, MODE_RELEASE, "");
	assert linux.ok && !linux.value.lead.includes("-mno-incremental-linker-compatible");
}

test "compiling the same C twice leaves byte-identical objects, whatever name the cache gives each" {
	const base = env.get("TEMP") != "" ? env.get("TEMP") : "/tmp";
	const dir = `${base}/msc-det-${performance.now()}`;
	ensureDir(dir);
	const source = `${dir}/a.c`;
	writeFile(source, "int answer(void) { return 42; }\n");
	const parts = objectCompileArgs(0, "", false, 0, "");
	assert parts.ok;
	assert compileCFile(source, `${dir}/a.1.o`, `${dir}/a.d`, parts.value, NO_PLAN).ok;
	const first = readFileBytes(`${dir}/a.1.o`);
	assert compileCFile(source, `${dir}/a.2.o`, `${dir}/a.d`, parts.value, NO_PLAN).ok;
	const second = readFileBytes(`${dir}/a.2.o`);
	assert first.ok && second.ok;
	assert coffTimeDateStamp(first.value) == 0;
	assert first.value.byteLength == second.value.byteLength;
	for (let i = 0; i < first.value.byteLength; i += 1) assert first.value.byteAt(i as int32) == second.value.byteAt(i as int32);
	for (const name of ["a.c", "a.1.o", "a.2.o", "a.d"]) remove(`${dir}/${name}`);
	remove(dir);
}

test "a prepared debug link to macOS runs the bundle's dsymutil, release and other targets do not" {
	const out = "/w/app";
	assert dsymutilArgv(0, "macos", CC_PREPARED, "/b/bin/clang", out).join(" ") == "/b/bin/dsymutil /w/app -o /w/app.dSYM";
	assert dsymutilArgv(0, "darwin", CC_PREPARED, "/b/bin/clang", out).length == 4;
	for (const mode of [1, 2]) assert dsymutilArgv(mode, "macos", CC_PREPARED, "/b/bin/clang", out).length == 0;
	for (const os of ["linux", "windows", "wasm"]) assert dsymutilArgv(0, os, CC_PREPARED, "/b/bin/clang", out).length == 0;
	assert dsymutilArgv(0, "macos", 0, "/usr/bin/clang", out).length == 0;
}

test "a macOS link strips after linking, unless zig strips inside its linker" {
	const out = "/w/app";
	const PREPARED_CLANG = "/b/bin/clang --no-default-config";
	assert darwinStripArgv(["-s"], "macos", CC_PREPARED, PREPARED_CLANG, "/b/bin/clang", out).join(" ") == "/b/bin/llvm-strip /w/app";
	assert darwinStripArgv(["-s", "-shared"], "darwin", CC_PREPARED, PREPARED_CLANG, "/b/bin/clang", out).join(" ") == "/b/bin/llvm-strip -x /w/app";
	assert darwinStripArgv(["-s"], "macos", 1, "", "/usr/bin/clang", out).join(" ") == "strip /w/app";
	assert darwinStripArgv(["-s"], "macos", 0, "zig cc", "zig", out).length == 0;
	assert darwinStripArgv([], "macos", CC_PREPARED, PREPARED_CLANG, "/b/bin/clang", out).length == 0;
	for (const os of ["linux", "windows"]) assert darwinStripArgv(["-s"], os, CC_PREPARED, PREPARED_CLANG, "/b/bin/clang", out).length == 0;
}

test "a prepared debug link to Windows asks for a PDB beside the image, nothing else does" {
	assert pdbLinkArg(0, "windows", CC_PREPARED, "/w/app.exe") == "-Wl,--pdb=/w/app.pdb,--Xlink=-pdbaltpath:app.pdb";
	assert pdbLinkArg(0, "windows", CC_PREPARED, "/w/lib.dll") == "-Wl,--pdb=/w/lib.pdb,--Xlink=-pdbaltpath:lib.pdb";
	for (const mode of [1, 2]) assert pdbLinkArg(mode, "windows", CC_PREPARED, "/w/app.exe") == "";
	for (const os of ["linux", "macos"]) assert pdbLinkArg(0, os, CC_PREPARED, "/w/app") == "";
	assert pdbLinkArg(0, "windows", 0, "/w/app.exe") == "";
}

test "explicit UBSan aborts on the first report on prepared targets" {
	for (const os of ["linux", "macos", "windows"]) {
		for (const mode of [MODE_DEBUG, MODE_RELEASE]) {
			for (const checks of ["undefined", "address,undefined"]) {
				const flags = cliCompileFlags(debugUbOptions(os, mode, checks));
				assert flags.contains("-fsanitize=" + checks);
				assert flags.contains("-fno-sanitize-recover=undefined");
			}
		}
	}
	const other = debugUbOptions("linux", MODE_RELEASE, "undefined");
	other.ccCompiler = 0;
	assert !cliCompileFlags(other).contains("-fno-sanitize-recover");
}

test "prepared debug builds use DWARF 4 except on CodeView targets" {
	const triples = [
		"x86_64-unknown-linux-gnu",
		"aarch64-unknown-linux-musl",
		"x86_64-apple-macos",
		"arm64-apple-macos",
		"wasm32-wasi",
	];
	for (const triple of triples) {
		const cc = `/p/clang --no-default-config -target ${triple}`;
		const debug = objectCompileArgs(CC_PREPARED, cc, false, MODE_DEBUG, "");
		assert debug.ok && debug.value.lead.includes("-gdwarf-4");
		const release = objectCompileArgs(
			CC_PREPARED, cc, false, MODE_RELEASE, "",
		);
		assert release.ok && !release.value.lead.includes("-gdwarf-4");
		const withG = objectCompileArgs(
			CC_PREPARED, cc, false, MODE_RELEASE, "-g",
		);
		assert withG.ok && withG.value.lead.includes("-gdwarf-4");
		const plain = objectCompileArgs(0, cc, false, MODE_DEBUG, "");
		assert plain.ok && !plain.value.lead.includes("-gdwarf-4");
	}
	const windows = objectCompileArgs(
		CC_PREPARED,
		"/p/clang --no-default-config -target x86_64-unknown-windows-gnu",
		false,
		MODE_DEBUG,
		"",
	);
	assert windows.ok && !windows.value.lead.includes("-gdwarf-4");
}

test "a prepared debug compile for Windows emits CodeView, release and other targets keep their format" {
	const win = "/p/clang --no-default-config -target x86_64-unknown-windows-gnu";
	const debug = objectCompileArgs(CC_PREPARED, win, false, 0, "");
	assert debug.ok && debug.value.lead.includes("-gcodeview");
	const release = objectCompileArgs(CC_PREPARED, win, false, 1, "");
	assert release.ok && !release.value.lead.includes("-gcodeview");
	const linux = objectCompileArgs(CC_PREPARED, "/p/clang --no-default-config -target x86_64-unknown-linux-gnu", false, 0, "");
	assert linux.ok && !linux.value.lead.includes("-gcodeview");
	const config = objectCompileArgs(CC_PREPARED, "/p/clang --no-default-config --config=/p/runtime/windows/x86_64-windows-gnu.cfg", false, 0, "");
	assert config.ok && config.value.lead.includes("-gcodeview");
	const configLinux = objectCompileArgs(CC_PREPARED, "/p/clang --no-default-config --config=/p/runtime/x86_64-linux-gnu.2.31.cfg", false, 0, "");
	assert configLinux.ok && !configLinux.value.lead.includes("-gcodeview");
	const zig = objectCompileArgs(0, "zig cc -target x86_64-windows-gnu", false, 0, "");
	assert zig.ok && !zig.value.lead.includes("-gcodeview");
}
