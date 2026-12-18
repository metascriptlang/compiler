import { compileRaiser, runRaiser } from "../compile";
import { BUILD_STOPPED } from "../io";
import { CliOptions, FileHashes, Target, newCliOptions, seedOptionDefines } from "../options";
import { ModuleError } from "../../module/graph";
import { RaiserModule } from "../../raiser/module";
import { loadRaiserArtifact } from "../../raiser/artifact";
import { RAISER_RUNTIME_FINGERPRINT } from "../../raiser/fingerprint";
import { definedValue, defineIdentity } from "../defines";
import { RaiserContext } from "../../raiser/context";
import { RaiserValueKind } from "../../raiser/value";
import { RaiserHostValue, RaiserHostFn, field, length, at, text, boxString, unboxString, unboxFloat } from "../../raiser/marshal";
import { RaiserValue } from "../../raiser/value";
import { storeHostIn, HostCapability, HostRoutines } from "../../raiser/hostRegistry";
import { compileHostRoutines } from "../meta/hostTable";
import { MODE_RELEASE, MODE_DANGER } from "../options";
import { resolve, join, dirname, basename, isAbsolute } from "std/fs/path";
import { exists, readFile, readFileBytes, readDir, realpath, rename, writeFileBytes } from "std/fs";
import { compileGlob, globMatch, globReachesInto, Glob } from "std/fs/glob";
import { env, pid, platform } from "std/process";
import { compilerExe } from "../../utils/path";
import { raiseFromHost } from "../../raiser/hostRegistry";
import { HostCall } from "../../raiser/vm";
import { parseJson, jsonStringify, jsonValueOf, jsonValueToStruct } from "std/serialize/json";
import { hashFile, compilerStamp } from "../cache";
import { hashContent } from "../../utils/contentHash";
import { atomicWriteFile, ensureDir } from "../io";

export enum ArgKind { Text, File, OutputFile, OutputDir, DepFile, SystemLib, PkgConfigLib, PkgConfigLibForced }

export interface GraphPath {
	owner: string;
	sub: string;
	producer: int32;
}

export interface GraphArg {
	kind: ArgKind;
	text: string;
	path: GraphPath | null;
}

export interface GraphCheck {
	stderr: boolean;
	exact: boolean;
	text: string;
}

export interface GraphFile {
	sub: string;
	bytes: string;
	from: GraphPath | null;
	dest: GraphPath | null;
}

export interface GraphConfigValue {
	name: string;
	kind: int32;
	text: string;
}

export interface GraphEnv {
	name: string;
	value: string;
	path: GraphPath | null;
}

export const LINKAGE_DYNAMIC = 1;

export interface GraphNode {
	id: int32;
	kind: string;
	name: string;
	description: string;
	deps: int32[];
	entry: GraphPath | null;
	from: GraphPath | null;
	os: string;
	cpu: string;
	abi: string;
	optimize: int32;
	linkage: int32;
	link: int32[];
	lto: int32;
	compiler: int32;
	defines: string[];
	argv: GraphArg[];
	cwd: GraphPath | null;
	inputs: GraphPath[];
	env: GraphEnv[];
	stdout: boolean;
	stderr: boolean;
	stdinBytes: string | null;
	stdin: GraphPath | null;
	clearEnv: boolean;
	sideEffects: boolean;
	expectExit: int32;
	checks: GraphCheck[];
	artifact: int32;
	dest: string;
	files: GraphFile[];
	style: int32;
	guard: string | null;
	values: GraphConfigValue[];
	separateDebug: boolean;
	maxRss: number;
	timeout: number;
	skipForeignChecks: boolean;
	hasMake: boolean;
}

export interface BuildGraph {
	buildFile: string;
	nodes: GraphNode[];
	exportNames: string[];
	exportIds: int32[];
	defaultId: int32;
	options: GraphOption[];
	systemLibraries: SystemLibrary[];
	run: RaiserContext | null;   // null when the graph came from the configure cache
	steps: HashMap<int32, RaiserHostValue>;
}

// What the configure cache keeps: the graph without its VM, and every file the evaluation loaded.
interface CachedGraph {
	format: string;
	key: string;
	sources: string[];
	hashes: string[];
	globs: GlobListing[];
	exe: string;
	nodes: GraphNode[];
	exportNames: string[];
	exportIds: int32[];
	defaultId: int32;
	options: GraphOption[];
	systemLibraries: SystemLibrary[];
}

