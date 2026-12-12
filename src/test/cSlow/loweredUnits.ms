// A second process builds from the lowered units a first process wrote (MSC_LOWER_UNITS with
// MSC_LOWER_UNITS_MODE=write, then load) and must not be able to tell: every emitted C file and the
// build's own output are the same as a build with no flag. Each program has two or more modules and
// exercises something lowering publishes beside the tree: an inlined iterator another module offers,
// a lifted closure, a destructor hook on a generic instance two modules use, an override in an
// importer, an async routine, a macro, a union with inline variants.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	files: string[] = [];
	texts: string[] = [];
	output: string = "";
}

function filesUnder(dir: string, prefix: string, out: Built): void {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			filesUnder(`${dir}/${name.replace("/", "")}`, `${prefix}${name}`, out);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (!text.ok) continue;
		out.files.push(`${prefix}${name}`);
		out.texts.push(text.value);
	}
}

function build(dir: string, danger: boolean, mode: string, timed: boolean = false): Built {
	removeAll(`${dir}/out`);
	env.set("MSC_LOWER_UNITS", mode == "" ? "" : `${dir}/units`);
	env.set("MSC_LOWER_UNITS_MODE", mode);
	const args = ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"];
	if (timed) args.push("--time");
	const runArgs = ["run"];
	if (danger) {
		args.push("--danger");
		runArgs.push("--danger");
	}
	runArgs.push(`${dir}/main.ms`);
	const r = execFileResult(msc, args, dir);
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`;
	if (out.ok) {
		filesUnder(`${dir}/out`, "", out);
		if (mode == "") {
			const ran = execFileResult(msc, runArgs, dir);
			out.output = `${ran.exitCode}|${ran.output}`;
		}
	}
	env.set("MSC_LOWER_UNITS", "");
	env.set("MSC_LOWER_UNITS_MODE", "");
	return out;
}

function firstDifference(a: Built, b: Built): string {
	if (!a.ok || !b.ok) return `build failed: ${a.ok ? "" : a.log} ${b.ok ? "" : b.log}`.substring(0, 1500);
	if (a.files.length != b.files.length) return `${a.files.length} C files without the flag, ${b.files.length} with it`;
	for (let i = 0; i < a.files.length; i += 1) {
		if (a.files[i] != b.files[i]) return `file ${a.files[i]} against ${b.files[i]}`;
		if (a.texts[i] == b.texts[i]) continue;
		const x = a.texts[i].split("\n");
		const y = b.texts[i].split("\n");
		for (let k = 0; k < x.length && k < y.length; k += 1) {
			if (x[k] != y[k]) return `${a.files[i]}:${k + 1}: ${x[k]} | ${y[k]}`;
		}
		return `${a.files[i]}: lengths ${x.length} and ${y.length}`;
	}
	if (a.log != b.log) return `diagnostics ${a.log} against ${b.log}`.substring(0, 1500);
	return "";
}

function same(name: string, files: string[][], expected: string): string {
	for (const danger of [false, true]) {
		const dir = `${root}/out/loweredUnits/${name}${danger ? "Danger" : ""}`;
		removeAll(dir);
		ensureDir(dir);
		for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
		const plain = build(dir, danger, "");
		if (plain.files.length == 0) return `${name} emitted no C: ${plain.log}`.substring(0, 1500);
		if (!plain.output.startsWith("0|") || !plain.output.contains(expected)) return `${name}: ${plain.output}`;
		const written = build(dir, danger, "write");
		const wroteMoved = firstDifference(plain, written);
		if (wroteMoved != "") return `${name}${danger ? " --danger" : ""} writing: ${wroteMoved}`;
		if (readDir(`${dir}/units`).length == 0) return `${name}: no unit was written`;
		const loaded = build(dir, danger, "load");
		const moved = firstDifference(plain, loaded);
		if (moved != "") return `${name}${danger ? " --danger" : ""} loading: ${moved}`;
		const timed = build(dir, danger, "load", true);
		if (!timed.log.contains("lowered units loaded:")) return `${name}${danger ? " --danger" : ""}: the units were not loaded: ${timed.log}`.substring(0, 1500);
	}
	return "";
}

test "an inlined iterator another module offers is the same from loaded units" {
	const moved = same("iter", [
		["lib.ms", `export function* count(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) {
		yield i;
	}
}
export function* tail(this xs: string[], from: int32): Iterator<string> {
	for (let i: int32 = from; i < xs.length; i++) {
		yield xs[i];
	}
}
`],
		["main.ms", `import { count, tail } from "./lib";
