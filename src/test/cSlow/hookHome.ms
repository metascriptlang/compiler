// A lifted hook (anonymous struct, tuple, generic instance) and its TypeInfo belong to the modules whose
// lowering needs them, so a module's C never depends on which sibling the build lowered first. Each test
// builds a small project with the compiler under test ($MSC, else `./msc`) and reads the C of each module.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function sibling(name: string, tag: string, n: int32): string {
	return `export function ${name}(): int32 {
	const xs: { s: string, n: int32 }[] = [{ s: "${tag}" + String(${n}), n: ${n} }];
	const t: [string, int32] = ["${tag}" + String(${n}), ${n}];
	return (xs.length + t[1]) as int32;
}
`;
}

function genericSibling(name: string, tag: string, n: int32): string {
	return `import { Pair } from "./rec";
export function ${name}(): int32 {
	const p: Pair<string> = { x: "${tag}" + String(${n}), y: "z" };
	return p.x.length as int32;
}
`;
}

function arraySibling(name: string, tag: string): string {
	return `import { Node } from "./cyc";
export function ${name}(): int32 {
	const xs: [string, int32][] = [["${tag}", 1]];
	const ns: Node[] = [new Node()];
	ns[0].next = ns[0];
	return (xs.length + ns.length) as int32;
}
`;
}

function arrayProject(name: string): string {
	const dir = `${root}/out/hookHome/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/cyc.ms`, "export class Node { next: Node | null = null; tag: int32 = 0; }\n");
	writeFile(`${dir}/a.ms`, arraySibling("fa", "a"));
	writeFile(`${dir}/b.ms`, arraySibling("fb", "b"));
	writeFile(`${dir}/mainAB.ms`, "import { fa } from \"./a\";\nimport { fb } from \"./b\";\nconsole.log(fa() + fb());\n");
	writeFile(`${dir}/mainBA.ms`, "import { fb } from \"./b\";\nimport { fa } from \"./a\";\nconsole.log(fa() + fb());\n");
	return dir;
}

function moduleQualifiedHooks(files: HashMap<string, string>): string {
	if (files.has("BUILD-FAILED")) return files.get("BUILD-FAILED")!;
	let report = "";
	for (const file of files.keys()) {
		for (const line of files.get(file)!.split("\n")) {
			const open = line.indexOf("(");
			const name = line.startsWith("void ") && open > 5 ? line.substring(5, open) : "";
			for (const hook of ["Destroy__", "Copy__", "Sink__", "WasMoved__", "Trace__", "Custody__"]) {
				if ((name.contains("Array") && name.contains(hook)) || line.contains(`RefCell${hook}`)) report += `${file}: ${line.trim()}\n`;
			}
		}
	}
	return report;
}

function project(name: string): string {
	const dir = `${root}/out/hookHome/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/a.ms`, sibling("fa", "a", 1));
	writeFile(`${dir}/b.ms`, sibling("fb", "b", 2));
	writeFile(`${dir}/rec.ms`, "export interface Pair<T> { x: T; y: T; }\n");
	writeFile(`${dir}/ga.ms`, genericSibling("ga", "a", 1));
	writeFile(`${dir}/gb.ms`, genericSibling("gb", "b", 22));
	writeFile(`${dir}/mainA.ms`, "import { fa } from \"./a\";\nconsole.log(fa());\n");
	writeFile(`${dir}/mainAB.ms`, "import { fa } from \"./a\";\nimport { fb } from \"./b\";\nconsole.log(fa() + fb());\n");
	writeFile(`${dir}/mainBA.ms`, "import { fb } from \"./b\";\nimport { fa } from \"./a\";\nconsole.log(fa() + fb());\n");
	writeFile(`${dir}/gmainA.ms`, "import { ga } from \"./ga\";\nconsole.log(ga());\n");
	writeFile(`${dir}/gmainAB.ms`, "import { ga } from \"./ga\";\nimport { gb } from \"./gb\";\nconsole.log(ga() + gb());\n");
	writeFile(`${dir}/gmainBA.ms`, "import { gb } from \"./gb\";\nimport { ga } from \"./ga\";\nconsole.log(ga() + gb());\n");
	return dir;
}

