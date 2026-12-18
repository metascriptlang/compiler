import { readFile } from "std/fs";
export const TIERS = ["src/test/c/index.ms", "src/test/c/core.ms", "src/test/cSlow/index.ms", "src/test/js/index.ms", "src/test/js/core.ms", "src/test/handoff/index.ms", "src/test/handoff/core.ms", "src/test/handoffSlow/index.ms", "src/test/checker3pass/index.ms", "src/test/lang/index.ms", "src/test/lang/core.ms", "src/test/fmt/index.ms", "src/test/helpers.ms", "src/test/crypto/index.ms"];
export const GRAPH_LANES_WINDOWS = ["boundary", "build", "cache", "corpus", "crypto", "fmt", "guard", "lsp", "san", "solana", "suite", "tests", "toolchain", "tools"];
// A sharded tier links one test binary and runs it as this many shards, each every n-th module: the smallest count whose
// longest shard, over the modules in their order and their measured run times, stays near the tier's slowest module
// (rtx gates 2026-12-15/16 and the 2026-12-17 A/B; c 12 and handoff 12 near 230-465 s, cSlow 10 near its 410 s module).
interface ShardedTier {
	file: string;
	shards: number;
}
const SHARDED_TIERS: ShardedTier[] = [{ file: "src/test/c/index.ms", shards: 12 }, { file: "src/test/cSlow/index.ms", shards: 10 }, { file: "src/test/handoff/index.ms", shards: 12 }];
export const SLOW_TIERS = ["src/test/cSlow/index.ms", "src/test/handoffSlow/index.ms"];
export const CORE_TIERS = ["src/test/c/core.ms", "src/test/js/core.ms", "src/test/handoff/core.ms", "src/test/lang/core.ms"];

export const JOINED_TIER = "src/test/core.ms";
export const JOINED_MEMBERS = CORE_TIERS.concat(["src/test/checker3pass/index.ms", "src/test/fmt/index.ms", "src/test/helpers.ms", "src/test/crypto/index.ms"]);

// the kept members of the joined tier compile as one test binary: their jobs become its one job, where the first stood
export function joinedJobs(jobs: TestJob[]): TestJob[] {
	const out: TestJob[] = [];
	let joined = false;
	for (const job of jobs) {
		if (!JOINED_MEMBERS.includes(job.file)) out.push(job);
		else if (!joined) {
			out.push({ file: JOINED_TIER, shard: "-" });
			joined = true;
		}
	}
	return out;
}

// the members the joined binary tests, comma-joined, when the scope keeps only some of them; "" when it keeps them all
export function joinedTiers(kept: string[]): string {
	const members = JOINED_MEMBERS.filter((tier: string): boolean => kept.includes(tier));
	return members.length == JOINED_MEMBERS.length ? "" : members.join(",");
}

export function memberFilter(tier: string): string {
	if (!JOINED_MEMBERS.includes(tier)) throw new Error(`memberFilter: '${tier}' is not a member of ${JOINED_TIER}`);
	return tier.endsWith("/index.ms") || tier.endsWith("/core.ms") ? `/${tierDirectory(tier)}` : `/${tier} > `;
}

export function fullTier(core: string): string {
	return `${core.substring(0, core.length - "core.ms".length)}index.ms`;
}

export function optionalTiers(): string[] {
	const full = CORE_TIERS.map(fullTier);
	return TIERS.filter((tier: string): boolean => SLOW_TIERS.includes(tier) || full.includes(tier));
}

export function tierDirectory(tier: string): string {
	return tier.substring(0, tier.lastIndexOf("/") + 1);
}

export function scopeTiers(kept: string[] | null, whole: string[]): string[] {
	const optional = optionalTiers();
	return TIERS.filter((tier: string): boolean => {
		if (optional.includes(tier)) return whole.includes(tier);
		if (CORE_TIERS.includes(tier) && whole.includes(fullTier(tier))) return false;
		return kept == null || kept.includes(tier);
	});
}

export interface TestJob {
	file: string;
	shard: string;
}

// shards 0 splits each sharded tier by its measured count, any other count splits every one by it, and 1 runs each whole
export function testJobs(shards: number): TestJob[] {
	const jobs: TestJob[] = [];
	for (const file of TIERS) {
		const sharded = SHARDED_TIERS.find((tier: ShardedTier): boolean => tier.file == file);
		const count = sharded == null ? 1 : shards == 0 ? sharded.shards : shards;
		if (count > 1) {
			for (let i = 0; i < count; i++) jobs.push({ file, shard: `${i}/${count}` });
		} else jobs.push({ file, shard: "-" });
	}
	return jobs;
}

export function tierArgs(job: TestJob): string[] {
	const args = [job.file, "--tests-in-dir"];
	if (job.shard != "-") args.push(`--tests-shard=${job.shard}`);
	return args;
}

