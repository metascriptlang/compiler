import { cwd, platform } from "std/process";
import { basename, dirname, ensureDir, exists, isDir, isFile, join, readFile, removeAll, writeFile } from "std/fs";
import { randomUUIDSync } from "std/crypto";
import {
	TargetRuntimeRequest, compilerFlags, darwinBuiltinsCommand, darwinBuiltinsPath,
	darwinCxxCommand, darwinUbsanMinimalCommand, darwinUbsanMinimalPath, hostNeutral,
	installKernelHeaders, muslConfigureCommand, muslCxxCommand, prepareTargetRuntime, removeKernelHeaders,
	shellWord, targetConfigs, targetRecipe, wasmBuiltinsCommand, wasiLibcCommand, ATOMIC_BUILTINS,
	linuxBuiltinsCommand, glibcBuiltinsCommand,
} from "./targetRuntime";
import { DARWIN_SLICES, declaresSdkVersion, universalArchive } from "./darwinRuntime";
import { EngineCommand, LLVM_PROJECT, MINGW_W64, verifyPinned } from "./sourceEngine";
import { prepareWindowsRuntime } from "./windowsRuntime";
import { WindowsTarget } from "./windowsConfig";
import { writeEngineContract } from "./engineFiles";
import { sha256File } from "./fileDigest";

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

