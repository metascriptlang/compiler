// Conditional compilation — `when (flag) { … } else when (…) { … } else { … }`.
//
// Mechanism follows Nim (`semWhen`, semexprs.nim:2656) and Haxe (`#if`): the taken
// branch's statements are SPLICED into the enclosing statement list (no new scope,
// Nim's nkStmtList), and the untaken branches are dropped without ever being
// type-checked. MetaScript cuts at PARSE — Haxe's placement rather than Nim's sem —
// because collectTopLevel would otherwise register declarations from a dead branch.
//
// Flags come from the define table (src/compiler/defines.ms, a port of Nim's
// condsyms.nim); the parser reads it through a side channel. A name the module
// declares is read only as an @intDefine const declared above the `when`
// (test/lang/intDefine.ms); any other declared name is refused at collect.

import { compileToC, compileToCWithStd, compileToJSWithStd, refusedOnEveryBackend } from "../helpers";
import { parseSource } from "../../parser/statements/validation";
import "../../parser/statements/core";
import { setParserDefines, resetParserDefines } from "../../parser/context";
import { DefineTable, createDefineTable, defineSymbol, applyDefineSwitch } from "../../compiler/defines";
import { Node, NodeKind, NodeFlag, ProgramData, FunctionDeclData, BlockStmtData, IfStmtData } from "../../ast/node";

function withFlags(pairs: string[]): DefineTable {
	const t = createDefineTable();
	for (const p of pairs) { applyDefineSwitch(t, "-d:" + p); }
	return t;
}

function topLevel(source: string, flags: string[]): Node[] {
	setParserDefines(withFlags(flags));
	const parsed = parseSource(source);
	resetParserDefines();
	if (!parsed.ok) return [];
	return (parsed.value.data as ProgramData).programStmts;
}

test "when: taken branch splices its statements into the parent list" {
	const stmts = topLevel("when (js) { const a = 1; const b = 2; }", ["js"]);
	assert stmts.length == 2;
	assert stmts[0].kind == NodeKind.VariableDecl;
	assert stmts[1].kind == NodeKind.VariableDecl;
}

test "when: untaken branch is dropped entirely" {
	const stmts = topLevel("when (js) { const a = 1; }", ["c"]);
	assert stmts.length == 0;
}

test "when: unknown flag is false, not an error" {
	const stmts = topLevel("when (nosuchflag) { const a = 1; }", ["c"]);
	assert stmts.length == 0;
}

test "when: else branch runs when the condition is false" {
	const stmts = topLevel("when (js) { const a = 1; } else { const b = 2; const c = 3; }", ["c"]);
	assert stmts.length == 2;
}

test "when: else-when chain picks the first true branch" {
	const src = "when (js) { const a = 1; } else when (c) { const b = 2; const bb = 3; } else { const z = 9; }";
	const stmts = topLevel(src, ["c"]);
	assert stmts.length == 2;
}

test "when: chain with no match yields nothing" {
	const src = "when (js) { const a = 1; } else when (erlang) { const b = 2; }";
	const stmts = topLevel(src, ["c"]);
	assert stmts.length == 0;
}

test "when: negation" {
	const stmts = topLevel("when (!js) { const a = 1; }", ["c"]);
	assert stmts.length == 1;
}

test "when: conjunction and disjunction" {
	assert topLevel("when (c && !debug) { const a = 1; }", ["c"]).length == 1;
	assert topLevel("when (c && debug) { const a = 1; }", ["c"]).length == 0;
	assert topLevel("when (js || c) { const a = 1; }", ["c"]).length == 1;
}

test "when: value flag compares numerically" {
	assert topLevel("when (tier > 2) { const a = 1; }", ["tier=3"]).length == 1;
	assert topLevel("when (tier > 5) { const a = 1; }", ["tier=3"]).length == 0;
	assert topLevel("when (tier == 3) { const a = 1; }", ["tier=3"]).length == 1;
}

function refusal(source: string, flags: string[]): string {
	setParserDefines(withFlags(flags));
	const parsed = parseSource(source);
	resetParserDefines();
	return parsed.ok ? "" : parsed.error;
}

test "when: a negative define compares as the negative number" {
	assert topLevel("when (level < 0) { const a = 1; }", ["level=-5"]).length == 1;
	assert topLevel("when (level == 5) { const a = 1; }", ["level=-5"]).length == 0;
	assert topLevel("when (level == -5) { const a = 1; }", ["level=-5"]).length == 1;
	assert topLevel("when (level > -6) { const a = 1; }", ["level=-5"]).length == 1;
}

test "when: a define past int32 compares as the number written" {
	assert topLevel("when (big > 2147483647) { const a = 1; }", ["big=4294967296"]).length == 1;
	assert topLevel("when (big < 3) { const a = 1; }", ["big=4294967296"]).length == 0;
	assert topLevel("when (big == 9223372036854775807) { const a = 1; }", ["big=9223372036854775807"]).length == 1;
}

