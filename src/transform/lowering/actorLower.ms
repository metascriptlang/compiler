// Actor Lowering — transform ActorDecl into async actor infrastructure
//
// After this pass, zero ActorDecl nodes remain. DRC and codegen see:
// - ClassDecl (state struct with pid field)
// - FunctionDecl _impl handlers (original method bodies, called by dispatch)
// - FunctionDecl proxies (enqueue message via msActorSendOrDrop — what callers invoke)
// - FunctionDecl dispatch (switches on msg kind, calls _impl handlers)
// - @include("runtime/actor/actor.h") injected for C compilation

import { Node, NodeKind, NodeFlag, SourceLocation, DeclKind, Type, TypeKind, TypeFlag, AttachedOp,
	ActorDeclData, ClassDeclData, MethodDeclData, ConstructorDeclData,
	DecoratedDeclData, ExportDeclData, ProgramData,
	VariableDeclData,
	BlockStmtData,
	MemberExprData, HiddenDerefData, BinaryExprData, CallExprData,
	Symbol, SymbolKind, createNode } from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { TransformContext, ModuleFact, freshTempSym, freshOwnedSym, mintSym, noteFact, reportTransformError, pointDeclAt, retypeChecked, retypeCheckedParts, flagChecked, transformInstantiation } from "../context";
import { canFormAcycle } from "../cycles";
import { mapChildren } from "../walker";
import { parseInput } from "../testUtil";
import { bodyAwaits } from "../../ast/visitor";
import { hasFlag, setFlag, SymbolFlag, RoutineFlag, routineFlagSet } from "../../checker/symbol";
import { mayHoldCycleRoot, disownStmt, disownReturns } from "./spawnLower";
import { methodToFunctionDecl } from "./methodToFunction";
import { userHookOf } from "./destructorLifting";
import {
	syntheticToken, makeIdentResolved, makeTypedIdentResolved, makeCall, makeExprStmt, makeReturn,
	makeVarDecl, makeMember, makeNumber, makeNull, makeAbsent, makeBlock, makeBinary,
	isValueLayoutType, makeHiddenAddr, makeHiddenDeref, makeHiddenStdConv, makeTryFinally, makeTryCatch, makeCatchSym, compilerProcRef,
	makeFnDecl, makeLocalDecl, addGeneratedFn, generatedFnCount, makeMoveExpr, makeDefaultValue, makeAssign, makeIf,
	ownedInFuture, makeFutureDropClosure,
} from "../util";
import { voidType, noneType, createFunction, createPromise, createSink, createRef, createStruct, createPtr, createPrimitive, freshPrimitive, copyTypeShallow, unwrapRefNullUnion, getSysType, isAtomicRef, instantiateGenericBody, typeDisplayName, hasAsgnFlag, carriesAsgn } from "../../checker/types";
import { genericParamsOf, literalBase, setRepr, isReadonlyView, declGenericParams, booleanType } from "../../checker/types";
import { ctorRoutineFor } from "../../checker/ctorRoutine";
import { peelHidden } from "../../checker/sendable";

// void* type for HiddenStdConv casts in actor message packing/completion.
const VOID_PTR: Type = createPtr(createPrimitive(TypeKind.Void));

// Built-in GIs (Result/Promise/Iterator) have typeReturn=null after
// createGenericInstance — populate body so isValueLayoutType sees the Union.
function ensureGIBody(t: Type | null): void {
	if (t == null) return;
	if (t.kind != TypeKind.GenericInstance) return;
	if (t.typeReturn != null) return;
	if (t.typeName == "") return;
	const params = genericParamsOf(t);
	if (params != "") instantiateGenericBody(t, params);
}

function typeMsgKind(t: Type | null): string {
	if (t == null) return "ptr";
	ensureGIBody(t);
	if (isValueLayoutType(t)) return "struct";
	if (t.kind == TypeKind.Union && unwrapRefNullUnion(t) != null) return "ptr";
	if (t.kind == TypeKind.Distinct || t.kind == TypeKind.Alias) return typeMsgKind(t.typeReturn);
	if (t.kind == TypeKind.Set) return typeMsgKind(setRepr(t));
	if (literalBase(t) != t) return typeMsgKind(literalBase(t));
	const result = match (t.kind) {
		TypeKind.String => "string",
		TypeKind.BigInt => "bigint",
		TypeKind.Array | TypeKind.SizedArray => "array",
		TypeKind.Number | TypeKind.Float64 | TypeKind.Float32 => "double",
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32
			| TypeKind.Enum => "int32",
		TypeKind.Int64 | TypeKind.Uint64 => "int64",
		TypeKind.Boolean => "bool",
		TypeKind.Function | TypeKind.Span | TypeKind.Union => "struct",
		TypeKind.Ref | TypeKind.Ptr | TypeKind.CString | TypeKind.Unknown => "ptr",
		_ => "",
	};
	if (result == "") throw "actor: unsupported TypeKind " + typeDisplayName(t);
	return result;
}

function paramMsgKind(paramTypes: readonly Unowned<Type>[], idx: number): string {
	if (paramTypes == null || idx >= paramTypes.length) return "ptr";
	return typeMsgKind(paramTypes[idx]);
}

// "array"/"struct" not listed — packArgsIntoMsg heap-boxes them upstream.
function msgSetterName(mk: string): string {
	return match (mk) {
		"double" => "msMsgSetDouble",
		"int32"  => "msMsgSetInt32",
		"int64"  => "msMsgSetInt64",
		"bool"   => "msMsgSetBool",
		"string" => "msMsgSetString",
		_ => "msMsgSetPtr",
	};
}

function msgGetterName(mk: string): string {
	return match (mk) {
		"double" => "msMsgGetDouble",
		"int32"  => "msMsgGetInt32",
		"int64"  => "msMsgGetInt64",
		"bool"   => "msMsgGetBool",
		"string" => "msMsgGetString",
		_ => "msMsgGetPtr",
	};
}

function msgCompleteName(mk: string): string {
	return match (mk) {
		"double" => "msMsgCompleteDouble",
		"int32"  => "msMsgCompleteInt32",
		"int64"  => "msMsgCompleteInt64",
		"bool"   => "msMsgCompleteBool",
		"string" => "msMsgCompleteString",
		"bigint" => "msMsgCompleteBigInt",
		"array" | "struct" => "msMsgCompletePtr",
		_ => "msMsgCompletePtr",
	};
}

function suspendReplyFn(mk: string): string {
	return match (mk) {
		"double" => "msActorSuspendReplyDouble",
		"int32"  => "msActorSuspendReplyInt32",
		"int64"  => "msActorSuspendReplyInt64",
		"bool"   => "msActorSuspendReplyBool",
		"string" => "msActorSuspendReplyString",
		_ => "msActorSuspendReplyPtr",
	};
}

function suspendReplyFnForReturn(retType: Type | null): string {
	if (retType == null) return "msActorSuspendReplyPtr";
	const inner = retType.typeReturn != null ? retType.typeReturn : retType;
	return suspendReplyFn(typeMsgKind(inner));
}

// "string" = 2 slots (16B inlined); "array"/"struct" = 1 slot (heap-boxed).
function paramSlotWidth(paramTypes: readonly Unowned<Type>[], idx: int32): int32 {
	const mk = paramMsgKind(paramTypes, idx);
	return mk == "string" ? 2 : 1;
}

function markValueLayoutParamsAsMutated(sym: Symbol, paramTypes: readonly Unowned<Type>[]): void {
	if (sym == null) return;
	let bits: int32 = sym.mutatedParams;
	const limit: number = paramTypes.length < 32 ? paramTypes.length : 32;
	for (let i = 0; i < limit; i = i + 1) {
		const t = paramTypes[i];
		if (t == null) continue;
		if (typeMsgKind(t) == "struct") {
			bits = (bits | (1 << (i as int32))) as int32;
		}
	}
	sym.mutatedParams = bits;
}

function actorParamSyms(ctx: TransformContext, names: string[], types: readonly Unowned<Type>[]): Symbol[] {
	const syms: Symbol[] = [];
	for (let i = 0; i < names.length; i += 1) {
		syms.push(mintSym(ctx, SymbolKind.Parameter, names[i], i < types.length ? types[i] : noneType()));
	}
	return syms;
}

function totalSlotCount(params: Symbol[], paramTypes: readonly Unowned<Type>[]): number {
	let total = 0;
	for (let ai = 1; ai < params.length; ai = ai + 1) {
		total = total + paramSlotWidth(paramTypes, ai);
	}
	return total;
}

// Value-layout PARAMs ("struct"/"array") heap-boxed via msSinkBoxStruct → msMsgSetPtr.
function packArgsIntoMsg(stmts: Node[], msgSym: Symbol, params: Symbol[], paramTypes: readonly Unowned<Type>[], loc: SourceLocation, ctx: TransformContext): void {
	let slot = 0;
	for (let ai = 1; ai < params.length; ai = ai + 1) {
		const mk = paramMsgKind(paramTypes, ai);
		let valueArg: Node;
		let setter: string;
		if (mk == "array" || mk == "struct") {
			const handedOver = makeMoveExpr(makeTypedIdentResolved(params[ai], paramTypes[ai], loc), loc);
			handedOver.nodeType = paramTypes[ai];
			const boxCall = makeCall(compilerProcRef(ctx, "msSinkBoxStruct", loc), [handedOver], loc);
			boxCall.nodeType = VOID_PTR;
			valueArg = boxCall;
			setter = "msMsgSetPtr";
		} else if (mk == "bigint") {
			valueArg = makeCall(compilerProcRef(ctx, "msBigIntClone", loc), [makeTypedIdentResolved(params[ai], paramTypes[ai], loc)], loc);
			valueArg.nodeType = VOID_PTR;
			setter = "msMsgSetPtr";
		} else {
			valueArg = makeTypedIdentResolved(params[ai], null, loc);
			setter = msgSetterName(mk);
			// SHARE boundary rc (PARALOCK Amendment I): Arc<T> args pack with an
			// atomic incref; the _impl handler releases in its finally.
			if (mk == "ptr" && paramTypes[ai] != null && isAtomicRef(paramTypes[ai])) {
				setter = "msMsgSetPtrShared";
			}
		}
		stmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, setter, loc), [
			makeIdentResolved(msgSym, loc),
			makeNumber(slot, loc),
			valueArg,
		], loc), loc));
		slot = slot + paramSlotWidth(paramTypes, ai);
	}
}