interface GlobListing {
	base: string;
	pattern: string;
	listing: string;
}

const CONFIGURE_FORMAT = "cfg17";

interface SavedConfigurer {
	format: string;
	compiler: string;
	defines: string;
	sources: string[];
	hashes: string[];
	artifact: string;
}

export interface GraphOption {
	name: string;
	description: string;
}

export interface SystemLibrary {
	name: string;
	enabled: boolean;
}

let givenOptions = new HashMap<string, string>();
let declaredOptions: GraphOption[] = [];
let givenSystemLibs = new HashMap<string, boolean>();
let givenSystemFlags = new HashMap<string, string>();
let declaredSystemLibs: SystemLibrary[] = [];
let searchPrefixes: string[] = [];
let globsListed: GlobListing[] = [];
let exeRead = false;

function walkGlob(dir: string, rel: string, g: Glob, visited: HashSet<string>, found: string[]): void {
	const real = realpath(dir);
	if (visited.has(real)) return;
	visited.add(real);
	for (const e of readDir(dir)) {
		if (e.endsWith("/")) {
			const name = e.slice(0, e.length - 1);
			const below = rel == "" ? name : `${rel}/${name}`;
			if (!name.startsWith(".") && globReachesInto(g, below)) walkGlob(join(dir, name), below, g, visited, found);
		} else {
			const path = rel == "" ? e : `${rel}/${e}`;
			if (globMatch(g, path)) found.push(path);
		}
	}
}

// Files under `base` matching `pattern`, anchored at `base`, sorted, one per line.
function listGlob(base: string, pattern: string): Result<string, string> {
	const g = compileGlob(pattern.startsWith("/") ? pattern : `/${pattern}`);
	if (!g.ok) return Result.err(`glob('${pattern}'): ${g.error}`);
	const found: string[] = [];
	if (exists(base)) walkGlob(base, "", g.value, new HashSet<string>(), found);
	return Result.ok(found.sort().join("\n"));
}

function hostBuildGlob(call: HostCall, args: RaiserValue[]): RaiserValue {
	const base = unboxString(call, args[0]);
	const pattern = unboxString(call, args[1]);
	const earlier = globsListed.find((g: GlobListing): boolean => g.base == base && g.pattern == pattern);
	if (earlier != null) return boxString(call, earlier.listing);
	const listed = listGlob(base, pattern);
	if (!listed.ok) {
		raiseFromHost(call, listed.error, false);
		return boxString(call, "");
	}
	globsListed.push({ base, pattern, listing: listed.value });
	return boxString(call, listed.value);
}

function hostBuildMscExe(call: HostCall, args: RaiserValue[]): RaiserValue {
	exeRead = true;
	return boxString(call, compilerExe);
}

function hostBuildOption(call: HostCall, args: RaiserValue[]): RaiserValue {
	const name = unboxString(call, args[0]);
	if (!declaredOptions.some((o: GraphOption): boolean => o.name == name)) declaredOptions.push({ name, description: unboxString(call, args[1]) });
	const value = givenOptions.get(name);
	return boxString(call, value == null ? "" : `=${value}`);
}

// `systemIntegrationOption`: whether build.ms uses the system's copy of a library. A name already
// declared answers as it did; otherwise the command line decides, then the fallback ("yes", "no" or "" for no).
function hostBuildSystemIntegration(call: HostCall, args: RaiserValue[]): RaiserValue {
	const name = unboxString(call, args[0]);
	const declared = declaredSystemLibs.find((l: SystemLibrary): boolean => l.name == name);
	if (declared != null) return boxString(call, declared.enabled ? "yes" : "no");
	const given = givenSystemLibs.get(name);
	const fallback = unboxString(call, args[1]);
	const enabled = given != null ? given : fallback == "yes";
	declaredSystemLibs.push({ name, enabled });
	return boxString(call, enabled ? "yes" : "no");
}

const WINDOWS_PROGRAM_EXTENSIONS = [".bat", ".cmd", ".com", ".exe"];

function programIn(dir: string, name: string): string {
	const full = join(dir, name);
	if (exists(full)) return realpath(full);
	if (platform != "windows") return "";
	for (const ext of env.get("PATHEXT").split(";")) {
		if (!WINDOWS_PROGRAM_EXTENSIONS.includes(ext.toLowerCase())) continue;
		if (exists(full + ext)) return realpath(full + ext);
	}
	return "";
}

