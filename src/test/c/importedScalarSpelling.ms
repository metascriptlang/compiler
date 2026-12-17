// A scalar imported under its C name (`extern type CSize: uint64 from "size_t"`) is spelled as that
// name in C, so a pointer to it matches the C prototype (`size_t *`, `char **`) that a strict
// C compiler checks. The base keeps its checker meaning: the imported name and the base interchange.

import { builtinIncludeDir, resolveRuntimeDir } from "../../utils/path";
import { compileToC, compileProjectToC, compileProjectToCWithStd } from "../helpers";

const prelude = "extern type CChar: uint8 from \"char\";\nextern type CSize: uint64 from \"size_t\";\nextern struct Node;\n";

function declaredType(c: string, name: string): string {
	const at = c.indexOf(" " + name + ";");
	if (at < 0) return "missing " + name;
	return c.substring(c.lastIndexOf("\n", at) + 1, at).trim();
}

test "importedScalarSpelling: a variable of an imported scalar is spelled by its C name" {
	const result = compileToC(prelude + "let cap: CSize = 0;\nlet line: Ptr<CChar> = null as Ptr<CChar>;\nconsole.log(cap);");
	assert result.ok;
	assert result.value.contains("size_t cap__");
	assert result.value.contains("char* line__");
	assert !result.value.contains("uint64_t cap__");
	assert !result.value.contains("typedef struct CSize");
	assert !result.value.contains("typedef struct CChar");
}

test "importedScalarSpelling: a pointer to an imported scalar and one to its base are different C types" {
	const result = compileToC(prelude + "let a: Ptr<CSize> = null as Ptr<CSize>;\nlet b: Ptr<uint64> = null as Ptr<uint64>;\nlet c: uint64 = 1;\nconsole.log(c);");
	assert result.ok;
	assert result.value.contains("size_t* a__");
	assert result.value.contains("uint64_t* b__");
	assert result.value.contains("uint64_t c__");
}

test "importedScalarSpelling: a sized array of an imported scalar and one of its base are different C types" {
	for (const lets of ["let a: CSize[4];\nlet b: uint64[4];\n", "let b: uint64[4];\nlet a: CSize[4];\n"]) {
		const result = compileToC(prelude + lets + "a[1] = 3;\nb[2] = 7;\nconsole.log(a[1], b[2]);");
		assert result.ok;
		assert result.value.contains("msSizedArray_size_t_4 a__"), result.value;
		assert result.value.contains("msSizedArray_uint64_t_4 b__"), result.value;
	}
}

test "importedScalarSpelling: a Vec and a tuple of an imported scalar and of its base are different C types" {
	const result = compileToC(prelude + "function f(): void {\n\tconst a: CSize[] = [3 as CSize];\n\tconst b: uint64[] = [4];\n"
		+ "\tconst t: [CSize, int32] = [5 as CSize, 6];\n\tconst u: [uint64, int32] = [7, 8];\n\tconsole.log(a[0], b[0], t[0], u[0]);\n}\nf();");
	assert result.ok;
	assert result.value.contains("size_tArray* a_"), result.value;
	assert result.value.contains("uint64_tArray* b_"), result.value;
	const t = declaredType(result.value, "t_1_");
	const u = declaredType(result.value, "u_1_");
	assert t.startsWith("msTuple_") && u.startsWith("msTuple_") && t != u, `${t} ${u}`;
	assert result.value.contains("size_t _0;"), result.value;
	assert result.value.contains("uint64_t _0;"), result.value;
}

test "importedScalarSpelling: a ref parameter passes the address of the imported name" {
	const result = compileToC(prelude + "extern function getline(ref line: Ptr<CChar>, ref cap: CSize, file: Ptr<Node>): int64;\n"
		+ "let line: Ptr<CChar> = null as Ptr<CChar>;\nlet cap: CSize = 0;\nconst n = getline(line, cap, null as Ptr<Node>);\nconsole.log(n);");
	assert result.ok;
	assert result.value.contains("char* line__");
	assert result.value.contains("size_t cap__");
	assert result.value.contains("getline((&(line__");
}

test "importedScalarSpelling: an extern let of an imported scalar reaches a ref parameter as its address, and as Ptr is refused" {
	const atomic = "extern type AtomicInt32: int32 from \"_Atomic int\";\nextern let ctr: AtomicInt32;\n";
	const byRef = compileToC(atomic + "extern function atomic_fetch_add_explicit(ref p: AtomicInt32, v: int32, order: int32): int32;\n"
		+ "atomic_fetch_add_explicit(ctr, 1, 5);");
	assert byRef.ok;
	assert byRef.value.contains("atomic_fetch_add_explicit((&(ctr)), 1, 5)"), byRef.value;
	const cast = compileToC(atomic + "extern function atomic_fetch_add_explicit(p: Ptr<AtomicInt32>, v: int32, order: int32): int32;\n"
		+ "atomic_fetch_add_explicit(ctr as Ptr<AtomicInt32>, 1, 5);");
	assert !cast.ok;
	assert cast.error.contains("an address does not fit in AtomicInt32"), cast.error;
}

