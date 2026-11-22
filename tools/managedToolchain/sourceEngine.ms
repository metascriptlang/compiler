import { arch, env, execFile, findOnPath, platform } from "std/process";
import {
	basename, dirname, ensureDir, isDir, isFile, isLinkLike, join, normalize, readDirNames, remove,
} from "std/fs";
import { IoErrorKind } from "std/io/errors";
import { jsonValueOf } from "std/serialize/json";
import { stringifyPretty } from "std/serialize/json/stringify";
import { sha256File } from "./fileDigest";
import { absoluteEnginePath, engineIo, readEngineHeader, writeEngineText } from "./engineFiles";
import { MINIMUM_MACOS_VERSION } from "./darwinConfig";
import { captureToolUtf8 } from "./processCapture";
import { readUtf8File } from "./textFile";

const SOURCE_PREFIX = "llvm-project-";
const DARWIN_SANITIZERS = "asan;tsan;ubsan_minimal";
const INSTRUMENTED_STAGE = "BOOTSTRAP_";
const ENGINE_STAGE = "BOOTSTRAP_BOOTSTRAP_";
const ENGINE_TARGET = "stage2-install-distribution-stripped";
const STAGED_ENGINE_TARGET = "install-distribution-stripped";
const WINDOWS_STAGE_FLAGS: string[] = [
	"-DCMAKE_BUILD_TYPE=Release", "-DLLVM_TARGETS_TO_BUILD=Native", "-DLLVM_INCLUDE_TESTS=OFF",
	"-DLLVM_INCLUDE_BENCHMARKS=OFF", "-DLLVM_INCLUDE_EXAMPLES=OFF", "-DLLVM_ENABLE_ZLIB=OFF",
	"-DLLVM_ENABLE_ZSTD=OFF", "-DLLVM_ENABLE_LIBXML2=OFF", "-DLLVM_ENABLE_ASSERTIONS=OFF",
];
const STAGE0_RUNTIME_OFF: string[] = [
	"BUILD_SANITIZERS", "BUILD_XRAY", "BUILD_LIBFUZZER", "BUILD_MEMPROF", "BUILD_ORC",
	"BUILD_CTX_PROFILE", "BUILD_GWP_ASAN", "INCLUDE_TESTS",
];
const STAGE0_TOOLS: string[] = ["clang", "lld", "llvm-profdata", "llvm-ar", "llvm-ranlib", "llvm-rc"];
const BUNDLE_TOOLS: string[] = ["clang", "clang++", "llvm-rc", "llvm-ar", "llvm-ranlib"];
const TRAINING_OBJECT = "tools/clang/lib/Sema/CMakeFiles/obj.clangSema.dir/Sema.cpp";
const UNTRAINED_FUNCTIONS_QUIET = "-Wno-backend-plugin";
const PROFILE_SUFFIX = ".profraw";

export struct SourceTools {
	cc: string;
	cxx: string;
	linker: string;
}

export struct EngineCommand {
	file: string;
	args: string[];
}

export struct PinnedSource {
	name: string;
	version: string;
	file: string;
	url: string;
	sha256: string;
	root: string;
	licenses: string[];
}

export const LLVM_PROJECT: PinnedSource = {
	name: "llvm-project",
	version: "23.1.4",
	file: "llvm-project-23.1.4.src.tar.xz",
	url: "https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.4/llvm-project-23.1.4.src.tar.xz",
	sha256: "819ecf7351f1a66f76b2d701d8942faaf5faeb324cb90c9d5b090de142434bb2",
	root: "llvm-project-23.1.4.src",
	licenses: ["LICENSE.TXT"],
};

export const MINGW_W64: PinnedSource = {
	name: "mingw-w64",
	version: "v13.0.0",
	file: "mingw-w64-v13.0.0.tar.bz2",
	url: "https://downloads.sourceforge.net/project/mingw-w64/mingw-w64/mingw-w64-release/mingw-w64-v13.0.0.tar.bz2",
	sha256: "5afe822af5c4edbf67daaf45eec61d538f49eef6b19524de64897c6b95828caf",
	root: "mingw-w64-v13.0.0",
	licenses: ["COPYING"],
};

export function verifyPinned(pinned: PinnedSource, file: string): Result<void, string> {
	const actual = try sha256File(file);
	if (actual != pinned.sha256) {
		return Result.err(file + ": sha256 " + actual + ", expected " + pinned.sha256 + ", the pinned " +
			pinned.file);
	}
	return Result.ok(null);
}

export struct SourceEngineRequest {
	tarball: string;
	cache: string;
	cmake: string;
	ninja: string;
	work: string;
	output: string;
	jobs: int32;
	tools: SourceTools;
	bundle: string;
	engineHost: string;
}

// What differs between the hosts whose engine the bundle builds in stages.
export struct StageHost {
	exe: string;
	object: string;
	configDir: string;
	config: string;
	bundleRoot: string;
	defaultTriple: string;
	staticEngine: boolean;
	thinLto: boolean;
	system: string;
	processor: string;
}

export const WINDOWS_STAGE_HOST: StageHost = {
	exe: ".exe", object: ".obj", configDir: "runtime/windows", config: "x86_64-windows-gnu",
	bundleRoot: "<CFGDIR>/../..", defaultTriple: "x86_64-w64-windows-gnu", staticEngine: true,
	thinLto: false,
	system: "Windows", processor: "x86_64",
};


