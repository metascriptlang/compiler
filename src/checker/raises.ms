import { AttachedOp, Node, NodeKind, NodeFlag, ProgramData, FunctionDeclData, MethodDeclData, CallExprData, IdentifierData, NewExprData, TryCatchStmtData, ExprStmtData, VariableDeclData, ReturnStmtData, BinaryExprData, ObjectLiteralData, OutExprData, HiddenDerefData, Symbol, SymbolKind, Type, TypeKind } from "../ast/node";
import { Visit, anyDescendant, forEachChild } from "../ast/visitor";
import { hasFlag, SymbolFlag, parentClassSymOf, hasSymbolKey } from "./symbol";
import { isMaybeType, isNoThrowFunction, peelTransparentInstance } from "./types";
import { DispatchRegistry, dispatchEntryFor, dispatchOverridesFor } from "./context";
import { CallRaise, HeldUnit, KeptRaiseWalk, RaiseTables, RoutineInfo, SettledRaises, StoodRaises, UnitKeys, freshRaiseTables } from "./raisesState";
import { getOpByKeyIn, hookOps, opKeyOfSym, opKeysOfSyms } from "../codegen/c/types";
import { buildModuleNameRoots, ModuleNameRoots } from "../codegen/c/names";
import { enterLowerReads, leaveLowerReads, lowerOracleOn, lowerReadsOn, lowerRowsOn, settleFromRows, lowerSymKey, lowerSymKeyOf, localKeyText, lowerTypeKey, keyIsFixed, recordLowerRead, recordUnitFacts, recordUnitReadsB } from "../compiler/transam/lowerReads";
import { flowStart, flowStop, flowTally } from "../compiler/flows";

// The oracle takes the raise reads of the standing units into a list instead of the build's reads, to hold them against the walk's.
export function captureStoodRaiseReads(g: DispatchRegistry, into: string[] | null): void {
	const r = g.raises;
	r.stoodReadsCapture = into;
}




