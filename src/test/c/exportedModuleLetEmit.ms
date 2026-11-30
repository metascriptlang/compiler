// E2E C: `@exportName` on a module let names its C storage. The defining module emits the global under that
// name with external linkage, a reader in another module declares the same name extern, and a @threadLocal one
// keeps the thread storage class on both. The JS twin sits beside it. The running consumers are corpus
// exportedModuleLet (a C file reads and writes both lets) and lang/exportSymbols.

import { compileToC, compileToJS, compileProjectToC, MapEntry } from "../helpers";

function refusal(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

function emitProject(lib: string): string {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: lib },
		{ entryPath: "test/main.ms", entrySource: "import { tally, mark, bump } from \"./lib\";\nbump();\nconst n: int32 = tally + mark;\n" },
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

test "C: @exportName refuses a const, an extern variable, a local and an initialized @threadLocal" {
	const fixed = refusal("@exportName(\"pinLimit\") const LIMIT: int32 = 3;\nconsole.log(LIMIT);\n");
	assert fixed.contains("a const has none of its own"), fixed;
	assert fixed.contains("declare 'LIMIT' with let"), fixed;
	const bound = refusal("@exportName(\"pinErr\") extern let cErr: int32 from \"errno\";\nconsole.log(cErr);\n");
	assert bound.contains("an extern variable binds one"), bound;
	const local = refusal("function f(): int32 {\n\t@exportName(\"pinInner\") let inner: int32 = 2;\n\tinner += 1;\n\treturn inner;\n}\nconsole.log(f());\n");
	assert local.contains("@exportName applies to a module-level function, let or struct"), local;
	const localFn = refusal("function f(): int32 {\n\t@exportName(\"pinInnerFn\") function g(): int32 { return 3; }\n\treturn g();\n}\nconsole.log(f());\n");
	assert localFn.contains("@exportName applies to a module-level function, let or struct"), localFn;
	const started = refusal("@threadLocal @exportName(\"pinMark\") let mark: int32 = 3;\nconsole.log(mark);\n");
	assert started.contains("a @threadLocal variable takes no initializer"), started;
	const shape = refusal("@exportName(\"pinShape\") class Shape {}\nconsole.log(new Shape() != null);\n");
	assert shape.contains("@exportName applies to a module-level function, let or struct"), shape;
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
