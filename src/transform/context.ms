// Transform Context — shared state across all transforms

import { CheckerContext, addError, newSym, stampItem, createContext, instantiationOf } from "../checker/context";
import { InstantiationState } from "../checker/instantiationState";
import { Node, Type, TypeFlag, Symbol, SymbolKind, SymbolState, SourceLocation } from "../ast/node";
import { makeSymbol, setFlag, hasFlag, SymbolFlag } from "../checker/symbol";
import { noneType } from "../checker/types";
import { WriteSummaries } from "../analyzer/writeEffects";

// Pending tuple type entry — collected by operatorLower, consumed by destructorLifting.
export interface PendingTupleOp {
	tupleType: Type;
	tupleName: string;
	ops: string[];  // which ops needed: "Lt", "Le"
}

export enum ModuleFact {
	Async,
	Await,
	Generator,
	Spawn,
	Defer,
	OptionalChain,
	Nullish,
	Spread,
	Switch,
	WhenRaiser,
	TupleLength,
	MethodDestructuring,
	ForAwait,
}

export class TransformContext {
	tempCounter: number;
	checkerCtx: CheckerContext;  // type info from Phase 2 (null in test mode)
	jsBackend: boolean;
	raiserBackend: boolean;
	reloadableModules: string[];
	rangeChecks: boolean;
	fatalRecoverable: boolean;
	jsOverflowChecks: boolean;
	boundChecks: boolean;
	objChecks: boolean;
	keepBuiltinMemberCalls: boolean;  // backend resolves builtins natively (opcodes / native methods) — keep member-call form instead of UFCS-rewriting to direct calls (mangled-name backends like C set false)
	pendingTupleOps: PendingTupleOp[];  // tuple ordering ops to generate (reference parity)
	pendingUnionEqs: Type[];  // payload unions compared by == on C
	cycles: CycleCaches;
	liftCounter: number;
	instanceLiftCounters: HashMap<string, number>;  // each generic instance numbers its lifted routines apart from its declaring module
	liftedEnvNames: string[];
	actorImpls: HashMap<Symbol, Symbol>;  // actor method → its _impl handler (actor lowering emits async ones in lowerActorPre)
	lendingImpls: HashSet<Symbol>;  // suspending _impl of an actor CALL: its parameters are lent until the reply (ULTRALOCK V6)
	jsEnumToStrings: EnumToStringCopy[];
	tdzFlags: HashMap<Symbol, Symbol>;  // module binding → its initialized flag (moduleTdz); every read and write inside a function is guarded by it
	liftTables: WriteSummaries | null;
	importClosure: HashSet<string> | null;
	frameReach: FrameReach | null;  // frame values only their own routine names (operandOrder); null where no pass computed it
	facts: BitSet<ModuleFact>;
	factsCollected: boolean;
	deferPending: boolean;  // a pass emitted a DeferStmt after lowerDefer ran: the pass that emitted it lowers it
	expandTryDepth: int32;  // try statements around the statement the block-expanding walk is at, counted from its routine body
	actorClasses: Symbol[];  // actors lowerActorClasses made classes, whose hooks registerActorTerminators registers
	asyncBridgeNames: number;
	splitDiags: SplitDiag[];  // what lowerAsyncBridge and lowerGenerator could not split into states, reported when lowerGenerator ends
	typeofRoutines: Map<string, Symbol>;
	typeofDecls: Node[];
	convNames: string[];
	convSyms: Symbol[];
	convDecls: Node[];
	textRoutines: Node[];  // console.log text routines minted until the pass that emits them takes them
	yieldTemps: HashSet<Symbol>;  // temps an awaited assignment was spilled into, which the async state split writes straight to its target
	conditional: ConditionalRun | null;  // the run of lowerConditionalExpr in progress
}

export interface SplitDiag {
	message: string;
	loc: SourceLocation;
}

// One run of lowerConditionalExpr: the routine depth of the walk, the guards and move paths it made, the
// call nesting that sends a raising call or a write to its own statement, and the locals the module writes.
export class ConditionalRun {
	functionDepth: int32;
	tdzGuards: HashSet<Node>;
	movePathAccesses: HashSet<Node>;
	argDepth: int32;
	callsToStatements: int32;
	writtenLocals: SymSet | null;
}

export interface FrameReach {
	home: HashMap<Symbol, Node>;
	reached: HashSet<Symbol>;
}

export interface EnumToStringCopy {
	enumType: Type;
	fnSym: Symbol;
}