function buildSendProxy(kind: number, proxyParams: Symbol[], paramTypes: readonly Unowned<Type>[], dropSym: Symbol, ctx: TransformContext, loc: SourceLocation): Node {
	const params = proxyParams.slice(0, proxyParams.length - 1);
	const replySym = proxyParams[proxyParams.length - 1];
	const futSym = freshTempSym(ctx, "afut", VOID_PTR);
	const futDecl = makeVarDecl(futSym.name, makeNull(loc), DeclKind.Let, loc);
	futDecl.resolvedSym = futSym;
	futDecl.nodeType = VOID_PTR;
	const futCreate = makeCall(compilerProcRef(ctx, "msFutureCreate", loc), [], loc);
	futCreate.nodeType = createPromise(voidType());
	const createReply = makeIf(makeTypedIdentResolved(replySym, booleanType(), loc),
		makeBlock([makeExprStmt(makeAssign(makeIdentResolved(futSym, loc), futCreate, loc), loc)], loc), null, loc);
	const msgSym = freshTempSym(ctx, "amsg", VOID_PTR);
	const slotCount = totalSlotCount(params, paramTypes);
	const msgAlloc = makeCall(compilerProcRef(ctx, "msMsgAllocSized", loc), [
		makeNumber(kind, loc),
		makeIdentResolved(futSym, loc),
		makeNumber(slotCount, loc),
	], loc);
	msgAlloc.nodeType = VOID_PTR;
	const msgDecl = makeVarDecl(msgSym.name, msgAlloc, DeclKind.Const, loc);
	msgDecl.resolvedSym = msgSym;
	msgDecl.nodeType = VOID_PTR;
	const stmts: Node[] = [futDecl, createReply, msgDecl];
	for (let ai = 1; ai < params.length; ai += 1) {
		if (paramMsgKind(paramTypes, ai) == "ptr" && mayHoldCycleRoot(paramTypes[ai], ctx)) stmts.push(disownStmt(makeTypedIdentResolved(params[ai], paramTypes[ai], loc), paramTypes[ai], loc, ctx));
	}
	packArgsIntoMsg(stmts, msgSym, params, paramTypes, loc, ctx);
	const actorPtr = makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [makeTypedIdentResolved(params[0], null, loc)], loc);
	const sendCall = makeCall(compilerProcRef(ctx, "msActorSendOrDrop", loc), [actorPtr, makeIdentResolved(msgSym, loc), makeIdentResolved(dropSym, loc)], loc);
	stmts.push(makeExprStmt(sendCall, loc));
	stmts.push(makeReturn(makeIdentResolved(futSym, loc), loc));
	return makeBlock(stmts, loc);
}

// ===== Build proxy body for a T-returning method (call semantics) =====

const LENT_CYCLIC = 1;
const LENT_READONLY = 2;

function lentReturnOp(t: Type | null, ctx: TransformContext): int32 {
	if (t == null) return -1;
	const inner = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	if (inner == null || inner.kind != TypeKind.Ref || isAtomicRef(inner)) return -1;
	if (inner.sym != null && inner.sym.symbolKind == SymbolKind.Actor) return -1;
	const cyclic = canFormAcycle(t, ctx.cycles) ? LENT_CYCLIC : 0;
	return cyclic + (isReadonlyView(t) || isReadonlyView(inner) ? LENT_READONLY : 0);
}

function buildCallProxy(kind: number, params: Symbol[], keptSyms: Symbol[] | null, paramTypes: readonly Unowned<Type>[], retType: Type, dropSym: Symbol, ctx: TransformContext, loc: SourceLocation): Node {
	const futSym = freshTempSym(ctx, "afut", VOID_PTR);
	const msgSym = freshTempSym(ctx, "amsg", VOID_PTR);
	// Only String needs typed-sized future (msMsgCompleteString writes the
	// 16-byte payload inline). Struct/Tuple/value-GI returns are heap-boxed
	// in the dispatch body, so they fit the generic 8-byte msFutureCreate.
	const isStringReturn = retType != null && literalBase(retType).kind == TypeKind.String;
	let futCreate: Node;
	if (isStringReturn) {
		futCreate = makeCall(compilerProcRef(ctx, "msFutureCreateInline", loc), [], loc);
		// nodeType MUST be Promise<T> (not raw T) so codegen's intercept can
		// extract T via awaitedType — mirrors asyncBridge.makeRetFutAlloc.
		futCreate.nodeType = createPromise(retType);
	} else {
		futCreate = makeCall(compilerProcRef(ctx, "msFutureCreate", loc), [], loc);
		futCreate.nodeType = createPromise(retType);
	}
	const futDecl = makeVarDecl(futSym.name, futCreate, DeclKind.Const, loc);
	futDecl.resolvedSym = futSym;
	futDecl.nodeType = VOID_PTR;
	const slotCount = totalSlotCount(params, paramTypes);
	const msgAlloc = makeCall(compilerProcRef(ctx, "msMsgAllocSized", loc), [
		makeNumber(kind, loc),
		makeIdentResolved(futSym, loc),
		makeNumber(slotCount, loc),
	], loc);
	msgAlloc.nodeType = VOID_PTR;
	const msgDecl = makeVarDecl(msgSym.name, msgAlloc, DeclKind.Const, loc);
	msgDecl.resolvedSym = msgSym;
	msgDecl.nodeType = VOID_PTR;
	const stmts: Node[] = [futDecl, msgDecl];
	if (ownedInFuture(retType, ctx.raiserBackend)) {
		stmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msFutureSetValueDrop", loc), [makeIdentResolved(futSym, loc), makeFutureDropClosure(retType, ctx, loc)], loc), loc));
	}
	for (let ai = 1; ai < params.length; ai += 1) {
		if (keepsMovedArgument(keptSyms, ai) && paramMsgKind(paramTypes, ai) == "ptr" && mayHoldCycleRoot(paramTypes[ai], ctx)) stmts.push(disownStmt(makeTypedIdentResolved(params[ai], paramTypes[ai], loc), paramTypes[ai], loc, ctx));
	}
	packArgsIntoMsg(stmts, msgSym, params, paramTypes, loc, ctx);
	for (let ai = 1; ai < params.length; ai += 1) {
		if (!keepsMovedArgument(keptSyms, ai)) continue;
		stmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msPtrWasMoved", loc), [makeTypedIdentResolved(params[ai], paramTypes[ai], loc)], loc), loc));
	}
	for (let ai = 1; ai < params.length; ai += 1) {
		const op = ai < paramTypes.length && !keepsMovedArgument(keptSyms, ai) ? lentReturnOp(paramTypes[ai], ctx) : -1;
		if (op < 0) continue;
		const handedOver = makeMoveExpr(makeTypedIdentResolved(params[ai], paramTypes[ai], loc), loc);
		handedOver.nodeType = paramTypes[ai];
		stmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msFutureKeepLent", loc), [makeIdentResolved(futSym, loc), handedOver, makeNumber(op, loc)], loc), loc));
	}
	const actorPtr2 = makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [makeTypedIdentResolved(params[0], null, loc)], loc);
	const sendCall = makeCall(compilerProcRef(ctx, "msActorSendOrDrop", loc), [actorPtr2, makeIdentResolved(msgSym, loc), makeIdentResolved(dropSym, loc)], loc);
	stmts.push(makeExprStmt(sendCall, loc));
	const retFut = makeReturn(makeIdentResolved(futSym, loc), loc);
	stmts.push(retFut);
	return makeBlock(stmts, loc);
}

function stateReceiverType(method: Node): Type | null {
	const t = method.nodeType;
	if (t == null || t.kind != TypeKind.Function || method.paramSyms == null || method.paramSyms.length == 0) return t;
	const own = copyTypeShallow(t);
	own.typeChildren = [method.paramSyms[0].symbolType];
	for (let i = 1; i < t.typeChildren.length; i += 1) own.typeChildren.push(t.typeChildren[i]);
	return own;
}

function recordActorImpl(ctx: TransformContext, method: Node, implSym: Symbol): void {
	if (method.resolvedSym == null) throw new Error(`internal: actor method '${(method.data as MethodDeclData).methodName}' reached actor lowering without its symbol`);
	ctx.actorImpls.set(method.resolvedSym, implSym);
}

// Resolved ident needed so ensureCrossModuleProto reads implSym.mutatedParams
// for correct forward-decl signatures (T* vs T for value-layout params).
function actorImplOf(ctx: TransformContext, method: Node): Symbol {
	const implSym = method.resolvedSym != null ? ctx.actorImpls.get(method.resolvedSym) : null;
	if (implSym == null) throw new Error(`internal: actor method '${(method.data as MethodDeclData).methodName}' reached its dispatch without an _impl handler`);
	return implSym;
}

function messageArgs(m: Node, msgParamSym: Symbol, loc: SourceLocation, ctx: TransformContext): Node[] {
	const md = m.data as MethodDeclData;
	const mParamTypes = m.nodeType != null ? m.nodeType.typeChildren : [];
	const args: Node[] = [];
	let dSlot = 0;
	for (let ai = 1; ai < md.methodParams.length; ai = ai + 1) {
		const mk = paramMsgKind(mParamTypes, ai);
		if (mk == "array" || mk == "struct") {
			// "struct" needs explicit HiddenAddr (ccgIntroducedPtr=false for small structs);
			// "array" gets & via shimCallArg (ccgIntroducedPtr=true unconditionally).
			const getPtrCall = makeCall(compilerProcRef(ctx, "msMsgGetPtr", loc), [
				makeTypedIdentResolved(msgParamSym, null, loc),
				makeNumber(dSlot, loc),
			], loc);
			const unboxCall = makeCall(compilerProcRef(ctx, "msUnboxStruct", loc), [getPtrCall], loc);
			unboxCall.nodeType = mParamTypes[ai];
			if (mk == "struct") {
				args.push(makeHiddenAddr(unboxCall, loc));
			} else {
				args.push(unboxCall);
			}
		} else {
			const getter = msgGetterName(mk);
			const getCall = makeCall(compilerProcRef(ctx, getter, loc), [
				makeTypedIdentResolved(msgParamSym, null, loc),
				makeNumber(dSlot, loc),
			], loc);
			if (mk == "ptr") {
				getCall.nodeType = VOID_PTR;
			}
			if (mk == "bigint" || mk == "string") {
				getCall.nodeType = mParamTypes[ai];
			}
			args.push(getCall);
		}
		dSlot = dSlot + paramSlotWidth(mParamTypes, ai);
	}
	return args;
}

function replyOf(msgParamSym: Symbol, loc: SourceLocation, ctx: TransformContext): Node {
	return makeCall(compilerProcRef(ctx, "msMsgReplyFuture", loc), [makeTypedIdentResolved(msgParamSym, null, loc)], loc);
}

function thrownInto(ctx: TransformContext, tryBody: Node, sink: string, before: Node[], loc: SourceLocation): Node {
	const excSym = makeCatchSym(ctx, "$e");
	const take = makeCall(compilerProcRef(ctx, sink, loc), before.concat([makeTypedIdentResolved(excSym, null, loc)]), loc);
	return makeTryCatch(tryBody, excSym, makeBlock([makeExprStmt(take, loc)], loc), makeBlock([], loc), loc);
}

