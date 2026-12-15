import { arch, argv, cwd, env, pid, platform, exit, spawn, ChildStream, ProcessErrorKind } from "std/process";
import { appendFile, ensureDir, exists, mkdirExclusive, readFile, readDir, removeAll } from "std/fs";
import { basename, join } from "std/fs/path";

// msc run tools/managedToolchain/platformMatrix.ms build --out=<dir> --host=<name> --hostTarget=<target> [--bundle=<dir>] [--targets=a,b] [--consumers=x,y] [--compilers=zig,bundle] [--debuggerPath=<dir put first on PATH for lldb/gdb>]
// msc run tools/managedToolchain/platformMatrix.ms run --out=<dir with art/ and cells.tsv> --host=<name> --hostTarget=<target>
// msc run tools/managedToolchain/platformMatrix.ms summary --out=<dir of *.tsv>

struct Target {
	name: string;
	os: string;
	cpu: string;
	exe: string;
	lib: string;
	abi: string;
}

struct Consumer {
	name: string;
	source: string;
	flags: string;
	kind: string;
	expect: string;
	code: int32;
	report: string;
}

struct Captured {
	code: int64;
	out: string;
	err: string;
	timedOut: boolean;
	seconds: float64;
}

const TARGETS: Target[] = [
	{ name: "macos-arm64", os: "macos", cpu: "arm64", exe: "", lib: "dylib", abi: "" },
	{ name: "macos-x64", os: "macos", cpu: "amd64", exe: "", lib: "dylib", abi: "" },
	{ name: "linux-glibc-x86_64", os: "linux", cpu: "amd64", exe: "", lib: "so", abi: "" },
	{ name: "linux-glibc-arm64", os: "linux", cpu: "arm64", exe: "", lib: "so", abi: "" },
	{ name: "linux-musl-x86_64", os: "linux", cpu: "amd64", exe: "", lib: "so", abi: "musl" },
	{ name: "linux-musl-arm64", os: "linux", cpu: "arm64", exe: "", lib: "so", abi: "musl" },
	{ name: "windows-x64", os: "windows", cpu: "amd64", exe: ".exe", lib: "dll", abi: "" },
	{ name: "windows-arm64", os: "windows", cpu: "arm64", exe: ".exe", lib: "dll", abi: "" },
	{ name: "wasm32-wasi", os: "wasm", cpu: "", exe: ".wasm", lib: "", abi: "" },
];

const HELLO = "matrix-hello 42";
const CRYPTO = "matrix-crypto ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad 11a25e88658143a853d280bf77f81ff3 6e9ef29b75fffc5b7abae527d58fdadb2fe42e7219011976917343065f58ed4a";
const THREADS = "matrix-threads 699103 498503 297903";

