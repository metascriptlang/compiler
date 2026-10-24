// Implicit conversion lowering — the checker marks T → Maybe<T>, named
// function → closure and T → Borrow<T> as hidden conversions; this turns each into
// what every later pass reads: the `{ value, present }` carrier, the `{ fn, env }`
// pair and the address of the borrowed place.

import { Node, NodeKind, NodeFlag, TypeKind, TypeFlag, Type, Symbol, SymbolKind, SourceLocation, CallingConvention, HiddenStdConvData, HiddenDerefData, MemberExprData, MethodDeclData, DecoratedDeclData, ExportDeclData, ProgramData, CallExprData, createNode } from "../../ast/node";
import { isMaybeType, closureStorageType, createFunction, createPtr, createRef, voidType, booleanType } from "../../checker/types";
import { dispatchEntryFor, dispatchOverridesFor, DispMethodEntry } from "../../checker/context";
import { mangledFunctionName } from "../../codegen/c/names";
import { TransformContext, mintSym, newLoweredSym, freshTemp } from "../context";
import { walkNode } from "../walker";
import { runtimeRef, makeNull, makeTypedObjectLiteral, makeHiddenAddr, makeHiddenDeref, makeTypedIdentResolved, makeMember, makeCall, makeReturn, makeExprStmt, makeBlock, makeFnDecl, makeInterfaceDeclFromTypes, makeIf, makeBinary, makeIdent, makeString, syntheticToken } from "../util";
import { wrapMaybeValue } from "../maybeCarrier";
import { staticCallee } from "../lowering/extensionMethodLower";

type MethodValues = { thunks: HashMap<Symbol, Symbol>, selectors: HashMap<Symbol, Symbol> };

export const ADAPTEE_FIELD: string = "$adaptee";

export function lowerImplicitConv(program: Node, ctx: TransformContext): Node {
	const adapterDecls: Node[] = [];
	const methods: MethodValues = { thunks: new HashMap<Symbol, Symbol>(), selectors: new HashMap<Symbol, Symbol>() };
	const result = walkNode(program, (node: Node): Node => lowerImplicitConvNode(node, ctx, adapterDecls, methods));
	if (adapterDecls.length == 0 || result.kind != NodeKind.Program) return result;
	const d = result.data as ProgramData;
	for (const s of d.programStmts) adapterDecls.push(s);
	result.data = { programStmts: adapterDecls };
	return result;
}

function lowerImplicitConvNode(node: Node, ctx: TransformContext, adapterDecls: Node[], methods: MethodValues): Node {
	if (node.kind != NodeKind.HiddenStdConv) return node;
	const d = node.data as HiddenStdConvData;
	if (isMaybeType(d.convType)) {
		if (d.convExpr.nodeType != null && isMaybeType(d.convExpr.nodeType)) return d.convExpr;
		if (d.convExpr.nodeType != null && d.convExpr.nodeType.kind == TypeKind.Null) return node;
		return wrapMaybeValue(d.convExpr, d.convType, node.location);
	}
	if (d.convType.kind == TypeKind.Borrow) {
		const addr = makeHiddenAddr(d.convExpr, node.location);
		addr.nodeType = d.convType;
		return addr;
	}
	if (node.paramSyms != null) {
		if (!ctx.jsBackend) return arityAdapter(d, node.paramSyms, ctx, adapterDecls, node.location);
		const call = d.convExpr.data as CallExprData;
		return call.arguments.length < node.paramSyms.length ? call.callee : jsArityAdapter(d, node.paramSyms, ctx, adapterDecls, node.location);
	}
	if (methodOf(d.convExpr) != null) return lowerMethodValue(node, d, ctx, adapterDecls, methods);
	if (isClosureThunkConv(d)) return closurePair(d.convExpr, d.convType, node.location);
	return node;
}