// Linked against the bundle's glibc 2.31 stubs, as every program msc builds for the host is:
// the engine runs wherever msc does, and no part of glibc is copied into it.
export const LINUX_STAGE_HOST: StageHost = {
	exe: "", object: ".o", configDir: "runtime", config: "x86_64-linux-gnu.2.31",
	bundleRoot: "<CFGDIR>/..", defaultTriple: "x86_64-unknown-linux-gnu", staticEngine: false,
	thinLto: true,
	system: "Linux", processor: "x86_64",
};

export const LINUX_ARM64_STAGE_HOST: StageHost = {
	...LINUX_STAGE_HOST, config: "aarch64-linux-gnu.2.31", defaultTriple: "aarch64-unknown-linux-gnu",
	processor: "aarch64",
};

// The engines a staged build host makes: its own, and the other CPU of its system, whose final
// stage the build host's stage0 compiles with the profile its own instrumented clang trained.
export function engineStageHost(host: StageHost, engineKey: string): Result<StageHost, string> {
	const own = (host.processor == "x86_64" ? "x86_64-" : "aarch64-") + host.system.toLowerCase();
	if (engineKey == "" || engineKey == own) { return Result.ok(host); }
	if (host.config == LINUX_STAGE_HOST.config && engineKey == "aarch64-linux") { return Result.ok(LINUX_ARM64_STAGE_HOST); }
	return Result.err("an " + own + " build host makes no engine for " + engineKey);
}

export struct EngineStages {
	cmake: string;
	ninja: string;
	source: string;
	work: string;
	bundle: string;
	bundleMajor: string;
	host: StageHost;
	engine: StageHost;
	runtimeTriple: string;
	jobs: int32;
}

export struct EngineStagePlan {
	stage0: EngineCommand[];
	stage0Runtimes: EngineCommand;
	instrument: EngineCommand[];
	trainConfigure: EngineCommand;
	train: EngineCommand;
	engine: EngineCommand[];
}

export struct StageConfig {
	name: string;
	text: string;
}

export struct SourceEdit {
	file: string;
	reason: string;
	before: string;
	after: string;
}

export struct SourceEditRecord {
	file: string;
	reason: string;
	sha256: string;
}

export struct SourceProvenance {
	cacheFile: string;
	cacheSha256: string;
	llvmVersion: string;
	sourceEdits: SourceEditRecord[];
	sourceSha256: string;
	sourceTarball: string;
}