function emitted(dir: string, entry: string): HashMap<string, string> {
	const files = new HashMap<string, string>();
	removeAll(`${dir}/out`);
	const r = execFileResult(msc, ["build", `${dir}/${entry}.ms`, "--emit=c", "--output=prog"], dir);
	if (r.exitCode != 0) {
		files.set("BUILD-FAILED", `${entry}: ${r.output}${r.errorOutput}`);
		return files;
	}
	for (const name of readDir(`${dir}/out/debug`)) {
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/out/debug/${name}`);
		if (text.ok) files.set(name, text.value);
	}
	return files;
}

function moduleC(files: HashMap<string, string>, module: string): string {
	if (files.has("BUILD-FAILED")) return `BUILD-FAILED ${files.get("BUILD-FAILED")!}`;
	for (const name of files.keys()) {
		if (name == `${module}Oms.c` || name.endsWith(`Z${module}Oms.c`)) return files.get(name)!;
	}
	return `BUILD-FAILED no C for ${module}`;
}

function definedName(line: string): string {
	if (!line.endsWith(") {")) return "";
	const open = line.indexOf("(");
	if (open < 0) return "";
	const head = line.substring(0, open);
	const space = head.lastIndexOf(" ");
	return space < 0 ? head : head.substring(space + 1);
}

function duplicateDefinitions(files: HashMap<string, string>, stem: string, hook: string): string {
	if (files.has("BUILD-FAILED")) return files.get("BUILD-FAILED")!;
	const seen = new HashMap<string, string>();
	let found = 0;
	let report = "";
	for (const file of files.keys()) {
		for (const line of files.get(file)!.split("\n")) {
			const name = definedName(line);
			if (name == "" || !name.contains(stem) || !name.endsWith(hook)) continue;
			found += 1;
			const first = seen.get(name);
			if (first != null) report += `${name} is defined in ${first} and ${file}\n`;
			else seen.set(name, file);
		}
	}
	return found == 0 ? `no definition of a ${stem}…${hook} hook` : report;
}

function typeInfoOwner(files: HashMap<string, string>, stem: string): string {
	if (files.has("BUILD-FAILED")) return files.get("BUILD-FAILED")!;
	for (const file of files.keys()) {
		for (const line of files.get(file)!.split("\n")) {
			if (line.startsWith(`msTypeInfo ${stem}`) && line.contains("TypeInfo = {")) return file;
		}
	}
	return `no TypeInfo definition for ${stem}`;
}

function runs(dir: string, entry: string): string {
	removeAll(`${dir}/out`);
	const built = execFileResult(msc, ["build", `${dir}/${entry}.ms`, "--output=prog"], dir);
	if (built.exitCode != 0) return `BUILD-FAILED ${built.output}${built.errorOutput}`;
	const ran = execFileResult(`${dir}/prog`, [], dir);
	return ran.exitCode == 0 ? ran.output.trim() : `exit ${ran.exitCode} ${ran.output}${ran.errorOutput}`;
}

function sameC(label: string, left: string, right: string): string {
	if (left.startsWith("BUILD-FAILED") || right.startsWith("BUILD-FAILED")) return left + right;
	return left == right ? "" : `${label}:\n--- first\n${left}\n--- second\n${right}`;
}

test "a sibling's lifted structural hooks do not depend on whether or in which order the other sibling is built" {
	const dir = project("structural");
	const alone = emitted(dir, "mainA");
	const ab = emitted(dir, "mainAB");
	const ba = emitted(dir, "mainBA");
	const first = sameC("a's C changes when b is built after it", moduleC(alone, "a"), moduleC(ab, "a"));
	assert first == "", first;
	const second = sameC("a's C changes when b is built before it", moduleC(alone, "a"), moduleC(ba, "a"));
	assert second == "", second;
	const order = sameC("b's C changes with the import order of its siblings", moduleC(ab, "b"), moduleC(ba, "b"));
	assert order == "", order;
}

test "two siblings lifting the same structural hooks link one definition of each and run" {
	const dir = project("structuralLink");
	for (const entry of ["mainAB", "mainBA"]) {
		const files = emitted(dir, entry);
		const anon = duplicateDefinitions(files, "msAnon_", "Destroy");
		assert anon == "", anon;
		const tuple = duplicateDefinitions(files, "msTuple_", "Destroy");
		assert tuple == "", tuple;
	}
	assert runs(dir, "mainAB") == "5", "mainAB prints fa() + fb()";
	assert runs(dir, "mainBA") == "5", "mainBA prints fa() + fb()";
}

test "a sibling's generic instance hooks do not depend on whether or in which order the other sibling is built" {
	const dir = project("generic");
	const alone = emitted(dir, "gmainA");
	const ab = emitted(dir, "gmainAB");
	const ba = emitted(dir, "gmainBA");
	const first = sameC("ga's C changes when gb is built after it", moduleC(alone, "ga"), moduleC(ab, "ga"));
	assert first == "", first;
	const second = sameC("ga's C changes when gb is built before it", moduleC(alone, "ga"), moduleC(ba, "ga"));
	assert second == "", second;
	const order = sameC("gb's C changes with the import order of its siblings", moduleC(ab, "gb"), moduleC(ba, "gb"));
	assert order == "", order;
	for (const files of [ab, ba]) {
		const pair = duplicateDefinitions(files, "Pair", "Destroy");
		assert pair == "", pair;
	}
	assert runs(dir, "gmainBA") == "5", "gmainBA prints ga() + gb()";
}

test "the TypeInfo of a lifted anonymous struct has the same owner whichever sibling is imported first" {
	const dir = project("typeInfo");
	const ab = typeInfoOwner(emitted(dir, "mainAB"), "msAnon_");
	const ba = typeInfoOwner(emitted(dir, "mainBA"), "msAnon_");
	assert ab.endsWith(".c") && ab == ba, `owner after a then b: ${ab}; after b then a: ${ba}`;
}

test "array and ref-array cell hooks two siblings both lift are named by content, defined once, and run in either import order" {
	const dir = arrayProject("arrayHooks");
	for (const entry of ["mainAB", "mainBA"]) {
		const files = emitted(dir, entry);
		const qualified = moduleQualifiedHooks(files);
		assert qualified == "", `${entry} names an array hook after a module:\n${qualified}`;
		const seq = duplicateDefinitions(files, "Array_", "Destroy");
		assert seq == "", seq;
		const trace = duplicateDefinitions(files, "RefCell", "Trace");
		assert trace == "", trace;
	}
	assert runs(dir, "mainAB") == "4", "mainAB prints fa() + fb()";
	assert runs(dir, "mainBA") == "4", "mainBA prints fa() + fb()";
}

function cellProject(name: string, b: string, z: string): string {
	const dir = `${root}/out/hookHome/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/b.ms`, b);
	writeFile(`${dir}/z.ms`, z);
	writeFile(`${dir}/mainB.ms`, "import { fb } from \"./b\";\nconsole.log(await fb());\n");
	writeFile(`${dir}/mainBZ.ms`, "import { fb } from \"./b\";\nimport { fz } from \"./z\";\nconsole.log(await fb() + await fz());\n");
	writeFile(`${dir}/mainZB.ms`, "import { fz } from \"./z\";\nimport { fb } from \"./b\";\nconsole.log(await fz() + await fb());\n");
	return dir;
}

function definesOwnCell(c: string, stem: string): string {
	if (c.startsWith("BUILD-FAILED")) return c;
	for (const line of c.split("\n")) {
		if (line.startsWith(`static msTypeInfo ${stem}`) && line.contains("TypeInfo = {")) return "";
	}
	return `no static ${stem}…TypeInfo definition in:\n${c}`;
}

function cellTypeInfoChanges(dir: string, stem: string): string {
	const alone = moduleC(emitted(dir, "mainB"), "b");
	const bz = moduleC(emitted(dir, "mainBZ"), "b");
	const zb = moduleC(emitted(dir, "mainZB"), "b");
	return definesOwnCell(alone, stem)
		+ sameC("b's C changes when z boxes the same cell after it", alone, bz)
		+ sameC("b's C changes when z boxes the same cell before it", alone, zb);
}

test "a ref-array cell TypeInfo is defined by each module that boxes it, so a sibling boxing the same cell leaves the module's C unchanged" {
	const dir = cellProject("refArrayCell",
		"export class Item { constructor(public n: string) {} }\nexport async function loadB(): Promise<Item[]> { return [new Item(\"b\")]; }\nexport async function fb(): Promise<number> { const r = await loadB(); return r.length; }\n",
		"import { Item } from \"./b\";\nexport async function loadZ(): Promise<Item[]> { return [new Item(\"z\")]; }\nexport async function fz(): Promise<number> { const r = await loadZ(); return r.length; }\n");
	const changes = cellTypeInfoChanges(dir, "msRefArray_");
	assert changes == "", changes;
	assert runs(dir, "mainBZ") == "2", "mainBZ prints fb() + fz()";
	assert runs(dir, "mainZB") == "2", "mainZB prints fz() + fb()";
}

test "an Arc cell TypeInfo is defined by each module that boxes it, so a sibling boxing the same cell leaves the module's C unchanged" {
	const dir = cellProject("arcCell",
		"export struct Payload { s: string; n: int32; }\nexport async function fb(): Promise<int32> { const a: Arc<Payload> = new Arc({ s: \"b\" + String(1), n: 1 }); return a.n; }\n",
		"import { Payload } from \"./b\";\nexport async function fz(): Promise<int32> { const a: Arc<Payload> = new Arc({ s: \"z\" + String(2), n: 2 }); return a.n; }\n");
	const changes = cellTypeInfoChanges(dir, "msArcCell_");
	assert changes == "", changes;
	assert runs(dir, "mainBZ") == "3", "mainBZ prints fb() + fz()";
	assert runs(dir, "mainZB") == "3", "mainZB prints fz() + fb()";
}
