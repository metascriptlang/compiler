// Tail Call Lowering — transforms tail-recursive functions into while loops.
//
// function factorial(n, acc) {
//     if (n <= 1) return acc;
//     return factorial(n - 1, n * acc);
// }
// →
// function factorial(n, acc) {
//     let $tcp_0 = n;
//     let $tcp_1 = acc;
//     while (true) {
//         if ($tcp_0 <= 1) return $tcp_1;
//         const $tc_0 = $tcp_0 - 1;
//         const $tc_1 = $tcp_0 * $tcp_1;
//         $tcp_0 = $tc_0;
//         $tcp_1 = $tc_1;
//         continue;
//     }
// }
//
// Loop state lives in owned shadow locals, never in the param slots: the DRC
// analyzer models params as borrowed (never destroyed), so assigning owned
// values into them leaks. A function with parameters but no parameter symbols
// (a generic template, never emitted) is left unlowered.

import {
	Node, NodeKind, DeclKind, Type, TypeKind, SourceLocation, Symbol, SymbolKind, SymbolFlag,
	FunctionDeclData, ReturnStmtData, CallExprData, ConditionalExprData,
	IdentifierData, BlockStmtData, IfStmtData, BinaryExprData,
	ClassDeclData, MethodDeclData, MemberExprData,
	WhileStmtData, ContinueStmtData, UpdateExprData, HiddenDerefData,
	VariableDeclData, ArrowFunctionData, FunctionExprData, OutExprData,
} from "../../ast/node";
import { TransformContext, freshTempSym, freshOwnedSym } from "../context";
import { peelToStruct, mayHoldAddress } from "../../checker/types";
import { isOpenClass } from "../cycles";
import { isScalarPrimitive } from "../../checker/fit";
import { walkNode, mapChildren, isFuncBoundary } from "../walker";
import { forEachChild, anyChild } from "../../ast/visitor";
import { isAssignOp } from "../../ast/operators";
import {
	makeBool, makeBlock, makeWhile, makeVarDecl, makeIf, makeReturn,
	makeIdentResolved, makeAssign, makeExprStmt, makeContinue,
	extractBodyStmts,
} from "../util";
import { overloadWinner, hasFlag } from "../../checker/symbol";
import { lowerTernaryInReturn, shortCircuitShareArm } from "./conditionalExprLower";
import { shortCircuitLeftShare } from "../../checker/fit";
import { truthinessTest } from "../coercion/stringTruthiness";
import { firstStmtKindAfter, stmtCountAfter, parseInput, getStmts, makeCtx } from "../testUtil";
import { checkProgram } from "../../checker/checkPass";

const tcLoopLabel = "__tcl";

// ===== Main Entry Point =====

export function lowerTailCall(program: Node, ctx: TransformContext): Node {
	walkNode(program, tailCallVisitor(ctx));
	return program;
}

function tailCallVisitor(ctx: TransformContext): (node: Node) => Node {
	return (node: Node): Node => {
		if (node.kind == NodeKind.ClassDecl) return lowerClassMethods(node, ctx);
		if (node.kind == NodeKind.VariableDecl) return lowerBoundRoutine(node, ctx);
		if (node.kind != NodeKind.FunctionDecl) return node;
		const d = node.data as FunctionDeclData;
		if (d.fnName == "") return node;
		d.fnBody = lowerSelfTailCalls(d.fnBody, d.fnName, node.resolvedSym, d.params, node.paramSyms, node.location, ctx);
		return node;
	};
}

// A method reached through `this` is only a static call when no subclass can
// replace it. An extended class carries OpenClass; a class whose type cannot
// be resolved stays untouched.
function lowerBoundRoutine(node: Node, ctx: TransformContext): Node {
	const d = node.data as VariableDeclData;
	if (d.declName == "" || d.initializer == null) return node;
	if (d.declKind != DeclKind.Const) return node;
	const init = d.initializer;
	if (init.kind == NodeKind.ArrowFunction) {
		const ad = init.data as ArrowFunctionData;
		const lowered = loweredRoutineBody(ad.arrowBody, d.declName, node.resolvedSym, ad.arrowParams, init.paramSyms, init.location, ctx);
		if (lowered != null) { ad.arrowBody = lowered; }
		return node;
	}
	if (init.kind == NodeKind.FunctionExpr) {
		const fd = init.data as FunctionExprData;
		const lowered = loweredRoutineBody(fd.funcExprBody, d.declName, node.resolvedSym, fd.funcExprParams, init.paramSyms, init.location, ctx);
		if (lowered != null) { fd.funcExprBody = lowered; }
		return node;
	}
	return node;
}