function recipeCases(): void {
	const bare = targetRecipe("wasm32-bare");
	if (!bare.ok) { throw new Error(bare.error); }
	expect(bare.value.libc == null && bare.value.sysroot == "",
		"bare Wasm does not have a libc or sysroot");
	const bareConfigs = targetConfigs(bare.value, "23");
	expect(bareConfigs.length == 1 &&
		bareConfigs[0].path == "runtime/wasm32-bare.cfg" &&
		bareConfigs[0].text == "-target wasm32-unknown-unknown\n-mcpu=lime1\n" +
			"-Xlinker -z\n-Xlinker stack-size=1048576\n" +
			"$-Xlinker $<CFGDIR>/../lib/clang/23/lib/" +
			"wasm32-unknown-unknown/libclang_rt.builtins.a\n",
		"bare Wasm config asks zig's freestanding 1 MiB stack and gives only the matching builtins to the linker");
	const bareBuiltins = wasmBuiltinsCommand(
		"cmake", "ninja", "/e", "/w/src/llvm", "/w", bare.value, "",
	);
	expect(bareBuiltins.args.includes("/w/src/llvm/runtimes") &&
		bareBuiltins.args.includes("-DCMAKE_SYSTEM_NAME=Generic") &&
		bareBuiltins.args.includes("-DLLVM_ENABLE_RUNTIMES=compiler-rt") &&
		bareBuiltins.args.includes("-DCMAKE_C_COMPILER_TARGET=wasm32-unknown-unknown") &&
		!bareBuiltins.args.some((arg: string): boolean => arg.startsWith("-DCMAKE_SYSROOT=")) &&
		bareBuiltins.args.includes("-DCOMPILER_RT_EXCLUDE_ATOMIC_BUILTIN=OFF"),
		"bare compiler-rt builds for unknown OS without a sysroot");
	const wasi = targetRecipe("wasm32-wasi");
	if (!wasi.ok) { throw new Error(wasi.error); }
	expect(wasi.value.config == "runtime/wasm32-wasi.cfg" &&
		wasi.value.sysroot == "runtime/wasm32-wasip1" &&
		wasi.value.runtimeTriple == "wasm32-unknown-wasip1",
		"the wasi recipe keeps msc's config name and clang's directory names");
	const wasiConfigs = targetConfigs(wasi.value, "23");
	expect(wasiConfigs.length == 2 && wasiConfigs[0].path == "runtime/wasm32-wasi.cfg" &&
		wasiConfigs[0].text == "-target wasm32-wasip1\n--sysroot=<CFGDIR>/wasm32-wasip1\n-mcpu=lime1\n" +
			"-Xlinker -z\n-Xlinker stack-size=16777216\n",
		"the C config keeps its sysroot and 16 MiB stack without requiring exceptions");
	expect(wasiConfigs[1].path == "runtime/wasm32-wasi.cxx.cfg" &&
		wasiConfigs[1].text == "-fwasm-exceptions -mllvm -wasm-use-legacy-eh=false\n" +
			"-stdlib=libc++\n$-lunwind\n",
		"only the WASI C++ companion selects standard Wasm EH and links its unwinder");
	expectRefusal(targetRecipe("riscv64-linux-musl"), "the built targets are", "a target without a recipe");
	const musl = targetRecipe("aarch64-linux-musl");
	if (!musl.ok) { throw new Error(musl.error); }
	const configs = targetConfigs(musl.value, "23");
	expect(configs.length == 4 && configs[0].path == "runtime/aarch64-linux-musl.cfg" &&
		configs[0].text == "-target aarch64-unknown-linux-musl\n--sysroot=<CFGDIR>/aarch64-linux-musl\n" +
		"--rtlib=compiler-rt\n--ld-path=<CFGDIR>/../bin/ld.lld\n" +
		"-idirafter <CFGDIR>/include/libc/aarch64-linux-any\n-idirafter <CFGDIR>/include/libc/any-linux-any\n" +
		"-Xlinker -z\n-Xlinker now\n-static\n-fno-PIE\n-Xlinker -z\n-Xlinker stack-size=16777216\n" &&
		configs[1].path == "runtime/aarch64-linux-musl.so.cfg" && configs[1].text.endsWith("-shared\n") &&
		!configs[1].text.contains("-static") && !configs[1].text.contains("stack-size") &&
		!configs[1].text.contains("-fno-PIE") && configs[1].text.contains("-Xlinker now\n") &&
		configs[2].path == "runtime/aarch64-linux-musl.cxx.cfg" &&
		configs[3].path == "runtime/aarch64-linux-musl.so.cxx.cfg" &&
		configs[2].text == "-nostdinc++\n" +
			"-isystem <CFGDIR>/aarch64-linux-musl/usr/include/aarch64-unknown-linux-musl/c++/v1\n" +
			"-isystem <CFGDIR>/include/c++/v1\n-stdlib=libc++\n--unwindlib=libunwind\n" &&
		configs[3].text == configs[2].text,
		"a musl target has the executable, shared and C++ configs msc asks for, reads the kernel headers every " +
		"Linux target shares, and only C++ links the unwinder");
	const configure = muslConfigureCommand("/e", "/w/src/musl-1.2.5", "/w", musl.value, "/o/runtime/aarch64-linux-musl", "/w/b.a");
	expect(configure.ok && configure.value.file == "sh" &&
		configure.value.args[1].startsWith("cd '/w/musl' && CC='/e/bin/clang" +
			(platform == "windows" ? ".exe" : "") + " --no-default-config") &&
		configure.value.args[1].contains("--target=aarch64-unknown-linux-musl --sysroot=/o/runtime/aarch64-linux-musl") &&
		configure.value.args[1].contains(" LIBCC='/w/b.a' '/w/src/musl-1.2.5/configure' --prefix=/usr --syslibdir=/lib"),
		"musl is configured out of tree for the target with the engine's tools and the builtins just built");
	expectRefusal(muslConfigureCommand("/e", "/w/src/musl", "/my work", musl.value, "/o/s", ""),
		"which split it", "a work path sh and make would split");
	expectRefusal(shellWord("/it's"), "which split it", "a path with a quote");
	const cxx = muslCxxCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", musl.value, "/o/runtime/aarch64-linux-musl");
	expect(cxx.args.includes("-DLIBCXXABI_HAS_CXA_THREAD_ATEXIT_IMPL=OFF") &&
		cxx.args.includes("-DLIBCXX_HAS_MUSL_LIBC=ON") &&
		cxx.args.includes("-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY") &&
		cxx.args.includes("-DCMAKE_SYSROOT=/o/runtime/aarch64-linux-musl"),
		"libc++abi is told musl has no __cxa_thread_atexit_impl, which a static try-compile cannot find out");
	const builtins = wasmBuiltinsCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", wasi.value, "/o/runtime/wasm32-wasip1");
	expect(builtins.file == "cmake" && builtins.args.includes("-S") &&
		builtins.args.includes("/w/src/llvm/compiler-rt") &&
		builtins.args.includes("-DCOMPILER_RT_BAREMETAL_BUILD=ON") &&
		builtins.args.includes("-DCMAKE_C_COMPILER_TARGET=wasm32-wasip1") &&
		builtins.args.includes("-DCOMPILER_RT_BUILD_SANITIZERS=OFF") &&
		builtins.args.includes("-DCMAKE_INSTALL_PREFIX=/w/builtins-install"),
		"the builtins are a bare-metal compiler-rt for the target, installed in the work directory");
	const glibc = targetRecipe("x86_64-linux-gnu.2.31");
	if (!glibc.ok) { throw new Error(glibc.error); }
	expect(builtins.args.includes(ATOMIC_BUILTINS) &&
		linuxBuiltinsCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", musl.value, "/o").args.includes(ATOMIC_BUILTINS) &&
		glibcBuiltinsCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", glibc.value, "").args.includes(ATOMIC_BUILTINS),
		"compiler-rt carries the __atomic_* calls on wasi, musl and glibc");
	const libc = wasiLibcCommand("cmake", "ninja", "/e", "/w/src/wasi-libc", "/w", wasi.value,
		"/o/runtime/wasm32-wasip1", "/w/b/libclang_rt.builtins.a");
	expect(libc.args.includes("-DTARGET_TRIPLE=wasm32-wasip1") &&
		libc.args.includes("-DBUILTINS_LIB=/w/b/libclang_rt.builtins.a") &&
		libc.args.includes("-DBUILD_SHARED=OFF") &&
		libc.args.includes("-DCMAKE_INSTALL_PREFIX=/o/runtime/wasm32-wasip1"),
		"wasi-libc installs into the sysroot against the builtins just built, so nothing is downloaded");
	for (const command of [builtins, libc]) {
		expect(command.args.includes("-DCMAKE_C_FLAGS=" + compilerFlags("/w")) &&
			compilerFlags("/w") == "--no-default-config -ffile-prefix-map=/w=.",
			"every compile ignores host configs and keeps the work path out of its output");
	}
}