function buildDispatchBody(methods: Node[], actorRefType: Type, thisSym: Symbol, msgParamSym: Symbol, ctx: TransformContext, loc: SourceLocation): Node {
	const stmts: Node[] = [];
	// Cast void* this to actor's Ref type via HiddenStdConv (no C cast emitted — just type annotation).
	// This tells codegen the argument is already a pointer, preventing &() struct promotion.
	const thisIdent = makeTypedIdentResolved(thisSym, createPtr(voidType()), loc);
	const castThis = createNode(NodeKind.HiddenStdConv, {
		convExpr: thisIdent,
		convType: actorRefType,
	}, syntheticToken(loc));
	castThis.nodeType = actorRefType;
	const selfSym = mintSym(ctx, SymbolKind.Variable, "_self", actorRefType);
	const selfDecl = makeVarDecl(selfSym.name, castThis, DeclKind.Const, loc);
	selfDecl.nodeType = actorRefType;
	selfDecl.resolvedSym = selfSym;
	stmts.push(selfDecl);

	for (let msgKind = 0; msgKind < methods.length; msgKind += 1) {
		const m = methods[msgKind];
		const md = m.data as MethodDeclData;
		const isVoid = md.methodReturnType == "" || md.methodReturnType == "void";
		// Condition: msMsgKind(_dmsg) === N
		const kindCall = makeCall(compilerProcRef(ctx, "msMsgKind", loc), [makeTypedIdentResolved(msgParamSym, null, loc)], loc);
		const cond = makeBinary(kindCall, "===", makeNumber(msgKind, loc), loc);
		const selfRef = makeIdentResolved(selfSym, loc);
		selfRef.nodeType = actorRefType;
		const handlerArgs: Node[] = [selfRef];
		for (const arg of messageArgs(m, msgParamSym, loc, ctx)) handlerArgs.push(arg);
		// Callee resolved (forward-decl correctness) but CallExpr.resolvedSym=null
		// to avoid emitNativeCall path which skips ccgIntroducedPtr promotion.
		const handlerCall = makeCall(makeIdentResolved(actorImplOf(ctx, m), loc), handlerArgs, loc);
		handlerCall.resolvedSym = null;
		let body: Node;
		const isSuspending = md.methodFlags == "async_actor";
		if (isSuspending) {
			// Phase 5: async _impl returns msFuture*. Suspend actor, chain reply.
			const bodyStmts: Node[] = [];
			const implFutSym = mintSym(ctx, SymbolKind.Variable, "_implFut", VOID_PTR);
			const implFutDecl = makeVarDecl(implFutSym.name, handlerCall, DeclKind.Const, loc);
			implFutDecl.nodeType = VOID_PTR;
			implFutDecl.resolvedSym = implFutSym;
			bodyStmts.push(implFutDecl);
			const suspendFn = isVoid ? "msActorSuspendReplyVoid" : suspendReplyFnForReturn(m.nodeType);
			const futAccessCall = makeCall(compilerProcRef(ctx, "msMsgReplyFuture", loc), [makeTypedIdentResolved(msgParamSym, null, loc)], loc);
			const replyFutSym = mintSym(ctx, SymbolKind.Variable, "_replyFut", VOID_PTR);
			const replyDecl = makeVarDecl(replyFutSym.name, futAccessCall, DeclKind.Const, loc);
			replyDecl.nodeType = VOID_PTR;
			replyDecl.resolvedSym = replyFutSym;
			bodyStmts.push(replyDecl);
			const replyFutArg = makeIdentResolved(replyFutSym, loc);
			// Derive msActor* from _self.pid, pass reply future for R1 stop
			const selfPid = makeMember(makeIdentResolved(selfSym, loc), "pid", loc);
			selfPid.nodeType = getSysType(TypeKind.Int64);
			const actorPtr = makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [
				selfPid,
			], loc);
			bodyStmts.push(makeExprStmt(
				makeCall(compilerProcRef(ctx, suspendFn, loc), [actorPtr, makeIdentResolved(implFutSym, loc), replyFutArg], loc), loc));
			body = makeBlock(bodyStmts, loc);
		} else if (isVoid) {
			const completeCall = makeCall(compilerProcRef(ctx, "msMsgCompleteVoid", loc), [replyOf(msgParamSym, loc, ctx)], loc);
			body = makeBlock([thrownInto(ctx, makeBlock([makeExprStmt(handlerCall, loc), makeExprStmt(completeCall, loc)], loc), "msMsgCompleteFailed", [replyOf(msgParamSym, loc, ctx)], loc)], loc);
		} else {
			const retType = m.nodeType != null && m.nodeType.typeReturn != null ? m.nodeType.typeReturn : null;
			const retMk = typeMsgKind(retType);
			const completeFn = msgCompleteName(retMk);
			const resultType = retType != null ? retType : noneType();
			const resultSym = mintSym(ctx, SymbolKind.Variable, "_result", resultType);
			const resultDecl = makeVarDecl(resultSym.name, makeDefaultValue(resultType, loc), DeclKind.Let, loc);
			resultDecl.resolvedSym = resultSym;
			resultDecl.nodeType = resultType;
			const lentArgumentsEndBeforeTheReply = makeBlock([makeExprStmt(makeAssign(makeTypedIdentResolved(resultSym, resultType, loc), handlerCall, loc), loc)], loc);
			const futAccessCall = makeCall(compilerProcRef(ctx, "msMsgReplyFuture", loc), [makeTypedIdentResolved(msgParamSym, null, loc)], loc);
			if ((retMk == "array" || retMk == "struct") && retType != null) {
				// Heap-box: msSinkBoxStruct → msMsgCompletePtr → await side's
				// msUnboxStruct unboxes. Reply future stays a uniform 8-byte slot.
				// boxCall.nodeType = void* per PARALOCK I13 (asyncBridge canonical).
				const reply = makeMoveExpr(makeTypedIdentResolved(resultSym, resultType, loc), loc);
				reply.nodeType = resultType;
				const boxCall = makeCall(compilerProcRef(ctx, "msSinkBoxStruct", loc), [reply], loc);
				boxCall.nodeType = VOID_PTR;
				const boxedSym = mintSym(ctx, SymbolKind.Variable, "_boxed", VOID_PTR);
				const boxDecl = makeVarDecl(boxedSym.name, boxCall, DeclKind.Const, loc);
				boxDecl.nodeType = VOID_PTR;
				boxDecl.resolvedSym = boxedSym;
				const completeCall = makeCall(compilerProcRef(ctx, completeFn, loc), [futAccessCall, makeIdentResolved(boxedSym, loc)], loc);
				body = makeBlock([resultDecl, thrownInto(ctx, makeBlock([lentArgumentsEndBeforeTheReply, boxDecl, makeExprStmt(completeCall, loc)], loc), "msMsgCompleteFailed", [replyOf(msgParamSym, loc, ctx)], loc)], loc);
			} else {
				const completeCall = makeCall(compilerProcRef(ctx, completeFn, loc), [futAccessCall, makeIdentResolved(resultSym, loc)], loc);
				body = makeBlock([resultDecl, thrownInto(ctx, makeBlock([lentArgumentsEndBeforeTheReply, makeExprStmt(completeCall, loc)], loc), "msMsgCompleteFailed", [replyOf(msgParamSym, loc, ctx)], loc)], loc);
			}
		}
		const emptyBlock = makeBlock([], loc);
		const ifNode = createNode(NodeKind.IfStmt, {
			condition: cond,
			consequent: body,
			alternate: emptyBlock,
		}, syntheticToken(loc));
		stmts.push(ifNode);
	}
	return makeBlock(stmts, loc);
}

// ===== Emit state struct (ClassDecl with pid field) =====

function emitActorStruct(node: Node, d: ActorDeclData, ctx: TransformContext, loc: SourceLocation): Node {
	const structMembers: Node[] = [];
	const pidProp = createNode(NodeKind.PropertyDecl, {
		propName: "pid",
		propType: "int64",
		propIsStatic: false,
		propIsReadonly: true,
		propVisibility: "",
		propInitializer: null as unknown as Node,
	}, syntheticToken(loc));
	pidProp.nodeType = getSysType(TypeKind.Int64);
	structMembers.push(pidProp);
	for (const member of d.actorBody) {
		let m = member;
		if (m.kind == NodeKind.DecoratedDecl) {
			const dd = m.data as DecoratedDeclData;
			if (dd.decoratedNode != null) m = dd.decoratedNode;
		}
		if (m.kind == NodeKind.PropertyDecl) {
			structMembers.push(member);
		}
		// Include constructor in class but with empty body (allocation only).
		// The real constructor body runs after pid wiring as a standalone function.
		if (m.kind == NodeKind.ConstructorDecl) {
			const cd = m.data as ConstructorDeclData;
			const emptyCtor = createNode(NodeKind.ConstructorDecl, {
				ctorParams: cd.ctorParams,
				ctorParamTypes: cd.ctorParamTypes,
				ctorBody: makeBlock([], loc),
				ctorDefaults: cd.ctorDefaults,
				ctorVisibility: cd.ctorVisibility,
				ctorParamProps: cd.ctorParamProps,
				ctorFlags: cd.ctorFlags,
			}, syntheticToken(loc));
			emptyCtor.resolvedSym = m.resolvedSym;
			emptyCtor.nodeType = m.nodeType;
			if (m.paramSyms != null) {
				const names: string[] = [];
				const types: Type[] = [];
				for (const ps of m.paramSyms) {
					names.push(ps.name);
					types.push(ps.symbolType);
				}
				emptyCtor.paramSyms = actorParamSyms(ctx, names, types);
			}
			structMembers.push(emptyCtor);
		}
	}
	const classNode = createNode(NodeKind.ClassDecl, {
		className: d.actorName,
		classDisplayName: d.actorName,
		classExtends: "",
		classBody: structMembers,
		nameLocation: d.nameLocation,
		classImplements: [],
	}, syntheticToken(loc));
	classNode.resolvedSym = node.resolvedSym;
	classNode.nodeType = node.nodeType;
	if (node.resolvedSym != null) {
		pointDeclAt(node.resolvedSym, classNode);
	}
	return classNode;
}

// ===== Emit _impl handlers + proxy functions for each method =====

