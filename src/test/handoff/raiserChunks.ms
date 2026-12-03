import { compileRaiser, compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession, BuildSession } from "../../compiler/buildSession";
import { RaiserBuiltChunks, linkRaiserChunks } from "../../codegen/raiser/chunks";
import { encodeRaiserChunk, encodeRaiserProgram } from "../../raiser/chunk";
import { RaiserModule } from "../../raiser/module";
import { mkdirExclusive, ensureDir, removeAll, writeFile, readFile } from "std/fs";
import { tmpDir } from "std/os";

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

function chunksOf(entry: string, session: BuildSession = createBuildSession(true)): Encoded {
	return encoded(compileRaiserChunks(entry, newCliOptions(), session));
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
