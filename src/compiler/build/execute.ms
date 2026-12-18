import { BuildGraph, GraphNode, GraphConfigValue, GraphPath, GraphArg, GraphCheck, GraphEnv, ArgKind, LINKAGE_DYNAMIC, nodeById, sourcePath } from "./configure";
import { CliOptions, FileHashes, buildCpu } from "../options";
import { windowsOutputPath, targetBinarySuffix } from "../compile";
import {
	hashFile, loadFileHashes, saveFileHashes, buildStartMark, compileCacheDir, changedSinceBuild,
	resetHeaderPresence, projectDependencyCurrent, PROJECT_DEP_COMMENT, PROJECT_DEP_HEADER, queryEntryKeptIn, queryRecordFile,
} from "../cache";
import { hashContent } from "../../utils/contentHash";
import { markUsed, nowSeconds } from "../../utils/stampDirs";
import { claimStepKey, stepStoreRoot, storedOutput, storeQueries, storeScratch, storePublish, storeKeepScratch } from "./store";
import { pauseForStepLock, unlockStep } from "./stepLock";
import { atomicCopyFile, atomicWriteFile } from "../io";
import { exists, isDir, readDir, readFile, writeFile, ensureDir, removeAll } from "std/fs";
import { join, dirname, basename, isAbsolute } from "std/fs/path";
import { platform, arch, findOnPath, env, envPairs, execFileCapture } from "std/process";
import { compilerExe, runtimeDirFor } from "../../utils/path";
import { sha256, toHex } from "std/crypto/sha256";
when (windows) {
	import { childEnvironmentEntryKeys } from "std/process/windows";
} else {
	import { environmentEntries } from "std/process/native";
}
import { bundledNativeTool } from "../toolchain";
import { spawn, ChildProcess, ChildStream } from "std/process/child";
import { ProcessError, ProcessErrorKind } from "std/process/errors";
import { totalMem } from "std/os";
import { writeStdout, writeStderr } from "std/io";
import { error } from "../../utils/color";
import { vmCallFunction } from "../../raiser/vm";
import { field } from "../../raiser/marshal";

const STORE_FORMAT = "bg1";
const STDIN_WRITE_MS = 60000;

export enum NodeState {
	Success,
	Reused,
	Failure,
	DependencyFailure,
	Skipped,
	DependencySkipped,
}

export interface NodeResult {
	state: NodeState;
	ms: number;
	peakRss: number;
}

export interface Execution {
	graph: BuildGraph;
	opts: CliOptions;
	projectRoot: string;
	outputs: HashMap<int32, string>;
	digests: HashMap<int32, string>;
	dryRun: boolean;
	ran: string[];
	reused: string[];
	deferred: boolean;
	fromStore: HashSet<int32>;
	results: HashMap<int32, NodeResult>;
	succeeded: int32;
	failures: int32;
	skipped: int32;
	passArgs: string[];
	target: int32;
	jobs: int32;
	seed: int32;   // nonzero: start ready nodes in an order shuffled by this seed
	hashed: string[];
	hashedDirs: string[];
	fileHashes: FileHashes;
	maxRss: number;
	claimedRss: number;
	baseNames: HashMap<int32, string>;
	pkgConfigNames: string[] | null;
	commandKeys: HashMap<int32, string>;
}

function buildMaxRss(opts: CliOptions): number {
	if (opts.graphMaxRss > 0) return opts.graphMaxRss;
	const total = totalMem() as number;
	return total > 0 ? total : Number.POSITIVE_INFINITY;
}

function bytes(n: number): string {
	return n >= 1048576 ? `${Math.round(n / 1048576)} MiB` : `${n} bytes`;
}

export function newExecution(graph: BuildGraph, opts: CliOptions, projectRoot: string, dryRun: boolean, passArgs: string[], target: int32, jobs: int32): Execution {
	return { graph, opts, projectRoot, outputs: new HashMap<int32, string>(), digests: new HashMap<int32, string>(), dryRun, ran: [], reused: [], deferred: false, fromStore: new HashSet<int32>(), results: new HashMap<int32, NodeResult>(), succeeded: 0, failures: 0, skipped: 0, passArgs, target, jobs, seed: opts.graphSeed, hashed: [], hashedDirs: [], fileHashes: new FileHashes(), maxRss: buildMaxRss(opts), claimedRss: 0, baseNames: new HashMap<int32, string>(), pkgConfigNames: null, commandKeys: new HashMap<int32, string>() };
}

function shuffle(plan: GraphNode[], seed: int32): void {
	let state: number = seed % 2147483647;
	for (let i = plan.length - 1; i > 0; i -= 1) {
		state = (state * 16807) % 2147483647;
		const j = (state % (i + 1)) as int32;
		const held = plan[i];
		plan[i] = plan[j];
		plan[j] = held;
	}
}

// A node's process: its output is collected while it runs and printed when it ends, so
// parallel nodes do not interleave.
interface Job {
	node: GraphNode;
	exe: string;
	args: string[];
	cwd: string;
	shown: string;
	env: Record<string, string> | null;
	stdin: string;
	child: ChildProcess | null;
	out: string;
	err: string;
	outEnded: boolean;
	errEnded: boolean;
	live: boolean;
	expectExit: int32;
	startMark: number;
	startedAt: number;
	peakRss: number;
	scratch: string;
	scratchCheckedAt: number;
	finish: (j: Job) => void;
	abandon: () => void;
}

function job(node: GraphNode, exe: string, args: string[], cwd: string, shown: string, scratch: string, finish: (j: Job) => void, abandon: () => void): Job {
	return { node, exe, args, cwd, shown, env: null, stdin: "", child: null, out: "", err: "", outEnded: false, errEnded: false, live: false, expectExit: -1, startMark: 0, startedAt: 0, peakRss: 0, scratch, scratchCheckedAt: 0, finish, abandon };
}

interface ForeignTarget {
	os: string;
	cpu: string;
	abi: string;
}

interface ForeignRun {
	skip: boolean;
	problem: string;
	exe: string;
	args: string[];
	env: Record<string, string> | null;
}

function normalCpu(cpu: string): string {
	return cpu == "amd64" || cpu == "x64" ? "x86_64" : cpu == "arm64" ? "aarch64" : cpu;
}

function normalOs(os: string): string {
	return os == "darwin" ? "macos" : os;
}

function foreignTargetOf(producer: GraphNode): ForeignTarget {
	const named = producer.os == "" ? platform : producer.os;
	const os = normalOs(named);
	return { os, cpu: normalCpu(buildCpu(named, producer.cpu)), abi: os == "linux" ? (producer.abi == "" ? "gnu" : producer.abi) : "" };
}

function foreignTriple(t: ForeignTarget): string {
	return t.abi == "" ? `${t.cpu}-${t.os}` : `${t.cpu}-${t.os}-${t.abi}`;
}

function executorFor(t: ForeignTarget, host: ForeignTarget): string {
	if (t.os == host.os && t.cpu == host.cpu) return "native";
	if (t.os == "macos" && host.os == "macos" && host.cpu == "aarch64" && t.cpu == "x86_64") return "rosetta";
	if (t.os == "linux" && host.os == "linux") return t.cpu == "x86_64" || t.cpu == "aarch64" ? "qemu" : "";
	if (t.cpu == "wasm32") return "wasmtime";
	if (t.os == "windows" && t.cpu == host.cpu && (t.cpu == "x86_64" || t.cpu == "aarch64")) return "wine";
	if (t.os == "macos" && t.cpu == host.cpu) return "darling";
	return "";
}

function emulatorOn(o: CliOptions, executor: string): boolean {
	return match (executor) {
		"qemu" => o.graphQemu,
		"wine" => o.graphWine,
		"wasmtime" => o.graphWasmtime,
		"darling" => o.graphDarling,
		_ => false,
	};
}

function withDefault(variables: Record<string, string> | null, name: string, value: string): Record<string, string> {
	const set = variables ?? envPairs();
	if (!set.has(name)) set.set(name, value);
	return set;
}

function hostTarget(): ForeignTarget {
	return { os: normalOs(platform), cpu: normalCpu(arch), abi: "" };
}

function emittedBy(x: Execution, n: GraphNode): GraphNode | null {
	if (n.kind != "command" || n.argv.length == 0) return null;
	const program = n.argv[0];
	if (program.kind != ArgKind.File || program.text != "" || program.path == null || program.path.producer < 0) return null;
	const producer = nodeById(x.graph, program.path.producer);
	return producer.kind == "executable" || producer.kind == "test" ? producer : null;
}

function builtForAnotherTarget(x: Execution, n: GraphNode): boolean {
	const producer = emittedBy(x, n);
	if (producer == null) return false;
	const executor = executorFor(foreignTargetOf(producer), hostTarget());
	return executor != "native" && executor != "rosetta";
}

