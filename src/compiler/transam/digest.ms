import { Node, Symbol, SymbolKind, SymbolFlag, Type, TypeKind, TypeFlag, strongNodes } from "../../ast/node";
import { makeSymbol, symbolKey, builtinKindName } from "../../checker/symbol";
import { createStruct, copyTypeShallow, typeKey, instanceIdentityFlags } from "../../checker/types";
import { CheckerContext, buildExportInfo, errorCount, ExtensionMethod, DispMethodEntry, ExportedSymInfo } from "../../checker/context";
import { TaText, createText, textOf, hNull, hS as putString, hI as putInt, hB as putBool, nodeText, surfaceText, surfaceTextAndRefs } from "./hash";
import { createTransAmDb, dbSetFileText, dbParse, dbTypeCheck, TransAmDb } from "./index";
import { recordModuleImport } from "./moduleDeps";
import { getFileId } from "./fileInput";
import { createQueryKey, TaQueryKind } from "./revision";
import { cacheGet } from "./cache";
import { classMethodsOf } from "../../checker/varPartitions";

enum TypeShape { Plain, Param, Instance }

class DigestState {
	modulePath: string;
	ids: HashMap<Type, int32>;
	instances: HashMap<string, int32>;
	expanded: HashSet<Symbol>;
	foreignByKey: boolean;
	active: HashMap<Type, int32>;
}

function shapeOf(kind: TypeKind): TypeShape {
	return match (kind) {
		TypeKind.GenericParam => TypeShape.Param,
		TypeKind.GenericInstance => TypeShape.Instance,
		TypeKind.Number | TypeKind.String | TypeKind.Boolean | TypeKind.Void | TypeKind.Char | TypeKind.Null | TypeKind.Pending | TypeKind.Never
			| TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64 | TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64 | TypeKind.Float32 | TypeKind.Float64
			| TypeKind.Struct | TypeKind.Array | TypeKind.SizedArray | TypeKind.Span | TypeKind.Function | TypeKind.Tuple | TypeKind.CString
			| TypeKind.Ref | TypeKind.Ptr | TypeKind.Borrow | TypeKind.Sink | TypeKind.Lent | TypeKind.Var
			| TypeKind.TypeReference | TypeKind.Union | TypeKind.Enum | TypeKind.Result | TypeKind.Distinct | TypeKind.Error
			| TypeKind.StringLiteral | TypeKind.EnumLiteral | TypeKind.Conditional | TypeKind.Alias | TypeKind.BooleanLiteral | TypeKind.Varargs | TypeKind.Cursor
			| TypeKind.Unknown | TypeKind.None | TypeKind.Inferred | TypeKind.BigInt | TypeKind.Set | TypeKind.Module | TypeKind.IndexedAccess | TypeKind.KeyOf
			| TypeKind.NumberLiteral | TypeKind.NonPrimitive | TypeKind.Mapped | TypeKind.Intersection => TypeShape.Plain,
		_ => unhandledKind(kind),
	};
}

function unhandledKind(kind: TypeKind): TypeShape {
	throw new Error(`internal: digest: unhandled ${kind.toString()}`);
}

function putFlags<E>(out: TaText, flags: BitSet<E>): TaText {
	const items = flags.toItems();
	out = putInt(out, items.length);
	for (const flag of items) out = putInt(out, flag as int32);
	return out;
}

function putStrings(out: TaText, strings: string[] | null): TaText {
	if (strings == null) return hNull(out);
	out = putInt(out, strings.length);
	for (const s of strings) out = putString(out, s);
	return out;
}

function putNodes(out: TaText, nodes: Node[] | null): TaText {
	if (nodes == null) return hNull(out);
	out = putInt(out, nodes.length);
	for (const node of nodes) out = putString(out, nodeText(node));
	return out;
}

// A type with no declaring symbol is one object only while this process's sharing tables hold it: a unit or a
// segment that restores types leaves those tables empty, so equal copies are separate objects there. It is
// written whole each time, because a back-reference to an object makes the text depend on how the type was obtained.
// A type met again while it is being written is a cycle, told apart by its depth in the walk, not by the object.
// A generic instance without a declaring symbol is told apart by its canonical key; the copy takes no number of
// its own, or the numbers would shift. A generic parameter is one declared object and keeps its back-reference.
function isKnownByValue(t: Type): boolean {
	return t.sym == null && shapeOf(t.kind) == TypeShape.Plain;
}

