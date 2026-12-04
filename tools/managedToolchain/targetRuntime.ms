import { env, platform } from "std/process";
import {
	dirname, ensureDir, isDir, isFile, join, readDirNames, readFileBytes, remove, removeAll, rmdir,
	writeFileBytes,
} from "std/fs";
import { jsonValueOf } from "std/serialize/json";
import { stringifyPretty } from "std/serialize/json/stringify";
import { sha256File } from "./fileDigest";
import { containsExistingRoot } from "./nativePath";
import { renameNoReplace } from "./nativePublication";
import { asciiEngineJson, claimPartial } from "./windowsEngine";
import { copyBundleTree } from "./bundleAssembly";
import { installCxxSiteConfig, installSharedCxxHeaders } from "./cxxHeaders";
import { captureToolUtf8 } from "./processCapture";
import {
	EngineCommand, LLVM_PROJECT, PinnedSource, existingFile, extractLlvmSource, extractTarball, hostTool,
	pathWithToolDir, refuseExisting, runCommand, verifyPinned,
} from "./sourceEngine";
import {
	absoluteEnginePath, copyEngineFile, engineIo, listEngineFiles, verifyEngineContract,
	writeEngineText,
} from "./engineFiles";
import { readUtf8File } from "./textFile";
import {
	DarwinTarget, MINIMUM_MACOS_VERSION, darwinConfigName, renderDarwinConfig,
} from "./darwinConfig";
import { GLIBC_LIBRARIES, parseAbilists, selectStubs, stubAssembly, versionScript } from "./glibcStubs";
import {
	GLIBC_BUILTINS, GLIBC_HEADERS, GLIBC_SOURCES, GLIBC_VERSION, GlibcCommand, GlibcTarget, GlibcTools,
	glibcConfigText, glibcHeaderDirectories, glibcLibcHeaderDirectories, glibcTarget, nonsharedCommands, sourcesServe,
	startFileCommands, stubFileName, stubLinkCommand,
} from "./glibcRuntime";
import {
	DARWIN_BUILTINS_NAME, DARWIN_HEADERS, DARWIN_LIBSYSTEM, DARWIN_SLICES, DARWIN_UBSAN_MINIMAL_NAME,
	DARWIN_UBSAN_MINIMAL_TARGET, DarwinSlice, darwinBuiltinsArguments, darwinBuiltinsTarget,
	darwinUbsanMinimalArguments, declaresSdkVersion, universalArchive,
} from "./darwinRuntime";

export const TARGET_RECEIPT_KIND = "local-source-target-runtime";

export enum RuntimeFamily {
	Wasm,
	Musl,
	Darwin,
	Glibc,
}

export struct TargetRecipe {
	target: string;
	family: RuntimeFamily;
	config: string;
	sysroot: string;
	clangTarget: string;
	runtimeTriple: string;
	arch: string;
	libc: PinnedSource | null;
	kernel: PinnedSource | null;
}

export struct TargetRuntimeRequest {
	engine: string;
	target: string;
	llvmTarball: string;
	sources: string;
	cmake: string;
	ninja: string;
	work: string;
	output: string;
	jobs: int32;
}

export struct TargetSourceRecord {
	name: string;
	version: string;
	file: string;
	url: string;
	sha256: string;
}

export struct TargetRuntimeReceipt {
	kind: string;
	target: string;
	engineVersion: string;
	statement: string;
	sources: TargetSourceRecord[];
	commands: string[][];
	notices: string[];
	redistributionCertified: boolean;
}

export const WASI_LIBC: PinnedSource = {
	name: "wasi-libc",
	version: "wasi-sdk-34",
	file: "wasi-libc-wasi-sdk-34.tar.gz",
	url: "https://github.com/WebAssembly/wasi-libc/archive/refs/tags/wasi-sdk-34.tar.gz",
	sha256: "21bc47f96cf0eb535e532697dce4cdfdbc91f59223bdc00d8495d191888c5fe8",
	root: "wasi-libc-wasi-sdk-34",
	licenses: ["LICENSE", "LICENSE-APACHE", "LICENSE-APACHE-LLVM", "LICENSE-MIT"],
};

const WASI_SDK: PinnedSource = {
	name: "wasi-sdk",
	version: "wasi-sdk-34",
	file: "wasi-sdk-34.tar.gz",
	url: "https://github.com/WebAssembly/wasi-sdk/archive/refs/tags/wasi-sdk-34.tar.gz",
	sha256: "3d7bc84a88b1a90a6cec5a6797e744c958bb7b357781797003a0ca2a8beaa2c9",
	root: "wasi-sdk-wasi-sdk-34",
	licenses: ["LICENSE"],
};

const WASI_EXCEPTIONS = "-fwasm-exceptions -mllvm -wasm-use-legacy-eh=false";

export const MUSL: PinnedSource = {
	name: "musl",
	version: "1.2.5",
	file: "musl-1.2.5.tar.gz",
	url: "https://musl.libc.org/releases/musl-1.2.5.tar.gz",
	sha256: "a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4",
	root: "musl-1.2.5",
	licenses: ["COPYRIGHT"],
};

export const LINUX_HEADERS: PinnedSource = {
	name: "linux",
	version: "7.3",
	file: "linux-7.3.tar.xz",
	url: "https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.3.tar.xz",
	sha256: "87363c24f10e06321eb362765521094e94471f6bff8bce2d6b3e40f39f004953",
	root: "linux-7.3",
	licenses: ["COPYING", "LICENSES/preferred/GPL-2.0", "LICENSES/exceptions/Linux-syscall-note"],
};

export const ZIG_LIBC: PinnedSource = {
	name: "zig",
	version: "16d31ceed5de91b469e010b4a8d515236ad6bf14",
	file: "zig-16d31ceed5de91b469e010b4a8d515236ad6bf14.tar.gz",
	url: "https://codeberg.org/ziglang/zig/archive/16d31ceed5de91b469e010b4a8d515236ad6bf14.tar.gz",
	sha256: "0758414bdba8846d88bad6397696b6d316578f171f7dc47f043c45cd0d4b1bbe",
	root: "zig",
	licenses: ["LICENSE"],
};
export const ZIG_DARWIN_SDK_VERSION = "27.0";

// The macOS headers come from Apple's open-source releases under APSL 2.0, whose text zig's tree does not carry.
export const APPLE_LICENSE: PinnedSource = {
	name: "apple-libc",
	version: "Libc-1752.120.2",
	file: "APPLE_LICENSE-Libc-1752.120.2",
	url: "https://raw.githubusercontent.com/apple-oss-distributions/Libc/Libc-1752.120.2/APPLE_LICENSE",
	sha256: "e5881019d8766c1e88a5fe1dbca4ba40c78011d41fcb18f6e9f50df60182685b",
	root: "",
	licenses: ["APPLE_LICENSE"],
};
// glibc's crt files and its libc_nonshared.a are LGPL 2.1; the pinned kernel tarball carries the licence's text.
const LGPL_TEXT = "LICENSES/preferred/LGPL-2.1";
const DARWIN_RUNTIME = "runtime/darwin";

const SOURCE_TARGETS =
	"wasm32-bare, wasm32-wasi, x86_64-linux-musl, aarch64-linux-musl, macos, " +
	"x86_64-linux-gnu.2.31, aarch64-linux-gnu.2.31";

export function targetRecipe(target: string): Result<TargetRecipe, string> {
	if (target == "wasm32-bare") {
		return Result.ok({
			target,
			family: RuntimeFamily.Wasm,
			config: "runtime/wasm32-bare.cfg",
			sysroot: "",
			clangTarget: "wasm32-unknown-unknown",
			runtimeTriple: "wasm32-unknown-unknown",
			arch: "wasm32",
			libc: null,
			kernel: null,
		});
	}
	if (target == "wasm32-wasi") {
		return Result.ok({
			target,
			family: RuntimeFamily.Wasm,
			config: "runtime/wasm32-wasi.cfg",
			sysroot: "runtime/wasm32-wasip1",
			clangTarget: "wasm32-wasip1",
			runtimeTriple: "wasm32-unknown-wasip1",
			arch: "wasm32",
			libc: WASI_LIBC,
			kernel: null,
		});
	}
	if (target == "x86_64-linux-musl" || target == "aarch64-linux-musl") {
		const arch = target.slice(0, target.indexOf("-"));
		return Result.ok({
			target,
			family: RuntimeFamily.Musl,
			config: "runtime/" + target + ".cfg",
			sysroot: "runtime/" + target,
			clangTarget: arch + "-unknown-linux-musl",
			runtimeTriple: arch + "-unknown-linux-musl",
			arch,
			libc: MUSL,
			kernel: LINUX_HEADERS,
		});
	}
	for (const arch of ["x86_64", "aarch64"]) {
		const glibc = try glibcTarget(arch);
		if (target != glibc.name) { continue; }
		return Result.ok({
			target,
			family: RuntimeFamily.Glibc,
			config: "runtime/" + target + ".cfg",
			sysroot: "runtime/" + target,
			clangTarget: glibc.clangTarget,
			runtimeTriple: glibc.clangTarget,
			arch,
			libc: ZIG_LIBC,
			kernel: LINUX_HEADERS,
		});
	}
	if (target == "macos") {
		return Result.ok({
			target,
			family: RuntimeFamily.Darwin,
			config: "",
			sysroot: DARWIN_RUNTIME + "/sysroot",
			clangTarget: "",
			runtimeTriple: "darwin",
			arch: "",
			libc: ZIG_LIBC,
			kernel: null,
		});
	}
	return Result.err("no source runtime for " + target + ": the built targets are " + SOURCE_TARGETS);
}

