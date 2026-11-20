import { GLIBC_LIBRARIES, GlibcVersion, glibcVersionName } from "./glibcStubs";

export const GLIBC_VERSION: GlibcVersion = { major: 2, minor: 31, patch: 0 };
export const GLIBC_SOURCES = "lib/libc/glibc";
export const GLIBC_HEADERS = "lib/libc/include";
export const GLIBC_BUILTINS = "libclang_rt.builtins.a";
const MINIMUM_LINUX = "5.10.0";

export struct GlibcTarget {
	arch: string;
	name: string;
	clangTarget: string;
	abilistsTarget: string;
	headerArch: string;
	sysdeps: string[];
	emulation: string;
	loader: string;
}

export function glibcTarget(arch: string): Result<GlibcTarget, string> {
	const version = glibcVersionName(GLIBC_VERSION);
	const name = arch + "-linux-gnu." + version;
	const clangTarget = arch + "-unknown-linux" + MINIMUM_LINUX + "-gnu" + version + ".0";
	const abilistsTarget = arch + "-linux-gnu";
	if (arch == "x86_64") {
		return Result.ok({
			arch, name, clangTarget, abilistsTarget, headerArch: "x86",
			sysdeps: ["x86_64", "x86"], emulation: "elf_x86_64",
			loader: "/lib64/ld-linux-x86-64.so.2",
		});
	}
	if (arch == "aarch64") {
		return Result.ok({
			arch, name, clangTarget, abilistsTarget, headerArch: "aarch64",
			sysdeps: ["aarch64"], emulation: "aarch64linux",
			loader: "/lib/ld-linux-aarch64.so.1",
		});
	}
	return Result.err("no glibc runtime for " + arch + ": the built ones are x86_64 and aarch64");
}

export function sourcesServe(version: GlibcVersion): boolean {
	return version.major == 2 && version.minor <= 32;
}

// The glibc headers come from the pinned zig tree; the kernel headers that follow them, from the pinned kernel.
export function glibcLibcHeaderDirectories(target: GlibcTarget): string[] {
	return [target.headerArch + "-linux-gnu", "generic-glibc"];
}

export function glibcHeaderDirectories(target: GlibcTarget): string[] {
	return [...glibcLibcHeaderDirectories(target), target.headerArch + "-linux-any", "any-linux-any"];
}

function archDirectories(target: GlibcTarget, base: string, suffix: string): string[] {
	const directories: string[] = [];
	for (const name of target.sysdeps) {
		directories.push(base + "/" + name + suffix);
	}
	return directories;
}

// The search order of glibc's own build for a Linux target, which its sources rely on to shadow one
// another; relative to the pinned tree's lib/libc.
export function glibcSourceIncludes(target: GlibcTarget): string[] {
	const sysdeps = "glibc/sysdeps";
	const linux = sysdeps + "/unix/sysv/linux";
	const directories: string[] = ["glibc/include"];
	for (const group of [
		archDirectories(target, linux, ""),
		archDirectories(target, sysdeps, "/nptl"),
		[linux + "/generic", linux + "/include", linux, sysdeps + "/nptl", sysdeps + "/pthread",
			sysdeps + "/unix/sysv"],
		archDirectories(target, sysdeps + "/unix", ""),
		[sysdeps + "/unix"],
		archDirectories(target, sysdeps, ""),
		[sysdeps + "/generic", "glibc"],
	]) {
		for (const directory of group) { directories.push(directory); }
	}
	for (const name of glibcHeaderDirectories(target)) { directories.push("include/" + name); }
	return directories;
}

export struct GlibcTools {
	clang: string;
	archiver: string;
	linker: string;
	resourceInclude: string;
	libc: string;
	prefixMap: string;
}

export struct GlibcCommand {
	file: string;
	args: string[];
}