// `findProgram`: each search prefix's bin/ first, then PATH, then the given directories; an absolute name is itself.
function hostBuildFindProgram(call: HostCall, args: RaiserValue[]): RaiserValue {
	const names = unboxString(call, args[0]).split("\n");
	const paths = unboxString(call, args[1]) == "" ? [] : unboxString(call, args[1]).split("\n");
	const found = ((): string => {
		for (const name of names) if (isAbsolute(name)) return name;
		for (const prefix of searchPrefixes) {
			for (const name of names) {
				const at = programIn(join(prefix, "bin"), name);
				if (at != "") return at;
			}
		}
		const onPath = env.get("PATH").split(platform == "windows" ? ";" : ":").filter((d: string): boolean => d != "");
		for (const dir of onPath) {
			for (const name of names) {
				const at = programIn(dir, name);
				if (at != "") return at;
			}
		}
		for (const dir of paths) {
			for (const name of names) {
				const at = programIn(dir, name);
				if (at != "") return at;
			}
		}
		return "";
	})();
	if (found == "") {
		const prefixes = searchPrefixes.length == 0 ? "no --search-prefix given" : `--search-prefix ${searchPrefixes.map((p: string): string => join(p, "bin")).join(", ")}`;
		raiseFromHost(call, `findProgram: no program named ${names.map((n: string): string => `'${n}'`).join(" or ")} found; searched ${prefixes}; PATH; ${paths.length == 0 ? "no extra directories" : paths.join(", ")}`, false);
	}
	return boxString(call, found);
}

// What the command line gives build.ms: every -Dname=value, then the flags msc already has
// for the standard options, each unless a -D names it.
function optionsGiven(opts: CliOptions): HashMap<string, string> {
	const given = new HashMap<string, string>();
	for (const o of opts.graphOptions) {
		const at = o.indexOf("=", 0);
		const earlier = given.get(o.slice(0, at));
		given.set(o.slice(0, at), `${earlier == null ? "" : `${earlier}\n`}${o.slice(at + 1, o.length)}`);
	}
	const defaults = newCliOptions();
	const implied = (name: string, value: string): void => { if (!given.has(name)) given.set(name, value); };
	if (opts.mode == MODE_RELEASE) implied("optimize", "ReleaseSafe");
	if (opts.mode == MODE_DANGER) implied("optimize", "ReleaseFast");
	if (opts.targetOs != defaults.targetOs) implied("os", opts.targetOs);
	if (opts.cpuTarget != defaults.cpuTarget) implied("cpu", opts.cpuTarget);
	if (opts.abi != defaults.abi) implied("abi", opts.abi);
	return given;
}

function unusedOptions(buildFile: string): ConfigureProblem[] {
	const problems: ConfigureProblem[] = [];
	const libs = declaredSystemLibs.map((l: SystemLibrary): string => l.name);
	for (const name of givenSystemLibs.keys()) {
		if (libs.includes(name)) continue;
		const declared = libs.length == 0 ? "it declares no system integration" : `it declares the system integrations ${libs.join(", ")}`;
		problems.push({ file: buildFile, line: 0, message: `the command line gives ${givenSystemFlags.get(name)!}${name}, which build.ms does not declare; ${declared}` });
	}
	const names = declaredOptions.map((o: GraphOption): string => o.name);
	for (const name of givenOptions.keys()) {
		if (names.includes(name)) continue;
		const declared = names.length == 0 ? "it declares none" : `it declares ${names.join(", ")}`;
		problems.push({ file: buildFile, line: 0, message: `the command line gives the option '${name}', which build.ms does not declare; ${declared}` });
	}
	return problems;
}

export interface ConfigureProblem {
	file: string;
	line: int32;
	message: string;
}

export function sourcePath(p: GraphPath): string {
	return resolve(p.sub, p.owner);
}

function live(run: RaiserContext, root: RaiserHostValue["root"]): RaiserHostValue {
	return { root, arrayHeap: run.vm!.arrayHeap, objectHeap: run.vm!.objectHeap };
}

function isNil(v: RaiserHostValue): boolean {
	return v.root.kind == RaiserValueKind.Nil;
}

function intOf(v: RaiserHostValue): int32 {
	return v.root.intVal as int32;
}

function isNode(v: RaiserHostValue): boolean {
	if (v.root.kind != RaiserValueKind.Object) return false;
	return !isNil(v.field("id")) && !isNil(v.field("kind")) && !isNil(v.field("deps"));
}