function big32(data: Buffer, at: int32): uint32 {
	return ((data[at] as uint32) << 24) | ((data[at + 1] as uint32) << 16) |
		((data[at + 2] as uint32) << 8) | (data[at + 3] as uint32);
}

function darwinCases(): void {
	const macos = targetRecipe("macos");
	if (!macos.ok) { throw new Error(macos.error); }
	const configs = targetConfigs(macos.value, "23");
	expect(configs.length == 4 && configs[0].path == "runtime/darwin/aarch64-macos.cfg" &&
		configs[1].path == "runtime/darwin/aarch64-macos.cxx.cfg" &&
		configs[2].path == "runtime/darwin/x86_64-macos.cfg" &&
		configs[3].path == "runtime/darwin/x86_64-macos.cxx.cfg" && configs[3].text == configs[1].text &&
		configs[1].text == "-nostdinc++\n-isystem <CFGDIR>/cxx/include/c++/v1\n" +
			"-isystem <CFGDIR>/../include/c++/v1\n-nostdlib++\n" +
			"-Xlinker -L<CFGDIR>/cxx\n$-lc++\n$-lc++abi\n" &&
		configs[2].text == "--target=x86_64-apple-macos11.0\n-isysroot <CFGDIR>/sysroot\n" +
			"-fuse-ld=lld\n--ld-path=<CFGDIR>/../../bin/ld64.lld\n" &&
		macos.value.sysroot == "runtime/darwin/sysroot",
		"one macOS overlay holds both configs msc asks for over one sysroot, linked by the engine's lld");
	expect(darwinBuiltinsPath("23") == "lib/clang/23/lib/darwin/libclang_rt.osx.a",
		"the builtins sit where the clang driver looks for them on macOS");
	const command = darwinBuiltinsCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", "/o/sysroot");
	const releaseFlags = "-DCMAKE_C_FLAGS_RELEASE=-O3 -DNDEBUG " + compilerFlags("/w");
	expect(command.args.includes("-DCMAKE_SYSTEM_NAME=Darwin") &&
		command.args.includes("-DCMAKE_OSX_SYSROOT=/o/sysroot") &&
		command.args.includes("-DDARWIN_macosx_CACHED_SYSROOT=/o/sysroot") &&
		command.args.includes("-DDARWIN_macosx_OVERRIDE_SDK_VERSION=27.0") &&
		command.args.includes("-DDARWIN_osx_BUILTIN_ARCHS=x86_64;arm64") &&
		command.args.includes("-DCMAKE_OSX_DEPLOYMENT_TARGET=11.0") &&
		command.args.includes(releaseFlags) &&
		command.args.includes("-DCMAKE_C_COMPILER_TARGET=arm64-apple-macos11.0") &&
		command.args.some((arg: string): boolean => arg.startsWith("-DCMAKE_INSTALL_NAME_TOOL=/e/bin/")),
		"the macOS builtins build against the pinned sysroot with both SDK answers given, " +
		"and the flags that keep the work path out reach its libraries");
	const ubsan = darwinUbsanMinimalCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", "/o/sysroot",
		DARWIN_SLICES[1]);
	expect(darwinUbsanMinimalPath("23") == "lib/clang/23/lib/darwin/libclang_rt.ubsan_minimal_osx.a" &&
		ubsan.args.includes("/w/sanitizers-arm64") && ubsan.args.includes("-DDARWIN_osx_ARCHS=arm64") &&
		ubsan.args.includes("-DCMAKE_CXX_COMPILER_TARGET=arm64-apple-macos11.0") &&
		ubsan.args.includes("-DCOMPILER_RT_SANITIZERS_TO_BUILD=ubsan_minimal") &&
		ubsan.args.includes("-DCOMPILER_RT_BUILD_BUILTINS=OFF") &&
		ubsan.args.includes("-DCMAKE_C_FLAGS=" + compilerFlags("/w")) &&
		command.args.includes("-DCOMPILER_RT_BUILD_SANITIZERS=OFF"),
		"the minimal UBSan runtime is built as a static archive, one architecture a build directory");
	const cxx = darwinCxxCommand("cmake", "ninja", "/e", "/w/src/llvm", "/w", "/o/sysroot",
		DARWIN_SLICES[0]);
	expect(cxx.args.includes("/w/cxx-x86_64") && cxx.args.includes("-DCMAKE_OSX_ARCHITECTURES=x86_64") &&
		cxx.args.includes("-DCMAKE_CXX_COMPILER_TARGET=x86_64-apple-macos11.0") &&
		cxx.args.includes("-DLLVM_ENABLE_RUNTIMES=libcxxabi;libcxx") &&
		cxx.args.includes("-DLIBCXXABI_USE_LLVM_UNWINDER=OFF") &&
		cxx.args.includes("-DLIBCXX_ENABLE_SHARED=OFF") &&
		cxx.args.includes("-DCMAKE_INSTALL_PREFIX=/w/cxx-install-x86_64"),
		"libc++ for macOS is static, unwinds through libSystem and is built once an architecture");
	expect(declaresSdkVersion("#define __MAC_26_6  260600\n#define __MAC_27_0   270000\n", "27.0") &&
		!declaresSdkVersion("#define __MAC_27_0_1 1\n// __MAC_27_0\n", "27.0"),
		"the SDK version is the one the availability header defines");
	const thin = Buffer.concat(Buffer.fromString("!<arch>\n", "utf8"), Buffer.alloc(3));
	const fat = universalArchive(DARWIN_SLICES, [thin, thin]);
	if (!fat.ok) { throw new Error(fat.error); }
	const data = fat.value;
	expect(data.length == 48 + 11 + 5 + 11 && big32(data, 0) == 0xcafebabe && big32(data, 4) == 2 &&
		big32(data, 8) == 0x01000007 && big32(data, 12) == 3 && big32(data, 16) == 48 &&
		big32(data, 20) == 11 && big32(data, 24) == 3 &&
		big32(data, 28) == 0x0100000c && big32(data, 32) == 0 && big32(data, 36) == 64 &&
		big32(data, 40) == 11 && data[48] == 33 && data[64] == 33,
		"a universal archive is a big-endian table of the slices, each on an 8-byte boundary");
	expectRefusal(universalArchive(DARWIN_SLICES, [thin]), "one archive per slice", "a missing slice");
	expectRefusal(universalArchive(DARWIN_SLICES, [thin, Buffer.alloc(16)]), "not an ar archive",
		"a slice that is not an archive");
}

