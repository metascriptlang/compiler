import { Node, NodeKind, NodeFlag, Symbol, SymbolKind, SymbolState, Type, TypeKind, createNodeAt, makeLoc } from "../../ast/node";
import { CheckerContext, addError } from "../../checker/context";
import { lookupSymbol, lookupSymbolInDefiningScope, scopeDefining, ScopeKind, hasFlag, isTypeSymbol, SymbolFlag } from "../../checker/symbol";
import { builtinTypeNamed, ensureShaped, resolveAnnotation } from "../../checker/resolvePass";
import { isReadonlyView, withoutReadonlyView, typeDisplayName, instantiateGenericBody, genericParamsOf, unwrapRefBase, sizeOfType, alignOfType, offsetOfField, structLayoutType, SIZE_NOT_COMPUTABLE } from "../../checker/types";
import { RaiserValue, RaiserValueKind, raiserNil, raiserInt, raiserBool } from "../../raiser/value";
import { wireGet } from "../../raiser/wire";
import { HostCapability, HostRoutines, storeHostIn, raiseFromHost } from "../../raiser/hostRegistry";
import { mapTypeToAst, nodeToValue, builtNodeToValue, boundSymAt, boundSymOfObject, boundTypeOfObject, attachFieldTypeNodes, heapHandles } from "./bridge";
import { recordBodyRead } from "../../checker/bodyReads";
import { sameType } from "../../checker/compat";
import { declaredCallResultType } from "../../checker/fit";
import { activeMetaCtx, activeMacroScope, activeMacroDefiner, activeMetaLine, activeMetaColumn } from "./callbacks";
import { boxString, unboxString } from "../../raiser/marshal";
import { HostCall } from "../../raiser/vm";
import { definedValue } from "../defines";
import { checkFunctionOnDemand } from "../../checker/checkPass";
import { declaringModuleCtx } from "../../checker/instantiate";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { bindGenericDefaultTypes } from "./expand";
import { callDemandBinding } from "../../checker/checkerCallbacks";
import { readFile } from "std/fs";
import { resolve } from "std/fs/path";
import { cwd } from "std/process";
import { recordCompileTimeDefine } from "./compileTimeReads";
import { registerCompileTimeRead } from "../cache";

export function stillDecoratedMessage(name: string): string {
	return `'${name}' is still being decorated - its type is not available until its decorators finish`;
}

function queryError(ctx: CheckerContext, msg: string): RaiserValue {
	addError(ctx, msg, activeMetaLine(), activeMetaColumn());
	return raiserNil();
}

function boundSymOf(call: HostCall, v: RaiserValue): Symbol | null {
	if (v.kind != RaiserValueKind.Object) return null;
	return boundSymOfObject(call.arrayHeap, call.objectHeap, v.intVal);
}

function emitNode(call: HostCall, n: Node): RaiserValue {
	return nodeToValue(n, call.objectHeap, call.arrayHeap);
}

function emitBuiltNode(call: HostCall, n: Node): RaiserValue {
	return builtNodeToValue(n, call.objectHeap, call.arrayHeap);
}

function emitTypeNode(call: HostCall, n: Node, src: Type): RaiserValue {
	n.nodeType = src;
	return builtNodeToValue(n, call.objectHeap, call.arrayHeap, false);
}

function peelAlias(t: Type): Type {
	const visited: Type[] = [];
	let cur = t;
	while (cur.kind == TypeKind.Alias) {
		const inner = cur.typeReturn;
		if (inner == null) break;
		for (const prior of visited) {
			if (prior == cur) throw new Error(`type query: cyclic alias '${cur.typeName}'`);
		}
		visited.push(cur);
		cur = inner;
	}
	return cur;
}

