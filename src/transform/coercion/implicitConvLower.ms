// Implicit conversion lowering — the checker marks T → Maybe<T>, named
// function → closure and T → Borrow<T> as hidden conversions; this turns each into
// what every later pass reads: the `{ value, present }` carrier, the `{ fn, env }`
// pair and the address of the borrowed place.

import { Node, NodeKind, NodeFlag, TypeKind, TypeFlag, Type, Symbol, SymbolKind, SourceLocation, CallingConvention, HiddenStdConvData, HiddenDerefData, MemberExprData, MethodDeclData, DecoratedDeclData, ExportDeclData, ProgramData, CallExprData, ArrayLiteralData, createNode } from "../../ast/node";
import { isMaybeType, closureStorageType, createFunction, createPtr, createRef, createArray, unknownType, voidType, booleanType } from "../../checker/types";
import { isPureRead } from "../../checker/callResolve";
import { isAssignable } from "../../checker/compat";
import { dispatchEntryFor, dispatchOverridesFor, DispMethodEntry, isGenericFn, stripReceiverParam } from "../../checker/context";
import { mangledFunctionName, buildModuleNameRoots } from "../../codegen/c/names";
import { TransformContext, mintSym, newLoweredSym, freshTemp } from "../context";
import { walkNode } from "../walker";
import { compilerProcRef, makeNull, makeTypedObjectLiteral, makeHiddenAddr, makeHiddenDeref, makeTypedIdentResolved, makeMember, makeCall, makeReturn, makeExprStmt, makeBlock, makeFnDecl, makeInterfaceDeclFromTypes, makeIf, makeBinary, makeIdent, makeString, syntheticToken } from "../util";
import { wrapMaybeValue } from "../maybeCarrier";
import { staticCallee } from "../lowering/extensionMethodLower";

type MethodValues = { thunks: HashMap<Symbol, Symbol>, selectors: HashMap<Symbol, Symbol>, pickers: HashMap<Symbol, Symbol>, runners: HashMap<Symbol, Symbol> };

import { ADAPTEE_FIELD } from "../../raiser/marshal";

export function lowerImplicitConv(program: Node, ctx: TransformContext): Node {
	const adapterDecls: Node[] = [];
	const methods: MethodValues = { thunks: new HashMap<Symbol, Symbol>(), selectors: new HashMap<Symbol, Symbol>(), pickers: new HashMap<Symbol, Symbol>(), runners: new HashMap<Symbol, Symbol>() };
	const result = walkNode(program, (node: Node): Node => lowerImplicitConvNode(node, ctx, adapterDecls, methods));
	if (adapterDecls.length == 0 || result.kind != NodeKind.Program) return result;
	const d = result.data as ProgramData;
	for (const s of d.programStmts) adapterDecls.push(s);
	result.data = { programStmts: adapterDecls };
	return result;
}

function lowerImplicitConvNode(node: Node, ctx: TransformContext, adapterDecls: Node[], methods: MethodValues): Node {
	if (node.kind == NodeKind.CallExpr && node.flags.has(NodeFlag.Rebound)) return lowerRebound(node, ctx, adapterDecls, methods);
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
	return read.kind == NodeKind.MemberExpr ? methodDeclOf(read.resolvedSym) : null;
}

function methodDeclOf(sym: Symbol | null): MethodDeclData | null {
	let decl = sym != null ? sym.declNode : null;
	if (sym != null && sym.instantiatedFrom != null && (decl == null || decl.kind != NodeKind.MethodDecl)) decl = sym.instantiatedFrom.declNode;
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
	if (sym.instantiatedFrom == null && isGenericFn(methodOf(d.convExpr)!.methodFlags)) {
		throw new Error("internal: the method value '" + sym.name + "' reached lowering without the type arguments of its method");
	}
	if (methodOf(d.convExpr)!.methodIsStatic) {
		const fn = ctx.jsBackend ? staticCallee(member.object, sym, loc) : makeTypedIdentResolved(sym, sym.symbolType, loc);
		return closurePair(fn, d.convType, loc);
	}
	if (ctx.jsBackend) return jsMethodValue(node, member, sym, d.convType, loc, ctx);
	let receiver = member.object;
	while (receiver.kind == NodeKind.HiddenDeref) receiver = (receiver.data as HiddenDerefData).expr;
	if (node.flags.has(NodeFlag.DirectMethod)) return methodPair(sym, receiver, d.convType, ctx, decls, methods, loc);
	return selectedMethodPair(sym, receiver, d.convType, ctx, decls, methods, loc);
}

