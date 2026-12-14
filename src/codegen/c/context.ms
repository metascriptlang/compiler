// C Codegen — Context & Core Data Structures
//
// Follows standard reference patterns for section-based output and block stacking.
// CGen = BModule, CProc = BProc, CBlock = TBlock, CLoc = TLoc.

import { Node, Type, Symbol, SymbolKind } from "../../ast/node";
import { CheckerContext, CheckerError, Severity } from "../../checker/context";
import { TargetInfo, hostTargetInfo } from "../../checker/types";
import { djb2, fingerprint, hashToHex } from "std/hash";
import { hasFlag, makeSymbol, SymbolFlag } from "../../checker/symbol";
import { headerIncludes } from "../../module/cimport/emit";
import { ModuleNameRoots, rootModulePath, rootedModuleKey } from "./names";
import { env } from "std/process";
import { emitOracleOn } from "../../compiler/transam/lowerReads";


// ===== CSection — C file output sections (standard reference parity) =====
// Final output concatenates in enum order.

export enum CSection {
	Headers,        // #include directives
	ForwardDecls,   // typedef struct Foo Foo;
	Types,          // full struct/enum/typedef definitions
	SeqTypes,       // sequence type structs (separate for ordering)
	ProcHeaders,    // function prototypes
	StringPool,     // string literal data
	GlobalVars,     // global variable declarations
	Procs,          // function bodies
	DatInit,        // data initialization (type info, static data — runs first)
	ModuleInit,     // module code initialization (user top-level code — runs second)
	ModuleDeinit,
}

// ===== CLocKind — expression result kind (standard reference parity) =====

export enum CLocKind {
	None,      // free slot — callee fills it
	Temp,      // temporary variable (T1_, T2_, ...)
	LocalVar,  // local variable
	GlobalVar, // global variable
	Param,     // function parameter
	Field,     // struct field access
	Expr,      // arbitrary C expression
	Proc,      // procedure reference
	Data,      // constant data
}

// ===== CStorageLoc — where the value lives (standard reference parity) =====

export enum CStorageLoc {
	Unknown,
	Stack,
	Heap,
	Static,
}

// ===== Builder — string accumulator =====
// Chunks-and-join: parts[] avoids O(N²) of repeated b.buf = b.buf + s.
// Each append O(1); single O(total) join at extract().

export class Builder {
	parts: string[];
	indent: number;
}

export function createBuilder(): Builder {
	return { parts: [], indent: 0 };
}

export function add(b: Builder, s: string): void {
	b.parts.push(s);
}

export function addNewline(b: Builder): void {
	b.parts.push("\n");
}

export function addIndent(b: Builder): void {
	for (let i = 0; i < b.indent; i += 1) {
		b.parts.push("  ");
	}
}

export function addLine(b: Builder, s: string): void {
	addIndent(b);
	add(b, s);
	addNewline(b);
}

export function extract(b: Builder): string {
	return b.parts.join("");
}

// ===== CLoc — expression result carrier (Standard reference parity) =====

export interface CLoc {
	kind: CLocKind;
	storage: CStorageLoc;
	snippet: string;       // C code fragment ("x", "a->b", "T1_")
	isIndirect: boolean;   // Implementation parity: backend introduced a pointer
	locType: Cursor<Readonly<Type>> | null;  // MetaScript type (for RC decisions, type mapping); null until populated
}

export function initLoc(kind: CLocKind, storage: CStorageLoc): CLoc {
	return {
		kind,
		storage,
		snippet: "",
		isIndirect: false,
		locType: null,
	};
}

export function noLoc(): CLoc {
	return initLoc(CLocKind.None, CStorageLoc.Unknown);
}

// Read a CLoc — dereference if indirect
export function rdLoc(loc: CLoc): string {
	if (loc.isIndirect) return `(*${loc.snippet})`;
	return loc.snippet;
}

// Address of a CLoc
export function addrLoc(loc: CLoc): string {
	if (loc.isIndirect) return loc.snippet;
	return `(&${loc.snippet})`;
}

// ===== CBlock — nested scope (standard reference parity) =====

export class CBlock {
	id: number;            // block label ID
	label: string;         // generated label text ("" if unused)
	locals: Builder;       // cpsLocals for this block
	init: Builder;         // cpsInit for this block
	stmts: Builder;        // cpsStmts for this block
	isLoop: boolean;
	nestedTryDepth: number;  // snapshot of CProc.nestedTryStmts.length at block entry
	breakUsed: boolean;    // a labeled break targeted this block — emit the `<label>_x<id>:` landing after it
	continueUsed: boolean; // a labeled continue targeted this block — emit the `<label>_c<id>:` landing inside it
	landing: string;       // non-empty: a labeled break jumps to this label instead of `<label>_x<id>`
}

export function createBlock(id: number, isLoop: boolean): CBlock {
	return {
		id,
		label: "",
		locals: createBuilder(),
		init: createBuilder(),
		stmts: createBuilder(),
		isLoop,
		nestedTryDepth: 0,
		breakUsed: false,
		continueUsed: false,
		landing: "",
	};
}

export interface CTryEntry {
	fin: Cursor<Readonly<Node>> | null;
	label: string;
	inFlightException: string;
}

// ===== CProc — per-function state (standard reference parity) =====