test "when: a define that is not an int64 is refused in a comparison with a number" {
	for (const bad of ["level=abc", "level", "level=", "level=1.5", "level=0x10", "level=9223372036854775808"]) {
		assert refusal("when (level < 3) { const a = 1; }", [bad]).contains("define 'level'"), bad;
	}
}

test "when: a number compared with a define is a decimal integer" {
	for (const bad of ["0x10", "1.5"]) {
		assert refusal(`when (level < ${bad}) { const a = 1; }`, ["level=3"]).contains(`not '${bad}'`), bad;
	}
}

test "when: an unset define compared with a number is false, not an error" {
	assert refusal("when (nope == 6) { const a = 1; }", []) == "";
	assert topLevel("when (nope == 6) { const a = 1; }", []).length == 0;
}

test "when: value flag compares as string when not numeric" {
	assert topLevel(`when (mode == "danger") { const a = 1; }`, ["mode=danger"]).length == 1;
	assert topLevel(`when (mode == "debug") { const a = 1; }`, ["mode=danger"]).length == 0;
}

test "when: nested blocks splice correctly" {
	const src = "when (c) { when (debug) { const a = 1; } const b = 2; }";
	const stmts = topLevel(src, ["c", "debug"]);
	assert stmts.length == 2;
}

test "when: top-level declarations splice at program level" {
	const stmts = topLevel("when (c) { export function f(): number { return 1; } }", ["c"]);
	assert stmts.length == 1;
	assert stmts[0].kind == NodeKind.ExportDecl;
}

test "when: inside a function body" {
	const src = "function g(): number { when (c) { return 1; } return 2; }";
	const stmts = topLevel(src, ["c"]);
	assert stmts.length == 1;
	assert stmts[0].kind == NodeKind.FunctionDecl;
}

// The load-bearing invariant: a dropped branch never reaches the checker, so it may
// name symbols that do not exist on this target (Nim semexprs.nim:2705 returns on the
// first true branch; Haxe: "not type-checked").
test "when: dropped branch is never type-checked" {
	setParserDefines(withFlags(["c"]));
	const r = compileToC(`
when (js) {
	function jsOnly(): number { return totallyUndefinedSymbol(1, 2, 3); }
}
function main(): void { console.log("ok"); }
`);
	resetParserDefines();
	assert r.ok;
}

test "when: taken branch IS type-checked" {
	setParserDefines(withFlags(["c"]));
	const r = compileToC(`
when (c) {
	function bad(): number { return totallyUndefinedSymbol(1); }
}
function main(): void { console.log("ok"); }
`);
	resetParserDefines();
	assert !r.ok;
}

function bodyOf(fn: Node): Node[] {
	return ((fn.data as FunctionDeclData).fnBody.data as BlockStmtData).statements;
}

test "when: a type-trait condition keeps the chain for the checker" {
	const stmts = topLevel("function g<T>(): number { when (isPlainData<T>()) { return 1; } else { return 2; } }", ["c"]);
	assert stmts.length == 1;
	const body = bodyOf(stmts[0]);
	assert body.length == 1;
	assert body[0].kind == NodeKind.IfStmt && body[0].flags.has(NodeFlag.WhenDeferred);
	assert (body[0].data as IfStmtData).condition.kind == NodeKind.CallExpr;
}

test "when: flags ahead of a type trait still decide at parse" {
	const src = "function g<T>(): number { when (c) { return 1; } else when (isPlainData<T>()) { return 2; } return 3; }";
	const takenTop = topLevel(src, ["c"]);
	assert takenTop.length == 1;
	const taken = bodyOf(takenTop[0]);
	assert taken.length == 2 && taken[0].kind == NodeKind.ReturnStmt;
	const deferredTop = topLevel(src, ["js"]);
	assert deferredTop.length == 1;
	const deferred = bodyOf(deferredTop[0]);
	assert deferred.length == 2 && deferred[0].flags.has(NodeFlag.WhenDeferred);
}

test "when: a type-trait condition at module level is refused" {
	const r = parseSource("when (isPlainData<int32>()) { const a = 1; }");
	assert !r.ok;
	if (!r.ok) { assert r.error.contains("function body"); }
}

test "when: a type-trait branch is picked per instance and the other is never checked" {
	const r = compileToCWithStd(`
import { isPlainData } from "std/typetraits";
function onlyPlain<T>(x: T): int32 {
	when (isPlainData<T>()) { return sizeof(T); } else { return x.length; }
}
function main(): void { console.log(onlyPlain(1 as int32) + onlyPlain("abc")); }
`);
	assert r.ok;
}

test "when: the picked type-trait branch IS checked for its instance" {
	const r = compileToCWithStd(`
import { isPlainData } from "std/typetraits";
function f<T>(x: T): int32 {
	when (isPlainData<T>()) { return x.nope; } else { return 0; }
}
function main(): void { console.log(f<string>("a") + f<int32>(1)); }
`);
	assert !r.ok;
	if (!r.ok) { assert r.error.contains("nope"); }
}