export const LLVM_SOURCE_EDITS: SourceEdit[] = [{
	file: "clang/tools/driver/driver.cpp",
	reason: "In a multicall build a hard link or a copy named clang resolves to itself, and clang " +
		"prepended its own name when it ran itself again, so the child read that name as an input " +
		"file and refused -cc1 and -cc1as. The name is now prepended only when the resolved " +
		"executable is not the one invoked.",
	before: "  // If -canonical-prefixes is set, GetExecutablePath will have resolved Path\n" +
		"  // to the llvm driver binary, not clang. In this case, we need to use\n" +
		"  // PrependArg which should be clang-*. Checking just CanonicalPrefixes is\n" +
		"  // safe even in the normal case because PrependArg will be null so\n" +
		"  // setPrependArg will be a no-op.\n" +
		"  if (ToolContext.NeedsPrependArg || CanonicalPrefixes)\n" +
		"    TheDriver.setPrependArg(ToolContext.PrependArg);\n",
	after: "  // If -canonical-prefixes is set, GetExecutablePath resolves a symbolic link\n" +
		"  // named clang-* to the llvm driver binary, which needs PrependArg to run\n" +
		"  // clang again. A hard link or a copy named clang-* resolves to itself and\n" +
		"  // must not get it: the llvm driver would read it as an input file.\n" +
		"  if (ToolContext.NeedsPrependArg ||\n" +
		"      (CanonicalPrefixes && ToolContext.PrependArg &&\n" +
		"       !llvm::sys::path::stem(Path).equals_insensitive(\n" +
		"           llvm::sys::path::stem(ToolContext.Path))))\n" +
		"    TheDriver.setPrependArg(ToolContext.PrependArg);\n",
}, {
	file: "clang/CMakeLists.txt",
	reason: "Darwin bootstrap stages use lld, but CMake kept the system linker " +
		"in CMAKE_LINKER and baked its version into clang. Pass the built " +
		"ld64.lld path to the next stage as for the other bootstrap linkers.",
	before: "    if((WIN32 AND NOT BOOTSTRAP_CMAKE_SYSTEM_NAME) OR " +
		"BOOTSTRAP_CMAKE_SYSTEM_NAME STREQUAL \"Windows\")\n" +
		"      set(${CLANG_STAGE}_LINKER " +
		"-DCMAKE_LINKER=${LLVM_RUNTIME_OUTPUT_INTDIR}/lld-link" +
		"${CMAKE_EXECUTABLE_SUFFIX})\n" +
		"    endif()\n",
	after: "    if((WIN32 AND NOT BOOTSTRAP_CMAKE_SYSTEM_NAME) OR " +
		"BOOTSTRAP_CMAKE_SYSTEM_NAME STREQUAL \"Windows\")\n" +
		"      set(${CLANG_STAGE}_LINKER " +
		"-DCMAKE_LINKER=${LLVM_RUNTIME_OUTPUT_INTDIR}/lld-link" +
		"${CMAKE_EXECUTABLE_SUFFIX})\n" +
		"    elseif(APPLE)\n" +
		"      set(${CLANG_STAGE}_LINKER " +
		"-DCMAKE_LINKER=${LLVM_RUNTIME_OUTPUT_INTDIR}/ld64.lld)\n" +
		"    endif()\n",
}, {
	file: "clang/lib/Driver/Driver.cpp",
	reason: "Record every file read while expanding configurations, including " +
		"nested response and config files, through the expansion's existing VFS.",
	before: "bool Driver::loadConfigFiles() {\n" +
		"  llvm::cl::ExpansionContext ExpCtx(Saver.getAllocator(),\n" +
		"                                    llvm::cl::tokenizeConfigFile, &getVFS());\n",
	after: `class ConfigFileDependencyFS final : public llvm::vfs::ProxyFileSystem {
  std::vector<std::string> FilesRead;

public:
  explicit ConfigFileDependencyFS(
      llvm::IntrusiveRefCntPtr<llvm::vfs::FileSystem> FS)
      : ProxyFileSystem(std::move(FS)) {}

  llvm::ErrorOr<std::unique_ptr<llvm::vfs::File>>
  openFileForRead(const llvm::Twine &Path) override {
    auto File = ProxyFileSystem::openFileForRead(Path);
    if (File && *File) {
      llvm::SmallString<128> Name(Path.str());
      llvm::sys::path::native(Name);
      FilesRead.push_back(Name.str().str());
    }
    return File;
  }

  llvm::ArrayRef<std::string> filesRead() const { return FilesRead; }
};

bool Driver::loadConfigFiles() {
  auto ConfigFS = llvm::makeIntrusiveRefCnt<ConfigFileDependencyFS>(VFS);
  llvm::cl::ExpansionContext ExpCtx(Saver.getAllocator(),
                                    llvm::cl::tokenizeConfigFile, ConfigFS.get());
`,
}, {
	file: "clang/lib/Driver/Driver.cpp",
	reason: "Expose all expanded configuration dependencies through the driver's " +
		"existing config-file report without adding duplicate paths.",
	before: "  // No error occurred.\n  return false;\n",
	after: "  // No error occurred.\n" +
		"  for (const auto &File : ConfigFS->filesRead())\n" +
		"    if (!llvm::is_contained(ConfigFiles, File))\n" +
		"      ConfigFiles.push_back(File);\n" +
		"  return false;\n",
}, {
	file: "llvm/lib/Support/CommandLine.cpp",
	reason: "Keep absolute included config paths absolute after CFGDIR expansion " +
		"instead of prefixing the including file's directory again.",
	before: "      ResponseFile.append(FilePath);\n" +
		"    } else {\n" +
		"      ResponseFile.append(BasePath);\n" +
		"      llvm::sys::path::append(ResponseFile, FileName);\n" +
		"    }\n",
	after: "      ResponseFile.append(FilePath);\n" +
		"    } else if (llvm::sys::path::is_absolute(FileName)) {\n" +
		"      ResponseFile.append(FileName);\n" +
		"    } else {\n" +
		"      ResponseFile.append(BasePath);\n" +
		"      llvm::sys::path::append(ResponseFile, FileName);\n" +
		"    }\n",
}, {
	file: "clang/include/clang/Driver/CommonArgs.h",
	reason: "Share the integrated assembler's separate-value grammar with " +
		"architecture selection so operands cannot become CPU selectors.",
	before: "namespace tools {\n\nstruct OffloadJobsOpt {\n",
	after: `namespace tools {

inline bool assemblerArgumentTakesValue(StringRef Value) {
  return Value == "-I" || Value == "-defsym" || Value == "--defsym" ||
         Value == "-fdebug-compilation-dir";
}

struct OffloadJobsOpt {
`,
}, {
	file: "clang/lib/Driver/ToolChains/Arch/AArch64.cpp",
	reason: "Keep include directories, symbol definitions and debug paths out " +
		"of the assembler architecture scan, including operands in later arguments.",
	before: `  if (ForAS)
    for (const auto *A :
         Args.filtered(options::OPT_Wa_COMMA, options::OPT_Xassembler))
      for (StringRef Value : A->getValues())
        if (Value.starts_with("-march="))
          WaMArch = Value.substr(7);
`,
	after: `  if (ForAS) {
    bool TakeNextArg = false;
    for (const auto *A :
         Args.filtered(options::OPT_Wa_COMMA, options::OPT_Xassembler))
      for (StringRef Value : A->getValues()) {
        if (TakeNextArg) {
          TakeNextArg = false;
          continue;
        }
        TakeNextArg = assemblerArgumentTakesValue(Value);
        if (Value.starts_with("-march="))
          WaMArch = Value.substr(7);
      }
  }
`,
}, {
	file: "clang/lib/Driver/ToolChains/Clang.cpp",
	reason: "Preserve an assembler argument's original spelling before " +
		"joined debug-directory translation changes its local view.",
	before: "\n\n      auto Equal = Value.split('=');\n",
	after: "\n\n      const StringRef OriginalValue = Value;\n" +
		"      auto Equal = Value.split('=');\n",
}, {
	file: "clang/lib/Driver/ToolChains/Clang.cpp",
	reason: "Consume include-directory operands through the shared " +
		"assembler rule rather than a separate include-only rule.",
	before: `        // We need to consume the next argument if the current arg is a plain
        // -I. The next arg will be the include directory.
        if (Value == "-I")
          TakeNextArg = true;
`,
	after: "",
}, {
	file: "clang/lib/Driver/ToolChains/Clang.cpp",
	reason: "Consume validated symbol and debug-directory operands through " +
		"the same rule architecture selection uses.",
	before: `        CmdArgs.push_back("--defsym");
        TakeNextArg = true;
      } else if (Value == "-fdebug-compilation-dir") {
        CmdArgs.push_back("-fdebug-compilation-dir");
        TakeNextArg = true;
`,
	after: `        CmdArgs.push_back("--defsym");
      } else if (Value == "-fdebug-compilation-dir") {
        CmdArgs.push_back("-fdebug-compilation-dir");
`,
}, {
	file: "clang/lib/Driver/ToolChains/Clang.cpp",
	reason: "Track separate assembler operands from the unmodified argument " +
		"using the shared grammar after validation and translation.",
	before: `        D.Diag(diag::err_drv_unsupported_option_argument)
            << A->getSpelling() << Value;
      }
    }
  }
  if (ImplicitIt.size())`,
	after: `        D.Diag(diag::err_drv_unsupported_option_argument)
            << A->getSpelling() << Value;
      }
      TakeNextArg = assemblerArgumentTakesValue(OriginalValue);
    }
  }
  if (ImplicitIt.size())`,
}, {
	file: "llvm/lib/CodeGen/CommandFlags.cpp",
	reason: "Store the architecture string's required value at its native " +
		"declaration instead of requiring a virtual default query.",
	before: "      \"march\", cl::desc(\"Architecture to generate code for " +
		"(see --version)\"));\n",
	after: "      \"march\", cl::ValueRequired,\n" +
		"      cl::desc(\"Architecture to generate code for (see --version)\"));\n",
}, {
	file: "llvm/lib/CodeGen/CommandFlags.cpp",
	reason: "Store the CPU string's existing required-value grammar at " +
		"its native declaration without invoking its parser.",
	before: "      \"mcpu\", cl::desc(\"Target a specific cpu type " +
		"(-mcpu=help for details)\"),\n",
	after: "      \"mcpu\", cl::ValueRequired,\n" +
		"      cl::desc(\"Target a specific cpu type " +
		"(-mcpu=help for details)\"),\n",
}, {
	file: "llvm/lib/CodeGen/CommandFlags.cpp",
	reason: "Store the attribute list's required value while preserving " +
		"native comma splitting.",
	before: "      \"mattr\", cl::CommaSeparated,\n",
	after: "      \"mattr\", cl::ValueRequired, cl::CommaSeparated,\n",
}, {
	file: "llvm/lib/CodeGen/CommandFlags.cpp",
	reason: "Store the named relocation enum's existing required-value " +
		"grammar rather than calling its virtual default.",
	before: "      \"relocation-model\", cl::desc(\"Choose relocation model\"),\n",
	after: "      \"relocation-model\", cl::ValueRequired,\n" +
		"      cl::desc(\"Choose relocation model\"),\n",
}, {
	file: "llvm/lib/CodeGen/CommandFlags.cpp",
	reason: "Keep a trap function name a required string operand, including " +
		"names that look like CPU options.",
	before: "      \"trap-func\", cl::Hidden,\n",
	after: "      \"trap-func\", cl::ValueRequired, cl::Hidden,\n",
}, {
	file: "llvm/lib/CodeGen/CommandFlags.cpp",
	reason: "Store the tuning string's required value without changing " +
		"which native tool registers the option.",
	before: "  static cl::opt<std::string> MTune(\n      \"mtune\",\n",
	after: "  static cl::opt<std::string> MTune(\n" +
		"      \"mtune\", cl::ValueRequired,\n",
}, {
	file: "llvm/lib/MC/MCTargetOptionsCommandFlags.cpp",
	reason: "Store the native boolean's optional-value grammar so its " +
		"alias retains the same parsing behavior.",
	before: "  static cl::opt<bool> NoWarn(\"no-warn\", " +
		"cl::desc(\"Suppress all warnings\"));\n",
	after: "  static cl::opt<bool> NoWarn(\"no-warn\", cl::ValueOptional,\n" +
		"                              cl::desc(\"Suppress all warnings\"));\n",
}, {
	file: "lld/MachO/Options.td",
	reason: "ld64.lld parsed -stack_size, warned that it is not yet implemented and wrote " +
		"stacksize 0 into LC_MAIN, so a macOS program kept the 8 MB main-thread stack whatever " +
		"it asked for. The size is now written, for a main executable and a multiple of 4K as " +
		"ld64 requires.",
	before: "def stack_size : Separate<[\"-\"], \"stack_size\">,\n" +
		"    MetaVarName<\"<size>\">,\n" +
		"    HelpText<\"Maximum hex stack size for the main thread in a program. (default is 8MB)\">,\n" +
		"    Flags<[HelpHidden]>,\n" +
		"    Group<grp_main>;\n",
	after: "def stack_size : Separate<[\"-\"], \"stack_size\">,\n" +
		"    MetaVarName<\"<size>\">,\n" +
		"    HelpText<\"Maximum hex stack size for the main thread in a program. (default is 8MB)\">,\n" +
		"    Group<grp_main>;\n",
}, {
	file: "lld/MachO/Config.h",
	reason: "ld64.lld parsed -stack_size, warned that it is not yet implemented and wrote " +
		"stacksize 0 into LC_MAIN, so a macOS program kept the 8 MB main-thread stack whatever " +
		"it asked for. The size is now written, for a main executable and a multiple of 4K as " +
		"ld64 requires.",
	before: "  uint32_t headerPad;\n" +
		"  uint32_t dylibCompatibilityVersion = 0;\n",
	after: "  uint32_t headerPad;\n" +
		"  uint64_t stackSize = 0;\n" +
		"  uint32_t dylibCompatibilityVersion = 0;\n",
}, {
	file: "lld/MachO/Driver.cpp",
	reason: "ld64.lld parsed -stack_size, warned that it is not yet implemented and wrote " +
		"stacksize 0 into LC_MAIN, so a macOS program kept the 8 MB main-thread stack whatever " +
		"it asked for. The size is now written, for a main executable and a multiple of 4K as " +
		"ld64 requires.",
	before: "  config->headerPad = args::getHex(args, OPT_headerpad, /*Default=*/32);\n" +
		"  config->headerPadMaxInstallNames =\n",
	after: "  config->headerPad = args::getHex(args, OPT_headerpad, /*Default=*/32);\n" +
		"  config->stackSize = args::getHex(args, OPT_stack_size, /*Default=*/0);\n" +
		"  if (config->stackSize != 0 && config->outputType != MH_EXECUTE)\n" +
		"    error(\"-stack_size can only be used when linking a main executable\");\n" +
		"  if (config->stackSize % 4096 != 0)\n" +
		"    error(\"-stack_size must be a multiple of 4K\");\n" +
		"  config->headerPadMaxInstallNames =\n",
}, {
	file: "lld/MachO/Writer.cpp",
	reason: "ld64.lld parsed -stack_size, warned that it is not yet implemented and wrote " +
		"stacksize 0 into LC_MAIN, so a macOS program kept the 8 MB main-thread stack whatever " +
		"it asked for. The size is now written, for a main executable and a multiple of 4K as " +
		"ld64 requires.",
	before: "    c->stacksize = 0;\n",
	after: "    c->stacksize = config->stackSize;\n",
}];

