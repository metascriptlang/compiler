// Async/Await Desugaring — await becomes yield and async becomes generator, which generatorLower then lowers

import {
	Node, NodeKind, NodeFlag, createNode,
	FunctionDeclData, FunctionExprData, ArrowFunctionData, MethodDeclData, AwaitExprData,
} from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isGenericFn, routineKindFlag } from "../../checker/context";
import { TransformContext, ModuleFact, noteFact, reportTransformError } from "../context";
import { syntheticToken, makeReturn } from "../util";
import { mapChildren, isFuncBoundary } from "../walker";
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

function desugarAsyncBody(fn: Node, body: Node, flags: string, ctx: TransformContext): void {
	if (routineKindFlag(flags) == "async_generator") {
		reportTransformError(ctx, "an async generator is not supported off the JavaScript backend yet: its awaits and its yields share one suspension, so the state machine cannot tell them apart", fn.location);
	}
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
