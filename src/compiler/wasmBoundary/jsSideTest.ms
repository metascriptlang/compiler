import { ExtensionRegistry, buildExportInfo, ExportedSymInfo, CheckerContext } from "../../checker/context";
import { lookupSymbol } from "../../checker/symbol";
import { checkSource } from "../../test/handoff/helpers";
import { BoundaryKind } from "./boundaryKinds";
import { BoundaryCallback, BoundaryEnum, BoundaryFunction, BoundaryMode, HeldAccess, Manifest, MemberAccess, copiesArgsIn, manifestFor } from "./manifest";
import { JsBindings, jsBindings } from "./jsSide";
import { JsCall } from "./jsCalls";
import { wasmEntrySource } from "./wasmSide";
import { ensureDir, writeFile } from "std/fs";
import { execFileResult } from "std/process";

const SOURCE = `
struct Point { x: float64; y: float64; }
struct Label { at: Point; text: string; count: int32; }
export function tag(l: Label): Label { return l; }
export function mid(p: Point): Point { return p; }
export function scale(xs: Vec<float32>, k: float32): Vec<uint16> { const out: Vec<uint16> = []; return out; }
export function total(xs: Readonly<Span<float32>>): float32 { return 0; }
export function fill(xs: Span<boolean>, at: int32): void {}
export function add64(a: int64, b: int64): int64 { return a + b; }
export function mul64u(a: uint64, b: uint64): uint64 { return a * b; }
export function evaluate(value: int32, cb: (x: int32) => int32): int32 { return cb(value) + 1; }
export function isEven(x: uint8): boolean { return x % 2 == 0; }
export function flip(b: boolean): boolean { return !b; }
export function wide(x: uint32): uint32 { return x; }
export function visit(n: int32, cb: (x: int32, y: float64) => void): void { cb(n, 1.5); }
export function pick(f: (a: boolean, b: uint32) => boolean): void { f(true, 1); }
export function twice(s: string): string { return s + s; }
export function banner(): string { return "banner"; }
export function mixed(s: string, xs: Vec<float32>): int32 { return s.length; }
export function both(a: string, n: int32, b: string): int32 { return a.length + n + b.length; }
export function sumBy(n: int32, cb: (xs: Readonly<Span<float32>>) => float32): float32 { return 0; }
export function edit(cb: (xs: Span<boolean>, at: int32) => void): void {}
export function drain(cb: (x: int64, y: float32) => int64): int64 { return cb(1, 2); }
export function noArg(cb: () => void): void { cb(); }
export function onByte(cb: (x: uint8, y: int32) => void): void { cb(1, 2); }
export function judge(cb: (x: int32) => boolean): void { cb(1); }
export function nameBy(cb: (n: int32) => string): string { return cb(1); }
export function tagBy(cb: (xs: Span<int32>) => string): string { return ""; }
export function flagBy(cb: (bs: Span<boolean>) => string): string { return ""; }
export function pickBy(cb: (x: int32) => int32 | null): int32 { return 0; }
export function wideBy(cb: (x: int32) => int64 | null): int32 { return 0; }
export function maybeBy(cb: (n: int32) => string | null): int32 { return 0; }
export function maybeTagBy(cb: (xs: Span<int32>) => string | null): int32 { return 0; }
export function patch(cb: (xs: Span<int32>) => int32): int32 { return 0; }
export function stamp(s: string, xs: Span<int32>): int32 { return 0; }
export function cut(xs: Span<int32>): Vec<int32> { const out: Vec<int32> = []; return out; }
export function swap(a: Span<int32>, b: Span<int32>): void {}
export function overlay(dst: Span<int32>, src: Readonly<Span<int32>>): void {}
export function peekBoth(a: Readonly<Span<int32>>, b: Readonly<Span<int32>>): int32 { return 0; }
export function flipAll(all: Vec<boolean>, part: Span<boolean>): int32 { return 0; }
export function smearBy(cb: (dst: Span<float64>, src: Readonly<Span<float64>>) => void): void {}
export function lookBoth(cb: (a: Readonly<Span<int32>>, b: Readonly<Span<int32>>) => void): void {}
export function flipBy(cb: (all: Readonly<Span<boolean>>, part: Span<boolean>) => int32): int32 { return 0; }
export function mixBy(cb: (bs: Span<boolean>, xs: Span<float32>, cs: Readonly<Span<boolean>>) => void): void {}
export function bump(x: int32): int32 { return x + 1; }
export function bump(x: float64): float64 { return x + 0.5; }
export function rampF(n: int32): Float32Array { return new Float32Array(n); }
`;

const NULLABLE = `
struct Pos { x: int32; y: int32 | null; }
export function near(p: Pos): Pos | null { return p; }
struct Item { id: int32; note: string | null; score: float64 | null; ok: boolean | null; at: Pos; }
export function orMinus(a: int32 | null): int32 { return a ?? -1; }
export function sumBig(a: int64 | null, b?: int64): int64 { return 0; }
export function echoU32(n: uint32 | null): uint32 | null { return n; }
export function halve(x: float64): float64 | null { return x; }
export function parity(n: uint8): boolean | null { return null; }
export function greet(s: string | null): string | null { return s; }
export function headOr(xs: Vec<int32> | null): int32 { return 0; }
export function headBoth(xs: Vec<int32> | null, ys: Span<int32>): int32 { return 0; }
export function upTo(n: int32): Vec<float32> | null { return null; }
export function bump(i: Item | null): Item | null { return i; }
export function replay(cb: (n: int32 | null, s: string | null) => void): void {}
export function replayBig(cb: (f: boolean | null, b: int64 | null) => void): void {}
export function maybeBytes(n: int32): Uint8ClampedArray | null { return null; }
`;

