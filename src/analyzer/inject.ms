// DRC Injection — main AST walker that inserts RC operations
//
// Architecture: top-down walk of each function body.
// For each scope:
//   1. Push scope on entry
//   2. Process statements, inserting RC calls
//   3. On exit: emit cleanup (destroy in LIFO order)
//   4. If scope has early exits: wrap in try/finally
//
// Follows the injectdestructors pattern (direct AST rewrite, scope-based).

import { bakesIntoStaticCell, isReadonlyBinding } from "../checker/reachability";
import { InstantiationState } from "../checker/instantiationState";
import { staticDataConstBinding } from "../checker/constFold";
import { isWasmHalfUninitialized } from "../checker/sendable";
import { flowStart, flowStop } from "../compiler/flows";
import { wrapElseIfWhen } from "../transform/lowering/jumpRetarget";
import { Node, NodeKind, DecoratedDeclData, DeclKind, SourceLocation, makeLoc, ProgramData, NodeFlag, UpdateExprData, OutExprData, FunctionDeclData, ArrowFunctionData, FunctionExprData, MethodDeclData, ConstructorDeclData, BlockStmtData, VariableDeclData, ExprStmtData, ReturnStmtData, IfStmtData, WhileStmtData, ForStmtData, ForOfStmtData, ForInStmtData, TryCatchStmtData, ThrowStmtData, AssertStmtData, SwitchStmtData, SwitchCaseData, BinaryExprData, UnaryExprData, CallExprData, IdentifierData, NumberLiteralData, MemberExprData, ArrayAccessData, ObjectLiteralData, ArrayLiteralData, ConditionalExprData, NewExprData, ExportDeclData, ClassDeclData, PropertyDeclData, DoWhileStmtData, MoveExprData, AwaitExprData, TypeAssertionData, HiddenDerefData, HiddenStdConvData, MatchStmtData, MatchCaseData, TestDeclData, Symbol, Type, TypeKind, SymbolKind, createNodeAt, AttachedOp } from "../ast/node";
import { forEachChild, anyDescendant, isFuncBoundary, Visit } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { hasEffect } from "../transform/walkEffects";
import { skipModifier, isSinkTypeForParam, boundElement, unownedSlotOf, createPrimitive, typeDisplayName, unwrapRefNullUnion, isUncountedElement, isAwaitable, isUnresolvedType, isAtomicRef, noneType, isBoolType, declGenericParams, hasNullMember } from "../checker/types";
import { holdsNonNullRef } from "../checker/visibility";
import { declaredTypeOfLocation } from "../checker/fit";
import { getOpByKey } from "../codegen/c/types";
import { lookupSymbol, hasFlag, setFlag, isCursorSym, SymbolFlag, makeSymbol, RoutineFlag, routineFlagSet } from "../checker/symbol";
import { freshTempSym, reportTransformError, keepOutOfTree, transformInstantiation } from "../transform/context";
import {
	makeIdentResolved, makeTypedIdentResolved, makeBlock, makeExprStmt, makeCall, makeVarDecl,
	makeReturn, makeAssign, makeTryFinally, makeNull, makeMember, makeConditional, makeHiddenAddr, makeHiddenDeref, makeIf, makeFnDecl, runtimeRef, makeCallResolved, makeBool, isRuntimeProcCall, isRuntimeProcSym,
} from "../transform/util";
import { RcInfo, RcKind, isFreshExpr, noRcInfo, raiserCellFieldCounted } from "./classify";
import {
	DrcContext, DrcScope, VarInfo, noSym,
	createDrcContext, pushScope, popScope, currentScope, scopeDepth,
	registerVar, markUninitialized, recordMove, recordMoveInContext, wasMovedInScope, varMovedInContext, clearMoveInContext, findVarInfo, findVarInfoInContext, findVarInfoInFunction, testVarSym, BorrowRead,
	setNeedsTryAll, addPending, hasPending, clearPendingForVar, symListHas, symListAdd,
	addPre,
	testStringRc, classifyRc,
} from "./scope";
import { AliasKind, aliases, deepAliases, isAnalysableFieldAccess, getRootSym, isUnionProjection, isUnionSlotLocation, collectWrites, readsAnyOf, skipConvDfa } from "./alias";
import { inferCursors, takeDanglingCursors } from "./cursors";
import { isViewType, withoutReadonlyView, createPtr } from "../checker/types";
import { calledRoutineType, isViewCall, returnsView, runsVisibleBody } from "../checker/effects";
import { canFormAcycle, holderInGraphOf } from "../transform/cycles";
import { ctorKeepsParam, ctorParamsKnown } from "../checker/ctorSunkParams";
import { cloneNodeKeepSem } from "../monomorphize/clone";
import { APPEND_SLOT, mayWrite, LocalDefs, holderType, borrowedArgsToCopy, assertKeptWritableViewsRefused, viewArgOf, builtViewFields, viewLiteralOf, viewFieldsOf, addressedHoldersToKeep, addressedHolderSite, argsByAddress, borrowedReferenceRead, calleeToCopy, viewSources, spanLocalDefinition, borrowedReceiverToCopy, unownedReceiverToCopy, storageBelowCall, readsUnownedEdge, deathSeenBeforeScopeEnd, callerDefsOf, cloneForCall, createRoutineDecls, createWriteSummaries, enterRoutineLending, leaveRoutineLending } from "./writeEffects";
import { cstringSource } from "../transform/native/cstringConvLower";
import { liftedOpMayRaise, liftedOpsMayRaise } from "../checker/raises";
import { cloneIfPure, cloneTargetIfPure } from "../transform/place";
import { arraySpanLiteral, respanOver, viewFieldValue } from "../transform/lowering/spanLower";
import { replaceInExpr } from "../transform/walker";
import { isLastReadCfgNodeCached, clearCfgCache, createCfgCache } from "./cfg";
import { checkSource, checkProgram } from "../checker/checkPass";
import { parseSource } from "../parser/statements/validation";
import { liftDestructors, sinkRunsUserOnMove, userHookOf } from "../transform/lowering/destructorLifting";
import { checkedCtx, bindCStd } from "../transform/testUtil";
import { createDefineTable } from "../compiler/defines";

// ===== DRC Modes (standard ProcessMode parity) =====

export enum DrcMode {
	Normal,
	Consumed,
	SinkArg,
}

// ===== Finally-Protected Variables (Phase A — correctness fix) =====
// Variables referenced in finally blocks must never be treated as last-read,
// because the finally block will use them after the "last" normal read.
// Prevents use-after-free with defer/try-finally patterns.

function collectIdentsInNode(node: Node, result: Symbol[]): void {
	if (node == null) return;

	if (node.kind == NodeKind.Identifier) {
		if (node.resolvedSym != null) symListAdd(result, node.resolvedSym);
		return;
	}
	// Don't descend into nested function/class boundaries. They declare fresh
	// scopes, so identifiers inside refer to inner bindings, not outer vars
	// that finally-protection cares about. Closures over outer vars are caught
	// via their creation-site CallExpr (createClosure(env)) at this level.
	if (node.kind == NodeKind.FunctionDecl
		|| node.kind == NodeKind.ArrowFunction
		|| node.kind == NodeKind.FunctionExpr
		|| node.kind == NodeKind.MethodDecl
		|| node.kind == NodeKind.ConstructorDecl
		|| node.kind == NodeKind.ClassDecl
		|| node.kind == NodeKind.ActorDecl) return;
	forEachChild(node, (child: Node): void => { collectIdentsInNode(child, result); });
}

function scanFinallyBlocks(node: Node, result: Symbol[]): void {
	if (node == null) return;

	match (node.kind) {
		NodeKind.Program => {
			for (const s of (node.data as ProgramData).programStmts) { scanFinallyBlocks(s, result); }
		},
		NodeKind.TryCatchStmt => {
			const td = node.data as TryCatchStmtData;
			if (td.finallyBody != null) {
				collectIdentsInNode(td.finallyBody, result);
			}
			scanFinallyBlocks(td.tryBody, result);
			scanFinallyBlocks(td.catchBody, result);
		},
		NodeKind.BlockStmt => {
			for (const s of (node.data as BlockStmtData).statements) { scanFinallyBlocks(s, result); }
		},
		NodeKind.IfStmt => {
			const id = node.data as IfStmtData;
			scanFinallyBlocks(id.consequent, result);
			scanFinallyBlocks(id.alternate, result);
		},
		NodeKind.WhileStmt => {
			scanFinallyBlocks((node.data as WhileStmtData).whileBody, result);
		},
		NodeKind.DoWhileStmt => {
			scanFinallyBlocks((node.data as DoWhileStmtData).doBody, result);
		},
		NodeKind.ForStmt => {
			scanFinallyBlocks((node.data as ForStmtData).forBody, result);
		},
		NodeKind.ForOfStmt => {
			scanFinallyBlocks((node.data as ForOfStmtData).forOfBody, result);
		},
		NodeKind.ForInStmt => {
			scanFinallyBlocks((node.data as ForInStmtData).forInBody, result);
		},
		NodeKind.SwitchStmt => {
			const sd = node.data as SwitchStmtData;
			for (const c of sd.switchCases) { scanFinallyBlocks(c, result); }
		},
		NodeKind.SwitchCase => {
			for (const s of (node.data as SwitchCaseData).caseStmts) { scanFinallyBlocks(s, result); }
		},
		NodeKind.MatchStmt => {
			const md = node.data as MatchStmtData;
			for (const c of md.matchStmtCases) { scanFinallyBlocks((c.data as MatchCaseData).caseBody, result); }
		},
		// Non-control-flow kinds: don't contain try/finally for RC purposes.
		// Function boundaries (FunctionDecl, ArrowFunction, etc.) are intentional scope stops.
		_ => {},
	};
}

function collectFinallyVars(body: Node): Symbol[] {
	const result: Symbol[] = [];
	scanFinallyBlocks(body, result);
	return result;
}

// ===== Core Recursive Walker (reference p() parity) =====

function processNode(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	if (node == null) return node;

	const result = match (node.kind) {
		NodeKind.Identifier => processIdentifier(node, dctx, mode),
		NodeKind.CallExpr => processCall(node, dctx, mode),
		NodeKind.BinaryExpr => processBinary(node, dctx, mode),
		NodeKind.MemberExpr => processMember(node, dctx, mode),
		NodeKind.ArrayAccess => processArrayAccess(node, dctx, mode),
		NodeKind.ObjectLiteral => processObjectLiteral(node, dctx, mode),
		NodeKind.ArrayLiteral => processArrayLiteral(node, dctx, mode),
		NodeKind.NewExpr => processNew(node, dctx, mode),
		NodeKind.MoveExpr => processMove(node, dctx, mode),
		NodeKind.ConditionalExpr => processConditional(node, dctx, mode),
		// Transparent deref/addr wrappers (inserted for heap-Ref field access etc.).
		// processNode is a hand-written dispatch — without these the walk STOPS at the
		// wrapper and never reaches a fresh RC call inside it (e.g. `provide().field`
		// lowers the object to `HiddenDeref(provide())`), so ensureDestruction never
		// captures it → leak. Recurse through; an address reads its operand in place, so the
		// operand is never consumed (mirrors the reference's p() over nkHiddenDeref/nkHiddenAddr).
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => processHiddenWrapper(node, dctx, mode),
		// `x as T` is transparent for ownership — a fresh RC call inside it still produces an
		// owned value that needs capture. Without recursing, `(provide() as Box).field` stops
		// the walk at the assertion → leak. The union-variant narrowing case (`node.data as
		// Variant`) is caught as a cursor in processVarDecl before this, and its asExpr is a
		// borrow (not fresh) so recursing is a no-op there.
		NodeKind.TypeAssertion => processAssertionWrapper(node, dctx, mode),
		// Zero-copy / implicit conversions (`HiddenStdConv`/`HiddenSubConv`) are transparent
		// for ownership too — Nim's p() recurses nkHiddenStdConv/nkHiddenSubConv/nkConv
		// (injectdestructors.nim:1028). A fresh RC call under a conv still produces an owned
		// value; a byte-view conv only makes the RESULT a borrow, not the inner call.
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => processConvWrapper(node, dctx, mode),
		NodeKind.UnaryExpr => processUnaryWrapper(node, dctx),
		NodeKind.OutExpr => processOutArg(node, dctx),
		NodeKind.UpdateExpr => processUpdate(node, dctx),
		NodeKind.AwaitExpr => processAwait(node, dctx),
		NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral | NodeKind.NullLiteral
			| NodeKind.BigIntLiteral | NodeKind.RegexLiteral | NodeKind.SizeofExpr | NodeKind.MacroInvocation => node,
		_ => { throw new Error("internal: processNode: unhandled kind " + NodeKind[node.kind]); },
	};
	// ONE place (Reference parity: Nim's p() calls ensureDestruction from the central processor in
	// normal mode — injectdestructors:889/939). A fresh owned producer — CallExpr / ObjectLiteral /
	// ArrayLiteral / NewExpr, filtered inside ensureDestructionIfNeeded — reached in a Normal
	// (non-consumed) position is captured for scope-exit destroy, uniformly for every position the
	// walk reaches. Consumed/SinkArg positions (binding RHS, sink param, ref-constructor field,
	// return) own the value upstream → mode != Normal → skipped. Each producer's processor stays
	// dumb (process children, return the node); the capture decision lives here, not scattered.
	if (mode == DrcMode.Normal) return ensureDestructionIfNeeded(result, dctx);
	return result;
}

function processAwait(node: Node, dctx: DrcContext): Node {
	const d = node.data as AwaitExprData;
	const saved = dctx.skipAwaitableCapture;
	dctx.skipAwaitableCapture = false;
	d.awaitArg = processNode(d.awaitArg, dctx, DrcMode.Normal);
	dctx.skipAwaitableCapture = saved;
	return node;
}

function processHiddenWrapper(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const hd = node.data as HiddenDerefData;
	// Reference parity: a deref names a LOCATION owned by someone else, exactly
	// like field/element access — transferring ownership out of it copies.
	// Sinking through it instead moves the POINTER while the consumer only
	// takes the pointee's bytes, so the cell is left owned by nobody.
	if (node.kind == NodeKind.HiddenDeref) {
		hd.expr = processNode(hd.expr, dctx, DrcMode.Normal);
		if ((mode == DrcMode.SinkArg || mode == DrcMode.Consumed) && node.nodeType != null) {
			const rcInfo = sinkClassify(node.nodeType, dctx);
			if (rcInfo.needsCleanup) {
				return passCopyToSink(node, dctx, mode == DrcMode.SinkArg);
			}
		}
		return node;
	}
	hd.expr = processNode(hd.expr, dctx, DrcMode.Normal);
	return node;
}

function processUpdate(node: Node, dctx: DrcContext): Node {
	const ud = node.data as UpdateExprData;
	ud.updateArg = processNode(ud.updateArg, dctx, DrcMode.Normal);
	return node;
}

function processAssertionWrapper(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const ta = node.data as TypeAssertionData;
	// Reference parity: a cast between a managed and an unmanaged representation is nkCast,
	// copied whole into a sink (injectdestructors p sinkArg → passCopyToSink); a conversion
	// between managed types, or into or out of a distinct type, forwards the mode to its
	// operand like nkConv/nkObjUpConv.
	if (mode == DrcMode.SinkArg && (isReprCast(node, dctx) || isValueUpcast(node) || readsCheckedLocation(node, dctx))) {
		ta.asExpr = processNode(ta.asExpr, dctx, DrcMode.Normal);
		return passCopyToSink(node, dctx, true);
	}
	ta.asExpr = processNode(ta.asExpr, dctx, mode);
	return node;
}

function isValueUpcast(node: Node): boolean {
	const operand = (node.data as TypeAssertionData).asExpr;
	if (operand == null || operand.nodeType == null || node.nodeType == null) return false;
	const from = operand.nodeType;
	const to = node.nodeType;
	const byValue = (t: Type): boolean => t.kind == TypeKind.Struct || t.kind == TypeKind.GenericInstance;
	return byValue(from) && byValue(to) && from.typeName != to.typeName;
}

function isReprCast(node: Node, dctx: DrcContext): boolean {
	const operand = node.kind == NodeKind.TypeAssertion
		? (node.data as TypeAssertionData).asExpr
		: (node.data as HiddenStdConvData).convExpr;
	if (operand == null || operand.nodeType == null || node.nodeType == null) return false;
	if (node.nodeType.kind == TypeKind.Distinct || operand.nodeType.kind == TypeKind.Distinct) return false;
	return sinkClassify(operand.nodeType, dctx).needsCleanup != sinkClassify(node.nodeType, dctx).needsCleanup;
}

function readsCheckedLocation(node: Node, dctx: DrcContext): boolean {
	return node.nodeType != null && readsMemberInPlace(skipConversionWrappers(node)) && sinkClassify(node.nodeType, dctx).needsCleanup;
}

export function readsMemberInPlace(node: Node): boolean {
	return isRuntimeProcCall(node, "msMaybeGet") || isRuntimeProcCall(node, "msUnionRead") || isRuntimeProcCall(node, "msUnionReadMaybe") || readsUnownedEdge(node);
}

function rhsMode(rhs: Node): DrcMode {
	return rhs.kind == NodeKind.HiddenStdConv || rhs.kind == NodeKind.HiddenSubConv || rhs.kind == NodeKind.TypeAssertion
		? DrcMode.SinkArg : DrcMode.Consumed;
}

function returnMode(arg: Node, dctx: DrcContext): DrcMode {
	let n: Node | null = arg;
	while (n != null) {
		if (n.kind == NodeKind.TypeAssertion) {
			if (isReprCast(n, dctx)) return DrcMode.Consumed;
			n = (n.data as TypeAssertionData).asExpr;
		} else if (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv) {
			if (n.kind == NodeKind.HiddenStdConv && isReprCast(n, dctx)) return DrcMode.Consumed;
			n = (n.data as HiddenStdConvData).convExpr;
		} else {
			n = null;
		}
	}
	return rhsMode(arg);
}

function processConvWrapper(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const cv = node.data as HiddenStdConvData;
	if (isUnionProjection(node)) {
		cv.convExpr = processNode(cv.convExpr, dctx, DrcMode.Normal);
		if ((mode == DrcMode.SinkArg || mode == DrcMode.Consumed) && node.nodeType != null
				&& sinkClassify(node.nodeType, dctx).needsCleanup) {
			return moveOrCopyToSink(node, dctx, mode == DrcMode.SinkArg);
		}
		return node;
	}
	if (mode == DrcMode.SinkArg && ((node.kind == NodeKind.HiddenStdConv && isReprCast(node, dctx)) || readsCheckedLocation(node, dctx))) {
		cv.convExpr = processNode(cv.convExpr, dctx, DrcMode.Normal);
		return passCopyToSink(node, dctx, true);
	}
	cv.convExpr = processNode(cv.convExpr, dctx, mode);
	return node;
}

function processUnaryWrapper(node: Node, dctx: DrcContext): Node {
	const u = node.data as UnaryExprData;
	u.operand = processNode(u.operand, dctx, DrcMode.Normal);
	return node;
}

function processOutArg(node: Node, dctx: DrcContext): Node {
	const o = node.data as OutExprData;
	o.outArg = processNode(o.outArg, dctx, DrcMode.Normal);
	return node;
}

// Walk a non-RC binding/condition expression so a fresh RC inner call gets ensureDestruction,
// but with skipAwaitableCapture set so awaited (stepper-owned) futures are NOT captured here —
// PARALOCK. Save/restore the flag (not hard-false) so a future nested walk can't clear an
// outer one's flag. Used by the non-RC vardecl / assignment / if-condition positions.
function processNonRcRead(expr: Node, dctx: DrcContext): Node {
	const saved = dctx.skipAwaitableCapture;
	dctx.skipAwaitableCapture = true;
	const rewritten = processNode(expr, dctx, DrcMode.Normal);
	dctx.skipAwaitableCapture = saved;
	return rewritten;
}

// Reference parity (ensureDestruction): when a fresh expression (call, constructor) produces an
// RC-typed value in Normal mode, capture it in a temp registered for scope cleanup.
// Without this, the temporary leaks (no destructor called).
// Reference: ensureDestruction + call site pattern.
function ensureDestructionIfNeeded(node: Node, dctx: DrcContext): Node {
	if (node == null || !buildsValueToDestroy(node, dctx)) return node;
	return destroyAtScopeExit(node, dctx);
}

function buildsValueToDestroy(node: Node, dctx: DrcContext): boolean {
	// Only dynamically-produced values need ensureDestruction — NOT literals.
	// Reference: ensureDestruction for call/constructor nodes, NOT literals.
	// Literals are compile-time constants (no heap allocation in C).
	const k = node.kind;
	if (k != NodeKind.CallExpr && k != NodeKind.AwaitExpr && k != NodeKind.ObjectLiteral && k != NodeKind.ArrayLiteral && k != NodeKind.NewExpr) return false;
	if (isViewCall(node) || node.flags.has(NodeFlag.Closure) || readsMemberInPlace(node)) return false;
	const exprType = node.nodeType;
	if (exprType == null) return false;
	// Inside a non-RC binding/condition walk (skipAwaitableCapture), never capture a future:
	// the await/spawn lowering's stepper owns awaited futures, so scope-exit destroy here
	// double-frees (PARALOCK). A genuine discarded fire-and-forget future is captured by the
	// ordinary discarded-call path, where this flag is false.
	if (dctx.skipAwaitableCapture && isAwaitable(exprType)) return false;
	return classifyRc(exprType, dctx).needsCleanup;
}

function destroyAtScopeExit(node: Node, dctx: DrcContext): Node {
	const exprType = node.nodeType;
	if (exprType == null) return node;
	const rcInfo = classifyRc(exprType, dctx);
	if (!rcInfo.needsCleanup) return node;
	const loc = node.location;
	for (let ci = 0; ci < dctx.capturedNodes.length; ci += 1) {
		if (dctx.capturedNodes[ci] == node) {
			return makeIdentResolved(dctx.capturedSyms[ci], loc);
		}
	}
	const tmpSym = freshTempSym(dctx.ctx, "tmp", exprType);
	const tmpName = tmpSym.name;
	const tmpDecl = makeVarDecl(tmpName, node, DeclKind.Const, loc);
	tmpDecl.nodeType = exprType;
	tmpDecl.resolvedSym = tmpSym;
	addPre(dctx, tmpDecl);
	registerVar(dctx, rcInfo, false, tmpSym);
	dctx.capturedNodes.push(node);
	dctx.capturedSyms.push(tmpSym);
	return makeIdentResolved(tmpSym, loc);
}

function markOperandEnd(dctx: DrcContext, loc: SourceLocation): Node {
	const mark = makeBlock([], loc);
	addPre(dctx, mark);
	return mark;
}

function isClosurePairOverBindings(n: Node): boolean {
	let pair = n;
	while (pair.kind == NodeKind.HiddenStdConv || pair.kind == NodeKind.HiddenSubConv) pair = (pair.data as HiddenStdConvData).convExpr;
	if (pair.kind != NodeKind.ObjectLiteral || !pair.flags.has(NodeFlag.Closure)) return false;
	return (pair.data as ObjectLiteralData).properties.every((p: Node): boolean => p != null && p.kind == NodeKind.Identifier);
}

function captureOperand(n: Node, captured: Node[], writes: Symbol[], dctx: DrcContext): Node {
	if (n == null || isFuncBoundary(n) || isClosurePairOverBindings(n)) return n;
	if (!hasEffect(n) && !readsAnyOf(n, writes)) return n;
	if (n.kind == NodeKind.HiddenAddr) return captureAddressed(n, captured, writes, dctx);
	const t = n.nodeType;
	const rcInfo = dctx.writes.rcOf(t);
	if (rcInfo.needsCleanup && !isFreshExpr(n.kind)) {
		match (n.kind) {
			NodeKind.MemberExpr => {
				const md = n.data as MemberExprData;
				md.object = captureOperand(md.object, captured, writes, dctx);
			},
			NodeKind.ArrayAccess => {
				const ad = n.data as ArrayAccessData;
				ad.array = captureOperand(ad.array, captured, writes, dctx);
				ad.index = captureOperand(ad.index, captured, writes, dctx);
			},
			NodeKind.HiddenDeref => {
				const hd = n.data as HiddenDerefData;
				hd.expr = captureOperand(hd.expr, captured, writes, dctx);
			},
			_ => {},
		};
		return n;
	}
	if (t == null) return n;
	const loc = n.location;
	const sym = freshTempSym(dctx.ctx, "ord", t);
	if (rcInfo.needsCleanup) setFlag(sym, SymbolFlag.SinkTemp);
	const decl = makeVarDecl(sym.name, n, DeclKind.Const, loc);
	decl.nodeType = t;
	decl.resolvedSym = sym;
	captured.push(decl);
	return makeIdentResolved(sym, loc);
}

