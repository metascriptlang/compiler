import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession, holdsBuildState, BuildSession } from "../../compiler/buildSession";
import { linkRaiserChunks } from "../../codegen/raiser/chunks";
import { mkdirExclusive, ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const MACROS = `import { Node, NodeKind } from "std/meta";

export macro word(): Node {
	return { kind: NodeKind.StringLiteral, line: 1, column: 1, value: "one" };
}
`;

function macroMain(n: int32): string {
	return `import { word } from "./macros";\n\nconsole.log(word() + " ${n}");\n`;
}

function mapMain(n: int32): string {
	return `const m = new Map<string, int32>();\nm.set("a", ${n});\nconsole.log(\`\${m.get("a") ?? -1}\`);\n`;
}

function freshDir(): string {
	const dir = `${tmpDir()}/ms-keptAfterSessionless-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	return dir;
}

function writeProject(dir: string, files: string[][]): void {
	for (const f of files) {
		const path = `${dir}/${f[0]}`;
		if (!ensureDir(path.slice(0, path.lastIndexOf("/"))).ok || !writeFile(path, f[1]).ok) throw new Error(`cannot write ${path}`);
	}
}

function printedBy(entry: string, session: BuildSession | null): string {
	let out = "";
	const built = session != null ? compileRaiserChunks(entry, newCliOptions(), session) : compileRaiserChunks(entry, newCliOptions());
	const ctx = runRaiser(linkRaiserChunks(built).module, ["main"], (text: string): void => {
		out = out + text;
	});
	return ctx.lastError != "" ? `${out.trim()} error: ${ctx.lastError}` : out.trim();
}

function keptAroundSessionless(files: string[][], edit: string[][]): string {
	const dir = freshDir();
	try {
		writeProject(dir, files);
		const entry = `${dir}/${files[0][0]}`;
		const session = createBuildSession(true);
		const kept = printedBy(entry, session);
		const outside = printedBy(entry, null);
		writeProject(dir, edit);
		const holds = holdsBuildState(session);
		const next = holds ? session : createBuildSession(true);
		return `${kept} | ${outside} | ${printedBy(entry, next)} | ${holds ? "kept" : "fresh"}`;
	} finally {
		removeAll(dir);
	}
}

test "a compile without a session takes the build state from a kept session, so a macro program's edit builds in a fresh one" {
	const steps = keptAroundSessionless([["main.ms", macroMain(0)], ["macros.ms", MACROS]], [["main.ms", macroMain(1)]]);
	assert steps == "one 0 | one 0 | one 1 | fresh", steps;
}

test "a compile without a session takes the build state from a kept session, so a generic map program's edit builds in a fresh one" {
	const steps = keptAroundSessionless([["main.ms", mapMain(1)]], [["main.ms", mapMain(2)]]);
	assert steps == "1 | 1 | 2 | fresh", steps;
}