export class CProc {
	name: string;          // mangled C name
	returnDesc: string;    // C type of the MetaScript return type ("" = inferred)
	returnsVoid: boolean;
	isNrvo: boolean;       // true if function uses NRVO (out-param calling convention)
	labels: number;        // unique temp counter (T1_, T2_, ...)
	blocks: CBlock[];      // nested block stack (blocks[0] = top-level)
	breakIdx: number;      // which block a 'break' exits
	withinLoop: number;    // > 0 means inside a loop
	params: string[];      // parameter names (mangled)
	hoistedTemps: string[];
	indirectParams: string[];  // reference pointer introduction params — auto-deref as (*name) (Reference: indirect location parity)
	indirectItemModules: int32[];  // the symbols of indirectParams, as (itemModule, item)
	indirectItems: int32[];
	nestedTryStmts: CTryEntry[];
	beforeRetNeeded: boolean;
	resultSlot: string;    // the local a return through a finally parks its value in; BeforeRet_ returns it ("" = none)
	suppressRaiseCheck: boolean;
	sigConflicts: string[];   // parallel arrays: [mangledName, count, ...]
	localItemModules: int32[];  // parallel to localSymNames: each local's (itemModule, item)
	localItems: int32[];
	localSymNames: string[];
	// Fallback name map for DRC-generated identifiers without resolvedSym.
	// When fillLocalName renames a VarDecl, the mapping originalName→uniqueName is stored
	// here so identifiers created by DRC (which lack resolvedSym) can resolve the unique name.
	localNameMap: string[];   // parallel arrays: [originalName, uniqueName, ...]
	reemitting: boolean;  // a statement is being generated again: a local it declares is assigned, never declared
}

// reference parity: check if an identifier is a pointer introduction param (indirect location)
export function isIndirectParam(p: Readonly<CProc>, name: string): boolean {
	if (p == null) return false;
	for (const param of p.indirectParams) {
		if (param == name) return true;
	}
	return false;
}

// A reference that carries its symbol is indirect only when that binding is.
export function isIndirectRef(p: Readonly<CProc>, sym: Readonly<Symbol | null>, name: string): boolean {
	if (p == null) return false;
	if (sym == null) return isIndirectParam(p, name);
	for (let i = 0; i < p.indirectItems.length; i += 1) {
		if (p.indirectItems[i] == sym.item && p.indirectItemModules[i] == sym.itemModule) return true;
	}
	return false;
}

function requireItem(p: Readonly<CProc>, sym: Readonly<Symbol>): void {
	if (sym.item <= 0) throw new Error(`internal: ${sym.symbolKind} '${sym.name}' of '${p.name}' was created without an item, so the frame cannot key it`);
}

export function addIndirectSym(p: CProc, sym: Readonly<Symbol>): void {
	requireItem(p, sym);
	p.indirectItemModules.push(sym.itemModule);
	p.indirectItems.push(sym.item);
}

export function createProc(name: string, returnDesc: string = "", returnsVoid: boolean = false): CProc {
	const topBlock = createBlock(0, false);
	const blocks: CBlock[] = [];
	blocks.push(topBlock);
	return {
		name,
		returnDesc,
		returnsVoid,
		isNrvo: false,
		labels: 0,
		blocks,
		breakIdx: 0,
		withinLoop: 0,
		params: [],
		hoistedTemps: [],
		indirectParams: [],
		indirectItemModules: [],
		indirectItems: [],
		nestedTryStmts: [],
		beforeRetNeeded: false,
		resultSlot: "",
		suppressRaiseCheck: false,
		sigConflicts: [],
		localItemModules: [],
		localItems: [],
		localSymNames: [],
		localNameMap: [],
		reemitting: false,
	};
}

export function setLocalSymName(p: CProc, sym: Readonly<Symbol>, name: string): void {
	requireItem(p, sym);
	for (let i = 0; i < p.localItems.length; i += 1) {
		if (p.localItems[i] == sym.item && p.localItemModules[i] == sym.itemModule) {
			p.localSymNames[i] = name;
			return;
		}
	}
	p.localItemModules.push(sym.itemModule);
	p.localItems.push(sym.item);
	p.localSymNames.push(name);
}

export function lookupLocalSymName(p: Readonly<CProc>, sym: Readonly<Symbol | null>): string {
	if (p == null || sym == null) return "";
	for (let i = p.localItems.length - 1; i >= 0; i -= 1) {
		if (p.localItems[i] == sym.item && p.localItemModules[i] == sym.itemModule) return p.localSymNames[i];
	}
	return "";
}

// Reference parity (fillLocalName): assign a unique C name for a local.
// Uses per-name conflict counter: first `result` → `result_1_`, second → `result_2_`.
// Temps ($ prefix) keep original name (already unique from freshTemp).
export function fillLocalName(p: CProc, mangledName: string, isTemp: boolean): string {
	if (p == null) return mangledName;
	// Find or create counter for this name
	let counter = 0;
	let found = false;
	let i = 0;
	while (i < p.sigConflicts.length) {
		if (p.sigConflicts[i] == mangledName) {
			counter = parseInt(p.sigConflicts[i + 1]) as int32;
			counter = counter + 1;
			p.sigConflicts[i + 1] = counter.toString();
			found = true;
			i = p.sigConflicts.length;
		}
		i = i + 2;
	}
	if (!found) {
		counter = 1;
		p.sigConflicts.push(mangledName);
		p.sigConflicts.push("1");
	}
	// Temps: suffix only on conflict (readability). User vars: always suffix.
	let result = "";
	if (isTemp) {
		result = counter > 1 ? `${mangledName}_${counter}` : mangledName;
	} else {
		result = `${mangledName}_${counter}_`;
	}
	while (result != mangledName && conflictCount(p, result) > 0) {
		scopeMangledParam(p, mangledName);
		counter = counter + 1;
		result = isTemp ? `${mangledName}_${counter}` : `${mangledName}_${counter}_`;
	}
	if (result != mangledName) scopeMangledParam(p, result);
	// Record mapping so DRC-generated identifiers (without resolvedSym) can resolve the name
	if (result != mangledName) {
		p.localNameMap.push(mangledName);
		p.localNameMap.push(result);
	}
	return result;
}

// Look up unique local name for DRC-generated identifiers without resolvedSym.
export function lookupLocalName(p: CProc, mangledName: string): string {
	if (p == null) return "";
	let i = p.localNameMap.length;
	// Search backwards — last mapping wins (handles re-declarations in nested scopes)
	while (i > 0) {
		i = i - 2;
		if (p.localNameMap[i] == mangledName) return p.localNameMap[i + 1];
	}
	return "";
}

