import { compileToJS } from "../helpers";
import { cwd, env, execFileCapture } from "std/process";
import { ensureDir, readDir, readFile, writeFile } from "std/fs";
import { isAbsolute } from "std/fs/path";

const VEC2 = "struct Vec2 { x: float32; y: float32; }\nfunction vec2(x: float32, y: float32): Vec2 { return { x: x, y: y }; }\nfunction sum(x: float32, y: float32): float32 { return x + y; }\n";

test "a struct parameter of a routine whose calls write no struct is not copied on entry" {
	const js = compileToJS(VEC2
		+ "function a2(p: Vec2): float32 { return sum(p.x, p.y); }\n"
		+ "function a3(p: Vec2): Vec2 { return vec2(p.x, p.y); }\n"
		+ "function a5(p: Vec2): float32 { const q = vec2(1.0, 2.0); return p.x + q.x; }\n"
		+ "const v: Vec2 = { x: 3.0, y: 4.0 };\nconsole.log(`${a2(v)} ${a3(v).x} ${a5(v)}`);\n");
	assert js.ok;
	if (js.ok) { assert !js.value.contains("msValCopy_"); }
}

test "a struct parameter of a routine whose callee writes a struct field through module state is copied on entry" {
	const js = compileToJS(VEC2
		+ "let g: Vec2 = { x: 1.0, y: 1.0 };\nfunction bump(): void { g.x++; }\n"
		+ "function a6(p: Vec2): float32 { bump(); return p.x; }\nconsole.log(`${a6(g)}`);\n");
	assert js.ok;
	if (js.ok) { assert js.value.contains("p = msValCopy_"); }
}

test "a struct parameter a nested closure captures is copied on entry" {
	const js = compileToJS(VEC2
		+ "function a7(p: Vec2): () => float32 { return () => sum(p.x, p.y); }\n"
		+ "const v: Vec2 = { x: 3.0, y: 4.0 };\nconsole.log(`${a7(v)()}`);\n");
	assert js.ok;
	if (js.ok) { assert js.value.contains("p = msValCopy_"); }
}

// Across modules the decision is made once every module is lowered: a.ms is lowered before b.ms (the
// import cycle puts it first), so its routines call b's before b is lowered. Built and run with the
// compiler under test, $MSC else ./msc; the corpus program of the same name prints the result on every lane.
const CYCLE_MAIN = "import { Vec2, gv, twice } from \"./b\";\nimport { scaled, readsAfter } from \"./a\";\n"
	+ "const v: Vec2 = { x: 3, y: 4 };\nconsole.log(`${scaled(v)} ${twice(v)} ${readsAfter(gv)} ${gv.x}`);\n";
const CYCLE_A = "import { Vec2, total, bump } from \"./b\";\n"
	+ "export function scaled(p: Vec2): int32 { return total(p.x, p.y) * 2; }\n"
	+ "export function readsAfter(p: Vec2): int32 { bump(); return p.x; }\n";
const CYCLE_B = "import { scaled } from \"./a\";\nexport struct Vec2 { x: int32; y: int32; }\nexport let gv: Vec2 = { x: 1, y: 1 };\n"
	+ "export function total(x: int32, y: int32): int32 { return x + y; }\nexport function bump(): void { gv.x = 9; }\n"
	+ "export function twice(p: Vec2): int32 { return scaled(p); }\n";

function compilerPath(): string {
	const named = env.get("MSC");
	if (named != "") return isAbsolute(named) ? named : `${cwd()}/${named}`;
	return `${cwd()}/msc`;
}

