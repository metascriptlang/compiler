// Rest parameter lowering (reference parity: varargs call-site array packing)
//
// Rest-ness is encoded type-level by createFunction (TypeKind.Varargs wraps the
// last param's array type). This pass packs excess call-site args into an
// ArrayLiteral when the callee's last param is Varargs.
//
// Example:
//   function f(a: string, ...rest: string[]) {}
//   f("hello", "a", "b", "c");
// Lowered to:
//   f("hello", ["a", "b", "c"]);

import {
	Node, NodeKind, NodeFlag, Type, TypeKind,
	CallExprData, IdentifierData, NewExprData, TypeAssertionData, ArrowFunctionData, FunctionExprData, SpreadExprData,
	createNode, BuiltinKind } from "../../ast/node";
import { TransformContext, reportTransformError } from "../context";
import { walkNode } from "../walker";
import { createToken, TokenKind } from "../../lexer/token";
import { hasFlag, SymbolFlag, overloadRoutine } from "../../checker/symbol";
import { ctorFormalTypes } from "../../checker/ctorRoutine";
import { peelTransparentInstance, functionSlotOf, typeDisplayName } from "../../checker/types";

export function lowerRestParams(program: Node, ctx: TransformContext): Node {
	walkNode(program, (node: Node): Node => lowerRest(node, ctx));
	return program;
}

// A C variadic function takes its arguments one by one (NIM-REF TR-28); the checker expands a tuple spread into
// them, and a spread of any other source reaching here is refused.
function refuseForeignSpread(args: Node[], callee: string, ctx: TransformContext): void {
	for (const arg of args) {
		if (arg.kind != NodeKind.SpreadExpr) continue;
		const source = (arg.data as SpreadExprData).spreadArg;
		reportTransformError(ctx, `a spread of '${typeDisplayName(source.nodeType)}' cannot fill the variadic parameter of the C function '${callee}': C takes those arguments one by one; pass the elements one by one`, arg.location);
	}
}

function isConsoleLogCallee(callee: Node): boolean {
	return callee.resolvedSym != null && callee.resolvedSym.builtinKind == BuiltinKind.Echo;
}

function makeArrayLit(elements: Node[], restType: Type, line: int32): Node {
	const arr = createNode(NodeKind.ArrayLiteral,
		{ elements },
		createToken(TokenKind.LBracket, "[", line));
	if (restType != null) arr.nodeType = peelTransparentInstance(restType).kind == TypeKind.Tuple ? peelTransparentInstance(restType) : restType;
	return arr;
}

function lowerRestNew(node: Node): Node {
	const d = node.data as NewExprData;
	if (node.resolvedSym == null) return node;
	d.newArguments = packCtorRest(d.newArguments, ctorFormalTypes(node.resolvedSym), node.location.line);
	return node;
}

function packCtorRest(args: Node[], ctorTypes: readonly Unowned<Type>[] | null, line: int32): Node[] {
	if (ctorTypes == null || ctorTypes.length == 0) return args;
	const lastType = ctorTypes[ctorTypes.length - 1];
	if (lastType == null || lastType.kind != TypeKind.Varargs) return args;

	const restIdx = ctorTypes.length - 1;
	const restType = lastType.typeChildren.length > 0
		? lastType.typeChildren[0]
		: null as unknown as Type;

	if (args.length <= restIdx) {
		args.push(makeArrayLit([], restType, line));
		return args;
	}

	const regularArgs: Node[] = [];
	const restArgs: Node[] = [];
	let j = 0;
	while (j < args.length) {
		if (j < restIdx) {
			regularArgs.push(args[j]);
		} else {
			restArgs.push(args[j]);
		}
		j = j + 1;
	}

	regularArgs.push(makeArrayLit(restArgs, restType, line));
	return regularArgs;
}

// A function literal keeps the parser's "..." mark on its rest parameter through checking, because
// a literal can be checked again; the type already carries the rest-ness, so the name is cleaned here.
function stripLiteralRestMark(params: string[]): void {
	const last = params.length - 1;
	if (last >= 0 && params[last].length > 3 && params[last].slice(0, 3) == "...") params[last] = params[last].slice(3, params[last].length);
}

