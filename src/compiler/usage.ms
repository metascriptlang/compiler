// MetaScript Compiler CLI — Version and usage display

import { bold, cyan, yellow, dim, green } from "../utils/color";

export const VERSION = "0.4.0";

export function printUsage(): void {
	console.log("");
	console.log(bold("Metascript Compiler") + " " + dim("(msc)") + " " + green("v" + VERSION));
	console.log("");
	console.log(yellow("USAGE:"));
	console.log("  msc " + dim("[COMMAND]") + " <file.ms> " + dim("[OPTIONS]"));
	console.log("");
	console.log(yellow("COMMANDS:"));
	console.log("  " + cyan("build") + "                 Build project (reads build.ms)");
	console.log("  " + cyan("build") + " <file>          Build from explicit entry point");
	console.log("  " + cyan("run") + " <file>            Build and run");
	console.log("  " + cyan("test") + " <file>           Run tests");
	console.log("  " + cyan("check") + " <file>          Type check only (no codegen)");
	console.log("  " + cyan("fmt") + " <path>…          Format files, and the source files under directories " + dim("(--check lists the unformatted and fails; --exclude <path>)"));
	console.log("  " + cyan("init") + " [name]            Create new project");
	console.log("  " + cyan("clean") + "                 Remove build artifacts");
	console.log("  " + cyan("lsp") + "                   Start language server");
	console.log("  " + cyan("upgrade") + "               Upgrade msc to the latest release");
	console.log("  " + cyan("cc") + ", " + cyan("c++") + ", " + cyan("ar") + "           Run the prepared toolchain's clang, clang++ or llvm-ar " + dim("(target by --os, --cpu, --abi; other arguments pass through)"));
	console.log("");
	console.log(yellow("PACKAGE MANAGER:"));
	console.log("  " + cyan("add") + " <name>@<ver>     Add a dependency (registry / file: / git:)");
	console.log("  " + cyan("remove") + " <name>        Remove a dependency " + dim("(-g <name>: remove a global install)"));
	console.log("  " + cyan("install") + "              Install locked dependencies " + dim("(-g <pkg>: install its commands globally)"));
	console.log("  " + cyan("publish") + "              Publish current package to registry");
	console.log("  " + cyan("login") + "                Authenticate with the registry (GitHub)");
	console.log("  " + cyan("logout") + "               Remove stored credentials");
	console.log("  " + cyan("whoami") + "               Print current user " + dim("(--json for full user object)"));
	console.log("  " + cyan("x") + " <command>          Run a command a dependency declares " + dim("(no args: list them)"));
	console.log("");
	console.log(yellow("VISIBILITY/DEBUGGING:"));
	console.log("  " + cyan("dump-tokens") + " <file>    Show tokenization output");
	console.log("  " + cyan("dump-ast") + " <file>       Show parsed AST");
	console.log("  " + cyan("pipeline") + " <file>       Show compilation pipeline stages");
	console.log("");
	console.log(yellow("OPTIONS:"));
	console.log("  " + cyan("-h") + ", " + cyan("--help") + "            Display this help");
	console.log("  " + cyan("-v") + ", " + cyan("--version") + "         Show version");
	console.log("  " + cyan("--target") + "=<c|js>       Target backend " + dim("(default: c)"));
	console.log("  " + cyan("--os") + "=<os>             Target OS " +
		dim("(bare|solana|wasm|emcc|linux|macos|windows|ios|android; default: host)"));
	console.log("  " + cyan("--cpu") + "=<cpu>           Target CPU " +
		dim("(x86_64|arm64|wasm32; default: host, where the prepared toolchain and zig cc build for this machine's own CPU model: name the CPU for a program that runs on other machines)"));
	console.log("  " + cyan("--abi") + "=<abi>           libc of a linux target " + dim("(gnu|musl; default: gnu; musl links statically)"));
	console.log("  " + cyan("--output") + "=<file>       Output file path");
	console.log("  " + cyan("-t") + ", " + cyan("--time") + "            Show compilation timing");
	console.log("  " + cyan("--verbose") + "             Verbose phase output");
	console.log("  " + cyan("--error-max") + "=<N>       Stop after N errors " + dim("(0 = all)"));
	console.log("  " + cyan("--colors") + "=<on|off>     Force color output on/off");
	console.log("  " + cyan("--no-color") + "            Disable color output");
	console.log("  " + cyan("--release") + "             Optimize for speed " + dim("(-O2)"));
	console.log("  " + cyan("--danger") + "              Maximum optimization " + dim("(-O3, +LTO where the toolchain can link it)"));
	console.log("  " + cyan("--cc") + "=<clang|gcc|zig|bundle|path> C compiler " +
		dim("(default: the prepared LLVM bundle; a target it does not carry is refused, zig only when named)"));
	console.log("  " + cyan("--strip") + "               Strip symbols from binary " + dim("(a Linux build also drops its unwind tables: no debugger backtrace; --os=solana always strips the program; --strip also drops its .debug copy)"));
	console.log("  " + cyan("--mm") + "=<mode>           Memory management " + dim("(drc|manual|none; solana defaults to manual)"));
	console.log("  " + cyan("--sanitize") + "=<mode>    Enable sanitizer " + dim("(address|undefined|thread)"));
	console.log("  " + cyan("--wasm-placement") + "=<on|off>  js: send " + cyan("@wasm") + " functions to wasm " + dim("(default: on; off builds them as js)"));
	console.log("  " + cyan("--passC") + "=<flags>      Extra C compiler flags");
	console.log("  " + cyan("--passL") + "=<flags>      Extra linker flags");
	console.log("  " + cyan("--link") + "=<file>        Link a file as @link does " + dim("(relative to the cwd)"));
	console.log("  " + cyan("--emit") + "=c             Emit C source only " + dim("(no compile/link)"));
	console.log("  " + cyan("--cache-dir") + "=<path>    Local cache (or --cache-dir <path>)");
	console.log("  " + cyan("--global-cache-dir") + "=<path>  Shared build cache root");
	console.log("  " + cyan("--global-cache") + "          Enable shared build cache (default)");
	console.log("  " + cyan("--no-global-cache") + "       Disable shared build cache");
	console.log("  " + cyan("--gendeps") + "             Write .deps file with module paths");
	console.log("  " + cyan("--depfile") + "=<path>      build, test: write the files the build read, as a make rule");
	console.log("  " + cyan("--summary") + "=<mode>      build graph: what the end of the build lists " + dim("(all|new|failures|line|none; default failures)"));
	console.log("  " + cyan("--search-prefix") + " <dir>   build graph: a prefix findProgram() searches in bin/ and compile nodes take include/ and lib/ from " + dim("(repeatable)"));
	console.log("  " + cyan("--sysroot") + " <dir>        build graph: the system root compile nodes pass to the C compiler and linker");
	console.log("  " + cyan("-fsys") + "=<name>, " + cyan("-fno-sys") + "=<name>  build graph: use or refuse the system's copy of a library build.ms declares with systemIntegrationOption()");
	console.log("  " + cyan("-fqemu") + ", " + cyan("-fwine") + ", " + cyan("-fwasmtime") + ", " + cyan("-fdarling") + "  build graph: run a binary built for another target through that emulator " + dim("(-fno-<name> turns one off)"));
	console.log("  " + cyan("--libc-runtimes") + " <dir>   build graph: the <arch>-linux-<abi> directories -fqemu hands qemu as -L for a dynamically linked linux binary");
	console.log("  " + cyan("--hcr") + "                 Build hot-reloadable module images " + dim("(docs/HCR.md)"));
	console.log("                        run --hcr: build, launch under a host, rebuild and reload on every save");
	console.log("  " + cyan("--watch") + "               With --hcr: rebuild on every source save, keeping unchanged modules warm");
	console.log("  " + cyan("--watch") + "               msc build <node>: keep running, rebuild the nodes whose inputs change " + dim("(summary defaults to line)"));
	console.log("  " + cyan("--debounce") + "=<ms>        With --watch on a build.ms node: quiet time after a change before rebuilding " + dim("(default 50)"));
	console.log("  " + cyan("-f") + ", " + cyan("--force") + "           Force full rebuild");
	console.log("  " + cyan("--tests-in-dir") + "        test: only the tests of modules under the entry's directory");
	console.log("  " + cyan("--tests-shard") + "=<i>/<n>  test: only every n-th tested module, starting at i");
	console.log("");
	console.log(yellow("EXAMPLES:"));
	console.log("  msc build hello.ms                      " + dim("# Build single file to C"));
	console.log("  msc build                               " + dim("# Build project using build.ms"));
	console.log("  msc build --target=js main.ms           " + dim("# Build to JavaScript"));
	console.log("  msc run fibonacci.ms                    " + dim("# Build and run"));
	console.log("  msc test src/index.ms                   " + dim("# Run tests"));
	console.log("  msc check src/index.ms                  " + dim("# Type check only"));
	console.log("  msc dump-ast hello.ms                   " + dim("# Show AST"));
	console.log("");
}
