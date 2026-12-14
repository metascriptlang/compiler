// Extension Method Lowering — rewrite obj.method(args) → method(obj, args)
//
// The checker resolves extension calls and sets NF_ExtCall / NF_ExtStatic flags
// on the CallExpr node, along with resolvedSym pointing to the winning extension.
// This transform only does the structural AST rewrite (MemberExpr → direct call).
// No registry re-lookup needed — follows reference pattern where sem resolves UFCS.

import { Node, NodeKind, NodeFlag, CallExprData, MemberExprData, ExprStmtData, SymbolKind, SymbolFlag, Symbol, TypeKind, SourceLocation, BuiltinKind } from "../../ast/node";
import { hasFlag } from "../../checker/symbol";
import { TransformContext } from "../context";
import { mapChildren } from "../walker";
import { makeTypedIdentResolved, makeCall, makeMember, makeHiddenSubConv } from "../util";
import { isSuperReceiver } from "../../checker/visibility";
import { defineSymbol, makeSymbol } from "../../checker/symbol";
import { inferredType, createFunction, isAwaitable } from "../../checker/types";
import { makeBool } from "../../checker/literalNodes";
import { createContext, registerExtension, ExtensionMethod } from "../../checker/context";
import { parseInput, getStmts, firstCalleeKind, firstCallArgCount } from "../testUtil";
import { createTransformContext, createTransformContextWithChecker } from "../context";

// ===== Visitor =====

export function lowerExtNode(node: Node, ctx: TransformContext): Node {
	if (node.kind != NodeKind.CallExpr) return node;
	// NF_ExtCall set by checker — no registry lookup needed
	if (!node.flags.has(NodeFlag.ExtCall)) return node;

	const call = node.data as CallExprData;
	if (call.callee.kind != NodeKind.MemberExpr) return node;

	const member = call.callee.data as MemberExprData;
	const loc = node.location;
	const sym = node.resolvedSym;

	// Backends that resolve builtins natively (console.*, native-named methods
	// like arr.push) keep them as member calls so their opcode/native dispatch
	// fires. Mangled-name backends (C) MUST still rewrite to the direct-call form
	// that member codegen depends on — so this skip is gated on that capability.
	if (ctx.keepBuiltinMemberCalls) {
		if (sym != null && sym.builtinKind == BuiltinKind.Echo) return node;
		if (sym != null && sym.nativeName != "" && sym.builtinKind == BuiltinKind.None) return node;
	}

	// JS backend keeps class instance methods as native member calls.
	// Static extensions (Math.floor) and true extension methods still get rewritten.
	if (ctx.jsBackend
		&& !node.flags.has(NodeFlag.ExtStatic)
		&& sym != null && (hasFlag(sym, SymbolFlag.UnionMethod) || (sym.declNode != null
		&& sym.declNode.kind == NodeKind.MethodDecl))) {
		return node;
	}
	if (sym == null) throw new Error(`internal: extension call '.${member.property}' reached lowering without its resolved symbol`);
	const target = node.flags.has(NodeFlag.ActorSelfCall) ? ctx.actorImpls.get(sym) : sym;
	if (target == null) throw new Error(`internal: actor self-call '.${member.property}' has no _impl handler`);

	// Static extension: Math.floor(x) → floor(x) — no receiver prepend
	if (node.flags.has(NodeFlag.ExtStatic)) {
		const newCall = makeCall(staticCallee(member.object, sym, loc), call.arguments, loc);
		newCall.nodeType = node.nodeType;
		return newCall;
	}

	// Instance extension: s.trim() → trim(s) — prepend receiver
	const viaSuper = call.callee.flags.has(NodeFlag.NoDispatch);
	const newArgs: Node[] = [];
	newArgs.push(viaSuper && isSuperReceiver(member.object) ? thisAsParent(member.object, target, loc) : member.object);
	for (let ai = 0; ai < call.arguments.length; ai += 1) {
		newArgs.push(call.arguments[ai]);
	}
	if (hasFlag(target, SymbolFlag.ActorReplyProxy)) newArgs.push(makeBool(node.nodeType != null && isAwaitable(node.nodeType), loc));
	const callee = makeTypedIdentResolved(target, null, loc);
	if (viaSuper) callee.flags = callee.flags.incl(NodeFlag.NoDispatch);
	const newCall = makeCall(callee, newArgs, loc);
	newCall.nodeType = node.nodeType;
	return newCall;
}

