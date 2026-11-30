// E2E C: `@exportName` on a module let names its C storage. The defining module emits the global under that
// name with external linkage, a reader in another module declares the same name extern, and a @threadLocal one
// keeps the thread storage class on both. The JS twin sits beside it. The running consumers are corpus
// exportedModuleLet (a C file reads and writes both lets) and lang/exportSymbols.

import { compileToC, compileToJS, compileProjectToC, MapEntry } from "../helpers";

function refusal(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

function emitProject(lib: string, main: string = "bump();\nconst n: int32 = tally + mark;\n", names: string = "tally, mark, bump"): string {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: lib },
		{ entryPath: "test/main.ms", entrySource: `import { ${names} } from "./lib";\n${main}` },
	];
	return compileProjectToC(entries, "test/main.ms");
}

const BUMP = "export function bump(): void { tally += 1; mark += 1; }\n";

test "C: an @exportName let is defined under its C name and another module declares that name extern" {
	const c = emitProject("@exportName(\"pinTally\") export let tally: int32 = 5;\n@threadLocal @exportName(\"pinMark\") export let mark: int32;\n" + BUMP);
	assert c.contains("MS_LIB_EXPORT int32_t pinTally = (int32_t)5;"), c;
	assert c.contains("extern int32_t pinTally;"), c;
	assert !c.contains("tally__"), c;
}

test "C: an @exportName @threadLocal let keeps the thread storage class at its definition and its extern" {
	const c = emitProject("@exportName(\"pinTally\") export let tally: int32 = 5;\n@threadLocal @exportName(\"pinMark\") export let mark: int32;\n" + BUMP);
	assert c.contains("MS_LIB_EXPORT MS_THREAD_LOCAL int32_t pinMark;"), c;
	assert c.contains("extern MS_THREAD_LOCAL int32_t pinMark;"), c;
	assert !c.contains("mark__"), c;
}

test "C: a bare @exportName on a let keeps its declared name" {
	const c = emitProject("@exportName export let tally: int32 = 5;\n@threadLocal @exportName export let mark: int32;\n" + BUMP);
	assert c.contains("MS_LIB_EXPORT int32_t tally = (int32_t)5;"), c;
	assert c.contains("extern MS_THREAD_LOCAL int32_t mark;"), c;
}

