import { ExtensionRegistry, buildExportInfo, ExportedSymInfo } from "../../checker/context";
import { CheckerContext, stdSymbol } from "../../checker/context";
import { lookupSymbol } from "../../checker/symbol";
import { checkSource } from "../../test/handoff/helpers";
import { BoundaryKind } from "./boundaryKinds";
import { BoundaryCallback, BoundaryMode, Manifest, BoundaryRefusal, HeldAccess, InitCopy, JsCallShape, closureFunctionOf, closureKept, closureKeyOf, initFunctions, jsCallShape, jsCallShapeOf, keptSymbolOf, manifestFor, moduleKeyOf } from "./manifest";
import { jsBindings } from "./jsSide";
import { HeldUse, JsCallPlan, JsObjectClass, JsObjectFinder, planJsCalls } from "./jsCalls";
import { wasmEntrySource } from "./wasmSide";
import { Symbol, Type, makeLoc } from "../../ast/node";
import { createFunction } from "../../checker/types";

const ENTRY = "/proj/app/main.ms";
const MODULE = "/proj/app/calc/core.ms";

function exportsOf(source: string, names: string[]): ExportedSymInfo[] {
	const ctx = checkSource(source);
	if (ctx == null) throw new Error("internal: test source did not check");
	return exportsIn(ctx, names);
}

function exportsIn(ctx: CheckerContext, names: string[]): ExportedSymInfo[] {
	const out: ExportedSymInfo[] = [];
	for (const n of names) {
		const sym = lookupSymbol(ctx.table, n);
		if (sym == null) throw new Error("internal: test source lacks " + n);
		out.push(buildExportInfo(sym!, null as unknown as ExtensionRegistry, MODULE, null as unknown as CheckerContext));
	}
	return out;
}

const CALC = `
export function add64(a: int64, b: int64): int64 { return a + b; }
export function evaluate(value: int32, cb: (x: int32) => int32): int32 { return cb(value) + 1; }
export function half(x: float64): float64 { return x / 2; }
export function isEven(x: uint8): boolean { return x % 2 == 0; }
export function ping(): void {}
export function name(s: string): string { return s; }
`;

test "manifest: scalar, callback and string exports map to boundary kinds" {
	const m = manifestFor(MODULE, ENTRY, exportsOf(CALC, ["add64", "evaluate", "half", "isEven", "ping", "name"]), ["add64", "evaluate", "half", "isEven", "ping", "name"]);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	assert m.functions.length == 6;
	const add = m.functions[0];
	assert add.exportSymbol == "msb_calc_score_add64";
	assert add.moduleKey == "calc_score";
	assert add.result == BoundaryKind.I64;
	assert add.params.length == 2 && add.params[0].kind == BoundaryKind.I64 && add.params[0].mode == BoundaryMode.Copied;
	const ev = m.functions[1];
	assert ev.params[1].kind == BoundaryKind.Callback && ev.params[1].mode == BoundaryMode.Borrowed;
	assert ev.params[1].callback!.signature == "i_i";
	assert m.functions[2].params[0].kind == BoundaryKind.F64 && m.functions[2].result == BoundaryKind.F64;
	assert m.functions[3].params[0].kind == BoundaryKind.U8 && m.functions[3].result == BoundaryKind.Bool;
	assert m.functions[4].result == BoundaryKind.Void;
	assert m.functions[5].params[0].kind == BoundaryKind.String && m.functions[5].result == BoundaryKind.String;
}

test "manifest: an array, a class and a nullable callback parameter fail naming function, parameter and type" {
	const src = `
class Box { v: int32 = 0; }
export function takesArray(xs: int32[]): int32 { return 0; }
export function takesBox(b: Box): int32 { return 0; }
export function maybe(cb: ((x: int32) => int32) | null): int32 { return 0; }
export function wide(): Box { return new Box(); }
export function cbBox(cb: (n: int32) => Box): int32 { return 0; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["takesArray", "takesBox", "maybe", "wide", "cbBox"]), ["takesArray", "takesBox", "maybe", "wide", "cbBox"]);
	assert m.functions.length == 0;
	assert m.errors.length == 5, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'takesArray'") && m.errors[0].message.includes("parameter 'xs'");
	assert m.errors[1].message.includes("'takesBox'") && m.errors[1].message.includes("parameter 'b'") && m.errors[1].message.includes("'Box'");
	assert m.errors[2].message.includes("'maybe'") && m.errors[2].message.includes("parameter 'cb'") && m.errors[2].message.includes("cannot be null");
	assert m.errors[3].message.includes("'wide'") && m.errors[3].message.includes("the result");
	assert m.errors[4].message.includes("'cbBox'") && m.errors[4].message.includes("the result of parameter 'cb'") && m.errors[4].message.includes("float and string, each but void also nullable");
}

test "manifest: a callback returning a Promise is awaited on the wasm side" {
	const src = `
export async function cbLater(cb: (n: int32) => Promise<int32>): Promise<int32> { return await cb(1); }
export async function cbText(cb: () => Promise<string | null>): Promise<int32> { await cb(); return 0; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["cbLater", "cbText"]), ["cbLater", "cbText"]);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const later = m.functions[0].params[0].callback!;
	assert later.resultAwaited == true && later.result == BoundaryKind.I32 && later.resultNullable != true;
	const text = m.functions[1].params[0].callback!;
	assert text.resultAwaited == true && text.result == BoundaryKind.String && text.resultNullable == true;
}

function errorFor(errors: BoundaryRefusal[], fn: string): string {
	let found = "";
	let count = 0;
	for (const e of errors) {
		if (e.message.includes(`'${fn}' in`)) { found = e.message; count += 1; }
	}
	if (count != 1) { throw new Error(`${fn}: expected one error, got ${count} in ${errors.map((e) => e.message).join("; ")}`); }
	return found;
}

const NO_FORM_TYPES = `
enum Color { Red, Green }
class Box { v: int32 = 0; }
struct Pixel { shade: Color; n: int32; }
struct Op { run: (x: int32) => int32; n: int32; }
struct Table { m: Map<string, int32>; n: int32; }
struct Holder { b: Box; n: int32; }
struct Rows { xs: int32[]; n: int32; }
struct Tagged { u: int32 | string; n: int32; }
`;