// Boundary rc release (PARALOCK Amendment I). Two verbs land here:
//
//   SHARE — Arc<T>, any method. packArgsIntoMsg's msMsgSetPtrShared took the
//   message's atomic incref; the _impl returns it exactly once.
//
//   MOVE — a plain ref into a SEND-class (void) method. The proxy stores the
//   pointer raw (no incref) because the caller already gave up its reference:
//   the analyzer classifies the arg Consumed and emits wasMoved with no
//   destroy. Nothing downstream owned it — dispatch hands msMsgGetPtr straight
//   to the _impl and msMsgFree cannot see which slots are refs — so the _impl
//   is the owner and must release. Unconditional release is sound because the
//   checker rejects a plain ref at a SEND-class call unless it is `move`
//   (sendable.ms, PARALOCK I21), and a void method cannot be awaited, so no
//   BORROW shape ever reaches a void _impl.
//
// Non-void methods keep BORROW: their plain-ref args stay alive on the parked
// sender's frame and must NOT be released here.
//
// try/finally (not a trailing statement) so early returns AND async suspension
// (finally rides the async body's completion) both release. Applies to
// message-dispatched methods only — lifecycle hooks never cross the boundary.
function wrapImplBodyWithShareRelease(body: Node, method: Node, paramTypes: readonly Unowned<Type>[] | null, isVoid: boolean, frameReleasesKept: boolean, ctx: TransformContext, loc: SourceLocation): Node {
	if (paramTypes == null) return body;
	const methodName = (method.data as MethodDeclData).methodName;
	const releases = boundaryReleases(methodName, (method.data as MethodDeclData).methodParams, method.paramSyms, method.paramSyms, paramTypes, isVoid, frameReleasesKept, ctx, loc);
	if (releases.length == 0) return body;
	// Wrap the try in a Block: asyncBridge's rewriteAsyncFnBody requires the
	// async impl's body to be a BlockStmt (a bare TryCatchStmt body threw
	// "un-normalized"). Block-wrapping is semantically inert for the sync path.
	const boundaryRelease = makeTryFinally(body, makeBlock(releases, loc), loc);
	return makeBlock([boundaryRelease], loc);
}

// A routine that is not split at an await releases a kept argument itself, before it disowns the
// reply; the boundary finally then finds the slot cleared (ULTRALOCK V3).
function keptReleasesBeforeDisown(method: Node, paramTypes: readonly Unowned<Type>[] | null, ctx: TransformContext, loc: SourceLocation): (() => Node[]) | null {
	if (paramTypes == null || method.paramSyms == null) return null;
	const syms = method.paramSyms!;
	let any = false;
	for (let ai = 1; ai < syms.length; ai += 1) {
		if (keepsMovedArgument(syms, ai) && ai < paramTypes.length) any = true;
	}
	if (!any) return null;
	return (): Node[] => {
		const out: Node[] = [];
		for (let ai = 1; ai < syms.length; ai += 1) {
			const t = ai < paramTypes.length ? paramTypes[ai] : null;
			if (t == null || !keepsMovedArgument(syms, ai)) continue;
			const fn = canFormAcycle(t, ctx.cycles) ? "msDecrefCyclic" : "msDecref";
			out.push(makeExprStmt(makeCall(compilerProcRef(ctx, fn, loc), [makeTypedIdentResolved(syms[ai], t, loc)], loc), loc));
			out.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msPtrWasMoved", loc), [makeTypedIdentResolved(syms[ai], t, loc)], loc), loc));
		}
		return out;
	};
}

function keepsMovedArgument(keptSyms: Symbol[] | null, ai: number): boolean {
	return keptSyms != null && ai < keptSyms.length && hasFlag(keptSyms[ai], SymbolFlag.ActorKeptParam);
}

function boundaryReleases(methodName: string, params: string[], paramSyms: Symbol[] | null, keptSyms: Symbol[] | null, paramTypes: readonly Unowned<Type>[], isVoid: boolean, frameReleasesKept: boolean, ctx: TransformContext, loc: SourceLocation): Node[] {
	const releases: Node[] = [];
	for (let ai = 1; ai < params.length; ai = ai + 1) {
		const t = ai < paramTypes.length ? paramTypes[ai] : null;
		if (t == null || t.kind != TypeKind.Ref) continue;
		// Actors are DRC-exempt (classify.ms Ref arm): the actor runtime owns
		// their lifetime, the caller never gave up a count (the arg is not
		// Consumed), and nothing increfed on the way in. Releasing one here
		// would free a live actor out from under its own mailbox.
		if (t.sym != null && t.sym.symbolKind == SymbolKind.Actor) continue;
		if (frameReleasesKept && keepsMovedArgument(keptSyms, ai)) continue;
		let releaseFn = "";
		if (isAtomicRef(t)) {
			releaseFn = "msAtomicDecref";
		} else if (isVoid || keepsMovedArgument(keptSyms, ai)) {
			// Mirror the analyzer's own choice for this type (classify.ms Ref arm)
			// so an ORC build still unregisters a cycle-capable pointee.
			releaseFn = canFormAcycle(t, ctx.cycles) ? "msDecrefCyclic" : "msDecref";
		} else {
			continue;
		}
		if (paramSyms == null || ai >= paramSyms.length) throw new Error(`internal: actor method '${methodName}' reached its boundary release without the symbol of parameter '${params[ai]}'`);
		const argIdent = makeTypedIdentResolved(paramSyms[ai], t, loc);
		releases.push(makeExprStmt(makeCall(compilerProcRef(ctx, releaseFn, loc), [argIdent], loc), loc));
	}
	return releases;
}

function emitActorMethods(d: ActorDeclData, name: string, methods: Node[], lowered: ActorLowered, ctx: TransformContext, loc: SourceLocation, result: Node[]): void {
	for (const member of d.actorBody) {
		let m = member;
		let decorators: Node[] = [];
		if (m.kind == NodeKind.DecoratedDecl) {
			const dd = m.data as DecoratedDeclData;
			decorators = dd.decorators;
			if (dd.decoratedNode != null) m = dd.decoratedNode;
		}
		if (m.kind == NodeKind.MethodDecl) {
			const md = m.data as MethodDeclData;
			if (md.methodIsStatic) {
				result.push(methodToFunctionDecl(m, ""));
				continue;
			}
			// Lifecycle hooks — NOT message-dispatched. Emit as standalone _impl.
			if (isLifecycleHook(md.methodName)) {
				const implName = name + "_" + md.methodName + "_impl";
				const suspends = md.methodFlags == "async_actor";
				if (!suspends) {
					const implNode = createNode(NodeKind.FunctionDecl, {
						fnName: implName,
						params: md.methodParams,
						fnParamTypes: md.methodParamTypes,
						fnBody: md.methodBody,
						fnFlags: "",
						fnReturnType: "void",
						fnDefaults: [],
						nativeName: "",
						nameLocation: md.nameLocation,
					}, syntheticToken(loc));
					implNode.nodeType = stateReceiverType(m);
					implNode.typeExprs = m.typeExprs;
					implNode.paramLocations = m.paramLocations;
					implNode.paramSyms = m.paramSyms;
					const minted = mintSym(ctx, SymbolKind.Function, implName, implNode.nodeType != null ? implNode.nodeType : noneType());
					implNode.resolvedSym = minted;
					recordActorImpl(ctx, m, minted);
					result.push(implNode);
				}
				const implSym = actorImplOf(ctx, m);
				if (suspends) lowered.suspendingHooks.add(implSym);
				match (md.methodName) {
					"onTerminate" => { lowered.onTerminate = implSym; },
					"onExit" => { lowered.onExit = implSym; },
					"onDown" => { lowered.onDown = implSym; },
					_ => { lowered.onIdle = implSym; },
				};
				continue;
			}
			const isVoid = md.methodReturnType == "" || md.methodReturnType == "void";

			// _impl handler: original body.
			// Phase 5: skip if already extracted by lowerActorPre (sentinel "async_actor").
			const implName = name + "_" + md.methodName + "_impl";
			if (md.methodFlags != "async_actor") {
				const implNode = createNode(NodeKind.FunctionDecl, {
					fnName: implName,
					params: md.methodParams,
					fnParamTypes: md.methodParamTypes,
					fnBody: wrapImplBodyWithShareRelease(disownReturns(md.methodBody, m.nodeType != null ? m.nodeType.typeReturn : null, keptReleasesBeforeDisown(m, m.nodeType != null ? m.nodeType.typeChildren : null, ctx, loc), ctx), m, m.nodeType != null ? m.nodeType.typeChildren : null, isVoid, false, ctx, loc),
					fnFlags: md.methodFlags,
					fnReturnType: md.methodReturnType,
					fnDefaults: [],
					nativeName: "",
					nameLocation: md.nameLocation,
				}, syntheticToken(loc));
				implNode.nodeType = stateReceiverType(m);
				implNode.typeExprs = m.typeExprs;
				implNode.paramLocations = m.paramLocations;
				implNode.paramSyms = m.paramSyms;
				const implSym = mintSym(ctx, SymbolKind.Function, implName, implNode.nodeType != null ? implNode.nodeType : noneType());
				implNode.resolvedSym = implSym;
				if (m.nodeType != null) markValueLayoutParamsAsMutated(implSym, m.nodeType.typeChildren);
				recordActorImpl(ctx, m, implSym);
				result.push(implNode);
			}

			// Proxy: enqueues message (what extensionMethodLower resolves to)
			const methodParamTypes = m.nodeType != null ? m.nodeType.typeChildren : [];
			const methodRetType = m.nodeType != null && m.nodeType.typeReturn != null ? m.nodeType.typeReturn : voidType();
			const proxyNames = isVoid ? md.methodParams.concat(["$reply"]) : md.methodParams;
			const proxySyms = actorParamSyms(ctx, proxyNames, isVoid ? methodParamTypes.concat([booleanType()]) : methodParamTypes);
			const proxyBody = isVoid
				? buildSendProxy(messageKind(methods, m), proxySyms, methodParamTypes, lowered.drop, ctx, loc)
				: buildCallProxy(messageKind(methods, m), proxySyms, m.paramSyms, methodParamTypes, methodRetType, lowered.drop, ctx, loc);
			const proxyParamTypes: Type[] = [];
			for (let pi = 0; pi < methodParamTypes.length; pi += 1) {
				const mk = pi >= 1 ? paramMsgKind(methodParamTypes, pi) : "ptr";
				const boxedIntoMsg = (mk == "array" || mk == "struct") && methodParamTypes[pi].kind != TypeKind.Sink;
				const keptByReply = !isVoid && pi >= 1 && lentReturnOp(methodParamTypes[pi], ctx) >= 0;
				proxyParamTypes.push(boxedIntoMsg || keptByReply ? createSink(methodParamTypes[pi]) : methodParamTypes[pi]);
			}
			if (isVoid) proxyParamTypes.push(booleanType());
			// Proxy returns the reply Promise<T>, not T directly. The user-visible
			// type at the call site MUST be Promise<T> so:
			//   1. await can unwrap correctly (looks for awaitable)
			//   2. C codegen does NOT apply NRVO at the call site (Promise<T> is
			//      a pointer to msFuture_<T>, fits in void*). Previously this was
			//      noneType() which caused the C compiler to emit out-param
			//      calling convention for value-layout T (Result/struct/tuple),
			//      but the proxy's actual C signature returns void* — argument
			//      count mismatch at the call site.
			const proxyRetType = methodRetType != null ? createPromise(methodRetType) : noneType();
			const proxyFnType = createFunction(proxyParamTypes, proxyNames, proxyRetType);
			const proxyNode = createNode(NodeKind.FunctionDecl, {
				fnName: name + "_" + md.methodName,
				params: proxyNames,
				fnParamTypes: isVoid ? md.methodParamTypes.concat(["boolean"]) : md.methodParamTypes,
				fnBody: proxyBody,
				fnFlags: md.methodFlags,
				fnReturnType: "unknown",
				fnDefaults: [],
				nativeName: "",
				nameLocation: md.nameLocation,
			}, syntheticToken(loc));
			proxyNode.resolvedSym = m.resolvedSym;
			proxyNode.nodeType = proxyFnType;
			// Sync sym to proxy signature so call sites see Promise<T> (no
			// NRVO out-param). Without this, codegen emits a NRVO call against
			// the proxy's actual void* return — argument-count mismatch at C
			// compile for any value-layout T.
			//
			// CAUTION — only sym.symbolType mutation in transform/analyzer.
			// If a later pass needs the ORIGINAL `T getR()` shape, capture it
			// BEFORE this point — sym now refers to the proxy.
			if (m.resolvedSym != null) {
				retypeChecked(m.resolvedSym, proxyFnType);
				// The analyzer reads this to classify UNPARKED calls to the proxy as
				// SEND-class handoffs (plain-ref args consumed into the message);
				// parked calls carry NodeFlag.AwaitParked instead and stay borrows.
				// A void method's proxy takes `reply`, true on an awaited call.
				flagChecked(m.resolvedSym, SymbolFlag.ActorProxy);
				if (isVoid) flagChecked(m.resolvedSym, SymbolFlag.ActorReplyProxy);
			}
			proxyNode.typeExprs = m.typeExprs;
			proxyNode.paramLocations = m.paramLocations;
			proxyNode.paramSyms = proxySyms;
			if (decorators.length > 0) {
				result.push(createNode(NodeKind.DecoratedDecl, {
					decorators,
					decoratedNode: proxyNode,
				}, syntheticToken(loc)));
			} else {
				result.push(proxyNode);
			}
		}
		if (m.kind == NodeKind.ConstructorDecl) {
			const cd = m.data as ConstructorDeclData;
			// Prepend 'this' param (constructors don't have it, but the standalone function needs it)
			const ctorParams = ["this"];
			for (const p of cd.ctorParams) ctorParams.push(p);
			const ctorParamTypes = [name];
			for (const t of cd.ctorParamTypes) ctorParamTypes.push(t);
			const fnNode = createNode(NodeKind.FunctionDecl, {
				fnName: name + "_constructor",
				params: ctorParams,
				fnParamTypes: ctorParamTypes,
				fnBody: cd.ctorBody,
				fnFlags: "",
				fnReturnType: "void",
				fnDefaults: cd.ctorDefaults,
				nativeName: "",
				nameLocation: loc,
			}, syntheticToken(loc));
			// Build proper Function type with actor Ref as first param (codegen needs it for Watchdog* this)
			const actorBody = createStruct(name, [], [], true);
			actorBody.sym = lowered.actorSym;
			const actorRefType = createRef(actorBody);
			const ctorTypeChildren: Type[] = [actorRefType];
			if (m.nodeType != null && m.nodeType.typeChildren != null) {
				for (const tc of m.nodeType.typeChildren) ctorTypeChildren.push(tc);
			}
			fnNode.nodeType = createFunction(ctorTypeChildren, ctorParams, voidType());
			const ctorSym = mintSym(ctx, SymbolKind.Function, name + "_constructor", fnNode.nodeType);
			fnNode.resolvedSym = ctorSym;
			lowered.ctor = ctorSym;
			fnNode.typeExprs = m.typeExprs;
			fnNode.paramLocations = m.paramLocations;
			fnNode.paramSyms = m.paramSyms;
			result.push(fnNode);
		}
	}
}

