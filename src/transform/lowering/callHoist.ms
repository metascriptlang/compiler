// Call Hoist — hoist a fresh RC-returning call out of a non-RC-consuming
// position into its own statement, so the analyzer's normal scope-exit cleanup
// destroys it.
//
// Problem: `const has = provide(path).ok` where provide returns a heap
// Result<string,string> but `has` is a bool. The analyzer's processVarDecl
// early-returns when the bound variable's type needs no cleanup, so the fresh
// Result is never walked, never registered for destroy, and leaks once per
// evaluation.
//
// Fix (statement-level hoist; MetaScript has no statement-list expression node):
//
//   const has = provide(path).ok;
//     →
//   const $hoist_N = provide(path);   // fresh RC value bound to a temp
//   const has = $hoist_N.ok;          // non-RC read off the temp
//
// The analyzer then sees an ordinary `const $hoist = call()` and cleans it via
// the well-trodden SINK-on-VariableDecl path at its canonical statement-walk
// position. This deliberately does NOT touch the analyzer (a prior fix that
// re-drove the analyzer's capture machinery from the binding-RHS expression
// position caused over-free) and does NOT wrap the pair in a BlockStmt (that
// would scope the binding away from following statements).
//
// Mirrors resultDesugar.ms: same walkExpandBlocks statement-list-level splice
// (NOT walkNode, NOT makeBlock) so the hoisted temp lands as a flat peer
// sibling in the parent scope.
//
// Positions covered (each evaluated once, unconditionally, when control
// reaches the statement → a preceding hoist is correct):
//   - VariableDecl initializer:  const has = f().ok        (b1)
//   - assignment RHS:            has = f().ok              (b1)
//   - if-condition:              if (f().ok) { ... }       (b2)
// Plus the LOOP condition, which re-evaluates every iteration so a *preceding*
// hoist is wrong — lowered to a top-of-body hoist + break instead (b3a):
//   while (f().ok) { BODY }
//     →  while (true) { const $t = f(); if (!($t.ok)) break; BODY }
//
// Short-circuit operands in an if / while condition (`if (a && f().ok)`) are
// handled too (b3b): f() there runs only sometimes, so instead of an eager hoist
// the condition is lowered to a flag + nested-if that preserves short-circuit
// — see lowerShortCircuit. A fresh call inside a
// ternary branch is still left untouched (a flag rewrite can't express it), and
// short-circuit in a VariableDecl/assignment initializer is left to the analyzer.

import { Node, NodeKind, DeclKind, Symbol, SourceLocation, VariableDeclData, BinaryExprData, ExprStmtData, IfStmtData, WhileStmtData, DoWhileStmtData, CallExprData, ConditionalExprData, Type, TypeKind } from "../../ast/node";
import { isResult, isAwaitable, noneType, booleanType, isBoolType, isViewType, isPrimitiveKind, isStructType, skipModifier } from "../../checker/types";
import { TransformContext, freshTempSym } from "../context";
import { walkExpandBlocks, replaceInExpr, containsConditionalEval } from "../walker";
import { liftArmTemps } from "./armTemps";
import { moveWhileTestIntoBody, moveDoWhileTestIntoBody, wrapElseIfWhen } from "./jumpRetarget";
import { makeVarDecl, makeIdentResolved, makeIf, makeBlock, makeUnary, makeBool, makeBinary, makeAssign, makeExprStmt, makeDefaultValue } from "../util";

// A boolean condition lowered to: run `pre` statements (unconditionally, in order),
// then test `expr` (a pure boolean with no fresh RC call left in a conditional spot).
interface CondLower { pre: Node[]; expr: Node; }

// Owned-heap types whose fresh-call result needs scope-exit cleanup. Mirrors the
// owned set in analyzer/classify.ms classifyType WITHOUT importing it — transform
// (Phase 3) must not depend on the analyzer (Phase 4). Conservative: only the
// unambiguous owned-heap kinds. Ptr (borrow) and Struct (value type) are excluded.
function isRcReturning(t: Type | null): boolean {
	if (t == null) return false;
	// Awaitables (Promise<T> from async / spawn / actor CALL) are managed by the
	// await / spawn / actor lowering, NOT by plain scope-exit destroy. Hoisting an
	// awaited call out of its `await` breaks that machinery (PARALOCK). Never hoist.
	if (isAwaitable(t)) return false;
	// Owned-heap return types. A call's RC return is made owned for the caller at
	// the return site (Ref returns are increfed, String/Array deep-copied via
	// needsReturnIncref / passCopyToSink), so capturing the result in a temp and
	// destroying it at scope exit is balanced even for "borrow accessor" returns
	// like `current(state)` — verified safe natively (no over-free, container
	// intact). Result is the always-fresh subset. Awaitables excluded above. The
	// ONE hazard is NOT the type but the POSITION: a call inside a short-circuit
	// operand or ternary branch must not be hoisted eagerly — handled by the
	// conditional-eval skip in expandStmt, not here.
	if (isResult(t)) return true;
	return match (t.kind) {
		TypeKind.String | TypeKind.Array | TypeKind.SizedArray | TypeKind.Ref | TypeKind.Function => true,
		_ => false,
	};
}

