import {
	Arg, BuildNode, mscExe, runArtifact, step,
	systemCommand,
} from "std/build";
import { testJobs, tierArgs } from "../gate/lanes";
import { msc } from "./compiler";
import { candidate, positiveOption } from "./laneGraph";
import { sources } from "./paths";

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

const tiers: BuildNode[] = [];
for (const job of testJobs(3)) {
	const args = tierArgs(job);
	tiers.push(runArtifact(msc, ["test"].concat(args), {
		env: { MSC: msc },
		expectExitCode: 0,
		inputs: sources,
		description: ["tests", job.file].concat(args.slice(2)).join(" "),
	}));
}
export const tests = step({ description: "every tier index", inputs: tiers });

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