const HANDLES = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
export class Counter { n: int32 = 0; }
export function open(start: int32): Handle<Counter> { return null as unknown as Handle<Counter>; }
export function bump(h: Handle<Counter>, by: int32): int32 { return by; }
export function peek(h: Handle<Counter>): int32 { return 0; }
export function bumpThen(h: Handle<Counter>, cb: () => void): int32 { cb(); return 0; }
`;

function manifestFrom(source: string, names: string[], also: string[] = []): Manifest {
	const ctx = checkSource(source);
	if (ctx == null) throw new Error("internal: test source did not check");
	const exps: ExportedSymInfo[] = [];
	for (const n of [...also, ...names]) {
		const sym = lookupSymbol(ctx.table, n);
		if (sym == null) throw new Error("internal: test source lacks " + n);
		exps.push(buildExportInfo(sym!, null as unknown as ExtensionRegistry, "/p/calc.ms", null as unknown as CheckerContext));
	}
	const m = manifestFor("/p/calc.ms", "/p/app.ms", exps, names);
	if (m.errors.length > 0) throw new Error("internal: " + m.errors.map((e) => e.message).join("; "));
	return m;
}

const ROWS = `
export enum Tone { Soft, Loud }
export struct Pos { x: int32; y: int32 | null; }
export struct Tag { name: string; n: int32; tone: Tone; at: Pos; note: string | null; }
export function names(ws: Vec<string>, k: int32): Vec<string> { return ws; }
export function maybeNames(ws: Vec<string> | null): Vec<string> | null { return ws; }
export function tags(ts: Vec<Tag>): Vec<Tag> { return ts; }
export function eat(sink ts: Vec<Tag>): int32 { return 0; }
`;
const ROW_NAMES = ["names", "maybeNames", "tags", "eat"];
const ROW_TYPES = ["Tone", "Pos", "Tag"];

function rowsBindings(checked: boolean = false) {
	return jsBindings(manifestFrom(ROWS, ROW_NAMES, ROW_TYPES), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => checked });
}

function manifestOf(names: string[]): Manifest {
	return manifestFrom(SOURCE, names);
}

function bindingsWith(names: string[], bundleNameOf: (f: BoundaryFunction) => string, checked: boolean = false) {
	return jsBindings(manifestOf(names), "./app.wasm.mjs", bundleNameOf, { checked: (name) => checked });
}

function textOf(b: JsBindings): string {
	const awaited = b.prelude.indexOf("\n", b.prelude.indexOf("let __msbTop = ")) + 1;
	const bound = b.prelude.slice(awaited, b.prelude.indexOf("__msbMod._MsMain();"));
	return bound + b.modules.map((m) => m.code).join("");
}

function bindingsFor(names: string[], checked: boolean = false) {
	return bindingsWith(names, (f) => "bundled_" + f.name, checked);
}

function nullableBindings(names: string[]) {
	return jsBindings(manifestFrom(NULLABLE, names), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
}

test "js side: 64-bit and bool and narrow results are coerced at the boundary" {
	const code = textOf(bindingsFor(["add64", "mul64u", "isEven", "flip", "wide"]));
	assert code.includes("function bundled_add64(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\ttry { v = __msbMod._msb_calc_add64(a0, a1); } catch (e) { throw __msb.die(e); }\n\tif (__msb.dirty) __msb.leave();\n\treturn v;\n}");
	assert code.includes("v = __msbMod._msb_calc_mul64u(a0, a1);") && code.includes("return BigInt.asUintN(64, v);");
	assert code.includes("v = __msbMod._msb_calc_isEven(a0);") && code.includes("return v !== 0;");
	assert code.includes("v = __msbMod._msb_calc_flip((a0 ? 1 : 0));") && code.includes("return v !== 0;");
	assert code.includes("v = __msbMod._msb_calc_wide(a0);") && code.includes("return v >>> 0;");
}

test "js side: a callback is pushed before the call, adapted per kind and popped in finally" {
	const code = textOf(bindingsFor(["evaluate", "visit", "pick"]));
	assert code.includes("function bundled_evaluate(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst id1 = __msb.push(a1);\n\ttry {\n\t\tlet v;\n\t\ttry { v = __msbMod._msb_calc_evaluate(a0, id1); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn v;\n\t} finally {\n\t\t__msb.pop(id1);\n\t}\n}");
	assert code.includes("const id1 = __msb.push(a1);\n\ttry {\n\t\ttry { __msbMod._msb_calc_visit(a0, id1); }");
	assert code.includes("const id0 = __msb.push((x0, x1) => (a0(x0 !== 0, x1 >>> 0) ? 1 : 0));");
}

const KEPT = `
let saved: (x: int32) => void = (x: int32): void => {};
export function listen(cb: (x: int32) => void): void { saved = cb; }
export function once(cb: (x: int32) => void): void { cb(1); }
export function sum(xs: Span<int32>): int32 { return xs.length as int32; }
`;

test "js side: a kept callback is tagged for the leak report and popped here only when wasm never received it" {
	const b = jsBindings(manifestFrom(KEPT, ["listen", "once", "sum"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
	const code = textOf(b);
	assert code.includes("const id0 = __msb.push(a0, \"callback 'cb' kept by listen at calc.ms:3\");\n\tlet sent = false;\n\ttry {\n\t\tsent = true;");
	assert code.includes("} finally {\n\t\tif (!sent) __msb.pop(id0);\n\t}");
	assert code.includes("const id0 = __msb.push(a0);") && code.includes("\t\t__msb.pop(id0);");
	assert code.includes("const span = __msb.span; __msb.span = \"sum\";") && code.includes("__msb.span = span;");
	assert b.prelude.includes("push(f, t) {") && b.prelude.includes("tags[s] = t;");
	assert b.prelude.includes("if (this.span !== null) throw new Error(\"a kept callback was called while '\" + this.span + \"' holds a copy of its Span");
	assert b.prelude.includes("out.push(\"msb leak: \" + tags[s] + \" never released\");");
	assert b.prelude.includes("process.on(\"exit\"");
	const lent = jsBindings(manifestFrom(KEPT, ["once", "sum"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
	assert !lent.prelude.includes("tags") && !lent.prelude.includes("this.span") && !textOf(lent).includes("__msb.span");
	assert !lent.prelude.includes("process.on(\"exit\"");
}

test "js side: a callback whose adapter would only forward its arguments is pushed as the user function" {
	assert textOf(bindingsFor(["drain"])).includes("const id0 = __msb.push(a0);");
	assert textOf(bindingsFor(["noArg"])).includes("const id0 = __msb.push(a0);");
	assert !textOf(bindingsFor(["evaluate"])).includes("=> a1(x0)");
}

test "js side: a callback that converts a parameter or a result keeps its adapter" {
	assert textOf(bindingsFor(["onByte"])).includes("const id0 = __msb.push((x0, x1) => { a0(x0 & 255, x1); });");
	assert textOf(bindingsFor(["judge"])).includes("const id0 = __msb.push((x0) => (a0(x0) ? 1 : 0));");
	for (const n of ["onByte", "judge", "pick", "sumBy", "edit"]) {
		assert !textOf(bindingsFor([n])).includes("__msb.push(a");
	}
}

test "js side: a callback string result is encoded as an owned block after its views closed and its copies were written back" {
	assert textOf(bindingsFor(["nameBy"])).includes("const id0 = __msb.push((x0) => __msbEncOwned(a0(x0)));");
	const checked = textOf(bindingsFor(["nameBy"], true));
	assert checked.includes("__msb.push((x0) => __msbEncOwned(__msbType(a0(x0), \"string\", \"string\", \"nameBy\", \"result of callback 'cb'\")));");
	const viewed = textOf(bindingsFor(["tagBy"]));
	assert viewed.includes("(x0, x1) => { let r; __msb.lent += 1; try { const s0 = ");
	assert viewed.includes("const mb = __msbMod.HEAPU8.buffer; r = a0(s0); __msb.fresh(mb); } finally { __msb.lent -= 1; } return __msbEncOwned(r); }");
	const copied = textOf(bindingsFor(["flagBy"]));
	assert copied.includes("try { r = a0(s0); } finally { __msbCopyTo(");
	assert copied.includes("} finally { __msb.lent -= 1; } return __msbEncOwned(r); }");
}

test "js side: a nullable callback result writes its presence into the cell wasm named, after the value is on the wire" {
	const some = "__msbMod.HEAPU8[x0 >>> 0] = 1; return v; }";
	assert textOf(bindingsFor(["pickBy"])).includes("const id0 = __msb.push((x0, x1) => { const r = a0(x1); if (r == null) { __msbMod.HEAPU8[x0 >>> 0] = 0; return 0; } const v = r; " + some + ");");
	assert textOf(bindingsFor(["wideBy"])).includes("if (r == null) { __msbMod.HEAPU8[x0 >>> 0] = 0; return 0n; } const v = r; " + some);
	assert textOf(bindingsFor(["maybeBy"])).includes("return 0; } const v = __msbEncOwned(r); " + some);
	const checked = textOf(bindingsFor(["pickBy"], true));
	assert checked.includes("{ const r = a0(x1); if (r == null) {") && checked.includes("const v = __msbInt(r, \"number\", -2147483648, 2147483647, \"int32\", \"pickBy\", \"result of callback 'cb'\"); " + some);
	const viewed = textOf(bindingsFor(["maybeTagBy"]));
	assert viewed.includes("(x0, x1, x2) => { let r; __msb.lent += 1; try { const s0 = ");
	assert viewed.includes("r = a0(s0); __msb.fresh(mb); } finally { __msb.lent -= 1; } if (r == null) {") && viewed.includes("const v = __msbEncOwned(r); " + some);
}

test "js side: a wrapper without cleanup is a function expression after the scratch block and before _MsMain, one with cleanup stays a declaration in its module" {
	const b = bindingsFor(["add64", "both", "total"]);
	const awaited = b.prelude.indexOf("let __msbTop = __msbBase;\n");
	const bound = b.prelude.indexOf("const bundled_add64 = function bundled_add64(a0, a1) {\n");
	const viewed = b.prelude.indexOf("const bundled_total = function bundled_total(");
	const main = b.prelude.indexOf("__msbMod._MsMain();");
	assert awaited >= 0 && awaited < bound && bound < main && awaited < viewed && viewed < main;
	assert b.prelude.includes("\treturn v;\n};\n");
	assert !b.modules[0].code.includes("bundled_add64") && !b.modules[0].code.includes("bundled_total(");
	assert b.modules[0].code.includes("function bundled_both(a0, a1, a2) {\n") && !b.prelude.includes("bundled_both");
}

test "js side: one prelude awaits the wasm module once, hands it its own registry, and a stale callback id throws" {
	const b = bindingsFor(["add64"]);
	assert b.modules.length == 1;
	assert b.modules[0].modulePath == "/p/calc.ms";
	assert b.prelude.includes('const __msbMod = await (await import("./app.wasm.mjs")).default({ msb: __msb });\nconst __msbBase = 0;\nconst __msbEnd = 0;\nlet __msbTop = 0;\nconst bundled_add64 = ');
	assert b.prelude.includes('\n};\n__msbMod._MsMain();\n');
	assert !b.prelude.includes("globalThis.__msb");
	assert b.prelude.includes('throw new Error("callback used after its call returned");');
	assert b.prelude.indexOf("const __msb = ") < b.prelude.indexOf("default({ msb: __msb })");
}

test "js side: callback ids are generation-tagged slots of a dense table with a free list" {
	const p = bindingsFor(["add64"]).prelude;
	assert !p.includes("const held = new Map()");
	assert !p.includes("...a");
	assert p.includes("\t\t\tlet s = free.pop();\n\t\t\tif (s === undefined) {\n\t\t\t\tif (vals.length >= 65536) throw new RangeError(\"boundary table full: 65536 live entries\");\n");
	assert p.includes("\t\t\tvals[s] = f;\n\t\t\treturn (gens[s] << 16) | s;\n");
	assert p.includes("\t\t\tgens[s] = (gens[s] + 1) & 32767;\n\t\t\tfree.push(s);\n");
	assert p.includes("\t\t\tif (vals[s] === undefined || gens[s] !== id >>> 16) throw new Error(\"boundary entry released twice\");\n");
	assert p.includes("\t\tcb(id) {\n\t\t\tconst s = id & 65535;\n\t\t\tif (vals[s] === undefined || gens[s] !== id >>> 16) throw new Error(\"callback used after its call returned\");\n\t\t\treturn vals[s];\n\t\t},\n");
}

test "js side: a string parameter is encoded as a payload that wasm adopts, and freed here only when the call was never made" {
	const code = textOf(bindingsFor(["both"]));
	assert code.includes("function bundled_both(a0, a1, a2) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet e0, e0n, e2, e2n, sent = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\te0 = __msbEncOwned(a0); e0n = __msbLen;\n\t\te2 = __msbEncOwned(a2); e2n = __msbLen;\n\t\tsent = true;\n\t\tlet v;\n\t\ttry { v = __msbMod._msb_calc_both(e0, e0n, a1, e2, e2n); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn v;\n\t} finally {\n\t\t__msbTop = mark;\n\t\tif (e0 && !sent) __msbMod._free(e0);\n\t\tif (e2 && !sent) __msbMod._free(e2);\n\t}\n}");
}

test "js side: a Vec beside a string is a payload wasm adopts like the string, freed here only when the call was never made" {
	const code = textOf(bindingsFor(["mixed"]));
	assert code.includes("function bundled_mixed(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\tlet e0, e0n, e1, e1n, sent = false;\n\tlet thrown = null, failed = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\te0 = __msbEncOwned(a0); e0n = __msbLen;\n\t\te1 = __msbCopyInOwned(a1, 0, a1.length, Float32Array); e1n = __msbLen;\n\t\tsent = true;\n\t\ttry { v = __msbMod._msb_calc_mixed(e0, e0n, e1, e1n); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t} catch (e) { thrown = e; failed = true; }\n\t__msbTop = mark;\n\tif (e0 && !sent) __msbMod._free(e0);\n\tif (e1 && !sent) __msbMod._free(e1);\n\tif (failed) throw thrown;\n\treturn v;\n}");
}

test "js side: copied arguments are bump-allocated from the scratch block, and only a heap pointer is freed" {
	const p = bindingsFor(["twice"]).prelude;
	assert p.includes("function __msbAlloc(n) {\n\tconst room = __msbEnd - __msbTop;\n\tif (n <= room) {\n\t\tconst a = n + 15 & -16;\n\t\tif (a <= room) {\n\t\t\tconst q = __msbTop;\n\t\t\t__msbTop = q + a;\n\t\t\treturn q;\n\t\t}\n\t}\n\treturn __msbHeapAlloc(n);\n}");
	assert p.includes("function __msbHeapAlloc(n) {\n\tconst p = n > 4294967295 ? 0 : __msbMod._malloc(n);");
	assert p.includes("function __msbFree(p) {\n\tif (p < __msbBase || p >= __msbEnd) __msbMod._free(p);\n}");
	assert !textOf(bindingsFor(["total", "fill"])).includes("__msbMod._free");
}

test "js side: the scratch block is reserved once right after the module is awaited, and only when a wrapper copies arguments in" {
	const used = bindingsFor(["scale"]).prelude;
	assert used.includes("({ msb: __msb });\nconst __msbBase = __msbMod._malloc(16384);\nconst __msbEnd = __msbBase === 0 ? 0 : __msbBase + 16384;\nlet __msbTop = __msbBase;\n");
	assert used.split("__msbMod._malloc(16384)").length == 2;
	for (const name of ["both", "twice", "tag", "total", "fill"]) assert bindingsFor([name]).prelude.includes("__msbMod._malloc(16384)");
	const none = bindingsFor(["add64", "evaluate", "sumBy"]);
	assert none.prelude.includes("({ msb: __msb });\nconst __msbBase = 0;\nconst __msbEnd = 0;\nlet __msbTop = 0;\n");
	assert !none.prelude.includes("_malloc(16384)");
	assert !textOf(none).includes("__msbTop");
}

test "js side: a wrapper marks the scratch top before its first encode and resets it first in finally, even when a copy-back throws" {
	const code = textOf(bindingsFor(["tag", "scale", "fill"]));
	assert code.split("\tconst mark = __msbTop;\n\ttry {").length == 4;
	assert code.split("\t} finally {\n\t\t__msbTop = mark;\n").length == 2;
	assert code.split("\n\t__msbTop = mark;\n").length == 3;
	assert code.includes("\tlet e0_2, e0_2n, sent = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\te0_2 = __msbEncOwned(a0.text); e0_2n = __msbLen;");
}

const EVERY_FUNCTION = ["tag", "scale", "total", "fill", "add64", "mul64u", "evaluate", "isEven", "flip", "wide", "visit", "pick", "twice", "banner", "both", "sumBy", "edit", "patch", "stamp", "cut", "swap"];

test "js side: a wrapper takes a scratch mark exactly when its function copies an argument in, and the wasm half adopts a string or Vec block and never a Span block" {
	for (const name of EVERY_FUNCTION) {
		const m = manifestOf([name]);
		const wants = copiesArgsIn(m.functions[0]);
		const js = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
		const code = textOf(js);
		assert code.includes("const mark = __msbTop;") == wants;
		assert code.includes("__msbFree(") == (code.includes("__msbCopyIn(") || code.includes("__msbCopyInViews("));
		const adopts = code.includes("__msbEncOwned(") || code.includes("__msbCopyInOwned(");
		assert code.includes("__msbMod._free(") == adopts;
		assert js.prelude.includes("__msbMod._malloc(16384)") == wants;
		if (wants) {
			const e = wasmEntrySource(m.functions, (p: string) => "./calc");
			assert e.exportedFunctions.includes("_malloc");
			assert e.exportedFunctions.includes("_free");
			assert e.runtimeMethods.includes("HEAPU8");
			if (code.includes("__msbEncOwned(")) assert e.source.includes("msStringAdoptMalloced");
			if (code.includes("__msbCopyInOwned(")) assert e.source.includes("msbAdoptVec(out out, block as uint64, len as int64);");
		}
	}
}

test "js side: a string result is built by a taker pushed for the call, so a nested call keeps its own" {
	const b = bindingsFor(["twice"]);
	assert textOf(b).includes("function bundled_twice(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r;\n\tconst d = __msb.takes.push((p, n) => { r = __msbDec(p >>> 0, n); }) - 1;\n\tlet e0, e0n, sent = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\te0 = __msbEncOwned(a0); e0n = __msbLen;\n\t\tsent = true;\n\t\ttry { __msbMod._msb_calc_twice(e0, e0n); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn r;\n\t} finally {\n\t\t__msbTop = mark;\n\t\tif (e0 && !sent) __msbMod._free(e0);\n\t\tif (__msb.takes.length > d) __msb.takes.length = d;\n\t}\n}");
	assert !textOf(b).includes("msb_ret_len");
	assert !b.prelude.includes("msb_ret_len");
}

test "js side: a string result with no parameter still pushes its taker and pops it in finally" {
	const code = textOf(bindingsFor(["banner"]));
	assert code.includes("function bundled_banner() {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r;\n\tconst d = __msb.takes.push((p, n) => { r = __msbDec(p >>> 0, n); }) - 1;\n\ttry {\n\t\ttry { __msbMod._msb_calc_banner(); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn r;\n\t} finally {\n\t\tif (__msb.takes.length > d) __msb.takes.length = d;\n\t}\n}");
}

test "js side: the owned string encoder lays out a payload, cap then bytes then a NUL, from the heap allocator, and sends no block for an empty string" {
	const p = bindingsFor(["twice"]).prelude;
	assert p.includes("function __msbSeal(h, p, n) {\n\th[p] = n; h[p + 1] = n >>> 8; h[p + 2] = n >>> 16; h[p + 3] = n >>> 24;\n\th[p + 4] = 0; h[p + 5] = 0; h[p + 6] = 0; h[p + 7] = 0;\n\th[p + 8 + n] = 0;\n\t__msbLen = n;\n\treturn p;\n}");
	const enc = p.slice(p.indexOf("function __msbEncAt("), p.indexOf("function __msbDecLoop("));
	assert enc.includes("\tif (own && n === 0) { __msbLen = 0; return 0; }\n\tconst hd = own ? 8 : 0;\n");
	assert enc.includes("const p = __msbHeapAlloc(own ? n + 9 : n || 1);");
	assert enc.includes("h.subarray(p + hd, p + hd + n)");
	assert enc.includes("return own ? __msbSeal(h, p, n) : (__msbLen = n, p);");
	assert enc.includes("const p = __msbHeapAlloc(own ? cap + 9 : cap);\n\tconst h = __msbMod.HEAPU8;\n\tlet o = p + hd;");
	assert enc.includes("if (o - p - hd > cap) throw new Error(");
	assert enc.includes("return own ? __msbSeal(h, p, o - p - hd) : (__msbLen = o - p, p);");
	assert !enc.includes("__msbAlloc(");
	assert enc.includes("function __msbEnc(s) {\n\treturn __msbEncAt(s, false);\n}\nfunction __msbEncOwned(s) {\n\tconst n = s.length;\n\tif (n > 0 && n <= 24) {\n\t\tconst p = __msbHeapAlloc(n + 9);");
	assert enc.includes("\t\tif (k === n) return __msbSeal(h, p, n);\n\t\t__msbMod._free(p);\n\t}\n\treturn __msbEncAt(s, true);\n}");
	assert p.includes("function __msbCopyIn(a, off, n, T) {\n\t__msbInRange(a, off, n);\n\tconst p = __msbAlloc(");
}

test "js side: a callback string parameter arrives as pointer and length and is decoded" {
	const cb: BoundaryCallback = { params: [BoundaryKind.String, BoundaryKind.I32], nullables: [false, false], elements: [BoundaryKind.Void, BoundaryKind.Void], modes: [BoundaryMode.Copied, BoundaryMode.Copied], enums: [null, null], result: BoundaryKind.I32, resultEnum: null, signature: "i_si" };
	const m: Manifest = {
		functions: [{
			modulePath: "/p/calc.ms", moduleKey: "calc", name: "note", overloadIndex: 0, exportSymbol: "msb_calc_note",
			params: [{ name: "cb", kind: BoundaryKind.Callback, nullable: false, mode: BoundaryMode.Borrowed, callback: cb, leaves: [], element: BoundaryKind.Void, handle: null }],
			result: BoundaryKind.Void, resultNullable: false, resultLeaves: [], resultElement: BoundaryKind.Void, resultHandle: null, resultLabel: "", resultClass: "",
		}],
		errors: [],
		handles: [],
	};
	const code = textOf(jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false }));
	assert code.includes("const id0 = __msb.push((x0, x1, x2) => a0(__msbDec(x0, x1), x2));");
}

test "js side: a callback Span of numbers arrives as a view of wasm memory, a bool one as a copy that is copied back after the call even when the callback throws" {
	const code = textOf(bindingsFor(["sumBy", "edit"]));
	assert code.includes("const id1 = __msb.push((x0, x1) => { __msb.lent += 1; try { const s0 = { base: new Float32Array(__msbMod.HEAPU8.buffer, x0 >>> 0, x1), off: 0, len: x1 }; const mb = __msbMod.HEAPU8.buffer; const r = a1(s0); __msb.fresh(mb); return r; } finally { __msb.lent -= 1; } });");
	assert code.includes("const id0 = __msb.push((x0, x1, x2) => { __msb.lent += 1; try { const s0 = { base: __msbVecOut(x0 >>> 0, x1, Uint8Array, true), off: 0, len: x1 }; try { a0(s0, x2); } finally { __msbCopyTo(x0 >>> 0, s0.base, 0, x1, Uint8Array); } } finally { __msb.lent -= 1; } });");
}

test "js side: the prelude carries the string glue once and reads the heap fresh" {
	const p = bindingsFor(["twice"]).prelude;
	assert p.indexOf("function __msbEnc(s)") == p.lastIndexOf("function __msbEnc(s)");
	assert p.includes("function __msbDec(p, len)");
	assert p.includes("__msbMod.HEAPU8");
	assert !p.includes("wasmMemory");
}

test "js side: the string decoder is built with ignoreBOM" {
	const p = bindingsFor(["twice"]).prelude;
	assert p.includes("const __msbTd = new TextDecoder('utf-8', { ignoreBOM: true });");
	assert p.indexOf("new TextDecoder(") == p.lastIndexOf("new TextDecoder(");
}

test "js side: a long string decodes natively first and is scanned for a surrogate only when the result holds U+FFFD" {
	const p = bindingsFor(["twice"]).prelude;
	assert p.includes("const s = __msbTd.decode(h.subarray(p, e));");
	assert p.includes("if (s.indexOf(\"\\uFFFD\") < 0) return s;");
	assert p.includes("h[i] === 0xed");
	assert p.indexOf("const s = __msbTd.decode(h.subarray(p, e));") < p.indexOf("if (s.indexOf(\"\\uFFFD\") < 0) return s;");
	assert p.indexOf("if (s.indexOf(\"\\uFFFD\") < 0) return s;") < p.indexOf("h[i] === 0xed");
}

test "js side: a failed wasm allocation throws instead of writing at address 0" {
	const p = bindingsFor(["twice"]).prelude;
	assert p.includes("if (p === 0) throw new RangeError(");
	assert !p.includes("const p = __msbMod._malloc(n || 1);") && !p.includes("const p = __msbMod._malloc(n * 3);");
}

const GLUE_STUB = `const __msbBase = 0;
const __msbEnd = 0;
let __msbTop = 0;
const calls = [];
const heap = new Uint8Array(1 << 22);
let top = 16;
const __msbMod = {
	HEAPU8: heap,
	_malloc(n) {
		calls.push(n);
		if (n > heap.length - top) return 0;
		const p = top;
		top += n;
		return p;
	},
	_free() {},
};
`;

const GLUE_CHECKS = `
const ok = (c, m) => { if (!c) throw new Error(m); };
const u = (...c) => String.fromCharCode(...c);
const wtf8 = (s) => {
	let t = 0;
	for (const ch of s) { const c = ch.codePointAt(0); t += c < 128 ? 1 : c < 2048 ? 2 : c < 65536 ? 3 : 4; }
	return t;
};
const A = u(233), B = u(20013), C = u(0xd83d, 0xde00), HI = u(0xd83d), LO = u(0xde00);
const base = "a".repeat(5000);
const long = [A.repeat(5000), B.repeat(5000), C.repeat(5000), base + A, base + HI, base + C, base + LO + HI, (A + B + C + HI + "x" + LO).repeat(1000)];
for (const s of long) {
	const want = wtf8(s);
	calls.length = 0;
	const r = [__msbEnc(s), __msbLen];
	ok(calls.length === 1, "one allocation expected, got " + calls.length);
	ok(calls[0] === want, "allocated " + calls[0] + " bytes for " + want + " bytes of " + s.length + " units");
	ok(r[1] === want, "length " + r[1] + " expected " + want);
	ok(__msbDec(r[0], r[1]) === s, "round trip of " + s.length + " units");
}
const short = [A.repeat(10), C.repeat(10), HI, LO + HI, u(97, 0xd83d, 98)];
for (const s of short) {
	calls.length = 0;
	const r = [__msbEnc(s), __msbLen];
	ok(calls[0] <= 3 * s.length, "short string allocated " + calls[0] + " bytes for " + s.length + " units");
	ok(r[1] === wtf8(s), "short length " + r[1] + " expected " + wtf8(s));
	ok(__msbDec(r[0], r[1]) === s, "short round trip");
}
calls.length = 0;
ok((__msbEnc("abc"), __msbLen) === 3 && calls[0] === 3, "ascii allocates its length");
ok((__msbEnc(""), __msbLen) === 0 && calls[1] === 1, "empty ascii allocates one byte");
calls.length = 0;
for (const n of [4294967296, 4294967298]) {
	let e = null;
	try { __msbAlloc(n); } catch (x) { e = x; }
	ok(e instanceof RangeError, "a size of " + n + " must throw a RangeError");
}
ok(calls.length === 0, "_malloc was called with a size past 32 bits: " + calls);
ok(__msbAlloc(8) > 0, "a small allocation returns an address");
console.log("ok");
`;

test "js side: the string glue allocates the exact UTF-8 length of a long string and refuses a size past 32 bits" {
	const prelude = bindingsFor(["twice"]).prelude;
	const start = prelude.indexOf("const __msbTe");
	const end = prelude.indexOf("const __msbMod = await");
	assert start >= 0 && end > start;
	const dir = "out/jsSideGlue/";
	assert ensureDir(dir).ok;
	const file = dir + "glueAlloc.cjs";
	assert writeFile(file, GLUE_STUB + prelude.slice(start, end) + GLUE_CHECKS).ok;
	const r = execFileResult("node", [file]);
	if (!r.started) throw new Error("could not start node");
	if (r.exitCode != 0 || r.signal != 0) throw new Error("glue check failed: " + r.errorOutput + r.output);
	assert r.output.trim() == "ok";
}

test "js side: a struct result of scalar leaves is read from a slot the wrapper takes from the scratch arena" {
	const b = bindingsFor(["mid"]);
	const js = textOf(b);
	assert js.includes("\tlet rp;\n\tconst mark = __msbTop;\n\ttry {\n\t\trp = __msbAlloc(16);\n\t\ttry { __msbMod._msb_calc_mid(rp, a0.x, a0.y); } catch (e) { throw __msb.die(e); }\n");
	assert js.includes("\t\t{ const x0 = __msbMod.HEAPF64[(rp >> 3) + 0], x1 = __msbMod.HEAPF64[(rp >> 3) + 1]; r = { x: x0, y: x1 }; }\n\t\treturn r;\n");
	assert js.includes("\t\t__msbTop = mark;\n\t\tif (rp) __msbFree(rp);\n");
	assert !js.includes("takes.push");
	assert b.prelude.includes("const __msbBase = __msbMod._malloc(16384);");
	const maybe = textOf(nullableBindings(["near"]));
	assert maybe.includes("\t\ttry { v = __msbMod._msb_calc_near(rp, ");
	assert maybe.includes("if (v !== 0) { const x0 = __msbMod.HEAP32[(rp >> 2) + 0], x1 = __msbMod.HEAP32[(rp >> 2) + 2], x2 = __msbMod.HEAP32[(rp >> 2) + 4]; r = ");
	assert maybe.includes("\tlet r = null;\n");
}

test "js side: a struct is passed leaf by leaf and its result is built by a taker pushed for the call" {
	const js = textOf(bindingsFor(["tag"]));
	assert js.includes("e0_2 = __msbEncOwned(a0.text); e0_2n = __msbLen;");
	assert js.includes("__msbMod._msb_calc_tag(a0.at.x, a0.at.y, e0_2, e0_2n, a0.count);");
	assert js.includes("\tlet e0_2, e0_2n, sent = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\te0_2 = __msbEncOwned(a0.text); e0_2n = __msbLen;\n\t\tsent = true;\n\t\ttry { __msbMod._msb_calc_tag(a0.at.x, a0.at.y, e0_2, e0_2n, a0.count); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn r;\n\t} finally {\n\t\t__msbTop = mark;\n\t\tif (e0_2 && !sent) __msbMod._free(e0_2);\n\t\tif (__msb.takes.length > d) __msb.takes.length = d;\n\t}\n}");
	assert js.includes("const d = __msb.takes.push((x0, x1, x2, x3, x4) => { r = { at: { x: x0, y: x1 }, text: __msbDec(x2, x3), count: x4 }; }) - 1;");
	assert js.includes("if (__msb.takes.length > d) __msb.takes.length = d;");
	assert js.includes("return r;");
}

test "js side: a Vec is copied into a payload wasm adopts and its result copied out into an array" {
	const js = textOf(bindingsFor(["scale"]));
	assert js.includes("e0 = __msbCopyInOwned(a0, 0, a0.length, Float32Array); e0n = __msbLen;");
	assert js.includes("__msbMod._msb_calc_scale(e0, e0n, a1);");
	assert js.includes("(p, n) => { r = __msbVecOut(p >>> 0, n, Uint16Array, false); }");
	assert js.includes("if (e0 && !sent) __msbMod._free(e0);");
	assert js.includes("\tlet e0, e0n, sent = false;\n\tlet thrown = null, failed = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\te0 = __msbCopyInOwned(a0, 0, a0.length, Float32Array); e0n = __msbLen;\n\t\tsent = true;\n\t\ttry { __msbMod._msb_calc_scale(e0, e0n, a1); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t} catch (e) { thrown = e; failed = true; }\n\t__msbTop = mark;\n\tif (e0 && !sent) __msbMod._free(e0);\n\tif (__msb.takes.length > d) __msb.takes.length = d;\n\tif (failed) throw thrown;\n\treturn r;\n}");
	assert bindingsFor(["scale"]).prelude.includes("function __msbVecOut(p, n, T, bool) {");
}

test "js side: a Span is copied in for the call, and a writable one is copied back before the copy is freed" {
	const read = textOf(bindingsFor(["total"]));
	assert read.includes("e0 = __msbCopyIn(a0.base, a0.off, a0.len, Float32Array); e0n = __msbLen;");
	assert read.includes("v = __msbMod._msb_calc_total(e0, e0n);") && read.includes("return v;");
	assert !read.includes("__msbCopyBack");
	const write = textOf(bindingsFor(["fill"]));
	assert write.includes("\tconst mark = __msbTop;\n\ttry {");
	assert write.includes("\t__msbTop = mark;\n");
	assert write.includes("__msbFree(e0);");
	assert !write.includes("._free(");
	assert write.includes("\t\tran = true;\n\t\ttry { __msbMod._msb_calc_fill(e0, e0n, a1); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t} catch (e) { thrown = e; failed = true; }\n\tif (ran) {\n\t\tconst bad0 = __msbRangeErr(a0.base, a0.off, a0.len);\n\t\tif (bad0 === null) __msbCopyBack(e0, a0.base, a0.off, a0.len, Uint8Array, true);\n\t\telse { thrown = bad0; failed = true; }\n\t}\n\t__msbTop = mark;\n\tif (e0) __msbFree(e0);\n\tif (failed) throw thrown;\n");
	assert bindingsFor(["fill"]).prelude.includes("function __msbCopyBack(p, a, off, n, T, bool) {");
}

test "js side: a callback's writable Span of numbers is written in place, so nothing is copied back after it returns or throws" {
	const b = bindingsFor(["patch"]);
	assert textOf(b).includes("const id0 = __msb.push((x0, x1) => { __msb.lent += 1; try { const s0 = { base: new Int32Array(__msbMod.HEAPU8.buffer, x0 >>> 0, x1), off: 0, len: x1 }; const mb = __msbMod.HEAPU8.buffer; const r = a0(s0); __msb.fresh(mb); return r; } finally { __msb.lent -= 1; } });");
	assert !textOf(b).includes("__msbCopyTo");
	assert !textOf(b).includes("__msbVecOut");
}

test "js side: the copy-back of a Span runs only once every argument is encoded, so a failed encode writes nothing back" {
	const code = textOf(bindingsFor(["stamp"]));
	assert code.includes("\t\te1 = __msbCopyIn(a1.base, a1.off, a1.len, Int32Array); e1n = __msbLen;\n\t\tsent = true;\n\t\tran = true;\n\t\ttry { v = __msbMod._msb_calc_stamp(e0, e0n, e1, e1n); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t} catch (e) { thrown = e; failed = true; }\n\tif (ran) {\n\t\tconst bad0 = __msbRangeErr(a1.base, a1.off, a1.len);\n\t\tif (bad0 === null) __msbCopyBack(e1, a1.base, a1.off, a1.len, Int32Array, false);\n\t\telse { thrown = bad0; failed = true; }\n\t}\n\t__msbTop = mark;\n\tif (e0 && !sent) __msbMod._free(e0);\n\tif (e1) __msbFree(e1);\n\tif (failed) throw thrown;\n\treturn v;");
}

test "js side: a Vec result with a writable Span copies back after the call and restores the takers after it" {
	const code = textOf(bindingsFor(["cut"]));
	assert code.includes("\t\tran = true;\n\t\ttry { __msbMod._msb_calc_cut(e0, e0n); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t} catch (e) { thrown = e; failed = true; }\n\tif (ran) {\n\t\tconst bad0 = __msbRangeErr(a0.base, a0.off, a0.len);\n\t\tif (bad0 === null) __msbCopyBack(e0, a0.base, a0.off, a0.len, Int32Array, false);\n\t\telse { thrown = bad0; failed = true; }\n\t}\n\t__msbTop = mark;\n\tif (e0) __msbFree(e0);\n\tif (__msb.takes.length > d) __msb.takes.length = d;\n\tif (failed) throw thrown;\n\treturn r;\n}");
}

test "js side: each writable Span has its own copy-back, so one that throws cannot skip the next, and the frees still run last" {
	const code = textOf(bindingsFor(["swap"]));
	assert code.includes("\t} catch (e) { thrown = e; failed = true; }\n\tif (ran) {\n\t\tconst bad1 = __msbRangeErr(a1.base, a1.off, a1.len);\n\t\tif (bad1 === null) __msbCopyBack(e1[0], a1.base, a1.off, a1.len, Int32Array, false);\n\t\telse { thrown = bad1; failed = true; }\n\t\tconst bad0 = __msbRangeErr(a0.base, a0.off, a0.len);\n\t\tif (bad0 === null) __msbCopyBack(e0[0], a0.base, a0.off, a0.len, Int32Array, false);\n\t\telse { thrown = bad0; failed = true; }\n\t}\n\t__msbTop = mark;\n\tfor (const q of hb) __msbFree(q);");
}

function glueBody(prelude: string, name: string): string {
	const from = prelude.indexOf("function " + name + "(");
	if (from < 0) throw new Error("internal: prelude lacks " + name);
	const to = prelude.indexOf("\n}\n", from);
	if (to < 0) throw new Error("internal: " + name + " has no closing brace at column zero");
	return prelude.slice(from, to);
}

test "js side: copying a Span back into its array or out to wasm memory throws when the array no longer holds it" {
	const p = bindingsFor(["fill"]).prelude;
	assert p.includes("function __msbRangeErr(a, off, n) {\n\tif (off >= 0 && (n === 0 || n >= 0 && off + n <= a.length)) return null;\n\treturn new RangeError(");
	assert p.includes("function __msbInRange(a, off, n) {\n\tconst e = __msbRangeErr(a, off, n);\n\tif (e !== null) throw e;\n}");
	assert glueBody(p, "__msbCopyBack").startsWith("function __msbCopyBack(p, a, off, n, T, bool) {\n\t__msbInRange(a, off, n);\n");
	assert glueBody(p, "__msbCopyTo").startsWith("function __msbCopyTo(p, a, off, n, T) {\n\t__msbInRange(a, off, n);\n");
	assert !glueBody(p, "__msbVecOut").includes("__msbInRange");
}

test "js side: a Span is range-checked before its copy is allocated, so a throw leaves no wasm memory to free" {
	const body = glueBody(bindingsFor(["fill"]).prelude, "__msbCopyIn");
	assert body.startsWith("function __msbCopyIn(a, off, n, T) {\n\t__msbInRange(a, off, n);\n");
	assert body.indexOf("__msbInRange(") < body.indexOf("__msbAlloc(");
}

test "js side: the registry poisons itself on the first exception that crossed the wasm frames and every later wrapper call refuses" {
	const p = bindingsFor(["add64"]).prelude;
	assert p.includes("\tlet dead = false;\n\tlet cause;\n");
	assert p.includes("\t\tenter() {\n\t\t\tif (dead) throw new Error(\"the wasm half cannot run again: a trap or a host error left its frames unfinished\", { cause });\n\t\t\tif (this.lent !== 0) {\n\t\t\t\tconst top = vw[vw.length - 1];\n\t\t\t\tif (top !== undefined && top[0] === this.lent) {\n\t\t\t\t\tthrow new Error(\"boundary call while a view of \" + top[1] + \" is open: the call could grow wasm memory\");\n\t\t\t\t}\n\t\t\t\tthrow new Error(\"a wasm function was called while a Span was lent to a JS callback: the call could move or change the elements the callback's Span sees, so call it after the callback returns\");\n\t\t\t}\n\t\t},\n");
	assert p.includes("\t\tlent: 0,\n");
	assert p.includes("\t\tdie(e) { if (!dead) { dead = true; cause = e; this.lent = Infinity; } return e; },\n");
}

test "js side: a callback failure is stored in wasm by its message and the original object waits here for the export that lets it escape" {
	const p = bindingsFor(["add64"]).prelude;
	assert p.includes("\tlet pending = null;\n\tlet escaped = null;\n");
	assert p.includes("\t\tfail(e, z) {\n\t\t\tif (dead) throw e;\n\t\t\tconst m = String(e?.message ?? e);\n\t\t\tpending = [e, m];\n\t\t\tthis.dirty = true;\n\t\t\tconst b = __msbEncOwned(m);\n\t\t\t__msbMod._msb_fail(b, __msbLen);\n\t\t\treturn z;\n\t\t},\n");
	assert p.includes("\t\tescape(p, n) { escaped = __msbDec(p >>> 0, n); this.dirty = true; },\n");
	assert p.includes("\t\tleave() {\n\t\t\tthis.dirty = false;\n\t\t\tconst p = pending;\n\t\t\tpending = null;\n\t\t\tif (escaped === null) return;\n\t\t\tconst m = escaped;\n\t\t\tescaped = null;\n\t\t\tthrow p !== null && p[1] === m ? p[0] : new Error(m);\n\t\t},\n");
}

test "js side: every wrapper poisons the instance when its wasm call throws and leaves the escaped error after the call returns" {
	const code = textOf(bindingsFor(["add64", "twice", "visit", "scale", "total"]));
	assert code.split("catch (e) { throw __msb.die(e); }").length == 6;
	assert code.split("if (__msb.dirty) __msb.leave();").length == 6;
	assert code.includes("function bundled_visit(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst id1 = __msb.push(");
	assert code.includes("if (__msb.dirty) __msb.leave();\n\t\treturn r;\n\t} finally {\n");
}

test "js side: every wrapper enters before it pushes, encodes or allocates anything" {
	const code = textOf(bindingsFor(["add64", "twice", "tag", "visit", "scale", "total"]));
	assert code.split("\tif (__msb.lent !== 0) __msb.enter();\n").length == 7;
	assert code.includes("function bundled_visit(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst id1 = __msb.push(");
	assert code.includes("function bundled_tag(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r;\n");
	assert code.includes("function bundled_scale(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r;\n");
	assert code.includes("function bundled_total(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\tlet e0, e0n;\n");
}

function checkGlueBody(prelude: string, name: string): string {
	const from = prelude.indexOf("function " + name + "(");
	if (from < 0) throw new Error("internal: prelude lacks " + name);
	const to = prelude.indexOf("\n}\n", from);
	if (to < 0) throw new Error("internal: " + name + " has no closing brace at column zero");
	return prelude.slice(from, to);
}

test "js side: a build without argument checks emits no check and no check glue" {
	const b = bindingsFor(["add64", "tag", "scale", "total", "evaluate"]);
	for (const name of ["__msbInt", "__msbType", "__msbList", "__msbSpan", "__msbElems", "__msbBad"]) {
		assert !textOf(b).includes(name + "(");
		assert !b.prelude.includes("function " + name + "(");
	}
}

test "js side: a checked build carries the check glue once" {
	const p = bindingsFor(["add64"], true).prelude;
	for (const name of ["__msbBad", "__msbType", "__msbInt", "__msbWide", "__msbList", "__msbSpan", "__msbElems"]) {
		assert p.includes("function " + name + "(");
		assert p.indexOf("function " + name + "(") == p.lastIndexOf("function " + name + "(");
	}
}

test "js side: argument checks follow the per-function predicate, so a function it rejects carries no check and the glue is emitted only when one is accepted" {
	const reexported = new Set<string>(["bundled_add64", "bundled_twice"]);
	const names = ["add64", "twice", "tag", "scale"];
	const b = jsBindings(manifestOf(names), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => reexported.has(name) });
	const code = textOf(b);
	for (const name of names) {
		const body = code.slice(code.indexOf("function bundled_" + name + "("), code.indexOf("__msb.enter();", code.indexOf("function bundled_" + name + "(")));
		assert (body.includes("__msbWide(") || body.includes("__msbType(") || body.includes("__msbElems(")) == reexported.has("bundled_" + name), name;
	}
	assert b.prelude.includes("function __msbBad(");
	const none = jsBindings(manifestOf(names), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
	assert !none.prelude.includes("function __msbBad(");
}

test "js side: a float typed-array base skips the element loop and an integer one does not" {
	const p = bindingsFor(["scale"], true).prelude;
	const body = checkGlueBody(p, "__msbElems");
	assert body.includes("if (k === \"number\" && lo === null && (v instanceof Float32Array || v instanceof Float64Array)) return v;");
	assert body.indexOf("instanceof Float32Array") < body.indexOf("for (let i");
}

test "js side: a checked scalar parameter is tested for its JS type and range before the call" {
	const code = textOf(bindingsFor(["add64", "isEven", "flip", "wide", "mul64u"], true));
	assert code.includes("function bundled_add64(a0, a1) {\n\t__msbWide(a0, true, \"int64\", \"add64\", \"parameter 'a'\");\n\t__msbWide(a1, true, \"int64\", \"add64\", \"parameter 'b'\");\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\ttry { v = __msbMod._msb_calc_add64(a0, a1); } catch (e) { throw __msb.die(e); }\n\tif (__msb.dirty) __msb.leave();\n\treturn v;\n}");
	assert code.includes("\t__msbInt(a0, \"number\", 0, 255, \"uint8\", \"isEven\", \"parameter 'x'\");\n");
	assert code.includes("\t__msbWide(a0, false, \"uint64\", \"mul64u\", \"parameter 'a'\");\n");
	assert code.includes("\t__msbType(a0, \"boolean\", \"boolean\", \"flip\", \"parameter 'b'\");\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\ttry { v = __msbMod._msb_calc_flip((a0 ? 1 : 0)); } catch (e) { throw __msb.die(e); }\n\tif (__msb.dirty) __msb.leave();\n\treturn v !== 0;");
	assert code.includes("\t__msbInt(a0, \"number\", 0, 4294967295, \"uint32\", \"wide\", \"parameter 'x'\");\n");
}

test "js side: a checked string parameter is tested before anything is allocated" {
	const code = textOf(bindingsFor(["twice"], true));
	assert code.includes("function bundled_twice(a0) {\n\t__msbType(a0, \"string\", \"string\", \"twice\", \"parameter 's'\");\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r;\n\tconst d = __msb.takes.push((p, n) => { r = __msbDec(p >>> 0, n); }) - 1;\n\tlet e0, e0n, sent = false;\n\tconst mark = __msbTop;\n\ttry {");
}

test "js side: a checked struct is tested object by object, then field by field, in leaf order, before its taker is pushed" {
	const code = textOf(bindingsFor(["tag"], true));
	assert code.includes("\t__msbType(a0, \"object\", \"object\", \"tag\", \"parameter 'l'\");\n\t__msbType(a0.at, \"object\", \"object\", \"tag\", \"parameter 'l' field 'at'\");\n");
	assert code.includes("\t__msbType(a0.at.x, \"number\", \"float64\", \"tag\", \"parameter 'l' field 'at.x'\");\n\t__msbType(a0.at.y, \"number\", \"float64\", \"tag\", \"parameter 'l' field 'at.y'\");\n\t__msbType(a0.text, \"string\", \"string\", \"tag\", \"parameter 'l' field 'text'\");\n\t__msbInt(a0.count, \"number\", -2147483648, 2147483647, \"int32\", \"tag\", \"parameter 'l' field 'count'\");\n");
	assert code.indexOf("__msbType(a0.at, ") == code.lastIndexOf("__msbType(a0.at, ");
	assert code.indexOf("__msbInt(a0.count") < code.indexOf("__msb.takes.push(");
	assert code.indexOf("__msbInt(a0.count") < code.indexOf("try {");
}

test "js side: a checked Vec or Span is tested as a list, then element by element over the window the call copies" {
	const vec = textOf(bindingsFor(["scale"], true));
	assert vec.includes("\t__msbElems(__msbList(a0, \"Vec<float32>\", \"scale\", \"parameter 'xs'\"), 0, a0.length, \"number\", null, null, \"float32\", \"scale\", \"parameter 'xs'\");\n\t__msbType(a1, \"number\", \"float32\", \"scale\", \"parameter 'k'\");\n");
	const span = textOf(bindingsFor(["total", "fill"], true));
	assert span.includes("\t__msbElems(__msbSpan(a0, \"Span<float32>\", \"total\", \"parameter 'xs'\").base, a0.off, a0.len, \"number\", null, null, \"float32\", \"total\", \"parameter 'xs'\");\n");
	assert span.includes("\t__msbElems(__msbSpan(a0, \"Span<boolean>\", \"fill\", \"parameter 'xs'\").base, a0.off, a0.len, \"boolean\", null, null, \"boolean\", \"fill\", \"parameter 'xs'\");\n");
}

test "js side: a checked Span is tested for its shape only, so an empty one past the end of its array passes and the range stays with the copy" {
	const p = bindingsFor(["total"], true).prelude;
	const span = checkGlueBody(p, "__msbSpan");
	assert span.includes("!Number.isInteger(v.off) || !Number.isInteger(v.len)");
	assert !span.includes("base.length");
	assert checkGlueBody(p, "__msbElems").startsWith("function __msbElems(v, off, n, k, lo, hi, t, f, p) {\n\tif (k === \"boolean\" && ArrayBuffer.isView(v)) return v;\n\tif (k === \"number\" && lo === null && (v instanceof Float32Array || v instanceof Float64Array)) return v;\n\tconst end = Math.min(off + n, v.length);\n\tfor (let i = Math.max(off, 0); i < end; i++) {\n");
}

test "js side: a checked callback is tested before it is pushed and its result is tested on its way into wasm" {
	const code = textOf(bindingsFor(["evaluate", "visit", "pick", "sumBy"], true));
	const guard = "\t__msbType(a1, \"function\", \"function\", \"evaluate\", \"parameter 'cb'\");\n";
	assert code.includes(guard);
	assert code.indexOf(guard) < code.indexOf("const id1 = __msb.push((x0) =>");
	assert code.includes("const id1 = __msb.push((x0) => __msbInt(a1(x0), \"number\", -2147483648, 2147483647, \"int32\", \"evaluate\", \"result of callback 'cb'\"));");
	assert !textOf(bindingsFor(["evaluate"], true)).includes("__msb.push(a");
	assert code.includes("const id1 = __msb.push(a1);");
	assert code.includes("const id0 = __msb.push((x0, x1) => (__msbType(a0(x0 !== 0, x1 >>> 0), \"boolean\", \"boolean\", \"pick\", \"result of callback 'f'\") ? 1 : 0));");
	assert code.includes("const r = __msbType(a1(s0), \"number\", \"float32\", \"sumBy\", \"result of callback 'cb'\"); __msb.fresh(mb); return r; }");
}

test "js side: copying into wasm memory uses TypedArray.set for a typed source, and copying back uses it for a typed non-bool target" {
	const p = bindingsFor(["total"]).prelude;
	assert p.includes("if (ArrayBuffer.isView(a)) v.set(a.subarray(off, off + n));");
	assert p.includes("if (!bool && n !== 0 && ArrayBuffer.isView(a)) a.set(v, off);");
}

test "js side: each overload gets its own wrapper named for its symbol and calls its own export" {
	const code = textOf(bindingsWith(["bump"], (f) => "bundled_bump_" + f.overloadIndex));
	assert code.includes("bundled_bump_0") && code.includes("bundled_bump_1");
	assert code.includes("_msb_calc_bump_u0") && code.includes("_msb_calc_bump_u1");
}

test "js side: a nullable scalar parameter is a presence flag and a value, 0 or 0n when absent, and an omitted one counts as null" {
	const code = textOf(nullableBindings(["orMinus", "sumBig"]));
	assert code.includes("function bundled_orMinus(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\ttry { v = __msbMod._msb_calc_orMinus(a0 == null ? 0 : 1, a0 == null ? 0 : a0); } catch (e) { throw __msb.die(e); }\n\tif (__msb.dirty) __msb.leave();\n\treturn v;\n}");
	assert code.includes("v = __msbMod._msb_calc_sumBig(a0 == null ? 0 : 1, a0 == null ? 0n : a0, a1 == null ? 0 : 1, a1 == null ? 0n : a1);") && code.includes("return v;");
}

test "js side: a nullable scalar result is read after the call, gated by the presence flag, and absent is null" {
	const code = textOf(nullableBindings(["halve", "parity", "echoU32"]));
	assert code.includes("function bundled_halve(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\ttry { v = __msbMod._msb_calc_halve(a0); } catch (e) { throw __msb.die(e); }\n\tif (__msb.dirty) __msb.leave();\n\treturn __msbMod._msb_ret_some() !== 0 ? v : null;\n}");
	assert code.includes("return __msbMod._msb_ret_some() !== 0 ? v !== 0 : null;");
	assert code.includes("function bundled_echoU32(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet v;\n\ttry { v = __msbMod._msb_calc_echoU32(a0 == null ? 0 : 1, a0 == null ? 0 : a0); } catch (e) { throw __msb.die(e); }\n\tif (__msb.dirty) __msb.leave();\n\treturn __msbMod._msb_ret_some() !== 0 ? v >>> 0 : null;\n}");
}

test "js side: a nullable string is encoded only when present, and an absent string result stays null because the result take never runs" {
	const code = textOf(nullableBindings(["greet"]));
	assert code.includes("e0 = a0 == null ? 0 : __msbEncOwned(a0); e0n = e0 ? __msbLen : 0;");
	assert code.includes("\tlet r = null;\n\tconst d = __msb.takes.push((p, n) => { r = __msbDec(p >>> 0, n); }) - 1;");
	assert code.includes("try { __msbMod._msb_calc_greet(a0 == null ? 0 : 1, e0, e0n); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn r;");
	assert code.includes("\t\tif (e0 && !sent) __msbMod._free(e0);\n\t\tif (__msb.takes.length > d) __msb.takes.length = d;");
	assert !code.includes("_msb_ret_some");
	assert !code.includes("_msb_ret_len");
}

test "js side: a nullable Vec is copied in only when present, and a nullable Vec result starts as null" {
	const code = textOf(nullableBindings(["headOr", "upTo"]));
	assert code.includes("e0 = a0 == null ? 0 : __msbCopyInOwned(a0, 0, a0.length, Int32Array); e0n = e0 ? __msbLen : 0;");
	assert code.includes("__msbMod._msb_calc_headOr(a0 == null ? 0 : 1, e0, e0n);");
	assert code.includes("function bundled_upTo(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r = null;\n\tconst d = __msb.takes.push((p, n) => { r = __msbVecOut(p >>> 0, n, Float32Array, false); }) - 1;");
	assert code.includes("\t\ttry { __msbMod._msb_calc_upTo(a0); } catch (e) { throw __msb.die(e); }\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn r;");
	assert !code.includes("_msb_ret_some");
}

test "js side: a nullable struct and its nullable fields each carry a flag in leaf order, and its taker builds null fields" {
	const code = textOf(nullableBindings(["bump"]));
	assert code.includes("e0_1 = a0 == null || a0.note == null ? 0 : __msbEncOwned(a0.note); e0_1n = e0_1 ? __msbLen : 0;");
	assert code.includes("__msbMod._msb_calc_bump(a0 == null ? 0 : 1, a0 == null ? 0 : a0.id, a0 == null || a0.note == null ? 0 : 1, e0_1, e0_1n, a0 == null || a0.score == null ? 0 : 1, a0 == null || a0.score == null ? 0 : a0.score, a0 == null || a0.ok == null ? 0 : 1, a0 == null || a0.ok == null ? 0 : (a0.ok ? 1 : 0), a0 == null ? 0 : a0.at.x, a0 == null || a0.at.y == null ? 0 : 1, a0 == null || a0.at.y == null ? 0 : a0.at.y);");
	assert code.includes("(x0, x1, x2, x3, x4, x5, x6, x7, x8, x9, x10) => { r = { id: x0, note: x1 !== 0 ? __msbDec(x2, x3) : null, score: x4 !== 0 ? x5 : null, ok: x6 !== 0 ? x7 !== 0 : null, at: { x: x8, y: x9 !== 0 ? x10 : null } }; }");
	assert code.includes("\tlet r = null;");
	assert !code.includes("_msb_ret_some");
}

test "js side: a nullable callback parameter arrives as a flag and a value, is passed as null when the flag is 0, and keeps its adapter" {
	const code = textOf(nullableBindings(["replay", "replayBig"]));
	assert code.includes("const id0 = __msb.push((x0, x1, x2, x3, x4) => { a0(x0 !== 0 ? x1 : null, x2 !== 0 ? __msbDec(x3, x4) : null); });");
	assert code.includes("const id0 = __msb.push((x0, x1, x2, x3) => { a0(x0 !== 0 ? x1 !== 0 : null, x2 !== 0 ? x3 : null); });");
	assert !code.includes("__msb.push(a0)");
}

test "js side: two views of which one is written are copied in as one shared copy and every copy is freed in finally" {
	const code = textOf(bindingsFor(["overlay"]));
	assert code.includes("\tconst hb = [];\n\tlet e0, e1;\n\tlet ran = false;\n\tlet thrown = null, failed = false;\n\tconst mark = __msbTop;\n\ttry {\n\t\t[e0, e1] = __msbCopyInViews([[a0.base, a0.off, a0.len, Int32Array, \"write\", \"parameter 'dst'\"], [a1.base, a1.off, a1.len, Int32Array, \"read\", \"parameter 'src'\"]], hb, \"overlay\");\n");
	assert code.includes("__msbMod._msb_calc_overlay(e0[0], e0[1], e1[0], e1[1]);");
	assert code.includes("\t__msbTop = mark;\n\tfor (const q of hb) __msbFree(q);\n");
	assert !code.includes("__msbCopyIn(");
	assert !code.includes("if (e0) __msbFree");
	assert code.split("__msbCopyBack(").length == 2;
	assert code.includes("__msbCopyBack(e0[0], a0.base, a0.off, a0.len, Int32Array, false);");
}

test "js side: a Vec beside a written view is checked against its writes in the shared copy, passed as its own adopted payload and never copied back" {
	const code = textOf(bindingsFor(["flipAll"]));
	assert code.includes("[c0, e1] = __msbCopyInViews([[a0, 0, a0.length, Uint8Array, \"copy\", \"parameter 'all'\"], [a1.base, a1.off, a1.len, Uint8Array, \"write\", \"parameter 'part'\"]], hb, \"flipAll\");");
	assert code.includes("e0 = __msbCopyInOwned(a0, 0, a0.length, Uint8Array); e0n = __msbLen;");
	assert code.includes("__msbMod._msb_calc_flipAll(e0, e0n, e1[0], e1[1])");
	assert code.split("__msbCopyBack(").length == 2;
	assert code.includes("__msbCopyBack(e1[0], a1.base, a1.off, a1.len, Uint8Array, true);");
}

test "js side: an absent nullable Vec stays absent in the shared copy and passes pointer 0 and no payload" {
	const code = textOf(nullableBindings(["headBoth"]));
	assert code.includes("[c0, e1] = __msbCopyInViews([a0 == null ? null : [a0, 0, a0.length, Int32Array, \"copy\", \"parameter 'xs'\"], [a1.base, a1.off, a1.len, Int32Array, \"write\", \"parameter 'ys'\"]], hb, \"headBoth\");");
	assert code.includes("e0 = a0 == null ? 0 : __msbCopyInOwned(a0, 0, a0.length, Int32Array); e0n = e0 ? __msbLen : 0;");
	assert code.includes("__msbMod._msb_calc_headBoth(a0 == null ? 0 : 1, e0, e0n, e1[0], e1[1]);");
}

test "js side: without two views and a writer a call keeps one copy per argument and the prelude carries no view glue" {
	const p = bindingsFor(["peekBoth", "total", "fill", "lookBoth", "scale", "stamp"]);
	assert !textOf(p).includes("const hb = []");
	assert !textOf(p).includes("__msbCopyInViews");
	assert !textOf(p).includes("__msbVecViews");
	assert textOf(p).includes("const id0 = __msb.push((x0, x1, x2, x3) => { __msb.lent += 1; try { const s0 = { base: new Int32Array(__msbMod.HEAPU8.buffer, x0 >>> 0, x1), off: 0, len: x1 }; const s1 = { base: new Int32Array(__msbMod.HEAPU8.buffer, x2 >>> 0, x3), off: 0, len: x3 }; const mb = __msbMod.HEAPU8.buffer; a0(s0, s1); __msb.fresh(mb); } finally { __msb.lent -= 1; } });");
	assert !p.prelude.includes("__msbGroups");
	assert !p.prelude.includes("__msbCopyInViews");
}

test "js side: the shared copy is range-checked and recorded before it is filled, so a throw leaves nothing to leak" {
	const p = bindingsFor(["overlay"]).prelude;
	const body = glueBody(p, "__msbCopyInViews");
	assert body.indexOf("__msbInRange(") < body.indexOf("__msbAlloc(");
	assert body.indexOf("a[4] === \"copy\" && b[4] === \"write\"") > 0;
	assert body.indexOf("a[4] === \"copy\" && b[4] === \"write\"") < body.indexOf("__msbAlloc(");
	assert body.indexOf("__msbAlloc(") < body.indexOf("blocks.push(p)");
	assert body.indexOf("blocks.push(p)") < body.indexOf("__msbCopyTo(");
	assert p.includes("function __msbGroups(vs) {");
	assert !p.includes("__msbVecViews");
}

test "js side: two Spans of numbers handed to a callback of which one is written are two views of the same wasm memory, with no shared copy" {
	const p = bindingsFor(["smearBy"]);
	assert textOf(p).includes("const id0 = __msb.push((x0, x1, x2, x3) => { __msb.lent += 1; try { const s0 = { base: new Float64Array(__msbMod.HEAPU8.buffer, x0 >>> 0, x1), off: 0, len: x1 }; const s1 = { base: new Float64Array(__msbMod.HEAPU8.buffer, x2 >>> 0, x3), off: 0, len: x3 }; const mb = __msbMod.HEAPU8.buffer; a0(s0, s1); __msb.fresh(mb); } finally { __msb.lent -= 1; } });");
	assert !p.prelude.includes("__msbVecViews");
	assert !p.prelude.includes("__msbGroups");
}

test "js side: two bool Spans handed to a callback of which one is written share one copy and are written back by range, beside a view of numbers" {
	const p = bindingsFor(["flipBy", "mixBy"]);
	assert textOf(p).includes("const id0 = __msb.push((x0, x1, x2, x3) => { __msb.lent += 1; try { const vs = __msbVecViews([[x0 >>> 0, x1, Uint8Array, true], [x2 >>> 0, x3, Uint8Array, true]]); try { return a0(vs[0], vs[1]); } finally { __msbCopyTo(x2 >>> 0, vs[1].base, vs[1].off, x3, Uint8Array); } } finally { __msb.lent -= 1; } });");
	assert textOf(p).includes("const id0 = __msb.push((x0, x1, x2, x3, x4, x5) => { __msb.lent += 1; try { const vs = __msbVecViews([[x0 >>> 0, x1, Uint8Array, true], [x4 >>> 0, x5, Uint8Array, true]]); const s1 = { base: new Float32Array(__msbMod.HEAPU8.buffer, x2 >>> 0, x3), off: 0, len: x3 }; const mb = __msbMod.HEAPU8.buffer; try { a0(vs[0], s1, vs[1]); __msb.fresh(mb); } finally { __msbCopyTo(x0 >>> 0, vs[0].base, vs[0].off, x1, Uint8Array); } } finally { __msb.lent -= 1; } });");
	assert p.prelude.includes("function __msbVecViews(rs) {");
	assert p.prelude.includes("function __msbGroups(vs) {");
	assert !p.prelude.includes("__msbCopyInViews");
}

test "js side: a callback that is handed a Span counts the lend around its body and a callback without one does not" {
	const code = textOf(bindingsFor(["sumBy", "evaluate"]));
	assert code.includes("const id1 = __msb.push((x0, x1) => { __msb.lent += 1; try {");
	assert code.includes("} finally { __msb.lent -= 1; } });");
	assert code.split("__msb.lent += 1").length == 2;
}

function handleBindings(dev: boolean) {
	const m = manifestFrom(HANDLES, ["open", "bump"], ["Counter"]);
	return jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, dev });
}

test "js side: a Handle parameter beside a callback is lent inside try and unlent in finally behind its null flag" {
	const m = manifestFrom(HANDLES, ["open", "bumpThen"], ["Counter"]);
	const code = textOf(jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, dev: true }));
	assert code.includes("function bundled_bumpThen(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet l0 = null;\n");
	assert code.includes("\t\tconst p0 = __msb.lend(a0.ptr); l0 = a0.ptr;");
	assert code.includes("if (l0 !== null) __msb.unlend(l0);");
}

test "js side: a Handle parameter of a call that runs no JS is only checked live, not lent" {
	const code = textOf(handleBindings(true));
	assert code.includes("function bundled_bump(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst p0 = __msb.at(a0.ptr);\n\tlet v;\n");
	assert code.includes("_msb_calc_bump(p0, a1)");
	assert !code.includes("__msb.lend(a0.ptr)");
}

const PAIR = `
export function quiet(xs: Span<int32>): int32 { return xs.length as int32; }
export function loud(xs: Span<int32>): int32 { return xs.length as int32; }
`;

function reaching(names: string[]): (f: BoundaryFunction) => boolean {
	return (f) => names.includes(f.name);
}

test "js side: with a JS call in the module, a Handle parameter of a function that cannot reach it keeps the no-JS fast path" {
	const m = manifestFrom(HANDLES, ["open", "bump", "peek"], ["Counter"]);
	const call = jsCallOf("jsMeasure", "measure(#, #)");
	const code = textOf(jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call], reachesJs: reaching(["peek"]) }));
	assert code.includes("function bundled_bump(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst p0 = __msb.at(a0.ptr);\n"), code;
	assert code.includes("function bundled_peek(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet l0 = null;\n");
	assert code.includes("\t\tconst p0 = __msb.lend(a0.ptr); l0 = a0.ptr;");
}

test "js side: a JS call with no reach answer leaves every function on the lend path" {
	const m = manifestFrom(HANDLES, ["open", "bump", "peek"], ["Counter"]);
	const call = jsCallOf("jsMeasure", "measure(#, #)");
	const code = textOf(jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call] }));
	assert !code.includes("__msb.at(a0.ptr)");
	assert code.split("__msb.lend(a0.ptr)").length == 3;
}

test "js side: the Span guard is taken only by a function that can reach a JS call, and a callback parameter never takes the fast path" {
	const call = jsCallOf("jsMeasure", "measure(#, #)");
	const code = textOf(jsBindings(manifestFrom(PAIR, ["quiet", "loud"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call], reachesJs: reaching(["loud"]) }));
	const quiet = code.split("function bundled_loud")[0];
	assert !quiet.includes("__msb.span") && code.split("__msb.span = \"loud\"").length == 2, code;
	const handles = textOf(jsBindings(manifestFrom(HANDLES, ["open", "bump", "bumpThen"], ["Counter"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call], reachesJs: reaching([]) }));
	assert handles.includes("function bundled_bump(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst p0 = __msb.at(a0.ptr);");
	assert handles.includes("function bundled_bumpThen(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet l0 = null;");
}

test "js side: a kept callback in the module keeps every function on the guarded path whatever the reach answer says" {
	const code = textOf(jsBindings(manifestFrom(KEPT, ["listen", "sum"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [jsCallOf("jsMeasure", "measure(#, #)")], reachesJs: reaching([]) }));
	assert code.includes("const span = __msb.span; __msb.span = \"sum\";"), code;
}

test "js side: a member the JS half reaches is a method of the class's proxy, which a Handle result of that class builds" {
	const m = manifestFrom(HANDLES, ["open", "bump"], ["Counter"]);
	m.functions[0].resultClass = "calc$Counter";
	m.functions[1].member = { classKey: "calc$Counter", property: "bump", jsName: "bump_u1", access: MemberAccess.Call };
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, dev: false });
	assert b.prelude.includes("class __msbRef$calc$Counter {\n\tconstructor(r) { this[__msbSelf] = r; Object.preventExtensions(this); }\n"
		+ "\tbump_u1(a1) { return bundled_bump({ ptr: this[__msbSelf] }, a1); }\n}\n");
	assert textOf(b).includes("return { ptr: __msb.own(v, \"Handle<Counter>\", \"\", null, __msbRef$calc$Counter) };");
	const entry = wasmEntrySource(m.functions, (path) => path).source;
	assert entry.includes("((h as uint64 as Ptr<void>) as msbm0_Counter as Cursor<msbm0_Counter>).bump(by)");
	assert !entry.includes("bump as msbm0_bump");
}

test "js side: a proxy method checks its arguments when a checked function hands out the class, and not otherwise" {
	const m = manifestFrom(HANDLES, ["open", "bump"], ["Counter"]);
	m.functions[0].resultClass = "calc$Counter";
	m.functions[1].member = { classKey: "calc$Counter", property: "bump", jsName: "bump_u1", access: MemberAccess.Call };
	const names = (f: BoundaryFunction): string => "bundled_" + f.name;
	const on = jsBindings(m, "./app.wasm.mjs", names, { checked: (name) => name == "bundled_open", dev: false });
	assert on.prelude.includes("\tbump_u1(a1) { __msbInt(a1, \"number\", -2147483648, 2147483647, \"int32\", \"bump\", \"parameter 'by'\"); return bundled_bump({ ptr: this[__msbSelf] }, a1); }\n"), on.prelude;
	const off = jsBindings(m, "./app.wasm.mjs", names, { checked: (name) => false, dev: false });
	assert off.prelude.includes("\tbump_u1(a1) { return bundled_bump({ ptr: this[__msbSelf] }, a1); }\n"), off.prelude;
}

test "js side: a checked Handle parameter must be a handle of its own type" {
	const m = manifestFrom(HANDLES, ["peek"], ["Counter"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => true, dev: false });
	assert textOf(b).includes("__msbHandle(a0, \"Handle<Counter>\", \"peek\", \"parameter 'h'\");"), textOf(b);
	assert b.prelude.includes("function __msbHandle(v, t, f, p) {"), b.prelude;
}

test "js side: a getter and a setter of the class are accessors of its proxy under the property's own name" {
	const m = manifestFrom(HANDLES, ["open", "bump", "peek"], ["Counter"]);
	m.functions[0].resultClass = "calc$Counter";
	m.functions[1].member = { classKey: "calc$Counter", property: "set_twice", jsName: "set_twice", access: MemberAccess.Call, accessor: "twice" };
	m.functions[2].member = { classKey: "calc$Counter", property: "get_twice", jsName: "get_twice", access: MemberAccess.Call, accessor: "twice" };
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, dev: false });
	assert b.prelude.includes("\tset twice(a1) { bundled_bump({ ptr: this[__msbSelf] }, a1); }\n"
		+ "\tget twice() { return bundled_peek({ ptr: this[__msbSelf] }); }\n"), b.prelude;
}

test "js side: a constructor builds the object in wasm and owns it with the class's proxy" {
	const m = manifestFrom(HANDLES, ["open"], ["Counter"]);
	m.functions[0].resultClass = "calc$Counter";
	m.functions[0].member = { classKey: "calc$Counter", property: "constructor", jsName: "new", access: MemberAccess.New };
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, dev: false });
	assert b.prelude.includes("class __msbRef$calc$Counter {\n\tconstructor(r) { this[__msbSelf] = r; Object.preventExtensions(this); }\n}\n");
	assert textOf(b).includes("return { ptr: __msb.own(v, \"Handle<Counter>\", \"\", null, __msbRef$calc$Counter) };");
	const entry = wasmEntrySource(m.functions, (path) => path).source;
	assert entry.includes("const r = Handle.retain(new msbm0_Counter(start));");
	assert !entry.includes("open as msbm0_open");
}

test "js side: a field read and write are a getter and a setter of the proxy" {
	const m = manifestFrom(HANDLES, ["open", "bump", "peek"], ["Counter"]);
	m.functions[1].member = { classKey: "calc$Counter", property: "n", jsName: "n", access: MemberAccess.Set };
	m.functions[1].result = BoundaryKind.Void;
	m.functions[2].member = { classKey: "calc$Counter", property: "n", jsName: "n", access: MemberAccess.Get };
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, dev: false });
	assert b.prelude.includes("\tset n(a1) { bundled_bump({ ptr: this[__msbSelf] }, a1); }\n"
		+ "\tget n() { return bundled_peek({ ptr: this[__msbSelf] }); }\n");
	assert textOf(b).includes("let bundled_peek$at = -1;\nconst bundled_peek = function bundled_peek(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst p0 = __msb.at(a0.ptr);\n\tif (bundled_peek$at < 0) bundled_peek$at = __msbMod._msb_calc_peek(p0);\n\treturn __msbMod.HEAP32[(p0 + bundled_peek$at) >> 2];\n};");
	assert textOf(b).includes("function bundled_bump(a0, a1) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst p0 = __msb.at(a0.ptr);\n\tif (bundled_bump$at < 0) bundled_bump$at = __msbMod._msb_calc_bump(p0);\n\t__msbMod.HEAP32[(p0 + bundled_bump$at) >> 2] = a1;\n}");
	const e = wasmEntrySource(m.functions, (path) => path);
	assert e.source.includes("export function msb_calc_peek(h: uint32): uint32 {\n\tconst self: Cursor<msbm0_Counter> = (h as uint64 as Ptr<void>) as msbm0_Counter;\n\tlet at: uint32 = 0;\n\t@emit(`${at} = (uint32_t)(uintptr_t)&${self.n};`);\n\treturn at - h;\n}");
	assert e.source.includes("export function msb_calc_bump(h: uint32): uint32 {\n\tconst self: Cursor<msbm0_Counter> = ");
	assert e.runtimeMethods.includes("HEAP32");
}

test "js side: a Handle result is owned with its declaration label in a dev bundle and an empty one in a release bundle" {
	const dev = textOf(handleBindings(true));
	assert dev.includes("return { ptr: __msb.own(v, \"Handle<Counter>\", \"Handle<Counter> created at ");
	const release = textOf(handleBindings(false));
	assert release.includes("return { ptr: __msb.own(v, \"Handle<Counter>\", \"\") };");
}

test "js side: the prelude holds handle kinds 2 and 3, and release defers instead of throwing while lent" {
	const p = handleBindings(true).prelude;
	assert p.includes("hk[i] = 2;") && p.includes("hk[r.i] = 3;");
	const release = p.slice(p.indexOf("release(r) {"), p.indexOf("release(r) {") + 400);
	assert release.includes("if (hl[r.i] > 0) { hk[r.i] = 3; return; }"), release;
	assert release.includes("hFinish(r.i);\n\t\t\tif (this.lent > 0) this.fresh(mb);"), release;
	assert p.includes("__msb.release(this)") && p.includes("Symbol.for(\"msb.ref\")");
	assert !bindingsFor(["add64"]).prelude.includes("__msbRef");
}

test "js side: a dev bundle reports slots of kind 2 or 3 at exit and a release bundle has no exit handler" {
	const dev = handleBindings(true).prelude;
	assert dev.includes("process.on(\"exit\"");
	assert dev.includes("out.push(\"msb leak: \" + hn[i] + \" never released\")");
	assert dev.includes("process.env.MSB_LEAKS !== \"error\"");
	assert dev.includes("if (!process.exitCode) process.exitCode = 1;");
	assert !handleBindings(false).prelude.includes("process.on");
	assert !bindingsFor(["add64"]).prelude.includes("msb leak");
}

const VIEWS = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
@builtin("FfiVecBox")
export class VecBox<T> { items: Vec<T> = []; }
export function make(n: int32): Handle<VecBox<float32>> { return null as unknown as Handle<VecBox<float32>>; }
`;