function typeArgOf(call: HostCall, v: RaiserValue): Type | null {
	if (v.kind == RaiserValueKind.Object) {
		const t = boundTypeOfObject(call.arrayHeap, call.objectHeap, v.intVal);
		if (t != null) return t;
	}
	const sym = boundSymOf(call, v);
	if (sym != null && !hasFlag(sym, SymbolFlag.Forward)) {
		const ctx = activeMetaCtx();
		if (ctx != null && sym.symbolKind != SymbolKind.Macro) ensureShaped(sym, ctx);
		if (ctx != null && sym.symbolKind == SymbolKind.Variable && hasFlag(sym, SymbolFlag.Global) && sym.state != SymbolState.Checked) {
			callDemandBinding(ctx, sym, createNodeAt(NodeKind.Identifier, { name: sym.name }, makeLoc(activeMetaLine(), activeMetaColumn())));
		}
		return sym.symbolType;
	}
	return null;
}

export function peelToImpl(t: Type, ctx: CheckerContext): Type | null {
	const visited: Type[] = [];
	let cur = t;
	while (cur.kind == TypeKind.Ref || cur.kind == TypeKind.Alias || cur.kind == TypeKind.GenericInstance) {
		for (const prior of visited) {
			if (prior == cur) {
				queryError(ctx, `getTypeImpl: cyclic implementation wrapper '${cur.typeName}'`);
				return null;
			}
		}
		visited.push(cur);
		if (cur.kind == TypeKind.GenericInstance && cur.typeReturn == null) {
			const base = cur.typeExtra != null ? unwrapRefBase(cur.typeExtra) : null;
			if (base != null && base.sym != null) ensureShaped(base.sym, ctx);
			instantiateGenericBody(cur, genericParamsOf(cur));
		}
		if (cur.typeReturn == null) {
			queryError(ctx, `getTypeImpl: no concrete implementation for '${cur.typeName}' (${cur.kind.toString()})`);
			return null;
		}
		cur = cur.typeReturn;
	}
	return cur;
}

function hostBindSym(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 2 || args[0].kind != RaiserValueKind.String) return raiserNil();
	const bound = args[1].kind == RaiserValueKind.Float ? args[1].floatVal as int32 : args[1].intVal as int32;
	const macroScope = activeMacroScope();
	const name = unboxString(call, args[0]);
	let sym: Symbol | null = bound >= 0 ? boundSymAt(heapHandles(call.objectHeap), bound) : null;
	if (bound < 0 && macroScope != null) {
		const home = scopeDefining(macroScope.table, activeMacroDefiner(), name);
		if (home != null && home.scopeKind != ScopeKind.Global) {
			sym = lookupSymbolInDefiningScope(macroScope.table, activeMacroDefiner(), name);
			if (sym != null && sym.symbolKind != SymbolKind.Macro) ensureShaped(sym, macroScope);
		}
	}
	if (bound < 0 && sym == null) sym = lookupSymbol(ctx.table, name);
	if (sym == null) return raiserNil();
	const ident = createNodeAt(NodeKind.Identifier, { name: bound >= 0 ? unboxString(call, args[0]) : sym.name }, makeLoc(activeMetaLine(), activeMetaColumn()));
	ident.resolvedSym = sym;
	ident.flags = ident.flags.incl(NodeFlag.BoundSym);
	return emitBuiltNode(call, ident);
}

function hostGetType(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 1) return raiserNil();
	const impl = args.length > 1 && args[1].kind == RaiserValueKind.Bool && args[1].intVal != 0;
	const sym = boundSymOf(call, args[0]);
	if (impl && sym != null && hasFlag(sym, SymbolFlag.Forward)) return queryError(ctx, stillDecoratedMessage(sym.name));
	const t = typeArgOf(call, args[0]);
	if (t == null) return impl ? queryError(ctx, "node has no type") : raiserNil();
	const loc = makeLoc(activeMetaLine(), activeMetaColumn());
	const src = impl ? peelToImpl(t, ctx) : t;
	if (src == null) return raiserNil();
	const result = mapTypeToAst(src, loc, impl);
	return emitTypeNode(call, result, t);
}

function namesBuiltinType(call: HostCall, ctx: CheckerContext, v: RaiserValue): boolean {
	if (v.kind != RaiserValueKind.Object) return false;
	const heap = call.objectHeap;
	const arr = call.arrayHeap;
	if (wireGet(arr, heap, v.intVal, "kind").intVal != (NodeKind.Identifier as int64)) return false;
	const name = wireGet(arr, heap, v.intVal, "name");
	return name.kind == RaiserValueKind.String && builtinTypeNamed(ctx, unboxString(call, name)) != null;
}