export function createTransformContext(): TransformContext {
	return { tempCounter: 0, checkerCtx: null as unknown as CheckerContext, jsBackend: false, raiserBackend: false, reloadableModules: [], rangeChecks: true, fatalRecoverable: false, jsOverflowChecks: true, boundChecks: true, objChecks: true, keepBuiltinMemberCalls: false, pendingTupleOps: [], pendingUnionEqs: [], cycles: createCycleCaches(true), liftCounter: 0, instanceLiftCounters: new HashMap<string, number>(), liftedEnvNames: [], actorImpls: new HashMap<Symbol, Symbol>(), lendingImpls: new HashSet<Symbol>(), jsEnumToStrings: [], tdzFlags: new HashMap<Symbol, Symbol>(), liftTables: null, importClosure: null, frameReach: null, facts: 0 as BitSet<ModuleFact>, factsCollected: false, deferPending: false, expandTryDepth: 0, actorClasses: [], asyncBridgeNames: 0, splitDiags: [], typeofRoutines: new Map<string, Symbol>(), typeofDecls: [], convNames: [], convSyms: [], convDecls: [], textRoutines: [], yieldTemps: new HashSet<Symbol>(), conditional: null };
}

export function createTransformContextWithChecker(cc: CheckerContext): TransformContext {
	const ctx = createTransformContext();
	ctx.checkerCtx = cc;
	ctx.cycles = createCycleCaches(cc.dispatchRegistry.ownedCycles);
	return ctx;
}

export function noteFact(ctx: TransformContext, f: ModuleFact): void {
	ctx.facts = ctx.facts.incl(f);
}

export function mayContain(ctx: TransformContext, need: BitSet<ModuleFact>): boolean {
	return !ctx.factsCollected || !ctx.facts.isDisjointFrom(need);
}

// A node a pass takes out of the tree while its symbol still names it stays with the module, as the
// symbol's declaration did before the pass.
export function keepOutOfTree(ctx: TransformContext, node: Node): void {
	if (ctx != null && ctx.checkerCtx != null) ctx.checkerCtx.outOfTree.push(node);
}

export function transformInstantiation(ctx: TransformContext): InstantiationState {
	if (ctx.checkerCtx == null) throw new Error("internal: a transform without a checker context asked what the compile instantiated");
	return instantiationOf(ctx.checkerCtx);
}

export function reportTransformError(ctx: TransformContext, msg: string, loc: SourceLocation): void {
	if (ctx.checkerCtx == null) throw new Error(`internal: a transform without a checker context has nowhere to report: ${msg}`);
	addError(ctx.checkerCtx, msg, loc.line, loc.column);
}



// ===== NameSet =====
// Reusable string-name collector with contains/addUnique ops.
// NameSet: heap-allocated string set (class = pointer semantics).
// string[] arrays are passed by value in C (16-byte struct). When helper functions
// push to a NameSet parameter, the push would modify a LOCAL COPY if NameSet were
// a bare string[]. Using a class ensures mutations propagate through the call chain.
export class NameSet {
	items: string[];
	index: HashSet<string>;
	identities: TypeIdentities | null;
}

export function createNameSet(): NameSet {
	return { items: [], index: new HashSet<string>(), identities: null };
}

export interface TypeIdentities {
	byType: HashMap<Type, string>;
}

function identitiesOf(ns: NameSet): TypeIdentities {
	const known = ns.identities;
	if (known != null) return known;
	const created: TypeIdentities = { byType: new HashMap<Type, string>() };
	ns.identities = created;
	return created;
}

export function createSharingNameSet(owner: NameSet): NameSet {
	return { items: [], index: new HashSet<string>(), identities: identitiesOf(owner) };
}

export function nameSetTypeKey(ns: NameSet, t: Type): string | null {
	return identitiesOf(ns).byType.get(t);
}

export function nameSetRememberTypeKey(ns: NameSet, t: Type, key: string): void {
	identitiesOf(ns).byType.set(t, key);
}

export function nameSetContains(ns: NameSet, name: string): boolean {
	return ns.index.has(name);
}

export function nameSetAdd(ns: NameSet, name: string): void {
	if (!ns.index.has(name)) {
		ns.index.add(name);
		ns.items.push(name);
	}
}

// The canFormAcycle entry-level memo of one classification: the types it found cyclic and acyclic.
export class CycleCaches {
	cyclic: NameSet;
	acyclic: NameSet;
	// A debug or test build keeps a class whose cycles all pass an owned edge under the collector, so a
	// garbage owned cycle is found and reported instead of leaking as it does in a release build.
	ownedCycles: boolean;
}

