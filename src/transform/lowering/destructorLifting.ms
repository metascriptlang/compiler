// Destructor Lifting — generate per-type lifecycle hook function bodies
//
// Standard reference implementation for lifecycle hook generation
// Routing table: TypeKind → type family helper
//   fillStrOp()            — string lifecycle
//   fillSeqOp()            — sequence/array lifecycle
//   atomicRefOp()          — ref/ptr lifecycle
//   closureOp()            — closure lifecycle
//   fillBodyObjT()         — value-type object lifecycle
//   fillBodyTup()          — tuple field iteration
//   considerUserDefinedOp  — user hook dispatch (onDestroy/onCopy/etc.)
//   cyclicType()           — cycle detection for ORC
//   checkSelfAssignment()  — early return on dest === src
//
// Generates up to 6 hooks per type:
//   =destroy   TypeName_destroy(self)            — cleanup RC fields
//   =copy      TypeName_copy(dest, src)          — deep copy (assign + incref)
//   =sink      TypeName_sink(dest, src)          — move (transfer ownership)
//   =wasMoved  TypeName_wasMoved(self)           — zero RC handles after move
//   =dup       TypeName_dup(src): TypeName       — clone (init + copy, return)
//   =trace     TypeName_trace(self, callback)    — ORC cycle tracing (cyclic types only)

import { Node, NodeKind, NodeFlag, DeclKind, ProgramData, FunctionDeclData, SourceLocation, makeLoc, InterfaceDeclData, ClassDeclData, ExportDeclData, VariableDeclData, TypeAliasDeclData, IdentifierData, MemberExprData, ArrayAccessData, HiddenDerefData, BlockStmtData, ExprStmtData, WhileStmtData, DoWhileStmtData, IfStmtData, BinaryExprData, ForStmtData, ForOfStmtData, TryCatchStmtData, SwitchStmtData, SwitchCaseData, CallExprData, Type, TypeKind, TypeFlag, AttachedOp, Symbol, SymbolKind, SymbolState, CallingConvention } from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { forEachChild } from "../../ast/visitor";
import { TransformContext, NameSet, CycleCaches, createCycleCaches, nameSetContains, nameSetAdd, createNameSet, createTransformContext } from "../context";
import { attachedOpProc, compilerProc, isRuntimeProcSym, isRuntimeProcCall, makeIdentResolved, makeTypedIdentResolved, makeBlock, makeExprStmt, makeCall, makeMember, makeAssign, makeFnDecl, makeVarDecl, makeReturn, makeIf, makeBinary, makeUnary, makeNull, makeString, makeBool, makeNumber, makeObjectLiteral, makeHiddenAddr, makeHiddenDeref, makeHiddenSubConv, makeWhile, makeArrayAccess } from "../util";
import { isForeignPointer, isUnownedSlot, isReadonlyUnownedSlot, createReadonlyView, copyTypeShallow, isPlainFunctionPointer, int32Type, peelTransparentInstance, distinctBody, distinctLayerBody, isPrimitiveKind, isPrimitiveUnionMember, getAttachedOp, unwrapRef, unwrapRefNullUnion, hasAsgnFlag, isAllStringLiteralUnion, createArray, createPtr, createVar, createPrimitive, createRef, stringType, isStringLike, isAwaitable, isAtomicRef, isUnownedRef, instantiatedBodyCount, resetHeldBeyond, inlineVariantStruct, tupleTypeName, voidType, hasGenericParams, isTagCarriedUnion, isMaybeType, unwrapMaybeType, numberType, arrayElementNeedsCleanup, isUncountedElement, setRepr, hasTypeIdentity, classParentOf, isReadonlyView, isSendableFunction, typeCarriesRef, readonlyCountedElement, storesNothing, isNullableBigInt, propagateToOwner, swapHeldBeyond, copyHeldBeyond, HeldBeyondState, literalTagDiscriminant, peelToStruct, enumMemberValue, runtimeClassSym, typeDisplayName, booleanType, jsMemberKind } from "../../checker/types";
import { storesUnionTag } from "../../checker/fit";
import { arrayHookSuffix, emitEverywhere, noteHookDecl, setSeeding, declaresHere, anonTypeName, isAnonTypeName, arrayCTypeName, isReadonlyStructView, viewedArrayElement, refArrayCellName, hookBaseCName, copyHookSyms, resetHookSyms, anonUnionCName, setOpByKey, aliasOpByKey, requireOpByKey, getOpByKey, bindOpByKey, arrayOpElement, isRuntimeArrayFamily, liftedOp, unrecordedOp, opKey, opTypeKey, hasLiftedOp, swapHookSyms, HookSymsState } from "../../codegen/c/types";
import { TAG_FIELD, VALUE_FIELD } from "./unionTagLower";
import { mayCarryForeignAlignment } from "../../codegen/c/types";
import { parseNumberLiteral } from "../../utils/string";
import { monoInstanceName } from "../../monomorphize/registry";
import { instanceHomeOf, lookupInstanceHook } from "../../checker/instantiate";
import { walkNode } from "../walker";
import { canFormAcycle, isAcyclicRefElement, traceReachesCycle, cellTraceHasEdge, custodyReaches, custodyAddsEdge, formsOnlyOwnedCycles } from "../cycles";
import { makeSymbol, setFlag, hasFlag, SymbolFlag } from "../../checker/symbol";
import { CheckerContext, newSym, addError, instantiationOf, mintingCtx } from "../../checker/context";
import { checkProgram } from "../../checker/checkPass";
import { parseInput, checkedCtx } from "../testUtil";
import { lowerOperators } from "./operatorLower";
import { sizedArrayHookName, raiserBareUnion, raiserFlatCellUnion, raiserStructSlotUnion, unwrapGenericInstance, structCellInfo } from "../../analyzer/classify";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { FieldSink, nodeFields } from "../../ast/fieldspec";

export class LiftedOpsState {
	hooks: HookSymsState;
	held: HeldBeyondState;
}

export function swapLiftedOps(next: LiftedOpsState | null): LiftedOpsState {
	const hooks = swapHookSyms(next != null ? next.hooks : null);
	const held = swapHeldBeyond(next != null ? next.held : null);
	return { hooks, held };
}

// The current lifted ops as a state a lowering can write while the current one stays as it is.
export function copyLiftedOps(): LiftedOpsState {
	return { hooks: copyHookSyms(), held: copyHeldBeyond() };
}

export function freshLiftedOps(): LiftedOpsState {
	const outer = swapLiftedOps(null);
	return swapLiftedOps(outer);
}

export function resetLiftedOps(): void {
	resetHookSyms();
	resetHeldBeyond();
}

// ===== Lift Context (reference TLiftCtx) =====

class LiftCtx {
	checkerCtx: CheckerContext;  // borrowed — do NOT store full TransformContext (causes double-free)
	instantiation: InstantiationState;
	tempCounter: number;
	generated: NameSet;    // fully generated types (dedup)
	trivial: NameSet;
	generating: NameSet;   // currently generating (cycle guard)
	helperOps: HashMap<string, Symbol>;
	collector: Node[];
	cycles: CycleCaches;
	chains: CycleCaches;  // the debug classification, where owned edges count as plain ones: a type it accepts can hold a chain of any depth
	seqTypes: Type[];
	refCellTraces: Type[];
	refCellCustodies: Type[];
	refCellReaches: Type[];
	scannedTypes: HashSet<Type>;
	arraysScanned: HashSet<Type>;
	arraysScannedEpoch: int32;
	refusedArrayElems: HashSet<Type>;
	hookFreeTypes: HashSet<Type>;
	jsBackend: boolean;
	raiserBackend: boolean;
	callsUnavailableCopy: boolean; // the copy hook being lifted calls an UnavailableOp one
	dropOwner: Symbol | null;
	pendingReaches: HashMap<string, Symbol>;
	reachedWhilePending: NameSet;
}

// NodeBuf: heap-allocated buffer for accumulating AST nodes.
// Node[] arrays are passed by value in C (msRefArray = 16-byte struct).
// When helper functions push to a `buf: Node[]` parameter, the push modifies
// a LOCAL COPY — callers never see the new items. NodeBuf is a class (pointer),
// so `nb.items.push(x)` modifies the heap object through the pointer.
class NodeBuf {
	items: Node[];
}

function newBuf(): NodeBuf {
	return { items: [] };
}

// A hook's base name is the C type name codegen emits for the same type. The
// ownership registries dedup on that base, so a base less specific than the
// emitted symbol makes the second declaring module skip hooks it still needs.
function hookCName(typeName: string, t: Type | null, lctx: LiftCtx): string {
	const base = hookBaseCName(typeName, t, lctx.checkerCtx);
	return isReadonlyStructView(t) ? base + "Ro" : base;
}

function withViewedFields(view: Type): Type {
	const c = copyTypeShallow(view);
	c.typeChildren = view.typeChildren.map((f) => f != null ? createReadonlyView(f) : f);
	return c;
}

// Reference parity: only types that completed hook generation have hooks.
// Check both local (this module) and global (any module) registries.
// Struct/Union fields can't form direct cycles (infinite size), so cycles always go through
// Ref/Ptr which has its own handler in fillBody. Safe to check only `generated`.
function namedTypeHasHooks(t: Type, lctx: LiftCtx): boolean {
	return nameSetContains(lctx.generated, opTypeKey(t)) || hasLiftedOp(t, AttachedOp.AttachedDestructor);
}

function fieldTypeHasHooks(t: Type, typeName: string, hook: string, lctx: LiftCtx): boolean {
	if (namedTypeHasHooks(t, lctx)) return true;
	if (nameSetContains(lctx.trivial, opTypeKey(t))) return false;
	if (walksCells(hook) || t.kind != TypeKind.Struct || !nameSetContains(lctx.generating, opTypeKey(t))) return false;
	if (t.sym != null && (t.sym.symbolKind == SymbolKind.Class || t.sym.symbolKind == SymbolKind.Actor || t.sym.symbolKind == SymbolKind.Interface)) return false;
	const cName = hookCName(typeName, t, lctx);
	for (const h of ["destroy", "copy", "sink", "wasMoved"]) {
		liftedOp(t, attachedOpOf(h), cName + hookSuffix(h), null);
	}
	return true;
}

// Unwrap a GenericInstance to (mangledName, concreteStructBody) for hook generation.
// Returns empty mangledName when body not yet instantiated — callers fall through.
//
// Skip boundary: awaitable (Promise) has bespoke codegen — `msFuture_<T>` emitted
// by runtime msFuture ops, not `Promise__<args>`. Emitting mangleMonoName-based
// hooks would reference a struct type codegen never produces → compile error.
// Result was historically here too, but post-migration it flows through the
// standard Union path (boolean-discriminated tagged union).
// ===== Cycle Detection (reference cyclicType) =====
// Determines if a type can form reference cycles (needed for =trace hook).

function holdsDeepChain(t: Type | null, lctx: LiftCtx): boolean {
	return canFormAcycle(t, lctx.chains);
}

function isCyclicType(t: Type, lctx: LiftCtx, visited: NameSet): boolean {
	return canFormAcycle(t, lctx.cycles);
	return false;
}

// ===== Hook Suffix (shared by generateHook + base class dispatch) =====

function hookSuffix(hook: string): string {
	return match (hook) {
		"destroy" => "Destroy",
		"copy" => "Copy",
		"sink" => "Sink",
		"trace" => "Trace",
		"custody" => "Custody",
		"reach" => "Reach",
		"finalize" => "Finalize",
		"release" => "Release",
		_ => "WasMoved",
	};
}

// Reference parity (sfGeneratedOp): mark a generated function node so DRC skips injection.
// Reference sets sfGeneratedOp on the symbol in produceSym/symPrototype.
function liftOp(fnNode: Node, t: Type, orig: Type, op: AttachedOp, name: string): Symbol {
	if (orig != t && getOpByKey(t, op) == null) {
		const proto = getOpByKey(orig, op);
		if (proto != null) bindOpByKey(t, op, proto);
	}
	const sym = liftedOp(t, op, name, fnNode.nodeType);
	sym.state = SymbolState.Checked;
	fnNode.resolvedSym = sym;
	return sym;
}

function liftHelperOp(fnNode: Node, name: string, hook: string, lctx: LiftCtx): Symbol {
	const sym = makeSymbol(name, SymbolKind.Function, fnNode.nodeType, false);
	setFlag(sym, SymbolFlag.GeneratedOp);
	if (hook == "destroy") setFlag(sym, SymbolFlag.DestroyOp);
	else if (hook == "wasMoved") setFlag(sym, SymbolFlag.WasMovedOp);
	fnNode.resolvedSym = sym;
	lctx.helperOps.set(name, sym);
	return sym;
}

function aliasLiftedOps(orig: Type, canon: Type): void {
	if (orig == canon) return;
	aliasOpByKey(orig, canon, AttachedOp.AttachedDestructor);
	aliasOpByKey(orig, canon, AttachedOp.AttachedAsgn);
	aliasOpByKey(orig, canon, AttachedOp.AttachedSink);
	aliasOpByKey(orig, canon, AttachedOp.AttachedWasMoved);
	aliasOpByKey(orig, canon, AttachedOp.AttachedTrace);
	aliasOpByKey(orig, canon, AttachedOp.AttachedCustody);
	aliasOpByKey(orig, canon, AttachedOp.AttachedReach);
	aliasOpByKey(orig, canon, AttachedOp.AttachedFinalize);
	aliasOpByKey(orig, canon, AttachedOp.AttachedRelease);
	aliasOpByKey(orig, canon, AttachedOp.AttachedDup);
}


// Set hook function param/return types to concrete Types.
// Reference parity: symPrototype sets dest.typ/src.typ directly, never string names.
// We set each param individually because makeFnDecl can't resolve named struct types.
function setHookParamType(fnNode: Node, index: number, t: Type): void {
	if (fnNode.nodeType != null && fnNode.nodeType.typeChildren != null
		&& index < fnNode.nodeType.typeChildren.length) {
		fnNode.nodeType.typeChildren[index] = t;
	}
}

function setHookReturnType(fnNode: Node, t: Type): void {
	if (fnNode.nodeType != null) {
		fnNode.nodeType.typeReturn = t;
	}
}

// ===== Reference defaultOp =====
// Primitives: copy/sink => assign, destroy => no-op, wasMoved => zero the field

function defaultOp(hook: string, x: Node, y: Node, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	if (hook == "copy" || hook == "sink") {
		buf.items.push(makeExprStmt(makeAssign(x, y, loc), loc));
	} else if (hook == "wasMoved") {
		genCall("msPlainWasMoved", hook, x, y, buf, loc, lctx);
	}
}

// ===== Node Path Cloning (reference parity: field access creates fresh trees) =====
// Deep-copies MemberExpr/Identifier chains so markPointerParams won't double-wrap shared refs.

function clonePath(node: Node, loc: SourceLocation): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.Identifier) {
		const d = node.data as IdentifierData;
		if (node.resolvedSym == null) {
			throw new Error(`internal: hook body generation reached identifier '${d.name}' without its symbol`);
		}
		return makeTypedIdentResolved(node.resolvedSym, node.nodeType, loc);
	}
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		const r = makeMember(clonePath(d.object, loc), d.property, loc);
		r.nodeType = node.nodeType;
		return r;
	}
	// reference parity: array access always creates fresh nodes
	if (node.kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		const r = makeArrayAccess(clonePath(d.array, loc), clonePath(d.index, loc), loc);
		r.nodeType = node.nodeType;
		return r;
	}
	if (node.kind == NodeKind.HiddenDeref) {
		const d = node.data as HiddenDerefData;
		const r = makeHiddenDeref(clonePath(d.expr, loc), loc);
		r.nodeType = node.nodeType;
		return r;
	}
	return node;
}

// ===== Emit helpers =====

function attachedOpOf(hook: string): AttachedOp {
	return match (hook) {
		"destroy" => AttachedOp.AttachedDestructor,
		"copy" => AttachedOp.AttachedAsgn,
		"sink" => AttachedOp.AttachedSink,
		"wasMoved" => AttachedOp.AttachedWasMoved,
		"dup" => AttachedOp.AttachedDup,
		"trace" => AttachedOp.AttachedTrace,
		"custody" => AttachedOp.AttachedCustody,
		"reach" => AttachedOp.AttachedReach,
		"finalize" => AttachedOp.AttachedFinalize,
		"release" => AttachedOp.AttachedRelease,
		_ => { throw new Error(`internal: '${hook}' names no type-bound operation`); },
	};
}

// The trace and the custody walk share one shape: (self, callback), pushing the cells they reach.
function walksCells(hook: string): boolean {
	return hook == "trace" || hook == "custody" || hook == "reach";
}

// Whether a cell-walking hook enters a value of type `t`: the trace when it reaches a cell that
// can form a cycle, the custody walk also through refs to acyclic cells.
function walksValue(hook: string, t: Type | null, lctx: LiftCtx): boolean {
	if (hook == "trace") return traceReachesCycle(t, lctx.cycles);
	if (hook == "custody") return custodyReaches(t, lctx.cycles);
	if (hook == "reach") return typeCarriesRef(t);
	return true;
}

// The op a custody walk calls for a value of type `t`: its own when it differs from the trace.
function custodyOpOf(t: Type): Symbol | null {
	const own = getOpByKey(t, AttachedOp.AttachedCustody);
	return own != null ? own : getOpByKey(t, AttachedOp.AttachedTrace);
}

function requireWalkOp(t: Type, hook: string, lctx: LiftCtx): Symbol {
	if (hook == "reach" && getOpByKey(t, AttachedOp.AttachedReach) == null) {
		const typeId = opTypeKey(t);
		const pending = lctx.pendingReaches.get(typeId);
		if (pending != null) {
			nameSetAdd(lctx.reachedWhilePending, typeId);
			return pending;
		}
	}
	if (hook != "custody") return requireOpByKey(t, attachedOpOf(hook));
	const op = custodyOpOf(t);
	if (op == null) throw new Error(`internal: custody walk reached ${opTypeKey(t)} with neither a custody nor a trace op`);
	return op;
}

// Emit runtime call — unary (destroy/wasMoved) or binary (copy/sink)
function genCall(name: string, hook: string, x: Node, y: Node, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	genOpCall(attachedOpProc(lctx.checkerCtx, name, attachedOpOf(hook)), hook, x, y, buf, loc);
}

function genOpCall(sym: Symbol, hook: string, x: Node, y: Node, buf: NodeBuf, loc: SourceLocation): void {
	const callee = makeTypedIdentResolved(sym, null, loc);
	if (hook == "destroy" || hook == "wasMoved" || hook == "release") {
		buf.items.push(makeExprStmt(makeCall(callee, [x], loc), loc));
	} else {
		buf.items.push(makeExprStmt(makeCall(callee, [x, y], loc), loc));
	}
}

// Copy-ref pattern: for 2-arg copy functions (msStringCopy), emit =copy(&dest, src) directly.
function genCopyRef(increfFn: string, x: Node, y: Node, fieldName: string, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	const increfSym = attachedOpProc(lctx.checkerCtx, increfFn, AttachedOp.AttachedAsgn);
	// Reference parity: msStringCopy is 2-arg =copy(&dest, src) — handles destroy-old internally
	if (isRuntimeProcSym(increfSym, "msStringCopy") || isRuntimeProcSym(increfSym, "msBigIntCopy")) {
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(increfSym, null, loc),
			[makeHiddenAddr(clonePath(x, loc), loc), clonePath(y, loc)], loc), loc));
		return;
	}
	if (isRuntimeProcSym(increfSym, "msClosureCopy") || isRuntimeProcSym(increfSym, "msClosureCopyRo")) {
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(increfSym, null, loc), [clonePath(y, loc)], loc), loc));
		genCall(increfFn == "msClosureCopyRo" ? "msClosureSinkRo" : "msClosureSink", "sink", clonePath(x, loc), clonePath(y, loc), buf, loc, lctx);
		return;
	}
	throw new Error(`internal: genCopyRef has no copy for '${increfFn}'; refs copy through refOp`);
}

// Inline sink: destroy old value + raw assign (eliminates per-field function call)
function genInlineSink(destroyFn: string, xf: Node, yf: Node, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	genCall(destroyFn, "destroy", xf, yf, buf, loc, lctx);
	// Clone xf for assign to avoid AST sharing (markPointerParams mutates in-place)
	buf.items.push(makeExprStmt(makeAssign(clonePath(xf, loc), yf, loc), loc));
}

// ===== Type Family Helpers (Modular pattern) =====
// Each helper owns all runtime names for its type family.

// --- Standard string hook generator ---
function stringOp(hook: string, xf: Node, yf: Node, fieldName: string, empties: boolean, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	match (hook) {
		"destroy" => {
			genCall("msStringDecref", hook, xf, yf, buf, loc, lctx);
			if (empties) genCall("msStringWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
		},
		"copy" => { genCopyRef("msStringCopy", xf, yf, fieldName, buf, loc, lctx); },
		"sink" => { genInlineSink("msStringDecref", xf, yf, buf, loc, lctx); },
		"wasMoved" => { genCall("msStringWasMoved", hook, xf, yf, buf, loc, lctx); },
		_ => {},
	};
}

function bigIntOp(hook: string, xf: Node, yf: Node, fieldName: string, empties: boolean, heldType: Type, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	if (hook == "copy") genCopyRef("msBigIntCopy", xf, yf, fieldName, buf, loc, lctx);
	else refOp(hook, xf, yf, empties, heldType, false, false, lctx, buf, loc);
}

function liftSym(lctx: LiftCtx, kind: SymbolKind, name: string, t: Type | null, mutable: boolean = false): Symbol {
	if (lctx.checkerCtx == null) throw new Error(`internal: lifted symbol '${name}' has no checker context to mint it from`);
	const sym = newSym(lctx.checkerCtx, kind, name, t);
	if (mutable) setFlag(sym, SymbolFlag.Mutable);
	return sym;
}

function liftTempSym(lctx: LiftCtx, name: string, t: Type | null): Symbol {
	const sym = liftSym(lctx, SymbolKind.Temp, name, t);
	sym.state = SymbolState.Checked;
	return sym;
}

function storeThenDestroyWhole(objType: Type, s1: Symbol, s2: Symbol, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const dest = hookParamDeref(s1, loc);
	dest.nodeType = objType;
	const src = hookParamDeref(s2, loc);
	src.nodeType = objType;
	const old = storeKeepingOld(dest, src, lctx, buf, loc);
	buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(requireOpByKey(objType, AttachedOp.AttachedDestructor), null, loc),
		[makeHiddenAddr(old, loc)], loc), loc));
}

function storeKeepingOld(xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): Node {
	const old = keepOld(xf, lctx, buf, loc);
	buf.items.push(makeExprStmt(makeAssign(clonePath(xf, loc), clonePath(yf, loc), loc), loc));
	return old;
}

function keepOld(xf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): Node {
	const ctr = lctx.tempCounter;
	lctx.tempCounter = ctr + 1;
	const oldName = "$old_" + ctr.toString();
	const oldInit = clonePath(xf, loc);
	if (oldInit.nodeType == null) oldInit.nodeType = xf.nodeType;
	if (oldInit.nodeType == null) throw new Error(`internal: a hook store at ${loc.line}:${loc.column} has an untyped destination, so its old value cannot be kept`);
	const oldSym = liftTempSym(lctx, oldName, oldInit.nodeType);
	const oldDecl = makeVarDecl(oldName, oldInit, DeclKind.Let, loc);
	oldDecl.resolvedSym = oldSym;
	buf.items.push(oldDecl);
	return makeTypedIdentResolved(oldSym, oldInit.nodeType, loc);
}

function heldCount(self: Symbol, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): Node {
	const ctr = lctx.tempCounter;
	lctx.tempCounter = ctr + 1;
	const name = "$held_" + ctr.toString();
	const t = createPrimitive(TypeKind.Int64);
	const read = makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msHeldCount"), null, loc), [makeIdentResolved(self, loc)], loc);
	read.nodeType = t;
	const sym = liftTempSym(lctx, name, t);
	const decl = makeVarDecl(name, read, DeclKind.Let, loc);
	decl.resolvedSym = sym;
	buf.items.push(decl);
	return makeTypedIdentResolved(sym, t, loc);
}

