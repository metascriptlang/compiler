// Async/Await Desugaring — await becomes yield and async becomes generator, which generatorLower then lowers

import {
	Node, NodeKind, NodeFlag, DeclKind, Symbol, Type, SourceLocation, createNode, createNodeAt,
	FunctionDeclData, FunctionExprData, ArrowFunctionData, MethodDeclData, AwaitExprData, BlockStmtData, ExprStmtData, YieldExprData, ReturnStmtData, VariableDeclData, BinaryExprData,
} from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isGenericFn, routineKindFlag } from "../../checker/context";
import { asyncIteratorYield, asyncGeneratorReturnType, awaitedType, booleanType, getProperty, peelTransparentInstance } from "../../checker/types";
import { TransformContext, ModuleFact, noteFact, reportTransformError, freshOwnedSym } from "../context";
import {
	syntheticToken, makeReturn, makeBlock, makeVarDecl, makeIdentResolved, makeMember, makeCall, makeExprStmt, makeIf, makeUnary, makeTryCatch, makeCatchSym, makeDefaultValue, makeAssign,
} from "../util";
import { mapChildren, isFuncBoundary, walkExpandBlocksHooked } from "../walker";
import { stdErrorType } from "./generatorLower";
import { expandForAwait, stepAsyncDelegate } from "../desugar/forAwaitLower";
import { stepValueRead } from "./forOfLower";
import { exitPastFinally } from "./returnThroughFinallyLower";
import { stmtCountAfter, firstStmtKindAfter, parseInput, makeCtx } from "../testUtil";

function rewriteAwaits(node: Node): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.AwaitExpr) {
		const d = node.data as AwaitExprData;
		return createNode(NodeKind.YieldExpr, { yieldArg: d.awaitArg, isDelegate: false }, syntheticToken(node.location));
	}
	if (isFuncBoundary(node)) return node;
	mapChildren(node, rewriteAwaits);
	return node;
}

function isAsyncFlags(flags: string): boolean {
	if (isGenericFn(flags)) return false;
	return match (routineKindFlag(flags)) {
		"async" | "async_generator" => true,
		_ => false,
	};
}

function driverMember(driver: Symbol, name: string, loc: SourceLocation): Node {
	const held = peelTransparentInstance(driver.symbolType);
	const field = getProperty(held, name);
	if (field == null) throw new Error("internal: an async generator's driver '" + driver.name + "' has no '" + name + "' member");
	const member = makeMember(makeIdentResolved(driver, loc), name, loc);
	member.nodeType = field;
	return member;
}

function driverCall(driver: Symbol, name: string, args: Node[], loc: SourceLocation): Node {
	const callee = driverMember(driver, name, loc);
	const call = makeCall(callee, args, loc);
	call.nodeType = callee.nodeType!.typeReturn;
	return call;
}

function awaitedCall(call: Node, loc: SourceLocation, ctx: TransformContext): Node {
	noteFact(ctx, ModuleFact.Await);
	const wait = createNodeAt(NodeKind.AwaitExpr, { awaitArg: call }, loc);
	wait.nodeType = awaitedType(call.nodeType);
	return wait;
}

function takeDriver(body: Node, ctx: TransformContext): Symbol {
	const statements = (body.data as BlockStmtData).statements;
	const lead = statements.length > 0 ? statements[0] : null;
	if (lead == null || lead.kind != NodeKind.ExprStmt) throw new Error("internal: an async generator reached asyncDesugar without the driver the checker puts first in its body");
	const call = (lead.data as ExprStmtData).expr;
	const driverType = call.nodeType;
	if (call.kind != NodeKind.CallExpr || driverType == null || getProperty(peelTransparentInstance(driverType), "iter") == null || getProperty(peelTransparentInstance(driverType), "wait") == null) {
		throw new Error("internal: the first statement of an async generator is not its driver call");
	}
	const sym = freshOwnedSym(ctx, "asyncGen", driverType);
	const decl = makeVarDecl(sym.name, call, DeclKind.Const, lead.location);
	decl.resolvedSym = sym;
	statements[0] = decl;
	return sym;
}