function jsMethodValue(node: Node, member: MemberExprData, sym: Symbol, t: Type, loc: SourceLocation, ctx: TransformContext): Node {
	const call = sym.instantiatedFrom != null
		? makeCall(compilerProcRef(ctx, "msInstanceMethodValue", loc), [member.object, makeTypedIdentResolved(sym, sym.symbolType, loc)], loc)
		: node.flags.has(NodeFlag.DirectMethod)
			? makeCall(compilerProcRef(ctx, "msSuperMethodValue", loc), [member.object, makeMember(makeIdent("super", loc), member.property, loc)], loc)
			: makeCall(compilerProcRef(ctx, "msMethodValue", loc), [member.object, makeString(member.property, loc)], loc);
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
	const overrides = overridesOf(sym, ctx);
	if (overrides.length == 0) return methodPair(sym, receiver, t, ctx, decls, methods, loc);
	const selector = methodSelector(sym, overrides, t, ctx, decls, methods, false, loc);
	const call = makeCall(makeTypedIdentResolved(selector, selector.symbolType, loc), [receiver], loc);
	call.nodeType = t;
	return call;
}

function overridesOf(sym: Symbol, ctx: TransformContext): DispMethodEntry[] {
	const entry = dispatchEntryFor(ctx.checkerCtx.dispatchRegistry, sym.instantiatedFrom != null ? sym.instantiatedFrom : sym);
	if (entry == null || entry.overloaded) return [];
	const found = dispatchOverridesFor(ctx.checkerCtx.dispatchRegistry, entry.classSym, entry.methodName);
	if (sym.instantiatedFrom == null) return found;
	const receiverType = sym.symbolType!.typeChildren[0];
	return found.filter((ov: DispMethodEntry): boolean => isAssignable(ov.sym.symbolType!.typeChildren[0], receiverType));
}

function classTest(subject: Symbol, receiverType: Type, ov: DispMethodEntry, loc: SourceLocation): Node {
	const cls = createNode(NodeKind.Identifier, { name: ov.classSym.name }, syntheticToken(loc));
	cls.resolvedSym = ov.classSym;
	cls.nodeType = ov.classSym.symbolType;
	cls.flags = cls.flags.incl(NodeFlag.Sem);
	const test = makeBinary(makeTypedIdentResolved(subject, receiverType, loc), "instanceof", cls, loc);
	test.nodeType = booleanType();
	return test;
}

// The method a read of `sym` on a receiver of class C names is chosen by the receiver's class, as a
// property read is; with `rebind` the chosen method is bound to a second receiver instead.
function methodSelector(sym: Symbol, overrides: DispMethodEntry[], t: Type, ctx: TransformContext, decls: Node[], methods: MethodValues, rebind: boolean, loc: SourceLocation): Symbol {
	const cache = rebind ? methods.pickers : methods.selectors;
	const held = cache.get(sym);
	if (held != null) return held;
	const receiverType = sym.symbolType!.typeChildren[0];
	const receiver = newLoweredSym(ctx, SymbolKind.Parameter, "receiver", receiverType);
	const target = rebind ? newLoweredSym(ctx, SymbolKind.Parameter, "target", receiverType) : receiver;
	const stmts: Node[] = [];
	for (const ov of overrides) {
		const pick = methodPair(ov.sym, makeTypedIdentResolved(target, receiverType, loc), t, ctx, decls, methods, loc);
		stmts.push(makeIf(classTest(receiver, receiverType, ov, loc), makeBlock([makeReturn(pick, loc)], loc), null, loc));
	}
	stmts.push(makeReturn(methodPair(sym, makeTypedIdentResolved(target, receiverType, loc), t, ctx, decls, methods, loc), loc));
	const name = freshTemp(ctx, rebind ? "methodOn" : "methodOf");
	const params = rebind ? [receiver, target] : [receiver];
	const fnType = createFunction(rebind ? [receiverType, receiverType] : [receiverType], rebind ? ["receiver", "target"] : ["receiver"], t);
	const fn = makeFnDecl(name, params, rebind ? ["", ""] : [""], makeBlock(stmts, loc), "", "", loc);
	fn.nodeType = fnType;
	const fnSym = mintSym(ctx, SymbolKind.Function, name, fnType);
	fnSym.declNode = fn;
	fnSym.location = loc;
	fn.resolvedSym = fnSym;
	decls.push(fn);
	cache.set(sym, fnSym);
	return fnSym;
}