// A part the host's memory pressure killed runs again; one its time limit killed exits 137 too, prints TIMEOUT after, and would
// only time out again: the c tier did, to the lane limit, on d87 and on iter-fusion's Mac land (2026-12-14).
export function killedForMemory(code: number, output: string): boolean {
	return (code == 137 || code == 143) && !output.split("\n").some((line: string): boolean => line.startsWith("TIMEOUT after "));
}

export function testNode(file: string, shard: string): string {
	if (file == "src/index.ms") return "suite";
	let name = file.startsWith("src/test/") ? file.substring(9) : file;
	if (name.endsWith("/core.ms")) name = `${name.substring(0, name.length - 8)}Core`;
	if (name.endsWith("/index.ms")) name = name.substring(0, name.length - 9);
	if (name.endsWith(".ms")) name = name.substring(0, name.length - 3);
	const cut = shard.lastIndexOf("/");
	return `tests.${name}${shard == "-" ? "" : cut < 0 ? shard : shard.substring(0, cut)}`;
}

export interface TreePeak {
	node: string;
	mib: number;
}
// a node's whole process tree, not the engine's MaxRSS (its largest process), which reads low for a node that compiles in
// parallel: sampled each second on rtx over real gates (nodeTreePeak.py)
const TREE_PEAKS_SAMPLED_ON_RTX_2026_12_18: TreePeak[] = [
	{ node: "suite", mib: 10868 }, { node: "own", mib: 16140 }, { node: "tests.core", mib: 10292 }, { node: "tests.lang", mib: 13317 },
	{ node: "tests.c", mib: 3930 }, { node: "tests.cSlow", mib: 2326 }, { node: "tests.handoff", mib: 3582 },
	{ node: "tests.c.link", mib: 9080 }, { node: "tests.cSlow.link", mib: 8659 }, { node: "tests.handoff.link", mib: 9837 },
	{ node: "guard", mib: 3428 }, { node: "hcr", mib: 3800 }, { node: "fmt", mib: 3323 }, { node: "ownGuard", mib: 2429 },
	{ node: "boundary.nativeBuildBoundary", mib: 3434 }, { node: "boundary.projectConfigCommands", mib: 6256 },
	{ node: "boundary.preludePackKey", mib: 800 }, { node: "boundary.packageGitDeps", mib: 388 },
	{ node: "wasmmix", mib: 12292 }, { node: "build", mib: 7119 }, { node: "compiler", mib: 9754 },
];
const TREE_PEAKS_NOT_YET_SAMPLED_FROM_CGROUP_OR_LARGEST_OF_KIND: TreePeak[] = [
	{ node: "corpus", mib: 23654 }, { node: "san", mib: 37478 }, { node: "tsan", mib: 37478 }, { node: "toolchain", mib: 37478 },
	{ node: "solana", mib: 2572 }, { node: "main", mib: 16140 }, { node: "tests", mib: 13317 },
	{ node: "cache", mib: 2048 }, { node: "crypto", mib: 2048 }, { node: "lsp", mib: 2048 }, { node: "tools", mib: 1024 },
];

function peakOf(table: TreePeak[], node: string): number | null {
	return table.find((row: TreePeak): boolean => row.node == node)?.mib ?? null;
}

function keysOf(node: string): string[] {
	let end = node.length;
	while (end > 0 && node.charCodeAt(end - 1) >= 48 && node.charCodeAt(end - 1) <= 57) end--;
	const wholeShardedTier = SHARDED_TIERS.some((tier: ShardedTier): boolean => testNode(tier.file, "-") == node);
	return [wholeShardedTier ? `${node}.link` : node.startsWith("tests.") ? node.substring(0, end) : node, node, node.split(".")[0]];
}

export function treePeakKey(node: string): string {
	const keys = keysOf(node);
	return keys.find((key: string): boolean => peakOf(TREE_PEAKS_SAMPLED_ON_RTX_2026_12_18, key) != null || peakOf(TREE_PEAKS_NOT_YET_SAMPLED_FROM_CGROUP_OR_LARGEST_OF_KIND, key) != null) ?? keys[0];
}

export function roomOverTheMeasuredPeak(node: string, measuredHere: TreePeak[] = []): number {
	for (const key of keysOf(node)) {
		const mib = peakOf(measuredHere, key) ?? peakOf(TREE_PEAKS_SAMPLED_ON_RTX_2026_12_18, key) ?? peakOf(TREE_PEAKS_NOT_YET_SAMPLED_FROM_CGROUP_OR_LARGEST_OF_KIND, key);
		if (mib != null) return Math.ceil(mib * 1024 * 1024 * 1.15);
	}
	throw new Error(`gate node '${node}' has no measured tree peak: sample it (nodeTreePeak.py) and add its row`);
}

export function treePeaksOption(text: string): TreePeak[] {
	const peaks: TreePeak[] = [];
	for (const pair of text.split(",").filter((p: string): boolean => p != "")) {
		const at = pair.lastIndexOf(":");
		const mib = at > 0 ? pair.substring(at + 1).parseFloat() : 0;
		if (!(mib > 0)) throw new Error(`-DtreePeaks: '${pair}' is no <node>:<MiB>`);
		peaks.push({ node: pair.substring(0, at), mib });
	}
	return peaks;
}

