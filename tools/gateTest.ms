import { argv, cwd, execFileCapture, exit, findOnPath, pid, platform } from "std/process";
import { tmpDir } from "std/os";
import { ensureDir, exists, isDir, readDirNames, readFile, removeAll, writeFile } from "std/fs";
import { resolve } from "std/fs/path";
import { blindToTiers, compilerPath, CORE_TIERS, fmtRoots, fullTier, joinedJobs, joinedTiers, laneLog, memberFilter, optionalTiers, scopeTiers, TestJob, testJobs, tierCompiles, toolsNodes } from "./gate/lanes";
import { capJobs, freeCores, idleBetween, owedKb, peakKbOf, ramRoom, shareOfCores } from "./gate/host";
import { failedBuildLog, failureTail, laneJobLimitSecs, laneNodesIn, laneNodesOutside, liveTickets, rootBuilder, testPeakKb, Ticket } from "./gate/drive";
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
if (params.length != 3) {
	console.log("usage: tools/gateTest.ms <compiler> <built tools/gate.ms> <built tools/gate/fakeRerunBuilder.ms>; the graph hands all three to the node `tools/gateTest.ms: run`");
	exit(2);
}
const compiler = resolve(params[0], cwd());
const tool = resolve(params[1], cwd());
const fakeBuilderBin = resolve(params[2], cwd());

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

const FAKE_GRAPH_BUILDER = `#!/bin/bash
calls="$(cd "$(dirname "$0")" && pwd)/calls"
[ "$1" = "--help" ] && exit 0
lanes=""
for a in "$@"; do case "$a" in -Dlanes=*) lanes="\${a#-Dlanes=}";; esac; done
echo "start $lanes" >>"$calls"
dir="$PWD/out/fake/$lanes"
mkdir -p "$dir"
if [ "$lanes" = candidate ]; then cp "$0" "$dir/candidate"; else sleep 1; for lane in \${lanes//,/ }; do printf 'ran %s\\n\\nSECS=1\\nRC=0\\nEND\\n' "$lane" >"$dir/$lane.log"; done; fi
echo "end $lanes" >>"$calls"
echo "Built lanes → $dir"
`;
if (platform != "windows") {
	const driven = `${root}/driven`;
	put(`${driven}/msc`, FAKE_GRAPH_BUILDER);
	const ran = execFileCapture(shell, ["-c", `chmod +x msc && git init -q -b main . && ${commit} --allow-empty -m base && HOME=${root}/home GATE_QUEUE=0 GATE_PAR=2 GATE_TRIAGE=0 GATE_WAIT_MAX=-1 ${tool} run --lanes=build,fmt`], driven);
	const said = ran.ok ? ran.value : `${ran.error.output}${ran.error.errorOutput}exit ${ran.error.exitCode}`;
	const calls = readFile(`${driven}/calls`);
	const order = (calls.ok ? calls.value : "").trim().split("\n");
	const seen: string[] = [];
	if (order.length == 4 && order[0] == "start candidate" && order[1] == "end candidate") seen.push("the candidate is built first");
	else seen.push(`order ${order.join(", ")}`);
	if (order.length == 4 && order[2] == "start build,fmt") seen.push("build and fmt run in one build");
	if (exists(`${driven}/out/gate/msc`)) seen.push("the candidate is the gate's subject");
	seen.push(said.includes("gate: GREEN (") ? "GREEN" : said.trim());
	record("a gate builds the candidate first, then runs the build lane's fixed point in one build with the lanes that test it",
		"the candidate is built first|build and fmt run in one build|the candidate is the gate's subject|GREEN", seen.join("|"));
}

const FAKE_SPLIT_BUILDER = `#!/bin/bash
lanes=""
for a in "$@"; do case "$a" in -Dlanes=*) lanes="\${a#-Dlanes=}";; esac; done
dir="$PWD/out/fake/$lanes"
mkdir -p "$dir"
if [ "$lanes" = candidate ]; then cp "$0" "$dir/candidate"; echo "Built lanes → $dir"; exit 0; fi
if [ "$lanes" = build,cache,fmt ]; then
	printf 'FAIL cache: broke\\n\\nSECS=1\\nRC=3\\nEND\\n'
	echo "error: lane cache: cache exited with 3"
	printf '+- lane build success\\n+- lane fmt success\\n+- lane cache failure\\n'
	exit 1
fi
case ",$lanes," in *,fmt,*) echo "error: the fmt node fails when it is built again"; exit 1;; esac
for lane in \${lanes//,/ }; do printf 'ran %s\\n\\nSECS=1\\nRC=0\\nEND\\n' "$lane" >"$dir/$lane.log"; done
echo "Built lanes → $dir"
`;
if (platform != "windows") {
	const split = `${root}/split`;
	put(`${split}/msc`, FAKE_SPLIT_BUILDER);
	const ran = execFileCapture(shell, ["-c", `chmod +x msc && git init -q -b main . && ${commit} --allow-empty -m base && HOME=${root}/home GATE_QUEUE=0 GATE_PAR=2 GATE_TRIAGE=0 GATE_WAIT_MAX=-1 ${tool} run --lanes=build,fmt,cache`], split);
	const said = ran.ok ? ran.value : `${ran.error.output}${ran.error.errorOutput}exit ${ran.error.exitCode}`;
	const lines = said.split("\n").filter((line: string): boolean => line.startsWith("gate: build ") || line.startsWith("gate: fmt ") || line.startsWith("gate: cache "));
	const red = (lane: string): string => lines.find((line: string): boolean => line.startsWith(`gate: ${lane} `) && line.includes(" red · "))?.includes(" · 0 red") ? `${lane} green` : `${lane} red`;
	record("a red lane and a lane whose green nodes fail to build again leave the other lanes' results intact",
		"build green|fmt red|cache red", [red("build"), red("fmt"), red("cache")].join("|"));
}