test "js side: a VecBox result is owned with its typed array and a view reports the open view when a call enters" {
	const b = jsBindings(manifestFrom(VIEWS, ["make"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
	assert textOf(b).includes("__msb.own(v, \"Handle<VecBox<float32>>\", \"Handle<VecBox<float32>> created at ");
	assert textOf(b).includes(", [\"float32\", Float32Array]) };");
	assert b.prelude.includes("\t\tview(r, f) {");
	assert b.prelude.includes("const mb = __msbMod.HEAPU8.buffer;\n\t\t\t\tf({ base: new T(mb, ptr, len), off: 0, len });\n\t\t\t\tthis.fresh(mb);");
	assert b.prelude.includes("\"boundary call while a view of \" + top[1] + \" is open: the call could grow wasm memory\"");
	assert b.prelude.includes("if (this.lent !== 0) {");
	const plain = bindingsFor(["add64"]);
	assert plain.prelude.includes("view(r, f)") == false;
}

test "js side: a typed array result is rebuilt as a new array of its class over a copy of its bytes, keeping its offset and length" {
	const code = textOf(bindingsFor(["rampF"]));
	assert code.includes("const d = __msb.takes.push((p, n, o, k) => { const q = p >>> 0; r = o === 0 && n === k << 2 && (q & 3) === 0 ? __msbMod.HEAPF32.slice(q >>> 2, (q >>> 2) + k) : new globalThis.Float32Array(__msbMod.HEAPU8.slice(q, q + n).buffer, o, k); }) - 1;"), code;
	assert code.includes("try { __msbMod._msb_calc_rampF(a0); } catch (e) { throw __msb.die(e); }"), code;
	assert code.includes("return r;");
	const maybe = textOf(nullableBindings(["maybeBytes"]));
	assert maybe.includes("\tlet r = null;\n\tconst d = __msb.takes.push((p, n, o, k) => { const q = p >>> 0; r = new globalThis.Uint8ClampedArray(__msbMod.HEAPU8.slice(q, q + n).buffer, o, k); }"), maybe;
}

const MODES = `
export enum Level { Low = 1, High = 2 }
export struct Pin { at: int32; label: string; }
let saved: (x: int32) => void = (x: int32): void => {};
export function listen(cb: (x: int32) => void): void { saved = cb; }
export function bump(ref n: int32): void { n = n + 1; }
export function fill(out lvl: Level, out s: string): void { lvl = Level.Low; s = ""; }
export function grow(ref p: Pin, k: int32): string { p.at = k; return p.label; }
export function both(ref a: int32, ref b: int32): void {}
export function poke(ref n: int32, xs: Span<int32>): void {}
export function maybe(ref n: int32 | null): void { n = null; }
`;

function modeBindings(names: string[], checked: boolean = false) {
	return jsBindings(manifestFrom(MODES, names, ["Level", "Pin"]), "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => checked });
}

test "js side: a ref or out parameter is copied in from its cell and written back from its taker right after the call, before an escaped error is thrown" {
	const code = textOf(modeBindings(["bump"]));
	assert code.includes("function bundled_bump(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tconst v0 = a0[0][a0[1]];\n\tlet w0;\n\tconst d = __msb.takes.push((x0) => { w0 = x0; }) - 1;\n\ttry {\n\t\ttry { __msbMod._msb_calc_bump(v0); } catch (e) { throw __msb.die(e); }\n\t\ta0[0][a0[1]] = w0;\n\t\tif (__msb.dirty) __msb.leave();\n\t} finally {\n\t\tif (__msb.takes.length > d) __msb.takes.length = d;\n\t}\n}"), code;
	const fill = textOf(modeBindings(["fill"]));
	assert fill.includes("e1 = __msbEncOwned(v1); e1n = __msbLen;");
	assert fill.includes("__msbMod._msb_calc_fill(v0, e1, e1n);");
	assert fill.includes("\t\ta0[0][a0[1]] = w0;\n\t\ta1[0][a1[1]] = w1;\n\t\tif (__msb.dirty) __msb.leave();");
	const maybe = textOf(modeBindings(["maybe"]));
	assert maybe.includes("const d = __msb.takes.push((x0, x1) => { w0 = x0 !== 0 ? x1 : null; }) - 1;");
	assert maybe.includes("__msbMod._msb_calc_maybe(v0 == null ? 0 : 1, v0 == null ? 0 : v0);");
}

test "js side: copy-back takers sit above the result taker, the first parameter's on top, because wasm pops them before the result and skips the result when it throws" {
	const fill = textOf(modeBindings(["fill"]));
	assert fill.includes("const d = __msb.takes.push((x0, x1) => { w1 = __msbDec(x0, x1); }, (x0) => { w0 = x0 & 255; }) - 2;"), fill;
	const grow = textOf(modeBindings(["grow"]));
	assert grow.includes("const d = __msb.takes.push((p, n) => { r = __msbDec(p >>> 0, n); }, (x0, x1, x2) => { w0 = { at: x0, label: __msbDec(x1, x2) }; }) - 2;"), grow;
	assert grow.includes("e0_1 = __msbEncOwned(v0.label); e0_1n = __msbLen;");
	assert grow.includes("\t\ta0[0][a0[1]] = w0;\n\t\tif (__msb.dirty) __msb.leave();\n\t\treturn r;");
}

test "js side: two cells, or a cell and a Span, are checked for one variable before anything is copied; a lone cell is not" {
	const both = modeBindings(["both"]);
	assert textOf(both).includes("\tif (__msb.lent !== 0) __msb.enter();\n\t__msbAliased([[a0, \"parameter 'a'\"], [a1, \"parameter 'b'\"]], [], \"both\");\n\tconst v0 = a0[0][a0[1]];");
	assert both.prelude.includes("function __msbAliased(cs, vs, f) {");
	assert both.prelude.includes("if (c[0] === d[0] && c[1] === d[1] || __msbHolds(v, d[0]) || __msbHolds(d[0][d[1]], c[0])) throw __msbShared(f, m, n);");
	assert both.prelude.includes("\" reach the same variable, and \" + \"wasm works on a separate copy of each, so a write through one would be \" + \"lost to the other: pass separate variables\"");
	const poke = textOf(modeBindings(["poke"]));
	assert poke.includes("__msbAliased([[a0, \"parameter 'n'\"]], [[a1.base, a1.off, a1.len, \"parameter 'xs'\"]], \"poke\");");
	const lone = modeBindings(["bump", "grow", "maybe"]);
	assert !textOf(lone).includes("__msbAliased(") && !lone.prelude.includes("__msbAliased");
}

test "js side: a kept callback called during a ref or out call throws naming the parameter, and only a program that keeps one carries the guard" {
	const kept = modeBindings(["listen", "bump", "fill"]);
	const code = textOf(kept);
	assert code.includes("\tconst cell = __msb.cell; __msb.cell = \"a kept callback was called while 'bump' holds a copy of its ref parameter 'n', so JS would see the variable as it was before the call and a write to it would be lost: call the callback from a function without ref or out parameters\";");
	assert code.includes("holds a copy of its out parameter 'lvl'");
	assert code.includes("\t\t__msb.cell = cell;\n");
	assert kept.prelude.includes("\t\t\tif (this.cell !== null) throw new Error(this.cell);");
	assert kept.prelude.includes("\t\tcell: null,");
	const lent = modeBindings(["bump"]);
	assert !textOf(lent).includes("__msb.cell") && !lent.prelude.includes("this.cell");
	const noCells = modeBindings(["listen"]);
	assert !noCells.prelude.includes("this.cell");
}

test "js side: a checked ref or out parameter is tested as a cell, then by its value, and an out enum by its storage range, because an unassigned one holds 0" {
	const code = textOf(modeBindings(["bump", "fill", "maybe"], true));
	assert code.includes("function bundled_bump(a0) {\n\t__msbCell(a0, \"ref int32 as [object, key]\", \"bump\", \"parameter 'n'\");\n\t__msbInt(a0[0][a0[1]], \"number\", -2147483648, 2147483647, \"int32\", \"bump\", \"parameter 'n'\");\n\tif (__msb.lent !== 0) __msb.enter();"), code;
	assert code.includes("\t__msbCell(a0, \"out Level as [object, key]\", \"fill\", \"parameter 'lvl'\");\n\t__msbInt(a0[0][a0[1]], \"number\", 0, 255, \"uint8\", \"fill\", \"parameter 'lvl'\");\n");
	assert code.includes("\t__msbCell(a1, \"out string as [object, key]\", \"fill\", \"parameter 's'\");\n\t__msbType(a1[0][a1[1]], \"string\", \"string\", \"fill\", \"parameter 's'\");\n");
	assert code.includes("\t__msbCell(a0, \"ref int32 | null as [object, key]\", \"maybe\", \"parameter 'n'\");\n\tif (a0[0][a0[1]] != null) __msbInt(a0[0][a0[1]], ");
	const p = modeBindings(["bump"], true).prelude;
	assert checkGlueBody(p, "__msbCell").startsWith("function __msbCell(v, t, f, p) {\n\tif (!Array.isArray(v) || v.length !== 2 || typeof v[0] !== \"object\" || v[0] === null) throw __msbBad(f, p, t, v);\n");
}

function jsCallOf(name: string, native: string): JsCall {
	const callback: BoundaryCallback = {
		params: [BoundaryKind.F64, BoundaryKind.String],
		nullables: [false, false],
		elements: [BoundaryKind.Void, BoundaryKind.Void],
		modes: [BoundaryMode.Copied, BoundaryMode.Copied],
		enums: [null, null],
		result: BoundaryKind.I32,
		resultEnum: null,
		signature: "i_ds",
	};
	return { modulePath: "/p/calc.ms", name, exported: false, native, callback };
}

test "a JS function wasm calls: a fixed slot the prelude fills, behind a wasm function that rethrows its throw" {
	const call = jsCallOf("jsMeasure", "measure(#, #)");
	const m = manifestFrom(KEPT, ["sum"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call], jsCallsChecked: true });
	assert b.prelude.includes("__msb.push((x0, x1, x2) => __msbInt(((a0, a1) => (measure(a0, a1)))(x0, __msbDec(x1, x2)), \"number\",");
	assert b.prelude.includes("\"jsMeasure\", \"result\"));\nconst __msbMod = await");
	assert b.prelude.includes("throw new Error(s < 1 ? (\"a kept callback was called while '\" + this.span");
	assert b.prelude.includes("function __msbInt(");
	assert textOf(b).includes("__msb.span = \"sum\";");
	const unchecked = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call] });
	assert unchecked.prelude.includes("__msb.push((x0, x1, x2) => ((a0, a1) => (measure(a0, a1)))(x0, __msbDec(x1, x2)));");
	const e = wasmEntrySource(m.functions, (p: string) => "./calc", [call.callback]);
	assert e.jsCalls.includes("export function msbJs0(a0: float64, a1: string): int32 { const w = msb_cb_i_ds(0, a0, msbStrPtr(a1), a1.asBytes().length); msbCheck(); return w; }");
	assert e.jsCalls.includes('@exportName("msb_fail")');
	assert !e.source.includes("msb_fail") && !e.source.includes("msbCheck");
	assert e.jsLibrary.includes("\tmsb_cb_i_ds: (id, a0, a1p, a1l) =>");
	assert e.exportedFunctions.includes("_msb_fail") && e.exportedFunctions.includes("_malloc");
	const beside = wasmEntrySource(manifestOf(["evaluate"]).functions, (p: string) => "./calc", [call.callback]);
	assert beside.source.includes('import { msbCheck } from "./msbJsCalls";') && !beside.source.includes("msb_fail");
	assert wasmEntrySource(m.functions, (p: string) => "./calc").jsCalls == "";
	const titled: JsCall = { modulePath: "/p/calc.ms", name: "jsTitle", exported: false, native: "String(#)", callback: { params: [BoundaryKind.I32], nullables: [false], elements: [BoundaryKind.Void], modes: [BoundaryMode.Copied], enums: [null], result: BoundaryKind.String, resultEnum: null, signature: "s_i" } };
	const t = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [titled], jsCallsChecked: true });
	assert t.prelude.includes("__msb.push((x0) => __msbEncOwned(__msbType(((a0) => (String(a0)))(x0), \"string\", \"string\", \"jsTitle\", \"result\")));");
	const te = wasmEntrySource(m.functions, (p: string) => "./calc", [titled.callback]);
	assert te.jsCalls.includes("export function msbJs0(a0: int32): string { const w = msb_cb_s_i(0, a0); msbCheck(); return msbStrOwned(w); }");
	assert te.jsCalls.includes("extern function msbStrOwned(block: int32): string;");
}