function foreignRun(x: Execution, j: Job, failure: ProcessError): ForeignRun | null {
	const n = j.node;
	const producer = emittedBy(x, n);
	if (producer == null || j.exe != pathOf(x, n.argv[0].path!)) return null;
	if (failure.kind != ProcessErrorKind.NotFound && !failure.message.endsWith(" ENOEXEC")) return null;
	const target = foreignTargetOf(producer);
	const host = hostTarget();
	const executor = executorFor(target, host);
	const checked = n.expectExit >= 0 || n.checks.length > 0;
	const allowSkip = checked && n.skipForeignChecks;
	const skipped: ForeignRun = { skip: true, problem: "", exe: "", args: [], env: null };
	const refused = (problem: string): ForeignRun => allowSkip ? skipped : { skip: false, problem, exe: "", args: [], env: null };
	const unable = (flag: string): ForeignRun => refused(`${label(n)}: unable to spawn foreign binary '${j.exe}' (${foreignTriple(target)}) on host system (${foreignTriple(host)})\n  consider using ${flag}${checked ? " or setting skipForeignChecks on the run" : ""}`);
	if (executor == "native" || executor == "rosetta") return allowSkip ? skipped : null;
	if (executor == "") return refused(`${label(n)}: the host system (${foreignTriple(host)}) is unable to execute binaries from the target (${foreignTriple(target)})${checked ? "\n  consider setting skipForeignChecks on the run" : ""}`);
	if (!emulatorOn(x.opts, executor)) return unable(`-f${executor}`);
	const lead: string[] = [executor];
	let variables = j.env;
	if (executor == "qemu") {
		lead[0] = `qemu-${target.cpu}`;
		if (target.abi != "musl") {
			if (x.opts.graphLibcRuntimes == "") return unable("--libc-runtimes");
			lead.push("-L");
			lead.push(join(x.opts.graphLibcRuntimes, `${target.cpu}-linux-${target.abi}`));
		}
	} else if (executor == "wine") {
		variables = withDefault(variables, "WINEDEBUG", "-all");
	} else if (executor == "wasmtime") {
		lead.push("--dir=.");
		lead.push("-Sinherit-env");
		variables = withDefault(variables, "WASMTIME_BACKTRACE_DETAILS", "1");
	}
	return { skip: false, problem: "", exe: lead[0], args: lead.slice(1, lead.length).concat([j.exe]).concat(j.args), env: variables };
}

function spawnJob(j: Job, ownProcessGroup: boolean): Result<ChildProcess, ProcessError> {
	const variables = j.env;
	return variables == null
		? spawn(j.exe, j.args, { cwd: j.cwd, ownProcessGroup })
		: spawn(j.exe, j.args, { cwd: j.cwd, ownProcessGroup, env: variables });
}

function deleteInAnyCase(variables: Record<string, string>, name: string): void {
	const upper = name.toUpperCase();
	for (const spelled of variables.keys().toArray()) {
		if (spelled.toUpperCase() == upper) variables.delete(spelled);
	}
}

test "a variable a node sets drops every spelling the environment already has and keeps the others" {
	const variables = new Map<string, string>([["Msc", "old"], ["PATH", "p"], ["MSC", "older"], ["HOME", "h"]]);
	deleteInAnyCase(variables, "msc");
	assert variables.keys().toArray().join(" ") == "PATH HOME";
}

function inheritedEnvironmentWith(x: Execution, set: GraphEnv[]): Record<string, string> {
	const variables = envPairs();
	for (const e of set) {
		deleteInAnyCase(variables, e.name);
		variables.set(e.name, e.path == null ? e.value : pathOf(x, e.path));
	}
	return variables;
}

function environmentOf(x: Execution, set: GraphEnv[]): Record<string, string> {
	const variables = new Map<string, string>();
	for (const e of set) variables.set(e.name, e.path == null ? e.value : pathOf(x, e.path));
	return variables;
}

function windowsCommandEnvironment(x: Execution, n: GraphNode): Record<string, string> | null {
	if (platform != "windows") return null;
	const dirs = dynamicLibraryDirs(x, emittedBy(x, n));
	if (n.clearEnv && dirs.length == 0) return environmentOf(x, n.env);
	if (n.env.length == 0 && dirs.length == 0) return null;
	const variables = n.clearEnv ? environmentOf(x, n.env) : inheritedEnvironmentWith(x, n.env);
	if (dirs.length == 0) return variables;
	let pathName = "PATH";
	for (const name of variables.keys()) {
		if (name.toUpperCase() == "PATH") pathName = name;
	}
	const inherited = variables.get(pathName);
	variables.set(pathName, inherited == null || inherited == "" ? dirs.join(";") : `${dirs.join(";")};${inherited}`);
	return variables;
}

function isDynamicLibrary(n: GraphNode): boolean {
	return n.kind == "library" && n.linkage == LINKAGE_DYNAMIC;
}

function dynamicLibraryDirs(x: Execution, producer: GraphNode | null): string[] {
	const dirs: string[] = [];
	if (producer == null) return dirs;
	const pending = producer.link.slice(0, producer.link.length);
	const seen: int32[] = [];
	while (pending.length > 0) {
		const id = pending.pop()!;
		if (seen.includes(id)) continue;
		seen.push(id);
		const lib = nodeById(x.graph, id);
		for (const next of lib.link) pending.push(next);
		if (!isDynamicLibrary(lib)) continue;
		const dir = dirname(x.outputs.get(id)!);
		if (!dirs.includes(dir)) dirs.push(dir);
	}
	return dirs;
}

function commandEnvironmentKey(x: Execution, n: GraphNode, variables: Record<string, string> | null): string {
	let entries: string[] = [];
	when (windows) {
		entries = childEnvironmentEntryKeys(variables);
	} else {
		if (!n.clearEnv) entries = environmentEntries();
		// /usr/bin/env applies assignments in order to the inherited (or empty) environment.
		for (const e of n.env) {
			const pair = `${e.name}=${e.path == null ? e.value : pathOf(x, e.path)}`;
			const prefix = pair.slice(0, pair.indexOf("=") + 1);
			const i = entries.findIndex((entry: string): boolean => entry.startsWith(prefix));
			if (i < 0) entries.push(pair);
			else entries[i] = pair;
		}
	}
	entries.sort();
	const framed = entries.map((entry: string): string => `${entry.byteLength()}:${entry}`).join("");
	return sha256(framed.asBytes()).toHex();
}

function storeDir(x: Execution): string {
	const root = stepStoreRoot();
	return root == "" ? join(x.projectRoot, "out/.build") : root;
}

export function label(n: GraphNode): string {
	if (n.name != "") return n.name;
	if (n.description != "") return n.description;
	return `${n.kind} #${n.id}`;
}

function reuse(x: Execution, n: GraphNode): void {
	x.reused.push(label(n));
	x.fromStore.add(n.id);
}

function pathOf(x: Execution, p: GraphPath): string {
	if (p.producer < 0) return sourcePath(p);
	const out = x.outputs.get(p.producer);
	if (out == null) throw new Error(`internal: node ${p.producer} has not run before a consumer read ${p.sub}`);
	const producer = nodeById(x.graph, p.producer);
	if (producer.kind == "objCopy") return join(out, `${x.baseNames.get(p.producer)!}${p.sub}`);
	if (producer.kind == "command" || producer.kind == "writeFiles" || producer.kind == "configHeader") return p.sub == "" ? out : join(out, p.sub);
	return out;
}

function treeHash(hashes: FileHashes, path: string, hashed: string[], dirs: string[]): string {
	if (!exists(path)) return "absent";
	if (!isDir(path)) {
		hashed.push(path);
		return `f:${hashFile(hashes, path)}`;
	}
	dirs.push(path);
	const names = readDir(path).map((e: string): string => e.endsWith("/") ? e.slice(0, e.length - 1) : e).sort();
	let acc = "";
	for (const name of names) acc = `${acc}${name}\n${treeHash(hashes, join(path, name), hashed, dirs)}\n`;
	return `d:${hashContent(acc)}`;
}

let damagedOutputs = 0;

function storedStep(x: Execution, n: GraphNode, store: string, key: string, hashOf: ((path: string) => string) | null = null): string {
	const known = storedOutput(store, key, hashOf);
	if (known == "" || treeHash(x.fileHashes, known, [], []).slice(2) == basename(known)) return known;
	damagedOutputs += 1;
	removeAll(known);
	removeAll(`${known}.u`);
	console.log(`stepStore: ${label(n)}: stored output does not match its digest, running again (damaged=${damagedOutputs})`);
	return "";
}

function keyPath(x: Execution, path: string): string {
	return path.startsWith(`${x.projectRoot}/`) ? path.slice(x.projectRoot.length + 1, path.length) : path;
}

const UNDER_LIB_ROOT = "<lib>/";

function underProject(x: Execution, path: string): boolean {
	return path == x.projectRoot || path.startsWith(`${x.projectRoot}/`);
}

function readPath(x: Execution, path: string, libRoot: string): string {
	if (libRoot != "" && !underProject(x, libRoot) && path.startsWith(`${libRoot}/`)) return `${UNDER_LIB_ROOT}${path.slice(libRoot.length + 1, path.length)}`;
	return keyPath(x, path);
}

function rootedPath(x: Execution, path: string, libRoot: string = ""): string {
	if (path.startsWith(UNDER_LIB_ROOT)) return join(libRoot, path.slice(UNDER_LIB_ROOT.length, path.length));
	return isAbsolute(path) ? path : join(x.projectRoot, path);
}

function inputHash(x: Execution, p: GraphPath): string {
	if (p.producer >= 0) {
		const d = x.digests.get(p.producer);
		return `${p.producer}:${p.sub}:${d ?? ""}`;
	}
	const path = sourcePath(p);
	return `${keyPath(x, path)}\n${treeHash(x.fileHashes, path, x.hashed, x.hashedDirs)}`;
}

function toolIdentity(x: Execution, program: string): string {
	const found = isAbsolute(program) ? program : findOnPath(program);
	if (found == "" || !exists(found)) throw new Error(`systemCommand: the program '${program}' is not on PATH`);
	return `${found}\n${hashFile(x.fileHashes, found)}`;
}

function modeFlag(optimize: int32): string {
	if (optimize == 1) return "--release";
	if (optimize == 2) return "--danger";
	return "";
}

function targetFlags(n: GraphNode): string[] {
	const flags: string[] = [];
	if (n.os != "") flags.push(`--os=${n.os}`);
	if (n.cpu != "") flags.push(`--cpu=${n.cpu}`);
	if (n.abi != "") flags.push(`--abi=${n.abi}`);
	return flags;
}

