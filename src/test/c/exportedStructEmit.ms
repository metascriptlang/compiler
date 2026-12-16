// E2E C: `@exportName` on a struct gives its C type that name, verbatim: the defining module emits the one
// definition, a module that imports the struct names it by that name, and the field list is the declaration's.
// Refused at the declaration: a generic struct, an extern struct, a class, a local struct, and two
// declarations of one C name. The layout consumer is corpus exportedStruct (a C file reads the same struct).
// An `@exportName` function returning a struct has the by-value prototype its C callers declare; its runtime consumer
// is corpus exportedFunctionReturnsStructByValue.

import { compileToC, compileToJS, compileProjectToC, MapEntry } from "../helpers";
import { DefineTable, createDefineTable, defineSymbol } from "../../compiler/defines";
import { hostTargetInfo } from "../../checker/types";

function refusal(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

function emitProject(lib: string): string {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: lib },
		{ entryPath: "test/main.ms", entrySource: "import { Probe, make } from \"./lib\";\nconst p: Probe = make();\nconsole.log(p.a);\n" },
	];
	return compileProjectToC(entries, "test/main.ms");
}

const LIB = "@exportName(\"pinProbe\") export struct Probe { a: int32; b: int64; }\nexport function make(): Probe { return { a: 1, b: 2 }; }\n";

test "C: an @exportName struct is one C type under its name, whichever module emits it" {
	const c = emitProject(LIB);
	assert c.contains("typedef struct pinProbe pinProbe;"), c;
	assert c.contains("struct pinProbe {\n  int32_t a;\n  int64_t b;\n};"), c;
	assert !c.contains("Probe__"), c;
}