// Hoist every fresh RC-returning Call/New out of an expression tree into preceding
// statements (bottom-up: innermost calls declared first), replacing each with a
// reference to its temp. Returns the rewritten expression.
function hoistFreshRcCalls(expr: Node, hoisted: Node[], ctx: TransformContext): Node {
	return replaceInExpr(expr, (node: Node): Node => {
		if (node.kind != NodeKind.CallExpr && node.kind != NodeKind.NewExpr) return node;
		if (!isRcReturning(node.nodeType)) return node;
		const ty = node.nodeType != null ? node.nodeType : noneType();
		const loc = node.location;
		const sym = freshTempSym(ctx, "hoist", ty);
		const decl = makeVarDecl(sym.name, node, DeclKind.Const, loc);
		decl.resolvedSym = sym;
		decl.nodeType = ty;
		hoisted.push(decl);
		const ref = makeIdentResolved(sym, loc);
		ref.nodeType = ty;
		return ref;
	});
}

// Hoist a once-evaluated expression's fresh RC calls into preceding statements.
function plainHoist(expr: Node, ctx: TransformContext): CondLower {
	const pre: Node[] = [];
	const rewritten = hoistFreshRcCalls(expr, pre, ctx);
	return { pre, expr: rewritten };
}

// True if the expression tree contains a fresh RC-returning Call/New anywhere.
function containsFreshRcCall(expr: Node): boolean {
	let found = false;
	replaceInExpr(expr, (node: Node): Node => {
		if ((node.kind == NodeKind.CallExpr || node.kind == NodeKind.NewExpr) && isRcReturning(node.nodeType)) {
			found = true;
		}
		return node;
	});
	return found;
}

// True if an `else if` chain (the alternate of an IfStmt) holds a fresh RC call in
// any of its conditions. An `else if` is the `.alternate` of its parent IfStmt, not
// a statement-list entry, so expandStmt never reaches it directly — this drives the
// block-wrap in the IfStmt branch that brings it under the walker.
function altChainHasFreshCond(node: Node): boolean {
	if (node == null || node.kind != NodeKind.IfStmt) return false;
	const d = node.data as IfStmtData;
	if (containsFreshRcCall(d.condition)) return true;
	return altChainHasFreshCond(d.alternate);
}

// A block that runs `lowered.pre` then assigns `lowered.expr` to `sym` (typed `ty`).
// Shared by the short-circuit flag branch and the ternary result branches. A ternary
// branch is a scope, so the analyzer destroys the fresh temps of `lowered.pre` at its
// exit; the flag branch shares the scope of its statement (`thenSharesScope`), which
// destroys them at its own exit, as an operand of `&&` or `||` belongs to no branch.
function assignBlock(sym: Symbol, ty: Type, lowered: CondLower, loc: SourceLocation): Node {
	const stmts: Node[] = [];
	for (const s of lowered.pre) { stmts.push(s); }
	if (lowered.expr.nodeType != null && lowered.expr.nodeType.kind == TypeKind.Never) {
		stmts.push(makeExprStmt(lowered.expr, loc));
		return makeBlock(stmts, loc);
	}
	const lhs = makeIdentResolved(sym, loc);
	lhs.nodeType = ty;
	stmts.push(makeExprStmt(makeAssign(lhs, lowered.expr, loc), loc));
	return makeBlock(stmts, loc);
}

// The flag holds a truth value, and an operand of another type reaches it through `!`, as on a
// test: only the Raiser lowering leaves a string or a number a test operand.
function asTruth(operand: Node, loc: SourceLocation): Node {
	if (operand.nodeType != null && isBoolType(operand.nodeType)) return operand;
	return makeUnary("!", makeUnary("!", operand, loc), loc);
}