// --sysroot, then each --search-prefix's include/ and lib/ that exist, as the C compiler and linker flags msc passes through.
function systemRootFlags(x: Execution, n: GraphNode): string[] {
	const flags: string[] = [];
	const root = x.opts.graphSysroot;
	if (root != "") {
		if (!isDir(root)) throw new Error(`${label(n)}: the --sysroot '${root}' is not a directory`);
		if (root.includes(" ") || root.includes("\t")) throw new Error(`${label(n)}: the --sysroot '${root}' has whitespace, which --passC and --passL cannot carry`);
		flags.push(`--passC=--sysroot=${root}`);
		flags.push(`--passL=--sysroot=${root}`);
	}
	for (const prefix of x.opts.graphSearchPrefixes) {
		if (!isDir(prefix)) throw new Error(`${label(n)}: unable to open the --search-prefix directory '${prefix}'`);
		if (prefix.includes(" ") || prefix.includes("\t")) throw new Error(`${label(n)}: the --search-prefix directory '${prefix}' has whitespace, which --passC and --passL cannot carry`);
		if (isDir(join(prefix, "lib"))) flags.push(`--passL=-L${join(prefix, "lib")}`);
		if (isDir(join(prefix, "include"))) flags.push(`--passC=-I${join(prefix, "include")}`);
	}
	return flags;
}

function isTrimpath(a: GraphArg): boolean {
	return a.path == null && a.text == "--trimpath";
}

function isSystemLib(a: GraphArg): boolean {
	return a.kind == ArgKind.SystemLib || a.kind == ArgKind.PkgConfigLib || a.kind == ArgKind.PkgConfigLibForced;
}

function words(text: string): string[] {
	return text.replaceAll("\t", " ").replaceAll("\r", " ").replaceAll("\n", " ").split(" ").filter((w: string): boolean => w != "");
}

function pkgConfigName(all: string[], lib: string): string {
	for (const name of all) {
		if (name == lib) return name;
	}
	const lower = lib.toLowerCase();
	for (const name of all) {
		if (name.toLowerCase() == lower) return name;
	}
	for (const name of all) {
		const at = name.toLowerCase().indexOf(lower);
		if (at < 0) continue;
		const prefix = name.slice(0, at);
		const suffix = name.slice(at + lib.length, name.length);
		if ((prefix == "" || prefix == "lib") && (suffix == "" || suffix == ".0")) return name;
	}
	if (lower.endsWith("-1.0")) {
		const trimmed = lower.slice(0, lower.length - 4);
		for (const name of all) {
			if (name.toLowerCase() == trimmed) return name;
		}
	}
	return "";
}

test "a library name finds its pkg-config package by exact name, then case, then a lib prefix or .0 suffix, then without -1.0" {
	const all = ["sdl2", "gdk-3.0", "atk", "libpulse", "zlib"];
	assert pkgConfigName(all, "zlib") == "zlib";
	assert pkgConfigName(all, "SDL2") == "sdl2";
	assert pkgConfigName(all, "gdk-3") == "gdk-3.0";
	assert pkgConfigName(all, "pulse") == "libpulse";
	assert pkgConfigName(all, "atk-1.0") == "atk";
}

test "a library name that is only part of a package name finds no package" {
	assert pkgConfigName(["libpulse-simple", "gdk-3.0"], "pulse") == "";
	assert pkgConfigName(["gdk-3.0"], "dk-3") == "";
	assert pkgConfigName([], "zlib") == "";
}

function systemLibraryFlags(x: Execution, n: GraphNode, a: GraphArg): string[] {
	const byName = [`--passL=-l${a.text}`];
	if (a.kind == ArgKind.SystemLib) return byName;
	const forced = a.kind == ArgKind.PkgConfigLibForced;
	const exe = env.get("PKG_CONFIG") == "" ? "pkg-config" : env.get("PKG_CONFIG");
	const unless = (why: string): string[] => {
		if (forced) throw new Error(`${label(n)}: ${why}`);
		return byName;
	};
	if (x.pkgConfigNames == null) {
		const listed = execFileCapture(exe, ["--list-all"]);
		if (!listed.ok) return unless(`${exe} --list-all failed: ${listed.error.message}`);
		x.pkgConfigNames = listed.value.split("\n").map((line: string): string[] => words(line))
			.filter((w: string[]): boolean => w.length > 0).map((w: string[]): string => w[0]);
	}
	const pkg = pkgConfigName(x.pkgConfigNames!, a.text);
	if (pkg == "") return unless(`${exe}: package not found: ${a.text}`);
	const answer = execFileCapture(exe, [pkg, "--cflags", "--libs"]);
	if (!answer.ok) return unless(`${exe} ${pkg} --cflags --libs failed: ${answer.error.message}`);
	const tokens = words(answer.value);
	const flags: string[] = [];
	for (let i = 0; i < tokens.length; i += 1) {
		const head = tokens[i].slice(0, 2);
		if (head == "-I" || head == "-D" || head == "-L" || head == "-l") {
			let flag = tokens[i];
			if (flag.length == 2) {
				i += 1;
				if (i == tokens.length) return unless(`${exe} package ${a.text} invalid output: ${answer.value.trim()}`);
				flag = `${flag}${tokens[i]}`;
			}
			flags.push(`${head == "-I" || head == "-D" ? "--passC=" : "--passL="}${flag}`);
		} else if (tokens[i].startsWith("-Wl,-rpath,")) flags.push(`--passL=${tokens[i]}`);
		else if (forced && tokens[i] != "-pthread") throw new Error(`${label(n)}: ${exe} package ${a.text} unknown flag: ${tokens[i]}`);
	}
	return flags;
}

function dynamicLibraryPath(x: Execution, n: GraphNode, targetOs: string): string {
	if (!["linux", "freebsd", "android", "macos", "darwin", "ios", "windows"].includes(targetOs)) {
		throw new Error(`${label(n)}: library({ linkage: Linkage.Dynamic }) is not supported for the target os '${targetOs}'`);
	}
	const prefix = targetOs == "windows" ? "" : "lib";
	return join(x.projectRoot, `out/${prefix}${n.name}${targetBinarySuffix(targetOs, n.cpu, true)}`);
}

function dynamicLibraryLinkFlags(n: GraphNode, targetOs: string, out: string): string[] {
	if (targetOs == "windows") return [`--passL=-Wl,--out-implib,${importLibraryPath(out)}`];
	if (targetOs == "macos" || targetOs == "darwin" || targetOs == "ios") return [`--passL=-Wl,-install_name,@rpath/${basename(out)}`];
	return [`--passL=-Wl,-soname,${basename(out)}`];
}

function importLibraryPath(dll: string): string {
	return join(dirname(dll), `${basename(dll).slice(0, basename(dll).length - ".dll".length)}.lib`);
}

function linkPathOf(x: Execution, libId: int32, targetOs: string): string {
	const out = x.outputs.get(libId)!;
	const lib = nodeById(x.graph, libId);
	return isDynamicLibrary(lib) && lib.from == null && targetOs == "windows" ? importLibraryPath(out) : out;
}

function runCompile(x: Execution, n: GraphNode, staticLib: boolean): Job | null {
	const entry = pathOf(x, n.entry!);
	const dynamicLib = staticLib && n.linkage == LINKAGE_DYNAMIC;
	const archive = staticLib && !dynamicLib;
	const targetOs = n.os == "" ? platform : n.os;
	const unsuffixed = join(x.projectRoot, `out/${n.name}`);
	const installed = dynamicLib ? dynamicLibraryPath(x, n, targetOs) : archive ? unsuffixed : windowsOutputPath(unsuffixed, targetOs, "", false);
	const file = basename(installed);
	const importLib = dynamicLib && targetOs == "windows" ? basename(importLibraryPath(installed)) : "";
	const args = [n.kind == "test" ? "test" : "build", entry, `--output=${file}`];
	if (n.kind == "test") args.push("--tests-no-exec");
	const mode = modeFlag(n.optimize);
	if (mode != "") args.push(mode);
	for (const flag of targetFlags(n)) args.push(flag);
	if (n.lto >= 0) args.push(`--lto=${["off", "full", "thin"][n.lto]}`);
	if (archive) args.push("--app=staticlib");
	if (dynamicLib) {
		args.push("--app=lib");
		if (targetOs != "windows") for (const flag of dynamicLibraryLinkFlags(n, targetOs, installed)) args.push(flag);
	}
	for (const d of n.defines) args.push(`-d:${d}`);
	for (const a of n.argv) {
		if (isSystemLib(a)) continue;
		const flag = a.path == null ? a.text : `${a.text}${pathOf(x, a.path)}`;
		if (flag.startsWith("--pass") && (flag.includes(" ") || flag.includes("\t"))) throw new Error(`${label(n)}: '${flag}' has whitespace, which --passC cannot carry`);
		args.push(flag);
	}
	const linked = n.link.map((libId: int32): string => `--passL=${linkPathOf(x, libId, targetOs)}`);
	for (const flag of linked) args.push(flag);
	if (targetOs != "windows") {
		const rpaths: string[] = [];
		for (const libId of n.link) {
			if (!isDynamicLibrary(nodeById(x.graph, libId))) continue;
			const dir = dirname(x.outputs.get(libId)!);
			if (dir.includes(" ") || dir.includes("\t")) throw new Error(`${label(n)}: the directory '${dir}' of a dynamic library has whitespace, which --passL cannot carry`);
			if (!rpaths.includes(dir)) rpaths.push(dir);
		}
		for (const dir of rpaths) args.push(`--passL=-Wl,-rpath,${dir}`);
	}
	const systemLibs = n.argv.filter(isSystemLib);
	for (const libId of n.link) {
		if (isDynamicLibrary(nodeById(x.graph, libId))) continue;
		for (const a of nodeById(x.graph, libId).argv) {
			if (isSystemLib(a)) systemLibs.push(a);
		}
	}
	const linkedByName: string[] = [];
	for (const a of systemLibs) {
		if (linkedByName.includes(a.text)) continue;
		linkedByName.push(a.text);
		for (const flag of systemLibraryFlags(x, n, a)) args.push(flag);
	}
	for (const flag of systemRootFlags(x, n)) args.push(flag);
	const compiler = n.compiler >= 0 ? x.outputs.get(n.compiler)! : compilerExe;
	const store = storeDir(x);
	if (x.dryRun) {
		const planned = join(`${store}/tmp/dry-run`, file);
		args[2] = `--output=${planned}`;
		if (importLib != "") args.push(`--passL=-Wl,--out-implib,${join(`${store}/tmp/dry-run`, importLib)}`);
		console.log(`${compiler} ${args.join(" ")}`);
		handOut(x, n, planned, installed, importLib);
		x.digests.set(n.id, `dry:${n.id}`);
		return null;
	}
	const libRoot = runtimeDirFor(compiler, x.projectRoot);
	let key = `${STORE_FORMAT}\ncompile3\n${platform}\n${n.argv.some(isTrimpath) ? "" : x.projectRoot}\n${n.compiler >= 0 ? x.digests.get(n.compiler)! : hashFile(x.fileHashes, compilerExe)}\n${keyPath(x, entry)}\n${n.name}\nlib:${underProject(x, libRoot) ? keyPath(x, libRoot) : "outside"}\n`;
	for (const flag of args.slice(3, args.length)) key = `${key}${linked.includes(flag) ? "" : flag}\n`;
	for (const libId of n.link) key = `${key}link:${x.digests.get(libId)!}\n`;
	const lock = claimStepKey(store, key);
	if (lock < 0) {
		x.deferred = true;
		return null;
	}
	let held = true;
	const release = (): void => {
		if (!held) return;
		held = false;
		unlockStep(lock);
	};
	try {
		return compileHolding(x, n, args, store, key, entry, file, installed, importLib, linked, compiler, libRoot, release);
	} catch (e) {
		release();
		throw e;
	}
}

