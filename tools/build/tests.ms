import {
	Arg, BuildNode, Command, Executable, LazyPath, mscExe, runArtifact, step,
	systemCommand, test as runTest,
} from "std/build";
import { testJobs, tierArgs, TIERS } from "../gate/lanes";
import { msc } from "./compiler";
import { candidate, positiveOption } from "./laneGraph";
import { needsCandidate, TIER_SUBJECTS } from "./tierSubjects";
import { readAtRunTime, repoPath, runsAtRoot, sources } from "./paths";

export const test = runArtifact(msc, ["test"], { expectExitCode: 0, inputs: sources });
export function suiteCommand(compiler: Arg, flags: string[] = []): Arg[] {
	const command: Arg[] = [compiler, "test"];
	for (const flag of flags) command.push(flag);
	command.push("src/index.ms");
	return command;
}

export const suite = systemCommand(suiteCommand(candidate), {
	env: { MSC: candidate },
	expectExitCode: 0,
	inputs: sources,
});

export function tierNode(compiler: Executable | null, entry: LazyPath, args: string[], readAtRun: LazyPath[]): Command {
	const c = runTest(compiler == null ? { entry, testsInDir: true, args } : { entry, testsInDir: true, compiler, args });
	if (compiler != null) c.setEnvironmentVariable("MSC", compiler);
	for (const p of readAtRun) c.addFileInput(p);
	return c;
}

export const SLOW_TIERS = ["src/test/cSlow/index.ms", "src/test/handoffSlow/index.ms"];

export interface TierNode {
	file: string;
	node: BuildNode;
}

export function tierStep(tiers: TierNode[], slowTiers: string[], slow: boolean): BuildNode {
	for (const file of slowTiers) {
		if (!tiers.some((tier: TierNode): boolean => tier.file == file)) throw new Error(`tierStep: slow tier '${file}' is not a tier`);
	}
	return step({
		description: slow ? "every slow tier index" : "every tier index but the slow ones",
		inputs: tiers.filter((tier: TierNode): boolean => slowTiers.includes(tier.file) == slow).map((tier: TierNode): BuildNode => tier.node),
	});
}

const tiers: TierNode[] = [];
const readByTier = new Map<string, LazyPath[]>();
for (const tier of TIERS) readByTier.set(tier, readAtRunTime(TIERS, tier));
for (const job of testJobs(3)) {
	const args = tierArgs(job);
	const node = tierNode(needsCandidate(TIERS, TIER_SUBJECTS, job.file) || !runsAtRoot(mscExe()) ? msc : null, repoPath(job.file), args.slice(2), readByTier.get(job.file)!);
	node.describe(["tests", job.file].concat(args.slice(2)).join(" "));
	tiers.push({ file: job.file, node });
}
export const tests = tierStep(tiers, SLOW_TIERS, false);
export const slowTests = tierStep(tiers, SLOW_TIERS, true);

export const guardShards = positiveOption(
	"guardShards",
	"how many runners split the guards between them",
	8,
);
const shards: BuildNode[] = [];
for (let i: int32 = 0; i < guardShards; i++) {
	shards.push(systemCommand([mscExe(), "run", "--target=raiser", "src/test/guard/run.ms"], {
		env: { MSC: msc, GUARD_SHARD: `${i}/${guardShards}` },
	}));
}
export const guard = step({ description: "every lifecycle guard", inputs: shards });
export const fmt = runArtifact(msc, ["run", "src/test/fmt/run.ms"]);
export const lsp = runArtifact(msc, ["run", "--target=raiser", "src/test/lsp/run.ms"], { env: { MSC: msc } });