export function ownNode(file: string): string {
	return `own.${file.split("/").join("_").split(".").join("_")}`;
}

export function partName(lane: string, job: TestJob): string {
	const of = job.shard == "-" ? job.file : `${job.file}.${job.shard}`;
	return `${lane}.${of.split("/").join("_").split(".").join("_")}.part`;
}

export function toolNode(what: string): string {
	return `tools.${what.split("/").join("_").split(": ").join(".").split(" ").join("_")}`;
}

function under(path: string, dir: string): boolean {
	return path.startsWith(dir) && path.length > dir.length;
}

export function portableToolchainTest(path: string): boolean {
	return under(path, "tools/managedToolchain/") && path.endsWith("Test.ms") &&
		path != "tools/managedToolchain/archiveBatchContractTest.ms" &&
		path != "tools/managedToolchain/windowsEngineProducerTest.ms";
}

export function toolsNodes(changed: string[], isFile: (path: string) => boolean): string[] {
	const nodes: string[] = [];
	let queue = false;
	let release = false;
	let native = false;
	for (const path of changed) {
		if (under(path, "tools/bundler-plugin/") || under(path, "src/test/js/declarationBundlers/")) native = true;
		if (path == "build.ms" || (under(path, "tools/build/") && path.endsWith(".ms"))) nodes.push("tools.buildGraph");
		if (path == "build.ms" || !isFile(path)) continue;
		if (path.endsWith(".sh")) {
			nodes.push(toolNode(`${path}: bash -n`));
			if (path == "tools/wt.sh" || path == "tools/landQueue.sh" || path == "tools/landQueueTest.sh") queue = true;
			if (path == "tools/release.sh" || path == "tools/releaseToolchainTest.sh") release = true;
		} else if (path.endsWith(".ms")) {
			nodes.push(toolNode(`${path}: check`));
			if (path == "tools/landWait.ms") queue = true;
			if (portableToolchainTest(path)) nodes.push(toolNode(`${path}: run`));
			else if (path == "tools/gate.ms" || path == "tools/gateTest.ms" || under(path, "tools/gate/")) nodes.push(toolNode("tools/gateTest.ms: run"));
		}
	}
	if (release) nodes.push(toolNode("tools/releaseToolchainTest.sh: self-test"));
	if (queue) nodes.push(toolNode("tools/landQueueTest.sh: self-test"));
	if (native) {
		nodes.push(toolNode("tools/bundler-plugin/test.test.mjs: self-test"));
		nodes.push(toolNode("tools/bundler-plugin/test.mjs: check"));
	}
	const unique: string[] = [];
	for (const node of nodes.sort()) if (!unique.includes(node)) unique.push(node);
	return unique;
}

export function toolsLaneNodes(ladder: boolean, lanesAsked: string, changed: string[], isFile: (path: string) => boolean): string[] {
	return ladder || lanesAsked.split(",").includes("tools") ? ["tools"] : toolsNodes(changed, isFile);
}

export interface LaneRun {
	subject: string;
	limitSecs: number;
	par: number;
	guardShards: number;
	hcrShards: number;
	testShards: number;
	raiser: boolean;
	only: string;
	release: boolean;
	solanaReplays: boolean;
	hcrIcOracle: boolean;
	suiteSkip: string;
	fmtRoots: string;
	joined: string;
}


const CANDIDATE_OPTIONS = ["-DcandidateLto=1"];

export function candidateArgs(): string[] {
	return ["build", "--colors=off", "-Dlanes=candidate"].concat(CANDIDATE_OPTIONS).concat(["lanes"]);
}

export function laneOptions(lane: string, r: LaneRun): string[] {
	if (lane == "build") return CANDIDATE_OPTIONS.slice();
	if (lane.startsWith("tests.")) {
		const options = r.testShards == 0 ? [] : [`-DtestShards=${r.testShards}`];
		if (lane == testNode(JOINED_TIER, "-") && r.joined != "") options.push(`-DjoinedTiers=${r.joined}`);
		return options.concat(["--summary=all"]);
	}
	if (lane == "suite") return r.suiteSkip == "" ? ["--summary=all"] : [`-DsuiteSkip=${r.suiteSkip}`, "--summary=all"];
	if (lane == "corpus" || lane == "san" || lane == "tsan") {
		const more = lane == "corpus" ? [`-DcorpusRaiser=${r.raiser ? 1 : 0}`] : [];
		if (r.only != "") more.push(`-DcorpusOnly=${r.only}`);
		return more;
	}
	if (lane == "guard") return [`-DguardShards=${r.guardShards}`];
	if (lane == "hcr") return r.hcrIcOracle ? [`-DhcrShards=${r.hcrShards}`] : [`-DhcrShards=${r.hcrShards}`, "-DhcrIcOracle=0"];
	if (lane == "solana") return r.solanaReplays ? [] : ["-DsolanaReplays=0"];
	if (lane == "wasmmix") return r.release ? ["-DwasmmixModes=dev release danger"] : [];
	if (lane == "crypto") return r.release ? ["-DcryptoSlow=1"] : [];
	if (lane == "fmt") return r.fmtRoots == "" ? [] : [`-DfmtRoots=${r.fmtRoots}`];
	return [];
}