// The rest of runCompile, run while this builder holds the key: a second builder of the key waits, then reuses.
function compileHolding(x: Execution, n: GraphNode, args: string[], store: string, key: string, entry: string, file: string, installed: string, importLib: string, linked: string[], compiler: string, libRoot: string, release: () => void): Job | null {
	resetHeaderPresence();
	const known = storedStep(x, n, store, key, (path: string): string => {
		if (path.startsWith(PROJECT_DEP_COMMENT)) {
			const entry = path.slice(PROJECT_DEP_COMMENT.length);
			if (!projectDependencyCurrent(x.fileHashes, entry)) return "stale";
			const record = queryRecordFile(entry);
			if (record != "") markUsed(record, nowSeconds());
			return "current";
		}
		const rooted = rootedPath(x, path, libRoot);
		x.hashed.push(rooted);
		return hashFile(x.fileHashes, rooted);
	});
	if (known != "") {
		handOut(x, n, join(known, file), installed, importLib);
		reuse(x, n);
		release();
		return null;
	}
	const tmp = storeScratch(store, key);
	const built = join(tmp, file);
	args[2] = `--output=${built}`;
	if (importLib != "") args.push(`--passL=-Wl,--out-implib,${join(tmp, importLib)}`);
	const depFile = join(tmp, "inputs.d");
	args.push(`--depfile=${depFile}`);
	const shown = `${n.compiler >= 0 ? compiler : "msc"} ${args[0]} ${entry}`;
	return job(n, compiler, args, x.projectRoot, shown, tmp, (j: Job): void => {
		try {
			finishCompile(x, n, j, store, key, tmp, file, installed, importLib, depFile, shown, built, libRoot);
		} finally {
			release();
		}
	}, (): void => {
		removeAll(tmp);
		release();
	});
}

function finishCompile(x: Execution, n: GraphNode, j: Job, store: string, key: string, tmp: string, file: string, installed: string, importLib: string, depFile: string, shown: string, built: string, libRoot: string): void {
	const kept = (): void => {
		storeKeepScratch(tmp);
		handOut(x, n, built, installed, importLib);
	};
	for (const made of importLib == "" ? [file] : [file, importLib]) {
		if (exists(join(tmp, made))) continue;
		removeAll(tmp);
		throw new Error(`${label(n)}: ${shown} did not write ${made}`);
	}
	x.ran.push(label(n));
	const lines = (try readFile(depFile) catch "").split("\n");
	const read = readSetUnchangedSinceStart(x, j, [depFile], x.projectRoot, tmp, libRoot);
	removeAll(depFile);
	if (read == null || read.length == 0 || !lines.includes(PROJECT_DEP_HEADER)) return kept();
	resetHeaderPresence();
	for (const line of lines) {
		if (!line.startsWith(PROJECT_DEP_COMMENT)) continue;
		const entry = line.slice(PROJECT_DEP_COMMENT.length);
		if (!projectDependencyCurrent(x.fileHashes, entry)) return kept();
		const portable = queryEntryKeptIn(entry, storeQueries(store));
		if (portable == "") return kept();
		read.push(`${PROJECT_DEP_COMMENT}${portable}\tcurrent`);
	}
	const placed = storePublish(store, key, tmp, treeHash(x.fileHashes, tmp, [], []).slice(2), read);
	if (placed == "") throw new Error(`${label(n)}: cannot place its output in ${store}/o`);
	handOut(x, n, join(placed, file), installed, importLib);
}

// A compile node's consumers are handed its stored output, which no later build replaces; the invocation's target is
// installed at its place under out/ and handed that place, so `msc build <node>` and `msc run <node>` keep their result
function handOut(x: Execution, n: GraphNode, stored: string, installed: string, importLib: string): void {
	if (!x.dryRun) x.digests.set(n.id, hashFile(x.fileHashes, stored));
	if (n.id != x.target) {
		x.outputs.set(n.id, stored);
		return;
	}
	const placed = importLib == "" ? [[stored, installed]] : [[stored, installed], [join(dirname(stored), importLib), join(dirname(installed), importLib)]];
	for (const pair of placed) {
		if (x.dryRun) console.log(`install ${pair[0]} -> ${pair[1]}`);
		else if (!installTree(x.fileHashes, pair[0], pair[1])) throw new Error(`${label(n)}: cannot install ${pair[0]} at ${pair[1]}`);
	}
	x.outputs.set(n.id, installed);
}

// The prerequisites of a make-style depfile (`out: a b \\\n c`), as absolute paths.
function depFileInputs(depFile: string, cwd: string): string[] {
	const text = (try readFile(depFile) catch "").replaceAll("\\\r\n", " ").replaceAll("\\\n", " ");
	const inputs: string[] = [];
	for (const rule of text.split("\n")) {
		if (rule.startsWith("#")) continue;
		const colon = rule.indexOf(": ", 0);
		if (colon < 0) continue;
		const words = rule.slice(colon + 2, rule.length).replaceAll("\\ ", "\u0000").split(" ");
		for (const word of words) {
			if (word == "") continue;
			const path = word.replaceAll("\u0000", " ");
			const absolute = isAbsolute(path) ? path : join(cwd, path);
			if (!inputs.includes(absolute)) inputs.push(absolute);
		}
	}
	return inputs;
}

function readSetUnchangedSinceStart(x: Execution, j: Job, depFiles: string[], cwd: string, own: string, libRoot: string = ""): string[] | null {
	const read: string[] = [];
	for (const depFile of depFiles) {
		for (const input of depFileInputs(depFile, cwd)) {
			if (input.startsWith(`${own}/`)) continue;
			x.hashed.push(input);
			if (changedSinceBuild(input, j.startMark)) return null;
			read.push(`${readPath(x, input, libRoot)}\t${hashFile(x.fileHashes, input)}`);
		}
	}
	return read;
}

function writesOutput(n: GraphNode): boolean {
	return n.stdout || n.stderr || n.argv.some((a: GraphArg): boolean => a.kind == ArgKind.OutputFile || a.kind == ArgKind.OutputDir || a.kind == ArgKind.DepFile);
}

// A command's key, computed once per build: a builder that waits on another's lock asks again every few milliseconds,
// and each computation hashes the node's source trees into the build's watch list.
function commandKey(x: Execution, n: GraphNode, extra: string[], live: boolean, variables: Record<string, string> | null, useEnvLauncher: boolean): string {
	const program = n.argv[0];
	let key = `${STORE_FORMAT}\ncommand\n${platform}\n${program.kind == ArgKind.Text ? toolIdentity(x, program.text) : "artifact"}\n`;
	for (const a of n.argv) key = `${key}${a.kind}:${a.text}:${a.path == null ? "" : inputHash(x, a.path)}\n`;
	for (const a of extra) key = `${key}arg:${a}\n`;
	if (n.cwd != null) key = `${key}cwd:${keyPath(x, pathOf(x, n.cwd))}\n`;
	if (!live && !n.sideEffects) {
		key = `${key}env-v2:${useEnvLauncher ? "/usr/bin/env" : "direct"}:${commandEnvironmentKey(x, n, variables)}\n`;
	}
	const envInputs: string[] = [];
	for (const e of n.env) {
		if (e.path != null) envInputs.push(inputHash(x, e.path));
	}
	for (const input of envInputs.sort()) key = `${key}envInput:${input.byteLength()}:${input}\n`;
	for (const p of n.inputs) key = `${key}in:${inputHash(x, p)}\n`;
	key = `${key}stdout:${n.stdout}\nexpect:${n.expectExit}\n`;
	if (n.stderr) key = `${key}stderr\n`;
	if (n.stdinBytes != null) key = `${key}stdin:${hashContent(n.stdinBytes)}\n`;
	if (n.stdin != null) key = `${key}stdinPath:${inputHash(x, n.stdin)}\n`;
	for (const c of n.checks) key = `${key}check:${c.stderr}:${c.exact}:${hashContent(c.text)}\n`;
	return key;
}

function runCommand(x: Execution, n: GraphNode): Job | null {
	const extra = n.id == x.target ? x.passArgs : [];
	const live = n.expectExit < 0 && n.checks.length == 0 && !writesOutput(n);
	const variables = windowsCommandEnvironment(x, n);
	const useEnvLauncher = platform != "windows" && (n.env.length > 0 || n.clearEnv);
	const known = x.commandKeys.get(n.id);
	const key = known ?? commandKey(x, n, extra, live, variables, useEnvLauncher);
	x.commandKeys.set(n.id, key);
	const store = storeDir(x);
	const storable = !n.sideEffects && !live && !x.dryRun;
	const lock = storable ? claimStepKey(store, key) : -1;
	if (storable && lock < 0) {
		x.deferred = true;
		return null;
	}
	let held = lock >= 0;
	const release = (): void => {
		if (!held) return;
		held = false;
		unlockStep(lock);
	};
	try {
		return commandHolding(x, n, key, store, live, extra, variables, useEnvLauncher, release);
	} catch (e) {
		release();
		throw e;
	}
}

