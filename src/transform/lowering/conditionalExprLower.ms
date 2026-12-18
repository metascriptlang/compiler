// Conditional Expression Lowering — no ternary survives to a C `?:`.
//
// A MetaScript `?:` promises conditional evaluation. On C, any raise-checked
// call compiles to statements (trailing `if (msErr) goto`), so an arm holding
// one cannot sit inside a C `?:` — codegen flattens the statement out of the
// `?:` and the untaken arm runs. There is no complete "safe arm" predicate
// (three prior hazard-list patches each missed a shape), so EVERY ternary
// lowers to real branches (matchLower / reference genIf parity):
//
//   const x = t / return t / t;  — direct shapes (no temp for return/stmt)
//   any other statement          — mapChildren + hoistTernaries
//   while (t)                    — while(true){ <hoisted>; if(!c) break; body }
//     (a preceding hoist would evaluate once, not per iteration)
//
// Conditionally-evaluated positions never hoist OUT of their guard: ternary
// arms become assignments inside the generated if-blocks and re-lower there
// via the block re-walk (top-down — arms are NOT descended at hoist time),
// and `&&`/`||` rewrite to guarded statements the same way (no predicate on
// the RHS — a statement-emitting RHS inlined into a C `&&` runs
// unconditionally, corpus 215): LHS is descended, RHS re-lowers inside the
// branch that owns it.
//
//   do { B } while (t)           — B + <hoisted> + if(!c) break, cond=true
//     (per-iteration re-eval like while; a `continue` of B leaves a labelled
//     block around B, so it still reaches the test)
//
// Codegen checks msErr only after a statement, so on C every call that can raise
// nested in a statement's value, target or condition becomes its own statement
// here, in order; the value's top-level call stays (bound too in a return in a try).
//
// Runs AFTER optionalChain/nullishCoalesce (which produce ternaries) and
// lowerOperators (so overloaded struct-returning operators are CallExprs here).

import { Node, NodeKind, DeclKind, TypeKind, AttachedOp, Symbol, FunctionDeclData, BlockStmtData, createNode, SourceLocation, ExprStmtData, ConditionalExprData, VariableDeclData, ReturnStmtData, BinaryExprData, WhileStmtData, DoWhileStmtData, ArrayAccessData, MemberExprData, HiddenDerefData, UpdateExprData, IfStmtData, SwitchStmtData, SpreadExprData, CallExprData, NodeFlag, Type, ArrayLiteralData, ObjectLiteralData, ExportDeclData, MoveExprData, TypeAssertionData, HiddenStdConvData } from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { TransformContext, ConditionalRun, SymSet, freshTempSym, freshOwnedSym, createTransformContextWithChecker, reportTransformError, transformInstantiation } from "../context";
import { forEachChild, anyDescendant, isFuncBoundary, Visit } from "../../ast/visitor";
import { isAssignOp, isLogicalAssignOp } from "../../ast/operators";
import { collectWrites, readsAnyOf } from "../../analyzer/alias";
import { lowerLogicalAssign } from "../coercion/nullishCoalesce";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { setFlag, SymbolFlag } from "../../checker/symbol";
import { callMayRaise, newMayRaise } from "../../checker/raises";
import { DispatchRegistry } from "../../checker/context";
import { expandingInsideTry, mapExprChildren, mapChildren, hasEffect, walkExpandBlocksHooked } from "../walker";
import { makeIf, makeBlock, makeExprStmt, makeVarDecl, makeAssign, makeIdentResolved, makeTypedIdentResolved, makeNull, makeReturn, makeUnary, syntheticToken, makeMember, makeArrayAccess, makeNumber, makeObjectLiteral, makeString, makeCallResolved, declaredCompilerProc, makeBinary, makeHiddenStdConv, makeCall, compilerProcRef, isValueLayoutType, resultPlaceholder, takeOverDecl } from "../util";
import { firstStmtKindAfter, stmtCountAfter, firstExprKindAfter, parseInput, getStmts } from "../testUtil";
import { checkProgram } from "../../checker/checkPass";
import { peelTransparentInstance, PEEL_MAX_DEPTH, isMaybeType, unwrapMaybeType, isBoolType, isNumeric, isIntegerType, int32Type, createPrimitive, isStringLike, isStructType, skipModifier, distinctBody, valueCopyRepr } from "../../checker/types";
import { readonlyDataConstBinding } from "../../checker/constFold";
import { isNilableValueType, typeKey } from "../../codegen/c/types";
import { sameUpToDistinct } from "../../checker/checkExprPass";
import { nodeHasPositionalNew } from "./newExprLower";
import { armReadsItsOwnValue, parkArmSources } from "./armTemps";
import { moveDoWhileTestIntoBody, moveWhileTestIntoBody, wrapElseIfWhen } from "./jumpRetarget";
import { isLowerableSpreadLiteral, beginSpreadLiteral, expandSpreadElement, endSpreadLiteral, accumulatorCall } from "../desugar/arraySpreadLower";
import { userHookOf } from "./destructorLifting";
import { spreadStructOf, expandObjectSpread } from "../desugar/objectSpreadLower";
import { needsIntegerCompoundRewrite, needsIntegerUpdateRewrite, cloneIfPure } from "../coercion/intArithJS";
import { cloneTargetIfPure } from "../place";
import { isImpureArrayOp } from "./bitSetLower";
import { needsUint64CompoundWrap } from "../coercion/bigIntJS";
import { readsBeforeHoist, arrayHandleRead, snapshotsLikeJs, isNeverType, isStorageRead, writtenLocalsOf } from "./operandOrder";
import { readsArraySlot } from "./spanLower";
import { fitJoinedBranch, shortCircuitLeftShare, shortCircuitRightRuns } from "../../checker/fit";
import { truthinessTest } from "../coercion/stringTruthiness";
import { tdzBindingOf, moduleBindingRead } from "./moduleTdz";
import { cstringSource } from "../native/cstringConvLower";
import { calleeFormals } from "./jsVarParamLower";

// ===== Hoist (top-down) =====

// A noreturn arm never yields a value (Nim endsInNoReturn): emit the bare call,
// not an assignment — its result type has no C carrier to assign from.
function branchValueStmt(target: Node, branch: Node, loc: SourceLocation): Node {
	if (branch.nodeType != null && branch.nodeType.kind == TypeKind.Never) {
		return makeExprStmt(branch, loc);
	}
	return makeExprStmt(makeAssign(target, branch, loc), loc);
}

function armHoldsOwnValue(arm: Node, result: Type | null): boolean {
	if (arm.kind == NodeKind.ConditionalExpr) {
		const cd = arm.data as ConditionalExprData;
		return armHoldsOwnValue(cd.ternaryConsequent, arm.nodeType) || armHoldsOwnValue(cd.ternaryAlternate, arm.nodeType);
	}
	return armReadsItsOwnValue(arm, result);
}

// The statements that give `target` the value of `arm`, a view whose source the arm produces having that
// source parked in `hoisted`, the statement's scope (armTemps.ms). A nested conditional that parks one is
// flattened into the arm block so that every parked temp is declared there.
function armStatements(target: () => Node, arm: Node, result: Type | null, loc: SourceLocation, hoisted: Node[], ctx: TransformContext): Node[] {
	if (arm.kind == NodeKind.ConditionalExpr && armHoldsOwnValue(arm, result)) {
		const cd = arm.data as ConditionalExprData;
		return [makeIf(cd.ternaryCondition,
			makeBlock(armStatements(target, cd.ternaryConsequent, arm.nodeType, loc, hoisted, ctx), loc),
			makeBlock(armStatements(target, cd.ternaryAlternate, arm.nodeType, loc, hoisted, ctx), loc), loc)];
	}
	const out: Node[] = [];
	const parked = parkArmSources(arm, result, out, hoisted, ctx);
	out.push(branchValueStmt(target(), parked, loc));
	return out;
}

