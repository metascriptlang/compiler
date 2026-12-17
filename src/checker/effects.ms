// Effects are read from checked bodies, and a callee later in the module is not
// checked yet where its caller is: queue a check with deferEffectCheck.

import { stdModuleName } from "../module/tiers";
import { InstantiationState } from "./instantiationState";
import { stmtsOf, membersOf } from "./unitsInCheck";
import { recordImportShapeRead, recordVerdictRead } from "./bodyReads";
import { ActorDeclData, ArrayAccessData, CallingConvention, ArrayLiteralData, ArrayPatternData, ArrowFunctionData, AwaitExprData, BinaryExprData, CallExprData, ConditionalExprData, HiddenDerefData, HiddenStdConvData, ConstructorDeclData, DecoratedDeclData, DestructuringDeclData, ExportDeclData, ForOfStmtData, FunctionDeclData, FunctionExprData, IdentifierData, MatchCaseData, MatchExprData, MemberExprData, MethodDeclData, MoveExprData, NewExprData, Node, NodeFlag, NodeKind, NumberLiteralData, ObjectLiteralData, ObjectPatternData, ObjectPatternPropData, PropertyDeclData, ReturnStmtData, SpreadExprData, Symbol, SymbolKind, Type, TryCatchStmtData, TryExprData, TypeAssertionData, TypeKind, UpdateExprData, VariableDeclData, BuiltinKind } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { isRoutineNode } from "../ast/shape";
import { CheckerContext, DispatchRegistry, DispMethodEntry, LIFECYCLE_HOOK_NAMES, stdPathOf, addError, hasErrors, isGenericFn, dispatchEntryFor, dispatchOverridesFor, extReceiverSym, findAllExtensionsByName, nominalTypeSym } from "./context";
import { isAsyncFunctionNode, isSpawnCall } from "./freestanding";
import { RoutineFlag, ScopeKind, SymbolFlag, SymbolTable, findOverloadImpl, hasFlag, forgetImmutableModuleConst, isFlaggedImmutableModuleConst, lookupSymbol, markImmutableModuleConst, overloadWinner, parentClassSymOf, routineFlagSet, setFlag } from "./symbol";
import { brandBase, declaredFieldType, functionSlotOf, hasGenericParams, isAtomicRef, isImmortalConstType, isNumeric, widenNumberLiteralType, isPrimitiveKind, isReadonlyArray, isReadonlyView, isSendableFunction, isValueOnlyType, typeCarriesRef, typeNameOf, unwrapRefNullUnion } from "./types";
import { constBindingInitializer } from "./constFold";
import { isScalarPrimitive } from "./fit";
import { isFrozenByConst } from "./assignable";
import { ctorRoutineOf } from "./ctorRoutine";
import { lookupModuleProgram, takeInstanceHookChecks } from "./instantiate";
import { EffectCause, EffectTable, EffectsState, HeldSlot, LentUse, WalkCaches, emptyTable, emptyWalkCaches } from "./effectsState";
export { EffectCause, LentUse } from "./effectsState";
import { ModuleGraph, addModule, createModule, createModuleGraph } from "../module/graph";
import { recordBodyRead } from "./bodyReads";
import { flowTally } from "../compiler/flows";
import { noteCalleeSinkFormals, lowerReadsOn, recordLowerRead, lowerSymKey } from "../compiler/transam/lowerReads";

export enum Effect {
	SideEffect,
	SpawnUnsafe,
	ActorReach,
	Suspends,
	StoresBorrowed,
	StartsTask,
	RunsElsewhere,
	Throws,
	RunsJs,
}

enum BorrowKind {
	ModuleConst,
	View,
	Unfollowed,
}

interface BorrowSource {
	kind: BorrowKind;
	sym: Symbol | null;
}

function borrowText(b: BorrowSource): string {
	return match (b.kind) {
		BorrowKind.ModuleConst => "the module const '" + b.sym!.name + "'",
		BorrowKind.View => "the view '" + b.sym!.name + "'",
		BorrowKind.Unfollowed => UNFOLLOWED,
	};
}

export interface EffectWalk {
	registry: DispatchRegistry;
	state: EffectsState;
	instantiation: InstantiationState;
	stdPath: string;
}

// The state lives with the compile that instantiates: an instance body checked in its declaring module's context
// still judges, defers and caches for the module whose check asked for it.
export function effectWalk(ctx: CheckerContext): EffectWalk {
	const host = ctx.instantiatingCtx != null ? ctx.instantiatingCtx : ctx;
	return { registry: ctx.dispatchRegistry, state: host.dispatchRegistry.effects, instantiation: host.instantiation, stdPath: stdPathOf(ctx) };
}

export function graphEffectWalk(graph: ModuleGraph, stdPath: string): EffectWalk {
	return { registry: graph.dispatchRegistry, state: graph.dispatchRegistry.effects, instantiation: graph.dispatchRegistry.instantiation, stdPath };
}

export function installResultReach(ctx: CheckerContext, reach: ((value: Node) => EffectCause | null) | null): void {
	effectWalk(ctx).state.resultReach = reach;
}

export function installJsOnly(registry: DispatchRegistry, isJsOnly: ((decl: Node) => boolean) | null): void {
	registry.effects.jsOnlyDecl = isJsOnly;
}

function isJsOnly(fx: EffectWalk, sym: Symbol | null): boolean {
	if (fx.state.jsOnlyDecl == null || sym == null || sym.declNode == null) return false;
	return fx.state.jsOnlyDecl!(sym.declNode!) || fx.state.jsOnlyDecl!(unpackDecl(sym.declNode)!);
}

function jsObjectUse(fx: EffectWalk, t: Type | null): boolean {
	if (t == null) return false;
	return isJsOnly(fx, nominalTypeSym(t));
}

function jsLeaf(fx: EffectWalk, node: Node, sym: Symbol | null): EffectCause | null {
	if (isJsOnly(fx, sym)) return cause(node, "uses the JS-only '" + sym!.name + "'");
	if (node.kind == NodeKind.MemberExpr && jsObjectUse(fx, (node.data as MemberExprData).object.nodeType)) return cause(node, "uses a JS object");
	if (node.kind == NodeKind.CallExpr) {
		const recv = receiverOf(node);
		if (recv != null && jsObjectUse(fx, recv.nodeType)) return cause(node, "calls a method of a JS object");
	}
	return null;
}

export function runsJs(ctx: CheckerContext, sym: Symbol): EffectCause | null {
	const fx = effectWalk(ctx);
	const outer = fx.state.hookRegistry;
	fx.state.hookRegistry = ctx.extensionRegistry;
	const c = routineEffect(fx, sym, Effect.RunsJs);
	fx.state.hookRegistry = outer;
	return c;
}

export function installLentUse(ctx: CheckerContext, use: ((method: Node, param: int32) => LentUse | null) | null): void {
	effectWalk(ctx).state.lentUse = use;
}

export function receiverLentUse(ctx: CheckerContext, method: Node, param: int32): LentUse | null {
	const fx = effectWalk(ctx);
	return fx.state.lentUse != null ? fx.state.lentUse(method, param) : null;
}

export function noteSourceCut(ctx: CheckerContext): void {
	const fx = effectWalk(ctx);
	fx.state.sourceCuts += 1;
}

function reachedResult(fx: EffectWalk, value: Node): EffectCause | null {
	return fx.state.resultReach != null ? fx.state.resultReach(value) : null;
}
const UNFOLLOWED = "a value the checker cannot follow";
const TASK_DROP_HOOKS: readonly string[] = ["onDestroy", "onCopy", "onClone"];
const NO_THROW_HOOKS: readonly string[] = ["onDestroy", "onTrace"];
const BUILTINS_WRITING_NOTHING: readonly BuiltinKind[] = [BuiltinKind.PtrBits, BuiltinKind.Float64Bits, BuiltinKind.Float64FromBits, BuiltinKind.HiXorLo, BuiltinKind.MapFatal, BuiltinKind.LoadLE64, BuiltinKind.LoadLE32, BuiltinKind.AsBytes, BuiltinKind.ResultOk, BuiltinKind.ResultErr, BuiltinKind.Swap, BuiltinKind.PromiseResolve];

function tableFor(fx: EffectWalk, e: Effect): EffectTable {
	return match (e) {
		Effect.SideEffect => fx.state.sideTable,
		Effect.SpawnUnsafe => fx.state.spawnTable,
		Effect.ActorReach => fx.state.actorReachTable,
		Effect.RunsElsewhere => fx.state.elsewhereTable,
		Effect.Suspends => fx.state.suspendTable,
		Effect.StoresBorrowed => fx.state.sharedConstTable,
		Effect.StartsTask => fx.state.startTable,
		Effect.Throws => fx.state.throwTable,
		Effect.RunsJs => fx.state.runsJsTable,
	};
}

export function effectsCheckedModules(registry: DispatchRegistry): string[] {
	const paths: string[] = [];
	for (const path of registry.effects.checkedModules) paths.push(path);
	return paths;
}

export function noteEffectsChecked(registry: DispatchRegistry, path: string): void {
	registry.effects.checkedModules.add(path);
}

export function effectsAtRestAfter(graph: ModuleGraph): boolean {
	const fx = graphEffectWalk(graph, "");
	return fx.state.deferred.length == 0 && fx.state.hookRegistry == null && fx.state.moduleGraph == graph && !fx.state.uncheckedBodiesReported;
}

export function restoreEffectsAfterPrelude(paths: string[], graph: ModuleGraph): void {
	const fx = graphEffectWalk(graph, "");
	for (const path of paths) fx.state.checkedModules.add(path);
	fx.state.moduleGraph = graph;
	fx.state.uncheckedBodiesReported = false;
}

export function deferEffectCheck(ctx: CheckerContext, site: Node, rule: string, check: (ctx: CheckerContext) => void): void {
	const fx = effectWalk(ctx);
	for (const d of fx.state.deferred) {
		if (d.site == site && d.rule == rule) return;
	}
	fx.state.deferred.push({ site, rule, check });
}

function judgeReadonlyModuleConsts(fx: EffectWalk, program: Node): void {
	for (const stmt of stmtsOf(program)) {
		let n: Node | null = stmt;
		if (n != null && n.kind == NodeKind.DecoratedDecl) n = (n.data as DecoratedDeclData).decoratedNode;
		if (n != null && n.kind == NodeKind.ExportDecl) n = (n.data as ExportDeclData).exportedDecl;
		if (n == null || n.kind != NodeKind.VariableDecl || n.resolvedSym == null) continue;
		if (isReadonlyView(n.resolvedSym.symbolType) || immortalConstShape(n.resolvedSym.symbolType)) isImmutableModuleConst(fx, n.resolvedSym);
	}
}

export interface CheckedModuleUnit {
	path: string;
	program: Node;
	ctx: CheckerContext | null;
}

export type ConstVerdictFrame = (u: CheckedModuleUnit, judge: () => string, keep: boolean) => void;

export function judgeGraphModuleConsts(graph: ModuleGraph, stdPath: string, units: CheckedModuleUnit[], frame: ConstVerdictFrame | null = null): void {
	const fx = graphEffectWalk(graph, stdPath);
	fx.state.moduleGraph = graph;
	fx.state.hookRegistry = null;
	fx.state.uncheckedBodiesReported = false;
	for (const u of units) {
		if (u.ctx != null && hasErrors(u.ctx!)) fx.state.uncheckedBodiesReported = true;
	}
	for (const u of units) {
		if (frame == null) judgeModuleConsts(fx, u);
		else frame!(u, (): string => judgeModuleConstsAgain(fx, u), !fx.state.uncheckedBodiesReported);
	}
	forgetModuleWalks(fx);
	fx.state.uncheckedBodiesReported = false;
}

function judgeModuleConsts(fx: EffectWalk, u: CheckedModuleUnit): void {
	for (const sym of moduleConstsOf(u)) judgeModuleConst(fx, sym);
}

function judgeModuleConst(fx: EffectWalk, sym: Symbol): void {
	flowTally(isFlaggedImmutableModuleConst(sym) ? "consts.flagged" : "consts.judged", 1);
	isImmutableModuleConst(fx, sym);
}

function moduleBindingsOf(ctx: CheckerContext, decl: Node): Symbol[] {
	const out: Symbol[] = [];
	for (const scope of ctx.table.allScopes) {
		if (scope.scopeKind != ScopeKind.Module && scope.scopeKind != ScopeKind.Global) continue;
		for (const sym of scope.symbols.values()) {
			if (sym.modulePath == ctx.modulePath && sym.declNode == decl) out.push(sym);
		}
	}
	return out;
}

function judgeModuleConstsAgain(fx: EffectWalk, u: CheckedModuleUnit): string {
	forgetModuleWalks(fx);
	const consts = moduleConstsOf(u);
	for (const sym of consts) forgetImmutableModuleConst(sym);
	for (const sym of consts) judgeModuleConst(fx, sym);
	const immutable: string[] = [];
	for (const sym of consts) {
		if (isFlaggedImmutableModuleConst(sym)) immutable.push(sym.name);
	}
	return immutable.join(",");
}

function moduleConstsOf(u: CheckedModuleUnit): Symbol[] {
	const consts: Symbol[] = [];
	for (const stmt of stmtsOf(u.program)) {
		let n: Node | null = stmt;
		if (n != null && n.kind == NodeKind.DecoratedDecl) n = (n.data as DecoratedDeclData).decoratedNode;
		if (n != null && n.kind == NodeKind.ExportDecl) n = (n.data as ExportDeclData).exportedDecl;
		if (n == null) continue;
		if (n.kind == NodeKind.VariableDecl && n.resolvedSym != null) consts.push(n.resolvedSym!);
		if (n.kind == NodeKind.DestructuringDecl && u.ctx != null) {
			for (const sym of moduleBindingsOf(u.ctx!, n)) consts.push(sym);
		}
	}
	return consts;
}

export function judgedImmutableModuleConst(sym: Symbol): boolean {
	recordVerdictRead(sym.modulePath);
	const immutable = isFlaggedImmutableModuleConst(sym);
	if (lowerReadsOn()) recordLowerRead("", "constVerdict", lowerSymKey(sym), immutable ? "1" : "0");
	return immutable;
}

export function immutableModuleConsts(u: CheckedModuleUnit): Symbol[] {
	return moduleConstsOf(u).filter((sym: Symbol): boolean => isFlaggedImmutableModuleConst(sym));
}

export function moduleConstVerdicts(u: CheckedModuleUnit, into: HashMap<string, string>): void {
	for (const sym of moduleConstsOf(u)) into.set(lowerSymKey(sym), isFlaggedImmutableModuleConst(sym) ? "1" : "0");
}

export function runDeferredEffectChecks(ctx: CheckerContext, program: Node): void {
	const fx = effectWalk(ctx);
	const checks = fx.state.deferred;
	fx.state.deferred = [];
	fx.state.hookRegistry = ctx.extensionRegistry;
	fx.state.moduleGraph = ctx.moduleGraph;
	fx.state.checkedModules.add(ctx.modulePath);
	fx.state.uncheckedBodiesReported = hasErrors(ctx);
	fx.state.unitModule = ctx.modulePath;
	for (const d of checks) d.check(ctx);
	judgeReadonlyModuleConsts(fx, program);
	fx.state.hookRegistry = null;
	checkHookEffects(fx, ctx);
	forgetModuleWalks(fx);
}

export function bodiesChecked(ctx: CheckerContext, path: string): boolean {
	const fx = effectWalk(ctx);
	return fx.state.checkedModules.has(path);
}

export function judgeEffectsAs(ctx: CheckerContext, judge: () => void): void {
	const fx = effectWalk(ctx);
	const unchecked = fx.state.uncheckedBodiesReported;
	const outerModule = fx.state.unitModule;
	fx.state.uncheckedBodiesReported = unchecked || hasErrors(ctx);
	fx.state.unitModule = ctx.modulePath;
	try {
		judge();
	} finally {
		fx.state.uncheckedBodiesReported = unchecked;
		fx.state.unitModule = outerModule;
	}
}

