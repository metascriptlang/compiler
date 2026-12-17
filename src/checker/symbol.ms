import { Node, NodeKind, NodeFlag, Symbol, SymbolFlag, SymbolKind, SymbolState, makeLoc, Type, TypeKind, BuiltinKind } from "../ast/node";
export { SymbolFlag } from "../ast/node";
import { noneType, noteHeldSymbol } from "./types";
import { IdentCache, createIdentCache, getIdentId, identName } from "./idents";
import { splitTopLevel } from "../utils/string";
import { ModuleNameRoots, buildModuleNameRoots, rootedModuleKey, setModuleNameRoots } from "../codegen/c/names";

// A bindSym identifier and a checked enum member cross the macro wire as their
// Symbol: the enum member's checked form is an identifier spelled with a mangled
// name that no scope declares, so it can only come back by symbol.
export function symbolCarried(node: Node): Symbol | null {
	const sym = node.resolvedSym;
	if (sym == null) return null;
	if (node.flags.has(NodeFlag.BoundSym)) return sym;
	if (node.kind == NodeKind.Identifier && sym.symbolKind == SymbolKind.EnumMember) return sym;
	return null;
}

// The lifted constructor's name. Read by reachability (DCE marking),
// methodToFunction (which creates it) and the C backend (call + proto sites) —
// they must agree exactly or the call resolves to nothing at link time.
export function initFnName(className: string): string {
	return className + "_init";
}

function classStructTypeOf(classSym: Symbol): Type {
	let t = classSym.symbolType;
	if (t == null) return null as unknown as Type;
	if (t.kind == TypeKind.Ref && t.typeReturn != null) t = t.typeReturn;
	return t;
}

function isClassBodyDecl(n: Node): boolean {
	if (n == null) return false;
	return n.kind == NodeKind.ClassDecl || n.kind == NodeKind.ActorDecl;
}

export function classDeclNodeOf(classSym: Symbol): Node {
	if (isClassBodyDecl(classSym.declNode)) return classSym.declNode;
	const t = classStructTypeOf(classSym);
	if (t == null || t.sym == null) return null as unknown as Node;
	if (isClassBodyDecl(t.sym.declNode)) return t.sym.declNode;
	return null as unknown as Node;
}

export function parentClassSymOf(classSym: Symbol): Symbol {
	const t = classStructTypeOf(classSym);
	if (t == null || t.typeExtra == null) return null as unknown as Symbol;
	let p = t.typeExtra;
	if (p.kind == TypeKind.Ref && p.typeReturn != null) p = p.typeReturn;
	if (p.kind == TypeKind.GenericInstance && p.typeExtra != null) p = p.typeExtra;
	if (p.kind == TypeKind.Ref && p.typeReturn != null) p = p.typeReturn;
	if (p.sym == null) return null as unknown as Symbol;
	return p.sym;
}

// Result<T, E> is now available globally via prelude.
// In self-hosted source, we use it directly.

// ===== Scope Kind =====

export enum ScopeKind {
	Global, Module, Function, Block, Class, Loop,
}

// ===== Symbol Flags (Standard reference implementation parity) =====

// Flag helpers
export function isTypeSymbol(sym: Readonly<Symbol>): boolean {
	const k = sym.symbolKind;
	return k == SymbolKind.Class || k == SymbolKind.Actor || k == SymbolKind.Struct || k == SymbolKind.Interface || k == SymbolKind.Enum || k == SymbolKind.TypeAlias;
}

export function isCTagSpelling(nativeName: string | null): boolean {
	return nativeName != null && (nativeName.startsWith("struct ") || nativeName.startsWith("union "));
}

export function hasFlag(sym: Readonly<Symbol>, flag: SymbolFlag): boolean {
	return sym.symFlags.has(flag);
}

export function enumMemberName(enumSym: Readonly<Symbol> | null, enumName: string, member: string): string {
	return enumSym != null && hasFlag(enumSym, SymbolFlag.ImportC) ? member : `${enumName}_${member}`;
}

export function setFlag(sym: Symbol, flag: SymbolFlag): void {
	sym.symFlags = sym.symFlags.incl(flag);
}

// SymbolFlag holds 64 members, the width of the bit set the row codec stores, so a local's "left unwritten"
// shares the bit of a class-only flag: a variable never meets the sites that read InheritsConstructor.
export const noInitFlag = SymbolFlag.InheritsConstructor;

// A routine never is a module const and a module const never is a routine, so the 64th-bit budget gives them
// one bit: on a Function it marks CompileTime as inferred from a vm-only callee, on a Variable or a static Property it is the const proof.
const inferredCompileTimeFlag = SymbolFlag.ImmutableModuleConst;

export function isDeclaredCompileTime(sym: Readonly<Symbol>): boolean {
	return sym.symbolKind == SymbolKind.Function && hasFlag(sym, SymbolFlag.CompileTime) && !hasFlag(sym, inferredCompileTimeFlag);
}

export function isInferredCompileTime(sym: Readonly<Symbol>): boolean {
	return sym.symbolKind == SymbolKind.Function && hasFlag(sym, SymbolFlag.CompileTime) && hasFlag(sym, inferredCompileTimeFlag);
}