function putType(st: DigestState, out: TaText, t: Type | null): TaText {
	if (t == null) return hNull(out);
	if (!isKnownByValue(t)) return putTypeBody(st, out, t, false);
	const depth = st.active.get(t);
	if (depth != null) return putString(out, `@^${depth}`);
	st.active.set(t, st.active.size);
	const written = putTypeBody(st, out, t, true);
	st.active.delete(t);
	return written;
}

function putTypeBody(st: DigestState, out: TaText, t: Type, byValue: boolean): TaText {
	const seen = byValue ? null : st.ids.get(t);
	if (seen != null) return putString(out, `@${seen}`);
	const shape = shapeOf(t.kind);
	if (shape == TypeShape.Instance && t.sym == null) {
		const key = `${typeKey(t)}|${t.typeName}|${instanceIdentityFlags(t.typeFlags).toItems().map((f): string => `${f as int32}`).join(",")}`;
		const same = st.instances.get(key);
		if (same != null) return putString(out, `@${same}`);
		st.instances.set(key, st.ids.size);
	}
	if (!byValue) st.ids.set(t, st.ids.size);
	out = putString(putInt(out, t.kind as int32), t.typeName);
	if (shape != TypeShape.Param && t.sym != null && t.sym.modulePath != st.modulePath) {
		out = putString(out, symbolKey(t.sym));
		if (shape == TypeShape.Instance) out = putTypes(st, out, t.typeChildren);
		return st.foreignByKey ? out : putForeign(st, out, t.sym);
	}
	out = putStrings(out, t.typeNames);
	out = putTypes(st, out, t.typeChildren);
	if (shape != TypeShape.Instance) out = putType(st, out, t.typeReturn);
	out = putType(st, out, t.typeExtra);
	out = putFlags(out, t.typeFlags.excl(TypeFlag.OpenClass));
	out = putInt(out, t.typeValue);
	out = putInt(out, t.callConv as int32);
	out = putInt(out, t.attachedOps.length);
	for (const hook of t.attachedOps) out = hook != null ? putString(out, symbolKey(hook)) : hNull(out);
	out = putStrings(out, t.optionalFields);
	out = putStrings(out, t.readonlyFields);
	out = putHeld(st, out, t.heldFields);
	return putType(st, out, t.typeInst);
}

function putTypes(st: DigestState, out: TaText, types: readonly Unowned<Type>[] | null): TaText {
	if (types == null) return hNull(out);
	out = putInt(out, types.length);
	for (const t of types) out = putType(st, out, t);
	return out;
}

function putHeld(st: DigestState, out: TaText, held: readonly (Unowned<Type> | null)[] | null): TaText {
	if (held == null) return hNull(out);
	out = putInt(out, held.length);
	for (const t of held) out = putType(st, out, t);
	return out;
}

function putExtension(out: TaText, ext: ExtensionMethod | null): TaText {
	if (ext == null) return hNull(out);
	out = putString(out, ext.methodName);
	out = putBool(out, ext.isStatic);
	return putString(out, ext.sourcePath);
}

