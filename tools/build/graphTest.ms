import {
	ensureDir,
	exists,
	readDirNames,
	readFile,
	readFileBytes,
	removeAll,
	writeFile,
	writeFileBytes,
} from "std/fs";
import { resolve } from "std/fs/path";
import { cwd, env, execFileCapture, pid, ProcessError } from "std/process";
import { failedBuildLog, failedLaneLogs, laneNodesIn, NodeLog } from "../gate/drive";
import { builtDirectory, CORE_TIERS, fullTier, laneLog, SLOW_TIERS, TIERS } from "../gate/lanes";
import { needsCandidate, SPAWNS_A_COMPILER, TIER_SUBJECTS, TierSubject } from "./tierSubjects";

const COMPILER = resolve(env.get("MSC") ?? "msc", cwd());

function build(args: string[], dir: string): Result<string, ProcessError> {
	return execFileCapture(COMPILER, ["build", "--colors=off"].concat(args), dir);
}

function dryRun(options: string[]): Result<string, ProcessError> {
	return build(["--dry-run"].concat(options).concat(["lanes"]), cwd());
}

function diagnostic(error: ProcessError): string {
	return error.output + error.errorOutput;
}

test "configure refuses a misspelled lane even beside a valid lane" {
	const ran = dryRun(["-Dlanes=build,misspelled"]);
	assert !ran.ok;
	const text = diagnostic(ran.error);
	assert text.includes("'misspelled' selects no enabled gate node"), text;
}

test "configure refuses zero or fractional shard counts before running a lane" {
	for (const count of ["0", "1.5"]) {
		const ran = dryRun(["-Dlanes=guard", `-DguardShards=${count}`]);
		assert !ran.ok;
		const text = diagnostic(ran.error);
		assert text.includes(`-DguardShards=${count}:`), text;
	}
	const valid = dryRun(["-Dlanes=guard.0", "-DguardShards=1"]);
	assert valid.ok && valid.value.includes("write guard.0.log");
}

test "standalone CI targets use the supplied compiler without rebuilding it" {
	for (const target of ["suite", "corpus"]) {
		const plan = build(["--dry-run", `-Dsubject=${COMPILER}`, target], cwd());
		assert plan.ok, plan.ok ? "" : diagnostic(plan.error);
		assert !plan.value.split("\n").some((line: string): boolean =>
			line.includes(" build ") && line.includes("/src/index.ms --output="),
		), plan.value;
		assert plan.value.includes(`MSC=${COMPILER}`), plan.value;
		if (target == "suite") assert plan.value.includes(`${COMPILER} test src/index.ms`), plan.value;
	}
}

test "the standalone and gate targets shard the c, cSlow and handoff tiers, and one shard runs a tier whole" {
	const standalone = build(["--dry-run", "tests"], cwd());
	assert standalone.ok, standalone.ok ? "" : diagnostic(standalone.error);
	assert standalone.value.includes("src/test/c/index.ms --tests-in-dir --tests-shard=2/3");
	const whole = dryRun(["-Dlanes=tests.c", "-DtestShards=1"]);
	assert whole.ok, whole.ok ? "" : diagnostic(whole.error);
	assert whole.value.includes("src/test/c/index.ms --tests-in-dir") && !whole.value.includes("--tests-shard=");
	const third = dryRun(["-Dlanes=tests.c2", "-DtestShards=3"]);
	assert third.ok, third.ok ? "" : diagnostic(third.error);
	assert third.value.includes("src/test/c/index.ms --tests-in-dir --tests-shard=2/3");
	const slow = "src/test/cSlow/index.ms --tests-in-dir";
	const unsharded = dryRun(["-Dlanes=tests.cSlow", "-DtestShards=1"]);
	assert unsharded.ok, unsharded.ok ? "" : diagnostic(unsharded.error);
	assert unsharded.value.includes(slow) && !unsharded.value.includes("--tests-shard=");
	const split = dryRun(["-Dlanes=tests.cSlow3", "-DtestShards=4"]);
	assert split.ok, split.ok ? "" : diagnostic(split.error);
	assert split.value.includes(`${slow} --tests-shard=3/4`);
}

test "TSan reads SAN's threaded-list artifact, not its stdout" {
	const ran = dryRun(["-Dlanes=san,tsan"]);
	assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	const commands = ran.value.split("\n");
	const san = commands.find((line: string): boolean =>
		line.includes("MSCORPUS_SAN=1") && line.includes("threaded.txt"),
	);
	const tsan = commands.find((line: string): boolean =>
		line.includes("MSCORPUS_TSAN=1") && line.includes("threaded.txt"),
	);
	assert san != null && tsan != null;
	assert commands.some((line: string): boolean =>
		line.startsWith("update ") && line.endsWith("out/corpus/threaded.txt"),
	);
}