export struct TargetConfig {
	path: string;
	text: string;
}

function wasmBuiltinsPath(recipe: TargetRecipe, major: string): string {
	return `lib/clang/${major}/lib/${recipe.runtimeTriple}/libclang_rt.builtins.a`;
}

const DARWIN_CXX = DARWIN_RUNTIME + "/cxx";
// The macOS SDK's own libc++ is a stub of the system's dylib and its headers; the pinned sysroot has neither.
export const DARWIN_CXX_CONFIG = "-nostdinc++\n-isystem <CFGDIR>/cxx/include/c++/v1\n" +
	"-isystem <CFGDIR>/../include/c++/v1\n-nostdlib++\n" +
	"-Xlinker -L<CFGDIR>/cxx\n$-lc++\n$-lc++abi\n";
const DARWIN_CXX_ARCHIVES: string[] = ["libc++.a", "libc++abi.a"];

export function darwinBuiltinsPath(major: string): string {
	return `lib/clang/${major}/lib/darwin/${DARWIN_BUILTINS_NAME}`;
}

export function darwinUbsanMinimalPath(major: string): string {
	return `lib/clang/${major}/lib/darwin/${DARWIN_UBSAN_MINIMAL_NAME}`;
}

// The stack an executable asks its loader for: musl sizes every thread it starts from it, and a wasm program
// has no other stack. zig asks 16 MiB, and 1 MiB for a freestanding wasm module.
const PROGRAM_STACK = 16777216;
// Every relocation resolved at load, so RELRO covers the GOT, as zig links every ELF image.
const BIND_NOW = "-Xlinker -z\n-Xlinker now\n";
// zig's wasm baseline: the features every current engine runs, without reference types.
const WASM_CPU = "-mcpu=lime1\n";
const FREESTANDING_STACK = 1048576;

function stackSize(bytes: int32): string {
	return `-Xlinker -z\n-Xlinker stack-size=${bytes}\n`;
}

export function targetConfigs(recipe: TargetRecipe, major: string): TargetConfig[] {
	if (recipe.family == RuntimeFamily.Darwin) {
		const configs: TargetConfig[] = [];
		for (const target of [DarwinTarget.Arm64, DarwinTarget.X64]) {
			const name = darwinConfigName(target);
			configs.push({ path: DARWIN_RUNTIME + "/" + name, text: renderDarwinConfig(target) });
			configs.push({
				path: DARWIN_RUNTIME + "/" + name.slice(0, name.length - 4) + ".cxx.cfg",
				text: DARWIN_CXX_CONFIG,
			});
		}
		return configs;
	}
	if (recipe.libc == null) {
		return [{
			path: recipe.config,
			text: `-target ${recipe.clangTarget}\n${WASM_CPU}` + stackSize(FREESTANDING_STACK) +
				`$-Xlinker $<CFGDIR>/../${wasmBuiltinsPath(recipe, major)}\n`,
		}];
	}
	if (recipe.family == RuntimeFamily.Glibc) {
		const glibc = glibcTarget(recipe.arch);
		if (!glibc.ok) { return []; }
		const stem = recipe.config.slice(0, recipe.config.length - 4);
		const cxx = glibcCxxConfigText(glibc.value);
		return [
			{ path: recipe.config, text: glibcConfigText(glibc.value, major, false) },
			{ path: stem + ".so.cfg", text: glibcConfigText(glibc.value, major, true) },
			{ path: stem + ".cxx.cfg", text: cxx },
			{ path: stem + ".so.cxx.cfg", text: cxx },
		];
	}
	const directory = recipe.sysroot.slice(dirname(recipe.config).length + 1);
	const base = "-target " + recipe.clangTarget + "\n--sysroot=<CFGDIR>/" + directory + "\n";
	const stem = recipe.config.slice(0, recipe.config.length - 4);
	if (recipe.family == RuntimeFamily.Wasm) {
		return [
			{ path: recipe.config, text: base + WASM_CPU + stackSize(PROGRAM_STACK) },
			{ path: stem + ".cxx.cfg", text: WASI_EXCEPTIONS + "\n-stdlib=libc++\n$-lunwind\n" },
		];
	}
	const kernelHeaders = "-idirafter <CFGDIR>/include/libc/" + kernelHeaderArch(recipe.arch).directory +
		"\n-idirafter <CFGDIR>/include/libc/" + KERNEL_SHARED_HEADERS + "\n";
	const linux = base + "--rtlib=compiler-rt\n--ld-path=<CFGDIR>/../bin/ld.lld\n" + kernelHeaders + BIND_NOW;
	const cxx = "-nostdinc++\n-isystem <CFGDIR>/" + directory + "/usr/include/" + recipe.runtimeTriple +
		"/c++/v1\n-isystem <CFGDIR>/include/c++/v1\n-stdlib=libc++\n--unwindlib=libunwind\n";
	return [
		{ path: recipe.config, text: linux + "-static\n-fno-PIE\n" + stackSize(PROGRAM_STACK) },
		{ path: stem + ".so.cfg", text: linux + "-shared\n" },
		{ path: stem + ".cxx.cfg", text: cxx },
		{ path: stem + ".so.cxx.cfg", text: cxx },
	];
}

function tool(engine: string, name: string): string {
	return join(engine, "bin/" + name + (platform == "windows" ? ".exe" : ""));
}

function crossCmake(
	cmake: string, ninja: string, engine: string, source: string, build: string,
	flags: string,
): string[] {
	return [
		"-G", "Ninja", "-DCMAKE_MAKE_PROGRAM=" + ninja, "-S", source, "-B", build,
		"-DCMAKE_BUILD_TYPE=Release",
		"-DCMAKE_C_COMPILER=" + tool(engine, "clang"),
		"-DCMAKE_CXX_COMPILER=" + tool(engine, "clang++"),
		"-DCMAKE_AR=" + tool(engine, "llvm-ar"),
		"-DCMAKE_RANLIB=" + tool(engine, "llvm-ranlib"),
		"-DCMAKE_NM=" + tool(engine, "llvm-nm"),
		"-DCMAKE_C_COMPILER_WORKS=ON", "-DCMAKE_CXX_COMPILER_WORKS=ON",
		"-DCMAKE_C_FLAGS=" + flags, "-DCMAKE_CXX_FLAGS=" + flags, "-DCMAKE_ASM_FLAGS=" + flags,
	];
}

const WASI_SYSTEM: string[] = [
	"-DCMAKE_SYSTEM_NAME=WASI", "-DCMAKE_SYSTEM_VERSION=1", "-DCMAKE_SYSTEM_PROCESSOR=wasm32",
	"-DCMAKE_C_LINKER_DEPFILE_SUPPORTED=OFF", "-DCMAKE_CXX_LINKER_DEPFILE_SUPPORTED=OFF",
];

// compiler-rt leaves out the __atomic_* calls clang emits for an atomic wider than the CPU's; zig's compiler-rt
// carries them on every target, so ours does too.
export const ATOMIC_BUILTINS = "-DCOMPILER_RT_EXCLUDE_ATOMIC_BUILTIN=OFF";

// A static C++ runtime keeps its symbols out of the dynamic symbol table, so a shared library linked with it exports
// only its own API, as under zig, whose libc++, libc++abi and libunwind are built with hidden visibility.
export const HERMETIC_CXX: string[] = [
	"-DLIBCXX_HERMETIC_STATIC_LIBRARY=ON", "-DLIBCXXABI_HERMETIC_STATIC_LIBRARY=ON",
];
export const HIDDEN_UNWINDER = "-DLIBUNWIND_HIDE_SYMBOLS=ON";