export function testMode(release: boolean): string {
	return release ? "debug" : "release";
}

export function graphArgs(lane: string, nodes: string, r: LaneRun): string[] {
	return ["build", "--colors=off", `-Dlanes=${nodes}`, `-Dsubject=${r.subject}`, `-DlaneLimit=${r.limitSecs}`, `-DtestMode=${testMode(r.release)}`].concat(laneOptions(lane, r)).concat(["lanes"]);
}

export function oneGraphArgs(names: string[], nodes: string[], r: LaneRun, roomMib: number, jobs: number, treePeaks: string): string[] {
	const options: string[] = [];
	for (const name of names.concat(nodes)) for (const option of laneOptions(name, r)) if (!option.startsWith("-j") && option != "--summary=all" && !options.includes(option)) options.push(option);
	return ["build", "--colors=off", `-Dlanes=${nodes.join(",")}`, `-Dsubject=${r.subject}`, `-DlaneLimit=${r.limitSecs}`, `-DtestMode=${testMode(r.release)}`, `-DgateRoomMib=${roomMib}`, `--maxrss=${roomMib}Mi`, `-j${jobs}`].concat(treePeaks == "" ? [] : [`-DtreePeaks=${treePeaks}`]).concat(options).concat(["--summary=all", "lanes"]);
}

interface SizeUnit {
	suffix: string;
	mib: number;
}
const SIZE_UNITS: SizeUnit[] = [{ suffix: "Gi", mib: 1024 }, { suffix: "Mi", mib: 1 }, { suffix: "G", mib: 1e9 / 1048576 }, { suffix: "M", mib: 1e6 / 1048576 }];

export function maxRssMib(text: string): number | null {
	for (const unit of SIZE_UNITS) {
		if (!text.endsWith(unit.suffix)) continue;
		const n = text.substring(0, text.length - unit.suffix.length).parseFloat();
		return n > 0 ? Math.floor(n * unit.mib) : null;
	}
	return null;
}

export function builtDirectory(output: string): string | null {
	let found: string | null = null;
	for (const line of output.split("\n")) {
		const at = line.indexOf("Built lanes → ");
		if (at >= 0) found = line.substring(at + "Built lanes → ".length);
	}
	return found;
}

const FORMATTER_PATHS = ["src/compiler/fmt/", "src/parser/", "src/lexer/", "src/ast/", "src/test/fmt/"];

export function fmtRoots(land: boolean, paths: string[], isFile: (path: string) => boolean): string {
	if (!land || paths.some((path: string): boolean => FORMATTER_PATHS.some((own: string): boolean => under(path, own)))) return "";
	return paths.filter((path: string): boolean => (under(path, "src/") || under(path, "std/")) && path.endsWith(".ms") && isFile(path)).join(",");
}

export function solanaWantsReplays(release: boolean, solanaPaths: string[]): boolean {
	return release || solanaPaths.some((path: string): boolean => under(path, "tools/solana/") || under(path, "runtime/freestanding/"));
}

// The IC oracle's twelve slices set the hcr lane's wall at 15-22 min each (rtx, 2026-12-10), so a land runs them only for a
// slice that changes the incremental-compilation machinery they compare, and the release ladder always does.
export function hcrWantsIcOracle(release: boolean, hcrPaths: string[]): boolean {
	return release || hcrPaths.some((path: string): boolean => under(path, "src/test/ic/") || under(path, "src/compiler/transam/"));
}

function digitsAfter(line: string, head: string): number | null {
	if (!line.startsWith(head) || line.length == head.length) return null;
	let n = 0;
	for (let i = head.length; i < line.length; i++) {
		const c = line.charCodeAt(i);
		if (c < 48 || c > 57) return null;
		n = n * 10 + (c - 48);
	}
	return n;
}

export interface LaneLog {
	text: string;
	rc: number;
}

