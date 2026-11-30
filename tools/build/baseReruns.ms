import { ensureDir, readFile, remove, writeFile } from "std/fs";
import { resolve } from "std/fs/path";
import { isNotFound } from "std/io/errors";
import { argv, execFileCapture, pid } from "std/process";
import { builtDirectory } from "../gate/lanes";

function build(tree: string, builder: string, args: string[]): string {
	const ran = execFileCapture(builder, ["build", "--colors=off"].concat(args), tree);
	if (!ran.ok) throw new Error(`base rerun: ${ran.error.output}${ran.error.errorOutput} (exit ${ran.error.exitCode})`);
	return ran.value;
}

function restoreList(path: string, original: string | null): void {
	const result = original == null ? remove(path) : writeFile(path, original);
	if (!result.ok && !(original == null && isNotFound(result.error))) {
		throw new Error(`cannot restore ${path}: ${result.error.message}`);
	}
}

function tsan(tree: string, builder: string, common: string[], only: string, runs: int64): void {
	const list = `${tree}/out/corpus/threaded.txt`;
	const prior = readFile(list);
	if (!prior.ok && !isNotFound(prior.error)) throw new Error(`cannot read ${list}: ${prior.error.message}`);
	const original = prior.ok ? prior.value : null;
	defer restoreList(list, original);
	const repeat = `${pid}.${Date.now()}`;
	for (let i = 0; i <= runs; i++) {
		const lane = i == 0 ? "san" : "tsan";
		const dir = builtDirectory(build(tree, builder, common.concat([`-Dlanes=${lane}`, `-DcorpusOnly=${only}`, `-DlaneRun=${repeat}.${i}`, "lanes"])));
		if (dir == null) throw new Error(`base rerun: no ${lane} output directory`);
		const log = readFile(resolve(`${dir}/${lane}.log`, tree));
		if (!log.ok) throw new Error(`base rerun: cannot read ${dir}/${lane}.log: ${log.error.message}`);
		if (i == 0) {
			if (!log.value.trimEnd().endsWith("\nRC=0\nEND")) throw new Error(`base SAN prerequisite failed: ${log.value}`);
		} else {
			const file = `${tree}/out/reruns/tsan.${i}.log`;
			if (!writeFile(file, log.value).ok) throw new Error(`base rerun: cannot write ${file}`);
		}
	}
}

function run(): void {
	if (argv.length != 7) throw new Error("usage: baseReruns TREE BUILDER SUBJECT RERUN COUNT LIMIT");
	const tree = argv[1];
	const builder = argv[2];
	const common = [`-DlaneLimit=${argv[6]}`];
	if (argv[3] != "") common.push(`-Dsubject=${argv[3]}`);
	const specs = argv[4].split(";").filter((s: string): boolean => s != "");
	const other = specs.filter((s: string): boolean => !s.startsWith("tsan="));
	if (other.length > 0) build(tree, builder, common.concat([`-Drerun=${other.join(";")}`, `-DrerunCount=${argv[5]}`, "reruns"]));
	const runs = parseInt(argv[5]);
	if (!(runs > 0 && runs <= 2147483647 && `${runs}` == argv[5])) throw new Error(`base rerun: invalid count '${argv[5]}'`);
	if (!ensureDir(`${tree}/out/reruns`).ok) throw new Error(`cannot create ${tree}/out/reruns`);
	for (const spec of specs) {
		if (!spec.startsWith("tsan=")) continue;
		const only = spec.substring(5);
		if (only == "") throw new Error("base rerun: tsan names no subject");
		tsan(tree, builder, common, only, runs);
	}
}

when (!testBuild) { run(); }