test "C: a bare @exportName struct keeps its declared name" {
	const c = compileToC("@exportName struct Bare { x: int32; }\nconst b: Bare = { x: 4 };\nconsole.log(b.x);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("struct Bare {\n  int32_t x;\n};"), c.value;
	assert !c.value.contains("struct Bare__"), c.value;
}

test "C: @exportName on a struct is refused for a generic, an extern, a class, a local declaration and a field C would rename" {
	const generic = refusal("@exportName(\"pinGen\") struct Gen<T> { a: T; }\nconst g: Gen<int32> = { a: 1 };\nconsole.log(g.a);\n");
	assert generic.contains("@exportName needs one C definition; 'Gen' is generic and has one per instantiation"), generic;
	const bound = refusal("@exportName(\"pinExt\") extern struct Ext { a: int32; }\n");
	assert bound.contains("an extern struct binds one that a header defines"), bound;
	const shape = refusal("@exportName(\"pinCls\") class Cls { a: int32 = 1; }\nconsole.log(new Cls().a);\n");
	assert shape.contains("@exportName applies to a module-level function, let, const or struct"), shape;
	const keyword = refusal("@exportName(\"pinKw\") struct Kw { register: int32; }\nconst k: Kw = { register: 1 };\nconsole.log(k.register);\n");
	assert keyword.contains("its field 'register' would be renamed in C"), keyword;
	const local = refusal("function f(): int32 {\n\t@exportName(\"pinLoc\") struct L { a: int32; }\n\tconst l: L = { a: 1 };\n\treturn l.a;\n}\nconsole.log(f());\n");
	assert local.contains("@exportName applies to a module-level function, let, const or struct"), local;
}

test "C: two declarations of one exported C name are refused, a struct against a struct and against a function" {
	const twin = refusal("@exportName(\"pinSame\") struct A { a: int32; }\n@exportName(\"pinSame\") struct B { b: int64; }\nconst x: A = { a: 1 };\nconst y: B = { b: 2 };\nconsole.log(x.a + y.b);\n");
	assert twin.contains("names a C symbol that another declaration also names"), twin;
	const fn = refusal("@exportName(\"pinSame\") struct A { a: int32; }\n@exportName(\"pinSame\") function f(): int32 { return 2; }\nconst x: A = { a: 1 };\nconsole.log(x.a + f());\n");
	assert fn.contains("names a C symbol that another declaration also names"), fn;
}

test "JS: an @exportName struct is an ordinary struct" {
	const js = compileToJS("@exportName(\"pinProbe\") struct Probe { a: int32; b: int64; }\nconst p: Probe = { a: 1, b: 2 };\nconsole.log(p.a);\n");
	assert js.ok, js.ok ? "" : js.error;
}

test "C: an exported struct's lifted hooks are named from its module identity, not its C name" {
	const c = compileToC("@exportName(\"pinSelector\") struct S { a: int32; label: string; }\n@exportName(\"pinSelectorDestroy\") function drop(s: S): void {}\nlet s: S = { a: 1, label: \"x\" };\ndrop(s);\nconsole.log(s.a);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("struct pinSelector {"), c.value;
	assert !c.value.contains("pinSelectorCopy") && !c.value.contains("pinSelectorSink") && !c.value.contains("pinSelectorWasMoved"), c.value;
	let defs = 0;
	for (const line of c.value.split("\n")) if (line.contains("pinSelectorDestroy(") && !line.startsWith(" ") && line.endsWith("{")) defs += 1;
	assert defs == 1, c.value;
}

const PAIR = "@exportName(\"pinPair\") export struct Pair { kind: int32; big: int64; }\n@exportName(\"pinMakePair\") export function makePair(kind: int32): Pair { return { kind: kind, big: 9 }; }\n";

test "C: an @exportName function returns its struct by value, the prototype its C callers declare" {
	const c = compileToC(PAIR + "@exportName(\"pinMakeTiny\") function makeTiny(k: int32): Tiny { return { kind: k }; }\nstruct Tiny { kind: int32; }\nconsole.log(makePair(4).kind + makeTiny(5).kind);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("pinPair pinMakePair(int32_t kind_p0)"), c.value;
	assert c.value.contains("pinMakeTiny(int32_t k_p0)"), c.value;
	assert !c.value.contains("pinMakePair(pinPair* __result") && !c.value.contains("* __result, int32_t k_p0"), c.value;
}

test "C: a struct return keeps the result slot on a function without @exportName and on an exported array" {
	const c = compileToC(PAIR + "function inner(kind: int32): Pair { return { kind: kind, big: 1 }; }\n@exportName(\"pinQuad\") function quad(): int32[4] { return [1, 2, 3, 4]; }\nconsole.log(inner(2).kind + makePair(3).kind + quad()[1]);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("(pinPair* __result, int32_t kind_p0)"), c.value;
	assert c.value.contains("void pinQuad("), c.value;
}

test "C: an @exportName function returning a struct does not convert to a function value" {
	const rows = [
		`function apply(f: (k: int32) => Pair): int64 { return f(1).big; }\nconsole.log(apply(makePair));\n`,
		`const h = makePair;\nconsole.log(h(1).big);\n`,
		`function pick(f: ((k: int32) => Pair) | null): int64 { return f !== null ? f(2).big : 0; }\nconsole.log(pick(makePair));\n`,
		`const fs: ((k: int32) => Pair)[] = [makePair];\nconsole.log(fs[0](3).big);\n`,
		`extern function corpusTake(f: CFunction<(k: int32) => Pair>): void;\ncorpusTake(makePair);\n`,
	];
	for (const row of rows) assert refusal(PAIR + row).contains("an @exportName or extern function returns 'Pair' by value, as C declares it"), row + refusal(PAIR + row);
	assert refusal(PAIR + `function apply(f: (k: int32) => Pair): int64 { return f(1).big; }\nconsole.log(apply((k: int32): Pair => makePair(k)));\n`) == "";
	assert refusal(`@exportName(\"pinTwice\") function twice(n: int32): int32 { return n * 2; }\nfunction apply(f: (n: int32) => int32): int32 { return f(3); }\nconsole.log(apply(twice));\n`) == "";
}

function forC(): DefineTable {
	const defines = createDefineTable();
	defineSymbol(defines, "backend", "c");
	return defines;
}

test "C: an extern function returning a struct is called by value and does not convert to a function value" {
	const bound = PAIR + "extern function pinMakePair(kind: int32): Pair;\n";
	const c = compileToC(bound + "function inFunction(): int32 { const p = pinMakePair(4); return p.kind; }\nconst top = pinMakePair(5);\nconsole.log(inFunction() + top.kind);\n", hostTargetInfo(), false, false, false, forC());
	assert c.ok, c.ok ? "" : c.error;
	assert !c.value.contains("pinMakePair(&"), c.value;
	const value = compileToC(bound + "function apply(f: (k: int32) => Pair): int64 { return f(1).big; }\nconsole.log(apply(pinMakePair));\n", hostTargetInfo(), false, false, false, forC());
	assert !value.ok && value.error.contains("an @exportName or extern function returns 'Pair' by value, as C declares it");
}

test "JS: an extern function returning a struct stays a function value" {
	const js = compileToJS("struct Pair { kind: int32; big: int64; }\nextern function hostPair(kind: int32): Pair;\nfunction apply(f: (k: int32) => Pair): int32 { return f(1).kind; }\nconsole.log(apply(hostPair));\n");
	assert js.ok, js.ok ? "" : js.error;
}