test "manifest: an unexported enum, an enum member, a union and a function refuse with the way out of their own position" {
	const src = NO_FORM_TYPES + `
export function paramEnum(c: Color): int32 { return 0; }
export function resultEnum(): Color { return Color.Red; }
export function fieldEnum(p: Pixel): int32 { return 0; }
export function literalEnum(c: Color.Red): int32 { return 0; }
export function paramUnion(v: int32 | string): int32 { return 0; }
export function resultUnion(): int32 | string { return 1; }
export function fieldUnion(t: Tagged): int32 { return 0; }
export function resultFn(n: int32): (x: int32) => int32 { return (x: int32): int32 => x + n; }
export function fieldFn(o: Op): int32 { return 0; }
`;
	const names = ["paramEnum", "resultEnum", "fieldEnum", "literalEnum", "paramUnion", "resultUnion", "fieldUnion", "resultFn", "fieldFn"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 0;
	assert m.errors.length == names.length, m.errors.map((e) => e.message).join("; ");
	const unexported = "Color must be exported by this module to cross: export it, or re-export it with export { Color }";
	assert errorFor(m.errors, "paramEnum").includes(`parameter 'c': ${unexported}`);
	assert errorFor(m.errors, "resultEnum").includes(`the result: ${unexported}`);
	assert errorFor(m.errors, "fieldEnum").includes(`field 'shade' of parameter 'p': ${unexported}`);
	assert errorFor(m.errors, "literalEnum").includes("parameter 'c' has type") && errorFor(m.errors, "literalEnum").includes("and an enum member has no boundary form of its own: declare it as Color");
	const unionLead = "and a union has no single boundary form: ";
	assert errorFor(m.errors, "paramUnion").includes("parameter 'v' has type") && errorFor(m.errors, "paramUnion").includes(unionLead + "pass a tag integer and the payload as separate parameters, or give each variant its own @wasm function");
	assert errorFor(m.errors, "resultUnion").includes("the result has type") && errorFor(m.errors, "resultUnion").includes(unionLead + "return a struct with a tag integer and one field per variant, or give each variant its own @wasm function");
	assert errorFor(m.errors, "fieldUnion").includes("field 'u' of parameter 't' has type") && errorFor(m.errors, "fieldUnion").includes(unionLead + "flatten it into a tag integer field and one field per variant");
	const fnLead = "and a function crosses the boundary only as a parameter, borrowed for the call, so it cannot be ";
	assert errorFor(m.errors, "resultFn").includes("the result has type") && errorFor(m.errors, "resultFn").includes(fnLead + "a result: return the value it computes");
	assert errorFor(m.errors, "fieldFn").includes("field 'run' of parameter 'o' has type") && errorFor(m.errors, "fieldFn").includes(fnLead + "a struct field: pass it as a separate parameter");
}

test "manifest: a Map, a Set, an array and a class refuse with the way out of their own position" {
	const src = NO_FORM_TYPES + `
export function paramMap(m: Map<string, int32>): int32 { return 0; }
export function resultSet(): Set<int32> { return new Set<int32>(); }
export function fieldMap(t: Table): int32 { return 0; }
export function paramArray(xs: int32[]): int32 { return 0; }
export function resultArray(): float64[] { return []; }
export function fieldArray(r: Rows): int32 { return 0; }
export function paramClass(b: Box): int32 { return 0; }
export function resultClass(): Box { return new Box(); }
export function fieldClass(h: Holder): int32 { return 0; }
export function paramNullable(b: Box | null): int32 { return 0; }
`;
	const names = ["paramMap", "resultSet", "fieldMap", "paramArray", "resultArray", "fieldArray", "paramClass", "resultClass", "fieldClass", "paramNullable"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 0;
	assert m.errors.length == names.length, m.errors.map((e) => e.message).join("; ");
	const table = "and a Map or Set is a hash table that lives on one heap and ";
	assert errorFor(m.errors, "paramMap").includes("parameter 'm' has type") && errorFor(m.errors, "paramMap").includes(table + "does not cross: pass its keys and values as separate Vec parameters of numbers and rebuild it on the other side (string keys have no Vec form yet)");
	assert errorFor(m.errors, "resultSet").includes("the result has type") && errorFor(m.errors, "resultSet").includes(table + "does not cross: return a Vec of numbers and rebuild it on the other side, a Map's keys from one @wasm function and its values from another");
	assert errorFor(m.errors, "fieldMap").includes("field 'm' of parameter 't' has type") && errorFor(m.errors, "fieldMap").includes(table + "cannot be a struct field: pass its keys and values as separate Vec parameters of numbers instead");
	const array = "and an array reference lives on one heap and does not cross";
	assert errorFor(m.errors, "paramArray").includes("parameter 'xs' has type") && errorFor(m.errors, "paramArray").includes(array + ": use a Vec of bool, integer or float elements, which crosses as a copy");
	assert errorFor(m.errors, "resultArray").includes("the result has type") && errorFor(m.errors, "resultArray").includes(array + ": return a Vec of bool, integer or float elements, which crosses as a copy");
	assert errorFor(m.errors, "fieldArray").includes("field 'xs' of parameter 'r' has type") && errorFor(m.errors, "fieldArray").includes(array + ", and a struct holds no Vec: pass the elements as a separate Vec parameter");
	const identity = "class instance has an identity on one heap and does not cross as a copy: ";
	const later = "; Box has no JS/wasm boundary form: it crosses as Handle<Box>";
	assert errorFor(m.errors, "paramClass").includes("parameter 'b' has type 'Box', and a " + identity + "pass the values it holds as parameters or as a struct, which crosses as a copy" + later);
	assert errorFor(m.errors, "resultClass").includes("the result has type 'Box', and a " + identity + "return the values it holds as a struct, which crosses as a copy" + later);
	assert errorFor(m.errors, "fieldClass").includes("field 'b' of parameter 'h' has type 'Box', and a " + identity + "copy the values it holds into fields of the struct" + later);
	assert errorFor(m.errors, "paramNullable").includes("parameter 'b' has type") && errorFor(m.errors, "paramNullable").includes("and a nullable " + identity + "pass the values it holds as parameters");
}

test "manifest: a type with no targeted reason keeps the generic refusal that lists what crosses" {
	const src = `
export function takes(x: bigint): int32 { return 0; }
export function gives(): bigint { return 0n; }
export function waits(p: Promise<int32>): int32 { return 0; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["takes", "gives", "waits"]), ["takes", "gives", "waits"]);
	assert m.errors.length == 3, m.errors.map((e) => e.message).join("; ");
	assert errorFor(m.errors, "takes").includes("which has no JS/wasm boundary form: use bool");
	assert errorFor(m.errors, "gives").includes("which has no JS/wasm boundary form: return void");
	assert errorFor(m.errors, "waits").includes("parameter 'p' has type") && errorFor(m.errors, "waits").includes("which has no JS/wasm boundary form: use bool");
}

test "manifest: moduleKeyOf is relative to the entry and injective on separators and underscores" {
	assert moduleKeyOf(MODULE, ENTRY) == "calc_score";
	assert moduleKeyOf("/proj/app/a_b.ms", ENTRY) == "a__b";
	assert moduleKeyOf("/proj/app/a/b.ms", ENTRY) == "a_sb";
	assert moduleKeyOf("/proj/app/a-b.ms", ENTRY) == "a_x2db";
	assert moduleKeyOf("/proj/lib/x.ms", ENTRY) == "_x2e_x2e_slib_sx";
}

test "manifest: a struct crosses as its flattened leaves and a Vec of numbers by its element" {
	const src = `
struct Point { x: float64; y: float64; }
struct Label { at: Point; text: string; count: int32; }
export function tag(l: Label): Label { return l; }
export function sum(xs: Vec<float32>): Vec<int32> { const out: Vec<int32> = []; return out; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["tag", "sum"]), ["tag", "sum"]);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const tag = m.functions[0];
	assert tag.params[0].kind == BoundaryKind.Struct && tag.params[0].mode == BoundaryMode.Copied;
	const paths: string[] = [];
	for (const leaf of tag.params[0].leaves) paths.push(leaf.path.join("."));
	assert paths.join(",") == "at.x,at.y,text,count";
	assert tag.params[0].leaves[2].kind == BoundaryKind.String && tag.params[0].leaves[3].kind == BoundaryKind.I32;
	assert tag.result == BoundaryKind.Struct && tag.resultLeaves.length == 4;
	const sum = m.functions[1];
	assert sum.params[0].kind == BoundaryKind.Vec && sum.params[0].element == BoundaryKind.F32;
	assert sum.result == BoundaryKind.Vec && sum.resultElement == BoundaryKind.I32;
}

test "manifest: a struct with a hook or a nullable struct field fails naming the field" {
	const src = `
struct Owned { n: int32; }
function onDestroy(this o: Owned): void {}
struct Inner { n: int32; }
struct Loose { n: Inner | null; }
export function own(o: Owned): int32 { return 0; }
export function loose(l: Loose): int32 { return 0; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["own", "loose"]), ["own", "loose"]);
	assert m.functions.length == 0;
	assert m.errors.length == 2, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'own'") && m.errors[0].message.includes("lifecycle hook");
	assert m.errors[1].message.includes("'loose'") && m.errors[1].message.includes("field 'n'") && m.errors[1].message.includes("Inner | null");
}

const ROWS = `
export enum Tone { Warm, Cool }
export struct Pos { x: int32; y: int32 | null; }
export struct Tag { name: string; n: int32; tone: Tone; at: Pos; note: string | null; }
export function words(ws: Vec<string>): Vec<string> { return ws; }
export function maybeWords(ws: Vec<string> | null): Vec<string> | null { return ws; }
export function tags(ts: Vec<Tag>): Vec<Tag> { return ts; }
export function eat(sink ts: Vec<Tag>): int32 { return 0; }
`;

test "manifest: a Vec of strings and a Vec of exported structs are Vec rows, one leaf per string or field, parameter and result" {
	const names = ["words", "maybeWords", "tags", "eat"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(ROWS, ["Tone", "Pos", "Tag", ...names]), names);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	assert m.functions.length == 4;
	const words = m.functions[0];
	assert words.params[0].kind == BoundaryKind.Vec && words.params[0].element == BoundaryKind.String && !words.params[0].nullable;
	assert words.params[0].leaves.length == 1 && words.params[0].leaves[0].path.length == 0 && words.params[0].leaves[0].kind == BoundaryKind.String;
	assert words.result == BoundaryKind.Vec && words.resultElement == BoundaryKind.String && words.resultLeaves.length == 1;
	const maybe = m.functions[1];
	assert maybe.params[0].nullable && maybe.resultNullable && maybe.result == BoundaryKind.Vec;
	const tags = m.functions[2];
	assert tags.params[0].kind == BoundaryKind.Vec && tags.params[0].element == BoundaryKind.Struct && tags.params[0].structName == "Tag";
	assert tags.params[0].leaves.map((l) => l.path.join(".")).join(",") == "name,n,tone,at.x,at.y,note";
	assert tags.params[0].leaves[2].enumOf != null && tags.params[0].leaves[4].nullable && tags.params[0].leaves[5].nullable;
	assert tags.resultElement == BoundaryKind.Struct && tags.resultClass == "Tag" && tags.resultLeaves.length == 6;
	assert m.functions[3].params[0].kind == BoundaryKind.Vec && m.functions[3].params[0].element == BoundaryKind.Struct;
}

test "manifest: a Vec of a type with no row form fails naming the element and the fix" {
	const src = `
struct Hidden { n: int32; }
export struct Held { n: int32 | null; inner: Hidden | null; }
export struct Owned { n: int32; }
function onDestroy(this o: Owned): void {}
export struct Bare {}
export function nested(xs: Vec<Vec<int32>>): int32 { return 0; }
export function hidden(xs: Vec<Hidden>): int32 { return 0; }
export function held(xs: Vec<Held>): int32 { return 0; }
export function owned(xs: Vec<Owned>): int32 { return 0; }
export function bare(xs: Vec<Bare>): int32 { return 0; }
export function maybeWords(xs: Vec<string | null>): int32 { return 0; }
export function refWords(ref xs: Vec<string>): int32 { return 0; }
export async function later(xs: Vec<string>): Promise<Vec<string>> { return xs; }
export function visit(cb: (xs: Vec<string>) => void): void {}
`;
	const names = ["nested", "hidden", "held", "owned", "bare", "maybeWords", "refWords", "later", "visit"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["Held", "Owned", "Bare", ...names]), names);
	assert m.functions.length == 0;
	assert m.errors.length == 9, m.errors.map((e) => e.message).join("; ");
	const say = (i: int32): string => m.errors[i].message;
	assert say(0).includes("'nested'") && say(0).includes("Vec<Vec<int32>>") && say(0).includes("separate Vec parameters");
	assert say(1).includes("'hidden'") && say(1).includes("Hidden must be exported by this module") && say(1).includes("export { Hidden }");
	assert say(2).includes("'held'") && say(2).includes("field 'inner'") && say(2).includes("Hidden | null");
	assert say(3).includes("'owned'") && say(3).includes("lifecycle hook");
	assert say(4).includes("'bare'") && say(4).includes("no fields");
	assert say(5).includes("'maybeWords'") && say(5).includes("Vec<string | null>");
	assert say(6).includes("'refWords'") && say(6).includes("ref Vec<string>") && say(6).includes("take a Span");
	assert say(7).includes("'later'") && say(7).includes("Promise of a Vec") && say(7).includes("not async");
	assert say(8).includes("'visit'") && say(8).includes("parameter 1 of parameter 'cb'") && say(8).includes("call the callback once per element");
}

test "manifest: a Span parameter is borrowed when read-only and shared when writable, and a Span result is refused" {
	const src = `
export function total(xs: Readonly<Span<float32>>): float32 { return 0; }
export function fill(xs: Span<int32>): void {}
export function names(xs: Span<string>): void {}
export function view(xs: Readonly<Span<int32>>): Readonly<Span<int32>> { return xs; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["total", "fill", "names", "view"]), ["total", "fill", "names", "view"]);
	assert m.functions.length == 2;
	assert m.functions[0].params[0].kind == BoundaryKind.Span && m.functions[0].params[0].mode == BoundaryMode.Borrowed && m.functions[0].params[0].element == BoundaryKind.F32;
	assert m.functions[1].params[0].mode == BoundaryMode.Shared && m.functions[1].params[0].element == BoundaryKind.I32;
	assert m.errors.length == 2, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'names'") && m.errors[0].message.includes("Span");
	assert m.errors[1].message.includes("'view'") && m.errors[1].message.includes("the result") && m.errors[1].message.includes("return a Vec");
}