// Replace every ternary at an unconditionally-evaluated position within `expr`
// by a temp, pushing `let $tern; if (cond) $tern = a; else $tern = b;` onto
// `hoisted`. The ternary CONDITION is unconditional → descended; the ARMS are
// not — they become assignments inside the if-blocks and the block re-walk
// lowers whatever they contain in the correct (guarded) scope. `&&`/`||` RHS
// is conditionally evaluated → never descended (LHS is).
function hoistTernaries(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	if (expr == null) return expr;
	if (expr.kind == NodeKind.Identifier || expr.kind == NodeKind.MemberExpr && tdzFlagOf(expr, ctx) != null) {
		const flag = tdzFlagOf(expr, ctx);
		if (flag != null) pushTdzGuard(expr, flag, hoisted, ctx);
		return expr;
	}
	if (expr.kind == NodeKind.BinaryExpr) {
		const bd = expr.data as BinaryExprData;
		if (bd.operator == "&&" || bd.operator == "||") {
			bd.left = hoistTernaries(bd.left, hoisted, ctx);
			return lowerShortCircuitExpr(expr, hoisted, ctx);
		}
	}
	if (expr.kind == NodeKind.ConditionalExpr) {
		const cd = expr.data as ConditionalExprData;
		cd.ternaryCondition = hoistRaisingCalls(cd.ternaryCondition, hoisted, ctx);
		const loc = expr.location;
		const t = freshTempSym(ctx, "tern", expr.nodeType);
		const initial = resultPlaceholder(expr.nodeType, loc);
		const letDecl = makeVarDecl(t.name, initial, DeclKind.Let, loc);
		letDecl.resolvedSym = t;
		if (expr.nodeType != null) { letDecl.nodeType = expr.nodeType; }
		hoisted.push(letDecl);
		const armTarget = (): Node => makeIdentResolved(t, loc);
		const thenStmts = armStatements(armTarget, cd.ternaryConsequent, expr.nodeType, loc, hoisted, ctx);
		const elseStmts = armStatements(armTarget, cd.ternaryAlternate, expr.nodeType, loc, hoisted, ctx);
		hoisted.push(makeIf(cd.ternaryCondition, makeBlock(thenStmts, loc), makeBlock(elseStmts, loc), loc));
		return makeIdentResolved(t, loc);
	}
	if (expr.kind == NodeKind.UpdateExpr) return hoistUpdate(expr, hoisted, ctx);
	if (expr.kind == NodeKind.MoveExpr) {
		const md = expr.data as MoveExprData;
		markMovePath(md.moveArg, ctx);
		md.moveArg = hoistTernaries(md.moveArg, hoisted, ctx);
		return expr;
	}
	if ((conditionalRun(ctx).argDepth > 0 || conditionalRun(ctx).callsToStatements > 0) && expr.kind == NodeKind.BinaryExpr && (expr.data as BinaryExprData).operator == "=") return hoistArgAssign(expr, hoisted, ctx);
	if (!ctx.jsBackend) {
		if (expr.kind == NodeKind.ArrayLiteral || expr.kind == NodeKind.ObjectLiteral) return hoistLiteral(expr, hoisted, ctx);
		if (expr.kind == NodeKind.SpreadExpr) return hoistSpreadOperand(expr, hoisted, ctx);
	}
	hoistChildrenInOrder(expr, hoisted, ctx);
	if (!ctx.jsBackend && readsCallResultInPlace(expr)) {
		const ad = expr.data as TypeAssertionData;
		ad.asExpr = bindToStatement(ad.asExpr, "call", hoisted, ctx);
		return expr;
	}
	if (conditionalRun(ctx).callsToStatements > 0 && isNeverType(expr.nodeType)) {
		hoisted.push(makeExprStmt(shallowCopy(expr), expr.location));
		return expr;
	}
	if (conditionalRun(ctx).callsToStatements > 0 && callMayRaiseValue(ctx.checkerCtx.dispatchRegistry, expr)) return bindToStatement(expr, "call", hoisted, ctx);
	return expr;
}

function hoistRaisingCalls(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	conditionalRun(ctx).callsToStatements += 1;
	const lowered = hoistTernaries(expr, hoisted, ctx);
	conditionalRun(ctx).callsToStatements -= 1;
	return lowered;
}

function hoistNestedRaisingCalls(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	if (ctx.jsBackend) return hoistTernaries(expr, hoisted, ctx);
	const call = topLevelCall(expr);
	if (call == null) return hoistRaisingCalls(expr, hoisted, ctx);
	conditionalRun(ctx).callsToStatements += 1;
	hoistChildrenInOrder(call, hoisted, ctx);
	conditionalRun(ctx).callsToStatements -= 1;
	return expr;
}

function readsCallResultInPlace(n: Node): boolean {
	if (n.kind != NodeKind.TypeAssertion || n.flags.has(NodeFlag.ObjCheck) || n.flags.has(NodeFlag.ConvCheck)) return false;
	const operand = (n.data as TypeAssertionData).asExpr;
	const to = n.nodeType;
	const from = operand.nodeType;
	if (operand.kind != NodeKind.CallExpr || to == null || from == null || !isNilableValueType(to) || !isNilableValueType(from)) return false;
	return sameUpToDistinct(from, to) && typeKey(cRepresentation(to)) != typeKey(cRepresentation(from));
}

function cRepresentation(t: Type): Type {
	let s = t;
	for (let depth = 0; depth < PEEL_MAX_DEPTH; depth += 1) {
		const body = s.kind == TypeKind.Alias ? s.typeReturn : distinctBody(s);
		if (body == null) return s;
		s = body;
	}
	return s;
}

function topLevelCall(expr: Node | null): Node | null {
	let n = expr;
	while (n != null) {
		if (n.kind == NodeKind.TypeAssertion && !readsCallResultInPlace(n)) n = (n.data as TypeAssertionData).asExpr;
		else if (n.kind == NodeKind.HiddenSubConv || n.kind == NodeKind.HiddenStdConv) n = (n.data as HiddenStdConvData).convExpr;
		else break;
	}
	return n != null && (n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr) ? n : null;
}

function hoistTargetCalls(target: Node, hoisted: Node[], ctx: TransformContext): Node {
	return ctx.jsBackend ? hoistTernaries(target, hoisted, ctx) : hoistRaisingCalls(target, hoisted, ctx);
}

function callMayRaiseValue(registry: DispatchRegistry, n: Node): boolean {
	if (n.nodeType != null && (n.nodeType.kind == TypeKind.Void || n.nodeType.kind == TypeKind.Never)) return false;
	if (n.kind == NodeKind.NewExpr) return newMayRaise(registry, n);
	return n.kind == NodeKind.CallExpr && callMayRaise(registry, n);
}

function shallowCopy(expr: Node): Node {
	const value = createNode(expr.kind, expr.data, syntheticToken(expr.location));
	value.location = expr.location;
	value.nodeType = expr.nodeType;
	value.resolvedSym = expr.resolvedSym;
	value.flags = expr.flags;
	value.variantSlot = expr.variantSlot;
	value.typeArg = expr.typeArg;
	value.typeExpr = expr.typeExpr;
	return value;
}