export function deferredEffectMark(ctx: CheckerContext): int32 {
	const fx = effectWalk(ctx);
	return fx.state.deferred.length as int32;
}

export function settleDeferredChecksSince(ctx: CheckerContext, mark: int32): void {
	const fx = effectWalk(ctx);
	if (mark > fx.state.deferred.length) throw new Error(`internal: deferred effect mark ${mark} is past the ${fx.state.deferred.length} checks queued`);
	const own = fx.state.deferred.slice(mark);
	fx.state.deferred = fx.state.deferred.slice(0, mark);
	const hooks = fx.state.hookRegistry;
	const graph = fx.state.moduleGraph;
	const unchecked = fx.state.uncheckedBodiesReported;
	const outerModule = fx.state.unitModule;
	fx.state.hookRegistry = ctx.extensionRegistry;
	fx.state.moduleGraph = ctx.moduleGraph;
	fx.state.uncheckedBodiesReported = hasErrors(ctx);
	fx.state.unitModule = ctx.modulePath;
	try {
		for (const d of own) d.check(ctx);
	} finally {
		fx.state.hookRegistry = hooks;
		fx.state.moduleGraph = graph;
		fx.state.uncheckedBodiesReported = unchecked;
		fx.state.unitModule = outerModule;
	}
}

function forgetModuleWalks(fx: EffectWalk): void {
	swapWalkCaches(fx, emptyWalkCaches());
	fx.state.cycles = new HashMap<string, string[]>();
	fx.state.freshConsts = new HashMap<Symbol, boolean>();
	fx.state.pidConsts = new HashMap<Symbol, boolean>();
	fx.state.initWalks = new HashMap<string, WalkCaches>();
	fx.state.loadPositions = new HashMap<string, int32>();
}

function swapWalkCaches(fx: EffectWalk, next: WalkCaches): WalkCaches {
	const held: WalkCaches = {
		tables: [fx.state.sideTable, fx.state.spawnTable, fx.state.actorReachTable, fx.state.elsewhereTable, fx.state.suspendTable, fx.state.sharedConstTable, fx.state.startTable, fx.state.throwTable, fx.state.runsJsTable],
		startsByModule: fx.state.startsByModule,
		heldCalled: fx.state.heldCalled,
		heldQuiet: fx.state.heldQuiet,
		heldOpen: fx.state.heldOpen,
		paramStoreTables: fx.state.paramStoreTables,
		paramForeignTables: fx.state.paramForeignTables,
		forOfSources: fx.state.forOfSources,
		assignedSources: fx.state.assignedSources,
		heldSources: fx.state.heldSources,
		fieldSources: fx.state.fieldSources,
		flowScanned: fx.state.flowScanned,
		resultSourceFound: fx.state.resultSourceFound,
		resultSourceNone: fx.state.resultSourceNone,
		sourceCuts: fx.state.sourceCuts,
		returnedByBody: fx.state.returnedByBody,
	};
	fx.state.sideTable = next.tables[0];
	fx.state.spawnTable = next.tables[1];
	fx.state.actorReachTable = next.tables[2];
	fx.state.elsewhereTable = next.tables[3];
	fx.state.suspendTable = next.tables[4];
	fx.state.sharedConstTable = next.tables[5];
	fx.state.startTable = next.tables[6];
	fx.state.throwTable = next.tables[7];
	fx.state.runsJsTable = next.tables[8];
	fx.state.startsByModule = next.startsByModule;
	fx.state.heldCalled = next.heldCalled;
	fx.state.heldQuiet = next.heldQuiet;
	fx.state.heldOpen = next.heldOpen;
	fx.state.paramStoreTables = next.paramStoreTables;
	fx.state.paramForeignTables = next.paramForeignTables;
	fx.state.forOfSources = next.forOfSources;
	fx.state.assignedSources = next.assignedSources;
	fx.state.heldSources = next.heldSources;
	fx.state.fieldSources = next.fieldSources;
	fx.state.flowScanned = next.flowScanned;
	fx.state.resultSourceFound = next.resultSourceFound;
	fx.state.resultSourceNone = next.resultSourceNone;
	fx.state.sourceCuts = next.sourceCuts;
	fx.state.returnedByBody = next.returnedByBody;
	return held;
}

function atModuleInit(fx: EffectWalk, modulePath: string, judge: () => boolean): boolean {
	if (fx.state.initHorizon == modulePath) return judge();
	const outerHorizon = fx.state.initHorizon;
	const outerOpen = fx.state.assumedOpen;
	const outer = swapWalkCaches(fx, fx.state.initWalks.get(modulePath) ?? emptyWalkCaches());
	fx.state.initHorizon = modulePath;
	fx.state.assumedOpen = false;
	try {
		return judge();
	} finally {
		fx.state.initWalks.set(modulePath, swapWalkCaches(fx, outer));
		fx.state.initHorizon = outerHorizon;
		fx.state.assumedOpen = outerOpen;
	}
}

function overridesSeen(fx: EffectWalk, classSym: Symbol, methodName: string): DispMethodEntry[] {
	const all = dispatchOverridesFor(fx.registry, classSym, methodName);
	if (fx.state.initHorizon == "") return all;
	return all.filter((o: DispMethodEntry): boolean => initialisedBy(fx, o.classSym.modulePath, fx.state.initHorizon));
}

function initialisedBy(fx: EffectWalk, path: string, horizon: string): boolean {
	if (path == horizon || fx.state.moduleGraph == null) return true;
	recordImportShapeRead();
	const at = loadPosition(fx, path);
	const by = loadPosition(fx, horizon);
	if (at < 0 || by < 0) return true;
	return at <= by || importCycleOf(fx, fx.state.moduleGraph!, horizon).includes(path);
}

function loadPosition(fx: EffectWalk, path: string): int32 {
	if (fx.state.loadPositions.size == 0) {
		const order = fx.state.moduleGraph!.loadOrder;
		for (let i = 0; i < order.length; i += 1) fx.state.loadPositions.set(order[i], i as int32);
	}
	return fx.state.loadPositions.get(path) ?? -1;
}

function isUncheckedGeneric(sym: Symbol): boolean {
	const decl = unpackDecl(sym.declNode);
	return decl != null && decl.kind == NodeKind.FunctionDecl && isGenericFn((decl.data as FunctionDeclData).fnFlags);
}

function checkHookEffects(fx: EffectWalk, ctx: CheckerContext): void {
	const registry = ctx.extensionRegistry;
	if (registry == null) return;
	for (const hook of LIFECYCLE_HOOK_NAMES) {
		for (const m of findAllExtensionsByName(registry, hook)) {
			if (m.isStatic || m.sym == null || m.sym!.modulePath != ctx.modulePath || isUncheckedGeneric(m.sym!)) continue;
			const owner = extReceiverSym(m);
			const at = m.sym!.declNode != null ? m.sym!.declNode!.location : null;
			if (at == null) throw new Error(`internal: lifecycle hook '${hook}' has no declaration`);
			checkHook(fx, ctx, m.sym!, hook, owner != null ? owner.name : "", at.line, at.column);
		}
	}
	for (const inst of takeInstanceHookChecks(fx.instantiation)) {
		if (isUncheckedGeneric(inst.generic) || hookFault(fx, inst.generic, inst.hook) == null) checkHook(fx, ctx, inst.sym, inst.hook, inst.ownerName, inst.at.line, inst.at.column);
	}
}

function checkHook(fx: EffectWalk, ctx: CheckerContext, sym: Symbol, hook: string, ownerName: string, line: int32, column: int32): void {
	const fault = hookFault(fx, sym, hook);
	if (fault == null) return;
	const of = ownerName != "" ? " of '" + ownerName + "'" : "";
	addError(ctx, "lifecycle hook '" + hook + "'" + of + " must not " + fault, line, column);
}

function hookFault(fx: EffectWalk, sym: Symbol, hook: string): string | null {
	const c = routineEffect(fx, sym, Effect.Suspends);
	if (c != null) return "spawn, await or call a function value, but it " + c.text;
	const t = NO_THROW_HOOKS.includes(hook) ? routineEffect(fx, sym, Effect.Throws) : null;
	return t != null ? "throw, but it " + t.text : null;
}

export function checkActorHookEffects(ctx: CheckerContext, hook: Node, hookName: string, actorName: string): void {
	deferEffectCheck(ctx, hook, "actorHook", (ctx: CheckerContext): void => {
		const c = walkRoutine(effectWalk(ctx), hook, Effect.Suspends);
		if (c == null) return;
		addError(ctx, "lifecycle hook '" + hookName + "' of '" + actorName + "' must not spawn, await or call a function value, but it " + c.text, hook.location.line, hook.location.column);
	});
}

export function cause(site: Node, what: string): EffectCause {
	return { site, text: what + " at " + site.location.line + ":" + site.location.column };
}

export function routineBody(decl: Node | null): Node | null {
	if (decl == null) return null;
	return match (decl.kind) {
		NodeKind.FunctionDecl => (decl.data as FunctionDeclData).fnBody,
		NodeKind.MethodDecl => declaredExtern((decl.data as MethodDeclData).methodFlags) ? null : (decl.data as MethodDeclData).methodBody,
		NodeKind.ConstructorDecl => (decl.data as ConstructorDeclData).ctorBody,
		NodeKind.ArrowFunction => (decl.data as ArrowFunctionData).arrowBody,
		NodeKind.FunctionExpr => (decl.data as FunctionExprData).funcExprBody,
		_ => null,
	};
}

function declaredExtern(flags: string): boolean {
	return routineFlagSet(flags).has(RoutineFlag.Extern);
}

function routineResult(decl: Node): Type | null {
	const t = decl.resolvedSym != null && decl.resolvedSym!.symbolType != null ? decl.resolvedSym!.symbolType : decl.nodeType;
	return t != null && t.kind == TypeKind.Function ? t.typeReturn : null;
}

function expressionResultStore(fx: EffectWalk, decl: Node): EffectCause | null {
	if (decl.kind != NodeKind.ArrowFunction) return null;
	const body = (decl.data as ArrowFunctionData).arrowBody;
	return body.kind == NodeKind.BlockStmt ? null : resultStoreOf(fx, body);
}

function resultStoreOf(fx: EffectWalk, value: Node | null): EffectCause | null {
	if (value == null || fx.state.ownResult == null || returnsView(fx.state.ownResult) || holdsNoCount(fx.state.ownResult) || fx.state.ownResult!.kind == TypeKind.Lent) return null;
	const what = storedBorrow(fx, borrowedOf(fx, value));
	return what != null && what.kind == BorrowKind.ModuleConst ? storeCause(value, what, "into the owned result it returns") : null;
}

function routineParams(decl: Node): string[] {
	return match (decl.kind) {
		NodeKind.FunctionDecl => (decl.data as FunctionDeclData).params,
		NodeKind.MethodDecl => (decl.data as MethodDeclData).methodParams,
		NodeKind.ConstructorDecl => (decl.data as ConstructorDeclData).ctorParams,
		NodeKind.ArrowFunction => (decl.data as ArrowFunctionData).arrowParams,
		NodeKind.FunctionExpr => (decl.data as FunctionExprData).funcExprParams,
		_ => [],
	};
}

function walkRoutine(fx: EffectWalk, decl: Node | null, e: Effect, views: string[] = [], shared: boolean = false): EffectCause | null {
	if (decl == null) return null;
	const outer = fx.state.ownParams;
	const outerAsync = fx.state.inAsync;
	const outerSyms = fx.state.viewSyms;
	const outerParams = fx.state.viewParams;
	const outerShared = fx.state.sharedParams;
	const outerResult = fx.state.ownResult;
	const outerEnclosing = fx.state.enclosingParams;
	const outerRoot = fx.state.unitRoot;
	const outerConstruction = fx.state.ownThis;
	const outerModule = fx.state.unitModule;
	fx.state.enclosingParams = [];
	fx.state.unitRoot = decl;
	if (decl.resolvedSym != null) fx.state.unitModule = decl.resolvedSym.modulePath;
	fx.state.ownThis = decl.kind == NodeKind.ConstructorDecl || decl.kind == NodeKind.MethodDecl;
	fx.state.ownParams = routineParams(decl);
	fx.state.ownResult = routineResult(decl);
	fx.state.inAsync = isAsyncFunctionNode(decl);
	fx.state.viewSyms = [];
	fx.state.viewParams = views;
	fx.state.sharedParams = shared ? views : [];
	if (e == Effect.StoresBorrowed) scanFlows(fx, routineBody(decl));
	const c = (e == Effect.StoresBorrowed ? expressionResultStore(fx, decl) : null) ?? walkEffect(fx, routineBody(decl), e);
	fx.state.ownParams = outer;
	fx.state.ownResult = outerResult;
	fx.state.inAsync = outerAsync;
	fx.state.viewSyms = outerSyms;
	fx.state.viewParams = outerParams;
	fx.state.sharedParams = outerShared;
	fx.state.enclosingParams = outerEnclosing;
	fx.state.unitRoot = outerRoot;
	fx.state.unitModule = outerModule;
	fx.state.ownThis = outerConstruction;
	return c;
}

export function walkWithViews(fx: EffectWalk, node: Node, e: Effect, views: Symbol[]): EffectCause | null {
	const outerSyms = fx.state.viewSyms;
	const outerParams = fx.state.viewParams;
	const outerShared = fx.state.sharedParams;
	const outerEnclosing = fx.state.enclosingParams;
	const outerRoot = fx.state.unitRoot;
	const outerConstruction = fx.state.ownThis;
	fx.state.viewSyms = views;
	fx.state.viewParams = [];
	fx.state.sharedParams = [];
	fx.state.enclosingParams = [];
	fx.state.unitRoot = node;
	fx.state.ownThis = false;
	if (e == Effect.StoresBorrowed) scanFlows(fx, node);
	const c = walkEffect(fx, node, e);
	fx.state.viewSyms = outerSyms;
	fx.state.viewParams = outerParams;
	fx.state.sharedParams = outerShared;
	fx.state.enclosingParams = outerEnclosing;
	fx.state.unitRoot = outerRoot;
	fx.state.ownThis = outerConstruction;
	return c;
}

function walkNestedRoutine(fx: EffectWalk, decl: Node, e: Effect): EffectCause | null {
	const outer = fx.state.ownParams;
	const outerAsync = fx.state.inAsync;
	const outerParams = fx.state.viewParams;
	const outerResult = fx.state.ownResult;
	const outerEnclosing = fx.state.enclosingParams;
	const outerRoot = fx.state.unitRoot;
	fx.state.enclosingParams = fx.state.enclosingParams.concat(outer);
	if (fx.state.unitRoot == null) fx.state.unitRoot = decl;
	fx.state.ownParams = routineParams(decl);
	fx.state.ownResult = routineResult(decl);
	fx.state.inAsync = isAsyncFunctionNode(decl);
	fx.state.viewParams = fx.state.viewParams.filter((p: string): boolean => !fx.state.ownParams.includes(p));
	const c = (e == Effect.StoresBorrowed ? expressionResultStore(fx, decl) : null) ?? walkChildren(fx, decl, e);
	fx.state.enclosingParams = outerEnclosing;
	fx.state.unitRoot = outerRoot;
	fx.state.ownParams = outer;
	fx.state.ownResult = outerResult;
	fx.state.inAsync = outerAsync;
	fx.state.viewParams = outerParams;
	return c;
}

function peelFunctionValue(n: Node): Node {
	let cur = peelConv(n);
	while (cur.kind == NodeKind.TypeAssertion || cur.kind == NodeKind.HiddenSubConv) {
		const inner = cur.kind == NodeKind.TypeAssertion ? (cur.data as TypeAssertionData).asExpr : (cur.data as HiddenStdConvData).convExpr;
		if (functionSlotOf(inner.nodeType) == null) return cur;
		cur = peelConv(inner);
	}
	return cur;
}