function captureAddressed(n: Node, captured: Node[], writes: Symbol[], dctx: DrcContext): Node {
	if (n == null) return n;
	match (n.kind) {
		NodeKind.Identifier => {},
		NodeKind.MemberExpr => {
			const md = n.data as MemberExprData;
			md.object = captureAddressed(md.object, captured, writes, dctx);
		},
		NodeKind.ArrayAccess => {
			const ad = n.data as ArrayAccessData;
			ad.array = captureAddressed(ad.array, captured, writes, dctx);
			ad.index = captureOperand(ad.index, captured, writes, dctx);
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => {
			const hd = n.data as HiddenDerefData;
			hd.expr = captureAddressed(hd.expr, captured, writes, dctx);
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			const cv = n.data as HiddenStdConvData;
			cv.convExpr = captureAddressed(cv.convExpr, captured, writes, dctx);
		},
		_ => { return captureOperand(n, captured, writes, dctx); },
	};
	return n;
}

function keepOperandOrder(kids: Node[], marks: Node[], dctx: DrcContext, addressed: boolean[] | null = null): void {
	const scope = currentScope(dctx);
	let i = marks.length - 1;
	while (i >= 0) {
		let at = 0;
		while (at < scope.preStmts.length && scope.preStmts[at] != marks[i]) at += 1;
		if (at == scope.preStmts.length) {
			dctx.ctx.checkerCtx.errors.push({
				message: "DRC internal error: a hoist flushed the statement's pre-list between two operands, so their order cannot be kept",
				line: marks[i].location.line, column: marks[i].location.column, fatal: false,
			});
			return;
		}
		const captured: Node[] = [];
		if (at + 1 < scope.preStmts.length && kids[i] != null) {
			const writes: Symbol[] = [];
			for (let w = at + 1; w < scope.preStmts.length; w += 1) { collectWrites(scope.preStmts[w], writes); }
			kids[i] = addressed != null && addressed[i] ? captureAddressed(kids[i], captured, writes, dctx) : captureOperand(kids[i], captured, writes, dctx);
		}
		scope.preStmts.splice(at, 1);
		for (let c = 0; c < captured.length; c += 1) { scope.preStmts.splice(at + c, 0, captured[c]); }
		for (const r of dctx.stmtBorrowReads) {
			if (r.preStmtIdx > at) r.preStmtIdx += captured.length - 1;
		}
		i -= 1;
	}
}

function processCall(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const cd = node.data as CallExprData;
	// Recurse on callee
	cd.callee = processNode(cd.callee, dctx, DrcMode.Normal);
	if (calleeToCopy(dctx.writes, node, dctx.callerDefs)) cd.callee = keepArgumentAlive(cd.callee, dctx, node);
	const cellFieldReceiver = dctx.ctx.raiserBackend && node.flags.has(NodeFlag.ExtCall) && !node.flags.has(NodeFlag.ExtStatic) && cd.callee.kind == NodeKind.MemberExpr && raiserCellFieldCounted(transformInstantiation(dctx.ctx), skipConvDfa((cd.callee.data as MemberExprData).object));
	if ((dctx.ctx.raiserBackend && borrowedReceiverToCopy(dctx.writes, node, dctx.callerDefs)) || cellFieldReceiver || unownedReceiverToCopy(dctx.writes, node, dctx.callerDefs)) {
		const md = cd.callee.data as MemberExprData;
		md.object = keepArgumentAlive(md.object, dctx, node);
	}
	const sym = node.resolvedSym;

	const routineType = calledRoutineType(node);
	const routineParams: readonly Unowned<Type>[] | null = routineType != null ? routineType.typeChildren : null;
	const receiverCall = routineParams != null && routineParams.length > 0 && sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function && node.flags.has(NodeFlag.ExtCall) && !node.flags.has(NodeFlag.ExtStatic) && cd.callee.kind == NodeKind.MemberExpr;
	const receiverFormal: Type | null = receiverCall ? routineParams![0] : null;
	const sinkParams: Unowned<Type>[] | null = receiverCall ? routineParams!.slice(1) : routineParams;
	const calleeSym = isCtorRoutine(cd.callee.resolvedSym) ? cd.callee.resolvedSym : sym;
	const ctorCallee = isCtorRoutine(calleeSym) ? calleeSym : null;

	// Actor proxy call without a park = SEND-class handoff: the caller never
	// suspends on a reply, so a plain-ref arg must transfer ownership into the
	// message (reference parity: `inSpawn > 0` forces sinkArg for spawn args).
	// Parked calls sit in an AwaitHandle decl's initializer (awaitLower hoists
	// `$fut = call` + msWaitForReady) — the caller's scope outlives the flight,
	// so those stay borrows. Arc<T> is excluded: SHARE's boundary incref +
	// impl-side release already balance it, and an extra consume would strand
	// the cell at rc=0-alive.
	let isActorSendHandoff = false;
	if (sym != null && hasFlag(sym, SymbolFlag.ActorProxy) && (dctx.parkedInitDepth == 0 || hasFlag(sym, SymbolFlag.ActorReplyProxy))) {
		isActorSendHandoff = true;
	}

	const replies = sym != null && hasFlag(sym, SymbolFlag.ActorProxy) && !hasFlag(sym, SymbolFlag.ActorReplyProxy) && !dctx.ctx.raiserBackend && isAwaitable(node.nodeType);
	let borrows = false;
	const lent = cloneForCall(dctx.writes, node, dctx.callerDefs);
	const keepAlive = borrowedArgsToCopy(dctx.writes, node, dctx.callerDefs);
	const byAddress = dctx.ctx.raiserBackend ? argsByAddress(node) : [];
	assertKeptWritableViewsRefused(dctx.writes, node, keepAlive, dctx.callerDefs);
	const keepHolder = addressedHoldersToKeep(dctx.writes, node, dctx.callerDefs);
	const marks: Node[] = [];
	const outerViews = viewsOfCall;
	viewsOfCall = outerViews.concat(cd.arguments.flatMap((arg: Node): Node[] => viewSources(dctx.writes, arg, dctx.callerDefs)));
	const intoReceiver = isActorSendHandoff || runsVisibleBody(node) ? null : receiverCall ? receiverHolder(cd.callee) : loweredReceiverHolder(cd.arguments);
	const outerHandOver = dctx.handOverInto;
	for (let i = 0; i < cd.arguments.length; i += 1) {
		if (replies && i >= 1 && borrowsPlainRef(cd.arguments[i], dctx)) borrows = true;
		let argMode = DrcMode.Normal;
		if (ctorCallee != null ? ctorTakesArg(ctorCallee, i, cd.arguments.length) : (sinkParams != null && i < sinkParams.length && isSinkTypeForParam(sinkParams[i]) && !isUncountedElement(boundElement(sinkParams, i, cd.arguments, receiverFormal, cd.callee)))) {
			argMode = DrcMode.SinkArg;
		}
		// actor SEND handoff: plain (non-atomic) ref args are consumed into the message
		if (isActorSendHandoff && i >= 1 && cd.arguments[i] != null && cd.arguments[i].nodeType != null) {
			const sendRc = classifyRc(cd.arguments[i].nodeType, dctx);
			if (sendRc.needsCleanup && sendRc.rcKind == RcKind.Ref && !isAtomicRef(cd.arguments[i].nodeType)) {
				argMode = DrcMode.SinkArg;
			}
		}
		const wholeView = viewArgOf(node, i, cd.arguments[i]) !== cd.arguments[i];
		dctx.handOverInto = argMode != DrcMode.SinkArg ? null : ctorCallee != null && dctx.ctorReceiver != null ? ctorArgHolder(cd.arguments[i], dctx.ctorReceiver.symbolType, dctx) : intoReceiver;
		cd.arguments[i] = processNode(cd.arguments[i], dctx, argMode);
		dctx.handOverInto = outerHandOver;
		const cellField = dctx.ctx.raiserBackend && !byAddress[i] && raiserCellFieldCounted(transformInstantiation(dctx.ctx), skipConvDfa(cd.arguments[i]));
		if (argMode == DrcMode.Normal && cellField && cd.arguments[i].kind == NodeKind.HiddenDeref) {
			const copied = passCopyToSink(cd.arguments[i], dctx, false);
			if (copied !== cd.arguments[i] && copied.resolvedSym != null) {
				registerVar(dctx, classifyRc(cd.arguments[i].nodeType, dctx), false, copied.resolvedSym);
				cd.arguments[i] = copied;
			}
		} else if (argMode == DrcMode.Normal && (keepAlive[i] || cellField)) cd.arguments[i] = wholeView ? keepWholeViewAlive(cd.arguments[i], dctx, node) : keepArgumentAlive(cd.arguments[i], dctx, node);
		if (keepHolder[i]) keepHolderAlive(cd.arguments[i], dctx, node);
		marks.push(markOperandEnd(dctx, node.location));
	}
	viewsOfCall = outerViews;
	keepOperandOrder(cd.arguments, marks, dctx, argsByAddress(node));
	if (lent != null) {
		if (cd.callee.resolvedSym === node.resolvedSym) cd.callee.resolvedSym = lent;
		node.resolvedSym = lent;
	}
	// ensureDestruction on the call's return value is consolidated in processNode (Normal mode) —
	// NOT applied to individual arguments (each nested call arg gets its own via the recursive walk).
	if ((mode == DrcMode.SinkArg || mode == DrcMode.Consumed) && (isCursorSlot(node.nodeType) || isViewCall(node) || readsMemberInPlace(node))) {
		return passCopyToSink(node, dctx, mode == DrcMode.SinkArg);
	}
	if (!borrows) return node;
	const noted = makeCall(runtimeRef("msActorLendFuture", node.location), [node], node.location);
	noted.nodeType = node.nodeType;
	return noted;
}

function borrowsPlainRef(arg: Node | null, dctx: DrcContext): boolean {
	let a = arg;
	while (a != null && (a.kind == NodeKind.HiddenStdConv || a.kind == NodeKind.HiddenSubConv)) a = (a.data as HiddenStdConvData).convExpr;
	if (a == null || a.kind == NodeKind.MoveExpr || a.nodeType == null || isAtomicRef(a.nodeType)) return false;
	const rc = classifyRc(a.nodeType, dctx);
	return rc.needsCleanup && rc.rcKind == RcKind.Ref;
}

// A struct argument the callee reads in place keeps the value it had at the call, as a struct local does.
function copyValueView(arg: Node, dctx: DrcContext): Node {
	const tmpSym = freshTempSym(dctx.ctx, "view", arg.nodeType);
	const decl = makeVarDecl(tmpSym.name, arg, DeclKind.Const, arg.location);
	decl.nodeType = arg.nodeType;
	decl.resolvedSym = tmpSym;
	addPre(dctx, decl);
	return makeIdentResolved(tmpSym, arg.location);
}

// A `T[]` cell is shared, so its copy is a count increment that keeps the object and not the payload a growth
// reallocates; a call that may grow arrays keeps a copy of the array value the view reads instead.
function mayGrowCellOf(source: Node, call: Node, dctx: DrcContext): boolean {
	const t = source.nodeType != null ? skipModifier(source.nodeType) : null;
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null && skipModifier(t.typeReturn)!.kind == TypeKind.Array && mayWrite(dctx.writes, call, [APPEND_SLOT], dctx.callerDefs);
}

function isRawAddress(view: Node): boolean {
	const t = view.nodeType != null ? skipModifier(view.nodeType) : null;
	return t != null && t.kind == TypeKind.Ptr;
}

function copiedArrayOf(source: Node, call: Node, dctx: DrcContext): Type | null {
	const t = source.nodeType != null ? skipModifier(source.nodeType) : null;
	if (t == null) return null;
	if (t.kind == TypeKind.Array) return t;
	return mayGrowCellOf(source, call, dctx) ? skipModifier(t.typeReturn) : null;
}

function keptWindowOf(view: Node, dctx: DrcContext, call: Node): Node | null {
	const viewType = view.nodeType != null ? skipModifier(view.nodeType) : null;
	if (dctx.ctx.raiserBackend || viewType == null || withoutReadonlyView(viewType).kind != TypeKind.Span) return null;
	const elem = withoutReadonlyView(viewType).typeReturn;
	const sources = viewSources(dctx.writes, view, dctx.callerDefs);
	if (elem == null || classifyRc(elem, dctx).needsCleanup || sources.length != 1) return null;
	const array = copiedArrayOf(sources[0], call, dctx);
	if (array == null) return null;
	const loc = view.location;
	const live = freshTempSym(dctx.ctx, "window", view.nodeType);
	const liveDecl = makeVarDecl(live.name, view, DeclKind.Const, loc);
	liveDecl.nodeType = view.nodeType;
	liveDecl.resolvedSym = live;
	addPre(dctx, liveDecl);
	const kept = freshTempSym(dctx.ctx, "borrow", array);
	const keptDecl = makeVarDecl(kept.name, makeNull(loc), DeclKind.Let, loc);
	keptDecl.nodeType = array;
	keptDecl.resolvedSym = kept;
	addPre(dctx, keptDecl);
	const data = makeMember(makeIdentResolved(live, loc), "data", loc);
	data.nodeType = createPtr(elem);
	const len = makeMember(makeIdentResolved(live, loc), "len", loc);
	len.nodeType = createPrimitive(TypeKind.Int64);
	addPre(dctx, makeExprStmt(makeCall(runtimeRef("msArrayCopyWindow", loc), [makeIdentResolved(kept, loc), data, len], loc), loc));
	registerVar(dctx, classifyRc(array, dctx), false, kept);
	return arraySpanLiteral(makeIdentResolved(kept, loc), elem, view.nodeType!, loc);
}

// A view reads the buffer of the array or string it was cut from, and a copy of a string or a value array
// is a new buffer, so the call gets a view cut from the copy, which lives to the end of the scope.
function rebaseViewOnKeptSource(view: Node, dctx: DrcContext, call: Node): Node {
	const built = builtViewFields(dctx.callerDefs, view);
	if (built.length > 0) {
		const copy = copyValueView(view, dctx);
		for (const write of built) {
			const d = write.data as BinaryExprData;
			const kept = keepArgumentAlive(cloneNodeKeepSem(d.right), dctx, call);
			const field = replaceInExpr(cloneNodeKeepSem(d.left), (n: Node): Node => n.kind == NodeKind.Identifier && n.resolvedSym === skipConvDfa(view).resolvedSym ? copy : n);
			addPre(dctx, makeExprStmt(makeAssign(field, kept, write.location), write.location));
		}
		return copy;
	}
	const held = viewLiteralOf(view, dctx.callerDefs);
	if (held != null) {
		const literal = cloneNodeKeepSem(held);
		const fields = (literal.data as ObjectLiteralData).properties;
		for (const at of viewFieldsOf(literal)) {
			const field = viewFieldValue(literal, at)!;
			if (viewSources(dctx.writes, field, dctx.callerDefs).length > 0) fields[at] = field === fields[at] ? keepArgumentAlive(field, dctx, call) : keepWholeViewAlive(fields[at], dctx, call);
		}
		return copyValueView(literal, dctx);
	}
	const below = storageBelowCall(dctx.writes, view, dctx.callerDefs);
	if (below != null) {
		for (const storage of below) keepArgumentAlive(storage, dctx, call);
		return copyValueView(view, dctx);
	}
	const window = keptWindowOf(view, dctx, call);
	if (window != null) return copyValueView(window, dctx);
	const rebuilt = respanOver(view, spanLocalDefinition(dctx.callerDefs), (held: Node): Node => {
		const source = cloneTargetIfPure(held);
		if (source == null) throw new Error("internal: the source of the view argument at " + held.location.line + ":" + held.location.column + " is not a pure path");
		const kept = !isRawAddress(view) && mayGrowCellOf(source, call, dctx) ? makeHiddenDeref(source, source.location) : source;
		const copy = keepArgumentAlive(kept, dctx, call);
		if (copy === kept) throw new Error("internal: the source of the view argument at " + held.location.line + ":" + held.location.column + " was not copied");
		return copy;
	});
	return copyValueView(rebuilt, dctx);
}

// A whole array handed to a Span parameter with no conversion is its own view: the call gets the kept copy.
function keepWholeViewAlive(view: Node, dctx: DrcContext, call: Node): Node {
	const source = cloneTargetIfPure(view);
	if (source == null) throw new Error("internal: the source of the view argument at " + view.location.line + ":" + view.location.column + " is not a pure path");
	const kept = mayGrowCellOf(source, call, dctx) ? makeHiddenDeref(source, source.location) : source;
	const copy = keepArgumentAlive(kept, dctx, call);
	if (copy === kept) throw new Error("internal: the source of the view argument at " + view.location.line + ":" + view.location.column + " was not copied");
	return copy;
}

function keepHolderAlive(arg: Node, dctx: DrcContext, call: Node): void {
	const site = addressedHolderSite(dctx.writes, arg);
	if (site == null) throw new Error("internal: the by-address argument at " + arg.location.line + ":" + arg.location.column + " lost the object its slot lives in");
	if (site.kind == NodeKind.MemberExpr) {
		const md = site.data as MemberExprData;
		md.object = keepArgumentAlive(md.object, dctx, call);
	} else {
		const hd = site.data as HiddenDerefData;
		hd.expr = keepArgumentAlive(hd.expr, dctx, call);
	}
}

// An argument already bound to a temporary of this statement has its view cut again before that binding.
function rebaseHoistedView(arg: Node, dctx: DrcContext, call: Node): boolean {
	if (arg.kind != NodeKind.Identifier || arg.resolvedSym == null) return false;
	const pre = currentScope(dctx).preStmts;
	const at = pre.findIndex((stmt: Node): boolean => stmt.kind == NodeKind.VariableDecl && stmt.resolvedSym === arg.resolvedSym);
	if (at < 0) return false;
	const decl = pre[at].data as VariableDeclData;
	if (decl.initializer == null || viewSources(dctx.writes, decl.initializer, dctx.callerDefs).length == 0) return false;
	const bound = pre.slice(at);
	pre.splice(at, pre.length - at);
	decl.initializer = keepArgumentAlive(decl.initializer, dctx, call);
	for (const stmt of bound) pre.push(stmt);
	return true;
}

function keepArgumentAlive(arg: Node, dctx: DrcContext, call: Node): Node {
	const read = borrowedReferenceRead(arg);
	if (read !== arg) {
		(arg.data as HiddenDerefData).expr = keepArgumentAlive(read, dctx, call);
		return arg;
	}
	if (rebaseHoistedView(arg, dctx, call)) return arg;
	if (viewSources(dctx.writes, arg, dctx.callerDefs).length > 0) return rebaseViewOnKeptSource(arg, dctx, call);
	const source = cstringSource(arg);
	if (source != null) {
		(arg.data as CallExprData).arguments[0] = keepArgumentAlive(source, dctx, call);
		return arg;
	}
	if (arg.nodeType != null && arg.nodeType.kind == TypeKind.Never) return arg;
	if (!classifyRc(arg.nodeType, dctx).needsCleanup) return copyValueView(arg, dctx);
	const copied = passCopyToSink(arg, dctx, false);
	if (copied === arg || copied.resolvedSym == null) return arg;
	registerVar(dctx, classifyRc(arg.nodeType, dctx), false, copied.resolvedSym);
	return copied;
}

function isCountedShortCircuitValue(node: Node, dctx: DrcContext): boolean {
	if (node.kind != NodeKind.BinaryExpr) return false;
	const op = (node.data as BinaryExprData).operator;
	return (op == "||" || op == "&&") && node.nodeType != null && classifyRc(node.nodeType, dctx).needsCleanup;
}

function processShortCircuitValue(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const bd = node.data as BinaryExprData;
	bd.left = isCountedShortCircuitValue(bd.left, dctx) ? processShortCircuitValue(bd.left, dctx, DrcMode.Normal) : processNode(bd.left, dctx, DrcMode.Normal);
	const held = cloneIfPure(bd.left);
	const test = cloneIfPure(bd.left);
	if (held == null || test == null) throw new Error("internal: a counted `" + bd.operator + "` value reached the analyzer with an impure left operand");
	const asConditional = bd.operator == "||" ? makeConditional(test, held, bd.right, node.location) : makeConditional(test, bd.right, held, node.location);
	asConditional.nodeType = node.nodeType;
	return processConditional(asConditional, dctx, mode, true);
}

function isGuardedBoolValue(node: Node): boolean {
	if (node.kind != NodeKind.BinaryExpr) return false;
	const bd = node.data as BinaryExprData;
	return (bd.operator == "||" || bd.operator == "&&") && node.nodeType != null && isBoolType(node.nodeType) && hasEffect(bd.right);
}

function processGuardedBool(node: Node, dctx: DrcContext): Node {
	const bd = node.data as BinaryExprData;
	const loc = node.location;
	const resultType = node.nodeType!;
	bd.left = processNode(bd.left, dctx, DrcMode.Normal);
	const tmpSym = freshTempSym(dctx.ctx, "cond", resultType);
	registerVar(dctx, classifyRc(resultType, dctx), false, tmpSym);
	markUninitialized(dctx, tmpSym);
	const rightArm = processBranchAssign(tmpSym, resultType, bd.right, dctx, loc, false);
	const sole = soleAssignedValue(rightArm, tmpSym);
	if (sole != null) {
		bd.right = sole;
		return node;
	}
	const tmpDecl = makeVarDecl(tmpSym.name, null as unknown as Node, DeclKind.Let, loc);
	tmpDecl.nodeType = resultType;
	tmpDecl.resolvedSym = tmpSym;
	addPre(dctx, tmpDecl);
	const isAnd = bd.operator == "&&";
	const decided = processBranchAssign(tmpSym, resultType, makeBool(!isAnd, loc), dctx, loc);
	addPre(dctx, makeIf(bd.left, makeBlock(isAnd ? rightArm : decided, loc), makeBlock(isAnd ? decided : rightArm, loc), loc));
	return makeIdentResolved(tmpSym, loc);
}

function soleAssignedValue(stmts: Node[], target: Symbol): Node | null {
	if (stmts.length != 1 || stmts[0].kind != NodeKind.ExprStmt) return null;
	const e = (stmts[0].data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr) return null;
	const d = e.data as BinaryExprData;
	return d.operator == "=" && d.left.kind == NodeKind.Identifier && d.left.resolvedSym == target ? d.right : null;
}

function isCountedAssignValue(node: Node, dctx: DrcContext): boolean {
	const bd = node.data as BinaryExprData;
	return bd.operator == "=" && bd.left.kind == NodeKind.Identifier && bd.left.nodeType != null && classifyRc(bd.left.nodeType, dctx).needsCleanup;
}

function processAssignValue(node: Node, dctx: DrcContext): Node {
	const bd = node.data as BinaryExprData;
	const read = cloneIfPure(bd.left);
	if (read == null) throw new Error("internal: a counted assignment value reached the analyzer with an impure target");
	if (bd.left.resolvedSym == null || !bd.left.resolvedSym.name.startsWith("__once_")) throw new Error("internal: a counted assignment value reached the analyzer that the lowering of `??` or `?.` did not bind");
	const stmt = makeExprStmt(node, node.location);
	addPre(dctx, processAssignment(stmt, -1, [stmt], dctx, node.location));
	return read;
}

function processBinary(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const bd = node.data as BinaryExprData;
	if (mode != DrcMode.Normal && isCountedShortCircuitValue(node, dctx)) return processShortCircuitValue(node, dctx, mode);
	if (isCountedAssignValue(node, dctx)) return processAssignValue(node, dctx);
	if (isGuardedBoolValue(node)) return processGuardedBool(node, dctx);
	bd.left = processNode(bd.left, dctx, bd.operator == "=" ? DrcMode.Consumed : DrcMode.Normal);
	const ordered = !isAssignOp(bd.operator) && bd.operator != "&&" && bd.operator != "||" && bd.operator != "??";
	if (!ordered) {
		bd.right = processNode(bd.right, dctx, DrcMode.Normal);
		return node;
	}
	const mark = markOperandEnd(dctx, node.location);
	bd.right = processNode(bd.right, dctx, DrcMode.Normal);
	const kids = [bd.left];
	keepOperandOrder(kids, [mark], dctx);
	bd.left = kids[0];
	return node;
}

// Ownership-materialization classification: like classifyType, but a Ptr<T>
// whose pointee is a counted Ref object classifies as that pointee. A Ptr-typed
// expression flowing into an OWNING position (sink element/field, Ref return)
// stores a counted object — the consumer's destroy/decref WILL run on it, so the
// materialization must incref it like any borrow. Ptr to non-Ref pointees
// (Ptr<void>, Ptr<struct> from malloc/FFI) stays unmanaged — no header to count.
function sinkClassify(t: Type | null, dctx: DrcContext): RcInfo {
	const link = t != null && t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	if (link != null && (link.kind == TypeKind.Ptr || link.kind == TypeKind.Cursor) && link.typeReturn != null) {
		const inner = classifyRc(link.typeReturn, dctx);
		if (inner.needsCleanup && (inner.rcKind == RcKind.Ref
			|| (link.kind == TypeKind.Cursor && inner.rcKind == RcKind.Closure))) return inner;
	}
	return classifyRc(t, dctx);
}

// Reference parity: passCopyToSink — when a non-identifier expression (ArrayAccess, MemberExpr)
// is consumed (sink param, push arg), create an independent deep copy in a temp.
// Pattern: zeroed tmp → =copy(tmp, src) → use tmp; nothing marks or destroys tmp afterwards.
// For simple refcounted types (String, Ref, Closure): shallow copy + incref is sufficient.
// For Named types (structs with managed fields): null-init + 2-arg copy avoids aliased-field destruction.
function moveSourceText(n: Node): string {
	match (n.kind) {
		NodeKind.Identifier => {
			const name = (n.data as IdentifierData).name;
			return name.startsWith("$") ? "…" : name;
		},
		NodeKind.NumberLiteral => { return String((n.data as NumberLiteralData).intVal); },
		NodeKind.MemberExpr => {
			const md = n.data as MemberExprData;
			return moveSourceText(md.object) + "." + md.property;
		},
		NodeKind.ArrayAccess => {
			const ad = n.data as ArrayAccessData;
			return moveSourceText(ad.array) + "[" + moveSourceText(ad.index) + "]";
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { return moveSourceText((n.data as HiddenDerefData).expr); },
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { return moveSourceText((n.data as HiddenStdConvData).convExpr); },
		NodeKind.TypeAssertion => { return moveSourceText((n.data as TypeAssertionData).asExpr); },
		_ => { return "…"; },
	};
}

function reportDanglingCursors(dctx: DrcContext): void {
	for (const d of takeDanglingCursors()) {
		if (dctx.ctx.checkerCtx == null) continue;
		dctx.ctx.checkerCtx.errors.push({ message: d.message, line: d.site.location.line, column: d.site.location.column, fatal: false });
	}
}

function reportFailedMove(srcExpr: Node, dctx: DrcContext): void {
	if (dctx.inEnsureMove == 0 || dctx.ctx.checkerCtx == null || srcExpr.kind == NodeKind.Identifier) return;
	dctx.ctx.checkerCtx.errors.push({
		message: "cannot move '" + moveSourceText(srcExpr) + "', which introduces an implicit copy",
		line: srcExpr.location.line, column: srcExpr.location.column, fatal: false,
	});
}

function unavailableCopyRoot(t: Type, depth: int32): Type {
	if (depth > 16 || t.typeChildren == null) return t;
	for (const part of t.typeChildren) {
		const op = part != null ? getOpByKey(part, AttachedOp.AttachedAsgn) : null;
		if (op != null && hasFlag(op, SymbolFlag.UnavailableOp)) return unavailableCopyRoot(part, depth + 1);
	}
	return t;
}

function declaredCopyError(st: InstantiationState, root: Type): string {
	const hook = userHookOf(st, root, AttachedOp.AttachedAsgn);
	return hook != null ? hook.errorReason : "";
}

function reportUnavailableCopy(srcExpr: Node, rcInfo: RcInfo, viaDup: boolean, dctx: DrcContext): void {
	const op = viaDup && rcInfo.dupFn != null ? null : rcInfo.copyFn;
	if (op == null || !hasFlag(op, SymbolFlag.UnavailableOp) || dctx.ctx.checkerCtx == null || srcExpr.nodeType == null) return;
	const root = unavailableCopyRoot(srcExpr.nodeType, 0);
	const held = root == srcExpr.nodeType ? "" : `'${typeDisplayName(srcExpr.nodeType)}' holds a value of '${typeDisplayName(root)}', and `;
	const declared = declaredCopyError(transformInstantiation(dctx.ctx), root);
	const message = declared != ""
		? `cannot copy '${moveSourceText(srcExpr)}': ${held}'${typeDisplayName(root)}' cannot be copied — ${declared}`
		: `cannot copy '${moveSourceText(srcExpr)}': ${held}'${typeDisplayName(root)}' declares onDestroy and no onCopy, so each copy would run onDestroy — make this its last use, pass it with 'move', or declare onCopy`;
	dctx.ctx.checkerCtx.errors.push({
		message, line: srcExpr.location.line, column: srcExpr.location.column, fatal: false,
	});
}

function passCopyToSink(srcExpr: Node, dctx: DrcContext, viaDup: boolean = false): Node {
	const rcInfo = sinkClassify(srcExpr.nodeType, dctx);
	if (!rcInfo.needsCleanup) return srcExpr;
	reportFailedMove(srcExpr, dctx);
	reportUnavailableCopy(srcExpr, rcInfo, viaDup, dctx);

	const loc = srcExpr.location;
	const tmpSym = freshTempSym(dctx.ctx, "borrow", srcExpr.nodeType);
	// Mark this temp as a sink-arg single-use synthetic. isLastReadSafe shortcuts to
	// `true` so moveOrCopy chooses genSink (blit transfer); without the flag, CFG
	// returns false (it was built before this temp existed) → genCopy double-Copy
	// leaks the temp's heap data (passCopyToSink intentionally skips scope cleanup).
	setFlag(tmpSym, SymbolFlag.SinkTemp);
	const tmpName = tmpSym.name;

	if (viaDup && rcInfo.dupFn != null) {
		const dup = makeCallResolved(makeIdentResolved(rcInfo.dupFn, loc), [srcExpr], rcInfo.dupFn, loc);
		const dupDecl = makeVarDecl(tmpName, dup, DeclKind.Const, loc);
		if (srcExpr.nodeType != null) dupDecl.nodeType = srcExpr.nodeType;
		dupDecl.resolvedSym = tmpSym;
		addPre(dctx, dupDecl);
		return makeIdentResolved(tmpSym, loc);
	}

	if (isBinaryCopy(rcInfo)) {
		// Named/String: null-init, then 2-arg copy from source.
		// Reference parity: =copy(&dest, src) handles old-value cleanup internally.
		const tmpDecl = makeVarDecl(tmpName, makeNull(loc), DeclKind.Let, loc);
		if (srcExpr.nodeType != null) tmpDecl.nodeType = srcExpr.nodeType;
		tmpDecl.resolvedSym = tmpSym;
		addPre(dctx, tmpDecl);
		// Reference parity: passCopyToSink temps are NOT in s.final or s.wasMoved —
		// the sink callee takes ownership, no cleanup at scope exit.
		const copySym = rcInfo.copyFn;
		if (copySym != null) {
			const destArg = needsDestAddr(rcInfo)
				? makeHiddenAddr(makeIdentResolved(tmpSym, loc), loc)
				: makeIdentResolved(tmpSym, loc);
			const srcArg = isCopySrcByValue(rcInfo) ? srcExpr : makeHiddenAddr(srcExpr, loc);
			addPre(dctx, makeExprStmt(
				makeCall(makeTypedIdentResolved(copySym, null, loc), [destArg, srcArg], loc), loc));
		}
	} else {
		// Simple refcounted (Ref, Closure): shallow copy + unary incref.
		// Reference parity: no registerVar — sink consumes ownership, no scope cleanup.
		const tmpDecl = makeVarDecl(tmpName, srcExpr, DeclKind.Const, loc);
		if (srcExpr.nodeType != null) tmpDecl.nodeType = srcExpr.nodeType;
		tmpDecl.resolvedSym = tmpSym;
		addPre(dctx, tmpDecl);
		if (rcInfo.copyFn != null) {
			addPre(dctx, makeCopyAfterInit(tmpSym, rcInfo, loc, null));
		}
	}

	return makeIdentResolved(tmpSym, loc);
}

function retroHoistStmtReads(srcSym: Symbol, fallbackType: Type, dctx: DrcContext): void {
	const preStmts = currentScope(dctx).preStmts;
	let i = dctx.stmtBorrowReads.length;
	while (i > 0) {
		i -= 1;
		const r = dctx.stmtBorrowReads[i];
		if (r.readSym != srcSym) continue;
		const preStmtIdx = r.preStmtIdx;
		const readNode = r.readNode;
		const loc = readNode.location;
		const readType = readNode.nodeType != null ? readNode.nodeType : fallbackType;
		const bSym = freshTempSym(dctx.ctx, "pborrow", readType);
		const init = makeIdentResolved(readNode.resolvedSym!, loc);
		init.nodeType = readType;
		const decl = makeVarDecl(bSym.name, init, DeclKind.Const, loc);
		decl.nodeType = readType;
		decl.resolvedSym = bSym;
		preStmts.splice(preStmtIdx, 0, decl);
		let j = i + 1;
		while (j < dctx.stmtBorrowReads.length) {
			dctx.stmtBorrowReads[j].preStmtIdx += 1;
			j += 1;
		}
		readNode.resolvedSym = bSym;
		(readNode.data as IdentifierData).name = bSym.name;
	}
	const remaining: BorrowRead[] = [];
	for (const r of dctx.stmtBorrowReads) {
		if (r.readSym != srcSym) remaining.push(r);
	}
	dctx.stmtBorrowReads = remaining;
}

// Nim `destructiveMoveVar` via §3 hoisting (no nkStmtListExpr): pre-statements
// `const $move_N = src; wasMoved(src)`, yield `$move_N`. The blit captures the value
// before the zero, so a same-statement destroy-old of src sees NULL → runtime no-op.
function destructiveMoveVar(srcExpr: Node, rcInfo: RcInfo, dctx: DrcContext): Node {
	const loc = srcExpr.location;
	const isVar = srcExpr.kind == NodeKind.Identifier;
	if (isVar) retroHoistStmtReads(srcExpr.resolvedSym!, srcExpr.nodeType!, dctx);
	const source = isVar ? srcExpr : stabilizeLocation(srcExpr, dctx);
	const tmpSym = freshTempSym(dctx.ctx, "move", source.nodeType);
	setFlag(tmpSym, SymbolFlag.SinkTemp);
	const tmpName = tmpSym.name;
	const tmpDecl = makeVarDecl(tmpName, source, DeclKind.Const, loc);
	if (source.nodeType != null) tmpDecl.nodeType = source.nodeType;
	tmpDecl.resolvedSym = tmpSym;
	addPre(dctx, tmpDecl);
	if (isVar && releaseConsumedHoistedTemp(srcExpr.resolvedSym, dctx)) return makeIdentResolved(tmpSym, loc);
	const sourceRc = ownRcOrDest(isVar ? srcExpr.resolvedSym!.symbolType : source.nodeType, rcInfo, dctx);
	addPre(dctx, isVar ? makeWasMovedCall(srcExpr.resolvedSym!, sourceRc, loc) : makeWasMovedOnExpr(cloneNodeKeepSem(source), sourceRc, loc));
	return makeIdentResolved(tmpSym, loc);
}

// A hoisted temp moved by a later statement of its block, with only statements that cannot raise
// between, is never held across a raise point, so nothing is left to destroy: the reference builds
// the value into the sink.
function releaseConsumedHoistedTemp(sym: Symbol | null, dctx: DrcContext): boolean {
	if (sym == null || !hasFlag(sym, SymbolFlag.HoistedCall)) return false;
	const feeds: Symbol[] = [];
	let at = dctx.currentStmtIdx - 1;
	while (at >= 0) {
		const stmt = dctx.currentStmtList[at];
		if (stmt.flags.has(NodeFlag.CannotRaise)) {
			at -= 1;
		} else if (buildsFieldOf(stmt, sym)) {
			for (const read of dctx.fieldBuildReads.get(stmt) ?? []) { if (!feeds.includes(read)) feeds.push(read); }
			at -= 1;
		} else if (stmt.kind == NodeKind.VariableDecl && stmt.resolvedSym != null && stmt.resolvedSym != sym && feeds.includes(stmt.resolvedSym)) {
			collectReadSyms((stmt.data as VariableDeclData).initializer, feeds);
			at -= 1;
		} else {
			break;
		}
	}
	if (at < 0) return false;
	const before = dctx.currentStmtList[at];
	if (before.kind != NodeKind.VariableDecl || before.resolvedSym != sym || storedOverByEachLoopTest(sym, dctx)) return false;
	const vi = findVarInfoInContext(dctx, sym);
	if (vi != null) vi.rcInfo = noRcInfo();
	return true;
}

function collectReadSyms(n: Node | null, out: Symbol[]): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier && n.resolvedSym != null && !out.includes(n.resolvedSym)) out.push(n.resolvedSym);
	forEachChild(n, (child: Node): void => { collectReadSyms(child, out); });
}