const CONSUMERS: Consumer[] = [
	{ name: "hello", source: "hello.ms", flags: "", kind: "exe", expect: HELLO, code: 3, report: "" },
	{ name: "threads", source: "threads.ms", flags: "", kind: "exe", expect: THREADS, code: 0, report: "" },
	{ name: "crypto", source: "crypto.ms", flags: "", kind: "exe", expect: CRYPTO, code: 0, report: "" },
	{ name: "cCompanion", source: "cCompanion.ms", flags: "", kind: "exe", expect: "matrix-c 1428", code: 0, report: "" },
	{ name: "cppCompanion", source: "cppCompanion.ms", flags: "", kind: "exe", expect: "matrix-cpp 48", code: 0, report: "" },
	{ name: "cppGnuName", source: "cppCompanion.ms", flags: "--passL=-lstdc++", kind: "exe", expect: "matrix-cpp 48", code: 0, report: "" },
	{ name: "objcCompanion", source: "objcCompanion.ms", flags: "", kind: "exe", expect: "matrix-objc 8", code: 0, report: "" },
	{ name: "objcRelease", source: "objcCompanion.ms", flags: "--release", kind: "exe", expect: "matrix-objc 8", code: 0, report: "" },
	{ name: "sharedLibrary", source: "sharedLibrary.ms", flags: "--app=lib", kind: "lib", expect: "matrix-lib 42\nmatrix-loader 42", code: 0, report: "" },
	{ name: "debugLine", source: "debugLine.ms", flags: "", kind: "debug", expect: "matrix-debug 41", code: 0, report: "" },
	{ name: "helloRelease", source: "hello.ms", flags: "--release", kind: "exe", expect: HELLO, code: 3, report: "" },
	{ name: "cryptoRelease", source: "crypto.ms", flags: "--release", kind: "exe", expect: CRYPTO, code: 0, report: "" },
	{ name: "cryptoDanger", source: "crypto.ms", flags: "--danger", kind: "exe", expect: CRYPTO, code: 0, report: "" },
	{ name: "cryptoLtoFull", source: "crypto.ms", flags: "--danger --lto=full", kind: "exe", expect: CRYPTO, code: 0, report: "" },
	{ name: "sanAddress", source: "cCompanion.ms", flags: "--sanitize=address", kind: "exe", expect: "matrix-c 1428", code: 0, report: "" },
	{ name: "sanUndefined", source: "cCompanion.ms", flags: "--sanitize=undefined", kind: "exe", expect: "matrix-c 1428", code: 0, report: "" },
	{ name: "sanThread", source: "threads.ms", flags: "--sanitize=thread", kind: "exe", expect: THREADS, code: 0, report: "" },
	{ name: "ubsanDefault", source: "ubsanCompanion.ms", flags: "", kind: "exe", expect: "", code: 0, report: "overflow" },
	{ name: "ubsanSan", source: "ubsanCompanion.ms", flags: "--sanitize=undefined", kind: "exe", expect: "", code: 0, report: "overflow" },
	{ name: "ubsanRelease", source: "ubsanCompanion.ms", flags: "--release", kind: "exe", expect: "matrix-ub *", code: 0, report: "" },
	{ name: "stackSmash", source: "stackSmash.ms", flags: "", kind: "smash", expect: "", code: 0, report: "" },
	{ name: "stackSmashOff", source: "stackSmash.ms", flags: "--passC=-fno-stack-protector", kind: "exe", expect: "matrix-smash 65*", code: 0, report: "" },
	{ name: "hcr", source: "hcr.ms", flags: "--hcr", kind: "hcr", expect: "matrix-hcr 42", code: 0, report: "" },
	{ name: "libraryOrder", source: "hello.ms", flags: "--passL=-Wl,--no-as-needed --passL=-lutil", kind: "order", expect: "libutil.so.1 libc.so.6", code: 0, report: "" },
	{ name: "libraryOrderShared", source: "sharedLibrary.ms", flags: "--app=lib --passL=-Wl,--no-as-needed --passL=-lutil", kind: "orderLib", expect: "libutil.so.1 libc.so.6", code: 0, report: "" },
];

const BUILD_LIMIT_MS = 1500000;
const RUN_LIMIT_MS = 120000;
const WASI_RUNNER = "const {WASI}=require('node:wasi');const fs=require('fs');const w=new WASI({version:'preview1',args:['x'],env:{},returnOnExit:true});WebAssembly.instantiate(fs.readFileSync(process.argv[1]),w.getImportObject()).then(m=>{process.exitCode=w.start(m.instance);});";
const LIB_LOADER = "import ctypes,sys;l=ctypes.CDLL(sys.argv[1]);print('matrix-loader',l.matrixLibraryValue())";

function capture(file: string, args: string[], limitMs: int32): Captured {
	const started = performance.now();
	const child = spawn(file, args);
	if (!child.ok) {
		return { code: -1, out: "", err: child.error.message, timedOut: false, seconds: 0 };
	}
	const proc = child.value;
	proc.closeStdin();
	let out = "";
	let err = "";
	let outEnded = false;
	let errEnded = false;
	let timedOut = false;
	while ((!outEnded || !errEnded) && !timedOut) {
		if (performance.now() - started > limitMs) { timedOut = true; break; }
		if (!outEnded) {
			const got = proc.read(ChildStream.Stdout, 20);
			if (got.ok) { out += got.value.data; outEnded = got.value.ended; }
			else if (got.error.kind != ProcessErrorKind.Timeout && got.error.kind != ProcessErrorKind.OutputOverflow) { outEnded = true; }
		}
		if (!errEnded) {
			const got = proc.read(ChildStream.Stderr, 20);
			if (got.ok) { err += got.value.data; errEnded = got.value.ended; }
			else if (got.error.kind != ProcessErrorKind.Timeout && got.error.kind != ProcessErrorKind.OutputOverflow) { errEnded = true; }
		}
	}
	if (timedOut) { proc.kill(); }
	let status = proc.wait(20);
	let spins = 0;
	while (!status.ok && status.error.kind == ProcessErrorKind.Timeout && spins < 500) {
		status = proc.wait(20);
		spins += 1;
	}
	proc.close();
	const seconds = (performance.now() - started) / 1000;
	if (!status.ok) { return { code: -2, out, err, timedOut, seconds }; }
	const code = status.value.signal != 0 ? -(status.value.signal as int64) : (status.value.code as int64);
	return { code, out, err, timedOut, seconds };
}