// ===== Emit dispatch function =====

function emitActorDispatch(d: ActorDeclData, name: string, actorType: Type, methods: Node[], ctx: TransformContext, loc: SourceLocation): Node {
	const dispatchName = name + "_dispatch";
	const dispatchParamSyms = actorParamSyms(ctx, ["this", "_dmsg"], [createPtr(voidType()), createPtr(voidType())]);
	const dispatchBody = buildDispatchBody(methods, actorType, dispatchParamSyms[0], dispatchParamSyms[1], ctx, loc);
	const fnNode = createNode(NodeKind.FunctionDecl, {
		fnName: dispatchName,
		params: ["this", "_dmsg"],
		fnParamTypes: [name, "void"],
		fnBody: dispatchBody,
		fnFlags: "",
		fnReturnType: "void",
		fnDefaults: [],
		nativeName: "",
		nameLocation: d.nameLocation,
	}, syntheticToken(loc));
	// Build Function type so codegen emits prototype (nodeType=null → skipped)
	const dispatchType = createFunction([createPtr(voidType()), createPtr(voidType())], ["this", "_dmsg"], voidType());
	fnNode.nodeType = dispatchType;
	fnNode.paramSyms = dispatchParamSyms;
	const dispatchSym = mintSym(ctx, SymbolKind.Function, dispatchName, dispatchType);
	fnNode.resolvedSym = dispatchSym;
	return fnNode;
}

function isLifecycleHook(methodName: string): boolean {
	return match (methodName) {
		"onTerminate" | "onExit" | "onDown" | "onIdle" => true,
		_ => false,
	};
}

function dropFnType(): Type {
	return createFunction([createPtr(voidType())], ["_dmsg"], voidType());
}

// A message the runtime drops undelivered (dead or reaped actor, mailbox drained at stop)
// releases what its _impl would have: the boundary releases, plus the string and boxed
// value args that dispatch's temporaries own.
function emitActorDrop(name: string, methods: Node[], dropSym: Symbol, ctx: TransformContext, loc: SourceLocation, result: Node[]): void {
	const dropParamSyms = actorParamSyms(ctx, ["_dmsg"], [createPtr(voidType())]);
	const stmts: Node[] = [];
	for (let kind = 0; kind < methods.length; kind += 1) {
		const m = methods[kind];
		const md = m.data as MethodDeclData;
		if (md.methodParams.length <= 1) continue;
		const isVoid = md.methodReturnType == "" || md.methodReturnType == "void";
		const types = m.nodeType != null ? m.nodeType.typeChildren : [];
		const syms = actorParamSyms(ctx, md.methodParams, types);
		const handlerName = name + "_" + md.methodName + "_drop";
		const handlerType = createFunction(types.slice(1), md.methodParams.slice(1), voidType());
		const handler = createNode(NodeKind.FunctionDecl, {
			fnName: handlerName,
			params: md.methodParams.slice(1),
			fnParamTypes: md.methodParamTypes.slice(1),
			fnBody: makeBlock(boundaryReleases(md.methodName, md.methodParams, syms, m.paramSyms, types, isVoid, false, ctx, loc), loc),
			fnFlags: "",
			fnReturnType: "void",
			fnDefaults: [],
			nativeName: "",
			nameLocation: md.nameLocation,
		}, syntheticToken(loc));
		handler.nodeType = handlerType;
		handler.paramSyms = syms.slice(1);
		const handlerSym = mintSym(ctx, SymbolKind.Function, handlerName, handlerType);
		setFlag(handlerSym, SymbolFlag.NeverRaises);
		markValueLayoutParamsAsMutated(handlerSym, types.slice(1));
		handler.resolvedSym = handlerSym;
		result.push(handler);
		const call = makeCall(makeIdentResolved(handlerSym, loc), messageArgs(m, dropParamSyms[0], loc, ctx), loc);
		call.resolvedSym = null;
		const kindCall = makeCall(compilerProcRef(ctx, "msMsgKind", loc), [makeTypedIdentResolved(dropParamSyms[0], null, loc)], loc);
		stmts.push(createNode(NodeKind.IfStmt, {
			condition: makeBinary(kindCall, "===", makeNumber(kind, loc), loc),
			consequent: makeBlock([makeExprStmt(call, loc)], loc),
			alternate: makeBlock([], loc),
		}, syntheticToken(loc)));
	}
	const fnNode = createNode(NodeKind.FunctionDecl, {
		fnName: dropSym.name,
		params: ["_dmsg"],
		fnParamTypes: ["void"],
		fnBody: makeBlock(stmts, loc),
		fnFlags: "",
		fnReturnType: "void",
		fnDefaults: [],
		nativeName: "",
		nameLocation: loc,
	}, syntheticToken(loc));
	fnNode.nodeType = dropSym.symbolType;
	fnNode.paramSyms = dropParamSyms;
	fnNode.resolvedSym = dropSym;
	setFlag(dropSym, SymbolFlag.NeverRaises);
	result.push(fnNode);
}

// The methods a message dispatches, in declaration order; a method's message kind is its index here.
function messageMethods(d: ActorDeclData): Node[] {
	const methods: Node[] = [];
	for (const member of d.actorBody) {
		let m = member;
		if (m.kind == NodeKind.DecoratedDecl) {
			const dd = m.data as DecoratedDeclData;
			if (dd.decoratedNode != null) m = dd.decoratedNode;
		}
		if (m.kind == NodeKind.MethodDecl && !(m.data as MethodDeclData).methodIsStatic && !isLifecycleHook((m.data as MethodDeclData).methodName)) methods.push(m);
	}
	return methods;
}

function messageKind(methods: Node[], m: Node): number {
	const kind = methods.indexOf(m);
	if (kind < 0) throw new Error(`internal: actor method '${(m.data as MethodDeclData).methodName}' has no message kind`);
	return kind;
}

// ===== ActorDecl → struct + handlers + proxies + dispatch =====