function lowerRest(node: Node, ctx: TransformContext): Node {
	if (node.kind == NodeKind.ArrowFunction) stripLiteralRestMark((node.data as ArrowFunctionData).arrowParams);
	if (node.kind == NodeKind.FunctionExpr) stripLiteralRestMark((node.data as FunctionExprData).funcExprParams);
	if (node.kind == NodeKind.NewExpr) return lowerRestNew(node);
	if (node.kind != NodeKind.CallExpr) return node;

	const d = node.data as CallExprData;
	const callee = d.callee;
	if (callee == null) return node;
	// console.log is a flat-varargs intrinsic — every backend prints its args
	// individually (C debugLower, JS native, Raiser loop); packing breaks all three.
	if (isConsoleLogCallee(callee)) return node;
	if (callee.kind == NodeKind.Identifier && (callee.data as IdentifierData).name == "super" && callee.resolvedSym != null) {
		d.arguments = packCtorRest(d.arguments, ctorFormalTypes(callee.resolvedSym), node.location.line);
		return node;
	}
	let named: Node = callee;
	while (named.kind == NodeKind.TypeAssertion && (named.data as TypeAssertionData).asType == "!") named = (named.data as TypeAssertionData).asExpr;
	let fnType: Type | null = null;
	if (named.kind == NodeKind.Identifier || named.kind == NodeKind.MemberExpr) {
		let sym = node.flags.has(NodeFlag.ExtCall) && node.resolvedSym != null ? node.resolvedSym : named.resolvedSym;
		if (sym == null) return node;
		sym = overloadRoutine(sym, d.resolvedOverloadIdx);
		if (hasFlag(sym, SymbolFlag.ImportC) && sym.builtinKind == BuiltinKind.None && !ctx.jsBackend) refuseForeignSpread(d.arguments, sym.name, ctx);
		if (sym.builtinKind != BuiltinKind.None || hasFlag(sym, SymbolFlag.ImportC)) return node;
		if (sym.declNode != null && sym.declNode.kind == NodeKind.ConstructorDecl) return node;
		fnType = functionSlotOf(sym.symbolType);
	} else if (named.nodeType != null) {
		fnType = functionSlotOf(peelTransparentInstance(named.nodeType));
	}
	if (fnType == null) return node;

	const typeChildren = fnType.typeChildren;
	if (typeChildren.length == 0) return node;
	const lastType = typeChildren[typeChildren.length - 1];
	if (lastType == null || lastType.kind != TypeKind.Varargs) return node;

	// Method calls keep `this` as typeChildren[0] but the call-site arguments
	// don't include the receiver (it lives in callee.MemberExpr.object). Skip
	// that slot when computing rest position so d.arguments-relative indexing
	// stays aligned. Static extension calls (`Math.floor(x)`) and free function
	// calls keep their natural alignment.
	const typeNames = fnType.typeNames;
	const hasThisSlot = node.flags.has(NodeFlag.ExtCall)
		|| (typeNames.length > 0 && typeNames[0] == "this" && named.kind == NodeKind.MemberExpr);
	const restIdx = (typeChildren.length - 1) - (hasThisSlot ? 1 : 0);

	// Peel Varargs → user's array type (e.g. string[]) for the ArrayLiteral.
	const restType = lastType.typeChildren.length > 0
		? lastType.typeChildren[0]
		: null as unknown as Type;

	// No excess args — insert empty array for the rest param
	if (d.arguments.length <= restIdx) {
		d.arguments.push(makeArrayLit([], restType, node.location.line));
		return node;
	}

	// Split args: regular (before restIdx) + rest (at/after restIdx)
	const regularArgs: Node[] = [];
	const restArgs: Node[] = [];
	let j = 0;
	while (j < d.arguments.length) {
		if (j < restIdx) {
			regularArgs.push(d.arguments[j]);
		} else {
			restArgs.push(d.arguments[j]);
		}
		j = j + 1;
	}

	regularArgs.push(makeArrayLit(restArgs, restType, node.location.line));
	d.arguments = regularArgs;

	return node;
}
