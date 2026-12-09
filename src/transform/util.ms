// Transform Utilities — node-building helpers for AST transforms
// Each helper wraps createNode with the correct NodeKind and data shape.

import { Node, NodeKind, NodeFlag, ForStmtData, ArrayAccessData, DeclKind, SourceLocation, createNode, makeLoc, Symbol, AttachedOp, BlockStmtData, VariableDeclData, IdentifierData, BinaryExprData, UpdateExprData, UnaryExprData, NumberLiteralData, IfStmtData, WhileStmtData, TryCatchStmtData, DoWhileStmtData, SwitchStmtData, SwitchCaseData, ArrayLiteralData, Type, TypeKind, SymbolKind, CallExprData, MemberExprData, ExprStmtData, TypeAssertionData, HiddenStdConvData, noFieldDecorators, BuiltinKind, isEmptyBlock } from "../ast/node";
import { makeSymbol, setFlag, hasFlag, SymbolFlag } from "../checker/symbol";
import { stdSymbol } from "../checker/context";
import { canFormAcycle } from "./cycles";
import { isAtomicRef, literalBase, isOrdinalEnum, createFunction, createStruct, createArray, createPtr, numberType, int32Type, charType, stringType, booleanType, voidType, nullType, noneType, getSysType, isResult, getResultOkType, getResultErrType, isStringLike, setRepr, spelled, isAffineAwaitable, createClosureType, createVar, unwrapRefNullUnion, literalUnionBase, distinctBody, isNumeric, peelTransparentInstance, peelToRepr } from "../checker/types";
import { TransformContext, freshTempSym, mintSym, NameSet, nameSetAdd } from "./context";
import { requireOpByKey } from "../codegen/c/types";
import { forEachChild } from "../ast/visitor";
import { isFloatKind } from "./numKinds";
import { peelStdConv, isRoutineNode } from "../ast/shape";
import { isAssignOp } from "../ast/operators";
import { mangleQualified, mangleModuleName, buildModuleNameRoots } from "../codegen/c/names";
import { IdentCache, getIdentId, createIdentCache } from "../checker/idents";
import { syntheticToken, makeNumber, makeIntNumber, makeString, makeBool } from "../checker/literalNodes";
export { syntheticToken, makeNumber, makeIntNumber, makeString, makeBool } from "../checker/literalNodes";

// Value type needing typed-sized future allocation (msFutureCreateInline) and
// typed inline read (msWaitForStruct). Includes msString (16 bytes > sizeof(void*)).
// Lives here — not in builtinLower or promiseLower — because three sibling modules
// (builtinLower, promiseLower, asyncBridge) all need it; keeping it in any one of
// them creates a circular import with the others.
//
// Related but distinct: see `isValueLayoutType` below — narrower predicate
// used by actor msg-kind dispatch.
export function isStructLikeType(t: Type | null): boolean {
	if (t == null) return false;
	return t.kind == TypeKind.Struct || t.kind == TypeKind.GenericInstance
		|| t.kind == TypeKind.Tuple || t.kind == TypeKind.String;
}

// Single source of truth for "this discriminant may become a real C switch" —
// C requires an integer controlling expression (Number is double, NOT valid).
// Shared by matchLower and switchLower so the two dispatches never drift.
export function isCSwitchableType(t: Type | null): boolean {
	if (t == null) return false;
	const k = t.kind;
	return k == TypeKind.Enum || k == TypeKind.Int8 || k == TypeKind.Int16
		|| k == TypeKind.Int32 || k == TypeKind.Int64 || k == TypeKind.Uint8
		|| k == TypeKind.Uint16 || k == TypeKind.Uint32 || k == TypeKind.Uint64;
}

// Future storage contract (PARALOCK Amendment F) — single source of truth for
// EVERY writer (asyncBridge completion/stepper/resume, lowerPromiseSpawn) and
// reader (awaitLower). Exactly one of these holds per type:
//   inlineInFuture → 16-byte typed slot (msFutureCreateInline / msSpawnInto)
//   boxedInFuture  → heap box in the void* slot (msSinkBoxStruct / msUnboxStruct)
//   refInFuture    → a counted reference in the void* slot
//   neither        → primitive bits in the void* slot
// A writer/reader pair disagreeing on this = silent garbage or UAF; do not
// branch on layout anywhere else. A closure is a two-word value, so it is boxed,
// and so is a union C holds as a tagged struct: neither a nullable reference nor
// a union of literals, which C holds as their base type.
export function futureRepr(t: Type | null): Type | null {
	const body = distinctBody(t);
	return body != null ? futureRepr(body) : t;
}

// The Raiser holds every value in its future as the value itself: no inline slot, no box, no owner.
export function inlineInFuture(raw: Type | null, raiser: boolean): boolean {
	const t = futureRepr(raw);
	return !raiser && t != null && literalBase(t).kind == TypeKind.String;
}

export function boxedInFuture(raw: Type | null, raiser: boolean): boolean {
	const t = futureRepr(raw);
	if (t == null || raiser) return false;
	return t.kind == TypeKind.Array || t.kind == TypeKind.Function || (isStructLikeType(t) && t.kind != TypeKind.String)
		|| (t.kind == TypeKind.Union && unwrapRefNullUnion(t) == null && literalUnionBase(t) == null);
}

export function refInFuture(raw: Type | null, raiser: boolean): boolean {
	return !raiser && futureHeldRef(raw) != null;
}

// The reference a future's slot holds for a class or a class-or-null: both are one counted
// reference in the slot, so both are owned and both read by copy.
export function futureHeldRef(raw: Type | null): Type | null {
	const t = futureRepr(raw);
	if (t == null) return null;
	if (t.kind == TypeKind.Ref) return t;
	const held = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
	return held != null && held.kind == TypeKind.Ref ? held : null;
}

// The future holds a value that has a destructor: the async writer makes it the
// value's owner and every reader that may not be the last one copies it out.
export function ownedInFuture(t: Type | null, raiser: boolean): boolean {
	return inlineInFuture(t, raiser) || boxedInFuture(t, raiser) || refInFuture(t, raiser);
}

// This await is the only reader the future can have, so it may take the value
// instead of copying it: the future was made by this very call (an async function,
// an actor CALL's reply), or it is a spawn handle, which R2 lets be awaited once.
export function isSoleFutureRead(e: Node | null): boolean {
	if (e == null) return false;
	if (isAffineAwaitable(e.nodeType)) return true;
	if (e.kind != NodeKind.CallExpr) return false;
	const callee = (e.data as CallExprData).callee;
	const sym = e.resolvedSym != null ? e.resolvedSym : callee.resolvedSym;
	if (sym != null && (hasFlag(sym, SymbolFlag.Async) || (sym.declNode != null && sym.declNode.flags.has(NodeFlag.WasAsync)))) return true;
	return isActorCall(e);
}

export function isActorCall(e: Node): boolean {
	if (e.kind != NodeKind.CallExpr) return false;
	const callee = (e.data as CallExprData).callee;
	if (callee.kind != NodeKind.MemberExpr) return false;
	let recv = (callee.data as MemberExprData).object.nodeType;
	if (recv != null && recv.kind == TypeKind.Ref && recv.typeReturn != null) recv = recv.typeReturn;
	return recv != null && recv.sym != null && recv.sym.symbolKind == SymbolKind.Actor;
}

// A read of an owning future that may not be its last: bind from the value's own
// location (the slot, or the box it points at), so the binding copies through the
// type's hook and the future keeps its value for the next reader.
export function makeFutureCopyRead(fut: Node, t: Type, raiser: boolean, loc: SourceLocation): Node {
	const at = makeCall(runtimeRef(boxedInFuture(t, raiser) ? "msFutureBoxAt" : "msFutureValueAt", loc), [fut], loc);
	at.nodeType = createPtr(voidType());
	// Var<T> is T's address in C for every T, a handle's slot included.
	const slot = makeHiddenDeref(makeHiddenStdConv(at, createVar(t), loc), loc);
	slot.nodeType = t;
	return slot;
}

// share(dst, fut): copies an owning future's value into the slot at `dst`, for a
// runtime combinator that collects values out of futures other code may also read.
// The builtin pass runs after lambda lifting, so the routine is a generated
// top-level function (collected here, appended by lowerBuiltins) passed as a
// closure without an environment.
let _shareFnDecls: Node[] = [];

export function generatedFnCount(): number {
	return _shareFnDecls.length;
}

export function addGeneratedFn(decl: Node): void {
	_shareFnDecls.push(decl);
}

export function takeValueShareFns(): Node[] {
	const out = _shareFnDecls;
	_shareFnDecls = [];
	return out;
}

export function makeValueShareFn(t: Type, ctx: TransformContext, loc: SourceLocation): Node {
	const voidPtrType = createPtr(voidType());
	const sym = mintSym(ctx, SymbolKind.Function, "$share" + _shareFnDecls.length.toString(), null);
	const dstSym = mintSym(ctx, SymbolKind.Parameter, "dst", voidPtrType);
	const futSym = mintSym(ctx, SymbolKind.Parameter, "fut", voidPtrType);
	const stmts: Node[] = [];
	if (ownedInFuture(t, ctx.raiserBackend)) {
		const slot = makeHiddenDeref(makeHiddenStdConv(makeTypedIdentResolved(dstSym, voidPtrType, loc), createVar(t), loc), loc);
		slot.nodeType = t;
		const copy = makeFutureCopyRead(makeTypedIdentResolved(futSym, voidPtrType, loc), t, ctx.raiserBackend, loc);
		stmts.push(makeExprStmt(makeAssign(slot, copy, loc), loc));
	}
	const fnNode = makeFnDecl(sym.name, [dstSym, futSym], ["Ptr<void>", "Ptr<void>"], makeBlock(stmts, loc), "", "void", loc);
	fnNode.nodeType = createFunction([voidPtrType, voidPtrType], ["dst", "fut"], voidType());
	sym.symbolType = fnNode.nodeType;
	fnNode.resolvedSym = sym;
	_shareFnDecls.push(fnNode);
	const pair = makeObjectLiteral(["fn", "env"], [makeTypedIdentResolved(sym, fnNode.nodeType, loc), makeNull(loc)], loc);
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	pair.nodeType = createClosureType([voidPtrType, voidPtrType], ["dst", "fut"], voidType());
	return pair;
}

export function makeLocalDecl(sym: Symbol, init: Node, t: Type, loc: SourceLocation): Node {
	const decl = makeVarDecl(sym.name, init, DeclKind.Const, loc);
	decl.nodeType = t;
	decl.resolvedSym = sym;
	return decl;
}