test "a JS function wasm awaits: the adapter hands its promise to the registry, which settles a wasm promise through an export per result shape" {
	const awaited = (name: string, result: BoundaryKind, resultNullable: boolean): JsCall => {
		return { modulePath: "/p/calc.ms", name, exported: false, native: name, callback: { params: [BoundaryKind.I32], nullables: [false], elements: [BoundaryKind.Void], modes: [BoundaryMode.Copied], enums: [null], result, resultEnum: null, resultNullable, resultAwaited: true, signature: "v_ii" } };
	};
	const calls = [awaited("jsText", BoundaryKind.String, false), awaited("jsMaybe", BoundaryKind.I64, true), awaited("jsDone", BoundaryKind.Void, false), awaited("jsOther", BoundaryKind.String, false)];
	const m = manifestFrom(KEPT, ["sum"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: calls, jsCallsChecked: true });
	assert b.prelude.includes("__msb.push((x0, x1) => { const r = ((a0) => (jsText(a0)))(x1); __msb.wait(x0, r, \"String\", (v) => { const b = __msbEncOwned(__msbType(v, \"string\", \"string\", \"jsText\", \"result\")); return [b, __msbLen]; }); });");
	assert b.prelude.includes("__msb.wait(x0, r, \"I64N\", (v) => v == null ? [0, 0n] : [1, __msbWide(v, true, \"int64\", \"jsMaybe\", \"result\")]); });");
	assert b.prelude.includes("__msb.wait(x0, r, \"Void\", () => []); });");
	assert b.prelude.includes("\t\twait(id, p, k, w) {") && b.prelude.includes("this.back(() => __msbMod[\"_msb_got_\" + k](id, ...a));");
	assert b.prelude.includes("\t\t\t\tpending = [e, m];") && b.prelude.includes("__msbMod[\"_msb_lost_\" + k](id, b, __msbLen);");
	const none = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [jsCallOf("jsMeasure", "measure(#, #)")] });
	assert !none.prelude.includes("wait(id, p, k, w)");
	const e = wasmEntrySource(m.functions, (p: string) => "./calc", calls.map((c) => c.callback));
	assert e.jsCalls.includes("export function msbJs0(a0: int32): Promise<string> { const w = msbWaitNext(); msb_cb_v_ii(0, w, a0); msbCheck(); return msbWaited_String(w); }");
	assert e.jsCalls.includes("export function msbJs1(a0: int32): Promise<int64 | null> { const w = msbWaitNext(); msb_cb_v_ii(1, w, a0); msbCheck(); return msbWaited_I64N(w); }");
	assert e.jsCalls.includes("export function msbJs2(a0: int32): Promise<void> {") && e.jsCalls.includes("const msbWait_Void = new Map<int32, () => void>();");
	assert e.jsCalls.split("function msbWaited_String(").length == 2;
	assert e.jsCalls.includes("export function msb_got_String(id: int32, vPtr: uint32, vLen: int32): void {") && e.jsCalls.includes("\tresolve(msbStrAdopt(vPtr, vLen));");
	assert e.jsCalls.includes("export function msb_got_I64N(id: int32, vSome: int32, v: int64): void {") && e.jsCalls.includes("\tresolve((vSome != 0 ? v : null));");
	assert e.jsCalls.includes("export function msb_lost_Void(id: int32, ptr: uint32, len: int32): void {") && e.jsCalls.includes("\treject(msbStrAdopt(ptr, len));");
	for (const name of ["_msb_got_String", "_msb_lost_String", "_msb_got_I64N", "_msb_lost_I64N", "_msb_got_Void", "_msb_lost_Void"]) assert e.exportedFunctions.includes(name), name;
}