function putRoutine(st: DigestState, out: TaText, sym: Symbol): TaText {
	out = putInt(out, sym.symbolKind as int32);
	out = putInt(out, sym.disamb);
	out = putInt(out, sym.overloadIdx);
	out = putFlags(out, sym.symFlags.excl(SymbolFlag.Used).excl(SymbolFlag.Consumed).excl(SymbolFlag.OverloadValidated));
	out = putString(out, sym.nativeName);
	out = putString(out, sym.exportName);
	out = putString(out, sym.codegenDecl);
	out = putString(out, sym.errorReason);
	out = putString(out, builtinKindName(sym.builtinKind));
	out = putString(out, sym.headerPath);
	out = putString(out, sym.jsModulePath);
	out = putInt(out, sym.mutatedParams);
	out = putInt(out, sym.sunkParams);
	out = putNodes(out, strongNodes(sym.defaultParams));
	out = putTypes(st, out, sym.typeParams);
	out = putStrings(out, sym.fieldDecoratorNames);
	out = putInt(out, sym.fieldDecorators.length);
	for (const row of sym.fieldDecorators) out = putNodes(out, strongNodes(row));
	out = putStrings(out, sym.metaKeys);
	out = putNodes(out, strongNodes(sym.metaValues));
	out = putStrings(out, sym.nonisolatedFields);
	out = putInt(out, sym.duVariantSlot);
	out = putInt(out, sym.staticFields.length);
	for (const field of sym.staticFields) {
		out = putString(out, field.name);
		out = putType(st, out, field.symbolType);
		out = putFlags(out, field.symFlags.excl(SymbolFlag.Used));
	}
	out = sym.ctorRoutine != null ? putInt(putType(st, out, sym.ctorRoutine.symbolType), sym.ctorRoutine.sunkParams) : hNull(out);
	out = putType(st, out, sym.symbolType);
	if (sym.symbolKind == SymbolKind.Class) out = putMethodFacts(out, sym);
	if (sym.declNode == null) return hNull(out);
	const refs: Symbol[] = [];
	out = putString(out, surfaceTextAndRefs(sym.declNode, refs));
	for (const ref of refs) {
		if (ref != sym && foldsInto(ref)) out = putForeign(st, out, ref);
	}
	return out;
}

// A method's judged reach facts, which its callers read instead of its body.
function putMethodFacts(out: TaText, classSym: Symbol): TaText {
	const methods = classMethodsOf(classSym);
	out = putInt(out, methods.length);
	for (const m of methods) out = putBool(putBool(out, m.symFlags.has(SymbolFlag.ReachJudged)), m.symFlags.has(SymbolFlag.StartsTask));
	return out;
}

// An immutable value a declaration names can be folded into whatever reads the declaration, so its own
// declaration belongs to the reader's surface, whichever module holds it and whether or not it is exported.
// A declaration from another module is written in full once per digest: an importer reads types and folded
// values through it with no edge of its own to their module.
function foldsInto(sym: Symbol): boolean {
	const kind = sym.symbolKind;
	return (kind == SymbolKind.Variable || kind == SymbolKind.Property || kind == SymbolKind.EnumMember)
		&& !sym.symFlags.has(SymbolFlag.Mutable);
}

function putForeign(st: DigestState, out: TaText, sym: Symbol): TaText {
	if (st.expanded.has(sym)) return out;
	st.expanded.add(sym);
	const home = st.modulePath;
	st.modulePath = sym.modulePath;
	out = putRoutine(st, out, sym);
	out = putInt(out, sym.overloads.length);
	for (const ov of sym.overloads) out = putRoutine(st, out, ov);
	st.modulePath = home;
	return out;
}

function putExport(st: DigestState, out: TaText, ctx: CheckerContext, sym: Symbol): TaText {
	const names = ctx.interfNames.get(sym) ?? [sym.name];
	out = putStrings(out, names);
	if (sym.modulePath != ctx.modulePath) return putForeign(st, putString(out, symbolKey(sym)), sym);
	out = putRoutine(st, out, sym);
	out = putInt(out, sym.overloads.length);
	for (const ov of sym.overloads) out = putRoutine(st, out, ov);
	for (const name of names) {
		const info = buildExportInfo(sym, ctx.extensionRegistry, ctx.modulePath, ctx, name);
		out = putExtension(out, info.ext);
		out = putInt(out, info.overloadExts.length);
		for (const ext of info.overloadExts) out = putExtension(out, ext);
		out = putType(st, out, info.converterTargetType);
	}
	return out;
}

export function ifaceDigest(ctx: CheckerContext): string {
	const st: DigestState = { modulePath: ctx.modulePath, ids: new HashMap<Type, int32>(), instances: new HashMap<string, int32>(), expanded: new HashSet<Symbol>(), foreignByKey: false, active: new HashMap<Type, int32>() };
	let out = putInt(createText(), ctx.interf.length);
	for (const sym of ctx.interf) out = putExport(st, out, ctx, sym);
	out = putString(out, ctx.includeDirectives);
	out = putString(out, ctx.compilerFlags);
	out = putString(out, ctx.compileDirectives);
	out = putInt(out, ctx.jsImportRegistry.length);
	for (const entry of ctx.jsImportRegistry) out = putStrings(putString(out, entry.modulePath), entry.names);
	out = putInt(out, errorCount(ctx));
	return textOf(out);
}