// The statements of a future's value-drop routine: take whatever the slot still
// holds into a local, and the local's scope exit runs the value's own destructor.
// A reader that took the value left the slot empty.
export function makeValueDropStmts(t: Type, futSym: Symbol, ctx: TransformContext, loc: SourceLocation): Node[] {
	const voidPtrType = createPtr(voidType());
	const stmts: Node[] = [];
	if (boxedInFuture(t, ctx.raiserBackend)) {
		const rawSym = mintSym(ctx, SymbolKind.Variable, "$raw", voidPtrType);
		const take = makeCall(runtimeRef("msFutureTakeRaw", loc), [makeTypedIdentResolved(futSym, voidPtrType, loc)], loc);
		take.nodeType = voidPtrType;
		stmts.push(makeLocalDecl(rawSym, take, voidPtrType, loc));
		const unbox = makeCall(runtimeRef("msUnboxStruct", loc), [makeTypedIdentResolved(rawSym, voidPtrType, loc)], loc);
		unbox.nodeType = t;
		const held = makeBinary(makeTypedIdentResolved(rawSym, voidPtrType, loc), "!=", makeNull(loc), loc);
		held.nodeType = booleanType();
		const droppedSym = mintSym(ctx, SymbolKind.Variable, "$dropped", t);
		stmts.push(makeIf(held, makeBlock([makeLocalDecl(droppedSym, unbox, t, loc)], loc), null, loc));
	} else {
		const take = makeCall(runtimeRef(inlineInFuture(t, ctx.raiserBackend) ? "msFutureTakeStringRaw" : "msFutureTakeRaw", loc), [makeTypedIdentResolved(futSym, voidPtrType, loc)], loc);
		take.nodeType = t;
		const droppedSym = mintSym(ctx, SymbolKind.Variable, "$dropped", t);
		stmts.push(makeLocalDecl(droppedSym, take, t, loc));
	}
	return stmts;
}

// drop(fut) for a future of `t` that generated code completes, as a
// closure without an environment over a generated top-level function (the builtin
// pass runs after lambda lifting). A result the future does not own (a number)
// gets the empty closure, which the runtime reads as "nothing to drop".
export function makeFutureDropClosure(t: Type | null, ctx: TransformContext, loc: SourceLocation): Node {
	const voidPtrType = createPtr(voidType());
	const closureType = createClosureType([voidPtrType], ["fut"], voidType());
	const pair = (fnValue: Node): Node => {
		const lit = makeObjectLiteral(["fn", "env"], [fnValue, makeNull(loc)], loc);
		lit.flags = lit.flags.incl(NodeFlag.Closure);
		lit.nodeType = closureType;
		return lit;
	};
	if (t == null || !ownedInFuture(t, ctx.raiserBackend)) return pair(makeNull(loc));
	const sym = mintSym(ctx, SymbolKind.Function, "$drop" + _shareFnDecls.length.toString(), null);
	const futSym = mintSym(ctx, SymbolKind.Parameter, "fut", voidPtrType);
	const fnNode = makeFnDecl(sym.name, [futSym], ["Ptr<void>"], makeBlock(makeValueDropStmts(t, futSym, ctx, loc), loc), "", "void", loc);
	fnNode.nodeType = createFunction([voidPtrType], ["fut"], voidType());
	sym.symbolType = fnNode.nodeType;
	fnNode.resolvedSym = sym;
	_shareFnDecls.push(fnNode);
	return pair(makeTypedIdentResolved(sym, fnNode.nodeType, loc));
}

// The future traces the value it owns when the value can close a cycle back to it (NIM-REF
// AN-20): a counted reference, or a closure in its box. The runtime sets the trace only on a
// future that took the drop, so the statement follows the one that sets the drop.
export function makeValueTraceStmt(fut: Node, t: Type | null, ctx: TransformContext, loc: SourceLocation): Node | null {
	if (t == null || !ownedInFuture(t, ctx.raiserBackend)) return null;
	const repr = futureHeldRef(t) ?? futureRepr(t)!;
	let proc = "";
	if (refInFuture(t, ctx.raiserBackend) && !isAtomicRef(repr) && !(repr.sym != null && repr.sym.symbolKind == SymbolKind.Actor) && canFormAcycle(repr, ctx.cyclicCache, ctx.acyclicCache)) {
		proc = "msFutureValueTracedAsRef";
	} else if (repr.kind == TypeKind.Function && canFormAcycle(repr, ctx.cyclicCache, ctx.acyclicCache)) {
		proc = "msFutureValueTracedAsClosure";
	}
	if (proc == "") return null;
	return makeExprStmt(makeCall(runtimeRef(proc, loc), [fut], loc), loc);
}

export function makeOwnsValueCheck(fut: Node, loc: SourceLocation): Node {
	const call = makeCall(runtimeRef("msFutureOwnsValue", loc), [fut], loc);
	call.nodeType = booleanType();
	return call;
}

function isNarrowIntFuture(raw: Type | null): boolean {
	const t = futureRepr(raw);
	if (t == null) return false;
	const k = literalBase(t).kind;
	return k == TypeKind.Int8 || k == TypeKind.Int16 || k == TypeKind.Uint8 || k == TypeKind.Uint16;
}

// The value in the slot read at its own width, as an expression; a failed future raises and yields the zero.
function makeFutureSlotCopy(fut: () => Node, t: Type, loc: SourceLocation): Node {
	const at = makeCall(runtimeRef("msFutureValueAt", loc), [fut()], loc);
	at.nodeType = createPtr(voidType());
	const slot = makeHiddenDeref(makeHiddenStdConv(at, createVar(t), loc), loc);
	slot.nodeType = t;
	const failed = makeCall(runtimeRef("msFutureCheckErr", loc), [fut()], loc);
	failed.nodeType = booleanType();
	const read = makeConditional(failed, makeDefaultValue(t, loc), slot, loc);
	read.nodeType = t;
	return read;
}

// The read of a finished future for a reader that is not the copy of an owning future: the typed
// routine for the value, or the slot's raw bits taken out of the future. `waits` reads through
// msWaitFor, which also runs the callbacks queued behind the await; otherwise the raw read is
// msFutureRead, and a value the future does not own is copied so a second read finds it.
export function makeFutureTakeRead(fut: () => Node, t: Type, waits: boolean, raiser: boolean, loc: SourceLocation): Node {
	const readFn = typedFutureReadFn(t);
	if (readFn != "") {
		if (!raiser && isNarrowIntFuture(t)) return makeFutureSlotCopy(fut, t, loc);
		const typed = makeCall(runtimeRef(readFn, loc), [fut()], loc);
		typed.nodeType = t;
		return typed;
	}
	if (!waits && !ownedInFuture(t, raiser) && !raiser) return makeFutureSlotCopy(fut, t, loc);
	const raw = makeCall(runtimeRef(waits ? "msWaitFor" : "msFutureRead", loc), [fut()], loc);
	raw.nodeType = createPtr(voidType());
	return unboxVoidPtrToTyped(raw, t, raiser, loc);
}

// msPromiseRead<T>: the value of a finished promise. An owning future keeps its value and is
// copied from; any other read goes through makeFutureTakeRead.
export function makeFutureRead(fut: () => Node, t: Type, raiser: boolean, loc: SourceLocation): Node {
	const take = makeFutureTakeRead(fut, t, false, raiser, loc);
	if (!ownedInFuture(t, raiser)) return take;
	const copy = makeFutureCopyRead(fut(), t, raiser, loc);
	const read = makeConditional(makeOwnsValueCheck(fut(), loc), copy, take, loc);
	read.nodeType = t;
	return read;
}

// Value-layout types — passed by-value or via NRVO out-param, NOT as void*.
// Actor msg-kind dispatch routes these through the box/unbox path.
//
// Distinct from `isStructLikeType`: excludes String (dedicated msg kind) and
// inspects GI body so Promise<T> / Array<T> (ref-shaped bodies) don't get
// boxed at the actor boundary — merging the two predicates re-introduces
// Bug B Item 2.
export function isValueLayoutType(t: Type | null): boolean {
	if (t == null) return false;
	if (t.kind == TypeKind.Tuple || t.kind == TypeKind.Struct) return true;
	if (t.kind == TypeKind.GenericInstance && t.typeReturn != null) {
		const body = t.typeReturn;
		if (body.kind == TypeKind.Union || body.kind == TypeKind.Tuple || body.kind == TypeKind.Struct) return true;
	}
	return false;
}

// Primitive unbox helper name for a value-bearing void* (result of msWaitFor /
// msAwaitGroupResult / msAwaitSlotResult / msFutureRead). Returns "" when
// the type isn't a boxed primitive — caller dispatches to msUnboxStruct or
// passthrough based on storage shape.
export function unboxFnNameForType(raw: Type | null): string {
	const t = futureRepr(raw);
	if (t == null) return "";
	return match (literalBase(t).kind) {
		TypeKind.Number | TypeKind.Float64 | TypeKind.Float32 => "msUnboxDouble",
		TypeKind.Boolean => "msUnboxBool",
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32
			| TypeKind.Enum | TypeKind.Module => "msUnboxInt32",
		TypeKind.Int64 | TypeKind.Uint64 => "msUnboxInt64",
		TypeKind.String => "msUnboxString",
		_ => "",
	};
}

// Typed future readers — msFutureReadT reads the typed inline value from
// the future struct (msFuture_T.value). All futures use typed inline
// storage; no boxed path exists.
export function typedFutureReadFn(raw: Type | null): string {
	const t = futureRepr(raw);
	if (t == null) return "";
	return match (literalBase(t).kind) {
		TypeKind.Number | TypeKind.Float64 | TypeKind.Float32 => "msFutureReadDouble",
		TypeKind.Boolean => "msFutureReadBool",
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Enum | TypeKind.Module => "msFutureReadInt32",
		TypeKind.Int64 | TypeKind.Uint64 => "msFutureReadInt64",
		TypeKind.String => "msFutureReadString",
		_ => "",
	};
}

// Shared classifier for ALL "void* -> typed value" call sites
// (awaitLower.makeUnboxCall, asyncBridge's spawn-result reads). Centralizes the 4-tier dispatch so
// adding a new TypeKind only requires editing one place — previously three
// drifted copies caused Bug B (Array missing in awaitLower only).
//
// Tiers (matches spawnLower.boxForType / actor dispatch):
//   primitive       → msUnbox<T>(voidPtr)        (bits stored in void* slot)
//   struct-like     → msUnboxStruct(voidPtr)     (cast+deref+free — heap-boxed)
//   pointer-shape   → voidPtr unchanged           (Ref/Ptr — already void*)
//   void            → voidPtr unchanged           (no value to extract)
export function unboxVoidPtrToTyped(voidPtrExpr: Node, innerType: Type | null, raiser: boolean, loc: SourceLocation): Node {
	if (innerType == null || innerType.kind == TypeKind.Void) return voidPtrExpr;
	const fn = unboxFnNameForType(innerType);
	if (fn != "") {
		const c = makeCall(runtimeRef(fn, loc), [voidPtrExpr], loc);
		c.nodeType = innerType;
		return c;
	}
	// Heap-boxed via msSinkBoxStruct → cast+deref+free shell.
	if (boxedInFuture(innerType, raiser) || innerType.kind == TypeKind.String) {
		const call = makeCall(runtimeRef("msUnboxStruct", loc), [voidPtrExpr], loc);
		call.nodeType = innerType;
		return call;
	}
	// Pointer-shape (Ref/Ptr): spawnLower returns these unboxed —
	// the void* IS the pointer. C handles implicit conversion at assignment.
	return voidPtrExpr;
}