test "importedScalarSpelling: const char and a struct pointer keep their own pointee" {
	const result = compileToC(prelude + "extern function names(ref v: cstring, n: Ptr<CSize> | null): int32;\nextern function nodes(out slot: Ptr<Node>): int32;\n"
		+ "let v: cstring = \"a\";\nlet n: CSize = 0;\nlet slot: Ptr<Node>;\nconsole.log(names(v, n));\nconsole.log(nodes(slot));");
	assert result.ok;
	assert result.value.contains("const char* v__");
	assert result.value.contains("size_t n__");
	assert result.value.contains("Node* slot__");
}

test "importedScalarSpelling: the imported name and its base interchange" {
	const result = compileToC(prelude + "let a: CSize = 3;\nconst b: uint64 = a + 1;\nlet c: CSize = b;\nlet p: Ptr<CChar> = null as Ptr<CChar>;\nconst q: Ptr<uint8> = p;\nconsole.log(c);");
	assert result.ok;
}

function initializerOf(c: string, decl: string): string {
	const at = c.indexOf(decl);
	if (at < 0) return "missing " + decl;
	const eq = c.indexOf(" = ", at);
	return c.substring(eq + 3, c.indexOf(";", eq));
}

test "importedScalarSpelling: a module let of an imported scalar starts at its bare literal, which a qualified C name accepts statically" {
	const atomics = "extern type AtomicU8: uint8 from \"_Atomic unsigned char\";\nextern type AtomicI32: int32 from \"_Atomic int\";\n";
	const result = compileToC(prelude + atomics + "let flag: AtomicU8 = 0;\nlet n: AtomicI32 = -4;\nconst k: AtomicI32 = 3;\nlet cap: CSize = 42;\nlet plain: uint8 = 5;\nconsole.log(flag, n, k, cap, plain);");
	assert result.ok, result.error;
	assert initializerOf(result.value, "_Atomic unsigned char flag__") == "0", result.value;
	assert initializerOf(result.value, "_Atomic int n__") == "-4", result.value;
	assert initializerOf(result.value, "_Atomic int k__") == "3", result.value;
	assert initializerOf(result.value, "size_t cap__") == "42ULL", result.value;
	assert initializerOf(result.value, "uint8_t plain__") == "(uint8_t)5", result.value;
}

const atomicBool = "@include(\"stdatomic.h\");\nextern type AtomicBool: boolean from \"_Atomic bool\";\n"
	+ "extern function atomic_load_bool(ref location: AtomicBool, order: int32): boolean from \"atomic_load_explicit\";\n";

test "importedScalarSpelling: an imported boolean is spelled by its C name as a field, a local and a ref pointee" {
	const result = compileToC(atomicBool + "class Flag {\n\tdone: AtomicBool = false;\n}\n"
		+ "function raised(): boolean {\n\tlet local: AtomicBool = true;\n\treturn atomic_load_bool(local, 2);\n}\n"
		+ "const flag = new Flag();\nconst plain: boolean = atomic_load_bool(flag.done, 2);\nconsole.log(plain, raised());");
	assert result.ok, result.error;
	assert result.value.contains("_Atomic bool done;"), result.value;
	assert result.value.contains("_Atomic bool local"), result.value;
	assert result.value.contains("atomic_load_explicit((&((*flag__"), result.value;
	assert result.value.contains("MS_BOOL plain__"), result.value;
	assert !result.value.contains("typedef struct AtomicBool"), result.value;
}

test "importedScalarSpelling: an extern type leaves the shared type it is declared over unwritten" {
	for (const decl of ["type B: boolean", "type V: void", "type P: Ptr<uint8>", "type L: \"lit\"", "enum E: int32", "struct T: int32", "interface I: int32"]) {
		const c = compileProjectToC([{ entryPath: "/proj/main.ms", entrySource: "extern " + decl + " from \"c_t\";\nconsole.log(1);\n" }], "/proj/main.ms");
		assert !c.startsWith("ERROR") && !c.contains("internal:"), decl + ": " + c;
	}
}

test "importedScalarSpelling: an extern type over a declared struct leaves the struct its own name" {
	const c = compileProjectToC([{ entryPath: "/proj/main.ms", entrySource: "interface S { a: int32; }\nextern type X: S from \"c_t\";\nfunction made(): S { return { a: 1 }; }\nconsole.log(made().a);\n" }], "/proj/main.ms");
	assert !c.startsWith("ERROR"), c;
	assert !c.contains("struct c_t {"), c;
	assert c.contains("S__"), c;
}

