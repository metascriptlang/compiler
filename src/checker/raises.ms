import { AttachedOp, Node, NodeKind, NodeFlag, ProgramData, FunctionDeclData, MethodDeclData, CallExprData, IdentifierData, NewExprData, TryCatchStmtData, ExprStmtData, VariableDeclData, ReturnStmtData, BinaryExprData, ObjectLiteralData, OutExprData, HiddenDerefData, Symbol, SymbolKind, Type, TypeKind } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { hasFlag, SymbolFlag, parentClassSymOf, hasSymbolKey } from "./symbol";
import { isMaybeType, isNoThrowFunction, peelTransparentInstance } from "./types";
import { DispatchRegistry, createDispatchRegistry, dispatchEntryFor, dispatchOverridesFor } from "./context";
import { getOpByKeyIn, hookOps, opKeyOfSym, opKeysOfSyms } from "../codegen/c/types";
import { buildModuleNameRoots, ModuleNameRoots } from "../codegen/c/names";
import { enterLowerReads, leaveLowerReads, lowerOracleOn, lowerReadsOn, lowerRowsOn, settleFromRows, lowerSymKey, lowerSymKeyOf, localKeyText, lowerTypeKey, keyIsFixed, recordLowerRead, recordUnitFacts, recordUnitReadsB } from "../compiler/transam/lowerReads";
import { flowStart, flowStop, flowTally } from "../compiler/flows";

enum CallRaise { Never, Can, AsBody }

interface RoutineInfo {
	id: int32;
	sym: Symbol;
	unit: int32;
	raises: boolean;
	readsErrorFlag: boolean;
	callers: int32[];
	destroyCallers: int32[];
}

export interface RaiseTables {
	dispatchRegistry: DispatchRegistry;
	raisesNothing: HashSet<Symbol>;
	leavesErrorFlagUnread: HashSet<Symbol>;
	closureTargets: HashMap<Symbol, Cursor<Readonly<Symbol>>>;
	tempWrites: HashMap<Symbol, int32>;
	tempWriteUnits: HashMap<Symbol, int32>;
	bodies: HashSet<Symbol>;
	bodyUnits: HashMap<Symbol, int32>;
	programUnits: HashMap<Node, int32>;
	reloadable: boolean[];
	views: HashSet<string>[];
	unitPaths: string[];
	ops: HashMap<string, Symbol>;
	roots: ModuleNameRoots;
}

function freshRaiseTables(ops: HashMap<string, Symbol>, roots: ModuleNameRoots, dispatchRegistry: DispatchRegistry = createDispatchRegistry()): RaiseTables {
	return {
		dispatchRegistry,
		raisesNothing: new HashSet<Symbol>(),
		leavesErrorFlagUnread: new HashSet<Symbol>(),
		closureTargets: new HashMap<Symbol, Cursor<Readonly<Symbol>>>(),
		tempWrites: new HashMap<Symbol, int32>(),
		tempWriteUnits: new HashMap<Symbol, int32>(),
		bodies: new HashSet<Symbol>(),
		bodyUnits: new HashMap<Symbol, int32>(),
		programUnits: new HashMap<Node, int32>(),
		reloadable: [],
		views: [],
		unitPaths: [],
		ops: ops,
		roots: roots,
	};
}

let _tables: RaiseTables = freshRaiseTables(new HashMap<string, Symbol>(), { compiler: "", packages: "", project: "", uniqueNames: new HashMap<string, string>() });
let _routines: HashMap<Symbol, RoutineInfo> = new HashMap<Symbol, RoutineInfo>();
let _order: RoutineInfo[] = [];
let _statementValues: Node[] = [];
let _valueParents: int32[] = [];
let _valueRaises: boolean[] = [];
let _openValue: int32 = -1;
let _calls: Node[] = [];
let _callOwners: int32[] = [];
let _callValues: int32[] = [];
let _callTargets: int32[] = [];
let _callVerdicts: CallRaise[] = [];
let _callUnits: int32[] = [];
let _valueUnits: int32[] = [];
let _walkUnit: int32 = 0;
let _marksOn = false;
let _marking = false;
let _markUnitCount: int32 = 0;
let _marks: string[] = [];
let _rowsB = false;
let _walkInfo: RoutineInfo | null = null;
let _walkCaught = false;
let _classesHoldRoutines = false;
let _walkInClass = false;
let _walkedClasses: RoutineInfo[] = [];
let _blindBroken = false;
let _sharedWriteRows: string[] = [];
let _sharedWriteUnits: int32[] = [];
let _repeatedBodies: Symbol[] = [];
let _repeatedBodyUnits: int32[] = [];
let _blindUnit: int32 = -1;
let _stoodEdges: string[] = [];
let _stoodEdgeUnits: int32[] = [];
let _stoodReadsCapture: string[] | null = null;
let _keptRoutines: HashMap<Symbol, RoutineInfo> | null = null;
let _keptOrder: RoutineInfo[] = [];
let _keptCallFlags: string[] | null = null;
let _lateWalk = false;

// The oracle takes the raise reads of the standing units into a list instead of the build's reads, to hold them against the walk's.
export function captureStoodRaiseReads(into: string[] | null): void {
	_stoodReadsCapture = into;
}

// A unit whose tree this build holds unchanged, standing in the walk by the raise rows and raise reads its stored unit holds; `syms` are the symbols its rows can name.
export class StoodRaises {
	rows: string[] = [];
	reads: string[] = [];
	keys: UnitKeys = new UnitKeys();
}
// What the walk of one unit's tree adds to the tables, held by a kept session for as long as it keeps the same tree, so a later build adds it again in place of walking the tree.
// Indexes are the unit's own: a call's owner counts the unit's routines, a call's value and a value's parent count its statement values; -1 is none.
export class KeptRaiseWalk {
	routines: Symbol[] = [];
	routineRaises: boolean[] = [];
	routineReads: boolean[] = [];
	values: Node[] = [];
	valueParents: int32[] = [];
	calls: Node[] = [];
	callOwners: int32[] = [];
	callValues: int32[] = [];
	writes: Symbol[] = [];
	writeValues: (Node | null)[] = [];
	classes: int32[] = [];
	settled: SettledRaises | null = null;
}

// A held unit's call verdicts from the build that last marked its tree, with the whole-program facts they were classified from.
export class SettledRaises {
	verdicts: CallRaise[] = [];
	targets: (Symbol | null)[] = [];
	destroys: int32[] = [];       // per call: index in `consulted` of the routine its destroy edge reaches, -1 none
	consulted: Cursor<Readonly<Symbol>>[] = [];
	facts: string[] = [];
	bounds: int32[] = [];         // per consulted symbol: index of the closure it is bound to, -1 none
	destroyTypes: Cursor<Readonly<Type>>[] = [];
	destroyOps: int32[] = [];     // per destroy type: index of the op found for it, -1 none
	finals: Symbol[] = [];
	finalRaises: boolean[] = [];
}

class HeldUnit {
	walk: KeptRaiseWalk;
	unit: int32;
	routineAt: int32;
	callAt: int32;
	constructor(walk: KeptRaiseWalk, unit: int32, routineAt: int32, callAt: int32) {
		this.walk = walk;
		this.unit = unit;
		this.routineAt = routineAt;
		this.callAt = callAt;
	}
}

let _walkRepeated = false;
let _walkWrites: KeptRaiseWalk | null = null;
let _settle = false;
let _callees: Cursor<Readonly<Symbol>>[] = [];
let _callCallees: int32[] = [];
let _heldUnits: HeldUnit[] = [];
let _settledUnits: HeldUnit[] = [];
let _leftMarked: boolean[] = [];
let _finallyUnit: int32 = -1;
let _liftedOpsRaise: boolean = true;

export function resetRaises(dispatchRegistry: DispatchRegistry = createDispatchRegistry()): void {
	_tables = freshRaiseTables(hookOps(), buildModuleNameRoots(), dispatchRegistry);
	_liftedOpsRaise = true;
}

export class RaisesState {
	tables: RaiseTables;
}

export function swapRaises(next: RaisesState | null): RaisesState {
	const prev: RaisesState = { tables: _tables };
	resetRaises();
	if (next != null) {
		_tables = next.tables;
	}
	return prev;
}

function closurePairTarget(value: Readonly<Node> | null): Readonly<Symbol | null> {
	if (value == null || value.kind != NodeKind.ObjectLiteral || !value.flags.has(NodeFlag.Closure)) return null;
	const d = value.data as ObjectLiteralData;
	for (let i = 0; i < d.keys.length; i += 1) {
		if (d.keys[i] != "fn") continue;
		const fn = d.properties[i];
		const sym = fn.resolvedSym;
		if (fn.kind == NodeKind.Identifier && sym != null && sym.symbolKind == SymbolKind.Function) return (value.data as ObjectLiteralData).properties[i].resolvedSym;
	}
	return null;
}

function tempOf(target: Node | null): Symbol | null {
	if (target == null || target.kind != NodeKind.Identifier) return null;
	const sym = target.resolvedSym;
	return sym != null && tracksWrites(sym) ? sym : null;
}

function tracksWrites(sym: Readonly<Symbol>): boolean {
	return sym.symbolKind == SymbolKind.Temp || sym.symbolKind == SymbolKind.Variable;
}

function noteTempWrite(sym: Symbol, value: Node | null): void {
	if (_walkWrites != null) {
		_walkWrites.writes.push(sym);
		_walkWrites.writeValues.push(value);
	}
	const seen = _tables.tempWrites.get(sym);
	_tables.tempWrites.set(sym, seen == null ? 1 : seen + 1);
	if (seen == null) _tables.tempWriteUnits.set(sym, _walkUnit);
	const target = closurePairTarget(value);
	if (target != null) _tables.closureTargets.set(sym, target);
	if (lowerRowsOn() && hasSymbolKey(sym)) {
		if (target != null && hasFlag(target, SymbolFlag.ImportC)) throw new Error(`internal: raise rows: '${sym.name}' binds a closure over the extern '${target.name}'`);
		_sharedWriteRows.push(`W\t${lowerSymKey(sym)}\t${lowerSymKeyOf(target)}\t${verdictLetter(verdictApartFromBodies(target, []))}`);
		_sharedWriteUnits.push(_walkUnit);
	}
}

function noteTempWrites(node: Node): void {
	if (node.kind == NodeKind.VariableDecl) {
		const d = node.data as VariableDeclData;
		if (node.resolvedSym != null && tracksWrites(node.resolvedSym!) && d.initializer != null && d.initializer.kind != NodeKind.NullLiteral) {
			noteTempWrite(node.resolvedSym!, d.initializer);
		}
	} else if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		const sym = tempOf(d.left);
		if (sym != null) noteTempWrite(sym, d.operator == "=" ? d.right : null);
	} else if (node.kind == NodeKind.OutExpr) {
		const sym = tempOf((node.data as OutExprData).outArg);
		if (sym != null) noteTempWrite(sym, null);
	} else if (node.kind == NodeKind.HiddenAddr) {
		const sym = tempOf((node.data as HiddenDerefData).expr);
		if (sym != null) noteTempWrite(sym, null);
	} else if (node.kind == NodeKind.CallExpr) {
		const sym = tempOf(externHookDestination(node));
		if (sym != null) noteTempWrite(sym, null);
	}
}

function externHookDestination(call: Node): Node | null {
	const d = call.data as CallExprData;
	const sym = d.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.ImportC) || d.arguments.length == 0) return null;
	if (hasFlag(sym, SymbolFlag.DestroyOp) || hasFlag(sym, SymbolFlag.WasMovedOp)) return null;
	return d.arguments[0];
}