export function createCycleCaches(ownedCycles: boolean): CycleCaches {
	return { cyclic: createNameSet(), acyclic: createNameSet(), ownedCycles };
}

export class SymSet {
	items: Symbol[];
	index: HashSet<Symbol>;
}

export function createSymSet(): SymSet {
	return { items: [], index: new HashSet<Symbol>() };
}

export function symSetContains(ss: SymSet, sym: Symbol | null): boolean {
	return sym != null && ss.index.has(sym);
}

export function symSetAdd(ss: SymSet, sym: Symbol): void {
	if (!ss.index.has(sym)) {
		ss.index.add(sym);
		ss.items.push(sym);
	}
}

// Generate unique temp variable name: "$result_0", "$match_1", "$iter_2"
export function freshTemp(ctx: TransformContext, prefix: string): string {
	const n = ctx.tempCounter;
	ctx.tempCounter += 1;
	return "$" + prefix + "_" + n.toString();
}

export function mintSym(ctx: TransformContext, kind: SymbolKind, name: string, t: Type | null): Symbol {
	const sym = newSym(mintingChecker(ctx, name), kind, name, t);
	sym.state = SymbolState.Checked;
	setFlag(sym, SymbolFlag.Anon);
	return sym;
}

// Reference parity (getTemp): create a Symbol for a DRC temp variable.
// Returns a Symbol with declNode=null — safe to store on VarInfo (no destroy cascade).
export function freshTempSym(ctx: TransformContext, prefix: string, t: Type | null): Symbol {
	return mintSym(ctx, SymbolKind.Temp, freshTemp(ctx, prefix), t != null ? t : noneType());
}

// Owned long-lived synthetic local. Must NOT be $-prefixed: the DRC injector
// treats $-prefixed locals with identifier inits as transform-managed cursors
// (no copy/sink/destroy), which leaks any owned value parked in them.
export function freshOwnedSym(ctx: TransformContext, prefix: string, t: Type | null): Symbol {
	const n = ctx.tempCounter;
	ctx.tempCounter += 1;
	const name = "__" + prefix + "_" + n.toString();
	return newLoweredSym(ctx, SymbolKind.Variable, name, t != null ? t : noneType());
}

export function newLoweredSym(ctx: TransformContext, kind: SymbolKind, name: string, t: Type | null, mutable: boolean = false): Symbol {
	const sym = newSym(mintingChecker(ctx, name), kind, name, t);
	if (mutable) setFlag(sym, SymbolFlag.Mutable);
	return sym;
}

export function stampLoweredSym(ctx: TransformContext, sym: Symbol): Symbol {
	stampItem(mintingChecker(ctx, sym.name), sym);
	return sym;
}

export interface CheckedDecl {
	sym: Symbol;
	decl: Node;
	symType: Type;
}

let _checkedDecls: CheckedDecl[] | null = null;

export function pointDeclAt(sym: Symbol, decl: Node, symType: Type | null = null): void {
	const checked = sym.declNode;
	const checkedType = sym.symbolType;
	const pointedType = symType ?? checkedType;
	if (_checkedDecls != null) _checkedDecls.push({ sym, decl: checked, symType: checkedType });
	if (_checkedWrites != null) _checkedWrites!.push({ undo: (): void => { sym.declNode = checked; sym.symbolType = checkedType; }, redo: (): void => { sym.declNode = decl; sym.symbolType = pointedType; } });
	sym.declNode = decl;
	sym.symbolType = pointedType;
}

export function checkedDeclMark(): int32 {
	return _checkedDecls != null ? _checkedDecls.length as int32 : 0;
}

export function pointedSince(mark: int32): CheckedDecl[] {
	const out: CheckedDecl[] = [];
	if (_checkedDecls == null) return out;
	for (let i = mark; i < _checkedDecls.length; i += 1) {
		const sym = _checkedDecls[i].sym;
		out.push({ sym, decl: sym.declNode, symType: sym.symbolType });
	}
	return out;
}

export function swapCheckedDecls(next: CheckedDecl[] | null): CheckedDecl[] | null {
	const outer = _checkedDecls;
	_checkedDecls = next;
	return outer;
}

export function restoreCheckedDecls(noted: CheckedDecl[]): void {
	for (let i = noted.length - 1; i >= 0; i -= 1) {
		noted[i].sym.declNode = noted[i].decl;
		noted[i].sym.symbolType = noted[i].symType;
	}
}

export interface CheckedWrite {
	undo: () => void;
	redo: () => void;
}

let _checkedWrites: CheckedWrite[] | null = null;

