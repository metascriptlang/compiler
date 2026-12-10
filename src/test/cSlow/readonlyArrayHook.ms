// An array hook's C name follows its op key: an array whose elements are counted through a Readonly view
// and one whose elements are not are two keys, so two hooks, whichever module of the build lowers first.
// Each test builds a small project with the compiler under test ($MSC, else `./msc`) and reads the C of
// every module. Sibling pins: hookHome.ms (hook ownership by module), readonlyRcFlavor.ms (the Ro RC ops).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function viewModule(inner: string): string {
	return `export function useView(xs: Readonly<${inner}[]>[]): number {
	const keep: Readonly<${inner}[]>[] | null = xs.length > 0 ? [xs[0], xs[0]] : null;
	return keep!.length;
}
`;
}

function ownedModule(inner: string): string {
	return `export function useOwned(xs: ${inner}[][]): number {
	const keep: ${inner}[][] | null = xs.length > 0 ? [xs[0], xs[0]] : null;
	return keep!.length;
}
`;
}

// viewFirst puts the view module at the path the build lowers first, owned the other way round.
function project(name: string, inner: string, sample: string, viewFirst: boolean): string {
	const dir = `${root}/out/readonlyArrayHook/${name}`;
	removeAll(dir);
	ensureDir(dir);
	const first = viewFirst ? "useView" : "useOwned";
	const second = viewFirst ? "useOwned" : "useView";
	writeFile(`${dir}/a.ms`, viewFirst ? viewModule(inner) : ownedModule(inner));
	writeFile(`${dir}/b.ms`, viewFirst ? ownedModule(inner) : viewModule(inner));
	writeFile(`${dir}/main.ms`, `import { ${first} } from "./a";
import { ${second} } from "./b";
const u: ${inner}[][] = [${sample}];
console.log(useView(u) + useOwned(u));
`);
	return dir;
}

function emitted(dir: string): HashMap<string, string> {
	const files = new HashMap<string, string>();
	removeAll(`${dir}/out`);
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	if (r.exitCode != 0) {
		files.set("BUILD-FAILED", `${r.output}${r.errorOutput}`);
		return files;
	}
	for (const name of readDir(`${dir}/out/debug`)) {
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/out/debug/${name}`);
		if (text.ok) files.set(name, text.value);
	}
	return files;
}

function definedName(line: string): string {
	if (!line.endsWith(") {")) return "";
	const open = line.indexOf("(");
	if (open < 0) return "";
	const head = line.substring(0, open);
	const space = head.lastIndexOf(" ");
	return space < 0 ? head : head.substring(space + 1);
}

// "<name> <Ro|plain>" per defined array Destroy hook whose element decref is a per-element loop.
function destroyHooks(files: HashMap<string, string>): string[] {
	const found: string[] = [];
	for (const file of files.keys()) {
		const lines = files.get(file)!.split("\n");
		for (let i = 0; i < lines.length; i += 1) {
			const name = definedName(lines[i]);
			if (name == "" || !name.contains("Arraystar_Array") || !name.endsWith("Destroy")) continue;
			let flavor = "none";
			for (let j = i + 1; j < lines.length && lines[j] != "}"; j += 1) {
				if (lines[j].contains("msDecrefRo(")) flavor = "Ro";
				else if (lines[j].contains("msDecref(")) flavor = "plain";
			}
			found.push(`${name} ${flavor}`);
		}
	}
	found.sort();
	return found;
}

function twoHooks(files: HashMap<string, string>): string {
	if (files.has("BUILD-FAILED")) return files.get("BUILD-FAILED")!;
	const hooks = destroyHooks(files);
	const names = new HashSet<string>();
	let ro = 0;
	let plain = 0;
	for (const h of hooks) {
		names.add(h.split(" ")[0]);
		if (h.endsWith(" Ro")) ro += 1;
		if (h.endsWith(" plain")) plain += 1;
	}
	if (hooks.length == 2 && names.size == 2 && ro == 1 && plain == 1) return "";
	return `want one Ro and one plain array Destroy hook under two names, got:\n${hooks.join("\n")}`;
}

function runs(dir: string): string {
	removeAll(`${dir}/out`);
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--output=prog"], dir);
	if (built.exitCode != 0) return `BUILD-FAILED ${built.output}${built.errorOutput}`;
	const ran = execFileResult(`${dir}/prog`, [], dir);
	return ran.exitCode == 0 ? ran.output.trim() : `exit ${ran.exitCode} ${ran.output}${ran.errorOutput}`;
}

test "a view array and an owned array of numeric arrays get two hooks whichever module lowers first" {
	let report = "";
	for (const viewFirst of [true, false]) {
		const dir = project(viewFirst ? "numView" : "numOwned", "uint16", "[1 as uint16]", viewFirst);
		const verdict = twoHooks(emitted(dir));
		if (verdict != "") report += `viewFirst=${viewFirst}: ${verdict}\n`;
	}
	assert report == "", report;
}

test "a view array and an owned array of string arrays get two hooks whichever module lowers first" {
	let report = "";
	for (const viewFirst of [true, false]) {
		const dir = project(viewFirst ? "strView" : "strOwned", "string", `["x"]`, viewFirst);
		const verdict = twoHooks(emitted(dir));
		if (verdict != "") report += `viewFirst=${viewFirst}: ${verdict}\n`;
	}
	assert report == "", report;
}

test "the two hooks of a view array and an owned array link and run" {
	const dir = project("link", "uint16", "[1 as uint16]", true);
	assert runs(dir) == "4", "useView and useOwned each count two kept arrays";
}
