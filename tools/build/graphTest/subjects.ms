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
	assert fast.value.includes("src/test/handoff/index.ms --tests-in-dir --tests-no-exec") && fast.value.includes("/_test_handoff --shard=2/12)");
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

test "install places the graph's msc under the prefix as msc, where the edit loop's commands and the runners find the candidate" {
	const plan = build(["--dry-run", "--prefix=editLoopPrefix", "install"], cwd());
	assert plan.ok, plan.ok ? "" : diagnostic(plan.error);
	const placed = plan.value.split("\n").filter((line: string): boolean => line.startsWith("install "));
	assert placed.length == 1 && placed[0].replaceAll("\\", "/").endsWith("/editLoopPrefix/msc"), plan.value;
}
