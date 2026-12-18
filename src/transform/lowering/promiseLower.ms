// Promise Lowering — rewrites @builtin("Promise*") / waitFor / new Promise
// calls into runtime intrinsics. Extracted from `builtinLower.ms` so all
// Promise-related transform logic lives in one cohesive module, alongside
// the other async/spawn lowering passes (asyncBridge.ms, awaitLower.ms,
// spawnGroupLower.ms).
//
// Dispatched from `builtinLower.ms:lowerBuiltinCall` via `tryLowerPromiseBuiltin`
// — returns a rewritten Node when the builtinKind belongs to the Promise family,
// otherwise returns null so the caller continues with other handlers.
//
// What lives here:
//   - per-T suffix/dispatch helpers (futureTypedSuffix, futureThenFnForInner,
//     futureCatchFnForInner, promiseAllFnForInner)
//   - box/unbox helpers for primitive values flowing through msFuture* slots
//   - typeTagFor (int/double/string/ptr tag dispatch for msFutureThenTyped etc.)
//   - handlers for PromiseThen / PromiseCatch / PromiseFinally / PromiseResolve
//     / PromiseSpawn / PromiseAll / WaitFor
//   - `new Promise(executor)` rewrite
//
// The future storage contract (inlineInFuture / boxedInFuture) lives in `../util`
// — shared by asyncBridge, builtinLower, and promiseLower. Keeping it in any one
// of them would create a circular import.

import { Node, NodeKind, NodeFlag, createNodeAt, SourceLocation, CallExprData, MemberExprData, Type, TypeKind, SymbolKind, BuiltinKind } from "../../ast/node";
import { awaitedType, unwrapRef, createFunction, typeDisplayName, literalBase, isAwaitable, createRef, createArray, createPromise, voidType, unwrapRefNullUnion } from "../../checker/types";
import { TransformContext, mintSym } from "../context";
import { clonePlace } from "../place";
import { promisePendingAlloc, makeRetFutAlloc, ownedCompletion } from "./asyncBridge";
import { makeCall, makeNumber, inlineInFuture, boxedInFuture, compilerProcRef, generatedProc, makeTypedIdentResolved, makeValueShareFn, makeLocalDecl, makeReturn, makeBlock, makeFnDecl, generatedFnCount, addGeneratedFn, ownedInFuture, makeFutureDropClosure, futureRepr, makeFutureRead, cloneIdent, makeIdentResolved, makeArrayAccess, makeNull } from "../util";

// ===== Type-tag dispatch =====

// Runtime type-tag for msFutureThenTyped / msFutureCatchTyped. Matches
// MS_TYPETAG_* in runtime/promise/combinator.h (0=ptr, 1=int, 2=double, 3=string, 4=void).
function typeTagFor(t: Type | null): number {
	if (t == null) return 0;
	return match (literalBase(t).kind) {
		TypeKind.Void => 4,
		TypeKind.Number | TypeKind.Float64 | TypeKind.Float32 => 2,
		TypeKind.String => 3,
		TypeKind.Struct | TypeKind.Ref | TypeKind.Ptr | TypeKind.Array => 0,
		_ => 1,  // int8-64, uint8-64, bool, enum — all fit in void*
	};
}

// ===== Per-T suffix + dispatch name helpers =====

// Map Promise<T> inner type to the typed T suffix used by msFuture*_<T>
// variants (Chain, Then, Catch, Finally). Returns "" if no typed variant
// exists (caller must fall back to the untyped/boxed path).
// Correct for futures with inline typed storage (populated via msFutureCompleteT).
function futureTypedSuffix(t: Type | null): string {
	if (t == null) return "";
	return match (literalBase(t).kind) {
		TypeKind.Number | TypeKind.Float64 | TypeKind.Float32 => "double",
		TypeKind.Int32 | TypeKind.Int16 | TypeKind.Int8
			| TypeKind.Uint32 | TypeKind.Uint16 | TypeKind.Uint8
			| TypeKind.Enum => "int32",
		TypeKind.Int64 | TypeKind.Uint64 => "int64",
		TypeKind.Boolean => "bool",
		TypeKind.String => "msString",
		TypeKind.Ref | TypeKind.Ptr => "ptr",
		_ => "",  // struct, array, void, unknown → fall through to boxed path
	};
}

function futureThenFnForInner(t: Type | null): string {
	if (t != null && t.kind == TypeKind.Ref) return "msFutureThen_ref";
	const suffix = futureTypedSuffix(t);
	return suffix == "" ? "" : "msFutureThen_" + suffix;
}