test "a narrowed TSan rerun leaves the ordinary lane list unchanged" {
	const ran = build(["--dry-run", "-Drerun=tsan=prog2", "-DrerunCount=1", "reruns"], cwd());
	assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	const commands = ran.value.split("\n");
	assert !commands.some((line: string): boolean =>
		line.startsWith("update ") && line.endsWith("out/corpus/threaded.txt"),
	), `TSan rerun must not update the ordinary lane list`;
}

const FIXTURE_GRAPH = `
import { Arg, executable, option, path, writeFiles } from "std/build";
import { bootstrapCommand, compareCompilers } from "../../tools/build/compiler";

const slow = option("slow", "run past the timeout", false);
const generations: Arg[] = [path("gen1"), path("gen2")];
const next: Arg[] = [executable({ entry: path("next.ms"), trimpath: true })];
const check = slow ? bootstrapCommand(
	generations,
	next,
	200,
	"",
	executable({ entry: path("slow.ms"), trimpath: true }),
) : bootstrapCommand(generations, next, 5000, "");
export const strict = compareCompilers(generations[1], path("gen3"));
export const lanes = writeFiles();
lanes.addCopyFile(check.captureStdOut(), "build.log");
lanes.addCopyFile(check.addOutputFileArg("msc"), "candidate");
`;

const NEXT_GENERATION = `
import { copyFile, writeFile } from "std/fs";
import { argv, exit } from "std/process";

const output = argv[argv.length - 1].substring(9);
if (!writeFile("built-gen3", "").ok || !copyFile("gen3", output).ok) exit(3);
`;

function prepareBootstrap(name: string, generations: uint8[]): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	if (
		!ensureDir(dir).ok || !writeFile(`${dir}/build.ms`, FIXTURE_GRAPH).ok
		|| !writeFile(`${dir}/next.ms`, NEXT_GENERATION).ok
	) {
		throw new Error(`cannot create build fixture in ${dir}`);
	}
	for (let index: int32 = 0; index < generations.length; index++) {
		const bytes = Buffer.from([generations[index]]);
		const path = `${dir}/gen${index + 1}`;
		if (!writeFileBytes(path, bytes.subarray(0, bytes.length)).ok) {
			throw new Error(`cannot write ${path}`);
		}
	}
	return dir;
}

function checkBootstrap(
	name: string,
	generations: uint8[],
	expectedCode: int32,
	expectedMessage: string,
	buildsGen3: boolean,
): Result<void, string> {
	const dir = prepareBootstrap(name, generations);
	defer removeAll(dir);
	const ran = build(["lanes"], dir);
	if (!ran.ok) return Result.err(diagnostic(ran.error));
	const built = builtDirectory(ran.value);
	if (built == null) return Result.err(`no lane log directory: ${ran.value}`);
	const log = laneLog("build", ["build.log"], (file: string): string | null => {
		const read = readFile(`${built}/${file}`);
		return read.ok ? read.value : null;
	});
	if (log.rc != expectedCode || !log.text.includes(expectedMessage)) {
		return Result.err(`unexpected self-host RC=${log.rc}: ${log.text}`);
	}
	const candidate = readFileBytes(`${built}/candidate`);
	const gen2 = readFileBytes(`${dir}/gen2`);
	if (!candidate.ok || !gen2.ok) return Result.err("missing candidate or gen2");
	if (expectedCode == 0 && Buffer.compare(candidate.value, gen2.value) != 0) {
		return Result.err("candidate differs from gen2");
	}
	if (expectedCode != 0 && candidate.value.length != 0) {
		return Result.err("a failed bootstrap published a usable candidate");
	}
	if (exists(`${dir}/built-gen3`) != buildsGen3) {
		return Result.err(buildsGen3 ? "gen3 was not built" : "gen3 was built for an equal gen2");
	}
	return Result.ok(null);
}

test "self-host graph publishes gen2 for either fixed point" {
	const early = checkBootstrap("early match", [255, 255, 0], 0, "gen2 = gen1", false);
	assert early.ok, early.ok ? "" : early.error;
	const late = checkBootstrap("late match", [255, 0, 0], 0, "gen3 = gen2", true);
	assert late.ok, late.ok ? "" : late.error;
}

test "the build lane compiles two generations and leaves the third to its check" {
	const ran = dryRun(["-Dlanes=build"]);
	assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	const compiles = ran.value.split("\n").filter((line: string): boolean =>
		line.includes(" build ") && line.includes("/src/index.ms --output="),
	);
	assert compiles.length == 2, ran.value;
	assert !ran.value.includes("out/gen3"), ran.value;
}

test "a third generation that does not build is a named self-host red" {
	const made = checkBootstrap("gen3 build fails", [65, 66], 1, "gen3 build failed (exit 3)", true);
	assert made.ok, made.ok ? "" : made.error;
}