export function laneLog(lane: string, files: string[], read: (name: string) => string | null): LaneLog {
	const own = files.filter((name: string): boolean => name == `${lane}.log`);
	const shards = files.filter((name: string): boolean => name.startsWith(`${lane}.`) && name.endsWith(".log") && name != `${lane}.log`).sort();
	const logs: string[] = [];
	for (const name of own.concat(shards)) if (read(name) != null) logs.push(name);
	if (logs.length == 0) return { text: "", rc: -1 };
	let rc: number = 0;
	let text = "";
	for (const name of logs) {
		const body = read(name) ?? "";
		const lines = body.split("\n");
		if (lines.length > 0 && lines[lines.length - 1] == "") lines.pop();
		const n = lines.length;
		const trailed = n >= 3 && lines[n - 1] == "END" && digitsAfter(lines[n - 2], "RC=") != null && digitsAfter(lines[n - 3], "SECS=") != null;
		for (const line of trailed ? lines.slice(0, n - 3) : lines) text += `${line}\n`;
		let ended: number | null = null;
		for (const line of lines.slice(n > 3 ? n - 3 : 0)) ended = digitsAfter(line, "RC=") ?? ended;
		if (ended == null) text += `graph: ${name} ends without its SECS, RC and END lines\n`;
		const code = ended ?? 1;
		if (code != 0) rc = code;
		if ((lane == "guard" || lane == "hcr") && code != 0 && !lines.some((line: string): boolean => line.startsWith("FAIL "))) {
			const rest = name.substring(lane.length + 1);
			text += `FAIL ${lane} shard ${rest.endsWith(".log") ? rest.substring(0, rest.length - 4) : rest}/${logs.length}: exit ${code} with no named failure\n`;
		}
	}
	return { text, rc };
}

export function blindToTiers(path: string): boolean {
	if (path.startsWith("runtime/") || path.startsWith("std/") || path.startsWith("vendor/")) return true;
	if (path.startsWith("src/test/corpus/") && !path.substring(16).includes("/")) return true;
	if (path.startsWith("src/raiser/") || path.startsWith("src/codegen/raiser/")) return true;
	if (path == "src/transform/raiserLowering.ms" || path == "src/compiler/meta/hostTable.ms") return true;
	return ["buildConfig", "cache", "cc", "compile", "defines", "options", "toolchain"].some((name: string): boolean => path == `src/compiler/${name}.ms`);
}

export function compilerPath(path: string): boolean {
	return path.startsWith("src/") && !path.startsWith("src/test/");
}

export function isModulePath(path: string): boolean {
	return path.endsWith(".ms") || path.endsWith(".cms") || path.endsWith(".jms");
}

export function tierCompiles(deps: string, top: string, changed: string[]): boolean {
	if (deps == "") return true;
	const modules = deps.split("\n");
	return changed.some((path: string): boolean => modules.includes(`${top}/${path}`));
}

test "a path no tier can import as a module needs no tier emitted" {
	const changed = ["src/test/js/declarationBundlers/run.mjs", "tools/bundler-plugin/webpack.test.js", "docs/LANG.md", "src/test/js/a.ms", "std/fs/host.cms", "std/core/array.jms"];
	assert changed.filter(isModulePath).join(" ") == "src/test/js/a.ms std/fs/host.cms std/core/array.jms";
}

test "only the c, cSlow and handoff tiers are sharded, each by its measured count unless one count is given, and the handoff core runs whole" {
	const counts = (jobs: TestJob[]): string => ["src/test/c/index.ms", "src/test/cSlow/index.ms", "src/test/handoff/index.ms"].map((file: string): string => `${jobs.filter((j: TestJob): boolean => j.file == file).length}`).join(" ");
	assert counts(testJobs(0)) == "12 10 12" && testJobs(0).length == 45 && testJobs(0)[11].shard == "11/12" && testJobs(0)[12].file == "src/test/c/core.ms";
	assert testJobs(3).map((j: TestJob): string => `${j.file} ${j.shard}`).slice(0, 6).join("|") == "src/test/c/index.ms 0/3|src/test/c/index.ms 1/3|src/test/c/index.ms 2/3|src/test/c/core.ms -|src/test/cSlow/index.ms 0/3|src/test/cSlow/index.ms 1/3";
	assert testJobs(3).length == 20 && testJobs(1).length == 14 && testJobs(1)[2].shard == "-";
	assert testJobs(3).filter((j: TestJob): boolean => j.shard != "-").every((j: TestJob): boolean => j.file == "src/test/c/index.ms" || j.file == "src/test/cSlow/index.ms" || j.file == "src/test/handoff/index.ms");
	assert testJobs(3).filter((j: TestJob): boolean => j.file == "src/test/handoff/core.ms").map((j: TestJob): string => j.shard).join(",") == "-";
}

test "the kept members of the joined tier run as its one job, where the first stood, each filtered by its directory or file" {
	const scoped = scopeTiers(null, ["src/test/c/index.ms"]);
	const jobs = joinedJobs(testJobs(3).filter((job: TestJob): boolean => scoped.includes(job.file)));
	assert jobs.map((job: TestJob): string => `${job.file} ${job.shard}`).join("|") == "src/test/c/index.ms 0/3|src/test/c/index.ms 1/3|src/test/c/index.ms 2/3|src/test/core.ms -";
	assert joinedTiers(scoped) == "src/test/js/core.ms,src/test/handoff/core.ms,src/test/lang/core.ms,src/test/checker3pass/index.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms";
	assert joinedTiers(scopeTiers(null, [])) == "" && testNode(JOINED_TIER, "-") == "tests.core";
	assert joinedJobs([{ file: "src/test/cSlow/index.ms", shard: "0/3" }]).length == 1;
	assert memberFilter("src/test/c/core.ms") == "/src/test/c/" && memberFilter("src/test/helpers.ms") == "/src/test/helpers.ms > ";
}