// Lower a boolean condition that contains a fresh RC call in a SHORT-CIRCUIT
// operand (`a && f().ok`, `a || f().ok`) into preceding statements + a pure flag,
// preserving short-circuit evaluation. MetaScript has no statement-list expression
// node, so the flag + if is emitted as real statements.
//
//   a && f().ok   →   let $flag = false; if (a) { const $t = f(); $flag = $t.ok; }   test $flag
//   a || f().ok   →   let $flag = true;  if (!(a)) { const $t = f(); $flag = $t.ok; } test $flag
//
// The fresh `$t` is assigned only when the call actually ran and destroyed at the exit
// of the scope that holds the statement. Ternary operands are handled by lowerTernary; a fresh call buried inside a
// non-short-circuit/non-ternary leaf (e.g. `(c ? f() : g()).ok`) returns null (caller
// leaves the statement untouched).
function lowerShortCircuit(cond: Node, ctx: TransformContext, scope: Node[] | null = null): CondLower | null {
	if (cond.kind == NodeKind.BinaryExpr) {
		const bd = cond.data as BinaryExprData;
		if (bd.operator == "&&" || bd.operator == "||") {
			const left = lowerShortCircuit(bd.left, ctx);
			if (left == null) return null;
			const loc = cond.location;
			// RHS has no fresh call → keep it inline; C's `&&`/`||` short-circuits it.
			if (!containsFreshRcCall(bd.right)) {
				return { pre: left.pre, expr: makeBinary(left.expr, bd.operator, bd.right, loc) };
			}
			// RHS has a fresh call → evaluate it only on the branch that reaches it.
			const right = lowerShortCircuit(bd.right, ctx);
			if (right == null) return null;
			const isAnd = bd.operator == "&&";
			const flagSym = freshTempSym(ctx, "sc", booleanType());
			const pre: Node[] = [];
			for (const s of left.pre) { pre.push(s); }
			const flagDecl = makeVarDecl(flagSym.name, makeBool(!isAnd, loc), DeclKind.Let, loc);
			flagDecl.resolvedSym = flagSym;
			flagDecl.nodeType = booleanType();
			pre.push(flagDecl);
			const guard = isAnd ? left.expr : makeUnary("!", left.expr, loc);
			const flagged: CondLower = { pre: right.pre, expr: asTruth(right.expr, loc) };
			const guarded = makeIf(guard, assignBlock(flagSym, booleanType(), flagged, loc), null, loc);
			(guarded.data as IfStmtData).thenSharesScope = true;
			pre.push(guarded);
			const flagRef = makeIdentResolved(flagSym, loc);
			flagRef.nodeType = booleanType();
			return { pre, expr: flagRef };
		}
	}
	if (cond.kind == NodeKind.ConditionalExpr) return lowerTernary(cond, ctx, scope);
	// Leaf (no top-level short-circuit or ternary). A nested ternary with a fresh call
	// (e.g. `(c ? f() : g()).ok`) can't be plain-hoisted without eager-evaluating both
	// branches — bail.
	if (containsConditionalEval(cond)) return null;
	const leaf = plainHoist(cond, ctx);
	if (scope != null) leaf.pre = liftArmTemps(leaf.pre, scope);
	return leaf;
}

// Lower a ternary whose branches may hold conditionally-evaluated fresh calls into a
// result temp + if/else, so each branch's fresh value gets its own scope (destroyed only
// when that branch runs). The condition is always evaluated; its own fresh calls hoist
// ahead. `$r` is non-RC here — the only callers are non-RC bindings and boolean
// conditions, so a default-init temp + branch assignment is sound. Returns null if a
// sub-part can't be lowered (deeper ternary) or the result type is RC (defensive).
function lowerTernary(cond: Node, ctx: TransformContext, scope: Node[] | null = null): CondLower | null {
	const cd = cond.data as ConditionalExprData;
	const loc = cond.location;
	const ty = cond.nodeType != null ? cond.nodeType : booleanType();
	if (isRcReturning(ty)) return null;
	const condL = lowerShortCircuit(cd.ternaryCondition, ctx);
	if (condL == null) return null;
	const lifted: Node[] = [];
	const armScope = scope != null ? scope : (isViewType(ty) ? lifted : null);
	const thenL = lowerShortCircuit(cd.ternaryConsequent, ctx, armScope);
	if (thenL == null) return null;
	const elseL = lowerShortCircuit(cd.ternaryAlternate, ctx, armScope);
	if (elseL == null) return null;
	const resSym = freshTempSym(ctx, "tern", ty);
	const decl = makeVarDecl(resSym.name, makeDefaultValue(ty, loc), DeclKind.Let, loc);
	decl.resolvedSym = resSym;
	decl.nodeType = ty;
	const pre: Node[] = [];
	for (const s of condL.pre) { pre.push(s); }
	for (const s of lifted) { pre.push(s); }
	pre.push(decl);
	pre.push(makeIf(condL.expr, assignBlock(resSym, ty, thenL, loc), assignBlock(resSym, ty, elseL, loc), loc));
	const resRef = makeIdentResolved(resSym, loc);
	resRef.nodeType = ty;
	return { pre, expr: resRef };
}

