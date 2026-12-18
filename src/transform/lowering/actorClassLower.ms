// Actor lowering for the Raiser — an `actor` becomes a class whose message methods post a
// job to the mailbox runtime in std/core/promise instead of running at once.
//
// The VM has one thread, so an actor needs no state and handle split: the instance is the
// state, `pid` is a field filled from the pid table when the instance is built, and a
// message method keeps its symbol, its parameters and its `this`, and returns the reply
// future its callers already see in its type. The body moves into a closure the mailbox
// runs one message at a time, after the sender's turn.
//
//   void method        msActorPost(this.pid, () => { body }); an awaited call (its `$reply` argument is true)
//                      posts a CALL whose reply settles when the body has run
//
// A body that awaits runs in async closures and the mailbox waits for it before the next
// message, so a suspended actor keeps its place. `onTerminate`, `onExit` and `onDown` register with
// the pid once the constructor exists, after the pid and before the field defaults.

import {
	Node, NodeKind, SourceLocation, createNode,
	ActorDeclData, ClassDeclData, MethodDeclData, DecoratedDeclData, ExportDeclData,
	ProgramData, BlockStmtData, ExprStmtData, BinaryExprData, MemberExprData, ConstructorDeclData,
	Symbol, SymbolKind, Type, TypeKind,
} from "../../ast/node";
import { TransformContext, newLoweredSym, freshOwnedSym, mintSym } from "../context";
import { makeString, makeCall, makeBlock, makeTryFinally, makeExprStmt, makeReturn, makeMember, makeIdentResolved, makeTypedIdentResolved, makeLocalDecl, makeIf, compilerProcRef, syntheticToken } from "../util";
import { createFunction, createClosureType, createPromise, createSink, isCountedRef, isAtomicRef, unwrapRefNullUnion, voidType, booleanType, getSysType, isAwaitable, awaitedType } from "../../checker/types";
import { routineFlagSet, RoutineFlag, setFlag, SymbolFlag } from "../../checker/symbol";
import { bodyAwaits } from "../../ast/visitor";

function methodOf(member: Node): Node | null {
	if (member.kind == NodeKind.MethodDecl) return member;
	if (member.kind == NodeKind.DecoratedDecl) {
		const inner = (member.data as DecoratedDeclData).decoratedNode;
		if (inner != null && inner.kind == NodeKind.MethodDecl) return inner;
	}
	return null;
}

function isHook(name: string): boolean {
	return name == "onTerminate" || name == "onExit" || name == "onDown" || name == "onIdle";
}

function suspends(md: MethodDeclData): boolean {
	return routineFlagSet(md.methodFlags).has(RoutineFlag.Async) || bodyAwaits(md.methodBody);
}

function makeArrow(params: Symbol[], paramTypes: Type[], body: Node, ret: Type, isAsync: boolean, loc: SourceLocation): Node {
	const names: string[] = [];
	for (const p of params) names.push(p.name);
	const arrow = createNode(NodeKind.ArrowFunction, {
		arrowParams: names,
		arrowParamTypes: [] as string[],
		arrowBody: body,
		arrowFlags: isAsync ? "async" : "",
		arrowReturnType: "",
		arrowDefaults: [] as Node[],
	}, syntheticToken(loc));
	arrow.nodeType = createClosureType(paramTypes, names, ret);
	arrow.paramSyms = params;
	return arrow;
}

function typedCall(name: string, args: Node[], t: Type, loc: SourceLocation, ctx: TransformContext): Node {
	const call = makeCall(compilerProcRef(ctx, name, loc), args, loc);
	call.nodeType = t;
	return call;
}

function pidOf(thisSym: Symbol, loc: SourceLocation): Node {
	const pid = makeMember(makeIdentResolved(thisSym, loc), "pid", loc);
	pid.nodeType = getSysType(TypeKind.Int64);
	return pid;
}