function lowerActorDecl(node: Node, loc: SourceLocation, ctx: TransformContext, actors: ActorLowered[]): Node[] {
	const d = node.data as ActorDeclData;
	const name = d.actorName;
	const result: Node[] = [];
	if (node.resolvedSym == null) {
		reportTransformError(ctx, `internal: actor lowering met actor '${name}' without a symbol`, node.location);
		return result;
	}
	const actorType = node.resolvedSym.symbolType;
	const lowered: ActorLowered = {
		actorSym: node.resolvedSym,
		dispatch: null,
		drop: mintSym(ctx, SymbolKind.Function, name + "_dropMsg", dropFnType()),
		onTerminate: null,
		onExit: null,
		onDown: null,
		onIdle: null,
		suspendingHooks: new HashSet<Symbol>(),
		sysMsg: null,
		ctor: null,
	};
	actors.push(lowered);

	const stateClass = emitActorStruct(node, d, ctx, loc);
	result.push(stateClass);

	const methods = messageMethods(d);
	emitActorMethods(d, name, methods, lowered, ctx, loc, result);

	// Emit system message handler if actor has onExit or onDown
	const onExit = lowered.onExit;
	const onDown = lowered.onDown;
	const onIdle = lowered.onIdle;
	if (onExit != null || onDown != null || onIdle != null) {
		const sysHandlerName = name + "_systemMsg_impl";
		const actorRefType = actorType;
		const sysParamSyms = actorParamSyms(ctx, ["this", "_smsg"], [createPtr(voidType()), createPtr(voidType())]);
		const selfIdent = makeTypedIdentResolved(sysParamSyms[0], actorRefType, loc);
		const stmts: Node[] = [];
		// Cast void* this to actor Ref type
		const castThis = createNode(NodeKind.HiddenStdConv, { convExpr: selfIdent, convType: actorRefType }, syntheticToken(loc));
		castThis.nodeType = actorRefType;
		const sysSelfSym = mintSym(ctx, SymbolKind.Variable, "_self", actorRefType);
		const selfDecl = makeVarDecl(sysSelfSym.name, castThis, DeclKind.Const, loc);
		selfDecl.nodeType = actorRefType;
		selfDecl.resolvedSym = sysSelfSym;
		stmts.push(selfDecl);
		const selfRef = makeIdentResolved(sysSelfSym, loc);
		selfRef.nodeType = actorRefType;

		const smsg = sysParamSyms[1];
		const systemMessage = (kind: int32, impl: Symbol, fields: int32): void => {
			const args: Node[] = [selfRef];
			for (let f = 0; f < fields; f += 1) {
				args.push(makeCall(compilerProcRef(ctx, "msMsgGetDouble", loc), [makeTypedIdentResolved(smsg, null, loc), makeNumber(f, loc)], loc));
			}
			const call = makeCall(makeIdentResolved(impl, loc), args, loc);
			call.resolvedSym = null;
			const branch: Node[] = [];
			if (lowered.suspendingHooks.has(impl)) {
				const implFutSym = mintSym(ctx, SymbolKind.Variable, "_implFut", VOID_PTR);
				const implFutDecl = makeVarDecl(implFutSym.name, call, DeclKind.Const, loc);
				implFutDecl.nodeType = VOID_PTR;
				implFutDecl.resolvedSym = implFutSym;
				branch.push(implFutDecl);
				const selfPid = makeMember(makeIdentResolved(sysSelfSym, loc), "pid", loc);
				selfPid.nodeType = getSysType(TypeKind.Int64);
				const noReply = makeNull(loc);
				noReply.nodeType = VOID_PTR;
				branch.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msActorSuspendReplyVoid", loc), [
					makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [selfPid], loc),
					makeIdentResolved(implFutSym, loc),
					noReply,
				], loc), loc));
			} else {
				branch.push(makeExprStmt(call, loc));
			}
			const isKind = makeBinary(
				makeCall(compilerProcRef(ctx, "msMsgKind", loc), [makeTypedIdentResolved(smsg, null, loc)], loc),
				"===", makeNumber(kind, loc), loc);
			stmts.push(createNode(NodeKind.IfStmt, {
				condition: isKind, consequent: makeBlock(branch, loc),
				alternate: makeBlock([], loc),
			}, syntheticToken(loc)));
		};
		if (onExit != null) systemMessage(-1, onExit, 2);
		if (onDown != null) systemMessage(-2, onDown, 3);
		if (onIdle != null) systemMessage(-3, onIdle, 0);

		const sysHandlerBody = makeBlock(stmts, loc);
		const sysHandlerNode = createNode(NodeKind.FunctionDecl, {
			fnName: sysHandlerName, params: ["this", "_smsg"],
			fnParamTypes: [name, "void"], fnBody: sysHandlerBody,
			fnFlags: "", fnReturnType: "void", fnDefaults: [],
			nativeName: "", nameLocation: d.nameLocation,
		}, syntheticToken(loc));
		const sysType = createFunction([createPtr(voidType()), createPtr(voidType())], ["this", "_smsg"], voidType());
		sysHandlerNode.nodeType = sysType;
		sysHandlerNode.paramSyms = sysParamSyms;
		const sysSym = mintSym(ctx, SymbolKind.Function, sysHandlerName, sysType);
		sysHandlerNode.resolvedSym = sysSym;
		result.push(sysHandlerNode);
		lowered.sysMsg = sysSym;
	}

	const dispatchNode = emitActorDispatch(d, name, actorType, methods, ctx, loc);
	result.push(dispatchNode);
	lowered.dispatch = dispatchNode.resolvedSym;
	emitActorDrop(name, methods, lowered.drop, ctx, loc, result);
	wireActorConstructor(stateClass, lowered, actorType, loc, ctx);

	return result;
}

// ===== Program-level: expand ActorDecl + inject include + rewrite new =====

function expandActorDecls(program: Node, actors: ActorLowered[], ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const newStmts: Node[] = [];

	for (const stmt of pd.programStmts) {
		if (stmt.kind == NodeKind.ActorDecl && declGenericParams(stmt) != "") continue;
		if (stmt.kind == NodeKind.ActorDecl) {
			const expanded = lowerActorDecl(stmt, stmt.location, ctx, actors);
			for (const n of expanded) newStmts.push(n);
			continue;
		}
		if (stmt.kind == NodeKind.ExportDecl) {
			const ed = stmt.data as ExportDeclData;
			if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.ActorDecl && declGenericParams(ed.exportedDecl) != "") continue;
			if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.ActorDecl) {
				const expanded = lowerActorDecl(ed.exportedDecl, ed.exportedDecl.location, ctx, actors);
				for (const n of expanded) {
					newStmts.push(createNode(NodeKind.ExportDecl, {
						exportedDecl: n,
					}, syntheticToken(stmt.location)));
				}
				continue;
			}
		}
		newStmts.push(stmt);
	}

	pd.programStmts = newStmts;

	if (actors.length > 0) includeActorRuntime(ctx);
	return program;
}

function includeActorRuntime(ctx: TransformContext): void {
	if (ctx.checkerCtx == null || ctx.checkerCtx.includeDirectives.indexOf("runtime/actor/actor.h") >= 0) return;
	if (ctx.checkerCtx.includeDirectives != "") ctx.checkerCtx.includeDirectives = ctx.checkerCtx.includeDirectives + "\n";
	ctx.checkerCtx.includeDirectives = ctx.checkerCtx.includeDirectives + "runtime/actor/actor.h";
}

// The routines lowering emitted for one actor of this module; the actor's constructor wires them.
interface ActorLowered {
	actorSym: Symbol;
	dispatch: Symbol | null;
	drop: Symbol;
	onTerminate: Symbol | null;
	onExit: Symbol | null;
	onDown: Symbol | null;
	onIdle: Symbol | null;
	suspendingHooks: HashSet<Symbol>;
	sysMsg: Symbol | null;
	ctor: Symbol | null;
}

function actorPidMember(thisSym: Symbol, loc: SourceLocation): Node {
	const member = makeMember(makeIdentResolved(thisSym, loc), "pid", loc);
	member.nodeType = getSysType(TypeKind.Int64);
	return member;
}

function generateActorWiring(thisSym: Symbol, actor: ActorLowered, loc: SourceLocation, ctorParams: Symbol[], ctx: TransformContext): Node[] {
	const result: Node[] = [];
	const actorName = actor.actorSym.name;
	const dSym = actor.dispatch;
	if (dSym == null) throw new Error(`internal: actor '${actorName}' declares no message method, so its constructor has no dispatch to wire`);
	const createCall = makeCall(compilerProcRef(ctx, "msActorCreatePid", loc), [
		makeIdentResolved(thisSym, loc),
		makeIdentResolved(dSym, loc),
		makeIdentResolved(actor.drop, loc),
	], loc);
	result.push(makeExprStmt(makeBinary(actorPidMember(thisSym, loc), "=", createCall, loc), loc));
	const registerCall = makeCall(compilerProcRef(ctx, "msActorRegister", loc), [
		makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [actorPidMember(thisSym, loc)], loc),
	], loc);
	result.push(makeExprStmt(registerCall, loc));
	result.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msIncRef", loc), [makeIdentResolved(thisSym, loc)], loc), loc));
	const onTerminate = actor.onTerminate;
	if (onTerminate != null) {
		const setTermCall = makeCall(compilerProcRef(ctx, "msActorSetOnTerminate", loc), [
			makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [actorPidMember(thisSym, loc)], loc),
			makeIdentResolved(onTerminate, loc),
		], loc);
		result.push(makeExprStmt(setTermCall, loc));
	}
	const sysMsg = actor.sysMsg;
	if (sysMsg != null) {
		const setSysCall = makeCall(compilerProcRef(ctx, "msActorSetSystemMsgHandler", loc), [
			makeCall(compilerProcRef(ctx, "msActorFromPid", loc), [actorPidMember(thisSym, loc)], loc),
			makeIdentResolved(sysMsg, loc),
		], loc);
		result.push(makeExprStmt(setSysCall, loc));
	}
	if (actor.onExit != null) {
		const trapCall = makeCall(compilerProcRef(ctx, "msActorTrapExits", loc), [
			actorPidMember(thisSym, loc),
			makeNumber(1, loc),
		], loc);
		result.push(makeExprStmt(trapCall, loc));
	}
	const ctor = actor.ctor;
	if (ctor != null) {
		const ctorArgs: Node[] = [makeIdentResolved(thisSym, loc)];
		const takes: Node[] = [];
		for (let i = 1; i < ctorParams.length; i += 1) {
			const param = ctorParams[i];
			if (!mayHoldCycleRoot(param.symbolType, ctx)) {
				ctorArgs.push(makeIdentResolved(param, loc));
				continue;
			}
			result.push(disownStmt(makeIdentResolved(param, loc), param.symbolType, loc, ctx));
			const taken = freshOwnedSym(ctx, "taken_" + param.name, param.symbolType);
			const src = makeMoveExpr(makeIdentResolved(param, loc), loc);
			src.nodeType = param.symbolType;
			const decl = makeVarDecl(taken.name, src, DeclKind.Let, loc);
			decl.resolvedSym = taken;
			decl.nodeType = param.symbolType;
			takes.push(decl);
			ctorArgs.push(makeIdentResolved(taken, loc));
		}
		const ctorCall = makeCall(makeIdentResolved(ctor, loc), ctorArgs, loc);
		ctorCall.resolvedSym = null;
		result.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msActorCtorEnter", loc), [actorPidMember(thisSym, loc)], loc), loc));
		const leave = makeExprStmt(makeCall(compilerProcRef(ctx, "msActorCtorLeave", loc), [actorPidMember(thisSym, loc)], loc), loc);
		result.push(makeTryFinally(makeBlock(takes.concat([makeExprStmt(ctorCall, loc)]), loc), makeBlock([leave], loc), loc));
	}
	return result;
}

