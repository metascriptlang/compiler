import { platform } from "std/process";
import { DispatchRegistry, DispatchRecords, DispatchReadSink, DispMethodEntry, createDispatchRegistry } from "./dispatchRegistry";
import type { FlowMemos } from "./flowMemos";
import { CheckScratch } from "./checkScratch";
import { DefaultsRows, DefaultsTables } from "./declarationTables";
export { DefaultsRows, DefaultsTables } from "./declarationTables";
import { HookedInstance, HostedHook, InstantiationState } from "./instantiationState";
import { DefineTable, createDefineTable } from "../compiler/defines";
export { DispatchRegistry, DispatchRecords, DispatchReadSink, DispMethodEntry, createDispatchRegistry } from "./dispatchRegistry";
import { sameDeclaredSym, isNumeric, peelThrough, PEEL_ALIAS, TargetInfo, hostTargetInfo, unknownRefusal, UnknownRefusal, noneType, inferredType, isUnresolvedType, hasGenericParams, unifyType, createUnifyBindings, typeNameOf, typeDisplayName, createFunction, getMinArity, setMinArity, withoutReadonlyView, createReadonlyView, classParentOf, declaredBasesOf, classDeclaredParentOf, distinctWidenBody, isArrayShaped, sameGenericBaseKey } from "./types";
import { isUnnamedShape, isAssignable, sameType, isReinterpretUnsafe, scoreCandidatePriority, cmpCandidates, isNoMatch, emptyCandidateScore, typeRelation, TypeRelation } from "./compat";
import { isMetaBuiltin, Scope, SymbolTable, ScopeKind, SymbolFlag, createSymbolTable, hasFlag, isTypeSymbol, setFlag, lookupSymbol, lookupStd, markUsed, makeSymbol, RoutineFlag, routineFlagSet, refuseRoutineFlagDecodeWhileSealed, decodeRoutineFlags } from "./symbol";
import { IdentCache } from "./idents";
import { Module, ModuleGraph, createModuleGraph, createModule } from "../module/graph";
import { Node, NodeKind, NodeFlag, SourceLocation, createNodeAt, DeclKind, Type, TypeKind, Symbol, SymbolKind, FunctionDeclData, MethodDeclData, ArrowFunctionData, FunctionExprData, DecoratedDeclData, AttachedOp, BuiltinKind, FlowNode } from "../ast/node";
import { findChar, splitTopLevel } from "../utils/string";
import { InitTracker, createInitTracker } from "./initTracker";
import { AffineTracker, createAffineTracker } from "./spawnAffinity";
import { mangle } from "../codegen/c/names";
import { lowerReadsOn, recordLowerRead, lowerSymKey } from "../compiler/transam/lowerReads";
import type { HostRoutines } from "../raiser/hostRegistry";
import { CompileArena, currentGeneration, readsGenerationOf, resealModule } from "./generation";

// ===== Export Registry (cross-module type propagation) =====
// Lives only during checkModuleGraph execution — NOT on Module/ModuleGraph (DRC constraint).
// Reference implementation equivalent: per-module public symbol table.

// ===== JS Import Registry (for @import directive) =====
// Parallels @include for C: tells JS codegen which npm/node modules to import from.

export interface JsImportEntry {
	modulePath: string;    // e.g. "node:fs", "@solana/web3.js"
	names: string[];       // e.g. ["readFileSync", "existsSync"]
}

export interface ExportedSymInfo {
	name: string;
	sym: Symbol;
	ext: ExtensionMethod | null;
	overloadExts: (ExtensionMethod | null)[];
	converterTargetType: Type | null;
	keep: Node[];                     // the declaring context's out-of-tree holder, which keeps the declaration `sym` names once that context is gone
}

export interface ModuleExports {
	modulePath: string;
	symbols: ExportedSymInfo[];
	generation: CompileArena | null;  // in a kept db, the generation of the query that made these exports; a reader holds it
}

export interface ExportRegistry {
	entries: ModuleExports[];
	moduleIndex: HashMap<string, number>;  // modulePath → index in entries[]
	// An incomplete C struct or union is one type per tag across every translation unit
	// (C11 6.2.7), so every header that names it declares the same symbol.
	cTags: HashMap<string, Symbol>;
}

export function createExportRegistry(): ExportRegistry {
	return { entries: [], moduleIndex: new HashMap<string, number>(), cTags: new HashMap<string, Symbol>() };
}

export function registerModuleExports(registry: ExportRegistry, modulePath: string, exports: ExportedSymInfo[], generation: CompileArena | null = currentGeneration()): void {
	const entry: ModuleExports = { modulePath, symbols: exports, generation };
	registry.moduleIndex.set(modulePath, registry.entries.length);
	registry.entries.push(entry);
}

// Replace existing module's exports (Phase 2 updates Phase 1 placeholders)
export function updateModuleExports(registry: ExportRegistry, modulePath: string, exports: ExportedSymInfo[], generation: CompileArena | null = currentGeneration()): void {
	const i = registry.moduleIndex.get(modulePath);
	if (i != null) {
		const e = registry.entries[i];
		const was = e.generation;
		e.symbols = exports;
		e.generation = generation;
		if (was != null && was !== generation) resealModule(was.modulePath);
		return;
	}
	registerModuleExports(registry, modulePath, exports, generation);
}

// What a reader of a context holds: the sealed query's hold, or the generation of a query still running.
export function contextHold(ctx: CheckerContext | null): CompileArena | null {
	if (ctx == null) return null;
	return ctx.held ?? ctx.generation;
}

export function findModuleExports(registry: ExportRegistry, modulePath: string): ModuleExports {
	const i = registry.moduleIndex.get(modulePath);
	if (i != null) {
		const entry = registry.entries[i];
		readsGenerationOf(entry.generation);
		return entry;
	}
	return null as unknown as ModuleExports;
}

const MACRO_PRELUDE_MODULE = "std/meta/index.ms";

export function macroPreludeSym(ctx: CheckerContext, name: string): Symbol | null {
	return macroPreludeIn(ctx.exportRegistry, name) ?? macroPreludeScoped(ctx.preludeCtx != null ? ctx.preludeCtx : ctx, name);
}

function macroPreludeScoped(prelude: CheckerContext, name: string): Symbol | null {
	for (const path of prelude.preludeModuleScopes.keys()) {
		if (!path.endsWith(MACRO_PRELUDE_MODULE)) continue;
		for (const s of prelude.preludeModuleScopes.get(path)!) {
			if (s.name == name && isMetaBuiltin(s.builtinKind)) return s;
		}
	}
	return null;
}

function macroPreludeIn(registry: ExportRegistry | null, name: string): Symbol | null {
	if (registry == null) return null;
	for (const mod of registry.entries) {
		if (!mod.modulePath.endsWith(MACRO_PRELUDE_MODULE)) continue;
		const e = findExportedSymbol(registry, mod.modulePath, name);
		if (e != null && e.sym != null && isMetaBuiltin(e.sym.builtinKind)) return e.sym;
	}
	return null;
}

export function macroPreludeKind(ctx: CheckerContext, name: string): BuiltinKind {
	return macroPreludeSym(ctx, name)?.builtinKind ?? BuiltinKind.None;
}

// The std scope is the injected prelude, except where std's prelude is itself being checked:
// there nothing is injected, or a prelude module is not injected into itself.
export function stdSymbol(ctx: CheckerContext, name: string): Symbol | null {
	const checkingStd = ctx.preludeCtx == null || (ctx.currentModule != null && ctx.currentModule.stdPrelude);
	return lookupStd(ctx.table, name) ?? (checkingStd ? lookupSymbol(ctx.table, name) : null);
}

export function findExportedSymbol(registry: ExportRegistry, modulePath: string, name: string): ExportedSymInfo {
	const modExports = findModuleExports(registry, modulePath);
	if (modExports == null) return null as unknown as ExportedSymInfo;
	for (const sym of modExports.symbols) {
		if (sym.name == name) return sym;
	}
	return null as unknown as ExportedSymInfo;
}

// ===== Export Info Builder (shared by orchestrator + loadPreludeSubModules) =====

export function buildExportInfo(sym: Symbol, extensionRegistry: ExtensionRegistry, modulePath: string, ctx: CheckerContext, exportedName: string = ""): ExportedSymInfo {
	let primaryExt: ExtensionMethod | null = null;
	if (extensionRegistry != null && sym.symbolKind == SymbolKind.Function) primaryExt = findExtensionBySym(extensionRegistry, sym, exportedName);

	const ovExts: (ExtensionMethod | null)[] = [];
	for (const ov of sym.overloads) {
		ovExts.push(extensionRegistry != null ? findExtensionBySym(extensionRegistry, ov) : null);
	}

	let mConverterTargetType: Type = null as unknown as Type;
	if (sym.symbolKind == SymbolKind.Macro && ctx != null) {
		const ctt = ctx.converterTargetTypes.get(sym);
		if (ctt != null) { mConverterTargetType = ctt; }
	}

	return {
		name: exportedName != "" ? exportedName : sym.name, sym,
		ext: primaryExt, overloadExts: ovExts,
		converterTargetType: mConverterTargetType,
		keep: ctx != null ? ctx.outOfTree : [],
	};
}

// Collect all exported symbols: scope symbols + class method extensions.
// Single source of truth — used by orchestrator (multi-module) and TransAm (LSP).
export function exportSym(ctx: CheckerContext, sym: Symbol): void {
	exportSymAs(ctx, sym, sym.name);
}

export function exportSymAs(ctx: CheckerContext, sym: Symbol, name: string): void {
	setFlag(sym, SymbolFlag.Exported);
	if (!ctx.interfSet.has(sym)) {
		ctx.interfSet.add(sym);
		ctx.interf.push(sym);
		ctx.interfNames.set(sym, [name]);
		return;
	}
	const names = exportedNamesOf(ctx, sym);
	if (names.includes(name)) return;
	names.push(name);
	ctx.interfNames.set(sym, names);
}

function exportedNamesOf(ctx: CheckerContext, sym: Symbol): string[] {
	return ctx.interfNames.get(sym) ?? [sym.name];
}

export function noteImported(ctx: CheckerContext, sym: Symbol): void {
	if (sym.modulePath == ctx.modulePath || ctx.ownModules.has(sym.modulePath)) return;
	ctx.importSet.add(sym);
	for (const ov of sym.overloads) ctx.importSet.add(ov);
}

export function shadowedImportOf(ctx: CheckerContext, sym: Symbol): Symbol | null {
	return ctx.shadowedImports.get(sym) ?? null;
}

export function markUsedIn(ctx: CheckerContext, sym: Symbol): void {
	markUsed(sym);
	if (ctx.importSet.has(sym)) ctx.usedImports.add(sym);
	const owner = sym.symbolType != null && sym.symbolType.kind == TypeKind.Enum ? sym.symbolType.sym : null;
	if (owner != null && ctx.importSet.has(owner)) ctx.usedImports.add(owner);
}

export function isPreludeExport(preludeCtx: CheckerContext, sym: Symbol): boolean {
	if (preludeCtx.preludeExports.has(sym)) return true;
	return hasFlag(sym, SymbolFlag.Exported) && !preludeCtx.importSet.has(sym);
}

export function isExportedBy(ctx: CheckerContext, sym: Symbol): boolean {
	return ctx.interfSet.has(sym);
}

function pushExport(ctx: CheckerContext, modulePath: string, exports: ExportedSymInfo[], covered: HashSet<Symbol>, sym: Symbol): void {
	if (covered.has(sym)) return;
	for (const name of exportedNamesOf(ctx, sym)) exports.push(buildExportInfo(sym, ctx.extensionRegistry, modulePath, ctx, name));
	covered.add(sym);
	for (const ov of sym.overloads) covered.add(ov);
}

export function collectExports(ctx: CheckerContext, modulePath: string): ExportedSymInfo[] {
	const exports: ExportedSymInfo[] = [];
	const covered = new HashSet<Symbol>();
	for (const sym of ctx.table.current.symbols.values()) {
		if (isExportedBy(ctx, sym)) pushExport(ctx, modulePath, exports, covered, sym);
	}
	if (ctx.extensionRegistry != null) {
		for (const ext of extensionsOf(ctx.extensionRegistry)) {
			const extSym = ext.sym;
			if (extSym != null && isExportedBy(ctx, extSym)) pushExport(ctx, modulePath, exports, covered, extSym);
		}
	}
	let ii = 0;
	while (ii < ctx.interf.length) {
		const sym = ctx.interf[ii];
		if (sym.overloadIdx == 0) pushExport(ctx, modulePath, exports, covered, sym);
		ii = ii + 1;
	}
	return exports;
}

// ===== Extension Registry (extension method tracking) =====
// Tracks "function f(this self: Type)" declarations for method resolution.

// sym: the declaring routine; its symbolType is the method's type (getExtFnType).
// class (not interface) — reference parity: symbol is a ref type. Lookup results must be
// nullable (null = not found), which requires pointer semantics.
export class ExtensionMethod {
	methodName: string;
	sourcePath: string;
	isStatic: boolean;
	sym: Symbol | null;            // authoritative type source (sym.symbolType)
	scopeDepth: number;     // 0 = imported/prelude, 1 = current module (for overload resolution)
}

export class ExtensionRegistry {
	// A registry reads through `base` (its first `baseCount` own entries, then its own
	// base) before its own entries, the way a module reads an import's interface.
	own: ExtensionMethod[];
	// own[] chained by methodName in registration order (-1 ends a chain);
	// registerExtension and truncateExtensions keep it in step with own[].
	byNameHead: HashMap<string, int32>;
	byNameTail: HashMap<string, int32>;
	byNameNext: int32[];
	byNamePrev: int32[];
	base: ExtensionRegistry | null;
	baseCount: int32;
	sealed: boolean;
	truncations: int32;
	exportLayer: ExtensionRegistry | null;
	sourceSeen: int32;
	sourceTruncations: int32;
}

export function createExtensionRegistry(): ExtensionRegistry {
	return {
		own: [],
		byNameHead: new HashMap<string, int32>(), byNameTail: new HashMap<string, int32>(),
		byNameNext: [], byNamePrev: [],
		base: null, baseCount: 0, sealed: false, truncations: 0,
		exportLayer: null, sourceSeen: 0, sourceTruncations: 0,
	};
}