export function digitsOnly(text: string): boolean {
	if (text == "") { return false; }
	for (let i: int32 = 0; i < text.length; i += 1) {
		const code = text.charCodeAt(i);
		if (code < 48 || code > 57) { return false; }
	}
	return true;
}

export function configureCommand(
	hostOs: string,
	hostArch: string,
	cmake: string,
	ninja: string,
	source: string,
	build: string,
	prefix: string,
	cache: string,
	tools: SourceTools,
	engineArch: string = "",
): EngineCommand {
	const args = [
		"-G", "Ninja", "-DCMAKE_MAKE_PROGRAM=" + ninja,
		"-S", join(source, "llvm"), "-B", build, "-C", cache,
		"-DCMAKE_C_COMPILER=" + tools.cc,
		"-DCMAKE_CXX_COMPILER=" + tools.cxx,
		"-D" + ENGINE_STAGE + "CMAKE_INSTALL_PREFIX=" + prefix,
	];
	if (tools.linker != "") { args.push("-DLLVM_USE_LINKER=" + tools.linker); }
	if (hostOs == "darwin" || hostOs == "macos") {
		args.push("-D" + ENGINE_STAGE + "LLVM_BUILD_STATIC=OFF");
		for (const stage of ["", INSTRUMENTED_STAGE, ENGINE_STAGE]) {
			args.push("-D" + stage + "CMAKE_OSX_DEPLOYMENT_TARGET=" + MINIMUM_MACOS_VERSION);
		}
		args.push("-D" + ENGINE_STAGE + "COMPILER_RT_SANITIZERS_TO_BUILD=" + DARWIN_SANITIZERS);
		const hostArm = hostArch == "arm64" || hostArch == "aarch64";
		const engineArm = engineArch == "" ? hostArm : engineArch == "arm64" || engineArch == "aarch64";
		const darwinArch = engineArm ? "arm64" : "x86_64";
		if (engineArm != hostArm) {
			args.push("-DLLVM_TARGETS_TO_BUILD=Native;" + (engineArm ? "AArch64" : "X86"));
			args.push("-D" + ENGINE_STAGE + "CMAKE_OSX_ARCHITECTURES=" + darwinArch);
		}
		if (engineArm || engineArm != hostArm) {
			args.push("-D" + ENGINE_STAGE + "DARWIN_osx_ARCHS=" + darwinArch);
			args.push("-D" + ENGINE_STAGE + "DARWIN_osx_BUILTIN_ARCHS=" + darwinArch);
		}
	}
	return { file: cmake, args };
}