function receiptCases(): void {
	const windows = [["C:\\w\\work", "<work>"], ["C:\\e\\bundle", "<engine>"], ["C:/tools/cmake.exe", "<cmake>"]];
	const posix = [["/w/work", "<work>"], ["/e/bundle", "<engine>"], ["/usr/bin/cmake", "<cmake>"]];
	expect(hostNeutral("-DCMAKE_C_COMPILER=C:/e/bundle/bin/clang.exe", windows) ==
		hostNeutral("-DCMAKE_C_COMPILER=/e/bundle/bin/clang", posix) &&
		hostNeutral("C:/w/work/builtins", windows) == "<work>/builtins" &&
		hostNeutral("C:/tools/cmake.exe", windows) == hostNeutral("/usr/bin/cmake", posix),
		"a receipt records the same command on a Windows and a POSIX host");
}

function refusalCases(dir: string): void {
	const made = ensureDir(dir);
	if (!made.ok) { throw new Error(made.error.message); }
	const file = join(dir, "llvm-project-1.2.3.src.tar.xz");
	if (!writeFile(file, "not a tarball").ok) { throw new Error("write"); }
	const request: TargetRuntimeRequest = {
		engine: dir, target: "wasm32-wasi", llvmTarball: file,
		sources: dir, cmake: file, ninja: file, work: join(dir, "work"),
		output: join(dir, "overlay"), jobs: 4,
	};
	expectRefusal(prepareTargetRuntime({ ...request, target: "riscv64-linux-gnu" }),
		"no source runtime for riscv64-linux-gnu", "an unknown target");
	expectRefusal(prepareTargetRuntime({ ...request, jobs: 0 }), "--jobs", "no jobs");
	expectRefusal(prepareTargetRuntime(request), "HOST", "an engine without its contract");
	const engine = join(dir, "engine");
	if (!ensureDir(engine).ok) { throw new Error("cannot make " + engine); }
	const sealed = writeEngineContract(engine, "x86_64-linux", LLVM_PROJECT.version);
	if (!sealed.ok) { throw new Error(sealed.error); }
	const digest = sha256File(file);
	if (!digest.ok) { throw new Error(digest.error); }
	expectRefusal(prepareTargetRuntime({ ...request, engine }),
		basename(file) + ": sha256 " + digest.value + ", expected " + LLVM_PROJECT.sha256,
		"a tarball whose digest differs from the pinned llvm-project, named with both digests");
	expect(!exists(join(dir, "work")) && !exists(join(dir, "overlay")),
		"a refused request extracts and publishes nothing");
}