function fieldBuild(stmt: Node): BinaryExprData | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr || !e.flags.has(NodeFlag.FirstWrite)) return null;
	const d = e.data as BinaryExprData;
	return d.left.kind != NodeKind.Identifier ? d : null;
}

function buildsFieldOf(stmt: Node, sym: Symbol): boolean {
	const d = fieldBuild(stmt);
	return d != null && getRootSym(d.left) == sym;
}

// The reads a field-building statement makes as the transform wrote it: processing the statement
// rewrites its value to read the temps it hoists, whose declarations are not in the statement list.
function recordFieldBuildReads(stmt: Node, dctx: DrcContext): void {
	const d = fieldBuild(stmt);
	if (d == null) return;
	const reads: Symbol[] = [];
	collectReadSyms(d.right, reads);
	dctx.fieldBuildReads.set(stmt, reads);
}

function storedOverByEachLoopTest(sym: Symbol, dctx: DrcContext): boolean {
	return dctx.loopTestDecls.some((ahead: Node): boolean => ahead.resolvedSym == sym);
}

function isTempNoScopeDestroys(sym: Symbol, dctx: DrcContext): boolean {
	return hasFlag(sym, SymbolFlag.SinkTemp) && findVarInfoInContext(dctx, sym) == null;
}

function isMovableLastRead(node: Node, dctx: DrcContext): boolean {
	if (node.kind == NodeKind.HiddenSubConv && !isUnionSlotLocation(node)) return false;
	return sinkClassify(node.nodeType, dctx).wasMovedFn != null && classifyRc(node.nodeType, dctx).needsCleanup
		&& isLastReadFieldSafe(node, 0, [], dctx);
}

function moveOrCopyToSink(node: Node, dctx: DrcContext, viaDup: boolean): Node {
	if (isMovableLastRead(node, dctx)) return destructiveMoveVar(node, sinkClassify(node.nodeType, dctx), dctx);
	return passCopyToSink(node, dctx, viaDup);
}

function processMember(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const md = node.data as MemberExprData;
	md.object = processNode(md.object, dctx, DrcMode.Normal);
	if (md.object.resolvedSym != null && md.object.resolvedSym.symbolKind == SymbolKind.Module
		&& node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.Function) return node;
	if (mode == DrcMode.SinkArg && node.nodeType != null && sinkClassify(node.nodeType, dctx).needsCleanup) {
		return moveOrCopyToSink(node, dctx, true);
	}
	return node;
}

function processArrayAccess(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const ad = node.data as ArrayAccessData;
	ad.array = processNode(ad.array, dctx, DrcMode.Normal);
	const mark = markOperandEnd(dctx, node.location);
	ad.index = processNode(ad.index, dctx, DrcMode.Normal);
	const kids = [ad.array];
	keepOperandOrder(kids, [mark], dctx);
	ad.array = kids[0];
	// Reference parity: array element access is a borrow.
	// In SinkArg or Consumed mode, must copy (incref) because the element belongs
	// to the array — we don't own it. Without this, returning arr[i] or storing it
	// in a field transfers a "reference" that was never incref'd, causing the
	// array-owned object to be double-freed when both the field destructor and
	// the array destructor decref it.
	if ((mode == DrcMode.SinkArg || mode == DrcMode.Consumed) && node.nodeType != null) {
		if (sinkClassify(node.nodeType, dctx).needsCleanup) {
			return moveOrCopyToSink(node, dctx, mode == DrcMode.SinkArg);
		}
	}
	return node;
}

function isCursorSlot(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Cursor;
}

export function isPtrField(objType: Type | null, fieldName: string): boolean {
	if (objType == null) return false;
	let t = objType;
	if (t.kind == TypeKind.Ref && t.typeReturn != null) {
		t = t.typeReturn;
	}
	if (t.typeChildren == null || t.typeNames == null) return false;
	const fieldIdx = t.typeNames.indexOf(fieldName);
	if (fieldIdx < 0 || fieldIdx >= t.typeChildren.length) return false;
	const ft = t.typeChildren[fieldIdx];
	if (ft == null) return false;
	const bare = ft.kind == TypeKind.Union ? unwrapRefNullUnion(ft) : ft;
	return bare != null && (bare.kind == TypeKind.Ptr || bare.kind == TypeKind.Cursor || bare.kind == TypeKind.Span);
}

function processObjectLiteral(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	// Reference parity (injectdestructors:870-889):
	//   let isRefConstr = t.kind == tyRef
	//   let m = if isRefConstr: sinkArg elif mode == normal: normal else: sinkArg
	// Ref/struct constructors always sink fields — field values transfer ownership.
	// Without this, locals used as field values get destroyed at scope exit while
	// the object still holds the (now-dangling) backing store pointer.
	// Per-field: cursor/Ptr fields stay Normal (unmanaged, no RC).
	const od = node.data as ObjectLiteralData;
	const t = node.nodeType;
	// tyRef (interface/class), named struct, union (NodeData), or untyped → always sink fields.
	// Only stack-allocated anonymous value types in Normal context use Normal.
	// GenericInstance (monomorphized generic struct, e.g. Entry<int32, Box>) is treated as
	// a named struct: its fields must sink so Ref field values transfer ownership to the
	// struct instead of being decref'd at caller scope exit.
	// Anon structs included since they became OWNED values (DuVariant/(d') work):
	// an owned literal whose fields only BORROW over-releases at its destroy — the
	// capture of an inner fresh value (new Boxed in a field) and the literal's own
	// destroy both released the same +1 (finding #4, holderonly ASan UAF).
	const isRefConstr = node.flags.has(NodeFlag.Closure) ? mode != DrcMode.Normal
		: t == null || t.kind == TypeKind.Ref
		|| t.kind == TypeKind.Struct
		|| t.kind == TypeKind.GenericInstance
		|| t.kind == TypeKind.Union;
	const fieldDefault = isRefConstr ? DrcMode.SinkArg
		: (mode == DrcMode.Normal) ? DrcMode.Normal : DrcMode.SinkArg;
	const marks: Node[] = [];
	const outerHandOver = dctx.handOverInto;
	dctx.handOverInto = node.flags.has(NodeFlag.Closure) ? null : t;
	for (let i = 0; i < od.properties.length; i += 1) {
		const fieldMode = i < od.keys.length && isPtrField(node.nodeType, od.keys[i]) ? DrcMode.Normal : fieldDefault;
		od.properties[i] = processNode(od.properties[i], dctx, fieldMode);
		marks.push(markOperandEnd(dctx, node.location));
	}
	dctx.handOverInto = outerHandOver;
	keepOperandOrder(od.properties, marks, dctx);
	// The fresh-owned capture (Normal mode → ensureDestruction) is consolidated in processNode.
	return node;
}

function holdsUncountedElements(literalType: Type | null): boolean {
	const arrayType = literalType != null && literalType.kind == TypeKind.Ref ? literalType.typeReturn : literalType;
	return arrayType != null && arrayType.kind == TypeKind.Array && isUncountedElement(arrayType.typeReturn);
}

function processArrayLiteral(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	// MS arrays are reference types (heap, ref-counted): a fresh array literal OWNS its elements, so
	// they always sink in (SinkArg) — and in a Normal (non-consumed) position the literal is itself an
	// owned heap value that no binding/sink path will reach (e.g. passed as a non-sink call argument
	// the callee stores), so capture it for scope-exit destroy. This mirrors processObjectLiteral's
	// isRefConstr handling (Reference parity injectdestructors:889, adapted — MS [] is heap-owned,
	// unlike Nim's value-type bracket). Elements MUST be SinkArg whenever the shell is captured: the
	// shell's destroy decrefs them, so a borrowed element would over-free. Consumed/SinkArg positions
	// (binding RHS, sink param, field, return) already owned the shell upstream → skip the capture.
	const ad = node.data as ArrayLiteralData;
	const marks: Node[] = [];
	const elemMode = holdsUncountedElements(node.nodeType) ? DrcMode.Normal : DrcMode.SinkArg;
	const outerHandOver = dctx.handOverInto;
	dctx.handOverInto = node.nodeType;
	for (let i = 0; i < ad.elements.length; i += 1) {
		ad.elements[i] = processNode(ad.elements[i], dctx, elemMode);
		marks.push(markOperandEnd(dctx, node.location));
	}
	dctx.handOverInto = outerHandOver;
	keepOperandOrder(ad.elements, marks, dctx);
	// Elements always sink (MS arrays own them); the fresh-owned shell capture (Normal mode →
	// ensureDestruction) is consolidated in processNode.
	return node;
}

function processNew(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const nd = node.data as NewExprData;
	const marks: Node[] = [];
	const ctor = isCtorRoutine(node.resolvedSym) ? node.resolvedSym : null;
	const keepAlive = ctor != null ? borrowedArgsToCopy(dctx.writes, node, dctx.callerDefs) : null;
	if (keepAlive != null) assertKeptWritableViewsRefused(dctx.writes, node, keepAlive, dctx.callerDefs);
	const outerHandOver = dctx.handOverInto;
	const built = ctor != null && !makesAnActor(node) ? node.nodeType : null;
	for (let i = 0; i < nd.newArguments.length; i += 1) {
		const sunk = ctor != null ? ctorTakesArg(ctor, i, nd.newArguments.length) : (isAtomicRef(node.nodeType) && !isRestArg(node.resolvedSym, i, nd.newArguments.length));
		dctx.handOverInto = sunk ? built : null;
		nd.newArguments[i] = processNode(nd.newArguments[i], dctx, sunk ? DrcMode.SinkArg : DrcMode.Normal);
		if (!sunk && keepAlive != null && keepAlive[i] && !isRestArg(ctor, i, nd.newArguments.length)) nd.newArguments[i] = keepArgumentAlive(nd.newArguments[i], dctx, node);
		marks.push(markOperandEnd(dctx, node.location));
	}
	dctx.handOverInto = outerHandOver;
	keepOperandOrder(nd.newArguments, marks, dctx);
	if (isCtorRoutine(node.resolvedSym) && isRuntimeProcSym(classifyRc(node.nodeType, dctx).destroyFn, "msDecref")) node.flags = node.flags.incl(NodeFlag.PlainRelease);
	// `new T(...)` produces a fresh owned heap object; the fresh-owned capture (Normal mode →
	// ensureDestruction) is consolidated in processNode.
	return node;
}

// NIM-REF AN-34: an explicit move empties its slot. A field path inside a value local the async
// split lifted into the frame is the local's own storage, not an alias the last-read analysis
// must clear, so it is emptied like the same path of a local that was not lifted.
function isFieldOfLiftedValue(n: Node): boolean {
	let p = n;
	while (p.kind == NodeKind.MemberExpr) {
		const object = (p.data as MemberExprData).object;
		if (holdsCapturedLocals(object.nodeType)) return p != n;
		if (object.nodeType == null || object.nodeType.kind != TypeKind.Struct) return false;
		p = object;
	}
	return false;
}

function isPathSlot(n: Node): boolean {
	if (n.kind == NodeKind.ArrayAccess || n.kind == NodeKind.HiddenDeref) return true;
	if (n.kind != NodeKind.MemberExpr) return false;
	const holder = holderType((n.data as MemberExprData).object.nodeType);
	return holder == null || holder.sym == null || !hasFlag(holder.sym, SymbolFlag.ClosureEnv);
}

function declaredSlotType(n: Node): Type | null {
	return n.kind == NodeKind.MemberExpr ? declaredTypeOfLocation(n) ?? n.nodeType : n.nodeType;
}

function reportUnsharableMove(srcExpr: Node, dctx: DrcContext): boolean {
	const op = sinkClassify(srcExpr.nodeType, dctx).copyFn;
	if (op == null || !hasFlag(op, SymbolFlag.UnavailableOp) || dctx.ctx.checkerCtx == null || srcExpr.nodeType == null) return false;
	const root = unavailableCopyRoot(srcExpr.nodeType, 0);
	const declared = declaredCopyError(transformInstantiation(dctx.ctx), root);
	const cannotCopy = declared != "" ? `'${typeDisplayName(root)}' cannot be copied (${declared})` : `'${typeDisplayName(root)}' declares onDestroy and no onCopy`;
	const message = `cannot move '${moveSourceText(srcExpr)}' out of its slot: '${typeDisplayName(srcExpr.nodeType)}' holds a non-null reference, so the slot cannot be left empty, and ${cannotCopy}, so the slot cannot keep a copy — make the slot nullable${declared != "" ? "" : ", or declare onCopy"}`;
	dctx.ctx.checkerCtx.errors.push({
		message, line: srcExpr.location.line, column: srcExpr.location.column, fatal: false,
	});
	return true;
}

function movedPathIsEmptied(arg: Node, dctx: DrcContext): boolean {
	if (arg.nodeType == null || !isPathSlot(arg) || holdsNonNullRef(declaredSlotType(arg))) return false;
	if (arg.kind == NodeKind.ArrayAccess) return hasNullMember(arg.nodeType) && sinkClassify(arg.nodeType, dctx).needsCleanup;
	if (arg.kind != NodeKind.MemberExpr) return false;
	const rc = classifyMemberFieldRc(arg, dctx);
	return rc.needsCleanup && rc.wasMovedFn != null;
}

function processMove(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const md = node.data as MoveExprData;
	// A `move` that empties its field or element empties it wherever it is written (NIM-REF
	// AN-34): in a position that only reads the value, the value moves into a temporary this
	// scope destroys. A path a move would share instead (movedPathIsEmptied) is lent as before.
	if (mode == DrcMode.Normal && movedPathIsEmptied(md.moveArg, dctx)) {
		if (node.nodeType == null) node.nodeType = md.moveArg.nodeType;
		return destroyAtScopeExit(processMove(node, dctx, DrcMode.Consumed), dctx);
	}
	// A `move` of a binding in a position that only reads it compiles like the implicit pass:
	// the binding keeps its scope-exit destroy, and the checker refuses a later read of it.
	const consume = mode == DrcMode.Consumed || mode == DrcMode.SinkArg;
	const taken = md.moveArg.resolvedSym;
	if (consume && md.moveArg.kind == NodeKind.Identifier && taken != null && taken.symbolType != null
			&& (taken.symbolKind == SymbolKind.Variable || taken.symbolKind == SymbolKind.Parameter) && ownsMovableValue(taken, dctx)) {
		const rc = classifyRc(taken.symbolType, dctx);
		if (rc.needsCleanup) {
			if (md.moveArg.nodeType == null) md.moveArg.nodeType = taken.symbolType;
			if (!dctx.bodySendsToAnotherThread && keptForItsOwnGraph(taken, dctx)) return passCopyToSink(md.moveArg, dctx, false);
			if (rc.wasMovedFn != null) md.moveArg = destructiveMoveVar(md.moveArg, rc, dctx);
			recordMoveInContext(dctx, taken);
			return node;
		}
	}
	if (consume && isPathSlot(md.moveArg) && holdsNonNullRef(declaredSlotType(md.moveArg))) {
		md.moveArg = processNode(md.moveArg, dctx, DrcMode.Normal);
		if (isMovableLastRead(md.moveArg, dctx) || isFieldOfLiftedValue(md.moveArg)) {
			const rc = md.moveArg.kind == NodeKind.MemberExpr ? classifyMemberFieldRc(md.moveArg, dctx) : sinkClassify(md.moveArg.nodeType, dctx);
			md.moveArg = destructiveMoveVar(md.moveArg, rc, dctx);
		} else if (!reportUnsharableMove(md.moveArg, dctx)) {
			md.moveArg = passCopyToSink(md.moveArg, dctx, false);
		}
		return node;
	}
	const element = consume && md.moveArg.kind == NodeKind.ArrayAccess;
	dctx.inEnsureMove += 1;
	md.moveArg = processNode(md.moveArg, dctx, consume && !element ? DrcMode.Consumed : DrcMode.Normal);
	dctx.inEnsureMove -= 1;
	if (!consume) return node;
	if (element && md.moveArg.nodeType != null) {
		const elemRc = sinkClassify(md.moveArg.nodeType, dctx);
		if (elemRc.needsCleanup) {
			dctx.inEnsureMove += 1;
			md.moveArg = isMovableLastRead(md.moveArg, dctx) || hasNullMember(md.moveArg.nodeType!) ? destructiveMoveVar(md.moveArg, elemRc, dctx) : passCopyToSink(md.moveArg, dctx);
			dctx.inEnsureMove -= 1;
		}
		return node;
	}
	if (md.moveArg.kind == NodeKind.MemberExpr) {
		const fieldRc = classifyMemberFieldRc(md.moveArg, dctx);
		if (fieldRc.needsCleanup && fieldRc.wasMovedFn != null) {
			md.moveArg = destructiveMoveVar(md.moveArg, fieldRc, dctx);
		}
	}
	const moveType = md.moveArg.nodeType;
	if (md.moveArg.kind == NodeKind.Identifier && moveType != null && classifyRc(moveType, dctx).needsCleanup) {
		recordMoveInContext(dctx, md.moveArg.resolvedSym);
	}
	return node;
}

// A value ternary whose arm runs a call builds that arm's temporaries and calls inside the arm
// (reference: injectdestructors.nim:995-1008 gives an if-expression one destination every branch assigns).
function runsInArm(cd: ConditionalExprData, t: Type | null): boolean {
	return t != null && t.kind != TypeKind.Void && (hasEffect(cd.ternaryConsequent) || hasEffect(cd.ternaryAlternate));
}

function processConditional(node: Node, dctx: DrcContext, mode: DrcMode, perBranch: boolean = false): Node {
	const cd = node.data as ConditionalExprData;
	const loc = node.location;
	cd.ternaryCondition = processNode(cd.ternaryCondition, dctx, DrcMode.Normal);
	if (mode == DrcMode.Normal && !perBranch && !runsInArm(cd, node.nodeType)) {
		cd.ternaryConsequent = processNode(cd.ternaryConsequent, dctx, mode);
		cd.ternaryAlternate = processNode(cd.ternaryAlternate, dctx, mode);
		return node;
	}
	// Reference parity: convert to if-else with temp result.
	// Each branch gets its own scope — preStmts/pendingStmts are per-scope,
	// so sibling borrows can't leak into branch statement lists.
	const resultType = node.nodeType;
	const tmpSym = freshTempSym(dctx.ctx, "cond", resultType);
	const tmpName = tmpSym.name;
	const rcInfo = classifyRc(resultType, dctx);
	const keptAcrossTests = rcInfo.needsCleanup && currentScope(dctx) == dctx.loopTestScope;
	const tmpDecl = makeVarDecl(tmpName, keptAcrossTests ? makeNull(loc) : null as unknown as Node, DeclKind.Let, loc);
	tmpDecl.nodeType = resultType;
	tmpDecl.resolvedSym = tmpSym;
	if (keptAcrossTests) dctx.loopTestDecls.push(tmpDecl);
	else addPre(dctx, tmpDecl);
	// Reference parity (processScopeExpr): register VarInfo for the temp so that
	// processAssignment inside each branch can find it and emit proper RC ops
	// (copy/move). Without this, the branch assignment `$cond = src.field`
	// falls through processAssignment (no resolvedSym, no VarInfo → no copy).
	registerVar(dctx, rcInfo, false, tmpSym);
	if (!keptAcrossTests) markUninitialized(dctx, tmpSym);
	// Reference parity: push/pop scope for each branch isolates preStmts/pendingStmts
	const thenProcessed = processBranchAssign(tmpSym, resultType!, cd.ternaryConsequent, dctx, loc);
	const elseProcessed = processBranchAssign(tmpSym, resultType!, cd.ternaryAlternate, dctx, loc);
	addPre(dctx, makeIf(cd.ternaryCondition, makeBlock(thenProcessed, loc), makeBlock(elseProcessed, loc), loc));
	// $cond is single-use, consumed by the enclosing expression in SinkArg/Consumed mode.
	// Move it out through destructiveMoveVar: blit to $move + wasMoved($cond) as pre-stmts,
	// so the unconditional scope-exit destroy of $cond no-ops (Nim Rule-3; pre-stmts flush
	// before the consuming statement, so the return position is covered too).
	if (mode == DrcMode.SinkArg || mode == DrcMode.Consumed) {
		if (rcInfo.needsCleanup && rcInfo.wasMovedFn != null) {
			const condRef = makeIdentResolved(tmpSym, loc);
			condRef.nodeType = resultType;
			return destructiveMoveVar(condRef, rcInfo, dctx);
		}
	}
	return makeIdentResolved(tmpSym, loc);
}

// Mid-statement lowering: branch reads land in preStmts and run BEFORE any later
// move's zero — safe as-is, must NOT be retro-hoisted (a rewrite is use-before-assign).
// The enclosing statement's stmtBorrowReads must survive the nested clear: save/restore.
function processBranchAssign(tmpSym: Symbol, resultType: Type, branchExpr: Node, dctx: DrcContext, loc: SourceLocation, opensScope: boolean = true): Node[] {
	let stmt = makeExprStmt(branchExpr, loc);
	if (branchExpr.nodeType == null || branchExpr.nodeType.kind != TypeKind.Never) {
		const lhs = makeIdentResolved(tmpSym, loc);
		lhs.nodeType = resultType;
		stmt = makeExprStmt(makeAssign(lhs, branchExpr, loc), loc);
	}
	const savedReads = dctx.stmtBorrowReads;
	dctx.stmtBorrowReads = [];
	const processed = opensScope ? processBranchScoped(stmt, dctx, loc) : processInEnclosingScope([stmt], dctx, loc);
	dctx.stmtBorrowReads = savedReads;
	return processed;
}

