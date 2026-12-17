// On-Demand Generic Instantiation — generateInstance + replaceTypeVars pattern
//
// When a generic extension method is matched during type checking,
// immediately clone the function body, substitute types, and register
// the specialized version. No separate monomorphize pass needed.

import { membersOf } from "./unitsInCheck";
import { methodOwnerClass } from "./visibility";
import { isAsyncFunctionNode } from "./freestanding";
import { Node, NodeKind, NodeData, NodeFlag, TypeAssertionData, SourceLocation, makeLoc, createNodeAt, FunctionDeclData, ReturnStmtData, MethodDeclData as MethodDeclDataLocal, ClassDeclData, ConstructorDeclData, ExportDeclData, DecoratedDeclData, PropertyDeclData, IdentifierData, HiddenDerefData, HiddenStdConvData, CallExprData, NewExprData, Type, TypeKind, Symbol, SymbolKind, SymbolState } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { decideInstanceTypeTests, decideParameterTypeTests, decideSignatureTypeTests } from "./instanceTypeTest";
import { instanceIdentityFlags, boxedCountedReference, boxedReferenceRefusal, boundParamName, getAttachedOp, setAttachedOp, isMaybeType, createGenericParam, inferredType, isUnresolvedType, createFunction, createRef, createStruct, isStructType, typeDisplayName, voidType, createEnum, createEnumLiteral, int32Type, createUnifyBindings, unifyType, hasGenericParams, createGenericInstance, isAwaitable, unwrapRef, genericParamsOf, instantiateGenericBody, symGenericParams, peelTransparentInstance, classParentOf, runtimeClassSym, genericParamNamesOf, substituteParams, substituteBound, declaredTypeParams, TypeVisitSet, typeVisitAdd, isDeclaredStruct, UnifyBindings, bindParam, bindAt, boundSlot, isBrandDistinct } from "./types";
import { ensureShaped, refuseHookInferredReturn } from "./resolvePass";
import { lookupSymbol, makeSymbol, addSymbolToScope, globalScope, SymbolFlag, hasFlag, setFlag, openScope, Scope, ScopeKind } from "./symbol";
import { mintCtorRoutine, mintCtorBody, joinCtorBody, ctorBodiesOf, ctorBodyPosition, isCtorSignature, mintCtorVariant, ctorTablesOf, ctorRoutineOf, ctorSignaturesOf, ctorFormalTypes, signatureRoutine, linkSignatureRoutine } from "./ctorRoutine";
import { splitTopLevel } from "../utils/string";
import { monoRoutineBaseName } from "../monomorphize/registry";
import { callCheckExpr, boundModuleCtx } from "./checkerCallbacks";
import { fitNode, adaptedValueOf } from "./fit";
import { CheckerContext, stripGenFlag, getExtReceiverType, isExtensionFlag, registerExtension, truncateExtensions, addError, isEngineCheckMode, nominalTypeSym, newSym, stampItem, LIFECYCLE_HOOK_NAMES, isLifecycleHookName, lifecycleHookOp, hookReceiverSym, hookReceiverFormal, declaredTypeSym, ownExtensionCount, extensionsUnsharedWith } from "./context";
import { createContext, instantiationOf, mintingCtx, contextHold } from "./context";
import { InstantiationState, InstanceHook, InstanceHookCheck, HookScan, HookedInstance, HostedHook, ScannedInstance } from "./instantiationState";
import { currentGeneration, readsGenerationOf, generationDeaths, generationsNaming, generationsLive } from "./generation";
import { monoCloneNode } from "../monomorphize/clone";
import { mangleMonoName, monoInstanceNameOf } from "../monomorphize/registry";
import { callCheckFunctionBody, callCheckLocalInstance, callCheckActorInstance } from "./checkerCallbacks";
import { checkRoutineBorrows } from "./varPartitions";
import { checkMovesIn } from "./moveCheck";
import { listMovePaths } from "./movePathsList";
import { beginGensymUnit, rewindTemplateGensym } from "./template";
import { getIdentId } from "./idents";
import { fitJoinedBranch, settleYields, isGeneratorRoutine, attachAsyncGeneratorDriverTo } from "./fit";
import { bindFunctionFlow } from "../binder/index";
import { CheckedInstantiation } from "./context";
import { TypeFlag, AttachedOp, CallingConvention, ActorDeclData } from "../ast/node";
import { sameType } from "./compat";
import { recordBodyRead } from "./bodyReads";

// ===== Module-Path → CheckerContext Registry =====
// When a generic body (function or class constructor) is cloned and re-checked
// during monomorphization, private module-level symbols in the defining module
// (e.g. `const INITIAL_CAPACITY` in std/core/struct.ms) must resolve. They live
// in the defining module's scope, not the caller's. This registry maps modulePath
// → ctx so the body re-check can target the correct scope.
//
// Populated by checkProgramCore (checkPass.ms) at the end of each module's check.
// Looked up by instantiateGenericFunction / instantiateClassConstructor.

export function registerModuleCtx(st: InstantiationState, modulePath: string, ctx: CheckerContext): void {
	if (modulePath == "") return;
	st.modules.ctxs.set(modulePath, ctx);
}

export function enterModuleCheck(st: InstantiationState, modulePath: string, ctx: CheckerContext): void {
	if (modulePath != "") st.modules.inCheck.set(modulePath, ctx);
}

export function leaveModuleCheck(st: InstantiationState, modulePath: string): void {
	st.modules.inCheck.delete(modulePath);
}

export function moduleCtxInCheck(st: InstantiationState, modulePath: string): CheckerContext | null {
	const ctx = st.modules.inCheck.get(modulePath) ?? null;
	if (ctx != null) readsGenerationOf(contextHold(ctx));
	return ctx;
}

export function registeredModuleCtx(st: InstantiationState, modulePath: string): CheckerContext | null {
	if (modulePath == "") return null;
	if (!st.modules.ctxs.has(modulePath)) return null;
	const ctx = st.modules.ctxs.get(modulePath);
	readsGenerationOf(contextHold(ctx));
	return ctx;
}

export function lookupModuleCtx(st: InstantiationState, modulePath: string): CheckerContext | null {
	if (modulePath == "") return null;
	if (st.binder != null) st.binder!.makeCurrent(modulePath);
	return registeredModuleCtx(st, modulePath);
}

export function registerModuleProgram(st: InstantiationState, modulePath: string, program: Node): void {
	if (modulePath == "") return;
	st.modules.programs.set(modulePath, program);
	const gen = currentGeneration();
	if (gen != null) st.modules.programGenerations.set(modulePath, gen);
	else st.modules.programGenerations.delete(modulePath);
}

export function lookupModuleProgram(st: InstantiationState, modulePath: string): Node | null {
	if (modulePath == "") return null;
	if (st.binder != null) st.binder!.makeCurrent(modulePath);
	if (!st.modules.programs.has(modulePath)) return null;
	readsGenerationOf(st.modules.programGenerations.get(modulePath) ?? null);
	return st.modules.programs.get(modulePath);
}

// Pick the right ctx for re-checking a body defined in `definingModulePath`:
//   1. Self-module (caller is also the defining module) — use ctx directly. The
//      module is currently being checked, so its scope is live but not yet in
//      the registry (registration happens at end of checkProgramCore).
//   2. Registry — another user module that has already finished checking.
//   3. preludeCtx — stdlib/prelude modules share a single ctx, not registered
//      via checkProgramCore. This fallback covers them.
//   4. Caller's ctx — last resort when all lookups miss.
let _engineBodyCtxFn: (definingModulePath: string, owner: Symbol | null) => CheckerContext | null = (definingModulePath: string, owner: Symbol | null): CheckerContext | null => null;

export function registerEngineBodyCtxFn(fn: (definingModulePath: string, owner: Symbol | null) => CheckerContext | null): void {
	_engineBodyCtxFn = fn;
}

// The checked scope a routine declared in another module is compiled against: the module's own
// context, or a view of the prelude module that declares it, its private names over the prelude's
// exports. `null` when neither holds it; the caller's scope is never a substitute.
export function declaringModuleCtx(ctx: CheckerContext, sym: Symbol): CheckerContext | null {
	if (sym.modulePath == "" || sym.modulePath == ctx.modulePath) return ctx;
	recordBodyRead(sym.modulePath);
	const defining = lookupModuleCtx(instantiationOf(ctx), sym.modulePath);
	if (defining != null) return defining;
	const own = preludeModuleCtx(ctx, sym.modulePath);
	if (own != null) return own;
	const prelude = ctx.preludeCtx != null ? ctx.preludeCtx : ctx;
	let scope: Scope | null = prelude.table.current;
	while (scope != null) {
		for (const held of scope.symbols.values()) {
			if (held.modulePath == sym.modulePath) return prelude;
		}
		scope = scope.parent;
	}
	return null;
}

export function preludeModuleCtx(ctx: CheckerContext, modulePath: string): CheckerContext | null {
	const prelude = ctx.preludeCtx != null ? ctx.preludeCtx : ctx;
	const members = prelude.preludeModuleScopes.get(modulePath);
	if (members == null) return null;
	const view = createContext(ctx.dispatchRegistry);
	view.instantiation = ctx.instantiation;
	view.table.identCache = prelude.table.identCache;
	view.table.current = globalScope(prelude.table);
	openScope(view.table, ScopeKind.Module);
	for (const s of members) addSymbolToScope(view.table.current, s);
	view.modulePath = modulePath;
	view.preludeCtx = prelude;
	view.extensionRegistry = prelude.extensionRegistry;
	view.exportRegistry = prelude.exportRegistry;
	view.compilerFuncs = prelude.compilerFuncs;
	view.outOfTree = prelude.outOfTree;
	view.flowNodes = prelude.flowNodes;
	return view;
}

export function pickBodyCtx(definingModulePath: string, ctx: CheckerContext, owner: Symbol | null = null, readsBody: boolean = true): CheckerContext {
	if (definingModulePath == "" || definingModulePath == ctx.modulePath) return ctx;
	if (readsBody) recordBodyRead(definingModulePath);
	if (isEngineCheckMode()) {
		const engineCtx = _engineBodyCtxFn(definingModulePath, owner);
		if (engineCtx != null) return engineCtx;
	}
	const defining = lookupModuleCtx(instantiationOf(ctx), definingModulePath);
	if (defining != null && !preludeModuleDeclares(ctx.preludeCtx != null ? ctx.preludeCtx! : ctx, definingModulePath, owner)) return defining;
	const bound = ownerBoundCtx(definingModulePath, ctx);
	if (bound != null) return bound;
	if (ctx.preludeCtx != null) return preludeBodyCtx(ctx, definingModulePath);
	if (ctx.preludeModuleScopes.has(definingModulePath)) return preludeBodyCtx(ctx, definingModulePath);
	return ctx;
}

function preludeModuleDeclares(prelude: CheckerContext, modulePath: string, owner: Symbol | null): boolean {
	if (owner == null) return false;
	const members = prelude.preludeModuleScopes.get(modulePath);
	if (members == null) return false;
	for (const held of members) {
		if (held == owner || held.overloads.includes(owner)) return true;
	}
	return false;
}

function ownerBoundCtx(definingModulePath: string, ctx: CheckerContext): CheckerContext | null {
	const prelude = ctx.preludeCtx != null ? ctx.preludeCtx! : ctx;
	if (prelude.preludeModuleScopes.has(definingModulePath)) return null;
	return boundModuleCtx(ctx, definingModulePath);
}

function preludeBodyViewsOf(st: InstantiationState, ctx: CheckerContext): HashMap<string, CheckerContext> {
	if (ctx.preludeCtx != null) return ctx.preludeBodyViews;
	let views = st.preludeViews.get(ctx);
	if (views == null) {
		views = new HashMap<string, CheckerContext>();
		st.preludeViews.set(ctx, views);
	}
	return views;
}

export function preludeViewHolders(st: InstantiationState): int32 {
	return st.preludeViews.size as int32;
}

export function preludeBodyCtx(ctx: CheckerContext, modulePath: string, st: InstantiationState = instantiationOf(ctx)): CheckerContext {
	const views = preludeBodyViewsOf(st, ctx);
	const known = views.get(modulePath);
	if (known != null) return known;
	const prelude = ctx.preludeCtx != null ? ctx.preludeCtx : ctx;
	const view = preludeModuleCtx(ctx, modulePath);
	if (view != null) view.instantiation = st;
	const own = view ?? prelude;
	views.set(modulePath, own);
	return own;
}

export function takeInstanceHookChecks(st: InstantiationState): InstanceHookCheck[] {
	const taken = st.hookChecks;
	st.hookChecks = [];
	return taken;
}

function instanceGenerations(t: Type): int32[] {
	return generationsNaming([t, ...t.typeChildren]);
}

// A kept db's check generation, once freed, takes with it the hook table entries that name its Types: such a Type outlives
// it only through the table, with dead Unowned edges to its arguments. A lookup skips such an entry and never drops it,
// because a lookup that writes the tables would make each of its readers, the emitters' hook lookups among them, a
// routine that can release a Type; the Trans-Am hub drops them when a query begins and when the db settles.
export function forgetFreedInstances(st: InstantiationState): void {
	const deaths = generationDeaths();
	if (st.hooksForgottenAt == deaths) return;
	st.hooksForgottenAt = deaths;
	const scannedOwners: Symbol[] = [];
	for (const owner of st.hookScannedInstances.keys()) scannedOwners.push(owner);
	for (const owner of scannedOwners) st.hookScannedInstances.set(owner, st.hookScannedInstances.get(owner)!.filter((s: ScannedInstance): boolean => generationsLive(s.generations)));
	const typedOwners: Symbol[] = [];
	for (const owner of st.hookInstanceTypes.keys()) typedOwners.push(owner);
	for (const owner of typedOwners) {
		const types = st.hookInstanceTypes.get(owner)!;
		const gens = st.hookInstanceGenerations.get(owner) ?? [];
		const keptTypes: Type[] = [];
		const keptGens: int32[][] = [];
		for (let i = 0; i < types.length; i += 1) {
			const g = i < gens.length ? gens[i] : [];
			if (!generationsLive(g)) continue;
			keptTypes.push(types[i]);
			keptGens.push(g);
		}
		st.hookInstanceTypes.set(owner, keptTypes);
		st.hookInstanceGenerations.set(owner, keptGens);
	}
	const hookOwners: Symbol[] = [];
	for (const owner of st.hooks.keys()) hookOwners.push(owner);
	for (const owner of hookOwners) st.hooks.set(owner, st.hooks.get(owner)!.filter((h: InstanceHook): boolean => generationsLive(h.generations)));
	st.hookScans = st.hookScans.filter((scan: HookScan): boolean => generationsLive(scan.generations));
}