// ===== Naming Conventions =====

// Canonical name for auto-generated enum-to-string function (e.g., "Color_toString").
// Used by enumToStringLower (generation), builtinLower + debugLower (call site rewriting).
export function callBuiltinKind(call: Node): BuiltinKind {
	if (call.resolvedSym != null && call.resolvedSym.builtinKind != BuiltinKind.None) return call.resolvedSym.builtinKind;
	const callee = (call.data as CallExprData).callee;
	return callee.resolvedSym != null ? callee.resolvedSym.builtinKind : BuiltinKind.None;
}

export function receiverKind(t: Type | null): TypeKind {
	let cur = t;
	let hops = 0;
	while (cur != null && cur.typeReturn != null && hops < 8
			&& (cur.kind == TypeKind.Sink || cur.kind == TypeKind.Lent || cur.kind == TypeKind.Ref || cur.kind == TypeKind.Ptr)) {
		cur = cur.typeReturn;
		hops += 1;
	}
	return cur == null ? TypeKind.Unknown : cur.kind;
}


// Synthetic per-type helpers (struct dump) are declared once per
// requesting module. Two modules may declare the same type name: C keeps the
// copies apart with static linkage per translation unit, but the JS bundle is
// one flat scope where the later declaration silently replaces the earlier one
// (measured: `enum Kind {Alpha,Beta}` in a.ms printed b.ms's member names).
// The type's declaring module is what tells them apart — the same qualifier
// every module-level proc already carries. Definition and every call site
// derive the name from the same Type, so they agree by construction; a type
// without a declaring symbol (synthetic, test-only) keeps the bare name.
export function typeHelperName(t: Type, bare: string): string {
	if (t != null && t.sym != null && t.sym.modulePath != "") {
		return mangleQualified(bare, mangleModuleName(buildModuleNameRoots(), t.sym.modulePath));
	}
	return bare;
}

export function enumToStringSym(ctx: TransformContext, t: Type): Symbol {
	if (ctx.checkerCtx == null || t.typeName == "") throw new Error(`internal: toString of enum '${t.typeName}' requested without a checker context`);
	if (!ctx.jsBackend) return requireOpByKey(t, AttachedOp.AttachedToString);
	for (const c of ctx.jsEnumToStrings) {
		if (c.enumType == t || (c.enumType.sym != null && c.enumType.sym == t.sym)) return c.fnSym;
	}
	const fnSym = mintSym(ctx, SymbolKind.Function, t.typeName + "_toString", createFunction([t], ["v"], stringType()));
	ctx.jsEnumToStrings.push({ enumType: t, fnSym });
	return fnSym;
}
export function declaredEnums(program: Node): Type[] {
	const found: Type[] = [];
	walkEnumDecls(program, found);
	return found;
}

function walkEnumDecls(node: Node, found: Type[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.EnumDecl) {
		const sym = node.resolvedSym;
		if (sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Enum) {
			throw new Error(`internal: an enum declaration reached lowering without its symbol`);
		}
		found.push(sym.symbolType);
		return;
	}
	forEachChild(node, (c: Node): void => { walkEnumDecls(c, found); });
}

// ===== Literal Builders =====

export function makeIdent(identName: string, loc: SourceLocation): Node {
	return createNode(NodeKind.Identifier, { name: identName }, syntheticToken(loc));
}

// Typed variant: creates an identifier with a known Type (for synthetic temps)
export function makeTypedIdent(identName: string, t: Type | null, loc: SourceLocation): Node {
	const n = createNode(NodeKind.Identifier, { name: identName }, syntheticToken(loc));
	if (t != null) { n.nodeType = t; }
	return n;
}

// Decisive variant: creates an identifier already linked to a symbol
export function makeIdentResolved(sym: Symbol, loc: SourceLocation): Node {
	const n = createNode(NodeKind.Identifier, { name: sym.name }, syntheticToken(loc));
	n.resolvedSym = sym;
	n.nodeType = sym.symbolType;
	return n;
}

let _runtimeSyms: HashMap<string, Symbol> = new HashMap<string, Symbol>();
let _compilerFuncs: HashMap<string, Symbol> = new HashMap<string, Symbol>();
let _runtimeIdentCache: IdentCache | null = null;
let _runtimeProcsSealed = false;

export function sealRuntimeProcs(sealed: boolean): void {
	_runtimeProcsSealed = sealed;
}

export function bindCompilerFuncs(declared: HashMap<string, Symbol>, identCache: IdentCache): void {
	_compilerFuncs = declared;
	if (_runtimeIdentCache == identCache) return;
	_runtimeIdentCache = identCache;
	_runtimeSyms = new HashMap<string, Symbol>();
}

export function runtimeProcSym(procName: string): Symbol {
	const declared = _compilerFuncs.get(procName);
	if (declared != null) return declared;
	throw new Error(`internal: system module needs '${procName}'`);
}

export function generatedProcSym(procName: string): Symbol {
	const existing = _runtimeSyms.get(procName);
	if (existing != null) return existing;
	if (_runtimeProcsSealed) throw new Error(`internal: generated proc '${procName}' first requested while C modules are emitted in parallel`);
	const sym = makeSymbol(procName, SymbolKind.Function, null, false);
	setFlag(sym, SymbolFlag.ImportC);
	setFlag(sym, SymbolFlag.CompilerProc);
	if (_runtimeIdentCache != null) sym.nameId = getIdentId(_runtimeIdentCache, procName);
	_runtimeSyms.set(procName, sym);
	return sym;
}

export function generatedRef(procName: string, loc: SourceLocation): Node {
	return makeTypedIdentResolved(generatedProcSym(procName), null, loc);
}

// A reference to a JS global spelled through `globalThis`, which the JS emitter
// never lets a user binding take, so no binding in scope can capture it.
export function jsGlobalRef(globalName: string, loc: SourceLocation): Node {
	const sym = generatedProcSym(`globalThis.${globalName}`);
	sym.nativeName = sym.name;
	return makeTypedIdentResolved(sym, null, loc);
}

export type CompilerFuncScope = { funcs: HashMap<string, Symbol>, syms: HashMap<string, Symbol>, cache: IdentCache | null };

export function enterCompilerFuncs(declared: HashMap<string, Symbol>, identCache: IdentCache): CompilerFuncScope {
	const saved: CompilerFuncScope = { funcs: _compilerFuncs, syms: _runtimeSyms, cache: _runtimeIdentCache };
	bindCompilerFuncs(declared, identCache);
	return saved;
}

export function leaveCompilerFuncs(saved: CompilerFuncScope): void {
	_compilerFuncs = saved.funcs;
	_runtimeSyms = saved.syms;
	_runtimeIdentCache = saved.cache;
}

export function compilerFuncSym(procName: string): Symbol | null {
	return _compilerFuncs.get(procName);
}

// Reads only the symbol, so emission on any thread may ask it.
export function isRuntimeProcSym(sym: Readonly<Symbol | null>, procName: string): boolean {
	return sym != null && hasFlag(sym, SymbolFlag.CompilerProc) && (sym.nativeName != "" ? sym.nativeName : sym.name) == procName;
}

export function isRuntimeProcCall(node: Node, procName: string): boolean {
	return node.kind == NodeKind.CallExpr && isRuntimeProcSym(node.resolvedSym, procName);
}

export function runtimeRef(procName: string, loc: SourceLocation): Node {
	return makeTypedIdentResolved(runtimeProcSym(procName), null, loc);
}

export function attachedOpSym(name: string, op: AttachedOp): Symbol {
	const sym = runtimeProcSym(name);
	if (op == AttachedOp.AttachedDestructor) {
		if (hasFlag(sym, SymbolFlag.WasMovedOp)) throw new Error(`internal: runtime routine '${name}' is asked for as a destroy operation and is a wasMoved operation`);
		setFlag(sym, SymbolFlag.DestroyOp);
	} else if (op == AttachedOp.AttachedWasMoved) {
		if (hasFlag(sym, SymbolFlag.DestroyOp)) throw new Error(`internal: runtime routine '${name}' is asked for as a wasMoved operation and is a destroy operation`);
		setFlag(sym, SymbolFlag.WasMovedOp);
	}
	return sym;
}


export function cloneIdent(node: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.Identifier, { name: (node.data as IdentifierData).name }, syntheticToken(loc));
	n.resolvedSym = node.resolvedSym;
	n.nodeType = node.nodeType;
	return n;
}

export function makeTypedIdentResolved(sym: Symbol, t: Type | null, loc: SourceLocation): Node {
	const n = createNode(NodeKind.Identifier, { name: sym.name }, syntheticToken(loc));
	n.resolvedSym = sym;
	n.nodeType = t != null ? t : sym.symbolType;
	return n;
}

export function makeNull(loc: SourceLocation): Node {
	const n = createNode(NodeKind.NullLiteral, { nullPlaceholder: true }, syntheticToken(loc));
	n.nodeType = nullType();
	return n;
}

export function isActorHandle(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Int64 && t.sym != null && t.sym.symbolKind == SymbolKind.Actor;
}

export function makeAbsent(t: Type | null, loc: SourceLocation): Node {
	if (!isActorHandle(t)) return makeNull(loc);
	const zero = makeNumber(0, loc);
	zero.nodeType = t;
	return zero;
}

// Reference parity (resetLoc): produce type-appropriate default/zero value.
// Primitives → 0, booleans → false, refs/closures → null, strings → "".
// Used by async/generator transforms to initialize state vars correctly.
export function makeDefaultValue(t: Type | null, loc: SourceLocation): Node {
	if (t == null) return makeNull(loc);
	const peeled = literalBase(distinctBody(t) ?? t);
	if (peeled != t) {
		const zero = makeDefaultValue(peeled, loc);
		if (zero.kind != NodeKind.NullLiteral) zero.nodeType = t;
		return zero;
	}
	const k = t.kind;
	if ((k == TypeKind.Enum && isOrdinalEnum(t)) || k == TypeKind.Char) {
		const n = makeNumber(0, loc);
		n.nodeType = t;
		return n;
	}
	if (k == TypeKind.Set) {
		const repr = setRepr(t);
		if (repr != null) return makeDefaultValue(repr, loc);
	}
	if (k == TypeKind.Array || k == TypeKind.SizedArray) {
		const elements: Node[] = [];
		if (k == TypeKind.SizedArray) {
			for (let i = 0; i < t.typeValue; i += 1) elements.push(makeDefaultValue(t.typeReturn, loc));
		}
		const lit = createNode(NodeKind.ArrayLiteral, { elements } as ArrayLiteralData, syntheticToken(loc));
		lit.nodeType = t;
		return lit;
	}
	// Numeric types → 0
	if (k == TypeKind.Number || k == TypeKind.Float64 || k == TypeKind.Float32
		|| k == TypeKind.Int8 || k == TypeKind.Int16 || k == TypeKind.Int32 || k == TypeKind.Int64
		|| k == TypeKind.Char || k == TypeKind.Uint8 || k == TypeKind.Uint16 || k == TypeKind.Uint32 || k == TypeKind.Uint64) {
		const n = makeNumber(0, loc);
		n.nodeType = t;
		return n;
	}
	if (k == TypeKind.Enum) {
		const zero = makeNumber(0, loc);
		zero.nodeType = t;
		return zero;
	}
	if (k == TypeKind.Module) {
		const unit = makeNumber(0, loc);
		unit.nodeType = getSysType(TypeKind.Uint8);
		return unit;
	}
	// Boolean → false
	if (k == TypeKind.Boolean) {
		return makeBool(false, loc);
	}
	// String → ""
	if (k == TypeKind.String) {
		return makeString("", loc);
	}
	// Everything else (refs, closures, interfaces) → null
	return makeNull(loc);
}