function isOwnParam(fx: EffectWalk, n: Node | null): boolean {
	if (n == null) return false;
	const p = peelFunctionValue(n);
	if (p.kind != NodeKind.Identifier) return false;
	const sym = p.resolvedSym;
	return sym != null && sym.symbolKind == SymbolKind.Parameter && fx.state.ownParams.includes(sym.name);
}

function isOwnParamField(fx: EffectWalk, n: Node | null, e: Effect): boolean {
	if (n == null || !reachesModuleState(e)) return false;
	let cur = peelFunctionValue(n);
	if (cur.kind == NodeKind.Identifier) {
		const bound = unitConst(fx, cur.resolvedSym);
		if (bound == null) return false;
		cur = peelFunctionValue(bound);
	}
	return cur.kind == NodeKind.MemberExpr && judgedHere(fx, cur, 0);
}

function unitContains(fx: EffectWalk, target: Node | null): boolean {
	if (fx.state.unitRoot == null || target == null) return false;
	const found: boolean[] = [false];
	const visit = (n: Node): void => {
		if (found[0]) return;
		if (n == target) found[0] = true;
		else forEachChild(n, visit);
	};
	visit(fx.state.unitRoot!);
	return found[0];
}

function walkedWhereItStands(fx: EffectWalk, closure: Node | null): boolean {
	return unitContains(fx, closure);
}

function unitConst(fx: EffectWalk, sym: Symbol | null): Node | null {
	if (sym == null || sym.symbolKind != SymbolKind.Variable || hasFlag(sym, SymbolFlag.Global)) return null;
	const bound = constBindingInitializer(sym);
	return bound != null && unitContains(fx, sym.declNode) ? bound : null;
}

function judgedHere(fx: EffectWalk, n: Node, depth: int32): boolean {
	if (depth > 16) return false;
	const alts: Node[] = [];
	valueAlternatives(n, alts);
	return alts.every((p: Node): boolean => match (p.kind) {
		NodeKind.MemberExpr => judgedHere(fx, (p.data as MemberExprData).object, depth + 1),
		NodeKind.ArrayAccess => judgedHere(fx, (p.data as ArrayAccessData).array, depth + 1),
		NodeKind.Identifier => judgedBinding(fx, p.resolvedSym, depth),
		NodeKind.CallExpr | NodeKind.NewExpr | NodeKind.ArrayLiteral | NodeKind.ObjectLiteral => builtParts(p).every((a: Node): boolean => !holdsUnsendableFunction(a.nodeType, 0) || judgedHere(fx, a, depth + 1)),
		NodeKind.ArrowFunction | NodeKind.FunctionExpr | NodeKind.NullLiteral => true,
		_ => false,
	});
}

function judgedBinding(fx: EffectWalk, sym: Symbol | null, depth: int32): boolean {
	if (sym == null) return false;
	if (isCallerParam(fx, sym) || isRoutine(sym) || (fx.state.ownThis && sym.name == "this")) return true;
	const bound = unitConst(fx, sym) ?? patternSource(fx, sym);
	return bound != null && judgedHere(fx, bound, depth + 1);
}

function patternSource(fx: EffectWalk, sym: Symbol): Node | null {
	if (fx.state.unitRoot == null || sym.symbolKind != SymbolKind.Variable || hasFlag(sym, SymbolFlag.Mutable)) return null;
	const found: (Node | null)[] = [null];
	const visit = (n: Node): void => {
		if (found[0] != null) return;
		if (n.kind == NodeKind.ForOfStmt && (n.resolvedSym == sym || bindsWithoutDefault((n.data as ForOfStmtData).forOfPattern, sym))) {
			found[0] = (n.data as ForOfStmtData).forOfIterable;
			return;
		}
		if (n.kind == NodeKind.DestructuringDecl && bindsWithoutDefault((n.data as DestructuringDeclData).destrPattern, sym)) {
			found[0] = (n.data as DestructuringDeclData).destrInit;
			return;
		}
		forEachChild(n, visit);
	};
	visit(fx.state.unitRoot!);
	return found[0];
}

function bindsWithoutDefault(pattern: Node | null, sym: Symbol): boolean {
	if (pattern == null) return false;
	return match (pattern.kind) {
		NodeKind.Identifier => pattern.resolvedSym == sym,
		NodeKind.ObjectPattern => (pattern.data as ObjectPatternData).patternProps.some((prop: Node): boolean => prop.kind == NodeKind.ObjectPatternProp
			? (prop.data as ObjectPatternPropData).propDefault == null && bindsWithoutDefault((prop.data as ObjectPatternPropData).propAlias, sym)
			: bindsWithoutDefault(prop, sym)),
		NodeKind.ArrayPattern => (pattern.data as ArrayPatternData).patternDefaults.every((d: Node | null): boolean => d == null)
			&& (pattern.data as ArrayPatternData).patternElements.some((e: Node): boolean => bindsWithoutDefault(e, sym)),
		_ => false,
	};
}

function builtParts(built: Node): Node[] {
	if (built.kind == NodeKind.NewExpr) return (built.data as NewExprData).newArguments;
	if (built.kind == NodeKind.ArrayLiteral) return (built.data as ArrayLiteralData).elements;
	if (built.kind == NodeKind.ObjectLiteral) return (built.data as ObjectLiteralData).properties;
	const parts: Node[] = [];
	const recv = receiverOf(built);
	if (recv != null) parts.push(recv);
	for (const a of (built.data as CallExprData).arguments) parts.push(a);
	return parts;
}

function isCallerParam(fx: EffectWalk, sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Parameter && (fx.state.ownParams.includes(sym.name) || fx.state.enclosingParams.includes(sym.name));
}

export function valueAlternatives(n: Node, out: Node[]): void {
	const p = peelView(n);
	match (p.kind) {
		NodeKind.HiddenAddr => valueAlternatives((p.data as HiddenDerefData).expr, out),
		NodeKind.MoveExpr => valueAlternatives((p.data as MoveExprData).moveArg, out),
		NodeKind.TryExpr => valueAlternatives((p.data as TryExprData).tryArg, out),
		NodeKind.AwaitExpr => valueAlternatives((p.data as AwaitExprData).awaitArg, out),
		NodeKind.ConditionalExpr => {
			valueAlternatives((p.data as ConditionalExprData).ternaryConsequent, out);
			valueAlternatives((p.data as ConditionalExprData).ternaryAlternate, out);
		},
		NodeKind.MatchExpr => { for (const c of (p.data as MatchExprData).matchCases) valueAlternatives((c.data as MatchCaseData).caseBody, out); },
		NodeKind.BinaryExpr => {
			const d = p.data as BinaryExprData;
			if (d.operator == "=") valueAlternatives(d.right, out);
			else if (d.operator == "??" || d.operator == "||" || d.operator == "&&") {
				valueAlternatives(d.left, out);
				valueAlternatives(d.right, out);
			} else out.push(p);
		},
		_ => { out.push(p); },
	};
}

function peelConv(n: Node): Node {
	let cur = n;
	while (cur.kind == NodeKind.HiddenStdConv || cur.kind == NodeKind.HiddenDeref) {
		cur = cur.kind == NodeKind.HiddenStdConv ? (cur.data as HiddenStdConvData).convExpr : (cur.data as HiddenDerefData).expr;
	}
	return cur;
}

export function aliasTarget(sym: Symbol | null): Symbol | null {
	const seen: Symbol[] = [];
	let cur = sym;
	while (cur != null && !seen.includes(cur)) {
		seen.push(cur);
		const init = constBindingInitializer(cur);
		const next = init != null ? peelConv(init) : null;
		if (next == null || next.kind != NodeKind.Identifier || next.resolvedSym == null || (next.resolvedSym.symbolKind != SymbolKind.Function && constBindingInitializer(next.resolvedSym) == null)) return cur;
		cur = next.resolvedSym;
	}
	return cur;
}

export function boundRoutine(sym: Symbol | null): Node | null {
	const bound = constBindingInitializer(aliasTarget(sym));
	return bound != null && isRoutineNode(peelConv(bound)) ? peelConv(bound) : null;
}

function boundRoutineEffect(fx: EffectWalk, sym: Symbol, e: Effect): EffectCause | null {
	if (!reachesModuleState(e)) return memo(fx, sym, e, (): EffectCause | null => walkEffect(fx, boundRoutine(sym), e));
	if (walkedWhereItStands(fx, boundRoutine(sym))) return null;
	return memo(fx, sym, e, (): EffectCause | null => {
		const outer = fx.state.ownParams;
		const outerEnclosing = fx.state.enclosingParams;
		const outerRoot = fx.state.unitRoot;
		const outerConstruction = fx.state.ownThis;
		fx.state.ownParams = [];
		fx.state.enclosingParams = [];
		fx.state.unitRoot = null;
		fx.state.ownThis = false;
		const c = walkEffect(fx, boundRoutine(sym), e);
		fx.state.ownParams = outer;
		fx.state.enclosingParams = outerEnclosing;
		fx.state.unitRoot = outerRoot;
		fx.state.ownThis = outerConstruction;
		return c;
	});
}

function argumentEffect(fx: EffectWalk, site: Node, arg: Node, e: Effect): EffectCause | null {
	if (functionSlotOf(arg.nodeType) == null) return unjudgedHolder(fx, site, arg, e);
	if (reachesModuleState(e) && isSendableFunction(arg.nodeType)) return null;
	const a = peelFunctionValue(arg);
	if (a.kind == NodeKind.NullLiteral || isRoutineNode(a) || isOwnParam(fx, a) || isOwnParamField(fx, a, e)) return null;
	if (a.kind == NodeKind.Identifier && a.resolvedSym != null) {
		if (isRoutine(a.resolvedSym)) return e == Effect.RunsJs ? through(arg, "passes '" + a.resolvedSym!.name + "'", routineEffect(fx, a.resolvedSym!, e)) : null;
		if (boundRoutine(a.resolvedSym) != null) return boundRoutineEffect(fx, a.resolvedSym!, e);
	}
	return e == Effect.StoresBorrowed || e == Effect.ActorReach ? null : cause(arg, "passes a function value");
}

const UNSEEN_CALLEE_ADVICE = "; a callee the checker cannot see counts as reaching module state, so declare the function value Sendable<...> to call it there";
const HOLDER_ADVICE = "; a callee answers for the function values its parameters hold only when its caller built them, so build the value in the code that hands it on, or declare the function field Sendable<...>";

function unjudgedHolder(fx: EffectWalk, site: Node, part: Node, e: Effect): EffectCause | null {
	if (!reachesModuleState(e) || !holdsUnsendableFunction(part.nodeType, 0) || judgedHere(fx, part, 0)) return null;
	if (!callsHeldThrough(fx, slotOf(fx, site, part))) return null;
	const c = cause(part, "hands on a value holding a function value it did not build, which the callee may call,");
	return { site: c.site, text: c.text, advice: HOLDER_ADVICE };
}

function slotOf(fx: EffectWalk, site: Node, part: Node): HeldSlot {
	const none: HeldSlot = { decl: null, name: "" };
	if (site.kind == NodeKind.NewExpr) {
		const ctor = ctorRoutineOf((site.data as NewExprData).newCallee.resolvedSym);
		const decl = ctor != null ? unpackDecl(ctor.declNode) : null;
		if (decl == null) return none;
		recordBodyRead(ctor!.modulePath);
		if (routineBody(decl) == null) return none;
		const i = (site.data as NewExprData).newArguments.indexOf(part);
		const params = routineParams(decl);
		return i >= 0 && i < params.length ? { decl, name: params[i] } : none;
	}
	const sym = calledRoutine(site);
	if (sym == null || isExternalRoutine(sym)) return none;
	const entry = dispatchEntryFor(fx.registry, sym);
	if (entry != null && !entry.overloaded && overridesSeen(fx, entry.classSym, entry.methodName).length > 0) return none;
	const decl = unpackDecl(sym.declNode);
	if (decl == null) return none;
	recordBodyRead(sym.modulePath);
	if (routineBody(decl) == null) return none;
	const params = routineParams(decl);
	const recv = receiverOf(site);
	const ext = site.flags.has(NodeFlag.ExtCall);
	if (recv != null && part == recv) return ext ? (params.length > 0 ? { decl, name: params[0] } : none) : { decl, name: "this" };
	const shift = ext && recv != null ? 1 : 0;
	const i = (site.data as CallExprData).arguments.indexOf(part);
	return i >= 0 && i + shift < params.length ? { decl, name: params[i + shift] } : none;
}

function callsHeldThrough(fx: EffectWalk, slot: HeldSlot): boolean {
	if (slot.decl == null || slot.name == "") return true;
	const decl = slot.decl!;
	const called = fx.state.heldCalled.get(decl);
	if (called != null && called.includes(slot.name)) return true;
	const quiet = fx.state.heldQuiet.get(decl);
	if (quiet != null && quiet.includes(slot.name)) return false;
	if (fx.state.heldOpen.some((o: HeldSlot): boolean => o.decl == decl && o.name == slot.name)) return true;
	fx.state.heldOpen.push(slot);
	const r = heldScan(fx, routineBody(decl), slot.name, []);
	fx.state.heldOpen.pop();
	const table = r ? fx.state.heldCalled : fx.state.heldQuiet;
	const known = table.get(decl);
	if (known != null) known.push(slot.name);
	else table.set(decl, [slot.name]);
	return r;
}

function heldPath(n: Node): boolean {
	const p = peelConv(n);
	return p.kind == NodeKind.Identifier || p.kind == NodeKind.MemberExpr || p.kind == NodeKind.ArrayAccess;
}

function heldRooted(n: Node, name: string, tracked: Symbol[]): boolean {
	let cur = peelConv(n);
	while (cur.kind == NodeKind.MemberExpr || cur.kind == NodeKind.ArrayAccess) {
		cur = peelConv(cur.kind == NodeKind.MemberExpr ? (cur.data as MemberExprData).object : (cur.data as ArrayAccessData).array);
	}
	if (cur.kind != NodeKind.Identifier) return false;
	const sym = cur.resolvedSym;
	if (sym != null && tracked.includes(sym)) return true;
	return (cur.data as IdentifierData).name == name && (sym == null || sym.symbolKind == SymbolKind.Parameter || name == "this");
}

function heldScan(fx: EffectWalk, node: Node | null, name: string, tracked: Symbol[]): boolean {
	if (node == null) return false;
	if (heldPath(node) && heldRooted(node, name, tracked)) return holdsUnsendableFunction(node.nodeType, 0);
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		const callee = d.callee != null ? peelConv(d.callee) : null;
		const routine = isRoutine(node.resolvedSym);
		if (callee != null && !routine && heldPath(callee) && heldRooted(callee, name, tracked)) {
			if (functionSlotOf(callee.nodeType) == null || !isSendableFunction(callee.nodeType)) return true;
		} else if (callee != null && !heldPath(callee) && heldScan(fx, callee, name, tracked)) return true;
		const parts: Node[] = [];
		const recv = receiverOf(node);
		if (recv != null) parts.push(recv);
		for (const a of d.arguments) parts.push(a);
		for (const part of parts) {
			if (heldPath(part) && heldRooted(part, name, tracked)) {
				if (holdsUnsendableFunction(part.nodeType, 0) && (!routine || callsHeldThrough(fx, slotOf(fx, node, part)))) return true;
				continue;
			}
			if (heldScan(fx, part, name, tracked)) return true;
		}
		if (recv == null && callee != null && heldPath(callee) && !heldRooted(callee, name, tracked)) return heldScan(fx, callee, name, tracked);
		return false;
	}
	if (node.kind == NodeKind.NewExpr) {
		for (const a of (node.data as NewExprData).newArguments) {
			if (heldPath(a) && heldRooted(a, name, tracked)) {
				if (holdsUnsendableFunction(a.nodeType, 0) && callsHeldThrough(fx, slotOf(fx, node, a))) return true;
				continue;
			}
			if (heldScan(fx, a, name, tracked)) return true;
		}
		return false;
	}
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) {
		const init = (node.data as VariableDeclData).initializer;
		if (init != null && heldPath(init) && heldRooted(init, name, tracked) && !hasFlag(node.resolvedSym!, SymbolFlag.Mutable)) {
			tracked.push(node.resolvedSym!);
			return false;
		}
	}
	if (node.kind == NodeKind.ForOfStmt) {
		const d = node.data as ForOfStmtData;
		if (heldPath(d.forOfIterable) && heldRooted(d.forOfIterable, name, tracked)) {
			if (node.resolvedSym != null) tracked.push(node.resolvedSym!);
			heldPatternSyms(d.forOfPattern, tracked);
			return heldScan(fx, d.forOfBody, name, tracked);
		}
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator == "==" || d.operator == "!=" || d.operator == "===" || d.operator == "!==") {
			for (const side of [d.left, d.right]) {
				if (side != null && !(heldPath(side) && heldRooted(side, name, tracked)) && heldScan(fx, side, name, tracked)) return true;
			}
			return false;
		}
	}
	const found: boolean[] = [false];
	forEachChild(node, (child: Node): void => {
		if (!found[0] && heldScan(fx, child, name, tracked)) found[0] = true;
	});
	return found[0];
}