test "self-host graph preserves the failure log and no usable candidate" {
	const made = checkBootstrap(
		"mismatch",
		[65, 66, 67],
		1,
		"no fixed point after 3 generations",
		true,
	);
	assert made.ok, made.ok ? "" : made.error;
}

test "the standalone fixpoint requires gen2 to equal gen3" {
	const dir = prepareBootstrap("strict comparison", [255, 255, 0]);
	defer removeAll(dir);
	const different = build(["strict"], dir);
	assert !different.ok && diagnostic(different.error).includes("differ");
	const gen2 = readFileBytes(`${dir}/gen2`);
	assert gen2.ok;
	assert writeFileBytes(`${dir}/gen3`, gen2.value.subarray(0, 1)).ok;
	assert build(["strict"], dir).ok;
}

test "a self-host timeout fails the command before it publishes lane outputs" {
	const dir = prepareBootstrap("timeout", [65, 65, 65]);
	defer removeAll(dir);
	assert writeFile(`${dir}/slow.ms`, "setTimeout((): void => {}, 10000);\n").ok;
	const ran = build(["-Dslow=true", "lanes"], dir);
	assert !ran.ok;
	const text = diagnostic(ran.error);
	assert text.includes("ran past its timeout of 200 ms"), text;
	assert builtDirectory(text) == null;
}

const SAN_PREREQ_FIXTURE = `
import { option, systemCommand, writeFiles } from "std/build";
import { makeSanPrereq } from "../../tools/build/reruns";

const failSan = option("failSan", "make the fake SAN runner exit 7 after writing partial content", false);

const prereq = makeSanPrereq(
	["bash", "-c", failSan ? 'printf partial > "$1"; exit 7' : 'printf prog1 > "$1"', "runner"], {}, [],
);

const narrowList = prereq.addOutputFileArg("threaded.txt");

export const lanes = writeFiles();
for (let run = 1; run <= 2; run++) {
	const trial = systemCommand(
		["bash", "-c", 'echo yes > "ran.$0" && cat "$1"', "" + run, narrowList],
		{ description: "fake tsan trial " + run, timeout: 10000, expectExitCode: 0 },
	);
	lanes.addCopyFile(trial.captureStdOut(), "trial." + run + ".log");
}
`;

function prepareSanPrereqFixture(name: string): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	if (!ensureDir(dir).ok || !writeFile(`${dir}/build.ms`, SAN_PREREQ_FIXTURE).ok) {
		throw new Error(`cannot create san prereq fixture in ${dir}`);
	}
	return dir;
}

test "a SAN prereq that exits 7 prevents all consumers and makes build nonzero" {
	const dir = prepareSanPrereqFixture("san fail");
	defer removeAll(dir);
	const ran = build(["-DfailSan=true", "lanes"], dir);
	assert !ran.ok && diagnostic(ran.error).includes("exited with 7");
	assert !readFile(`${dir}/ran.1`).ok && !readFile(`${dir}/ran.2`).ok;
}

test "a SAN prereq that exits 0 enables all trial runs" {
	const dir = prepareSanPrereqFixture("san pass");
	defer removeAll(dir);
	const ran = build(["lanes"], dir);
	assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	const built = builtDirectory(ran.value);
	assert built != null, `no built directory in: ${ran.value}`;
	for (let run = 1; run <= 2; run++) {
		const actual = readFile(`${built}/trial.${run}.log`);
		assert actual.ok && actual.value == "prog1";
	}
}

const TIER_FIXTURE_GRAPH = `
import { executable, path, step } from "std/build";
import { readAtRunTime } from "../../tools/build/paths";
import { tierNode, tierStep, TierNode } from "../../tools/build/tests";

const tiers = ["src/test/a/index.ms", "src/test/b/index.ms"];
const compiler = executable({ entry: path("fake.ms"), trimpath: true });
const here = path(".").resolved();
const readByA = readAtRunTime(tiers, tiers[0], here);
const readByB = readAtRunTime(tiers, tiers[1], here);
export const a = tierNode(compiler, path("src/test/a/index.ms"), [], readByA);
export const b0 = tierNode(compiler, path("src/test/b/index.ms"), ["--tests-shard=0/2"], readByB);
export const b1 = tierNode(compiler, path("src/test/b/index.ms"), ["--tests-shard=1/2"], readByB);
export const all = step({ description: "every tier", inputs: [a, b0, b1] });
const nodes: TierNode[] = [{ file: tiers[0], node: a }, { file: tiers[1], node: b0 }, { file: tiers[1], node: b1 }];
export const tests = tierStep(nodes, [tiers[1]], false);
export const slowTests = tierStep(nodes, [tiers[1]], true);
`;