function futureCatchFnForInner(t: Type | null): string {
	const suffix = futureTypedSuffix(t);
	return suffix == "" ? "" : "msFutureCatch_" + suffix;
}

// Per-type Promise.all variant name — picks msPromiseAllFor_msFuture_<suffix>
// for primitive/string/ptr/struct inner types; void and null results are arrays
// of the null carrier, so they collect through the ptr instance. Returns "" only
// for an array (falls through to legacy generic msPromiseAll). Struct types use their
// declared typeName which matches codegen's mangle(getTypeDesc(t)) for simple
// names — genFutureType emits the matching MS_PROMISE_ALL_FOR instance.
function promiseAllFnForInner(raw: Type | null, raiser: boolean): string {
	const t = futureRepr(raw);
	if (t != null && (t.kind == TypeKind.Void || t.kind == TypeKind.Null)) return "msPromiseAllFor_msFuture_ptr";
	const suffix = futureTypedSuffix(t);
	if (suffix != "") return "msPromiseAllFor_msFuture_" + suffix;
	if (t != null && t.kind == TypeKind.Struct && t.typeName != "") {
		return "msPromiseAllFor_msFuture_" + t.typeName;
	}
	if (t != null && (t.kind == TypeKind.BigInt || unwrapRefNullUnion(t) != null)) return "msPromiseAllFor_msFuture_ptr";
	// Codegen names the per-type instance; this name only routes the call there.
	if (boxedInFuture(t, raiser)) return "msPromiseAllFor_msFuture_value";
	return "";
}

// ===== Call-construction helpers =====

// Build a call to `fnName(args...)` and tag it with the requested result type.
// Consolidates the "makeCall + nodeType + return" pattern used by builtin
// replacements.
function mkTypedCall(fnName: string, args: Node[], nodeType: Type | null, loc: SourceLocation, ctx: TransformContext): Node {
	const call = makeCall(compilerProcRef(ctx, fnName, loc), args, loc);
	call.nodeType = nodeType;
	return call;
}

// ===== Builtin handlers =====

// Promise.then/catch/finally — rewrite to typed C runtime calls.
// Typed variants (msFutureThen_<T>, msFutureCatch_<T>)
// read input.value via the correct typed struct cast, preserving msString
// (16B) and primitive widths on pass-through. Struct/array/void/unknown
// fall back to the legacy tag-dispatch path.
function lowerPromiseThenCatchFinally(node: Node, builtinKind: BuiltinKind, loc: SourceLocation, raiser: boolean, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	const receiverFirst = cd.callee.kind != NodeKind.MemberExpr;
	if (cd.arguments.length < (receiverFirst ? 2 : 1)) return node;
	const receiver = receiverFirst ? cd.arguments[0] : (cd.callee.data as MemberExprData).object;
	const handlers: Node[] = [];
	for (let i = receiverFirst ? 1 : 0; i < cd.arguments.length; i += 1) handlers.push(cd.arguments[i]);
	const innerType = futureRepr(awaitedType(receiver.nodeType));
	const cb = handlers[0];
	return match (builtinKind) {
		BuiltinKind.PromiseThen => {
			const onRejected = handlers.length > 1 ? handlers[1] : null;
			const typedFn = futureThenFnForInner(innerType);
			if (typedFn != "") {
				if (onRejected != null) return mkTypedCall(typedFn + "WithRejected", [receiver, cb, onRejected], node.nodeType, loc, ctx);
				return mkTypedCall(typedFn, [receiver, cb], node.nodeType, loc, ctx);
			}
			if (boxedInFuture(innerType, raiser) && innerType!.kind != TypeKind.Array) {
				return mkTypedCall("msFutureThenBoxed", onRejected != null ? [receiver, cb, onRejected] : [receiver, cb], node.nodeType, loc, ctx);
			}
			const tag = makeNumber(typeTagFor(innerType), loc);
			if (onRejected != null) return mkTypedCall("msFutureThenTypedWithRejected", [receiver, cb, tag, onRejected], node.nodeType, loc, ctx);
			return mkTypedCall("msFutureThenTyped", [receiver, cb, tag], node.nodeType, loc, ctx);
		},
		BuiltinKind.PromiseCatch => {
			const typedFn = futureCatchFnForInner(innerType);
			if (typedFn != "") return mkTypedCall(typedFn, [receiver, cb], node.nodeType, loc, ctx);
			return mkTypedCall("msFutureCatchTyped", [receiver, cb, makeNumber(0, loc)], node.nodeType, loc, ctx);
		},
		_ => {
			// PromiseFinally — wildcard is safe: outer dispatch restricts to these three.
			const finallyArgs: Node[] = [receiver];
			for (const a of handlers) { finallyArgs.push(a); }
			return mkTypedCall("msFutureFinally", finallyArgs, node.nodeType, loc, ctx);
		},
	};
}

