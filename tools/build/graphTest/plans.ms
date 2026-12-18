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
import { builtDirectory, CORE_TIERS, fullTier, laneLog, LaneRun, oneGraphArgs, SLOW_TIERS, TIERS } from "../../gate/lanes";
import { LANE_ORDER } from "../../gate/select";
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

test "a sharded tier links one test binary that its shards run, the standalone and gate targets alike, and one shard runs a tier whole" {
	const links = (plan: string, tier: string): number => plan.split("\n").filter((line: string): boolean => line.includes(`${tier} --tests-in-dir --tests-no-exec`)).length;
	const standalone = build(["--dry-run", "tests"], cwd());
	assert standalone.ok, standalone.ok ? "" : diagnostic(standalone.error);
	assert links(standalone.value, "src/test/c/index.ms") == 1 && links(standalone.value, "src/test/handoff/index.ms") == 1, standalone.value;
	assert standalone.value.includes("/_test_c --shard=11/12)") && standalone.value.includes("/_test_handoff --shard=11/12)") && !standalone.value.includes("--tests-shard="), standalone.value;
	const measured = dryRun(["-Dlanes=tests.c2,tests.c11"]);
	assert measured.ok, measured.ok ? "" : diagnostic(measured.error);
	assert links(measured.value, "src/test/c/index.ms") == 1 && measured.value.includes("/_test_c --shard=2/12") && measured.value.includes("/_test_c --shard=11/12"), measured.value;
	assert measured.value.includes("write tests.c2.log\n") && measured.value.includes("write tests.c11.log\n") && !measured.value.includes("--tests-shard="), measured.value;
	const whole = dryRun(["-Dlanes=tests.c", "-DtestShards=1"]);
	assert whole.ok, whole.ok ? "" : diagnostic(whole.error);
	assert whole.value.includes("src/test/c/index.ms --tests-in-dir") && !whole.value.includes("--tests-no-exec") && !whole.value.includes("--shard=");
	const split = dryRun(["-Dlanes=tests.cSlow3", "-DtestShards=4"]);
	assert split.ok, split.ok ? "" : diagnostic(split.error);
	assert links(split.value, "src/test/cSlow/index.ms") == 1 && split.value.includes("/_test_cSlow --shard=3/4"), split.value;
	const fraction = dryRun(["-Dlanes=tests.c", "-DtestShards=1.5"]);
	assert !fraction.ok && diagnostic(fraction.error).includes("-DtestShards=1.5:"), fraction.ok ? fraction.value : diagnostic(fraction.error);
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

test "every option a gate passes is declared whatever lanes are chosen, so one lane's second build takes the whole gate's options" {
	const r: LaneRun = { subject: COMPILER, limitSecs: 60, par: 2, guardShards: 2, hcrShards: 2, testShards: 2, raiser: true, only: "010-nullable", release: true, solanaReplays: false, hcrIcOracle: false, suiteSkip: "tools/gate/suiteSlow.txt", fmtRoots: "src/index.ms", joined: "src/test/c/core.ms" };
	for (const lane of ["lsp", "fmt"]) {
		const args = oneGraphArgs(LANE_ORDER, [lane], r, 4096, 2, "suite:100");
		const ran = build(["--dry-run"].concat(args.slice(1)), cwd());
		assert ran.ok, `-Dlanes=${lane}: ${ran.ok ? "" : diagnostic(ran.error)}`;
	}
}