function bindToStatement(expr: Node, prefix: string, hoisted: Node[], ctx: TransformContext): Node {
	const loc = expr.location;
	const sym = freshOwnedSym(ctx, prefix, expr.nodeType);
	if (prefix == "call") setFlag(sym, SymbolFlag.HoistedCall);
	const value = shallowCopy(expr);
	const decl = makeVarDecl(sym.name, value, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	if (expr.nodeType != null) { decl.nodeType = expr.nodeType; }
	hoisted.push(decl);
	const ref = makeIdentResolved(sym, loc);
	expr.kind = ref.kind;
	expr.data = ref.data;
	expr.flags = ref.flags;
	expr.resolvedSym = sym;
	expr.variantSlot = 0;
	expr.typeArg = "";
	expr.typeExpr = null;
	return expr;
}

function holdsRaisingCall(registry: DispatchRegistry, n: Node): boolean {
	return anyDescendant(n, (c: Node): Visit => raisingCallVerdict(registry, c));
}

function runsUserDestroy(st: InstantiationState, type: Type | null, open: Type[]): boolean {
	let t = skipModifier(type);
	if (t == null || open.includes(t)) return false;
	open.push(t);
	for (let layer: Type | null = t; layer != null; layer = distinctBody(layer) != null ? skipModifier(distinctBody(layer)) : null) {
		if (userHookOf(st, layer, AttachedOp.AttachedDestructor) != null) return true;
		t = layer;
	}
	const shape = valueCopyRepr(t);
	if (shape != null && shape != t) return runsUserDestroy(st, shape, open);
	if (t.kind == TypeKind.SizedArray) return runsUserDestroy(st, t.typeReturn, open);
	if (!isStructType(t) && t.kind != TypeKind.Tuple && t.kind != TypeKind.Union) return false;
	for (const child of t.typeChildren) {
		if (runsUserDestroy(st, child, open)) return true;
	}
	return false;
}

function raiserBuildsInPlace(st: InstantiationState, lit: Node): boolean {
	return !isMaybeType(skipModifier(lit.nodeType)) && runsUserDestroy(st, lit.nodeType, []);
}

function isDynamicArrayOfHookedValues(st: InstantiationState, lit: Node): boolean {
	if (lit.kind != NodeKind.ArrayLiteral || lit.nodeType == null) return false;
	let t = lit.nodeType;
	if (t.kind == TypeKind.Ref && t.typeReturn != null) t = t.typeReturn;
	return t.kind == TypeKind.Array && runsUserDestroy(st, t.typeReturn, []);
}

// A dynamic array literal of values whose destroy runs a user hook, holding a raising call, is built one
// element at a time: each call result is pushed as soon as it exists, so no call temporary is moved from
// and destroyed on zeros. Numbers and counted refs destroy as a no-op there and keep the sized-once literal.
function hoistLiteral(lit: Node, hoisted: Node[], ctx: TransformContext): Node {
	if (conditionalRun(ctx).functionDepth > 0 && !ctx.jsBackend && aggregateInitType(lit) != null && holdsRaisingCall(ctx.checkerCtx.dispatchRegistry, lit) && (!ctx.raiserBackend || raiserBuildsInPlace(transformInstantiation(ctx), lit))) return buildLiteralInPlace(lit, hoisted, ctx);
	conditionalRun(ctx).callsToStatements += 1;
	if (isLowerableSpreadLiteral(lit) || (isDynamicArrayOfHookedValues(transformInstantiation(ctx), lit) && holdsRaisingCall(ctx.checkerCtx.dispatchRegistry, lit))) {
		hoistSpreadLiteralInOrder(lit, hoisted, ctx);
		conditionalRun(ctx).callsToStatements -= 1;
		return lit;
	}
	hoistChildrenInOrder(lit, hoisted, ctx);
	conditionalRun(ctx).callsToStatements -= 1;
	return lit.kind == NodeKind.ObjectLiteral ? expandObjectSpread(lit, ctx) : lit;
}

// Each element's hoists are followed by its own push or copy loop, so statement order is
// evaluation order: a later element's call cannot run before an earlier spread is copied.
function hoistSpreadLiteralInOrder(lit: Node, hoisted: Node[], ctx: TransformContext): void {
	const d = lit.data as ArrayLiteralData;
	const accSym = beginSpreadLiteral(lit, ctx, hoisted);
	if (!ctx.raiserBackend && !isLowerableSpreadLiteral(lit)) {
		const room = makeNumber(d.elements.length, lit.location);
		room.nodeType = int32Type();
		hoisted.push(accumulatorCall("msGenericArrayReserveMore", accSym, lit.nodeType, room, lit.location, ctx));
	}
	for (let at = 0; at < d.elements.length; at += 1) {
		const e = d.elements[at];
		if (e != null) d.elements[at] = hoistTernaries(e, hoisted, ctx);
		expandSpreadElement(lit, at, accSym, ctx, hoisted);
	}
	endSpreadLiteral(lit, accSym);
}

function aggregateInitType(expr: Node): Type | null {
	if (expr.nodeType == null) return null;
	let t = peelTransparentInstance(expr.nodeType);
	for (let i = 0; i < PEEL_MAX_DEPTH; i += 1) {
		if ((t.kind != TypeKind.Alias && t.kind != TypeKind.GenericInstance) || t.typeReturn == null) break;
		t = peelTransparentInstance(t.typeReturn);
	}
	if (expr.kind == NodeKind.ObjectLiteral && t.kind == TypeKind.Struct) {
		const d = expr.data as ObjectLiteralData;
		for (const key of d.keys) { if (key == "...") return null; }
		return t;
	}
	if (expr.kind == NodeKind.ArrayLiteral && t.kind == TypeKind.SizedArray) return t;
	return null;
}

function initializeAggregate(target: Node, literal: Node, initialized: Node[], ctx: TransformContext): void {
	const t = aggregateInitType(literal);
	const loc = literal.location;
	if (t == null) {
		const value = hoistNestedRaisingCalls(literal, initialized, ctx);
		const assignment = makeAssign(target, value, loc);
		assignment.flags = assignment.flags.incl(NodeFlag.FirstWrite);
		initialized.push(makeExprStmt(assignment, loc));
		return;
	}
	if (literal.kind == NodeKind.ObjectLiteral) {
		const d = literal.data as ObjectLiteralData;
		for (let i = 0; i < d.properties.length; i += 1) {
			const field = makeMember(cloneNodeKeepSem(target), d.keys[i], loc);
			const index = t.typeNames.indexOf(d.keys[i]);
			field.nodeType = index >= 0 ? t.typeChildren[index] : d.properties[i].nodeType;
			initializeAggregate(field, d.properties[i], initialized, ctx);
		}
	} else {
		const d = literal.data as ArrayLiteralData;
		for (let i = 0; i < d.elements.length; i += 1) {
			const field = makeArrayAccess(cloneNodeKeepSem(target), makeNumber(i, loc), loc);
			field.nodeType = t.typeReturn;
			initializeAggregate(field, d.elements[i], initialized, ctx);
		}
	}
}

function expandAggregateDecl(stmt: Node, ctx: TransformContext): Node[] {
	const d = stmt.data as VariableDeclData;
	const initializer = d.initializer;
	// The fields are written after the declaration, so the lowered binding is not read-only.
	if (d.declKind == DeclKind.Const) d.declKind = DeclKind.Let;
	d.initializer = initializer.kind == NodeKind.ObjectLiteral
		? makeObjectLiteral([], [], stmt.location)
		: createNode(NodeKind.ArrayLiteral, { elements: [] }, syntheticToken(stmt.location));
	d.initializer.nodeType = initializer.nodeType;
	const result: Node[] = [stmt];
	const target = makeTypedIdentResolved(stmt.resolvedSym!, stmt.nodeType, stmt.location);
	initializeAggregate(target, initializer, result, ctx);
	return result;
}

function buildLiteralInPlace(lit: Node, hoisted: Node[], ctx: TransformContext): Node {
	const loc = lit.location;
	const sym = freshOwnedSym(ctx, "lit", lit.nodeType);
	setFlag(sym, SymbolFlag.HoistedCall);
	const empty = lit.kind == NodeKind.ObjectLiteral
		? makeObjectLiteral([], [], loc)
		: createNode(NodeKind.ArrayLiteral, { elements: [] }, syntheticToken(loc));
	empty.nodeType = lit.nodeType;
	const decl = makeVarDecl(sym.name, empty, DeclKind.Let, loc);
	decl.resolvedSym = sym;
	decl.nodeType = lit.nodeType;
	hoisted.push(decl);
	initializeAggregate(makeTypedIdentResolved(sym, lit.nodeType, loc), lit, hoisted, ctx);
	const ref = makeIdentResolved(sym, loc);
	lit.kind = ref.kind;
	lit.data = ref.data;
	lit.flags = ref.flags;
	lit.resolvedSym = sym;
	lit.variantSlot = 0;
	lit.typeArg = "";
	lit.typeExpr = null;
	return lit;
}

function hoistSpreadOperand(spread: Node, hoisted: Node[], ctx: TransformContext): Node {
	const sd = spread.data as SpreadExprData;
	sd.spreadArg = hoistTernaries(sd.spreadArg, hoisted, ctx);
	if (sd.spreadArg.kind != NodeKind.Identifier && spreadStructOf(sd.spreadArg.nodeType) != null) {
		sd.spreadArg = bindToStatement(sd.spreadArg, "sprd", hoisted, ctx);
	}
	return spread;
}

// C leaves the order of call arguments unspecified: an argument that writes runs as
// its own statement, in argument order. A write in a condition does too, because the
// ownership analysis reads an assignment only at statement level.
function hoistArgAssign(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	const bd = expr.data as BinaryExprData;
	bd.right = hoistTernaries(bd.right, hoisted, ctx);
	hoisted.push(makeExprStmt(expr, expr.location));
	return cloneNodeKeepSem(bd.left);
}

function hoistUpdate(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	const ud = expr.data as UpdateExprData;
	const loc = expr.location;
	ud.updateArg = hoistTernaries(ud.updateArg, hoisted, ctx);
	ud.updateArg = hoistAssignTargetEffects(ud.updateArg, hoisted, ctx, []);
	const t = freshTempSym(ctx, "upd", expr.nodeType);
	const decl = makeVarDecl(t.name, cloneNodeKeepSem(ud.updateArg), DeclKind.Const, loc);
	decl.resolvedSym = t;
	if (expr.nodeType != null) { decl.nodeType = expr.nodeType; }
	const step = makeExprStmt(expr, loc);
	if (ud.isPrefix) {
		hoisted.push(step);
		hoisted.push(decl);
	} else {
		hoisted.push(decl);
		hoisted.push(step);
	}
	return makeIdentResolved(t, loc);
}

// Nim keeps strict left-to-right order: each call is materialized at its own position
// (fixupCall) and a read aliased by a later write gets a temp (genParams, ccgcalls.nim).
function hoistChildrenInOrder(expr: Node, hoisted: Node[], ctx: TransformContext): void {
	const kids: Node[] = [];
	const ends: int32[] = [];
	const call = expr.kind == NodeKind.CallExpr || expr.kind == NodeKind.NewExpr;
	if (call) conditionalRun(ctx).argDepth += 1;
	mapExprChildren(expr, (child: Node): Node => {
		const lowered = hoistTernaries(child, hoisted, ctx);
		kids.push(lowered);
		ends.push(hoisted.length);
		return lowered;
	});
	if (call) conditionalRun(ctx).argDepth -= 1;
	const callee = kids.length > 0 ? kids[0] : null;
	let i = kids.length - 2;
	while (i >= 0) {
		if (ends[i] < hoisted.length && kids[i] != null) {
			const writes: Symbol[] = [];
			let calls = false;
			let w = ends[i];
			while (w < hoisted.length) {
				collectWrites(hoisted[w], writes);
				calls = calls || (!conditionalRun(ctx).tdzGuards.has(hoisted[w]) && holdsCall(hoisted[w]));
				w += 1;
			}
			const pre: Node[] = [];
			kids[i] = captureSibling(expr, i, kids[i], pre, writes, calls, ctx);
			let p = 0;
			while (p < pre.length) { hoisted.splice(ends[i] + p, 0, pre[p]); p += 1; }
		}
		i -= 1;
	}
	if (expr.kind == NodeKind.CallExpr && !ctx.jsBackend && kids.length > 1 && kids[0] != null && kids[0] === callee && readsBeforeHoist(kids[0], writtenLocalsIn(ctx))
		&& calleeReadMovesPastArgs(kids, ends[0] < hoisted.length)) {
		const pre: Node[] = [];
		kids[0] = bindOrdered(kids[0], pre, ctx);
		hoisted.splice(ends[0], 0, pre[0]);
	}
	let k = 0;
	mapExprChildren(expr, (child: Node): Node => {
		const next = kids[k];
		k += 1;
		return next;
	});
}

// TS reads the callee of a call before its arguments; C reads a closure value where the call is
// emitted, after them, so an argument that runs code or writes the callee's storage must not
// get to change which function the call reaches.
function calleeReadMovesPastArgs(kids: Node[], laterHoisted: boolean): boolean {
	if (laterHoisted) return true;
	const writes: Symbol[] = [];
	let i = 1;
	while (i < kids.length) {
		const arg = kids[i];
		if (arg != null) {
			if (holdsCall(arg)) return true;
			collectWrites(arg, writes);
		}
		i += 1;
	}
	return readsAnyOf(kids[0], writes);
}

function bindOrdered(child: Node, pre: Node[], ctx: TransformContext): Node {
	const loc = child.location;
	const sym = freshOwnedSym(ctx, "ord", child.nodeType);
	const decl = makeVarDecl(sym.name, child, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	if (child.nodeType != null) { decl.nodeType = child.nodeType; }
	pre.push(decl);
	return makeIdentResolved(sym, loc);
}

function captureSibling(parent: Node, index: int32, child: Node, pre: Node[], writes: Symbol[], calls: boolean, ctx: TransformContext): Node {
	const isCallee = index == 0 && (parent.kind == NodeKind.CallExpr || parent.kind == NodeKind.NewExpr);
	if (isCallee && parent.kind == NodeKind.CallExpr && readsBeforeHoist(child, writtenLocalsIn(ctx)) && (calls || readsAnyOf(child, writes))) return bindOrdered(child, pre, ctx);
	const handle = index == 0 && parent.kind == NodeKind.ArrayAccess && !conditionalRun(ctx).movePathAccesses.has(parent) ? arrayHandleRead(child, writtenLocalsIn(ctx)) : null;
	if (handle != null && (calls || readsAnyOf(child, writes))) {
		(child.data as HiddenDerefData).expr = bindOrdered(handle, pre, ctx);
		return child;
	}
	const calleeReceiver = isCallee && parent.kind == NodeKind.CallExpr && child.kind == NodeKind.MemberExpr ? (child.data as MemberExprData).object : null;
	const calleeBound = calleeReceiver != null ? boundReceiver(calleeReceiver, pre, writes, calls, ctx) : null;
	if (calleeBound != null) {
		(child.data as MemberExprData).object = calleeBound;
		return child;
	}
	if (isCallee) return child;
	if (bindsRefFormal(parent, index - 1)) return settleRefPlace(hoistAssignTargetEffects(child, pre, ctx, writes), pre, writes, calls, ctx);
	if (index == 1 && parent.kind == NodeKind.CallExpr && parent.flags.has(NodeFlag.ExtCall) && !parent.flags.has(NodeFlag.ExtStatic)) {
		const bound = boundReceiver(child, pre, writes, calls, ctx);
		if (bound != null) return bound;
	}
	const isLocation = index == 0 && (parent.kind == NodeKind.MemberExpr || parent.kind == NodeKind.ArrayAccess
		|| parent.kind == NodeKind.HiddenDeref || parent.kind == NodeKind.HiddenAddr
		|| (parent.kind == NodeKind.BinaryExpr && isAssignOp((parent.data as BinaryExprData).operator)));
	if (isLocation) return hoistAssignTargetEffects(child, pre, ctx, writes);
	if (child.kind == NodeKind.SpreadExpr) {
		const sd = child.data as SpreadExprData;
		sd.spreadArg = captureSibling(child, 0, sd.spreadArg, pre, writes, calls, ctx);
		return child;
	}
	if (isLiteral(child)) return child;
	const source = cstringSource(child);
	if (source != null) {
		(child.data as CallExprData).arguments[0] = captureSibling(child, 1, source, pre, writes, calls, ctx);
		return child;
	}
	const isReceiver = index == 1 && parent.kind == NodeKind.CallExpr
		&& parent.flags.has(NodeFlag.ExtCall) && !parent.flags.has(NodeFlag.ExtStatic);
	if (calls || readsAnyOf(child, writes)) {
		const handles = bindViewHandles(child, pre, ctx);
		if (handles.length > 0 && !holdsStorageReadBeyond(child, handles, writtenLocalsIn(ctx))) return child;
	}
	const readsBeforeCall = calls && !isReceiver && snapshotsLikeJs(child.nodeType) && holdsStorageRead(child, writtenLocalsIn(ctx));
	if (!hasEffect(child) && !readsAnyOf(child, writes) && !readsBeforeCall) return child;
	if (child.kind == NodeKind.HiddenAddr) return hoistAssignTargetEffects(child, pre, ctx, writes);
	return bindOrdered(child, pre, ctx);
}

function sameStoragePath(a: Node, b: Node): boolean {
	if (a.kind != b.kind) return false;
	if (a.kind == NodeKind.Identifier) return a.resolvedSym != null && a.resolvedSym === b.resolvedSym;
	if (a.kind == NodeKind.MemberExpr) {
		const ma = a.data as MemberExprData;
		const mb = b.data as MemberExprData;
		return ma.property == mb.property && sameStoragePath(ma.object, mb.object);
	}
	if (a.kind == NodeKind.HiddenDeref) return sameStoragePath((a.data as HiddenDerefData).expr, (b.data as HiddenDerefData).expr);
	return false;
}

function heldArrayHandle(n: Node, written: SymSet | null): Node | null {
	if (n.kind == NodeKind.HiddenDeref) return arrayHandleRead(n, written);
	if (n.kind != NodeKind.MemberExpr) return null;
	const holder = (n.data as MemberExprData).object;
	const t = holder.nodeType != null ? skipModifier(holder.nodeType) : null;
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null && skipModifier(t.typeReturn)!.kind == TypeKind.Array && isStorageRead(holder, written) ? holder : null;
}

function bindViewHandles(view: Node, pre: Node[], ctx: TransformContext): Symbol[] {
	const t = view.nodeType != null ? skipModifier(view.nodeType) : null;
	const cutsView = t != null && t.kind == TypeKind.Span && (view.kind == NodeKind.ObjectLiteral || view.kind == NodeKind.ArrayAccess);
	if (!cutsView && !readsArraySlot(view)) return [];
	const bound: Node[] = [];
	const temps: Symbol[] = [];
	const visit = (n: Node): void => {
		if (isFuncBoundary(n)) return;
		const handle = heldArrayHandle(n, writtenLocalsIn(ctx));
		if (handle == null) {
			forEachChild(n, visit);
			return;
		}
		let k = 0;
		while (k < bound.length && !sameStoragePath(bound[k], handle)) k += 1;
		if (k == bound.length) {
			bound.push(handle);
			temps.push(bindOrdered(handle, pre, ctx).resolvedSym!);
		}
		const read = makeIdentResolved(temps[k], handle.location);
		if (n.kind == NodeKind.HiddenDeref) (n.data as HiddenDerefData).expr = read;
		else (n.data as MemberExprData).object = read;
	};
	visit(view);
	return temps;
}

function holdsStorageReadBeyond(view: Node, handles: Symbol[], written: SymSet | null): boolean {
	return anyDescendant(view, (n: Node): Visit => {
		if (n.kind == NodeKind.MemberExpr) {
			const holder = (n.data as MemberExprData).object;
			if (holder.kind == NodeKind.Identifier && holder.resolvedSym != null && handles.includes(holder.resolvedSym)) return Visit.Skip;
		}
		return storageReadVerdict(n, written);
	});
}

function settleRefPlace(place: Node, pre: Node[], writes: Symbol[], calls: boolean, ctx: TransformContext): Node {
	if (place.kind == NodeKind.ArrayAccess) {
		const ad = place.data as ArrayAccessData;
		ad.array = settleRefObject(ad.array, pre, writes, calls, ctx);
	} else if (place.kind == NodeKind.MemberExpr) {
		const md = place.data as MemberExprData;
		md.object = settleRefObject(md.object, pre, writes, calls, ctx);
	} else if (place.kind == NodeKind.HiddenDeref || place.kind == NodeKind.HiddenAddr) {
		const hd = place.data as HiddenDerefData;
		hd.expr = settleRefPlace(hd.expr, pre, writes, calls, ctx);
	}
	return place;
}

function settleRefObject(object: Node, pre: Node[], writes: Symbol[], calls: boolean, ctx: TransformContext): Node {
	if (object.kind == NodeKind.HiddenDeref) {
		const hd = object.data as HiddenDerefData;
		hd.expr = settleRefObject(hd.expr, pre, writes, calls, ctx);
		return object;
	}
	const bound = boundReceiver(object, pre, writes, calls, ctx);
	return bound != null ? bound : settleRefPlace(object, pre, writes, calls, ctx);
}

function boundReceiver(receiver: Node, pre: Node[], writes: Symbol[], calls: boolean, ctx: TransformContext): Node | null {
	if (!calls && !readsAnyOf(receiver, writes)) return null;
	const handle = arrayHandleRead(receiver, writtenLocalsIn(ctx));
	if (handle != null) {
		(receiver.data as HiddenDerefData).expr = bindOrdered(handle, pre, ctx);
		return receiver;
	}
	const t = receiver.nodeType;
	if (t != null && t.kind == TypeKind.Ref && isStorageRead(receiver, writtenLocalsIn(ctx))) {
		return bindOrdered(receiver, pre, ctx);
	}
	return null;
}

function bindsRefFormal(parent: Node, arg: int32): boolean {
	if (parent.kind != NodeKind.CallExpr || arg < 0) return false;
	const formals = calleeFormals(parent.data as CallExprData);
	return formals != null && arg < formals.length && formals[arg] != null && formals[arg].kind == TypeKind.Var;
}

function callVerdict(n: Node): Visit {
	if (isFuncBoundary(n)) return Visit.Skip;
	if (n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr) return Visit.Hit;
	return Visit.Descend;
}

function holdsCall(n: Node): boolean {
	return anyDescendant(n, callVerdict);
}

function storageReadVerdict(n: Node, written: SymSet | null): Visit {
	if (isFuncBoundary(n) || n.kind == NodeKind.HiddenAddr || n.kind == NodeKind.MoveExpr) return Visit.Skip;
	if (readsBeforeHoist(n, written) || readsValueStorage(n, written)) return Visit.Hit;
	return Visit.Descend;
}

function readsValueStorage(e: Node, written: SymSet | null): boolean {
	if (e.kind == NodeKind.TypeAssertion) return readsValueStorage((e.data as TypeAssertionData).asExpr, written);
	return isStorageRead(e, written) && isValueLayoutType(e.nodeType) && !holdsValueAggregate(e.nodeType);
}

function holdsValueAggregate(t: Type | null): boolean {
	if (t == null) return false;
	if (isMaybeType(t)) {
		const inner = unwrapMaybeType(t);
		return inner != t && holdsValueAggregate(inner);
	}
	if (t.kind == TypeKind.Tuple || isStructType(t)) return true;
	if (t.kind == TypeKind.Union) {
		for (let i = 0; i < t.typeChildren.length; i += 1) {
			if (holdsValueAggregate(t.typeChildren[i])) return true;
		}
		return false;
	}
	return t.kind == TypeKind.GenericInstance && holdsValueAggregate(t.typeReturn);
}

function holdsStorageRead(n: Node, written: SymSet | null): boolean {
	return anyDescendant(n, (c: Node): Visit => storageReadVerdict(c, written));
}

function isLiteral(n: Node): boolean {
	return n.kind == NodeKind.NumberLiteral || n.kind == NodeKind.StringLiteral
		|| n.kind == NodeKind.BooleanLiteral || n.kind == NodeKind.NullLiteral;
}

// a && rhs → const $sclhs = a; let $scres; if ($sclhs) { $scres = rhs; } else { $scres = $sclhs; }
// a || rhs → const $sclhs = a; let $scres; if ($sclhs) { $scres = $sclhs; } else { $scres = rhs; }
export function lowerShortCircuitExpr(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	const bd = expr.data as BinaryExprData;
	const loc = expr.location;
	const lhsSym = freshTempSym(ctx, "sclhs", bd.left.nodeType);
	const lhsDecl = makeVarDecl(lhsSym.name, bd.left, DeclKind.Const, loc);
	lhsDecl.resolvedSym = lhsSym;
	hoisted.push(lhsDecl);

	const resSym = freshTempSym(ctx, "scres", expr.nodeType);
	const initial = resultPlaceholder(expr.nodeType, loc);
	const resDecl = makeVarDecl(resSym.name, initial, DeclKind.Let, loc);
	resDecl.resolvedSym = resSym;
	if (expr.nodeType != null) { resDecl.nodeType = expr.nodeType; }
	hoisted.push(resDecl);

	const lhsType = bd.left.nodeType;
	const armTarget = (): Node => makeIdentResolved(resSym, loc);
	const rhsAssign: Node[] = lhsType == null || shortCircuitRightRuns(bd.operator, lhsType)
		? armStatements(armTarget, fitShortCircuitArm(bd.right, expr.nodeType, ctx), expr.nodeType, loc, hoisted, ctx) : [];
	const share = lhsType != null ? shortCircuitLeftShare(bd.operator, lhsType) : null;
	const lhsAssign: Node[] = lhsType == null || share != null
		? armStatements(armTarget, shortCircuitShareArm(makeIdentResolved(lhsSym, loc), share, expr.nodeType, ctx), expr.nodeType, loc, hoisted, ctx) : [];
	const isAnd = bd.operator == "&&";
	const thenBlk = makeBlock(isAnd ? rhsAssign : lhsAssign, loc);
	const elseBlk = makeBlock(isAnd ? lhsAssign : rhsAssign, loc);
	const guarded = makeIf(truthinessTest(makeIdentResolved(lhsSym, loc), ctx), thenBlk, elseBlk, loc);
	if (expr.nodeType != null && isBoolType(expr.nodeType)) {
		const arms = guarded.data as IfStmtData;
		arms.thenSharesScope = true;
		arms.elseSharesScope = true;
	}
	hoisted.push(guarded);
	return makeIdentResolved(resSym, loc);
}

export function shortCircuitShareArm(lhsRead: Node, share: Type | null, resultType: Type | null, ctx: TransformContext): Node {
	const held = lhsRead.nodeType;
	let read = lhsRead;
	if (share != null && share.kind == TypeKind.Null) read = makeNull(lhsRead.location);
	else if (share != null && held != null && isMaybeType(held) && !isMaybeType(share)) read = makeMember(lhsRead, "value", lhsRead.location);
	if (share != null) read.nodeType = share;
	return fitShortCircuitArm(read, resultType, ctx);
}

export function fitShortCircuitArm(arm: Node, resultType: Type | null, ctx: TransformContext): Node {
	const t = arm.nodeType;
	if (t == null || resultType == null || ctx.checkerCtx == null || isBoolType(resultType)) return arm;
	const slot = isMaybeType(resultType) && !isMaybeType(t) && t.kind != TypeKind.Null ? unwrapMaybeType(resultType) : resultType;
	return fitJoinedBranch(ctx.checkerCtx, arm, slot);
}

// JS evaluates in place and skips the hoist, except where a width step must
// read its operand twice: then the operand's effects are hoisted as on C, the
// statement-level form of the reference's maybeMakeTempAssignable.
function impureIntegerUpdateVerdict(n: Node): Visit {
	if (isFuncBoundary(n) || n.kind == NodeKind.BlockStmt) return Visit.Skip;
	if (n.kind == NodeKind.UpdateExpr) {
		const d = n.data as UpdateExprData;
		if (needsIntegerUpdateRewrite(d) && cloneIfPure(d.updateArg) == null) return Visit.Hit;
	}
	return Visit.Descend;
}

function hasImpureIntegerUpdate(n: Node): boolean {
	return anyDescendant(n, impureIntegerUpdateVerdict);
}

// ===== Statement expansion =====

// The expander runs ONCE per statement and its output is only re-walked into
// BLOCKS — so the direct shapes must hoist from their ternary's CONDITION
// themselves (the generated IfStmt is never re-expanded).
function hasGuardedImpureArrayOp(node: Node, guarded: boolean = false): boolean {
	if (node == null || isFuncBoundary(node)) return false;
	if (guarded && isImpureArrayOp(node)) return true;
	if (node.kind == NodeKind.ConditionalExpr) {
		const d = node.data as ConditionalExprData;
		return hasGuardedImpureArrayOp(d.ternaryCondition, guarded)
			|| hasGuardedImpureArrayOp(d.ternaryConsequent, true)
			|| hasGuardedImpureArrayOp(d.ternaryAlternate, true);
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator == "&&" || d.operator == "||" || isLogicalAssignOp(d.operator)) {
			return hasGuardedImpureArrayOp(d.left, guarded)
				|| hasGuardedImpureArrayOp(d.right, true);
		}
	}
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && hasGuardedImpureArrayOp(child, guarded)) found = true;
	});
	return found;
}