function takeOutThenDestroy(destroyName: string, wasMovedName: string, xf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const old = keepOld(xf, lctx, buf, loc);
	genCall(wasMovedName, "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
	genCall(destroyName, "destroy", old, clonePath(old, loc), buf, loc, lctx);
}

function dropEdge(edgeFn: string, owner: Symbol, xf: Node, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, edgeFn), null, loc), [makeIdentResolved(owner, loc), xf], loc), loc));
}

function takeOutThenDropEdge(edgeFn: string, owner: Symbol, xf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const old = keepOld(xf, lctx, buf, loc);
	genCall("msPtrWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
	dropEdge(edgeFn, owner, old, buf, loc, lctx);
}

function isArrayCell(t: Type): boolean {
	return t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array;
}

function emptiesSlot(hook: string, x: Node, fieldName: string): boolean {
	if (hook != "destroy") return false;
	if (fieldName != "") return true;
	if (x.kind != NodeKind.ArrayAccess) return false;
	const arrT = (x.data as ArrayAccessData).array.nodeType;
	return arrT != null && arrT.kind == TypeKind.SizedArray;
}

// --- Inline element loop (reference parity: unrolled loops for elements) ---
// Generates: var $i = 0; while ($i < arr.length) { fillBody(elem, arr[$i], ...); $i = $i + 1; }
function genArrayLoop(hook: string, elemType: Type, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	genElementLoop(hook, elemType, null, xf, yf, lctx, buf, loc);
}

function genElementLoop(hook: string, elemType: Type, bound: Node | null, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const ctr = lctx.tempCounter;
	lctx.tempCounter = ctr + 1;
	const counterName = "$i_" + ctr.toString();
	const counterSym = liftTempSym(lctx, counterName, lctx.raiserBackend ? int32Type() : numberType());
	const counterDecl = makeVarDecl(counterName, makeNumber(0, loc), DeclKind.Let, loc);
	counterDecl.resolvedSym = counterSym;

	// reference parity: set nodeType on result.
	// Set nodeType on cloned array expressions so nativeLower can rewrite arr[i] → msXxxArrayAccess(arr, i).
	const arrType = xf.nodeType;
	const xClone = clonePath(xf, loc);
	if (xClone.nodeType == null && arrType != null) { xClone.nodeType = arrType; }
	const lenAccess = bound != null ? bound : makeMember(clonePath(xf, loc), "length", loc);
	const cond = makeBinary(makeTypedIdentResolved(counterSym, null, loc), "<", lenAccess, loc);

	const xi = makeArrayAccess(xClone, makeTypedIdentResolved(counterSym, null, loc), loc);
	xi.nodeType = elemType;
	const bodyBuf = newBuf();
	const visited: NameSet = createNameSet();
	const dropOwner = lctx.dropOwner;
	lctx.dropOwner = null;

	if (walksCells(hook)) {
		// Reference: trace passes raw callback (y), not y[i]
		fillBody(hook, xi, yf, "", elemType, lctx, bodyBuf, visited, loc);
	} else if (hook == "copy" || hook == "sink") {
		const yClone = clonePath(yf, loc);
		if (yClone.nodeType == null && yf.nodeType != null) { yClone.nodeType = yf.nodeType; }
		const yi = makeArrayAccess(yClone, makeTypedIdentResolved(counterSym, null, loc), loc);
		fillBody(hook, xi, yi, "", elemType, lctx, bodyBuf, visited, loc);
	} else {
		fillBody(hook, xi, xi, "", elemType, lctx, bodyBuf, visited, loc);
	}
	lctx.dropOwner = dropOwner;
	if (bodyBuf.items.length == 0) return;
	buf.items.push(counterDecl);

	// $i = $i + 1
	bodyBuf.items.push(makeExprStmt(makeAssign(
		makeTypedIdentResolved(counterSym, null, loc),
		makeBinary(makeTypedIdentResolved(counterSym, null, loc), "+", makeNumber(1, loc), loc),
		loc
	), loc));

	buf.items.push(makeWhile(cond, makeBlock(bodyBuf.items, loc), loc));
}

function genShrinkLoop(elemType: Type, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const ctr = lctx.tempCounter;
	lctx.tempCounter = ctr + 1;
	const counterName = "$i_" + ctr.toString();
	const counterSym = liftTempSym(lctx, counterName, lctx.raiserBackend ? int32Type() : numberType());
	const counterDecl = makeVarDecl(counterName, makeMember(clonePath(xf, loc), "length", loc), DeclKind.Let, loc);
	counterDecl.resolvedSym = counterSym;
	const cond = makeBinary(makeTypedIdentResolved(counterSym, null, loc), ">", makeMember(clonePath(yf, loc), "length", loc), loc);
	const bodyBuf = newBuf();
	bodyBuf.items.push(makeExprStmt(makeAssign(
		makeTypedIdentResolved(counterSym, null, loc),
		makeBinary(makeTypedIdentResolved(counterSym, null, loc), "-", makeNumber(1, loc), loc),
		loc
	), loc));
	const xi = makeArrayAccess(clonePath(xf, loc), makeTypedIdentResolved(counterSym, null, loc), loc);
	fillBody("destroy", xi, xi, "", elemType, lctx, bodyBuf, createNameSet(), loc);
	if (bodyBuf.items.length == 1) return;
	buf.items.push(counterDecl);
	buf.items.push(makeWhile(cond, makeBlock(bodyBuf.items, loc), loc));
}

function runtimeCellDestroy(elem: Type | null, canon: Type, lctx: LiftCtx): string {
	if (elem == null || isUncountedElement(elem) || isPlainFunctionPointer(elem)) return "msNumberArrayDestroy";
	if (elem.kind == TypeKind.String) return "msStringArrayDestroy";
	if (elem.kind == TypeKind.Function) return isSendableFunction(elem) || isReadonlyView(canon) ? "msRoClosureArrayDestroy" : "msClosureArrayDestroy";
	if (readonlyCountedElement(canon, elem)) return "msRoRefArrayDestroy";
	if (isUnownedSlot(elem)) return isReadonlyView(canon) || isReadonlyUnownedSlot(elem) ? "msUnownedRoRefArrayDestroy" : "msUnownedRefArrayDestroy";
	if (isAcyclicRefElement(elem, lctx.cycles)) return "msAcyclicRefArrayDestroy";
	if (elem.kind == TypeKind.Ref || elem.kind == TypeKind.Ptr) {
		if (elem.sym != null && elem.sym.symbolKind == SymbolKind.Actor) return "msNumberArrayDestroy";
		if (isAtomicRef(elem)) return "msAtomicRefArrayDestroy";
		return elem.kind == TypeKind.Ref && !isCyclicType(elem, lctx, createNameSet()) ? "msAcyclicRefArrayDestroy" : "msRefArrayDestroy";
	}
	const family = arrayCTypeName(canon);
	if (family == "msRefArray") return "msRefArrayDestroy";
	if (family == "msStringArray" && arrayElementNeedsCleanup(elem)) return "msStringArrayDestroy";
	if (family == "msClosureArray" && arrayElementNeedsCleanup(elem)) return "msClosureArrayDestroy";
	return "msNumberArrayDestroy";
}

function registerArrayOps(arrT: Type, lctx: LiftCtx): void {
	if (hasGenericParams(arrT)) return;
	const elem = viewedArrayElement(arrT);
	const cell = createRef(arrT);
	if (getOpByKey(cell, AttachedOp.AttachedDestructor) != null) return;
	const canon = elem == arrT.typeReturn ? arrT : createArray(elem);
	let cellDestroy: Symbol = attachedOpProc(lctx.checkerCtx, runtimeCellDestroy(elem, canon, lctx), AttachedOp.AttachedDestructor);
	if (!isRuntimeArrayFamily(canon)) {
		const seqName = arrayCTypeName(canon) + arrayHookSuffix(canon);
		for (const hook of ["destroy", "copy", "sink", "wasMoved"]) {
			liftedOp(canon, attachedOpOf(hook), seqName + hookSuffix(hook), null);
		}
		lctx.seqTypes.push(canon);
		const pointerElem = elem != null && (elem.kind == TypeKind.Ref || elem.kind == TypeKind.Ptr || elem.kind == TypeKind.String || elem.kind == TypeKind.Function);
		if (!pointerElem && elem != null && (arrayElementNeedsCleanup(elem) || mayCarryForeignAlignment(elem))) cellDestroy = requireOpByKey(canon, AttachedOp.AttachedDestructor);
	}
	bindOpByKey(cell, AttachedOp.AttachedDestructor, cellDestroy);
	if (elem != null && elem.kind == TypeKind.Array) registerArrayOps(elem, lctx);
}

function elemNeedsLoop(elem: Type | null): boolean {
	if (elem == null || isPrimitiveKind(elem.kind)) return false;
	// Actor-handle elements are DRC-exempt (classify.ms classifyArray) — free the array
	// storage but never per-element decref, else the shared actors double-free.
	return !((elem.kind == TypeKind.Ref || elem.kind == TypeKind.Ptr)
		&& elem.sym != null && elem.sym.symbolKind == SymbolKind.Actor);
}

// --- Standard sequence/array hook generator (reference parity: reference sequence op) ---
// Primitive elements: runtime macros (no per-element cleanup).
// Non-primitive elements: inline loops via genArrayLoop (reference loop pattern).
function arrayOp(hook: string, elem: Type, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const needsElemLoop = elemNeedsLoop(elem);
	const isU8Elem = elem != null && elem.kind == TypeKind.Uint8;
	if (needsElemLoop && elem != null) registerArrayOps(createArray(elem), lctx);
	match (hook) {
		"destroy" => {
			if (needsElemLoop) {
				const old = keepOld(xf, lctx, buf, loc);
				if (!(lctx.raiserBackend && xf.kind == NodeKind.MemberExpr)) genCall("msArrayWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
				const owner = lctx.dropOwner;
				const cellDestroy = owner != null ? runtimeCellDestroy(elem, createArray(elem), lctx) : "";
				if (cellDestroy == "msRefArrayDestroy" || (cellDestroy == "msAcyclicRefArrayDestroy" && holdsDeepChain(elem, lctx))) {
					dropEdge(cellDestroy == "msRefArrayDestroy" ? "msRefArrayDropEdges" : "msAcyclicRefArrayDropEdges", owner as Symbol, old, buf, loc, lctx);
					return;
				}
				if (lctx.raiserBackend) loopUnlessRaiserCollectorCleared(elem, old, lctx, buf, loc);
				else genArrayLoop("destroy", elem, old, clonePath(old, loc), lctx, buf, loc);
				genCall("msArrayDestroy", hook, clonePath(old, loc), old, buf, loc, lctx);
			} else {
				genCall(isU8Elem ? "msArrayUint8Destroy" : "msArrayDestroy", hook, xf, yf, buf, loc, lctx);
			}
		},
		"copy" => {
			if (needsElemLoop && elem != null && elem.kind == TypeKind.String) {
				// String arrays: use bulk msArrayStringCopy (allocates new payload, copies + increfs each element).
				// The per-element loop generates msStringCopy(&arr[i], src[i]) which writes to a
				// C temporary instead of the array slot (msArrayAccess returns by value).
				genCall("msArrayStringCopy", hook, xf, yf, buf, loc, lctx);
			} else if (needsElemLoop) {
				genShrinkLoop(elem, xf, yf, lctx, buf, loc);
				genCall("msArraySetLen", hook, xf, yf, buf, loc, lctx);
				genArrayLoop("copy", elem, xf, yf, lctx, buf, loc);
			} else if (isU8Elem || lctx.raiserBackend) {
				genCall(isU8Elem ? "msArrayUint8Copy" : "msArrayCopy", hook, xf, yf, buf, loc, lctx);
			} else {
				genCall("msArraySetLen", hook, xf, yf, buf, loc, lctx);
				genCall("msArrayCopyPayload", hook, clonePath(xf, loc), clonePath(yf, loc), buf, loc, lctx);
			}
		},
		"sink" => {
			if (lctx.raiserBackend) {
				const store = makeBlock([makeExprStmt(makeAssign(clonePath(xf, loc), clonePath(yf, loc), loc), loc)], loc);
				buf.items.push(makeIf(makeBinary(clonePath(xf, loc), "!==", clonePath(yf, loc), loc), store, null as unknown as Node, loc));
				return;
			}
			const old = storeKeepingOld(xf, yf, lctx, buf, loc);
			const guardCond = makeBinary(makeMember(clonePath(old, loc), "p", loc), "!==", makeMember(clonePath(xf, loc), "p", loc), loc);
			const destroyBuf = newBuf();
			arrayOp("destroy", elem, clonePath(old, loc), clonePath(old, loc), lctx, destroyBuf, loc);
			buf.items.push(makeIf(guardCond, makeBlock(destroyBuf.items, loc), null as unknown as Node, loc));
		},
		"wasMoved" => { genCall("msArrayWasMoved", hook, xf, yf, buf, loc, lctx); },
		"trace" => {
			// Reference parity: only trace array elements if element type can form cycles
			if (needsElemLoop && elem != null) {
				const av: NameSet = createNameSet();
				if (isCyclicType(elem, lctx, av)) {
					genArrayLoop("trace", elem, xf, yf, lctx, buf, loc);
				}
			}
		},
		"custody" => {
			if (needsElemLoop && elem != null && custodyReaches(elem, lctx.cycles)) {
				genArrayLoop("custody", elem, xf, yf, lctx, buf, loc);
			}
		},
		"reach" => {
			if (needsElemLoop && elem != null && typeCarriesRef(elem)) genArrayLoop("reach", elem, xf, yf, lctx, buf, loc);
		},
		_ => {},
	};
}

function loopUnlessRaiserCollectorCleared(elem: Type, old: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const loop = newBuf();
	genArrayLoop("destroy", elem, old, clonePath(old, loc), lctx, loop, loc);
	if (loop.items.length > 0) buf.items.push(makeIf(makeBinary(clonePath(old, loc), "!==", makeNull(loc), loc), makeBlock(loop.items, loc), null as unknown as Node, loc));
}

// --- Standard atomic reference hook generator ---
// isCyclic: true for types that can form reference cycles (reference parity: atomicRefOp)
// Cyclic types use msDecrefCyclic/msIncrefCyclic
function refOp(hook: string, xf: Node, yf: Node, empties: boolean, heldType: Type, isCyclic: boolean, atomic: boolean, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const flavor = isReadonlyView(heldType) ? "Ro" : "";
	const decrefFn = atomic ? "msAtomicDecref" : (isCyclic ? "msDecrefCyclic" + flavor : (isAwaitable(heldType) ? "msDecrefFuture" : "msDecref" + flavor));
	const increfFn = atomic ? "msAtomicIncref" : (isCyclic ? "msIncrefCyclic" + flavor : "msIncref" + flavor);
	const edgeFn = (isCyclic ? "msDecrefCyclicEdge" : "msDecrefAcyclicEdge") + flavor;
	match (hook) {
		"destroy" => {
			const owner = lctx.dropOwner;
			const edge = owner != null && !atomic && (isCyclic || (!isAwaitable(heldType) && holdsDeepChain(heldType, lctx)));
			if (empties && !isArrayCell(heldType)) {
				if (edge) takeOutThenDropEdge(edgeFn, owner as Symbol, xf, lctx, buf, loc);
				else takeOutThenDestroy(decrefFn, "msPtrWasMoved", xf, lctx, buf, loc);
			} else {
				if (edge) dropEdge(edgeFn, owner as Symbol, xf, buf, loc, lctx);
				else genCall(decrefFn, hook, xf, yf, buf, loc, lctx);
				if (empties) genCall("msPtrWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
			}
		},
		"copy" => {
			const incref = makeTypedIdentResolved(attachedOpProc(lctx.checkerCtx, increfFn, AttachedOp.AttachedAsgn), null, loc);
			buf.items.push(makeExprStmt(makeCall(incref, [clonePath(yf, loc)], loc), loc));
			const old = storeKeepingOld(xf, yf, lctx, buf, loc);
			genCall(decrefFn, "destroy", old, old, buf, loc, lctx);
		},
		"sink" => {
			const old = storeKeepingOld(xf, yf, lctx, buf, loc);
			genCall(decrefFn, "destroy", old, old, buf, loc, lctx);
		},
		"wasMoved" => { genCall("msPtrWasMoved", hook, xf, yf, buf, loc, lctx); },
		"trace" => {
			// Arc<T> is acyclic by construction — its atomic rc is the sole owner accountant,
			// so it must never be traced into the cycle collector (a non-atomic flag mutation
			// there would race the atomic count). Acyclic pointees are skipped (NIM-REF AN-20).
			if (!atomic && isCyclic) {
				buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msOrcTraceRef" + flavor), null, loc), [makeHiddenAddr(xf, loc), yf], loc), loc));
			}
		},
		"custody" => {
			if (!atomic && (isCyclic || custodyReaches(heldType, lctx.cycles))) {
				buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msOrcTraceRef" + flavor), null, loc), [makeHiddenAddr(xf, loc), yf], loc), loc));
			}
		},
		"reach" => {
			if (!atomic) buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msOrcTraceRef"), null, loc), [makeHiddenAddr(xf, loc), yf], loc), loc));
		},
		_ => {},
	};
}

// An Unowned<T> field counts on its target's second count: never traced, never the last strong owner.
function unownedOp(hook: string, xf: Node, yf: Node, readonly: boolean, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const decrefFn = readonly ? "msUnownedDecrefRo" : "msUnownedDecref";
	match (hook) {
		"destroy" => { genCall(decrefFn, hook, xf, yf, buf, loc, lctx); },
		"copy" => {
			const incref = makeTypedIdentResolved(attachedOpProc(lctx.checkerCtx, readonly ? "msUnownedIncrefRo" : "msUnownedIncref", AttachedOp.AttachedAsgn), null, loc);
			buf.items.push(makeExprStmt(makeCall(incref, [clonePath(yf, loc)], loc), loc));
			const old = storeKeepingOld(xf, yf, lctx, buf, loc);
			genCall(decrefFn, "destroy", old, old, buf, loc, lctx);
		},
		"sink" => {
			const old = storeKeepingOld(xf, yf, lctx, buf, loc);
			genCall(decrefFn, "destroy", old, old, buf, loc, lctx);
		},
		"wasMoved" => { genCall("msPtrWasMoved", hook, xf, yf, buf, loc, lctx); },
		_ => {},
	};
}

interface HookLiftScope {
	callsUnavailableCopy: boolean;
	dropOwner: Symbol | null;
}

function beginHookLift(lctx: LiftCtx): HookLiftScope {
	const outer: HookLiftScope = { callsUnavailableCopy: lctx.callsUnavailableCopy, dropOwner: lctx.dropOwner };
	lctx.callsUnavailableCopy = false;
	lctx.dropOwner = null;
	return outer;
}

function closeHookLift(lctx: LiftCtx, outer: HookLiftScope, hook: string, unavailable: boolean): boolean {
	const callsUnavailable = hook == "copy" && (unavailable || lctx.callsUnavailableCopy);
	lctx.callsUnavailableCopy = outer.callsUnavailableCopy;
	lctx.dropOwner = outer.dropOwner;
	return callsUnavailable;
}

function endHookLift(lctx: LiftCtx, outer: HookLiftScope, hook: string, sym: Symbol, unavailable: boolean): void {
	if (closeHookLift(lctx, outer, hook, unavailable)) setFlag(sym, SymbolFlag.UnavailableOp);
}

// --- Standard value-type object hook generator ---
// Reference parity: Named-type hooks take pointer params (ccgIntroducedPtr).
// Wrap field accesses in HiddenAddr so codegen emits &(self.field).
function namedObjOp(hook: string, t: Type, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	if (hook == "sink" && !sinkRunsUserOnMove(lctx.instantiation, t)) {
		const old = storeKeepingOld(xf, yf, lctx, buf, loc);
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(requireOpByKey(t, AttachedOp.AttachedDestructor), null, loc), [makeHiddenAddr(old, loc)], loc), loc));
		return;
	}
	const op = requireWalkOp(t, hook, lctx);
	if (hook == "copy" && hasFlag(op, SymbolFlag.UnavailableOp)) lctx.callsUnavailableCopy = true;
	// Named-type hooks expect pointers — wrap in HiddenAddr
	const ax = makeHiddenAddr(xf, loc);
	if (hook == "destroy" || hook == "wasMoved") {
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(op, null, loc), [ax], loc), loc));
	} else if (walksCells(hook)) {
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(op, null, loc), [ax, yf], loc), loc));
	} else {
		const ay = makeHiddenAddr(yf, loc);
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(op, null, loc), [ax, ay], loc), loc));
	}
}

