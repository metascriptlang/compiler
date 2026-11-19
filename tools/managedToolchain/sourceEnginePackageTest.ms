import { arch, cwd, platform } from "std/process";
import { chmod, ensureDir, exists, isFile, join, removeAll, symlink, writeFile } from "std/fs";
import { randomUUIDSync } from "std/crypto";
import { readUtf8File } from "./textFile";
import { samePhysicalFile } from "./nativePath";
import {
	engineHostKey, llvmTreeVersion, packageSourceEngine, requiredResources,
	requiredTools, toolVersionLine,
} from "./sourceEnginePackage";

let cases: int32 = 0;

function expect(condition: boolean, what: string): void {
	cases += 1;
	if (!condition) { throw new Error("failed: " + what); }
}

function expectRefusal<T>(result: Result<T, string>, needle: string, what: string): void {
	cases += 1;
	if (result.ok) { throw new Error("accepted: " + what); }
	if (!result.error.contains(needle)) {
		throw new Error(what + ": " + result.error + " lacks " + needle);
	}
}

function pureCases(): void {
	const mac = engineHostKey("darwin", "arm64");
	expect(mac.ok && mac.value == "aarch64-macos", "an arm64 Mac");
	const linux = engineHostKey("linux", "amd64");
	expect(linux.ok && linux.value == "x86_64-linux", "an x86_64 Linux host");
	const windows = engineHostKey("windows", "amd64");
	expect(windows.ok && windows.value == "x86_64-windows", "an x64 Windows host");
	expect(requiredResources("x86_64-windows", "23").join(" ") == "lib/clang/23/include/stddef.h",
		"a Windows engine ships no runtime library: the mingw runtime carries the builtins");
	expect(requiredTools("x86_64-windows").includes("ld.lld.exe") &&
		requiredTools("x86_64-windows").includes("llvm-readobj.exe") &&
		requiredTools("x86_64-windows").includes("dsymutil.exe") &&
		requiredTools("x86_64-windows").length == 17, "Windows needs its whole tool family by .exe name");
	expectRefusal(engineHostKey("linux", "riscv64"), "no source engine packaging",
		"an unknown machine");
	const darwin = requiredResources("aarch64-macos", "23").join(" ");
	expect(darwin.contains("lib/clang/23/lib/darwin/libclang_rt.asan_osx_dynamic.dylib") &&
		darwin.contains("libclang_rt.ubsan_osx_dynamic.dylib") &&
		darwin.contains("libclang_rt.tsan_osx_dynamic.dylib") &&
		darwin.contains("libclang_rt.ubsan_minimal_osx_dynamic.dylib") &&
		!darwin.contains("libclang_rt.osx.a") && !darwin.contains("ubsan_minimal_osx.a"),
		"a macOS engine keeps the sanitizer dylibs built for its host, the minimal one too while an " +
		"installed msc still links it; the builtins and the minimal UBSan archive come from the overlay");
	expect(requiredResources("x86_64-linux", "23").join(" ") == "lib/clang/23/include/stddef.h",
		"a Linux engine ships no runtime library: the glibc and musl overlays carry theirs");
	expect(requiredTools("x86_64-linux").includes("ld.lld") &&
		requiredTools("aarch64-macos").includes("ld64.lld"), "each host's linker");
	const tree = llvmTreeVersion("if(1)\n  set(LLVM_VERSION_MAJOR 23)\nendif()\n" +
		"set(LLVM_VERSION_MINOR 1)\nset(LLVM_VERSION_PATCH 4)\n");
	expect(tree.ok && tree.value == "23.1.4", "the source tree's version");
	expectRefusal(llvmTreeVersion("set(LLVM_VERSION_MAJOR 23)\nset(LLVM_VERSION_MINOR x)\n"),
		"LLVM_VERSION_MINOR", "a non-numeric minor");
	const lld = toolVersionLine("LLD 23.1.4 (compatible with GNU linkers)\n", "LLD ");
	expect(lld.ok && lld.value == "23.1.4", "lld's version line");
	expectRefusal(toolVersionLine("Homebrew clang version 23.1.4", "LLD "), "no 'LLD '",
		"another tool's output");
}

function written(path: string, text: string): void {
	if (!ensureDir(path.slice(0, path.lastIndexOf("/"))).ok || !writeFile(path, text).ok) {
		throw new Error("cannot write " + path);
	}
}

const TARGET_LIBRARY = "lib/clang/1/lib/x86_64-unknown-linux-gnu/libclang_rt.builtins.a";

