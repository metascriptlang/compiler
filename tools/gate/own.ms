import { env, execFileCapture } from "std/process";
import { ensureDir, isDir, readDirNames, readFile, remove, writeFile } from "std/fs";
import { builderSkipsTests, failedLaneLogs, laneNodesIn, NodeLog, testRoomKb, ticketOf } from "./drive";
import { builtDirectory, laneLog, ownNode, roomOverTheMeasuredPeak } from "./lanes";
import { suiteScope } from "./select";
import { plain } from "./verdict";

const PROGRAMS = "src/test/corpus/programs/";
const GUARDS = "src/test/guard/";
const TESTS = "src/test/";

export interface Own {
	inSuite: string[];
	alone: string[];
	corpus: string[];
	guards: string[];
}

function add(list: string[], item: string): void {
	if (!list.includes(item)) list.push(item);
}

function belowATier(path: string, file: string): boolean {
	return path.endsWith(`/${file}`) && path.length > TESTS.length + file.length;
}

function generatedAround(path: string): boolean {
	return belowATier(path, "run.ms") || belowATier(path, "index.ms") || path == "src/test/index.ms" || path.startsWith("src/test/corpus/") || path.indexOf("/fixtures/", TESTS.length) > TESTS.length;
}

export function ownChecks(paths: string[], hasTests: (path: string) => boolean): Own {
	const own: Own = { inSuite: [], alone: [], corpus: [], guards: [] };
	for (const path of paths) {
		if (path.startsWith(PROGRAMS)) {
			const first = path.substring(PROGRAMS.length).split("/")[0];
			add(own.corpus, first.includes(".") ? first.substring(0, first.indexOf(".")) : first);
		} else if (path.startsWith(GUARDS)) {
			const file = path.substring(GUARDS.length);
			if (!file.includes("/") && file.endsWith(".ms") && file != "run.ms") add(own.guards, file.substring(0, file.length - 3));
		} else if (path.startsWith(TESTS) && generatedAround(path)) continue;
		else if ((path.startsWith("src/") || path.startsWith("std/")) && path.endsWith(".ms") && hasTests(path)) add(path.startsWith(TESTS) ? own.alone : own.inSuite, path);
	}
	return { inSuite: own.inSuite.sort(), alone: own.alone.sort(), corpus: own.corpus.sort(), guards: own.guards.sort() };
}

export function hasTestBlock(source: string): boolean {
	return source.split("\n").some((line: string): boolean => line.startsWith('test "'));
}

export function ownNodes(own: Own): string[] {
	const nodes = own.inSuite.length > 0 ? ["suite"] : [];
	for (const file of own.alone) nodes.push(ownNode(file));
	if (own.corpus.length > 0) {
		nodes.push("corpus");
		nodes.push("san");
	}
	if (own.guards.length > 0) nodes.push("ownGuard");
	return nodes;
}

export interface OwnBuild {
	subject: string;
	suiteSkip: string;
	limitSecs: number;
	roomKb: number | null;
}

export function ownBudgetKb(nodes: string[], roomKb: number): number {
	let largest: number = 0;
	let together: number = 0;
	for (const node of nodes) {
		const kb = Math.ceil(roomOverTheMeasuredPeak(node) / 1024);
		largest = Math.max(largest, kb);
		together += kb;
	}
	return Math.min(together, Math.max(largest, roomKb));
}

export function ownArgs(own: Own, b: OwnBuild): string[] {
	const nodes = ownNodes(own);
	const args = ["build", "--colors=off", `-Dlanes=${nodes.join(",")}`, `-DlaneLimit=${b.limitSecs}`, "-DtestMode=release"];
	if (b.subject != "") args.push(`-Dsubject=${b.subject}`);
	if (own.inSuite.length > 0 && b.suiteSkip != "") args.push(`-DsuiteSkip=${b.suiteSkip}`);
	if (own.alone.length > 0) args.push(`-DownTests=${own.alone.join(",")}`);
	if (own.corpus.length > 0) args.push(`-DcorpusOnly=${own.corpus.join(",")}`);
	if (own.guards.length > 0) args.push(`-DownGuards=${own.guards.join(",")}`);
	const budget = b.roomKb == null ? 0 : ownBudgetKb(nodes, b.roomKb);
	if (budget > 0) {
		args.push(`--maxrss=${budget}Ki`);
		args.push(`-DgateRoomMib=${Math.floor(budget / 1024)}`);
	}
	return args.concat(["--summary=all", "lanes"]);
}