test "the joined tier imports exactly its members" {
	const text = readFile(JOINED_TIER);
	assert text.ok;
	const imported = text.value.split("\n").filter((line: string): boolean => line.startsWith("import ")).map((line: string): string => `src/test/${line.substring(line.indexOf("\"./") + 3, line.lastIndexOf("\""))}.ms`);
	assert imported.join(",") == JOINED_MEMBERS.join(","), `${JOINED_TIER} imports ${imported.join(",")}`;
}

test "a tier names its node by its directory or file, and a shard by its index" {
	assert testNode("src/index.ms", "-") == "suite";
	assert testNode("src/test/c/index.ms", "-") == "tests.c" && testNode("src/test/cSlow/index.ms", "1/3") == "tests.cSlow1";
	assert testNode("src/test/handoff/index.ms", "-") == "tests.handoff" && testNode("src/test/handoff/core.ms", "-") == "tests.handoffCore" && testNode("src/test/handoff/index.ms", "2/3") == "tests.handoff2";
	assert testNode("src/test/helpers.ms", "-") == "tests.helpers";
	assert partName("tests", { file: "src/test/cSlow/index.ms", shard: "1/3" }) == "tests.src_test_cSlow_index_ms_1_3.part";
	assert partName("suite", { file: "src/index.ms", shard: "-" }) == "suite.src_index_ms.part";
	assert ownNode("src/test/c/viewArgs.ms") == "own.src_test_c_viewArgs_ms" && ownNode("std/fs/dir.ms") == "own.std_fs_dir_ms";
}

test "a changed tool selects its checks, and the gate's own modules run the gate tool's tests" {
	const there = (path: string): boolean => path != "tools/gone.ms";
	assert toolsNodes(["tools/gate/select.ms", "tools/gate.ms", "tools/gone.ms"], there).join(" ")
		== "tools.tools_gate.ms.check tools.tools_gateTest.ms.run tools.tools_gate_select.ms.check";
	assert toolsNodes(["build.ms", "tools/build/removed.ms"], (path: string): boolean => false).join(" ") == "tools.buildGraph";
	assert toolsNodes(["tools/landWait.ms"], there).join(" ") == "tools.tools_landQueueTest.sh.self-test tools.tools_landWait.ms.check";
	assert toolsNodes(["tools/bundler-plugin/gone.mjs"], (path: string): boolean => false).join(" ") == "tools.tools_bundler-plugin_test.mjs.check tools.tools_bundler-plugin_test.test.mjs.self-test";
	assert toolsNodes(["tools/managedToolchain/fooTest.ms", "tools/managedToolchain/archiveBatchContractTest.ms", "tools/wt.sh"], there).join(" ")
		== "tools.tools_landQueueTest.sh.self-test tools.tools_managedToolchain_archiveBatchContractTest.ms.check tools.tools_managedToolchain_fooTest.ms.check tools.tools_managedToolchain_fooTest.ms.run tools.tools_wt.sh.bash_-n";
}

test "the ladder and a --lanes naming tools run every tool check, and a land the checks of the tools it changes" {
	const there = (path: string): boolean => true;
	assert toolsLaneNodes(true, "", [], there).join(" ") == "tools";
	assert toolsLaneNodes(false, "build,tools", ["--lanes"], there).join(" ") == "tools";
	assert toolsLaneNodes(false, "", ["tools/wt.sh"], there).join(" ") == "tools.tools_landQueueTest.sh.self-test tools.tools_wt.sh.bash_-n";
	assert toolsLaneNodes(false, "toolsx", ["tools/wt.sh"], there).join(" ") == "tools.tools_landQueueTest.sh.self-test tools.tools_wt.sh.bash_-n";
}

