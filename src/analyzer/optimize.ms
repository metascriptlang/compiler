// DRC Post-Optimizer — eliminate redundant RC operation pairs
//
// Pattern: wasMoved(x); destroy(x); with no read of x between → remove both.
// A statement that leaves the block (return, throw, break, continue) ends every pending pair,
// because the path it takes may destroy x without passing the removed destroy.
//
// Walks all blocks recursively, scanning consecutive statements.

import {
	Node, NodeKind, ProgramData, Symbol, SourceLocation, AttachedOp,
	BlockStmtData, ExprStmtData, CallExprData,
	FunctionDeclData, IfStmtData, WhileStmtData, ForStmtData,
	TryCatchStmtData, SwitchStmtData, SwitchCaseData,
	ExportDeclData, ClassDeclData, MethodDeclData, ConstructorDeclData,
	ForOfStmtData, DoWhileStmtData, HiddenDerefData,
} from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { hasFlag, setFlag, SymbolFlag } from "../checker/symbol";
import { makeIdentResolved, makeBlock, makeExprStmt, makeCall, makeAssign, makeTypedIdentResolved, attachedOpProc, generatedProc, makeHiddenAddr } from "../transform/util";
import { testLoc, testFnRef } from "./inject";
import { testVarSym } from "./scope";
import { makeCtx } from "../transform/testUtil";


// ===== Pending wasMoved statements =====
// The wasMoved statements of a block whose variable nothing has read, written or left since.

function pendingFor(pending: Node[], v: Symbol): boolean {
	for (const wm of pending) {
		if (opCallTarget(wm, SymbolFlag.WasMovedOp) == v) return true;
	}
	return false;
}

// Removes the pending statements of `v` (all of them when `v` is null) and adds them to `into`.
function releasePending(pending: Node[], v: Symbol | null, into: HashSet<Node> | null): void {
	let kept = 0;
	for (let i = 0; i < pending.length; i += 1) {
		const wm = pending[i];
		if (v == null || opCallTarget(wm, SymbolFlag.WasMovedOp) == v) {
			if (into != null) into.add(wm);
			continue;
		}
		pending[kept] = wm;
		kept += 1;
	}
	while (pending.length > kept) pending.pop();
}

// The pending statements of both lists whose variable the other list also holds.
function intersect(a: Node[], b: Node[]): Node[] {
	const result: Node[] = [];
	for (const wm of a) {
		if (pendingFor(b, opCallTarget(wm, SymbolFlag.WasMovedOp) as Symbol)) result.push(wm);
	}
	for (const wm of b) {
		if (pendingFor(a, opCallTarget(wm, SymbolFlag.WasMovedOp) as Symbol)) result.push(wm);
	}
	return result;
}

// ===== Moved-var tracking for branch-aware optimization =====

// A dry run: the arm's own pairs are dropped when the walker reaches the arm.
function collectBlockMoved(block: Node): Node[] {
	const pending: Node[] = [];
	if (block.kind != NodeKind.BlockStmt) return pending;
	scanBlock((block.data as BlockStmtData).statements, pending, new HashSet<Node>());
	return pending;
}

// Collect moved vars from if/else — intersection of all branches
function collectIfMoved(ifNode: Node): Node[] {
	const d = ifNode.data as IfStmtData;
	const consMoved = collectBlockMoved(d.consequent);

	// No else — can't guarantee moved on all paths
	if (d.alternate == null) return [];

	// else-if chain: recurse
	if (d.alternate.kind == NodeKind.IfStmt) {
		return intersect(consMoved, collectIfMoved(d.alternate));
	}

	// else block
	return intersect(consMoved, collectBlockMoved(d.alternate));
}

// ===== The variable a wasMoved/destroy call acts on =====

function opCallTarget(stmt: Node, op: SymbolFlag): Symbol | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const ed = stmt.data as ExprStmtData;
	if (ed.expr.kind != NodeKind.CallExpr) return null;
	const cd = ed.expr.data as CallExprData;
	if (cd.callee.resolvedSym == null || !hasFlag(cd.callee.resolvedSym, op)) return null;
	if (cd.arguments.length != 1) return null;
	if (cd.arguments[0].kind == NodeKind.HiddenAddr) {
		const inner = (cd.arguments[0].data as HiddenDerefData).expr;
		if (inner.kind != NodeKind.Identifier) return null;
		return inner.resolvedSym;
	}
	if (cd.arguments[0].kind != NodeKind.Identifier) return null;
	return cd.arguments[0].resolvedSym;
}

function isPairOpCall(node: Node): boolean {
	if (node.kind != NodeKind.CallExpr) return false;
	const callee = (node.data as CallExprData).callee;
	if (callee.resolvedSym == null) return false;
	return hasFlag(callee.resolvedSym, SymbolFlag.WasMovedOp) || hasFlag(callee.resolvedSym, SymbolFlag.DestroyOp);
}

