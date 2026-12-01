import { Arg, mscExe, option, updateSourceFiles } from "std/build";
import { bootstrapCommand, msc, stage2, stage3 } from "./compiler";
import {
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
} from "./laneGraph";
import { repoPath } from "./paths";
import { corpusRunner, guardShards } from "./tests";

function addBuildLane(): void {
	const check = bootstrapCommand(
		[msc, stage2, stage3],
		laneLimit * 1000.0,
		laneRun,
	);
	addLaneLog("build", check);
	lanes.addCopyFile(check.addOutputFileArg("msc"), "candidate");
}

function testCommand(compiler: Arg, args: Arg[]): Arg[] {
	const command: Arg[] = [compiler, "test", "--time"];
	for (const flag of testModeFlags) command.push(flag);
	for (const arg of args) command.push(arg);
	return command;
}

export function addGateLanes(): number {
	if (wanted("build")) addBuildLane();
	const testEnvironment: Record<string, Arg> = { MSC: candidate };
	lane("suite", testCommand(mscExe(), ["src/index.ms"]), { MSC: mscExe() });
	const testShards = positiveOption(
		"testShards",
		"how many runs split the C tier between them; 1 runs it whole",
		3,
	);
	const wholeTiers = ["js", "handoff", "checker3pass", "lang", "fmt", "crypto"];
	if (testShards == 1) wholeTiers.push("c");
	for (const name of wholeTiers) {
		lane(`tests.${name}`, testCommand(candidate, [`src/test/${name}/index.ms`, "--tests-in-dir"]), testEnvironment);
	}
	lane("tests.helpers", testCommand(candidate, ["src/test/helpers.ms", "--tests-in-dir"]), testEnvironment);
	for (let i = 0; i < testShards && testShards > 1; i++) {
		lane(`tests.c${i}`, testCommand(candidate, ["src/test/c/index.ms", "--tests-in-dir", `--tests-shard=${i}/${testShards}`]), testEnvironment);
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
	for (let shard: int32 = 0; shard < hcrShards; shard++) {
		lane(`hcr.${shard}`, raiser.concat(["src/test/hcr/run.ms"]), {
			MSC: candidate,
			HCR_SHARD: `${shard}/${hcrShards}`,
		});
	}
	if (wanted("fmt")) {
		const runner = laneNode(
			"fmt.runner",
			[candidate, "build", "src/test/fmt/run.ms"],
		);
		lane("fmt", [runner.addPrefixedOutputFileArg("--output=", "fmtRunner")]);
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
	const corpusOnly = option(
		"corpusOnly",
		"comma-separated corpus, SAN and TSan programs; all when unset",
		"",
	);
	const corpusRaiser = option("corpusRaiser", "0 skips the corpus Raiser cells", 1);
	lane(
		"corpus",
		[corpusRunner],
		corpusEnv(corpusRaiser != 0 ? "MSCORPUS_RAISER" : "", corpusOnly),
	);
	addSanLanes(corpusOnly);
	const cryptoSlow = option("cryptoSlow", "1 adds the crypto suite's slow cells", 0);
	const cryptoSuite: Arg[] = ["bash", "src/test/crypto/suite.sh"];
	if (cryptoSlow != 0) cryptoSuite.push("--slow");
	lane("crypto", cryptoSuite, testEnvironment);
	lane("wasmmix", ["bash", "tools/gate/wasmmixLane.sh"], testEnvironment);
	return corpusRaiser;
}

function addSanLanes(corpusOnly: string): void {
	const published = repoPath("out/corpus/threaded.txt");
	let threadedList = published;
	if (wanted("san")) {
		const env = corpusEnv("MSCORPUS_SAN", corpusOnly);
		const san = laneNode("san", [corpusRunner], env);
		threadedList = san.addOutputFileArg("threaded.txt");
		const publish = updateSourceFiles();
		publish.addCopyFileToSource(threadedList, published);
		lanes.deps.push(publish);
	}
	lane(
		"tsan",
		[corpusRunner, threadedList],
		corpusEnv("MSCORPUS_TSAN", corpusOnly),
	);
}

function corpusEnv(cells: string, corpusOnly: string): Record<string, Arg> {
	const env: Record<string, Arg> = { MSC: candidate };
	if (cells != "") env.set(cells, "1");
	if (corpusOnly != "") env.set("MSCORPUS_ONLY", corpusOnly);
	return env;
}