// The proxy takes a counted argument as `sink`, as the message does on C (keptByReply, boxedIntoMsg): the call hands
// its count to the message, whose closure releases it once the job has run, so a `move`d argument the actor keeps
// is owned by the actor and not also by the caller's scope.
function messageOwns(t: Type): boolean {
	if (t.kind == TypeKind.Sink) return false;
	const inner = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	if (inner == null) return false;
	if (inner.kind == TypeKind.Array) return true;
	return inner.kind == TypeKind.Ref && isCountedRef(inner) && !isAtomicRef(inner);
}

function implOf(method: Node, waits: boolean, bodyRet: Type, impls: Node[], ctx: TransformContext): Symbol {
	const md = method.data as MethodDeclData;
	const declared = method.nodeType!;
	const implName = `${md.methodName}$impl`;
	const implNode = createNode(NodeKind.FunctionDecl, {
		fnName: implName,
		params: md.methodParams,
		fnParamTypes: md.methodParamTypes,
		fnBody: md.methodBody,
		fnFlags: waits ? "async" : "",
		fnReturnType: md.methodReturnType,
		fnDefaults: [],
		nativeName: "",
		nameLocation: md.nameLocation,
	}, syntheticToken(method.location));
	implNode.nodeType = createFunction(declared.typeChildren, declared.typeNames, bodyRet);
	implNode.typeExprs = method.typeExprs;
	implNode.paramLocations = method.paramLocations;
	implNode.paramSyms = method.paramSyms;
	const implSym = mintSym(ctx, SymbolKind.Function, implName, implNode.nodeType);
	implNode.resolvedSym = implSym;
	impls.push(implNode);
	ctx.actorImpls.set(method.resolvedSym!, implSym);
	return implSym;
}

// The body runs through its implementation routine, the one a self-call reaches directly.
function runBody(implSym: Symbol, thisSym: Symbol, params: Symbol[], waits: boolean, held: Type, bodyRet: Type, isVoid: boolean, loc: SourceLocation): Node {
	const args: Node[] = [makeIdentResolved(thisSym, loc)];
	for (const p of params) args.push(makeIdentResolved(p, loc));
	const call = makeCall(makeTypedIdentResolved(implSym, null, loc), args, loc);
	call.nodeType = bodyRet;
	let value = call;
	if (waits) {
		value = createNode(NodeKind.AwaitExpr, { awaitArg: call }, syntheticToken(loc));
		value.nodeType = held;
	}
	return makeBlock([isVoid ? makeExprStmt(value, loc) : makeReturn(value, loc)], loc);
}

