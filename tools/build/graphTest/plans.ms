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

test "the candidate node compiles the two generations the gate tests and runs no fixed-point check" {
	const ran = dryRun(["-Dlanes=candidate"]);
	assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	const compiles = ran.value.split("\n").filter((line: string): boolean =>
		line.includes(" build ") && line.includes("/src/index.ms --output="),
	);
	assert compiles.length == 2, ran.value;
	assert !ran.value.includes("--next="), ran.value;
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
