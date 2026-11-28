// The write summaries a module reads of another are recorded by digest and the unit's own contribution is
// recorded as rows. Each test builds small projects with the compiler under test ($MSC, else `./msc`) and
// MSC_LOWER_READS set, in one directory so unit paths match, and compares what the build wrote.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/unitRowsWrites/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function build(dir: string): boolean {
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/unitRowsWrites/");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	return built.exitCode == 0;
}

function readsOf(dir: string, file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length >= 7 && f[3].endsWith(file)) return f[6].split("\u001e").map((r: string): string => r.replaceAll("\u001f", "\t"));
		}
	}
	return [];
}

function rowOf(lines: string[], head: string): string {
	for (const line of lines) if (line.startsWith(head)) return line;
	return "";
}

const LIB = `export class Box { s: string = ""; }
export function bump(b: Box): void { b.s = b.s + "x"; }
`;

const PRE = `export class Other { m: string = ""; k: string = ""; }
export function poke(o: Other): void { o.m = "a"; o.k = "b"; }
`;

test "the digest of a write summary does not depend on which holders the build met first" {
	const alone = project("digest", [["lib.ms", LIB], ["main.ms", "import { Box, bump } from \"./lib\";\nconst b = new Box();\nbump(b);\nconsole.log(b.s);\n"]]);
	assert build(alone), "the project without the unrelated module builds";
	const a = rowOf(readsOf(alone, "/main.ms"), "writeSummary\t0:bump.");
	const first = project("digest", [["lib.ms", LIB], ["pre.ms", PRE], ["main.ms", "import { poke, Other } from \"./pre\";\nimport { Box, bump } from \"./lib\";\npoke(new Other());\nconst b = new Box();\nbump(b);\nconsole.log(b.s);\n"]]);
	assert build(first), "the project met the unrelated holders first builds";
	const b = rowOf(readsOf(first, "/main.ms"), "writeSummary\t0:bump.");
	assert a != "" && b != "", `main reads the summary of bump: ${a}|${b}`;
	assert a == b, `${a} ## ${b}`;
}