// Promise.resolve(value): a generated top-level function creates the future for T and
// completes it through ownedCompletion, so the future owns the string, struct, array,
// object or closure it was resolved with (Amendment O) like an async return does.
function lowerPromiseResolve(node: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	if (cd.arguments.length < 1) return node;
	const promiseType = node.nodeType!;
	const held = awaitedType(promiseType);
	if (held == null) return node;

	const valueSym = mintSym(ctx, SymbolKind.Parameter, "value", held);
	const futSym = mintSym(ctx, SymbolKind.Variable, "$fut", promiseType);
	const written = held.kind == TypeKind.Void ? null : makeTypedIdentResolved(valueSym, held, loc);
	const stmts: Node[] = [makeLocalDecl(futSym, makeRetFutAlloc(held, ctx.raiserBackend, loc, ctx), promiseType, loc)];
	for (const s of ownedCompletion(futSym, held, written, promiseType, loc, ctx)) stmts.push(s);
	stmts.push(makeReturn(makeTypedIdentResolved(futSym, promiseType, loc), loc));

	const fnSym = mintSym(ctx, SymbolKind.Function, "$resolved" + generatedFnCount().toString(), null);
	const fnNode = makeFnDecl(fnSym.name, [valueSym], [typeDisplayName(held)], makeBlock(stmts, loc), "", "", loc);
	fnNode.nodeType = createFunction([held], ["value"], promiseType);
	fnSym.symbolType = fnNode.nodeType;
	fnNode.resolvedSym = fnSym;
	addGeneratedFn(fnNode);

	const call = makeCall(makeTypedIdentResolved(fnSym, fnNode.nodeType, loc), [cd.arguments[0]], loc);
	call.nodeType = promiseType;
	return call;
}

// spawn(fn) lowering:
// - String returns → msSpawnInto(msFutureCreateInline<T>(), fn). Worker memcpys the
//   boxed result into the typed-inline fut, frees the box.
// - Everything else → msSpawn(fn). The worker stores the closure's boxed void*
//   result in the future slot: primitive bits directly, struct/tuple/GI as the
//   heap-box pointer — matching boxedInFuture readers (msUnboxStruct).
// Each call's nodeType is its true result type (Promise<T>). Codegen extracts T via
// awaitedType — no more abuse of nodeType as a sizeof-hint.
// A spawn that lowerHeldSpawns gave its routine's held list submits through the
// held variants, which run it under the list's cancel flag and keep a reference.
// A timed spawn's options object is never such a list: the checker requires a
// timed spawn to be awaited where it is written, and the await joins it.
function lowerPromiseSpawn(node: Node, loc: SourceLocation, raiser: boolean, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	const innerType = awaitedType(node.nodeType);
	// The list is typed Ptr<void>; a generator frame or a closure env may have
	// turned its identifier into a field read by now, so its type names it.
	const last = cd.arguments.length == 2 ? cd.arguments[1] : null;
	const held = last != null && last.nodeType != null && last.nodeType.kind == TypeKind.Ptr ? last : null;
	const lends = !raiser && !node.flags.has(NodeFlag.Isolated);
	if (inlineInFuture(innerType, raiser)) {
		const futAlloc = makeCall(compilerProcRef(ctx, "msFutureCreateInline", loc), [], loc);
		futAlloc.nodeType = node.nodeType;  // Promise<T>
		const spawnInto = held != null
			? makeCall(compilerProcRef(ctx, "msSpawnIntoHeldSubmit", loc), [futAlloc, cd.arguments[0], held], loc)
			: makeCall(compilerProcRef(ctx, "msSpawnInto", loc), [futAlloc, cd.arguments[0]], loc);
		spawnInto.nodeType = node.nodeType;  // Promise<T>
		return held == null && lends ? lendFuture(spawnInto, loc, ctx) : spawnInto;
	}
	const spawnCall = held != null
		? makeCall(compilerProcRef(ctx, "msSpawnHeldSubmit", loc), [held, cd.arguments[0]], loc)
		: makeCall(compilerProcRef(ctx, "msSpawn", loc), cd.arguments, loc);
	spawnCall.nodeType = node.nodeType;
	return held == null && lends ? lendFuture(spawnCall, loc, ctx) : spawnCall;
}

export function lendFuture(fut: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const noted = makeCall(compilerProcRef(ctx, "msActorLendFuture", loc), [fut], loc);
	noted.nodeType = fut.nodeType;
	return noted;
}