test "importedScalarSpelling: a char ** parameter takes null or the address of a pointer variable" {
	const result = compileToC(prelude + "extern function strtol(s: cstring, end: Ptr<Ptr<CChar>> | null, base: int32): int64;\n"
		+ "let end: Ptr<CChar> = null as Ptr<CChar>;\nconsole.log(strtol(\"42x\", null, 10));\nconsole.log(strtol(\"42x\", end, 10));");
	assert result.ok;
	assert result.value.contains("char* end__");
	assert result.value.contains("strtol(") && result.value.contains("(&(end__");
}

test "importedScalarSpelling: the address of a pointer local does not outlive its frame" {
	const result = compileToC(prelude + "function leak(): Ptr<Ptr<CChar>> {\n\tlet p: Ptr<CChar> = null as Ptr<CChar>;\n\treturn p as Ptr<Ptr<CChar>>;\n}\nconsole.log(leak() == null);");
	assert !result.ok;
	assert result.error.contains("escapes its stack frame");
}

test "importedScalarSpelling: the emitted C never includes a parse-only stub header or typedefs a standard scalar" {
	const header = "#include <stddef.h>\n#include <stdint.h>\nsize_t sz(size_t *n);\nint64_t wide(void);\n";
	const c = compileProjectToCWithStd([
		{ entryPath: "/proj/main.ms", entrySource: "import { sz, wide } from \"./a.h\";\nlet n: uint64 = 0;\nconsole.log(wide());\n" },
		{ entryPath: "/proj/a.h", entrySource: header },
	], "/proj/main.ms");
	assert !c.startsWith("ERROR"), c;
	assert !c.contains("cparse/include");
	for (const name of ["int64_t", "uint64_t", "intmax_t", "uintptr_t", "size_t"]) {
		assert !c.contains("typedef " + name), name;
		assert !c.contains(" " + name + ";\ntypedef"), name;
	}
}

test "importedScalarSpelling: an @include of a standard header reaches the C by the author's name" {
	const c = compileProjectToCWithStd([
		{ entryPath: "/proj/main.ms", entrySource: "import { sz } from \"./a.h\";\n@include(\"stdint.h\");\nconsole.log(sz(null));\n" },
		{ entryPath: "/proj/a.h", entrySource: "#include <stdint.h>\nint64_t sz(int64_t *n);\n" },
	], "/proj/main.ms");
	assert !c.startsWith("ERROR"), c;
	assert !c.contains("cparse/include");
	assert c.contains("#include \"stdint.h\"") || c.contains("#include <stdint.h>");
}

test "importedScalarSpelling: a tag a header names only in a parameter list is declared before the header is included" {
	const c = compileProjectToCWithStd([
		{ entryPath: "/proj/main.ms", entrySource: "import { readRes, readCell, Res, Cell } from \"./b.h\";\nfunction f(r: Ptr<Res>, c: Ptr<Cell>): int32 {\n\treturn readRes(r) + readCell(c);\n}\nconsole.log(f(null as unknown as Ptr<Res>, null as unknown as Ptr<Cell>));\n" },
		{ entryPath: "/proj/b.h", entrySource: "int readRes(struct Res* r);\nint readCell(union Cell* c);\n" },
	], "/proj/main.ms");
	assert !c.startsWith("ERROR"), c;
	const include = c.indexOf("#include \"/proj/b.h\"");
	assert include >= 0, c;
	assert c.indexOf("\nstruct Res;\n") >= 0 && c.indexOf("\nstruct Res;\n") < include, c;
	assert c.indexOf("\nunion Cell;\n") >= 0 && c.indexOf("\nunion Cell;\n") < include, c;
}

test "importedScalarSpelling: std/crypto encoding emits no parse-only stub include" {
	const c = compileProjectToCWithStd([
		{ entryPath: "/proj/main.ms", entrySource: "import { encodeHex } from \"std/crypto/encoding\";\nconst d: uint8[] = [1, 2];\nconsole.log(d.encodeHex());\n" },
	], "/proj/main.ms");
	assert !c.startsWith("ERROR"), c;
	assert !c.contains("cparse/include");
}

test "importedScalarSpelling: an @include that names a parse-only stub header never reaches the emitted C" {
	const c = compileProjectToCWithStd([
		{ entryPath: "/proj/main.ms", entrySource: "@include(\"" + builtinIncludeDir(resolveRuntimeDir()) + "/stdint.h\");\nconsole.log(1);\n" },
	], "/proj/main.ms");
	assert !c.startsWith("ERROR"), c;
	assert !c.contains("cparse/include");
}