export interface NodeResult {
	node: string;
	rc: number;
	text: string;
}

const NOT_RUN = -1;

export function ownResults(nodes: string[], output: string, logs: Map<string, string>): NodeResult[] {
	const failed = failedLaneLogs(output);
	const green = laneNodesIn(output, ["success", "reused"]);
	return nodes.map((node: string): NodeResult => {
		const text = logs.get(node) ?? failed.find((log: NodeLog): boolean => log.name == node)?.text ?? null;
		if (text != null) {
			const made = laneLog(node, [`${node}.log`], (name: string): string | null => text);
			return { node, rc: made.rc, text: made.text };
		}
		return green.includes(node) ? { node, rc: 0, text: "green in a build that failed, which keeps no log of it\n" } : { node, rc: NOT_RUN, text: "" };
	});
}

function lastLine(text: string): string {
	const lines = plain(text).split("\n").filter((line: string): boolean => line.trim() != "");
	return lines.length == 0 ? "" : lines[lines.length - 1].substring(0, 160);
}

export function resultLines(result: NodeResult): string[] {
	if (result.rc == NOT_RUN) return [`RC none :: ${result.node} :: the build did not run it`];
	const first = `RC ${result.rc} :: ${result.node} :: ${lastLine(result.text)}`;
	return result.rc == 0 ? [first] : [first].concat(tailOf(result.text));
}

export function suiteReads(depfile: string, module: string): boolean {
	return depfile.split("\n").join(" ").split(" ").some((word: string): boolean => word.endsWith(`/${module}`));
}

export interface OwnAsk {
	top: string;
	builder: string;
	subject: string;
	slow: string[];
	limitSecs: number;
	dryRun: boolean;
}

interface Built {
	green: boolean;
	directory: string | null;
}

function logsIn(directory: string | null): Map<string, string> {
	const logs = new Map<string, string>();
	const names = directory == null ? null : readDirNames(directory);
	for (const name of names != null && names.ok ? names.value : []) {
		const text = name.endsWith(".log") ? readFile(`${directory}/${name}`) : null;
		if (text != null && text.ok) logs.set(name.substring(0, name.length - 4), text.value);
	}
	return logs;
}

function tailOf(text: string): string[] {
	return text.split("\n").filter((line: string): boolean => line != "").slice(-30);
}

function ramDirectory(): string {
	return env.get("GATE_TEST_RAM") != "" ? env.get("GATE_TEST_RAM") : `${env.get("HOME")}/.metascript/gate-test-ram`;
}

function runNodes(ask: OwnAsk, own: Own, suiteSkip: string): Built {
	const nodes = ownNodes(own);
	const roomKb = testRoomKb(ramDirectory());
	const args = ownArgs(own, { subject: ask.subject, suiteSkip, limitSecs: ask.limitSecs, roomKb });
	console.log(`own: ${ask.builder} ${args.join(" ")}`);
	const ticket = roomKb == null ? "" : ticketOf(ramDirectory(), ownBudgetKb(nodes, roomKb));
	const ran = execFileCapture(ask.builder, args, ask.top);
	if (ticket != "") remove(ticket);
	const output = ran.ok ? ran.value : `${ran.error.output}${ran.error.errorOutput}`;
	const named = ran.ok ? builtDirectory(output) : null;
	const directory = named != null && isDir(named) ? named : null;
	const results = ownResults(nodes, output, logsIn(directory));
	for (const result of results) for (const line of resultLines(result)) console.log(line);
	const green = ran.ok && results.every((result: NodeResult): boolean => result.rc == 0);
	if (!green && !results.some((result: NodeResult): boolean => result.rc > 0)) {
		console.log(`RC 1 :: build :: ${lastLine(output)}`);
		for (const line of tailOf(output)) console.log(line);
	}
	return { green, directory };
}

