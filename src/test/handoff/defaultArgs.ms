// Test: extension methods with default parameters fill missing args at call site
// When indexOf(this s: string, sub: string, start: number = 0) is called as s.indexOf("x"),
// the codegen must emit msStringIndexOf(s, "x", 0) — not msStringIndexOf(s, "x").

import { compileToC, compileProjectToC, compileProjectToJS, MapEntry } from "../helpers";
import { hasError, strictErrorCount } from "./helpers";

test "indexOf with missing start arg fills default 0" {
	const src = `
export function find(s: string): number {
	return s.indexOf("*");
}
`;
	const r = compileToC(src);
	assert r.ok;
	// Must have 3 args: msStringIndexOf(s, "*", 0)
	assert r.value.contains(", 0)");
}

test "indexOf with explicit start arg passes through" {
	const src = `
export function find(s: string): number {
	return s.indexOf("*", 5);
}
`;
	const r = compileToC(src);
	assert r.ok;
}

test "a default value is checked where it is declared, seeing only the parameters before it" {
	assert hasError("function bad(a: int32, b: string = a): string { return b; }", "'int32' is not assignable to type 'string'");
	assert hasError("function later(a: string = b, b: string = \"x\"): string { return a; }", "Undefined variable 'b'");
	assert hasError("function self(a: string = a): string { return a; }", "Undefined variable 'a'");
	assert strictErrorCount("function label(name: string, shown: string = name): string { return shown; }") == 0;
}

test "an untyped parameter takes the type of its default" {
	assert hasError("function q(n = 1): string { return `${n}`; }\nq(\"x\");", "got string, expected int32");
	assert hasError("class K { m(s = \"a\"): string { return s; } }\nnew K().m(2);", "got int32, expected string");
	assert hasError("function e(xs = []): int32 { return xs.length; }", "cannot infer the type of parameter 'xs' from its default — annotate the parameter");
	assert strictErrorCount("function plain(v: int32): string { return `<${v}>`; }\nfunction q(g = plain, n = 1, s = \"a\"): string { return g(n) + s; }\nconst r = q();\nconst a = (k = 2): int32 => k + 1;") == 0;
}

test "a default value that reads an earlier parameter takes the argument at the call" {
	const pre = "function label(name: string, shown: string = name): string { return name + shown; }\n"
		+ "function next(): string { return \"n\"; }\n";
	assert strictErrorCount(pre + "const a = label(\"a\"); const b = label(next()); const c = true ? label(next()) : \"\"; const f = (): string => label(next());") == 0;
	const c = compileToC(pre + "export function run(): string { return label(next()); }");
	assert c.ok, c.ok ? "" : c.error;
}

test "an argument a default value reads is bound once only where a statement can hold it" {
	const pre = "function label(name: string, shown: string = name): string { return name + shown; }\n"
		+ "function next(): string { return \"n\"; }\n";
	assert hasError(pre + "class Holder { s: string = label(next()); }", "a field initializer has no statement to bind it in");
	assert strictErrorCount(pre + "const seed = \"s\"; class Holder { s: string = label(seed); }") == 0;
	assert hasError("function bump(ref a: int32, b: int32 = a): int32 { a += b; return a; }\nconst xs: int32[] = [1];\nbump(xs[0]);", "a default value reads the ref parameter 'a', so its argument must be a variable");
}

const DFLT_LIB = "export function f(a: number, b: number = a + 1): number { return a + b; }\nexport function g(): number { return 3; }";
const DFLT_USER = "import { f, g } from \"./lib\";\nexport const u = f(g());\nexport const v = f(g());\nexport function w(): number { return f(g()) + f(g()); }";

function dfltEntries(otherFirst: boolean): MapEntry[] {
	const entries: MapEntry[] = [
		{ entryPath: "/src/lib.ms", entrySource: DFLT_LIB },
		{ entryPath: "/src/user.ms", entrySource: DFLT_USER },
		{ entryPath: "/src/other.ms", entrySource: "import { f, g } from \"./lib\";\nexport const o = f(g()) + f(g());" },
	];
	const imports = otherFirst ? "import { o } from \"./other\";\nimport { u, v, w } from \"./user\";\nconsole.log(o + u + v + w());" : "import { u, v, w } from \"./user\";\nconsole.log(u + v + w());";
	entries.push({ entryPath: "/src/main.ms", entrySource: imports });
	return entries;
}

function dfltNamesOf(code: string, moduleTag: string): string {
	const found: string[] = [];
	let at = code.indexOf("tmp");
	while (at >= 0) {
		let end = at;
		while (end < code.length) {
			const c = code.charCodeAt(end);
			const ident = c == 95 || (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
			if (!ident) break;
			end += 1;
		}
		const name = code.slice(at, end);
		if (name.contains(moduleTag) && !found.includes(name)) found.push(name);
		at = code.indexOf("tmp", end);
	}
	found.sort();
	return found.join(" ");
}

test "a default-argument temp is named by its own module, whatever other module was checked first or before" {
	for (const toJs of [false, true]) {
		const emit = (otherFirst: boolean): string => toJs ? compileProjectToJS(dfltEntries(otherFirst), "/src/main.ms") : compileProjectToC(dfltEntries(otherFirst), "/src/main.ms");
		const alone = dfltNamesOf(emit(false), "userOms");
		assert alone.split(" ").length == 2, `${toJs ? "js" : "c"} module temps: ${alone}`;
		assert dfltNamesOf(emit(true), "userOms") == alone, `${toJs ? "js" : "c"} after another module: ${dfltNamesOf(emit(true), "userOms")} vs ${alone}`;
		assert dfltNamesOf(emit(false), "userOms") == alone, `${toJs ? "js" : "c"} on a second build: ${dfltNamesOf(emit(false), "userOms")} vs ${alone}`;
	}
}

test "an arrow or a function expression is called without its defaulted arguments" {
	assert strictErrorCount("const b = (n: int32 = 7): int32 => n;\nconst f = function (s: string = \"x\"): string { return s; };\nconst t = (x: int32, y: int32 = x * 2): int32 => x + y;\nconst r = b() + t(1);\nconst s = f();") == 0;
}

test "a default of an arrow that reads a local of the enclosing function is refused, though a module binding has its name" {
	assert hasError("const base: int32 = 1;\nfunction make(): int32 {\n\tconst base: int32 = 9;\n\tconst g = (x: int32 = base): int32 => x;\n\treturn g();\n}", "the default of parameter 'x' reads 'base', a local of an enclosing scope");
}

test "a nested function's default that reads a parameter of the enclosing function is refused" {
	assert hasError("function make(seed: int32): int32 {\n\tfunction inner(k: int32 = seed): int32 { return k; }\n\treturn inner();\n}", "the default of parameter 'k' reads 'seed', a local of an enclosing scope");
}

test "a nested function's default that reads a module binding is accepted" {
	assert strictErrorCount("const base: int32 = 1;\nfunction make(): int32 {\n\tfunction inner(k: int32 = base): int32 { return k; }\n\treturn inner();\n}") == 0;
}