test "a lane's build names its nodes, the candidate, its limit and what the lane asks for" {
	const r: LaneRun = { subject: "/c/msc", limitSecs: 5400, par: 4, guardShards: 4, hcrShards: 2, testShards: 3, raiser: true, only: "a,b", release: false, solanaReplays: false, hcrIcOracle: true, suiteSkip: "", fmtRoots: "", joined: "" };
	assert graphArgs("corpus", "corpus", r).join(" ") == "build --colors=off -Dlanes=corpus -Dsubject=/c/msc -DlaneLimit=5400 -DtestMode=release -DcorpusRaiser=1 -DcorpusOnly=a,b lanes";
	assert laneOptions("san", r).join(" ") == "-DcorpusOnly=a,b" && laneOptions("guard", r).join(" ") == "-DguardShards=4" && laneOptions("hcr", r).join(" ") == "-DhcrShards=2";
	assert laneOptions("hcr", { ...r, hcrIcOracle: false }).join(" ") == "-DhcrShards=2 -DhcrIcOracle=0";
	assert hcrWantsIcOracle(true, []) && hcrWantsIcOracle(false, ["src/compiler/transam/query.ms"]) && hcrWantsIcOracle(false, ["src/test/ic/cases/a.txt"])
		&& !hcrWantsIcOracle(false, ["std/fs/index.ms", "src/compiler/cache.ms", "src/compiler/compile.ms", "src/test/hcr/run.ms"]);
	assert laneOptions("solana", r).join(" ") == "-DsolanaReplays=0" && laneOptions("crypto", r).length == 0 && laneOptions("build", r).join(" ") == "-DcandidateLto=1";
	assert laneOptions("tests.cSlow1", r).join(" ") == "-DtestShards=3 --summary=all" && laneOptions("suite", r).join(" ") == "--summary=all" && laneOptions("lsp", r).length == 0;
	assert graphArgs("suite", "suite", { ...r, release: true }).join(" ") == "build --colors=off -Dlanes=suite -Dsubject=/c/msc -DlaneLimit=5400 -DtestMode=debug --summary=all lanes";
	assert graphArgs("suite", "suite", { ...r, suiteSkip: "/t/out/gate/suite.skip" }).join(" ") == "build --colors=off -Dlanes=suite -Dsubject=/c/msc -DlaneLimit=5400 -DtestMode=release -DsuiteSkip=/t/out/gate/suite.skip --summary=all lanes";
	assert laneOptions("tests.c", { ...r, suiteSkip: "/t/out/gate/suite.skip" }).join(" ") == "-DtestShards=3 --summary=all";
	assert laneOptions("tests.core", r).join(" ") == "-DtestShards=3 --summary=all" && laneOptions("tests.core", { ...r, joined: "src/test/helpers.ms" }).join(" ") == "-DtestShards=3 -DjoinedTiers=src/test/helpers.ms --summary=all";
	assert laneOptions("tests.c", { ...r, joined: "src/test/helpers.ms" }).join(" ") == "-DtestShards=3 --summary=all";
	assert laneOptions("tests.c3", { ...r, testShards: 0 }).join(" ") == "--summary=all" && laneOptions("tests.core", { ...r, testShards: 0, joined: "src/test/helpers.ms" }).join(" ") == "-DjoinedTiers=src/test/helpers.ms --summary=all";
}

test "the candidate node is built with the build lane's options, so the build lane takes both generations from the store" {
	const r: LaneRun = { subject: "/c/msc", limitSecs: 5400, par: 4, guardShards: 4, hcrShards: 2, testShards: 3, raiser: true, only: "", release: false, solanaReplays: false, hcrIcOracle: true, suiteSkip: "", fmtRoots: "", joined: "" };
	assert candidateArgs().join(" ") == `build --colors=off -Dlanes=candidate ${laneOptions("build", r).join(" ")} lanes`;
}

test "a release ladder runs wasmmix in its three modes, and solana runs as many nodes at once as the free RAM holds" {
	const r: LaneRun = { subject: "/c/msc", limitSecs: 5400, par: 4, guardShards: 4, hcrShards: 2, testShards: 3, raiser: false, only: "", release: false, solanaReplays: true, hcrIcOracle: true, suiteSkip: "", fmtRoots: "", joined: "" };
	assert laneOptions("wasmmix", r).length == 0 && laneOptions("wasmmix", { ...r, release: true }).join(" ") == "-DwasmmixModes=dev release danger";
	assert laneOptions("solana", r).length == 0 && laneOptions("solana", { ...r, solanaReplays: false }).join(" ") == "-DsolanaReplays=0";
}

test "a land that changes no formatter path formats only its own .ms files, and a formatter path or a full gate every root" {
	const there = (path: string): boolean => path != "src/utils/gone.ms";
	assert fmtRoots(true, ["src/utils/a.ms", "std/x/b.ms", "src/utils/gone.ms", "runtime/drc.h", "docs/a.md"], there) == "src/utils/a.ms,std/x/b.ms";
	assert fmtRoots(true, ["src/utils/a.ms", "src/parser/x.ms"], there) == "" && fmtRoots(true, ["src/test/fmt/run.ms"], there) == "";
	assert fmtRoots(false, ["src/utils/a.ms"], there) == "";
	const r: LaneRun = { subject: "/c/msc", limitSecs: 5400, par: 4, guardShards: 4, hcrShards: 2, testShards: 3, raiser: true, only: "", release: false, solanaReplays: false, hcrIcOracle: true, suiteSkip: "", fmtRoots: "src/utils/a.ms,std/x/b.ms", joined: "" };
	assert laneOptions("fmt", r).join(" ") == "-DfmtRoots=src/utils/a.ms,std/x/b.ms" && laneOptions("fmt", { ...r, fmtRoots: "" }).length == 0;
}