export function resultPlaceholder(t: Type | null, loc: SourceLocation): Node {
	if (t == null) return makeNull(loc);
	const base = literalBase(t);
	const scalar = isNumeric(base) || base.kind == TypeKind.Boolean || base.kind == TypeKind.Enum;
	return base == t && !scalar ? makeNull(loc) : makeDefaultValue(base, loc);
}


// ===== Statement Builders =====

export function makeBlock(stmts: Node[], loc: SourceLocation): Node {
	return createNode(NodeKind.BlockStmt, { statements: stmts }, syntheticToken(loc));
}

export function makeVarDecl(varName: string, init: Node, declKind: DeclKind, loc: SourceLocation): Node {
	const n = createNode(NodeKind.VariableDecl, { declName: varName, declType: "", initializer: init, declKind, nameLocation: loc }, syntheticToken(loc));
	if (init != null && init.nodeType != null) {
		n.nodeType = init.nodeType;
	}
	return n;
}

const _takenOverDecls = new HashMap<Symbol, Node>();

// A declaration that replaces a dropped one is noted for its symbol and the symbol is left alone: its back-pointer names the checked declaration, which the checked tree, the macro VM and the diagnostics still read after the lowered tree is gone. A lowered unit pairs the symbol with the declaration that holds it now.
export function takeOverDecl(decl: Node | null, sym: Symbol | null): void {
	if (decl != null && sym != null && sym.declNode != null) _takenOverDecls.set(sym, decl);
}

export function takenOverDecl(sym: Symbol): Node | null {
	return _takenOverDecls.get(sym) ?? null;
}

export function resetTakenOverDecls(): void {
	_takenOverDecls.clear();
}

export function makeExprStmt(exprNode: Node, loc: SourceLocation): Node {
	return createNode(NodeKind.ExprStmt, { expr: exprNode }, syntheticToken(loc));
}

export function counterType(ctx: TransformContext): Type {
	return ctx.jsBackend || ctx.raiserBackend ? int32Type() : getSysType(TypeKind.Int64);
}

export function makeCounterStep(counter: Symbol, t: Type, loc: SourceLocation): Node {
	const target = makeIdentResolved(counter, loc);
	target.nodeType = t;
	const current = makeIdentResolved(counter, loc);
	current.nodeType = t;
	const next = makeBinary(current, "+", makeNumber(1, loc), loc);
	next.flags = next.flags.incl(NodeFlag.NoOverflowCheck);
	return makeExprStmt(makeAssign(target, next, loc), loc);
}

export function markBoundedCounterStep(sym: Symbol, test: Node, body: Node[], step: Node): void {
	if (sym.symbolType == null || sym.symbolType.kind != TypeKind.Int32 || test.kind != NodeKind.BinaryExpr) return;
	const t = test.data as BinaryExprData;
	if (t.operator != "<" || !namesSymbol(t.left, sym) || !fitsInt32(t.right) || writesSymbol(t.right, sym)) return;
	for (const stmt of body) {
		if (writesSymbol(stmt, sym)) return;
	}
	if (step.kind == NodeKind.UpdateExpr) {
		const u = step.data as UpdateExprData;
		if (u.updateOp == "++" && namesSymbol(u.updateArg, sym)) step.flags = step.flags.incl(NodeFlag.NoOverflowCheck);
		return;
	}
	if (step.kind != NodeKind.BinaryExpr) return;
	const assign = step.data as BinaryExprData;
	if (!namesSymbol(assign.left, sym)) return;
	if (assign.operator == "+=" && isOne(assign.right)) {
		step.flags = step.flags.incl(NodeFlag.NoOverflowCheck);
	} else if (assign.operator == "=" && assign.right.kind == NodeKind.BinaryExpr) {
		const sum = assign.right.data as BinaryExprData;
		if (sum.operator == "+" && namesSymbol(sum.left, sym) && isOne(sum.right)) assign.right.flags = assign.right.flags.incl(NodeFlag.NoOverflowCheck);
	}
}

type CounterRange = { sym: Symbol, lo: int64, hi: int64 };
type Interval = { lo: int64, hi: int64 };

// `sym + plus <= view` (its length when ofLength); `reach` is the offset the guard's own checked sum added to sym, so sym + reach fits sym's type
type WithinLength = { sym: Symbol | null, view: Symbol, ofLength: boolean, plus: int64, reach: int64, sameWidth: boolean };
type AtLeast = { sym: Symbol, floor: int64 };
type AtMost = { sym: Symbol, ceil: int64 };
type GuardFacts = { within: WithinLength[], atLeast: AtLeast[], atMost: AtMost[] };
// sym + [lo, hi]; a constant has sym null and kind TypeKind.Void
type Linear = { sym: Symbol | null, kind: TypeKind, lo: int64, hi: int64 };
type Bound = { sym: Symbol, ofLength: boolean, kind: TypeKind };
type Proof = { ranges: CounterRange[], facts: GuardFacts, consts: HashMap<Symbol, Node> | null, routine: Node | null, wide: boolean };

const maxOffset: int64 = 2147483647;
const maxConstant: int64 = 9007199254740991;
const castCeiling: int64 = 4611686018427387904;

// `wide` lets a proof drop the check of an Int64 sum; the JS lowering has no plain Int64 add to leave behind, so only native passes it
export function markCounterProofs(program: Node, wide: boolean): Node {
	markProven(program, { ranges: [], facts: noFacts(), consts: new HashMap<Symbol, Node>(), routine: null, wide });
	return program;
}

function markProven(node: Node, p: Proof): void {
	if (node == null) return;
	if (isRoutineNode(node)) {
		forEachChild(node, (c: Node): void => markProven(c, { ranges: [], facts: noFacts(), consts: p.consts, routine: node, wide: p.wide }));
		return;
	}
	if (node.kind == NodeKind.ForStmt) {
		const d = node.data as ForStmtData;
		markProven(d.forInit, p);
		markProven(d.forCondition, p);
		markProven(d.forUpdate, p);
		const r = literalCounterRange(d);
		const inside: Proof = r == null ? p : { ranges: [...p.ranges, r], facts: p.facts, consts: p.consts, routine: p.routine, wide: p.wide };
		const body = withCondition(inside, d.forCondition, true, d.forBody);
		markProven(d.forBody, markLoopStep(d, body) ? withCounterFloor(body, d) : body);
		return;
	}
	if (node.kind == NodeKind.WhileStmt) {
		const d = node.data as WhileStmtData;
		markProven(d.whileCondition, p);
		markProven(d.whileBody, withCondition(p, d.whileCondition, true, d.whileBody));
		return;
	}
	if (node.kind == NodeKind.IfStmt) {
		const d = node.data as IfStmtData;
		markProven(d.condition, p);
		markProven(d.consequent, withCondition(p, d.condition, true, d.consequent));
		if (d.alternate != null) markProven(d.alternate, withCondition(p, d.condition, false, d.alternate));
		return;
	}
	if (node.kind == NodeKind.BinaryExpr && ((node.data as BinaryExprData).operator == "&&" || (node.data as BinaryExprData).operator == "||")) {
		const d = node.data as BinaryExprData;
		markProven(d.left, p);
		markProven(d.right, withCondition(p, d.left, d.operator == "&&", d.right));
		return;
	}
	if (node.kind == NodeKind.BlockStmt) {
		let facts = p.facts;
		for (const stmt of (node.data as BlockStmtData).statements) {
			markOwnStep(stmt, { ranges: p.ranges, facts, consts: p.consts, routine: p.routine, wide: p.wide });
			facts = factsSurviving(facts, stmt);
			markProven(stmt, { ranges: p.ranges, facts, consts: p.consts, routine: p.routine, wide: p.wide });
			facts = withGuardFacts(facts, stmt, p);
		}
		return;
	}
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) {
		const v = node.data as VariableDeclData;
		if (v.declKind == DeclKind.Const && v.initializer != null) p.consts!.set(node.resolvedSym, v.initializer);
	}
	forEachChild(node, (c: Node): void => markProven(c, p));
	if (p.ranges.length == 0 && !hasFacts(p.facts)) return;
	if (node.kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		const arr = sizedArrayType(d.array);
		const at = arr == null ? null : intervalOf(d.index, p.ranges);
		if (arr != null && at != null && at.lo >= 0 && at.hi < arr.typeValue) node.flags = node.flags.incl(NodeFlag.InBounds);
		else if (spanIndexProven(d, p)) node.flags = node.flags.incl(NodeFlag.InBounds).incl(NodeFlag.NoOverflowCheck);
	} else if (node.kind == NodeKind.BinaryExpr && ((isInt32(node.nodeType) && intervalOf(node, p.ranges) != null) || sumProven(node, p))) {
		node.flags = node.flags.incl(NodeFlag.NoOverflowCheck);
	} else if ((node.kind == NodeKind.TypeAssertion || node.kind == NodeKind.HiddenStdConv) && castProven(node, p)) {
		node.flags = node.flags.incl(NodeFlag.NoOverflowCheck);
	}
}

function noFacts(): GuardFacts {
	return { within: [], atLeast: [], atMost: [] };
}

function hasFacts(facts: GuardFacts): boolean {
	return facts.within.length != 0 || facts.atLeast.length != 0 || facts.atMost.length != 0;
}

function factsSurviving(facts: GuardFacts, stmt: Node): GuardFacts {
	if (!hasFacts(facts)) return facts;
	return {
		within: facts.within.filter((f: WithinLength): boolean => !writesSymbol(stmt, f.view) && (f.sym == null || !writesSymbol(stmt, f.sym))),
		atLeast: facts.atLeast.filter((f: AtLeast): boolean => !writesSymbol(stmt, f.sym)),
		atMost: facts.atMost.filter((f: AtMost): boolean => !writesSymbol(stmt, f.sym)),
	};
}

// A scope that is not a block keeps only the facts it never writes: no statement order puts its reads before its writes, and a loop body reruns.
function withCondition(p: Proof, cond: Node | null, truthy: boolean, scope: Node | null): Proof {
	const found = noFacts();
	if (cond != null) holdFacts(cond, truthy, p, found);
	const kept = cond == null ? found : stableFacts(factsSurviving(found, cond), p);
	const before = cond == null ? p.facts : factsSurviving(p.facts, cond);
	const merged: GuardFacts = !hasFacts(kept) ? before : { within: [...before.within, ...kept.within], atLeast: [...before.atLeast, ...kept.atLeast], atMost: [...before.atMost, ...kept.atMost] };
	const facts: GuardFacts = scope == null || scope.kind == NodeKind.BlockStmt ? merged : factsSurviving(merged, scope);
	return facts == p.facts ? p : { ranges: p.ranges, facts, consts: p.consts, routine: p.routine, wide: p.wide };
}