function heldPatternSyms(pattern: Node | null, out: Symbol[]): void {
	if (pattern == null) return;
	if (pattern.kind == NodeKind.Identifier) {
		if (pattern.resolvedSym != null) out.push(pattern.resolvedSym!);
		return;
	}
	forEachChild(pattern, (child: Node): void => { heldPatternSyms(child, out); });
}

function holdsUnsendableFunction(t: Type | null, depth: int32): boolean {
	if (t == null || depth > 6 || (t.sym != null && t.sym.symbolKind == SymbolKind.Actor)) return false;
	if (functionSlotOf(t) != null) return !isSendableFunction(t);
	return match (t.kind) {
		TypeKind.Ref | TypeKind.Var | TypeKind.Array | TypeKind.Alias | TypeKind.Distinct => holdsUnsendableFunction(t.typeReturn, depth + 1),
		TypeKind.Struct | TypeKind.Union | TypeKind.Tuple | TypeKind.GenericInstance => t.typeChildren.some((c: Type): boolean => holdsUnsendableFunction(c, depth + 1)),
		_ => false,
	};
}

export function returnsView(t: Readonly<Type | null>): boolean {
	if (t == null) return false;
	if (t.kind == TypeKind.Borrow) return true;
	if (t.kind == TypeKind.Union && !isReadonlyView(t)) {
		let views = 0;
		for (const m of t.typeChildren) {
			if (m != null && m.kind == TypeKind.Null) continue;
			if (!returnsView(m)) return false;
			views += 1;
		}
		return views > 0;
	}
	const held = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
	const shape = held ?? t;
	return isReadonlyView(t) && shape.kind != TypeKind.Span && shape.kind != TypeKind.Ptr && typeCarriesRef(t);
}

// The routine type a call runs: the body the matched overload calls, because signatures share
// their implementation's body, so a matched signature's result type does not decide.
export function calledRoutineType(call: Node): Type | null {
	const sym = call.resolvedSym;
	let type: Type | null = null;
	if (sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function) {
		const impl = calledRoutine(call);
		type = impl != null && impl.symbolType != null ? impl.symbolType : sym.symbolType;
	} else {
		const callee = (call.data as CallExprData).callee;
		type = callee != null && callee.nodeType != null && callee.nodeType.kind == TypeKind.Function ? callee.nodeType : null;
	}
	if (type != null) noteCalleeSinkFormals(call, type.typeChildren);
	return type;
}

export function calledRoutine(call: Node): Symbol | null {
	const sym = call.resolvedSym;
	if (sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return null;
	const winner = overloadWinner(sym, (call.data as CallExprData).resolvedOverloadIdx);
	return hasFlag(winner, SymbolFlag.OverloadSig) ? findOverloadImpl(sym) : winner;
}

export function isViewCall(call: Node): boolean {
	if (call.kind != NodeKind.CallExpr) return false;
	if (call.nodeType != null && call.nodeType.kind == TypeKind.Borrow) return true;
	const t = calledRoutineType(call);
	if (t == null || !returnsView(t.typeReturn)) return false;
	return !hasGenericParams(t.typeReturn) || returnsView(call.nodeType);
}

export function viewCallSources(call: Node, out: Node[]): void {
	const args = (call.data as CallExprData).arguments;
	const t = calledRoutineType(call);
	const formals = t != null ? t.typeChildren : null;
	const shift = call.flags.has(NodeFlag.ExtCall) ? 1 : 0;
	const recv = receiverOf(call);
	const recvSink = shift == 1 && formals != null && formals.length > 0 && formals[0] != null && formals[0].kind == TypeKind.Sink;
	if (recv != null && !recvSink) out.push(recv);
	for (let i = 0; i < args.length; i += 1) {
		const f = formals != null && i + shift < formals.length ? formals[i + shift] : null;
		if (f != null && f.kind == TypeKind.Sink) continue;
		if (args[i] != null) out.push(args[i]);
	}
}

export function receiverOf(call: Node): Node | null {
	const d = call.data as CallExprData;
	if (d.callee == null || d.callee.kind != NodeKind.MemberExpr) return null;
	if (call.flags.has(NodeFlag.ExtStatic)) return null;
	const sym = call.resolvedSym;
	if (call.flags.has(NodeFlag.ExtCall)) return (d.callee.data as MemberExprData).object;
	if (sym != null && (sym.symbolKind == SymbolKind.Method || hasFlag(sym, SymbolFlag.NativeMethod))) {
		return (d.callee.data as MemberExprData).object;
	}
	return null;
}

function isModuleState(sym: Symbol): boolean {
	if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Property) return false;
	if (hasFlag(sym, SymbolFlag.ThreadLocal)) return false;
	return hasFlag(sym, SymbolFlag.Global) || hasFlag(sym, SymbolFlag.StaticLocal) || hasFlag(sym, SymbolFlag.Static) || sym.staticOwner != null;
}

// A module const that is deep Readonly and built in its own initializer, or whose type the const
// rule keeps unwritable through every path, is never written and lives as long as the program, so a
// borrow of it cannot outlive or race a write.
export function immortalConstShape(t: Type | null): boolean {
	if (t == null) return false;
	if (isImmortalConstType(t) || isReadonlyArrayOfFrozen(t)) return true;
	return t.kind == TypeKind.Struct && !isReadonlyView(t) && typeCarriesRef(t) && isFrozenByConst(t);
}

// A `readonly T[]` whose elements the const rule freezes is as unwritable through every path as
// `Readonly<T[]>`: neither its slots, its length nor anything an element reaches can change.
function isReadonlyArrayOfFrozen(t: Type | null): boolean {
	return t != null && isReadonlyArray(t) && isFrozenByConst(t.typeReturn);
}

export function isImmortalModuleConst(fx: EffectWalk, sym: Symbol): boolean {
	return isImmutableModuleConst(fx, sym) && immortalConstShape(sym.symbolType);
}

export function isImmutableModuleConst(fx: EffectWalk, sym: Symbol): boolean {
	if (!hasFlag(sym, SymbolFlag.Global) || hasFlag(sym, SymbolFlag.StaticLocal) || hasFlag(sym, SymbolFlag.Mutable)) return false;
	const t = sym.symbolType;
	return sym.symbolKind == SymbolKind.Variable && t != null && t.kind != TypeKind.Ptr && immutableConstValue(fx, sym, t);
}

function immutableConstValue(fx: EffectWalk, sym: Symbol, t: Type): boolean {
	if (isFlaggedImmutableModuleConst(sym)) {
		recordVerdictRead(sym.modulePath);
		return true;
	}
	const immutable = atModuleInit(fx, sym.modulePath, (): boolean => isReadonlyView(t) || isReadonlyArrayOfFrozen(t) ? builtFresh(fx, sym)
		: sym.symbolKind == SymbolKind.Variable && !hasFlag(sym, SymbolFlag.Mutable) && isFrozenByConst(t) && noTaskStartsBefore(fx, sym, Effect.StartsTask));
	if (immutable) markImmutableModuleConst(sym);
	return immutable;
}

function reachesModuleState(e: Effect): boolean {
	return e == Effect.SpawnUnsafe || e == Effect.ActorReach;
}

function isReadonlyStatic(sym: Symbol): boolean {
	const decl = unpackDecl(sym.declNode);
	if (decl == null || decl.kind != NodeKind.PropertyDecl) return false;
	const d = decl.data as PropertyDeclData;
	return d.propIsStatic && d.propIsReadonly;
}

function isConstantValue(fx: EffectWalk, sym: Symbol, e: Effect): boolean {
	const t = sym.symbolType;
	if (hasFlag(sym, SymbolFlag.Mutable) && !isReadonlyStatic(sym)) return false;
	if (hasFlag(sym, SymbolFlag.ImportC) && !holdsCountedMemory(t, 0)) return true;
	if (typeCarriesRef(t)) {
		if (t != null && t.kind == TypeKind.Ptr) return pointsAtConstantState(fx, sym, e);
		return reachesModuleState(e) && immutableConstValue(fx, sym, t);
	}
	return reachesModuleState(e) || !isAtomicRef(t);
}

// An `extern const` of such a type is C's promise, read on any thread as a C function is called on
// any thread; one that holds counted memory follows the rule a module const of that type follows.
function holdsCountedMemory(t: Type | null, depth: int32): boolean {
	if (t == null || t.kind == TypeKind.Ptr) return false;
	if (!typeCarriesRef(t)) return false;
	if (t.kind != TypeKind.Struct || depth > 8) return true;
	for (const ft of t.typeChildren) {
		if (holdsCountedMemory(ft, depth + 1)) return true;
	}
	return false;
}

function holdsOnlyPids(t: Type | null): boolean {
	if (t == null) return false;
	const u = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	if (u.kind == TypeKind.Array) return isReadonlyView(t) && holdsOnlyPids(u.typeReturn);
	return u.sym != null && u.sym.symbolKind == SymbolKind.Actor;
}

function isPidConst(fx: EffectWalk, sym: Symbol): boolean {
	if (sym.symbolKind != SymbolKind.Variable || !hasFlag(sym, SymbolFlag.Global) || hasFlag(sym, SymbolFlag.StaticLocal) || hasFlag(sym, SymbolFlag.Mutable)) return false;
	if (!holdsOnlyPids(sym.symbolType)) return false;
	const known = fx.state.pidConsts.get(sym);
	if (known != null) return known;
	const init = constBindingInitializer(sym);
	const ok = init != null && atModuleInit(fx, sym.modulePath, (): boolean => isFreshValue(init, constInitScope(fx)) && noTaskStartsBefore(fx, sym, Effect.RunsElsewhere));
	fx.state.pidConsts.set(sym, ok);
	return ok;
}

function atomicCellStruct(t: Type | null): Symbol | null {
	let cur = t;
	for (let depth = 0; cur != null && depth < 8; depth += 1) {
		if (cur.sym != null && cur.sym.builtinKind == BuiltinKind.AtomicCell) return cur.sym;
		if (cur.kind == TypeKind.GenericInstance && cur.typeExtra != null) cur = cur.typeExtra;
		else if ((cur.kind == TypeKind.Ref || cur.kind == TypeKind.Var) && cur.typeReturn != null) cur = cur.typeReturn;
		else return null;
	}
	return null;
}

function peelAddr(n: Node): Node {
	let cur = peelView(n);
	while (cur.kind == NodeKind.HiddenAddr) cur = peelView((cur.data as HiddenDerefData).expr);
	return cur;
}

// The one use of an atomic cell that threads may share: the receiver of a routine its own module declares
// whose first parameter is the cell, the identifier being module state. Any other use of the cell (a write
// of the whole cell, a copy, a field read, a hand-off) stays what isConstantValue says of a mutable module let.
function firstParamType(sym: Symbol, decl: Node): Type | null {
	if (decl.paramSyms != null && decl.paramSyms!.length > 0) return decl.paramSyms![0].symbolType;
	const t = sym.symbolType;
	return t != null && t.kind == TypeKind.Function && t.typeChildren.length > 0 ? t.typeChildren[0] : null;
}

export function cellOperationReceiver(call: Node): Node | null {
	const recv = receiverOf(call);
	const sym = call.resolvedSym;
	if (recv == null || !isRoutine(sym)) return null;
	const id = peelAddr(recv);
	if (id.kind != NodeKind.Identifier || id.resolvedSym == null) return null;
	const cell = id.resolvedSym!;
	if (!isModuleState(cell) || atomicCellStruct(cell.symbolType) == null) return null;
	const decl = unpackDecl(sym!.declNode);
	if (decl == null) return null;
	const cellType = atomicCellStruct(cell.symbolType);
	const firstType = atomicCellStruct(firstParamType(sym!, decl));
	if (cellType == null || firstType == null) return null;
	const routine = sym!.instantiatedFrom != null ? sym!.instantiatedFrom! : sym!;
	return routine.modulePath == firstType.modulePath && firstType.modulePath == cellType.modulePath ? id : null;
}

function builtFresh(fx: EffectWalk, sym: Symbol): boolean {
	const known = fx.state.freshConsts.get(sym);
	if (known != null) return known;
	if (!fx.state.checkedModules.has(sym.modulePath)) return false;
	const init = constBindingInitializer(sym);
	const values = init != null ? [init] : staticReadonlyValues(fx, sym);
	const fresh = values != null && values.length > 0 && allFresh(values, constInitScope(fx)) && noTaskStartsBefore(fx, sym, Effect.StartsTask);
	fx.state.freshConsts.set(sym, fresh);
	return fresh;
}

function staticReadonlyValues(fx: EffectWalk, sym: Symbol): Node[] | null {
	const decl = unpackDecl(sym.declNode);
	if (!isReadonlyStatic(sym) || decl == null) return null;
	const values: Node[] = [];
	const init = (decl.data as PropertyDeclData).propInitializer;
	if (init != null) values.push(init);
	const cls = declaringClass(fx, sym, decl);
	if (cls == null) return null;
	const writes: StaticWrites = { values, other: false };
	for (const m of membersOf(cls)) {
		if (m.kind == NodeKind.BlockStmt) collectStaticWrites(m, sym, writes);
	}
	return writes.other ? null : values;
}

interface StaticWrites { values: Node[]; other: boolean; }

function collectStaticWrites(node: Node, sym: Symbol, w: StaticWrites): void {
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.left.resolvedSym == sym && d.operator == "=") w.values.push(d.right);
		else if (d.left.resolvedSym == sym && isAssignOp(d.operator)) w.other = true;
	}
	if (node.kind == NodeKind.UpdateExpr && (node.data as UpdateExprData).updateArg.resolvedSym == sym) w.other = true;
	forEachChild(node, (child: Node): void => { collectStaticWrites(child, sym, w); });
}

function moduleStatements(fx: EffectWalk, modulePath: string): Node[] | null {
	recordBodyRead(modulePath);
	const program = lookupModuleProgram(fx.instantiation, modulePath);
	return program != null ? stmtsOf(program) : null;
}

function declaringClass(fx: EffectWalk, sym: Symbol, decl: Node): Node | null {
	const stmts = moduleStatements(fx, sym.modulePath);
	if (stmts == null) return null;
	for (const stmt of stmts) {
		const c = unpackDecl(stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt);
		if (c != null && c.kind == NodeKind.ClassDecl && declares(stmt, decl)) return c;
	}
	return null;
}

function noTaskStartsBefore(fx: EffectWalk, sym: Symbol, starts: Effect): boolean {
	const stmts = moduleStatements(fx, sym.modulePath);
	const decl = sym.declNode;
	if (stmts == null || decl == null || !fx.state.checkedModules.has(sym.modulePath)) return false;
	for (const stmt of stmts) {
		if (topLevelHas(fx, stmt, starts)) return false;
		if (declares(stmt, decl)) return cycleStartsNoTask(fx, sym.modulePath);
	}
	return false;
}