function directMethodCall(sym: Symbol, args: Node[], returned: Type, loc: SourceLocation): Node {
	const callee = makeTypedIdentResolved(sym, sym.symbolType, loc);
	callee.flags = callee.flags.incl(NodeFlag.DirectMethod);
	const call = makeCall(callee, args, loc);
	call.nodeType = returned;
	return call;
}

function receiverCast(from: Symbol, fromType: Type, to: Type, loc: SourceLocation): Node {
	const cast = createNode(NodeKind.TypeAssertion, { asExpr: makeTypedIdentResolved(from, fromType, loc), asType: "" }, syntheticToken(loc));
	cast.nodeType = to;
	return cast;
}

// `t.m.call(o, …)` where `t` may be of a class that overrides `m`, or is not a plain read: the
// method `t` selects runs on `o`.
function methodRunner(sym: Symbol, overrides: DispMethodEntry[], ctx: TransformContext, decls: Node[], methods: MethodValues, loc: SourceLocation): Symbol {
	const held = methods.runners.get(sym);
	if (held != null) return held;
	const method = sym.symbolType!;
	const receiverType = method.typeChildren[0];
	const returned = method.typeReturn != null ? method.typeReturn : voidType();
	const target = newLoweredSym(ctx, SymbolKind.Parameter, "target", receiverType);
	const subject = newLoweredSym(ctx, SymbolKind.Parameter, "subject", receiverType);
	const params: Symbol[] = [target, subject];
	const types: Type[] = [receiverType, receiverType];
	const names: string[] = ["target", "subject"];
	const paramTypes: string[] = ["", ""];
	for (let i = 1; i < method.typeChildren.length; i += 1) {
		const param = newLoweredSym(ctx, SymbolKind.Parameter, "a" + String(i), method.typeChildren[i]);
		params.push(param);
		types.push(method.typeChildren[i]);
		names.push(param.name);
		paramTypes.push("");
	}
	const argsFor = (receiver: Node): Node[] => {
		const args: Node[] = [receiver];
		for (let i = 2; i < params.length; i += 1) args.push(makeTypedIdentResolved(params[i], types[i], loc));
		return args;
	};
	const finish = (call: Node): Node => returned.kind == TypeKind.Void ? makeBlock([makeExprStmt(call, loc), makeReturn(null, loc)], loc) : makeBlock([makeReturn(call, loc)], loc);
	const stmts: Node[] = [];
	for (const ov of overrides) {
		const ovReceiver = ov.sym.symbolType!.typeChildren[0];
		const call = directMethodCall(ov.sym, argsFor(receiverCast(subject, receiverType, ovReceiver, loc)), returned, loc);
		stmts.push(makeIf(classTest(target, receiverType, ov, loc), finish(call), null, loc));
	}
	const last = directMethodCall(sym, argsFor(makeTypedIdentResolved(subject, receiverType, loc)), returned, loc);
	stmts.push(returned.kind == TypeKind.Void ? makeExprStmt(last, loc) : makeReturn(last, loc));
	const name = freshTemp(ctx, "methodRun");
	const fn = makeFnDecl(name, params, paramTypes, makeBlock(stmts, loc), "", "", loc);
	fn.nodeType = createFunction(types, names, returned);
	const fnSym = mintSym(ctx, SymbolKind.Function, name, fn.nodeType);
	fnSym.declNode = fn;
	fnSym.location = loc;
	fn.resolvedSym = fnSym;
	decls.push(fn);
	methods.runners.set(sym, fnSym);
	return fnSym;
}

