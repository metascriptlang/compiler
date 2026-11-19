import { argv, cwd, execFileCapture, exit } from "std/process";
import { ensureDir, exists, removeAll, writeFile } from "std/fs";

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const compiler = params.length > 0 && params[0].startsWith("/") ? params[0] : `${cwd()}/${params.length > 0 ? params[0] : "msc"}`;

function makeRoot(): string {
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-gate-verdict-${n}`)) n = n + 1;
	ensureDir(`/tmp/msc-gate-verdict-${n}`);
	return `/tmp/msc-gate-verdict-${n}`;
}

const root = makeRoot();
const results: CaseResult[] = [];
const tool = `${root}/gate`;
const built = execFileCapture(compiler, ["build", "tools/gate.ms", `--output=${tool}`], cwd());
if (!built.ok) {
	console.log(`FAIL  tools/gate.ms builds  expected=built actual=${(built.error.output + built.error.errorOutput).trim()}`);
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
		"hookOrder", "std/solana/test.ms", "src/test/c/index.ms > no result", "src/x.ms > adds", "tools/wt.sh",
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
	])));

record("a failed part that names nothing is a red of its own",
	"build|crypto setup|guard.1: exit 2 with no named failure|timed out|lsp: the log has no RC and SECS trailer",
	news(verdict("{}", [
		["build", log(["nothing named"], 2)],
		["crypto", log(["nothing named"], 2)],
		["guard.0", log(["ok"], 0)],
		["guard.1", log(["nothing named"], 2)],
		["hcr", log(["TIMEOUT after 600s"], 124)],
		["lsp", "ok\n"],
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

record("reruns with no list of the slice's changed paths are refused",
	"true",
	`${verdict("{}", [["hcr", log(["FAIL hcrRun: exit 1"], 1)]], "{}", [["hcr.reruns.main", ""], ["hcr.reruns.slice", ""]]).includes("hcr has reruns and")}`);

record("a lane's line ends with its passed and total cases, and names its xpass count",
	"gate: corpus 3s · 0 red · 0 known · 0 new · 2 xpass · 7/9 case|gate: crypto 3s · 0 red · 0 known · 0 new · 40/41 case|gate: fmt 3s · 0 red · 0 known · 0 new|gate: suite 3s · 0 red · 0 known · 0 new · 5/5 case|gate: tests 3s · 0 red · 0 known · 0 new · 82/85 case|gate: GREEN (corpus, crypto, fmt, suite, tests)",
	verdict("{}", [
		["corpus", log(["1 pass · 0 fail · 0 xfail · 0 xpass", "  9 pass · 9 fail · 0 xfail · 5 xpass", "\x1b[32m7 pass · 2 fail · 4 xfail · 2 xpass"], 0)],
		["crypto", log(["suite: 3/3 cells green, 40/41 tests passed"], 0)],
		["fmt", log(["12 pass · 0 fail", " Tests  3 passed (3)"], 0)],
		["suite", log([" Test Files  1 passed (1)", "      Tests  5 passed (5)"], 0)],
		["tests.c0", log(["      Tests  80 passed (80)"], 0)],
		["tests.c1", log(["      Tests  3 failed | 2 passed (5)", "      Tests  none"], 0)],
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

function unjudged(reason: string, main: string[][], slice: string[][]): string {
	const out = verdict("{}", [["guard", log(["FAIL hookOrder: the ledger differs"], 1)]], "{}", [["changed.paths", ""]].concat(main).concat(slice), "run logs");
	return out.includes("|new: hookOrder|") && out.includes("gate: RED") && out.includes(`reruns could not judge, so the new reds stay the slice's: `) && out.includes(reason) ? reason : out;
}
const redRun = ["FAIL hookOrder: the ledger differs"];
const threeRed = runs("slice", "guard", [redRun, redRun, redRun]);
record("a run that is missing, names nothing, never ran the subject or timed out judges nothing",
	"guard.3.log is missing|guard.2.log: exit 1 with no named failure|guard.1.log never ran hookOrder|guard.2.log timed out",
	[
		unjudged("guard.3.log is missing", runs("main", "guard", [redRun, redRun]), threeRed),
		unjudged("guard.2.log: exit 1 with no named failure", runs("main", "guard", [redRun, ["FAILED to start hookOrder"], redRun]), threeRed),
		unjudged("guard.1.log never ran hookOrder", threeRed, runs("main", "guard", [["ok other"], redRun, redRun])),
		unjudged("guard.2.log timed out", runs("main", "guard", [redRun, redRun.concat(["TIMEOUT after 5s, process tree killed"]), redRun]), threeRed),
	].join("|"));