function methodOf(read: Node): MethodDeclData | null {
	if (read.kind != NodeKind.MemberExpr || read.resolvedSym == null) return null;
	let decl = read.resolvedSym.declNode;
	while (decl != null) {
		if (decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
		else if (decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
		else break;
	}
	return decl != null && decl.kind == NodeKind.MethodDecl ? decl.data as MethodDeclData : null;
}

function lowerMethodValue(node: Node, d: HiddenStdConvData, ctx: TransformContext, decls: Node[], methods: MethodValues): Node {
	const loc = node.location;
	const member = d.convExpr.data as MemberExprData;
	const sym = d.convExpr.resolvedSym!;
	if (methodOf(d.convExpr)!.methodIsStatic) {
		const fn = ctx.jsBackend ? staticCallee(member.object, sym, loc) : makeTypedIdentResolved(sym, sym.symbolType, loc);
		return closurePair(fn, d.convType, loc);
	}
	if (ctx.jsBackend) return jsMethodValue(node, member, d.convType, loc);
	let receiver = member.object;
	while (receiver.kind == NodeKind.HiddenDeref) receiver = (receiver.data as HiddenDerefData).expr;
	if (node.flags.has(NodeFlag.DirectMethod)) return methodPair(sym, receiver, d.convType, ctx, decls, methods, loc);
	return selectedMethodPair(sym, receiver, d.convType, ctx, decls, methods, loc);
}

function jsMethodValue(node: Node, member: MemberExprData, t: Type, loc: SourceLocation): Node {
	const call = node.flags.has(NodeFlag.DirectMethod)
		? makeCall(runtimeRef("msSuperMethodValue", loc), [member.object, makeMember(makeIdent("super", loc), member.property, loc)], loc)
		: makeCall(runtimeRef("msMethodValue", loc), [member.object, makeString(member.property, loc)], loc);
	call.nodeType = t;
	return call;
}

function methodPair(sym: Symbol, receiver: Node, t: Type, ctx: TransformContext, decls: Node[], methods: MethodValues, loc: SourceLocation): Node {
	const thunk = methodThunk(sym, ctx, decls, methods, loc);
	const pair = makeTypedObjectLiteral(["fn", "env"], [makeTypedIdentResolved(thunk, thunk.symbolType, loc), receiver], t, loc);
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	return pair;
}

function selectedMethodPair(sym: Symbol, receiver: Node, t: Type, ctx: TransformContext, decls: Node[], methods: MethodValues, loc: SourceLocation): Node {
	const entry = dispatchEntryFor(sym);
	const overrides = entry != null && !entry.overloaded ? dispatchOverridesFor(entry.classSym, entry.methodName) : [];
	if (overrides.length == 0) return methodPair(sym, receiver, t, ctx, decls, methods, loc);
	const selector = methodSelector(sym, overrides, t, ctx, decls, methods, loc);
	const call = makeCall(makeTypedIdentResolved(selector, selector.symbolType, loc), [receiver], loc);
	call.nodeType = t;
	return call;
}

function methodSelector(sym: Symbol, overrides: DispMethodEntry[], t: Type, ctx: TransformContext, decls: Node[], methods: MethodValues, loc: SourceLocation): Symbol {
	const held = methods.selectors.get(sym);
	if (held != null) return held;
	const receiverType = sym.symbolType!.typeChildren[0];
	const receiver = newLoweredSym(ctx, SymbolKind.Parameter, "receiver", receiverType);
	const stmts: Node[] = [];
	for (const ov of overrides) {
		const cls = createNode(NodeKind.Identifier, { name: ov.classSym.name }, syntheticToken(loc));
		cls.resolvedSym = ov.classSym;
		cls.nodeType = ov.classSym.symbolType;
		cls.flags = cls.flags.incl(NodeFlag.Sem);
		const test = makeBinary(makeTypedIdentResolved(receiver, receiverType, loc), "instanceof", cls, loc);
		test.nodeType = booleanType();
		const pick = methodPair(ov.sym, makeTypedIdentResolved(receiver, receiverType, loc), t, ctx, decls, methods, loc);
		stmts.push(makeIf(test, makeBlock([makeReturn(pick, loc)], loc), null, loc));
	}
	stmts.push(makeReturn(methodPair(sym, makeTypedIdentResolved(receiver, receiverType, loc), t, ctx, decls, methods, loc), loc));
	const name = freshTemp(ctx, "methodOf");
	const fnType = createFunction([receiverType], ["receiver"], t);
	const fn = makeFnDecl(name, [receiver], [""], makeBlock(stmts, loc), "", "", loc);
	fn.nodeType = fnType;
	const fnSym = mintSym(ctx, SymbolKind.Function, name, fnType);
	fnSym.declNode = fn;
	fnSym.location = loc;
	fn.resolvedSym = fnSym;
	decls.push(fn);
	methods.selectors.set(sym, fnSym);
	return fnSym;
}

function methodThunk(sym: Symbol, ctx: TransformContext, decls: Node[], methods: MethodValues, loc: SourceLocation): Symbol {
	const held = methods.thunks.get(sym);
	if (held != null) return held;
	const method = sym.symbolType!;
	const receiverType = method.typeChildren[0];
	const env = newLoweredSym(ctx, SymbolKind.Parameter, "_envP", createPtr(voidType()));
	const cast = createNode(NodeKind.TypeAssertion, { asExpr: makeTypedIdentResolved(env, null, loc), asType: "" }, syntheticToken(loc));
	cast.nodeType = receiverType;
	const params: Symbol[] = [];
	const types: Type[] = [];
	const names: string[] = [];
	const paramTypes: string[] = [];
	const args: Node[] = [cast];
	for (let i = 1; i < method.typeChildren.length; i += 1) {
		const param = newLoweredSym(ctx, SymbolKind.Parameter, "a" + String(i), method.typeChildren[i]);
		params.push(param);
		types.push(method.typeChildren[i]);
		names.push(param.name);
		paramTypes.push("");
		args.push(makeTypedIdentResolved(param, method.typeChildren[i], loc));
	}
	params.push(env);
	types.push(env.symbolType!);
	names.push(env.name);
	paramTypes.push("void*");
	const callee = makeTypedIdentResolved(sym, method, loc);
	callee.flags = callee.flags.incl(NodeFlag.DirectMethod);
	const call = makeCall(callee, args, loc);
	const returned = method.typeReturn != null ? method.typeReturn : voidType();
	call.nodeType = returned;
	const name = "msMv_" + mangledFunctionName(sym, sym.name, sym.overloadIdx);
	const body = makeBlock([returned.kind == TypeKind.Void ? makeExprStmt(call, loc) : makeReturn(call, loc)], loc);
	const fn = makeFnDecl(name, params, paramTypes, body, "weak", "", loc);
	fn.nodeType = createFunction(types, names, returned);
	const fnSym = mintSym(ctx, SymbolKind.Function, name, fn.nodeType);
	fnSym.exportName = name;
	fnSym.declNode = fn;
	fnSym.location = loc;
	fn.resolvedSym = fnSym;
	decls.push(fn);
	methods.thunks.set(sym, fnSym);
	return fnSym;
}

function closurePair(fn: Node, t: Type, loc: SourceLocation): Node {
	const pair = makeTypedObjectLiteral(["fn", "env"], [fn, makeNull(loc)], t, loc);
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	return pair;
}

function isClosureThunkConv(d: HiddenStdConvData): boolean {
	const inner = d.convExpr.nodeType;
	return d.convType.kind == TypeKind.Function && d.convType.callConv == CallingConvention.CcClosure
		&& inner != null && inner.kind == TypeKind.Function && inner.callConv != CallingConvention.CcClosure;
}

function arityAdapter(d: HiddenStdConvData, paramSyms: Symbol[], ctx: TransformContext, adapterDecls: Node[], loc: SourceLocation): Node {
	const call = d.convExpr.data as CallExprData;
	const sourceType = call.callee.nodeType!;
	const adapteeType = closureStorageType(sourceType);
	const adaptee = sourceType.callConv == CallingConvention.CcClosure ? call.callee : closurePair(call.callee, adapteeType, loc);
	const thunkName = freshTemp(ctx, "arity");
	const envDecl = makeInterfaceDeclFromTypes(thunkName + "Env", [ADAPTEE_FIELD], [""], [adapteeType], loc);
	const envType = envDecl.nodeType!;
	envType.typeFlags = envType.typeFlags.incl(TypeFlag.ArityAdapter);
	const envSym = mintSym(ctx, SymbolKind.Interface, envType.typeName, createRef(envType));
	envSym.declNode = envDecl;
	envSym.location = loc;
	envType.sym = envSym;
	adapterDecls.push(envDecl);

	const envParam = newLoweredSym(ctx, SymbolKind.Parameter, "_envP", createPtr(voidType()));
	const envCast = createNode(NodeKind.TypeAssertion, { asExpr: makeTypedIdentResolved(envParam, null, loc), asType: envType.typeName }, syntheticToken(loc));
	envCast.nodeType = createPtr(envType);
	const envRead = makeHiddenDeref(envCast, loc);
	envRead.nodeType = envType;
	const callee = makeMember(envRead, ADAPTEE_FIELD, loc);
	callee.nodeType = adapteeType;
	callee.resolvedSym = newLoweredSym(ctx, SymbolKind.Property, ADAPTEE_FIELD, adapteeType);
	const thunkParams: Symbol[] = [];
	for (const sym of paramSyms) thunkParams.push(sym);
	thunkParams.push(envParam);
	const thunkSym = adapterThunk(ctx, thunkName, thunkParams, callee, d, adapterDecls, loc);

	const env = makeTypedObjectLiteral([ADAPTEE_FIELD], [adaptee], createRef(envType), loc);
	const pair = makeTypedObjectLiteral(["fn", "env"], [makeTypedIdentResolved(thunkSym, d.convType, loc), env], d.convType, loc);
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	return pair;
}

function jsArityAdapter(d: HiddenStdConvData, paramSyms: Symbol[], ctx: TransformContext, adapterDecls: Node[], loc: SourceLocation): Node {
	const source = (d.convExpr.data as CallExprData).callee;
	const sourceParam = newLoweredSym(ctx, SymbolKind.Parameter, "source", source.nodeType);
	const thunkParams: Symbol[] = [sourceParam];
	for (const sym of paramSyms) thunkParams.push(sym);
	const thunkSym = adapterThunk(ctx, freshTemp(ctx, "arity"), thunkParams, makeTypedIdentResolved(sourceParam, source.nodeType, loc), d, adapterDecls, loc);
	const adapted = makeCall(runtimeRef("msClosureAdapt", loc), [source, makeTypedIdentResolved(thunkSym, thunkSym.symbolType, loc)], loc);
	adapted.nodeType = d.convType;
	return adapted;
}

function adapterThunk(ctx: TransformContext, name: string, params: Symbol[], callee: Node, d: HiddenStdConvData, adapterDecls: Node[], loc: SourceLocation): Symbol {
	const adapted = makeCall(callee, (d.convExpr.data as CallExprData).arguments, loc);
	adapted.nodeType = d.convExpr.nodeType;
	const slotReturn = d.convType.typeReturn != null ? d.convType.typeReturn : voidType();
	const body = makeBlock([slotReturn.kind == TypeKind.Void ? makeExprStmt(adapted, loc) : makeReturn(adapted, loc)], loc);
	const paramTypes: string[] = [];
	const types: Type[] = [];
	const names: string[] = [];
	for (const p of params) {
		paramTypes.push(p.name == "_envP" ? "void*" : "");
		types.push(p.symbolType!);
		names.push(p.name);
	}
	const thunk = makeFnDecl(name, params, paramTypes, body, "", "", loc);
	thunk.nodeType = createFunction(types, names, slotReturn);
	const thunkSym = mintSym(ctx, SymbolKind.Function, name, thunk.nodeType);
	thunkSym.declNode = thunk;
	thunkSym.location = loc;
	thunk.resolvedSym = thunkSym;
	adapterDecls.push(thunk);
	return thunkSym;
}