let sum: int32 = 0;
for (const x of count(5)) {
	if (x == 3) break;
	sum += x;
}
let joined: string = "";
const words: string[] = ["a", "b", "c"];
for (const w of words.tail(1)) {
	joined = joined + w;
}
console.log(sum, joined);
`]], "3 bc\n");
	assert moved == "", moved;
}

test "a lifted closure and its env are the same from loaded units" {
	const moved = same("closure", [
		["lib.ms", `export function make(n: int32): () => int32 {
	let c: int32 = n;
	return (): int32 => {
		c += 1;
		return c;
	};
}
`],
		["main.ms", `import { make } from "./lib";
const f = make(5);
f();
console.log(f());
`]], "7\n");
	assert moved == "", moved;
}

test "a destructor hook of a generic instance two modules use is the same from loaded units" {
	const moved = same("hook", [
		["bag.ms", `export class Bag<T> {
	n: T;
	constructor(n: T) { this.n = n; }
	onDestroy(): void { console.log("bye"); }
}
`],
		["other.ms", `import { Bag } from "./bag";
export function useOther(): int32 {
	const b = new Bag<int32>(4);
	return b.n;
}
`],
		["main.ms", `import { Bag } from "./bag";
import { useOther } from "./other";
function use(): int32 {
	const b = new Bag<int32>(3);
	return b.n;
}
console.log(use(), useOther());
`]], "bye\nbye\n3 4\n");
	assert moved == "", moved;
}

test "a class with an override in an importer is the same from loaded units" {
	const moved = same("override", [
		["base.ms", `export class Shape {
	area(): int32 { return 1; }
	describe(): string { return "shape " + this.area().toString(); }
}
`],
		["main.ms", `import { Shape } from "./base";
class Square extends Shape {
	side: int32 = 3;
	area(): int32 { return this.side * this.side; }
}
const shapes: Shape[] = [new Shape(), new Square()];
for (const s of shapes) console.log(s.describe());
`]], "shape 1\nshape 9\n");
	assert moved == "", moved;
}

test "an async routine another module exports is the same from loaded units" {
	const moved = same("async", [
		["lib.ms", `export async function add(a: int32, b: int32): Promise<int32> {
	return a + b;
}
`],
		["main.ms", `import { add } from "./lib";
async function run(): Promise<void> {
	const x = await add(1, 2);
	console.log(x);
}
run();
`]], "3\n");
	assert moved == "", moved;
}

test "a macro expanded in an importer is the same from loaded units" {
	const moved = same("macro", [
		["first.ms", `import { Node, NodeKind } from "std/meta";

export macro pick(n: Node): Node {
	return { kind: NodeKind.NumberLiteral, line: n.line, column: n.column, value: 1 };
}
`],
		["main.ms", `import { pick } from "./first";
const a: number = pick(0);
console.log(a);
`]], "1\n");
	assert moved == "", moved;
}

test "a union with inline variants is the same from loaded units" {
	const moved = same("union", [
		["shapes.ms", `export type Shape = { kind: "circle", r: int32 } | { kind: "rect", w: int32, h: int32 };
export function area(s: Shape): int32 {
	if (s.kind == "circle") return s.r * s.r * 3;
	return s.w * s.h;
}
`],
		["main.ms", `import { Shape, area } from "./shapes";
const a: Shape = { kind: "circle", r: 2 };
const b: Shape = { kind: "rect", w: 3, h: 4 };
console.log(area(a), area(b));
`]], "12 12\n");
	assert moved == "", moved;
}

test "an actor class built in an importer is the same from loaded units" {
	const moved = same("actor", [
		["keeper.ms", `export actor Keeper {
	last: string = "";
	put(name: string): void { this.last = name; }
	get(): string { return this.last; }
}
`],
		["main.ms", `import { Keeper } from "./keeper";
async function main(): Promise<void> {
	const k = new Keeper();
	k.put("x");
	console.log(await k.get());
}
await main();
`]], "x\n");
	assert moved == "", moved;
}
