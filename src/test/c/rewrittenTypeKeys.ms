// Passes rewrite types in place after a build first spells their keys (sink formals between transform and analysis, brand erasure
// in transform), so a rebuild that loads a module's units spells each type as the cold build does after the rewrite.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const ERRORS = `export interface Err {
	kind: int32;
	path: string;
	message: string;
}
export class Holder {
	s: string = "";
}
export function mkErr(kind: int32, path: string, msg: string): Err {
	return { kind, path, message: msg };
}
export function setS(h: Holder, v: string): void {
	h.s = v;
}
`;
const ERRORS_MAIN = `import { mkErr, Holder, setS } from "./lib";
const e = mkErr(1, "a", "b");
const h = new Holder();
setS(h, "x");
console.log(e.message, h.s);
`;

const METHOD = `export class Box {
	label: string = "";
	put(v: string): void {
		this.label = v;
	}
}
export function relabel(b: Box, v: string): Box {
	b.put(v);
	return b;
}
`;
const METHOD_MAIN = `import { Box, relabel } from "./lib";
const b = relabel(new Box(), "y");
console.log(b.label);
`;

const ACTOR = `export actor Keeper {
	label: string = "";
	put(v: string): void {
		this.label = v;
	}
	get(): string {
		return this.label;
	}
}
`;
const ACTOR_MAIN = `import { Keeper } from "./lib";
const k = new Keeper();
await k.put("w");
console.log(await k.get());
`;

const DOCS = `export enum DocKind { Nil, Text, Group }
export interface DocData {
	text?: string;
	children?: Doc[];
}
export class Doc {
	kind: DocKind = DocKind.Nil;
	data: DocData = {} as DocData;
}
function createDoc(kind: DocKind, data: DocData): Doc {
	const d = new Doc();
	d.kind = kind;
	d.data = data;
	return d;
}
export function docText(text: string): Doc {
	return createDoc(DocKind.Text, { text } as DocData);
}
export function docGroup(children: Doc[]): Doc {
	return createDoc(DocKind.Group, { children } as DocData);
}
`;
const DOCS_MAIN = `import { docText, docGroup } from "./lib";
const g = docGroup([docText("("), docText(")")]);
console.log(g.kind);
`;

const HELD = `export interface Note {
	text: string;
}
export function note(t: string): Note {
	return { text: t };
}
let onNote: ((t: string) => Note) | null = null;
export function install(): void {
	onNote = note;
}
export function fire(t: string): string {
	const f = onNote;
	return f == null ? "" : f(t).text;
}
`;
const HELD_MAIN = `import { install, fire } from "./lib";
install();
console.log(fire("z"));
`;

const BRANDED = `export type Id = string & { __brand: "Id" };
export function ids(): Id[] {
	const a: Id[] = [];
	a.push("x" as Id);
	return a;
}
export function first(list: Id[]): string {
	return list.length == 0 ? "" : list[0] as string;
}
`;
const BRANDED_MAIN = `import { ids, first } from "./lib";
console.log(first(ids()));
`;

function project(name: string, lib: string, main: string): string {
	const dir = `${root}/out/rewrittenTypeKeys/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, lib);
	writeFile(`${dir}/main.ms`, main);
	return dir;
}

function build(dir: string): string {
	const vars = [["MSC_LOWER_UNITS", `${dir}/units`], ["MSC_LOWER_UNITS_MODE", "rw"], ["MSC_LOWER_A", "1"], ["MSC_LOWER_A_CEILING", "1"], ["MSC_LOWER_UNITS_LIST", "1"], ["MSC_NO_GLOBAL_CACHE", "1"], ["MSC_CACHE_DIR", `${dir}/cache`]];
	for (const v of vars) env.set(v[0], v[1]);
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--time", "--output=prog"], dir);
	for (const v of vars) env.set(v[0], "");
	if (r.exitCode != 0) throw new Error(`${r.output}${r.errorOutput}`.substring(0, 1500));
	return `${r.output}${r.errorOutput}`;
}

function verdict(log: string, dir: string, file: string): string {
	for (const line of log.split("\n")) {
		if (line.startsWith(`analysed unit: green ${dir}/${file}`)) return "green";
		if (line.startsWith(`analysed unit: red ${dir}/${file}`)) return line.substring(`analysed unit: red ${dir}/${file}`.length);
	}
	return "none";
}

function otherTrees(log: string, dir: string): string[] {
	return log.split("\n").filter((line: string): boolean => line.startsWith(`analysed unit: same reads, another tree: ${dir}/`));
}

function rebuildDifference(name: string, lib: string, main: string): string {
	const dir = project(name, lib, main);
	build(dir);
	const second = build(dir);
	const differing = otherTrees(second, dir);
	if (differing.length > 0) return differing.join("\n");
	for (const file of ["lib.ms", "main.ms"]) if (verdict(second, dir, file) != "green") return `${file}: ${verdict(second, dir, file)}`;
	return "";
}

function differenceAfterImporterEdit(name: string, lib: string, main: string): string {
	const dir = project(name, lib, main);
	build(dir);
	writeFile(`${dir}/main.ms`, `${main}console.log("edited");\n`);
	build(dir);
	const third = build(dir);
	const differing = otherTrees(third, dir);
	if (differing.length > 0) return differing.join("\n");
	for (const file of ["lib.ms", "main.ms"]) if (verdict(third, dir, file) != "green") return `${file}: ${verdict(third, dir, file)}`;
	return "";
}

test "a routine whose formals turn sink keeps its analysed tree when its module is loaded" {
	const why = rebuildDifference("errors", ERRORS, ERRORS_MAIN);
	assert why == "", why;
}

test "a method whose formal turns sink keeps the trees of its module and its importer when they are loaded" {
	const why = rebuildDifference("method", METHOD, METHOD_MAIN);
	assert why == "", why;
}

test "an actor method whose formal turns sink keeps the trees of its module and its importer when they are loaded" {
	const why = rebuildDifference("actor", ACTOR, ACTOR_MAIN);
	assert why == "", why;
}

test "an importer transformed again while its callee's module is loaded sees the callee's sink formals" {
	const why = differenceAfterImporterEdit("importer", DOCS, DOCS_MAIN);
	assert why == "", why;
}

test "an importer transformed again while its method's module is loaded sees the method's sink formals" {
	const why = differenceAfterImporterEdit("importerMethod", METHOD, METHOD_MAIN);
	assert why == "", why;
}

test "a function value held in a nullable slot keeps its analysed tree when its module is loaded" {
	const why = rebuildDifference("held", HELD, HELD_MAIN);
	assert why == "", why;
}

test "an array of a branded element keeps its analysed tree when its module is loaded" {
	const why = rebuildDifference("branded", BRANDED, BRANDED_MAIN);
	assert why == "", why;
}
