import { Arg, LazyPath, mscExe, option, UpdateSourceFiles, updateSourceFiles } from "std/build";
import { bounded, candidate, laneLimit, positiveOption, raiser, testModeFlags } from "./laneGraph";
import { repoPath, sources } from "./paths";
import { corpusRunner } from "./tests";

const eachFile = `r=0; for file in "\${@:2}"; do "$1" test --time ${testModeFlags.join(" ")} "$file" --tests-in-dir || r=1; done; exit $r`;
const eachHcrTest = 'r=0; for name in "${@:2}"; do HCR_ONLY=$name "$1" run --target=raiser src/test/hcr/run.ms || r=1; done; exit $r';
const keepingTheSanLanesThreadedList = 'list=out/corpus/threaded.txt; [ ! -f $list ] || cp -p $list $list.lane; "$@"; r=$?; [ ! -f $list.lane ] || mv -f $list.lane $list; exit $r';
const inMainsCheckout = 'base=$1; builder=$2; shift 2; d=out/gate-main; if [ ! -e $d/.git ] || [ "$(git -C $d rev-parse HEAD)" != "$base" ]; then git worktree remove --force $d 2>/dev/null; rm -rf $d; git worktree prune; git worktree add -q -f --detach $d "$base" && mkdir -p $d/vendor && (cd vendor && tar cf - --exclude=.git .) | (cd $d/vendor && tar xf -) || exit 1; fi; cp -p "$builder" "$d/${builder##*/}" && rm -rf $d/out/reruns; tsancsv=; for a in "$@"; do case "$a" in -Drerun=*) rr="${a#-Drerun=}"; while [ -n "$rr" ]; do s="${rr%%;*}"; rr="${rr#"$s"}"; rr="${rr#;}"; case "$s" in tsan=*) tsancsv="${tsancsv:+$tsancsv,}${s#tsan=}";; esac; done;; esac; done; [ -z "$tsancsv" ] || { mkdir -p "$d/out/corpus" && (cd "$d" && MSCORPUS_SAN=1 MSCORPUS_ONLY="$tsancsv" "./${builder##*/}" run src/test/corpus/run.ms) || exit; }; cd $d && exec "./${builder##*/}" build "$@" reruns';

function rerunCommand(lane: string, subjects: string[]): Arg[] {
	const perSubject: Arg[] = ["bash", "-c", lane == "hcr" ? eachHcrTest : eachFile, lane, lane == "suite" ? mscExe() : candidate];
	for (const subject of subjects) perSubject.push(subject);
	if (lane == "tests" || lane == "suite" || lane == "hcr") return perSubject;
	if (lane == "guard" || lane == "lsp") return raiser.concat([`src/test/${lane}/run.ms`]);
	if (lane == "corpus" || lane == "tsan") return [corpusRunner];
	if (lane == "san") return ["bash", "-c", keepingTheSanLanesThreadedList, lane, corpusRunner];
	throw new Error(`rerun: '${lane}' is not a lane whose reds run again (corpus, san, tsan, guard, hcr, lsp, tests, suite)`);
}

function rerunEnv(lane: string, subjects: string[], run: number, corpusRaiser: number): Record<string, Arg> {
	const env: Record<string, Arg> = { MSC: lane == "suite" ? mscExe() : candidate, GATE_RERUN: `${run}` };
	if (lane == "guard") env.set("GUARD_ONLY", subjects.join(","));
	if (lane != "corpus" && lane != "san" && lane != "tsan") return env;
	env.set("MSCORPUS_ONLY", subjects.join(","));
	env.set("MSCORPUS_CELL_TIMEOUT_MS", "120000");
	if (lane != "corpus" || corpusRaiser != 0) env.set(lane == "corpus" ? "MSCORPUS_RAISER" : lane == "san" ? "MSCORPUS_SAN" : "MSCORPUS_TSAN", "1");
	return env;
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
		const sameReruns: Arg[] = ["bash", "-c", inMainsCheckout, "main", rerunBase, mscExe(), "--colors=off", `-Drerun=${rerun}`, `-DrerunCount=${rerunCount}`, `-DlaneLimit=${laneLimit}`];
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
		if (lane == "tsan") {
			const sanPrereq = bounded("tsan", "rerun tsan prereq",
				[corpusRunner],
				rerunEnv("san", subjects, 0, 0),
				sources.concat(earlierRun));
			const narrowList = sanPrereq.addOutputFileArg("threaded.txt");
			reruns.addCopyFileToSource(narrowList, repoPath("out/reruns/tsan.list"));
			let tsanEarlier: LazyPath[] = [narrowList];
			for (let run = 1; run <= rerunCount; run++) {
				const node = bounded("tsan", `rerun tsan ${run}`,
					[corpusRunner, narrowList],
					rerunEnv("tsan", subjects, run, corpusRaiser),
					sources.concat(tsanEarlier));
				tsanEarlier = [node.captureStdOut()];
				reruns.addCopyFileToSource(tsanEarlier[0], repoPath(`out/reruns/tsan.${run}.log`));
			}
			earlierRun = tsanEarlier;
		} else {
			for (let run = 1; run <= rerunCount; run++) {
				const node = bounded(lane, `rerun ${lane} ${run}`, rerunCommand(lane, subjects), rerunEnv(lane, subjects, run, corpusRaiser), sources.concat(earlierRun));
				earlierRun = [node.captureStdOut()];
				reruns.addCopyFileToSource(earlierRun[0], repoPath(`out/reruns/${lane}.${run}.log`));
			}
		}
	}
	return reruns;
}