// A nullable distinct is a union whose arm is live when the slot is not null: its hooks run on
// the live arm only, in the order of a case object's (generateUnionArms).
function nullableDistinctOp(hook: string, held: Type, xf: Node, yf: Node, empties: boolean, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const onLiveArm = (op: string, x: Node, y: Node, live: Node): void => {
		const arm = newBuf();
		fillBody(op, clonePath(x, loc), clonePath(y, loc), "", held, lctx, arm, createNameSet(), loc);
		buf.items.push(makeIf(makeBinary(clonePath(live, loc), "!==", makeNull(loc), loc), makeBlock(arm.items, loc), null as unknown as Node, loc));
	};
	match (hook) {
		"destroy" => {
			if (empties) {
				const old = keepOld(xf, lctx, buf, loc);
				genCall("msPtrWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
				onLiveArm("destroy", old, old, old);
			} else {
				onLiveArm("destroy", xf, xf, xf);
			}
		},
		"copy" => {
			const old = keepOld(xf, lctx, buf, loc);
			genCall("msPtrWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
			onLiveArm("copy", xf, yf, yf);
			onLiveArm("destroy", old, old, old);
		},
		"sink" => {
			const old = storeKeepingOld(xf, yf, lctx, buf, loc);
			onLiveArm("destroy", old, old, old);
		},
		"wasMoved" => {
			onLiveArm("wasMoved", xf, xf, xf);
			genCall("msPtrWasMoved", "wasMoved", clonePath(xf, loc), xf, buf, loc, lctx);
		},
		"trace" | "custody" | "reach" => { onLiveArm(hook, xf, yf, xf); },
		_ => { throw new Error(`internal: a nullable distinct field has no '${hook}' operation`); },
	};
}

function distinctHookName(d: Type): string {
	return d.kind == TypeKind.GenericInstance ? monoInstanceName(d) : d.typeName;
}

// Reference tyDistinct arm: a distinct, plain or a generic instance, runs its own hook when it
// has one and is otherwise its body.
function distinctOp(hook: string, d: Type, x: Node, y: Node, fieldName: string, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, visited: NameSet, loc: SourceLocation, tuplePosition: number): void {
	if (!distinctTakesOp(d, hook, lctx)) {
		fillBody(hook, x, y, fieldName, distinctBody(d) as Type, lctx, buf, visited, loc, tuplePosition);
	} else if (walksValue(hook, d, lctx)) {
		ensureHooks(distinctHookName(d), d, null as unknown as Type, d, false, lctx, loc);
		namedObjOp(hook, d, xf, yf, lctx, buf, loc);
	}
}

// --- Parameterized runtime op (shared by closure, map) ---
function runtimeOp(prefix: string, destroyName: string, copySuffix: string, wasMovedSuffix: string, traceSuffix: string, hasTrace: boolean, hook: string, xf: Node, yf: Node, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	match (hook) {
		"destroy" => { genCall(destroyName, hook, xf, yf, buf, loc, lctx); },
		"copy" => { genCall(prefix + copySuffix, hook, xf, yf, buf, loc, lctx); },
		"sink" => { genInlineSink(destroyName, xf, yf, buf, loc, lctx); },
		"wasMoved" => { genCall(prefix + wasMovedSuffix, hook, xf, yf, buf, loc, lctx); },
		"trace" | "custody" | "reach" => { if (hasTrace) genCall(prefix + traceSuffix, "trace", xf, yf, buf, loc, lctx); },
		_ => {},
	};
}

// ===== fillBody — pure routing table (Standard pattern) =====
// Routes TypeKind to type family helper. No inline hook logic.

function positionalMember(obj: Node, position: number, loc: SourceLocation): Node {
	return makeArrayAccess(obj, makeNumber(position, loc), loc);
}

function valueCellOp(hook: string, xf: Node, yf: Node, empties: boolean, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const cell = structCellInfo(lctx.checkerCtx);
	match (hook) {
		"destroy" => {
			if (!empties) {
				genOpCall(cell.destroyFn!, hook, xf, yf, buf, loc);
				return;
			}
			const old = keepOld(xf, lctx, buf, loc);
			genOpCall(cell.wasMovedFn!, "wasMoved", clonePath(xf, loc), xf, buf, loc);
			genOpCall(cell.destroyFn!, hook, old, clonePath(old, loc), buf, loc);
		},
		"copy" => { genOpCall(cell.copyFn!, hook, xf, yf, buf, loc); },
		"sink" => { genOpCall(cell.sinkFn!, hook, xf, yf, buf, loc); },
		"wasMoved" => { genOpCall(cell.wasMovedFn!, hook, xf, yf, buf, loc); },
		_ => { throw new Error("internal: valueCellOp has no row for hook " + hook); },
	};
}

// A user onMove copies out of its source, so the source's elements stay in its array cell and the cell is released with the
// source's own destroy (the one that frees a move temp), as a hooked struct field is; releasing it here would leave that destroy
// indexing a nil array.
function sourceKeepsItsCell(hook: string, held: Type, lctx: LiftCtx): boolean {
	return lctx.raiserBackend && hook == "sink" && sinkRunsUserOnMove(lctx.instantiation, held);
}

function releaseArrayCell(hook: string, xf: Node, yf: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	if (!lctx.raiserBackend) return;
	if (hook == "destroy") genCall("msArrayDestroy", "destroy", clonePath(xf, loc), clonePath(xf, loc), buf, loc, lctx);
	else if (hook == "sink") genCall("msArrayDestroy", "destroy", clonePath(yf, loc), clonePath(yf, loc), buf, loc, lctx);
}

// A union of classes whose own onDestroy runs for each value it holds: its destroy goes through the union's lifted body, which calls the hook and then releases.
function hookedBareUnion(t: Type, lctx: LiftCtx): boolean {
	return t.kind == TypeKind.Union && raiserBareUnion(t) && hasUserDefinedHook(t, "destroy", lctx);
}

function fillBody(hook: string, x: Node, y: Node, fieldName: string, fieldType: Type, lctx: LiftCtx, buf: NodeBuf, visited: NameSet, loc: SourceLocation, tuplePosition: number = -1): void {
	if (fieldType == null) return;
	// Skip void-typed fields (e.g. `Result<void, E>` variant has `void value`)
	// — typedef emit drops them too, so generating copy/destroy for a missing
	// field would produce invalid C (`(*dest).v0.value` on a void slot).
	if (fieldType.kind == TypeKind.Void) return;
	if (fieldType.kind == TypeKind.Set && setRepr(fieldType) != null) fieldType = setRepr(fieldType)!;
	const arrayTuple = lctx.raiserBackend && tuplePosition >= 0;
	let xf = fieldName != ""
		? (arrayTuple ? positionalMember(clonePath(x, loc), tuplePosition, loc) : makeMember(clonePath(x, loc), fieldName, loc))
		: x;
	if (fieldName != "") { xf.nodeType = fieldType; }
	// reference parity: trace keeps y as raw callback, not y.field
	let yf = (fieldName != "" && !walksCells(hook))
		? (arrayTuple ? positionalMember(clonePath(y, loc), tuplePosition, loc) : makeMember(clonePath(y, loc), fieldName, loc))
		: walksCells(hook) ? clonePath(y, loc) : y;
	if (fieldName != "" && !walksCells(hook)) { yf.nodeType = fieldType; }
	const empties = emptiesSlot(hook, x, fieldName);

	// Tuple case extracted from match (MetaScript match arm limitation with block-scoped vars)
	if (fieldType.kind == TypeKind.Tuple) {
		// Emit the named msTuple_<hash> hooks for moveOrCopy to reference at tuple
		// assignment sites (classify.ms); this container hook still walks elements inline.
		ensureTupleHooks(tupleTypeName(fieldType), fieldType, lctx, loc);
		for (let ti = 0; ti < fieldType.typeChildren.length; ti += 1) {
			const visited2: NameSet = createNameSet();
			fillBody(hook, xf, yf, "_" + ti.toString(), fieldType.typeChildren[ti], lctx, buf, visited2, loc, ti);
		}
		if (!sourceKeepsItsCell(hook, fieldType, lctx)) releaseArrayCell(hook, xf, yf, lctx, buf, loc);
		return;
	}

	// Primitives fall through to _ => defaultOp (isPrimitiveKind is canonical list)
	match (fieldType.kind) {
		TypeKind.String | TypeKind.StringLiteral => { stringOp(hook, xf, yf, fieldName, empties, buf, loc, lctx); },
		TypeKind.Array => {
			const elem = fieldType.typeReturn;
			if (elem != null) arrayOp(hook, elem, xf, yf, lctx, buf, loc);
		},
		TypeKind.SizedArray => {
			const elem = fieldType.typeReturn;
			if (elem != null && sizedArrayNeedsHooks(fieldType, lctx, loc)) {
				ensureSizedArrayHooks(fieldType, lctx, loc);
				if (walksValue(hook, elem, lctx)) {
					genElementLoop(hook, elem, makeNumber(fieldType.typeValue as number, loc), xf, yf, lctx, buf, loc);
				}
			} else if (lctx.raiserBackend && hook == "copy") {
				genCall("msArrayCopy", hook, xf, yf, buf, loc, lctx);
			} else {
				defaultOp(hook, xf, yf, buf, loc, lctx);
			}
			if (!sourceKeepsItsCell(hook, fieldType, lctx)) releaseArrayCell(hook, xf, yf, lctx, buf, loc);
		},
		TypeKind.Struct => {
			// Anon structs from `{...}` type annotations have empty typeName (created
			// via createStruct("", ...) in resolvePass). Codegen emits them as
			// `msAnon_<hash>`; mirror that here so the hook name matches.
			const resolvedName = (fieldType.typeName != "" && !isAnonTypeName(fieldType.typeName))
				? fieldType.typeName
				: (fieldType.typeNames.length > 0 ? anonTypeName(fieldType) : "");
			if (resolvedName != "") {
				// A value field is traced inline whenever its own trace reaches a cell (defaultOp is a no-op for trace)
				if (walksValue(hook, fieldType, lctx)) {
					ensureHooks(resolvedName, fieldType, null as unknown as Type, fieldType, false, lctx, loc);
					if (fieldTypeHasHooks(fieldType, resolvedName, hook, lctx)) {
						namedObjOp(hook, fieldType, xf, yf, lctx, buf, loc);
					} else {
						defaultOp(hook, xf, yf, buf, loc, lctx);
					}
				}
			} else {
				defaultOp(hook, xf, yf, buf, loc, lctx);
			}
		},
		TypeKind.Ref => {
			// Actor handles are DRC-exempt (classify.ms: SymbolKind.Actor -> noRcInfo).
			// Emitting decref/incref on a sibling actor field underflows its rc (spawn
			// never increfs it) -> double-free of the shared actor's state.
			if ((fieldType.sym != null && fieldType.sym.symbolKind == SymbolKind.Actor) || isForeignPointer(fieldType)) {
				defaultOp(hook, xf, yf, buf, loc, lctx);
			} else if (isUnownedRef(fieldType)) {
				unownedOp(hook, xf, yf, isReadonlyView(fieldType), lctx, buf, loc);
			} else {
				const cyclic = isCyclicType(fieldType, lctx, visited);
				refOp(hook, xf, yf, empties, fieldType, cyclic, isAtomicRef(fieldType), lctx, buf, loc);
			}
		},
		TypeKind.BigInt => { bigIntOp(hook, xf, yf, fieldName, empties, fieldType, lctx, buf, loc); },
		TypeKind.Ptr => {
			defaultOp(hook, xf, yf, buf, loc, lctx);
		},
		TypeKind.Unknown => {
			refOp(hook, xf, yf, empties, fieldType, true, false, lctx, buf, loc);
		},
		TypeKind.Function => {
			if (fieldType.callConv != CallingConvention.CcClosure) {
				defaultOp(hook, xf, yf, buf, loc, lctx);
			} else {
				const flavor = isSendableFunction(fieldType) ? "Ro" : "";
				if (hook == "copy") genCopyRef("msClosureCopy" + flavor, xf, yf, fieldName, buf, loc, lctx);
				else if (hook == "sink") genCall("msClosureSink" + flavor, hook, xf, yf, buf, loc, lctx);
				else if (empties) takeOutThenDestroy("msClosureDestroy" + flavor, "msClosureWasMoved", xf, lctx, buf, loc);
				else runtimeOp("msClosure", "msClosureDestroy" + flavor, "Copy" + flavor, "WasMoved", "Trace", true, hook, xf, yf, buf, loc, lctx);
			}
		},
		TypeKind.GenericInstance => {
			if (isAwaitable(fieldType)) {
				refOp(hook, xf, yf, empties, fieldType, isCyclicType(fieldType, lctx, visited), false, lctx, buf, loc);
				return;
			}
			if (distinctBody(fieldType) != null) {
				distinctOp(hook, fieldType, x, y, fieldName, xf, yf, lctx, buf, visited, loc, tuplePosition);
				return;
			}
			const transparentInner = peelTransparentInstance(fieldType);
			if (transparentInner != fieldType) {
				fillBody(hook, x, y, fieldName, transparentInner, lctx, buf, visited, loc, tuplePosition);
				return;
			}
			const unwrapped = unwrapGenericInstance(fieldType);
			if (unwrapped.mangledName != "") {
				if (walksValue(hook, unwrapped.body, lctx)) {
					ensureHooks(unwrapped.mangledName, unwrapped.body, null as unknown as Type, fieldType, false, lctx, loc);
					if (fieldTypeHasHooks(unwrapped.body, unwrapped.mangledName, hook, lctx)) {
						namedObjOp(hook, fieldType, xf, yf, lctx, buf, loc);
					} else {
						defaultOp(hook, xf, yf, buf, loc, lctx);
					}
				}
			} else {
				defaultOp(hook, xf, yf, buf, loc, lctx);
			}
		},
		TypeKind.Union => {
			const held = unwrapRefNullUnion(fieldType);
			if (held != null && hookedDistinctLayer(held, hook, lctx) != null) {
				if (walksValue(hook, held, lctx)) nullableDistinctOp(hook, held, xf, yf, empties, lctx, buf, loc);
				return;
			}
			const refInner = held != null ? distinctRepr(held) : null;
			if (refInner != null) {
				if (refInner.kind == TypeKind.BigInt) {
					bigIntOp(hook, xf, yf, fieldName, empties, refInner, lctx, buf, loc);
				} else if (refInner.kind == TypeKind.Ptr || refInner.kind == TypeKind.Cursor || refInner.kind == TypeKind.CString || isForeignPointer(refInner) || isPlainFunctionPointer(refInner)
					|| (refInner.sym != null && refInner.sym.symbolKind == SymbolKind.Actor)) {
					defaultOp(hook, xf, yf, buf, loc, lctx);
				} else if (isUnownedRef(refInner)) {
					unownedOp(hook, xf, yf, isReadonlyView(refInner), lctx, buf, loc);
				} else {
					const cyclic = isCyclicType(fieldType, lctx, visited);
					refOp(hook, xf, yf, empties, refInner, cyclic, isAtomicRef(refInner), lctx, buf, loc);
				}
				return;
			}
			if (lctx.raiserBackend && raiserBareUnion(fieldType) && !hookedBareUnion(fieldType, lctx)) {
				refOp(hook, xf, yf, empties, fieldType, isCyclicType(fieldType, lctx, visited), false, lctx, buf, loc);
				return;
			}
			if (lctx.raiserBackend && raiserStructSlotUnion(fieldType) && hook != "copy") {
				refOp(hook, xf, yf, empties, fieldType, isCyclicType(fieldType, lctx, visited), false, lctx, buf, loc);
				return;
			}
			if (lctx.raiserBackend && storesUnionTag(fieldType) && !walksCells(hook)) {
				valueCellOp(hook, xf, yf, empties, lctx, buf, loc);
				return;
			}
			// Pure strlit union is msString-backed (see isTaggedUnion below) —
			// same ops as a String field, never named tagged-union hooks.
			if (isStringLike(fieldType)) {
				stringOp(hook, xf, yf, fieldName, empties, buf, loc, lctx);
			} else if (fieldType.typeName != "") {
				if (walksValue(hook, fieldType, lctx)) {
					ensureHooks(fieldType.typeName, fieldType, null as unknown as Type, fieldType, false, lctx, loc);
					if (fieldTypeHasHooks(fieldType, fieldType.typeName, hook, lctx)) {
						namedObjOp(hook, fieldType, xf, yf, lctx, buf, loc);
					} else {
						defaultOp(hook, xf, yf, buf, loc, lctx);
					}
				}
			} else if (isPrimitiveOnlyUnion(fieldType)) {
				primitiveUnionOp(hook, fieldType, xf, yf, buf, loc, lctx);
				if (empties) primitiveUnionOp("wasMoved", fieldType, clonePath(xf, loc), clonePath(xf, loc), buf, loc, lctx);
			} else if (walksValue(hook, fieldType, lctx)) {
				const anonName = ensureAnonUnionHooks(fieldType, lctx, loc);
				if (anonName != "") namedObjOp(hook, fieldType, xf, yf, lctx, buf, loc);
			}
		},
		TypeKind.Distinct | TypeKind.Alias => {
			if (fieldType.kind == TypeKind.Distinct) {
				distinctOp(hook, fieldType, x, y, fieldName, xf, yf, lctx, buf, visited, loc, tuplePosition);
			} else if (fieldType.typeReturn != null) {
				fillBody(hook, x, y, fieldName, fieldType.typeReturn, lctx, buf, visited, loc, tuplePosition);
			}
		},
		_ => { defaultOp(hook, xf, yf, buf, loc, lctx); },
	};
}

// --- Anonymous primitive-union hooks (float32 | string, tagged struct) ---
// Payload lives as raw C members in `union { float v0; msString v1; }` + `_tag`.
// POD members blit with the struct assign; the (single) msString member gets
// rc ops gated on `_tag`. Union slots hold GARBAGE bits for inactive members —
// every string op must be tag-guarded or it reads a float as a pointer.

function primitiveUnionStringIdx(t: Type): number {
	let i = 0;
	while (i < t.typeChildren.length) {
		const m = t.typeChildren[i];
		if (m != null && (m.kind == TypeKind.String || m.kind == TypeKind.StringLiteral)) return i;
		i += 1;
	}
	return -1;
}

function isPrimitiveOnlyUnion(t: Type): boolean {
	if (t.typeChildren == null || t.typeChildren.length == 0) return false;
	let strs = 0;
	let i = 0;
	while (i < t.typeChildren.length) {
		const m = t.typeChildren[i];
		if (!isPrimitiveUnionMember(m)) return false;
		if (m != null && (m.kind == TypeKind.String || m.kind == TypeKind.StringLiteral)) strs += 1;
		i += 1;
	}
	return strs <= 1;
}

function unionTagIs(n: Node, idx: number, loc: SourceLocation): Node {
	return makeBinary(makeMember(clonePath(n, loc), "_tag", loc), "===", makeNumber(idx, loc), loc);
}

function tagGuardedStringCall(fnName: string, hook: string, xf: Node, px: Node, py: Node, sIdx: number, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	const b = newBuf();
	genCall(fnName, hook, px, py, b, loc, lctx);
	buf.items.push(makeIf(unionTagIs(xf, sIdx, loc), makeBlock(b.items, loc), null, loc));
}

function primitiveUnionOp(hook: string, u: Type, xf: Node, yf: Node, buf: NodeBuf, loc: SourceLocation, lctx: LiftCtx): void {
	const sIdx = primitiveUnionStringIdx(u);
	if (sIdx < 0) {
		defaultOp(hook, xf, yf, buf, loc, lctx);
		return;
	}
	const vName = `v${sIdx}`;
	const px = makeMember(clonePath(xf, loc), vName, loc);
	const py = makeMember(clonePath(yf, loc), vName, loc);
	if (hook == "destroy") {
		tagGuardedStringCall("msStringDecref", "destroy", xf, px, py, sIdx, buf, loc, lctx);
		return;
	}
	if (hook == "wasMoved") {
		tagGuardedStringCall("msStringWasMoved", "wasMoved", xf, px, py, sIdx, buf, loc, lctx);
		return;
	}
	if (hook == "sink") {
		tagGuardedStringCall("msStringDecref", "destroy", xf, px, py, sIdx, buf, loc, lctx);
		defaultOp(hook, clonePath(xf, loc), clonePath(yf, loc), buf, loc, lctx);
		return;
	}
	if (hook == "copy") {
		// dest string, src string  → msStringCopy (releases old, dups new)
		const ssBuf = newBuf();
		genCopyRef("msStringCopy", px, py, vName, ssBuf, loc, lctx);
		// dest string, src pod     → release old string, blit
		const spBuf = newBuf();
		genCall("msStringDecref", "destroy", clonePath(px, loc), py, spBuf, loc, lctx);
		defaultOp("copy", clonePath(xf, loc), clonePath(yf, loc), spBuf, loc, lctx);
		const xStr = makeIf(unionTagIs(yf, sIdx, loc), makeBlock(ssBuf.items, loc), makeBlock(spBuf.items, loc), loc);
		// dest pod → blit, then bump the shared string when src was active
		const incBuf = newBuf();
		genOpCall(attachedOpProc(lctx.checkerCtx, "msStringIncref", AttachedOp.AttachedDup), "destroy", clonePath(px, loc), py, incBuf, loc);
		const podBuf = newBuf();
		defaultOp("copy", clonePath(xf, loc), clonePath(yf, loc), podBuf, loc, lctx);
		podBuf.items.push(makeIf(unionTagIs(xf, sIdx, loc), makeBlock(incBuf.items, loc), null, loc));
		buf.items.push(makeIf(unionTagIs(xf, sIdx, loc), makeBlock([xStr], loc), makeBlock(podBuf.items, loc), loc));
		return;
	}
	// trace: primitive unions hold no traced refs.
}

// A tagged (match-type) DU emits `struct { _tag; union{...} }` — its variants peel to
// structs. A primitive/string union (`"a" | "b"`) has no struct variants and is backed by
// msString at runtime, so it must NOT get tagged-union hooks (they'd touch `_tag`).
function isTaggedUnion(t: Type): boolean {
	if (t.kind != TypeKind.Union) return false;
	for (let vi = 0; vi < t.typeChildren.length; vi += 1) {
		const v = inlineVariantStruct(t.typeChildren[vi]);
		if (v != null && v.kind == TypeKind.Struct) return true;
	}
	return false;
}

// ===== Needs Hooks Check =====
// Probe: run fillBody("destroy") on throwaway buf. If it emits anything, type needs hooks.

function typeNeedsHooks(objType: Type, lctx: LiftCtx, loc: SourceLocation): boolean {
	if (objType.kind != TypeKind.Struct && objType.kind != TypeKind.Union) return false;
	const probe = newBuf();
	const selfSym = liftSym(lctx, SymbolKind.Variable, "self", null);
	if (objType.kind == TypeKind.Union) {
		if (lctx.raiserBackend && raiserStructSlotUnion(objType)) return true;
		if (!isTagCarriedUnion(objType)) return false;
		if (isPrimitiveOnlyUnion(objType) && primitiveUnionStringIdx(objType) >= 0) return true;
		for (let vi = 0; vi < objType.typeChildren.length; vi += 1) {
			const variant = inlineVariantStruct(objType.typeChildren[vi]);
			if (isScalarVariant(objType.typeChildren[vi], variant) || heldWhole(variant, lctx)) {
				const visited: NameSet = createNameSet();
				fillBody("destroy", makeTypedIdentResolved(selfSym, null, loc), makeTypedIdentResolved(selfSym, null, loc), "v" + vi.toString(), objType.typeChildren[vi], lctx, probe, visited, loc);
				if (probe.items.length > 0) return true;
			} else if (variant != null && variant.typeNames != null) {
				for (let fi = 0; fi < variant.typeNames.length; fi += 1) {
					const visited: NameSet = createNameSet();
					fillBody("destroy", makeTypedIdentResolved(selfSym, null, loc), makeTypedIdentResolved(selfSym, null, loc), variant.typeNames[fi], variant.typeChildren[fi], lctx, probe, visited, loc);
					if (probe.items.length > 0) return true;
				}
			}
		}
		return false;
	}
	for (let i = 0; i < objType.typeNames.length; i += 1) {
		const visited: NameSet = createNameSet();
		fillBody("destroy", makeTypedIdentResolved(selfSym, null, loc), makeTypedIdentResolved(selfSym, null, loc), objType.typeNames[i], objType.typeChildren[i], lctx, probe, visited, loc);
		if (probe.items.length > 0) return true;
	}
	return false;
}

// A user onMoved runs on a value whose counted fields are already empty (NIM-REF AN-46); plain
// fields keep what the hook writes. A field is counted when its destroy emits something. After a
// user onMove the source still owns every counted field, because the hook can only copy from it,
// so those are released before they are emptied.
function resetCountedFields(objType: Type, s1: Symbol, release: boolean, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const selfSym = liftSym(lctx, SymbolKind.Variable, "self", null);
	for (let i = 0; i < objType.typeNames.length; i += 1) {
		if (!fieldStored(objType, i)) continue;
		const probe = newBuf();
		fillBody("destroy", makeTypedIdentResolved(selfSym, null, loc), makeTypedIdentResolved(selfSym, null, loc), objType.typeNames[i], objType.typeChildren[i], lctx, probe, createNameSet(), loc);
		if (probe.items.length == 0) continue;
		const x = hookParamDeref(s1, loc);
		if (release) fillBody("destroy", x, x, objType.typeNames[i], objType.typeChildren[i], lctx, buf, createNameSet(), loc);
		fillBody("wasMoved", clonePath(x, loc), clonePath(x, loc), objType.typeNames[i], objType.typeChildren[i], lctx, buf, createNameSet(), loc);
	}
}

// ===== Inheritance Helper (Standard reference pattern) =====

function classSymOf(t: Type | null): Symbol | null {
	if (t == null || t.sym == null || t.sym.symbolKind != SymbolKind.Class) return null;
	return t.sym;
}

function liftInstanceBaseOps(orig: Type, lctx: LiftCtx, loc: SourceLocation): void {
	const base = classParentOf(orig);
	if (base != null && unwrapRef(base).kind == TypeKind.GenericInstance) liftTypeOps(base, lctx, loc);
}

function baseClassOf(t: Type): Type | null {
	const parent = t.kind == TypeKind.GenericInstance ? classParentOf(t) : classSymOf(t) != null ? t.typeExtra : null;
	if (parent == null) return null;
	const base = unwrapRef(parent);
	if (base.kind == TypeKind.GenericInstance) return base;
	return base.kind == TypeKind.Struct && base.typeName != "" && (t.kind != TypeKind.GenericInstance || classSymOf(base) != null) ? base : null;
}

// The class a hook walk continues into. A generic instance's body is rebuilt from its fields and
// keeps no parent, so its parent is read from the instance type; a parent that is itself a generic
// instance is walked as that instance.
function hookBaseOf(objType: Type, orig: Type): Type | null {
	const inst = unwrapRef(orig);
	return baseClassOf(inst.kind == TypeKind.GenericInstance ? inst : objType);
}

function baseBodyOf(base: Type): Type {
	if (base.kind != TypeKind.GenericInstance) return base;
	const unwrapped = unwrapGenericInstance(base);
	if (unwrapped.mangledName == "") throw new Error(`internal: generic base '${base.typeName}' reached hook generation without an instantiated body`);
	return unwrapped.body;
}

// The flag sits on the declared class; a generic instance's body is rebuilt without it, so it is read
// from the instance's own body.
function flattensInheritedFields(objType: Type, orig: Type): boolean {
	if (objType.typeFlags.has(TypeFlag.HasInheritedFields)) return true;
	const inst = unwrapRef(orig);
	return inst.kind == TypeKind.GenericInstance && inst.typeReturn != null && inst.typeReturn.typeFlags.has(TypeFlag.HasInheritedFields);
}

function baseRefOf(base: Type): Type {
	return base.kind == TypeKind.GenericInstance ? createRef(base) : baseSymOf(base).symbolType;
}

function baseSymOf(base: Type): Symbol {
	const sym = base.sym;
	if (sym == null || (sym.symbolKind != SymbolKind.Class && sym.symbolKind != SymbolKind.Interface)) {
		throw new Error(`internal: base '${base.typeName}' reached hook generation without a class or interface symbol`);
	}
	return sym;
}

function ensureClassHooks(body: Type, lctx: LiftCtx, loc: SourceLocation): void {
	if (body.kind == TypeKind.GenericInstance) {
		liftTypeOps(body, lctx, loc);
		return;
	}
	ensureHooks(body.typeName, body, baseSymOf(body).symbolType, body, true, lctx, loc);
}

// ===== User-Defined Hook Dispatch (Reference considerUserDefinedOp) =====

function getUserDefinedHookSym(type: Type, op: AttachedOp, lctx: LiftCtx): Symbol | null {
	if (lctx.checkerCtx == null) return lookupInstanceHook(lctx.instantiation, type, op);
	return userHookOf(lctx.instantiation, type, op);
}

export function userHookOf(st: InstantiationState, type: Type, op: AttachedOp): Symbol | null {
	const instHook = lookupInstanceHook(st, type, op);
	if (instHook != null) return instHook;
	const declared = unwrapRef(type);
	const declSym = declared.sym;
	if (declSym == null || declared.kind == TypeKind.GenericInstance || declSym.instantiatedFrom != null) return null;
	return getAttachedOp(unwrapRef(declSym.symbolType), op);
}

function hasUserDefinedHook(type: Type, hook: string, lctx: LiftCtx): boolean {
	return getUserDefinedHookSym(type, attachedOpOf(hook), lctx) != null;
}

// Declaring any lifecycle hook makes the type need lifecycle management, as in
// the reference. A handle-only type (e.g. a
// uint32 GPU buffer) has no RC fields, so typeNeedsHooks alone would skip it —
// the user hook would then never be wired into <T>Destroy.
function hasAnyUserHook(t: Type, lctx: LiftCtx): boolean {
	return hasUserDefinedHook(t, "destroy", lctx)
		|| hasUserDefinedHook(t, "copy", lctx)
		|| hasUserDefinedHook(t, "sink", lctx)
		|| hasUserDefinedHook(t, "wasMoved", lctx)
		|| hasUserDefinedHook(t, "dup", lctx)
		|| hasUserDefinedHook(t, "trace", lctx);
}

export function sinkRunsUserOnMove(st: InstantiationState, t: Type | null): boolean {
	if (t == null) return false;
	if (t.kind == TypeKind.Alias) return sinkRunsUserOnMove(st, t.typeReturn);
	if (userHookOf(st, t, AttachedOp.AttachedSink) != null) return true;
	if (userHookOf(st, t, AttachedOp.AttachedDestructor) != null) return false;
	if (t.kind == TypeKind.SizedArray || distinctBody(t) != null) return sinkRunsUserOnMove(st, distinctBody(t) != null ? distinctBody(t) : t.typeReturn);
	const body = t.kind == TypeKind.GenericInstance ? unwrapGenericInstance(t).body : t;
	if (body == null || (body.kind != TypeKind.Struct && body.kind != TypeKind.Tuple && body.kind != TypeKind.Union)) return false;
	return body.typeChildren.some((held: Type): boolean => sinkRunsUserOnMove(st, held));
}

// The outermost layer of `t` (through aliases, distincts and generic distinct instances) that
// runs its own `hook`, or null when every layer is its body for that hook.
function hookedDistinctLayer(t: Type, hook: string, lctx: LiftCtx): Type | null {
	for (let layer: Type | null = t; layer != null; layer = distinctLayerBody(layer)) {
		if (distinctBody(layer) != null && distinctTakesOp(layer, hook, lctx)) return layer;
	}
	return null;
}

function importedStruct(t: Type): boolean {
	return t.kind == TypeKind.Struct && t.sym != null && t.sym.symFlags.has(SymbolFlag.ImportC);
}

// A pointer-held distinct is null only in a slot that holds no value (zeroed, moved from), so its
// hooks skip null where the reference passes nil to them.
function heldAsPointer(t: Type): boolean {
	if (distinctBody(t) == null) return false;
	const repr = distinctRepr(t);
	return repr.kind == TypeKind.Ref || repr.kind == TypeKind.Ptr;
}

function distinctRepr(t: Type): Type {
	let layer = t;
	while (distinctLayerBody(layer) != null) layer = distinctLayerBody(layer) as Type;
	return layer;
}

function distinctTakesOp(t: Type, hook: string, lctx: LiftCtx): boolean {
	return walksCells(hook) ? hasUserDefinedHook(t, "trace", lctx) : hasAnyUserHook(t, lctx);
}

function baseHookOwner(first: Type | null, hook: string, lctx: LiftCtx): Type | null {
	let a = first;
	while (a != null) {
		const own = hasUserDefinedHook(a, hook, lctx);
		const takes = hook == "destroy" || hook == "wasMoved"
			? own
			: own || hasUserDefinedHook(a, "destroy", lctx);
		if (takes) {
			if (!walksCells(hook)) return a;
			if (hook == "reach") return typeCarriesRef(a) ? a : null;
			return isCyclicType(a, lctx, createNameSet()) ? a : null;
		}
		a = baseClassOf(a);
	}
	return null;
}

function callBaseHook(owner: Type, hook: string, s1: Symbol, s2: Symbol, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	ensureClassHooks(owner, lctx, loc);
	const ownerRef = baseRefOf(owner);
	const a1 = makeHiddenSubConv(makeIdentResolved(s1, loc), ownerRef, loc);
	const args: Node[] = [a1];
	if (walksCells(hook)) {
		args.push(makeIdentResolved(s2, loc));
	} else if (hook == "copy" || hook == "sink") {
		args.push(makeHiddenSubConv(makeIdentResolved(s2, loc), ownerRef, loc));
	}
	const op = requireWalkOp(owner, hook, lctx);
	buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(op, null, loc), args, loc), loc));
}

