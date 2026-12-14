import {
	Arg, executable, option, runArtifact, updateSourceFiles,
} from "std/build";
import { candidate, lane, laneNode, lanes, wanted, withCandidateLibDir } from "./laneGraph";
import { repoPath } from "./paths";

export const corpusRunner = executable({
	entry: repoPath("src/test/corpus/run.ms"),
});
export const corpus = runArtifact(corpusRunner, [], { env: withCandidateLibDir({ MSC: candidate }) });
const corpusRaiser = option(
	"corpusRaiser", "0 skips the corpus Raiser cells", 1,
);

export function corpusEnvironment(
	cell: string,
	only: string,
): Record<string, Arg> {
	const env: Record<string, Arg> = { MSC: candidate };
	match (cell) {
		"corpus" => { if (corpusRaiser != 0) env.set("MSCORPUS_RAISER", "1"); },
		"san" => { env.set("MSCORPUS_SAN", "1"); },
		"tsan" => { env.set("MSCORPUS_TSAN", "1"); },
		_ => { throw new Error(`not a corpus lane: '${cell}'`); },
	}
	if (only != "") env.set("MSCORPUS_ONLY", only);
	return env;
}

export function addCorpusLanes(): void {
	const only = option(
		"corpusOnly",
		"comma-separated corpus, SAN and TSan programs; all when unset",
		"",
	);
	lane("corpus", [corpusRunner], corpusEnvironment("corpus", only));
	const published = repoPath("out/corpus/threaded.txt");
	let threadedList = published;
	if (wanted("san")) {
		const san = laneNode("san", [corpusRunner], corpusEnvironment("san", only));
		threadedList = san.addOutputFileArg("threaded.txt");
		const publish = updateSourceFiles();
		publish.addCopyFileToSource(threadedList, published);
		lanes.deps.push(publish);
	}
	lane("tsan", [corpusRunner, threadedList], corpusEnvironment("tsan", only));
}
