// What a module's analysis reads of another module does not depend on which of the two is analysed first: each test
// builds a project of two modules that import each other with the compiler under test ($MSC, else `./msc`) and
// compares what the two emit for the same code. The single-module side is in callbackReaderClones.ms.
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

function emitted(name: string): string {
	const dir = `${root}/out/analysisOrder/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/a.ms`, side("A", "B"));
	writeFile(`${dir}/b.ms`, side("B", "A"));
	writeFile(`${dir}/main.ms`, "import { runA } from \"./a\";\nimport { runB } from \"./b\";\nconsole.log(runA([\"a b\", \"c\"]) + runB([\"d\"]));\n");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	return cUnder(`${dir}/out`);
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
		if (text.ok) code += text.value;
	}
	return code;
}

function calls(code: string, token: string): int32 {
	let n: int32 = 0;
	for (const line of code.split("\n")) {
		if (line.contains(token) && line.contains("return")) n += 1;
	}
	return n;
}

test "two modules that import each other call each other's callback reader through its clone" {
	const code = emitted("cycle");
	assert calls(code, "eachAdollarlent_") == 1, "runB calls the clone of eachA";
	assert calls(code, "eachBdollarlent_") == 1, "runA calls the clone of eachB";
}

const BOX = "export class Box { s: string = \"\"; }\n";
const CYCLIC_BOX = "export class Box { s: string = \"\"; next: Box | null = null; }\n";
const MAP_BOX = "export class Box { s: string = \"\"; kids: Map<string, Box> = new Map<string, Box>(); }\n";

const HOLDER = `export function each(xs: Box[], f: () => void): number {
	let n = 0;
	for (const b of xs) {
		f();
		n += b.s.length;
	}
	return n;
}
`;

function forwarder(own: string, to: string): string {
	return `import { Box } from "./box";
import { each${to} } from "./${to.toLowerCase()}";
export function each${own}(xs: Box[], f: () => void): number { return each${to}(xs, f); }
`;
}

function holder(own: string, back: string): string {
	return `import { Box } from "./box";
import { each${back} } from "./${back.toLowerCase()}";
${HOLDER.replace("function each(", `function each${own}(`)}export function via${back}(xs: Box[], f: () => void): number { return each${back}(xs, f); }
`;
}

function cycleC(name: string, modules: string[][], imports: string[][], calls: string[], box: string = BOX): string {
	const dir = `${root}/out/analysisOrder/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/box.ms`, box);
	for (const m of modules) writeFile(`${dir}/${m[0]}.ms`, m[1]);
	const head = imports.map((i: string[]): string => `import { ${i[1]} } from "./${i[0]}";\n`).join("");
	const sum = calls.map((c: string): string => `${c}([new Box()], (): void => { console.log("${c}"); })`).join(" + ");
	writeFile(`${dir}/main.ms`, `${head}import { Box } from "./box";\nconsole.log(${sum});\n`);
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	return sortedC(`${dir}/out`);
}

function sortedC(dir: string): string {
	let code = "";
	for (const name of readDir(dir).sort()) {
		if (name.endsWith("/")) {
			code += sortedC(`${dir}/${name.replace("/", "")}`);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) code += `== ${name}\n${text.value}`;
	}
	return code;
}

test "a callback reader that forwards into a later module of an import cycle emits the same C whichever module main imports first" {
	const modules = [["a", forwarder("A", "B")], ["b", holder("B", "A")]];
	const ab = cycleC("forward2", modules, [["a", "eachA"], ["b", "viaA"]], ["eachA", "viaA"]);
	const ba = cycleC("forward2", modules, [["b", "viaA"], ["a", "eachA"]], ["eachA", "viaA"]);
	assert calls(ab, "eachBdollarlent_") > 0, "eachA calls the clone of eachB, which holds a field across its callback";
	assert ab == ba, "the C of the cycle does not depend on the order of main's imports";
}

test "a callback reader two forwards away in a three-module import cycle emits the same C whichever module main imports first" {
	const modules = [["a", forwarder("A", "B")], ["b", forwarder("B", "C")], ["c", holder("C", "A")]];
	const abc = cycleC("forward3", modules, [["a", "eachA"], ["b", "eachB"], ["c", "viaA"]], ["eachA", "eachB", "viaA"]);
	const cba = cycleC("forward3", modules, [["c", "viaA"], ["b", "eachB"], ["a", "eachA"]], ["eachA", "eachB", "viaA"]);
	assert calls(abc, "eachCdollarlent_") > 0, "eachB calls the clone of eachC, which holds a field across its callback";
	assert abc == cba, "the C of the cycle does not depend on the order of main's imports";
}

test "the trace routine of a cyclic element's array is defined in the same module whichever module of the import cycle main imports first" {
	const modules = [["a", forwarder("A", "B")], ["b", holder("B", "A")]];
	const ab = cycleC("trace2", modules, [["a", "eachA"], ["b", "viaA"]], ["eachA", "viaA"], CYCLIC_BOX);
	const ba = cycleC("trace2", modules, [["b", "viaA"], ["a", "eachA"]], ["eachA", "viaA"], CYCLIC_BOX);
	assert ab.contains("RefCellTrace(msRefArray* self_p0"), "the cycle emits the trace routine of Box[]";
	assert ab == ba, "the C of the cycle does not depend on the order of main's imports";
}

test "the trace routine of a three-module import cycle is defined in the same module whichever module main imports first" {
	const modules = [["a", forwarder("A", "B")], ["b", forwarder("B", "C")], ["c", holder("C", "A")]];
	const abc = cycleC("trace3", modules, [["a", "eachA"], ["b", "eachB"], ["c", "viaA"]], ["eachA", "eachB", "viaA"], CYCLIC_BOX);
	const cba = cycleC("trace3", modules, [["c", "viaA"], ["b", "eachB"], ["a", "eachA"]], ["eachA", "eachB", "viaA"], CYCLIC_BOX);
	assert abc.contains("RefCellTrace(msRefArray* self_p0"), "the cycle emits the trace routine of Box[]";
	assert abc == cba, "the C of the cycle does not depend on the order of main's imports";
}

test "the trace routine of an array whose element holds a Map of itself is defined in the same module whichever module main imports first" {
	const modules = [["a", forwarder("A", "B")], ["b", holder("B", "A")]];
	const ab = cycleC("traceMap", modules, [["a", "eachA"], ["b", "viaA"]], ["eachA", "viaA"], MAP_BOX);
	const ba = cycleC("traceMap", modules, [["b", "viaA"], ["a", "eachA"]], ["eachA", "viaA"], MAP_BOX);
	assert ab.contains("RefCellTrace("), "the cycle emits a trace routine";
	assert ab == ba, "the C of the cycle does not depend on the order of main's imports";
}