// T4: a spawn future drops a result nobody took when the future is destroyed,
// which the submit-time completion ref holds back until the task has settled.
function dropUnreadResult(spawnCall: Node, ctx: TransformContext, loc: SourceLocation): Node {
	const innerType = awaitedType(spawnCall.nodeType);
	if (!ownedInFuture(innerType, ctx.raiserBackend)) return spawnCall;
	const call = makeCall(compilerProcRef(ctx, "msFutureDropUnread", loc), [spawnCall, makeFutureDropClosure(innerType, ctx, loc)], loc);
	call.nodeType = spawnCall.nodeType;
	return call;
}

// Promise.all(Promise<T>[]) — dispatch to typed variant per inner T.
// Post typed-inline-storage refactor, the generic msPromiseAll reads f->value
// as void* which truncates any struct value (msString, tuples, user structs).
// msPromiseAllFor_msFuture_<T> uses the typed struct cast + per-T copy and
// builds the proper T[] result (msNumberArray / msStringArray / T##Array…).
// Unknown inner types fall through to the generic path but will read garbage —
// caller's responsibility to type the argument correctly.
function lowerPromiseAll(node: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	if (cd.arguments.length < 1 || cd.arguments[0].nodeType == null) return node;
	const argArrType = unwrapRef(cd.arguments[0].nodeType!);
	if (argArrType.kind == TypeKind.Tuple) return awaitedType(node.nodeType)!.kind == TypeKind.Void ? lowerPromiseJoinSlots(node, loc, ctx) : node;
	// argArrType peels Ref<Array<Promise<T>>> to Array<Promise<T>>;
	// typeReturn is Promise<T>; awaitedType is T.
	const elementPromise = argArrType.typeReturn;
	const innerT = elementPromise != null ? awaitedType(elementPromise) : null;
	const typedFn = promiseAllFnForInner(innerT, ctx.raiserBackend);
	if (typedFn == "") return node;
	const typedCallee = makeTypedIdentResolved(generatedProc(ctx.checkerCtx, typedFn), null, loc);
	const typedSym = typedCallee.resolvedSym;
	if (typedSym.builtinKind != BuiltinKind.None && typedSym.builtinKind != BuiltinKind.PromiseAllFor) {
		throw new Error(`internal: typed Promise.all '${typedFn}' is already the builtin '${typedSym.builtinKind}'`);
	}
	typedSym.builtinKind = BuiltinKind.PromiseAllFor;
	const typedCall = makeCall(typedCallee, [cd.arguments[0], makeValueShareFn(innerT!, ctx, loc)], loc);
	typedCall.nodeType = node.nodeType;
	return typedCall;
}

function lowerPromiseFirst(node: Node, builtinKind: BuiltinKind, loc: SourceLocation, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	if (cd.arguments.length < 1) return node;
	const innerT = awaitedType(node.nodeType);
	if (innerT == null || innerT.kind == TypeKind.Void || innerT.kind == TypeKind.Never || innerT.kind == TypeKind.Array) return node;
	const kind = builtinKind == BuiltinKind.PromiseRace ? BuiltinKind.PromiseRaceFor : BuiltinKind.PromiseAnyFor;
	const typedCallee = makeTypedIdentResolved(generatedProc(ctx.checkerCtx, "ms" + kind), null, loc);
	const typedSym = typedCallee.resolvedSym;
	if (typedSym.builtinKind != BuiltinKind.None && typedSym.builtinKind != kind) {
		throw new Error(`internal: typed ${builtinKind} 'ms${kind}' is already the builtin '${typedSym.builtinKind}'`);
	}
	typedSym.builtinKind = kind;
	const typedCall = makeCall(typedCallee, [cd.arguments[0], makeValueShareFn(innerT, ctx, loc), makeFutureDropClosure(innerT, ctx, loc)], loc);
	typedCall.nodeType = node.nodeType;
	return typedCall;
}

function slotOf(values: Node, index: int32, loc: SourceLocation): Node {
	const slot = makeArrayAccess(clonePlace(values, loc), makeNumber(index, loc), loc);
	slot.nodeType = values.nodeType!.typeChildren[index];
	return slot;
}

function slotRead(values: Node, index: int32, ctx: TransformContext, loc: SourceLocation): Node {
	const slot = values.nodeType!.typeChildren[index];
	if (!isAwaitable(slot)) return slotOf(values, index, loc);
	const held = awaitedType(slot)!;
	return held.kind == TypeKind.Void ? makeNull(loc) : makeFutureRead((): Node => slotOf(values, index, loc), held, ctx.raiserBackend, loc, ctx);
}