function isCompoundStmt(n: Node): boolean {
	return n.kind == NodeKind.BlockStmt || n.kind == NodeKind.IfStmt || n.kind == NodeKind.WhileStmt || n.kind == NodeKind.ForStmt
		|| n.kind == NodeKind.ForOfStmt || n.kind == NodeKind.DoWhileStmt;
}

function raisingCallVerdict(registry: DispatchRegistry, n: Node): Visit {
	if (isFuncBoundary(n)) return Visit.Skip;
	return callMayRaiseValue(registry, n) ? Visit.Hit : Visit.Descend;
}

function isScalarResult(t: Type | null): boolean {
	return t == null || t.kind == TypeKind.Void || t.kind == TypeKind.Never || t.kind == TypeKind.Null || isNumeric(t) || isBoolType(t);
}

function ownedTempVerdict(n: Node): Visit {
	if (isFuncBoundary(n)) return Visit.Skip;
	const makesValue = n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr || n.kind == NodeKind.ArrayLiteral
		|| n.kind == NodeKind.ObjectLiteral || n.kind == NodeKind.BinaryExpr;
	return makesValue && !isScalarResult(n.nodeType) ? Visit.Hit : Visit.Descend;
}

function loopTestHoldsTempAcrossRaise(registry: DispatchRegistry, test: Node): boolean {
	return holdsRaisingCall(registry, test) && anyDescendant(test, ownedTempVerdict);
}