function turnToWait(driver: Symbol, loc: SourceLocation, ctx: TransformContext): Node {
	const closing = freshOwnedSym(ctx, "agenClosing", booleanType());
	const decl = makeVarDecl(closing.name, awaitedCall(driverCall(driver, "wait", [], loc), loc, ctx), DeclKind.Const, loc);
	decl.resolvedSym = closing;
	return decl;
}

function yieldedOf(driver: Symbol): Type {
	return asyncIteratorYield(getProperty(peelTransparentInstance(driver.symbolType), "iter"))!;
}

// What the generator finishes with: R of a driver over a returning iterator, else its element type.
function finishedOf(driver: Symbol): Type {
	const finish = getProperty(peelTransparentInstance(driver.symbolType), "finish");
	if (finish == null || finish.typeChildren.length == 0) throw new Error("internal: an async generator's driver '" + driver.name + "' has no finish(value, zero)");
	return finish.typeChildren[0];
}

function delegateOperand(expr: Node | null): YieldExprData | null {
	if (expr == null || expr.kind != NodeKind.YieldExpr) return null;
	const y = expr.data as YieldExprData;
	return y.isDelegate ? y : null;
}

// `const r = yield* source` and `r = yield* source`: the source is stepped by hand, each value handed over as this
// generator's own, and r reads the value of the result that finished it.
function delegateValue(driver: Symbol, y: YieldExprData, loc: SourceLocation, ctx: TransformContext): DelegatedValue {
	const stepped = stepAsyncDelegate(y.yieldArg, (value: Node): Node[] => handOver(driver, value, loc, ctx), loc, ctx);
	return { stmts: stepped.stmts, value: stepValueRead(stepped.result, stepped.resultType, true, asyncGeneratorReturnType(y.yieldArg.nodeType), loc) };
}

interface DelegatedValue {
	stmts: Node[];
	value: Node;
}

function handOver(driver: Symbol, value: Node, loc: SourceLocation, ctx: TransformContext): Node[] {
	const wait = turnToWait(driver, loc, ctx);
	const stop = makeIf(makeIdentResolved(wait.resolvedSym!, loc), makeBlock([makeReturn(null, loc)], loc), null as unknown as Node, loc);
	return [makeExprStmt(driverCall(driver, "put", [value], loc), loc), wait, stop];
}

function delegateLoop(driver: Symbol, source: Node, loc: SourceLocation, ctx: TransformContext): Node[] {
	const element = freshOwnedSym(ctx, "agenDelegated", yieldedOf(driver));
	const body = makeBlock(handOver(driver, makeIdentResolved(element, loc), loc, ctx), loc);
	const loop = createNodeAt(NodeKind.ForOfStmt, {
		forOfBinding: element.name, forOfIsConst: true, forOfIterable: source, forOfBody: body,
		forOfPattern: null as unknown as Node, bindingLocation: loc, forOfLabel: "", forOfAwait: true,
	}, loc);
	loop.resolvedSym = element;
	return expandForAwait(loop, ctx);
}

function sentValue(driver: Symbol, loc: SourceLocation): Node {
	return driverCall(driver, "sent", [], loc);
}

function yieldOperand(expr: Node | null): YieldExprData | null {
	if (expr == null || expr.kind != NodeKind.YieldExpr) return null;
	const y = expr.data as YieldExprData;
	return y.isDelegate ? null : y;
}