export function forgetInstanceHooks(st: InstantiationState, owner: Symbol): void {
	st.hookScannedInstances.delete(owner);
	st.hookInstanceTypes.delete(owner);
	st.hookInstanceGenerations.delete(owner);
	const hooks = st.hooks.get(owner);
	if (hooks == null) return;
	const kept: InstanceHook[] = [];
	for (const hook of hooks) {
		const declared = hook.sym.instantiatedFrom;
		if (declared == null || declared.modulePath != owner.modulePath) kept.push(hook);
	}
	st.hooks.set(owner, kept);
}

export function hookScanMark(st: InstantiationState): int32 {
	return st.hookScans.length as int32;
}

export function hookScansFrom(st: InstantiationState, mark: int32): HookScan[] {
	return st.hookScans.slice(mark);
}

export function replayHookScans(st: InstantiationState, scans: HookScan[]): void {
	for (const scan of scans) {
		noteInstanceType(st, scan.owner, scan.type);
		if (scannedInstance(st, scan.owner, scan.type) == null) addScanned(st, scan.owner, { type: scan.type, host: "", hooked: false, generations: scan.generations });
	}
}

export function hookChangeMark(st: InstantiationState): int32 {
	return st.hookChanges;
}

export function hookMayMark(st: InstantiationState, t: Type): boolean {
	if (t.kind != TypeKind.GenericInstance || instanceMarked(t) || isAwaitable(t) || isUnresolvedType(t) || hasGenericParams(t)) return false;
	const base = t.typeExtra != null ? unwrapRef(t.typeExtra) : null;
	const owner = base != null ? base.sym : null;
	if (owner == null) return false;
	for (const op of unwrapRef(owner.symbolType).attachedOps) if (op != null) return true;
	const hooks = st.hooks.get(owner);
	if (hooks != null) {
		for (const hook of hooks) if (generationsLive(hook.generations) && sameInstanceArgs(hook.concreteTypes, t.typeChildren)) return true;
	}
	const decl = owner.declNode;
	if (decl == null || decl.kind != NodeKind.ClassDecl) return false;
	for (const raw of membersOf(decl)) {
		const member = raw.kind == NodeKind.DecoratedDecl ? (raw.data as DecoratedDeclData).decoratedNode : raw;
		if (member != null && member.kind == NodeKind.MethodDecl && !(member.data as MethodDeclDataLocal).methodIsStatic && isLifecycleHookName((member.data as MethodDeclDataLocal).methodName)) return true;
	}
	return false;
}

export class InstanceHookRows {
	owners: Symbol[] = [];
	concreteTypes: (readonly Unowned<Type>[])[] = [];
	ops: AttachedOp[] = [];
	syms: Symbol[] = [];
	scannedOwners: Symbol[] = [];
	scanned: Type[][] = [];
	typedOwners: Symbol[] = [];
	typed: Type[][] = [];
}

export function instanceHookRows(st: InstantiationState): InstanceHookRows {
	const rows = new InstanceHookRows();
	for (const [owner, hooks] of st.hooks) {
		for (const hook of hooks) {
			if (!generationsLive(hook.generations)) continue;
			rows.owners.push(owner);
			rows.concreteTypes.push(hook.concreteTypes);
			rows.ops.push(hook.op);
			rows.syms.push(hook.sym);
		}
	}
	for (const [owner, scanned] of st.hookScannedInstances) {
		rows.scannedOwners.push(owner);
		rows.scanned.push(scanned.filter((s: ScannedInstance): boolean => generationsLive(s.generations)).map((s: ScannedInstance): Type => s.type));
	}
	for (const [owner, types] of st.hookInstanceTypes) {
		const gens = st.hookInstanceGenerations.get(owner) ?? [];
		const live: Type[] = [];
		for (let i = 0; i < types.length; i += 1) if (i >= gens.length || generationsLive(gens[i])) live.push(types[i]);
		rows.typedOwners.push(owner);
		rows.typed.push(live);
	}
	return rows;
}

export function replayInstanceHooks(st: InstantiationState, rows: InstanceHookRows): void {
	for (let i = 0; i < rows.owners.length; i += 1) {
		let hooks = st.hooks.get(rows.owners[i]);
		if (hooks == null) {
			hooks = [];
			st.hooks.set(rows.owners[i], hooks);
		}
		hooks.push({ concreteTypes: rows.concreteTypes[i], op: rows.ops[i], sym: rows.syms[i], host: "", generations: generationsNaming(rows.concreteTypes[i]) });
	}
	for (let i = 0; i < rows.scannedOwners.length; i += 1) st.hookScannedInstances.set(rows.scannedOwners[i], rows.scanned[i].map((type: Type): ScannedInstance => ({ type, host: "", hooked: false, generations: instanceGenerations(type) })));
	for (let i = 0; i < rows.typedOwners.length; i += 1) {
		st.hookInstanceTypes.set(rows.typedOwners[i], rows.typed[i].slice(0));
		st.hookInstanceGenerations.set(rows.typedOwners[i], rows.typed[i].map((type: Type): int32[] => instanceGenerations(type)));
	}
}

export function restartInstanceHooks(st: InstantiationState, base: InstanceHookRows): void {
	st.hooks.clear();
	st.hookScannedInstances.clear();
	st.hookInstanceTypes.clear();
	st.hookInstanceGenerations.clear();
	st.hookScans = [];
	replayInstanceHooks(st, base);
}

export function standsOnItsHooks(st: InstantiationState, ctx: CheckerContext): boolean {
	for (const held of ctx.hookedInstances) {
		const scanned = scannedInstance(st, held.owner, held.type);
		const elsewhere = scanned != null && scanned.host != ctx.modulePath;
		if (held.hosted == elsewhere) return false;
	}
	return true;
}

export function replayModuleHooks(st: InstantiationState, ctx: CheckerContext): void {
	for (const held of ctx.hookedInstances) {
		noteInstanceType(st, held.owner, held.type);
		if (held.hosted && scannedInstance(st, held.owner, held.type) == null) addScanned(st, held.owner, { type: held.type, host: ctx.modulePath, hooked: true, generations: instanceGenerations(held.type) });
	}
	for (const hosted of ctx.hostedHooks) setInstanceHook(st, hosted.owner, hosted.hook);
}

export function registeredModuleCount(st: InstantiationState): int32 {
	return (st.modules.ctxs.size + st.modules.programs.size + st.modules.inCheck.size) as int32;
}

export function localGenericCount(st: InstantiationState): int32 {
	return (st.localGenerics.size + st.localInstances.size) as int32;
}

export function instanceArgsOf(sym: Symbol): readonly Unowned<Type>[] {
	if (sym.instanceArgs == null) throw new Error(`internal: instance '${sym.name}' has no retained checked arguments`);
	return sym.instanceArgs;
}

export function instanceParamsOf(sym: Symbol): Type[] {
	if (sym.instanceParams == null) throw new Error(`internal: instance '${sym.name}' has no retained type parameters`);
	return sym.instanceParams;
}

export function sameCheckedInstance(a: Symbol, b: Symbol): boolean {
	if (a == b) return true;
	return a.instantiatedFrom != null && a.instantiatedFrom == b.instantiatedFrom
		&& sameInstanceArgs(instanceArgsOf(a), instanceArgsOf(b));
}

function instanceHook(st: InstantiationState, owner: Symbol, types: readonly Unowned<Type>[], op: AttachedOp): Symbol | null {
	const hooks = st.hooks.get(owner);
	if (hooks == null) return null;
	for (const hook of hooks) {
		if (hook.op == op && generationsLive(hook.generations) && sameInstanceArgs(hook.concreteTypes, types)) return hook.sym;
	}
	return null;
}

export function instanceHookKey(modulePath: string, name: string): string {
	return `${modulePath}\u0000${name}`;
}

export function checkedInstanceHooks(st: InstantiationState): HashMap<string, Symbol> {
	const byKey = new HashMap<string, Symbol>();
	for (const hooks of st.hooks.values()) {
		for (const hook of hooks) if (generationsLive(hook.generations)) byKey.set(instanceHookKey(hook.sym.modulePath, hook.sym.name), hook.sym);
	}
	return byKey;
}

export function declaresInstanceHooks(st: InstantiationState, owner: Symbol): boolean {
	const hooks = st.hooks.get(owner);
	return hooks != null && hooks.some((h: InstanceHook): boolean => generationsLive(h.generations));
}

function recordInstanceHook(ctx: CheckerContext, owner: Symbol, concreteTypes: readonly Unowned<Type>[], op: AttachedOp, sym: Symbol): void {
	const st = instantiationOf(ctx);
	st.hookChanges += 1;
	st.hookTouches += 1;
	const host = mintingCtx(ctx);
	const hook: InstanceHook = { concreteTypes, op, sym, host: host.modulePath, generations: generationsNaming(concreteTypes) };
	host.hostedHooks.push({ owner, hook });
	setInstanceHook(st, owner, hook);
}

function setInstanceHook(st: InstantiationState, owner: Symbol, made: InstanceHook): void {
	const hooks = st.hooks.get(owner);
	if (hooks == null) {
		st.hooks.set(owner, [made]);
		return;
	}
	for (let i = 0; i < hooks.length; i += 1) {
		if (hooks[i].op != made.op || !sameInstanceArgs(hooks[i].concreteTypes, made.concreteTypes)) continue;
		if (hooks[i].host == made.host) hooks[i] = made;
		return;
	}
	hooks.push(made);
}

function noteHookedInstance(ctx: CheckerContext, owner: Symbol, type: Type, hosted: boolean): void {
	instantiationOf(ctx).hookTouches += 1;
	const held = mintingCtx(ctx).hookedInstances;
	for (const h of held) if (h.owner == owner && sameInstanceArgs(h.type.typeChildren, type.typeChildren)) return;
	held.push({ owner, type, hosted });
}

export function lookupInstanceHook(st: InstantiationState, type: Type, op: AttachedOp): Symbol | null {
	let t = type;
	while ((t.kind == TypeKind.Ref || t.kind == TypeKind.Var || t.kind == TypeKind.Ptr) && t.typeReturn != null) t = t.typeReturn;
	if (t.typeInst != null) t = t.typeInst;
	if (t.kind == TypeKind.GenericInstance) {
		const owner = declaredTypeSym(t);
		return owner != null ? instanceHook(st, owner, t.typeChildren, op) : null;
	}
	if (t.sym != null && t.sym.instantiatedFrom != null) {
		return instanceHook(st, t.sym.instantiatedFrom, instanceArgsOf(t.sym), op);
	}
	return null;
}

export function declaresUserHook(st: InstantiationState, t: Type): boolean {
	const owner = nominalTypeSym(t);
	const slot = owner != null ? unwrapRef(owner.symbolType) : null;
	for (const hookName of LIFECYCLE_HOOK_NAMES) {
		const op = lifecycleHookOp(hookName);
		if (lookupInstanceHook(st, t, op) != null || getAttachedOp(slot, op) != null) return true;
	}
	return false;
}

function instantiateInstanceHooks(owner: Symbol, members: Node[], instanceName: string, params: Type[], types: readonly Unowned<Type>[], ctx: CheckerContext, loc: SourceLocation): void {
	for (const raw of members) {
		const member = raw.kind == NodeKind.DecoratedDecl ? (raw.data as DecoratedDeclData).decoratedNode : raw;
		if (member == null || member.kind != NodeKind.MethodDecl) continue;
		const md = member.data as MethodDeclDataLocal;
		if (md.methodIsStatic || !isLifecycleHookName(md.methodName)) continue;
		const hookSym = member.resolvedSym;
		if (hookSym == null) {
			addError(ctx, "internal: hook '" + md.methodName + "' of generic class instance '" + instanceName + "' has no symbol", loc.line, loc.column);
			continue;
		}
		ensureShaped(hookSym, ctx);
		const inst = instantiateGenericFunction(hookSym, params, types, ctx, loc);
		if (inst == null) continue;
		const st = instantiationOf(ctx);
		recordInstanceHook(ctx, owner, types, lifecycleHookOp(md.methodName), inst);
		st.hookChecks.push({ sym: inst, generic: hookSym, hook: md.methodName, ownerName: instanceName, at: loc });
	}
}

function instantiateBoundHooks(genericSym: Symbol, instType: Type, ctx: CheckerContext, loc: SourceLocation): void {
	const slot = unwrapRef(genericSym.symbolType);
	for (let i = 0; i < slot.attachedOps.length; i += 1) {
		const hookSym = slot.attachedOps[i];
		const op = i as AttachedOp;
		if (hookSym == null || instanceHook(instantiationOf(ctx), genericSym, instType.typeChildren, op) != null) continue;
		instantiateBoundHook(genericSym, instType, op, hookSym, ctx, loc);
	}
}

function instantiateBoundHook(genericSym: Symbol, instType: Type, op: AttachedOp, hookSym: Symbol, ctx: CheckerContext, loc: SourceLocation): void {
	if (hookSym.declNode == null || hookSym.declNode.kind != NodeKind.FunctionDecl) return;
	const fnType = hookSym.symbolType;
	if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length == 0) throw new Error(`internal: hook '${hookSym.name}' of '${genericSym.name}' is bound before its signature is resolved`);
	const formal = hookReceiverFormal(fnType.typeChildren[0]);
	const bindings = createUnifyBindings();
	unifyType(formal, instType, bindings);
	if (bindings.names.length == 0) return;
	const inst = instantiateGenericFunction(hookSym, bindings.params, bindings.types, ctx, loc);
	if (inst == null) return;
	const st = instantiationOf(ctx);
	recordInstanceHook(ctx, genericSym, instType.typeChildren, op, inst);
	st.hookChecks.push({ sym: inst, generic: hookSym, hook: hookSym.name, ownerName: typeDisplayName(instType), at: loc });
}