export function createLayeredExtensionRegistry(base: ExtensionRegistry): ExtensionRegistry {
	const r = createExtensionRegistry();
	r.base = base;
	r.baseCount = base.own.length;
	return r;
}

export function createExtMethod(methodName: string, sourcePath: string, isStatic: boolean, sym: Symbol, scopeDepth: number): ExtensionMethod {
	return { methodName, sourcePath, isStatic, sym, scopeDepth };
}

export function reexportExt(ext: ExtensionMethod, methodName: string, sourcePath: string, sym: Symbol, scopeDepth: number): ExtensionMethod {
	return createExtMethod(methodName, sourcePath, ext.isStatic, sym, scopeDepth);
}

export class DefaultsMark {
	checked: int32 = 0;
	stored: int32 = 0;
}

export function defaultsMark(t: DefaultsTables): DefaultsMark {
	const mark = new DefaultsMark();
	mark.checked = t.log.checked.length as int32;
	mark.stored = t.log.stored.length as int32;
	return mark;
}

export function defaultsFrom(t: DefaultsTables, mark: DefaultsMark): DefaultsRows {
	const rows = new DefaultsRows();
	rows.checked = t.log.checked.slice(mark.checked);
	rows.stored = t.log.stored.slice(mark.stored);
	rows.sources = t.log.sources.slice(mark.stored);
	return rows;
}

export function defaultsRows(t: DefaultsTables): DefaultsRows {
	const rows = new DefaultsRows();
	for (const def of t.checked) rows.checked.push(def);
	for (const [stored, source] of t.sources) {
		rows.stored.push(stored);
		rows.sources.push(source);
	}
	return rows;
}

export function replayDefaults(t: DefaultsTables, rows: DefaultsRows): void {
	for (const def of rows.checked) t.checked.add(def);
	for (let i = 0; i < rows.stored.length; i += 1) t.sources.set(rows.stored[i], rows.sources[i]);
}

export function defaultsOf(ctx: CheckerContext): DefaultsTables {
	return mintingCtx(ctx).dispatchRegistry.defaults;
}

export function noteDefaultSource(t: DefaultsTables, stored: Node, source: Node): void {
	t.sources.set(stored, source);
	t.log.stored.push(stored);
	t.log.sources.push(source);
}

export function sourceOfDefault(t: DefaultsTables, stored: Node): Node {
	const source = t.sources.get(stored);
	return source != null ? source : stored;
}

export function noteDefaultCheckedAtDeclaration(t: DefaultsTables, def: Node): void {
	t.checked.add(def);
	t.log.checked.push(def);
}

export function defaultCheckedAtDeclaration(t: DefaultsTables, def: Node): boolean {
	return t.checked.has(def);
}

// Both dedup rules need an equal methodName, so only that name's chains are scanned.
// The second rule: the same logical extension may register through several import /
// re-export paths producing distinct Symbol instances for one definition (same name,
// modulePath, kind and location); without it `obj.asNumber()` reports "Ambiguous
// overloaded extension method" though only one definition exists.
function holdsSameExtension(registry: ExtensionRegistry, limit: int32, method: ExtensionMethod, msym: Symbol): boolean {
	const base = registry.base;
	if (base != null && holdsSameExtension(base, registry.baseCount, method, msym)) return true;
	let ci = registry.byNameHead.get(method.methodName) ?? -1;
	while (ci >= 0 && ci < limit) {
		const other = registry.own[ci];
		const osym = other.sym;
		if (osym != null) {
			if (osym == msym) return true;
			if (msym.modulePath != ""
					&& osym.name == msym.name
					&& osym.modulePath == msym.modulePath
					&& other.isStatic == method.isStatic
					&& osym.location.line == msym.location.line
					&& osym.location.column == msym.location.column) {
				return true;
			}
		}
		ci = registry.byNameNext[ci];
	}
	return false;
}

function appendExtension(registry: ExtensionRegistry, method: ExtensionMethod): void {
	const msym = method.sym;
	if (msym != null && holdsSameExtension(registry, registry.own.length, method, msym)) return;
	const idx = registry.own.length;
	registry.own.push(method);
	const tail = registry.byNameTail.get(method.methodName) ?? -1;
	registry.byNameNext.push(-1);
	registry.byNamePrev.push(tail);
	if (tail >= 0) {
		registry.byNameNext[tail] = idx;
	} else {
		registry.byNameHead.set(method.methodName, idx);
	}
	registry.byNameTail.set(method.methodName, idx);
}

export function registerExtension(registry: ExtensionRegistry, method: ExtensionMethod): void {
	if (registry.sealed) throw new Error(`internal: extension '${method.methodName}' registered into a shared export layer`);
	appendExtension(registry, method);
}

// Drop every own extension registered after the first `count` (instantiation
// scratch). Entries leave from the end, so each is the tail of its name chain.
export function truncateExtensions(registry: ExtensionRegistry, count: int32): void {
	if (registry.sealed) throw new Error("internal: truncating a shared export layer");
	if (count < registry.own.length) registry.truncations += 1;
	let i = registry.own.length - 1;
	while (i >= count) {
		const name = registry.own[i].methodName;
		const prev = registry.byNamePrev[i];
		if (prev >= 0) {
			registry.byNameNext[prev] = -1;
			registry.byNameTail.set(name, prev);
		} else {
			registry.byNameHead.delete(name);
			registry.byNameTail.delete(name);
		}
		i -= 1;
	}
	registry.own.shrink(count);
	registry.byNameNext.length = count;
	registry.byNamePrev.length = count;
}

export function ownExtensionCount(registry: ExtensionRegistry): int32 {
	return registry.own.length;
}

function collectExtensions(registry: ExtensionRegistry, limit: int32, out: ExtensionMethod[]): void {
	const base = registry.base;
	if (base != null) collectExtensions(base, registry.baseCount, out);
	for (let i = 0; i < limit; i += 1) out.push(registry.own[i]);
}

// Every extension the registry sees, its layers first, in registration order.
export function extensionsOf(registry: ExtensionRegistry): ExtensionMethod[] {
	const out: ExtensionMethod[] = [];
	collectExtensions(registry, registry.own.length, out);
	return out;
}

// The extensions of `registry` that `reader` does not already see through a layer they share.
export function extensionsUnsharedWith(registry: ExtensionRegistry, reader: ExtensionRegistry): ExtensionMethod[] {
	if (registry.base == null || registry.base != reader.base || registry.baseCount > reader.baseCount) return extensionsOf(registry);
	const out: ExtensionMethod[] = [];
	for (const m of registry.own) out.push(m);
	return out;
}

let _exportLayerBuilds: int32 = 0;
export function exportLayerBuildCount(): int32 { return _exportLayerBuilds; }

// The exported extensions of a prelude-like `source` as importers see them (scope depth 0),
// built once and extended as the source grows; importers read it through
// createLayeredExtensionRegistry instead of copying it. A source truncated or a base grown
// since the layer was built gets a new layer, so a registry made from the old one keeps
// exactly what it saw.
export function exportedExtensionLayer(source: ExtensionRegistry, base: ExtensionRegistry | null): ExtensionRegistry {
	if (source.base != null) throw new Error("internal: an export layer is built over a registry that reads through another");
	const baseCount = base != null ? base.own.length : 0;
	let layer = source.exportLayer;
	if (layer == null || layer.base != base || layer.baseCount != baseCount || layer.sourceTruncations != source.truncations) {
		_exportLayerBuilds += 1;
		layer = createExtensionRegistry();
		layer.base = base;
		layer.baseCount = baseCount;
		layer.sourceTruncations = source.truncations;
		layer.sealed = true;
		source.exportLayer = layer;
	}
	while (layer.sourceSeen < source.own.length) {
		const ext = source.own[layer.sourceSeen];
		if (ext.sym != null && hasFlag(ext.sym, SymbolFlag.Exported)) {
			appendExtension(layer, reexportExt(ext, ext.methodName, ext.sourcePath, ext.sym!, 0));
		}
		layer.sourceSeen += 1;
	}
	return layer;
}

function hasVisibleName(registry: ExtensionRegistry, limit: int32, methodName: string): boolean {
	const head = registry.byNameHead.get(methodName) ?? -1;
	if (head >= 0 && head < limit) return true;
	const base = registry.base;
	return base != null && hasVisibleName(base, registry.baseCount, methodName);
}

// hasExtensionByName — check if ANY extension has this method name (any receiver)
export function hasExtensionByName(registry: ExtensionRegistry, methodName: string): boolean {
	return hasVisibleName(registry, registry.own.length, methodName);
}

// findExtensionBySym — match by symbol identity (not name).
// Class method symbols have mangled names (GPUInstance_release) but their extension
// registry entries use original names (release). Symbol identity bridges the mismatch.
export function findExtensionBySym(registry: ExtensionRegistry, sym: Symbol, name: string = ""): ExtensionMethod {
	if (name != "") {
		const named = scanBySym(registry, registry.own.length, sym, name);
		if (named != null) return named;
	}
	return scanBySym(registry, registry.own.length, sym, "") as unknown as ExtensionMethod;
}

export function extensionOfSym(registry: ExtensionRegistry, sym: Symbol): ExtensionMethod | null {
	return scanBySym(registry, registry.own.length, sym, "");
}

function scanBySym(registry: ExtensionRegistry, limit: int32, sym: Symbol, name: string): ExtensionMethod | null {
	const base = registry.base;
	if (base != null) {
		const inBase = scanBySym(base, registry.baseCount, sym, name);
		if (inBase != null) return inBase;
	}
	for (let i = 0; i < limit; i += 1) {
		const m = registry.own[i];
		if (m.sym == sym && (name == "" || m.methodName == name)) return m;
	}
	return null;
}

// findAllExtensionsByName — find ALL extensions with a given method name (any receiver).
// Standard reference pattern: candidates are collected by name, then filtered by type compatibility
// at the call site using isAssignable (not a name comparison).
let _faeCount: float64 = 0;
export function findAllExtensionsByNameProfile(): float64[] { return [_faeCount]; }
export function findAllExtensionsByName(registry: ExtensionRegistry, methodName: string): ExtensionMethod[] {
	_faeCount = _faeCount + 1;
	const results: ExtensionMethod[] = [];
	collectByName(registry, registry.own.length, methodName, results);
	return results;
}

function collectByName(registry: ExtensionRegistry, limit: int32, methodName: string, results: ExtensionMethod[]): void {
	const base = registry.base;
	if (base != null) collectByName(base, registry.baseCount, methodName, results);
	let i = registry.byNameHead.get(methodName) ?? -1;
	while (i >= 0 && i < limit) {
		results.push(registry.own[i]);
		i = registry.byNameNext[i];
	}
}

// An alias is transparent in type identity, so a receiver written through one
// owns the same static extensions as the type it denotes.
function denotedOwner(sym: Symbol): Symbol {
	if (sym.symbolKind != SymbolKind.TypeAlias || sym.symbolType == null) return sym;
	return nominalTypeSym(sym.symbolType) ?? sym;
}

export function isStaticExtOf(ext: ExtensionMethod, owner: Symbol): boolean {
	if (!ext.isStatic || ext.sym == null || ext.sym.staticOwner == null) return false;
	return sameDeclaredSym(denotedOwner(ext.sym.staticOwner), denotedOwner(owner));
}

export function filterStaticExtsByOwner(exts: ExtensionMethod[], owner: Symbol): ExtensionMethod[] {
	const results: ExtensionMethod[] = [];
	for (const e of exts) {
		if (isStaticExtOf(e, owner)) results.push(e);
	}
	return results;
}

export function getExtFnType(ext: ExtensionMethod): Type {
	if (ext.sym != null && ext.sym.symbolType != null && ext.sym.symbolType.kind == TypeKind.Function) {
		return ext.sym.symbolType;
	}
	return noneType();
}

