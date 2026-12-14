import { argv, cwd, envPairs, execFileCapture, exit, findOnPath, pid, platform } from "std/process";
import { tmpDir } from "std/os";
import { ensureDir, exists, isDir, isFile, readDirNames, readFile, removeAll, writeFile } from "std/fs";
import { resolve } from "std/fs/path";
import { blindToTiers, compilerPath, CORE_TIERS, fmtRoots, fullTier, GRAPH_LANES_WINDOWS, joinedJobs, joinedTiers, laneLog, memberFilter, optionalTiers, partName, scopeTiers, SLOW_TIERS, TestJob, testJobs, testNode, tierCompiles, toolsNodes } from "./gate/lanes";
import { capJobs, freeCores, idleBetween, owedKb, peakKbOf, ramRoom, shareOfCores } from "./gate/host";
import { failedBuildLog, failureTail, laneNodesIn, liveTickets, rootBuilder, testPeakKb, Ticket } from "./gate/drive";
import { rerunJudges, rerunLanes, scopeKnown } from "./gate/verdict";
import { suiteScope } from "./gate/select";
import { busy, digestOf, green, keptFrom, logEnded, opened, resumeKey, ResumeFacts } from "./gate/resume";
import { acquire, lockQueue, release, scanQueue } from "./gate/queue";

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const compiler = resolve(params.length > 0 ? params[0] : "msc", cwd());

function makeRoot(): string {
	let n = performance.now() as int64;
	const base = resolve(platform == "windows" ? tmpDir() : "/tmp", cwd());
	while (exists(`${base}/msc-gate-verdict-${n}`)) n = n + 1;
	ensureDir(`${base}/msc-gate-verdict-${n}`);
	return `${base}/msc-gate-verdict-${n}`;
}

const shell = platform == "windows" ? findOnPath("bash") : "bash";
const root = makeRoot();
const results: CaseResult[] = [];
const tool = `${root}/gate`;
const built = execFileCapture(compiler, ["build", "tools/gate.ms", `--output=${tool}`], cwd());
if (!built.ok) {
	const diagnostic = (built.error.output + built.error.errorOutput).trim();
	console.log(`FAIL  tools/gate.ms builds  expected=built actual=${diagnostic || built.error.message}`);
	exit(1);
}

function put(path: string, content: string): void {
	ensureDir(path.substring(0, path.lastIndexOf("/")));
	if (writeFile(path, content).ok) return;
	console.log(`gate verdict: cannot write ${path}`);
	exit(1);
}

function log(body: string[], rc: number, secs: number = 3): string {
	return body.concat(["", `SECS=${secs}`, `RC=${rc}`, "END", ""]).join("\n");
}

let cases = 0;
function nextDir(): string {
	return `${root}/case${cases + 1}`;
}
function verdict(known: string, logs: string[][], hostKnown: string = "{}", files: string[][] = [], mode: string = ""): string {
	const dir = nextDir();
	cases = cases + 1;
	ensureDir(dir);
	put(`${dir}.json`, known);
	put(`${dir}.host.json`, hostKnown);
	for (const pair of logs) put(`${dir}/${pair[0]}.log`, pair[1]);
	for (const pair of files) put(`${dir}/${pair[0]}`, pair[1]);
	const flags = mode == "plan" ? ["--plan"] : mode == "run logs" ? [`--slice=${dir}/slice`, `--main=${dir}/main`] : [];
	const r = execFileCapture(tool, [dir, `${dir}.json`, `${dir}.host.json`].concat(flags), cwd());
	const out = r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`;
	return out.trim().split("\n").map((l: string): string => l.trim()).join("|");
}

function record(name: string, expected: string, actual: string): void {
	results.push({ name, expected, actual });
}

function news(out: string): string {
	return out.split("|").filter((l: string): boolean => l.startsWith("new: ")).map((l: string): string => l.substring(5)).join("|");
}

record("each lane names its reds the way its runner prints them",
	[
		"setup: build the fixture", "wrongKey",
		"self-host: builder changed during gen1", "self-host: gen2 differs from gen3",
		"711-http [c]", "js src/test/crypto/ecApiVectors.ms", "src/a.ms",
		"hookOrder", "std/solana/test.ms", "src/test/c/index.ms > no result", "src/x.ms > adds", "tools/wt.sh", "tools/y.ms",
		"handleForeign", "src/compiler/wasmBoundary/jsSideTest.ms", "wasmmix setup: emsdk not found at ~/projects/emsdk",
	].join("|"),
	news(verdict("{}", [
		["boundary", log(["FAIL  wrongKey  expected=a actual=b", "boundary: setup step failed: build the fixture (root /tmp/x)"], 1)],
		["build", log(["FAIL self-host: gen2 differs from gen3 (see out/x)", "FAIL self-host: builder changed during gen1"], 1)],
		["corpus", log(["  ✗ FAIL 711-http [c] exit 1", "note: ✗ FAIL quoted [c]"], 1)],
		["crypto", log(["ok   c src/test/crypto/hashApiVectors.ms 5/5 2s", "RED  js src/test/crypto/ecApiVectors.ms 3/4 exit 1 9s"], 1)],
		["fmt", log(["LOSSY src/a.ms drops a comment"], 1)],
		["guard", log(["\x1b[31mFAIL hookOrder: the ledger differs\x1b[0m"], 1)],
		["solana", log(["FAIL solana std/solana/test.ms: exit 1"], 1)],
		["suite", log([` FAIL  ${cwd()}/src/x.ms`, "  × adds", "NORESULT src/test/c/index.ms > no result"], 1)],
		["tools", log(["FAIL tools/wt.sh: bash -n", "FAIL tools/y.ms: run"], 1)],
		["wasmmix", log(["unit src/test/wasmmix/spec.ms: Tests  4 passed (4)", "unit src/compiler/wasmBoundary/jsSideTest.ms: Tests  1 failed | 5 passed (6)", "  PASS scalars", "  FAIL handleForeign", "    [mixed] stdout differs", "wasmmix setup: emsdk not found at ~/projects/emsdk"], 1)],
	])));

const matrixKnown = '{"toolchain":{"cppCompanion wasm32-wasi build":{}}}';
const matrixRed = "FAIL matrix cppCompanion wasm32-wasi build";
record("the toolchain matrix compares complete row identities with known reds",
	"hello windows-x64 run",
	news(verdict(matrixKnown, [["toolchain", log([
		matrixRed, "FAIL matrix hello windows-x64 run", "matrix: complete",
	], 1)]])));
record("even a known matrix failure cannot hide an incomplete scoreboard",
	"setup: incomplete toolchain matrix",
	news(verdict(matrixKnown, [["toolchain", log([matrixRed], 1)]])));

record("a failed part that names nothing is a red of its own",
	"build|crypto setup|guard.1: exit 2 with no named failure|timed out|lsp: the log has no RC and SECS trailer|wasmmix setup: exit 2 with no named failure",
	news(verdict("{}", [
		["build", log(["nothing named"], 2)],
		["crypto", log(["nothing named"], 2)],
		["guard.0", log(["ok"], 0)],
		["guard.1", log(["nothing named"], 2)],
		["hcr", log(["TIMEOUT after 600s"], 124)],
		["lsp", "ok\n"],
		["wasmmix", log(["nothing named"], 2)],
	])));

record("the parts of a lane give one line with the slowest part's seconds, and green exits 0",
	"gate: guard 9s · 0 red · 0 known · 0 new|gate: GREEN (guard)",
	verdict("{}", [["guard.0", log(["ok a"], 0, 4)], ["guard.1", log(["ok b"], 0, 9)]]));

const rows = "{\"fmt\":{\"a.ms\":{},\"b.ms\":{},\"c.ms\":{}},\"corpus\":{},\"flaky\":{\"c.ms\":{},\"405-counter\":{}}}";
record("a known red is not new, a green known row is named, a flaky id is neither",
	"gate: corpus 3s · 0 red · 0 known · 0 new · 1 flaky (405-counter [c])|gate: fmt 3s · 1 red · 1 known · 0 new · 1 known-now-green (a.ms) · 1 flaky (c.ms)|known-now-green: a.ms|gate: GREEN (corpus, fmt)",
	verdict(rows, [["corpus", log(["✗ FAIL 405-counter [c] hung"], 1)], ["fmt", log(["LOSSY b.ms x", "UNSTABLE c.ms y"], 1)]]));

record("a new red beside a known one fails the gate",
	"gate: fmt 3s · 2 red · 1 known · 1 new · 1 known-now-green (a.ms)|new: e.ms|known-now-green: a.ms|gate: RED (fmt)|exit 1",
	verdict(rows, [["fmt", log(["LOSSY b.ms x", "NO-FMT e.ms"], 1)]]));

record("a second known file adds its rows",
	"gate: fmt 3s · 2 red · 2 known · 0 new · 1 known-now-green (a.ms)|known-now-green: a.ms|gate: GREEN (fmt)",
	verdict(rows, [["fmt", log(["LOSSY b.ms x", "NO-FMT e.ms"], 1)]], "{\"fmt\":{\"e.ms\":{}}}"));

const rerun = log(["  ✗ FAIL onMain [c] exit 1", "  ✗ FAIL once [c] exit 1", "  ✗ FAIL twice [c] exit 1", "  ✗ FAIL never [c] exit 1"], 1);
record("a new red that main shows, or that this candidate shows fewer than twice of three, is not the slice's",
	"gate: corpus 3s · 4 red · 0 known · 1 new · 3 not the slice's|new: twice [c]|not the slice's: never [c] (red 0/3 on this candidate, 0/3 on main)|not the slice's: onMain [c] (red on main 1/3)|not the slice's: once [c] (red 1/3 on this candidate, 0/3 on main)|gate: RED (corpus)|exit 1",
	verdict("{}", [["corpus", rerun]], "{}", [
		["changed.paths", "src/checker/checkPass.ms\n"],
		["corpus.reruns.main", "onMain [c]\n"],
		["corpus.reruns.slice", "once [c]\ntwice [c]\ntwice [c]\nonMain [c]\n"],
	]));

record("reds that are all not the slice's leave the gate green",
	"gate: guard 3s · 1 red · 0 known · 0 new · 1 not the slice's|not the slice's: hookOrder (red on main 3/3)|gate: GREEN (guard)",
	verdict("{}", [["guard", log(["FAIL hookOrder: the ledger differs"], 1)]], "{}", [
		["changed.paths", ""],
		["guard.reruns.main", "hookOrder\nhookOrder\nhookOrder\n"],
		["guard.reruns.slice", "hookOrder\nhookOrder\nhookOrder\n"],
	]));

record("a rerun does not judge a test the slice edits, a missing result or a timeout",
	"src/test/c/index.ms > no result|src/test/c/json.ms > parses numbers|timed out",
	news(verdict("{}", [["tests", log([` FAIL  ${cwd()}/src/test/c/json.ms`, "  × parses numbers", "NORESULT src/test/c/index.ms > no result", "TIMEOUT after 600s"], 1)]], "{}", [
		["changed.paths", "src/test/c/json.ms\n"],
		["tests.reruns.main", "src/test/c/json.ms > parses numbers\nsrc/test/c/index.ms > no result\ntimed out\n"],
		["tests.reruns.slice", ""],
	])));

const scenario = "a module sees the import, as in batch checking; the second edit too";
record("an lsp scenario whose name holds the plan's separators is judged, and the plan asks for the lane",
	`gate: lsp 3s · 1 red · 0 known · 0 new · 1 not the slice's|not the slice's: ${scenario} (red 1/3 on this candidate, 0/3 on main)|gate: GREEN (lsp)|lsp=lsp`,
	[false, true].map((plan: boolean): string => verdict("{}", [["lsp", log([`FAIL ${scenario}: checkpoint 1: got nothing`], 1)]], "{}", plan ? [["changed.paths", ""]] : [
		["changed.paths", ""],
		["lsp.reruns.main", ""],
		["lsp.reruns.slice", `${scenario}\n`],
	], plan ? "plan" : "")).join("|"));

const oracles = log([
	"ok   hcrRunBound",
	"FAIL lowered: overrideInImporter: step 3 (line 36): _dispatch.c differs from a build with no unit present",
	"ic: 2 passed, 0 expected red, 0 skipped, 1 failed",
	"FAIL hcrIcOracle1: a metamorphic IC case failed",
	"FAIL lowered: stdOwnedBuffer (danger): step 4 (line 17): _dispatch.c differs from a build with no unit present",
	"ic: 2 passed, 0 expected red, 0 skipped, 1 failed",
	"FAIL hcrIcOracle2: a metamorphic IC case failed",
	"FAIL lowered: defaultFromRestoredModule: step 2 (line 41): _dispatch.c differs from a build with no unit present",
	"FAIL hcrIcOracle3: a metamorphic IC case failed",
], 1);
record("an IC failure inside an oracle is a red of its own, and the oracle is not the slice's only when every IC failure it printed is not and it reached the IC summary",
	"gate: hcr 3s · 6 red · 0 known · 3 new · 3 not the slice's|new: hcrIcOracle2|new: hcrIcOracle3|new: lowered: stdOwnedBuffer (danger)|not the slice's: lowered: defaultFromRestoredModule (red on main 1/3)|not the slice's: lowered: overrideInImporter (red on main 1/3)|not the slice's: hcrIcOracle1 (its IC failures lowered: overrideInImporter are not the slice's)|gate: RED (hcr)|exit 1",
	verdict("{}", [["hcr", oracles]], "{}", [
		["changed.paths", ""],
		["hcr.reruns.main", "lowered: overrideInImporter\nlowered: defaultFromRestoredModule\n"],
		["hcr.reruns.slice", "lowered: stdOwnedBuffer (danger)\nlowered: stdOwnedBuffer (danger)\n"],
	]));

record("an IC oracle red never reruns, and an IC check and case does",
	"false|true|true",
	[rerunJudges("hcr", "hcrIcOracle4", []), rerunJudges("hcr", "lowered: lentCloneRelowered", []), rerunJudges("hcr", "hcrRunBound", [])].map((b: boolean): string => `${b}`).join("|"));

record("reruns with no list of the slice's changed paths are refused",
	"true",
	`${verdict("{}", [["hcr", log(["FAIL hcrRun: exit 1"], 1)]], "{}", [["hcr.reruns.main", ""], ["hcr.reruns.slice", ""]]).includes("hcr has reruns and")}`);

record("a lane's line ends with its passed and total cases, and names its xpass count",
	"gate: corpus 3s · 0 red · 0 known · 0 new · 2 xpass · 7/9 case|gate: crypto 3s · 0 red · 0 known · 0 new · 40/41 case|gate: fmt 3s · 0 red · 0 known · 0 new|gate: suite 3s · 0 red · 0 known · 0 new · 5/5 case|gate: tests 3s · 0 red · 0 known · 0 new · 82/85 case|gate: wasmmix 3s · 0 red · 0 known · 0 new · 122/124 case|gate: GREEN (corpus, crypto, fmt, suite, tests, wasmmix)",
	verdict("{}", [
		["corpus", log(["1 pass · 0 fail · 0 xfail · 0 xpass", "  9 pass · 9 fail · 0 xfail · 5 xpass", "\x1b[32m7 pass · 2 fail · 4 xfail · 2 xpass"], 0)],
		["crypto", log(["suite: 3/3 cells green, 40/41 tests passed"], 0)],
		["fmt", log(["12 pass · 0 fail", " Tests  3 passed (3)"], 0)],
		["suite", log([" Test Files  1 passed (1)", "      Tests  5 passed (5)"], 0)],
		["tests.c0", log(["      Tests  80 passed (80)"], 0)],
		["tests.c1", log(["      Tests  3 failed | 2 passed (5)", "      Tests  none"], 0)],
		["wasmmix", log(["wasmmix: 122/124 pass"], 0)],
	]));

record("the plan names once each subject a rerun can judge, lane by lane",
	"corpus=once,twice;tests=src/test/c/other.ms",
	verdict("{\"corpus\":{\"old [c]\":{}}}", [
		["corpus", log(["  ✗ FAIL twice [c] exit 1", "  ✗ FAIL twice [js] exit 1", "  ✗ FAIL once [c] exit 1", "  ✗ FAIL old [c] exit 1"], 1)],
		["fmt", log(["LOSSY src/a.ms drops a comment"], 1)],
		["tests", log([` FAIL  ${cwd()}/src/test/c/json.ms`, "  × parses numbers", ` FAIL  ${cwd()}/src/test/c/other.ms`, "  × adds", "  × subtracts", "NORESULT src/test/c/index.ms > no result"], 1)],
	], "{}", [["changed.paths", "src/test/c/json.ms\n"]], "plan"));

function runs(side: string, lane: string, bodies: string[][]): string[][] {
	return bodies.map((body: string[], i: number): string[] => [`${side}/out/reruns/${lane}.${i + 1}.log`, log(body, body.some((l: string): boolean => l.includes("FAIL")) ? 1 : 0)]);
}
const ran = "ran onMain once twice never";
record("a new red is judged from the three run logs of each side",
	"gate: corpus 3s · 4 red · 0 known · 1 new · 3 not the slice's|new: twice [c]|not the slice's: never [c] (red 0/3 on this candidate, 0/3 on main)|not the slice's: onMain [c] (red on main 1/3)|not the slice's: once [c] (red 1/3 on this candidate, 0/3 on main)|gate: RED (corpus)|exit 1",
	verdict("{}", [["corpus", rerun]], "{}", [["changed.paths", "src/checker/checkPass.ms\n"]]
		.concat(runs("main", "corpus", [[ran, "  ✗ FAIL onMain [c] exit 1"], [ran], [ran]]))
		.concat(runs("slice", "corpus", [[ran, "  ✗ FAIL once [c] exit 1", "  ✗ FAIL twice [c] exit 1", "  ✗ FAIL onMain [c] exit 1"], [ran, "  ✗ FAIL twice [c] exit 1"], [ran]])), "run logs"));

const failsIn = (top: string): string[] => [` FAIL  ${top}/src/x.ms`, "  × adds"];
record("a test file red in each checkout's run logs is one name, whatever the checkout's path",
	"gate: tests 3s · 1 red · 0 known · 0 new · 1 not the slice's|not the slice's: src/x.ms > adds (red on main 3/3)|gate: GREEN (tests)",
	verdict("{}", [["tests", log(failsIn(cwd()), 1)]], "{}", [["changed.paths", ""]]
		.concat(runs("main", "tests", [failsIn(`${nextDir()}/main`), failsIn(`${nextDir()}/main`), failsIn(`${nextDir()}/main`)]))
		.concat(runs("slice", "tests", [failsIn(`${nextDir()}/slice`), failsIn(`${nextDir()}/slice`), failsIn(`${nextDir()}/slice`)])), "run logs"));

function hexOf(text: string): string {
	let out = "";
	for (let i = 0; i < text.length; i++) out += (text.charCodeAt(i) + 256).toString(16).substring(1);
	return out;
}
const timed = (file: string, ms: number, name: string): string => `TESTTIME\t${ms}\t0\t${hexOf(`${cwd()}/${file}`)}\t${hexOf(name)}`;
const slowLog = log([timed("src/test/c/mine.ms", 12000, "slow in an edited file"), timed("src/test/c/mine.ms", 9999, "quick in an edited file"), timed("src/test/c/theirs.ms", 71000, "slow in an unedited file")], 0);
record("the tests lane names a test of 10 s or more in a file the slice edits",
	"gate: tests 3s · 0 red · 0 known · 0 new|slow: src/test/c/mine.ms > slow in an edited file 12s|gate: GREEN (tests)",
	verdict("{}", [["tests", slowLog]], "{}", [["changed.paths", "src/test/c/mine.ms\n"]]));
record("a slow test in a file the slice leaves alone, or a quick one in an edited file, is not named",
	"gate: tests 3s · 0 red · 0 known · 0 new|gate: GREEN (tests)",
	verdict("{}", [["tests", slowLog]], "{}", [["changed.paths", "src/test/c/other.ms\n"]]));
record("a TESTTIME row that does not parse is named and leaves the verdict alone",
	"gate: tests 3s · 0 red · 0 known · 0 new|slow: unreadable TESTTIME row: TESTTIME\tx\t0\t00|gate: GREEN (tests)",
	verdict("{}", [["tests", log(["TESTTIME\tx\t0\t00"], 0)]], "{}", [["changed.paths", "src/test/c/mine.ms\n"]]));

function unjudged(reason: string, main: string[][], slice: string[][]): string {
	const out = verdict("{}", [["guard", log(["FAIL hookOrder: the ledger differs"], 1)]], "{}", [["changed.paths", ""]].concat(main).concat(slice), "run logs");
	return out.includes("|new: hookOrder|") && out.includes("gate: RED") && out.includes(`reruns could not judge, so the new reds stay the slice's: `) && out.includes(reason) ? reason : out;
}
const redRun = ["FAIL hookOrder: the ledger differs"];
const threeRed = runs("slice", "guard", [redRun, redRun, redRun]);
record("a run that is missing or names nothing judges nothing",
	"guard.3.log is missing|guard.2.log: exit 1 with no named failure",
	[
		unjudged("guard.3.log is missing", runs("main", "guard", [redRun, redRun]), threeRed),
		unjudged("guard.2.log: exit 1 with no named failure", runs("main", "guard", [redRun, ["FAILED to start hookOrder"], redRun]), threeRed),
	].join("|"));