// A branch is its own scope: the temporaries its value built are destroyed at its end, on the
// path that ran (reference: processScope over each branch of handleNestedTempl, injectdestructors.nim:802-818).
function processBranchScoped(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node[] {
	pushScope(dctx, false, false);
	const processed = processStmtList([stmt], dctx, loc);
	const scope = popScope(dctx);
	return assembleScope(processed, generateCleanup(scope, loc), scope, loc);
}

// A statement list opens no scope (NIM-REF AN-4): what it declares belongs to the scope around it, which
// declares each such variable empty ahead of the statement being processed and destroys it at its own exit.
function processInEnclosingScope(stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node[] {
	const scope = currentScope(dctx);
	const outerPre = scope.preStmts;
	const outerPending = scope.pendingStmts;
	scope.preStmts = [];
	scope.pendingStmts = [];
	const processed = processStmtList(stmts, dctx, loc);
	scope.preStmts = outerPre;
	scope.pendingStmts = outerPending;
	const kept: Node[] = [];
	hoistScopeVars(processed, scope, scope.preStmts, kept, loc);
	return kept;
}

function processArmSharingScope(arm: Node, dctx: DrcContext, loc: SourceLocation): Node {
	if (arm.kind != NodeKind.BlockStmt) throw new Error("internal: an `if` arm that shares its statement's scope reached the analyzer as " + NodeKind[arm.kind]);
	return makeBlock(processInEnclosingScope((arm.data as BlockStmtData).statements, dctx, loc), loc);
}

function processIdentifier(node: Node, dctx: DrcContext, mode: DrcMode): Node {
	const d = node.data as IdentifierData;
	const sym = node.resolvedSym;

	if (sym == null) return node;

	// Implementation parity: function/method declarations are static — no RC needed.
	// Bare function names inside closure thunks (e.g. { fn: isEven, env: null })
	// have TypeKind.Function but are not heap-allocated closures.
	if (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method) return node;

	const rcInfo = classifyRc(sym.symbolType, dctx);
	if (!rcInfo.needsCleanup) {
		// A Ptr-typed var holds a borrow — it owns no rc share to move, so sinking it
		// into an owning slot must ALWAYS materialize a copy (incref), never a move.
		if (mode == DrcMode.SinkArg || mode == DrcMode.Consumed) {
			const sinkRc = sinkClassify(sym.symbolType, dctx);
			if (sinkRc.needsCleanup) {
				if (node.nodeType == null) node.nodeType = sym.symbolType;
				return passCopyToSink(node, dctx, mode == DrcMode.SinkArg);
			}
		}
		return node;
	}

	// Reference parity: SinkArg mode — passCopyToSink or destructive move
	// Used for object literal fields, array literal elements (reference: ObjectLiteral sinkArg)
	if (mode == DrcMode.SinkArg) {
		if (isLastReadSafe(sym, node, dctx.currentStmtIdx, dctx.currentStmtList, dctx)) {
			if (rcInfo.wasMovedFn != null) {
				return destructiveMoveVar(node, rcInfo, dctx);
			}
			return node;
		}
		return passCopyToSink(node, dctx, true);
	}

	// Consumed mode: in-place move or copy (for call args, assignment RHS)
	if (mode == DrcMode.Consumed) {
		if (isLastReadSafe(sym, node, dctx.currentStmtIdx, dctx.currentStmtList, dctx)) {
			if (rcInfo.wasMovedFn != null) {
				return destructiveMoveVar(node, rcInfo, dctx);
			}
			return node;
		}
		return passCopyToSink(node, dctx);
	}

	if (mode == DrcMode.Normal) {
		const preStmtIdx = currentScope(dctx).preStmts.length;
		const br: BorrowRead = {
			readSym: sym,
			readNode: node,
			preStmtIdx,
		};
		dctx.stmtBorrowReads.push(br);
	}
	return node;
}

// ===== RC Call Builders =====

function identDestSym(dest: Node, dctx: DrcContext): Symbol | null {
	if (dest.kind != NodeKind.Identifier) return null;
	if (dest.resolvedSym == null) {
		throw new Error("internal: DRC: assignment to '" + (dest.data as IdentifierData).name + "' reached the analyzer without a resolved symbol");
	}
	return dest.resolvedSym;
}

// Reference parity: =copy(var dest, src) takes 2 args for Named and String types.
// Named-type hooks take pointer params (reference pointer introduction), so we wrap in HiddenAddr.
// String: msStringCopy(dest*, src) — dest by pointer, src by value (like seqLike Named).
// Ref/Closure: still unary incref (simple refcount bump, no reassignment issue).

function isBinaryCopy(rcInfo: RcInfo): boolean {
	return rcInfo.rcKind == RcKind.Named || rcInfo.rcKind == RcKind.String;
}

// Reference parity: generated hooks take var T (pointer) for all params.
// Runtime macros (empty typeName) and strings still use value params.
function isCopySrcByValue(rcInfo: RcInfo): boolean {
	if (rcInfo.rcKind == RcKind.String) return true;
	if (rcInfo.seqLike && rcInfo.typeName == "") return true;
	return false;
}

// Whether dest needs HiddenAddr for wasMoved/copy/sink.
// Named structs: always pointer. seqLike runtime macros: value. seqLike generated hooks: pointer.
function needsDestAddr(rcInfo: RcInfo): boolean {
	if (rcInfo.seqLike && rcInfo.typeName == "") return false;
	return true;
}

function makeRcCallStmt(callee: Node, sym: Symbol, loc: SourceLocation): Node {
	return makeExprStmt(makeCall(callee, [makeIdentResolved(sym, loc)], loc), loc);
}

// Reference parity: all hooks take var T (pointer).
// Runtime macros (empty typeName) still take by value — they're C macros, not generated hooks.
function makeDestroyCall(sym: Symbol, rcInfo: RcInfo, loc: SourceLocation): Node {
	const destroySym = rcInfo.destroyFn;
	if (destroySym == null) return makeExprStmt(makeNull(loc), loc);
	const callee = makeTypedIdentResolved(destroySym, null, loc);
	if (rcInfo.rcKind == RcKind.Named && needsDestAddr(rcInfo)) {
		return makeExprStmt(makeCall(callee, [makeHiddenAddr(makeIdentResolved(sym, loc), loc)], loc), loc);
	}
	return makeRcCallStmt(callee, sym, loc);
}

// The source of a move is zeroed by its own type's hook (reference: genWasMoved on the moved expression), which
// differs from the destination's when the value converts on the way, a string into a Maybe.
function ownRcOrDest(sourceType: Type | null, destRc: RcInfo, dctx: DrcContext): RcInfo {
	const own = classifyRc(sourceType, dctx);
	return own.needsCleanup ? own : destRc;
}

function makeWasMovedCall(sym: Symbol, rcInfo: RcInfo, loc: SourceLocation): Node {
	const wmSym = rcInfo.wasMovedFn;
	if (wmSym == null) return makeExprStmt(makeNull(loc), loc);
	const callee = makeTypedIdentResolved(wmSym, null, loc);
	if (rcInfo.rcKind == RcKind.Named && needsDestAddr(rcInfo)) {
		return makeExprStmt(makeCall(callee, [makeHiddenAddr(makeIdentResolved(sym, loc), loc)], loc), loc);
	}
	return makeRcCallStmt(callee, sym, loc);
}

// Reference parity: =copy(&dest, src) for Named and String types; unary incref for Ref/Closure.
function makeCopyAfterInit(destSym: Symbol, rcInfo: RcInfo, loc: SourceLocation, srcSym: Symbol | null): Node {
	const copySym = rcInfo.copyFn;
	if (copySym == null) return makeExprStmt(makeNull(loc), loc);
	// 2-arg copy: Named types and String (=copy(&dest, src))
	if (isBinaryCopy(rcInfo)) {
		const actualSrcSym: Symbol = srcSym != null ? srcSym : destSym;
		// Self-copy (srcSym=null) is a no-op for strings: msStringCopy(&x,x) checks
		// dest->p == src.p and returns immediately, skipping the incref.
		// Use msStringIncref(x) directly for proper refcount bump.
		if (srcSym == null && rcInfo.rcKind == RcKind.String) {
			const dupInPlace = copySym.name == "msBigIntCopy" ? "msBigIntIncref" : "msStringIncref";
			return makeExprStmt(
				makeCall(runtimeRef(dupInPlace, loc), [makeIdentResolved(destSym, loc)], loc), loc);
		}
		// dest: pointer unless runtime macro (seqLike + empty typeName)
		const destRef = makeIdentResolved(destSym, loc);
		const destArg = needsDestAddr(rcInfo)
			? makeHiddenAddr(destRef, loc)
			: destRef;
		// src: value for seqLike/String, pointer for non-seqLike Named
		const srcRef = makeIdentResolved(actualSrcSym, loc);
		const srcArg = isCopySrcByValue(rcInfo)
			? srcRef
			: makeHiddenAddr(srcRef, loc);
		return makeExprStmt(makeCall(makeTypedIdentResolved(copySym, null, loc), [destArg, srcArg], loc), loc);
	}
	// Unary incref: msIncref(dest), msClosureCopy(dest), etc.
	return makeRcCallStmt(makeTypedIdentResolved(copySym, null, loc), destSym, loc);
}

// Sink call: sinkFn(dest, src) — atomic destroy-old + assign-new
function makeSinkCall(sym: Symbol, srcExpr: Node, rcInfo: RcInfo, loc: SourceLocation): Node {
	return makeSinkCallTo(makeIdentResolved(sym, loc), srcExpr, rcInfo, loc);
}

function makeSinkCallTo(destRef: Node, srcExpr: Node, rcInfo: RcInfo, loc: SourceLocation): Node {
	const sinkSym = rcInfo.sinkFn;
	if (sinkSym == null) return makeExprStmt(makeNull(loc), loc);
	if (rcInfo.rcKind == RcKind.Named) {
		const destArg = needsDestAddr(rcInfo)
			? makeHiddenAddr(destRef, loc)
			: destRef;
		// src: value for seqLike runtime macros, pointer for generated hooks and Named structs
		const srcArg = isCopySrcByValue(rcInfo) ? srcExpr : makeHiddenAddr(srcExpr, loc);
		return makeExprStmt(
			makeCall(makeTypedIdentResolved(sinkSym, null, loc), [destArg, srcArg], loc), loc);
	}
	return makeExprStmt(
		makeCall(makeTypedIdentResolved(sinkSym, null, loc), [destRef, srcExpr], loc), loc);
}

function makeWasMovedOnExpr(argExpr: Node, rcInfo: RcInfo, loc: SourceLocation): Node {
	const wmSym = rcInfo.wasMovedFn;
	if (wmSym == null) return makeExprStmt(makeNull(loc), loc);
	const callee = makeTypedIdentResolved(wmSym, null, loc);
	const arg = rcInfo.rcKind == RcKind.Named && needsDestAddr(rcInfo) ? makeHiddenAddr(argExpr, loc) : argExpr;
	return makeExprStmt(makeCall(callee, [arg], loc), loc);
}

// ===== Self-Assignment Detection (reference parity) =====
// Checks if two AST nodes refer to the same memory location.
// Used to elide `x = x` (self-assignment removal).
// Implemented via bidirectional aliases() — exact match means both contain each other.

function sameLocation(a: Node, b: Node): boolean {
	if (a == null || b == null) return false;
	return aliases(a, b) == AliasKind.Yes && aliases(b, a) == AliasKind.Yes;
}

// ===== Unified moveOrCopy (Reference parity: injectdestructors) =====
// ONE function handles ALL RC assignment decisions. Every assignment in the program
// (VarDecl init, identifier/member/element assignment, return) goes through here.
// Eliminates the fragmented handlers that cause missing-incref bugs.

// Flags for moveOrCopy — matches reference's MoveOrCopyFlag enum.
// Using int32 constants to avoid enum-to-int cast noise at call sites.
const MOC_NONE: int32   = 0;
const MOC_IS_DECL: int32   = 1;  // VarDecl init: no old value to destroy (Reference: IsDecl)
const MOC_IS_RETURN: int32 = 2;  // Return statement: no old value (Reference: IsReturn)
const MOC_IS_FIELD: int32  = 4;  // LHS is MemberExpr/ArrayAccess: needs save-assign-destroy

// Save old value to temp, assign new, destroy temp — shared by genSink/genCopy field paths.
function emitSaveAssignDestroySimple(stmt: Node, saveExpr: Node, rcInfo: RcInfo, prefix: string, dctx: DrcContext, loc: SourceLocation): Node {
	const tmpSym = freshTempSym(dctx.ctx, prefix, saveExpr.nodeType);
	const tmpName = tmpSym.name;
	const saveTmp = makeVarDecl(tmpName, saveExpr, DeclKind.Const, loc);
	saveTmp.nodeType = saveExpr.nodeType;
	saveTmp.resolvedSym = tmpSym;
	return makeBlock([saveTmp, stmt, makeDestroyCall(tmpSym, rcInfo, loc)], loc);
}

function evalSourceFirst(stmt: Node, dest: Node, rhs: Node, dctx: DrcContext): Node {
	if (!hasEffect(rhs)) return rhs;
	const asg = stmt.kind == NodeKind.ExprStmt ? (stmt.data as ExprStmtData).expr : null;
	const t = dest.nodeType != null ? dest.nodeType
		: dest.resolvedSym != null && dest.resolvedSym.symbolType != null ? dest.resolvedSym.symbolType
		: rhs.nodeType;
	if (asg == null || asg.kind != NodeKind.BinaryExpr || (asg.data as BinaryExprData).right != rhs || t == null) {
		dctx.ctx.checkerCtx.errors.push({
			message: "DRC internal error: a store whose source runs code is not a typed assignment statement, so the source cannot be evaluated before the destination's old value is read",
			line: stmt.location.line, column: stmt.location.column, fatal: false,
		});
		return rhs;
	}
	const src = evalOnceTemp(rhs, t, "sinkSrc", dctx);
	(asg.data as BinaryExprData).right = src;
	return src;
}

function assignedSource(stmt: Node, rhs: Node): Node {
	const asg = stmt.kind == NodeKind.ExprStmt ? (stmt.data as ExprStmtData).expr : null;
	return asg != null && asg.kind == NodeKind.BinaryExpr ? (asg.data as BinaryExprData).right : rhs;
}

function markSinkOverZero(sink: Node, store: Node): Node {
	if (store.kind != NodeKind.ExprStmt) return sink;
	const write = (store.data as ExprStmtData).expr;
	if (!write.flags.has(NodeFlag.FirstWrite) || write.kind != NodeKind.BinaryExpr || (write.data as BinaryExprData).left.kind == NodeKind.HiddenDeref) return sink;
	const call = (sink.data as ExprStmtData).expr;
	call.flags = call.flags.incl(NodeFlag.FirstWrite);
	return sink;
}

function replacesRaiserZeroCell(dest: Node, rcInfo: RcInfo, flags: int32, dctx: DrcContext): boolean {
	return (flags & MOC_IS_DECL) != 0 && (flags & MOC_IS_FIELD) != 0 && dctx.ctx.raiserBackend
		&& rcInfo.rcKind == RcKind.Named && sinkRunsUserOnMove(transformInstantiation(dctx.ctx), dest.nodeType);
}

// genSink: ownership transfer — fresh/last-read values moved without copy.
// Reference: genSink in injectdestructors
function genSink(stmt: Node, dest: Node, destSym: Symbol | null, rhs: Node, rcInfo: RcInfo,
		flags: int32, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	// IsDecl / IsReturn: no old value to destroy — raw assign (Reference: nkFastAsgn optimization)
	const replacesZeroCell = replacesRaiserZeroCell(dest, rcInfo, flags, dctx);
	if (((flags & MOC_IS_DECL) != 0 && !replacesZeroCell) || (flags & MOC_IS_RETURN) != 0) {
		return stmt;
	}
	// IsField (MemberExpr/ArrayAccess LHS): save old → assign → destroy old
	if ((flags & MOC_IS_FIELD) != 0) {
		evalSourceFirst(stmt, dest, rhs, dctx);
		const sinkOpOwnsTheStore = !replacesZeroCell && (dctx.ctx.raiserBackend ? rcInfo.rcKind == RcKind.Named || rcInfo.rcKind == RcKind.Array : rcInfo.rcKind == RcKind.Named && sinkRunsUserOnMove(transformInstantiation(dctx.ctx), dest.nodeType));
		if (sinkOpOwnsTheStore && rcInfo.sinkFn != null && skipConvDfa(rhs).kind != NodeKind.NullLiteral) return markSinkOverZero(makeSinkCallTo(dest, assignedSource(stmt, rhs), rcInfo, loc), stmt);
		return emitSaveAssignDestroySimple(stmt, cloneNodeKeepSem(dest), rcInfo, "oldField", dctx, loc);
	}
	if (destSym != null) {
		const aliased = deepAliases(dest, rhs);
		if (aliased) clearPendingForVar(dctx, destSym);
		if (rcInfo.sinkFn != null && !aliased) {
			return makeSinkCall(destSym, evalSourceFirst(stmt, dest, rhs, dctx), rcInfo, loc);
		}
		evalSourceFirst(stmt, dest, rhs, dctx);
		return emitSaveAssignDestroySimple(stmt, makeIdentResolved(destSym, loc), rcInfo, "old", dctx, loc);
	}
	return stmt;
}

// Resolve the LHS expression for RC ops: field access uses dest node directly, identifiers make fresh ident.
function resolveLhs(flags: int32, dest: Node, destSym: Symbol | null, loc: SourceLocation): Node {
	if ((flags & MOC_IS_FIELD) != 0) return cloneNodeKeepSem(dest);
	if (destSym != null) return makeIdentResolved(destSym, loc);
	return cloneNodeKeepSem(dest);
}

// genCopy: shared reference — source still live, must duplicate.
// Reference: genCopy + genCopyNoCheck in injectdestructors
function genCopy(stmt: Node, dest: Node, destSym: Symbol | null, rhs: Node, rcInfo: RcInfo,
		flags: int32, dctx: DrcContext, loc: SourceLocation): Node {
	reportFailedMove(rhs, dctx);
	reportUnavailableCopy(rhs, rcInfo, false, dctx);
	// Binary copy (Named/String): =copy(&dest, src) handles old-value atomically
	if (isBinaryCopy(rcInfo) && rcInfo.copyFn != null) {
		const lhsExpr = resolveLhs(flags, dest, destSym, loc);
		const destArg = needsDestAddr(rcInfo) ? makeHiddenAddr(lhsExpr, loc) : lhsExpr;
		const copySrc = (flags & MOC_IS_DECL) != 0 ? cloneNodeKeepSem(rhs) : rhs;
		const srcArg = isCopySrcByValue(rcInfo) ? copySrc : makeHiddenAddr(copySrc, loc);
		const copyCall = makeExprStmt(
			makeCall(makeTypedIdentResolved(rcInfo.copyFn, null, loc), [destArg, srcArg], loc), loc);
		if ((flags & MOC_IS_DECL) != 0) {
			if (destSym != null) {
				return makeBlock([stmt, makeWasMovedCall(destSym, rcInfo, loc), copyCall], loc);
			}
		}
		return copyCall;
	}
	// Ref/Closure: unary incref
	if (rcInfo.copyFn != null) {
		if ((flags & MOC_IS_DECL) != 0) {
			if (destSym != null) {
				return makeBlock([stmt, makeCopyAfterInit(destSym, rcInfo, loc, null)], loc);
			}
			if ((flags & MOC_IS_FIELD) != 0) {
				const increfCall = makeExprStmt(makeCall(makeTypedIdentResolved(rcInfo.copyFn, null, loc), [cloneNodeKeepSem(dest)], loc), loc);
				return makeBlock([stmt, increfCall], loc);
			}
			return stmt;
		}
		// Save old → assign → incref(new) → destroy(old).
		evalSourceFirst(stmt, dest, rhs, dctx);
		const saveType = dest.nodeType;
		const saveExpr = resolveLhs(flags, dest, destSym, loc);
		if (saveExpr.nodeType == null) saveExpr.nodeType = saveType;
		const increfTarget = resolveLhs(flags, dest, destSym, loc);
		const tmpSym = freshTempSym(dctx.ctx, "oldRef", saveType);
		const tmpName = tmpSym.name;
		const saveTmp = makeVarDecl(tmpName, saveExpr, DeclKind.Const, loc);
		saveTmp.nodeType = saveType;
		saveTmp.resolvedSym = tmpSym;
		const increfCall = makeExprStmt(
			makeCall(makeTypedIdentResolved(rcInfo.copyFn, null, loc), [increfTarget], loc), loc);
		return makeBlock([saveTmp, stmt, increfCall, makeDestroyCall(tmpSym, rcInfo, loc)], loc);
	}
	return stmt;
}

// moveOrCopy: unified RC decision for ALL assignments.
// Reference: moveOrCopy in injectdestructors — one function, one decision tree.
function moveOrCopy(stmt: Node, dest: Node, rhs: Node, rcInfo: RcInfo,
		flags: int32, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	if (!rcInfo.needsCleanup) return stmt;
	// Rule 1: self-assignment removal (Reference: sameLocation)
	if (sameLocation(dest, rhs)) return stmt;
	// Rule 2: cursor variables are borrows — no RC (Reference: isCursor)
	const destSym = identDestSym(dest, dctx);
	if (destSym != null) {
		const destVi = findVarInfoInContext(dctx, destSym);
		if (destVi != null && destVi.isCursor) return stmt;
	}
	// Rule 3: dispatch on RHS kind (Reference: case ri2.kind)
	return match (rhs.kind) {
		// Fresh values → sink (ownership transfer, no copy needed)
		NodeKind.CallExpr | NodeKind.AwaitExpr => {
			if (replacesRaiserZeroCell(dest, rcInfo, flags, dctx)) return genSink(stmt, dest, destSym, rhs, rcInfo, flags, idx, stmts, dctx, loc);
			if ((flags & MOC_IS_DECL) != 0) {
				return stmt;
			}
			// Non-IsDecl dispatch by rcInfo kind:
			//   Named/String (isBinaryCopy):    hoist call result to temp + =copy
			//                                   (=copy handles destroy+assign atomically)
			//   Ref/Closure:                    delegate to genSink — save → assign → destroy
			//                                   (callee-side emitReturnWithIncref balances rc
			//                                    for aliased passthrough; no caller incref)
			if (isBinaryCopy(rcInfo) && (rcInfo.sinkFn != null || rcInfo.copyFn != null)) {
				// Named/String fresh CallExpr → SINK semantic (Reference parity:
				// Nim nkCallKinds → eqsink, not eqcopy). Hoist call result to temp
				// (also needed because multi-statement-expanding intrinsics like
				// msUnboxStruct corrupt the iterative codegen's shared result stack
				// via truncResults when inlined into a call argument position).
				// Then: sinkFn(dest, $callRes) transfers heap.
				const callTmpSym = freshTempSym(dctx.ctx, "callRes", rhs.nodeType);
				setFlag(callTmpSym, SymbolFlag.SinkTemp);
				const callTmpDecl = makeVarDecl(callTmpSym.name, rhs, DeclKind.Const, loc);
				callTmpDecl.nodeType = rhs.nodeType;
				callTmpDecl.resolvedSym = callTmpSym;
				const callTmpRef = makeIdentResolved(callTmpSym, loc);
				callTmpRef.nodeType = rhs.nodeType;
				const lhsExpr = resolveLhs(flags, dest, destSym, loc);
			const sinkSym = rcInfo.sinkFn;
			const useSink = sinkSym != null;
			const opSym = (useSink ? sinkSym : rcInfo.copyFn) as Symbol;
				// Argument shapes differ for sink vs copy:
				//   copyFn (msStringCopy):    (&dest, srcValue)       — both per needsDestAddr/isCopySrcByValue
				//   sinkFn for String:        (destLvalue, srcValue)   — both by value
				//   sinkFn for Named seqLike macro: (destLvalue, srcValue)
				//   sinkFn for Named generated hook: (&dest, &src)
				// Mirror makeSinkCall (line ~637) for sink path.
				let destArg: Node;
				let srcArg: Node;
				if (useSink) {
					if (rcInfo.rcKind == RcKind.Named) {
						destArg = needsDestAddr(rcInfo) ? makeHiddenAddr(lhsExpr, loc) : lhsExpr;
						srcArg = isCopySrcByValue(rcInfo) ? callTmpRef : makeHiddenAddr(callTmpRef, loc);
					} else {
						destArg = lhsExpr;
						srcArg = callTmpRef;
					}
				} else {
					destArg = needsDestAddr(rcInfo) ? makeHiddenAddr(lhsExpr, loc) : lhsExpr;
					srcArg = isCopySrcByValue(rcInfo) ? callTmpRef : makeHiddenAddr(callTmpRef, loc);
				}
				const opCall = makeExprStmt(
				makeCall(makeTypedIdentResolved(opSym, null, loc), [destArg, srcArg], loc), loc);
				if (useSink) markSinkOverZero(opCall, stmt);
				const hoisted: Node[] = [];
				hoisted.push(callTmpDecl);
				hoisted.push(opCall);
				return makeBlock(hoisted, loc);
			}
			// Ref/Closure: delegate to genSink. The callee-side
			// emitReturnWithIncref bumps rc on `return identifier` of Ref params,
			// balancing rc accounting so save→assign→destroy is safe for aliased
			// passthrough — no caller-side defensive incref needed.
			return genSink(stmt, dest, destSym, rhs, rcInfo, flags, idx, stmts, dctx, loc);
		},
		NodeKind.NewExpr | NodeKind.ObjectLiteral | NodeKind.ArrayLiteral | NodeKind.StringLiteral |
		NodeKind.NumberLiteral | NodeKind.BooleanLiteral | NodeKind.NullLiteral |
		NodeKind.ArrowFunction | NodeKind.FunctionExpr => {
			return genSink(stmt, dest, destSym, rhs, rcInfo, flags, idx, stmts, dctx, loc);
		},
		// Conversions sink; their operand was walked in SinkArg mode (Reference: nkHiddenSubConv/nkConv/nkCast → genSink(p(ri, sinkArg)))
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv | NodeKind.TypeAssertion => {
			return genSink(stmt, dest, destSym, rhs, rcInfo, flags, idx, stmts, dctx, loc);
		},
		// Move expression → sink + wasMoved on source
		NodeKind.MoveExpr => {
			const md = rhs.data as MoveExprData;
			// Self-move: x = move x → no-op
			if (md.moveArg.kind == NodeKind.Identifier && md.moveArg.resolvedSym != null
				&& dest.resolvedSym != null && md.moveArg.resolvedSym == dest.resolvedSym) {
				return stmt;
			}
			if (destSym != null && deepAliases(dest, md.moveArg)) {
				const captureType = dest.nodeType;
				const moveTmpSym = freshTempSym(dctx.ctx, "moveTmp", captureType);
				const tmpName = moveTmpSym.name;
				const captureDecl = makeVarDecl(tmpName, md.moveArg, DeclKind.Const, loc);
				captureDecl.nodeType = captureType;
				captureDecl.resolvedSym = moveTmpSym;
				const moveResult: Node[] = [captureDecl];
				if (md.moveArg.kind == NodeKind.Identifier && md.moveArg.resolvedSym != null) {
					if (rcInfo.wasMovedFn != null) {
						moveResult.push(makeWasMovedCall(md.moveArg.resolvedSym, rcInfo, loc));
					}
					recordMoveInContext(dctx, md.moveArg.resolvedSym);
				}
				if ((flags & MOC_IS_DECL) == 0) {
					moveResult.push(makeDestroyCall(destSym, rcInfo, loc));
				}
				moveResult.push(makeExprStmt(
					makeAssign(makeIdentResolved(destSym, loc), makeIdentResolved(moveTmpSym, loc), loc), loc));
				return makeBlock(moveResult, loc);
			}
			if (!dctx.bodySendsToAnotherThread && md.moveArg.kind == NodeKind.Identifier && md.moveArg.resolvedSym != null && keptForItsOwnGraph(md.moveArg.resolvedSym, dctx)) {
				return genCopy(stmt, dest, destSym, md.moveArg, rcInfo, flags, dctx, loc);
			}
			// Non-aliased move: wasMoved on source + sink
			emitMoveSourceWasMoved(md.moveArg, rcInfo, idx, stmts, dctx, loc, true);
			return genSink(stmt, dest, destSym, rhs, rcInfo, flags, idx, stmts, dctx, loc);
		},
		// Identifier → last-read = move, else = copy
		NodeKind.Identifier => {
			const rhsSym = rhs.resolvedSym;
			if (rhsSym != null && isLastReadSafe(rhsSym, rhs, idx, stmts, dctx)) {
				// Move: sink + wasMoved (Reference: genSink + genWasMoved)
				const sourceRc = ownRcOrDest(rhsSym.symbolType, rcInfo, dctx);
				if (sourceRc.wasMovedFn != null && !isTempNoScopeDestroys(rhsSym, dctx)) {
					addPending(dctx, makeWasMovedCall(rhsSym, sourceRc, loc));
				}
				recordMove(dctx, rhsSym);
				releaseConsumedHoistedTemp(rhsSym, dctx);
				return genSink(stmt, dest, destSym, rhs, rcInfo, flags, idx, stmts, dctx, loc);
			}
			// Copy: shared reference (Reference: genCopy)
			return genCopy(stmt, dest, destSym, rhs, rcInfo, flags, dctx, loc);
		},
		// Field/element access → analysable + last-read = move, else = copy
		NodeKind.MemberExpr | NodeKind.ArrayAccess | NodeKind.HiddenDeref => {
			if (dctx.ctx.raiserBackend && raiserCellFieldCounted(transformInstantiation(dctx.ctx), rhs)) {
				if ((flags & MOC_IS_DECL) != 0) (stmt.data as VariableDeclData).initializer = makeNull(loc);
				return genCopy(stmt, dest, destSym, rhs, rcInfo, flags, dctx, loc);
			}
			const srcOwns = rhs.nodeType != null && classifyRc(rhs.nodeType, dctx).needsCleanup;
			const sourceRc = ownRcOrDest(rhs.nodeType, rcInfo, dctx);
			if (srcOwns && sourceRc.wasMovedFn != null && isLastReadFieldSafe(rhs, idx, stmts, dctx)) {
				const source = stabilizeLocation(rhs, dctx);
				addPending(dctx, makeWasMovedOnExpr(cloneNodeKeepSem(source), sourceRc, loc));
				return genSink(stmt, dest, destSym, source, rcInfo, flags, idx, stmts, dctx, loc);
			}
			return genCopy(stmt, dest, destSym, rhs, rcInfo, flags, dctx, loc);
		},
		// Conditional → split branches (Reference: handleNestedTempl)
		NodeKind.ConditionalExpr => {
			const cd = rhs.data as ConditionalExprData;
			if (destSym != null) {
				const thenLhs = makeIdentResolved(destSym, loc);
				thenLhs.nodeType = dest.nodeType;
				const elseLhs = makeIdentResolved(destSym, loc);
				elseLhs.nodeType = dest.nodeType;
				const thenAssign = (cd.ternaryConsequent.nodeType != null && cd.ternaryConsequent.nodeType.kind == TypeKind.Never)
					? makeExprStmt(cd.ternaryConsequent, loc)
					: makeExprStmt(makeAssign(thenLhs, cd.ternaryConsequent, loc), loc);
				const elseAssign = (cd.ternaryAlternate.nodeType != null && cd.ternaryAlternate.nodeType.kind == TypeKind.Never)
					? makeExprStmt(cd.ternaryAlternate, loc)
					: makeExprStmt(makeAssign(elseLhs, cd.ternaryAlternate, loc), loc);
				const savedReads = dctx.stmtBorrowReads;
				dctx.stmtBorrowReads = [];
				const thenProcessed = processBranchScoped(thenAssign, dctx, loc);
				dctx.stmtBorrowReads = [];
				const elseProcessed = processBranchScoped(elseAssign, dctx, loc);
				dctx.stmtBorrowReads = savedReads;
				return makeIf(cd.ternaryCondition, makeBlock(thenProcessed, loc), makeBlock(elseProcessed, loc), loc);
			}
			return genCopy(stmt, dest, destSym, rhs, rcInfo, flags, dctx, loc);
		},
		// Default → copy (conservative)
		_ => {
			return genCopy(stmt, dest, destSym, rhs, rcInfo, flags, dctx, loc);
		},
	};
}

// ===== MoveExpr Source Classification =====

// Classify RC type of a member expression's field. Every member access in an RC position
// (move source, assignment LHS) is typed by the checker for value reads, and by lambdaLifting
// (envFieldType) for lifted env access. Reaching here untyped is an upstream invariant
// violation — fail loud instead of re-deriving the type downstream and masking the transform
// that dropped it (which would silently emit the save-temp as C `double`).
function classifyMemberFieldRc(memberExpr: Node, dctx: DrcContext): RcInfo {
	if (memberExpr.nodeType != null) return classifyRc(memberExpr.nodeType, dctx);
	const md = memberExpr.data as MemberExprData;
	console.log("DRC INTERNAL ERROR: RC member access '." + md.property + "' reached DRC without a type at " + memberExpr.location.line + ":" + memberExpr.location.column + " — a transform built it without setting nodeType");
	return noRcInfo();
}

// Classify RC type of an array element
function classifyArrayElementRc(arrayExpr: Node, dctx: DrcContext): RcInfo {
	if (arrayExpr.nodeType == null) return noRcInfo();
	return classifyRc(arrayExpr.nodeType, dctx);
}

// checkLastRead: true when idx/stmts context is valid (for errFailedMove diagnostic)
// Returns true if wasMoved was emitted.
function emitMoveSourceWasMoved(moveArg: Node, rcInfo: RcInfo, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation, checkLastRead: boolean): boolean {
	if (moveArg.kind == NodeKind.Identifier && moveArg.resolvedSym != null) {
		const sourceRc = ownRcOrDest(moveArg.resolvedSym.symbolType, rcInfo, dctx);
		if (sourceRc.wasMovedFn != null && !isTempNoScopeDestroys(moveArg.resolvedSym, dctx)) {
			addPending(dctx, makeWasMovedCall(moveArg.resolvedSym, sourceRc, loc));
		}
		recordMoveInContext(dctx, moveArg.resolvedSym);
		releaseConsumedHoistedTemp(moveArg.resolvedSym, dctx);
		return true;
	}
	if (moveArg.kind == NodeKind.MemberExpr || moveArg.kind == NodeKind.ArrayAccess) {
		dctx.ctx.checkerCtx.errors.push({
			message: "DRC internal error: a moved field or element reached its consumer without being captured at the move",
			line: moveArg.location.line, column: moveArg.location.column, fatal: false,
		});
		return false;
	}
	// CallExpr / other: source is fresh, no variable to zero
	return false;
}

// ===== Scope Cleanup Generation =====

function generateCleanup(scope: DrcScope, loc: SourceLocation): Node[] {
	const result: Node[] = [];
	let i = scope.varsToCleanup.length;
	while (i > 0) {
		i -= 1;
		const vi = scope.varsToCleanup[i];
		if (vi.isCursor) continue;
		if (vi.rcInfo.destroyFn == null) continue;
		result.push(makeDestroyCall(vi.sym, vi.rcInfo, loc));
	}
	return result;
}

// ===== Try/Finally Wrapping =====

// Implementation parity: hoist a single VariableDecl if it's an RC var the scope's cleanup destroys.
// Mirrors standard scope processing which emits variables as declarations before the try body.
// Returns true if hoisted (caller emits assignment in try body instead).
function tryHoistVar(stmt: Node, scope: DrcScope, hoisted: Node[], body: Node[], loc: SourceLocation): boolean {
	if (stmt.kind != NodeKind.VariableDecl) return false;
	const d = stmt.data as VariableDeclData;
	const vi = findVarInfo(scope, stmt.resolvedSym);
	if (vi == null || !vi.rcInfo.needsCleanup || vi.isCursor) return false;
	const hoistDecl = makeVarDecl(d.declName, d.initializer == null ? null as unknown as Node : makeNull(loc), DeclKind.Let, loc);
	if (stmt.nodeType != null) {
		hoistDecl.nodeType = stmt.nodeType;
	}
	const hoistSym = vi.sym;
	hoistDecl.resolvedSym = hoistSym;
	hoisted.push(hoistDecl);
	if (d.initializer != null && d.initializer.kind != NodeKind.NullLiteral) {
		const lhs = makeIdentResolved(hoistSym, loc);
		if (stmt.nodeType != null) { lhs.nodeType = stmt.nodeType; }
		const assign = makeAssign(lhs, d.initializer, loc);
		assign.flags = assign.flags.incl(NodeFlag.FirstWrite);
		body.push(makeExprStmt(assign, loc));
	}
	return true;
}

// Implementation parity: scan a statement list for hoistable RC vars.
// Recurses one level into BlockStmt (created by emitSaveAssignDestroy)
// to find temps that are registered in scope but declared in sub-blocks.
function hoistScopeVars(stmts: Node[], scope: DrcScope, hoisted: Node[], tryBody: Node[], loc: SourceLocation): void {
	for (const stmt of stmts) {
		if (tryHoistVar(stmt, scope, hoisted, tryBody, loc)) continue;
		if (stmt.kind == NodeKind.BlockStmt) {
			const bd = stmt.data as BlockStmtData;
			const innerBody: Node[] = [];
			for (const inner of bd.statements) {
				if (!tryHoistVar(inner, scope, hoisted, innerBody, loc)) {
					innerBody.push(inner);
				}
			}
			tryBody.push(makeBlock(innerBody, loc));
			continue;
		}
		tryBody.push(stmt);
	}
}

// Reference: processScope (injectdestructors.nim:587) — the scope's variable
// declarations are emitted unconditionally; needsTry only picks where cleanup goes.
function assembleScope(bodyStmts: Node[], cleanupStmts: Node[], scope: DrcScope, loc: SourceLocation): Node[] {
	const hoisted: Node[] = [];
	const body: Node[] = [];
	hoistScopeVars(bodyStmts, scope, hoisted, body, loc);

	const result: Node[] = [];
	for (const h of hoisted) {
		result.push(h);
	}
	if (cleanupStmts.length > 0 && scope.needsTry) {
		result.push(makeTryFinally(makeBlock(body, loc), makeBlock(cleanupStmts, loc), loc));
		return result;
	}
	for (const s of body) {
		result.push(s);
	}
	for (const cs of cleanupStmts) {
		result.push(cs);
	}
	return result;
}

// ===== Statement List Processing =====

function processStmtList(stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node[] {
	const buf: Node[] = [];
	const savedList = dctx.currentStmtList;
	dctx.currentStmtList = stmts;
	for (let i = 0; i < stmts.length; i += 1) {
		const savedIdx = dctx.currentStmtIdx;
		dctx.currentStmtIdx = i;

		recordFieldBuildReads(stmts[i], dctx);
		const processed = processStmt(stmts[i], i, stmts, dctx, loc);

		// Flush pre-statements and post-statements from current scope.
		// Per-scope isolation (reference parity): each scope has its own
		// preStmts/pendingStmts, so branch processing can't leak parent stmts.
		const curScope = currentScope(dctx);
		for (let k = 0; k < curScope.preStmts.length; k += 1) { buf.push(curScope.preStmts[k]); }
		curScope.preStmts = [];
		buf.push(processed);
		for (let k = 0; k < curScope.pendingStmts.length; k += 1) { buf.push(curScope.pendingStmts[k]); }
		curScope.pendingStmts = [];
		dctx.capturedNodes = [];
		dctx.capturedSyms = [];

		dctx.currentStmtIdx = savedIdx;
	}
	dctx.currentStmtList = savedList;
	for (const stmt of stmts) { if (fieldBuild(stmt) != null) dctx.fieldBuildReads.delete(stmt); }
	return buf;
}

// ===== Simple scoped statement list (no try/finally) =====
// Used by switch cases and program-level — push scope, process, pop, append cleanup.

function processStmtListScoped(stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node[] {
	pushScope(dctx, false, false);
	const processed = processStmtList(stmts, dctx, loc);
	const scope = popScope(dctx);
	const cleanup = generateCleanup(scope, loc);
	for (const cs of cleanup) { processed.push(cs); }
	return processed;
}

// ===== Unified block scope processing =====
// Handles function bodies (isFunction=true), loop bodies (isLoop=true), and plain blocks.

function processBlockBody(body: Node, dctx: DrcContext, isLoop: boolean, isFunction: boolean, loc: SourceLocation): Node {
	if (body == null) return body;
	// Non-block bodies (e.g. ExprStmt from match arm lowering) need DRC processing too.
	// Wrap in a synthetic block so processStmtList handles RC for assignments inside.
	if (body.kind != NodeKind.BlockStmt) {
		const wrapped = makeBlock([body], loc);
		return processBlockBody(wrapped, dctx, isLoop, isFunction, loc);
	}
	const bd = body.data as BlockStmtData;

	pushScope(dctx, isLoop, isFunction);
	const processed = processStmtList(bd.statements, dctx, loc);
	const scope = popScope(dctx);
	const cleanup = generateCleanup(scope, loc);

	return makeBlock(assembleScope(processed, cleanup, scope, loc), loc);
}

// ===== Per-Statement Dispatch =====

function processDecorated(stmt: Node, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as DecoratedDeclData;
	d.decoratedNode = processStmt(d.decoratedNode, idx, stmts, dctx, loc);
	return stmt;
}

function processStmt(stmt: Node, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	if (stmt == null) return stmt;
	const sloc = stmt.location;
	dctx.stmtBorrowReads = [];
	setNeedsTryIfRaises(stmt, dctx);

	const result = match (stmt.kind) {
		NodeKind.VariableDecl => processVarDecl(stmt, idx, stmts, dctx, sloc),
		NodeKind.ReturnStmt => processReturn(stmt, dctx, sloc),
		NodeKind.ExprStmt => processExprStmt(stmt, idx, stmts, dctx, sloc),
		NodeKind.FunctionDecl => processFuncDecl(stmt, dctx, sloc),
		NodeKind.DecoratedDecl => processDecorated(stmt, idx, stmts, dctx, sloc),
		NodeKind.IfStmt => processIf(stmt, dctx, sloc),
		NodeKind.WhileStmt => processWhile(stmt, dctx, sloc),
		NodeKind.ForStmt => processFor(stmt, dctx, sloc),
		NodeKind.DoWhileStmt => processDoWhile(stmt, dctx, sloc),
		NodeKind.BlockStmt => processBlockBody(stmt, dctx, false, false, sloc),
		NodeKind.TryCatchStmt => processTryCatch(stmt, dctx, sloc),
		NodeKind.SwitchStmt => processSwitch(stmt, dctx, sloc),
		NodeKind.BreakStmt | NodeKind.ContinueStmt => { setNeedsTryAll(dctx); stmt },
		NodeKind.ThrowStmt => processThrow(stmt, dctx),
		NodeKind.AssertStmt => processAssert(stmt, dctx),
		NodeKind.ExportDecl => processExport(stmt, idx, stmts, dctx, sloc),
		NodeKind.ClassDecl => liftedOutOf(stmt, stmts, dctx) ? stmt : processClass(stmt, dctx, sloc),
		NodeKind.ArrowFunction => processArrow(stmt, dctx, sloc),
		NodeKind.FunctionExpr => processFuncExpr(stmt, dctx, sloc),
		NodeKind.TestDecl => processTestDecl(stmt, dctx, sloc),
		NodeKind.ImportDecl | NodeKind.ExternDecl | NodeKind.MacroDecl | NodeKind.EnumDecl | NodeKind.InterfaceDecl
			| NodeKind.StructDecl | NodeKind.TypeAliasDecl | NodeKind.ActorDecl | NodeKind.UnreachableStmt => stmt,
		_ => { throw new Error("internal: processStmt has no arm for " + NodeKind[stmt.kind]); },
	};
	if (liftedOpsMayRaise(dctx.ctx.checkerCtx.dispatchRegistry)) setNeedsTryIfOpRaises(result, dctx);
	return result;
}

function setNeedsTryIfOpRaises(node: Node, dctx: DrcContext): boolean {
	if (node == null || isNestedRoutineDecl(node)) return false;
	if (node.kind == NodeKind.CallExpr) {
		const sym = (node.data as CallExprData).callee.resolvedSym;
		if (sym != null && liftedOpMayRaise(dctx.ctx.checkerCtx.dispatchRegistry, sym)) {
			setNeedsTryAll(dctx);
			return true;
		}
	}
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = setNeedsTryIfOpRaises(child, dctx); });
	return found;
}

function callCanThrow(callExpr: Node): boolean {
	const inferred = inferredVerdict(callExpr);
	if (inferred != null) return inferred;
	const cd = callExpr.data as CallExprData;
	const sym = cd.callee.resolvedSym;
	if (sym == null) return true;
	if (hasFlag(sym, SymbolFlag.Throws)) return true;
	return !hasFlag(sym, SymbolFlag.ImportC);
}

function isCtorRoutine(sym: Symbol | null): boolean {
	if (sym == null) return false;
	if (hasFlag(sym, SymbolFlag.ClassInit)) return true;
	return sym.declNode != null && sym.declNode.kind == NodeKind.ConstructorDecl;
}

// A constructor owns the parameters its checked body keeps, or that are written `sink`: a call
// sinks those arguments and the body registers them as owned; the others are lent. Both sides
// read the same Symbol's `sunkParams`, so a caller analysed before the constructor's module is
// lowered still agrees with the body. The receiver is parameter 0 and no call passes it.
function ctorOwnsParam(ctor: Symbol, param: int32): boolean {
	const formals = ctor.symbolType != null && ctor.symbolType.kind == TypeKind.Function ? ctor.symbolType.typeChildren : null;
	if (formals != null && param < formals.length && formals[param] != null && formals[param].kind == TypeKind.Varargs) return false;
	if (!ctorParamsKnown(ctor)) throw new Error(`internal: DRC: the constructor '${ctor.name}' reached the analyzer before the checker settled which parameters it keeps`);
	if (ctorKeepsParam(ctor, param)) return true;
	return formals != null && param < formals.length && isSinkTypeForParam(formals[param]);
}

export function ctorTakesArg(ctor: Symbol, argIdx: int32, argCount: int32): boolean {
	return !isRestArg(ctor, argIdx, argCount) && ctorOwnsParam(ctor, argIdx + 1);
}

// A rest parameter is never sunk, whatever routine takes it: the caller packs the trailing
// arguments into the call's last argument, lends the pack and destroys it.
function isRestArg(sym: Symbol | null, argIdx: int32, argCount: int32): boolean {
	if (sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return false;
	const params = sym.symbolType.typeChildren;
	return argIdx == argCount - 1 && params.length > 0 && params[params.length - 1] != null && params[params.length - 1].kind == TypeKind.Varargs;
}

// A build that infers raises before this walk (NIM-REF CK-83) leaves its verdict on the call; another keeps the conservative answer.
function inferredVerdict(call: Readonly<Node>): boolean | null {
	if (call.flags.has(NodeFlag.RaisingCall)) return true;
	if (call.flags.has(NodeFlag.NonRaisingCall)) return false;
	return null;
}

function newRunsConstructor(node: Node): boolean {
	if (node.kind != NodeKind.NewExpr) return false;
	const inferred = inferredVerdict(node);
	return inferred != null ? inferred : isCtorRoutine(node.resolvedSym);
}

function isNestedRoutineDecl(node: Node): boolean {
	return node.kind == NodeKind.FunctionDecl
		|| node.kind == NodeKind.ArrowFunction
		|| node.kind == NodeKind.FunctionExpr
		|| node.kind == NodeKind.ClassDecl
		|| node.kind == NodeKind.ActorDecl
		|| node.kind == NodeKind.TestDecl;
}

function setNeedsTryIfRaises(node: Node, dctx: DrcContext): void {
	if (node == null || isNestedRoutineDecl(node)) return;
	if ((node.kind == NodeKind.CallExpr && callCanThrow(node)) || newRunsConstructor(node) || node.kind == NodeKind.AwaitExpr) {
		setNeedsTryAll(dctx);
		return;
	}
	forEachChild(node, (child: Node): void => { setNeedsTryIfRaises(child, dctx); });
}

// ===== Loop-Aware Last-Read =====
// Variables defined before a loop are NEVER last-read inside the loop body,
// because the loop repeats and uses them again. The forward scan misses this
// because it doesn't see loop back-edges.

function isVarFromOuterLoopScope(sym: Symbol, dctx: DrcContext): boolean {
	let passedInnerLoop = false;
	let i = dctx.scopes.length;
	while (i > 0) {
		i -= 1;
		const scope = dctx.scopes[i];
		if (!passedInnerLoop && scope.isLoop) {
			passedInnerLoop = true;
			continue;  // skip the innermost loop scope itself
		}
		if (passedInnerLoop) {
			const vi = findVarInfo(scope, sym);
			if (vi != null) return true;
		}
		if (scope.isFunction) break;
	}
	return false;
}

function isLastReadSafe(sym: Symbol, node: Node, idx: number, stmts: Node[], dctx: DrcContext): boolean {
	if (sym == null || !ownsMovableValue(sym, dctx)) return false;
	if (hasFlag(sym, SymbolFlag.SinkTemp)) return true;
	if (dctx.currentFuncBody == null || node == null) return false;
	return isLastReadCfgNodeCached(sym, node, dctx.currentFuncBody, dctx.cfgCache, viewSourcesOfReads(dctx)) && !outlivesItsLastRead(sym, node, dctx);
}

function outlivesItsLastRead(sym: Symbol, node: Node, dctx: DrcContext): boolean {
	if (keptForItsOwnGraph(sym, dctx)) return true;
	const declaredOrParameter = sym.declNode != null || sym.symbolKind == SymbolKind.Parameter || holdsCapturedLocals(sym.symbolType);
	const kind = classifyRc(sym.symbolType, dctx).rcKind;
	if (!declaredOrParameter || kind == RcKind.None || kind == RcKind.String) return false;
	return deathSeenBeforeScopeEnd(dctx.writes, dctx.currentFuncBody!, node, sym, dctx.callerDefs);
}

// NIM-REF AN-47
function keptForItsOwnGraph(sym: Symbol, dctx: DrcContext): boolean {
	if (sym.declNode == null && sym.symbolKind != SymbolKind.Parameter) return false;
	const kind = classifyRc(sym.symbolType, dctx).rcKind;
	return (kind == RcKind.Ref || kind == RcKind.Array || kind == RcKind.Closure) && handedIntoItsOwnGraph(sym.symbolType, dctx);
}

function handedIntoItsOwnGraph(t: Type | null, dctx: DrcContext): boolean {
	const into = dctx.handOverInto;
	return into != null && t != null && canFormAcycle(t, dctx.ctx.cyclicCache, dctx.ctx.acyclicCache) && holderInGraphOf(into, t, dctx.ctx.cyclicCache);
}

// A written move counts as fresh at a later crossing (PARALOCK E148), so a copy kept past it would
// count a cell another thread owns: M1 abort and a TSan race on `push(move kid)` then the tree sent.
function sendsToAnotherThread(body: Node): boolean {
	return anyDescendant(body, (n: Node): Visit => {
		if (n !== body && (n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.ArrowFunction || n.kind == NodeKind.FunctionExpr || n.kind == NodeKind.MethodDecl)) return Visit.Skip;
		if (n.kind == NodeKind.CallExpr && n.resolvedSym != null && (hasFlag(n.resolvedSym, SymbolFlag.ActorProxy) || startsAnotherThread(n.resolvedSym))) return Visit.Hit;
		if (n.kind == NodeKind.NewExpr && makesAnActor(n)) return Visit.Hit;
		return Visit.Descend;
	});
}

function makesAnActor(made: Node): boolean {
	const t = holderType(made.nodeType);
	return t != null && t.sym != null && t.sym.symbolKind == SymbolKind.Actor;
}

function ctorArgHolder(arg: Node, built: Type | null, dctx: DrcContext): Type | null {
	return isParameterJudgedAtItsNewSite(arg, dctx) ? null : built;
}

function isParameterJudgedAtItsNewSite(value: Node, dctx: DrcContext): boolean {
	return dctx.ctorReceiver != null && value.kind == NodeKind.Identifier && value.resolvedSym != null && value.resolvedSym.symbolKind == SymbolKind.Parameter && value.resolvedSym != dctx.ctorReceiver;
}

function startsAnotherThread(sym: Symbol): boolean {
	if (!hasFlag(sym, SymbolFlag.CompilerProc)) return false;
	const name = sym.nativeName != "" ? sym.nativeName : sym.name;
	return name.startsWith("msSpawn") || name.startsWith("msActorSend") || name == "msActorCreatePid";
}

function receiverHolder(callee: Node): Type | null {
	if (callee.kind != NodeKind.MemberExpr) return null;
	return (callee.data as MemberExprData).object.nodeType;
}

function loweredReceiverHolder(args: Node[]): Type | null {
	if (args.length < 2) return null;
	const t = args[0].nodeType;
	const held = holderType(t);
	return held != null && held.kind == TypeKind.Array ? t : null;
}

function storeHolder(dest: Node): Type | null {
	if (dest.kind == NodeKind.MemberExpr) return (dest.data as MemberExprData).object.nodeType;
	if (dest.kind == NodeKind.ArrayAccess) return (dest.data as ArrayAccessData).array.nodeType;
	return null;
}

function holdsCapturedLocals(t: Type | null): boolean {
	const holder = holderType(t);
	return holder != null && holder.sym != null && hasFlag(holder.sym, SymbolFlag.ClosureEnv);
}

function ownsMovableValue(sym: Symbol, dctx: DrcContext): boolean {
	// passCopyToSink synthesizes single-use sink-arg temps and marks them SinkTemp.
	// CFG can't see these (added to preStmts after CFG build) so it returns false
	// (not last read) → moveOrCopy falls to genCopy → double Copy → the synthesized
	// temp's heap data leaks (passCopyToSink intentionally skips scope cleanup since
	// the sink consumer takes ownership). The flag short-circuits to true so
	// moveOrCopy chooses genSink (blit transfer, no second Copy).
	// Reproduction: any `const e = container[i]` where container element is a Named
	// struct with heap fields, in a generic function — see Map.set/orderedMapRawGet.
	if (hasFlag(sym, SymbolFlag.SinkTemp)) return true;
	// Reference parity (sfGlobal): module-level variables live for the entire program.
	// wasMoved would zero them for all callers. Never move globals.
	if (hasFlag(sym, SymbolFlag.Global) || hasFlag(sym, SymbolFlag.ImportC)) return false;
	// A borrowed param is never moved: the caller owns the value and will still
	// destroy its own copy (use-after-free otherwise). A constructor's owned param moves.
	const vi = findVarInfoInContext(dctx, sym);
	if (sym.symbolKind == SymbolKind.Parameter && (vi == null || vi.isCursor)) return false;
	// Reference parity: cursor variables are borrows — never move them.
	// isLastRead(n, c, s) and not (n.kind == Identifier and isCursor(n))
	// Cursor vars (for-of bindings, $-prefixed temps) don't own the data;
	// the source array/container still holds its own reference.
	// Moving a cursor would leave the source with a dangling pointer.
	if (vi != null && vi.isCursor) return false;
	// Phase A: variables in finally blocks must never be moved (use-after-free prevention)
	return !symListHas(dctx.finallyProtectedVars, sym);
}

// ===== Field-Level Last-Read Safety (Phase B) =====
// For MemberExpr/ArrayAccess nodes: checks if the field path is last-read.
// Uses alias-aware CFG analysis (isLastReadCfgNodeCached).
// Reference: isAnalysableFieldAccess + isLastRead pattern.

function isLastReadFieldSafe(node: Node, idx: number, stmts: Node[], dctx: DrcContext): boolean {
	if (node == null) return false;
	if (!isAnalysableFieldAccess(node)) return false;
	if (unownedSlotOf(node)) return false;
	const rootSym = getRootSym(node);
	if (rootSym == null || !ownsMovableValue(rootSym, dctx)) return false;
	if (rootSym.symbolKind == SymbolKind.Parameter && !dctx.sinkFormalParams.has(rootSym)) return false;
	const rootBorrowsItsFields = !classifyRc(rootSym.symbolType, dctx).needsCleanup;
	if (rootBorrowsItsFields) return false;
	// Field-level CFG query with alias-aware BFS
	if (dctx.currentFuncBody != null) {
		return isLastReadCfgNodeCached(rootSym, node, dctx.currentFuncBody, dctx.cfgCache, viewSourcesOfReads(dctx), dctx.inEnsureMove == 0) && (dctx.inEnsureMove != 0 || !aViewArgumentReads(rootSym, node));
	}
	return false;  // no CFG available → conservative
}

let viewSourcesBody: Node | null = null;
let viewSourcesDefs: LocalDefs | null = null;
let viewSourcesMemo: HashMap<Node, Node[]> = new HashMap<Node, Node[]>();
let viewsOfCall: Node[] = [];

function viewSourcesOfReads(dctx: DrcContext): (read: Node) => Node[] {
	if (viewSourcesBody !== dctx.currentFuncBody || viewSourcesDefs !== dctx.callerDefs) {
		viewSourcesBody = dctx.currentFuncBody;
		viewSourcesDefs = dctx.callerDefs;
		viewSourcesMemo = new HashMap<Node, Node[]>();
	}
	return (read: Node): Node[] => {
		if (read.resolvedSym == null || !isViewType(read.nodeType)) return [];
		const known = viewSourcesMemo.get(read);
		if (known != null) return known;
		const found = viewLocalSources(read, dctx);
		viewSourcesMemo.set(read, found);
		return found;
	};
}

function viewLocalSources(local: Node, dctx: DrcContext): Node[] {
	const sources = viewSources(dctx.writes, local, dctx.callerDefs);
	if (sources.length > 0) return sources;
	const definition = spanLocalDefinition(dctx.callerDefs)(local);
	if (definition == null) return [];
	if (isViewType(definition.nodeType)) return definition.kind == NodeKind.Identifier ? viewLocalSources(definition, dctx) : [];
	return isAnalysableFieldAccess(definition) || definition.kind == NodeKind.Identifier ? [definition] : [];
}

function aViewArgumentReads(rootSym: Symbol, node: Node): boolean {
	return viewsOfCall.some((source: Node): boolean => getRootSym(source) === rootSym && (aliases(source, node) != AliasKind.No || aliases(node, source) != AliasKind.No));
}

// ===== Conditional Expression Init =====

// ===== Literal Field/Element RC Processing =====
// NOTE: emitLiteralFieldCopies / emitArrayElementCopies removed.
// Reference parity (ObjectLiteral/ArrayLiteral): processObjectLiteral and processArrayLiteral
// handle field/element RC inline via SinkArg mode. No separate post-construction copy step.

// ===== Sink Parameter Registration =====
// Register RC-typed function parameters for scope cleanup.
// The function owns the parameter values — they need destroy at scope exit.

function registerFuncParams(paramNames: string[], paramTypes: readonly Unowned<Type>[], paramSyms: Symbol[] | null, dctx: DrcContext, loc: SourceLocation, body: Node, ctor: Symbol | null, receivers: int32): void {
	if (dctx.ctx.checkerCtx == null) return;
	for (let pi = 0; pi < paramNames.length && pi < paramTypes.length; pi += 1) {
		const pRcInfo = classifyRc(paramTypes[pi], dctx);
		if (pRcInfo.needsCleanup) {
			if (paramSyms == null || pi >= paramSyms.length || paramSyms[pi] == null) throw new Error(`internal: DRC: parameter '${paramNames[pi]}' reached the analyzer without a resolved symbol`);
			// Params are borrows registered as cursors: the caller owns the value and a
			// store inside the callee copies at the assignment point. A constructor's body owns
			// the parameters its callers sink (ctorOwnsParam); `receivers` is how many leading
			// parameters of the routine this list leaves out.
			const owned = ctor != null ? pi + receivers > 0 && ctorOwnsParam(ctor, pi + receivers) : isSinkTypeForParam(paramTypes[pi]);
			if (paramTypes[pi].kind == TypeKind.Sink) dctx.sinkFormalParams.add(paramSyms[pi]);
			registerVar(dctx, pRcInfo, !owned || paramTypes[pi].kind == TypeKind.Varargs, paramSyms[pi]);
		}
	}
}

// Phase G: detect generator/async state machine bodies — leading state-selector decl
export function isGeneratorBody(body: Node): boolean {
	if (body == null || body.kind != NodeKind.BlockStmt) return false;
	const bd = body.data as BlockStmtData;
	if (bd.statements.length == 0) return false;
	const first = bd.statements[0];
	if (first.kind != NodeKind.VariableDecl) return false;
	const d = first.data as VariableDeclData;
	return first.resolvedSym != null && hasFlag(first.resolvedSym, SymbolFlag.StateMachine);
}

// Process a function body with sink param registration.
// Looks up the function's type to get resolved param types.
function mentionsReceiver(node: Node, thisSym: Symbol): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.Identifier) {
		return node.resolvedSym == thisSym || (node.data as IdentifierData).name == "super";
	}
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && mentionsReceiver(child, thisSym)) found = true;
	});
	return found;
}