test "when: a call that is not a type trait is refused in a condition" {
	const r = compileToCWithStd(`
function yes<T>(): boolean { return true; }
function f<T>(): int32 {
	when (yes<T>()) { return 1; } else { return 2; }
}
function main(): void { console.log(f<int32>()); }
`);
	assert !r.ok;
	if (!r.ok) { assert r.error.contains("type traits"); }
}

// `@target` / `@platform` are retired in favour of `when`. They must DIAGNOSE, not
// silently drop: a directive block that vanishes without a word is exactly how
// `@target` passed for a working feature while gating nothing.
test "when: @target is retired with a migration message" {
	const r = compileToC(`
@target("c") { function f(): number { return 1; } }
function main(): void { console.log("ok"); }
`);
	assert !r.ok;
	if (!r.ok) { assert r.error.contains("retired"); }
}

test "when: the body of a function in a retired @target block is still checked" {
	const r = compileToC(`
@target("c") { function f(): number { const s: string = 1; return 1; } }
function main(): void { console.log("ok"); }
`);
	assert !r.ok;
	if (!r.ok) { assert r.error.contains("retired") && r.error.contains("not assignable"), r.error; }
}

test "when: @platform is retired with a migration message" {
	const r = compileToC(`
@platform("macos") { @passL("-framework Foundation"); }
function main(): void { console.log("ok"); }
`);
	assert !r.ok;
	if (!r.ok) { assert r.error.contains("retired"); }
}

test "when: a plain const, a let, a function and an @intDefine const below the `when` are refused, naming the choice" {
	const needle = "a 'when' condition names 'K'";
	assert refusedOnEveryBackend("const K: int32 = 4;\nwhen (K == 4) { console.log(1); } else { console.log(2); }\n", needle) == "";
	assert refusedOnEveryBackend("const K: int32 = 4;\nfunction f(): void {\n\twhen (K) { console.log(1); }\n}\nf();\n", needle) == "";
	assert refusedOnEveryBackend("let K: int32 = 4;\nwhen (K == 4) { console.log(1); }\n", needle) == "";
	assert refusedOnEveryBackend("function K(): void {}\nwhen (K) { console.log(1); }\n", needle) == "";
	assert refusedOnEveryBackend("when (K == 4) { console.log(1); }\n@intDefine const K: int32 = 4;\n", needle) == "";
	assert refusedOnEveryBackend("function f(): void {\n\twhen (K == 4) { console.log(1); }\n}\n@intDefine const K: int32 = 4;\nf();\n", needle) == "";
	assert refusedOnEveryBackend("const K: int32 = 4;\nwhen (K == 4) { console.log(1); }\n", "write 'if (K == 4)', or declare it '@intDefine' above the 'when'") == "";
	assert refusedOnEveryBackend("const K: int32 = 4;\nwhen (K == 4) { console.log(1); }\n", "this module declares K at line 1") == "";
}

test "when: an @intDefine const without an integer literal initializer is refused where a `when` reads it" {
	const needle = "an @intDefine const whose initializer is not an integer literal";
	assert refusedOnEveryBackend("@intDefine const K: int32 = 2 + 2;\nwhen (K == 4) { console.log(1); } else { console.log(2); }\n", needle) == "";
	assert refusedOnEveryBackend("@intDefine const K: int32 = 4.5;\nfunction f(): void {\n\twhen (K == 4) { console.log(1); }\n}\nf();\n", needle) == "";
}

test "when: an imported name is refused" {
	const src = "import { isPlainData } from \"std/typetraits\";\nwhen (isPlainData) { console.log(1); }\n";
	const c = compileToCWithStd(src);
	assert !c.ok;
	if (!c.ok) { assert c.error.contains("a 'when' condition names 'isPlainData'") && c.error.contains("this module imports isPlainData at line 1"), c.error; }
	const js = compileToJSWithStd(src);
	assert !js.ok;
}

test "when: an undeclared name is a false flag, a backend flag beside a same-named local stays the flag" {
	assert compileToC("when (noSuchName == 4) { const a: string = 1; } else { console.log(2); }\n").ok;
	assert compileToC("function f(): void {\n\tconst c = 3;\n\tconsole.log(c);\n\twhen (c) { const z: string = 1; } else { console.log(1); }\n}\nf();\n").ok;
	assert compileToJSWithStd("function f(c: int32): void {\n\twhen (js) { console.log(c); } else { const z: string = 1; }\n}\nf(1);\n").ok;
}

test "when: a trait call beside an imported trait name is not a flag read" {
	const r = compileToCWithStd(`
import { isPlainData } from "std/typetraits";
function f<T>(x: T): int32 {
	when (isPlainData<T>()) { return 1; } else { return 2; }
}
function main(): void { console.log(f(1 as int32)); }
`);
	assert r.ok;
}