// True when lowerShortCircuit will return non-null for `cond`. Lowering rewrites the
// tree as it goes (plainHoist swaps each fresh call for its temp), so a bail after a
// sibling operand was already rewritten leaves a reference to a temp nobody declares.
// Asked before the first rewrite, the bail leaves the statement untouched.
function canLowerShortCircuit(cond: Node): boolean {
	if (cond.kind == NodeKind.BinaryExpr) {
		const bd = cond.data as BinaryExprData;
		if (bd.operator == "&&" || bd.operator == "||") {
			if (!canLowerShortCircuit(bd.left)) return false;
			return !containsFreshRcCall(bd.right) || canLowerShortCircuit(bd.right);
		}
	}
	if (cond.kind == NodeKind.ConditionalExpr) {
		const cd = cond.data as ConditionalExprData;
		if (cond.nodeType != null && isRcReturning(cond.nodeType)) return false;
		return canLowerShortCircuit(cd.ternaryCondition) && canLowerShortCircuit(cd.ternaryConsequent) && canLowerShortCircuit(cd.ternaryAlternate);
	}
	return !containsConditionalEval(cond);
}

// Lower a boolean condition for a once-or-per-iteration test position (if / while).
// Returns null when there is nothing to do (no fresh RC call) or the condition can't
// be safely lowered (fresh call inside a ternary branch).
function lowerBoolCond(cond: Node, ctx: TransformContext): CondLower | null {
	if (!containsFreshRcCall(cond)) return null;
	// No conditional-eval → every fresh call runs unconditionally → plain preceding hoist.
	if (!containsConditionalEval(cond)) return plainHoist(cond, ctx);
	// Short-circuit operand carries the fresh call → flag/nested-if lowering.
	if (!canLowerShortCircuit(cond)) return null;
	return lowerShortCircuit(cond, ctx);
}

// `const x = f().ok` — once-evaluated initializer of a non-RC binding. Routed through
// lowerBoolCond: plain hoist for `f().ok`, flag for short-circuit `a && f().ok`, ternary
// →if/else for `c ? f().ok : g().ok`. The analyzer then SINKs the hoisted temps. Skipped
// when the binding's own type is RC (the analyzer already SINKs it).
function expandVarDecl(stmt: Node, ctx: TransformContext): Node[] {
	const d = stmt.data as VariableDeclData;
	if (d.initializer == null || isRcReturning(stmt.nodeType)) return [stmt];
	// Plain once-eval fresh calls are captured by the analyzer (processVarDecl Normal-walk +
	// processNode wrapper recursion). callHoist only keeps the conditional-eval cases.
	if (!containsConditionalEval(d.initializer)) return [stmt];
	const lowered = lowerBoolCond(d.initializer, ctx);
	if (lowered == null) return [stmt];
	d.initializer = lowered.expr;
	lowered.pre.push(stmt);
	return lowered.pre;
}

// `x = f().ok` — only a plain non-RC identifier LHS is hoisted; RC-typed and member/index
// LHS (`obj.f =`, `arr[i] =`) are left to the analyzer's own reassignment path.
function expandAssign(stmt: Node, ctx: TransformContext): Node[] {
	const ed = stmt.data as ExprStmtData;
	if (ed.expr == null || ed.expr.kind != NodeKind.BinaryExpr) return [stmt];
	const bd = ed.expr.data as BinaryExprData;
	if (bd.operator != "=" || bd.left.kind != NodeKind.Identifier || isRcReturning(bd.left.nodeType)) return [stmt];
	// Plain once-eval fresh calls in the RHS are captured by the analyzer. callHoist only keeps
	// the conditional-eval cases.
	if (!containsConditionalEval(bd.right)) return [stmt];
	const lowered = lowerBoolCond(bd.right, ctx);
	if (lowered == null) return [stmt];
	bd.right = lowered.expr;
	lowered.pre.push(stmt);
	return lowered.pre;
}