function calleeTarget(tables: Readonly<RaiseTables>, call: Readonly<Node>, unit: int32): Readonly<Symbol | null> {
	if ((call.data as CallExprData).callee.kind == NodeKind.CallExpr) return null;
	const sym = (call.data as CallExprData).callee.resolvedSym;
	if (sym == null) return closurePairTarget((call.data as CallExprData).callee);
	if (hasFlag(sym, SymbolFlag.DestroyOp)) return destroyRoutine(tables, (call.data as CallExprData).callee.resolvedSym!, (call.data as CallExprData).arguments) ?? (call.data as CallExprData).callee.resolvedSym;
	if (isOverloadSignature(sym)) return implementationOf(call);
	const bound = tables.closureTargets.readonlyGet(sym);
	return bound != null && tables.tempWrites.readonlyGet(sym) == 1 && !writtenApart(tables, sym, unit) ? tables.closureTargets.readonlyGet((call.data as CallExprData).callee.resolvedSym!) : (call.data as CallExprData).callee.resolvedSym;
}

function writtenApart(tables: Readonly<RaiseTables>, sym: Readonly<Symbol>, unit: int32): boolean {
	const writer = tables.tempWriteUnits.readonlyGet(sym);
	return unit >= 0 && writer != null && unitsApart(tables, writer, unit);
}

function unitsApart(tables: Readonly<RaiseTables>, owner: int32, asker: int32): boolean {
	return owner != asker && owner < tables.reloadable.length && tables.reloadable[owner];
}

function readsApart(tables: Readonly<RaiseTables>, owner: int32, asker: int32): boolean {
	return unitsApart(tables, owner, asker) && !(asker < tables.views.length && tables.views[asker].has(tables.unitPaths[owner]));
}

function isOverloadSignature(sym: Readonly<Symbol>): boolean {
	return hasFlag(sym, SymbolFlag.OverloadSig) && !hasFlag(sym, SymbolFlag.ImportC);
}

function implementationOf(call: Readonly<Node>): Readonly<Symbol | null> {
	return call.resolvedSym != null && !isOverloadSignature(call.resolvedSym) ? call.resolvedSym : null;
}

// A routine value handed to an extern can be called from inside it, unless the extern's parameter
// there is a NoThrow function type: the conversion already refused a value that raises.
function passesRoutine(sym: Readonly<Symbol>, args: Readonly<Node[]>): boolean {
	const formals = sym.symbolType != null && sym.symbolType.kind == TypeKind.Function ? sym.symbolType.typeChildren : null;
	for (let i = 0; i < args.length; i++) {
		const t = args[i].nodeType;
		if (t == null || t.kind != TypeKind.Function) continue;
		if (formals == null || i >= formals.length || !isNoThrowValue(formals[i])) return true;
	}
	return false;
}

function isDispatched(sym: Readonly<Symbol>): boolean {
	const entry = dispatchEntryFor(_tables.dispatchRegistry, sym);
	if (entry == null) return false;
	return !entry.overloaded && dispatchOverridesFor(_tables.dispatchRegistry, entry.classSym, entry.methodName).length > 0;
}

function destroyRoutine(tables: Readonly<RaiseTables>, sym: Readonly<Symbol>, args: Readonly<Node[]>): Readonly<Symbol | null> {
	if (tables.bodies.has(sym) && !hasFlag(sym, SymbolFlag.ImportC)) return sym;
	if (args.length == 0 || args[0].nodeType == null) return null;
	return withBody(tables.bodies, releasedTypeDestroy(tables.ops, tables.roots, args[0].nodeType!));
}

function withBody(bodies: Readonly<HashSet<Symbol>>, op: Readonly<Symbol | null>): Readonly<Symbol | null> {
	return op != null && bodies.has(op) ? op : null;
}

// A class value is a ref whose destroy is lifted for the object it points at.
function releasedTypeDestroy(ops: Readonly<HashMap<string, Symbol>>, roots: Readonly<ModuleNameRoots>, t: Readonly<Type>): Readonly<Symbol | null> {
	return ownOrPointee(getOpByKeyIn(ops, roots, t, AttachedOp.AttachedDestructor), ops, roots, t);
}

function ownOrPointee(own: Readonly<Symbol | null>, ops: Readonly<HashMap<string, Symbol>>, roots: Readonly<ModuleNameRoots>, t: Readonly<Type>): Readonly<Symbol | null> {
	if (own != null || t.kind != TypeKind.Ref || t.typeReturn == null) return own;
	return getOpByKeyIn(ops, roots, t.typeReturn!, AttachedOp.AttachedDestructor);
}

function classifyCall(call: Readonly<Node>, unit: int32): CallRaise {
	return classifyCallTo(call, calleeTarget(_tables, call, unit));
}

// A callee whose type is a NoThrow function type raises nothing, whatever value it names (NIM-REF CK-156).
function classifyCallTo(call: Readonly<Node>, target: Readonly<Symbol | null>): CallRaise {
	const d = call.data as CallExprData;
	if (isNoThrowValue(d.callee.nodeType)) return CallRaise.Never;
	return classifyTarget(target, d.arguments);
}

function isNoThrowValue(t: Readonly<Type | null>): boolean {
	if (t == null) return false;
	const fn = peelTransparentInstance(t);
	return isNoThrowFunction(isMaybeType(fn) && fn.typeReturn != null ? peelTransparentInstance(fn.typeReturn) : fn);
}

// A `new` runs the constructor routine, so it raises as that routine does; one with no routine symbol keeps the check.
function classifyNew(node: Readonly<Node>): CallRaise {
	const sym = node.resolvedSym;
	if (sym != null && hasFlag(sym, SymbolFlag.ClassInit)) return classifyTarget(sym, (node.data as NewExprData).newArguments);
	return walkedClassOf(node) != null ? CallRaise.AsBody : CallRaise.Can;
}

function walkedClassOf(node: Readonly<Node>): Readonly<Symbol | null> {
	const callee = (node.data as NewExprData).newCallee;
	const cls = callee != null ? callee.resolvedSym : null;
	return cls != null && cls.symbolKind == SymbolKind.Class && _tables.bodies.has(cls) ? cls : null;
}

function walkedClassBaseOfSuperCall(call: Readonly<Node>, owner: int32): Symbol | null {
	const callee = (call.data as CallExprData).callee;
	if (owner < 0 || callee.kind != NodeKind.Identifier || (callee.data as IdentifierData).name != "super") return null;
	const cls = _order[owner].sym;
	return cls.symbolKind == SymbolKind.Class ? parentClassSymOf(cls) : null;
}

function newTarget(node: Readonly<Node>): Readonly<Symbol | null> {
	const sym = node.resolvedSym;
	return sym != null && hasFlag(sym, SymbolFlag.ClassInit) ? sym : walkedClassOf(node);
}

function classifyTarget(sym: Readonly<Symbol | null>, args: Readonly<Node[]>): CallRaise {
	const apart = verdictApartFromBodies(sym, args);
	return apart == CallRaise.AsBody && sym!.symbolKind != SymbolKind.Function && !_tables.bodies.has(sym!) ? CallRaise.Can : apart;
}

function verdictApartFromBodies(sym: Readonly<Symbol | null>, args: Readonly<Node[]>): CallRaise {
	if (sym == null) return CallRaise.Can;
	if (hasFlag(sym, SymbolFlag.Throws)) return CallRaise.Can;
	if (hasFlag(sym, SymbolFlag.DestroyOp)) return CallRaise.Never;
	if (isLiftedOp(sym)) return _tables.bodies.has(sym) ? CallRaise.AsBody : hasFlag(sym, SymbolFlag.NeverRaises) ? CallRaise.Never : CallRaise.Can;
	if (hasFlag(sym, SymbolFlag.NeverRaises)) return CallRaise.Never;
	if (hasFlag(sym, SymbolFlag.ImportC)) return passesRoutine(sym, args) ? CallRaise.Can : CallRaise.Never;
	if (hasFlag(sym, SymbolFlag.Async) || hasFlag(sym, SymbolFlag.StateMachine)) return CallRaise.Can;
	if (isDispatched(sym)) return CallRaise.Can;
	return CallRaise.AsBody;
}

// A destroy op stays Never only because onDestroy and onTrace refuse a throw (NO_THROW_HOOKS, NIM-REF AN-48).
function isLiftedOp(sym: Readonly<Symbol>): boolean {
	return (hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.WasMovedOp)) && !hasFlag(sym, SymbolFlag.DestroyOp) && !hasFlag(sym, SymbolFlag.ImportC);
}

export function liftedOpsMayRaise(): boolean {
	return _liftedOpsRaise;
}

const OP_RAISES_READ = "opRaises";

export function liftedOpMayRaise(op: Symbol): boolean {
	if (!isLiftedOp(op)) return false;
	const unit = _tables.bodyUnits.get(op);
	if (unit == null || !_tables.bodies.has(op)) return !hasFlag(op, SymbolFlag.NeverRaises);
	const raises = !_tables.raisesNothing.has(op);
	if (lowerReadsOn() && unit < _tables.unitPaths.length) recordLowerRead(_tables.unitPaths[unit], OP_RAISES_READ, lowerSymKey(op), raises ? "1" : "0");
	return raises;
}

function isNestedRoutine(node: Node): boolean {
	return node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ArrowFunction
		|| node.kind == NodeKind.FunctionExpr || node.kind == NodeKind.ClassDecl
		|| node.kind == NodeKind.ActorDecl || node.kind == NodeKind.TestDecl
		|| node.kind == NodeKind.MethodDecl;
}

function noteVerdict(verdict: CallRaise, target: int32, owner: int32): void {
	if (verdict == CallRaise.Can) _order[owner].raises = true;
	else if (verdict == CallRaise.AsBody) {
		if (target >= 0) _order[target].callers.push(owner);
		else _order[owner].raises = true;
	}
}

function resetWalk(): void {
	_routines = new HashMap<Symbol, RoutineInfo>();
	_order = [];
	_statementValues = [];
	_valueParents = [];
	_valueRaises = [];
	_openValue = -1;
	_calls = [];
	_callOwners = [];
	_callValues = [];
	_callTargets = [];
	_callVerdicts = [];
	_callUnits = [];
	_valueUnits = [];
	_walkUnit = 0;
	_walkInfo = null;
	_walkCaught = false;
	_walkInClass = false;
	_walkedClasses = [];
	_sharedWriteRows = [];
	_sharedWriteUnits = [];
	_repeatedBodies = [];
	_repeatedBodyUnits = [];
	_stoodEdges = [];
	_stoodEdgeUnits = [];
	_opKeys = null;
	_stoodRowKeys = new HashMap<RoutineInfo, string>();
	_stoodUnits = [];
	_opKeysNow = null;
	_callees = [];
	_callCallees = [];
	_heldUnits = [];
	_settledUnits = [];
}

function ownsRoutine(node: Node): boolean {
	if (node.kind == NodeKind.FunctionDecl) return (node.data as FunctionDeclData).fnBody != null;
	if (!_classesHoldRoutines) return false;
	if (node.kind == NodeKind.MethodDecl) return _walkInClass && (node.data as MethodDeclData).methodBody != null;
	return node.kind == NodeKind.ClassDecl && !node.flags.has(NodeFlag.ExternC);
}

