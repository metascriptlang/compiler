import {
	Arg, BuildNode, Command, Executable, LazyPath, mscExe, runArtifact, step,
	systemCommand, test as runTest,
} from "std/build";
import { testJobs, tierArgs, TIERS } from "../gate/lanes";
import { msc } from "./compiler";
import { candidate, positiveOption } from "./laneGraph";
import { readAtRunTime, repoPath, sources } from "./paths";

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

export function tierNode(compiler: Executable, entry: LazyPath, args: string[], readAtRun: LazyPath[]): Command {
	const c = runTest({ entry, testsInDir: true, compiler, args });
	c.setEnvironmentVariable("MSC", compiler);
	for (const p of readAtRun) c.addFileInput(p);
	return c;
}

export const SLOW_TIERS = ["src/test/cSlow/index.ms", "src/test/handoffSlow/index.ms"];

export interface TierNode {
	file: string;
	node: BuildNode;
}

export function tierSteps(tiers: TierNode[], slowTiers: string[]): { tests: BuildNode; slowTests: BuildNode } {
	for (const file of slowTiers) {
		if (!tiers.some((tier: TierNode): boolean => tier.file == file)) throw new Error(`tierSteps: slow tier '${file}' is not a tier`);
	}
	const nodes = (slow: boolean): BuildNode[] =>
		tiers.filter((tier: TierNode): boolean => slowTiers.includes(tier.file) == slow).map((tier: TierNode): BuildNode => tier.node);
	return {
		tests: step({ description: "every tier index but the slow ones", inputs: nodes(false) }),
		slowTests: step({ description: "every slow tier index", inputs: nodes(true) }),
	};
}

const tiers: TierNode[] = [];
const readByTier = new Map<string, LazyPath[]>();
for (const tier of TIERS) readByTier.set(tier, readAtRunTime(TIERS, tier));
for (const job of testJobs(3)) {
	const args = tierArgs(job);
	const node = tierNode(msc, repoPath(job.file), args.slice(2), readByTier.get(job.file)!);
	node.describe(["tests", job.file].concat(args.slice(2)).join(" "));
	tiers.push({ file: job.file, node });
}
const steps = tierSteps(tiers, SLOW_TIERS);
export const tests = steps.tests;
export const slowTests = steps.slowTests;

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
