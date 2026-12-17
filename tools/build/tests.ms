import {
	Arg, BuildNode, Command, Executable, LazyPath, mscExe, runArtifact, step,
	systemCommand, test as runTest,
} from "std/build";
import { CORE_TIERS, fullTier, SLOW_TIERS, TestJob, testJobs, testNode, TIERS } from "../gate/lanes";
import { msc } from "./compiler";
import { candidate, positiveOption, withCandidateLibDir } from "./laneGraph";
import { needsCandidate, SPAWNS_A_COMPILER, TIER_SUBJECTS } from "./tierSubjects";
import { readAtRunTime, repoPath, runsAtRoot, sources, treeLibDir } from "./paths";

export const test = runArtifact(msc, ["test"], { expectExitCode: 0, inputs: sources, env: { MSC_LIB_DIR: treeLibDir } });
export function suiteCommand(compiler: Arg, flags: string[] = []): Arg[] {
	const command: Arg[] = [compiler, "test"];
	for (const flag of flags) command.push(flag);
	command.push("src/index.ms");
	return command;
}

export const suite = systemCommand(suiteCommand(candidate), {
	env: withCandidateLibDir({ MSC: candidate }),
	expectExitCode: 0,
	inputs: sources,
});

export function tierNode(compiler: Executable | null, entry: LazyPath, args: string[], readAtRun: LazyPath[]): Command {
	const c = runTest(compiler == null ? { entry, testsInDir: true, args } : { entry, testsInDir: true, compiler, args });
	if (compiler != null) {
		c.setEnvironmentVariable("MSC", compiler);
		c.setEnvironmentVariable("MSC_LIB_DIR", treeLibDir);
	}
	for (const p of readAtRun) c.addFileInput(p);
	return c;
}

export interface ShardedTierNodes {
	link: Command;
	runs: Command[];
}

export function tierShards(compiler: Executable | null, entry: LazyPath, shards: string[], readAtRun: LazyPath[], name: string): ShardedTierNodes {
	const link = tierNode(compiler, entry, ["--tests-no-exec"], []);
	const binary = link.addPrefixedOutputFileArg("--output=", `_test_${name}`);
	const runs = shards.map((shard: string): Command => {
		const run = systemCommand([binary, `--shard=${shard}`], { expectExitCode: 0, env: compiler == null ? {} : { MSC: compiler, MSC_LIB_DIR: treeLibDir } });
		for (const p of readAtRun) run.addFileInput(p);
		return run;
	});
	return { link, runs };
}


const refusesASpawner = 'hits=$(grep -rlE "$1" "$2"); [ -z "$hits" ] || { printf "FAIL the running compiler compiles %s, where these spawn a compiler: %s\\n" "$2" "$(echo $hits)"; exit 1; }';

export function spawnsNoCompiler(directory: LazyPath): Command {
	return systemCommand(["bash", "-c", refusesASpawner, "tier", SPAWNS_A_COMPILER, directory], {
		inputs: [directory],
		description: `no spawner of a compiler under ${directory.sub}`,
		expectExitCode: 0,
	});
}

const checkedDirectories = new Map<string, LazyPath>();
export function inProcessTierCheck(tier: string): LazyPath | null {
	if (needsCandidate(TIERS, TIER_SUBJECTS, tier) || !(tier.endsWith("/index.ms") || tier.endsWith("/core.ms"))) return null;
	const directory = tier.substring(0, tier.lastIndexOf("/"));
	const made = checkedDirectories.get(directory) ?? spawnsNoCompiler(repoPath(directory)).captureStdOut();
	checkedDirectories.set(directory, made);
	return made;
}

export interface TierNode {
	file: string;
	node: BuildNode;
}

export function tierStep(tiers: TierNode[], listed: string[], inList: boolean, description: string = inList ? "every listed tier index" : "every tier index but the listed ones"): BuildNode {
	for (const file of listed) {
		if (!tiers.some((tier: TierNode): boolean => tier.file == file)) throw new Error(`tierStep: listed tier '${file}' is not a tier`);
	}
	return step({
		description,
		inputs: tiers.filter((tier: TierNode): boolean => listed.includes(tier.file) == inList).map((tier: TierNode): BuildNode => tier.node),
	});
}

const tiers: TierNode[] = [];
const indexTiers = TIERS.filter((tier: string): boolean => !CORE_TIERS.includes(tier));
const readByTier = new Map<string, LazyPath[]>();
for (const tier of TIERS) readByTier.set(tier, readAtRunTime(indexTiers, CORE_TIERS.includes(tier) ? fullTier(tier) : tier));
const jobs = testJobs(0);
for (const file of TIERS) {
	const compiler = needsCandidate(TIERS, TIER_SUBJECTS, file) || !runsAtRoot(mscExe()) ? msc : null;
	const check = inProcessTierCheck(file);
	const shards = jobs.filter((job: TestJob): boolean => job.file == file && job.shard != "-").map((job: TestJob): string => job.shard);
	if (shards.length == 0) {
		const node = tierNode(compiler, repoPath(file), [], readByTier.get(file)!);
		node.describe(`tests ${file}`);
		if (check != null) node.addFileInput(check);
		tiers.push({ file, node });
		continue;
	}
	const sharded = tierShards(compiler, repoPath(file), shards, readByTier.get(file)!, testNode(file, "-").substring("tests.".length));
	sharded.link.describe(`the test binary of ${file}`);
	if (check != null) sharded.link.addFileInput(check);
	for (let i = 0; i < shards.length; i++) {
		sharded.runs[i].describe(`tests ${file} --shard=${shards[i]}`);
		tiers.push({ file, node: sharded.runs[i] });
	}
}
export const tests = tierStep(tiers, SLOW_TIERS.concat(CORE_TIERS), false, "every tier index but the slow ones and the cores");
export const slowTests = tierStep(tiers, SLOW_TIERS, true, "every slow tier index");
export const coreTests = tierStep(tiers, CORE_TIERS, true, "every core index: what a land gate runs of the tiers that have one");

export const guardShards = positiveOption(
	"guardShards",
	"how many runners split the guards between them",
	8,
);
const shards: BuildNode[] = [];
for (let i: int32 = 0; i < guardShards; i++) {
	shards.push(systemCommand([mscExe(), "run", "--target=raiser", "src/test/guard/run.ms"], {
		env: { MSC: msc, GUARD_SHARD: `${i}/${guardShards}`, MSC_LIB_DIR: treeLibDir },
	}));
}
export const guard = step({ description: "every lifecycle guard", inputs: shards });
export const fmt = runArtifact(msc, ["run", "src/test/fmt/run.ms"], { env: { MSC_LIB_DIR: treeLibDir } });
export const lsp = runArtifact(msc, ["run", "--target=raiser", "src/test/lsp/run.ms"], { env: { MSC: msc, MSC_LIB_DIR: treeLibDir } });