function resetRaises(g: DispatchRegistry): void {
	const r = g.raises;
	r.tables = freshRaiseTables(hookOps(), buildModuleNameRoots());
	r.liftedOpsRaise = true;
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

function noteTempWrite(g: DispatchRegistry, sym: Symbol, value: Node | null): void {
	const r = g.raises;
	if (r.walkWrites != null) {
		r.walkWrites.writes.push(sym);
		r.walkWrites.writeValues.push(value);
	}
	const seen = r.tables.tempWrites.get(sym);
	r.tables.tempWrites.set(sym, seen == null ? 1 : seen + 1);
	if (seen == null) r.tables.tempWriteUnits.set(sym, r.walkUnit);
	const target = closurePairTarget(value);
	if (target != null) r.tables.closureTargets.set(sym, target);
	if (lowerRowsOn() && hasSymbolKey(sym)) {
		if (target != null && hasFlag(target, SymbolFlag.ImportC)) throw new Error(`internal: raise rows: '${sym.name}' binds a closure over the extern '${target.name}'`);
		r.sharedWriteRows.push(`W\t${lowerSymKey(sym)}\t${lowerSymKeyOf(target)}\t${verdictLetter(verdictApartFromBodies(g, target, []))}`);
		r.sharedWriteUnits.push(r.walkUnit);
	}
}

function noteTempWrites(g: DispatchRegistry, node: Node): void {
	if (node.kind == NodeKind.VariableDecl) {
		const d = node.data as VariableDeclData;
		if (node.resolvedSym != null && tracksWrites(node.resolvedSym!) && d.initializer != null && d.initializer.kind != NodeKind.NullLiteral) {
			noteTempWrite(g, node.resolvedSym!, d.initializer);
		}
	} else if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		const sym = tempOf(d.left);
		if (sym != null) noteTempWrite(g, sym, d.operator == "=" ? d.right : null);
	} else if (node.kind == NodeKind.OutExpr) {
		const sym = tempOf((node.data as OutExprData).outArg);
		if (sym != null) noteTempWrite(g, sym, null);
	} else if (node.kind == NodeKind.HiddenAddr) {
		const sym = tempOf((node.data as HiddenDerefData).expr);
		if (sym != null) noteTempWrite(g, sym, null);
	} else if (node.kind == NodeKind.CallExpr) {
		const sym = tempOf(externHookDestination(node));
		if (sym != null) noteTempWrite(g, sym, null);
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

function isDispatched(g: DispatchRegistry, sym: Readonly<Symbol>): boolean {
	const entry = dispatchEntryFor(g, sym);
	if (entry == null) return false;
	return !entry.overloaded && dispatchOverridesFor(g, entry.classSym, entry.methodName).length > 0;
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

function classifyCall(g: DispatchRegistry, call: Readonly<Node>, unit: int32): CallRaise {
	const r = g.raises;
	return classifyCallTo(g, call, calleeTarget(r.tables, call, unit));
}

// A callee whose type is a NoThrow function type raises nothing, whatever value it names (NIM-REF CK-156).
function classifyCallTo(g: DispatchRegistry, call: Readonly<Node>, target: Readonly<Symbol | null>): CallRaise {
	const d = call.data as CallExprData;
	if (isNoThrowValue(d.callee.nodeType)) return CallRaise.Never;
	return classifyTarget(g, target, d.arguments);
}

function isNoThrowValue(t: Readonly<Type | null>): boolean {
	if (t == null) return false;
	const fn = peelTransparentInstance(t);
	return isNoThrowFunction(isMaybeType(fn) && fn.typeReturn != null ? peelTransparentInstance(fn.typeReturn) : fn);
}

// A `new` runs the constructor routine, so it raises as that routine does; one with no routine symbol keeps the check.
function classifyNew(g: DispatchRegistry, node: Readonly<Node>): CallRaise {
	const sym = node.resolvedSym;
	if (sym != null && hasFlag(sym, SymbolFlag.ClassInit)) return classifyTarget(g, sym, (node.data as NewExprData).newArguments);
	return walkedClassOf(g, node) != null ? CallRaise.AsBody : CallRaise.Can;
}

function walkedClassOf(g: DispatchRegistry, node: Readonly<Node>): Readonly<Symbol | null> {
	const r = g.raises;
	const callee = (node.data as NewExprData).newCallee;
	const cls = callee != null ? callee.resolvedSym : null;
	return cls != null && cls.symbolKind == SymbolKind.Class && r.tables.bodies.has(cls) ? cls : null;
}

function walkedClassBaseOfSuperCall(g: DispatchRegistry, call: Readonly<Node>, owner: int32): Symbol | null {
	const r = g.raises;
	const callee = (call.data as CallExprData).callee;
	if (owner < 0 || callee.kind != NodeKind.Identifier || (callee.data as IdentifierData).name != "super") return null;
	const cls = r.order[owner].sym;
	return cls.symbolKind == SymbolKind.Class ? parentClassSymOf(cls) : null;
}

function newTarget(g: DispatchRegistry, node: Readonly<Node>): Readonly<Symbol | null> {
	const sym = node.resolvedSym;
	return sym != null && hasFlag(sym, SymbolFlag.ClassInit) ? sym : walkedClassOf(g, node);
}

function classifyTarget(g: DispatchRegistry, sym: Readonly<Symbol | null>, args: Readonly<Node[]>): CallRaise {
	const r = g.raises;
	const apart = verdictApartFromBodies(g, sym, args);
	return apart == CallRaise.AsBody && sym!.symbolKind != SymbolKind.Function && !r.tables.bodies.has(sym!) ? CallRaise.Can : apart;
}

function verdictApartFromBodies(g: DispatchRegistry, sym: Readonly<Symbol | null>, args: Readonly<Node[]>): CallRaise {
	const r = g.raises;
	if (sym == null) return CallRaise.Can;
	if (hasFlag(sym, SymbolFlag.Throws)) return CallRaise.Can;
	if (hasFlag(sym, SymbolFlag.DestroyOp)) return CallRaise.Never;
	if (isLiftedOp(sym)) return r.tables.bodies.has(sym) ? CallRaise.AsBody : hasFlag(sym, SymbolFlag.NeverRaises) ? CallRaise.Never : CallRaise.Can;
	if (hasFlag(sym, SymbolFlag.NeverRaises)) return CallRaise.Never;
	if (hasFlag(sym, SymbolFlag.ImportC)) return passesRoutine(sym, args) ? CallRaise.Can : CallRaise.Never;
	if (hasFlag(sym, SymbolFlag.Async) || hasFlag(sym, SymbolFlag.StateMachine)) return CallRaise.Can;
	if (isDispatched(g, sym)) return CallRaise.Can;
	return CallRaise.AsBody;
}

// A destroy op stays Never only because onDestroy and onTrace refuse a throw (NO_THROW_HOOKS, NIM-REF AN-48).
function isLiftedOp(sym: Readonly<Symbol>): boolean {
	return (hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.WasMovedOp)) && !hasFlag(sym, SymbolFlag.DestroyOp) && !hasFlag(sym, SymbolFlag.ImportC);
}

export function liftedOpsMayRaise(g: DispatchRegistry): boolean {
	const r = g.raises;
	return r.liftedOpsRaise;
}

const OP_RAISES_READ = "opRaises";

export function liftedOpMayRaise(g: DispatchRegistry, op: Symbol): boolean {
	const r = g.raises;
	if (!isLiftedOp(op)) return false;
	const unit = r.tables.bodyUnits.get(op);
	if (unit == null || !r.tables.bodies.has(op)) return !hasFlag(op, SymbolFlag.NeverRaises);
	const raises = !r.tables.raisesNothing.has(op);
	if (lowerReadsOn() && unit < r.tables.unitPaths.length) recordLowerRead(r.tables.unitPaths[unit], OP_RAISES_READ, lowerSymKey(op), raises ? "1" : "0");
	return raises;
}

function isNestedRoutine(node: Node): boolean {
	return node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ArrowFunction
		|| node.kind == NodeKind.FunctionExpr || node.kind == NodeKind.ClassDecl
		|| node.kind == NodeKind.ActorDecl || node.kind == NodeKind.TestDecl
		|| node.kind == NodeKind.MethodDecl;
}

function noteVerdict(g: DispatchRegistry, verdict: CallRaise, target: int32, owner: int32): void {
	const r = g.raises;
	if (verdict == CallRaise.Can) r.order[owner].raises = true;
	else if (verdict == CallRaise.AsBody) {
		if (target >= 0) r.order[target].callers.push(owner);
		else r.order[owner].raises = true;
	}
}

function resetWalk(g: DispatchRegistry): void {
	const r = g.raises;
	r.routines = new HashMap<Symbol, RoutineInfo>();
	r.order = [];
	r.statementValues = [];
	r.valueParents = [];
	r.valueRaises = [];
	r.openValue = -1;
	r.calls = [];
	r.callOwners = [];
	r.callValues = [];
	r.callTargets = [];
	r.callVerdicts = [];
	r.callUnits = [];
	r.valueUnits = [];
	r.walkUnit = 0;
	r.walkInfo = null;
	r.walkCaught = false;
	r.walkInClass = false;
	r.walkedClasses = [];
	r.sharedWriteRows = [];
	r.sharedWriteUnits = [];
	r.repeatedBodies = [];
	r.repeatedBodyUnits = [];
	r.stoodEdges = [];
	r.stoodEdgeUnits = [];
	r.opKeys = null;
	r.stoodRowKeys = new HashMap<RoutineInfo, string>();
	r.stoodUnits = [];
	r.opKeysNow = null;
	r.callees = [];
	r.callCallees = [];
	r.heldUnits = [];
	r.settledUnits = [];
}

function ownsRoutine(g: DispatchRegistry, node: Node): boolean {
	const r = g.raises;
	if (node.kind == NodeKind.FunctionDecl) return (node.data as FunctionDeclData).fnBody != null;
	if (!r.classesHoldRoutines) return false;
	if (node.kind == NodeKind.MethodDecl) return r.walkInClass && (node.data as MethodDeclData).methodBody != null;
	return node.kind == NodeKind.ClassDecl && !node.flags.has(NodeFlag.ExternC);
}

function routineOf(g: DispatchRegistry, node: Node): RoutineInfo | null {
	const r = g.raises;
	if (node.resolvedSym == null || !ownsRoutine(g, node)) return null;
	const sym = node.resolvedSym!;
	if (isOverloadSignature(sym)) return null;
	const seen = r.routines.get(sym);
	if (r.lateWalk) return seen != null && seen.unit == r.walkUnit ? seen : null;
	if (seen != null) {
		seen.raises = true;
		r.repeatedBodies.push(sym);
		r.repeatedBodyUnits.push(r.walkUnit);
		r.walkRepeated = true;
		return null;
	}
	const info: RoutineInfo = { id: r.order.length, sym: sym, unit: r.walkUnit, raises: false, readsErrorFlag: false, callers: [], destroyCallers: [] };
	r.routines.set(sym, info);
	r.order.push(info);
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
function openStatementValue(g: DispatchRegistry, node: Node): void {
	const r = g.raises;
	const value = statementValueOf(node);
	if (value == null) return;
	r.valueParents.push(r.openValue);
	r.valueRaises.push(false);
	r.statementValues.push(value);
	r.valueUnits.push(r.walkUnit);
	r.openValue = r.statementValues.length - 1;
}

function noteCall(g: DispatchRegistry, node: Node, info: RoutineInfo | null): void {
	const r = g.raises;
	if (node.kind != NodeKind.CallExpr && node.kind != NodeKind.NewExpr) return;
	r.calls.push(node);
	r.callValues.push(r.openValue);
	r.callOwners.push(info != null && !r.walkCaught ? info.id : -1);
	r.callUnits.push(r.walkUnit);
}

function walkTry(g: DispatchRegistry, node: Node, info: RoutineInfo, step: (n: Node) => void): void {
	const r = g.raises;
	const d = node.data as TryCatchStmtData;
	info.readsErrorFlag = true;
	const caught = r.walkCaught;
	r.walkCaught = caught || d.hasCatchClause;
	step(d.tryBody);
	r.walkCaught = caught;
	if (d.hasCatchClause) step(d.catchBody);
	else {
		r.walkInfo = null;
		step(d.catchBody);
		r.walkInfo = info;
	}
	step(d.finallyBody);
}

function noteRaiseSite(node: Node, info: RoutineInfo): void {
	if (node.kind == NodeKind.ThrowStmt || node.kind == NodeKind.AwaitExpr || node.kind == NodeKind.YieldExpr) {
		info.raises = true;
	}
}

function walkProgram(g: DispatchRegistry, node: Node): void {
	const step = (n: Node): void => walkNode(g, n, step);
	step(node);
}

function walkNode(g: DispatchRegistry, node: Node, step: (n: Node) => void): void {
	const r = g.raises;
	if (node == null) return;
	const info = r.walkInfo;
	const outerValue = r.openValue;
	if (!r.lateWalk) noteTempWrites(g, node);
	openStatementValue(g, node);
	noteCall(g, node, info);
	if (isNestedRoutine(node)) {
		const caught = r.walkCaught;
		const inClass = r.walkInClass;
		r.walkInfo = routineOf(g, node);
		r.walkCaught = false;
		r.walkInClass = node.kind == NodeKind.ClassDecl && r.walkInfo != null;
		r.openValue = -1;
		if (r.walkInClass) r.walkedClasses.push(r.walkInfo!);
		forEachChild(node, step);
		r.walkInfo = info;
		r.walkCaught = caught;
		r.walkInClass = inClass;
	} else if (info != null && node.kind == NodeKind.TryCatchStmt) {
		walkTry(g, node, info, step);
	} else {
		if (info != null && !r.walkCaught && !r.lateWalk) noteRaiseSite(node, info);
		forEachChild(node, step);
	}
	r.openValue = outerValue;
}

// A unit whose walk repeated a body another unit walked first depends on that unit, so it is held only when its walk stood alone.
function walkKeptUnit(g: DispatchRegistry, program: Node, unit: int32, kept: HashMap<Node, KeptRaiseWalk>, next: HashMap<Node, KeptRaiseWalk>): void {
	const r = g.raises;
	const held = kept.get(program) ?? null;
	if (held != null && !heldRoutinesSeen(g, held)) {
		const r0 = replayKeptRoutines(g, held, unit);
		if (r.settle && held.settled != null) r.settledUnits.push(new HeldUnit(held, unit, r0, -1));
		else replayKeptCalls(g, held, unit, r0);
		next.set(program, held);
		return;
	}
	flowTally("raises.walked", 1);
	const r0 = r.order.length;
	const c0 = r.calls.length;
	const v0 = r.statementValues.length;
	const k0 = r.walkedClasses.length;
	const made = new KeptRaiseWalk();
	r.walkRepeated = false;
	r.walkWrites = made;
	for (const stmt of (program.data as ProgramData).programStmts) walkProgram(g, stmt);
	r.walkWrites = null;
	if (r.walkRepeated) return;
	for (let i = r0; i < r.order.length; i += 1) {
		made.routines.push(r.order[i].sym);
		made.routineRaises.push(r.order[i].raises);
		made.routineReads.push(r.order[i].readsErrorFlag);
	}
	for (let i = v0; i < r.statementValues.length; i += 1) {
		made.values.push(r.statementValues[i]);
		made.valueParents.push(r.valueParents[i] < 0 ? -1 : (r.valueParents[i] - v0) as int32);
	}
	for (let i = c0; i < r.calls.length; i += 1) {
		made.calls.push(r.calls[i]);
		made.callOwners.push(r.callOwners[i] < 0 ? -1 : (r.callOwners[i] - r0) as int32);
		made.callValues.push(r.callValues[i] < 0 ? -1 : (r.callValues[i] - v0) as int32);
	}
	for (let i = k0; i < r.walkedClasses.length; i += 1) made.classes.push((r.walkedClasses[i].id - r0) as int32);
	if (r.settle) r.heldUnits.push(new HeldUnit(made, unit, r0, c0));
	next.set(program, made);
}

function heldRoutinesSeen(g: DispatchRegistry, held: KeptRaiseWalk): boolean {
	const r = g.raises;
	for (const sym of held.routines) if (r.routines.has(sym)) return true;
	return false;
}

function replayKeptRoutines(g: DispatchRegistry, held: KeptRaiseWalk, unit: int32): int32 {
	const r = g.raises;
	const r0 = r.order.length;
	for (let i = 0; i < held.routines.length; i += 1) {
		const info: RoutineInfo = { id: r.order.length, sym: held.routines[i], unit: unit, raises: held.routineRaises[i], readsErrorFlag: held.routineReads[i], callers: [], destroyCallers: [] };
		r.routines.set(info.sym, info);
		r.order.push(info);
	}
	for (let i = 0; i < held.writes.length; i += 1) noteTempWrite(g, held.writes[i], held.writeValues[i]);
	for (const at of held.classes) r.walkedClasses.push(r.order[r0 + at]);
	return r0 as int32;
}

function replayKeptCalls(g: DispatchRegistry, held: KeptRaiseWalk, unit: int32, r0: int32): void {
	const r = g.raises;
	if (r.settle) r.heldUnits.push(new HeldUnit(held, unit, r0, r.calls.length as int32));
	const v0 = r.statementValues.length;
	for (let i = 0; i < held.values.length; i += 1) {
		r.statementValues.push(held.values[i]);
		r.valueParents.push(held.valueParents[i] < 0 ? -1 : (v0 + held.valueParents[i]) as int32);
		r.valueRaises.push(false);
		r.valueUnits.push(unit);
	}
	for (let i = 0; i < held.calls.length; i += 1) {
		r.calls.push(held.calls[i]);
		r.callValues.push(held.callValues[i] < 0 ? -1 : (v0 + held.callValues[i]) as int32);
		r.callOwners.push(held.callOwners[i] < 0 ? -1 : (r0 + held.callOwners[i]) as int32);
		r.callUnits.push(unit);
		if (r.settle) held.calls[i].flags = held.calls[i].flags.excl(NodeFlag.RaisingCall).excl(NodeFlag.NonRaisingCall);
	}
}

function classifyWalkedCalls(g: DispatchRegistry, propagate: boolean): void {
	const r = g.raises;
	for (let i = 0; i < r.calls.length; i += 1) {
		const call = r.calls[i];
		const isNew = call.kind == NodeKind.NewExpr;
		const callee = isNew ? newTarget(g, call) : walkedClassBaseOfSuperCall(g, call, r.callOwners[i]) ?? calleeTarget(r.tables, call, r.callUnits[i]);
		if (callee != null) r.callees.push(callee!);
		r.callCallees.push(callee != null ? (r.callees.length - 1) as int32 : -1);
		const classified = isNew ? classifyNew(g, call) : classifyCallTo(g, call, callee);
		const reached = classified == CallRaise.AsBody ? r.routines.get(callee!) : null;
		const apart = reached != null && reloadsApart(g, reached, r.callUnits[i]);
		const verdict = apart ? CallRaise.Can : classified;
		const target = apart ? null : reached;
		r.callVerdicts.push(verdict);
		r.callTargets.push(target != null ? target.id : -1);
		if (propagate && r.callOwners[i] >= 0) noteVerdict(g, verdict, r.callTargets[i], r.callOwners[i]);
		if (propagate && r.callOwners[i] >= 0 && !isNew && isDestroyCall(call)) noteDestroyCaller(g, callee, r.callOwners[i], r.callUnits[i]);
	}
}

function isDestroyCall(call: Readonly<Node>): boolean {
	const sym = (call.data as CallExprData).callee.resolvedSym;
	return sym != null && hasFlag(sym, SymbolFlag.DestroyOp);
}

function noteDestroyCaller(g: DispatchRegistry, reached: Readonly<Symbol | null>, owner: int32, unit: int32): void {
	const r = g.raises;
	const info = reached != null ? r.routines.get(reached!) : null;
	if (info == null) return;
	if (reloadsApart(g, info, unit)) r.order[owner].readsErrorFlag = true;
	else info.destroyCallers.push(owner);
}

// A body in another reloadable unit can be replaced without recompiling this one, so a call into it is taken to raise, unless the unit is in the asker's view, whose settled facts the unit build reads (the unit rule of reloadsApart in writeEffects).
function reloadsApart(g: DispatchRegistry, target: RoutineInfo, unit: int32): boolean {
	const r = g.raises;
	return readsApart(r.tables, target.unit, unit);
}

function spreadErrorFlagReads(g: DispatchRegistry): void {
	const r = g.raises;
	const pending: RoutineInfo[] = [];
	for (const info of r.order) {
		if (info.raises || info.readsErrorFlag) {
			info.readsErrorFlag = true;
			pending.push(info);
		}
	}
	while (pending.length > 0) {
		const done = pending.pop()!;
		for (const callerId of done.callers) markReadsErrorFlag(r.order[callerId], pending);
		for (const callerId of done.destroyCallers) markReadsErrorFlag(r.order[callerId], pending);
	}
	for (const info of r.order) {
		if (!info.readsErrorFlag) r.tables.leavesErrorFlagUnread.add(info.sym);
	}
}

function markReadsErrorFlag(info: RoutineInfo, pending: RoutineInfo[]): void {
	if (info.readsErrorFlag) return;
	info.readsErrorFlag = true;
	pending.push(info);
}

function raiseValue(g: DispatchRegistry, index: int32): void {
	const r = g.raises;
	let v = index;
	while (v >= 0 && !r.valueRaises[v]) {
		r.valueRaises[v] = true;
		v = r.valueParents[v];
	}
}

const FACT_FLAGS: SymbolFlag[] = [SymbolFlag.Throws, SymbolFlag.DestroyOp, SymbolFlag.NeverRaises, SymbolFlag.ImportC, SymbolFlag.Async, SymbolFlag.StateMachine, SymbolFlag.OverloadSig, SymbolFlag.ClassInit];

// Every whole-program fact classifyCallTo, calleeTarget and classifyNew read about a symbol: a read added there must be added here
// (or to boundTarget / the destroy types), or a settled unit keeps a stale verdict; checkSettledUnits catches the miss.
function raiseFactOf(g: DispatchRegistry, sym: Readonly<Symbol>, unit: int32): string {
	const r = g.raises;
	let text = "";
	for (const flag of FACT_FLAGS) text += hasFlag(sym, flag) ? "1" : "0";
	const routine = r.routines.get(sym);
	return `${text}${r.tables.bodies.has(sym) ? 1 : 0}${isDispatched(g, sym) ? 1 : 0}${routine == null ? "-" : reloadsApart(g, routine, unit) ? "a" : "b"}`;
}

function boundTarget(tables: Readonly<RaiseTables>, sym: Readonly<Symbol>, unit: int32): Readonly<Symbol | null> {
	const bound = tables.closureTargets.readonlyGet(sym);
	return bound != null && tables.tempWrites.readonlyGet(sym) == 1 && !writtenApart(tables, sym, unit) ? tables.closureTargets.readonlyGet(sym) : null;
}

function sameSymbolAt(s: SettledRaises, at: int32, sym: Readonly<Symbol | null>): boolean {
	return at < 0 ? sym == null : sym != null && s.consulted[at] === sym;
}

function destroyArgType(g: DispatchRegistry, call: Readonly<Node>): Readonly<Type | null> {
	const r = g.raises;
	if (call.kind != NodeKind.CallExpr) return null;
	const d = call.data as CallExprData;
	const sym = d.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.DestroyOp) || d.arguments.length == 0) return null;
	if (r.tables.bodies.has(sym) && !hasFlag(sym, SymbolFlag.ImportC)) return null;
	return d.arguments[0].nodeType;
}

function settledHolds(g: DispatchRegistry, s: SettledRaises, unit: int32): boolean {
	const r = g.raises;
	for (let i = 0; i < s.consulted.length; i += 1) {
		if (raiseFactOf(g, s.consulted[i], unit) != s.facts[i]) return false;
		if (!sameSymbolAt(s, s.bounds[i], boundTarget(r.tables, s.consulted[i], unit))) return false;
	}
	for (let i = 0; i < s.destroyTypes.length; i += 1) if (!sameSymbolAt(s, s.destroyOps[i], releasedTypeDestroy(r.tables.ops, r.tables.roots, s.destroyTypes[i]))) return false;
	return true;
}

function standSettledUnits(g: DispatchRegistry): void {
	const r = g.raises;
	const standing: HeldUnit[] = [];
	for (const u of r.settledUnits) {
		if (settledHolds(g, u.walk.settled!, u.unit)) standing.push(u);
		else replayKeptCalls(g, u.walk, u.unit, u.routineAt);
	}
	r.settledUnits = standing;
}

function settledEdges(g: DispatchRegistry): void {
	const r = g.raises;
	for (const u of r.settledUnits) {
		const s = u.walk.settled!;
		for (let i = 0; i < s.verdicts.length; i += 1) {
			const owner = u.walk.callOwners[i];
			if (owner < 0) continue;
			const target = s.targets[i];
			noteVerdict(g, s.verdicts[i], target != null ? r.routines.get(target)!.id : -1, u.routineAt + owner);
			if (s.destroys[i] >= 0) noteDestroyCaller(g, s.consulted[s.destroys[i]], u.routineAt + owner, u.unit);
		}
	}
}

function markSettledUnits(g: DispatchRegistry): void {
	const r = g.raises;
	for (const u of r.settledUnits) {
		const s = u.walk.settled!;
		let same = true;
		for (let j = 0; j < s.finals.length && same; j += 1) same = r.routines.get(s.finals[j])!.raises == s.finalRaises[j];
		if (same) {
			while (r.leftMarked.length <= u.unit) r.leftMarked.push(false);
			r.leftMarked[u.unit] = true;
			continue;
		}
		const walk = u.walk;
		const valueRaises: boolean[] = walk.values.map((v: Node): boolean => false);
		for (let i = 0; i < walk.calls.length; i += 1) {
			const verdict = s.verdicts[i];
			const target = s.targets[i];
			const raises = verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target == null || r.routines.get(target)!.raises));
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
		for (let j = 0; j < s.finals.length; j += 1) s.finalRaises[j] = r.routines.get(s.finals[j])!.raises;
	}
}