function loopTestRaises(registry: DispatchRegistry, stmt: Node): boolean {
	if (stmt.kind == NodeKind.WhileStmt) return loopTestHoldsTempAcrossRaise(registry, (stmt.data as WhileStmtData).whileCondition);
	if (stmt.kind == NodeKind.DoWhileStmt) return loopTestHoldsTempAcrossRaise(registry, (stmt.data as DoWhileStmtData).doCondition);
	return false;
}

function ownExpressionsNeedPass(ctx: TransformContext, stmt: Node): boolean {
	if (loopTestRaises(ctx.checkerCtx.dispatchRegistry, stmt)) return true;
	let found = false;
	forEachChild(stmt, (child: Node): void => {
		if (found || isCompoundStmt(child)) return;
		found = expressionNeedsPass(ctx, child, false, false);
	});
	return found;
}

function expressionNeedsPass(ctx: TransformContext, n: Node, inCall: boolean, inLiteral: boolean): boolean {
	if (n.kind == NodeKind.ConditionalExpr || n.kind == NodeKind.SpreadExpr || tdzFlagOf(n, ctx) != null) return true;
	if (isFuncBoundary(n)) return false;
	if (inCall && n.kind == NodeKind.BinaryExpr && (n.data as BinaryExprData).operator == "=") return true;
	if ((inLiteral || inCall) && callMayRaiseValue(ctx.checkerCtx.dispatchRegistry, n)) return true;
	if (n.kind == NodeKind.ArrayAccess && handleReadPrecedesCall(n, writtenLocalsIn(ctx))) return true;
	const call = inCall || n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr;
	const literal = inLiteral || n.kind == NodeKind.ArrayLiteral || n.kind == NodeKind.ObjectLiteral;
	let found = false;
	forEachChild(n, (child: Node): void => {
		if (!found) found = expressionNeedsPass(ctx, child, call, literal);
	});
	return found;
}