export function compilerFlags(work: string): string {
	return "--no-default-config -ffile-prefix-map=" + work + "=.";
}

export function wasmBuiltinsCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, sysroot: string,
): EngineCommand {
	const bare = recipe.libc == null;
	const flags = compilerFlags(work) + (bare ? " -ffreestanding" : "");
	const args = crossCmake(cmake, ninja, engine,
		join(llvm, bare ? "runtimes" : "compiler-rt"),
		join(work, "builtins"), flags);
	if (bare) {
		for (const arg of [
			"-DCMAKE_SYSTEM_NAME=Generic", "-DCMAKE_SYSTEM_PROCESSOR=wasm32",
			"-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
			"-DLLVM_ENABLE_RUNTIMES=compiler-rt",
			"-DCMAKE_ASM_COMPILER=" + tool(engine, "clang"),
			"-DCMAKE_CXX_COMPILER_TARGET=" + recipe.clangTarget,
			"-DCMAKE_ASM_COMPILER_TARGET=" + recipe.clangTarget,
		]) { args.push(arg); }
	} else {
		for (const name of WASI_SYSTEM) { args.push(name); }
		args.push("-DCMAKE_SYSROOT=" + sysroot);
	}
	for (const name of [
		"SANITIZERS", "XRAY", "LIBFUZZER", "PROFILE", "CTX_PROFILE", "MEMPROF", "ORC", "GWP_ASAN",
	]) {
		args.push("-DCOMPILER_RT_BUILD_" + name + "=OFF");
	}
	return {
		file: cmake,
		args: [
			...args,
			"-DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON", "-DCOMPILER_RT_BAREMETAL_BUILD=ON", ATOMIC_BUILTINS,
			"-DCOMPILER_RT_INCLUDE_TESTS=OFF", "-DCOMPILER_RT_HAS_FPIC_FLAG=OFF",
			"-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON",
			"-DCMAKE_C_COMPILER_TARGET=" + recipe.clangTarget,
			"-DCMAKE_INSTALL_PREFIX=" + join(work, "builtins-install"),
		],
	};
}

export function wasiLibcCommand(
	cmake: string, ninja: string, engine: string, libc: string, work: string,
	recipe: TargetRecipe, sysroot: string, builtins: string,
): EngineCommand {
	const args = crossCmake(cmake, ninja, engine, libc, join(work, "libc"), compilerFlags(work));
	for (const name of WASI_SYSTEM) { args.push(name); }
	return {
		file: cmake,
		args: [
			...args,
			"-DTARGET_TRIPLE=" + recipe.clangTarget, "-DBUILD_SHARED=OFF", "-DBUILD_TESTS=OFF",
			"-DUSE_WASM_COMPONENT_LD=OFF", "-DBUILTINS_LIB=" + builtins,
			"-DCMAKE_INSTALL_PREFIX=" + sysroot, "-DCMAKE_SYSROOT=" + sysroot,
		],
	};
}

function wasiCxxCommand(
	request: TargetRuntimeRequest, recipe: TargetRecipe, engine: string,
	llvm: string, sdk: string, work: string, sysroot: string,
): EngineCommand {
	const target = recipe.clangTarget;
	const flags = compilerFlags(work) + " " + WASM_CPU.trim() + " " + WASI_EXCEPTIONS;
	return { file: request.cmake, args: [
		...crossCmake(request.cmake, request.ninja, engine, join(llvm, "runtimes"), join(work, "cxx"), flags),
		...WASI_SYSTEM,
		"-DCMAKE_MODULE_PATH=" + join(sdk, "cmake"), "-DUNIX=ON",
		"-DCMAKE_SYSROOT=" + sysroot, "-DCMAKE_INSTALL_PREFIX=" + sysroot,
		"-DCMAKE_C_COMPILER_TARGET=" + target, "-DCMAKE_CXX_COMPILER_TARGET=" + target,
		"-DCMAKE_ASM_COMPILER=" + tool(engine, "clang"), "-DCMAKE_ASM_COMPILER_TARGET=" + target,
		"-DLLVM_ENABLE_RUNTIMES=libunwind;libcxxabi;libcxx",
		"-DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=OFF", "-DLLVM_INCLUDE_TESTS=OFF",
		"-DLIBCXX_ABI_VERSION=2", "-DLIBCXX_ENABLE_EXCEPTIONS=ON",
		"-DLIBCXX_ENABLE_SHARED=OFF", "-DLIBCXX_ENABLE_ABI_LINKER_SCRIPT=OFF",
		"-DLIBCXX_CXX_ABI=libcxxabi", "-DLIBCXX_HAS_PTHREAD_API=ON",
		"-DLIBCXXABI_ENABLE_SHARED=OFF", "-DLIBCXXABI_ENABLE_EXCEPTIONS=ON",
		"-DLIBCXXABI_USE_LLVM_UNWINDER=ON", "-DLIBCXXABI_HAS_PTHREAD_API=ON",
		"-DLIBCXXABI_SILENT_TERMINATE=ON", "-DLIBUNWIND_ENABLE_SHARED=OFF",
		"-DLIBUNWIND_USE_COMPILER_RT=ON", "-DLIBCXX_LIBDIR_SUFFIX=/" + target,
		"-DLIBCXXABI_LIBDIR_SUFFIX=/" + target, "-DLIBUNWIND_LIBDIR_SUFFIX=/" + target,
	] };
}

function ninjaInstall(ninja: string, build: string, jobs: int32): EngineCommand {
	return { file: ninja, args: ["-C", build, "-j" + String(jobs), "install"] };
}

function extractPinned(pinned: PinnedSource, sources: string, work: string): Result<string, string> {
	const tarball = try existingFile("the " + pinned.name + " source", join(sources, pinned.file));
	try verifyPinned(pinned, tarball);
	const extracted = join(work, "src");
	try extractTarball(tarball, extracted);
	const root = join(extracted, pinned.root);
	if (!isDir(root)) { return Result.err(tarball + " did not extract to " + root); }
	return Result.ok(root);
}

export const EMPTY_ARCHIVE = "!<arch>\n";

function writeEmptyArchivesAlike(engine: string, directory: string): Result<void, string> {
	const names = readDirNames(directory);
	if (!names.ok) { return Result.err(names.error.message); }
	for (const name of names.value) {
		const path = join(directory, name);
		if (!name.endsWith(".a") || !isFile(path)) { continue; }
		const listed = try captureToolUtf8(tool(engine, "llvm-ar"), ["t", path]);
		if (listed.returnCode != 0) {
			return Result.err("llvm-ar cannot list " + path + ": " + listed.errorOutput);
		}
		if (listed.output.trim() == "") { try writeEngineText(path, EMPTY_ARCHIVE); }
	}
	return Result.ok(null);
}

function writeHeadersWithUnixNewlines(include: string): Result<void, string> {
	for (const header of try listEngineFiles(include)) {
		const text = try readUtf8File(join(include, header));
		if (text.indexOf("\r\n") >= 0) {
			try writeEngineText(join(include, header), text.replaceAll("\r\n", "\n"));
		}
	}
	return Result.ok(null);
}

function buildWasm(
	request: TargetRuntimeRequest, recipe: TargetRecipe, engine: string, llvm: string,
	libc: string, work: string, stage: string, receipt: TargetRuntimeReceipt,
): Result<void, string> {
	const sysroot = recipe.sysroot == "" ? "" : join(stage, recipe.sysroot);
	if (sysroot != "") try engineIo(ensureDir(sysroot));
	const builtins = join(work, "builtins-install/lib/" + recipe.runtimeTriple +
		"/libclang_rt.builtins.a");
	const steps: EngineCommand[] = [
		wasmBuiltinsCommand(request.cmake, request.ninja, engine, llvm, work, recipe, sysroot),
		ninjaInstall(request.ninja, join(work, "builtins"), request.jobs),
	];
	if (recipe.libc != null) {
		steps.push(wasiLibcCommand(request.cmake, request.ninja, engine, libc,
			work, recipe, sysroot, builtins));
		steps.push(ninjaInstall(request.ninja, join(work, "libc"), request.jobs));
		const sdk = try extractPinned(WASI_SDK, request.sources, work);
		steps.push({ file: try hostTool("git"), args: [
			"-C", llvm, "--git-dir=" + join(llvm, ".git"), "--work-tree=" + llvm, "apply",
			join(sdk, "src/llvm-pr-168449.patch"),
			join(sdk, "src/llvm-pr-186054.patch"),
			join(sdk, "src/llvm-undo-part-of-194317.patch"),
		] });
		steps.push(wasiCxxCommand(request, recipe, engine, llvm, sdk, work, sysroot));
		steps.push(ninjaInstall(request.ninja, join(work, "cxx"), request.jobs));
		receipt.sources.push({ name: WASI_SDK.name, version: WASI_SDK.version,
			file: WASI_SDK.file, url: WASI_SDK.url, sha256: WASI_SDK.sha256 });
		try addNotices(stage, sdk, WASI_SDK.name, WASI_SDK.licenses, recipe.target, receipt);
		for (const component of CXX_COMPONENTS) {
			try addNotices(stage, join(llvm, component), component, ["LICENSE.TXT"], recipe.target, receipt);
		}
	}
	for (const step of steps) {
		try runCommand(step);
		receipt.commands.push([step.file, ...step.args]);
	}
	if (!isFile(builtins)) { return Result.err("the compiler-rt build installed no " + builtins); }
	if (recipe.libc != null) {
		try writeEmptyArchivesAlike(engine, join(sysroot, "lib/" + recipe.clangTarget));
		try writeHeadersWithUnixNewlines(join(sysroot, "include"));
	}
	return copyEngineFile(builtins, join(stage,
		wasmBuiltinsPath(recipe, receipt.engineVersion.split(".")[0])));
}