interface Reader {
	nodes: GraphNode[];
	seen: int32[];
	steps: HashMap<int32, RaiserHostValue>;
	sameAs: HashMap<int32, int32>;
	byShape: HashMap<string, int32>;
}

function pathShape(p: GraphPath | null, self: int32): string {
	if (p == null) return "-";
	return `${p.producer == self ? "self" : `${p.producer}`}:${p.producer < 0 ? p.owner : ""}:${p.sub}`;
}

// Everything a node does, without its id: two nodes with one shape do the same work.
function shapeOf(n: GraphNode): string {
	let s = `${n.kind}|${n.description}|${n.deps.join(",")}|${pathShape(n.entry, n.id)}|${pathShape(n.from, n.id)}|${n.os}|${n.cpu}|${n.abi}|${n.optimize}|${n.linkage}|${n.link.join(",")}|${n.lto}|${n.compiler}|${n.maxRss}|${n.timeout}|${n.skipForeignChecks}`;
	for (const a of n.argv) s = `${s}|${a.kind}:${a.text}:${pathShape(a.path, n.id)}`;
	s = `${s}|${pathShape(n.cwd, n.id)}`;
	for (const p of n.inputs) s = `${s}|in:${pathShape(p, n.id)}`;
	for (const f of n.files) s = `${s}|file:${f.sub}:${hashContent(f.bytes)}:${pathShape(f.from, n.id)}:${pathShape(f.dest, n.id)}`;
	return `${s}|${n.env.map((e: GraphEnv): string => `${e.name}=${e.value}:${pathShape(e.path, n.id)}`).join(",")}|${n.stdout}|${n.stderr}|${n.stdinBytes == null ? "-" : hashContent(n.stdinBytes)}|${pathShape(n.stdin, n.id)}|${n.clearEnv}|${n.sideEffects}|${n.expectExit}|${n.checks.map((c: GraphCheck): string => `${c.stderr}:${c.exact}:${hashContent(c.text)}`).join(",")}|${n.artifact}|${n.dest}|${n.defines.join(",")}|${n.separateDebug}|${n.style}|${n.guard == null ? "-" : n.guard}|${n.values.map((c: GraphConfigValue): string => `${c.name}:${c.kind}:${c.text}`).join("\n")}`;
}

// A node with the shape of one read before becomes that node, so a dependency's build function called
// twice with the same arguments builds once.
function keepOne(r: Reader, node: GraphNode): int32 {
	if (node.kind == "step") return node.id;
	const shape = shapeOf(node);
	const first = r.byShape.get(shape);
	if (first == null) {
		r.byShape.set(shape, node.id);
		return node.id;
	}
	r.sameAs.set(node.id, first);
	r.nodes.splice(r.nodes.indexOf(node), 1);
	return first;
}

function readPath(r: Reader, v: RaiserHostValue): GraphPath | null {
	if (isNil(v)) return null;
	const producer = v.field("producer");
	let id: int32 = -1;
	if (!isNil(producer)) id = readNode(r, producer);
	return { owner: v.field("owner").text(), sub: v.field("sub").text(), producer: id };
}

function readPaths(r: Reader, v: RaiserHostValue): GraphPath[] {
	const out: GraphPath[] = [];
	for (let i = 0; i < v.length(); i += 1) {
		const p = readPath(r, v.at(i));
		if (p != null) out.push(p);
	}
	return out;
}

function optionalField(v: RaiserHostValue, name: string): RaiserHostValue | null {
	const got = v.field(name);
	return isNil(got) ? null : got;
}

function readArgv(r: Reader, v: RaiserHostValue, node: GraphNode): void {
	const argv = v.field("argv");
	for (let i = 0; i < argv.length(); i += 1) {
		const a = argv.at(i);
		node.argv.push({ kind: intOf(a.field("kind")) as ArgKind, text: a.field("text").text(), path: readPath(r, a.field("path")) });
	}
}

function installedHeaders(r: Reader, node: GraphNode, library: RaiserHostValue): GraphPath | null {
	const headers = optionalField(library, "headers");
	if (headers == null) return null;
	const tree = readNode(r, headers);
	if (!node.deps.includes(tree)) node.deps.push(tree);
	return { owner: "", sub: "", producer: tree };
}