export function buildCommand(
	ninja: string,
	build: string,
	jobs: int32,
	nice: string | null,
): Result<EngineCommand, string> {
	if (jobs < 1) {
		return Result.err("--jobs must be at least 1, got " + String(jobs));
	}
	const args = ["-C", build, "-j" + String(jobs), ENGINE_TARGET];
	if (nice == null) { return Result.ok({ file: ninja, args }); }
	return Result.ok({ file: nice, args: ["-n", "10", ninja, ...args] });
}

export function pathWithToolDir(tool: string, path: string, hostOs: string): string {
	const separator = hostOs == "windows" ? ";" : ":";
	return path == "" ? dirname(tool) : dirname(tool) + separator + path;
}

export function hostTool(name: string): Result<string, string> {
	const path = findOnPath(name);
	if (path == "") { return Result.err(name + " is not on PATH"); }
	return Result.ok(path);
}

export function runCommand(command: EngineCommand): Result<void, string> {
	const code = execFile(command.file, command.args);
	if (code != 0) {
		return Result.err(command.file + " " + command.args.join(" ") +
			" failed (rc=" + String(code) + ")");
	}
	return Result.ok(null);
}

export function existingFile(label: string, path: string): Result<string, string> {
	const absolute = try absoluteEnginePath(path);
	if (!isFile(absolute)) {
		return Result.err(label + " " + absolute + " is not a file");
	}
	return Result.ok(absolute);
}

export function refuseExisting(output: string): Result<void, string> {
	const existing = isLinkLike(output);
	if (existing.ok) {
		return Result.err(output + " exists; --output names a new directory");
	}
	if (existing.error.kind != IoErrorKind.NotFound &&
		existing.error.kind != IoErrorKind.NotDirectory) {
		return Result.err(existing.error.message);
	}
	return Result.ok(null);
}