// Reference parity (scopeMangledParam): register parameter names so VarDecls
// with the same name get unique suffixes.
export function scopeMangledParam(p: CProc, mangledName: string): void {
	if (p == null) return;
	let i = 0;
	while (i < p.sigConflicts.length) {
		if (p.sigConflicts[i] == mangledName) {
			const c = parseInt(p.sigConflicts[i + 1]);
			p.sigConflicts[i + 1] = (c + 1).toString();
			return;
		}
		i = i + 2;
	}
	p.sigConflicts.push(mangledName);
	p.sigConflicts.push("1");
}

function conflictCount(p: CProc, name: string): int32 {
	for (let i = 0; i < p.sigConflicts.length; i += 2) {
		if (p.sigConflicts[i] == name) return parseInt(p.sigConflicts[i + 1]) as int32;
	}
	return 0;
}

// Current block — top of the block stack (Implementation parity)
export function currBlock(p: CProc): CBlock {
	return p.blocks[p.blocks.length - 1];
}

// ===== Direct Emit Functions =====
// Builder is a value type — accessor functions return copies.
// These functions write DIRECTLY through p.blocks[idx] to avoid copies.

// Emit to current block's stmts
export function emitStmts(p: CProc, s: string): void {
	const idx = p.blocks.length - 1;
	p.blocks[idx].stmts.parts.push(s);
}

// Emit line to current block's stmts (with indent + newline)
export function emitStmtsLine(p: CProc, s: string): void {
	const idx = p.blocks.length - 1;
	for (let i = 0; i < p.blocks[idx].stmts.indent; i += 1) {
		p.blocks[idx].stmts.parts.push("  ");
	}
	p.blocks[idx].stmts.parts.push(s);
	p.blocks[idx].stmts.parts.push("\n");
}

// Emit newline to current block's stmts
export function emitStmtsNl(p: CProc): void {
	const idx = p.blocks.length - 1;
	p.blocks[idx].stmts.parts.push("\n");
}

// Get/set indent level of current block's stmts
export function getStmtsIndent(p: CProc): number {
	return p.blocks[p.blocks.length - 1].stmts.indent;
}

export function setStmtsIndent(p: CProc, indent: number): void {
	p.blocks[p.blocks.length - 1].stmts.indent = indent;
}

export function emitProcLocalsLine(p: CProc, s: string): void {
	p.blocks[0].locals.parts.push(s);
	p.blocks[0].locals.parts.push("\n");
}

// Read proc-level stmts content (block[0])
export function readProcStmts(p: CProc): string {
	return p.blocks[0].stmts.parts.join("");
}

// Read proc-level locals content (block[0])
export function readProcLocals(p: CProc): string {
	return p.blocks[0].locals.parts.join("");
}

// Where a raise inside `p` jumps: the nearest enclosing try, else the BeforeRet_ epilogue.
export function raiseTarget(p: CProc): string {
	if (p.nestedTryStmts.length == 0) {
		p.beforeRetNeeded = true;
		return "BeforeRet_";
	}
	return p.nestedTryStmts[p.nestedTryStmts.length - 1].label;
}

// Single funnel for ordinary proc bodies (reference genProcAux parity): drain
// locals + stmts, then pair the beforeRetNeeded flag with its BeforeRet_ label.
// Every ordinary-proc emission site MUST go through here — bypassing it emits a
// `goto BeforeRet_` with no landing label.
export function emitProcBody(p: CProc, procs: Builder): void {
	const locals = readProcLocals(p);
	if (locals.length > 0) add(procs, locals);
	const stmts = readProcStmts(p);
	if (stmts.length > 0) add(procs, stmts);
	if (p.beforeRetNeeded) {
		addLine(procs, "  BeforeRet_: ;");
	}
}

// Clear proc buffers after flushing — used for shared initProc across top-level stmts
export function clearProcBuffers(p: CProc): void {
	p.blocks[0].locals.parts = [];
	p.blocks[0].stmts.parts = [];
}

// Push/pop blocks
export function pushBlock(p: CProc, isLoop: boolean): void {
	p.labels += 1;
	const block = createBlock(p.labels, isLoop);
	block.nestedTryDepth = p.nestedTryStmts.length;
	p.blocks.push(block);
	if (isLoop) p.withinLoop += 1;
}

export function popBlock(p: CProc): CBlock {
	const idx = p.blocks.length - 1;
	const block = p.blocks[idx];
	p.blocks.pop();
	if (block.isLoop) p.withinLoop -= 1;
	// Merge block's sections into parent's stmts — splice arrays (no joining).
	// Push through the field chain, NOT a local alias: under value-array
	// semantics `const parentParts = ...stmts.parts` copies {len, p}; growth
	// reallocs through the copy and the parent's field keeps the freed buffer
	// (reference-array semantics hide this — native msc read the stale pointer
	// on the very next emit). Same disease as hashSetEnlarge.
	const parentIdx = p.blocks.length - 1;
	for (const s of block.locals.parts) p.blocks[parentIdx].stmts.parts.push(s);
	for (const s of block.init.parts) p.blocks[parentIdx].stmts.parts.push(s);
	for (const s of block.stmts.parts) p.blocks[parentIdx].stmts.parts.push(s);
	// Return a placeholder (callers rarely use the return value)
	return p.blocks[parentIdx];
}

// ===== getTemp — allocate a temporary (Implementation parity) =====
// Declares in proc-level locals, returns a CLoc with the temp name.

export function getTemp(p: CProc, cType: string): CLoc {
	p.labels += 1;
	const name = `T${p.labels}_`;
	emitProcLocalsLine(p, `${cType} ${name};`);
	const loc = initLoc(CLocKind.Temp, CStorageLoc.Stack);
	loc.snippet = name;
	return loc;
}

// ===== TypeCache — cached type mappings =====

export class TypeCache {
	entries: HashMap<string, string> = new HashMap<string, string>();
}

export function createTypeCache(): TypeCache {
	return new TypeCache();
}

export function typeCacheGet(cache: TypeCache, key: string): string {
	return cache.entries.get(key) ?? "";
}

export function typeCacheSet(cache: TypeCache, key: string, cTypeName: string): void {
	cache.entries.set(key, cTypeName);
}