function lowerRebound(node: Node, ctx: TransformContext, decls: Node[], methods: MethodValues): Node {
	const loc = node.location;
	const d = node.data as CallExprData;
	const sym = node.resolvedSym;
	const method = methodDeclOf(sym);
	const bound = node.flags.has(NodeFlag.Bound);
	const valueType = node.nodeType!;
	const subject = d.callee;
	if (method == null) {
		if (!bound) throw new Error("internal: a rebound call reached lowering without the method it names");
		return lowerFunctionBind(subject, d.arguments, valueType, ctx, decls, loc);
	}
	const member = subject.data as MemberExprData;
	const valueSlot = closureStorageType(method.methodIsStatic ? sym!.symbolType! : stripReceiverParam(sym!.symbolType!));
	if (method.methodIsStatic) {
		const lead = d.arguments.slice(bound ? 0 : 1);
		if (!bound) throw new Error("internal: a rebound call of static method '" + sym!.name + "' was not folded into a plain call");
		if (ctx.jsBackend) return jsBind(staticCallee(member.object, sym!, loc), makeNull(loc), lead, valueType, loc, ctx);
		return boundClosure(closurePair(makeTypedIdentResolved(sym!, sym!.symbolType, loc), valueSlot, loc), valueSlot, valueType, lead, ctx, decls, loc);
	}
	const thisArg = d.arguments[0];
	const rest = d.arguments.slice(1);
	if (sym!.instantiatedFrom != null && ctx.jsBackend) {
		const fn = makeTypedIdentResolved(sym!, sym!.symbolType, loc);
		if (bound) return jsBind(fn, makeNull(loc), d.arguments, valueType, loc, ctx);
		const call = makeCall(fn, d.arguments, loc);
		call.nodeType = valueType;
		return call;
	}
	if (ctx.jsBackend) {
		subject.resolvedSym = sym;
		subject.nodeType = sym!.symbolType;
		if (bound) return jsBind(subject, thisArg, rest, valueType, loc, ctx);
		const list = createNode(NodeKind.ArrayLiteral, { elements: rest } as ArrayLiteralData, syntheticToken(loc));
		list.nodeType = createArray(unknownType());
		const call = makeCall(compilerProcRef(ctx, "msFnApply", loc), [subject, thisArg, list], loc);
		call.nodeType = valueType;
		return call;
	}
	let receiver = member.object;
	while (receiver.kind == NodeKind.HiddenDeref) receiver = (receiver.data as HiddenDerefData).expr;
	const overrides = overridesOf(sym!, ctx);
	const direct = overrides.length == 0 && isPureRead(receiver);
	if (bound) {
		const pair = direct
			? methodPair(sym!, thisArg, valueSlot, ctx, decls, methods, loc)
			: methodPicked(sym!, overrides, receiver, thisArg, valueSlot, ctx, decls, methods, loc);
		return boundClosure(pair, valueSlot, valueType, rest, ctx, decls, loc);
	}
	if (direct) return directMethodCall(sym!, [thisArg, ...rest], valueType, loc);
	const runner = methodRunner(sym!, overrides, ctx, decls, methods, loc);
	const call = makeCall(makeTypedIdentResolved(runner, runner.symbolType, loc), [receiver, thisArg, ...rest], loc);
	call.nodeType = valueType;
	return call;
}

// `f.bind(x, …)` on a function value is a new function value of the remaining parameters; `x` is ignored
// as in JS, because a function value has no `this`.
function lowerFunctionBind(subject: Node, lead: Node[], valueType: Type, ctx: TransformContext, decls: Node[], loc: SourceLocation): Node {
	if (ctx.jsBackend) return jsBind(subject, makeNull(loc), lead, valueType, loc, ctx);
	const own = subject.nodeType!;
	const adapteeType = closureStorageType(own);
	const adaptee = own.callConv == CallingConvention.CcClosure ? subject : closurePair(subject, adapteeType, loc);
	return boundClosure(adaptee, adapteeType, valueType, lead, ctx, decls, loc);
}

