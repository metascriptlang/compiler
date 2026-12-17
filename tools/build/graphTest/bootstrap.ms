import {
	ensureDir,
	exists,
	readDirNames,
	readFile,
	readFileBytes,
	removeAll,
	writeFile,
	writeFileBytes,
} from "std/fs";
import { resolve } from "std/fs/path";
import { cwd, env, execFileCapture, pid, ProcessError } from "std/process";
import { failedBuildLog, failedLaneLogs, laneNodesIn, NodeLog } from "../../gate/drive";
import { builtDirectory, CORE_TIERS, fullTier, laneLog, SLOW_TIERS, TIERS } from "../../gate/lanes";
import { needsCandidate, SPAWNS_A_COMPILER, TIER_SUBJECTS, TierSubject } from "../tierSubjects";
import { build, COMPILER, diagnostic, dryRun, FAKE_TIER_COMPILER, prepareTiers, TIER_FIXTURE_GRAPH } from "../graphTestKit";

const FIXTURE_GRAPH = `
import { Arg, executable, option, path, writeFiles } from "std/build";
import { bootstrapCommand, compareCompilers } from "../../tools/build/compiler";

const slow = option("slow", "run past the timeout", false);
const generations: Arg[] = [path("gen1"), path("gen2")];
const next: Arg[] = [executable({ entry: path("next.ms"), trimpath: true })];
const check = slow ? bootstrapCommand(
	generations,
	next,
	200,
	"",
	executable({ entry: path("slow.ms"), trimpath: true }),
) : bootstrapCommand(generations, next, 5000, "");
export const strict = compareCompilers(generations[1], path("gen3"));
export const lanes = writeFiles();
lanes.addCopyFile(check.captureStdOut(), "build.log");
lanes.addCopyFile(check.addOutputFileArg("msc"), "candidate");
`;

const NEXT_GENERATION = `
import { copyFile, writeFile } from "std/fs";
import { argv, exit } from "std/process";

const output = argv[argv.length - 1].substring(9);
if (!writeFile("built-gen3", "").ok || !copyFile("gen3", output).ok) exit(3);
`;

function prepareBootstrap(name: string, generations: uint8[]): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	if (
		!ensureDir(dir).ok || !writeFile(`${dir}/build.ms`, FIXTURE_GRAPH).ok
		|| !writeFile(`${dir}/next.ms`, NEXT_GENERATION).ok
	) {
		throw new Error(`cannot create build fixture in ${dir}`);
	}
	for (let index: int32 = 0; index < generations.length; index++) {
		const bytes = Buffer.from([generations[index]]);
		const path = `${dir}/gen${index + 1}`;
		if (!writeFileBytes(path, bytes.subarray(0, bytes.length)).ok) {
			throw new Error(`cannot write ${path}`);
		}
	}
	return dir;
}

function checkBootstrap(
	name: string,
	generations: uint8[],
	expectedCode: int32,
	expectedMessage: string,
	buildsGen3: boolean,
): Result<void, string> {
	const dir = prepareBootstrap(name, generations);
	defer removeAll(dir);
	const ran = build(["lanes"], dir);
	if (!ran.ok) return Result.err(diagnostic(ran.error));
	const built = builtDirectory(ran.value);
	if (built == null) return Result.err(`no lane log directory: ${ran.value}`);
	const log = laneLog("build", ["build.log"], (file: string): string | null => {
		const read = readFile(`${built}/${file}`);
		return read.ok ? read.value : null;
	});
	if (log.rc != expectedCode || !log.text.includes(expectedMessage)) {
		return Result.err(`unexpected self-host RC=${log.rc}: ${log.text}`);
	}
	const candidate = readFileBytes(`${built}/candidate`);
	const gen2 = readFileBytes(`${dir}/gen2`);
	if (!candidate.ok || !gen2.ok) return Result.err("missing candidate or gen2");
	if (expectedCode == 0 && Buffer.compare(candidate.value, gen2.value) != 0) {
		return Result.err("candidate differs from gen2");
	}
	if (expectedCode != 0 && candidate.value.length != 0) {
		return Result.err("a failed bootstrap published a usable candidate");
	}
	if (exists(`${dir}/built-gen3`) != buildsGen3) {
		return Result.err(buildsGen3 ? "gen3 was not built" : "gen3 was built for an equal gen2");
	}
	return Result.ok(null);
}

