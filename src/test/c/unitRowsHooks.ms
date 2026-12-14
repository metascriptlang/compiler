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

// Two modules that import neither each other declare one C struct, so both lift its hooks; main imports them in `order`.
function pairOwner(order: string): string {
	const p = `${root}/out/unitRowsHooks/pair-${order}`;
	removeAll(p);
	ensureDir(p);
	writeFile(`${p}/pair.h`, "#include \"runtime/core/system.h\"\ntypedef struct PairC { msString left; msString right; } PairC;\n");
	for (const m of ["a", "z"]) {
		writeFile(`${p}/${m}.ms`, `@include("${p}/pair.h");\nextern struct Pair${m} from "PairC" {\n\tleft: string;\n\tright: string;\n}\nexport function ${m}Join(x: string): string {\n\tconst e: Pair${m} = { left: x, right: "${m}" };\n\tconst f: Pair${m} = e;\n\treturn f.left + e.right;\n}\n`);
	}
	const imports = order == "az" ? "import { aJoin } from \"./a\";\nimport { zJoin } from \"./z\";\n" : "import { zJoin } from \"./z\";\nimport { aJoin } from \"./a\";\n";
	writeFile(`${p}/main.ms`, `${imports}console.log(zJoin("1") + aJoin("2"));\n`);
	env.set("MSC_LOWER_UNITS", `${p}/units`);
	env.set("MSC_LOWER_UNITS_MODE", "rw");
	const built = execFileResult(msc, ["build", `${p}/main.ms`, "--emit=c", "--output=prog"], p);
	env.set("MSC_LOWER_UNITS", "");
	env.set("MSC_LOWER_UNITS_MODE", "");
	if (built.exitCode != 0) return `build failed: ${built.errorOutput}`;
	const owners: string[] = [];
	for (const entry of readDir(`${p}/out/debug`)) {
		if (!entry.endsWith("ZaOms.c") && !entry.endsWith("ZzOms.c")) continue;
		const c = readFile(`${p}/out/debug/${entry}`);
		if (c.ok && c.value.includes("void msExt_PairCDestroy(PairC* self_p0) {")) owners.push(entry.endsWith("ZaOms.c") ? "a.ms" : "z.ms");
	}
	return owners.join(",");
}

test "under the units cache a hook two declaring modules both lift is owned by the smaller rooted key, whatever order main imports them in" {
	assert pairOwner("za") == "a.ms", `main importing z then a: ${pairOwner("za")}`;
	assert pairOwner("az") == "a.ms", `main importing a then z: ${pairOwner("az")}`;
}

test "a second build under the units cache reads the hook of a generic struct field back as the one the check made" {
	const p = `${root}/out/unitRowsHooks/instanceHook`;
	removeAll(p);
	ensureDir(p);
	writeFile(`${p}/lib.ms`, "import { Atomic } from \"std/atomic\";\nexport struct Lock { holder: Atomic<int64>; n: int32; }\nexport function make(): Lock {\n\treturn { holder: Atomic.create<int64>(0), n: 1 };\n}\n");
	writeFile(`${p}/main.ms`, "import { make } from \"./lib\";\nconst l = make();\nconsole.log(l.n);\n");
	env.set("MSC_LOWER_UNITS", `${p}/units`);
	env.set("MSC_LOWER_UNITS_MODE", "rw");
	env.set("MSC_LOWER_A", "1");
	env.set("MSC_LOWER_A_CEILING", "1");
	const first = execFileResult(msc, ["build", `${p}/main.ms`, "--emit=c", "--output=prog"], p);
	const second = execFileResult(msc, ["build", `${p}/main.ms`, "--emit=c", "--output=prog"], p);
	for (const name of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_A", "MSC_LOWER_A_CEILING"]) env.set(name, "");
	assert first.exitCode == 0, `the first build writes the units: ${first.errorOutput}`;
	assert second.exitCode == 0, `the second build loads them: ${second.errorOutput}`;
}
