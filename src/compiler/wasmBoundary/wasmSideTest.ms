import { ExtensionRegistry, buildExportInfo, ExportedSymInfo, CheckerContext, stdSymbol, instantiationOf } from "../../checker/context";
import { lookupSymbol } from "../../checker/symbol";
import { checkSource } from "../../test/handoff/helpers";
import { BoundaryKind } from "./boundaryKinds";
import { BoundaryCallback, BoundaryEnum, BoundaryMode, HeldAccess, Manifest, manifestFor } from "./manifest";
import { JsBindings, jsBindings } from "./jsSide";
import { wasmEntrySource, ledgerEntryLines, LEDGER_EXPORT } from "./wasmSide";
import { preludeFor } from "./jsGlue";

function textOf(b: JsBindings): string {
	const awaited = b.prelude.indexOf("\n", b.prelude.indexOf("let __msbTop = ")) + 1;
	const bound = b.prelude.slice(awaited, b.prelude.indexOf("__msbMod._MsMain();"));
	return bound + b.modules.map((m) => m.code).join("");
}

const SOURCE = `
struct Point { x: float64; y: float64; }
struct Label { at: Point; text: string; count: int32; }
export function tag(l: Label): Label { return l; }
export function mid(p: Point): Point { return p; }
export function scale(xs: Vec<float32>, k: float32): Vec<uint16> { const out: Vec<uint16> = []; return out; }
export function total(xs: Readonly<Span<float32>>): float32 { return 0; }
export function fill(xs: Span<boolean>, at: int32): void {}
export function add64(a: int64, b: int64): int64 { return a + b; }
export function evaluate(value: int32, cb: (x: int32) => int32): int32 { return cb(value) + 1; }
export function tick(cb: () => int32): int32 { return cb() + 1; }
export function isEven(x: uint8): boolean { return x % 2 == 0; }
export function visit(n: int32, cb: (x: int32, y: float64) => void): void { cb(n, 1.5); }
export function twice(s: string): string { return s + s; }
export function banner(): string { return "banner"; }
export function report(cb: (s: string) => int32): int32 { return cb("x"); }
export function nameBy(cb: (n: int32) => string): string { return cb(1); }
export function maybeBy(cb: (n: int32) => string | null): int32 { return 0; }
export function pickBy(cb: (x: int32) => int32 | null): int32 { return 0; }
export function addBy(cb: (a: int32, b: int32) => int32): int32 { return 0; }
export function sumBy(cb: (xs: Readonly<Span<float32>>) => float32): float32 { return 0; }
export function edit(cb: (xs: Span<int32>, at: int32) => void): void {}
export function editFloat(cb: (xs: Span<float32>) => void): void {}
export function label(n: int32): string { return ""; }
export function make(n: int32): Label { return { at: { x: 0, y: 0 }, text: "", count: n }; }
export function bytes(s: string): int32 { return s.length; }
export function ramp(n: int32): Vec<int32> { const out: Vec<int32> = []; return out; }
export function bump(x: int32): int32 { return x + 1; }
export function bump(x: float64): float64 { return x + 0.5; }
export function probeU32(cb: (x: uint32) => uint32): uint32 { return cb(4294967295); }
export function probeU64(cb: (x: uint64) => uint64): uint64 { return cb(18446744073709551615); }
export function rampF(n: int32): Float32Array { return new Float32Array(n); }
export function rampI(n: int32): Int32Array { return new Int32Array(n); }
export function rampF2(n: int32): Float32Array { return new Float32Array(n); }
`;