const lateRun = redRun.concat(["TIMEOUT after 5s, process tree killed"]);
const oneLate = verdict("{}", [["guard", log(redRun, 1)]], "{}", [["changed.paths", ""]].concat(runs("main", "guard", [lateRun, redRun, redRun])).concat(threeRed), "run logs");
const twoLate = verdict("{}", [["guard", log(redRun, 1)]], "{}", [["changed.paths", ""]].concat(runs("main", "guard", [lateRun, redRun, lateRun])).concat(threeRed), "run logs");
const lateLines = (out: string): string => out.split("|").filter((l: string): boolean => l.startsWith("triage: run ")).map((l: string): string => `${l.split(" in ")[0]}${l.substring(l.indexOf(" timed out"))}`).join(",");
record("a run that timed out is named and left out, and a red is judged on the runs that finished, two at least",
	"triage: run 1 timed out after 5s|not the slice's: hookOrder (red on main 2/2)|GREEN#triage: run 1 timed out after 5s,triage: run 3 timed out after 5s|hookOrder finished fewer than two reruns on a side, so its reds stay the slice's|new: hookOrder",
	`${lateLines(oneLate)}|${oneLate.split("|").filter((l: string): boolean => l.startsWith("not the slice's: ")).join("")}|${oneLate.includes("gate: GREEN") ? "GREEN" : oneLate}#`
	+ `${lateLines(twoLate)}|${twoLate.split("|").filter((l: string): boolean => l.includes("finished fewer than two") || l.startsWith("new: ")).join("|")}`);

record("a subject fewer than two runs of a side ran keeps its reds on the slice and the other subjects are judged",
	"gate: corpus 3s · 2 red · 0 known · 1 new · 1 not the slice's|never finished fewer than two reruns on a side, so its reds stay the slice's|new: never [c]|not the slice's: once [c] (red 1/3 on this candidate, 0/3 on main)|gate: RED (corpus)|exit 1",
	verdict("{}", [["corpus", log(["  ✗ FAIL once [c] exit 1", "  ✗ FAIL never [c] exit 1"], 1)]], "{}", [["changed.paths", "src/checker/checkPass.ms\n"]]
		.concat(runs("main", "corpus", [["ran once"], ["ran once"], ["ran once never"]]))
		.concat(runs("slice", "corpus", [["ran once never", "  ✗ FAIL once [c] exit 1"], ["ran once never"], ["ran once never"]])), "run logs"));