function settleHeldUnits(g: DispatchRegistry): void {
	const r = g.raises;
	for (const u of r.heldUnits) {
		const s = new SettledRaises();
		const at = new HashMap<Cursor<Readonly<Symbol>>, int32>();
		const consult = (sym: Readonly<Symbol | null>): int32 => {
			if (sym == null) return -1;
			const seen = at.get(sym!);
			if (seen != null) return seen;
			const index = s.consulted.length as int32;
			at.set(sym!, index);
			s.consulted.push(sym!);
			s.facts.push(raiseFactOf(g, sym!, u.unit));
			s.bounds.push(-1);
			s.bounds[index] = consult(boundTarget(r.tables, sym!, u.unit));
			return index;
		};
		const finalSeen = new HashSet<Symbol>();
		for (let i = 0; i < u.walk.calls.length; i += 1) {
			const c = u.callAt + i;
			const call = r.calls[c];
			const isNew = call.kind == NodeKind.NewExpr;
			const target = r.callTargets[c] >= 0 ? r.order[r.callTargets[c]] : null;
			s.verdicts.push(r.callVerdicts[c]);
			s.targets.push(target != null ? target.sym : null);
			const callee = r.callCallees[c] >= 0 ? consult(r.callees[r.callCallees[c]]) : -1;
			s.destroys.push(r.callOwners[c] >= 0 && !isNew && isDestroyCall(call) ? callee : -1);
			if (isNew) {
				consult(call.resolvedSym);
				const named = (call.data as NewExprData).newCallee;
				if (named != null) consult(named.resolvedSym);
			} else consult((call.data as CallExprData).callee.resolvedSym);
			const released = destroyArgType(g, call);
			if (released != null) {
				s.destroyTypes.push(released!);
				s.destroyOps.push(consult(releasedTypeDestroy(r.tables.ops, r.tables.roots, released!)));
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

function checkSettledUnits(g: DispatchRegistry): void {
	const r = g.raises;
	for (const u of r.settledUnits) {
		const s = u.walk.settled!;
		for (let i = 0; i < u.walk.calls.length; i += 1) {
			const call = u.walk.calls[i];
			const owner = u.walk.callOwners[i] < 0 ? -1 : (u.routineAt + u.walk.callOwners[i]) as int32;
			const isNew = call.kind == NodeKind.NewExpr;
			const callee = isNew ? newTarget(g, call) : walkedClassBaseOfSuperCall(g, call, owner) ?? calleeTarget(r.tables, call, u.unit);
			const classified = isNew ? classifyNew(g, call) : classifyCallTo(g, call, callee);
			const reached = classified == CallRaise.AsBody ? r.routines.get(callee!) : null;
			const apart = reached != null && reloadsApart(g, reached, u.unit);
			const verdict = apart ? CallRaise.Can : classified;
			const target = apart ? null : reached;
			const raises = verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target == null || target.raises));
			const where = `unit ${u.unit} ${call.location.line}:${call.location.column}`;
			if (verdict != s.verdicts[i] || (target != null ? target.sym : null) !== s.targets[i]) throw new Error(`internal: the settled call at ${where} keeps another verdict than the whole walk gives`);
			if (!call.flags.has(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall) || call.flags.has(raises ? NodeFlag.NonRaisingCall : NodeFlag.RaisingCall)) throw new Error(`internal: the settled call at ${where} keeps raising=${!raises}, the whole walk gives raising=${raises}`);
		}
	}
}

export function raiseUnitsLeftMarked(g: DispatchRegistry): boolean[] {
	const r = g.raises;
	return r.leftMarked;
}

function markWalkedCalls(g: DispatchRegistry, fromRows: boolean[] | null): void {
	const r = g.raises;
	const marks: string[][] | null = r.marking ? [] : null;
	if (marks != null) for (let u = 0; u < r.markUnitCount; u += 1) marks.push([]);
	for (let i = 0; i < r.calls.length; i += 1) {
		const verdict = r.callVerdicts[i];
		const target = r.callTargets[i];
		const raises = fromRows != null ? fromRows[i] : verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target < 0 || r.order[target].raises));
		r.calls[i].flags = r.calls[i].flags.incl(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall);
		if (raises) raiseValue(g, r.callValues[i]);
		if (marks != null) marks[r.callUnits[i]].push(raises ? "r" : "n");
	}
	if (marks != null) for (const m of marks) m.push("|");
	for (let i = 0; i < r.statementValues.length; i += 1) {
		const value = r.statementValues[i];
		const raises = r.valueRaises[i];
		value.flags = value.flags.excl(raises ? NodeFlag.CannotRaise : NodeFlag.CanRaise).incl(raises ? NodeFlag.CanRaise : NodeFlag.CannotRaise);
		if (marks != null) marks[r.valueUnits[i]].push(raises ? "R" : "N");
	}
	if (marks != null) r.marks = marks.map((m: string[]): string => m.join(""));
}