// The rest of runCommand, run while this builder holds a storable command's key: a second builder of the key waits, then reuses.
function commandHolding(x: Execution, n: GraphNode, key: string, store: string, live: boolean, extra: string[], variables: Record<string, string> | null, useEnvLauncher: boolean, release: () => void): Job | null {
	const known = n.sideEffects || live ? "" : storedStep(x, n, store, key, (path: string): string => {
		x.hashed.push(rootedPath(x, path));
		return hashFile(x.fileHashes, rootedPath(x, path));
	});
	if (known != "") {
		x.outputs.set(n.id, known);
		x.digests.set(n.id, basename(known));
		reuse(x, n);
		release();
		return null;
	}
	const tmp = x.dryRun ? `${store}/tmp/dry-run` : live ? "" : storeScratch(store, key);
	const argv: string[] = [];
	const depFiles: string[] = [];
	for (const a of n.argv) {
		if (a.kind == ArgKind.Text) argv.push(a.text);
		else if (a.kind == ArgKind.File) argv.push(`${a.text}${pathOf(x, a.path!)}`);
		else if (a.kind == ArgKind.OutputFile || a.kind == ArgKind.DepFile) {
			const target = join(tmp, a.path!.sub);
			if (!x.dryRun) ensureDir(dirname(target));
			argv.push(`${a.text}${target}`);
			if (a.kind == ArgKind.DepFile) depFiles.push(target);
		} else {
			const target = join(tmp, a.path!.sub);
			if (!x.dryRun) ensureDir(target);
			argv.push(`${a.text}${target}`);
		}
	}
	for (const a of extra) argv.push(a);
	const found = isAbsolute(argv[0]) ? argv[0] : findOnPath(argv[0]);
	let args = argv.slice(1, argv.length);
	let exe = found;
	const env = n.env.map((e: GraphEnv): string => `${e.name}=${e.path == null ? e.value : pathOf(x, e.path)}`);
	const ownEnvironment = useEnvLauncher && builtForAnotherTarget(x, n);
	let spawnEnvironment = variables;
	if (ownEnvironment) {
		const own = n.clearEnv ? new Map<string, string>() : envPairs();
		for (const e of n.env) own.set(e.name, e.path == null ? e.value : pathOf(x, e.path));
		spawnEnvironment = own;
	}
	if (useEnvLauncher && !ownEnvironment) {
		args = (n.clearEnv ? ["-i"] : []).concat(env).concat([found]).concat(args);
		exe = "/usr/bin/env";
	}
	const shown = env.concat(argv).join(" ");
	const dir = n.cwd == null ? x.projectRoot : pathOf(x, n.cwd);
	if (x.dryRun) {
		console.log(`(cd ${dir} && ${shown})`);
		x.outputs.set(n.id, tmp);
		x.digests.set(n.id, `dry:${n.id}`);
		return null;
	}
	const started = job(n, exe, args, dir, shown, tmp, (j: Job): void => {
		try {
			finishCommand(x, n, j, key, store, tmp, live, depFiles, dir, shown);
		} finally {
			release();
		}
	}, (): void => {
		if (tmp != "") removeAll(tmp);
		release();
	});
	started.live = live;
	started.expectExit = n.expectExit;
	started.env = spawnEnvironment;
	if (n.stdinBytes != null) started.stdin = n.stdinBytes;
	else if (n.stdin != null) {
		const given = readFile(pathOf(x, n.stdin));
		if (!given.ok) {
			if (tmp != "") removeAll(tmp);
			throw new Error(`${label(n)}: cannot read its stdin from ${pathOf(x, n.stdin)}`);
		}
		started.stdin = given.value;
	}
	return started;
}

function finishCommand(x: Execution, n: GraphNode, j: Job, key: string, store: string, tmp: string, live: boolean, depFiles: string[], dir: string, shown: string): void {
	x.ran.push(label(n));
	if (live) {
		x.outputs.set(n.id, "");
		x.digests.set(n.id, `ran:${n.id}`);
		return;
	}
	if (n.stdout) {
		writeFile(join(tmp, "stdout"), j.out);
		j.out = "";
	}
	if (n.stderr) {
		writeFile(join(tmp, "stderr"), j.err);
		j.err = "";
	}
	for (const depFile of depFiles) {
		if (exists(depFile)) continue;
		removeAll(tmp);
		throw new Error(`${label(n)}: ${shown} did not write its depfile ${basename(depFile)}`);
	}
	const read = readSetUnchangedSinceStart(x, j, depFiles, dir, tmp);
	if (read == null) {
		x.outputs.set(n.id, tmp);
		x.digests.set(n.id, `ran:${n.id}:${treeHash(x.fileHashes, tmp, [], []).slice(2)}`);
		return;
	}
	const digest = treeHash(x.fileHashes, tmp, [], []).slice(2);
	const placed = storePublish(store, key, tmp, digest, read);
	if (placed == "") throw new Error(`${label(n)}: cannot place its output in ${store}/o`);
	x.outputs.set(n.id, placed);
	x.digests.set(n.id, digest);
}

function runWriteFiles(x: Execution, n: GraphNode): void {
	let key = `${STORE_FORMAT}\nwriteFiles\n`;
	for (const f of n.files) key = `${key}${f.sub}\t${f.from == null ? hashContent(f.bytes) : inputHash(x, f.from!)}\n`;
	const store = storeDir(x);
	const known = storedStep(x, n, store, key);
	if (known != "") {
		x.outputs.set(n.id, known);
		x.digests.set(n.id, basename(known));
		reuse(x, n);
		return;
	}
	if (x.dryRun) {
		for (const f of n.files) console.log(`write ${f.sub}`);
		x.outputs.set(n.id, `${store}/tmp/dry-run`);
		x.digests.set(n.id, `dry:${n.id}`);
		return;
	}
	const tmp = storeScratch(store, key);
	for (const f of n.files) {
		const target = join(tmp, f.sub);
		ensureDir(dirname(target));
		const written = f.from == null ? atomicWriteFile(target, f.bytes) : atomicCopyFile(pathOf(x, f.from!), target);
		if (!written) {
			removeAll(tmp);
			throw new Error(`${label(n)}: cannot write ${f.sub}`);
		}
	}
	const digest = treeHash(x.fileHashes, tmp, [], []).slice(2);
	const placed = storePublish(store, key, tmp, digest);
	if (placed == "") throw new Error(`${label(n)}: cannot place its output in ${store}/o`);
	x.outputs.set(n.id, placed);
	x.digests.set(n.id, digest);
	x.ran.push(label(n));
}

const CONFIG_GENERATED = "This file was generated by ConfigHeader using the MetaScript build graph.";
const CONFIG_MAX_BYTES = 2 * 1024 * 1024;
const AT_NAME_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_";
const CMAKE_NAME_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/_.+-";
const HEX_DIGITS = "0123456789abcdef";
const CK_UNDEF = 0;
const CK_DEFINED = 1;
const CK_BOOLEAN = 2;
const CK_INT = 3;
const CK_IDENT = 4;
const CK_STRING = 5;
const STYLE_BLANK = 0;
const STYLE_AUTOCONF_UNDEF = 1;
const STYLE_AUTOCONF_AT = 2;
const STYLE_CMAKE = 3;
const STYLE_NASM = 4;

function configEscaped(text: string): string {
	let out = "";
	const n = text.byteLength();
	for (let i = 0; i < n; i += 1) {
		const b = text.byteAt(i);
		if (b == 10) out = `${out}\\n`;
		else if (b == 13) out = `${out}\\r`;
		else if (b == 9) out = `${out}\\t`;
		else if (b == 92) out = `${out}\\\\`;
		else if (b == 34) out = `${out}\\"`;
		else if (b >= 32 && b <= 126) out = `${out}${String.fromCharCode(b)}`;
		else out = `${out}\\x${HEX_DIGITS.charAt(b >> 4)}${HEX_DIGITS.charAt(b & 15)}`;
	}
	return out;
}

function configValueText(c: GraphConfigValue): string {
	return c.kind == CK_UNDEF || c.kind == CK_DEFINED ? "" : c.text;
}

function configLine(name: string, kind: int32, text: string, asm: boolean): string {
	const define = asm ? "%define" : "#define";
	if (kind == CK_UNDEF) return asm ? `; %undef ${name}\n` : `/* #undef ${name} */\n`;
	if (kind == CK_DEFINED) return `${define} ${name}\n`;
	if (kind == CK_STRING) return `${define} ${name} "${configEscaped(text)}"\n`;
	return `${define} ${name} ${text}\n`;
}

function configIndex(values: GraphConfigValue[], name: string): int32 {
	for (let i = 0; i < values.length; i += 1) if (values[i].name == name) return i;
	return -1;
}

function firstOutside(text: string, from: int32, allowed: string): int32 {
	for (let i = from; i < text.length; i += 1) if (!allowed.includes(text.charAt(i))) return i;
	return -1;
}

function isBlankChar(c: string): boolean {
	return c == " " || c == "\t" || c == "\r";
}

interface ConfigWords {
	words: string[];
	rest: string;
}

function configWords(line: string, needed: int32): ConfigWords {
	const words: string[] = [];
	let i = 0;
	while (words.length < needed) {
		while (i < line.length && isBlankChar(line.charAt(i))) i += 1;
		if (i >= line.length) break;
		const start = i;
		while (i < line.length && !isBlankChar(line.charAt(i))) i += 1;
		words.push(line.slice(start, i));
	}
	while (i < line.length && isBlankChar(line.charAt(i))) i += 1;
	return { words, rest: line.slice(i, line.length) };
}