const OVERLOADED = `
export function twice(x: int32): int32 { return x * 2; }
export function twice(x: uint8): uint8 { return x + x; }
export function twice(x: string): string { return x + x; }
export function total(a: int32, b: int32): int32 { return a + b; }
export function total(a: int32, b: int32, c: int32): int32 { return a + b + c; }
export function solo(x: int32): int32 { return x; }
`;

test "manifest: each overload is its own boundary function named by its index, a lone function keeps its plain symbol" {
	const names = ["twice", "twice", "twice", "total", "total", "solo"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(OVERLOADED, ["twice", "total", "solo"]), names);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const symbols: string[] = [];
	for (const f of m.functions) symbols.push(f.exportSymbol);
	assert symbols.join(",") == "msb_calc_score_twice_u0,msb_calc_score_twice_u1,msb_calc_score_twice_u2,msb_calc_score_total_u0,msb_calc_score_total_u1,msb_calc_score_solo", symbols.join(",");
	assert m.functions[0].overloadIndex == 0 && m.functions[2].overloadIndex == 2 && m.functions[4].overloadIndex == 1 && m.functions[5].overloadIndex == 0;
	assert m.functions[0].params[0].kind == BoundaryKind.I32 && m.functions[1].params[0].kind == BoundaryKind.U8 && m.functions[2].params[0].kind == BoundaryKind.String;
	assert m.functions[3].params.length == 2 && m.functions[4].params.length == 3;
}

test "manifest: two overloads with the same boundary types are refused naming both indices" {
	const src = `
struct P { v: float64; }
struct Q { v: float64; }
export function same(p: P): int32 { return 0; }
export function same(q: Q): int32 { return 1; }
export function spans(xs: Span<int32>): void {}
export function spans(xs: Readonly<Span<int32>>): void {}
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["same", "spans"]), ["same", "same", "spans", "spans"]);
	assert m.errors.length == 2, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'same'") && m.errors[0].message.includes("overloads 0 and 1") && m.errors[0].message.includes("same boundary types");
	assert m.errors[1].message.includes("'spans'") && m.errors[1].message.includes("overloads 0 and 1");
}

test "manifest: an overload whose indexed symbol equals another export's symbol is refused" {
	const src = `
export function pair(a: int32): int32 { return a; }
export function pair(a: float64): float64 { return a; }
export function pair_u1(a: int32): int32 { return a; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["pair", "pair_u1"]), ["pair", "pair", "pair_u1"]);
	assert m.errors.length == 1, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("msb_calc_score_pair_u1") && m.errors[0].message.includes("rename");
}