const FAKE_SAME_ENVIRONMENT_BUILDER = `#!/bin/bash
lanes=""
for a in "$@"; do case "$a" in -Dlanes=*) lanes="\${a#-Dlanes=}";; esac; done
dir="$PWD/out/fake/$lanes"
mkdir -p "$dir"
if [ "$lanes" = candidate ]; then cp "$0" "$dir/candidate"; echo "Built lanes → $dir"; exit 0; fi
if [ -z "$MSCORPUS_BUILD_JOBS" ]; then echo "error: lane $lanes: built in another environment than the first build, so every node runs again"; exit 1; fi
if [ "$lanes" = build,cache,fmt ]; then
	printf 'FAIL cache: broke\\n\\nSECS=1\\nRC=3\\nEND\\n'
	echo "error: lane cache: cache exited with 3"
	printf '+- lane build success\\n+- lane fmt.runner success\\n+- lane fmt success\\n|  +- lane fmt.runner (shown above)\\n+- lane cache failure\\n'
	exit 1
fi
for lane in \${lanes//,/ }; do printf 'ran %s\\n\\nSECS=1\\nRC=0\\nEND\\n' "$lane" >"$dir/$lane.log"; done
echo "Built lanes → $dir"
`;
if (platform != "windows") {
	const same = `${root}/same`;
	put(`${same}/msc`, FAKE_SAME_ENVIRONMENT_BUILDER);
	const ran = execFileCapture(shell, ["-c", `chmod +x msc && git init -q -b main . && ${commit} --allow-empty -m base && unset MSCORPUS_BUILD_JOBS && HOME=${root}/home GATE_QUEUE=0 GATE_PAR=2 GATE_TRIAGE=0 GATE_WAIT_MAX=-1 ${tool} run --lanes=build,fmt,cache`], same);
	const said = ran.ok ? ran.value : `${ran.error.output}${ran.error.errorOutput}exit ${ran.error.exitCode}`;
	const lines = said.split("\n").filter((line: string): boolean => line.startsWith("gate: build ") || line.startsWith("gate: fmt ") || line.startsWith("gate: cache "));
	const red = (lane: string): string => lines.find((line: string): boolean => line.startsWith(`gate: ${lane} `) && line.includes(" red · "))?.includes(" · 0 red") ? `${lane} green` : `${lane} red`;
	record("a lane beside a red one is green when its nodes passed, though the summary draws one twice, and its second build runs in the first build's environment",
		"build green|fmt green|cache red", [red("build"), red("fmt"), red("cache")].join("|"));
}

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
put(`${root}/paths`, imagined.join("\n"));
record("paths at the edges of each rule reach their lanes",
	"build\tx.rms|suite\tx.rms|build\tdeep/in/a/tree.rms|suite\tdeep/in/a/tree.rms|build\tvendor/x/y.c|suite\tvendor/x/y.c|tests\tvendor/x/y.c|corpus\tvendor/x/y.c|wasmmix\tvendor/x/y.c|boundary\tvendor/x/y.c|build\tsrc/test/c/solanaLayout.ms|suite\tsrc/test/c/solanaLayout.ms|tests\tsrc/test/c/solanaLayout.ms|solana\tsrc/test/c/solanaLayout.ms|fmt\tsrc/test/c/solanaLayout.ms|build\tsrc/test/c/solanaKit/a.ms|suite\tsrc/test/c/solanaKit/a.ms|tests\tsrc/test/c/solanaKit/a.ms|solana\tsrc/test/c/solanaKit/a.ms|fmt\tsrc/test/c/solanaKit/a.ms|build\tsrc/transform/native/hcrPatch.ms|suite\tsrc/transform/native/hcrPatch.ms|hcr\tsrc/transform/native/hcrPatch.ms|tests\tsrc/transform/native/hcrPatch.ms|corpus\tsrc/transform/native/hcrPatch.ms|wasmmix\tsrc/transform/native/hcrPatch.ms|fmt\tsrc/transform/native/hcrPatch.ms|build\tsrc/transform/native/hcrKit/a.ms|suite\tsrc/transform/native/hcrKit/a.ms|hcr\tsrc/transform/native/hcrKit/a.ms|tests\tsrc/transform/native/hcrKit/a.ms|corpus\tsrc/transform/native/hcrKit/a.ms|wasmmix\tsrc/transform/native/hcrKit/a.ms|fmt\tsrc/transform/native/hcrKit/a.ms|build\truntime/drc.c|suite\truntime/drc.c|hcr\truntime/drc.c|tests\truntime/drc.c|corpus\truntime/drc.c|wasmmix\truntime/drc.c|san\truntime/drc.c|guard\truntime/drc.c|boundary\truntime/drc.c|build\truntime/drc.d/a.h|suite\truntime/drc.d/a.h|hcr\truntime/drc.d/a.h|tests\truntime/drc.d/a.h|corpus\truntime/drc.d/a.h|wasmmix\truntime/drc.d/a.h|san\truntime/drc.d/a.h|guard\truntime/drc.d/a.h|boundary\truntime/drc.d/a.h|build\truntime/arena.hpp|suite\truntime/arena.hpp|hcr\truntime/arena.hpp|tests\truntime/arena.hpp|corpus\truntime/arena.hpp|wasmmix\truntime/arena.hpp|san\truntime/arena.hpp|guard\truntime/arena.hpp|boundary\truntime/arena.hpp|build\truntime/manual.h|suite\truntime/manual.h|hcr\truntime/manual.h|tests\truntime/manual.h|corpus\truntime/manual.h|wasmmix\truntime/manual.h|solana\truntime/manual.h|san\truntime/manual.h|guard\truntime/manual.h|boundary\truntime/manual.h|build\truntime/manual.hx/a|suite\truntime/manual.hx/a|hcr\truntime/manual.hx/a|tests\truntime/manual.hx/a|corpus\truntime/manual.hx/a|wasmmix\truntime/manual.hx/a|san\truntime/manual.hx/a|guard\truntime/manual.hx/a|boundary\truntime/manual.hx/a|build\truntime/manualMm.hx/a|suite\truntime/manualMm.hx/a|hcr\truntime/manualMm.hx/a|tests\truntime/manualMm.hx/a|corpus\truntime/manualMm.hx/a|wasmmix\truntime/manualMm.hx/a|san\truntime/manualMm.hx/a|guard\truntime/manualMm.hx/a|boundary\truntime/manualMm.hx/a|build\truntime/mm.hx/a|suite\truntime/mm.hx/a|hcr\truntime/mm.hx/a|tests\truntime/mm.hx/a|corpus\truntime/mm.hx/a|wasmmix\truntime/mm.hx/a|san\truntime/mm.hx/a|guard\truntime/mm.hx/a|boundary\truntime/mm.hx/a|build\truntime/types.hx/a|suite\truntime/types.hx/a|hcr\truntime/types.hx/a|tests\truntime/types.hx/a|corpus\truntime/types.hx/a|wasmmix\truntime/types.hx/a|san\truntime/types.hx/a|guard\truntime/types.hx/a|boundary\truntime/types.hx/a|build\truntime/core/system.hx/a|suite\truntime/core/system.hx/a|hcr\truntime/core/system.hx/a|tests\truntime/core/system.hx/a|corpus\truntime/core/system.hx/a|wasmmix\truntime/core/system.hx/a|san\truntime/core/system.hx/a|guard\truntime/core/system.hx/a|boundary\truntime/core/system.hx/a|build\truntime/core/systemic.h|suite\truntime/core/systemic.h|hcr\truntime/core/systemic.h|tests\truntime/core/systemic.h|corpus\truntime/core/systemic.h|wasmmix\truntime/core/systemic.h|boundary\truntime/core/systemic.h|build\truntime/process.h|suite\truntime/process.h|hcr\truntime/process.h|lsp\truntime/process.h|tests\truntime/process.h|corpus\truntime/process.h|wasmmix\truntime/process.h|boundary\truntime/process.h|build\truntime/processEnv.h|suite\truntime/processEnv.h|hcr\truntime/processEnv.h|tests\truntime/processEnv.h|corpus\truntime/processEnv.h|wasmmix\truntime/processEnv.h|boundary\truntime/processEnv.h|build\tsrc/compiler/meta/hostTable.ms|suite\tsrc/compiler/meta/hostTable.ms|tests\tsrc/compiler/meta/hostTable.ms|corpus\tsrc/compiler/meta/hostTable.ms|wasmmix\tsrc/compiler/meta/hostTable.ms|solana\tsrc/compiler/meta/hostTable.ms|guard\tsrc/compiler/meta/hostTable.ms|fmt\tsrc/compiler/meta/hostTable.ms|boundary\tsrc/compiler/meta/hostTable.ms|build\tsrc/compiler/deep/a.ms|suite\tsrc/compiler/deep/a.ms|fmt\tsrc/compiler/deep/a.ms|build\tsrc/compiler/a.txt|suite\tsrc/compiler/a.txt|build\tstd/serialize/json/a.ms|suite\tstd/serialize/json/a.ms|hcr\tstd/serialize/json/a.ms|tests\tstd/serialize/json/a.ms|corpus\tstd/serialize/json/a.ms|wasmmix\tstd/serialize/json/a.ms|solana\tstd/serialize/json/a.ms|fmt\tstd/serialize/json/a.ms|build\texamples/hcrProbe/a.ms|suite\texamples/hcrProbe/a.ms|hcr\texamples/hcrProbe/a.ms|tools\ttools/a/b/c.ms|build\ttools/a/b/c.ms|tools\ttools/a.msx|build\tsrc/test/corpus/run.ms|suite\tsrc/test/corpus/run.ms|corpus\tsrc/test/corpus/run.ms|san\tsrc/test/corpus/run.ms|fmt\tsrc/test/corpus/run.ms|build\tsrc/test/corpus/programs/p/main.ms|suite\tsrc/test/corpus/programs/p/main.ms|corpus\tsrc/test/corpus/programs/p/main.ms|san\tsrc/test/corpus/programs/p/main.ms|fmt\tsrc/test/corpus/programs/p/main.ms|build\tsrc/index.ms|suite\tsrc/index.ms|tests\tsrc/index.ms|corpus\tsrc/index.ms|wasmmix\tsrc/index.ms|fmt\tsrc/index.ms|boundary\tsrc/index.ms|build\tsrc/indexer.ms|suite\tsrc/indexer.ms|fmt\tsrc/indexer.ms|build\tbuild.ms|suite\tbuild.ms|tools\tbuild.ms|", inCheckout(tool, ["route", `${root}/paths`]).join("|"));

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
function picks(sh: string[], ms: string[]): string {
	return inPicked(tool, ["lanes"].concat(ms));
}
const picksPlain = [picks([], []), picks(["--full"], ["--full"]), picks(["--with", "cache,tsan"], ["--with=cache,tsan"]), picks(["--programs", "beta"], ["--programs=beta"]),
	picks(["--release"], ["--release"]), picks(["--base", "slice"], ["--base=slice"])].join("#");