const FAKE_TIER_COMPILER = `
import { readFile, writeFile } from "std/fs";
import { argv, cwd, pid } from "std/process";

let entry = "";
let depfile = "";
let shard = "";
for (const arg of argv) {
	if (arg.startsWith("--depfile=")) depfile = arg.substring(10);
	else if (arg.startsWith("--tests-shard=")) shard = arg.substring(14);
	else if (arg.endsWith("index.ms")) entry = arg;
}
const dir = entry.substring(0, entry.lastIndexOf("/"));
const read = [entry];
for (const line of (try readFile(entry) catch "").split("\\n")) {
	if (line.startsWith("import ")) read.push(dir + "/" + line.substring(7) + ".ms");
}
writeFile(depfile, "out: " + read.map((path: string): string => path.replaceAll(" ", "\\\\ ")).join(" ") + "\\n");
writeFile(cwd() + "/ran-" + dir.substring(dir.lastIndexOf("/") + 1) + shard.replaceAll("/", "_") + "-" + pid, "");
`;

function prepareTiers(name: string): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	const files: string[][] = [
		["build.ms", TIER_FIXTURE_GRAPH], ["fake.ms", FAKE_TIER_COMPILER],
		["src/test/a/index.ms", "import ./x\n"], ["src/test/a/x.ms", "0\n"], ["src/test/a/fixture.json", "{}\n"],
		["src/test/a/cases/program.ms", "0\n"],
		["src/test/b/index.ms", "import ./y\n"], ["src/test/b/y.ms", "0\n"],
		["src/test/loose.ms", "0\n"], ["src/other/o.ms", "0\n"], ["std/z.ms", "0\n"],
	];
	for (const [name, text] of files) {
		const at = `${dir}/${name}`;
		if (!ensureDir(at.substring(0, at.lastIndexOf("/"))).ok || !writeFile(at, text).ok) {
			throw new Error(`cannot create tier fixture file ${at}`);
		}
	}
	return dir;
}

function tierRuns(dir: string): string[] {
	const names = readDirNames(dir);
	return (names.ok ? names.value : []).filter((name: string): boolean => name.startsWith("ran-"));
}

function tierName(run: string): string {
	return run.substring(4, run.lastIndexOf("-")).replaceAll("_", "/");
}

let lastSummary = "";

function buildTiers(dir: string): void {
	const ran = build(["--summary=all", "all"], dir);
	if (!ran.ok) throw new Error(diagnostic(ran.error));
	lastSummary = ran.value;
}

function editAndBuild(dir: string, name: string, text: string): string[] {
	const before = tierRuns(dir);
	if (!writeFile(`${dir}/${name}`, text).ok) throw new Error(`cannot write ${dir}/${name}`);
	buildTiers(dir);
	return tierRuns(dir).filter((run: string): boolean => !before.includes(run)).map(tierName).sort();
}

test "an edit to one tier's test file reruns that tier's nodes only" {
	const dir = prepareTiers("tier key");
	defer removeAll(dir);
	buildTiers(dir);
	assert tierRuns(dir).map(tierName).sort().join(",") == "a,b0/2,b1/2", tierRuns(dir).join(",");
	buildTiers(dir);
	assert tierRuns(dir).length == 3, `a second run with no edit ran a tier: ${lastSummary}`;
	assert editAndBuild(dir, "src/test/a/x.ms", "0\n").length == 0, "rewriting the same bytes ran a tier";
	for (const [name, text, expected] of [
		["src/test/a/x.ms", "10\n", "a"],
		["src/test/b/y.ms", "10\n", "b0/2,b1/2"],
		["src/test/a/index.ms", "import ./x\n// 2\n", "a"],
		["src/test/a/cases/program.ms", "10\n", "a"],
	]) {
		const reran = editAndBuild(dir, name, text).join(",");
		assert reran == expected, `editing ${name} ran ${reran}, not ${expected}: ${lastSummary}`;
	}
}

test "an edit under a path the compile cannot see reruns every tier" {
	const dir = prepareTiers("tier blind");
	defer removeAll(dir);
	buildTiers(dir);
	for (const name of ["std/z.ms", "src/other/o.ms", "src/test/loose.ms", "src/test/a/fixture.json"]) {
		const reran = editAndBuild(dir, name, `${name}\n`);
		assert reran.join(",") == "a,b0/2,b1/2", `${name} ran ${reran.join(",")}`;
	}
}

test "a tier named slow is in slowTests and not in tests" {
	const dir = prepareTiers("tier slow");
	defer removeAll(dir);
	for (const [target, expected] of [["slowTests", "b0/2,b1/2"], ["tests", "a"]]) {
		const before = tierRuns(dir);
		const ran = build([target], dir);
		assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
		const reran = tierRuns(dir).filter((run: string): boolean => !before.includes(run)).map(tierName).sort().join(",");
		assert reran == expected, `${target} ran ${reran}, not ${expected}`;
	}
}

const THIS_RUN = `run${pid}at${Date.now()}`;