test "manifest: a set that holds an overload signature is refused by name" {
	const src = `
export function sig(x: int32): int32;
export function sig(x: string): string;
export function sig(x: int32 | string): int32 | string { return x; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["sig"]), ["sig"]);
	assert m.functions.length == 0;
	assert m.errors.length == 1, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'sig'") && m.errors[0].message.includes("has overload signatures");
}

test "manifest: @wasm on every overload of a set is accepted, on only some of them it is refused" {
	const all = `
@wasm
export function mark(x: int32): int32 { return x; }
@wasm
export function mark(x: float64): float64 { return x; }
`;
	const ok = manifestFor(MODULE, ENTRY, exportsOf(all, ["mark"]), ["mark", "mark"]);
	assert ok.errors.length == 0, ok.errors.map((e) => e.message).join("; ");
	assert ok.functions.length == 2;
	const some = `
@wasm
export function mark(x: int32): int32 { return x; }
export function mark(x: float64): float64 { return x; }
`;
	const bad = manifestFor(MODULE, ENTRY, exportsOf(some, ["mark"]), ["mark"]);
	assert bad.errors.length == 1, bad.errors.map((e) => e.message).join("; ");
	assert bad.errors[0].message.includes("@wasm is on 1 of its 2 overloads");
}

test "manifest: a nullable scalar, string, Vec and struct cross with the nullable flag" {
	const src = `
struct Pos { x: int32; y: int32 | null; }
struct Item { id: int32; note: string | null; score: float64 | null; ok: boolean | null; at: Pos; }
export function orMinus(a: int32 | null, b?: int64): int32 | null { return a; }
export function echoU32(n: uint32 | null): uint32 | null { return n; }
export function greet(s: string | null): string | null { return s; }
export function head(xs: Vec<int32> | null): Vec<float32> | null { return null; }
export function bump(i: Item | null): Item | null { return i; }
export function replay(cb: (n: int32 | null, s: string | null, k: float64) => void): void {}
`;
	const names = ["orMinus", "echoU32", "greet", "head", "bump", "replay"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const o = m.functions[0];
	assert o.params[0].kind == BoundaryKind.I32 && o.params[0].nullable;
	assert o.params[1].kind == BoundaryKind.I64 && o.params[1].nullable;
	assert o.result == BoundaryKind.I32 && o.resultNullable;
	const u = m.functions[1];
	assert u.params[0].kind == BoundaryKind.U32 && u.params[0].nullable && u.result == BoundaryKind.U32 && u.resultNullable;
	assert m.functions[2].params[0].kind == BoundaryKind.String && m.functions[2].params[0].nullable && m.functions[2].resultNullable;
	const h = m.functions[3];
	assert h.params[0].kind == BoundaryKind.Vec && h.params[0].nullable && h.params[0].element == BoundaryKind.I32;
	assert h.result == BoundaryKind.Vec && h.resultNullable && h.resultElement == BoundaryKind.F32;
	const b = m.functions[4];
	assert b.params[0].kind == BoundaryKind.Struct && b.params[0].nullable && b.resultNullable;
	const paths: string[] = [];
	const flags: string[] = [];
	for (const leaf of b.params[0].leaves) {
		paths.push(leaf.path.join("."));
		flags.push(leaf.nullable ? "n" : "-");
	}
	assert paths.join(",") == "id,note,score,ok,at.x,at.y";
	assert flags.join(",") == "-,n,n,n,-,n";
	assert b.params[0].leaves[3].kind == BoundaryKind.Bool && b.params[0].leaves[5].kind == BoundaryKind.I32;
	const r = m.functions[5].params[0].callback!;
	assert r.nullables.length == 3 && r.nullables[0] && r.nullables[1] && !r.nullables[2];
	assert r.signature == "v_iiisd";
	assert !m.functions[5].params[0].nullable;
}

test "manifest: a plain value is not nullable" {
	const m = manifestFor(MODULE, ENTRY, exportsOf(CALC, ["add64", "name"]), ["add64", "name"]);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	assert !m.functions[0].params[0].nullable && !m.functions[0].resultNullable;
	assert !m.functions[1].params[0].nullable && !m.functions[1].resultNullable;
}

test "manifest: a callback returns a string with the result letter s, and a nullable result adds a leading wire for its presence cell" {
	const src = `
export function nameBy(cb: (n: int32) => string): string { return cb(1); }
export function maybeBy(cb: (n: int32) => string | null): int32 { return 0; }
export function pickBy(cb: (x: int32) => int32 | null): int32 { return 0; }
`;
	const names = ["nameBy", "maybeBy", "pickBy"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 3 && m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const named = m.functions[0].params[0].callback!;
	assert named.result == BoundaryKind.String && named.signature == "s_i" && named.resultNullable != true;
	const maybe = m.functions[1].params[0].callback!;
	assert maybe.result == BoundaryKind.String && maybe.signature == "s_ii" && maybe.resultNullable == true;
	const pick = m.functions[2].params[0].callback!;
	assert pick.result == BoundaryKind.I32 && pick.signature == "i_ii" && pick.resultNullable == true;
}

test "manifest: a nullable struct result of a callback, a nullable struct field and a Vec of nullable elements are refused naming the type" {
	const src = `
struct Inner { n: int32; }
struct Holds { inner: Inner | null; }
export function pick(cb: (x: int32) => Inner | null): int32 { return 0; }
export function holds(h: Holds): int32 { return 0; }
export function items(xs: Vec<int32 | null>): int32 { return 0; }
`;
	const names = ["pick", "holds", "items"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 0;
	assert m.errors.length == 3, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'pick'") && m.errors[0].message.includes("the result of parameter 'cb'") && m.errors[0].message.includes("Inner | null") && m.errors[0].message.includes("each but void also nullable");
	assert m.errors[1].message.includes("'holds'") && m.errors[1].message.includes("field 'inner'") && m.errors[1].message.includes("Inner | null") && m.errors[1].message.includes("nullable struct field");
	assert m.errors[2].message.includes("'items'") && m.errors[2].message.includes("Vec");
}

test "manifest: a nullable class stays refused, because only value types carry a presence flag" {
	const src = `
class Box { v: int32 = 0; }
export function maybeBox(b: Box | null): int32 { return 0; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["maybeBox"]), ["maybeBox"]);
	assert m.functions.length == 0;
	assert m.errors.length == 1, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'maybeBox'") && m.errors[0].message.includes("parameter 'b'") && m.errors[0].message.includes("Box");
}

test "manifest: two parameters whose wasm names collide are refused, a Some, Ptr or Len suffix included" {
	const src = `
export function clash(x: int32 | null, xSome: int32): int32 { return 0; }
export function clashStr(s: string, sPtr: int32): int32 { return 0; }
export function fine(x: int32 | null, y: int32 | null): int32 { return 0; }
`;
	const names = ["clash", "clashStr", "fine"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 1 && m.functions[0].name == "fine";
	assert m.errors.length == 2, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'clash'") && m.errors[0].message.includes("'xSome'");
	assert m.errors[1].message.includes("'clashStr'") && m.errors[1].message.includes("'sPtr'");
}

test "manifest: a function that takes a Span, writable or read-only, and a callback is refused at its name" {
	const src = `
export function mapInto(xs: Span<int32>, cb: (x: int32) => int32): void {}
export function viewThen(n: int32, xs: Readonly<Span<float32>>, cb: (at: int32) => void): void {}
export function spanOnly(xs: Span<int32>): void {}
export function callbackOnly(cb: (xs: Span<int32>) => void): void {}
`;
	const names = ["mapInto", "viewThen", "spanOnly", "callbackOnly"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 2 && m.functions[0].name == "spanOnly" && m.functions[1].name == "callbackOnly";
	assert m.errors.length == 2, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].code == "span-and-callback" && m.errors[0].message.includes("'mapInto'") && m.errors[0].message.includes("pass a Vec");
	assert m.errors[1].code == "span-and-callback" && m.errors[1].message.includes("'viewThen'");
}

test "manifest: a callback only called, here or by a direct callee, is borrowed; any other use keeps it" {
	const src = `
class Listener { visit: (x: int32) => void = (x: int32): void => {}; }
let owner: Listener | null = null;
let saved: (x: int32) => void = (x: int32): void => {};
const all: ((x: int32) => void)[] = [];
function callIt(f: (x: int32) => void): void { f(1); }
function remember(f: (x: int32) => void): void { all.push(f); }
function again(f: (x: int32) => void, n: int32): void { if (n > 0) again(f, n - 1); else f(n); }
export function calls(cb: (x: int32) => void): void { cb(1); callIt(cb); again(cb, 2); }
export function stores(cb: (x: int32) => void): void { saved = cb; }
export function helper(cb: (x: int32) => void): void { remember(cb); }
export function field(cb: (x: int32) => void): void { const l = new Listener(); l.visit = cb; owner = l; }
export function local(cb: (x: int32) => void): void { const fs: ((x: int32) => void)[] = []; fs.push(cb); }
export function captures(cb: (x: int32) => void): void { saved = (x: int32): void => cb(x); }
`;
	const names = ["calls", "stores", "helper", "field", "local", "captures"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const modes = m.functions.map((f) => f.params[0].mode);
	assert modes[0] == BoundaryMode.Borrowed && m.functions[0].params[0].keptLabel == null;
	for (let i = 1; i < modes.length; i += 1) assert modes[i] == BoundaryMode.Kept, names[i];
	assert m.functions[1].params[0].keptLabel == "callback 'cb' kept by stores at calc/core.ms:10";
}

const HANDLE = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
`;

test "manifest: a class or a hook struct crossing points at Handle<T>" {
	const src = HANDLE + `
export class Counter { n: int32 = 0; }
struct Owned { n: int32; }
function onDestroy(this o: Owned): void {}
export function makeClass(): Counter { return new Counter(); }
export function takeOwned(o: Owned): int32 { return 0; }
`;
	const names = ["makeClass", "takeOwned"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 0;
	assert errorFor(m.errors, "makeClass").includes("Counter has no JS/wasm boundary form: it crosses as Handle<Counter>");
	assert errorFor(m.errors, "takeOwned").includes("Owned has no JS/wasm boundary form: it crosses as Handle<Owned>");
}

test "manifest: a Handle<T> of an exported class crosses with no error as a parameter and a result" {
	const src = HANDLE + `
export class Counter { n: int32 = 0; }
export function open(): Handle<Counter> { return null as unknown as Handle<Counter>; }
export function use(h: Handle<Counter>): int32 { return 0; }
`;
	const names = ["open", "use"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["Counter", ...names]), names);
	assert m.errors.length == 0;
	assert m.functions.length == 2;
}

test "manifest: a nullable Handle, a Handle callback parameter or result and an unexported target are refused by name" {
	const src = HANDLE + `
export class Counter { n: int32 = 0; }
class Hidden { n: int32 = 0; }
export function maybe(h: Handle<Counter> | null): int32 { return 0; }
export function cbParam(cb: (h: Handle<Counter>) => void): int32 { return 0; }
export function cbResult(cb: () => Handle<Counter>): int32 { return 0; }
export function hidden(h: Handle<Hidden>): int32 { return 0; }
`;
	const names = ["maybe", "cbParam", "cbResult", "hidden"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["Counter", ...names]), names);
	assert m.functions.length == 0;
	assert errorFor(m.errors, "maybe").includes("nullable Handle<T> is not supported");
	assert errorFor(m.errors, "cbParam").includes("Handle<T> as a callback parameter or result is not supported");
	assert errorFor(m.errors, "cbResult").includes("Handle<T> as a callback parameter or result is not supported");
	assert errorFor(m.errors, "hidden").includes("Handle<Hidden>: Hidden must be exported to cross");
}

test "manifest: a Handle of a scalar, an array or a struct is refused with what T may be" {
	const src = HANDLE + `
export struct Spot { x: int32; }
export function scalar(h: Handle<int32>): int32 { return 0; }
export function items(): Handle<int32[]> { return null as unknown as Handle<int32[]>; }
export function spot(h: Handle<Spot>): int32 { return 0; }
`;
	const names = ["scalar", "items", "spot"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 0;
	assert errorFor(m.errors, "scalar").includes("Handle<int32>: T must be an exported class, as in Handle<Counter>");
	assert errorFor(m.errors, "items").includes("T must be an exported class,");
	assert errorFor(m.errors, "spot").includes("Handle<Spot>: T must be an exported class,");
}

test "manifest: a Handle of an exported class is recorded as a placed handle target" {
	const src = HANDLE + `
export class Counter { n: int32 = 0; }
export function open(): Handle<Counter> { return null as unknown as Handle<Counter>; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["Counter", "open"]), ["open"]);
	assert m.handles.length == 1 && m.handles[0].name == "Counter";
}