record("a land gate picks its lanes for the paths it changes and the words it is given, and names why", "gate: core only; boundary cache hcr lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: tools <- tools/new.ms|gate: build <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms (+1 more)|gate: suite <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: tests <- src/checker/flow.ms, src/compiler/cache.ms|gate: fmt <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: corpus <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: san <- src/test/corpus/programs/alpha/main.ms|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: alpha|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms|gate: corpus runs the raiser lane <- src/checker/flow.ms#gate: tools <- tools/new.ms|gate: build <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms (+1 more)|gate: boundary <- src/compiler/cache.ms|gate: cache <- src/compiler/cache.ms|gate: suite <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: lsp <- src/checker/flow.ms|gate: hcr <- src/compiler/cache.ms|gate: tests <- src/checker/flow.ms, src/compiler/cache.ms|gate: wasmmix <- src/checker/flow.ms, src/compiler/cache.ms|gate: fmt <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: corpus <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: san <- src/test/corpus/programs/alpha/main.ms|gate: solana <- src/checker/flow.ms|gate: no narrowing for corpus and san (the full gate runs them whole)|gate: tests runs every tier whole <- the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms|gate: corpus runs the raiser lane <- src/checker/flow.ms#gate: core only; boundary hcr lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: tools <- tools/new.ms|gate: build <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms (+1 more)|gate: cache <- src/compiler/cache.ms, --with (the owner pays for it)|gate: suite <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: tests <- src/checker/flow.ms, src/compiler/cache.ms|gate: fmt <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: corpus <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: san <- src/test/corpus/programs/alpha/main.ms|gate: tsan <- --with (the owner pays for it)|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: alpha|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms|gate: corpus runs the raiser lane <- src/checker/flow.ms#gate: core only; boundary cache hcr lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: tools <- tools/new.ms|gate: build <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms (+1 more)|gate: suite <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: tests <- src/checker/flow.ms, src/compiler/cache.ms|gate: fmt <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms|gate: corpus <- src/checker/flow.ms, src/compiler/cache.ms, src/test/corpus/programs/alpha/main.ms (+1 more)|gate: san <- src/test/corpus/programs/alpha/main.ms, --programs|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: alpha beta|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms|gate: corpus runs the raiser lane <- src/checker/flow.ms#gate: tools <- the full ladder|gate: build <- the full ladder|gate: boundary <- the full ladder|gate: cache <- the full ladder|gate: suite <- the full ladder|gate: lsp <- the full ladder|gate: hcr <- the full ladder|gate: tests <- the full ladder|gate: crypto <- the full ladder|gate: wasmmix <- the full ladder|gate: fmt <- the full ladder|gate: corpus <- the full ladder|gate: san <- the full ladder|gate: guard <- the full ladder|gate: solana <- the full ladder|gate: toolchain <- the full ladder|gate: no narrowing for corpus and san (the full ladder)|gate: tests runs every tier whole <- the full ladder|gate: build runs the emit rc scan <- the full ladder|gate: corpus runs the raiser lane <- the full ladder#gate: tools <- tools/new.ms|gate: build <- src/test/corpus/programs/alpha/main.ms, tools/new.ms|gate: suite <- src/test/corpus/programs/alpha/main.ms|gate: fmt <- src/test/corpus/programs/alpha/main.ms|gate: corpus <- src/test/corpus/programs/alpha/main.ms|gate: san <- src/test/corpus/programs/alpha/main.ms|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: alpha|gate: build runs the emit rc scan <- src/test/corpus/programs/alpha/main.ms|gate: corpus runs the raiser lane <- src/test/corpus/programs/alpha/main.ms; only corpus programs reach it, so a pass recorded without the raiser lane skips its program", picksPlain);
inPicked("bash", ["-c", "git add -A && " + commit + " -m rest && mkdir -p src/test/cSlow && echo v >src/test/cSlow/a.ms"]);
const picksSlow = [picks(["--base", "HEAD"], ["--base=HEAD"]), picks(["--with", "tests", "--base", "HEAD"], ["--with=tests", "--base=HEAD"]),
	picks(["--base", "slice"], ["--base=slice"]), picks(["--full", "--base", "HEAD"], ["--full", "--base=HEAD"])].join("#");
record("a change under a slow tier, or --with tests, runs the slow tiers, and a change beside them does not", "gate: build <- src/test/cSlow/a.ms|gate: suite <- src/test/cSlow/a.ms|gate: tests <- src/test/cSlow/a.ms|gate: fmt <- src/test/cSlow/a.ms|gate: tests runs src/test/cSlow whole <- src/test/cSlow/a.ms|gate: build runs the emit rc scan <- src/test/cSlow/a.ms#gate: build <- src/test/cSlow/a.ms|gate: suite <- src/test/cSlow/a.ms|gate: tests <- src/test/cSlow/a.ms, --with (the owner pays for it)|gate: fmt <- src/test/cSlow/a.ms|gate: tests runs every tier whole <- --with tests|gate: build runs the emit rc scan <- src/test/cSlow/a.ms#gate: build <- src/test/cSlow/a.ms|gate: suite <- src/test/cSlow/a.ms|gate: tests <- src/test/cSlow/a.ms|gate: fmt <- src/test/cSlow/a.ms|gate: tests runs src/test/cSlow whole <- src/test/cSlow/a.ms|gate: build runs the emit rc scan <- src/test/cSlow/a.ms#gate: build <- src/test/cSlow/a.ms|gate: suite <- src/test/cSlow/a.ms|gate: tests <- src/test/cSlow/a.ms|gate: fmt <- src/test/cSlow/a.ms|gate: tests runs every tier whole <- the full gate|gate: build runs the emit rc scan <- src/test/cSlow/a.ms", picksSlow);
inPicked("bash", ["-c", "rm -rf src/test/cSlow && echo w >src/lexer/a.ms"]);
const picksCorpus = [picks(["--base", "HEAD"], ["--base=HEAD"]), picks(["--with", "tsan", "--base", "HEAD"], ["--with=tsan", "--base=HEAD"]),
	picks(["--programs", "beta", "--base", "HEAD"], ["--programs=beta", "--base=HEAD"])].join("#");
record("a change that touches no corpus program leaves corpus and san out, until tsan or --programs brings them", "gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/a.ms|gate: suite <- src/lexer/a.ms|gate: tests <- src/lexer/a.ms|gate: fmt <- src/lexer/a.ms|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/a.ms#gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/a.ms|gate: suite <- src/lexer/a.ms|gate: tests <- src/lexer/a.ms|gate: fmt <- src/lexer/a.ms|gate: san <- tsan reads the program list the san run writes|gate: tsan <- --with (the owner pays for it)|gate: san narrowed to the corpus programs the change adds or edits and those --programs names:|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/a.ms#gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/a.ms|gate: suite <- src/lexer/a.ms|gate: tests <- src/lexer/a.ms|gate: fmt <- src/lexer/a.ms|gate: corpus <- src/lexer/a.ms, --programs|gate: san <- --programs|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: beta|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/a.ms|gate: corpus runs the raiser lane <- src/lexer/a.ms", picksCorpus);
const picksRefused = [picks(["--lanes", "tsan"], ["--lanes=tsan"]), picks(["--with", "nope"], ["--with=nope"]), picks(["--programs", "gamma"], ["--programs=gamma"])].join("#");
record("--lanes runs a lane whole, and a name that is no lane or no program is refused", "gate: san <- tsan reads the program list the san run writes|gate: tsan <- --lanes|gate: no narrowing for san (--lanes runs a lane whole)#gate: unknown lane 'nope' in --with|exit 2#gate: --programs names 'gamma', which is not a corpus program|exit 2", picksRefused);

