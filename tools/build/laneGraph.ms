import { Arg, Command, LazyPath, option, systemCommand, writeFiles } from "std/build";
import { msc } from "./compiler";
import { repoPath, sources } from "./paths";

const subject = option("subject", "the compiler the gate lanes test; the graph's own msc when unset", "");
export const candidate: Arg = subject == "" ? msc : repoPath(subject);
export const raiser: Arg[] = [candidate, "run", "--target=raiser"];
export const laneLimit = option("laneLimit", "seconds a gate lane may run before its process tree is killed", 5400);
export const laneRun = option("laneRun", "a name for this run of the lanes: a lane log is reused only by a build that gives the same name, by any build when unset", "");
const killItsWindowsProcessTrees = `if [ -r "/proc/$lane/winpid" ]; then for w in $(ps | awk -v g="$lane" '$1 !~ /^[0-9]+$/ { $1 = ""; $0 = $0 } $3 == g { print $4 }'); do taskkill //T //F //PID "$w" >/dev/null 2>&1; done; fi; `;
const withTrailer = 'limit=$1; shift; t0=$SECONDS; late=0; set -m; "$@" 2>&1 & lane=$!; set +m; while kill -0 "$lane" 2>/dev/null; do if [ $((SECONDS - t0)) -ge "$limit" ]; then late=1; ' + killItsWindowsProcessTrees + 'kill -KILL -- "-$lane" 2>/dev/null; break; fi; sleep 0.2; done; wait "$lane" 2>/dev/null; rc=$?; kill -KILL -- "-$lane" 2>/dev/null; [ $late = 0 ] || printf "\\nTIMEOUT after %ss, process tree killed\\n" "$limit"; printf "\\nSECS=%d\\nRC=%d\\nEND\\n" $((SECONDS - t0)) $rc';

const testMode = option("testMode", "how the test lanes build their test binaries: release (-O2 without LTO) or debug (-O0 with UB checks, which the release ladder runs)", "release");
export const testModeFlags: string[] = testModeFlagsOf(testMode);
function testModeFlagsOf(mode: string): string[] {
	if (mode == "release") return ["--release", "--lto=off"];
	if (mode == "debug") return [];
	throw new Error(`-DtestMode=${mode}: a test lane builds its binaries as release or debug`);
}

const selected = option("lanes", "the gate lanes to run, comma-separated; every lane when unset", "");
export const lanes = writeFiles();
const noColourVariable = ["suite", "tests", "fmt", "cache", "crypto", "tools"];

export function wanted(name: string): boolean {
	const names = selected.split(",");
	return selected == "" || names.includes(name) || names.includes(name.split(".")[0]);
}

const testsLaneMeasuredPeak = 6728 * 1024 * 1024;
function roomOverTheMeasuredPeak(lane: string): number {
	return lane == "suite" ? 8e9 : lane == "tests" ? Math.ceil(testsLaneMeasuredPeak * 1.15) : 0;
}

export function bounded(
	lane: string,
	description: string,
	command: Arg[],
	env: Record<string, Arg>,
	inputs: LazyPath[],
	limit: number = laneLimit,
): Command {
	const colour: Arg[] = noColourVariable.includes(lane) ? ["-u", "NO_COLOR"] : ["NO_COLOR=1"];
	if (laneRun != "") colour.push(`LANE_RUN=${laneRun}`);
	const argv: Arg[] = ["bash", "-c", withTrailer, lane, `${limit}`, "env", "-u", "FORCE_COLOR"];
	return systemCommand(argv.concat(colour).concat(command), {
		env, inputs, description, timeout: (limit + 60) * 1000, maxRss: roomOverTheMeasuredPeak(lane),
	});
}

export function laneNode(
	name: string,
	command: Arg[],
	env: Record<string, Arg> = {},
	inputs: LazyPath[] = sources,
): Command {
	const node = bounded(name.split(".")[0], `lane ${name}`, command, env, inputs);
	lanes.addCopyFile(node.captureStdOut(), `${name}.log`);
	return node;
}

export function lane(
	name: string,
	command: Arg[],
	env: Record<string, Arg> = {},
	inputs: LazyPath[] = sources,
): void {
	if (wanted(name)) laneNode(name, command, env, inputs);
}