function loweredRoutineBody(body: Node, name: string, sym: Symbol | null, params: string[], paramSyms: Symbol[] | null, loc: SourceLocation, ctx: TransformContext): Node | null {
	const stmtBody = body.kind == NodeKind.BlockStmt ? body : makeBlock([makeReturn(body, loc)], loc);
	const lowered = lowerSelfTailCalls(stmtBody, name, sym, params, paramSyms, loc, ctx);
	if (!holdsLoweredLoop(lowered)) return null;
	return lowered;
}

function holdsLoweredLoop(body: Node): boolean {
	if (body.kind != NodeKind.BlockStmt) return false;
	for (const stmt of (body.data as BlockStmtData).statements) {
		if (stmt.kind == NodeKind.WhileStmt && (stmt.data as WhileStmtData).whileLabel == tcLoopLabel) return true;
	}
	return false;
}

function lowerClassMethods(node: Node, ctx: TransformContext): Node {
	const classStruct = peelToStruct(node.nodeType);
	if (classStruct == null) return node;
	if (isOpenClass(classStruct)) return node;
	const cd = node.data as ClassDeclData;
	for (const member of cd.classBody) {
		if (member.kind != NodeKind.MethodDecl) continue;
		const md = member.data as MethodDeclData;
		if (md.methodIsStatic) continue;
		// The receiver is the same object on every iteration, so it carries no loop
		// state; dropping it also keeps arguments aligned with parameters.
		const params: string[] = [];
		const paramSyms: Symbol[] = [];
		const skip = md.methodParams.length > 0 && md.methodParams[0] == "this" ? 1 : 0;
		for (let i = skip; i < md.methodParams.length; i += 1) {
			params.push(md.methodParams[i]);
			if (member.paramSyms != null) paramSyms.push(member.paramSyms[i]);
		}
		md.methodBody = lowerSelfTailCalls(md.methodBody, md.methodName, member.resolvedSym, params, member.paramSyms != null ? paramSyms : null, member.location, ctx);
	}
	return node;
}

function lowerSelfTailCalls(body: Node, name: string, sym: Symbol | null, params: string[], paramSyms: Symbol[] | null, loc: SourceLocation, ctx: TransformContext): Node {
	const statementized = statementizeTailPositions(body, name, sym, ctx);
	if (!hasTailCall(statementized, name, sym)) return statementized;
	const forwarded = forwardedVarSlots(statementized, name, sym, params, paramSyms);
	if (forwarded == null) return statementized;
	if (viewsDestroyedOwner(statementized, name, sym, params, paramSyms, forwarded)) return statementized;

	const localSyms: (Symbol | null)[] = [];
	const shadowDecls: Node[] = [];
	const activationDecls: Node[] = [];
	if (paramSyms != null) {
		const readSyms: (Symbol | null)[] = [];
		for (let pi = 0; pi < paramSyms.length; pi += 1) {
			const ps = paramSyms[pi];
			if (forwarded[pi]) {
				localSyms.push(null);
				readSyms.push(null);
				continue;
			}
			const ls = freshOwnedSym(ctx, "tcp", ps.symbolType);
			const decl = makeVarDecl(ls.name, makeIdentResolved(ps, loc), DeclKind.Let, loc);
			decl.resolvedSym = ls;
			shadowDecls.push(decl);
			localSyms.push(ls);
			if (!capturedByNestedFunction(statementized, ps)) {
				readSyms.push(ls);
				continue;
			}
			const activation = freshOwnedSym(ctx, "tca", ps.symbolType);
			const activationDecl = makeVarDecl(activation.name, makeIdentResolved(ls, loc), DeclKind.Let, loc);
			activationDecl.resolvedSym = activation;
			activationDecls.push(activationDecl);
			readSyms.push(activation);
		}
		rewriteParamRefs(statementized, paramSyms, readSyms);
	} else if (params.length > 0) {
		return statementized;
	}

	// Transform: wrap body in while(true), replace tail calls with reassign+continue
	const bodyStmts = extractBodyStmts(statementized);
	const newStmts: Node[] = activationDecls;
	for (let i = 0; i < bodyStmts.length; i += 1) {
		newStmts.push(transformStmt(bodyStmts[i], name, sym, params, localSyms, forwarded, ctx));
	}
	if (returnsVoid(sym)) newStmts.push(makeReturn(null, loc));

	const whileBody = makeBlock(newStmts, loc);
	const whileNode = makeWhile(makeBool(true, loc), whileBody, loc);
	(whileNode.data as WhileStmtData).whileLabel = tcLoopLabel;
	const outerStmts: Node[] = [];
	for (const sd of shadowDecls) {
		outerStmts.push(sd);
	}
	outerStmts.push(whileNode);
	return makeBlock(outerStmts, loc);
}