function routineOf(node: Node): RoutineInfo | null {
	if (node.resolvedSym == null || !ownsRoutine(node)) return null;
	const sym = node.resolvedSym!;
	if (isOverloadSignature(sym)) return null;
	const seen = _routines.get(sym);
	if (_lateWalk) return seen != null && seen.unit == _walkUnit ? seen : null;
	if (seen != null) {
		seen.raises = true;
		_repeatedBodies.push(sym);
		_repeatedBodyUnits.push(_walkUnit);
		_walkRepeated = true;
		return null;
	}
	const info: RoutineInfo = { id: _order.length, sym: sym, unit: _walkUnit, raises: false, readsErrorFlag: false, callers: [], destroyCallers: [] };
	_routines.set(sym, info);
	_order.push(info);
	return info;
}

function statementValueOf(node: Node): Node | null {
	if (node.kind == NodeKind.ExprStmt) return (node.data as ExprStmtData).expr;
	if (node.kind == NodeKind.VariableDecl) return (node.data as VariableDeclData).initializer;
	if (node.kind == NodeKind.ReturnStmt) return (node.data as ReturnStmtData).argument;
	return null;
}

// A statement holds its value as its only child, so the value stays open for the statement's subtree
// and each call inside records the innermost open value; a raising call then marks the chain of values
// around it, so no value's subtree is walked a second time.
function openStatementValue(node: Node): void {
	const value = statementValueOf(node);
	if (value == null) return;
	_valueParents.push(_openValue);
	_valueRaises.push(false);
	_statementValues.push(value);
	_valueUnits.push(_walkUnit);
	_openValue = _statementValues.length - 1;
}

function noteCall(node: Node, info: RoutineInfo | null): void {
	if (node.kind != NodeKind.CallExpr && node.kind != NodeKind.NewExpr) return;
	_calls.push(node);
	_callValues.push(_openValue);
	_callOwners.push(info != null && !_walkCaught ? info.id : -1);
	_callUnits.push(_walkUnit);
}

function walkTry(node: Node, info: RoutineInfo): void {
	const d = node.data as TryCatchStmtData;
	info.readsErrorFlag = true;
	const caught = _walkCaught;
	_walkCaught = caught || d.hasCatchClause;
	walkProgram(d.tryBody);
	_walkCaught = caught;
	if (d.hasCatchClause) walkProgram(d.catchBody);
	else {
		_walkInfo = null;
		walkProgram(d.catchBody);
		_walkInfo = info;
	}
	walkProgram(d.finallyBody);
}

function noteRaiseSite(node: Node, info: RoutineInfo): void {
	if (node.kind == NodeKind.ThrowStmt || node.kind == NodeKind.AwaitExpr || node.kind == NodeKind.YieldExpr) {
		info.raises = true;
	}
}

function walkProgram(node: Node): void {
	if (node == null) return;
	const info = _walkInfo;
	const outerValue = _openValue;
	if (!_lateWalk) noteTempWrites(node);
	openStatementValue(node);
	noteCall(node, info);
	if (isNestedRoutine(node)) {
		const caught = _walkCaught;
		const inClass = _walkInClass;
		_walkInfo = routineOf(node);
		_walkCaught = false;
		_walkInClass = node.kind == NodeKind.ClassDecl && _walkInfo != null;
		_openValue = -1;
		if (_walkInClass) _walkedClasses.push(_walkInfo!);
		forEachChild(node, walkProgram);
		_walkInfo = info;
		_walkCaught = caught;
		_walkInClass = inClass;
	} else if (info != null && node.kind == NodeKind.TryCatchStmt) {
		walkTry(node, info);
	} else {
		if (info != null && !_walkCaught && !_lateWalk) noteRaiseSite(node, info);
		forEachChild(node, walkProgram);
	}
	_openValue = outerValue;
}

// A unit whose walk repeated a body another unit walked first depends on that unit, so it is held only when its walk stood alone.
function walkKeptUnit(program: Node, unit: int32, kept: HashMap<Node, KeptRaiseWalk>, next: HashMap<Node, KeptRaiseWalk>): void {
	const held = kept.get(program) ?? null;
	if (held != null && !heldRoutinesSeen(held)) {
		const r0 = replayKeptRoutines(held, unit);
		if (_settle && held.settled != null) _settledUnits.push(new HeldUnit(held, unit, r0, -1));
		else replayKeptCalls(held, unit, r0);
		next.set(program, held);
		return;
	}
	flowTally("raises.walked", 1);
	const r0 = _order.length;
	const c0 = _calls.length;
	const v0 = _statementValues.length;
	const k0 = _walkedClasses.length;
	const made = new KeptRaiseWalk();
	_walkRepeated = false;
	_walkWrites = made;
	for (const stmt of (program.data as ProgramData).programStmts) walkProgram(stmt);
	_walkWrites = null;
	if (_walkRepeated) return;
	for (let i = r0; i < _order.length; i += 1) {
		made.routines.push(_order[i].sym);
		made.routineRaises.push(_order[i].raises);
		made.routineReads.push(_order[i].readsErrorFlag);
	}
	for (let i = v0; i < _statementValues.length; i += 1) {
		made.values.push(_statementValues[i]);
		made.valueParents.push(_valueParents[i] < 0 ? -1 : (_valueParents[i] - v0) as int32);
	}
	for (let i = c0; i < _calls.length; i += 1) {
		made.calls.push(_calls[i]);
		made.callOwners.push(_callOwners[i] < 0 ? -1 : (_callOwners[i] - r0) as int32);
		made.callValues.push(_callValues[i] < 0 ? -1 : (_callValues[i] - v0) as int32);
	}
	for (let i = k0; i < _walkedClasses.length; i += 1) made.classes.push((_walkedClasses[i].id - r0) as int32);
	if (_settle) _heldUnits.push(new HeldUnit(made, unit, r0, c0));
	next.set(program, made);
}

function heldRoutinesSeen(held: KeptRaiseWalk): boolean {
	for (const sym of held.routines) if (_routines.has(sym)) return true;
	return false;
}

function replayKeptRoutines(held: KeptRaiseWalk, unit: int32): int32 {
	const r0 = _order.length;
	for (let i = 0; i < held.routines.length; i += 1) {
		const info: RoutineInfo = { id: _order.length, sym: held.routines[i], unit: unit, raises: held.routineRaises[i], readsErrorFlag: held.routineReads[i], callers: [], destroyCallers: [] };
		_routines.set(info.sym, info);
		_order.push(info);
	}
	for (let i = 0; i < held.writes.length; i += 1) noteTempWrite(held.writes[i], held.writeValues[i]);
	for (const at of held.classes) _walkedClasses.push(_order[r0 + at]);
	return r0 as int32;
}

function replayKeptCalls(held: KeptRaiseWalk, unit: int32, r0: int32): void {
	if (_settle) _heldUnits.push(new HeldUnit(held, unit, r0, _calls.length as int32));
	const v0 = _statementValues.length;
	for (let i = 0; i < held.values.length; i += 1) {
		_statementValues.push(held.values[i]);
		_valueParents.push(held.valueParents[i] < 0 ? -1 : (v0 + held.valueParents[i]) as int32);
		_valueRaises.push(false);
		_valueUnits.push(unit);
	}
	for (let i = 0; i < held.calls.length; i += 1) {
		_calls.push(held.calls[i]);
		_callValues.push(held.callValues[i] < 0 ? -1 : (v0 + held.callValues[i]) as int32);
		_callOwners.push(held.callOwners[i] < 0 ? -1 : (r0 + held.callOwners[i]) as int32);
		_callUnits.push(unit);
		if (_settle) held.calls[i].flags = held.calls[i].flags.excl(NodeFlag.RaisingCall).excl(NodeFlag.NonRaisingCall);
	}
}

function classifyWalkedCalls(propagate: boolean): void {
	for (let i = 0; i < _calls.length; i += 1) {
		const call = _calls[i];
		const isNew = call.kind == NodeKind.NewExpr;
		const callee = isNew ? newTarget(call) : walkedClassBaseOfSuperCall(call, _callOwners[i]) ?? calleeTarget(_tables, call, _callUnits[i]);
		if (callee != null) _callees.push(callee!);
		_callCallees.push(callee != null ? (_callees.length - 1) as int32 : -1);
		const classified = isNew ? classifyNew(call) : classifyCallTo(call, callee);
		const reached = classified == CallRaise.AsBody ? _routines.get(callee!) : null;
		const apart = reached != null && reloadsApart(reached, _callUnits[i]);
		const verdict = apart ? CallRaise.Can : classified;
		const target = apart ? null : reached;
		_callVerdicts.push(verdict);
		_callTargets.push(target != null ? target.id : -1);
		if (propagate && _callOwners[i] >= 0) noteVerdict(verdict, _callTargets[i], _callOwners[i]);
		if (propagate && _callOwners[i] >= 0 && !isNew && isDestroyCall(call)) noteDestroyCaller(callee, _callOwners[i], _callUnits[i]);
	}
}

function isDestroyCall(call: Readonly<Node>): boolean {
	const sym = (call.data as CallExprData).callee.resolvedSym;
	return sym != null && hasFlag(sym, SymbolFlag.DestroyOp);
}

function noteDestroyCaller(reached: Readonly<Symbol | null>, owner: int32, unit: int32): void {
	const info = reached != null ? _routines.get(reached!) : null;
	if (info == null) return;
	if (reloadsApart(info, unit)) _order[owner].readsErrorFlag = true;
	else info.destroyCallers.push(owner);
}

// A body in another reloadable unit can be replaced without recompiling this one, so a call into it is taken to raise, unless the unit is in the asker's view, whose settled facts the unit build reads (the unit rule of reloadsApart in writeEffects).
function reloadsApart(target: RoutineInfo, unit: int32): boolean {
	return readsApart(_tables, target.unit, unit);
}

function spreadErrorFlagReads(): void {
	const pending: RoutineInfo[] = [];
	for (const info of _order) {
		if (info.raises || info.readsErrorFlag) {
			info.readsErrorFlag = true;
			pending.push(info);
		}
	}
	while (pending.length > 0) {
		const done = pending.pop()!;
		for (const callerId of done.callers) markReadsErrorFlag(_order[callerId], pending);
		for (const callerId of done.destroyCallers) markReadsErrorFlag(_order[callerId], pending);
	}
	for (const info of _order) {
		if (!info.readsErrorFlag) _tables.leavesErrorFlagUnread.add(info.sym);
	}
}

function markReadsErrorFlag(info: RoutineInfo, pending: RoutineInfo[]): void {
	if (info.readsErrorFlag) return;
	info.readsErrorFlag = true;
	pending.push(info);
}

function raiseValue(index: int32): void {
	let v = index;
	while (v >= 0 && !_valueRaises[v]) {
		_valueRaises[v] = true;
		v = _valueParents[v];
	}
}

const FACT_FLAGS: SymbolFlag[] = [SymbolFlag.Throws, SymbolFlag.DestroyOp, SymbolFlag.NeverRaises, SymbolFlag.ImportC, SymbolFlag.Async, SymbolFlag.StateMachine, SymbolFlag.OverloadSig, SymbolFlag.ClassInit];

// Every whole-program fact classifyCallTo, calleeTarget and classifyNew read about a symbol: a read added there must be added here
// (or to boundTarget / the destroy types), or a settled unit keeps a stale verdict; checkSettledRaises catches the miss.
function raiseFactOf(sym: Readonly<Symbol>, unit: int32): string {
	let text = "";
	for (const flag of FACT_FLAGS) text += hasFlag(sym, flag) ? "1" : "0";
	const routine = _routines.get(sym);
	return `${text}${_tables.bodies.has(sym) ? 1 : 0}${isDispatched(sym) ? 1 : 0}${routine == null ? "-" : reloadsApart(routine, unit) ? "a" : "b"}`;
}

