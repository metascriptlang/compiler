import {
	GLIBC_VERSION, GlibcTools, glibcConfigText, glibcHeaderDirectories, glibcSourceIncludes,
	glibcTarget, nonsharedCommands, sourcesServe, startFileCommands, stubFileName,
	stubLinkCommand,
} from "./glibcRuntime";
import { targetConfigs, targetRecipe } from "./targetRuntime";

let cases: int32 = 0;

function expect(condition: boolean, what: string): void {
	cases += 1;
	if (!condition) { throw new Error("failed: " + what); }
}

const X64_EXECUTABLE = [
	"-target x86_64-unknown-linux5.10.0-gnu2.31.0",
	"--sysroot=<CFGDIR>/x86_64-linux-gnu.2.31",
	"-fno-PIE -fPIC",
	"-D__GLIBC_MINOR__=31",
	"-nostdinc",
	"-isystem <CFGDIR>/../lib/clang/23/include",
	"-isystem <CFGDIR>/include/libc/x86-linux-gnu",
	"-isystem <CFGDIR>/include/libc/generic-glibc",
	"-isystem <CFGDIR>/include/libc/x86-linux-any",
	"-isystem <CFGDIR>/include/libc/any-linux-any",
	"-nostdlib",
	"-no-pie",
	"--ld-path=<CFGDIR>/../bin/ld.lld",
	"-Xlinker -L -Xlinker <CFGDIR>/x86_64-linux-gnu.2.31",
	"-Xlinker --error-limit=0",
	"-Xlinker -mllvm",
	"-Xlinker -float-abi=hard",
	"-Xlinker -O3",
	"-Xlinker --entry",
	"-Xlinker _start",
	"-Xlinker -z",
	"-Xlinker stack-size=16777216",
	"-Xlinker --build-id=none",
	"-Xlinker --image-base=16777216",
	"-Xlinker --gc-sections",
	"-Xlinker --eh-frame-hdr",
	"-Xlinker -znow",
	"-Xlinker -m",
	"-Xlinker elf_x86_64",
	"-Xlinker <CFGDIR>/x86_64-linux-gnu.2.31/crt1.o",
	"-Xlinker --dynamic-linker",
	"-Xlinker /lib64/ld-linux-x86-64.so.2",
	"$-Xlinker $--as-needed",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libm.so.6",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libc.so.6",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libld.so.2",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libresolv.so.2",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libpthread.so.0",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libdl.so.2",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/librt.so.1",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libutil.so.1",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libc_nonshared.a",
	"$-Xlinker $<CFGDIR>/x86_64-linux-gnu.2.31/libclang_rt.builtins.a",
].join("\n") + "\n";

const ARM64_SHARED_LINK = [
	"-nostdlib",
	"-shared",
	"--ld-path=<CFGDIR>/../bin/ld.lld",
	"-Xlinker -L -Xlinker <CFGDIR>/aarch64-linux-gnu.2.31.so",
	"-Xlinker --error-limit=0",
	"-Xlinker -mllvm",
	"-Xlinker -float-abi=hard",
	"-Xlinker -O3",
	"-Xlinker --build-id=none",
	"-Xlinker --image-base=0",
	"-Xlinker --gc-sections",
	"-Xlinker --eh-frame-hdr",
	"-Xlinker -znow",
	"-Xlinker -m",
	"-Xlinker aarch64linux",
	"-Xlinker -shared",
	"-Xlinker --no-undefined-version",
	"$-Xlinker $--as-needed",
	"$-Xlinker $<CFGDIR>/aarch64-linux-gnu.2.31.so/libm.so.6",
].join("\n") + "\n";

function tools(): GlibcTools {
	return {
		clang: "/e/bin/clang", archiver: "/e/bin/llvm-ar", linker: "/e/bin/ld.lld",
		resourceInclude: "/e/lib/clang/23/include", libc: "/z/lib/libc",
		prefixMap: "-ffile-prefix-map=/w=.",
	};
}

function has(args: string[], first: string, second: string): boolean {
	for (let i: int32 = 0; i + 1 < args.length; i += 1) {
		if (args[i] == first && args[i + 1] == second) { return true; }
	}
	return false;
}