export function bindGenericTypeHook(ctx: CheckerContext, hookSym: Symbol, receiver: Type, hook: string, at: SourceLocation): void {
	const genericSym = hookReceiverSym(receiver);
	const formal = hookReceiverFormal(receiver);
	if (genericSym == null || formal.kind != TypeKind.GenericInstance) throw new Error(`internal: hook '${hook}' binds to a generic type, but its receiver is no generic instance`);
	const st = instantiationOf(ctx);
	const op = lifecycleHookOp(hook);
	const slot = unwrapRef(genericSym.symbolType);
	const ofEveryInstance = hasGenericParams(formal);
	const prev = getAttachedOp(slot, op) ?? (ofEveryInstance ? null : instanceHook(st, genericSym, formal.typeChildren, op));
	if (prev == hookSym) return;
	if (prev != null) {
		addError(ctx, "cannot bind another '" + hook + "' to '" + (ofEveryInstance ? genericSym.name : typeDisplayName(formal)) + "': previous declaration at line " + prev.location.line.toString(), at.line, at.column);
		return;
	}
	if (!ofEveryInstance) {
		recordInstanceHook(ctx, genericSym, formal.typeChildren, op, hookSym);
		return;
	}
	setAttachedOp(slot, op, hookSym);
	const seen = st.hookScannedInstances.get(genericSym);
	if (seen == null) return;
	for (const scanned of seen) {
		if (!generationsLive(scanned.generations) || instanceHook(st, genericSym, scanned.type.typeChildren, op) != null) continue;
		instantiateBoundHook(genericSym, scanned.type, op, hookSym, ctx, at);
		scanned.host = mintingCtx(ctx).modulePath;
		scanned.hooked = true;
		noteHookedInstance(ctx, genericSym, scanned.type, true);
	}
	const instTypes = st.hookInstanceTypes.get(genericSym)!;
	const instGens = st.hookInstanceGenerations.get(genericSym) ?? [];
	for (let i = 0; i < instTypes.length; i += 1) {
		if (i >= instGens.length || generationsLive(instGens[i])) markInstanceHookType(st, instTypes[i], genericSym);
	}
}

function instanceMarked(t: Type): boolean {
	return t.typeFlags.has(TypeFlag.HasAsgn) && (t.typeReturn == null || t.typeReturn.typeFlags.has(TypeFlag.HasAsgn));
}

function markInstanceHookType(st: InstantiationState, t: Type, owner: Symbol): void {
	const hooks = st.hooks.get(owner);
	if (hooks == null) return;
	for (const hook of hooks) {
		if (!generationsLive(hook.generations) || !sameInstanceArgs(hook.concreteTypes, t.typeChildren)) continue;
		if (!instanceMarked(t)) st.hookChanges += 1;
		t.typeFlags = t.typeFlags.incl(TypeFlag.HasAsgn);
		if (t.typeReturn != null) t.typeReturn.typeFlags = t.typeReturn.typeFlags.incl(TypeFlag.HasAsgn);
		return;
	}
}

function noteInstanceType(st: InstantiationState, owner: Symbol, t: Type): void {
	const types = st.hookInstanceTypes.get(owner);
	const gens = st.hookInstanceGenerations.get(owner);
	if (types != null) types.push(t);
	else st.hookInstanceTypes.set(owner, [t]);
	if (gens != null) gens.push(instanceGenerations(t));
	else st.hookInstanceGenerations.set(owner, [instanceGenerations(t)]);
}

function scannedInstance(st: InstantiationState, owner: Symbol, t: Type): ScannedInstance | null {
	const scanned = st.hookScannedInstances.get(owner);
	if (scanned == null) return null;
	for (const seen of scanned) if (generationsLive(seen.generations) && sameInstanceArgs(seen.type.typeChildren, t.typeChildren)) return seen;
	return null;
}

function addScanned(st: InstantiationState, owner: Symbol, instance: ScannedInstance): void {
	const scanned = st.hookScannedInstances.get(owner);
	if (scanned != null) scanned.push(instance);
	else st.hookScannedInstances.set(owner, [instance]);
}

export function withoutInstanceHooks(st: InstantiationState, collect: () => void): void {
	const outer = st.hooksHeld;
	st.hooksHeld = true;
	try {
		collect();
	} finally {
		st.hooksHeld = outer;
	}
}

export function instantiateHooksInType(t: Type | null, ctx: CheckerContext, loc: SourceLocation, depth: int32): void {
	const st = instantiationOf(ctx);
	if (st.hooksHeld || t == null || depth > 8) return;
	const k = t.kind;
	if (k == TypeKind.Union || k == TypeKind.Tuple) {
		for (const c of t.typeChildren) instantiateHooksInType(c, ctx, loc, depth + 1);
		return;
	}
	if (k == TypeKind.Ref || k == TypeKind.Ptr || k == TypeKind.Var || k == TypeKind.Sink || k == TypeKind.Array || k == TypeKind.SizedArray) {
		instantiateHooksInType(t.typeReturn, ctx, loc, depth + 1);
		return;
	}
	if (k != TypeKind.GenericInstance || isAwaitable(t) || isUnresolvedType(t) || hasGenericParams(t)) return;
	const base = t.typeExtra != null ? unwrapRef(t.typeExtra) : null;
	const owner = base != null ? base.sym : null;
	if (owner == null) return;
	st.hookScans.push({ owner, type: t, generations: instanceGenerations(t) });
	noteInstanceType(st, owner, t);
	const seen = scannedInstance(st, owner, t);
	if (seen != null) {
		if (seen.hooked) noteHookedInstance(ctx, owner, t, seen.host == mintingCtx(ctx).modulePath);
		markInstanceHookType(st, t, owner);
		return;
	}
	const scanned: ScannedInstance = { type: t, host: mintingCtx(ctx).modulePath, hooked: false, generations: instanceGenerations(t) };
	addScanned(st, owner, scanned);
	const touched = st.hookTouches;
	for (const arg of t.typeChildren) instantiateHooksInType(arg, ctx, loc, depth + 1);
	instantiateBoundHooks(owner, t, ctx, loc);
	if (t.typeReturn == null) {
		const params = genericParamsOf(t);
		if (params != "") instantiateGenericBody(t, params);
	}
	const body = t.typeReturn != null ? unwrapRef(t.typeReturn) : null;
	if (body != null && body.kind == TypeKind.Struct) {
		for (const field of body.typeChildren) instantiateHooksInType(field, ctx, loc, depth + 1);
	}
	if (st.hookTouches != touched) {
		scanned.hooked = true;
		noteHookedInstance(ctx, owner, t, true);
	}
	markInstanceHookType(st, t, owner);
}

export function instanceGenericOf(node: Node): Symbol | null {
	const sym = node.resolvedSym;
	if (sym == null) return null;
	return sym.instantiatedFrom;
}

export function setInstanceHome(st: InstantiationState, sym: Symbol, home: string): void {
	st.instanceHomes.set(sym, home);
}

export function instanceHomeOf(st: InstantiationState, sym: Readonly<Symbol>): string {
	return st.instanceHomes.readonlyGet(sym) ?? sym.modulePath;
}

export function distinctInstances(st: InstantiationState, order: Node[]): Node[] {
	const seen = new HashMap<Symbol, CheckedInstantiation[]>();
	const out: Node[] = [];
	for (const node of order) {
		const generic = instanceGenericOf(node);
		if (generic == null) throw new Error(`internal: a generic instance of this build has no generic it was made from`);
		const inst: CheckedInstantiation = { sym: node.resolvedSym!, params: instanceParamsOf(node.resolvedSym!), concreteTypes: instanceArgsOf(node.resolvedSym!) };
		let instances = seen.get(generic);
		if (instances == null) {
			instances = [];
			seen.set(generic, instances);
		}
		let placed: Symbol | null = null;
		for (const held of instances) {
			if (sameInstanceArgs(held.concreteTypes, inst.concreteTypes)) { placed = held.sym; break; }
		}
		if (placed != null) {
			st.placedInstances.set(inst.sym, placed);
			adoptCtorBodies(placed, node);
			placeCtorBodies(st, placed, inst.sym);
			continue;
		}
		st.placedInstances.set(inst.sym, inst.sym);
		instances.push(inst);
		out.push(node);
	}
	return out;
}

// A constructor body one module's instance instantiated joins the instance that is emitted, so
// the emitted class carries every body some call picked.
function adoptCtorBodies(placed: Symbol, duplicate: Node): void {
	const into = placed.declNode;
	const generic = placed.instantiatedFrom;
	if (duplicate.kind != NodeKind.ClassDecl || into == null || into.kind != NodeKind.ClassDecl || into == duplicate) return;
	if (generic == null || ctorBodiesOf(generic).length < 2) return;
	for (const member of (duplicate.data as ClassDeclData).classBody) {
		const routine = member.kind == NodeKind.ConstructorDecl ? member.resolvedSym : null;
		if (routine == null) continue;
		let held = false;
		for (const minted of ctorBodiesOf(placed)) {
			if (minted.instantiatedFrom == routine.instantiatedFrom) held = true;
		}
		if (held) continue;
		(into.data as ClassDeclData).classBody.push(member);
		if (placed.ctorRoutine == null) {
			placed.ctorRoutine = routine;
			routine.ctorOwner = placed;
		} else {
			joinCtorBody(placed, placed.ctorRoutine, routine);
		}
	}
}

// NIM-REF CK-49: one routine per generic instance, its constructors included.
function placeCtorBodies(st: InstantiationState, placed: Symbol, duplicate: Symbol): void {
	const emitted = ctorBodiesOf(placed);
	for (const routine of ctorBodiesOf(duplicate)) {
		for (const body of emitted) {
			if (body != routine && body.instantiatedFrom == routine.instantiatedFrom) st.placedInstances.set(routine, body);
		}
	}
}

// The placement table, handed to emission through its facts.
export function placedInstances(st: InstantiationState): HashMap<Symbol, Symbol> {
	return st.placedInstances;
}

export function placedInstanceOf(placed: HashMap<Symbol, Symbol>, sym: Symbol): Symbol;
export function placedInstanceOf(placed: Readonly<HashMap<Symbol, Symbol>>, sym: Readonly<Symbol>): Readonly<Symbol>;
export function placedInstanceOf(placed: Readonly<HashMap<Symbol, Symbol>>, sym: Readonly<Symbol>): Readonly<Symbol> {
	return placed.readonlyGet(sym) ?? sym;
}

export function placedCtorBody(st: InstantiationState, routine: Symbol): Symbol {
	const owner = routine.ctorOwner;
	if (owner == null) return routine;
	const emitted = st.placedInstances.get(owner);
	if (emitted == null || emitted == owner) return routine;
	for (const body of ctorBodiesOf(emitted)) {
		if (body.instantiatedFrom == routine.instantiatedFrom) return body;
	}
	return routine;
}

function declaredClass(stmt: Node): Node | null {
	let n = stmt;
	if (n.kind == NodeKind.ExportDecl) n = (n.data as ExportDeclData).exportedDecl;
	if (n != null && n.kind == NodeKind.DecoratedDecl) n = (n.data as DecoratedDeclData).decoratedNode;
	return n != null && (n.kind == NodeKind.ClassDecl || n.kind == NodeKind.ActorDecl) ? n : null;
}

function placeBesideGeneric(stmts: Node[], instNode: Node): void {
	const generic = instanceGenericOf(instNode)!;
	let at = -1;
	for (let i = 0; i < stmts.length; i += 1) {
		const decl = declaredClass(stmts[i]);
		if (decl != null && decl == generic.declNode) { at = i + 1; break; }
	}
	if (at < 0) throw new Error(`internal: generic '${generic.name}' of instance '${instNode.resolvedSym!.name}' is not declared at the top level of ${generic.modulePath}`);
	while (at < stmts.length && (stmts[at].kind == NodeKind.ClassDecl || stmts[at].kind == NodeKind.ActorDecl) && instanceGenericOf(stmts[at]) == generic) at += 1;
	stmts.splice(at, 0, instNode);
}

export function placeInstance(stmts: Node[], instNode: Node, classesBesideGeneric: boolean): void {
	if ((classesBesideGeneric && instNode.kind == NodeKind.ClassDecl) || instNode.kind == NodeKind.ActorDecl) placeBesideGeneric(stmts, instNode);
	else stmts.push(instNode);
}

export function addPendingInstance(host: CheckerContext, node: Node): void {
	host.generatedInstances.push(node);
}

export function drainPendingInstances(moduleCtxs: CheckerContext[]): Node[] {
	const drained = new HashSet<CheckerContext>();
	const result: Node[] = [];
	for (const moduleCtx of moduleCtxs) {
		if (drained.has(moduleCtx)) continue;
		drained.add(moduleCtx);
		for (const node of moduleCtx.generatedInstances) {
			result.push(node);
			moduleCtx.outOfTree.push(node);
		}
		moduleCtx.generatedInstances = [];
	}
	return result;
}

export function forgetInstances(ctx: CheckerContext): void {
	for (const node of ctx.generatedInstances) ctx.outOfTree.push(node);
	ctx.generatedInstances = [];
	ctx.procInstCache = new HashMap<Symbol, CheckedInstantiation[]>();
	ctx.typeInstCache = new HashMap<Symbol, CheckedInstantiation[]>();
}

// ===== Helpers =====

interface OpenPair {
	a: Unowned<Type>;
	b: Unowned<Type>;
	outer: Unowned<OpenPair> | null;
}

export function sameInstanceType(a: Type | null, b: Type | null): boolean {
	return sameTypeUnder(a, b, null);
}