function boundTarget(tables: Readonly<RaiseTables>, sym: Readonly<Symbol>, unit: int32): Readonly<Symbol | null> {
	const bound = tables.closureTargets.readonlyGet(sym);
	return bound != null && tables.tempWrites.readonlyGet(sym) == 1 && !writtenApart(tables, sym, unit) ? tables.closureTargets.readonlyGet(sym) : null;
}

function sameSymbolAt(s: SettledRaises, at: int32, sym: Readonly<Symbol | null>): boolean {
	return at < 0 ? sym == null : sym != null && s.consulted[at] === sym;
}

function destroyArgType(call: Readonly<Node>): Readonly<Type | null> {
	if (call.kind != NodeKind.CallExpr) return null;
	const d = call.data as CallExprData;
	const sym = d.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.DestroyOp) || d.arguments.length == 0) return null;
	if (_tables.bodies.has(sym) && !hasFlag(sym, SymbolFlag.ImportC)) return null;
	return d.arguments[0].nodeType;
}

function settledHolds(s: SettledRaises, unit: int32): boolean {
	for (let i = 0; i < s.consulted.length; i += 1) {
		if (raiseFactOf(s.consulted[i], unit) != s.facts[i]) return false;
		if (!sameSymbolAt(s, s.bounds[i], boundTarget(_tables, s.consulted[i], unit))) return false;
	}
	for (let i = 0; i < s.destroyTypes.length; i += 1) if (!sameSymbolAt(s, s.destroyOps[i], releasedTypeDestroy(_tables.ops, _tables.roots, s.destroyTypes[i]))) return false;
	return true;
}

function standSettledUnits(): void {
	const standing: HeldUnit[] = [];
	for (const u of _settledUnits) {
		if (settledHolds(u.walk.settled!, u.unit)) standing.push(u);
		else replayKeptCalls(u.walk, u.unit, u.routineAt);
	}
	_settledUnits = standing;
}

function settledEdges(): void {
	for (const u of _settledUnits) {
		const s = u.walk.settled!;
		for (let i = 0; i < s.verdicts.length; i += 1) {
			const owner = u.walk.callOwners[i];
			if (owner < 0) continue;
			const target = s.targets[i];
			noteVerdict(s.verdicts[i], target != null ? _routines.get(target)!.id : -1, u.routineAt + owner);
			if (s.destroys[i] >= 0) noteDestroyCaller(s.consulted[s.destroys[i]], u.routineAt + owner, u.unit);
		}
	}
}

function markSettledUnits(): void {
	for (const u of _settledUnits) {
		const s = u.walk.settled!;
		let same = true;
		for (let j = 0; j < s.finals.length && same; j += 1) same = _routines.get(s.finals[j])!.raises == s.finalRaises[j];
		if (same) {
			while (_leftMarked.length <= u.unit) _leftMarked.push(false);
			_leftMarked[u.unit] = true;
			continue;
		}
		const walk = u.walk;
		const valueRaises: boolean[] = walk.values.map((v: Node): boolean => false);
		for (let i = 0; i < walk.calls.length; i += 1) {
			const verdict = s.verdicts[i];
			const target = s.targets[i];
			const raises = verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target == null || _routines.get(target)!.raises));
			walk.calls[i].flags = walk.calls[i].flags.excl(NodeFlag.RaisingCall).excl(NodeFlag.NonRaisingCall).incl(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall);
			let v = raises ? walk.callValues[i] : -1;
			while (v >= 0 && !valueRaises[v]) {
				valueRaises[v] = true;
				v = walk.valueParents[v];
			}
		}
		for (let i = 0; i < walk.values.length; i += 1) {
			const raises = valueRaises[i];
			walk.values[i].flags = walk.values[i].flags.excl(raises ? NodeFlag.CannotRaise : NodeFlag.CanRaise).incl(raises ? NodeFlag.CanRaise : NodeFlag.CannotRaise);
		}
		for (let j = 0; j < s.finals.length; j += 1) s.finalRaises[j] = _routines.get(s.finals[j])!.raises;
	}
}

function settleHeldUnits(): void {
	for (const u of _heldUnits) {
		const s = new SettledRaises();
		const at = new HashMap<Cursor<Readonly<Symbol>>, int32>();
		const consult = (sym: Readonly<Symbol | null>): int32 => {
			if (sym == null) return -1;
			const seen = at.get(sym!);
			if (seen != null) return seen;
			const index = s.consulted.length as int32;
			at.set(sym!, index);
			s.consulted.push(sym!);
			s.facts.push(raiseFactOf(sym!, u.unit));
			s.bounds.push(-1);
			s.bounds[index] = consult(boundTarget(_tables, sym!, u.unit));
			return index;
		};
		const finalSeen = new HashSet<Symbol>();
		for (let i = 0; i < u.walk.calls.length; i += 1) {
			const g = u.callAt + i;
			const call = _calls[g];
			const isNew = call.kind == NodeKind.NewExpr;
			const target = _callTargets[g] >= 0 ? _order[_callTargets[g]] : null;
			s.verdicts.push(_callVerdicts[g]);
			s.targets.push(target != null ? target.sym : null);
			const callee = _callCallees[g] >= 0 ? consult(_callees[_callCallees[g]]) : -1;
			s.destroys.push(_callOwners[g] >= 0 && !isNew && isDestroyCall(call) ? callee : -1);
			if (isNew) {
				consult(call.resolvedSym);
				const named = (call.data as NewExprData).newCallee;
				if (named != null) consult(named.resolvedSym);
			} else consult((call.data as CallExprData).callee.resolvedSym);
			const released = destroyArgType(call);
			if (released != null) {
				s.destroyTypes.push(released!);
				s.destroyOps.push(consult(releasedTypeDestroy(_tables.ops, _tables.roots, released!)));
			}
			if (target != null && !finalSeen.has(target.sym)) {
				finalSeen.add(target.sym);
				s.finals.push(target.sym);
				s.finalRaises.push(target.raises);
			}
		}
		u.walk.settled = s;
	}
}

let _checkSettled = false;

export function checkSettledRaises(on: boolean): void {
	_checkSettled = on;
}

function checkSettledUnits(): void {
	for (const u of _settledUnits) {
		const s = u.walk.settled!;
		for (let i = 0; i < u.walk.calls.length; i += 1) {
			const call = u.walk.calls[i];
			const owner = u.walk.callOwners[i] < 0 ? -1 : (u.routineAt + u.walk.callOwners[i]) as int32;
			const isNew = call.kind == NodeKind.NewExpr;
			const callee = isNew ? newTarget(call) : walkedClassBaseOfSuperCall(call, owner) ?? calleeTarget(_tables, call, u.unit);
			const classified = isNew ? classifyNew(call) : classifyCallTo(call, callee);
			const reached = classified == CallRaise.AsBody ? _routines.get(callee!) : null;
			const apart = reached != null && reloadsApart(reached, u.unit);
			const verdict = apart ? CallRaise.Can : classified;
			const target = apart ? null : reached;
			const raises = verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target == null || target.raises));
			const where = `unit ${u.unit} ${call.location.line}:${call.location.column}`;
			if (verdict != s.verdicts[i] || (target != null ? target.sym : null) !== s.targets[i]) throw new Error(`internal: the settled call at ${where} keeps another verdict than the whole walk gives`);
			if (!call.flags.has(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall) || call.flags.has(raises ? NodeFlag.NonRaisingCall : NodeFlag.RaisingCall)) throw new Error(`internal: the settled call at ${where} keeps raising=${!raises}, the whole walk gives raising=${raises}`);
		}
	}
}

export function raiseUnitsLeftMarked(): boolean[] {
	return _leftMarked;
}

function markWalkedCalls(fromRows: boolean[] | null): void {
	const marks: string[][] | null = _marking ? [] : null;
	if (marks != null) for (let u = 0; u < _markUnitCount; u += 1) marks.push([]);
	for (let i = 0; i < _calls.length; i += 1) {
		const verdict = _callVerdicts[i];
		const target = _callTargets[i];
		const raises = fromRows != null ? fromRows[i] : verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target < 0 || _order[target].raises));
		_calls[i].flags = _calls[i].flags.incl(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall);
		if (raises) raiseValue(_callValues[i]);
		if (marks != null) marks[_callUnits[i]].push(raises ? "r" : "n");
	}
	if (marks != null) for (const m of marks) m.push("|");
	for (let i = 0; i < _statementValues.length; i += 1) {
		const value = _statementValues[i];
		const raises = _valueRaises[i];
		value.flags = value.flags.excl(raises ? NodeFlag.CannotRaise : NodeFlag.CanRaise).incl(raises ? NodeFlag.CanRaise : NodeFlag.CannotRaise);
		if (marks != null) marks[_valueUnits[i]].push(raises ? "R" : "N");
	}
	if (marks != null) _marks = marks.map((m: string[]): string => m.join(""));
}

// With the marks captured, the pass after analysis keeps, per unit in its order, the raise verdict it wrote on each call and each statement value of that unit's tree: what the pass wrote into a tree, beside what the tree held when its unit was made.
export function captureRaiseMarks(on: boolean): void {
	_marksOn = on;
	_marks = [];
}

export function raiseMarks(): string[] {
	return _marks;
}

// The pass after analysis in the unit build keeps each walked unit's raise rows, so a later build can stand the unit by them.
export function keepRaiseRowsB(on: boolean): void {
	_rowsB = on;
}

// The flag each call of a standing unit gets, in its call order, from the flag rows it stored and the routines every unit settled: what markWalkedCalls writes on the calls of its tree.
function stoodCallMarks(stood: (StoodRaises | null)[]): string[] {
	const out: string[] = [];
	const byKey = new HashMap<string, RoutineInfo>();
	const inUnit = new HashMap<string, RoutineInfo>();
	for (const info of _order) {
		const key = _stoodRowKeys.get(info) ?? rowKey(info.sym, info.unit);
		const scoped = scopedKey(key, info.unit);
		if (!byKey.has(scoped)) byKey.set(scoped, info);
		const own = `${info.unit}#${key}`;
		if (!inUnit.has(own)) inUnit.set(own, info);
	}
	const routineOfKey = (unit: int32, key: string): RoutineInfo | null => key == "-" ? null : inUnit.get(`${unit}#${key}`) ?? byKey.get(scopedKey(key, unit)) ?? null;
	for (let unit: int32 = 0; unit < stood.length; unit += 1) {
		const s = stood[unit];
		if (s == null) {
			out.push("");
			continue;
		}
		const flags: string[] = [];
		for (const row of s.rows) {
			if (!row.startsWith("F\t")) continue;
			if (row == "F\tC" || row == "F\tN") {
				flags.push(row == "F\tC" ? "r" : "n");
				continue;
			}
			const f = row.split("\t");
			let verdict = f[1];
			let reached: RoutineInfo | null = verdict == "B" ? routineOfKey(unit, f[2]) : null;
			if (verdict == "V") {
				const v = stoodKeyed(unit, f[2])!;
				const bound = _tables.closureTargets.readonlyGet(v);
				if (bound != null && _tables.tempWrites.readonlyGet(v) == 1 && !writtenApart(_tables, v, unit)) {
					reached = _routines.get(bound as Symbol) ?? null;
					verdict = verdictLetter(verdictApartFromBodies(bound as Symbol, []));
				} else verdict = f[3];
			}
			const raises = verdict == "C" || (verdict == "B" && (reached == null || reloadsApart(reached!, unit) || reached!.raises));
			flags.push(raises ? "r" : "n");
		}
		out.push(flags.join(""));
	}
	return out;
}