function handleReadPrecedesCall(access: Node, written: SymSet | null): boolean {
	const kids: Node[] = [];
	forEachChild(access, (child: Node): void => { kids.push(child); });
	if (kids.length < 2 || arrayHandleRead(kids[0], written) == null) return false;
	for (let i = 1; i < kids.length; i += 1) {
		if (holdsCall(kids[i])) return true;
	}
	return false;
}

function isStringAppendOverCall(stmt: Node): boolean {
	if (stmt.kind != NodeKind.ExprStmt) return false;
	const expr = (stmt.data as ExprStmtData).expr;
	if (expr.kind != NodeKind.BinaryExpr) return false;
	const bd = expr.data as BinaryExprData;
	return bd.operator == "+=" && isStringLike(bd.left.nodeType) && holdsCall(bd.right);
}

function expandConditionalStmt(stmt: Node, ctx: TransformContext): Node[] {
	if (ctx.raiserBackend && !ownExpressionsNeedPass(ctx, stmt) && !isStringAppendOverCall(stmt)) return [stmt];
// On JS, ternaries and short-circuits are native and need no statement
	// rewrite — UNLESS one holds a positional `new`, which cannot stay in a JS
	// expression after newExprLower refused it, a guarded impure array op
	// (aggregate bitset receiver), which needs the full expansion so the
	// receiver lands in a real scope, or a width step on an effectful target.
	// Gate the whole statement on all three, so `const x = true ? 1 : 2`
	// stays `(true ? 1 : 2)` on JS.
	if (ctx.jsBackend && !nodeHasPositionalNew(stmt) && !hasGuardedImpureArrayOp(stmt) && !hasImpureIntegerUpdate(stmt)) {
		if (stmt.kind == NodeKind.ExprStmt) {
			const expr = (stmt.data as ExprStmtData).expr;
			if (expr.kind == NodeKind.BinaryExpr) {
				const d = expr.data as BinaryExprData;
				if (needsIntegerCompoundRewrite(d) || needsUint64CompoundWrap(d)) {
					const pre: Node[] = [];
					d.left = hoistAssignTargetEffects(d.left, pre, ctx, []);
					if (pre.length > 0) {
						pre.push(stmt);
						return pre;
					}
				}
			}
		}
		return [stmt];
	}
	const loc = stmt.location;
	match (stmt.kind) {
		NodeKind.VariableDecl => {
			const d = stmt.data as VariableDeclData;
			if (d.initializer != null && d.initializer.kind == NodeKind.ConditionalExpr) {
				return lowerTernaryInVar(stmt, ctx);
			}
			if (conditionalRun(ctx).functionDepth > 0 && d.initializer != null && (!ctx.raiserBackend || holdsRaisingCall(ctx.checkerCtx.dispatchRegistry, d.initializer) && raiserBuildsInPlace(transformInstantiation(ctx), d.initializer)) && stmt.resolvedSym != null
				&& !stmt.flags.has(NodeFlag.StaticStorage) && aggregateInitType(d.initializer) != null
				&& !(d.declKind == DeclKind.Const && readonlyDataConstBinding(stmt))) {
				return expandAggregateDecl(stmt, ctx);
			}
		},
		NodeKind.ReturnStmt => {
			const d = stmt.data as ReturnStmtData;
			if (d.argument != null && d.argument.kind == NodeKind.ConditionalExpr) {
				return lowerTernaryInReturn(stmt, ctx);
			}
			if (d.argument != null && expandingInsideTry(ctx)) {
				const pre: Node[] = [];
				d.argument = hoistRaisingCalls(d.argument, pre, ctx);
				pre.push(stmt);
				return pre;
			}
		},
		NodeKind.ExprStmt => {
			const d = stmt.data as ExprStmtData;
			if (d.expr.kind == NodeKind.ConditionalExpr) {
				const cd = d.expr.data as ConditionalExprData;
				const pre: Node[] = [];
				cd.ternaryCondition = hoistRaisingCalls(cd.ternaryCondition, pre, ctx);
				const thenStmt = makeExprStmt(cd.ternaryConsequent, loc);
				const elseStmt = makeExprStmt(cd.ternaryAlternate, loc);
				pre.push(makeIf(cd.ternaryCondition, makeBlock([thenStmt], loc), makeBlock([elseStmt], loc), loc));
				return pre;
			}
			if (d.expr.kind == NodeKind.BinaryExpr) {
				const bd = d.expr.data as BinaryExprData;
				if (isLogicalAssignOp(bd.operator)) return expandLogicalAssign(stmt, ctx);
				if (isAssignOp(bd.operator)) { return expandAssignStmt(stmt, ctx); }
			}
			if (d.expr.kind == NodeKind.UpdateExpr) {
				const ud = d.expr.data as UpdateExprData;
				const pre: Node[] = [];
				ud.updateArg = hoistTargetCalls(ud.updateArg, pre, ctx);
				if (ctx.jsBackend && needsIntegerUpdateRewrite(ud)) { ud.updateArg = hoistAssignTargetEffects(ud.updateArg, pre, ctx, []); }
				if (pre.length == 0) return [stmt];
				pre.push(stmt);
				return pre;
			}
		},
		NodeKind.ExportDecl => {
			const decl = (stmt.data as ExportDeclData).exportedDecl;
			if (!ctx.jsBackend && decl != null && decl.kind == NodeKind.VariableDecl && !decl.flags.has(NodeFlag.StaticStorage)) {
				const d = decl.data as VariableDeclData;
				const pre: Node[] = [];
				d.initializer = hoistNestedRaisingCalls(d.initializer, pre, ctx);
				pre.push(stmt);
				return pre;
			}
		},
		NodeKind.WhileStmt => { return expandWhileCond(stmt, ctx); },
		NodeKind.DoWhileStmt => { return expandDoWhileCond(stmt, ctx); },
		NodeKind.IfStmt => { return expandIfCond(stmt, ctx); },
		NodeKind.SwitchStmt => { return expandSwitchDisc(stmt, ctx); },
		_ => {},
	};
	const hoisted: Node[] = [];
	const value = stmt.kind == NodeKind.ExprStmt || stmt.kind == NodeKind.ReturnStmt || stmt.kind == NodeKind.ThrowStmt
		|| (stmt.kind == NodeKind.VariableDecl && !stmt.flags.has(NodeFlag.StaticStorage));
	mapChildren(stmt, (child: Node): Node => value ? hoistNestedRaisingCalls(child, hoisted, ctx) : hoistTernaries(child, hoisted, ctx));
	if (hoisted.length > 0) {
		hoisted.push(stmt);
		return hoisted;
	}
	return [stmt];
}

// const x = cond ? a : b  →  <cond pre>; let x; if (cond) { x = a; } else { x = b; }
function lowerTernaryInVar(stmt: Node, ctx: TransformContext): Node[] {
	const vd = stmt.data as VariableDeclData;
	const cd = vd.initializer.data as ConditionalExprData;
	const loc = stmt.location;
	if (stmt.resolvedSym == null) {
		if (stmt.nodeType == null) return [stmt];
		throw new Error(`internal: ternary initializer of '${vd.declName}' reached lowering without its symbol`);
	}
	const result: Node[] = [];
	cd.ternaryCondition = hoistRaisingCalls(cd.ternaryCondition, result, ctx);
	let tempType = stmt.nodeType;
	if (tempType == null) tempType = vd.initializer.nodeType;
	if (tempType == null && stmt.resolvedSym != null) tempType = stmt.resolvedSym.symbolType;
	const initial = resultPlaceholder(tempType, loc);
	const letDecl = makeVarDecl(vd.declName, initial, DeclKind.Let, loc);
	letDecl.resolvedSym = stmt.resolvedSym;
	takeOverDecl(ctx, letDecl, stmt.resolvedSym);
	letDecl.nodeType = tempType;
	result.push(letDecl);
	const declared = stmt.resolvedSym;
	const armTarget = (): Node => makeTypedIdentResolved(declared, null, loc);
	const thenStmts = armStatements(armTarget, cd.ternaryConsequent, tempType, loc, result, ctx);
	const elseStmts = armStatements(armTarget, cd.ternaryAlternate, tempType, loc, result, ctx);
	result.push(makeIf(cd.ternaryCondition, makeBlock(thenStmts, loc), makeBlock(elseStmts, loc), loc));
	return result;
}

