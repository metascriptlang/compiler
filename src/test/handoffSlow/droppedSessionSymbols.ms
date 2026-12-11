import { compileRaiserChunks, runRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { createBuildSession, BuildSession } from "../../compiler/buildSession";
import { linkRaiserChunks } from "../../codegen/raiser/chunks";
import { collectCycles } from "std/runtime";
import { mkdirExclusive, ensureDir, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const MACROS = `import { Node, NodeKind } from "std/meta";

export macro word(): Node {
	return { kind: NodeKind.StringLiteral, line: 1, column: 1, value: "one" };
}
`;

const PLAIN = `class Pair {
	a: int32;
	b: int32;
	constructor(a: int32);
	constructor(a: int32, b: int32);
	constructor(a: int32, b: int32 = 0) {
		this.a = a;
		this.b = b == 0 ? a : b;
	}
}

const p = new Pair(2);
const q = new Pair(3, 4);
console.log(\`\${p.a + p.b} \${q.a + q.b}\`);
`;

const MACRO_GENERIC = `import { word } from "./macros";

class Box<T> {
	value: T;
	constructor(value: T) {
		this.value = value;
	}
}

const m = new Map<string, Box<int32>>();
m.set("a", new Box<int32>(7));
console.log(\`\${word()} \${m.get("a")?.value ?? -1}\`);
`;

function freshDir(): string {
	const dir = `${tmpDir()}/ms-droppedSession-${String(Math.floor(Math.random() * 1000000000))}`;
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	return dir;
}

function printedBy(entry: string, session: BuildSession): string {
	let out = "";
	const ctx = runRaiser(linkRaiserChunks(compileRaiserChunks(entry, newCliOptions(), session)).module, ["main"], (text: string): void => {
		out = out + text;
	});
	return ctx.lastError != "" ? `${out.trim()} error: ${ctx.lastError}` : out.trim();
}

// Builds in one kept session, then in another that replaces it, as an embedder does after an error or an
// ownership change, and collects: a debug build stops when the dropped session's symbols own each other.
function droppedAfter(main: string, files: string[][]): string {
	const dir = freshDir();
	try {
		writeFile(`${dir}/main.ms`, main);
		for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
		let session = createBuildSession(true);
		const first = printedBy(`${dir}/main.ms`, session);
		session = createBuildSession(true);
		const second = printedBy(`${dir}/main.ms`, session);
		collectCycles();
		return `${first} | ${second}`;
	} finally {
		removeAll(dir);
	}
}

test "a dropped kept session after a build with an overloaded constructor leaves no symbols that own each other" {
	const steps = droppedAfter(PLAIN, []);
	assert steps == "4 7 | 4 7", steps;
}

test "a dropped kept session after a macro and generic build leaves no symbols that own each other" {
	const steps = droppedAfter(MACRO_GENERIC, [["macros.ms", MACROS]]);
	assert steps == "one 7 | one 7", steps;
}