test "manifest: a Handle parameter and result carry the target name, and the result carries its declaration site label" {
	const src = HANDLE + `
export class Counter { n: int32 = 0; }
export function open(): Handle<Counter> { return null as unknown as Handle<Counter>; }
export function use(h: Handle<Counter>): int32 { return 0; }
`;
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["Counter", "open", "use"]), ["open", "use"]);
	assert m.functions.length == 2;
	const open = m.functions[0];
	assert open.result == BoundaryKind.Handle && open.resultHandle == "Counter" && open.resultNullable == false;
	assert open.resultLabel == "Handle<Counter> created at calc/core.ms:" + 6, open.resultLabel;
	const use = m.functions[1];
	assert use.params[0].kind == BoundaryKind.Handle && use.params[0].handle == "Counter";
	assert use.resultHandle == null && use.resultLabel == "";
}

const VEC_BOX = HANDLE + `
@builtin("FfiVecBox")
export class VecBox<T> { items: Vec<T> = []; }
export function make(): Handle<VecBox<float32>> { return null as unknown as Handle<VecBox<float32>>; }
export function sum(h: Handle<VecBox<int32>>): int32 { return 0; }
export function strings(h: Handle<VecBox<string>>): int32 { return 0; }
export function flags(h: Handle<VecBox<boolean>>): int32 { return 0; }
export function plain(h: Handle<Vec<float32>>): int32 { return 0; }
`;

test "manifest: a Handle of a VecBox of a scalar crosses unexported and carries its element kind" {
	const names = ["make", "sum"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(VEC_BOX, names), names);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const make = m.functions[0];
	assert make.resultHandle == "VecBox<float32>" && make.resultElement == BoundaryKind.F32;
	assert make.resultLabel == "Handle<VecBox<float32>> created at calc/core.ms:" + 7, make.resultLabel;
	const sum = m.functions[1];
	assert sum.params[0].handle == "VecBox<int32>" && sum.params[0].element == BoundaryKind.I32;
}

test "manifest: a Handle of a VecBox of a non-scalar, a bool or a bare Vec keeps the target refusal" {
	const names = ["strings", "flags", "plain"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(VEC_BOX, names), names);
	assert m.functions.length == 0;
	for (const n of names) {
		assert errorFor(m.errors, n).includes("T must be an exported class, as in Handle<Counter>"), n;
	}
}

test "manifest: a TS typed array result crosses as a copy of its class, and a typed array parameter, field or subclass result refuses with its way out" {
	const src = `
class Tagged extends Float32Array {}
struct Keep { a: Float32Array; n: int32; }
export function f32(n: int32): Float32Array { return new Float32Array(n); }
export function clamped(n: int32): Uint8ClampedArray { return new Uint8ClampedArray(n); }
export function maybeI32(n: int32): Int32Array | null { return null; }
export function takesF32(a: Float32Array): int32 { return 0; }
export function fieldF32(k: Keep): int32 { return 0; }
export function sub(n: int32): Tagged { return null as unknown as Tagged; }
`;
	const names = ["f32", "clamped", "maybeI32", "takesF32", "fieldF32", "sub"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, names), names);
	assert m.functions.length == 3, m.errors.map((e) => e.message).join("; ");
	const f = m.functions[0];
	assert f.result == BoundaryKind.Typed && f.resultClass == "Float32Array" && f.resultElement == BoundaryKind.F32 && !f.resultNullable;
	assert m.functions[1].resultClass == "Uint8ClampedArray" && m.functions[1].resultElement == BoundaryKind.U8;
	assert m.functions[2].result == BoundaryKind.Typed && m.functions[2].resultClass == "Int32Array" && m.functions[2].resultNullable;
	assert errorFor(m.errors, "takesF32").includes("parameter 'a' has type 'Float32Array', and a typed array parameter does not cross, because the callee would write a copy: take a Span<float32>, lent for the call and written back, or a Readonly<Span<float32>>");
	assert errorFor(m.errors, "fieldF32").includes("a struct field cannot hold a typed array: return it from its own @wasm function");
	assert errorFor(m.errors, "sub").includes("only the TS typed array classes cross as a result, not a class that extends one: return a copy made with the class it extends, as in Float32Array.from(x)");
}

const MODES = `
export enum Level { Low = 1, High = 2 }
export struct Pin { at: int32; label: string; }
struct Hidden { n: int32; }
export function scalars(ref b: boolean, out n: int64, ref f: float32 | null): void { n = 0; }
export function texts(ref s: string, out l: Level, ref p: Pin, out q: Pin | null): void { l = Level.Low; q = null; }
export function sinks(sink s: string, sink xs: Vec<int32>, sink p: Pin, sink n: int32): void {}
export function vecRef(ref xs: Vec<int32>): void {}
export function vecOut(out xs: Vec<int32>): void { xs = []; }
export function spanRef(ref xs: Span<int32>): void {}
export function hidden(ref h: Hidden): void {}
export function cbParamRef(cb: (ref x: int32) => void): void {}
export function cbParamOut(cb: (out x: int32) => void): void {}
export function cbParamSink(cb: (sink s: string) => void): void {}
export function refAndCb(ref n: int32, cb: (x: int32) => void): void {}
`;

test "manifest: a ref or out parameter of a copied kind crosses as that kind written back, and a sink parameter as the plain copy" {
	const names = ["scalars", "texts", "sinks"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(MODES, [...names, "Level", "Pin"]), names);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const sc = m.functions[0].params;
	assert sc[0].kind == BoundaryKind.Bool && sc[0].mode == BoundaryMode.Ref;
	assert sc[1].kind == BoundaryKind.I64 && sc[1].mode == BoundaryMode.Out;
	assert sc[2].kind == BoundaryKind.F32 && sc[2].nullable && sc[2].mode == BoundaryMode.Ref;
	const tx = m.functions[1].params;
	assert tx[0].kind == BoundaryKind.String && tx[0].mode == BoundaryMode.Ref;
	assert tx[1].enumOf!.name == "Level" && tx[1].mode == BoundaryMode.Out;
	assert tx[2].kind == BoundaryKind.Struct && tx[2].structName == "Pin" && tx[2].leaves.length == 2;
	assert tx[3].kind == BoundaryKind.Struct && tx[3].nullable && tx[3].mode == BoundaryMode.Out;
	for (const p of m.functions[2].params) assert p.mode == BoundaryMode.Copied && p.structName == null;
	assert m.functions[2].params[0].kind == BoundaryKind.String && m.functions[2].params[1].kind == BoundaryKind.Vec;
}