export function markInferredCompileTime(sym: Symbol): void {
	if (sym.symbolKind != SymbolKind.Function) throw new Error(`internal: '${sym.name}' is not a function, so it cannot be inferred compile-time-only`);
	setFlag(sym, SymbolFlag.CompileTime);
	setFlag(sym, inferredCompileTimeFlag);
}

function carriesConstProof(sym: Readonly<Symbol>): boolean {
	return sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Property;
}

export function isFlaggedImmutableModuleConst(sym: Readonly<Symbol>): boolean {
	return carriesConstProof(sym) && hasFlag(sym, SymbolFlag.ImmutableModuleConst);
}

export function markImmutableModuleConst(sym: Symbol): void {
	if (!carriesConstProof(sym)) throw new Error(`internal: '${sym.name}' is not a variable or a static property, so it cannot be an immutable module const`);
	setFlag(sym, SymbolFlag.ImmutableModuleConst);
}

export function withLiveConstVerdict(live: Readonly<Symbol>, flags: BitSet<SymbolFlag>): BitSet<SymbolFlag> {
	if (!carriesConstProof(live)) return flags;
	return isFlaggedImmutableModuleConst(live) ? flags.incl(SymbolFlag.ImmutableModuleConst) : flags.excl(SymbolFlag.ImmutableModuleConst);
}

export function forgetImmutableModuleConst(sym: Symbol): void {
	if (carriesConstProof(sym)) sym.symFlags = sym.symFlags.excl(SymbolFlag.ImmutableModuleConst);
}

export enum RoutineFlag {
	Async,
	Generator,
	ChecksOff,
	Extern,
	Overload,
	Template,
	Generic,
	Override,
	Inline,
	NoInline,
	Weak,
	ImplicitDerivedConstructor,
}

const decodedRoutineFlags: HashMap<string, BitSet<RoutineFlag>> = new HashMap<string, BitSet<RoutineFlag>>();
const decodedRoutineFlagLog: string[] = [];

export function routineFlagMark(): int32 {
	return decodedRoutineFlagLog.length as int32;
}

export function routineFlagKeysFrom(mark: int32): string[] {
	return decodedRoutineFlagLog.slice(mark);
}

const builtinKindsByName: HashMap<string, BuiltinKind> = new HashMap<string, BuiltinKind>();

export function builtinKindNamed(name: string): BuiltinKind | null {
	if (builtinKindsByName.size == 0) {
		for (let k = (BuiltinKind.None as int32) + 1; k <= (BuiltinKind.WaitForStruct as int32); k += 1) builtinKindsByName.set(`${k as BuiltinKind}`, k as BuiltinKind);
	}
	return builtinKindsByName.get(name) ?? null;
}

export function builtinKindName(kind: BuiltinKind): string {
	return kind == BuiltinKind.None ? "" : `${kind}`;
}

export function isPromiseBuiltin(kind: BuiltinKind): boolean {
	return match (kind) {
		BuiltinKind.Promise | BuiltinKind.PromiseAll | BuiltinKind.PromiseAllFor | BuiltinKind.PromiseAllSettled
			| BuiltinKind.PromiseAny | BuiltinKind.PromiseAnyFor | BuiltinKind.PromiseCatch | BuiltinKind.PromiseFail
			| BuiltinKind.PromiseFinally | BuiltinKind.PromisePending | BuiltinKind.PromiseRace | BuiltinKind.PromiseRaceFor
			| BuiltinKind.PromiseRead | BuiltinKind.PromiseReject | BuiltinKind.PromiseResolve | BuiltinKind.PromiseSettle | BuiltinKind.PromiseSpawn
			| BuiltinKind.PromiseThen => true,
		_ => false,
	};
}

export function isMetaBuiltin(kind: BuiltinKind): boolean {
	return match (kind) {
		BuiltinKind.MetaBindSym | BuiltinKind.MetaCreateNode | BuiltinKind.MetaCreateNodeAt | BuiltinKind.MetaDeclKind
			| BuiltinKind.MetaError | BuiltinKind.MetaExternKind | BuiltinKind.MetaGetTypeArg | BuiltinKind.MetaGetTypeImpl
			| BuiltinKind.MetaNode | BuiltinKind.MetaNodeKind | BuiltinKind.MetaSplice | BuiltinKind.MetaWarning => true,
		_ => false,
	};
}

let _routineFlagsSealed = false;

export function sealRoutineFlags(sealed: boolean): void {
	_routineFlagsSealed = sealed;
}

export function refuseRoutineFlagDecodeWhileSealed(text: string): void {
	if (_routineFlagsSealed) throw new Error(`internal: routine flags of ${text} decoded during emission`);
}

export function decodedRoutineFlagKeys(): string[] {
	const keys: string[] = [];
	for (const key of decodedRoutineFlags.keys()) keys.push(key);
	return keys;
}

export function prewarmRoutineFlags(keys: string[]): void {
	for (const key of keys) routineFlagSet(key);
}