// ===== Union variant arm generation (if/else chain on _tag) =====

// Emit `dest._tag = src._tag` (variant discriminator copy). Used by sink and
// every non-unary hook that needs to mirror the source's active-variant tag.
// Value use of a Var<T> hook param — the deref the caller suppressed by
// keeping the ident raw (NIM-REF CK-78).
function hookParamDeref(sym: Symbol, loc: SourceLocation): Node {
	return makeHiddenDeref(makeIdentResolved(sym, loc), loc);
}

function userHookArg(hookSym: Symbol, index: number, param: Symbol, classType: Type | null, loc: SourceLocation): Node {
	if (classType != null) return makeIdentResolved(param, loc);
	const fnType = hookSym.symbolType;
	const want = fnType != null && fnType.typeChildren != null && index < fnType.typeChildren.length
		? fnType.typeChildren[index] : null;
	if (want != null && want.kind == TypeKind.Var) return makeIdentResolved(param, loc);
	return hookParamDeref(param, loc);
}

function emitTagCopy(buf: NodeBuf, dest: Symbol, src: Symbol, loc: SourceLocation): void {
	const lhs = makeMember(hookParamDeref(dest, loc), "_tag", loc);
	const rhs = makeMember(hookParamDeref(src, loc), "_tag", loc);
	buf.items.push(makeExprStmt(makeAssign(lhs, rhs, loc), loc));
}

function generateUnionArms(hook: string, typeName: string, objType: Type, s1: Symbol, s2: Symbol, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	if (lctx.raiserBackend && raiserFlatCellUnion(objType)) return;
	const isUnary = hook == "destroy" || hook == "wasMoved" || walksCells(hook);

	if (hook == "sink") {
		storeThenDestroyWhole(objType, s1, s2, lctx, buf, loc);
		return;
	}

	// =copy for case objects (NIM-REF AN-19) —
	// blob = dest (snapshot old branch), wasMoved(dest) (whole-object zero: field copies
	// release old dest bits, which are foreign-variant garbage on unswitched memory),
	// copy tag + fields, destroy blob LAST (destroy-first frees src reachable through
	// dest's old branch).
	if (hook == "copy") {
		const ctr = lctx.tempCounter;
		lctx.tempCounter = ctr + 1;
		const blobName = "$blob_" + ctr.toString();
		const blobInit = hookParamDeref(s1, loc);
		blobInit.nodeType = objType;
		const blobSym = liftTempSym(lctx, blobName, objType);
		const blobDecl = makeVarDecl(blobName, blobInit, DeclKind.Let, loc);
		blobDecl.resolvedSym = blobSym;
		buf.items.push(blobDecl);
		const zeroDest = hookParamDeref(s1, loc);
		zeroDest.nodeType = objType;
		buf.items.push(makeExprStmt(makeAssign(zeroDest, makeNull(loc), loc), loc));
		emitTagCopy(buf, s1, s2, loc);
		const copyChain = buildVariantDispatch("copy", typeName, objType, s1, s2, false, lctx, loc);
		if (copyChain != null) buf.items.push(copyChain);
		buf.items.push(makeExprStmt(makeCall(makeTypedIdentResolved(requireOpByKey(objType, AttachedOp.AttachedDestructor), null, loc),
			[makeHiddenAddr(makeTypedIdentResolved(blobSym, null, loc), loc)], loc), loc));
		return;
	}

	// Build if/else chain dispatching on _tag via per-variant helpers
	const chain = buildVariantDispatch(hook, typeName, objType, s1, s2, isUnary, lctx, loc);
	if (chain != null) buf.items.push(chain);

	// For wasMoved: set _tag = -1 after dispatch
	if (hook == "wasMoved") {
		buf.items.push(makeExprStmt(makeAssign(makeMember(hookParamDeref(s1, loc), raiserCellUnion(objType, lctx) ? "$tag" : "_tag", loc), makeNumber(-1, loc), loc), loc));
	}
}

// Build if/else chain that dispatches to per-variant helper functions.
// Each variant's arm logic is extracted into its own function to keep stack frames small.
// (Without this, the monolithic function hoists ALL variants' locals → stack overflow at -O0)
function buildVariantDispatch(hook: string, typeName: string, objType: Type, s1: Symbol, s2: Symbol, isUnary: boolean, lctx: LiftCtx, loc: SourceLocation): Node {
	let chain = null as unknown as Node;
	let vi = objType.typeChildren.length - 1;
	while (vi >= 0) {
		const variant = inlineVariantStruct(objType.typeChildren[vi]);
		const scalar = isScalarVariant(objType.typeChildren[vi], variant);
		if ((variant != null && variant.typeNames != null) || scalar) {
			// Generate per-variant arm body
			const armBuf = newBuf();
			const vName = "v" + vi.toString();
			const h1 = liftSym(lctx, SymbolKind.Variable, s1.name, s1.symbolType);
			const h2 = walksCells(hook)
				? liftSym(lctx, SymbolKind.Variable, s2.name, createPtr(voidType()))
				: (s2.name == s1.name ? h1 : liftSym(lctx, SymbolKind.Variable, s2.name, s2.symbolType));
			if (scalar || heldWhole(variant, lctx)) {
				buildMemberArmBody(hook, h1, h2, vName, objType.typeChildren[vi], lctx, armBuf, loc);
			} else {
				buildVariantArmBody(hook, objType, h1, h2, vi, vName, variant as Type, isUnary, lctx, armBuf, loc);
			}

			if (armBuf.items.length > 0) {
				// Generate helper function: TypeName_vN_Suffix(self) or TypeName_vN_Suffix(dest, src)
				// Dedup: sink hook internally dispatches destroy — reuse already-generated destroy helpers
				const suffix = hookSuffix(hook);
				const helperName = `${typeName}_${vName}${suffix}`;
				if (!lctx.helperOps.has(helperName)) {
					const isTrace = walksCells(hook);
					let helperFn: Node | null = null;
					if (isTrace) {
						// Trace: (self, callback) — self is union type, callback is void*
						helperFn = makeFnDecl(helperName, [h1, h2], [typeName, "void*"], makeBlock(armBuf.items, loc), "", "void", loc);
					} else if (isUnary) {
						helperFn = makeFnDecl(helperName, [h1], [typeName], makeBlock(armBuf.items, loc), "", "void", loc);
					} else {
						helperFn = makeFnDecl(helperName, [h1, h2], [typeName, typeName], makeBlock(armBuf.items, loc), "", "void", loc);
					}
					setHookParamType(helperFn, 0, h1.symbolType);
					if (!isUnary || isTrace) setHookParamType(helperFn, 1, h2.symbolType);
					liftHelperOp(helperFn, helperName, hook, lctx);
					pushHook(lctx, helperFn);
				}

			// Dispatch: call the helper from the main if/else chain
			const tagAccess = makeMember(hookParamDeref(s1, loc), raiserCellUnion(objType, lctx) ? "$tag" : "_tag", loc);
			const cond = makeBinary(tagAccess, "===", makeNumber(vi, loc), loc);
			const a1 = makeIdentResolved(s1, loc);
			const a2 = makeIdentResolved(s2, loc);
			const callArgs: Node[] = (isUnary && !walksCells(hook))
				? [a1]
				: [a1, a2];
				const helperSym = lctx.helperOps.get(helperName);
				if (helperSym == null) throw new Error(`internal: union variant helper '${helperName}' has no symbol`);
				const callStmt = makeExprStmt(makeCall(makeTypedIdentResolved(helperSym, null, loc), callArgs, loc), loc);
				chain = makeIf(cond, makeBlock([callStmt], loc), chain, loc);
			}
		}
		vi -= 1;
	}
	return chain;
}

function armDiscriminantLiteral(member: Type, disc: string, loc: SourceLocation): Node {
	const variant = peelToStruct(member);
	const at = variant != null ? variant.typeNames.indexOf(disc) : -1;
	const field = at >= 0 ? variant!.typeChildren[at] : null;
	if (field == null) throw new Error(`internal: arm '${member.typeName}' of a struct and ref union has no discriminant field '${disc}'`);
	if (field.kind == TypeKind.StringLiteral) return makeString(field.typeName, loc);
	if (field.kind == TypeKind.BooleanLiteral) return makeBool(field.typeName == "true", loc);
	if (field.kind == TypeKind.NumberLiteral) {
		const n = makeNumber(parseNumberLiteral(field.typeName), loc);
		n.nodeType = field.typeReturn;
		return n;
	}
	if (field.kind == TypeKind.EnumLiteral && field.typeReturn != null) {
		const members = field.typeReturn;
		return makeNumber(enumMemberValue(members, members.typeNames.indexOf(field.typeNames[0]) as int32), loc);
	}
	throw new Error(`internal: the discriminant '${disc}' of a struct and ref union is a ${field.kind.toString()}, which a copy cannot dispatch on`);
}

// A struct arm is a value, so a copy of the union releases the old arm and copies the active struct arm into a fresh cell; a ref arm is shared.
function structRefUnionCopy(objType: Type, x1: Node, x2: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const disc = literalTagDiscriminant(objType);
	const inner = newBuf();
	takeOutThenDestroy("msDecref", "msPtrWasMoved", x1, lctx, inner, loc);
	let chain: Node = makeBlock(copyRefArm(x1, x2, lctx, loc), loc);
	let structArms = 0;
	for (const member of objType.typeChildren) {
		if (member.kind != TypeKind.Struct) continue;
		const arm = newBuf();
		const counter = lctx.tempCounter;
		lctx.tempCounter = counter + 1;
		const fresh = "$arm_" + counter.toString();
		const freshSym = liftTempSym(lctx, fresh, member);
		const zero = makeObjectLiteral([], [], loc);
		zero.nodeType = member;
		const freshDecl = makeVarDecl(fresh, zero, DeclKind.Let, loc);
		freshDecl.resolvedSym = freshSym;
		arm.items.push(freshDecl);
		const sourceName = "$armsrc_" + counter.toString();
		const sourceSym = liftTempSym(lctx, sourceName, member);
		const sourceDecl = makeVarDecl(sourceName, clonePath(x2, loc), DeclKind.Let, loc);
		sourceDecl.resolvedSym = sourceSym;
		arm.items.push(sourceDecl);
		const freshRef = makeTypedIdentResolved(freshSym, member, loc);
		const sourceRef = makeTypedIdentResolved(sourceSym, member, loc);
		if (copiesThroughOwnOp(member, lctx, loc)) namedObjOp("copy", member, freshRef, sourceRef, lctx, arm, loc);
		else valueCellOp("copy", freshRef, sourceRef, false, lctx, arm, loc);
		arm.items.push(makeExprStmt(makeAssign(clonePath(x1, loc), makeTypedIdentResolved(freshSym, objType, loc), loc), loc));
		if (disc == "") {
			structArms += 1;
			if (structArms > 1) throw new Error(`internal: the struct and ref union '${objType.typeName}' has several struct arms and no literal discriminant, so its copy cannot tell them apart`);
			chain = makeIf(nonStructArmTest(objType, x2, loc), chain, makeBlock(arm.items, loc), loc);
			continue;
		}
		const read = makeMember(clonePath(x2, loc), disc, loc);
		const cond = makeBinary(read, "===", armDiscriminantLiteral(member, disc, loc), loc);
		chain = makeIf(cond, makeBlock(arm.items, loc), chain, loc);
	}
	inner.items.push(chain);
	buf.items.push(makeIf(makeBinary(clonePath(x1, loc), "!==", clonePath(x2, loc), loc), makeBlock(inner.items, loc), null, loc));
}

function maybePresent(maybe: Node, loc: SourceLocation): Node {
	const present = makeMember(maybe, "present", loc);
	present.nodeType = booleanType();
	return present;
}

// A nullable struct, or a nullable union with a struct arm, whose struct has an onCopy or an onDestroy, or a nullable union of classes with its own onDestroy: a null value
// holds no value, so its hooks run only when the value is present.
function maybePayloadHasUserHook(st: InstantiationState, maybe: Type): boolean {
	if (!isMaybeType(maybe)) return false;
	const payload = unwrapMaybeType(maybe);
	const arms = payload.kind == TypeKind.Union ? payload.typeChildren : [payload];
	for (const arm of arms) {
		if (arm.kind != TypeKind.Struct) continue;
		for (const op of [AttachedOp.AttachedDestructor, AttachedOp.AttachedAsgn]) if (userHookOf(st, arm, op) != null) return true;
	}
	return payload.kind == TypeKind.Union && payload.typeChildren.every((arm: Type): boolean => arm.kind == TypeKind.Ref) && userHookOf(st, payload, AttachedOp.AttachedDestructor) != null;
}

function maybeNullSkippingCopy(maybe: Type, x1: Node, x2: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const payload = unwrapMaybeType(maybe);
	const held = newBuf();
	fillBody("copy", clonePath(x1, loc), clonePath(x2, loc), "value", payload, lctx, held, createNameSet(), loc);
	const dropped = newBuf();
	fillBody("destroy", clonePath(x1, loc), clonePath(x1, loc), "value", payload, lctx, dropped, createNameSet(), loc);
	const absent = makeIf(maybePresent(clonePath(x1, loc), loc), makeBlock(dropped.items, loc), null as unknown as Node, loc);
	const guard = makeIf(maybePresent(clonePath(x2, loc), loc), makeBlock(held.items, loc), makeBlock([absent], loc), loc);
	const flag = newBuf();
	fillBody("copy", clonePath(x1, loc), clonePath(x2, loc), "present", booleanType(), lctx, flag, createNameSet(), loc);
	buf.items.push(guard);
	for (const item of flag.items) buf.items.push(item);
}

function maybeNullSkippingSink(maybe: Type, x1: Node, x2: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const payload = unwrapMaybeType(maybe);
	const held = newBuf();
	fillBody("sink", clonePath(x1, loc), clonePath(x2, loc), "value", payload, lctx, held, createNameSet(), loc);
	const into = makeMember(clonePath(x1, loc), "value", loc);
	into.nodeType = payload;
	const from = makeMember(clonePath(x2, loc), "value", loc);
	from.nodeType = payload;
	const absent = newBuf();
	let bothHeld = maybePresent(clonePath(x1, loc), loc);
	if (sinkRunsUserOnMove(lctx.instantiation, payload)) {
		const dropped = newBuf();
		fillBody("destroy", clonePath(x1, loc), clonePath(x1, loc), "value", payload, lctx, dropped, createNameSet(), loc);
		if (dropped.items.length > 0) absent.items.push(makeIf(maybePresent(clonePath(x1, loc), loc), makeBlock(dropped.items, loc), null as unknown as Node, loc));
		bothHeld = makeBinary(bothHeld, "&&", maybePresent(clonePath(x2, loc), loc), loc);
	}
	absent.items.push(makeExprStmt(makeAssign(into, from, loc), loc));
	buf.items.push(makeIf(bothHeld, makeBlock(held.items, loc), makeBlock(absent.items, loc), loc));
	fillBody("sink", clonePath(x1, loc), clonePath(x2, loc), "present", booleanType(), lctx, buf, createNameSet(), loc);
}

export function maybePayloadRunsCopyHook(st: InstantiationState, maybe: Type): boolean {
	if (!isMaybeType(maybe)) return false;
	const payload = unwrapMaybeType(maybe);
	if (payload.kind == TypeKind.Struct) return userHookOf(st, payload, AttachedOp.AttachedAsgn) != null;
	if (payload.kind != TypeKind.Union || !(raiserStructSlotUnion(payload) || storesUnionTag(payload))) return false;
	for (const arm of payload.typeChildren) {
		if (arm.kind == TypeKind.Struct && userHookOf(st, arm, AttachedOp.AttachedAsgn) != null) return true;
	}
	return false;
}

function armCopyInto(member: Type, fresh: Node, source: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	if (copiesThroughOwnOp(member, lctx, loc)) namedObjOp("copy", member, fresh, source, lctx, buf, loc);
	else valueCellOp("copy", fresh, source, false, lctx, buf, loc);
}

function freshArmCell(member: Type, from: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): Node {
	const counter = lctx.tempCounter;
	lctx.tempCounter = counter + 1;
	const fresh = "$arm_" + counter.toString();
	const freshSym = liftTempSym(lctx, fresh, member);
	const zero = makeObjectLiteral([], [], loc);
	zero.nodeType = member;
	const freshDecl = makeVarDecl(fresh, zero, DeclKind.Let, loc);
	freshDecl.resolvedSym = freshSym;
	buf.items.push(freshDecl);
	const sourceName = "$armsrc_" + counter.toString();
	const sourceSym = liftTempSym(lctx, sourceName, member);
	const sourceDecl = makeVarDecl(sourceName, from, DeclKind.Let, loc);
	sourceDecl.resolvedSym = sourceSym;
	buf.items.push(sourceDecl);
	armCopyInto(member, makeTypedIdentResolved(freshSym, member, loc), makeTypedIdentResolved(sourceSym, member, loc), lctx, buf, loc);
	return makeTypedIdentResolved(freshSym, member, loc);
}