function sameTypeUnder(a: Type | null, b: Type | null, outer: OpenPair | null): boolean {
	if (a == b) return true;
	if (a == null || b == null) return false;
	if (a.kind != b.kind) return sameType(a, b);
	if (instanceIdentityFlags(a.typeFlags) != instanceIdentityFlags(b.typeFlags)) return false;
	for (let pair = outer; pair != null; pair = pair.outer) {
		if (pair.a == a && pair.b == b) return true;
	}
	if (a.kind == TypeKind.GenericInstance) {
		const open: OpenPair = { a, b, outer };
		return sameTypeUnder(a.typeExtra, b.typeExtra, open) && sameArgsUnder(a.typeChildren, b.typeChildren, open);
	}
	if (isMaybeType(a) && isMaybeType(b)) return sameTypeUnder(a.typeReturn, b.typeReturn, { a, b, outer });
	if (a.kind == TypeKind.Union && (a.typeName != "" || b.typeName != "")) {
		if (a.typeName != b.typeName || (a.sym != null ? a.sym.modulePath : "") != (b.sym != null ? b.sym.modulePath : "")) return false;
	}
	if (isBrandDistinct(a) && isBrandDistinct(b)) return a.typeName == b.typeName && sameTypeUnder(a.typeReturn, b.typeReturn, { a, b, outer });
	if (a.kind == TypeKind.Struct || a.kind == TypeKind.Enum || a.kind == TypeKind.Distinct) {
		if (a.sym != null || b.sym != null) {
			if (a.sym == null || a.sym != b.sym) return false;
			return !a.typeFlags.has(TypeFlag.DuVariant) || sameArgsUnder(a.typeChildren, b.typeChildren, { a, b, outer });
		}
		if (a.typeFlags.has(TypeFlag.Spelled)) return a.typeName == b.typeName;
		if (a.typeName != "" || b.typeName != "") return false;
	}
	if (!sameType(a, b)) return false;
	const open: OpenPair = { a, b, outer };
	return sameTypeUnder(a.typeReturn, b.typeReturn, open) && sameArgsUnder(a.typeChildren, b.typeChildren, open);
}

export function sameInstanceArgs(a: readonly Unowned<Type>[], b: readonly Unowned<Type>[]): boolean {
	return sameArgsUnder(a, b, null);
}

function sameArgsUnder(a: readonly Unowned<Type>[], b: readonly Unowned<Type>[], outer: OpenPair | null): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (!sameTypeUnder(a[i], b[i], outer)) return false;
	}
	return true;
}

function cachedInstance(cache: HashMap<Symbol, CheckedInstantiation[]>, generic: Symbol, types: readonly Unowned<Type>[]): Symbol | null {
	const instances = cache.get(generic);
	if (instances == null) return null;
	for (const inst of instances) {
		if (sameInstanceArgs(inst.concreteTypes, types)) return inst.sym;
	}
	return null;
}

function cacheInstance(cache: HashMap<Symbol, CheckedInstantiation[]>, generic: Symbol, inst: Symbol, params: Type[], types: readonly Unowned<Type>[]): void {
	let instances: CheckedInstantiation[] = [];
	const known = cache.get(generic);
	if (known != null) instances = known;
	const record: CheckedInstantiation = { sym: inst, params: params, concreteTypes: types };
	instances.push(record);
	inst.instanceArgs = types;
	inst.instanceParams = params;
	cache.set(generic, instances);
}

export function retainCheckedInstances(ctxs: CheckerContext[]): void {
	for (const ctx of ctxs) {
		for (const instances of ctx.procInstCache.values()) {
			for (const inst of instances) {
				inst.sym.instanceArgs = inst.concreteTypes;
				inst.sym.instanceParams = inst.params;
			}
		}
		for (const instances of ctx.typeInstCache.values()) {
			for (const inst of instances) {
				inst.sym.instanceArgs = inst.concreteTypes;
				inst.sym.instanceParams = inst.params;
				const ctor = ctorRoutineOf(inst.sym);
				if (ctor != null && ctor.instantiatedFrom != null && ctor.instanceArgs == null) {
					ctor.instanceArgs = inst.concreteTypes;
					ctor.instanceParams = inst.params;
				}
			}
		}
	}
}

// Deduplicate unify bindings (K=string may appear twice from HashMap<K,V> + K params)
function deduplicateBindings(names: string[], types: readonly Unowned<Type>[]): { names: string[], types: Unowned<Type>[] } {
	const outNames: string[] = [];
	const outTypes: Unowned<Type>[] = [];
	for (let i = 0; i < names.length; i += 1) {
		if (i >= types.length) break;
		let dup = false;
		for (const n of outNames) { if (n == names[i]) { dup = true; break; } }
		if (!dup) {
			outNames.push(names[i]);
			outTypes.push(types[i]);
		}
	}
	return { names: outNames, types: outTypes };
}


// Add a type symbol to scope if not already present. Returns true if injected.
// Prefers caller's authoritative symbol type; falls back to provided type.
function tryInjectTypeSym(name: string, fallbackType: Type, ctx: CheckerContext, callerCtx: CheckerContext, injected: Symbol[]): boolean {
	if (lookupSymbol(ctx.table, name) != null) return false;
	const callerSym = lookupSymbol(callerCtx.table, name);
	const symType = callerSym != null ? callerSym.symbolType : fallbackType;
	const sym = newSym(ctx, SymbolKind.TypeAlias, name, symType);
	sym.nameId = getIdentId(ctx.table.identCache, name);
	addSymbolToScope(ctx.table.current, sym);
	injected.push(sym);
	return true;
}

function genericDeclType(instance: Type): Type {
	const base = instance.typeExtra != null ? unwrapRef(instance.typeExtra) : null;
	const decl = base != null ? base.sym : null;
	return decl != null && decl.symbolType != null ? decl.symbolType : instance;
}

function injectFieldTypeSyms(struct: Type, ctx: CheckerContext, callerCtx: CheckerContext, injected: Symbol[], walking: Cursor<Type>[]): void {
	if (struct.typeChildren == null) return;
	for (const field of struct.typeChildren) injectConcreteTypeSyms(field, ctx, callerCtx, injected, walking);
}

// Inject concrete type symbols into scope so resolveAnnotation finds them during re-check.
// For Array<Ref<Item>>, extracts "Item" and adds Ref<Struct("Item")> to scope.
// Reference parity (instantiateGenericParamList): concrete types added to scope.
function injectConcreteTypeSyms(t: Type | null, ctx: CheckerContext, callerCtx: CheckerContext, injected: Symbol[], walking: Cursor<Type>[] = []): void {
	if (t == null) return;
	const tr = t.typeReturn;
	// Hand-rolled dispatch: match `when` guards don't propagate narrowing into
	// the arm body in the current binder, so we can't safely access `tr.kind`
	// inside `TypeKind.Ref when (tr !== null) => { ... tr.kind ... }`. The
	// if-chain below makes the narrowing scope explicit and matches the binder's
	// flow-based narrowing exactly.
	if (t.kind == TypeKind.Ref && tr != null) {
		if (tr.kind == TypeKind.Struct && tr.typeName != "") {
			if (tryInjectTypeSym(tr.typeName, t, ctx, callerCtx, injected)) injectFieldTypeSyms(tr, ctx, callerCtx, injected, walking);
			return;
		}
		injectConcreteTypeSyms(tr, ctx, callerCtx, injected, walking);
		return;
	}
	if (t.kind == TypeKind.Array && tr != null) {
		injectConcreteTypeSyms(tr, ctx, callerCtx, injected, walking);
		return;
	}
	if (t.kind == TypeKind.Set && tr != null) {
		injectConcreteTypeSyms(tr, ctx, callerCtx, injected, walking);
		return;
	}
	// Named user types — Struct (interface/class), Enum, Distinct (type alias).
	// Cross-module body re-check needs the concrete type symbol injected so
	// `resolveAnnotation("Color[]")` resolves to ColorArray instead of falling
	// back to Unknown → msRefArray. Without these, a helper
	// `function f<T>(...): T[] { const out: T[] = []; ... }` called with
	// T=Color emits the function signature mangled correctly but the body's
	// `out` declared as untyped msRefArray, breaking the assignment site at
	// C compile time.
	if (t.kind == TypeKind.Struct) {
		if (t.typeName == "") {
			if (walking.includes(t)) return;
			walking.push(t);
			injectFieldTypeSyms(t, ctx, callerCtx, injected, walking);
			walking.pop();
			return;
		}
		if (tryInjectTypeSym(t.typeName, t, ctx, callerCtx, injected)) injectFieldTypeSyms(t, ctx, callerCtx, injected, walking);
		return;
	}
	if (t.kind == TypeKind.EnumLiteral && tr != null) {
		injectConcreteTypeSyms(tr, ctx, callerCtx, injected, walking);
		return;
	}
	if ((t.kind == TypeKind.Enum || t.kind == TypeKind.Distinct) && t.typeName != "") {
		tryInjectTypeSym(t.typeName, t, ctx, callerCtx, injected);
		return;
	}
	if (t.kind == TypeKind.GenericInstance) {
		if (t.typeName != "") tryInjectTypeSym(t.typeName, genericDeclType(t), ctx, callerCtx, injected);
		if (t.typeChildren != null) {
			for (const arg of t.typeChildren) injectConcreteTypeSyms(arg, ctx, callerCtx, injected, walking);
		}
		return;
	}
	if (t.kind == TypeKind.Union) {
		if (t.typeName != "" && !tryInjectTypeSym(t.typeName, t, ctx, callerCtx, injected)) return;
		injectConcreteTypeSyms(t.typeExtra, ctx, callerCtx, injected, walking);
		if (t.typeChildren != null) {
			for (const child of t.typeChildren) {
				injectConcreteTypeSyms(child, ctx, callerCtx, injected, walking);
			}
		}
		return;
	}
	if (t.kind == TypeKind.Function) {
		injectConcreteTypeSyms(t.typeReturn, ctx, callerCtx, injected, walking);
		if (t.typeChildren != null) {
			for (const param of t.typeChildren) {
				injectConcreteTypeSyms(param, ctx, callerCtx, injected, walking);
			}
		}
		return;
	}
	if (t.kind == TypeKind.GenericInstance && t.typeChildren != null) {
		for (const child of t.typeChildren) {
			injectConcreteTypeSyms(child, ctx, callerCtx, injected, walking);
		}
	}
}

function openInstanceScope(ctx: CheckerContext, params: Type[], types: readonly Unowned<Type>[], outer: int32 = -1, declScope: Scope | null = null): Scope {
	const callerScope = ctx.table.current;
	let top = callerScope;
	while (top.scopeKind != ScopeKind.Module && top.parent != null) top = top.parent;
	ctx.table.current = declScope ?? top;
	openScope(ctx.table, ScopeKind.Block);
	for (let i = 0; i < params.length && i < types.length; i += 1) {
		if (i == outer) openScope(ctx.table, ScopeKind.Block);
		const sym = newSym(ctx, SymbolKind.TypeAlias, params[i].typeName, types[i]);
		sym.state = SymbolState.Shaped;
		sym.nameId = getIdentId(ctx.table.identCache, sym.name);
		addSymbolToScope(ctx.table.current, sym);
	}
	if (outer >= params.length) openScope(ctx.table, ScopeKind.Block);
	return callerScope;
}

interface RoutineBindings {
	b: UnifyBindings;
	outer: int32;
}

function ownerTypeParams(ctx: CheckerContext, sym: Symbol): Type[] {
	const owner = methodOwnerClass(ctx, sym);
	if (owner != null) return owner.typeParams;
	const decl = sym.declNode != null && sym.declNode.kind == NodeKind.DecoratedDecl ? (sym.declNode.data as DecoratedDeclData).decoratedNode : sym.declNode;
	if (decl == null || decl.kind != NodeKind.MethodDecl || sym.symbolType == null || sym.symbolType.typeChildren.length == 0) return [];
	const md = decl.data as MethodDeclDataLocal;
	if (md.methodParams.length == 0 || md.methodParams[0] != "this") return [];
	const found: Type[] = [];
	receiverTypeParams(sym.symbolType.typeChildren[0], found, new TypeVisitSet());
	return found;
}

function receiverTypeParams(t: Type | null, found: Type[], seen: TypeVisitSet): void {
	if (t == null || !typeVisitAdd(seen, t)) return;
	if (t.kind == TypeKind.GenericParam) {
		if (t.sym != null) found.push(t);
		return;
	}
	if (isDeclaredStruct(t)) {
		for (const gp of t.sym!.typeParams) receiverTypeParams(gp, found, seen);
		return;
	}
	for (const c of t.typeChildren) receiverTypeParams(c, found, seen);
	receiverTypeParams(t.typeReturn, found, seen);
}

function routineBindings(ctx: CheckerContext, sym: Symbol, params: Type[], types: readonly Unowned<Type>[]): RoutineBindings {
	const given = createUnifyBindings();
	for (let i = 0; i < params.length && i < types.length; i += 1) {
		if (boundSlot(given, params[i]) < 0) bindParam(given, params[i], types[i]);
	}
	const out = createUnifyBindings();
	const taken: boolean[] = given.names.map((_n: string): boolean => false);
	const owner = ownerTypeParams(ctx, sym);
	for (const gp of owner) takeBound(out, given, taken, gp);
	const outer = out.names.length;
	for (const gp of sym.typeParams) takeBound(out, given, taken, gp);
	const declared = owner.length + sym.typeParams.length > 0;
	for (let i = 0; i < given.names.length; i += 1) {
		if (!taken[i] && !declared) bindAt(out, given, i);
	}
	return { b: out, outer: outer };
}

function takeBound(out: UnifyBindings, given: UnifyBindings, taken: boolean[], gp: Type): void {
	const at = boundSlot(given, gp);
	if (at < 0 || taken[at]) return;
	taken[at] = true;
	bindAt(out, given, at);
}

function removeInjectedSyms(ctx: CheckerContext, injected: Symbol[]): void {
	for (const sym of injected) {
		// Each injected sym has a real nameId (set in injectConcreteTypeSyms before push);
		// O(1) removal by key instead of linear-scan-swap-pop.
		if (sym.nameId != 0) {
			ctx.table.current.symbols.delete(sym.nameId);
		}
	}
}