export function typeCacheHas(cache: TypeCache, key: string): boolean {
	return cache.entries.has(key);
}

// ===== StringPoolEntry — interned string literals =====

export class StringPoolEntry {
	value: string;
	cName: string;    // e.g., "TMP_STR_1"
}

export class StringPool {
	entries: StringPoolEntry[] = [];
	cNames: HashMap<string, string> = new HashMap<string, string>();
}

export function createStringPool(): StringPool {
	return new StringPool();
}

// Intern a string — returns C name. Deduplicates.
export function internString(pool: StringPool, value: string): string {
	const known = pool.cNames.get(value);
	if (known != null) return known;
	const cName = `TMP_STR_${pool.entries.length + 1}`;
	pool.cNames.set(value, cName);
	pool.entries.push({ value, cName });
	return cName;
}

// ===== NameSet — tracks already-declared names =====

export type NameSet = HashSet<string>;

export function createNameSet(): NameSet {
	return new HashSet<string>();
}

export function nameSetHas(ns: NameSet, name: string): boolean {
	return ns.has(name);
}

export function nameSetAdd(ns: NameSet, name: string): void {
	ns.add(name);
}

// ===== AliveSet — global DCE reachability (Standard reference parity) =====

export enum TypeInfoKind {
	Object,
	RefArrayCell,
	ArcCell,
}

export class CTypeInfoDemand {
	kind: TypeInfoKind;
	subject: Type;
	key: string;
	owner: string;
	cName: string = "";
	destroy: Symbol | null;
	trace: Symbol | null = null;
	baseKey: string = "";
	custody: Symbol | null = null;
	finalize: Symbol | null = null;
	release: Symbol | null = null;
	reach: Symbol | null = null;
}

export class AliveSet {
	computed: boolean;       // reachability ran: what it did not mark is dead, even when nothing was marked by name
	_modules: HashSet<string>;   // O(1) module-level lookup
	_syms: HashSet<Symbol>;
	keyedSyms: Symbol[] | null;   // the alive symbols whose aliveness is more than their module's, as the reach rows record them
	typeInfos: CTypeInfoDemand[];
	typeInfoKeys: HashSet<string>;
	foreignOps: HashMap<Symbol, string[]>;
	compileTimeReaches: string[];
}

export function createAliveSet(): AliveSet {
	return {
		computed: false, _modules: new HashSet<string>(), _syms: new HashSet<Symbol>(), keyedSyms: null,
		typeInfos: [], typeInfoKeys: new HashSet<string>(), foreignOps: new HashMap<Symbol, string[]>(),
		compileTimeReaches: [],
	};
}

export function aliveSetAddSym(aliveSet: AliveSet, sym: Symbol): void {
	aliveSet._syms.add(sym);
}

export function aliveSetHasSym(aliveSet: Readonly<AliveSet>, sym: Symbol): boolean {
	return aliveSet._syms.has(sym);
}

export function aliveSetHasDecl(aliveSet: Readonly<AliveSet>, sym: Readonly<Symbol | null>, declName: string): boolean {
	if (sym == null) throw new Error(`internal: declaration '${declName}' has no symbol, so its aliveness is unknown`);
	return aliveSet._syms.has(sym);
}

export function aliveSetAddModule(aliveSet: AliveSet, modulePath: string): void {
	aliveSet._modules.add(modulePath);
}

export function aliveSetImportsC(aliveSet: AliveSet, cName: string): boolean {
	for (const sym of aliveSet._syms) {
		if (hasFlag(sym, SymbolFlag.ImportC) && sym.nativeName == cName) return true;
	}
	return false;
}

export function aliveSetHasModule(aliveSet: Readonly<AliveSet>, modulePath: string): boolean {
	if (!aliveSet.computed) return true;
	return aliveSet._modules.has(modulePath);
}

export function aliveSetModuleCount(aliveSet: Readonly<AliveSet>): int32 {
	return aliveSet._modules.size;
}

export class CEmissionFacts {
	genericOwners: HashMap<string, string> = new HashMap<string, string>();
	genericOwnedByHome: HashSet<string> = new HashSet<string>();
	hcrCoreUnits: HashSet<string> = new HashSet<string>();
	typeInfos: HashMap<string, CTypeInfoDemand> = new HashMap<string, CTypeInfoDemand>();
	typeInfoOrder: CTypeInfoDemand[] = [];
	hcrModules: HashMap<string, string> = new HashMap<string, string>();
	hcrBoundNames: HashSet<string> = new HashSet<string>();
	hcrTypeInfoOwners: HashMap<string, string> = new HashMap<string, string>();
	trace: string = "";
	writes: string[] | null = null;
	dispatchOverrides: HashMap<Symbol, Symbol[]> | null = null;
	moduleNameRoots: ModuleNameRoots | null = null;
	hookOps: HashMap<string, Symbol> | null = null;
	hookHomes: HashMap<string, string> | null = null;
	emitEverywhere: boolean = false;
	opRanks: HashMap<string, int32> | null = null;
	placedInstances: HashMap<Symbol, Symbol> | null = null;
	inlineDecls: HashMap<Symbol, Node> = new HashMap<Symbol, Node>();
	inlineHeld: HashSet<Symbol> = new HashSet<Symbol>();
	exportedCNames: HashMap<string, Symbol> = new HashMap<string, Symbol>();
	exportedCNameClashes: HashSet<string> = new HashSet<string>();
	inlineDigests: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	preludeUnlowered: boolean = false;
	headerIncludes: HashMap<string, string[]> | null = null;
	trimPaths: boolean = false;
}

function noteFactWrite(facts: CEmissionFacts, write: string): void {
	if (facts.writes != null) facts.writes.push(write);
}