test "manifest: a mode with no boundary form, a callback's own mode and a ref beside a callback are refused naming the mode" {
	const names = ["vecRef", "vecOut", "spanRef", "hidden", "cbParamRef", "cbParamOut", "cbParamSink", "refAndCb"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(MODES, names), names);
	assert m.functions.length == 0;
	assert m.errors.length == names.length, m.errors.map((e) => e.message).join("; ");
	assert errorFor(m.errors, "vecRef").includes("parameter 'xs' is 'ref Vec<int32>', and a Vec crosses the boundary only as a copy for the call: take a Span to write its elements in place, or return the new Vec");
	assert errorFor(m.errors, "vecOut").includes("parameter 'xs' is 'out Vec<int32>', and a Vec crosses");
	assert errorFor(m.errors, "spanRef").includes("parameter 'xs' is 'ref Span<int32>', and a Span is lent for the call, a writable one written back after it: drop 'ref'");
	assert errorFor(m.errors, "hidden").includes("parameter 'h' is 'ref Hidden': Hidden must be exported by this module to be written back across the boundary: export it, or re-export it with export { Hidden }");
	assert errorFor(m.errors, "cbParamRef").includes("parameter 1 of parameter 'cb' is 'ref int32', and a callback crossing the boundary cannot write a variable of its wasm caller: drop 'ref' and return the value from the callback");
	assert errorFor(m.errors, "cbParamOut").includes("parameter 1 of parameter 'cb' is 'out int32', and a callback crossing");
	assert errorFor(m.errors, "cbParamSink").includes("parameter 1 of parameter 'cb' is 'sink string', and a callback crossing the boundary takes its parameters as copies, so it has nothing to take ownership of: drop 'sink'");
	assert errorFor(m.errors, "refAndCb").includes("it takes the ref parameter 'n' and a callback, and the callback runs JS while wasm holds the copy of 'n'");
	for (const e of m.errors) assert !e.message.includes("which has no JS/wasm boundary form"), e.message;
}

test "manifest: a value JS copies from a wasm initializer is a const with a boundary form" {
	const src = `
export const scale: int32 = 2;
export let total: int32 = 0;
export const pair: [int32, int32] = [1, 2];
`;
	const info = exportsOf(src, ["scale", "total", "pair"]);
	const at = makeLoc(3, 1);
	const copy = (name: string, i: int32, mutable: boolean): InitCopy => ({
		name,
		target: info[i].name,
		type: info[i].sym.symbolType,
		mutable,
		at,
	});
	const m = initFunctions(MODULE, ENTRY, [
		copy("msbInit0", 0, false),
		{ name: "msbInit1", target: "seen", type: null, mutable: true, at },
		copy("msbInit2", 1, true),
		copy("msbInit3", 2, false),
	]);
	assert m.functions.map((f) => `${f.exportSymbol}:${f.result}`).join(",")
		== `msb_calc_score_msbInit0:${BoundaryKind.I32},msb_calc_score_msbInit1:${BoundaryKind.Void}`;
	assert m.errors.length == 2, m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("'total'") && m.errors[0].message.includes("is mutable");
	assert m.errors[1].message.includes("'pair'") && m.errors[1].message.includes("has type");
}

const HELD = `
extern class Bag {}
class Box { v: int32 = 0; }
export struct Pair { n: int32; b: Bag; }
export function touch(b: Bag): Bag { return b; }
export function pick(a: Bag | null, n: int32): Bag | null { return a; }
export function each(see: (b: Bag) => Bag | null): void {}
export function keep(sink b: Bag): void {}
export function swap(ref b: Bag): void {}
export function paired(p: Pair): int32 { return 0; }
export function boxed(b: Box): int32 { return 0; }
export function plain(n: int32): int32 { return n; }
export function plain(b: Bag): int32 { return 0; }
`;

function heldBag(t: Type): string | null {
	return t.sym != null && t.sym!.name == "Bag" ? "Bag" : null;
}

test "manifest: an extern class declared for JS only crosses an exported function and its callback as the object itself" {
	const names = ["touch", "pick", "each", "keep", "plain"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(HELD, names), names, heldBag);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	const touch = m.functions[0];
	assert touch.params[0].kind == BoundaryKind.Object && touch.params[0].object == "Bag" && !touch.params[0].nullable;
	assert touch.result == BoundaryKind.Object && touch.resultClass == "Bag" && !touch.resultNullable;
	const pick = m.functions[1];
	assert pick.params[0].kind == BoundaryKind.Object && pick.params[0].nullable;
	assert pick.result == BoundaryKind.Object && pick.resultNullable;
	const cb = m.functions[2].params[0].callback!;
	assert cb.objects![0] == "Bag" && cb.resultObject == "Bag" && cb.resultNullable == true && cb.signature == "i_ii";
	assert m.functions[3].params[0].kind == BoundaryKind.Object;
	assert m.functions[4].params[0].kind == BoundaryKind.I32 && m.functions[5].params[0].kind == BoundaryKind.Object;
}

test "manifest: a JS object is refused where the boundary makes a copy or writes back, and a class of the program still names Handle" {
	const names = ["swap", "paired", "boxed"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(HELD, ["Pair", ...names]), names, heldBag);
	assert m.functions.length == 0;
	assert errorFor(m.errors, "swap").includes("is 'ref Bag', and a JS object crosses as itself");
	assert errorFor(m.errors, "paired").includes("field 'b' of parameter 'p' has type 'Bag'") && errorFor(m.errors, "paired").includes("which a JS object is not: pass it as a separate parameter");
	assert errorFor(m.errors, "boxed").includes("it crosses as Handle<Box>");
	const without = manifestFor(MODULE, ENTRY, exportsOf(HELD, ["touch"]), ["touch"]);
	assert without.functions.length == 0 && without.errors.length == 2;
}


const KEPT_DECLS = `
@builtin("JsFunction")
export struct JsFunction<F> {}
export enum Mode { Off, On }
extern class Bag {}
type Tick = (n: int32) => void;
type Owner = JsFunction<Tick>;
extern function jsOn(name: string, f: JsFunction<(n: int32) => void>): void;
extern function jsMix(f: JsFunction<(n: int32) => void>, g: (s: string) => void, h: JsFunction<(s: string) => void>): void;
extern function jsShapes(f: JsFunction<(m: Mode, s: string | null, b: Bag) => string | null>): void;
extern function jsAlias(f: JsFunction<Tick>): void;
extern function jsVia(f: Owner): void;
extern function jsAfter(f: JsFunction<(n: int32) => void>): Promise<int32>;
`;

function callShapeOf(source: string, name: string): JsCallShape {
	const ctx = checkSource(source);
	if (ctx == null) throw new Error("internal: test source did not check");
	const sym = lookupSymbol(ctx.table, name);
	if (sym == null) throw new Error("internal: test source lacks " + name);
	return jsCallShape(MODULE, ENTRY, sym!, makeLoc(3, 1), heldBag, source.includes("export enum Mode") ? exportsIn(ctx, ["Mode"]) : []);
}

function keptCallback(source: string, name: string): BoundaryCallback {
	const shape = callShapeOf(source, name);
	if (shape.callback == null) {
		console.log(`${name} was refused: ` + shape.errors.map((e) => e.message).join("; "));
		throw new Error(`${name} was refused`);
	}
	return shape.callback!;
}

function keptRefusal(extra: string, name: string): BoundaryRefusal {
	const shape = callShapeOf(KEPT_DECLS + extra, name);
	if (shape.callback != null || shape.errors.length != 1) throw new Error("expected one refusal: " + shape.errors.map((e) => e.message).join("; "));
	return shape.errors[0];
}

test "manifest: a JsFunction parameter of a JS call is a kept closure with its own shape, beside a lent one" {
	const alone = callShapeOf(KEPT_DECLS, "jsOn");
	assert alone.errors.length == 0, alone.errors.map((e) => e.message).join("; ");
	const cb = alone.callback!;
	assert cb.params.length == 2 && cb.params[1] == BoundaryKind.I32 && cb.nullables[1] == false && cb.signature == "v_si";
	assert cb.closures != null && cb.closures![0] == null && cb.closures![1] != null;
	assert cb.keptClosures != null && cb.keptClosures!.join(",") == "false,true";
	assert !closureKept(cb, 0) && closureKept(cb, 1);
	assert cb.closureNames![1] == "f";
	const inner = cb.closures![1]!;
	assert inner.signature == "v_i" && closureKeyOf(inner) == "Void_I32";
	const mixed = keptCallback(KEPT_DECLS, "jsMix");
	assert mixed.signature == "v_iii";
	assert mixed.keptClosures!.join(",") == "true,false,true";
	assert closureKept(mixed, 0) && !closureKept(mixed, 1) && closureKept(mixed, 2);
	assert closureKeyOf(mixed.closures![1]!) == "Void_String" && closureKeyOf(mixed.closures![2]!) == "Void_String";
	const after = callShapeOf(KEPT_DECLS, "jsAfter");
	assert after.errors.length == 0 && closureKept(after.callback!, 0) && after.callback!.resultAwaited == true, after.errors.map((e) => e.message).join("; ");
}