function run(): void {
	const x64 = glibcTarget("x86_64");
	const arm64 = glibcTarget("aarch64");
	if (!x64.ok || !arm64.ok) { throw new Error("a built target was refused"); }
	expect(!glibcTarget("riscv64").ok, "a target without a recipe is refused");
	expect(x64.value.name == "x86_64-linux-gnu.2.31" &&
		glibcConfigText(x64.value, "23", false) == X64_EXECUTABLE,
		"the x86_64 executable config is zig cc's link of a glibc 2.31 program, line for line");
	const shared = glibcConfigText(arm64.value, "23", true);
	expect(shared.startsWith("-target aarch64-unknown-linux5.10.0-gnu2.31.0\n" +
		"--sysroot=<CFGDIR>/aarch64-linux-gnu.2.31.so\n") &&
		shared.contains("-isystem <CFGDIR>/include/libc/aarch64-linux-gnu\n") &&
		shared.contains(ARM64_SHARED_LINK) && !shared.contains("crt1.o") &&
		!shared.contains("--dynamic-linker") && !shared.contains("x86"),
		"a shared library links without a start file, entry or loader, for its own architecture");
	expect(glibcConfigText(arm64.value, "23", false)
		.contains("-Xlinker --dynamic-linker\n-Xlinker /lib/ld-linux-aarch64.so.1\n"),
		"an arm64 program names the arm64 loader");
	const recipe = targetRecipe("aarch64-linux-gnu.2.31");
	if (!recipe.ok) { throw new Error(recipe.error); }
	const configs = targetConfigs(recipe.value, "23");
	expect(configs.length == 4 && configs[0].path == "runtime/aarch64-linux-gnu.2.31.cfg" &&
		configs[1].path == "runtime/aarch64-linux-gnu.2.31.so.cfg" && configs[1].text == shared &&
		configs[2].path == "runtime/aarch64-linux-gnu.2.31.cxx.cfg" &&
		configs[3].path == "runtime/aarch64-linux-gnu.2.31.so.cxx.cfg" &&
		configs[3].text == configs[2].text && configs[2].text ==
		"-isystem <CFGDIR>/aarch64-linux-gnu.2.31.cxx/include/" +
		"aarch64-unknown-linux5.10.0-gnu2.31.0/c++/v1\n" +
		"-isystem <CFGDIR>/aarch64-linux-gnu.2.31.cxx/include/c++/v1\n" +
		"-Xlinker -L -Xlinker <CFGDIR>/aarch64-linux-gnu.2.31.cxx\n$-lc++\n$-lc++abi\n$-lunwind\n",
		"a glibc overlay holds the executable, shared and C++ configs msc asks for, and the C++ one " +
		"names its own headers because the C config searches no standard directory");
	expect(glibcHeaderDirectories(x64.value).join(" ") ==
		"x86-linux-gnu generic-glibc x86-linux-any any-linux-any",
		"the headers are searched from the most specific directory to the shared ones");
	const includes = glibcSourceIncludes(x64.value);
	expect(includes[0] == "glibc/include" &&
		includes[1] == "glibc/sysdeps/unix/sysv/linux/x86_64" &&
		includes[2] == "glibc/sysdeps/unix/sysv/linux/x86" &&
		includes[3] == "glibc/sysdeps/x86_64/nptl" &&
		includes.indexOf("glibc/sysdeps/x86_64") < includes.indexOf("glibc/sysdeps/generic") &&
		includes[includes.length - 1] == "include/any-linux-any" &&
		glibcSourceIncludes(arm64.value)[1] == "glibc/sysdeps/unix/sysv/linux/aarch64",
		"glibc's sources see their architecture's directories before the generic ones");
	const start = startFileCommands(tools(), arm64.value, "/w/glibc", "/o/crt1.o");
	expect(start.length == 4 &&
		start[0].args.includes("/z/lib/libc/glibc/sysdeps/aarch64/start-2.33.S") &&
		start[0].args.includes("-DSHARED") && start[0].args.includes("-fno-stack-protector") &&
		start[0].args.includes("--target=aarch64-unknown-linux5.10.0-gnu2.31.0") &&
		has(start[0].args, "-include", "/z/lib/libc/glibc/include/libc-symbols.h") &&
		has(start[1].args, "-I", "/z/lib/libc/glibc/csu") &&
		start[3].args.includes("-r") && has(start[3].args, "-o", "/o/crt1.o") &&
		start[3].args.includes("/w/glibc/start-2.33.o") &&
		start[3].args.includes("/w/glibc/abi-note.o") && start[3].args.includes("/w/glibc/init.o"),
		"the start file is the pre-2.34 start code, the ABI note and init joined into one object");
	const nonshared = nonsharedCommands(tools(), x64.value, "/w/glibc", "/o/libc_nonshared.a");
	const archive = nonshared[nonshared.length - 1];
	expect(nonshared.length == 16 && archive.file == "/e/bin/llvm-ar" &&
		archive.args[0] == "rcsD" && archive.args[1] == "/o/libc_nonshared.a" &&
		archive.args.includes("/w/glibc/stat-2.32.o") &&
		archive.args.includes("/w/glibc/elf-init-2.33.o") &&
		nonshared[0].args.includes("-DLIBC_NONSHARED=1") &&
		nonshared[0].args.includes("-DNO_INITFINI"),
		"libc_nonshared carries atexit, the stat family and the init callbacks of glibc 2.31");
	expect(sourcesServe(GLIBC_VERSION) && !sourcesServe({ major: 2, minor: 33, patch: 0 }),
		"those sources stop serving at glibc 2.33");
	const loader = stubLinkCommand(tools(), x64.value, 2, "/w/ld.s", "/w/all.map", "/o/libld.so.2");
	const libc = stubLinkCommand(tools(), arm64.value, 1, "/w/c.s", "/w/all.map", "/o/libc.so.6");
	expect(stubFileName(2) == "libld.so.2" &&
		loader.args.includes("-Wl,-soname=ld-linux-x86-64.so.2") &&
		libc.args.includes("-Wl,-soname=libc.so.6") &&
		libc.args.includes("-Wl,--version-script=/w/all.map") && libc.args.includes("-shared") &&
		libc.args.includes("-nostdlib"),
		"a stub carries its library's soname, and the loader's stub the loader's");
	console.log("glibcRuntime: " + String(cases) + " cases OK");
}

when (!testBuild) { run(); }