const LANE_FIXTURE = `
import { path, writeFiles } from "std/build";
import { lane, lanes as laneLogs } from "../../tools/build/laneGraph";

export const lanes = laneLogs;
export const unused = writeFiles();
lane("green", ["bash", "-c", 'echo ran >> ran.green; echo fine', "${THIS_RUN}"], {}, []);
lane("red", ["bash", "-c", 'echo ran >> ran.red; echo "FAIL x: broke"; exit 3', "${THIS_RUN}"], {}, []);
lane("slow", ["bash", "-c", 'echo ran >> ran.slow; sleep 30', "${THIS_RUN}"], {}, []);
lane("mix.a", ["bash", "-c", 'echo ran >> ran.mixa; echo out a', "${THIS_RUN}"], {}, []);
lane("mix.b", ["bash", "-c", 'echo ran >> ran.mixb; echo out b; exit 4', "${THIS_RUN}"], {}, []);
lane("mix.c", ["bash", "-c", 'echo ran >> ran.mixc; echo out c', "${THIS_RUN}"], {}, []);
lane("script", ["bash", "tools/x.sh"], {}, []);
lane("scriptNamed", ["bash", "tools/x.sh"], {}, [path("tools/x.sh")]);
lane("scriptUnderADirectory", ["bash", "tools/x.sh"], {}, [path("tools")]);
`;

function prepareLanes(name: string): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	if (!ensureDir(dir).ok || !writeFile(`${dir}/build.ms`, LANE_FIXTURE).ok) {
		throw new Error(`cannot create lane fixture in ${dir}`);
	}
	return dir;
}

function ranTimes(dir: string, lane: string): number {
	const marks = readFile(`${dir}/ran.${lane}`);
	return marks.ok ? marks.value.split("\n").filter((line: string): boolean => line != "").length : 0;
}

test "a red lane node fails its build and reruns, the green one beside it is reused" {
	const dir = prepareLanes("red lane");
	defer removeAll(dir);
	const options = ["-Dlanes=green,red", "lanes"];
	const first = build(options, dir);
	assert !first.ok, "a lane that exits 3 was stored as a success";
	const text = diagnostic(first.error);
	assert builtDirectory(text) == null, text;
	assert failedLaneLogs(text).map((log: { name: string; text: string }): string => log.name).join(",") == "red", text;
	const red = failedBuildLog("red", text, []);
	assert red != null && red.rc == 3 && red.text.includes("FAIL x: broke"), text;
	assert failedBuildLog("green", text, []) == null, text;
	assert !build(options, dir).ok;
	assert ranTimes(dir, "red") == 2, `the red lane ran ${ranTimes(dir, "red")} time(s) in two builds`;
	assert ranTimes(dir, "green") == 1, `the green lane ran ${ranTimes(dir, "green")} time(s) in two builds`;
	const alone = build(["-Dlanes=green", "lanes"], dir);
	assert alone.ok, alone.ok ? "" : diagnostic(alone.error);
	const built = builtDirectory(alone.value);
	assert built != null && ranTimes(dir, "green") == 1, `green alone ran again: ${alone.value}`;
	const kept = laneLog("green", ["green.log"], (file: string): string | null => {
		const body = readFile(`${built}/${file}`);
		return body.ok ? body.value : null;
	});
	assert kept.rc == 0 && kept.text.trim() == "fine", kept.text;
}

test "a lane that runs a file its inputs do not name is refused, and one that names the file or its directory runs" {
	const dir = prepareLanes("undeclared script");
	defer removeAll(dir);
	assert ensureDir(`${dir}/tools`).ok && writeFile(`${dir}/tools/x.sh`, "echo fine\n").ok;
	const refused = build(["-Dlanes=script", "lanes"], dir);
	assert !refused.ok && diagnostic(refused.error).includes("lane script runs tools/x.sh, which its inputs do not name"), refused.ok ? refused.value : diagnostic(refused.error);
	for (const named of ["scriptNamed", "scriptUnderADirectory"]) {
		const ran = build([`-Dlanes=${named}`, "lanes"], dir);
		assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	}
	const real = dryRun(["-Dlanes=wasmmix,toolchain,crypto"]);
	assert real.ok, real.ok ? "" : diagnostic(real.error);
}

test "a lane killed at its limit fails its node, with its trailer in the build output, and runs again" {
	const dir = prepareLanes("slow lane");
	defer removeAll(dir);
	const options = ["-Dlanes=slow", "-DlaneLimit=1", "lanes"];
	const first = build(options, dir);
	assert !first.ok;
	const killed = failedBuildLog("slow", diagnostic(first.error), []);
	assert killed != null && killed.rc == 137 && killed.text.includes("TIMEOUT after 1s"), diagnostic(first.error);
	assert !build(options, dir).ok && ranTimes(dir, "slow") == 2;
}