const NULLABLE = `
struct Pos { x: int32; y: int32 | null; }
export function near(p: Pos): Pos | null { return p; }
struct Item { id: int32; note: string | null; score: float64 | null; ok: boolean | null; at: Pos; }
export function orMinus(a: int32 | null): int32 { return a ?? -1; }
export function widthOf(a: int8 | null): int8 | null { return a; }
export function echoU32(n: uint32 | null): uint32 | null { return n; }
export function halve(x: float64): float64 | null { return x; }
export function parity(n: uint8): boolean | null { return null; }
export function greet(s: string | null): string | null { return s; }
export function headOr(xs: Vec<int32> | null): int32 { return 0; }
export function upTo(n: int32): Vec<float32> | null { return null; }
export function maybeF(n: int32): Float32Array | null { return null; }
export function bump(i: Item | null): Item | null { return i; }
export function replay(cb: (n: int32 | null, s: string | null) => void): void {}
export function replayBig(cb: (f: boolean | null, b: int64 | null) => void): void {}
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
	const m = manifestFor(instantiationOf(ctx), "/p/calc.ms", "/p/app.ms", exps, names, null, stdSymbol(ctx, "Error"));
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

function rowsEntry() {
	return wasmEntrySource(manifestFrom(ROWS, ROW_NAMES, ROW_TYPES).functions, (p: string) => "./calc");
}

function manifestOf(names: string[]): Manifest {
	return manifestFrom(SOURCE, names);
}

function entryFor(names: string[]) {
	return wasmEntrySource(manifestOf(names).functions, (p: string) => "./calc");
}

function nullableEntryFor(names: string[]) {
	return wasmEntrySource(manifestFrom(NULLABLE, names).functions, (p: string) => "./calc");
}

const ARRAY_GROWTH_REFERENCE = '@emit("void* const msbKeepArrayGrowth[] '
	+ '__attribute__((used)) = { (void*)msArrayPrepareAdd };");';

test "wasm entry: scalar-only exports keep array growth addressable" {
	assert entryFor(["isEven"]).source.includes(ARRAY_GROWTH_REFERENCE);
}

test "wasm entry: Vec exports keep array growth addressable" {
	assert entryFor(["scale"]).source.includes(ARRAY_GROWTH_REFERENCE);
}

test "wasm entry: an unsigned callback value crosses its signed wire by its bits, so a value past the signed range does not trap" {
	const s = entryFor(["probeU32", "probeU64"]).source;
	assert s.includes("msbm0_probeU32((a0: uint32): uint32 => { const w = msb_cb_i_i(cb, msbWireU32(a0)); msbCheck(); return msbUnwireU32(w); })");
	assert s.includes("msbm0_probeU64((a0: uint64): uint64 => { const w = msb_cb_j_j(cb, msbWireU64(a0)); msbCheck(); return msbUnwireU64(w); })");
	assert s.includes("function msbWireU32(x: uint32): int32 { return x > 2147483647 ? -((~x) as int32) - 1 : x as int32; }");
	assert s.includes("function msbUnwireU64(w: int64): uint64 { return w < 0 ? ~((-(w + 1)) as uint64) : w as uint64; }");
}

test "wasm entry: one exportName wrapper per function and one import per callback signature" {
	const e = entryFor(["add64", "evaluate", "isEven", "visit"]);
	const s = e.source;
	assert s.includes('import { add64 as msbm0_add64, evaluate as msbm0_evaluate, isEven as msbm0_isEven, visit as msbm0_visit } from "./calc";');
	assert s.includes('@exportName("msb_calc_add64")\nexport function msb_calc_add64(a: int64, b: int64): int64 {\n\ttry {\n\t\treturn msbm0_add64(a, b);\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}');
	assert s.includes("export function msb_calc_evaluate(value: int32, cb: int32): int32 {");
	assert s.includes("msbm0_evaluate(value, (a0: int32): int32 => { const w = msb_cb_i_i(cb, a0); msbCheck(); return w; })");
	assert s.includes("export function msb_calc_isEven(x: uint8): boolean {");
	assert s.includes("(a0: int32, a1: float64): void => { msb_cb_v_id(cb, a0, a1); msbCheck(); }");
	assert s.includes('extern function msb_cb_i_i(id: int32, a0: int32): int32 from "msb_cb_i_i";');
	assert s.includes('int32_t msb_cb_i_i(int32_t id, int32_t a0);');
	assert s.includes('import_name(\\"msb_cb_v_id\\")');
}

const KEPT = `
let saved: (x: int32) => void = (x: int32): void => {};
export function listen(cb: (x: int32) => void): void { saved = cb; }
export function once(cb: (x: int32) => void): void { cb(1); }
`;

const AWAITED = `
export async function relay(cb: (n: int32) => Promise<int32>, n: int32): Promise<int32> { return (await cb(n)) + 1; }
export async function relayText(cb: (s: string) => Promise<string | null>): Promise<int32> { const s = await cb("a"); return s == null ? 0 : 1; }
`;

test "wasm entry: every settlement a callback returning a Promise waits on is exported beside its waiter" {
	const e = wasmEntrySource(manifestFrom(AWAITED, ["relay", "relayText"]).functions, (p: string) => "./calc");
	for (const key of ["I32", "StringN"]) {
		assert e.jsCalls.includes(`export function msb_got_${key}(`), e.jsCalls;
		assert e.exportedFunctions.includes(`_msb_got_${key}`) && e.exportedFunctions.includes(`_msb_lost_${key}`), e.exportedFunctions.join(",");
	}
}

test "wasm entry: a kept callback's closure captures an owner whose destroy frees its slot, a lent one does not" {
	const e = wasmEntrySource(manifestFrom(KEPT, ["listen", "once"]).functions, (p: string) => "./calc");
	const s = e.source;
	assert s.includes("export function msb_calc_listen(cb: int32): void {\n\ttry {\n\t\tconst cbKept = new MsbKept();\n\t\tcbKept.id = cb;\n\t\tmsbm0_listen((a0: int32): void => { msb_cb_v_i(cbKept.id, a0); msbCheck(); });");
	assert s.includes("msbm0_once((a0: int32): void => { msb_cb_v_i(cb, a0); msbCheck(); });");
	assert s.includes("class MsbKept { id: int32 = 0; }\nfunction onDestroy(this k: MsbKept): void { msb_cb_free(k.id); }");
	assert s.includes('extern function msb_cb_free(a0: int32): void from "msb_cb_free";');
	assert e.jsLibrary.includes("\tmsb_cb_free: (a0) => { try { return Module['msb'].pop(a0); } catch (e) { throw Module['msb'].die(e); } },");
	const lent = wasmEntrySource(manifestFrom(KEPT, ["once"]).functions, (p: string) => "./calc");
	assert !lent.source.includes("MsbKept") && !lent.jsLibrary.includes("msb_cb_free");
}

test "wasm entry: a shared callback signature is declared once; exports and library follow the functions" {
	const e = entryFor(["evaluate", "add64"]);
	assert e.source.split("extern function msb_cb_i_i").length == 2;
	assert e.exportedFunctions.join(",") == "_msb_calc_evaluate,_msb_calc_add64,_msb_fail,_msb_exw_reset,_msb_exw_i,_msb_exw_j,_msb_exw_d,_msb_exw_s,_malloc,_free,_MsMain";
	assert e.jsLibrary == "addToLibrary({\n\tmsb_cb_i_i: (id, a0) => { try { return Module['msb'].cb(id)(a0); } catch (e) { return Module['msb'].fail(e, 0); } },\n\tmsb_ex_i: (a0) => { try { return Module['msb'].ex(a0); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_ex_j: (a0) => { try { return Module['msb'].ex(a0); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_ex_f: (a0) => { try { return Module['msb'].ex(a0); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_ex_d: (a0) => { try { return Module['msb'].ex(a0); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_ex_s: (a0p, a0l) => { try { return Module['msb'].exs(a0p, a0l); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_ex_end: (a0) => { try { return Module['msb'].exend(a0); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_wake: (d) => { try { return Module['msb'].wake(d); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_fn_free: (a0) => { try { return Module['msb'].unfn(a0); } catch (e) { throw Module['msb'].die(e); } },\n\tmsb_cb_i_i__postset: \"if (!Module['msb']) throw new Error('msb registry missing: pass { msb } to the wasm module factory');\",\n});\n";
	const plain = entryFor(["add64"]).jsLibrary;
	assert plain.includes("\tmsb_ex_end: (a0) => { try { return Module['msb'].exend(a0); } catch (e) { throw Module['msb'].die(e); } },") && plain.includes("\tmsb_ex_end__postset:");
	assert !plain.includes("msb_cb_");
}

test "wasm entry: a string parameter arrives as ptr and len and is adopted without a copy, a result is handed over by msb_rs_s while it is alive" {
	const e = entryFor(["twice"]);
	const s = e.source;
	assert s.includes("function msbStrFrom(ptr: uint32, len: int32): string {\n\treturn msStringNew(ptr as uint64 as Ptr<uint8> as cstring, len as int64);\n}");
	assert s.includes("extern function msStringAdoptMalloced(block: uint64, length: int64): string;");
	assert s.includes("function msbStrAdopt(ptr: uint32, len: int32): string {\n\treturn msStringAdoptMalloced(ptr as uint64, len as int64);\n}");
	assert s.includes('@exportName("msb_calc_twice")\nexport function msb_calc_twice(sPtr: uint32, sLen: int32): void {\n\ttry {\n\t\tconst r = msbm0_twice(msbStrAdopt(sPtr, sLen));\n\t\tmsb_rs_s(msbStrPtr(r), r.asBytes().length);\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t}\n}');
	assert s.includes('extern function msb_rs_s(a0p: uint32, a0l: int32): void from "msb_rs_s";');
	assert s.includes("void msb_rs_s(uint32_t a0p, int32_t a0l);");
	assert s.includes("msbRet") == false && s.includes("msb_ret_len") == false;
	assert e.jsLibrary.includes("\tmsb_rs_s: (a0p, a0l) => Module['msb'].takes.pop()(a0p, a0l),");
	assert e.exportedFunctions.join(",") == "_msb_calc_twice,_malloc,_free,_MsMain";
	assert e.runtimeMethods.join(",") == "HEAPU8";
	const plain = entryFor(["add64"]);
	assert plain.exportedFunctions.join(",") == "_msb_calc_add64,_MsMain";
	assert plain.runtimeMethods.join(",") == "HEAPU8";
}

test "wasm entry: string results, with or without a parameter, and a struct string leaf each get one result import" {
	const e = entryFor(["twice", "banner", "tag"]);
	assert e.source.includes('@exportName("msb_calc_banner")\nexport function msb_calc_banner(): void {\n\ttry {\n\t\tconst r = msbm0_banner();\n\t\tmsb_rs_s(msbStrPtr(r), r.asBytes().length);\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t}\n}');
	assert e.source.split("extern function msb_rs_s(").length == 2;
	assert e.source.split("extern function msb_rs_ddsi(").length == 2;
	assert e.jsLibrary.split("\n\tmsb_rs_s: ").length == 2 && e.jsLibrary.split("\n\tmsb_rs_ddsi: ").length == 2;
	assert e.exportedFunctions.join(",") == "_msb_calc_twice,_msb_calc_banner,_msb_calc_tag,_malloc,_free,_MsMain";
}

test "wasm entry: a callback string parameter passes ptr and len of a value alive for the call" {
	const e = entryFor(["report"]);
	const s = e.source;
	assert s.includes("msbm0_report((a0: string): int32 => { const w = msb_cb_i_s(cb, msbStrPtr(a0), a0.asBytes().length); msbCheck(); return w; })");
	assert s.includes('extern function msb_cb_i_s(id: int32, a0p: uint32, a0l: int32): int32 from "msb_cb_i_s";');
	assert s.includes("int32_t msb_cb_i_s(int32_t id, uint32_t a0p, int32_t a0l);");
	assert s.includes("msbRet") == false;
	assert e.exportedFunctions.join(",") == "_msb_calc_report,_msb_fail,_msb_exw_reset,_msb_exw_i,_msb_exw_j,_msb_exw_d,_msb_exw_s,_malloc,_free,_MsMain";
	assert e.runtimeMethods.join(",") == "HEAPU8";
}

test "wasm entry: a callback string result arrives as one owned block whose header holds its length, adopted after the failure check" {
	const e = entryFor(["nameBy"]);
	const s = e.source;
	assert s.includes("msbm0_nameBy((a0: int32): string => { const w = msb_cb_s_i(cb, a0); msbCheck(); return msbStrOwned(w); })");
	assert s.includes('extern function msb_cb_s_i(id: int32, a0: int32): int32 from "msb_cb_s_i";');
	assert s.includes("int32_t msb_cb_s_i(int32_t id, int32_t a0);");
	assert s.includes("#define msbStrOwned(b) msStringAdoptMalloced((uint32_t)(b), (b) ? ((msStrPayload*)(uintptr_t)(uint32_t)(b))->cap : 0)");
	assert s.includes("extern function msbStrOwned(block: int32): string;");
	assert e.jsLibrary.includes("\tmsb_cb_s_i: (id, a0) => { try { return Module['msb'].cb(id)(a0); } catch (e) { return Module['msb'].fail(e, 0); } },");
}

test "wasm entry: a nullable callback result passes the address of a presence cell first and is read only when the cell is set" {
	const s = entryFor(["pickBy", "maybeBy"]).source;
	assert s.includes("msbm0_pickBy((a0: int32): int32 | null => { const w = msb_cb_i_ii(cb, msbSomeAt(), a0); msbCheck(); return (msbSome() != 0 ? w : null); })");
	assert s.includes("msbm0_maybeBy((a0: int32): string | null => { const w = msb_cb_s_ii(cb, msbSomeAt(), a0); msbCheck(); return (msbSome() != 0 ? msbStrOwned(w) : null); })");
	assert s.includes("static int32_t msbCbSome;") && s.includes("#define msbSomeAt() ((int32_t)(uintptr_t)&msbCbSome)");
	assert s.includes("extern function msbSomeAt(): int32;") && s.includes("extern function msbSome(): int32;");
	const shared = entryFor(["addBy", "pickBy"]).source;
	assert shared.split("extern function msb_cb_i_ii").length == 2 && shared.includes("static int32_t msbCbSome;");
	assert !entryFor(["addBy", "nameBy"]).source.includes("msbCbSome");
}

test "wasm entry: a callback Span parameter passes ptr and len of the view, 0 for an empty one" {
	const e = entryFor(["sumBy", "edit"]);
	const s = e.source;
	assert s.includes("msbm0_sumBy((a0: Readonly<Span<float32>>): float32 => { const w = msb_cb_f_p(cb, (a0.length == 0 ? 0 : a0 as Readonly<Ptr<float32>> as uint64 as uint32), a0.length as int32); msbCheck(); return w; })");
	assert s.includes("msbm0_edit((a0: Span<int32>, a1: int32): void => { msb_cb_v_pi(cb, (a0.length == 0 ? 0 : a0 as Ptr<int32> as uint64 as uint32), a0.length as int32, a1); msbCheck(); })");
	assert s.includes('extern function msb_cb_v_pi(id: int32, a0p: uint32, a0l: int32, a1: int32): void from "msb_cb_v_pi";');
	assert e.exportedFunctions.join(",") == "_msb_calc_sumBy,_msb_calc_edit,_msb_fail,_msb_exw_reset,_msb_exw_i,_msb_exw_j,_msb_exw_d,_msb_exw_s,_malloc,_free,_MsMain";
	assert e.runtimeMethods.join(",") == "HEAPU8";
}

test "wasm entry: a struct crosses as leaf parameters and returns through one result import" {
	const e = entryFor(["tag"]);
	const s = e.source;
	assert s.includes("export function msb_calc_tag(l_0: float64, l_1: float64, l_2Ptr: uint32, l_2Len: int32, l_3: int32): void {");
	assert s.includes("\tconst r = msbm0_tag({ at: { x: l_0, y: l_1 }, text: msbStrAdopt(l_2Ptr, l_2Len), count: l_3 });");
	assert s.includes("\tmsb_rs_ddsi(r.at.x, r.at.y, msbStrPtr(r.text), r.text.asBytes().length, r.count);");
	assert s.split("extern function msb_rs_ddsi").length == 2;
	assert e.jsLibrary.includes("\tmsb_rs_ddsi: (a0, a1, a2p, a2l, a3) => Module['msb'].takes.pop()(a0, a1, a2p, a2l, a3),");
	assert e.exportedFunctions.join(",") == "_msb_calc_tag,_malloc,_free,_MsMain";
}

test "wasm entry: a Vec parameter adopts the payload JS wrote, a Vec result is handed over by msb_rv" {
	const e = entryFor(["scale"]);
	const s = e.source;
	assert s.includes("function msbVecFrom_float32(block: uint32, len: int32): Vec<float32> {\n\tlet out: Vec<float32>;\n\tmsbAdoptVec(out out, block as uint64, len as int64);\n\treturn out;\n}");
	assert s.split("#define msbAdoptVec(").length == 2;
	assert s.includes("export function msb_calc_scale(xsPtr: uint32, xsLen: int32, k: float32): void {");
	assert s.includes("\tlet r = msbm0_scale(msbVecFrom_float32(xsPtr, xsLen), k);");
	assert s.includes("\tmsb_rv((r as Span<uint16>) as Ptr<void> as uint64 as int32, r.length as int32);");
	assert e.jsLibrary.includes("\tmsb_rv: (a0, a1) => Module['msb'].takes.pop()(a0, a1),");
	assert e.exportedFunctions.join(",") == "_msb_calc_scale,_malloc,_free,_MsMain";
	assert e.runtimeMethods.join(",") == "HEAPU8,HEAPF32";
}

test "wasm entry: a Span parameter is a view over the copied ptr and len, with no Vec rebuilt" {
	const e = entryFor(["total", "fill"]);
	const s = e.source;
	assert s.includes("export function msb_calc_total(xsPtr: uint32, xsLen: int32): float32 {\n\ttry {\n\t\treturn msbm0_total((xsPtr as uint64 as Ptr<float32>)[0..xsLen]);");
	assert s.includes("export function msb_calc_fill(xsPtr: uint32, xsLen: int32, at: int32): void {\n\ttry {\n\t\tmsbm0_fill((xsPtr as uint64 as Ptr<boolean>)[0..xsLen], at);");
	assert !s.includes("msbVecFrom_");
	assert e.exportedFunctions.join(",") == "_msb_calc_total,_msb_calc_fill,_malloc,_free,_MsMain";
	assert e.runtimeMethods.join(",") == "HEAPU8,HEAPF32";
}

test "wasm entry: float32 Vec copies request the live HEAPF32 view" {
	assert entryFor(["scale"]).runtimeMethods.join(",") == "HEAPU8,HEAPF32";
}

test "wasm entry: float32 Span copies request the live HEAPF32 view" {
	assert entryFor(["total"]).runtimeMethods.join(",") == "HEAPU8,HEAPF32";
}

test "wasm entry: a mutable float32 callback Span is a view of HEAPU8's buffer and exports no HEAPF32" {
	assert entryFor(["editFloat"]).runtimeMethods.join(",") == "HEAPU8";
}

test "wasm entry: float32 output-only paths keep bounded views without exporting HEAPF32" {
	assert entryFor(["sumBy"]).runtimeMethods.join(",") == "HEAPU8";
	assert nullableEntryFor(["upTo"]).runtimeMethods.join(",") == "HEAPU8";
}

test "wasm entry: data that only flows out of wasm needs the heap view and no allocator" {
	const text = entryFor(["label"]);
	assert text.exportedFunctions.join(",") == "_msb_calc_label,_MsMain";
	assert text.runtimeMethods.join(",") == "HEAPU8";
	const record = entryFor(["make"]);
	assert record.exportedFunctions.join(",") == "_msb_calc_make,_MsMain";
	assert record.runtimeMethods.join(",") == "HEAPU8";
	const vec = entryFor(["ramp"]);
	assert vec.exportedFunctions.join(",") == "_msb_calc_ramp,_MsMain";
	assert vec.runtimeMethods.join(",") == "HEAPU8";
}

test "wasm entry: a string parameter alone needs the allocator" {
	const e = entryFor(["bytes"]);
	assert e.exportedFunctions.join(",") == "_msb_calc_bytes,_malloc,_free,_MsMain";
	assert e.runtimeMethods.join(",") == "HEAPU8";
}

const EVERY_FUNCTION = ["tag", "scale", "total", "fill", "add64", "evaluate", "isEven", "visit", "twice", "report", "sumBy", "edit", "editFloat", "label", "make", "bytes", "ramp", "rampF"];

test "wasm entry: each runtime export is used by the js glue of that function and each use is exported" {
	for (const name of EVERY_FUNCTION) {
		const m = manifestOf([name]);
		const code = textOf(jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false }));
		const e = wasmEntrySource(m.functions, (p: string) => "./calc");
		const allocates = code.includes("__msbEncOwned(") || code.includes("__msbCopyIn(") || code.includes("__msbCopyInOwned(");
		const callback = code.includes("__msb.push(");
		let want = "_" + m.functions[0].exportSymbol;
		if (callback) want += ",_msb_fail,_msb_exw_reset,_msb_exw_i,_msb_exw_j,_msb_exw_d,_msb_exw_s";
		if (allocates || callback) want += ",_malloc,_free";
		want += ",_MsMain";
		assert e.exportedFunctions.join(",") == want;
		const readsFloat32 = ["scale", "total"].includes(name) || code.includes("__msbMod.HEAPF32.slice(");
		assert e.runtimeMethods.join(",") == (
			readsFloat32 ? "HEAPU8,HEAPF32" : "HEAPU8"
		), name + ": " + e.runtimeMethods.join(",");
		assert (code.includes("_free(") || code.includes("__msbFree(")) == allocates;
	}
}

test "wasm entry: enclosing export wrappers poison result import failures, escape and callback imports keep their own guards" {
	const e = entryFor(["evaluate", "visit", "report", "sumBy", "edit", "tag", "scale"]);
	assert e.jsLibrary.split("catch (e) { throw Module['msb'].die(e); } },").length == 9;
	assert e.jsLibrary.split("\n\tmsb_").length == 17;
	const m = manifestOf(["twice", "tag", "scale"]);
	const code = textOf(jsBindings(m, "./app.wasm.mjs", (f) => "bundled_" + f.name, { checked: (name) => false }));
	for (const f of m.functions) {
		assert code.includes(`try { __msbMod._${f.exportSymbol}(`);
	}
	assert code.split("catch (e) { throw __msb.die(e); }").length == 4;
}

test "wasm entry: a callback import has the fixed arity of its signature, no rest or spread, a string or span taking two parameters" {
	const e = entryFor(["tick", "visit", "report", "sumBy", "edit"]);
	const lib = e.jsLibrary;
	const tail = " } catch (e) { return Module['msb'].fail(e, 0); } },\n";
	assert lib.includes("\tmsb_cb_i_: (id) => { try { return Module['msb'].cb(id)();" + tail);
	assert lib.includes("\tmsb_cb_v_id: (id, a0, a1) => { try { return Module['msb'].cb(id)(a0, a1);" + tail);
	assert lib.includes("\tmsb_cb_i_s: (id, a0p, a0l) => { try { return Module['msb'].cb(id)(a0p, a0l);" + tail);
	assert lib.includes("\tmsb_cb_f_p: (id, a0p, a0l) => { try { return Module['msb'].cb(id)(a0p, a0l);" + tail);
	assert lib.includes("\tmsb_cb_v_pi: (id, a0p, a0l, a1) => { try { return Module['msb'].cb(id)(a0p, a0l, a1);" + tail);
	assert !lib.includes("...");
	assert e.source.includes('extern function msb_cb_v_pi(id: int32, a0p: uint32, a0l: int32, a1: int32): void from "msb_cb_v_pi";');
}

test "wasm entry: every library entry reads the registry from the instance's Module, and one check per library names a missing one" {
	const e = entryFor(["evaluate", "visit", "report", "sumBy", "edit", "tag", "scale"]);
	assert !e.jsLibrary.includes("globalThis");
	assert e.jsLibrary.split("registry missing").length == 2;
	assert entryFor(["tag"]).jsLibrary.includes("\n\tmsb_rs_ddsi__postset: \"if (!Module['msb']) throw");
}

test "wasm entry: an overload set is imported once and each overload is its own export calling the set by its argument types" {
	const e = entryFor(["bump"]);
	const s = e.source;
	assert s.split('import { bump as msbm0_bump } from "./calc";').length == 2;
	assert s.includes("export function msb_calc_bump_u0(x: int32): int32") && s.includes("@exportName(\"msb_calc_bump_u0\")");
	assert s.includes("export function msb_calc_bump_u1(x: float64): float64") && s.includes("@exportName(\"msb_calc_bump_u1\")");
	assert e.exportedFunctions.join(",") == "_msb_calc_bump_u0,_msb_calc_bump_u1,_MsMain";
}

test "wasm entry: a nullable scalar parameter arrives as a flag and a value and is rebuilt as null when the flag is 0" {
	const e = nullableEntryFor(["orMinus"]);
	assert e.source.includes("export function msb_calc_orMinus(aSome: int32, a: int32): int32 {\n\ttry {\n\t\treturn msbm0_orMinus((aSome != 0 ? a : null));\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}");
	assert e.source.includes("msbRetSome") == false;
	assert e.exportedFunctions.includes("_msb_ret_some") == false;
}

test "wasm entry: a nullable scalar result sets the presence flag the glue reads right after the call" {
	const e = nullableEntryFor(["halve", "parity", "widthOf", "echoU32"]);
	const s = e.source;
	assert s.includes("let msbRetSome: int32 = 0;\n@exportName(\"msb_ret_some\")\nexport function msb_ret_some(): int32 { return msbRetSome; }");
	assert s.includes("export function msb_calc_halve(x: float64): float64 {\n\ttry {\n\t\tconst r = msbm0_halve(x);\n\t\tmsbRetSome = r != null ? 1 : 0;\n\t\treturn r ?? 0;\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}");
	assert s.includes("export function msb_calc_parity(n: uint8): boolean {\n\ttry {\n\t\tconst r = msbm0_parity(n);\n\t\tmsbRetSome = r != null ? 1 : 0;\n\t\treturn r ?? false;\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn false;\n\t}\n}");
	assert s.includes("export function msb_calc_widthOf(aSome: int32, a: int8): int8 {\n\ttry {\n\t\tconst r = msbm0_widthOf((aSome != 0 ? a : null));\n\t\tmsbRetSome = r != null ? 1 : 0;\n\t\treturn r ?? 0;\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}");
	assert s.includes("export function msb_calc_echoU32(nSome: int32, n: uint32): uint32 {\n\ttry {\n\t\tconst r = msbm0_echoU32((nSome != 0 ? n : null));\n\t\tmsbRetSome = r != null ? 1 : 0;\n\t\treturn r ?? 0;\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}");
	assert s.split("let msbRetSome").length == 2;
	assert e.exportedFunctions.includes("_msb_ret_some");
}

test "wasm entry: a nullable string crosses with a flag, and a nullable string result goes through the result import only when present" {
	const e = nullableEntryFor(["greet"]);
	const s = e.source;
	assert s.includes("export function msb_calc_greet(sSome: int32, sPtr: uint32, sLen: int32): void {\n\ttry {\n\t\tconst r = msbm0_greet((sSome != 0 ? msbStrAdopt(sPtr, sLen) : null));\n\t\tif (r != null) {\n\t\t\tmsb_rs_s(msbStrPtr(r), r.asBytes().length);\n\t\t}\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t}\n}");
	assert s.includes("extern function msb_rs_s(a0p: uint32, a0l: int32): void from \"msb_rs_s\";");
	assert s.includes("msbRet") == false;
	assert s.includes("msbRetSome") == false;
	assert e.exportedFunctions.includes("_msb_ret_len") == false;
	assert e.exportedFunctions.includes("_msb_ret_some") == false;
	assert e.exportedFunctions.includes("_malloc");
	assert e.jsLibrary.includes("msb_rs_s");
}

test "wasm entry: a nullable Vec parameter is rebuilt only when present and a nullable Vec result skips msb_rv when absent" {
	const s = nullableEntryFor(["headOr", "upTo"]).source;
	assert s.includes("export function msb_calc_headOr(xsSome: int32, xsPtr: uint32, xsLen: int32): int32 {\n\ttry {\n\t\treturn msbm0_headOr((xsSome != 0 ? msbVecFrom_int32(xsPtr, xsLen) : null));\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}");
	assert s.includes("export function msb_calc_upTo(n: int32): void {\n\ttry {\n\t\tlet r = msbm0_upTo(n);\n\t\tif (r != null) {\n\t\t\tmsb_rv((r as Span<float32>) as Ptr<void> as uint64 as int32, r.length as int32);\n\t\t}\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t}\n}");
	assert s.includes("msbRetSome") == false;
}

test "wasm entry: a struct result of scalar leaves is stored in the slot JS passes, with no result import" {
	const e = entryFor(["mid"]);
	assert e.source.includes("export function msb_calc_mid(msbRet: uint32, p_0: float64, p_1: float64): void {\n\ttry {\n\t\tconst r = msbm0_mid({ x: p_0, y: p_1 });\n\t\tmsbPut_dd(msbRet, r.x, r.y);\n");
	assert e.source.includes("function msbPut_dd(at: uint32, a0: float64, a1: float64): void {\n\t((at + 0) as uint64 as Ptr<float64>)[0..1][0] = a0;\n\t((at + 8) as uint64 as Ptr<float64>)[0..1][0] = a1;\n}");
	assert !e.source.includes("msb_rs_dd");
	assert !e.jsLibrary.includes("msb_rs_dd");
	assert e.runtimeMethods.includes("HEAPF64");
	assert e.exportedFunctions.includes("_malloc") && e.exportedFunctions.includes("_free");
	const maybe = nullableEntryFor(["near"]).source;
	assert maybe.includes("): int32 {\n\ttry {\n\t\tconst r = msbm0_near(");
	assert maybe.includes("\t\tif (r != null) {\n\t\t\tmsbPut_iii(msbRet, r.x, (r.y != null ? 1 : 0), ");
	assert maybe.includes("\t\t\treturn 1;\n\t\t}\n\t\treturn 0;\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n");
}

test "wasm entry: a nullable struct and its nullable fields carry flags in leaf order, and the result import names them" {
	const s = nullableEntryFor(["bump"]).source;
	assert s.includes("export function msb_calc_bump(iSome: int32, i_0: int32, i_1Some: int32, i_1Ptr: uint32, i_1Len: int32, i_2Some: int32, i_2: float64, i_3Some: int32, i_3: boolean, i_4: int32, i_5Some: int32, i_5: int32): void {");
	assert s.includes("\tconst r = msbm0_bump((iSome != 0 ? { id: i_0, note: (i_1Some != 0 ? msbStrAdopt(i_1Ptr, i_1Len) : null), score: (i_2Some != 0 ? i_2 : null), ok: (i_3Some != 0 ? i_3 : null), at: { x: i_4, y: (i_5Some != 0 ? i_5 : null) } } : null));");
	assert s.includes("\t\tif (r != null) {\n\t\t\tmsb_rs_iisidiiiii(r.id, (r.note != null ? 1 : 0), (r.note != null ? msbStrPtr(r.note) : 0), (r.note != null ? r.note.asBytes().length : 0), (r.score != null ? 1 : 0), (r.score ?? 0), (r.ok != null ? 1 : 0), ((r.ok ?? false) ? 1 : 0), r.at.x, (r.at.y != null ? 1 : 0), (r.at.y ?? 0));\n\t\t}");
	assert s.split("extern function msb_rs_iisidiiiii(").length == 2;
	assert s.includes("msbRetSome") == false;
}

test "wasm entry: a nullable callback parameter is split into a flag and a value, the import signature follows" {
	const s = nullableEntryFor(["replay", "replayBig"]).source;
	assert s.includes("msbm0_replay((a0: int32 | null, a1: string | null): void => { msb_cb_v_iiis(cb, (a0 != null ? 1 : 0), (a0 ?? 0), (a1 != null ? 1 : 0), (a1 != null ? msbStrPtr(a1) : 0), (a1 != null ? a1.asBytes().length : 0)); msbCheck(); })");
	assert s.includes("extern function msb_cb_v_iiis(id: int32, a0: int32, a1: int32, a2: int32, a3p: uint32, a3l: int32): void from \"msb_cb_v_iiis\";");
	assert s.includes("void msb_cb_v_iiis(int32_t id, int32_t a0, int32_t a1, int32_t a2, uint32_t a3p, int32_t a3l);");
	assert s.includes("msbm0_replayBig((a0: boolean | null, a1: int64 | null): void => { msb_cb_v_iiij(cb, (a0 != null ? 1 : 0), ((a0 ?? false) ? 1 : 0), (a1 != null ? 1 : 0), (a1 ?? 0)); msbCheck(); })");
	assert s.includes("extern function msb_cb_v_iiij(id: int32, a0: int32, a1: int32, a2: int32, a3: int64): void from \"msb_cb_v_iiij\";");
}

const HANDLES = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
export class Counter { n: int32 = 0; }
export class Gauge { n: int32 = 0; }
export function open(start: int32): Handle<Counter> { return null as unknown as Handle<Counter>; }
export function openGauge(): Handle<Gauge> { return null as unknown as Handle<Gauge>; }
export function bump(h: Handle<Counter>, by: int32): int32 { return by; }
export function ping(): int32 { return 1; }
`;

function handleEntryFor(names: string[]) {
	return wasmEntrySource(manifestFrom(HANDLES, names, ["Counter", "Gauge"]).functions, (p: string) => "./calc");
}

test "wasm entry: a Handle result is returned as a raw pointer and a Handle parameter is rebuilt with no count" {
	const s = handleEntryFor(["open", "bump"]).source;
	assert s.includes("import { Handle } from \"std/ffi\";");
	assert s.includes("import { open as msbm0_open, bump as msbm0_bump, Counter as msbm0_Counter } from \"./calc\";");
	assert s.includes("export function msb_calc_open(start: int32): uint32 {\n\ttry {\n\t\tconst r = msbm0_open(start);\n\t\treturn r.ptr as uint64 as uint32;\n\t} catch (e) {\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}");
	assert s.includes("export function msb_calc_bump(h: uint32, by: int32): int32 {\n\ttry {\n\t\treturn msbm0_bump(Handle.at<msbm0_Counter>(h as uint64 as Ptr<void>), by);");
}

test "wasm entry: msb_release is exported once when a Handle is in the manifest, for any number of targets" {
	const one = handleEntryFor(["open"]);
	assert one.source.split("export function msb_release(").length == 2;
	assert one.source.includes("Handle.at<msbm0_Counter>(p as uint64 as Ptr<void>).release();");
	assert one.exportedFunctions.filter((n) => n == "_msb_release").length == 1;
	const two = handleEntryFor(["open", "openGauge", "bump"]);
	assert two.source.split("export function msb_release(").length == 2;
	assert two.exportedFunctions.filter((n) => n == "_msb_release").length == 1;
}

test "wasm entry: no msb_release and no Handle import without a Handle" {
	const e = handleEntryFor(["ping"]);
	assert e.source.includes("msb_release") == false && e.source.includes("std/ffi") == false;
	assert e.exportedFunctions.includes("_msb_release") == false;
}

test "ledger entry: msb_ledger calls the runtime's one ledger report and is exported" {
	const text = ledgerEntryLines().join("\n");
	assert text.includes("extern function msLedgerReport(): void;");
	assert text.includes('@exportName("msb_ledger")');
	assert LEDGER_EXPORT == "_msb_ledger";
}

const VIEWS = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
@builtin("FfiVecBox")
export class VecBox<T> { items: Vec<T> = []; }
export function make(n: int32): Handle<VecBox<float32>> { return null as unknown as Handle<VecBox<float32>>; }
export function sum(h: Handle<VecBox<float32>>): float64 { return 0; }
export function ping(): int32 { return 1; }
`;

function viewEntryFor(names: string[]) {
	return wasmEntrySource(manifestFrom(VIEWS, names).functions, (p: string) => "./calc");
}

test "wasm entry: a Handle of a VecBox is typed in place and its view exports appear only when one is in the manifest" {
	const e = viewEntryFor(["make", "sum"]);
	assert e.source.includes("import { Handle, VecBox } from \"std/ffi\";");
	assert e.source.includes("import { make as msbm0_make, sum as msbm0_sum } from \"./calc\";");
	assert e.source.includes("Handle.at<VecBox<float32>>(h as uint64 as Ptr<void>)");
	assert e.source.includes("export function msb_vec_ptr_float32(p: uint32): uint32 {");
	assert e.source.includes("export function msb_vec_len_float32(p: uint32): int32 {");
	assert e.exportedFunctions.includes("_msb_vec_ptr_float32") && e.exportedFunctions.includes("_msb_vec_len_float32");
	assert e.runtimeMethods.includes("HEAPU8");
	const none = handleEntryFor(["open", "bump"]);
	assert none.source.includes("msb_vec_ptr_") == false && none.exportedFunctions.includes("_msb_vec_ptr_float32") == false;
}

test "wasm entry: a typed array result is handed to msb_rt only when it is exactly its class and nothing else holds it or its buffer" {
	const e = entryFor(["rampF", "rampI", "rampF2"]);
	const s = e.source;
	assert e.runtimeMethods.includes("HEAPF32") && e.runtimeMethods.includes("HEAP32"), e.runtimeMethods.join(",");
	assert s.includes("\t\tconst r = msbm0_rampF(n);\n\t\tmsbTypedFloat32Array(r, \"rampF\");"), s;
	assert s.includes("\t\tmsbTypedInt32Array(r, \"rampI\");");
	assert s.split("function msbTypedFloat32Array(r: Float32Array, f: string): void {").length == 2;
	assert s.split("function msbTypedInt32Array(r: Int32Array, f: string): void {").length == 2;
	assert s.split("#define msbSameClass(a, b) (msHeader(a)->type == msHeader(b)->type)").length == 2;
	assert s.includes("const msbClassFloat32Array = new Float32Array(0);");
	assert s.includes("\tif (msHeldCount(r as Ptr<void>) != 0) {");
	assert s.includes("\tif (!msbSameClass(r as Ptr<void>, msbClassFloat32Array as Ptr<void>)) {");
	assert s.split('import { leavingPayload } from "std/core/typed/core";').length == 2;
	assert s.includes("\tconst payload = leavingPayload(r);\n\tif (payload.shared) {");
	assert s.includes("\tmsb_rt(payload.first as int32, payload.size as int32, r.byteOffset as int32, r.length as int32);");
	assert e.jsLibrary.includes("\tmsb_rt: (a0, a1, a2, a3) => Module['msb'].takes.pop()(a0, a1, a2, a3),"), e.jsLibrary;
	assert e.runtimeMethods.includes("HEAPU8");
}

test "wasm entry: a nullable typed array result is handed over only when it is not null" {
	const s = nullableEntryFor(["maybeF"]).source;
	assert s.includes("\t\tconst r = msbm0_maybeF(n);\n\t\tif (r != null) {\n\t\t\tmsbTypedFloat32Array(r, \"maybeF\");\n\t\t}"), s;
	assert !s.includes("msb_ret_some");
}

const MODES = `
export enum Level { Low = 1, High = 3 }
export struct Pin { at: int32; label: string; }
export function bump(ref n: int32): int32 { n = n + 1; return n; }
export function fill(out lvl: Level, out s: string): void { lvl = Level.Low; s = ""; }
export function grow(ref p: Pin, k: int32): string { p.at = k; return p.label; }
export function maybe(ref p: Pin | null): void { p = null; }
export function keep(sink s: string, sink p: Pin, sink xs: Vec<int32>): int32 { return 0; }
`;

function modesEntryFor(names: string[]) {
	return wasmEntrySource(manifestFrom(MODES, names, ["Level", "Pin"]).functions, (p: string) => "./calc");
}

test "wasm entry: a ref parameter is copied into a local passed by reference and copied back before the result, after the call and in the catch unless it already was" {
	const s = modesEntryFor(["bump"]).source;
	assert s.includes("export function msb_calc_bump(n: int32): int32 {\n\tlet msbRef0: int32 = n;\n\tlet msbBack = true;\n\ttry {\n\t\tconst msbRet = msbm0_bump(msbRef0);\n\t\tmsbBack = false;\n\t\tmsb_rs_i(msbRef0);\n\t\treturn msbRet;\n\t} catch (e) {\n\t\tif (msbBack) {\n\t\t\tmsb_rs_i(msbRef0);\n\t\t}\n\t\tmsbThrow(e, 0);\n\t\treturn 0;\n\t}\n}"), s;
	assert s.split("extern function msb_rs_i(").length == 2;
	assert modesEntryFor(["bump"]).jsLibrary.includes("\tmsb_rs_i: (a0) => Module['msb'].takes.pop()(a0),");
}

test "wasm entry: an out enum is clamped into its range on the way in, because an unassigned one arrives as 0, and a ref struct is a local of the imported struct type" {
	const fill = modesEntryFor(["fill"]).source;
	assert fill.includes("\tlet msbRef0: msbm0_Level = ((lvl < 1 || lvl > 3 ? 1 : lvl) as msbm0_Level);\n\tlet msbRef1: string = msbStrAdopt(sPtr, sLen);\n");
	assert fill.includes("\t\tmsb_rs_i(((msbRef0 as uint8) as int32));\n\t\tmsb_rs_s(msbStrPtr(msbRef1), msbRef1.asBytes().length);\n");
	assert fill.includes("Level as msbm0_Level");
	const grow = modesEntryFor(["grow"]).source;
	assert grow.includes("import { grow as msbm0_grow, Pin as msbm0_Pin } from \"./calc\";"), grow;
	assert grow.includes("\tlet msbRef0: msbm0_Pin = { at: p_0, label: msbStrAdopt(p_1Ptr, p_1Len) };\n");
	assert grow.includes("\t\tconst r = msbm0_grow(msbRef0, k);\n\t\tmsbBack = false;\n\t\tmsb_rs_is(msbRef0.at, msbStrPtr(msbRef0.label), msbRef0.label.asBytes().length);\n\t\tmsb_rs_s(msbStrPtr(r), r.asBytes().length);\n");
}

test "wasm entry: a nullable ref struct copies back a presence flag and the fields of a zero struct when it is null" {
	const s = modesEntryFor(["maybe"]).source;
	assert s.includes("\tlet msbRef0: msbm0_Pin | null = (pSome != 0 ? { at: p_0, label: msbStrAdopt(p_1Ptr, p_1Len) } : null);\n");
	assert s.includes("{ const msbRef0Back: msbm0_Pin = msbRef0 ?? { at: 0, label: \"\" }; msb_rs_iis((msbRef0 != null ? 1 : 0), msbRef0Back.at, msbStrPtr(msbRef0Back.label), msbRef0Back.label.asBytes().length); }");
}

test "wasm entry: a sink parameter takes the adopted copy as the plain parameter does, a temporary the call moves" {
	const s = modesEntryFor(["keep"]).source;
	assert s.includes("\t\treturn msbm0_keep(msbStrAdopt(sPtr, sLen), { at: p_0, label: msbStrAdopt(p_1Ptr, p_1Len) }, msbVecFrom_int32(xsPtr, xsLen));");
	assert !s.includes("msbRef") && !s.includes("msbBack");
}

test "wasm entry: a Vec of strings parameter adopts a pointer column and a length column, then adopts each string block, and a result goes out as the same two columns by one result import" {
	const e = rowsEntry();
	const s = e.source;
	assert s.includes("export function msb_calc_names(ws_0Ptr: uint32, ws_0Len: int32, ws_1Ptr: uint32, ws_1Len: int32, k: int32): void {");
	assert s.includes("\t\tlet msbRows0: Vec<string> = [];\n\t\t{\n\t\t\tconst ws_c0 = msbVecFrom_uint32(ws_0Ptr, ws_0Len);\n\t\t\tconst ws_c1 = msbVecFrom_int32(ws_1Ptr, ws_1Len);\n\t\t\tfor (let msbAt = 0; msbAt < ws_c0.length; msbAt += 1) {\n\t\t\t\tmsbRows0.push(msbStrAdopt(ws_c0[msbAt], ws_c1[msbAt]));\n\t\t\t}\n\t\t}\n\t\tconst r = msbm0_names(msbRows0, k);\n");
	assert s.includes("let msbC0: Vec<uint32> = []; let msbC1: Vec<int32> = []; for (let msbAt = 0; msbAt < r.length; msbAt += 1) { msbC0.push(msbStrPtr(r[msbAt])); msbC1.push(msbStrBytes(r[msbAt])); } msb_rs_pp((msbC0 as Span<uint32>) as Ptr<void> as uint64 as uint32, msbC0.length as int32, (msbC1 as Span<int32>) as Ptr<void> as uint64 as uint32, msbC1.length as int32);");
	assert s.split("extern function msb_rs_pp(").length == 2;
	assert e.jsLibrary.includes("\tmsb_rs_pp: (a0p, a0l, a1p, a1l) => Module['msb'].takes.pop()(a0p, a0l, a1p, a1l),");
	assert e.runtimeMethods.join(",") == "HEAPU8";
	assert !s.includes("msb_rv");
}

test "wasm entry: a nullable Vec of strings is rebuilt only when present and its result skips the result import when absent" {
	const s = rowsEntry().source;
	assert s.includes("export function msb_calc_maybeNames(wsSome: int32, ws_0Ptr: uint32,");
	assert s.includes("const r = msbm0_maybeNames((wsSome != 0 ? msbRows0 : null));\n\t\tif (r != null) {\n\t\t\tlet msbC0: Vec<uint32> = [];");
}

test "wasm entry: a Vec of structs parameter is rebuilt row by row from one column per scalar leaf, flag, and string pointer and length, and its result is split into the same columns" {
	const e = rowsEntry();
	const s = e.source;
	assert s.includes("export function msb_calc_tags(ts_0Ptr: uint32, ts_0Len: int32, ts_1Ptr: uint32, ts_1Len: int32, ts_2Ptr: uint32, ts_2Len: int32, ts_3Ptr: uint32, ts_3Len: int32, ts_4Ptr: uint32, ts_4Len: int32, ts_5Ptr: uint32, ts_5Len: int32, ts_6Ptr: uint32, ts_6Len: int32, ts_7Ptr: uint32, ts_7Len: int32, ts_8Ptr: uint32, ts_8Len: int32, ts_9Ptr: uint32, ts_9Len: int32): void {");
	assert s.includes("let msbRows0: Vec<msbm0_Tag> = [];");
	assert s.includes("msbRows0.push({ name: msbStrAdopt(ts_c0[msbAt], ts_c1[msbAt]), n: ts_c2[msbAt], tone: (ts_c3[msbAt] as msbm0_Tone), at: { x: ts_c4[msbAt], y: (ts_c5[msbAt] != 0 ? ts_c6[msbAt] : null) }, note: (ts_c7[msbAt] != 0 ? msbStrAdopt(ts_c8[msbAt], ts_c9[msbAt]) : null) });");
	assert s.includes("for (let msbAt = 0; msbAt < r.length; msbAt += 1) { msbC0.push(msbStrPtr(r[msbAt].name)); msbC1.push(msbStrBytes(r[msbAt].name)); msbC2.push(r[msbAt].n); msbC3.push((r[msbAt].tone as uint8)); msbC4.push(r[msbAt].at.x); msbC5.push(((r[msbAt].at.y != null ? 1 : 0) as uint8)); msbC6.push((r[msbAt].at.y ?? 0)); msbC7.push(((r[msbAt].note != null ? 1 : 0) as uint8)); msbC8.push(msbStrPtrOrZero(r[msbAt].note)); msbC9.push(msbStrBytesOrZero(r[msbAt].note)); }");
	assert s.includes("msb_rs_pppppppppp(");
	assert s.includes("Tone as msbm0_Tone") && s.includes("Tag as msbm0_Tag");
	for (const kind of ["uint32", "int32", "uint8"]) assert s.split(`function msbVecFrom_${kind}(`).length == 2, kind;
	assert e.exportedFunctions.join(",") == "_msb_calc_names,_msb_calc_maybeNames,_msb_calc_tags,_msb_calc_eat,_malloc,_free,_MsMain";
}

test "wasm entry: a sink Vec of structs is rebuilt like a copied one" {
	const s = rowsEntry().source;
	assert s.includes("export function msb_calc_eat(ts_0Ptr: uint32, ts_0Len: int32,");
	assert s.includes("\t\treturn msbm0_eat(msbRows0);\n");
}

const KEPT_SOURCE = `
export function sum(xs: Span<int32>): int32 { return xs.length as int32; }
`;

function plainCallback(params: BoundaryKind[], signature: string): BoundaryCallback {
	return {
		params,
		nullables: params.map((p) => false),
		elements: params.map((p) => BoundaryKind.Void),
		modes: params.map((p) => BoundaryMode.Copied),
		enums: params.map((p) => null),
		result: BoundaryKind.Void,
		resultEnum: null,
		signature,
	};
}

function keptCallbackOf(inner: BoundaryCallback, lentBefore: BoundaryCallback | null): BoundaryCallback {
	const lead = lentBefore != null;
	const call = plainCallback(lead ? [BoundaryKind.String, BoundaryKind.I32, BoundaryKind.I32] : [BoundaryKind.String, BoundaryKind.I32], lead ? "v_sii" : "v_si");
	call.closures = lead ? [null, lentBefore, inner] : [null, inner];
	call.keptClosures = lead ? [false, false, true] : [false, true];
	call.closureNames = lead ? ["", "g", "f"] : ["", "f"];
	return call;
}

function keptEntryOf(calls: BoundaryCallback[], paths: string[] = []) {
	return wasmEntrySource(manifestFrom(KEPT_SOURCE, ["sum"]).functions, (p: string) => "./calc", calls, "./calls", paths);
}

test "wasm entry: a kept closure crosses as its owner's address, and its trampoline is its own glue function and export per call site" {
	const inner = plainCallback([BoundaryKind.I32], "v_i");
	const e = keptEntryOf([keptCallbackOf(inner, null)]);
	const type = "(a0: int32) => void";
	assert e.jsCalls.includes(`export function msbJs0(a0: string, a1: JsFunction<${type}>): void { msb_cb_v_si(0, msbStrPtr(a0), a0.asBytes().length, msbWireU32(Handle.borrow(a1).ptr as uint64 as uint32)); msbCheck(); }`), e.jsCalls;
	assert e.jsCalls.includes(`export function msbFnK0_1(id: int32, a0: int32): void { Handle.at<JsFunction<${type}>>(msbUnwireU32(id) as uint64 as Ptr<void>).value().f(a0); }`), e.jsCalls;
	assert e.source.includes('@exportName("msb_fnk_0_1")') && e.source.includes("msbFnK0_1"), e.source;
	assert e.exportedFunctions.includes("_msb_fnk_0_1");
	assert e.jsCalls.split('import { Handle, JsFunction } from "std/ffi";').length == 2 && !e.jsCalls.includes("msbLent_"), e.jsCalls;
	assert !e.source.includes("msb_fn_Void"), e.source;
}

test "wasm entry: the JS library frees an owner by its id whether or not the program passes one" {
	const kept = keptEntryOf([keptCallbackOf(plainCallback([BoundaryKind.I32], "v_i"), null)]);
	const none = wasmEntrySource(manifestFrom(KEPT_SOURCE, ["sum"]).functions, (p: string) => "./calc");
	for (const e of [kept, none]) assert e.jsLibrary.includes("msb_fn_free: (a0) => { try { return Module['msb'].unfn(a0); }"), e.jsLibrary;
}

test "wasm entry: a kept closure takes an enum, an object and a string as the lent closure does, converting the enum in the trampoline at the call that knows it" {
	const color: BoundaryEnum = { name: "Color", low: 0, high: 2 };
	const inner = plainCallback([BoundaryKind.U8, BoundaryKind.String, BoundaryKind.I32], "s_iiis");
	inner.enums = [color, null, null];
	inner.nullables = [false, true, false];
	inner.objects = [null, null, "Item"];
	inner.result = BoundaryKind.String;
	inner.resultNullable = true;
	const e = keptEntryOf([keptCallbackOf(inner, null)], ["/p/calc.ms"]);
	const type = "(a0: msbj0_Color, a1: string | null, a2: Item) => string | null";
	assert e.jsCalls.includes(`export function msbFnK0_1(id: int32, a0: uint8, a1: string | null, a2: Item): string | null { return Handle.at<JsFunction<${type}>>(msbUnwireU32(id) as uint64 as Ptr<void>).value().f((a0 as msbj0_Color), a1, a2); }`), e.jsCalls;
	assert e.jsCalls.includes("import { Color as msbj0_Color }"), e.jsCalls;
	assert e.source.includes('@exportName("msb_fnk_0_1")'), e.source;
	assert !e.source.includes("msbm0_Color") && !e.source.includes("msbj0_Color"), e.source;
}

test "wasm entry: a lent and a kept closure in one signature keep the lent table and the kept trampoline apart" {
	const lent = plainCallback([BoundaryKind.String], "v_s");
	const kept = plainCallback([BoundaryKind.I32], "v_i");
	const e = keptEntryOf([keptCallbackOf(kept, lent)]);
	assert e.jsCalls.includes("msbLend_Void_String(a1)") && e.jsCalls.includes("msbUnlend_Void_String();"), e.jsCalls;
	assert e.jsCalls.includes("msbWireU32(Handle.borrow(a2).ptr as uint64 as uint32)"), e.jsCalls;
	assert e.jsCalls.includes("export function msbFn_Void_String(id: int32, a0: string): void { return msbLent_Void_String[id](a0); }"), e.jsCalls;
	assert e.jsCalls.includes("export function msbFnK0_2(id: int32, a0: int32): void {") && !e.jsCalls.includes("msbFnK0_1"), e.jsCalls;
	assert e.source.includes('@exportName("msb_fn_Void_String")') && e.source.includes('@exportName("msb_fnk_0_2")'), e.source;
	assert e.exportedFunctions.includes("_msb_fn_Void_String") && e.exportedFunctions.includes("_msb_fnk_0_2");
}

test "wasm entry: a kept closure on a member, a constructor and a static of a held class has a trampoline per call site, and std/ffi is imported once" {
	const kept = plainCallback([BoundaryKind.I32], "v_i");
	const call = (access: HeldAccess, name: string, params: BoundaryKind[], objects: (string | null)[], signature: string, k: number): BoundaryCallback => {
		const c = plainCallback(params, signature);
		c.objects = objects;
		c.resultObject = access == HeldAccess.New ? "Btn" : null;
		if (access == HeldAccess.New) c.result = BoundaryKind.I32;
		c.held = { cls: "Btn", access, name };
		c.closures = params.map((p, i) => i == k ? kept : null);
		c.keptClosures = params.map((p, i) => i == k);
		c.closureNames = params.map((p, i) => i == k ? "f" : "");
		return c;
	};
	const calls = [
		call(HeldAccess.Call, "on", [BoundaryKind.I32, BoundaryKind.I32], ["Btn", null], "v_ii", 1),
		call(HeldAccess.New, "constructor", [BoundaryKind.I32], [null], "i_i", 0),
		call(HeldAccess.Static, "watch", [BoundaryKind.I32], [null], "v_i", 0),
	];
	const e = wasmEntrySource(manifestFrom(KEPT_SOURCE, ["sum"]).functions, (p: string) => "./calc", calls, "./calls", [], [{ name: "Btn", parent: null }]);
	for (const [n, i] of [[0, 1], [1, 0], [2, 0]]) {
		assert e.jsCalls.includes(`export function msbFnK${n}_${i}(id: int32, a0: int32): void {`), e.jsCalls;
		assert e.source.includes(`@exportName("msb_fnk_${n}_${i}")`), e.source;
	}
	assert e.jsCalls.split('from "std/ffi";').length == 2 && e.jsCalls.includes('import { Handle, JsFunction } from "std/ffi";'), e.jsCalls;
}

const ERRORS = `
export class ParseError extends Error {
	code: int32;
	hint: string | null;
	constructor(m: string, code: int32) { super(m); this.code = code; this.hint = null; }
}
export class WrapError extends ParseError {
	cause: Error | null;
	ratio: float64;
	constructor(m: string, cause: Error | null) { super(m, 1); this.cause = cause; this.ratio = 0; }
}
export function fail(cb: (x: int32) => int32): int32 { return cb(1); }
`;

function errorEntry() {
	const m = manifestFrom(ERRORS, ["fail"], ["ParseError", "WrapError"]);
	return wasmEntrySource(m.functions, (p: string) => "./calc", [], "./msbJsCalls", [], [], m.errorClasses ?? []);
}

test "wasm entry: a thrown error leaves as its class index and its fields, the most derived class tested first" {
	const s = errorEntry().source;
	assert s.includes('import { fail as msbm0_fail, ParseError as msbm0_ParseError, WrapError as msbm0_WrapError } from "./calc";'), s;
	assert s.includes("function msbErrOut(e: Error): void {\n\tif (e instanceof msbm0_WrapError) {\n\t\tmsbErrOut_2(e as msbm0_WrapError);\n\t\treturn;\n\t}\n\tif (e instanceof msbm0_ParseError) {");
	assert s.includes("function msbErrOut_1(e: msbm0_ParseError): void {\n\tmsb_ex_i(1);\n\tmsb_ex_s(msbStrPtr(e.message), e.message.asBytes().length);\n\tmsb_ex_s(msbStrPtr(e.name), e.name.asBytes().length);\n\tmsb_ex_i(e.code);\n\tmsb_ex_i(e.hint != null ? 1 : 0);\n\tmsb_ex_s(msbStrPtrOrZero(e.hint), msbStrBytesOrZero(e.hint));\n}"), s;
	assert s.includes("\tconst msbE4 = e.cause;\n\tif (msbE4 != null) {\n\t\tmsb_ex_i(1);\n\t\tmsbErrOut(msbE4);\n\t} else {\n\t\tmsb_ex_i(0);\n\t}"), s;
	assert s.includes("\t\tmsbThrow(e, 0);\n"), s;
}

test "wasm entry: a failure from JS is rebuilt as a class-typed literal and an error rethrown as received leaves as the JS original" {
	const e = errorEntry();
	assert e.source.includes("function msbErrIn_1(): msbm0_ParseError {"), e.source;
	assert e.source.includes("\tconst o: msbm0_ParseError = { message: msbV0, name: msbV1, code: msbV2, hint: (msbF3 != 0 ? msbV3x : null) };\n\treturn o;"), e.source;
	assert e.source.includes("\tif (msbOrigin != null && e == msbOrigin) {\n\t\tmsbOrigin = null;\n\t\tmsbErrOut(e);\n\t\tmsb_ex_end(1);"), e.source;
	assert e.source.includes("msbSetRebuild(msbRebuild);") == false;
	assert e.exportedFunctions.includes("_msb_exw_s") && e.exportedFunctions.includes("_msb_exw_reset");
	assert e.jsLibrary.includes("\tmsb_ex_s: (a0p, a0l) =>") && e.jsLibrary.includes("\tmsb_ex_end: (a0) =>");
}

test "wasm entry: an error that wasm still holds when it escapes is refused with a message naming the case" {
	const s = errorEntry().source;
	assert s.includes("\tif (base >= 0 && msHeldCount(e as Ptr<void>) > base) {\n\t\tmsbEscape(\"the error it throws is still held on the wasm side"), s;
}

test "js glue: the class table carries each program class and builds it without running its constructor" {
	const m = manifestFrom(ERRORS, ["fail"], ["ParseError", "WrapError"]);
	const classes = m.errorClasses!;
	classes[0].jsRef = "ParseErrorJs";
	classes[1].jsRef = "WrapErrorJs";
	const p = preludeFor("./half.mjs", false, false, [], false, false, false, false, false, [], false, false, [], classes);
	assert p.includes("{ c: ParseErrorJs, rd: (r, o) => Object.assign(o, { message: r.v(), name: r.v(), code: r.v(), hint: r.z((x) => x) }),"), p;
	assert p.includes("cause: r.ne(), ratio: r.v() }"), p;
	assert p.includes("Object.create(t.c.prototype)");
	classes[1].jsRef = "";
	let refused = false;
	try {
		preludeFor("./half.mjs", false, false, [], false, false, false, false, false, [], false, false, [], classes);
	} catch (e) {
		refused = (e as Error).message.includes("internal: error class 'WrapError'");
	}
	assert refused;
}