// A module's claim on a shared name is recorded whether or not it wins, so the claim rows of its unit do not depend
// on which modules prepared first; the owner is the best claimant in `claimBeats` order, whatever the arrival order.
export function factClaimGeneric(facts: CEmissionFacts, name: string, claimant: string, home: boolean, hook: boolean = false): void {
	noteFactWrite(facts, `q\t${name}\t${claimant}\t${home ? "h" : "n"}\t${hook ? "k" : "f"}`);
	if (!genericClaimWins(facts, name, claimant, home, hook)) return;
	facts.genericOwners.set(name, claimant);
	if (home) facts.genericOwnedByHome.add(name);
	else facts.genericOwnedByHome.delete(name);
}

// A strict total order on the claimants of one name: a home before a user, an HCR core module before an image, a hook's
// home, the earlier of two ranked modules, then the smaller rooted key. A claimant set has one best element whatever order it arrives in.
function claimBeats(facts: Readonly<CEmissionFacts>, name: string, hook: boolean, claimant: string, home: boolean, prev: string, prevHome: boolean): boolean {
	if (home != prevHome) return home;
	const core = facts.hcrCoreUnits.has(claimant);
	if (core != facts.hcrCoreUnits.has(prev)) return core;
	const homes = facts.hookHomes;
	if (hook && homes != null && homes.has(name)) {
		const hookHome = homes.readonlyGet(name)!;
		if (claimant == hookHome) return true;
		if (prev == hookHome) return false;
	}
	const ranks = facts.opRanks;
	if (hook && ranks != null && (ranks.has(claimant) || ranks.has(prev))) {
		if (ranks.has(claimant) != ranks.has(prev)) return ranks.has(claimant);
		return ranks.readonlyGet(claimant)! < ranks.readonlyGet(prev)!;
	}
	const roots = facts.moduleNameRoots;
	if (roots == null) throw new Error(`internal: generic instance '${name}' is claimed before the build's module roots are set`);
	return rootedModuleKey(roots, claimant) < rootedModuleKey(roots, prev);
}

export function genericClaimWins(facts: Readonly<CEmissionFacts>, name: string, claimant: string, home: boolean, hook: boolean = false): boolean {
	const prev = facts.genericOwners.readonlyGet(name);
	if (prev == null) return true;
	return claimBeats(facts, name, hook, claimant, home, prev, facts.genericOwnedByHome.has(name));
}

export function factCoreUnit(facts: CEmissionFacts, modulePath: string): void {
	facts.hcrCoreUnits.add(modulePath);
	noteFactWrite(facts, `c\t${modulePath}`);
}

export function replayFactWrites(facts: CEmissionFacts, writes: string[]): void {
	for (const write of writes) {
		const fields = write.split("\t");
		if (fields[0] == "q") factClaimGeneric(facts, fields[1], fields[2], fields[3] == "h", fields[4] == "k");
		else if (fields[0] == "c") factCoreUnit(facts, fields[1]);
	}
}

// What the build's emission keys on: the owners of the shared names and the core units, which no module's own facts hold.
export function sealEmissionTrace(facts: CEmissionFacts): void {
	const rows: string[] = [];
	for (const [name, owner] of facts.genericOwners) rows.push(`g\t${name}\t${owner}\t${facts.genericOwnedByHome.has(name) ? "h" : "n"}`);
	for (const path of facts.hcrCoreUnits) rows.push(`c\t${path}`);
	rows.sort();
	const joined = rows.join("\n");
	facts.trace = `${hashToHex(djb2(joined))}${hashToHex(fingerprint(joined))}`;
}

function aliveSymKey(sym: Readonly<Symbol>): string {
	return `${sym.modulePath}:${sym.name}#${sym.disamb}.${sym.overloadIdx}`;
}

export function aliveSetFingerprint(aliveSet: AliveSet): string {
	const entries: string[] = [];
	aliveSet._modules.forEach((modulePath: string): void => { entries.push(`m:${modulePath}`); });
	const keyed = aliveSet.keyedSyms;
	if (keyed != null) for (const sym of keyed) entries.push(aliveSymKey(sym));
	else aliveSet._syms.forEach((sym: Symbol): void => { entries.push(aliveSymKey(sym)); });
	entries.sort();
	for (const info of aliveSet.typeInfos) {
		entries.push(`t\t${info.key}\t${info.owner}\t${info.destroy != null ? aliveSymKey(info.destroy) : ""}\t${info.trace != null ? aliveSymKey(info.trace) : ""}\t${info.baseKey}\t${info.custody != null ? aliveSymKey(info.custody) : ""}\t${info.finalize != null ? aliveSymKey(info.finalize) : ""}\t${info.release != null ? aliveSymKey(info.release) : ""}\t${info.reach != null ? aliveSymKey(info.reach) : ""}`);
	}
	const joined = entries.join("\n");
	return `${hashToHex(djb2(joined))}${hashToHex(fingerprint(joined))}:${entries.length}:${aliveSet.computed}`;
}

export interface DeferredStructDef {
	blocker: string;
	def: string;
}

export interface DeferredElement {
	elem: Cursor<Readonly<Type>>;
	contentName: string;
}

// ===== CGen — module-level state (Standard reference parity) =====

export class CGen {
	emissionFacts: Cursor<Readonly<CEmissionFacts>>;
	preparationFacts: Cursor<CEmissionFacts> | null;
	errors: CheckerError[];
	preparingDeclarations: boolean;
	emittedInstances: HashSet<string>;
	cellTypeInfos: string[];
	cellTypeInfosEmitted: boolean;
	sections: Builder[];       // CSection enum-indexed (11 sections)
	currentProc: CProc | null;        // active proc being generated
	typeCache: TypeCache;      // fully-emitted types
	forwTypeCache: TypeCache;  // forward-declared types
	stringPool: StringPool;    // interned string literals
	declaredProcs: NameSet;    // prevents duplicate prototypes
	declaredThings: NameSet;   // prevents duplicate declarations
	includes: string[];
	checkerCtx: Cursor<Readonly<CheckerContext>>;
	target: TargetInfo;
	modulePath: string;        // source file path (for module-qualified init names)
	labels: number;            // module-scope unique counter
	initProc: CProc;           // shared CProc for Init000 (persistent temp counter)
	deinitProc: CProc;
	aliveSet: Cursor<Readonly<AliveSet>>;        // global DCE reachability set (empty = no filtering)
	isTestBuild: boolean;      // true when compiling via cmdTest (assert = non-fatal)
	isHcr: boolean;            // true when --hcr (fixed Init000 names for dlsym)
	testEntries: TestEntry[];  // collected test wrapper functions (test builds only)
	nextTestId: number;        // unique ID for test wrapper function names
	lastLineLine: number;      // #line dedup: last emitted line number
	lastLineFile: string;      // #line dedup: last emitted file path
	declaredGlobals: NameSet;  // module-local globals (for extern detection)
	typesBeingDefined: string[];
	unionsInProgress: string[];
	deferredStructs: DeferredStructDef[];
	inlineCopies: Cursor<Readonly<Symbol>>[];
	deferredElements: DeferredElement[];
	readsOn: boolean;          // MSC_LOWER_READS or MSC_LOWER_EMITTED: record what this module's text reads of other modules
	emitReads: HashSet<string>;
}

