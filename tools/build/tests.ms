import {
	BuildNode, Command, executable, mscExe, runArtifact, step,
	systemCommand,
} from "std/build";
import { msc } from "./compiler";
import { positiveOption } from "./laneGraph";
import { repoPath, sources } from "./paths";

export const test = runArtifact(msc, ["test"], { expectExitCode: 0, inputs: sources });
export const suite = runArtifact(msc, ["test", "src/index.ms"], {
	expectExitCode: 0,
	inputs: sources,
});

function tier(entry: string, args: string[] = []): Command {
	return runArtifact(msc, ["test", entry, "--tests-in-dir"].concat(args), {
		env: { MSC: msc },
		expectExitCode: 0,
		inputs: sources,
		description: ["tests", entry].concat(args).join(" "),
	});
}

const tiers: BuildNode[] = ["js", "handoff", "checker3pass", "lang", "fmt", "crypto"]
	.map((name: string): BuildNode => tier(`src/test/${name}/index.ms`));
tiers.push(tier("src/test/helpers.ms"));
for (let i = 0; i < 3; i++) tiers.push(tier("src/test/c/index.ms", [`--tests-shard=${i}/3`]));
export const tests = step({ description: "every tier index", inputs: tiers });

export const corpusRunner = executable({ entry: repoPath("src/test/corpus/run.ms") });
export const corpus = runArtifact(corpusRunner, [], { env: { MSC: msc } });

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