// `mixin` semantics for convention protocols (docs/PROTOCOLS.md Part II): every
// extension the instantiating module sees, exported or not, is visible while the
// generic body is re-checked in the defining module's ctx, then removed.
function injectCallerExtensions(bodyCtx: CheckerContext, ctx: CheckerContext): int32 {
	if (bodyCtx == ctx) return -1;
	if (bodyCtx.extensionRegistry == null || ctx.extensionRegistry == null) return -1;
	const preCount = ownExtensionCount(bodyCtx.extensionRegistry);
	for (const m of extensionsUnsharedWith(ctx.extensionRegistry, bodyCtx.extensionRegistry)) registerExtension(bodyCtx.extensionRegistry, m);
	return preCount;
}

interface InstanceBodyMark {
	scopes: int32;
	records: int32;
}

function markInstanceBody(bodyCtx: CheckerContext): InstanceBodyMark {
	return { scopes: bodyCtx.table.allScopes.length, records: bodyCtx.symRecords.length };
}

// An instance body checked in another module's ctx opens scopes and records symbols there; that ctx
// outlives the check that asked for the instance, so each instantiation would stay on it for good.
// Neither is read once the body is checked: no node or symbol holds a scope, and the records point
// into the clone, not into the module's own source. Nested instantiations released theirs first, so
// everything above the mark belongs to this one.
function releaseInstanceBody(bodyCtx: CheckerContext, ctx: CheckerContext, mark: InstanceBodyMark): void {
	if (bodyCtx == ctx) return;
	bodyCtx.table.allScopes.shrink(mark.scopes);
	bodyCtx.symRecords.shrink(mark.records);
}

function truncateCallerExtensions(bodyCtx: CheckerContext, preCount: int32): void {
	if (preCount < 0) return;
	truncateExtensions(bodyCtx.extensionRegistry, preCount);
}

function displayTypeArgs(types: readonly Unowned<Type>[]): string {
	if (types.length == 0) return "";
	let s = "<";
	for (let i = 0; i < types.length; i += 1) {
		if (i > 0) s = s + ", ";
		s = s + typeDisplayName(types[i]);
	}
	return s + ">";
}


// Unwrap ExportDecl/DecoratedDecl to get the inner FunctionDecl. For class
// methods (static OR instance) synthesize an equivalent FunctionDecl from the
// MethodDecl so the existing instantiation flow drives mono on it. Instance
// methods already carry `this` as param 0 (prepended in collectClassMethod).
function unwrapToFunctionDecl(node: Node): Node {
	if (node == null) return null as unknown as Node;
	let n = node;
	if (n.kind == NodeKind.ExportDecl) n = (n.data as ExportDeclData).exportedDecl;
	if (n != null && n.kind == NodeKind.DecoratedDecl) n = (n.data as DecoratedDeclData).decoratedNode;
	if (n != null && n.kind == NodeKind.FunctionDecl) return n;
	if (n != null && n.kind == NodeKind.MethodDecl) {
		const md = n.data as MethodDeclDataLocal;
		// Synthesize a FunctionDecl-shaped Node mirroring this method. The class
		// name is woven in through the symbol's name (set by collectMethodMember
		// as `${className}_${methodName}`) — mangleMonoName uses sym.name, so no
		// need to repeat the prefix here.
		const fnData: NodeData = {
			fnName: md.methodName,
			params: md.methodParams,
			fnParamTypes: md.methodParamTypes,
			fnBody: md.methodBody,
			fnFlags: md.methodFlags,
			fnReturnType: md.methodReturnType,
			fnDefaults: md.methodDefaults,
			nativeName: md.nativeName,
			nameLocation: md.nameLocation,
		};
		const synth = createNodeAt(NodeKind.FunctionDecl, fnData, n.location);
		synth.nodeType = n.nodeType;
		synth.typeExpr = n.typeExpr;
		synth.typeExprs = n.typeExprs;
		return synth;
	}
	return null as unknown as Node;
}

const SYNTAX_NODE_FLAGS: BitSet<NodeFlag> = NodeFlag.QuoteSplice | NodeFlag.FromTemplate | NodeFlag.BoundSym | NodeFlag.StaticStorage | NodeFlag.ExportDefault | NodeFlag.ExternC | NodeFlag.Converter | NodeFlag.WhenDeferred | NodeFlag.WhenRaiser | NodeFlag.ExplicitDeref | NodeFlag.OptionalChainEnd | NodeFlag.OptionalLink;

function isCheckerWrapper(node: Node): boolean {
	if (node.kind == NodeKind.HiddenDeref) return !node.flags.has(NodeFlag.ExplicitDeref);
	if (node.kind == NodeKind.TypeAssertion) return (node.data as TypeAssertionData).asType == "";
	return node.kind == NodeKind.HiddenAddr || node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv;
}

// ===== clearCheckerState =====
// Collapse checker-inserted wrappers and clear resolvedSym/flags on a
// cloned AST so the re-check regenerates them against concrete types. forEachChild drives
// the recursion so EVERY NodeKind is covered — a manual match silently missed ForStmt/Switch/
// Match etc., stacking a second deref on loop/array accesses in instantiated method bodies.
export function clearCheckerState(node: Node): void {
	if (node == null) return;
	const redeclared: Symbol[] = [];
	collectDeclaredSyms(node, redeclared);
	clearStateKeepingOuterBindings(node, redeclared);
}

function collectDeclaredSyms(node: Node, into: Symbol[]): void {
	const binds = node.kind == NodeKind.VariableDecl || node.kind == NodeKind.ForOfStmt || node.kind == NodeKind.TryCatchStmt;
	if (binds && node.resolvedSym != null) into.push(node.resolvedSym);
	if (node.paramSyms != null) for (const p of node.paramSyms) into.push(p);
	forEachChild(node, (child: Node): void => { if (child != null) collectDeclaredSyms(child, into); });
}

function bindsInto(node: Node, redeclared: Symbol[]): boolean {
	for (const s of redeclared) { if (node.resolvedSym == s) return true; }
	return false;
}

function clearStateKeepingOuterBindings(node: Node, redeclared: Symbol[]): void {
	if (node == null) return;
	while (isCheckerWrapper(node)) {
		const inner = adaptedValueOf(node) ?? (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv
			? (node.data as HiddenStdConvData).convExpr
			: node.kind == NodeKind.TypeAssertion
			? (node.data as TypeAssertionData).asExpr
			: (node.data as HiddenDerefData).expr);
		if (inner == null) break;
		node.kind = inner.kind;
		node.data = inner.data;
		node.paramSyms = inner.paramSyms;
		node.nodeType = inner.nodeType;
		node.resolvedSym = inner.resolvedSym;
		node.flags = node.flags.union(inner.flags);
		node.flowNode = inner.flowNode;
		node.location = inner.location;
		node.variantSlot = inner.variantSlot;
		node.typeExpr = inner.typeExpr;
		node.typeArg = inner.typeArg;
	}
	// Enum member access is a mangled Identifier ("E_M") whose name is never bound
	// in scope — resolvedSym is its ONLY resolution path (checkExprPass honors it,
	// clone.ms preserves it). The enum member type is concrete, never generic, so
	// it needs no regeneration against the instance's concrete types. Keep it.
	// See NIM-REF CK-22 "Enum member repr & generic-instantiation survival".
	const rebinds = node.kind == NodeKind.Identifier && node.flags.has(NodeFlag.BoundSym) && bindsInto(node, redeclared);
	if (rebinds) node.flags = node.flags.excl(NodeFlag.BoundSym);
	const keepBound = node.flags.has(NodeFlag.BoundSym) && node.resolvedSym != null;
	if (!keepBound && (node.resolvedSym == null || node.resolvedSym.symbolKind != SymbolKind.EnumMember)) {
		node.resolvedSym = null;
	}
	node.flags = node.flags.intersection(SYNTAX_NODE_FLAGS);
	forEachChild(node, (child: Node): void => { clearStateKeepingOuterBindings(child, redeclared); });
}

// ===== replaceTypeVars =====
// Walk every node in the cloned body and substitute GenericParam types with
// concrete types on nodeType plus any string-form annotations.
//
// Reference parity: replaceTypeVarsN iterates all children uniformly.
// We delegate child enumeration to forEachChild (the canonical walker in
// src/ast/visitor.ms) so every NodeKind is covered by construction — adding a
// new NodeKind cannot silently break generic instantiation.

// Does NOT descend into children — that's forEachChild's job.
function substNodeLocal(node: Node, params: Type[], concreteTypes: readonly Unowned<Type>[]): void {
	if (node.nodeType != null && params.length > 0) node.nodeType = substituteParams(node.nodeType, params, concreteTypes);
}

export function replaceTypeVars(node: Node, params: Type[], concreteTypes: readonly Unowned<Type>[]): void {
	if (node == null) return;
	substNodeLocal(node, params, concreteTypes);
	forEachChild(node, (child: Node): void => { replaceTypeVars(child, params, concreteTypes); });
}

// ===== On-Demand Instantiation =====

export function declareLocalGeneric(st: InstantiationState, sym: Symbol, declScope: Scope): void {
	st.localGenerics.set(sym, declScope);
	st.localInstances.set(sym, []);
}

export function takeLocalInstances(st: InstantiationState, sym: Symbol): Node[] | null {
	const placed = st.localInstances.get(sym);
	if (placed == null) return null;
	st.localGenerics.delete(sym);
	st.localInstances.delete(sym);
	return placed;
}

function instantiateLocalGeneric(ctx: CheckerContext, sym: Symbol, name: string, routine: RoutineBindings, host: CheckerContext, declScope: Scope): Symbol {
	const cloned = monoCloneNode(unwrapToFunctionDecl(sym.declNode)!);
	const cd = cloned.data as FunctionDeclData;
	decideInstanceTypeTests(unwrapToFunctionDecl(sym.declNode)!, cloned, routine.b.names, routine.b.params, routine.b.types);
	cd.fnName = name;
	cd.fnFlags = stripGenFlag(cd.fnFlags);
	clearCheckerState(cd.fnBody);
	bindFunctionFlow(cloned, cd.fnBody, host.outOfTree, host.flowNodes);
	const callerScope = openInstanceScope(ctx, routine.b.params, routine.b.types, routine.outer, declScope);
	const instSym = callCheckLocalInstance(ctx, cloned, (declared: Symbol): void => {
		declared.instantiatedFrom = sym;
		cacheInstance(host.procInstCache, sym, declared, routine.b.params, routine.b.types);
	});
	ctx.table.current = callerScope;
	if (instSym == null) throw new Error(`internal: the instance '${name}' of local generic '${sym.name}' declared no symbol`);
	instantiationOf(ctx).localInstances.get(sym)!.push(cloned);
	return instSym;
}

export function instantiateProfile(st: InstantiationState): int64[] {
	return [st.profile.calls, st.profile.hits, st.profile.misses];
}
export function instantiateTimings(st: InstantiationState): float64[] {
	return [st.profile.time, st.profile.bodyTime];
}