export function declaredAtModuleLevel(fx: EffectWalk, sym: Symbol): boolean {
	const decl = sym.declNode;
	const stmts = decl != null ? moduleStatements(fx, sym.modulePath) : null;
	return stmts != null && stmts.some((stmt: Node): boolean => declares(stmt, decl!));
}

function declares(stmt: Node, decl: Node): boolean {
	const s = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
	if (s == decl || unpackDecl(s) == decl) return true;
	const c = unpackDecl(s);
	if (c == null || c.kind != NodeKind.ClassDecl) return false;
	for (const m of membersOf(c)) {
		if (m == decl || unpackDecl(m) == decl) return true;
	}
	return false;
}

function topLevelStartsTask(fx: EffectWalk, stmt: Node): boolean {
	return topLevelHas(fx, stmt, Effect.StartsTask);
}

function topLevelHas(fx: EffectWalk, stmt: Node, e: Effect): boolean {
	const s = unpackDecl(stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt);
	if (s == null || isRoutineNode(s) || s.kind == NodeKind.TestDecl || s.kind == NodeKind.MacroDecl || s.kind == NodeKind.ComptimeBlock) return false;
	const members = s.kind == NodeKind.ClassDecl ? membersOf(s)
		: s.kind == NodeKind.ActorDecl ? (s.data as ActorDeclData).actorBody : null;
	if (members == null) return walkEffect(fx, s, e) != null;
	for (const m of members) {
		const member = unpackDecl(m);
		if (member == null || isRoutineNode(member)) continue;
		if (member.kind == NodeKind.PropertyDecl && !(member.data as PropertyDeclData).propIsStatic) continue;
		if (walkEffect(fx, member, e) != null) return true;
	}
	return false;
}

function cycleStartsNoTask(fx: EffectWalk, path: string): boolean {
	if (fx.state.moduleGraph == null) return false;
	recordImportShapeRead();
	for (const member of importCycleOf(fx, fx.state.moduleGraph!, path)) {
		if (member == path) continue;
		const known = fx.state.startsByModule.get(member);
		if (known != null) {
			if (known) return false;
			continue;
		}
		recordBodyRead(member);
		const program = lookupModuleProgram(fx.instantiation, member);
		if (program == null || !fx.state.checkedModules.has(member)) return false;
		let starts = false;
		for (const stmt of stmtsOf(program)) {
			if (topLevelStartsTask(fx, stmt)) {
				starts = true;
				break;
			}
		}
		fx.state.startsByModule.set(member, starts);
		if (starts) return false;
	}
	return true;
}

function importCycleOf(fx: EffectWalk, graph: ModuleGraph, path: string): string[] {
	const known = fx.state.cycles.get(path);
	if (known != null) return known;
	const reached = reachableFrom(graph, path, false);
	const back = reachableFrom(graph, path, true);
	const cycle = reached.filter((p: string): boolean => back.includes(p));
	fx.state.cycles.set(path, cycle);
	return cycle;
}

function reachableFrom(graph: ModuleGraph, start: string, reverse: boolean): string[] {
	const seen: string[] = [start];
	for (let i = 0; i < seen.length; i += 1) {
		for (const m of graph.modules) {
			for (const imp of m.imports) {
				if (imp.typeOnly) continue;
				if (reverse) {
					if (imp.sourcePath == seen[i] && !seen.includes(m.path)) seen.push(m.path);
				} else if (m.path == seen[i] && !seen.includes(imp.sourcePath)) {
					seen.push(imp.sourcePath);
				}
			}
		}
	}
	return seen;
}

function constInitScope(fx: EffectWalk): FreshScope {
	return {
		moveNames: [],
		table: null,
		buildsAlone: (site: Node): boolean => (site.kind == NodeKind.NewExpr ? newEffect(fx, site, Effect.SideEffect) : callEffect(fx, site, Effect.SideEffect)) == null,
		movesAlone: (mv: Node): boolean => false,
	};
}

export interface FreshScope {
	moveNames: string[];
	table: SymbolTable | null;
	buildsAlone: (site: Node) => boolean;
	movesAlone: (mv: Node) => boolean;
}

export function peelView(n: Node): Node {
	let cur = peelConv(n);
	while (cur.kind == NodeKind.TypeAssertion || cur.kind == NodeKind.HiddenSubConv) {
		cur = peelConv(cur.kind == NodeKind.TypeAssertion ? (cur.data as TypeAssertionData).asExpr : (cur.data as HiddenStdConvData).convExpr);
	}
	return cur;
}

export function isFreshValue(n: Node | null, s: FreshScope): boolean {
	if (n == null) return true;
	if (n.nodeType != null && !typeCarriesRef(n.nodeType)) return true;
	const p = peelView(n);
	if (p != n) return isFreshValue(p, s);
	return match (p.kind) {
		NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral | NodeKind.NullLiteral
			| NodeKind.BigIntLiteral | NodeKind.RegexLiteral | NodeKind.UnaryExpr
			| NodeKind.UpdateExpr | NodeKind.SizeofExpr => true,
		NodeKind.MoveExpr => isFreshValue((p.data as MoveExprData).moveArg, s) || s.movesAlone(p),
		NodeKind.Identifier => {
			const name = (p.data as IdentifierData).name;
			if (s.moveNames.includes(name)) return true;
			const sym = p.resolvedSym != null ? p.resolvedSym : s.table != null ? lookupSymbol(s.table!, name) : null;
			if (sym == null) return true;
			if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Temp && sym.symbolKind != SymbolKind.Parameter) return true;
			return !typeCarriesRef(sym.symbolType);
		},
		NodeKind.ObjectLiteral => allStoredFresh((p.data as ObjectLiteralData).properties, s),
		NodeKind.ArrayLiteral => allStoredFresh((p.data as ArrayLiteralData).elements, s),
		NodeKind.SpreadExpr => isFreshValue((p.data as SpreadExprData).spreadArg, s),
		NodeKind.NewExpr => allFresh((p.data as NewExprData).newArguments, s) && s.buildsAlone(p),
		NodeKind.ArrowFunction | NodeKind.FunctionExpr => p.flags.has(NodeFlag.SendableClosure),
		NodeKind.CallExpr => {
			const d = p.data as CallExprData;
			if (isValueOnlyType(p.nodeType)) return true;
			const callee = d.callee != null ? peelView(d.callee) : null;
			if (callee != null && callee.kind == NodeKind.MemberExpr && !isFreshValue((callee.data as MemberExprData).object, s)) return false;
			return allFresh(d.arguments, s) && s.buildsAlone(p);
		},
		NodeKind.AwaitExpr => isFreshValue((p.data as AwaitExprData).awaitArg, s),
		NodeKind.ConditionalExpr => isFreshValue((p.data as ConditionalExprData).ternaryConsequent, s) && isFreshValue((p.data as ConditionalExprData).ternaryAlternate, s),
		NodeKind.MatchExpr => {
			for (const c of (p.data as MatchExprData).matchCases) {
				const b = (c.data as MatchCaseData).caseBody;
				if (b.kind == NodeKind.BlockStmt || !isFreshValue(b, s)) return false;
			}
			return true;
		},
		NodeKind.TryExpr => isFreshValue((p.data as TryExprData).tryArg, s) && (!(p.data as TryExprData).hasCatch || isFreshValue((p.data as TryExprData).catchVal, s)),
		NodeKind.BinaryExpr => {
			const d = p.data as BinaryExprData;
			if (d.operator == "??" || d.operator == "||" || d.operator == "&&") return isFreshValue(d.left, s) && isFreshValue(d.right, s);
			return true;
		},
		_ => false,
	};
}

function storedFresh(n: Node, s: FreshScope): boolean {
	if (isFreshValue(n, s)) return true;
	const p = peelView(n);
	if (p.kind != NodeKind.SpreadExpr) return n.nodeType != null && isValueOnlyType(n.nodeType);
	return spreadCopiesValues(p);
}

function allStoredFresh(nodes: Node[], s: FreshScope): boolean {
	for (const n of nodes) {
		if (!storedFresh(n, s)) return false;
	}
	return true;
}

function allFresh(nodes: Node[], s: FreshScope): boolean {
	for (const n of nodes) {
		if (!isFreshValue(n, s)) return false;
	}
	return true;
}

function pointsAtConstantState(fx: EffectWalk, sym: Symbol, e: Effect): boolean {
	const init = constBindingInitializer(sym);
	if (init == null || init.kind != NodeKind.TypeAssertion) return false;
	const target = peelConv((init.data as TypeAssertionData).asExpr);
	const pointee = target.kind == NodeKind.Identifier ? target.resolvedSym : null;
	return pointee != null && pointee != sym && isModuleState(pointee) && isConstantValue(fx, pointee, e);
}

export function moduleStateCause(fx: EffectWalk, sym: Symbol, site: Node): EffectCause | null {
	const t = sym.symbolType;
	if (!isModuleState(sym) || t == null || !typeCarriesRef(t) || isAtomicRef(t) || holdsOnlyPids(t)) return null;
	if (isConstantValue(fx, sym, Effect.SpawnUnsafe)) return null;
	return cause(site, "is " + stateName(sym));
}

function stateName(sym: Symbol): string {
	if (hasFlag(sym, SymbolFlag.Static)) return "static '" + sym.name + "'";
	if (sym.staticOwner != null) return "static '" + sym.staticOwner.name + "." + sym.name + "'";
	return "module-level '" + sym.name + "'";
}

export function unpackDecl(decl: Node | null): Node | null {
	if (decl != null && decl.kind == NodeKind.DecoratedDecl) return (decl.data as DecoratedDeclData).decoratedNode;
	return decl;
}

function isRoutine(sym: Symbol | null): boolean {
	return sym != null && (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method);
}

export function through(site: Node, what: string, inner: EffectCause | null): EffectCause | null {
	if (inner == null) return null;
	const c = cause(site, what);
	return { site, text: c.text + ", which " + inner.text, advice: inner.advice };
}

function memo(fx: EffectWalk, sym: Symbol, e: Effect, compute: () => EffectCause | null): EffectCause | null {
	return memoIn(fx, tableFor(fx, e), sym, compute);
}

function memoIn(fx: EffectWalk, t: EffectTable, sym: Symbol, compute: () => EffectCause | null): EffectCause | null {
	const known = t.impure.get(sym);
	if (known != null) return known;
	if (t.pure.get(sym) != null) return null;
	if (t.open.includes(sym) || t.pureIfOpenArePure.get(sym) != null) {
		fx.state.assumedOpen = true;
		return null;
	}
	const outer = fx.state.assumedOpen;
	fx.state.assumedOpen = false;
	t.open.push(sym);
	const c = compute();
	t.open.pop();
	if (c != null) t.impure.set(sym, c);
	else if (!fx.state.assumedOpen) t.pure.set(sym, true);
	else t.pureIfOpenArePure.set(sym, true);
	if (t.open.length == 0) settleOpenRegion(t, c == null);
	fx.state.assumedOpen = outer || fx.state.assumedOpen;
	return c;
}

function settleOpenRegion(t: EffectTable, pure: boolean): void {
	if (pure) {
		for (const sym of t.pureIfOpenArePure.keys()) t.pure.set(sym, true);
	}
	t.pureIfOpenArePure = new HashMap<Symbol, boolean>();
}

export function routineEffect(fx: EffectWalk, sym: Symbol, e: Effect): EffectCause | null {
	recordBodyRead(sym.modulePath);
	return memo(fx, sym, e, (): EffectCause | null => walkRoutine(fx, unpackDecl(sym.declNode), e));
}

export function constructionUnits(classSym: Symbol): Node[] {
	const decl = unpackDecl(classSym.declNode);
	if (decl == null || (decl.kind != NodeKind.ClassDecl && decl.kind != NodeKind.ActorDecl)) return [];
	const members = decl.kind == NodeKind.ClassDecl ? membersOf(decl) : (decl.data as ActorDeclData).actorBody;
	const units: Node[] = [];
	for (const m of members) {
		const member = unpackDecl(m);
		if (member == null) continue;
		if (member.kind == NodeKind.PropertyDecl && !(member.data as PropertyDeclData).propIsStatic) units.push(member);
		else if (member.kind == NodeKind.ConstructorDecl) units.push(member);
	}
	return units;
}

export function constructionParent(classSym: Symbol): Symbol | null {
	const decl = unpackDecl(classSym.declNode);
	return decl != null && decl.kind == NodeKind.ClassDecl ? parentClassSymOf(classSym) : null;
}

export function constructionEffect(fx: EffectWalk, classSym: Symbol, e: Effect): EffectCause | null {
	recordBodyRead(classSym.modulePath);
	return memo(fx, classSym, e, (): EffectCause | null => {
		for (const unit of constructionUnits(classSym)) {
			const c = unit.kind == NodeKind.PropertyDecl ? initializerEffect(fx, unit, e) : walkRoutine(fx, unit, e);
			if (c != null) return c;
		}
		const parent = constructionParent(classSym);
		if (parent == null) return null;
		return through(unpackDecl(classSym.declNode)!, "extends '" + parent.name + "'", constructionEffect(fx, parent, e));
	});
}

function initializerEffect(fx: EffectWalk, property: Node, e: Effect): EffectCause | null {
	const outer = fx.state.ownParams;
	const outerEnclosing = fx.state.enclosingParams;
	const outerRoot = fx.state.unitRoot;
	const outerConstruction = fx.state.ownThis;
	fx.state.ownParams = [];
	fx.state.enclosingParams = [];
	fx.state.unitRoot = property;
	fx.state.ownThis = true;
	const c = walkEffect(fx, (property.data as PropertyDeclData).propInitializer, e);
	fx.state.ownParams = outer;
	fx.state.enclosingParams = outerEnclosing;
	fx.state.unitRoot = outerRoot;
	fx.state.ownThis = outerConstruction;
	return c;
}

export function overridersOf(fx: EffectWalk, sym: Symbol): DispMethodEntry[] {
	const entry = dispatchEntryFor(fx.registry, sym);
	if (entry == null || entry.overloaded) return [];
	return overridesSeen(fx, entry.classSym, entry.methodName);
}

function dispatchedEffect(fx: EffectWalk, call: Node, sym: Symbol, e: Effect): EffectCause | null {
	for (const o of overridersOf(fx, sym)) {
		const what = "calls '" + o.methodName + "' as overridden in '" + o.classSym.name + "'";
		const c = through(call, what, routineEffect(fx, o.sym, e));
		if (c != null) return c;
	}
	return null;
}

function isSuperCall(callee: Node | null): boolean {
	return callee != null && callee.kind == NodeKind.Identifier && (callee.data as IdentifierData).name == "super";
}

