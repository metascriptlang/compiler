import { Node, NodeKind, bindSym, expansionFile } from "std/meta";
import { isAbsolute, resolve, join } from "std/fs/path";
import { removeAll } from "std/fs";

export enum Optimize { Debug, ReleaseSafe, ReleaseFast }

export enum Linkage { Static, Dynamic }

export enum LtoMode { None, Full, Thin }

export interface Target {
	os: string;
	cpu: string;
	abi: string;
}

export interface LazyPath {
	owner: string;
	sub: string;
	producer: BuildNode | null;
}

export enum ArgKind { Text, File, OutputFile, OutputDir, DepFile, SystemLib, PkgConfigLib, PkgConfigLibForced }

export interface CommandArg {
	kind: ArgKind;
	text: string;
	path: LazyPath | null;
}

export enum CheckedStream { StdOut, StdErr }

export interface OutputCheck {
	stream: CheckedStream;
	exact: boolean;
	text: string;
}

export interface EnvVar {
	name: string;
	value: string;
	path: LazyPath | null;
}

let nextId: int32 = 0;

export class BuildNode {
	id: int32;
	kind: string;
	description: string;
	deps: BuildNode[];
	maxRss: number;
	constructor(kind: string, description: string) {
		nextId += 1;
		this.id = nextId;
		this.kind = kind;
		this.description = description;
		this.deps = [];
		this.maxRss = 0;
	}
}

export function pathFrom(owner: string, sub: string): LazyPath {
	return { owner, sub, producer: null };
}

export macro path(sub: Node): Node {
	const file = expansionFile();
	const owner: Node = { kind: NodeKind.StringLiteral, line: sub.line, column: sub.column, value: file.substring(0, file.lastIndexOf("/")) };
	return { kind: NodeKind.CallExpr, line: sub.line, column: sub.column, callee: bindSym("pathFrom"), arguments: [owner, sub], isDirectCall: false, resolvedOverloadIdx: -1 };
}

extern function msBuildGlob(base: string, pattern: string): string;

export function globFrom(owner: string, pattern: string): LazyPath[] {
	const listing = msBuildGlob(owner, pattern);
	return listing == "" ? [] : listing.split("\n").map((sub: string): LazyPath => pathFrom(owner, sub));
}

// The files matching `pattern` under the directory of the file that calls `glob()`, sorted;
// dot-directories are not entered. The configure cache lists them again before reusing a graph.
export macro glob(pattern: Node): Node {
	const file = expansionFile();
	const owner: Node = { kind: NodeKind.StringLiteral, line: pattern.line, column: pattern.column, value: file.substring(0, file.lastIndexOf("/")) };
	return { kind: NodeKind.CallExpr, line: pattern.line, column: pattern.column, callee: bindSym("globFrom"), arguments: [owner, pattern], isDirectCall: false, resolvedOverloadIdx: -1 };
}

export function file(this dir: LazyPath, sub: string): LazyPath {
	return { owner: dir.owner, sub: join(dir.sub, sub), producer: dir.producer };
}

export function resolved(this p: LazyPath): string {
	if (p.producer != null) throw new Error(`${p.sub} is an output of node ${p.producer.id}; its path exists only while the graph runs`);
	return resolve(p.sub, p.owner);
}

function dependOn(node: BuildNode, p: LazyPath): void {
	const producer = p.producer;
	if (producer != null && !node.deps.includes(producer)) node.deps.push(producer);
}

function generated(node: BuildNode, sub: string): LazyPath {
	return { owner: "", sub, producer: node };
}

export class Compile extends BuildNode {
	argv: CommandArg[];
	constructor(kind: string) {
		super(kind, "");
		this.argv = [];
	}
}

export class Library extends Compile {
	linkage: Linkage;
	entry: LazyPath | null;
	from: LazyPath | null;
	target: Target;
	optimize: Optimize;
	defines: string[];
	headers: WriteFiles | null;
	constructor(linkage: Linkage, entry: LazyPath | null, from: LazyPath | null, target: Target, optimize: Optimize) {
		super("library");
		this.headers = null;
		this.linkage = linkage;
		this.entry = entry;
		this.from = from;
		this.target = target;
		this.optimize = optimize;
		this.defines = [];
		if (entry != null) dependOn(this, entry);
		if (from != null) dependOn(this, from);
	}
}

export class Executable extends Compile {
	entry: LazyPath;
	target: Target;
	optimize: Optimize;
	link: Library[];
	lto: LtoMode | null;
	compiler: Executable | null;
	defines: string[];
	constructor(entry: LazyPath, target: Target, optimize: Optimize, link: Library[], lto: LtoMode | null, compiler: Executable | null) {
		super("executable");
		this.entry = entry;
		this.target = target;
		this.optimize = optimize;
		this.link = link;
		this.lto = lto;
		this.compiler = compiler;
		this.defines = [];
		dependOn(this, entry);
		for (const lib of link) {
			if (!this.deps.includes(lib)) this.deps.push(lib);
		}
		if (compiler != null) this.deps.push(compiler);
	}
}