export function instantiateGenericFunction(sym: Symbol, params: Type[], concreteTypes: readonly Unowned<Type>[], ctx: CheckerContext, callLoc: SourceLocation): Symbol {
	if (ctx.genericInstDepth > 50) {
		addError(ctx, "generic instantiation too nested: instantiating '" + sym.name + "' goes deeper than 50 nested instantiations", callLoc.line, callLoc.column);
		return null as unknown as Symbol;
	}
	const st = instantiationOf(ctx);
	st.profile.calls = st.profile.calls + 1;

	// Extern/ImportC generic functions are handled by the C runtime (nativeName binding).
	// Don't instantiate — the runtime provides the implementation.
	if (hasFlag(sym, SymbolFlag.ImportC)) return null as unknown as Symbol;
	if (sym.nativeName != "") return null as unknown as Symbol;

	// Reference parity: refuse to instantiate if any type arg
	// is still a GenericParam (inference didn't complete). Unknown is allowed
	// through because `unknown` is a real user-facing concrete type (TS parity:
	// type-erased handles like `type HostNode = unknown`), represented as void*
	// in C. Blocking Unknown here forced callers to fall back to a wrong cached
	// instance — see nullableFunction.ms regression coverage.
	for (const ct of concreteTypes) {
		if (ct == null || hasGenericParams(ct)) {
			return null as unknown as Symbol;
		}
	}

	ctx.genericInstDepth = ctx.genericInstDepth + 1;

	const routine = routineBindings(ctx, sym, params, concreteTypes);
	const dedup = routine.b;
	const host = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	const existing = cachedInstance(host.procInstCache, sym, dedup.types);
	if (existing != null) {
		ctx.genericInstDepth = ctx.genericInstDepth - 1;
		st.profile.hits = st.profile.hits + 1;
		return existing;
	}

	// Extension method disambiguation: two overloads with the same function name and
	// generic arity (e.g. `set<K,V>(this Map<K,V>)` and `set<K,V>(this HashMap<K,V>)`)
	// produce distinct mangled names. Without this prefix, `set__string_int32` collides
	// across Map and HashMap, and the later instantiation overwrites the earlier one.
	// Prefix with the receiver class name (e.g. `Map_set__string_int32`).
	let mangleBase = sym.name;
	if (sym.declNode != null && sym.declNode.kind == NodeKind.FunctionDecl) {
		const fd = sym.declNode.data as FunctionDeclData;
		if (isExtensionFlag(fd.fnFlags)) {
			const recv = getExtReceiverType(fd.fnFlags);
			if (recv != "") mangleBase = recv + "_" + sym.name;
		}
	}
	const mangledName = mangleMonoName(monoRoutineBaseName(mangleBase, sym.modulePath, sym.disamb), dedup.types);


	const declScope = st.localGenerics.get(sym);
	if (declScope != null) {
		const local = instantiateLocalGeneric(ctx, sym, mangledName, routine, host, declScope);
		ctx.genericInstDepth = ctx.genericInstDepth - 1;
		return local;
	}

	const bodyCtx = pickBodyCtx(sym.modulePath, ctx, sym);
	const _ig0 = performance.now();
	st.profile.misses = st.profile.misses + 1;
	const fnNode = unwrapToFunctionDecl(sym.declNode);
	if (fnNode == null) {
		ctx.genericInstDepth = ctx.genericInstDepth - 1;
		return null as unknown as Symbol;
	}

	// Clone AST + substitute annotations.
	// replaceTypeVars handles the top-level FunctionDecl's fnParamTypes/fnReturnType
	// (via substNodeLocal) and walks the body via forEachChild.
	const cloned = monoCloneNode(fnNode);
	const cd = cloned.data as FunctionDeclData;
	decideInstanceTypeTests(fnNode, cloned, dedup.names, dedup.params, dedup.types);
	replaceTypeVars(cloned, dedup.params, dedup.types);

	// Rename + strip flags
	cd.fnName = mangledName;
	// Preserve generator flag — generatorLower needs it after instantiation.
	// Strip gen: (type params) and ext: (extension metadata) but keep generator/async.
	cd.fnFlags = stripGenFlag(cd.fnFlags);

	const instType = sym.symbolType != null ? substituteBound(sym.symbolType, dedup) : sym.symbolType;
	cloned.nodeType = instType;
	const instancePhrase = "'" + sym.name + displayTypeArgs(dedup.types) + "'";
	const boxed = boxedCountedReference(instType);
	if (boxed != null) addError(ctx, boxedReferenceRefusal(instancePhrase, boundParamName(dedup.params, dedup.types, boxed), boxed), callLoc.line, callLoc.column);

	// Create and register symbol in root scope.
	// Routing re-homes a C instance to the module that minted it (`item` is already that module's);
	// the JS and raiser backends keep it with the module declaring the generic.
	const instSym = makeSymbol(mangledName, SymbolKind.Function, instType, false);
	instSym.state = SymbolState.Shaped;
	instSym.nativeName = "";
	instSym.builtinKind = sym.builtinKind;
	instSym.codegenDecl = sym.codegenDecl;
	instSym.errorReason = sym.errorReason;
	instSym.modulePath = sym.modulePath != "" ? sym.modulePath : ctx.modulePath;
	stampItem(host, instSym);
	instSym.declNode = cloned;
	instSym.nameId = getIdentId(host.table.identCache, mangledName);
	instSym.instantiatedFrom = sym;
	if (hasFlag(sym, SymbolFlag.Borrow)) setFlag(instSym, SymbolFlag.Borrow);
	if (hasFlag(sym, SymbolFlag.IteratorHelper)) setFlag(instSym, SymbolFlag.IteratorHelper);
	if (hasFlag(sym, SymbolFlag.NoInline)) setFlag(instSym, SymbolFlag.NoInline);
	if (isAsyncFunctionNode(cloned)) setFlag(instSym, SymbolFlag.Async);
	cacheInstance(host.procInstCache, sym, instSym, dedup.params, dedup.types);
	cloned.resolvedSym = instSym;

	// Reference parity (semProcBody): check body in the DEFINING module's scope
	// (for private helpers like mapRawGet), but with concrete type symbols injected so
	// user types (Item, Foo, etc.) are visible during type annotation resolution.
	if (cd.fnBody != null && !hasFlag(sym, SymbolFlag.Borrow)) {
		const savedHost = bodyCtx.instantiatingCtx;
		bodyCtx.instantiatingCtx = host;
		const savedModulePath = bodyCtx.modulePath;
		bodyCtx.modulePath = ctx.modulePath;
		// Reference parity (instantiateGenericParamList): inject concrete type
		// symbols into scope so resolveAnnotation("Item") finds the user type during re-check.
		// Without this, HashMap<string, Item[]> methods resolve "Item" to Unknown.
		const instMark = markInstanceBody(bodyCtx);
		const callerScope = openInstanceScope(bodyCtx, dedup.params, dedup.types, routine.outer);
		bodyCtx.table.current.friendModules.push(sym.modulePath);
		bodyCtx.table.current.privateAccess = methodOwnerClass(bodyCtx, sym);
		const injectedSyms: Symbol[] = [];
		for (const ct of dedup.types) {
			injectConcreteTypeSyms(ct, bodyCtx, ctx, injectedSyms);
		}
		const extPreCount = injectCallerExtensions(bodyCtx, ctx);
		const errBefore = bodyCtx.errors.length;
		bodyCtx.instantiationSites.push(instancePhrase + " instantiated at " + callLoc.line.toString() + ":" + callLoc.column.toString());
		// Strip stale HiddenDeref/resolvedSym from the clone so re-check regenerates them
		// against concrete types — a class-method body already checked once (this: Class<T>
		// is a Ref) otherwise keeps its deref and the re-check stacks a second one.
		clearCheckerState(cd.fnBody);
		bindFunctionFlow(cloned, cd.fnBody, host.outOfTree, host.flowNodes);
		// Mirror checkFunctionDecl's return-inference setup: seed inferredReturn
		// from the instance type. checkFunctionBody does NOT reset it — without
		// this the body's returns mutate a stale slot and an un-annotated return
		// stays Inferred into codegen (C: internal error kind=48, JS: <object>).
		const savedReturn = bodyCtx.inferredReturn;
		const savedReturnStmts = bodyCtx.inferredReturnStmts;
		bodyCtx.inferredReturn = instType.typeReturn != null ? instType.typeReturn : inferredType();
		bodyCtx.inferredReturnStmts = [];
		const _igb0 = performance.now();
		const outerGensym = beginGensymUnit(st);
		cloned.paramSyms = callCheckFunctionBody(bodyCtx, instSym, cd.params, cd.fnBody, null);
		rewindTemplateGensym(st, outerGensym);
		checkRoutineBorrows(bodyCtx, cloned);
		checkMovesIn(bodyCtx, cloned);
		listMovePaths(bodyCtx, cloned, sym.modulePath);
		st.profile.bodyTime = st.profile.bodyTime + (performance.now() - _igb0);
		// Mirror the decl-side apply: an unresolved (un-annotated) return
		// adopts the body's inferred return so the instance is fully typed.
		if (instType.kind == TypeKind.Function
				&& instType.typeReturn != null
				&& isUnresolvedType(instType.typeReturn)
				&& isGeneratorRoutine(cd.fnFlags)) {
			instType.typeReturn = settleYields(bodyCtx, sym.name, cd.nameLocation, cd.fnFlags);
		} else if (instType.kind == TypeKind.Function
				&& instType.typeReturn != null
				&& isUnresolvedType(instType.typeReturn)) {
			if (bodyCtx.inferredReturn.kind != TypeKind.Inferred) {
				instType.typeReturn = bodyCtx.inferredReturn;
				for (const rs of bodyCtx.inferredReturnStmts) {
					const rsd = rs.data as ReturnStmtData;
					if (rsd.argument != null) rsd.argument = fitJoinedBranch(bodyCtx, rsd.argument, bodyCtx.inferredReturn);
				}
			} else {
				instType.typeReturn = voidType();
			}
		}
		attachAsyncGeneratorDriverTo(bodyCtx, cd.fnBody, instType, cd.fnFlags, cd.nameLocation);
		if (cd.fnReturnType == "" && isLifecycleHookName(sym.name) && getExtReceiverType(cd.fnFlags) != "") {
			refuseHookInferredReturn(bodyCtx, sym.name, cd.nameLocation, instType);
		}
		bodyCtx.inferredReturn = savedReturn;
		bodyCtx.inferredReturnStmts = savedReturnStmts;
		bodyCtx.instantiationSites.pop();
		if (bodyCtx != ctx && bodyCtx.errors.length > errBefore) {
			addError(ctx, "in instantiation of '" + sym.name + displayTypeArgs(dedup.types) + "': " + bodyCtx.errors[errBefore].message, callLoc.line, callLoc.column);
			while (bodyCtx.errors.length > errBefore) bodyCtx.errors.pop();
		}
		bodyCtx.modulePath = savedModulePath;
		bodyCtx.instantiatingCtx = savedHost;
		// Clean up injected symbols to avoid polluting prelude scope
		removeInjectedSyms(bodyCtx, injectedSyms);
		bodyCtx.table.current = callerScope;
		truncateCallerExtensions(bodyCtx, extPreCount);
		releaseInstanceBody(bodyCtx, ctx, instMark);
	}

	addPendingInstance(host, cloned);
	if (instType != null && instType.kind == TypeKind.Function) {
		for (const pt of instType.typeChildren) instantiateHooksInType(pt, ctx, callLoc, 0);
		instantiateHooksInType(instType.typeReturn, ctx, callLoc, 0);
	}

	ctx.genericInstDepth = ctx.genericInstDepth - 1;
	st.profile.time = st.profile.time + (performance.now() - _ig0);
	return instSym;
}

function instanceFieldType(instStruct: Type, fieldName: string): Type | null {
	for (let i = 0; i < instStruct.typeNames.length; i += 1) {
		if (instStruct.typeNames[i] == fieldName && i < instStruct.typeChildren.length) return instStruct.typeChildren[i];
	}
	return null;
}

function instanceFieldInits(members: Node[], params: Type[], types: readonly Unowned<Type>[], instStruct: Type, classSym: Symbol, ctx: CheckerContext, loc: SourceLocation): Node[] {
	const fields: Node[] = [];
	let initialized = 0;
	for (const raw of members) {
		const member = raw.kind == NodeKind.DecoratedDecl ? (raw.data as DecoratedDeclData).decoratedNode : raw;
		if (member == null || member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (pd.propIsStatic) continue;
		const fieldType = instanceFieldType(instStruct, pd.propName);
		if (fieldType == null) {
			addError(ctx, "internal: field '" + pd.propName + "' of generic class '" + classSym.name + "' has no slot in its instance '" + instStruct.typeName + "'", loc.line, loc.column);
			continue;
		}
		const field = monoCloneNode(member);
		replaceTypeVars(field, params, types);
		field.nodeType = fieldType;
		fields.push(field);
		if (pd.propInitializer != null) initialized += 1;
	}
	if (initialized == 0) return fields;
	const bodyCtx = pickBodyCtx(classSym.modulePath, ctx, classSym);
	const savedModulePath = bodyCtx.modulePath;
	bodyCtx.modulePath = classSym.modulePath != "" ? classSym.modulePath : ctx.modulePath;
	const instMark = markInstanceBody(bodyCtx);
	const savedHost = bodyCtx.instantiatingCtx;
	bodyCtx.instantiatingCtx = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	const callerScope = openInstanceScope(bodyCtx, params, types);
	bodyCtx.table.current.privateAccess = classSym;
	const injectedSyms: Symbol[] = [];
	for (const ct of types) {
		injectConcreteTypeSyms(ct, bodyCtx, ctx, injectedSyms);
	}
	const extPreCount = injectCallerExtensions(bodyCtx, ctx);
	const errBefore = bodyCtx.errors.length;
	for (const field of fields) {
		const fpd = field.data as PropertyDeclData;
		if (fpd.propInitializer == null) continue;
		clearCheckerState(fpd.propInitializer);
		callCheckExpr(bodyCtx, fpd.propInitializer, field.nodeType);
		if (fpd.propInitializer.nodeType != null) {
			fpd.propInitializer = fitNode(bodyCtx, fpd.propInitializer, field.nodeType, fpd.propInitializer.nodeType);
		}
	}
	if (bodyCtx != ctx && bodyCtx.errors.length > errBefore) {
		addError(ctx, "in instantiation of '" + classSym.name + displayTypeArgs(types) + "': " + bodyCtx.errors[errBefore].message, loc.line, loc.column);
	}
	bodyCtx.modulePath = savedModulePath;
	removeInjectedSyms(bodyCtx, injectedSyms);
	bodyCtx.table.current = callerScope;
	truncateCallerExtensions(bodyCtx, extPreCount);
	bodyCtx.instantiatingCtx = savedHost;
	releaseInstanceBody(bodyCtx, ctx, instMark);
	return fields;
}

function canonicalInstance(base: Type, typeArgs: Unowned<Type>[], classSym: Symbol): Type {
	const inst = createGenericInstance(base, typeArgs);
	instantiateGenericBody(inst, symGenericParams(classSym));
	return inst;
}

// ===== Field initializers of an object literal =====
// An object literal of a class type takes the initializer of every field it omits, the way
// `new C()` runs it: a fresh copy re-checked in the class's module, at the field's type.

function classDeclOf(classSym: Symbol): Node {
	const decl = classSym.declNode;
	if (decl == null || decl.kind != NodeKind.ClassDecl) throw new Error(`internal: class '${classSym.name}' reached field initialization without its declaration`);
	return decl;
}

function ownField(decl: Node, fieldName: string): PropertyDeclData | null {
	for (const raw of membersOf(decl)) {
		const member = raw.kind == NodeKind.DecoratedDecl ? (raw.data as DecoratedDeclData).decoratedNode : raw;
		if (member == null || member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (!pd.propIsStatic && pd.propName == fieldName) return pd;
	}
	return null;
}

function readsThis(node: Node): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.Identifier && (node.data as IdentifierData).name == "this") return true;
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found && readsThis(child)) found = true; });
	return found;
}

export function literalFieldInitializer(ctx: CheckerContext, classType: Type | null, fieldName: string, fieldType: Type, loc: SourceLocation): Node | null {
	let cur = classType;
	for (let depth = 0; cur != null && depth < 16; depth += 1) {
		const body = cur.kind == TypeKind.Ref && cur.typeReturn != null ? cur.typeReturn : cur;
		const classSym = runtimeClassSym(body);
		if (classSym == null) return null;
		const decl = classDeclOf(classSym);
		const pd = ownField(decl, fieldName);
		if (pd != null) {
			if (pd.propInitializer == null) return null;
			if (readsThis(pd.propInitializer)) {
				addError(ctx, `field '${fieldName}' of '${classSym.name}' has an initializer that reads 'this', which an object literal cannot run — give '${fieldName}' a value in the literal`, loc.line, loc.column);
				return null;
			}
			const params = body.kind == TypeKind.GenericInstance ? classSym.typeParams : [];
			const types = body.kind == TypeKind.GenericInstance ? body.typeChildren : [];
			return checkFieldInitializerCopy(ctx, pd.propInitializer, fieldName, fieldType, classSym, params, types, loc);
		}
		cur = classParentOf(body);
	}
	return null;
}