// The Raiser holds a nullable struct or union as a nil cell or the payload's own cell, so its copy is the payload's:
// absent releases the old value, present copies each arm through that arm's own copy.
function maybePayloadCopy(maybe: Type, x1: Node, x2: Node, lctx: LiftCtx, buf: NodeBuf, loc: SourceLocation): void {
	const payload = unwrapMaybeType(maybe);
	const typed = (n: Node): Node => {
		const c = clonePath(n, loc);
		c.nodeType = payload;
		return c;
	};
	const present = newBuf();
	if (payload.kind == TypeKind.Struct) {
		takeOutThenDestroy("msDecref", "msPtrWasMoved", clonePath(x1, loc), lctx, present, loc);
		const fresh = freshArmCell(payload, clonePath(x2, loc), lctx, present, loc);
		present.items.push(makeExprStmt(makeAssign(clonePath(x1, loc), fresh, loc), loc));
	} else if (storesUnionTag(payload)) {
		if (!raiserCellUnion(payload, lctx)) throw new Error("internal: the nullable union '" + typeDisplayName(payload) + "' holds a hooked arm that is not a struct, so its copy cannot dispatch on its tag");
		takeOutThenDestroy("msDecref", "msPtrWasMoved", clonePath(x1, loc), lctx, present, loc);
		const tag = makeMember(clonePath(x2, loc), TAG_FIELD, loc);
		tag.nodeType = int32Type();
		const cell = makeObjectLiteral([TAG_FIELD, VALUE_FIELD], [tag, makeNull(loc)], loc);
		cell.nodeType = payload;
		const cellName = "$cell_" + lctx.tempCounter.toString();
		lctx.tempCounter = lctx.tempCounter + 1;
		const cellSym = liftTempSym(lctx, cellName, payload);
		const cellDecl = makeVarDecl(cellName, cell, DeclKind.Let, loc);
		cellDecl.resolvedSym = cellSym;
		present.items.push(cellDecl);
		for (let vi = 0; vi < payload.typeChildren.length; vi += 1) {
			const arm = payload.typeChildren[vi];
			const armBuf = newBuf();
			const held = makeMember(clonePath(x2, loc), VALUE_FIELD, loc);
			held.nodeType = arm;
			const fresh = freshArmCell(arm, held, lctx, armBuf, loc);
			armBuf.items.push(makeExprStmt(makeAssign(makeMember(makeTypedIdentResolved(cellSym, payload, loc), VALUE_FIELD, loc), fresh, loc), loc));
			const test = makeBinary(makeMember(clonePath(x2, loc), TAG_FIELD, loc), "===", makeNumber(vi, loc), loc);
			present.items.push(makeIf(test, makeBlock(armBuf.items, loc), null, loc));
		}
		present.items.push(makeExprStmt(makeAssign(clonePath(x1, loc), makeTypedIdentResolved(cellSym, payload, loc), loc), loc));
	} else {
		ensureAnonUnionHooks(payload, lctx, loc);
		namedObjOp("copy", payload, typed(x1), typed(x2), lctx, present, loc);
	}
	const absent = newBuf();
	if (payload.kind == TypeKind.Union && !storesUnionTag(payload)) namedObjOp("destroy", payload, typed(x1), typed(x1), lctx, absent, loc);
	else takeOutThenDestroy("msDecref", "msPtrWasMoved", clonePath(x1, loc), lctx, absent, loc);
	absent.items.push(makeExprStmt(makeAssign(clonePath(x1, loc), makeNull(loc), loc), loc));
	const choose = makeIf(makeBinary(clonePath(x2, loc), "!==", makeNull(loc), loc), makeBlock(present.items, loc), makeBlock(absent.items, loc), loc);
	buf.items.push(makeIf(makeBinary(clonePath(x1, loc), "!==", clonePath(x2, loc), loc), makeBlock([choose], loc), null, loc));
}

function copiesThroughOwnOp(member: Type, lctx: LiftCtx, loc: SourceLocation): boolean {
	if (member.typeName == "" || isAnonTypeName(member.typeName)) return false;
	ensureHooks(member.typeName, member, null as unknown as Type, member, false, lctx, loc);
	return hasAsgnFlag(member) && fieldTypeHasHooks(member, member.typeName, "copy", lctx);
}

function nonStructArmTest(objType: Type, x2: Node, loc: SourceLocation): Node {
	let test: Node | null = null;
	for (const member of objType.typeChildren) {
		if (member.kind == TypeKind.Struct) continue;
		let one: Node;
		if (member.kind == TypeKind.Ref) {
			const cls = runtimeClassSym(member.typeReturn);
			if (cls == null || member.typeReturn == null || member.typeReturn.kind == TypeKind.GenericInstance) throw new Error(`internal: the ref arm '${typeDisplayName(member)}' of '${objType.typeName}' is not a plain class, so its copy cannot test it`);
			const ref = makeIdentResolved(cls, loc);
			ref.nodeType = cls.symbolType;
			one = makeBinary(clonePath(x2, loc), "instanceof", ref, loc);
		} else {
			const operand = clonePath(x2, loc);
			operand.nodeType = objType;
			const kind = makeUnary("typeof", operand, loc);
			kind.nodeType = stringType();
			one = makeBinary(kind, "===", makeString(jsMemberKind(member), loc), loc);
		}
		one.nodeType = booleanType();
		test = test == null ? one : makeBinary(test, "||", one, loc);
	}
	if (test == null) throw new Error(`internal: the union '${objType.typeName}' has no arm besides its struct`);
	test.nodeType = booleanType();
	return test;
}

function copyRefArm(x1: Node, x2: Node, lctx: LiftCtx, loc: SourceLocation): Node[] {
	const arm = newBuf();
	const incref = makeTypedIdentResolved(attachedOpProc(lctx.checkerCtx, "msIncref", AttachedOp.AttachedAsgn), null, loc);
	arm.items.push(makeExprStmt(makeCall(incref, [clonePath(x2, loc)], loc), loc));
	arm.items.push(makeExprStmt(makeAssign(clonePath(x1, loc), clonePath(x2, loc), loc), loc));
	return arm.items;
}

function fieldStored(owner: Type, i: number): boolean {
	return i >= owner.typeChildren.length || !storesNothing(owner, owner.typeChildren[i]);
}

function isScalarVariant(member: Type | null, variant: Type | null): boolean {
	if (member == null || (variant != null && variant.kind == TypeKind.Struct)) return false;
	return member.kind != TypeKind.Null && member.kind != TypeKind.Void;
}

function heldWhole(variant: Type | null, lctx: LiftCtx): boolean {
	return !lctx.raiserBackend && variant != null && variant.typeName != "" && !isAnonTypeName(variant.typeName) && !variant.typeFlags.has(TypeFlag.DuVariant);
}

function buildMemberArmBody(hook: string, s1: Symbol, s2: Symbol, vName: string, member: Type, lctx: LiftCtx, armBuf: NodeBuf, loc: SourceLocation): void {
	const x = hookParamDeref(s1, loc);
	const y = walksCells(hook) ? makeIdentResolved(s2, loc)
		: (hook == "destroy" || hook == "wasMoved") ? hookParamDeref(s1, loc)
		: hookParamDeref(s2, loc);
	const visited: NameSet = createNameSet();
	fillBody(hook, x, y, vName, member, lctx, armBuf, visited, loc);
}

// Generate the body of a single variant's arm (used by both inline and helper patterns)
function raiserCellUnion(objType: Type, lctx: LiftCtx): boolean {
	if (!lctx.raiserBackend || !storesUnionTag(objType)) return false;
	for (const child of objType.typeChildren) {
		if (inlineVariantStruct(child) == null) return false;
	}
	return true;
}

function buildVariantArmBody(hook: string, objType: Type, s1: Symbol, s2: Symbol, vi: number, vName: string, variant: Type, isUnary: boolean, lctx: LiftCtx, armBuf: NodeBuf, loc: SourceLocation): void {
	if (hook == "destroy" && raiserCellUnion(objType, lctx)) {
		fillBody(hook, hookParamDeref(s1, loc), hookParamDeref(s1, loc), "$v", variant, lctx, armBuf, createNameSet(), loc);
	} else if (hook == "destroy") {
		let fi = variant.typeNames.length - 1;
		while (fi >= 0) {
			if (!fieldStored(variant, fi)) { fi -= 1; continue; }
			const xBase = makeMember(hookParamDeref(s1, loc), vName, loc);
			const yBase = makeMember(hookParamDeref(s1, loc), vName, loc);
			const visited: NameSet = createNameSet();
			fillBody(hook, xBase, yBase, variant.typeNames[fi], variant.typeChildren[fi], lctx, armBuf, visited, loc);
			fi -= 1;
		}
	} else {
		let fi = 0;
		while (fi < variant.typeNames.length) {
			if (!fieldStored(variant, fi)) { fi += 1; continue; }
			const xBase = makeMember(hookParamDeref(s1, loc), vName, loc);
			const yBase = walksCells(hook) ? makeIdentResolved(s2, loc)
				: isUnary ? makeMember(hookParamDeref(s1, loc), vName, loc)
				: makeMember(hookParamDeref(s2, loc), vName, loc);
			const visited: NameSet = createNameSet();
			fillBody(hook, xBase, yBase, variant.typeNames[fi], variant.typeChildren[fi], lctx, armBuf, visited, loc);
			fi += 1;
		}
	}
}

// ===== Generate a single hook (Reference produceSym per op) =====

// Class types (Ref<Struct>) vs value types (Struct):
// ─────────────────────────────────────────────────────
// Hook bodies iterate the inner Struct fields (objType = unwrapRef(sym.symbolType)).
// But the PARAMETER TYPE differs:
//
//   Value types (interface/struct): param = Struct(Token)
//     → codegen uses ccgIntroducedPtr to decide pass-by-pointer based on size.
//     → callers wrap in HiddenAddr: Token_copy(&dest.field, &src.field)
//
//   Class types (ref object):       param = Ref<Struct(Doc)> = Doc*
//     → ALWAYS a pointer, regardless of struct size, because the struct lives
//       on the heap behind a Ref. The runtime calls hooks with void* pointers
//       (e.g. msDecref → type->destroyFn(ptr) when refcount hits zero).
//     → Same pattern as Maybe<Ref<T>> collapsing to bare Ref<T>: pointers are
//       natively indirect, no wrapper/threshold needed.
//
// classType is non-null for class types (= sym.symbolType = Ref<Struct>),
// null for value types. When non-null, param types use classType so codegen
// emits Doc* instead of Doc — matching the pointer the runtime passes.
class HookNode {
	fnNode: Node;
	self: Symbol;
	second: Symbol;
	callsUnavailable: boolean;
}

function generateHook(hook: string, typeName: string, cName: string, objType: Type, subject: Type, classType: Type | null, lctx: LiftCtx, loc: SourceLocation): Symbol {
	return liftHook(buildHook(hook, typeName, cName, objType, subject, classType, lctx, loc), hook, cName, objType, lctx);
}

function liftHook(h: HookNode, hook: string, cName: string, objType: Type, lctx: LiftCtx): Symbol {
	const sym = liftOp(h.fnNode, objType, objType, attachedOpOf(hook), cName + hookSuffix(hook));
	if (h.callsUnavailable) setFlag(sym, SymbolFlag.UnavailableOp);
	pushHook(lctx, h.fnNode);
	return sym;
}

function buildHook(hook: string, typeName: string, cName: string, objType: Type, subject: Type, classType: Type | null, lctx: LiftCtx, loc: SourceLocation): HookNode {
	const outerLift = beginHookLift(lctx);
	const buf = newBuf();
	const walk = hook == "release" ? "destroy" : hook;
	const isTrace = walksCells(hook);
	const isUnary = walk == "destroy" || hook == "wasMoved" || isTrace;
	const hookParamT = classType != null ? classType : createVar(objType);
	const s1 = liftSym(lctx, SymbolKind.Variable, isUnary ? "self" : "dest", hookParamT);
	const n2 = match (walk) {
		"trace" | "custody" | "reach" => "callback",
		"destroy" | "wasMoved" => "self",
		_ => "src",
	};
	const s2Type = isTrace ? createPtr(voidType()) : hookParamT;
	const s2 = n2 == s1.name ? s1 : liftSym(lctx, SymbolKind.Variable, n2, s2Type);

	// Self-assignment guard for binary hooks (copy, sink): compare the raw
	// param pointers — Ref params are pointers already, Var<T> params read as
	// the bare T* now that ident auto-deref no longer applies.
	if (!isUnary && !isTrace) {
		const g1 = makeIdentResolved(s1, loc);
		const g2 = makeIdentResolved(s2, loc);
		buf.items.push(makeIf(
			makeBinary(g1, "===", g2, loc),
			makeBlock([makeReturn(null as unknown as Node, loc)], loc),
			null as unknown as Node,
			loc
		));
	}

	// User-defined hook dispatch (Reference considerUserDefinedOp).
	// A user hook OVERRIDES the compiler's field traversal (reference parity:
	// destructors.md "the compiler-generated hooks can be overridden ... to use an
	// alternative traversal ... or to avoid deep recursions"). This is load-bearing:
	// the default destroy recurses per field, so a deep/self-referential structure
	// overflows the stack (see resolvePass owning-self-referential-field warning) —
	// a user hook lets the author traverse iteratively instead. An onDestroy, of a
	// struct or a class, still has its fields released after it, so such a hook
	// detaches what it walked.
	const ownHook = getUserDefinedHookSym(subject, attachedOpOf(walk), lctx);
	const hookSym = hook == "release" ? null : ownHook;
	const releasesAfterHook = ownHook != null && walk == "destroy";
	const held = hookSym != null && releasesAfterHook && classType != null ? heldCount(s1, lctx, buf, loc) : null;
	lctx.dropOwner = walk == "destroy" && classType != null && !lctx.jsBackend && !lctx.raiserBackend ? s1 : null;
	if (hookSym != null && hook == "wasMoved" && classType == null && objType.kind == TypeKind.Struct) resetCountedFields(objType, s1, false, lctx, buf, loc);
	if (hookSym != null) {
		const hookIdent = makeIdentResolved(hookSym, loc);
		hookIdent.flags = hookIdent.flags.incl(NodeFlag.NoDispatch);
		const u1 = userHookArg(hookSym, 0, s1, classType, loc);
		if (isTrace) {
			buf.items.push(makeExprStmt(makeCall(hookIdent, [u1, makeIdentResolved(s2, loc)], loc), loc));
		} else if (isUnary) {
			buf.items.push(makeExprStmt(makeCall(hookIdent, [u1], loc), loc));
		} else {
			const u2 = userHookArg(hookSym, 1, s2, classType, loc);
			buf.items.push(makeExprStmt(makeCall(hookIdent, [u1, u2], loc), loc));
			if (hook == "sink" && classType == null && objType.kind == TypeKind.Struct) resetCountedFields(objType, s2, true, lctx, buf, loc);
		}
	}
	if (hookSym == null && hook == "sink" && hasUserDefinedHook(subject, "destroy", lctx)) {
		storeThenDestroyWhole(objType, s1, s2, lctx, buf, loc);
	} else if (hookSym == null || releasesAfterHook) {
		const base = hookBaseOf(objType, subject);
		if (base != null) ensureClassHooks(base, lctx, loc);

		// Param accessors (NIM-REF CK-78): deref at the
		// use site — Ref unwraps to Struct, Var<T> unwraps the T*. The trace
		// callback stays raw (a plain pointer, not a value).
		const x1 = hookParamDeref(s1, loc);
		const x2 = isTrace ? makeIdentResolved(s2, loc) : hookParamDeref(s2, loc);

		const fieldsFlattened = flattensInheritedFields(objType, subject);
		const owner = fieldsFlattened ? baseHookOwner(base, walk, lctx) : null;
		const firstOwn = owner != null ? baseBodyOf(owner).typeNames.length : 0;
		if (objType.kind == TypeKind.Union && unwrapRefNullUnion(objType) != null) {
			x1.nodeType = objType;
			fillBody(hook, x1, x2, "", objType, lctx, buf, createNameSet(), loc);
		} else if (objType.kind == TypeKind.Union) {
			if (lctx.raiserBackend && raiserBareUnion(objType)) {
				const bodyArg = walksCells(hook) ? clonePath(x2, loc) : x2;
				refOp(hook, x1, bodyArg, emptiesSlot(hook, x1, ""), objType, isCyclicType(objType, lctx, createNameSet()), false, lctx, buf, loc);
			} else if (lctx.raiserBackend && raiserStructSlotUnion(objType)) {
				if (hook == "copy") structRefUnionCopy(objType, x1, x2, lctx, buf, loc);
				else {
					refOp(hook, x1, x2, false, objType, false, false, lctx, buf, loc);
					if (hook == "sink") refOp("wasMoved", clonePath(x2, loc), clonePath(x2, loc), false, objType, false, false, lctx, buf, loc);
				}
			} else if (lctx.raiserBackend && !walksCells(hook) && (raiserFlatCellUnion(objType) || storesUnionTag(objType))) {
				if (hook != "destroy") valueCellOp(hook, x1, x2, false, lctx, buf, loc);
				else if (releasesAfterHook && !storesUnionTag(objType)) {
					throw new Error("internal: a user destroy hook on a union of structs and closures with no stored tag has no cell class to carry it on the Raiser (" + objType.typeName + ")");
				} else if (releasesAfterHook) {
					const payload = makeMember(x1, VALUE_FIELD, loc);
					payload.nodeType = objType;
					refOp(hook, payload, clonePath(payload, loc), false, objType, false, false, lctx, buf, loc);
				}
			} else if (isPrimitiveOnlyUnion(objType)) {
				primitiveUnionOp(hook, objType, x1, x2, buf, loc, lctx);
			} else {
				generateUnionArms(hook, cName, objType, s1, s2, lctx, buf, loc);
			}
		} else if (distinctBody(objType) != null) {
			const body = distinctBody(objType) as Type;
			if (lctx.raiserBackend && !walksCells(hook) && body.kind == TypeKind.Struct && !isMaybeType(body)) {
				valueCellOp(hook, makeIdentResolved(s1, loc), makeIdentResolved(s2, loc), false, lctx, buf, loc);
			} else {
				fillBody(hook, x1, x2, "", body, lctx, buf, createNameSet(), loc);
			}
		} else if (hook == "copy" && isMaybeType(objType) && (lctx.raiserBackend ? maybePayloadRunsCopyHook(lctx.instantiation, objType) : maybePayloadHasUserHook(lctx.instantiation, objType))) {
			if (lctx.raiserBackend) maybePayloadCopy(objType, x1, x2, lctx, buf, loc);
			else maybeNullSkippingCopy(objType, x1, x2, lctx, buf, loc);
		} else if (hook == "sink" && !lctx.raiserBackend && isMaybeType(objType) && (maybePayloadHasUserHook(lctx.instantiation, objType) || sinkRunsUserOnMove(lctx.instantiation, unwrapMaybeType(objType)))) {
			maybeNullSkippingSink(objType, x1, x2, lctx, buf, loc);
		} else if (walk == "destroy") {
			const releaseBase = (): void => {
				if (owner != null) {
					callBaseHook(owner, hook, s1, s2, lctx, buf, loc);
				} else if (!fieldsFlattened && base != null && namedTypeHasHooks(base, lctx)) {
					const baseOp = hook == "release" && finalizesBeforeRelease(base, base, lctx) ? "release" : "destroy";
					genOpCall(requireWalkOp(base, baseOp, lctx), baseOp, x1, x2, buf, loc);
				}
			};
			if (releasesAfterHook) releaseBase();
			for (let i = objType.typeNames.length - 1; i >= firstOwn; i -= 1) {
				if (!fieldStored(objType, i)) continue;
				const visited: NameSet = createNameSet();
				fillBody(walk, x1, x2, objType.typeNames[i], objType.typeChildren[i], lctx, buf, visited, loc);
			}
			if (!releasesAfterHook) releaseBase();
		} else {
			// Copy/sink/trace/wasMoved: base class first, then fields (standard pattern)
			if (owner != null) {
				callBaseHook(owner, hook, s1, s2, lctx, buf, loc);
			} else if (!fieldsFlattened && base != null && namedTypeHasHooks(base, lctx)) {
				genOpCall(requireWalkOp(base, hook, lctx), hook, x1, x2, buf, loc);
			}
			for (let i = firstOwn; i < objType.typeNames.length; i += 1) {
				if (!fieldStored(objType, i)) continue;
				const visited: NameSet = createNameSet();
				fillBody(hook, x1, x2, objType.typeNames[i], objType.typeChildren[i], lctx, buf, visited, loc);
			}
		}
	}
	if (hook == "destroy" && isMaybeType(objType) && maybePayloadHasUserHook(lctx.instantiation, objType)) {
		buf.items = [makeIf(maybePresent(hookParamDeref(s1, loc), loc), makeBlock(buf.items, loc), null as unknown as Node, loc)];
	}
	if ((hook == "destroy" || isTrace) && heldAsPointer(objType)) {
		buf.items = [makeIf(makeBinary(hookParamDeref(s1, loc), "!==", makeNull(loc), loc), makeBlock(buf.items, loc), null as unknown as Node, loc)];
	}
	if (lctx.dropOwner != null && classType != null) {
		buf.items = deferAfterDropEdges(buf.items, s1, classType, cName + hookSuffix(hook), held, lctx, loc);
	} else if (held != null) {
		buf.items.push(leftNoRef(s1, held, loc, lctx));
	}

	const suffix = hookSuffix(hook);

	const fnNode = isTrace ? makeFnDecl(cName + suffix, [s1, s2], [typeName, "void*"], makeBlock(buf.items, loc), "", "void", loc)
		: isUnary ? makeFnDecl(cName + suffix, [s1], [typeName], makeBlock(buf.items, loc), "", "void", loc)
		: makeFnDecl(cName + suffix, [s1, s2], [typeName, typeName], makeBlock(buf.items, loc), "", "void", loc);
	// Set hook param types explicitly (reference parity: symPrototype sets dest.typ/src.typ directly).
	// For class types, use classType (Ref<Struct>) — already a pointer.
	// For value types, wrap in Var (= pointer) — Standard reference parity: =destroy(x: var T).
	const paramType = classType != null ? classType : createVar(objType);
	setHookParamType(fnNode, 0, paramType);
	if (!isUnary && !isTrace) {
		// copy/sink: both params are the struct type
		setHookParamType(fnNode, 1, paramType);
	}
	// trace param[1] is the raw callback/env pointer — reference: getSysType(pointer)
	if (isTrace) setHookParamType(fnNode, 1, createPtr(voidType()));
	const copyUnavailable = classType == null && (hookSym == null ? hasUserDefinedHook(subject, "destroy", lctx) : hookSym.errorReason != "");
	return { fnNode, self: s1, second: s2, callsUnavailable: closeHookLift(lctx, outerLift, hook, copyUnavailable) };
}

// The cycle collector runs every Finalize of a dead cycle while its edges hold, then each Release:
// a class whose destroy runs an onDestroy, its own or a base's, has both.
function finalizesBeforeRelease(t: Type, orig: Type, lctx: LiftCtx): boolean {
	if (hasUserDefinedHook(orig, "destroy", lctx)) return true;
	for (let a = hookBaseOf(t, orig); a != null; a = baseClassOf(a)) {
		if (hasUserDefinedHook(a, "destroy", lctx)) return true;
	}
	return false;
}

function generateFinalize(typeName: string, cName: string, objType: Type, subject: Type, classType: Type, lctx: LiftCtx, loc: SourceLocation): Symbol {
	const buf = newBuf();
	const self = liftSym(lctx, SymbolKind.Variable, "self", classType);
	const own = getUserDefinedHookSym(subject, AttachedOp.AttachedDestructor, lctx);
	if (own != null) {
		const hookIdent = makeIdentResolved(own, loc);
		hookIdent.flags = hookIdent.flags.incl(NodeFlag.NoDispatch);
		buf.items.push(makeExprStmt(makeCall(hookIdent, [userHookArg(own, 0, self, classType, loc)], loc), loc));
	}
	let base = hookBaseOf(objType, subject);
	while (base != null && !hasUserDefinedHook(base, "destroy", lctx)) base = baseClassOf(base);
	if (base != null) callBaseHook(base, "finalize", self, self, lctx, buf, loc);
	const name = cName + hookSuffix("finalize");
	const fnNode = makeFnDecl(name, [self], [typeName], makeBlock(buf.items, loc), "", "void", loc);
	setHookParamType(fnNode, 0, classType);
	const sym = liftOp(fnNode, objType, objType, AttachedOp.AttachedFinalize, name);
	pushHook(lctx, fnNode);
	return sym;
}