function drives(words: string[]): string {
	return inPicked(tool, ["run", "--dry-run"].concat(words));
}
const driven = [drives(["--base", "HEAD"]), drives(["--with", "cache,tsan", "--base", "HEAD"]), drives(["--programs", "beta", "--base", "HEAD"]), drives(["--lanes", "build,lsp"]), drives(["--release"])].join("#");
record("gate run with --dry-run prints the lines of its plan and runs nothing", "gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/a.ms|gate: suite <- src/lexer/a.ms|gate: tests <- src/lexer/a.ms|gate: fmt <- src/lexer/a.ms|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/a.ms#gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/a.ms|gate: cache <- --with (the owner pays for it)|gate: suite <- src/lexer/a.ms|gate: tests <- src/lexer/a.ms|gate: fmt <- src/lexer/a.ms|gate: san <- tsan reads the program list the san run writes|gate: tsan <- --with (the owner pays for it)|gate: san narrowed to the corpus programs the change adds or edits and those --programs names:|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/a.ms#gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/a.ms|gate: suite <- src/lexer/a.ms|gate: tests <- src/lexer/a.ms|gate: fmt <- src/lexer/a.ms|gate: corpus <- src/lexer/a.ms, --programs|gate: san <- --programs|gate: corpus and san narrowed to the corpus programs the change adds or edits and those --programs names: beta|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/a.ms|gate: corpus runs the raiser lane <- src/lexer/a.ms#gate: build <- --lanes|gate: lsp <- --lanes|gate: build runs the emit rc scan <- src/checker/flow.ms#gate: tools <- the full ladder|gate: build <- the full ladder|gate: boundary <- the full ladder|gate: cache <- the full ladder|gate: suite <- the full ladder|gate: lsp <- the full ladder|gate: hcr <- the full ladder|gate: tests <- the full ladder|gate: crypto <- the full ladder|gate: wasmmix <- the full ladder|gate: fmt <- the full ladder|gate: corpus <- the full ladder|gate: san <- the full ladder|gate: guard <- the full ladder|gate: solana <- the full ladder|gate: toolchain <- the full ladder|gate: no narrowing for corpus and san (the full ladder)|gate: tests runs every tier whole <- the full ladder|gate: build runs the emit rc scan <- the full ladder|gate: corpus runs the raiser lane <- the full ladder", driven);
function stops(words: string[], from: string): string {
	const cut = (text: string): string => text.indexOf(from) < 0 ? `no '${from}' in: ${text}` : text.substring(text.indexOf(from));
	return cut(inPicked(tool, ["run"].concat(words)));
}
const offMain = stops(["--record", "--local"], "gate: --record: this checkout differs from main");
const offPlatform = stops(["--record"], "gate: --record");
record("a record is refused: --local alone, a checkout that differs from main, and the tracked set off macOS",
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
const approvedPick = [refused, picks(["--base", "HEAD"], ["--base=HEAD"])].join("#");
record("a known red added without the person's yes stops the gate before any lane, and one with it does not", "gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|needs approval: corpus · new [c]|gate: RED (known red(s) added without the person's yes: record it in \"approved\" as the date and their words)|exit 1#gate: core only; wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/lexer/c.ms|gate: suite <- src/lexer/c.ms|gate: tests <- src/lexer/c.ms|gate: fmt <- src/lexer/c.ms|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/lexer/c.ms", approvedPick);

put(`${root}/known.json`, `{"guard":{"g":{"since":"x","note":"n"}},"flaky":{},"corpus":{"b [c]":{"since":"x","note":"é \\"q\\" <a&b>"},"a [c]":{"since":"y","note":"","approved":"2026-11-19 ok"}}}\n`);
record("known reds are written one row a line, lanes and rows in order",
	"{|  \"corpus\": {|    \"a [c]\": {\"since\":\"y\",\"note\":\"\",\"approved\":\"2026-11-19 ok\"},|    \"b [c]\": {\"since\":\"x\",\"note\":\"é \\\"q\\\" <a&b>\"}|  },|  \"flaky\": {},|  \"guard\": {|    \"g\": {\"since\":\"x\",\"note\":\"n\"}|  }|}|", inCheckout(tool, ["known", "format", `${root}/known.json`]).join("|"));
put(`${root}/stale`, "corpus\ta [c]\ntests\tnone\n");
put(`${root}/stale.none`, "tests\tnone\ncorpus\tnone\n");
function pruned(stale: string): string {
	return inCheckout("bash", ["-c", `${tool} known prune ${root}/known.json ${root}/${stale} ${root}/${stale}.json; echo "rc $?"; cat ${root}/${stale}.json 2>/dev/null || echo no file`]).join("|");
}
record("a known red that passes now is dropped from the file, and no file is written when none is held",
	`rc 0|{|  "corpus": {|    "b [c]": {"since":"x","note":"é \\"q\\" <a&b>"}|  },|  "flaky": {},|  "guard": {|    "g": {"since":"x","note":"n"}|  }|}||rc 0|no file|`,
	[pruned("stale"), pruned("stale.none")].join("|"));

inPicked("bash", ["-c", `{ git diff --name-only --no-renames HEAD; git ls-files --others --exclude-standard; } | sort -u >${root}/picked.paths`]);
const fromGit = inPicked(tool, ["lanes", "--base=HEAD"]);
record("gate lanes picks the same from a file of changed paths as from git",
	"the same lines, with a build lane",
	fromGit == inPicked(tool, ["lanes", "--base=HEAD", `--paths=${root}/picked.paths`]) ? `the same lines, ${fromGit.includes("gate: build <- ") ? "with" : "without"} a build lane` : fromGit);
inPicked("bash", ["-c", "git add -A && " + commit + " -m lexer && mkdir -p tools/gate && printf '# slow\\n\\nsrc/checker/flow.ms > one\\nsrc/checker/flow.ms > two\\nsrc/compiler/cache.ms > three\\n' >tools/gate/suiteSlow.txt && echo msc >>.gitignore && git add -A && "
	+ commit + " -m list && echo s >src/checker/flow.ms && echo s >src/lexer/b.ms && printf '#!/bin/sh\\necho \"  --tests-skip-from=<file>  test: without\"\\n' >msc && chmod +x msc"]);
const suiteSaid = inPicked(tool, ["lanes", "--base=HEAD", "--builder-skips=1"]).split("|").filter((line: string): boolean => line.startsWith("gate: suite ")).join("|");
const picksSuite = [picks(["--base", "HEAD"], ["--base=HEAD", "--builder-skips=1"]), picks(["--base", "slice"], ["--base=slice", "--builder-skips=1"]), picks(["--with", "suite", "--base", "HEAD"], ["--with=suite", "--base=HEAD", "--builder-skips=1"]),
	picks(["--full", "--base", "HEAD"], ["--full", "--base=HEAD", "--builder-skips=1"]), picks(["--release", "--base", "HEAD"], ["--release", "--base=HEAD", "--builder-skips=1"])].join("#");
record("a land's suite leaves out its listed slow tests, a module's run when the change edits it, and a flag runs it whole", "gate: core only; lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/checker/flow.ms, src/lexer/b.ms|gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: tests <- src/checker/flow.ms, src/lexer/b.ms|gate: fmt <- src/checker/flow.ms, src/lexer/b.ms|gate: suite skips its 1 slow tests (tools/gate/suiteSlow.txt); a module's run when the change edits it, with --with suite or in the full gate|gate: suite runs the slow tests of src/checker/flow.ms <- src/checker/flow.ms|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms#gate: core only; lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/checker/flow.ms, src/lexer/b.ms|gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: tests <- src/checker/flow.ms, src/lexer/b.ms|gate: fmt <- src/checker/flow.ms, src/lexer/b.ms|gate: suite skips its 1 slow tests (tools/gate/suiteSlow.txt); a module's run when the change edits it, with --with suite or in the full gate|gate: suite runs the slow tests of src/checker/flow.ms <- src/checker/flow.ms|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms#gate: core only; lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/checker/flow.ms, src/lexer/b.ms|gate: suite <- src/checker/flow.ms, src/lexer/b.ms, --with (the owner pays for it)|gate: tests <- src/checker/flow.ms, src/lexer/b.ms|gate: fmt <- src/checker/flow.ms, src/lexer/b.ms|gate: suite runs whole <- --with suite|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms#gate: build <- src/checker/flow.ms, src/lexer/b.ms|gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: lsp <- src/checker/flow.ms|gate: tests <- src/checker/flow.ms, src/lexer/b.ms|gate: wasmmix <- src/checker/flow.ms, src/lexer/b.ms|gate: fmt <- src/checker/flow.ms, src/lexer/b.ms|gate: corpus <- src/checker/flow.ms, src/lexer/b.ms|gate: solana <- src/checker/flow.ms|gate: no narrowing for corpus (the full gate runs them whole)|gate: suite runs whole <- the full gate|gate: tests runs every tier whole <- the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms|gate: corpus runs the raiser lane <- src/checker/flow.ms#gate: tools <- the full ladder|gate: build <- the full ladder|gate: boundary <- the full ladder|gate: cache <- the full ladder|gate: suite <- the full ladder|gate: lsp <- the full ladder|gate: hcr <- the full ladder|gate: tests <- the full ladder|gate: crypto <- the full ladder|gate: wasmmix <- the full ladder|gate: fmt <- the full ladder|gate: corpus <- the full ladder|gate: san <- the full ladder|gate: guard <- the full ladder|gate: solana <- the full ladder|gate: toolchain <- the full ladder|gate: no narrowing for corpus and san (the full ladder)|gate: suite runs whole <- the full ladder|gate: tests runs every tier whole <- the full ladder|gate: build runs the emit rc scan <- the full ladder|gate: corpus runs the raiser lane <- the full ladder", picksSuite);
record("a land's suite names what it skips and the modules whose slow tests it runs",
	"gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: suite skips its 1 slow tests (tools/gate/suiteSlow.txt); a module's run when the change edits it, with --with suite or in the full gate|gate: suite runs the slow tests of src/checker/flow.ms <- src/checker/flow.ms",
	suiteSaid);
inPicked("bash", ["-c", "printf '#!/bin/sh\\necho \"  --tests-in-dir  test: only\"\\n' >msc"]);
const suiteSaidOld = inPicked(tool, ["lanes", "--base=HEAD", "--builder-skips=0"]).split("|").filter((line: string): boolean => line.startsWith("gate: suite runs") || line.startsWith("gate: suite skips")).join("|");
const picksOld = [picks(["--base", "HEAD"], ["--base=HEAD", "--builder-skips=0"]), picks(["--full", "--base", "HEAD"], ["--full", "--base=HEAD", "--builder-skips=0"])].join("#");
record("a builder that has no --tests-skip-from runs the suite whole", "gate: core only; lsp solana wasmmix run in the full gate (--full or --release; gate-queue submit --full)|gate: build <- src/checker/flow.ms, src/lexer/b.ms|gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: tests <- src/checker/flow.ms, src/lexer/b.ms|gate: fmt <- src/checker/flow.ms, src/lexer/b.ms|gate: suite runs whole <- the builder predates --tests-skip-from|gate: tests runs the core tests (src/test/c src/test/js src/test/handoff src/test/lang) and the small tiers; the tiers whole (src/test/c src/test/cSlow src/test/js src/test/handoff src/test/handoffSlow src/test/lang) run when the change edits them, with --with tests or in the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms#gate: build <- src/checker/flow.ms, src/lexer/b.ms|gate: suite <- src/checker/flow.ms, src/lexer/b.ms|gate: lsp <- src/checker/flow.ms|gate: tests <- src/checker/flow.ms, src/lexer/b.ms|gate: wasmmix <- src/checker/flow.ms, src/lexer/b.ms|gate: fmt <- src/checker/flow.ms, src/lexer/b.ms|gate: corpus <- src/checker/flow.ms, src/lexer/b.ms|gate: solana <- src/checker/flow.ms|gate: no narrowing for corpus (the full gate runs them whole)|gate: suite runs whole <- the full gate|gate: tests runs every tier whole <- the full gate|gate: build runs the emit rc scan <- src/checker/flow.ms|gate: corpus runs the raiser lane <- src/checker/flow.ms", picksOld);
record("a builder that has no --tests-skip-from is named before the suite",
	"gate: suite runs whole <- the builder predates --tests-skip-from", suiteSaidOld);
inPicked("bash", ["-c", "echo 'src/checker/flow.ms nothing' >tools/gate/suiteSlow.txt"]);
const picksBadList = picks(["--base", "HEAD"], ["--base=HEAD"]);
record("a list entry that is not '<module> > <test name>' stops the gate before any lane", "gate: tools/gate/suiteSlow.txt: 'src/checker/flow.ms nothing' is not '<module> > <test name>'|exit 2", picksBadList);

const toolPaths = ["tools/wt.sh", "tools/landQueue.sh", "tools/landQueueTest.sh", "tools/release.sh", "tools/releaseToolchainTest.sh", "tools/gate.ms", "tools/gate/select.ms", "tools/gateTest.ms",
	"tools/build/graphTest.ms", "tools/build/tests.ms", "tools/bundler-plugin/test.mjs", "tools/bundler-plugin/vite.js", "src/test/js/declarationBundlers/run.mjs",
	"tools/managedToolchain/archiveTest.ms", "tools/managedToolchain/archiveBatchContractTest.ms", "tools/managedToolchain/windowsEngineProducerTest.ms", "tools/syncLocalBinary.ms",
	"build.ms", "tools/build/gone.ms", "tools/bundler-plugin/gone.mjs", "src/test/js/declarationBundlers/gone.ts", "tools/gone.sh", "tools/gone.ms"];
put(`${root}/tools.out/why`, toolPaths.map((path: string): string => `tools\t${path}`).concat(["build\ttools/gate.ms", ""]).join("\n"));
record("each kind of tool selects its checks, and a tool that is gone selects none of its own",
	"tools.buildGraph|tools.tools_build_graphTest.ms.check|tools.tools_build_tests.ms.check|tools.tools_bundler-plugin_test.mjs.check|tools.tools_bundler-plugin_test.test.mjs.self-test|tools.tools_gate.ms.check|tools.tools_gateTest.ms.check|tools.tools_gateTest.ms.run|tools.tools_gate_select.ms.check|tools.tools_landQueue.sh.bash_-n|tools.tools_landQueueTest.sh.bash_-n|tools.tools_landQueueTest.sh.self-test|tools.tools_managedToolchain_archiveBatchContractTest.ms.check|tools.tools_managedToolchain_archiveTest.ms.check|tools.tools_managedToolchain_archiveTest.ms.run|tools.tools_managedToolchain_windowsEngineProducerTest.ms.check|tools.tools_release.sh.bash_-n|tools.tools_releaseToolchainTest.sh.bash_-n|tools.tools_releaseToolchainTest.sh.self-test|tools.tools_syncLocalBinary.ms.check|tools.tools_wt.sh.bash_-n|", toolsNodes(toolPaths, (path: string): boolean => !path.includes("gone")).concat([""]).join("|"));

const triageNames = [
	"spanLendResize", "spanLendResize [c]", "wasmmix setup: emsdk not found at ~/projects/emsdk", "src/test/wasmmix/spec.ms", "hookOrder", "711-http [c]", "edited [c]",
	"src/test/c/json.ms > parses numbers", "src/test/c/edited.ms > adds", "src/test/c/index.ms > no result", "guard.1: exit 2 with no named failure", "timed out",
	"setup: build the fixture", "self-host: gen2 differs from gen3", "hcrRun", "a scenario that hovers",
];
const triagePaths = ["src/checker/flow.ms", "src/test/corpus/programs/edited.ms", "src/test/c/edited.ms"];
const triageLanes = ["corpus", "san", "tsan", "guard", "hcr", "lsp", "tests", "suite", "wasmmix", "crypto", "fmt"];
put(`${root}/triage.names`, triageNames.join("\n") + "\n");
const eligibleGot: string[] = [];
for (const lane of triageLanes) {
	if (!rerunLanes.includes(lane)) continue;
	for (const name of triageNames) if (rerunJudges(lane, name, triagePaths)) eligibleGot.push(`${lane}\t${name}`);
}
record("the reds a rerun may judge, lane by lane",
	"corpus\tspanLendResize|corpus\tspanLendResize [c]|corpus\tsrc/test/wasmmix/spec.ms|corpus\thookOrder|corpus\t711-http [c]|corpus\tsrc/test/c/json.ms > parses numbers|corpus\tsrc/test/c/edited.ms > adds|corpus\thcrRun|corpus\ta scenario that hovers|san\tspanLendResize|san\tspanLendResize [c]|san\tsrc/test/wasmmix/spec.ms|san\thookOrder|san\t711-http [c]|san\tsrc/test/c/json.ms > parses numbers|san\tsrc/test/c/edited.ms > adds|san\thcrRun|san\ta scenario that hovers|tsan\tspanLendResize|tsan\tspanLendResize [c]|tsan\tsrc/test/wasmmix/spec.ms|tsan\thookOrder|tsan\t711-http [c]|tsan\tsrc/test/c/json.ms > parses numbers|tsan\tsrc/test/c/edited.ms > adds|tsan\thcrRun|tsan\ta scenario that hovers|guard\tspanLendResize|guard\tspanLendResize [c]|guard\tsrc/test/wasmmix/spec.ms|guard\thookOrder|guard\t711-http [c]|guard\tsrc/test/c/json.ms > parses numbers|guard\tsrc/test/c/edited.ms > adds|guard\thcrRun|guard\ta scenario that hovers|hcr\tspanLendResize|hcr\tspanLendResize [c]|hcr\tsrc/test/wasmmix/spec.ms|hcr\thookOrder|hcr\t711-http [c]|hcr\tsrc/test/c/json.ms > parses numbers|hcr\tsrc/test/c/edited.ms > adds|hcr\thcrRun|hcr\ta scenario that hovers|lsp\tspanLendResize|lsp\tspanLendResize [c]|lsp\tsrc/test/wasmmix/spec.ms|lsp\thookOrder|lsp\t711-http [c]|lsp\tsrc/test/c/json.ms > parses numbers|lsp\tsrc/test/c/edited.ms > adds|lsp\thcrRun|lsp\ta scenario that hovers|tests\tspanLendResize|tests\tspanLendResize [c]|tests\tsrc/test/wasmmix/spec.ms|tests\thookOrder|tests\t711-http [c]|tests\tedited [c]|tests\tsrc/test/c/json.ms > parses numbers|tests\thcrRun|tests\ta scenario that hovers|suite\tspanLendResize|suite\tspanLendResize [c]|suite\tsrc/test/wasmmix/spec.ms|suite\thookOrder|suite\t711-http [c]|suite\tedited [c]|suite\tsrc/test/c/json.ms > parses numbers|suite\thcrRun|suite\ta scenario that hovers|wasmmix\tspanLendResize|wasmmix\tspanLendResize [c]|wasmmix\thookOrder|wasmmix\t711-http [c]|wasmmix\tsrc/test/c/json.ms > parses numbers|wasmmix\tsrc/test/c/edited.ms > adds|wasmmix\thcrRun|wasmmix\ta scenario that hovers|", eligibleGot.concat([""]).join("|"));

const cachedRun = log(["  ✗ FAIL standing [c] exit 1", "  ✗ FAIL fresh [c] exit 1"], 1);
const cachedFiles = [["changed.paths", ""], ["corpus.reruns.cached", "standing [c]\nother [js]\n"]];
const cachedVerdict = verdict("{}", [["corpus", cachedRun]], "{}", cachedFiles);
const cachedGot = `${cachedVerdict.split("|").filter((l: string): boolean => l.startsWith("not the slice's: ")).map((l: string): string => l.substring(17).split(" (")[0]).join(",")}#${news(cachedVerdict).split("|").join(",")}`;
record("a red an earlier gate saw on this main is not the slice's without a rerun and the others wait for one",
	"standing [c]#fresh [c]", cachedGot);
record("the reruns leave out a red an earlier gate saw on this main",
	"corpus=fresh", verdict("{}", [["corpus", cachedRun]], "{}", cachedFiles, "plan"));

const finishedVerdict = verdict("{}", [["corpus", log(["  ✗ FAIL once [c] exit 1", "  ✗ FAIL never [c] exit 1", "  ✗ FAIL never [js] exit 1", "  ✗ FAIL onMain [c] exit 1", "  ✗ FAIL twice [c] exit 1"], 1)]], "{}", [
	["changed.paths", ""], ["corpus.reruns.main", "onMain [c]\n"], ["corpus.reruns.slice", "once [c]\ntwice [c]\ntwice [c]\n"],
	["corpus.reruns.main.finished", "once\nonce\nnever\nonMain\nonMain\ntwice\ntwice\n"], ["corpus.reruns.slice.finished", "once\nonce\nnever\nnever\nonMain\nonMain\ntwice\ntwice\n"],
]);
const finishedGot = `${news(finishedVerdict)}#${finishedVerdict.split("|").filter((l: string): boolean => l.startsWith("not the slice's: ")).map((l: string): string => l.substring(17)).sort().join("|")}`;
record("a red is judged on the reruns that finished, at least two a side",
	"never [c]|never [js]|twice [c]#onMain [c] (red on main 1/2)|once [c] (red 1/2 on this candidate, 0/2 on main)", finishedGot);

const keptSets: (string[] | null)[] = [null, ["src/test/c/core.ms", "src/test/helpers.ms"], ["src/test/cSlow/index.ms", "src/test/js/index.ms", "src/test/js/core.ms"]];
const wholeSets: string[][] = [[], ["src/test/c/index.ms", "src/test/cSlow/index.ms"], optionalTiers()];
const scopeGot: string[] = [];
for (const kept of keptSets) for (const whole of wholeSets) scopeGot.push(scopeTiers(kept, whole).join(","));
record("the tiers a land gate keeps, with a tier whole or only its core",
	"src/test/c/core.ms,src/test/js/core.ms,src/test/handoff/core.ms,src/test/checker3pass/index.ms,src/test/lang/core.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms|src/test/c/index.ms,src/test/cSlow/index.ms,src/test/js/core.ms,src/test/handoff/core.ms,src/test/checker3pass/index.ms,src/test/lang/core.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms|src/test/c/index.ms,src/test/cSlow/index.ms,src/test/js/index.ms,src/test/handoff/index.ms,src/test/handoffSlow/index.ms,src/test/checker3pass/index.ms,src/test/lang/index.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms|src/test/c/core.ms,src/test/helpers.ms|src/test/c/index.ms,src/test/cSlow/index.ms,src/test/helpers.ms|src/test/c/index.ms,src/test/cSlow/index.ms,src/test/js/index.ms,src/test/handoff/index.ms,src/test/handoffSlow/index.ms,src/test/lang/index.ms,src/test/helpers.ms|src/test/js/core.ms|src/test/c/index.ms,src/test/cSlow/index.ms,src/test/js/core.ms|src/test/c/index.ms,src/test/cSlow/index.ms,src/test/js/index.ms,src/test/handoff/index.ms,src/test/handoffSlow/index.ms,src/test/lang/index.ms|", scopeGot.concat([""]).join("|"));
const joinedKeeps: string[][] = [scopeTiers(null, []), scopeTiers(null, ["src/test/c/index.ms", "src/test/cSlow/index.ms"]), scopeTiers(null, optionalTiers()), ["src/test/cSlow/index.ms"]];
const joinedGot = joinedKeeps.map((keep: string[]): string => {
	const csv = joinedTiers(keep);
	const jobs = joinedJobs(testJobs(3).filter((job: TestJob): boolean => keep.includes(job.file))).map((job: TestJob): string => `${job.file} ${job.shard}`).join(",");
	return `${jobs}|${csv}|${csv == "" ? "" : csv.split(",").map((tier: string): string => `--tests-filter=${memberFilter(tier)}`).join(",")}`;
});
record("the joined tier's job, the members it keeps and their filters",
	"src/test/core.ms -|||src/test/c/index.ms 0/3,src/test/c/index.ms 1/3,src/test/c/index.ms 2/3,src/test/cSlow/index.ms 0/3,src/test/cSlow/index.ms 1/3,src/test/cSlow/index.ms 2/3,src/test/core.ms -|src/test/js/core.ms,src/test/handoff/core.ms,src/test/lang/core.ms,src/test/checker3pass/index.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms|--tests-filter=/src/test/js/,--tests-filter=/src/test/handoff/,--tests-filter=/src/test/lang/,--tests-filter=/src/test/checker3pass/,--tests-filter=/src/test/fmt/,--tests-filter=/src/test/helpers.ms > ,--tests-filter=/src/test/crypto/|src/test/c/index.ms 0/3,src/test/c/index.ms 1/3,src/test/c/index.ms 2/3,src/test/cSlow/index.ms 0/3,src/test/cSlow/index.ms 1/3,src/test/cSlow/index.ms 2/3,src/test/js/index.ms -,src/test/handoff/index.ms 0/3,src/test/handoff/index.ms 1/3,src/test/handoff/index.ms 2/3,src/test/handoffSlow/index.ms -,src/test/core.ms -,src/test/lang/index.ms -|src/test/checker3pass/index.ms,src/test/fmt/index.ms,src/test/helpers.ms,src/test/crypto/index.ms|--tests-filter=/src/test/checker3pass/,--tests-filter=/src/test/fmt/,--tests-filter=/src/test/helpers.ms > ,--tests-filter=/src/test/crypto/|src/test/cSlow/index.ms 0/3,src/test/cSlow/index.ms 1/3,src/test/cSlow/index.ms 2/3|||", joinedGot.concat([""]).join("|"));
const fmtDiffs: string[][] = [["1", "src/utils/a.ms", "std/x/b.ms", "src/utils/gone.ms", "runtime/drc.h"], ["1", "src/utils/a.ms", "src/parser/x.ms"], ["1", "src/test/fmt/run.ms", "std/x/b.ms"], ["0", "src/utils/a.ms"]];
const fmtGot = fmtDiffs.map((diff: string[]): string => `[${fmtRoots(diff[0] == "1", diff.slice(1), (path: string): boolean => path == "src/utils/a.ms" || path == "std/x/b.ms")}]`);
record("the files a land's fmt lane formats",
	"[src/utils/a.ms,std/x/b.ms]|[]|[]|[]|", fmtGot.concat([""]).join("|"));
const ownBuilder = platform == "windows" ? "msc.exe" : "msc";
inCheckout("bash", ["-c", `d=${root}/builder; mkdir -p $d/own $d/none && printf '#!/bin/sh\\n' >$d/own/${ownBuilder} && chmod +x $d/own/${ownBuilder} && touch -t 200001010000 $d/own/${ownBuilder}`]);
const builderOnPath = rootBuilder(`${root}/builder/none`);
const buildersGot = [rootBuilder(`${root}/builder/own`) == `${root}/builder/own/${ownBuilder}` ? "own" : "", builderOnPath != "" && !builderOnPath.startsWith(root) ? "path" : ""];
record("the builder is the checkout's own msc however old, and the one on PATH only without it",
	"own|path|", buildersGot.concat([""]).join("|"));
const suiteList = ["src/a.ms > one", "src/a.ms > two > three", "src/b.ms > slow"];
const suitePaths: string[][] = [["src/x.ms", "src/a.md"], ["src/a.ms"], ["src/b.ms", "src/a.ms", "docs/a.md"]];
const suiteGot: string[] = [];
for (const builderSkips of [true, false]) {
	for (const added of [[], ["suite"]]) {
		for (const full of [false, true]) {
			for (const paths of suitePaths) {
				const scope = suiteScope(suiteList, paths, { release: false, record: false, full, lanes: [], added, programs: [] }, builderSkips);
				suiteGot.push(`${scope.skips.join(",")}#${scope.edited.join(",")}#${scope.whole}`);
			}
		}
	}
}
record("the tests a land's suite leaves out, and the modules whose slow tests it runs",
	"src/a.ms > one,src/a.ms > two > three,src/b.ms > slow##|src/b.ms > slow#src/a.ms#|#src/a.ms,src/b.ms#|##the full gate|#src/a.ms#the full gate|#src/a.ms,src/b.ms#the full gate|##--with suite|#src/a.ms#--with suite|#src/a.ms,src/b.ms#--with suite|##the full gate|#src/a.ms#the full gate|#src/a.ms,src/b.ms#the full gate|##the builder predates --tests-skip-from|#src/a.ms#the builder predates --tests-skip-from|#src/a.ms,src/b.ms#the builder predates --tests-skip-from|##the full gate|#src/a.ms#the full gate|#src/a.ms,src/b.ms#the full gate|##--with suite|#src/a.ms#--with suite|#src/a.ms,src/b.ms#--with suite|##the full gate|#src/a.ms#the full gate|#src/a.ms,src/b.ms#the full gate|", suiteGot.concat([""]).join("|"));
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
	const names = readDirNames(nodeLogs);
	const made = laneLog(lane, names.ok ? names.value : [], (name: string): string | null => { const text = readFile(`${nodeLogs}/${name}`); return text.ok ? text.value : null; });
	const byMs = made.rc < 0 ? `graph: the build wrote no log of lane ${lane} in <logs>|rc 1|` : `${made.text}rc ${made.rc}\n`.split("\n").join("|");
	return byMs;
}
const joinedLogs = ["guard", "lsp", "hcr", "cache", "fmt"].map((lane: string): string => joined(lane)).join("#");
record("the logs of a lane's nodes join into one lane log, with its exit code", "ok a||boom||FAIL guard shard 1/4: exit 2 with no named failure|FAIL g: named|cut short|graph: guard.2.log ends without its SECS, RC and END lines|FAIL guard shard 2/4: exit 1 with no named failure|rc 1|#FAIL x: y|rc 1|#quiet||FAIL hcr shard log/1: exit 143 with no named failure|rc 143|#rc 0|#graph: the build wrote no log of lane fmt in <logs>|rc 1|", joinedLogs);

