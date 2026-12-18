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
import { failedBuildLog, failedLaneLogs, laneNodesIn, NodeLog } from "../../gate/drive";
import { builtDirectory, CORE_TIERS, fullTier, laneLog, SLOW_TIERS, TIERS } from "../../gate/lanes";
import { needsCandidate, SPAWNS_A_COMPILER, TIER_SUBJECTS, TierSubject } from "../tierSubjects";
import { build, COMPILER, diagnostic, dryRun, FAKE_TIER_COMPILER, prepareTiers, TIER_FIXTURE_GRAPH } from "../graphTestKit";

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
lane("early.a", ["bash", "-c", 'echo a >> ran.early; exit 5', "${THIS_RUN}"], {}, []);
lane("early.b", ["bash", "-c", 'echo b >> ran.early', "${THIS_RUN}"], {}, []);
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

test "with one job, a node that starts after another failed still runs, as no failure stops a build starting what does not depend on it" {
	const dir = prepareLanes("keep going");
	defer removeAll(dir);
	const first = build(["--summary=all", "-j1", "-Dlanes=early", "lanes"], dir);
	assert !first.ok, "a lane that exits 5 was stored as a success";
	const order = readFile(`${dir}/ran.early`);
	assert order.ok && order.value == "a\nb\n", order.ok ? order.value : "early.a never ran";
	assert laneNodesIn(diagnostic(first.error), ["success"]).join(",") == "early.b", diagnostic(first.error);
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