function dropEdgeCall(stmt: Node): Node | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const call = (stmt.data as ExprStmtData).expr;
	return isRuntimeProcCall(call, "msDecrefCyclicEdge") || isRuntimeProcCall(call, "msDecrefCyclicEdgeRo") || isRuntimeProcCall(call, "msDecrefAcyclicEdge") || isRuntimeProcCall(call, "msDecrefAcyclicEdgeRo") || isRuntimeProcCall(call, "msRefArrayDropEdges") || isRuntimeProcCall(call, "msAcyclicRefArrayDropEdges") ? call : null;
}

function leftNoRef(self: Symbol, held: Node, loc: SourceLocation, lctx: LiftCtx): Node {
	return makeExprStmt(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msDestroyLeftNoRef"), null, loc), [makeIdentResolved(self, loc), held], loc), loc);
}

function deferAfterDropEdges(items: Node[], self: Symbol, classType: Type, cName: string, held: Node | null, lctx: LiftCtx, loc: SourceLocation): Node[] {
	const headCheck = held != null ? leftNoRef(self, held, loc, lctx) : null;
	if (headCheck != null) items.push(headCheck);
	let edges = 0;
	for (let i = 0; i + 1 < items.length; i += 1) if (dropEdgeCall(items[i]) != null) edges += 1;
	if (edges == 0) return items;
	const restName = cName + "Rest";
	const ownerSym = liftSym(lctx, SymbolKind.Variable, "owner", createPtr(voidType()));
	const resumeSym = liftSym(lctx, SymbolKind.Variable, "resume", int32Type());
	const restFn = makeFnDecl(restName, [ownerSym, resumeSym], ["Ptr<void>", "int32"], null, "", "void", loc);
	setHookParamType(restFn, 0, createPtr(voidType()));
	setHookParamType(restFn, 1, int32Type());
	const restSym = liftHelperOp(restFn, restName, "", lctx);
	const selfDecl = makeVarDecl(self.name, makeHiddenSubConv(makeIdentResolved(ownerSym, loc), classType, loc), DeclKind.Const, loc);
	selfDecl.resolvedSym = self;
	const head: Node[] = [];
	const rest: Node[] = [selfDecl];
	let segment: Node[] = [];
	let resume = 0;
	for (let i = 0; i < items.length; i += 1) {
		const edge = i + 1 < items.length ? dropEdgeCall(items[i]) : null;
		if (edge == null) {
			head.push(items[i]);
			if (resume > 0) segment.push(items[i] == headCheck ? leftNoRef(self, makeNumber(0, loc), loc, lctx) : cloneNodeKeepSem(items[i]));
			continue;
		}
		resume += 1;
		const defer = makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msDropDefer"), null, loc);
		setFlag(defer.resolvedSym!, SymbolFlag.NeverRaises);
		const deferred: Node[] = [
			makeExprStmt(makeCall(defer, [makeIdentResolved(self, loc), makeIdentResolved(restSym, loc), makeNumber(resume, loc)], loc), loc),
			makeReturn(null as unknown as Node, loc),
		];
		const guard = makeIf(edge, makeBlock(deferred, loc), null as unknown as Node, loc);
		if (resume == 1) {
			head.push(guard);
		} else {
			segment.push(cloneNodeKeepSem(guard));
			rest.push(makeIf(makeBinary(makeIdentResolved(resumeSym, loc), "<", makeNumber(resume, loc), loc), makeBlock(segment, loc), null as unknown as Node, loc));
			segment = [];
			head.push(guard);
		}
	}
	for (const it of segment) rest.push(it);
	(restFn.data as FunctionDeclData).fnBody = makeBlock(rest, loc);
	pushHook(lctx, restFn);
	return head;
}

// ===== Ensure Type Hooks — unified entry (handles named class/interface,
// named struct, anonymous struct, generic instance, union) =====
//
// Contract:
//   - `typeName` — required (anonymous types with typeName === "" can't name hooks; early return).
//   - `objType` — the struct/union type whose fields the hooks walk.
//   - `refType` — non-null iff caller already knows this is a Ref<Struct> (class/interface).
//     When null, the function looks up the symbol by name and infers class/interface status.


// Emit the <T>Dup hook. Ref types (class/interface) get the incref shortcut;
// value types copy through <T>Copy. Signature identical to the paired Ref/val
// dup emission in the old Path A / Path B, just deduplicated.
function emitDup(typeName: string, cName: string, objType: Type, classType: Type | null, isRef: boolean, lctx: LiftCtx, loc: SourceLocation): Symbol {
	const dupStmts: Node[] = [];
	const srcSym = liftSym(lctx, SymbolKind.Variable, "src", classType != null ? classType : objType);
	const resultSym = liftSym(lctx, SymbolKind.Variable, "$result", classType != null ? classType : objType, true);
	const resultDecl = makeVarDecl("$result", makeIdentResolved(srcSym, loc), DeclKind.Let, loc);
	resultDecl.resolvedSym = resultSym;
	if (isRef) {
		// ref types: result = src; incref(result). No =copy call — just pointer copy + refcount.
		dupStmts.push(resultDecl);
		dupStmts.push(makeExprStmt(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msIncref"), null, loc), [makeTypedIdentResolved(resultSym, null, loc)], loc), loc));
		dupStmts.push(makeReturn(makeTypedIdentResolved(resultSym, null, loc), loc));
	} else {
		// Value types: result = src; TypeName_copy(&result, &src); return result.
		dupStmts.push(resultDecl);
		dupStmts.push(makeExprStmt(makeCall(makeTypedIdentResolved(requireOpByKey(objType, AttachedOp.AttachedAsgn), null, loc), [makeHiddenAddr(makeTypedIdentResolved(resultSym, null, loc), loc), makeHiddenAddr(makeIdentResolved(srcSym, loc), loc)], loc), loc));
		dupStmts.push(makeReturn(makeTypedIdentResolved(resultSym, null, loc), loc));
	}
	const dupNode = makeFnDecl(cName + "Dup", [srcSym], [typeName], makeBlock(dupStmts, loc), "", typeName, loc);
	const dupType = classType != null ? classType : objType;
	setHookParamType(dupNode, 0, dupType);
	setHookReturnType(dupNode, dupType);
	const sym = liftOp(dupNode, objType, objType, AttachedOp.AttachedDup, cName + "Dup");
	pushHook(lctx, dupNode);
	return sym;
}

function pushHook(lctx: LiftCtx, decl: Node): void {
	if (decl.resolvedSym != null) {
		noteHookDecl(decl.resolvedSym.name);
		const op = decl.resolvedSym;
		op.symFlags = callsOnlyNeverRaising(decl) ? op.symFlags.incl(SymbolFlag.NeverRaises) : op.symFlags.excl(SymbolFlag.NeverRaises);
	}
	lctx.collector.push(decl);
}

function callsOnlyNeverRaising(node: Node): boolean {
	if (node.kind == NodeKind.CallExpr) {
		const callee = (node.data as CallExprData).callee.resolvedSym;
		if (callee == null || !(hasFlag(callee, SymbolFlag.NeverRaises) || hasFlag(callee, SymbolFlag.DestroyOp) || (hasFlag(callee, SymbolFlag.ImportC) && !hasFlag(callee, SymbolFlag.Throws)))) return false;
	}
	let only = true;
	forEachChild(node, (child: Node): void => { if (only) only = callsOnlyNeverRaising(child); });
	return only;
}

function ensureHooks(typeName: string, objType: Type, refType: Type, orig: Type, declaring: boolean, lctx: LiftCtx, loc: SourceLocation): void {
	const before = setSeeding(declaresHere(objType));
	ensureHooksOf(typeName, objType, refType, orig, declaring, lctx, loc);
	setSeeding(before);
}

function ensureHooksOf(typeName: string, objType: Type, refType: Type, orig: Type, declaring: boolean, lctx: LiftCtx, loc: SourceLocation): void {
	// ----- Guards (order matches old ensureTypeHooks for perf parity) -----
	if (typeName == "") return;
	if (hasGenericParams(objType)) return;
	if (isReadonlyStructView(objType)) objType = withViewedFields(objType);
	const cName = hookCName(typeName, objType, lctx);
	const typeId = opTypeKey(objType);
	if (nameSetContains(lctx.generated, typeId) || nameSetContains(lctx.trivial, typeId)) {
		aliasLiftedOps(orig, objType);
		return;
	}
	if (hasLiftedOp(objType, AttachedOp.AttachedDestructor)) {
		aliasLiftedOps(orig, objType);
		return;
	}
	if (objType.kind != TypeKind.Struct && objType.kind != TypeKind.Union && !(distinctBody(objType) != null && hasAnyUserHook(orig, lctx))) return;
	if (nameSetContains(lctx.generating, typeId)) return;
	nameSetAdd(lctx.generating, typeId);
	liftInstanceBaseOps(orig, lctx, loc);

	// ----- Resolve category via symbol lookup (matches old ensureTypeHooks) -----
	let isClassOrInterface = refType != null;
	let isCrossModuleClass = false;
	if (lctx.checkerCtx != null) {
		const sym = objType.sym;
		if (sym != null) {
			if (sym.symbolKind == SymbolKind.Class
				|| sym.symbolKind == SymbolKind.Actor
				|| sym.symbolKind == SymbolKind.Interface) {
				isClassOrInterface = true;
				if (refType == null) refType = sym.symbolType;
				const home = instanceHomeOf(lctx.instantiation, sym);
				isCrossModuleClass = !emitEverywhere() && home != "" && home != lctx.checkerCtx.modulePath;
			}
		}
	}

	if (isCrossModuleClass && !declaring) {
		aliasLiftedOps(orig, objType);
		nameSetAdd(lctx.generated, typeId);
		return;
	}

	// Exception, as in the reference: plain
	// value-type Struct still emits empty-body hooks so container iteration
	// (e.g. `HashSet__numberDestroy` calling `HashSetEntry__numberDestroy` per
	// element) links — macOS native `ld -dead_strip` hides the missing symbol
	// by discarding the unreachable caller on arm64, but `zig cc`'s cross-
	// compile lld checks undefined references before dead-stripping and fails.
	// `generateHook` + `fillBody` produce the empty body naturally when no
	// field needs work (loop over typeChildren adds nothing).
	//
	// Class/interface (Ref<Struct>) don't need this exception — msRefHeader
	// manages lifetime; no per-element loop references them. A value tagged (match-type)
	// DU is the same case as a value struct: a containing type destroys it by an
	// unconditionally-emitted per-field call, so the empty-body hook must exist to link.
	// Primitive/string unions (`type X = "a" | "b"` → msString) still skip — their hooks
	// would touch `_tag` on a non-tagged value.
	const needsHooks = typeNeedsHooks(objType, lctx, loc);
	const base = hookBaseOf(objType, orig);
	if (base != null) ensureClassHooks(base, lctx, loc);
	const baseHooked = base != null && namedTypeHasHooks(base, lctx);
	const hooked = hasAnyUserHook(orig, lctx) || baseHooked;
	for (const field of objType.typeChildren) propagateToOwner(objType, field);
	if (hooked) objType.typeFlags = objType.typeFlags.incl(TypeFlag.HasAsgn);
	if (hasAsgnFlag(objType)) orig.typeFlags = orig.typeFlags.incl(TypeFlag.HasAsgn);
	if (lctx.raiserBackend && !hooked && objType.kind == TypeKind.Union && raiserBareUnion(objType)) {
		nameSetAdd(lctx.trivial, typeId);
		return;
	}
	if (!needsHooks && !hooked) {
		const isPlainValueAggregate = !isClassOrInterface && !importedStruct(objType)
			&& (objType.kind == TypeKind.Struct || isTaggedUnion(objType) || (lctx.raiserBackend && objType.kind == TypeKind.Union && raiserFlatCellUnion(objType)));
		if (!isPlainValueAggregate) {
			if (importedStruct(objType)) {
				objType.typeFlags = objType.typeFlags.excl(TypeFlag.HasAsgn);
				orig.typeFlags = orig.typeFlags.excl(TypeFlag.HasAsgn);
			}
			nameSetAdd(lctx.trivial, typeId);
			return;
		}
	}

	const classType = isClassOrInterface ? refType : null;
	let hasCycles = false;

	for (const hook of ["destroy", "copy", "sink", "wasMoved"]) {
		liftedOp(objType, attachedOpOf(hook), cName + hookSuffix(hook), null);
	}
	const carriesRef = typeCarriesRef(objType);
	const pendingReach = carriesRef && getOpByKey(objType, AttachedOp.AttachedReach) == null ? unrecordedOp(objType, AttachedOp.AttachedReach, cName + hookSuffix("reach")) : null;
	if (pendingReach != null) lctx.pendingReaches.set(typeId, pendingReach);
	else if (carriesRef) liftedOp(objType, AttachedOp.AttachedReach, cName + hookSuffix("reach"), null);
	const destroySym = generateHook("destroy",  typeName, cName, objType, orig, classType, lctx, loc);
	setOpByKey(objType, AttachedOp.AttachedDestructor, destroySym);
	if (classType != null && !lctx.jsBackend && finalizesBeforeRelease(objType, orig, lctx)) {
		liftedOp(objType, AttachedOp.AttachedFinalize, cName + hookSuffix("finalize"), null);
		liftedOp(objType, AttachedOp.AttachedRelease, cName + hookSuffix("release"), null);
		setOpByKey(objType, AttachedOp.AttachedFinalize, generateFinalize(typeName, cName, objType, orig, classType, lctx, loc));
		setOpByKey(objType, AttachedOp.AttachedRelease, generateHook("release", typeName, cName, objType, orig, classType, lctx, loc));
	}
	const copySym = generateHook("copy",     typeName, cName, objType, orig, classType, lctx, loc);
	setOpByKey(objType, AttachedOp.AttachedAsgn, copySym);
	const sinkSym = generateHook("sink",     typeName, cName, objType, orig, classType, lctx, loc);
	setOpByKey(objType, AttachedOp.AttachedSink, sinkSym);
	const wasMovedSym = generateHook("wasMoved", typeName, cName, objType, orig, classType, lctx, loc);
	setOpByKey(objType, AttachedOp.AttachedWasMoved, wasMovedSym);

	const visited: NameSet = createNameSet();
	hasCycles = isCyclicType(objType, lctx, visited);
	let trace: HookNode | null = null;
	let traceSym: Symbol | null = null;
	if (traceReachesCycle(objType, lctx.cycles)) {
		trace = buildHook("trace", typeName, cName, objType, orig, classType, lctx, loc);
		traceSym = liftHook(trace, "trace", cName, objType, lctx);
		const edgeless = !hasUserDefinedHook(orig, "trace", lctx) && !cellTraceHasEdge(objType, lctx.cycles);
		if (!hasCycles || edgeless) setFlag(traceSym, SymbolFlag.Acyclic);
		else if (formsOnlyOwnedCycles(objType, lctx.cycles)) setFlag(traceSym, SymbolFlag.OwnedCycle);
		setOpByKey(objType, AttachedOp.AttachedTrace, traceSym);
	}
	let custody: HookNode | null = null;
	let custodySym: Symbol | null = null;
	if (!hasUserDefinedHook(orig, "trace", lctx) && custodyAddsEdge(objType, lctx.cycles)) {
		custody = buildHook("custody", typeName, cName, objType, orig, classType, lctx, loc);
		custodySym = liftHook(custody, "custody", cName, objType, lctx);
		setOpByKey(objType, AttachedOp.AttachedCustody, custodySym);
	}
	if (carriesRef) {
		const reach = buildHook("reach", typeName, cName, objType, orig, classType, lctx, loc);
		lctx.pendingReaches.delete(typeId);
		const shared = pendingReach == null || nameSetContains(lctx.reachedWhilePending, typeId) ? null
			: sameWalk(reach, pendingReach, trace, traceSym) ? traceSym
			: sameWalk(reach, pendingReach, custody, custodySym) ? custodySym
			: null;
		if (shared != null) {
			bindOpByKey(objType, AttachedOp.AttachedReach, shared);
		} else {
			if (pendingReach != null) setOpByKey(objType, AttachedOp.AttachedReach, pendingReach);
			setOpByKey(objType, AttachedOp.AttachedReach, liftHook(reach, "reach", cName, objType, lctx));
		}
	}

	const userDup = getUserDefinedHookSym(orig, AttachedOp.AttachedDup, lctx);
	if (userDup != null) {
		bindOpByKey(objType, AttachedOp.AttachedDup, userDup);
	} else {
		const dupSym = emitDup(typeName, cName, objType, classType, isClassOrInterface, lctx, loc);
		setOpByKey(objType, AttachedOp.AttachedDup, dupSym);
	}
	aliasLiftedOps(orig, objType);

	nameSetAdd(lctx.generated, typeId);
}

function sameWalk(reach: HookNode, reachOp: Symbol, other: HookNode | null, otherOp: Symbol | null): boolean {
	if (other == null || otherOp == null) return false;
	const a = walkShape((reach.fnNode.data as FunctionDeclData).fnBody);
	const b = walkShape((other.fnNode.data as FunctionDeclData).fnBody);
	if (a.words.length != b.words.length || a.syms.length != b.syms.length) return false;
	for (let i = 0; i < a.words.length; i += 1) {
		if (a.words[i] != b.words[i]) return false;
	}
	const from: Symbol[] = [reach.self, reach.second, reachOp];
	const to: Symbol[] = [other.self, other.second, otherOp];
	for (let i = 0; i < a.syms.length; i += 1) {
		if (!pairSyms(a.syms[i], b.syms[i], from, to)) return false;
	}
	return true;
}

function symIndex(syms: Symbol[], sym: Symbol): int32 {
	for (let i = 0; i < syms.length; i += 1) {
		if (syms[i] == sym) return i as int32;
	}
	return -1;
}

function pairSyms(x: Symbol, y: Symbol, from: Symbol[], to: Symbol[]): boolean {
	const at = symIndex(from, x);
	if (at >= 0) return to[at] == y;
	if (symIndex(to, y) >= 0) return false;
	if (x != y && (x.symbolKind != SymbolKind.Variable || y.symbolKind != SymbolKind.Variable)) return false;
	from.push(x);
	to.push(y);
	return true;
}

class WalkShape {
	words: string[] = [];
	syms: Symbol[] = [];
	queue: Node[] = [];
	named: boolean = false;
}

function typeWord(t: Type | null): string {
	return t == null ? "t:" : `t:${t.kind as int32}:${t.typeName}`;
}

function walkShape(body: Node): WalkShape {
	const shape = new WalkShape();
	const sink = walkShapeSink(shape);
	shape.queue.push(body);
	for (let i = 0; i < shape.queue.length; i += 1) {
		const n = shape.queue[i];
		shape.words.push(`k:${n.kind as int32}:${n.flags as uint32}:${n.typeArg}:${typeWord(n.nodeType)}`);
		const sym = n.resolvedSym;
		shape.named = sym != null;
		if (sym != null) shape.syms.push(sym);
		nodeFields(n, sink);
	}
	return shape;
}

function walkShapeSink(shape: WalkShape): FieldSink {
	const child = (n: Node | null): void => {
		if (n == null) {
			shape.words.push("-");
			return;
		}
		shape.words.push("^");
		shape.queue.push(n);
	};
	const children = (a: Node[] | null): void => {
		shape.words.push(`[${a == null ? 0 : a.length}`);
		if (a != null) for (const n of a) child(n);
	};
	return {
		node: (name: string, n: Node | null): void => { child(n); },
		nodes: (name: string, a: Node[] | null): void => { children(a); },
		nodesNested: (name: string, a: Node[][] | null): void => {
			shape.words.push(`[[${a == null ? 0 : a.length}`);
			if (a != null) for (const row of a) children(row);
		},
		typ: (name: string, t: Type | null): void => { shape.words.push(typeWord(t)); },
		str: (name: string, v: string): void => {
			if (!(shape.named && (name == "name" || name == "declName"))) shape.words.push("s:" + v);
		},
		strArr: (name: string, a: string[] | null): void => { shape.words.push(a == null ? "a:" : `a:${a.length}:` + a.join(",")); },
		integer: (name: string, v: int64): void => { shape.words.push(`i:${v}`); },
		float: (name: string, v: float64): void => { shape.words.push(`f:${v}`); },
		bool: (name: string, b: boolean): void => { shape.words.push(b ? "b:1" : "b:0"); },
		loc: (name: string, l: SourceLocation | null): void => {},
		locs: (name: string, l: SourceLocation[] | null): void => {},
		floats: (name: string, a: number[] | null): void => { shape.words.push(a == null ? "fs:" : "fs:" + a.join(",")); },
	};
}

// ===== Auto-Generated == (reference parity: generic proc `==`*[T: tuple|object]) =====
// Generates TypeName_eq(a, b): boolean with field-by-field comparison.
// Reference implementation uses compile-time `fields()` magic iterator unrolling; we do the same here
// by iterating typeNames/typeChildren at transform time.

function payloadUnionEqExpr(aField: Node, bField: Node, u: Type, loc: SourceLocation, lctx: LiftCtx): Node {
	let acc = makeBinary(makeMember(clonePath(aField, loc), "_tag", loc), "===", makeMember(clonePath(bField, loc), "_tag", loc), loc);
	for (let vi = 0; vi < u.typeChildren.length; vi += 1) {
		const vName = `v${vi}`;
		const memberEq = unionMemberEq(makeMember(clonePath(aField, loc), vName, loc), makeMember(clonePath(bField, loc), vName, loc), u.typeChildren[vi], loc, lctx);
		const inactive = makeBinary(makeMember(clonePath(aField, loc), "_tag", loc), "!==", makeNumber(vi, loc), loc);
		acc = makeBinary(acc, "&&", makeBinary(inactive, "||", memberEq, loc), loc);
	}
	return acc;
}

function unionMemberEq(aMember: Node, bMember: Node, memberType: Type, loc: SourceLocation, lctx: LiftCtx): Node {
	if (isStringLike(memberType)) {
		return makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msStringEquals"), null, loc), [aMember, bMember], loc);
	}
	return makeBinary(aMember, "===", bMember, loc);
}

// ===== Ensure Eq (on-demand: only for unions actually compared) =====

function claimEq(t: Type, op: AttachedOp, lctx: LiftCtx): boolean {
	const key = opKey(t, op);
	if (nameSetContains(lctx.generated, key)) return false;
	nameSetAdd(lctx.generated, key);
	if (lctx.jsBackend && !mintingCtx(lctx.checkerCtx).dispatchRegistry.jsProgramScope) return true;
	return !hasLiftedOp(t, op);
}

function ensureUnionEq(t: Type, lctx: LiftCtx, loc: SourceLocation): string {
	const cName = t.typeName == "" ? anonUnionCName(t) : hookCName(t.typeName, t, lctx);
	if (claimEq(t, AttachedOp.AttachedEq, lctx)) generateUnionEq(cName, t, lctx, loc);
	return cName + "Eq";
}

function generateUnionEq(typeName: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	const aSym = liftSym(lctx, SymbolKind.Variable, "a", t);
	const bSym = liftSym(lctx, SymbolKind.Variable, "b", t);
	const same = payloadUnionEqExpr(makeTypedIdentResolved(aSym, t, loc), makeTypedIdentResolved(bSym, t, loc), t, loc, lctx);
	const eqFn = makeFnDecl(typeName + "Eq", [aSym, bSym], [typeName, typeName], makeBlock([makeReturn(same, loc)], loc), "", "boolean", loc);
	setHookParamType(eqFn, 0, t);
	setHookParamType(eqFn, 1, t);
	liftOp(eqFn, t, t, AttachedOp.AttachedEq, typeName + "Eq");
	pushHook(lctx, eqFn);
}

// ===== Tuple Lifecycle Hooks (first-class value type) =====
// A tuple is a structural value type — codegen emits `struct msTuple_<hash> { T _0; U _1; }`
// — so its DRC hooks mirror a value-struct's: destroy/copy/sink/wasMoved over positional
// fields _0, _1, ... The name is tupleTypeName (the single source codegen + classify.ms also
// use, so they never drift). Without these the analyzer emits MS_NIL at tuple assignment
// sites and the overwritten tuple's heap payload leaks.

function generateTupleHook(hook: string, tupleName: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	const outerLift = beginHookLift(lctx);
	const buf = newBuf();
	const isUnary = hook == "destroy" || hook == "wasMoved";
	const hookParamT = createVar(t);
	const s1 = liftSym(lctx, SymbolKind.Variable, isUnary ? "self" : "dest", hookParamT);
	const s2 = isUnary ? s1 : liftSym(lctx, SymbolKind.Variable, "src", hookParamT);

	if (!isUnary) {
		buf.items.push(makeIf(
			makeBinary(makeIdentResolved(s1, loc), "===", makeIdentResolved(s2, loc), loc),
			makeBlock([makeReturn(null as unknown as Node, loc)], loc), null as unknown as Node, loc));
	}

	const x1 = hookParamDeref(s1, loc);
	const x2 = hookParamDeref(s2, loc);
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		const visited: NameSet = createNameSet();
		fillBody(hook, x1, x2, "_" + i.toString(), t.typeChildren[i], lctx, buf, visited, loc, i);
	}

	const suffix = hookSuffix(hook);
	const fnNode = isUnary
		? makeFnDecl(tupleName + suffix, [s1], [tupleName], makeBlock(buf.items, loc), "", "void", loc)
		: makeFnDecl(tupleName + suffix, [s1, s2], [tupleName, tupleName], makeBlock(buf.items, loc), "", "void", loc);
	const paramType = createVar(t);
	setHookParamType(fnNode, 0, paramType);
	if (!isUnary) setHookParamType(fnNode, 1, paramType);
	endHookLift(lctx, outerLift, hook, liftOp(fnNode, t, t, attachedOpOf(hook), tupleName + suffix), false);
	pushHook(lctx, fnNode);
}

// Probe whether any tuple element emits cleanup (mirror typeNeedsHooks for structs).
function tupleNeedsHooks(t: Type, lctx: LiftCtx, loc: SourceLocation): boolean {
	const probe = newBuf();
	const selfSym = liftSym(lctx, SymbolKind.Variable, "self", null);
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		const visited: NameSet = createNameSet();
		fillBody("destroy", makeTypedIdentResolved(selfSym, null, loc), makeTypedIdentResolved(selfSym, null, loc), "_" + i.toString(), t.typeChildren[i], lctx, probe, visited, loc, i);
		if (probe.items.length > 0) return true;
	}
	return false;
}

// The four value-type hooks for a tuple, once per module + once globally (claimGlobal).
// No-RC tuples generate nothing — classify.ms returns noRcInfo, so no hook is referenced.
function ensureAnonUnionHooks(t: Type, lctx: LiftCtx, loc: SourceLocation): string {
	if (t.typeName != "" || t.typeChildren == null || t.typeChildren.length < 2) return "";
	for (const c of t.typeChildren) {
		if (c == null || c.kind == TypeKind.Null || c.kind == TypeKind.Ptr) return "";
	}
	const name = anonUnionCName(t);
	if (!nameSetContains(lctx.generated, opTypeKey(t)) && !hasLiftedOp(t, AttachedOp.AttachedDestructor)) {
		if (!typeNeedsHooks(t, lctx, loc)) return "";
		ensureHooks(name, t, null as unknown as Type, t, false, lctx, loc);
	}
	return namedTypeHasHooks(t, lctx) ? name : "";
}

function ensureTupleHooks(tupleName: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	if (tupleName == "" || t == null || t.kind != TypeKind.Tuple) return;
	const typeId = opTypeKey(t);
	if (nameSetContains(lctx.generated, typeId) || hasLiftedOp(t, AttachedOp.AttachedDestructor)) {
		nameSetAdd(lctx.generated, typeId);
		return;
	}
	if (nameSetContains(lctx.generating, typeId)) return;
	if (!tupleNeedsHooks(t, lctx, loc)) return;
	nameSetAdd(lctx.generating, typeId);
	nameSetAdd(lctx.generated, typeId);
	generateTupleHook("destroy",  tupleName, t, lctx, loc);
	generateTupleHook("copy",     tupleName, t, lctx, loc);
	generateTupleHook("sink",     tupleName, t, lctx, loc);
	generateTupleHook("wasMoved", tupleName, t, lctx, loc);
}

function sizedArrayNeedsHooks(t: Type, lctx: LiftCtx, loc: SourceLocation): boolean {
	const elem = t.typeReturn;
	if (elem == null) return false;
	const probe = newBuf();
	const selfSym = liftSym(lctx, SymbolKind.Variable, "self", null);
	fillBody("destroy", makeTypedIdentResolved(selfSym, null, loc), makeTypedIdentResolved(selfSym, null, loc), "", elem, lctx, probe, createNameSet(), loc);
	return probe.items.length > 0;
}

function generateSizedArrayHook(hook: string, name: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	const elem = t.typeReturn;
	if (elem == null) return;
	const outerLift = beginHookLift(lctx);
	const buf = newBuf();
	const isUnary = hook == "destroy" || hook == "wasMoved";
	const hookParamT = createVar(t);
	const s1 = liftSym(lctx, SymbolKind.Variable, isUnary ? "self" : "dest", hookParamT);
	const s2 = isUnary ? s1 : liftSym(lctx, SymbolKind.Variable, "src", hookParamT);
	if (!isUnary) {
		buf.items.push(makeIf(
			makeBinary(makeIdentResolved(s1, loc), "===", makeIdentResolved(s2, loc), loc),
			makeBlock([makeReturn(null as unknown as Node, loc)], loc), null, loc));
	}
	const x1 = hookParamDeref(s1, loc);
	x1.nodeType = t;
	const x2 = hookParamDeref(s2, loc);
	x2.nodeType = t;
	genElementLoop(hook, elem, makeNumber(t.typeValue as number, loc), x1, x2, lctx, buf, loc);
	const suffix = hookSuffix(hook);
	const fnNode = isUnary
		? makeFnDecl(name + suffix, [s1], [name], makeBlock(buf.items, loc), "", "void", loc)
		: makeFnDecl(name + suffix, [s1, s2], [name, name], makeBlock(buf.items, loc), "", "void", loc);
	setHookParamType(fnNode, 0, createVar(t));
	if (!isUnary) setHookParamType(fnNode, 1, createVar(t));
	endHookLift(lctx, outerLift, hook, liftOp(fnNode, t, t, attachedOpOf(hook), name + suffix), false);
	pushHook(lctx, fnNode);
}

function ensureSizedArrayHooks(t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	if (t == null || t.kind != TypeKind.SizedArray || t.typeReturn == null) return;
	const name = sizedArrayHookName(t);
	const typeId = opTypeKey(t);
	if (nameSetContains(lctx.generated, typeId) || hasLiftedOp(t, AttachedOp.AttachedDestructor)) {
		nameSetAdd(lctx.generated, typeId);
		return;
	}
	if (nameSetContains(lctx.generating, typeId)) return;
	if (!sizedArrayNeedsHooks(t, lctx, loc)) return;
	nameSetAdd(lctx.generating, typeId);
	nameSetAdd(lctx.generated, typeId);
	generateSizedArrayHook("destroy",  name, t, lctx, loc);
	generateSizedArrayHook("copy",     name, t, lctx, loc);
	generateSizedArrayHook("sink",     name, t, lctx, loc);
	generateSizedArrayHook("wasMoved", name, t, lctx, loc);
}

// ===== Tuple Comparison Operators (reference parity: reference core lines 1973-1996) =====
// Auto-generate ==, <, <= for tuples using positional field names (_0, _1, ...).
// Reference implementation uses `fields()` magic iterator; we unroll at transform time.

// Tuple field access helper: a._0, a._1, etc.
function tupleField(obj: Node, idx: number, lctx: LiftCtx, loc: SourceLocation): Node {
	const field = lctx.jsBackend || lctx.raiserBackend ? makeArrayAccess(obj, makeNumber(idx, loc), loc) : makeMember(obj, "_" + idx.toString(), loc);
	const t = obj.nodeType;
	if (t != null && t.kind == TypeKind.Tuple && idx < t.typeChildren.length) field.nodeType = t.typeChildren[idx];
	return field;
}

// On-demand msTuple_<hash>Lt for a tuple ordered as a tuple field (fieldOrderExpr).
// Shares the claim on the tuple's `<` with operatorLower's pending ops, so one body.
function ensureTupleLt(tupleName: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	if (tupleName == "" || t == null || t.kind != TypeKind.Tuple) return;
	if (!claimEq(t, AttachedOp.AttachedLt, lctx)) return;
	generateTupleLt(tupleName, t, lctx, loc);
}

// One field of the lexicographic walk: `op` is "<" or ">", the reference's
// cmp(a, b) < 0 and cmp(a, b) > 0, spelled with the field type's own ordering.
// These helpers are built after the operator lowerings ran, so a string, bigint
// or tuple field is lowered here, as fieldEqExpr does for equality.
function fieldOrderExpr(aField: Node, bField: Node, fieldType: Type, op: string, lctx: LiftCtx, loc: SourceLocation): Node {
	if (fieldType.kind == TypeKind.Tuple) {
		ensureTupleLt(tupleTypeName(fieldType), fieldType, lctx, loc);
		const lt = makeTypedIdentResolved(requireOpByKey(fieldType, AttachedOp.AttachedLt), null, loc);
		return op == "<" ? makeCall(lt, [aField, bField], loc) : makeCall(lt, [bField, aField], loc);
	}
	if (lctx.jsBackend) return makeBinary(aField, op, bField, loc);
	if (isStringLike(fieldType)) {
		return makeBinary(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msStringCompare"), null, loc), [aField, bField], loc), op, makeNumber(0, loc), loc);
	}
	if (fieldType.kind == TypeKind.BigInt) {
		return makeBinary(makeCall(makeTypedIdentResolved(compilerProc(lctx.checkerCtx, "msBigIntCmp"), null, loc), [aField, bField], loc), op, makeNumber(0, loc), loc);
	}
	return makeBinary(aField, op, bField, loc);
}

// Lexicographic < and <= for tuples; they differ only in the answer for equal tuples.
// Reference: proc `<`*[T: tuple](x, y: T): bool =
//        for a, b in fields(x, y):
//          var c = cmp(a, b)
//          if c < 0: return true
//          if c > 0: return false
//        return false    (`<=` returns true)
function generateTupleOrder(tupleName: string, suffix: string, op: AttachedOp, whenEqual: boolean, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	const buf: Node[] = [];
	const aSym = liftSym(lctx, SymbolKind.Variable, "a", t);
	const bSym = liftSym(lctx, SymbolKind.Variable, "b", t);
	let i = 0;
	while (i < t.typeChildren.length) {
		const fieldType = t.typeChildren[i];
		if (isNullableBigInt(fieldType)) addError(lctx.checkerCtx, "a tuple element of type 'bigint | null' has no order: compare it with null first", loc.line, loc.column);
		const less = fieldOrderExpr(tupleField(makeTypedIdentResolved(aSym, null, loc), i, lctx, loc), tupleField(makeTypedIdentResolved(bSym, null, loc), i, lctx, loc), fieldType, "<", lctx, loc);
		buf.push(makeIf(less, makeBlock([makeReturn(makeBool(true, loc), loc)], loc), null, loc));
		const greater = fieldOrderExpr(tupleField(makeTypedIdentResolved(aSym, null, loc), i, lctx, loc), tupleField(makeTypedIdentResolved(bSym, null, loc), i, lctx, loc), fieldType, ">", lctx, loc);
		buf.push(makeIf(greater, makeBlock([makeReturn(makeBool(false, loc), loc)], loc), null, loc));
		i += 1;
	}
	buf.push(makeReturn(makeBool(whenEqual, loc), loc));
	const fn = makeFnDecl(tupleName + suffix, [aSym, bSym], [tupleName, tupleName], makeBlock(buf, loc), "", "boolean", loc);
	setHookParamType(fn, 0, t);
	setHookParamType(fn, 1, t);
	liftOp(fn, t, t, op, tupleName + suffix);
	pushHook(lctx, fn);
}

function generateTupleLt(tupleName: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	generateTupleOrder(tupleName, "Lt", AttachedOp.AttachedLt, false, t, lctx, loc);
}

function generateTupleLe(tupleName: string, t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	generateTupleOrder(tupleName, "Le", AttachedOp.AttachedLe, true, t, lctx, loc);
}

// ===== Standalone Array Lifecycle Hooks (reference parity: reference sequence op) =====

function generateArrayHook(hook: string, arrayType: Type, lctx: LiftCtx, loc: SourceLocation): void {
	const elemType = arrayType.typeReturn!;
	const isUnary = hook == "destroy" || hook == "wasMoved";
	const isTrace = walksCells(hook);
	const sym = requireOpByKey(isTrace ? createRef(arrayType) : arrayType, attachedOpOf(hook));
	const outerLift = beginHookLift(lctx);
	const buf = newBuf();
	const hookParamT = hook == "destroy" ? arrayType : createPtr(arrayType);
	const secondT = isTrace ? createPtr(voidType()) : arrayType;
	const s1 = liftSym(lctx, SymbolKind.Variable, isUnary || isTrace ? "self" : "dest", hookParamT);
	const s2 = isUnary ? s1 : liftSym(lctx, SymbolKind.Variable, isTrace ? "callback" : "src", secondT);

	if (hook == "destroy") {
		const selfNode = makeIdentResolved(s1, loc);
		selfNode.nodeType = arrayType;
		arrayOp(hook, elemType, selfNode, selfNode, lctx, buf, loc);
	} else if (hook == "wasMoved") {
		const d1 = makeHiddenDeref(makeIdentResolved(s1, loc), loc);
		d1.nodeType = arrayType;
		arrayOp(hook, elemType, d1, d1, lctx, buf, loc);
	} else if (hook == "copy") {
		const destNode = makeHiddenDeref(makeIdentResolved(s1, loc), loc);
		destNode.nodeType = arrayType;
		const srcNode = makeIdentResolved(s2, loc);
		srcNode.nodeType = arrayType;
		const selfCheck = makeIf(
			lctx.raiserBackend
				? makeBinary(clonePath(destNode, loc), "===", clonePath(srcNode, loc), loc)
				: makeBinary(
					makeMember(clonePath(destNode, loc), "p", loc),
					"===",
					makeMember(clonePath(srcNode, loc), "p", loc),
					loc
				),
			makeBlock([makeReturn(null as unknown as Node, loc)], loc),
			null as unknown as Node,
			loc
		);
		buf.items.push(selfCheck);
		arrayOp(hook, elemType, destNode, srcNode, lctx, buf, loc);
	} else if (isTrace) {
		const d1 = makeHiddenDeref(makeIdentResolved(s1, loc), loc);
		d1.nodeType = arrayType;
		arrayOp(hook, elemType, d1, makeIdentResolved(s2, loc), lctx, buf, loc);
	} else {
		const destNode = makeHiddenDeref(makeIdentResolved(s1, loc), loc);
		destNode.nodeType = arrayType;
		const srcNode = makeIdentResolved(s2, loc);
		srcNode.nodeType = arrayType;
		arrayOp(hook, elemType, destNode, srcNode, lctx, buf, loc);
	}

	const params = isUnary ? [s1] : [s1, s2];
	const paramTypes = isUnary ? [sym.name] : [sym.name, isTrace ? "void*" : sym.name];
	const fnNode = makeFnDecl(sym.name, params, paramTypes, makeBlock(buf.items, loc), "", "void", loc);
	const fnType = fnNode.nodeType!;
	fnType.typeChildren[0] = hookParamT;
	if (!isUnary) fnType.typeChildren[1] = secondT;
	sym.symbolType = fnType;
	sym.state = SymbolState.Checked;
	sym.declNode = fnNode;
	fnNode.resolvedSym = sym;
	endHookLift(lctx, outerLift, hook, sym, false);
	pushHook(lctx, fnNode);
}

function generateArrayHooks(lctx: LiftCtx, loc: SourceLocation): void {
	let ti = 0;
	let ci = 0;
	let wi = 0;
	let ri = 0;
	while (ti < lctx.refCellTraces.length || ci < lctx.refCellCustodies.length || ri < lctx.refCellReaches.length || wi < lctx.seqTypes.length) {
		if (ti < lctx.refCellTraces.length) {
			generateArrayHook("trace", lctx.refCellTraces[ti], lctx, loc);
			ti += 1;
			continue;
		}
		if (ci < lctx.refCellCustodies.length) {
			generateArrayHook("custody", lctx.refCellCustodies[ci], lctx, loc);
			ci += 1;
			continue;
		}
		if (ri < lctx.refCellReaches.length) {
			generateArrayHook("reach", lctx.refCellReaches[ri], lctx, loc);
			ri += 1;
			continue;
		}
		const arrT = lctx.seqTypes[wi];
		wi += 1;
		for (const hook of ["destroy", "copy", "sink", "wasMoved"]) generateArrayHook(hook, arrT, lctx, loc);
	}
}

// ===== Scan for Array Types =====

function registerRefCellTrace(arrT: Type, lctx: LiftCtx): void {
	const elem = arrayOpElement(arrT.typeReturn);
	if (elem == null || isUncountedElement(elem) || hasGenericParams(arrT) || !elemNeedsLoop(elem) || !isCyclicType(elem, lctx, createNameSet())) return;
	const canon = elem == arrT.typeReturn ? arrT : createArray(elem);
	const cell = createRef(canon);
	if (getOpByKey(cell, AttachedOp.AttachedTrace) != null) return;
	liftedOp(cell, AttachedOp.AttachedTrace, refArrayCellName(canon) + "Trace", null);
	lctx.refCellTraces.push(canon);
}

function registerRefCellCustody(arrT: Type, lctx: LiftCtx): void {
	const elem = arrayOpElement(arrT.typeReturn);
	if (elem == null || isUncountedElement(elem) || hasGenericParams(arrT) || !elemNeedsLoop(elem)) return;
	const canon = elem == arrT.typeReturn ? arrT : createArray(elem);
	if (!custodyAddsEdge(canon, lctx.cycles)) return;
	const cell = createRef(canon);
	if (getOpByKey(cell, AttachedOp.AttachedCustody) != null) return;
	liftedOp(cell, AttachedOp.AttachedCustody, refArrayCellName(canon) + "Custody", null);
	lctx.refCellCustodies.push(canon);
}

function registerRefCellReach(arrT: Type, lctx: LiftCtx): void {
	const elem = arrayOpElement(arrT.typeReturn);
	if (elem == null || isUncountedElement(elem) || hasGenericParams(arrT) || !elemNeedsLoop(elem) || !typeCarriesRef(elem)) return;
	const canon = elem == arrT.typeReturn ? arrT : createArray(elem);
	const cell = createRef(canon);
	if (getOpByKey(cell, AttachedOp.AttachedReach) != null) return;
	liftedOp(cell, AttachedOp.AttachedReach, refArrayCellName(canon) + "Reach", null);
	lctx.refCellReaches.push(canon);
}

function scanTypeForArrays(t: Type, lctx: LiftCtx): void {
	if (t == null || lctx.arraysScanned.has(t)) return;
	lctx.arraysScanned.add(t);
	if (t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array) {
		registerRefCellTrace(t.typeReturn, lctx);
		registerRefCellCustody(t.typeReturn, lctx);
		registerRefCellReach(t.typeReturn, lctx);
	}
	if (t.kind == TypeKind.Array) {
		if (t.typeReturn != null) registerArrayOps(t, lctx);
		return;
	}
	if (t.typeChildren != null) {
		for (const child of t.typeChildren) scanTypeForArrays(child, lctx);
	}
	if (t.typeReturn != null) scanTypeForArrays(t.typeReturn, lctx);
}

function scanRootForArrays(root: Type, lctx: LiftCtx): void {
	const epoch = instantiatedBodyCount();
	if (lctx.arraysScannedEpoch != epoch) {
		lctx.arraysScanned = new HashSet<Type>();
		lctx.arraysScannedEpoch = epoch;
	}
	scanTypeForArrays(root, lctx);
}

function scanStmtForArrayTypes(stmt: Node, lctx: LiftCtx): void {
	if (stmt == null) return;
	match (stmt.kind) {
		NodeKind.VariableDecl => {
			if (stmt.nodeType != null) scanRootForArrays(stmt.nodeType, lctx);
		},
		NodeKind.FunctionDecl => {
			if (stmt.nodeType != null) scanRootForArrays(stmt.nodeType, lctx);
			// Recurse into function body to find local array types
			const fd = stmt.data as FunctionDeclData;
			if (fd.fnBody != null) scanBlockForArrayTypes(fd.fnBody, lctx);
		},
		NodeKind.ExportDecl => {
			const ed = stmt.data as ExportDeclData;
			scanStmtForArrayTypes(ed.exportedDecl, lctx);
		},
		_ => {},
	};
}

// Recurse into blocks to find local variable declarations with array types.
// Intentional divergence from reference (which is demand-driven). Our
// architecture requires pre-registration of array hooks before codegen.
//
// Walks into control-flow constructs (while/if/for/try) — their bodies are
// BlockStmt but the OUTER statement isn't, so a flat BlockStmt-only check
// misses them. A loop-local `const xs: Foo[] = []` would otherwise skip
// hook registration → undefined ArrayDestroy at link.
function scanBlockForArrayTypes(block: Node, lctx: LiftCtx): void {
	if (block == null || block.kind != NodeKind.BlockStmt) return;
	const bd = block.data as BlockStmtData;
	for (const s of bd.statements) {
		scanCtrlFlowForArrayTypes(s, lctx);
	}
}

function scanCtrlFlowForArrayTypes(s: Node, lctx: LiftCtx): void {
	if (s == null) return;
	match (s.kind) {
		NodeKind.VariableDecl => {
			if (s.nodeType != null) scanRootForArrays(s.nodeType, lctx);
		},
		NodeKind.FunctionDecl => { scanStmtForArrayTypes(s, lctx); },
		NodeKind.BlockStmt => { scanBlockForArrayTypes(s, lctx); },
		NodeKind.WhileStmt => {
			const wd = s.data as WhileStmtData;
			scanBlockForArrayTypes(wd.whileBody, lctx);
		},
		NodeKind.DoWhileStmt => {
			const dd = s.data as DoWhileStmtData;
			scanBlockForArrayTypes(dd.doBody, lctx);
		},
		NodeKind.IfStmt => {
			const id = s.data as IfStmtData;
			scanBlockForArrayTypes(id.consequent, lctx);
			if (id.alternate != null) scanCtrlFlowForArrayTypes(id.alternate, lctx);
		},
		NodeKind.ForStmt => {
			const fd = s.data as ForStmtData;
			scanBlockForArrayTypes(fd.forBody, lctx);
		},
		NodeKind.ForOfStmt => {
			const fo = s.data as ForOfStmtData;
			scanBlockForArrayTypes(fo.forOfBody, lctx);
		},
		NodeKind.TryCatchStmt => {
			const td = s.data as TryCatchStmtData;
			scanBlockForArrayTypes(td.tryBody, lctx);
			if (td.catchBody != null) scanBlockForArrayTypes(td.catchBody, lctx);
			if (td.finallyBody != null) scanBlockForArrayTypes(td.finallyBody, lctx);
		},
		NodeKind.SwitchStmt => {
			const sd = s.data as SwitchStmtData;
			for (const c of sd.switchCases) {
				const cd = c.data as SwitchCaseData;
				for (const cs of cd.caseStmts) scanCtrlFlowForArrayTypes(cs, lctx);
			}
		},
		_ => {},
	};
}

// ===== Anonymous Struct Type Scanning =====

function scanTypeForOps(t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	while ((t.kind == TypeKind.Var || t.kind == TypeKind.Sink) && t.typeReturn != null) {
		t = t.typeReturn;
	}
	if (lctx.scannedTypes.has(t)) return;
	lctx.scannedTypes.add(t);
	if (t.kind == TypeKind.Function) {
		for (const pt of t.typeChildren) {
			if (pt != null) scanTypeForOps(pt, lctx, loc);
		}
	}
	liftTypeOps(t, lctx, loc);
}

function scanForAnonStructTypes(program: Node, lctx: LiftCtx): void {
	walkNode(program, (node: Node): Node => {
		if (node.nodeType != null) scanTypeForOps(node.nodeType, lctx, node.location);
		return node;
	});
}

function keepDistinctMarksCurrent(lctx: LiftCtx): void {
	const st = lctx.instantiation;
	if (st.freeOfDistinctArraysEpoch == instantiatedBodyCount()) return;
	st.freeOfDistinctArraysEpoch = instantiatedBodyCount();
	st.freeOfDistinctArrays = new HashSet<Type>();
}

interface DistinctWalk {
	seen: HashSet<Type>;
	order: Type[];
	reachesDistinctArray: boolean;
}

function hookedDistinctElement(t: Type | null, lctx: LiftCtx, walk: DistinctWalk): Type | null {
	if (t == null || walk.seen.has(t) || lctx.instantiation.freeOfDistinctArrays.has(t)) return null;
	if (lctx.hookFreeTypes.has(t)) {
		walk.reachesDistinctArray = true;
		return null;
	}
	walk.seen.add(t);
	walk.order.push(t);
	const elem = t.kind == TypeKind.Array ? t.typeReturn : null;
	if (elem != null && distinctBody(elem) != null) {
		walk.reachesDistinctArray = true;
		if (hasAnyUserHook(elem, lctx)) return elem;
	}
	for (const child of t.typeChildren) {
		const hit = hookedDistinctElement(child, lctx, walk);
		if (hit != null) return hit;
	}
	return hookedDistinctElement(t.typeReturn, lctx, walk);
}

function refuseArrayOfHookedDistinct(t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	if (lctx.jsBackend || lctx.checkerCtx == null) return;
	keepDistinctMarksCurrent(lctx);
	const walk: DistinctWalk = { seen: new HashSet<Type>(), order: [], reachesDistinctArray: false };
	const elem = hookedDistinctElement(t, lctx, walk);
	if (!walk.reachesDistinctArray) {
		for (const free of walk.order) lctx.instantiation.freeOfDistinctArrays.add(free);
	}
	if (elem == null) {
		for (const free of walk.order) lctx.hookFreeTypes.add(free);
	}
	if (elem == null || lctx.refusedArrayElems.has(elem)) return;
	lctx.refusedArrayElems.add(elem);
	addError(lctx.checkerCtx, "an array of the distinct type '" + elem.typeName + "' would never run its lifecycle hooks, because it is stored as an array of its base type: keep the values in a struct and make the array of those", loc.line, loc.column);
}

function liftTypeOps(t: Type, lctx: LiftCtx, loc: SourceLocation): void {
	if (hasGenericParams(t)) return;
	if (t.kind == TypeKind.GenericInstance) {
		const seen = peelTransparentInstance(t);
		if (seen != t) { liftTypeOps(seen, lctx, loc); return; }
	}
	const nullableRef = unwrapRefNullUnion(t);
	if (nullableRef != null) {
		liftTypeOps(nullableRef, lctx, loc);
		if (hookedDistinctLayer(nullableRef, "destroy", lctx) != null) ensureHooks(anonUnionCName(t), t, null as unknown as Type, t, false, lctx, loc);
		return;
	}
	refuseArrayOfHookedDistinct(t, lctx, loc);
		// Consumer path — emitTypeInfo=false so we don't duplicate TypeInfo
		// with the defining module's emission or codegen's ensureTypeInfoDef.
		if (t.kind == TypeKind.Struct && t.typeName != "" && hasTypeIdentity(t)) {
			ensureHooks(t.typeName, t, null as unknown as Type, t, false, lctx, loc);
		} else if (t.kind == TypeKind.Struct && t.typeName == ""
			&& t.typeNames.length > 0
			&& !t.typeFlags.has(TypeFlag.DuVariant)) {
			// Nameless anon structs: classify OWNS these now (msAnon_<hash> hooks) —
			// generate their defs here or the analyzer's destroy/copy calls become
			// undefined symbols. DU-variant payloads excluded (classify defers them
			// to the DU machinery; a stray unstamped copy just makes a dead def).
			ensureHooks(anonTypeName(t), t, null as unknown as Type, t, false, lctx, loc);
		} else if (t.kind == TypeKind.Ref && t.typeReturn != null
			&& t.typeReturn.kind == TypeKind.Struct
			&& isAnonTypeName(t.typeReturn.typeName)
			&& t.typeReturn.typeNames.length > 0) {
			ensureHooks(anonTypeName(t.typeReturn), t.typeReturn, t, t.typeReturn, false, lctx, loc);
		} else if (t.kind == TypeKind.Union && t.typeName != ""
			&& hasAsgnFlag(t)
			&& !isAllStringLiteralUnion(t)
			&& unwrapRefNullUnion(t) == null) {
			ensureHooks(t.typeName, t, null as unknown as Type, t, false, lctx, loc);
		} else if (distinctBody(t) != null && distinctHookName(t) != "") {
			ensureHooks(distinctHookName(t), t, null as unknown as Type, t, false, lctx, loc);
		} else if (t.kind == TypeKind.Ref && t.typeReturn != null
			&& t.typeReturn.kind == TypeKind.Struct && t.typeReturn.typeName != "") {
			// Monomorphized class/interface: unwrap Ref, pass Ref as refType for HiddenDeref.
			ensureHooks(t.typeReturn.typeName, t.typeReturn, t, t.typeReturn, false, lctx, loc);
		} else if (t.kind == TypeKind.GenericInstance) {
			// Generic struct/class instance — unwrap to concrete Struct body with mangled
			// typeName so hook signatures match codegen's struct emission (types.ms:582-620).
			const unwrapped = unwrapGenericInstance(t);
			if (unwrapped.mangledName != "") {
				ensureHooks(unwrapped.mangledName, unwrapped.body, null as unknown as Type, t, false, lctx, loc);
			}
		} else if (t.kind == TypeKind.Ref && t.typeReturn != null
			&& t.typeReturn.kind == TypeKind.GenericInstance) {
			// Ref<GenericInstance> — class/interface of generic (e.g. Ref<Map<K,V>>).
			const unwrapped = unwrapGenericInstance(t.typeReturn);
			if (unwrapped.mangledName != "") {
				ensureHooks(unwrapped.mangledName, unwrapped.body, t, t.typeReturn, false, lctx, loc);
			}
		}
		// Array element hooks for any array used anywhere, including expression
		// position (literals, call args, returns). The decl-only scanStmtForArrayTypes
		// misses those, leaving a boxed T[]'s per-type <Name>ArrayDestroy walker
		// unemitted → undefined symbol once codegen references it.
		if (t.kind == TypeKind.Array
			|| (t.kind == TypeKind.Ref && t.typeReturn != null
				&& t.typeReturn.kind == TypeKind.Array)) {
			scanRootForArrays(t, lctx);
		}
		// A bare tuple local (reassigned or dropped) needs the same named hooks, but
		// fillBody only emits them for tuples that appear as a struct field — pre-register
		// here so classify.ms's msTuple_<hash>{Destroy,Sink} reference isn't undefined.
		if (t.kind == TypeKind.Tuple) {
			ensureTupleHooks(tupleTypeName(t), t, lctx, loc);
		}
		if (t.kind == TypeKind.SizedArray) {
			ensureSizedArrayHooks(t, lctx, loc);
		}
		if (t.kind == TypeKind.Union && t.typeName == "") {
			ensureAnonUnionHooks(t, lctx, loc);
		}
}

// ===== Process Declarations =====

// Look up the declared type's sym and dispatch to `ensureHooks`. Pulled out of
// processDecl's match arms so all three decl kinds share one resolve+dispatch.
function namesAnotherType(sym: Symbol, objType: Type, typeName: string): boolean {
	return sym.symbolKind == SymbolKind.TypeAlias
		&& sym.symbolType.kind != TypeKind.Ref
		&& objType.typeName != ""
		&& objType.typeName != typeName;
}

function declNameForError(node: Node): string {
	if (node.kind == NodeKind.ClassDecl) return (node.data as ClassDeclData).className;
	if (node.kind == NodeKind.TypeAliasDecl) return (node.data as TypeAliasDeclData).aliasName;
	return (node.data as InterfaceDeclData).interfaceName;
}

function ensureDeclaredHooks(sym: Symbol | null, node: Node, lctx: LiftCtx): void {
	if (lctx.checkerCtx == null) return;
	if (sym == null) {
		if (node.nodeType == null || node.nodeType.typeFlags.has(TypeFlag.Spelled)) return;
		throw new Error(`internal: ${node.kind as number} declaration '${declNameForError(node)}' at ${node.location.line}:${node.location.column} reached hook generation without a symbol`);
	}
	if (sym.symbolType == null || sym.instantiatedFrom != null) return;
	const objType = unwrapRef(sym.symbolType);
	if (objType == null) return;
	if (sym.symbolKind == SymbolKind.TypeAlias && sym.symbolType.kind == TypeKind.Ref) return;
	if (namesAnotherType(sym, objType, sym.name)) return;
	if (unwrapRefNullUnion(objType) != null) return;
	const refType = (sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Actor || sym.symbolKind == SymbolKind.Interface)
		? sym.symbolType
		: null as unknown as Type;
	ensureHooks(sym.name, objType, refType, objType, true, lctx, node.location);
}

function processDecl(stmt: Node, lctx: LiftCtx): void {
	match (stmt.kind) {
		NodeKind.InterfaceDecl | NodeKind.StructDecl => {
			ensureDeclaredHooks(stmt.resolvedSym, stmt, lctx);
		},
		NodeKind.ClassDecl => {
			ensureDeclaredHooks(stmt.resolvedSym, stmt, lctx);
		},
		NodeKind.TypeAliasDecl => {
			ensureDeclaredHooks(stmt.resolvedSym, stmt, lctx);
		},
		NodeKind.ExportDecl => {
			const ed = stmt.data as ExportDeclData;
			processDecl(ed.exportedDecl, lctx);
		},
		_ => {},
	};
}

// ===== Main Entry Point =====

function newLiftCtx(ctx: TransformContext, jsBackend: boolean): LiftCtx {
	return {
		checkerCtx: ctx.checkerCtx,
		instantiation: ctx.checkerCtx != null ? instantiationOf(ctx.checkerCtx) : new InstantiationState(),
		tempCounter: ctx.tempCounter,
		generated: createNameSet(),
		trivial: createNameSet(),
		generating: createNameSet(),
		helperOps: new HashMap<string, Symbol>(),
		collector: [],
		cycles: createCycleCaches(ctx.cycles.ownedCycles),
		chains: createCycleCaches(true),
		seqTypes: [],
		refCellTraces: [],
		refCellCustodies: [],
		refCellReaches: [],
		scannedTypes: new HashSet<Type>(),
		arraysScanned: new HashSet<Type>(),
		arraysScannedEpoch: -1,
		refusedArrayElems: new HashSet<Type>(),
		hookFreeTypes: new HashSet<Type>(),
		jsBackend: jsBackend,
		raiserBackend: ctx.raiserBackend,
		callsUnavailableCopy: false,
		dropOwner: null,
		pendingReaches: new HashMap<string, Symbol>(),
		reachedWhilePending: createNameSet(),
	};
}

// Comparison operators operatorLower routed to generated functions: tuple ordering and
// payload-union ==. reference parity: reference core:1980 (<=), :1989 (<) for tuples.
function tupleCompareOp(suffix: string): AttachedOp {
	return match (suffix) {
		"Lt" => AttachedOp.AttachedLt,
		_ => AttachedOp.AttachedLe,
	};
}

function liftComparisons(ctx: TransformContext, lctx: LiftCtx, loc: SourceLocation): void {
	for (const pending of ctx.pendingTupleOps) {
		for (const op of pending.ops) {
			if (!claimEq(pending.tupleType, tupleCompareOp(op), lctx)) {
				continue;
			}
			match (op) {
				"Lt" => { generateTupleLt(pending.tupleName, pending.tupleType, lctx, loc); },
				"Le" => { generateTupleLe(pending.tupleName, pending.tupleType, lctx, loc); },
				_ => {},
			};
		}
	}
	for (const unionType of ctx.pendingUnionEqs) {
		ensureUnionEq(unionType, lctx, loc);
	}
}

export function liftDestructors(program: Node, ctx: TransformContext, withHooks: boolean): Node {
	if (ctx.checkerCtx == null) return program;

	const pd = program.data as ProgramData;
	const lctx = newLiftCtx(ctx, !withHooks);

	if (withHooks) {
		for (const stmt of pd.programStmts) {
			processDecl(stmt, lctx);
		}

		// Scan for anonymous struct types (from ObjectLiterals with no declaration).
		// These have typeName like "__anon..." set by the checker but no InterfaceDecl.
		scanForAnonStructTypes(program, lctx);

		// Scan for standalone array type usage
		for (const stmt of pd.programStmts) {
			scanStmtForArrayTypes(stmt, lctx);
		}

		const defaultLoc = makeLoc(0, 0);
		generateArrayHooks(lctx, defaultLoc);
	}
	liftComparisons(ctx, lctx, makeLoc(0, 0));


	for (const decl of lctx.collector) {
		pd.programStmts.push(decl);
	}

	return program;
}

// ===== Tests =====

function liftWithChecker(input: string): Node {
	resetHookSyms();
	const pr = parseInput(input);
	if (!pr.ok) return null as unknown as Node;
	const checkerCtx = checkProgram(pr.value);
	const ctx = checkedCtx(checkerCtx);
	return liftDestructors(pr.value, ctx, true);
}


// Count generated lifecycle hook functions (5 base + optional trace)
function generatedFnCount(input: string): number {
	const prog = liftWithChecker(input);
	const pd = prog.data as ProgramData;
	let count = 0;
	for (const stmt of pd.programStmts) {
		if (stmt.kind == NodeKind.FunctionDecl) {
			const d = stmt.data as FunctionDeclData;
			if (d.fnName.endsWith("Destroy")
				|| d.fnName.endsWith("Copy")
				|| d.fnName.endsWith("Sink")
				|| d.fnName.endsWith("WasMoved")
				|| d.fnName.endsWith("Dup")
				|| d.fnName.endsWith("Trace")) {
				count += 1;
			}
		}
	}
	return count;
}

// Run the full lower→lift pipeline so a union `==` in the source drives on-demand Eq generation.
function liftWithCompare(input: string): Node {
	resetHookSyms();
	const pr = parseInput(input);
	if (!pr.ok) return null as unknown as Node;
	const checkerCtx = checkProgram(pr.value);
	const ctx = checkedCtx(checkerCtx);
	const lowered = lowerOperators(pr.value, ctx);
	return liftDestructors(lowered, ctx, true);
}

test "a payload union compared with == gets one generated Eq on C" {
	const src = "type NamedU = int32 | string; function same(a: NamedU, b: NamedU): boolean { return a == b; }";
	assert hasGeneratedFnIn(liftWithCompare(src), "Eq");
}

test "a struct compared with == gets no generated Eq: the std equality compares its fields" {
	const src = "struct Point { x: int32; y: int32; } function same(a: Point, b: Point): boolean { return a == b; }";
	assert !hasGeneratedFnIn(liftWithCompare(src), "PointEq");
}

function hasGeneratedFnIn(prog: Node, fnSuffix: string): boolean {
	const pd = prog.data as ProgramData;
	for (const stmt of pd.programStmts) {
		if (stmt.kind == NodeKind.FunctionDecl) {
			const d = stmt.data as FunctionDeclData;
			if (d.fnName.endsWith(fnSuffix)) return true;
		}
	}
	return false;
}

// Check if a specific named function was generated
function hasGeneratedFn(input: string, fnSuffix: string): boolean {
	return hasGeneratedFnIn(liftWithChecker(input), fnSuffix);
}

function declaresTypeInfo(input: string, typeName: string): boolean {
	const prog = liftWithChecker(input);
	const pd = prog.data as ProgramData;
	for (const stmt of pd.programStmts) {
		if (stmt.kind == NodeKind.VariableDecl) {
			const d = stmt.data as VariableDeclData;
			if (d.declName == typeName + "TypeInfo") return true;
		}
	}
	return false;
}

test "the lifter declares no TypeInfo for an interface with a managed field" { assert !declaresTypeInfo("interface Token { value: string; }", "Token"); }

test "the lifter declares no TypeInfo for a primitive-only interface" { assert !declaresTypeInfo("interface Point { x: number; y: number; }", "Point"); }

test "the lifter declares no TypeInfo for a primitive-only struct" { assert !declaresTypeInfo("struct Point { x: number; y: number; }", "Point"); }

test "an alias spelling of an anonymous object type does not claim the structural type's hooks" { assert generatedFnCount("type Named = { name: string }; function f(a: Named[]): number { return a.length; } const xs: Named[] = [{ name: \"a\" }];") > 0; }

test "an anonymous object type used through two aliases gets one hook set" { assert generatedFnCount("type A = { name: string }; type B = { name: string }; const a: A = { name: \"x\" }; const b: B = { name: \"y\" }; const xs: A[] = [a]; const ys: B[] = [b];") == generatedFnCount("type A = { name: string }; const a: A = { name: \"x\" }; const xs: A[] = [a];"); }

test "primitive-only no hooks" { assert generatedFnCount("interface Point { x: number; y: number; }") == 0; }

test "string field generates 5 hooks" { assert generatedFnCount("interface Token { value: string; }") == 5; }

// canFormAcycle(Ref<Array<number>>) = false — no path back through number elements,
// so Data gets no _trace (destroy/copy/sink/wasMoved/dup only)
test "array field generates 5 hooks" { assert generatedFnCount("interface Data { items: number[]; }") == 5; }

// Ref<A> with acyclic pointee A{name:string} cannot be part of a cycle → no _trace on B
test "nested interface generates 10 hooks" { assert generatedFnCount("interface A { name: string; } interface B { a: A; }") == 10; }

test "no duplicates" { assert generatedFnCount("interface A { name: string; } interface B { a1: A; a2: A; }") == 10; }

// self-referential interface CAN form a cycle → keeps _trace (6th hook)
test "self-ref interface generates 6 hooks" { assert generatedFnCount("interface Node { value: number; next: Node | null; }") == 6; }

test "self-ref interface has trace" { assert hasGeneratedFn("interface Node { value: number; next: Node | null; }", "NodeTrace"); }

test "exported interface" { assert generatedFnCount("export interface Token { value: string; }") == 5; }

test "no interfaces passthrough" { assert generatedFnCount("const x = 1;") == 0; }
// =trace: Function fields are cyclic (closures capture refs)
test "trace NOT generated for flat string" { assert !hasGeneratedFn("interface Token { value: string; }", "TokenTrace"); }
// Inheritance: child with own hookable field + base both generate hooks
test "inheritance generates parent hooks" {
	const src = "interface Base { name: string; } class Child extends Base { extra: string; }";
	assert hasGeneratedFn(src, "BaseDestroy");
}
// All 5 core hooks present for a hookable type
test "all core hooks generated" {
	const src = "interface Wrap { data: string; }";
	assert hasGeneratedFn(src, "Destroy");
	assert hasGeneratedFn(src, "Copy");
	assert hasGeneratedFn(src, "Sink");
	assert hasGeneratedFn(src, "WasMoved");
	assert hasGeneratedFn(src, "Dup");
}

// Auto-generated == is lifted on-demand — only for value structs actually compared.
test "eq NOT generated for uncompared struct" {
	assert !hasGeneratedFn("struct Point { x: number; y: number; }", "PointEq");
}

test "eq NOT generated for interface" {
	assert !hasGeneratedFn("interface Token { value: string; }", "TokenEq");
}

test "eq NOT generated for class" {
	assert !hasGeneratedFn("class Obj { x: number; }", "ObjEq");
}

// Self-assign guard operand shape: both class (Ref) and value (Var<T>) hooks
// compare the raw param pointers — no ident auto-deref either way.
function copyGuardOperandKind(input: string, copyFnName: string): NodeKind {
	const prog = liftWithChecker(input);
	const pd = prog.data as ProgramData;
	for (const stmt of pd.programStmts) {
		if (stmt.kind != NodeKind.FunctionDecl) continue;
		const d = stmt.data as FunctionDeclData;
		if (d.fnName != copyFnName) continue;
		const body = d.fnBody.data as BlockStmtData;
		const guard = body.statements[0].data as IfStmtData;
		const cond = guard.condition.data as BinaryExprData;
		return cond.left.kind;
	}
	return NodeKind.FunctionDecl;
}

test "class copy guard compares param idents not param slots" {
	assert copyGuardOperandKind("interface Wrap { data: string; }", "WrapCopy") == NodeKind.Identifier;
}

test "value copy guard compares param pointers" {
	assert copyGuardOperandKind("struct SWrap { data: string; }", "SWrapCopy") == NodeKind.Identifier;
}

test "the parameters of a lifted hook are minted with an owner ordinal" {
	const prog = liftWithChecker("interface Wrap { data: string; }");
	let checked = 0;
	for (const stmt of (prog.data as ProgramData).programStmts) {
		if (stmt.kind != NodeKind.FunctionDecl || !(stmt.data as FunctionDeclData).fnName.endsWith("Destroy")) continue;
		assert stmt.paramSyms != null && stmt.paramSyms[0].item > 0;
		checked += 1;
	}
	assert checked == 1;
}

test "a lifted symbol cannot be minted without a checker context" {
	const lctx = newLiftCtx(createTransformContext(), false);
	let refused = "";
	try {
		liftSym(lctx, SymbolKind.Variable, "self", null);
	} catch (e) {
		refused = e.message;
	}
	assert refused.contains("self");
}

interface CheckedSource {
	program: Node;
	checker: CheckerContext;
}

function checkSource(input: string): CheckedSource {
	resetHookSyms();
	const pr = parseInput(input);
	if (!pr.ok) throw new Error(`test source does not parse: ${input}`);
	return { program: pr.value, checker: checkProgram(pr.value) };
}

function liftRefusals(src: CheckedSource): string {
	liftDestructors(src.program, checkedCtx(src.checker), true);
	let all = "";
	for (const e of src.checker.errors) all += e.message + "\n";
	return all;
}

function localTypeOf(program: Node, name: string): Type {
	const found: Type[] = [];
	walkNode(program, (node: Node): Node => {
		if (node.kind == NodeKind.VariableDecl && (node.data as VariableDeclData).declName == name && node.nodeType != null) found.push(node.nodeType!);
		return node;
	});
	if (found.length == 0) throw new Error(`no local '${name}'`);
	return found[0];
}

const HOOKED_FD_BOX = "type Fd = distinct int32;\nfunction onDestroy(this x: Fd): void { }\nstruct Box<T> { items: T[]; }\n";

test "two instances of one generic are checked apart: the one holding an array of a hooked distinct type is refused" {
	const src = checkSource(HOOKED_FD_BOX + "function run(): void { const plain: Box<int32> = { items: [] }; const held: Box<Fd> = { items: [] }; }");
	assert liftRefusals(src).contains("an array of the distinct type 'Fd'");
}

test "a type walked free of distinct arrays is marked once and not walked again" {
	const src = checkSource(HOOKED_FD_BOX + "function run(): void { const plain: Box<int32> = { items: [] }; }");
	assert !liftRefusals(src).contains("distinct type");
	const walk: DistinctWalk = { seen: new HashSet<Type>(), order: [], reachesDistinctArray: false };
	assert hookedDistinctElement(localTypeOf(src.program, "plain"), newLiftCtx(checkedCtx(src.checker), false), walk) == null;
	assert walk.order.length == 0;
}
