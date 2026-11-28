// A unit's reach rows are what its own tree gives the alive set, so a library's rows move with the library and its
// importer's stay, and a build under MSC_LOWER_READS settles the alive set from all units' rows and throws when that
// differs from the tree walk's. Each test builds two small projects with the compiler under test ($MSC, else `./msc`).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	lib: string[] = [];
	main: string[] = [];
}

const dir = `${root}/out/reachRows/p`;

// Both builds of a test run in one directory, so the paths the rows carry are the same text.
function build(lib: string, main: string): Built {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, lib);
	writeFile(`${dir}/main.ms`, main);
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/reachRows/");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	const result = new Built();
	result.ok = built.exitCode == 0;
	result.log = `${built.output}${built.errorOutput}`;
	result.lib = unitRowLines(dir, "reach", "/lib.ms");
	result.main = unitRowLines(dir, "reach", "/main.ms");
	return result;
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

const LIB_G = `function g(): int32 { return 1; }
function h(): int32 { return 2; }
export function f(): int32 { return g(); }
`;

const MAIN_F = `import { f } from "./lib";
console.log(f());
`;

test "a library routine that calls another moves the library's reach rows and leaves its importer's" {
	const g = build(LIB_G, MAIN_F);
	const h = build(LIB_G.replace("return g();", "return h();"), MAIN_F);
	assert g.ok && h.ok, `both builds settle the alive set from their rows: ${g.log.substring(0, 300)} ## ${h.log.substring(0, 300)}`;
	assert g.lib.some((r: string): boolean => r.startsWith("D\t")) && g.main.length > 0, `rows of both units: ${g.lib.length} ${g.main.length}`;
	assert g.lib.join("|") != h.lib.join("|"), "the library's rows name the routine it calls";
	assert g.main.join("|") == h.main.join("|"), `the importer's rows name the callee and not what it calls: ${g.main.join("|")} ## ${h.main.join("|")}`;
}

const LIB_BOX = `export class Box { n: int32 = 0; }
`;

test "an importer that starts to allocate a library class moves its own rows and leaves the library's" {
	const idle = build(LIB_BOX, `import { Box } from "./lib";\nconsole.log(1);\n`);
	const used = build(LIB_BOX, `import { Box } from "./lib";\nconst b = new Box();\nconsole.log(b.n);\n`);
	assert idle.ok && used.ok, `both builds settle the alive set from their rows: ${idle.log.substring(0, 300)} ## ${used.log.substring(0, 300)}`;
	assert idle.lib.length > 0 && idle.lib.join("|") == used.lib.join("|"), `the library's rows do not move with its importer: ${idle.lib.join("|")} ## ${used.lib.join("|")}`;
	assert !idle.main.some((r: string): boolean => r.startsWith("I\t")), `no allocation, no TypeInfo demand: ${idle.main.join("|")}`;
	assert used.main.some((r: string): boolean => r.startsWith("I\t") && r.split("\t")[3].endsWith("/lib.ms")), `the allocation demands the class's TypeInfo, owned by its library: ${used.main.join("|")}`;
}

const dirChain = `${root}/out/reachRows/q`;

class BuiltChain {
	ok: boolean = false;
	log: string = "";
	middleRows: string[] = [];
	middleReads: string = "";
}

function unitReadsText(dir: string, file: string): string {
	for (const folder of readDir(`${dir}/reads`)) {
		const rows = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
		if (!rows.ok) continue;
		for (const line of rows.value.split("\n")) {
			const f = line.split("\t");
			if (f.length > 6 && f[3].endsWith(file)) return f[6];
		}
	}
	return "";
}

function buildChain(leaf: string): BuiltChain {
	removeAll(dirChain);
	ensureDir(dirChain);
	writeFile(`${dirChain}/base.ms`, `export class Base {\n\tvalue(x: int32): int32 { return x + 1; }\n}\nexport function read(b: Base): int32 { return b.value(10); }\n`);
	writeFile(`${dirChain}/middle.ms`, `import { Base } from "./base";\nexport class Middle extends Base {\n\toverride value(x: int32): int32 { return x + 2; }\n}\n`);
	writeFile(`${dirChain}/leaf.ms`, `import { Middle } from "./middle";\nexport class Leaf extends Middle {\n${leaf}}\n`);
	writeFile(`${dirChain}/main.ms`, `import { read } from "./base";\nimport { Leaf } from "./leaf";\nconsole.log(read(new Leaf()));\n`);
	env.set("MSC_LOWER_READS", `${dirChain}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/reachRows/");
	const built = execFileResult(msc, ["build", `${dirChain}/main.ms`, "--emit=c", "--output=prog"], dirChain);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	const result = new BuiltChain();
	result.ok = built.exitCode == 0;
	result.log = `${built.output}${built.errorOutput}`;
	result.middleRows = unitRowLines(dirChain, "reach", "/middle.ms");
	result.middleReads = unitReadsText(dirChain, "/middle.ms");
	return result;
}

test "a unit's reach rows name the overrides of its dispatched methods, so a class two levels below adding one moves the unit's reads" {
	const plain = buildChain("");
	const overriding = buildChain("\toverride value(x: int32): int32 { return x + 3; }\n");
	assert plain.ok && overriding.ok, `both builds settle the alive set from their rows: ${plain.log.substring(0, 300)} ## ${overriding.log.substring(0, 300)}`;
	assert plain.middleRows.length > 0, "the middle unit has reach rows";
	assert plain.middleRows.join("|") != overriding.middleRows.join("|"), "the middle unit's rows name the override the leaf adds";
	assert plain.middleReads != overriding.middleReads, `one tree, two row lists: the reads must differ too: ${plain.middleReads} ## ${overriding.middleReads}`;
}