export function dispatchDigest(entries: DispMethodEntry[]): string {
	let out = putInt(createText(), entries.length);
	for (const entry of entries) {
		const st: DigestState = {
			modulePath: entry.classSym.modulePath,
			ids: new HashMap<Type, int32>(),
			instances: new HashMap<string, int32>(),
			expanded: new HashSet<Symbol>(),
			foreignByKey: false,
			active: new HashMap<Type, int32>(),
		};
		out = putString(out, symbolKey(entry.classSym));
		out = putString(out, entry.methodName);
		out = putBool(out, entry.overloaded);
		out = putRoutine(st, out, entry.classSym);
		out = putString(out, symbolKey(entry.sym));
		out = putRoutine(st, out, entry.sym);
	}
	return textOf(out);
}

// Write a foreign type by its key only: its module's own surface stamp is in every importer's closure, and its full
// declaration would carry the types a check filled on it.
export function surfaceDigest(modulePath: string, exports: ExportedSymInfo[]): string {
	const st: DigestState = { modulePath, ids: new HashMap<Type, int32>(), instances: new HashMap<string, int32>(), expanded: new HashSet<Symbol>(), foreignByKey: true, active: new HashMap<Type, int32>() };
	let out = putInt(createText(), exports.length);
	for (const info of exports) {
		out = putString(out, info.name);
		const sym = info.sym;
		if (sym.modulePath != modulePath) {
			out = putString(out, symbolKey(sym));
			continue;
		}
		out = putSurface(st, out, sym);
		out = putInt(out, sym.overloads.length);
		for (const ov of sym.overloads) out = putSurface(st, out, ov);
		out = putExtension(out, info.ext);
		out = putInt(out, info.overloadExts.length);
		for (const ext of info.overloadExts) out = putExtension(out, ext);
		out = putType(st, out, info.converterTargetType);
	}
	return textOf(out);
}

function putSurface(st: DigestState, out: TaText, sym: Symbol): TaText {
	out = putInt(out, sym.symbolKind as int32);
	out = putFlags(out, sym.symFlags.excl(SymbolFlag.Used).excl(SymbolFlag.Consumed).excl(SymbolFlag.OverloadValidated));
	out = putTypes(st, out, sym.typeParams);
	out = putType(st, out, sym.symbolType);
	out = putInt(out, sym.staticFields.length);
	for (const field of sym.staticFields) out = putType(st, putString(out, field.name), field.symbolType);
	out = sym.ctorRoutine != null ? putType(st, out, sym.ctorRoutine.symbolType) : hNull(out);
	return putString(out, surfaceText(sym.declNode));
}

export function implDigest(parse: Node): string {
	return nodeText(parse);
}

const DEP = "/dg/dep.ms";
const USE = "/dg/use.ms";
const USE_TEXT = 'import { f } from "./dep";\nexport function g(): int32 { return f(1); }';

function measure(db: TransAmDb): string[] {
	const dep = ifaceDigest(dbTypeCheck(db, DEP)!);
	const use = ifaceDigest(dbTypeCheck(db, USE)!);
	return [dep, use, implDigest(dbParse(db, DEP)!), implDigest(dbParse(db, USE)!)];
}

function digests(depText: string, useText: string = USE_TEXT): string[] {
	const db = createTransAmDb();
	dbSetFileText(db, DEP, depText);
	dbSetFileText(db, USE, useText);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, USE), getFileId(db.fileInput, DEP));
	return measure(db);
}

const BASE_DEP = "export function f(a: int32): int32 { return a + 1; }";

test "a repeated check gives the same digests" {
	const a = digests(BASE_DEP);
	const b = digests(BASE_DEP);
	for (let i = 0; i < 4; i += 1) assert a[i] == b[i];
}

test "a comment leaves both digests unchanged" {
	const base = digests(BASE_DEP);
	const edited = digests("// head\nexport function f(a: int32): int32 { /* inner */ return a + 1; } // tail");
	for (let i = 0; i < 4; i += 1) assert base[i] == edited[i];
}

test "line shifts and whitespace leave both digests unchanged" {
	const base = digests(BASE_DEP);
	const edited = digests("\n\n\nexport   function f(a: int32): int32\n{\n\treturn a + 1;\n}\n");
	for (let i = 0; i < 4; i += 1) assert base[i] == edited[i];
}

