import { Arg, Command, LazyPath, option, systemCommand, writeFiles } from "std/build";
import { roomOverTheMeasuredPeak } from "../gate/lanes";
import { msc } from "./compiler";
import { repoPath, sources, treeLibDir } from "./paths";

const subject = option("subject", "the compiler the gate lanes and standalone suite and corpus test; the graph's own msc when unset", "");
export const candidate: Arg = subject == "" ? msc : repoPath(subject);
export const raiser: Arg[] = [candidate, "run", "--target=raiser"];

export function withCandidateLibDir(env: Record<string, Arg>): Record<string, Arg> {
	if (subject == "") env.set("MSC_LIB_DIR", treeLibDir);
	return env;
}
export const laneLimit = positiveOption(
	"laneLimit",
	"seconds a gate lane may run before it is killed",
	5400,
);
const gateRoomMib = option("gateRoomMib", "the MiB the gate's build may hold at once (its --maxrss); a node measured above it declares all of it and so runs alone; unbounded when 0", 0);
export function declaredRoom(node: string): number {
	const measured = roomOverTheMeasuredPeak(node);
	return gateRoomMib > 0 ? Math.min(measured, gateRoomMib * 1024 * 1024) : measured;
}
export const laneRun = option(
	"laneRun",
	"the run a rerun belongs to, in its key; a gate lane node has no run name, because a red one fails and is never stored",
	"",
);
const killItsWindowsProcessTrees = `if [ -r "/proc/$lane/winpid" ]; then for w in $(ps | awk -v g="$lane" '$1 !~ /^[0-9]+$/ { $1 = ""; $0 = $0 } $3 == g { print $4 }'); do taskkill //T //F //PID "$w" >/dev/null 2>&1; done; fi; `;
const withTrailer = 'limit=$1; shift; t0=$SECONDS; late=0; set -m; "$@" 2>&1 & lane=$!; set +m; while kill -0 "$lane" 2>/dev/null; do if [ $((SECONDS - t0)) -ge "$limit" ]; then late=1; ' + killItsWindowsProcessTrees + 'kill -KILL -- "-$lane" 2>/dev/null; break; fi; sleep 0.2; done; wait "$lane" 2>/dev/null; rc=$?; kill -KILL -- "-$lane" 2>/dev/null; [ $late = 0 ] || { rc=137; printf "\\nTIMEOUT after %ss, process tree killed\\n" "$limit"; }; printf "\\nSECS=%d\\nRC=%d\\nEND\\n" $((SECONDS - t0)) $rc';
const exitsWithItsLane = withTrailer + '; exit $rc';

const testMode = option("testMode", "how the test lanes build their test binaries: release (-O2 without LTO) or debug (-O0 with UB checks, which the release ladder runs)", "release");
export const testModeFlags: string[] = testModeFlagsOf(testMode);
function testModeFlagsOf(mode: string): string[] {
	if (mode == "release") return ["--release", "--lto=off"];
	if (mode == "debug") return [];
	throw new Error(`-DtestMode=${mode}: a test lane builds its binaries as release or debug`);
}

const selected = option(
	"lanes",
	"the gate lanes to run, comma-separated; every lane when unset",
	"",
);
const requested = selected == "" ? [] : selected.split(",");
const scheduled: string[] = [];
export const lanes = writeFiles();
const noColourVariable = ["suite", "tests", "own", "fmt", "cache", "crypto", "tools"];

export function positiveOption(
	name: string,
	description: string,
	fallback: int32,
): int32 {
	const value = option(name, description, fallback);
	if (!(value >= 1 && value <= 2147483647 && value == Math.floor(value))) {
		throw new Error(`-D${name}=${value}: expected a positive int32`);
	}
	return value as int32;
}

function laneGroup(name: string): string {
	return name.split(".")[0];
}

function selects(request: string, lane: string): boolean {
	return lane == request || lane.startsWith(`${request}.`);
}

export function wanted(name: string): boolean {
	return requested.length == 0 || requested.some((request: string): boolean => selects(request, name));
}

export function validateLaneSelection(): void {
	for (const name of requested) {
		if (!scheduled.some((lane: string): boolean => selects(name, lane))) {
			throw new Error(`-Dlanes: '${name}' selects no enabled gate node`);
		}
	}
}

export function addLaneFile(name: string, file: LazyPath): void {
	scheduled.push(name);
	lanes.addCopyFile(file, name);
}

export function addLaneLog(name: string, node: Command): LazyPath {
	scheduled.push(name);
	const log = node.captureStdOut();
	lanes.addCopyFile(log, `${name}.log`);
	return log;
}

function boundedBy(
	exitsWithLane: boolean,
	lane: string,
	node: string,
	description: string,
	command: Arg[],
	env: Record<string, Arg>,
	inputs: LazyPath[],
	limit: float64,
): Command {
	const colour: Arg[] = noColourVariable.includes(lane) ? ["-u", "NO_COLOR"] : ["NO_COLOR=1"];
	if (!exitsWithLane && laneRun != "") colour.push(`LANE_RUN=${laneRun}`);
	const argv: Arg[] = ["bash", "-c", exitsWithLane ? exitsWithItsLane : withTrailer, lane, `${limit}`, "env", "-u", "FORCE_COLOR"];
	return systemCommand(argv.concat(colour).concat(command), {
		env: withCandidateLibDir(env), inputs, description, timeout: (limit + 60) * 1000, maxRss: declaredRoom(node),
	});
}

export function bounded(
	lane: string,
	description: string,
	command: Arg[],
	env: Record<string, Arg>,
	inputs: LazyPath[],
	limit: float64 = laneLimit,
): Command {
	return boundedBy(false, lane, lane, description, command, env, inputs, limit);
}

const RUN_FILE_ENDINGS = [".sh", ".ms", ".mjs"];

function fileItRunsUndeclared(command: Arg[], inputs: LazyPath[]): string | null {
	for (const arg of command) {
		if (typeof arg != "string") continue;
		const word: string = arg;
		if (word.startsWith("-") || word.includes(" ") || !word.includes("/")) continue;
		if (!RUN_FILE_ENDINGS.some((ending: string): boolean => word.endsWith(ending))) continue;
		if (!inputs.some((input: LazyPath): boolean => input.sub == word || word.startsWith(`${input.sub}/`))) return word;
	}
	return null;
}

export function laneNode(
	name: string,
	command: Arg[],
	env: Record<string, Arg> = {},
	inputs: LazyPath[] = sources,
): Command {
	const undeclared = fileItRunsUndeclared(command, inputs);
	if (undeclared != null) throw new Error(`lane ${name} runs ${undeclared}, which its inputs do not name: an edit to it would reuse a stored green`);
	const node = boundedBy(true, laneGroup(name), name, `lane ${name}`, command, env, inputs, laneLimit);
	addLaneLog(name, node);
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