function readNode(r: Reader, v: RaiserHostValue): int32 {
	const id = intOf(v.field("id"));
	const same = r.sameAs.get(id);
	if (same != null) return same;
	if (r.seen.includes(id)) return id;
	r.seen.push(id);
	const node: GraphNode = {
		id, kind: v.field("kind").text(), name: "", description: v.field("description").text(), deps: [],
		entry: null, from: null, os: "", cpu: "", abi: "", optimize: 0, linkage: 0, link: [], lto: -1, compiler: -1, defines: [],
		argv: [], cwd: null, inputs: [], env: [], stdout: false, stderr: false, stdinBytes: null, stdin: null, clearEnv: false, sideEffects: false, expectExit: -1, checks: [], artifact: -1, dest: "", files: [], style: 0, guard: null, values: [], separateDebug: false,
		maxRss: unboxFloat(v.field("maxRss").root), timeout: 0, skipForeignChecks: false, hasMake: false,
	};
	r.nodes.push(node);
	if (node.kind == "step" && !isNil(v.field("make"))) {
		node.hasMake = true;
		r.steps.set(id, v);
	}
	const deps = v.field("deps");
	for (let i = 0; i < deps.length(); i += 1) {
		const dep = readNode(r, deps.at(i));
		if (!node.deps.includes(dep)) node.deps.push(dep);
	}
	if (node.kind == "executable" || node.kind == "test" || node.kind == "library") {
		const entry = optionalField(v, "entry");
		if (entry != null) node.entry = readPath(r, entry);
		const target = v.field("target");
		node.os = target.field("os").text();
		node.cpu = target.field("cpu").text();
		node.abi = target.field("abi").text();
		node.optimize = intOf(v.field("optimize"));
		const defines = v.field("defines");
		for (let i = 0; i < defines.length(); i += 1) node.defines.push(defines.at(i).text());
		readArgv(r, v, node);
	}
	if (node.kind == "executable" || node.kind == "test") {
		const link = v.field("link");
		for (let i = 0; i < link.length(); i += 1) {
			const lib = readNode(r, link.at(i));
			if (!node.link.includes(lib)) node.link.push(lib);
			const tree = installedHeaders(r, node, link.at(i));
			if (tree != null) node.argv.push({ kind: ArgKind.File, text: "--passC=-I", path: tree });
		}
		const lto = optionalField(v, "lto");
		if (lto != null) node.lto = intOf(lto);
		const compiler = optionalField(v, "compiler");
		if (compiler != null) node.compiler = readNode(r, compiler);
	}
	if (node.kind == "library") {
		node.linkage = intOf(v.field("linkage"));
		const from = optionalField(v, "from");
		if (from != null) node.from = readPath(r, from);
	}
	if (node.kind == "command") {
		readArgv(r, v, node);
		node.cwd = readPath(r, v.field("cwd"));
		node.inputs = readPaths(r, v.field("inputs"));
		const env = v.field("env");
		for (let i = 0; i < env.length(); i += 1) {
			const e = env.at(i);
			node.env.push({ name: e.field("name").text(), value: e.field("value").text(), path: readPath(r, e.field("path")) });
		}
		node.stdout = v.field("stdout").root.intVal != 0;
		node.stderr = v.field("stderr").root.intVal != 0;
		const stdinBytes = optionalField(v, "stdinBytes");
		if (stdinBytes != null) node.stdinBytes = stdinBytes.text();
		node.stdin = readPath(r, v.field("stdinPath"));
		node.clearEnv = v.field("clearEnv").root.intVal != 0;
		node.sideEffects = v.field("hasSideEffects").root.intVal != 0;
		node.timeout = unboxFloat(v.field("timeout").root);
		node.skipForeignChecks = v.field("skipForeignChecks").root.intVal != 0;
		const expectedExit = optionalField(v, "expectedExit");
		if (expectedExit != null) node.expectExit = intOf(expectedExit);
		const checks = v.field("checks");
		for (let i = 0; i < checks.length(); i += 1) {
			const c = checks.at(i);
			node.checks.push({ stderr: intOf(c.field("stream")) == 1, exact: c.field("exact").root.intVal != 0, text: c.field("text").text() });
		}
	}
	if (node.kind == "install") {
		const artifact = optionalField(v, "artifact");
		if (artifact != null) {
			node.artifact = readNode(r, artifact);
			const tree = artifact.field("kind").text() == "library" ? installedHeaders(r, node, artifact) : null;
			if (tree != null) node.inputs.push(tree);
		}
		node.from = readPath(r, v.field("source"));
		node.dest = v.field("dest").text();
	}
	if (node.kind == "checkFile") {
		node.from = readPath(r, v.field("source"));
		const checks = v.field("checks");
		for (let i = 0; i < checks.length(); i += 1) {
			const c = checks.at(i);
			node.checks.push({ stderr: false, exact: c.field("exact").root.intVal != 0, text: c.field("text").text() });
		}
	}
	if (node.kind == "configHeader") {
		node.style = intOf(v.field("style"));
		node.from = readPath(r, v.field("template"));
		node.dest = v.field("includePath").text();
		const guard = optionalField(v, "includeGuard");
		if (guard != null) node.guard = guard.text();
		const values = v.field("values");
		for (let i = 0; i < values.length(); i += 1) {
			const c = values.at(i);
			node.values.push({ name: c.field("name").text(), kind: intOf(c.field("kind")), text: c.field("text").text() });
		}
	}
	if (node.kind == "objCopy") {
		node.from = readPath(r, v.field("input"));
		node.dest = v.field("basename").text();
		node.separateDebug = v.field("separateDebug").root.intVal != 0;
		readArgv(r, v, node);
	}
	if (node.kind == "writeFiles" || node.kind == "updateSourceFiles") {
		const files = v.field("files");
		for (let i = 0; i < files.length(); i += 1) {
			const f = files.at(i);
			node.files.push({ sub: f.field("sub").text(), bytes: f.field("bytes").text(), from: readPath(r, f.field("from")), dest: readPath(r, f.field("dest")) });
		}
	}
	return keepOne(r, node);
}