function hostGetImpl(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 1) return raiserNil();
	const sym = boundSymOf(call, args[0]);
	if (sym == null) return namesBuiltinType(call, ctx, args[0]) ? raiserNil() : queryError(ctx, "node is not a symbol");
	if (hasFlag(sym, SymbolFlag.Forward)) return queryError(ctx, stillDecoratedMessage(sym.name));
	if (sym.declNode == null) return raiserNil();
	recordBodyRead(sym.modulePath);
	checkFunctionOnDemand(ctx, sym);
	if (isTypeSymbol(sym)) ensureShaped(sym, ctx);
	let declaration = sym.declNode;
	if (declaration.genericDefaults != null) {
		const home = declaringModuleCtx(ctx, sym);
		if (home == null) return queryError(ctx, `getImpl: no defining scope for '${sym.name}'`);
		declaration = cloneNodeKeepSem(declaration);
		bindGenericDefaultTypes(declaration, home, sym.name);
	}
	const impl = emitNode(call, declaration);
	if (isTypeSymbol(sym) && sym.symbolType != null) attachFieldTypeNodes(impl, sym.declNode, unwrapRefBase(sym.symbolType), call.objectHeap, call.arrayHeap);
	return impl;
}

function hostResolveType(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 1 || args[0].kind != RaiserValueKind.String) return raiserNil();
	const line = activeMetaLine();
	const column = activeMetaColumn();
	const t = resolveAnnotation(unboxString(call, args[0]), ctx, line, column);
	if (t == null) return raiserNil();
	return emitTypeNode(call, mapTypeToAst(t, makeLoc(line, column)), t);
}

function hostTypeKind(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 1) return raiserNil();
	const sym = boundSymOf(call, args[0]);
	if (sym != null && hasFlag(sym, SymbolFlag.Forward)) return queryError(ctx, stillDecoratedMessage(sym.name));
	const t = typeArgOf(call, args[0]);
	if (t == null) return queryError(ctx, "node carries no type");
	return raiserInt(peelAlias(t).kind as int64);
}

function hostDeclaredCallType(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 2 || args[1].kind != RaiserValueKind.String) return raiserNil();
	const t = typeArgOf(call, args[0]);
	if (t == null) return queryError(ctx, "node carries no type");
	const loc = makeLoc(activeMetaLine(), activeMetaColumn());
	const result = declaredCallResultType(ctx, t, unboxString(call, args[1]), loc);
	if (result == null) {
		const name = unboxString(call, args[1]);
		if (isReadonlyView(t) && declaredCallResultType(ctx, withoutReadonlyView(t), name, loc) != null) {
			return queryError(ctx, `'${name}' is declared on ${typeDisplayName(withoutReadonlyView(t))} but cannot be called through the read-only view ${typeDisplayName(t)}: declare '${name}(this: ${typeDisplayName(t)})' on the class, or 'function ${name}(this x: ${typeDisplayName(t)})' as an extension`);
		}
		return raiserNil();
	}
	return emitTypeNode(call, mapTypeToAst(result, loc, false), result);
}

function layoutTypeArg(call: HostCall, args: RaiserValue[], name: string, ctx: CheckerContext): Type | null {
	if (args.length < 1 || args[0].kind != RaiserValueKind.Object) {
		queryError(ctx, `${name}: expected a typed node`);
		return null;
	}
	const sym = boundSymOf(call, args[0]);
	if (sym != null && hasFlag(sym, SymbolFlag.Forward)) {
		queryError(ctx, `${name}: ${stillDecoratedMessage(sym.name)}`);
		return null;
	}
	const t = typeArgOf(call, args[0]);
	if (t == null) queryError(ctx, `${name}: node has no type`);
	return t;
}

function hostGetSize(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null) return raiserNil();
	const t = layoutTypeArg(call, args, "getSize", ctx);
	return t == null ? raiserNil() : raiserInt(sizeOfType(ctx.targetInfo, t) as int64);
}