test "self-host graph publishes gen2 for either fixed point" {
	const early = checkBootstrap("early match", [255, 255, 0], 0, "gen2 = gen1", false);
	assert early.ok, early.ok ? "" : early.error;
	const late = checkBootstrap("late match", [255, 0, 0], 0, "gen3 = gen2", true);
	assert late.ok, late.ok ? "" : late.error;
}

test "a third generation that does not build is a named self-host red" {
	const made = checkBootstrap("gen3 build fails", [65, 66], 1, "gen3 build failed (exit 3)", true);
	assert made.ok, made.ok ? "" : made.error;
}

test "self-host graph preserves the failure log and no usable candidate" {
	const made = checkBootstrap(
		"mismatch",
		[68, 69, 70],
		1,
		"no fixed point after 3 generations",
		true,
	);
	assert made.ok, made.ok ? "" : made.error;
}

test "the standalone fixpoint requires gen2 to equal gen3" {
	const dir = prepareBootstrap("strict comparison", [255, 255, 0]);
	defer removeAll(dir);
	const different = build(["strict"], dir);
	assert !different.ok && diagnostic(different.error).includes("differ");
	const gen2 = readFileBytes(`${dir}/gen2`);
	assert gen2.ok;
	assert writeFileBytes(`${dir}/gen3`, gen2.value.subarray(0, 1)).ok;
	assert build(["strict"], dir).ok;
}

test "a self-host timeout fails the command before it publishes lane outputs" {
	const dir = prepareBootstrap("timeout", [65, 65, 65]);
	defer removeAll(dir);
	assert writeFile(`${dir}/slow.ms`, "setTimeout((): void => {}, 10000);\n").ok;
	const ran = build(["-Dslow=true", "lanes"], dir);
	assert !ran.ok;
	const text = diagnostic(ran.error);
	assert text.includes("ran past its timeout of 200 ms"), text;
	assert builtDirectory(text) == null;
}

const SAN_PREREQ_FIXTURE = `
import { option, systemCommand, writeFiles } from "std/build";
import { makeSanPrereq } from "../../tools/build/reruns";

const failSan = option("failSan", "make the fake SAN runner exit 7 after writing partial content", false);

const prereq = makeSanPrereq(
	["bash", "-c", failSan ? 'printf partial > "$1"; exit 7' : 'printf prog1 > "$1"', "runner"], {}, [],
);

const narrowList = prereq.addOutputFileArg("threaded.txt");

export const lanes = writeFiles();
for (let run = 1; run <= 2; run++) {
	const trial = systemCommand(
		["bash", "-c", 'echo yes > "ran.$0" && cat "$1"', "" + run, narrowList],
		{ description: "fake tsan trial " + run, timeout: 10000, expectExitCode: 0 },
	);
	lanes.addCopyFile(trial.captureStdOut(), "trial." + run + ".log");
}
`;

function prepareSanPrereqFixture(name: string): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	if (!ensureDir(dir).ok || !writeFile(`${dir}/build.ms`, SAN_PREREQ_FIXTURE).ok) {
		throw new Error(`cannot create san prereq fixture in ${dir}`);
	}
	return dir;
}

test "a SAN prereq that exits 7 prevents all consumers and makes build nonzero" {
	const dir = prepareSanPrereqFixture("san fail");
	defer removeAll(dir);
	const ran = build(["-DfailSan=true", "lanes"], dir);
	assert !ran.ok && diagnostic(ran.error).includes("exited with 7");
	assert !readFile(`${dir}/ran.1`).ok && !readFile(`${dir}/ran.2`).ok;
}

test "a SAN prereq that exits 0 enables all trial runs" {
	const dir = prepareSanPrereqFixture("san pass");
	defer removeAll(dir);
	const ran = build(["lanes"], dir);
	assert ran.ok, ran.ok ? "" : diagnostic(ran.error);
	const built = builtDirectory(ran.value);
	assert built != null, `no built directory in: ${ran.value}`;
	for (let run = 1; run <= 2; run++) {
		const actual = readFile(`${built}/trial.${run}.log`);
		assert actual.ok && actual.value == "prog1";
	}
}