let _opKeys: HashMap<string, Symbol> | null = null;
let _stoodRowKeys = new HashMap<RoutineInfo, string>();
// A row names one of its unit's own top-level routines, else one of its locals, instances, lifted hooks or written variables, else a routine another unit declares, else any symbol of the unit.
// Every key spells its symbol's name between separators, so only the symbols carrying a name the key holds are spelled; one whose name a key need not spell is always a candidate.
export class UnitKeys {
	syms: Symbol[] = [];
	own: Symbol[] = [];
	others: (key: string) => Symbol | null = (key: string): Symbol | null => null;
	byName: HashMap<string, int32[]> | null = null;
	always: int32[] = [];
	ops: int32[] = [];
	ownKeyed: HashMap<string, Symbol> | null = null;
	ownLoose = new HashSet<Symbol>();
	ownOps: HashMap<string, Symbol> | null = null;
	spelled = new HashMap<int32, string>();
	found = new HashMap<string, Symbol>();
	opKeys: HashMap<Symbol, string> | null = null;
}

// A local's key spells its flags and type, which the passes rewrite, so each pass spells it afresh; a fixed key is spelled once per build.
export function freshUnitKeys(u: UnitKeys, opKeys: HashMap<Symbol, string>): void {
	u.opKeys = opKeys;
	u.spelled = new HashMap<int32, string>();
	u.found = new HashMap<string, Symbol>();
}

const KEY_SEPARATORS: readonly string[] = [":", ".", "@", "#"];

function indexUnitNames(u: UnitKeys): HashMap<string, int32[]> {
	const byName = new HashMap<string, int32[]>();
	for (let i = 0; i < u.syms.length; i += 1) {
		const sym = u.syms[i];
		if (hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.DestroyOp)) u.ops.push(i as int32);
		if (sym.typeParamOwner != null || sym.name == "" || KEY_SEPARATORS.some((c: string): boolean => sym.name.includes(c))) {
			u.always.push(i as int32);
			continue;
		}
		const at = byName.get(sym.name);
		if (at != null) at.push(i as int32);
		else byName.set(sym.name, [i as int32]);
	}
	return byName;
}

function keyNames(key: string): string[] {
	const names: string[] = [];
	let from = 0;
	for (let i = 0; i <= key.length; i += 1) {
		if (i < key.length && !KEY_SEPARATORS.includes(key.charAt(i))) continue;
		if (i > from) names.push(key.substring(from, i));
		from = i + 1;
	}
	return names;
}

function spellAt(u: UnitKeys, i: int32): string {
	const held = u.spelled.get(i);
	if (held != null) return held;
	const key = keyIsFixed(u.syms[i]) ? lowerSymKey(u.syms[i]) : lateRowKey(u.syms[i]);
	u.spelled.set(i, key);
	return key;
}

function keyedLocally(sym: Symbol): boolean {
	const op = hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.DestroyOp);
	return op || !hasSymbolKey(sym) || sym.instantiatedFrom != null || tracksWrites(sym);
}

function opKeyMatches(u: UnitKeys, sym: Symbol, key: string): boolean {
	if (!key.startsWith("O:") || !(hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.DestroyOp))) return false;
	const k = u.opKeys!.get(sym) ?? null;
	return k != null && `O:${k}` == key;
}

export function unitKeyed(u: UnitKeys, key: string): Symbol | null {
	const held = u.found.get(key) ?? null;
	if (held != null) return held;
	const sym = keyedInUnit(u, key);
	if (sym != null) u.found.set(key, sym);
	return sym;
}

function keyedInUnit(u: UnitKeys, key: string): Symbol | null {
	if (u.ownKeyed == null) {
		const keyed = new HashMap<string, Symbol>();
		for (const sym of u.own) {
			if (keyIsFixed(sym)) keyed.set(lowerSymKey(sym), sym);
			else u.ownLoose.add(sym);
		}
		u.ownKeyed = keyed;
	}
	if (key.startsWith("O:") && u.ownOps == null) {
		const ops = new HashMap<string, Symbol>();
		for (const sym of u.own) {
			if (!hasFlag(sym, SymbolFlag.GeneratedOp)) continue;
			const k = u.opKeys!.get(sym) ?? null;
			if (k != null) ops.set(`O:${k}`, sym);
		}
		u.ownOps = ops;
	}
	const own = (key.startsWith("O:") ? u.ownOps!.get(key) ?? null : null) ?? u.ownKeyed!.get(key) ?? null;
	if (own != null) return own;
	if (u.byName == null) u.byName = indexUnitNames(u);
	const at: int32[] = u.always.slice();
	for (const name of keyNames(key)) {
		const named = u.byName!.get(name);
		if (named != null) for (const i of named) at.push(i);
	}
	if (key.startsWith("O:")) for (const i of u.ops) at.push(i);
	at.sort((x: int32, y: int32): number => x - y);
	let local: Symbol | null = null;
	let ownLoose: Symbol | null = null;
	for (let k = 0; k < at.length; k += 1) {
		if (k > 0 && at[k] == at[k - 1]) continue;
		const sym = u.syms[at[k]];
		const loose = u.ownLoose.has(sym);
		if (!loose && !keyedLocally(sym)) continue;
		if (spellAt(u, at[k]) != key && !opKeyMatches(u, sym, key)) continue;
		if (loose) ownLoose = sym;
		else local = sym;
	}
	if (ownLoose != null) local = ownLoose;
	if (local != null) return local;
	const other = u.others(key);
	if (other != null) return other;
	for (const i of at) if (spellAt(u, i) == key) return u.syms[i];
	return null;
}

let _stoodUnits: (UnitKeys | null)[] = [];
let _opKeysNow: HashMap<Symbol, string> | null = null;

// A row names a symbol its unit holds, or a lifecycle routine the destroy of a released type reaches, which only the hook table holds.
function stoodKeyed(unit: int32, key: string): Symbol | null {
	if (key == "-") return null;
	let sym = unit < _stoodUnits.length && _stoodUnits[unit] != null ? unitKeyed(_stoodUnits[unit]!, key) : null;
	if (sym == null) {
		if (_opKeys == null) {
			const keyed = new HashMap<string, Symbol>();
			_tables.ops.forEach((op: Symbol, name: string): void => {
				keyed.set(lowerSymKeyOf(op), op);
				const k = opKeyOfSym(op);
				if (k != null) keyed.set(`O:${k}`, op);
			});
			_opKeys = keyed;
		}
		sym = _opKeys!.get(key) ?? null;
	}
	if (sym == null) throw new Error(`internal: the stored raise rows of unit ${unit} name '${key}', which its stage-T unit does not hold`);
	return sym;
}

// The unit's routines enter in its place in the walk order, as its walk would make them: a body an earlier unit walked is repeated here.
// Its calls wait for every unit, since whether a call's routine is in another unit is known only then.
function standUnit(unit: int32, stood: StoodRaises): void {
	while (_stoodUnits.length <= unit) _stoodUnits.push(null);
	if (_opKeysNow == null) _opKeysNow = opKeysOfSyms();
	freshUnitKeys(stood.keys, _opKeysNow!);
	_stoodUnits[unit] = stood.keys;
	for (const row of stood.rows) {
		if (row.startsWith("F\t")) continue;
		const f = row.split("\t");
		if (f[0] == "R") {
			const sym = stoodKeyed(unit, f[1])!;
			const seen = _routines.get(sym);
			if (seen != null) {
				seen.raises = true;
				_repeatedBodies.push(sym);
				_repeatedBodyUnits.push(unit);
				continue;
			}
			const info: RoutineInfo = { id: _order.length, sym: sym, unit: unit, raises: f[2] == "1", readsErrorFlag: f[3] == "1", callers: [], destroyCallers: [] };
			_routines.set(sym, info);
			_order.push(info);
			_stoodRowKeys.set(info, f[1]);
		} else if (f[0] == "W") {
			const sym = stoodKeyed(unit, f[1])!;
			const seen = _tables.tempWrites.get(sym);
			_tables.tempWrites.set(sym, seen == null ? 1 : seen + 1);
			if (seen == null) _tables.tempWriteUnits.set(sym, unit);
			const target = stoodKeyed(unit, f[2]);
			if (target != null) _tables.closureTargets.set(sym, target);
		} else if (f[0] != "F") {
			if (f[0] == "V") stoodKeyed(unit, f[2]);
			_stoodEdges.push(row);
			_stoodEdgeUnits.push(unit);
		}
	}
}

// The calls of the units that stand by their rows, with the verdicts their walk gives once every unit is in. A row names a routine by its
// key, as the rows of every unit settle it: the first routine of the key in the walk order, a key of a symbol no other unit names in that unit's scope.
function standEdges(): void {
	if (_stoodEdges.length == 0) return;
	const byKey = new HashMap<string, RoutineInfo>();
	const inUnit = new HashMap<string, RoutineInfo>();
	for (const info of _order) {
		const key = _stoodRowKeys.get(info) ?? rowKey(info.sym, info.unit);
		const scoped = scopedKey(key, info.unit);
		if (!byKey.has(scoped)) byKey.set(scoped, info);
		const own = `${info.unit}#${key}`;
		if (!inUnit.has(own)) inUnit.set(own, info);
	}
	const routineOfKey = (unit: int32, key: string): RoutineInfo | null => key == "-" ? null : inUnit.get(`${unit}#${key}`) ?? byKey.get(scopedKey(key, unit)) ?? null;
	for (let i = 0; i < _stoodEdges.length; i += 1) {
		const unit = _stoodEdgeUnits[i];
		const f = _stoodEdges[i].split("\t");
		const owner = inUnit.get(`${unit}#${f[1]}`) ?? null;
		if (owner == null || owner.unit != unit) throw new Error(`internal: the stored raise rows of unit ${unit} give a call to the routine '${f[1]}', which the unit does not own`);
		let verdict = f[0];
		let reached: RoutineInfo | null = f.length > 2 && f[0] != "V" && f[0] != "D" ? routineOfKey(unit, f[2]) : null;
		if (verdict == "V") {
			const v = stoodKeyed(unit, f[2])!;
			const bound = _tables.closureTargets.readonlyGet(v);
			if (bound != null && _tables.tempWrites.readonlyGet(v) == 1 && !writtenApart(_tables, v, unit)) {
				reached = _routines.get(bound as Symbol) ?? null;
				verdict = verdictLetter(verdictApartFromBodies(bound as Symbol, []));
			} else verdict = f[3];
		}
		if (verdict == "C") owner.raises = true;
		else if (verdict == "B") {
			if (reached == null || readsApart(_tables, reached.unit, unit)) owner.raises = true;
			else reached.callers.push(owner.id);
		} else if (verdict == "D") {
			const destroy = routineOfKey(unit, f[2]);
			const released = routineOfKey(unit, f[4]);
			reached = destroy != null && f[3] == "0" ? destroy : released != null ? released : destroy;
			if (reached == null) continue;
			if (readsApart(_tables, reached.unit, unit)) owner.readsErrorFlag = true;
			else reached.destroyCallers.push(owner.id);
		} else if (verdict != "N") throw new Error(`internal: a stored raise row of unit ${unit} has the verdict '${verdict}'`);
	}
}