const redBuild = "FAIL one: broke\n\nSECS=2\nRC=2\nEND\nerror: lane guard.1: bash -c x exited with 2, expected 0\nboom\n\nSECS=4\nRC=139\nEND\nerror: lane guard.2: bash -c y exited with 139, expected 0\nBuild Summary: 1/3 steps succeeded; 2 failed\n";
function redBuildReading(lane: string): string {
	const made = failedBuildLog(lane, redBuild, []);
	const byMs = made == null ? "none|" : `${made.text}rc ${made.rc}\n`.split("\n").join("|");
	return byMs;
}
const redReadings = ["guard", "lsp"].map((lane: string): string => redBuildReading(lane)).join("#");
record("a failed build's red lane logs are read from its output", "FAIL one: broke||boom||FAIL guard shard 2/2: exit 139 with no named failure|rc 139|#none|", redReadings);
const timedOutShard = "ok   hcrArrayOwner\nTIMEOUT after 5400s, process tree killed\n\nSECS=5400\nRC=137\nEND\nerror: lane hcr.5: bash -c x exited with 137, expected 0\n";
const killedShard = failedBuildLog("hcr", timedOutShard, []);
record("a lane's job outlives its nodes' own limit, so a node killed at that limit leaves its log and the gate reads it",
	"true|true",
	`${laneJobLimitSecs(5400) > 5400}|${killedShard != null && killedShard.text.includes("TIMEOUT after 5400s")}`);
