// A host import (`@import("node:fs", …)`) is written only for the bindings the emitted code names:
// the bundle by its kept declarations, a split file by its own code and its extern declarations.
// Built and run with the compiler under test, $MSC else ./msc.

import { cwd, env, execFileCapture } from "std/process";
import { readFile, writeFile, ensureDir } from "std/fs";
import { isAbsolute } from "std/fs/path";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

function sandbox(name: string, files: string[]): string {
	const dir = `${cwd()}/out/externImportDemand-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	for (let i = 0; i + 1 < files.length; i += 2) {
		if (!writeFile(`${dir}/${files[i]}`, files[i + 1]).ok) throw new Error("cannot write " + dir);
	}
	return dir;
}

function msc(dir: string, args: string[]): string {
	const r = execFileCapture(compilerPath(), args, dir);
	return r.ok ? r.value : "FAILED " + r.error.output + r.error.errorOutput;
}

function bundle(dir: string): string {
	const built = msc(dir, ["build", "--target=js", `--output=${dir}/bundle.js`, "main.ms"]);
	if (built.startsWith("FAILED")) return built;
	const text = readFile(`${dir}/bundle.js`);
	return text.ok ? text.value : "FAILED no bundle";
}

function runNode(args: string[], dir: string): string {
	const r = execFileCapture("node", args, dir);
	return r.ok ? r.value.trim() : "FAILED " + r.error.errorOutput;
}

// The emitted file of one sandbox source, as the tree's manifest places it.
function treeFile(dir: string, source: string): string {
	const manifest = readFile(`${dir}/tree/_manifest.json`);
	if (!manifest.ok) return "FAILED no manifest";
	for (const line of manifest.value.split("\n")) {
		if (!line.includes(`"source": "`) || !line.includes(`/${source}"`)) continue;
		const at = line.indexOf("\"out\": \"") + 8;
		const text = readFile(`${dir}/tree/${line.slice(at, line.indexOf("\"", at))}`);
		return text.ok ? text.value : "FAILED unreadable " + source;
	}
	return "FAILED no " + source + " in the manifest";
}

function importLines(js: string): string {
	return js.split("\n").filter((line: string): boolean => line.startsWith("import ")).join("\n");
}

const comptimeOnly = `import { readFile } from "std/fs";
import { dirname, join } from "std/fs/path";
import { expansionFile } from "std/meta";

@comptime function embedded(file: string): string {
	const s = readFile(join(dirname(expansionFile()), file));
	return s.ok ? s.value : "";
}

const TEXT: string = embedded("data.txt");
console.log(TEXT.length);
`;

const atRunTime = `import { readFile } from "std/fs";

const s = readFile("data.txt");
console.log(s.ok ? s.value.length : -1);
`;

const ownExterns = `@import("node:os", { hostname, cpus, totalmem });
extern function hostname(): string;
extern function totalmem(): number;

console.log(hostname().length > 0);
`;

const genericLib = `@import("node:os", { hostname });
extern function hostname(): string;

export class Box<T> {
	value: T;
	constructor(value: T) { this.value = value; }
}

export function host(): string { return hostname(); }
`;

const genericMain = `import { Box, host } from "./lib";

const box = new Box<int32>(7);
console.log(\`\${box.value} \${host().length > 0}\`);
`;

const patternLib = `@import("node:crypto", { createHash });
extern function digestHex(algorithm: string, text: string): string from "createHash(#).update(#).digest('hex')";

export function shortHash(text: string): string { return digestHex("sha256", text).slice(0, 8); }
`;

const patternMain = `import { shortHash } from "./lib";

console.log(shortHash("a"));
`;

const splitEntry = "const t = process.argv[1], m = require(t + '/_manifest.json').modules.find((x) => x.source.endsWith('/main.ms')); import(require('url').pathToFileURL(t + '/' + m.out).href);";

test "a host module reached only from compile-time code is not imported by the bundle" {
	const dir = sandbox("comptime", ["main.ms", comptimeOnly, "data.txt", "hello\n"]);
	const js = bundle(dir);
	assert !js.startsWith("FAILED"), js;
	assert !js.includes("from \"node:"), importLines(js);
	assert runNode([`${dir}/bundle.js`], dir) == "6";
}

test "a bundle that calls the host function keeps its import" {
	const dir = sandbox("runtime", ["main.ms", atRunTime, "data.txt", "hello\n"]);
	const js = bundle(dir);
	assert !js.startsWith("FAILED"), js;
	assert importLines(js).includes("readFileSync"), importLines(js);
	assert runNode([`${dir}/bundle.js`], dir) == "6";
}

test "the bundle imports only the host bindings its kept code names" {
	const dir = sandbox("bundleOwn", ["main.ms", ownExterns]);
	const js = bundle(dir);
	assert !js.startsWith("FAILED"), js;
	assert importLines(js) == "import { hostname } from \"node:os\";", importLines(js);
	assert runNode([`${dir}/bundle.js`], dir) == "true";
}

test "a split file imports the host bindings it names or declares, and no other" {
	const dir = sandbox("splitOwn", ["main.ms", ownExterns]);
	const built = msc(dir, ["build", "--target=js", "--split", `--output=${dir}/tree`, "main.ms"]);
	assert !built.startsWith("FAILED"), built;
	const main = treeFile(dir, "main.ms");
	assert importLines(main).startsWith("import { hostname, totalmem } from \"node:os\";\n"), main.startsWith("FAILED") ? main : importLines(main);
	assert runNode(["-e", splitEntry, `${dir}/tree`], dir) == "true";
}

test "a generic instance file imports no host binding its code does not name" {
	const dir = sandbox("splitInstance", ["main.ms", genericMain, "lib.ms", genericLib]);
	const built = msc(dir, ["build", "--target=js", "--split", `--output=${dir}/tree`, "main.ms"]);
	assert !built.startsWith("FAILED"), built;
	const listed = execFileCapture("ls", [`${dir}/tree/_inst`]);
	assert listed.ok, "no _inst directory";
	const boxFiles = listed.value.split("\n").filter((name: string): boolean => name.startsWith("Box_"));
	assert boxFiles.length == 1, listed.value;
	const inst = readFile(`${dir}/tree/_inst/${boxFiles[0]}`);
	assert inst.ok && !inst.value.includes("node:os"), inst.ok ? importLines(inst.value) : "no instance file";
	const lib = treeFile(dir, "lib.ms");
	assert lib.includes("import { hostname } from \"node:os\";"), lib.startsWith("FAILED") ? lib : importLines(lib);
	assert runNode(["-e", splitEntry, `${dir}/tree`], dir) == "7 true";
}

test "a host binding named only inside an extern pattern is imported by the split file and by the bundle" {
	const dir = sandbox("splitPattern", ["main.ms", patternMain, "lib.jms", patternLib]);
	const built = msc(dir, ["build", "--target=js", "--split", `--output=${dir}/tree`, "main.ms"]);
	assert !built.startsWith("FAILED"), built;
	const lib = treeFile(dir, "lib.jms");
	assert lib.includes("import { createHash } from \"node:crypto\";"), lib.startsWith("FAILED") ? lib : importLines(lib);
	assert runNode(["-e", splitEntry, `${dir}/tree`], dir) == "ca978112";
	const bundled = bundle(dir);
	assert bundled.includes("import { createHash } from \"node:crypto\";"), importLines(bundled);
}