// A void routine also returns by running off its body's end, which the loop must not turn into another iteration.
function returnsVoid(sym: Symbol | null): boolean {
	const t = sym != null ? sym.symbolType : null;
	return t != null && t.kind == TypeKind.Function && t.typeReturn != null && t.typeReturn.kind == TypeKind.Void;
}

// A var parameter is the caller's location, never a value the loop can carry.
// A slot every self tail call refills with the parameter itself keeps it as is
// (Reference: putArgInto maps a var formal straight to its argument); any other
// argument there would rebind the location, so the routine stays recursive.
function forwardedVarSlots(body: Node, fnName: string, fnSym: Symbol | null, params: string[], paramSyms: Symbol[] | null): boolean[] | null {
	const forwarded: boolean[] = [];
	const fnType = fnSym != null ? fnSym.symbolType : null;
	for (let i = 0; i < params.length; i += 1) {
		let t: Type | null = null;
		if (paramSyms != null && i < paramSyms.length) t = paramSyms[i].symbolType;
		forwarded.push(t != null && t.kind == TypeKind.Var);
	}
	if (paramSyms == null && fnType != null && fnType.kind == TypeKind.Function) {
		for (const t of fnType.typeChildren) { if (t != null && t.kind == TypeKind.Var) return null; }
	}
	const calls: Node[] = [];
	collectTailCalls(body, fnName, fnSym, calls);
	for (const call of calls) {
		const args = (call.data as CallExprData).arguments;
		for (let i = 0; i < forwarded.length; i += 1) {
			if (!forwarded[i]) continue;
			if (i >= args.length || !denotesParam(args[i], paramSyms![i])) return null;
		}
	}
	if (paramSyms == null) return forwarded;
	for (let i = 0; i < forwarded.length; i += 1) {
		if (forwarded[i]) continue;
		let invariant = !assignsSym(body, paramSyms[i]);
		for (const call of calls) {
			const args = (call.data as CallExprData).arguments;
			if (i >= args.length || !denotesParam(args[i], paramSyms[i])) invariant = false;
		}
		forwarded[i] = invariant;
	}
	return forwarded;
}

// The loop keeps a view argument across the iteration's scope exit, which destroys the
// frame's owners, and a slot refilled with another value releases the one it held, so a
// tail call whose view argument may read either stays recursive.
function viewsDestroyedOwner(body: Node, fnName: string, fnSym: Symbol | null, params: string[], paramSyms: Symbol[] | null, forwarded: boolean[]): boolean {
	const calls: Node[] = [];
	collectTailCalls(body, fnName, fnSym, calls);
	const decls = new HashMap<Symbol, Node>();
	collectLocalDecls(body, decls);
	for (const call of calls) {
		const args = (call.data as CallExprData).arguments;
		for (let i = 0; i < args.length && i < params.length; i += 1) {
			if (forwarded[i]) continue;
			const pt = paramSyms != null ? paramSyms[i].symbolType : args[i].nodeType;
			if (!mayHoldAddress(pt)) continue;
			if (borrowsDestroyedOwner(args[i], body, decls, [], paramSyms, forwarded)) return true;
		}
	}
	return false;
}

function collectLocalDecls(n: Node, out: HashMap<Symbol, Node>): void {
	if (n.kind == NodeKind.VariableDecl && n.resolvedSym != null) out.set(n.resolvedSym, n);
	forEachChild(n, (c: Node): void => collectLocalDecls(c, out));
}