test "a JS object wasm holds: the adapter reads it from its slot and holds a result, and the wasm half keeps one object per slot" {
	const call = (name: string, params: BoundaryKind[], objects: (string | null)[], resultObject: string | null, resultNullable: boolean, resultAwaited: boolean, signature: string): JsCall => {
		const callback: BoundaryCallback = { params, nullables: params.map((p) => false), elements: params.map((p) => BoundaryKind.Void), modes: params.map((p) => BoundaryMode.Copied), enums: params.map((p) => null), result: BoundaryKind.I32, resultEnum: null, resultNullable, resultAwaited, objects, resultObject, signature };
		return { modulePath: "/p/calc.ms", name, exported: false, native: name, callback };
	};
	const calls = [
		call("jsHit", [BoundaryKind.I32], ["Bag"], null, false, false, "i_i"),
		call("jsBag", [BoundaryKind.String], [null], "Bag", false, false, "i_s"),
		call("jsFind", [BoundaryKind.String], [null], "Bag", true, false, "i_is"),
		call("jsLater", [BoundaryKind.I32], [null], "Bag", false, true, "v_ii"),
	];
	const m = manifestFrom(KEPT, ["sum"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: calls, jsCallsChecked: true });
	assert b.prelude.includes("((a0) => (jsHit(a0)))(__msb.obj(x0))");
	assert b.prelude.includes("__msb.hold(__msbObj(((a0) => (jsBag(a0)))(__msbDec(x0, x1)), \"Bag\", \"jsBag\", \"result\"))");
	assert b.prelude.includes("const v = __msb.hold(__msbObj(r, \"Bag\", \"jsFind\", \"result\"));");
	assert b.prelude.includes("__msb.wait(x0, r, \"Obj_Bag\", (v) => [__msb.hold(__msbObj(v, \"Bag\", \"jsLater\", \"result\"))]);");
	assert b.prelude.includes("\tconst held = new Map();") && b.prelude.includes("\t\thold(v) {") && b.prelude.includes("\t\tdrop(id) {");
	const none = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [jsCallOf("jsMeasure", "measure(#, #)")] });
	assert !none.prelude.includes("hold(v)") && !none.prelude.includes("const held");
	const e = wasmEntrySource(m.functions, (p: string) => "./calc", calls.map((c) => c.callback));
	assert e.jsCalls.includes("export class MsbObj { msbId: int32 = 0; }") && e.jsCalls.includes("\tmsb_obj_free(o.msbId);");
	assert e.jsCalls.includes("export function msbJs0(a0: Bag): int32 { const w = msb_cb_i_i(0, a0.msbId);");
	assert e.jsCalls.includes("export function msbJs1(a0: string): Bag {") && e.jsCalls.includes("msbCheck(); return msbObjOf_Bag(w); }");
	assert e.jsCalls.includes("export function msbJs2(a0: string): Bag | null {") && e.jsCalls.includes("return (msbSome() != 0 ? msbObjOf_Bag(w) : null); }");
	assert e.jsCalls.includes("export function msbJs3(a0: int32): Promise<Bag> {") && e.jsCalls.includes("export function msb_got_Obj_Bag(id: int32, v: int32): void {") && e.jsCalls.includes("\tresolve(msbObjOf_Bag(v));");
	assert e.jsLibrary.includes("msb_obj_free: (a0) => { try { return Module['msb'].drop(a0); }");
	const plain = wasmEntrySource(m.functions, (p: string) => "./calc", [jsCallOf("jsMeasure", "measure(#, #)").callback]);
	assert !plain.jsCalls.includes("MsbObj") && !plain.jsLibrary.includes("msb_obj_free");
}