// tar on Windows cannot create the symbolic links the source carries; they are test inputs and
// mlgo-utils scripts the build never reads, which the release bat skips the same way by extracting with 7z.
export function onlySymlinkFailures(errorOutput: string): boolean {
	let failed = false;
	for (const line of errorOutput.split("\n")) {
		if (line == "" || line.endsWith("tar: Exiting with failure status due to previous errors")) { continue; }
		if (!line.contains("tar: ") || !line.contains(": Cannot create symlink to ")) { return false; }
		failed = true;
	}
	return failed;
}

export function tarExtractArgs(tarball: string, dest: string, hostOs: string, gnu: boolean): string[] {
	const args = ["xf", tarball, "-C", dest];
	if (hostOs == "windows" && gnu) { args.push("--force-local"); }
	return args;
}

export function applySourceEdits(source: string, edits: SourceEdit[]): Result<void, string> {
	for (const edit of edits) {
		const path = join(source, edit.file);
		const parts = (try readUtf8File(path)).split(edit.before);
		if (parts.length != 2) {
			return Result.err(path + " has the text of its source edit " +
				String(parts.length - 1) + " times, expected once");
		}
		try writeEngineText(path, parts[0] + edit.after + parts[1]);
	}
	return Result.ok(null);
}

export function sourceEditRecords(
	source: string, edits: SourceEdit[],
): Result<SourceEditRecord[], string> {
	const records: SourceEditRecord[] = [];
	for (const edit of edits) {
		records.push({
			file: edit.file, reason: edit.reason,
			sha256: try sha256File(join(source, edit.file)),
		});
	}
	return Result.ok(records);
}

export function extractTarball(tarball: string, extracted: string): Result<void, string> {
	try engineIo(ensureDir(extracted));
	const tar = try hostTool("tar");
	let gnu = false;
	if (platform == "windows") {
		const version = try captureToolUtf8(tar, ["--version"]);
		gnu = version.output.contains("GNU tar");
	}
	const args = tarExtractArgs(tarball, extracted, platform, gnu);
	if (platform == "windows") {
		const ran = try captureToolUtf8(tar, args);
		if (ran.returnCode != 0 && !onlySymlinkFailures(ran.errorOutput)) {
			return Result.err(tar + " " + args.join(" ") + " failed (rc=" +
				String(ran.returnCode) + "): " + ran.errorOutput);
		}
		return Result.ok(null);
	}
	return runCommand({ file: tar, args });
}

export function extractLlvmSource(
	tarball: string, version: string, work: string,
): Result<string, string> {
	const extracted = join(work, "src");
	try extractTarball(tarball, extracted);
	const source = join(extracted, SOURCE_PREFIX + version + ".src");
	if (!isDir(source)) {
		return Result.err(tarball + " did not extract to " + source);
	}
	try applySourceEdits(source, LLVM_SOURCE_EDITS);
	return Result.ok(source);
}

function stageConfigure(stages: EngineStages, stage: string, settings: string[]): EngineCommand {
	return { file: stages.cmake, args: [
		"-G", "Ninja", "-DCMAKE_MAKE_PROGRAM=" + stages.ninja,
		"-S", join(stages.source, "llvm"), "-B", join(stages.work, stage), ...settings,
	] };
}

function stageNinja(stages: EngineStages, stage: string, targets: string[]): EngineCommand {
	return { file: stages.ninja, args: [
		"-C", join(stages.work, stage), "-j" + String(stages.jobs), ...targets,
	] };
}

function builtWith(host: StageHost, compilers: string, tools: string): string[] {
	return [
		"-DCMAKE_C_COMPILER=" + join(compilers, "clang" + host.exe),
		"-DCMAKE_CXX_COMPILER=" + join(compilers, "clang++" + host.exe),
		"-DCMAKE_RC_COMPILER=" + join(tools, "llvm-rc" + host.exe),
		"-DCMAKE_AR=" + join(tools, "llvm-ar" + host.exe),
		"-DCMAKE_RANLIB=" + join(tools, "llvm-ranlib" + host.exe),
	];
}

function bundleConfig(stages: EngineStages, cpp: boolean, host: StageHost = stages.host): string {
	return join(join(stages.bundle, host.configDir), host.config + (cpp ? ".cxx.cfg" : ".cfg"));
}

export function stageProfile(stages: EngineStages): string {
	return join(stages.work, "profile.profdata");
}