function methodPicked(sym: Symbol, overrides: DispMethodEntry[], receiver: Node, thisArg: Node, t: Type, ctx: TransformContext, decls: Node[], methods: MethodValues, loc: SourceLocation): Node {
	const picker = methodSelector(sym, overrides, t, ctx, decls, methods, true, loc);
	const call = makeCall(makeTypedIdentResolved(picker, picker.symbolType, loc), [receiver, thisArg], loc);
	call.nodeType = t;
	return call;
}

function jsBind(fn: Node, thisArg: Node, lead: Node[], t: Type, loc: SourceLocation, ctx: TransformContext): Node {
	if (lead.length == 0) {
		const call = makeCall(compilerProcRef(ctx, "msFnBind", loc), [fn, thisArg], loc);
		call.nodeType = t;
		return call;
	}
	const list = createNode(NodeKind.ArrayLiteral, { elements: lead } as ArrayLiteralData, syntheticToken(loc));
	list.nodeType = createArray(unknownType());
	const call = makeCall(compilerProcRef(ctx, "msFnBindArgs", loc), [fn, thisArg, list], loc);
	call.nodeType = t;
	return call;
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
	const name = "msMv_" + mangledFunctionName(buildModuleNameRoots(), sym, sym.name, sym.overloadIdx);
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

function leadField(i: int32): string {
	return "$lead" + String(i);
}

function adapteeEnvType(ctx: TransformContext, thunkName: string, adapteeType: Type, lead: Type[], adapterDecls: Node[], arity: boolean, loc: SourceLocation): Type {
	const names: string[] = [ADAPTEE_FIELD];
	const types: Unowned<Type>[] = [adapteeType];
	for (let i = 0; i < lead.length; i += 1) {
		names.push(leadField(i));
		types.push(lead[i]);
	}
	const annotations: string[] = [];
	for (const name of names) annotations.push("");
	const envDecl = makeInterfaceDeclFromTypes(thunkName + "Env", names, annotations, types, loc);
	const envType = envDecl.nodeType!;
	if (arity) envType.typeFlags = envType.typeFlags.incl(TypeFlag.ArityAdapter);
	const envSym = mintSym(ctx, SymbolKind.Interface, envType.typeName, createRef(envType));
	envSym.declNode = envDecl;
	envSym.location = loc;
	envType.sym = envSym;
	adapterDecls.push(envDecl);
	return envType;
}

function envFieldRead(envParam: Symbol, envType: Type, field: string, fieldType: Type, ctx: TransformContext, loc: SourceLocation): Node {
	const envCast = createNode(NodeKind.TypeAssertion, { asExpr: makeTypedIdentResolved(envParam, null, loc), asType: envType.typeName }, syntheticToken(loc));
	envCast.nodeType = createPtr(envType);
	const envRead = makeHiddenDeref(envCast, loc);
	envRead.nodeType = envType;
	const read = makeMember(envRead, field, loc);
	read.nodeType = fieldType;
	read.resolvedSym = newLoweredSym(ctx, SymbolKind.Property, field, fieldType);
	return read;
}

function adapteeThunk(ctx: TransformContext, thunkName: string, envType: Type, adapteeType: Type, lead: Type[], params: Symbol[], args: Node[], callType: Type, slotReturn: Type, adapterDecls: Node[], loc: SourceLocation): Symbol {
	const envParam = newLoweredSym(ctx, SymbolKind.Parameter, "_envP", createPtr(voidType()));
	const callee = envFieldRead(envParam, envType, ADAPTEE_FIELD, adapteeType, ctx, loc);
	const thunkParams: Symbol[] = [];
	for (const sym of params) thunkParams.push(sym);
	thunkParams.push(envParam);
	const callArgs: Node[] = [];
	for (let i = 0; i < lead.length; i += 1) callArgs.push(envFieldRead(envParam, envType, leadField(i), lead[i], ctx, loc));
	for (const arg of args) callArgs.push(arg);
	return adapterThunk(ctx, thunkName, thunkParams, callee, callArgs, callType, slotReturn, adapterDecls, loc);
}

function arityAdapter(d: HiddenStdConvData, paramSyms: Symbol[], ctx: TransformContext, adapterDecls: Node[], loc: SourceLocation): Node {
	const call = d.convExpr.data as CallExprData;
	const sourceType = call.callee.nodeType!;
	const adapteeType = closureStorageType(sourceType);
	const adaptee = sourceType.callConv == CallingConvention.CcClosure ? call.callee : closurePair(call.callee, adapteeType, loc);
	const thunkName = freshTemp(ctx, "arity");
	const envType = adapteeEnvType(ctx, thunkName, adapteeType, [], adapterDecls, true, loc);
	const slotReturn = d.convType.typeReturn != null ? d.convType.typeReturn : voidType();
	const thunkSym = adapteeThunk(ctx, thunkName, envType, adapteeType, [], paramSyms, call.arguments, d.convExpr.nodeType!, slotReturn, adapterDecls, loc);
	const env = makeTypedObjectLiteral([ADAPTEE_FIELD], [adaptee], createRef(envType), loc);
	const pair = makeTypedObjectLiteral(["fn", "env"], [makeTypedIdentResolved(thunkSym, d.convType, loc), env], d.convType, loc);
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	return pair;
}

// A new function value of the parameters `lead` leaves, that runs `adaptee` with the `lead` arguments
// first and compares unequal to every other: its environment is a fresh object holding the adaptee and
// the leading arguments, where a method value's environment is its receiver.
function boundClosure(adaptee: Node, adapteeType: Type, t: Type, lead: Node[], ctx: TransformContext, adapterDecls: Node[], loc: SourceLocation): Node {
	const thunkName = freshTemp(ctx, "bound");
	const leadTypes: Type[] = [];
	for (let i = 0; i < lead.length; i += 1) leadTypes.push(adapteeType.typeChildren[i]);
	const envType = adapteeEnvType(ctx, thunkName, adapteeType, leadTypes, adapterDecls, false, loc);
	const params: Symbol[] = [];
	const args: Node[] = [];
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		const param = newLoweredSym(ctx, SymbolKind.Parameter, "a" + String(i), t.typeChildren[i]);
		params.push(param);
		args.push(makeTypedIdentResolved(param, t.typeChildren[i], loc));
	}
	const returned = t.typeReturn != null ? t.typeReturn : voidType();
	const thunkSym = adapteeThunk(ctx, thunkName, envType, adapteeType, leadTypes, params, args, returned, returned, adapterDecls, loc);
	const fields: string[] = [ADAPTEE_FIELD];
	for (let i = 0; i < lead.length; i += 1) fields.push(leadField(i));
	const env = makeTypedObjectLiteral(fields, [adaptee, ...lead], createRef(envType), loc);
	const pair = makeTypedObjectLiteral(["fn", "env"], [makeTypedIdentResolved(thunkSym, t, loc), env], t, loc);
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	return pair;
}