function invalidateMentioned(pending: Node[], node: Node): void {
	if (pending.length == 0) return;
	if (node.kind == NodeKind.Identifier) {
		if (node.resolvedSym != null) releasePending(pending, node.resolvedSym, null);
		return;
	}
	if (isPairOpCall(node)) return;
	forEachChild(node, (child: Node): void => { invalidateMentioned(pending, child); });
}

function leavesBlock(node: Node): boolean {
	if (node == null) return false;
	const k = node.kind;
	if (k == NodeKind.ReturnStmt || k == NodeKind.ThrowStmt || k == NodeKind.BreakStmt || k == NodeKind.ContinueStmt) return true;
	if (k == NodeKind.FunctionDecl || k == NodeKind.ArrowFunction || k == NodeKind.FunctionExpr
		|| k == NodeKind.ClassDecl || k == NodeKind.ActorDecl || k == NodeKind.TestDecl) return false;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && leavesBlock(child)) found = true;
	});
	return found;
}


// ===== Block Optimization =====
// Tracks wasMoved vars across the block (not just adjacent pairs).
// Also collects definitely-moved vars from exhaustive if/else branches.

function optimizeBlock(stmts: Node[]): Node[] {
	return scanBlock(stmts, [], new HashSet<Node>());
}

function scanBlock(stmts: Node[], pending: Node[], dropped: HashSet<Node>): Node[] {
	const result: Node[] = [];
	let paired = false;

	for (const stmt of stmts) {
		if (stmt == null || dropped.has(stmt)) continue;

		if (opCallTarget(stmt, SymbolFlag.WasMovedOp) != null) {
			pending.push(stmt);
			result.push(stmt);
			continue;
		}

		const dVar = opCallTarget(stmt, SymbolFlag.DestroyOp);
		if (dVar != null && pendingFor(pending, dVar)) {
			releasePending(pending, dVar, dropped);
			paired = true;
			continue;
		}

		invalidateMentioned(pending, stmt);
		if (pending.length > 0 && leavesBlock(stmt)) releasePending(pending, null, null);

		if (stmt.kind == NodeKind.IfStmt) {
			for (const wm of collectIfMoved(stmt)) {
				pending.push(wm);
			}
		}

		result.push(stmt);
	}
	if (!paired) return result;
	const kept: Node[] = [];
	for (const stmt of result) {
		if (!dropped.has(stmt)) kept.push(stmt);
	}
	return kept;
}

// ===== Recursive Walker =====

function walkOptimize(node: Node, dropped: HashSet<Node>): void {
	if (node == null) return;

	match (node.kind) {
		NodeKind.Program => {
			const d = node.data as ProgramData;
			d.programStmts = scanBlock(d.programStmts, [], dropped);
			for (const s of d.programStmts) { walkOptimize(s, dropped); }
		},
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			d.statements = scanBlock(d.statements, [], dropped);
			for (const s of d.statements) { walkOptimize(s, dropped); }
		},
		NodeKind.FunctionDecl => { walkOptimize((node.data as FunctionDeclData).fnBody, dropped); },
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			walkOptimize(d.consequent, dropped);
			walkOptimize(d.alternate, dropped);
		},
		NodeKind.WhileStmt => { walkOptimize((node.data as WhileStmtData).whileBody, dropped); },
		NodeKind.ForStmt => { walkOptimize((node.data as ForStmtData).forBody, dropped); },
		NodeKind.ForOfStmt => { walkOptimize((node.data as ForOfStmtData).forOfBody, dropped); },
		NodeKind.DoWhileStmt => { walkOptimize((node.data as DoWhileStmtData).doBody, dropped); },
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			walkOptimize(d.tryBody, dropped);
			walkOptimize(d.catchBody, dropped);
			walkOptimize(d.finallyBody, dropped);
		},
		NodeKind.SwitchStmt => {
			for (const c of (node.data as SwitchStmtData).switchCases) { walkOptimize(c, dropped); }
		},
		NodeKind.SwitchCase => {
			const d = node.data as SwitchCaseData;
			d.caseStmts = scanBlock(d.caseStmts, [], dropped);
			for (const s of d.caseStmts) { walkOptimize(s, dropped); }
		},
		NodeKind.ExportDecl => { walkOptimize((node.data as ExportDeclData).exportedDecl, dropped); },
		NodeKind.ClassDecl => {
			for (const member of (node.data as ClassDeclData).classBody) { walkOptimize(member, dropped); }
		},
		NodeKind.MethodDecl => { walkOptimize((node.data as MethodDeclData).methodBody, dropped); },
		NodeKind.ConstructorDecl => { walkOptimize((node.data as ConstructorDeclData).ctorBody, dropped); },
		_ => { forEachChild(node, (child: Node): void => { walkOptimize(child, dropped); }); },
	};
}