test "manifest: a kept closure is found through an alias of the function, an alias of the owner and the lent closure keeps its record" {
	for (const name of ["jsAlias", "jsVia"]) {
		const cb = keptCallback(KEPT_DECLS, name);
		assert closureKept(cb, 0) && cb.signature == "v_i" && closureKeyOf(cb.closures![0]!) == "Void_I32", name;
	}
	const lent = keptCallback(KEPT_DECLS + "extern function jsLent(f: (n: int32) => void): void;", "jsLent");
	assert lent.keptClosures != null && !closureKept(lent, 0) && lent.closures![0] != null;
}

test "manifest: a kept closure carries enum, object and nullable string parameters as the lent closure does" {
	const cb = keptCallback(KEPT_DECLS, "jsShapes");
	const inner = cb.closures![0]!;
	assert closureKept(cb, 0);
	assert inner.enums[0] != null && inner.enums[0]!.name == "Mode" && inner.params[0] == BoundaryKind.U8;
	assert inner.nullables.join(",") == "false,true,false" && inner.params[1] == BoundaryKind.String;
	assert inner.objects != null && inner.objects![2] == "Bag" && inner.resultNullable == true && inner.result == BoundaryKind.String;
}

test "manifest: a kept closure's trampoline has its own symbol per call site and the lent trampoline's signature" {
	const cb = keptCallback(KEPT_DECLS, "jsOn");
	assert keptSymbolOf(3, 1) == "msb_fnk_3_1";
	const f = closureFunctionOf(cb.closures![1]!, "msbFnK3_1", "f", true, keptSymbolOf(3, 1));
	assert f.exportSymbol == "msb_fnk_3_1" && f.name == "msbFnK3_1";
	assert f.params.length == 2 && f.params[0].name == "id" && f.params[0].kind == BoundaryKind.I32;
	assert f.params[1].name == "argument 1 of closure 'f'" && f.params[1].kind == BoundaryKind.I32 && f.result == BoundaryKind.Void;
	const lent = closureFunctionOf(cb.closures![1]!, "msbFn", null, true);
	assert lent.exportSymbol == "msb_fn_Void_I32";
}

test "manifest: a member, a constructor and a static taking a JsFunction record a kept closure" {
	const ctx = checkSource(KEPT_DECLS + "class Btn {}");
	if (ctx == null) throw new Error("internal: test source did not check");
	const owner = lookupSymbol(ctx.table, "Btn")!.symbolType!;
	const owned = lookupSymbol(ctx.table, "jsOn")!.symbolType!.typeChildren[1];
	const at = makeLoc(3, 1);
	const held = (t: Type): string | null => t.sym != null && t.sym!.name == "Btn" ? "Btn" : null;
	const through = (t: Type): JsCallShape => jsCallShapeOf(MODULE, ENTRY, "Btn.on", t, false, at, held);
	const member = through(createFunction([owner, owned], ["this", "f"], null));
	const made = through(createFunction([owned], ["f"], owner));
	const stat = through(createFunction([owned], ["f"], null));
	for (const shape of [member, made, stat]) {
		assert shape.errors.length == 0, shape.errors.map((e) => e.message).join("; ");
		assert shape.callback!.keptClosures!.includes(true);
	}
	assert closureKept(member.callback!, 1) && closureKept(made.callback!, 0) && closureKept(stat.callback!, 0);
}

test "manifest: a JsFunction a JS call cannot receive is refused by name with the fix" {
	const where = "parameter 1 of this JS function, which wasm-placed code calls, has type";
	const nulled = keptRefusal("extern function jsNull(f: JsFunction<(a: int32, b: string) => void> | null): void;", "jsNull");
	assert nulled.code == "jsfunction-null", nulled.message;
	assert nulled.message.endsWith(`${where} 'JsFunction<function> | null', and a function wasm owns for JS cannot be null: pass the owner, or declare a second extern function without it`), nulled.message;
	const asKeyNull = keptRefusal("type K = JsFunction<(a: int32, b: string) => void>;\nextern function jsKNull(f: K | null): void;", "jsKNull");
	assert asKeyNull.code == "jsfunction-null";
	const returned = keptRefusal("extern function jsGet(): JsFunction<(n: int32) => void>;", "jsGet");
	const NEVER = "and a JsFunction is handed to a JS function and never comes back: JS owns the functions it makes, so take the function as a parameter, or return a value it computes";
	assert returned.code == "jsfunction-result";
	assert returned.message.endsWith(`the result of this JS function, which wasm-placed code calls, has type 'JsFunction<function>', ${NEVER}`), returned.message;
	const promised = keptRefusal("extern function jsLater(): Promise<JsFunction<(n: int32) => void>>;", "jsLater");
	assert promised.code == "jsfunction-result" && promised.message.endsWith(NEVER), promised.message;
	const asyncInner = keptRefusal("extern function jsAsync(f: JsFunction<(n: int32) => Promise<void>>): void;", "jsAsync");
	assert asyncInner.code == "closure-async";
	assert asyncInner.message.endsWith("closure parameter 1 of this JS function, which wasm-placed code calls, is async, and a function a JS function keeps returns void, bool, integer, float or string, each but void also nullable: the owner returns before the Promise settles: return void, bool, integer, float or string, each but void also nullable"), asyncInner.message;
	const wide = keptRefusal("extern function jsWide(f: JsFunction<(s: Span<int32>) => void>): void;", "jsWide");
	assert wide.code == "callback-param" && wide.message.includes("and a function a JS function keeps takes only bool, integer, float and string parameters"), wide.message;
	assert !wide.message.includes("lent") && !wide.message.includes("borrowed");
	const modeled = keptRefusal("extern function jsRef(f: JsFunction<(ref n: int32) => void>): void;", "jsRef");
	assert modeled.code == "callback-param-mode" && modeled.message.includes("and a function a JS function keeps cannot write a variable of its wasm caller"), modeled.message;
	const handled = keptRefusal("@builtin(\"FfiHandle\")\nexport struct Handle<T> { ptr: Ptr<void>; }\nexport class Counter { n: int32 = 0; }\nextern function jsHandle(f: JsFunction<(h: Handle<Counter>) => void>): void;", "jsHandle");
	assert handled.code == "handle-callback";
}

test "manifest: a JsFunction inside a closure signature or a callback of an exported function is refused by its own code" {
	const NESTED = "and a function a JS function keeps cannot take a JsFunction, which only a JS function receives as a parameter of its own: declare the extern function with the JsFunction parameter and pass the owner there";
	const inKept = keptRefusal("extern function jsIn(f: JsFunction<(g: JsFunction<(n: int32) => void>) => void>): void;", "jsIn");
	assert inKept.code == "jsfunction-callback-param" && inKept.message.includes(`parameter 1 of closure parameter 1 of this JS function, which wasm-placed code calls, has type 'JsFunction<function>', ${NESTED}`), inKept.message;
	const inLent = keptRefusal("extern function jsInLent(f: (g: JsFunction<(n: int32) => void>) => void): void;", "jsInLent");
	assert inLent.code == "jsfunction-callback-param" && inLent.message.includes("and a closure lent to a JS function cannot take a JsFunction"), inLent.message;
	const src = KEPT_DECLS + "export function viaCb(cb: (f: JsFunction<(n: int32) => void>) => void): void {}";
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["viaCb"]), ["viaCb"]);
	assert m.functions.length == 0 && m.errors.length == 1 && m.errors[0].code == "jsfunction-callback-param", m.errors.map((e) => e.message).join("; ");
	assert m.errors[0].message.includes("and a callback crossing the boundary cannot take a JsFunction"), m.errors[0].message;
}

test "manifest: an exported function, a struct field or a nullable one taking or returning a JsFunction is refused" {
	const src = KEPT_DECLS + `
export struct Carries { f: JsFunction<(n: int32) => void>; n: int32; }
export function takes(f: JsFunction<(n: int32) => void>): void {}
export function takesAlias(f: Owner): void {}
export function takesNull(f: JsFunction<(a: int32, b: string) => void> | null): void {}
export function gives(): JsFunction<(n: int32) => void> { throw new Error("never"); }
export function carries(c: Carries): int32 { return 0; }
`;
	const names = ["takes", "takesAlias", "takesNull", "gives", "carries"];
	const m = manifestFor(MODULE, ENTRY, exportsOf(src, ["Carries", ...names]), names);
	assert m.functions.length == 0 && m.errors.length == 5, m.errors.map((e) => e.message).join("; ");
	for (const e of m.errors) assert e.code == "jsfunction-export", e.message;
	const WHY = "and a JsFunction is made by wasm code and handed to a JS function; it is not a parameter or result of an exported function: pass the function it wraps, borrowed for the call, or keep the owner in the wasm half";
	assert errorFor(m.errors, "takes").endsWith(`parameter 'f' has type 'JsFunction<function>', ${WHY}`), errorFor(m.errors, "takes");
	assert errorFor(m.errors, "gives").endsWith(`the result has type 'JsFunction<function>', ${WHY}`), errorFor(m.errors, "gives");
	assert errorFor(m.errors, "carries").includes("field 'f' of parameter 'c' has type") && errorFor(m.errors, "carries").endsWith(WHY);
	assert !errorFor(m.errors, "takesAlias").includes("borrowed for the call, so it cannot be");
}