function options(): Record<string, string> {
	const found: Record<string, string> = {};
	for (const arg of argv.slice(2)) {
		if (!arg.startsWith("--")) { continue; }
		const at = arg.indexOf("=");
		if (at < 0) { found[arg.slice(2, arg.length)] = "true"; }
		else { found[arg.slice(2, at)] = arg.slice(at + 1, arg.length); }
	}
	return found;
}

function mscPath(): string {
	const chosen = env.get("MSC") ?? "";
	if (chosen != "") { return chosen; }
	const home = env.get("HOME") ?? env.get("USERPROFILE") ?? "";
	return `${home}/.metascript/bin/msc${platform == "windows" ? ".exe" : ""}`;
}

function oneLine(text: string, limit: int32): string {
	const flat = text.trim()
		.split("\n").join("\\n")
		.split("\r").join("")
		.split("\t").join(" ");
	return flat.length > limit ? flat.slice(0, limit) : flat;
}

function firstError(text: string): string {
	const lines = text.split("\n");
	for (const line of lines) {
		if (line.contains("link failed") || line.contains("compile failed") || line.contains("(exit")) { continue; }
		if (line.contains("error") || line.contains("Error") || line.contains("undefined") || line.contains("cannot")) { return oneLine(line, 220); }
	}
	for (const line of lines) { if (line.contains("error")) { return oneLine(line, 220); } }
	const tail = text.trim().split("\n");
	return oneLine(tail.length > 0 ? tail[tail.length - 1] : "", 220);
}

function listOption(value: string): string[] {
	if (value == "") { return []; }
	return value.split(",");
}

function note(path: string, fields: string[]): void {
	const wrote = appendFile(path, fields.join("\t") + "\n");
	if (!wrote.ok) { throw new Error(`cannot write ${path}`); }
}

function namedRefusal(compiler: string, text: string): string {
	if (text.contains("is not available on wasm")) { return "msc refuses: a wasm build links no sanitizer runtime"; }
	if (compiler != "bundle") { return ""; }
	if (text.contains("is not installed in")) { return "bundle refuses: its runtime for this target is not installed"; }
	if (text.contains("built for that CPU, which only the bundle of such a Mac carries")) { return "bundle refuses: a macOS sanitizer dylib exists for the building Mac's own CPU (zig has no ASan; its TSan and UBSan are found through an rpath into its cache)"; }
	if (text.contains("is not available on windows")) { return "bundle refuses: mingw has no ASan or TSan runtime (zig fails it as well)"; }
	if (text.contains("--sanitize=address on linux needs")) { return "bundle refuses: its glibc runtime has no ASan library (zig fails it at link as well)"; }
	if (text.contains("is not available on linux-musl")) { return "bundle refuses: ASan and TSan need a dynamic executable and musl builds are static (zig fails ASan at link, TSan when run)"; }
	return "";
}

function runnerFor(hostTarget: string, target: string, kind: string): string {
	if (target == hostTarget) { return "native"; }
	if (kind != "lib" && hostTarget == "linux-glibc-x86_64" && target == "linux-musl-x86_64") { return "native"; }
	if (kind != "lib" && hostTarget == "linux-glibc-arm64" && target == "linux-musl-arm64") { return "native"; }
	if (hostTarget == "macos-arm64" && target == "macos-x64") { return "rosetta"; }
	if (target == "wasm32-wasi" && capture("node", ["--version"], 60000).code == 0) { return "wasi"; }
	return "";
}

function runnerReason(hostTarget: string, target: string, kind: string): string {
	if (kind == "lib" && target.startsWith("linux-musl")) { return "built, not run (the loader is a glibc python)"; }
	if (target == "wasm32-wasi") { return `built, not run (no node on ${hostTarget})`; }
	return `built, not run (not runnable on ${hostTarget})`;
}

function present(path: string, needle: string): boolean {
	const found = capture("grep", ["-a", "-c", needle, path], 60000);
	return found.code == 0;
}

function debugKind(artifact: string, target: string): string {
	if (target.startsWith("macos")) {
		if (exists(artifact + ".dSYM")) { return "dSYM"; }
		const table = capture("nm", ["-pa", artifact], 60000);
		if (table.code == 0 && table.out.contains(" OSO ")) { return "debug-map-only (no dSYM)"; }
		return "none";
	}
	if (target.startsWith("windows") && exists(artifact.slice(0, artifact.length - 4) + ".pdb")) { return present(artifact, "RSDS") ? "CodeView+pdb" : "pdb file, exe without RSDS"; }
	if (present(artifact, "\\.debug_info")) { return "DWARF"; }
	return "none";
}

function gdbStopped(text: string): boolean {
	return text.contains("Breakpoint 1, ") || text.contains("Breakpoint 1.1, ");
}

