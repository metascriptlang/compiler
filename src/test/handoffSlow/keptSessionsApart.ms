import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession } from "../../compiler/buildSession";
import { RaiserBuiltChunks, linkRaiserChunks } from "../../codegen/raiser/chunks";
import { encodeRaiserChunk, encodeRaiserProgram } from "../../raiser/chunk";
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

const SHAPES = `export class Shape {
	name(): string {
		return "shape";
	}
}
`;

function shapesMain(n: int32): string {
	return `import { Shape } from "./shapes";\n\nclass Square extends Shape {\n\tname(): string {\n\t\treturn "square";\n\t}\n}\n\nconst m = new Map<string, Shape>();\nm.set("s", new Square());\nconsole.log(\`\${m.get("s")!.name()} ${n}\`);\n`;
}

function freshDir(): string {
	const dir = `${tmpDir()}/ms-keptSessionsApart-${String(Math.floor(Math.random() * 1000000000))}`;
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

// Each step reads `<printed>/<modules rechecked>`; the last build of each session is compared with a compile outside any session.
test "two kept sessions building in turn each recheck only the module an edit reaches, and each build encodes what a fresh compile does" {
	const macroDir = freshDir();
	const shapesDir = freshDir();
	try {
		writeProject(macroDir, [["main.ms", macroMain(0)], ["macros.ms", MACROS]]);
		writeProject(shapesDir, [["main.ms", shapesMain(0)], ["shapes.ms", SHAPES]]);
		const macroEntry = `${macroDir}/main.ms`;
		const shapesEntry = `${shapesDir}/main.ms`;
		const macroSession = createBuildSession(true);
		const shapesSession = createBuildSession(true);
		compileRaiserChunks(macroEntry, newCliOptions(), macroSession);
		compileRaiserChunks(shapesEntry, newCliOptions(), shapesSession);
		writeProject(macroDir, [["main.ms", macroMain(1)]]);
		const macroBuilt = compileRaiserChunks(macroEntry, newCliOptions(), macroSession);
		const macroRechecked = macroSession.check.rechecked.size;
		writeProject(shapesDir, [["main.ms", shapesMain(1)]]);
		const shapesBuilt = compileRaiserChunks(shapesEntry, newCliOptions(), shapesSession);
		const shapesRechecked = shapesSession.check.rechecked.size;
		const steps = `${printed(macroBuilt)}/${macroRechecked} | ${printed(shapesBuilt)}/${shapesRechecked}`;
		const macroSame = encodedText(macroBuilt) == encodedText(compileRaiserChunks(macroEntry, newCliOptions()));
		const shapesSame = encodedText(shapesBuilt) == encodedText(compileRaiserChunks(shapesEntry, newCliOptions()));
		const seen = `${steps}${macroSame ? "" : " | macro build differs from a fresh compile"}${shapesSame ? "" : " | shapes build differs from a fresh compile"}`;
		assert seen == "one 1/1 | square 1/1", seen;
	} finally {
		removeAll(macroDir);
		removeAll(shapesDir);
	}
}