export function routineFlagSet(text: string): BitSet<RoutineFlag> {
	if (text == "") return 0 as BitSet<RoutineFlag>;
	const known = decodedRoutineFlags.get(text);
	if (known != null) return known;
	refuseRoutineFlagDecodeWhileSealed(text);
	const set = decodeRoutineFlags(text);
	decodedRoutineFlags.set(text, set);
	decodedRoutineFlagLog.push(text);
	return set;
}

export function decodeRoutineFlags(text: string): BitSet<RoutineFlag> {
	let set = 0 as BitSet<RoutineFlag>;
	let inTypeText = false;
	for (const word of splitTopLevel(text, "|")) {
		const colon = word.indexOf(":");
		const key = colon > 0 ? word.slice(0, colon + 1) : word;
		match (key) {
			"async" | "async_actor" => { set = set.incl(RoutineFlag.Async); }
			"generator" => { set = set.incl(RoutineFlag.Generator); }
			"checksOff" => { set = set.incl(RoutineFlag.ChecksOff); }
			"async_generator" => { set = set.incl(RoutineFlag.Async).incl(RoutineFlag.Generator); }
			"extern" => { set = set.incl(RoutineFlag.Extern); }
			"extern_async" => { set = set.incl(RoutineFlag.Extern).incl(RoutineFlag.Async); }
			"overload" => { set = set.incl(RoutineFlag.Overload); }
			"override" => { set = set.incl(RoutineFlag.Override); }
			"inline" => { set = set.incl(RoutineFlag.Inline); }
			"noinline" => { set = set.incl(RoutineFlag.NoInline); }
			"implicitDerivedConstructor" => { set = set.incl(RoutineFlag.ImplicitDerivedConstructor); }
			"template" => { set = set.incl(RoutineFlag.Template); }
			"weak" => { set = set.incl(RoutineFlag.Weak); }
			"gen:" => { set = set.incl(RoutineFlag.Generic); }
			"ext:" | "sext:" | "out:" | "ref:" | "sink:" => {}
			_ => {
				if (!inTypeText) throw new Error(`internal: unknown function flag '${word}'`);
				continue;
			}
		}
		inTypeText = key == "gen:" || key == "ext:" || key == "sext:";
	}
	return set;
}

// The implementation is the unique member of an overload set without the OverloadSig flag;
// null when every member is a signature.
export function findOverloadImpl(sym: Symbol): Symbol {
	if (!hasFlag(sym, SymbolFlag.OverloadSig)) return sym;
	for (const o of sym.overloads) {
		if (!hasFlag(o, SymbolFlag.OverloadSig)) return o;
	}
	return null as unknown as Symbol;
}

export function overloadWinner(set: Symbol, idx: number): Symbol {
	return idx > 0 && idx - 1 < set.overloads.length ? set.overloads[idx - 1] : set;
}

// A call that picked a signature runs the implementation, so its arguments are lowered against the implementation's formals.
export function overloadRoutine(set: Symbol, idx: number): Symbol {
	const winner = overloadWinner(set, idx);
	if (!hasFlag(winner, SymbolFlag.OverloadSig)) return winner;
	const impl = findOverloadImpl(set);
	if (impl == null) throw new Error(`internal: the overload set '${set.name}' reached lowering without an implementation`);
	return impl;
}

export function isViewBinding(sym: Symbol | null): boolean {
	if (sym == null) return false;
	return sym.symbolKind == SymbolKind.Parameter || hasFlag(sym, SymbolFlag.ForVar);
}

export function isCursorSym(sym: Symbol | null): boolean {
	return sym != null && sym.symFlags.has(SymbolFlag.Cursor);
}

// Mark a symbol as used (referenced).
// Also marks the enum type owner when an enum field is used.
export function markUsed(sym: Symbol): void {
	sym.symFlags = sym.symFlags.incl(SymbolFlag.Used);
	if (sym.symbolType != null && sym.symbolType.kind == TypeKind.Enum && sym.symbolType.sym != null) {
		sym.symbolType.sym.symFlags = sym.symbolType.sym.symFlags.incl(SymbolFlag.Used);
	}
}

// PARALOCK Phase 1: mark an affine-Promise binding as consumed (awaited).
// Also implies Used — a consumed binding has been referenced.
export function markConsumed(sym: Symbol): void {
	sym.symFlags = sym.symFlags.incl(SymbolFlag.Consumed).incl(SymbolFlag.Used);
}

// ===== Scope =====

export class Scope {
	// Ordered Map keyed by nameId — insertion order preserved, O(1) lookup.
	symbols: Map<int32, Symbol>;
	scopeKind: ScopeKind;
	parent: Cursor<Scope>;   // borrowed — allScopes owns all scopes
	privateAccess: Symbol | null;
	friendModules: string[];
}

// ===== Symbol Table =====

export class SymbolTable {
	current: Cursor<Scope>;  // borrowed — allScopes owns all scopes
	allScopes: Scope[];
	identCache: IdentCache;
}

// ===== Constructors =====

export function createSymbolTable(): SymbolTable {
	const global: Scope = { symbols: new Map<int32, Symbol>(), scopeKind: ScopeKind.Global, parent: null, privateAccess: null, friendModules: [] };
	return { current: global, allScopes: [global], identCache: createIdentCache() };
}

