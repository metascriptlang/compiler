// The C of one project does not depend on the directory it is built in: names, instances and unit
// layout are the same at two paths, and only `#line` carries the absolute path, which `--trimpath`
// roots. Each test builds the same project at two directories with the compiler under test ($MSC,
// else `./msc`) and compares every emitted C file. Each project carries its own build.ms, because the
// project root names its modules and is found by walking up to the nearest one.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

// Outside the compiler checkout: a project under the compiler root is named relative to that root.
function scratchRoot(): string {
	const base = platform == "windows" ? "C:/tmp" : "/tmp";
	ensureDir(base);
	let n = performance.now() as int64;
	while (exists(`${base}/msc-path-independence-${n}`)) n = n + 1;
	return `${base}/msc-path-independence-${n}`;
}

const LIB = `export function twice<T>(x: T): T { return x; }
export class Wrap<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	get(): T { return this.v; }
}
export const shared = new Wrap<int32>(3);
`;
const MAIN = `import { twice, Wrap, shared } from "./lib";
const m = new HashMap<string, int32>();
m.set("a", twice(2));
const list: Array<Wrap<string>> = [new Wrap<string>("x")];
console.log(m.get("a"), list.length, shared.get(), twice<Wrap<int32>>(shared).get());
`;

function build(dir: string, trim: boolean): string[] {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/build.ms`, "const config = {};\nexport default config;\n");
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/main.ms`, MAIN);
	const args = ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"];
	if (trim) args.push("--trimpath");
	const r = execFileResult(msc, args, dir);
	if (r.exitCode != 0) return [`BUILD-FAILED ${r.output}${r.errorOutput}`];
	const files: string[] = [];
	for (const name of readDir(`${dir}/out/debug`)) {
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/out/debug/${name}`);
		if (text.ok) files.push(`${name}\n${text.value}`);
	}
	files.sort();
	return files;
}

function withoutLineDirectives(files: string[]): string[] {
	return files.map((f: string): string => f.split("\n").filter((line: string): boolean => !line.startsWith("#line ")).join("\n"));
}

function firstDifference(a: string[], b: string[]): string {
	if (a.length != b.length) return `${a.length} files against ${b.length}`;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] == b[i]) continue;
		const left = a[i].split("\n");
		const right = b[i].split("\n");
		for (let k = 0; k < left.length && k < right.length; k += 1) {
			if (left[k] != right[k]) return `${left[0]} line ${k}: ${left[k]} | ${right[k]}`;
		}
		return `${left[0]}: length differs`;
	}
	return "";
}

test "one project at two directories emits the same C names, instances and files, whatever its #line paths" {
	const work = scratchRoot();
	const a = build(`${work}/a`, false);
	const b = build(`${work}/bb/cc/dd`, false);
	assert a.length > 2 && !a[0].startsWith("BUILD-FAILED") && !b[0].startsWith("BUILD-FAILED"), a[0] + b[0];
	const diff = firstDifference(withoutLineDirectives(a), withoutLineDirectives(b));
	removeAll(work);
	assert diff == "", diff;
	assert a.some((f: string): boolean => f.contains("twice_") && f.contains("Wrap")), "the project instance is emitted";
	assert a.some((f: string): boolean => f.contains("HashMap")), "the std instance is emitted";
}

test "with --trimpath one project at two directories emits byte-identical C, #line included" {
	const work = scratchRoot();
	const a = build(`${work}/a`, true);
	const b = build(`${work}/bb/cc/dd`, true);
	assert a.length > 2 && !a[0].startsWith("BUILD-FAILED") && !b[0].startsWith("BUILD-FAILED"), a[0] + b[0];
	const diff = firstDifference(a, b);
	removeAll(work);
	assert diff == "", diff;
	for (const f of a) assert !f.contains(work), "no emitted file names its build directory";
}