function windowsPinCases(dir: string): void {
	if (platform == "windows") { return; }
	const engine = join(dir, "pinEngine");
	if (!ensureDir(engine).ok) { throw new Error("cannot make " + engine); }
	const sealed = writeEngineContract(engine, "x86_64-linux", LLVM_PROJECT.version);
	if (!sealed.ok) { throw new Error(sealed.error); }
	const llvmTarball = join(dir, LLVM_PROJECT.file);
	const mingwTarball = join(dir, MINGW_W64.file);
	put(llvmTarball, "not llvm-project");
	put(mingwTarball, "not mingw-w64");
	const llvmDigest = sha256File(llvmTarball);
	const mingwDigest = sha256File(mingwTarball);
	if (!llvmDigest.ok || !mingwDigest.ok) { throw new Error("digest"); }
	expectRefusal(prepareWindowsRuntime({
		target: WindowsTarget.X64, engine, mingwTarball, llvmTarball,
		cmake: llvmTarball, ninja: llvmTarball, output: join(dir, "windowsOverlay"), jobs: 1,
	}, dir), llvmTarball + ": sha256 " + llvmDigest.value + ", expected " + LLVM_PROJECT.sha256,
		"an llvm-project tarball whose digest differs from the pin, refused by the Windows producer with both digests");
	expect(!exists(join(dir, "windowsOverlay")) && !exists(join(dir, ".windowsOverlay-work")),
		"a refused tarball claims no work directory and no output");
	expectRefusal(verifyPinned(MINGW_W64, mingwTarball),
		mingwTarball + ": sha256 " + mingwDigest.value + ", expected " + MINGW_W64.sha256,
		"a mingw-w64 tarball whose digest differs from the pin, with both digests");
}