function wireActorConstructor(classNode: Node, actor: ActorLowered, actorType: Type, loc: SourceLocation, ctx: TransformContext): void {
	const d = classNode.data as ClassDeclData;
	let ctor: Node | null = null;
	for (const member of d.classBody) {
		if (member.kind == NodeKind.ConstructorDecl) { ctor = member; break; }
	}
	if (ctor == null) {
		ctor = createNode(NodeKind.ConstructorDecl, {
			ctorParams: [],
			ctorParamTypes: [],
			ctorBody: makeBlock([], loc),
			ctorDefaults: [],
			ctorVisibility: "",
			ctorParamProps: [],
			ctorFlags: "",
		}, syntheticToken(loc));
		ctor.nodeType = createFunction([], [], voidType());
		ctor.resolvedSym = ctorRoutineFor(ctx.checkerCtx, actor.actorSym);
		ctor.paramSyms = [mintSym(ctx, SymbolKind.Parameter, "this", actorType)];
		d.classBody.push(ctor);
	}
	const params = ctor.paramSyms;
	if (params == null || params.length == 0 || params[0].name != "this") {
		reportTransformError(ctx, `internal: actor '${actor.actorSym.name}' constructor has no checked receiver`, ctor.location);
		return;
	}
	const body = (ctor.data as ConstructorDeclData).ctorBody.data as BlockStmtData;
	for (const stmt of generateActorWiring(params[0], actor, loc, params, ctx)) body.statements.push(stmt);
}

function injectActorPoll(program: Node, ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const exitLoc = program.location;
	pd.programStmts.push(makeExprStmt(makeCall(compilerProcRef(ctx, "msActorPollAll", exitLoc), [], exitLoc), exitLoc));
	return program;
}

// ===== Phase 5: Pre-async extraction of suspending actor methods =====

// Pre-async pipeline: extract async actor methods as top-level FunctionDecl so
// asyncDesugar + asyncBridge can process them into stepper state machines.
// Marks extracted methods with methodFlags = "async_actor" sentinel for Phase B.
export function lowerActorPre(program: Node, ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const extracted: Node[] = [];

	for (const stmt of pd.programStmts) {
		let actorNode = stmt;
		if (stmt.kind == NodeKind.ExportDecl) {
			const ed = stmt.data as ExportDeclData;
			if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.ActorDecl) {
				actorNode = ed.exportedDecl;
			}
		}
		if (actorNode.kind != NodeKind.ActorDecl || declGenericParams(actorNode) != "") continue;
		const d = actorNode.data as ActorDeclData;
		const name = d.actorName;

		for (const member of d.actorBody) {
			let m = member;
			if (m.kind == NodeKind.DecoratedDecl) {
				const dd = m.data as DecoratedDeclData;
				if (dd.decoratedNode != null) m = dd.decoratedNode;
			}
			if (m.kind != NodeKind.MethodDecl) continue;
			const md = m.data as MethodDeclData;
			// onTerminate runs while the actor is destroyed and cannot suspend; onExit, onDown and onIdle are visits
			if (md.methodIsStatic || md.methodName == "onTerminate") continue;
			// Detect: method is explicitly async OR its body contains await
			const isAsync = routineFlagSet(md.methodFlags).has(RoutineFlag.Async) || bodyAwaits(md.methodBody);
			if (!isAsync) continue;

			// Extract as top-level FunctionDecl with fnFlags: "async"
			const implName = name + "_" + md.methodName + "_impl";
			// Plain-ref MOVE release now covers ASYNC void methods too: the
			// release wrapper puts the body in try/finally, and try×await
			// splits since the finallyPath port (corpus 420) — the finally
			// rides the async body's completion states. Non-void methods keep
			// BORROW (Amendment I: an awaited CALL holds the borrow on the
			// sender's frame), so they still pass isVoid=false.
			const implVoid = md.methodReturnType == "" || md.methodReturnType == "void";
			const implNode = createNode(NodeKind.FunctionDecl, {
				fnName: implName,
				params: md.methodParams,
				fnParamTypes: md.methodParamTypes,
				fnBody: isLifecycleHook(md.methodName) ? md.methodBody : wrapImplBodyWithShareRelease(disownReturns(md.methodBody, m.nodeType != null ? m.nodeType.typeReturn : null, bodyAwaits(md.methodBody) ? null : keptReleasesBeforeDisown(m, m.nodeType != null ? m.nodeType.typeChildren : null, ctx, actorNode.location), ctx), m, m.nodeType != null ? m.nodeType.typeChildren : null, implVoid, bodyAwaits(md.methodBody), ctx, actorNode.location),
				fnFlags: "async",
				fnReturnType: md.methodReturnType,
				fnDefaults: [],
				nativeName: "",
				nameLocation: md.nameLocation,
			}, syntheticToken(actorNode.location));
			// Wrap return type in Promise<T> so asyncBridge can extract the inner type.
			// The method's original type is (self, args) → T; we need (self, args) → Promise<T>.
			let implType = stateReceiverType(m);
			if (implType != null && implType.kind == TypeKind.Function && implType.typeReturn != null) {
				const promiseRet = createPromise(implType.typeReturn);
				implType = createFunction(
					implType.typeChildren != null ? implType.typeChildren : [],
					implType.typeNames != null ? implType.typeNames : [],
					promiseRet,
				);
			}
			implNode.nodeType = implType;
			implNode.typeExprs = m.typeExprs;
			implNode.paramLocations = m.paramLocations;
			implNode.paramSyms = m.paramSyms;
			const implSym = mintSym(ctx, SymbolKind.Function, implName, implType != null ? implType : noneType());
			implNode.resolvedSym = implSym;
			if (implType != null) markValueLayoutParamsAsMutated(implSym, implType.typeChildren);
			recordActorImpl(ctx, m, implSym);
			if (!implVoid) ctx.lendingImpls.add(implSym);
			extracted.push(implNode);

			// Mark as extracted so emitActorMethods (Phase B) skips _impl creation.
			// Clear the original body to prevent double-processing by intermediate passes
			// (e.g., spawnLower walking into both the ActorDecl and the extracted _impl).
			md.methodFlags = "async_actor";
			md.methodBody = makeBlock([], actorNode.location);
		}
	}

	// Append extracted _impl functions to program top-level
	if (extracted.length > 0) {
		noteFact(ctx, ModuleFact.Async);
		for (const fn of extracted) {
			pd.programStmts.push(fn);
		}
	}
	return program;
}

interface ActorHandles {
	ctx: TransformContext;
	handles: HashMap<Symbol, Type>;
	states: HashMap<Symbol, Type>;
	stateTypes: HashSet<Type>;
	receivers: HashMap<Symbol, Symbol>;
	readers: HashMap<Symbol, HashMap<string, Symbol>>;
	seen: HashSet<Type>;
}

function referencedActor(t: Type): Symbol | null {
	if (t.kind != TypeKind.Ref || isAtomicRef(t)) return null;
	if (t.sym != null && t.sym.symbolKind == SymbolKind.Actor) return t.sym;
	const inner = t.typeReturn;
	if (inner != null && inner.kind == TypeKind.Struct && inner.sym != null && inner.sym.symbolKind == SymbolKind.Actor) return inner.sym;
	return null;
}

function handleOf(h: ActorHandles, actor: Symbol): Type {
	const known = h.handles.get(actor);
	if (known != null) return known;
	const handle = freshPrimitive(TypeKind.Int64);
	handle.sym = actor;
	h.handles.set(actor, handle);
	return handle;
}

function stateOf(h: ActorHandles, actor: Symbol): Type {
	const known = h.states.get(actor);
	if (known != null) return known;
	const state = copyTypeShallow(actor.symbolType);
	h.states.set(actor, state);
	h.stateTypes.add(state);
	return state;
}

function handleType(h: ActorHandles, t: Type | null): Type | null {
	if (t == null || h.stateTypes.has(t)) return t;
	const nullable = unwrapRefNullUnion(t);
	const actor = referencedActor(nullable != null ? nullable : t);
	if (actor != null) return handleOf(h, actor);
	if (h.seen.has(t)) return t;
	h.seen.add(t);
	const ownedByFields = ownsOnlyThroughFields(transformInstantiation(h.ctx), t);
	const children = t.typeChildren.map((c: Type): Type => handleType(h, c) as Type);
	const flags = ownedByFields && !children.some(carriesAsgn) ? t.typeFlags.excl(TypeFlag.HasAsgn) : t.typeFlags;
	retypeCheckedParts(t, children, handleType(h, t.typeReturn), handleType(h, t.typeExtra), handleType(h, t.typeInst), flags);
	return t;
}

const USER_HOOK_OPS: AttachedOp[] = [AttachedOp.AttachedDestructor, AttachedOp.AttachedAsgn, AttachedOp.AttachedSink, AttachedOp.AttachedWasMoved, AttachedOp.AttachedDup, AttachedOp.AttachedTrace];

function ownsOnlyThroughFields(st: InstantiationState, t: Type): boolean {
	if (t.kind != TypeKind.Struct && t.kind != TypeKind.Union && t.kind != TypeKind.Tuple) return false;
	return hasAsgnFlag(t) && t.typeChildren.some(carriesAsgn) && !USER_HOOK_OPS.some((op: AttachedOp): boolean => userHookOf(st, t, op) != null);
}

function isHandle(h: ActorHandles, t: Type | null): boolean {
	return t != null && t.sym != null && h.handles.get(t.sym) == t;
}

function handleSymbol(h: ActorHandles, sym: Symbol | null): void {
	if (sym == null || h.receivers.has(sym)) return;
	if (sym.symbolKind == SymbolKind.Actor) {
		handleType(h, sym.symbolType.typeReturn);
		return;
	}
	retypeChecked(sym, handleType(h, sym.symbolType) as Type);
}

function bindReceivers(h: ActorHandles, actor: Symbol, members: Node[]): void {
	for (const member of members) {
		let m = member;
		if (m.kind == NodeKind.DecoratedDecl) m = (m.data as DecoratedDeclData).decoratedNode;
		if (m.kind != NodeKind.MethodDecl && m.kind != NodeKind.ConstructorDecl) continue;
		if (m.kind == NodeKind.MethodDecl && (m.data as MethodDeclData).methodIsStatic) continue;
		const params = m.paramSyms;
		if (params == null || params.length == 0 || params[0].name != "this") throw new Error(`internal: a member of actor '${actor.name}' reached handle lowering without its receiver symbol`);
		retypeChecked(params[0], stateOf(h, actor));
		h.receivers.set(params[0], actor);
	}
}