const LINUX_RUNTIME_OFF: string[] = [
	"LIBFUZZER", "PROFILE", "MEMPROF", "XRAY", "ORC", "GWP_ASAN", "CTX_PROFILE",
];
const MUSL_SANITIZERS: string[] = ["ubsan_standalone", "ubsan_standalone_cxx"];
// Each has a lower-case twin in its directory; a host whose file system folds case keeps one file of the two.
const CASE_TWIN_LINUX_HEADERS: string[] = [
	"linux/netfilter/xt_CONNMARK.h", "linux/netfilter/xt_DSCP.h", "linux/netfilter/xt_MARK.h",
	"linux/netfilter/xt_RATEEST.h", "linux/netfilter/xt_TCPMSS.h",
	"linux/netfilter_ipv4/ipt_ECN.h", "linux/netfilter_ipv4/ipt_TTL.h",
	"linux/netfilter_ipv6/ip6t_HL.h",
];
const CXX_COMPONENTS: string[] = ["libunwind", "libcxxabi", "libcxx"];
export const KERNEL_SHARED_HEADERS = "any-linux-any";

export struct KernelHeaderArch {
	arch: string;
	make: string;
	directory: string;
}

const KERNEL_HEADER_ARCHES: KernelHeaderArch[] = [
	{ arch: "x86_64", make: "x86", directory: "x86-linux-any" },
	{ arch: "aarch64", make: "arm64", directory: "aarch64-linux-any" },
];

export function kernelHeaderArch(arch: string): KernelHeaderArch {
	for (const entry of KERNEL_HEADER_ARCHES) { if (entry.arch == arch) { return entry; } }
	return { arch, make: "", directory: "" };
}

// Every Linux overlay installs the kernel headers of both CPUs and ships a file the two hold alike once, in
// any-linux-any, and the rest under its own CPU's directory; so the glibc and musl overlays of both CPUs
// write the same bytes there and a bundle carries one set. Returns this CPU's whole install, for its build.
export function installKernelHeaders(
	make: string, linux: string, work: string, arch: string, libcHeaders: string,
	run: (step: EngineCommand) => Result<void, string>,
): Result<string, string> {
	const mine = kernelHeaderArch(arch);
	if (mine.make == "") { return Result.err("no Linux kernel headers for " + arch); }
	const installs = new Map<string, string>();
	for (const entry of KERNEL_HEADER_ARCHES) {
		const install = join(work, "kernel-" + entry.make);
		if (!isDir(install)) {
			try run({ file: make, args: [
				"-s", "-C", linux, "O=" + join(work, "kernel-build-" + entry.make), "ARCH=" + entry.make,
				"INSTALL_HDR_PATH=" + install, "headers_install",
			] });
			for (const header of CASE_TWIN_LINUX_HEADERS) {
				try engineIo(remove(join(install, "include/" + header)));
			}
		}
		installs.set(entry.make, join(install, "include"));
	}
	const own = installs.get(mine.make)!;
	const others: string[] = [];
	for (const entry of KERNEL_HEADER_ARCHES) {
		if (entry.make != mine.make) { others.push(installs.get(entry.make)!); }
	}
	for (const file of try listEngineFiles(own)) {
		let shared = true;
		const digest = try sha256File(join(own, file));
		for (const other of others) {
			if (!isFile(join(other, file)) || (try sha256File(join(other, file))) != digest) { shared = false; }
		}
		const directory = shared ? KERNEL_SHARED_HEADERS : mine.directory;
		try copyEngineFile(join(own, file), join(libcHeaders, directory + "/" + file));
	}
	return Result.ok(own);
}

// The kernel headers a musl build read from its sysroot leave it, because the bundle ships them once.
export function removeKernelHeaders(kernel: string, include: string): Result<void, string> {
	const directories: string[] = [];
	for (const file of try listEngineFiles(kernel)) {
		try engineIo(remove(join(include, file)));
		let directory = dirname(file);
		while (directory != "." && directory != "" && !directories.includes(directory)) {
			directories.push(directory);
			directory = dirname(directory);
		}
	}
	directories.sort((a: string, b: string): number => b.length - a.length);
	for (const directory of directories) {
		const names = readDirNames(join(include, directory));
		if (names.ok && names.value.length == 0) { try engineIo(rmdir(join(include, directory))); }
	}
	return Result.ok(null);
}

function linuxCmake(
	cmake: string, ninja: string, engine: string, llvm: string, build: string,
	recipe: TargetRecipe, sysroot: string, flags: string, cxxFlags: string,
): string[] {
	const args = crossCmake(cmake, ninja, engine, join(llvm, "runtimes"), build, flags);
	return [
		...args,
		"-DCMAKE_CXX_FLAGS=" + cxxFlags,
		"-DCMAKE_SYSTEM_NAME=Linux", "-DCMAKE_SYSTEM_PROCESSOR=" + recipe.arch,
		"-DCMAKE_SYSROOT=" + sysroot,
		"-DCMAKE_ASM_COMPILER=" + tool(engine, "clang"), "-DCMAKE_ASM_COMPILER_WORKS=ON",
		"-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
		"-DCMAKE_C_COMPILER_TARGET=" + recipe.clangTarget,
		"-DCMAKE_CXX_COMPILER_TARGET=" + recipe.clangTarget,
		"-DCMAKE_ASM_COMPILER_TARGET=" + recipe.clangTarget,
		"-DLLVM_DEFAULT_TARGET_TRIPLE=" + recipe.clangTarget,
		"-DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=ON", "-DLLVM_INCLUDE_TESTS=OFF",
	];
}

export function linuxBuiltinsCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, sysroot: string,
): EngineCommand {
	const flags = compilerFlags(work);
	const args = linuxCmake(cmake, ninja, engine, llvm, join(work, "builtins"), recipe, sysroot,
		flags, flags);
	for (const name of LINUX_RUNTIME_OFF) { args.push("-DCOMPILER_RT_BUILD_" + name + "=OFF"); }
	return {
		file: cmake,
		args: [
			...args,
			"-DLLVM_ENABLE_RUNTIMES=compiler-rt", "-DLLVM_RUNTIME_TARGETS=",
			"-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON", "-DCOMPILER_RT_INCLUDE_TESTS=OFF",
			"-DCOMPILER_RT_BUILD_SANITIZERS=OFF", "-DCOMPILER_RT_BUILD_CRT=ON", ATOMIC_BUILTINS,
		],
	};
}

export function muslCxxCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, sysroot: string,
): EngineCommand {
	const flags = compilerFlags(work) + " --rtlib=compiler-rt";
	return {
		file: cmake,
		args: [
			...linuxCmake(cmake, ninja, engine, llvm, join(work, "cxx"), recipe, sysroot, flags, flags),
			"-DCMAKE_INSTALL_PREFIX=" + join(work, "cxx-install"),
			"-DCMAKE_POSITION_INDEPENDENT_CODE=ON",
			"-DLLVM_ENABLE_RUNTIMES=libunwind;libcxxabi;libcxx",
			"-DLIBUNWIND_USE_COMPILER_RT=ON", "-DLIBUNWIND_ENABLE_SHARED=OFF",
			"-DLIBUNWIND_ENABLE_STATIC=ON",
			"-DLIBCXXABI_USE_COMPILER_RT=ON", "-DLIBCXXABI_USE_LLVM_UNWINDER=ON",
			"-DLIBCXXABI_ENABLE_SHARED=OFF", "-DLIBCXXABI_HAS_CXA_THREAD_ATEXIT_IMPL=OFF",
			"-DLIBCXX_USE_COMPILER_RT=ON", "-DLIBCXX_ENABLE_SHARED=OFF", "-DLIBCXX_ENABLE_STATIC=ON",
			"-DLIBCXX_ENABLE_STATIC_ABI_LIBRARY=ON", "-DLIBCXX_CXX_ABI=libcxxabi",
			"-DLIBCXX_HAS_MUSL_LIBC=ON", "-DLIBCXX_INCLUDE_TESTS=OFF",
			"-DLIBCXX_INCLUDE_BENCHMARKS=OFF", ...HERMETIC_CXX, HIDDEN_UNWINDER,
		],
	};
}