test "gdb stops identify single and multiple breakpoint locations" {
	assert gdbStopped("Breakpoint 1, probe () at debugLine.ms:3");
	assert gdbStopped("Breakpoint 1.1, probe () at debugLine.ms:3");
}

test "a breakpoint declaration or another breakpoint is not the stop" {
	assert !gdbStopped("Breakpoint 1 at 0x1234: file debugLine.ms, line 3.");
	assert !gdbStopped("Breakpoint 2, probe () at debugLine.ms:3");
}

function debugSourceLine(text: string): boolean {
	for (const line of text.split("\n")) {
		const at = line.lastIndexOf(" at ");
		if (at < 0) { continue; }
		const path = line.slice(at + 4, line.length).replaceAll("\\", "/");
		const fields = basename(path).split(":");
		if (fields.length > 1 && fields[0] == "debugLine.ms" &&
			fields[1].trim().split(" ")[0] == "3") {
			return true;
		}
	}
	return false;
}

test "debugger source locations accept path prefixes and columns" {
	for (const path of [
		"debugLine.ms",
		"tools/managedToolchain/matrix/debugLine.ms",
		"/tmp/a b/debugLine.ms",
		"C:\\work\\debugLine.ms",
	]) {
		assert debugSourceLine(`frame at ${path}:3`);
		assert debugSourceLine(`frame at ${path}:3:7`);
	}
}

test "debugger source locations reject another file or line" {
	for (const text of [
		"frame at debugLine.ms:30",
		"frame at /tmp/debugLine.ms:2",
		"frame at notdebugLine.ms:3",
		"file debugLine.ms, line 3",
	]) {
		assert !debugSourceLine(text);
	}
}

function debuggerStop(artifact: string, target: string): string {
	const lldb = ["--batch", "-o", "b debugLine.ms:3", "-o", "run", "-o", "process status", "-o", "frame info", "-o", "quit", artifact];
	const gdb = ["-batch", "-ex", "break debugLine.ms:3", "-ex", "run", "-ex", "frame", artifact];
	const order = target.startsWith("linux") ? ["gdb", "lldb"] : ["lldb", "gdb"];
	let verdict = "no debugger on host";
	for (const name of order) {
		if (capture(name, ["--version"], 60000).code != 0) { continue; }
		const ran = capture(name, name == "gdb" ? gdb : lldb, 120000);
		const text = ran.out + ran.err;
		const stopped = debugSourceLine(text) && (name == "gdb" ? gdbStopped(text) : text.contains("stop reason = breakpoint"));
		if (stopped) { return `${name}: stopped at debugLine.ms:3`; }
		verdict = `${name}: no stop at debugLine.ms:3: ${oneLine(text, 200)}`;
	}
	return verdict;
}

const wasiNodeArgs: string[] = [];

function runWasi(artifact: string): Captured {
	if (wasiNodeArgs.length == 0) {
		const flags = capture("node", ["--v8-options"], RUN_LIMIT_MS);
		if (flags.out.contains("default: --no-experimental-wasm-exnref")) {
			wasiNodeArgs.push("--experimental-wasm-exnref");
		}
		wasiNodeArgs.push("-e");
		wasiNodeArgs.push(WASI_RUNNER);
	}
	return capture("node", [...wasiNodeArgs, artifact], RUN_LIMIT_MS);
}

function runArtifact(
	this consumer: Consumer,
	artifact: string,
	runner: string,
): Captured {
	if (consumer.kind == "lib") {
		if (runner == "rosetta") { return capture("arch", ["-x86_64", "/usr/bin/python3", "-I", "-c", LIB_LOADER, artifact], RUN_LIMIT_MS); }
		return capture(platform == "windows" ? "python" : "python3", ["-I", "-c", LIB_LOADER, artifact], RUN_LIMIT_MS);
	}
	if (runner == "wasi") { return runWasi(artifact); }
	if (runner == "rosetta") { return capture("arch", ["-x86_64", artifact], RUN_LIMIT_MS); }
	return capture(artifact, [], RUN_LIMIT_MS);
}