// With the marks captured, the pass after analysis keeps, per unit in its order, the raise verdict it wrote on each call and each statement value of that unit's tree: what the pass wrote into a tree, beside what the tree held when its unit was made.
export function captureRaiseMarks(g: DispatchRegistry, on: boolean): void {
	const r = g.raises;
	r.marksOn = on;
	r.marks = [];
}

export function raiseMarks(g: DispatchRegistry): string[] {
	const r = g.raises;
	return r.marks;
}

// The pass after analysis in the unit build keeps each walked unit's raise rows, so a later build can stand the unit by them.
export function keepRaiseRowsB(g: DispatchRegistry, on: boolean): void {
	const r = g.raises;
	r.rowsB = on;
}

// The flag each call of a standing unit gets, in its call order, from the flag rows it stored and the routines every unit settled: what markWalkedCalls writes on the calls of its tree.
function stoodCallMarks(g: DispatchRegistry, stood: (StoodRaises | null)[]): string[] {
	const r = g.raises;
	const out: string[] = [];
	const byKey = new HashMap<string, RoutineInfo>();
	const inUnit = new HashMap<string, RoutineInfo>();
	for (const info of r.order) {
		const key = r.stoodRowKeys.get(info) ?? rowKey(g, info.sym, info.unit);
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
				const v = stoodKeyed(g, unit, f[2])!;
				const bound = r.tables.closureTargets.readonlyGet(v);
				if (bound != null && r.tables.tempWrites.readonlyGet(v) == 1 && !writtenApart(r.tables, v, unit)) {
					reached = r.routines.get(bound as Symbol) ?? null;
					verdict = verdictLetter(verdictApartFromBodies(g, bound as Symbol, []));
				} else verdict = f[3];
			}
			const raises = verdict == "C" || (verdict == "B" && (reached == null || reloadsApart(g, reached!, unit) || reached!.raises));
			flags.push(raises ? "r" : "n");
		}
		out.push(flags.join(""));
	}
	return out;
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