export function logCheckedWrites(log: CheckedWrite[] | null): CheckedWrite[] | null {
	const outer = _checkedWrites;
	_checkedWrites = log;
	return outer;
}

export function undoCheckedWrites(writes: CheckedWrite[]): void {
	for (let i = writes.length - 1; i >= 0; i -= 1) writes[i].undo();
}

export function redoCheckedWrites(writes: CheckedWrite[]): void {
	for (const w of writes) w.redo();
}

export function retypeChecked(sym: Symbol, t: Type): void {
	const checked = sym.symbolType;
	if (checked == t) return;
	if (_checkedWrites != null) _checkedWrites!.push({ undo: (): void => { sym.symbolType = checked; }, redo: (): void => { sym.symbolType = t; } });
	sym.symbolType = t;
}

export function flagChecked(sym: Symbol, flag: SymbolFlag): void {
	if (hasFlag(sym, flag)) return;
	if (_checkedWrites != null) _checkedWrites!.push({ undo: (): void => { sym.symFlags = sym.symFlags.excl(flag); }, redo: (): void => { setFlag(sym, flag); } });
	setFlag(sym, flag);
}

export function retypeCheckedParts(t: Type, children: Type[], ret: Type | null, extra: Type | null, inst: Type | null, flags: BitSet<TypeFlag>): void {
	let same = ret == t.typeReturn && extra == t.typeExtra && inst == t.typeInst && flags == t.typeFlags;
	for (let i = 0; i < children.length; i += 1) if (children[i] != t.typeChildren[i]) same = false;
	if (same) return;
	const put = (parts: Type[], r: Type | null, e: Type | null, n: Type | null, f: BitSet<TypeFlag>): void => {
		for (let i = 0; i < parts.length; i += 1) t.typeChildren[i] = parts[i];
		t.typeReturn = r;
		t.typeExtra = e;
		t.typeInst = n;
		t.typeFlags = f;
	};
	if (_checkedWrites != null) {
		const was: Type[] = [];
		for (const c of t.typeChildren) was.push(c);
		const wasRet = t.typeReturn;
		const wasExtra = t.typeExtra;
		const wasInst = t.typeInst;
		const wasFlags = t.typeFlags;
		_checkedWrites!.push({ undo: (): void => put(was, wasRet, wasExtra, wasInst, wasFlags), redo: (): void => put(children, ret, extra, inst, flags) });
	}
	put(children, ret, extra, inst, flags);
}

export function mintingChecker(ctx: TransformContext, name: string): CheckerContext {
	if (ctx.checkerCtx == null) throw new Error(`internal: symbol '${name}' minted by a transform with no checker context`);
	return ctx.checkerCtx;
}

test "a name set keeps first-insertion order and ignores repeats" {
	const ns = createNameSet();
	nameSetAdd(ns, "b");
	nameSetAdd(ns, "a");
	nameSetAdd(ns, "b");
	assert ns.items.length == 2;
	assert ns.items[0] == "b";
	assert ns.items[1] == "a";
	assert nameSetContains(ns, "a");
	assert !nameSetContains(ns, "c");
}

test "a symbol set keys by identity, not by spelling, in first-insertion order" {
	const a = makeSymbol("x", SymbolKind.Variable, null, false);
	const b = makeSymbol("x", SymbolKind.Variable, null, false);
	const ss = createSymSet();
	symSetAdd(ss, b);
	symSetAdd(ss, a);
	symSetAdd(ss, b);
	assert ss.items.length == 2;
	assert ss.items[0] == b;
	assert symSetContains(ss, a);
	assert !symSetContains(ss, makeSymbol("x", SymbolKind.Variable, null, false));
	assert !symSetContains(ss, null);
}

test "a transform with no checker context refuses to mint a symbol" {
	const ctx = createTransformContext();
	let refused = "";
	try {
		freshTempSym(ctx, "t", null);
	} catch (e) {
		refused = (e as Error).message;
	}
	assert refused.includes("'$t_0' minted by a transform with no checker context"), refused;
}

test "symbols minted by a lowering take distinct ordinals from the checker context" {
	const ctx = createTransformContextWithChecker(createContext());
	const a = freshTempSym(ctx, "t", null);
	const b = freshOwnedSym(ctx, "t", null);
	const c = newLoweredSym(ctx, SymbolKind.Variable, "v", null, true);
	assert a.item > 0 && b.item > a.item && c.item > b.item;
	assert hasFlag(c, SymbolFlag.Mutable) && !hasFlag(b, SymbolFlag.Mutable);
}