const redBuilt = failedBuildLog("guard", redBuild, []);
const redLogs = new Map<string, string>();
redLogs.set("guard.1.log", "FAIL one: broke\n\nSECS=2\nRC=2\nEND\n");
redLogs.set("guard.2.log", "boom\n\nSECS=4\nRC=139\nEND\n");
const redDirectory = laneLog("guard", ["guard.1.log", "guard.2.log"], (name: string): string | null => redLogs.get(name) ?? null);
record("a red lane's log read from a failed build gives the verdict the lanes directory gives",
	`${redDirectory.text}|${redDirectory.rc}|139`,
	redBuilt == null ? "no verdict" : `${redBuilt.text}|${redBuilt.rc}|${redBuilt.rc}`);

const summaryOf = "error: lane guard.1: x\nBuild Summary: 2/5 steps succeeded; 1 failed\nlanes dependency failure\n|  +- lane guard.0 success 5ms\n|  +- lane guard.1 failure 3ms\n+- lane guard.2 reused 1ms\n+- lane guard.3 success 2ms\n";
record("the nodes a build's summary shows passed are read from it",
	"guard.0,guard.2,guard.3|guard.0,guard.3",
	`${laneNodesIn(summaryOf, ["success", "reused"]).join(",")}|${laneNodesIn(summaryOf, ["success"]).join(",")}`);