// The raise reads a standing unit's walk would take: each read it stored, its callee's verdict now; a read of a routine no unit holds a body of is left to its producer.
// Its analysis's reads of a lifted op's verdict are taken again with the verdict now, apart from the walk's, which the oracle holds against the walk of its tree.
function recordStoodRaiseReads(unitPaths: string[], stood: (StoodRaises | null)[]): void {
	let keyed: HashMap<string, RoutineInfo> | null = null;
	let named: HashSet<string> | null = null;
	for (let unit = 0; unit < stood.length; unit += 1) {
		const s = stood[unit];
		if (s == null) continue;
		if (keyed == null) {
			keyed = new HashMap<string, RoutineInfo>();
			named = new HashSet<string>();
			for (const info of _order) {
				const key = lowerSymKeyOf(info.sym);
				if (!keyed.has(key)) keyed.set(key, info);
				named.add(`${info.sym.modulePath}:${info.sym.name}`);
			}
		}
		const before = enterLowerReads(unitPaths[unit]);
		for (const row of s.reads) {
			const at = row.indexOf("\t");
			const last = row.lastIndexOf("\t");
			const kind = row.substring(0, at);
			if (kind != "raises" && kind != OP_RAISES_READ) continue;
			const key = row.substring(at + 1, last);
			const value = row.substring(last + 1);
			if (kind == OP_RAISES_READ) {
				const info = keyed!.get(key);
				if (info != null) recordLowerRead(unitPaths[info.unit], OP_RAISES_READ, key, info.raises ? "1" : "0");
				continue;
			}
			let producer = "";
			let now = "";
			if (value.endsWith("-")) {
				if (named!.has(key)) continue;
				producer = key.substring(0, key.lastIndexOf(":"));
				now = value;
			} else {
				const info = keyed!.get(key);
				if (info == null) continue;
				producer = unitPaths[info.unit];
				now = `${value.substring(0, value.length - 1)}${info.raises ? "1" : "0"}`;
			}
			if (_stoodReadsCapture == null) recordLowerRead(producer, "raises", key, now);
			else if (producer != unitPaths[unit]) _stoodReadsCapture!.push(`${unitPaths[unit]}\traises\t${key}\t${now}`);
		}
		leaveLowerReads(before);
	}
}

// What the raise inference settled, one line per walked or standing routine and written module variable, for the oracle that compares a build whose units stand by their rows with the walk of every tree.
export function raiseProducts(): string[] {
	const lines: string[] = [];
	for (const sym of _tables.bodies) lines.push(`R\t${lowerSymKeyOf(sym)}\t${_tables.raisesNothing.has(sym) ? 0 : 1}\t${_tables.leavesErrorFlagUnread.has(sym) ? 0 : 1}\t${_tables.bodyUnits.get(sym) ?? -1}`);
	_tables.tempWrites.forEach((n: int32, sym: Symbol): void => {
		if (!hasSymbolKey(sym)) return;
		const bound = _tables.closureTargets.readonlyGet(sym);
		lines.push(`W\t${lowerSymKeyOf(sym)}\t${n}\t${_tables.tempWriteUnits.get(sym) ?? -1}\t${bound != null ? lowerSymKeyOf(bound as Symbol) : "-"}`);
	});
	lines.sort();
	return lines;
}

function unseenOrRaisingBaseRaisesDerived(): void {
	for (const derived of _walkedClasses) {
		const parent = parentClassSymOf(derived.sym);
		if (parent == null) continue;
		const base = _routines.get(parent);
		if (base == null || reloadsApart(base, derived.unit)) derived.raises = true;
		else base.callers.push(derived.id);
	}
}

// The key a row written after this pass names a symbol by, read back before it runs: a lifted operation's local spelling leaves out the verdict this pass sets on it.
export function lateRowKey(sym: Readonly<Symbol>): string {
	if (hasSymbolKey(sym) || !isLiftedOp(sym)) return lowerSymKeyOf(sym);
	return localKeyText(sym.symFlags.excl(SymbolFlag.NeverRaises).toItems().join(","), sym, lowerTypeKey(sym.symbolType));
}

export function unitRowKey(sym: Readonly<Symbol>, unit: int32, home: int32, rows: string): string {
	if (hasSymbolKey(sym)) return lowerSymKeyOf(sym);
	const op = opKeyOfSym(sym);
	if (op != null) return `O:${op}`;
	if (home >= 0 && home != unit) throw new Error(`internal: ${rows} rows: unit ${unit} names '${sym.name}', a routine only unit ${home} can name`);
	return lateRowKey(sym);
}

function rowKey(sym: Readonly<Symbol> | null, unit: int32): string {
	if (sym == null) return "-";
	const body = _routines.get(sym);
	return unitRowKey(sym, unit, body == null ? -1 : body.unit, "raise");
}

export function scopedKey(key: string, unit: int32): string {
	return key.startsWith("L:") ? `${unit}#${key}` : key;
}

function verdictSpec(target: Readonly<Symbol | null>, verdict: CallRaise, unit: int32): string[] {
	if (verdict == CallRaise.Can || (verdict == CallRaise.AsBody && target!.symbolKind != SymbolKind.Function)) return ["C"];
	if (verdict == CallRaise.AsBody) return ["B", rowKey(target, unit)];
	return ["N"];
}

function verdictLetter(verdict: CallRaise): string {
	return verdict == CallRaise.Can ? "C" : verdict == CallRaise.AsBody ? "B" : "N";
}

// What each unit's tree alone adds to the raise facts, one list of rows per unit: R a routine with what its own body
// decides, C a call that raises whatever any body does, B a call that raises as a routine's body does, D a destroy call
// with the two routines it may reach, W a write to a module variable with the closure it binds, V a call through one.
// With `flagRows` every call, owned or not, also has an F row naming the verdict its flag follows (C, B, V or N), in call order.
function raiseRows(units: int32, flagRows: boolean, wanted: boolean[] | null): string[][] {
	const rows: string[][] = [];
	for (let u: int32 = 0; u < units; u += 1) rows.push([]);
	for (const info of _order) if (wanted == null || wanted[info.unit]) rows[info.unit].push(`R\t${rowKey(info.sym, info.unit)}\t${info.raises ? 1 : 0}\t${info.readsErrorFlag ? 1 : 0}`);
	for (let i = 0; i < _repeatedBodies.length; i += 1) if (wanted == null || wanted[_repeatedBodyUnits[i]]) rows[_repeatedBodyUnits[i]].push(`R\t${rowKey(_repeatedBodies[i], _repeatedBodyUnits[i])}\t1\t0`);
	for (let i = 0; i < _sharedWriteRows.length; i += 1) if (wanted == null || wanted[_sharedWriteUnits[i]]) rows[_sharedWriteUnits[i]].push(_sharedWriteRows[i]);
	for (let i = 0; i < _calls.length; i += 1) {
		const owned = _callOwners[i] >= 0;
		if (!owned && !flagRows) continue;
		const unit = _callUnits[i];
		if (wanted != null && !wanted[unit]) continue;
		const out = rows[unit];
		const owner = owned ? rowKey(_order[_callOwners[i]].sym, unit) : "-";
		const call = _calls[i];
		let spec: string[];
		let flag: string[];
		if (call.kind == NodeKind.NewExpr) {
			const init = call.resolvedSym != null && hasFlag(call.resolvedSym!, SymbolFlag.ClassInit) ? call.resolvedSym : null;
			spec = verdictSpec(init, verdictApartFromBodies(init, (call.data as NewExprData).newArguments), unit);
			flag = spec;
		} else {
			const d = call.data as CallExprData;
			const sym = d.callee.resolvedSym;
			if (isNoThrowValue(d.callee.nodeType)) {
				spec = ["N"];
				flag = spec;
			} else if (d.callee.kind == NodeKind.CallExpr) {
				spec = ["C"];
				flag = spec;
			} else if (sym == null) {
				const pair = closurePairTarget(d.callee);
				spec = verdictSpec(pair, verdictApartFromBodies(pair, d.arguments), unit);
				flag = spec;
			} else if (hasFlag(sym, SymbolFlag.DestroyOp)) {
				const released = d.arguments.length > 0 && d.arguments[0].nodeType != null ? releasedTypeDestroy(_tables.ops, _tables.roots, d.arguments[0].nodeType!) : null;
				if (released != null && verdictApartFromBodies(released, d.arguments) != CallRaise.Never) throw new Error(`internal: raise rows: the destroy '${released.name}' of a released type is no destroy operation`);
				spec = ["D", rowKey(sym, unit), hasFlag(sym, SymbolFlag.ImportC) ? "1" : "0", rowKey(released, unit)];
				const target = calleeTarget(_tables, call, unit);
				flag = verdictSpec(target, classifyTarget(target, d.arguments), unit);
			} else if (isOverloadSignature(sym)) {
				const impl = implementationOf(call);
				spec = verdictSpec(impl, verdictApartFromBodies(impl, d.arguments), unit);
				flag = spec;
			} else if (tracksWrites(sym) && hasSymbolKey(sym)) {
				spec = ["V", lowerSymKey(sym), verdictApartFromBodies(sym, d.arguments) == CallRaise.Never ? "N" : "C"];
				flag = spec;
			} else {
				const bound = _tables.closureTargets.readonlyGet(sym);
				const target: Readonly<Symbol | null> = bound != null && _tables.tempWrites.readonlyGet(sym) == 1 ? bound : sym;
				spec = verdictSpec(target, verdictApartFromBodies(target, d.arguments), unit);
				flag = spec;
			}
		}
		if (owned && spec[0] != "N") out.push([spec[0], owner, ...spec.slice(1)].join("\t"));
		if (flagRows) out.push(["F", ...flag].join("\t"));
	}
	return rows;
}

class RaiseSettled {
	ids: HashMap<string, int32>;
	raises: boolean[];
	reads: boolean[];
	writes: HashMap<string, int32>;
	bound: HashMap<string, string[]>;
}