export class Command extends BuildNode {
	argv: CommandArg[];
	cwd: LazyPath | null;
	inputs: LazyPath[];
	env: EnvVar[];
	stdout: boolean;
	stderr: boolean;
	stdinBytes: string | null;
	stdinPath: LazyPath | null;
	clearEnv: boolean;
	hasSideEffects: boolean;
	expectedExit: int32 | null;
	checks: OutputCheck[];
	timeout: number;
	skipForeignChecks: boolean;
	constructor() {
		super("command", "");
		this.argv = [];
		this.cwd = null;
		this.inputs = [];
		this.env = [];
		this.stdout = false;
		this.stderr = false;
		this.stdinBytes = null;
		this.stdinPath = null;
		this.clearEnv = false;
		this.hasSideEffects = false;
		this.expectedExit = null;
		this.checks = [];
		this.timeout = 0;
		this.skipForeignChecks = false;
	}
}

export class Install extends BuildNode {
	artifact: BuildNode | null;
	source: LazyPath | null;
	dest: string;
	constructor(artifact: BuildNode | null, source: LazyPath | null, dest: string) {
		super("install", "");
		this.artifact = artifact;
		this.source = source;
		this.dest = dest;
		if (artifact != null) this.deps.push(artifact);
		if (source != null) dependOn(this, source);
	}
}

export class CustomStep extends BuildNode {
	make: (() => void) | null;
	constructor(description: string, inputs: BuildNode[], make: (() => void) | null) {
		super("step", description);
		this.make = make;
		for (const input of inputs) {
			if (!this.deps.includes(input)) this.deps.push(input);
		}
	}
}

export function host(): Target {
	return { os: "", cpu: "", abi: "" };
}

extern function msBuildMscExe(): string;

export function mscExe(): string {
	return msBuildMscExe();
}

extern function msBuildSystemIntegration(name: string, fallback: string): string;

export interface SystemIntegrationConfig {
	default?: boolean;
}

// `-fsys=name` or `-fno-sys=name`: whether this build uses the system's copy of the library `name`,
// else `default`, else false. The command line may name only what build.ms declares here.
export function systemIntegrationOption(name: string, config: SystemIntegrationConfig = {}): boolean {
	if (name == "" || name.includes("\n")) throw new Error(`systemIntegrationOption: '${name}' is not a library name`);
	const fallback = config.default;
	return msBuildSystemIntegration(name, fallback == null ? "" : fallback ? "yes" : "no") == "yes";
}

extern function msBuildFindProgram(names: string, paths: string): string;

// The path of the first of `names` found in each `--search-prefix`'s bin/, then PATH, then `paths`;
// an absolute name is returned as it is. Stops the build naming what it searched when none is found.
export function findProgram(names: string[], paths: string[] = []): string {
	if (names.length == 0) throw new Error("findProgram() needs at least one program name");
	for (const name of names) if (name == "" || name.includes("\n")) throw new Error(`findProgram: '${name}' is not a program name`);
	return msBuildFindProgram(names.join("\n"), paths.join("\n"));
}

extern function msBuildOption(name: string, description: string): string;

function givenEach(name: string, description: string): string[] | null {
	const text = msBuildOption(name, description);
	return text == "" ? null : text.slice(1, text.length).split("\n");
}

function given(name: string, description: string): string | null {
	const each = givenEach(name, description);
	if (each == null) return null;
	if (each.length > 1) throw new Error(`${name}: given ${each.length} times, and it takes one value`);
	return each[0];
}

// `msc build -Dname=value`; a bare `-Dname` gives "true". Null when the command line does not name it.
export function option(name: string, description: string): string | null {
	return given(name, description);
}

export function option(name: string, description: string, fallback: string): string {
	return given(name, `${description} (default ${fallback})`) ?? fallback;
}

export function option(name: string, description: string, fallback: number): number {
	const text = given(name, `${description} (default ${fallback})`);
	if (text == null) return fallback;
	const value = Number(text);
	if (text.trim() == "" || Number.isNaN(value)) throw new Error(`${name}: '${text}' is not a number`);
	return value;
}

export function option(name: string, description: string, fallback: boolean): boolean {
	const text = given(name, `${description} (default ${fallback})`);
	if (text == null) return fallback;
	if (text != "true" && text != "false") throw new Error(`${name}: '${text}' is not true or false`);
	return text == "true";
}

export function option(name: string, description: string, fallback: string[]): string[] {
	return givenEach(name, `${description} (one -D${name}= for each; default ${fallback.length == 0 ? "none" : fallback.join(", ")})`) ?? fallback;
}