function checkFieldInitializerCopy(ctx: CheckerContext, init: Node, fieldName: string, fieldType: Type, classSym: Symbol, params: Type[], types: readonly Unowned<Type>[], loc: SourceLocation): Node {
	let copy = monoCloneNode(init);
	clearCheckerState(copy);
	if (params.length > 0) replaceTypeVars(copy, params, types);
	const bodyCtx = pickBodyCtx(classSym.modulePath, ctx, classSym);
	const savedModulePath = bodyCtx.modulePath;
	bodyCtx.modulePath = classSym.modulePath != "" ? classSym.modulePath : ctx.modulePath;
	const instMark = markInstanceBody(bodyCtx);
	const savedHost = bodyCtx.instantiatingCtx;
	bodyCtx.instantiatingCtx = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	const callerScope = openInstanceScope(bodyCtx, params, types);
	bodyCtx.table.current.privateAccess = classSym;
	const injectedSyms: Symbol[] = [];
	for (const ct of types) injectConcreteTypeSyms(ct, bodyCtx, ctx, injectedSyms);
	const extPreCount = injectCallerExtensions(bodyCtx, ctx);
	const errBefore = bodyCtx.errors.length;
	callCheckExpr(bodyCtx, copy, fieldType);
	if (copy.nodeType != null) copy = fitNode(bodyCtx, copy, fieldType, copy.nodeType);
	if (bodyCtx.errors.length > errBefore) {
		const first = bodyCtx.errors[errBefore].message;
		bodyCtx.errors.shrink(errBefore);
		addError(ctx, `the initializer of field '${fieldName}' of '${classSym.name}', run for this literal: ${first}`, loc.line, loc.column);
	}
	bodyCtx.modulePath = savedModulePath;
	removeInjectedSyms(bodyCtx, injectedSyms);
	bodyCtx.table.current = callerScope;
	truncateCallerExtensions(bodyCtx, extPreCount);
	bodyCtx.instantiatingCtx = savedHost;
	releaseInstanceBody(bodyCtx, ctx, instMark);
	return copy;
}

// ===== On-Demand Constructor Instantiation =====
// Reference parity: on-demand proc instantiation (same pattern as standard generateInstance).
// For classes with constructors, we generate a standalone FunctionDecl named ClassName_new.

export function instantiateClassConstructor(classSym: Symbol, paramNames: string[], concreteTypes: Unowned<Type>[], ctx: CheckerContext, newSite: SourceLocation | null = null): Symbol | null {
	// Refuse unresolved types
	for (const ct of concreteTypes) {
		if (ct == null || ct.kind == TypeKind.GenericParam || isUnresolvedType(ct)) return null;
	}

	const dedup = deduplicateBindings(paramNames, concreteTypes);
	const params = declaredTypeParams(classSym, dedup.names.length);
	const host = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	const existing = cachedInstance(host.typeInstCache, classSym, dedup.types);
	if (existing != null) return existing;
	const mangledClass = monoInstanceNameOf(classSym.name, classSym.modulePath, dedup.types);
	const bodyCtx = pickBodyCtx(classSym.modulePath, ctx, classSym);

	const classDeclNode = classSym.declNode;
	if (classDeclNode != null && classDeclNode.kind == NodeKind.ActorDecl) return instantiateActor(classSym, classDeclNode, params, dedup.types, mangledClass, ctx, newSite);
	if (classDeclNode == null || classDeclNode.kind != NodeKind.ClassDecl) {
		addError(ctx, `internal: class '${classSym.name}' reached constructor instantiation without its declaration`, classSym.location.line, classSym.location.column);
		return null;
	}
	const classData = classDeclNode.data as ClassDeclData;
	const members = membersOf(classDeclNode);
	let ctorNode: Node | null = null;
	let ctorBodies = 0;
	for (const member of members) {
		if (member.kind != NodeKind.ConstructorDecl) continue;
		ctorNode = member;
		if (!isCtorSignature(member)) ctorBodies += 1;
	}
	const loc = ctorNode != null && ctorNode.location != null ? ctorNode.location : (classDeclNode.location != null ? classDeclNode.location : makeLoc(0, 0));
	const structBase = unwrapClassStruct(classSym);
	const canonical = canonicalInstance(structBase, concreteTypes, classSym);
	const parent = classParentOf(canonical);
	const substStruct = instanceStruct(structBase, mangledClass, params, dedup.types);
	substStruct.typeExtra = parent;
	const concreteClassType = createRef(substStruct);
	const instSym = newSym(host, SymbolKind.Class, mangledClass, concreteClassType);
	instSym.state = SymbolState.Shaped;
	instSym.symFlags = classSym.symFlags;
	instSym.modulePath = classSym.modulePath != "" ? classSym.modulePath : ctx.modulePath;
	instSym.location = classSym.location;
	instSym.nameId = getIdentId(host.table.identCache, mangledClass);
	instSym.instantiatedFrom = classSym;
	substStruct.sym = instSym;
	cacheInstance(host.typeInstCache, classSym, instSym, params, dedup.types);
	const classBody: Node[] = instanceFieldInits(members, params, dedup.types, substStruct, classSym, ctx, loc);
	if (ctorNode != null && ctorBodies < 2) classBody.push(instanceCtorDecl(ctorNode, classSym, instSym, dedup.names, params, dedup.types, mangledClass, createRef(canonical), ctx, loc, newSite));
	// Set classNode.nodeType to the concrete (instantiated) class type so the
	// methodToFunction transform can pull the right receiver type when lifting
	// the ctor — without it, `this` falls back to `void*` in the generated
	// `<MangledClass>_init` signature and `(*this).field` accesses fail to type
	// check at the C level.
	const classNodeData: NodeData = { className: mangledClass, classDisplayName: typeDisplayName(canonical), classExtends: parent != null ? typeDisplayName(parent) : "", classBody, nameLocation: loc, classImplements: [] };
	const classNode = createNodeAt(NodeKind.ClassDecl, classNodeData, loc);
	classNode.nodeType = concreteClassType;
	classNode.resolvedSym = instSym;
	instSym.declNode = classNode;
	addPendingInstance(host, classNode);
	instantiateParentClass(parent, ctx);
	instantiateInstanceHooks(structBase.sym != null ? structBase.sym : classSym, members, mangledClass, params, dedup.types, ctx, loc);
	const instType = createGenericInstance(structBase, dedup.types, classSym.name);
	instantiateHooksInType(instType, ctx, loc, 0);
	return instSym;
}

// A generic class with several constructor bodies instantiates the body a `new` or `super` picked,
// as a generic routine is instantiated for the call that picks it: a body no call picks is never
// checked for this instance.
export function instanceCtorBody(ctx: CheckerContext, classSym: Symbol, instSym: Symbol, body: Symbol, concreteTypes: Unowned<Type>[], newSite: SourceLocation | null): Symbol {
	for (const minted of ctorBodiesOf(instSym)) {
		if (minted.instantiatedFrom == body) return minted;
	}
	const position = ctorBodyPosition(body);
	let ctorNode: Node | null = null;
	let seen = 0;
	for (const member of classSym.declNode != null ? membersOf(classSym.declNode) : []) {
		if (member.kind != NodeKind.ConstructorDecl || isCtorSignature(member)) continue;
		if (seen == position) ctorNode = member;
		seen += 1;
	}
	const classNode = instSym.declNode;
	if (ctorNode == null || ctorNode.resolvedSym != body || classNode == null || classNode.kind != NodeKind.ClassDecl) {
		throw new Error(`internal: the constructor body of '${classSym.name}' picked for '${instSym.name}' has no declaration to instantiate`);
	}
	const names = splitTopLevel(genericParamNamesOf(symGenericParams(classSym)), ",").map((n: string): string => n.trim());
	const dedup = deduplicateBindings(names, concreteTypes);
	const params = declaredTypeParams(classSym, dedup.names.length);
	const canonical = canonicalInstance(unwrapClassStruct(classSym), concreteTypes, classSym);
	const loc = ctorNode.location != null ? ctorNode.location : classNode.location;
	const decl = instanceCtorDecl(ctorNode, classSym, instSym, dedup.names, params, dedup.types, instSym.name, createRef(canonical), ctx, loc, newSite);
	(classNode.data as ClassDeclData).classBody.push(decl);
	return decl.resolvedSym!;
}

// An actor instance is the actor declaration written again with its type arguments in place of its
// parameters, named for the instance and run through the declaration's own collect, resolve and check,
// so every actor rule judges the concrete types and the lowering meets an ordinary actor.
function instantiateActor(actorSym: Symbol, decl: Node, params: Type[], types: readonly Unowned<Type>[], mangled: string, ctx: CheckerContext, newSite: SourceLocation | null): Symbol {
	const host = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	const bodyCtx = pickBodyCtx(actorSym.modulePath, ctx, actorSym);
	const cloned = monoCloneNode(decl);
	cloned.typeArg = "";
	const d = cloned.data as ActorDeclData;
	d.actorName = mangled;
	clearCheckerState(cloned);
	replaceTypeVars(cloned, params, types);
	for (const raw of d.actorBody) {
		const member = raw.kind == NodeKind.DecoratedDecl ? (raw.data as DecoratedDeclData).decoratedNode : raw;
		if (member.kind == NodeKind.MethodDecl) {
			const md = member.data as MethodDeclDataLocal;
			if (!md.methodIsStatic && md.methodParams.length > 0 && md.methodParams[0] == "this") md.methodParamTypes[0] = "";
		}
		if (member.kind == NodeKind.MethodDecl && (member.data as MethodDeclDataLocal).methodBody != null) bindFunctionFlow(member, (member.data as MethodDeclDataLocal).methodBody, host.outOfTree, host.flowNodes);
		if (member.kind == NodeKind.ConstructorDecl && (member.data as ConstructorDeclData).ctorBody != null) bindFunctionFlow(member, (member.data as ConstructorDeclData).ctorBody, host.outOfTree, host.flowNodes);
	}
	const savedHost = bodyCtx.instantiatingCtx;
	bodyCtx.instantiatingCtx = host;
	const savedModulePath = bodyCtx.modulePath;
	bodyCtx.modulePath = actorSym.modulePath != "" ? actorSym.modulePath : ctx.modulePath;
	const instMark = markInstanceBody(bodyCtx);
	const callerScope = openInstanceScope(bodyCtx, params, types);
	const injectedSyms: Symbol[] = [];
	for (const ct of types) injectConcreteTypeSyms(ct, bodyCtx, ctx, injectedSyms);
	const extPreCount = injectCallerExtensions(bodyCtx, ctx);
	const errBefore = bodyCtx.errors.length;
	const outerGensym = beginGensymUnit(instantiationOf(ctx));
	const instSym = callCheckActorInstance(bodyCtx, cloned, (declared: Symbol): void => {
		cacheInstance(host.typeInstCache, actorSym, declared, params, types);
	});
	instSym.instantiatedFrom = actorSym;
	instSym.instanceArgs = types;
	instSym.instanceParams = params;
	rewindTemplateGensym(instantiationOf(ctx), outerGensym);
	if (bodyCtx != ctx && bodyCtx.errors.length > errBefore && newSite != null) {
		addError(ctx, "in instantiation of '" + actorSym.name + displayTypeArgs(types) + "': " + bodyCtx.errors[errBefore].message, newSite.line, newSite.column);
		while (bodyCtx.errors.length > errBefore) bodyCtx.errors.pop();
	}
	bodyCtx.modulePath = savedModulePath;
	removeInjectedSyms(bodyCtx, injectedSyms);
	bodyCtx.table.current = callerScope;
	truncateCallerExtensions(bodyCtx, extPreCount);
	bodyCtx.instantiatingCtx = savedHost;
	releaseInstanceBody(bodyCtx, ctx, instMark);
	addPendingInstance(host, cloned);
	return instSym;
}

export function actorInstanceType(ctx: CheckerContext, sym: Symbol, args: Unowned<Type>[]): Type | null {
	const names = splitTopLevel(genericParamNamesOf(symGenericParams(sym)), ",").map((n: string): string => n.trim());
	if (args.length != names.length) return null;
	const inst = instantiateClassConstructor(sym, names, args, ctx);
	return inst != null ? inst.symbolType : null;
}

export function instantiateParentClass(parent: Type | null, ctx: CheckerContext): Symbol | null {
	const body = parent != null && parent.kind == TypeKind.Ref ? parent.typeReturn : parent;
	if (body == null || body.kind != TypeKind.GenericInstance || hasGenericParams(body)) return null;
	const cls = runtimeClassSym(body);
	if (cls == null) return null;
	const names = splitTopLevel(genericParamNamesOf(symGenericParams(cls)), ",").map((n: string): string => n.trim());
	return instantiateClassConstructor(cls, names, body.typeChildren, ctx);
}

function unwrapClassStruct(classSym: Symbol): Type {
	const t = classSym.symbolType;
	return t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
}

// Mono receiver: Ref<Struct{substituted fields}> named `mangledClass`. genClassDecl
// reads non-static fields from node.nodeType's struct (typeNames/typeChildren); a
// Ref<GenericInstance> peels to type-args not fields → an empty struct in the ctor's TU.
function instanceStruct(structBase: Type, mangledClass: string, params: Type[], types: readonly Unowned<Type>[]): Type {
	let substStruct: Type = substituteParams(structBase, params, types);
	if (substStruct == structBase) {
		const newNames: string[] = [];
		for (const n of substStruct.typeNames) newNames.push(n);
		const newChildren: Unowned<Type>[] = [];
		for (const c of substStruct.typeChildren) newChildren.push(c);
		const copy = createStruct(mangledClass, newNames, newChildren, isStructType(substStruct));
		if (substStruct.typeFlags.has(TypeFlag.HasInheritedFields)) copy.typeFlags = copy.typeFlags.incl(TypeFlag.HasInheritedFields);
		return copy;
	}
	substStruct.typeName = mangledClass;
	return substStruct;
}

