// A build with MSC_SETTLE_FROM_ROWS=1 settles the whole-program passes from the per-unit rows alone, as a build that holds every
// module's rows and no tree would. Its facts are the tree walk's, so the C it emits equals the C of a build without the switch.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

function side(own: string, other: string): string {
	return `import { each${other} } from "./${other.toLowerCase()}";
export function each${own}(xs: string[], fn: (s: string) => string[]): int32 {
	let n: int32 = 0;
	for (let i = 0; i < xs.length; i++) n += fn(xs[i]).length as int32;
	return n;
}
export function run${own}(xs: string[]): int32 {
	return each${other}(xs, (s: string): string[] => s.split(" "));
}
`;
}

const LIB = `export class Box {
	n: int32 = 0;
	label: string = "";
	parts: string[] = [];
	onDestroy(): void {
		console.log("box gone", this.n);
	}
}
export class Shelf {
	box: Box | null = null;
	names: string[] = [];
}
export function mayThrow(n: int32): int32 {
	if (n < 0) throw new Error("negative");
	return n;
}
export function viaThrower(n: int32): int32 {
	return mayThrow(n) + 1;
}
export function calm(n: int32): int32 {
	return n * 2;
}
export function shelve(shelf: Shelf, b: Box, name: string): void {
	shelf.box = b;
	shelf.names.push(name);
}
export function firstPart(b: Box): string {
	return b.parts[0];
}
let held: ((s: string) => int32) | null = null;
export function keep(fn: (s: string) => int32): void {
	held = fn;
}
`;

const MAIN = `import { Box, Shelf, mayThrow, viaThrower, calm, shelve, firstPart, keep } from "./lib";
import { runA } from "./a";
import { runB } from "./b";
const shelf = new Shelf();
const b = new Box();
b.parts.push("p");
b.n = calm(3);
shelve(shelf, b, "one");
keep((s: string): int32 => s.length + b.n);
let caught = 0;
try {
	viaThrower(-1);
} catch (e) {
	caught = 1;
}
console.log(runA(["a b", "c"]) + runB(["d"]), viaThrower(2), firstPart(b), caught);
`;

function project(name: string): string {
	const dir = `${root}/out/settleFromRows/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/a.ms`, side("A", "B"));
	writeFile(`${dir}/b.ms`, side("B", "A"));
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/main.ms`, MAIN);
	return dir;
}

function cUnder(dir: string): string {
	let code = "";
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			code += cUnder(`${dir}/${name.replace("/", "")}`);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) code += `// ${name}\n${text.value}`;
	}
	return code;
}

// The C a fresh build of the project emits, and the flows file it wrote.
function build(dir: string, name: string, vars: string[][]): string[] {
	const flows = `${dir}/${name}.flows`;
	const all = [...vars, ["MSC_FLOWS", flows], ["MSC_NO_GLOBAL_CACHE", "1"], ["MSC_CACHE_DIR", `${dir}/cache-${name}`]];
	for (const v of all) env.set(v[0], v[1]);
	removeAll(`${dir}/out`);
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	for (const v of all) env.set(v[0], "");
	if (r.exitCode != 0) throw new Error(`${r.output}${r.errorOutput}`.substring(0, 1500));
	const f = readFile(flows);
	return [cUnder(`${dir}/out`), f.ok ? f.value : ""];
}

test "every module settled from its rows emits the C the tree walk emits" {
	const dir = project("same");
	const walk = build(dir, "walk", []);
	const rows = build(dir, "rows", [["MSC_SETTLE_FROM_ROWS", "1"]]);
	assert walk[0].length > 1000, "the control emitted C";
	assert rows[0] == walk[0], `the C differs: ${rows[0].length} bytes from rows, ${walk[0].length} from trees`;
}

test "the switch makes the passes settle from rows, and a build without it settles none" {
	const dir = project("flows");
	const walk = build(dir, "walk", []);
	const rows = build(dir, "rows", [["MSC_SETTLE_FROM_ROWS", "1"]]);
	assert !walk[1].contains("a.raiseRows.settle"), "a build without the switch collects no raise rows";
	for (const flow of ["a.raiseRows.settle", "a.sinkRows.settle"]) assert rows[1].contains(`${flow}\t`), `${flow} is recorded under the switch`;
}
