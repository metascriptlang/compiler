import { compileToC, compileToJSWithStd, compileProjectToC, MapEntry, builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile, readDir } from "std/fs";

function emitted(source: string): string {
	const c = compileToC(source);
	return c.ok ? c.value : "error: " + c.error;
}

test "C: @codegenDecl writes a function's prototype and definition from its pattern" {
	const c = emitted(`@codegenDecl("__attribute__((cold)) $# $#$#")
		function rare(a: int32): int32 { return a * 3; }
		console.log(rare(2));`);
	const lines = c.split("\n").filter((line: string): boolean => line.includes(" rare"));
	assert lines.some((line: string): boolean => line.startsWith("__attribute__((cold)) int32_t rare") && line.endsWith(";")), c;
	assert lines.some((line: string): boolean => line.startsWith("__attribute__((cold)) int32_t rare") && line.endsWith(") {")), c;
	assert !c.contains("MS_LIB_PRIVATE int32_t rare"), c;
}

test "C: @codegenDecl places numbered parts and keeps a literal dollar" {
	const c = emitted(`@codegenDecl("$1 /* $$ */ $2$3")
		function plain(): int32 { return 7; }
		console.log(plain());`);
	assert c.split("\n").some((line: string): boolean => line.startsWith("int32_t /* $ */ plain") && line.endsWith("(void) {")), c;
}

test "C: @codegenDecl reaches each instance of a generic function" {
	const c = emitted(`@codegenDecl("__attribute__((cold)) $# $#$#")
		function same<T>(a: T): T { return a; }
		console.log(same<int32>(2));`);
	const at = c.indexOf("__attribute__((cold)) int32_t same");
	assert at >= 0 && c.indexOf("__attribute__((cold)) int32_t same", at + 1) > at, c;
}

test "C: another module's prototype of a @codegenDecl function carries the pattern" {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: "@codegenDecl(\"__attribute__((cold)) $# $#$#\")\nexport function rare(a: int32): int32 { return a + 1; }\n" },
		{ entryPath: "test/main.ms", entrySource: "import { rare } from \"./lib\";\nconsole.log(rare(1));\n" },
	];
	const c = compileProjectToC(entries, "test/main.ms");
	assert c.split("__attribute__((cold)) int32_t rare").length - 1 >= 3, c;
}

test "C: @codegenDecl writes the prototype of a bodyless extern function, bound with from or not" {
	const c = emitted(`@codegenDecl("__attribute__((import_module(\\"env\\"))) $# $#$#")
		extern function pinHostAdd(a: int32, b: int32): int32;
		@codegenDecl("__attribute__((import_name(\\"mul\\"))) $# $#$#")
		extern function pinHostMul(a: int32): int32 from "pin_host_mul";
		console.log(pinHostAdd(1, 2) + pinHostMul(3));`);
	assert c.split("\n").some((line: string): boolean => line.startsWith("__attribute__((import_module(\"env\"))) int32_t pinHostAdd(") && line.endsWith(";")), c;
	assert c.split("\n").some((line: string): boolean => line.startsWith("__attribute__((import_name(\"mul\"))) int32_t pin_host_mul(") && line.endsWith(";")), c;
}

test "C: @codegenDecl writes a module let's definition and another module's extern from its pattern" {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: "@codegenDecl(\"volatile $# $#\")\nexport let ticks: int32 = 0;\n@codegenDecl(\"volatile $# $#\")\nexport let seen: int32;\nexport function bump(): void { ticks += 1; seen = ticks; }\n" },
		{ entryPath: "test/main.ms", entrySource: "import { ticks, seen, bump } from \"./lib\";\nbump();\nconsole.log(ticks + seen);\n" },
	];
	const c = compileProjectToC(entries, "test/main.ms");
	assert c.contains("volatile int32_t ticks"), c;
	assert c.contains(" = (int32_t)0;"), c;
	assert c.contains("extern volatile int32_t ticks"), c;
	assert c.contains("extern volatile int32_t seen"), c;
}

test "C: @codegenDecl is refused where it writes no declaration or names a part it lacks" {
	assert emitted("@codegenDecl(\"$# $#$# $#\") function f(): void {}\nf();\n").contains("names part 4, and the declaration has parts 1 to 3");
	assert emitted("@codegenDecl(\"$# $#$#\") let x: int32 = 1;\nconsole.log(x);\n").contains("names part 3, and the declaration has parts 1 to 2");
	assert emitted("@codegenDecl(\"$x $#\") let x: int32 = 1;\nconsole.log(x);\n").contains("'$x' is no placeholder");
	assert emitted("@codegenDecl(\"$# $#\") const k: int32 = 1;\nconsole.log(k);\n").contains("@codegenDecl applies to a module-level function or let");
	assert emitted("@codegenDecl(\"$# $#\") extern let errno: int32;\nconsole.log(errno);\n").contains("an extern declaration is declared by its header");
	assert emitted("@codegenDecl function f(): void {}\nf();\n").contains("@codegenDecl takes one string literal");
	assert emitted("@codegenDecl(\"$# $#\") class Box { v: int32 = 1; }\nconsole.log(new Box().v);\n").contains("@codegenDecl applies to a module-level function or let");
	const method = emitted("class Box {\n\tv: int32 = 1;\n\t@codegenDecl(\"$# $#$#\") twice(): int32 { return this.v * 2; }\n}\nconsole.log(new Box().twice());\n");
	assert method.contains("@codegenDecl applies to a module-level function or let"), method;
	const local = emitted("function f(): int32 {\n\t@codegenDecl(\"$# $#\") let inner: int32 = 1;\n\treturn inner;\n}\nconsole.log(f());\n");
	assert local.contains("@codegenDecl applies to a module-level function or let"), local;
}