export function nodeById(g: BuildGraph, id: int32): GraphNode {
	for (const n of g.nodes) if (n.id == id) return n;
	throw new Error(`internal: the build graph has no node ${id}`);
}

// Every host function build.ms can call while it is configured, and what makes a cached graph
// stay true to what the function returned: a function not covered here is refused by a test.
const HOST_FUNCTIONS: { name: string; fn: RaiserHostFn; capability: HostCapability; covered: string }[] = [
	{ name: "msBuildOption", fn: hostBuildOption, capability: HostCapability.Pure, covered: "configureKey: the -D options" },
	{ name: "msBuildGlob", fn: hostBuildGlob, capability: HostCapability.Pure, covered: "CachedGraph.globs: each listing is taken again" },
	{ name: "msBuildMscExe", fn: hostBuildMscExe, capability: HostCapability.Pure, covered: "CachedGraph.exe: the path read, compared with the running compiler's" },
	{ name: "msBuildSystemIntegration", fn: hostBuildSystemIntegration, capability: HostCapability.Pure, covered: "configureKey: the -fsys choices; the fallback is build.ms's own text" },
	{ name: "msBuildFindProgram", fn: hostBuildFindProgram, capability: HostCapability.FileRead, covered: "FileRead: a configure that called it is never cached" },
];

function configureOptions(opts: CliOptions): CliOptions {
	const raiser = newCliOptions();
	raiser.command = "build";
	raiser.target = Target.Raiser;
	raiser.targetExplicit = true;
	raiser.projectRoot = opts.projectRoot;
	raiser.resolve = opts.resolve;
	raiser.viaChunks = true;
	raiser.viaArtifact = true;
	raiser.vmIterations = opts.vmIterations;
	seedOptionDefines(raiser);
	return raiser;
}

function configurerFiles(buildFile: string): { record: string; artifact: string } {
	const dir = join(dirname(buildFile), "out/.configure");
	return { record: join(dir, "configurer.json"), artifact: join(dir, "configurer.bin") };
}

function savedConfigurer(buildFile: string, raiser: CliOptions, loaded: string[], routines: HostRoutines): RaiserModule | null {
	const files = configurerFiles(buildFile);
	if (!exists(files.record) || !exists(files.artifact)) return null;
	const parsed = parseJson(try readFile(files.record) catch "");
	if (!parsed.ok) return null;
	const s: SavedConfigurer = jsonValueToStruct(parsed.value, null as SavedConfigurer | null);
	const hashes = raiser.cacheState.fileHashes;
	if (s.format != CONFIGURE_FORMAT || s.compiler != compilerStamp(raiser.cacheState) || s.defines != defineIdentity(raiser.defines)) return null;
	if (s.sources.length != s.hashes.length || hashFile(hashes, files.artifact) != s.artifact) return null;
	for (let i = 0; i < s.sources.length; i += 1) {
		if (hashFile(hashes, s.sources[i]) != s.hashes[i]) return null;
	}
	const bytes = readFileBytes(files.artifact);
	if (!bytes.ok) return null;
	const artifact: uint8[] = [];
	for (let i = 0; i < bytes.value.length; i += 1) artifact.push(bytes.value[i]);
	const module = loadRaiserArtifact(artifact, RAISER_RUNTIME_FINGERPRINT, definedValue(raiser.defines, "os"), routines);
	if (!module.ok) return null;
	for (const source of s.sources) loaded.push(source);
	return module.value;
}

