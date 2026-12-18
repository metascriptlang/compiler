import { Arg, LazyPath, mscExe, option, systemCommand } from "std/build";
import { JOINED_TIER, memberFilter, ownNode, TestJob, testJobs, testNode, tierArgs } from "../gate/lanes";
import { bootstrapCommand, msc, nextGeneration, stage2 } from "./compiler";
import {
	addLaneFile,
	addLaneLog,
	candidate,
	lane,
	laneLimit,
	laneNode,
	laneRun,
	lanes,
	positiveOption,
	raiser,
	testModeFlags,
	wanted,
	withCandidateLibDir,
} from "./laneGraph";
import { repoPath, sources } from "./paths";
import { declaredRoom } from "./room";
import { guardShards, inProcessTierCheck, suiteCommand } from "./tests";

function addBuildLane(): void {
	const check = bootstrapCommand(
		[msc, stage2],
		nextGeneration(stage2),
		laneLimit * 1000.0,
		laneRun,
	);
	addLaneLog("build", check);
	check.addOutputFileArg("msc");
}

function testCommand(compiler: Arg, args: string[]): Arg[] {
	const command: Arg[] = [compiler, "test", "--time"];
	for (const flag of testModeFlags) command.push(flag);
	for (const arg of args) command.push(arg);
	return command;
}