// `if (COND)` is evaluated once when control reaches it → fresh RC calls hoist before it
// (plain hoist for `if (f().ok)`, flag/nested-if for short-circuit `if (a && f().ok)`).
function expandIf(stmt: Node, ctx: TransformContext): Node[] {
	const ifd = stmt.data as IfStmtData;
	// `else if (f().ok)` is the `.alternate`, never a statement-list entry, so expandStmt
	// can't reach its condition. Wrap a fresh-cond else-if in a block so the walker
	// descends and lowers the now-listed inner if; deeper else-ifs cascade the same way.
	wrapElseIfWhen(ifd, altChainHasFreshCond);
	// Plain once-eval conditions are captured by the analyzer (processIf walks the condition).
	// callHoist only keeps the conditional-eval (short-circuit) main condition; the wrap above
	// still routes a short-circuit else-if through the walker while a plain one falls to the analyzer.
	if (!containsConditionalEval(ifd.condition)) return [stmt];
	const lowered = lowerBoolCond(ifd.condition, ctx);
	if (lowered == null) return [stmt];
	ifd.condition = lowered.expr;
	lowered.pre.push(stmt);
	return lowered.pre;
}

// `while (COND)` re-evaluates COND every iteration, so a *preceding* hoist is wrong.
// Lower the condition into the top of a `while (true)` body + a break:
//   while (f().ok) { BODY }      → while (true) { const $t = f(); if (!($t.ok)) break; BODY }
//   while (a && f().ok) { BODY } → while (true) { <flag eval>; if (!$flag) break; BODY }
// `continue` in BODY jumps to the while(true) top and re-runs the condition eval, so
// per-iteration semantics hold; the analyzer stores each test's fresh temp over the one
// the last test left (the `if` that ends the test carries `endsLoopTest`).
function expandWhile(stmt: Node, ctx: TransformContext): Node[] {
	const wd = stmt.data as WhileStmtData;
	const lowered = loopCondLowered(wd.whileCondition, ctx);
	if (lowered == null) return [stmt];
	moveWhileTestIntoBody(stmt, lowered.pre, lowered.expr);
	return [stmt];
}

// A loop test the flag lowering cannot split (a counted `||` or `&&` value inside a comparison)
// still moves into the body unchanged: a test in the body is an `if` condition, which the analyzer
// walks, while the test of a loop is never walked and its temps would be written over each iteration.
function loopCondLowered(cond: Node, ctx: TransformContext): CondLower | null {
	const lowered = lowerBoolCond(cond, ctx);
	if (lowered != null) return lowered;
	const holdsFresh = buildsString(cond) || (ctx.raiserBackend && (callsForStorage(cond) || passesStructValue(cond)));
	return holdsFresh ? { pre: [], expr: cond } : null;
}

function callsForStorage(expr: Node): boolean {
	let found = false;
	replaceInExpr(expr, (node: Node): Node => {
		const t = node.nodeType;
		if ((node.kind == NodeKind.CallExpr || node.kind == NodeKind.NewExpr) && t != null
			&& !isPrimitiveKind(t.kind) && !isViewType(t) && !isAwaitable(t)) found = true;
		return node;
	});
	return found;
}

function passesStructValue(expr: Node): boolean {
	let found = false;
	replaceInExpr(expr, (node: Node): Node => {
		if (node.kind != NodeKind.CallExpr) return node;
		for (const arg of (node.data as CallExprData).arguments) {
			const t = skipModifier(arg.nodeType);
			if (t != null && isStructType(t.kind == TypeKind.GenericInstance ? t.typeReturn : t)) found = true;
		}
		return node;
	});
	return found;
}

function buildsString(expr: Node): boolean {
	let found = false;
	replaceInExpr(expr, (node: Node): Node => {
		if (node.kind == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "+"
			&& node.nodeType != null && node.nodeType.kind == TypeKind.String) found = true;
		return node;
	});
	return found;
}

function expandDoWhile(stmt: Node, ctx: TransformContext): Node[] {
	if (!ctx.raiserBackend) return [stmt];
	const dd = stmt.data as DoWhileStmtData;
	const lowered = loopCondLowered(dd.doCondition, ctx);
	if (lowered == null) return [stmt];
	moveDoWhileTestIntoBody(stmt, lowered.pre, lowered.expr, ctx);
	return [stmt];
}

function expandStmt(stmt: Node, ctx: TransformContext): Node[] {
	return match (stmt.kind) {
		NodeKind.VariableDecl => expandVarDecl(stmt, ctx),
		NodeKind.ExprStmt => expandAssign(stmt, ctx),
		NodeKind.IfStmt => expandIf(stmt, ctx),
		NodeKind.WhileStmt => expandWhile(stmt, ctx),
		NodeKind.DoWhileStmt => expandDoWhile(stmt, ctx),
		_ => [stmt],
	};
}

export function lowerCallHoist(program: Node, ctx: TransformContext): Node {
	walkExpandBlocks(program, expandStmt, ctx);
	return program;
}