function instanceCtorDecl(ctorNode: Node, classSym: Symbol, instSym: Symbol, names: string[], params: Type[], types: Unowned<Type>[], mangledClass: string, thisType: Type, ctx: CheckerContext, loc: SourceLocation, newSite: SourceLocation | null): Node {
	const ctorData = ctorNode.data as ConstructorDeclData;

	// Clone the constructor body
	const clonedBody = ctorData.ctorBody != null ? monoCloneNode(ctorData.ctorBody) : null as unknown as Node;

	const fnParams: string[] = [];
	const fnParamTypes: string[] = [];
	for (const p of ctorData.ctorParams) { fnParams.push(p); }
	for (const pt of ctorData.ctorParamTypes) { fnParamTypes.push(pt); }

	// Substitute type vars in body
	if (clonedBody != null) {
		decideParameterTypeTests(ctorData.ctorParams, ctorData.ctorParamTypes, clonedBody, names, params, types);
		replaceTypeVars(clonedBody, params, types);
	}

	// Clone constructor defaults (for default-fill at call sites)
	const fnDefaults: Node[] = [];
	if (ctorData.ctorDefaults != null) {
		for (const d of ctorData.ctorDefaults) {
			fnDefaults.push(d != null ? monoCloneNode(d) : null as unknown as Node);
		}
	}

	const clonedCtor: NodeData = { ctorParams: fnParams, ctorParamTypes: fnParamTypes, ctorBody: clonedBody, ctorDefaults: fnDefaults, ctorVisibility: ctorData.ctorVisibility, ctorParamProps: ctorData.ctorParamProps, ctorFlags: ctorData.ctorFlags };
	const ctorDeclNode = createNodeAt(NodeKind.ConstructorDecl, clonedCtor, loc);

	if (ctorNode.resolvedSym == null) throw new Error(`internal: generic constructor '${classSym.name}' has no routine symbol`);
	const formals = ctorFormalTypes(ctorNode.resolvedSym);
	if (formals == null) throw new Error(`internal: generic constructor '${classSym.name}' has no routine type`);
	const resolvedParamTypes = formals.map((t: Type): Type => substituteParams(t, params, types));
	ctorDeclNode.nodeType = createFunction(resolvedParamTypes, fnParams, null as unknown as Type);

	const host = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	const bodyCtx = pickBodyCtx(classSym.modulePath, ctx, classSym);
	const ctorSym = instSym.ctorRoutine == null
		? mintCtorRoutine(host, instSym, mangledClass, thisType, resolvedParamTypes, fnParams, ctorDeclNode, fnDefaults)
		: mintCtorBody(host, instSym, mangledClass, thisType, resolvedParamTypes, fnParams, ctorDeclNode, fnDefaults);
	ctorSym.state = SymbolState.Checked;
	ctorSym.instantiatedFrom = ctorNode.resolvedSym;
	if (ctorNode.resolvedSym != null && hasFlag(ctorNode.resolvedSym, SymbolFlag.InheritsConstructor)) setFlag(ctorSym, SymbolFlag.InheritsConstructor);
	if (hasFlag(ctorNode.resolvedSym, SymbolFlag.Inline)) {
		setFlag(ctorSym, SymbolFlag.Inline);
		ctorSym.symbolType.callConv = CallingConvention.CcInline;
		ctorDeclNode.nodeType.callConv = CallingConvention.CcInline;
	}
	if (hasFlag(ctorNode.resolvedSym, SymbolFlag.NoInline)) setFlag(ctorSym, SymbolFlag.NoInline);
	ctorSym.instanceArgs = types;
	ctorSym.instanceParams = params;

	// Re-check constructor body with concrete types in the class's DEFINING module ctx
	// (from the module context registry). This resolves private module-level symbols
	// referenced by the body — e.g. `let cap = INITIAL_CAPACITY;` in `HashSet.constructor`.
	// Fallback chain: registry → preludeCtx → caller's ctx. Inject concrete type symbols so user types in type
	// args (e.g. Item in `new HashSet<Item>(...)`) are visible during resolveAnnotation.
	if (clonedBody != null) {
		const savedHost = bodyCtx.instantiatingCtx;
		bodyCtx.instantiatingCtx = host;
		const savedModulePath = bodyCtx.modulePath;
		bodyCtx.modulePath = classSym.modulePath != "" ? classSym.modulePath : ctx.modulePath;
		clearCheckerState(clonedBody);
		bindFunctionFlow(clonedBody, clonedBody, ctx.outOfTree, ctx.flowNodes);
		const instMark = markInstanceBody(bodyCtx);
		const callerScope = openInstanceScope(bodyCtx, params, types);
		bodyCtx.table.current.privateAccess = classSym;
		// Inject concrete type symbols (parity with instantiateGenericFunction).
		const injectedSyms: Symbol[] = [];
		for (const ct of types) {
			injectConcreteTypeSyms(ct, bodyCtx, ctx, injectedSyms);
		}
		const extPreCount = injectCallerExtensions(bodyCtx, ctx);
		// Replicate checkPass.ms:264-284: prepend `this` with concrete class type
		const ctorParams: string[] = ["this"];
		for (const p of fnParams) { ctorParams.push(p); }
		const errBefore = bodyCtx.errors.length;
		const outerGensym = beginGensymUnit(instantiationOf(ctx));
		ctorDeclNode.paramSyms = callCheckFunctionBody(bodyCtx, ctorSym, ctorParams, clonedBody, null);
		rewindTemplateGensym(instantiationOf(ctx), outerGensym);
		checkRoutineBorrows(bodyCtx, ctorDeclNode);
		checkMovesIn(bodyCtx, ctorDeclNode);
		listMovePaths(bodyCtx, ctorDeclNode, classSym.modulePath);
		if (newSite != null && bodyCtx != ctx && bodyCtx.errors.length > errBefore) {
			addError(ctx, "in instantiation of '" + classSym.name + displayTypeArgs(types) + "': " + bodyCtx.errors[errBefore].message, newSite.line, newSite.column);
			while (bodyCtx.errors.length > errBefore) bodyCtx.errors.pop();
		}
		bodyCtx.modulePath = savedModulePath;
		bodyCtx.instantiatingCtx = savedHost;
		removeInjectedSyms(bodyCtx, injectedSyms);
		bodyCtx.table.current = callerScope;
		truncateCallerExtensions(bodyCtx, extPreCount);
		releaseInstanceBody(bodyCtx, ctx, instMark);
	}

	return ctorDeclNode;
}

// A call that picks a constructor signature runs the implementation checked with the signature's
// parameter types, as an overloaded routine runs its own body: a `typeof` or `instanceof` test the
// signature decides keeps one branch, and an argument the signature types narrower than the
// implementation's union is passed as itself. A body the narrower types do not check falls back to
// the implementation. The class's module mints every variant, in signature order, when it finishes
// checking the class; a call reads the slot, and one that arrives earlier (a use before the class
// in its module, a module of an import cycle) asks the home to mint them all first.
export function signatureCtorRoutine(ctx: CheckerContext, owner: Symbol, sig: Symbol): Symbol {
	if (signatureRoutine(sig) == null) mintCtorVariants(ctx, owner);
	const routine = signatureRoutine(sig);
	if (routine == null) throw new Error(`internal: constructor signature ${sig.overloadIdx} of '${owner.name}' has no routine after its module minted the variants`);
	return routine;
}

export function mintCtorVariants(ctx: CheckerContext, owner: Symbol): void {
	const impl = ctorRoutineOf(owner);
	if (impl == null || !ctorSignaturesOf(impl).some((sig: Symbol): boolean => signatureRoutine(sig) == null)) return;
	const home = homeCtxOf(ctx, owner);
	const savedHost = home.instantiatingCtx;
	home.instantiatingCtx = null as unknown as CheckerContext;
	for (const sig of ctorSignaturesOf(impl)) {
		if (signatureRoutine(sig) != null) continue;
		linkSignatureRoutine(ctorTablesOf(home), sig, impl);
		ctorVariant(home, owner, impl, sig);
	}
	home.instantiatingCtx = savedHost;
}

function homeCtxOf(ctx: CheckerContext, owner: Symbol): CheckerContext {
	const home = pickBodyCtx(owner.modulePath, ctx, owner);
	if (home.modulePath != owner.modulePath) throw new Error(`internal: the module '${owner.modulePath}' of class '${owner.name}' has no checker context to mint its constructor variants in`);
	return home;
}

function ctorVariant(ctx: CheckerContext, owner: Symbol, impl: Symbol, sig: Symbol): Symbol | null {
	const implNode = impl.declNode;
	if (implNode == null || implNode.kind != NodeKind.ConstructorDecl || symGenericParams(owner) != "") return null;
	const implData = implNode.data as ConstructorDeclData;
	const declared = ctorFormalTypes(impl);
	const picked = ctorFormalTypes(sig);
	if (implData.ctorBody == null || declared == null || picked == null || picked.length > declared.length) return null;
	const formals: Type[] = [];
	let narrowed = false;
	for (let i = 0; i < declared.length; i += 1) {
		const t = i < picked.length ? picked[i] : declared[i];
		if (t != declared[i] && peelTransparentInstance(declared[i]).kind == TypeKind.Union && !sameType(t, declared[i])) narrowed = true;
		formals.push(t);
	}
	if (!narrowed) return null;
	const params = implData.ctorParams.slice(0);
	const body = monoCloneNode(implData.ctorBody);
	dropFilledDefaults(body);
	decideSignatureTypeTests(params, declared, formals, body);
	const data: NodeData = { ctorParams: params, ctorParamTypes: implData.ctorParamTypes.slice(0), ctorBody: body, ctorDefaults: [], ctorVisibility: implData.ctorVisibility, ctorParamProps: implData.ctorParamProps, ctorFlags: implData.ctorFlags };
	const declNode = createNodeAt(NodeKind.ConstructorDecl, data, implNode.location);
	declNode.paramLocations = implNode.paramLocations;
	declNode.nodeType = createFunction(formals, params, voidType());
	const thisType = impl.symbolType.typeChildren[0];
	ctx.outOfTree.push(declNode);
	const routine = mintCtorVariant(ctx, owner, thisType, formals, params, declNode);
	routine.state = SymbolState.Checked;
	routine.symFlags = impl.symFlags;
	routine.symbolType.callConv = impl.symbolType.callConv;
	declNode.nodeType.callConv = impl.symbolType.callConv;
	clearCheckerState(body);
	bindFunctionFlow(body, body, ctx.outOfTree, ctx.flowNodes);
	const callerScope = openInstanceScope(ctx, [], []);
	ctx.table.current.privateAccess = owner;
	const errBefore = ctx.errors.length;
	const outerGensym = beginGensymUnit(instantiationOf(ctx));
	declNode.paramSyms = callCheckFunctionBody(ctx, routine, ["this"].concat(params), body, null);
	rewindTemplateGensym(instantiationOf(ctx), outerGensym);
	const checked = ctx.errors.length == errBefore;
	if (checked) {
		checkRoutineBorrows(ctx, declNode);
		checkMovesIn(ctx, declNode);
		listMovePaths(ctx, declNode, owner.modulePath);
	}
	const clean = ctx.errors.length == errBefore;
	while (ctx.errors.length > errBefore) ctx.errors.pop();
	ctx.table.current = callerScope;
	if (!clean) return null;
	linkSignatureRoutine(ctorTablesOf(ctx), sig, routine);
	return routine;
}

function dropFilledDefaults(node: Node): void {
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		d.arguments = d.arguments.filter((a: Node): boolean => !a.flags.has(NodeFlag.FilledDefault));
	} else if (node.kind == NodeKind.NewExpr) {
		const d = node.data as NewExprData;
		d.newArguments = d.newArguments.filter((a: Node): boolean => !a.flags.has(NodeFlag.FilledDefault));
	}
	forEachChild(node, (child: Node): void => { dropFilledDefaults(child); });
}


test "an instantiation past the depth limit is an error naming the generic" {
	const ctx = createContext();
	ctx.genericInstDepth = 51;
	const sym = makeSymbol("nest", SymbolKind.Function, voidType(), false);
	const inst = instantiateGenericFunction(sym, [createGenericParam("T")], [voidType()], ctx, makeLoc(4, 17));
	assert inst == null;
	assert ctx.errors.length == 1;
	assert ctx.errors[0].message.indexOf("generic instantiation too nested: instantiating 'nest'") >= 0;
	assert ctx.errors[0].line == 4;
}

test "an instantiation at the depth limit is still attempted" {
	const ctx = createContext();
	ctx.genericInstDepth = 50;
	const sym = makeSymbol("nest", SymbolKind.Function, voidType(), false);
	instantiateGenericFunction(sym, [createGenericParam("T")], [voidType()], ctx, makeLoc(4, 17));
	assert ctx.errors.length == 0;
	assert ctx.genericInstDepth == 50;
}

function callerDeclaring(name: string, t: Type): CheckerContext {
	const ctx = createContext();
	const sym = makeSymbol(name, SymbolKind.Enum, t, false);
	sym.nameId = getIdentId(ctx.table.identCache, name);
	addSymbolToScope(ctx.table.current, sym);
	return ctx;
}

test "a struct type argument makes its enum field type visible in the instance body" {
	const color = createEnum("Color", ["Red", "Blue"], [0, 1]);
	const caller = callerDeclaring("Color", color);
	const body = createContext();
	assert lookupSymbol(body.table, "Color") == null;
	const injected: Symbol[] = [];
	injectConcreteTypeSyms(createStruct("Pixel", ["c", "x"], [color, int32Type()], true), body, caller, injected);
	assert lookupSymbol(body.table, "Color") != null;
	removeInjectedSyms(body, injected);
	assert lookupSymbol(body.table, "Color") == null;
}

test "a class type argument makes the enum of a member type one struct deeper visible" {
	const kind = createEnum("EvKind", ["Click", "Key"], [0, 1]);
	const caller = callerDeclaring("EvKind", kind);
	const body = createContext();
	const click = createStruct("ClickEv", ["kind", "x"], [createEnumLiteral(kind, "Click"), int32Type()], true);
	const injected: Symbol[] = [];
	injectConcreteTypeSyms(createRef(createStruct("Holder", ["ev"], [click], false)), body, caller, injected);
	assert lookupSymbol(body.table, "EvKind") != null;
	assert lookupSymbol(body.table, "ClickEv") != null;
}