export function enumOptionFrom(name: string, description: string, fallback: int32, values: int32[], names: string[]): int32 {
	const text = given(name, `${description} (${names.join(", ")}; default ${names[values.indexOf(fallback)]})`);
	if (text == null) return fallback;
	const at = names.indexOf(text);
	if (at < 0) throw new Error(`${name}: '${text}' is not one of ${names.join(", ")}`);
	return values[at];
}

export macro enumOption(name: Node, description: Node, fallback: Node): Node {
	const choices = getTypeArg();
	if (choices.kind != NodeKind.EnumDecl) error("enumOption<E>(name, description, fallback): E must be an enum", choices);
	const values: Node[] = [];
	const names: Node[] = [];
	for (let i = 0; i < choices.enumMembers.length; i += 1) {
		const value: number = choices.enumValues.length == choices.enumMembers.length ? choices.enumValues[i] : i;
		values.push({ kind: NodeKind.NumberLiteral, line: name.line, column: name.column, value: value as int64, isFloat: false, intVal: value as int64, outOfRangeText: "", isBitPattern: false });
		names.push({ kind: NodeKind.StringLiteral, line: name.line, column: name.column, value: choices.enumMembers[i] });
	}
	const chosen: Node = {
		kind: NodeKind.CallExpr, line: name.line, column: name.column, callee: bindSym("enumOptionFrom"), isDirectCall: false, resolvedOverloadIdx: -1,
		arguments: [
			name, description,
			{ kind: NodeKind.TypeAssertion, line: name.line, column: name.column, asExpr: fallback, asType: "int32" },
			{ kind: NodeKind.ArrayLiteral, line: name.line, column: name.column, elements: values },
			{ kind: NodeKind.ArrayLiteral, line: name.line, column: name.column, elements: names },
		],
	};
	return { kind: NodeKind.TypeAssertion, line: name.line, column: name.column, asExpr: chosen, asType: choices.enumName };
}

// `-Doptimize=Debug|ReleaseSafe|ReleaseFast`, or `--release` / `--danger`; Debug otherwise.
export function standardOptimizeOption(): Optimize {
	const given = option("optimize", "Debug, ReleaseSafe or ReleaseFast; --release and --danger name the last two");
	if (given == null || given == "Debug") return Optimize.Debug;
	if (given == "ReleaseSafe") return Optimize.ReleaseSafe;
	if (given == "ReleaseFast") return Optimize.ReleaseFast;
	throw new Error(`optimize: '${given}' is not Debug, ReleaseSafe or ReleaseFast`);
}

// `--os`, `--cpu` and `--abi` (or `-Dos=` …); the host for each one not given.
export function standardTargetOptions(): Target {
	return {
		os: option("os", "the target os, as --os takes it") ?? "",
		cpu: option("cpu", "the target cpu, as --cpu takes it") ?? "",
		abi: option("abi", "the libc of a linux target, as --abi takes it") ?? "",
	};
}

export interface ExecutableOptions {
	entry: LazyPath;
	target?: Target;
	optimize?: Optimize;
	link?: Library[];
	lto?: LtoMode;
	compiler?: Executable;
	maxRss?: number;
	defines?: string[];
	trimpath?: boolean;
}

export function executable(o: ExecutableOptions): Executable {
	const made = new Executable(o.entry, o.target ?? host(), o.optimize ?? Optimize.Debug, o.link ?? [], o.lto ?? null, o.compiler ?? null);
	made.maxRss = o.maxRss ?? 0;
	made.defines = o.defines ?? [];
	if (o.trimpath ?? false) addCompileText(made, "--trimpath");
	return made;
}

export interface LibraryOptions {
	linkage: Linkage;
	entry?: LazyPath;
	from?: LazyPath;
	target?: Target;
	optimize?: Optimize;
	defines?: string[];
}

export function library(o: LibraryOptions): Library {
	const entry = o.entry ?? null;
	const from = o.from ?? null;
	if ((entry == null) == (from == null)) throw new Error("library() takes exactly one of entry (a MetaScript module to compile) or from (a built file)");
	const made = new Library(o.linkage, entry, from, o.target ?? host(), o.optimize ?? Optimize.Debug);
	made.defines = o.defines ?? [];
	return made;
}

export interface CSourceFiles {
	root: LazyPath;
	files: string[];
	flags?: string[];
}

export interface CSourceFile {
	file: LazyPath;
	flags?: string[];
}

function carried(by: string, text: string): string {
	if (text.includes(" ") || text.includes("\t")) throw new Error(`${by}: '${text}' has whitespace, which a compiler flag cannot carry`);
	return text;
}

function addCompileText(c: Compile, text: string): void {
	c.argv.push({ kind: ArgKind.Text, text, path: null });
}