function stableFacts(facts: GuardFacts, p: Proof): GuardFacts {
	const routine = p.routine;
	const stable = (sym: Symbol | null): boolean => sym == null || (routine != null && !hasFlag(sym, SymbolFlag.Global) && declaredIn(routine, sym) && !writtenOutOfSight(routine, sym));
	return {
		within: facts.within.filter((f: WithinLength): boolean => stable(f.sym) && stable(f.view)),
		atLeast: facts.atLeast.filter((f: AtLeast): boolean => stable(f.sym)),
		atMost: facts.atMost.filter((f: AtMost): boolean => stable(f.sym)),
	};
}

function spanIndexProven(d: ArrayAccessData, p: Proof): boolean {
	if (p.facts.within.length == 0 || d.array.kind != NodeKind.Identifier || d.array.resolvedSym == null || !isSpanTyped(d.array)) return false;
	const at = linearOf(d.index, p);
	if (at == null) return false;
	const view = d.array.resolvedSym;
	const below = at.sym == null ? at.lo >= 0 : floorAtLeast(at.sym, -at.lo, p);
	return below && p.facts.within.some((f: WithinLength): boolean => f.ofLength && f.sym == at.sym && f.view == view && at.hi <= f.plus - 1);
}

function sumProven(node: Node, p: Proof): boolean {
	const kind = signedKind(node.nodeType);
	if (kind == TypeKind.Void || (kind == TypeKind.Int64 && !p.wide)) return false;
	const sum = linearOf(node, p);
	if (sum == null) return differenceProven(node, kind, p);
	return sum.kind == kind && sumFits(sum, p);
}

function differenceProven(node: Node, kind: TypeKind, p: Proof): boolean {
	const n = peelStdConv(node);
	if (n.kind != NodeKind.BinaryExpr || (n.data as BinaryExprData).operator != "-") return false;
	const d = n.data as BinaryExprData;
	const a = linearOf(d.left, p);
	const b = linearOf(d.right, p);
	if (a == null || b == null || a.kind != kind || signedKind(d.right.nodeType) == TypeKind.Void || a.lo != a.hi || b.lo != b.hi) return false;
	const aSym = a.sym;
	const bSym = b.sym;
	if (aSym == null || bSym == null || isFloatKind(b.kind) || !floorAtLeast(bSym, -b.lo, p)) return false;
	return p.facts.within.some((f: WithinLength): boolean => !f.ofLength && f.sym == bSym && f.view == aSym && f.plus >= b.lo - a.lo);
}

function markOwnStep(stmt: Node, p: Proof): void {
	if (stmt.kind != NodeKind.ExprStmt) return;
	markStep((stmt.data as ExprStmtData).expr, p);
}

function markStep(step: Node, p: Proof): boolean {
	if (!hasFacts(p.facts)) return false;
	const sum = stepSum(step);
	if (sum == null || (sum.kind != TypeKind.Int32 && !p.wide) || !sumFits(sum, p)) return false;
	step.flags = step.flags.incl(NodeFlag.NoOverflowCheck);
	return true;
}

function markLoopStep(d: ForStmtData, body: Proof): boolean {
	if (d.forUpdate == null || d.forBody == null) return false;
	const sum = stepSum(d.forUpdate);
	if (sum == null || sum.lo < 1) return false;
	return markStep(d.forUpdate, { ranges: body.ranges, facts: factsSurviving(body.facts, d.forBody), consts: body.consts, routine: body.routine, wide: body.wide });
}

function withCounterFloor(body: Proof, d: ForStmtData): Proof {
	if (d.forInit == null || d.forInit.kind != NodeKind.VariableDecl || d.forInit.resolvedSym == null || d.forBody == null) return body;
	const decl = d.forInit.data as VariableDeclData;
	const sym = d.forInit.resolvedSym;
	const start = decl.initializer == null ? null : linearOf(decl.initializer, body);
	if (start == null || start.sym != null || start.lo != start.hi || signedKind(sym.symbolType) == TypeKind.Void || writesSymbol(d.forBody, sym)) return body;
	if (d.forCondition != null && writesSymbol(d.forCondition, sym)) return body;
	const floor = stableFacts({ within: [], atLeast: [{ sym, floor: start.lo }], atMost: [] }, body);
	if (floor.atLeast.length == 0) return body;
	return { ranges: body.ranges, facts: { within: body.facts.within, atLeast: [...body.facts.atLeast, ...floor.atLeast], atMost: body.facts.atMost }, consts: body.consts, routine: body.routine, wide: body.wide };
}

function floorAtLeast(sym: Symbol, min: int64, p: Proof): boolean {
	if (p.facts.atLeast.some((f: AtLeast): boolean => f.sym == sym && f.floor >= min)) return true;
	return p.facts.within.some((w: WithinLength): boolean => {
		const x = w.sym;
		return !w.ofLength && w.view == sym && x != null && x != sym && p.facts.atLeast.some((f: AtLeast): boolean => f.sym == x && f.floor + w.plus >= min);
	});
}

function stepSum(step: Node): Linear | null {
	let target: Node | null = null;
	let by: int64 = 0;
	if (step.kind == NodeKind.UpdateExpr) {
		const u = step.data as UpdateExprData;
		if (u.updateOp != "++" && u.updateOp != "--") return null;
		target = u.updateArg;
		by = u.updateOp == "++" ? 1 : -1;
	} else if (step.kind == NodeKind.BinaryExpr) {
		const b = step.data as BinaryExprData;
		if (b.operator != "+=" && b.operator != "-=") return null;
		const amount = intervalOf(b.right, []);
		if (amount == null || amount.lo != amount.hi || amount.lo > maxOffset || amount.lo < -maxOffset) return null;
		target = b.left;
		by = b.operator == "+=" ? amount.lo : -amount.lo;
	}
	if (target == null || target.kind != NodeKind.Identifier || target.resolvedSym == null) return null;
	const kind = signedKind(target.nodeType);
	return kind == TypeKind.Void ? null : { sym: target.resolvedSym, kind, lo: by, hi: by };
}

function sumFits(sum: Linear, p: Proof): boolean {
	const sym = sum.sym;
	if (sym == null) return false;
	const upper = sum.hi <= 0
		|| p.facts.within.some((f: WithinLength): boolean => f.sym == sym && sum.hi <= (f.sameWidth ? f.plus : min64(f.plus, f.reach)))
		|| p.facts.atMost.some((f: AtMost): boolean => f.sym == sym && f.ceil + sum.hi <= kindMax(sum.kind));
	const lower = sum.lo >= 0 || floorAtLeast(sym, kindMin(sum.kind) - sum.lo, p);
	return upper && lower;
}

function min64(a: int64, b: int64): int64 {
	return a < b ? a : b;
}

// Int64 is bounded at +-2^62 so that a fact's offset plus a sum's offset cannot overflow the proof's own int64 arithmetic.
function signedKind(t: Type | null): TypeKind {
	const r = peelToRepr(t);
	return r != null && (r.kind == TypeKind.Int32 || r.kind == TypeKind.Int64) ? r.kind : TypeKind.Void;
}

function kindMax(kind: TypeKind): int64 {
	return kind == TypeKind.Int32 ? 2147483647 : 4611686018427387904;
}

function kindMin(kind: TypeKind): int64 {
	return kind == TypeKind.Int32 ? -2147483648 : -4611686018427387904;
}

function isSpanTyped(node: Node): boolean {
	if (node.nodeType == null) return false;
	return peelTransparentInstance(node.nodeType).kind == TypeKind.Span;
}

function linearOf(node: Node, p: Proof): Linear | null {
	const n = peelStdConv(node);
	const known = intervalOf(n, p.ranges);
	if (known != null) return known.lo < -maxConstant || known.hi > maxConstant ? null : { sym: null, kind: TypeKind.Void, lo: known.lo, hi: known.hi };
	if (n.kind == NodeKind.Identifier) {
		const sym = n.resolvedSym;
		const r = peelToRepr(n.nodeType);
		if (sym == null || r == null) return null;
		if (isFloatKind(r.kind)) return { sym, kind: r.kind, lo: 0, hi: 0 };
		const kind = signedKind(n.nodeType);
		if (kind == TypeKind.Void) return null;
		const init = p.consts!.has(sym) ? p.consts!.get(sym)! : null;
		const value = init == null ? null : linearOf(init, p);
		return value != null && value.sym == null ? value : { sym, kind, lo: 0, hi: 0 };
	}
	const kind = n.kind == NodeKind.BinaryExpr ? signedKind(n.nodeType) : TypeKind.Void;
	if (kind == TypeKind.Void) return null;
	const d = n.data as BinaryExprData;
	if (d.operator != "+" && d.operator != "-") return null;
	const a = linearOf(d.left, p);
	const b = linearOf(d.right, p);
	if (a == null || b == null || b.sym != null && (a.sym != null || d.operator == "-")) return null;
	const named = a.sym ?? b.sym;
	if (named != null && (a.sym != null ? a.kind : b.kind) != kind) return null;
	const lo = d.operator == "+" ? a.lo + b.lo : a.lo - b.hi;
	const hi = d.operator == "+" ? a.hi + b.hi : a.hi - b.lo;
	if (!offsetFits(kind, lo, hi)) return null;
	return { sym: named, kind: named == null ? TypeKind.Void : kind, lo, hi };
}

function offsetFits(kind: TypeKind, lo: int64, hi: int64): boolean {
	return kind == TypeKind.Int32 ? lo >= -2147483648 && hi <= 2147483647 : lo >= -maxConstant && hi <= maxConstant;
}

function withGuardFacts(facts: GuardFacts, stmt: Node, p: Proof): GuardFacts {
	if (stmt.kind != NodeKind.IfStmt) return facts;
	const d = stmt.data as IfStmtData;
	if (!isEmptyBlock(d.alternate) || !exits(d.consequent)) return facts;
	return withCondition({ ranges: p.ranges, facts, consts: p.consts, routine: p.routine, wide: p.wide }, d.condition, false, null).facts;
}

// A local or parameter of this routine itself: a module variable or another routine's local can be written by any call the routine makes.
function declaredIn(routine: Node, sym: Symbol): boolean {
	if (routine.paramSyms != null && routine.paramSyms.includes(sym)) return true;
	return declaresLocal(routine, sym);
}

function declaresLocal(node: Node, sym: Symbol): boolean {
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && !isRoutineNode(child)) found = (child.kind == NodeKind.VariableDecl && child.resolvedSym == sym) || declaresLocal(child, sym);
	});
	return found;
}