// What the rows alone settle: each routine's raises and error-flag reads, from every unit's seeds and call edges.
function settleRaiseRows(rows: string[][]): RaiseSettled {
	const ids = new HashMap<string, int32>();
	const raises: boolean[] = [];
	const reads: boolean[] = [];
	const callers: int32[][] = [];
	const destroyCallers: int32[][] = [];
	const writes = new HashMap<string, int32>();
	const bound = new HashMap<string, string[]>();
	const homes: int32[] = [];
	const writers = new HashMap<string, int32>();
	for (let unit: int32 = 0; unit < rows.length; unit += 1) {
		for (const row of rows[unit]) {
			const f = row.split("\t");
			if (f[0] == "R") {
				const key = scopedKey(f[1], unit);
				const seen = ids.get(key);
				if (seen != null) {
					raises[seen] = raises[seen] || f[2] == "1";
					reads[seen] = reads[seen] || f[3] == "1";
					continue;
				}
				ids.set(key, raises.length as int32);
				homes.push(unit);
				raises.push(f[2] == "1");
				reads.push(f[3] == "1");
				callers.push([]);
				destroyCallers.push([]);
			} else if (f[0] == "W") {
				const seen = writes.get(f[1]);
				writes.set(f[1], seen == null ? 1 : seen + 1);
				if (seen == null) writers.set(f[1], unit);
				if (f[2] != "-") bound.set(f[1], [scopedKey(f[2], unit), f[3]]);
			}
		}
	}
	for (let unit: int32 = 0; unit < rows.length; unit += 1) {
		for (const row of rows[unit]) {
			const f = row.split("\t");
			if (f[0] == "R" || f[0] == "W" || f[0] == "F") continue;
			const owner = ids.get(scopedKey(f[1], unit))!;
			let verdict = f[0];
			let target = f.length > 2 ? scopedKey(f[2], unit) : "";
			if (verdict == "V") {
				const closure = bound.get(f[2]);
				const apart = unitsApart(_tables, writers.get(f[2]) ?? unit, unit);
				verdict = closure != null && writes.get(f[2]) == 1 && !apart ? closure[1] : f[3];
				if (closure != null && !apart) target = closure[0];
			}
			if (verdict == "D") {
				const released = scopedKey(f[4], unit);
				const reached = ids.has(target) && f[3] == "0" ? target : ids.has(released) ? released : target;
				const at = ids.get(reached);
				if (at != null && readsApart(_tables, homes[at], unit)) reads[owner] = true;
				else if (at != null) destroyCallers[at].push(owner);
			} else if (verdict == "B") {
				const at = ids.get(target);
				if (at != null && !readsApart(_tables, homes[at], unit)) callers[at].push(owner);
				else raises[owner] = true;
			} else if (verdict == "C") raises[owner] = true;
		}
	}
	const pending: int32[] = [];
	for (let at: int32 = 0; at < raises.length; at += 1) if (raises[at]) pending.push(at);
	while (pending.length > 0) {
		for (const caller of callers[pending.pop()!]) {
			if (raises[caller]) continue;
			raises[caller] = true;
			pending.push(caller);
		}
	}
	for (let at: int32 = 0; at < raises.length; at += 1) {
		if (raises[at]) reads[at] = true;
		if (reads[at]) pending.push(at);
	}
	while (pending.length > 0) {
		const done = pending.pop()!;
		for (const edges of [callers[done], destroyCallers[done]]) {
			for (const caller of edges) {
				if (reads[caller]) continue;
				reads[caller] = true;
				pending.push(caller);
			}
		}
	}
	return { ids, raises, reads, writes, bound };
}

// The raise facts settled from the rows alone must be the ones the trees gave: a build that reuses a unit has its rows and not its tree.
function checkRaiseRows(rows: string[][], flagRows: boolean): void {
	const settled = settleRaiseRows(rows);
	const ids = settled.ids;
	const raises = settled.raises;
	const reads = settled.reads;
	if (flagRows) checkFlagRows(rows, settled);
	for (const info of _order) {
		const key = scopedKey(rowKey(info.sym, info.unit), info.unit);
		const at = ids.get(key)!;
		if (raises[at] != info.raises || reads[at] != info.readsErrorFlag) {
			throw new Error(`internal: raise rows settle '${key}' as raises=${raises[at]} readsErrorFlag=${reads[at]}, its trees as raises=${info.raises} readsErrorFlag=${info.readsErrorFlag}`);
		}
	}
}

// The flag each call carries, one per F row in call order, from its row and the settled raises of the routines the rows name.
function flagsFromRows(rows: string[][], settled: RaiseSettled): boolean[] {
	const flags: boolean[] = [];
	for (let unit: int32 = 0; unit < rows.length; unit += 1) {
		for (const row of rows[unit]) {
			const f = row.split("\t");
			if (f[0] != "F") continue;
			let verdict = f[1];
			let target = f.length > 2 ? scopedKey(f[2], unit) : "";
			if (verdict == "V") {
				const closure = settled.bound.get(f[2]);
				verdict = closure != null && settled.writes.get(f[2]) == 1 ? closure[1] : f[3];
				if (closure != null) target = closure[0];
			}
			const at = settled.ids.get(target);
			flags.push(verdict == "C" || (verdict == "B" && (at == null || settled.raises[at])));
		}
	}
	if (flags.length != _calls.length) throw new Error(`internal: raise rows hold ${flags.length} flag rows for ${_calls.length} calls`);
	return flags;
}

// The flag each call carries follows from its row and the settled raises of the routines the rows name.
function checkFlagRows(rows: string[][], settled: RaiseSettled): void {
	const flags = flagsFromRows(rows, settled);
	for (let call = 0; call < flags.length; call += 1) {
		const v = _callVerdicts[call];
		const t = _callTargets[call];
		const fromTrees = v == CallRaise.Can || (v == CallRaise.AsBody && (t < 0 || _order[t].raises));
		if (flags[call] != fromTrees) throw new Error(`internal: raise rows settle the call at ${_calls[call].location.line}:${_calls[call].location.column} of unit ${_callUnits[call]} as raising=${flags[call]}, its trees as raising=${fromTrees}`);
	}
}

function recordRaiseReads(unitPaths: string[]): void {
	let entered: int32 = -1;
	let before = "";
	for (let i = 0; i < _calls.length; i += 1) {
		const call = _calls[i];
		const callee = call.kind == NodeKind.NewExpr ? newTarget(call) : walkedClassBaseOfSuperCall(call, _callOwners[i]) ?? calleeTarget(_tables, call, _callUnits[i]);
		if (callee == null) continue;
		if (_callUnits[i] != entered) {
			if (entered >= 0) leaveLowerReads(before);
			entered = _callUnits[i];
			before = enterLowerReads(unitPaths[entered]);
		}
		const reached = _routines.get(callee);
		if (reached != null) recordLowerRead(unitPaths[reached.unit], "raises", lowerSymKey(reached.sym), `${_callVerdicts[i] as number}${reached.raises ? "1" : "0"}`);
		else recordLowerRead(callee.modulePath, "raises", `${callee.modulePath}:${callee.name}`, `${_callVerdicts[i] as number}-`);
	}
	if (entered >= 0) leaveLowerReads(before);
}

function recordRaiseReadsB(unitPaths: string[]): void {
	const reads: string[][] = [];
	for (let u = 0; u < unitPaths.length; u += 1) reads.push([]);
	for (let i = 0; i < _calls.length; i += 1) {
		const call = _calls[i];
		const callee = call.kind == NodeKind.NewExpr ? newTarget(call) : walkedClassBaseOfSuperCall(call, _callOwners[i]) ?? calleeTarget(_tables, call, _callUnits[i]);
		if (callee == null) continue;
		const reached = _routines.get(callee);
		if (reached != null) {
			if (reached.unit != _callUnits[i]) reads[_callUnits[i]].push(`raises\t${lowerSymKey(reached.sym)}\t${_callVerdicts[i] as number}${reached.raises ? "1" : "0"}`);
		} else if (callee.modulePath != unitPaths[_callUnits[i]]) reads[_callUnits[i]].push(`raises\t${callee.modulePath}:${callee.name}\t${_callVerdicts[i] as number}-`);
	}
	for (let u = 0; u < unitPaths.length; u += 1) recordUnitReadsB(unitPaths[u], reads[u]);
}

let _rowUnitsCollected = 0;

export function raiseRowUnitsCollected(): int32 {
	return _rowUnitsCollected;
}

// With `rowUnits` the rows are collected only for the units it names, the ones whose unit file is written; the reads oracle collects every unit.
// With `kept`, a kept session's walks by tree: a unit whose tree the session held at the last build takes that walk instead of walking the tree, and `kept` is left holding this build's trees.
// The rows the oracle and a stored unit take are made by the walk, so a build that makes them walks every tree.
export function inferRaises(programs: Node[], dispatchRegistry: DispatchRegistry, classesHoldRoutines: boolean = false, reloadable: boolean[] = [], unitPaths: string[] = [], pass: string = "raises", rowUnits: HashSet<string> | null = null, views: HashSet<string>[] = [], stood: (StoodRaises | null)[] = [], kept: HashMap<Node, KeptRaiseWalk> | null = null, settle: boolean = false): void {
	resetRaises(dispatchRegistry);
	resetWalk();
	_classesHoldRoutines = classesHoldRoutines;
	_tables.reloadable = reloadable;
	if (views.length > 0 && (views.length != programs.length || unitPaths.length != programs.length)) throw new Error(`internal: raises inference given ${views.length} unit views and ${unitPaths.length} paths for ${programs.length} units`);
	_tables.views = views;
	_tables.unitPaths = unitPaths;
	if (stood.length > 0) _keptRoutines = null;
	_keptCallFlags = null;
	if (stood.length > 0 && (stood.length != programs.length || (pass != "raises" && pass != "raisesB") || classesHoldRoutines)) throw new Error(`internal: raises inference given ${stood.length} standing units for ${programs.length} units in its ${pass} pass`);
	const fWalk = flowStart();
	const keptOn = kept != null && stood.length == 0 && !lowerRowsOn();
	_settle = keptOn && settle && !lowerReadsOn() && !lowerOracleOn() && !settleFromRows();
	_leftMarked = [];
	const keptNext = new HashMap<Node, KeptRaiseWalk>();
	for (let unit: int32 = 0; unit < programs.length; unit += 1) {
		const standing = stood.length > 0 ? stood[unit] : null;
		if (standing != null) {
			standUnit(unit, standing);
			continue;
		}
		const program = programs[unit];
		if (program == null) continue;
		_tables.programUnits.set(program, unit);
		_walkUnit = unit;
		if (keptOn) walkKeptUnit(program, unit, kept!, keptNext);
		else {
			flowTally("raises.walked", 1);
			for (const stmt of (program.data as ProgramData).programStmts) walkProgram(stmt);
		}
	}
	if (kept != null) {
		kept.clear();
		if (keptOn) keptNext.forEach((walk: KeptRaiseWalk, program: Node): void => { kept.set(program, walk); });
	}
	for (const info of _order) {
		_tables.bodies.add(info.sym);
		_tables.bodyUnits.set(info.sym, info.unit);
	}
	if (_settle) standSettledUnits();
	flowStop(`${pass}.walk`, fWalk);
	const fCollect = flowStart();
	const fromRows = settleFromRows() && pass == "raises" && !classesHoldRoutines && reloadable.length == 0;
	const rowsAvailable = (lowerRowsOn() || fromRows) && !classesHoldRoutines && (reloadable.length == 0 || pass == "raises" || (pass == "raisesB" && _rowsB));
	let wanted: boolean[] | null = null;
	if (rowUnits != null && !fromRows && !lowerOracleOn() && unitPaths.length == programs.length) wanted = unitPaths.map((path: string): boolean => rowUnits.has(path));
	if (stood.length > 0) wanted = stood.map((s: StoodRaises | null, unit: number): boolean => s == null && (wanted == null || wanted[unit]));
	if (rowsAvailable && pass != "raises") _rowUnitsCollected = wanted == null ? programs.length as int32 : wanted.filter((w: boolean): boolean => w).length as int32;
	const rows = rowsAvailable ? raiseRows(programs.length as int32, pass != "raises" || fromRows, wanted) : null;
	if (rows != null) for (let unit = 0; unit < stood.length; unit += 1) if (stood[unit] != null) rows[unit] = stood[unit]!.rows;
	flowStop(`${pass == "raises" ? "a" : "b"}.raiseRows.collect`, fCollect);
	const fClassify = flowStart();
	unseenOrRaisingBaseRaisesDerived();
	classifyWalkedCalls(!fromRows);
	standEdges();
	if (_settle) settledEdges();
	flowStop(`${pass}.classify`, fClassify);
	const fSpread = flowStart();
	if (fromRows) {
		const fSettle = flowStart();
		const settled = settleRaiseRows(rows!);
		for (const info of _order) {
			const at = settled.ids.get(scopedKey(rowKey(info.sym, info.unit), info.unit))!;
			info.raises = settled.raises[at];
			info.readsErrorFlag = settled.reads[at];
			if (!info.raises) _tables.raisesNothing.add(info.sym);
			if (!info.readsErrorFlag) _tables.leavesErrorFlagUnread.add(info.sym);
		}
		markWalkedCalls(flagsFromRows(rows!, settled));
		flowStop("a.raiseRows.settle", fSettle);
	} else {
		const pending: RoutineInfo[] = [];
		for (const info of _order) {
			if (info.raises) pending.push(info);
		}
		while (pending.length > 0) {
			const done = pending.pop()!;
			for (const callerId of done.callers) {
				const caller = _order[callerId];
				if (caller.raises) continue;
				caller.raises = true;
				pending.push(caller);
			}
		}
		for (const info of _order) {
			if (!info.raises) _tables.raisesNothing.add(info.sym);
		}
		spreadErrorFlagReads();
		flowStop(`${pass}.spread`, fSpread);
		const fMark = flowStart();
		_marking = _marksOn && pass != "raises";
		_markUnitCount = programs.length as int32;
		markWalkedCalls(null);
		if (_settle) markSettledUnits();
		if (_settle && _checkSettled) checkSettledUnits();
		flowStop(`${pass}.mark`, fMark);
		const callFlags = pass == "raisesB" && stood.length > 0 ? stoodCallMarks(stood) : null;
		_keptCallFlags = callFlags;
		if (_marking && callFlags != null) {
			for (let unit = 0; unit < stood.length; unit += 1) if (stood[unit] != null) _marks[unit] = `${callFlags[unit]}|`;
		}
		_marking = false;
		if (rows != null) {
			const fSettle = flowStart();
			if (lowerOracleOn() && reloadable.length == 0) checkRaiseRows(rows, pass != "raises");
			flowStop(`${pass == "raises" ? "a" : "b"}.raiseRows.settle`, fSettle);
		}
	}
	_liftedOpsRaise = false;
	for (const info of _order) {
		if (isLiftedOp(info.sym) && info.raises) _liftedOpsRaise = true;
		if (isLiftedOp(info.sym)) info.sym.symFlags = info.raises ? info.sym.symFlags.excl(SymbolFlag.NeverRaises) : info.sym.symFlags.incl(SymbolFlag.NeverRaises);
	}
	if (_settle) {
		const fSettle = flowStart();
		settleHeldUnits();
		flowStop(`${pass}.settle`, fSettle);
		flowTally(`${pass}.settled`, _leftMarked.filter((left: boolean): boolean => left).length);
	}
	_settle = false;
	if (rows != null && unitPaths.length == programs.length) for (let unit = 0; unit < rows.length; unit += 1) if (wanted == null || wanted[unit]) recordUnitFacts(pass, unitPaths[unit], rows[unit]);
	if (rows != null && unitPaths.length == programs.length) for (let unit = 0; unit < stood.length; unit += 1) if (stood[unit] != null) recordUnitFacts(pass, unitPaths[unit], stood[unit]!.rows);
	if (pass == "raises" && lowerReadsOn() && unitPaths.length == programs.length) recordRaiseReads(unitPaths);
	if (pass == "raises" && lowerReadsOn() && unitPaths.length == programs.length) recordStoodRaiseReads(unitPaths, stood);
	if (pass != "raises" && lowerReadsOn() && unitPaths.length == programs.length) recordRaiseReadsB(unitPaths);
	if (stood.length > 0) {
		_keptRoutines = _routines;
		_keptOrder = _order;
	}
	resetWalk();
}