test "JS: @codegenDecl writes a function's declaration with part 1 empty, part 2 its name and part 3 its parameters" {
	const js = compileToJSWithStd("@codegenDecl(\"$#function /* kept */ $#($#)\")\nfunction rare(a: int32, b: int32): int32 { return a * b; }\nconsole.log(rare(2, 3));\n");
	assert js.ok, js.ok ? "" : js.error;
	const lines = js.value.split("\n");
	assert lines.some((line: string): boolean => line.trimStart().startsWith("function /* kept */ rare") && line.includes("(a, b) {")), js.value;
}

test "JS: @codegenDecl writes a module let's declaration with part 2 its name" {
	const js = compileToJSWithStd("@codegenDecl(\"var $2 /* kept */\")\nlet ticks: int32 = 4;\nfunction bump(): int32 { ticks += 1; return ticks; }\nconsole.log(bump());\n");
	assert js.ok, js.ok ? "" : js.error;
	assert js.value.split("\n").some((line: string): boolean => line.trimStart().startsWith("var ticks") && line.includes(" /* kept */")), js.value;
}

test "C: the runtime's division-by-zero raise is MetaScript and keeps its noreturn declaration" {
	const own = builtModuleC("codegenDecl", "divide", "function d(a: int32, b: int32): int32 { return a / b; }\nconsole.log(d(7, 1));\n", []);
	assert !own.startsWith("error:"), own;
	const at = `${cwd()}/out/codegenDecl/divide/out`;
	let unit = "";
	for (const mode of readDir(at)) {
		const text = readFile(`${at}/${mode}/SstdZcoreZsystemZexceptionsOcms.c`);
		if (text.ok) unit = text.value;
	}
	assert unit.contains("_Noreturn void msRaiseDivByZero(void) {"), unit;
	assert !unit.contains("MS_LIB_PRIVATE void msRaiseDivByZero"), unit;
}

test "C: the runtime's value and union raise routines are MetaScript and keep their noreturn declarations" {
	const own = builtModuleC("codegenDecl", "raisefamily", "type Mode = \"a\" | \"b\";\nfunction pick(s: string): Mode { return s as Mode; }\nconsole.log(pick(\"a\"));\n", []);
	assert !own.startsWith("error:"), own;
	const at = `${cwd()}/out/codegenDecl/raisefamily/out`;
	let unit = "";
	for (const mode of readDir(at)) {
		const text = readFile(`${at}/${mode}/SstdZcoreZsystemZraiseOcms.c`);
		if (text.ok) unit = text.value;
	}
	const names = ["msRaiseRangeErrorF", "msRaiseRangeErrorFToU64", "msRaiseRangeErrorU64", "msRaiseIndexNotInteger", "msRaiseSliceError", "msRaiseVariantError", "msRaiseStrLitError", "msRaiseNumLitError", "msRaiseUnreachable", "msMapFatal", "msRaiseObjectConversionError", "msRaiseFieldError"];
	for (const name of names) assert unit.contains(`_Noreturn void ${name}(`), name + "\n" + unit;
	assert unit.contains("msString msStrLitConv("), unit;
	assert !unit.contains("MS_LIB_PRIVATE void msRaiseSliceError"), unit;
}

test "C: the runtime's fatal stops and error-state routines are MetaScript and keep their declarations" {
	const own = builtModuleC("codegenDecl", "raisestops", "function pick(a: int32, b: int32): int32 { return a + b; }\nconsole.log(pick(1, 2));\n", []);
	assert !own.startsWith("error:"), own;
	const at = `${cwd()}/out/codegenDecl/raisestops/out`;
	let raise = "";
	let exceptions = "";
	for (const mode of readDir(at)) {
		const a = readFile(`${at}/${mode}/SstdZcoreZsystemZraiseOcms.c`);
		if (a.ok) raise = a.value;
		const b = readFile(`${at}/${mode}/SstdZcoreZsystemZexceptionsOcms.c`);
		if (b.ok) exceptions = b.value;
	}
	const names = ["msRaiseOutOfMemory", "msRaiseOverflow", "msRaiseIndexError", "msRaiseRangeError", "msRaiseDestroyKeptSelf", "msRaiseUnownedDead", "msRaiseUnownedOverflow", "msRaiseCellTooLarge", "msRaiseAlignTooLarge", "msRaiseAlignUnrecorded", "msRaiseOwnedCycle"];
	for (const name of names) assert raise.contains(`_Noreturn void ${name}(`), name + "\n" + raise;
	assert exceptions.contains("__attribute__((cold, noinline)) void msSetCurrentException("), exceptions;
	assert exceptions.contains("const msTypeInfo msErrorTypeInfo = {"), exceptions;
	assert exceptions.contains("msError* msMakeError(msString message"), exceptions;
	for (const name of ["msReportUnhandledError", "msTestErrorFlag", "msRaiseAwaitedError"]) assert exceptions.contains(`void ${name}(`), name + "\n" + exceptions;
}