// `super.m(args)` calls the parent's `m` itself on `this` converted to the parent, never the
// dispatcher of its overrides (reference: procCall); a receiver the checker already converted
// to the method's class keeps that conversion.
function thisAsParent(receiver: Node, method: Symbol, loc: SourceLocation): Node {
	const thisSym = receiver.resolvedSym;
	const formals = method.symbolType != null ? method.symbolType.typeChildren : [];
	if (thisSym == null || formals.length == 0) throw new Error(`internal: 'super.${method.name}' reached lowering without the method's 'this'`);
	return makeHiddenSubConv(makeTypedIdentResolved(thisSym, null, loc), formals[0], loc);
}

function namespaceOf(receiver: Node): Node | null {
	if (receiver.kind != NodeKind.MemberExpr) return null;
	const ns = (receiver.data as MemberExprData).object;
	const viaNamespace = (ns.resolvedSym != null && ns.resolvedSym.symbolKind == SymbolKind.Module)
		|| (ns.nodeType != null && ns.nodeType.kind == TypeKind.Module);
	return viaNamespace ? ns : null;
}

// A static method of a class read through a namespace stays a read through that
// namespace: on split ES modules a bare name would import the module statically.
export function staticCallee(receiver: Node, sym: Symbol, loc: SourceLocation): Node {
	const ns = namespaceOf(receiver);
	if (ns == null) return makeTypedIdentResolved(sym, null, loc);
	const callee = makeMember(ns, sym.name, loc);
	callee.resolvedSym = sym;
	callee.nodeType = sym.symbolType;
	return callee;
}

// ===== Entry Point =====

export function lowerExtensionMethod(program: Node, ctx: TransformContext): Node {
	return lowerExtTree(program, ctx);
}

function lowerExtTree(node: Node, ctx: TransformContext): Node {
	mapChildren(node, (child: Node): Node => {
		if (child == null) return child;
		const lowered = lowerExtTree(child, ctx);
		return isCalleeOf(node, child) ? lowered : lowerStaticRead(lowered);
	});
	return lowerExtNode(node, ctx);
}

function isCalleeOf(parent: Node, child: Node): boolean {
	return parent.kind == NodeKind.CallExpr && (parent.data as CallExprData).callee == child;
}

function lowerStaticRead(node: Node): Node {
	if (node.kind != NodeKind.MemberExpr || !node.flags.has(NodeFlag.ExtStatic)) return node;
	const member = node.data as MemberExprData;
	if (node.resolvedSym == null) throw new Error(`internal: static extension read '.${member.property}' reached lowering without its resolved symbol`);
	const read = staticCallee(member.object, node.resolvedSym, node.location);
	read.nodeType = node.nodeType;
	return read;
}

// ===== Test Helpers =====

// Tests simulate checker behavior by setting flags directly on CallExpr nodes.
function setupExtensionCtx(input: string, ext: ExtensionMethod): Node {
	const result = parseInput(input);
	if (!result.ok) return null as unknown as Node;
	const cc = createContext();
	registerExtension(cc.extensionRegistry, ext);
	defineSymbol(cc.table, ext.sym!);
	// Simulate checker: set NF_ExtCall flag on the CallExpr
	const stmts = getStmts(result.value);
	if (stmts.length > 0) {
		const callNode = (stmts[0].data as ExprStmtData).expr;
		if (callNode != null && callNode.kind == NodeKind.CallExpr) {
			callNode.flags = callNode.flags.incl(NodeFlag.ExtCall);
			if (ext.isStatic) callNode.flags = callNode.flags.incl(NodeFlag.ExtStatic);
			callNode.resolvedSym = ext.sym;
		}
	}
	const ctx = createTransformContextWithChecker(cc);
	return lowerExtensionMethod(result.value, ctx);
}