function runCell(results: string, host: string, consumer: Consumer, target: string, compiler: string, artifact: string, runner: string): void {
	const ran = consumer.runArtifact(artifact, runner);
	const observed = `rc=${ran.code} out=${oneLine(ran.out, 200)}`;
	if (ran.timedOut) {
		note(results, [consumer.name, target, compiler, "run", host, "FAIL", String(ran.seconds), observed, "timeout"]);
		return;
	}
	const reported = ran.out + ran.err;
	const printed = consumer.expect.endsWith("*") ? ran.out.startsWith(consumer.expect.slice(0, consumer.expect.length - 1)) : ran.out.trim() == consumer.expect;
	const good = consumer.kind == "smash" ? ran.code != 0 && !ran.out.contains("survived") : consumer.report != "" ? ran.code != 0 && (reported.contains(consumer.report)) : ran.code == consumer.code && printed;
	const detail = consumer.report != "" ? `${observed}; stderr: ${oneLine(ran.err, 160)}` : observed;
	const why = good ? "" : `expected rc=${consumer.code} out=${consumer.expect}; stderr: ${oneLine(ran.err, 160)}`;
	note(results, [consumer.name, target, compiler, "run", host, good ? "ok" : "FAIL", String(ran.seconds), detail, why]);
	if (consumer.kind == "debug" && runner == "native") {
		note(results, [consumer.name, target, compiler, "debug", host, "info", "0", debugKind(artifact, target), ""]);
		const stop = debuggerStop(artifact, target);
		note(results, [consumer.name, target, compiler, "debugstop", host, stop.contains("stopped at") ? "ok" : stop == "no debugger on host" ? "n/a" : "FAIL", "0", stop, ""]);
	}
}

function neededLibraries(artifact: string, bundle: string): string[] | null {
	const reader = bundle != "" && exists(join(bundle, "bin/llvm-readelf")) ? join(bundle, "bin/llvm-readelf") : "readelf";
	const read = capture(reader, ["-d", artifact], 60000);
	if (read.code != 0) { return null; }
	const needed: string[] = [];
	for (const line of read.out.split("\n")) {
		const open = line.indexOf("[");
		const close = line.lastIndexOf("]");
		if (line.contains("(NEEDED)") && open >= 0 && close > open) { needed.push(line.slice(open + 1, close)); }
	}
	return needed;
}

function orderCell(results: string, host: string, bundle: string, consumer: Consumer, target: string, compiler: string, artifact: string): void {
	const needed = neededLibraries(artifact, bundle);
	if (needed == null) {
		note(results, [consumer.name, target, compiler, "run", host, "n/a", "0", "", "no readelf on host"]);
		return;
	}
	const order = consumer.expect.split(" ");
	const first = needed.indexOf(order[0]);
	const good = first >= 0 && first < needed.indexOf(order[1]);
	note(results, [consumer.name, target, compiler, "run", host, good ? "ok" : "FAIL", "0", `needed=${needed.join(",")}`, good ? "" : `expected ${order[0]} before ${order[1]}`]);
}

