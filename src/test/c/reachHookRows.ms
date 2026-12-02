import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/reachHookRows/p`;

class Built {
	ok: boolean = false;
	log: string = "";
	rows: HashMap<string, string[]> = new HashMap<string, string[]>();
}

function unitRowLines(file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const facts = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!facts.ok) continue;
		for (const line of facts.value.split("\n")) {
			const f = line.split("\t");
			if (f.length != 4 || f[0] != "reach" || !f[1].endsWith(file)) continue;
			const rows = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.reach.${f[3]}.txt`);
			return rows.ok ? rows.value.split("\n") : [];
		}
	}
	return [];
}

function build(files: HashMap<string, string>, units: boolean = false): Built {
	removeAll(dir);
	ensureDir(dir);
	for (const [name, text] of files) writeFile(`${dir}/${name}`, text);
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/reachHookRows/");
	env.set("MSC_LOWER_UNITS", units ? `${dir}/units` : "");
	env.set("MSC_LOWER_UNITS_MODE", units ? "rw" : "");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	env.set("MSC_LOWER_UNITS", "");
	env.set("MSC_LOWER_UNITS_MODE", "");
	const result = new Built();
	result.ok = built.exitCode == 0;
	result.log = `${built.output}${built.errorOutput}`;
	for (const name of files.keys()) result.rows.set(name, unitRowLines(`/${name}`));
	return result;
}

const SHAPE = `export class Shape {\n\tn: int32 = 1;\n}\n`;

function holder(name: string, held: string): string {
	return held == "Shape" ? `import { Shape } from "./shape";\nexport const ${name}: Shape[] = [new Shape()];\n` : `export const ${name}: int32[] = [1];\n`;
}

function project(aHolds: string, withC: boolean): HashMap<string, string> {
	const files = new HashMap<string, string>();
	files.set("shape.ms", SHAPE);
	files.set("a.ms", holder("held", aHolds));
	files.set("b.ms", holder("heldToo", "Shape"));
	if (withC) files.set("c.ms", holder("heldThree", "Shape"));
	const extra = withC ? `import { heldThree } from "./c";\n` : "";
	files.set("main.ms", `import { held } from "./a";\nimport { heldToo } from "./b";\n${extra}console.log(held.length + heldToo.length${withC ? " + heldThree.length" : ""});\n`);
	return files;
}

function rowsOf(b: Built, name: string): string {
	return (b.rows.get(name) ?? []).join("\n");
}

function holdsShapeHook(b: Built, name: string): boolean {
	return (b.rows.get(name) ?? []).some((r: string): boolean => r.startsWith("H\t") && r.contains("Shape"));
}

test "a module that holds a class array keeps its reach rows when the module that lifted the array's hooks first stops lifting them" {
	const lifted = build(project("Shape", false));
	const idle = build(project("int32", false));
	assert lifted.ok && idle.ok, `both builds settle the alive set from their rows: ${lifted.log.substring(0, 400)} ## ${idle.log.substring(0, 400)}`;
	assert rowsOf(lifted, "b.ms").length > 0 && rowsOf(lifted, "b.ms") == rowsOf(idle, "b.ms"), `b's rows name the hook by its key: ${rowsOf(lifted, "b.ms")} ## ${rowsOf(idle, "b.ms")}`;
	assert holdsShapeHook(lifted, "a.ms") && !holdsShapeHook(idle, "a.ms"), `the lifting module writes its op-table rows: ${rowsOf(lifted, "a.ms").substring(0, 600)}`;
}

test "a third module that holds the class array keeps its reach rows when the merge's pick moves between two other modules" {
	const lifted = build(project("Shape", true));
	const idle = build(project("int32", true));
	assert lifted.ok && idle.ok, `both builds settle the alive set from their rows: ${lifted.log.substring(0, 400)} ## ${idle.log.substring(0, 400)}`;
	assert rowsOf(lifted, "c.ms").length > 0 && rowsOf(lifted, "c.ms") == rowsOf(idle, "c.ms"), `c's rows name the hook by its key: ${rowsOf(lifted, "c.ms")} ## ${rowsOf(idle, "c.ms")}`;
	assert rowsOf(lifted, "b.ms") == rowsOf(idle, "b.ms"), `b's rows name the hook by its key: ${rowsOf(lifted, "b.ms")} ## ${rowsOf(idle, "b.ms")}`;
}

test "under the lowered-units cache a module whose own copy of the hook gave way to the owner's keeps its reach rows when the owner moves" {
	const lifted = build(project("Shape", true), true);
	const idle = build(project("int32", true), true);
	assert lifted.ok && idle.ok, `both builds settle the alive set from their rows: ${lifted.log.substring(0, 400)} ## ${idle.log.substring(0, 400)}`;
	assert rowsOf(lifted, "c.ms").length > 0 && rowsOf(lifted, "c.ms") == rowsOf(idle, "c.ms"), `c's rows name the owner's routine by its key: ${rowsOf(lifted, "c.ms")} ## ${rowsOf(idle, "c.ms")}`;
}

function gridHolder(name: string): string {
	return `import { Shape } from "./shape";\nclass Rows${name} {\n\theld: Shape[][] = [];\n\tback: Unowned<Shape>[][] = [];\n}\nexport function ${name}(): int32 {\n\tconst rows = new Rows${name}();\n\trows.held.push([new Shape()]);\n\trows.back.push([rows.held[0][0]]);\n\tconst grid: Vec<Shape[]> = [[new Shape()]];\n\tconst back: Vec<Unowned<Shape>[]> = [[grid[0][0]]];\n\tlet g2: Vec<Shape[]> = grid;\n\tlet b2: Vec<Unowned<Shape>[]> = back;\n\tconst maybe: Vec<Shape[]> | string = g2.length > 0 ? g2 : "none";\n\tconst maybeBack: Vec<Unowned<Shape>[]> | string = b2.length > 0 ? b2 : "none";\n\tg2.push([]);\n\tb2.push([]);\n\treturn g2.length + b2.length + grid.length + back.length + rows.held.length + rows.back.length + (typeof maybe == "string" ? 0 : 1) + (typeof maybeBack == "string" ? 0 : 1);\n}\n`;
}

function gridProject(): HashMap<string, string> {
	const files = new HashMap<string, string>();
	files.set("shape.ms", SHAPE);
	files.set("a.ms", gridHolder("gridA"));
	files.set("b.ms", gridHolder("gridB"));
	files.set("main.ms", `import { gridA } from "./a";\nimport { gridB } from "./b";\nconsole.log(gridA() + gridB());\n`);
	return files;
}

test "under the lowered-units cache a hook key held only as a copy of a routine that shares its C name with another resolves to the owner's routine of its own key" {
	const built = build(gridProject(), true);
	assert built.ok, `the build settles the alive set from its rows: ${built.log.substring(0, 600)}`;
	const rebound = (built.rows.get("b.ms") ?? []).filter((r: string): boolean => r.startsWith("H\t") && r.split("\t")[5] == "#" && r.contains("copy|array:ref:array:") && r.contains("Shape"));
	assert rebound.length == 2, `b holds the owned and the unowned copy hook as rebound copies: ${rowsOf(built, "b.ms").substring(0, 600)}`;
	const reached = ["a.ms", "b.ms"].some((name: string): boolean => (built.rows.get(name) ?? []).some((r: string): boolean => r.contains("O:copy|array:ref:array:") && r.contains("Shape")));
	assert reached, `the settle reaches a rebound copy hook by its key: ${rowsOf(built, "b.ms").substring(0, 600)}`;
}