export function muslSanitizerCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, sysroot: string,
): EngineCommand {
	const flags = compilerFlags(work) + " --rtlib=compiler-rt";
	const headers = join(work, "cxx-install/include");
	const cxxFlags = flags + " -isystem " + join(headers, recipe.runtimeTriple + "/c++/v1") +
		" -isystem " + join(headers, "c++/v1");
	const args = linuxCmake(cmake, ninja, engine, llvm, join(work, "sanitizers"), recipe, sysroot,
		flags, cxxFlags);
	for (const name of ["BUILTINS", "CRT", ...LINUX_RUNTIME_OFF]) {
		args.push("-DCOMPILER_RT_BUILD_" + name + "=OFF");
	}
	return {
		file: cmake,
		args: [
			...args,
			"-DLLVM_ENABLE_RUNTIMES=compiler-rt", "-DLLVM_RUNTIME_TARGETS=",
			"-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON", "-DCOMPILER_RT_INCLUDE_TESTS=OFF",
			"-DCOMPILER_RT_SANITIZERS_TO_BUILD=ubsan_minimal",
		],
	};
}

export function shellWord(text: string): Result<string, string> {
	if (text.indexOf("'") >= 0 || text.indexOf(" ") >= 0 || text.indexOf("\n") >= 0) {
		return Result.err("the musl build passes this path through sh and make, which split it: " + text);
	}
	return Result.ok("'" + text + "'");
}

export function muslConfigureCommand(
	engine: string, musl: string, work: string, recipe: TargetRecipe, sysroot: string,
	builtins: string,
): Result<EngineCommand, string> {
	for (const path of [engine, musl, work, sysroot]) { try shellWord(path); }
	const cc = tool(engine, "clang") + " " + compilerFlags(work) + " --target=" +
		recipe.clangTarget + " --sysroot=" + sysroot + " --rtlib=compiler-rt --ld-path=" +
		tool(engine, "ld.lld");
	let script = "cd " + (try shellWord(join(work, "musl"))) + " && CC='" + cc + "' AR=" +
		(try shellWord(tool(engine, "llvm-ar"))) + " RANLIB=" +
		(try shellWord(tool(engine, "llvm-ranlib")));
	if (builtins != "") { script += " LIBCC=" + (try shellWord(builtins)); }
	script += " " + (try shellWord(join(musl, "configure"))) +
		" --prefix=/usr --syslibdir=/lib --target=" + recipe.clangTarget;
	return Result.ok({ file: "sh", args: ["-c", script] });
}

function ninjaBuild(ninja: string, build: string, jobs: int32, targets: string[]): EngineCommand {
	return { file: ninja, args: ["-C", build, "-j" + String(jobs), ...targets] };
}

function copyNamed(from: string, to: string, names: string[]): Result<void, string> {
	for (const name of names) {
		if (!isFile(join(from, name))) { return Result.err("the build made no " + join(from, name)); }
		try copyEngineFile(join(from, name), join(to, name));
	}
	return Result.ok(null);
}

function buildMusl(
	request: TargetRuntimeRequest, recipe: TargetRecipe, engine: string, llvm: string,
	musl: string, linux: string, work: string, stage: string, receipt: TargetRuntimeReceipt,
): Result<void, string> {
	if (platform == "windows") {
		return Result.err(recipe.target + " is built on a POSIX host: musl and the Linux headers " +
			"build with make and sh; its overlay then goes into every host's bundle");
	}
	const make = try hostTool("make");
	const sysroot = join(stage, recipe.sysroot);
	const muslBuild = join(work, "musl");
	const resource = "lib/clang/" + receipt.engineVersion.split(".")[0] + "/lib/" + recipe.runtimeTriple;
	const builtRuntime = join(work, "builtins/compiler-rt/lib/" + recipe.runtimeTriple);
	const builtins = join(builtRuntime, "libclang_rt.builtins.a");
	const jobs = "-j" + String(request.jobs);
	try engineIo(ensureDir(sysroot));
	try engineIo(ensureDir(muslBuild));
	const arch = recipe.arch == "x86_64" ? "x86" : "arm64";
	const run = (step: EngineCommand): Result<void, string> => {
		try runCommand(step);
		receipt.commands.push([step.file, ...step.args]);
		return Result.ok(null);
	};
	const kernel = try installKernelHeaders(make, linux, work, recipe.arch, join(stage, "runtime/include/libc"), run);
	try engineIo(ensureDir(join(sysroot, "usr/include")));
	try copyBundleTree(kernel, join(sysroot, "usr/include"), "", []);
	try run(try muslConfigureCommand(engine, musl, work, recipe, sysroot, ""));
	try run({ file: make, args: ["-s", "-C", muslBuild, "install-headers", "DESTDIR=" + sysroot] });
	try run(linuxBuiltinsCommand(request.cmake, request.ninja, engine, llvm, work, recipe, sysroot));
	try run(ninjaBuild(request.ninja, join(work, "builtins"), request.jobs, []));
	try run(try muslConfigureCommand(engine, musl, work, recipe, sysroot, builtins));
	try run({ file: make, args: ["-s", "-C", muslBuild, jobs] });
	try run({ file: make, args: ["-s", "-C", muslBuild, "install", "DESTDIR=" + sysroot] });
	try engineIo(removeAll(join(sysroot, "lib")));
	try run(muslCxxCommand(request.cmake, request.ninja, engine, llvm, work, recipe, sysroot));
	try run(ninjaBuild(request.ninja, join(work, "cxx"), request.jobs, ["install"]));
	try run(muslSanitizerCommand(request.cmake, request.ninja, engine, llvm, work, recipe, sysroot));
	const sanitizerTargets: string[] = [];
	const sanitizerFiles: string[] = [];
	for (const name of MUSL_SANITIZERS) {
		sanitizerTargets.push("clang_rt." + name + "-" + recipe.arch);
		sanitizerTargets.push("clang_rt." + name + "-" + recipe.arch + "-symbols");
		sanitizerFiles.push("libclang_rt." + name + ".a");
		sanitizerFiles.push("libclang_rt." + name + ".a.syms");
	}
	try run(ninjaBuild(request.ninja, join(work, "sanitizers"), request.jobs, sanitizerTargets));
	try copyNamed(builtRuntime, join(stage, resource),
		["libclang_rt.builtins.a", "clang_rt.crtbegin.o", "clang_rt.crtend.o"]);
	try copyNamed(join(work, "sanitizers/compiler-rt/lib/" + recipe.runtimeTriple),
		join(stage, resource), sanitizerFiles);
	const installed = join(work, "cxx-install");
	try copyNamed(join(installed, "lib/" + recipe.runtimeTriple),
		join(stage, "lib/" + recipe.runtimeTriple), ["libc++.a", "libc++abi.a", "libunwind.a"]);
	try removeKernelHeaders(kernel, join(sysroot, "usr/include"));
	try installSharedCxxHeaders(join(installed, "include/c++/v1"), stage);
	return installCxxSiteConfig(join(installed, "include/" + recipe.runtimeTriple + "/c++/v1"),
		join(sysroot, "usr/include/" + recipe.runtimeTriple + "/c++/v1"));
}

// Off a Mac the engine's default target is not macOS, and compiler-rt's configure checks pass only -arch:
// without a macOS triple they fail there and the build drops the sources they guard.
function darwinCmake(
	cmake: string, ninja: string, engine: string, llvm: string, work: string, build: string,
	arch: string,
): string[] {
	const triple = arch + "-apple-macos" + MINIMUM_MACOS_VERSION;
	return [
		...crossCmake(cmake, ninja, engine, join(llvm, "runtimes"), join(work, build),
			compilerFlags(work)),
		"-DCMAKE_C_COMPILER_TARGET=" + triple, "-DCMAKE_CXX_COMPILER_TARGET=" + triple,
		"-DCMAKE_ASM_COMPILER_TARGET=" + triple,
		"-DCMAKE_ASM_COMPILER=" + tool(engine, "clang"), "-DCMAKE_ASM_COMPILER_WORKS=ON",
		"-DCMAKE_LINKER=" + tool(engine, "ld64.lld"),
		"-DCMAKE_INSTALL_NAME_TOOL=" + tool(engine, "llvm-install-name-tool"),
	];
}