export function callEffect(fx: EffectWalk, call: Node, e: Effect): EffectCause | null {
	const callee = (call.data as CallExprData).callee;
	if (isSuperCall(callee)) return null;
	if ((e == Effect.Suspends || e == Effect.StartsTask || e == Effect.RunsElsewhere) && isSpawnCall(call)) return cause(call, "spawns");
	if (callee != null && callee.resolvedSym != null && callee.resolvedSym.builtinKind == BuiltinKind.DynamicImport) {
		return e == Effect.SideEffect ? cause(call, "imports '" + callee.resolvedSym.modulePath + "'") : null;
	}
	const sym = call.resolvedSym;
	if (e == Effect.RunsJs) {
		const js = jsLeaf(fx, call, sym);
		if (js != null) return js;
		if (isRoutine(sym) && hasFlag(sym!, SymbolFlag.Async)) return cause(call, "calls the async '" + sym!.name + "'");
	}
	if (!isRoutine(sym)) {
		if (call.nodeType == null && (callee == null || callee.nodeType == null)) {
			if (fx.state.uncheckedBodiesReported) return null;
			throw new Error(`internal: the effect walk reached a call at ${fx.state.unitModule}:${call.location.line}:${call.location.column} whose routine body was never checked`);
		}
		if (isOwnParam(fx, callee) || isOwnParamField(fx, callee, e)) return null;
		const valueType: Type | null = callee != null ? callee.nodeType : null;
		if (reachesModuleState(e) && isSendableFunction(valueType)) return null;
		if (callee != null && callee.kind == NodeKind.Identifier && boundRoutine(callee.resolvedSym) != null) {
			return through(call, "calls '" + (callee.data as IdentifierData).name + "'", boundRoutineEffect(fx, callee.resolvedSym!, e));
		}
		if (e == Effect.StoresBorrowed || e == Effect.ActorReach) return null;
		const unseen = cause(call, "calls a function value");
		return reachesModuleState(e) ? { site: unseen.site, text: unseen.text, advice: UNSEEN_CALLEE_ADVICE } : unseen;
	}
	if (hasFlag(sym!, SymbolFlag.GeneratedOp) || isStdBuiltinWritingNothing(sym!) || isScalarToString(call, sym!)) return null;
	if (e == Effect.Throws && hasFlag(sym!, SymbolFlag.Throws)) return { site: call, text: cause(call, "calls '" + sym!.name + "'").text + ", which is marked @throws" };
	if (e == Effect.Throws && hasFlag(sym!, SymbolFlag.Async)) return null;
	const external = isExternalRoutine(sym!);
	if (external) {
		if (e != Effect.SideEffect || isStdNativeMethod(fx, call, sym!) || !externSignatureHoldsPointer(sym!)) return null;
		return cause(call, "calls the external '" + sym!.name + "'");
	}
	const name = callee != null && callee.kind == NodeKind.Identifier ? (callee.data as IdentifierData).name
		: callee != null && callee.kind == NodeKind.MemberExpr ? (callee.data as MemberExprData).property : sym!.name;
	const handed = receiverOf(call) != null ? unjudgedHolder(fx, call, receiverOf(call)!, e) : null;
	if (handed != null) return through(call, "calls '" + name + "'", handed);
	for (const arg of (call.data as CallExprData).arguments) {
		const passed = argumentEffect(fx, call, arg, e);
		if (passed != null) return through(call, "calls '" + name + "'", passed);
	}
	const own = through(call, "calls '" + name + "'", routineEffect(fx, sym!, e));
	if (own != null) return own;
	const dispatched = dispatchedEffect(fx, call, sym!, e);
	return dispatched != null ? dispatched : ownedValueHookEffect(fx, call, e);
}

function isMessageToAnotherActor(call: Node): boolean {
	const recv = receiverOf(call);
	if (recv == null || (recv.kind == NodeKind.Identifier && (recv.data as IdentifierData).name == "this")) return false;
	const t = recv.nodeType;
	return t != null && t.sym != null && t.sym.symbolKind == SymbolKind.Actor;
}

function receiverEffect(fx: EffectWalk, recv: Node | null, e: Effect): EffectCause | null {
	if (recv == null || !reachesModuleState(e)) return walkEffect(fx, recv, e);
	const p = peelView(recv);
	if (p.kind == NodeKind.ArrayAccess) {
		const d = p.data as ArrayAccessData;
		return walkEffect(fx, d.index, e) ?? receiverEffect(fx, d.array, e);
	}
	if (p.kind == NodeKind.Identifier && p.resolvedSym != null && isPidConst(fx, p.resolvedSym!)) return null;
	return walkEffect(fx, recv, e);
}

function cellOperationEffect(fx: EffectWalk, call: Node, e: Effect): EffectCause | null {
	const c = callEffect(fx, call, e);
	if (c != null) return c;
	for (const arg of (call.data as CallExprData).arguments) {
		const a = walkEffect(fx, arg, e);
		if (a != null) return a;
	}
	return null;
}

function messageOperandsEffect(fx: EffectWalk, call: Node, e: Effect): EffectCause | null {
	const c = receiverEffect(fx, receiverOf(call), e);
	if (c != null) return c;
	for (const arg of (call.data as CallExprData).arguments) {
		const a = walkEffect(fx, arg, e);
		if (a != null) return a;
	}
	return null;
}

function isStdBuiltinWritingNothing(sym: Symbol): boolean {
	return BUILTINS_WRITING_NOTHING.includes(sym.builtinKind);
}

const GENERIC_ARRAY_BYTE_MOVERS: readonly string[] = [
	"msGenericArrayPush", "msGenericArrayPop", "msGenericArrayCapacity", "msGenericArrayCheckedIndex",
	"msGenericArrayReserve", "msGenericArrayReserveMore", "msGenericArrayAppendBlock", "msGenericArraySetLen",
	"msGenericArraySetLenUninit", "msGenericArrayRotate", "msGenericArraySwap", "msGenericArraySwapWith",
	"msGenericArrayGiveUpEdges",
];

function isGenericArrayByteMover(sym: Symbol): boolean {
	const native = sym.nativeName.startsWith("&") ? sym.nativeName.slice(1) : sym.nativeName;
	return GENERIC_ARRAY_BYTE_MOVERS.includes(native);
}

export function isRadixLiteral(n: Node): boolean {
	if (n.kind != NodeKind.NumberLiteral) return false;
	const v = (n.data as NumberLiteralData).value;
	return v >= 2 && v <= 36;
}

function toStringReceiver(call: Node): Node | null {
	const callee = (call.data as CallExprData).callee;
	return callee != null && callee.kind == NodeKind.MemberExpr ? (callee.data as MemberExprData).object : null;
}

function isNumberToString(fx: EffectWalk, call: Node): boolean {
	const callee = (call.data as CallExprData).callee;
	const sym = call.resolvedSym ?? (callee != null ? callee.resolvedSym : null);
	const recv = toStringReceiver(call);
	if (sym == null) return false;
	if (sym.name != "toString" || recv == null || recv.nodeType == null || !isNumeric(widenNumberLiteralType(recv.nodeType!))) return false;
	return sym.builtinKind == BuiltinKind.ToStringMethod || stdModuleName(sym.modulePath, fx.stdPath) == "std/core/number";
}

function numberToStringThrows(fx: EffectWalk, call: Node): EffectCause | null {
	const args = (call.data as CallExprData).arguments;
	if (args.length > 0 && !isRadixLiteral(args[args.length - 1])) return cause(call, "calls 'toString' with a radix checked at run time");
	const recv = walkEffect(fx, toStringReceiver(call), Effect.Throws);
	if (recv != null) return recv;
	for (const arg of args) {
		const c = walkEffect(fx, arg, Effect.Throws);
		if (c != null) return c;
	}
	return null;
}

function isScalarToString(call: Node, sym: Symbol): boolean {
	const args = (call.data as CallExprData).arguments;
	return sym.builtinKind == BuiltinKind.ToString && args.length == 1 && isScalarPrimitive(args[0].nodeType);
}

export function newEffect(fx: EffectWalk, newNode: Node, e: Effect): EffectCause | null {
	const classSym = (newNode.data as NewExprData).newCallee.resolvedSym;
	if (e == Effect.RunsJs && isJsOnly(fx, classSym)) return cause(newNode, "constructs the JS-only '" + classSym!.name + "'");
	if (e == Effect.StartsTask && classSym != null && classSym.symbolKind == SymbolKind.Actor) return cause(newNode, "starts the actor '" + classSym.name + "'");
	if (reachesModuleState(e) && classSym != null && (classSym.symbolKind == SymbolKind.Class || classSym.symbolKind == SymbolKind.Actor)) {
		for (const arg of (newNode.data as NewExprData).newArguments) {
			const passed = argumentEffect(fx, newNode, arg, e);
			if (passed != null) return through(newNode, "constructs '" + classSym.name + "'", passed);
		}
	}
	if (classSym != null && classSym.symbolKind == SymbolKind.Actor && (reachesModuleState(e) || e == Effect.RunsElsewhere)) {
		return through(newNode, "constructs the actor '" + classSym.name + "'", constructionEffect(fx, classSym, e));
	}
	if (classSym == null || classSym.symbolKind != SymbolKind.Class) return null;
	const built = through(newNode, "constructs '" + classSym.name + "'", constructionEffect(fx, classSym, e));
	return built != null ? built : ownedValueHookEffect(fx, newNode, e);
}

function ownedValueHookEffect(fx: EffectWalk, site: Node, e: Effect): EffectCause | null {
	if (!(reachesModuleState(e) || e == Effect.RunsJs) || fx.state.hookRegistry == null || site.nodeType == null) return null;
	const typeSym = nominalTypeSym(site.nodeType!);
	if (typeSym == null) return null;
	for (const name of e == Effect.RunsJs ? LIFECYCLE_HOOK_NAMES : TASK_DROP_HOOKS) {
		for (const m of findAllExtensionsByName(fx.state.hookRegistry!, name)) {
			if (m.isStatic || m.sym == null || extReceiverSym(m) != typeSym) continue;
			const c = through(site, "owns a '" + typeSym.name + "' whose '" + name + "' runs here", routineEffect(fx, m.sym!, e));
			if (c != null) return c;
		}
	}
	const decl = e == Effect.RunsJs ? unpackDecl(typeSym.declNode) : null;
	if (decl == null || decl.kind != NodeKind.ClassDecl) return null;
	for (const m of membersOf(decl)) {
		const member = unpackDecl(m);
		if (member == null || member.kind != NodeKind.MethodDecl || member.resolvedSym == null) continue;
		const name = (member.data as MethodDeclData).methodName;
		if (!LIFECYCLE_HOOK_NAMES.includes(name)) continue;
		const c = through(site, "owns a '" + typeSym.name + "' whose '" + name + "' runs here", routineEffect(fx, member.resolvedSym!, e));
		if (c != null) return c;
	}
	return null;
}

function useEffect(fx: EffectWalk, node: Node, e: Effect): EffectCause | null {
	const sym = node.resolvedSym;
	if (e == Effect.RunsJs) {
		const js = jsLeaf(fx, node, sym);
		if (js != null) return js;
		if (sym == null || !isRoutine(sym)) return null;
		return through(node, "refers to '" + sym!.name + "'", routineEffect(fx, sym!, e) ?? dispatchedEffect(fx, node, sym!, e));
	}
	if (sym == null) return null;
	if ((e == Effect.Suspends || e == Effect.StoresBorrowed || e == Effect.StartsTask || e == Effect.RunsElsewhere || e == Effect.Throws) && sym.symbolKind != SymbolKind.Function) return null;
	if (isModuleState(sym)) return isConstantValue(fx, sym, e) ? null : cause(node, "uses " + stateName(sym));
	if (sym.symbolKind == SymbolKind.Function) return through(node, "refers to '" + sym.name + "'", routineEffect(fx, sym, e));
	return null;
}

function isStdNativeMethod(fx: EffectWalk, call: Node, sym: Symbol): boolean {
	return receiverOf(call) != null && stdModuleName(sym.modulePath, fx.stdPath) != "" && !takesClosure(sym);
}

function takesClosure(sym: Symbol): boolean {
	const t = sym.symbolType;
	return t == null || t.kind != TypeKind.Function || t.typeChildren.some((p: Type): boolean => isClosure(functionSlotOf(p)));
}

function isClosure(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Function && t.callConv == CallingConvention.CcClosure;
}

function isLentValueView(slot: Type): boolean {
	return slot.kind == TypeKind.Span && isReadonlyView(slot) && elementsValueOnly(slot, null);
}

function externSignatureHoldsPointer(sym: Symbol): boolean {
	const t = sym.symbolType;
	if (t == null || t.kind != TypeKind.Function) return true;
	return holdsPointerByValue(t.typeReturn, 0, true) || t.typeChildren.some((p: Type): boolean => holdsPointerByValue(p, 0, true) && !isLentValueView(p));
}

export function moduleSourceOf(fx: EffectWalk, node: Node | null): EffectCause | null {
	if (node == null || (node.nodeType != null && (!typeCarriesRef(node.nodeType) || isAtomicRef(node.nodeType) || holdsOnlyPids(node.nodeType)))) return null;
	const alts: Node[] = [];
	valueAlternatives(node, alts);
	for (const p of alts) {
		const c = p == node ? leafModuleSource(fx, p) : moduleSourceOf(fx, p);
		if (c != null) return c;
	}
	return null;
}

function leafModuleSource(fx: EffectWalk, p: Node): EffectCause | null {
	return match (p.kind) {
		NodeKind.Identifier => p.resolvedSym == null ? null
			: isModuleState(p.resolvedSym!) ? useEffect(fx, p, Effect.ActorReach)
			: isLocalBinding(p.resolvedSym) ? localModuleSource(fx, p.resolvedSym!)
			: moduleSourceOf(fx, constBindingInitializer(p.resolvedSym)),
		NodeKind.MemberExpr => p.resolvedSym != null && isModuleState(p.resolvedSym!) ? useEffect(fx, p, Effect.ActorReach) : moduleSourceOf(fx, (p.data as MemberExprData).object),
		NodeKind.ArrayAccess => moduleSourceOf(fx, (p.data as ArrayAccessData).array),
		NodeKind.ArrayLiteral => firstModuleSource(fx, (p.data as ArrayLiteralData).elements),
		NodeKind.ObjectLiteral => firstModuleSource(fx, (p.data as ObjectLiteralData).properties),
		NodeKind.SpreadExpr => spreadCopiesValues(p) ? null : moduleSourceOf(fx, (p.data as SpreadExprData).spreadArg),
		NodeKind.AwaitExpr => moduleSourceOf(fx, (p.data as AwaitExprData).awaitArg),
		NodeKind.NewExpr => firstModuleSource(fx, (p.data as NewExprData).newArguments) ?? constructedSource(fx, p),
		NodeKind.CallExpr => isSpawnCall(p) ? null : callResultModuleSource(fx, p),
		_ => null,
	};
}

function localModuleSource(fx: EffectWalk, sym: Symbol): EffectCause | null {
	if (fx.state.resolving.includes(sym)) {
		fx.state.sourceCuts += 1;
		return null;
	}
	fx.state.resolving.push(sym);
	const decl = sym.declNode;
	const bound = decl != null && decl.kind == NodeKind.VariableDecl ? (decl.data as VariableDeclData).initializer : null;
	const c = moduleSourceOf(fx, bound)
		?? firstModuleSource(fx, fx.state.assignedSources.get(sym) ?? [])
		?? firstModuleSource(fx, fx.state.heldSources.get(sym) ?? [])
		?? firstModuleSource(fx, fx.state.fieldSources.get(sym) ?? []);
	fx.state.resolving.pop();
	return c;
}

function callResultModuleSource(fx: EffectWalk, call: Node): EffectCause | null {
	const recv = receiverOf(call);
	const merged = (recv != null ? moduleSourceOf(fx, recv) : null) ?? firstModuleSource(fx, (call.data as CallExprData).arguments);
	if (merged != null) return merged;
	const sym = call.resolvedSym;
	if (!isRoutine(sym)) {
		const callee = (call.data as CallExprData).callee;
		const made = callee != null ? calledClosure(peelConv(callee)) : null;
		if (made == null) return unseenResultSource(call);
		const name = peelConv(callee!).kind == NodeKind.Identifier ? "calls '" + (peelConv(callee!).data as IdentifierData).name + "'" : "calls the function made there";
		return through(call, name, bodyResultSource(fx, made)) ?? reachedResult(fx, call);
	}
	const own = through(call, "calls '" + sym!.name + "'", routineResultSource(fx, sym!));
	if (own != null) return own;
	const entry = dispatchEntryFor(fx.registry, sym!);
	if (entry != null && !entry.overloaded) {
		for (const o of overridesSeen(fx, entry.classSym, entry.methodName)) {
			const c = through(call, "calls '" + entry.methodName + "' as overridden in '" + o.classSym.name + "'", routineResultSource(fx, o.sym));
			if (c != null) return c;
		}
	}
	return reachedResult(fx, call);
}

function constructedSource(fx: EffectWalk, newNode: Node): EffectCause | null {
	const classSym = (newNode.data as NewExprData).newCallee.resolvedSym;
	if (classSym == null || classSym.symbolKind != SymbolKind.Class) return null;
	return fieldInitializerSource(fx, newNode, classSym, 0) ?? reachedResult(fx, newNode);
}