function proxify(method: Node, impls: Node[], ctx: TransformContext): void {
	const md = method.data as MethodDeclData;
	const loc = method.location;
	if (method.paramSyms == null || method.paramSyms.length == 0 || method.nodeType == null) {
		throw new Error(`internal: actor method '${md.methodName}' reached lowering without its receiver symbol or its type`);
	}
	const declared = method.nodeType;
	const declaredRet = declared.typeReturn != null ? declared.typeReturn : voidType();
	const isVoid = md.methodReturnType == "" || md.methodReturnType == "void";
	const waits = suspends(md);
	const held = isVoid ? voidType() : (isAwaitable(declaredRet) ? awaitedType(declaredRet)! : declaredRet);
	const bodyRet = waits ? createPromise(held) : held;
	const implSym = implOf(method, waits, bodyRet, impls, ctx);
	const ownParams: Symbol[] = [];
	const sunk: Type[] = [];
	for (let i = 0; i < method.paramSyms.length; i += 1) {
		const p = method.paramSyms[i];
		const t = p.symbolType!;
		const own = i >= 1 && messageOwns(t) ? createSink(t) : t;
		ownParams.push(mintSym(ctx, SymbolKind.Parameter, p.name, own));
		sunk.push(own === t && i < declared.typeChildren.length ? declared.typeChildren[i] : own);
	}
	method.paramSyms = ownParams;
	const thisSym = ownParams[0];
	const original = runBody(implSym, thisSym, ownParams.slice(1), waits, held, bodyRet, isVoid, loc);
	const stmts: Node[] = [];
	if (isVoid) {
		const replyParam = mintSym(ctx, SymbolKind.Parameter, "$reply", booleanType());
		const runSym = freshOwnedSym(ctx, "run", createClosureType([], [], waits ? createPromise(voidType()) : voidType()));
		const promised = createPromise(voidType());
		const replySym = freshOwnedSym(ctx, "reply", promised);
		const ran = makeCall(makeIdentResolved(runSym, loc), [], loc);
		ran.nodeType = waits ? promised : voidType();
		let ranValue = ran;
		if (waits) {
			ranValue = createNode(NodeKind.AwaitExpr, { awaitArg: ran }, syntheticToken(loc));
			ranValue.nodeType = voidType();
		}
		const settle = typedCall("msActorReplySettle", [makeIdentResolved(replySym, loc)], voidType(), loc, ctx);
		const callJob = makeArrow([], [], makeBlock([makeExprStmt(ranValue, loc), makeExprStmt(settle, loc)], loc), waits ? promised : voidType(), waits, loc);
		const callPost = typedCall(waits ? "msActorPostCallAsync" : "msActorPostCall", [pidOf(thisSym, loc), callJob, makeIdentResolved(replySym, loc)], voidType(), loc, ctx);
		const awaited = makeBlock([
			makeLocalDecl(replySym, typedCall("msActorReplyNew", [], promised, loc, ctx), promised, loc),
			makeExprStmt(callPost, loc),
			makeReturn(makeIdentResolved(replySym, loc), loc),
		], loc);
		const sendPost = typedCall(waits ? "msActorPostAsync" : "msActorPost", [pidOf(thisSym, loc), makeIdentResolved(runSym, loc)], voidType(), loc, ctx);
		stmts.push(makeLocalDecl(runSym, makeArrow([], [], original, waits ? promised : voidType(), waits, loc), runSym.symbolType!, loc));
		stmts.push(makeIf(makeTypedIdentResolved(replyParam, booleanType(), loc), awaited, null, loc));
		stmts.push(makeExprStmt(sendPost, loc));
		const proxyType = createFunction(sunk.concat([booleanType()]), declared.typeNames.concat(["$reply"]), promised);
		method.nodeType = proxyType;
		method.paramSyms = method.paramSyms.concat([replyParam]);
		md.methodParams = md.methodParams.concat(["$reply"]);
		md.methodParamTypes = md.methodParamTypes.concat(["boolean"]);
		if (method.paramLocations != null) method.paramLocations = method.paramLocations.concat([loc]);
		if (method.resolvedSym != null) {
			method.resolvedSym.symbolType = proxyType;
			setFlag(method.resolvedSym, SymbolFlag.ActorReplyProxy);
		}
		md.methodReturnType = "unknown";
	} else {
		const promised = createPromise(held);
		const replySym = freshOwnedSym(ctx, "reply", promised);
		const runSym = freshOwnedSym(ctx, "run", createClosureType([], [], bodyRet));
		const ran = makeCall(makeIdentResolved(runSym, loc), [], loc);
		ran.nodeType = bodyRet;
		let value = ran;
		if (waits) {
			value = createNode(NodeKind.AwaitExpr, { awaitArg: ran }, syntheticToken(loc));
			value.nodeType = held;
		}
		const settle = typedCall("msActorReplySettle", [makeIdentResolved(replySym, loc), value], voidType(), loc, ctx);
		const job = makeArrow([], [], makeBlock([makeExprStmt(settle, loc)], loc), waits ? createPromise(voidType()) : voidType(), waits, loc);
		const post = typedCall(waits ? "msActorPostCallAsync" : "msActorPostCall", [pidOf(thisSym, loc), job, makeIdentResolved(replySym, loc)], voidType(), loc, ctx);
		stmts.push(makeLocalDecl(replySym, typedCall("msActorReplyNew", [], promised, loc, ctx), promised, loc));
		stmts.push(makeLocalDecl(runSym, makeArrow([], [], original, bodyRet, waits, loc), runSym.symbolType!, loc));
		stmts.push(makeExprStmt(post, loc));
		stmts.push(makeReturn(makeIdentResolved(replySym, loc), loc));
		const proxyType = createFunction(sunk, declared.typeNames, promised);
		method.nodeType = proxyType;
		if (method.resolvedSym != null) method.resolvedSym.symbolType = proxyType;
		md.methodReturnType = "unknown";
	}
	md.methodBody = makeBlock(stmts, loc);
	md.methodFlags = "";
}