function expandYield(driver: Symbol, done: Symbol, depth: number[]): (stmt: Node, ctx: TransformContext) => Node[] {
	return (stmt: Node, ctx: TransformContext): Node[] => {
		if (depth[0] > 0) return [stmt];
		const loc = stmt.location;
		if (stmt.kind == NodeKind.ReturnStmt) {
			const value = (stmt.data as ReturnStmtData).argument;
			if (value == null) return [stmt];
			return [makeExprStmt(makeAssign(makeIdentResolved(done, loc), value, loc), loc), makeReturn(null, loc)];
		}
		if (stmt.kind == NodeKind.VariableDecl) {
			const decl = stmt.data as VariableDeclData;
			const delegated = delegateOperand(decl.initializer);
			if (delegated != null) {
				const read = delegateValue(driver, delegated, loc, ctx);
				decl.initializer = read.value;
				return [...read.stmts, stmt];
			}
			const y = yieldOperand(decl.initializer);
			if (y == null) return [stmt];
			const turn = handOver(driver, y.yieldArg, loc, ctx);
			decl.initializer = sentValue(driver, loc);
			return [...turn, stmt];
		}
		if (stmt.kind != NodeKind.ExprStmt) return [stmt];
		const expr = (stmt.data as ExprStmtData).expr;
		if (expr.kind == NodeKind.BinaryExpr && (expr.data as BinaryExprData).operator == "=") {
			const assign = expr.data as BinaryExprData;
			const delegated = delegateOperand(assign.right);
			if (delegated != null) {
				const read = delegateValue(driver, delegated, loc, ctx);
				assign.right = read.value;
				return [...read.stmts, stmt];
			}
			const y = yieldOperand(assign.right);
			if (y == null) return [stmt];
			const turn = handOver(driver, y.yieldArg, loc, ctx);
			assign.right = sentValue(driver, loc);
			return [...turn, stmt];
		}
		if (expr.kind != NodeKind.YieldExpr) return [stmt];
		const y = expr.data as YieldExprData;
		if (y.isDelegate) return delegateLoop(driver, y.yieldArg, loc, ctx);
		return handOver(driver, y.yieldArg, loc, ctx);
	};
}

function refuseValueYields(node: Node, ctx: TransformContext): void {
	if (node == null || isFuncBoundary(node)) return;
	if (node.kind == NodeKind.YieldExpr) {
		reportTransformError(ctx, "a yield in an async generator must be a statement of its own, `const x = yield v` or `x = yield v`", node.location);
		return;
	}
	forEachChild(node, (child: Node): void => { refuseValueYields(child, ctx); });
}

function desugarAsyncGeneratorBody(body: Node, ctx: TransformContext): void {
	const driver = takeDriver(body, ctx);
	const block = body.data as BlockStmtData;
	const loc = body.location;
	const inner = makeBlock(block.statements.slice(1, block.statements.length), loc);
	const depth: number[] = [0];
	const done = freshOwnedSym(ctx, "agenDone", finishedOf(driver));
	const doneDecl = makeVarDecl(done.name, makeDefaultValue(finishedOf(driver), loc), DeclKind.Let, loc);
	doneDecl.resolvedSym = done;
	walkExpandBlocksHooked(inner, expandYield(driver, done, depth), ctx, (_f: Node): void => { depth[0] += 1; }, (_f: Node): void => { depth[0] -= 1; });
	refuseValueYields(inner, ctx);

	const wait = turnToWait(driver, loc, ctx);
	const run = makeIf(makeUnary("!", makeIdentResolved(wait.resolvedSym!, loc), loc), exitPastFinally(inner, ctx), null as unknown as Node, loc);
	const errorType = stdErrorType(ctx);
	if (errorType == null) throw new Error("internal: an async generator found no std Error type for the failure it reports");
	const caught = makeCatchSym(ctx, "$e");
	caught.symbolType = errorType;
	const report = makeBlock([makeExprStmt(driverCall(driver, "fail", [makeIdentResolved(caught, loc)], loc), loc)], loc);
	const finish = makeBlock([makeExprStmt(driverCall(driver, "finish", [makeIdentResolved(done, loc), makeDefaultValue(finishedOf(driver), loc)], loc), loc)], loc);
	const guarded = makeTryCatch(makeBlock([wait, run], loc), caught, report, finish, loc);
	block.statements = [block.statements[0], doneDecl, guarded];
}

export function asyncGeneratorIter(body: Node): Node {
	const statements = body.kind == NodeKind.BlockStmt ? (body.data as BlockStmtData).statements : [];
	const lead = statements.length > 0 ? statements[0] : null;
	if (lead == null || lead.kind != NodeKind.VariableDecl || lead.resolvedSym == null) throw new Error("internal: an async generator body does not open with the driver asyncDesugar declares");
	return driverMember(lead.resolvedSym!, "iter", lead.location);
}