export function addGateLanes(): void {
	if (wanted("candidate")) addLaneFile("candidate", stage2.getEmittedBin());
	if (wanted("build")) addBuildLane();
	const testEnvironment: Record<string, Arg> = { MSC: candidate };
	const suiteSkip = option("suiteSkip", "the file of the tests the suite lane leaves out, one '<module> > <test name>' a line, as a land gives it; every test runs when unset", "");
	if (wanted("suite")) {
		const suite = laneNode("suite", suiteCommand(mscExe(), ["--time"].concat(testModeFlags)), { MSC: mscExe() });
		if (suiteSkip != "") suite.addPrefixedFileArg("--tests-skip-from=", repoPath(suiteSkip));
		lanes.addCopyFile(suite.addPrefixedOutputFileArg("--depfile=", "suite.d"), "suite.d");
	}
	const ownTests = option("ownTests", "the comma-separated test modules a slice adds or edits, each run alone with --tests-in-dir, as `gate.ms own` names them", "");
	for (const file of ownTests == "" ? [] : ownTests.split(",")) lane(ownNode(file), testCommand(candidate, [file, "--tests-in-dir"]), testEnvironment, sources.concat([repoPath(file)]));
	const ownGuards = option("ownGuards", "the comma-separated guards a slice adds or edits, run by one runner", "");
	if (ownGuards != "") lane("ownGuard", raiser.concat(["src/test/guard/run.ms"]), { MSC: candidate, GUARD_ONLY: ownGuards });
	const testShards = option("testShards", "how many runs split each sharded tier's one test binary between them; 1 runs a tier whole; each tier's measured count when unset", 0);
	if (!(testShards >= 0 && testShards <= 2147483647 && testShards == Math.floor(testShards))) throw new Error(`-DtestShards=${testShards}: expected a positive int32, or 0 for each tier's measured count`);
	const joinedTiers = option("joinedTiers", `the comma-separated members of ${JOINED_TIER} its one test binary tests, as a land gives when it keeps only some; every member when unset`, "");
	if (wanted(testNode(JOINED_TIER, "-"))) {
		const filters = joinedTiers == "" ? [] : joinedTiers.split(",").map((tier: string): string => `--tests-filter=${memberFilter(tier)}`);
		laneNode(testNode(JOINED_TIER, "-"), testCommand(candidate, [JOINED_TIER, "--tests-in-dir"].concat(filters)), testEnvironment);
	}
	const tierBinaries = new Map<string, LazyPath>();
	const tierBinary = (job: TestJob): LazyPath => {
		const made = tierBinaries.get(job.file);
		if (made != null) return made;
		const link = systemCommand(testCommand(candidate, [job.file, "--tests-in-dir", "--tests-no-exec"]), {
			env: withCandidateLibDir({ MSC: candidate }), inputs: sources, description: `the test binary of ${job.file}`, expectExitCode: 0,
			timeout: (laneLimit + 60) * 1000, maxRss: declaredRoom(`${testNode(job.file, "-")}.link`),
		});
		const check = inProcessTierCheck(job.file);
		if (check != null) link.addFileInput(check);
		const binary = link.addPrefixedOutputFileArg("--output=", `_test_${testNode(job.file, "-").substring("tests.".length)}`);
		tierBinaries.set(job.file, binary);
		return binary;
	};
	for (const job of testJobs(testShards)) {
		const name = testNode(job.file, job.shard);
		if (!wanted(name)) continue;
		if (job.shard != "-") {
			laneNode(name, [tierBinary(job), `--shard=${job.shard}`], testEnvironment);
			continue;
		}
		const node = laneNode(name, testCommand(candidate, tierArgs(job)), testEnvironment);
		const check = inProcessTierCheck(job.file);
		if (check != null) node.addFileInput(check);
	}
	for (let shard: int32 = 0; shard < guardShards; shard++) {
		lane(`guard.${shard}`, raiser.concat(["src/test/guard/run.ms"]), {
			MSC: candidate,
			GUARD_SHARD: `${shard}/${guardShards}`,
		});
	}
	const hcrShards = positiveOption(
		"hcrShards",
		"how many runners split the hot-reload tests between them",
		4,
	);
	const hcrIcOracle = option("hcrIcOracle", "0 leaves the IC oracle cases out of the hcr lane, as a land does when no incremental-compilation path asks for them", 1);
	for (let shard: int32 = 0; shard < hcrShards; shard++) {
		lane(`hcr.${shard}`, raiser.concat(["src/test/hcr/run.ms"]), {
			MSC: candidate,
			HCR_SHARD: `${shard}/${hcrShards}`,
			HCR_IC_ORACLE: `${hcrIcOracle}`,
		});
	}
	if (wanted("fmt")) {
		const runner = laneNode(
			"fmt.runner",
			[candidate, "build", "src/test/fmt/run.ms"],
		);
		const fmtRoots = option("fmtRoots", "the comma-separated .ms files the fmt lane formats, as a land gives when no formatter path changed; every root when unset", "");
		lane("fmt", [runner.addPrefixedOutputFileArg("--output=", "fmtRunner")], fmtRoots == "" ? {} : { MSFMT_ROOTS: fmtRoots });
	}
	lane("lsp", raiser.concat(["src/test/lsp/run.ms"]), testEnvironment);
	lane("cache", raiser.concat(["src/test/cache/run.ms", candidate]));
	for (const name of [
		"nativeBuildBoundary",
		"projectConfigCommands",
		"preludePackKey",
		"packageGitDeps",
	]) {
		lane(`boundary.${name}`, raiser.concat([`src/test/${name}.ms`, candidate]));
	}
	const cryptoSlow = option("cryptoSlow", "1 adds the crypto suite's slow cells", 0);
	const cryptoSuite: Arg[] = ["bash", "src/test/crypto/suite.sh"];
	if (cryptoSlow != 0) cryptoSuite.push("--slow");
	lane("crypto", cryptoSuite, testEnvironment);
	const wasmmixModes = option("wasmmixModes", "the space-separated wasmmix columns run at once: dev, release, danger", "dev");
	lane("wasmmix", ["bash", "tools/gate/wasmmixLane.sh"], { MSC: candidate, WASMMIX_MODES: wasmmixModes }, sources.concat([repoPath("tools/gate/wasmmixLane.sh")]));
	if (wanted("toolchain")) {
		const matrix = laneNode(
			"toolchain",
			[candidate, "run", "tools/managedToolchain/platformMatrix.ms", "gate"],
			testEnvironment,
			sources.concat([repoPath("tools/managedToolchain")]),
		);
		matrix.hasSideEffects = true;
	}
}