// A row names a symbol its unit holds, or a lifecycle routine the destroy of a released type reaches, which only the hook table holds.
function stoodKeyed(g: DispatchRegistry, unit: int32, key: string): Symbol | null {
	const r = g.raises;
	if (key == "-") return null;
	let sym = unit < r.stoodUnits.length && r.stoodUnits[unit] != null ? unitKeyed(r.stoodUnits[unit]!, key) : null;
	if (sym == null) {
		if (r.opKeys == null) {
			const keyed = new HashMap<string, Symbol>();
			r.tables.ops.forEach((op: Symbol, name: string): void => {
				keyed.set(lowerSymKeyOf(op), op);
				const k = opKeyOfSym(op);
				if (k != null) keyed.set(`O:${k}`, op);
			});
			r.opKeys = keyed;
		}
		sym = r.opKeys!.get(key) ?? null;
	}
	if (sym == null) throw new Error(`internal: the stored raise rows of unit ${unit} name '${key}', which its stage-T unit does not hold`);
	return sym;
}

// The unit's routines enter in its place in the walk order, as its walk would make them: a body an earlier unit walked is repeated here.
// Its calls wait for every unit, since whether a call's routine is in another unit is known only then.
function standUnit(g: DispatchRegistry, unit: int32, stood: StoodRaises): void {
	const r = g.raises;
	while (r.stoodUnits.length <= unit) r.stoodUnits.push(null);
	if (r.opKeysNow == null) r.opKeysNow = opKeysOfSyms();
	freshUnitKeys(stood.keys, r.opKeysNow!);
	r.stoodUnits[unit] = stood.keys;
	for (const row of stood.rows) {
		if (row.startsWith("F\t")) continue;
		const f = row.split("\t");
		if (f[0] == "R") {
			const sym = stoodKeyed(g, unit, f[1])!;
			const seen = r.routines.get(sym);
			if (seen != null) {
				seen.raises = true;
				r.repeatedBodies.push(sym);
				r.repeatedBodyUnits.push(unit);
				continue;
			}
			const info: RoutineInfo = { id: r.order.length, sym: sym, unit: unit, raises: f[2] == "1", readsErrorFlag: f[3] == "1", callers: [], destroyCallers: [] };
			r.routines.set(sym, info);
			r.order.push(info);
			r.stoodRowKeys.set(info, f[1]);
		} else if (f[0] == "W") {
			const sym = stoodKeyed(g, unit, f[1])!;
			const seen = r.tables.tempWrites.get(sym);
			r.tables.tempWrites.set(sym, seen == null ? 1 : seen + 1);
			if (seen == null) r.tables.tempWriteUnits.set(sym, unit);
			const target = stoodKeyed(g, unit, f[2]);
			if (target != null) r.tables.closureTargets.set(sym, target);
		} else if (f[0] != "F") {
			if (f[0] == "V") stoodKeyed(g, unit, f[2]);
			r.stoodEdges.push(row);
			r.stoodEdgeUnits.push(unit);
		}
	}
}

// The calls of the units that stand by their rows, with the verdicts their walk gives once every unit is in. A row names a routine by its
// key, as the rows of every unit settle it: the first routine of the key in the walk order, a key of a symbol no other unit names in that unit's scope.
function standEdges(g: DispatchRegistry): void {
	const r = g.raises;
	if (r.stoodEdges.length == 0) return;
	const byKey = new HashMap<string, RoutineInfo>();
	const inUnit = new HashMap<string, RoutineInfo>();
	for (const info of r.order) {
		const key = r.stoodRowKeys.get(info) ?? rowKey(g, info.sym, info.unit);
		const scoped = scopedKey(key, info.unit);
		if (!byKey.has(scoped)) byKey.set(scoped, info);
		const own = `${info.unit}#${key}`;
		if (!inUnit.has(own)) inUnit.set(own, info);
	}
	const routineOfKey = (unit: int32, key: string): RoutineInfo | null => key == "-" ? null : inUnit.get(`${unit}#${key}`) ?? byKey.get(scopedKey(key, unit)) ?? null;
	for (let i = 0; i < r.stoodEdges.length; i += 1) {
		const unit = r.stoodEdgeUnits[i];
		const f = r.stoodEdges[i].split("\t");
		const owner = inUnit.get(`${unit}#${f[1]}`) ?? null;
		if (owner == null || owner.unit != unit) throw new Error(`internal: the stored raise rows of unit ${unit} give a call to the routine '${f[1]}', which the unit does not own`);
		let verdict = f[0];
		let reached: RoutineInfo | null = f.length > 2 && f[0] != "V" && f[0] != "D" ? routineOfKey(unit, f[2]) : null;
		if (verdict == "V") {
			const v = stoodKeyed(g, unit, f[2])!;
			const bound = r.tables.closureTargets.readonlyGet(v);
			if (bound != null && r.tables.tempWrites.readonlyGet(v) == 1 && !writtenApart(r.tables, v, unit)) {
				reached = r.routines.get(bound as Symbol) ?? null;
				verdict = verdictLetter(verdictApartFromBodies(g, bound as Symbol, []));
			} else verdict = f[3];
		}
		if (verdict == "C") owner.raises = true;
		else if (verdict == "B") {
			if (reached == null || readsApart(r.tables, reached.unit, unit)) owner.raises = true;
			else reached.callers.push(owner.id);
		} else if (verdict == "D") {
			const destroy = routineOfKey(unit, f[2]);
			const released = routineOfKey(unit, f[4]);
			reached = destroy != null && f[3] == "0" ? destroy : released != null ? released : destroy;
			if (reached == null) continue;
			if (readsApart(r.tables, reached.unit, unit)) owner.readsErrorFlag = true;
			else reached.destroyCallers.push(owner.id);
		} else if (verdict != "N") throw new Error(`internal: a stored raise row of unit ${unit} has the verdict '${verdict}'`);
	}
}