export function engineStagePlan(
	stages: EngineStages, cache: string, output: string,
): EngineStagePlan {
	const host = stages.host;
	const triple = stages.runtimeTriple;
	const bundleBin = join(stages.bundle, "bin");
	const stage0Bin = join(stages.work, "stage0/bin");
	const c = "--no-default-config --config=" + bundleConfig(stages, false);
	const cxx = "--no-default-config --config=" + bundleConfig(stages, true) +
		" --config=" + bundleConfig(stages, false);
	const engine = stages.engine;
	const lto: string[] = engine.thinLto ? ["-DLLVM_ENABLE_LTO=Thin"] : [];
	const stage0Targets = engine.config == host.config ? [] :
		["-DLLVM_TARGETS_TO_BUILD=Native;" + (engine.processor == "aarch64" ? "AArch64" : "X86")];
	const engineSettings = [
		"-DMSC_ENGINE_STAGES=ON", "-C", cache, ...builtWith(host, stage0Bin, stage0Bin),
		"-DCMAKE_INSTALL_PREFIX=" + output,
		"-DCMAKE_C_FLAGS=" + UNTRAINED_FUNCTIONS_QUIET,
		"-DCMAKE_CXX_FLAGS=" + UNTRAINED_FUNCTIONS_QUIET,
		"-DLLVM_PROFDATA_FILE=" + stageProfile(stages), ...lto,
	];
	if (engine.config != host.config) {
		for (const language of ["C", "CXX", "ASM"]) {
			engineSettings.push("-DCMAKE_" + language + "_COMPILER_TARGET=" + engine.defaultTriple);
		}
		for (const setting of [
			"-DCMAKE_SYSTEM_NAME=" + engine.system, "-DCMAKE_SYSTEM_PROCESSOR=" + engine.processor,
			"-DLLVM_HOST_TRIPLE=" + engine.defaultTriple, "-DLLVM_NATIVE_TOOL_DIR=" + stage0Bin,
		]) { engineSettings.push(setting); }
	}
	if (!engine.staticEngine) { engineSettings.push("-DLLVM_BUILD_STATIC=OFF"); }
	return {
		stage0: [
			stageConfigure(stages, "stage0", [
				...WINDOWS_STAGE_FLAGS, ...stage0Targets, "-DLLVM_ENABLE_PROJECTS=clang;lld",
				"-DLLVM_ENABLE_RUNTIMES=compiler-rt",
				"-DLLVM_BUILTIN_TARGETS=" + triple, "-DLLVM_RUNTIME_TARGETS=" + triple,
				...STAGE0_RUNTIME_OFF.map((part: string): string =>
					"-DRUNTIMES_" + triple + "_COMPILER_RT_" + part + "=OFF"),
				...builtWith(host, bundleBin, bundleBin), "-DCMAKE_C_FLAGS=" + c,
				"-DCMAKE_CXX_FLAGS=" + cxx, "-DCMAKE_ASM_FLAGS=" + c, "-DLLVM_USE_LINKER=lld",
			]),
			stageNinja(stages, "stage0", STAGE0_TOOLS),
		],
		stage0Runtimes: stageNinja(stages, "stage0", ["runtimes"]),
		instrument: [
			stageConfigure(stages, "instrument", [
				...WINDOWS_STAGE_FLAGS, ...builtWith(host, stage0Bin, stage0Bin), "-DLLVM_ENABLE_LLD=ON",
				"-DLLVM_ENABLE_PROJECTS=clang", "-DLLVM_BUILD_INSTRUMENTED=IR", ...lto,
			]),
			stageNinja(stages, "instrument", ["clang"]),
		],
		trainConfigure: stageConfigure(stages, "train", [
			...WINDOWS_STAGE_FLAGS, ...builtWith(host, join(stages.work, "instrument/bin"), stage0Bin),
			"-DLLVM_ENABLE_PROJECTS=clang",
		]),
		train: { file: stages.ninja, args: ["-C", join(stages.work, "train"), TRAINING_OBJECT + host.object] },
		engine: [
			stageConfigure(stages, "final", engineSettings),
			stageNinja(stages, "final", [STAGED_ENGINE_TARGET]),
		],
	};
}

export function mergeProfilesCommand(stages: EngineStages, profiles: string[]): EngineCommand {
	return { file: join(stages.work, "stage0/bin/llvm-profdata" + stages.host.exe), args: [
		"merge", "-output=" + stageProfile(stages), ...profiles,
	] };
}

export function stageConfig(
	host: StageHost, bundleText: string, bundleMajor: string, runtime: string, stage0: string, major: string,
): Result<string, string> {
	const bundleResource = host.bundleRoot + "/lib/clang/" + bundleMajor;
	const bundleLinker = host.bundleRoot + "/bin/ld.lld";
	for (const named of [bundleResource, bundleLinker]) {
		if (!bundleText.contains(named)) {
			return Result.err("the bundle's " + host.config + " config names no " + named);
		}
	}
	return Result.ok(bundleText
		.replaceAll(bundleResource, join(stage0, "lib/clang/" + major))
		.replaceAll(bundleLinker, join(stage0, "bin/ld.lld"))
		.replaceAll("<CFGDIR>", runtime));
}

export function stageConfigs(
	stages: EngineStages, bundleText: string, major: string, host: StageHost = stages.host,
): Result<StageConfig[], string> {
	const triple = host.defaultTriple;
	const text = try stageConfig(host, bundleText, stages.bundleMajor,
		dirname(bundleConfig(stages, false, host)), join(stages.work, "stage0"), major);
	return Result.ok([
		{ name: triple + ".cfg", text },
		{ name: triple + "-clang++.cfg",
			text: "@" + bundleConfig(stages, true, host) + "\n@" + triple + ".cfg\n" },
	]);
}

export function configTarget(config: string, text: string): Result<string, string> {
	for (const line of text.split("\n")) {
		if (line.startsWith("-target ")) { return Result.ok(line.slice(8, line.length).trim()); }
	}
	return Result.err(config + " names no -target");
}

export function engineStagesOf(
	hostOs: string, hostArch: string, cmake: string, ninja: string, work: string, bundlePath: string,
	jobs: int32, engineKey: string = "",
): Result<EngineStages, string> {
	const host = hostOs == "windows" ? WINDOWS_STAGE_HOST : LINUX_STAGE_HOST;
	const engine = try engineStageHost(host, engineKey);
	if (hostArch != "amd64" && hostArch != "x86_64") {
		return Result.err("the " + hostOs + " engine stages are written for an x64 host, not " + hostArch);
	}
	if (bundlePath == "") {
		return Result.err("--bundle is required on " + hostOs + ": its clang and C runtime " +
			"build the first stage");
	}
	const bundle = normalize(try absoluteEnginePath(bundlePath));
	if (bundle.contains(" ")) {
		return Result.err("--bundle " + bundle + " has a space, which CMAKE_C_FLAGS cannot carry");
	}
	const stages: EngineStages = {
		cmake: normalize(cmake), ninja: normalize(ninja), source: "", work: normalize(work),
		bundle, bundleMajor: (try readEngineHeader(bundle)).version.split(".")[0],
		host, engine, runtimeTriple: "", jobs,
	};
	for (const tool of BUNDLE_TOOLS) {
		try existingFile("--bundle tool", join(bundle, "bin/" + tool + host.exe));
	}
	const config = try existingFile("--bundle config", bundleConfig(stages, false));
	try existingFile("--bundle config", bundleConfig(stages, true));
	try existingFile("--bundle config", bundleConfig(stages, false, engine));
	try existingFile("--bundle config", bundleConfig(stages, true, engine));
	return Result.ok({ ...stages, runtimeTriple: try configTarget(config, try readUtf8File(config)) });
}