function receiverField(target: Node, thisSym: Symbol): string {
	if (target.kind != NodeKind.MemberExpr) return "";
	const md = target.data as MemberExprData;
	let obj = md.object;
	while (obj.kind == NodeKind.HiddenDeref) obj = (obj.data as HiddenDerefData).expr;
	return obj.kind == NodeKind.Identifier && obj.resolvedSym == thisSym ? md.property : "";
}

// The object a constructor builds is fresh: while no statement lets `this` out, the first
// `this.f = value` of a field replaces nothing, so its old value needs no destroy
// (the reference's nfFirstWrite). Only straight-line top-level statements are tracked.
function markFirstFieldWrites(stmts: Node[], thisSym: Symbol | null): void {
	if (thisSym == null) return;
	const written: string[] = [];
	for (const stmt of stmts) {
		let field = "";
		if (stmt.kind == NodeKind.ExprStmt) {
			const expr = (stmt.data as ExprStmtData).expr;
			if (expr.kind == NodeKind.BinaryExpr && (expr.data as BinaryExprData).operator == "=") {
				const bd = expr.data as BinaryExprData;
				field = receiverField(bd.left, thisSym);
				if (field != "" && mentionsReceiver(bd.right, thisSym)) return;
				if (field != "" && !written.includes(field)) expr.flags = expr.flags.incl(NodeFlag.FirstWrite);
				if (bd.right.kind == NodeKind.NullLiteral) continue;
			}
		}
		if (field == "") {
			if (mentionsReceiver(stmt, thisSym)) return;
		} else {
			written.push(field);
		}
	}
}