function tupleSlots(values: Node): readonly Unowned<Type>[] {
	const t = values.nodeType;
	if (t == null || t.kind != TypeKind.Tuple) throw new Error("internal: a tuple of promises has type " + (t != null ? typeDisplayName(t) : "none"));
	return t.typeChildren;
}

// msPromiseJoinSlots(values): settles as Promise.all of the tuple's promises does, with no value.
function lowerPromiseJoinSlots(node: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const values = (node.data as CallExprData).arguments[0];
	const slots = tupleSlots(values);
	const promises: Node[] = [];
	for (let i = 0; i < slots.length; i += 1) {
		if (isAwaitable(slots[i])) promises.push(slotOf(values, i, loc));
	}
	const list = createNodeAt(NodeKind.ArrayLiteral, { elements: promises }, loc);
	list.nodeType = createRef(createArray(createPromise(voidType())));
	const join = mkTypedCall("msPromiseAll", [list], node.nodeType, loc, ctx);
	join.flags = node.flags;
	return join;
}

// msPromiseReadSlots(values): the tuple of what each settled promise holds, and of the other slots as they are.
function lowerPromiseReadSlots(node: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const values = (node.data as CallExprData).arguments[0];
	const slots = tupleSlots(values);
	const reads: Node[] = [];
	for (let i = 0; i < slots.length; i += 1) reads.push(slotRead(values, i, ctx, loc));
	const tuple = createNodeAt(NodeKind.ArrayLiteral, { elements: reads }, loc);
	tuple.nodeType = node.nodeType;
	return tuple;
}

// msPromiseRead<T>(p): the value of a finished promise, by the routine its T selects. The argument
// is read more than once by the owning arm, so it is a plain identifier.
function lowerPromiseRead(node: Node, loc: SourceLocation, ctx: TransformContext): Node {
	const cd = node.data as CallExprData;
	const arg = cd.arguments[0];
	const t = node.nodeType;
	if (arg.nodeType != null && arg.nodeType.kind == TypeKind.Tuple) return lowerPromiseReadSlots(node, loc, ctx);
	if (arg.kind != NodeKind.Identifier) throw new Error("internal: msPromiseRead takes a plain identifier, got " + arg.kind);
	if (t == null) throw new Error("internal: msPromiseRead has no result type");
	if (t.kind == TypeKind.Void) {
		const check = makeCall(compilerProcRef(ctx, "msFutureCheckErr", loc), [arg], loc);
		check.nodeType = t;
		return check;
	}
	const fut = (): Node => arg.resolvedSym != null ? makeIdentResolved(arg.resolvedSym!, loc) : cloneIdent(arg, loc);
	return makeFutureRead(fut, t, ctx.raiserBackend, loc, ctx);
}

// ===== Public dispatch =====

// Dispatch a builtin Promise/WaitFor call. Returns the rewritten Node if
// `builtinKind` belongs to the Promise family, otherwise returns null to
// signal "not my concern, keep looking".
// Caller pattern (builtinLower.ms):
//   const promiseRewrite = tryLowerPromiseBuiltin(node, builtinKind, ctx);
//   if (promiseRewrite !== null) return promiseRewrite;
export function tryLowerPromiseBuiltin(node: Node, builtinKind: BuiltinKind, ctx: TransformContext): Node {
	if (ctx.jsBackend) return null as unknown as Node;
	const loc = node.location;
	if (builtinKind == BuiltinKind.PromiseThen || builtinKind == BuiltinKind.PromiseCatch || builtinKind == BuiltinKind.PromiseFinally) {
		return lowerPromiseThenCatchFinally(node, builtinKind, loc, ctx.raiserBackend, ctx);
	}
	if (builtinKind == BuiltinKind.PromiseResolve) return lowerPromiseResolve(node, loc, ctx);
	if (builtinKind == BuiltinKind.PromiseSpawn) return dropUnreadResult(lowerPromiseSpawn(node, loc, ctx.raiserBackend, ctx), ctx, loc);
	if (builtinKind == BuiltinKind.PromiseAll) return lowerPromiseAll(node, loc, ctx);
	if (builtinKind == BuiltinKind.PromiseRace || builtinKind == BuiltinKind.PromiseAny) return lowerPromiseFirst(node, builtinKind, loc, ctx);
	if (builtinKind == BuiltinKind.PromiseRead) return lowerPromiseRead(node, loc, ctx);
	if (builtinKind == BuiltinKind.PromisePending) return promisePendingAlloc(node, ctx.raiserBackend, ctx);
	if (builtinKind == BuiltinKind.PromiseSettle || builtinKind == BuiltinKind.PromiseFail) return node;
	return null as unknown as Node;
}