function put(path: string, text: string): void {
	if (!ensureDir(dirname(path)).ok || !writeFile(path, text).ok) { throw new Error("write " + path); }
}

function read(path: string): string {
	const text = readFile(path);
	return text.ok ? text.value : "";
}

function kernelHeaderCases(dir: string): void {
	const work = join(dir, "kernel");
	put(join(work, "kernel-x86/include/linux/types.h"), "shared");
	put(join(work, "kernel-arm64/include/linux/types.h"), "shared");
	put(join(work, "kernel-x86/include/asm/unistd.h"), "x86 numbers");
	put(join(work, "kernel-arm64/include/asm/unistd.h"), "arm64 numbers");
	put(join(work, "kernel-x86/include/linux/a.out.h"), "x86 only");
	const libc = join(dir, "runtime/include/libc");
	const refuse = (step: EngineCommand): Result<void, string> => Result.err("ran " + step.file);
	for (const arch of ["x86_64", "aarch64"]) {
		const own = installKernelHeaders("make", "/linux", work, arch, libc, refuse);
		expect(own.ok && own.value == join(work, arch == "x86_64" ? "kernel-x86/include" : "kernel-arm64/include"),
			"an installed pair of kernel trees is split without running make again");
	}
	expect(read(join(libc, "any-linux-any/linux/types.h")) == "shared" &&
		read(join(libc, "x86-linux-any/asm/unistd.h")) == "x86 numbers" &&
		read(join(libc, "aarch64-linux-any/asm/unistd.h")) == "arm64 numbers" &&
		read(join(libc, "x86-linux-any/linux/a.out.h")) == "x86 only" &&
		!isFile(join(libc, "any-linux-any/linux/a.out.h")) && !isFile(join(libc, "any-linux-any/asm/unistd.h")),
		"a header both CPUs hold alike is shipped once, in any-linux-any, and the rest under its CPU");
	expectRefusal(installKernelHeaders("make", "/linux", work, "riscv64", libc, refuse), "riscv64",
		"a CPU without kernel headers is refused by name");
	const include = join(dir, "sysroot/usr/include");
	put(join(include, "linux/types.h"), "shared");
	put(join(include, "linux/a.out.h"), "x86 only");
	put(join(include, "asm/unistd.h"), "x86 numbers");
	put(join(include, "stdio.h"), "musl");
	const removed = removeKernelHeaders(join(work, "kernel-x86/include"), include);
	expect(removed.ok && isFile(join(include, "stdio.h")) && !isDir(join(include, "linux")) &&
		!isDir(join(include, "asm")),
		"the kernel headers leave a musl sysroot after its build, with their emptied directories, and musl's stay");
}

function run(): void {
	recipeCases();
	darwinCases();
	receiptCases();
	const token = randomUUIDSync();
	if (!token.ok) { throw new Error(token.error.message); }
	const dir = join(join(cwd(), "out"), "targetRuntimeTest-" + token.value);
	refusalCases(dir);
	windowsPinCases(dir);
	kernelHeaderCases(dir);
	if (!removeAll(dir).ok) { throw new Error("cannot remove " + dir); }
	console.log("targetRuntime: " + String(cases) + " cases OK");
}

when (!testBuild) { run(); }