function compileBase(tools: GlibcTools, target: GlibcTarget): string[] {
	return [
		"--no-default-config", "--target=" + target.clangTarget, "-nostdinc",
		"-isystem", tools.resourceInclude,
		"-D__GLIBC_MINOR__=" + String(GLIBC_VERSION.minor),
		"-fPIC", "-O2", "-DNDEBUG", "-g0", "-fno-stack-protector",
		"-fasynchronous-unwind-tables", tools.prefixMap, "-w",
	];
}

function sourceIncludes(tools: GlibcTools, target: GlibcTarget): string[] {
	const args: string[] = [];
	for (const directory of glibcSourceIncludes(target)) {
		args.push("-I");
		args.push(tools.libc + "/" + directory);
	}
	return args;
}

function preIncluded(tools: GlibcTools): string[] {
	const include = tools.libc + "/glibc/include/";
	return [
		"-D_LIBC_REENTRANT", "-include", include + "libc-modules.h", "-DMODULE_NAME=libc",
		"-include", include + "libc-symbols.h", "-DPIC",
	];
}

function objectName(source: string): string {
	const base = source.slice(source.lastIndexOf("/") + 1);
	return base.slice(0, base.lastIndexOf(".")) + ".o";
}

function compile(
	tools: GlibcTools, target: GlibcTarget, flags: string[], source: string, objects: string,
): GlibcCommand {
	return {
		file: tools.clang,
		args: [
			...compileBase(tools, target), ...flags, "-c", tools.libc + "/" + source,
			"-o", objects + "/" + objectName(source),
		],
	};
}

const START_SOURCE_UNTIL_2_33 = "start-2.33.S";

export function startFileCommands(
	tools: GlibcTools, target: GlibcTarget, objects: string, output: string,
): GlibcCommand[] {
	const includes = sourceIncludes(tools, target);
	const assembler = ["-DTOP_NAMESPACE=glibc", "-DASSEMBLER", "-Wa,--noexecstack"];
	const start = "glibc/sysdeps/" + target.sysdeps[0] + "/" + START_SOURCE_UNTIL_2_33;
	const note = "glibc/csu/abi-note.S";
	const init = "glibc/csu/init.c";
	return [
		compile(tools, target, [...includes, ...preIncluded(tools), "-DSHARED", ...assembler],
			start, objects),
		compile(tools, target, ["-I", tools.libc + "/glibc/csu", ...includes, "-D_LIBC_REENTRANT",
			"-DMODULE_NAME=libc", ...assembler], note, objects),
		compile(tools, target, [], init, objects),
		{
			file: tools.clang,
			args: [
				"--no-default-config", "--target=" + target.clangTarget, "-nostdlib",
				"--ld-path=" + tools.linker, "-r", "-o", output,
				objects + "/" + objectName(start), objects + "/" + objectName(note),
				objects + "/" + objectName(init),
			],
		},
	];
}

const NONSHARED_SOURCES_UNTIL_2_32: string[] = [
	"glibc/stdlib/atexit.c", "glibc/stdlib/at_quick_exit.c",
	"glibc/sysdeps/pthread/pthread_atfork.c", "glibc/debug/stack_chk_fail_local.c",
	"glibc/io/stat-2.32.c", "glibc/io/fstat-2.32.c", "glibc/io/lstat-2.32.c",
	"glibc/io/stat64-2.32.c", "glibc/io/fstat64-2.32.c", "glibc/io/lstat64-2.32.c",
	"glibc/io/fstatat-2.32.c", "glibc/io/fstatat64-2.32.c", "glibc/io/mknodat-2.32.c",
	"glibc/io/mknod-2.32.c", "glibc/csu/elf-init-2.33.c",
];