function cycleSandbox(name: string): string {
	const dir = `${cwd()}/out/valueParamCopy-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	for (const [file, text] of [["main.ms", CYCLE_MAIN], ["a.ms", CYCLE_A], ["b.ms", CYCLE_B]]) {
		if (!writeFile(`${dir}/${file}`, text).ok) throw new Error("cannot write " + dir);
	}
	return dir;
}

function build(dir: string, args: string[]): string {
	const r = execFileCapture(compilerPath(), args, dir);
	return r.ok ? "" : "FAILED " + r.error.output + r.error.errorOutput;
}

// The first statement of the named function's body.
function entryOf(js: string, name: string): string {
	let at = js.indexOf(`function ${name}__`);
	if (at < 0) at = js.indexOf(`function ${name}(`);
	if (at < 0) return `no function ${name}`;
	const start = js.indexOf("\n", at) + 1;
	return js.slice(start, js.indexOf("\n", start)).trim();
}

function treeFile(tree: string, source: string): string {
	const manifest = readFile(`${tree}/_manifest.json`);
	if (!manifest.ok) return "";
	const key = `/${source}", "out": "`;
	const at = manifest.value.indexOf(key);
	if (at < 0) return "";
	const from = at + key.length;
	const file = readFile(`${tree}/${manifest.value.slice(from, manifest.value.indexOf("\"", from))}`);
	return file.ok ? file.value : "";
}

test "a struct parameter whose callee in a module lowered later writes nothing is not copied on entry in the bundle" {
	const dir = cycleSandbox("bundle");
	const built = build(dir, ["build", "main.ms", "--target=js", `--output=${dir}/bundle.js`]);
	assert built == "", built;
	const js = readFile(`${dir}/bundle.js`);
	assert js.ok;
	if (!js.ok) return;
	assert !entryOf(js.value, "scaled").startsWith("p = msValCopy_"), entryOf(js.value, "scaled");
	assert !entryOf(js.value, "twice").startsWith("p = msValCopy_"), entryOf(js.value, "twice");
	assert entryOf(js.value, "readsAfter").startsWith("p = msValCopy_"), entryOf(js.value, "readsAfter");
	const r = execFileCapture("node", [`${dir}/bundle.js`]);
	assert r.ok && r.value.trim() == "14 14 1 9", r.ok ? r.value : r.error.errorOutput;
}

test "a struct parameter whose callee in a module lowered later writes nothing is not copied on entry in the split tree" {
	const dir = cycleSandbox("split");
	const built = build(dir, ["build", "main.ms", "--target=js", "--split", `--output=${dir}/tree`]);
	assert built == "", built;
	const a = treeFile(`${dir}/tree`, "a.ms");
	const b = treeFile(`${dir}/tree`, "b.ms");
	assert !entryOf(a, "scaled").startsWith("p = msValCopy_"), entryOf(a, "scaled");
	assert !entryOf(b, "twice").startsWith("p = msValCopy_"), entryOf(b, "twice");
	assert entryOf(a, "readsAfter").startsWith("p = msValCopy_"), entryOf(a, "readsAfter");
}

// The corpus program refCellWriteLeavesAStructParamUncopiedOnJs: `fill` writes its `ref` parameter, which JS reads as `out[0][out[1]]`.
const LEVELS = "struct L { levels: Vec<int32>; }\nfunction fill(n: int32, ref out: Vec<int32>): void { out.push(n); }\n"
	+ "function slots(this l: L, n: int32): Vec<int32> { let out: Vec<int32> = []; fill(l.levels[n], out); return out; }\n"
	+ "let gl: L = { levels: [2, 3] };\nfunction written(this l: L): int32 { fill(9, gl.levels); return l.levels.length as int32; }\n"
	+ "const l: L = { levels: [2, 3] };\nconsole.log(`${l.slots(1).length} ${gl.written()}`);\n";

test "a struct parameter of a routine that fills its own local through a ref callee is not copied on entry" {
	const dir = `${cwd()}/out/valueParamCopy-levels-${performance.now().toString()}`;
	ensureDir(dir);
	assert writeFile(`${dir}/main.ms`, LEVELS).ok;
	const built = build(dir, ["build", "main.ms", "--target=js", `--output=${dir}/main.js`]);
	assert built == "", built;
	const js = readFile(`${dir}/main.js`);
	assert js.ok;
	if (!js.ok) return;
	assert !entryOf(js.value, "slots").startsWith("l = msValCopy_"), entryOf(js.value, "slots");
	assert entryOf(js.value, "written").startsWith("l = msValCopy_"), entryOf(js.value, "written");
	const r = execFileCapture("node", [`${dir}/main.js`]);
	assert r.ok && r.value.trim() == "1 2", r.ok ? r.value : r.error.errorOutput;
}

// The corpus program refElementStoreLeavesTheCallersStructUncopied, built on both backends: `fill` stores into an
// element through its `ref` parameter, which `slots` points at its own local and `written` at the module variable.
function builtProgram(name: string, args: string[], program: string = "refElementStoreLeavesTheCallersStructUncopied"): string {
	const dir = `${cwd()}/out/valueParamCopy-${name}-${performance.now().toString()}`;
	ensureDir(dir);
	const source = readFile(`${cwd()}/src/test/corpus/programs/${program}.ms`);
	if (!source.ok || !writeFile(`${dir}/main.ms`, source.value).ok) return "";
	const built = build(dir, args);
	return built == "" ? dir : "";
}

test "an element store through a ref parameter copies the caller's struct on JS only where it lands in its source" {
	const dir = builtProgram("elementjs", ["build", "main.ms", "--target=js", "--output=main.js"]);
	assert dir != "";
	const js = readFile(`${dir}/main.js`);
	assert js.ok;
	if (!js.ok) return;
	assert !entryOf(js.value, "slots").startsWith("l = msValCopy_"), entryOf(js.value, "slots");
	assert !entryOf(js.value, "rowEnd").startsWith("l = msValCopy_"), entryOf(js.value, "rowEnd");
	assert entryOf(js.value, "written").startsWith("l = msValCopy_"), entryOf(js.value, "written");
}

test "a pure reader whose chain stores through a ref parameter into its own local copies no struct on C" {
	const dir = builtProgram("elementc", ["build", "main.ms", "--emit=c"]);
	assert dir != "";
	const emitted = readDir(`${dir}/out/debug`).filter((name: string): boolean => name.endsWith("mainOms.c"));
	assert emitted.length == 1, emitted.join(" ");
	if (emitted.length != 1) return;
	const c = readFile(`${dir}/out/debug/${emitted[0]}`);
	assert c.ok;
	if (!c.ok) return;
	const copies = c.value.split("\n").filter((line: string): boolean => line.contains("OmsCopy((&(")).map((line: string): string => line.trim());
	assert !copies.some((line: string): boolean => line.contains("shaped__") && line.contains("mainOms).layout")), copies.join("\n");
	assert !copies.some((line: string): boolean => line.contains("(&(l__") && line.endsWith("mainOms)));")), copies.join("\n");
}

// The corpus program elementStoreIntoAnotherPlacesArrayLeavesAStructUncopied: `decorations` reaches an int store into
// a module registry's `indices`, `kept` one into `gl.levels`, the field its own parameter holds.
const PLACES = "elementStoreIntoAnotherPlacesArrayLeavesAStructUncopied";

test "an element store into another place's value array leaves a struct parameter uncopied on JS" {
	const dir = builtProgram("placejs", ["build", "main.ms", "--target=js", "--output=main.js"], PLACES);
	assert dir != "";
	const js = readFile(`${dir}/main.js`);
	assert js.ok;
	if (!js.ok) return;
	assert !entryOf(js.value, "decorations").startsWith("l = msValCopy_"), entryOf(js.value, "decorations");
	assert entryOf(js.value, "kept").startsWith("l = msValCopy_"), entryOf(js.value, "kept");
}

test "an element store into another place's value array leaves a struct argument uncopied on C" {
	const dir = builtProgram("placec", ["build", "main.ms", "--emit=c"], PLACES);
	assert dir != "";
	const emitted = readDir(`${dir}/out/debug`).filter((name: string): boolean => name.endsWith("mainOms.c"));
	assert emitted.length == 1, emitted.join(" ");
	if (emitted.length != 1) return;
	const c = readFile(`${dir}/out/debug/${emitted[0]}`);
	assert c.ok;
	if (!c.ok) return;
	const copies = c.value.split("\n").filter((line: string): boolean => line.contains("OmsCopy((&(")).map((line: string): string => line.trim());
	assert !copies.some((line: string): boolean => line.contains("entry__") && line.contains("mainOms).layout")), copies.join("\n");
	assert copies.some((line: string): boolean => line.contains("(&(gl__")), copies.join("\n");
}

// The corpus program calleeWriteReachesOnlyWhatItsLocationHolds: a write is counted only against values the written
// location can hold. `growTo` resizes a `Vec<float32>` through `ref`, `bump` writes an `int32` field; `setCol` assigns
// the `Color` field it is handed as JS's pair `[ctx, "col"]`, `paint` and `refill` write the `Color` array.
const REACH = "calleeWriteReachesOnlyWhatItsLocationHolds";

function bodyOf(js: string, name: string): string {
	const at = js.indexOf(`function ${name}__`);
	if (at < 0) return `no function ${name}`;
	return js.slice(at, js.indexOf("\n}", at));
}

test "a struct parameter is not copied for a callee resizing an array that cannot hold it, and is for a ref field assignment" {
	const dir = builtProgram("reachjs", ["build", "main.ms", "--target=js", "--output=main.js"], REACH);
	assert dir != "";
	const js = readFile(`${dir}/main.js`);
	assert js.ok;
	if (!js.ok) return;
	assert !bodyOf(js.value, "viaGrow").contains("msValCopy_"), bodyOf(js.value, "viaGrow");
	assert entryOf(js.value, "viaSet").startsWith("c = msValCopy_"), entryOf(js.value, "viaSet");
	assert entryOf(js.value, "viaPoly").startsWith("p = msValCopy_"), entryOf(js.value, "viaPoly");
}

test "a local bound to an element is not copied for a callee whose writes cannot reach it, and is where they can" {
	const dir = builtProgram("reachcursor", ["build", "main.ms", "--target=js", "--output=main.js"], REACH);
	assert dir != "";
	const js = readFile(`${dir}/main.js`);
	assert js.ok;
	if (!js.ok) return;
	assert entryOf(js.value, "fieldCall").startsWith("const c = s.colors["), entryOf(js.value, "fieldCall");
	assert entryOf(js.value, "growCall").startsWith("const c = s.colors["), entryOf(js.value, "growCall");
	assert entryOf(js.value, "paintCall").startsWith("const c = msValCopy_"), entryOf(js.value, "paintCall");
	assert entryOf(js.value, "refillCall").startsWith("const c = msValCopy_"), entryOf(js.value, "refillCall");
	assert entryOf(js.value, "vecCall").startsWith("const v = msValCopy_"), entryOf(js.value, "vecCall");
}