function saveConfigurer(buildFile: string, raiser: CliOptions, loaded: string[], bytes: uint8[]): void {
	const files = configurerFiles(buildFile);
	ensureDir(dirname(files.artifact));
	const staged = `${files.artifact}.${pid}`;
	if (!writeFileBytes(staged, bytes).ok) return;
	if (!rename(staged, files.artifact).ok) return;
	const s: SavedConfigurer = {
		format: CONFIGURE_FORMAT, compiler: compilerStamp(raiser.cacheState), defines: defineIdentity(raiser.defines),
		sources: loaded, hashes: loaded.map((p: string): string => hashFile(raiser.cacheState.fileHashes, p)), artifact: hashFile(raiser.cacheState.fileHashes, files.artifact),
	};
	atomicWriteFile(files.record, jsonStringify(s));
}

export function configure(buildFile: string, opts: CliOptions, loaded: string[] = []): Result<BuildGraph, ConfigureProblem[]> {
	const raiser = configureOptions(opts);
	givenOptions = optionsGiven(opts);
	declaredOptions = [];
	givenSystemLibs = systemLibsGiven(opts);
	givenSystemFlags = systemFlagsGiven(opts);
	declaredSystemLibs = [];
	searchPrefixes = opts.graphSearchPrefixes;
	globsListed = [];
	exeRead = false;
	const routines = compileHostRoutines(raiser.system);
	routines.loopLimit = raiser.vmIterations;
	for (const h of HOST_FUNCTIONS) storeHostIn(routines, h.name, h.fn, h.capability, false);
	const problems: ConfigureProblem[] = [];
	raiser.structuredErrorHook = (file: string, e: ModuleError): void => {
		problems.push({ file: file == "" ? buildFile : file, line: e.line, message: e.message });
	};
	raiser.recoverable = true;
	let compiled = savedConfigurer(buildFile, raiser, loaded, routines);
	if (compiled == null) {
		const artifact: uint8[][] = [];
		try {
			compiled = compileRaiser(buildFile, raiser, null, true, false, loaded, routines, artifact);
		} catch (e) {
			if (e.message != BUILD_STOPPED) problems.push({ file: buildFile, line: 0, message: `internal: ${e.message}` });
		}
		const foldsReadTheCommandLine = routines.unrecordedCalls != 0;
		if (compiled != null && artifact.length == 1 && !foldsReadTheCommandLine) saveConfigurer(buildFile, raiser, loaded, artifact[0]);
	}
	if (compiled == null) return Result.err(problems);
	const run = runRaiser(compiled, [buildFile], (line: string): void => { console.log(line); }, false, buildFile, false, null, false, routines);
	if (run.lastError != "") return Result.err([{ file: buildFile, line: 0, message: run.lastError }]);
	const unused = unusedOptions(buildFile);
	if (unused.length > 0) return Result.err(unused);
	const r: Reader = { nodes: [], seen: [], steps: new HashMap<int32, RaiserHostValue>(), sameAs: new HashMap<int32, int32>(), byShape: new HashMap<string, int32>() };
	const graph: BuildGraph = { buildFile, nodes: r.nodes, exportNames: [], exportIds: [], defaultId: -1, options: declaredOptions, systemLibraries: declaredSystemLibs, run, steps: r.steps };
	for (const exported of compiled.exports) {
		if (exported.global < 0) continue;
		const v = live(run, run.vm!.globals[exported.global]);
		if (!isNode(v)) continue;
		graph.exportNames.push(exported.name);
		graph.exportIds.push(readNode(r, v));
	}
	const fallback = live(run, run.lastResult);
	if (isNode(fallback)) graph.defaultId = readNode(r, fallback);
	for (let i = 0; i < graph.exportNames.length; i += 1) {
		const n = nodeById(graph, graph.exportIds[i]);
		if (n.name == "") n.name = graph.exportNames[i];
	}
	for (const n of graph.nodes) {
		if (n.name == "" && n.entry != null && n.id == graph.defaultId) n.name = basename(n.entry!.sub).replace(".ms", "");
		if (n.name == "" && n.entry != null) n.name = `.graph/${basename(n.entry!.sub).replace(".ms", "")}-${hashContent(shapeOf(n)).slice(0, 8)}`;
	}
	return Result.ok(graph);
}