test "C: an @exportName let with a computed initializer is assigned under its C name" {
	const c = compileToC("function twice(n: int32): int32 { return n * 2; }\n@exportName(\"pinTwice\") let doubled: int32 = twice(21);\nconsole.log(doubled);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("int32_t pinTwice;"), c.value;
	assert c.value.contains("pinTwice = twice"), c.value;
}

test "C: @exportName refuses an extern variable, a local and an initialized @threadLocal" {
	const bound = refusal("@exportName(\"pinErr\") extern let cErr: int32 from \"errno\";\nconsole.log(cErr);\n");
	assert bound.contains("an extern variable binds one"), bound;
	const local = refusal("function f(): int32 {\n\t@exportName(\"pinInner\") let inner: int32 = 2;\n\tinner += 1;\n\treturn inner;\n}\nconsole.log(f());\n");
	assert local.contains("@exportName applies to a module-level function, let, const or struct"), local;
	const localFn = refusal("function f(): int32 {\n\t@exportName(\"pinInnerFn\") function g(): int32 { return 3; }\n\treturn g();\n}\nconsole.log(f());\n");
	assert localFn.contains("@exportName applies to a module-level function, let, const or struct"), localFn;
	const started = refusal("@threadLocal @exportName(\"pinMark\") let mark: int32 = 3;\nconsole.log(mark);\n");
	assert started.contains("a @threadLocal variable takes no initializer"), started;
	const shape = refusal("@exportName(\"pinShape\") class Shape {}\nconsole.log(new Shape() != null);\n");
	assert shape.contains("@exportName applies to a module-level function, let, const or struct"), shape;
}

test "C: a bare @exportName on a declaration list names every variable, and a named one is refused there" {
	const c = compileToC("@exportName let tallyA: int32 = 1, tallyB: int32 = 2;\nconsole.log(tallyA + tallyB);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("int32_t tallyA = (int32_t)1;"), c.value;
	assert c.value.contains("int32_t tallyB = (int32_t)2;"), c.value;
	const named = refusal("@exportName(\"pinPair\") let tallyA: int32 = 1, tallyB: int32 = 2;\nconsole.log(tallyA + tallyB);\n");
	assert named.contains("@exportName names one C symbol, and this let declares 'tallyB' beside another variable"), named;
}

test "JS: an @exportName let is declared and read under one name" {
	const js = compileToJS("@exportName(\"pinTally\") let tally: int32 = 5;\nfunction read(): int32 { return tally; }\nconsole.log(read());\n");
	assert js.ok, js.ok ? "" : js.error;
	assert js.value.contains("let pinTally = 5"), js.value;
	assert js.value.contains("return pinTally;"), js.value;
}

test "JS: a bare @exportName on a declaration list names every variable" {
	const js = compileToJS("@exportName let tallyA: int32 = 1, tallyB: int32 = 2;\nfunction readA(): int32 { return tallyA; }\nfunction readB(): int32 { return tallyB; }\nconsole.log(readA());\nconsole.log(readB());\n");
	assert js.ok, js.ok ? "" : js.error;
	assert js.value.contains("let tallyA = 1"), js.value;
	assert js.value.contains("let tallyB = 2"), js.value;
}

test "C: an @exportName const of static data is a C const definition with a braced initializer under its name" {
	const c = compileToC("struct Cp { cap: int64; data: uint8[2]; }\n@exportName(\"pinTable\") export const table: Cp[2] = [{ cap: 1, data: [65, 0] }, { cap: 2, data: [66, 0] }];\n@exportName(\"pinLimit\") const LIMIT: int32 = 3;\nconsole.log(table[1].cap + LIMIT);\n");
	assert c.ok, c.ok ? "" : c.error;
	const lines = c.value.split("\n");
	assert lines.some((line: string): boolean => line.contains("const ") && line.contains(" pinTable[2] = { {") && !line.contains("{ { {") && line.endsWith("};")), c.value;
	assert c.value.contains("(*(const msSizedArray_"), c.value;
	assert lines.some((line: string): boolean => line.contains("const int32_t pinLimit = ")), c.value;
	assert !lines.some((line: string): boolean => line.contains("pinTable") && line.contains("static")), c.value;
}

test "C: an exported const holds function pointers and null as static data" {
	const c = compileToC("type Fn = CFunction<(p: Ptr<void>) => void>;\nfunction dtor(p: Ptr<void>): void {}\nstruct Info { flags: int32; trace: Fn | null; destroy: Fn | null; }\n@exportName(\"pinInfo\") export const info: Info = { flags: 4, trace: null, destroy: dtor };\nconsole.log(info.flags);\n");
	assert c.ok, c.ok ? "" : c.error;
	const line = c.value.split("\n").find((l: string): boolean => l.contains("const ") && l.contains(" pinInfo = {")) ?? "";
	assert line.contains(".flags = 4") && line.contains(".trace = NULL") && line.contains(".destroy = dtor"), c.value;
}

test "C: an exported const holds a C string literal in a cstring field" {
	const c = compileToC("struct Tag { name: cstring; flags: int32; }\n@exportName(\"pinTag\") export const tag: Tag = { name: \"Error\", flags: 2 };\nconsole.log(tag.flags);\n");
	assert c.ok, c.ok ? "" : c.error;
	const line = c.value.split("\n").find((l: string): boolean => l.contains("const ") && l.contains(" pinTag = {")) ?? "";
	assert line.contains(".name = \"Error\"") && line.contains(".flags = 2"), c.value;
}

test "C: an exported const names a header constant, and an or of them, in its initializer" {
	const c = compileToC("extern const FLAG_A: int64;\nextern const FLAG_B: int64;\nstruct F { flags: int64; n: int32; }\n@exportName(\"pinFlags\") export const f: F = { flags: FLAG_A | FLAG_B, n: 3 };\nconsole.log(f.n);\n");
	assert c.ok, c.ok ? "" : c.error;
	const line = c.value.split("\n").find((l: string): boolean => l.contains("const ") && l.contains(" pinFlags = {")) ?? "";
	assert line.contains(".flags = (FLAG_A | FLAG_B)") && line.contains(".n = 3"), c.value;
}

test "C: a reader in another module declares an exported const extern const" {
	const c = emitProject("struct Cp { cap: int64; }\n@exportName(\"pinOne\") export const one: Cp = { cap: 7 };\nexport let tally: int32 = 0;\nexport let mark: int32 = 0;\nexport function bump(): void { tally += 1; }\n", "console.log(one.cap);\n", "one");
	assert c.contains("extern const"), c;
	const arr = emitProject("struct Cp { cap: int64; }\n@exportName(\"pinRows\") export const rows: Cp[2] = [{ cap: 7 }, { cap: 8 }];\nexport let tally: int32 = 0;\nexport let mark: int32 = 0;\nexport function bump(): void { tally += 1; }\n", "console.log(rows[1].cap);\n", "rows");
	assert arr.split("\n").some((line: string): boolean => line.startsWith("extern const ") && line.contains(" pinRows[2];")), arr;
	assert arr.contains("(*(const msSizedArray_"), arr;
}

test "C: @exportName on a const whose value is computed is refused at its declaration" {
	const computed = refusal("function twice(n: int32): int32 { return n * 2; }\n@exportName(\"pinTwice\") const doubled: int32 = twice(21);\nconsole.log(doubled);\n");
	assert computed.contains("@exportName on the const 'doubled' needs data a C definition can hold"), computed;
}