function borrowsDestroyedOwner(e: Node, body: Node, decls: HashMap<Symbol, Node>, visiting: Symbol[], paramSyms: Symbol[] | null, forwarded: boolean[]): boolean {
	const t = e.nodeType;
	if (isScalarPrimitive(t) || e.kind == NodeKind.NullLiteral) return false;
	if (e.kind == NodeKind.Identifier) {
		const s = e.resolvedSym;
		if (s == null) throw new Error("internal: tail-call argument identifier has no symbol");
		if (s.symbolKind == SymbolKind.Parameter) {
			const slot = paramSyms != null ? paramSyms.indexOf(s) : -1;
			if (slot < 0) return false;
			if (mayHoldAddress(s.symbolType)) return assignsSym(body, s);
			return !forwarded[slot];
		}
		if (s.symbolKind != SymbolKind.Variable || hasFlag(s, SymbolFlag.Global)) return false;
		if (!mayHoldAddress(s.symbolType)) return true;
		if (visiting.includes(s)) return false;
		const decl = decls.get(s);
		if (decl == null || assignsSym(body, s)) return true;
		const init = (decl.data as VariableDeclData).initializer;
		if (init == null) return true;
		visiting.push(s);
		const hit = borrowsDestroyedOwner(init, body, decls, visiting, paramSyms, forwarded);
		visiting.pop();
		return hit;
	}
	if (!mayHoldAddress(t) && (e.kind == NodeKind.CallExpr || e.kind == NodeKind.NewExpr || e.kind == NodeKind.ArrayLiteral || e.kind == NodeKind.ObjectLiteral)) return true;
	return anyChild(e, (c: Node): boolean => borrowsDestroyedOwner(c, body, decls, visiting, paramSyms, forwarded));
}

function assignsSym(n: Node, sym: Symbol): boolean {
	if (n == null) return false;
	let target: Node | null = null;
	if (n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator)) target = (n.data as BinaryExprData).left;
	else if (n.kind == NodeKind.UpdateExpr) target = (n.data as UpdateExprData).updateArg;
	else if (n.kind == NodeKind.HiddenAddr) target = (n.data as HiddenDerefData).expr;
	if (target != null && target.kind == NodeKind.Identifier && target.resolvedSym == sym) return true;
	return anyChild(n, (c: Node): boolean => assignsSym(c, sym));
}

function denotesParam(arg: Node, ps: Symbol): boolean {
	let n = arg;
	if (n.kind == NodeKind.OutExpr) n = (n.data as OutExprData).outArg;
	return n != null && n.kind == NodeKind.Identifier && n.resolvedSym == ps;
}

function collectTailCalls(stmt: Node, fnName: string, fnSym: Symbol | null, out: Node[]): void {
	if (stmt == null) return;
	if (stmt.kind == NodeKind.ReturnStmt) {
		const rd = stmt.data as ReturnStmtData;
		if (isTailCallExpr(rd.argument, fnName, fnSym)) out.push(rd.argument!);
		return;
	}
	if (tailOpaque(stmt)) return;
	forEachChild(stmt, (c: Node): void => collectTailCalls(c, fnName, fnSym, out));
}

function capturedByNestedFunction(n: Node, sym: Symbol, nested: boolean = false): boolean {
	if (n == null) return false;
	if (nested && n.kind == NodeKind.Identifier && n.resolvedSym == sym) return true;
	const inner = nested || isFuncBoundary(n);
	return anyChild(n, (c: Node): boolean => capturedByNestedFunction(c, sym, inner));
}

// Redirect every reference to a shadowed param (closures included — symbol
// identity makes this safe) to its loop-carried local.
function rewriteParamRefs(body: Node, fromSyms: Symbol[], toSyms: (Symbol | null)[]): void {
	walkNode(body, (n: Node): Node => {
		if (n.kind != NodeKind.Identifier) return n;
		if (n.resolvedSym == null) return n;
		for (let i = 0; i < fromSyms.length; i += 1) {
			if (n.resolvedSym == fromSyms[i] && toSyms[i] != null) {
				const id = n.data as IdentifierData;
				id.name = toSyms[i].name;
				n.resolvedSym = toSyms[i];
			}
		}
		return n;
	});
}