test "a gate lane node carries no run name and a rerun keeps its own" {
	const lane = dryRun(["-Dlanes=lsp", "-DlaneRun=7"]);
	assert lane.ok, lane.ok ? "" : diagnostic(lane.error);
	assert !lane.value.includes("LANE_RUN="), lane.value;
	const rerun = build(["--dry-run", "-Drerun=tsan=prog2", "-DrerunCount=1", "-DlaneRun=7", "reruns"], cwd());
	assert rerun.ok, rerun.ok ? "" : diagnostic(rerun.error);
	assert rerun.value.includes("LANE_RUN=7"), rerun.value;
}

test "a lane with one red node in three is read whole from the failed build and a second build of the others, which runs nothing" {
	const dir = prepareLanes("three nodes");
	defer removeAll(dir);
	const first = build(["--summary=all", "-Dlanes=mix", "lanes"], dir);
	assert !first.ok;
	const text = diagnostic(first.error);
	const green = laneNodesIn(text, ["success", "reused"]);
	assert green.join(",") == "mix.a,mix.c", text;
	const second = build(["--summary=all", `-Dlanes=${green.join(",")}`, "lanes"], dir);
	assert second.ok, second.ok ? "" : diagnostic(second.error);
	assert laneNodesIn(second.value, ["success"]).length == 0, `the second build ran a node: ${second.value}`;
	assert ranTimes(dir, "mixa") == 1 && ranTimes(dir, "mixc") == 1 && ranTimes(dir, "mixb") == 1;
	const built = builtDirectory(second.value);
	assert built != null, second.value;
	const logs: NodeLog[] = [];
	const names = readDirNames(built!);
	for (const name of names.ok ? names.value : []) {
		const body = readFile(`${built}/${name}`);
		if (name.endsWith(".log") && body.ok) logs.push({ name: name.substring(0, name.length - 4), text: body.value });
	}
	const whole = failedBuildLog("mix", text, logs);
	assert whole != null && whole.rc == 4, text;
	assert whole!.text.includes("out a") && whole!.text.includes("out b") && whole!.text.includes("out c"), whole!.text;
	assert failedBuildLog("mix", text, []) != null && !failedBuildLog("mix", text, [])!.text.includes("out a");
}

const SUBJECT_FIXTURE_GRAPH = (root: string): string => `
import { executable, path } from "std/build";
import { mscExe } from "std/build";
import { readAtRunTime, runsAtRoot } from "../../tools/build/paths";
import { tierNode } from "../../tools/build/tests";

const tiers = ["src/test/a/index.ms", "src/test/b/index.ms"];
const compiler = executable({ entry: path("fake.ms"), trimpath: true });
const here = path(".").resolved();
export const spawning = tierNode(compiler, path("src/test/a/index.ms"), [], readAtRunTime(tiers, tiers[0], here));
export const inProcess = tierNode(runsAtRoot(mscExe(), "${root}") ? null : compiler, path("src/test/b/index.ms"), [], readAtRunTime(tiers, tiers[1], here));
`;

function planOf(target: string, root: string): string {
	const dir = prepareTiers(`subject ${target}`);
	defer removeAll(dir);
	if (!writeFile(`${dir}/build.ms`, SUBJECT_FIXTURE_GRAPH(root)).ok) throw new Error(`cannot write ${dir}/build.ms`);
	const plan = build(["--dry-run", target], dir);
	if (!plan.ok) throw new Error(diagnostic(plan.error));
	return plan.value;
}

test "a tier node that spawns no compiler is planned without building the compiler when the running compiler is at the tree root" {
	const plan = planOf("inProcess", COMPILER.substring(0, COMPILER.lastIndexOf("/")));
	assert !plan.includes("fake.ms"), plan;
	assert !plan.includes("MSC="), plan;
	assert plan.includes("src/test/b/index.ms"), plan;
}

test "a tier node that spawns no compiler is planned with the built compiler when the running one is outside the tree root" {
	const plan = planOf("inProcess", "/nonexistent/root");
	assert plan.includes("fake.ms"), plan;
	assert plan.includes("MSC="), plan;
}

test "a tier node given a compiler is planned after building it, with MSC set to it" {
	const plan = planOf("spawning", "/nonexistent/root");
	assert plan.includes("fake.ms"), plan;
	assert plan.includes("MSC="), plan;
}

const TIERS_FOR_CLASSES = ["src/test/a/index.ms", "src/test/b/index.ms"];