// The raise reads a standing unit's walk would take: each read it stored, its callee's verdict now; a read of a routine no unit holds a body of is left to its producer.
// Its analysis's reads of a lifted op's verdict are taken again with the verdict now, apart from the walk's, which the oracle holds against the walk of its tree.
function recordStoodRaiseReads(g: DispatchRegistry, unitPaths: string[], stood: (StoodRaises | null)[]): void {
	const r = g.raises;
	let keyed: HashMap<string, RoutineInfo> | null = null;
	let named: HashSet<string> | null = null;
	for (let unit = 0; unit < stood.length; unit += 1) {
		const s = stood[unit];
		if (s == null) continue;
		if (keyed == null) {
			keyed = new HashMap<string, RoutineInfo>();
			named = new HashSet<string>();
			for (const info of r.order) {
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
			if (r.stoodReadsCapture == null) recordLowerRead(producer, "raises", key, now);
			else if (producer != unitPaths[unit]) r.stoodReadsCapture!.push(`${unitPaths[unit]}\traises\t${key}\t${now}`);
		}
		leaveLowerReads(before);
	}
}

// What the raise inference settled, one line per walked or standing routine and written module variable, for the oracle that compares a build whose units stand by their rows with the walk of every tree.
export function raiseProducts(g: DispatchRegistry): string[] {
	const r = g.raises;
	const lines: string[] = [];
	for (const sym of r.tables.bodies) lines.push(`R\t${lowerSymKeyOf(sym)}\t${r.tables.raisesNothing.has(sym) ? 0 : 1}\t${r.tables.leavesErrorFlagUnread.has(sym) ? 0 : 1}\t${r.tables.bodyUnits.get(sym) ?? -1}`);
	r.tables.tempWrites.forEach((n: int32, sym: Symbol): void => {
		if (!hasSymbolKey(sym)) return;
		const bound = r.tables.closureTargets.readonlyGet(sym);
		lines.push(`W\t${lowerSymKeyOf(sym)}\t${n}\t${r.tables.tempWriteUnits.get(sym) ?? -1}\t${bound != null ? lowerSymKeyOf(bound as Symbol) : "-"}`);
	});
	lines.sort();
	return lines;
}

function unseenOrRaisingBaseRaisesDerived(g: DispatchRegistry): void {
	const r = g.raises;
	for (const derived of r.walkedClasses) {
		const parent = parentClassSymOf(derived.sym);
		if (parent == null) continue;
		const base = r.routines.get(parent);
		if (base == null || reloadsApart(g, base, derived.unit)) derived.raises = true;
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

function rowKey(g: DispatchRegistry, sym: Readonly<Symbol> | null, unit: int32): string {
	const r = g.raises;
	if (sym == null) return "-";
	const body = r.routines.get(sym);
	return unitRowKey(sym, unit, body == null ? -1 : body.unit, "raise");
}

export function scopedKey(key: string, unit: int32): string {
	return key.startsWith("L:") ? `${unit}#${key}` : key;
}

function verdictSpec(g: DispatchRegistry, target: Readonly<Symbol | null>, verdict: CallRaise, unit: int32): string[] {
	if (verdict == CallRaise.Can || (verdict == CallRaise.AsBody && target!.symbolKind != SymbolKind.Function)) return ["C"];
	if (verdict == CallRaise.AsBody) return ["B", rowKey(g, target, unit)];
	return ["N"];
}

function verdictLetter(verdict: CallRaise): string {
	return verdict == CallRaise.Can ? "C" : verdict == CallRaise.AsBody ? "B" : "N";
}

// What each unit's tree alone adds to the raise facts, one list of rows per unit: R a routine with what its own body
// decides, C a call that raises whatever any body does, B a call that raises as a routine's body does, D a destroy call
// with the two routines it may reach, W a write to a module variable with the closure it binds, V a call through one.
// With `flagRows` every call, owned or not, also has an F row naming the verdict its flag follows (C, B, V or N), in call order.
function raiseRows(g: DispatchRegistry, units: int32, flagRows: boolean, wanted: boolean[] | null): string[][] {
	const r = g.raises;
	const rows: string[][] = [];
	for (let u: int32 = 0; u < units; u += 1) rows.push([]);
	for (const info of r.order) if (wanted == null || wanted[info.unit]) rows[info.unit].push(`R\t${rowKey(g, info.sym, info.unit)}\t${info.raises ? 1 : 0}\t${info.readsErrorFlag ? 1 : 0}`);
	for (let i = 0; i < r.repeatedBodies.length; i += 1) if (wanted == null || wanted[r.repeatedBodyUnits[i]]) rows[r.repeatedBodyUnits[i]].push(`R\t${rowKey(g, r.repeatedBodies[i], r.repeatedBodyUnits[i])}\t1\t0`);
	for (let i = 0; i < r.sharedWriteRows.length; i += 1) if (wanted == null || wanted[r.sharedWriteUnits[i]]) rows[r.sharedWriteUnits[i]].push(r.sharedWriteRows[i]);
	for (let i = 0; i < r.calls.length; i += 1) {
		const owned = r.callOwners[i] >= 0;
		if (!owned && !flagRows) continue;
		const unit = r.callUnits[i];
		if (wanted != null && !wanted[unit]) continue;
		const out = rows[unit];
		const owner = owned ? rowKey(g, r.order[r.callOwners[i]].sym, unit) : "-";
		const call = r.calls[i];
		let spec: string[];
		let flag: string[];
		if (call.kind == NodeKind.NewExpr) {
			const init = call.resolvedSym != null && hasFlag(call.resolvedSym!, SymbolFlag.ClassInit) ? call.resolvedSym : null;
			spec = verdictSpec(g, init, verdictApartFromBodies(g, init, (call.data as NewExprData).newArguments), unit);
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
				spec = verdictSpec(g, pair, verdictApartFromBodies(g, pair, d.arguments), unit);
				flag = spec;
			} else if (hasFlag(sym, SymbolFlag.DestroyOp)) {
				const released = d.arguments.length > 0 && d.arguments[0].nodeType != null ? releasedTypeDestroy(r.tables.ops, r.tables.roots, d.arguments[0].nodeType!) : null;
				if (released != null && verdictApartFromBodies(g, released, d.arguments) != CallRaise.Never) throw new Error(`internal: raise rows: the destroy '${released.name}' of a released type is no destroy operation`);
				spec = ["D", rowKey(g, sym, unit), hasFlag(sym, SymbolFlag.ImportC) ? "1" : "0", rowKey(g, released, unit)];
				const target = calleeTarget(r.tables, call, unit);
				flag = verdictSpec(g, target, classifyTarget(g, target, d.arguments), unit);
			} else if (isOverloadSignature(sym)) {
				const impl = implementationOf(call);
				spec = verdictSpec(g, impl, verdictApartFromBodies(g, impl, d.arguments), unit);
				flag = spec;
			} else if (tracksWrites(sym) && hasSymbolKey(sym)) {
				spec = ["V", lowerSymKey(sym), verdictApartFromBodies(g, sym, d.arguments) == CallRaise.Never ? "N" : "C"];
				flag = spec;
			} else {
				const bound = r.tables.closureTargets.readonlyGet(sym);
				const target: Readonly<Symbol | null> = bound != null && r.tables.tempWrites.readonlyGet(sym) == 1 ? bound : sym;
				spec = verdictSpec(g, target, verdictApartFromBodies(g, target, d.arguments), unit);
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
function settleRaiseRows(g: DispatchRegistry, rows: string[][]): RaiseSettled {
	const r = g.raises;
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
				const apart = unitsApart(r.tables, writers.get(f[2]) ?? unit, unit);
				verdict = closure != null && writes.get(f[2]) == 1 && !apart ? closure[1] : f[3];
				if (closure != null && !apart) target = closure[0];
			}
			if (verdict == "D") {
				const released = scopedKey(f[4], unit);
				const reached = ids.has(target) && f[3] == "0" ? target : ids.has(released) ? released : target;
				const at = ids.get(reached);
				if (at != null && readsApart(r.tables, homes[at], unit)) reads[owner] = true;
				else if (at != null) destroyCallers[at].push(owner);
			} else if (verdict == "B") {
				const at = ids.get(target);
				if (at != null && !readsApart(r.tables, homes[at], unit)) callers[at].push(owner);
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
function checkRaiseRows(g: DispatchRegistry, rows: string[][], flagRows: boolean): void {
	const r = g.raises;
	const settled = settleRaiseRows(g, rows);
	const ids = settled.ids;
	const raises = settled.raises;
	const reads = settled.reads;
	if (flagRows) checkFlagRows(g, rows, settled);
	for (const info of r.order) {
		const key = scopedKey(rowKey(g, info.sym, info.unit), info.unit);
		const at = ids.get(key)!;
		if (raises[at] != info.raises || reads[at] != info.readsErrorFlag) {
			throw new Error(`internal: raise rows settle '${key}' as raises=${raises[at]} readsErrorFlag=${reads[at]}, its trees as raises=${info.raises} readsErrorFlag=${info.readsErrorFlag}`);
		}
	}
}

// The flag each call carries, one per F row in call order, from its row and the settled raises of the routines the rows name.
function flagsFromRows(g: DispatchRegistry, rows: string[][], settled: RaiseSettled): boolean[] {
	const r = g.raises;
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
	if (flags.length != r.calls.length) throw new Error(`internal: raise rows hold ${flags.length} flag rows for ${r.calls.length} calls`);
	return flags;
}

// The flag each call carries follows from its row and the settled raises of the routines the rows name.
function checkFlagRows(g: DispatchRegistry, rows: string[][], settled: RaiseSettled): void {
	const r = g.raises;
	const flags = flagsFromRows(g, rows, settled);
	for (let call = 0; call < flags.length; call += 1) {
		const v = r.callVerdicts[call];
		const t = r.callTargets[call];
		const fromTrees = v == CallRaise.Can || (v == CallRaise.AsBody && (t < 0 || r.order[t].raises));
		if (flags[call] != fromTrees) throw new Error(`internal: raise rows settle the call at ${r.calls[call].location.line}:${r.calls[call].location.column} of unit ${r.callUnits[call]} as raising=${flags[call]}, its trees as raising=${fromTrees}`);
	}
}

function recordRaiseReads(g: DispatchRegistry, unitPaths: string[]): void {
	const r = g.raises;
	let entered: int32 = -1;
	let before = "";
	for (let i = 0; i < r.calls.length; i += 1) {
		const call = r.calls[i];
		const callee = call.kind == NodeKind.NewExpr ? newTarget(g, call) : walkedClassBaseOfSuperCall(g, call, r.callOwners[i]) ?? calleeTarget(r.tables, call, r.callUnits[i]);
		if (callee == null) continue;
		if (r.callUnits[i] != entered) {
			if (entered >= 0) leaveLowerReads(before);
			entered = r.callUnits[i];
			before = enterLowerReads(unitPaths[entered]);
		}
		const reached = r.routines.get(callee);
		if (reached != null) recordLowerRead(unitPaths[reached.unit], "raises", lowerSymKey(reached.sym), `${r.callVerdicts[i] as number}${reached.raises ? "1" : "0"}`);
		else recordLowerRead(callee.modulePath, "raises", `${callee.modulePath}:${callee.name}`, `${r.callVerdicts[i] as number}-`);
	}
	if (entered >= 0) leaveLowerReads(before);
}

function recordRaiseReadsB(g: DispatchRegistry, unitPaths: string[]): void {
	const r = g.raises;
	const reads: string[][] = [];
	for (let u = 0; u < unitPaths.length; u += 1) reads.push([]);
	for (let i = 0; i < r.calls.length; i += 1) {
		const call = r.calls[i];
		const callee = call.kind == NodeKind.NewExpr ? newTarget(g, call) : walkedClassBaseOfSuperCall(g, call, r.callOwners[i]) ?? calleeTarget(r.tables, call, r.callUnits[i]);
		if (callee == null) continue;
		const reached = r.routines.get(callee);
		if (reached != null) {
			if (reached.unit != r.callUnits[i]) reads[r.callUnits[i]].push(`raises\t${lowerSymKey(reached.sym)}\t${r.callVerdicts[i] as number}${reached.raises ? "1" : "0"}`);
		} else if (callee.modulePath != unitPaths[r.callUnits[i]]) reads[r.callUnits[i]].push(`raises\t${callee.modulePath}:${callee.name}\t${r.callVerdicts[i] as number}-`);
	}
	for (let u = 0; u < unitPaths.length; u += 1) recordUnitReadsB(unitPaths[u], reads[u]);
}

export function raiseRowUnitsCollected(g: DispatchRegistry): int32 {
	const r = g.raises;
	return r.rowUnitsCollected;
}

// With `rowUnits` the rows are collected only for the units it names, the ones whose unit file is written; the reads oracle collects every unit.
// With `kept`, a kept session's walks by tree: a unit whose tree the session held at the last build takes that walk instead of walking the tree, and `kept` is left holding this build's trees.
// The rows the oracle and a stored unit take are made by the walk, so a build that makes them walks every tree.
export function inferRaises(programs: Node[], g: DispatchRegistry, classesHoldRoutines: boolean = false, reloadable: boolean[] = [], unitPaths: string[] = [], pass: string = "raises", rowUnits: HashSet<string> | null = null, views: HashSet<string>[] = [], stood: (StoodRaises | null)[] = [], kept: HashMap<Node, KeptRaiseWalk> | null = null, settle: boolean = false, checkSettled: boolean = false): void {
	const r = g.raises;
	resetRaises(g);
	resetWalk(g);
	r.checkSettled = checkSettled;
	r.classesHoldRoutines = classesHoldRoutines;
	r.tables.reloadable = reloadable;
	if (views.length > 0 && (views.length != programs.length || unitPaths.length != programs.length)) throw new Error(`internal: raises inference given ${views.length} unit views and ${unitPaths.length} paths for ${programs.length} units`);
	r.tables.views = views;
	r.tables.unitPaths = unitPaths;
	if (stood.length > 0) r.keptRoutines = null;
	r.keptCallFlags = null;
	if (stood.length > 0 && (stood.length != programs.length || (pass != "raises" && pass != "raisesB") || classesHoldRoutines)) throw new Error(`internal: raises inference given ${stood.length} standing units for ${programs.length} units in its ${pass} pass`);
	const fWalk = flowStart();
	const keptOn = kept != null && stood.length == 0 && !lowerRowsOn();
	r.settle = keptOn && settle && !lowerReadsOn() && !lowerOracleOn() && !settleFromRows();
	r.leftMarked = [];
	const keptNext = new HashMap<Node, KeptRaiseWalk>();
	for (let unit: int32 = 0; unit < programs.length; unit += 1) {
		const standing = stood.length > 0 ? stood[unit] : null;
		if (standing != null) {
			standUnit(g, unit, standing);
			continue;
		}
		const program = programs[unit];
		if (program == null) continue;
		r.tables.programUnits.set(program, unit);
		r.walkUnit = unit;
		if (keptOn) walkKeptUnit(g, program, unit, kept!, keptNext);
		else {
			flowTally("raises.walked", 1);
			for (const stmt of (program.data as ProgramData).programStmts) walkProgram(g, stmt);
		}
	}
	if (kept != null) {
		kept.clear();
		if (keptOn) keptNext.forEach((walk: KeptRaiseWalk, program: Node): void => { kept.set(program, walk); });
	}
	for (const info of r.order) {
		r.tables.bodies.add(info.sym);
		r.tables.bodyUnits.set(info.sym, info.unit);
	}
	if (r.settle) standSettledUnits(g);
	flowStop(`${pass}.walk`, fWalk);
	const fCollect = flowStart();
	const fromRows = settleFromRows() && pass == "raises" && !classesHoldRoutines && reloadable.length == 0;
	const rowsAvailable = (lowerRowsOn() || fromRows) && !classesHoldRoutines && (reloadable.length == 0 || pass == "raises" || (pass == "raisesB" && r.rowsB));
	let wanted: boolean[] | null = null;
	if (rowUnits != null && !fromRows && !lowerOracleOn() && unitPaths.length == programs.length) wanted = unitPaths.map((path: string): boolean => rowUnits.has(path));
	if (stood.length > 0) wanted = stood.map((s: StoodRaises | null, unit: number): boolean => s == null && (wanted == null || wanted[unit]));
	if (rowsAvailable && pass != "raises") r.rowUnitsCollected = wanted == null ? programs.length as int32 : wanted.filter((w: boolean): boolean => w).length as int32;
	const rows = rowsAvailable ? raiseRows(g, programs.length as int32, pass != "raises" || fromRows, wanted) : null;
	if (rows != null) for (let unit = 0; unit < stood.length; unit += 1) if (stood[unit] != null) rows[unit] = stood[unit]!.rows;
	flowStop(`${pass == "raises" ? "a" : "b"}.raiseRows.collect`, fCollect);
	const fClassify = flowStart();
	unseenOrRaisingBaseRaisesDerived(g);
	classifyWalkedCalls(g, !fromRows);
	standEdges(g);
	if (r.settle) settledEdges(g);
	flowStop(`${pass}.classify`, fClassify);
	const fSpread = flowStart();
	if (fromRows) {
		const fSettle = flowStart();
		const settled = settleRaiseRows(g, rows!);
		for (const info of r.order) {
			const at = settled.ids.get(scopedKey(rowKey(g, info.sym, info.unit), info.unit))!;
			info.raises = settled.raises[at];
			info.readsErrorFlag = settled.reads[at];
			if (!info.raises) r.tables.raisesNothing.add(info.sym);
			if (!info.readsErrorFlag) r.tables.leavesErrorFlagUnread.add(info.sym);
		}
		markWalkedCalls(g, flagsFromRows(g, rows!, settled));
		flowStop("a.raiseRows.settle", fSettle);
	} else {
		const pending: RoutineInfo[] = [];
		for (const info of r.order) {
			if (info.raises) pending.push(info);
		}
		while (pending.length > 0) {
			const done = pending.pop()!;
			for (const callerId of done.callers) {
				const caller = r.order[callerId];
				if (caller.raises) continue;
				caller.raises = true;
				pending.push(caller);
			}
		}
		for (const info of r.order) {
			if (!info.raises) r.tables.raisesNothing.add(info.sym);
		}
		spreadErrorFlagReads(g);
		flowStop(`${pass}.spread`, fSpread);
		const fMark = flowStart();
		r.marking = r.marksOn && pass != "raises";
		r.markUnitCount = programs.length as int32;
		markWalkedCalls(g, null);
		if (r.settle) markSettledUnits(g);
		if (r.settle && r.checkSettled) checkSettledUnits(g);
		flowStop(`${pass}.mark`, fMark);
		const callFlags = pass == "raisesB" && stood.length > 0 ? stoodCallMarks(g, stood) : null;
		r.keptCallFlags = callFlags;
		if (r.marking && callFlags != null) {
			for (let unit = 0; unit < stood.length; unit += 1) if (stood[unit] != null) r.marks[unit] = `${callFlags[unit]}|`;
		}
		r.marking = false;
		if (rows != null) {
			const fSettle = flowStart();
			if (lowerOracleOn() && reloadable.length == 0) checkRaiseRows(g, rows, pass != "raises");
			flowStop(`${pass == "raises" ? "a" : "b"}.raiseRows.settle`, fSettle);
		}
	}
	r.liftedOpsRaise = false;
	for (const info of r.order) {
		if (isLiftedOp(info.sym) && info.raises) r.liftedOpsRaise = true;
		if (isLiftedOp(info.sym)) info.sym.symFlags = info.raises ? info.sym.symFlags.excl(SymbolFlag.NeverRaises) : info.sym.symFlags.incl(SymbolFlag.NeverRaises);
	}
	if (r.settle) {
		const fSettle = flowStart();
		settleHeldUnits(g);
		flowStop(`${pass}.settle`, fSettle);
		flowTally(`${pass}.settled`, r.leftMarked.filter((left: boolean): boolean => left).length);
	}
	r.settle = false;
	if (rows != null && unitPaths.length == programs.length) for (let unit = 0; unit < rows.length; unit += 1) if (wanted == null || wanted[unit]) recordUnitFacts(pass, unitPaths[unit], rows[unit]);
	if (rows != null && unitPaths.length == programs.length) for (let unit = 0; unit < stood.length; unit += 1) if (stood[unit] != null) recordUnitFacts(pass, unitPaths[unit], stood[unit]!.rows);
	if (pass == "raises" && lowerReadsOn() && unitPaths.length == programs.length) recordRaiseReads(g, unitPaths);
	if (pass == "raises" && lowerReadsOn() && unitPaths.length == programs.length) recordStoodRaiseReads(g, unitPaths, stood);
	if (pass != "raises" && lowerReadsOn() && unitPaths.length == programs.length) recordRaiseReadsB(g, unitPaths);
	if (stood.length > 0) {
		r.keptRoutines = r.routines;
		r.keptOrder = r.order;
	}
	resetWalk(g);
}

// A unit that stood by its raise rows and is analysed after all: its tree, walked alone, takes the flags its calls get from the routines the whole program settled.
// With `check` the flags are only held against the ones the walk of every tree left, for the oracle.
export function markStoodUnit(g: DispatchRegistry, program: Node, unit: int32, check: boolean = false): void {
	const r = g.raises;
	if (r.keptRoutines == null) throw new Error(`internal: unit ${unit} stood by its raise rows and is analysed, and no settled routines are kept`);
	resetWalk(g);
	r.routines = r.keptRoutines!;
	r.order = r.keptOrder;
	r.lateWalk = true;
	r.walkUnit = unit;
	r.tables.programUnits.set(program, unit);
	for (const stmt of (program.data as ProgramData).programStmts) walkProgram(g, stmt);
	classifyWalkedCalls(g, false);
	const stored = r.keptCallFlags != null && unit < r.keptCallFlags.length ? r.keptCallFlags[unit] : null;
	if (check && stored != null) checkStoredCallFlags(g, storedCallFlags(g, stored, unit), unit);
	else if (check) checkWalkedCalls(g, unit);
	else if (stored != null) markWalkedCalls(g, storedCallFlags(g, stored, unit));
	else markWalkedCalls(g, null);
	r.lateWalk = false;
	resetWalk(g);
}

// A call through a function value is settled from the values the whole program passes, which one tree walked alone does not see, so the pass after analysis gives each call of a standing unit the flag its stored row names, in call order.
function storedCallFlags(g: DispatchRegistry, stored: string, unit: int32): boolean[] {
	const r = g.raises;
	if (stored.length != r.calls.length) throw new Error(`internal: unit ${unit} stood by its raise rows holds ${stored.length} call flags, and its decoded tree has ${r.calls.length} calls`);
	const flags: boolean[] = [];
	for (let i = 0; i < stored.length; i += 1) flags.push(stored.charAt(i) == "r");
	return flags;
}

function checkStoredCallFlags(g: DispatchRegistry, flags: boolean[], unit: int32): void {
	const r = g.raises;
	for (let i = 0; i < r.calls.length; i += 1) {
		if (!r.calls[i].flags.has(flags[i] ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall)) throw new Error(`internal: unit ${unit} decoded after the pass after analysis flags the call at ${r.calls[i].location.line}:${r.calls[i].location.column} raising=${flags[i]}, the walk of every tree the other verdict`);
	}
}

// The call flags the pass after analysis took from each standing unit's rows, for the oracle that marks the walked tree of that unit as a decode after the pass would.
export function standingCallFlags(g: DispatchRegistry): string[] | null {
	const r = g.raises;
	return r.keptCallFlags;
}

export function checkStoodTree(g: DispatchRegistry, program: Node, unit: int32, flags: string[]): void {
	const r = g.raises;
	r.keptCallFlags = flags;
	markStoodUnit(g, program, unit, true);
	r.keptCallFlags = null;
}

function checkWalkedCalls(g: DispatchRegistry, unit: int32): void {
	const r = g.raises;
	for (let i = 0; i < r.calls.length; i += 1) {
		const verdict = r.callVerdicts[i];
		const target = r.callTargets[i];
		const raises = verdict == CallRaise.Can || (verdict == CallRaise.AsBody && (target < 0 || r.order[target].raises));
		if (r.calls[i].flags.has(raises ? NodeFlag.NonRaisingCall : NodeFlag.RaisingCall) || !r.calls[i].flags.has(raises ? NodeFlag.RaisingCall : NodeFlag.NonRaisingCall)) throw new Error(`internal: unit ${unit} marked alone gives the call at ${r.calls[i].location.line}:${r.calls[i].location.column} raising=${raises}, the walk of every tree the other verdict`);
		if (raises) raiseValue(g, r.callValues[i]);
	}
	for (let i = 0; i < r.statementValues.length; i += 1) {
		const raises = r.valueRaises[i];
		if (!r.statementValues[i].flags.has(raises ? NodeFlag.CanRaise : NodeFlag.CannotRaise)) throw new Error(`internal: unit ${unit} marked alone gives a statement at ${r.statementValues[i].location.line}:${r.statementValues[i].location.column} raising=${raises}, the walk of every tree the other verdict`);
	}
}

// The verdict the inference left on a call or `new`, so emission reads it instead of asking again.
export function inferredCallRaises(call: Readonly<Node>): boolean {
	if (call.flags.has(NodeFlag.RaisingCall)) return true;
	if (call.flags.has(NodeFlag.NonRaisingCall)) return false;
	throw new Error(`internal: a call at ${call.location.line}:${call.location.column} reached emission without a raises verdict`);
}

export function callMayRaise(g: DispatchRegistry, call: Readonly<Node>): boolean {
	return classifyCall(g, call, -1) != CallRaise.Never;
}

export function newMayRaise(g: DispatchRegistry, node: Readonly<Node>): boolean {
	return classifyNew(g, node) != CallRaise.Never;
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
export function bodyIsErrorBlind(g: DispatchRegistry, node: Node | null, unit: int32 = -1): boolean {
	return !anyDescendant(node, (n: Node): Visit => blindVerdict(g, n, unit));
}

function blindVerdict(g: DispatchRegistry, node: Node, unit: int32): Visit {
	if (isNestedRoutine(node)) return Visit.Skip;
	return match (node.kind) {
		NodeKind.ThrowStmt | NodeKind.NewExpr | NodeKind.AwaitExpr | NodeKind.YieldExpr
			| NodeKind.TryCatchStmt | NodeKind.MacroInvocation
			| NodeKind.ReturnStmt | NodeKind.BreakStmt | NodeKind.ContinueStmt => Visit.Hit,
		NodeKind.CallExpr => classifyCall(g, node, unit) != CallRaise.Never || destroyReadsErrorFlag(g, node, unit) ? Visit.Hit : Visit.Descend,
		_ => Visit.Descend,
	};
}

function destroyReadsErrorFlag(g: DispatchRegistry, call: Readonly<Node>, unit: int32): boolean {
	const r = g.raises;
	if (!isDestroyCall(call)) return false;
	const d = call.data as CallExprData;
	const routine = destroyRoutine(r.tables, d.callee.resolvedSym!, d.arguments);
	return routine != null && (bodyApart(g, routine, unit) || !r.tables.leavesErrorFlagUnread.has(routine));
}

function bodyApart(g: DispatchRegistry, sym: Readonly<Symbol>, unit: int32): boolean {
	const r = g.raises;
	if (unit < 0) return false;
	const owner = r.tables.bodyUnits.readonlyGet(sym);
	if (owner == null) throw new Error(`internal: the walked body of '${sym.name}' has no unit`);
	return readsApart(r.tables, owner, unit);
}

// Marks each finally block that runs without touching the error flag, so codegen reads the verdict
// off a node it only holds read-only.
export function markErrorBlindFinallies(g: DispatchRegistry, program: Node | null): void {
	if (program == null) return;
	const unit = programUnitOf(g, program);
	const mark = (node: Node): void => {
		if (node.kind == NodeKind.TryCatchStmt) {
			const fin = (node.data as TryCatchStmtData).finallyBody;
			if (fin != null && bodyIsErrorBlind(g, fin, unit)) fin.flags = fin.flags.incl(NodeFlag.CannotRaise);
		}
		forEachChild(node, mark);
	};
	mark(program);
}

function programUnitOf(g: DispatchRegistry, program: Node): int32 {
	const r = g.raises;
	const unit = r.tables.programUnits.get(program);
	if (unit != null) return unit;
	if (r.tables.reloadable.length > 0) throw new Error(`internal: a module the raises inference did not walk asks which of its finally blocks leave the error flag alone`);
	return -1;
}

export function finallyIsErrorBlind(fin: Readonly<Node>): boolean {
	return fin.flags.has(NodeFlag.CannotRaise);
}