function addCompilePath(c: Compile, prefix: string, p: LazyPath): void {
	c.argv.push({ kind: ArgKind.File, text: prefix, path: p });
	dependOn(c, p);
}

function addCFlags(c: Compile, by: string, flags: string[]): void {
	addCompileText(c, `--cflags=${flags.map((flag: string): string => carried(by, flag)).join(" ")}`);
}

export function addCSourceFiles(this c: Compile, o: CSourceFiles): void {
	addCFlags(c, "addCSourceFiles", o.flags ?? []);
	for (const sub of o.files) {
		if (isAbsolute(sub)) throw new Error(`addCSourceFiles takes paths relative to root, and '${sub}' is absolute`);
		addCompilePath(c, "--compile=", o.root.file(sub));
	}
}

export function addCSourceFile(this c: Compile, o: CSourceFile): void {
	addCFlags(c, "addCSourceFile", o.flags ?? []);
	addCompilePath(c, "--compile=", o.file);
}

export function addIncludePath(this c: Compile, dir: LazyPath): void {
	addCompilePath(c, "--passC=-I", dir);
}

export function addCMacro(this c: Compile, name: string, value: string): void {
	addCompileText(c, `--passC=-D${carried("addCMacro", `${name}=${value}`)}`);
}

export enum UsePkgConfig { No, Yes, Force }

export interface LinkSystemLibraryOptions {
	usePkgConfig?: UsePkgConfig;
}

const SYSTEM_LIB_KINDS = [ArgKind.SystemLib, ArgKind.PkgConfigLib, ArgKind.PkgConfigLibForced];

export function linkSystemLibrary(this c: Compile, name: string, o: LinkSystemLibraryOptions = {}): void {
	const kind = SYSTEM_LIB_KINDS[(o.usePkgConfig ?? UsePkgConfig.Yes) as int32];
	c.argv.push({ kind, text: carried("linkSystemLibrary", name), path: null });
}

export type Arg = string | LazyPath | Executable;

export interface RunOptions {
	env?: Record<string, Arg>;
	cwd?: LazyPath;
	inputs?: LazyPath[];
	expectExitCode?: int32;
	description?: string;
	maxRss?: number;
	timeout?: number;
	skipForeignChecks?: boolean;
}

function withOptions(c: Command, o: RunOptions): Command {
	const env = o.env;
	if (env != null) {
		for (const [name, value] of env) c.setEnvironmentVariable(name, value);
	}
	if (o.cwd != null) c.setCwd(o.cwd);
	for (const p of o.inputs ?? []) c.addFileInput(p);
	if (o.expectExitCode != null) c.expectExitCode(o.expectExitCode);
	if (o.description != null) c.describe(o.description);
	c.maxRss = o.maxRss ?? 0;
	c.timeout = o.timeout ?? 0;
	c.skipForeignChecks = o.skipForeignChecks ?? false;
	if (c.timeout < 0 || Number.isNaN(c.timeout)) throw new Error(`timeout: ${c.timeout} is not a number of milliseconds`);
	return c;
}

function fileOf(a: LazyPath | Executable): LazyPath {
	if (a instanceof Executable) return a.getEmittedBin();
	return a;
}

function addArg(c: Command, a: Arg): void {
	if (typeof a == "string") c.argv.push({ kind: ArgKind.Text, text: a, path: null });
	else c.addFileArg(fileOf(a));
}

export function systemCommand<A extends Arg>(argv: A[], o: RunOptions = {}): Command {
	if (argv.length == 0) throw new Error("systemCommand() needs the program as its first argument");
	const c = new Command();
	for (const a of argv) addArg(c, a);
	return withOptions(c, o);
}

export interface FmtOptions {
	paths: LazyPath[];
	excludePaths?: LazyPath[];
	check?: boolean;
}

function addUnhashedPath(c: Command, prefix: string, p: LazyPath): void {
	if (p.producer == null) c.addArgs([`${prefix}${p.resolved()}`]);
	else c.addPrefixedFileArg(prefix, p);
}

export function fmt(o: FmtOptions): Command {
	const c = systemCommand([mscExe(), "fmt"], { expectExitCode: 0 });
	if (o.check ?? false) c.addArgs(["--check"]);
	for (const p of o.paths) addUnhashedPath(c, "", p);
	for (const p of o.excludePaths ?? []) addUnhashedPath(c, "--exclude=", p);
	c.hasSideEffects = true;
	return c;
}

export function addArgs(this c: Command, args: string[]): void {
	for (const text of args) c.argv.push({ kind: ArgKind.Text, text, path: null });
}

export function addFileArg(this c: Command, p: LazyPath): void {
	c.addPrefixedFileArg("", p);
}

export function addPrefixedFileArg(this c: Command, prefix: string, p: LazyPath): void {
	c.argv.push({ kind: ArgKind.File, text: prefix, path: p });
	dependOn(c, p);
}

