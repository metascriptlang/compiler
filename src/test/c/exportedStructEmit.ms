// E2E C: `@exportName` on a struct gives its C type that name, verbatim: the defining module emits the one
// definition, a module that imports the struct names it by that name, and the field list is the declaration's.
// Refused at the declaration: a generic struct, an extern struct, a class, a local struct, and two
// declarations of one C name. The layout consumer is corpus exportedStruct (a C file reads the same struct).

import { compileToC, compileToJS, compileProjectToC, MapEntry } from "../helpers";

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