// ===== Scope Operations =====

export function openScope(table: SymbolTable, kind: ScopeKind): void {
	const scope: Scope = { symbols: new Map<int32, Symbol>(), scopeKind: kind, parent: table.current, privateAccess: null, friendModules: [] };
	table.allScopes.push(scope);
	table.current = scope;
}

// Add a Symbol to a Scope. First-insertion-wins: subsequent calls with the same
// nameId are no-ops (matches the prior linear-scan "first match" semantics of
// lookupSymbol). Caller must ensure sym.nameId is set (via getIdentId or
// defineSymbol which interns lazily).
export function addSymbolToScope(scope: Scope, sym: Symbol): void {
	if (sym.nameId == 0) return;
	if (!scope.symbols.has(sym.nameId)) {
		scope.symbols.set(sym.nameId, sym);
	}
}

export function closeScope(table: SymbolTable): void {
	if (table.current.parent != null) {
		table.current = table.current.parent;
	}
}

// ===== Symbol Registration =====

export function defineSymbol(table: SymbolTable, sym: Symbol): Result<boolean, string> {
	if (sym.nameId == 0) {
		sym.nameId = getIdentId(table.identCache, sym.name);
	}
	const nameId = sym.nameId;
	if (table.current.symbols.has(nameId)) {
		const existing = table.current.symbols.get(nameId);
		// Allow function overloads: same name, both functions
		if (existing.symbolKind == SymbolKind.Function && sym.symbolKind == SymbolKind.Function) {
			// overloadIdx only disambiguates same-MODULE functions (module path handles cross-module).
			if (existing.modulePath == sym.modulePath) {
				sym.overloadIdx = existing.overloads.length + 1;
			}
			existing.overloads.push(sym);
			return Result.ok(true);
		}
		return Result.err(`Duplicate symbol '${sym.name}'`);
	}
	addSymbolToScope(table.current, sym);
	return Result.ok(true);
}

export function defineSymbolAs(table: SymbolTable, name: string, sym: Symbol): Result<boolean, string> {
	const nameId = getIdentId(table.identCache, name);
	const existing = table.current.symbols.get(nameId);
	if (existing == sym) return Result.ok(true);
	if (existing != null) return Result.err(`Duplicate symbol '${name}'`);
	table.current.symbols.set(nameId, sym);
	return Result.ok(true);
}

export function redefineSymbol(table: SymbolTable, name: string, sym: Symbol): void {
	const nameId = getIdentId(table.identCache, name);
	if (sym.nameId == 0) sym.nameId = nameId;
	table.current.symbols.set(nameId, sym);
}

// ===== Symbol Lookup =====

// Walk scope chain, O(1) per scope via symbols index (populated by
// addSymbolToScope + defineSymbol). First-insertion-wins semantics match the
// prior linear-scan behavior.
export function lookupSymbol(table: SymbolTable, name: string): Symbol {
	const nameId = getIdentId(table.identCache, name);
	let scope = table.current;
	while (scope != null) {
		const sym = scope.symbols.get(nameId);
		if (sym != null) return sym;
		scope = scope.parent;
	}
	return null as unknown as Symbol;
}

function scopeSymbol(scope: Readonly<Scope | null>, nameId: int32): Readonly<Symbol> {
	if (scope == null) return null as unknown as Readonly<Symbol>;
	return scope.symbols.readonlyGet(nameId) ?? scopeSymbol(scope.parent, nameId);
}

// Check current scope only, O(1) via symbols.
export function lookupLocal(table: SymbolTable, name: string): Symbol {
	const nameId = getIdentId(table.identCache, name);
	const sym = table.current.symbols.get(nameId);
	if (sym != null) return sym;
	return null as unknown as Symbol;
}

export function isVisibleSymbol(table: SymbolTable, sym: Symbol): boolean {
	let scope = table.current;
	while (scope != null) {
		if (sym.nameId != 0 && scope.symbols.has(sym.nameId) && scope.symbols.get(sym.nameId) == sym) return true;
		scope = scope.parent;
	}
	return false;
}

export function isFrameValue(sym: Symbol): boolean {
	if (sym.symbolKind == SymbolKind.Parameter) return true;
	return (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Temp) && !hasFlag(sym, SymbolFlag.Global);
}

export function isCapturableValue(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter
		|| sym.symbolKind == SymbolKind.Temp || sym.symbolKind == SymbolKind.Module;
}

export function isCapturedAcross(table: SymbolTable, name: string, sym: Symbol, boundary: Cursor<Scope>): boolean {
	const nameId = getIdentId(table.identCache, name);
	let scope = table.current;
	while (scope != null) {
		if (scope.symbols.get(nameId) == sym) return false;
		if (scope == boundary) return true;
		scope = scope.parent;
	}
	return true;
}

export function scopeHolding(table: SymbolTable, sym: Symbol): Cursor<Scope> {
	const nameId = getIdentId(table.identCache, sym.name);
	let scope = table.current;
	while (scope != null && scope.symbols.get(nameId) != sym) {
		scope = scope.parent;
	}
	return scope;
}