function addPidField(actorSym: Symbol | null): void {
	if (actorSym == null || actorSym.symbolType == null) throw new Error("internal: an actor reached lowering without its symbol type");
	const handle = actorSym.symbolType;
	const shape = handle.kind == TypeKind.Ref && handle.typeReturn != null ? handle.typeReturn : handle;
	shape.typeNames.push("pid");
	shape.typeChildren.push(getSysType(TypeKind.Int64));
}

function convert(node: Node, impls: Node[], ctx: TransformContext): void {
	const d = node.data as ActorDeclData;
	const loc = node.location;
	const pid = createNode(NodeKind.PropertyDecl, {
		propName: "pid",
		propType: "int64",
		propIsStatic: false,
		propIsReadonly: true,
		propVisibility: "",
		propInitializer: typedCall("msActorOpen", [makeString(d.actorName, loc)], getSysType(TypeKind.Int64), loc, ctx),
	}, syntheticToken(loc));
	pid.nodeType = getSysType(TypeKind.Int64);
	const body: Node[] = [pid];
	for (const member of d.actorBody) {
		const method = methodOf(member);
		if (method != null && !(method.data as MethodDeclData).methodIsStatic && !isHook((method.data as MethodDeclData).methodName)) proxify(method, impls, ctx);
		body.push(member);
	}
	addPidField(node.resolvedSym);
	node.resolvedSym!.symbolKind = SymbolKind.Class;
	ctx.actorClasses.push(node.resolvedSym!);
	node.kind = NodeKind.ClassDecl;
	node.data = {
		className: d.actorName,
		classDisplayName: d.actorName,
		classExtends: "",
		classBody: body,
		nameLocation: d.nameLocation,
		classImplements: [] as string[],
	} as ClassDeclData;
}

function declOf(stmt: Node): Node {
	if (stmt.kind == NodeKind.ExportDecl) return (stmt.data as ExportDeclData).exportedDecl;
	return stmt;
}

export function lowerActorClasses(program: Node, ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	ctx.actorClasses = [];
	const lowered: Node[] = [];
	const data = program.data as ProgramData;
	for (const stmt of data.programStmts) {
		const decl = declOf(stmt);
		if (decl != null && decl.kind == NodeKind.ActorDecl) {
			const impls: Node[] = [];
			convert(decl, impls, ctx);
			for (const impl of impls) lowered.push(impl);
		}
		lowered.push(stmt);
	}
	data.programStmts = lowered;
	return program;
}

function memberNamed(cd: ClassDeclData, kind: NodeKind, name: string): Node | null {
	for (const member of cd.classBody) {
		const method = methodOf(member);
		if (kind == NodeKind.MethodDecl && method != null && (method.data as MethodDeclData).methodName == name) return method;
		if (kind == NodeKind.ConstructorDecl && member.kind == NodeKind.ConstructorDecl) return member;
	}
	return null;
}

function isPidInit(stmt: Node): boolean {
	if (stmt.kind != NodeKind.ExprStmt) return false;
	const e = (stmt.data as ExprStmtData).expr;
	if (e == null || e.kind != NodeKind.BinaryExpr) return false;
	const left = (e.data as BinaryExprData).left;
	return left.kind == NodeKind.MemberExpr && (left.data as MemberExprData).property == "pid";
}