export interface TestEntry {
	name: string;       // test display name (from test "name" { ... })
	funcName: string;   // C function name (__ms_test_0, __ms_test_1, ...)
}

export function createCGen(ctx: Readonly<CheckerContext>, modulePath: string, aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>): CGen {
	const sections: Builder[] = [];
	for (let i = 0; i < 11; i += 1) {
		const b = createBuilder();
		sections.push(b);
	}
	return {
		sections,
		emissionFacts: facts,
		preparationFacts: null,
		errors: [],
		preparingDeclarations: false,
		emittedInstances: new HashSet<string>(),
		cellTypeInfos: [],
		cellTypeInfosEmitted: false,
		currentProc: null,
		typeCache: createTypeCache(),
		forwTypeCache: createTypeCache(),
		stringPool: createStringPool(),
		declaredProcs: createNameSet(),
		declaredThings: createNameSet(),
		includes: [],
		checkerCtx: ctx,
		target: ctx != null ? ctx.targetInfo : hostTargetInfo(),
		modulePath,
		labels: 0,
		initProc: createProc("__init000"),
		deinitProc: createProc("__deinit000"),
		aliveSet,
		isTestBuild: false,
		isHcr: false,
		testEntries: [],
		nextTestId: 0,
		lastLineLine: 0,
		lastLineFile: "",
		declaredGlobals: createNameSet(),
		typesBeingDefined: [],
		unionsInProgress: [],
		deferredStructs: [],
		inlineCopies: [],
		deferredElements: [],
		readsOn: emitReadsOn(),
		emitReads: new HashSet<string>(),
	};
}

const EMIT_STORE_ON: boolean = env.get("MSC_LOWER_EMITTED") == "1";

export function emitStoreOn(): boolean {
	return EMIT_STORE_ON;
}

// Emission records its reads for the oracle and for the emitted records a store writes.
export function emitReadsOn(): boolean {
	return EMIT_STORE_ON || emitOracleOn();
}

// One fact of another module (`producer`) or of the whole program (`producer` "") that this module's C text depends on; callers test `g.readsOn` before building the digest.
export function noteEmitRead(g: CGen, producer: string, kind: string, key: string, digest: string): void {
	if (!g.readsOn || producer == g.modulePath) return;
	g.emitReads.add(`${kind}\t${key}\t${digest}`);
}

export function emitReadRows(g: CGen): string[] {
	const rows: string[] = [];
	for (const row of g.emitReads) rows.push(row);
	rows.sort();
	return rows;
}


export function addCGenError(g: CGen, message: string, line: int32, column: int32): void {
	g.errors.push({ message, line, column, endLine: 0, endColumn: 0, fatal: false, severity: Severity.Error, tags: 0 });
}

export function addUnloweredError(g: CGen, p: CProc | null, node: Readonly<Node>): void {
	const line = node.location.line;
	const column = node.location.column;
	const proc = p != null && p.name != "" ? p.name : "<toplevel>";
	addCGenError(g, `internal: ${node.kind} reached C codegen unlowered at ${line}:${column} in proc ${proc}`, line, column);
}

// Section accessor by enum index
export function sec(g: CGen, s: CSection): Builder {
	return g.sections[s];
}

// Module-level temp name
export function moduleTemp(g: CGen): string {
	g.labels += 1;
	return `TM${g.labels}_`;
}

// Emit #line directive for source mapping (Standard reference parity: line instrumentation)
// Only emits when line or file changes to avoid bloat.
//
// Windows paths like `C:\Users\foo\bar.ms` embedded in a C string literal cause
// `\U`, `\f`, `\b` etc. to be parsed as escape sequences. Normalize `\` → `/`
// at this boundary (same normalization matchesGlob and cwd handling apply) —
// Windows accepts either separator and the C preprocessor
// is happy with forward slashes in #line paths.
export function emitLineDir(g: CGen, p: CProc, node: Readonly<Node>): void {
	if (node == null) return;
	const loc = node.location;
	if (loc.line <= 0) return;
	if (loc.line == g.lastLineLine && g.modulePath == g.lastLineFile) return;
	g.lastLineLine = loc.line;
	g.lastLineFile = g.modulePath;
	const safePath = lineDirPath(g).replaceAll("\\", "/");
	emitStmts(p, `\n#line ${loc.line} "${safePath}"\n`);
}

function lineDirPath(g: CGen): string {
	if (!g.emissionFacts.trimPaths) return g.modulePath;
	const rooted = rootModulePath(g.modulePath, g.emissionFacts.moduleNameRoots!);
	if (rooted.mark == "S") return `msc/${rooted.path}`;
	if (rooted.mark == "P") return `pkg/${rooted.path}`;
	return rooted.path;
}

// ===== Final Assembly — concatenate all sections =====

export function assembleOutput(g: CGen): string {
	let result = "";
	let needsSep = false;
	for (let i = 0; i < g.sections.length; i += 1) {
		const content = extract(g.sections[i]);
		if (content.length > 0) {
			if (needsSep) result = result + "\n";
			result = result + content;
			needsSep = true;
		}
	}
	return result;
}