// A tail call is replaced by `continue`, a statement — so any tail position still
// held in an expression has to be expanded into statement form first. Mirrors
// lowerTernaryInReturn (conditionalExprLower), which runs too late for this pass
// and not at all on the JS backend.
function statementizeTailPositions(stmt: Node, fnName: string, fnSym: Symbol | null, ctx: TransformContext): Node {
	return match (stmt.kind) {
		NodeKind.BlockStmt => {
			const bd = stmt.data as BlockStmtData;
			for (let i = 0; i < bd.statements.length; i += 1) {
				bd.statements[i] = statementizeTailPositions(bd.statements[i], fnName, fnSym, ctx);
			}
			return stmt;
		},
		NodeKind.IfStmt => {
			const id = stmt.data as IfStmtData;
			id.consequent = statementizeTailPositions(id.consequent, fnName, fnSym, ctx);
			if (id.alternate != null) {
				id.alternate = statementizeTailPositions(id.alternate, fnName, fnSym, ctx);
			}
			return stmt;
		},
		NodeKind.ReturnStmt => {
			const rd = stmt.data as ReturnStmtData;
			if (rd.argument == null) return stmt;
			if (rd.argument.kind == NodeKind.ConditionalExpr) {
				if (!ternaryHoldsTailCall(rd.argument, fnName, fnSym)) return stmt;
				const expanded = makeBlock(lowerTernaryInReturn(stmt, ctx), stmt.location);
				return statementizeTailPositions(expanded, fnName, fnSym, ctx);
			}
			if (rd.argument.kind == NodeKind.BinaryExpr) {
				const bd = rd.argument.data as BinaryExprData;
				if (bd.operator != "&&" && bd.operator != "||") return stmt;
				if (!ternaryHoldsTailCall(bd.right, fnName, fnSym)) return stmt;
				const loc = stmt.location;
				const lhsSym = freshTempSym(ctx, "sclhs", bd.left.nodeType);
				const lhsDecl = makeVarDecl(lhsSym.name, bd.left, DeclKind.Const, loc);
				lhsDecl.resolvedSym = lhsSym;
				const callBlk = makeBlock([tailArmStmt(bd.right, loc)], loc);
				const share = bd.left.nodeType != null ? shortCircuitLeftShare(bd.operator, bd.left.nodeType) : null;
				if (bd.left.nodeType != null && share == null) {
					return makeBlock([lhsDecl, statementizeTailPositions(callBlk, fnName, fnSym, ctx)], loc);
				}
				const keepBlk = makeBlock([makeReturn(shortCircuitShareArm(makeIdentResolved(lhsSym, loc), share, rd.argument.nodeType, ctx), loc)], loc);
				const isAnd = bd.operator == "&&";
				const guard = makeIf(truthinessTest(makeIdentResolved(lhsSym, loc), ctx), isAnd ? callBlk : keepBlk, isAnd ? keepBlk : callBlk, loc);
				return makeBlock([lhsDecl, statementizeTailPositions(guard, fnName, fnSym, ctx)], loc);
			}
			return stmt;
		},
		_ => stmt,
	};
}

function tailArmStmt(arm: Node, loc: SourceLocation): Node {
	if (arm.nodeType != null && arm.nodeType.kind == TypeKind.Never) {
		return makeExprStmt(arm, loc);
	}
	return makeReturn(arm, loc);
}

function ternaryHoldsTailCall(expr: Node, fnName: string, fnSym: Symbol | null): boolean {
	if (expr == null) return false;
	if (expr.kind != NodeKind.ConditionalExpr) return isTailCallExpr(expr, fnName, fnSym);
	const cd = expr.data as ConditionalExprData;
	if (ternaryHoldsTailCall(cd.ternaryConsequent, fnName, fnSym)) return true;
	return ternaryHoldsTailCall(cd.ternaryAlternate, fnName, fnSym);
}

// Check if a function body contains any tail calls (return f(args) where f === name)
function hasTailCall(body: Node, fnName: string, fnSym: Symbol | null): boolean {
	if (body.kind == NodeKind.ReturnStmt) {
		const rd = body.data as ReturnStmtData;
		return isTailCallExpr(rd.argument, fnName, fnSym);
	}
	if (tailOpaque(body)) return false;
	return anyChild(body, (c: Node): boolean => hasTailCall(c, fnName, fnSym));
}

// Check if an expression is a call to fnSym: symbol identity, which rules out
// shadowing and overload sets.
function isTailCallExpr(expr: Node | null, fnName: string, fnSym: Symbol | null): boolean {
	if (expr == null) return false;
	if (expr.kind != NodeKind.CallExpr) return false;
	const cd = expr.data as CallExprData;
	if (cd.callee.kind == NodeKind.MemberExpr) {
		return isThisMethodCall(cd.callee, cd.resolvedOverloadIdx, fnName, fnSym);
	}
	if (cd.callee.kind != NodeKind.Identifier) return false;
	if (fnSym == null || cd.callee.resolvedSym == null) return false;
	return overloadWinner(cd.callee.resolvedSym, cd.resolvedOverloadIdx) == fnSym;
}