function hostGetAlign(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null) return raiserNil();
	const t = layoutTypeArg(call, args, "getAlign", ctx);
	if (t == null) return raiserNil();
	if (sizeOfType(ctx.targetInfo, t) < 0) return raiserInt(SIZE_NOT_COMPUTABLE as int64);
	const alignment = alignOfType(ctx.targetInfo, t);
	return raiserInt((alignment > 0 ? alignment : SIZE_NOT_COMPUTABLE) as int64);
}

function hostGetOffset(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null) return raiserNil();
	const t = layoutTypeArg(call, args, "getOffset", ctx);
	if (t == null) return raiserNil();
	if (args.length != 2 || args[1].kind != RaiserValueKind.String) return queryError(ctx, "getOffset: expected a field name string");
	const body = structLayoutType(t);
	if (body == null) {
		if (sizeOfType(ctx.targetInfo, t) < 0) return raiserInt(SIZE_NOT_COMPUTABLE as int64);
		return queryError(ctx, "getOffset: node type is not a struct");
	}
	const field = unboxString(call, args[1]);
	for (const name of body.typeNames) {
		if (name == field) return raiserInt(offsetOfField(ctx.targetInfo, t, field) as int64);
	}
	return queryError(ctx, `getOffset: struct '${body.typeName}' has no field '${field}'`);
}

function hostSameType(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 2) return raiserBool(false);
	const a = typeArgOf(call, args[0]);
	const b = typeArgOf(call, args[1]);
	if (a == null || b == null) { queryError(ctx, "sameType needs two type nodes"); return raiserBool(false); }
	return raiserBool(sameType(peelAlias(a), peelAlias(b)));
}

function hostSymKind(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 1) return raiserNil();
	const sym = boundSymOf(call, args[0]);
	if (sym == null) return queryError(ctx, "node is not a symbol");
	return raiserInt(sym.symbolKind as int64);
}

function hostDefine(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null || args.length < 1) return boxString(call, "");
	const name = unboxString(call, args[0]);
	const value = definedValue(ctx.defines, name);
	recordCompileTimeDefine(name);
	return boxString(call, value);
}

function hostReadFile(call: HostCall, args: RaiserValue[]): RaiserValue {
	const path = unboxString(call, args[0]);
	const read = readFile(path);
	const at = resolve(path, cwd());
	const seen = call.routines != null ? call.routines!.slots.compileTime : null;
	if (seen != null) seen.read(at);
	else registerCompileTimeRead(null, at);
	if (!read.ok) {
		raiseFromHost(call, "cannot read file '" + path + "'", false);
		return boxString(call, "");
	}
	return boxString(call, read.value);
}

function hostMacroError(call: HostCall, args: RaiserValue[]): RaiserValue {
	raiseFromHost(call, unboxString(call, args[0]), false);
	return raiserNil();
}

function hostExpansionFile(call: HostCall, args: RaiserValue[]): RaiserValue {
	const ctx = activeMetaCtx();
	if (ctx == null) return boxString(call, "");
	return boxString(call, ctx.modulePath);
}

export function registerTypeQueryHostFns(routines: HostRoutines): void {
	storeHostIn(routines, "msMetaDefine", hostDefine, HostCapability.Pure, false);
	storeHostIn(routines, "error", hostMacroError, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaExpansionFile", hostExpansionFile, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaReadFile", hostReadFile, HostCapability.FileRead, false);
	storeHostIn(routines, "msMetaBindSym", hostBindSym, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaGetType", hostGetType, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaGetImpl", hostGetImpl, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaResolveType", hostResolveType, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaTypeKind", hostTypeKind, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaGetSize", hostGetSize, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaGetAlign", hostGetAlign, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaGetOffset", hostGetOffset, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaDeclaredCallType", hostDeclaredCallType, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaSameType", hostSameType, HostCapability.Pure, false);
	storeHostIn(routines, "msMetaSymKind", hostSymKind, HostCapability.Pure, false);
}