export function driveOwn(ask: OwnAsk, paths: string[]): number {
	const own = ownChecks(paths, (path: string): boolean => {
		const source = readFile(`${ask.top}/${path}`);
		return source.ok && hasTestBlock(source.value);
	});
	if (ownNodes(own).length == 0) {
		console.log("own: the change adds or edits no test module, corpus program or guard");
		return 0;
	}
	console.log(`own: ${own.inSuite.length} module(s) through the suite, ${own.alone.length} alone, ${own.corpus.length} corpus program(s), ${own.guards.length} guard(s)`);
	let suiteSkip = "";
	const scope = suiteScope(ask.slow, paths, { release: false, record: false, full: false, lanes: [], added: [], programs: [] }, builderSkipsTests(ask.builder));
	if (own.inSuite.length > 0 && scope.skips.length > 0) {
		suiteSkip = `${ask.top}/out/own/suite.skip`;
		if (!ensureDir(`${ask.top}/out/own`).ok || !writeFile(suiteSkip, scope.skips.map((entry: string): string => `${entry}\n`).join("")).ok) {
			console.error(`gate: cannot write ${suiteSkip}`);
			return 2;
		}
	}
	if (ask.dryRun) {
		console.log(`own: ${ask.builder} ${ownArgs(own, { subject: ask.subject, suiteSkip, limitSecs: ask.limitSecs, roomKb: null }).join(" ")}`);
		return 0;
	}
	const first = runNodes(ask, own, suiteSkip);
	if (!first.green) return 1;
	if (own.inSuite.length == 0) return 0;
	const depfile = readFile(`${first.directory}/suite.d`);
	const unread = own.inSuite.filter((module: string): boolean => !depfile.ok || !suiteReads(depfile.value, module));
	for (const module of own.inSuite) if (!unread.includes(module)) console.log(`RC 0 :: ${module} :: its tests ran in the suite`);
	if (unread.length == 0) return 0;
	console.log(`own: the suite's build does not read ${unread.join(", ")}, so each runs alone`);
	return runNodes(ask, { inSuite: [], alone: unread, corpus: [], guards: [] }, "").green ? 0 : 1;
}

test "a slice's own checks are its test modules, corpus programs and guards, and nothing a runner generates around" {
	const tested = ["src/compiler/cache.ms", "std/fs/dir.ms", "src/test/c/viewArgs.ms", "src/test/run.ms", "src/test/hcr/run.ms", "src/test/c/index.ms", "src/test/index.ms", "src/test/hcr/fixtures/a.ms", "src/test/guard/run.ms"];
	const own = ownChecks([
		"std/fs/dir.ms", "src/compiler/cache.ms", "src/compiler/usage.ms", "src/test/c/viewArgs.ms", "src/test/c/helper.ms", "src/test/run.ms",
		"src/test/hcr/run.ms", "src/test/c/index.ms", "src/test/index.ms", "src/test/hcr/fixtures/a.ms", "src/test/corpus/run.ms",
		"src/test/corpus/programs/alpha.ms", "src/test/corpus/programs/beta/main.ms", "src/test/corpus/programs/beta/lib.ms", "src/test/corpus/programs/gamma.expected.txt",
		"src/test/guard/moveOnce.ms", "src/test/guard/run.ms", "src/test/guard/fixtures/x.ms", "src/test/guard/notes.txt", "tools/gate.ms", "docs/a.md", "runtime/drc.h",
	], (path: string): boolean => tested.includes(path));
	assert own.inSuite.join(" ") == "src/compiler/cache.ms std/fs/dir.ms", own.inSuite.join(" ");
	assert own.alone.join(" ") == "src/test/c/viewArgs.ms src/test/run.ms", own.alone.join(" ");
	assert own.corpus.join(" ") == "alpha beta gamma" && own.guards.join(" ") == "moveOnce";
	assert hasTestBlock('const a = 1;\ntest "x" {\n}\n') && !hasTestBlock('\ttest "indented" {\n// test "commented"\n');
}

