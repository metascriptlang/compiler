// A unit's hook rows name each generated hook routine its tree declares and whether the unit is the hook's home; under the
// units cache the module that keeps a hook is elected from those rows alone, and the build checks the election against them.
// Each test builds a small project with the compiler under test ($MSC, else `./msc`) and MSC_LOWER_READS set.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/unitRowsHooks/p`;

function unitRowLines(file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const facts = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!facts.ok) continue;
		for (const line of facts.value.split("\n")) {
			const f = line.split("\t");
			if (f.length != 4 || f[0] != "hooks" || !f[1].endsWith(file)) continue;
			const rows = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.hooks.${f[3]}.txt`);
			return rows.ok ? rows.value.split("\n") : [];
		}
	}
	return [];
}

function build(units: boolean): boolean {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/shape.ms`, "export class Shape {\n\tn: int32 = 1;\n}\n");
	writeFile(`${dir}/a.ms`, "import { Shape } from \"./shape\";\nexport const held: Shape[] = [new Shape()];\n");
	writeFile(`${dir}/b.ms`, "import { Shape } from \"./shape\";\nexport const heldToo: Shape[] = [new Shape()];\n");
	writeFile(`${dir}/main.ms`, "import { held } from \"./a\";\nimport { heldToo } from \"./b\";\nconsole.log(held.length + heldToo.length);\n");
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/unitRowsHooks/");
	env.set("MSC_LOWER_UNITS", units ? `${dir}/units` : "");
	env.set("MSC_LOWER_UNITS_MODE", units ? "rw" : "");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	env.set("MSC_LOWER_UNITS", "");
	env.set("MSC_LOWER_UNITS_MODE", "");
	return built.exitCode == 0;
}

function hookRows(file: string): string[] {
	return unitRowLines(file).filter((r: string): boolean => r.startsWith("G\t"));
}

test "two modules that each hold an array of one class both declare its hooks and their rows name them" {
	assert build(false), "the project builds";
	const a = hookRows("/a.ms");
	const b = hookRows("/b.ms");
	assert a.length > 0 && b.length > 0, `each holder declares hooks of the class: ${a.length}|${b.length}`;
	assert a.map((r: string): string => r.split("\t")[1]).join("|") == b.map((r: string): string => r.split("\t")[1]).join("|"), `both name the same hooks: ${a.join(",")} ## ${b.join(",")}`;
}

test "under the units cache the election of the module that keeps each hook settles from the rows" {
	assert build(true), "the project builds under rw, where a differing election is an internal error";
	assert hookRows("/a.ms").length > 0 && hookRows("/b.ms").length > 0, "both holders have hook rows";
}