test "a tier the subject list does not name, or a name that is no tier, is refused" {
	assert needsCandidate(TIERS_FOR_CLASSES, [{ file: TIERS_FOR_CLASSES[0], candidate: true }, { file: TIERS_FOR_CLASSES[1], candidate: false }], TIERS_FOR_CLASSES[0]);
	let missing = "";
	try { needsCandidate(TIERS_FOR_CLASSES, [{ file: TIERS_FOR_CLASSES[0], candidate: true }], TIERS_FOR_CLASSES[0]); } catch (e) { missing = e.message; }
	assert missing.includes("'src/test/b/index.ms' is not classified"), missing;
	let extra = "";
	try { needsCandidate(TIERS_FOR_CLASSES, [{ file: TIERS_FOR_CLASSES[0], candidate: true }, { file: TIERS_FOR_CLASSES[1], candidate: false }, { file: "src/test/z/index.ms", candidate: false }], TIERS_FOR_CLASSES[0]); } catch (e) { extra = e.message; }
	assert extra.includes("'src/test/z/index.ms', which is not a tier"), extra;
}

test "every tier is classified, and a tier compiled by the running compiler holds no spawner of a compiler" {
	for (const tier of TIERS) needsCandidate(TIERS, TIER_SUBJECTS, tier);
	for (const subject of TIER_SUBJECTS) {
		if (subject.candidate) continue;
		if (CORE_TIERS.includes(subject.file)) {
			assert !TIER_SUBJECTS.find((full: TierSubject): boolean => full.file == fullTier(subject.file))!.candidate, `${subject.file} is built without the candidate, its tier ${fullTier(subject.file)} is not`;
			continue;
		}
		const target = subject.file.endsWith("/index.ms") ? subject.file.substring(0, subject.file.length - 8) : subject.file;
		const found = execFileCapture("grep", ["-rlE", SPAWNS_A_COMPILER, target], cwd());
		const hits = found.ok ? found.value.split("\n").filter((line: string): boolean => line != "" && line != "src/test/helpers.ms") : [];
		assert hits.length == 0, `${subject.file} is built without the candidate but ${hits.join(", ")} spawns a compiler`;
	}
}

test "coreTests runs the core indexes, tests none of them, and a core is a lane node of its own" {
	const core = build(["--dry-run", "coreTests"], cwd());
	assert core.ok, core.ok ? "" : diagnostic(core.error);
	for (const tier of CORE_TIERS) assert core.value.includes(`${tier} --tests-in-dir`), `coreTests does not run ${tier}`;
	assert core.value.includes("src/test/handoff/core.ms --tests-in-dir") && !core.value.includes("src/test/handoff/core.ms --tests-in-dir --tests-shard"), "the handoff core runs whole";
	assert !core.value.includes("index.ms --tests-in-dir"), "coreTests runs a full tier index";
	const fast = build(["--dry-run", "tests"], cwd());
	assert fast.ok, fast.ok ? "" : diagnostic(fast.error);
	for (const tier of CORE_TIERS) assert !fast.value.includes(`${tier} --tests-in-dir`) && fast.value.includes(`${fullTier(tier)} --tests-in-dir`), `tests and ${tier}`;
	for (const tier of SLOW_TIERS) assert !fast.value.includes(`${tier} --tests-in-dir`), `tests runs ${tier}`;
	assert fast.value.includes("src/test/handoff/index.ms --tests-in-dir --tests-shard=2/3");
	const slow = build(["--dry-run", "slowTests"], cwd());
	assert slow.ok, slow.ok ? "" : diagnostic(slow.error);
	assert !slow.value.includes("core.ms --tests-in-dir") && slow.value.includes("src/test/handoffSlow/index.ms --tests-in-dir");
	const node = dryRun(["-Dlanes=tests.handoffCore", "-DtestShards=3"]);
	assert node.ok, node.ok ? "" : diagnostic(node.error);
	assert node.value.includes("src/test/handoff/core.ms --tests-in-dir") && !node.value.includes("--tests-shard") && !node.value.includes("src/test/handoff/index.ms");
}

test "the joined tier is one lane node that tests every member, or only the members it is given, each by its filter" {
	const whole = dryRun(["-Dlanes=tests.core", "-DtestShards=3"]);
	assert whole.ok, whole.ok ? "" : diagnostic(whole.error);
	assert whole.value.includes("src/test/core.ms --tests-in-dir") && !whole.value.includes("--tests-filter"), whole.value;
	const some = dryRun(["-Dlanes=tests.core", "-DtestShards=3", "-DjoinedTiers=src/test/js/core.ms,src/test/helpers.ms"]);
	assert some.ok, some.ok ? "" : diagnostic(some.error);
	assert some.value.includes("--tests-filter=/src/test/js/") && some.value.includes("--tests-filter=/src/test/helpers.ms > ") && !some.value.includes("/src/test/c/"), some.value;
	const stranger = dryRun(["-Dlanes=tests.core", "-DjoinedTiers=src/test/cSlow/index.ms"]);
	assert !stranger.ok && diagnostic(stranger.error).includes("is not a member of src/test/core.ms"), stranger.ok ? stranger.value : diagnostic(stranger.error);
}