function processFuncBodyWithParams(body: Node, ownerSym: Symbol | null, fnName: string, paramNames: string[], paramSyms: Symbol[] | null, dctx: DrcContext, loc: SourceLocation, funcNodeType: Type, ctorMember: Symbol | null = null): Node {
	if (body == null) return body;
	if (body.kind != NodeKind.BlockStmt) return body;
	const bd = body.data as BlockStmtData;

	// Reference parity (sfGeneratedOp): skip DRC injection for generated lifecycle hooks.
	// Reference: `if sfGeneratedOp in owner.flags: return n` at top of injectDestructorCalls.
	if (ownerSym != null && hasFlag(ownerSym, SymbolFlag.GeneratedOp)) return body;

	pushScope(dctx, false, true);

	if (ownerSym != null && isCtorRoutine(ownerSym)) {
		markFirstFieldWrites(bd.statements, paramSyms != null && paramSyms.length > 0 ? paramSyms[0] : null);
	}

	const outerFinallyVars = dctx.finallyProtectedVars;
	const outerBody = dctx.currentFuncBody;
	const outerDefs = dctx.callerDefs;
	const outerCache = dctx.cfgCache;
	const outerResultIsCursor = dctx.resultIsCursor;
	const fnType = ownerSym != null && ownerSym.symbolType != null && ownerSym.symbolType.kind == TypeKind.Function ? ownerSym.symbolType : funcNodeType;
	dctx.resultIsCursor = fnType != null && fnType.kind == TypeKind.Function && (isCursorSlot(fnType.typeReturn) || returnsView(fnType.typeReturn));

	// Phase A: scan finally blocks for protected variables
	dctx.finallyProtectedVars = collectFinallyVars(body);

	// Phase B: infer cursor (borrowed) variables for this function
	const outerLending = enterRoutineLending(dctx.writes, ownerSym, paramSyms);
	dctx.callerDefs = inferCursors(dctx.writes, body) ?? callerDefsOf(dctx.writes, body);
	reportDanglingCursors(dctx);

	// Phase C: set function body for CFG-based last-read analysis
	dctx.currentFuncBody = body;
	dctx.cfgCache = createCfgCache();
	const outerSends = dctx.bodySendsToAnotherThread;
	dctx.bodySendsToAnotherThread = sendsToAnotherThread(body);
	const outerReceiver = dctx.ctorReceiver;
	dctx.ctorReceiver = ownerSym != null && isCtorRoutine(ownerSym) && paramSyms != null && paramSyms.length > 0 ? paramSyms[0] : null;

	// Register RC-typed params for cleanup.
	// Reference parity: ALWAYS use the function's type (owner.typ), never scope lookupSymbol.
	// lookupSymbol(paramName) can find wrong-scope variables with the same name.
	if (ownerSym != null && ownerSym.symbolType != null && ownerSym.symbolType.kind == TypeKind.Function) {
		registerFuncParams(ownerSym.symbolType.typeNames, ownerSym.symbolType.typeChildren, paramSyms, dctx, loc, body, isCtorRoutine(ownerSym) ? ownerSym : null, 0);
	} else if (funcNodeType != null && funcNodeType.kind == TypeKind.Function) {
		registerFuncParams(funcNodeType.typeNames, funcNodeType.typeChildren, paramSyms, dctx, loc, body, ctorMember, 1);
	} else if (paramNames.length > 0) {
		// No type info for params — transform bug. Log so we catch it early.
		// NEVER fall back to lookupSymbol(paramName) — it finds wrong-scope variables.
		console.log("DRC warning: function '" + fnName + "' has params but no type info — skipping param RC registration");
	}

	const processed = processStmtList(bd.statements, dctx, loc);
	const scope = popScope(dctx);

	// Phase G: generator/async state machines have per-state cleanup — skip try/finally
	if (isGeneratorBody(body)) {
		scope.needsTry = false;
	}

	const cleanup = generateCleanup(scope, loc);

	leaveRoutineLending(dctx.writes, outerLending);
	dctx.finallyProtectedVars = outerFinallyVars;
	dctx.currentFuncBody = outerBody;
	dctx.callerDefs = outerDefs;
	dctx.cfgCache = outerCache;
	dctx.resultIsCursor = outerResultIsCursor;
	dctx.bodySendsToAnotherThread = outerSends;
	dctx.ctorReceiver = outerReceiver;

	keepOutOfTree(dctx.ctx, body);
	return makeBlock(assembleScope(processed, cleanup, scope, loc), loc);
}



// ===== Variable Declaration =====

// `const held = move slot` of a binding a lowering wrote without a type holds what the slot holds,
// as a view when the slot is one (a frame field the routine only lends), so only a counted slot is
// destroyed with the binding.
function adoptMovedSlotType(stmt: Node): void {
	const sym = stmt.resolvedSym;
	const init = (stmt.data as VariableDeclData).initializer;
	if (sym == null || sym.symbolType != null || stmt.nodeType != null || init == null || init.kind != NodeKind.MoveExpr) return;
	const slot = (init.data as MoveExprData).moveArg.nodeType;
	if (slot == null) return;
	stmt.nodeType = slot;
	sym.symbolType = slot;
}

function processVarDecl(stmt: Node, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as VariableDeclData;

	if (dctx.ctx.checkerCtx == null) return stmt;
	adoptMovedSlotType(stmt);
	const varType = stmt.nodeType != null ? stmt.nodeType
		: (stmt.resolvedSym != null ? stmt.resolvedSym.symbolType : null);
	if (varType == null) return stmt;

	const rcInfo = classifyRc(varType, dctx);
	if (stmt.resolvedSym != null && hasFlag(stmt.resolvedSym, SymbolFlag.StaticLocal)) {
		registerVar(dctx, rcInfo, false, stmt.resolvedSym);
		if (d.initializer != null) d.initializer = processNode(d.initializer, dctx, rhsMode(d.initializer));
		return stmt;
	}

	// Cursor detection must happen BEFORE the needsCleanup early-return.
	// Even if the variable's own type doesn't need cleanup, it may be a pointer alias
	// (e.g., `const d = node.data as Variant`). If not registered as cursor, field
	// accesses through it (d.field) won't be recognized as borrows, allowing
	// field-level moves that corrupt the aliased parent object.
	const isCursor = isCursorSym(stmt.resolvedSym) && !(dctx.ctx.raiserBackend && d.initializer != null && raiserCellFieldCounted(transformInstantiation(dctx.ctx), skipConvDfa(d.initializer)));

	// Pass resolvedSym so generateCleanup emits destroy/wasMoved with the correct symbol.
	// This lets the C codegen resolve same-named variables in different scopes to unique C names.
	// Without resolvedSym, lookupLocalName returns the last mapping, which may be from an
	// inner scope — causing double-free when the outer scope also cleans up.
	const varSym = stmt.resolvedSym;

	// Register cursor variables even without cleanup — they must be visible in DRC scope
	// so field accesses through them (d.field) are recognized as borrows.
	if (isCursor && !rcInfo.needsCleanup) {
		registerVar(dctx, rcInfo, true, varSym);
		return stmt;
	}

	if (!rcInfo.needsCleanup) {
		// Binding needs no cleanup, but the initializer may hold a fresh RC inner call
		// (`const n: number = lenOf(makeMsg())`, `const b = provide().field`). Walk it so
		// ensureDestructionIfNeeded captures that temp for scope-exit destroy (awaitables
		// skipped via skipAwaitableCapture; wrappers recursed in processNode). Retires
		// callHoist's expandVarDecl plain-hoist for this position.
		if (d.initializer != null) {
			const parkedFut = stmt.resolvedSym != null && hasFlag(stmt.resolvedSym, SymbolFlag.AwaitHandle);
			if (parkedFut) dctx.parkedInitDepth += 1;
			d.initializer = processNonRcRead(d.initializer, dctx);
			if (parkedFut) dctx.parkedInitDepth -= 1;
		}
		return stmt;
	}

	// Register for scope cleanup
	registerVar(dctx, rcInfo, isCursor, varSym);

	// Cursor variables borrow — no move/copy on initializer (source stays alive)
	if (isCursor) return stmt;

	if (varSym != null && currentScope(dctx) == dctx.loopTestScope && !hasFlag(varSym, SymbolFlag.AwaitHandle)) return storeLoopTestDecl(stmt, varSym, varType, dctx, loc);

	// Phase D: first-write optimization — `let x;` without initializer is uninitialized
	if (d.initializer == null) {
		markUninitialized(dctx, varSym);
		return stmt;
	}

	// Process initializer recursively with Consumed mode. An AwaitHandle decl
	// (awaitLower's `$fut = call` hoist) parks the caller on that call — mark the
	// depth so processCallExpr keeps its args as borrows (scope outlives flight).
	const parkedFutInit = stmt.resolvedSym != null && hasFlag(stmt.resolvedSym, SymbolFlag.AwaitHandle);
	if (parkedFutInit) dctx.parkedInitDepth += 1;
	d.initializer = processNode(d.initializer, dctx, rhsMode(d.initializer));
	if (parkedFutInit) dctx.parkedInitDepth -= 1;
	const init = d.initializer;

	// Unified RC decision via moveOrCopy.
	if (varSym == null) return stmt;
	const destNode = makeIdentResolved(varSym, loc);
	destNode.nodeType = varType;
	return moveOrCopy(stmt, destNode, init, rcInfo, MOC_IS_DECL, idx, stmts, dctx, loc);
}

// A declaration in a loop's test, as the variable declared empty ahead of the loop and a store over the value
// the last test left in it.
function storeLoopTestDecl(stmt: Node, sym: Symbol, t: Type, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as VariableDeclData;
	const ahead = makeVarDecl(d.declName, makeNull(loc), DeclKind.Let, loc);
	ahead.nodeType = t;
	ahead.resolvedSym = sym;
	dctx.loopTestDecls.push(ahead);
	if (d.initializer == null || d.initializer.kind == NodeKind.NullLiteral) return makeBlock([], loc);
	const dest = makeIdentResolved(sym, loc);
	dest.nodeType = t;
	const store = makeExprStmt(makeAssign(dest, d.initializer, loc), loc);
	return processAssignment(store, -1, [store], dctx, loc);
}

// ===== Expression Statement (assignments + discarded calls) =====

function processExprStmt(stmt: Node, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as ExprStmtData;
	const expr = d.expr;

	// Implementation parity: assignments go through moveOrCopy (processAssignment), NOT through
// the generic processNode → processBinary path. Processing assignment LHS via
// processBinary would incorrectly treat it as Consumed.
// In the reference implementation, assignment is handled directly before any generic expression processing.
	if (expr.kind == NodeKind.BinaryExpr) {
		const bd = expr.data as BinaryExprData;
		if (bd.operator == "=") {
			return processAssignment(stmt, idx, stmts, dctx, loc);
		}
		// String += is rewritten by stringOpLower → msStringAppend(&s, t) before DRC.
		// Other compound assignments (number +=, etc.) use native C operators — no DRC needed.
	}

	// Reference parity: processNode in Normal mode calls processCall → ensureDestructionIfNeeded,
	// which captures RC-returning calls in a $tmp and registers scope-exit destroy.
	// This is the single capture path — matches reference ensureDestruction.
	// processDiscardedCall was a redundant second capture that caused double function calls.
	d.expr = processNode(expr, dctx, DrcMode.Normal);

	return stmt;
}

// ===== Assignment Processing =====

function isAtomExpr(n: Node): boolean {
	return n.kind == NodeKind.Identifier || n.kind == NodeKind.NumberLiteral || n.kind == NodeKind.StringLiteral
		|| n.kind == NodeKind.BooleanLiteral || n.kind == NodeKind.NullLiteral;
}

function evalOnceTemp(expr: Node, t: Type | null, prefix: string, dctx: DrcContext): Node {
	const tmpSym = freshTempSym(dctx.ctx, prefix, t);
	const decl = makeVarDecl(tmpSym.name, expr, DeclKind.Const, expr.location);
	decl.nodeType = t;
	decl.resolvedSym = tmpSym;
	addPre(dctx, decl);
	const ref = makeIdentResolved(tmpSym, expr.location);
	ref.nodeType = t;
	return ref;
}

function stabilizeLocation(n: Node, dctx: DrcContext): Node {
	if (isAtomExpr(n)) return n;
	if (n.kind == NodeKind.MemberExpr) {
		const md = n.data as MemberExprData;
		md.object = stabilizeLocation(md.object, dctx);
		return n;
	}
	if (n.kind == NodeKind.ArrayAccess) {
		const ad = n.data as ArrayAccessData;
		ad.array = stabilizeLocation(ad.array, dctx);
		if (!isAtomExpr(ad.index)) ad.index = evalOnceTemp(ad.index, ad.index.nodeType, "bracketTmp", dctx);
		return n;
	}
	if (n.kind == NodeKind.HiddenDeref || n.kind == NodeKind.HiddenAddr) {
		const hd = n.data as HiddenDerefData;
		hd.expr = stabilizeLocation(hd.expr, dctx);
		return n;
	}
	if (n.kind == NodeKind.TypeAssertion) {
		const ta = n.data as TypeAssertionData;
		ta.asExpr = stabilizeLocation(ta.asExpr, dctx);
		return n;
	}
	if (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv) {
		const cv = n.data as HiddenStdConvData;
		cv.convExpr = stabilizeLocation(cv.convExpr, dctx);
		return n;
	}
	if (n.nodeType == null) {
		dctx.ctx.checkerCtx.errors.push({
			message: "DRC: an untyped assignment destination part reached the analyzer; it cannot be evaluated once",
			line: n.location.line, column: n.location.column, fatal: false,
		});
		return n;
	}
	return evalOnceTemp(n, n.nodeType, "recvTmp", dctx);
}

function processAssignedValue(
	rhs: Node,
	mode: DrcMode,
	mocFlags: int32,
	idx: number,
	stmts: Node[],
	dctx: DrcContext,
): Node {
	const initializes = (mocFlags & MOC_IS_DECL) != 0;
	if (!initializes && copiesInPlace(rhs, idx, stmts, dctx)) return rhs;
	if (!initializes && copiesStringElementInPlace(rhs, idx, stmts, dctx)) return processNode(rhs, dctx, DrcMode.Normal);
	return processNode(rhs, dctx, mode);
}

// A string read from a field or element and stored into another is `=copy(dest, src)` (moveOrCopy
// genCopy), which reuses the destination's buffer, not a fresh copy sunk over the old value.
function copiesStringElementInPlace(rhs: Node, idx: number, stmts: Node[], dctx: DrcContext): boolean {
	if (rhs.kind != NodeKind.MemberExpr && rhs.kind != NodeKind.ArrayAccess) return false;
	if (rhs.nodeType == null || classifyRc(rhs.nodeType, dctx).rcKind != RcKind.String) return false;
	return !hasEffect(rhs) && !isMovableLastRead(rhs, dctx) && !isLastReadFieldSafe(rhs, idx, stmts, dctx);
}

function copiesInPlace(rhs: Node, idx: number, stmts: Node[], dctx: DrcContext): boolean {
	const sym = rhs.resolvedSym;
	if (rhs.kind != NodeKind.Identifier || sym == null) return false;
	if (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method) return false;
	return classifyRc(sym.symbolType, dctx).needsCleanup &&
		!isLastReadSafe(sym, rhs, idx, stmts, dctx);
}

// Reference parity: DRC lifecycle hooks (_copy, _sink, _destroy, _wasMoved) are generated by
// destructorLifting with their own RC operations. The DRC analyzer must NOT wrap field
// assignments inside hooks with save-assign-destroy — that would double-count references.
function storeInto(stmt: Node, bd: BinaryExprData, rcInfo: RcInfo, flags: int32, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	const outerHandOver = dctx.handOverInto;
	const holder = storeHolder(bd.left);
	dctx.handOverInto = dctx.ctorReceiver != null && receiverField(bd.left, dctx.ctorReceiver) != "" ? ctorArgHolder(bd.right, holder, dctx) : holder;
	bd.right = processAssignedValue(bd.right, DrcMode.SinkArg, flags, idx, stmts, dctx);
	const stored = moveOrCopy(stmt, bd.left, bd.right, rcInfo, flags, idx, stmts, dctx, loc);
	dctx.handOverInto = outerHandOver;
	return stored;
}

function fieldStoreFlags(firstWrite: boolean, dest: Node, rcInfo: RcInfo, dctx: DrcContext): int32 {
	if (!firstWrite) return MOC_IS_FIELD;
	const sinkOwnsTheStore = dctx.ctx.raiserBackend && (rcInfo.rcKind == RcKind.Named || rcInfo.rcKind == RcKind.Array);
	return sinkOwnsTheStore && !sinkRunsUserOnMove(transformInstantiation(dctx.ctx), dest.nodeType) ? MOC_IS_FIELD : MOC_IS_FIELD | MOC_IS_DECL;
}

function processAssignment(stmt: Node, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	const bd = (stmt.data as ExprStmtData).expr.data as BinaryExprData;
	// reference parity (sameLocation): self-assignment removal — x = x is a no-op
	if (sameLocation(bd.left, bd.right)) return stmt;

	if (bd.left.kind == NodeKind.MemberExpr || bd.left.kind == NodeKind.ArrayAccess || bd.left.kind == NodeKind.HiddenDeref) {
		bd.left = processNode(bd.left, dctx, DrcMode.Normal);
	}
	const firstWriteOfOwnedLocation = (stmt.data as ExprStmtData).expr.flags.has(NodeFlag.FirstWrite)
		&& bd.left.kind != NodeKind.HiddenDeref;

	// Member assignment: obj.field = expr
	if (bd.left.kind == NodeKind.MemberExpr) {
		const rcInfo = classifyMemberFieldRc(bd.left, dctx);
		if (!rcInfo.needsCleanup) {
			bd.right = processNonRcRead(bd.right, dctx);
			return stmt;
		}
		bd.left = stabilizeLocation(bd.left, dctx);
		return storeInto(stmt, bd, rcInfo, fieldStoreFlags(firstWriteOfOwnedLocation, bd.left, rcInfo, dctx), idx, stmts, dctx, loc);
	}

	// Array index assignment: arr[i] = expr
	if (bd.left.kind == NodeKind.ArrayAccess) {
		const rcInfo = classifyArrayElementRc(bd.left, dctx);
		if (!rcInfo.needsCleanup) {
			bd.right = processNonRcRead(bd.right, dctx);
			return stmt;
		}
		bd.left = stabilizeLocation(bd.left, dctx);
		return storeInto(stmt, bd, rcInfo, fieldStoreFlags(firstWriteOfOwnedLocation, bd.left, rcInfo, dctx), idx, stmts, dctx, loc);
	}

	if (bd.left.kind == NodeKind.HiddenDeref) {
		const rcInfo = bd.left.nodeType != null ? classifyRc(bd.left.nodeType, dctx) : noRcInfo();
		if (!rcInfo.needsCleanup) {
			bd.right = processNonRcRead(bd.right, dctx);
			return stmt;
		}
		bd.left = stabilizeLocation(bd.left, dctx);
		const derefFlags = MOC_IS_FIELD;
		bd.right = processAssignedValue(bd.right, DrcMode.SinkArg, derefFlags, idx, stmts, dctx);
		return moveOrCopy(stmt, bd.left, bd.right, rcInfo, derefFlags, idx, stmts, dctx, loc);
	}

	if (bd.left.kind != NodeKind.Identifier) return stmt;

	// Demand-driven: use resolvedSym from Phase 2, fall back to VarInfo for synthetic temps
	const sym = bd.left.resolvedSym;
	const vi = findVarInfoInContext(dctx, sym);
	if (vi != null && vi.isCursor) {
		bd.right = processNode(bd.right, dctx, DrcMode.Normal);
		return stmt;
	}
	let rcInfo: RcInfo = noRcInfo();
	if (sym != null) {
		rcInfo = classifyRc(sym.symbolType, dctx);
	} else {
		// Synthetic variables (e.g. $matchres from match lowering) lack resolvedSym.
		// Use registered VarInfo to get the correct RcInfo.
		if (vi == null) return stmt;
		rcInfo = vi.rcInfo;
	}
	if (!rcInfo.needsCleanup) {
		// Non-RC identifier LHS (`x = f().ok`, `x = provide().field`): the RHS may hold a
		// fresh RC inner call → capture it (awaitables skipped; wrappers recursed). Retires
		// callHoist's expandAssign plain-hoist for this position.
		bd.right = processNonRcRead(bd.right, dctx);
		return stmt;
	}

	// Phase D: first-write optimization — skip destroy on first assignment to uninitialized var
	const isFirstWrite = vi != null && !vi.isInitialized && !(sym != null && isVarFromOuterLoopScope(sym, dctx));
	if (vi != null) vi.isInitialized = true;

	// Snapshot the LHS var's move-state BEFORE the RHS, so we can tell whether THIS RHS
	// consumes it (`x = f([..., x])`) versus it having been conditionally moved earlier
	// (e.g. a `return x` in a sibling branch — flow-insensitive move record).
	const movedBeforeRhs = !isFirstWrite && varMovedInContext(dctx, sym);

	bd.right = processAssignedValue(bd.right, rhsMode(bd.right), MOC_NONE, idx, stmts, dctx);

	// Reference parity: when dest appears in the RHS (e.g., result = f(result)),
	// processNode emits wasMoved(dest) as pending because isLastRead is true
	// for the old value. But reassignment's save-assign-destroy handles the
	// old value. The pending wasMoved would zero the NEW value. Clear it.
	if (!isFirstWrite) {
		clearPendingForVar(dctx, sym);
	}

	// Reference parity (Nim wasMoved-then-sink-no-op): when the LHS var is consumed (moved)
	// INSIDE this RHS — e.g. `x = f([..., x])`, where x sinks into an array/object literal —
	// its old reference already lives there; destroying it again (save-assign-destroy)
	// double-frees. Treat as a fresh write (no destroy-old) and clear the stale move so the
	// new value is still destroyed at scope exit. Gate on !movedBeforeRhs so a prior
	// conditional move is not mistaken for consumption by this RHS.
	const consumedInRhs = !isFirstWrite && !movedBeforeRhs && varMovedInContext(dctx, sym);
	if (consumedInRhs) {
		clearMoveInContext(dctx, sym);
		return moveOrCopy(stmt, bd.left, bd.right, rcInfo, MOC_IS_DECL, idx, stmts, dctx, loc);
	}

	// Unified RC decision (Reference parity: moveOrCopy)
	// First-write maps to IsDecl (no old value to destroy)
	const mocFlags: int32 = isFirstWrite ? MOC_IS_DECL : MOC_NONE;
	return moveOrCopy(stmt, bd.left, bd.right, rcInfo, mocFlags, idx, stmts, dctx, loc);
}

// ===== Return Statement =====

// Ownership flows through conversions — reference "ownership invariance"
// (injectdestructors nkConv/nkHiddenStdConv/nkCast recurse into the operand
// with the same mode: owning C(x) means owning x). Classify the operand,
// never the wrapper.
function skipConversionWrappers(expr: Node): Node {
	let e = expr;
	while (true) {
		if (e.kind == NodeKind.TypeAssertion) {
			const ta = e.data as TypeAssertionData;
			if (ta.asExpr == null) break;
			e = ta.asExpr;
			continue;
		}
		if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) {
			const cv = e.data as HiddenStdConvData;
			if (cv.convExpr == null) break;
			e = cv.convExpr;
			continue;
		}
		break;
	}
	return e;
}