test "a private body edit moves the impl digest and not the interface digest" {
	const base = digests("function helper(): int32 { return 1; }\nexport function f(a: int32): int32 { return a + helper(); }");
	const edited = digests("function helper(): int32 { return 2; }\nexport function f(a: int32): int32 { return a + helper(); }");
	assert base[0] == edited[0];
	assert base[1] == edited[1];
	assert base[2] != edited[2];
}

test "an exported body edit moves the impl digest and not the interface digest" {
	const base = digests(BASE_DEP);
	const edited = digests("export function f(a: int32): int32 { return a * 2; }");
	assert base[0] == edited[0];
	assert base[1] == edited[1];
	assert base[2] != edited[2];
	assert base[3] == edited[3];
}

test "a method body edit leaves the interface digest unchanged" {
	const base = digests("export class C { x: int32 = 1; get(): int32 { return this.x; } }");
	const edited = digests("export class C { x: int32 = 1; get(): int32 { return this.x + 1; } }");
	assert base[0] == edited[0];
	assert base[2] != edited[2];
}

test "an exported signature change moves the interface digest" {
	const base = digests(BASE_DEP);
	assert base[0] != digests("export function f(a: int64): int32 { return 1; }")[0];
	assert base[0] != digests("export function f(a: int32): int64 { return 1; }")[0];
	assert base[0] != digests("export function f(a: int32, b: int32 = 2): int32 { return a + 1; }")[0];
}

test "a body edit that writes a parameter moves the interface digest" {
	assert digests("export function f(a: int32): int32 { return a; }")[0] != digests("export function f(a: int32): int32 { a = 2; return a; }")[0];
	const read = "export class P { x: int32 = 1; }\nexport function f(p: P): int32 { return p.x; }";
	const written = "export class P { x: int32 = 1; }\nexport function f(p: P): int32 { p.x = 2; return 1; }";
	assert digests(read)[0] != digests(written)[0];
}

test "an inferred return type change moves the interface digest" {
	const ints = digests("export function f(a: int32) { return 1; }");
	assert ints[0] != digests("export function f(a: int32) { return true; }")[0];
}

test "an overload order change moves the interface digest" {
	const first = "export function f(a: int32): int32 { return 1; }\n";
	const second = "export function f(a: boolean): int32 { return 2; }\n";
	const third = "export function f(a: int64): int32 { return 3; }\n";
	assert digests(first + second)[0] != digests(second + first)[0];
	assert digests(first + second + third)[0] != digests(first + third + second)[0];
}

test "a class field change moves the interface digest" {
	const base = digests("export class C { x: int32 = 1; }");
	assert base[0] != digests("export class C { x: int32 = 1; y: int32 = 2; }")[0];
	assert base[0] != digests("export class C { x: int64 = 1; }")[0];
	assert base[0] != digests("export class C { x: int32 = 2; }")[0];
}

test "an exported constant change moves the interface digest" {
	assert digests("export const k = 1;")[0] != digests("export const k = 2;")[0];
}

const ITEM = 'type Item = { id: string | number; label: string | null };\n';

function making(fields: string): string {
	return ITEM + `export function make() { return { ${fields} } satisfies Item; }`;
}

test "a satisfies result whose field holds another member moves the interface digest" {
	const base = digests(making('id: 7, label: "x"'));
	assert base[0] != digests(making('id: "s", label: "x"'))[0];
	assert base[0] != digests(making("id: 7, label: null"))[0];
}

test "a satisfies result edit that keeps every held member leaves the interface digest unchanged" {
	const base = digests(making('id: 7, label: "x"'));
	assert base[0] == digests(making('id: 8, label: "y"'))[0];
}

test "an unrelated private declaration leaves the interface digest unchanged" {
	const base = digests(BASE_DEP);
	assert base[0] == digests("const hidden = 5;\n" + BASE_DEP)[0];
	assert base[0] == digests("class Hidden { v: int32 = 1; }\n" + BASE_DEP)[0];
	assert base[0] == digests("function other(): int32 { return 9; }\n" + BASE_DEP)[0];
	assert base[2] != digests("const hidden = 5;\n" + BASE_DEP)[2];
}