export function getEmittedBin(this a: Executable): LazyPath {
	return generated(a, "");
}

export function addArtifactArg(this c: Command, a: Executable): void {
	c.addPrefixedFileArg("", a.getEmittedBin());
}

export function addPrefixedArtifactArg(this c: Command, prefix: string, a: Executable): void {
	c.addPrefixedFileArg(prefix, a.getEmittedBin());
}

export function expectExitCode(this c: Command, code: int32): void {
	c.expectedExit = code;
}

export function expectStdOutEqual(this c: Command, bytes: string): void {
	c.checks.push({ stream: CheckedStream.StdOut, exact: true, text: bytes });
	if (c.expectedExit == null) c.expectExitCode(0);
}

export function expectStdErrEqual(this c: Command, bytes: string): void {
	c.checks.push({ stream: CheckedStream.StdErr, exact: true, text: bytes });
}

export function expectStdOutMatch(this c: Command, text: string): void {
	c.checks.push({ stream: CheckedStream.StdOut, exact: false, text });
}

export function expectStdErrMatch(this c: Command, text: string): void {
	c.checks.push({ stream: CheckedStream.StdErr, exact: false, text });
}

export function addFileInput(this c: Command, p: LazyPath): void {
	c.inputs.push(p);
	dependOn(c, p);
}

export function addOutputFileArg(this c: Command, name: string): LazyPath {
	return c.addPrefixedOutputFileArg("", name);
}

export function addPrefixedOutputFileArg(this c: Command, prefix: string, name: string): LazyPath {
	if (name == "") throw new Error("an output file argument needs a file name");
	const out = generated(c, name);
	c.argv.push({ kind: ArgKind.OutputFile, text: prefix, path: out });
	return out;
}

export function addPrefixedOutputDirectoryArg(this c: Command, prefix: string, name: string): LazyPath {
	const out = generated(c, name);
	c.argv.push({ kind: ArgKind.OutputDir, text: prefix, path: out });
	return out;
}

// The tool writes a make-style depfile there; the files it lists become inputs of this command.
export function addDepFileOutputArg(this c: Command, name: string): LazyPath {
	return c.addPrefixedDepFileOutputArg("", name);
}

export function addPrefixedDepFileOutputArg(this c: Command, prefix: string, name: string): LazyPath {
	const out = generated(c, name);
	c.argv.push({ kind: ArgKind.DepFile, text: prefix, path: out });
	return out;
}

export function captureStdOut(this c: Command): LazyPath {
	c.stdout = true;
	return generated(c, "stdout");
}

export function captureStdErr(this c: Command): LazyPath {
	c.stderr = true;
	return generated(c, "stderr");
}

export function setStdIn(this c: Command, input: string | LazyPath): void {
	if (typeof input == "string") {
		c.stdinBytes = input;
		c.stdinPath = null;
		return;
	}
	c.stdinBytes = null;
	c.stdinPath = input;
	dependOn(c, input);
}

export function clearEnvironment(this c: Command): void {
	c.clearEnv = true;
	c.env = [];
}

export function setCwd(this c: Command, p: LazyPath): void {
	c.cwd = p;
	dependOn(c, p);
}

export function setEnvironmentVariable(this c: Command, name: string, value: Arg): void {
	if (typeof value == "string") {
		c.env.push({ name, value, path: null });
		return;
	}
	const p = fileOf(value);
	c.env.push({ name, value: "", path: p });
	dependOn(c, p);
}

export function runArtifact(artifact: Executable, args: string[] = [], o: RunOptions = {}): Command {
	const c = new Command();
	c.addArtifactArg(artifact);
	c.addArgs(args);
	return withOptions(c, o);
}

export interface TestOptions {
	entry: LazyPath;
	testsInDir?: boolean;
	optimize?: Optimize;
	compiler?: Executable;
	args?: string[];
	maxRss?: number;
}

// The test binary of an entry, linked and not run (`msc test --tests-no-exec`); hand it to runArtifact to run it.
export function testExecutable(o: TestOptions): Executable {
	const made = new Executable(o.entry, host(), o.optimize ?? Optimize.Debug, [], null, o.compiler ?? null);
	made.kind = "test";
	made.maxRss = o.maxRss ?? 0;
	if (o.testsInDir ?? false) addCompileText(made, "--tests-in-dir");
	for (const arg of o.args ?? []) addCompileText(made, arg);
	return made;
}