// ===== Public Entry Point =====

export function optimizeDrc(program: Node): Node {
	walkOptimize(program, new HashSet<Node>());
	return program;
}

// ===== Tests =====

function makeWmCall(v: Symbol): Node {
	const loc = testLoc();
	return makeExprStmt(
		makeCall(makeTypedIdentResolved(attachedOpProc(makeCtx().checkerCtx, "msStringWasMoved", AttachedOp.AttachedWasMoved), null, loc), [makeIdentResolved(v, loc)], loc), loc);
}

function makeDestroyCallForTest(v: Symbol): Node {
	const loc = testLoc();
	return makeExprStmt(
		makeCall(makeTypedIdentResolved(attachedOpProc(makeCtx().checkerCtx, "msStringDecref", AttachedOp.AttachedDestructor), null, loc), [makeIdentResolved(v, loc)], loc), loc);
}

function makeOtherStmt(): Node {
	const loc = testLoc();
	return makeExprStmt(makeIdentResolved(testVarSym("something"), loc), loc);
}

function makeIfElse(cons: Node[], alt: Node[] | null, loc: SourceLocation): Node {
	return {
		kind: NodeKind.IfStmt, location: loc,
		data: {
			condition: makeIdentResolved(testVarSym("cond"), loc), consequent: makeBlock(cons, loc),
			alternate: alt != null ? makeBlock(alt, loc) : null as unknown as Node,
		},
	};
}

test "eliminates wasMoved+destroy pair" {
	const x = testVarSym("x");
	const result = optimizeBlock([makeWmCall(x), makeDestroyCallForTest(x)]);
	assert result.length == 0;
}

test "eliminates non-adjacent wasMoved+destroy" {
	const x = testVarSym("x");
	const result = optimizeBlock([makeWmCall(x), makeOtherStmt(), makeDestroyCallForTest(x)]);
	assert result.length == 1;
}

test "preserves different vars" {
	const result = optimizeBlock([makeWmCall(testVarSym("x")), makeDestroyCallForTest(testVarSym("y"))]);
	assert result.length == 2;
}

test "keeps apart two variables spelled alike" {
	const result = optimizeBlock([makeWmCall(testVarSym("x")), makeDestroyCallForTest(testVarSym("x"))]);
	assert result.length == 2;
}

test "a call named like a wasMoved op that is not one pairs with nothing" {
	const loc = testLoc();
	const x = testVarSym("x");
	const lookalike = makeExprStmt(makeCall(testFnRef("noteWasMoved", loc), [makeIdentResolved(x, loc)], loc), loc);
	const result = optimizeBlock([lookalike, makeDestroyCallForTest(x)]);
	assert result.length == 2;
}

test "eliminates multiple pairs" {
	const a = testVarSym("a");
	const b = testVarSym("b");
	const result = optimizeBlock([makeWmCall(a), makeDestroyCallForTest(a), makeWmCall(b), makeDestroyCallForTest(b)]);
	assert result.length == 0;
}

test "preserves standalone wasMoved" {
	const result = optimizeBlock([makeWmCall(testVarSym("x")), makeOtherStmt()]);
	assert result.length == 2;
}

test "preserves standalone destroy" {
	const result = optimizeBlock([makeDestroyCallForTest(testVarSym("x")), makeOtherStmt()]);
	assert result.length == 2;
}

test "extracts var from wasMoved call" {
	const v = testVarSym("myVar");
	assert opCallTarget(makeWmCall(v), SymbolFlag.WasMovedOp) == v;
}

test "a wasMoved on the address of a variable pairs with a destroy on the same address" {
	const loc = testLoc();
	const x = testVarSym("x");
	const cc = makeCtx().checkerCtx;
	const wasMoved = generatedProc(cc, "RWasMoved");
	setFlag(wasMoved, SymbolFlag.WasMovedOp);
	const destroy = generatedProc(cc, "RDestroy");
	setFlag(destroy, SymbolFlag.DestroyOp);
	const wm = makeExprStmt(makeCall(makeTypedIdentResolved(wasMoved, null, loc), [makeHiddenAddr(makeIdentResolved(x, loc), loc)], loc), loc);
	const ds = makeExprStmt(makeCall(makeTypedIdentResolved(destroy, null, loc), [makeHiddenAddr(makeIdentResolved(x, loc), loc)], loc), loc);
	assert opCallTarget(wm, SymbolFlag.WasMovedOp) == x;
	assert optimizeBlock([wm, ds]).length == 0;
}

test "returns null for non-wasMoved" {
	assert opCallTarget(makeOtherStmt(), SymbolFlag.WasMovedOp) == null;
}

test "if/else both move same var → eliminate destroy" {
	const loc = testLoc();
	const x = testVarSym("x");
	const result = optimizeBlock([makeIfElse([makeWmCall(x)], [makeWmCall(x)], loc), makeDestroyCallForTest(x)]);
	assert result.length == 1;
}

