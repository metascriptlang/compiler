// The raise facts of the pass after analysis are rows of each unit's own tree: a library routine that starts to raise
// moves the library's rows and leaves its importer's, and each call's flag follows from its row. Each test builds two
// small projects with the compiler under test ($MSC, else `./msc`) under MSC_LOWER_READS and compares the rows of a unit.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	log: string = "";
	lib: string[] = [];
	main: string[] = [];
	mainReads: string[] = [];
}

function build(lib: string, main: string): Built {
	const dir = `${root}/out/unitRowsRaises/p`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, lib);
	writeFile(`${dir}/main.ms`, main);
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/unitRowsRaises/");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	const out = new Built();
	if (built.exitCode != 0) {
		out.log = `${built.output}${built.errorOutput}`;
		return out;
	}
	out.lib = rowLines(dir, "raisesB", "/lib.ms");
	out.main = rowLines(dir, "raisesB", "/main.ms");
	out.mainReads = readsLines(dir, "/main.ms");
	return out;
}

function rowLines(dir: string, kind: string, file: string): string[] {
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

function readsLines(dir: string, file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const index = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.readsB`);
		if (!index.ok) continue;
		for (const line of index.value.split("\n")) {
			const f = line.split("\t");
			if (f.length != 2 || !f[0].endsWith(file)) continue;
			const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.readsB.${f[1]}.txt`);
			return text.ok ? text.value.split("\n") : [];
		}
	}
	return [];
}

const DESTROY_MAIN = `import { Res, make } from "./lib";
function use(n: int32): int32 { const r = make(n); return r.n; }
console.log(use(1));
`;

const QUIET_MAKE = "export class Res { n: int32 = 0; }\nexport function make(n: int32): Res { const r = new Res(); r.n = n; return r; }\n";
const LOUD_MAKE = "export class Res { n: int32 = 0; }\nexport function make(n: int32): Res {\n\tif (n > 7) throw new Error(\"boom\");\n\tconst r = new Res();\n\tr.n = n;\n\treturn r;\n}\n";

test "a library routine that starts to throw moves the library's rows after analysis and leaves the importer's, with its injected destroy call" {
	const quiet = build(QUIET_MAKE, DESTROY_MAIN);
	const loud = build(LOUD_MAKE, DESTROY_MAIN);
	assert quiet.log == "" && loud.log == "", `both projects build: ${quiet.log}${loud.log}`;
	assert quiet.lib.join("|") != loud.lib.join("|"), "the library's rows carry its own throw";
	assert quiet.main.join("|") == loud.main.join("|"), `the importer's rows name the routine and not its verdict: ${quiet.main.join("|")} ## ${loud.main.join("|")}`;
	assert quiet.main.some((r: string): boolean => r.startsWith("D\t")), `the destroy call analysis injected has a row: ${quiet.main.join("|")}`;
	assert quiet.main.some((r: string): boolean => r.startsWith("F\t")), `every call of the importer has a flag row: ${quiet.main.join("|")}`;
}

const CALL_MAIN = `import { f } from "./lib";
console.log(f(1));
`;

test "a library routine that starts to throw moves its rows and leaves the flag row of a call outside any routine" {
	const quiet = build("export function f(x: int32): int32 { return x + 1; }\n", CALL_MAIN);
	const loud = build("export function f(x: int32): int32 {\n\tif (x > 7) throw new Error(\"boom\");\n\treturn x + 1;\n}\n", CALL_MAIN);
	assert quiet.log == "" && loud.log == "", `both projects build: ${quiet.log}${loud.log}`;
	assert quiet.lib.join("|") != loud.lib.join("|"), "the library's rows carry its own throw";
	assert quiet.main.length > 0 && quiet.main.join("|") == loud.main.join("|"), `the importer's rows name the callee: ${quiet.main.join("|")} ## ${loud.main.join("|")}`;
	assert quiet.main.some((r: string): boolean => r.startsWith("F\tB\tf.")), `the top-level call has a flag row naming f: ${quiet.main.join("|")}`;
}

test "a library routine that starts to throw changes the reads its importer's calls take after analysis and not its rows" {
	const quiet = build("export function f(x: int32): int32 { return x + 1; }\n", CALL_MAIN);
	const loud = build("export function f(x: int32): int32 {\n\tif (x > 7) throw new Error(\"boom\");\n\treturn x + 1;\n}\n", CALL_MAIN);
	assert quiet.log == "" && loud.log == "", `both projects build: ${quiet.log}${loud.log}`;
	assert quiet.mainReads.length > 0 && loud.mainReads.length > 0, "the importer has phase-B reads in both builds";
	assert quiet.main.join("|") == loud.main.join("|"), "the importer's rows are the same";
	assert quiet.mainReads.join("|") != loud.mainReads.join("|"), `the importer's reads carry the callee's verdict: ${quiet.mainReads.join("|")} ## ${loud.mainReads.join("|")}`;
	assert quiet.mainReads.some((r: string): boolean => r.startsWith("raises\tf.")), quiet.mainReads.join("|");
}

test "a library destroy-carrying routine that starts to throw changes the reads of an importer that only holds its result" {
	const quiet = build(QUIET_MAKE, DESTROY_MAIN);
	const loud = build(LOUD_MAKE, DESTROY_MAIN);
	assert quiet.log == "" && loud.log == "", `both projects build: ${quiet.log}${loud.log}`;
	assert quiet.main.join("|") == loud.main.join("|"), "the importer's rows are the same";
	assert quiet.mainReads.join("|") != loud.mainReads.join("|"), `the importer's reads carry make's verdict: ${quiet.mainReads.join("|")} ## ${loud.mainReads.join("|")}`;
}