const drawnTwice = "+- lane fmt.runner success 30s\n+- lane fmt success 32s\n|  +- lane fmt.runner (shown above)\n+- lane san success 18s\n+- updateSourceFiles #216 success 0ms\n|  +- lane san (+1 more dependencies shown above)\n+- lane hcr.1 transitive failure\n";
record("a node the summary draws again under a second dependent keeps the state it was first drawn with",
	"fmt.runner,fmt,san|hcr.1",
	`${laneNodesIn(drawnTwice, ["success", "reused"]).join(",")}|${laneNodesOutside(drawnTwice, ["success", "reused"]).join(",")}`);
const greenBeside = failedBuildLog("guard", redBuild, [{ name: "guard.0", text: "ok a\n\nSECS=1\nRC=0\nEND\n" }, { name: "guard.3", text: "ok d\n\nSECS=1\nRC=0\nEND\n" }]);
record("a failed build's red logs are read beside the logs of its green nodes, in shard order",
	"ok a\n\nFAIL one: broke\n\nboom\n\nFAIL guard shard 2/4: exit 139 with no named failure\nok d\n\n|139",
	greenBeside == null ? "no verdict" : `${greenBeside.text}|${greenBeside.rc}`);

const brokenBuild = ["\x1b[31merror\x1b[0m: Undefined variable 'x'", "  \x1b[36m-->\x1b[0m src/a.ms:3:7", "   |", "error: lane fmt.runner: msc build exited with 1, expected 0"]
	.concat(["noise 1", "noise 2", "noise 3", "noise 4", "noise 5", "error: in the tail", "  --> src/b.ms:1:1", ""]).join("\n");
let manyErrors = "";
for (let n = 0; n < 23; n++) manyErrors += `error: e${n}\n`;
manyErrors += "last\n";
record("a failed build shows its error lines and their places above the lines it keeps",
	"---- error lines above the last 4 lines|error: Undefined variable 'x'|  --> src/a.ms:3:7|error: lane fmt.runner: msc build exited with 1, expected 0|noise 4|noise 5|error: in the tail|  --> src/b.ms:1:1|#end|#---- 3 more error line(s) not shown|last|",
	`${failureTail(brokenBuild, 4).split("\n").join("|")}#${failureTail("quiet\nend\n", 1).split("\n").join("|")}#${failureTail(manyErrors, 1).split("\n").slice(21).join("|")}`);

const limits = [["12", "", "8", "010", "30"], ["12"], ["3", "4"], ["12", "4", "0"], ["12", "many"], ["12", "-2"]];
const limitsGot: string[] = [];
for (const l of limits) {
	const least = capJobs(l[0].parseFloat(), l.slice(1));
	limitsGot.push(least.ok ? `${least.value}` : `gate: ${least.error}`);
	limitsGot.push(`rc ${least.ok ? 0 : 2}`);
}
record("the worker limits of a gate hold, and are refused",
	"8|rc 0|12|rc 0|3|rc 0|gate: worker limit must be a positive integer: '0'|rc 2|gate: worker limit must be a positive integer: 'many'|rc 2|gate: worker limit must be a positive integer: '-2'|rc 2|", limitsGot.concat([""]).join("|"));

const shares: number[][] = [[32, 1, 5], [32, 3, 5], [4, 3, 5], [16, 2, 5], [10, 1, 3], [1, 1, 5]];
record("a gate takes its share of the host's cores",
	"6|2|1|1|3|1|", shares.map((s: number[]): string => `${shareOfCores(s[0], s[1], s[2])}`).concat([""]).join("|"));

const readings = [
	["cpu  100 0 100 700 100 0 0 0 0 0", "cpu  150 0 150 1050 150 0 0 0 0 0", "32"],
	["cpu  9812345 1200 2412345 90123456 41234 0 51234 0 0 0", "cpu  9812501 1200 2412390 90124999 41240 0 51236 0 0 0", "32"],
	["cpu 5 0 5 0 0 0 0", "cpu 55 0 55 0 0 0 0", "8"],
	["cpu  1 0 1 10 0 0 0 0", "cpu  2 0 2 409 0 0 0 0", "6"],
	["cpu 100 0 100 700", "cpu 150 0 150 1050", "4"],
];
record("the free cores of a host are read from two readings of its processor times",
	"25.6|28.3|0.0|6.0|3.1|", readings.map((r: string[]): string => freeCores(idleBetween(r[0], r[1]), r[2].parseFloat())).concat([""]).join("|"));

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
for (let i = 0; i < rams.length; i++) {
	ensureDir(`${root}/ram/${i}`);
	for (const peak of rams[i].peaks) put(`${root}/ram/${i}/peak.${peak.split(" ")[0]}`, `${peak.split(" ")[1]}\n`);
	for (let t = 0; t < rams[i].tickets.length; t++) put(`${root}/ram/${i}/run.${t}`, `${rams[i].tickets[t]}\n`);
}
const roomGot = rams.map((r: RamRow, i: number): string => {
	const ram = `${root}/ram/${i}`;
	const owed = owedKb(liveTickets(ram).map((t: Ticket): number => t.kb), r.held);
	return `rc ${ramRoom(memory(r.available, r.windows), testPeakKb(ram, r.node), owed) ? 0 : 1}`;
});
record("a test starts while the RAM holds its peak beside what running tests owe",
	"rc 0|rc 1|rc 0|rc 1|rc 0|rc 0|rc 1|rc 0|rc 1|", roomGot.concat([""]).join("|"));
record("a ticket of a gone gate goes",
	"gone", exists(`${root}/ram/4/run.0`) ? "kept" : "gone");

const summaries = ["+- lane tests.handoff success 9m MaxRSS:6G\n+- msc reused 1s MaxRSS:150M", "MaxRSS:900K MaxRSS:3B", "failure"];
record("a test's peak is read from its build summary",
	"6835937|879|none|", summaries.map((text: string): string => peakKbOf(text) == 0 ? "none" : `${peakKbOf(text)}`).concat([""]).join("|"));