export function darwinBuiltinsCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string, sysroot: string,
): EngineCommand {
	return {
		file: cmake,
		args: [
			...darwinCmake(cmake, ninja, engine, llvm, work, "builtins", DARWIN_SLICES[1].arch),
			...darwinBuiltinsArguments(sysroot, ZIG_DARWIN_SDK_VERSION, compilerFlags(work)),
		],
	};
}

function darwinUbsanBuild(slice: DarwinSlice): string {
	return "sanitizers-" + slice.arch;
}

export function darwinUbsanMinimalCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string, sysroot: string,
	slice: DarwinSlice,
): EngineCommand {
	return {
		file: cmake,
		args: [
			...darwinCmake(cmake, ninja, engine, llvm, work, darwinUbsanBuild(slice), slice.arch),
			...darwinUbsanMinimalArguments(sysroot, ZIG_DARWIN_SDK_VERSION, slice),
		],
	};
}

function darwinCxxInstall(slice: DarwinSlice): string {
	return "cxx-install-" + slice.arch;
}

export function darwinCxxCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string, sysroot: string,
	slice: DarwinSlice,
): EngineCommand {
	return {
		file: cmake,
		args: [
			...darwinCmake(cmake, ninja, engine, llvm, work, "cxx-" + slice.arch, slice.arch),
			"-DCMAKE_SYSTEM_NAME=Darwin", "-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
			"-DCMAKE_OSX_SYSROOT=" + sysroot, "-DCMAKE_OSX_ARCHITECTURES=" + slice.arch,
			"-DCMAKE_OSX_DEPLOYMENT_TARGET=" + MINIMUM_MACOS_VERSION,
			"-DCMAKE_INSTALL_PREFIX=" + join(work, darwinCxxInstall(slice)),
			"-DLLVM_ENABLE_RUNTIMES=libcxxabi;libcxx", "-DLLVM_INCLUDE_TESTS=OFF",
			"-DLIBCXXABI_ENABLE_SHARED=OFF", "-DLIBCXXABI_USE_LLVM_UNWINDER=OFF",
			"-DLIBCXX_ENABLE_SHARED=OFF", "-DLIBCXX_ENABLE_STATIC=ON", "-DLIBCXX_CXX_ABI=libcxxabi",
			"-DLIBCXX_INCLUDE_TESTS=OFF", "-DLIBCXX_INCLUDE_BENCHMARKS=OFF", ...HERMETIC_CXX,
		],
	};
}

function writeUniversal(paths: string[], output: string): Result<void, string> {
	const archives: Buffer[] = [];
	for (const path of paths) {
		const bytes = readFileBytes(path);
		if (!bytes.ok) { return Result.err("the runtime build made no " + path); }
		archives.push(bytes.value);
	}
	const universal = try universalArchive(DARWIN_SLICES, archives);
	try engineIo(ensureDir(dirname(output)));
	return engineIo(writeFileBytes(output, universal));
}

function buildDarwin(
	request: TargetRuntimeRequest, recipe: TargetRecipe, engine: string, llvm: string,
	zig: string, work: string, stage: string, receipt: TargetRuntimeReceipt,
): Result<void, string> {
	const sysroot = join(stage, recipe.sysroot);
	const include = join(sysroot, "usr/include");
	try engineIo(ensureDir(include));
	try copyBundleTree(join(zig, DARWIN_HEADERS), include, "", []);
	const versions = try readUtf8File(join(include, "AvailabilityVersions.h"));
	if (!declaresSdkVersion(versions, ZIG_DARWIN_SDK_VERSION)) {
		return Result.err("the pinned macOS headers do not declare SDK " + ZIG_DARWIN_SDK_VERSION);
	}
	try copyEngineFile(join(zig, DARWIN_LIBSYSTEM), join(sysroot, "usr/lib/libSystem.tbd"));
	const run = (step: EngineCommand): Result<void, string> => {
		try runCommand(step);
		receipt.commands.push([step.file, ...step.args]);
		return Result.ok(null);
	};
	const builtinTargets: string[] = [];
	const builtins: string[] = [];
	const sanitizers: string[] = [];
	for (const slice of DARWIN_SLICES) {
		builtinTargets.push(darwinBuiltinsTarget(slice));
		builtins.push(join(work, "builtins/compiler-rt/lib/builtins/lib" +
			darwinBuiltinsTarget(slice) + ".a"));
		sanitizers.push(join(work, darwinUbsanBuild(slice) + "/compiler-rt/lib/darwin/" +
			DARWIN_UBSAN_MINIMAL_NAME));
	}
	try run(darwinBuiltinsCommand(request.cmake, request.ninja, engine, llvm, work, sysroot));
	try run(ninjaBuild(request.ninja, join(work, "builtins"), request.jobs, builtinTargets));
	for (const slice of DARWIN_SLICES) {
		try run(darwinUbsanMinimalCommand(request.cmake, request.ninja, engine, llvm, work,
			sysroot, slice));
		try run(ninjaBuild(request.ninja, join(work, darwinUbsanBuild(slice)), request.jobs,
			[DARWIN_UBSAN_MINIMAL_TARGET]));
	}
	// compiler-rt gives its Apple sanitizer runtimes full debug info, which names the staged sysroot.
	for (const archive of sanitizers) {
		try run({ file: tool(engine, "llvm-strip"), args: ["--strip-debug", archive] });
	}
	const major = receipt.engineVersion.split(".")[0];
	try writeUniversal(builtins, join(stage, darwinBuiltinsPath(major)));
	try writeUniversal(sanitizers, join(stage, darwinUbsanMinimalPath(major)));
	for (const slice of DARWIN_SLICES) {
		try run(darwinCxxCommand(request.cmake, request.ninja, engine, llvm, work, sysroot, slice));
		try run(ninjaBuild(request.ninja, join(work, "cxx-" + slice.arch), request.jobs, ["install"]));
	}
	const cxx = join(stage, DARWIN_CXX);
	for (const archive of DARWIN_CXX_ARCHIVES) {
		const slices: string[] = [];
		for (const slice of DARWIN_SLICES) {
			slices.push(join(work, darwinCxxInstall(slice) + "/lib/" + archive));
		}
		try writeUniversal(slices, join(cxx, archive));
	}
	const installed = join(work, darwinCxxInstall(DARWIN_SLICES[0]) + "/include/c++/v1");
	try installSharedCxxHeaders(installed, stage);
	return installCxxSiteConfig(installed, join(cxx, "include/c++/v1"));
}

export function glibcHeaderFlags(engine: string, major: string, headers: string, target: GlibcTarget): string {
	let flags = "-nostdinc -isystem " + join(engine, "lib/clang/" + major + "/include");
	for (const name of glibcHeaderDirectories(target)) {
		flags += " -isystem " + join(headers, name);
	}
	return flags + " -D__GLIBC_MINOR__=" + String(GLIBC_VERSION.minor);
}

export function glibcBuiltinsCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, headerFlags: string,
): EngineCommand {
	const flags = compilerFlags(work) + " " + headerFlags;
	const args = linuxCmake(cmake, ninja, engine, llvm, join(work, "builtins"), recipe, "", flags, flags);
	for (const name of LINUX_RUNTIME_OFF) { args.push("-DCOMPILER_RT_BUILD_" + name + "=OFF"); }
	return {
		file: cmake,
		args: [
			...args,
			"-DLLVM_ENABLE_RUNTIMES=compiler-rt", "-DLLVM_RUNTIME_TARGETS=",
			"-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON", "-DCOMPILER_RT_INCLUDE_TESTS=OFF",
			"-DCOMPILER_RT_BUILD_SANITIZERS=OFF", "-DCOMPILER_RT_BUILD_CRT=OFF", ATOMIC_BUILTINS,
		],
	};
}