function fieldInitializerSource(fx: EffectWalk, newNode: Node, classSym: Symbol, depth: int32): EffectCause | null {
	const decl = unpackDecl(classSym.declNode);
	if (decl == null || decl.kind != NodeKind.ClassDecl || depth > 32) return null;
	recordBodyRead(classSym.modulePath);
	for (const m of membersOf(decl)) {
		const member = unpackDecl(m);
		if (member == null || member.kind != NodeKind.PropertyDecl || (member.data as PropertyDeclData).propIsStatic) continue;
		const c = through(newNode, "constructs '" + classSym.name + "', whose field initializer", moduleSourceOf(fx, (member.data as PropertyDeclData).propInitializer));
		if (c != null) return c;
	}
	const parent = parentClassSymOf(classSym);
	return parent != null ? fieldInitializerSource(fx, newNode, parent, depth + 1) : null;
}

function unseenResultSource(call: Node): EffectCause | null {
	const callee = (call.data as CallExprData).callee;
	const slot = callee != null ? callee.nodeType : null;
	if (functionSlotOf(slot) == null || isSendableFunction(slot)) return null;
	return cause(call, "calls a function value, whose result may be module state,");
}

function calledClosure(callee: Node): Node | null {
	if (isRoutineNode(callee)) return callee;
	if (callee.kind != NodeKind.Identifier || callee.resolvedSym == null) return null;
	const made = boundRoutine(callee.resolvedSym);
	if (made != null) recordBodyRead(callee.resolvedSym.modulePath);
	return made;
}

function routineResultSource(fx: EffectWalk, sym: Symbol): EffectCause | null {
	if (isExternalRoutine(sym)) return null;
	recordBodyRead(sym.modulePath);
	const decl = unpackDecl(sym.declNode);
	return decl != null ? bodyResultSource(fx, decl) : null;
}

function bodyResultSource(fx: EffectWalk, decl: Node): EffectCause | null {
	const known = fx.state.resultSourceFound.get(decl);
	if (known != null) return known;
	if (fx.state.resultSourceNone.has(decl)) return null;
	if (fx.state.resultSourceOpen.includes(decl)) {
		fx.state.sourceCuts += 1;
		return null;
	}
	const body = routineBody(decl);
	if (body == null) return null;
	const outermost = fx.state.resultSourceOpen.length == 0 && fx.state.resolving.length == 0;
	const cutsBefore = fx.state.sourceCuts;
	fx.state.resultSourceOpen.push(decl);
	scanFlows(fx, body);
	const c = firstModuleSource(fx, returnedOf(fx, body));
	fx.state.resultSourceOpen.pop();
	if (c != null) fx.state.resultSourceFound.set(decl, c);
	else if (outermost || fx.state.sourceCuts == cutsBefore) fx.state.resultSourceNone.set(decl, true);
	return c;
}

function returnedOf(fx: EffectWalk, body: Node): Node[] {
	const known = fx.state.returnedByBody.get(body);
	if (known != null) return known;
	const returned: Node[] = [];
	if (body.kind == NodeKind.BlockStmt) collectReturned(body, returned);
	else returned.push(body);
	fx.state.returnedByBody.set(body, returned);
	return returned;
}

function collectReturned(node: Node, out: Node[]): void {
	if (node.kind == NodeKind.ReturnStmt) {
		const arg = (node.data as ReturnStmtData).argument;
		if (arg != null) out.push(arg);
		return;
	}
	forEachChild(node, (child: Node): void => {
		if (!isRoutineNode(child)) collectReturned(child, out);
	});
}

function spreadCopiesValues(spread: Node): boolean {
	const src = (spread.data as SpreadExprData).spreadArg.nodeType;
	const bare = src == null ? null : brandBase(src) ?? src;
	const t = bare != null && bare.kind == TypeKind.Ref ? bare.typeReturn : bare;
	return t != null && (t.kind == TypeKind.Array || t.kind == TypeKind.Span || t.kind == TypeKind.SizedArray) && isValueOnlyType(t.typeReturn);
}

function firstModuleSource(fx: EffectWalk, nodes: Node[]): EffectCause | null {
	for (const n of nodes) {
		const c = moduleSourceOf(fx, n);
		if (c != null) return c;
	}
	return null;
}

export function runsVisibleBody(call: Node): boolean {
	const impl = calledRoutine(call);
	return impl != null && !isExternalRoutine(impl);
}

export function isExternalRoutine(sym: Symbol): boolean {
	return hasFlag(sym, SymbolFlag.ImportC) || routineBody(unpackDecl(sym.declNode)) == null;
}

function userOperatorEffect(fx: EffectWalk, node: Node, e: Effect): EffectCause | null {
	const sym = node.resolvedSym;
	if (e == Effect.StoresBorrowed || !node.flags.has(NodeFlag.UserOp) || !isRoutine(sym)) return null;
	if (hasFlag(sym!, SymbolFlag.GeneratedOp) || isStdBuiltinWritingNothing(sym!)) return null;
	if (isExternalRoutine(sym!)) return null;
	return through(node, "calls the operator '" + sym!.name + "'", routineEffect(fx, sym!, e));
}

export function walkEffect(fx: EffectWalk, node: Node | null, e: Effect): EffectCause | null {
	if (node == null) return null;
	if (isRoutineNode(node)) return walkNestedRoutine(fx, node, e);
	if (e == Effect.RunsElsewhere && node.kind == NodeKind.CallExpr && isMessageToAnotherActor(node)) return cause(node, "messages an actor");
	if ((e == Effect.Suspends || e == Effect.Throws || reachesModuleState(e)) && node.kind == NodeKind.CallExpr && isMessageToAnotherActor(node)) return messageOperandsEffect(fx, node, e);
	if (reachesModuleState(e) && node.kind == NodeKind.CallExpr && cellOperationReceiver(node) != null) return cellOperationEffect(fx, node, e);
	if (e == Effect.Throws && node.kind == NodeKind.TryCatchStmt) return tryStmtThrows(fx, node.data as TryCatchStmtData);
	if (e == Effect.Throws && node.kind == NodeKind.CallExpr && isNumberToString(fx, node)) return numberToStringThrows(fx, node);
	const here: EffectCause | null = match (node.kind) {
		NodeKind.Identifier | NodeKind.MemberExpr => useEffect(fx, node, e),
		NodeKind.CallExpr => e == Effect.StoresBorrowed ? sinkStoreOf(fx, node) ?? viewArgEffect(fx, node) ?? callEffect(fx, node, e) : callEffect(fx, node, e),
		NodeKind.NewExpr => e == Effect.StoresBorrowed ? newViewArgEffect(fx, node) ?? newEffect(fx, node, e) : newEffect(fx, node, e),
		NodeKind.AwaitExpr => e == Effect.Suspends && !fx.state.inAsync || e == Effect.RunsJs ? cause(node, "awaits") : null,
		NodeKind.YieldExpr => e == Effect.RunsJs ? cause(node, "yields") : null,
		NodeKind.ThrowStmt => e == Effect.Throws ? cause(node, "throws") : null,
		NodeKind.BinaryExpr | NodeKind.ArrayLiteral | NodeKind.ObjectLiteral => e == Effect.StoresBorrowed ? slotStoreOf(fx, node) : null,
		NodeKind.ReturnStmt => e == Effect.StoresBorrowed ? resultStoreOf(fx, (node.data as ReturnStmtData).argument) : null,
		_ => null,
	};
	if (here != null) return here;
	const op = userOperatorEffect(fx, node, e);
	if (op != null) return op;
	if ((e == Effect.StoresBorrowed || reachesModuleState(e)) && node.kind == NodeKind.ForOfStmt && node.resolvedSym != null) fx.state.forOfSources.set(node.resolvedSym!, (node.data as ForOfStmtData).forOfIterable);
	return walkChildren(fx, node, e);
}

function tryStmtThrows(fx: EffectWalk, d: TryCatchStmtData): EffectCause | null {
	const body = d.hasCatchClause ? null : walkEffect(fx, d.tryBody, Effect.Throws);
	return body ?? walkEffect(fx, d.catchBody, Effect.Throws) ?? walkEffect(fx, d.finallyBody, Effect.Throws);
}

// What a stored value borrows, seen through conversions, both arms of a choice, field and element
// reads, a view call's sources and a local const or for-of binding: a module const every thread
// shares, or a view of what the task borrows. Storing it into an owning slot takes a count on it.
function borrowedOf(fx: EffectWalk, value: Node | null): BorrowSource | null {
	if (value == null) return null;
	const n = peelConv(value);
	if (!typeCarriesRef(n.nodeType) || isAtomicRef(n.nodeType)) return null;
	return match (n.kind) {
		NodeKind.ConditionalExpr => borrowedOf(fx, (n.data as ConditionalExprData).ternaryConsequent) ?? borrowedOf(fx, (n.data as ConditionalExprData).ternaryAlternate),
		NodeKind.BinaryExpr => binaryBorrow(fx, n),
		NodeKind.TypeAssertion => borrowedOf(fx, (n.data as TypeAssertionData).asExpr),
		NodeKind.HiddenSubConv => borrowedOf(fx, (n.data as HiddenStdConvData).convExpr),
		NodeKind.HiddenAddr => borrowedOf(fx, (n.data as HiddenDerefData).expr),
		NodeKind.MoveExpr => borrowedOf(fx, (n.data as MoveExprData).moveArg),
		NodeKind.TryExpr => borrowedOf(fx, (n.data as TryExprData).tryArg),
		NodeKind.MatchExpr => matchBorrow(fx, n),
		NodeKind.MemberExpr => borrowedOf(fx, (n.data as MemberExprData).object) ?? heldBorrow(fx, (n.data as MemberExprData).object),
		NodeKind.ArrayAccess => borrowedOf(fx, (n.data as ArrayAccessData).array) ?? heldBorrow(fx, (n.data as ArrayAccessData).array),
		NodeKind.SpreadExpr => spreadBorrow(fx, n),
		NodeKind.CallExpr => callBorrow(fx, n),
		NodeKind.Identifier => bindingBorrow(fx, n, value),
		NodeKind.ArrowFunction | NodeKind.FunctionExpr => capturedBorrow(fx, n),
		NodeKind.NewExpr | NodeKind.ArrayLiteral | NodeKind.ObjectLiteral | NodeKind.AwaitExpr | NodeKind.StringLiteral | NodeKind.NullLiteral
			| NodeKind.NumberLiteral | NodeKind.BooleanLiteral | NodeKind.BigIntLiteral | NodeKind.RegexLiteral | NodeKind.UnaryExpr | NodeKind.UpdateExpr | NodeKind.SizeofExpr => null,
		_ => unfollowed(fx),
	};
}

function spreadBorrow(fx: EffectWalk, n: Node): BorrowSource | null {
	const arg = (n.data as SpreadExprData).spreadArg;
	let t = arg.nodeType;
	while (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Var) && t.typeReturn != null) t = t.typeReturn;
	return t != null && t.kind == TypeKind.Array && !typeCarriesRef(t.typeReturn) ? null : borrowedOf(fx, arg);
}

function viewsInScope(fx: EffectWalk): boolean {
	return fx.state.viewSyms.length > 0 || fx.state.viewParams.length > 0;
}

function unfollowed(fx: EffectWalk): BorrowSource | null {
	return viewsInScope(fx) ? { kind: BorrowKind.Unfollowed, sym: null } : null;
}

function binaryBorrow(fx: EffectWalk, n: Node): BorrowSource | null {
	const d = n.data as BinaryExprData;
	if (d.operator == "??" || d.operator == "||" || d.operator == "&&") return borrowedOf(fx, d.left) ?? borrowedOf(fx, d.right);
	if (d.operator == "=") return borrowedOf(fx, d.right);
	if (n.nodeType != null && n.nodeType.kind == TypeKind.Ptr) return borrowedOf(fx, d.left) ?? borrowedOf(fx, d.right);
	return unfollowed(fx);
}

function matchBorrow(fx: EffectWalk, n: Node): BorrowSource | null {
	for (const c of (n.data as MatchExprData).matchCases) {
		const b = borrowedOf(fx, (c.data as MatchCaseData).caseBody);
		if (b != null) return b;
	}
	return null;
}

// A call returns what the task borrows when it is a view call over a borrowed source, or when its
// result does not own and a receiver, a local container it reads or an argument is borrowed; an
// owning result is a fresh value whatever the call reads.
function callBorrow(fx: EffectWalk, call: Node): BorrowSource | null {
	if (isViewCall(call)) {
		const sources: Node[] = [];
		viewCallSources(call, sources);
		return firstBorrow(fx, sources);
	}
	if (!isReadonlyView(call.nodeType) && !holdsNoCountResult(call.nodeType)) return null;
	const recv = receiverOf(call);
	const viewed = recv != null ? borrowedOf(fx, recv) ?? heldBorrow(fx, recv) : null;
	return viewed ?? firstBorrow(fx, (call.data as CallExprData).arguments);
}

function holdsNoCountResult(t: Type | null): boolean {
	if (t == null) return false;
	if (holdsNoCount(t)) return true;
	if (t.kind != TypeKind.Union) return false;
	for (const m of t.typeChildren) {
		if (holdsNoCount(m)) return true;
	}
	return false;
}

function capturedBorrow(fx: EffectWalk, fn: Node): BorrowSource | null {
	const hit: (BorrowSource | null)[] = [null];
	const visit = (node: Node): void => {
		if (hit[0] != null) return;
		if (node.kind == NodeKind.Identifier && node.resolvedSym != null && isViewRoot(fx, node.resolvedSym!)) hit[0] = { kind: BorrowKind.View, sym: node.resolvedSym };
		forEachChild(node, visit);
	};
	forEachChild(fn, visit);
	return hit[0];
}

function isViewRoot(fx: EffectWalk, sym: Symbol): boolean {
	return fx.state.viewSyms.includes(sym) || (fx.state.viewParams.includes(sym.name) && (sym.symbolKind == SymbolKind.Parameter || sym.name == "this"));
}

function isLocalBinding(sym: Symbol | null): boolean {
	return sym != null && (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter) && !hasFlag(sym, SymbolFlag.Global);
}

function bindingBorrow(fx: EffectWalk, n: Node, value: Node): BorrowSource | null {
	const sym = n.resolvedSym;
	if (sym == null) return null;
	if (isImmutableModuleConst(fx, sym)) return { kind: BorrowKind.ModuleConst, sym };
	if (isViewRoot(fx, sym)) return { kind: BorrowKind.View, sym };
	if (!isLocalBinding(sym) || fx.state.resolving.includes(sym)) return null;
	fx.state.resolving.push(sym);
	const b = localBorrow(fx, sym, value);
	fx.state.resolving.pop();
	return b;
}

function localBorrow(fx: EffectWalk, sym: Symbol, value: Node): BorrowSource | null {
	const iterated = fx.state.forOfSources.get(sym);
	if (iterated != null) {
		const b = borrowedOf(fx, iterated) ?? heldBorrow(fx, iterated);
		if (b != null) return b;
	}
	const decl = sym.declNode;
	const bound = decl != null && decl.kind == NodeKind.VariableDecl ? (decl.data as VariableDeclData).initializer : null;
	if (bound != null && bound != value) {
		const b = borrowedOf(fx, bound);
		if (b != null) return b;
	}
	return firstBorrow(fx, fx.state.assignedSources.get(sym));
}

// What a local container holds: every element store and every argument of a call on it.
function heldBorrow(fx: EffectWalk, container: Node | null): BorrowSource | null {
	const root = container != null ? pathRoot(container) : null;
	if (root == null || !isLocalBinding(root) || fx.state.resolving.includes(root)) return null;
	fx.state.resolving.push(root);
	const b = firstBorrow(fx, fx.state.heldSources.get(root));
	fx.state.resolving.pop();
	return b;
}

function firstBorrow(fx: EffectWalk, sources: Node[] | null): BorrowSource | null {
	if (sources == null) return null;
	for (const v of sources) {
		const b = borrowedOf(fx, v);
		if (b != null) return b;
	}
	return null;
}