test "a JS object's members: a view class per declared class carries the members wasm-placed code uses, a subclass extends its parent's view, and one kind call picks the class of an object wasm has not seen" {
	const member = (cls: string, access: HeldAccess, name: string, params: BoundaryKind[], objects: (string | null)[], result: BoundaryKind, resultObject: string | null, signature: string): BoundaryCallback => {
		return {
			params,
			nullables: params.map((p) => false),
			elements: params.map((p) => BoundaryKind.Void),
			modes: params.map((p) => BoundaryMode.Copied),
			enums: params.map((p) => null),
			result,
			resultEnum: null,
			resultNullable: false,
			resultAwaited: false,
			objects,
			resultObject,
			held: { cls, access, name },
			signature,
		};
	};
	const calls = [
		member("Animal", HeldAccess.Call, "speak", [BoundaryKind.I32, BoundaryKind.F64], ["Animal", null], BoundaryKind.String, null, "s_id"),
		member("Animal", HeldAccess.Get, "legs", [BoundaryKind.I32], ["Animal"], BoundaryKind.F64, null, "d_i"),
		member("Animal", HeldAccess.Set, "name", [BoundaryKind.I32, BoundaryKind.String], ["Animal", null], BoundaryKind.Void, null, "v_is"),
		member("Dog", HeldAccess.New, "constructor", [BoundaryKind.String], [null], BoundaryKind.I32, "Dog", "i_s"),
		member("Animal", HeldAccess.Static, "kind", [], [], BoundaryKind.String, null, "s_"),
		member("", HeldAccess.Kind, "", [BoundaryKind.I32], ["Animal"], BoundaryKind.I32, null, "i_i"),
	];
	const m = manifestFrom(KEPT, ["sum"]);
	const e = wasmEntrySource(m.functions, (p: string) => "./calc", calls, "./msbJsCalls", [], [{ name: "Animal", parent: null }, { name: "Dog", parent: "Animal" }]);
	const js = e.jsCalls;
	assert js.includes("export class MsbObj { msbId: int32 = 0; }");
	assert js.includes("export class Animal extends MsbObj {");
	assert js.includes("export class Dog extends Animal {");
	assert js.indexOf("export class Animal ") < js.indexOf("export class Dog ");
	assert js.includes("\tspeak(a1: float64): string { return msbJs0(this, a1); }");
	assert js.includes("\tget legs(): float64 { return msbJs1(this); }");
	assert js.includes("\tset name(a1: string): void { msbJs2(this, a1); }");
	assert js.includes("\tstatic kind(): string { return msbJs4(); }");
	assert js.includes("\tconstructor(a0: string | null = null) {") && js.includes("if (!msbAdopting) {");
	assert js.includes("this.msbId = msbJs3(a0 as string);");
	assert js.includes("export function msbJs3(a0: string): int32 { const w = msb_cb_i_s(3, msbStrPtr(a0), a0.asBytes().length); msbCheck(); return w; }");
	assert !js.includes("msbJs5");
	assert js.includes("const k = msb_cb_i_i(5, id);");
	assert js.includes("const o = live != null ? live.value() : msbObjAdopt(id, msbKind(id, 2));");
	assert js.includes("export function msbObjOf_Animal(id: int32): Animal {");
	assert js.includes("function onDestroy(this o: Dog): void {}");
}