function renderBlank(values: GraphConfigValue[], includePath: string, guardOverride: string | null): string {
	let guard = guardOverride ?? "";
	if (guardOverride == null) {
		for (let i = 0; i < includePath.byteLength(); i += 1) {
			const b = includePath.byteAt(i);
			if (b >= 97 && b <= 122) guard = `${guard}${String.fromCharCode(b - 32)}`;
			else if ((b >= 65 && b <= 90) || (b >= 48 && b <= 57)) guard = `${guard}${String.fromCharCode(b)}`;
			else guard = `${guard}_`;
		}
	}
	let out = `#ifndef ${guard}\n#define ${guard}\n`;
	for (const c of values) out = `${out}${configLine(c.name, c.kind, c.text, false)}`;
	return `${out}#endif /* ${guard} */\n`;
}

interface AtExpansion {
	text: string;
	missing: string;
}

function expandAt(contents: string, values: GraphConfigValue[], used: boolean[]): AtExpansion {
	let out = "";
	let sourceOffset = 0;
	for (let curr = 0; curr < contents.length; curr += 1) {
		if (contents.charAt(curr) != "@") continue;
		const close = contents.indexOf("@", curr + 1);
		if (close < 0 || close == curr + 1) continue;
		if (firstOutside(contents, curr + 1, AT_NAME_CHARS) != close) continue;
		const key = contents.slice(curr + 1, close);
		const index = configIndex(values, key);
		if (index < 0) return { text: out, missing: key };
		used[index] = true;
		out = `${out}${contents.slice(sourceOffset, curr)}${configValueText(values[index])}`;
		curr = close;
		sourceOffset = close + 1;
	}
	return { text: `${out}${contents.slice(sourceOffset, contents.length)}`, missing: "" };
}

function expandCmake(contents: string, values: GraphConfigValue[]): string {
	let out = "";
	let sourceOffset = 0;
	const stackSource: int32[] = [];
	const stackTarget: int32[] = [];
	for (let curr = 0; curr < contents.length; curr += 1) {
		const ch = contents.charAt(curr);
		if (ch == "@") {
			const close = contents.indexOf("@", curr + 1);
			if (close > curr + 1 && firstOutside(contents, curr + 1, CMAKE_NAME_CHARS) == close) {
				const index = configIndex(values, contents.slice(curr + 1, close));
				if (index < 0) throw new Error("MissingValue");
				out = `${out}${contents.slice(sourceOffset, curr)}${configValueText(values[index])}`;
				curr = close;
				sourceOffset = close + 1;
				continue;
			}
		} else if (ch == "$") {
			if (curr + 1 < contents.length && contents.charAt(curr + 1) == "{") {
				out = `${out}${contents.slice(sourceOffset, curr)}\${`;
				sourceOffset = curr + 2;
				curr += 1;
				stackSource.push(curr);
				stackTarget.push(out.length - 2);
				continue;
			}
		} else if (ch == "}") {
			if (stackSource.length > 0) {
				const openSource = stackSource.pop()!;
				const openTarget = stackTarget.pop()!;
				if (sourceOffset == openSource) sourceOffset += 2;
				out = `${out}${contents.slice(sourceOffset, curr)}`;
				const key = out.slice(openTarget + 2, out.length);
				if (key.length == 0) throw new Error("MissingKey");
				const index = configIndex(values, key);
				if (index < 0) throw new Error("MissingValue");
				out = `${out.slice(0, openTarget)}${configValueText(values[index])}`;
				sourceOffset = curr + 1;
				continue;
			}
		} else if (ch == "\\") continue;
		if (stackSource.length > 0 && !CMAKE_NAME_CHARS.includes(ch)) throw new Error("InvalidCharacter");
	}
	if (sourceOffset != contents.length) out = `${out}${contents.slice(sourceOffset, contents.length)}`;
	return out;
}

function configTemplate(x: Execution, n: GraphNode, styleName: string): string {
	const path = pathOf(x, n.from!);
	const read = readFile(path);
	if (!read.ok) throw new Error(`${label(n)}: unable to read ${styleName} input file '${path}'`);
	if (read.value.byteLength() > CONFIG_MAX_BYTES) throw new Error(`${label(n)}: unable to read ${styleName} input file '${path}': larger than ${CONFIG_MAX_BYTES} bytes`);
	return read.value;
}

function configFailed(n: GraphNode, problems: string[]): void {
	if (problems.length > 0) throw new Error(`${label(n)}:\n${problems.join("\n")}`);
}

function renderUndefStyle(n: GraphNode, contents: string, source: string): string {
	const used: boolean[] = n.values.map((c: GraphConfigValue): boolean => false);
	const problems: string[] = [];
	let out = "";
	const lines = contents.split("\n");
	for (let i = 0; i < lines.length; i += 1) {
		const line = lines[i];
		if (!line.startsWith("#")) {
			out = `${out}${line}\n`;
			continue;
		}
		const w = configWords(line.slice(1, line.length), 2);
		if (w.words.length == 0 || w.words[0] != "undef") {
			out = `${out}${line}\n`;
			continue;
		}
		if (w.words.length < 2) {
			problems.push(`${source}:${i + 1}: error: missing define name`);
			continue;
		}
		const index = configIndex(n.values, w.words[1]);
		if (index < 0) {
			problems.push(`${source}:${i + 1}: error: unspecified config header value: '${w.words[1]}'`);
			continue;
		}
		used[index] = true;
		out = `${out}${configLine(n.values[index].name, n.values[index].kind, n.values[index].text, false)}`;
	}
	for (let i = 0; i < used.length; i += 1) if (!used[i]) problems.push(`${source}: error: config header value unused: '${n.values[i].name}'`);
	configFailed(n, problems);
	return out;
}

function renderAtStyle(n: GraphNode, contents: string, source: string): string {
	const used: boolean[] = n.values.map((c: GraphConfigValue): boolean => false);
	const problems: string[] = [];
	let out = "";
	const lines = contents.split("\n");
	for (let i = 0; i < lines.length; i += 1) {
		const expanded = expandAt(lines[i], n.values, used);
		if (expanded.missing != "") {
			problems.push(`${source}:${i + 1}: error: unspecified config header value: '${expanded.missing}'`);
			continue;
		}
		const lastLine = i + 2 == lines.length && lines[i + 1] == "";
		out = `${out}${expanded.text}${lastLine ? "" : "\n"}`;
	}
	for (let i = 0; i < used.length; i += 1) if (!used[i]) problems.push(`${source}: error: config header value unused: '${n.values[i].name}'`);
	configFailed(n, problems);
	return out;
}

function cmakeDefineValue(found: GraphConfigValue | null, booldefine: boolean, rest: string): GraphConfigValue {
	const name = found == null ? "" : found.name;
	let kind = found == null ? (booldefine ? CK_INT : CK_UNDEF) : found.kind;
	let text = found == null ? "0" : found.text;
	if ((kind == CK_BOOLEAN && text == "0") || (kind == CK_INT && text == "0") || (kind == CK_STRING && text == "")) kind = CK_UNDEF;
	if (booldefine) {
		const truth = kind == CK_BOOLEAN || kind == CK_INT || kind == CK_STRING;
		return { name, kind: CK_BOOLEAN, text: truth ? "1" : "0" };
	}
	if (kind != CK_UNDEF) {
		kind = CK_IDENT;
		text = rest;
	}
	return { name, kind, text };
}

function renderCmakeStyle(n: GraphNode, contents: string, source: string): string {
	const problems: string[] = [];
	let out = "";
	const lines = contents.split("\n");
	for (let i = 0; i < lines.length; i += 1) {
		const lastLine = i + 2 == lines.length && lines[i + 1] == "";
		let line = "";
		try {
			line = expandCmake(lines[i], n.values);
		} catch (e) {
			problems.push(e.message == "InvalidCharacter" ? `${source}:${i + 1}: error: invalid character in a variable name` : `${source}:${i + 1}: unable to substitute variable: error: ${e.message}`);
			continue;
		}
		const w = configWords(line.startsWith("#") ? line.slice(1, line.length) : "", 1);
		if (!line.startsWith("#") || w.words.length == 0 || (w.words[0] != "cmakedefine" && w.words[0] != "cmakedefine01")) {
			out = `${out}${line}${lastLine ? "" : "\n"}`;
			continue;
		}
		const booldefine = w.words[0] == "cmakedefine01";
		const afterWord = configWords(w.rest, 1);
		if (afterWord.words.length == 0) {
			problems.push(`${source}:${i + 1}: error: missing define name`);
			continue;
		}
		const name = afterWord.words[0];
		const at = configIndex(n.values, name);
		const rendered = cmakeDefineValue(at < 0 ? null : n.values[at], booldefine, afterWord.rest);
		out = `${out}${configLine(name, rendered.kind, rendered.text, false)}`;
	}
	configFailed(n, problems);
	return out;
}

function renderConfigHeader(x: Execution, n: GraphNode): string {
	if (n.style == STYLE_NASM) {
		let out = `; ${CONFIG_GENERATED}\n`;
		for (const c of n.values) out = `${out}${configLine(c.name, c.kind, c.text, true)}`;
		return out;
	}
	const head = `/* ${CONFIG_GENERATED} */\n`;
	if (n.style == STYLE_BLANK) return `${head}${renderBlank(n.values, n.dest, n.guard)}`;
	const source = pathOf(x, n.from!);
	if (n.style == STYLE_AUTOCONF_UNDEF) return `${head}${renderUndefStyle(n, configTemplate(x, n, "autoconf"), source)}`;
	if (n.style == STYLE_AUTOCONF_AT) return `${head}${renderAtStyle(n, configTemplate(x, n, "autoconf"), source)}`;
	if (n.style == STYLE_CMAKE) return `${head}${renderCmakeStyle(n, configTemplate(x, n, "cmake"), source)}`;
	throw new Error(`${label(n)}: msc does not know the configHeader style ${n.style}`);
}

