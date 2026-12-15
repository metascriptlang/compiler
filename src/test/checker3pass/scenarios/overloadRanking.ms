import { checkOnly } from "../helpers";
import { resetBuildState } from "../../../compiler/buildSession";
import { MapEntry, createMapProvider, loadModuleGraph, canonicalModulePath } from "../../../module/loader";
import { checkModuleGraph } from "../../../checker/orchestrator";
import { lookupModuleCtx } from "../../../checker/instantiate";

test "an unannotated arrow that fits two overloads equally is an error that asks for annotations" {
	const src = `
function fn(cb: (x: int32) => int32): string { return "int"; }
function fn(cb: (x: string) => string): string { return "str"; }
function nf(cb: (x: string) => string): string { return "str"; }
function nf(cb: (x: int32) => int32): string { return "int"; }
function pre(n: int32, cb: (x: int32) => int32): string { return "int"; }
function pre(n: int32, cb: (x: string) => string): string { return "str"; }
class Runner {
	run(cb: (x: int32) => int32): string { return "int"; }
	run(cb: (x: string) => string): string { return "str"; }
}
class Cell { n: int32 = 1; }
function at(this c: Cell, cb: (x: int32) => int32): string { return "int"; }
function at(this c: Cell, cb: (x: string) => string): string { return "str"; }
const a = fn((x) => x + x);
const b = nf((x) => x + x);
const c = pre(1, (x) => x + x);
const d = new Runner().run((x) => x + x);
const e = new Cell().at((x) => x + x);
const ok1 = fn((x: int32): int32 => x + x);
const ok2 = fn((x) => x * 2);
`;
	const errors = checkOnly(src).errors;
	const text = errors.join("\n");
	const hint = "fits more than one overload; annotate its parameter types";
	assert text.contains("Ambiguous call to overloaded function 'fn' — a callback or object literal argument " + hint), "function: " + text;
	assert text.contains("Ambiguous call to overloaded function 'nf' — a callback or object literal argument " + hint), "reversed order: " + text;
	assert text.contains("Ambiguous call to overloaded function 'pre' — a callback or object literal argument " + hint), "after a plain argument: " + text;
	assert text.contains("'run' — a callback or object literal argument " + hint), "method: " + text;
	assert text.contains("Ambiguous call to overloaded extension method 'at' — a callback or object literal argument " + hint), "extension: " + text;
	assert errors.length == 5, "annotated or single-fit arrows resolve: " + text;
}

function extensionErrors(entrySource: string): string {
	resetBuildState();
	const entries: MapEntry[] = [
		{ entryPath: canonicalModulePath(null, "/overloadRanking/a.ms"), entrySource },
		{ entryPath: canonicalModulePath(null, "/overloadRanking/b.ms"), entrySource: "export class Box { size(): int32 { return 1; } grow(n: int32): int32 { return n; } }\nexport class Animal { speak(): string { return \"a\"; } }\nexport class Dog extends Animal { }\n" },
	];
	const graph = loadModuleGraph(entries[0].entryPath, createMapProvider(entries));
	checkModuleGraph(graph, "");
	const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, entries[0].entryPath);
	if (ctx == null) return "no module context";
	return ctx.errors.map((e) => e.message + " @" + e.line.toString()).join("\n");
}

