import { join, ensureDir, exists, writeFile, removeAll, isFile } from "std/fs";
import { argv, cwd, platform } from "std/process";
import { resolve } from "std/fs/path";
import { WindowsTarget, parseWindowsTarget } from "./windowsConfig";
import {
	mingwVersion, llvmSourceVersion, builtinsDirectory,
	builtinsCmakeArguments, linkEngineAround, sanitizerArchives, sanitizerCmakeArguments,
} from "./windowsRuntimePlan";
import { prepareWindowsRuntime } from "./windowsRuntime";
import { LLVM_PROJECT, MINGW_W64, verifyPinned } from "./sourceEngine";
import { writeEngineContract } from "./engineFiles";
import { sha256File } from "./fileDigest";

let checks: int32 = 0;
function check(ok: boolean, label: string): void {
	if (!ok) { throw new Error(label); }
	checks += 1;
}
function must<T>(result: Result<T, string>): T {
	if (!result.ok) { throw new Error(result.error); }
	return result.value;
}
function write(path: string, text: string): void {
	const made = ensureDir(path.slice(0, path.lastIndexOf("/")));
	if (!made.ok) { throw new Error(made.error.message); }
	const done = writeFile(path, text);
	if (!done.ok) { throw new Error(done.error.message); }
}

function main(): void {
	if (argv.length != 2) { throw new Error("usage: windowsRuntimeTest NEW_SCRATCH_DIR"); }
	const root = resolve(argv[1], cwd());

	const mingw = join(root, "mingw");
	check(!mingwVersion(mingw).ok, "a tree without configure is no mingw-w64 release");
	write(join(mingw, "mingw-w64-headers/configure"), "#!/bin/sh\n");
	write(join(mingw, "mingw-w64-crt/configure"), "#!/bin/sh\n");
	write(join(mingw, "mingw-w64-headers/crt/_mingw_mac.h"),
		"#define __MINGW64_VERSION_MAJOR 13\n#define __MINGW64_VERSION_MINOR 0\n" +
		"#define __MINGW64_VERSION_BUGFIX 0\n");
	check(must(mingwVersion(mingw)) == "13.0.0", "mingw-w64 version from _mingw_mac.h");
	write(join(mingw, "mingw-w64-headers/crt/_mingw_mac.h"), "#define __MINGW64_VERSION_MAJOR 13\n");
	check(!mingwVersion(mingw).ok, "a header without the minor and bugfix names no version");

	const llvm = join(root, "llvm");
	check(!llvmSourceVersion(llvm).ok, "a tree without LLVMVersion.cmake is no llvm-project");
	write(join(llvm, "cmake/Modules/LLVMVersion.cmake"),
		"if(NOT DEFINED LLVM_VERSION_MAJOR)\n  set(LLVM_VERSION_MAJOR 23)\nendif()\n" +
		"  set(LLVM_VERSION_MINOR 1)\n  set(LLVM_VERSION_PATCH 4)\n");
	check(must(llvmSourceVersion(llvm)) == "23.1.4", "LLVM version from LLVMVersion.cmake");

	check(!parseWindowsTarget("x86_64-linux-gnu").ok, "a non-Windows target is refused");
	for (const name of ["x86_64-windows-gnu", "aarch64-windows-gnu"]) {
		const target = must(parseWindowsTarget(name));
		const x64 = name.startsWith("x86_64");
		const triple = x64 ? "x86_64-w64-windows-gnu" : "aarch64-w64-windows-gnu";
		const arch = x64 ? "AMD64" : "ARM64";
		const flags = builtinsCmakeArguments(target, "/s", "/stage", "/config", "/b", "/n", []);
		check(builtinsDirectory(target, "23") == "lib/clang/23/lib/" + triple &&
			flags.includes("-DCMAKE_C_COMPILER_TARGET=" + triple) &&
			flags.includes("-DCMAKE_SYSTEM_PROCESSOR=" + arch),
			name + " uses the requested compiler-rt triple and machine");
	}

	const args = builtinsCmakeArguments(WindowsTarget.X64, "/s", "/stage", "/stage/runtime/windows/x.cfg",
		"/b", "/n", ["-ffile-prefix-map=/s=/llvm-project"]);
	check(args.includes("-DCMAKE_C_FLAGS=--no-default-config " +
		"--config=/stage/runtime/windows/x.cfg -g0 -ffile-prefix-map=/s=/llvm-project"),
		"compiler-rt uses the shipped config without debug info");
	check(args.indexOf("-DCOMPILER_RT_BUILD_SANITIZERS=OFF") >= 0, "sanitizers are not built");
	check(args.includes("-DCOMPILER_RT_EXCLUDE_ATOMIC_BUILTIN=OFF"), "compiler-rt carries the __atomic_* calls");
	check(args.indexOf("-DCOMPILER_RT_BUILD_BUILTINS=OFF") < 0, "builtins are built");
	check(args.indexOf("-DCMAKE_C_COMPILER=/stage/bin/clang") >= 0, "the stage's clang compiles");
	const sanitizer = sanitizerCmakeArguments(WindowsTarget.X64, "/s", "/stage", "/stage/runtime/windows/x.cfg",
		"/b", "/n", []);
	check(sanitizer.indexOf("-DCOMPILER_RT_BUILD_SANITIZERS=OFF") < 0 &&
		sanitizer.indexOf("-DCOMPILER_RT_BUILD_BUILTINS=OFF") >= 0 &&
		sanitizer.indexOf("-DCOMPILER_RT_SANITIZERS_TO_BUILD=ubsan_minimal") >= 0,
		"the sanitizer build makes UBSan alone, through the same config");
	check(sanitizer.indexOf("-DCOMPILER_RT_HAS_GLINE_TABLES_ONLY_FLAG=OFF") >= 0 &&
		sanitizer.indexOf("-DCOMPILER_RT_HAS_G_FLAG=OFF") >= 0,
		"compiler-rt adds no line tables of its own to a sanitizer runtime, so no archive needs a strip");
	check(sanitizerArchives(WindowsTarget.X64).join(" ") ==
		"compiler-rt/lib/x86_64-w64-windows-gnu/libclang_rt.ubsan_standalone.a " +
		"compiler-rt/lib/x86_64-w64-windows-gnu/libclang_rt.ubsan_standalone_cxx.a",
		"the standalone UBSan and its C++ half are the archives the MinGW driver names");

	const engine = join(root, "engine");
	write(join(engine, "bin/clang"), "");
	write(join(engine, "lib/clang/23/include/stddef.h"), "");
	write(join(engine, "lib/clang/23/lib/windows/a.lib"), "");
	const stage = join(root, "stage");
	const made = must(linkEngineAround(engine, stage, "lib/clang/23/lib/x86_64-w64-windows-gnu"));
	check(made == join(stage, "lib/clang/23/lib/x86_64-w64-windows-gnu"), "the new directory is returned");
	write(join(made, "libclang_rt.builtins.a"), "!<arch>\n");
	check(isFile(join(stage, "lib/clang/23/include/stddef.h")), "engine headers reached through links");
	check(isFile(join(stage, "lib/clang/23/lib/windows/a.lib")), "engine siblings reached through links");
	check(isFile(join(stage, "bin/clang")), "engine bin reached through a link");
	check(!isFile(join(engine, "lib/clang/23/lib/x86_64-w64-windows-gnu/libclang_rt.builtins.a")),
		"the added file is not written into the engine");
	check(!linkEngineAround(engine, join(root, "stage2"), "lib/clang/23/lib/windows").ok,
		"a directory the engine already has is refused");

	if (platform != "windows") {
		const pinEngine = join(root, "pinEngine");
		if (!ensureDir(pinEngine).ok) { throw new Error("cannot make " + pinEngine); }
		must(writeEngineContract(pinEngine, "x86_64-linux", LLVM_PROJECT.version));
		const llvmTarball = join(root, LLVM_PROJECT.file);
		const mingwTarball = join(root, MINGW_W64.file);
		write(llvmTarball, "not llvm-project");
		write(mingwTarball, "not mingw-w64");
		const forged = prepareWindowsRuntime({
			target: WindowsTarget.X64, engine: pinEngine, mingwTarball, llvmTarball,
			cmake: llvmTarball, ninja: llvmTarball, output: join(root, "overlay"), jobs: 1,
		}, root);
		check(!forged.ok && forged.error.contains(llvmTarball + ": sha256 " + must(sha256File(llvmTarball)) +
			", expected " + LLVM_PROJECT.sha256),
			"an llvm-project tarball whose digest differs from the pin is refused with both digests");
		check(!exists(join(root, "overlay")) && !exists(join(root, ".overlay-work")),
			"a refused tarball claims no work directory and no output");
		const mingwRefused = verifyPinned(MINGW_W64, mingwTarball);
		check(!mingwRefused.ok && mingwRefused.error.contains(mingwTarball + ": sha256 " +
			must(sha256File(mingwTarball)) + ", expected " + MINGW_W64.sha256),
			"a mingw-w64 tarball whose digest differs from the pin is refused with both digests");
	}

	removeAll(root);
	console.log("windows runtime: " + String(checks) + " checks OK");
}

when (!testBuild) { main(); }