function pathRoot(n: Node): Symbol | null {
	let cur = peelConv(n);
	while (cur.kind == NodeKind.MemberExpr || cur.kind == NodeKind.ArrayAccess) {
		cur = peelConv(cur.kind == NodeKind.MemberExpr ? (cur.data as MemberExprData).object : (cur.data as ArrayAccessData).array);
	}
	return cur.kind == NodeKind.Identifier ? cur.resolvedSym : null;
}

function addSource(table: HashMap<Symbol, Node[]>, sym: Symbol, value: Node): void {
	const known = table.get(sym);
	if (known != null) known.push(value);
	else table.set(sym, [value]);
}

function scanFlows(fx: EffectWalk, node: Node | null): void {
	if (node == null || fx.state.flowScanned.has(node)) return;
	fx.state.flowScanned.set(node, true);
	const visit = (n: Node): void => {
		if (n.kind == NodeKind.BinaryExpr && (n.data as BinaryExprData).operator == "=" && (n.data as BinaryExprData).left != null) {
			const d = n.data as BinaryExprData;
			const left = peelConv(d.left);
			if (left.kind == NodeKind.Identifier && isLocalBinding(left.resolvedSym)) addSource(fx.state.assignedSources, left.resolvedSym!, d.right);
			else if (left.kind == NodeKind.ArrayAccess) {
				const root = pathRoot(left);
				if (isLocalBinding(root)) addSource(fx.state.heldSources, root!, peelConv(d.right));
			} else if (left.kind == NodeKind.MemberExpr) {
				const root = pathRoot(left);
				if (isLocalBinding(root)) addSource(fx.state.fieldSources, root!, peelConv(d.right));
			}
		}
		if (n.kind == NodeKind.CallExpr) {
			const recv = receiverOf(n);
			const root = recv != null ? pathRoot(recv) : null;
			if (isLocalBinding(root) && mayStoreIntoReceiver(n)) {
				const sig = calledRoutineType(n);
				const shift = n.flags.has(NodeFlag.ExtCall) ? 1 : 0;
				const args = (n.data as CallExprData).arguments;
				for (let i = 0; i < args.length; i += 1) {
					const formal = sig != null && i + shift < sig.typeChildren.length ? sig.typeChildren[i + shift] : null;
					if (!isReadonlyView(formal)) addSource(fx.state.heldSources, root!, peelConv(args[i]));
				}
			}
		}
		forEachChild(n, visit);
	};
	visit(node);
}

export function mayStoreIntoReceiver(call: Node): boolean {
	if (!call.flags.has(NodeFlag.ExtCall)) return true;
	const sig = calledRoutineType(call);
	const formal = sig != null && sig.typeChildren.length > 0 ? sig.typeChildren[0] : null;
	if (formal != null && formal.kind == TypeKind.Array) return readerKeepsThroughElement(formal.typeReturn);
	return formal == null || formal.kind == TypeKind.Var || formal.kind == TypeKind.Sink || holdsPointerByValue(formal, 0);
}

function readerKeepsThroughElement(element: Type | null): boolean {
	if (element != null && element.kind == TypeKind.GenericParam) return element.typeExtra != null && holdsPointerByValue(element.typeExtra, 1);
	return holdsPointerByValue(element, 1);
}

function holdsPointerByValue(t: Type | null, depth: int32, closureHoldsEnv: boolean = false): boolean {
	if (t == null || depth > 8) return true;
	if (isPrimitiveKind(t.kind)) return false;
	return match (t.kind) {
		TypeKind.String | TypeKind.BigInt => false,
		TypeKind.Function => closureHoldsEnv && isClosure(t),
		TypeKind.Struct | TypeKind.Tuple | TypeKind.Union => t.typeChildren.some((c: Type): boolean => holdsPointerByValue(c, depth + 1, closureHoldsEnv)),
		TypeKind.SizedArray => holdsPointerByValue(t.typeReturn, depth + 1, closureHoldsEnv),
		_ => true,
	};
}

// An immortal module const is shared, not lent: storing it, or the parameter a callee received it
// through, takes the Ro flavor of the count, which skips its header, so neither store is a cause.
// Handing it to C still is.
function storedBorrow(fx: EffectWalk, what: BorrowSource | null): BorrowSource | null {
	if (what == null || what.sym == null) return what;
	if (what.kind == BorrowKind.ModuleConst) return isImmortalModuleConst(fx, what.sym) ? null : what;
	return what.kind == BorrowKind.View && fx.state.sharedParams.includes(what.sym.name) && fx.state.viewParams.includes(what.sym.name) && !fx.state.assignedSources.has(what.sym) ? null : what;
}

function storeCause(site: Node, what: BorrowSource, into: string): EffectCause {
	return cause(site, "stores " + borrowText(what) + " " + into);
}

function holdsNoCount(slot: Readonly<Type | null>): boolean {
	return slot != null && slot.kind == TypeKind.Cursor;
}

function isCursorToReference(slot: Readonly<Type | null>): boolean {
	return holdsNoCount(slot) && slot!.typeReturn != null && slot!.typeReturn.kind == TypeKind.Ref;
}

function elementHoldsNoCount(container: Type | null): boolean {
	let t = container;
	while (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Var) && t.typeReturn != null) t = t.typeReturn;
	return t != null && t.kind == TypeKind.Array && holdsNoCount(t.typeReturn);
}

function slotStoreOf(fx: EffectWalk, node: Node): EffectCause | null {
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator != "=" || d.left == null || d.left.kind == NodeKind.Identifier || holdsNoCount(d.left.nodeType)) return null;
		const what = storedBorrow(fx, borrowedOf(fx, d.right));
		return what != null ? storeCause(node, what, d.left.kind == NodeKind.ArrayAccess ? "into an array element" : "into a field") : null;
	}
	if (node.kind == NodeKind.ArrayLiteral && elementHoldsNoCount(node.nodeType)) return null;
	const items = node.kind == NodeKind.ArrayLiteral ? (node.data as ArrayLiteralData).elements : (node.data as ObjectLiteralData).properties;
	for (let i = 0; i < items.length; i += 1) {
		const keys = node.kind == NodeKind.ObjectLiteral ? (node.data as ObjectLiteralData).keys : [];
		if (i < keys.length && keys[i] != "" && isCursorToReference(declaredFieldType(node.nodeType, keys[i]))) continue;
		const what = storedBorrow(fx, borrowedOf(fx, items[i]));
		if (what == null) continue;
		const into = node.kind == NodeKind.ArrayLiteral ? "into an array literal" : i < keys.length && keys[i] != "" ? "into the field '" + keys[i] + "' of an object literal" : "into an object literal";
		return storeCause(items[i], what, into);
	}
	return null;
}

function sinkStoreOf(fx: EffectWalk, call: Node): EffectCause | null {
	const sig = calledRoutineType(call);
	if (sig == null) return null;
	const shift = call.flags.has(NodeFlag.ExtCall) ? 1 : 0;
	const args = (call.data as CallExprData).arguments;
	const receiver = shift == 1 ? receiverOf(call) : null;
	if (receiver != null && sig.typeChildren.length > 0 && sig.typeChildren[0] != null && sig.typeChildren[0].kind == TypeKind.Sink) {
		const what = storedBorrow(fx, borrowedOf(fx, receiver));
		if (what != null) return storeCause(receiver, what, "into a sink parameter");
	}
	const into = receiver != null ? receiver : receiverOf(call);
	if (into != null && elementHoldsNoCount(into.nodeType)) return null;
	for (let i = 0; i < args.length; i += 1) {
		const f = i + shift < sig.typeChildren.length ? sig.typeChildren[i + shift] : null;
		if (f == null || f.kind != TypeKind.Sink || holdsNoCount(f.typeReturn)) continue;
		const what = storedBorrow(fx, borrowedOf(fx, args[i]));
		if (what != null) return storeCause(args[i], what, "into a sink parameter");
	}
	return null;
}

// A callee reached with a borrowed argument stores it when its body, or the body of an override
// the call may dispatch to, stores that parameter, as the task would store the argument itself.
function viewArgEffect(fx: EffectWalk, call: Node): EffectCause | null {
	const callee = (call.data as CallExprData).callee;
	const sym = isSuperCall(callee) ? callee!.resolvedSym : call.resolvedSym;
	if (!isRoutine(sym)) return null;
	const shift = call.flags.has(NodeFlag.ExtCall) ? 1 : 0;
	const actorPidNotView = isMessageToAnotherActor(call);
	const passed: (Node | null)[] = shift == 1 ? [actorPidNotView ? null : receiverOf(call)] : [];
	for (const a of (call.data as CallExprData).arguments) passed.push(a);
	const name = callee != null && callee.kind == NodeKind.MemberExpr ? (callee.data as MemberExprData).property : isSuperCall(callee) ? "super" : sym!.name;
	if (shift == 0 && !actorPidNotView && isExternalRoutine(sym!) && unpackDecl(sym!.declNode) != null && unpackDecl(sym!.declNode)!.kind == NodeKind.MethodDecl) {
		const recv = receiverOf(call);
		const what = recv != null ? borrowedOf(fx, recv) ?? heldBorrow(fx, recv) : null;
		if (what != null) return lentToForeign(call, what, name, "as its receiver");
	}
	const targets: Symbol[] = [sym!];
	const entry = dispatchEntryFor(fx.registry, sym!);
	if (entry != null && !entry.overloaded) {
		for (const o of overridesSeen(fx, entry.classSym, entry.methodName)) targets.push(o.sym);
	}
	return passedViewEffect(fx, call, passed, targets, name);
}

function newViewArgEffect(fx: EffectWalk, newNode: Node): EffectCause | null {
	const d = newNode.data as NewExprData;
	const classSym = d.newCallee.resolvedSym;
	const ctor = ctorRoutineOf(classSym);
	if (ctor == null) return null;
	const passed: (Node | null)[] = [];
	for (const a of d.newArguments) passed.push(a);
	const written = d.newCallee.kind == NodeKind.Identifier ? (d.newCallee.data as IdentifierData).name : classSym!.name;
	return passedViewEffect(fx, newNode, passed, [ctor], "new " + written);
}

function passedViewEffect(fx: EffectWalk, call: Node, passed: (Node | null)[], targets: Symbol[], name: string): EffectCause | null {
	for (let i = 0; i < passed.length; i += 1) {
		const what = borrowedOf(fx, passed[i]);
		const lent = what ?? castBorrow(fx, passed[i]);
		if (lent == null) continue;
		for (const t of targets) {
			if (isExternalRoutine(t)) {
				if (storedBorrow(fx, lent) == null && isGenericArrayByteMover(t)) continue;
				const sig = call.kind == NodeKind.CallExpr && t == targets[0] ? calledRoutineType(call) : t.symbolType;
				const formal = sig != null && i < sig.typeChildren.length ? sig.typeChildren[i] : null;
				if (!foreignTakesNothing(t, formal, passed[i]!)) return lentToForeign(call, lent, name, "through a parameter of type '" + typeNameOf(formal) + "'");
				continue;
			}
			if (what == null) continue;
			const decl = unpackDecl(t.declNode);
			const params = decl != null && routineBody(decl) != null ? routineParams(decl) : [];
			const shared = storedBorrow(fx, what) == null;
			const c = i < params.length ? paramStoreEffect(fx, t, decl!, i, params[i], shared) : null;
			if (c != null) return through(call, "passes " + borrowText(what) + " to '" + name + "'", c);
		}
	}
	return null;
}

function castBorrow(fx: EffectWalk, arg: Node | null): BorrowSource | null {
	if (arg == null) return null;
	let cur = peelConv(arg);
	if (cur.kind != NodeKind.TypeAssertion && cur.kind != NodeKind.HiddenAddr) return null;
	while (cur.kind == NodeKind.TypeAssertion || cur.kind == NodeKind.HiddenAddr) {
		cur = peelConv(cur.kind == NodeKind.TypeAssertion ? (cur.data as TypeAssertionData).asExpr : (cur.data as HiddenDerefData).expr);
	}
	return borrowedOf(fx, cur);
}

const FOREIGN_ADVICE = "C may count or write what it receives there while another thread reads the same value, so pass an explicit copy (clone or spread), or declare that parameter Readonly over value-only data when C only reads it";

function lentToForeign(call: Node, what: BorrowSource, name: string, how: string): EffectCause {
	const c = cause(call, "passes " + borrowText(what) + " to the external '" + name + "' " + how);
	return { site: c.site, text: c.text, advice: FOREIGN_ADVICE };
}

export function foreignTakesNothing(routine: Symbol, formal: Type | null, passed: Node): boolean {
	return isStdBuiltinWritingNothing(routine) || jsSlotTakesNothing(routine, formal)
		|| foreignSlotTakesNothing(formal, passed.nodeType) || elementHoldsNoCount(passed.nodeType);
}

function jsSlotTakesNothing(routine: Symbol, formal: Type | null): boolean {
	return routine.modulePath.endsWith(".jms") && formal != null && (isReadonlyView(formal) || formal.kind == TypeKind.Array);
}

function foreignSlotTakesNothing(formal: Type | null, actual: Type | null): boolean {
	if (formal == null || formal.kind == TypeKind.Var) return false;
	if (formal.kind == TypeKind.Sink || !holdsPointerByValue(formal, 0)) return true;
	if (formal.kind == TypeKind.Array) return elementsValueOnly(formal, actual);
	if (!isReadonlyView(formal)) return false;
	if (formal.kind == TypeKind.Span || formal.kind == TypeKind.Ptr) return elementsValueOnly(formal, actual);
	return formal.kind == TypeKind.Struct && formal.typeChildren.every((f: Type): boolean => isValueOnlyType(f));
}

function elementsValueOnly(formal: Type, actual: Type | null): boolean {
	let passed = actual;
	while (passed != null && (passed.kind == TypeKind.Ref || passed.kind == TypeKind.Var) && passed.typeReturn != null) passed = passed.typeReturn;
	const elem = formal.typeReturn != null && hasGenericParams(formal.typeReturn) && passed != null ? passed.typeReturn : formal.typeReturn;
	return elem != null && elem.kind != TypeKind.Void && isValueOnlyType(elem);
}

function paramStoreEffect(fx: EffectWalk, sym: Symbol, decl: Node, index: int32, name: string, shared: boolean): EffectCause | null {
	recordBodyRead(sym.modulePath);
	const tables = shared ? fx.state.paramForeignTables : fx.state.paramStoreTables;
	while (tables.length <= index) tables.push(emptyTable());
	return memoIn(fx, tables[index], sym, (): EffectCause | null => walkRoutine(fx, decl, Effect.StoresBorrowed, [name], shared));
}

function walkChildren(fx: EffectWalk, node: Node, e: Effect): EffectCause | null {
	const found: (EffectCause | null)[] = [null];
	forEachChild(node, (child: Node): void => {
		if (found[0] == null) found[0] = walkEffect(fx, child, e);
	});
	return found[0];
}

function linkedGraph(edges: string[][], typeOnly: boolean): ModuleGraph {
	const graph = createModuleGraph();
	for (const e of edges) {
		const mod = createModule(e[0]);
		mod.imports.push({ names: [], aliases: [], sourcePath: e[1], sourceSpecifier: e[1], dynamic: false, typeOnly });
		addModule(graph, mod);
	}
	return graph;
}

test "reachableFrom follows imports forward and backward in discovery order" {
	const graph = linkedGraph([["a", "b"], ["b", "c"], ["c", "b"], ["d", "a"]], false);
	assert(reachableFrom(graph, "a", false).join(",") == "a,b,c");
	assert(reachableFrom(graph, "a", true).join(",") == "a,d");
	assert(importCycleOf(graphEffectWalk(graph, ""), graph, "b").join(",") == "b,c");
}

test "reachableFrom skips type-only imports" {
	const graph = linkedGraph([["a", "b"], ["b", "c"]], true);
	assert(reachableFrom(graph, "a", false).join(",") == "a");
	assert(reachableFrom(graph, "c", true).join(",") == "c");
}