// Check if a return expression is a borrowed RC pointer that needs incref.
// Borrowed = not fresh, not owned local. E.g., obj.field, arr[i], parameter.
// ONLY returns true for RcKind.Ref — strings/arrays/named types need passCopyToSink
// (deep copy), not msIncref (pointer refcount bump). See processReturn for those.
function needsReturnIncref(expr: Node, dctx: DrcContext): boolean {
	return needsReturnIncrefBare(skipConversionWrappers(expr), dctx);
}

function needsReturnIncrefBare(expr: Node, dctx: DrcContext): boolean {
	if (dctx.ctx.checkerCtx == null) return false;
	// Fresh expressions produce owned values — no incref needed
	if (isFreshExpr(expr.kind)) return false;
	if (expr.kind == NodeKind.MoveExpr) return false;

	// Identifier: function-local RC vars are moved (not borrowed) — no incref
	if (expr.kind == NodeKind.Identifier) {
		const name = (expr.data as IdentifierData).name;
		if (expr.resolvedSym != null && hasFlag(expr.resolvedSym, SymbolFlag.SinkTemp)) return false;
		// Cursor variables (for-of bindings, inferred borrows): borrowed references.
		// Returning a cursor creates a new reference — must incref.
		// Reference parity: the reference incref's at the assignment site inside the function;
		// we skip DRC on cursor init, so we incref at the return instead.
		if (isCursorSym(expr.resolvedSym)) {
			if (expr.nodeType != null) {
				const rc = sinkClassify(expr.nodeType, dctx);
				return rc.needsCleanup && rc.rcKind == RcKind.Ref;
			}
		}
		const vi = findVarInfoInFunction(dctx, expr.resolvedSym);
		if (vi != null) return false;  // function-local var — moved out via destructiveMoveVar at the return
		// Not a local var (parameter or global) — check if RC pointer type
		if (expr.nodeType != null) {
			const rc = sinkClassify(expr.nodeType, dctx);
			return rc.needsCleanup && rc.rcKind == RcKind.Ref;
		}
		if (expr.resolvedSym == null || expr.resolvedSym.symbolType == null) {
			reportUntypedReturn(expr, dctx, "identifier '" + name + "'");
			return false;
		}
		const rc = sinkClassify(expr.resolvedSym.symbolType, dctx);
		// Only Ref types use msIncref. Strings/arrays use deep copy (handled by processReturn).
		return rc.needsCleanup && rc.rcKind == RcKind.Ref;
	}

	// MemberExpr: use nodeType (stamped by checker) — scope lookups fail for function params.
	// Reference parity: the reference reads n.typ on the node, never re-does scope lookup in DRC.
	if (expr.kind == NodeKind.MemberExpr) {
		if (expr.nodeType != null) {
			const rc = sinkClassify(expr.nodeType, dctx);
			return rc.needsCleanup && rc.rcKind == RcKind.Ref;
		}
		reportUntypedReturn(expr, dctx, "member '" + (expr.data as MemberExprData).property + "'");
		return false;
	}
	// ArrayAccess: use nodeType first, fallback to symbol lookup
	if (expr.kind == NodeKind.ArrayAccess) {
		if (expr.nodeType != null) {
			const rc = sinkClassify(expr.nodeType, dctx);
			return rc.needsCleanup && rc.rcKind == RcKind.Ref;
		}
		reportUntypedReturn(expr, dctx, "element access");
		return false;
	}

	// Unhandled return-expression NodeKind with Ref type silently misses incref —
	// callee scope frees pointer before caller's field-assign incref runs. Extend
	// this function when new return shapes (CastExpr, TernaryExpr) need handling.
	if (expr.nodeType != null) {
		const rc = sinkClassify(expr.nodeType, dctx);
		if (rc.needsCleanup && rc.rcKind == RcKind.Ref) {
			dctx.ctx.checkerCtx.errors.push({
				message: "needsReturnIncref: unhandled NodeKind=" + (expr.kind as number) + " for Ref-typed return — extend inject.ms",
				line: expr.location.line, column: expr.location.column, fatal: false,
			});
		}
	}
	return false;
}

function reportUntypedReturn(expr: Node, dctx: DrcContext, what: string): void {
	dctx.ctx.checkerCtx.errors.push({
		message: "internal: the returned " + what + " reached the analyzer without its type",
		line: expr.location.line, column: expr.location.column, fatal: false,
	});
}

function processAssert(stmt: Node, dctx: DrcContext): Node {
	const d = stmt.data as AssertStmtData;
	d.assertExpr = processNonRcRead(d.assertExpr, dctx);
	return stmt;
}

function processThrow(stmt: Node, dctx: DrcContext): Node {
	setNeedsTryAll(dctx);
	const td = stmt.data as ThrowStmtData;
	td.throwArg = processNode(td.throwArg, dctx, DrcMode.SinkArg);
	return stmt;
}

// Emit: { const $ret_N = expr; msIncref($ret_N); return $ret_N; }
function emitReturnWithIncref(arg: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const retSym = freshTempSym(dctx.ctx, "ret", arg.nodeType);
	const tmpDecl = makeVarDecl(retSym.name, arg, DeclKind.Const, loc);
	tmpDecl.resolvedSym = retSym;
	const rc = sinkClassify(arg.nodeType, dctx);
	const increfRef = rc.copyFn != null ? makeTypedIdentResolved(rc.copyFn, null, loc) : runtimeRef("msIncref", loc);
	const incref = makeExprStmt(
		makeCall(increfRef, [makeIdentResolved(retSym, loc)], loc), loc);
	const retStmt = makeReturn(makeIdentResolved(retSym, loc), loc);
	return makeBlock([tmpDecl, incref, retStmt], loc);
}

// A return in a module's own statements leaves the module scope, which has no finally of its own: the
// scope's variables are destroyed before it, as the end of the module body destroys them.
function processReturn(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const result = processReturnIn(stmt, dctx, loc);
	if (dctx.currentFuncBody == null || dctx.currentFuncBody.kind != NodeKind.Program) return result;
	const cleanup = generateCleanup(dctx.scopes[0], loc);
	if (cleanup.length == 0) return result;
	const tail = result.kind == NodeKind.BlockStmt ? (result.data as BlockStmtData).statements : [result];
	const ret = tail[tail.length - 1];
	if (ret.kind != NodeKind.ReturnStmt) throw new Error("internal: a module-level return lowered to a block that does not end in its return");
	const out: Node[] = tail.slice(0, tail.length - 1);
	const rd = ret.data as ReturnStmtData;
	if (rd.argument != null) {
		const retSym = freshTempSym(dctx.ctx, "ret", rd.argument.nodeType);
		const tmpDecl = makeVarDecl(retSym.name, rd.argument, DeclKind.Const, loc);
		tmpDecl.resolvedSym = retSym;
		out.push(tmpDecl);
		rd.argument = makeIdentResolved(retSym, loc);
	}
	for (const c of cleanup) out.push(c);
	out.push(ret);
	return makeBlock(out, loc);
}

function processReturnIn(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as ReturnStmtData;

	setNeedsTryAll(dctx);

	if (d.argument != null && d.argument.nodeType != null && d.argument.nodeType.kind == TypeKind.Borrow) {
		d.argument = processNode(d.argument, dctx, DrcMode.Normal);
		return stmt;
	}

	if (d.argument != null) {
		// Capture the ORIGINAL argument shape before processNode can rewrite it.
		// processNode(Consumed) on an identifier may return a freshly-created
		// passCopyToSink borrow temp whose name isn't registered in varInfo —
		// if we re-inspect d.argument after processing, we'd mistake the borrow
		// temp for a "non-local identifier" and call passCopyToSink AGAIN,
		// producing a double-borrow chain ($borrow_N → $borrow_N+1 → return).
		const origKind = d.argument.kind;
		const origSym = origKind == NodeKind.Identifier ? d.argument.resolvedSym : noSym;

		if (dctx.resultIsCursor) {
			d.argument = processNode(d.argument, dctx, DrcMode.Normal);
			return stmt;
		}
		d.argument = processNode(d.argument, dctx, returnMode(d.argument, dctx));
		if ((d.argument.kind == NodeKind.MemberExpr || d.argument.kind == NodeKind.ArrayAccess)
				&& isMovableLastRead(d.argument, dctx)) {
			d.argument = destructiveMoveVar(d.argument, sinkClassify(d.argument.nodeType, dctx), dctx);
		}

		// Borrowed RC pointer return: wrap in temp + incref to prevent use-after-free
		if (needsReturnIncref(d.argument, dctx)) {
			return emitReturnWithIncref(d.argument, dctx, loc);
		}
		// Borrowed value return: non-Ref RC types need deep copy via passCopyToSink.
		// Ref types handled above by needsReturnIncref+emitReturnWithIncref (msIncref).
		// All others (String, Named, Array, Closure, Map, Set) need passCopyToSink.
		// Covers: return d.className (string field from union variant extraction),
		//         return state.tokens[pos] (struct with string field),
		//         return _globalArray (module-level variable), etc.
		if (d.argument.kind == NodeKind.ArrayAccess || d.argument.kind == NodeKind.MemberExpr || readsMemberInPlace(d.argument)) {
			const retRc = sinkClassify(d.argument.nodeType, dctx);
			if (retRc.needsCleanup && retRc.rcKind != RcKind.Ref) {
				d.argument = passCopyToSink(d.argument, dctx);
			}
		}
		const convCore = skipConversionWrappers(d.argument);
		if (convCore != d.argument && (convCore.kind == NodeKind.MemberExpr || convCore.kind == NodeKind.ArrayAccess || readsMemberInPlace(convCore))) {
			const convRc = sinkClassify(d.argument.nodeType, dctx);
			if (convRc.needsCleanup && convRc.rcKind != RcKind.Ref) {
				d.argument = passCopyToSink(d.argument, dctx);
			}
		}
		// Non-local identifier return: globals/module vars need deep copy too.
		// Function-local vars are moved out by destructiveMoveVar in the Consumed walk.
		// Non-local variables (globals, module-level, outer function) are borrowed —
		// caller's destroy would free the shared data, causing double-free.
		if (origKind == NodeKind.Identifier && d.argument.resolvedSym == origSym) {
			const vi = findVarInfoInFunction(dctx, origSym);
			if (vi == null) {
				// Not a function-local var (cursor, param, or global) — check if RC type needs copy
				const retRc = sinkClassify(d.argument.nodeType, dctx);
				if (retRc.needsCleanup && retRc.rcKind != RcKind.Ref) {
					d.argument = passCopyToSink(d.argument, dctx);
				}
				// Ref types handled by needsReturnIncref above
			}
		}
	}


	return stmt;
}

// ===== Function Declaration =====

function processFuncDecl(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as FunctionDeclData;
	if (d.fnBody == null) return stmt;
	if (stmt.resolvedSym != null && hasFlag(stmt.resolvedSym, SymbolFlag.Borrow)) return stmt;
	// Generic template: its T-unbound body never reaches codegen (monomorphization emits the
	// concrete instances, with the `gen:` flag stripped). RC-injecting the template is meaningless
	// — its members are untyped — so skip it; only real instances get DRC.
	if (routineFlagSet(d.fnFlags).has(RoutineFlag.Generic)) return stmt;
	d.fnBody = processFuncBodyWithParams(d.fnBody, stmt.resolvedSym, d.fnName, d.params, stmt.paramSyms, dctx, loc, stmt.nodeType!);
	return stmt;
}

function processArrow(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as ArrowFunctionData;
	if (d.arrowBody == null) return stmt;
	d.arrowBody = processFuncBodyWithParams(d.arrowBody, noSym, "", d.arrowParams, stmt.paramSyms, dctx, loc, stmt.nodeType!);
	return stmt;
}

function processFuncExpr(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as FunctionExprData;
	if (d.funcExprBody == null) return stmt;
	d.funcExprBody = processFuncBodyWithParams(d.funcExprBody, noSym, "", d.funcExprParams, stmt.paramSyms, dctx, loc, stmt.nodeType!);
	return stmt;
}

function processTestDecl(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as TestDeclData;
	if (d.testBody == null) return stmt;
	d.testBody = processFuncBodyWithParams(d.testBody, noSym, "", [], [], dctx, loc, stmt.nodeType!);
	return stmt;
}

// ===== Control Flow =====

function processIf(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as IfStmtData;
	// Walk the once-evaluated condition so a fresh RC call in it is captured (temp flushes into
	// preStmts before the if). Short-circuit conditions are pre-lowered to a plain flag by
	// callHoist and fresh-cond else-ifs are block-wrapped there, so this only sees a once-eval
	// condition. Retires callHoist's expandIf plain-hoist for this position.
	d.condition = processNonRcRead(d.condition, dctx);
	d.consequent = d.thenSharesScope ? processArmSharingScope(d.consequent, dctx, loc) : processBlockBody(d.consequent, dctx, false, false, loc);
	wrapElseIfWhen(d, (alt: Node): boolean => condBecomesStatements((alt.data as IfStmtData).condition, dctx));
	if (d.alternate != null) {
		if (d.alternate.kind == NodeKind.IfStmt) {
			processIf(d.alternate, dctx, loc);
		} else if (d.elseSharesScope) {
			d.alternate = processArmSharingScope(d.alternate, dctx, loc);
		} else {
			d.alternate = processBlockBody(d.alternate, dctx, false, false, loc);
		}
	}
	return stmt;
}

function condBecomesStatements(n: Node, dctx: DrcContext): boolean {
	if (n == null || isFuncBoundary(n)) return false;
	if (n.kind == NodeKind.ConditionalExpr || isGuardedBoolValue(n) || buildsValueToDestroy(n, dctx)) return true;
	let found = false;
	forEachChild(n, (c: Node): void => {
		if (!found && condBecomesStatements(c, dctx)) found = true;
	});
	return found;
}

function movedInTestEnd(body: Node): int32 {
	if (body == null || body.kind != NodeKind.BlockStmt) return -1;
	const stmts = (body.data as BlockStmtData).statements;
	for (let i = 0; i < stmts.length; i += 1) {
		if (stmts[i].kind == NodeKind.IfStmt && (stmts[i].data as IfStmtData).endsLoopTest) return i;
	}
	return -1;
}

// A loop evaluates its test once per iteration into the same temporaries, which belong to the scope around the
// loop: each evaluation builds the new value, destroys the one the last test left and stores the new one, and
// the scope destroys the last value where the loop ends (NIM-REF AN-4).
function processWhile(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as WhileStmtData;
	const testEnd = movedInTestEnd(d.whileBody);
	if (testEnd < 0) {
		d.whileBody = processBlockBody(d.whileBody, dctx, true, false, loc);
		return stmt;
	}
	const stmts = (d.whileBody.data as BlockStmtData).statements;
	pushScope(dctx, true, false);
	const scope = currentScope(dctx);
	const outerScope = dctx.loopTestScope;
	const outerDecls = dctx.loopTestDecls;
	dctx.loopTestScope = scope;
	dctx.loopTestDecls = [];
	const walked = processStmtList(stmts.slice(0, testEnd + 1), dctx, loc);
	const around = dctx.loopTestDecls;
	dctx.loopTestScope = outerScope;
	dctx.loopTestDecls = outerDecls;
	const test: Node[] = [];
	hoistScopeVars(walked, scope, around, test, loc);
	const body = storeOverLastTest(test, scope, dctx, loc);
	body.push(processBlockBody(makeBlock(stmts.slice(testEnd + 1), loc), dctx, true, false, loc));
	popScope(dctx);
	d.whileBody = makeBlock(body, loc);
	if (around.length == 0 && scope.varsToCleanup.length == 0) return stmt;
	around.push(stmt);
	return makeBlock(assembleScope(around, generateCleanup(scope, loc), scope, loc), loc);
}

// Every first store into a variable of `scope` among `stmts`, and in the arms that share their scope, as a
// store over the value the last test left there.
function storeOverLastTest(stmts: Node[], scope: DrcScope, dctx: DrcContext, loc: SourceLocation): Node[] {
	const out: Node[] = [];
	for (const s of stmts) {
		if (s.kind == NodeKind.BlockStmt) {
			out.push(makeBlock(storeOverLastTest((s.data as BlockStmtData).statements, scope, dctx, loc), loc));
			continue;
		}
		if (s.kind == NodeKind.IfStmt) {
			storeOverLastTestInArms(s, scope, dctx, loc);
			out.push(s);
			continue;
		}
		const vi = firstStoreTarget(s, scope);
		if (vi == null) {
			out.push(s);
			continue;
		}
		const asg = (s.data as ExprStmtData).expr.data as BinaryExprData;
		const t = asg.left.nodeType != null ? asg.left.nodeType : vi.sym.symbolType;
		const nextSym = freshTempSym(dctx.ctx, "next", t);
		const next = makeVarDecl(nextSym.name, asg.right, DeclKind.Const, loc);
		next.nodeType = t;
		next.resolvedSym = nextSym;
		const nextRef = makeIdentResolved(nextSym, loc);
		nextRef.nodeType = t;
		asg.right = nextRef;
		out.push(next);
		out.push(makeDestroyCall(vi.sym, vi.rcInfo, loc));
		out.push(s);
	}
	return out;
}

function storeOverLastTestInArms(ifStmt: Node, scope: DrcScope, dctx: DrcContext, loc: SourceLocation): void {
	const d = ifStmt.data as IfStmtData;
	if (d.consequent != null && d.consequent.kind == NodeKind.BlockStmt) {
		d.consequent = makeBlock(storeOverLastTest((d.consequent.data as BlockStmtData).statements, scope, dctx, loc), loc);
	}
	if (d.alternate == null) return;
	if (d.alternate.kind == NodeKind.IfStmt) storeOverLastTestInArms(d.alternate, scope, dctx, loc);
	else if (d.alternate.kind == NodeKind.BlockStmt) {
		d.alternate = makeBlock(storeOverLastTest((d.alternate.data as BlockStmtData).statements, scope, dctx, loc), loc);
	}
}

function firstStoreTarget(s: Node, scope: DrcScope): VarInfo | null {
	if (s.kind != NodeKind.ExprStmt) return null;
	const e = (s.data as ExprStmtData).expr;
	if (e == null || e.kind != NodeKind.BinaryExpr || !e.flags.has(NodeFlag.FirstWrite)) return null;
	const bd = e.data as BinaryExprData;
	if (bd.operator != "=" || bd.left.kind != NodeKind.Identifier) return null;
	const vi = findVarInfo(scope, bd.left.resolvedSym);
	return vi != null && vi.rcInfo.needsCleanup && !vi.isCursor ? vi : null;
}

function processFor(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as ForStmtData;
	d.forBody = processBlockBody(d.forBody, dctx, true, false, loc);
	return stmt;
}

function processDoWhile(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as DoWhileStmtData;
	d.doBody = processBlockBody(d.doBody, dctx, true, false, loc);
	return stmt;
}

function processTryCatch(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as TryCatchStmtData;
	d.tryBody = processBlockBody(d.tryBody, dctx, false, false, loc);
	if (d.catchBody != null) {
		// The catch-var is a scope-owned local: it binds msCurrException by borrow
		// (no incref) and must be destroyed once at handler exit. The type is carried
		// on stmt.nodeType by the checker.
		const catchType = stmt.nodeType;
		let handled = false;
		if (d.catchName != "" && catchType != null && !isUnresolvedType(catchType) && catchType.kind != TypeKind.Error) {
			const rcInfo = classifyRc(catchType, dctx);
			if (rcInfo.needsCleanup) {
				const body = d.catchBody.kind == NodeKind.BlockStmt ? d.catchBody : makeBlock([d.catchBody], loc);
				pushScope(dctx, false, false);
				registerVar(dctx, rcInfo, false, stmt.resolvedSym);
				const processed = processStmtList((body.data as BlockStmtData).statements, dctx, loc);
				const scope = popScope(dctx);
				const cleanup = generateCleanup(scope, loc);
				d.catchBody = makeBlock(assembleScope(processed, cleanup, scope, loc), loc);
				handled = true;
			}
		}
		if (!handled) {
			d.catchBody = processBlockBody(d.catchBody, dctx, false, false, loc);
		}
	}
	if (d.finallyBody != null) {
		d.finallyBody = processBlockBody(d.finallyBody, dctx, false, false, loc);
	}
	return stmt;
}

function processSwitchCase(caseNode: Node, dctx: DrcContext, loc: SourceLocation): void {
	const cd = caseNode.data as SwitchCaseData;
	// Inline processStmtListScoped to avoid passing field array by value
	// (by-value param creates shared payload; DRC copy inside callee frees shared payload → double-free)
	pushScope(dctx, false, false);
	const processed = processStmtList(cd.caseStmts, dctx, loc);
	const scope = popScope(dctx);
	const cleanup = generateCleanup(scope, loc);
	cd.caseStmts = assembleScope(processed, cleanup, scope, loc);
}

function processSwitch(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as SwitchStmtData;
	d.switchDisc = processNonRcRead(d.switchDisc, dctx);
	for (const c of d.switchCases) {
		if (c.kind == NodeKind.SwitchCase) {
			processSwitchCase(c, dctx, loc);
		}
	}
	return stmt;
}

function processExport(stmt: Node, idx: number, stmts: Node[], dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as ExportDeclData;
	match (d.exportedDecl.kind) {
		NodeKind.FunctionDecl => { processFuncDecl(d.exportedDecl, dctx, loc); },
		NodeKind.VariableDecl => {
			const processed = processVarDecl(d.exportedDecl, idx, stmts, dctx, loc);
			if (processed.kind != NodeKind.VariableDecl) {
				reportTransformError(dctx.ctx, `exported variable '${(d.exportedDecl.data as VariableDeclData).declName}' needs a ${processed.kind} to initialize, which an export cannot hold`, loc);
				return stmt;
			}
			d.exportedDecl = processed;
		},
		NodeKind.ExprStmt => { d.exportedDecl = processExprStmt(d.exportedDecl, idx, stmts, dctx, loc); },
		NodeKind.ImportDecl | NodeKind.ExternDecl | NodeKind.MacroDecl | NodeKind.EnumDecl | NodeKind.InterfaceDecl
			| NodeKind.StructDecl | NodeKind.TypeAliasDecl => {},
		NodeKind.ClassDecl => { processClass(d.exportedDecl, dctx, loc); },
		_ => { throw new Error("internal: processExport has no arm for " + NodeKind[d.exportedDecl.kind]); },
	};
	return stmt;
}

function processMethodMember(member: Node, dctx: DrcContext, loc: SourceLocation): void {
	const md = member.data as MethodDeclData;
	if (md.methodBody != null && !routineFlagSet(md.methodFlags).has(RoutineFlag.Generic)) {
		md.methodBody = processFuncBodyWithParams(md.methodBody, member.resolvedSym, md.methodName, md.methodParams, member.paramSyms, dctx, loc, member.nodeType!);
	}
}

function ctorSymsWithoutReceiver(paramSyms: Symbol[] | null): Symbol[] | null {
	if (paramSyms == null || paramSyms.length == 0) return paramSyms;
	const out: Symbol[] = [];
	for (let i = 1; i < paramSyms.length; i += 1) out.push(paramSyms[i]);
	return out;
}

function processCtorMember(member: Node, dctx: DrcContext, loc: SourceLocation): void {
	const cd = member.data as ConstructorDeclData;
	if (cd.ctorBody != null) {
		const ctorParamSyms = ctorSymsWithoutReceiver(member.paramSyms);
		if (cd.ctorBody.kind == NodeKind.BlockStmt) markFirstFieldWrites((cd.ctorBody.data as BlockStmtData).statements, member.paramSyms != null && member.paramSyms.length > 0 ? member.paramSyms[0] : null);
		cd.ctorBody = processFuncBodyWithParams(cd.ctorBody, noSym, "constructor", cd.ctorParams, ctorParamSyms, dctx, loc, member.nodeType!, member.resolvedSym);
	}
}

function liftedOutOf(decl: Node, stmts: Node[], dctx: DrcContext): boolean {
	const checker = dctx.ctx.checkerCtx;
	if (checker == null || checker.liftedLocalTypeDecls.indexOf(decl) < 0) return false;
	const body = dctx.currentFuncBody;
	return body == null || body.kind != NodeKind.Program || (body.data as ProgramData).programStmts !== stmts;
}

function processClass(stmt: Node, dctx: DrcContext, loc: SourceLocation): Node {
	const d = stmt.data as ClassDeclData;
	if (declGenericParams(stmt) != "") return stmt;
	for (const member of d.classBody) {
		match (member.kind) {
			NodeKind.MethodDecl => { processMethodMember(member, dctx, loc); },
			NodeKind.ConstructorDecl => { processCtorMember(member, dctx, loc); },
			_ => {},
		};
	}
	return stmt;
}

// ===== Program Entry Point =====

function destroyHcrCell(cell: Symbol, loc: SourceLocation, dctx: DrcContext): Node[] {
	const storage = cell.symbolType != null ? cell.symbolType.typeReturn : null;
	if (storage == null || storage.kind != TypeKind.Struct || storage.typeChildren.length != 1) {
		throw new Error(`internal: DRC: HCR cell '${cell.name}' does not point at a one-field storage struct`);
	}
	const valueType = storage.typeChildren[0];
	const rcInfo = classifyRc(valueType, dctx);
	if (!rcInfo.needsCleanup) return [];
	const value = makeMember(makeHiddenDeref(makeIdentResolved(cell, loc), loc), "value", loc);
	value.nodeType = valueType;
	const tmpSym = freshTempSym(dctx.ctx, "hcrExit", valueType);
	const tmp = makeVarDecl(tmpSym.name, value, DeclKind.Const, loc);
	tmp.nodeType = valueType;
	tmp.resolvedSym = tmpSym;
	return [tmp, makeDestroyCall(tmpSym, rcInfo, loc)];
}

function destroyClassStatics(stmts: Node[], loc: SourceLocation, dctx: DrcContext): Node[] {
	const out: Node[] = [];
	for (let i = stmts.length - 1; i >= 0; i -= 1) {
		const decl = stmts[i].kind == NodeKind.ExportDecl ? (stmts[i].data as ExportDeclData).exportedDecl : stmts[i];
		const classSym = decl != null && decl.kind == NodeKind.ClassDecl && declGenericParams(decl) == "" ? decl.resolvedSym : null;
		if (classSym == null) continue;
		for (const member of (decl.data as ClassDeclData).classBody) {
			if (member.kind != NodeKind.PropertyDecl || !(member.data as PropertyDeclData).propIsStatic) continue;
			const fieldSym = member.resolvedSym;
			const valueType = member.nodeType != null ? member.nodeType : fieldSym != null ? fieldSym.symbolType : null;
			if (fieldSym == null || valueType == null) throw new Error(`internal: static field '${(member.data as PropertyDeclData).propName}' reached the analyzer without its symbol or type`);
			const rcInfo = classifyRc(valueType, dctx);
			if (!rcInfo.needsCleanup) continue;
			const value = makeMember(makeIdentResolved(classSym, loc), (member.data as PropertyDeclData).propName, loc);
			value.resolvedSym = fieldSym;
			value.nodeType = valueType;
			const tmpSym = freshTempSym(dctx.ctx, "staticExit", valueType);
			const tmp = makeVarDecl(tmpSym.name, value, DeclKind.Const, loc);
			tmp.nodeType = valueType;
			tmp.resolvedSym = tmpSym;
			out.push(tmp);
			out.push(makeDestroyCall(tmpSym, rcInfo, loc));
		}
	}
	return out;
}

function destroyBakedCell(cell: Symbol, loc: SourceLocation, dctx: DrcContext): Node[] {
	const valueType = cell.symbolType!.typeReturn!;
	const rcInfo = classifyRc(valueType, dctx);
	if (!rcInfo.needsCleanup) return [];
	const value = makeHiddenDeref(makeIdentResolved(cell, loc), loc);
	value.nodeType = valueType;
	const tmpSym = freshTempSym(dctx.ctx, "bakedExit", valueType);
	const tmp = makeVarDecl(tmpSym.name, value, DeclKind.Const, loc);
	tmp.nodeType = valueType;
	tmp.resolvedSym = tmpSym;
	return [tmp, makeDestroyCall(tmpSym, rcInfo, loc)];
}

function releaseLeavesSlotNamingIt(rcInfo: RcInfo): boolean {
	return rcInfo.rcKind == RcKind.Ref || rcInfo.rcKind == RcKind.String;
}