const tsanRaceLog = log(["  \u2717 FAIL actorFoo [tsan] exit 66"], 1);
function tsanUnjudged(reason: string, main: string[][], slice: string[][]): string {
	const out = verdict("{}", [["tsan", tsanRaceLog]], "{}", [["changed.paths", "src/checker/checkPass.ms\n"]].concat(main).concat(slice), "run logs");
	return out.includes("|new: actorFoo [tsan]|") && out.includes("gate: RED") && out.includes(`reruns could not judge, so the new reds stay the slice's: `) && out.includes(reason) ? reason : out;
}
const threeRaceMain = runs("main", "tsan", [["  \u2717 FAIL actorFoo [tsan] exit 66"], ["  \u2717 FAIL actorFoo [tsan] exit 66"], ["  \u2717 FAIL actorFoo [tsan] exit 66"]]);
const threeRaceSlice = runs("slice", "tsan", [["  \u2717 FAIL actorFoo [tsan] exit 66"], ["  \u2717 FAIL actorFoo [tsan] exit 66"], ["  \u2717 FAIL actorFoo [tsan] exit 66"]]);
record("a TSan rerun missing its SAN list stays owed: missing log, the subject ran in fewer than two runs",
	"tsan.3.log is missing|gate: tsan 3s \u00b7 1 red \u00b7 0 known \u00b7 1 new|actorFoo finished fewer than two reruns on a side, so its reds stay the slice's|new: actorFoo [tsan]|gate: RED (tsan)|exit 1",
	[
		tsanUnjudged("tsan.3.log is missing", runs("main", "tsan", [["  \u2717 FAIL actorFoo [tsan] exit 66"], ["  \u2717 FAIL actorFoo [tsan] exit 66"]]), threeRaceSlice),
		verdict("{}", [["tsan", tsanRaceLog]], "{}", [["changed.paths", "src/checker/checkPass.ms\n"] as string[]].concat(threeRaceMain)
			.concat(runs("slice", "tsan", [["ran something"], ["ran something"], ["  \u2717 FAIL actorFoo [tsan] exit 66"]])), "run logs"),
	].join("|"));
record("a TSan rerun that finds the same race on both sides exonerates the slice",
	"gate: tsan 3s \u00b7 1 red \u00b7 0 known \u00b7 0 new \u00b7 1 not the slice's|not the slice's: actorFoo [tsan] (red on main 3/3)|gate: GREEN (tsan)",
	verdict("{}", [["tsan", tsanRaceLog]], "{}", [["changed.paths", "src/checker/checkPass.ms\n"]]
		.concat(threeRaceMain)
		.concat(threeRaceSlice), "run logs"));

function inRepo(program: string, args: string[]): string {
	const r = execFileCapture(program == "bash" ? shell : program, args, `${root}/repo`);
	return (r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`).trim().split("\n").map((l: string): string => l.trim()).join("|");
}
ensureDir(`${root}/repo`);
const commit = "git -c user.name=gate -c user.email=gate@test commit -q";
inRepo("bash", ["-c", `git init -q -b main . && ${commit} --allow-empty -m base && git checkout -q -b slice && echo x >edited.ms && git add edited.ms && ${commit} -m slice && echo y >untracked.ms`]);
const fakeBuilderBin = `${root}/fakeBuilder${platform == "windows" ? ".exe" : ""}`;
const fakeBuilderSrc = [
	'import { argv } from "std/process";',
	'import { ensureDir, readFile, writeFile } from "std/fs";',
	'writeFile("../repo.args", argv.slice(1).join("\\n") + "\\n");',
	'const rcFile = readFile("../fakeBuilder.rc");',
	'const mainRc = (rcFile.ok ? rcFile.value : "0").trim();',
	'ensureDir("out/reruns");',
	'ensureDir("out/gate-main/out/reruns");',
	'writeFile("out/reruns/main.log", "\\nSECS=1\\nRC=" + mainRc + "\\nEND\\n");',
	'for (let run = 1; run <= 3; run++) {',
	'    const c = "FAIL hookOrder: the ledger differs\\n\\nSECS=1\\nRC=1\\nEND\\n";',
	'    writeFile("out/reruns/guard." + run + ".log", c);',
	'    writeFile("out/gate-main/out/reruns/guard." + run + ".log", c);',
	'}',
].join("\n");
put(`${root}/fakeBuilderSrc.ms`, fakeBuilderSrc);
const builtFakeBuilder = execFileCapture(compiler, ["build", `${root}/fakeBuilderSrc.ms`, `--output=${fakeBuilderBin}`], cwd());
if (!builtFakeBuilder.ok) {
	console.log(`FAIL  fakeBuilder fixture builds  expected=built actual=${(builtFakeBuilder.error.output + builtFakeBuilder.error.errorOutput).trim()}`);
	exit(1);
}
put(`${root}/repo.lanes/guard.log`, log(["FAIL hookOrder: the ledger differs", "FAIL edited: x", "FAIL untracked: y"], 1));
put(`${root}/repo.json`, "{}");
record("with a builder the tool runs the plan on both sides, from the merge base, and judges the logs it left",
	[
		"gate: guard 3s · 3 red · 0 known · 2 new · 1 not the slice's|new: edited|new: untracked|not the slice's: hookOrder (red on main 3/3)|gate: RED (guard)|exit 1",
		`build|--colors=off|-Drerun=guard=hookOrder|-DrerunBase=${inRepo("git", ["rev-parse", "main"])}|-DlaneLimit=400|-Dsubject=/the/candidate|reruns`,
	].join(" after "),
	[
		inRepo(tool, [`${root}/repo.lanes`, `${root}/repo.json`, `--rerun-with=${fakeBuilderBin}`, "--subject=/the/candidate"]),
		inRepo("cat", [`${root}/repo.args`]),
	].join(" after "));

put(`${root}/fakeBuilder.rc`, "7");
const failedSetup = inRepo(tool, [`${root}/repo.lanes`, `${root}/repo.json`, `--rerun-with=${fakeBuilderBin}`]);
record("a failed main setup cannot exonerate a red from trial logs left on disk", "stays new",
	failedSetup.includes("new: hookOrder") && failedSetup.includes("reruns in main's checkout did not finish") && !failedSetup.includes("not the slice's: hookOrder") ? "stays new" : failedSetup);

function inCheckout(program: string, args: string[]): string[] {
	const r = execFileCapture(program == "bash" ? shell : program, args, cwd());
	return (r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`).split("\n");
}
const imagined = [
	"LICENSE-MIT", "LICENSES/a.txt", ".gitignore", ".github/workflows/a.yml", "notes/x.md", "x.rms", "deep/in/a/tree.rms", "vendor/x/y.c",
	"src/test/c/solanaLayout.ms", "src/test/c/solanaKit/a.ms", "src/transform/native/hcrPatch.ms", "src/transform/native/hcrKit/a.ms",
	"runtime/drc.c", "runtime/drc.d/a.h", "runtime/arena.hpp", "runtime/manual.h", "runtime/manual.hx/a", "runtime/manualMm.hx/a", "runtime/mm.hx/a", "runtime/types.hx/a", "runtime/core/system.hx/a", "runtime/core/systemic.h", "runtime/process.h", "runtime/processEnv.h",
	"src/compiler/meta/hostTable.ms", "src/compiler/deep/a.ms", "src/compiler/a.txt", "std/serialize/json/a.ms", "examples/hcrProbe/a.ms", "tools/a/b/c.ms", "tools/a.msx",
	"src/test/known-red.json", "src/test/corpus/run.ms", "src/test/corpus/programs/p/main.ms", "src/index.ms", "src/indexer.ms", "build.ms",
];
put(`${root}/paths`, inCheckout("bash", ["-c", "git ls-files 2>/dev/null | grep . || find src std runtime tools examples docs -type f -not -path '*/node_modules/*'"]).concat(imagined).join("\n"));
const routedBySh = inCheckout("bash", ["-c", `bash tools/gate.sh --route <${root}/paths`]);
const routedByMs = inCheckout(tool, ["route", `${root}/paths`]);
function firstDifference(sh: string[], ms: string[]): string {
	for (let i = 0; i < sh.length || i < ms.length; i++) {
		if (i >= sh.length || i >= ms.length || sh[i] != ms[i]) return `row ${i + 1}: gate.sh '${i < sh.length ? sh[i] : "nothing"}', gate.ms '${i < ms.length ? ms[i] : "nothing"}'`;
	}
	return "the same rows";
}
record("every path of the tree, and paths at the edges of each rule, reach the lanes tools/gate.sh routes them to",
	`more than 20000 rows|the same rows`, `${routedBySh.length > 20000 ? "more than 20000" : `${routedBySh.length}`} rows|${firstDifference(routedBySh, routedByMs)}`);

