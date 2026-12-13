import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession, BuildSession } from "../../compiler/buildSession";
import { RaiserBuiltChunks, linkRaiserChunks, declRowsBuiltCount } from "../../codegen/raiser/chunks";
import { encodeRaiserChunk, encodeRaiserProgram } from "../../raiser/chunk";
import { mkdirExclusive, ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

function shared(word: string): string {
	return `export function word(): string {\n\treturn "${word}";\n}\n`;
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
	const rows = declRowsBuiltCount();
	const built = compileRaiserChunks(entryPath, newCliOptions(), session);
	const lowered = declRowsBuiltCount() - rows;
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
		assert steps.join(" | ") == "one a 0/0 | two b 0/3 | two a 0/2", steps.join(" | ");
	} finally {
		removeAll(dir);
	}
}