function systemLibsGiven(opts: CliOptions): HashMap<string, boolean> {
	const given = new HashMap<string, boolean>();
	for (const entry of opts.graphSystemLibs) given.set(entry.slice(entry.indexOf(":", 0) + 1, entry.length), entry.startsWith("on:"));
	return given;
}

function systemFlagsGiven(opts: CliOptions): HashMap<string, string> {
	const flags = new HashMap<string, string>();
	for (const entry of opts.graphSystemLibs) flags.set(entry.slice(entry.indexOf(":", 0) + 1, entry.length), entry.startsWith("on:") ? "-fsys=" : "-fno-sys=");
	return flags;
}

function configureKey(opts: CliOptions): string {
	const given = optionsGiven(opts);
	const names = given.keys().toArray().sort();
	let key = `${CONFIGURE_FORMAT}\n${compilerStamp(opts.cacheState)}\n`;
	for (const name of names) key = `${key}-D${name}=${given.get(name)!}\n`;
	const libs = systemLibsGiven(opts);
	for (const name of libs.keys().toArray().sort()) key = `${key}-fsys:${name}=${libs.get(name)!}\n`;
	return key;
}

function cacheFile(buildFile: string, key: string): string {
	return join(dirname(buildFile), `out/.configure/${hashContent(key).slice(0, 16)}.json`);
}

function cachedGraph(hashes: FileHashes, buildFile: string, key: string): BuildGraph | null {
	const file = cacheFile(buildFile, key);
	if (!exists(file)) return null;
	const parsed = parseJson(try readFile(file) catch "");
	if (!parsed.ok) return null;
	const c: CachedGraph = jsonValueToStruct(parsed.value, null as CachedGraph | null);
	if (c.format != CONFIGURE_FORMAT || c.key != key || c.sources.length != c.hashes.length) return null;
	for (let i = 0; i < c.sources.length; i += 1) {
		if (hashFile(hashes, c.sources[i]) != c.hashes[i]) return null;
	}
	if (c.exe != "" && c.exe != compilerExe) return null;
	for (const g of c.globs) {
		const now = listGlob(g.base, g.pattern);
		if (!now.ok || now.value != g.listing) return null;
	}
	return { buildFile, nodes: c.nodes, exportNames: c.exportNames, exportIds: c.exportIds, defaultId: c.defaultId, options: c.options, systemLibraries: c.systemLibraries, run: null, steps: new HashMap<int32, RaiserHostValue>() };
}

function saveGraph(hashes: FileHashes, g: BuildGraph, key: string, loaded: string[]): void {
	const c: CachedGraph = {
		format: CONFIGURE_FORMAT, key, sources: loaded, hashes: loaded.map((p: string): string => hashFile(hashes, p)), globs: globsListed, exe: exeRead ? compilerExe : "",
		nodes: g.nodes, exportNames: g.exportNames, exportIds: g.exportIds, defaultId: g.defaultId, options: g.options, systemLibraries: g.systemLibraries,
	};
	ensureDir(dirname(cacheFile(g.buildFile, key)));
	atomicWriteFile(cacheFile(g.buildFile, key), jsonStringify(c));
}

// The graph of the last configure when nothing it loaded, the compiler or the options changed;
// otherwise a fresh configure, cached unless build.ms read a file (the key would not know which).
export function configureCached(buildFile: string, opts: CliOptions): Result<BuildGraph, ConfigureProblem[]> {
	const key = configureKey(opts);
	const cached = cachedGraph(opts.cacheState.fileHashes, buildFile, key);
	if (cached != null) return Result.ok(cached);
	const loaded: string[] = [];
	const fresh = configure(buildFile, opts, loaded);
	if (fresh.ok && fresh.value.run!.vm!.restrictedReads == 0) saveGraph(opts.cacheState.fileHashes, fresh.value, key, loaded);
	return fresh;
}