ensureDir(`${root}/picked`);
function inPicked(program: string, args: string[]): string {
	const r = execFileCapture(program == "bash" ? shell : program, args, `${root}/picked`);
	return (r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`).trim().split("\n").map((l: string): string => l.trim()).join("|");
}
inPicked("bash", ["-c", [
	"git init -q -b main . && git config core.autocrlf false && mkdir -p src/checker src/compiler src/test/corpus/programs/alpha src/lexer docs tools",
	"echo out/ >.gitignore && echo x >src/test/corpus/programs/alpha/main.ms && echo x >src/test/corpus/programs/beta.ms && echo x >docs/a.md && git add . && " + commit + " -m base && git checkout -q -b slice",
	"echo y >src/checker/flow.ms && echo y >src/compiler/cache.ms && echo y >docs/a.md && git add . && " + commit + " -m slice",
	"echo z >src/test/corpus/programs/alpha/main.ms && echo z >tools/new.ms",
].join(" && ")]);
const gateSh = `${cwd()}/tools/gate.sh`;
function picks(sh: string[], ms: string[]): string {
	const bySh = inPicked("bash", [gateSh, "--dry-run"].concat(sh));
	const byMs = inPicked(tool, ["lanes"].concat(ms));
	return bySh == byMs ? (bySh.includes("gate: build <- ") ? "the same lines" : `the same lines, and no build lane: ${bySh}`) : `gate.sh: ${bySh} · gate.ms: ${byMs}`;
}
record("a land gate picks the lanes tools/gate.sh --dry-run picks, for the same reasons",
	["the same lines", "the same lines", "the same lines", "the same lines", "the same lines", "the same lines"].join("|"),
	[picks([], []), picks(["--full"], ["--full"]), picks(["--with", "cache,tsan"], ["--with=cache,tsan"]), picks(["--programs", "beta"], ["--programs=beta"]),
		picks(["--release"], ["--release"]), picks(["--base", "slice"], ["--base=slice"])].join("|"));
inPicked("bash", ["-c", "git add -A && " + commit + " -m rest && mkdir -p src/test/cSlow && echo v >src/test/cSlow/a.ms"]);
record("a change under a slow tier, or --with tests, runs the slow tiers in both, and a change beside them does not",
	"the same lines|the same lines|the same lines|the same lines",
	[picks(["--base", "HEAD"], ["--base=HEAD"]), picks(["--with", "tests", "--base", "HEAD"], ["--with=tests", "--base=HEAD"]),
		picks(["--base", "slice"], ["--base=slice"]), picks(["--full", "--base", "HEAD"], ["--full", "--base=HEAD"])].join("|"));
inPicked("bash", ["-c", "rm -rf src/test/cSlow && echo w >src/lexer/a.ms"]);
record("a change that touches no corpus program leaves corpus and san out in both, until tsan or --programs brings them",
	"the same lines|the same lines|the same lines",
	[picks(["--base", "HEAD"], ["--base=HEAD"]), picks(["--with", "tsan", "--base", "HEAD"], ["--with=tsan", "--base=HEAD"]),
		picks(["--programs", "beta", "--base", "HEAD"], ["--programs=beta", "--base=HEAD"])].join("|"));
record("--lanes and a name that is no lane or no program end the same way in both",
	"the same lines, and no build lane: gate: san <- tsan reads the program list the san run writes|gate: tsan <- --lanes|gate: no narrowing for san (--lanes runs a lane whole)" +
		"|the same lines, and no build lane: gate: unknown lane 'nope' in --with|exit 2|the same lines, and no build lane: gate: --programs names 'gamma', which is not a corpus program|exit 2",
	[picks(["--lanes", "tsan"], ["--lanes=tsan"]), picks(["--with", "nope"], ["--with=nope"]), picks(["--programs", "gamma"], ["--programs=gamma"])].join("|"));

function drives(words: string[]): string {
	const bySh = inPicked("bash", [gateSh, "--dry-run"].concat(words));
	const byMs = inPicked(tool, ["run", "--dry-run"].concat(words));
	return bySh == byMs ? "the same lines" : `gate.sh: ${bySh} · gate.ms: ${byMs}`;
}
record("gate run takes the words of tools/gate.sh, and with --dry-run prints its lines and runs nothing",
	"the same lines|the same lines|the same lines|the same lines|the same lines",
	[drives(["--base", "HEAD"]), drives(["--with", "cache,tsan", "--base", "HEAD"]), drives(["--programs", "beta", "--base", "HEAD"]), drives(["--lanes", "build,lsp"]), drives(["--release"])].join("|"));
function stops(words: string[], from: string): string {
	const cut = (text: string): string => text.indexOf(from) < 0 ? `no '${from}' in: ${text}` : text.substring(text.indexOf(from));
	const bySh = cut(inPicked("bash", [gateSh].concat(words)));
	const byMs = cut(inPicked(tool, ["run"].concat(words)));
	return bySh == byMs ? byMs : `gate.sh: ${bySh} · gate.ms: ${byMs}`;
}
const offMain = stops(["--record", "--local"], "gate: --record: this checkout differs from main");
const offPlatform = stops(["--record"], "gate: --record");
record("a record is refused as tools/gate.sh refuses it: --local alone, a checkout that differs from main, and the tracked set off macOS",
	"gate: --local only modifies --record|exit 2 · names the paths and exits 2 · the same refusal",
	[stops(["--local"], "gate: --local"),
		offMain.startsWith("gate: --record: this checkout differs from main on paths the lanes test:|src/checker/flow.ms|") && offMain.endsWith("|exit 2") ? "names the paths and exits 2" : offMain,
		offPlatform.startsWith("gate: --record") && offPlatform.endsWith("|exit 2") ? "the same refusal" : offPlatform].join(" · "));
const refusedWord = inPicked(tool, ["run", "--frobnicate"]);
record("gate run refuses a word it does not know",
	"usage: exit 2", `${refusedWord.startsWith("usage: gate run ") ? "usage: " : refusedWord}${refusedWord.substring(refusedWord.lastIndexOf("|") + 1)}`);

const heldRow = `"old [c]":{"since":"a","note":"n"}`;
inPicked("bash", ["-c", `mkdir -p src/test && echo '{"corpus":{${heldRow}}}' >src/test/known-red.json && git add -A && ` + commit + ` -m known && echo w >src/lexer/c.ms && echo '{"corpus":{${heldRow},"new [c]":{"since":"b","note":"n"}}}' >src/test/known-red.json`]);
const refused = picks(["--base", "HEAD"], ["--base=HEAD"]);
inPicked("bash", ["-c", `echo '{"corpus":{${heldRow},"new [c]":{"since":"b","note":"n","approved":"2026-11-19 ok"}}}' >src/test/known-red.json`]);
record("a known red added without the person's yes stops both before any lane, and one with it does not",
	`the same lines, and no build lane: gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|needs approval: corpus · new [c]|gate: RED (known red(s) added without the person's yes: record it in "approved" as the date and their words)|exit 1|the same lines`,
	[refused, picks(["--base", "HEAD"], ["--base=HEAD"])].join("|"));

function shKnown(body: string): string[] {
	return inCheckout("bash", ["-c", `set -uo pipefail; source <(sed -n '/^known_format() {/,/^}/p;/^prune_known() {/,/^}/p' tools/gate.sh); ${body}`]);
}
const writtenBySh = shKnown("known_format <src/test/known-red.json");
record("the known reds of this tree are written as tools/gate.sh writes them",
	"more than 10 rows|the same rows",
	`${writtenBySh.length > 10 ? "more than 10" : `${writtenBySh.length}`} rows|${firstDifference(writtenBySh, inCheckout(tool, ["known", "format", "src/test/known-red.json"]))}`);
put(`${root}/known.json`, `{"guard":{"g":{"since":"x","note":"n"}},"flaky":{},"corpus":{"b [c]":{"since":"x","note":"é \\"q\\" <a&b>"},"a [c]":{"since":"y","note":"","approved":"2026-11-19 ok"}}}\n`);
put(`${root}/stale`, "corpus\ta [c]\ntests\tnone\n");
put(`${root}/stale.none`, "tests\tnone\ncorpus\tnone\n");
function pruned(stale: string): string {
	const bySh = shKnown(`KNOWN=${root}/known.json; prune_known ${root}/${stale} ${root}/${stale}.sh.json; echo "rc $?"; cat ${root}/${stale}.sh.json 2>/dev/null || echo no file`).join("|");
	const byMs = inCheckout("bash", ["-c", `${tool} known prune ${root}/known.json ${root}/${stale} ${root}/${stale}.ms.json; echo "rc $?"; cat ${root}/${stale}.ms.json 2>/dev/null || echo no file`]).join("|");
	return bySh == byMs ? `the same: ${bySh}` : `gate.sh: ${bySh} · gate.ms: ${byMs}`;
}
record("a known red that passes now is dropped from the file as tools/gate.sh drops it, and no file is written when none is held",
	`the same: rc 0|{|  "corpus": {|    "b [c]": {"since":"x","note":"é \\"q\\" <a&b>"}|  },|  "flaky": {},|  "guard": {|    "g": {"since":"x","note":"n"}|  }|}||the same: rc 0|no file|`,
	[pruned("stale"), pruned("stale.none")].join("|"));

inPicked("bash", ["-c", `{ git diff --name-only --no-renames HEAD; git ls-files --others --exclude-standard; } | sort -u >${root}/picked.paths`]);
const fromGit = inPicked(tool, ["lanes", "--base=HEAD"]);
record("gate lanes picks the same from a file of changed paths as from git",
	"the same lines, with a build lane",
	fromGit == inPicked(tool, ["lanes", "--base=HEAD", `--paths=${root}/picked.paths`]) ? `the same lines, ${fromGit.includes("gate: build <- ") ? "with" : "without"} a build lane` : fromGit);
inPicked("bash", ["-c", "git add -A && " + commit + " -m lexer && mkdir -p tools/gate && printf '# slow\\n\\nsrc/checker/flow.ms > one\\nsrc/checker/flow.ms > two\\nsrc/compiler/cache.ms > three\\n' >tools/gate/suiteSlow.txt && echo msc >>.gitignore && git add -A && "
	+ commit + " -m list && echo s >src/checker/flow.ms && echo s >src/lexer/b.ms && printf '#!/bin/sh\\necho \"  --tests-skip-from=<file>  test: without\"\\n' >msc && chmod +x msc"]);
const suiteSaid = inPicked("bash", [gateSh, "--dry-run", "--base", "HEAD"]).split("|").filter((line: string): boolean => line.startsWith("gate: suite ")).join("|");
record("a land's suite leaves out its listed slow tests in both, a module's run when the change edits it, and a flag runs it whole",
	["the same lines", "the same lines", "the same lines", "the same lines", "the same lines",
		"gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: suite skips its 1 slow tests (tools/gate/suiteSlow.txt); a module's run when the change edits it, with --with suite or in the full gate|gate: suite runs the slow tests of src/checker/flow.ms <- src/checker/flow.ms"].join("|"),
	[picks(["--base", "HEAD"], ["--base=HEAD", "--builder-skips=1"]), picks(["--base", "slice"], ["--base=slice", "--builder-skips=1"]), picks(["--with", "suite", "--base", "HEAD"], ["--with=suite", "--base=HEAD", "--builder-skips=1"]),
		picks(["--full", "--base", "HEAD"], ["--full", "--base=HEAD", "--builder-skips=1"]), picks(["--release", "--base", "HEAD"], ["--release", "--base=HEAD", "--builder-skips=1"]), suiteSaid].join("|"));
inPicked("bash", ["-c", "printf '#!/bin/sh\\necho \"  --tests-in-dir  test: only\"\\n' >msc"]);
const suiteSaidOld = inPicked("bash", [gateSh, "--dry-run", "--base", "HEAD"]).split("|").filter((line: string): boolean => line.startsWith("gate: suite runs") || line.startsWith("gate: suite skips")).join("|");
record("a builder whose --help does not name --tests-skip-from runs the suite whole in both, and a flag is named before it",
	"the same lines|the same lines|gate: suite runs whole <- the builder predates --tests-skip-from",
	[picks(["--base", "HEAD"], ["--base=HEAD", "--builder-skips=0"]), picks(["--full", "--base", "HEAD"], ["--full", "--base=HEAD", "--builder-skips=0"]), suiteSaidOld].join("|"));
inPicked("bash", ["-c", "echo 'src/checker/flow.ms nothing' >tools/gate/suiteSlow.txt"]);
record("a list entry that is not '<module> > <test name>' stops both before any lane",
	"the same lines, and no build lane: gate: tools/gate/suiteSlow.txt: 'src/checker/flow.ms nothing' is not '<module> > <test name>'|exit 2",
	picks(["--base", "HEAD"], ["--base=HEAD"]));

function shFunctions(names: string[], body: string): string[] {
	const picked = names.map((name: string): string => `/^${name}() [{(]$/,/^[})]/p;/^${name}() {.*}$/p;/^${name}=/p`).join(";");
	const script = `${root}/oracle.sh`;
	put(script, `set -uo pipefail; export LC_ALL=C; source <(sed -n '${picked}' tools/gate.sh); ${body}\n`);
	return inCheckout("bash", [script]);
}
const toolPaths = inCheckout("bash", ["-c", "git ls-files tools 2>/dev/null | grep . || find tools -type f"]).filter((path: string): boolean => path != "")
	.concat(["build.ms", "tools/build/gone.ms", "tools/bundler-plugin/gone.mjs", "src/test/js/declarationBundlers/gone.ts", "tools/gone.sh", "tools/gone.ms"]);
put(`${root}/tools.out/why`, toolPaths.map((path: string): string => `tools\t${path}`).concat(["build\ttools/gate.ms", ""]).join("\n"));
const nodesBySh = shFunctions(["tool_node", "tools_nodes"], `OUT=${root}/tools.out; tools_nodes | sort -u`);
record("every tool of the tree selects the checks tools/gate.sh selects for it",
	"more than 20 rows|the same rows",
	`${nodesBySh.length > 20 ? "more than 20" : `${nodesBySh.length}`} rows|${firstDifference(nodesBySh, toolsNodes(toolPaths, (path: string): boolean => isFile(`${cwd()}/${path}`)).concat([""]))}`);

put(`${root}/rootGraph/why`, "tools\tbuild.ms\ntools\ttools/build/removed.ms\n");
put(`${root}/rootGraph/candidate`, '#!/bin/sh\n[ "$1" = check ] && exit 0\n[ "$MSC" = "$0" ] || exit 9\nprintf "%s\\n" "$*"\nexit 7\n');
inCheckout("chmod", ["+x", `${root}/rootGraph/candidate`]);
const directGraph = shFunctions(["run_tool_test", "run_tools_lane"], `OUT=${root}/rootGraph; CAND=$OUT/candidate; run_tools_lane`);
record("the direct tools lane tests the root graph with the candidate once and propagates its failure",
	"test tools/build/graphTest.ms --tests-in-dir|FAIL tools/build/graphTest.ms: run|exit 1", directGraph.join("|").trim());

const triageNames = [
	"spanLendResize", "spanLendResize [c]", "wasmmix setup: emsdk not found at ~/projects/emsdk", "src/test/wasmmix/spec.ms", "hookOrder", "711-http [c]", "edited [c]",
	"src/test/c/json.ms > parses numbers", "src/test/c/edited.ms > adds", "src/test/c/index.ms > no result", "guard.1: exit 2 with no named failure", "timed out",
	"setup: build the fixture", "self-host: gen2 differs from gen3", "hcrRun", "a scenario that hovers",
];
const triagePaths = ["src/checker/flow.ms", "src/test/corpus/programs/edited.ms", "src/test/c/edited.ms"];
const triageLanes = ["corpus", "san", "tsan", "guard", "hcr", "lsp", "tests", "suite", "wasmmix", "crypto", "fmt"];
put(`${root}/triage.names`, triageNames.join("\n") + "\n");
const eligibleBySh = shFunctions(["TRIAGE_LANES", "triage_subject", "triage_eligible"],
	`paths='${triagePaths.join("\n")}'; for lane in ${triageLanes.join(" ")}; do case "$TRIAGE_LANES" in *" $lane "*) triage_eligible "$lane" <${root}/triage.names | sed "s/^/$lane\t/" ;; esac; done`);
const eligibleByMs: string[] = [];
for (const lane of triageLanes) {
	if (!rerunLanes.includes(lane)) continue;
	for (const name of triageNames) if (rerunJudges(lane, name, triagePaths)) eligibleByMs.push(`${lane}\t${name}`);
}
record("the reds a rerun may judge are those tools/gate.sh sends to triage, lane by lane",
	"more than 50 rows|the same rows",
	`${eligibleBySh.length > 50 ? "more than 50" : `${eligibleBySh.length}`} rows|${firstDifference(eligibleBySh, eligibleByMs.concat([""]))}`);

const cachedRun = log(["  ✗ FAIL standing [c] exit 1", "  ✗ FAIL fresh [c] exit 1"], 1);
const cachedFiles = [["changed.paths", ""], ["corpus.reruns.cached", "standing [c]\nother [js]\n"]];
put(`${root}/triageCached/names`, "standing [c]\nfresh [c]\n");
put(`${root}/triageCached/cache`, "standing [c]\nother [js]\n");
const cachedBySh = shFunctions(["triage_cached"], `triage_cached ${root}/triageCached/names ${root}/triageCached/cache | cut -f1 | paste -sd, -; paste -sd, ${root}/triageCached/names`);
const cachedVerdict = verdict("{}", [["corpus", cachedRun]], "{}", cachedFiles);
const cachedByMs = `${cachedVerdict.split("|").filter((l: string): boolean => l.startsWith("not the slice's: ")).map((l: string): string => l.substring(17).split(" (")[0]).join(",")}#${news(cachedVerdict).split("|").join(",")}`;
record("a red an earlier gate saw on this main is not the slice's without a rerun and the others wait for one, as tools/gate.sh judges them",
	"standing [c]#fresh [c]|the same",
	`${cachedByMs}|${cachedByMs == `${cachedBySh[0]}#${cachedBySh[1]}` ? "the same" : `gate.sh ${cachedBySh.join("#")}`}`);
record("the reruns leave out a red an earlier gate saw on this main",
	"corpus=fresh", verdict("{}", [["corpus", cachedRun]], "{}", cachedFiles, "plan"));

const finishedFiles: string[][] = [["names", "once [c]\nnever [c]\nnever [js]\nonMain [c]\ntwice [c]\n"], ["main", "onMain [c]\n"], ["slice", "once [c]\ntwice [c]\ntwice [c]\n"],
	["mainFinished", "once\nonce\nnever\nonMain\nonMain\ntwice\ntwice\n"], ["sliceFinished", "once\nonce\nnever\nnever\nonMain\nonMain\ntwice\ntwice\n"]];
for (const f of finishedFiles) put(`${root}/triageFinished/${f[0]}`, f[1]);
const t = `${root}/triageFinished`;
const finishedBySh = shFunctions(["triage_subject", "triage_short", "triage_judge"],
	`triage_short corpus ${t}/names ${t}/mainFinished ${t}/sliceFinished >${t}/short; grep -vxF -f ${t}/short ${t}/names >${t}/rest; `
	+ `triage_judge corpus ${t}/rest ${t}/main ${t}/slice ${t}/mainFinished ${t}/sliceFinished | sed 's/\t/ (/; s/$/)/' >${t}/judged; `
	+ `grep -vxF -f <(sed 's/ (.*//' ${t}/judged) ${t}/names | sort | paste -sd'|' -; paste -sd'|' ${t}/judged`);
const finishedVerdict = verdict("{}", [["corpus", log(["  ✗ FAIL once [c] exit 1", "  ✗ FAIL never [c] exit 1", "  ✗ FAIL never [js] exit 1", "  ✗ FAIL onMain [c] exit 1", "  ✗ FAIL twice [c] exit 1"], 1)]], "{}", [
	["changed.paths", ""], ["corpus.reruns.main", "onMain [c]\n"], ["corpus.reruns.slice", "once [c]\ntwice [c]\ntwice [c]\n"],
	["corpus.reruns.main.finished", finishedFiles[3][1]], ["corpus.reruns.slice.finished", finishedFiles[4][1]],
]);
const finishedByMs = `${news(finishedVerdict)}#${finishedVerdict.split("|").filter((l: string): boolean => l.startsWith("not the slice's: ")).map((l: string): string => l.substring(17)).sort().join("|")}`;
record("a red is judged on the reruns that finished, at least two a side, as tools/gate.sh judges it",
	"never [c]|never [js]|twice [c]#onMain [c] (red on main 1/2)|once [c] (red 1/2 on this candidate, 0/2 on main)#the same",
	`${finishedByMs}#${finishedByMs == `${finishedBySh[0]}#${finishedBySh[1].split("|").sort().join("|")}` ? "the same" : `gate.sh ${finishedBySh.join("#")}`}`);

const windowsLanesBySh = shFunctions(["GRAPH_LANES_WINDOWS"], `echo $GRAPH_LANES_WINDOWS`);
record("the lanes a Windows gate runs through the build graph are those of tools/gate.sh",
	"the same",
	windowsLanesBySh.join("") == GRAPH_LANES_WINDOWS.join(" ") ? "the same" : `gate.sh: ${windowsLanesBySh.join("")} · gate.ms: ${GRAPH_LANES_WINDOWS.join(" ")}`);

const jobsBySh = shFunctions(["TIERS", "SHARDED_TIERS", "test_jobs", "test_node", "part_of"],
	`OUT=o; for TEST_SHARDS in 3 1; do test_jobs | while read -r f s; do if [ "$s" = - ]; then echo "$f $s $(test_node "$f" --tests-in-dir) $(part_of tests "$f")"; else echo "$f $s $(test_node "$f" --tests-in-dir "--tests-shard=$s") $(part_of tests "$f.$s")"; fi; done; done; echo "$(test_node src/index.ms) $(part_of suite src/index.ms)"`);
const jobsByMs: string[] = [];
for (const shards of [3, 1]) for (const job of testJobs(shards)) jobsByMs.push(`${job.file} ${job.shard} ${testNode(job.file, job.shard)} o/${partName("tests", job)}`);
jobsByMs.push(`${testNode("src/index.ms", "-")} o/${partName("suite", { file: "src/index.ms", shard: "-" })}`);
record("the tiers, their shards, their nodes and their part files are those of tools/gate.sh",
	"35 rows|the same rows", `${jobsBySh.length - 1} rows|${firstDifference(jobsBySh, jobsByMs.concat([""]))}`);

const keptSets: (string[] | null)[] = [null, ["src/test/c/core.ms", "src/test/helpers.ms"], ["src/test/cSlow/index.ms", "src/test/js/index.ms", "src/test/js/core.ms"]];
const wholeSets: string[][] = [[], ["src/test/c/index.ms", "src/test/cSlow/index.ms"], optionalTiers()];
const scopeBySh = shFunctions(["TIERS", "SLOW_TIERS", "CORE_TIERS", "INERT", "full_tier", "optional_tiers", "whole_flag", "tier_reason", "tier_scope"],
	`lanes_arg=""; release=0; record=0; full=0; for kept in "-" "src/test/c/core.ms src/test/helpers.ms" "src/test/cSlow/index.ms src/test/js/index.ms src/test/js/core.ms"; do for mode in none some all; do with_arg=""; paths=""; [ "$mode" != some ] || paths=$'src/test/c/a.ms\nsrc/test/cSlow/b.ms\nsrc/test/c/core.ms'; [ "$mode" != all ] || with_arg=tests; OUT=${root}/slow; rm -rf $OUT; mkdir -p $OUT/tier; [ "$kept" = - ] || printf '%s\\n' $kept >$OUT/tier/keep; tier_scope; echo "$(paste -sd, $OUT/tier/keep)"; done; done`);
const scopeByMs: string[] = [];
for (const kept of keptSets) for (const whole of wholeSets) scopeByMs.push(scopeTiers(kept, whole).join(","));
record("the tiers a land gate keeps, with a tier whole or only its core, are those of tools/gate.sh",
	"9 rows|the same rows", `${scopeBySh.length - 1} rows|${firstDifference(scopeBySh, scopeByMs.concat([""]))}`);
const joinedKeeps: string[][] = [scopeTiers(null, []), scopeTiers(null, ["src/test/c/index.ms", "src/test/cSlow/index.ms"]), scopeTiers(null, optionalTiers()), ["src/test/cSlow/index.ms"]];
const joinedBySh = shFunctions(["TIERS", "SHARDED_TIERS", "CORE_TIERS", "JOINED_TIER", "JOINED_MEMBERS", "test_jobs", "joined_jobs", "joined_tiers", "member_filter", "joined_filter_args"],
	`TEST_SHARDS=3; ` + joinedKeeps.map((keep: string[]): string => `printf '%s\\n' ${keep.join(" ")} >${root}/joined.keep; joined_csv=$(joined_tiers ${root}/joined.keep); `
		+ `echo "$(test_jobs | awk -v k=${root}/joined.keep 'BEGIN { while ((getline l < k) > 0) w[l] = 1 } w[$1] { print }' | joined_jobs | paste -sd, -)|$joined_csv|$(joined_filter_args | paste -sd, -)"`).join("; "));
const joinedByMs = joinedKeeps.map((keep: string[]): string => {
	const csv = joinedTiers(keep);
	const jobs = joinedJobs(testJobs(3).filter((job: TestJob): boolean => keep.includes(job.file))).map((job: TestJob): string => `${job.file} ${job.shard}`).join(",");
	return `${jobs}|${csv}|${csv == "" ? "" : csv.split(",").map((tier: string): string => `--tests-filter=${memberFilter(tier)}`).join(",")}`;
});
record("the joined tier's job, the members it keeps and their filters are those of tools/gate.sh",
	"4 rows|the same rows", `${joinedBySh.length - 1} rows|${firstDifference(joinedBySh, joinedByMs.concat([""]))}`);
const fmtDiffs: string[][] = [["1", "src/utils/a.ms", "std/x/b.ms", "src/utils/gone.ms", "runtime/drc.h"], ["1", "src/utils/a.ms", "src/parser/x.ms"], ["1", "src/test/fmt/run.ms", "std/x/b.ms"], ["0", "src/utils/a.ms"]];
const fmtBySh = shFunctions(["FMT_OWN", "fmt_roots"], `d=${root}/fmtRoots; mkdir -p $d/src/utils $d/std/x; touch $d/src/utils/a.ms $d/std/x/b.ms; cd $d; `
	+ fmtDiffs.map((diff: string[]): string => `echo "[$(land=${diff[0]} paths=$'${diff.slice(1).join("\\n")}' fmt_roots)]"`).join("; "));
const fmtByMs = fmtDiffs.map((diff: string[]): string => `[${fmtRoots(diff[0] == "1", diff.slice(1), (path: string): boolean => path == "src/utils/a.ms" || path == "std/x/b.ms")}]`);
record("the files a land's fmt lane formats are those of tools/gate.sh",
	"4 rows|the same rows", `${fmtBySh.length - 1} rows|${firstDifference(fmtBySh, fmtByMs.concat([""]))}`);
const ownBuilder = platform == "windows" ? "msc.exe" : "msc";
const buildersBySh = shFunctions(["standing_builder"], `d=${root}/builder; mkdir -p $d/own $d/none; printf '#!/bin/sh\\n' >$d/own/${ownBuilder}; chmod +x $d/own/${ownBuilder}; touch -t 200001010000 $d/own/${ownBuilder}; `
	+ `[ "$(TOP=$d/own standing_builder)" = $d/own/msc ] && echo own; [ "$(TOP=$d/none standing_builder)" = "$(command -v msc)" ] && echo path`);
const builderOnPath = rootBuilder(`${root}/builder/none`);
const buildersByMs = [rootBuilder(`${root}/builder/own`) == `${root}/builder/own/${ownBuilder}` ? "own" : "", builderOnPath != "" && !builderOnPath.startsWith(root) ? "path" : ""];
record("the builder is the checkout's own msc however old, and the one on PATH only without it, as tools/gate.sh takes it",
	"2 rows|the same rows", `${buildersBySh.length - 1} rows|${firstDifference(buildersBySh, buildersByMs.concat([""]))}`);
const suiteList = ["src/a.ms > one", "src/a.ms > two > three", "src/b.ms > slow"];
const suitePaths: string[][] = [["src/x.ms", "src/a.md"], ["src/a.ms"], ["src/b.ms", "src/a.ms", "docs/a.md"]];
const suiteBySh = shFunctions(["INERT", "SUITE_SLOW", "whole_flag", "suite_whole", "suite_slow_entries", "suite_edited", "suite_skips"],
	`TOP=${root}/suite; mkdir -p $TOP/tools/gate; printf '# h\\n\\n%s\\n' ${suiteList.map((entry: string): string => `'${entry}'`).join(" ")} >$TOP/$SUITE_SLOW; lanes_arg=""; release=0; record=0; `
	+ `for suite_option in 1 0; do for with_arg in "" suite; do for full in 0 1; do for paths in ${suitePaths.map((paths: string[]): string => `$'${paths.join("\\n")}'`).join(" ")}; do echo "$(suite_skips | paste -sd, -)#$(suite_edited | paste -sd, -)#$(suite_whole)"; done; done; done; done`);
const suiteByMs: string[] = [];
for (const builderSkips of [true, false]) {
	for (const added of [[], ["suite"]]) {
		for (const full of [false, true]) {
			for (const paths of suitePaths) {
				const scope = suiteScope(suiteList, paths, { release: false, record: false, full, lanes: [], added, programs: [] }, builderSkips);
				suiteByMs.push(`${scope.skips.join(",")}#${scope.edited.join(",")}#${scope.whole}`);
			}
		}
	}
}
record("the tests a land's suite leaves out, and the modules whose slow tests it runs, are those of tools/gate.sh",
	"24 rows|the same rows", `${suiteBySh.length - 1} rows|${firstDifference(suiteBySh, suiteByMs.concat([""]))}`);
const tierListsBySh = shFunctions(["SLOW_TIERS", "CORE_TIERS", "full_tier", "TIERS", "optional_tiers"], "echo $SLOW_TIERS; echo $CORE_TIERS; optional_tiers | paste -sd' ' -");
record("the slow, core and optional tiers are those tools/gate.sh lists",
	[SLOW_TIERS.join(" "), CORE_TIERS.join(" "), optionalTiers().join(" ")].join("|"), tierListsBySh.slice(0, 3).join("|"));
function importsOf(file: string): string[] {
	const text = readFile(`${cwd()}/${file}`);
	return text.ok ? text.value.split("\n").filter((line: string): boolean => line.startsWith("import \"")) : ["unreadable"];
}
record("a core index imports only what its full tier imports, and its modules are the ones the tests of its directory name",
	CORE_TIERS.map((core: string): string => `${core} 0 beyond ${fullTier(core)}`).join("|"),
	CORE_TIERS.map((core: string): string => `${core} ${importsOf(core).filter((line: string): boolean => !importsOf(fullTier(core)).includes(line)).length} beyond ${fullTier(core)}`).join("|"));

const nodeLogs = `${root}/nodelogs`;
put(`${nodeLogs}/guard.0.log`, "ok a\n\nSECS=3\nRC=0\nEND\n");
put(`${nodeLogs}/guard.1.log`, "boom\n\nSECS=4\nRC=2\nEND\n");
put(`${nodeLogs}/guard.10.log`, "FAIL g: named\nSECS=4\nRC=1\nEND\n");
put(`${nodeLogs}/guard.2.log`, "cut short\n");
put(`${nodeLogs}/lsp.log`, "FAIL x: y\nSECS=1\nRC=1\nEND\n");
put(`${nodeLogs}/hcr.log`, "quiet\n\nSECS=9\nRC=143\nEND\n");
put(`${nodeLogs}/cache.log`, "SECS=9\nRC=0\nEND\n");
function joined(lane: string): string {
	const bySh = shFunctions(["graph_lane_log"], `graph_lane_log ${nodeLogs} ${lane}; echo "rc $?"`).join("|");
	const names = readDirNames(nodeLogs);
	const made = laneLog(lane, names.ok ? names.value : [], (name: string): string | null => { const text = readFile(`${nodeLogs}/${name}`); return text.ok ? text.value : null; });
	const byMs = made.rc < 0 ? `graph: the build wrote no log of lane ${lane} in ${nodeLogs}|rc 1|` : `${made.text}rc ${made.rc}\n`.split("\n").join("|");
	return bySh == byMs ? "the same" : `gate.sh: ${bySh} · gate.ms: ${byMs}`;
}
record("the logs of a lane's nodes join into the lane log tools/gate.sh reads, with its exit code",
	"the same|the same|the same|the same|the same", ["guard", "lsp", "hcr", "cache", "fmt"].map((lane: string): string => joined(lane)).join("|"));

const redBuild = "FAIL one: broke\n\nSECS=2\nRC=2\nEND\nerror: lane guard.1: bash -c x exited with 2, expected 0\nboom\n\nSECS=4\nRC=139\nEND\nerror: lane guard.2: bash -c y exited with 139, expected 0\nBuild Summary: 1/3 steps succeeded; 2 failed\n";
put(`${root}/redBuild.out`, redBuild);
function redBuildReading(lane: string): string {
	const bySh = shFunctions(["failed_lane_logs", "graph_lane_log"], `d=${root}/redBuild.${lane}; rm -rf $d; mkdir $d; failed_lane_logs "$(cat ${root}/redBuild.out)" $d; if ls $d/${lane}.*.log >/dev/null 2>&1; then graph_lane_log $d ${lane}; echo "rc $?"; else echo none; fi`).join("|");
	const made = failedBuildLog(lane, redBuild, []);
	const byMs = made == null ? "none|" : `${made.text}rc ${made.rc}\n`.split("\n").join("|");
	return bySh == byMs ? "the same" : `gate.sh: ${bySh} - gate.ms: ${byMs}`;
}
record("a failed build's red lane logs are read from its output as tools/gate.sh reads them",
	"the same|the same", ["guard", "lsp"].map((lane: string): string => redBuildReading(lane)).join("|"));
const redBuilt = failedBuildLog("guard", redBuild, []);
const redLogs = new Map<string, string>();
redLogs.set("guard.1.log", "FAIL one: broke\n\nSECS=2\nRC=2\nEND\n");
redLogs.set("guard.2.log", "boom\n\nSECS=4\nRC=139\nEND\n");
const redDirectory = laneLog("guard", ["guard.1.log", "guard.2.log"], (name: string): string | null => redLogs.get(name) ?? null);
record("a red lane's log read from a failed build gives the verdict the lanes directory gives",
	`${redDirectory.text}|${redDirectory.rc}|139`,
	redBuilt == null ? "no verdict" : `${redBuilt.text}|${redBuilt.rc}|${redBuilt.rc}`);

const summaryOf = "error: lane guard.1: x\nBuild Summary: 2/5 steps succeeded; 1 failed\nlanes dependency failure\n|  +- lane guard.0 success 5ms\n|  +- lane guard.1 failure 3ms\n+- lane guard.2 reused 1ms\n+- lane guard.3 success 2ms\n";
put(`${root}/summary.out`, summaryOf);
record("the nodes a build's summary shows passed are read as tools/gate.sh reads them",
	"guard.0,guard.2,guard.3|guard.0,guard.3|guard.0,guard.2,guard.3|guard.0,guard.3",
	`${laneNodesIn(summaryOf, ["success", "reused"]).join(",")}|${laneNodesIn(summaryOf, ["success"]).join(",")}|${shFunctions(["lane_nodes_in"], `lane_nodes_in "$(cat ${root}/summary.out)" success reused; lane_nodes_in "$(cat ${root}/summary.out)" success`).filter((l: string): boolean => l != "").join("|")}`);
const greenBeside = failedBuildLog("guard", redBuild, [{ name: "guard.0", text: "ok a\n\nSECS=1\nRC=0\nEND\n" }, { name: "guard.3", text: "ok d\n\nSECS=1\nRC=0\nEND\n" }]);
record("a failed build's red logs are read beside the logs of its green nodes, in shard order",
	"ok a\n\nFAIL one: broke\n\nboom\n\nFAIL guard shard 2/4: exit 139 with no named failure\nok d\n\n|139",
	greenBeside == null ? "no verdict" : `${greenBeside.text}|${greenBeside.rc}`);

const brokenBuild = ["\x1b[31merror\x1b[0m: Undefined variable 'x'", "  \x1b[36m-->\x1b[0m src/a.ms:3:7", "   |", "error: lane fmt.runner: msc build exited with 1, expected 0"]
	.concat(["noise 1", "noise 2", "noise 3", "noise 4", "noise 5", "error: in the tail", "  --> src/b.ms:1:1", ""]).join("\n");
put(`${root}/brokenBuild.out`, brokenBuild);
let manyErrors = "";
for (let n = 0; n < 23; n++) manyErrors += `error: e${n}\n`;
manyErrors += "last\n";
put(`${root}/manyErrors.out`, manyErrors);
put(`${root}/quietBuild.out`, "quiet\nend\n");
record("a failed build shows its error lines and their places above the lines it keeps, as tools/gate.sh shows them",
	"---- error lines above the last 4 lines|error: Undefined variable 'x'|  --> src/a.ms:3:7|error: lane fmt.runner: msc build exited with 1, expected 0|noise 4|noise 5|error: in the tail|  --> src/b.ms:1:1|#end|#---- 3 more error line(s) not shown|last|#the same",
	`${failureTail(brokenBuild, 4).split("\n").join("|")}#${failureTail("quiet\nend\n", 1).split("\n").join("|")}#${failureTail(manyErrors, 1).split("\n").slice(21).join("|")}#${
		shFunctions(["failure_tail"], `failure_tail 4 <${root}/brokenBuild.out; failure_tail 1 <${root}/quietBuild.out; failure_tail 1 <${root}/manyErrors.out`).join("\n") == `${failureTail(brokenBuild, 4)}${failureTail("quiet\nend\n", 1)}${failureTail(manyErrors, 1)}` ? "the same" : "gate.sh differs"}`);

const limits = [["12", "", "8", "010", "30"], ["12"], ["3", "4"], ["12", "4", "0"], ["12", "many"], ["12", "-2"]];
const limitsBySh = shFunctions(["die", "say", "cap_jobs"], limits.map((l: string[]): string => `(cap_jobs ${l.map((a: string): string => `'${a}'`).join(" ")}) 2>&1; echo "rc $?"`).join("; "));
const limitsByMs: string[] = [];
for (const l of limits) {
	const least = capJobs(l[0].parseFloat(), l.slice(1));
	limitsByMs.push(least.ok ? `${least.value}` : `gate: ${least.error}`);
	limitsByMs.push(`rc ${least.ok ? 0 : 2}`);
}
record("the worker limits of a gate hold, and are refused, as tools/gate.sh holds and refuses them",
	"12 rows|the same rows", `${limitsBySh.length - 1} rows|${firstDifference(limitsBySh, limitsByMs.concat([""]))}`);

const shares: number[][] = [[32, 1, 5], [32, 3, 5], [4, 3, 5], [16, 2, 5], [10, 1, 3], [1, 1, 5]];
const sharesBySh = shFunctions(["share_of_cores"], shares.map((s: number[]): string => `cores() { echo ${s[0]}; }; live_gates() { echo ${s[1]}; }; share_of_cores ${s[2]}`).join("; "));
record("a gate takes the share of the host's cores tools/gate.sh takes",
	"6 rows|the same rows", `${sharesBySh.length - 1} rows|${firstDifference(sharesBySh, shares.map((s: number[]): string => `${shareOfCores(s[0], s[1], s[2])}`).concat([""]))}`);

const readings = [
	["cpu  100 0 100 700 100 0 0 0 0 0", "cpu  150 0 150 1050 150 0 0 0 0 0", "32"],
	["cpu  9812345 1200 2412345 90123456 41234 0 51234 0 0 0", "cpu  9812501 1200 2412390 90124999 41240 0 51236 0 0 0", "32"],
	["cpu 5 0 5 0 0 0 0", "cpu 55 0 55 0 0 0 0", "8"],
	["cpu  1 0 1 10 0 0 0 0", "cpu  2 0 2 409 0 0 0 0", "6"],
	["cpu 100 0 100 700", "cpu 150 0 150 1050", "4"],
];
for (let i = 0; i < readings.length; i++) {
	put(`${root}/stat/${i}.1`, `${readings[i][0]}\nrest\n`);
	put(`${root}/stat/${i}.2`, `${readings[i][1]}\nrest\n`);
}
const freeBySh = inCheckout("bash", ["-c", `set -uo pipefail; source <(sed -n '/^idle_pct() {/,/^}/p;/^free_cores() {.*}$/p' tools/gate.sh | sed 's|-r /proc/stat|-d /|'); sleep() { :; }; ` + readings.map((r: string[], i: number): string =>
	`n=0; head() { n=$((n + 1)); command head -1 ${root}/stat/${i}.$n; }; cores() { echo ${r[2]}; }; free_cores`).join("; ")]);
record("the free cores of a host are read from two readings of its processor times as tools/gate.sh reads them",
	"5 rows|the same rows", `${freeBySh.length - 1} rows|${firstDifference(freeBySh, readings.map((r: string[]): string => freeCores(idleBetween(r[0], r[1]), r[2].parseFloat())).concat([""]))}`);

interface RamRow {
	available: number;
	node: string;
	peaks: string[];
	tickets: string[];
	held: number;
	windows: boolean;
}
const memory = (available: number, windows: boolean): string => windows
	? `MemTotal:       100000000 kB\nMemFree:        ${available} kB\nSwapTotal: 0 kB\n`
	: `MemTotal:       100000000 kB\nMemFree:         1000 kB\nMemAvailable:   ${available} kB\nSwapTotal: 0 kB\n`;
const rams: RamRow[] = [
	{ available: 21000000, node: "tests.a", peaks: [], tickets: [], held: 0, windows: false },
	{ available: 21000000, node: "tests.a", peaks: ["tests.a 7000000"], tickets: [`7000000 ${pid}`], held: 0, windows: false },
	{ available: 21000000, node: "tests.a", peaks: ["tests.a 7000000"], tickets: [`7000000 ${pid}`], held: 6000000, windows: false },
	{ available: 21000000, node: "tests.b", peaks: ["tests.a 7000000", "tests.c 12000000"], tickets: [], held: 0, windows: false },
	{ available: 21000000, node: "tests.a", peaks: ["tests.a 7000000"], tickets: ["7000000 999999999"], held: 0, windows: false },
	{ available: 13584000, node: "suite", peaks: [], tickets: [], held: 0, windows: false },
	{ available: 13583999, node: "suite", peaks: [], tickets: [], held: 0, windows: false },
	{ available: 21000000, node: "tests.a", peaks: [], tickets: [], held: 0, windows: true },
	{ available: 13583999, node: "suite", peaks: [], tickets: [], held: 0, windows: true },
];
for (const side of ["sh", "ms"]) for (let i = 0; i < rams.length; i++) {
	ensureDir(`${root}/ram/${side}/${i}`);
	for (const peak of rams[i].peaks) put(`${root}/ram/${side}/${i}/peak.${peak.split(" ")[0]}`, `${peak.split(" ")[1]}\n`);
	for (let t = 0; t < rams[i].tickets.length; t++) put(`${root}/ram/${side}/${i}/run.${t}`, `${rams[i].tickets[t]}\n`);
	put(`${root}/mem/${i}`, memory(rams[i].available, rams[i].windows));
}
const roomBySh = shFunctions(["TEST_JOB_KB", "test_peak_kb", "live_test_tickets", "test_ram_room"], rams.map((r: RamRow, i: number): string =>
	`TEST_RAM=${root}/ram/sh/${i} MEMINFO=${root}/mem/${i}; test_rss_kb() { echo ${r.held}; }; test_ram_room ${r.node}; echo "rc $?"`).join("; "));
const roomByMs = rams.map((r: RamRow, i: number): string => {
	const ram = `${root}/ram/ms/${i}`;
	const owed = owedKb(liveTickets(ram).map((t: Ticket): number => t.kb), r.held);
	return `rc ${ramRoom(memory(r.available, r.windows), testPeakKb(ram, r.node), owed) ? 0 : 1}`;
});
record("a test starts while the RAM holds its peak beside what running tests owe, by the reckoning of tools/gate.sh",
	"9 rows|the same rows", `${roomBySh.length - 1} rows|${firstDifference(roomBySh, roomByMs.concat([""]))}`);
record("a ticket of a gone gate goes, as tools/gate.sh drops it",
	"gone|gone", `${exists(`${root}/ram/sh/4/run.0`) ? "kept" : "gone"}|${exists(`${root}/ram/ms/4/run.0`) ? "kept" : "gone"}`);

const summaries = ["+- lane tests.handoff success 9m MaxRSS:6G\n+- msc reused 1s MaxRSS:150M", "MaxRSS:900K MaxRSS:3B", "failure"];
const peaksBySh = shFunctions(["record_test_peak"], summaries.map((text: string, i: number): string =>
	`TEST_RAM=${root}/peaks; record_test_peak n${i} '${text.split("\n").join("'$'\\n''")}'; cat ${root}/peaks/peak.n${i} 2>/dev/null || echo none`).join("; "));
record("a test's peak is read from its build summary as tools/gate.sh reads it",
	"3 rows|the same rows", `${peaksBySh.length - 1} rows|${firstDifference(peaksBySh, summaries.map((text: string): string => peakKbOf(text) == 0 ? "none" : `${peakKbOf(text)}`).concat([""]))}`);

const resumed = `${root}/resume`;
put(`${resumed}/builder`, "builder\n");
put(`${resumed}/known`, "{}\n");
put(`${resumed}/cand`, "cand\n");
const exported = ["MSCORPUS_FILTER=leak", "GUARD_X=1", "HCR_SHARD=2", "MSCORPUS_BUILD_JOBS=3"];
const resumeBySh = shFunctions(["say", "digest", "file_digest", "resume_key", "resume_open", "resume_kept", "resume_green", "resume_busy", "skip_lane"], [
	`git() { case "$1" in status) ;; rev-parse) if [ "$2" = HEAD ]; then echo headsha; else echo basesha; fi ;; esac; }`,
	`record=0 base=main lanes="build suite" release=0 lanes_arg="" select=1 raiser_on=0 reuse=0 OUT=${resumed} CAND=${resumed}/cand BUILDER=${resumed}/builder KNOWN=${resumed}/known KNOWN_LOCAL=${resumed}/absent`,
	`export ${exported.join(" ")}`,
	`resume_key; resume_open; echo "kept [$KEPT]"; resume_green build; resume_green suite; resume_busy; cat ${resumed}/resume`,
	`resume_open >/dev/null; echo "kept [$KEPT]"`,
	`printf 'x\\nEND\\n' >${resumed}/build.log; printf 'x\\n' >${resumed}/suite.log; for l in build suite corpus; do skip_lane $l; echo "skip $l $?"; done`,
	`resume_green build; resume_busy; printf 'other\\n' >${resumed}/cand; resume_open; echo "kept [$KEPT]"`,
	`lanes="build"; resume_key`,
].join("; "));
function resumeByMs(): string[] {
	const names = exported.map((entry: string): string => entry.substring(0, entry.indexOf("=")));
	const environment = exported.slice();
	for (const pair of envPairs()) if (!names.includes(pair[0])) environment.push(`${pair[0]}=${pair[1]}`);
	const facts: ResumeFacts = { head: "headsha", base: "basesha", lanes: ["build", "suite"], release: false, lanesAsked: "", narrowed: true, raiser: false,
		builder: digestOf("builder\n"), known: digestOf("{}\n"), hostKnown: "none", environment };
	const key = resumeKey(facts);
	const out = [key];
	let kept = keptFrom(null, key, digestOf("cand\n"));
	let held = opened(key);
	out.push(`kept [${kept.join(" ")}]`);
	held += green("build") + green("suite") + busy(digestOf("cand\n"));
	for (const line of held.trim().split("\n")) out.push(line);
	kept = keptFrom(held, key, digestOf("cand\n"));
	held = opened(key);
	out.push(`kept [${kept.join(" ")}]`);
	const logs = new Map<string, string>();
	logs.set("build", "x\nEND\n");
	logs.set("suite", "x\n");
	for (const lane of ["build", "suite", "corpus"]) out.push(`skip ${lane} ${kept.includes(lane) && logEnded(logs.get(lane) ?? null) ? 0 : 1}`);
	held += green("build") + busy(digestOf("cand\n"));
	out.push(`kept [${keptFrom(held, key, digestOf("other\n")).join(" ")}]`);
	facts.lanes = ["build"];
	out.push(resumeKey(facts));
	return out;
}
record("the record of a gate stopped by a busy host is keyed, kept and dropped as tools/gate.sh does",
	"13 rows|the same rows|kept [build suite]",
	`${resumeBySh.length - 1} rows|${firstDifference(resumeBySh, resumeByMs().concat([""]))}|${resumeBySh.length > 7 ? resumeBySh[7] : ""}`);

const scoped = `${root}/scoped`;
const knownRows = ["a [c]", "a [raiser]", "b [c]", "b [js] late", "weird]x[raiser] y", "src/test/c/x.ms > t", "src/test/c/index.ms > i", "src/test/js/index.ms > u", "src/test/helpers.ms > v", "src/test/helpers.msx > w"];
put(`${scoped}/rows`, knownRows.join("\n") + "\n");
put(`${scoped}/kept/tier/keep`, "src/test/c/index.ms\nsrc/test/helpers.ms\n");
const scopes = [["corpus", "", "0", "none"], ["corpus", "a", "1", "none"], ["san", "b,a", "0", "none"], ["tests", "", "0", "kept"], ["tests", "", "0", "none"], ["suite", "", "0", "kept"]];
const scopedBySh = shFunctions(["scope_known"], scopes.map((c: string[]): string => `only_csv='${c[1]}' raiser_on=${c[2]} OUT=${scoped}/${c[3]}; echo "${c[0]}:"; scope_known ${c[0]} <${scoped}/rows`).join("; "));
const scopedByMs: string[] = [];
for (const c of scopes) {
	scopedByMs.push(`${c[0]}:`);
	const kept = scopeKnown(c[0], knownRows, { only: c[1] == "" ? [] : c[1].split(","), tiers: c[3] == "kept" ? ["src/test/c/index.ms", "src/test/helpers.ms"] : null, raiser: c[2] == "1" });
	for (const row of kept) scopedByMs.push(row);
}
record("known rows are held to what a lane ran as tools/gate.sh holds them",
	"more than 20 rows|the same rows", `${scopedBySh.length > 20 ? "more than 20" : `${scopedBySh.length}`} rows|${firstDifference(scopedBySh, scopedByMs.concat([""]))}`);

const tierEdges = ["src/compiler/cc.ms", "src/compiler/ccx.ms", "src/compiler/deep/cc.ms", "src/raiser/a.ms", "src/codegen/raiser/a.ms", "src/codegen/raiserx/a.ms", "src/transform/raiserLowering.ms", "src/transform/raiserLowering.msx",
	"src/test/corpus/", "src/test/corpus/run.ms", "src/test/corpus/programs/p/main.ms", "std/a.ms", "stdx/a.ms", "vendor/x/y.c", "runtime/a.h", "src/test/c/a.ms", "src/tests/a.ms", "src/a.ms", "srcs/a.ms", "tools/src/a.ms"];
const everyPath = readFile(`${root}/paths`);
const tierPaths = (everyPath.ok ? everyPath.value : "").split("\n").filter((path: string): boolean => path != "").concat(tierEdges);
put(`${root}/tier.paths`, tierPaths.join("\n") + "\n");
const blindBySh = shFunctions(["SELECT_BLIND", "compiler_changed"],
	`grep -E "$SELECT_BLIND" <${root}/tier.paths | sed 's/^/blind /'; while read -r p; do printf '%s\\n' "$p" | compiler_changed && echo "compiler $p"; done <<'PATHS'\n${tierEdges.join("\n")}\nPATHS\ntrue`);
const blindByMs = tierPaths.filter(blindToTiers).map((path: string): string => `blind ${path}`).concat(tierEdges.filter(compilerPath).map((path: string): string => `compiler ${path}`));
record("the paths that stop tier selection are those tools/gate.sh stops on",
	"more than 500 rows|the same rows", `${blindBySh.length > 500 ? "more than 500" : `${blindBySh.length}`} rows|${firstDifference(blindBySh, blindByMs.concat([""]))}`);

put(`${root}/tier/deps`, `${root}/top/src/a.ms\n${root}/top/std/b.ms\n`);
const touches = [["src/a.ms"], ["x", "std/b.ms"], ["src/a.msx"], ["a.ms"], [""]];
const touchedBySh = shFunctions(["tier_touched"], touches.map((t: string[]): string => `printf '%s\\n' ${t.map((path: string): string => `'${path}'`).join(" ")} | tier_touched ${root}/tier/deps ${root}/top && echo yes || echo no`).join("; "));
record("a tier is kept when it compiles a changed path, as tools/gate.sh keeps it",
	"5 rows|the same rows", `${touchedBySh.length - 1} rows|${firstDifference(touchedBySh, touches.map((t: string[]): string => tierCompiles(`${root}/top/src/a.ms\n${root}/top/std/b.ms\n`, `${root}/top`, t) ? "yes" : "no").concat([""]))}`);

const ME = "5000";
const LIVE = ["1001", "1002", ME];
const shQueue = "kill() { case \"$2\" in 1001|1002|$$) return 0 ;; *) return 1 ;; esac; }; die() { echo \"die: $*\"; exit 2; }; ";
function named(name: string): string {
	return name == ME ? "SELF" : name;
}
function shFixture(dir: string, entries: string[][]): string {
	return [`mkdir -p ${dir}`].concat(entries.map((e: string[]): string => {
		const at = `${dir}/${e[0].split(ME).join("$$")}`;
		return e[1] == "<dir>" ? `mkdir -p ${at}` : `printf '%b' '${e[1].split("\n").join("\\n")}' >${at}`;
	})).join("; ");
}
function shLeft(dir: string): string {
	return "echo \"left $(cd " + dir + " && find . -mindepth 1 | sed \"s/$$/SELF/\" | LC_ALL=C sort | tr '\\n' ' ')\"";
}
function leftIn(dir: string): string {
	const top = readDirNames(dir);
	const seen: string[] = [];
	for (const name of top.ok ? top.value : []) {
		seen.push(`./${named(name)}`);
		if (!isDir(`${dir}/${name}`)) continue;
		const inner = readDirNames(`${dir}/${name}`);
		for (const child of inner.ok ? inner.value : []) seen.push(`./${named(name)}/${named(child)}`);
	}
	return `left ${seen.sort().map((name: string): string => `${name} `).join("")}`;
}
function sameQueueRows(sh: string[], ms: string[], shDir: string, msDir: string): string {
	const plain = (rows: string[], dir: string): string[] => rows.map((row: string): string => row.split(dir).join("<q>"));
	return firstDifference(plain(sh, shDir), plain(ms, msDir).concat([""]));
}

const queueCases: string[][][] = [
	[],
	[["1001", "1 hold alpha\n"], [ME, "2 wait me\n"]],
	[["1001", "1 wait alpha\n"], ["1002", "2 wait beta\n"], [ME, "3 wait me\n"]],
	[["2001", "1 hold gone\n"], [ME, "2 wait me\n"]],
	[["1001", ""], [ME, "1 wait me\n"]],
	[["1001", "junk\n"]],
	[["2001", "1 wait gone\n"], ["notapid", "x\n"]],
	[[".w.2001", "9 wait gone\n"], [".m.2001", "<dir>"], [".w.1001", "1 wait alpha\n"], [".lock", "<dir>"]],
	[["1001", "1 wait alpha\n"], ["1002", "2 wait beta\n"]],
	[["1002", "1 wait beta\n"], ["1001", "1 wait alpha\n"], [ME, "2 wait me\n"]],
	[["1001", "1 hold alpha"]],
	[["1001", "4 hold  the tree  name \n"], [ME, "5 wait me\n"]],
	[["1002", "x wait beta\n"]],
	[["1001", "7 hold alpha\n"], ["1002", "3 hold\n"]],
];
const scanSh = `${root}/queueSh`;
const scanMs = `${root}/queueMs`;
const scannedBySh = shFunctions(["queue_scan"], shQueue + queueCases.map((entries: string[][], i: number): string =>
	"( " + shFixture(`${scanSh}/${i}`, entries) + "; GATES_DIR=" + `${scanSh}/${i}` + "; queue_scan; echo \"$Q_MAX|$Q_HOLDERS|${Q_FIRST/#$$/SELF}|$Q_AHEAD|$Q_BEHIND|${Q_BEHIND_PID/#$$/SELF}\" ); " + shLeft(`${scanSh}/${i}`)).join("; "));
const scannedByMs: string[] = [];
for (let i = 0; i < queueCases.length; i++) {
	const entries = queueCases[i];
	const dir = `${scanMs}/${i}`;
	const scan = scanQueue(dir, entries.map((e: string[]): string => e[0]), ME, (id: string): boolean => LIVE.includes(id), (name: string): string | null => {
		const entry = entries.find((e: string[]): boolean => e[0] == name);
		return entry == null ? null : entry[1];
	});
	scannedByMs.push(scan.refused != "" ? `die: ${scan.refused}` : `${scan.max}|${scan.holders}|${named(scan.first)}|${scan.ahead}|${scan.behind}|${named(scan.behindPid)}`);
	const left = entries.map((e: string[]): string => e[0]).filter((name: string): boolean => !scan.dead.includes(name)).map((name: string): string => `./${named(name)} `);
	scannedByMs.push(`left ${left.sort().join("")}`);
}
record("the registry of waiting and running gates is read as tools/gate.sh reads it: who holds, who is first, who is dead, what is refused",
	"28 rows|the same rows", `${scannedBySh.length - 1} rows|${sameQueueRows(scannedBySh, scannedByMs, scanSh, scanMs)}`);

const lockCases: string[][][] = [
	[],
	[[".lock", "<dir>"], [".lock/2001", "<dir>"]],
	[[".lock", "<dir>"], [".lock/1001", "<dir>"]],
	[[".lock", "<dir>"], [".lock/x", "<dir>"]],
	[[".lock", "<dir>"]],
	[[".lock", "<dir>"], [".lock/2001", "<dir>"], [".lock/1001", "<dir>"]],
	[[".m.5000", "<dir>"], [".m.5000/9", "<dir>"]],
];
const lockSh = `${root}/lockSh`;
const lockMs = `${root}/lockMs`;
const lockedBySh = shFunctions(["queue_lock"], shQueue + lockCases.map((entries: string[][], i: number): string =>
	"( " + shFixture(`${lockSh}/${i}`, entries) + "; GATES_DIR=" + `${lockSh}/${i}` + "; queue_lock; echo \"rc $?\" ); " + shLeft(`${lockSh}/${i}`)).join("; "));
const lockedByMs: string[] = [];
for (let i = 0; i < lockCases.length; i++) {
	const entries = lockCases[i];
	const dir = `${lockMs}/${i}`;
	ensureDir(dir);
	for (const e of entries) ensureDir(`${dir}/${e[0]}`);
	const locked = lockQueue(dir, ME, (id: string): boolean => LIVE.includes(id));
	lockedByMs.push(locked.ok ? `rc ${locked.value ? 0 : 1}` : `die: ${locked.error}`);
	lockedByMs.push(leftIn(dir));
}
record("the queue's lock is taken, left to a live holder and taken over from a dead one as tools/gate.sh does it",
	"14 rows|the same rows", `${lockedBySh.length - 1} rows|${sameQueueRows(lockedBySh, lockedByMs, lockSh, lockMs)}`);

function waits(name: string, entries: string[][], atPause: (dir: string, live: string[]) => string): string {
	const dir = `${root}/wait/${name}`;
	for (const e of entries) {
		if (e[1] == "<dir>") ensureDir(`${dir}/${e[0]}`);
		else put(`${dir}/${e[0]}`, e[1]);
	}
	const live = LIVE.slice();
	const said: string[] = [];
	const seen: string[] = [];
	let clock: number = 0;
	const waited = acquire(dir, ME, "tree", {
		alive: (id: string): boolean => live.includes(id),
		pause: (): void => { clock += 61; seen.push(atPause(dir, live)); },
		seconds: (): number => clock,
		say: (line: string): void => { said.push(line); },
	});
	const row = readFile(`${dir}/${ME}`);
	const held = `${waited.ok ? `waited ${waited.value}` : waited.error.split(dir).join("<q>")}, row '${row.ok ? row.value.trim() : "none"}', ${leftIn(dir).trim()}`;
	release(dir, ME);
	return [held, `said: ${said.join(" / ")}`, `at each pause: ${seen.join(" / ")}`, `after release: ${leftIn(dir).trim()}`].join("|");
}
function ends(id: string): (dir: string, live: string[]) => string {
	return (dir: string, live: string[]): string => {
		const mine = readFile(`${dir}/${ME}`);
		const at = live.indexOf(id);
		if (at >= 0) live.splice(at, 1);
		return `${mine.ok ? mine.value.trim() : "no row"}, lock mine ${isDir(`${dir}/.lock/${ME}`)}`;
	};
}
record("a gate with nobody ahead holds at once, says nothing, and leaves nothing behind",
	"waited 0, row '1 hold tree', left ./.lock ./.lock/SELF ./SELF|said: |at each pause: |after release: left",
	waits("free", [], (dir: string, live: string[]): string => "paused"));
record("a gate waits behind a live holder, says whom it waits for, and takes over once that gate is dead",
	"waited 61, row '2 hold tree', left ./.lock ./.lock/SELF ./SELF|said: gate: queued behind fake (pid 1001), 0 waiting ahead, 0s / gate: left the queue after 61s|at each pause: 2 wait tree, lock mine false|after release: left",
	waits("held", [["1001", "1 hold fake\n"], [".lock/1001", "<dir>"]], ends("1001")));
record("a gate does not pass an older waiter, and goes once that one is gone",
	"waited 61, row '3 hold tree', left ./.lock ./.lock/SELF ./SELF|said: gate: queued behind older (pid 1002), 1 waiting ahead, 0s / gate: left the queue after 61s|at each pause: 3 wait tree, lock mine false|after release: left",
	waits("fifo", [["1002", "2 wait older\n"]], ends("1002")));
record("a gate that cannot read the registry stops with the file's name and leaves no row of its own",
	"gate queue: unparseable registry file <q>/1001, row 'none', left ./1001|said: |at each pause: |after release: left ./1001",
	waits("junk", [["1001", "junk\n"]], (dir: string, live: string[]): string => "paused"));

const inline = execFileCapture(compiler, ["test", "tools/gate/own.ms", "--tests-in-dir"], cwd());
const inlineOut = inline.ok ? inline.value : `${inline.error.output}${inline.error.errorOutput}`;
function hasTests(path: string): boolean {
	const text = readFile(path);
	return text.ok && text.value.split("\n").some((line: string): boolean => line.startsWith('test "'));
}
const listedGate = readDirNames("tools/gate");
const gateModules = (listedGate.ok ? listedGate.value : []).filter((name: string): boolean => name.endsWith(".ms") && hasTests(`tools/gate/${name}`))
	.map((name: string): string => name.substring(0, name.length - 3));
if (gateModules.length == 0) record("tools/gate lists its test modules", "listed", "none listed");
const untested = gateModules.filter((module: string): boolean => !inlineOut.includes(`tools/gate/${module}.ms (`));
record("the tests inside every tools/gate module pass in one build that reaches them all",
	"passed",
	!inline.ok ? inlineOut.trim() : untested.length > 0 ? `not reached: ${untested.join(", ")}` : "passed");

let failures = 0;
console.log(`root ${root}`);
for (const r of results) {
	const pass = r.expected == r.actual;
	if (!pass) failures = failures + 1;
	console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
}
if (failures == 0) removeAll(root);
exit(failures == 0 ? 0 : 1);