export function scopeDefining(table: SymbolTable, definer: string, name: string): Cursor<Scope> {
	const definerId = getIdentId(table.identCache, definer);
	let scope = table.current;
	while (scope != null && !scope.symbols.has(definerId)) {
		scope = scope.parent;
	}
	if (scope == null) scope = table.current;
	const nameId = getIdentId(table.identCache, name);
	while (scope != null && !scope.symbols.has(nameId)) {
		scope = scope.parent;
	}
	return scope;
}

export function lookupSymbolInDefiningScope(table: SymbolTable, definer: string, name: string): Symbol {
	const scope = scopeDefining(table, definer, name);
	if (scope == null) return null as unknown as Symbol;
	return scope.symbols.get(getIdentId(table.identCache, name))!;
}

export function lookupStd(table: SymbolTable, name: string): Symbol | null {
	return globalScope(table).symbols.get(getIdentId(table.identCache, name)) ?? null;
}

export function globalScope(table: SymbolTable): Scope {
	let scope = table.current;
	while (scope.parent != null) scope = scope.parent!;
	return scope;
}

export function moduleScopeOf(table: SymbolTable): Cursor<Scope> {
	let scope = table.current;
	while (scope != null && scope.scopeKind != ScopeKind.Module) scope = scope.parent;
	return scope != null ? scope : table.current;
}

export function moduleScopeSymbols(table: SymbolTable): Symbol[] {
	let scope = table.current;
	while (scope != null && scope.scopeKind != ScopeKind.Module) {
		scope = scope.parent;
	}
	if (scope == null) return [];
	const out: Symbol[] = [];
	for (const sym of scope.symbols.values()) {
		out.push(sym);
	}
	return out;
}

export interface NamedSymbol {
	name: string;
	sym: Symbol;
}

function appendScopeNamed(table: SymbolTable, scope: Scope, out: NamedSymbol[]): void {
	for (const [key, sym] of scope.symbols.entries()) {
		out.push({ name: identName(table.identCache, key), sym });
	}
}

// Module-scope names (as written there, so an `import { X as Y }` gives `Y`) with their symbols.
export function moduleScopeNamed(table: SymbolTable): NamedSymbol[] {
	let scope = table.current;
	while (scope != null && scope.scopeKind != ScopeKind.Module) {
		scope = scope.parent;
	}
	const out: NamedSymbol[] = [];
	if (scope != null) appendScopeNamed(table, scope, out);
	return out;
}

// Every name bound between the current scope and the module scope (a generic instance's
// parameters, locals, parameters), innermost scope first so a local precedes a module namesake.
export function enclosingScopeNamed(table: SymbolTable): NamedSymbol[] {
	const out: NamedSymbol[] = [];
	let scope = table.current;
	while (scope != null && scope.scopeKind != ScopeKind.Module) {
		appendScopeNamed(table, scope, out);
		scope = scope.parent;
	}
	return out;
}

// ===== Overload Helpers =====

export function hasOverloads(sym: Symbol): boolean {
	return sym.overloads.length > 0;
}

// ===== Helper: Create Symbol Shorthand =====

export function makeSymbol(name: string, kind: SymbolKind, symType: Type | null, mutable: boolean): Symbol {
	return makeSymbolState(name, kind, symType, mutable, SymbolState.Hollow);
}

const processSymbols: Symbol[] = [];
let heldSymbols: Symbol[] = processSymbols;
let _symbolsSealed = false;

export function sealSymbols(sealed: boolean): void {
	_symbolsSealed = sealed;
}

export function processSymbolCount(): int32 {
	return processSymbols.length as int32;
}

export function swapHeldSymbols(next: Symbol[] | null): Symbol[] {
	const prev = heldSymbols;
	heldSymbols = next ?? processSymbols;
	return prev;
}

export function holdSymbol(sym: Symbol): Symbol {
	if (_symbolsSealed) throw new Error(`internal: symbol '${sym.name}' is made while C modules are emitted in parallel, where the holder of every symbol takes no push`);
	heldSymbols.push(sym);
	if (heldSymbols !== processSymbols) noteHeldSymbol(sym);
	return sym;
}

export function makeSymbolState(name: string, kind: SymbolKind, symType: Type | null, mutable: boolean, state: SymbolState): Symbol {
	return holdSymbol({
		name,
		nameId: 0,
		symbolKind: kind,
		symbolType: symType!,
		state,
		location: makeLoc(0, 0),
		declNode: null as unknown as Node,
		overloads: [],
		nativeName: "",
		exportName: "",
		codegenDecl: "",
		errorReason: "",
		builtinKind: BuiltinKind.None,
		symFlags: mutable ? (0 as BitSet<SymbolFlag>).incl(SymbolFlag.Mutable) : (0 as BitSet<SymbolFlag>),
		defaultParams: [],
		modulePath: "",
		headerPath: "",
		jsModulePath: "",
		overloadIdx: 0,
		disamb: 0,
		mutatedParams: 0,
		sunkParams: 0,
		staticFields: [],
		fieldDecoratorNames: [],
		fieldDecorators: [],
		metaKeys: [],
		metaValues: [],
		nonisolatedFields: [],
		duVariantSlot: 0,
		itemModule: -1,
		item: 0,
		instantiatedFrom: null,
		instanceArgs: null,
		instanceParams: null,
		ctorRoutine: null,
		borrowedFrom: null,
		typeParams: [],
	});
}