function fixture(dir: string, host: string, aliasTarget: string): string[] {
	const install = join(dir, "install");
	const source = join(dir, "llvm-project-1.2.3.src");
	written(join(install, "bin/llvm"), "#!/bin/sh\ncase \"$(basename \"$0\")\" in\n" +
		"clang*) echo 'clang version 1.2.3 (fixture)';;\n*) echo 'LLD 1.2.3 (fixture)';;\nesac\n");
	if (!chmod(join(install, "bin/llvm"), 0o755).ok) { throw new Error("chmod"); }
	const multicall = readUtf8File(join(install, "bin/llvm"));
	if (!multicall.ok) { throw new Error(multicall.error); }
	written(join(install, "bin/llvm-copy"), multicall.value);
	if (!chmod(join(install, "bin/llvm-copy"), 0o755).ok) { throw new Error("chmod"); }
	written(join(install, "bin/llvm.txt"), multicall.value);
	for (const tool of requiredTools(host)) {
		if (!symlink(aliasTarget, join(install, "bin/" + tool)).ok) { throw new Error("symlink"); }
	}
	for (const rel of requiredResources(host, "1")) { written(join(install, rel), rel); }
	written(join(install, TARGET_LIBRARY), "a target's builtins");
	written(join(install, "PROVENANCE.json"), "{\"cacheFile\": \"llvmEngine.cmake\", " +
		"\"cacheSha256\": \"" + "a".repeat(64) + "\", \"llvmVersion\": \"1.2.3\", " +
		"\"sourceEdits\": [], \"sourceSha256\": \"" + "b".repeat(64) + "\", " +
		"\"sourceTarball\": \"llvm-project-1.2.3.src.tar.xz\"}\n");
	written(join(source, "cmake/Modules/LLVMVersion.cmake"),
		"set(LLVM_VERSION_MAJOR 1)\nset(LLVM_VERSION_MINOR 2)\nset(LLVM_VERSION_PATCH 3)\n");
	for (const component of ["llvm", "clang", "lld", "compiler-rt"]) {
		written(join(source, component + "/LICENSE.TXT"), component + " license\n");
	}
	return [install, source];
}

function packagingCases(dir: string, host: string): void {
	const [install, source] = fixture(join(dir, "good"), host, "llvm");
	const output = join(dir, "engine");
	const packaged = packageSourceEngine(install, source, output);
	if (!packaged.ok) { throw new Error("packaging refused: " + packaged.error); }
	expect(packaged.value.contract.host == host &&
		packaged.value.contract.version == "1.2.3", "the contract names host and version");
	const receipt = readUtf8File(join(output, "notices/provenance.json"));
	expect(receipt.ok && receipt.value.contains("\"local-source-engine-proof\"") &&
		receipt.value.contains("\"redistributionCertified\": false") &&
		receipt.value.contains("notices/compiler-rt/LICENSE.TXT"),
		"the receipt names its kind, its licenses and no redistribution claim");
	expect(isFile(join(output, "notices/lld/LICENSE.TXT")), "each component's license ships");
	const copy = samePhysicalFile(join(output, "bin/llvm"), join(output, "bin/llvm-copy"));
	expect(copy.ok && copy.value, "a tool installed as a copy of another is stored once");
	const text = samePhysicalFile(join(output, "bin/llvm"), join(output, "bin/llvm.txt"));
	expect(text.ok && !text.value, "a file that is not executable never shares a tool's mode");
	let shipped = true;
	for (const rel of requiredResources(host, "1")) { shipped = shipped && isFile(join(output, rel)); }
	expect(shipped && !exists(join(output, TARGET_LIBRARY)),
		"the engine ships its headers and no target's runtime library");
	expectRefusal(packageSourceEngine(install, source, output), "exists",
		"an existing output is never replaced");
	const [strayInstall, straySource] = fixture(join(dir, "stray"), host, "../outside");
	expectRefusal(packageSourceEngine(strayInstall, straySource, join(dir, "strayEngine")),
		"is not an alias of bin/llvm", "an alias that leaves the multicall binary");
	expect(!exists(join(dir, "strayEngine")), "a refused package publishes nothing");
	const [oldInstall, oldSource] = fixture(join(dir, "old"), host, "llvm");
	written(join(oldSource, "cmake/Modules/LLVMVersion.cmake"),
		"set(LLVM_VERSION_MAJOR 1)\nset(LLVM_VERSION_MINOR 2)\nset(LLVM_VERSION_PATCH 4)\n");
	expectRefusal(packageSourceEngine(oldInstall, oldSource, join(dir, "oldEngine")),
		"source tree is LLVM 1.2.4", "a source tree of another release");
	const [bareInstall, bareSource] = fixture(join(dir, "bare"), host, "llvm");
	const missing = requiredResources(host, "1")[0];
	if (!removeAll(join(bareInstall, missing)).ok) { throw new Error("remove"); }
	expectRefusal(packageSourceEngine(bareInstall, bareSource, join(dir, "bareEngine")),
		"install lacks " + missing, "an install without the compiler's own headers");
}

function run(): void {
	pureCases();
	const host = engineHostKey(platform, arch);
	if (host.ok && !host.value.endsWith("-windows")) {
		const token = randomUUIDSync();
		if (!token.ok) { throw new Error(token.error.message); }
		const dir = join(join(cwd(), "out"), "sourceEnginePackageTest-" + token.value);
		packagingCases(dir, host.value);
		if (!removeAll(dir).ok) { throw new Error("cannot remove " + dir); }
	}
	console.log("sourceEnginePackage: " + String(cases) + " cases OK");
}

when (!testBuild) { run(); }