function desugarAsyncBody(fn: Node, body: Node, flags: string, ctx: TransformContext): void {
	if (routineKindFlag(flags) == "async_generator") desugarAsyncGeneratorBody(body, ctx);
	noteFact(ctx, ModuleFact.Generator);
	fn.flags = fn.flags.incl(NodeFlag.WasAsync);
	rewriteAwaits(body);
}

function walkAsync(node: Node | null, ctx: TransformContext): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			if (isGenericFn(d.fnFlags)) return;
			walkAsync(d.fnBody, ctx);
			if (isAsyncFlags(d.fnFlags)) {
				desugarAsyncBody(node, d.fnBody, d.fnFlags, ctx);
				d.fnFlags = "generator";
			}
		},
		NodeKind.MethodDecl => {
			const d = node.data as MethodDeclData;
			if (isGenericFn(d.methodFlags)) return;
			walkAsync(d.methodBody, ctx);
			if (isAsyncFlags(d.methodFlags)) {
				desugarAsyncBody(node, d.methodBody, d.methodFlags, ctx);
				d.methodFlags = "generator";
			}
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			walkAsync(d.funcExprBody, ctx);
			if (isAsyncFlags(d.funcExprFlags)) {
				desugarAsyncBody(node, d.funcExprBody, d.funcExprFlags, ctx);
				d.funcExprFlags = "generator";
			}
		},
		NodeKind.ArrowFunction => {
			const d = node.data as ArrowFunctionData;
			if (isAsyncFlags(d.arrowFlags) && d.arrowBody != null && d.arrowBody.kind != NodeKind.BlockStmt) {
				const ret = makeReturn(d.arrowBody, node.location);
				d.arrowBody = createNode(NodeKind.BlockStmt, { statements: [ret] }, syntheticToken(node.location));
			}
			walkAsync(d.arrowBody, ctx);
			if (isAsyncFlags(d.arrowFlags)) {
				desugarAsyncBody(node, d.arrowBody, d.arrowFlags, ctx);
				d.arrowFlags = "generator";
			}
		},
		_ => {
			forEachChild(node, (child: Node): void => { walkAsync(child, ctx); });
		},
	};
}

export function lowerAsync(program: Node, ctx: TransformContext): Node {
	walkAsync(program, ctx);
	return program;
}

test "non-async passthrough" { assert firstStmtKindAfter("function f() { return 1; }", lowerAsync) == NodeKind.FunctionDecl; }

test "stmt count passthrough" { assert stmtCountAfter("const x = 1;", lowerAsync) == 1; }

test "async function still one stmt" { assert stmtCountAfter("async function f() { await x; }", lowerAsync) == 1; }

test "async flag cleared" { assert firstStmtKindAfter("async function f() { await x; }", lowerAsync) == NodeKind.FunctionDecl; }

test "async arrow unchanged count" { assert stmtCountAfter("const f = async () => await x;", lowerAsync) == 1; }

test "non-async function preserved" { assert stmtCountAfter("function f() { return 1; }", lowerAsync) == 1; }

test "desugaring an async routine notes the generator it leaves for lowerGenerator" {
	for (const input of ["async function f() { await x; }", "const f = async () => await x;", "class C { async m() { await x; } }", "function g() { const h = async function () { await x; }; }"]) {
		const parsed = parseInput(input);
		assert parsed.ok, input;
		if (parsed.ok) {
			const ctx = makeCtx();
			lowerAsync(parsed.value, ctx);
			assert ctx.facts.has(ModuleFact.Generator), input;
		}
	}
}

test "a module without an async routine notes no generator" {
	const parsed = parseInput("function f() { return 1; }");
	assert parsed.ok;
	if (parsed.ok) {
		const ctx = makeCtx();
		lowerAsync(parsed.value, ctx);
		assert !ctx.facts.has(ModuleFact.Generator);
	}
}