// ===== Header Include Emission =====
// Moved from forward.ms to break circular import: types.ms ↔ forward.ms.
// Only depends on CGen/CSection/Symbol — no type-mapping logic.

export function useHeader(g: CGen, sym: Readonly<Symbol>): void {
	if (sym == null || sym.headerPath == "") return;
	emitIncludeDirectives(g, sym.headerPath);
}

export function emitIncludeDirectives(g: CGen, directives: string): void {
	let start = 0;
	for (let pos = 0; pos < directives.length; pos += 1) {
		if (directives.charAt(pos) == "\n") {
			const header = directives.slice(start, pos);
			if (header.length > 0) {
				emitOneInclude(g, header);
			}
			start = pos + 1;
		}
	}
	if (start < directives.length) {
		const header = directives.slice(start, directives.length);
		if (header.length > 0) {
			emitOneInclude(g, header);
		}
	}
}

function emitOneInclude(g: CGen, header: string): void {
	if (nameSetHas(g.declaredThings, "inc:" + header)) return;
	nameSetAdd(g.declaredThings, "inc:" + header);
	g.includes.push(header);
}

// A header another included header already includes is not included again: a header without
// an include guard would declare everything twice.
export function emitIncludes(g: CGen, facts: Readonly<CEmissionFacts>): void {
	for (const header of g.includes) {
		if (g.readsOn) noteEmitRead(g, "", "headerIncludes", header, headerIncludes(facts.headerIncludes!, header).join(","));
		let covered = false;
		for (const other of g.includes) {
			if (other != header && headerIncludes(facts.headerIncludes!, other).includes(header) && !headerIncludes(facts.headerIncludes!, header).includes(other)) covered = true;
		}
		if (!covered) addLine(sec(g, CSection.Headers), `#include "${header}"`);
	}
	g.includes = [];
}

// windows.h defines `near` and `far` empty and GNU-mode compilers predefine `linux`, `unix`
// and `i386`: undefine them after the module's last #include, never before it.
export function undefPlatformMacros(g: CGen): void {
	for (const name of ["LANGUAGE_C", "MIPSEB", "MIPSEL", "PPC", "R3000", "R4000", "i386", "linux", "mips", "near", "far", "powerpc", "unix"]) addLine(sec(g, CSection.Headers), `#undef ${name}`);
}

// ===== Tests =====
function claimedOwner(claims: { path: string, home: boolean }[], core: string[]): string {
	const facts = new CEmissionFacts();
	facts.moduleNameRoots = { compiler: "/opt/msc", packages: "/cache/extracted", project: "/work/app", uniqueNames: new HashMap<string, string>() };
	for (const path of core) factCoreUnit(facts, path);
	for (const claim of claims) factClaimGeneric(facts, "box_int32", claim.path, claim.home);
	return facts.genericOwners.get("box_int32") ?? "";
}

test "a generic instance two homes mint goes to the smallest module whichever prepares first" {
	const a = { path: "/work/app/a.ms", home: true };
	const b = { path: "/work/app/b.ms", home: true };
	assert claimedOwner([a, b], []) == "/work/app/a.ms";
	assert claimedOwner([b, a], []) == "/work/app/a.ms";
}

test "a home claim takes an instance from a module that only uses it, and a user never takes it back" {
	const user = { path: "/work/app/a.ms", home: false };
	const home = { path: "/work/app/z.ms", home: true };
	assert claimedOwner([user, home], []) == "/work/app/z.ms";
	assert claimedOwner([home, user], []) == "/work/app/z.ms";
}

test "two modules that only use an instance leave it to the smaller one whichever prepares first" {
	const a = { path: "/work/app/a.ms", home: false };
	const b = { path: "/work/app/b.ms", home: false };
	assert claimedOwner([a, b], []) == "/work/app/a.ms";
	assert claimedOwner([b, a], []) == "/work/app/a.ms";
}

test "an HCR core module owns an instance an image also mints, even when the image sorts first" {
	const image = { path: "/work/app/a.ms", home: true };
	const core = { path: "/work/app/z.ms", home: true };
	assert claimedOwner([core, image], ["/work/app/z.ms"]) == "/work/app/z.ms";
	assert claimedOwner([image, core], ["/work/app/z.ms"]) == "/work/app/z.ms";
}

test "a replayed claim keeps whether its owner was the home" {
	const facts = new CEmissionFacts();
	facts.moduleNameRoots = { compiler: "/opt/msc", packages: "/cache/extracted", project: "/work/app", uniqueNames: new HashMap<string, string>() };
	facts.writes = [];
	factClaimGeneric(facts, "box_int32", "/work/app/a.ms", false);
	const replayed = new CEmissionFacts();
	replayed.moduleNameRoots = facts.moduleNameRoots;
	replayFactWrites(replayed, facts.writes!);
	assert genericClaimWins(replayed, "box_int32", "/work/app/z.ms", true);
}

test "add and extract" {
	const b = createBuilder();
	add(b, "hello");
	add(b, " world");
	assert extract(b) == "hello world";
}

test "addLine with indent" {
	const b = createBuilder();
	b.indent = 1;
	addLine(b, "int x;");
	assert extract(b) == "  int x;\n";
}

test "addLine no indent" {
	const b = createBuilder();
	addLine(b, "int x;");
	assert extract(b) == "int x;\n";
}

test "noLoc" {
	const loc = noLoc();
	assert loc.kind == CLocKind.None;
	assert loc.snippet == "";
}

test "initLoc" {
	const loc = initLoc(CLocKind.Temp, CStorageLoc.Stack);
	loc.snippet = "T1_";
	assert rdLoc(loc) == "T1_";
	assert addrLoc(loc) == "(&T1_)";
}

test "rdLoc indirect" {
	const loc = initLoc(CLocKind.Param, CStorageLoc.Stack);
	loc.snippet = "p";
	loc.isIndirect = true;
	assert rdLoc(loc) == "(*p)";
	assert addrLoc(loc) == "p";
}