function writtenOutOfSight(node: Node, sym: Symbol): boolean {
	if ((node.kind == NodeKind.HiddenAddr || node.kind == NodeKind.OutExpr) && mentionsSymbol(node, sym)) return true;
	if (node.kind == NodeKind.UnaryExpr && (node.data as UnaryExprData).unaryOp == "&" && mentionsSymbol(node, sym)) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found) found = isRoutineNode(child) ? writesSymbol(child, sym) : writtenOutOfSight(child, sym);
	});
	return found;
}

function exits(node: Node): boolean {
	if (node.kind == NodeKind.ThrowStmt || node.kind == NodeKind.ReturnStmt || node.kind == NodeKind.BreakStmt || node.kind == NodeKind.ContinueStmt || node.kind == NodeKind.UnreachableStmt) return true;
	if (node.kind != NodeKind.BlockStmt) return false;
	const stmts = (node.data as BlockStmtData).statements;
	return stmts.length > 0 && exits(stmts[stmts.length - 1]);
}

// A float comparison holds as written only where it was evaluated true: `!(x < 0)` is not `x >= 0` for NaN, so a float symbol takes facts from a relation read `direct` only.
function holdFacts(cond: Node, truthy: boolean, p: Proof, out: GuardFacts): void {
	if (cond.kind == NodeKind.UnaryExpr && (cond.data as UnaryExprData).unaryOp == "!") {
		holdFacts((cond.data as UnaryExprData).operand, !truthy, p, out);
		return;
	}
	if (cond.kind != NodeKind.BinaryExpr) return;
	const d = cond.data as BinaryExprData;
	if (d.operator == "&&" || d.operator == "||") {
		if (truthy == (d.operator == "&&")) {
			holdFacts(d.left, truthy, p, out);
			holdFacts(d.right, truthy, p, out);
		}
		return;
	}
	const rel = truthy ? d.operator : negatedRelation(d.operator);
	if (rel == "<" || rel == "<=") relationFacts(d.left, d.right, rel == "<", truthy, p, out);
	else if (rel == ">" || rel == ">=") relationFacts(d.right, d.left, rel == ">", truthy, p, out);
}

function negatedRelation(op: string): string {
	return match (op) {
		"<" => ">=",
		"<=" => ">",
		">" => "<=",
		">=" => "<",
		_ => "",
	};
}

function relationFacts(lesser: Node, greater: Node, strict: boolean, direct: boolean, p: Proof, out: GuardFacts): void {
	const x = fixedLinear(lesser, p, direct);
	if (x == null) return;
	const step: int64 = strict ? 1 : 0;
	const g = fixedLinear(greater, p, direct);
	if (g != null && g.sym == null && x.sym != null) {
		out.atMost.push({ sym: x.sym, ceil: g.lo - x.lo - step });
		return;
	}
	if (g != null && g.sym != null && x.sym == null) {
		out.atLeast.push({ sym: g.sym, floor: x.lo - g.lo + step });
		return;
	}
	if (isFloatKind(x.kind)) return;
	const b = boundPlus(greater, p);
	if (b == null || x.sym == null && !b.bound.ofLength || x.sym == b.bound.sym) return;
	out.within.push({ sym: x.sym, view: b.bound.sym, ofLength: b.bound.ofLength, plus: x.lo - b.off + step, reach: x.lo > 0 ? x.lo : 0, sameWidth: b.bound.kind == x.kind });
}

function fixedLinear(node: Node, p: Proof, direct: boolean): Linear | null {
	const x = linearOf(node, p);
	if (x == null || x.lo != x.hi || (isFloatKind(x.kind) && !direct)) return null;
	return x;
}

function boundPlus(node: Node, p: Proof): { bound: Bound, off: int64 } | null {
	const n = peelStdConv(node);
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		const c = d.operator == "+" || d.operator == "-" ? linearOf(d.right, p) : null;
		const b = c == null || c.sym != null || c.lo != c.hi ? null : boundOf(d.left);
		return b == null || c == null ? null : { bound: b, off: d.operator == "+" ? c.lo : -c.lo };
	}
	const b = boundOf(n);
	return b == null ? null : { bound: b, off: 0 };
}

function boundOf(node: Node): Bound | null {
	const n = peelStdConv(node);
	const view = lengthView(n);
	if (view != null) return { sym: view, ofLength: true, kind: signedKind(n.nodeType) };
	const kind = signedKind(n.nodeType);
	if (n.kind != NodeKind.Identifier || n.resolvedSym == null || kind == TypeKind.Void) return null;
	return { sym: n.resolvedSym, ofLength: false, kind };
}

function lengthView(node: Node): Symbol | null {
	const n = peelStdConv(node);
	if (n.kind != NodeKind.MemberExpr) return null;
	const m = n.data as MemberExprData;
	if (m.property != "length" || m.object.kind != NodeKind.Identifier || !isSpanTyped(m.object)) return null;
	return m.object.resolvedSym;
}

function castProven(node: Node, p: Proof): boolean {
	let operand: Node | null = null;
	let dest: Type | null = null;
	if (node.kind == NodeKind.TypeAssertion) {
		operand = (node.data as TypeAssertionData).asExpr;
		dest = node.nodeType;
	} else {
		operand = (node.data as HiddenStdConvData).convExpr;
		dest = (node.data as HiddenStdConvData).convType;
	}
	const target = peelToRepr(dest);
	if (operand == null || target == null || dest!.kind == TypeKind.Set) return false;
	const range = castRange(target.kind);
	const at = range == null ? null : operandRange(operand, p);
	return range != null && at != null && at.lo >= range.lo && at.hi <= range.hi;
}

function castRange(kind: TypeKind): Interval | null {
	return match (kind) {
		TypeKind.Int8 => interval(-128, 127),
		TypeKind.Int16 => interval(-32768, 32767),
		TypeKind.Int32 => interval(-2147483648, 2147483647),
		TypeKind.Uint8 => interval(0, 255),
		TypeKind.Uint16 => interval(0, 65535),
		TypeKind.Uint32 => interval(0, 4294967295),
		TypeKind.Int64 => interval(-castCeiling, castCeiling),
		TypeKind.Uint64 => interval(0, castCeiling),
		_ => null,
	};
}

function interval(lo: int64, hi: int64): Interval {
	return { lo, hi };
}

function operandRange(operand: Node, p: Proof): Interval | null {
	const at = linearOf(operand, p);
	if (at == null) return null;
	if (at.sym == null) return { lo: at.lo, hi: at.hi };
	const sym = at.sym;
	let lo: int64 = 0;
	let hi: int64 = 0;
	let haveLo = false;
	let haveHi = false;
	if (at.kind == TypeKind.Int32) {
		lo = -2147483648 + at.lo;
		hi = 2147483647 + at.hi;
		haveLo = true;
		haveHi = true;
	}
	for (const f of p.facts.atLeast) {
		if (f.sym == sym && (!haveLo || f.floor + at.lo > lo)) {
			lo = f.floor + at.lo;
			haveLo = true;
		}
	}
	for (const f of p.facts.atMost) {
		if (f.sym == sym && (!haveHi || f.ceil + at.hi < hi)) {
			hi = f.ceil + at.hi;
			haveHi = true;
		}
	}
	return haveLo && haveHi ? { lo, hi } : null;
}

function literalCounterRange(d: ForStmtData): CounterRange | null {
	if (d.forInit == null || d.forCondition == null || d.forUpdate == null || d.forBody == null) return null;
	if (d.forInit.kind != NodeKind.VariableDecl || d.forCondition.kind != NodeKind.BinaryExpr) return null;
	const decl = d.forInit.data as VariableDeclData;
	const sym = d.forInit.resolvedSym;
	if (sym == null || decl.declKind != DeclKind.Let || !isInt32(sym.symbolType) || decl.initializer == null) return null;
	const test = d.forCondition.data as BinaryExprData;
	if (test.operator != "<" || !namesSymbol(test.left, sym)) return null;
	const lo = intervalOf(decl.initializer, []);
	const end = intervalOf(test.right, []);
	const step = counterStep(d.forUpdate, sym);
	if (lo == null || end == null || lo.lo != lo.hi || end.lo != end.hi || step < 1) return null;
	if (lo.lo < -2147483648 || end.lo - 1 + step > 2147483647 || lo.lo > end.lo - 1) return null;
	if (writesSymbol(d.forBody, sym)) return null;
	return { sym: sym, lo: lo.lo, hi: end.lo - 1 };
}

function counterStep(step: Node, sym: Symbol): int64 {
	if (step.kind == NodeKind.UpdateExpr) {
		const u = step.data as UpdateExprData;
		return u.updateOp == "++" && namesSymbol(u.updateArg, sym) ? 1 : 0;
	}
	if (step.kind != NodeKind.BinaryExpr) return 0;
	const assign = step.data as BinaryExprData;
	if (!namesSymbol(assign.left, sym)) return 0;
	let by: Node | null = null;
	if (assign.operator == "+=") {
		by = assign.right;
	} else if (assign.operator == "=" && assign.right.kind == NodeKind.BinaryExpr) {
		const sum = assign.right.data as BinaryExprData;
		if (sum.operator == "+" && namesSymbol(sum.left, sym)) by = sum.right;
	}
	const amount = by == null ? null : intervalOf(by, []);
	return amount != null && amount.lo == amount.hi ? amount.lo : 0;
}

function intervalOf(node: Node, ranges: CounterRange[]): Interval | null {
	const n = peelStdConv(node);
	if (n.kind == NodeKind.NumberLiteral) {
		const lit = n.data as NumberLiteralData;
		return lit.isFloat ? null : { lo: lit.intVal, hi: lit.intVal };
	}
	if (n.kind == NodeKind.Identifier) {
		for (const r of ranges) {
			if (n.resolvedSym == r.sym) return { lo: r.lo, hi: r.hi };
		}
		return null;
	}
	if (n.kind != NodeKind.BinaryExpr || !isInt32(n.nodeType)) return null;
	const d = n.data as BinaryExprData;
	const a = intervalOf(d.left, ranges);
	const b = intervalOf(d.right, ranges);
	if (a == null || b == null) return null;
	let lo: int64 = 0;
	let hi: int64 = 0;
	if (d.operator == "+") {
		lo = a.lo + b.lo;
		hi = a.hi + b.hi;
	} else if (d.operator == "-") {
		lo = a.lo - b.hi;
		hi = a.hi - b.lo;
	} else if (d.operator == "*") {
		const products: int64[] = [a.lo * b.lo, a.lo * b.hi, a.hi * b.lo, a.hi * b.hi];
		lo = products[0];
		hi = products[0];
		for (const v of products) {
			if (v < lo) lo = v;
			if (v > hi) hi = v;
		}
	} else {
		return null;
	}
	return lo >= -2147483648 && hi <= 2147483647 ? { lo, hi } : null;
}

function isInt32(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && r.kind == TypeKind.Int32;
}

function sizedArrayType(arr: Node): Type | null {
	if (arr.nodeType == null) return null;
	let t = peelTransparentInstance(arr.nodeType);
	if (t.kind == TypeKind.Ref && t.typeReturn != null) t = peelTransparentInstance(t.typeReturn);
	return t.kind == TypeKind.SizedArray ? t : null;
}