export function test(o: TestOptions): Command {
	const compiler = o.compiler ?? null;
	const c = compiler == null ? systemCommand([mscExe(), "test"]) : runArtifact(compiler, ["test"]);
	c.addFileArg(o.entry);
	if (o.testsInDir ?? false) c.addArgs(["--tests-in-dir"]);
	const optimize = o.optimize ?? Optimize.Debug;
	if (optimize == Optimize.ReleaseSafe) c.addArgs(["--release"]);
	if (optimize == Optimize.ReleaseFast) c.addArgs(["--danger"]);
	c.addArgs(o.args ?? []);
	c.addPrefixedDepFileOutputArg("--depfile=", "inputs.d");
	c.expectExitCode(0);
	c.maxRss = o.maxRss ?? 0;
	return c;
}

export function installArtifact(artifact: BuildNode): Install {
	return new Install(artifact, null, "");
}

function underPrefix(dest: string): boolean {
	return dest != "" && !dest.startsWith("/") && !dest.split("/").includes("..");
}

function installed(source: LazyPath, dest: string, what: string): Install {
	if (!underPrefix(dest)) throw new Error(`${what}: '${dest}' is not a path under the install prefix`);
	return new Install(null, source, dest);
}

export function installFile(source: LazyPath, destRelPath: string): Install {
	return installed(source, destRelPath, "installFile");
}

export interface InstallDirectoryOptions {
	source: LazyPath;
	installSubdir: string;
}

export function installDirectory(o: InstallDirectoryOptions): Install {
	return installed(o.source, o.installSubdir, "installDirectory");
}

export interface StepOptions {
	description: string;
	inputs?: BuildNode[];
	make?: () => void;
}

export function step(o: StepOptions): CustomStep {
	return new CustomStep(o.description, o.inputs ?? [], o.make ?? null);
}

export function fail(message: string): CustomStep {
	return step({ description: "fail", make: (): void => { throw new Error(message); } });
}

export function removeDirTree(dir: LazyPath): CustomStep {
	const doomed = dir.resolved();
	return step({
		description: `RemoveDir ${dir.sub}`,
		make: (): void => {
			if (!removeAll(doomed).ok) throw new Error(`unable to recursively delete path '${doomed}'`);
		},
	});
}

export interface CheckFileOptions {
	expectedMatches?: string[];
	expectedExact?: string;
}

export class CheckFile extends BuildNode {
	source: LazyPath;
	checks: OutputCheck[];
	constructor(source: LazyPath, checks: OutputCheck[]) {
		super("checkFile", "");
		this.source = source;
		this.checks = checks;
		dependOn(this, source);
	}
}

export function checkFile(source: LazyPath, o: CheckFileOptions = {}): CheckFile {
	const checks: OutputCheck[] = (o.expectedMatches ?? []).map((text: string): OutputCheck => ({ stream: CheckedStream.StdOut, exact: false, text }));
	const exact = o.expectedExact;
	if (exact != null) checks.push({ stream: CheckedStream.StdOut, exact: true, text: exact });
	return new CheckFile(source, checks);
}

export function describe(this n: BuildNode, description: string): void {
	n.description = description;
}

export interface FileWrite {
	sub: string;
	bytes: string;
	from: LazyPath | null;
	dest: LazyPath | null;
}

export class WriteFiles extends BuildNode {
	files: FileWrite[];
	constructor() {
		super("writeFiles", "");
		this.files = [];
	}
}

export function writeFiles(): WriteFiles {
	return new WriteFiles();
}

export function add(this w: WriteFiles, sub: string, bytes: string): LazyPath {
	w.files.push({ sub, bytes, from: null, dest: null });
	return generated(w, sub);
}

export function addCopyFile(this w: WriteFiles, source: LazyPath, sub: string): LazyPath {
	dependOn(w, source);
	w.files.push({ sub, bytes: "", from: source, dest: null });
	return generated(w, sub);
}

export function getDirectory(this w: WriteFiles): LazyPath {
	return generated(w, "");
}

export function getEmittedIncludeTree(this lib: Library): LazyPath {
	if (lib.headers == null) lib.headers = writeFiles();
	return lib.headers!.getDirectory();
}

export function installHeader(this lib: Library, source: LazyPath, destRelPath: string): void {
	if (!underPrefix(destRelPath)) throw new Error(`installHeader: '${destRelPath}' is not a path under the include directory`);
	lib.getEmittedIncludeTree();
	lib.headers!.addCopyFile(source, destRelPath);
}

export function installConfigHeader(this lib: Library, header: ConfigHeader): void {
	lib.installHeader(header.getOutputFile(), header.includePath);
}

export function installLibraryHeaders(this lib: Library, other: Library): void {
	for (const f of other.headers?.files ?? []) lib.installHeader(f.from!, f.sub);
}

export class UpdateSourceFiles extends BuildNode {
	files: FileWrite[];
	constructor() {
		super("updateSourceFiles", "");
		this.files = [];
	}
}

export function updateSourceFiles(): UpdateSourceFiles {
	return new UpdateSourceFiles();
}

export function addCopyFileToSource(this u: UpdateSourceFiles, source: LazyPath, dest: LazyPath): void {
	dependOn(u, source);
	u.files.push({ sub: "", bytes: "", from: source, dest });
}

