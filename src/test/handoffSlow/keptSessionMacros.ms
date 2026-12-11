import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession, BuildSession } from "../../compiler/buildSession";
import { RaiserBuiltChunks, linkRaiserChunks, declRowsBuiltCount } from "../../codegen/raiser/chunks";
import { RaiserChunk, encodeRaiserChunk, encodeRaiserProgram } from "../../raiser/chunk";
import { HeldBody, encodeRaiserArtifact, bodiesEncodedCount } from "../../raiser/artifact";
import { macroCompileCount } from "../../compiler/meta/expand";
import { engineBuildLoweredCount, engineRecheckCount } from "../../codegen/raiser/eval";
import { mkdirExclusive, ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const MACROS = `import { Node, NodeKind } from "std/meta";
import { pick } from "./helper";

export macro word(): Node {
	return { kind: NodeKind.StringLiteral, line: 1, column: 1, value: pick() };
}
`;

function helper(text: string): string {
	return `export function pick(): string {\n\treturn "${text}";\n}\n`;
}

function macroMain(n: int32): string {
	return `import { word } from "./macros";\n\nconsole.log(word() + " ${n}");\n`;
}

const SHAPES = `export class Shape {
	name(): string {
		return "shape";
	}
}

export function nameOf(s: Shape): string {
	return s.name();
}
`;

const SQUARE_NAME = "\tname(): string {\n\t\treturn \"square\";\n\t}\n";

function comptimeMain(n: int32, squareBody: string): string {
	return `import { pick } from "./helper";
import { Shape, nameOf } from "./shapes";

class Square extends Shape {
${squareBody}}

const said: string = @comptime { pick() + " " + nameOf(new Square()) };
console.log(said + " ${n}");
`;
}

interface Encoded {
	ids: string[];
	bytes: uint8[][];
}

function freshDir(): string {
	const dir = `${tmpDir()}/ms-keptSessionMacros-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	return dir;
}

function writeProject(dir: string, files: string[][]): void {
	for (const f of files) {
		const path = `${dir}/${f[0]}`;
		const slash = path.lastIndexOf("/");
		if (!ensureDir(path.slice(0, slash)).ok || !writeFile(path, f[1]).ok) throw new Error(`cannot write ${path}`);
	}
}

function encoded(built: RaiserBuiltChunks): Encoded {
	const ids: string[] = [];
	const bytes: uint8[][] = [];
	for (const c of built.set.chunks) {
		ids.push(c.id);
		bytes.push(encodeRaiserChunk(c));
	}
	ids.push("<program>");
	bytes.push(encodeRaiserProgram(built.set));
	return { ids, bytes };
}

function sameBytes(a: uint8[], b: uint8[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) if (a[i] != b[i]) return false;
	return true;
}

function differing(a: Encoded, b: Encoded): string {
	const out: string[] = [];
	for (let i = 0; i < b.ids.length; i += 1) {
		const at = a.ids.indexOf(b.ids[i]);
		if (at < 0 || !sameBytes(a.bytes[at], b.bytes[i])) out.push(b.ids[i]);
	}
	for (const id of a.ids) if (!b.ids.includes(id)) out.push(id);
	return out.join(",");
}

function printed(built: RaiserBuiltChunks): string {
	let out = "";
	const ctx = runRaiser(linkRaiserChunks(built).module, ["main"], (text: string): void => {
		out = out + text;
	});
	return ctx.lastError != "" ? `${out} error: ${ctx.lastError}` : out;
}

// Builds the project, then each edit in one kept session; each step reads `<printed>/<macros compiled>/<helpers compiled>`.
// The last step is compared with a fresh compile of the same files, after the session, because a compile outside
// the session resets the state it holds.
function keptSteps(files: string[][], edits: string[][][]): string {
	const dir = freshDir();
	try {
		writeProject(dir, files);
		const entry = `${dir}/${files[0][0]}`;
		const session: BuildSession = createBuildSession(true);
		compileRaiserChunks(entry, newCliOptions(), session);
		const steps: string[] = [];
		let last: RaiserBuiltChunks | null = null;
		for (const edit of edits) {
			writeProject(dir, edit);
			const macros = macroCompileCount();
			const helpers = engineBuildLoweredCount() + engineRecheckCount();
			const built = compileRaiserChunks(entry, newCliOptions(), session);
			steps.push(`${printed(built)}/${macroCompileCount() - macros}/${engineBuildLoweredCount() + engineRecheckCount() - helpers}`);
			last = built;
		}
		const warm = encoded(last!);
		const drift = differing(encoded(compileRaiserChunks(entry, newCliOptions())), warm);
		return drift == "" ? steps.join(" | ") : `${steps.join(" | ")} differs from a fresh compile in ${drift}`;
	} finally {
		removeAll(dir);
	}
}

test "an edit that expands a macro again runs the macro its kept session compiled, and an edit of a module it reads compiles it again" {
	const files = [["main.ms", macroMain(0)], ["macros.ms", MACROS], ["helper.ms", helper("one")]];
	const steps = keptSteps(files, [[["main.ms", macroMain(1)]], [["helper.ms", helper("two")]], [["macros.ms", MACROS.replace("value: pick()", "value: pick() + \"?\"")]]]);
	assert steps == "one 1/0/0 | two 1/1/1 | two? 1/1/0", steps;
}

test "an edit of a module with a comptime block runs the helpers its kept session compiled, and reaches an override the edit adds" {
	const files = [["main.ms", comptimeMain(0, "")], ["helper.ms", helper("one")], ["shapes.ms", SHAPES]];
	const steps = keptSteps(files, [[["main.ms", comptimeMain(1, "")]], [["main.ms", comptimeMain(1, SQUARE_NAME)]]]);
	assert steps == "one shape 1/0/1 | one square 1/0/3", steps;
}

test "a kept session's next build takes the decl rows and encoded bodies of the modules an edit does not reach" {
	const dir = freshDir();
	try {
		writeProject(dir, [["main.ms", macroMain(0)], ["macros.ms", MACROS], ["helper.ms", helper("one")]]);
		const entry = `${dir}/main.ms`;
		const session: BuildSession = createBuildSession(true);
		const held = new HashMap<RaiserChunk, HeldBody>();
		encodeRaiserArtifact(compileRaiserChunks(entry, newCliOptions(), session).set, "fingerprint", "os", "", held);
		writeProject(dir, [["main.ms", macroMain(1)]]);
		const rows = declRowsBuiltCount();
		const built = compileRaiserChunks(entry, newCliOptions(), session);
		const builtRows = declRowsBuiltCount() - rows;
		const bodies = bodiesEncodedCount();
		const saved = encodeRaiserArtifact(built.set, "fingerprint", "os", "", held);
		const encoded = bodiesEncodedCount() - bodies;
		const same = sameBytes(saved, encodeRaiserArtifact(built.set, "fingerprint", "os", ""));
		const diagnostics = linkRaiserChunks(built, true).diagnostics.length == linkRaiserChunks(built).diagnostics.length;
		assert `${builtRows}/${encoded}/${same}/${diagnostics}` == "1/2/true/true", `${builtRows}/${encoded}/${same}/${diagnostics}`;
	} finally {
		removeAll(dir);
	}
}