test "if without else → preserve destroy" {
	const loc = testLoc();
	const x = testVarSym("x");
	const result = optimizeBlock([makeIfElse([makeWmCall(x)], null, loc), makeDestroyCallForTest(x)]);
	assert result.length == 2;
}

function makeAssignStmt(target: Symbol): Node {
	const loc = testLoc();
	return makeExprStmt(makeAssign(makeIdentResolved(target, loc), makeIdentResolved(testVarSym("fresh"), loc), loc), loc);
}

test "an assignment between wasMoved and destroy keeps the destroy" {
	const x = testVarSym("x");
	const result = optimizeBlock([makeWmCall(x), makeAssignStmt(x), makeDestroyCallForTest(x)]);
	assert result.length == 3;
}

test "an assignment nested in a block between wasMoved and destroy keeps the destroy" {
	const loc = testLoc();
	const x = testVarSym("x");
	const result = optimizeBlock([makeWmCall(x), makeBlock([makeAssignStmt(x)], loc), makeDestroyCallForTest(x)]);
	assert result.length == 3;
}

test "a read between wasMoved and destroy keeps the destroy" {
	const loc = testLoc();
	const x = testVarSym("x");
	const read = makeExprStmt(makeCall(testFnRef("use", loc), [makeIdentResolved(x, loc)], loc), loc);
	const result = optimizeBlock([makeWmCall(x), read, makeDestroyCallForTest(x)]);
	assert result.length == 3;
}

test "a use of another variable still pairs" {
	const x = testVarSym("x");
	const result = optimizeBlock([makeWmCall(x), makeAssignStmt(testVarSym("y")), makeDestroyCallForTest(x)]);
	assert result.length == 1;
}

test "a wasMoved after the assignment pairs again" {
	const x = testVarSym("x");
	const result = optimizeBlock([makeWmCall(x), makeAssignStmt(x), makeWmCall(x), makeDestroyCallForTest(x)]);
	assert result.length == 2;
	assert opCallTarget(result[0], SymbolFlag.WasMovedOp) == x;
}

test "if/else that both move then reassign keeps the destroy" {
	const loc = testLoc();
	const x = testVarSym("x");
	const ifNode = makeIfElse([makeWmCall(x), makeAssignStmt(x)], [makeWmCall(x), makeAssignStmt(x)], loc);
	const result = optimizeBlock([ifNode, makeDestroyCallForTest(x)]);
	assert result.length == 2;
}

test "an if/else whose branches end moved pairs after a reassignment in one branch" {
	const loc = testLoc();
	const x = testVarSym("x");
	const ifNode = makeIfElse([makeAssignStmt(x), makeWmCall(x)], [makeWmCall(x)], loc);
	const result = optimizeBlock([makeWmCall(x), ifNode, makeDestroyCallForTest(x)]);
	assert result.length == 2;
}

test "if/else move different vars → preserve both destroys" {
	const loc = testLoc();
	const x = testVarSym("x");
	const y = testVarSym("y");
	const ifNode = makeIfElse([makeWmCall(x)], [makeWmCall(y)], loc);
	const result = optimizeBlock([ifNode, makeDestroyCallForTest(x), makeDestroyCallForTest(y)]);
	assert result.length == 3;
}

test "an if/else that moves in both arms loses both wasMoved calls with the destroy" {
	const loc = testLoc();
	const x = testVarSym("x");
	const ifNode = makeIfElse([makeWmCall(x)], [makeOtherStmt(), makeWmCall(x)], loc);
	const block = makeBlock([ifNode, makeDestroyCallForTest(x)], loc);
	walkOptimize(block, new HashSet<Node>());
	assert (block.data as BlockStmtData).statements.length == 1;
	const d = ifNode.data as IfStmtData;
	assert (d.consequent.data as BlockStmtData).statements.length == 0;
	assert (d.alternate.data as BlockStmtData).statements.length == 1;
}

test "a return between wasMoved and destroy keeps both" {
	const loc = testLoc();
	const x = testVarSym("x");
	const ret: Node = { kind: NodeKind.ReturnStmt, location: loc, data: { argument: null } };
	const result = optimizeBlock([makeWmCall(x), makeIfElse([ret], null, loc), makeDestroyCallForTest(x)]);
	assert result.length == 3;
}

test "an arm that returns moves nothing for the statements after the if" {
	const loc = testLoc();
	const x = testVarSym("x");
	const ret: Node = { kind: NodeKind.ReturnStmt, location: loc, data: { argument: null } };
	const result = optimizeBlock([makeIfElse([makeWmCall(x), ret], [makeWmCall(x)], loc), makeDestroyCallForTest(x)]);
	assert result.length == 2;
}