export function addBytesToSource(this u: UpdateSourceFiles, bytes: string, dest: LazyPath): void {
	u.files.push({ sub: "", bytes, from: null, dest });
}

export enum ConfigStyle { Blank, AutoconfUndef, AutoconfAt, Cmake, Nasm }

export enum ConfigKind { Undef, Defined, Boolean, Int, Ident, String }

export interface ConfigValue {
	name: string;
	kind: ConfigKind;
	text: string;
}

export class ConfigHeader extends BuildNode {
	style: ConfigStyle;
	template: LazyPath | null;
	includePath: string;
	includeGuard: string | null;
	values: ConfigValue[];
	constructor(style: ConfigStyle, template: LazyPath | null, includePath: string, includeGuard: string | null) {
		super("configHeader", "");
		this.style = style;
		this.template = template;
		this.includePath = includePath;
		this.includeGuard = includeGuard;
		this.values = [];
		if (template != null) dependOn(this, template);
	}
}

export interface ConfigHeaderOptions {
	style?: ConfigStyle;
	template?: LazyPath;
	includePath?: string;
	includeGuard?: string;
}

const CONFIG_STYLE_NAMES = ["blank", "autoconf_undef", "autoconf_at", "cmake", "nasm"];

export function configHeader(o: ConfigHeaderOptions = {}): ConfigHeader {
	const style = o.style ?? ConfigStyle.Blank;
	const template = o.template ?? null;
	const name = CONFIG_STYLE_NAMES[style as int32];
	const needsTemplate = style == ConfigStyle.AutoconfUndef || style == ConfigStyle.AutoconfAt || style == ConfigStyle.Cmake;
	if (needsTemplate && template == null) throw new Error(`configHeader: the ${name} style fills in a template; give { template }`);
	if (!needsTemplate && template != null) throw new Error(`configHeader: the ${name} style starts from nothing and takes no template`);
	let includePath = "config.h";
	if (template != null && template.producer == null) {
		const slash = template.sub.lastIndexOf("/");
		const base = template.sub.slice(slash + 1, template.sub.length);
		if (base.endsWith(".h.in")) includePath = base.slice(0, base.length - 3);
	}
	includePath = o.includePath ?? includePath;
	const made = new ConfigHeader(style, template, includePath, o.includeGuard ?? null);
	made.description = template == null ? `configure ${name} header to ${includePath}` : `configure ${name} header ${template.sub} to ${includePath}`;
	return made;
}

function putValue(h: ConfigHeader, name: string, kind: ConfigKind, text: string): void {
	const value: ConfigValue = { name, kind, text };
	for (let i = 0; i < h.values.length; i += 1) {
		if (h.values[i].name == name) {
			h.values[i] = value;
			return;
		}
	}
	h.values.push(value);
}

export function addUndef(this h: ConfigHeader, name: string): void {
	putValue(h, name, ConfigKind.Undef, "");
}

export function addDefined(this h: ConfigHeader, name: string): void {
	putValue(h, name, ConfigKind.Defined, "");
}

export function addIdent(this h: ConfigHeader, name: string, text: string): void {
	putValue(h, name, ConfigKind.Ident, text);
}

export function addValue(this h: ConfigHeader, name: string, value: boolean): void {
	putValue(h, name, ConfigKind.Boolean, value ? "1" : "0");
}

export function addValue(this h: ConfigHeader, name: string, value: string): void {
	putValue(h, name, ConfigKind.String, value);
}

export function addValue(this h: ConfigHeader, name: string, value: number): void {
	if (Math.floor(value) != value || Math.abs(value) > 9007199254740991) throw new Error(`configHeader: ${name} is ${value}, which is not an integer a header can carry exactly`);
	putValue(h, name, ConfigKind.Int, `${value}`);
}

export function getOutputDir(this h: ConfigHeader): LazyPath {
	return generated(h, "");
}

export function getOutputFile(this h: ConfigHeader): LazyPath {
	return generated(h, h.includePath);
}

export enum ObjCopyFormat { Bin, Hex, Elf }

export enum ObjCopyStrip { None, Debug, DebugAndSymbols }

export interface SectionFlags {
	alloc?: boolean;
	contents?: boolean;
	load?: boolean;
	readonly?: boolean;
	code?: boolean;
	exclude?: boolean;
	large?: boolean;
	merge?: boolean;
	strings?: boolean;
}

export interface AddSection {
	sectionName: string;
	file: LazyPath;
}

export interface SetSectionAlignment {
	sectionName: string;
	alignment: number;
}

export interface SetSectionFlags {
	sectionName: string;
	flags: SectionFlags;
}