const HELD_EXPORTS = `
extern class Bag {}
export function touch(b: Bag): Bag { return b; }
export function pick(a: Bag | null, n: int32): Bag | null { return a; }
export function seen(b: Bag): int32 { return 1; }
export function each(see: (b: Bag) => Bag): void {}
export async function later(b: Bag): Promise<Bag> { return b; }
`;

function heldManifest(names: string[]): Manifest {
	const ctx = checkSource(HELD_EXPORTS);
	if (ctx == null) throw new Error("internal: test source did not check");
	const exps: ExportedSymInfo[] = [];
	for (const n of names) {
		exps.push(buildExportInfo(lookupSymbol(ctx.table, n)!, null as unknown as ExtensionRegistry, "/p/calc.ms", null as unknown as CheckerContext));
	}
	const m = manifestFor("/p/calc.ms", "/p/app.ms", exps, names, (t) => t.sym != null && t.sym!.name == "Bag" ? "Bag" : null);
	if (m.errors.length > 0) throw new Error("internal: " + m.errors.map((e) => e.message).join("; "));
	return m;
}

test "a JS object through an exported function: JS holds the argument right before the call and reads the result from its slot inside the call" {
	const m = heldManifest(["touch", "pick", "seen"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => name == "bundled_touch" });
	assert textOf(b).includes("\t__msbObj(a0, \"Bag\", \"touch\", \"parameter 'b'\");");
	assert textOf(b).includes("const o0 = __msb.hold(a0); try { __msbMod._msb_calc_touch(o0); } catch (e) { throw __msb.die(e); }");
	assert textOf(b).includes("const o0 = a0 == null ? 0 : __msb.hold(a0); try { __msbMod._msb_calc_pick(a0 == null ? 0 : 1, o0, a1); }");
	assert textOf(b).includes("\tlet r = null;") && textOf(b).includes("__msb.takes.push((x) => { r = __msb.obj(x); }) - 1;");
	assert textOf(b).includes("const o0 = __msb.hold(a0); try { v = __msbMod._msb_calc_seen(o0); }");
	assert b.prelude.includes("\t\thold(v) {") && b.prelude.includes("\t\tdrop(id) {");
	const e = wasmEntrySource(m.functions, (p: string) => "./calc");
	assert e.source.includes("import { Bag, msbObjOf_Bag } from \"./msbJsCalls\";");
	assert e.source.includes("export function msb_calc_touch(b: int32): void {") && e.source.includes("\t\tconst r = msbm0_touch(msbObjOf_Bag(b));") && e.source.includes("\t\tmsb_rs_i(r.msbId);");
	assert e.source.includes("export function msb_calc_pick(aSome: int32, a: int32, n: int32): void {") && e.source.includes("msbm0_pick((aSome != 0 ? msbObjOf_Bag(a) : null), n);");
	assert e.source.includes("\t\tif (r != null) {\n\t\t\tmsb_rs_i(r.msbId);\n\t\t}");
	assert e.source.includes("export function msb_calc_seen(b: int32): int32 {") && e.source.includes("return msbm0_seen(msbObjOf_Bag(b));");
	assert e.jsCalls.includes("export class MsbObj { msbId: int32 = 0; }") && e.jsCalls.includes("export function msbObjOf_Bag(id: int32): Bag {") && !e.jsCalls.includes("msbJs0");
	assert e.jsLibrary.includes("\tmsb_rs_i: (a0) => Module['msb'].takes.pop()(a0),") && e.jsLibrary.includes("msb_obj_free: (a0) =>");
}

test "a JS object through a callback and a Promise of an exported function: the entry's closure and its pending map use the glue module's class" {
	const m = heldManifest(["each", "later"]);
	const e = wasmEntrySource(m.functions, (p: string) => "./calc");
	assert e.source.includes("import { msbCheck, Bag, msbObjOf_Bag } from \"./msbJsCalls\";") && !e.source.includes("export function msb_fail(");
	assert e.source.includes("(a0: Bag): Bag => { const w = msb_cb_i_i(see, a0.msbId); msbCheck(); return msbObjOf_Bag(w); }");
	assert e.source.includes("const msbPend_msb_calc_later = new Map<int32, Bag>();");
	assert e.source.includes("export function msb_calc_later_take(msbSlot: int32): void {") && e.source.includes("\t\tmsb_rs_i(r.msbId);");
	assert e.jsCalls.includes("export function msb_fail(ptr: uint32, len: int32): void {");
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false });
	assert textOf(b).includes("__msb.push((x0) => __msb.hold(a0(__msb.obj(x0))))");
	assert textOf(b).includes("function bundled_later$start(a0, a1) {") && textOf(b).includes("const o1 = __msb.hold(a1); try { __msbMod._msb_calc_later(a0, o1); }");
}

test "js side: a Vec of strings crosses as a table of owned string blocks and their lengths, two Vec columns wasm adopts, and is read back by a taker over the same two columns" {
	const code = textOf(rowsBindings());
	assert code.includes("\t\tconst r0 = a0;\n\t\ts0_0 = []; const l0_0 = [];\n\t\tfor (const e of r0) { const v = e; { s0_0.push(__msbEncOwned(v)); l0_0.push(__msbLen); } }\n");
	assert code.includes("\t\te0_0 = __msbCopyInOwned(s0_0, 0, s0_0.length, Uint32Array); e0_0n = __msbLen;\n\t\te0_1 = __msbCopyInOwned(l0_0, 0, l0_0.length, Int32Array); e0_1n = __msbLen;\n");
	assert code.includes("__msbMod._msb_calc_names(e0_0, e0_0n, e0_1, e0_1n, a1);");
	assert code.includes("\tif (s0_0 && !sent) for (const q of s0_0) if (q) __msbMod._free(q);\n\tif (e0_0 && !sent) __msbMod._free(e0_0);\n");
	assert code.includes("(x0, x1, x2, x3) => { const c0 = __msbVecOut(x0 >>> 0, x1, Uint32Array, false), c1 = __msbVecOut(x2 >>> 0, x3, Int32Array, false); const o = []; for (let i = 0; i < c0.length; i++) o.push(__msbDec(c0[i], c1[i])); r = o; }");
	assert code.includes("let s0_0, e0_0, e0_0n, e0_1, e0_1n, sent = false;");
}

test "js side: a nullable Vec of strings is sent as an empty table with its presence flag first, and a nullable result starts as null" {
	const code = textOf(rowsBindings());
	assert code.includes("\t\tconst r0 = a0 ?? [];\n");
	assert code.includes("__msbMod._msb_calc_maybeNames(a0 == null ? 0 : 1, e0_0, e0_0n, e0_1, e0_1n);");
	assert code.includes("function bundled_maybeNames(a0) {\n\tif (__msb.lent !== 0) __msb.enter();\n\tlet r = null;\n");
}

test "js side: a Vec of structs is one Vec column per scalar leaf, a flag column before each nullable leaf, and a pointer and a length column per string leaf, in leaf order" {
	const code = textOf(rowsBindings());
	assert code.includes("const q0_2 = r0.map((e) => e.n);\n\t\te0_2 = __msbCopyInOwned(q0_2, 0, q0_2.length, Int32Array); e0_2n = __msbLen;\n");
	assert code.includes("const q0_3 = r0.map((e) => e.tone);\n\t\te0_3 = __msbCopyInOwned(q0_3, 0, q0_3.length, Uint8Array); e0_3n = __msbLen;\n");
	assert code.includes("const q0_4 = r0.map((e) => e.at.x);");
	assert code.includes("const q0_5 = r0.map((e) => e.at.y == null ? 0 : 1);");
	assert code.includes("const q0_6 = r0.map((e) => e.at.y == null ? 0 : e.at.y);");
	assert code.includes("const q0_7 = r0.map((e) => e.note == null ? 0 : 1);");
	assert code.includes("s0_5 = []; const l0_5 = [];\n\t\tfor (const e of r0) { const v = e.note; if (v == null) { s0_5.push(0); l0_5.push(0); } else { s0_5.push(__msbEncOwned(v)); l0_5.push(__msbLen); } }\n");
	assert code.includes("__msbMod._msb_calc_tags(e0_0, e0_0n, e0_1, e0_1n, e0_2, e0_2n, e0_3, e0_3n, e0_4, e0_4n, e0_5, e0_5n, e0_6, e0_6n, e0_7, e0_7n, e0_8, e0_8n, e0_9, e0_9n);");
	assert code.includes("__msbMod._msb_calc_eat(e0_0, e0_0n,");
}

test "js side: a Vec of structs result is rebuilt row by row from its columns, nested fields and null fields included" {
	const code = textOf(rowsBindings());
	assert code.includes("const o = []; for (let i = 0; i < c0.length; i++) o.push({ name: __msbDec(c0[i], c1[i]), n: c2[i], tone: c3[i], at: { x: c4[i], y: c5[i] !== 0 ? c6[i] : null }, note: c7[i] !== 0 ? __msbDec(c8[i], c9[i]) : null }); r = o; }");
}

test "js side: a checked Vec of strings or structs is tested as a list, then element by element and field by field" {
	const code = textOf(rowsBindings(true));
	assert code.includes("\t__msbList(a0, \"Vec<string>\", \"names\", \"parameter 'ws'\");\n\tfor (let k = 0; k < a0.length; k++) { const e = a0[k]; __msbType(e, \"string\", \"string\", \"names\", \"parameter 'ws' element\"); }\n");
	assert code.includes("\tif (a0 != null) __msbList(a0, \"Vec<string>\", \"maybeNames\", \"parameter 'ws'\");\n\tif (a0 != null) for (let k = 0; k < a0.length; k++)");
	assert code.includes("\t__msbList(a0, \"Vec<Tag>\", \"tags\", \"parameter 'ts'\");\n\tfor (let k = 0; k < a0.length; k++) { const e = a0[k]; __msbType(e, \"object\", \"object\", \"tags\", \"parameter 'ts' element\"); __msbType(e.name, \"string\", \"string\", \"tags\", \"parameter 'ts' element field 'name'\");");
	assert code.includes("__msbType(e.at, \"object\", \"object\", \"tags\", \"parameter 'ts' element field 'at'\");");
	assert code.includes("if (e.note != null) __msbType(e.note, \"string\", \"string\", \"tags\", \"parameter 'ts' element field 'note'\");");
	assert code.includes("__msbInt(e.tone, \"number\", 0, 1, \"Tone\", \"tags\", \"parameter 'ts' element field 'tone'\");");
}