function buildCell(out: string, results: string, cells: string, host: string, hostTarget: string, bundle: string, consumer: Consumer, target: Target, compiler: string): void {
	const ordering = consumer.kind == "order" || consumer.kind == "orderLib";
	if (ordering && (target.os != "linux" || target.abi != "")) {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "the order of needed libraries is read on glibc Linux"]);
		return;
	}
	if (consumer.kind == "lib" && target.lib == "") {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "no shared library on wasm32-wasi"]);
		return;
	}
	if (consumer.source == "objcCompanion.ms" && target.os != "macos") {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "Objective-C and Foundation are a macOS target's"]);
		return;
	}
	if (consumer.source == "objcCompanion.ms" && !hostTarget.startsWith("macos")) {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "Foundation comes from the Xcode SDK of a Mac; the pinned macOS headers hold libc alone, as zig's do"]);
		return;
	}
	if (consumer.name == "cppGnuName" && target.os == "wasm" && compiler == "zig") {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "cppCompanion tests zig's WASI C++ runtime"]);
		return;
	}
	if ((consumer.name == "ubsanDefault" || consumer.name == "stackSmash") && target.os == "wasm") {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "a wasm build is forced to release, with zig as well"]);
		return;
	}
	if (compiler == "bundle" && (bundle == "" || !exists(bundle))) {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", bundle == "" ? "no --bundle given for this host" : `no bundle at ${bundle}`]);
		return;
	}
	if (consumer.kind == "hcr" && target.name != hostTarget) {
		note(results, [consumer.name, target.name, compiler, "build", host, "n/a", "0", "", "hcr runs on its own host only"]);
		return;
	}
	const native = target.name == hostTarget;
	const ext = consumer.kind == "lib" || consumer.kind == "orderLib" ? "." + target.lib : target.exe;
	const dir = `${out}/art/${target.name}/${compiler}`;
	ensureDir(dir);
	const artifact = join(dir, consumer.name + ext);
	const sourcePath = `${cwd()}/tools/managedToolchain/matrix/${consumer.source}`;
	const args: string[] = [consumer.kind == "hcr" ? "run" : "build"];
	for (const flag of consumer.flags.split(" ")) { if (flag != "") { args.push(flag); } }
	if (!native) {
		args.push(`--os=${target.os}`);
		if (target.cpu != "") { args.push(`--cpu=${target.cpu}`); }
		if (target.abi != "") { args.push(`--abi=${target.abi}`); }
	}
	if (compiler == "zig") { args.push("--cc=zig"); env.delete("MSC_NATIVE_TOOLCHAIN"); }
	else { env.set("MSC_NATIVE_TOOLCHAIN", bundle); }
	args.push(sourcePath);
	if (consumer.kind != "hcr") { args.push(`--output=${artifact}`); }
	const msc = mscPath();
	const built = capture(msc, args, BUILD_LIMIT_MS);
	if (consumer.kind == "hcr") {
		const good = built.code == consumer.code && built.out.contains(consumer.expect);
		note(results, [consumer.name, target.name, compiler, "run", host, good ? "ok" : "FAIL", String(built.seconds), `rc=${built.code} out=${oneLine(built.out, 200)}`, good ? "" : firstError(built.err + built.out)]);
		return;
	}
	if (built.code != 0 || !exists(artifact)) {
		const refused = namedRefusal(compiler, built.err + built.out);
		if (refused != "") {
			note(results, [consumer.name, target.name, compiler, "build", host, "n/a", String(built.seconds), "", refused]);
			return;
		}
		note(results, [consumer.name, target.name, compiler, "build", host, "FAIL", String(built.seconds), "", built.timedOut ? "timeout" : firstError(built.err + built.out)]);
		return;
	}
	note(results, [consumer.name, target.name, compiler, "build", host, "ok", String(built.seconds), "", ""]);
	if (ordering) {
		orderCell(results, host, compiler == "bundle" ? bundle : "", consumer, target.name, compiler, artifact);
		return;
	}
	note(cells, [consumer.name, target.name, compiler, `art/${target.name}/${compiler}/${consumer.name}${ext}`]);
	const runner = runnerFor(hostTarget, target.name, consumer.kind);
	if (runner == "") {
		note(results, [consumer.name, target.name, compiler, "run", host, "n/a", "0", "", runnerReason(hostTarget, target.name, consumer.kind)]);
		return;
	}
	runCell(results, host, consumer, target.name, compiler, artifact, runner);
}

function coldCell(out: string, results: string, host: string, hostTarget: string, bundle: string, target: Target, compiler: string): void {
	if (compiler == "bundle" && (bundle == "" || !exists(bundle))) { return; }
	const cache = `${out}/cold/${target.name}/${compiler}`;
	removeAll(cache);
	ensureDir(cache);
	const artifact = join(cache, "helloCold" + target.exe);
	const args: string[] = ["build", `${cwd()}/tools/managedToolchain/matrix/hello.ms`, `--output=${artifact}`, `--cache-dir=${cache}`, "--no-global-cache", "--force"];
	if (target.name != hostTarget) {
		args.push(`--os=${target.os}`);
		if (target.cpu != "") { args.push(`--cpu=${target.cpu}`); }
		if (target.abi != "") { args.push(`--abi=${target.abi}`); }
	}
	if (compiler == "zig") { args.push("--cc=zig"); env.delete("MSC_NATIVE_TOOLCHAIN"); }
	else { env.set("MSC_NATIVE_TOOLCHAIN", bundle); }
	const built = capture(mscPath(), args, BUILD_LIMIT_MS);
	const good = built.code == 0 && exists(artifact);
	note(results, ["helloCold", target.name, compiler, "build", host, good ? "ok" : "FAIL", String(built.seconds), "", good ? "" : firstError(built.err + built.out)]);
}

function build(opts: Record<string, string>): void {
	const out = opts["out"] ?? "";
	const host = opts["host"] ?? "";
	const hostTarget = opts["hostTarget"] ?? "";
	if (out == "" || host == "" || hostTarget == "") { throw new Error("build needs --out, --host and --hostTarget"); }
	ensureDir(out);
	const results = join(out, `${host}.tsv`);
	const cells = join(out, `cells-${host}.tsv`);
	const bundle = opts["bundle"] ?? "";
	const targets = listOption(opts["targets"] ?? "");
	const only = listOption(opts["consumers"] ?? "");
	const compilers = listOption(opts["compilers"] ?? "");
	for (const target of TARGETS) {
		if (targets.length > 0 && !targets.includes(target.name)) { continue; }
		for (const compiler of compilers.length > 0 ? compilers : ["zig", "bundle"]) {
			if (only.length == 0 || only.includes("helloCold")) { coldCell(out, results, host, hostTarget, bundle, target, compiler); }
			for (const consumer of CONSUMERS) {
				if (only.length > 0 && !only.includes(consumer.name)) { continue; }
				buildCell(out, results, cells, host, hostTarget, bundle, consumer, target, compiler);
			}
		}
	}
}

