import { compileRaiser, compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { CliOptions, newCliOptions } from "../../compiler/options";
import { createBuildSession, BuildSession, CompileArena } from "../../compiler/buildSession";
import { RaiserBuiltChunks, linkRaiserChunks } from "../../codegen/raiser/chunks";
import { encodeRaiserChunk, encodeRaiserProgram } from "../../raiser/chunk";
import { RaiserModule } from "../../raiser/module";
import { KeyedOp } from "../../codegen/c/types";
import { Symbol, Type } from "../../ast/node";
import { mkdirExclusive, ensureDir, removeAll, writeFile, readFile } from "std/fs";
import { tmpDir } from "std/os";
import { BUILD_STOPPED } from "../../compiler/io";
import { flowsEnable, flowRowsText } from "../../compiler/flows";

const FIXTURES = "src/test/hcr/fixtures";

const SHAPES = `export class Shape {
	side: int32;
	constructor(side: int32) {
		this.side = side;
	}
	area(): int32 {
		return 0;
	}
	describe(): string {
		return \`shape \${this.area()}\`;
	}
}

export class Square extends Shape {
	area(): int32 {
		return this.side * this.side;
	}
}

export class Box<T> {
	value: T;
	constructor(value: T) {
		this.value = value;
	}
	get(): T {
		return this.value;
	}
}

let made: int32 = 0;

export function make(side: int32): Shape {
	made += 1;
	return side > 2 ? new Square(side) : new Shape(side);
}

export function madeCount(): int32 {
	return made;
}

export function counter(): () => int32 {
	let n: int32 = 0;
	return (): int32 => {
		n += 1;
		return n;
	};
}

export function twice<T>(f: (x: T) => T, x: T): T {
	return f(f(x));
}
`;

const MAIN = `import { Square, Box, make, madeCount, counter, twice } from "./shapes";

function inc(x: int32): int32 {
	return x + 1;
}

function calls(): int32 {
	static let seen: int32 = 0;
	seen += 1;
	return seen;
}

const shapes = [make(2), make(3)];
for (const s of shapes) console.log(s.describe(), s instanceof Square);
const boxes = new Map<string, Box<int32>>();
boxes.set("a", new Box<int32>(4));
const next = counter();
next();
console.log(new Box<string>("hi").get(), boxes.get("a")!.get(), next(), twice(inc, 5), madeCount());
const f: (x: int32) => int32 = inc;
console.log(f(41));
try {
	throw new Error("boom");
} catch (e) {
	console.log((e as Error).message);
}
calls();
console.log(calls());
`;

const INDIRECT_MAIN = `import { hcrIndirectValue, hcrShapeValue, hcrTickValue, hcrErrorValue } from "./app";

console.log(hcrIndirectValue(), hcrShapeValue(), hcrTickValue(), hcrTickValue(), hcrErrorValue());
`;

const NEW_INSTANCE_MAIN = `import { run } from "./logic";

console.log(run(), run());
`;

const REGISTRY_MAIN = `import { runA } from "./a";
import { runB } from "./b";
import { hitCount } from "./cell";

console.log(runA(), runB(), hitCount());
`;

const SLOTS = `export class Slot<E> {
	setup: () => E;
	constructor(setup: () => E) {
		this.setup = setup;
	}
}

export function slotOf<E>(setup: () => E): Slot<E> {
	return new Slot<E>(setup);
}

function envOf<E>(slot: Slot<E>): E {
	return slot.setup();
}

export function render<E>(slot: Slot<E>, use: (env: E) => int32): int32 {
	return use(envOf(slot));
}
`;

const PRESSING_VIEW = `import { slotOf, render } from "../lib/slots";

export function run(): int32 {
	let count: int32 = 1;
	const press = (): void => {
		count += 1;
	};
	return render(slotOf(() => ({ count, press })), (env): int32 => {
		env.press();
		return env.count;
	});
}
`;

const THROWING_VIEW = `import { slotOf, render } from "../lib/slots";

export function run(): int32 {
	let count: int32 = 1;
	return render(slotOf(() => ({ count })), (env): int32 => {
		if (env.count > 5) throw new Error("press failed");
		return env.count;
	});
}
`;

const FLOW = `function mapAll<T, U>(each: () => T[], f: (item: T, i: int32) => U): U[] {
	const out: U[] = [];
	const xs = each();
	for (let i: int32 = 0; i < xs.length; i += 1) out.push(f(xs[i], i));
	return out;
}

export function For<T>(each: () => T[], children: (item: T) => int32): int32 {
	let total: int32 = 0;
	for (const n of mapAll<T, int32>(each, (item: T, i: int32): int32 => children(item) + i)) total += n;
	return total;
}

export function plain(): int32 {
	return 1;
}
`;

const FLOW_USED_BY_LIBRARY = FLOW + `
export function libraryNames(): int32 {
	return For<string>((): string[] => ["lib"], (s: string): int32 => s.length);
}
`;

// An async routine of the library, as Neon's flow.ms has: its resume routine is lifted after the async split, numbered after
// every closure the first lift numbered, the app's instances among them.
const FLOW_WITH_LATER_CLOSURE = FLOW + `
export async function later(): Promise<int32> {
	await Promise.resolve(0);
	return 1;
}
`;

const BOX_WITH_LATER_ASYNC = `export class Box<T> {
	value: T;
	constructor(value: T) {
		this.value = value;
	}
	measure(f: (x: T) => int32): int32 {
		const read = (): int32 => f(this.value);
		return read();
	}
}

export function plain(): int32 {
	return 1;
}

export async function later(): Promise<int32> {
	await Promise.resolve(0);
	return 1;
}
`;

const BOX_VIEW = `import { plain, Box } from "../lib/flow";

export function run(): int32 {
	return plain() + new Box<string>("xy").measure((s: string): int32 => s.length);
}
`;

const PLAIN_VIEW = `import { plain } from "../lib/flow";

export function run(): int32 {
	return plain();
}
`;

const NAMES_VIEW = `import { plain, For } from "../lib/flow";

export function run(): int32 {
	const names: string[] = ["x", "yy"];
	return plain() + For<string>((): string[] => names, (s: string): int32 => s.length);
}
`;

const ITEMS_VIEW = `import { plain, For } from "../lib/flow";

class Item {
	label: string = "item";
}

export function run(): int32 {
	const items: Item[] = [new Item()];
	return plain() + For<Item>((): Item[] => items, (item: Item): int32 => item.label.length);
}
`;

function freshDir(tag: string): string {
	const dir = `${tmpDir()}/ms-raiserChunks-${tag}-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	return dir;
}

function fixture(path: string): string {
	const text = readFile(`${FIXTURES}/${path}`);
	if (!text.ok) throw new Error(`cannot read fixture ${path}`);
	return text.value;
}

function writeProject(dir: string, files: string[][]): string {
	for (const f of files) {
		const path = `${dir}/${f[0]}`;
		const slash = path.lastIndexOf("/");
		if (!ensureDir(path.slice(0, slash)).ok || !writeFile(path, f[1]).ok) throw new Error(`cannot write ${path}`);
	}
	return `${dir}/${files[0][0]}`;
}

function printed(mod: RaiserModule): string {
	let out = "";
	const ctx = runRaiser(mod, ["main"], (text: string): void => {
		out = out + text + "\n";
	});
	if (ctx.lastError != "") out = out + `error: ${ctx.lastError}\n`;
	return out;
}

interface Encoded {
	ids: string[];
	bytes: uint8[][];
}

function encoded(built: RaiserBuiltChunks): Encoded {
	const set = built.set;
	const ids: string[] = [];
	const bytes: uint8[][] = [];
	for (const c of set.chunks) {
		ids.push(c.id);
		bytes.push(encodeRaiserChunk(c));
	}
	ids.push("<program>");
	bytes.push(encodeRaiserProgram(set));
	return { ids, bytes };
}

function sameBytes(a: uint8[], b: uint8[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) if (a[i] != b[i]) return false;
	return true;
}

function changed(before: Encoded, after: Encoded): string {
	const out: string[] = [];
	for (let i = 0; i < after.ids.length; i += 1) {
		const at = before.ids.indexOf(after.ids[i]);
		if (at < 0 || !sameBytes(before.bytes[at], after.bytes[i])) out.push(after.ids[i]);
	}
	for (const id of before.ids) if (!after.ids.includes(id)) out.push(id);
	return out.join(",");
}

function chunksOf(entry: string, session: BuildSession = createBuildSession(true), opts: CliOptions = newCliOptions()): Encoded {
	return encoded(compileRaiserChunks(entry, opts, session));
}

function bothWays(files: string[][]): string {
	const dir = freshDir("parity");
	try {
		const entry = writeProject(dir, files);
		const direct = printed(compileRaiser(entry, newCliOptions()));
		const linked = printed(linkRaiserChunks(compileRaiserChunks(entry, newCliOptions())).module);
		if (direct != linked) return `direct:\n${direct}chunks:\n${linked}`;
		return direct;
	} finally {
		removeAll(dir);
	}
}

function editChanges(files: string[][], entryAt: string, edit: string[][]): string {
	const dir = freshDir("edit");
	try {
		writeProject(dir, files);
		const entry = `${dir}/${entryAt}`;
		const session = createBuildSession(true);
		const before = chunksOf(entry, session);
		writeProject(dir, edit);
		return changed(before, chunksOf(entry, session));
	} finally {
		removeAll(dir);
	}
}

function indirectFiles(): string[][] {
	return [["main.ms", INDIRECT_MAIN], ["app.ms", fixture("indirect/app.ms")], ["logic.ms", fixture("indirect/logic.ms")], ["shapes.ms", fixture("indirect/shapes.ms")], ["hostCalls.h", fixture("indirect/hostCalls.h")]];
}

function newInstanceFiles(): string[][] {
	return [["app/main.ms", NEW_INSTANCE_MAIN], ["app/build.ms", fixture("newInstance/app/build.ms")], ["app/logic.ms", fixture("newInstance/app/logic.ms")], ["lib/cell.ms", fixture("newInstance/lib/cell.ms")]];
}

function registryFiles(): string[][] {
	return [["main.ms", REGISTRY_MAIN], ["build.ms", fixture("registryGeneric/build.ms")], ["a.ms", fixture("registryGeneric/a.ms")], ["b.ms", fixture("registryGeneric/b.ms")], ["cell.ms", fixture("registryGeneric/cell.ms")]];
}

function viewFiles(): string[][] {
	return [["app/main.ms", "import { run } from \"./view\";\n\nconsole.log(run());\n"], ["app/build.ms", fixture("newInstance/app/build.ms")], ["app/view.ms", PRESSING_VIEW], ["lib/slots.ms", SLOTS]];
}

function flowFiles(flow: string, view: string): string[][] {
	return [["app/main.ms", "import { run } from \"./view\";\n\nconsole.log(run());\n"], ["app/build.ms", fixture("newInstance/app/build.ms")], ["app/view.ms", view], ["lib/flow.ms", flow]];
}

function editSteps(files: string[][], entryAt: string, edits: string[][][]): string {
	const dir = freshDir("steps");
	try {
		writeProject(dir, files);
		const entry = `${dir}/${entryAt}`;
		const session = createBuildSession(true);
		let before = chunksOf(entry, session);
		const steps: string[] = [];
		for (const edit of edits) {
			writeProject(dir, edit);
			const after = chunksOf(entry, session);
			steps.push(changed(before, after));
			before = after;
		}
		return steps.join(" | ");
	} finally {
		removeAll(dir);
	}
}

function routinesOf(files: string[][], entryAt: string, chunkId: string, prefix: string): string {
	const dir = freshDir("routines");
	try {
		writeProject(dir, files);
		const built = compileRaiserChunks(`${dir}/${entryAt}`, newCliOptions());
		const names: string[] = [];
		for (const c of built.set.chunks) {
			if (c.id != chunkId) continue;
			for (const f of c.functions) if (f.source.name.startsWith(prefix)) names.push(f.source.name);
		}
		return names.join(",");
	} finally {
		removeAll(dir);
	}
}

function sameOutput(files: string[][]): string {
	const out = bothWays(files);
	return out.startsWith("direct:") || out.includes("error") || out == "" ? out : "";
}

test "a program linked from its chunks prints what the direct compile prints" {
	const out = sameOutput([["main.ms", MAIN], ["shapes.ms", SHAPES]]);
	assert out == "", out;
}

test "the hcr fixture shapes print through their chunks what they print directly" {
	const indirect = sameOutput(indirectFiles());
	assert indirect == "", indirect;
	const instances = sameOutput(newInstanceFiles());
	assert instances == "", instances;
	const generic = sameOutput(registryFiles());
	assert generic == "", generic;
}

test "a body edit changes only the edited module's chunk" {
	const indirect = editChanges(indirectFiles(), "main.ms", [["logic.ms", fixture("indirect/logicBodyEdit.ms")]]);
	assert indirect == "logic.ms", indirect;
	const generic = editChanges(registryFiles(), "main.ms", [["cell.ms", fixture("registryGeneric/cellBody.ms")]]);
	assert generic == "cell.ms", generic;
}

test "a function or a global added to one module changes only that module's chunk" {
	const grown = fixture("indirect/logic.ms") + "\nlet spare: int32 = 4;\n\nexport function extra(): int32 {\n\treturn spare;\n}\n";
	const added = editChanges(indirectFiles(), "main.ms", [["logic.ms", grown]]);
	assert added == "logic.ms", added;
}

test "new instances over a module's own types stay in that module's chunk" {
	const tagged = editChanges(newInstanceFiles(), "app/main.ms", [["app/logic.ms", fixture("newInstance/app/logicTag.ms")]]);
	assert tagged == "logic.ms", tagged;
	const requested = editChanges(registryFiles(), "main.ms", [["a.ms", fixture("registryGeneric/aEdit.ms")]]);
	assert requested == "a.ms", requested;
}

test "a handler edit that changes the captured environment of a library generic changes only the app chunk" {
	const out = sameOutput(viewFiles());
	assert out == "", out;
	const thrown = editChanges(viewFiles(), "app/main.ms", [["app/view.ms", THROWING_VIEW]]);
	assert thrown == "view.ms", thrown;
}

test "an app edit that starts and stops using a library generic with callbacks changes only the app chunk" {
	const out = sameOutput(flowFiles(FLOW, NAMES_VIEW));
	assert out == "", out;
	const names = editSteps(flowFiles(FLOW, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", NAMES_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	assert names == "view.ms | view.ms", names;
	const items = editSteps(flowFiles(FLOW, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", ITEMS_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	assert items == "view.ms | view.ms", items;
}

test "a library that uses its own generic over string keeps that instance when the app starts and stops using it" {
	const out = sameOutput(flowFiles(FLOW_USED_BY_LIBRARY, NAMES_VIEW));
	assert out == "", out;
	const kept = routinesOf(flowFiles(FLOW_USED_BY_LIBRARY, PLAIN_VIEW), "app/main.ms", "../lib/flow.ms", "For_");
	assert kept != "", "the library chunk holds no instance of For";
	const steps = editSteps(flowFiles(FLOW_USED_BY_LIBRARY, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", NAMES_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	assert steps == "view.ms | view.ms", steps;
}

test "every app chunk is the same from a fresh compile, a warm session and another path" {
	const first = freshDir("fresh");
	const second = freshDir("moved");
	try {
		const entry = writeProject(first, registryFiles());
		const fresh = chunksOf(entry);
		const session = createBuildSession(true);
		const warmFirst = chunksOf(entry, session);
		const warmAgain = chunksOf(entry, session);
		const moved = chunksOf(writeProject(second, registryFiles()));
		assert changed(fresh, warmFirst) == "", changed(fresh, warmFirst);
		assert changed(fresh, warmAgain) == "", changed(fresh, warmAgain);
		assert changed(fresh, moved) == "", changed(fresh, moved);
	} finally {
		removeAll(first);
		removeAll(second);
	}
}

test "library chunks are the same from a fresh compile and from later compiles in one session" {
	const dir = freshDir("library");
	const other = freshDir("other");
	try {
		const entry = writeProject(dir, registryFiles());
		const otherEntry = writeProject(other, [["main.ms", "const m = new Map<string, int32>();\nm.set(\"a\", 1);\nconst xs: int32[] = [3, 1, 2];\nxs.sort((a: int32, b: int32): number => a - b);\nconsole.log(m.size, xs.join(\",\"));\n"]]);
		const fresh = chunksOf(entry);
		const session = createBuildSession(true);
		chunksOf(entry, session);
		const second = chunksOf(entry, session);
		chunksOf(otherEntry, session);
		const third = chunksOf(entry, session);
		assert changed(fresh, second) == "", changed(fresh, second);
		assert changed(fresh, third) == "", changed(fresh, third);
	} finally {
		removeAll(dir);
		removeAll(other);
	}
}

test "an app edit that starts and stops using a library generic leaves the library's async routines where they were" {
	const names = editSteps(flowFiles(FLOW_WITH_LATER_CLOSURE, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", NAMES_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	assert names == "view.ms | view.ms", names;
	const boxes = editSteps(flowFiles(BOX_WITH_LATER_ASYNC, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", BOX_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	assert boxes == "view.ms | view.ms", boxes;
	const out = sameOutput(flowFiles(BOX_WITH_LATER_ASYNC, BOX_VIEW));
	assert out == "", out;
}

// The checker accepts this; the lowering refuses it, after a kept session's lowering has started writing over what the check left.
const REFUSED_WHILE_LOWERING = `type Fd = distinct int32;
function onDestroy(this x: Fd): void { console.log("close"); }
function open(n: int32): Fd { return n as Fd; }
function fds(): void { const xs: Fd[] = [open(1), open(2)]; console.log(xs.length.toString()); }
fds();
`;

test "a compile the lowering refuses leaves the session's next compile the same as a fresh one" {
	const dir = freshDir("refused");
	try {
		const entry = writeProject(dir, registryFiles());
		const fresh = chunksOf(entry);
		const session = createBuildSession(true);
		chunksOf(entry, session);
		writeFile(entry, REGISTRY_MAIN + REFUSED_WHILE_LOWERING);
		let stopped = "compiled";
		const opts = newCliOptions();
		opts.recoverable = true;
		try {
			chunksOf(entry, session, opts);
		} catch (e) {
			stopped = e.message;
		}
		assert stopped == BUILD_STOPPED, stopped;
		writeFile(entry, REGISTRY_MAIN);
		const again = chunksOf(entry, session);
		assert changed(fresh, again) == "", changed(fresh, again);
	} finally {
		removeAll(dir);
	}
}

const CHAIN_LEAF = "export function leaf(): int32 {\n\treturn 1;\n}\n";
const CHAIN_MID = "import { leaf } from \"./leaf\";\n\nexport function mid(): int32 {\n\treturn leaf() + 1;\n}\n";

function chainMain(n: int32): string {
	return `import { mid } from "./mid";\n\nconsole.log(mid() + ${n});\n`;
}

// The routine writes a variable no earlier text of it wrote, so what its callers read of it changes.
function writing(source: string, n: int32): string {
	return source.replace("\treturn 1;", `\tseen${n} = 1;\n\treturn 1;`) + `\nlet seen${n}: int32 = 0;\n`;
}

function chainFiles(): string[][] {
	return [["main.ms", chainMain(0)], ["mid.ms", CHAIN_MID], ["leaf.ms", CHAIN_LEAF]];
}

function chunkName(id: string): string {
	const slash = id.lastIndexOf("/");
	return slash >= 0 ? id.slice(slash + 1, id.length) : id;
}

function rebuilt(before: RaiserBuiltChunks, after: RaiserBuiltChunks): string {
	const out: string[] = [];
	for (const c of after.set.chunks) {
		let kept = false;
		for (const b of before.set.chunks) if (b === c) kept = true;
		if (!kept) out.push(chunkName(c.id));
	}
	return out.join(",");
}

function rebuiltSteps(files: string[][], entryAt: string, edits: string[][][]): string {
	const dir = freshDir("rebuilt");
	try {
		writeProject(dir, files);
		const entry = `${dir}/${entryAt}`;
		const session = createBuildSession(true);
		let before = compileRaiserChunks(entry, newCliOptions(), session);
		const steps: string[] = [];
		const kept: Encoded[] = [];
		for (const edit of edits) {
			writeProject(dir, edit);
			const after = compileRaiserChunks(entry, newCliOptions(), session);
			steps.push(rebuilt(before, after));
			kept.push(encoded(after));
			before = after;
		}
		writeProject(dir, files);
		for (let i = 0; i < edits.length; i += 1) {
			writeProject(dir, edits[i]);
			const drift = changed(chunksOf(entry), kept[i]);
			if (drift != "") steps[i] = `${steps[i]} differs from a fresh compile: ${drift}`;
		}
		return steps.join(" | ");
	} finally {
		removeAll(dir);
	}
}

test "an edit to the entry builds only the entry's chunk again, the same as a fresh compile" {
	const steps = rebuiltSteps(chainFiles(), "main.ms", [[["main.ms", chainMain(1)]], [["main.ms", chainMain(2)]]]);
	assert steps == "main.ms | main.ms", steps;
}

test "an edit to an imported module builds that module and the modules whose lowering read it again, the same as a fresh compile" {
	const leaf = rebuiltSteps(chainFiles(), "main.ms", [[["leaf.ms", writing(CHAIN_LEAF, 7)]]]);
	const mid = rebuiltSteps(chainFiles(), "main.ms", [[["mid.ms", CHAIN_MID.replace("+ 1", "+ 5")]]]);
	assert `${leaf} / ${mid}` == "leaf.ms,mid.ms / mid.ms", `${leaf} / ${mid}`;
}

test "an edit that leaves a module's lowered output as it was builds again only the modules that read it, the same as a fresh compile" {
	const steps = rebuiltSteps(chainFiles(), "main.ms", [[["leaf.ms", writing(CHAIN_LEAF, 3)]], [["leaf.ms", writing(CHAIN_LEAF, 4)]]]);
	assert steps == "leaf.ms,mid.ms | leaf.ms,mid.ms", steps;
}

const CURSOR_MID = "import { leaf } from \"./leaf\";\n\nexport class Box {\n\tn: int32 = 0;\n}\n\nexport function counted(): int32 {\n\tlet n = leaf();\n\tfor (let i = 0; i < 3; i += 1) n += i;\n\treturn n;\n}\n\nexport function mid(b: Box): int32 {\n\tb.n = 2;\n\treturn b.n;\n}\n";
const CURSOR_MAIN = "import { Box, mid } from \"./mid\";\n\nconst b = new Box();\nconsole.log(mid(b) + b.n);\n";

test "a module lowered again after a fresh build gives the output it gave there, so the modules that read it stay as they were" {
	const steps = rebuiltSteps([["main.ms", CURSOR_MAIN], ["mid.ms", CURSOR_MID], ["leaf.ms", CHAIN_LEAF]], "main.ms", [[["leaf.ms", writing(CHAIN_LEAF, 3)]], [["leaf.ms", writing(CHAIN_LEAF, 4)]]]);
	assert steps == "leaf.ms,mid.ms | leaf.ms,mid.ms", steps;
}

const HOOK_OWNER = `import { leaf } from "./leaf";

export struct Pose {
	name: string;
	at: int32;
}

export function pose(): Pose {
	const p: Pose = { name: "a", at: 1 };
	const q = p;
	return q.at > 0 ? q : p;
}

export function score(): int32 {
	return leaf() + 1;
}
`;
const HOOK_READER = `import { Pose, pose } from "./owner";

export function read(): int32 {
	const p = pose();
	const at = (): int32 => p.at;
	const named = (q: Pose): int32 => q.name.length + at();
	return named(p) + p.at;
}
`;
const HOOK_MAIN = "import { read } from \"./reader\";\nimport { score } from \"./owner\";\n\nconsole.log(read() + score());\n";

test "a module lowered again lifts the hooks it lifted before as the same routines, so a module that calls one stays as it was" {
	const files = [["main.ms", HOOK_MAIN], ["reader.ms", HOOK_READER], ["owner.ms", HOOK_OWNER], ["leaf.ms", CHAIN_LEAF]];
	const steps = rebuiltSteps(files, "main.ms", [[["leaf.ms", writing(CHAIN_LEAF, 3)]], [["leaf.ms", writing(CHAIN_LEAF, 4)]]]);
	assert steps == "leaf.ms,owner.ms | leaf.ms,owner.ms", steps;
}

function heldByGenerations(session: BuildSession): HashSet<Symbol> {
	const gens = new HashSet<CompileArena>();
	const reach = (gen: CompileArena | null): void => {
		if (gen == null || gens.has(gen)) return;
		gens.add(gen);
		for (const used of gen.uses) reach(used);
	};
	reach(session.lowering);
	for (const held of session.raiserVariants.values()) for (const memo of held) reach(memo.arena);
	const syms = new HashSet<Symbol>();
	for (const gen of gens) for (const sym of gen.symbols) syms.add(sym);
	return syms;
}

test "a hook lifted again as the same routine stays held after every unit of the build that first lifted it is lowered again" {
	const dir = freshDir("hookHeld");
	try {
		const owner = (n: int32): string => `${HOOK_OWNER}const unused: int32 = ${n};\n`;
		const reader = (n: int32): string => `${HOOK_READER}const unused: int32 = ${n};\n`;
		const entry = writeProject(dir, [["main.ms", "import { score } from \"./owner\";\n\nconsole.log(score());\n"], ["owner.ms", CHAIN_LEAF.replace("leaf", "score")], ["leaf.ms", CHAIN_LEAF]]);
		const session = createBuildSession(true);
		compileRaiserChunks(entry, newCliOptions(), session);
		writeProject(dir, [["main.ms", HOOK_MAIN], ["reader.ms", reader(0)], ["owner.ms", owner(0)]]);
		compileRaiserChunks(entry, newCliOptions(), session);
		const ownerPath = [...session.raiserUnits.keys()].find((path: string): boolean => path.endsWith("/owner.ms"))!;
		const lifted = session.raiserUnits.get(ownerPath)!.ops.map((op: KeyedOp): Symbol => op.sym);
		writeProject(dir, [["main.ms", HOOK_MAIN + "console.log(1);\n"], ["reader.ms", reader(1)], ["owner.ms", owner(1)], ["leaf.ms", CHAIN_LEAF + "const unused: int32 = 1;\n"]]);
		const warm = encoded(compileRaiserChunks(entry, newCliOptions(), session));
		const again = session.raiserUnits.get(ownerPath)!.ops.map((op: KeyedOp): Symbol => op.sym);
		const held = heldByGenerations(session);
		const unheld = lifted.filter((sym: Symbol): boolean => !held.has(sym)).map((sym: Symbol): string => sym.name);
		const drift = changed(chunksOf(entry), warm);
		assert `${lifted.length > 0} ${again.every((sym: Symbol): boolean => lifted.includes(sym))} [${unheld.join(",")}] [${drift}]` == "true true [] []", `${lifted.length} lifted, again ${again.length}, unheld [${unheld.join(",")}], differs from a fresh compile [${drift}]`;
	} finally {
		removeAll(dir);
	}
}

const AWAITS = `export class Link {
	next: Link | null = null;
}

async function noWait(): Promise<void> {}

function waits(a: Link): Promise<void>[] {
	return [noWait()];
}

export async function settle(a: Link, b: Link): Promise<void> {
	let done = false;
	while (!done) {
		for (const w of waits(a)) {
			await w;
		}
		if (b.next === null) {
			return;
		}
		done = true;
	}
}
`;

function emptyRecordMain(n: int32): string {
	return `import { Link, settle } from "./awaits";

class Plain {
	n: int32 = 0;
}

function run(): int32 {
	const e: {} = new Plain();
	return ${n};
}

settle(new Link(), new Link());
console.log(run());
`;
}

function capturedRecordMain(n: int32): string {
	return `import { Link, settle } from "./awaits";

class Plain {
	n: int32 = 0;
}

function run(): int32 {
	const e: {} = new Plain();
	const keep = (): boolean => e !== null;
	keep();
	return ${n};
}

settle(new Link(), new Link());
console.log(run());
`;
}

test "an entry edit releases an unnamed record as a fresh compile does after a library's analysis compared its classes with the record" {
	const steps = rebuiltSteps([["main.ms", emptyRecordMain(1)], ["awaits.ms", AWAITS]], "main.ms", [[["main.ms", emptyRecordMain(2)]]]);
	assert steps == "main.ms", steps;
}

test "an entry edit releases an unnamed record a closure captured as a fresh compile does after a library's analysis compared its classes with the record" {
	const steps = rebuiltSteps([["main.ms", capturedRecordMain(1)], ["awaits.ms", AWAITS]], "main.ms", [[["main.ms", capturedRecordMain(2)]]]);
	assert steps == "main.ms", steps;
}

const DISPATCH_LIB = `export class Base {
	m(): int32 {
		return 1;
	}
}

export function callM(b: Base): int32 {
	return b.m();
}
`;

function dispatchMain(body: string): string {
	return `import { Base, callM } from "./lib";

class Derived extends Base {
${body}}

try {
	console.log(callM(new Derived()));
} catch (e) {
	console.log("caught", (e as Error).message);
}
`;
}

const OVERRIDES = "\tm(): int32 {\n\t\treturn 2;\n\t}\n";
const THROWS = "\tm(): int32 {\n\t\tthrow new Error(\"no\");\n\t}\n";

test "an override the entry adds or makes throw builds the library chunk that dispatches to it again, the same as a fresh compile" {
	const steps = rebuiltSteps([["main.ms", dispatchMain("")], ["lib.ms", DISPATCH_LIB]], "main.ms", [[["main.ms", dispatchMain(OVERRIDES)]], [["main.ms", dispatchMain(THROWS)]], [["main.ms", dispatchMain(OVERRIDES)]]]);
	assert !steps.includes("differs"), steps;
	const out = sameOutput([["main.ms", dispatchMain(THROWS)], ["lib.ms", DISPATCH_LIB]]);
	assert out == "", out;
}

function flowCount(name: string): int32 {
	for (const line of flowRowsText().split("\n")) {
		const f = line.split("\t");
		if (f.length >= 4 && f[1] == name && f[2] == "count") return parseInt(f[3]) as int32;
	}
	return 0;
}

// Per kept memo, the Symbols and Types its raise walk names that only lowering generations other than its own hold, the
// session's aside: how many, and how many of them no generation the memo reaches holds. `gens` holds every generation, so
// none is freed here.
function raiseNamesOutside(session: BuildSession, gens: CompileArena[]): int32[] {
	const symOwners = new HashMap<Cursor<Readonly<Symbol>>, CompileArena[]>();
	const typeOwners = new HashMap<Cursor<Readonly<Type>>, CompileArena[]>();
	for (const gen of gens) {
		for (const sym of gen.symbols) {
			if (!symOwners.has(sym)) symOwners.set(sym, []);
			symOwners.get(sym)!.push(gen);
		}
		for (const type of gen.types.types) {
			if (!typeOwners.has(type)) typeOwners.set(type, []);
			typeOwners.get(type)!.push(gen);
		}
	}
	const inSession = new HashSet<Cursor<Readonly<Symbol>>>();
	for (const sym of session.arena.symbols) inSession.add(sym);
	const counts: int32[] = [0, 0];
	for (const held of session.raiserVariants.values()) {
		for (const memo of held) {
			const walk = memo.raiseWalk;
			if (walk == null) continue;
			const reach = new HashSet<CompileArena>();
			const add = (gen: CompileArena | null): void => {
				if (gen == null || reach.has(gen)) return;
				reach.add(gen);
				for (const used of gen.uses) add(used);
			};
			add(memo.arena);
			const note = (owners: CompileArena[] | null): void => {
				if (owners == null || owners.includes(memo.arena!)) return;
				counts[0] += 1;
				if (!owners.some((gen: CompileArena): boolean => reach.has(gen))) counts[1] += 1;
			};
			const syms: Cursor<Readonly<Symbol>>[] = [...walk.routines, ...walk.writes];
			const s = walk.settled;
			if (s != null) {
				for (const target of s.targets) if (target != null) syms.push(target);
				for (const sym of s.consulted) syms.push(sym);
				for (const sym of s.finals) syms.push(sym);
				for (const type of s.destroyTypes) note(typeOwners.get(type) ?? null);
			}
			for (const sym of syms) if (!inSession.has(sym)) note(symOwners.get(sym) ?? null);
		}
	}
	return counts;
}

// Per edit: the chunks built again, whether the raise inference walked few of the program's trees or all of them, and whether
// some units stood on the verdicts they settled before; a step whose kept raise walks name what no generation of theirs
// holds says so. Each step's chunks are then held against a fresh compile of the same sources.
function walkSteps(files: string[][], entryAt: string, edits: string[][][]): string {
	const dir = freshDir("walks");
	try {
		writeProject(dir, files);
		const entry = `${dir}/${entryAt}`;
		const session = createBuildSession(true);
		session.checkSettledRaises = true;
		let before = compileRaiserChunks(entry, newCliOptions(), session);
		const gens: CompileArena[] = [session.lowering!];
		const steps: string[] = [];
		const kept: Encoded[] = [];
		for (const edit of edits) {
			writeProject(dir, edit);
			flowsEnable(true);
			const after = compileRaiserChunks(entry, newCliOptions(), session);
			const walked = flowCount("raises.walked");
			const settled = flowCount("raises.settled");
			flowsEnable(false);
			gens.push(session.lowering!);
			const names = raiseNamesOutside(session, gens);
			steps.push(`${rebuilt(before, after)} ${walked * 4 < session.raiserUnits.size ? "few" : "all"}${settled > 0 ? " settled" : ""}${names[1] > 0 ? ` naming ${names[1]} unheld` : ""}`);
			kept.push(encoded(after));
			before = after;
		}
		writeProject(dir, files);
		for (let i = 0; i < edits.length; i += 1) {
			writeProject(dir, edits[i]);
			const drift = changed(chunksOf(entry), kept[i]);
			if (drift != "") steps[i] = `${steps[i]} differs from a fresh compile: ${drift}`;
		}
		return steps.join(" | ");
	} finally {
		removeAll(dir);
	}
}

test "a kept save walks for its raise verdicts only the modules it lowered again, and they stay a fresh compile's" {
	const throwing = writing(CHAIN_LEAF, 1).replace("return 1", "if (Math.random() > 2) throw new Error(\"never\");\n\treturn 1");
	const steps = walkSteps(chainFiles(), "main.ms", [[["main.ms", chainMain(1)]], [["main.ms", chainMain(2)]], [["main.ms", chainMain(3)]], [["leaf.ms", throwing]], [["main.ms", chainMain(4)]]]);
	assert steps == "main.ms all | main.ms few settled | main.ms few settled | leaf.ms,mid.ms few settled | main.ms few settled", steps;
}

test "a raise verdict that moves in a module lowered again redoes the kept modules that call it, the same as a fresh compile" {
	const twice = OVERRIDES.replace("return 2", "return 3");
	const steps = walkSteps([["main.ms", dispatchMain(OVERRIDES)], ["lib.ms", DISPATCH_LIB]], "main.ms", [[["main.ms", dispatchMain(twice)]], [["main.ms", dispatchMain(OVERRIDES)]], [["main.ms", dispatchMain(THROWS)]]]);
	assert steps == "lib.ms,main.ms all | lib.ms,main.ms few settled | lib.ms,main.ms few settled", steps;
}

const HELD_UTIL = (n: int32): string => `${writing(ONE, n)}\nexport function other(): int32 {\n\treturn ${n};\n}\n`;
const HELD_LEAF = "import { one } from \"./util\";\n\nfunction counted(): int32 {\n\tconst counts: number[] = [one()];\n\tconst names: string[] = [\"a\"];\n\treturn counts.length + names.length;\n}\n\nconsole.log(counted());\n";
const HELD_MAIN = "import \"./leaf\";\n\nclass Holder {\n\tcounts: number[] = [1];\n\tnames: string[] = [\"x\"];\n}\n\nfunction run(): int32 {\n\tconst holder = new Holder();\n\treturn holder.counts.length + holder.names.length;\n}\n\nconsole.log(run());\n";

test "a kept unit beside a module lowered again on every save settles its raise verdicts on names its memo holds" {
	const steps = walkSteps([["main.ms", HELD_MAIN], ["leaf.ms", HELD_LEAF], ["util.ms", HELD_UTIL(1)]], "main.ms", [[["util.ms", HELD_UTIL(2)]], [["util.ms", HELD_UTIL(3)]], [["util.ms", HELD_UTIL(4)]]]);
	assert steps == "util.ms,leaf.ms all | util.ms,leaf.ms few settled | util.ms,leaf.ms few settled", steps;
}

test "a kept session's later compiles run what a fresh compile runs" {
	const dir = freshDir("runs");
	try {
		const entry = writeProject(dir, [["main.ms", dispatchMain("")], ["lib.ms", DISPATCH_LIB]]);
		const session = createBuildSession(true);
		const outputs: string[] = [];
		for (const body of ["", OVERRIDES, THROWS, ""]) {
			writeFile(entry, dispatchMain(body));
			outputs.push(printed(linkRaiserChunks(compileRaiserChunks(entry, newCliOptions(), session)).module).trim());
		}
		assert outputs.join(" | ") == "1 | 2 | caught no | 1", outputs.join(" | ");
	} finally {
		removeAll(dir);
	}
}

test "an app edit that starts and stops using library generics builds in a kept session what a fresh compile builds" {
	const names = rebuiltSteps(flowFiles(FLOW, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", NAMES_VIEW]], [["app/view.ms", ITEMS_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	const literal = rebuiltSteps(flowFiles(FLOW, NAMES_VIEW), "app/main.ms", [[["app/view.ms", NAMES_VIEW.replace("\"yy\"", "\"zzz\"")]]]);
	assert `${names} / ${literal}` == "view.ms | view.ms | view.ms / view.ms", `${names} / ${literal}`;
	const boxes = rebuiltSteps(flowFiles(BOX_WITH_LATER_ASYNC, PLAIN_VIEW), "app/main.ms", [[["app/view.ms", BOX_VIEW]], [["app/view.ms", PLAIN_VIEW]]]);
	assert !boxes.includes("differs"), boxes;
	const slots = rebuiltSteps(viewFiles(), "app/main.ms", [[["app/view.ms", THROWING_VIEW]], [["app/view.ms", PRESSING_VIEW]]]);
	assert !slots.includes("differs"), slots;
}

const SESSION_LIB = `export abstract class Session {
	abstract open(): int32;
}

export class Plain extends Session {
	open(): int32 {
		return 1;
	}
}
`;

const SESSION_CALLER = `import { Session } from "./session";

export function play(s: Session): int32 {
	return s.open();
}
`;

const SEEDED = `import { Session } from "./session";

export class Seeded extends Session {
	turns: int32 = 3;

	open(): int32 {
		return this.turns;
	}
}
`;

const SEEDED_VIEW = `import { play } from "./duel";
import { Seeded } from "./fixtures";

export function shown(): int32 {
	return play(new Seeded());
}
`;

const PLAIN_SHOWN = `export function shown(): int32 {
	return 0;
}
`;

function sessionFiles(view: string): string[][] {
	return [
		["main.ms", "import { Plain } from \"./session\";\nimport { play } from \"./duel\";\nimport { shown } from \"./view\";\n\nconsole.log(play(new Plain()) + shown());\n"],
		["pages.ms", "import { play } from \"./duel\";\nimport { Seeded } from \"./fixtures\";\n\nconsole.log(play(new Seeded()));\n"],
		["session.ms", SESSION_LIB], ["duel.ms", SESSION_CALLER], ["fixtures.ms", SEEDED], ["view.ms", view],
	];
}

// Builds each step's entry in one kept session and links it; then each step's state again from a fresh compile.
function keptLinks(steps: string[][][], entries: string[]): string {
	const dir = freshDir("kept-links");
	try {
		const session = createBuildSession(true);
		const out: string[] = [];
		const kept: Encoded[] = [];
		for (let i = 0; i < steps.length; i += 1) {
			if (steps[i].length > 0) writeProject(dir, steps[i]);
			try {
				const built = compileRaiserChunks(`${dir}/${entries[i]}`, newCliOptions(), session);
				kept.push(encoded(built));
				out.push(printed(linkRaiserChunks(built).module).trim());
			} catch (e) {
				kept.push({ ids: [], bytes: [] });
				out.push((e as Error).message.replaceAll(dir, ""));
			}
		}
		for (let i = 0; i < steps.length; i += 1) {
			if (steps[i].length > 0) writeProject(dir, steps[i]);
			const drift = changed(chunksOf(`${dir}/${entries[i]}`), kept[i]);
			if (drift != "") out[i] = `${out[i]} differs from a fresh compile: ${drift.replaceAll(dir, "")}`;
		}
		return out.join(" | ");
	} finally {
		removeAll(dir);
	}
}

test "an override that leaves the program, by an edit or by another entry built in the same session, leaves a kept caller's dispatch" {
	const entries = keptLinks([sessionFiles(PLAIN_SHOWN), [], []], ["pages.ms", "main.ms", "pages.ms"]);
	assert entries == "3 | 1 | 3", entries;
	const edit = keptLinks([sessionFiles(SEEDED_VIEW), [["view.ms", PLAIN_SHOWN]], [["view.ms", SEEDED_VIEW]]], ["main.ms", "main.ms", "main.ms"]);
	assert edit == "4 | 1 | 4", edit;
}

const BOX = `export class Box<T> {
	v: T;

	constructor(v: T) {
		this.v = v;
	}
}
`;

function heldBoxes(name: string): string {
	return `import { Box } from "./box";

export function ${name}(): int32 {
	let xs: Box<string>[] = [];
	const add = (): void => {
		xs = [...xs, new Box<string>("${name}")];
	};
	add();
	return xs.length;
}
`;
}

test "an edit that makes an earlier module lift an operation a later held module lifted builds as a fresh compile does" {
	const files = [
		["main.ms", "import { d } from \"./d\";\nimport { c } from \"./c\";\n\nconsole.log(d() + c());\n"],
		["d.ms", "export function d(): int32 {\n\treturn 0;\n}\n"], ["c.ms", heldBoxes("c")], ["box.ms", BOX],
	];
	const steps = keptLinks([files, [["d.ms", heldBoxes("d")]], [["d.ms", files[1][1]]]], ["main.ms", "main.ms", "main.ms"]);
	assert steps == "1 | 2 | 1", steps;
}

// Builds each step's entry in one kept session, after writing the step's edit; per step, the modules that build lowered
// again. Then each step's state again from a fresh compile.
function loweredPerEntry(files: string[][], steps: string[][]): string {
	const dir = freshDir("entry-readings");
	try {
		writeProject(dir, files);
		const session = createBuildSession(true);
		const out: string[] = [];
		const kept: Encoded[] = [];
		for (const step of steps) {
			if (step.length > 1) writeProject(dir, [[step[1], step[2]]]);
			kept.push(encoded(compileRaiserChunks(`${dir}/${step[0]}`, newCliOptions(), session)));
			const lowered: string[] = [];
			const tag = dir.slice(dir.lastIndexOf("ms-raiserChunks-"));
			for (const [path, memo] of session.raiserUnits) if (memo.built == session.raiserBuilds && path.includes(tag)) lowered.push(path.slice(path.lastIndexOf("/") + 1));
			lowered.sort();
			out.push(lowered.join(","));
		}
		writeProject(dir, files);
		for (let i = 0; i < steps.length; i += 1) {
			if (steps[i].length > 1) writeProject(dir, [[steps[i][1], steps[i][2]]]);
			const drift = changed(chunksOf(`${dir}/${steps[i][0]}`), kept[i]);
			if (drift != "") out[i] = `${out[i]} differs from a fresh compile: ${drift.replaceAll(dir, "")}`;
		}
		return out.join(" | ");
	} finally {
		removeAll(dir);
	}
}

const READ_TWO = "import { two } from \"./x\";\n\nexport function r(): int32 {\n\treturn two() + 1;\n}\n";
const APP_MAIN = "import { x } from \"./x\";\nimport { r } from \"./r\";\n\nconsole.log(x() + r());\n";
const PAGES_MAIN = "import { early } from \"./early\";\nimport { x } from \"./x\";\nimport { r } from \"./r\";\n\nconsole.log(early() + x() + r());\n";

const ONE = "export function one(): int32 {\n\treturn 1;\n}\n";

test "an entry built again after another entry takes the readings it kept, though the other entry's reading of a shared module also fits" {
	const files = [
		["main.ms", APP_MAIN], ["pages.ms", PAGES_MAIN], ["box.ms", BOX], ["early.ms", heldBoxes("early")], ["r.ms", READ_TWO], ["one.ms", ONE],
		["x.ms", `import { one } from "./one";\n${heldBoxes("x").replace("return xs.length;", "return xs.length + one();")}\nexport function two(): int32 {\n\treturn 2;\n}\n`],
	];
	const steps = loweredPerEntry(files, [["main.ms"], ["pages.ms"], ["main.ms", "one.ms", writing(ONE, 2)], ["pages.ms", "one.ms", writing(ONE, 3)]]);
	const tail = steps.slice(steps.indexOf(" | ", steps.indexOf(" | ") + 3) + 3);
	assert tail == "one.ms,x.ms | one.ms,x.ms", steps;
}

test "an edit that leaves what a module's routines settle to as it was, in its variables, its top-level calls or a routine's body, builds no reader again" {
	const leaf = (held: int32, noted: int32, returned: int32): string => `import { note } from "./note";\n\nexport function leaf(): int32 {\n\treturn ${returned};\n}\n\nconst held: int32 = ${held};\nnote("${noted}");\n\n@afterReload\nfunction seen(): void {\n\tnote("${noted}");\n}\n`;
	const files = [...chainFiles().slice(0, 2), ["leaf.ms", leaf(1, 1, 1)], ["note.ms", "export function note(s: string): void {\n\tconsole.log(s);\n}\n"]];
	const steps = rebuiltSteps(files, "main.ms", [[["leaf.ms", leaf(2, 1, 1)]], [["leaf.ms", leaf(2, 2, 1)]], [["leaf.ms", leaf(2, 2, 5)]], [["leaf.ms", writing(leaf(2, 2, 1), 1)]]]);
	assert steps == "leaf.ms | leaf.ms | leaf.ms | leaf.ms,mid.ms", steps;
}

test "an edit to the type of a variable a routine writes builds the routine's readers again" {
	const holding = (held: string): string => `class A {\n\tn: int32 = 1;\n}\n\nclass B {\n\tn: int32 = 1;\n}\n\nlet held: ${held} | null = null;\n\nexport function leaf(): int32 {\n\theld = null;\n\treturn 1;\n}\n`;
	const steps = rebuiltSteps([...chainFiles().slice(0, 2), ["leaf.ms", holding("A")]], "main.ms", [[["leaf.ms", holding("B")]], [["leaf.ms", holding("A")]]]);
	assert steps == "leaf.ms,mid.ms | leaf.ms,mid.ms", steps;
}