function jsArityAdapter(d: HiddenStdConvData, paramSyms: Symbol[], ctx: TransformContext, adapterDecls: Node[], loc: SourceLocation): Node {
	const source = (d.convExpr.data as CallExprData).callee;
	const sourceParam = newLoweredSym(ctx, SymbolKind.Parameter, "source", source.nodeType);
	const thunkParams: Symbol[] = [sourceParam];
	for (const sym of paramSyms) thunkParams.push(sym);
	const call = d.convExpr.data as CallExprData;
	const slotReturn = d.convType.typeReturn != null ? d.convType.typeReturn : voidType();
	const thunkSym = adapterThunk(ctx, freshTemp(ctx, "arity"), thunkParams, makeTypedIdentResolved(sourceParam, source.nodeType, loc), call.arguments, d.convExpr.nodeType!, slotReturn, adapterDecls, loc);
	const adapted = makeCall(compilerProcRef(ctx, "msClosureAdapt", loc), [source, makeTypedIdentResolved(thunkSym, thunkSym.symbolType, loc)], loc);
	adapted.nodeType = d.convType;
	return adapted;
}

function adapterThunk(ctx: TransformContext, name: string, params: Symbol[], callee: Node, args: Node[], callType: Type, slotReturn: Type, adapterDecls: Node[], loc: SourceLocation): Symbol {
	const adapted = makeCall(callee, args, loc);
	adapted.nodeType = callType;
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