export function initSymbol(sym: Symbol, name: string, kind: SymbolKind, symType: Type | null, mutable: boolean, state: SymbolState): void {
	sym.name = name;
	sym.nameId = 0;
	sym.symbolKind = kind;
	sym.symbolType = symType!;
	sym.state = state;
	sym.location = makeLoc(0, 0);
	sym.declNode = null as unknown as Node;
	sym.overloads = [];
	sym.nativeName = "";
	sym.exportName = "";
	sym.codegenDecl = "";
	sym.errorReason = "";
	sym.builtinKind = BuiltinKind.None;
	sym.defaultParams = [];
	sym.symFlags = mutable ? (0 as BitSet<SymbolFlag>).incl(SymbolFlag.Mutable) : (0 as BitSet<SymbolFlag>);
	sym.modulePath = "";
	sym.headerPath = "";
	sym.jsModulePath = "";
	sym.overloadIdx = 0;
	sym.disamb = 0;
	sym.staticFields = [];
	sym.fieldDecoratorNames = [];
	sym.fieldDecorators = [];
	sym.metaKeys = [];
	sym.metaValues = [];
	sym.nonisolatedFields = [];
	sym.duVariantSlot = 0;
	sym.mutatedParams = 0;
	sym.sunkParams = 0;
	sym.itemModule = -1;
	sym.item = 0;
	sym.instantiatedFrom = null;
	sym.borrowedFrom = null;
	sym.staticOwner = null;
	sym.typeParamOwner = null;
	sym.typeParams = [];
}

export function symbolKey(sym: Readonly<Symbol>): string {
	return symbolKeyIn(buildModuleNameRoots(), sym);
}

export function hasSymbolKey(sym: Readonly<Symbol>): boolean {
	if (sym.typeParamOwner != null) return hasSymbolKey(sym.typeParamOwner);
	const moduleStatic = hasFlag(sym, SymbolFlag.Static) && sym.itemModule >= 0 && sym.item > 0;
	const local = hasFlag(sym, SymbolFlag.Anon) || hasFlag(sym, SymbolFlag.StaticLocal)
		|| sym.symbolKind == SymbolKind.Parameter || sym.symbolKind == SymbolKind.Temp
		|| (sym.symbolKind == SymbolKind.Variable && !hasFlag(sym, SymbolFlag.Global) && !hasFlag(sym, SymbolFlag.ImportC) && !moduleStatic)
		|| (sym.symbolType != null && sym.symbolType.kind == TypeKind.GenericParam && sym.typeParams.length == 0);
	return !local && sym.modulePath != "";
}

export function symbolKeyIn(roots: Readonly<ModuleNameRoots>, sym: Readonly<Symbol>): string {
	if (sym.typeParamOwner != null) return `${symbolKeyIn(roots, sym.typeParamOwner)}#${sym.disamb}`;
	if (!hasSymbolKey(sym)) throw new Error(`internal: ${sym.symbolKind} '${sym.name}' of '${sym.modulePath}' is local to its module and has no key another module can name`);
	return `${keyedName(sym)}.${sym.instantiatedFrom != null ? 0 : sym.disamb}.${rootedModuleKey(roots, sym.modulePath)}`;
}

// An enum member is minted at each use under its own name, so two enums of one module that both name a member `Struct` would share a key: a member's key names its enum. A field shares its name with the module-level function of that name (`leading` the field and `leading` the extension function), so a field's key names its kind.
function keyedName(sym: Readonly<Symbol>): string {
	if (sym.symbolKind == SymbolKind.Property) return `field:${sym.name}`;
	if (sym.symbolKind != SymbolKind.EnumMember || sym.symbolType == null) return sym.name;
	const t = sym.symbolType;
	const e = t.kind == TypeKind.EnumLiteral && t.typeReturn != null ? t.typeReturn : t;
	return e.kind == TypeKind.Enum && e.typeName != "" ? `${e.typeName}:${sym.name}` : sym.name;
}

// Look up an exported symbol in Module / Global scopes. Uses symbols for
// O(1) per-scope lookup; verifies Exported flag on the found symbol (the map
// stores the first-inserted symbol per nameId, same as the prior linear scan
// would have returned first).
export function lookupExport(table: SymbolTable, name: string): Symbol {
	const nameId = getIdentId(table.identCache, name);
	let scope = table.current;
	while (scope != null) {
		if (scope.scopeKind == ScopeKind.Module || scope.scopeKind == ScopeKind.Global) {
			const sym = scope.symbols.get(nameId);
			if (sym != null && hasFlag(sym, SymbolFlag.Exported)) return sym;
		}
		scope = scope.parent;
	}
	return null as unknown as Symbol;
}