// A unit that stood by its raise rows and is analysed after all: its tree, walked alone, takes the flags its calls get from the routines the whole program settled.
// With `check` the flags are only held against the ones the walk of every tree left, for the oracle.
export function markStoodUnit(program: Node, unit: int32, check: boolean = false): void {
	if (_keptRoutines == null) throw new Error(`internal: unit ${unit} stood by its raise rows and is analysed, and no settled routines are kept`);
	resetWalk();
	_routines = _keptRoutines!;
	_order = _keptOrder;
	_lateWalk = true;
	_walkUnit = unit;
	_tables.programUnits.set(program, unit);
	for (const stmt of (program.data as ProgramData).programStmts) walkProgram(stmt);
	classifyWalkedCalls(false);
	const stored = _keptCallFlags != null && unit < _keptCallFlags.length ? _keptCallFlags[unit] : null;
	if (check && stored != null) checkStoredCallFlags(storedCallFlags(stored, unit), unit);
	else if (check) checkWalkedCalls(unit);
	else if (stored != null) markWalkedCalls(storedCallFlags(stored, unit));
	else markWalkedCalls(null);
	_lateWalk = false;
	resetWalk();
}

// A call through a function value is settled from the values the whole program passes, which one tree walked alone does not see, so the pass after analysis gives each call of a standing unit the flag its stored row names, in call order.
function storedCallFlags(stored: string, unit: int32): boolean[] {
	if (stored.length != _calls.length) throw new Error(`internal: unit ${unit} stood by its raise rows holds ${stored.length} call flags, and its decoded tree has ${_calls.length} calls`);
	const flags: boolean[] = [];
	for (let i = 0; i < stored.length; i += 1) flags.push(stored.charAt(i) == "r");
	return flags;
}

function checkStoredCallFlags(flags: boolean[], unit: int32): void {
	for (let i = 0; i < _calls.length; i += 1) {
		if (!_calls[i].flags.has(flags[i] ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall)) throw new Error(`internal: unit ${unit} decoded after the pass after analysis flags the call at ${_calls[i].location.line}:${_calls[i].location.column} raising=${flags[i]}, the walk of every tree the other verdict`);
	}
}

// The call flags the pass after analysis took from each standing unit's rows, for the oracle that marks the walked tree of that unit as a decode after the pass would.
export function standingCallFlags(): string[] | null {
	return _keptCallFlags;
}

export function checkStoodTree(program: Node, unit: int32, flags: string[]): void {
	_keptCallFlags = flags;
	markStoodUnit(program, unit, true);
	_keptCallFlags = null;
}

function checkWalkedCalls(unit: int32): void {
	for (let i = 0; i < _calls.length; i += 1) {
		const verdict = _callVerdicts[i];
		const target = _callTargets[i];
		const raises = verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target < 0 || _order[target].raises));
		if (_calls[i].flags.has(raises ? NodeFlag.NonRaisingCall : NodeFlag.RaisingCall) || !_calls[i].flags.has(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall)) throw new Error(`internal: unit ${unit} marked alone gives the call at ${_calls[i].location.line}:${_calls[i].location.column} raising=${raises}, the walk of every tree the other verdict`);
		if (raises) raiseValue(_callValues[i]);
	}
	for (let i = 0; i < _statementValues.length; i += 1) {
		const raises = _valueRaises[i];
		if (!_statementValues[i].flags.has(raises ? NodeFlag.CanRaise : NodeFlag.CannotRaise)) throw new Error(`internal: unit ${unit} marked alone gives a statement at ${_statementValues[i].location.line}:${_statementValues[i].location.column} raising=${raises}, the walk of every tree the other verdict`);
	}
}

// The verdict the inference left on a call or `new`, so emission reads it instead of asking again.
export function inferredCallRaises(call: Readonly<Node>): boolean {
	if (call.flags.has(NodeFlag.RaisingCall)) return true;
	if (call.flags.has(NodeFlag.NonRaisingCall)) return false;
	throw new Error(`internal: a call at ${call.location.line}:${call.location.column} reached emission without a raises verdict`);
}

export function callMayRaise(call: Readonly<Node>): boolean {
	return classifyCall(call, -1) != CallRaise.Never;
}

export function newMayRaise(node: Readonly<Node>): boolean {
	return classifyNew(node) != CallRaise.Never;
}

// A value the inference never saw keeps the check after a top-level call.
export function statementCanRaise(value: Readonly<Node>): boolean {
	if (value == null) return false;
	if (value.flags.has(NodeFlag.CanRaise)) return true;
	if (value.flags.has(NodeFlag.CannotRaise)) return false;
	if (value.kind == NodeKind.CallExpr || value.kind == NodeKind.NewExpr) return true;
	if (value.kind != NodeKind.BinaryExpr) return false;
	const d = value.data as BinaryExprData;
	return d.operator == "=" && d.right != null && d.right.kind == NodeKind.CallExpr;
}

// True when running the body can neither set nor observe the error flag: every call is a
// never-raising runtime or lifecycle routine and nothing throws, awaits, nests a try or jumps out
// (a jump out of a finally drops the exception in flight, which the error scaffold clears).
export function bodyIsErrorBlind(node: Node | null, unit: int32 = -1): boolean {
	_blindBroken = false;
	_blindUnit = unit;
	blindStep(node);
	return !_blindBroken;
}

function blindStep(node: Node | null): void {
	if (_blindBroken || node == null || isNestedRoutine(node)) return;
	match (node.kind) {
		NodeKind.ThrowStmt | NodeKind.NewExpr | NodeKind.AwaitExpr | NodeKind.YieldExpr
			| NodeKind.TryCatchStmt | NodeKind.MacroInvocation
			| NodeKind.ReturnStmt | NodeKind.BreakStmt | NodeKind.ContinueStmt => { _blindBroken = true; return; },
		NodeKind.CallExpr => { if (classifyCall(node, _blindUnit) != CallRaise.Never || destroyReadsErrorFlag(node)) { _blindBroken = true; return; } },
		_ => {},
	};
	forEachChild(node, blindStep);
}

function destroyReadsErrorFlag(call: Readonly<Node>): boolean {
	if (!isDestroyCall(call)) return false;
	const d = call.data as CallExprData;
	const routine = destroyRoutine(_tables, d.callee.resolvedSym!, d.arguments);
	return routine != null && (bodyApart(routine, _blindUnit) || !_tables.leavesErrorFlagUnread.has(routine));
}

function bodyApart(sym: Readonly<Symbol>, unit: int32): boolean {
	if (unit < 0) return false;
	const owner = _tables.bodyUnits.readonlyGet(sym);
	if (owner == null) throw new Error(`internal: the walked body of '${sym.name}' has no unit`);
	return readsApart(_tables, owner, unit);
}

// Marks each finally block that runs without touching the error flag, so codegen reads the verdict
// off a node it only holds read-only.
export function markErrorBlindFinallies(program: Node | null): void {
	if (program == null) return;
	_finallyUnit = programUnitOf(program);
	markBlindFinallies(program);
}

function programUnitOf(program: Node): int32 {
	const unit = _tables.programUnits.get(program);
	if (unit != null) return unit;
	if (_tables.reloadable.length > 0) throw new Error(`internal: a module the raises inference did not walk asks which of its finally blocks leave the error flag alone`);
	return -1;
}

function markBlindFinallies(node: Node | null): void {
	if (node == null) return;
	if (node.kind == NodeKind.TryCatchStmt) {
		const fin = (node.data as TryCatchStmtData).finallyBody;
		if (fin != null && bodyIsErrorBlind(fin, _finallyUnit)) fin.flags = fin.flags.incl(NodeFlag.CannotRaise);
	}
	forEachChild(node, markBlindFinallies);
}

export function finallyIsErrorBlind(fin: Readonly<Node>): boolean {
	return fin.flags.has(NodeFlag.CannotRaise);
}