test "a dependency's interface change reaches the importers whose own output it moves, a body change none" {
	const db = createTransAmDb();
	dbSetFileText(db, "/ch/logic.ms", "export function v(): int32 { return 1; }");
	dbSetFileText(db, "/ch/mid.ms", 'import { v } from "./logic";\nexport function m(): int32 { return v(); }');
	dbSetFileText(db, "/ch/far.ms", 'import { m } from "./mid";\nexport function z(): int32 { return m(); }');
	const edges = [["/ch/mid.ms", "/ch/logic.ms"], ["/ch/far.ms", "/ch/mid.ms"]];
	for (const e of edges) recordModuleImport(db.moduleDeps, getFileId(db.fileInput, e[0]), getFileId(db.fileInput, e[1]));
	const a = chain(db);
	dbSetFileText(db, "/ch/logic.ms", "export function v(): int32 { return 2; }");
	const body = chain(db);
	assert body[0] == a[0] && body[1] == a[1] && body[2] == a[2];
	dbSetFileText(db, "/ch/logic.ms", "export function v(): int64 { return 1; }");
	const sig = chain(db);
	assert sig[0] > a[0] && sig[1] > a[1] && sig[2] == a[2], `${a} -> ${sig}`;
	dbSetFileText(db, "/ch/logic.ms", "export function v(): int32 { return 1; }");
	const undone = chain(db);
	assert undone[0] > sig[0] && undone[1] > sig[1] && undone[2] == a[2], `${sig} -> ${undone}`;
}

function chain(db: TransAmDb): int32[] {
	const changed: int32[] = [];
	for (const path of ["/ch/logic.ms", "/ch/mid.ms", "/ch/far.ms"]) {
		dbTypeCheck(db, path);
		changed.push(cacheGet(db.cache, createQueryKey(TaQueryKind.TypeCheck, getFileId(db.fileInput, path))).changedAt);
	}
	return changed;
}

test "an importer's digest moves with a foreign declaration its interface names, and only with that one" {
	const dep = (x: string, other: string): string => `export class C { x: ${x} = 1; }\nexport function other(): ${other} { return 1; }`;
	const use = 'import { C } from "./dep";\nexport function make(): C { return new C(); }';
	const base = digests(dep("int32", "int32"), use);
	assert base[1] != digests(dep("int64", "int32"), use)[1];
	assert base[1] == digests(dep("int32", "int64"), use)[1];
	const reexport = 'export { C } from "./dep";';
	assert digests(dep("int32", "int32"), reexport)[1] != digests(dep("int64", "int32"), reexport)[1];
}

test "a constant's digest moves with a constant its initializer folds from, foreign or private" {
	const use = 'import { N } from "./dep";\nconst L: int32 = 2;\nexport const K: int32 = N + L;';
	const base = digests("export const N: int32 = 4;", use);
	assert base[1] != digests("export const N: int32 = 5;", use)[1];
	assert base[1] != digests("export const N: int32 = 4;", use.replace("L: int32 = 2", "L: int32 = 3"))[1];
}

test "an errored module still has a digest that moves with its errors" {
	const clean = digests(BASE_DEP);
	const broken = digests("export function f(a: int32): int32 { return nope; }");
	assert clean[0] != broken[0];
}

test "checking importers leaves the exporter digest unchanged" {
	const dep = "export class Base { x: int32 = 1; get(): int32 { return this.x; } }\n"
		+ "export class Box<T> { v: T; constructor(v: T) { this.v = v; } }\n"
		+ "export function f(a: int32): int32 { return a; }\n"
		+ "export function f(a: boolean): int32 { return 1; }\n"
		+ "export function twice<T>(a: T): T { return a; }";
	const use = 'import { Base, Box, f, twice } from "./dep";\n'
		+ "class Derived extends Base { y: int32 = 2; }\n"
		+ "const d = new Derived();\n"
		+ "const b = new Box<int32>(3);\n"
		+ "const r = f(d.get()) + f(true) + twice(1);\n"
		+ "export function f2(a: int32): int32 { return f(a); }";
	const db = createTransAmDb();
	dbSetFileText(db, DEP, dep);
	dbSetFileText(db, USE, use);
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, USE), getFileId(db.fileInput, DEP));
	const depCtx = dbTypeCheck(db, DEP)!;
	const before = ifaceDigest(depCtx);
	const beforeImpl = implDigest(dbParse(db, DEP)!);
	assert errorCount(dbTypeCheck(db, USE)!) == 0;
	assert ifaceDigest(depCtx) == before;
	assert implDigest(dbParse(db, DEP)!) == beforeImpl;
}

