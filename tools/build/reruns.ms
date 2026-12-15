import { Arg, Command, executable, LazyPath, mscExe, option, systemCommand, UpdateSourceFiles, updateSourceFiles } from "std/build";
import { bounded, candidate, laneLimit, laneRun, positiveOption, raiser, testModeFlags, withCandidateLibDir } from "./laneGraph";
import { repoPath, sources } from "./paths";
import { corpusEnvironment, corpusRunner } from "./corpus";

const eachFile = `r=0; for file in "\${@:2}"; do "$1" test --time ${testModeFlags.join(" ")} "$file" --tests-in-dir || r=1; done; exit $r`;
// an hcr case reruns alone; an IC check and case (`lowered: overrideInImporter (danger)`) reruns through the IC runner in
// seconds, and names itself only when that runner reached its summary, so a run that ended early counts as no finished run
const eachHcrTest = 'r=0; for name in "${@:2}"; do case $name in hcr*) HCR_ONLY=$name "$1" run --target=raiser src/test/hcr/run.ms || r=1 ;; *) c=${name#*: }; out=$(IC_ONLY="${name%%: *},${c% (danger)}" "$1" run --target=raiser src/test/ic/run.ms 2>&1); rc=$?; printf "%s\\n" "$out"; case $out in *"ic: "*" passed"*) printf "ran %s\\n" "$name" ;; esac; [ $rc = 0 ] || r=1 ;; esac; done; exit $r';
const keepingTheSanLanesThreadedList = 'list=out/corpus/threaded.txt; [ ! -f $list ] || cp -p $list $list.lane; "$@"; r=$?; [ ! -f $list.lane ] || mv -f $list.lane $list; exit $r';
const baseRunner = executable({ entry: repoPath("tools/build/baseReruns.ms") });
const inMainsCheckout = 'base=$1; builder=$2; helper=$3; case $builder in *.exe|*.EXE) name=msc.exe ;; *) name=msc ;; esac; shift 3; d=out/gate-main; if [ ! -e $d/.git ] || [ "$(git -C $d rev-parse HEAD)" != "$base" ]; then git worktree remove --force $d 2>/dev/null; rm -rf $d; git worktree prune; git worktree add -q -f --detach $d "$base" && mkdir -p $d/vendor && (cd vendor && tar cf - --exclude=.git .) | (cd $d/vendor && tar xf -) || exit 1; fi; cp -p "$builder" "$d/$name" && rm -rf $d/out/reruns && cd $d && exec "$helper" "$PWD" "$PWD/$name" "" "$@"';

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

function rerunEnv(
	lane: string,
	subjects: string[],
	run: int32,
): Record<string, Arg> {
	const only = subjects.join(",");
	if (lane == "corpus" || lane == "san" || lane == "tsan") {
		const env = corpusEnvironment(lane, only);
		env.set("GATE_RERUN", `${run}`);
		env.set("MSCORPUS_CELL_TIMEOUT_MS", "120000");
		return env;
	}
	const env: Record<string, Arg> = {
		MSC: lane == "suite" ? mscExe() : candidate,
		GATE_RERUN: `${run}`,
	};
	if (lane == "guard") env.set("GUARD_ONLY", only);
	if (lane == "wasmmix") env.set("WASMMIX_ONLY", only);
	return env;
}

export function makeSanPrereq(command: Arg[], env: Record<string, Arg>, inputs: LazyPath[]): Command {
	return systemCommand(command, {
		env: withCandidateLibDir(env),
		inputs,
		description: "tsan prereq",
		timeout: (laneLimit + 60) * 1000,
		expectExitCode: 0,
	});
}

export function makeReruns(): UpdateSourceFiles {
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
			const prereqEnv = rerunEnv("san", subjects, 0);
			if (laneRun != "") prereqEnv.set("LANE_RUN", laneRun);
			sanListArg = makeSanPrereq([corpusRunner], prereqEnv, sources.concat(earlierRun))
				.addOutputFileArg("threaded.txt");
		}
		for (let index: int32 = 0; index < rerunCount; index++) {
			const run = index + 1;
			const cmd: Arg[] = sanListArg != null ? [corpusRunner, sanListArg] : rerunCommand(lane, subjects);
			const node = bounded(lane, `rerun ${lane} ${run}`, cmd, rerunEnv(lane, subjects, run), sources.concat(earlierRun));
			earlierRun = [node.captureStdOut()];
			reruns.addCopyFileToSource(earlierRun[0], repoPath(`out/reruns/${lane}.${run}.log`));
		}
	}
	return reruns;
}