function profileFiles(directory: string): Result<string[], string> {
	const names = readDirNames(directory);
	if (!names.ok) { return Result.err(names.error.message); }
	const profiles: string[] = [];
	for (const name of names.value) {
		if (name.endsWith(PROFILE_SUFFIX)) { profiles.push(join(directory, name)); }
	}
	profiles.sort();
	return Result.ok(profiles);
}

function writeStageConfigs(bin: string, configs: StageConfig[]): Result<void, string> {
	for (const config of configs) {
		try writeEngineText(join(bin, config.name), config.text);
	}
	return Result.ok(null);
}

// Stages after llvm/utils/release/build_llvm_release.bat. The profiles cmake's own compiler
// checks write are dropped before the training compile, as there: they are not representative.
function runEngineStages(
	stages: EngineStages, cache: string, output: string, version: string,
): Result<void, string> {
	const plan = engineStagePlan(stages, normalize(cache), normalize(output));
	const configs = try stageConfigs(stages,
		try readUtf8File(bundleConfig(stages, false)), version.split(".")[0]);
	for (const command of plan.stage0) { try runCommand(command); }
	try writeStageConfigs(join(stages.work, "stage0/bin"), configs);
	if (stages.engine.config != stages.host.config) {
		try writeStageConfigs(join(stages.work, "stage0/bin"), try stageConfigs(stages,
			try readUtf8File(bundleConfig(stages, false, stages.engine)), version.split(".")[0], stages.engine));
	}
	try runCommand(plan.stage0Runtimes);
	for (const command of plan.instrument) { try runCommand(command); }
	try writeStageConfigs(join(stages.work, "instrument/bin"), configs);
	try runCommand(plan.trainConfigure);
	const profileDirectory = join(stages.work, "instrument/profiles");
	for (const stale of try profileFiles(profileDirectory)) { try engineIo(remove(stale)); }
	try runCommand(plan.train);
	const profiles = try profileFiles(profileDirectory);
	if (profiles.length == 0) {
		return Result.err("the training compile wrote no profile into " + profileDirectory);
	}
	try runCommand(mergeProfilesCommand(stages, profiles));
	for (const command of plan.engine) { try runCommand(command); }
	return Result.ok(null);
}

// A Mac builds the engine of either CPU: an x86_64 final stage runs its tools under Rosetta.
export function darwinEngineArch(engineKey: string): Result<string, string> {
	return match (engineKey) {
		"" => Result.ok(""),
		"aarch64-macos" => Result.ok("arm64"),
		"x86_64-macos" => Result.ok("x86_64"),
		_ => Result.err("a Mac makes no engine for " + engineKey),
	};
}

export function stagedHost(hostOs: string): boolean {
	return hostOs == "windows" || hostOs == "linux";
}

export function prepareSourceEngine(
	request: SourceEngineRequest,
): Result<SourceProvenance, string> {
	const tarball = try existingFile("--source-tarball", request.tarball);
	const cache = try existingFile("--cache", request.cache);
	const cmake = try existingFile("--cmake", request.cmake);
	const ninja = try existingFile("--ninja", request.ninja);
	const work = try absoluteEnginePath(request.work);
	const output = try absoluteEnginePath(request.output);
	const version = LLVM_PROJECT.version;
	try refuseExisting(output);
	const staged = stagedHost(platform);
	if (!staged && request.bundle != "") {
		return Result.err("--bundle builds the first stage on Windows and Linux only; here --cc and --cxx do");
	}
	const engineArch = staged ? "" : try darwinEngineArch(request.engineHost);
	const nice = staged ? null : try hostTool("nice");
	const build = join(work, "build");
	const install = try buildCommand(ninja, build, request.jobs, nice);
	try verifyPinned(LLVM_PROJECT, tarball);
	const stages = staged ?
		try engineStagesOf(platform, arch, cmake, ninja, work, request.bundle, request.jobs,
			request.engineHost) : null;
	const source = try extractLlvmSource(tarball, version, work);
	env.set("PATH", pathWithToolDir(ninja, env.get("PATH") ?? "", platform));
	if (stages != null) {
		try runEngineStages({ ...stages, source: normalize(source) }, cache, output, version);
	} else {
		try runCommand(configureCommand(platform, arch, cmake, ninja, source, build,
			output, cache, request.tools, engineArch));
		try runCommand(install);
	}
	const record: SourceProvenance = {
		cacheFile: basename(cache),
		cacheSha256: try sha256File(cache),
		llvmVersion: version,
		sourceEdits: try sourceEditRecords(source, LLVM_SOURCE_EDITS),
		sourceSha256: LLVM_PROJECT.sha256,
		sourceTarball: basename(tarball),
	};
	try writeEngineText(join(output, "PROVENANCE.json"),
		stringifyPretty(jsonValueOf(record), 2) + "\n");
	return Result.ok(record);
}