export function indexCannotLeave(index: Node, size: int32): boolean {
	const n = peelStdConv(index);
	if (n.kind == NodeKind.NumberLiteral) {
		const lit = n.data as NumberLiteralData;
		return !lit.isFloat && lit.intVal >= 0 && lit.intVal < size;
	}
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		if (d.operator == "&") return indexCannotLeave(d.left, size) || indexCannotLeave(d.right, size);
		if (d.operator == ">>>" && isZero(d.right)) return indexCannotLeave(d.left, size);
	}
	const t = peelToRepr(n.nodeType);
	if (t == null) return false;
	return match (t.kind) {
		TypeKind.Uint8 => size >= 256,
		TypeKind.Uint16 => size >= 65536,
		_ => false,
	};
}

function isZero(node: Node): boolean {
	return node.kind == NodeKind.NumberLiteral && !(node.data as NumberLiteralData).isFloat && (node.data as NumberLiteralData).intVal == 0;
}

function isOne(node: Node): boolean {
	return node.kind == NodeKind.NumberLiteral && (node.data as NumberLiteralData).intVal == 1;
}

function namesSymbol(node: Node, sym: Symbol): boolean {
	return node.kind == NodeKind.Identifier && node.resolvedSym == sym;
}

function fitsInt32(node: Node): boolean {
	if (node.nodeType == null) return false;
	return match (node.nodeType.kind) {
		TypeKind.Int32 | TypeKind.Int16 | TypeKind.Int8 | TypeKind.Uint16 | TypeKind.Uint8 => true,
		_ => false,
	};
}

function writesSymbol(node: Node, sym: Symbol): boolean {
	if (node.kind == NodeKind.BinaryExpr && isAssignOp((node.data as BinaryExprData).operator) && namesSymbol((node.data as BinaryExprData).left, sym)) return true;
	if (node.kind == NodeKind.UpdateExpr && namesSymbol((node.data as UpdateExprData).updateArg, sym)) return true;
	if ((node.kind == NodeKind.HiddenAddr || node.kind == NodeKind.OutExpr) && mentionsSymbol(node, sym)) return true;
	if (node.kind == NodeKind.UnaryExpr && (node.data as UnaryExprData).unaryOp == "&" && mentionsSymbol(node, sym)) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && writesSymbol(child, sym)) found = true;
	});
	return found;
}

function mentionsSymbol(node: Node, sym: Symbol): boolean {
	if (namesSymbol(node, sym)) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && mentionsSymbol(child, sym)) found = true;
	});
	return found;
}

export function makeReturn(arg: Node | null, loc: SourceLocation): Node {
	return createNode(NodeKind.ReturnStmt, { argument: arg }, syntheticToken(loc));
}

export function makeIf(cond: Node, thenBranch: Node, elseBranch: Node | null, loc: SourceLocation): Node {
	return createNode(NodeKind.IfStmt, { condition: cond, consequent: thenBranch, alternate: elseBranch as Node }, syntheticToken(loc));
}

export function makeWhile(cond: Node, body: Node, loc: SourceLocation): Node {
	return createNode(NodeKind.WhileStmt, { whileCondition: cond, whileBody: body, whileLabel: "", unrollHint: false }, syntheticToken(loc));
}

export function makeTryCatch(tryBody: Node, catchSym: Symbol, catchBody: Node, finallyBody: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.TryCatchStmt, { tryBody, catchName: catchSym.name, catchBody, finallyBody, catchBindingLocation: makeLoc(0, 0), hasCatchClause: true }, syntheticToken(loc));
	n.resolvedSym = catchSym;
	return n;
}

export function makeCatchSym(ctx: TransformContext, name: string): Symbol {
	const sym = mintSym(ctx, SymbolKind.Variable, name, null);
	setFlag(sym, SymbolFlag.Mutable);
	return sym;
}

export function makeOwningTryCatch(ctx: TransformContext, tryBody: Node, catchBody: Node, loc: SourceLocation): Node {
	const errSym = ctx.checkerCtx != null ? stdSymbol(ctx.checkerCtx, "Error") : null;
	if (errSym == null || errSym.symbolType == null) throw new Error("internal: a lowered catch found no Error type for the exception it owns");
	const catchSym = makeCatchSym(ctx, "$e");
	catchSym.symbolType = errSym.symbolType;
	const n = makeTryCatch(tryBody, catchSym, catchBody, makeBlock([], loc), loc);
	n.nodeType = errSym.symbolType;
	return n;
}

export function makeTryFinally(tryBody: Node, finallyBody: Node, loc: SourceLocation): Node {
	const noCatch = createNode(NodeKind.BlockStmt, { statements: [] }, syntheticToken(loc));
	return createNode(NodeKind.TryCatchStmt, { tryBody, catchName: "", catchBody: noCatch, finallyBody, catchBindingLocation: makeLoc(0, 0), hasCatchClause: false }, syntheticToken(loc));
}

export function makeContinue(loc: SourceLocation): Node {
	return createNode(NodeKind.ContinueStmt, { continueLabel: "" }, syntheticToken(loc));
}

export function makeBreak(loc: SourceLocation): Node {
	return createNode(NodeKind.BreakStmt, { breakLabel: "" }, syntheticToken(loc));
}

// ===== Expression Builders =====

export function makeBinary(leftNode: Node, op: string, rightNode: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.BinaryExpr, { operator: op, left: leftNode, right: rightNode }, syntheticToken(loc));
	if (op == "===" || op == "!==" || op == "==" || op == "!=" || op == "<" || op == ">" || op == "<=" || op == ">=" || op == "||" || op == "&&") {
		n.nodeType = booleanType();
	} else if (leftNode != null && leftNode.nodeType != null) {
		n.nodeType = leftNode.nodeType;
	}
	return n;
}

export function makeMoveExpr(inner: Node, loc: SourceLocation): Node {
	return createNode(NodeKind.MoveExpr, { moveArg: inner }, syntheticToken(loc));
}

export function makeUnary(op: string, arg: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.UnaryExpr, { unaryOp: op, operand: arg }, syntheticToken(loc));
	if (op == "!") {
		n.nodeType = booleanType();
	} else if (op == "typeof") {
		n.nodeType = stringType();
	} else if (arg != null && arg.nodeType != null) {
		n.nodeType = arg.nodeType;
	}
	return n;
}

export function makeCall(calleeNode: Node, args: Node[], loc: SourceLocation): Node {
	const n = createNode(NodeKind.CallExpr, { callee: calleeNode, arguments: args, isDirectCall: true, resolvedOverloadIdx: -1 }, syntheticToken(loc));
	if (calleeNode != null) {
		if (calleeNode.resolvedSym != null) {
			n.resolvedSym = calleeNode.resolvedSym;
		}
		if (calleeNode.nodeType != null && calleeNode.nodeType.kind == TypeKind.Function) {
			if (calleeNode.nodeType.typeReturn != null) {
				n.nodeType = calleeNode.nodeType.typeReturn;
			}
		}
	}
	return n;
}

// Decisive variant: creates a call with an explicit resolved symbol
export function makeCallResolved(calleeNode: Node, args: Node[], sym: Symbol, loc: SourceLocation): Node {
	const n = createNode(NodeKind.CallExpr, { callee: calleeNode, arguments: args, isDirectCall: true, resolvedOverloadIdx: -1 }, syntheticToken(loc));
	n.resolvedSym = sym;
	if (sym.symbolType != null && sym.symbolType.kind == TypeKind.Function) {
		n.nodeType = sym.symbolType.typeReturn;
	}
	return n;
}

export function makeMember(obj: Node, prop: string, loc: SourceLocation): Node {
	const n = createNode(NodeKind.MemberExpr, { object: obj, property: prop, isOptional: false }, syntheticToken(loc));
	if (obj != null && obj.nodeType != null) {
		if ((obj.nodeType.kind == TypeKind.Array || obj.nodeType.kind == TypeKind.String) && prop == "length") {
			n.nodeType = int32Type();
		} else if (obj.nodeType.kind == TypeKind.Ref && obj.nodeType.typeReturn != null && obj.nodeType.typeReturn.kind == TypeKind.Array && prop == "length") {
			n.nodeType = int32Type();
		} else if (obj.nodeType.kind == TypeKind.String && (prop == "byteLength" || prop == "unicodeLength")) {
			n.nodeType = int32Type();
		} else if ((obj.nodeType.kind == TypeKind.SizedArray || obj.nodeType.kind == TypeKind.Span) && prop == "length") {
			n.nodeType = int32Type();
		} else if ((obj.nodeType.kind == TypeKind.SizedArray || obj.nodeType.kind == TypeKind.Span) && prop == "data" && obj.nodeType.typeReturn != null) {
			n.nodeType = obj.nodeType.typeReturn;
		} else if (obj.nodeType.kind == TypeKind.Enum) {
			n.nodeType = obj.nodeType;
		} else if (isResult(obj.nodeType)) {
			if (prop == "ok") { n.nodeType = booleanType(); }
			else if (prop == "value" && getResultOkType(obj.nodeType) != null) { n.nodeType = getResultOkType(obj.nodeType); }
			else if (prop == "error" && getResultErrType(obj.nodeType) != null) { n.nodeType = getResultErrType(obj.nodeType); }
		} else if (obj.nodeType.kind == TypeKind.Struct) {
			let pi = 0;
			while (pi < obj.nodeType.typeNames.length) {
				if (obj.nodeType.typeNames[pi] == prop) {
					n.nodeType = obj.nodeType.typeChildren[pi];
					pi = obj.nodeType.typeNames.length;
				}
				pi = pi + 1;
			}
		}
	}
	return n;
}

export function makeConditional(cond: Node, cons: Node, alt: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.ConditionalExpr, { ternaryCondition: cond, ternaryConsequent: cons, ternaryAlternate: alt }, syntheticToken(loc));
	if (cons != null && cons.nodeType != null) {
		n.nodeType = cons.nodeType;
	} else if (alt != null && alt.nodeType != null) {
		n.nodeType = alt.nodeType;
	}
	return n;
}

export function makeAssign(leftNode: Node, rightNode: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.BinaryExpr, { operator: "=", left: leftNode, right: rightNode }, syntheticToken(loc));
	if (rightNode != null && rightNode.nodeType != null) {
		n.nodeType = rightNode.nodeType;
	}
	return n;
}

export function makeArrayAccess(obj: Node, idx: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.ArrayAccess, { array: obj, index: idx }, syntheticToken(loc));
	if (obj != null && obj.nodeType != null) {
		const ot = obj.nodeType;
		if ((ot.kind == TypeKind.Array || ot.kind == TypeKind.SizedArray || ot.kind == TypeKind.Span) && ot.typeReturn != null) {
			n.nodeType = ot.typeReturn;
		} else if (ot.kind == TypeKind.String) {
			n.nodeType = charType();
		}
	}
	return n;
}

export function makeSwitch(disc: Node, cases: Node[], loc: SourceLocation): Node {
	return createNode(NodeKind.SwitchStmt, { switchDisc: disc, switchCases: cases, switchLowered: true }, syntheticToken(loc));
}