test "the suite lane leaves out the tests of the file it is given, and the lane and the standalone suite run whole without one" {
	const whole = dryRun(["-Dlanes=suite"]);
	assert whole.ok, whole.ok ? "" : diagnostic(whole.error);
	assert whole.value.includes("src/index.ms") && !whole.value.includes("--tests-skip-from");
	const dir = `${cwd()}/out/graphTest-suiteSkip-${pid}`;
	ensureDir(dir);
	assert writeFile(`${dir}/suite.skip`, "src/a.ms > one\n").ok;
	const skipping = dryRun(["-Dlanes=suite", `-DsuiteSkip=${dir}/suite.skip`]);
	assert skipping.ok, skipping.ok ? "" : diagnostic(skipping.error);
	assert skipping.value.includes("src/index.ms --tests-skip-from=") && skipping.value.includes("suite.skip"), skipping.value;
	const standalone = build(["--dry-run", `-DsuiteSkip=${dir}/suite.skip`, "suite"], cwd());
	assert standalone.ok, standalone.ok ? "" : diagnostic(standalone.error);
	assert standalone.value.includes("src/index.ms") && !standalone.value.includes("--tests-skip-from");
	removeAll(dir);
}

test "a slice's own test modules and guards are lane nodes, refused without their option, and the suite lane writes its depfile beside its log" {
	const plan = dryRun(["-Dlanes=suite,own,ownGuard", "-DownTests=src/test/c/viewArgs.ms,std/fs/dir.ms", "-DownGuards=a,b"]);
	assert plan.ok, plan.ok ? "" : diagnostic(plan.error);
	assert plan.value.includes("test --time --release --lto=off src/test/c/viewArgs.ms --tests-in-dir") && plan.value.includes("std/fs/dir.ms --tests-in-dir"), plan.value;
	assert plan.value.includes("GUARD_ONLY=a,b") && plan.value.includes("src/index.ms --depfile="), plan.value;
	for (const written of ["suite.log", "suite.d", "own.src_test_c_viewArgs_ms.log", "own.std_fs_dir_ms.log", "ownGuard.log"]) assert plan.value.includes(`write ${written}\n`), written;
	for (const lane of ["own", "ownGuard"]) {
		const absent = dryRun([`-Dlanes=${lane}`]);
		assert !absent.ok && diagnostic(absent.error).includes(`-Dlanes: '${lane}' selects no enabled gate node`), lane;
	}
	const others = dryRun(["-Dlanes=lsp", "-DownTests=src/test/c/viewArgs.ms", "-DownGuards=a"]);
	assert others.ok && !others.value.includes("viewArgs") && !others.value.includes("GUARD_ONLY"), others.ok ? others.value : diagnostic(others.error);
}

const SPAWNER_FIXTURE_GRAPH = `
import { path } from "std/build";
import { spawnsNoCompiler } from "../../tools/build/tests";

export const clean = spawnsNoCompiler(path("src/test/a"));
export const spawning = spawnsNoCompiler(path("src/test/b"));
`;

test "a directory the running compiler compiles fails its check, naming the file, once a file under it spawns a compiler" {
	const dir = prepareTiers("spawner");
	defer removeAll(dir);
	assert writeFile(`${dir}/build.ms`, SPAWNER_FIXTURE_GRAPH).ok && writeFile(`${dir}/src/test/b/late.ms`, 'const subject = env.get("MSC");\n').ok;
	const clean = build(["clean"], dir);
	assert clean.ok, clean.ok ? "" : diagnostic(clean.error);
	const spawning = build(["spawning"], dir);
	assert !spawning.ok && diagnostic(spawning.error).includes("FAIL the running compiler compiles ") && diagnostic(spawning.error).includes("src/test/b/late.ms"), spawning.ok ? spawning.value : diagnostic(spawning.error);
	assert !diagnostic(spawning.error).includes("src/test/b/y.ms"), diagnostic(spawning.error);
}

test "a tier the running compiler compiles waits on the check of its directory at a gate and alone, once for its core and shards, and a candidate's tier on none" {
	const checked = (plan: string): string[] => plan.split("\n").filter((line: string): boolean => line.includes("bash -c hits=")).map((line: string): string => line.substring(line.lastIndexOf("/src/test/") + 1));
	const lanes = dryRun(["-Dlanes=tests.handoff0,tests.handoffCore,tests.c0,tests.checker3pass,tests.helpers"]);
	assert lanes.ok, lanes.ok ? "" : diagnostic(lanes.error);
	assert checked(lanes.value).map((line: string): string => line.split(")")[0]).sort().join(" ") == "src/test/checker3pass src/test/handoff", lanes.value;
	const standalone = build(["--dry-run", "coreTests"], cwd());
	assert standalone.ok, standalone.ok ? "" : diagnostic(standalone.error);
	assert checked(standalone.value).map((line: string): string => line.split(")")[0]).join(" ") == "src/test/handoff", standalone.value;
}