function isThisMethodCall(
	callee: Node,
	overloadIdx: number,
	fnName: string,
	fnSym: Symbol | null,
): boolean {
	const md = callee.data as MemberExprData;
	if (md.property != fnName) return false;
	if (md.object.kind != NodeKind.Identifier) return false;
	if ((md.object.data as IdentifierData).name != "this") return false;
	if (fnSym == null || callee.resolvedSym == null) return false;
	return overloadWinner(callee.resolvedSym, overloadIdx) == fnSym;
}

function tailOpaque(stmt: Node): boolean {
	return stmt.kind == NodeKind.TryCatchStmt ||
		stmt.kind == NodeKind.DeferStmt ||
		isFuncBoundary(stmt);
}

function transformStmt(stmt: Node, fnName: string, fnSym: Symbol | null, params: string[], localSyms: (Symbol | null)[], forwarded: boolean[], ctx: TransformContext): Node {
	return match (stmt.kind) {
		NodeKind.ReturnStmt => {
			const rd = stmt.data as ReturnStmtData;
			if (isTailCallExpr(rd.argument, fnName, fnSym)) {
				return buildTailCallReplacement(rd.argument!, params, localSyms, forwarded, stmt.location, ctx);
			}
			return stmt;
		},
		_ => {
			if (tailOpaque(stmt)) return stmt;
			mapChildren(stmt, (c: Node): Node => transformStmt(c, fnName, fnSym, params, localSyms, forwarded, ctx));
			return stmt;
		},
	};
}

// Build replacement for tail call: temp vars for args, reassign loop locals, continue
function buildTailCallReplacement(callExpr: Node, params: string[], localSyms: (Symbol | null)[], forwarded: boolean[], loc: SourceLocation, ctx: TransformContext): Node {
	const cd = callExpr.data as CallExprData;
	const stmts: Node[] = [];

	// 1. Evaluate all arguments into temps (avoid order-of-evaluation issues)
	const tempSyms: (Symbol | null)[] = [];
	for (let i = 0; i < cd.arguments.length && i < params.length; i += 1) {
		if (forwarded[i]) {
			tempSyms.push(null);
			continue;
		}
		const ls = localSyms[i];
		if (ls == null) throw new Error(`internal: tail-call parameter '${params[i]}' has no loop-carried local`);
		const sym = freshTempSym(ctx, "tc", ls.symbolType);
		tempSyms.push(sym);
		const tcDecl = makeVarDecl(sym.name, cd.arguments[i], DeclKind.Const, loc);
		tcDecl.resolvedSym = sym;
		tcDecl.nodeType = ls.symbolType;
		stmts.push(tcDecl);
	}

	// 2. Reassign loop-carried locals from temps
	for (let j = 0; j < tempSyms.length; j += 1) {
		const ts = tempSyms[j];
		if (ts == null) continue;
		const ls = localSyms[j];
		if (ls == null) throw new Error(`internal: tail-call parameter '${params[j]}' has no loop-carried local`);
		const assignExpr = makeAssign(makeIdentResolved(ls, loc), makeIdentResolved(ts, loc), loc);
		stmts.push(makeExprStmt(assignExpr, loc));
	}

	// 3. Continue (back to top of while loop)
	const cont = makeContinue(loc);
	(cont.data as ContinueStmtData).continueLabel = tcLoopLabel;
	stmts.push(cont);

	return makeBlock(stmts, loc);
}

// ===== Tests =====

function shadowedParamCount(input: string): number {
	const result = parseInput(input);
	if (!result.ok) return -1;
	checkProgram(result.value);
	for (const stmt of getStmts(lowerTailCall(result.value, makeCtx()))) {
		if (stmt.kind != NodeKind.FunctionDecl) continue;
		let n = 0;
		for (const s of ((stmt.data as FunctionDeclData).fnBody.data as BlockStmtData).statements) {
			if (s.kind == NodeKind.VariableDecl) n += 1;
		}
		return n;
	}
	return -1;
}
function lowersToLoop(input: string): boolean {
	const result = parseInput(input);
	if (!result.ok) return false;
	checkProgram(result.value);
	for (const stmt of getStmts(lowerTailCall(result.value, makeCtx()))) {
		if (stmt.kind == NodeKind.FunctionDecl) return holdsLoweredLoop((stmt.data as FunctionDeclData).fnBody);
	}
	return false;
}
test "non-recursive unchanged" { assert firstStmtKindAfter("function foo(x: number): number { return x + 1; }", lowerTailCall) == NodeKind.FunctionDecl; }