// return cond ? a : b  →  <cond pre>; if (cond) { return a; } else { return b; }
export function lowerTernaryInReturn(stmt: Node, ctx: TransformContext): Node[] {
	const rd = stmt.data as ReturnStmtData;
	const cd = rd.argument.data as ConditionalExprData;
	const loc = stmt.location;
	const result: Node[] = [];
	cd.ternaryCondition = hoistRaisingCalls(cd.ternaryCondition, result, ctx);
	const thenStmt = (cd.ternaryConsequent.nodeType != null && cd.ternaryConsequent.nodeType.kind == TypeKind.Never)
		? makeExprStmt(cd.ternaryConsequent, loc)
		: makeReturn(cd.ternaryConsequent, loc);
	const elseStmt = (cd.ternaryAlternate.nodeType != null && cd.ternaryAlternate.nodeType.kind == TypeKind.Never)
		? makeExprStmt(cd.ternaryAlternate, loc)
		: makeReturn(cd.ternaryAlternate, loc);
	result.push(makeIf(cd.ternaryCondition, makeBlock([thenStmt], loc), makeBlock([elseStmt], loc), loc));
	return result;
}

// while (COND) re-evaluates COND every iteration, so a preceding hoist is
// wrong. Same lowering as callHoist expandWhile (b3a):
//   while (t ? a : b) { BODY } → while (true) { <hoisted>; if (!c) break; BODY }
function expandWhileCond(stmt: Node, ctx: TransformContext): Node[] {
	const wd = stmt.data as WhileStmtData;
	const pre: Node[] = [];
	const cond = hoistRaisingCalls(wd.whileCondition, pre, ctx);
	if (pre.length == 0) return [stmt];
	moveWhileTestIntoBody(stmt, pre, cond);
	return [stmt];
}

function expandLogicalAssign(stmt: Node, ctx: TransformContext): Node[] {
	const out: Node[] = [];
	for (const piece of lowerLogicalAssign(stmt, ctx)) {
		if (piece.kind == NodeKind.IfStmt) {
			out.push(piece);
		} else {
			for (const expanded of expandConditionalStmt(piece, ctx)) out.push(expanded);
		}
	}
	return out;
}

// Assignment statement: TS evaluates the target reference BEFORE the RHS.
// When the RHS lowers to statements, the target's effectful parts must hoist
// FIRST or they would run after the RHS machinery (corpus 217).
function expandAssignStmt(stmt: Node, ctx: TransformContext): Node[] {
	const d = stmt.data as ExprStmtData;
	const bd = d.expr.data as BinaryExprData;
	const pre: Node[] = [];
	const guardedWrite = bd.operator == "=" && tdzFlagOf(bd.left, ctx) != null;
	if (!guardedWrite) bd.left = hoistTargetCalls(bd.left, pre, ctx);
	const rhsPre: Node[] = [];
	bd.right = bd.operator == "=" || ctx.jsBackend ? hoistNestedRaisingCalls(bd.right, rhsPre, ctx) : hoistRaisingCalls(bd.right, rhsPre, ctx);
	let rhsCalls = holdsCall(bd.right);
	for (const s of rhsPre) { if (holdsCall(s)) rhsCalls = true; }
	const writes: Symbol[] = [];
	for (const s of rhsPre) { collectWrites(s, writes); }
	collectWrites(bd.right, writes);
	if (rhsCalls) collectCalleeWritable(bd.left, writes);
	const readFirst = compoundReadsTargetFirst(bd, rhsPre, writes, ctx);
	const callRebinds = rhsCalls && (holdsCall(bd.left) || readsAnyOf(bd.left, writes));
	if (rhsPre.length > 0 || readFirst || callRebinds) bd.left = hoistAssignTargetEffects(bd.left, pre, ctx, writes);
	if (readFirst) readCompoundTarget(bd, pre, ctx, stmt.location);
	for (const s of rhsPre) { pre.push(s); }
	if (guardedWrite) guardWrite(bd, pre, ctx);
	if (pre.length == 0) return [stmt];
	pre.push(stmt);
	return pre;
}

function compoundReadsTargetFirst(bd: BinaryExprData, rhsPre: Node[], writes: Symbol[], ctx: TransformContext): boolean {
	if (ctx.jsBackend || bd.operator == "=") return false;
	if (bd.operator == "+=" && isStringLike(bd.left.nodeType)) return true;
	if (!isNumeric(bd.left.nodeType)) return false;
	if (readsAnyOf(bd.left, writes) || holdsCall(bd.right)) return true;
	for (const s of rhsPre) {
		if (holdsCall(s)) return true;
	}
	return false;
}

function isBitwiseCompound(op: string): boolean {
	return op == "&=" || op == "|=" || op == "^=" || op == "<<=" || op == ">>=" || op == ">>>=";
}