test "manifest: a Handle refusal of a JS function's callback reads as one sentence" {
	const src = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
export class Counter { n: int32 = 0; }
extern function jsHandle(f: (h: Handle<Counter>) => void): void;
`;
	const shape = callShapeOf(src, "jsHandle");
	assert shape.errors.length == 1 && shape.errors[0].code == "handle-callback";
	assert shape.errors[0].message.endsWith("parameter 1 of closure parameter 1 of this JS function, which wasm-placed code calls, has type 'Handle<Counter>', and Handle<T> as a callback parameter or result is not supported: pass the values it holds as parameters, or return them"), shape.errors[0].message;
	assert !shape.errors[0].message.includes(",:");
}

test "manifest: one kept closure record gives the wasm half and the JS half the same trampoline and free" {
	const cb = keptCallback(KEPT_DECLS, "jsOn");
	const entry = wasmEntrySource([], (p: string) => "./calc", [cb]);
	assert entry.exportedFunctions.includes("_" + keptSymbolOf(0, 1)), entry.exportedFunctions.join(" ");
	assert entry.jsLibrary.includes("msb_fn_free") && entry.jsLibrary.includes(".unfn(a0)"), entry.jsLibrary;
	const m = manifestFor(MODULE, ENTRY, [], []);
	const js = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [{ modulePath: MODULE, name: "jsOn", exported: false, native: "jsOn(#, #)", callback: cb }] });
	const text = js.prelude + js.modules.map((mod) => mod.code).join("");
	assert text.includes("__msbMod._" + keptSymbolOf(0, 1) + "("), "the JS half calls no " + keptSymbolOf(0, 1);
	assert text.includes("unfn(id) {") && text.includes("__msb.fn(");
}

const KEPT_HELD = `
@builtin("JsFunction")
export struct JsFunction<F> {}
class Btn {}
extern function take(f: JsFunction<(n: int32) => void>): void;
`;

function heldPlan(access: HeldAccess): JsCallPlan {
	const ctx = checkSource(KEPT_HELD);
	if (ctx == null) throw new Error("internal: test source did not check");
	const cls = lookupSymbol(ctx.table, "Btn")!;
	const take = lookupSymbol(ctx.table, "take")!;
	const finder: JsObjectFinder = {
		classOf: (t: Type): string | null => t.sym == cls ? "Btn" : null,
		heldOf: (sym: Symbol): JsObjectClass | null => sym == cls ? { modulePath: "/p/dom.jms", name: "Btn", exported: true, sym } : null,
		found: [],
	};
	const field = access == HeldAccess.Get || access == HeldAccess.Set;
	const use: HeldUse = {
		cls,
		access,
		property: "f",
		method: field ? null : take,
		valueType: field ? take.symbolType!.typeChildren[0] : null,
		file: "/p/m.ms",
		at: makeLoc(3, 1),
	};
	return planJsCalls([], "/p/m.ms", (modulePath: string): Result<string[], string> => Result.ok([]), finder.classOf, (modulePath: string): ExportedSymInfo[] => [], [use], finder);
}

test "a held class's member, constructor and static taking a JsFunction are JS calls with a kept closure" {
	for (const access of [HeldAccess.Call, HeldAccess.New, HeldAccess.Static]) {
		const plan = heldPlan(access);
		assert plan.errors.length == 0, plan.errors.map((e) => e.message).join("; ");
		assert plan.calls.length == 1 && plan.calls[0].callback.keptClosures!.includes(true), `${access}`;
	}
}

test "a field write of a JsFunction is refused and says how to pass it" {
	const plan = heldPlan(HeldAccess.Set);
	assert plan.calls.length == 0 && plan.errors.length == 1;
	assert plan.errors[0].code == "js-object-member";
	assert plan.errors[0].message == "'Btn.f' cannot cross the JS/wasm boundary: it stores a JsFunction in a JS field, which is not supported yet: declare an extern method that takes it until field writes are designed", plan.errors[0].message;
}

test "a field read of a JsFunction is refused as a function JS made" {
	const plan = heldPlan(HeldAccess.Get);
	assert plan.calls.length == 0 && plan.errors.length == 1;
	assert plan.errors[0].code == "jsfunction-result", plan.errors[0].message;
	assert plan.errors[0].message.includes("the result of this JS function, which wasm-placed code calls, has type 'JsFunction<") && plan.errors[0].message.includes("and a JsFunction is handed to a JS function and never comes back"), plan.errors[0].message;
}

test "manifest: an unexported enum in a JS function's closure is refused in one sentence naming the fix" {
	const src = "@builtin(\"JsFunction\")\nexport struct JsFunction<F> {}\nenum Hidden { A, B }\nextern function jsHidden(f: JsFunction<(h: Hidden) => void>): void;";
	const shape = callShapeOf(src, "jsHidden");
	assert shape.errors.length == 1 && shape.errors[0].code == "enum-unexported", shape.errors.map((e) => e.message).join("; ");
	assert shape.errors[0].message.endsWith("parameter 1 of closure parameter 1 of this JS function, which wasm-placed code calls: Hidden must be exported by this module to cross: export it, or re-export it with export { Hidden }"), shape.errors[0].message;
}

const ERRORS = `
export class ParseError extends Error {
	code: int32;
	hint: string | null;
	constructor(m: string, code: int32) { super(m); this.code = code; this.hint = null; }
}
export class WrapError extends ParseError {
	cause: Error | null;
	inner: Error;
	ratio: float64;
	constructor(m: string, cause: Error | null, inner: Error) { super(m, 1); this.cause = cause; this.inner = inner; this.ratio = 0; }
}
export class Tag { id: int32 = 0; }
export class TaggedError extends Error { tag: Tag; constructor(m: string, tag: Tag) { super(m); this.tag = tag; } }
export class HiddenError extends Error { private secret: int32 = 1; constructor(m: string) { super(m); } }
export class Plain { n: int32 = 0; }
export function fail(): int32 { return 1; }
`;

function errorManifest(names: string[], placed: string[]): Manifest {
	const ctx = checkSource(ERRORS);
	if (ctx == null) throw new Error("internal: test source did not check");
	return manifestFor(MODULE, ENTRY, exportsIn(ctx, names), placed, null, stdSymbol(ctx, "Error"));
}

function errorNames(m: Manifest): string {
	return (m.errorClasses ?? []).map((c) => c.name).join(",");
}

test "manifest: an exported Error subclass is collected with its inherited and own fields, deepest classes last" {
	const m = errorManifest(["ParseError", "WrapError", "fail"], ["fail"]);
	assert m.errors.length == 0, m.errors.map((e) => e.message).join("; ");
	assert errorNames(m) == "ParseError,WrapError", errorNames(m);
	const parse = m.errorClasses![0];
	assert parse.depth == 1;
	assert parse.leaves.map((l) => l.path.join(".")).join(",") == "message,name,code,hint";
	assert parse.leaves[3].nullable && parse.leaves[3].kind == BoundaryKind.String;
	const wrap = m.errorClasses![1];
	assert wrap.depth == 2;
	assert wrap.leaves.map((l) => l.path.join(".")).join(",") == "message,name,code,hint,cause,inner,ratio";
	assert wrap.leaves[4].error == true && wrap.leaves[4].nullable;
	assert wrap.leaves[5].error == true && !wrap.leaves[5].nullable;
}

test "manifest: a class that does not extend Error and a module without a placed function collect nothing" {
	const m = errorManifest(["Plain", "fail"], ["fail"]);
	assert errorNames(m) == "" && m.errors.length == 0;
	const none = errorManifest(["ParseError", "fail"], []);
	assert errorNames(none) == "";
}

test "manifest: an Error subclass with a class-typed field, a private field or a hook is refused where it is declared" {
	const tagged = errorManifest(["TaggedError", "Tag", "fail"], ["fail"]);
	assert tagged.errors.length == 1;
	assert tagged.errors[0].message.includes("field 'tag' of error class 'TaggedError' has type 'Tag', and an error class carries a field of class type only as a std Error"), tagged.errors[0].message;
	const hidden = errorManifest(["HiddenError", "fail"], ["fail"]);
	assert hidden.errors.length == 1;
	assert hidden.errors[0].message.includes("field 'secret' of error class 'HiddenError' is not public, and an error crosses as a copy of its public fields"), hidden.errors[0].message;
}
