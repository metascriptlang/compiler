import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession, BuildSession } from "../../compiler/buildSession";
import { RaiserBuiltChunks, linkRaiserChunks } from "../../codegen/raiser/chunks";
import { encodeRaiserChunk, encodeRaiserProgram } from "../../raiser/chunk";
import { mkdirExclusive, ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

// Each text writes a variable of its own, so what the routine's callers read of it changes with the word.
function shared(word: string): string {
	return `let ${word}Given: int32 = 0;\n\nexport function word(): string {\n\t${word}Given = 1;\n\treturn "${word}";\n}\n`;
}

function side(name: string, n: int32): string {
	return `import { word } from "./shared";\n\nexport function ${name}(): string {\n\treturn word() + " ${name} ${n}";\n}\n`;
}

function entry(name: string): string {
	return `import { ${name} } from "./${name}";\n\nconsole.log(${name}());\n`;
}

function freshDir(): string {
	const dir = `${tmpDir()}/ms-keptSessionEntries-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	return dir;
}

function writeProject(dir: string, files: string[][]): void {
	for (const f of files) {
		const path = `${dir}/${f[0]}`;
		if (!ensureDir(path.slice(0, path.lastIndexOf("/"))).ok || !writeFile(path, f[1]).ok) throw new Error(`cannot write ${path}`);
	}
}

function encodedText(built: RaiserBuiltChunks): string {
	const parts: string[] = [];
	for (const c of built.set.chunks) parts.push(`${c.id}:${encodeRaiserChunk(c).join(",")}`);
	parts.push(encodeRaiserProgram(built.set).join(","));
	return parts.join("\n");
}

function printed(built: RaiserBuiltChunks): string {
	let out = "";
	const ctx = runRaiser(linkRaiserChunks(built).module, ["main"], (text: string): void => {
		out = out + text;
	});
	return ctx.lastError != "" ? `${out.trim()} error: ${ctx.lastError}` : out.trim();
}

// `<printed>/<units lowered again>`, plus `differs` when a compile outside the session encodes other bytes.
function step(entryPath: string, session: BuildSession): string {
	const built = compileRaiserChunks(entryPath, newCliOptions(), session);
	const lowered = built.rowsBuilt;
	const same = encodedText(built) == encodedText(compileRaiserChunks(entryPath, newCliOptions()));
	return `${printed(built)}/${lowered}${same ? "" : " differs"}`;
}

test "a kept session saving two entries in turn keeps each entry's own units, and lowers again a unit whose import was checked again while the other entry built" {
	const dir = freshDir();
	try {
		writeProject(dir, [["shared.ms", shared("one")], ["a.ms", side("a", 0)], ["b.ms", side("b", 0)], ["mainA.ms", entry("a")], ["mainB.ms", entry("b")]]);
		const mainA = `${dir}/mainA.ms`;
		const mainB = `${dir}/mainB.ms`;
		const session = createBuildSession(true);
		compileRaiserChunks(mainA, newCliOptions(), session);
		compileRaiserChunks(mainB, newCliOptions(), session);
		const steps: string[] = [step(mainA, session)];
		writeProject(dir, [["shared.ms", shared("two")]]);
		steps.push(step(mainB, session));
		steps.push(step(mainA, session));
		assert steps.join(" | ") == "one a 0/0 | two b 0/2 | two a 0/1", steps.join(" | ");
	} finally {
		removeAll(dir);
	}
}

// Each step's printed text and whether it encodes other bytes than a compile outside the session, without the count of units lowered again.
function printedSteps(dir: string, entries: string[], edits: string[][][], session: BuildSession): string {
	const out: string[] = [];
	for (let i = 0; i < entries.length; i += 1) {
		if (i < edits.length) writeProject(dir, edits[i]);
		try {
			const s = step(`${dir}/${entries[i]}`, session);
			const slash = s.lastIndexOf("/");
			out.push(`${s.slice(0, slash)}${s.endsWith(" differs") ? " differs" : ""}`);
		} catch (e) {
			out.push(`threw ${e.message}`);
		}
	}
	return out.join(" | ");
}

const KIND = "export enum Kind { Loading, Errored }\n";

function kindEntry(from: string, name: string, member: string): string {
	return `import { Kind } from "${from}";\n\nconst k: Kind = Kind.${member};\nconsole.log(\`${name} \${k}\`);\n`;
}

test "a kept session saving entries in two directories in turn builds each, the same as a fresh compile, where a type's text op was lifted under the other entry's names" {
	const dir = freshDir();
	try {
		writeProject(dir, [["kind.ms", KIND], ["mainA.ms", kindEntry("./kind", "a", "Errored")], ["out/mainB.ms", kindEntry("../kind", "b", "Loading")]]);
		const steps = printedSteps(dir, ["out/mainB.ms", "mainA.ms", "out/mainB.ms"], [], createBuildSession(true));
		assert steps == "b Loading | a Errored | b Loading", steps;
	} finally {
		removeAll(dir);
	}
}

const HOOKED_CELL = "export class Cell<T> {\n\tv: T;\n\n\tconstructor(v: T) {\n\t\tthis.v = v;\n\t}\n}\n\nfunction onDestroy<T>(this c: Cell<T>): void {\n\tconsole.log(\"dropped\");\n}\n";
const HOOKED_SLOT = "export struct Slot<T> {\n\tv: T;\n}\n\nfunction onDestroy<T>(this ref s: Slot<T>): void {\n\tconsole.log(\"dropped\");\n}\n";

function classUser(name: string, n: int32): string {
	return `import { Cell } from "./held";\n\nexport function ${name}(): int32 {\n\tconst held = new Cell<string>("${name}");\n\treturn held.v.length + ${n};\n}\n`;
}

function structUser(name: string, n: int32): string {
	return `import { Slot } from "./held";\n\nexport function ${name}(): int32 {\n\tconst held: Slot<string> = { v: "${name}" };\n\treturn held.v.length + ${n};\n}\n`;
}

// One session per entry: its first save, then per edit what `step` gives.
function editedSteps(dir: string, entryPath: string, first: string[][], edits: string[][]): string {
	const session = createBuildSession(true);
	writeProject(dir, first);
	const steps: string[] = [printed(compileRaiserChunks(entryPath, newCliOptions(), session))];
	for (const edit of edits) {
		writeProject(dir, [edit]);
		steps.push(step(entryPath, session));
	}
	return steps.join(" | ").replaceAll("dropped", "~");
}

// The entry alone uses the instance, and is edited.
function hookedEntryEdited(hooked: string, user: (name: string, n: int32) => string): string {
	const dir = freshDir();
	try {
		const own = (n: int32): string[] => ["own.ms", `${user("e", n)}\nconsole.log(e());\n`];
		return editedSteps(dir, `${dir}/own.ms`, [["held.ms", hooked], own(0)], [own(1)]);
	} finally {
		removeAll(dir);
	}
}

test "a kept session builds the hook of an imported generic class's instance again after an edit of the entry alone, the same as a fresh compile" {
	const steps = hookedEntryEdited(HOOKED_CELL, classUser);
	assert steps == "~1 | ~2/1", steps;
}

test "a kept session builds the hook of an imported generic struct's instance again after an edit of the entry alone, the same as a fresh compile" {
	const steps = hookedEntryEdited(HOOKED_SLOT, structUser);
	assert steps == "~1 | ~2/1", steps;
}

test "a hooked instance two modules use keeps its hook when the module whose check made it stops using it and uses it again" {
	const dir = freshDir();
	try {
		const files = [["held.ms", HOOKED_CELL], ["a.ms", classUser("a", 0)], ["b.ms", classUser("b", 0)], ["pair.ms", "import { a } from \"./a\";\nimport { b } from \"./b\";\n\nconsole.log(a() + b());\n"]];
		const steps = editedSteps(dir, `${dir}/pair.ms`, files, [["a.ms", "export function a(): int32 {\n\treturn 5;\n}\n"], ["a.ms", classUser("a", 2)]]);
		assert steps == "~~2 | ~6/2 | ~~4/2", steps;
	} finally {
		removeAll(dir);
	}
}
