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
import { failedBuildLog, failedLaneLogs, laneNodesIn, NodeLog } from "../gate/drive";
import { builtDirectory, CORE_TIERS, fullTier, laneLog, SLOW_TIERS, TIERS } from "../gate/lanes";
import { needsCandidate, SPAWNS_A_COMPILER, TIER_SUBJECTS, TierSubject } from "./tierSubjects";

export const COMPILER = resolve(env.get("MSC") ?? "msc", cwd());

export function build(args: string[], dir: string): Result<string, ProcessError> {
	return execFileCapture(COMPILER, ["build", "--colors=off"].concat(args), dir);
}

export function dryRun(options: string[]): Result<string, ProcessError> {
	return build(["--dry-run"].concat(options).concat(["lanes"]), cwd());
}

export function diagnostic(error: ProcessError): string {
	return error.output + error.errorOutput;
}

export const TIER_FIXTURE_GRAPH = `
import { executable, path, step } from "std/build";
import { readAtRunTime } from "../../tools/build/paths";
import { tierNode, tierStep, TierNode } from "../../tools/build/tests";

const tiers = ["src/test/a/index.ms", "src/test/b/index.ms"];
const compiler = executable({ entry: path("fake.ms"), trimpath: true });
const here = path(".").resolved();
const readByA = readAtRunTime(tiers, tiers[0], here);
const readByB = readAtRunTime(tiers, tiers[1], here);
export const a = tierNode(compiler, path("src/test/a/index.ms"), [], readByA);
export const b0 = tierNode(compiler, path("src/test/b/index.ms"), ["--tests-shard=0/2"], readByB);
export const b1 = tierNode(compiler, path("src/test/b/index.ms"), ["--tests-shard=1/2"], readByB);
export const all = step({ description: "every tier", inputs: [a, b0, b1] });
const nodes: TierNode[] = [{ file: tiers[0], node: a }, { file: tiers[1], node: b0 }, { file: tiers[1], node: b1 }];
export const tests = tierStep(nodes, [tiers[1]], false);
export const slowTests = tierStep(nodes, [tiers[1]], true);
`;


export const FAKE_TIER_COMPILER = `
import { readFile, writeFile } from "std/fs";
import { argv, cwd, pid } from "std/process";

let entry = "";
let depfile = "";
let shard = "";
for (const arg of argv) {
	if (arg.startsWith("--depfile=")) depfile = arg.substring(10);
	else if (arg.startsWith("--tests-shard=")) shard = arg.substring(14);
	else if (arg.endsWith("index.ms")) entry = arg;
}
const dir = entry.substring(0, entry.lastIndexOf("/"));
const read = [entry];
for (const line of (try readFile(entry) catch "").split("\\n")) {
	if (line.startsWith("import ")) read.push(dir + "/" + line.substring(7) + ".ms");
}
writeFile(depfile, "out: " + read.map((path: string): string => path.replaceAll(" ", "\\\\ ")).join(" ") + "\\n");
writeFile(cwd() + "/ran-" + dir.substring(dir.lastIndexOf("/") + 1) + shard.replaceAll("/", "_") + "-" + pid, "");
`;

export function prepareTiers(name: string): string {
	const dir = `${cwd()}/out/graph test ${pid} ${name}`;
	const files: string[][] = [
		["build.ms", TIER_FIXTURE_GRAPH], ["fake.ms", FAKE_TIER_COMPILER],
		["src/test/a/index.ms", "import ./x\n"], ["src/test/a/x.ms", "0\n"], ["src/test/a/fixture.json", "{}\n"],
		["src/test/a/cases/program.ms", "0\n"],
		["src/test/b/index.ms", "import ./y\n"], ["src/test/b/y.ms", "0\n"],
		["src/test/loose.ms", "0\n"], ["src/other/o.ms", "0\n"], ["std/z.ms", "0\n"],
	];
	for (const [name, text] of files) {
		const at = `${dir}/${name}`;
		if (!ensureDir(at.substring(0, at.lastIndexOf("/"))).ok || !writeFile(at, text).ok) {
			throw new Error(`cannot create tier fixture file ${at}`);
		}
	}
	return dir;
}