export function makeSwitchWrapper(stmts: Node[], label: string, loc: SourceLocation): Node {
	return createNode(NodeKind.DoWhileStmt, {
		doBody: makeBlock(stmts, loc),
		doCondition: makeBool(false, loc),
		dwLabel: label,
		dwSwitchWrapper: true,
	}, syntheticToken(loc));
}

export function makeSwitchCase(tests: Node[], stmts: Node[], isDefault: boolean, loc: SourceLocation): Node {
	return createNode(NodeKind.SwitchCase, { caseTests: tests, caseStmts: stmts, isDefault }, syntheticToken(loc));
}

export function makeMatchStmt(disc: Node, cases: Node[], loc: SourceLocation): Node {
	return createNode(NodeKind.MatchStmt, { matchStmtDisc: disc, matchStmtCases: cases }, syntheticToken(loc));
}

export function makeMatchCase(patterns: Node[], guard: Node, body: Node, loc: SourceLocation): Node {
	return createNode(NodeKind.MatchCase, { casePatterns: patterns, caseGuard: guard, caseBody: body }, syntheticToken(loc));
}


// ===== Declaration Builders =====

export function makeFnDecl(name: string, paramSyms: Symbol[], paramTypes: string[], body: Node | null, flags: string, returnType: string, loc: SourceLocation): Node {
	const emptyDefaults: Node[] = [];
	const fnParams: string[] = [];
	for (const ps of paramSyms) fnParams.push(ps.name);
	const n = createNode(NodeKind.FunctionDecl, {
		fnName: name, params: fnParams, fnParamTypes: paramTypes,
		fnBody: body as Node, fnFlags: flags, fnReturnType: returnType,
		fnDefaults: emptyDefaults, nativeName: "", nameLocation: loc,
	}, syntheticToken(loc));
	// Build Type from string annotations for codegen (Implementation parity)
	const resolvedParams: Type[] = [];
	for (let i = 0; i < paramTypes.length; i += 1) {
		resolvedParams.push(resolveSimpleTypeStr(paramTypes[i]));
	}
	const resolvedRet = resolveSimpleTypeStr(returnType);
	n.nodeType = createFunction(resolvedParams, fnParams, resolvedRet);
	n.paramSyms = paramSyms;
	return n;
}

// Create interface declaration with pre-resolved Type objects.
// Reference parity: all types are concrete by codegen, no forward/TypeReference.
export function makeInterfaceDeclFromTypes(name: string, fields: string[], fieldTypes: string[], resolvedTypes: Unowned<Type>[], loc: SourceLocation): Node {
	const n = createNode(NodeKind.InterfaceDecl, {
		interfaceName: name, interfaceFields: fields, interfaceFieldTypes: fieldTypes,
		interfaceExtends: [] as string[],
		nameLocation: loc,
		interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: noFieldDecorators(fields.length),
		interfaceOptionalFields: [] as string[],
		nativeName: "",
	}, syntheticToken(loc));
	n.nodeType = spelled(createStruct(name, fields, resolvedTypes, true));
	return n;
}

// Resolve simple type annotation strings to Type objects for transform-generated nodes.
// Handles primitives and array annotations. Non-primitive types resolve to Unknown —
// actual types come from the checker via node.nodeType (no TypeReference).
export function resolveSimpleTypeStr(annotation: string): Type {
	if (annotation == "") return noneType();
	if (annotation == "void*") return createPtr(voidType());  // raw pointer — reference: getSysType(pointer)
	// Handle array annotations: "Foo[]", "Foo [ ]" (parser joins tokens with spaces)
	// Strip trailing whitespace-surrounded brackets to get element type
	const stripped = stripArraySuffix(annotation);
	if (stripped != "") {
		return createArray(resolveSimpleTypeStr(stripped));
	}
	return match (annotation) {
		"number" | "float64" => numberType(),
		"string" => stringType(),
		"boolean" => booleanType(),
		"void" => voidType(),
		"null" => nullType(),
		"int8" => getSysType(TypeKind.Int8),
		"int16" => getSysType(TypeKind.Int16),
		"int32" => getSysType(TypeKind.Int32),
		"int64" => getSysType(TypeKind.Int64),
		"uint8" => getSysType(TypeKind.Uint8),
		"uint16" => getSysType(TypeKind.Uint16),
		"uint32" => getSysType(TypeKind.Uint32),
		"uint64" => getSysType(TypeKind.Uint64),
		"float32" => getSysType(TypeKind.Float32),
		_ => noneType(),
	};
}

// Strip trailing "[]" or " [ ]" (parser collectTokenText joins tokens with spaces)
// Returns element type string, or "" if not an array annotation.
function stripArraySuffix(annotation: string): string {
	const len = annotation.length;
	if (len < 2) return "";
	// Check for "[]" at end (from typeToEnvStr: "string[]")
	if (annotation.charAt(len - 1) == "]" && annotation.charAt(len - 2) == "[") {
		return annotation.slice(0, len - 2);
	}
	// Check for " [ ]" at end (from parser collectTokenText: "string [ ]")
	if (len >= 5 && annotation.charAt(len - 1) == "]" && annotation.charAt(len - 2) == " "
		&& annotation.charAt(len - 3) == "[" && annotation.charAt(len - 4) == " ") {
		return annotation.slice(0, len - 4);
	}
	return "";
}

export function makeObjectLiteral(keys: string[], values: Node[], loc: SourceLocation): Node {
	return createNode(NodeKind.ObjectLiteral, { properties: values, keys, keyLocations: [] }, syntheticToken(loc));
}

// Typed variant: creates an ObjectLiteral with a known Type (standard object construction parity)
export function makeTypedObjectLiteral(keys: string[], values: Node[], t: Type, loc: SourceLocation): Node {
	const n = createNode(NodeKind.ObjectLiteral, { properties: values, keys, keyLocations: [] }, syntheticToken(loc));
	if (t != null) { n.nodeType = t; }
	return n;
}

export function makeHiddenAddr(inner: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.HiddenAddr, { expr: inner }, syntheticToken(loc));
	if (inner != null) n.nodeType = inner.nodeType;
	return n;
}

export function makeHiddenDeref(inner: Node, loc: SourceLocation): Node {
	const n = createNode(NodeKind.HiddenDeref, { expr: inner }, syntheticToken(loc));
	if (inner != null && inner.nodeType != null) {
		// Deref of Ref<T>/Ptr<T>/Borrow<T> → type is T (Reference: strips through all pointer types)
		const t = peelTransparentInstance(inner.nodeType);
		if ((t.kind == TypeKind.Ptr || t.kind == TypeKind.Ref || t.kind == TypeKind.Borrow) && t.typeReturn != null) {
			n.nodeType = t.typeReturn;
		} else {
			n.nodeType = inner.nodeType;
		}
	}
	return n;
}

export function makeHiddenStdConv(inner: Node, targetType: Type, loc: SourceLocation): Node {
	const n = createNode(NodeKind.HiddenStdConv, { convExpr: inner, convType: targetType }, syntheticToken(loc));
	n.nodeType = targetType;
	return n;
}

export function makeHiddenSubConv(inner: Node, targetType: Type, loc: SourceLocation): Node {
	const n = createNode(NodeKind.HiddenSubConv, { convExpr: inner, convType: targetType }, syntheticToken(loc));
	n.nodeType = targetType;
	return n;
}

// ===== Declaration Collection =====
// Collect variable declaration names in a function body. Stops at nested functions.
// varOnly=true: only DeclKind.Var (for varHoist). varOnly=false: all decls (for generatorLower).
// Handles: BlockStmt, IfStmt, WhileStmt, TryCatchStmt, DoWhileStmt, SwitchStmt/SwitchCase.

// ===== DeclKind Helpers =====

// Convert boolean isConst flag → DeclKind enum (for AST nodes that still use boolean flags)
export function boolToDeclKind(isConst: boolean): DeclKind {
	return match (isConst) { true => DeclKind.Const, _ => DeclKind.Let };
}

// ===== Helpers =====

// Capture an expression into a temp variable to prevent double-evaluation.
// Returns { decl: const $tmp_N = expr, ref: $tmp_N identifier }.
// Follows the reference evalOnce pattern.
export function evalOnce(expr: Node, ctx: TransformContext, loc: SourceLocation): { decl: Node, ref: Node } {
	const exprType = expr != null && expr.nodeType != null ? expr.nodeType : noneType();
	const sym = freshTempSym(ctx, "tmp", exprType);
	const decl = makeVarDecl(sym.name, expr, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	const ref = makeIdentResolved(sym, loc);
	return { decl, ref };
}

// Extract statements from a body node (block → its stmts, single stmt → [stmt])
export function extractBodyStmts(body: Node): Node[] {
	const result: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) {
		const bd = body.data as BlockStmtData;
		for (const stmt of bd.statements) {
			result.push(stmt);
		}
	} else {
		result.push(body);
	}
	return result;
}

test "a runtime proc is the declared symbol and an undeclared name is refused" {
	const savedFuncs = _compilerFuncs;
	const savedSyms = _runtimeSyms;
	const savedCache = _runtimeIdentCache;
	const declared = new HashMap<string, Symbol>();
	const probe = makeSymbol("msProbeAccess", SymbolKind.Function, null, false);
	setFlag(probe, SymbolFlag.CompilerProc);
	declared.set("msProbeAccess", probe);
	bindCompilerFuncs(declared, createIdentCache());
	const other = makeSymbol("msOther", SymbolKind.Function, null, false);
	const sameName = makeSymbol("msProbeAccess", SymbolKind.Function, null, false);
	setFlag(sameName, SymbolFlag.ImportC);
	assert runtimeProcSym("msProbeAccess") == probe;
	assert isRuntimeProcSym(probe, "msProbeAccess");
	assert !isRuntimeProcSym(other, "msProbeAccess");
	assert !isRuntimeProcSym(sameName, "msProbeAccess");
	let refused = "";
	try {
		runtimeProcSym("msSealNew");
	} catch (e) {
		refused = e.message;
	}
	assert refused == "internal: system module needs 'msSealNew'";
	assert _runtimeSyms.size == 0;
	_compilerFuncs = savedFuncs;
	_runtimeSyms = savedSyms;
	_runtimeIdentCache = savedCache;
}

test "a generated proc is minted once per name and a sealed table refuses a new one" {
	const savedFuncs = _compilerFuncs;
	const savedSyms = _runtimeSyms;
	const savedCache = _runtimeIdentCache;
	bindCompilerFuncs(new HashMap<string, Symbol>(), createIdentCache());
	const known = generatedProcSym("msGenKnown");
	assert isRuntimeProcSym(known, "msGenKnown");
	sealRuntimeProcs(true);
	const again = generatedProcSym("msGenKnown");
	let refused = "";
	try {
		generatedProcSym("msGenNew");
	} catch (e) {
		refused = e.message;
	}
	sealRuntimeProcs(false);
	assert again == known;
	assert refused.contains("msGenNew");
	_compilerFuncs = savedFuncs;
	_runtimeSyms = savedSyms;
	_runtimeIdentCache = savedCache;
}