// ===== Tests =====

function makeTrimExt(): ExtensionMethod {
	const ext: ExtensionMethod = {
		methodName: "trim",
		sourcePath: "",
		isStatic: false,
		sym: makeSymbol("trim", SymbolKind.Function, createFunction([], [], inferredType()), false),
	};
	return ext;
}

function makePushExt(): ExtensionMethod {
	const ext: ExtensionMethod = {
		methodName: "push",
		sourcePath: "",
		isStatic: false,
		sym: makeSymbol("push", SymbolKind.Function, createFunction([inferredType()], ["x"], inferredType()), false),
	};
	return ext;
}

test "extension call rewritten to direct call" {
	const prog = setupExtensionCtx("s.trim();", makeTrimExt());
	assert firstCalleeKind(prog) == NodeKind.Identifier;
}

test "non-extension call unchanged" {
	const result = parseInput("foo.bar();");
	if (!result.ok) return;
	const cc = createContext();
	const ctx = createTransformContextWithChecker(cc);
	const prog = lowerExtensionMethod(result.value, ctx);
	assert firstCalleeKind(prog) == NodeKind.MemberExpr;
}

test "no flag no rewrite" {
	const result = parseInput("s.trim();");
	if (!result.ok) return;
	const ctx = createTransformContext();
	const prog = lowerExtensionMethod(result.value, ctx);
	assert firstCalleeKind(prog) == NodeKind.MemberExpr;
}

test "extension with args prepends receiver" {
	const prog = setupExtensionCtx("a.push(1);", makePushExt());
	assert firstCallArgCount(prog) == 2;
}

test "extension no args gets receiver only" {
	const prog = setupExtensionCtx("s.trim();", makeTrimExt());
	assert firstCallArgCount(prog) == 1;
}

test "class member takes priority over extension" {
	// If checker didn't set NF_ExtCall, transform won't rewrite
	const result = parseInput("t.run();");
	if (!result.ok) return;
	const cc = createContext();
	const ctx = createTransformContextWithChecker(cc);
	// No NF_ExtCall flag → unchanged
	const prog = lowerExtensionMethod(result.value, ctx);
	assert firstCalleeKind(prog) == NodeKind.MemberExpr;
}

test "regular function call unchanged" {
	const prog = setupExtensionCtx("trim();", makeTrimExt());
	assert firstCalleeKind(prog) == NodeKind.Identifier;
}

test "non-matching method unchanged" {
	// No NF_ExtCall flag on s.length() → unchanged
	const result = parseInput("s.length();");
	if (!result.ok) return;
	const ctx = createTransformContext();
	const prog = lowerExtensionMethod(result.value, ctx);
	assert firstCalleeKind(prog) == NodeKind.MemberExpr;
}

test "static extension no receiver prepend" {
	const result = parseInput("Math.floor(3.7);");
	if (!result.ok) return;
	const cc = createContext();
	const ext: ExtensionMethod = {
		methodName: "floor",
		sourcePath: "",
		isStatic: true,
		sym: makeSymbol("floor", SymbolKind.Function, createFunction([inferredType()], ["x"], inferredType()), false),
	};
	registerExtension(cc.extensionRegistry, ext);
	defineSymbol(cc.table, ext.sym!);
	// Simulate checker: set NF_ExtCall + NF_ExtStatic
	const stmts = getStmts(result.value);
	const callNode = (stmts[0].data as ExprStmtData).expr;
	callNode.flags = callNode.flags.incl(NodeFlag.ExtCall).incl(NodeFlag.ExtStatic);
	callNode.resolvedSym = ext.sym;
	const ctx = createTransformContextWithChecker(cc);
	const prog = lowerExtensionMethod(result.value, ctx);
	// Should rewrite to floor(3.7) — callee is Identifier, not MemberExpr
	assert firstCalleeKind(prog) == NodeKind.Identifier;
}