test "simple passthrough" { assert stmtCountAfter("const x = 1;", lowerTailCall) == 1; }

test "while unchanged" { assert firstStmtKindAfter("while (true) {}", lowerTailCall) == NodeKind.WhileStmt; }

test "if stmt unchanged" { assert firstStmtKindAfter("if (x) {}", lowerTailCall) == NodeKind.IfStmt; }

test "non-function passthrough" { assert stmtCountAfter("let a = 1; let b = 2;", lowerTailCall) == 2; }

test "arrow function unchanged" { assert firstStmtKindAfter("const f = (x: number): number => x + 1;", lowerTailCall) == NodeKind.VariableDecl; }

test "a parameter the body never reads still gets a loop-carried local" {
	assert shadowedParamCount("function f(n: int32, k: int32): int32 { if (n == 0) return 0; return f(n - 1, 5); }") == 2;
}

test "a ref parameter every tail call passes back stays the parameter" {
	const src = "function f(ref acc: int32, n: int32): void { if (n == 0) return; acc = acc + n; return f(acc, n - 1); }";
	assert lowersToLoop(src);
	assert shadowedParamCount(src) == 1;
}

test "a value parameter every tail call passes back stays the parameter" {
	assert shadowedParamCount("function f(a: number[], i: int32): boolean { if (i >= 3) return true; return f(a, i + 1); }") == 1;
	assert shadowedParamCount("function f(a: number[], s: string, i: int32): boolean { if (i >= 3) return true; return f(a, s, i + 1); }") == 1;
}

test "a value parameter a tail call replaces or the body assigns keeps its loop-carried local" {
	assert shadowedParamCount("function f(a: number[], b: number[], i: int32): boolean { if (i >= 3) return true; return f(b, a, i + 1); }") == 3;
	assert shadowedParamCount("function f(a: number[], i: int32): boolean { if (i >= 3) return true; a = [i]; return f(a, i + 1); }") == 2;
	assert shadowedParamCount("function f(a: number[], i: int32): boolean { if (i >= 3) return true; return f([i], i + 1); }") == 2;
}

test "a tail call that passes another location to a ref parameter stays recursive" {
	assert !lowersToLoop("function f(ref a: int32, ref b: int32, n: int32): void { if (n == 0) return; a = a + n; return f(b, a, n - 1); }");
}

function loopEndsInReturn(input: string): boolean {
	const result = parseInput(input);
	if (!result.ok) return false;
	checkProgram(result.value);
	for (const stmt of getStmts(lowerTailCall(result.value, makeCtx()))) {
		if (stmt.kind != NodeKind.FunctionDecl) continue;
		for (const s of ((stmt.data as FunctionDeclData).fnBody.data as BlockStmtData).statements) {
			if (s.kind != NodeKind.WhileStmt) continue;
			const loop = ((s.data as WhileStmtData).whileBody.data as BlockStmtData).statements;
			return loop.length > 0 && loop[loop.length - 1].kind == NodeKind.ReturnStmt;
		}
	}
	return false;
}

test "a void routine that runs off its body's end leaves the loop instead of iterating again" {
	assert loopEndsInReturn("function f(k: int32): void { if (k < 0) return f(0); console.log(k); }");
	assert !loopEndsInReturn("function g(n: int32, acc: int32): int32 { if (n == 0) return acc; return g(n - 1, acc + n); }");
}

test "a tail call whose view argument reads a frame local stays recursive" {
	assert !lowersToLoop("function f(v: Span<int32>, n: int32): int32 { if (n == 0) return v.length; const a = new Array<int32>(2); return f(a, n - 1); }");
	assert !lowersToLoop("function f(v: Span<int32>, n: int32): int32 { if (n == 0) return v.length; const a: Span<int32> = new Array<int32>(2); return f(a, n - 1); }");
}

test "a tail call whose view argument reads a parameter still lowers to a loop" {
	assert lowersToLoop("function f(v: Span<int32>, n: int32): int32 { if (n == 0) return v.length; return f(v[1..v.length], n - 1); }");
}
