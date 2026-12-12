// A unit's decl rows give the digest of each routine and class it declares, and a body another unit reads is read at the digest
// the rows settle for its key. Each test builds small projects with the compiler under test ($MSC, else `./msc`) and
// MSC_LOWER_READS set, in one directory so unit paths match, and compares what the build wrote.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/unitRowsDecls/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function build(dir: string): boolean {
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/unitRowsDecls/");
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

function unitRowLines(dir: string, kind: string, file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const facts = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!facts.ok) continue;
		for (const line of facts.value.split("\n")) {
			const f = line.split("\t");
			if (f.length != 4 || f[0] != kind || !f[1].endsWith(file)) continue;
			const rows = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.${kind}.${f[3]}.txt`);
			return rows.ok ? rows.value.split("\n") : [];
		}
	}
	return [];
}

function rowFor(lines: string[], routine: string, keyColumn: int32 = 2): string {
	for (const line of lines) if (line.split("\t")[keyColumn].startsWith(`${routine}.`)) return line;
	return "";
}

const LIB = (body: string): string => `export class Box { s: string = ""; }
export function bump(b: Box): void { ${body} }
`;

const MAIN = `import { Box, bump } from "./lib";
const b = new Box();
bump(b);
console.log(b.s);
`;

test "a library body edit moves the library's decl row of the routine and leaves its importer's rows" {
	const a = project("edit", [["lib.ms", LIB("b.s = b.s + \"x\";")], ["main.ms", MAIN]]);
	assert build(a), "the project builds";
	const libA = unitRowLines(a, "decls", "/lib.ms");
	const mainA = unitRowLines(a, "decls", "/main.ms");
	const b = project("edit", [["lib.ms", LIB("b.s = b.s + \"yy\";")], ["main.ms", MAIN]]);
	assert build(b), "the edited project builds";
	const libB = unitRowLines(b, "decls", "/lib.ms");
	const mainB = unitRowLines(b, "decls", "/main.ms");
	assert rowFor(libA, "bump") != "", `the library has a decl row for bump: ${libA.join("|")}`;
	assert rowFor(libA, "bump") != rowFor(libB, "bump"), `the edited body moves bump's row: ${rowFor(libA, "bump")} ## ${rowFor(libB, "bump")}`;
	assert rowFor(libA, "Box") == rowFor(libB, "Box"), "the untouched class keeps its row";
	assert mainA.join("|") == mainB.join("|"), `the importer's rows do not move: ${mainA.join("|")} ## ${mainB.join("|")}`;
}

test "the digest an importer reads a body at is the digest of the declaring unit's decl row" {
	const dir = project("read", [["lib.ms", LIB("b.s = b.s + \"x\";")], ["main.ms", MAIN]]);
	assert build(dir), "the project builds";
	const row = rowFor(unitRowLines(dir, "decls", "/lib.ms"), "bump");
	const read = rowFor(readsOf(dir, "/main.ms").filter((r: string): boolean => r.startsWith("writeBody\t")).map((r: string): string => r.slice("writeBody\t".length)), "bump", 0);
	assert row != "" && read != "", `the library gives a row and the importer a body read: ${row}|${read}`;
	assert row.split("\t")[2] == read.split("\t")[0] && row.split("\t")[3] == read.split("\t")[1], `the read equals the row: ${row} ## ${read}`;
}