// isPointerType — Ref/Ptr are pointer types, Objects are always value types
export function isPointerType(t: Type, table: SymbolTable): boolean {
	return t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr;
}

// ===== Tests =====
test "create table" {
	const table = createSymbolTable();
	assert table.current.scopeKind == ScopeKind.Global;
	assert table.current.symbols.size == 0;
}

test "define and lookup" {
	const table = createSymbolTable();
	const sym = makeSymbol("x", SymbolKind.Variable, noneType(), false);
	const result = defineSymbol(table, sym);
	assert result.ok;
	assert lookupSymbol(table, "x") != null;
	assert sym.state == SymbolState.Hollow;
}

test "duplicate error" {
	const table = createSymbolTable();
	const sym1 = makeSymbol("x", SymbolKind.Variable, noneType(), false);
	const sym2 = makeSymbol("x", SymbolKind.Variable, noneType(), true);
	defineSymbol(table, sym1);
	const result = defineSymbol(table, sym2);
	assert !result.ok;
}

test "scope nesting" {
	const table = createSymbolTable();
	defineSymbol(table, makeSymbol("a", SymbolKind.Variable, noneType(), false));
	openScope(table, ScopeKind.Block);
	defineSymbol(table, makeSymbol("b", SymbolKind.Variable, noneType(), false));
	// Inner scope sees both
	assert lookupSymbol(table, "a") != null;
	assert lookupSymbol(table, "b") != null;
	closeScope(table);
	// Outer scope sees only a
	assert lookupSymbol(table, "a") != null;
	assert lookupSymbol(table, "b") == null;
}

test "shadowing" {
	const table = createSymbolTable();
	defineSymbol(table, makeSymbol("x", SymbolKind.Variable, noneType(), false));
	openScope(table, ScopeKind.Block);
	defineSymbol(table, makeSymbol("x", SymbolKind.Variable, noneType(), true));
	// Inner lookup finds inner (mutable) shadow
	const inner = lookupSymbol(table, "x");
	assert inner != null;
	assert hasFlag(inner, SymbolFlag.Mutable);
	closeScope(table);
	// Outer lookup finds outer (immutable) original
	const outer = lookupSymbol(table, "x");
	assert outer != null;
	assert !hasFlag(outer, SymbolFlag.Mutable);
}

test "lookupLocal" {
	const table = createSymbolTable();
	defineSymbol(table, makeSymbol("x", SymbolKind.Variable, noneType(), false));
	openScope(table, ScopeKind.Block);
	// lookupLocal does NOT find parent scope
	assert lookupLocal(table, "x") == null;
	// lookupSymbol DOES find parent scope
	assert lookupSymbol(table, "x") != null;
	closeScope(table);
}

test "function scope params" {
	const table = createSymbolTable();
	defineSymbol(table, makeSymbol("add", SymbolKind.Function, noneType(), false));
	openScope(table, ScopeKind.Function);
	defineSymbol(table, makeSymbol("a", SymbolKind.Parameter, noneType(), false));
	defineSymbol(table, makeSymbol("b", SymbolKind.Parameter, noneType(), false));
	assert lookupSymbol(table, "a") != null;
	assert lookupSymbol(table, "b") != null;
	assert lookupSymbol(table, "add") != null;
	closeScope(table);
	assert lookupSymbol(table, "a") == null;
}

test "deeply nested" {
	const table = createSymbolTable();
	defineSymbol(table, makeSymbol("global", SymbolKind.Variable, noneType(), false));
	openScope(table, ScopeKind.Function);
	defineSymbol(table, makeSymbol("func", SymbolKind.Variable, noneType(), false));
	openScope(table, ScopeKind.Block);
	defineSymbol(table, makeSymbol("block", SymbolKind.Variable, noneType(), false));
	openScope(table, ScopeKind.Loop);
	defineSymbol(table, makeSymbol("loop", SymbolKind.Variable, noneType(), false));
	assert lookupSymbol(table, "global") != null;
	assert lookupSymbol(table, "func") != null;
	assert lookupSymbol(table, "block") != null;
	assert lookupSymbol(table, "loop") != null;
	closeScope(table);
	closeScope(table);
	closeScope(table);
	assert lookupSymbol(table, "loop") == null;
}

test "scope kind" {
	const table = createSymbolTable();
	assert table.current.scopeKind == ScopeKind.Global;
	openScope(table, ScopeKind.Function);
	assert table.current.scopeKind == ScopeKind.Function;
	openScope(table, ScopeKind.Loop);
	assert table.current.scopeKind == ScopeKind.Loop;
	closeScope(table);
	closeScope(table);
}

test "function overloads allowed" {
	const table = createSymbolTable();
	const sym1 = makeSymbol("add", SymbolKind.Function, noneType(), false);
	const sym2 = makeSymbol("add", SymbolKind.Function, noneType(), false);
	const r1 = defineSymbol(table, sym1);
	assert r1.ok;
	const r2 = defineSymbol(table, sym2);
	assert r2.ok;  // no error for function overload
	const found = lookupSymbol(table, "add");
	assert found != null;
	assert found.overloads.length == 1;
}