function bindReceiverAlias(h: ActorHandles, decl: Node): boolean {
	const d = decl.data as VariableDeclData;
	const sym = decl.resolvedSym;
	if (d.declKind != DeclKind.Const || sym == null || d.initializer == null) return false;
	const init = peelHidden(d.initializer);
	const actor = init.kind == NodeKind.Identifier && init.resolvedSym != null ? h.receivers.get(init.resolvedSym) : null;
	if (actor == null) return false;
	const state = stateOf(h, actor);
	init.nodeType = state;
	d.initializer = init;
	retypeChecked(sym, state);
	decl.nodeType = state;
	h.receivers.set(sym, actor);
	return true;
}

function isStateField(actor: Symbol, property: string): boolean {
	const state = actor.symbolType.typeReturn;
	return state != null && state.typeNames.indexOf(property) >= 0;
}

function compareHandleWithNull(h: ActorHandles, d: BinaryExprData): void {
	if (d.operator != "==" && d.operator != "!=" && d.operator != "===" && d.operator != "!==") return;
	if (d.right.kind == NodeKind.NullLiteral && isHandle(h, d.left.nodeType)) d.right = makeAbsent(d.left.nodeType, d.right.location);
	else if (d.left.kind == NodeKind.NullLiteral && isHandle(h, d.right.nodeType)) d.left = makeAbsent(d.right.nodeType, d.left.location);
}

function derefTarget(node: Node): Node {
	return node.kind == NodeKind.HiddenDeref ? (node.data as HiddenDerefData).expr : node;
}

function receiverHandle(h: ActorHandles, receiver: Node, actor: Symbol): Node {
	const pid = makeMember(receiver, "pid", receiver.location);
	pid.nodeType = handleOf(h, actor);
	return pid;
}

// A nonisolated field is read from other threads, so the read is one routine per field:
// pin the actor in an exact hazard slot, copy the field into an independent value, unpin,
// return the copy. The pin never reaches a caller's expression, so operand order and the
// short-circuit and ternary positions keep the read's own place.
function nonisolatedCopy(read: Node, fieldType: Type, loc: SourceLocation, ctx: TransformContext): Node {
	const base = literalBase(fieldType);
	if (base.kind == TypeKind.String) return makeCall(compilerProcRef(ctx, "msActorCopyString", loc), [read], loc);
	if (base.kind == TypeKind.BigInt) return makeCall(compilerProcRef(ctx, "msBigIntClone", loc), [read], loc);
	return read;
}

function nonisolatedReader(h: ActorHandles, owner: Symbol, field: Node, throughDeref: boolean): Symbol {
	const md = field.data as MemberExprData;
	const loc = field.location;
	const key = md.property + (throughDeref ? "*" : "");
	let byField = h.readers.get(owner);
	if (byField == null) {
		byField = new HashMap<string, Symbol>();
		h.readers.set(owner, byField);
	}
	const known = byField.get(key);
	if (known != null) return known;
	const fieldType = field.nodeType!;
	const pidType = getSysType(TypeKind.Int64);
	const slotType = getSysType(TypeKind.Int32);
	const pidSym = mintSym(h.ctx, SymbolKind.Parameter, "pid", pidType);
	const slotSym = mintSym(h.ctx, SymbolKind.Variable, "slot", slotType);
	const valueSym = freshOwnedSym(h.ctx, "nonisolated", fieldType);
	let state = makeHiddenStdConv(makeCall(compilerProcRef(h.ctx, "msActorPinnedState", loc), [makeTypedIdentResolved(slotSym, slotType, loc)], loc), stateOf(h, owner), loc);
	if (throughDeref) state = makeHiddenDeref(state, loc);
	const read = makeMember(state, md.property, loc);
	read.nodeType = fieldType;
	read.resolvedSym = field.resolvedSym;
	const stmts: Node[] = [
		makeLocalDecl(slotSym, makeCall(compilerProcRef(h.ctx, "msActorPin", loc), [makeTypedIdentResolved(pidSym, pidType, loc)], loc), slotType, loc),
		makeLocalDecl(valueSym, nonisolatedCopy(read, fieldType, loc, h.ctx), fieldType, loc),
		makeExprStmt(makeCall(compilerProcRef(h.ctx, "msActorUnpin", loc), [makeTypedIdentResolved(slotSym, slotType, loc)], loc), loc),
		makeReturn(makeTypedIdentResolved(valueSym, fieldType, loc), loc),
	];
	const fnSym = mintSym(h.ctx, SymbolKind.Function, "$nonisolated" + generatedFnCount().toString(), null);
	const fnNode = makeFnDecl(fnSym.name, [pidSym], ["int64"], makeBlock(stmts, loc), "", "", loc);
	fnNode.nodeType = createFunction([pidType], ["pid"], fieldType);
	fnSym.symbolType = fnNode.nodeType;
	fnNode.resolvedSym = fnSym;
	addGeneratedFn(fnNode);
	byField.set(key, fnSym);
	return fnSym;
}

// A call through the running actor's own receiver runs the method body on this turn,
// so its receiver stays the state the body reads instead of becoming the actor's pid.
function lowerSelfCall(h: ActorHandles, node: Node): Node {
	const cd = node.data as CallExprData;
	const base = cd.callee.kind == NodeKind.MemberExpr ? derefTarget((cd.callee.data as MemberExprData).object) : null;
	const actor = base != null && base.kind == NodeKind.Identifier && base.resolvedSym != null ? h.receivers.get(base.resolvedSym) : null;
	if (base == null || actor == null) throw new Error("internal: an actor self-call reached handle lowering without the running actor's receiver");
	base.nodeType = stateOf(h, actor);
	cd.arguments = cd.arguments.map((arg: Node): Node => lowerHandleNode(h, arg));
	node.nodeType = handleType(h, node.nodeType);
	return node;
}

function lowerHandleNode(h: ActorHandles, node: Node): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.Identifier) {
		const sym = node.resolvedSym;
		const actor = sym != null ? h.receivers.get(sym) : null;
		if (actor != null) {
			node.nodeType = stateOf(h, actor);
			return receiverHandle(h, node, actor);
		}
		if (sym != null && sym.symbolKind == SymbolKind.Actor) return node;
		node.nodeType = handleType(h, node.nodeType);
		handleSymbol(h, sym);
		return node;
	}
	if (node.kind == NodeKind.MemberExpr) {
		const md = node.data as MemberExprData;
		const base = derefTarget(md.object);
		const actor = base.kind == NodeKind.Identifier && base.resolvedSym != null ? h.receivers.get(base.resolvedSym) : null;
		if (actor != null && isStateField(actor, md.property)) base.nodeType = stateOf(h, actor);
		else if (md.object.kind == NodeKind.HiddenDeref) {
			const deref = md.object.data as HiddenDerefData;
			deref.expr = lowerHandleNode(h, deref.expr);
		} else md.object = lowerHandleNode(h, md.object);
		node.nodeType = handleType(h, node.nodeType);
		handleSymbol(h, node.resolvedSym);
		const handle = derefTarget(md.object);
		if (md.isOptional || !isHandle(h, handle.nodeType)) return node;
		if (md.property == "pid") return makeHiddenStdConv(handle, getSysType(TypeKind.Int64), node.location);
		const owner = handle.nodeType!.sym!;
		if (!isStateField(owner, md.property)) {
		md.object = handle;
		return node;
	}
		const reader = nonisolatedReader(h, owner, node, md.object.kind == NodeKind.HiddenDeref);
		includeActorRuntime(h.ctx);
		const read = makeCall(makeTypedIdentResolved(reader, reader.symbolType, node.location), [handle], node.location);
		read.nodeType = node.nodeType;
		return read;
	}
	if (node.kind == NodeKind.CallExpr && node.flags.has(NodeFlag.ActorSelfCall)) return lowerSelfCall(h, node);
	if (node.kind == NodeKind.VariableDecl && bindReceiverAlias(h, node)) return node;
	if (node.kind == NodeKind.ActorDecl) {
		const actor = node.resolvedSym;
		if (actor == null) throw new Error(`internal: actor '${(node.data as ActorDeclData).actorName}' reached handle lowering without a symbol`);
		bindReceivers(h, actor, (node.data as ActorDeclData).actorBody);
		handleSymbol(h, actor);
		mapChildren(node, (child: Node): Node => lowerHandleNode(h, child));
		return node;
	}
	mapChildren(node, (child: Node): Node => lowerHandleNode(h, child));
	if (node.kind == NodeKind.NewExpr && node.nodeType != null) {
		const actor = referencedActor(node.nodeType);
		if (actor != null) {
			node.nodeType = stateOf(h, actor);
			return receiverHandle(h, node, actor);
		}
	}
	if (node.kind == NodeKind.HiddenDeref && isHandle(h, (node.data as HiddenDerefData).expr.nodeType)) return (node.data as HiddenDerefData).expr;
	node.nodeType = handleType(h, node.nodeType);
	if (node.kind == NodeKind.NullLiteral && isHandle(h, node.nodeType)) return makeAbsent(node.nodeType, node.location);
	if (node.kind == NodeKind.BinaryExpr) compareHandleWithNull(h, node.data as BinaryExprData);
	handleSymbol(h, node.resolvedSym);
	if (node.paramSyms != null) {
		for (const p of node.paramSyms) handleSymbol(h, p);
	}
	return node;
}

export function lowerActorHandles(program: Node, ctx: TransformContext): Node {
	const h: ActorHandles = {
		ctx,
		handles: new HashMap<Symbol, Type>(),
		states: new HashMap<Symbol, Type>(),
		stateTypes: new HashSet<Type>(),
		receivers: new HashMap<Symbol, Symbol>(),
		readers: new HashMap<Symbol, HashMap<string, Symbol>>(),
		seen: new HashSet<Type>(),
	};
	return lowerHandleNode(h, program);
}

// ===== Entry Point =====

export function lowerActor(program: Node, ctx: TransformContext): Node {
	const actors: ActorLowered[] = [];
	const expanded = expandActorDecls(program, actors, ctx);
	if (actors.length == 0) return expanded;
	return injectActorPoll(expanded, ctx);
}

function programAwaits(src: string): boolean {
	const parsed = parseInput(src);
	if (!parsed.ok) throw new Error("parse: " + src);
	return bodyAwaits(parsed.value);
}

test "an await under any statement kind marks the body as suspending" {
	assert programAwaits("switch (k) { case 1: { const r = await g(); } }");
	assert programAwaits("for (const x in o) { await g(); }");
	assert programAwaits("outer: while (true) { await g(); }");
	assert programAwaits("throw new Error(await g());");
	assert programAwaits("if (c) { switch (k) { default: h(await g()); } }");
}

test "an await inside a nested function does not mark the body" {
	assert !programAwaits("switch (k) { case 1: { const f = async () => await g(); } }");
	assert !programAwaits("if (c) { async function f() { await g(); } }");
}