test "an extension that repeats a method of its receiver is refused at the extension" {
	const local = checkOnly(`
class Box { size(): int32 { return 1; } grow(n: int32): int32 { return n; } }
function size(this b: Box): int32 { return 2; }
function grow(this b: Box, n: int32): int32 { return n * 2; }
function grow(this b: Box, n: string): int32 { return 7; }
function size(this b: Box, k: int32): int32 { return k; }
`).errors.join("\n");
	assert local.contains("Box already has method size(); an extension with the same name and parameters would shadow it"), "same module, no call: " + local;
	assert local.contains("Box already has method grow(int32)"), "a parameter: " + local;
	assert !local.contains("grow(string)") && !local.contains("size(int32)"), "other parameters stay an overload: " + local;
	const imported = extensionErrors(`import { Box, Dog } from "./b";
function size(this b: Box): int32 { return 2; }
function speak(this d: Dog): string { return "d"; }
function grow(this b: Box, n: string): int32 { return 7; }
const n = new Box().size() + new Box().grow("x");
`);
	assert imported.contains("Box already has method size(); an extension with the same name and parameters would shadow it @2"), "class from another module: " + imported;
	assert imported.contains("Dog already has method speak(); an extension with the same name and parameters would shadow it @3"), "inherited method: " + imported;
	assert !imported.contains("grow"), "a new parameter type is an overload: " + imported;
	const generic = checkOnly(`
class Box { size(): int32 { return 1; } onDestroy(): void { } }
function size<T>(this x: T): int32 { return 3; }
function onDestroy<T>(this x: Readonly<T>): void { }
`).errors.join("\n");
	assert !generic.contains("already has method"), "a receiver that is a type parameter repeats no class's method: " + generic;
}

test "an overload that differs only by a defaulted parameter stays ambiguous" {
	const src = `
function o(x: int32): string { return "one"; }
function o(x: int32, y: int32 = 0): string { return "two"; }
const a = o(1);
const b = o(1, 2);
`;
	const errors = checkOnly(src).errors;
	const text = errors.join("\n");
	assert text.contains("Ambiguous call to overloaded function 'o'"), "one argument: " + text;
	assert errors.length == 1, "two arguments pick the second: " + text;
}

test "overloads that differ by a read-only receiver pick by the receiver, and the same signature stays ambiguous" {
	const pair = `
class Item { n: int32 = 0; }
class Box { item: Item | null = null; }
function peek(this b: Box): Item | null { return b.item; }
function peek(this b: Readonly<Box>): Readonly<Item | null> { return b.item; }
function mutable(b: Box): void { const it = b.peek(); if (it != null) it.n = 1; }
function viewed(b: Readonly<Box>): int32 { const it = b.peek(); return it == null ? 0 : it.n; }
`;
	const accepted = checkOnly(pair).errors.join("\n");
	assert accepted == "", "a mutable receiver mutates through the result and a view reads it: " + accepted;
	const refused = checkOnly(pair + "function viewWrites(b: Readonly<Box>): void { const it = b.peek(); if (it != null) it.n = 2; }\n").errors.join("\n");
	assert refused != "", "a view's result stays read-only";
	const twice = checkOnly(`
class Box { n: int32 = 0; }
function size(this b: Readonly<Box>): int32 { return 1; }
function size(this b: Readonly<Box>): string { return "s"; }
`).errors.join("\n");
	assert twice.contains("overloaded 'size' leads to ambiguous calls"), "same receiver view-ness and parameters: " + twice;
}

test "a struct widened into a nullable and an array literal into a tuple rank below the exact overload" {
	const errors = checkOnly(`
struct Pos { x: int32; y: int32; }
function find(key: Pos | null): string { return "nullable"; }
function find(key: Pos): int32 { return 1; }
function pair(key: [int32, int32 | null]): string { return "nullable"; }
function pair(key: [int32, int32]): int32 { return 1; }
function only(key: Pos | null): string { return "nullable"; }
function only(key: string): int32 { return 1; }
const p: Pos = { x: 1, y: 2 };
const a: int32 = find(p);
const b: string = find(null);
const c: int32 = pair([1, 0]);
const d: string = pair([1, null]);
const e: string = only(p);
const f = pair([1, 0, 2]);
`).errors;
	const text = errors.join("\n");
	assert text.startsWith("No matching overload for 'pair'"), "a literal of another length fits no tuple: " + text;
	assert errors.length == 1, "every other call picks the overload its declared result needs: " + text;
}