test "non-function duplicate still errors" {
	const table = createSymbolTable();
	defineSymbol(table, makeSymbol("x", SymbolKind.Variable, noneType(), false));
	const r = defineSymbol(table, makeSymbol("x", SymbolKind.Variable, noneType(), false));
	assert !r.ok;
}

test "SymbolFlag.Exported default false" {
	const sym = makeSymbol("x", SymbolKind.Variable, noneType(), false);
	assert !hasFlag(sym, SymbolFlag.Exported);
}

test "lookupExport finds exported" {
	const table = createSymbolTable();
	openScope(table, ScopeKind.Module);
	const sym = makeSymbol("foo", SymbolKind.Function, noneType(), false);
	setFlag(sym, SymbolFlag.Exported);
	defineSymbol(table, sym);
	const found = lookupExport(table, "foo");
	assert found != null;
	assert found.name == "foo";
}

test "lookupExport skips non-exported" {
	const table = createSymbolTable();
	openScope(table, ScopeKind.Module);
	defineSymbol(table, makeSymbol("bar", SymbolKind.Variable, noneType(), false));
	const found = lookupExport(table, "bar");
	assert found == null;
}

test "routine flags read whole words, so a receiver or generic name holding one sets nothing" {
	assert routineFlagSet("ext:externBox:Box").isEmpty();
	assert routineFlagSet("ext:asyncBox:Box|gen:overloadT").has(RoutineFlag.Generic);
	assert !routineFlagSet("ext:asyncBox:Box|gen:overloadT").has(RoutineFlag.Async);
	assert !routineFlagSet("ext:generatorBox:Box").has(RoutineFlag.Generator);
}

test "routine flags split combined words" {
	const both = routineFlagSet("async_generator|ext:b:Bag");
	assert both.has(RoutineFlag.Async) && both.has(RoutineFlag.Generator);
	const externAsync = routineFlagSet("extern_async");
	assert externAsync.has(RoutineFlag.Extern) && externAsync.has(RoutineFlag.Async);
	assert routineFlagSet("generator|overload|template").has(RoutineFlag.Overload);
	assert routineFlagSet("async|override").has(RoutineFlag.Override) && !routineFlagSet("overload").has(RoutineFlag.Override);
}

test "routine flags keep a union receiver or constraint as one type text" {
	const set = routineFlagSet("ext:x:A | B|gen:T:string | int32|overload");
	assert set.has(RoutineFlag.Overload) && set.has(RoutineFlag.Generic);
	assert !set.has(RoutineFlag.Extern);
}

test "a sealed routine flag table serves known texts and refuses a new one" {
	const known = routineFlagSet("overload|template");
	sealRoutineFlags(true);
	const again = routineFlagSet("overload|template");
	let refused = "";
	try {
		routineFlagSet("template|overload|extern");
	} catch (e) {
		refused = (e as Error).message;
	}
	sealRoutineFlags(false);
	assert again == known;
	assert refused == "internal: routine flags of template|overload|extern decoded during emission";
	assert routineFlagSet("template|overload|extern").has(RoutineFlag.Extern);
}

test "an unknown routine flag word is an internal error" {
	let message = "";
	try {
		const set = routineFlagSet("asyncish");
		message = set.toString();
	} catch (e) {
		message = (e as Error).message;
	}
	assert message == "internal: unknown function flag 'asyncish'", message;
}

test "an imported C variable is keyed by its module and name, and a function's local has no key" {
	const limit = makeSymbol("limit", SymbolKind.Variable, null, false);
	limit.modulePath = "/src/lib.ms";
	setFlag(limit, SymbolFlag.ImportC);
	assert symbolKey(limit) == "limit.0./src/lib.ms", symbolKey(limit);
	const local = makeSymbol("count", SymbolKind.Variable, null, true);
	local.modulePath = "/src/lib.ms";
	let message = "";
	try {
		message = symbolKey(local);
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.startsWith("internal: "), message;
	assert hasSymbolKey(limit) && !hasSymbolKey(local);
}

test "a declaration's key is the same under every install root and apart between roots" {
	const saved = buildModuleNameRoots();
	const keys: string[] = [];
	for (const root of ["/home/gate/recompiler", "/tmp/other-checkout/deeper"]) {
		setModuleNameRoots({ compiler: `${root}/msc`, packages: "", project: `${root}/app`, uniqueNames: new HashMap<string, string>() });
		const fromStd = makeSymbol("limit", SymbolKind.Variable, null, false);
		fromStd.modulePath = `${root}/msc/std/lib.ms`;
		setFlag(fromStd, SymbolFlag.ImportC);
		const fromApp = makeSymbol("limit", SymbolKind.Variable, null, false);
		fromApp.modulePath = `${root}/app/std/lib.ms`;
		setFlag(fromApp, SymbolFlag.ImportC);
		keys.push(`${symbolKey(fromStd)} ${symbolKey(fromApp)}`);
	}
	setModuleNameRoots(saved);
	assert keys[0] == keys[1], `${keys[0]} vs ${keys[1]}`;
	assert keys[0] == "limit.0.//S/std/lib.ms limit.0.std/lib.ms", keys[0];
}