test "the own checks run as one build of the nodes the gate lanes already are, each kind with its option" {
	const own: Own = { inSuite: ["src/compiler/cache.ms"], alone: ["src/test/c/viewArgs.ms", "src/test/run.ms"], corpus: ["alpha", "beta"], guards: ["moveOnce"] };
	assert ownNodes(own).join(" ") == "suite own.src_test_c_viewArgs_ms own.src_test_run_ms corpus san ownGuard";
	assert ownArgs(own, { subject: "/c/msc", suiteSkip: "/t/out/own/suite.skip", limitSecs: 900, roomKb: null }).join(" ")
		== "build --colors=off -Dlanes=suite,own.src_test_c_viewArgs_ms,own.src_test_run_ms,corpus,san,ownGuard -DlaneLimit=900 -DtestMode=release -Dsubject=/c/msc -DsuiteSkip=/t/out/own/suite.skip -DownTests=src/test/c/viewArgs.ms,src/test/run.ms -DcorpusOnly=alpha,beta -DownGuards=moveOnce --summary=all lanes";
	const guardOnly: Own = { inSuite: [], alone: [], corpus: [], guards: ["a", "b"] };
	assert ownArgs(guardOnly, { subject: "", suiteSkip: "/unused", limitSecs: 60, roomKb: 5000000 }).join(" ") == `build --colors=off -Dlanes=ownGuard -DlaneLimit=60 -DtestMode=release -DownGuards=a,b --maxrss=${Math.ceil(roomOverTheMeasuredPeak("ownGuard") / 1024)}Ki -DgateRoomMib=${Math.floor(Math.ceil(roomOverTheMeasuredPeak("ownGuard") / 1024) / 1024)} --summary=all lanes`;
	assert ownNodes({ inSuite: [], alone: [], corpus: [], guards: [] }).length == 0;
}

test "the build may hold what the host has room for, at least its largest node and at most all of them at once" {
	const nodes = ["suite", "own.a", "own.b", "corpus"];
	const kb = (node: string): number => Math.ceil(roomOverTheMeasuredPeak(node) / 1024);
	const largest = Math.max(kb("suite"), kb("own.a"), kb("corpus"));
	const all = kb("suite") + kb("own.a") + kb("own.b") + kb("corpus");
	assert ownBudgetKb(nodes, 0) == largest && ownBudgetKb(nodes, -5) == largest;
	assert ownBudgetKb(nodes, largest + 7) == largest + 7;
	assert ownBudgetKb(nodes, 900000000) == all;
	assert ownArgs({ inSuite: [], alone: ["src/test/a.ms"], corpus: [], guards: [] }, { subject: "", suiteSkip: "", limitSecs: 900, roomKb: 1 }).includes(`--maxrss=${kb("own.a")}Ki`);
}

test "each node's line is its exit code and last line, read from the lane directory or from the build that failed" {
	const logs = new Map<string, string>();
	logs.set("suite", "\x1b[32m Tests  9 passed (9)\x1b[0m\n\nSECS=3\nRC=0\nEND\n");
	logs.set("own.src_test_a_ms", " Tests  2 passed (2)\nSECS=1\nRC=0\nEND\n");
	const green = ownResults(["suite", "own.src_test_a_ms"], "Built lanes → /x\n", logs);
	assert green.map((r: NodeResult): string => resultLines(r).join("|")).join("\n") == "RC 0 :: suite ::  Tests  9 passed (9)\nRC 0 :: own.src_test_a_ms ::  Tests  2 passed (2)";
	const failed = "  - lane suite success 3s\n  - lane own.src_test_a_ms failure\nassert failed: a\n Tests  1 failed (2)\nSECS=1\nRC=1\nEND\nerror: lane own.src_test_a_ms: exited with code 1\n";
	const red = ownResults(["suite", "own.src_test_a_ms", "corpus"], failed, new Map<string, string>());
	assert red.map((r: NodeResult): string => `${r.node}=${r.rc}`).join(" ") == "suite=0 own.src_test_a_ms=1 corpus=-1";
	assert resultLines(red[1])[0] == "RC 1 :: own.src_test_a_ms ::  Tests  1 failed (2)" && resultLines(red[1]).includes("assert failed: a");
	assert resultLines(red[2]).join("") == "RC none :: corpus :: the build did not run it";
}

test "a module is the suite's when the depfile of its build names the file, as a whole word" {
	const depfile = "out/x: /t/src/index.ms \\\n /t/src/compiler/cache.ms \\\n /t/std/fs/dir.ms\n";
	assert suiteReads(depfile, "src/compiler/cache.ms") && suiteReads(depfile, "std/fs/dir.ms") && suiteReads(depfile, "src/index.ms");
	assert !suiteReads(depfile, "std/fs/di") && !suiteReads(depfile, "std/net/http.ms") && !suiteReads(depfile, "fs/dir.m");
}