function runConfigHeader(x: Execution, n: GraphNode): void {
	const store = storeDir(x);
	if (x.dryRun) {
		console.log(`configure header ${n.dest}`);
		x.outputs.set(n.id, `${store}/tmp/dry-run`);
		x.digests.set(n.id, `dry:${n.id}`);
		return;
	}
	const text = renderConfigHeader(x, n);
	const key = `${STORE_FORMAT}\nconfigHeader\n${n.dest}\n${hashContent(text)}\n`;
	const known = storedStep(x, n, store, key);
	if (known != "") {
		x.outputs.set(n.id, known);
		x.digests.set(n.id, basename(known));
		reuse(x, n);
		return;
	}
	const tmp = storeScratch(store, key);
	const target = join(tmp, n.dest);
	ensureDir(dirname(target));
	if (!atomicWriteFile(target, text)) {
		removeAll(tmp);
		throw new Error(`${label(n)}: cannot write ${n.dest}`);
	}
	const digest = treeHash(x.fileHashes, tmp, [], []).slice(2);
	const placed = storePublish(store, key, tmp, digest);
	if (placed == "") throw new Error(`${label(n)}: cannot place its output in ${store}/o`);
	x.outputs.set(n.id, placed);
	x.digests.set(n.id, digest);
	x.ran.push(label(n));
}

function objcopyTool(n: GraphNode): string {
	const bundled = bundledNativeTool("llvm-objcopy");
	if (bundled != "") return bundled;
	for (const name of ["llvm-objcopy", "objcopy"]) {
		const found = findOnPath(name);
		if (found != "") return found;
	}
	throw new Error(`${label(n)}: no objcopy to run: the native toolchain bundle carries no llvm-objcopy, and neither llvm-objcopy nor objcopy is on PATH`);
}

function runObjCopy(x: Execution, n: GraphNode): void {
	const input = pathOf(x, n.from!);
	const name = n.dest != "" ? n.dest : basename(input);
	x.baseNames.set(n.id, name);
	const store = storeDir(x);
	if (x.dryRun) {
		console.log(`objcopy ${name}`);
		x.outputs.set(n.id, `${store}/tmp/dry-run`);
		x.digests.set(n.id, `dry:${n.id}`);
		return;
	}
	const tool = objcopyTool(n);
	let key = `${STORE_FORMAT}\nobjCopy\n${platform}\n${toolIdentity(x, tool)}\n${name}\n${n.separateDebug}\n${inputHash(x, n.from!)}\n`;
	for (const a of n.argv) key = `${key}${a.kind}:${a.text}:${a.path == null ? "" : inputHash(x, a.path)}\n`;
	const known = storedStep(x, n, store, key);
	if (known != "") {
		x.outputs.set(n.id, known);
		x.digests.set(n.id, basename(known));
		reuse(x, n);
		return;
	}
	const tmp = storeScratch(store, key);
	const run = (args: string[]): void => {
		const r = execFileCapture(tool, args, x.projectRoot);
		if (r.ok) return;
		removeAll(tmp);
		const said = `${r.error.output}${r.error.errorOutput}`.trim();
		throw new Error(`${label(n)}: ${basename(tool)} ${args.join(" ")} exited with ${r.error.exitCode}${said == "" ? "" : `\n${said}`}`);
	};
	const args: string[] = [];
	for (const a of n.argv) args.push(a.kind == ArgKind.File ? `${a.text}${pathOf(x, a.path!)}` : a.text);
	if (n.separateDebug) {
		const debug = join(tmp, `${name}.debug`);
		run(["--only-keep-debug", input, debug]);
		args.push(`--add-gnu-debuglink=${debug}`);
	}
	run(args.concat([input, join(tmp, name)]));
	const digest = treeHash(x.fileHashes, tmp, [], []).slice(2);
	const placed = storePublish(store, key, tmp, digest);
	if (placed == "") throw new Error(`${label(n)}: cannot place its output in ${store}/o`);
	x.outputs.set(n.id, placed);
	x.digests.set(n.id, digest);
	x.ran.push(label(n));
}

function updateSources(x: Execution, n: GraphNode): void {
	x.outputs.set(n.id, "");
	for (const f of n.files) {
		const dest = sourcePath(f.dest!);
		if (x.dryRun) {
			console.log(`update ${dest}`);
			continue;
		}
		const from = f.from == null ? "" : pathOf(x, f.from!);
		const same = exists(dest) && (from == "" ? (try readFile(dest) catch "") == f.bytes : hashFile(x.fileHashes, dest) == hashFile(x.fileHashes, from));
		if (same) continue;
		ensureDir(dirname(dest));
		const written = from == "" ? atomicWriteFile(dest, f.bytes) : atomicCopyFile(from, dest);
		if (!written) throw new Error(`${label(n)}: cannot write ${dest}`);
		console.log(`updated ${keyPath(x, dest)}`);
	}
	x.ran.push(label(n));
}

function runLibrary(x: Execution, n: GraphNode): Job | null {
	if (n.from != null) {
		const path = pathOf(x, n.from);
		if (!x.dryRun && !exists(path)) throw new Error(`${label(n)}: library({ from }) names ${path}, which its producer did not write`);
		x.outputs.set(n.id, path);
		x.digests.set(n.id, x.dryRun ? `dry:${n.id}` : hashFile(x.fileHashes, path));
		return null;
	}
	return runCompile(x, n, true);
}

function installPrefix(x: Execution): string {
	const given = x.opts.graphPrefix;
	if (given == "") return join(x.projectRoot, "out");
	return isAbsolute(given) ? given : join(x.projectRoot, given);
}

function installTree(hashes: FileHashes, from: string, dest: string): boolean {
	if (!isDir(from)) {
		if (exists(dest) && !isDir(dest) && hashFile(hashes, dest) == hashFile(hashes, from)) return true;
		ensureDir(dirname(dest));
		return atomicCopyFile(from, dest);
	}
	ensureDir(dest);
	for (const e of readDir(from)) {
		const name = e.endsWith("/") ? e.slice(0, e.length - 1) : e;
		if (!installTree(hashes, join(from, name), join(dest, name))) return false;
	}
	return true;
}

function installNode(x: Execution, n: GraphNode): void {
	let from = "";
	let name = n.dest;
	if (n.artifact >= 0) {
		from = x.outputs.get(n.artifact)!;
		const artifact = nodeById(x.graph, n.artifact);
		name = isDynamicLibrary(artifact) ? basename(from) : n.name != "" ? n.name : label(artifact);
	} else from = pathOf(x, n.from!);
	const dest = join(installPrefix(x), name);
	x.outputs.set(n.id, dest);
	const sources = [from];
	const dests = [dest];
	for (const headers of n.inputs) {
		sources.push(pathOf(x, headers));
		dests.push(join(installPrefix(x), "include"));
	}
	for (let i = 0; i < sources.length; i += 1) {
		if (x.dryRun) console.log(`install ${sources[i]} -> ${dests[i]}`);
		else if (sources[i] != dests[i]) {
			if (!exists(sources[i])) throw new Error(`${label(n)}: cannot install ${sources[i]}, which does not exist`);
			if (!installTree(x.fileHashes, sources[i], dests[i])) throw new Error(`${label(n)}: cannot install ${sources[i]} at ${dests[i]}`);
		}
	}
}

function checkFileNode(x: Execution, n: GraphNode): void {
	const source = pathOf(x, n.from!);
	x.outputs.set(n.id, source);
	if (x.dryRun) {
		console.log(`check ${source}`);
		return;
	}
	const contents = readFile(source);
	if (!contents.ok) throw new Error(`${label(n)}: unable to read '${source}'`);
	for (const check of n.checks) {
		if (check.exact ? contents.value == check.text : contents.value.includes(check.text)) continue;
		if (check.exact) throw new Error(`${label(n)}:\n========= expected: =====================\n${check.text}\n========= but found: ====================\n${contents.value}\n========= from the following file: ======\n${source}`);
		throw new Error(`${label(n)}:\n========= expected to find: ===================\n${check.text}\n========= but file does not contain it: =======\n${contents.value}\n===============================================`);
	}
	x.ran.push(label(n));
}

function callMake(x: Execution, n: GraphNode): void {
	const vm = x.graph.run!.vm!;
	const make = x.graph.steps.get(n.id)!.field("make");
	const fn = make.field("fn").root.intVal;
	const env = make.field("env").root;
	vm.hostCallsRestricted = false;
	vmCallFunction(vm, fn as number, [env]);
	if (vm.error != "") {
		const message = vm.error;
		vm.error = "";
		throw new Error(`${label(n)}: ${message}`);
	}
}

function runStep(x: Execution, n: GraphNode): void {
	if (x.dryRun) {
		console.log(`step: ${label(n)}`);
		return;
	}
	if (n.hasMake) callMake(x, n);
	x.ran.push(label(n));
}

function startNode(x: Execution, n: GraphNode): Job | null {
	if (n.kind == "executable" || n.kind == "test") return runCompile(x, n, false);
	if (n.kind == "library") return runLibrary(x, n);
	if (n.kind == "command") return runCommand(x, n);
	if (n.kind == "install") installNode(x, n);
	else if (n.kind == "step") runStep(x, n);
	else if (n.kind == "writeFiles") runWriteFiles(x, n);
	else if (n.kind == "configHeader") runConfigHeader(x, n);
	else if (n.kind == "objCopy") runObjCopy(x, n);
	else if (n.kind == "updateSourceFiles") updateSources(x, n);
	else if (n.kind == "checkFile") checkFileNode(x, n);
	else throw new Error(`build.ms: msc does not know the node kind '${n.kind}' of ${label(n)}`);
	return null;
}

function order(g: BuildGraph, id: int32, done: HashSet<int32>, active: HashSet<int32>, into: GraphNode[]): void {
	if (done.has(id)) return;
	const n = nodeById(g, id);
	if (active.has(id)) throw new Error(`build.ms: ${label(n)} depends on itself`);
	active.add(id);
	for (const dep of n.deps) order(g, dep, done, active, into);
	active.delete(id);
	done.add(id);
	into.push(n);
}