function consumerNamed(name: string): Consumer {
	for (const consumer of CONSUMERS) { if (consumer.name == name) { return consumer; } }
	throw new Error(`unknown consumer ${name}`);
}

function runBuilt(opts: Record<string, string>): void {
	const out = opts["out"] ?? "";
	const host = opts["host"] ?? "";
	const hostTarget = opts["hostTarget"] ?? "";
	if (out == "" || host == "" || hostTarget == "") { throw new Error("run needs --out, --host and --hostTarget"); }
	const results = join(out, `run-${host}.tsv`);
	for (const name of readDir(out)) {
		if (!name.startsWith("cells-") || !name.endsWith(".tsv")) { continue; }
		const text = readFile(join(out, name));
		if (!text.ok) { continue; }
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length < 4) { continue; }
			const consumer = consumerNamed(f[0]);
			const runner = runnerFor(hostTarget, f[1], consumer.kind);
			if (runner == "" || f[1] == opts["skipTarget"]) { continue; }
			runCell(results, host, consumer, f[1], f[2], join(out, f[3]), runner);
		}
	}
}

function gate(): int32 {
	const candidate = env.get("MSC") ?? "";
	if (candidate == "") throw new Error("matrix: MSC must name the candidate");
	const host = TARGETS.find((t: Target): boolean =>
		t.os == (platform == "darwin" ? "macos" : platform) &&
		t.cpu == arch && t.abi == "",
	);
	if (host == null) throw new Error(`matrix: unsupported host ${platform}/${arch}`);
	const resource = capture(candidate, ["cc", "-print-resource-dir"], RUN_LIMIT_MS);
	const path = resource.out.trim().split("\\").join("/");
	const at = path.lastIndexOf("/lib/clang/");
	if (resource.code != 0 || at < 1 || !exists(path)) {
		throw new Error(`matrix: cannot locate the candidate's bundle: ${path} ${resource.err}`);
	}
	const bundle = path.substring(0, at);
	if (!exists(join(bundle, "runtime"))) throw new Error(`matrix: no runtime in ${bundle}`);
	const root = join(cwd(), "out");
	const dir = join(root, `toolchain-matrix-${pid}-${Date.now()}`);
	if (!ensureDir(root).ok || !mkdirExclusive(dir).ok) {
		throw new Error(`matrix: cannot create ${dir}`);
	}
	defer removeAll(dir);
	console.log(`matrix: ${host.name}, candidate ${candidate}, bundle ${bundle}`);
	build({ out: dir, host: host.name, hostTarget: host.name, bundle, compilers: "bundle" });
	const report = readFile(join(dir, `${host.name}.tsv`));
	if (!report.ok) throw new Error(`matrix: cannot read scoreboard: ${report.error.message}`);
	const covered: Record<string, string> = {};
	const failures: string[] = [];
	for (const line of report.value.split("\n")) {
		if (line == "") continue;
		const fields = line.split("\t");
		if (fields.length != 9 || fields[2] != "bundle" || fields[4] != host.name ||
			!(fields[3] == "debug" && fields[5] == "info") &&
			!["ok", "FAIL", "n/a"].includes(fields[5])) {
			throw new Error(`matrix: malformed scoreboard row: ${line}`);
		}
		const key = `${fields[0]} ${fields[1]}`;
		const phase = `${key} ${fields[3]}`;
		if (covered.has(phase)) throw new Error(`matrix: duplicate ${phase}`);
		covered.set(phase, fields[5]);
		if (fields[5] == "FAIL") {
			failures.push(`${key} ${fields[3]}`);
			console.log(`matrix: ${key}: ${fields.slice(7).join(" ")}`);
		}
	}
	for (const target of TARGETS) {
		const cold = `helloCold ${target.name} build`;
		if (!covered.has(cold)) throw new Error(`matrix: missing ${cold}`);
		for (const consumer of CONSUMERS) {
			const phase = consumer.kind == "hcr" && target.name == host.name ? "run" : "build";
			const key = `${consumer.name} ${target.name} ${phase}`;
			if (!covered.has(key)) throw new Error(`matrix: missing ${key}`);
			if (phase == "build" && covered.get(key) == "ok" &&
				!covered.has(`${consumer.name} ${target.name} run`)) {
				throw new Error(`matrix: ${key} succeeded without a run row`);
			}
		}
	}
	for (const key of failures) console.log(`FAIL matrix ${key}`);
	console.log("matrix: complete");
	return failures.length == 0 ? 0 : 1;
}