export interface ObjCopyOptions {
	basename?: string;
	format?: ObjCopyFormat;
	onlySection?: string;
	padTo?: number;
	compressDebug?: boolean;
	strip?: ObjCopyStrip;
	extractToSeparateFile?: boolean;
	addSection?: AddSection;
	setSectionAlignment?: SetSectionAlignment;
	setSectionFlags?: SetSectionFlags;
}

export class ObjCopy extends BuildNode {
	input: LazyPath;
	basename: string;
	argv: CommandArg[];
	separateDebug: boolean;
	constructor(input: LazyPath, basename: string, separateDebug: boolean) {
		super("objCopy", "");
		this.input = input;
		this.basename = basename;
		this.argv = [];
		this.separateDebug = separateDebug;
		dependOn(this, input);
	}
}

function sectionFlagList(f: SectionFlags): string {
	const names: string[] = [];
	if (f.alloc ?? false) names.push("alloc");
	if (f.contents ?? false) names.push("contents");
	if (f.load ?? false) names.push("load");
	if (f.readonly ?? false) names.push("readonly");
	if (f.code ?? false) names.push("code");
	if (f.exclude ?? false) names.push("exclude");
	if (f.large ?? false) names.push("large");
	if (f.merge ?? false) names.push("merge");
	if (f.strings ?? false) names.push("strings");
	return names.join(",");
}

function checkSectionName(option: string, name: string): void {
	if (name == "" || name.includes("=")) throw new Error(`objCopy: ${option} names the section '${name}'; a section name is not empty and has no '='`);
}

function checkCount(option: string, value: number, least: number): void {
	if (Math.floor(value) != value || value < least || value > 9007199254740991) throw new Error(`objCopy: ${option} is ${value}, which is not a whole number of at least ${least}`);
}

function textArg(text: string): CommandArg {
	return { kind: ArgKind.Text, text, path: null };
}

export function objCopy(input: LazyPath, o: ObjCopyOptions = {}): ObjCopy {
	const strip = o.strip ?? ObjCopyStrip.None;
	const separate = o.extractToSeparateFile ?? false;
	const padTo = o.padTo ?? null;
	if (padTo != null) {
		checkCount("padTo", padTo, 0);
		if (o.format != ObjCopyFormat.Bin) throw new Error("objCopy: padTo pads a raw binary; set format: ObjCopyFormat.Bin");
	}
	if (separate && strip == ObjCopyStrip.None) throw new Error("objCopy: extractToSeparateFile has debug sections to move only when strip is Debug or DebugAndSymbols");
	if (o.basename != null && (o.basename == "" || o.basename.includes("/"))) throw new Error(`objCopy: basename '${o.basename}' is not a file name`);
	const made = new ObjCopy(input, o.basename ?? "", separate);
	const argv = made.argv;
	if (o.onlySection != null) {
		argv.push(textArg("-j"));
		argv.push(textArg(o.onlySection));
	}
	if (strip == ObjCopyStrip.Debug) argv.push(textArg("--strip-debug"));
	if (strip == ObjCopyStrip.DebugAndSymbols) argv.push(textArg("--strip-all"));
	if (padTo != null) {
		argv.push(textArg("--pad-to"));
		argv.push(textArg(`${padTo}`));
	}
	if (o.format == ObjCopyFormat.Bin) {
		argv.push(textArg("-O"));
		argv.push(textArg("binary"));
	}
	if (o.format == ObjCopyFormat.Hex) {
		argv.push(textArg("-O"));
		argv.push(textArg("ihex"));
	}
	if (o.compressDebug ?? false) argv.push(textArg("--compress-debug-sections"));
	const add = o.addSection ?? null;
	if (add != null) {
		checkSectionName("addSection", add.sectionName);
		argv.push(textArg("--add-section"));
		argv.push({ kind: ArgKind.File, text: `${add.sectionName}=`, path: add.file });
		dependOn(made, add.file);
	}
	const align = o.setSectionAlignment ?? null;
	if (align != null) {
		checkSectionName("setSectionAlignment", align.sectionName);
		checkCount("setSectionAlignment.alignment", align.alignment, 1);
		argv.push(textArg("--set-section-alignment"));
		argv.push(textArg(`${align.sectionName}=${align.alignment}`));
	}
	const flags = o.setSectionFlags ?? null;
	if (flags != null) {
		checkSectionName("setSectionFlags", flags.sectionName);
		argv.push(textArg("--set-section-flags"));
		argv.push(textArg(`${flags.sectionName}=${sectionFlagList(flags.flags)}`));
	}
	made.description = `objcopy ${input.sub == "" ? "output" : input.sub}`;
	return made;
}

export function getOutput(this c: ObjCopy): LazyPath {
	return generated(c, "");
}

export function getOutputSeparatedDebug(this c: ObjCopy): LazyPath | null {
	return c.separateDebug ? generated(c, ".debug") : null;
}