function registerHook(classNode: Node, ctx: TransformContext, hookName: string, register: string): void {
	const cd = classNode.data as ClassDeclData;
	const hook = memberNamed(cd, NodeKind.MethodDecl, hookName);
	if (hook == null) return;
	const ctor = memberNamed(cd, NodeKind.ConstructorDecl, "");
	if (ctor == null || ctor.paramSyms == null || ctor.paramSyms.length == 0 || hook.nodeType == null || hook.resolvedSym == null) {
		throw new Error(`internal: actor '${cd.className}' reached its ${hookName} registration without a constructor or a typed hook`);
	}
	const body = (ctor.data as ConstructorDeclData).ctorBody.data as BlockStmtData;
	if (body.statements.length == 0 || !isPidInit(body.statements[0])) {
		throw new Error(`internal: the constructor of actor '${cd.className}' does not start with its pid`);
	}
	const loc = ctor.location;
	const thisSym = ctor.paramSyms[0];
	const selfSym = freshOwnedSym(ctx, "self", thisSym.symbolType);
	const self = makeLocalDecl(selfSym, makeIdentResolved(thisSym, loc), thisSym.symbolType!, loc);
	const paramSyms: Symbol[] = [];
	const paramTypes: Type[] = [];
	const args: Node[] = [makeIdentResolved(selfSym, loc)];
	for (let i = 1; i < hook.nodeType.typeChildren.length; i += 1) {
		const t = hook.nodeType.typeChildren[i];
		const sym = newLoweredSym(ctx, SymbolKind.Parameter, `arg${i}`, t);
		paramSyms.push(sym);
		paramTypes.push(t);
		args.push(makeIdentResolved(sym, loc));
	}
	const hookCall = makeCall(makeTypedIdentResolved(hook.resolvedSym, null, loc), args, loc);
	hookCall.nodeType = voidType();
	const arrow = makeArrow(paramSyms, paramTypes, makeBlock([makeExprStmt(hookCall, loc)], loc), voidType(), false, loc);
	const registered = makeExprStmt(typedCall(register, [pidOf(thisSym, loc), arrow], voidType(), loc, ctx), loc);
	const merged: Node[] = [body.statements[0], self, registered];
	for (let i = 1; i < body.statements.length; i += 1) merged.push(body.statements[i]);
	body.statements = merged;
}

function scopeConstructor(classNode: Node, ctx: TransformContext): void {
	const cd = classNode.data as ClassDeclData;
	const ctor = memberNamed(cd, NodeKind.ConstructorDecl, "");
	if (ctor == null || ctor.paramSyms == null || ctor.paramSyms.length == 0) return;
	const body = (ctor.data as ConstructorDeclData).ctorBody.data as BlockStmtData;
	if (body.statements.length == 0 || !isPidInit(body.statements[0])) {
		throw new Error(`internal: the constructor of actor '${cd.className}' does not start with its pid`);
	}
	const loc = ctor.location;
	const thisSym = ctor.paramSyms[0];
	const enter = makeExprStmt(typedCall("msRaiserActorCtorEnter", [pidOf(thisSym, loc)], voidType(), loc, ctx), loc);
	const leave = makeExprStmt(typedCall("msRaiserActorCtorLeave", [pidOf(thisSym, loc)], voidType(), loc, ctx), loc);
	const inside = [enter];
	for (let i = 1; i < body.statements.length; i += 1) inside.push(body.statements[i]);
	body.statements = [body.statements[0], makeTryFinally(makeBlock(inside, loc), makeBlock([leave], loc), loc)];
}

function registerHooks(classNode: Node, ctx: TransformContext): void {
	scopeConstructor(classNode, ctx);
	registerHook(classNode, ctx, "onTerminate", "msActorOnTerminate");
	registerHook(classNode, ctx, "onExit", "msActorOnExit");
	registerHook(classNode, ctx, "onDown", "msActorOnDown");
	registerHook(classNode, ctx, "onIdle", "msActorOnIdle");
}

export function registerActorTerminators(program: Node, ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = declOf(stmt);
		if (decl != null && decl.kind == NodeKind.ClassDecl && decl.resolvedSym != null && ctx.actorClasses.indexOf(decl.resolvedSym) >= 0) registerHooks(decl, ctx);
	}
	return program;
}