function rowOf(rows: Record<string, string[]>, key: string): string[] {
	return rows[key] ?? [];
}

function cellText(rows: Record<string, string[]>, consumer: string, target: string, compiler: string): string {
	const run = rowOf(rows, `${consumer}|${target}|${compiler}|run`);
	const built = rowOf(rows, `${consumer}|${target}|${compiler}|build`);
	if (run.length > 0) {
		if (run[5] == "ok") { return "ok"; }
		if (run[5] == "n/a") { return built.length > 0 && built[5] == "ok" ? `ok-build(${run[8]})` : `n/a(${run[8]})`; }
		return `FAIL(run: ${oneLine(run[8], 70)})`;
	}
	if (built.length == 0) { return "-"; }
	if (built[5] == "ok") { return "ok-build"; }
	if (built[5] == "n/a") { return `n/a(${built[8]})`; }
	return `FAIL(${oneLine(built[8], 70)})`;
}

function summary(opts: Record<string, string>): void {
	const out = opts["out"] ?? "";
	const buildHost = opts["buildHost"] ?? "m1m";
	const rows: Record<string, string[]> = {};
	const keys: string[] = [];
	for (const name of readDir(out)) {
		if (!name.endsWith(".tsv") || name.startsWith("cells-")) { continue; }
		const text = readFile(join(out, name));
		if (!text.ok) { continue; }
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length < 9) { continue; }
			if (f[3] == "build" && f[4] != buildHost) { continue; }
			const key = `${f[0]}|${f[1]}|${f[2]}|${f[3]}`;
			const before = rowOf(rows, key);
			if (before.length == 0) { keys.push(key); }
			else if (f[5] == "n/a" && before[5] != "n/a") { continue; }
			rows[key] = f;
		}
	}
	const seen: string[] = [];
	for (const key of keys) {
		const f = rowOf(rows, key);
		const pair = `${f[0]}|${f[1]}`;
		if (f[3] == "debug" || f[3] == "debugstop") {
			console.log(`${f[3]} ${f[1]} ${f[2]}: ${f[5]} ${f[7]}`);
			continue;
		}
		if (seen.includes(pair)) { continue; }
		seen.push(pair);
		console.log(`${f[0]} ${f[1]}: zig=${cellText(rows, f[0], f[1], "zig")} bundle=${cellText(rows, f[0], f[1], "bundle")}`);
	}
	for (const target of TARGETS) {
		let zigTotal: float64 = 0;
		let bundleTotal: float64 = 0;
		let count = 0;
		for (const consumer of CONSUMERS) {
			const z = rowOf(rows, `${consumer.name}|${target.name}|zig|build`);
			const b = rowOf(rows, `${consumer.name}|${target.name}|bundle|build`);
			if (z.length > 0 && b.length > 0 && z[5] == "ok" && b[5] == "ok") {
				zigTotal += parseFloat(z[6]);
				bundleTotal += parseFloat(b[6]);
				count += 1;
			}
		}
		if (count > 0) { console.log(`build time ${target.name}: bundle/zig ${(bundleTotal / zigTotal).toFixed(2)} over ${count} builds (${bundleTotal.toFixed(0)} s / ${zigTotal.toFixed(0)} s)`); }
		const zc = rowOf(rows, `helloCold|${target.name}|zig|build`);
		const bc = rowOf(rows, `helloCold|${target.name}|bundle|build`);
		if (zc.length > 0 && bc.length > 0 && zc[5] == "ok" && bc[5] == "ok") {
			console.log(`cold hello ${target.name}: zig ${parseFloat(zc[6]).toFixed(1)} s, bundle ${parseFloat(bc[6]).toFixed(1)} s`);
		}
	}
}

when (!testBuild) {
	const mode = argv.length > 1 ? argv[1] : "";
	const opts = options();
	const debuggerPath = opts["debuggerPath"] ?? "";
	if (debuggerPath != "") {
		const separator = platform == "windows" ? ";" : ":";
		env.set("PATH", debuggerPath + separator + env.get("PATH"));
	}
	match (mode) {
		"gate" => exit(gate()),
		"build" => build(opts),
		"run" => runBuilt(opts),
		"summary" => summary(opts),
		_ => {
			console.log(
				"usage: platformMatrix.ms gate (with MSC) or build|run|summary " +
				"--out=<dir> --host=<name> --hostTarget=<target> " +
				"[--bundle=<dir>] [--targets=..] [--consumers=..] " +
				"[--compilers=..]",
			);
			exit(2);
		},
	}
}