export function glibcCxxCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, headerFlags: string,
): EngineCommand {
	const flags = compilerFlags(work) + " " + headerFlags;
	return {
		file: cmake,
		args: [
			...linuxCmake(cmake, ninja, engine, llvm, join(work, "cxx"), recipe, "", flags, flags),
			"-DCMAKE_INSTALL_PREFIX=" + join(work, "cxx-install"),
			"-DCMAKE_POSITION_INDEPENDENT_CODE=ON",
			"-DLLVM_ENABLE_RUNTIMES=libunwind;libcxxabi;libcxx",
			"-DLIBUNWIND_USE_COMPILER_RT=ON", "-DLIBUNWIND_ENABLE_SHARED=OFF",
			"-DLIBUNWIND_ENABLE_STATIC=ON",
			"-DLIBCXXABI_USE_COMPILER_RT=ON", "-DLIBCXXABI_USE_LLVM_UNWINDER=ON",
			"-DLIBCXXABI_ENABLE_SHARED=OFF", "-DLIBCXXABI_HAS_CXA_THREAD_ATEXIT_IMPL=ON",
			"-DLIBCXX_USE_COMPILER_RT=ON", "-DLIBCXX_ENABLE_SHARED=OFF", "-DLIBCXX_ENABLE_STATIC=ON",
			"-DLIBCXX_CXX_ABI=libcxxabi", "-DLIBCXX_HAS_MUSL_LIBC=OFF",
			"-DLIBCXX_INCLUDE_TESTS=OFF", "-DLIBCXX_INCLUDE_BENCHMARKS=OFF", ...HERMETIC_CXX, HIDDEN_UNWINDER,
		],
	};
}

const GLIBC_CXX_ALIASES: string[][] = [["libgcc_eh.a", "libunwind.a"], ["libgcc_s.a", "libunwind.a"]];

// The directory clang reads sanitizer runtimes from when msc names the plain triple for a sanitized build.
export function glibcSanitizerTriple(arch: string): string {
	return arch + "-unknown-linux-gnu";
}

export const GLIBC_SANITIZERS: string[] = [
	"ubsan_minimal", "ubsan_standalone", "ubsan_standalone_cxx", "tsan", "tsan_cxx",
];

export function glibcSanitizerCommand(
	cmake: string, ninja: string, engine: string, llvm: string, work: string,
	recipe: TargetRecipe, headerFlags: string,
): EngineCommand {
	const flags = compilerFlags(work) + " " + headerFlags;
	const headers = join(work, "cxx-install/include");
	const cxxFlags = flags + " -isystem " + join(headers, recipe.runtimeTriple + "/c++/v1") +
		" -isystem " + join(headers, "c++/v1");
	const args = linuxCmake(cmake, ninja, engine, llvm, join(work, "sanitizers"), recipe, "",
		flags, cxxFlags);
	for (const name of ["BUILTINS", "CRT", ...LINUX_RUNTIME_OFF]) {
		args.push("-DCOMPILER_RT_BUILD_" + name + "=OFF");
	}
	return {
		file: cmake,
		args: [
			...args,
			"-DLLVM_ENABLE_RUNTIMES=compiler-rt", "-DLLVM_RUNTIME_TARGETS=",
			"-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON", "-DCOMPILER_RT_INCLUDE_TESTS=OFF",
			"-DCOMPILER_RT_SANITIZERS_TO_BUILD=ubsan_minimal;tsan",
		],
	};
}

export function glibcCxxConfigText(target: GlibcTarget): string {
	const directory = "<CFGDIR>/" + target.name + ".cxx";
	const lines = [
		"-isystem " + directory + "/include/" + target.clangTarget + "/c++/v1",
		"-isystem <CFGDIR>/include/c++/v1",
		"-Xlinker -L -Xlinker " + directory,
		"$-lc++", "$-lc++abi", "$-lunwind",
	];
	return lines.join("\n") + "\n";
}

function runAll(commands: GlibcCommand[], receipt: TargetRuntimeReceipt): Result<void, string> {
	for (const command of commands) {
		try runCommand({ file: command.file, args: command.args });
		receipt.commands.push([command.file, ...command.args]);
	}
	return Result.ok(null);
}

function buildGlibc(
	request: TargetRuntimeRequest, recipe: TargetRecipe, engine: string, llvm: string,
	zig: string, linux: string, work: string, stage: string, receipt: TargetRuntimeReceipt,
): Result<void, string> {
	const target = try glibcTarget(recipe.arch);
	if (!sourcesServe(GLIBC_VERSION)) {
		return Result.err("the start file and libc_nonshared sources serve glibc up to 2.32");
	}
	const major = receipt.engineVersion.split(".")[0];
	const headers = join(stage, "runtime/include/libc");
	for (const name of glibcLibcHeaderDirectories(target)) {
		try engineIo(ensureDir(join(headers, name)));
		try copyBundleTree(join(zig, GLIBC_HEADERS + "/" + name), join(headers, name), "", []);
	}
	try installKernelHeaders(try hostTool("make"), linux, work, recipe.arch, headers,
		(step: EngineCommand): Result<void, string> => {
			try runCommand(step);
			receipt.commands.push([step.file, ...step.args]);
			return Result.ok(null);
		});
	const directory = join(stage, recipe.sysroot);
	const objects = join(work, "glibc");
	try engineIo(ensureDir(directory));
	try engineIo(ensureDir(objects));
	const tools: GlibcTools = {
		clang: tool(engine, "clang"), archiver: tool(engine, "llvm-ar"),
		linker: tool(engine, "ld.lld"),
		resourceInclude: join(engine, "lib/clang/" + major + "/include"),
		libc: join(zig, "lib/libc"), prefixMap: "-ffile-prefix-map=" + work + "=.",
	};
	try runAll(startFileCommands(tools, target, objects, join(directory, "crt1.o")), receipt);
	try runAll(nonsharedCommands(tools, target, objects, join(directory, "libc_nonshared.a")),
		receipt);
	const abilists = readFileBytes(join(zig, GLIBC_SOURCES + "/abilists"));
	if (!abilists.ok) { return Result.err("the pinned tree has no glibc abilists"); }
	const abi = try parseAbilists(abilists.value);
	const selection = try selectStubs(abi, target.abilistsTarget, GLIBC_VERSION);
	const script = join(objects, "all.map");
	try writeEngineText(script, versionScript(abi, selection));
	for (let library: int32 = 0; library < GLIBC_LIBRARIES.length; library += 1) {
		const assembly = join(objects, GLIBC_LIBRARIES[library].name + ".s");
		try writeEngineText(assembly, stubAssembly(abi, library, selection));
		try runAll([stubLinkCommand(tools, target, library, assembly, script,
			join(directory, stubFileName(library)))], receipt);
		try writeEngineText(join(directory, "lib" + GLIBC_LIBRARIES[library].name + ".so"),
			"INPUT(" + stubFileName(library) + ")\n");
	}
	const headerFlags = glibcHeaderFlags(engine, major, headers, target);
	const run = (step: EngineCommand): Result<void, string> => {
		try runCommand(step);
		receipt.commands.push([step.file, ...step.args]);
		return Result.ok(null);
	};
	try run(glibcBuiltinsCommand(request.cmake, request.ninja, engine, llvm, work, recipe,
		headerFlags));
	try run(ninjaBuild(request.ninja, join(work, "builtins"), request.jobs, []));
	try copyNamed(join(work, "builtins/compiler-rt/lib/" + recipe.runtimeTriple), directory,
		[GLIBC_BUILTINS]);
	const names = readDirNames(directory);
	if (!names.ok) { return Result.err(names.error.message); }
	const shared: string[] = [];
	for (const name of names.value) {
		if (name != "crt1.o") { shared.push(name); }
	}
	try copyNamed(directory, directory + ".so", shared);
	try run(glibcCxxCommand(request.cmake, request.ninja, engine, llvm, work, recipe, headerFlags));
	try run(ninjaBuild(request.ninja, join(work, "cxx"), request.jobs, ["install"]));
	const installed = join(work, "cxx-install");
	const cxx = directory + ".cxx";
	try copyNamed(join(installed, "lib/" + recipe.runtimeTriple), cxx,
		["libc++.a", "libc++abi.a", "libunwind.a"]);
	for (const alias of GLIBC_CXX_ALIASES) {
		try copyEngineFile(join(cxx, alias[1]), join(cxx, alias[0]));
	}
	try installSharedCxxHeaders(join(installed, "include/c++/v1"), stage);
	try installCxxSiteConfig(join(installed, "include/" + recipe.runtimeTriple + "/c++/v1"),
		join(cxx, "include/" + recipe.runtimeTriple + "/c++/v1"));
	try run(glibcSanitizerCommand(request.cmake, request.ninja, engine, llvm, work, recipe,
		headerFlags));
	const sanitizerTargets: string[] = [];
	const sanitizerFiles: string[] = [];
	for (const name of GLIBC_SANITIZERS) {
		sanitizerTargets.push("clang_rt." + name + "-" + recipe.arch);
		sanitizerTargets.push("clang_rt." + name + "-" + recipe.arch + "-symbols");
		sanitizerFiles.push("libclang_rt." + name + ".a");
		sanitizerFiles.push("libclang_rt." + name + ".a.syms");
	}
	try run(ninjaBuild(request.ninja, join(work, "sanitizers"), request.jobs, sanitizerTargets));
	const built = join(work, "sanitizers/compiler-rt/lib/" + recipe.runtimeTriple);
	const resources = join(stage, "lib/clang/" + major + "/lib");
	return copyNamed(built, join(resources, glibcSanitizerTriple(recipe.arch)), sanitizerFiles);
}