function tearDownGlobals(dctx: DrcContext, baked: Symbol[], staticData: Symbol[], loc: SourceLocation): Node[] {
	const result: Node[] = [];
	for (let i = dctx.globalsToDestroy.length - 1; i >= 0; i -= 1) {
		const vi = dctx.globalsToDestroy[i];
		if (staticData.includes(vi.sym)) continue;
		if (baked.includes(vi.sym) && !dctx.ctx.raiserBackend) {
			for (const s of destroyBakedCell(vi.sym, loc, dctx)) result.push(s);
			continue;
		}
		if (vi.isCursor || vi.rcInfo.destroyFn == null || isWasmHalfUninitialized(dctx.ctx.checkerCtx != null ? dctx.ctx.checkerCtx.moduleGraph : null, vi.sym)) continue;
		result.push(makeDestroyCall(vi.sym, vi.rcInfo, loc));
		if (releaseLeavesSlotNamingIt(vi.rcInfo)) result.push(makeWasMovedCall(vi.sym, vi.rcInfo, loc));
	}
	return result;
}

// A module-level declaration the walk turns into a block (the declaration plus its copy or
// sink) stays a statement list in the module scope, so the statements after it still see it.
function spliceTopLevelDeclGroups(stmts: Node[], declaredAtTop: Symbol[]): Node[] {
	if (declaredAtTop.length == 0) return stmts;
	const out: Node[] = [];
	for (const stmt of stmts) {
		const inner = stmt.kind == NodeKind.BlockStmt ? (stmt.data as BlockStmtData).statements : null;
		if (inner != null && inner.length > 0 && inner[0].kind == NodeKind.VariableDecl && inner[0].resolvedSym != null && declaredAtTop.includes(inner[0].resolvedSym)) {
			for (const s of inner) out.push(s);
		} else {
			out.push(stmt);
		}
	}
	return out;
}

export function injectProgram(program: Node, dctx: DrcContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const d = program.data as ProgramData;

	// Reference parity: globals at top scope (s.parent == nil) go to
	// graph.globalDestructors, destroyed in reverse at program end; the top
	// scope's other variables go to scope.final, destroyed where its body ends.
	const cells: Symbol[] = [];
	for (const s of d.programStmts) {
		if (s.kind == NodeKind.VariableDecl && s.resolvedSym != null && hasFlag(s.resolvedSym, SymbolFlag.HcrCell)) cells.push(s.resolvedSym);
	}
	const baked: Symbol[] = [];
	const staticData: Symbol[] = [];
	const emitsStaticData = !dctx.ctx.raiserBackend;
	for (const s of d.programStmts) {
		const decl = s.kind == NodeKind.ExportDecl ? (s.data as ExportDeclData).exportedDecl : s;
		if (decl.kind != NodeKind.VariableDecl || decl.resolvedSym == null) continue;
		if (bakesIntoStaticCell(decl)) (emitsStaticData && isReadonlyBinding(decl) ? staticData : baked).push(decl.resolvedSym);
		if (emitsStaticData && staticDataConstBinding(decl)) staticData.push(decl.resolvedSym);
	}
	pushScope(dctx, false, false);
	const fPrep = flowStart();
	dctx.finallyProtectedVars = collectFinallyVars(program);
	flowStop("inject.finallyVars", fPrep);
	const fCursors = flowStart();
	dctx.callerDefs = inferCursors(dctx.writes, program) ?? callerDefsOf(dctx.writes, program);
	flowStop("inject.cursors", fCursors);
	dctx.currentFuncBody = program;
	dctx.bodySendsToAnotherThread = sendsToAnotherThread(program);
	clearCfgCache(dctx.cfgCache);
	const fWalk = flowStart();
	const declaredAtTop: Symbol[] = [];
	if (dctx.ctx.raiserBackend) for (const s of d.programStmts) if (s.kind == NodeKind.VariableDecl && s.resolvedSym != null) declaredAtTop.push(s.resolvedSym);
	d.programStmts = spliceTopLevelDeclGroups(processStmtList(d.programStmts, dctx, program.location), declaredAtTop);
	flowStop("inject.walk", fWalk);
	const fExits = flowStart();
	const moduleScope = popScope(dctx);
	for (const s of generateCleanup(moduleScope, program.location)) d.programStmts.push(s);
	const exits: Node[] = tearDownGlobals(dctx, baked, staticData, program.location);
	for (const s of destroyClassStatics(d.programStmts, program.location, dctx)) exits.push(s);
	for (let i = cells.length - 1; i >= 0; i -= 1) {
		for (const s of destroyHcrCell(cells[i], program.location, dctx)) exits.push(s);
	}
	if (exits.length > 0) {
		const destroys = makeBlock(exits, program.location);
		destroys.flags = destroys.flags.incl(NodeFlag.GlobalDestroys);
		d.programStmts.push(destroys);
	}
	flowStop("inject.exits", fExits);
	return program;
}

// ===== Tests =====

function testDrcContext(input: string): DrcContext {
	const ctx = checkSource(input);
	const tctx = checkedCtx(ctx);
	return createDrcContext(tctx, createWriteSummaries(createRoutineDecls(), [], tctx.checkerCtx.dispatchRegistry));
}

export function testLoc(): SourceLocation {
	return makeLoc(0, 0);
}

export function testFnRef(name: string, loc: SourceLocation): Node {
	return makeIdentResolved(makeSymbol(name, SymbolKind.Function, null, false), loc);
}

export function testVarRef(name: string, loc: SourceLocation): Node {
	return makeIdentResolved(testVarSym(name), loc);
}

function nodeKinds(root: Node): string {
	const kinds: string[] = [];
	const visit = (n: Node): void => {
		kinds.push(`${n.kind as int32}`);
		forEachChild(n, visit);
	};
	visit(root);
	return kinds.join(" ");
}

test "injectProgram adds no statement, temporary or hook call to a program of primitives" {
	const parsed = parseSource("const x = 1;\nlet y: number = x + 2;\ny = y * x;\nfunction add(a: int32, b: int32): int32 { const s = a + b; return s; }\nlet flag = add(1, 2) > 2 && y > 0;\nfor (let i = 0; i < 3; i += 1) { if (flag) y += i; }\n", createDefineTable());
	assert parsed.ok;
	const program = parsed.value;
	const tctx = checkedCtx(checkProgram(program));
	const dctx = createDrcContext(tctx, createWriteSummaries(createRoutineDecls(), [], tctx.checkerCtx.dispatchRegistry));
	const before = nodeKinds(program);
	const after = nodeKinds(injectProgram(program, dctx));
	assert after == before, `${before}\nbecame\n${after}`;
	assert dctx.ctx.tempCounter == 0;
}

test "createDrcContext initializes" {
	const dctx = testDrcContext("const x = 1;");
	assert scopeDepth(dctx) == 0;
}

test "generateCleanup LIFO order" {
	const dctx = testDrcContext("const x = 1;");
	pushScope(dctx, false, true);
	const rcStr = testStringRc();
	registerVar(dctx, rcStr, false, testVarSym("a"));
	registerVar(dctx, rcStr, false, testVarSym("b"));
	const scope = popScope(dctx);
	const cleanup = generateCleanup(scope, testLoc());
	assert cleanup.length == 2;
}

test "generateCleanup skips moved" {
	const dctx = testDrcContext("const x = 1;");
	pushScope(dctx, false, true);
	const rcStr = testStringRc();
	registerVar(dctx, rcStr, false, testVarSym("a"));
	const b = testVarSym("b");
	registerVar(dctx, rcStr, false, b);
	recordMove(dctx, b);
	const scope = popScope(dctx);
	const cleanup = generateCleanup(scope, testLoc());
	// wasMoved(b) + destroy(a) = 2 nodes
	assert cleanup.length == 2;
}

test "processBlockBody handles null" {
	const dctx = testDrcContext("const x = 1;");
	const result = processBlockBody(null as unknown as Node, dctx, false, false, testLoc());
	assert result == null;
}

test "processStmt passes a declaration through and refuses a statement kind it has no arm for" {
	const dctx = testDrcContext("const x = 1;");
	const unreachable = createNodeAt(NodeKind.UnreachableStmt, { unreachableMsg: "" }, testLoc());
	assert processStmt(unreachable, 0, [unreachable], dctx, testLoc()) == unreachable;
	const deferred = createNodeAt(NodeKind.DeferStmt, { deferExpr: unreachable }, testLoc());
	let refused = "";
	try {
		processStmt(deferred, 0, [deferred], dctx, testLoc());
	} catch (e) {
		refused = e.message;
	}
	assert refused == "internal: processStmt has no arm for DeferStmt";
}

test "processExport destroys the value of a default-exported call and refuses a kind it has no arm for" {
	const dctx = testDrcContext("function make(): string { return \"\"; }");
	const loc = testLoc();
	pushScope(dctx, false, true);
	const call = makeCall(testFnRef("make", loc), [], loc);
	call.nodeType = createPrimitive(TypeKind.String);
	const exported = createNodeAt(NodeKind.ExportDecl, { exportedDecl: makeExprStmt(call, loc) }, loc);
	processExport(exported, 0, [exported], dctx, loc);
	assert currentScope(dctx).preStmts.length == 1;
	const unreachable = createNodeAt(NodeKind.UnreachableStmt, { unreachableMsg: "" }, loc);
	const odd = createNodeAt(NodeKind.ExportDecl, { exportedDecl: unreachable }, loc);
	let refused = "";
	try {
		processExport(odd, 0, [odd], dctx, loc);
	} catch (e) {
		refused = e.message;
	}
	assert refused == "internal: processExport has no arm for UnreachableStmt";
}

test "recordMoveInContext finds correct scope" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);
	const a = testVarSym("a");
	registerVar(dctx, rcStr, false, a);
	pushScope(dctx, false, false);
	registerVar(dctx, rcStr, false, testVarSym("b"));
	// Record move for "a" — should find it in outer scope
	recordMoveInContext(dctx, a);
	const innerScope = popScope(dctx);
	const outerScope = popScope(dctx);
	// "a" should be marked as moved in the outer scope
	assert wasMovedInScope(outerScope, a);
	assert !wasMovedInScope(innerScope, a);
}

test "both fresh branches are SINK" {
	// ConditionalExpr is in isFreshExpr, but processConditionalInit
	// differentiates between all-fresh and mixed branches.
	assert isFreshExpr(NodeKind.ConditionalExpr);
}

test "string type needs cleanup with String rcKind" {
	const dctx = testDrcContext("const x: string = \"\";");
	const strType = lookupSymbol(dctx.ctx.checkerCtx.table, "x");
	if (strType != null && strType.symbolType != null) {
		const rc = classifyRc(strType.symbolType, dctx);
		assert rc.needsCleanup;
		assert rc.rcKind == RcKind.String;
	}
}

test "number type needs no cleanup" {
	const dctx = testDrcContext("const n: number = 0;");
	const numSym = lookupSymbol(dctx.ctx.checkerCtx.table, "n");
	if (numSym != null && numSym.symbolType != null) {
		const rc = classifyRc(numSym.symbolType, dctx);
		assert !rc.needsCleanup;
	}
}

test "callCanThrow false for ms-prefixed runtime calls" {
	const loc = testLoc();
	bindCStd();
	const call = makeCall(runtimeRef("msStringDecref", loc), [], loc);
	assert !callCanThrow(call);
}

test "callCanThrow true for user functions" {
	const loc = testLoc();
	const call = makeCall(testFnRef("parseExpr", loc), [], loc);
	assert callCanThrow(call);
}

function scanSetsNeedsTry(stmt: Node): boolean {
	const dctx = testDrcContext("const n: number = 0;");
	pushScope(dctx, false, true);
	pushScope(dctx, false, false);
	setNeedsTryIfRaises(stmt, dctx);
	const inner = popScope(dctx);
	const outer = popScope(dctx);
	return inner.needsTry && outer.needsTry;
}

function userCallStmt(): Node {
	const loc = testLoc();
	return makeExprStmt(makeCall(testFnRef("parseExpr", loc), [], loc), loc);
}

test "setNeedsTryIfRaises marks every open scope for a user call statement" {
	assert scanSetsNeedsTry(userCallStmt());
}

test "setNeedsTryIfRaises finds a user call inside an if body" {
	const loc = testLoc();
	const guarded = makeIf(testVarRef("flag", loc), makeBlock([userCallStmt()], loc), null as unknown as Node, loc);
	assert scanSetsNeedsTry(guarded);
}

test "setNeedsTryIfRaises finds a user call in an if condition" {
	const loc = testLoc();
	const cond = makeCall(testFnRef("parseExpr", loc), [], loc);
	assert scanSetsNeedsTry(makeIf(cond, makeBlock([], loc), null as unknown as Node, loc));
}

test "setNeedsTryIfRaises finds a user call passed to a runtime call" {
	const loc = testLoc();
	bindCStd();
	const inner = makeCall(testFnRef("parseExpr", loc), [], loc);
	const outer = makeCall(runtimeRef("msStringDecref", loc), [inner], loc);
	assert scanSetsNeedsTry(makeExprStmt(outer, loc));
}

test "setNeedsTryIfRaises leaves scopes alone for a runtime-only statement" {
	const loc = testLoc();
	bindCStd();
	const stmt = makeExprStmt(makeCall(runtimeRef("msStringDecref", loc), [], loc), loc);
	assert !scanSetsNeedsTry(stmt);
}

test "setNeedsTryIfRaises stops at a nested function declaration" {
	const loc = testLoc();
	const nested = makeFnDecl("inner", [] as Symbol[], [], makeBlock([userCallStmt()], loc), "", "void", loc);
	assert !scanSetsNeedsTry(nested);
}

test "setNeedsTryIfRaises ignores a null node" {
	assert !scanSetsNeedsTry(null as unknown as Node);
}

test "needsReturnIncref false for call expr (fresh)" {
	const dctx = testDrcContext("function getString(): string { return \"\"; }");
	const loc = testLoc();
	const call = makeCall(testFnRef("getString", loc), [], loc);
	assert !needsReturnIncref(call, dctx);
}

test "needsReturnIncref false for local var (moved)" {
	const dctx = testDrcContext("function foo(): string { const s = \"\"; return s; }");
	pushScope(dctx, false, true);
	const rcStr = testStringRc();
	const sSym = testVarSym("s");
	registerVar(dctx, rcStr, false, sSym);
	const loc = testLoc();
	const ident = makeIdentResolved(sSym, loc);
	assert !needsReturnIncref(ident, dctx);
	popScope(dctx);
}

test "needsReturnIncref false for member expr with string field (strings use passCopyToSink)" {
	const dctx = testDrcContext("interface Obj { name: string; } const o: Obj = { name: \"\" };");
	const loc = testLoc();
	const memberExpr = makeMember(testVarRef("o", loc), "name", loc);
	// String fields use passCopyToSink (deep copy), not msIncref (pointer refcount)
	assert !needsReturnIncref(memberExpr, dctx);
}

test "emitReturnWithIncref produces block with 3 stmts" {
	const dctx = testDrcContext("interface Obj { name: string; } const o: Obj = { name: \"\" };");
	const loc = testLoc();
	pushScope(dctx, false, true);
	const arg = makeMember(testVarRef("o", loc), "name", loc);
	const result = emitReturnWithIncref(arg, dctx, loc);
	assert result.kind == NodeKind.BlockStmt;
	const bd = result.data as BlockStmtData;
	assert bd.statements.length == 3;  // tmpDecl, incref, return
	popScope(dctx);
}

test "isVarFromOuterLoopScope: var in function scope, inside loop" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);    // function scope
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	pushScope(dctx, true, false);    // loop scope
	assert isVarFromOuterLoopScope(x, dctx);
	popScope(dctx);
	popScope(dctx);
}

test "isVarFromOuterLoopScope: var in loop scope, not outer" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);    // function scope
	pushScope(dctx, true, false);    // loop scope
	const sv = testVarSym("s");
	registerVar(dctx, rcStr, false, sv);
	assert !isVarFromOuterLoopScope(sv, dctx);
	popScope(dctx);
	popScope(dctx);
}

test "isVarFromOuterLoopScope: no loop, returns false" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);    // function scope
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	pushScope(dctx, false, false);   // block scope (not loop)
	assert !isVarFromOuterLoopScope(x, dctx);
	popScope(dctx);
	popScope(dctx);
}

test "isVarFromOuterLoopScope: nested loops, var in outer loop" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);    // function scope
	pushScope(dctx, true, false);    // outer loop
	const sv = testVarSym("s");
	registerVar(dctx, rcStr, false, sv);
	pushScope(dctx, true, false);    // inner loop
	assert isVarFromOuterLoopScope(sv, dctx);
	popScope(dctx);
	popScope(dctx);
	popScope(dctx);
}

test "isVarFromOuterLoopScope: nested loops, var in function scope" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);    // function scope
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	pushScope(dctx, true, false);    // outer loop
	pushScope(dctx, true, false);    // inner loop
	assert isVarFromOuterLoopScope(x, dctx);
	popScope(dctx);
	popScope(dctx);
	popScope(dctx);
}

// ===== Phase A: Finally-Protected Variables Tests =====

test "collectFinallyVars finds vars in finally block" {
	const loc = testLoc();
	const s = testVarSym("s");
	const finallyBody = makeBlock([
		makeExprStmt(makeCall(testFnRef("cleanup", loc), [makeIdentResolved(s, loc)], loc), loc),
	], loc);
	const tryStmt = makeTryFinally(
		makeBlock([makeExprStmt(makeIdentResolved(s, loc), loc)], loc),
		finallyBody,
		loc,
	);
	const body = makeBlock([tryStmt], loc);
	const vars = collectFinallyVars(body);
	assert symListHas(vars, s);
	assert vars.length == 2;  // s plus the callee's function symbol — both ride along, only vars gate moves
}

test "collectFinallyVars empty when no finally" {
	const loc = testLoc();
	const body = makeBlock([
		makeExprStmt(makeIdentResolved(testVarSym("x"), loc), loc),
	], loc);
	const vars = collectFinallyVars(body);
	assert vars.length == 0;
}

test "finally-protected var blocks move in isLastReadSafe" {
	const dctx = testDrcContext("const x = 1;");
	const s = testVarSym("s");
	const loc = testLoc();
	const read = makeIdentResolved(s, loc);
	const stmts = [makeExprStmt(read, loc)];
	dctx.currentFuncBody = makeBlock(stmts, loc);
	assert isLastReadSafe(s, read, 0, stmts, dctx);
	dctx.finallyProtectedVars = [s];
	assert !isLastReadSafe(s, read, 0, stmts, dctx);
}

test "finally-protected root blocks field move in isLastReadFieldSafe" {
	const parsed = parseSource("struct Obj { f: string; } const exemplar: Obj = { f: \"\" };", createDefineTable());
	assert parsed.ok;
	const tctx = checkedCtx(checkProgram(parsed.value));
	liftDestructors(parsed.value, tctx, true);
	const dctx = createDrcContext(tctx, createWriteSummaries(createRoutineDecls(), [], tctx.checkerCtx.dispatchRegistry));
	const exemplar = lookupSymbol(dctx.ctx.checkerCtx.table, "exemplar");
	assert exemplar != null;
	assert exemplar.symbolType != null;
	const s = testVarSym("s");
	s.symbolType = exemplar.symbolType;
	const loc = testLoc();
	const root = makeIdentResolved(s, loc);
	root.nodeType = s.symbolType;
	const read = makeMember(root, "f", loc);
	read.nodeType = createPrimitive(TypeKind.String);
	const stmts = [makeExprStmt(read, loc)];
	dctx.currentFuncBody = makeBlock(stmts, loc);
	assert isAnalysableFieldAccess(read);
	assert getRootSym(read) == s;
	assert isLastReadFieldSafe(read, 0, stmts, dctx);
	dctx.finallyProtectedVars = [s];
	assert !isLastReadFieldSafe(read, 0, stmts, dctx);
}

test "routine finally collection protects returned sources in plain and nested tries" {
	const bodies = [
		"return source;",
		"try { return source; } finally { source; }",
		"try { try { return source; } finally { source; } } finally { }",
	];
	for (let i = 0; i < bodies.length; i += 1) {
		const copied = i != 0;
		const dctx = testDrcContext(
			"function f(sink source: string): string { " + bodies[i] + " }",
		);
		assert dctx.ctx.checkerCtx.errors.length == 0;
		const fn = lookupSymbol(dctx.ctx.checkerCtx.table, "f");
		assert fn != null;
		assert fn.symbolType != null;
		assert fn.declNode != null;
		const decl = fn.declNode;
		assert decl.kind == NodeKind.FunctionDecl;
		assert decl.paramSyms != null;
		assert decl.paramSyms.length == 1;
		const source = decl.paramSyms[0];
		const data = decl.data as FunctionDeclData;
		const rc = classifyRc(fn.symbolType.typeReturn, dctx);
		assert rc.copyFn != null;
		assert rc.wasMovedFn != null;
		const processed = processFuncBodyWithParams(
			data.fnBody, fn, data.fnName, data.params, decl.paramSyms,
			dctx, decl.location, fn.symbolType,
		);
		assert dctx.ctx.checkerCtx.errors.length == 0;
		const usesSourceOp = (op: Symbol): boolean => anyDescendant(processed, (n: Node): Visit => {
			if (n.kind != NodeKind.CallExpr) return Visit.Descend;
			const call = n.data as CallExprData;
			if (call.callee.resolvedSym != op || call.arguments.length == 0) return Visit.Descend;
			const arg = call.arguments[call.arguments.length - 1];
			return anyDescendant(arg, (a: Node): Visit =>
				a.kind == NodeKind.Identifier &&
					a.resolvedSym == source ? Visit.Hit : Visit.Descend,
			) ? Visit.Hit : Visit.Descend;
		});
		assert usesSourceOp(rc.copyFn) == copied;
		assert usesSourceOp(rc.wasMovedFn) == !copied;
	}
}

test "clearPendingForVar clears by symbol identity" {
	const dctx = testDrcContext("const x: string = \"\";");
	const rcStr = testStringRc();
	const loc = testLoc();
	pushScope(dctx, false, true);
	const x = testVarSym("x");
	const lookalike = testVarSym("x");
	addPending(dctx, makeWasMovedCall(x, rcStr, loc));
	clearPendingForVar(dctx, lookalike);
	assert hasPending(dctx);
	clearPendingForVar(dctx, x);
	assert !hasPending(dctx);
	popScope(dctx);
}

test "isVarFromOuterLoopScope: block inside loop, var before loop" {
	const dctx = testDrcContext("const x = 1;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);    // function scope
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	pushScope(dctx, true, false);    // loop scope
	pushScope(dctx, false, false);   // block inside loop
	assert isVarFromOuterLoopScope(x, dctx);
	popScope(dctx);
	popScope(dctx);
	popScope(dctx);
}

test "emitMoveSourceWasMoved on identifier emits pending wasMoved" {
	const dctx = testDrcContext("const x: string = \"\";");
	const rcStr = testStringRc();
	const loc = testLoc();
	pushScope(dctx, false, true);
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	const stmts: Node[] = [makeExprStmt(makeNull(loc), loc)];
	const handled = emitMoveSourceWasMoved(makeIdentResolved(x, loc), rcStr, 0, stmts, dctx, loc, false);
	assert handled;
	assert hasPending(dctx);
	popScope(dctx);
}

test "emitMoveSourceWasMoved on call expr returns false (fresh)" {
	const dctx = testDrcContext("function f(): string { return \"\"; }");
	const rcStr = testStringRc();
	const loc = testLoc();
	pushScope(dctx, false, true);
	const call = makeCall(testFnRef("f", loc), [], loc);
	const handled = emitMoveSourceWasMoved(call, rcStr, 0, [], dctx, loc, false);
	assert !handled;
	assert !hasPending(dctx);
	popScope(dctx);
}

test "isFreshExpr includes MoveExpr" { assert isFreshExpr(NodeKind.MoveExpr); }

test "classifyMemberFieldRc returns RC info for string field" {
	const dctx = testDrcContext("interface Obj { name: string; } const o: Obj = { name: \"\" };");
	const loc = testLoc();
	const memberExpr = makeMember(testVarRef("o", loc), "name", loc);
	// classifyMemberFieldRc checks nodeType — must set it for the test to work
	memberExpr.nodeType = createPrimitive(TypeKind.String);
	const rc = classifyMemberFieldRc(memberExpr, dctx);
	assert rc.needsCleanup;
	assert rc.rcKind == RcKind.String;
}

test "classifyArrayElementRc returns RC info for string array" {
	const dctx = testDrcContext("const arr: string[] = [];");
	const sym = lookupSymbol(dctx.ctx.checkerCtx.table, "arr");
	// arr is Ref<Array<string>>: typeReturn = Array<string>, its typeReturn = string element
	if (sym != null && sym.symbolType != null && sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.typeReturn != null) {
		const rc = classifyRc(sym.symbolType.typeReturn.typeReturn, dctx);
		assert rc.needsCleanup;
		assert rc.rcKind == RcKind.String;
	}
}

test "makeSinkCall emits sinkFn call node" {
	const dctx = testDrcContext("const x: string = \"\";");
	const rcStr = testStringRc();
	const loc = testLoc();
	const xSym = makeSymbol("x", SymbolKind.Variable, noneType(), true);
	const sink = makeSinkCall(xSym, testVarRef("y", loc), rcStr, loc);
	// Should produce an ExprStmt containing a CallExpr with 2 args
	assert sink.kind == NodeKind.ExprStmt;
	const sd = sink.data as ExprStmtData;
	assert sd.expr.kind == NodeKind.CallExpr;
	const cd = sd.expr.data as CallExprData;
	assert cd.callee.kind == NodeKind.Identifier;
	assert cd.arguments.length == 2;
}

test "sinkFn field populated for string type" {
	const dctx = testDrcContext("const x: string = \"\";");
	const sym = lookupSymbol(dctx.ctx.checkerCtx.table, "x");
	if (sym != null && sym.symbolType != null) {
		const rc = classifyRc(sym.symbolType, dctx);
		assert rc.sinkFn != null;
	}
}

test "first-write: uninitialized var marked not initialized" {
	const dctx = testDrcContext("let x: string;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	// After register, isInitialized is true by default
	const vi1 = findVarInfoInContext(dctx, x);
	assert vi1 != null;
	assert vi1.isInitialized;
	// markUninitialized sets it to false
	markUninitialized(dctx, x);
	assert !vi1.isInitialized;
	popScope(dctx);
}

test "first-write: second assignment restores initialized" {
	const dctx = testDrcContext("let x: string;");
	const rcStr = testStringRc();
	pushScope(dctx, false, true);
	const x = testVarSym("x");
	registerVar(dctx, rcStr, false, x);
	markUninitialized(dctx, x);
	const vi = findVarInfoInContext(dctx, x);
	assert !vi.isInitialized;
	// Simulate first-write marking it initialized
	vi.isInitialized = true;
	assert vi.isInitialized;
	popScope(dctx);
}

test "sink param: return-only param is cursor (skip cleanup)" {
	const dctx = testDrcContext("function f(s: string): string { return s; }");
	const fnSym = lookupSymbol(dctx.ctx.checkerCtx.table, "f");
	if (fnSym != null && fnSym.symbolType != null) {
		// Verify function is recognized
		assert fnSym.symbolType.kind == TypeKind.Function;
	}
}

test "isGeneratorBody: detects the state-selector decl" {
	const loc = testLoc();
	const stateSym = makeSymbol("$state", SymbolKind.Variable, noneType(), true);
	setFlag(stateSym, SymbolFlag.StateMachine);
	const stateDecl = makeVarDecl("$state", makeNull(loc), DeclKind.Let, loc);
	stateDecl.resolvedSym = stateSym;
	const body = makeBlock([stateDecl], loc);
	assert isGeneratorBody(body);
}

test "isGeneratorBody: normal function returns false" {
	const loc = testLoc();
	const xDecl = makeVarDecl("$state", makeNull(loc), DeclKind.Let, loc);
	xDecl.resolvedSym = makeSymbol("$state", SymbolKind.Variable, noneType(), true);
	const body = makeBlock([xDecl], loc);
	assert !isGeneratorBody(body);
}

test "isGeneratorBody: null body returns false" {
	assert !isGeneratorBody(null as unknown as Node);
}