function drain(j: Job, stream: ChildStream, timeoutMs: int32): boolean {
	const got = j.child!.read(stream, timeoutMs);
	if (!got.ok) return false;
	if (stream == ChildStream.Stdout) {
		if (j.live) writeStdout(got.value.data);
		else j.out = `${j.out}${got.value.data}`;
		if (got.value.ended) j.outEnded = true;
	} else {
		if (j.live) writeStderr(got.value.data);
		else j.err = `${j.err}${got.value.data}`;
		if (got.value.ended) j.errEnded = true;
	}
	return true;
}

// True once both pipes of the job's process have ended, so its output is complete.
function pump(j: Job, timeoutMs: int32): boolean {
	let moved = false;
	if (!j.outEnded) moved = drain(j, ChildStream.Stdout, timeoutMs);
	if (!j.errEnded) moved = drain(j, ChildStream.Stderr, moved ? 0 : timeoutMs) || moved;
	return j.outEnded && j.errEnded;
}

function stdinProblem(j: Job): string {
	const fed = j.child!.write(j.stdin, STDIN_WRITE_MS);
	return fed.ok ? "" : fed.error.message;
}

function expire(j: Job): string {
	j.child!.kill();
	j.child!.close();
	if (j.out != "") console.log(j.out.trimEnd());
	if (j.err != "") console.log(j.err.trimEnd());
	j.abandon();
	return `${label(j.node)}: ${j.shown} ran past its timeout of ${j.node.timeout} ms; it and the processes it started were killed`;
}

const SCRATCH_CHECK_MS = 1000;

function keepScratch(j: Job): void {
	if (j.scratch == "" || performance.now() - j.scratchCheckedAt < SCRATCH_CHECK_MS) return;
	j.scratchCheckedAt = performance.now();
	storeKeepScratch(j.scratch);
}

function settle(j: Job): string {
	const status = j.child!.wait(60000);
	j.child!.close();
	const code = status.ok ? status.value.code : -1;
	const peak = j.child!.peakRss();
	j.peakRss = peak ?? 0;
	if (status.ok && j.node.maxRss > 0 && peak != null && peak > j.node.maxRss) {
		if (j.out != "") console.log(j.out.trimEnd());
		if (j.err != "") console.log(j.err.trimEnd());
		j.abandon();
		return `${label(j.node)}: ${j.shown} peaked at ${bytes(peak)}, above its declared maxRss of ${bytes(j.node.maxRss)}`;
	}
	const signal = status.ok ? status.value.signal : 0;
	const checks = j.node.checks;
	const exitChecked = j.expectExit >= 0 || checks.length == 0;
	if (!status.ok || (exitChecked && (signal != 0 || code != Math.max(j.expectExit, 0)))) {
		if (j.out != "") console.log(j.out.trimEnd());
		if (j.err != "") console.log(j.err.trimEnd());
		j.abandon();
		const how = signal != 0 ? `was killed by signal ${signal}` : `exited with ${code}`;
		return `${label(j.node)}: ${j.shown} ${how}${j.expectExit >= 0 ? `, expected ${j.expectExit}` : ""}`;
	}
	for (const check of checks) {
		const stream = check.stderr ? "stderr" : "stdout";
		const found = check.stderr ? j.err : j.out;
		if (check.exact ? found == check.text : found.includes(check.text)) continue;
		j.abandon();
		const asked = check.exact ? `========= expected this ${stream}: =========` : `========= expected to find in ${stream}: =========`;
		const got = check.exact ? "========= but found: ====================" : `========= but ${stream} does not contain it: =====`;
		return `${label(j.node)}: ${j.shown}\n${asked}\n${check.text}\n${got}\n${found}`;
	}
	try {
		j.finish(j);
	} catch (e) {
		return e.message;
	}
	if (j.out != "" && !checks.some((c: GraphCheck): boolean => !c.stderr)) console.log(j.out.trimEnd());
	if (j.err != "" && !checks.some((c: GraphCheck): boolean => c.stderr)) console.log(j.err.trimEnd());
	return "";
}

export function executeNode(x: Execution, id: int32): string {
	const subject = `graph:${x.projectRoot}`;
	const writes = loadFileHashes(x.fileHashes, subject);
	try {
		return executePlan(x, id);
	} finally {
		saveFileHashes(x.fileHashes, subject, x.hashed, writes);
	}
}

function executePlan(x: Execution, id: int32): string {
	const plan: GraphNode[] = [];
	order(x.graph, id, new HashSet<int32>(), new HashSet<int32>(), plan);
	if (x.seed != 0) shuffle(plan, x.seed);
	for (const n of plan) {
		if (n.maxRss > x.maxRss) throw new Error(`${label(n)}: declares maxRss ${bytes(n.maxRss)}, above the ${bytes(x.maxRss)} this build may use (--maxrss)`);
	}
	const done = new HashSet<int32>();
	const started = new HashSet<int32>();
	const unusable = new HashSet<int32>();
	const lapsed = new HashSet<int32>();
	const running: Job[] = [];
	const conclude = (n: GraphNode, state: NodeState, startedAt: number, peakRss: number): void => {
		x.results.set(n.id, { state, ms: performance.now() - startedAt, peakRss });
		done.add(n.id);
		if (state == NodeState.Success || state == NodeState.Reused) x.succeeded += 1;
		else unusable.add(n.id);
		if (state == NodeState.Skipped || state == NodeState.DependencySkipped) lapsed.add(n.id);
		if (state == NodeState.Skipped) x.skipped += 1;
	};
	const fail = (n: GraphNode, startedAt: number, problem: string): void => {
		console.log(`${error("error")}: ${problem}`);
		x.failures += 1;
		conclude(n, NodeState.Failure, startedAt, 0);
	};
	while (done.size < plan.length) {
		let moved = false;
		let waitsOnLock = false;
		for (const n of plan) {
			if (started.has(n.id)) continue;
			if (n.deps.some((d: int32): boolean => unusable.has(d))) {
				started.add(n.id);
				const broken = n.deps.some((d: int32): boolean => unusable.has(d) && !lapsed.has(d));
				conclude(n, broken ? NodeState.DependencyFailure : NodeState.DependencySkipped, performance.now(), 0);
				moved = true;
				continue;
			}
			if (running.length >= x.jobs) continue;
			if (!n.deps.every((d: int32): boolean => done.has(d))) continue;
			if (x.claimedRss + n.maxRss > x.maxRss) continue;
			const movedBefore = moved;
			started.add(n.id);
			moved = true;
			const startedAt = performance.now();
			try {
				const j = startNode(x, n);
				if (j == null && x.deferred) {
					x.deferred = false;
					started.delete(n.id);
					moved = movedBefore;
					waitsOnLock = true;
					continue;
				}
				if (j == null) {
					conclude(n, x.fromStore.has(n.id) ? NodeState.Reused : NodeState.Success, startedAt, 0);
					continue;
				}
				j.startedAt = startedAt;
				j.startMark = buildStartMark(compileCacheDir(x.opts));
				// On Windows a child's peakRss counts the processes it started only when it leads its own group.
				const ownGroup = n.timeout > 0 || (n.maxRss > 0 && platform == "windows");
				let child = spawnJob(j, ownGroup);
				if (!child.ok) {
					const foreign = foreignRun(x, j, child.error);
					if (foreign == null) {
						j.abandon();
						fail(n, startedAt, `${label(n)}: cannot start ${j.shown}: ${child.error.message}`);
						continue;
					}
					if (foreign.skip || foreign.problem != "") {
						j.abandon();
						if (foreign.skip) conclude(n, NodeState.Skipped, startedAt, 0);
						else fail(n, startedAt, foreign.problem);
						continue;
					}
					j.exe = foreign.exe;
					j.args = foreign.args;
					j.env = foreign.env;
					j.shown = [foreign.exe].concat(foreign.args).join(" ");
					child = spawnJob(j, ownGroup);
					if (!child.ok) {
						j.abandon();
						fail(n, startedAt, `${label(n)}: unable to spawn interpreter ${foreign.exe}: ${child.error.message}`);
						continue;
					}
				}
				j.child = child.value;
				const unfed = j.stdin == "" ? "" : stdinProblem(j);
				j.child!.closeStdin();
				if (unfed != "") {
					j.child!.kill();
					j.child!.close();
					j.abandon();
					fail(n, startedAt, `${label(n)}: ${j.shown} did not take its stdin: ${unfed}`);
					continue;
				}
				x.claimedRss += n.maxRss;
				running.push(j);
			} catch (e) {
				fail(n, startedAt, e.message);
			}
		}
		for (let i = running.length - 1; i >= 0; i -= 1) {
			const j = running[i];
			keepScratch(j);
			const expired = j.node.timeout > 0 && performance.now() - j.startedAt > j.node.timeout;
			if (!pump(j, 0) && !expired) continue;
			running.splice(i, 1);
			x.claimedRss -= j.node.maxRss;
			const problem = expired ? expire(j) : settle(j);
			if (problem != "") fail(j.node, j.startedAt, problem);
			else conclude(j.node, NodeState.Success, j.startedAt, j.peakRss);
			moved = true;
		}
		if (!moved && running.length > 0) pump(running[0], 10);
		else if (!moved && waitsOnLock) pauseForStepLock();
		else if (!moved) throw new Error(`internal: the build graph stalled with ${plan.length - done.size} node(s) left`);
	}
	return x.outputs.get(id) ?? "";
}

// A step's make is a closure of the configure VM, which a cached graph does not have.
export function planRunsStep(g: BuildGraph, id: int32): boolean {
	const plan: GraphNode[] = [];
	order(g, id, new HashSet<int32>(), new HashSet<int32>(), plan);
	return plan.some((n: GraphNode): boolean => n.hasMake);
}