const exported = ["MSCORPUS_FILTER=leak", "GUARD_X=1", "HCR_SHARD=2", "MSCORPUS_BUILD_JOBS=3"];
function resumeGot(): string[] {
	const environment = exported.slice();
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
record("the record of a gate stopped by a busy host is keyed, kept and dropped",
	"23d97e6ee410587d53748679679336702c8cea070681244cfc3a0308fc12a86f|kept []|key 23d97e6ee410587d53748679679336702c8cea070681244cfc3a0308fc12a86f|green build|green suite|cand 5188fbeed025526e05ace6cb85bd22c236415e8cd477412eaa0970aa1b0e5e8c|busy|kept [build suite]|skip build 0|skip suite 1|skip corpus 1|kept []|61024304bcfb303463c13400398bb08a7082e48528459bb29b45b224c7fb5e7b|", resumeGot().concat([""]).join("|"));

const scoped = `${root}/scoped`;
const knownRows = ["a [c]", "a [raiser]", "b [c]", "b [js] late", "weird]x[raiser] y", "src/test/c/x.ms > t", "src/test/c/index.ms > i", "src/test/js/index.ms > u", "src/test/helpers.ms > v", "src/test/helpers.msx > w"];
put(`${scoped}/rows`, knownRows.join("\n") + "\n");
put(`${scoped}/kept/tier/keep`, "src/test/c/index.ms\nsrc/test/helpers.ms\n");
const scopes = [["corpus", "", "0", "none"], ["corpus", "a", "1", "none"], ["san", "b,a", "0", "none"], ["tests", "", "0", "kept"], ["tests", "", "0", "none"], ["suite", "", "0", "kept"]];
const scopedGot: string[] = [];
for (const c of scopes) {
	scopedGot.push(`${c[0]}:`);
	const kept = scopeKnown(c[0], knownRows, { only: c[1] == "" ? [] : c[1].split(","), tiers: c[3] == "kept" ? ["src/test/c/index.ms", "src/test/helpers.ms"] : null, raiser: c[2] == "1" });
	for (const row of kept) scopedGot.push(row);
}
record("known rows are held to what a lane ran",
	"corpus:|a [c]|b [c]|b [js] late|src/test/c/x.ms > t|src/test/c/index.ms > i|src/test/js/index.ms > u|src/test/helpers.ms > v|src/test/helpers.msx > w|corpus:|a [c]|a [raiser]|san:|a [c]|a [raiser]|b [c]|b [js] late|tests:|src/test/c/x.ms > t|src/test/c/index.ms > i|src/test/helpers.ms > v|tests:|a [c]|a [raiser]|b [c]|b [js] late|weird]x[raiser] y|src/test/c/x.ms > t|src/test/c/index.ms > i|src/test/js/index.ms > u|src/test/helpers.ms > v|src/test/helpers.msx > w|suite:|a [c]|a [raiser]|b [c]|b [js] late|weird]x[raiser] y|src/test/c/x.ms > t|src/test/c/index.ms > i|src/test/js/index.ms > u|src/test/helpers.ms > v|src/test/helpers.msx > w|", scopedGot.concat([""]).join("|"));

const tierEdges = ["src/compiler/cc.ms", "src/compiler/ccx.ms", "src/compiler/deep/cc.ms", "src/raiser/a.ms", "src/codegen/raiser/a.ms", "src/codegen/raiserx/a.ms", "src/transform/raiserLowering.ms", "src/transform/raiserLowering.msx",
	"src/test/corpus/", "src/test/corpus/run.ms", "src/test/corpus/programs/p/main.ms", "std/a.ms", "stdx/a.ms", "vendor/x/y.c", "runtime/a.h", "src/test/c/a.ms", "src/tests/a.ms", "src/a.ms", "srcs/a.ms", "tools/src/a.ms"];
const tierPaths = imagined.concat(tierEdges);
const blindGot = tierPaths.filter(blindToTiers).map((path: string): string => `blind ${path}`).concat(tierEdges.filter(compilerPath).map((path: string): string => `compiler ${path}`));
record("the paths that stop tier selection, and the paths of the compiler",
	"blind vendor/x/y.c|blind runtime/drc.c|blind runtime/drc.d/a.h|blind runtime/arena.hpp|blind runtime/manual.h|blind runtime/manual.hx/a|blind runtime/manualMm.hx/a|blind runtime/mm.hx/a|blind runtime/types.hx/a|blind runtime/core/system.hx/a|blind runtime/core/systemic.h|blind runtime/process.h|blind runtime/processEnv.h|blind src/compiler/meta/hostTable.ms|blind std/serialize/json/a.ms|blind src/test/corpus/run.ms|blind src/compiler/cc.ms|blind src/raiser/a.ms|blind src/codegen/raiser/a.ms|blind src/transform/raiserLowering.ms|blind src/test/corpus/|blind src/test/corpus/run.ms|blind std/a.ms|blind vendor/x/y.c|blind runtime/a.h|compiler src/compiler/cc.ms|compiler src/compiler/ccx.ms|compiler src/compiler/deep/cc.ms|compiler src/raiser/a.ms|compiler src/codegen/raiser/a.ms|compiler src/codegen/raiserx/a.ms|compiler src/transform/raiserLowering.ms|compiler src/transform/raiserLowering.msx|compiler src/tests/a.ms|compiler src/a.ms|", blindGot.concat([""]).join("|"));

const touches = [["src/a.ms"], ["x", "std/b.ms"], ["src/a.msx"], ["a.ms"], [""]];
record("a tier is kept when it compiles a changed path",
	"yes|yes|no|no|no|", touches.map((t: string[]): string => tierCompiles(`${root}/top/src/a.ms\n${root}/top/std/b.ms\n`, `${root}/top`, t) ? "yes" : "no").concat([""]).join("|"));

const ME = "5000";
const LIVE = ["1001", "1002", ME];
function named(name: string): string {
	return name == ME ? "SELF" : name;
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
function plainRows(rows: string[], dir: string): string[] {
	return rows.map((row: string): string => row.split(dir).join("<q>"));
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
const scanMs = `${root}/queueMs`;
const scannedGot: string[] = [];
for (let i = 0; i < queueCases.length; i++) {
	const entries = queueCases[i];
	const dir = `${scanMs}/${i}`;
	const scan = scanQueue(dir, entries.map((e: string[]): string => e[0]), ME, (id: string): boolean => LIVE.includes(id), (name: string): string | null => {
		const entry = entries.find((e: string[]): boolean => e[0] == name);
		return entry == null ? null : entry[1];
	});
	scannedGot.push(scan.refused != "" ? `die: ${scan.refused}` : `${scan.max}|${scan.holders}|${named(scan.first)}|${scan.ahead}|${scan.behind}|${named(scan.behindPid)}`);
	const left = entries.map((e: string[]): string => e[0]).filter((name: string): boolean => !scan.dead.includes(name)).map((name: string): string => `./${named(name)} `);
	scannedGot.push(`left ${left.sort().join("")}`);
}
record("the registry of waiting and running gates is read: who holds, who is first, who is dead, what is refused",
	"0|0||0|||left |2|1|SELF|0|alpha|1001|left ./1001 ./SELF |3|0|1001|2|beta|1002|left ./1001 ./1002 ./SELF |2|0|SELF|0|||left ./SELF |1|1|SELF|0|a gate whose registry row is empty|1001|left ./1001 ./SELF |die: gate queue: unparseable registry file <q>/5/1001|left ./1001 |die: gate queue: unexpected file <q>/6/notapid|left ./notapid |0|0||0|||left ./.lock ./.w.1001 |2|0|1001|2|beta|1002|left ./1001 ./1002 |2|0|1001|2|beta|1002|left ./1001 ./1002 ./SELF |die: gate queue: unparseable registry file <q>/10/1001|left ./1001 |5|1|SELF|0|the tree  name|1001|left ./1001 ./SELF |die: gate queue: unparseable registry file <q>/12/1002|left ./1002 |die: gate queue: unparseable registry file <q>/13/1002|left ./1001 ./1002 |", plainRows(scannedGot.concat([""]), scanMs).join("|"));

const lockCases: string[][][] = [
	[],
	[[".lock", "<dir>"], [".lock/2001", "<dir>"]],
	[[".lock", "<dir>"], [".lock/1001", "<dir>"]],
	[[".lock", "<dir>"], [".lock/x", "<dir>"]],
	[[".lock", "<dir>"]],
	[[".lock", "<dir>"], [".lock/2001", "<dir>"], [".lock/1001", "<dir>"]],
	[[".m.5000", "<dir>"], [".m.5000/9", "<dir>"]],
];
const lockMs = `${root}/lockMs`;
const lockedGot: string[] = [];
for (let i = 0; i < lockCases.length; i++) {
	const entries = lockCases[i];
	const dir = `${lockMs}/${i}`;
	ensureDir(dir);
	for (const e of entries) ensureDir(`${dir}/${e[0]}`);
	const locked = lockQueue(dir, ME, (id: string): boolean => LIVE.includes(id));
	lockedGot.push(locked.ok ? `rc ${locked.value ? 0 : 1}` : `die: ${locked.error}`);
	lockedGot.push(leftIn(dir));
}
record("the queue's lock is taken, left to a live holder and taken over from a dead one",
	"rc 0|left ./.lock ./.lock/SELF |rc 0|left ./.lock ./.lock/SELF |rc 1|left ./.lock ./.lock/1001 |die: gate queue: unexpected entry <q>/3/.lock/x|left ./.lock ./.lock/x |rc 0|left ./.lock ./.lock/SELF |rc 1|left ./.lock ./.lock/1001 ./.lock/2001 |rc 0|left ./.lock ./.lock/SELF |", plainRows(lockedGot.concat([""]), lockMs).join("|"));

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