// Reference parity: an infix/prefix operator is resolved exactly like a normal
// call, over EVERY
// symbol bearing that name. A receiver-form (`this`) declaration and a plain
// `function \`op\`(a, b)` declaration are one candidate set, scored by one relation.
function isSelectableAfterMonomorphization(sym: Symbol): boolean {
	if (sym == null) return false;
	if (sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return false;
	return !hasGenericParams(sym.symbolType);
}

function addPlainOperatorCandidates(cands: ExtensionMethod[], table: SymbolTable | null, methodName: string): void {
	if (table == null) return;
	const sym = lookupSymbol(table, methodName);
	if (sym == null) return;
	addPlainOperatorCandidate(cands, sym);
	for (const ov of sym.overloads) addPlainOperatorCandidate(cands, ov);
}

function addPlainOperatorCandidate(cands: ExtensionMethod[], sym: Symbol): void {
	if (!isSelectableAfterMonomorphization(sym)) return;
	let i = 0;
	while (i < cands.length) {
		if (cands[i].sym == sym) return;
		i = i + 1;
	}
	cands.push(createExtMethod(sym.name, "", false, sym, 1));
}

function pickBestOperatorCandidate(cands: ExtensionMethod[], argTypes: Type[]): ExtensionMethod {
	let best: ExtensionMethod = null as unknown as ExtensionMethod;
	let bestFt: Type = null as unknown as Type;
	let bestScore = emptyCandidateScore();
	let i = 0;
	while (i < cands.length) {
		const m = cands[i];
		i = i + 1;
		const ft = getExtFnType(m);
		if (ft == null || ft.kind != TypeKind.Function) continue;
		if (ft.typeChildren.length != argTypes.length) continue;
		const score = scoreCandidatePriority(ft.typeChildren, argTypes, getMinArity(ft));
		if (isNoMatch(score)) continue;
		score.calleeScope = m.scopeDepth;
		if (best == null || cmpCandidates(score, bestScore, ft, bestFt) > 0) {
			best = m; bestScore = score; bestFt = ft;
		}
	}
	return best;
}

export function resolveOperatorCall(table: SymbolTable | null, registry: ExtensionRegistry, methodName: string, argTypes: Type[]): ExtensionMethod {
	return resolveOperatorCallAt(table, null, registry, methodName, argTypes);
}

export function resolveUserOperator(ctx: CheckerContext, op: string, argTypes: Type[]): ExtensionMethod {
	const instantiation = ctx.instantiatingCtx != null ? ctx.instantiatingCtx.table : null;
	return resolveOperatorCallAt(ctx.table, instantiation, ctx.extensionRegistry, op, argTypes);
}

export function resolveOperatorCallAt(table: SymbolTable | null, instantiation: SymbolTable | null, registry: ExtensionRegistry, methodName: string, argTypes: Type[]): ExtensionMethod {
	const cands: ExtensionMethod[] = [];
	if (registry != null) {
		const exts = findAllExtensionsByName(registry, methodName);
		let i = 0;
		while (i < exts.length) {
			cands.push(exts[i]);
			i = i + 1;
		}
	}
	addPlainOperatorCandidates(cands, table, methodName);
	if (instantiation != null && instantiation != table) addPlainOperatorCandidates(cands, instantiation, methodName);
	const best = pickBestOperatorCandidate(cands, argTypes);
	return best != null && builtinOperatorBeats(best, methodName, argTypes) ? null as unknown as ExtensionMethod : best;
}

function isNumberOperator(name: string): boolean {
	return match (name) {
		"+" | "-" | "*" | "/" | "%" | "**" | "&" | "|" | "^" | "~" | "<<" | ">>" | ">>>"
			| "==" | "===" | "!=" | "!==" | "<" | "<=" | ">" | ">="
			| "+=" | "-=" | "*=" | "/=" | "%=" | "**=" | "&=" | "|=" | "^=" | "<<=" | ">>=" | ">>>=" => true,
		_ => false,
	};
}

function builtinOperatorBeats(user: ExtensionMethod, methodName: string, argTypes: Type[]): boolean {
	if (!isNumberOperator(methodName)) return false;
	for (const t of argTypes) {
		if (!isNumeric(t) || !sameType(t, argTypes[0])) return false;
	}
	const ft = getExtFnType(user);
	const userScore = scoreCandidatePriority(ft.typeChildren, argTypes, getMinArity(ft));
	userScore.calleeScope = user.scopeDepth;
	return cmpCandidates(scoreCandidatePriority(argTypes, argTypes, argTypes.length), userScore, null, null) > 0;
}

// Strip receiver (param[0]) from an extension's function type for overload scoring.
// Preserves minArity so scoreCandidatePriority handles default params correctly.
export function stripReceiverParam(fnType: Type): Type {
	if (fnType.typeChildren.length == 0) return fnType;
	const params: Type[] = [];
	const names: string[] = [];
	let i = 1;
	while (i < fnType.typeChildren.length) {
		params.push(fnType.typeChildren[i]);
		i = i + 1;
	}
	i = 1;
	while (i < fnType.typeNames.length) {
		names.push(fnType.typeNames[i]);
		i = i + 1;
	}
	const stripped = createFunction(params, names, fnType.typeReturn);
	const origMin = getMinArity(fnType);
	if (origMin > 0) setMinArity(stripped, origMin - 1);
	return stripped;
}

// ===== Receiver Matching (shared by checker + LSP) =====
// Standard reference pattern: compare nominal types by identity using isAssignable,
// not a name comparison.

function isHeapArray(t: Type): boolean {
	const s = withoutReadonlyView(t);
	return s.kind == TypeKind.Ref && s.typeReturn != null && s.typeReturn.kind == TypeKind.Array;
}

// A value `Vec<T>` has no RC header, so a body that keeps a `T[]` receiver (a field, a generator
// env, a return) would incref outside any object. Only a native routine, which borrows the array
// for the call, takes a Vec as `this arr: T[]`.
export function vecMeetsRetainingReceiver(ext: ExtensionMethod, receiverType: Type, objType: Type): boolean {
	if (!isHeapArray(receiverType)) return false;
	let obj = withoutReadonlyView(objType);
	if ((obj.kind == TypeKind.Var || obj.kind == TypeKind.Ptr) && obj.typeReturn != null) obj = obj.typeReturn;
	if (obj.kind != TypeKind.Array) return false;
	if (ext.sym == null || ext.sym.declNode == null || ext.sym.declNode.kind != NodeKind.FunctionDecl) return true;
	return (ext.sym.declNode.data as FunctionDeclData).fnFlags.indexOf("extern", 0) < 0;
}

// The extension a Vec call would have reached before `vecMeetsRetainingReceiver` refused it, for the message.
export function findVecRefusedExt(exts: ExtensionMethod[], objType: Type): ExtensionMethod | null {
	for (const ext of exts) {
		if (ext.isStatic) continue;
		const fnType = getExtFnType(ext);
		if (fnType.kind != TypeKind.Function || fnType.typeChildren.length == 0) continue;
		if (vecMeetsRetainingReceiver(ext, fnType.typeChildren[0], objType)) return ext;
	}
	return null;
}

export function vecRefusalMessage(ext: ExtensionMethod, property: string, objType: Type): string {
	const recv = typeDisplayName(withoutReadonlyView(getExtFnType(ext).typeChildren[0]));
	return `'${property}' takes a heap array receiver (${recv}) its body may keep, so it cannot take the value ${typeDisplayName(objType)}: declare the receiver 'this arr: Vec<T>' to read, 'this arr: Span<T>' to write elements, or 'this ref arr: Vec<T>' to resize, or pass the array as ${recv}`;
}

export function isReceiverMatch(ext: ExtensionMethod, objType: Type | null): boolean {
	if (ext.isStatic) return false;
	if (objType == null) return false;
	// Instance extensions: type-based matching on first param (sym.typ is authoritative).
	const fnType = getExtFnType(ext);
	if (fnType.kind != TypeKind.Function) return false;
	if (fnType.typeChildren.length == 0) return false;
	const receiverType = fnType.typeChildren[0];
	// Erased object (unknown) binds only the unknown catch-all, never a concrete
	// overload, as in the reference: an unresolved receiver isn't matchable by a concrete param.
	if (isUnresolvedType(objType) || objType.kind == TypeKind.Unknown) {
		return isUnresolvedType(receiverType) || receiverType.kind == TypeKind.Unknown;
	}
	// `unknown` receiver: the catch-all — binds only what an `unknown` argument may
	if (isUnresolvedType(receiverType)) return true;
	if (receiverType.kind == TypeKind.Unknown) return unknownRefusal(objType) == UnknownRefusal.None;
	// Array methods are Ref-agnostic: T[] (Ref<Array>) and Vec<T> (value Array) share
	// one element-typed method set. Unwrap the Ref<Array> envelope on both sides so
	// matching compares element types; codegen dispatches &value vs ptr on the receiver.
	if (vecMeetsRetainingReceiver(ext, receiverType, objType)) return false;
	let recvT = receiverType;
	if (recvT.kind == TypeKind.Ref && recvT.typeReturn != null && recvT.typeReturn.kind == TypeKind.Array) recvT = recvT.typeReturn;
	let objT = objType;
	if (objT.kind == TypeKind.Ref && objT.typeReturn != null && objT.typeReturn.kind == TypeKind.Array) objT = objT.typeReturn;
	const recvNominal = nominalTypeSym(recvT);
	const objNominal = nominalTypeSym(objT);
	if (recvNominal != null && objNominal != null && !sameDeclaredSym(recvNominal, objNominal)) return false;
	// Generic extensions: try unification on receiver param.
	// e.g. map<T>(this arr: T[]) should match number[] but NOT string.
	if (hasGenericParams(recvT)) {
		const eb = createUnifyBindings();
		unifyType(recvT, objT, eb);
		if (eb.names.length > 0) return recvNominal != null || !derivesThroughSpelledBase(recvT, objT);
		// Unification failed (e.g., Array<T> class vs uint8[] array — different type kinds).
		// Fall through to name-based matching below.
	}
	if (recvT.kind == TypeKind.Span) return isAssignable(objType, recvT);
	const objBody = addressed(objT);
	if (objBody.kind == TypeKind.Struct && isUnnamedShape(objBody) && addressed(withoutReadonlyView(recvT)).kind == TypeKind.Struct) return isAssignable(objType, createReadonlyView(withoutReadonlyView(recvT)));
	// Concrete array extensions: element type compatibility is authoritative.
	// Don't fall through to name-based matching (which matches all "Array" extensions
	// regardless of element type — e.g., pop(number[]) would incorrectly match Bar[]).
	// Reference parity: sigmatch scores exact element match over generic, so concrete
	// overloads with wrong element types are rejected, not accepted via name fallback.
	if (recvT.kind == TypeKind.Array && objT.kind == TypeKind.Array) {
		const recvElem = recvT.typeReturn;
		const objElem = objT.typeReturn;
		if (recvElem == null || objElem == null) return false;
		if (isUnresolvedType(recvElem) || isUnresolvedType(objElem)
			|| recvElem.kind == TypeKind.Unknown || objElem.kind == TypeKind.Unknown) return false;
		if (isReinterpretUnsafe(objT, recvT)) return false;
		return isAssignable(objElem, recvElem);
	}
	if (recvNominal != null && objNominal != null) return sameInstanceArgs(recvT, objT);
	if (recvNominal != null || objNominal != null) return false;
	const recvObj = addressed(recvT);
	if (recvObj.kind == TypeKind.Union && recvObj.typeName != "") return sameType(recvObj, addressed(objT));
	return typeRelation(addressed(withoutReadonlyView(recvT)), addressed(withoutReadonlyView(objT))) != TypeRelation.None;
}

// A formal spelled as a built-in generic base (it has no symbol, so the nominal check cannot refuse it) fits a
// receiver that merely extends it at the level of that base, so a nearer extension on a derived type wins.
function derivesThroughSpelledBase(recvT: Type, objT: Type): boolean {
	const recv = addressed(recvT);
	return recv.kind == TypeKind.GenericInstance && !sameGenericBaseKey(recv, addressed(objT)) && declaredBasesOf(objT).length > 0;
}

function instanceArgs(t: Type): readonly Unowned<Type>[] | null {
	const s = addressed(t);
	return s.kind == TypeKind.GenericInstance ? s.typeChildren : null;
}

function addressed(t: Type): Type {
	let s = t;
	if ((s.kind == TypeKind.Var || s.kind == TypeKind.Ptr) && s.typeReturn != null) s = s.typeReturn;
	return s.kind == TypeKind.Ref && s.typeReturn != null ? s.typeReturn : s;
}

function sameInstanceArgs(recv: Type, obj: Type): boolean {
	const recvArgs = instanceArgs(recv);
	const objArgs = instanceArgs(obj);
	if (recvArgs == null || objArgs == null) return true;
	if (recvArgs.length != objArgs.length) return false;
	for (let i = 0; i < recvArgs.length; i += 1) {
		if (!sameType(recvArgs[i], objArgs[i])) return false;
	}
	return true;
}

export function nominalTypeSym(t: Type): Symbol | null {
	let s = addressed(peelThrough(t, PEEL_ALIAS) ?? t);
	if (s.kind == TypeKind.GenericInstance && s.typeExtra != null) {
		s = s.typeExtra;
		if (s.kind == TypeKind.Ref && s.typeReturn != null) s = s.typeReturn;
	}
	if (s.sym == null || (s.kind != TypeKind.Struct && s.kind != TypeKind.Enum)) return null;
	const kind = s.sym.symbolKind;
	return kind == SymbolKind.Class || kind == SymbolKind.Actor || kind == SymbolKind.Interface || kind == SymbolKind.Struct || kind == SymbolKind.Enum ? s.sym : null;
}

export function refusesTypeAsValue(ctx: CheckerContext, node: Node, sym: Symbol, name: string): boolean {
	const k = sym.symbolKind;
	if (!isTypeSymbol(sym) || node == ctx.typeExprSlot || ctx.jsxMacroArgDepth > 0) return false;
	const msg = k == SymbolKind.Class || k == SymbolKind.Actor
		? `'${name}' names a ${k == SymbolKind.Actor ? "actor" : "class"}, which is not a value here — construct one with 'new ${name}(…)' or reach a static member ('${name}.x')`
		: `'${name}' only refers to a type, but is being used as a value here`;
	addError(ctx, msg, node.location.line, node.location.column);
	return true;
}

function extReceiverFormal(ext: ExtensionMethod): Type | null {
	if (ext.isStatic) return null;
	const fnType = getExtFnType(ext);
	if (fnType.kind != TypeKind.Function || fnType.typeChildren.length == 0) return null;
	return addressed(withoutReadonlyView(fnType.typeChildren[0]));
}

export function declaredTypeSym(t: Type): Symbol | null {
	const nominal = nominalTypeSym(t);
	if (nominal != null) return nominal;
	const s = addressed(t);
	const declared = s.kind == TypeKind.GenericInstance && s.typeExtra != null ? s.typeExtra : s;
	if ((declared.kind == TypeKind.Union || declared.kind == TypeKind.Distinct) && declared.sym != null && declared.sym.symbolKind == SymbolKind.TypeAlias) return declared.sym;
	return null;
}

export function hookReceiverFormal(recv: Type): Type {
	return addressed(withoutReadonlyView(recv));
}

export function hookReceiverSym(recv: Type): Symbol | null {
	const formal = hookReceiverFormal(recv);
	if (formal.kind != TypeKind.GenericInstance && hasGenericParams(formal)) return null;
	return declaredTypeSym(formal);
}

// The declaration that owns the extension's receiver: its first parameter's type, never a spelling.
export function extReceiverSym(ext: ExtensionMethod): Symbol | null {
	const formal = extReceiverFormal(ext);
	return formal == null ? null : declaredTypeSym(formal);
}

// True when the extension is declared for exactly `t` (not for a base of it, not by assignability).
export function extDeclaresReceiver(ext: ExtensionMethod, t: Type): boolean {
	const formal = extReceiverFormal(ext);
	if (formal == null) return false;
	const obj = addressed(withoutReadonlyView(t));
	if (formal.kind == TypeKind.GenericParam || formal.kind == TypeKind.Unknown || isUnresolvedType(formal)) return false;
	const formalSym = nominalTypeSym(formal);
	if (formalSym != null) return formalSym == nominalTypeSym(obj);
	if (sameType(formal, obj)) return true;
	if (!hasGenericParams(formal)) return false;
	const eb = createUnifyBindings();
	unifyType(formal, obj, eb);
	return eb.names.length > 0;
}

export function extReceiverDisplay(ext: ExtensionMethod): string {
	const formal = extReceiverFormal(ext);
	return formal == null ? "" : typeNameOf(formal);
}

export function filterExtsByReceiverType(exts: ExtensionMethod[], objType: Type | null): ExtensionMethod[] {
	const results: ExtensionMethod[] = [];
	let level: (Type | null)[] = [objType];
	for (let depth = 0; level.length > 0 && depth < 64; depth += 1) {
		for (const cur of level) {
			for (const ext of exts) {
				if (results.indexOf(ext) < 0 && isReceiverMatch(ext, cur) && !receivesAsView(ext, cur)) results.push(ext);
			}
		}
		if (results.length > 0) return results;
		level = parentLevel(level);
	}
	for (const ext of exts) {
		if (isReceiverMatch(ext, objType)) results.push(ext);
	}
	return results;
}

function receivesAsView(ext: ExtensionMethod, obj: Type | null): boolean {
	const formal = extReceiverFormal(ext);
	return formal != null && formal.kind == TypeKind.Span && obj != null && addressed(withoutReadonlyView(obj)).kind != TypeKind.Span;
}

export function hasAccessor(ctx: CheckerContext, objType: Type, routineName: string): boolean {
	const owner = nominalTypeSym(objType);
	const declared = owner != null ? dispatchMethodOf(ctx.dispatchRegistry, owner, routineName) : null;
	if (declared != null && declared.sym.declNode != null && declared.sym.declNode.flags.has(NodeFlag.Accessor)) return true;
	if (ctx.extensionRegistry == null) return false;
	const exts: ExtensionMethod[] = [];
	for (const e of findAllExtensionsByName(ctx.extensionRegistry, routineName)) {
		if (e.sym != null && e.sym.declNode != null && e.sym.declNode.flags.has(NodeFlag.Accessor)) exts.push(e);
	}
	return exts.length > 0 && findFirstMatchingExt(exts, objType) != null;
}

// The property names a class and its bases declare as get/set accessors, the members its field list does not carry.
export function accessorNamesOf(registry: DispatchRegistry, classSym: Symbol): string[] {
	const names: string[] = [];
	let cur: Type | null = classSym.symbolType;
	for (let d = 0; cur != null && d < 64; d += 1) {
		const own = classOwnSym(cur);
		const entries = own != null ? registry.byClass.get(own) : null;
		if (entries != null) {
			for (const e of entries) {
				const decl = e.sym.declNode;
				if (decl == null || !decl.flags.has(NodeFlag.Accessor)) continue;
				const name = e.methodName.substring(4);
				if (names.indexOf(name) < 0) names.push(name);
			}
		}
		cur = classBaseOwner(cur);
	}
	return names;
}

export function hasConcreteReceiver(ext: ExtensionMethod): boolean {
	if (ext.isStatic) return true;
	const fnType = getExtFnType(ext);
	if (fnType.kind != TypeKind.Function || fnType.typeChildren.length == 0) return false;
	const receiver = fnType.typeChildren[0];
	return !isUnresolvedType(receiver) && receiver.kind != TypeKind.Unknown && receiver.kind != TypeKind.GenericParam;
}

export function declaredKeyHash(registry: ExtensionRegistry, keyType: Type): Symbol | null {
	for (const ext of findAllExtensionsByName(registry, "hash")) {
		if (ext.sym != null && hasConcreteReceiver(ext) && isReceiverMatch(ext, keyType)) return ext.sym;
	}
	return null;
}

export function findFirstMatchingExt(exts: ExtensionMethod[], objType: Type): ExtensionMethod {
	let level: (Type | null)[] = [objType];
	for (let depth = 0; level.length > 0 && depth < 64; depth += 1) {
		let catchAll: ExtensionMethod | null = null;
		for (const cur of level) {
			for (const ext of exts) {
				if (!isReceiverMatch(ext, cur)) continue;
				if (hasConcreteReceiver(ext)) return ext;
				if (catchAll == null) catchAll = ext;
			}
		}
		if (catchAll != null) return catchAll;
		level = parentLevel(level);
	}
	return null as unknown as ExtensionMethod;
}

export function findDeclaredExt(exts: ExtensionMethod[], objType: Type): ExtensionMethod {
	let level: (Type | null)[] = [objType];
	for (let depth = 0; level.length > 0 && depth < 64; depth += 1) {
		for (const cur of level) {
			for (const ext of exts) {
				if (cur != null && extDeclaresReceiver(ext, cur) && isReceiverMatch(ext, cur)) return ext;
			}
		}
		level = parentLevel(level);
	}
	return null as unknown as ExtensionMethod;
}

function parentLevel(level: (Type | null)[]): (Type | null)[] {
	const parents: (Type | null)[] = [];
	for (const t of level) {
		if (t == null) continue;
		const parent = classBaseStruct(t);
		if (parent != null) {
			parents.push(parent);
			continue;
		}
		const widened = distinctWidenBody(t);
		if (widened != null && isArrayShaped(widened)) {
			parents.push(widened);
			continue;
		}
		for (const base of declaredBasesOf(t)) parents.push(base);
	}
	return parents;
}

function classBaseStruct(t: Type): Type | null {
	return baseStructOf(classParentOf(t));
}

// The base as the class declares it, its type arguments unbound: enough for a walk that only
// names each class, and it creates no type, so emission may walk it.
function classBaseOwner(t: Type): Type | null {
	return baseStructOf(classDeclaredParentOf(t));
}

function baseStructOf(parent: Type | null): Type | null {
	if (parent == null) return null;
	let inner = parent;
	if (inner.kind == TypeKind.Ref && inner.typeReturn != null) inner = inner.typeReturn;
	if (inner.kind == TypeKind.Struct) return inner;
	if (inner.kind == TypeKind.GenericInstance) return parent;
	if (inner.sym != null && inner.sym.symbolType != null) {
		let bs = inner.sym.symbolType;
		if (bs.kind == TypeKind.Ref && bs.typeReturn != null) bs = bs.typeReturn;
		if (bs.kind == TypeKind.Struct) return bs;
	}
	return null;
}

// ===== Method Dispatch Registry (NIM-REF CG-17) =====
// collect runs for all modules before any transform/codegen. Codegen consults
// it at identifier-callee emission to route overridden methods through a
// msDisp_* if-chain dispatcher. A name declared twice on one class (overload)
// disables dispatch for that method name — conservative direct call.

export function installDispatchReadSink(registry: DispatchRegistry, sink: DispatchReadSink | null): DispatchReadSink | null {
	const outer = registry.readSink;
	registry.readSink = sink;
	return outer;
}

export function installDispatchObserver(registry: DispatchRegistry, observer: DispatchReadSink | null): DispatchReadSink | null {
	const outer = registry.observer;
	registry.observer = observer;
	return outer;
}

function recordDispatchRead(registry: DispatchRegistry, classSym: Symbol, methodName: string): void {
	if (registry.readSink != null) registry.readSink(classSym, methodName);
	if (registry.observer != null) registry.observer(classSym, methodName);
}

function changeDispatchRegistry(registry: DispatchRegistry): void {
	if (registry.readSink != null) {
		throw new Error("internal: dispatch changed during a cached query");
	}
	registry.version += 1;
}

export function dispatchRegistryVersion(registry: DispatchRegistry): int32 {
	return registry.version;
}

export function dispatchRegistryEntries(registry: DispatchRegistry): DispMethodEntry[] {
	if (registry.readSink != null || registry.observer != null) {
		throw new Error("internal: untracked dispatch snapshot during a cached query");
	}
	return loadedEntries(registry);
}

export function scopeDispatchToProgram(registry: DispatchRegistry, modules: string[]): void {
	const loaded = new HashSet<string>();
	for (const path of modules) {
		loaded.add(path);
		registry.boundModules.add(path);
	}
	const unloaded = new HashSet<string>();
	let moved = false;
	for (const path of registry.boundModules) {
		if (loaded.has(path)) continue;
		unloaded.add(path);
		if (!registry.unloadedModules.has(path)) moved = true;
	}
	if (!moved && unloaded.size == registry.unloadedModules.size) return;
	changeDispatchRegistry(registry);
	registry.unloadedModules = unloaded;
}

function loadedEntry(registry: DispatchRegistry, e: DispMethodEntry): boolean {
	return registry.unloadedModules.size == 0 || !registry.unloadedModules.has(e.classSym.modulePath);
}

function loadedEntries(registry: DispatchRegistry): DispMethodEntry[] {
	if (registry.unloadedModules.size == 0) return registry.entries;
	return registry.entries.filter((e: DispMethodEntry): boolean => loadedEntry(registry, e));
}

export function startDispatchCapture(registry: DispatchRegistry): DispatchRecords | null {
	const outer = registry.capture;
	registry.capture = { classSyms: [], methodNames: [], methodSyms: [] };
	return outer;
}

export function endDispatchCapture(registry: DispatchRegistry, outer: DispatchRecords | null): DispatchRecords {
	const captured = registry.capture;
	registry.capture = outer;
	return captured!;
}

export function replayDispatchRecords(registry: DispatchRegistry, records: DispatchRecords): void {
	if (registry.seeded.has(records)) return;
	for (let i = 0; i < records.methodSyms.length; i += 1) {
		dispatchRecordMethod(registry, records.classSyms[i], records.methodNames[i], records.methodSyms[i]);
	}
	registry.seeded.add(records);
}

export function dispatchRecordMethod(registry: DispatchRegistry, classSym: Symbol, methodName: string, sym: Symbol): void {
	changeDispatchRegistry(registry);
	if (registry.capture != null) {
		registry.capture.classSyms.push(classSym);
		registry.capture.methodNames.push(methodName);
		registry.capture.methodSyms.push(sym);
	}
	const ofClass = registry.byClass.get(classSym);
	if (ofClass != null) {
		for (const prev of ofClass) {
			if (prev.methodName != methodName) continue;
			const samePlace = prev.sym.modulePath == sym.modulePath
				&& prev.sym.location.line == sym.location.line
				&& prev.sym.location.column == sym.location.column;
			prev.version = registry.version;
			if (samePlace) {
				prev.sym = sym;
				registry.bySym.set(sym, prev);
			} else {
				prev.overloaded = true;
			}
			return;
		}
	}
	const e: DispMethodEntry = { classSym: classSym, methodName: methodName, sym: sym, overloaded: false, version: registry.version };
	registry.entries.push(e);
	if (ofClass != null) ofClass.push(e);
	else registry.byClass.set(classSym, [e]);
	registry.bySym.set(sym, e);
}

// Drops every entry of the classes a module declares and returns where the first sat in the registry's order, -1 when
// it had none, so the module's re-collection can be put back there by placeDispatchOfModule.
export function forgetDispatchOfModule(registry: DispatchRegistry, modulePath: string): int32 {
	changeDispatchRegistry(registry);
	let first = -1;
	const kept: DispMethodEntry[] = [];
	const gone = new HashSet<DispMethodEntry>();
	for (const e of registry.entries) {
		if (e.classSym.modulePath != modulePath) {
			kept.push(e);
			continue;
		}
		if (first < 0) first = kept.length;
		gone.add(e);
		registry.byClass.delete(e.classSym);
	}
	registry.entries = kept;
	const stale: Symbol[] = [];
	registry.bySym.forEach((e: DispMethodEntry, sym: Symbol): void => {
		if (gone.has(e)) stale.push(sym);
	});
	for (const sym of stale) registry.bySym.delete(sym);
	return first;
}

// Moves the entries a module recorded since forgetDispatchOfModule to `at`, keeping their order, the place a first
// collection of the modules in load order gives them.
export function placeDispatchOfModule(registry: DispatchRegistry, modulePath: string, at: int32): void {
	if (at < 0) return;
	changeDispatchRegistry(registry);
	const mine: DispMethodEntry[] = [];
	const rest: DispMethodEntry[] = [];
	for (const e of registry.entries) {
		if (e.classSym.modulePath == modulePath) mine.push(e);
		else rest.push(e);
	}
	const placed: DispMethodEntry[] = [];
	for (let i = 0; i < rest.length; i += 1) {
		if (i == at) for (const e of mine) placed.push(e);
		placed.push(rest[i]);
	}
	if (at >= rest.length) for (const e of mine) placed.push(e);
	registry.entries = placed;
}

export function dispatchEntryCount(registry: DispatchRegistry): int32 {
	return loadedEntries(registry).length;
}

export function resetDispatchRegistry(registry: DispatchRegistry): void {
	changeDispatchRegistry(registry);
	registry.entries = [];
	registry.byClass = new HashMap<Symbol, DispMethodEntry[]>();
	registry.bySym = new HashMap<Symbol, DispMethodEntry>();
	registry.seeded = new HashSet<DispatchRecords>();
}

export function dispatchEntryFor(registry: DispatchRegistry, sym: Readonly<Symbol>): DispMethodEntry | null {
	const entry = registry.bySym.get(sym) ?? null;
	if (entry != null) recordDispatchRead(registry, entry.classSym, entry.methodName);
	return entry;
}

export function dispatchDeclaredEntry(registry: DispatchRegistry, classSym: Symbol, methodName: string): DispMethodEntry | null {
	recordDispatchRead(registry, classSym, methodName);
	const entries = registry.byClass.get(classSym);
	if (entries == null) return null;
	for (const entry of entries) {
		if (entry.methodName == methodName) return entry;
	}
	return null;
}

export function dispatchMethodOf(registry: DispatchRegistry, classSym: Symbol, methodName: string): DispMethodEntry | null {
	let cur: Type | null = classSym.symbolType;
	let d = 0;
	while (cur != null && d < 64) {
		const own = classOwnSym(cur);
		const entry = own != null ? dispatchDeclaredEntry(registry, own, methodName) : null;
		if (entry != null) return entry;
		cur = classBaseOwner(cur);
		d += 1;
	}
	return null;
}

function classOwnSym(t: Type): Symbol | null {
	let s = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	if (s.kind == TypeKind.GenericInstance && s.typeExtra != null) s = s.typeExtra.kind == TypeKind.Ref && s.typeExtra.typeReturn != null ? s.typeExtra.typeReturn : s.typeExtra;
	return s.sym;
}

function dispDepthBelow(classSym: Symbol, root: Symbol): int32 {
	let cur: Type | null = classSym.symbolType;
	let d = 0;
	while (cur != null && d < 64) {
		if (classOwnSym(cur) == root) return d;
		cur = classBaseOwner(cur);
		d += 1;
	}
	return -1;
}

export function dispatchOverriddenEntry(registry: DispatchRegistry, classSym: Symbol, methodName: string): DispMethodEntry | null {
	recordDispatchRead(registry, classSym, methodName);
	let cur = classSym.symbolType != null ? classBaseOwner(classSym.symbolType) : null;
	let d = 0;
	while (cur != null && d < 64) {
		const baseSym = classOwnSym(cur);
		const ofBase = baseSym != null ? registry.byClass.get(baseSym) : null;
		if (ofBase != null) {
			for (const e of ofBase) {
				if (e.methodName == methodName) return e;
			}
		}
		cur = classBaseOwner(cur);
		d += 1;
	}
	return null;
}

export function dispatchOverridesFor(registry: DispatchRegistry, classSym: Symbol, methodName: string): DispMethodEntry[] {
	recordDispatchRead(registry, classSym, methodName);
	const overrides = overridesAmong(loadedEntries(registry), classSym, methodName);
	if (lowerReadsOn()) recordLowerRead("", "overrides", `${lowerSymKey(classSym)}.${methodName}`, overrides.map((o: DispMethodEntry): string => lowerSymKey(o.sym)).sort().join(","));
	return overrides;
}

// Every dispatched method with the overrides its dispatcher tries, deepest first, read once before emission.
export function dispatchOverrideTable(registry: DispatchRegistry): HashMap<Symbol, Symbol[]> {
	const entries = loadedEntries(registry);
	for (const e of entries) recordDispatchRead(registry, e.classSym, e.methodName);
	const byName = new HashMap<string, DispMethodEntry[]>();
	for (const e of entries) {
		const named = byName.get(e.methodName);
		if (named != null) named.push(e);
		else byName.set(e.methodName, [e]);
	}
	const table = new HashMap<Symbol, Symbol[]>();
	registry.bySym.forEach((e: DispMethodEntry, sym: Symbol): void => {
		if (e.overloaded || !loadedEntry(registry, e)) return;
		const overrides = overridesAmong(byName.get(e.methodName)!, e.classSym, e.methodName);
		if (overrides.length == 0) return;
		const syms: Symbol[] = [];
		for (const o of overrides) syms.push(o.sym);
		table.set(sym, syms);
	});
	return table;
}

function overridesAmong(entries: DispMethodEntry[], classSym: Symbol, methodName: string): DispMethodEntry[] {
	const ents: DispMethodEntry[] = [];
	const depths: int32[] = [];
	for (const e of entries) {
		if (e.methodName != methodName) continue;
		const dd = dispDepthBelow(e.classSym, classSym);
		if (dd < 0) continue;
		if (e.overloaded) return [];
		if (dd == 0) continue;
		ents.push(e);
		depths.push(dd);
	}
	let i = 1;
	while (i < ents.length) {
		let j = i;
		while (j > 0 && depths[j - 1] < depths[j]) {
			const td = depths[j - 1]; depths[j - 1] = depths[j]; depths[j] = td;
			const ts = ents[j - 1]; ents[j - 1] = ents[j]; ents[j] = ts;
			j -= 1;
		}
		i += 1;
	}
	return ents;
}

// The method a family declares, then the overrides its dispatcher tries; reading them records no dispatch read.
export function dispatchFamilyMembers(registry: DispatchRegistry, classSym: Symbol, methodName: string): Symbol[] {
	const members: Symbol[] = [];
	for (const e of registry.byClass.get(classSym) ?? []) {
		if (e.methodName == methodName && loadedEntry(registry, e)) members.push(e.sym);
	}
	for (const e of overridesAmong(loadedEntries(registry), classSym, methodName)) members.push(e.sym);
	return members;
}

// ===== Extension Flag Helpers =====

interface RoutineFlagText {
	kind: string;
	extSegment: string;
	extReceiverText: string;
	extReceiverType: string;
	sextSegment: string;
}

const decodedRoutineFlagTexts: HashMap<string, RoutineFlagText> = new HashMap<string, RoutineFlagText>();
const decodedRoutineFlagTextLog: string[] = [];

export function routineFlagTextMark(): int32 {
	return decodedRoutineFlagTextLog.length as int32;
}

export function routineFlagTextKeysFrom(mark: int32): string[] {
	return decodedRoutineFlagTextLog.slice(mark);
}

export function decodedRoutineFlagTextKeys(): string[] {
	const keys: string[] = [];
	for (const key of decodedRoutineFlagTexts.keys()) keys.push(key);
	return keys;
}

export function prewarmRoutineFlagTexts(keys: string[]): void {
	for (const key of keys) routineFlagText(key);
}

function routineFlagText(flags: string): RoutineFlagText {
	if (flags == "") return { kind: "", extSegment: "", extReceiverText: "", extReceiverType: "", sextSegment: "" };
	const known = decodedRoutineFlagTexts.get(flags);
	if (known != null) return known;
	refuseRoutineFlagDecodeWhileSealed(flags);
	const parts = splitTopLevel(flags, "|");
	const ext = firstSegmentWith(parts, "ext:");
	const extReceiverText = extReceiverTextOf(ext);
	const decoded: RoutineFlagText = {
		kind: routineKindOf(parts),
		extSegment: ext,
		extReceiverText: extReceiverText,
		extReceiverType: extReceiverText == "" ? "" : receiverBaseName(extReceiverText),
		sextSegment: firstSegmentWith(parts, "sext:"),
	};
	decodedRoutineFlagTexts.set(flags, decoded);
	decodedRoutineFlagTextLog.push(flags);
	return decoded;
}

function firstSegmentWith(parts: string[], prefix: string): string {
	for (const p of parts) {
		if (p.startsWith(prefix)) return p;
	}
	return "";
}

function routineKindOf(parts: string[]): string {
	if (firstSegmentWith(parts, "async_generator") == "async_generator") return "async_generator";
	if (firstSegmentWith(parts, "generator") == "generator") return "generator";
	if (firstSegmentWith(parts, "async") == "async") return "async";
	return "";
}

function extReceiverTextOf(seg: string): string {
	if (seg == "") return "";
	const rest = seg.slice(4, seg.length);
	const colonPos = findChar(rest, ":");
	if (colonPos <= 0) return "";
	return rest.slice(colonPos + 1, rest.length).trim();
}

export function isExtensionFlag(flags: string): boolean {
	return routineFlagText(flags).extSegment != "";
}

function declaredName(sym: Symbol): string {
	return sym.name;
}

// Tier 0 = local decl, 1 = import, 2 = build.ms globalImports inject (LANG.md
// "Converter Declarations" rules 3-4). A LOWER tier shadows a higher one; two
// converters for one target type at the SAME tier is an error — the compiler
// never chooses between equals.
export interface MacroConverter {
	sym: Symbol;
	tier: int32;
}

export function reportDuplicateConverter(ctx: CheckerContext, sym: Symbol, line: int32, column: int32): void {
	const target = ctx.converterTargetTypes.get(sym);
	if (target == null) return;
	let tier: int32 = -1;
	for (let i = 0; i < ctx.macroConverters.length; i += 1) {
		if (ctx.macroConverters[i].sym == sym) tier = ctx.macroConverters[i].tier;
	}
	if (tier < 0) return;
	for (let i = 0; i < ctx.macroConverters.length; i += 1) {
		const other = ctx.macroConverters[i].sym;
		if (other == sym || ctx.macroConverters[i].tier != tier) continue;
		const otherTarget = ctx.converterTargetTypes.get(other);
		if (otherTarget == null || !sameType(otherTarget, target)) continue;
		const pair = "duplicate converter for target '" + typeDisplayName(target) + "': '" + other.name + "' and '" + sym.name + "'";
		if (tier == 0) {
			addError(ctx, pair + " declared in the same module", line, column);
		} else if (tier == 1) {
			addError(ctx, pair + " are both in scope — the compiler never chooses; import only one or call one explicitly", line, column);
		} else {
			addError(ctx, pair + " are both injected via build.ms globalImports", line, column);
		}
		return;
	}
}

export function macroConverterFor(ctx: CheckerContext, target: Type): Symbol | null {
	let best: Symbol | null = null;
	let bestTier: int32 = 0;
	for (let i = 0; i < ctx.macroConverters.length; i += 1) {
		const entry = ctx.macroConverters[i];
		const t = ctx.converterTargetTypes.get(entry.sym);
		if (t == null || !sameType(t, target)) continue;
		if (best == null || entry.tier < bestTier) {
			best = entry.sym;
			bestTier = entry.tier;
		}
	}
	return best;
}

export function addRuntimeConverter(ctx: CheckerContext, sym: Symbol): void {
	for (const known of ctx.runtimeConverters) {
		if (known == sym) return;
		if (known.modulePath == sym.modulePath && declaredName(known) == declaredName(sym) && known.disamb == sym.disamb) return;
	}
	ctx.runtimeConverters.push(sym);
}

// True iff `flags` carries the `gen:T,U,...` segment. Single source of
// truth for "is this a generic decl?" — used by checker (mono dispatch),
// codegen (skip generic body emission), and extension resolution.
export function isGenericFn(flags: string): boolean {
	return decodeRoutineFlags(flags).has(RoutineFlag.Generic);
}

export function isGeneratorFlags(flags: string): boolean {
	return routineFlagSet(flags).has(RoutineFlag.Generator);
}

export function routineFlags(decl: Node | null): string {
	let d = decl;
	while (d != null && d.kind == NodeKind.DecoratedDecl) {
		d = (d.data as DecoratedDeclData).decoratedNode;
	}
	if (d == null) return "";
	return match (d.kind) {
		NodeKind.FunctionDecl => (d.data as FunctionDeclData).fnFlags,
		NodeKind.MethodDecl => (d.data as MethodDeclData).methodFlags,
		NodeKind.ArrowFunction => (d.data as ArrowFunctionData).arrowFlags,
		NodeKind.FunctionExpr => (d.data as FunctionExprData).funcExprFlags,
		_ => "",
	};
}

export function routineSuspends(fn: Symbol | null): boolean {
	if (fn == null) return false;
	return hasFlag(fn, SymbolFlag.Async) || isGeneratorFlags(routineFlags(fn.declNode));
}

export function routineKindFlag(flags: string): string {
	return routineFlagText(flags).kind;
}

export function isStaticExtensionFlag(flags: string): boolean {
	return routineFlagText(flags).sextSegment != "";
}

export function isExtensionRoutine(flags: string): boolean {
	const text = routineFlagText(flags);
	return text.extSegment != "" || text.sextSegment != "";
}

export function isStaticExtensionSym(sym: Symbol): boolean {
	const decl = sym.declNode;
	return decl != null && decl.kind == NodeKind.FunctionDecl && isStaticExtensionFlag((decl.data as FunctionDeclData).fnFlags);
}

export function isNativePattern(native: string): boolean {
	return findChar(native, "#") >= 0 || findChar(native, "@") >= 0 || findChar(native, "(") >= 0;
}

export const LIFECYCLE_HOOK_NAMES: readonly string[] = ["onDestroy", "onCopy", "onMove", "onMoved", "onClone", "onTrace"];

export function isLifecycleHookName(name: string): boolean {
	return LIFECYCLE_HOOK_NAMES.includes(name);
}

export function lifecycleHookOp(name: string): AttachedOp {
	return match (name) {
		"onDestroy" => AttachedOp.AttachedDestructor,
		"onCopy" => AttachedOp.AttachedAsgn,
		"onMove" => AttachedOp.AttachedSink,
		"onMoved" => AttachedOp.AttachedWasMoved,
		"onClone" => AttachedOp.AttachedDup,
		"onTrace" => AttachedOp.AttachedTrace,
		_ => { throw new Error(`internal: '${name}' is not a lifecycle hook, so it binds no type-bound operation`); },
	};
}

export function getExtReceiverText(flags: string): string {
	return routineFlagText(flags).extReceiverText;
}

export function getExtReceiverType(flags: string): string {
	return routineFlagText(flags).extReceiverType;
}

export function receiverBaseName(typeText: string): string {
	let fullType = typeText.trim();
	if (fullType.length > 10 && fullType.slice(0, 9) == "Readonly<" && fullType.slice(fullType.length - 1, fullType.length) == ">") {
		fullType = fullType.slice(9, fullType.length - 1).trim();
	}
	// Strip generic params: "HashMap<K, V>" or "Map < K , V >" → "Map" for receiver matching
	const ltPos = findChar(fullType, "<");
	if (ltPos > 0) return fullType.slice(0, ltPos).trim();
	return fullType.trim();
}

export function getStaticExtTypeName(flags: string): string {
	const seg = routineFlagText(flags).sextSegment;
	return seg == "" ? "" : seg.slice(5, seg.length);
}

// Unified: returns receiver type name for either instance or static extensions, "" if not an extension.
export function getExtTypeName(flags: string): string {
	const instType = getExtReceiverType(flags);
	if (instType != "") return instType;
	return getStaticExtTypeName(flags);
}

// ===== Generic Flag Helpers =====
// Parse "gen:T,U" from pipe-delimited fnFlags strings (shared by resolvePass + monomorphize)

export function extractGenericNames(flags: string): string[] {
	const result: string[] = [];
	for (const decl of extractGenericParamDecls(flags)) {
		const colonPos = findChar(decl, ":");
		result.push(colonPos > 0 ? decl.slice(0, colonPos).trim() : decl);
	}
	return result;
}

export function extractGenericParamDecls(flags: string): string[] {
	const result: string[] = [];
	if (flags == "") return result;
	const parts = splitTopLevel(flags, "|");
	for (let pi = 0; pi < parts.length; pi += 1) {
		const trimPart = parts[pi].trim();
		if (trimPart.length > 4) {
			const prefix = trimPart.slice(0, 4);
			if (prefix == "gen:") {
				const nameStr = trimPart.slice(4, trimPart.length);
				const names = splitTopLevel(nameStr, ",");
				for (let ni = 0; ni < names.length; ni += 1) {
					const trimName = names[ni].trim();
					if (trimName != "") result.push(trimName);
				}
			}
		}
	}
	return result;
}

export function stripGenFlag(flags: string): string {
	if (flags == "") return "";
	const parts = splitTopLevel(flags, "|");
	const kept: string[] = [];
	for (let i = 0; i < parts.length; i += 1) {
		const trimPart = parts[i].trim();
		if (trimPart.length > 4) {
			const prefix = trimPart.slice(0, 4);
			if (prefix != "gen:") kept.push(trimPart);
		} else {
			if (trimPart != "") kept.push(trimPart);
		}
	}
	if (kept.length == 0) return "";
	let result = kept[0];
	for (let j = 1; j < kept.length; j += 1) {
		result = result + "|" + kept[j];
	}
	return result;
}

// ===== Cancel Context =====
// Single source of truth for cancellation context type.
// transam/cancel.ms imports this (transam→checker dependency already established).

export class CancelCtx {
	version: int32;
	cancelled: boolean;
	inputPending: (() => boolean) | null;
	stoppedForInput: boolean;
}

export function stopForInput(cancel: CancelCtx): boolean {
	if (cancel == null) return false;
	const pending = cancel.inputPending;
	if (pending == null || !pending()) return false;
	cancel.cancelled = true;
	cancel.stoppedForInput = true;
	return true;
}

export function isCancelled(cancel: CancelCtx, startVersion: int32): boolean {
	if (cancel == null) return false;
	return cancel.version != startVersion || cancel.cancelled;
}

// ===== Checker Context =====

// ===== Sym Records (check-time symbol recording for LSP) =====
// During type-checking, every use/def site records its position + resolved symbol.
// LSP queries binary-search this sorted array instead of walking the AST post-hoc.
// Reference-aligned: equivalent to SymInfoPair / suggestSym() / markUsed().

export interface SgSymRecord {
	line: int32;           // 1-based (parser convention)
	col: int32;            // 1-based (parser convention)
	colEnd: int32;         // col + token length
	sym: Symbol | null;    // resolved symbol; null for synthetic records
	symType: Type | null;  // type at this use site; null when not yet resolved
	kind: SymbolKind;      // may override sym.symbolKind (e.g. Method for class functions)
	name: string;          // display name (may differ from sym.name for mangled methods)
	containerName: string; // owning type name ("console" for console.log)
	isDecl: boolean;       // true = definition, false = usage
}

export function sgRecordSym(
	ctx: CheckerContext, line: int32, col: int32, colEnd: int32,
	sym: Symbol | null, symType: Type | null, kind: SymbolKind,
	name: string, containerName: string, isDecl: boolean
): void {
	if (ctx.symRecords == null || ctx.symRecordsOff) return;
	const rec: SgSymRecord = { line, col, colEnd, sym, symType, kind, name, containerName, isDecl };
	ctx.symRecords.push(rec);
}

// Stable bottom-up merge sort by (line, col) — called once after check completes.
export function sgSortRecords(records: SgSymRecord[]): void {
	const n = records.length;
	let sorted = true;
	for (let k = 1; k < n; k += 1) {
		const a = records[k - 1];
		const b = records[k];
		if (b.line < a.line || (b.line == a.line && b.col < a.col)) { sorted = false; break; }
	}
	if (!sorted) mergeSortRecords(records);
	dropRepeatedRecords(records);
}

function mergeSortRecords(records: SgSymRecord[]): void {
	const n = records.length;
	const tmp: SgSymRecord[] = [];
	for (let k = 0; k < n; k += 1) tmp.push(records[k]);
	let from = records;
	let into = tmp;
	let width = 1;
	while (width < n) {
		let lo = 0;
		while (lo < n) {
			const mid = lo + width < n ? lo + width : n;
			const hi = lo + 2 * width < n ? lo + 2 * width : n;
			let l = lo;
			let r = mid;
			let o = lo;
			while (l < mid && r < hi) {
				const a = from[l];
				const b = from[r];
				if (b.line < a.line || (b.line == a.line && b.col < a.col)) {
					into[o] = b;
					r += 1;
				} else {
					into[o] = a;
					l += 1;
				}
				o += 1;
			}
			while (l < mid) { into[o] = from[l]; l += 1; o += 1; }
			while (r < hi) { into[o] = from[r]; r += 1; o += 1; }
			lo = hi;
		}
		const spent = from;
		from = into;
		into = spent;
		width = width * 2;
	}
	if (from != records) {
		for (let k = 0; k < n; k += 1) records[k] = from[k];
	}
}

function dropRepeatedRecords(records: SgSymRecord[]): void {
	let kept = 0;
	for (let k = 0; k < records.length; k += 1) {
		const rec = records[k];
		let seen = false;
		for (let j = kept - 1; j >= 0 && records[j].line == rec.line && records[j].col == rec.col; j -= 1) {
			if (sameRecord(records[j], rec)) { seen = true; break; }
		}
		if (seen) continue;
		records[kept] = rec;
		kept += 1;
	}
	records.shrink(kept);
}

function sameRecord(a: SgSymRecord, b: SgSymRecord): boolean {
	return a.colEnd == b.colEnd && a.sym == b.sym && a.isDecl == b.isDecl && a.kind == b.kind && a.name == b.name && a.containerName == b.containerName;
}

export interface CheckedInstantiation {
	sym: Symbol;
	params: Type[];
	concreteTypes: readonly Unowned<Type>[];
}

// LSP DiagnosticSeverity parity
export enum Severity {
	Error,    // 1 in LSP
	Warning,  // 2 in LSP
	Info,     // 3 in LSP
	Hint,     // 4 in LSP
}

// Structured error — standard reference messages always carry line info
export interface CheckerError {
	message: string;
	line: int32;    // 1-based, 0 = unknown
	column: int32;  // 1-based (parser convention), 0 = unknown
	endLine: int32; // 1-based, 0 = same as line (single-line range)
	endColumn: int32; // 1-based, 0 = use column+1 (single char)
	fatal: boolean;  // true = globalError (abort), false = localError (continue)
	severity: Severity;
	tags: number;    // LSP DiagnosticTag bitmask (1 = Unnecessary, 2 = Deprecated)
}

// ===== GC Mode =====
// GC mode — explicitly chosen, drives DRC and allocation behavior.
// None: no RC, use malloc, never free (debug/leak testing).
// Manual: no RC, freestanding — arena allocator, no malloc, no POSIX (see docs/BARE.md).

export enum GcMode {
	Drc,
	None,
	Manual,
}

// A move out of a slot with no default value, which the routine must not read again until it writes the slot back.
export interface LockedMove {
	move: Node;
	routine: Node;
}

export class CheckerContext {
	table: SymbolTable;
	errors: CheckerError[];
	gcMode: GcMode;                // Drc (ARC), Orc (ARC + cycle collector), None (malloc, no free), Manual (freestanding, arena)
	targetOs: string;              // Target OS. Always set; defaults to host platform.
	                               // Values: "linux"|"macos"|"windows"|"freebsd"|"bare"|"solana"|"wasm"|"emcc".
	                               // Cross-compile detected via `targetOs !== platform`.
	targetInfo: TargetInfo;
	defines: DefineTable;          // the compile's define table (-d switches, backend, os, cpu), stamped on the base like targetInfo
	appMode: string;
	stdRoot: string;
	loadedStdRoot: string;
	currentFunction: Symbol | null;   // innermost function (for return type validation)
	currentActor: Symbol | null;
	instantiationSites: string[];
	staticBlockClass: Symbol | null;
	staticBlockPending: Node[];
	readonlyBoundary: Cursor<Scope>;
	capturedSyms: HashSet<Symbol>;
	identifierMoves: Node[];
	refillTarget: Node | null;
	refillValue: Node | null;
	lockedMoves: LockedMove[];
	staticInitBoundary: Cursor<Scope>;
	hookBodyBoundary: Cursor<Scope>;
	pendingSpawnThunk: boolean;
	awaitedCall: Node | null;  // the call an await expression is checking as its operand
	awaitedPayload: Type | null; // the payload type the awaited overload call's signature returns, set by the call for the await to read
	typeTestDepth: int32;
	inLoop: boolean;           // break/continue validation
	inSwitch: boolean;         // break-inside-switch validation (TS: break may target a switch)
	jumpLabels: string[];      // labels of the enclosing loops, innermost last
	jumpOwners: (Symbol | null)[];    // the function each jumpLabels entry was written in
	computedGotoMarks: Node[]; // @computedGoto statements of the loops being checked
	decoratorsPending: boolean;
	inTestBlock: boolean;      // assert validation — only allowed inside test blocks
	moduleGraph: ModuleGraph;
	currentModule: Module;
	topProgram: Node | null;   // the module body being checked: the owner walk of a move in top-level code
	exportRegistry: ExportRegistry;
	dispatchRegistry: DispatchRegistry;
	preludeDispatchRecords: DispatchRecords | null;
	adoptedDecls: HashMap<Node, Symbol>;
	adoptStmt: ((stmt: Node) => void) | null;
	generation: CompileArena | null;  // in a kept db, the generation holding what this context's query made
	held: CompileArena | null;        // in a kept db, once sealed: that generation and every generation the query read
	adoptedParams: HashMap<Node, Symbol[]>;
	boundIdents: HashMap<Node, Symbol>;
	inferredNeeds: HashMap<Node, Node[]>;
	inferredOwners: HashMap<Node, Node>;
	compilerFuncs: HashMap<string, Symbol>;       // @compilerFunc — name the compiler synthesizes a call under → its declared symbol
	extensionRegistry: ExtensionRegistry;
	macroConverters: MacroConverter[];              // in-scope compile-time converters, registration order
	converterTargetTypes: HashMap<Symbol, Type>;
	expansionFriends: HashMap<Node, string[]>;    // converter symbol → target type resolved in the DECLARING module
	runtimeConverters: Symbol[];
	macroExpansionDepth: int32;                  // Phase B+ eager: recursion limit for macros that produce macros
	jsxMacroArgDepth: int32;                     // JSX leak guard: >0 while checking a macro's args (JSX there is consumed, not leaked)
	jsxConsumer: Symbol | null;
	inferredReturn: Type;  // tracks inferred return type during function body checking
	inferredReturnStmts: Node[];  // ReturnStmts pending refit once the joined inferred return is known
	inferredReturnTries: Node[];
	includeDirectives: string; // accumulated @include args, newline-separated
	jsImportRegistry: JsImportEntry[]; // accumulated @import entries for JS backend
	compileDirectives: string; // accumulated @compile args, newline-separated
	compilerFlags: string;     // accumulated @passC/-iquote args, space-separated (compile-time)
	cancelCtx: CancelCtx;       // null in batch mode, set for LSP
	cancelVersion: int32;        // version at check start
	modulePath: string;          // Implementation parity: source path for name mangling
	symRecords: SgSymRecord[];   // check-time symbol recordings for LSP (reference suggest parity)
	symRecordsOff: boolean;      // true while checking a node macro expansion built
	compileTimeBodyDepth: number;
	matchArmExpected: Type | null;
	armTails: Node[];
	initTracker: InitTracker;    // ref parity: TEffects.init — definite assignment tracking
	ctorExits: string[][] | null; // the `this.<field>` names assigned on each exit of the constructor body being checked
	ctorExitsNext: string[][] | null;
	affineTracker: AffineTracker; // PARALOCK Phase 1 — affine-Promise consumption tracking
	strictNullChecks: boolean;   // ref parity: strictNotNil — warn on unguarded class deref
	inTryExpr: boolean;          // true when checking tryArg of TryExpr or body of TryCatchStmt (V2 await guard)
	tryGuardedFunction: Symbol | null; // function whose body is inside a try that has a catch or finally
	genericInstDepth: int32;     // recursion depth for on-demand instantiation (limit 50)
	generatedInstances: Node[];  // on-demand instantiated function ASTs to inject into program
	procInstCache: HashMap<Symbol, CheckedInstantiation[]>;
	typeInstCache: HashMap<Symbol, CheckedInstantiation[]>;
	hookedInstances: HookedInstance[];
	hostedHooks: HostedHook[];
	pendingHoisted: Node[];      // statements an expression-position macro emitted ahead of its value; a stack — each statement-list walk takes a high-water mark on entry and drains only what was queued above it, so a block nested in the value cannot take the call site's prefix
	pendingTrailing: Node[];
	outOfTree: Node[];           // nodes no module tree keeps that an Unowned edge still names (a prelude module's program, a declaration a pass took out, a symbol's synthetic declaration, every node the flow graph names): the context keeps them as long as its symbols and flow graph
	flowNodes: FlowNode[];       // every flow node its binds made, which a label's antecedent list names Unowned
	condEvalDepth: int32;        // >0 while checking a conditionally-evaluated position (&&/|| rhs, ternary arm, loop condition) — hoisting out of one would run it unconditionally
	inGenericContext: int32;     // >0 while checking members of a generic class pre-monomorphization — unbound-param diagnostics defer to instantiation
	stmtPosExpr: Node;           // the expression that IS a statement: a macro there emits statements outright, so the expression-position rules (last element is the value, empty is an error) must not apply
	typeExprSlot: Node;          // the operand being checked where a type name is accepted (a member's object, `new`'s callee, `instanceof`'s right side, a subscript's object); anywhere else a type name is not a value
	calleeExpr: Node;            // the callee of the call being checked: a @comptime routine named there is folded, named anywhere else it is a run-time value
	conversionOperand: Node;     // the operand of the numeric `as` being checked: a ternary or `??` there converts each arm the target does not take implicitly, as converting the joined value would
	conversionTarget: Type;
	constContext: HashSet<Node>; // object literals in a const context: the operand of an `as const` and each object literal held by one of those
	disambTable: HashMap<string, int32>; // (module, name) → how many routines of that name were already declared here; source of Symbol.disamb
	disambAfterCheck: HashMap<string, int32> | null; // copy of disambTable when the check finished; every lowering of the module starts from it
	itemModule: int32;           // index of the module this context checks; -1 for a context outside a module graph
	nextItem: int32;
	localTypeNames: HashMap<string, boolean>; // names claimed by local (non-module-scope) type decls, module-wide — C keys struct emission and its include guard by bare name, so same-named locals in sibling scopes would silently merge into one definition
	pendingLocalTypeDecls: Node[]; // admitted local type decls, appended to programStmts after body checking — destructorLifting and codegen discover types by walking module statements only, so a body-only decl would never get DRC hooks or TypeInfo
	liftedLocalTypeDecls: Node[];
	preludeCtx: CheckerContext;  // access private prelude symbols during instantiation
	preludeBodyViews: HashMap<string, CheckerContext>; // prelude module path → the view this module context checks that module's bodies in
	globalImportsCtx: CheckerContext | null;
	instantiatingCtx: CheckerContext;
	instantiation: InstantiationState;        // its registry's, or that of the compile a view of a process prelude is made for
	scratch: CheckScratch;
	interf: Symbol[];
	interfSet: HashSet<Symbol>;
	interfNames: HashMap<Symbol, string[]>;
	explicitExportNames: HashSet<string>;
	importSet: HashSet<Symbol>;
	shadowedImports: HashMap<Symbol, Symbol>;
	usedImports: HashSet<Symbol>;
	preludeInterf: HashMap<string, Symbol[]>;
	preludeExports: HashSet<Symbol>;
	preludeModuleScopes: HashMap<string, Symbol[]>;
	ownModules: HashSet<string>;
	routines: Unowned<HostRoutines> | null;   // the host routine table of the check session this module is checked for (the session owns it); null outside one
}

// ===== Constructors =====

export function createContext(dispatchRegistry: DispatchRegistry = createDispatchRegistry()): CheckerContext {
	const table = createSymbolTable();
	return {
		table,
		errors: [],
		gcMode: GcMode.Drc,
		targetOs: platform,
		targetInfo: hostTargetInfo(),
		defines: createDefineTable(),
		appMode: "console",
		stdRoot: "",
		loadedStdRoot: "",
		currentFunction: null,
		currentActor: null,
		instantiationSites: [],
		staticBlockClass: null,
		staticBlockPending: [],
		readonlyBoundary: null as unknown as Cursor<Scope>,
		capturedSyms: new HashSet<Symbol>(),
		identifierMoves: [],
		refillTarget: null,
		refillValue: null,
		lockedMoves: [],
		staticInitBoundary: null as unknown as Cursor<Scope>,
		hookBodyBoundary: null as unknown as Cursor<Scope>,
		pendingSpawnThunk: false,
		awaitedCall: null,
		awaitedPayload: null,
		typeTestDepth: 0,
		inLoop: false,
		inSwitch: false,
		jumpLabels: [],
		jumpOwners: [],
		computedGotoMarks: [],
		decoratorsPending: false,
		inTestBlock: false,
		moduleGraph: null as unknown as ModuleGraph,
		currentModule: null as unknown as Module,
		topProgram: null,
		exportRegistry: createExportRegistry(),
		dispatchRegistry,
		preludeDispatchRecords: null,
		adoptedDecls: new HashMap<Node, Symbol>(),
		adoptStmt: null,
		generation: currentGeneration(),
		held: null,
		adoptedParams: new HashMap<Node, Symbol[]>(),
		boundIdents: new HashMap<Node, Symbol>(),
		inferredNeeds: new HashMap<Node, Node[]>(),
		inferredOwners: new HashMap<Node, Node>(),
		compilerFuncs: new HashMap<string, Symbol>(),
		extensionRegistry: createExtensionRegistry(),
		macroConverters: [],
		converterTargetTypes: new HashMap<Symbol, Type>(),
		expansionFriends: new HashMap<Node, string[]>(),
		runtimeConverters: [],
		macroExpansionDepth: 0,
		jsxMacroArgDepth: 0,
		jsxConsumer: null,
		inferredReturn: inferredType(),
		inferredReturnStmts: [],
		inferredReturnTries: [],
		includeDirectives: "",
		jsImportRegistry: [],
		compileDirectives: "",
		compilerFlags: "",
		cancelCtx: null as unknown as CancelCtx,
		cancelVersion: 0,
		modulePath: "",
		symRecords: [],
		symRecordsOff: false,
		compileTimeBodyDepth: 0,
		matchArmExpected: null,
		armTails: [],
		initTracker: createInitTracker(),
		ctorExits: null,
		ctorExitsNext: null,
		affineTracker: createAffineTracker(),
		strictNullChecks: false,
		inTryExpr: false,
		tryGuardedFunction: null,
		genericInstDepth: 0,
		generatedInstances: [],
		procInstCache: new HashMap<Symbol, CheckedInstantiation[]>(),
		typeInstCache: new HashMap<Symbol, CheckedInstantiation[]>(),
		hookedInstances: [],
		hostedHooks: [],
		pendingHoisted: [],
		pendingTrailing: [],
		outOfTree: [],
		flowNodes: [],
		disambTable: new HashMap<string, int32>(),
		disambAfterCheck: null,
		itemModule: -1,
		nextItem: 0,
		localTypeNames: new HashMap<string, boolean>(),
		pendingLocalTypeDecls: [],
		liftedLocalTypeDecls: [],
		condEvalDepth: 0,
		inGenericContext: 0,
		stmtPosExpr: null as unknown as Node,
		typeExprSlot: null as unknown as Node,
		calleeExpr: null as unknown as Node,
		conversionOperand: null as unknown as Node,
		conversionTarget: null as unknown as Type,
		constContext: new HashSet<Node>(),
		preludeCtx: null as unknown as CheckerContext,
		preludeBodyViews: new HashMap<string, CheckerContext>(),
		globalImportsCtx: null,
		instantiatingCtx: null as unknown as CheckerContext,
		instantiation: dispatchRegistry.instantiation,
		scratch: new CheckScratch(),
		interf: [],
		interfSet: new HashSet<Symbol>(),
		interfNames: new HashMap<Symbol, string[]>(),
		explicitExportNames: new HashSet<string>(),
		importSet: new HashSet<Symbol>(),
		shadowedImports: new HashMap<Symbol, Symbol>(),
		usedImports: new HashSet<Symbol>(),
		preludeInterf: new HashMap<string, Symbol[]>(),
		preludeExports: new HashSet<Symbol>(),
		preludeModuleScopes: new HashMap<string, Symbol[]>(),
		ownModules: new HashSet<string>(),
		routines: null,
	};
}

export function createModuleContext(graph: ModuleGraph, mod: Module): CheckerContext {
	const ctx = createContext(graph.dispatchRegistry);
	ctx.moduleGraph = graph;
	ctx.currentModule = mod;
	ctx.modulePath = mod.path;
	ctx.itemModule = moduleItemId(mod.path);
	return ctx;
}

const _moduleItemIds = new HashMap<string, int32>();

export function moduleItemId(path: string): int32 {
	const known = _moduleItemIds.get(path);
	if (known != null) return known;
	const id = _moduleItemIds.size as int32;
	_moduleItemIds.set(path, id);
	return id;
}

export function moduleItemPaths(): string[] {
	const paths: string[] = [];
	for (let i = 0; i < (_moduleItemIds.size as int32); i += 1) paths.push("");
	for (const [path, id] of _moduleItemIds) paths[id] = path;
	return paths;
}

// Mints the ordinal that separates same-named routines of one module in the
// emitted C name. Keyed on the declaring module so a routine that never joins
// an overload set — a static member, a routine nested in another body — still
// gets a distinct name.
export function stampOwner(ctx: CheckerContext, sym: Symbol): void {
	sym.modulePath = ctx.modulePath;
	if (sym.symbolKind == SymbolKind.Function) sym.disamb = nextDisamb(ctx, ctx.modulePath, sym.name);
	stampItem(ctx, sym);
}

export function assignTemp(sym: Symbol, value: Node): Node {
	const assign = createNodeAt(NodeKind.BinaryExpr, { operator: "=", left: boundRead(sym, value.location), right: value }, value.location);
	assign.nodeType = sym.symbolType;
	assign.flags = assign.flags.incl(NodeFlag.Sem);
	return assign;
}

export function hoistedTemp(ctx: CheckerContext, t: Type, loc: SourceLocation): Symbol {
	const name = ":tmp" + String(nextDisamb(ctx, ctx.modulePath, ":tmp"));
	const sym = makeSymbol(name, SymbolKind.Variable, t, true);
	setFlag(sym, SymbolFlag.Used);
	if (ctx.currentFunction == null) setFlag(sym, SymbolFlag.Global);
	stampOwner(ctx, sym);
	sym.location = loc;
	const decl = createNodeAt(NodeKind.VariableDecl, { declName: name, declType: "", initializer: null as unknown as Node, declKind: DeclKind.Let, nameLocation: loc }, loc);
	decl.resolvedSym = sym;
	decl.nodeType = t;
	decl.flags = decl.flags.incl(NodeFlag.Sem);
	sym.declNode = decl;
	ctx.pendingHoisted.push(decl);
	return sym;
}

export function boundRead(sym: Symbol, loc: SourceLocation): Node {
	const id = createNodeAt(NodeKind.Identifier, { name: sym.name }, loc);
	id.resolvedSym = sym;
	id.nodeType = sym.symbolType;
	id.flags = id.flags.incl(NodeFlag.Sem).incl(NodeFlag.BoundSym);
	return id;
}

let _mintJournal: string[] | null = null;

// While a journal is open, every item and routine ordinal a context hands out is written to it as `i<TAB>module<TAB>item` or `d<TAB>module<TAB>count<TAB>key`, so a pass that mints them can be replayed without running.
export function mintJournalOpen(): void {
	_mintJournal = [];
}

export function mintJournalTake(): string[] {
	const rows = _mintJournal == null ? [] : _mintJournal;
	_mintJournal = null;
	return rows;
}

export function replayMints(rows: string[], ctxOf: (modulePath: string) => CheckerContext | null): string {
	for (const row of rows) {
		const cols = row.split("\t");
		const ctx = ctxOf(cols[1]);
		if (ctx == null) return cols[1];
		if (cols[0] == "i") ctx.nextItem = parseInt(cols[2]) as int32;
		else ctx.disambTable.set(cols.slice(3).join("\t"), parseInt(cols[2]) as int32);
	}
	return "";
}

export function mapMintRowPaths(row: string, map: (modulePath: string) => string): string {
	const cols = row.split("\t");
	cols[1] = map(cols[1]);
	if (cols[0] == "d") cols[3] = map(cols[3]);
	return cols.join("\t");
}

export function stampItem(ctx: CheckerContext, sym: Symbol): void {
	const minter = mintingCtx(ctx);
	minter.nextItem += 1;
	sym.itemModule = minter.itemModule;
	sym.item = minter.nextItem;
	if (_mintJournal != null) _mintJournal.push(`i\t${minter.modulePath}\t${minter.nextItem}`);
}

export function mintingCtx(ctx: CheckerContext): CheckerContext {
	return ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
}

// An instance body checked in its declaring module's context narrows with the memos of the compile that instantiates it.
export function flowMemosOf(ctx: CheckerContext): FlowMemos {
	const host = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	return host.dispatchRegistry.flow;
}

export function scratchOf(ctx: CheckerContext): CheckScratch {
	return mintingCtx(ctx).scratch;
}

export function instantiationOf(ctx: CheckerContext): InstantiationState {
	return mintingCtx(ctx).instantiation;
}

export function newSym(ctx: CheckerContext, kind: SymbolKind, name: string, symType: Type | null): Symbol {
	const sym = makeSymbol(name, kind, symType, false);
	stampOwner(ctx, sym);
	return sym;
}

export function nextDisamb(ctx: CheckerContext, modulePath: string, name: string): int32 {
	const key = modulePath + "\t" + mangle(name);
	const table = mintingCtx(ctx).disambTable;
	const next = table.get(key) ?? 0;
	table.set(key, next + 1);
	if (_mintJournal != null) _mintJournal.push(`d\t${mintingCtx(ctx).modulePath}\t${next + 1}\t${key}`);
	return next;
}

export function stdPathOf(ctx: CheckerContext): string {
	const prelude = ctx.preludeCtx ?? ctx;
	return prelude.loadedStdRoot != "" ? prelude.loadedStdRoot : prelude.stdRoot;
}

export function isOutsideResolvedStd(ctx: CheckerContext, path: string): boolean {
	const root = ctx.preludeCtx != null ? ctx.preludeCtx.stdRoot : ctx.stdRoot;
	return root != "" && !path.startsWith(root.endsWith("/") ? root : root + "/");
}

// Create context with a shared IdentCache (one cache per compilation).
// Eliminates cross-context nameId mismatch during generic instantiation.
export function createContextWithCache(cache: IdentCache, dispatchRegistry: DispatchRegistry = createDispatchRegistry()): CheckerContext {
	const ctx = createContext(dispatchRegistry);
	ctx.table.identCache = cache;
	return ctx;
}

export function createModuleContextWithCache(graph: ModuleGraph, mod: Module, cache: IdentCache): CheckerContext {
	const ctx = createModuleContext(graph, mod);
	ctx.table.identCache = cache;
	return ctx;
}

// ===== Error Collection =====

// localError — non-fatal, compilation continues
let _engineCheckMode = false;

export function setEngineCheckMode(on: boolean): boolean {
	const prev = _engineCheckMode;
	_engineCheckMode = on;
	return prev;
}

export function isEngineCheckMode(): boolean {
	return _engineCheckMode;
}

const _replicaOrigins = new HashMap<Node, Symbol>();

export function declareReplica(decl: Node, origin: Symbol): void {
	_replicaOrigins.set(decl, origin);
}

export function forgetReplica(decl: Node): void {
	_replicaOrigins.delete(decl);
}

export function replicaOriginOf(decl: Node): Symbol | null {
	return _replicaOrigins.size == 0 ? null : _replicaOrigins.get(decl);
}

export function addError(ctx: CheckerContext, msg: string, line: int32, col: int32): void {
	if (ctx.instantiatingCtx == null) {
		for (const e of ctx.errors) {
			if (e.line == line && e.column == col && e.severity == Severity.Error && e.message == msg) return;
		}
	}
	ctx.errors.push({ message: msg, line, column: col, endLine: 0, endColumn: 0, fatal: false, severity: Severity.Error, tags: 0 });
}

export function addOnce(ctx: CheckerContext, message: string, at: Node): void {
	for (const e of ctx.errors) {
		if (e.line == at.location.line && e.column == at.location.column && e.message == message) return;
	}
	addError(ctx, message, at.location.line, at.location.column);
}

// error with explicit end column — underlines a range (e.g., full identifier)
export function addErrorRange(ctx: CheckerContext, msg: string, line: int32, col: int32, endCol: int32): void {
	ctx.errors.push({ message: msg, line, column: col, endLine: 0, endColumn: endCol, fatal: false, severity: Severity.Error, tags: 0 });
}

// error with full range (start line:col → end line:col) — for multi-line highlights
export function addErrorFullRange(ctx: CheckerContext, msg: string, line: int32, col: int32, endLine: int32, endCol: int32): void {
	ctx.errors.push({ message: msg, line, column: col, endLine, endColumn: endCol, fatal: false, severity: Severity.Error, tags: 0 });
}

// warning — non-fatal, compilation continues, shown as warning in LSP
export function addWarning(ctx: CheckerContext, msg: string, line: int32, col: int32): void {
	ctx.errors.push({ message: msg, line, column: col, endLine: 0, endColumn: 0, fatal: false, severity: Severity.Warning, tags: 0 });
}

export function addWarningRange(ctx: CheckerContext, msg: string, line: int32, col: int32, endCol: int32, tags: number): void {
	ctx.errors.push({ message: msg, line, column: col, endLine: 0, endColumn: endCol, fatal: false, severity: Severity.Warning, tags });
}

// globalError — fatal, compilation should abort
export function addFatalError(ctx: CheckerContext, msg: string, line: int32, col: int32): void {
	ctx.errors.push({ message: msg, line, column: col, endLine: 0, endColumn: 0, fatal: true, severity: Severity.Error, tags: 0 });
}

export function addHintRange(ctx: CheckerContext, msg: string, line: int32, col: int32, endCol: int32, tags: number): void {
	ctx.errors.push({ message: msg, line, column: col, endLine: 0, endColumn: endCol, fatal: false, severity: Severity.Hint, tags });
}

export function hasErrors(ctx: CheckerContext): boolean {
	for (const err of ctx.errors) {
		if (err.severity == Severity.Error) return true;
	}
	return false;
}

export function hasFatalErrors(ctx: CheckerContext): boolean {
	for (let i = 0; i < ctx.errors.length; i += 1) {
		if (ctx.errors[i].fatal) return true;
	}
	return false;
}

export function errorCount(ctx: CheckerContext): int32 {
	let count = 0;
	for (let i = 0; i < ctx.errors.length; i += 1) {
		if (ctx.errors[i].severity == Severity.Error) count = count + 1;
	}
	return count;
}

export function errorMessage(err: CheckerError): string {
	return err.message;
}

// ===== Tests =====
test "create context" {
	const ctx = createContext();
	assert !hasErrors(ctx);
	assert ctx.table.current.scopeKind == ScopeKind.Global;
	assert ctx.currentFunction == null;
	assert !ctx.inLoop;
	assert ctx.moduleGraph == null;
	assert ctx.currentModule == null;
	assert ctx.symRecords.length == 0;
}

test "sgSortRecords sorts by line then col" {
	const records: SgSymRecord[] = [];
	const dummySym = null as unknown as Symbol;
	const dummyType = noneType();
	records.push({ line: 3, col: 5, colEnd: 8, sym: dummySym, symType: dummyType, kind: SymbolKind.Variable, name: "c", containerName: "", isDecl: false });
	records.push({ line: 1, col: 10, colEnd: 13, sym: dummySym, symType: dummyType, kind: SymbolKind.Variable, name: "a", containerName: "", isDecl: false });
	records.push({ line: 1, col: 1, colEnd: 4, sym: dummySym, symType: dummyType, kind: SymbolKind.Variable, name: "b", containerName: "", isDecl: false });
	sgSortRecords(records);
	assert records[0].name == "b";
	assert records[1].name == "a";
	assert records[2].name == "c";
}

test "create module context" {
	const graph = createModuleGraph();
	const mod = createModule("/a/b.ms");
	const ctx = createModuleContext(graph, mod);
	assert !hasErrors(ctx);
	assert ctx.moduleGraph != null;
	assert ctx.currentModule != null;
	assert ctx.currentModule.path == "/a/b.ms";
	assert ctx.exportRegistry != null;
}

test "error collection" {
	const ctx = createContext();
	assert errorCount(ctx) == 0;
	addError(ctx, "test error", 1, 0);
	assert hasErrors(ctx);
	assert errorCount(ctx) == 1;
	addError(ctx, "another error", 2, 5);
	assert errorCount(ctx) == 2;
	assert ctx.errors[0].message == "test error";
	assert ctx.errors[0].line == 1;
	assert ctx.errors[1].message == "another error";
	assert ctx.errors[1].line == 2;
}

test "create empty" {
	const r = createExtensionRegistry();
	assert extensionsOf(r).length == 0;
}

test "register and find" {
	const r = createExtensionRegistry();
	const m: ExtensionMethod = { methodName: "trim", sourcePath: "/a.ms", isStatic: false, sym: null };
	registerExtension(r, m);
	const found = findAllExtensionsByName(r, "trim");
	assert found.length == 1;
	assert found[0].methodName == "trim";
}

test "not found" {
	const r = createExtensionRegistry();
	assert findAllExtensionsByName(r, "nope").length == 0;
}

test "extension name lookups keep registration order across truncation" {
	const r = createExtensionRegistry();
	const a: ExtensionMethod = { methodName: "m", sourcePath: "/a.ms", isStatic: false, sym: null };
	const x: ExtensionMethod = { methodName: "other", sourcePath: "/a.ms", isStatic: false, sym: null };
	const b: ExtensionMethod = { methodName: "m", sourcePath: "/a.ms", isStatic: false, sym: null };
	registerExtension(r, a);
	registerExtension(r, x);
	registerExtension(r, b);
	const both = findAllExtensionsByName(r, "m");
	assert both.length == 2;
	assert both[0] == a;
	assert both[1] == b;
	truncateExtensions(r, 2);
	assert findAllExtensionsByName(r, "m").length == 1;
	assert findAllExtensionsByName(r, "m")[0] == a;
	assert hasExtensionByName(r, "other");
	truncateExtensions(r, 0);
	assert !hasExtensionByName(r, "m");
	assert !hasExtensionByName(r, "other");
	const c: ExtensionMethod = { methodName: "m", sourcePath: "/a.ms", isStatic: false, sym: null };
	registerExtension(r, c);
	assert findAllExtensionsByName(r, "m").length == 1;
	assert findAllExtensionsByName(r, "m")[0] == c;
}

function extAt(name: string, line: int32, col: int32, isStatic: boolean): ExtensionMethod {
	const sym = makeSymbol("m", SymbolKind.Function, noneType(), false);
	sym.modulePath = "/a.ms";
	sym.location.line = line;
	sym.location.column = col;
	return { methodName: name, sourcePath: "/a.ms", isStatic, sym };
}

test "registerExtension dedups by symbol, then by definition site, within one name" {
	const r = createExtensionRegistry();
	const first = extAt("m", 3, 1, false);
	registerExtension(r, first);
	registerExtension(r, extAt("other", 3, 1, false));
	registerExtension(r, first);
	registerExtension(r, extAt("m", 3, 1, false));
	assert extensionsOf(r).length == 2;
	registerExtension(r, extAt("m", 4, 1, false));
	registerExtension(r, extAt("m", 3, 1, true));
	registerExtension(r, extAt("m", 4, 1, false));
	const all = findAllExtensionsByName(r, "m");
	assert all.length == 3;
	assert all[0] == first;
	assert all[1].sym!.location.line == 4;
	assert all[2].isStatic;
}

test "sgSortRecords is stable and sorts many records" {
	const records: SgSymRecord[] = [];
	const dummySym = null as unknown as Symbol;
	const dummyType = noneType();
	for (let i = 0; i < 101; i += 1) {
		records.push({ line: (i * 7) % 5, col: (i * 3) % 4, colEnd: i, sym: dummySym, symType: dummyType, kind: SymbolKind.Variable, name: `${i}`, containerName: "", isDecl: false });
	}
	sgSortRecords(records);
	for (let i = 1; i < records.length; i += 1) {
		const a = records[i - 1];
		const b = records[i];
		assert a.line < b.line || (a.line == b.line && a.col <= b.col);
		if (a.line == b.line && a.col == b.col) assert a.colEnd < b.colEnd;
	}
	assert records.length == 101;
}

function staticExtOf(owner: Symbol | null): ExtensionMethod {
	const sym = makeSymbol("m", SymbolKind.Function, noneType(), false);
	sym.staticOwner = owner;
	return { methodName: "m", sourcePath: "/a.ms", isStatic: true, sym };
}

test "static ext filter keeps only statics owned by that symbol" {
	const owner = makeSymbol("T", SymbolKind.Class, noneType(), false);
	const sameNamed = makeSymbol("T", SymbolKind.Class, noneType(), false);
	const mine = staticExtOf(owner);
	const theirs = staticExtOf(sameNamed);
	const ownerless = staticExtOf(null);
	const inst: ExtensionMethod = { methodName: "m", sourcePath: "/a.ms", isStatic: false, sym: makeSymbol("m", SymbolKind.Function, noneType(), false) };
	inst.sym!.staticOwner = owner;
	const got = filterStaticExtsByOwner([mine, theirs, ownerless, inst], owner);
	assert got.length == 1;
	assert got[0] == mine;
}

test "create empty registry" {
	const r = createExportRegistry();
	assert r.entries.length == 0;
}

test "register and find exports" {
	const r = createExportRegistry();
	const syms: ExportedSymInfo[] = [];
	const info: ExportedSymInfo = { name: "foo", sym: makeSymbol("foo", SymbolKind.Function, noneType(), false), ext: null, overloadExts: [], keep: [] };
	syms.push(info);
	registerModuleExports(r, "/src/b.ms", syms);
	const found = findExportedSymbol(r, "/src/b.ms", "foo");
	assert found != null;
	assert found.name == "foo";
	assert found.sym.symbolKind == SymbolKind.Function;
}

test "missing module returns null" {
	const r = createExportRegistry();
	const found = findExportedSymbol(r, "/nope.ms", "x");
	assert found == null;
}

test "missing symbol returns null" {
	const r = createExportRegistry();
	const syms: ExportedSymInfo[] = [];
	const info: ExportedSymInfo = { name: "foo", sym: makeSymbol("foo", SymbolKind.Function, noneType(), false), ext: null, overloadExts: [], keep: [] };
	syms.push(info);
	registerModuleExports(r, "/src/b.ms", syms);
	const found = findExportedSymbol(r, "/src/b.ms", "bar");
	assert found == null;
}

test "extractGenericNames single" {
	const names = extractGenericNames("gen:T");
	assert names.length == 1;
	assert names[0] == "T";
}

test "extractGenericNames multiple" {
	const names = extractGenericNames("gen:T,U,V");
	assert names.length == 3;
	assert names[0] == "T";
	assert names[1] == "U";
	assert names[2] == "V";
}

test "extractGenericNames with async" {
	const names = extractGenericNames("async|gen:T");
	assert names.length == 1;
	assert names[0] == "T";
}

test "extractGenericNames empty" {
	const names = extractGenericNames("");
	assert names.length == 0;
}

test "extractGenericNames no gen" {
	const names = extractGenericNames("async");
	assert names.length == 0;
}

test "extractGenericNames drops the constraint" {
	const names = extractGenericNames("gen:T:Animal,U");
	assert names.length == 2;
	assert names[0] == "T";
	assert names[1] == "U";
}

test "extractGenericParamDecls keeps the constraint" {
	const decls = extractGenericParamDecls("gen:T:Animal,U");
	assert decls.length == 2;
	assert decls[0] == "T:Animal";
	assert decls[1] == "U";
}

test "stripGenFlag simple" { assert stripGenFlag("gen:T") == ""; }

test "stripGenFlag with async" { assert stripGenFlag("async|gen:T") == "async"; }

test "stripGenFlag no gen" { assert stripGenFlag("async") == "async"; }

test "routineKindFlag reads the routine's kind beside other flag segments" {
	assert routineKindFlag("generator|ext:b:Bag") == "generator";
	assert routineKindFlag("async|ext:b:Bag") == "async";
	assert routineKindFlag("async_generator|ext:b:Bag") == "async_generator";
	assert routineKindFlag("ext:b:Bag") == "";
	assert routineKindFlag("async_actor") == "";
}

test "isExtensionFlag prefix" {
	assert isExtensionFlag("ext:s:string");
	assert !isExtensionFlag("");
	assert !isExtensionFlag("async");
}

test "isExtensionFlag pipe-delimited" {
	assert isExtensionFlag("async|ext:s:string");
	assert isExtensionFlag("gen:T|ext:self:Array");
}

test "getExtReceiverType" {
	assert getExtReceiverType("ext:s:string") == "string";
	assert getExtReceiverType("async|ext:self:Array") == "Array";
	assert getExtReceiverType("") == "";
	assert getExtReceiverType("ext:p:Ptr<Pet>") == "Ptr";
}

test "getExtReceiverText keeps the receiver as it was written" {
	assert getExtReceiverText("ext:p:Ptr<Pet>") == "Ptr<Pet>";
	assert getExtReceiverText("async|ext:self: Readonly<Pet> |gen:T") == "Readonly<Pet>";
	assert getExtReceiverText("sext:Pet") == "";
	assert getExtReceiverText("") == "";
}

test "isStaticExtensionFlag" {
	assert isStaticExtensionFlag("sext:Math");
	assert isStaticExtensionFlag("async|sext:Promise");
	assert !isStaticExtensionFlag("ext:s:string");
	assert !isStaticExtensionFlag("");
}

test "getStaticExtTypeName" {
	assert getStaticExtTypeName("sext:Math") == "Math";
	assert getStaticExtTypeName("async|sext:Promise") == "Promise";
	assert getStaticExtTypeName("") == "";
}

test "static extension in registry" {
	const r = createExtensionRegistry();
	const m: ExtensionMethod = { methodName: "floor", sourcePath: "", isStatic: true, sym: null };
	registerExtension(r, m);
	const found = findAllExtensionsByName(r, "floor");
	assert found.length == 1;
	assert found[0].isStatic;
}

test "instance extension isStatic false" {
	const r = createExtensionRegistry();
	const m: ExtensionMethod = { methodName: "trim", sourcePath: "", isStatic: false, sym: null };
	registerExtension(r, m);
	const found = findAllExtensionsByName(r, "trim");
	assert found.length == 1;
	assert !found[0].isStatic;
}

import { createUnion, createGenericInstance, numberType, stringType } from "./types";

test "a named union is owned by its declaring alias symbol, an anonymous one by none" {
	const named = createUnion([numberType(), stringType()]);
	assert declaredTypeSym(named) == null;
	const alias = makeSymbol("U", SymbolKind.TypeAlias, named, false);
	named.sym = alias;
	assert declaredTypeSym(named) == alias;
}

test "a generic instance of a union alias is owned by that alias symbol" {
	const body = createUnion([numberType(), stringType()]);
	const alias = makeSymbol("Gen", SymbolKind.TypeAlias, body, false);
	body.sym = alias;
	assert declaredTypeSym(createGenericInstance(body, [numberType()])) == alias;
}