function readCompoundTarget(bd: BinaryExprData, pre: Node[], ctx: TransformContext, loc: SourceLocation): void {
	const read = cloneTargetIfPure(bd.left);
	if (read == null) throw new Error(`internal: compound target ${bd.left.kind} is not a re-readable place`);
	const sym = freshOwnedSym(ctx, "ord", bd.left.nodeType);
	const decl = makeVarDecl(sym.name, read, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	decl.nodeType = bd.left.nodeType;
	pre.push(decl);
	const op = bd.operator.slice(0, bd.operator.length - 1);
	const target = bd.left.nodeType!;
	if (isStringLike(target)) {
		const concat = makeCall(compilerProcRef(ctx, "msStringConcat", loc), [makeIdentResolved(sym, loc), bd.right], loc);
		concat.nodeType = target;
		bd.right = concat;
	} else if (isBitwiseCompound(bd.operator) && !isIntegerType(target)) {
		const bits = makeBinary(makeHiddenStdConv(makeIdentResolved(sym, loc), int32Type(), loc), op, bd.right, loc);
		bits.nodeType = op == ">>>" ? createPrimitive(TypeKind.Uint32) : int32Type();
		bd.right = makeHiddenStdConv(bits, target, loc);
	} else {
		bd.right = makeBinary(makeIdentResolved(sym, loc), op, bd.right, loc);
	}
	bd.operator = "=";
}

// Hoist the effectful parts of an assignment TARGET into preceding temps.
// Lvalue paths (ident, member/index chains over them) must stay paths — a
// temp would copy a struct and the store would hit the copy — so only
// rvalue-producing parts are hoisted: index expressions, and Call/New in
// object position (their result is a reference; temping preserves identity).
function hoistAssignTargetEffects(target: Node, pre: Node[], ctx: TransformContext, writes: Symbol[]): Node {
	if (target == null) return target;
	if (target.kind == NodeKind.ArrayAccess) {
		const ad = target.data as ArrayAccessData;
		ad.array = hoistAssignTargetEffects(ad.array, pre, ctx, writes);
		ad.index = hoistRvalueToTemp(ad.index, pre, ctx, writes);
		return target;
	}
	if (target.kind == NodeKind.MemberExpr) {
		const md = target.data as MemberExprData;
		md.object = hoistTargetObject(md.object, pre, ctx, writes);
		return target;
	}
	if (target.kind == NodeKind.HiddenDeref || target.kind == NodeKind.HiddenAddr) {
		const hd = target.data as HiddenDerefData;
		hd.expr = target.kind == NodeKind.HiddenDeref ? hoistTargetObject(hd.expr, pre, ctx, writes) : hoistAssignTargetEffects(hd.expr, pre, ctx, writes);
		return target;
	}
	if (target.kind == NodeKind.CallExpr || target.kind == NodeKind.NewExpr) {
		return hoistRvalueToTemp(target, pre, ctx, writes);
	}
	return target;
}

function hoistTargetObject(object: Node, pre: Node[], ctx: TransformContext, writes: Symbol[]): Node {
	return object.kind == NodeKind.Identifier && !isValueLayoutType(object.nodeType) && readsAnyOf(object, writes)
		? hoistRvalueToTemp(object, pre, ctx, writes)
		: hoistAssignTargetEffects(object, pre, ctx, writes);
}

function collectCalleeWritable(n: Node, writes: Symbol[]): void {
	if (n == null || isFuncBoundary(n)) return;
	if (n.kind == NodeKind.Identifier && n.resolvedSym != null && n.resolvedSym.symFlags.has(SymbolFlag.Mutable)
		&& (n.resolvedSym.symFlags.has(SymbolFlag.Global) || n.resolvedSym.symFlags.has(SymbolFlag.Static))) writes.push(n.resolvedSym);
	forEachChild(n, (c: Node): void => collectCalleeWritable(c, writes));
}

function hoistRvalueToTemp(expr: Node, pre: Node[], ctx: TransformContext, writes: Symbol[]): Node {
	if (isLiteral(expr)) return expr;
	const aliased = expr.kind == NodeKind.Identifier && readsAnyOf(expr, writes);
	if (expr.kind == NodeKind.Identifier && !aliased) return expr;
	const loc = expr.location;
	const sym = aliased ? freshOwnedSym(ctx, "lhs", expr.nodeType) : freshTempSym(ctx, "lhs", expr.nodeType);
	const decl = makeVarDecl(sym.name, expr, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	if (expr.nodeType != null) { decl.nodeType = expr.nodeType; }
	pre.push(decl);
	return makeIdentResolved(sym, loc);
}

// do { BODY } while (COND) re-evaluates COND after each iteration, so the
// hoisted statements must run at the END of the body:
//   do { BODY } while (t ? a : b) → do { BODY; <hoisted>; if (!c) break; } while (true)
function expandDoWhileCond(stmt: Node, ctx: TransformContext): Node[] {
	const wd = stmt.data as DoWhileStmtData;
	if (wd.dwSwitchWrapper) return [stmt];
	const pre: Node[] = [];
	const cond = hoistRaisingCalls(wd.doCondition, pre, ctx);
	if (pre.length == 0) return [stmt];
	moveDoWhileTestIntoBody(stmt, pre, cond, ctx);
	return [stmt];
}

function expandIfCond(stmt: Node, ctx: TransformContext): Node[] {
	const d = stmt.data as IfStmtData;
	wrapElseIfWhen(d, (alt: Node): boolean => condLowersToStatements(ctx, (alt.data as IfStmtData).condition));
	const pre: Node[] = [];
	d.condition = hoistRaisingCalls(d.condition, pre, ctx);
	if (pre.length == 0) return [stmt];
	pre.push(stmt);
	return pre;
}

function expandSwitchDisc(stmt: Node, ctx: TransformContext): Node[] {
	const d = stmt.data as SwitchStmtData;
	const pre: Node[] = [];
	d.switchDisc = hoistRaisingCalls(d.switchDisc, pre, ctx);
	if (pre.length == 0) return [stmt];
	pre.push(stmt);
	return pre;
}

function condLowersVerdict(ctx: TransformContext, n: Node): Visit {
	if (isFuncBoundary(n)) return Visit.Skip;
	if (tdzFlagOf(n, ctx) != null) return Visit.Hit;
	if (n.kind == NodeKind.ConditionalExpr || n.kind == NodeKind.UpdateExpr || callMayRaiseValue(ctx.checkerCtx.dispatchRegistry, n)
		|| n.kind == NodeKind.ArrayLiteral || n.kind == NodeKind.ObjectLiteral) return Visit.Hit;
	if (n.kind == NodeKind.BinaryExpr) {
		const op = (n.data as BinaryExprData).operator;
		if (op == "&&" || op == "||") return Visit.Hit;
	}
	return Visit.Descend;
}

function condLowersToStatements(ctx: TransformContext, n: Node): boolean {
	return anyDescendant(n, (c: Node): Visit => condLowersVerdict(ctx, c));
}

// ===== Entry Point =====

function freshConditionalRun(written: SymSet | null): ConditionalRun {
	return { functionDepth: 0, tdzGuards: new HashSet<Node>(), movePathAccesses: new HashSet<Node>(), argDepth: 0, callsToStatements: 0, writtenLocals: written };
}

// The run stays on the context when it ends: guardedLower and tailCallLower call these helpers outside a run and see what it left.
function conditionalRun(ctx: TransformContext): ConditionalRun {
	if (ctx.conditional == null) ctx.conditional = freshConditionalRun(null);
	return ctx.conditional!;
}

function writtenLocalsIn(ctx: TransformContext): SymSet | null {
	return conditionalRun(ctx).writtenLocals;
}

// The indexed accesses on the path a move empties: that path names a location, so a temp holding
// the array handle would make the reset land on the handle's array instead of the element path.
function markMovePath(path: Node, ctx: TransformContext): void {
	let cur = path;
	while (cur != null) {
		if (cur.kind == NodeKind.ArrayAccess) {
			conditionalRun(ctx).movePathAccesses.add(cur);
			cur = (cur.data as ArrayAccessData).array;
		} else if (cur.kind == NodeKind.MemberExpr) {
			cur = (cur.data as MemberExprData).object;
		} else if (cur.kind == NodeKind.HiddenDeref || cur.kind == NodeKind.HiddenAddr) {
			cur = (cur.data as HiddenDerefData).expr;
		} else {
			return;
		}
	}
}

function tdzFlagOf(n: Node, ctx: TransformContext): Symbol | null {
	const read = conditionalRun(ctx).functionDepth == 0 ? null : moduleBindingRead(n);
	return read == null ? null : ctx.tdzFlags.get(tdzBindingOf(read));
}

function pushTdzGuard(binding: Node, flag: Symbol, hoisted: Node[], ctx: TransformContext): void {
	const loc = binding.location;
	const fail = declaredCompilerProc(ctx.checkerCtx, "msModuleBindingUninitialized");
	if (fail == null) {
		reportTransformError(ctx, "internal: std declares no msModuleBindingUninitialized to guard a module binding read before its declaration", loc);
		return;
	}
	const call = makeCallResolved(makeIdentResolved(fail, loc), [makeString(tdzBindingOf(moduleBindingRead(binding)!).name, loc)], fail, loc);
	const guard = makeIf(makeUnary("!", makeIdentResolved(flag, loc), loc), makeBlock([makeExprStmt(call, loc)], loc), null as unknown as Node, loc);
	conditionalRun(ctx).tdzGuards.add(guard);
	hoisted.push(guard);
}

// A write to a module binding throws after its value is evaluated (ECMAScript PutValue).
function guardWrite(bd: BinaryExprData, hoisted: Node[], ctx: TransformContext): void {
	const flag = tdzFlagOf(bd.left, ctx);
	if (flag == null) return;
	if (hasEffect(bd.right)) bd.right = bindToStatement(bd.right, "tdz", hoisted, ctx);
	pushTdzGuard(bd.left, flag, hoisted, ctx);
}

export function lowerConditionalExpr(program: Node, ctx: TransformContext): Node {
	const run = freshConditionalRun(writtenLocalsOf(program));
	ctx.conditional = run;
	try {
		walkExpandBlocksHooked(
			program,
			expandConditionalStmt,
			ctx,
			(fn: Node): void => { run.functionDepth += 1; },
			(fn: Node): void => { run.functionDepth -= 1; },
		);
	} finally {
		run.writtenLocals = null;
	}
	return program;
}

// ===== Tests =====
test "ternary in stmt becomes if" { assert firstStmtKindAfter("a ? b : c;", lowerConditionalExpr) == NodeKind.IfStmt; }

test "non-ternary ExprStmt unchanged" { assert firstStmtKindAfter("f();", lowerConditionalExpr) == NodeKind.ExprStmt; }

function checkedFnBodyCount(input: string): int32 {
	const pr = parseInput(input);
	if (!pr.ok) return -1;
	const cc = checkProgram(pr.value);
	const stmts = getStmts(lowerConditionalExpr(pr.value, createTransformContextWithChecker(cc)));
	if (stmts.length == 0 || stmts[0].kind != NodeKind.FunctionDecl) return -1;
	return ((stmts[0].data as FunctionDeclData).fnBody.data as BlockStmtData).statements.length;
}

test "pure var-init ternary lowers to let + if" { assert checkedFnBodyCount("function pick(a: boolean, b: number, c: number): number { const x = a ? b : c; return x; }") == 3; }

test "an unchecked ternary initializer is left as written" { assert stmtCountAfter("const x = a ? b : c;", lowerConditionalExpr) == 1; }

test "call-arg ternary hoisted" { assert stmtCountAfter("f(a ? b : c);", lowerConditionalExpr) == 3; }

test "concat-operand ternary hoisted" { assert stmtCountAfter("g(s + (a ? b : c));", lowerConditionalExpr) == 3; }

test "if-condition ternary hoisted" { assert stmtCountAfter("if (a ? b : c) {}", lowerConditionalExpr) == 3; }

test "short-circuit lowers to guarded branches" { assert stmtCountAfter("const x = a && b;", lowerConditionalExpr) == 4; }

test "short-circuit RHS ternary re-lowers inside its branch" { assert stmtCountAfter("const x = a && (b ? c : d);", lowerConditionalExpr) == 4; }

test "short-circuit LHS ternary hoisted before the guard" { assert stmtCountAfter("const x = (a ? b : c) && d;", lowerConditionalExpr) == 6; }

test "do-while condition ternary lowers into body end" { assert firstStmtKindAfter("do { f(); } while (a ? b : c);", lowerConditionalExpr) == NodeKind.DoWhileStmt; }

test "while-condition ternary lowers into body" { assert firstStmtKindAfter("while (a ? b : c) { f(); }", lowerConditionalExpr) == NodeKind.WhileStmt; }

test "while unchanged" { assert firstStmtKindAfter("while (true) {}", lowerConditionalExpr) == NodeKind.WhileStmt; }

test "stmt count preserved" { assert stmtCountAfter("let a = 1; let b = 2;", lowerConditionalExpr) == 2; }

test "binary expr unchanged" { assert firstExprKindAfter("x + y;", lowerConditionalExpr) == NodeKind.BinaryExpr; }

test "left call sibling of a hoisted ternary is captured first" { assert stmtCountAfter("f(a(), b ? c : d);", lowerConditionalExpr) == 4; }

test "pure left sibling of a hoisted ternary stays inline" { assert stmtCountAfter("f(x, b ? c : d);", lowerConditionalExpr) == 3; }

test "value-position update lowers to a temp and a step" { assert stmtCountAfter("f(i++);", lowerConditionalExpr) == 3; }

test "statement update stays a statement" { assert stmtCountAfter("i++;", lowerConditionalExpr) == 1; }