test "create proc" {
	const p = createProc("test_fn");
	assert p.name == "test_fn";
	assert p.labels == 0;
	assert p.blocks.length == 1;
}

test "a frame keys its locals by item, so two same-named locals keep their own names" {
	const p = createProc("test_fn");
	const outer = makeSymbol("x", SymbolKind.Variable, null, false);
	const inner = makeSymbol("x", SymbolKind.Variable, null, false);
	outer.itemModule = 2; outer.item = 7;
	inner.itemModule = 2; inner.item = 8;
	setLocalSymName(p, outer, "x");
	setLocalSymName(p, inner, "x_1");
	addIndirectSym(p, inner);
	assert lookupLocalSymName(p, outer) == "x" && lookupLocalSymName(p, inner) == "x_1";
	assert !isIndirectRef(p, outer, "x") && isIndirectRef(p, inner, "x_1");
}

test "a local without an item is an internal error naming it and its frame" {
	const p = createProc("test_fn");
	const bare = makeSymbol("tmp", SymbolKind.Variable, null, false);
	let refused = "";
	try {
		setLocalSymName(p, bare, "tmp");
	} catch (e) {
		refused = (e as Error).message;
	}
	assert refused.includes("internal:") && refused.includes("'tmp' of 'test_fn'"), refused;
}

test "getTemp" {
	const p = createProc("test_fn");
	const t1 = getTemp(p, "int32_t");
	assert t1.snippet == "T1_";
	assert t1.kind == CLocKind.Temp;
	const t2 = getTemp(p, "double");
	assert t2.snippet == "T2_";
	const locals = readProcLocals(p);
	assert locals == "int32_t T1_;\ndouble T2_;\n";
}

test "push and pop block" {
	const p = createProc("test_fn");
	pushBlock(p, true);
	assert p.blocks.length == 2;
	assert p.withinLoop == 1;
	emitStmts(p, "x = 1;");
	popBlock(p);
	assert p.blocks.length == 1;
	assert p.withinLoop == 0;
	const stmts = readProcStmts(p);
	assert stmts == "x = 1;";
}

test "nested blocks" {
	const p = createProc("test_fn");
	emitStmts(p, "outer;\n");
	pushBlock(p, false);
	emitStmts(p, "inner;\n");
	popBlock(p);
	emitStmts(p, "after;\n");
	const stmts = readProcStmts(p);
	assert stmts == "outer;\ninner;\nafter;\n";
}

test "get miss" {
	const cache = createTypeCache();
	assert typeCacheGet(cache, "Foo") == "";
}

test "set and get" {
	const cache = createTypeCache();
	typeCacheSet(cache, "number", "double");
	assert typeCacheGet(cache, "number") == "double";
}

test "overwrite" {
	const cache = createTypeCache();
	typeCacheSet(cache, "x", "int");
	typeCacheSet(cache, "x", "int32_t");
	assert typeCacheGet(cache, "x") == "int32_t";
}

test "has" {
	const cache = createTypeCache();
	assert !typeCacheHas(cache, "x");
	typeCacheSet(cache, "x", "int");
	assert typeCacheHas(cache, "x");
}

test "intern new string" {
	const pool = createStringPool();
	const name = internString(pool, "hello");
	assert name == "TMP_STR_1";
}

test "deduplicate" {
	const pool = createStringPool();
	const n1 = internString(pool, "hello");
	const n2 = internString(pool, "hello");
	assert n1 == n2;
	assert pool.entries.length == 1;
}

test "different strings get different names" {
	const pool = createStringPool();
	const n1 = internString(pool, "hello");
	const n2 = internString(pool, "world");
	assert n1 == "TMP_STR_1";
	assert n2 == "TMP_STR_2";
	assert pool.entries.length == 2;
}

test "empty set" {
	const ns = createNameSet();
	assert !nameSetHas(ns, "x");
}

test "add and check" {
	const ns = createNameSet();
	nameSetAdd(ns, "foo");
	assert nameSetHas(ns, "foo");
	assert !nameSetHas(ns, "bar");
}

test "no duplicates" {
	const ns = createNameSet();
	nameSetAdd(ns, "foo");
	nameSetAdd(ns, "foo");
	assert ns.size == 1;
}

test "create with 11 sections" {
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "test", alive, facts);
	assert g.sections.length == 11;
}

test "section accessor" {
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "test", alive, facts);
	add(sec(g, CSection.Headers), "#include <stdint.h>\n");
	add(sec(g, CSection.Procs), "void foo() {}\n");
	assert extract(sec(g, CSection.Headers)) == "#include <stdint.h>\n";
	assert extract(sec(g, CSection.Procs)) == "void foo() {}\n";
}

test "assembleOutput" {
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "test", alive, facts);
	add(sec(g, CSection.Headers), "#include <stdint.h>\n");
	add(sec(g, CSection.Procs), "void foo() {}\n");
	const output = assembleOutput(g);
	assert output == "#include <stdint.h>\n\nvoid foo() {}\n";
}

test "moduleTemp" {
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "test", alive, facts);
	const t1 = moduleTemp(g);
	const t2 = moduleTemp(g);
	assert t1 == "TM1_";
	assert t2 == "TM2_";
}

test "a type cache holds a key whose value is empty" {
	const cache = createTypeCache();
	typeCacheSet(cache, "void", "");
	assert typeCacheHas(cache, "void");
	assert !typeCacheHas(cache, "int");
	typeCacheSet(cache, "int", "int32_t");
	typeCacheSet(cache, "int", "int64_t");
	assert typeCacheGet(cache, "int") == "int64_t";
	assert typeCacheGet(cache, "missing") == "";
}

test "a string pool names each literal once and numbers them in first-use order" {
	const pool = createStringPool();
	assert internString(pool, "a") == "TMP_STR_1";
	assert internString(pool, "b") == "TMP_STR_2";
	assert internString(pool, "a") == "TMP_STR_1";
	assert internString(pool, "") == "TMP_STR_3";
	assert pool.entries.length == 3;
	assert pool.entries[2].value == "";
}