function closureCallOf(): JsCall {
	const lent: BoundaryCallback = {
		params: [BoundaryKind.I32, BoundaryKind.String],
		nullables: [false, true],
		elements: [BoundaryKind.Void, BoundaryKind.Void],
		modes: [BoundaryMode.Copied, BoundaryMode.Copied],
		enums: [null, null],
		result: BoundaryKind.String,
		resultEnum: null,
		resultNullable: true,
		signature: "s_iiis",
	};
	const callback: BoundaryCallback = {
		params: [BoundaryKind.I32, BoundaryKind.I32],
		nullables: [false, false],
		elements: [BoundaryKind.Void, BoundaryKind.Void],
		modes: [BoundaryMode.Copied, BoundaryMode.Copied],
		enums: [null, null],
		result: BoundaryKind.Void,
		resultEnum: null,
		signature: "v_ii",
		closures: [null, lent],
		closureNames: ["", "f"],
	};
	return { modulePath: "/p/calc.ms", name: "jsEach", exported: false, native: "each(#, #)", callback };
}

test "a closure lent to a JS function: the adapter wraps it over a liveness cell cleared when the call ends, and goes through the exported-function wrapper" {
	const call = closureCallOf();
	const m = manifestFrom(KEPT, ["sum"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call], jsCallsChecked: true });
	assert b.prelude.includes("__msb.push((...a) => { const k1 = { on: true }; const c1 = (b0, b1) => { if (!k1.on) throw new Error(\"'jsEach' used the closure it was given after the call returned: a closure is lent to a JS function for the call only\"); return __msbFn0_1(a[1], b0, b1); }; try { return ((x0, x1) => { ((a0, a1) => (each(a0, a1)))(x0, c1); })(...a); } finally { k1.on = false; } });"), b.prelude;
	assert b.prelude.includes("function __msbFn0_1(a0, a1, a2) {") || b.prelude.includes("const __msbFn0_1 = function __msbFn0_1(a0, a1, a2) {"), b.prelude;
	assert b.prelude.includes("__msbMod._msb_fn_StringN_I32_NString(");
	assert b.prelude.includes("\"jsEach\", \"argument 2 of closure 'f'\"");
	const dangerous = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call] });
	assert !dangerous.prelude.includes("argument 2 of closure 'f'");
}

test "a closure lent to a JS function: the wasm half keeps a LIFO table per closure shape, lends before the import call and takes it back before the failure check, and exports one trampoline" {
	const call = closureCallOf();
	const m = manifestFrom(KEPT, ["sum"]);
	const e = wasmEntrySource(m.functions, (p: string) => "./calc", [call.callback]);
	const key = "StringN_I32_NString";
	const type = "(a0: int32, a1: string | null) => string | null";
	assert e.jsCalls.includes(`const msbLent_${key}: (${type})[] = [];`), e.jsCalls;
	assert e.jsCalls.includes(`function msbLend_${key}(f: ${type}): int32 { msbLent_${key}.push(f); return (msbLent_${key}.length - 1) as int32; }`);
	assert e.jsCalls.includes(`function msbUnlend_${key}(): void { msbLent_${key}.pop(); }`);
	assert e.jsCalls.includes(`export function msbFn_${key}(id: int32, a0: int32, a1: string | null): string | null { return msbLent_${key}[id](a0, a1); }`);
	assert e.jsCalls.includes(`export function msbJs0(a0: int32, a1: ${type}): void { msb_cb_v_ii(0, a0, msbLend_${key}(a1)); msbUnlend_${key}(); msbCheck(); }`), e.jsCalls;
	assert e.source.includes(`@exportName("msb_fn_${key}")`) && e.source.includes(`msbFn_${key}`), e.source;
	assert e.exportedFunctions.includes(`_msb_fn_${key}`);
	const plain = wasmEntrySource(m.functions, (p: string) => "./calc");
	assert !plain.source.includes("msb_fn_") && !plain.jsCalls.includes("msbLent_");
}

function closureHeldCallOf(): JsCall {
	const color: BoundaryEnum = { name: "Color", low: 0, high: 2 };
	const lent: BoundaryCallback = {
		params: [BoundaryKind.I32, BoundaryKind.I32],
		nullables: [true, false],
		elements: [BoundaryKind.Void, BoundaryKind.Void],
		modes: [BoundaryMode.Copied, BoundaryMode.Copied],
		enums: [null, color],
		result: BoundaryKind.I32,
		resultEnum: color,
		resultNullable: true,
		objects: ["Item", null],
		resultObject: null,
		signature: "i_iiii",
	};
	const callback: BoundaryCallback = {
		params: [BoundaryKind.I32],
		nullables: [false],
		elements: [BoundaryKind.Void],
		modes: [BoundaryMode.Copied],
		enums: [null],
		result: BoundaryKind.Void,
		resultEnum: null,
		signature: "v_i",
		closures: [lent],
		closureNames: ["f"],
	};
	return { modulePath: "/p/calc.ms", name: "jsPaint", exported: false, native: "paint(#)", callback };
}

test "a closure lent to a JS function: a JS object is held and an enum is range checked, the closure taking them through the exported-function wrapper" {
	const call = closureHeldCallOf();
	const m = manifestFrom(KEPT, ["sum"]);
	const b = jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: [call], jsCallsChecked: true });
	assert b.prelude.includes("__msb.hold("), b.prelude;
	assert b.prelude.includes("\"jsPaint\", \"argument 2 of closure 'f'\""), b.prelude;
	assert b.prelude.includes("__msbInt(a2, \"number\", 0, 2, \"Color\""), b.prelude;
	assert b.prelude.includes("__msbObj(a1, \"Item\", \"jsPaint\", \"argument 1 of closure 'f'\")"), b.prelude;
	assert b.prelude.includes("__msbMod._msb_fn_"), b.prelude;
}

test "a closure lent to a JS function: the table is keyed by the wire shape and the class, and an enum is lent through a cast at the call that knows it" {
	const call = closureHeldCallOf();
	const m = manifestFrom(KEPT, ["sum"]);
	const e = wasmEntrySource(m.functions, (p: string) => "./calc", [call.callback], "./calls", ["/p/calc.ms"]);
	const key = "I32N_NObj_Item_I32";
	assert e.jsCalls.includes(`const msbLent_${key}: (`), e.jsCalls;
	assert e.jsCalls.includes(`export function msbFn_${key}(id: int32, a0: `), e.jsCalls;
	assert e.jsCalls.includes("(w1 as msbj0_Color)"), e.jsCalls;
	assert e.jsCalls.includes("import { Color as msbj0_Color }"), e.jsCalls;
	assert e.source.includes(`@exportName("msb_fn_${key}")`), e.source;
	assert !e.source.includes("msbm0_Color") && !e.source.includes("msbj0_Color"), e.source;
}

function keptInner(held: boolean): BoundaryCallback {
	const color: BoundaryEnum = { name: "Color", low: 0, high: 2 };
	if (!held) {
		return {
			params: [BoundaryKind.I32],
			nullables: [false],
			elements: [BoundaryKind.Void],
			modes: [BoundaryMode.Copied],
			enums: [null],
			result: BoundaryKind.Void,
			resultEnum: null,
			signature: "v_i",
		};
	}
	return {
		params: [BoundaryKind.I32, BoundaryKind.I32, BoundaryKind.String],
		nullables: [false, false, false],
		elements: [BoundaryKind.Void, BoundaryKind.Void, BoundaryKind.Void],
		modes: [BoundaryMode.Copied, BoundaryMode.Copied, BoundaryMode.Copied],
		enums: [null, color, null],
		result: BoundaryKind.Void,
		resultEnum: null,
		objects: ["Item", null, null],
		signature: "v_iis",
	};
}

function keptCallOf(name: string, native: string, lentFirst: boolean, held: boolean): JsCall {
	const outer: BoundaryKind[] = [BoundaryKind.I32, BoundaryKind.I32];
	const closures: (BoundaryCallback | null)[] = [null, keptInner(held)];
	const kept = [false, true];
	const names = ["", "f"];
	if (lentFirst) {
		outer.push(BoundaryKind.I32);
		closures.push(keptInner(false));
		kept.push(false);
		names.push("g");
	}
	const callback: BoundaryCallback = {
		params: outer,
		nullables: outer.map((k) => false),
		elements: outer.map((k) => BoundaryKind.Void),
		modes: outer.map((k) => BoundaryMode.Copied),
		enums: outer.map((k) => null),
		result: BoundaryKind.Void,
		resultEnum: null,
		signature: lentFirst ? "v_iii" : "v_ii",
		closures,
		keptClosures: kept,
		closureNames: names,
	};
	return { modulePath: "/p/calc.ms", name, exported: false, native, callback };
}

function keptBindings(calls: JsCall[], checked: boolean): JsBindings {
	const m = manifestFrom(KEPT, ["sum"]);
	return jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false, jsCalls: calls, jsCallsChecked: checked });
}

test "a kept closure handed to a JS function: one JS function per owner id, whose liveness cell only wasm's drop clears, through the exported-function wrapper" {
	const b = keptBindings([keptCallOf("jsOn", "on(#, #)", false, false)], true);
	const text = "(x0, x1) => { ((a0, a1) => (on(a0, a1)))(x0, __msb.fn(x1, (k) => (b0) => { if (!k.on) throw new Error(\"'jsOn' used a function after wasm dropped its last reference to it\"); return __msbFnK0_1(x1, b0); })); }";
	assert b.prelude.includes(`__msb.push(${text});`), b.prelude;
	assert b.prelude.includes("function __msbFnK0_1(a0, a1) {") || b.prelude.includes("const __msbFnK0_1 = function __msbFnK0_1(a0, a1) {"), b.prelude;
	assert b.prelude.includes("__msbMod._msb_fnk_0_1("), b.prelude;
	assert b.prelude.includes("\"jsOn\", \"argument 1 of closure 'f'\""), b.prelude;
	const dangerous = keptBindings([keptCallOf("jsOn", "on(#, #)", false, false)], false);
	assert dangerous.prelude.includes("if (!k.on) throw new Error("), dangerous.prelude;
	assert !dangerous.prelude.includes("argument 1 of closure 'f'"), dangerous.prelude;
}

test "a kept closure beside a lent one: each parameter takes its own branch and its own wrapper, and only the lent one is cleared when the call ends" {
	const b = keptBindings([keptCallOf("jsBoth", "both(#, #, #)", true, false)], true);
	assert b.prelude.includes("__msb.fn(x1, (k) => (b0) => {"), b.prelude;
	assert b.prelude.includes("return __msbFnK0_1(x1, b0); })"), b.prelude;
	assert b.prelude.includes("const k2 = { on: true }; const c2 = (b0) => { if (!k2.on) throw new Error(\"'jsBoth' used the closure it was given after the call returned"), b.prelude;
	assert b.prelude.includes("return __msbFn0_2(a[2], b0); }; try {"), b.prelude;
	assert b.prelude.includes("finally { k2.on = false; }"), b.prelude;
	assert !b.prelude.includes("k1.on = false"), b.prelude;
	assert b.prelude.includes("__msbMod._msb_fnk_0_1(") && b.prelude.includes("__msbMod._msb_fn_Void_I32("), b.prelude;
}

test "a kept closure taking a JS object, an enum and a string checks and converts them like a lent one, and a member, constructor or static call reaches it the same way" {
	for (const native of ["#.each(#)", "new Box(#, #)", "Box.make(#, #)"]) {
		const b = keptBindings([keptCallOf("jsPaint", native, false, true)], true);
		assert b.prelude.includes("__msb.fn(x1, (k) => (b0, b1, b2) => {"), b.prelude;
		assert b.prelude.includes("return __msbFnK0_1(x1, b0, b1, b2); })"), b.prelude;
		assert b.prelude.includes("__msbObj(a1, \"Item\", \"jsPaint\", \"argument 1 of closure 'f'\")"), b.prelude;
		assert b.prelude.includes("__msbInt(a2, \"number\", 0, 2, \"Color\""), b.prelude;
		assert b.prelude.includes("__msbEnc("), b.prelude;
	}
}

test "the registry carries the kept closures' functions in every prelude, so wasm's unconditional free always finds an unfn" {
	const none = bindingsFor(["twice"]).prelude;
	assert none.includes("\tconst fns = new Map();"), none;
	assert none.includes("\t\tfn(id, make) {") && none.includes("\t\tunfn(id) {"), none;
	assert none.includes("e = { on: true };\n\t\t\t\te.f = make(e);\n\t\t\t\tfns.set(id, e);"), none;
	assert none.includes("e.on = false;\n\t\t\tfns.delete(id);"), none;
	assert !none.includes("__msbMod._msb_fnk_"), none;
	assert !none.slice(none.indexOf("\t\tunfn(id) {"), none.indexOf("\t\tleave() {")).includes("__msbMod");
	assert keptBindings([keptCallOf("jsOn", "on(#, #)", false, false)], false).prelude.includes("\t\tunfn(id) {");
}

const KEPT_RUN = `
const log = [];
const saved = [];
globalThis.on = (n, f) => { saved.push(f); };
const ok = (c, m) => { if (!c) throw new Error(m); };
const thrown = (f) => { try { f(); } catch (e) { return e; } return null; };
const adapter = __msb.cb(0);
const DROPPED = "'jsOn' used a function after wasm dropped its last reference to it";
adapter(1, 100);
adapter(2, 100);
ok(saved[0] === saved[1], "the same owner must reach JS as the same function");
adapter(3, 200);
ok(saved[2] !== saved[0], "two owners must be two functions");
saved[0](7);
ok(JSON.stringify(log) === JSON.stringify([[100, 7]]), "a call forwards the id and its arguments: " + JSON.stringify(log));
__msb.unfn(100);
const err = thrown(() => saved[0](8));
ok(err !== null && err.message === DROPPED, "after the drop the old function must throw by name: " + err);
ok(log.length === 1, "a dropped function must not enter wasm");
adapter(4, 100);
ok(saved[3] !== saved[0], "a new owner at a reused id is a new function");
saved[3](9);
ok(log.length === 2 && log[1][0] === 100 && log[1][1] === 9, "the new function works: " + JSON.stringify(log));
ok(thrown(() => saved[0](10)).message === DROPPED, "the old function still throws beside the new one");
ok(log.length === 2, "the old function still must not enter wasm");
__msb.unfn(999);
__msb.unfn(200);
ok(thrown(() => saved[2](1)).message === DROPPED, "a second owner drops on its own");
const boom = thrown(() => saved[3](13));
ok(boom !== null && String(boom.message).includes("boom"), "a throw of the wasm function must cross: " + boom);
console.log("ok");
`;

test "a kept closure handed to a JS function, run in node over a stub module: one function per owner, dead after unfn without entering wasm, a reused id gets a fresh function" {
	const prelude = keptBindings([keptCallOf("jsOn", "on(#, #)", false, false)], true).prelude;
	const at = prelude.indexOf("const __msbMod = await");
	const from = prelude.indexOf("\n", at) + 1;
	const to = prelude.indexOf("__msbMod._MsMain();");
	assert at > 0 && to > from;
	const stub = "const __msbMod = { _malloc() { return 16; }, HEAPU8: new Uint8Array(65536), _msb_fnk_0_1(id, a1) { log.push([id, a1]); if (a1 === 13) throw new Error(\"boom\"); } };\n";
	const head = "const log = [];\n";
	const dir = "out/jsSideGlue/";
	assert ensureDir(dir).ok;
	const file = dir + "keptClosure.mjs";
	assert writeFile(file, head + prelude.slice(0, at) + stub + prelude.slice(from, to) + KEPT_RUN.replace("const log = [];\n", "")).ok;
	const r = execFileResult("node", [file]);
	if (!r.started) throw new Error("could not start node");
	assert r.exitCode == 0 && r.signal == 0, "kept closure run failed: " + r.errorOutput + r.output;
	assert r.output.trim() == "ok", r.output;
}