export function hostNeutral(token: string, places: string[][]): string {
	let text = token.replaceAll("\\", "/");
	for (const place of places) { text = text.replaceAll(place[0].replaceAll("\\", "/"), place[1]); }
	const tools = text.indexOf("<engine>/bin/");
	return tools >= 0 && text.endsWith(".exe") ? text.slice(0, text.length - 4) : text;
}

function addNotices(
	stage: string, root: string, component: string, licenses: string[], target: string,
	receipt: TargetRuntimeReceipt,
): Result<void, string> {
	for (const license of licenses) {
		const copy = "runtime/notices/" + target + "/" + component + "/" + license;
		try copyEngineFile(join(root, license), join(stage, copy));
		receipt.notices.push(copy);
	}
	return Result.ok(null);
}

function addPinnedFileNotice(
	stage: string, sources: string, pinned: PinnedSource, target: string, receipt: TargetRuntimeReceipt,
): Result<void, string> {
	const file = try existingFile("the " + pinned.name + " licence", join(sources, pinned.file));
	try verifyPinned(pinned, file);
	const copy = "runtime/notices/" + target + "/" + pinned.name + "/" + pinned.licenses[0];
	try copyEngineFile(file, join(stage, copy));
	receipt.notices.push(copy);
	receipt.sources.push({ name: pinned.name, version: pinned.version, file: pinned.file, url: pinned.url,
		sha256: pinned.sha256 });
	return Result.ok(null);
}

function stageTarget(
	request: TargetRuntimeRequest, recipe: TargetRecipe, engine: string, version: string,
	llvmTarball: string, work: string, stage: string,
): Result<void, string> {
	const llvm = try extractLlvmSource(llvmTarball, version, work);
	const libcSource = recipe.libc;
	const libc = libcSource == null ? "" :
		try extractPinned(libcSource, request.sources, work);
	const receipt: TargetRuntimeReceipt = {
		kind: TARGET_RECEIPT_KIND,
		target: recipe.target,
		engineVersion: version,
		statement: "The runtime of " + recipe.target +
			" built from the named upstream sources by the engine's own clang; no Zig. " +
			"Not an upstream-published build.",
		sources: [
			{ name: LLVM_PROJECT.name, version, file: LLVM_PROJECT.file, url: LLVM_PROJECT.url,
				sha256: LLVM_PROJECT.sha256 },
		],
		commands: [],
		notices: [],
		redistributionCertified: false,
	};
	if (libcSource != null) {
		receipt.sources.push({ name: libcSource.name, version: libcSource.version,
			file: libcSource.file, url: libcSource.url, sha256: libcSource.sha256 });
	}
	const kernel = recipe.kernel;
	if (recipe.family == RuntimeFamily.Darwin) {
		try buildDarwin(request, recipe, engine, llvm, libc, work, stage, receipt);
		try addPinnedFileNotice(stage, request.sources, APPLE_LICENSE, recipe.target, receipt);
		for (const component of ["libcxxabi", "libcxx"]) {
			try addNotices(stage, join(llvm, component), component, ["LICENSE.TXT"], recipe.target, receipt);
		}
	} else if (recipe.family == RuntimeFamily.Glibc && kernel != null) {
		const linux = try extractPinned(kernel, request.sources, work);
		receipt.sources.push({ name: kernel.name, version: kernel.version, file: kernel.file,
			url: kernel.url, sha256: kernel.sha256 });
		try buildGlibc(request, recipe, engine, llvm, libc, linux, work, stage, receipt);
		try addNotices(stage, linux, kernel.name, kernel.licenses, recipe.target, receipt);
		try addNotices(stage, join(libc, GLIBC_SOURCES), "glibc", ["LICENSES"], recipe.target, receipt);
		const lgpl = "runtime/notices/" + recipe.target + "/glibc/COPYING.LIB";
		try copyEngineFile(join(linux, LGPL_TEXT), join(stage, lgpl));
		receipt.notices.push(lgpl);
		for (const component of CXX_COMPONENTS) {
			try addNotices(stage, join(llvm, component), component, ["LICENSE.TXT"], recipe.target, receipt);
		}
	} else if (kernel == null) {
		try buildWasm(request, recipe, engine, llvm, libc, work, stage, receipt);
	} else {
		const linux = try extractPinned(kernel, request.sources, work);
		receipt.sources.push({ name: kernel.name, version: kernel.version, file: kernel.file,
			url: kernel.url, sha256: kernel.sha256 });
		try buildMusl(request, recipe, engine, llvm, libc, linux, work, stage, receipt);
		try addNotices(stage, linux, kernel.name, kernel.licenses, recipe.target, receipt);
		for (const component of CXX_COMPONENTS) {
			try addNotices(stage, join(llvm, component), component, ["LICENSE.TXT"], recipe.target, receipt);
		}
	}
	for (const config of targetConfigs(recipe, version.split(".")[0])) {
		const path = join(stage, config.path);
		try engineIo(ensureDir(dirname(path)));
		try writeEngineText(path, config.text);
	}
	if (libcSource != null) {
		try addNotices(stage, libc, libcSource.name, libcSource.licenses,
			recipe.target, receipt);
	}
	try addNotices(stage, join(llvm, "compiler-rt"), "compiler-rt", ["LICENSE.TXT"], recipe.target, receipt);
	const places: string[][] = [
		[stage, "<overlay>"], [work, "<work>"], [engine, "<engine>"],
		[request.cmake, "<cmake>"], [request.ninja, "<ninja>"],
	];
	for (const command of receipt.commands) {
		for (let i: int32 = 0; i < command.length; i += 1) {
			command[i] = hostNeutral(command[i], places);
		}
		if (command[0].endsWith("/make")) { command[0] = "<make>"; }
		if (command[0].endsWith("/git") || command[0].endsWith("/git.exe")) { command[0] = "<git>"; }
	}
	return writeEngineText(join(stage, "runtime/notices/" + recipe.target + "/provenance.json"),
		asciiEngineJson(stringifyPretty(jsonValueOf(receipt), 2)) + "\n");
}

export function prepareTargetRuntime(request: TargetRuntimeRequest): Result<string, string> {
	const recipe = try targetRecipe(request.target);
	const engine = try absoluteEnginePath(request.engine);
	const llvmTarball = try existingFile("--llvm-tarball", request.llvmTarball);
	try existingFile("--cmake", request.cmake);
	try existingFile("--ninja", request.ninja);
	const work = try absoluteEnginePath(request.work);
	const output = try absoluteEnginePath(request.output);
	const version = LLVM_PROJECT.version;
	if (request.jobs < 1) { return Result.err("--jobs must be at least 1"); }
	const contract = try verifyEngineContract(engine);
	if (contract.version != version) {
		return Result.err(engine + " is LLVM " + contract.version + ", the source is " + version);
	}
	try refuseExisting(output);
	const inside = containsExistingRoot(engine, dirname(output));
	if (!inside.ok) { return Result.err(inside.error.message); }
	if (inside.value) { return Result.err("output must not be inside " + engine); }
	try verifyPinned(LLVM_PROJECT, llvmTarball);
	env.set("PATH", pathWithToolDir(request.ninja, env.get("PATH") ?? "", platform));
	for (const stale of [
		"builtins", "builtins-install", "libc", "linux", "musl", "cxx", "cxx-install", "sanitizers",
		"glibc", "sanitizers-x86_64", "sanitizers-arm64", "cxx-x86_64", "cxx-arm64",
		"cxx-install-x86_64", "cxx-install-arm64",
	]) {
		try engineIo(removeAll(join(work, stale)));
	}
	const partial = try claimPartial(output);
	const staged = stageTarget(request, recipe, engine, version, llvmTarball, work, partial);
	if (!staged.ok) {
		const cleaned = removeAll(partial);
		return Result.err(staged.error + (cleaned.ok ? "" :
			"; partial cleanup failed: " + cleaned.error.message));
	}
	const published = renameNoReplace(partial, output);
	if (!published.ok) {
		const cleaned = removeAll(partial);
		return Result.err(published.error.message + (cleaned.ok ? "" :
			"; partial cleanup failed: " + cleaned.error.message));
	}
	return Result.ok(output);
}