test "a second body with the same parameters is a redefinition at its declaration, for functions and extensions" {
	const source = `
function g(x: int32): int32 { return x; }
function g(x: int32): int32 { return x + 1; }
class Box { n: int32 = 1; }
function size(this b: Box): int32 { return 1; }
function size(this b: Box): int32 { return 2; }
`;
	const errors = checkOnly(source).errors;
	assert errors.length == 2, errors.join("\n");
	assert errors[0] == "redefinition of 'g' — previous declaration with the same parameters at line 2", errors.join("\n");
	assert errors[1] == "redefinition of 'size' — previous declaration with the same parameters at line 5", errors.join("\n");
}

test "a class method declared twice with the same parameters is refused at the second declaration" {
	const errors = checkOnly(`
class C {
	m(x: int32): int32 { return x; }
	m(x: int32): string { return "s"; }
	n(x: int32) { return x; }
	n(x: int32) { return x + 1; }
	static s(x: int32): int32 { return x; }
	static s(x: int32): int32 { return x + 1; }
}
class G<T> {
	v(x: T): int32 { return 1; }
	v(x: T): int32 { return 2; }
}
`).errors;
	assert errors.length == 4, errors.join("\n");
	assert errors[0] == "overloaded 'C.m' leads to ambiguous calls — previous declaration at line 3", errors.join("\n");
	assert errors[1] == "redefinition of 'C.n' — previous declaration with the same parameters at line 5", errors.join("\n");
	assert errors[2] == "redefinition of 'C.s' — previous declaration with the same parameters at line 7", errors.join("\n");
	assert errors[3] == "redefinition of 'G.v' — previous declaration with the same parameters at line 11", errors.join("\n");
}

test "class methods whose parameters differ, or a static beside an instance method, are not redefinitions" {
	const errors = checkOnly(`
class C {
	m(x: int32): int32 { return x; }
	m(x: string): string { return x; }
	t(): int32 { return 1; }
	static t(c: C): int32 { return 2; }
}
const c = new C();
const a: int32 = c.m(1);
const b: string = c.m("s");
`).errors;
	assert errors.length == 0, errors.join("\n");
}

test "a signature followed by its body, and bodies whose parameters differ, are not redefinitions" {
	const errors = checkOnly(`
function k(x: int32): int32;
function k(x: int32 | string): int32 { return 1; }
function h(x: int32): int32 { return x; }
function h(x: string): string { return x; }
`).errors;
	assert errors.length == 0, errors.join("\n");
}

test "an overload every argument fits exactly beats one that converts an argument, in either declaration order" {
	const errors = checkOnly(`
function h(a: number, b: number): string { return "number"; }
function h(a: number, b: int32): int32 { return 1; }
function k(a: number, b: int32): int32 { return 1; }
function k(a: number, b: number): string { return "number"; }
const i: int32 = 3;
const x: number = 1.5;
const a: int32 = h(x, i);
const b: string = h(x, x);
const c: int32 = k(x, i);
const d: string = k(x, x);
`).errors;
	assert errors.length == 0, errors.join("\n");
}

test "a call no candidate fits, or two overloads that differ only by parameter names fit alike, is refused at the call" {
	const errors = checkOnly(`
function one(a: number): number { return a; }
function two(a: number): number { return a; }
function two(a: string): string { return a; }
function same(a: number): string { return "s"; }
function same(b: number): number { return 1; }
const p = one("s");
const q = two();
const r = two(true);
const s = same(1);
`).errors;
	assert errors.length == 4, errors.join("\n");
	assert errors[0] == "Argument type mismatch in 'one' arg 0: got string, expected number", errors.join("\n");
	assert errors[1].startsWith("No matching overload for 'two'") && errors[1].contains("expected 1 argument(s), got 0"), errors.join("\n");
	assert errors[2].startsWith("No matching overload for 'two'") && errors[2].contains("first mismatch at position 1: expected 'number', got 'boolean'"), errors.join("\n");
	assert errors[3] == "Ambiguous call to overloaded function 'same'", errors.join("\n");
}