test "the directory a build names last is the one read" {
	assert builtDirectory("x\nBuilt lanes → /a/one\nnoise\n  Built lanes → /a/two\n") == "/a/two";
	assert builtDirectory("nothing built") == null;
}

test "node logs join without their trailers, and the worst exit code is the lane's" {
	const held = new Map<string, string>();
	held.set("guard.0.log", "ok a\n\nSECS=3\nRC=0\nEND\n");
	held.set("guard.1.log", "boom\n\nSECS=4\nRC=2\nEND\n");
	held.set("guard.2.log", "cut short\n");
	held.set("lsp.log", "FAIL x: y\nSECS=1\nRC=1\nEND\n");
	const read = (name: string): string | null => held.get(name) ?? null;
	const guard = laneLog("guard", ["guard.1.log", "lsp.log", "guard.0.log", "guard.2.log"], read);
	assert guard.rc == 1;
	assert guard.text == "ok a\n\nboom\n\nFAIL guard shard 1/3: exit 2 with no named failure\ncut short\ngraph: guard.2.log ends without its SECS, RC and END lines\nFAIL guard shard 2/3: exit 1 with no named failure\n";
	const lsp = laneLog("lsp", ["lsp.log", "guard.0.log"], read);
	assert lsp.rc == 1 && lsp.text == "FAIL x: y\n";
	assert laneLog("fmt", ["lsp.log"], read).rc == -1;
}

test "a land gate runs the cores and the small tiers, and a tier whole only when it is named" {
	assert scopeTiers(null, []).length == TIERS.length - optionalTiers().length;
	assert scopeTiers(null, []).join(",") == "src/test/c/core.ms,src/test/js/core.ms,src/test/handoff/core.ms,src/test/checker3pass/index.ms,src/test/lang/core.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms";
	assert scopeTiers(null, ["src/test/js/index.ms"]).join(",") == "src/test/c/core.ms,src/test/js/index.ms,src/test/handoff/core.ms,src/test/checker3pass/index.ms,src/test/lang/core.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms";
	assert scopeTiers(null, optionalTiers()).join(",") == "src/test/c/index.ms,src/test/cSlow/index.ms,src/test/js/index.ms,src/test/handoff/index.ms,src/test/handoffSlow/index.ms,src/test/checker3pass/index.ms,src/test/lang/index.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms";
	assert scopeTiers(["src/test/c/core.ms", "src/test/lang/core.ms", "src/test/lang/index.ms"], ["src/test/cSlow/index.ms"]).join(",") == "src/test/c/core.ms,src/test/cSlow/index.ms,src/test/lang/core.ms";
	assert CORE_TIERS.every((core: string): boolean => TIERS.includes(core) && TIERS.includes(fullTier(core))) && SLOW_TIERS.every((tier: string): boolean => TIERS.includes(tier));
}

test "a part killed at its time limit is not run again as one killed for memory" {
	assert killedForMemory(137, "gate: test job=x\n(exit 137)\n");
	assert killedForMemory(143, "");
	assert !killedForMemory(137, "ok\n\nTIMEOUT after 5400s, process tree killed\n\nSECS=5400\nRC=137\nEND\n");
	assert !killedForMemory(1, "FAIL a\n");
}

test "a node declares its own measured tree peak, a shard its tier's run, a whole sharded tier its link, and an unmeasured node is refused" {
	const mib = (node: string): number => Math.round(roomOverTheMeasuredPeak(node) / 1024 / 1024 / 1.15);
	assert mib("tests.c11") == 3930 && mib("tests.handoff0") == 3582 && mib("tests.c") == 9080 && mib("tests.c.link") == 9080;
	assert mib("guard.17") == 3428 && mib("boundary.preludePackKey") == 800 && mib("own.src_test_a_ms") == 16140 && mib("tests.jsCore") == 13317;
	let refused = "";
	try {
		roomOverTheMeasuredPeak("nosuchlane");
	} catch (e) {
		refused = e.message;
	}
	assert refused.includes("'nosuchlane' has no measured tree peak");
}

test "a host's own measured tree peak replaces the table's row, under the key the table files the node by" {
	assert treePeakKey("tests.c7") == "tests.c" && treePeakKey("tests.c") == "tests.c.link" && treePeakKey("guard.3") == "guard" && treePeakKey("boundary.preludePackKey") == "boundary.preludePackKey";
	const here = treePeaksOption("tests.c:1000,suite:2000");
	assert Math.round(roomOverTheMeasuredPeak("tests.c4", here) / 1048576 / 1.15) == 1000 && Math.round(roomOverTheMeasuredPeak("suite", here) / 1048576 / 1.15) == 2000;
	assert Math.round(roomOverTheMeasuredPeak("guard.1", here) / 1048576 / 1.15) == 3428;
	let refused = "";
	try {
		treePeaksOption("suite:");
	} catch (e) {
		refused = e.message;
	}
	assert refused.includes("'suite:' is no <node>:<MiB>");
}