function inRepo(program: string, args: string[]): string {
	const r = execFileCapture(program, args, `${root}/repo`);
	return (r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`).trim().split("\n").map((l: string): string => l.trim()).join("|");
}
ensureDir(`${root}/repo`);
const commit = "git -c user.name=gate -c user.email=gate@test commit -q";
inRepo("bash", ["-c", `git init -q -b main . && ${commit} --allow-empty -m base && git checkout -q -b slice && echo x >edited.ms && git add edited.ms && ${commit} -m slice && echo y >untracked.ms`]);
const fakeBuilder = [
	"#!/bin/bash",
	`printf '%s\\n' "$@" >${root}/repo.args`,
	"mkdir -p out/reruns out/gate-main/out/reruns",
	"for run in 1 2 3; do",
	"  printf 'FAIL hookOrder: the ledger differs\\n\\nSECS=1\\nRC=1\\nEND\\n' | tee out/reruns/guard.$run.log >out/gate-main/out/reruns/guard.$run.log",
	"done",
	"",
].join("\n");
put(`${root}/fakeBuilder`, fakeBuilder);
inRepo("chmod", ["+x", `${root}/fakeBuilder`]);
put(`${root}/repo.lanes/guard.log`, log(["FAIL hookOrder: the ledger differs", "FAIL edited: x", "FAIL untracked: y"], 1));
put(`${root}/repo.json`, "{}");
record("with a builder the tool runs the plan on both sides, from the merge base, and judges the logs it left",
	[
		"gate: guard 3s · 3 red · 0 known · 2 new · 1 not the slice's|new: edited|new: untracked|not the slice's: hookOrder (red on main 3/3)|gate: RED (guard)|exit 1",
		`build|--colors=off|-Drerun=guard=hookOrder|-DrerunBase=${inRepo("git", ["rev-parse", "main"])}|-DlaneLimit=400|-Dsubject=/the/candidate|reruns`,
	].join(" after "),
	[
		inRepo(tool, [`${root}/repo.lanes`, `${root}/repo.json`, `--rerun-with=${root}/fakeBuilder`, "--subject=/the/candidate"]),
		inRepo("cat", [`${root}/repo.args`]),
	].join(" after "));

function inCheckout(program: string, args: string[]): string[] {
	const r = execFileCapture(program, args, cwd());
	return (r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`).split("\n");
}
const imagined = [
	"LICENSE-MIT", "LICENSES/a.txt", ".gitignore", ".github/workflows/a.yml", "notes/x.md", "x.rms", "deep/in/a/tree.rms", "vendor/x/y.c",
	"src/test/c/solanaLayout.ms", "src/test/c/solanaKit/a.ms", "src/transform/native/hcrPatch.ms", "src/transform/native/hcrKit/a.ms",
	"runtime/drc.c", "runtime/drc.d/a.h", "runtime/arena.hpp", "runtime/manual.h", "runtime/manual.hx/a", "runtime/process.h", "runtime/processEnv.h",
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
	const r = execFileCapture(program, args, `${root}/picked`);
	return (r.ok ? r.value : `${r.error.output}${r.error.errorOutput}exit ${r.error.exitCode}`).trim().split("\n").map((l: string): string => l.trim()).join("|");
}
inPicked("bash", ["-c", [
	"git init -q -b main . && mkdir -p src/checker src/compiler src/test/corpus/programs/alpha src/lexer docs tools",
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
inPicked("bash", ["-c", "git add -A && " + commit + " -m rest && echo w >src/lexer/a.ms"]);
record("a change that touches no corpus program leaves corpus and san out in both, until tsan or --programs brings them",
	"the same lines|the same lines|the same lines",
	[picks(["--base", "HEAD"], ["--base=HEAD"]), picks(["--with", "tsan", "--base", "HEAD"], ["--with=tsan", "--base=HEAD"]),
		picks(["--programs", "beta", "--base", "HEAD"], ["--programs=beta", "--base=HEAD"])].join("|"));
record("--lanes and a name that is no lane or no program end the same way in both",
	"the same lines, and no build lane: gate: san <- tsan reads the program list the san run writes|gate: tsan <- --lanes|gate: no narrowing for san (--lanes runs a lane whole)" +
		"|the same lines, and no build lane: gate: unknown lane 'nope' in --with|exit 2|the same lines, and no build lane: gate: --programs names 'gamma', which is not a corpus program|exit 2",
	[picks(["--lanes", "tsan"], ["--lanes=tsan"]), picks(["--with", "nope"], ["--with=nope"]), picks(["--programs", "gamma"], ["--programs=gamma"])].join("|"));

const heldRow = `"old [c]":{"since":"a","note":"n"}`;
inPicked("bash", ["-c", `mkdir -p src/test && echo '{"corpus":{${heldRow}}}' >src/test/known-red.json && git add -A && ` + commit + ` -m known && echo w >src/lexer/c.ms && echo '{"corpus":{${heldRow},"new [c]":{"since":"b","note":"n"}}}' >src/test/known-red.json`]);
const refused = picks(["--base", "HEAD"], ["--base=HEAD"]);
inPicked("bash", ["-c", `echo '{"corpus":{${heldRow},"new [c]":{"since":"b","note":"n","approved":"2026-11-19 ok"}}}' >src/test/known-red.json`]);
record("a known red added without the person's yes stops both before any lane, and one with it does not",
	`the same lines, and no build lane: needs approval: corpus · new [c]|gate: RED (known red(s) added without the person's yes: record it in "approved" as the date and their words)|exit 1|the same lines`,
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

for (const module of ["select", "known"]) {
	const inline = execFileCapture(compiler, ["test", `tools/gate/${module}.ms`, "--tests-in-dir"], cwd());
	record(`the tests inside tools/gate/${module}.ms pass`, "passed", inline.ok ? "passed" : `${inline.error.output}${inline.error.errorOutput}`.trim());
}

let failures = 0;
console.log(`root ${root}`);
for (const r of results) {
	const pass = r.expected == r.actual;
	if (!pass) failures = failures + 1;
	console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
}
if (failures == 0) removeAll(root);
exit(failures == 0 ? 0 : 1);