test "a foreign type reference is keyed by its symbol" {
	const owner = createStruct("Far", [], [], true);
	const sym = makeSymbol("Far", SymbolKind.Class, owner, false);
	sym.modulePath = "/elsewhere.ms";
	owner.sym = sym;
	const db = createTransAmDb();
	dbSetFileText(db, DEP, "export class Near { x: int32 = 1; }");
	const ctx = dbTypeCheck(db, DEP)!;
	const here = ifaceDigest(ctx);
	const near = ctx.interf[0];
	near.symbolType.typeChildren.push(owner);
	near.symbolType.typeNames.push("far");
	const withKey = ifaceDigest(ctx);
	assert withKey != here;
	sym.disamb = 7;
	assert ifaceDigest(ctx) != withKey;
}

test "an anonymous foreign symbol has no key" {
	const owner = createStruct("Far", [], [], true);
	const sym = makeSymbol("Far", SymbolKind.Class, owner, false);
	sym.modulePath = "/elsewhere.ms";
	sym.symFlags = sym.symFlags.incl(SymbolFlag.Anon);
	owner.sym = sym;
	const db = createTransAmDb();
	dbSetFileText(db, DEP, "export class Near { x: int32 = 1; }");
	const ctx = dbTypeCheck(db, DEP)!;
	ctx.interf[0].symbolType.typeChildren.push(owner);
	ctx.interf[0].symbolType.typeNames.push("far");
	let message = "";
	try { ifaceDigest(ctx); } catch (e) { message = (e as Error).message; }
	assert message.contains("is local to its module and has no key"), message;
}

test "a wrapper type written twice reads the same as one object used twice" {
	const db = createTransAmDb();
	dbSetFileText(db, DEP, "export let a: string[] = [];\nexport let b: string[] = [];");
	const ctx = dbTypeCheck(db, DEP)!;
	const shared = ifaceDigest(ctx);
	assert ctx.interf[0].symbolType == ctx.interf[1].symbolType;
	ctx.interf[1].symbolType = copyTypeShallow(ctx.interf[0].symbolType);
	assert ifaceDigest(ctx) == shared;
}

test "a generic instance written twice reads the same as one object used twice" {
	const db = createTransAmDb();
	dbSetFileText(db, DEP, "export let a: Promise<string> = null as unknown as Promise<string>;\nexport let b: Promise<string> = null as unknown as Promise<string>;");
	const ctx = dbTypeCheck(db, DEP)!;
	ctx.interf[1].symbolType = ctx.interf[0].symbolType;
	const shared = ifaceDigest(ctx);
	ctx.interf[1].symbolType = copyTypeShallow(ctx.interf[0].symbolType);
	assert ifaceDigest(ctx) == shared;
}

test "a union written twice reads the same as one object used twice" {
	const db = createTransAmDb();
	dbSetFileText(db, DEP, "export let a: string | number = 1;\nexport let b: string | number = 2;");
	const ctx = dbTypeCheck(db, DEP)!;
	ctx.interf[1].symbolType = ctx.interf[0].symbolType;
	const shared = ifaceDigest(ctx);
	assert ctx.interf[0].symbolType.kind == TypeKind.Union;
	ctx.interf[1].symbolType = copyTypeShallow(ctx.interf[0].symbolType);
	assert ifaceDigest(ctx) == shared;
}

test "a union that holds itself reads the same as a copy that holds itself" {
	const db = createTransAmDb();
	dbSetFileText(db, DEP, "export let a: string | number = 1;\nexport let b: string | number = 2;");
	const ctx = dbTypeCheck(db, DEP)!;
	const one = copyTypeShallow(ctx.interf[0].symbolType);
	one.typeChildren = [one.typeChildren[0], one];
	ctx.interf[0].symbolType = one;
	ctx.interf[1].symbolType = one;
	const shared = ifaceDigest(ctx);
	const other = copyTypeShallow(ctx.interf[0].symbolType);
	other.typeChildren = [other.typeChildren[0], other];
	ctx.interf[1].symbolType = other;
	assert ifaceDigest(ctx) == shared;
}
