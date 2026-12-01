import { Arg, Command, executable, LazyPath, mscExe, option, systemCommand, UpdateSourceFiles, updateSourceFiles } from "std/build";
import { bounded, candidate, laneLimit, laneRun, positiveOption, raiser, testModeFlags } from "./laneGraph";
import { repoPath, sources } from "./paths";
import { corpusRunner } from "./tests";

const eachFile = `r=0; for file in "\${@:2}"; do "$1" test --time ${testModeFlags.join(" ")} "$file" --tests-in-dir || r=1; done; exit $r`;
const eachHcrTest = 'r=0; for name in "${@:2}"; do HCR_ONLY=$name "$1" run --target=raiser src/test/hcr/run.ms || r=1; done; exit $r';
const keepingTheSanLanesThreadedList = 'list=out/corpus/threaded.txt; [ ! -f $list ] || cp -p $list $list.lane; "$@"; r=$?; [ ! -f $list.lane ] || mv -f $list.lane $list; exit $r';
const baseRunner = executable({ entry: repoPath("tools/build/baseReruns.ms") });
const inMainsCheckout = 'base=$1; builder=$2; helper=$3; shift 3; d=out/gate-main; if [ ! -e $d/.git ] || [ "$(git -C $d rev-parse HEAD)" != "$base" ]; then git worktree remove --force $d 2>/dev/null; rm -rf $d; git worktree prune; git worktree add -q -f --detach $d "$base" && mkdir -p $d/vendor && (cd vendor && tar cf - --exclude=.git .) | (cd $d/vendor && tar xf -) || exit 1; fi; cp -p "$builder" "$d/${builder##*/}" && rm -rf $d/out/reruns && cd $d && exec "$helper" "$PWD" "$PWD/${builder##*/}" "" "$@"';

function rerunCommand(lane: string, subjects: string[]): Arg[] {
	const perSubject: Arg[] = ["bash", "-c", lane == "hcr" ? eachHcrTest : eachFile, lane, lane == "suite" ? mscExe() : candidate];
	for (const subject of subjects) perSubject.push(subject);
	if (lane == "tests" || lane == "suite" || lane == "hcr") return perSubject;
	if (lane == "guard" || lane == "lsp") return raiser.concat([`src/test/${lane}/run.ms`]);
	if (lane == "wasmmix") return ["bash", "tools/gate/wasmmixLane.sh"];
	if (lane == "corpus" || lane == "tsan") return [corpusRunner];
	if (lane == "san") return ["bash", "-c", keepingTheSanLanesThreadedList, lane, corpusRunner];
	throw new Error(`rerun: '${lane}' is not a lane whose reds run again (corpus, san, tsan, guard, hcr, lsp, tests, suite, wasmmix)`);
}

function rerunEnv(lane: string, subjects: string[], run: number, corpusRaiser: number): Record<string, Arg> {
	const env: Record<string, Arg> = { MSC: lane == "suite" ? mscExe() : candidate, GATE_RERUN: `${run}` };
	if (lane == "guard") env.set("GUARD_ONLY", subjects.join(","));
	if (lane == "wasmmix") env.set("WASMMIX_ONLY", subjects.join(","));
	if (lane != "corpus" && lane != "san" && lane != "tsan") return env;
	env.set("MSCORPUS_ONLY", subjects.join(","));
	env.set("MSCORPUS_CELL_TIMEOUT_MS", "120000");
	if (lane != "corpus" || corpusRaiser != 0) env.set(lane == "corpus" ? "MSCORPUS_RAISER" : lane == "san" ? "MSCORPUS_SAN" : "MSCORPUS_TSAN", "1");
	return env;
}

export function makeSanPrereq(command: Arg[], env: Record<string, Arg>, inputs: LazyPath[]): Command {
	return systemCommand(command, {
		env,
		inputs,
		description: "tsan prereq",
		timeout: (laneLimit + 60) * 1000,
		expectExitCode: 0,
	});
}

export function makeReruns(corpusRaiser: number): UpdateSourceFiles {
	const rerun = option("rerun", "the new reds a gate runs again, as <lane>=<subject>,<subject>;<lane>=<subject>", "");
	const rerunCount = positiveOption(
		"rerunCount",
		"how many times each of them runs, one after another",
		3,
	);
	const reruns = updateSourceFiles();
	const rerunBase = option("rerunBase", "the commit of main that runs the same reruns, in a checkout of it at out/gate-main", "");
	const rerunSpecs = rerun.split(";").filter((s: string): boolean => s != "");
	if (rerunSpecs.length > 0 && rerunBase != "") {
		const sameReruns: Arg[] = ["bash", "-c", inMainsCheckout, "main", rerunBase, mscExe(), baseRunner, rerun, `${rerunCount}`, `${laneLimit}`];
		const limit = 1800 + (laneLimit as float64) * rerunCount * rerunSpecs.length;
		const main = bounded("main", "rerun on main", sameReruns, {}, [], limit);
		main.hasSideEffects = true;
		reruns.addCopyFileToSource(main.captureStdOut(), repoPath("out/reruns/main.log"));
	}
	let earlierRun: LazyPath[] = [];
	for (const spec of rerunSpecs) {
		const lane = spec.split("=")[0];
		const subjects = spec.substring(lane.length + 1).split(",").filter((s: string): boolean => s != "");
		if (subjects.length == 0) throw new Error(`rerun: '${spec}' names no subject after <lane>=`);
		let sanListArg: LazyPath | null = null;
		if (lane == "tsan") {
			const prereqEnv = rerunEnv("san", subjects, 0, 0);
			if (laneRun != "") prereqEnv.set("LANE_RUN", laneRun);
			sanListArg = makeSanPrereq([corpusRunner], prereqEnv, sources.concat(earlierRun))
				.addOutputFileArg("threaded.txt");
		}
		for (let run = 1; run <= rerunCount; run++) {
			const cmd: Arg[] = sanListArg != null ? [corpusRunner, sanListArg] : rerunCommand(lane, subjects);
			const node = bounded(lane, `rerun ${lane} ${run}`, cmd, rerunEnv(lane, subjects, run, corpusRaiser), sources.concat(earlierRun));
			earlierRun = [node.captureStdOut()];
			reruns.addCopyFileToSource(earlierRun[0], repoPath(`out/reruns/${lane}.${run}.log`));
		}
	}
	return reruns;
}