export function nonsharedCommands(
	tools: GlibcTools, target: GlibcTarget, objects: string, output: string,
): GlibcCommand[] {
	const flags = [
		"-std=gnu11", "-fgnu89-inline", "-fmerge-all-constants", "-frounding-math", "-fno-common",
		"-fmath-errno", "-ftls-model=initial-exec", "-Qunused-arguments",
		...sourceIncludes(tools, target), "-DNO_INITFINI", ...preIncluded(tools),
		"-DLIBC_NONSHARED=1", "-DTOP_NAMESPACE=glibc",
	];
	const commands: GlibcCommand[] = [];
	const members: string[] = [];
	for (const source of NONSHARED_SOURCES_UNTIL_2_32) {
		commands.push(compile(tools, target, flags, source, objects));
		members.push(objects + "/" + objectName(source));
	}
	commands.push({ file: tools.archiver, args: ["rcsD", output, ...members] });
	return commands;
}

export function stubFileName(library: int32): string {
	const entry = GLIBC_LIBRARIES[library];
	return "lib" + entry.name + ".so." + String(entry.soVersion);
}

export function stubLinkCommand(
	tools: GlibcTools, target: GlibcTarget, library: int32, assembly: string,
	versionScript: string, output: string,
): GlibcCommand {
	const loader = target.loader.slice(target.loader.lastIndexOf("/") + 1);
	const soname = GLIBC_LIBRARIES[library].name == "ld" ? loader : stubFileName(library);
	return {
		file: tools.clang,
		args: [
			"--no-default-config", "--target=" + target.clangTarget, "-nostdlib", "-shared",
			"--ld-path=" + tools.linker, "-Wl,--version-script=" + versionScript,
			"-Wl,-soname=" + soname, "-Wl,--build-id=none", "-o", output, assembly,
		],
	};
}

function linkedLibraries(directory: string): string[] {
	const lines: string[] = ["$-Xlinker $--as-needed"];
	for (let library: int32 = 0; library < GLIBC_LIBRARIES.length; library += 1) {
		lines.push("$-Xlinker $<CFGDIR>/" + directory + "/" + stubFileName(library));
	}
	lines.push("$-Xlinker $<CFGDIR>/" + directory + "/libc_nonshared.a");
	lines.push("$-Xlinker $<CFGDIR>/" + directory + "/" + GLIBC_BUILTINS);
	return lines;
}

export function glibcConfigText(target: GlibcTarget, major: string, shared: boolean): string {
	const directory = target.name + (shared ? ".so" : "");
	const lines: string[] = [
		"-target " + target.clangTarget,
		"--sysroot=<CFGDIR>/" + directory,
		"-fno-PIE -fPIC",
		"-D__GLIBC_MINOR__=" + String(GLIBC_VERSION.minor),
		"-nostdinc",
		"-isystem <CFGDIR>/../lib/clang/" + major + "/include",
	];
	for (const name of glibcHeaderDirectories(target)) {
		lines.push("-isystem <CFGDIR>/include/libc/" + name);
	}
	lines.push("-nostdlib");
	lines.push(shared ? "-shared" : "-no-pie");
	lines.push("--ld-path=<CFGDIR>/../bin/ld.lld");
	lines.push("-Xlinker -L -Xlinker <CFGDIR>/" + directory);
	const linker: string[] = ["--error-limit=0", "-mllvm", "-float-abi=hard", "-O3"];
	if (!shared) {
		for (const word of ["--entry", "_start", "-z", "stack-size=16777216"]) { linker.push(word); }
	}
	for (const word of [
		"--build-id=none", shared ? "--image-base=0" : "--image-base=16777216", "--gc-sections",
		"--eh-frame-hdr", "-znow", "-m", target.emulation,
	]) {
		linker.push(word);
	}
	if (shared) {
		linker.push("-shared");
		linker.push("--no-undefined-version");
	} else {
		linker.push("<CFGDIR>/" + directory + "/crt1.o");
		linker.push("--dynamic-linker");
		linker.push(target.loader);
	}
	for (const word of linker) { lines.push("-Xlinker " + word); }
	for (const line of linkedLibraries(directory)) { lines.push(line); }
	return lines.join("\n") + "\n";
}
