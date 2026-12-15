// Statement Checker — Pass 3 statement validation and control flow
// Expression checking extracted to checkExprPass.ms. Uses checkerCallbacks for mutual recursion.

import { iterateThroughProxy } from "./proxy";
import { createModuleCtxRegistry } from "./instantiationState";
import { enterOwner, leaveOwner, recordConsumed, recordsConsumed } from "./bodyReads";
import { isSuperReceiver, requiresInit, noDefaultReason, hiddenHolder, refusePrivateField, refuseActorAsObject, hiddenPrivateField, declaringSymOf, befriend, unfriend, expansionFriendsOf, expansionOf, markExpansion, methodOwnerClass } from "./visibility";
import { Node, NodeKind, NodeFlag, DeclKind, SourceLocation, createNodeAt, ExprStmtData, ThrowStmtData, DeferStmtData, DecoratedDeclData, IdentifierData, BinaryExprData, MemberExprData, UnaryExprData, ArrayAccessData, VariableDeclData, TypeAssertionData, SizeofExprData, TypeAnnotationData, FunctionDeclData, FunctionExprData, ArrowFunctionData, ClassDeclData, ActorDeclData, MethodDeclData, ConstructorDeclData, PropertyDeclData, ExportDeclData, ImportDeclData, IfStmtData, WhileStmtData, ForStmtData, ForOfStmtData, ForInStmtData, DoWhileStmtData, BlockStmtData, ReturnStmtData, TryCatchStmtData, SwitchStmtData, SwitchCaseData, MatchStmtData, MatchCaseData, DestructuringDeclData, ArrayPatternData, ObjectPatternData, ObjectPatternPropData, ObjectLiteralData, ProgramData, MacroInvocationData, MacroDeclData, SpliceManyData, StringLiteralData, CallExprData, AwaitExprData, TestDeclData, AssertStmtData, HiddenStdConvData, TypeAliasDeclData, Type, TypeKind, Symbol, SymbolKind, SymbolState, SpreadExprData, BooleanLiteralData, BuiltinKind, BreakStmtData, ContinueStmtData } from "../ast/node";
import { linkFlags, linkObjects } from "../utils/linkState";

import { iterableElemType, asyncIteratorYield, errorType, stringType, booleanType, inferredType, noneType, isUnresolvedType, propagateReadonlyView, isReadonlyView, float64Type, voidType, nullType, createClosureType, closureStorageType, withoutUnowned, withoutOwned, createPromise, typeDisplayName, isAwaitable, isAffineAwaitable, awaitedType, asyncBodyType, isResult, detectUnionDiscriminant, collectStringDiscriminantValues, destrPositionalElemType, destrIterates, destrNamedFieldType, destrRestElemType, destrObjectRestType, destrDefaultedType, PEEL_MAX_DEPTH, isMaybeType, peelToStructOrUnion, hasGenericParams, createArray, substituteParams, unwrapRef, numberType, findViewType, viewShown, ownedAlternativeOf, getProperty, declGenericParams, duVariantMark, duVariantsFrom, peelTransparentInstance, withoutReadonlyView, symGenericParams, classParentOf, classDeclaredParentOf, isOutParam, typedArrayElement, createSpan, isPlainDataType, heldForProcess } from "./types";
import { AffineTracker, saveConsumeState, restoreConsumeState, collectNewConsumes, mergeConsumeBranches, isConsumedName, removeConsumedName, symbolConsumeKey, leaveConsumeScope, markConsumedName, isMovedKey, MOVED_PREFIX } from "./spawnAffinity";
import { Scope, ScopeKind, classDeclNodeOf, defineSymbol, lookupSymbol, lookupLocal, isFrameValue, makeSymbol, openScope, closeScope, addSymbolToScope, setFlag, hasFlag, noInitFlag, markConsumed, SymbolFlag, globalScope, moduleScopeSymbols, RoutineFlag, routineFlagSet, NamedSymbol, parentClassSymOf, isDeclaredCompileTime } from "./symbol";
import { findAllExtensionsByName, getExtFnType, getExtTypeName, isStaticExtensionFlag, markUsedIn, CheckerContext, CheckerError, startDispatchCapture, endDispatchCapture, isExportedBy, isPreludeExport, CancelCtx, addRuntimeConverter, JsImportEntry, createContext, createContextWithCache, createModuleContextWithCache, addError, addFatalError, addWarning, addWarningRange, addHintRange, hasErrors, errorCount, createExtensionRegistry, registerExtension, reexportExt, ExtensionMethod, ExportRegistry, ExportedSymInfo, registerModuleExports, findModuleExports, buildExportInfo, collectExports, isCancelled, stopForInput, isGenericFn, sgRecordSym, isEngineCheckMode, dispatchOverriddenEntry, dispatchDeclaredEntry, DispMethodEntry, isLifecycleHookName, getExtReceiverType, stampOwner, nextDisamb, stdSymbol, createExportRegistry, createLayeredExtensionRegistry, exportedExtensionLayer, extensionsOf, ExtensionRegistry, filterExtsByReceiverType, hasAccessor, extDeclaresReceiver, dispatchMethodOf, instantiationOf } from "./context";
import { collectFunction, collectClass, collectActor, collectInterface, collectStruct, collectEnumDecl, collectTypeAlias, collectExtern, collectMacro, collectExport, collectDecorated, collectVariable, mintClass, fillClass, mintActor, fillActor, collectTopLevel, collectTopLevelStmt, isComptimeNodeAliasDecl, defineOrError, declSymbol, registerConverter, getDeclName, classMemberDecl, declOfStatement } from "./collectPass";
import { IdentCache, createIdentCache, getIdentId } from "./idents";
import { Module, ModuleGraph, createModuleGraph, createModule } from "../module/graph";
import { readFile, writeFile, ensureDir, isFile, removeAll } from "std/fs";
import { env, cwd } from "std/process";
import { definesForBackend } from "../parser/context";
import { DefineTable, createDefineTable, defineSymbol as defineBuildSymbol } from "../compiler/defines";
import { backendName, backendOfExtension } from "../module/resolver";
import { resolveRuntimeDir, isBuiltinStubHeader } from "../utils/path";
import { join, normalize, isAbsolute } from "std/fs/path";
import { defaultGlobalImports, modulePasses, ModulePassState } from "./prelude";
import { setOuterProgramForComptime, setOuterCheckContext, clearOuterCheckContext, getComptimeOuterCtx, ComptimeOuterCtx } from "../compiler/meta/callbacks";
import { isAssignable, nonNullMemberOfNullable, sameType, sinkModeDiffers, fieldReprMismatch, explainMemberPrefix, holdsMembersOf } from "./compat";
import { fillForwardSymbol, resolveDeclarations, resolveAnnotation, resolveTypeAlias, resolveInterface, resolveClass, resolveActor, resolveExtern, resolveFunction, refuseHookInferredReturn, resolveTypeExpr, ensureShaped, defineTypeParams, refuseNestedView, refuseUnownedPosition, refuseUsedSuspendingViewParams, annotatedType, operandAt, predicateReturnOf, declAnnotationLocation, returnedSpan } from "./resolvePass";
import { monoBaseName } from "../monomorphize/registry";
import { takeUnits, putUnits, membersOf } from "./unitsInCheck";
import { lookupModuleCtx, registerModuleCtx, enterModuleCheck, leaveModuleCheck, forgetInstances, preludeBodyCtx, instantiateParentClass, pickBodyCtx, lookupModuleProgram, declareLocalGeneric, takeLocalInstances, declaresUserHook, mintCtorVariants } from "./instantiate";
import { startCtorCapture, endCtorCapture, isCtorSignature, isRefusedActorBody } from "./ctorRoutine";
import { noteCtorSunkParams, settleCtorSunkParams } from "./ctorSunkParams";
import { decoratorNamed, isWasmPlacementStmt } from "./decoratorHelpers";
import { isComputedGotoMark, computedGotoMarks, isRegisteredMark, refuseComputedGotoMisuse, refuseComputedGotoDecorator } from "./computedGoto";
import { getModuleDir, appendFlag } from "../utils/string";
import { bindFlowGraph } from "../binder/index";
import { bindContainerNames, bindModuleNames, bindTemplateBodyNames, releaseNames, paramSymbol, genericBodyOutsideReads } from "./bindNames";
import { getFlowTypeOfReference, isEndOfBodyReachable, isPostSuperFlowNode } from "./flow";
import { FlowMemos } from "./flowMemos";
import { analyzeParamMutations } from "./paramMutationAnalysis";
import { checkViewBorrows, prepareResultReach } from "./varPartitions";
import { checkMovesIn } from "./moveCheck";
import { listMovePaths } from "./movePathsList";
import { checkActorHookEffects, runDeferredEffectChecks, deferredEffectMark, settleDeferredChecksSince } from "./effects";
import { checkPointerEscapes } from "./pointerAddress";
import { splitCcFlags, quoteCcArg } from "../utils/commandLine";
import { REST_NOT_LAST, checkExpr, checkDefaultInParamScope, carryDefaults, checkComptimeStmt, refuseFallingOffEnd, refuseBareAsyncReturn, formatTypeBrief, awaitReturnedPromise, awaitOperand, checkGeneratorReturn, checkBareReturn, giveBareReturnsNull, refuseReturnedPromise, readIsDeferred, usedBeforeDeclaration, enterOwnInitializer, exitOwnInitializer, returnsFromAsyncBody, jsxTagPath, recordJsxTagSym, insideObjectLiteralFunction } from "./checkExprPass";
import { engineNodeVirtualKeyType, resolveBorrow, checkEnumExhaustiveness, checkDuplicatePatterns, engineIsCompileErrorSentinel, engineReturnMarshalsToNode, estimateExprEndCol, foldComptimeNodeAliasArgs, macroDepthExceeded, resolveCalleeIdent, rewriteCallAsMacroInvocation, stampCallSite, spliceEndsInValue, unwrapSpliceManyAtExpr, hoistedPrefixSyms, bindRefsTo, coversEveryLiteral, mustCoverEveryValue, reportUncoveredMatch, checkPropagatedErrorAgainst, invokedMacroSym, isDirectiveInvocation, macroDeclOf, markNamesUsed, adoptExpansionResult, foldUserOperatorConstant, typeTraitOf, takeDefaultArgTemps, refusesTypeArm, refuseUnwrittenOut, awaitReturnedThenable, raisedOperand, carriesLength, checkOverloadSets } from "./callResolve";
import { gensymSplicePrefix, rewindTemplateGensym, beginGensymUnit, templateGensymMark } from "./template";
import { attachAsyncGeneratorDriver } from "./fit";
import { widenArrayBrand, releaseOwnedRead, convertStoredUnionRead, storedTypeOfNullRead, fitNode, fitViewLocal, wrapInConv, joinBranchTypes, fitJoinedBranch, settleYields, valueOfInPlace, ReadNeed, refuseFunctionTruthiness, checkSwitchCase, kindArmHandled, offersProtocol, widenNumberLiteral, projectNarrowedRead, comparedUnion, widenToSlotUnion, readInStoredLayout, refuseUninstantiatedGenericValue, refuseGenericRoutineBinding, isGeneratorRoutine } from "./fit";
import { checkActorMethodModuleState, checkActorNonisolatedField, checkActorStoredClosures, checkActorReplies, checkActorStaticField, checkWasmFunctions, dropsJsSideCode, isJsSideCode } from "./sendable";
import { DispatchRegistry, createDispatchRegistry, copyDispatchRegistry } from "./dispatchRegistry";
import { replayDispatchRecords } from "./context";
import type { HostRoutines } from "../raiser/hostRegistry";
import { preludePackKey, preludePackStamp, tryLoadPreludePack, writePreludePack, PreludeTables, replayPreludeTables } from "./preludePack";
import { boundModuleCtx, callApplyDecorators, callApplyModulePasses, callDecoratorDefers, callExpandMacroInvocation, callApplyDecoratedStmt, registerCheckStmt, registerCheckFunctionBody, registerCheckLocalInstance, registerCheckActorInstance, registerDemandReturn, registerDemandBinding, registerDemandField, registerSelfReadType, registerUndefinedVariableMessage } from "./checkerCallbacks";
import "./instantiate"; // side-effect: registers instantiateGenericFunction callback
import { isLetter, isAlphanumeric } from "../lexer/chars";
import { forEachChild, literalHeldClosures } from "../ast/visitor";
import { reportConverterCycles } from "./converterCycle";
import { parseSource } from "../parser/statements/validation";
import { BreakState, InitTracker, createInitTracker, markInitialized, saveInitState, restoreInitState, breaksBlock, mergeInitBranches, collectNewInits, isAlwaysTrue, varDecl, isOutParamName } from "./initTracker";

// ===== PARALOCK Phase 1: Scope-Exit Affine Check =====

// Called before each closeScope(). Walks all symbols in the scope, and for
// every binding whose static type is a affine Promise<T>, verifies it has been
// consumed. Unconsumed bindings produce an R1/E2 error.
//
// Consumption is recorded in two channels:
//   1. The AffineTracker.consumed list (branch-aware, path-sensitive, keyed by
//      symbolConsumeKey which distinguishes shadowed bindings).
//   2. The SymbolFlag.Consumed bit (promoted once consumption is observed anywhere).
// Either channel satisfies the scope-exit check. After verification, we purge
// the key from the tracker so it doesn't pollute outer scopes.
//
// Lives here (not in spawnAffinity.ms) to avoid a cycle with context.ms:
// spawnAffinity stays pure data/logic; the checker-facing glue belongs in
// the pass that owns the scope lifecycle.
function checkAffineConsumption(ctx: CheckerContext, scope: Cursor<Scope>, tracker: AffineTracker): void {
	for (const sym of scope.symbols.values()) {
		if (sym != null && sym.symbolType != null && isAffineAwaitable(sym.symbolType)) {
			const key = symbolConsumeKey(sym);
			const consumed = hasFlag(sym, SymbolFlag.Consumed) || isConsumedName(tracker, key);
			if (!consumed) {
				const loc = sym.location;
				const line = loc != null ? loc.line : 0;
				const col = loc != null ? loc.column : 0;
				addError(ctx,
					`affine Promise '${sym.name}' from spawn(...) is never awaited; every spawn result must be consumed before its scope exits (PARALOCK R1/E2)`,
					line, col);
			} else {
				// Promote tracker evidence to symbol flag for cross-scope visibility
				markConsumed(sym);
			}
			// Purge this key from the tracker — the binding is about to go out of
			// scope. The key is unique per declaration site so this only removes
			// entries for THIS symbol, leaving any shadowed outer binding intact.
			removeConsumedName(tracker, key);
		}
	}
}

// ===== PARALOCK Phase 1: Loop Reuse Detection =====

// Walks the parent scope chain to collect consume keys of every currently-visible
// affine-Promise binding. Used by loop reuse detection to identify handles declared
// OUTSIDE a loop body — consuming such a handle inside the body would reuse an
// already-awaited value on iteration N+1.
function collectVisibleSpawnKeys(scope: Cursor<Scope>): string[] {
	const result: string[] = [];
	let s = scope;
	while (s != null) {
		for (const sym of s.symbols.values()) {
			if (sym != null && sym.symbolType != null && isAffineAwaitable(sym.symbolType)) {
				result.push(symbolConsumeKey(sym));
			}
		}
		s = s.parent;
	}
	return result;
}

// Extract the name portion of a consume key ("name:line:col" → "name").
function consumeKeyName(key: string): string {
	let i = 0;
	while (i < key.byteLength) {
		if (key.charAt(i) == ":") return key.slice(0, i);
		i = i + 1;
	}
	return key;
}

// After walking a loop body, flag any consumption of a handle declared in an
// outer scope. The body can legitimately consume inner handles (scope-exit
// check catches those), but an outer handle consumed inside a loop body would
// be reused on the next iteration. Reports each offender once.
function detectLoopReuse(ctx: CheckerContext, outerKeys: string[], bodyStartState: int32, line: int32, col: int32): void {
	const newConsumes = collectNewConsumes(ctx.affineTracker, bodyStartState);
	for (const key of newConsumes) {
		for (const outerKey of outerKeys) {
			if (key == outerKey) {
				addError(ctx,
					`affine Promise '${consumeKeyName(key)}' from spawn(...) is consumed inside a loop body; iteration N+1 would reuse an already-awaited handle. Move the spawn inside the loop, or await outside it (PARALOCK R1/E3)`,
					line, col);
				break;
			}
		}
	}
}

// A loop body may run again, so a binding declared outside it and moved inside it is
// used after its move on the next iteration; the move also reaches the code after the loop.
function leaveLoopConsumeScope(ctx: CheckerContext, snap: int32, loop: Node, body: Node): void {
	const moved = collectNewConsumes(ctx.affineTracker, snap).filter(isMovedKey);
	leaveConsumeScope(ctx.affineTracker, snap);
	for (const key of moved) {
		const declKey = key.slice(MOVED_PREFIX.length);
		const name = consumeKeyName(declKey);
		const outer = lookupSymbol(ctx.table, name);
		if (outer == null || symbolConsumeKey(outer) != declKey) continue;
		if (breaksBlock(body) == BreakState.BsNone) {
			addError(ctx, `'${name}' is moved inside a loop, so the next iteration uses it after the move (PARALOCK E24)`, loop.location.line, loop.location.column);
		}
		markConsumedName(ctx.affineTracker, key);
	}
}

// PARALOCK Phase 9 E40: direct `await spawn(...)` inside a loop body serializes
// the fan-out — each iteration blocks before the next spawn starts. Warning,
// not error: retry-style loops legitimately await inline (E40 catalog row).
// Stops at closure boundaries (deferred execution is not per-iteration
// sequential) and at nested loops (each loop runs its own scan).
function detectSequentialAwaitSpawn(ctx: CheckerContext, node: Node): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.FunctionDecl | NodeKind.FunctionExpr | NodeKind.ArrowFunction => {},
		NodeKind.WhileStmt | NodeKind.ForStmt | NodeKind.ForOfStmt | NodeKind.ForInStmt | NodeKind.DoWhileStmt => {},
		NodeKind.AwaitExpr => {
			const d = node.data as AwaitExprData;
			if (d.awaitArg != null && d.awaitArg.kind == NodeKind.CallExpr
				&& d.awaitArg.resolvedSym != null && d.awaitArg.resolvedSym.builtinKind == BuiltinKind.PromiseSpawn) {
				addWarning(ctx, "sequential 'await spawn(...)' inside a loop — each iteration blocks before the next spawn starts; collect handles first, then 'await Promise.all(handles)' after the loop (PARALOCK E40/E41)", node.location.line, node.location.column);
			}
			forEachChild(node, (child: Node): void => { detectSequentialAwaitSpawn(ctx, child); });
		},
		_ => { forEachChild(node, (child: Node): void => { detectSequentialAwaitSpawn(ctx, child); }); },
	};
}

// As in the reference, a statement-position function decl is a
// closure candidate like a lambda — rebind as `const name = function-expr` so
// capture detection/lifting reuse the FunctionExpr path (decl-before-use).
function rewriteNestedFunctionDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as FunctionDeclData;
	const fnExpr = createNodeAt(NodeKind.FunctionExpr, { funcExprParams: d.params, funcExprParamTypes: d.fnParamTypes, funcExprBody: d.fnBody, funcExprFlags: d.fnFlags, funcExprReturnType: d.fnReturnType, funcExprDefaults: d.fnDefaults }, node.location);
	// Synthesize the fn-type annotation so checkVariableDecl's self-ref
	// pre-registration fires (it requires a declared type) — recursion parity.
	let fnAnnot = "";
	let allTyped = d.fnReturnType != "";
	for (const pt of d.fnParamTypes) {
		if (pt == "") { allTyped = false; break; }
	}
	if (allTyped) {
		let parts = "";
		let pi = 0;
		while (pi < d.params.length) {
			if (pi > 0) parts = parts + ", ";
			parts = parts + d.params[pi] + ": " + d.fnParamTypes[pi];
			pi = pi + 1;
		}
		fnAnnot = "(" + parts + ") => " + d.fnReturnType;
	}
	fnExpr.typeExpr = node.typeExpr;
	fnExpr.typeExprs = node.typeExprs;
	fnExpr.paramLocations = node.paramLocations;
	node.typeExpr = null;
	node.typeExprs = null;
	const annotation = fnAnnot != "" ? signatureTypeOf(fnExpr, ctx) : null;
	if (annotation != null) {
		const operand = createNodeAt(NodeKind.Identifier, { name: fnAnnot } as IdentifierData, node.location);
		operand.nodeType = annotation;
		operand.flags = operand.flags.incl(NodeFlag.BoundSym);
		node.typeExpr = operand;
	}
	node.kind = NodeKind.VariableDecl;
	node.data = { declName: d.fnName, declType: fnAnnot, initializer: fnExpr, declKind: DeclKind.Const, nameLocation: d.nameLocation };
}

// The reference enters type symbols into the CURRENT scope (NIM-REF CK-6); collectPass only
// registers module-level declarations, so until local declarations are lifted
// per-block a non-module decl must fail LOUD at the decl — a missed one either
// dies at the use site, links against nothing (extern), or silently binds a
// same-named outer symbol (wrong answer, backend-divergent).
function rejectLocalDecl(ctx: CheckerContext, node: Node, what: string): boolean {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) return false;
	addError(ctx, "local " + what + " '" + getDeclName(node) + "' is not supported yet - move the declaration to module level", node.location.line, node.location.column);
	return true;
}

// The reference registers a local type into the current scope at its point of
// semantic analysis (NIM-REF CK-6) and resolves the right side in that same scope. Reusing the module-level
// collect+resolve pair here does exactly that, because defineSymbol targets
// table.current. Generic and discriminated-union aliases still go through the
// instantiation machinery keyed on module-level decls, so they stay gated.
function checkTypeAliasStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) return;
	const d = node.data as TypeAliasDeclData;
	if (d.discriminantName != "" || (d.aliasGenericParams != null && d.aliasGenericParams != "")) {
		rejectLocalDecl(ctx, node, "type alias");
		return;
	}
	collectTypeAlias(ctx, node);
	resolveTypeAlias(ctx, node);
}

// Same current-scope registration as checkTypeAliasStmt, with one extra gate the
// alias path does not need: interfaces/structs EMIT a C struct keyed by bare name
// (genObjectType: mangle(typeName) + "#ifndef name_DEFINED"), so a local decl is
// only admitted when its name is unique module-wide — a shadowing or sibling
// duplicate would silently merge into whichever definition emitted first.
// A local type that EMITS (struct, enum) is admitted only when its name is free
// module-wide: C keys both the emitted symbol and its include guard by the bare
// name, so a shadow or a sibling-scope duplicate would silently collapse into
// whichever definition was emitted first. Shadowing stays rejected until
// mangling keys on symbol identity (NIM-REF CK-6).
function claimLocalTypeName(ctx: CheckerContext, node: Node, what: string): boolean {
	const name = getDeclName(node);
	if (lookupSymbol(ctx.table, name) != null || ctx.localTypeNames.get(name) != null) {
		rejectLocalDecl(ctx, node, what);
		return false;
	}
	ctx.localTypeNames.set(name, true);
	return true;
}

function checkStructLikeStmt(ctx: CheckerContext, node: Node, what: string): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) return;
	if (!claimLocalTypeName(ctx, node, what)) return;
	if (node.kind == NodeKind.InterfaceDecl) {
		collectInterface(ctx, node);
	} else {
		collectStruct(ctx, node);
	}
	resolveInterface(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
}

// Classes carry the full three-pass treatment (collect builds the symbol and its
// members, resolve shapes the fields, check validates the bodies) and the lift
// matters most here: ctorLower and methodToFunction walk programStmts only, so
// an unlifted local class would reach codegen with no _init and no methods.
function checkClassStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) {
		checkClassDecl(ctx, node);
		return;
	}
	let after: Node[] = [];
	const minted = node.resolvedSym;
	if (minted != null && hasFlag(minted, SymbolFlag.Forward)) {
		fillForwardSymbol(ctx, minted);
	} else if (!claimLocalTypeName(ctx, node, "class")) {
		return;
	} else if (callDecoratorDefers(ctx, node)) {
		mintClass(ctx, node);
		after = applyNestedDecorators(ctx, node);
		fillClass(ctx, node);
	} else {
		collectClass(ctx, node);
	}
	resolveClass(ctx, node);
	checkClassDecl(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
	hoistNestedInits(ctx, after);
}

// Enums need no resolve step — collectEnumDecl builds the member list and values
// eagerly — but they DO emit (typedef + per-member #define), so they lift too.
function checkEnumStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) return;
	if (!claimLocalTypeName(ctx, node, "enum")) return;
	collectEnumDecl(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
}

// A macro emits nothing, but its symbol must be in scope before its first
// invocation is checked; collectMacro is what defines it.
function checkMacroStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) {
		checkMacroDecl(ctx, node);
		return;
	}
	if (!claimLocalTypeName(ctx, node, "macro")) return;
	collectMacro(ctx, node);
	if (node.resolvedSym != null) ensureShaped(node.resolvedSym, ctx);
	checkMacroDecl(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
}

// Actors follow the class shape — collect, resolve, check, lift — because
// actorLower rebuilds programStmts to wire the mailbox and the dispatch table,
// and only sees what is there.
function checkActorStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) {
		checkActorDecl(ctx, node);
		return;
	}
	let after: Node[] = [];
	const minted = node.resolvedSym;
	if (minted != null && hasFlag(minted, SymbolFlag.Forward)) {
		fillForwardSymbol(ctx, minted);
	} else if (!claimLocalTypeName(ctx, node, "actor")) {
		return;
	} else if (callDecoratorDefers(ctx, node)) {
		mintActor(ctx, node);
		after = applyNestedDecorators(ctx, node);
		fillActor(ctx, node);
	} else {
		collectActor(ctx, node);
	}
	resolveActor(ctx, node);
	checkActorDecl(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
	hoistNestedInits(ctx, after);
}

function checkActorInstance(ctx: CheckerContext, node: Node, declared: (sym: Symbol) => void): Symbol {
	mintActor(ctx, node);
	const sym = node.resolvedSym;
	if (sym == null) throw new Error(`internal: the actor instance '${(node.data as ActorDeclData).actorName}' declared no symbol`);
	declared(sym);
	fillActor(ctx, node);
	resolveActor(ctx, node);
	checkActorDecl(ctx, node);
	return sym;
}

function localTypeDeclOf(stmt: Node): Node {
	let node = stmt;
	if (node.kind == NodeKind.DecoratedDecl) node = (node.data as DecoratedDeclData).decoratedNode;
	if (node == null) return null as unknown as Node;
	if (node.kind == NodeKind.ClassDecl || node.kind == NodeKind.ActorDecl) return node;
	return null as unknown as Node;
}

function mintDecoratedLocalType(ctx: CheckerContext, stmt: Node): boolean {
	const decl = localTypeDeclOf(stmt);
	if (decl == null || decl == stmt) return true;
	const isActor = decl.kind == NodeKind.ActorDecl;
	if (!claimLocalTypeName(ctx, decl, isActor ? "actor" : "class")) return false;
	if (isActor) {
		mintActor(ctx, decl);
	} else {
		mintClass(ctx, decl);
	}
	const sym = decl.resolvedSym;
	if (sym != null) setFlag(sym, SymbolFlag.Forward);
	return true;
}

function applyNestedDecorators(ctx: CheckerContext, node: Node): Node[] {
	const after: Node[] = [];
	const declared = localTypeDeclOf(node);
	const sym = declared != null ? declared.resolvedSym : null;
	const rewritten = callApplyDecoratedStmt(ctx, node, after);
	if (rewritten != node) {
		node.kind = rewritten.kind;
		node.data = rewritten.data;
		if (rewritten.location != null) node.location = rewritten.location;
		node.nodeType = null as unknown as Type;
		node.resolvedSym = sym;
		if (sym != null) sym.declNode = node;
		node.flags = rewritten.flags;
		node.variantSlot = rewritten.variantSlot;
	}
	return after;
}

function hoistNestedInits(ctx: CheckerContext, inits: Node[]): void {
	for (const s of inits) {
		checkStmt(ctx, s);
		ctx.pendingTrailing.push(s);
	}
}

function checkDecoratedStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	const local = k != ScopeKind.Module && k != ScopeKind.Global;
	let after: Node[] = [];
	if (local && node.kind == NodeKind.DecoratedDecl) refuseComputedGotoDecorator(ctx, (node.data as DecoratedDeclData).decorators);
	const inlineDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "inline") : null;
	if (inlineDec != null) addError(ctx, "@inline applies to a module-level function", inlineDec.location.line, inlineDec.location.column);
	const threadDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "threadLocal") : null;
	if (threadDec != null) addError(ctx, "@threadLocal applies to a module-level let", threadDec.location.line, threadDec.location.column);
	const intDefineDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "intDefine") : null;
	if (intDefineDec != null) addError(ctx, "@intDefine applies to a module-level const", intDefineDec.location.line, intDefineDec.location.column);
	const exportDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "exportName") : null;
	if (exportDec != null) addError(ctx, "@exportName applies to a module-level function, let, const or struct", exportDec.location.line, exportDec.location.column);
	const wasmDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "wasm") : null;
	if (wasmDec != null) addError(ctx, "@wasm applies to an exported module-level function", wasmDec.location.line, wasmDec.location.column);
	const declDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "codegenDecl") : null;
	if (declDec != null) addError(ctx, "@codegenDecl applies to a module-level function or let", declDec.location.line, declDec.location.column);
	const checksDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "checks") : null;
	if (checksDec != null) addError(ctx, "@checks(false) applies to a module-level function", checksDec.location.line, checksDec.location.column);
	const errorDec = local && node.kind == NodeKind.DecoratedDecl ? decoratorNamed((node.data as DecoratedDeclData).decorators, "error") : null;
	if (errorDec != null) addError(ctx, "@error applies to a module-level onCopy extension", errorDec.location.line, errorDec.location.column);
	if (local && callDecoratorDefers(ctx, node)) {
		if (!mintDecoratedLocalType(ctx, node)) return;
		after = applyNestedDecorators(ctx, node);
	}
	if (node.kind == NodeKind.DecoratedDecl) {
		const inner = (node.data as DecoratedDeclData).decoratedNode;
		if (inner != null) checkStmt(ctx, inner);
		const noInitDec = decoratorNamed((node.data as DecoratedDeclData).decorators, "noInit");
		if (noInitDec != null) acceptNoInit(ctx, noInitDec, node, inner, local);
	} else {
		checkStmt(ctx, node);
	}
	hoistNestedInits(ctx, after);
}

// `@noInit let x: T;` leaves the local's storage unwritten (reference: sfNoInit). Only a value with nothing to
// destroy may start that way, because a counted or hooked value read before its first store is a wild release.
// The author owns the first store, so the read-before-assigned check treats the name as written.
function acceptNoInit(ctx: CheckerContext, dec: Node, wrapper: Node, inner: Node | null, local: boolean): void {
	const at = dec.location;
	if (!local || inner == null || inner.kind != NodeKind.VariableDecl) {
		addError(ctx, "@noInit applies to a local let", at.line, at.column);
		return;
	}
	const d = inner.data as VariableDeclData;
	if ((dec.data as MacroInvocationData).macroArgs.length > 0) {
		addError(ctx, "@noInit takes no arguments", at.line, at.column);
	} else if (d.declKind != DeclKind.Let || d.initializer != null) {
		addError(ctx, `@noInit applies to a let with no initializer: '${d.declName}' is left unwritten, so a value would contradict it`, at.line, at.column);
	}
	const sym = inner.resolvedSym;
	if (sym == null || sym.symbolType == null) return;
	if (!isPlainDataType(sym.symbolType, (owner: Type): boolean => declaresUserHook(instantiationOf(ctx), owner))) {
		addError(ctx, `'${d.declName}' is @noInit and cannot hold ${typeDisplayName(sym.symbolType)}: a value that owns memory or runs a hook must be initialised, so it holds numbers, booleans, enums, Ptr<T> or a struct or array of those`, at.line, at.column);
		return;
	}
	setFlag(sym, noInitFlag);
	markInitialized(ctx.initTracker, d.declName);
	wrapper.kind = inner.kind;
	wrapper.data = inner.data;
	wrapper.location = inner.location;
	wrapper.nodeType = inner.nodeType;
	wrapper.resolvedSym = sym;
	sym.declNode = wrapper;
	wrapper.flags = inner.flags;
	wrapper.variantSlot = inner.variantSlot;
}

// An extern binds a bare C name — nativeName defaults to the identifier itself —
// so two siblings sharing a name would emit one prototype and silently pick a
// signature; the same module-wide uniqueness gate as the emitting type kinds
// keeps that out. Nothing here defines a type (genExternDecl only forward-declares
// opaque class/type kinds), but the lift is still required: prototypes are emitted
// from the module-level walk, so an unlifted extern links against nothing.
function checkExternStmt(ctx: CheckerContext, node: Node): void {
	const k = ctx.table.current.scopeKind;
	if (k == ScopeKind.Module || k == ScopeKind.Global) {
		const sym = node.resolvedSym;
		if (sym != null) refuseThreadLocalShape(ctx, sym, sym.symbolType, node.location);
		return;
	}
	if (!claimLocalTypeName(ctx, node, "extern")) return;
	collectExtern(ctx, node);
	resolveExtern(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
}

// An extern function arrives as a FunctionDecl carrying the flag, not as an
// ExternDecl, and must never reach rewriteNestedFunctionDecl: it has no body to
// turn into a closure.
function checkExternFunctionStmt(ctx: CheckerContext, node: Node): void {
	if (!claimLocalTypeName(ctx, node, "extern function")) return;
	collectFunction(ctx, node);
	resolveFunction(ctx, node);
	ctx.pendingLocalTypeDecls.push(node);
}

function declaresLifecycleHook(node: Node): boolean {
	const d = node.data as FunctionDeclData;
	return isLifecycleHookName(d.fnName) && getExtReceiverType(d.fnFlags) != "";
}

function checkLocalHookDecl(ctx: CheckerContext, node: Node): void {
	collectFunction(ctx, node);
	resolveFunction(ctx, node);
	const saved = ctx.hookBodyBoundary;
	openScope(ctx.table, ScopeKind.Block);
	ctx.hookBodyBoundary = ctx.table.current;
	checkFunctionDecl(ctx, node);
	closeScope(ctx.table);
	ctx.hookBodyBoundary = saved;
}

// ===== Statement Checker =====

// A macro in statement position that returned SpliceMany: every element is a
// statement, none is a value. Declarations that appear this way missed the
// collect pass (it walked the original programStmts before the macro ran), so
// each element is collected here — without collectVariable + SymbolFlag.Global
// the use-sites emit unmangled names while the declarations emit mangled ones,
// and the C does not link. The prefix is then checked and hoisted into the
// enclosing statement list (pendingHoisted + drainHoisted insert it before the
// call site); the LAST element replaces the ExprStmt in place. An empty splice
// is a no-op (an empty block), matching the benign-expression contract.
function collectSplicedDecl(ctx: CheckerContext, node: Node): void {
	match (node.kind) {
		NodeKind.FunctionDecl => collectFunction(ctx, node),
		NodeKind.ClassDecl => collectClass(ctx, node),
		NodeKind.ActorDecl => collectActor(ctx, node),
		NodeKind.InterfaceDecl => collectInterface(ctx, node),
		NodeKind.StructDecl => collectStruct(ctx, node),
		NodeKind.EnumDecl => collectEnumDecl(ctx, node),
		NodeKind.TypeAliasDecl => collectTypeAlias(ctx, node),
		NodeKind.ExternDecl => collectExtern(ctx, node),
		NodeKind.MacroDecl => collectMacro(ctx, node),
		NodeKind.ExportDecl => collectExport(ctx, node),
		NodeKind.DecoratedDecl => collectDecorated(ctx, node),
		NodeKind.VariableDecl => {
			collectVariable(ctx, node);
			const gSym = lookupLocal(ctx.table, (node.data as VariableDeclData).declName);
			if (gSym != null) setFlag(gSym, SymbolFlag.Global);
		},
		_ => {},
	};
}

function spliceStmtMany(ctx: CheckerContext, node: Node, splice: Node): void {
	const friends = expansionFriendsOf(ctx, splice);
	if (friends.length == 0) {
		spliceStmtManyNode(ctx, node, splice);
		return;
	}
	const scope = befriend(ctx, friends);
	spliceStmtManyNode(ctx, node, splice);
	unfriend(scope, friends);
}

function spliceStmtManyNode(ctx: CheckerContext, node: Node, splice: Node): void {
	const sd = splice.data as SpliceManyData;
	if (ctx.condEvalDepth > 0) {
		addError(ctx, "macro emits statements at a conditionally evaluated position: they would run even when this branch does not — give the call its own statement",
			node.location.line, node.location.column);
		return;
	}
	if (sd.spliceNodes.length == 0) {
		node.kind = NodeKind.BlockStmt;
		node.data = { statements: [] } as BlockStmtData;
		return;
	}
	if (spliceEndsInValue(splice)) {
		const value = unwrapSpliceManyAtExpr(ctx, node, splice);
		const prefixSyms = hoistedPrefixSyms(splice);
		(node.data as ExprStmtData).expr = value;
		checkStmt(ctx, node);
		bindRefsTo(value, prefixSyms);
		return;
	}
	const lastIdx = sd.spliceNodes.length - 1;
	const last = sd.spliceNodes[lastIdx];
	for (const stmt of sd.spliceNodes) stampCallSite(stmt, node.location);
	const prefix: Node[] = [];
	for (let c = 0; c < lastIdx; c += 1) {
		collectSplicedDecl(ctx, sd.spliceNodes[c]);
		prefix.push(sd.spliceNodes[c]);
	}
	adoptExpansionResult(node, last);
	collectSplicedDecl(ctx, node);
	for (const stmt of prefix) {
		checkStmt(ctx, stmt);
		ctx.pendingHoisted.push(stmt);
	}
	checkStmt(ctx, node);
}

export function checkStmt(ctx: CheckerContext, node: Node): void {
	const friends = expansionFriendsOf(ctx, node);
	if (friends.length == 0) {
		checkStmtNode(ctx, node);
		return;
	}
	const scope = befriend(ctx, friends);
	checkStmtNode(ctx, node);
	unfriend(scope, friends);
}

function checkStmtNode(ctx: CheckerContext, node: Node): void {
	const recordsWereOff = ctx.symRecordsOff;
	ctx.symRecordsOff = node.flags.has(NodeFlag.FromTemplate);
	checkLabelledStmt(ctx, node);
	ctx.symRecordsOff = recordsWereOff;
}

function checkLabelledStmt(ctx: CheckerContext, node: Node): void {
	const label = loopLabelOf(node);
	if (label == "") {
		checkStmtKind(ctx, node);
		return;
	}
	ctx.jumpLabels.push(label);
	ctx.jumpOwners.push(ctx.currentFunction);
	checkStmtKind(ctx, node);
	ctx.jumpOwners.pop();
	ctx.jumpLabels.pop();
}

function loopLabelOf(node: Node): string {
	return match (node.kind) {
		NodeKind.WhileStmt => (node.data as WhileStmtData).whileLabel,
		NodeKind.DoWhileStmt => (node.data as DoWhileStmtData).dwLabel,
		NodeKind.ForStmt => (node.data as ForStmtData).forLabel,
		NodeKind.ForOfStmt => (node.data as ForOfStmtData).forOfLabel,
		NodeKind.ForInStmt => (node.data as ForInStmtData).forInLabel,
		_ => "",
	};
}

function checkBreakStmt(ctx: CheckerContext, node: Node): void {
	const label = (node.data as BreakStmtData).breakLabel;
	if (label != "") {
		checkJumpLabel(ctx, node, label, "A 'break' statement can only jump to a label of an enclosing statement");
	} else if (!ctx.inLoop && !ctx.inSwitch) {
		addError(ctx, "break outside of loop or switch", node.location.line, node.location.column);
	}
}

function checkContinueStmt(ctx: CheckerContext, node: Node): void {
	const label = (node.data as ContinueStmtData).continueLabel;
	if (label != "") {
		checkJumpLabel(ctx, node, label, "A 'continue' statement can only jump to a label of an enclosing iteration statement");
	} else if (!ctx.inLoop) {
		addError(ctx, "continue outside of loop", node.location.line, node.location.column);
	}
}

function checkJumpLabel(ctx: CheckerContext, node: Node, label: string, unknownMessage: string): void {
	for (let i = ctx.jumpLabels.length - 1; i >= 0; i -= 1) {
		if (ctx.jumpLabels[i] == label && ctx.jumpOwners[i] == ctx.currentFunction) return;
	}
	addError(ctx, ctx.currentFunction != null ? "Jump target cannot cross function boundary" : unknownMessage, node.location.line, node.location.column);
}

function checkStmtKind(ctx: CheckerContext, node: Node): void {
	match (node.kind) {
		NodeKind.VariableDecl => checkVariableDecl(ctx, node),
		NodeKind.FunctionDecl => {
			const fdFlags = (node.data as FunctionDeclData).fnFlags;
			const fdScope = ctx.table.current.scopeKind;
			const fdLocal = fdScope != ScopeKind.Module && fdScope != ScopeKind.Global;
			if (node.flags.has(NodeFlag.Converter) && fdLocal) {
				const fd = node.data as FunctionDeclData;
				addError(ctx, "converter '" + fd.fnName + "' is only allowed at module level", fd.nameLocation.line, fd.nameLocation.column);
			} else if (routineFlagSet(fdFlags).has(RoutineFlag.Extern) && fdLocal) {
				checkExternFunctionStmt(ctx, node);
			} else if (fdLocal && isGenericFn(fdFlags)) {
				collectFunction(ctx, node);
				resolveFunction(ctx, node);
				declareLocalGeneric(instantiationOf(ctx), node.resolvedSym!, ctx.table.current);
			} else if (fdLocal && declaresLifecycleHook(node)) {
				checkLocalHookDecl(ctx, node);
			} else if (fdLocal) {
				rewriteNestedFunctionDecl(ctx, node);
				checkVariableDecl(ctx, node);
			} else {
				checkFunctionDecl(ctx, node);
			}
		},
		NodeKind.ClassDecl => checkClassStmt(ctx, node),
		NodeKind.ActorDecl => checkActorStmt(ctx, node),
		NodeKind.InterfaceDecl => checkStructLikeStmt(ctx, node, "interface"),
		NodeKind.StructDecl => checkStructLikeStmt(ctx, node, "struct"),
		NodeKind.EnumDecl => checkEnumStmt(ctx, node),
		NodeKind.TypeAliasDecl => checkTypeAliasStmt(ctx, node),
		NodeKind.ExternDecl => checkExternStmt(ctx, node),
		NodeKind.ImportDecl => {},
		NodeKind.MacroDecl => checkMacroStmt(ctx, node),
		NodeKind.ExportDecl => checkExportDecl(ctx, node),
		NodeKind.IfStmt => checkIfStmt(ctx, node),
		NodeKind.WhileStmt => checkWhileStmt(ctx, node),
		NodeKind.ForStmt => checkForStmt(ctx, node),
		NodeKind.ForOfStmt => checkForOfStmt(ctx, node),
		NodeKind.ForInStmt => checkForInStmt(ctx, node),
		NodeKind.DoWhileStmt => checkDoWhileStmt(ctx, node),
		NodeKind.BlockStmt => checkBlock(ctx, node),
		NodeKind.ReturnStmt => { checkReturnStmt(ctx, node); refuseUnwrittenOut(ctx, node.location, "this return"); },
		NodeKind.BreakStmt => checkBreakStmt(ctx, node),
		NodeKind.ContinueStmt => checkContinueStmt(ctx, node),
		NodeKind.ExprStmt => {
			const d = node.data as ExprStmtData;
			if (ctx.armTails.includes(node)) {
				checkExpr(ctx, d.expr, ctx.matchArmExpected);
				return;
			}
			const prevStmtPos = ctx.stmtPosExpr;
			ctx.stmtPosExpr = d.expr;
			checkExpr(ctx, d.expr, null);
			ctx.stmtPosExpr = prevStmtPos;
			if (isComputedGotoMark(node) && !isRegisteredMark(ctx, node)) {
				addError(ctx, "@computedGoto must be a statement of a while loop body", d.expr.location.line, d.expr.location.column);
			}
			if (d.expr.kind == NodeKind.MacroInvocation && invokedMacroSym(ctx, d.expr) == null && !isDirectiveInvocation(d.expr)) {
				addError(ctx, "invalid directive '@" + (d.expr.data as MacroInvocationData).macroName + "': no macro or compiler directive has this name", d.expr.location.line, d.expr.location.column);
			}
			if (d.expr.kind == NodeKind.SpliceMany) {
				spliceStmtMany(ctx, node, d.expr);
				return;
			}
			// PARALOCK Phase 1 R1/E1: a discarded affine Promise (bare spawn(...) expression
			// with no binding and no await) is a compile error. Borrowed captures would
			// dangle and the result would be silently dropped. For fire-and-forget,
			// users should bind and await. For fire-and-forget, use actor SEND.
			if (d.expr.kind == NodeKind.CallExpr && d.expr.resolvedSym != null
				&& d.expr.resolvedSym.builtinKind == BuiltinKind.PromiseSpawn) {
				addError(ctx, "spawn result is discarded — every affine Promise must be awaited before its scope exits (PARALOCK R1/E1)", d.expr.location.line, d.expr.location.column);
			}
		},
		NodeKind.ThrowStmt => {
			const d = node.data as ThrowStmtData;
			// Rule 92 (LANG-ASYNC): throw is banned in a fn returning Promise<Result<T,E>>
			// — it would reject a Promise the type guarantees never rejects. Use Result.err().
			if (ctx.currentFunction != null && ctx.currentFunction.symbolType != null) {
				const ret = ctx.currentFunction.symbolType.typeReturn;
				if (ret != null && isAwaitable(ret)) {
					const inner = awaitedType(ret);
					if (inner != null && isResult(inner)) {
						addError(ctx, "throw is not allowed in a function returning Promise<Result<T,E>> — use Result.err(...) instead", node.location.line, node.location.column);
					}
				}
			}
			checkThrowArg(ctx, node);
		},
		NodeKind.TryCatchStmt => checkTryCatch(ctx, node),
		NodeKind.SwitchStmt => checkSwitchStmt(ctx, node),
		NodeKind.MatchStmt => checkMatchStmt(ctx, node),
		NodeKind.DeferStmt => {
			const d = node.data as DeferStmtData;
			if (d.deferExpr.kind == NodeKind.BlockStmt) checkBlock(ctx, d.deferExpr);
			else checkExpr(ctx, d.deferExpr, null);
		},
		NodeKind.DecoratedDecl => checkDecoratedStmt(ctx, node),
		NodeKind.ComptimeBlock => checkComptimeStmt(ctx, node),
		NodeKind.DestructuringDecl => checkDestructuringDecl(ctx, node),
		NodeKind.TestDecl => {
			const d = node.data as TestDeclData;
			// Test blocks compile to functions — allow return statements inside
			const savedFunction = ctx.currentFunction;
			const savedInTest = ctx.inTestBlock;
			const testSym = makeSymbol("__test__", SymbolKind.Function, inferredType(), false);
			testSym.declNode = node;
			ctx.currentFunction = testSym;
			ctx.inTestBlock = true;
			checkBlock(ctx, d.testBody);
			ctx.inTestBlock = savedInTest;
			ctx.currentFunction = savedFunction;
		},
		NodeKind.AssertStmt => {
			const d = node.data as AssertStmtData;
			if (!ctx.inTestBlock) {
				addFatalError(ctx, "'assert' can only be used inside test blocks", node.location.line, node.location.column);
			}
			checkExpr(ctx, d.assertExpr, null);
			const messageExpr = d.assertMessageExpr;
			if (messageExpr != null) {
				checkExpr(ctx, messageExpr, null);
				const held = messageExpr.nodeType;
				if (held != null && !isUnresolvedType(held) && held.kind != TypeKind.Error && !isAssignable(held, stringType())) {
					addError(ctx, `an assert message must be a string, got '${typeDisplayName(held)}'; write it as a template literal or String(x)`, messageExpr.location.line, messageExpr.location.column);
				}
			}
		},
		_ => {},
	};
}

// ===== Statement Helpers =====

function signatureTypeOf(fn: Node, ctx: CheckerContext): Type | null {
	let paramNames: string[] = [];
	let paramTypeStrs: string[] = [];
	let returnTypeStr = "";
	let defaults: Node[] = [];
	if (fn.kind == NodeKind.ArrowFunction) {
		const ad = fn.data as ArrowFunctionData;
		paramNames = ad.arrowParams;
		paramTypeStrs = ad.arrowParamTypes;
		returnTypeStr = ad.arrowReturnType;
		defaults = ad.arrowDefaults;
	} else {
		const fd = fn.data as FunctionExprData;
		paramNames = fd.funcExprParams;
		paramTypeStrs = fd.funcExprParamTypes;
		returnTypeStr = fd.funcExprReturnType;
		defaults = fd.funcExprDefaults;
	}
	if (returnTypeStr == "") return null;
	if (paramTypeStrs.length != paramNames.length) return null;
	const paramTypes: Type[] = [];
	const mark = ctx.errors.length;
	for (let i = 0; i < paramTypeStrs.length; i += 1) {
		if (paramTypeStrs[i] == "") { ctx.errors.shrink(mark); return null; }
		paramTypes.push(annotatedType(paramTypeStrs[i], operandAt(fn.typeExprs, i), ctx, 0, 0));
	}
	// The routine's own check resolves each parameter annotation again and reports it at its place.
	ctx.errors.shrink(mark);
	const predicate = predicateReturnOf(returnTypeStr, ctx, 0, 0, fn.typeExpr);
	const closure = createClosureType(paramTypes, paramNames, predicate != null ? predicate.returnType : annotatedType(returnTypeStr, fn.typeExpr, ctx, 0, 0));
	if (predicate != null) closure.typeExtra = predicate.sentinel;
	carryDefaults(ctx, closure, fn.kind == NodeKind.ArrowFunction ? "<arrow>" : "(anon)", defaults);
	return closure;
}

function checkVariableDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as VariableDeclData;
	const hoistedOnDemand = _bindingsCheckedOnDemand.get(node);
	if (hoistedOnDemand != null) {
		_bindingsCheckedOnDemand.delete(node);
		for (const h of hoistedOnDemand) ctx.pendingHoisted.push(h);
		varDecl(ctx.initTracker, d.declName);
		markInitialized(ctx.initTracker, d.declName);
		return;
	}
	if (isComptimeNodeAliasDecl(d)) {
		ctx.jsxMacroArgDepth = ctx.jsxMacroArgDepth + 1;
		checkExpr(ctx, d.initializer, null);
		ctx.jsxMacroArgDepth = ctx.jsxMacroArgDepth - 1;
		const aliasType = noneType();
		node.nodeType = aliasType;
		let sym: Symbol | null = null;
		const existing = lookupLocal(ctx.table, d.declName);
		if (existing != null) {
			existing.symbolType = aliasType;
			sym = existing;
		} else {
			sym = declSymbol(ctx, node, d.declName, SymbolKind.Variable, aliasType, false);
			defineOrError(ctx, sym, node);
		}
		setFlag(sym, SymbolFlag.ComptimeNodeAlias);
		sym.declNode = d.initializer;
		ctx.outOfTree.push(d.initializer);
		d.initializer = null as unknown as Node;
		node.resolvedSym = sym;
		varDecl(ctx.initTracker, d.declName);
		markInitialized(ctx.initTracker, d.declName);
		node.flags = node.flags.incl(NodeFlag.FirstWrite);
		return;
	}
	// Resolve declared type FIRST so it can flow as expectedType into initializer (Implementation parity)
	let declType: Type | null = null;
	if (d.declType != "") {
		const typeLoc = declAnnotationLocation(node, d);
		declType = annotatedType(d.declType, node.typeExpr, ctx, typeLoc.line, typeLoc.column);
		resolveTypeExpr(node.typeExpr, ctx);
	}
	// Self-recursive closure binding: `const fact = (n: int32): int32 => fact(n-1)`.
	// The body references `fact` before its symbol exists at the normal post-init
	// registration site, so pre-register it — from the declared type when there is
	// one, otherwise from the routine's own signature (reference parity:
	// semProcAux sets s.typ from semParamList before the body is analysed).
	// Restricted to ArrowFunction/FunctionExpr so `const x = x + 1` keeps TDZ.
	let preRegisteredSelfRefSym: Symbol | null = null;
	let typedBySignature = false;
	if (d.initializer != null
			&& (d.initializer.kind == NodeKind.ArrowFunction
				|| d.initializer.kind == NodeKind.FunctionExpr)) {
		const selfRefType = declType != null ? declType : signatureTypeOf(d.initializer, ctx);
		const hoisted = lookupLocal(ctx.table, d.declName);
		if (selfRefType != null && hoisted == null) {
			preRegisteredSelfRefSym = declSymbol(ctx, node, d.declName, SymbolKind.Variable, selfRefType, d.declKind != DeclKind.Const);
			defineOrError(ctx, preRegisteredSelfRefSym, node);
		} else if (selfRefType != null && isUnresolvedType(hoisted.symbolType)) {
			hoisted.symbolType = selfRefType;
			typedBySignature = true;
		}
	}
	const heldClosures: Node[] = [];
	if (preRegisteredSelfRefSym == null && d.initializer != null
			&& (d.initializer.kind == NodeKind.ObjectLiteral || d.initializer.kind == NodeKind.ArrayLiteral)
			&& lookupLocal(ctx.table, d.declName) == null) {
		literalHeldClosures(d.initializer, heldClosures);
		if (heldClosures.length > 0) {
			const ownSym = declSymbol(ctx, node, d.declName, SymbolKind.Variable, declType ?? inferredType(), d.declKind != DeclKind.Const);
			defineOrError(ctx, ownSym, node);
			enterOwnInitializer(ctx, ownSym, heldClosures, declType != null);
		}
	}
	const forward = lookupLocal(ctx.table, d.declName);
	const forwardLocal = forward != null && forward.declNode == node && _forwardLocals.has(forward) ? forward : null;
	const binding = forward != null && forward.declNode == node && hasFlag(forward, SymbolFlag.Global) ? forward : null;
	if (binding != null) binding.state = SymbolState.Checking;
	const typing = forwardLocal != null ? forwardLocal
		: binding != null && d.declType == "" && !typedBySignature ? binding : null;
	if (typing != null) _routinesInFlight.push(typing);
	checkExpr(ctx, d.initializer, declType);
	if (typing != null) _routinesInFlight.pop();
	if (heldClosures.length > 0) exitOwnInitializer();
	if (forwardLocal != null) _forwardLocals.delete(forwardLocal);
	if (ctx.targetOs == "solana" && d.declKind == DeclKind.Const && d.initializer != null
			&& (ctx.table.current.scopeKind == ScopeKind.Module || ctx.table.current.scopeKind == ScopeKind.Global)) {
		foldUserOperatorConstant(ctx, d.initializer, declType);
	}
	if (declType == null && d.initializer != null) d.initializer = projectNarrowedRead(d.initializer);
	if (declType == null && d.initializer != null) refuseUninstantiatedGenericValue(ctx, d.initializer);
	const initType = declType == null && d.initializer != null && d.initializer.nodeType != null
		? storedTypeOfNullRead(d.initializer, d.initializer.nodeType, d.initializer.nodeType)
		: d.initializer != null ? d.initializer.nodeType : null;
	if (declType == null && initType != null && d.initializer != null
			&& (d.initializer.kind == NodeKind.ArrayLiteral
				|| d.initializer.kind == NodeKind.ConditionalExpr
				|| d.initializer.kind == NodeKind.MatchExpr)) {
		let it = initType;
		if (it.kind == TypeKind.Ref && it.typeReturn != null) it = it.typeReturn;
		if (it.kind == TypeKind.Array && it.typeReturn != null && it.typeReturn.kind == TypeKind.Inferred) {
			addError(ctx, "cannot infer the element type of an empty array literal — annotate the variable type", d.nameLocation.line, d.nameLocation.column);
		}
	}
	if (declType == null && d.initializer != null) refuseGenericRoutineBinding(ctx, d.initializer, `'${d.declName}'`);
	if (declType != null && initType != null
		&& isAwaitable(declType) && !isAffineAwaitable(declType) && isAffineAwaitable(initType)) {
		declType = initType;
	}
	// Parity: standard reference node fitting — insert HiddenStdConv for narrowing integer conversions
	if (declType != null && d.initializer != null) {
		d.initializer = fitViewLocal(ctx, fitNode(ctx, d.initializer, declType, initType), declType);
	}
	// Prefer explicit type annotation over inferred type
	let varType = initType;
	if (declType != null) {
		varType = declType;
	} else if (initType != null && d.initializer != null && closureStorageType(initType) != initType) {
		const closT = closureStorageType(initType);
		d.initializer = fitNode(ctx, d.initializer, closT, initType);
		varType = closT;
	} else if (initType != null && d.initializer != null) {
		const storedRead = convertStoredUnionRead(d.initializer, initType, initType);
		if (storedRead != null) d.initializer = storedRead;
	}
	if (declType == null && d.initializer != null) varType = declaredTypeOfEnumInit(d, varType);
	if (declType != null) refuseUnownedPosition(ctx, "'" + d.declName + "'", declType, false, d.nameLocation.line, d.nameLocation.column);
	else if (varType != null) varType = withoutUnowned(varType);
	if (declType == null && varType != null && d.initializer != null) varType = releaseOwnedRead(d.initializer, withoutOwned(varType), varType);
	node.nodeType = varType;
	// If already collected in pass 1 (e.g. export const) OR pre-registered above
	// for self-recursive closure binding, update type and re-record.
	const existing = lookupLocal(ctx.table, d.declName);
	if (existing != null && existing.declNode != node && node.resolvedSym == null) {
		addError(ctx, `Duplicate symbol '${d.declName}'`, d.nameLocation.line, d.nameLocation.column);
	}
	if (existing != null) {
		existing.symbolType = varType!;
		if (d.declKind != DeclKind.Const) {
			setFlag(existing, SymbolFlag.Mutable);
		}
		node.resolvedSym = existing;
		sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.declName.length, existing, varType, SymbolKind.Variable, d.declName, "", true);
	} else {
		const newSym = declSymbol(ctx, node, d.declName, SymbolKind.Variable, varType, d.declKind != DeclKind.Const);
		defineOrError(ctx, newSym, node);
		node.resolvedSym = newSym;
		sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.declName.length, newSym, varType, SymbolKind.Variable, d.declName, "", true);
	}
	// Ref parity: varDecl — record declaration block for nfFirstWrite logic
	if (isOutParamName(ctx.initTracker, d.declName)) {
		addError(ctx, "'" + d.declName + "' shadows an out parameter of this function: tracking whether the parameter is written goes by name, so give the local another name", d.nameLocation.line, d.nameLocation.column);
	}
	varDecl(ctx.initTracker, d.declName);
	// Ref parity: initVar if initializer present
	// Any initializer counts — even `null as unknown as T` (initialized, just null-valued)
	if (d.initializer != null) {
		node.flags = node.flags.incl(NodeFlag.FirstWrite);
		markInitialized(ctx.initTracker, d.declName);
	}
	if (d.initializer == null && ctx.currentFunction == null
			&& (ctx.table.current.scopeKind == ScopeKind.Module || ctx.table.current.scopeKind == ScopeKind.Global)
			&& hiddenHolder(ctx, varType, 0) != null) {
		addError(ctx, `'${d.declName}' is declared without a value: ${noDefaultReason(ctx, varType)} — give it a value where it is declared`, d.nameLocation.line, d.nameLocation.column);
	}
	if (node.flags.has(NodeFlag.StaticStorage)) {
		checkStaticStorageDecl(ctx, node, d);
	}
	refuseStoredView(ctx, node, d, varType);
	if (node.resolvedSym != null) refuseThreadLocalShape(ctx, node.resolvedSym, varType, d.nameLocation);
	if (binding != null) binding.state = SymbolState.Checked;
	// `let x;` with no initializer → NOT marked → will warn on use
}

function declaredTypeOfEnumInit(d: VariableDeclData, varType: Type | null): Type | null {
	const sym = d.initializer.resolvedSym;
	const lit = sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.EnumLiteral ? sym.symbolType : null;
	if (lit != null && d.declKind == DeclKind.Const) return lit;
	return varType;
}

function refuseThreadLocalShape(ctx: CheckerContext, sym: Symbol, held: Type | null, at: SourceLocation): void {
	if (held == null || !hasFlag(sym, SymbolFlag.ThreadLocal)) return;
	if (isPlainDataType(held, (owner: Type): boolean => declaresUserHook(instantiationOf(ctx), owner))) return;
	addError(ctx, `'${sym.name}' is @threadLocal and cannot hold ${typeDisplayName(held)}: nothing destroys a thread-local value when its thread ends, so it holds numbers, booleans, enums, Ptr<T> or a struct of those`,
		at.line, at.column);
}

function refuseStoredView(ctx: CheckerContext, node: Node, d: VariableDeclData, varType: Type | null): void {
	if (node.resolvedSym == null || varType == null) return;
	if (!hasFlag(node.resolvedSym, SymbolFlag.Global)) {
		refuseNestedView(ctx, "'" + d.declName + "'", varType, d.nameLocation.line, d.nameLocation.column);
		return;
	}
	if (d.declKind == DeclKind.Const) return;
	const view = findViewType(varType);
	if (view == null) return;
	addError(ctx, "'" + d.declName + "' lives for the whole program and cannot hold " + viewShown(varType, view)
		+ ": a view borrows memory its source can free first — bind it inside a function, or store " + ownedAlternativeOf(view),
		d.nameLocation.line, d.nameLocation.column);
}

function checkStaticStorageDecl(ctx: CheckerContext, node: Node, d: VariableDeclData): void {
	if (d.declKind == DeclKind.Var) {
		addError(ctx, "'static var' is not supported — use 'static let'; hoisting rebuilds a var declaration without its symbol, so the slot would be emitted as an untyped frame local while every read resolved to module scope", d.nameLocation.line, d.nameLocation.column);
		return;
	}
	if (ctx.currentFunction != null && hasFlag(ctx.currentFunction, SymbolFlag.Inline)) {
		addError(ctx, "an @inline function is copied into every module that calls it, so it cannot own a 'static' slot; declare it at module scope", d.nameLocation.line, d.nameLocation.column);
		return;
	}
	if (node.resolvedSym != null) {
		setFlag(node.resolvedSym, SymbolFlag.Global);
		setFlag(node.resolvedSym, SymbolFlag.StaticLocal);
	}
	if (d.declKind != DeclKind.Const || d.initializer == null) return;
	const offender = findFrameValueRead(d.initializer);
	if (offender == null) return;
	const what = offender.symbolKind == SymbolKind.Parameter ? "parameter" : "enclosing local";
	addError(ctx, "a 'static const' initializer cannot read the " + what + " '" + offender.name + "' — the value is computed once, so it would bind to whichever call reached it first", d.nameLocation.line, d.nameLocation.column);
}

// Nested function bodies are deliberately not descended into: their own params
// are frame values of a DIFFERENT frame, and separating those from a capture of
// the enclosing frame needs an owner link that Symbol does not carry.
function findFrameValueRead(node: Node): Symbol {
	const none = null as unknown as Symbol;
	if (node == null) return none;
	if (node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr) return none;
	if (node.kind == NodeKind.Identifier) {
		const sym = node.resolvedSym;
		if (sym == null) return none;
		return isFrameValue(sym) ? sym : none;
	}
	const kids: Node[] = [];
	forEachChild(node, (child: Node): void => { kids.push(child); });
	for (const c of kids) {
		const r = findFrameValueRead(c);
		if (r != null) return r;
	}
	return none;
}

// Lightweight walk of a generic function/method body that calls markUsed for
// each resolvable Identifier. Full type-checking is deferred to instantiation
// (as in the reference), but the unused-import detector would
// otherwise flag any symbol referenced only inside generic bodies as unused.
function markBodyIdentifiersUsed(ctx: CheckerContext, body: Node): void {
	if (body == null) return;
	if (body.kind == NodeKind.Identifier) {
		const d = body.data as IdentifierData;
		const sym = lookupSymbol(ctx.table, d.name);
		if (sym != null) markUsedIn(ctx, sym);
	}
	if (body.kind == NodeKind.JSXElement) {
		for (const named of jsxTagPath(ctx, body)) markUsedIn(ctx, named);
	}
	for (const text of writtenTypes(body)) markTypeNamesUsed(ctx, text);
	forEachChild(body, (child: Node): void => { markBodyIdentifiersUsed(ctx, child); });
}

function recordOutsideReads(ctx: CheckerContext, params: string[], body: Node | null): void {
	if (body == null) return;
	const recordsWereOff = ctx.symRecordsOff;
	for (const read of genericBodyOutsideReads(ctx, params, body)) {
		ctx.symRecordsOff = read.node.flags.has(NodeFlag.FromTemplate);
		if (read.node.kind == NodeKind.JSXElement) {
			recordJsxTagSym(ctx, read.node, true);
			continue;
		}
		const at = read.node.location;
		const name = (read.node.data as IdentifierData).name;
		sgRecordSym(ctx, at.line, at.column, at.column + name.length, read.sym, read.sym.symbolType, read.sym.symbolKind, name, "", false);
	}
	ctx.symRecordsOff = recordsWereOff;
}

function writtenTypes(node: Node): string[] {
	const texts: string[] = node.typeArg != "" ? [node.typeArg] : [];
	match (node.kind) {
		NodeKind.VariableDecl => { texts.push((node.data as VariableDeclData).declType); },
		NodeKind.TypeAssertion => { texts.push((node.data as TypeAssertionData).asType); },
		NodeKind.SizeofExpr => { texts.push((node.data as SizeofExprData).sizeofType); },
		NodeKind.TypeAnnotation => { texts.push((node.data as TypeAnnotationData).annotationType); },
		NodeKind.ArrowFunction => {
			const d = node.data as ArrowFunctionData;
			for (const t of d.arrowParamTypes) texts.push(t);
			texts.push(d.arrowReturnType);
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			for (const t of d.funcExprParamTypes) texts.push(t);
			texts.push(d.funcExprReturnType);
		},
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			for (const t of d.fnParamTypes) texts.push(t);
			texts.push(d.fnReturnType);
		},
		_ => {},
	};
	return texts;
}

function markTypeNamesUsed(ctx: CheckerContext, text: string): void {
	let i = 0;
	while (i < text.length) {
		const ch = text.charCodeAt(i);
		if (ch == "\"".code || ch == "'".code) {
			const close = text.indexOf(text.charAt(i), i + 1);
			i = close < 0 ? text.length : close + 1;
			continue;
		}
		if (!isLetter(ch)) { i += 1; continue; }
		const start = i;
		while (i < text.length && isAlphanumeric(text.charCodeAt(i))) i += 1;
		if (start > 0 && text.charAt(start - 1) == ".") continue;
		if (namesAMember(text, i)) continue;
		const sym = lookupSymbol(ctx.table, text.slice(start, i));
		if (sym != null) markUsedIn(ctx, sym);
	}
}

function namesAMember(text: string, end: int32): boolean {
	let j = end;
	while (j < text.length && text.charAt(j) == " ") j += 1;
	if (j < text.length && text.charAt(j) == "?") j += 1;
	return j < text.length && text.charAt(j) == ":";
}

function checkFunctionDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as FunctionDeclData;
	const sym = node.resolvedSym;
	if (sym == null) throw new Error(`internal: function '${d.fnName}' reached its check without the symbol collect declared for it`);

	// Demand-driven: ensure signature is shaped before checking body
	ensureShaped(sym, ctx);
	sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.fnName.length, sym, sym.symbolType, SymbolKind.Function, d.fnName, "", true);

	// Multi-pass parity: avoid re-checking body if already done
	if (sym.state == SymbolState.Checked) return;
	checkFunctionDeclBody(ctx, node, sym);
}

function checkFunctionDeclBody(ctx: CheckerContext, node: Node, sym: Symbol): void {
	const d = node.data as FunctionDeclData;
	sym.state = SymbolState.Checking;

	const fnType = sym.symbolType;
	node.nodeType = fnType;
	if (fnType != null && fnType.kind == TypeKind.Function && fnType.typeChildren.length > 0) {
		refuseAccessorOverField(ctx, node, fnType.typeChildren[0], d.fnName, d.nameLocation);
		refuseExtensionOverMethod(ctx, sym, fnType, d.fnName, d.nameLocation);
	}
	if (hasFlag(sym, SymbolFlag.Borrow)) {
		resolveBorrow(ctx, sym, d.fnName, d.nameLocation);
		sym.state = SymbolState.Checked;
		return;
	}
	if (node.flags.has(NodeFlag.Converter)) checkConverterOwner(ctx, d, fnType);

	// Mark async functions for return type unwrapping
	const routine = routineFlagSet(d.fnFlags);
	if (routine.has(RoutineFlag.Async)) {
		setFlag(sym, SymbolFlag.Async);
	}

	// TS-strict: async functions must declare Promise<T> as return type
	// (or leave it unannotated, which infers Promise<void>). An explicit bare type T
	// produces a C signature / body type mismatch in codegen — catch it at the
	// declaration site with a clear, actionable error. async_generator is exempt
	// because it returns AsyncIterator<T>, not Promise<T>.
	if (fnType != null && fnType.kind == TypeKind.Function) {
		refuseBareAsyncReturn(ctx, routine, fnType.typeReturn, d.fnReturnType != "", d.fnName, "async function " + d.fnName, d.nameLocation);
	}

	// Reference parity (semProcAux): generic function bodies are NOT checked at declaration time.
	// They're stored as raw AST and only checked when instantiated with concrete types
	// (via instantiateGenericFunction → checkFunctionBody). This prevents creating
	// bad instantiations (push__unknown) from unresolved GenericParam types.
	const isGeneric = isGenericFn(d.fnFlags);
	if (isGeneric) {
		markBodyIdentifiersUsed(ctx, d.fnBody);
		recordOutsideReads(ctx, d.params, d.fnBody);
		sym.state = SymbolState.Checked;
		return;
	}

	const outer = beginReturnInference(ctx, fnType);
	_routinesInFlight.push(sym);
	node.paramSyms = checkFunctionBody(ctx, sym, d.params, d.fnBody, node.paramLocations!, d.fnDefaults);
	_routinesInFlight.pop();
	settleReturnInference(ctx, sym, d.fnName, d.fnFlags, d.nameLocation, outer);
	attachAsyncGeneratorDriver(ctx, d.fnBody, sym.symbolType.typeReturn, d.fnFlags, d.nameLocation);
	settleDiscardedCalls(sym);
	settleSelfReads(ctx, sym);

	if (d.fnReturnType == "" && isLifecycleHookName(d.fnName) && getExtReceiverType(d.fnFlags) != "") {
		refuseHookInferredReturn(ctx, d.fnName, d.nameLocation, sym.symbolType);
	}
	sym.state = SymbolState.Checked;
}

interface ReturnInference {
	inferred: Type;
	stmts: Node[];
	tries: Node[];
}

function beginReturnInference(ctx: CheckerContext, fnType: Type): ReturnInference {
	const outer: ReturnInference = {
		inferred: ctx.inferredReturn,
		stmts: ctx.inferredReturnStmts,
		tries: ctx.inferredReturnTries,
	};
	ctx.inferredReturn = fnType.typeReturn != null ? fnType.typeReturn : inferredType();
	ctx.inferredReturnStmts = [];
	ctx.inferredReturnTries = [];
	return outer;
}

function settleReturnInference(ctx: CheckerContext, sym: Symbol, name: string, flags: string, at: SourceLocation, outer: ReturnInference): void {
	const returnInferred = sym.symbolType.kind == TypeKind.Function && sym.symbolType.typeReturn != null && isUnresolvedType(sym.symbolType.typeReturn);
	if (sym.symbolType.kind == TypeKind.Function
		&& sym.symbolType.typeReturn != null
		&& isUnresolvedType(sym.symbolType.typeReturn)
		&& isGeneratorRoutine(flags)) {
		const tries = ctx.inferredReturnTries;
		sym.symbolType.typeReturn = settleYields(ctx, name, at, flags);
		for (const t of tries) checkPropagatedErrorAgainst(ctx, t, sym.symbolType.typeReturn, name);
	} else if (sym.symbolType.kind == TypeKind.Function
		&& sym.symbolType.typeReturn != null
		&& isUnresolvedType(sym.symbolType.typeReturn)) {
		if (ctx.inferredReturn.kind != TypeKind.Inferred) {
			if (returnedSpan(ctx.inferredReturn) != null) {
				addError(ctx, "function '" + name + "' cannot return " + formatTypeBrief(ctx.inferredReturn) + ": a Span borrows memory owned by its source; return the owning container instead", at.line, at.column);
			} else {
				refuseNestedView(ctx, "the return value of '" + name + "'", ctx.inferredReturn, at.line, at.column);
			}
			const storedReturn = withoutUnowned(closureStorageType(ctx.inferredReturn));
			sym.symbolType.typeReturn = storedReturn;
			for (const rs of ctx.inferredReturnStmts) {
				const rsd = rs.data as ReturnStmtData;
				if (rsd.argument != null) rsd.argument = fitJoinedBranch(ctx, rsd.argument, storedReturn);
			}
			for (const t of ctx.inferredReturnTries) checkPropagatedErrorAgainst(ctx, t, storedReturn, name);
		} else {
			sym.symbolType.typeReturn = voidType();
			for (const t of ctx.inferredReturnTries) checkPropagatedErrorAgainst(ctx, t, voidType(), name);
		}
	}

	// Async functions: ensure the effective return type is Promise<T>.
	// The TS-strict check above errors on an *explicit* bare `T` return annotation.
	// This block handles the two remaining cases via auto-wrap (TypeScript parity):
	//   - No annotation + body returns T → wrap inferred T into Promise<T>
	//   - No annotation + empty body    → default to Promise<void>
	// Excludes async_generator (returns AsyncIterator<T>).
	if (returnInferred && hasFlag(sym, SymbolFlag.Async) && flags != "async_generator"
		&& sym.symbolType.typeReturn != null && isAwaitable(sym.symbolType.typeReturn)) {
		refuseReturnedPromise(ctx, `async function '${name}'`, sym.symbolType.typeReturn, at);
	}
	if (hasFlag(sym, SymbolFlag.Async)
		&& flags != "async_generator"
		&& sym.symbolType.kind == TypeKind.Function
		&& sym.symbolType.typeReturn != null
		&& !isAwaitable(sym.symbolType.typeReturn)) {
		let inner = sym.symbolType.typeReturn;
		if (isUnresolvedType(inner)) inner = voidType();
		sym.symbolType.typeReturn = createPromise(inner);
	}

	ctx.inferredReturn = outer.inferred;
	ctx.inferredReturnStmts = outer.stmts;
	ctx.inferredReturnTries = outer.tries;
}

let _routinesInFlight: Symbol[] = [];
let _methodsCheckedOnDemand: HashSet<Node> = new HashSet<Node>();
let _bindingsCheckedOnDemand: HashMap<Node, Node[]> = new HashMap<Node, Node[]>();
let _discardedInFlightCalls: DiscardedCall[] = [];

interface DiscardedCall {
	call: Node;
	sym: Symbol;
}

interface SelfRead {
	read: Node;
	sym: Symbol;
	seen: Type;
}

let _selfReads: SelfRead[] = [];

function readOwnReturn(ctx: CheckerContext, sym: Symbol, read: Node): void {
	const name = routineDisplayName(ctx, sym);
	if (ctx.inferredReturn == null || isUnresolvedType(ctx.inferredReturn)) {
		addError(ctx, `cannot infer the return type of '${name}': it calls itself before any return gives it a type; annotate the return type of '${name}'`,
			read.location.line, read.location.column);
		return;
	}
	const joined = closureStorageType(ctx.inferredReturn);
	const seen = hasFlag(sym, SymbolFlag.Async) && !isAwaitable(joined) ? createPromise(joined) : joined;
	_selfReads.push({ read, sym, seen });
}

function selfReadType(callee: Node): Type | null {
	for (let i = _selfReads.length - 1; i >= 0; i -= 1) {
		if (_selfReads[i].read == callee) return _selfReads[i].seen;
	}
	return null;
}

function settleSelfReads(ctx: CheckerContext, sym: Symbol): void {
	const final = sym.symbolType.typeReturn;
	let kept = 0;
	for (const r of _selfReads) {
		if (r.sym != sym) {
			_selfReads[kept] = r;
			kept += 1;
			continue;
		}
		if (final != null && !isUnresolvedType(final) && !sameType(r.seen, final)) {
			const name = routineDisplayName(ctx, sym);
			addError(ctx, `cannot infer the return type of '${name}': this call reads it as '${typeDisplayName(r.seen)}', but a later return makes it '${typeDisplayName(final)}'; annotate the return type of '${name}'`,
				r.read.location.line, r.read.location.column);
		}
	}
	_selfReads.shrink(kept);
}

function demandReturnType(ctx: CheckerContext, sym: Symbol, read: Node): void {
	const fnType = sym.symbolType;
	if (fnType == null || fnType.kind != TypeKind.Function) return;
	if (recordsConsumed() && returnInferredFromBody(sym)) recordConsumed(sym.modulePath);
	if (!isUnresolvedType(fnType.typeReturn) && !hasParamTypedByDefault(sym)) return;
	const decl = sym.declNode;
	if (decl == null || sym.overloads.length > 0) return;
	const local = decl.kind == NodeKind.VariableDecl && _forwardLocals.has(sym);
	if (!local && (decl.resolvedSym != sym || (decl.kind != NodeKind.FunctionDecl && decl.kind != NodeKind.MethodDecl))) return;
	const at = _routinesInFlight.indexOf(sym);
	if (at >= 0) {
		const discarded = discardedCall(ctx, read);
		if (discarded != null) _discardedInFlightCalls.push({ call: discarded, sym });
		else if (at < _routinesInFlight.length - 1) refuseInferenceCycle(ctx, at, read, "the return type of");
		else if (!local && ctx.currentFunction == sym) readOwnReturn(ctx, sym, read);
		return;
	}
	if (local) {
		addError(ctx, `'${sym.name}' is used before its declaration is checked, so its return type cannot be inferred yet; annotate the return type of '${sym.name}'`, read.location.line, read.location.column);
		return;
	}
	const discarded = discardedCall(ctx, read);
	if (discarded != null && laterInTheModuleWalk(ctx, sym, decl) && !hasParamTypedByDefault(sym)) {
		_discardedInFlightCalls.push({ call: discarded, sym });
		return;
	}
	if (ctx.decoratorsPending) return;
	const depth = enterOwner(sym.modulePath);
	try {
		const outer = keptComptimeOuter(ctx, sym);
		const bodyCtx = enterOwnerModule(ctx, sym);
		const owned = sym.declNode;
		const fnAfter = sym.symbolType;
		if (bodyCtx != null && owned != null && fnAfter != null && fnAfter.kind == TypeKind.Function && (isUnresolvedType(fnAfter.typeReturn) || hasParamTypedByDefault(sym))) {
			if (owned.kind == NodeKind.FunctionDecl) demandFunctionBody(bodyCtx, owned, sym);
			else if (owned.kind == NodeKind.MethodDecl) demandMethodBody(bodyCtx, owned, sym);
		}
		restoreComptimeOuter(outer);
	} finally {
		leaveOwner(depth);
	}
}

function hasParamTypedByDefault(sym: Symbol): boolean {
	const decl = sym.declNode;
	const defaults = decl == null ? null
		: decl.kind == NodeKind.FunctionDecl ? (decl.data as FunctionDeclData).fnDefaults
		: decl.kind == NodeKind.MethodDecl ? (decl.data as MethodDeclData).methodDefaults
		: null;
	if (defaults == null) return false;
	const params = sym.symbolType.typeChildren;
	for (let i = 0; i < defaults.length && i < params.length; i += 1) {
		if (defaults[i] != null && isUnresolvedType(params[i])) return true;
	}
	return false;
}

function returnInferredFromBody(sym: Symbol): boolean {
	const decl = sym.declNode;
	if (decl == null) return false;
	if (decl.kind == NodeKind.FunctionDecl) {
		const d = decl.data as FunctionDeclData;
		return d.fnReturnType == "" && d.fnBody != null;
	}
	if (decl.kind == NodeKind.MethodDecl) {
		const d = decl.data as MethodDeclData;
		return d.methodReturnType == "" && d.methodBody != null;
	}
	return false;
}

function enterOwnerModule(ctx: CheckerContext, sym: Symbol): CheckerContext | null {
	if (!isForeign(ctx, sym) || lookupModuleCtx(instantiationOf(ctx), sym.modulePath) == ctx) return ctx;
	const owner = pickBodyCtx(sym.modulePath, ctx, sym);
	if (owner.modulePath == sym.modulePath) return owner;
	const bound = boundModuleCtx(sym.modulePath);
	if (bound == null) return null;
	const program = lookupModuleProgram(instantiationOf(ctx), bound.modulePath);
	if (program != null) enterComptimeOuter(bound, program);
	return bound;
}

function isForeign(ctx: CheckerContext, sym: Symbol): boolean {
	return sym.modulePath != "" && sym.modulePath != ctx.modulePath;
}

function keptComptimeOuter(ctx: CheckerContext, sym: Symbol): ComptimeOuterCtx | null {
	const o = getComptimeOuterCtx();
	if (o == null || !isForeign(ctx, sym) || isEngineCheckMode()) return null;
	return { program: o.program, registry: o.registry, graph: o.graph, module: o.module, preludeCtx: o.preludeCtx };
}

function restoreComptimeOuter(kept: ComptimeOuterCtx | null): void {
	if (kept == null) return;
	setOuterProgramForComptime(kept.program as Node);
	setOuterCheckContext(kept.registry, kept.graph, kept.module, kept.preludeCtx);
}

function demandFunctionBody(ctx: CheckerContext, decl: Node, sym: Symbol): void {
	const d = decl.data as FunctionDeclData;
	if (sym.state == SymbolState.Checked || isGenericFn(d.fnFlags) || d.fnBody == null) return;
	const top = moduleScopeOf(ctx);
	if (top.symbols.get(sym.nameId) != sym) return;
	const saved = enterDeclarationState(ctx, top);
	const friends = expansionFriendsOf(ctx, decl);
	const friendScope = befriend(ctx, friends);
	checkFunctionDeclBody(ctx, decl, sym);
	unfriend(friendScope, friends);
	leaveDeclarationState(ctx, saved);
}

function demandMethodBody(ctx: CheckerContext, decl: Node, sym: Symbol): void {
	const d = decl.data as MethodDeclData;
	if (isGenericFn(d.methodFlags) || d.methodBody == null) return;
	const owner = methodOwnerClass(ctx, sym);
	if (owner == null) return;
	const classDecl = classDeclNodeOf(owner);
	if (classDecl == null || classDecl.kind != NodeKind.ClassDecl) return;
	const top = moduleScopeOf(ctx);
	if (top.symbols.get(owner.nameId) != owner) return;
	const saved = enterDeclarationState(ctx, top);
	ensureShaped(owner, ctx);
	instantiateParentClass(classParentOf(owner.symbolType), ctx);
	openScope(ctx.table, ScopeKind.Class);
	ctx.table.current.privateAccess = owner;
	const genericStr = declGenericParams(classDecl);
	if (genericStr != "") {
		ctx.inGenericContext = 1;
		defineTypeParams(ctx, owner, genericStr);
	}
	const friends = expansionFriendsOf(ctx, decl);
	const friendScope = befriend(ctx, friends);
	checkMethodBody(ctx, decl, sym, owner.symbolType);
	unfriend(friendScope, friends);
	if (genericStr != "") closeScope(ctx.table);
	closeScope(ctx.table);
	leaveDeclarationState(ctx, saved);
	_methodsCheckedOnDemand.add(decl);
}

function laterInTheModuleWalk(ctx: CheckerContext, sym: Symbol, decl: Node): boolean {
	if (decl.kind != NodeKind.FunctionDecl || isForeign(ctx, sym)) return false;
	const d = decl.data as FunctionDeclData;
	return d.fnBody != null && !isGenericFn(d.fnFlags) && moduleScopeOf(ctx).symbols.get(sym.nameId) == sym;
}

function discardedCall(ctx: CheckerContext, callee: Node): Node | null {
	let stmt = ctx.stmtPosExpr;
	if (stmt != null && stmt.kind == NodeKind.AwaitExpr) stmt = (stmt.data as AwaitExprData).awaitArg;
	return stmt != null && stmt.kind == NodeKind.CallExpr && (stmt.data as CallExprData).callee == callee ? stmt : null;
}

function settleDiscardedCalls(sym: Symbol): void {
	let kept = 0;
	for (const pending of _discardedInFlightCalls) {
		if (pending.sym == sym) pending.call.nodeType = sym.symbolType.typeReturn;
		else {
			_discardedInFlightCalls[kept] = pending;
			kept += 1;
		}
	}
	_discardedInFlightCalls.shrink(kept);
}

function refuseInferenceCycle(ctx: CheckerContext, at: number, read: Node, what: string): void {
	const head = routineDisplayName(ctx, _routinesInFlight[at]);
	const chain: string[] = [];
	for (let i = at; i < _routinesInFlight.length; i += 1) chain.push(routineDisplayName(ctx, _routinesInFlight[i]));
	chain.push(head);
	const through = chain.slice(1, chain.length - 1).map((n: string): string => "'" + n + "'").join(", ");
	addError(ctx, `cannot infer ${what} '${head}': ${through} ${chain.length > 3 ? "read" : "reads"} it while '${head}' is still being checked (${chain.join(" -> ")}); annotate ${what} '${head}'`,
		read.location.line, read.location.column);
}

function demandBindingType(ctx: CheckerContext, sym: Symbol, read: Node): void {
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl || decl.resolvedSym != sym) return;
	const d = decl.data as VariableDeclData;
	if (d.declType != "" || d.initializer == null) return;
	recordConsumed(sym.modulePath);
	if (sym.state == SymbolState.Checked) return;
	if (sym.state == SymbolState.Checking) {
		const at = _routinesInFlight.indexOf(sym);
		if (at < 0) return;
		if (at == _routinesInFlight.length - 1) {
			addError(ctx, `cannot infer the type of '${sym.name}': its own initializer reads it; annotate the type of '${sym.name}'`, read.location.line, read.location.column);
		} else {
			refuseInferenceCycle(ctx, at, read, "the type of");
		}
		return;
	}
	if (ctx.decoratorsPending) return;
	const depth = enterOwner(sym.modulePath);
	try {
		const outer = keptComptimeOuter(ctx, sym);
		const bodyCtx = enterOwnerModule(ctx, sym);
		if (bodyCtx != null) checkBindingOnDemand(bodyCtx, sym);
		restoreComptimeOuter(outer);
	} finally {
		leaveOwner(depth);
	}
}

function checkBindingOnDemand(ctx: CheckerContext, sym: Symbol): void {
	const decl = sym.declNode;
	const top = moduleScopeOf(ctx);
	if (decl == null || top.symbols.get(sym.nameId) != sym) return;
	const saved = enterDeclarationState(ctx, top);
	const hoistMark = ctx.pendingHoisted.length;
	checkStmt(ctx, decl);
	_bindingsCheckedOnDemand.set(decl, ctx.pendingHoisted.slice(hoistMark, ctx.pendingHoisted.length));
	ctx.pendingHoisted.shrink(hoistMark);
	leaveDeclarationState(ctx, saved);
}

function routineDisplayName(ctx: CheckerContext, sym: Symbol): string {
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.MethodDecl) return sym.name;
	const owner = methodOwnerClass(ctx, sym);
	const name = (decl.data as MethodDeclData).methodName;
	return owner != null ? owner.name + "." + name : name;
}

function moduleScopeOf(ctx: CheckerContext): Cursor<Scope> {
	let top = ctx.table.current;
	while (top.scopeKind != ScopeKind.Module && top.parent != null) top = top.parent;
	return top;
}

interface DeclarationState {
	scope: Cursor<Scope>;
	currentFunction: Symbol | null;
	currentActor: Symbol | null;
	staticBlockClass: Symbol | null;
	staticBlockPending: Node[];
	readonlyBoundary: Cursor<Scope>;
	staticInitBoundary: Cursor<Scope>;
	hookBodyBoundary: Cursor<Scope>;
	pendingSpawnThunk: boolean;
	inLoop: boolean;
	inSwitch: boolean;
	inTestBlock: boolean;
	inTryExpr: boolean;
	jsxMacroArgDepth: int32;
	matchArmExpected: Type | null;
	initTracker: InitTracker;
	ctorExits: string[][] | null;
	ctorExitsNext: string[][] | null;
	condEvalDepth: int32;
	inGenericContext: int32;
	stmtPosExpr: Node;
	typeExprSlot: Node;
	calleeExpr: Node;
	conversionOperand: Node;
	conversionTarget: Type;
	pendingTrailing: Node[];
	instantiatingCtx: CheckerContext;
}

function enterDeclarationState(ctx: CheckerContext, top: Cursor<Scope>): DeclarationState {
	const saved: DeclarationState = {
		scope: ctx.table.current,
		currentFunction: ctx.currentFunction,
		currentActor: ctx.currentActor,
		staticBlockClass: ctx.staticBlockClass,
		staticBlockPending: ctx.staticBlockPending,
		readonlyBoundary: ctx.readonlyBoundary,
		staticInitBoundary: ctx.staticInitBoundary,
		hookBodyBoundary: ctx.hookBodyBoundary,
		pendingSpawnThunk: ctx.pendingSpawnThunk,
		inLoop: ctx.inLoop,
		inSwitch: ctx.inSwitch,
		inTestBlock: ctx.inTestBlock,
		inTryExpr: ctx.inTryExpr,
		jsxMacroArgDepth: ctx.jsxMacroArgDepth,
		matchArmExpected: ctx.matchArmExpected,
		initTracker: ctx.initTracker,
		ctorExits: ctx.ctorExits,
		ctorExitsNext: ctx.ctorExitsNext,
		condEvalDepth: ctx.condEvalDepth,
		inGenericContext: ctx.inGenericContext,
		stmtPosExpr: ctx.stmtPosExpr,
		typeExprSlot: ctx.typeExprSlot,
		calleeExpr: ctx.calleeExpr,
		conversionOperand: ctx.conversionOperand,
		conversionTarget: ctx.conversionTarget,
		pendingTrailing: ctx.pendingTrailing,
		instantiatingCtx: ctx.instantiatingCtx,
	};
	ctx.table.current = top;
	ctx.currentFunction = null;
	ctx.currentActor = null;
	ctx.staticBlockClass = null;
	ctx.staticBlockPending = [];
	ctx.readonlyBoundary = null as unknown as Cursor<Scope>;
	ctx.staticInitBoundary = null as unknown as Cursor<Scope>;
	ctx.hookBodyBoundary = null as unknown as Cursor<Scope>;
	ctx.pendingSpawnThunk = false;
	ctx.inLoop = false;
	ctx.inSwitch = false;
	ctx.inTestBlock = false;
	ctx.inTryExpr = false;
	ctx.jsxMacroArgDepth = 0;
	ctx.matchArmExpected = null;
	ctx.initTracker = createInitTracker();
	ctx.ctorExits = null;
	ctx.ctorExitsNext = null;
	ctx.condEvalDepth = 0;
	ctx.inGenericContext = 0;
	ctx.stmtPosExpr = null as unknown as Node;
	ctx.typeExprSlot = null as unknown as Node;
	ctx.calleeExpr = null as unknown as Node;
	ctx.conversionOperand = null as unknown as Node;
	ctx.conversionTarget = null as unknown as Type;
	ctx.pendingTrailing = [];
	ctx.instantiatingCtx = null as unknown as CheckerContext;
	return saved;
}

function leaveDeclarationState(ctx: CheckerContext, saved: DeclarationState): void {
	ctx.table.current = saved.scope;
	ctx.currentFunction = saved.currentFunction;
	ctx.currentActor = saved.currentActor;
	ctx.staticBlockClass = saved.staticBlockClass;
	ctx.staticBlockPending = saved.staticBlockPending;
	ctx.readonlyBoundary = saved.readonlyBoundary;
	ctx.staticInitBoundary = saved.staticInitBoundary;
	ctx.hookBodyBoundary = saved.hookBodyBoundary;
	ctx.pendingSpawnThunk = saved.pendingSpawnThunk;
	ctx.inLoop = saved.inLoop;
	ctx.inSwitch = saved.inSwitch;
	ctx.inTestBlock = saved.inTestBlock;
	ctx.inTryExpr = saved.inTryExpr;
	ctx.jsxMacroArgDepth = saved.jsxMacroArgDepth;
	ctx.matchArmExpected = saved.matchArmExpected;
	ctx.initTracker = saved.initTracker;
	ctx.ctorExits = saved.ctorExits;
	ctx.ctorExitsNext = saved.ctorExitsNext;
	ctx.condEvalDepth = saved.condEvalDepth;
	ctx.inGenericContext = saved.inGenericContext;
	ctx.stmtPosExpr = saved.stmtPosExpr;
	ctx.typeExprSlot = saved.typeExprSlot;
	ctx.calleeExpr = saved.calleeExpr;
	ctx.conversionOperand = saved.conversionOperand;
	ctx.conversionTarget = saved.conversionTarget;
	ctx.pendingTrailing = saved.pendingTrailing;
	ctx.instantiatingCtx = saved.instantiatingCtx;
}

function refuseAccessorOverField(ctx: CheckerContext, node: Node, receiver: Type | null, routineName: string, at: SourceLocation): void {
	if (!node.flags.has(NodeFlag.Accessor) || receiver == null) return;
	const prop = routineName.slice(4, routineName.length);
	if (isUnresolvedType(getProperty(receiver, prop))) return;
	addError(ctx, `Duplicate identifier '${prop}': '${typeDisplayName(receiver)}' has a field and an accessor of that name`, at.line, at.column);
}

// The reference refuses a second routine with equal parameters in one scope (wrongRedefinition);
// a class's methods are the routines of its type, so an extension that repeats one is refused
// where it is written instead of shadowing the method at every call.
function refuseExtensionOverMethod(ctx: CheckerContext, sym: Symbol, fnType: Type, name: string, at: SourceLocation): void {
	if (ctx.extensionRegistry == null || sym.symbolKind != SymbolKind.Function || !isInstanceExtension(sym)) return;
	const receiver = unwrapRef(fnType.typeChildren[0]);
	if (receiver == null || receiver.kind == TypeKind.Error || withoutReadonlyView(receiver).kind == TypeKind.GenericParam) return;
	for (const ext of findAllExtensionsByName(ctx.extensionRegistry, name)) {
		const method = ext.sym;
		if (method == null || method == sym || ext.isStatic || method.declNode == null || method.declNode.kind != NodeKind.MethodDecl) continue;
		ensureShaped(method, ctx);
		const methodType = getExtFnType(ext);
		if (methodType.kind != TypeKind.Function || methodType.typeChildren.length != fnType.typeChildren.length || hasGenericParams(methodType)) continue;
		const owner = unwrapRef(methodType.typeChildren[0]);
		if (!(sameType(owner, receiver) || isAssignable(receiver, owner)) || !sameParamsAfterReceiver(methodType, fnType)) continue;
		const params: string[] = [];
		for (let i = 1; i < fnType.typeChildren.length; i += 1) params.push(typeDisplayName(fnType.typeChildren[i]));
		addError(ctx, `${typeDisplayName(receiver)} already has method ${name}(${params.join(", ")}); an extension with the same name and parameters would shadow it`, at.line, at.column);
		return;
	}
}

function isInstanceExtension(sym: Symbol): boolean {
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.FunctionDecl) return false;
	const flags = (decl.data as FunctionDeclData).fnFlags;
	return getExtTypeName(flags) != "" && !isStaticExtensionFlag(flags);
}

function sameParamsAfterReceiver(a: Type, b: Type): boolean {
	for (let i = 1; i < a.typeChildren.length; i += 1) {
		if (!sameType(a.typeChildren[i], b.typeChildren[i])) return false;
	}
	return true;
}

export function checkFunctionOnDemand(ctx: CheckerContext, sym: Symbol): void {
	const decl = sym.declNode;
	if (sym.symbolKind != SymbolKind.Function || decl == null || decl.kind != NodeKind.FunctionDecl) return;
	if (sym.state == SymbolState.Checking || sym.modulePath != ctx.modulePath || ctx.decoratorsPending) return;
	demandFunctionBody(ctx, decl, sym);
}

function settleInheritedFields(ctx: CheckerContext, node: Node, sym: Symbol): void {
	const own = unwrapRef(sym.symbolType);
	for (let i = 0; i < own.typeNames.length; i += 1) {
		const name = own.typeNames[i];
		if (isUnresolvedFieldType(own.typeChildren[i]) && inferredFieldDecl(node, name, false) == null) demandFieldType(ctx, sym, name, false, node);
	}
}

function checkClassDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as ClassDeclData;
	const sym = node.resolvedSym;
	if (sym == null) throw new Error(`internal: class '${d.className}' reached its check without the symbol collect declared for it`);

	// Demand-driven: ensure class fields/methods are shaped
	ensureShaped(sym, ctx);
	sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.className.length, sym, sym.symbolType, SymbolKind.Class, d.className, "", true);

	if (sym.state == SymbolState.Checked) return;
	sym.state = SymbolState.Checking;
	instantiateParentClass(classParentOf(sym.symbolType), ctx);
	settleInheritedFields(ctx, node, sym);

	openScope(ctx.table, ScopeKind.Class);
	ctx.table.current.privateAccess = sym;
	// Register the class's generic parameters (e.g. T in `class Set<T>`) so member
	// bodies — notably the constructor — can resolve them. Without this, a body
	// expression like `new Map<T, T>()` inside the constructor fails lookupSymbol("T"),
	// falls back to unknown, and monomorphizes to `Map<unknown, unknown>`.
	// Mirrors resolveClass (resolvePass.ms): opens a separate ScopeKind.Block nested
	// inside the Class scope so generic-param symbols don't pollute the Class scope.
	const genericStr = declGenericParams(node);
	const hasGenerics = genericStr != "";
	if (hasGenerics) {
		ctx.inGenericContext += 1;
		defineTypeParams(ctx, sym, genericStr);
	}
	let ctorExits: string[][] | null = null;
	const members = takeUnits(node);
	try {
		for (const member of members) {
			const bodyExits: string[][] | null = member.kind == NodeKind.ConstructorDecl && !isCtorSignature(member) ? [] : null;
			ctx.ctorExitsNext = bodyExits;
			checkNeedsFirst(ctx, classMemberDecl(member), 0);
			checkClassMember(ctx, member, d.className, sym.symbolType);
			ctx.ctorExitsNext = null;
			if (bodyExits == null) continue;
			if (ctorExits == null) ctorExits = [];
			const cd = member.data as ConstructorDeclData;
			for (const exit of bodyExits) {
				for (let i = 0; i < cd.ctorParamProps.length; i += 1) {
					if (cd.ctorParamProps[i] != null) exit.push("this." + cd.ctorParams[i]);
				}
				ctorExits.push(exit);
			}
		}
	} finally {
		putUnits(node, members);
	}
	refuseUnassignedFields(ctx, d.classBody, ctorExits);
	checkOverloadSets(ctx, d.classBody);
	refuseAbstractMisuse(ctx, node, sym);
	for (const written of d.classImplements) {
		refuseUnimplemented(ctx, node, sym.symbolType, written);
	}
	if (hasGenerics) {
		ctx.inGenericContext -= 1;
		closeScope(ctx.table);
	}
	closeScope(ctx.table);

	sym.state = SymbolState.Checked;
	mintCtorVariants(ctx, sym);
}

// An abstract method lives only in an abstract class and has no body, and a concrete class
// answers every abstract method it inherits, so a call through the base always finds a body.
function refuseAbstractMisuse(ctx: CheckerContext, node: Node, sym: Symbol): void {
	const d = node.data as ClassDeclData;
	const abstractClass = node.flags.has(NodeFlag.Abstract);
	for (const raw of d.classBody) {
		const member = classMemberDecl(raw);
		if (!member.flags.has(NodeFlag.Abstract) || member.kind != NodeKind.MethodDecl) continue;
		const md = member.data as MethodDeclData;
		const at = md.nameLocation;
		if (!abstractClass) addError(ctx, `Abstract methods can only appear within an abstract class: '${md.methodName}' is in the class '${d.className}'`, at.line, at.column);
		else if (md.methodIsStatic) addError(ctx, `'static' modifier cannot be used with 'abstract' modifier: '${md.methodName}'`, at.line, at.column);
		else if (md.methodBody.kind == NodeKind.BlockStmt && (md.methodBody.data as BlockStmtData).statements.length > 0) {
			addError(ctx, `Method '${md.methodName}' cannot have an implementation because it is marked abstract`, at.line, at.column);
		}
	}
	if (abstractClass) return;
	const answered = new HashSet<string>();
	addConcreteMethodNames(d.classBody, answered);
	let parent = parentClassSymOf(sym);
	while (parent != null) {
		const pd = classDeclNodeOf(parent);
		if (pd == null || pd.kind != NodeKind.ClassDecl) return;
		const parentData = pd.data as ClassDeclData;
		for (const raw of parentData.classBody) {
			const member = classMemberDecl(raw);
			if (!member.flags.has(NodeFlag.Abstract) || member.kind != NodeKind.MethodDecl) continue;
			const name = (member.data as MethodDeclData).methodName;
			if (answered.has(name)) continue;
			answered.add(name);
			addError(ctx, `Non-abstract class '${d.className}' does not implement inherited abstract member '${name}' from class '${parentData.className}'`,
				d.nameLocation.line, d.nameLocation.column);
		}
		addConcreteMethodNames(parentData.classBody, answered);
		parent = parentClassSymOf(parent);
	}
}

function addConcreteMethodNames(body: Node[], names: HashSet<string>): void {
	for (const raw of body) {
		const member = classMemberDecl(raw);
		if (member.kind != NodeKind.MethodDecl || member.flags.has(NodeFlag.Abstract)) continue;
		const md = member.data as MethodDeclData;
		if (!md.methodIsStatic) names.add(md.methodName);
	}
}

function refuseUnimplemented(ctx: CheckerContext, node: Node, classType: Type, written: string): void {
	const d = node.data as ClassDeclData;
	const at = d.nameLocation;
	const implemented = resolveAnnotation(written, ctx, at.line, at.column);
	if (isUnresolvedType(implemented) || implemented.kind == TypeKind.Error) return;
	const shape = peelToStructOrUnion(implemented);
	if (shape == null || shape.kind != TypeKind.Struct) {
		addError(ctx, `Class '${d.className}' can only implement an object type, and '${written}' is not one`,
			at.line, at.column);
		return;
	}
	if (holdsMembersOf(classType, implemented)) return;
	const role = shape.sym != null && shape.sym.symbolKind == SymbolKind.Class ? "class" : "interface";
	const own = unwrapRef(classType);
	let memberRefused = false;
	for (const raw of d.classBody) {
		const member = classMemberDecl(raw);
		if (member.kind != NodeKind.PropertyDecl || (member.data as PropertyDeclData).propIsStatic) continue;
		const name = (member.data as PropertyDeclData).propName;
		const si = own.typeNames.indexOf(name);
		const ti = shape.typeNames.indexOf(name);
		if (si < 0 || ti < 0) continue;
		const why = fieldRefusal(own.typeChildren[si], shape.typeChildren[ti]);
		if (why == "") continue;
		addError(ctx, `Property '${name}' in class '${d.className}' is not assignable to the same property`
			+ ` in ${role} '${written}': ${why}`, member.location.line, member.location.column);
		memberRefused = true;
	}
	if (memberRefused) return;
	addError(ctx, `Class '${d.className}' incorrectly implements ${role} '${written}'`
		+ unimplementedReason(d, own, shape, classType, implemented), at.line, at.column);
}

function fieldRefusal(held: Type, wanted: Type): string {
	const reprDiffers = fieldReprMismatch(held, wanted);
	if (!reprDiffers && isAssignable(held, wanted)) return "";
	const heldText = typeDisplayName(held);
	const wantedText = typeDisplayName(wanted);
	const payload = isMaybeType(wanted) && !isMaybeType(held) ? wanted.typeReturn : null;
	if (reprDiffers || (payload != null && isAssignable(held, payload))) {
		return `'${heldText}' and '${wantedText}' are stored differently, and a structural match is a pointer cast`;
	}
	return `type '${heldText}' is not assignable to type '${wantedText}'`;
}

function unimplementedReason(d: ClassDeclData, own: Type, shape: Type, classType: Type, implemented: Type): string {
	const missing: string[] = [];
	for (let ti = 0; ti < shape.typeNames.length; ti += 1) {
		const name = shape.typeNames[ti];
		const si = own.typeNames.indexOf(name);
		if (si < 0) {
			missing.push(name);
			continue;
		}
		const why = fieldRefusal(own.typeChildren[si], shape.typeChildren[ti]);
		if (why != "") return `: property '${name}' of '${d.className}': ${why}`;
	}
	if (missing.length == 0) return explainMemberPrefix(classType, implemented);
	const listed = "'" + missing.join("', '") + "'";
	const routines: string[] = [];
	const plainMethods: string[] = [];
	for (const raw of d.classBody) {
		const member = classMemberDecl(raw);
		if (member.kind != NodeKind.MethodDecl) continue;
		const routine = (member.data as MethodDeclData).methodName;
		for (const name of missing) {
			const named = routine == name || routine == "get_" + name || routine == "set_" + name;
			if (named && !routines.includes(name)) routines.push(name);
			if (routine == name && !plainMethods.includes(name)) plainMethods.push(name);
		}
	}
	const asRoutine = routines.length == 0 ? ""
		: ` ('${routines.join("', '")}' is declared there as a method or accessor, which is not a field of the instance${plainMethods.length == 0 ? "" : `; write it as the property \`${plainMethods[0]} = () => ...\``})`;
	return missing.length == 1
		? `: property ${listed} is missing in '${d.className}'${asRoutine}`
		: `: properties ${listed} are missing in '${d.className}'${asRoutine}`;
}

function refuseUnassignedFields(ctx: CheckerContext, body: Node[], ctorExits: string[][] | null): void {
	if (ctorExits == null) return;
	for (const raw of body) {
		let member = raw;
		if (member.kind == NodeKind.DecoratedDecl) {
			const dd = member.data as DecoratedDeclData;
			if (dd.decoratedNode != null) member = dd.decoratedNode;
		}
		if (member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (pd.propIsStatic || pd.propInitializer != null || !requiresInit(ctx, member.nodeType)) continue;
		let assigned = true;
		for (const exit of ctorExits) {
			if (!exit.includes("this." + pd.propName)) assigned = false;
		}
		if (assigned) continue;
		addError(ctx, `Field '${pd.propName}' has no initializer and is not assigned on every path of the constructor: ${noDefaultReason(ctx, member.nodeType)} — initialize it ('${pd.propName}: ${pd.propType} = ...'), assign it in the constructor, or declare it optional with '?'`, member.location.line, member.location.column);
	}
}

function checkActorDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as ActorDeclData;
	const sym = node.resolvedSym;
	if (sym == null) throw new Error(`internal: actor '${d.actorName}' reached its check without the symbol collect declared for it`);

	ensureShaped(sym, ctx);
	sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.actorName.length, sym, sym.symbolType, SymbolKind.Actor, d.actorName, "", true);

	if (sym.state == SymbolState.Checked) return;
	sym.state = SymbolState.Checking;

	// Validate actor method constraints: no async, no generator (actor methods are inherently async via mailbox)
	for (const member of d.actorBody) {
		let m = member;
		if (m.kind == NodeKind.DecoratedDecl) {
			const dd = m.data as DecoratedDeclData;
			if (dd.decoratedNode != null) m = dd.decoratedNode;
		}
		if (m.kind == NodeKind.MethodDecl) {
			const md = m.data as MethodDeclData;
			const routine = routineFlagSet(md.methodFlags);
			if (routine.has(RoutineFlag.Async)) {
				addError(ctx, `actor methods are inherently async — remove 'async' from '${md.methodName}'`,
					m.location.line, m.location.column);
			}
			if (routine.has(RoutineFlag.Generator)) {
				addError(ctx, `actor methods cannot be generators — '${md.methodName}' uses yield which is incompatible with message passing`,
					m.location.line, m.location.column);
			}
			if (md.methodName == "onTerminate") checkActorHookEffects(ctx, m, md.methodName, d.actorName);
			// Lifecycle hooks: validate signatures
			if (md.methodName == "onTerminate") {
				if (md.methodParams.length != 2) {
					addError(ctx, `onTerminate must have exactly one parameter (reason: ExitReason)`,
						m.location.line, m.location.column);
				}
				if (md.methodReturnType != "" && md.methodReturnType != "void") {
					addError(ctx, `onTerminate must return void`, m.location.line, m.location.column);
				}
			}
			if (md.methodName == "onExit") {
				if (md.methodParams.length != 3) {
					addError(ctx, `onExit must have two parameters (childPid: int64, reason: ExitReason)`,
						m.location.line, m.location.column);
				}
				if (md.methodReturnType != "" && md.methodReturnType != "void") {
					addError(ctx, `onExit must return void`, m.location.line, m.location.column);
				}
			}
			if (md.methodName == "onDown") {
				if (md.methodParams.length != 4) {
					addError(ctx, `onDown must have three parameters (ref: number, pid: int64, reason: ExitReason)`,
						m.location.line, m.location.column);
				}
				if (md.methodReturnType != "" && md.methodReturnType != "void") {
					addError(ctx, `onDown must return void`, m.location.line, m.location.column);
				}
			}
			if (md.methodName == "onIdle") {
				if (md.methodParams.length != 1) {
					addError(ctx, `onIdle must have no parameters (only implicit this)`,
						m.location.line, m.location.column);
				}
				if (md.methodReturnType != "" && md.methodReturnType != "void") {
					addError(ctx, `onIdle must return void`, m.location.line, m.location.column);
				}
			}
		}
	}

	openScope(ctx.table, ScopeKind.Class);
	ctx.table.current.privateAccess = sym;
	const prevActor = ctx.currentActor;
	ctx.currentActor = sym;
	const genericStr = declGenericParams(node);
	const hasGenerics = genericStr != "";
	if (hasGenerics) {
		ctx.inGenericContext += 1;
		defineTypeParams(ctx, sym, genericStr);
	}
	for (const member of d.actorBody) {
		checkClassMember(ctx, member, d.actorName, sym.symbolType);
		checkActorStaticField(ctx, member);
		checkActorNonisolatedField(ctx, sym, member);
		if (!hasGenerics) checkActorReplies(ctx, member);
		checkActorMethodModuleState(ctx, d.actorName, member);
	}
	checkActorStoredClosures(ctx, d.actorName, d.actorBody);
	if (hasGenerics) {
		ctx.inGenericContext -= 1;
		closeScope(ctx.table);
	}
	ctx.currentActor = prevActor;
	closeScope(ctx.table);

	sym.state = SymbolState.Checked;
}

function declaresStaticMember(classSym: Symbol, name: string): boolean {
	let cur = parentClassSymOf(classSym);
	for (let depth = 0; cur != null && depth < 64; depth += 1) {
		const body = classDeclNodeOf(cur);
		if (body != null) {
			for (const declared of membersOf(body)) {
				const member = declared.kind == NodeKind.DecoratedDecl ? (declared.data as DecoratedDeclData).decoratedNode : declared;
				if (member.kind == NodeKind.MethodDecl && (member.data as MethodDeclData).methodIsStatic && (member.data as MethodDeclData).methodName == name) return true;
				if (member.kind == NodeKind.PropertyDecl && (member.data as PropertyDeclData).propIsStatic && (member.data as PropertyDeclData).propName == name) return true;
			}
		}
		cur = parentClassSymOf(cur);
	}
	return false;
}

function refuseOrphanOverride(ctx: CheckerContext, d: MethodDeclData, className: string, classType: Type): void {
	if (!routineFlagSet(d.methodFlags).has(RoutineFlag.Override) || classType == null || classType.sym == null) return;
	const parent = classDeclaredParentOf(classType);
	if (parent == null) {
		addError(ctx, `This member cannot have an 'override' modifier because its containing class '${className}' does not extend another class`, d.nameLocation.line, d.nameLocation.column);
		return;
	}
	if (d.methodIsStatic ? declaresStaticMember(classType.sym, d.methodName) : dispatchOverriddenEntry(ctx.dispatchRegistry, classType.sym, d.methodName) != null) return;
	addError(ctx, `This member cannot have an 'override' modifier because it is not declared in the base class '${typeDisplayName(parent)}'`, d.nameLocation.line, d.nameLocation.column);
}

function checkOverride(ctx: CheckerContext, d: MethodDeclData, className: string, classType: Type): DispMethodEntry | null {
	if (classType == null || classType.sym == null) return null;
	const base = dispatchOverriddenEntry(ctx.dispatchRegistry, classType.sym, d.methodName);
	if (base == null) return null;
	let baseDecl = base.sym.declNode;
	if (baseDecl != null && baseDecl.kind == NodeKind.DecoratedDecl) baseDecl = (baseDecl.data as DecoratedDeclData).decoratedNode;
	const baseGeneric = baseDecl != null && baseDecl.kind == NodeKind.MethodDecl && isGenericFn((baseDecl.data as MethodDeclData).methodFlags);
	if (baseGeneric || isGenericFn(d.methodFlags)) {
		addError(ctx, `Method '${className}.${d.methodName}' overrides '${base.classSym.name}.${d.methodName}'; a method with its own type parameters cannot override or be overridden`,
			d.nameLocation.line, d.nameLocation.column);
		return null;
	}
	if (symGenericParams(base.classSym) != "" || symGenericParams(classType.sym) != "") {
		addError(ctx, `Method '${className}.${d.methodName}' overrides '${base.classSym.name}.${d.methodName}'; a method of a generic class cannot override or be overridden`,
			d.nameLocation.line, d.nameLocation.column);
		return null;
	}
	if (baseDecl == null || baseDecl.kind != NodeKind.MethodDecl) return null;
	const own = dispatchDeclaredEntry(ctx.dispatchRegistry, classType.sym, d.methodName);
	if (base.overloaded || own == null || own.overloaded) return null;
	return base;
}

function refuseOverrideSignature(ctx: CheckerContext, d: MethodDeclData, className: string, fn: Type | null, base: DispMethodEntry): void {
	let baseDecl = base.sym.declNode;
	if (baseDecl.kind == NodeKind.DecoratedDecl) baseDecl = (baseDecl.data as DecoratedDeclData).decoratedNode;
	const baseD = baseDecl.data as MethodDeclData;
	const baseFn = base.sym.symbolType;
	if (fn == null || baseFn == null || fn.kind != TypeKind.Function || baseFn.kind != TypeKind.Function) return;
	const baseName = base.classSym.name;
	const pair = `Method '${overrideSignature(className, d.methodName, d.methodParams, fn)}' overrides '${overrideSignature(baseName, d.methodName, baseD.methodParams, baseFn)}', but `;
	for (let i = 1; i < fn.typeChildren.length && i < d.methodParams.length; i += 1) {
		const taken = fn.typeChildren[i];
		if (i >= baseFn.typeChildren.length) {
			if (d.methodDefaults == null || i >= d.methodDefaults.length || d.methodDefaults[i] == null) {
				addError(ctx, `${pair}parameter '${d.methodParams[i]}' has no default and a call through '${baseName}' never passes it; give it a default or remove it`,
					d.nameLocation.line, d.nameLocation.column);
				return;
			}
			continue;
		}
		const passed = baseFn.typeChildren[i];
		if (isUnresolvedType(taken) || isUnresolvedType(passed) || isAssignable(passed, taken)) continue;
		addError(ctx, `${pair}parameter '${d.methodParams[i]}' takes ${typeDisplayName(taken)} and a call through '${baseName}' passes it ${typeDisplayName(passed)}; declare the parameter ${typeDisplayName(passed)} and narrow it inside`,
			d.nameLocation.line, d.nameLocation.column);
		return;
	}
	const held = fn.typeReturn;
	const slot = baseFn.typeReturn;
	if (held == null || slot == null || slot.kind == TypeKind.Void || isUnresolvedType(held) || isUnresolvedType(slot) || isAssignable(held, slot)) return;
	addError(ctx, `${pair}it returns ${typeDisplayName(held)} and a call through '${baseName}' expects ${typeDisplayName(slot)}; declare the return type ${typeDisplayName(slot)}`,
		d.nameLocation.line, d.nameLocation.column);
}

function overrideSignature(owner: string, name: string, params: string[], fn: Type): string {
	const parts: string[] = [];
	for (let i = 1; i < params.length && i < fn.typeChildren.length; i += 1) parts.push(`${params[i]}: ${typeDisplayName(fn.typeChildren[i])}`);
	return `${owner}.${name}(${parts.join(", ")}): ${typeDisplayName(fn.typeReturn)}`;
}

function checkOverrideSinkMode(ctx: CheckerContext, d: MethodDeclData, sym: Symbol, className: string, classType: Type): void {
	if (classType == null || classType.sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return;
	const base = dispatchOverriddenEntry(ctx.dispatchRegistry, classType.sym, d.methodName);
	if (base == null || base.overloaded || base.sym.symbolType == null || base.sym.symbolType.kind != TypeKind.Function) return;
	const own = sym.symbolType.typeChildren;
	const inherited = base.sym.symbolType.typeChildren;
	if (own.length != inherited.length) return;
	for (let i = 0; i < own.length; i += 1) {
		if (!sinkModeDiffers(own[i], inherited[i])) continue;
		addError(ctx, `Method '${className}.${d.methodName}' overrides '${base.classSym.name}.${d.methodName}' but parameter ${i} is ${own[i].kind == TypeKind.Sink ? "sink" : "not sink"} where the overridden one is ${own[i].kind == TypeKind.Sink ? "not sink" : "sink"}; an override keeps the ownership mode of every parameter`,
			d.nameLocation.line, d.nameLocation.column);
		return;
	}
}

function checkClassMember(ctx: CheckerContext, node: Node, className: string, classType: Type): void {
	if (node == null) return;
	const friends = expansionFriendsOf(ctx, node);
	if (friends.length == 0) {
		checkClassMemberNode(ctx, node, className, classType);
		return;
	}
	const scope = befriend(ctx, friends);
	checkClassMemberNode(ctx, node, className, classType);
	unfriend(scope, friends);
}

let _fieldsCheckedOnDemand: HashSet<Node> = new HashSet<Node>();
let _fieldsInFlight: Node[] = [];

function storeFieldType(owner: Type, name: string, held: Type): void {
	const slot = owner.typeNames.indexOf(name);
	if (slot < 0) throw new Error(`internal: inferred field '${name}' has no slot in its class`);
	owner.typeChildren[slot] = held;
}

function settleInferredField(ctx: CheckerContext, node: Node, pd: PropertyDeclData, classType: Type): void {
	const init = pd.propInitializer;
	if (init == null || init.nodeType == null || isUnresolvedType(init.nodeType) || !isUnresolvedFieldType(node.nodeType)) return;
	const stored = storedTypeOfNullRead(init, init.nodeType, init.nodeType);
	const held = closureStorageType(stored);
	if (held != stored) pd.propInitializer = fitNode(ctx, init, held, stored);
	node.nodeType = held;
	if (node.resolvedSym != null) node.resolvedSym.symbolType = held;
	if (!pd.propIsStatic) storeFieldType(unwrapRef(classType), pd.propName, held);
}

function isUnresolvedFieldType(t: Type | null): boolean {
	return t == null || isUnresolvedType(t);
}

function inferredFieldDecl(classDecl: Node, name: string, isStatic: boolean): Node | null {
	const body = membersOf(classDecl);
	for (const raw of body) {
		const member = classMemberDecl(raw);
		if (member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (pd.propName == name && pd.propIsStatic == isStatic) return pd.propType == "" && pd.propInitializer != null ? member : null;
	}
	return null;
}

function demandFieldType(ctx: CheckerContext, owner: Symbol, name: string, isStatic: boolean, read: Node): void {
	let declaring: Symbol | null = owner;
	let member: Node | null = null;
	let classDecl: Node | null = null;
	while (declaring != null && declaring.symbolKind == SymbolKind.Class) {
		classDecl = classDeclNodeOf(declaring);
		if (classDecl == null || classDecl.kind != NodeKind.ClassDecl) return;
		member = inferredFieldDecl(classDecl, name, isStatic);
		if (member != null || isStatic) break;
		const parent = classParentOf(declaring.symbolType);
		const parentSym = parent == null ? null : unwrapRef(parent).sym;
		declaring = parentSym != null || parent == null ? parentSym : lookupSymbol(ctx.table, unwrapRef(parent).typeName);
	}
	if (member == null || declaring == null || classDecl == null) return;
	recordConsumed(declaring.modulePath);
	const field = member;
	if (!isUnresolvedFieldType(field.nodeType)) {
		copyFieldToSubclass(owner, declaring, name, field, isStatic);
		return;
	}
	if (_fieldsInFlight.indexOf(field) >= 0) {
		addError(ctx, `'${name}' implicitly has type any because it does not have a type annotation and is referenced directly or indirectly in its own initializer`, read.location.line, read.location.column);
		field.nodeType = errorType();
		if (!isStatic) storeFieldType(unwrapRef(declaring.symbolType), name, field.nodeType);
		return;
	}
	if (ctx.decoratorsPending) return;
	const cls = declaring;
	const depth = enterOwner(cls.modulePath);
	try {
		const outer = keptComptimeOuter(ctx, cls);
		const bodyCtx = enterOwnerModule(ctx, cls);
		if (bodyCtx != null) demandFieldBody(bodyCtx, cls, classDecl, field);
		restoreComptimeOuter(outer);
	} finally {
		leaveOwner(depth);
	}
	copyFieldToSubclass(owner, cls, name, field, isStatic);
}

function copyFieldToSubclass(owner: Symbol, declaring: Symbol, name: string, field: Node, isStatic: boolean): void {
	if (isStatic || declaring == owner || isUnresolvedFieldType(field.nodeType)) return;
	const ownStruct = unwrapRef(owner.symbolType);
	if (ownStruct.typeNames.indexOf(name) >= 0) storeFieldType(ownStruct, name, field.nodeType!);
}

function demandFieldBody(ctx: CheckerContext, cls: Symbol, classDecl: Node, field: Node): void {
	const genericStr = declGenericParams(classDecl);
	const top = moduleScopeOf(ctx);
	if (genericStr != "" || top.symbols.get(cls.nameId) != cls) return;
	const saved = enterDeclarationState(ctx, top);
	ensureShaped(cls, ctx);
	instantiateParentClass(classParentOf(cls.symbolType), ctx);
	openScope(ctx.table, ScopeKind.Class);
	ctx.table.current.privateAccess = cls;
	checkClassMemberNode(ctx, field, cls.name, cls.symbolType);
	_fieldsCheckedOnDemand.add(field);
	closeScope(ctx.table);
	leaveDeclarationState(ctx, saved);
}

function checkClassMemberNode(ctx: CheckerContext, node: Node, className: string, classType: Type): void {
	// DecoratedDecl wrapping a class member — unwrap and check the inner node
	if (node.kind == NodeKind.DecoratedDecl) {
		const dd = node.data as DecoratedDeclData;
		if (dd.decoratedNode != null) checkClassMember(ctx, dd.decoratedNode, className, classType);
		return;
	}
	match (node.kind) {
		NodeKind.PropertyDecl => {
			const pd = node.data as PropertyDeclData;
			const fieldSym = makeSymbol(pd.propName, SymbolKind.Property, node.nodeType, false);
			fieldSym.state = SymbolState.Shaped;
			sgRecordSym(ctx, node.location.line, node.location.column, node.location.column + pd.propName.length, fieldSym, node.nodeType, SymbolKind.Property, pd.propName, className, true);
			if (pd.propInitializer != null && _fieldsCheckedOnDemand.has(node)) {
				_fieldsCheckedOnDemand.delete(node);
			} else if (pd.propInitializer != null) {
				const savedBoundary = ctx.staticInitBoundary;
				if (pd.propIsStatic) {
					ctx.staticInitBoundary = ctx.table.current;
					openStaticReceiverScope(ctx, classType.sym);
				} else {
					openInstanceReceiverScope(ctx, node, classType);
				}
				const hoistMark = ctx.pendingHoisted.length;
				const inferring = pd.propType == "";
				if (inferring) _fieldsInFlight.push(node);
				checkExpr(ctx, pd.propInitializer, node.nodeType);
				if (inferring) _fieldsInFlight.pop();
				if (inferring) refuseGenericRoutineBinding(ctx, pd.propInitializer, `field '${pd.propName}'`);
				if (!pd.propIsStatic && takeDefaultArgTemps(ctx, hoistMark).length > 0) {
					addError(ctx, "the initializer of field '" + pd.propName + "' passes an argument that a default value reads, and a field initializer has no statement to bind it in — pass a variable, or assign the field in the constructor",
						pd.propInitializer.location.line, pd.propInitializer.location.column);
				}
				if (node.nodeType != null && pd.propInitializer.nodeType != null) {
					pd.propInitializer = fitNode(ctx, pd.propInitializer, node.nodeType, pd.propInitializer.nodeType);
				}
				if (inferring) settleInferredField(ctx, node, pd, classType);
				closeScope(ctx.table);
				ctx.staticInitBoundary = savedBoundary;
			}
		},
		NodeKind.MethodDecl => {
			const d = node.data as MethodDeclData;
			const methodSym = node.resolvedSym;
			const sym = methodSym != null ? methodSym : makeSymbol(d.methodName, SymbolKind.Method, inferredType(), false);
			const routine = routineFlagSet(d.methodFlags);
			if (routine.has(RoutineFlag.Async)) setFlag(sym, SymbolFlag.Async);
			const actorMethod = ctx.currentActor != null && ctx.currentActor.symbolType == classType;
			if (!actorMethod && sym.symbolType.kind == TypeKind.Function) refuseBareAsyncReturn(ctx, routine, sym.symbolType.typeReturn, d.methodReturnType != "", d.methodName, (d.methodIsStatic ? "static async " : "async ") + d.methodName, d.nameLocation);
			sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.methodName.length, sym, sym.symbolType, SymbolKind.Method, d.methodName, className, true);
			refuseOrphanOverride(ctx, d, className, classType);
			const overridden = d.methodIsStatic ? null : checkOverride(ctx, d, className, classType);
			if (!d.methodIsStatic) checkOverrideSinkMode(ctx, d, sym, className, classType);
			refuseAccessorOverField(ctx, node, classType, d.methodName, d.nameLocation);
			// Skip body check for generic methods (body re-checked per instantiation,
			// like top-level generic fns at checkFunctionDecl:358).
			if (!isGenericFn(d.methodFlags)) {
				if (_methodsCheckedOnDemand.has(node)) _methodsCheckedOnDemand.delete(node);
				else checkMethodBody(ctx, node, sym, classType);
			} else if (isGenericFn(d.methodFlags)) {
				markBodyIdentifiersUsed(ctx, d.methodBody);
				recordOutsideReads(ctx, d.methodParams, d.methodBody);
			}
			if (overridden != null) refuseOverrideSignature(ctx, d, className, sym.symbolType, overridden);
		},
		NodeKind.ConstructorDecl => {
			const d = node.data as ConstructorDeclData;
			const ctorSym = node.resolvedSym;
			if (ctorSym == null && classType.sym != null && isRefusedActorBody(classType.sym, node)) return;
			if (ctorSym == null) throw new Error(`internal: the constructor of '${className}' reached its body check without a routine symbol`);
			if (d.ctorParams.length > 0 && d.ctorParams[0] == "this") addError(ctx, "a constructor has no 'this' parameter", node.location.line, node.location.column);
			const ctorParams: string[] = ["this"];
			for (let cpi = 0; cpi < d.ctorParams.length; cpi += 1) {
				ctorParams.push(d.ctorParams[cpi]);
			}
			const ctorLocs: SourceLocation[] = [null as unknown as SourceLocation];
			if (node.paramLocations != null) {
				for (const loc of node.paramLocations) { ctorLocs.push(loc); }
			}
			sgRecordSym(ctx, node.location.line, node.location.column, node.location.column + 11, ctorSym, ctorSym.symbolType, SymbolKind.Method, "constructor", className, true);
			const ctorDefaults: Node[] = [null as unknown as Node];
			if (d.ctorDefaults != null) {
				for (const def of d.ctorDefaults) ctorDefaults.push(def);
			}
			if (extendsParentClass(classType)) refuseThisBeforeSuper(ctx, d.ctorBody);
			node.paramSyms = checkFunctionBody(ctx, ctorSym, ctorParams, d.ctorBody, ctorLocs, ctorDefaults);
			if (node.nodeType != null && node.nodeType.kind == TypeKind.Function) settleParamsTypedByDefault(node.nodeType, ctorSym.symbolType, 1);
			noteCtorSunkParams(ctx, ctorSym, node, classType.sym);
		},
		NodeKind.BlockStmt => checkStaticBlockMember(ctx, node, classType.sym),
		_ => {},
	};
}

function extendsParentClass(classType: Type): boolean {
	const decl = classType.sym != null ? classDeclNodeOf(classType.sym) : null;
	return decl != null && decl.kind == NodeKind.ClassDecl && (decl.data as ClassDeclData).classExtends != "";
}

// A derived constructor's `this` exists only once `super(...)` has returned, on every path to the access.
function refuseThisBeforeSuper(ctx: CheckerContext, node: Node): void {
	match (node.kind) {
		NodeKind.FunctionDecl | NodeKind.FunctionExpr | NodeKind.ArrowFunction | NodeKind.ClassDecl => {},
		NodeKind.Identifier => {
			if ((node.data as IdentifierData).name == "this" && node.flowNode != null && !isPostSuperFlowNode(node.flowNode)) {
				addError(ctx, "'super' must be called before accessing 'this' in the constructor of a derived class", node.location.line, node.location.column);
			}
		},
		NodeKind.MemberExpr => {
			const object = (node.data as MemberExprData).object;
			if (isSuperReceiver(object) && object.flowNode != null && !isPostSuperFlowNode(object.flowNode)) {
				addError(ctx, "'super' must be called before accessing a property of 'super' in the constructor of a derived class", object.location.line, object.location.column);
				return;
			}
			forEachChild(node, (child: Node): void => { refuseThisBeforeSuper(ctx, child); });
		},
		_ => { forEachChild(node, (child: Node): void => { refuseThisBeforeSuper(ctx, child); }); },
	};
}

function checkMethodBody(ctx: CheckerContext, node: Node, sym: Symbol, classType: Type): void {
	const d = node.data as MethodDeclData;
	if (d.methodIsStatic) openStaticReceiverScope(ctx, classType.sym);
	const outer = beginReturnInference(ctx, sym.symbolType);
	_routinesInFlight.push(sym);
	node.paramSyms = checkFunctionBody(ctx, sym, d.methodParams, d.methodBody, node.paramLocations!, d.methodDefaults);
	_routinesInFlight.pop();
	settleReturnInference(ctx, sym, d.methodName, d.methodFlags, d.nameLocation, outer);
	attachAsyncGeneratorDriver(ctx, d.methodBody, sym.symbolType.typeReturn, d.methodFlags, d.nameLocation);
	settleDiscardedCalls(sym);
	settleSelfReads(ctx, sym);
	if (node.nodeType != null && node.nodeType != sym.symbolType && node.nodeType.kind == TypeKind.Function) {
		node.nodeType.typeReturn = sym.symbolType.typeReturn;
		settleParamsTypedByDefault(node.nodeType, sym.symbolType, 0);
	}
	if (d.methodIsStatic) closeScope(ctx.table);
}

function settleParamsTypedByDefault(held: Type, settled: Type, receiverSlots: int32): void {
	for (let i = 0; i < held.typeChildren.length && i + receiverSlots < settled.typeChildren.length; i += 1) {
		if (isUnresolvedType(held.typeChildren[i])) held.typeChildren[i] = settled.typeChildren[i + receiverSlots];
	}
}

function openStaticReceiverScope(ctx: CheckerContext, owner: Symbol | null): void {
	openScope(ctx.table, ScopeKind.Block);
	if (owner != null) ctx.table.current.symbols.set(getIdentId(ctx.table.identCache, "this"), owner!);
}

function openInstanceReceiverScope(ctx: CheckerContext, field: Node, classType: Type): void {
	openScope(ctx.table, ScopeKind.Block);
	const thisSym = makeSymbol("this", SymbolKind.Parameter, classType, false);
	stampOwner(ctx, thisSym);
	field.paramSyms = [thisSym];
	defineSymbol(ctx.table, thisSym);
}

function staticFieldsInitializedAfter(owner: Symbol | null, block: Node): Node[] {
	const pending: Node[] = [];
	if (owner == null) return pending;
	const decl = classDeclNodeOf(owner!);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return pending;
	let pastBlock = false;
	for (const raw of membersOf(decl)) {
		if (raw == block) {
			pastBlock = true;
			continue;
		}
		if (!pastBlock) continue;
		let member = raw;
		if (member.kind == NodeKind.DecoratedDecl) {
			const dd = member.data as DecoratedDeclData;
			if (dd.decoratedNode != null) member = dd.decoratedNode;
		}
		if (member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (pd.propIsStatic && pd.propInitializer != null) pending.push(member);
	}
	return pending;
}

function checkStaticBlockMember(ctx: CheckerContext, node: Node, owner: Symbol | null): void {
	const savedClass = ctx.staticBlockClass;
	const savedPending = ctx.staticBlockPending;
	const savedFunction = ctx.currentFunction;
	const savedInLoop = ctx.inLoop;
	const savedInSwitch = ctx.inSwitch;
	const savedBoundary = ctx.staticInitBoundary;
	ctx.staticBlockClass = owner;
	ctx.staticInitBoundary = ctx.table.current;
	ctx.staticBlockPending = staticFieldsInitializedAfter(owner, node);
	ctx.currentFunction = null;
	ctx.inLoop = false;
	ctx.inSwitch = false;
	openStaticReceiverScope(ctx, owner);
	checkBlock(ctx, node);
	closeScope(ctx.table);
	ctx.staticBlockClass = savedClass;
	ctx.staticBlockPending = savedPending;
	ctx.currentFunction = savedFunction;
	ctx.inLoop = savedInLoop;
	ctx.inSwitch = savedInSwitch;
	ctx.staticInitBoundary = savedBoundary;
}

function checkExportDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as ExportDeclData;
	if (d.exportedDecl.kind == NodeKind.VariableDecl) {
		checkVariableDecl(ctx, d.exportedDecl);
		return;
	}
	checkStmt(ctx, d.exportedDecl);
}

function refuseVoidCondition(ctx: CheckerContext, cond: Node): void {
	if (cond == null as unknown as Node) return;
	refuseFunctionTruthiness(ctx, cond);
	const t = cond.nodeType;
	if (t != null && t.kind == TypeKind.Void) {
		addError(ctx, "an expression of type 'void' cannot be tested for truthiness",
			cond.location.line, cond.location.column);
	}
}

function checkIfStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as IfStmtData;
	checkExpr(ctx, d.condition, null);
	refuseVoidCondition(ctx, d.condition);

	// Ref parity: trackIf — count table + exhaustiveness for init/affine trackers.
	// Phase 4: narrowing flows through the flow graph — no fact stack needed.
	const oldState = saveInitState(ctx.initTracker);
	const oldAffine = saveConsumeState(ctx.affineTracker);
	const branchInits: string[][] = [];
	const branchBreaks: BreakState[] = [];
	const branchConsumes: string[][] = [];

	checkStmt(ctx, d.consequent);
	branchInits.push(collectNewInits(ctx.initTracker, oldState));
	branchConsumes.push(collectNewConsumes(ctx.affineTracker, oldAffine));
	branchBreaks.push(breaksBlock(d.consequent));

	// Track alternate (if present)
	const hasElse = d.alternate != null && d.alternate.kind != NodeKind.NullLiteral;
	if (hasElse) {
		restoreInitState(ctx.initTracker, oldState);
		restoreConsumeState(ctx.affineTracker, oldAffine);
		checkStmt(ctx, d.alternate);
		branchInits.push(collectNewInits(ctx.initTracker, oldState));
		branchConsumes.push(collectNewConsumes(ctx.affineTracker, oldAffine));
		branchBreaks.push(breaksBlock(d.alternate));
	}

	// Ref parity: merge with exhaustiveness check (init + affine trackers)
	mergeInitBranches(ctx.initTracker, oldState, branchInits, branchBreaks, hasElse);
	mergeConsumeBranches(ctx.affineTracker, oldAffine, branchConsumes, branchBreaks, hasElse);
}

// ===== Loop Statements =====

function checkWhileStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as WhileStmtData;
	ctx.condEvalDepth = ctx.condEvalDepth + 1;
	checkExpr(ctx, d.whileCondition, null);
	ctx.condEvalDepth = ctx.condEvalDepth - 1;
	refuseVoidCondition(ctx, d.whileCondition);
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock + 1;
	// PARALOCK Phase 1: snapshot affine state + outer affine Promise keys before the body
	const affineSnap = saveConsumeState(ctx.affineTracker);
	const outerSpawnKeys = collectVisibleSpawnKeys(ctx.table.current);
	const marks = computedGotoMarks(d.whileBody);
	for (const m of marks) ctx.computedGotoMarks.push(m);
	// Ref parity: while(true) propagates, others conservative
	if (isAlwaysTrue(d.whileCondition)) {
		const saved = enterLoopScope(ctx);
		checkStmt(ctx, d.whileBody);
		exitLoopScope(ctx, saved);
	} else {
		const oldState = saveInitState(ctx.initTracker);
		const saved = enterLoopScope(ctx);
		checkStmt(ctx, d.whileBody);
		exitLoopScope(ctx, saved);
		restoreInitState(ctx.initTracker, oldState);
	}
	if (marks.length > 0) refuseComputedGotoMisuse(ctx, node, marks[0]);
	// PARALOCK Phase 1: detect outer-handle consumption (reuse on iteration N+1)
	detectLoopReuse(ctx, outerSpawnKeys, affineSnap, node.location.line, node.location.column);
	detectSequentialAwaitSpawn(ctx, d.whileBody);
	leaveLoopConsumeScope(ctx, affineSnap, node, d.whileBody);
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock - 1;
}

function checkForStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as ForStmtData;
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock + 1;
	// PARALOCK Phase 1: snapshot before entering loop scope
	const affineSnap = saveConsumeState(ctx.affineTracker);
	const outerSpawnKeys = collectVisibleSpawnKeys(ctx.table.current);
	const saved = enterLoopScope(ctx);
	const prevForStmtPos = ctx.stmtPosExpr;
	ctx.stmtPosExpr = d.forInit;
	if (d.forInit != null) checkStmt(ctx, d.forInit);
	ctx.stmtPosExpr = prevForStmtPos;
	ctx.condEvalDepth = ctx.condEvalDepth + 1;
	checkExpr(ctx, d.forCondition, null);
	refuseVoidCondition(ctx, d.forCondition);
	// Ref parity: for loops — conservative, loop may not execute
	const oldState = saveInitState(ctx.initTracker);
	ctx.stmtPosExpr = d.forUpdate;
	checkExpr(ctx, d.forUpdate, null);
	ctx.stmtPosExpr = prevForStmtPos;
	ctx.condEvalDepth = ctx.condEvalDepth - 1;
	checkStmt(ctx, d.forBody);
	exitLoopScope(ctx, saved);
	restoreInitState(ctx.initTracker, oldState);
	detectLoopReuse(ctx, outerSpawnKeys, affineSnap, node.location.line, node.location.column);
	detectSequentialAwaitSpawn(ctx, d.forBody);
	leaveLoopConsumeScope(ctx, affineSnap, node, d.forBody);
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock - 1;
}

interface Iteration {
	source: Node;
	elem: Type;
}

// Implicit iterator: for non-array/string types, resolve .toItems() during checking.
// The checker creates and type-checks the call — generic instantiation happens naturally.
// (Reference: semFor → implicitIterator("items", collection) → semExpr)
function resolveIteration(ctx: CheckerContext, source: Node, pairs: boolean): Iteration {
	let elemType = iterableElemType(source.nodeType);
	if (isUnresolvedType(elemType) && valueOfInPlace(ctx, source, ReadNeed.Items)) {
		elemType = iterableElemType(source.nodeType);
	}
	if (isUnresolvedType(elemType) && source.nodeType != null
			&& !isUnresolvedType(source.nodeType)
			&& source.nodeType.kind != TypeKind.Error) {
		const loc = source.location;
		const memberNode = createNodeAt(NodeKind.MemberExpr,
			{ object: source, property: pairs && offersProtocol(ctx, source.nodeType, "toPairs") ? "toPairs" : "toItems", isOptional: false }, loc);
		const toItemsCall = createNodeAt(NodeKind.CallExpr,
			{ callee: memberNode, arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
		checkExpr(ctx, toItemsCall, null);
		if (toItemsCall.nodeType != null && toItemsCall.nodeType.kind != TypeKind.Error) {
			const resolved = iterableElemType(toItemsCall.nodeType);
			if (!isUnresolvedType(resolved)) return { source: toItemsCall, elem: resolved };
			addError(ctx, `'${(memberNode.data as MemberExprData).property}' of '${typeDisplayName(source.nodeType)}' returns '${typeDisplayName(toItemsCall.nodeType)}', which is not an iterator: a for-of, spread or destructuring source must offer an Iterator<T>`,
				loc.line, loc.column);
			return { source, elem: errorType() };
		}
	}
	return { source, elem: elemType };
}

function awaitedElement(elem: Type): Type {
	const inner = awaitedType(elem);
	return inner != null ? inner : elem;
}

// `for await`: an async iterator (or a source whose toItemsAsync returns one) yields what its next()
// resolves; any other iterable yields each element awaited, as the reference's async-from-sync step does.
function resolveAwaitIteration(ctx: CheckerContext, source: Node): Iteration {
	const own = asyncIteratorYield(source.nodeType);
	if (own != null) return { source, elem: own };
	if (source.nodeType != null && !isUnresolvedType(source.nodeType) && source.nodeType.kind != TypeKind.Error && offersProtocol(ctx, source.nodeType, "toItemsAsync")) {
		const loc = source.location;
		const memberNode = createNodeAt(NodeKind.MemberExpr, { object: source, property: "toItemsAsync", isOptional: false }, loc);
		const call = createNodeAt(NodeKind.CallExpr, { callee: memberNode, arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
		checkExpr(ctx, call, null);
		if (call.nodeType == null || call.nodeType.kind == TypeKind.Error) return { source, elem: errorType() };
		const resolved = asyncIteratorYield(call.nodeType);
		if (resolved != null) return { source: call, elem: resolved };
		addError(ctx, `'toItemsAsync' of '${typeDisplayName(source.nodeType)}' returns '${typeDisplayName(call.nodeType)}', which is not an async iterator: a for-await source must offer an AsyncIterator<T>`, loc.line, loc.column);
		return { source, elem: errorType() };
	}
	const sync = resolveIteration(ctx, source, false);
	return { source: sync.source, elem: isUnresolvedType(sync.elem) ? sync.elem : awaitedElement(sync.elem) };
}

function checkForOfStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as ForOfStmtData;
	checkExpr(ctx, d.forOfIterable, null);
	d.forOfIterable = widenArrayBrand(d.forOfIterable);
	const typedElement = typedArrayElement(d.forOfIterable.nodeType);
	if (typedElement != null) d.forOfIterable = wrapInConv(d.forOfIterable, createSpan(typedElement));
	if (iterateThroughProxy(ctx, node)) return;
	const pairs = d.forOfPattern != null && d.forOfPattern.kind == NodeKind.ArrayPattern;
	const iteration = d.forOfAwait ? resolveAwaitIteration(ctx, d.forOfIterable) : resolveIteration(ctx, d.forOfIterable, pairs);
	d.forOfIterable = iteration.source;
	let elemType = iteration.elem;
	// Ref parity: for loops — conservative, loop may not execute
	const oldInitState = saveInitState(ctx.initTracker);
	// PARALOCK Phase 1: snapshot before entering loop scope
	const affineSnap = saveConsumeState(ctx.affineTracker);
	const outerSpawnKeys = collectVisibleSpawnKeys(ctx.table.current);
	const saved = enterLoopScope(ctx);
	if (d.forOfIterable != null && d.forOfIterable.nodeType != null && isReadonlyView(d.forOfIterable.nodeType)) {
		elemType = propagateReadonlyView(elemType);
	}
	if (d.forOfPattern != null) {
		if (d.forOfPattern.kind == NodeKind.ArrayPattern && !destructuresByPosition(elemType)) {
			addError(ctx, `an array pattern needs each element to be a tuple or an array, and this for-of yields '${typeDisplayName(elemType)}'`,
				d.forOfPattern.location.line, d.forOfPattern.location.column);
		}
		// Destructured for-of: define symbols for each pattern element
		defineForOfPatternBindings(ctx, d.forOfPattern, elemType, d.forOfIsConst, null);
	} else {
		const forSym = declSymbol(ctx, node, d.forOfBinding, SymbolKind.Variable, elemType, !d.forOfIsConst);
		setFlag(forSym, SymbolFlag.ForVar);
		defineSymbol(ctx.table, forSym);
		node.resolvedSym = forSym;
		// Loop binding is always initialized (iterator provides the value)
		markInitialized(ctx.initTracker, d.forOfBinding);
		sgRecordSym(ctx, d.bindingLocation.line, d.bindingLocation.column, d.bindingLocation.column + d.forOfBinding.length, forSym, elemType, SymbolKind.Variable, d.forOfBinding, "", true);
	}
	checkStmt(ctx, d.forOfBody);
	exitLoopScope(ctx, saved);
	restoreInitState(ctx.initTracker, oldInitState);
	detectLoopReuse(ctx, outerSpawnKeys, affineSnap, node.location.line, node.location.column);
	detectSequentialAwaitSpawn(ctx, d.forOfBody);
	leaveLoopConsumeScope(ctx, affineSnap, node, d.forOfBody);
}

function destructuresByPosition(t: Type): boolean {
	if (isUnresolvedType(t) || t.kind == TypeKind.Error) return true;
	const held = peelTransparentInstance(withoutReadonlyView(t));
	const base = held.kind == TypeKind.Ref && held.typeReturn != null ? held.typeReturn : held;
	return base.kind == TypeKind.Tuple || base.kind == TypeKind.Array || base.kind == TypeKind.SizedArray || base.kind == TypeKind.Span || destrIterates(base);
}

function definePatternBinding(ctx: CheckerContext, sym: Symbol, named: Node, declaring: Node | null): void {
	if (declaring == null) {
		setFlag(sym, SymbolFlag.ForVar);
	} else {
		sym.declNode = declaring;
		if (ctx.table.current.scopeKind == ScopeKind.Module || ctx.table.current.scopeKind == ScopeKind.Global) {
			setFlag(sym, SymbolFlag.Global);
			stampOwner(ctx, sym);
			sym.disamb = nextDisamb(ctx, ctx.modulePath, sym.name);
		}
	}
	defineSymbol(ctx.table, sym);
	sgRecordSym(ctx, named.location.line, named.location.column, named.location.column + sym.name.length, sym, sym.symbolType, SymbolKind.Variable, sym.name, "", true);
}

function isNestedPattern(n: Node): boolean {
	return n.kind == NodeKind.ArrayPattern || n.kind == NodeKind.ObjectPattern;
}

function defineNestedPatternBindings(ctx: CheckerContext, pattern: Node, elemType: Type, isConst: boolean, declaring: Node | null): void {
	if (pattern.kind == NodeKind.ArrayPattern && !destructuresByPosition(elemType)) {
		addError(ctx, `an array pattern needs a tuple or an array, and this element is '${typeDisplayName(elemType)}'`, pattern.location.line, pattern.location.column);
	}
	pattern.nodeType = elemType;
	defineForOfPatternBindings(ctx, pattern, elemType, isConst, declaring);
}

function defineForOfPatternBindings(ctx: CheckerContext, pattern: Node, iterType: Type, isConst: boolean, declaring: Node | null): void {
	if (pattern.kind == NodeKind.ArrayPattern) {
		const apd = pattern.data as ArrayPatternData;
		let i = 0;
		while (i < apd.patternElements.length) {
			const elem = apd.patternElements[i];
			if (elem.kind == NodeKind.Identifier) {
				const id = elem.data as IdentifierData;
				if (id.name == "_") {
					const skipped = destrPositionalElemType(iterType, i);
					if (skipped != null) elem.nodeType = skipped;
				} else {
					const derived = destrPositionalElemType(iterType, i);
					const hasDefault = i < apd.patternDefaults.length && apd.patternDefaults[i] != null;
					const bound = hasDefault ? destrDefaultedType(derived) : derived;
					if (hasDefault) apd.patternDefaults[i] = checkedPatternDefault(ctx, apd.patternDefaults[i], bound);
					if (bound != null) elem.nodeType = bound;
					const elemSym = declSymbol(ctx, elem, id.name, SymbolKind.Variable, bound != null ? bound : inferredType(), !isConst);
					definePatternBinding(ctx, elemSym, elem, declaring);
					elem.resolvedSym = elemSym;
					markInitialized(ctx.initTracker, id.name);
				}
			} else if (isNestedPattern(elem)) {
				const derived = destrPositionalElemType(iterType, i);
				defineNestedPatternBindings(ctx, elem, derived != null ? derived : inferredType(), isConst, declaring);
			} else if (elem.kind == NodeKind.SpreadExpr) {
				if (i != apd.patternElements.length - 1) addError(ctx, REST_NOT_LAST, elem.location.line, elem.location.column);
				const inner = (elem.data as SpreadExprData).spreadArg;
				if (inner.kind == NodeKind.Identifier) {
					const id = inner.data as IdentifierData;
					const derived = destrRestElemType(iterType);
					if (derived != null) inner.nodeType = derived;
					if (id.name != "_") {
						if (derived == null && iterType != null && iterType.kind != TypeKind.Inferred && iterType.kind != TypeKind.Error && iterType.kind != TypeKind.None) {
							addError(ctx, `rest element '${id.name}' requires an array source`, elem.location.line, elem.location.column);
						}
						const restSym = declSymbol(ctx, inner, id.name, SymbolKind.Variable, derived != null ? derived : inferredType(), !isConst);
						definePatternBinding(ctx, restSym, inner, declaring);
						inner.resolvedSym = restSym;
						markInitialized(ctx.initTracker, id.name);
					}
				}
			}
			i += 1;
		}
	} else if (pattern.kind == NodeKind.ObjectPattern) {
		const opd = pattern.data as ObjectPatternData;
		const takenKeys: string[] = [];
		for (const prop of opd.patternProps) {
			if (prop.kind == NodeKind.ObjectPatternProp) takenKeys.push((prop.data as ObjectPatternPropData).propKey);
		}
		const sourceStruct = destructuredStruct(iterType);
		const sourceOwner = declaringSymOf(iterType);
		refuseActorAsObject(ctx, sourceOwner, "destructure", pattern.location.line, pattern.location.column);
		for (const prop of opd.patternProps) {
			if (sourceStruct == null) break;
			if (prop.kind == NodeKind.ObjectPatternProp) {
				refusePrivateField(ctx, sourceOwner, (prop.data as ObjectPatternPropData).propKey, prop.location.line, prop.location.column);
			} else if (prop.kind == NodeKind.SpreadExpr && sourceStruct.typeNames != null) {
				const rest: string[] = [];
				for (const n of sourceStruct.typeNames) { if (takenKeys.indexOf(n) < 0) rest.push(n); }
				const hidden = hiddenPrivateField(ctx, sourceOwner, rest);
				if (hidden != "") refusePrivateField(ctx, sourceOwner, hidden, prop.location.line, prop.location.column);
			}
		}
		for (let pi = 0; pi < opd.patternProps.length; pi += 1) {
			const prop = opd.patternProps[pi];
			if (prop.kind == NodeKind.SpreadExpr) {
				if (pi != opd.patternProps.length - 1) addError(ctx, REST_NOT_LAST, prop.location.line, prop.location.column);
				const inner = (prop.data as SpreadExprData).spreadArg;
				if (inner.kind == NodeKind.Identifier) {
					const restId = inner.data as IdentifierData;
					const restType = destrObjectRestType(iterType, takenKeys);
					if (restType != null) inner.nodeType = restType;
					if (restId.name != "_") {
						if (restType == null && iterType != null && iterType.kind != TypeKind.Inferred && iterType.kind != TypeKind.Error && iterType.kind != TypeKind.None) {
							addError(ctx, `object rest '${restId.name}' requires a source with remaining named fields`, prop.location.line, prop.location.column);
						}
						const objRestSym = declSymbol(ctx, inner, restId.name, SymbolKind.Variable, restType != null ? restType : inferredType(), !isConst);
						definePatternBinding(ctx, objRestSym, inner, declaring);
						inner.resolvedSym = objRestSym;
						markInitialized(ctx.initTracker, restId.name);
					}
				}
				continue;
			}
			if (prop.kind != NodeKind.ObjectPatternProp) continue;
			const p = prop.data as ObjectPatternPropData;
			if (p.propAlias.kind == NodeKind.Identifier || isNestedPattern(p.propAlias)) {
				const derivedField = destrNamedFieldType(iterType, p.propKey) ?? engineNodeVirtualKeyType(peelToStructOrUnion(iterType) ?? iterType, p.propKey) ?? methodValueBinding(ctx, prop, iterType, sourceOwner, declaring);
				if (derivedField == null) {
					const settled = iterType != null && !isUnresolvedType(iterType) && iterType.kind != TypeKind.Unknown && !hasGenericParams(iterType);
					if (sourceStruct != null) {
						if (destructuredFieldIsMissing(ctx, iterType, sourceStruct, p.propKey)) {
							addError(ctx, `Property '${p.propKey}' does not exist on type '${typeDisplayName(iterType)}'`, prop.location.line, prop.location.column);
						} else if (settled && sourceStruct.typeNames.indexOf(p.propKey) < 0) {
							addError(ctx, `cannot destructure '${p.propKey}' from '${typeDisplayName(iterType)}': it is an accessor, extension or dynamic member, and destructuring reads stored fields only`, prop.location.line, prop.location.column);
						}
					} else if (settled) {
						const unresolved = isUnresolvedType(getProperty(iterType, p.propKey));
						const builtinLength = p.propKey == "length" && iterType != null && carriesLength(unwrapRef(iterType));
						addError(ctx, unresolved && !builtinLength
							? `Property '${p.propKey}' does not exist on type '${typeDisplayName(iterType)}'`
							: `cannot destructure '${p.propKey}' from '${typeDisplayName(iterType)}': read it as a member, destructuring lowers stored fields of one struct only`, prop.location.line, prop.location.column);
					}
				}
				const derived = isReadonlyView(iterType) ? propagateReadonlyView(derivedField) : derivedField;
				if (isNestedPattern(p.propAlias)) {
					defineNestedPatternBindings(ctx, p.propAlias, derived != null ? derived : inferredType(), isConst, declaring);
					continue;
				}
				const id = p.propAlias.data as IdentifierData;
				const bound = p.propDefault != null ? destrDefaultedType(derived) : derived;
				if (p.propDefault != null) p.propDefault = checkedPatternDefault(ctx, p.propDefault, bound);
				if (bound != null) p.propAlias.nodeType = bound;
				const aliasSym = declSymbol(ctx, p.propAlias, id.name, SymbolKind.Variable, bound != null ? bound : inferredType(), !isConst);
				definePatternBinding(ctx, aliasSym, p.propAlias, declaring);
				p.propAlias.resolvedSym = aliasSym;
				markInitialized(ctx.initTracker, id.name);
			}
		}
	}
}

function checkedPatternDefault(ctx: CheckerContext, def: Node, bound: Type | null): Node {
	checkExpr(ctx, def, bound);
	return def.nodeType != null ? fitNode(ctx, def, bound, def.nodeType) : def;
}

function destructuredFieldIsMissing(ctx: CheckerContext, source: Type | null, sourceStruct: Type | null, key: string): boolean {
	if (source == null || sourceStruct == null || sourceStruct.typeNames == null || sourceStruct.typeNames.indexOf(key) >= 0) return false;
	if (hasAccessor(ctx, source, "get_" + key)) return false;
	if (ctx.extensionRegistry == null) return true;
	if (filterExtsByReceiverType(findAllExtensionsByName(ctx.extensionRegistry, key), source).length > 0) return false;
	for (const e of findAllExtensionsByName(ctx.extensionRegistry, "getDynamicField")) {
		if (extDeclaresReceiver(e, source)) return false;
	}
	return true;
}

// A pattern key naming a method reads it as `source.key` does: the member read answers the
// method and the closure type, and the prop keeps both for the lowering to rebuild the read.
function methodValueBinding(ctx: CheckerContext, prop: Node, source: Type | null, owner: Symbol | null, declaring: Node | null): Type | null {
	if (owner == null || source == null) return null;
	const key = (prop.data as ObjectPatternPropData).propKey;
	if (dispatchMethodOf(ctx.dispatchRegistry, owner, key) == null) return null;
	if (declaring == null) {
		addError(ctx, "destructuring the method '" + key + "' in a 'for...of' pattern is not supported yet; bind the element and read '" + key + "' from it", prop.location.line, prop.location.column);
		return null;
	}
	const object = createNodeAt(NodeKind.Identifier, { name: "$destr" }, prop.location);
	object.nodeType = source;
	object.flags = object.flags.incl(NodeFlag.Sem);
	const probe = createNodeAt(NodeKind.MemberExpr, { object, property: key, isOptional: false }, prop.location);
	checkExpr(ctx, probe, null);
	if (probe.kind != NodeKind.HiddenStdConv) throw new Error("internal: destructured method '" + key + "' was not read as a method value");
	const conv = probe.data as HiddenStdConvData;
	prop.resolvedSym = conv.convExpr.resolvedSym;
	prop.nodeType = conv.convType;
	return conv.convType;
}

function destructuredStruct(t: Type | null): Type | null {
	const s = peelToStructOrUnion(t);
	return s != null && s.kind == TypeKind.Struct ? s : null;
}

function checkForInStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as ForInStmtData;
	addError(ctx, "'for...in' is not supported: no backend lowers it; iterate a collection with 'for...of'", node.location.line, node.location.column);
	checkExpr(ctx, d.forInObject, null);
	const oldInitState = saveInitState(ctx.initTracker);
	const affineSnap = saveConsumeState(ctx.affineTracker);
	const outerSpawnKeys = collectVisibleSpawnKeys(ctx.table.current);
	const saved = enterLoopScope(ctx);
	const forInSym = declSymbol(ctx, node, d.forInBinding, SymbolKind.Variable, inferredType(), !d.forInIsConst);
	setFlag(forInSym, SymbolFlag.ForVar);
	defineSymbol(ctx.table, forInSym);
	markInitialized(ctx.initTracker, d.forInBinding);
	checkStmt(ctx, d.forInBody);
	exitLoopScope(ctx, saved);
	restoreInitState(ctx.initTracker, oldInitState);
	detectLoopReuse(ctx, outerSpawnKeys, affineSnap, node.location.line, node.location.column);
	detectSequentialAwaitSpawn(ctx, d.forInBody);
	leaveLoopConsumeScope(ctx, affineSnap, node, d.forInBody);
}

function checkDoWhileStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as DoWhileStmtData;
	// Ref parity: do-while body always executes once — propagate inits (no conservative restore)
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock + 1;
	// PARALOCK Phase 1: even though do-while runs at least once, iteration 2 would still
	// reuse any outer handle consumed in iteration 1 — so the same check applies.
	const affineSnap = saveConsumeState(ctx.affineTracker);
	const outerSpawnKeys = collectVisibleSpawnKeys(ctx.table.current);
	const saved = enterLoopScope(ctx);
	checkStmt(ctx, d.doBody);
	exitLoopScope(ctx, saved);
	detectLoopReuse(ctx, outerSpawnKeys, affineSnap, node.location.line, node.location.column);
	detectSequentialAwaitSpawn(ctx, d.doBody);
	leaveLoopConsumeScope(ctx, affineSnap, node, d.doBody);
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock - 1;
	ctx.condEvalDepth = ctx.condEvalDepth + 1;
	checkExpr(ctx, d.doCondition, null);
	refuseVoidCondition(ctx, d.doCondition);
	ctx.condEvalDepth = ctx.condEvalDepth - 1;
}

// Splices whatever an expression-position macro hoisted in ahead of the statement
// at `at`, and reports how many landed so the caller can step over them.
//
// `from` is this statement list's own high-water mark, taken before it walked
// anything. Entries below it belong to an enclosing list whose statement is
// still mid-check: checking a macro's VALUE descends into any block nested in
// it (an arrow argument's body) before control returns to the list holding the
// call site, so a drain that took the whole queue would move the prefix inside
// the very expression it must precede — the slot then initialises too late to
// be read. Ownership is fixed when the entry is queued, not when it is taken.
function drainHoisted(ctx: CheckerContext, stmts: Node[], at: int32, from: int32): int32 {
	const n = ctx.pendingHoisted.length - from;
	const trailing = ctx.pendingTrailing.length;
	if (n <= 0 && trailing == 0) return 0;
	const rebuilt: Node[] = [];
	let inserted = false;
	let i = 0;
	while (i < stmts.length) {
		if (i == at) {
			for (let h = from; h < ctx.pendingHoisted.length; h = h + 1) rebuilt.push(ctx.pendingHoisted[h]);
			rebuilt.push(stmts[i]);
			for (const t of ctx.pendingTrailing) rebuilt.push(t);
			inserted = true;
		} else {
			rebuilt.push(stmts[i]);
		}
		i = i + 1;
	}
	if (!inserted) {
		for (let h = from; h < ctx.pendingHoisted.length; h = h + 1) rebuilt.push(ctx.pendingHoisted[h]);
		for (const t of ctx.pendingTrailing) rebuilt.push(t);
	}
	ctx.pendingHoisted.shrink(from);
	ctx.pendingTrailing.length = 0;
	stmts.length = 0;
	for (const s of rebuilt) stmts.push(s);
	return n + trailing;
}

function pickDeferredWhen(ctx: CheckerContext, node: Node): Node[] | null {
	let at: Node | null = node;
	while (at != null && at.kind == NodeKind.IfStmt && at.flags.has(NodeFlag.WhenDeferred)) {
		const d = at.data as IfStmtData;
		checkExpr(ctx, d.condition, booleanType());
		const value = whenConditionValue(ctx, d.condition);
		if (value < 0) return null;
		if (value == 1) return (d.consequent.data as BlockStmtData).statements;
		at = d.alternate;
	}
	if (at == null) return [];
	return (at.data as BlockStmtData).statements;
}

function whenConditionValue(ctx: CheckerContext, cond: Node): int32 {
	return match (cond.kind) {
		NodeKind.BooleanLiteral => (cond.data as BooleanLiteralData).boolValue ? 1 : 0,
		NodeKind.UnaryExpr => {
			const v = whenConditionValue(ctx, (cond.data as UnaryExprData).operand);
			return v < 0 ? v : 1 - v;
		},
		NodeKind.BinaryExpr => {
			const b = cond.data as BinaryExprData;
			const l = whenConditionValue(ctx, b.left);
			const r = whenConditionValue(ctx, b.right);
			if (l < 0 || r < 0) return -1;
			return b.operator == "&&" ? l * r : (l + r > 0 ? 1 : 0);
		},
		NodeKind.CallExpr when (typeTraitOf(cond) != null) => -1,
		_ => refuseWhenCondition(ctx, cond),
	};
}

function refuseWhenCondition(ctx: CheckerContext, cond: Node): int32 {
	if (cond.nodeType != null && cond.nodeType.kind == TypeKind.Error) return 0;
	addError(ctx, "a 'when' condition is decided while compiling: it reads build flags and type traits such as isPlainData<T>(), not other calls", cond.location.line, cond.location.column);
	return 0;
}

function spliceStatementsAt(stmts: Node[], at: int32, picked: Node[]): void {
	const rebuilt: Node[] = [];
	for (let k = 0; k < stmts.length; k += 1) {
		if (k != at) {
			rebuilt.push(stmts[k]);
			continue;
		}
		for (const p of picked) rebuilt.push(p);
	}
	stmts.length = 0;
	for (const r of rebuilt) stmts.push(r);
}

interface BlockPosition {
	stmts: Node[];
	at: int32;
	scope: Cursor<Scope>;
}

let _blocksInFlight: BlockPosition[] = [];
let _forwardLocals: HashSet<Symbol> = new HashSet<Symbol>();

function isLocalFunctionStmt(node: Node): boolean {
	if (node.kind != NodeKind.FunctionDecl || node.flags.has(NodeFlag.Converter) || node.flags.has(NodeFlag.WhenDeferred)) return false;
	return !routineFlagSet((node.data as FunctionDeclData).fnFlags).has(RoutineFlag.Extern) && !declaresLifecycleHook(node);
}

function forwardDeclareLocalRun(ctx: CheckerContext, stmts: Node[], from: int32): void {
	let end = from;
	while (end < stmts.length && isLocalFunctionStmt(stmts[end])) {
		if (!isGenericFn((stmts[end].data as FunctionDeclData).fnFlags)) rewriteNestedFunctionDecl(ctx, stmts[end]);
		end += 1;
	}
	for (let i = from; i < end; i += 1) forwardDeclareLocal(ctx, stmts[i]);
}

function forwardDeclareLocal(ctx: CheckerContext, node: Node): void {
	if (node.kind != NodeKind.VariableDecl) return;
	const d = node.data as VariableDeclData;
	if (d.initializer == null || d.initializer.kind != NodeKind.FunctionExpr || lookupLocal(ctx.table, d.declName) != null) return;
	const fd = d.initializer.data as FunctionExprData;
	const paramTypes: Type[] = [];
	const mark = ctx.errors.length;
	for (let i = 0; i < fd.funcExprParamTypes.length; i += 1) {
		if (fd.funcExprParamTypes[i] == "") { ctx.errors.shrink(mark); return; }
		paramTypes.push(annotatedType(fd.funcExprParamTypes[i], operandAt(d.initializer.typeExprs, i), ctx, 0, 0));
	}
	// The function expression's own check resolves each parameter annotation again and reports it at its place.
	ctx.errors.shrink(mark);
	const declared = d.declType != "" ? annotatedType(d.declType, node.typeExpr, ctx, 0, 0) : null;
	const sym = declSymbol(ctx, node, d.declName, SymbolKind.Variable, declared != null ? declared : createClosureType(paramTypes, fd.funcExprParams, inferredType()), false);
	sym.declNode = node;
	defineOrError(ctx, sym, node);
	_forwardLocals.add(sym);
}

function undefinedVariableMessage(ctx: CheckerContext, name: string): string {
	if (name == "this" && insideObjectLiteralFunction()) return "'this' in a function inside an object literal is not supported: write an arrow function or a class";
	const undefinedName = "Undefined variable '" + name + "'";
	for (let b = _blocksInFlight.length - 1; b >= 0; b -= 1) {
		const pos = _blocksInFlight[b];
		for (let i = pos.at; i < pos.stmts.length; i += 1) {
			const s = pos.stmts[i];
			if (i > pos.at && s.kind == NodeKind.FunctionDecl && (s.data as FunctionDeclData).fnName == name) {
				return undefinedName + ": '" + name + "' is declared later in this block, after a statement that runs first; a local function declaration is visible only from the run of function declarations it belongs to, so move '" + name + "' up next to them";
			}
			if (s.kind != NodeKind.VariableDecl || (s.data as VariableDeclData).declName != name) continue;
			const d = s.data as VariableDeclData;
			const blockScoped = d.declKind != DeclKind.Var && (d.initializer == null || d.initializer.kind != NodeKind.FunctionExpr);
			if (blockScoped && !readIsDeferred(ctx, pos.scope)) return usedBeforeDeclaration(name);
			if (i == pos.at) return undefinedName;
			return undefinedName + ": '" + name + "' is declared later in this block, and a const or let is not visible before its declaration; declare it first, or write the functions as adjacent function declarations";
		}
	}
	return undefinedName;
}

function checkBlock(ctx: CheckerContext, node: Node): void {
	const d = node.data as BlockStmtData;
	openScope(ctx.table, ScopeKind.Block);
	// Phase 4: guard-clause narrowing (`if (x === null) return; x.foo`) flows
	// automatically through the binder's post-if BranchLabel. The flow graph
	// sees the FalseCondition edge for the fall-through path and narrows
	// subsequent references via getFlowTypeOfReference.
	const hoistMark = ctx.pendingHoisted.length;
	let i = 0;
	while (i < d.statements.length) {
		if (isCancelled(ctx.cancelCtx, ctx.cancelVersion)) { break; }
		if (d.statements[i].flags.has(NodeFlag.WhenDeferred)) {
			const picked = pickDeferredWhen(ctx, d.statements[i]);
			if (picked == null) {
				i = i + 1;
			} else {
				spliceStatementsAt(d.statements, i, picked);
			}
			continue;
		}
		if (ctx.currentFunction != null && isLocalFunctionStmt(d.statements[i])) forwardDeclareLocalRun(ctx, d.statements, i);
		_blocksInFlight.push({ stmts: d.statements, at: i, scope: ctx.table.current });
		const _cs0 = _slowTrace ? performance.now() : 0;
		checkStmt(ctx, d.statements[i]);
		const _cs1 = _slowTrace ? performance.now() : 0;
		_blocksInFlight.pop();
		if (_slowTrace && _cs1 - _cs0 > 100) {
			console.log(`        SLOWSTMT ${ctx.modulePath}:${d.statements[i].location.line} ${_cs1 - _cs0}ms kind=${d.statements[i].kind}`);
		}
		i = i + drainHoisted(ctx, d.statements, i, hoistMark) + 1;
	}
	placeLocalInstances(ctx, d.statements);
	// PARALOCK Phase 1: verify every affine Promise declared in this block was consumed
	checkAffineConsumption(ctx, ctx.table.current, ctx.affineTracker);
	closeScope(ctx.table);
}

function placeLocalInstances(ctx: CheckerContext, stmts: Node[]): void {
	for (let i = stmts.length - 1; i >= 0; i -= 1) {
		const s = stmts[i];
		if (s.kind != NodeKind.FunctionDecl || s.resolvedSym == null) continue;
		const instances = takeLocalInstances(instantiationOf(ctx), s.resolvedSym);
		if (instances != null) spliceStatementsAt(stmts, i, instances);
	}
}

function checkLocalInstance(ctx: CheckerContext, node: Node, declared: (sym: Symbol) => void): Symbol | null {
	rewriteNestedFunctionDecl(ctx, node);
	forwardDeclareLocal(ctx, node);
	const name = (node.data as VariableDeclData).declName;
	const early = lookupLocal(ctx.table, name);
	if (early != null) declared(early);
	checkVariableDecl(ctx, node);
	const sym = early ?? lookupLocal(ctx.table, name);
	if (early == null && sym != null) declared(sym);
	return sym;
}

function checkReturnStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as ReturnStmtData;
	if (ctx.ctorExits != null) ctx.ctorExits.push(collectNewInits(ctx.initTracker, 0));
	if (ctx.currentFunction == null && !isEngineCheckMode()) {
		addError(ctx, "return outside of function", node.location.line, node.location.column);
	}
	if (checkGeneratorReturn(ctx, node)) return;
	if (d.argument == null) {
		checkBareReturn(ctx, node);
		return;
	}

	// `return null`: validate assignability with retType=Null FIRST, then stamp
	// d.argument.nodeType with the declared return type for codegen. The fast-path
	// here used to stamp-and-return, skipping the isAssignable check — that
	// allowed `function f(): Foo { return null; }` to silently compile even when
	// `Foo` is non-nullable. Order matters: stamp BEFORE check would compare
	// the expected type against itself (trivially passes); check BEFORE stamp
	// compares Null against expected, which is the real safety question.
	if (d.argument.kind == NodeKind.NullLiteral) {
		const fnType = ctx.currentFunction != null ? ctx.currentFunction.symbolType : null;
		const declaredReturn = fnType == null ? null : fnType.kind == TypeKind.Function ? fnType.typeReturn : isUnresolvedType(fnType) ? fnType : null;
		const declared = declaredReturn != null && !isUnresolvedType(declaredReturn) && returnsFromAsyncBody(ctx) ? asyncBodyType(declaredReturn) : declaredReturn;
		if (declared != null) {
			d.argument.nodeType = nullType();
			if (isUnresolvedType(declared)) {
				if (ctx.inferredReturn != null) {
					if (ctx.inferredReturn.kind == TypeKind.Inferred) {
						ctx.inferredReturn = nullType();
					} else if (ctx.inferredReturn.kind != TypeKind.Null) {
						const joinedRet = joinBranchTypes([ctx.inferredReturn, nullType()]);
						if (!isUnresolvedType(joinedRet)) ctx.inferredReturn = joinedRet;
					}
					ctx.inferredReturnStmts.push(node);
					giveBareReturnsNull(ctx);
				}
				return;
			}
			if (!isAssignable(nullType(), declared)) {
				addError(ctx,
					"Return type mismatch in '" + ctx.currentFunction!.name + "': expected " + formatTypeBrief(declared) + ", got null",
					node.location.line, node.location.column);
				return;
			}
			// Stamp expected type for codegen (so value-type returns emit `(T){0}`,
			// pointer returns emit `NULL`, Maybe<T> returns emit a wrapper, etc.)
			d.argument.nodeType = declared;
		}
		return;
	}

	// Compute the effective expected return type once, use everywhere below.
	// Rules:
	//   - For async functions, declared return is Promise<T> but `return X` returns T.
	//     Unwrap one Awaitable layer so contextual typing (checkExpr), node fitting
	//     (fitNode), and assignability checking all agree on T — without this, an
	//     object literal returned from an async function would be matched against
	//     Promise's fields, not T's.
	let returnExpected: Type | null = null;
	if (ctx.currentFunction != null
		&& ctx.currentFunction.symbolType.kind == TypeKind.Function
		&& ctx.currentFunction.symbolType.typeReturn != null
		&& !isUnresolvedType(ctx.currentFunction.symbolType.typeReturn)) {
		returnExpected = ctx.currentFunction.symbolType.typeReturn;
		if (hasFlag(ctx.currentFunction, SymbolFlag.Async)) returnExpected = asyncBodyType(returnExpected);
	}
	const errSentinel = engineIsCompileErrorSentinel(d.argument);
	if (errSentinel) {
		checkExpr(ctx, d.argument, null);
	} else {
		checkExpr(ctx, d.argument, returnExpected);
		if (returnsFromAsyncBody(ctx)) d.argument = awaitReturnedThenable(ctx, awaitReturnedPromise(ctx, d.argument, returnExpected));
	}
	if (!errSentinel && returnExpected == null && d.argument != null) refuseUninstantiatedGenericValue(ctx, d.argument);
	const retType = d.argument != null ? d.argument.nodeType : null;
	if (retType != null && isAffineAwaitable(retType) && d.argument.kind == NodeKind.Identifier && d.argument.resolvedSym != null) {
		markConsumedName(ctx.affineTracker, symbolConsumeKey(d.argument.resolvedSym!));
		markConsumed(d.argument.resolvedSym!);
	}
	// Parity: standard reference node fitting — insert HiddenStdConv for narrowing return,
	// or a call to the runtime converter for the return type.
	if (returnExpected != null && !errSentinel && !engineReturnMarshalsToNode(retType, returnExpected)) {
		d.argument = fitNode(ctx, d.argument, returnExpected, retType);
		if (returnExpected.kind == TypeKind.Borrow && returnExpected.typeReturn != null
			&& d.argument.nodeType != null && d.argument.nodeType.kind != TypeKind.Borrow) {
			d.argument = wrapInConv(d.argument, returnExpected);
		}
	}
	if (returnExpected == null && !errSentinel && ctx.currentFunction != null) {
		const owner = ctx.currentFunction.name;
		refuseGenericRoutineBinding(ctx, d.argument, owner == "<arrow>" ? "the arrow's return type" : owner.startsWith("<") || owner.startsWith("(") ? "the function's return type" : `the return type of '${owner}'`);
	}
	// Re-read the post-fitNode type so converter substitutions
	// (e.g. `expr` → `toNumber(expr)`) are reflected in downstream checks.
	const finalRetType = d.argument != null ? d.argument.nodeType : retType;
	if (ctx.inferredReturn != null) {
		if (ctx.inferredReturn.kind == TypeKind.Inferred) {
			if (finalRetType != null) { ctx.inferredReturn = finalRetType; }
		} else if (returnExpected == null && finalRetType != null && ctx.inferredReturn != finalRetType) {
			const joinedRet = joinBranchTypes([ctx.inferredReturn, finalRetType]);
			if (!isUnresolvedType(joinedRet)) ctx.inferredReturn = joinedRet;
		}
		if (returnExpected == null && d.argument != null) {
			ctx.inferredReturnStmts.push(node);
			giveBareReturnsNull(ctx);
		}
	}
}

function checkThrowArg(ctx: CheckerContext, node: Node): void {
	const d = node.data as ThrowStmtData;
	const raised = raisedOperand(ctx, d.throwArg);
	if (raised != null) d.throwArg = raised;
}

function checkTryCatch(ctx: CheckerContext, node: Node): void {
	const d = node.data as TryCatchStmtData;
	// Ref parity: trackTryStmt — merge try + except
	const oldState = saveInitState(ctx.initTracker);
	const oldAffine = saveConsumeState(ctx.affineTracker);
	const oldInTry = ctx.inTryExpr;
	const oldGuarded = ctx.tryGuardedFunction;
	if (d.catchBody != null) ctx.inTryExpr = true;
	if (d.catchBody != null || d.finallyBody != null) ctx.tryGuardedFunction = ctx.currentFunction;
	checkStmt(ctx, d.tryBody);
	ctx.inTryExpr = oldInTry;
	ctx.tryGuardedFunction = oldGuarded;
	const branchInits: string[][] = [collectNewInits(ctx.initTracker, oldState)];
	const branchConsumes: string[][] = [collectNewConsumes(ctx.affineTracker, oldAffine)];
	const branchBreaks: BreakState[] = [breaksBlock(d.tryBody)];

	if (d.catchBody != null) {
		restoreInitState(ctx.initTracker, oldState);
		restoreConsumeState(ctx.affineTracker, oldAffine);
		openScope(ctx.table, ScopeKind.Block);
		if (d.catchName != "") {
			const errSym = stdSymbol(ctx, "Error");
			const catchType = (errSym != null && errSym.symbolType != null) ? errSym.symbolType : inferredType();
			node.nodeType = catchType;
			const catchSym = declSymbol(ctx, node, d.catchName, SymbolKind.Variable, catchType, false);
			node.resolvedSym = catchSym;
			defineSymbol(ctx.table, catchSym);
			// Catch param is always initialized (exception runtime provides it)
			markInitialized(ctx.initTracker, d.catchName);
			sgRecordSym(ctx, d.catchBindingLocation.line, d.catchBindingLocation.column, d.catchBindingLocation.column + d.catchName.length, catchSym, catchType, SymbolKind.Variable, d.catchName, "", true);
		}
		if (d.finallyBody != null) ctx.tryGuardedFunction = ctx.currentFunction;
		checkStmt(ctx, d.catchBody);
		ctx.tryGuardedFunction = oldGuarded;
		branchInits.push(collectNewInits(ctx.initTracker, oldState));
		branchConsumes.push(collectNewConsumes(ctx.affineTracker, oldAffine));
		branchBreaks.push(breaksBlock(d.catchBody));
		// PARALOCK Phase 1: verify affine Promises in the catch binding scope are consumed
		checkAffineConsumption(ctx, ctx.table.current, ctx.affineTracker);
		closeScope(ctx.table);
	}

	// Merge: intersection of try + catch (init + affine trackers)
	mergeInitBranches(ctx.initTracker, oldState, branchInits, branchBreaks, d.catchBody != null);
	mergeConsumeBranches(ctx.affineTracker, oldAffine, branchConsumes, branchBreaks, d.catchBody != null);

	if (d.finallyBody != null) {
		checkStmt(ctx, d.finallyBody);
	}
}

function checkSwitchStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as SwitchStmtData;
	checkExpr(ctx, d.switchDisc, null);
	d.switchDisc = widenNumberLiteral(d.switchDisc);
	const discUnion = comparedUnion(d.switchDisc.nodeType);
	if (discUnion != null) readInStoredLayout(d.switchDisc, discUnion);
	// Ref parity: trackCase
	const oldState = saveInitState(ctx.initTracker);
	const oldAffine = saveConsumeState(ctx.affineTracker);
	const branchInits: string[][] = [];
	const branchBreaks: BreakState[] = [];
	const branchConsumes: string[][] = [];
	let hasDefault = false;
	for (let ci = 0; ci < d.switchCases.length; ci += 1) {
		const c = d.switchCases[ci];
		const cd = c.data as SwitchCaseData;
		if (cd.isDefault) hasDefault = true;
		restoreInitState(ctx.initTracker, oldState);
		restoreConsumeState(ctx.affineTracker, oldAffine);
		for (let i = 0; i < cd.caseTests.length; i += 1) {
			const t = cd.caseTests[i];
			checkExpr(ctx, t, null);
			checkSwitchCase(ctx, d.switchDisc, t);
			const heldUnion = comparedUnion(d.switchDisc.nodeType);
			if (heldUnion != null) cd.caseTests[i] = widenToSlotUnion(ctx, t, heldUnion);
		}
		const savedInSwitch = ctx.inSwitch;
		ctx.inSwitch = true;
		for (const s of cd.caseStmts) { checkStmt(ctx, s); }
		ctx.inSwitch = savedInSwitch;
		if (cd.caseStmts.length > 0 && ci + 1 < d.switchCases.length && isEndOfBodyReachable(c)) {
			addError(ctx, "switch case falls through into the next case: end it with 'break', 'return', 'continue' or 'throw'", c.location.line, c.location.column);
		}
		branchInits.push(collectNewInits(ctx.initTracker, oldState));
		branchConsumes.push(collectNewConsumes(ctx.affineTracker, oldAffine));
		// Build a block from case stmts to check break state
		if (cd.caseStmts.length > 0) {
			branchBreaks.push(breaksBlock(cd.caseStmts[cd.caseStmts.length - 1]));
		} else {
			branchBreaks.push(BreakState.BsNone);
		}
	}
	mergeInitBranches(ctx.initTracker, oldState, branchInits, branchBreaks, hasDefault);
	mergeConsumeBranches(ctx.affineTracker, oldAffine, branchConsumes, branchBreaks, hasDefault);
}

function checkMatchStmt(ctx: CheckerContext, node: Node): void {
	const d = node.data as MatchStmtData;
	checkExpr(ctx, d.matchStmtDisc, null);
	const discType = d.matchStmtDisc.nodeType;
	let hasWildcard = false;
	const coveredMembers: string[] = [];

	// Detect discriminated union narrowing: match (base.discriminantField)
	// Handles both enum-based DUs (isDiscriminatedUnion) and string-literal DUs (Tier 2).
	let narrowUnion: Type | null = null;
	let narrowIsStringDU = false;
	let narrowDiscField = "";
	if (d.matchStmtDisc.kind == NodeKind.MemberExpr) {
		const discMd = d.matchStmtDisc.data as MemberExprData;
		if (discMd.object != null && discMd.object.kind == NodeKind.Identifier) {
			const baseSym = discMd.object.resolvedSym;
			if (baseSym != null && baseSym.symbolType != null) {
				const di = detectUnionDiscriminant(baseSym.symbolType, discMd.property);
				if (di.discField != "") {
					narrowUnion = baseSym.symbolType;
					narrowIsStringDU = di.isStringDU;
					narrowDiscField = di.discField;
				}
			}
		}
	}

	const oldState = saveInitState(ctx.initTracker);
	const oldAffine = saveConsumeState(ctx.affineTracker);
	const branchInits: string[][] = [];
	const branchBreaks: BreakState[] = [];
	const branchConsumes: string[][] = [];
	for (const c of d.matchStmtCases) {
		const cd = c.data as MatchCaseData;
		restoreInitState(ctx.initTracker, oldState);
		restoreConsumeState(ctx.affineTracker, oldAffine);
		const hasGuard = cd.caseGuard != null;
		for (const p of cd.casePatterns) {
			if (p.kind == NodeKind.Identifier) {
				if (refusesTypeArm(ctx, p, d.matchStmtDisc)) continue;
				if (!hasGuard) hasWildcard = true;
				p.nodeType = discType;
			} else {
				if (p.kind == NodeKind.MemberExpr && !hasGuard) {
					const pmd = p.data as MemberExprData;
					coveredMembers.push(pmd.property);
				}
				// Tier 2: collect string literal patterns for exhaustiveness
				if (p.kind == NodeKind.StringLiteral && !hasGuard) {
					const sd = p.data as StringLiteralData;
					coveredMembers.push(sd.value);
				}
				if (p.kind == NodeKind.BooleanLiteral && !hasGuard) coveredMembers.push((p.data as BooleanLiteralData).boolValue ? "true" : "false");
				checkExpr(ctx, p, kindArmHandled(ctx, d.matchStmtDisc, p) ? null : discType);
			}
		}

		if (cd.caseGuard != null) {
			checkExpr(ctx, cd.caseGuard, null);
		}
		checkStmt(ctx, cd.caseBody);

		branchInits.push(collectNewInits(ctx.initTracker, oldState));
		branchConsumes.push(collectNewConsumes(ctx.affineTracker, oldAffine));
		branchBreaks.push(breaksBlock(cd.caseBody));
	}
	checkDuplicatePatterns(ctx, d.matchStmtCases);

	// Match is exhaustive if has wildcard (_) or covers all enum members / string DU variants
	let isExhaustive = hasWildcard;
	if (!isExhaustive && discType.kind == TypeKind.Enum) {
		let allCovered = true;
		for (const member of discType.typeNames) {
			let found = false;
			for (const c of coveredMembers) {
				if (c == member) { found = true; }
			}
			if (!found) { allCovered = false; }
		}
		if (allCovered && discType.typeNames.length > 0) isExhaustive = true;
	}
	// Tier 2: string-literal DU exhaustiveness
	if (!isExhaustive && narrowIsStringDU && narrowUnion != null) {
		const variantValues = collectStringDiscriminantValues(narrowUnion, narrowDiscField);
		if (variantValues.length > 0) {
			let allCovered = true;
			for (const v of variantValues) {
				let found = false;
				for (const c of coveredMembers) {
					if (c == v) { found = true; break; }
				}
				if (!found) { allCovered = false; break; }
			}
			if (allCovered) isExhaustive = true;
		}
	}
	if (!isExhaustive && coversEveryLiteral(discType, coveredMembers)) isExhaustive = true;
	mergeInitBranches(ctx.initTracker, oldState, branchInits, branchBreaks, isExhaustive);
	mergeConsumeBranches(ctx.affineTracker, oldAffine, branchConsumes, branchBreaks, isExhaustive);
	if (discType.kind == TypeKind.Enum && !hasWildcard) {
		const discEnd = estimateExprEndCol(d.matchStmtDisc) + 1;
		checkEnumExhaustiveness(ctx, discType!, coveredMembers, node.location.line, node.location.column, discEnd);
	}
	if (!isExhaustive && discType.kind != TypeKind.Enum && !(narrowIsStringDU && narrowUnion != null) && !isUnresolvedType(discType)
			&& mustCoverEveryValue(discType)) {
		reportUncoveredMatch(ctx, discType, node, d.matchStmtDisc);
	}
	// Tier 2: report missing string DU variants
	if (narrowIsStringDU && narrowUnion != null && !hasWildcard) {
		const variantValues = collectStringDiscriminantValues(narrowUnion, narrowDiscField);
		for (const v of variantValues) {
			let found = false;
			for (const c of coveredMembers) {
				if (c == v) { found = true; break; }
			}
			if (!found) {
				addError(ctx, `Non-exhaustive match: missing variant '${v}'`,
					node.location.line, node.location.column);
			}
		}
	}
}

// ===== Function Body Checker =====

// Unified function body checker — works for FunctionDecl (resolved param types),
// MethodDecl, ConstructorDecl.
// paramLocs: per-param source locations for DEF recording (standard parity: semIdentDef → suggestSym)
// PROFILE: per-function / per-statement slow-check tracer, printed live during
// checking. Enabled via -t (setGraphCheckTiming → setSlowTrace).
let _slowTrace: boolean = false;
export function setSlowTrace(on: boolean): void { _slowTrace = on; }

export function checkFunctionBody(ctx: CheckerContext, sym: Symbol, params: string[], body: Node, paramLocs: SourceLocation[] | null, defaults: Node[] | null = null): Symbol[] {
	const paramSyms: Symbol[] = [];
	const _fb0 = _slowTrace ? performance.now() : 0;
	const savedFunction = ctx.currentFunction;
	const savedCtorExits = ctx.ctorExits;
	ctx.ctorExits = ctx.ctorExitsNext;
	ctx.ctorExitsNext = null;
	ctx.currentFunction = sym;
	const compileTimeBody = sym != null && isDeclaredCompileTime(sym);
	if (compileTimeBody) ctx.compileTimeBodyDepth = ctx.compileTimeBodyDepth + 1;
	// Ref parity: trackProc — scope + param init
	const savedBlock = ctx.initTracker.currentBlock;
	ctx.initTracker.currentBlock = ctx.initTracker.currentBlock + 1;
	const initSnap = saveInitState(ctx.initTracker);
	const savedOutParams = ctx.initTracker.outParams;
	ctx.initTracker.outParams = [];
	// PARALOCK Phase 1: snapshot affine tracker so affine Promise consumption state
	// doesn't leak across function body boundaries.
	const affineSnap = saveConsumeState(ctx.affineTracker);
	const boundNames = bindContainerNames(ctx, params, body);
	openScope(ctx.table, ScopeKind.Function);
	let declFlags = "";
	let flagsDecl = sym != null ? sym.declNode : null;
	while (flagsDecl != null && flagsDecl.kind == NodeKind.DecoratedDecl) flagsDecl = (flagsDecl.data as DecoratedDeclData).decoratedNode;
	if (flagsDecl != null && flagsDecl.kind == NodeKind.FunctionDecl) declFlags = (flagsDecl.data as FunctionDeclData).fnFlags;
	else if (flagsDecl != null && flagsDecl.kind == NodeKind.MethodDecl) declFlags = (flagsDecl.data as MethodDeclData).methodFlags;
	const routine = routineFlagSet(declFlags);
	const suspends = routine.has(RoutineFlag.Async) || routine.has(RoutineFlag.Generator);
	const paramTypes: Type[] = [];
	let i = 0;
	for (const param of params) {
		let paramType = inferredType();
		let sinkParam = false;
		if (sym != null && sym.symbolType.kind == TypeKind.Function && i < sym.symbolType.typeChildren.length) {
			paramType = sym.symbolType.typeChildren[i];
			// Rest param: inside the body the symbol is the packed array, not the
			// Varargs wrapper — so `parts.length`, `parts[i]`, extension lookups work.
			if (paramType != null && paramType.kind == TypeKind.Varargs
				&& paramType.typeChildren.length > 0) {
				paramType = paramType.typeChildren[0];
			}
			if (paramType != null && paramType.kind == TypeKind.Sink && paramType.typeReturn != null) {
				paramType = paramType.typeReturn;
				sinkParam = true;
			}
		}
		if (param.indexOf("_destr") == 0 && (paramType == null || paramType.kind == TypeKind.Inferred || paramType.kind == TypeKind.Unknown)) {
			const at = (paramLocs != null && i < paramLocs.length && paramLocs[i] != null) ? paramLocs[i] : body.location;
			addError(ctx, "a destructured parameter needs a type annotation", at.line, at.column);
		}
		if (defaults != null && i < defaults.length && defaults[i] != null) {
			const typedByDefault = isUnresolvedType(paramType) && sym != null && sym.symbolType.kind == TypeKind.Function && i < sym.symbolType.typeChildren.length;
			paramType = checkDefaultInParamScope(ctx, defaults, i, param, paramType);
			if (typedByDefault) sym.symbolType.typeChildren[i] = paramType;
		}
		paramTypes.push(paramType);
		const paramSym = paramSymbol(ctx, body, i, param, SymbolKind.Parameter, paramType);
		if (sinkParam) setFlag(paramSym, SymbolFlag.Sink);
		// Set declaration location for go-to-definition
		if (paramLocs != null && i < paramLocs.length && paramLocs[i] != null) {
			paramSym.location = paramLocs[i];
		}
		paramSyms.push(paramSym);
		defineSymbol(ctx.table, paramSym);
		if (isOutParam(paramType)) {
			ctx.initTracker.outParams.push(param);
			varDecl(ctx.initTracker, param);
		} else {
			markInitialized(ctx.initTracker, param);
		}
		// Record param DEF for LSP (standard parity: semIdentDef → suggestSym)
		if (paramLocs != null && i < paramLocs.length && paramLocs[i] != null) {
			sgRecordSym(ctx, paramLocs[i].line, paramLocs[i].column,
				paramLocs[i].column + param.length,
				paramSym, paramType, SymbolKind.Parameter, param, "", true);
		}
		i += 1;
	}
	if (body.kind == NodeKind.BlockStmt) {
		checkStmt(ctx, body);
		refuseFallOffEndOf(ctx, sym, body);
		if (!declaredWithoutBody(sym) && breaksBlock(body) != BreakState.BsNoReturn && isEndOfBodyReachable(body)) refuseUnwrittenOut(ctx, body.location, "the end of the body");
		if (ctx.ctorExits != null && breaksBlock(body) == BreakState.BsNone) ctx.ctorExits.push(collectNewInits(ctx.initTracker, initSnap));
	} else {
		// Expression body (arrow functions) — infer return type
		checkExpr(ctx, body, null);
		const exprType = body.nodeType;
		if (ctx.inferredReturn.kind == TypeKind.Inferred && exprType != null) {
			ctx.inferredReturn = exprType;
		}
	}
	if (suspends) refuseUsedSuspendingViewParams(ctx, paramSyms, paramTypes, paramLocs, body.location);
	closeScope(ctx.table);
	releaseNames(ctx, boundNames);
	// Restore init tracking state
	restoreInitState(ctx.initTracker, initSnap);
	ctx.initTracker.outParams = savedOutParams;
	// PARALOCK Phase 1: restore affine tracker (erases this function's consumed set)
	leaveConsumeScope(ctx.affineTracker, affineSnap);
	ctx.initTracker.currentBlock = savedBlock;
	ctx.ctorExits = savedCtorExits;
	ctx.currentFunction = savedFunction;
	if (compileTimeBody) ctx.compileTimeBodyDepth = ctx.compileTimeBodyDepth - 1;
	// PROFILE: surface pathological per-function check times immediately.
	const _fb1 = _slowTrace ? performance.now() : 0;
	if (_slowTrace && _fb1 - _fb0 > 500) {
		console.log(`    SLOWFN ${ctx.modulePath} :: ${sym != null ? sym.name : "<anon>"} ${_fb1 - _fb0}ms`);
	}
	return paramSyms;
}

function declaredWithoutBody(sym: Symbol | null): boolean {
	if (sym == null || hasFlag(sym, SymbolFlag.ImportC) || hasFlag(sym, SymbolFlag.NativeMethod)) return true;
	let decl = sym.declNode;
	while (decl != null && decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
	if (decl != null && decl.flags.has(NodeFlag.Abstract)) return true;
	let flags = "";
	let native = "";
	if (decl != null && decl.kind == NodeKind.FunctionDecl) {
		const fd = decl.data as FunctionDeclData;
		flags = fd.fnFlags;
		native = fd.nativeName;
	} else if (decl != null && decl.kind == NodeKind.MethodDecl) {
		const md = decl.data as MethodDeclData;
		flags = md.methodFlags;
		native = md.nativeName;
	}
	const routine = routineFlagSet(flags);
	return (native != null && native != "") || routine.has(RoutineFlag.Extern) || routine.has(RoutineFlag.Overload);
}

function refuseFallOffEndOf(ctx: CheckerContext, sym: Symbol, body: Node): void {
	if (sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function || hasFlag(sym, SymbolFlag.ImportC)) return;
	let decl = sym.declNode;
	while (decl != null && decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
	if (decl == null || (decl.kind != NodeKind.FunctionDecl && decl.kind != NodeKind.MethodDecl)) return;
	let flags = "";
	let at = body.location;
	let shown = sym.name;
	if (decl.kind == NodeKind.FunctionDecl) {
		const fd = decl.data as FunctionDeclData;
		shown = fd.fnName;
		flags = fd.fnFlags;
		at = fd.nameLocation;
	} else {
		const md = decl.data as MethodDeclData;
		shown = md.methodName;
		flags = md.methodFlags;
		at = md.nameLocation;
	}
	if (declaredWithoutBody(sym)) return;
	const routine = routineFlagSet(flags);
	refuseFallingOffEnd(ctx, shown, body, sym.symbolType.typeReturn, hasFlag(sym, SymbolFlag.Async) || routine.has(RoutineFlag.Async),
		routine.has(RoutineFlag.Generator), at);
}

function enterLoopScope(ctx: CheckerContext): boolean {
	const saved = ctx.inLoop;
	ctx.inLoop = true;
	openScope(ctx.table, ScopeKind.Loop);
	return saved;
}

function exitLoopScope(ctx: CheckerContext, saved: boolean): void {
	// PARALOCK Phase 1: verify affine Promises in loop scope are consumed
	checkAffineConsumption(ctx, ctx.table.current, ctx.affineTracker);
	closeScope(ctx.table);
	ctx.inLoop = saved;
}

function checkDestructuringDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as DestructuringDeclData;
	let declType: Type | null = null;
	if (d.destrType != "") {
		const typeLoc = node.typeExpr != null ? node.typeExpr.location : node.location;
		declType = annotatedType(d.destrType, node.typeExpr, ctx, typeLoc.line, typeLoc.column);
		resolveTypeExpr(node.typeExpr, ctx);
	}
	checkExpr(ctx, d.destrInit, declType);
	if (declType != null) d.destrInit = fitViewLocal(ctx, fitNode(ctx, d.destrInit, declType, d.destrInit.nodeType), declType);
	let initType = declType != null ? declType : d.destrInit.nodeType != null ? d.destrInit.nodeType : inferredType();
	if (d.destrPattern.kind == NodeKind.ArrayPattern && !destructuresByPosition(initType)) {
		const iteration = resolveIteration(ctx, d.destrInit, false);
		if (destrIterates(iteration.source.nodeType)) {
			d.destrInit = iteration.source;
			initType = iteration.source.nodeType!;
		} else if (peelTransparentInstance(initType).kind == TypeKind.String) {
			addError(ctx, "an array pattern cannot take a string apart by position; iterate it with for-of or spread it into an array", d.destrPattern.location.line, d.destrPattern.location.column);
		}
	}
	defineForOfPatternBindings(ctx, d.destrPattern, initType, d.destrIsConst, node);
}

// ===== Check Program Body =====

export function checkProgramBody(ctx: CheckerContext, program: Node): void {
	ctx.topProgram = program;
	const stmts = program.data as ProgramData;
	const hoistMark = ctx.pendingHoisted.length;
	collectInferredNeeds(ctx, stmts.programStmts);
	const units = takeUnits(program);
	let i = 0;
	try {
		while (i < units.length) {
			if (isCancelled(ctx.cancelCtx, ctx.cancelVersion) || stopForInput(ctx.cancelCtx)) break;
			if (dropsJsSideCode(ctx) && isJsSideCode(units[i]) && !callsMacro(ctx, units[i])) {
				units.splice(i, 1);
				continue;
			}
			checkNeedsFirst(ctx, declOfStatement(units[i]), 0);
			checkStmt(ctx, units[i]);
			i = i + drainHoisted(ctx, units, i, hoistMark) + 1;
		}
	} finally {
		putUnits(program, units);
	}
	if (i < units.length) return;
	if (dropsJsSideCode(ctx)) stmts.programStmts = stmts.programStmts.filter((stmt) => !isJsSideCode(stmt));
	ctx.inferredNeeds.clear();
	checkOverloadSets(ctx, stmts.programStmts);
	if (ctx.pendingLocalTypeDecls.length > 0) {
		// Front, not back: C claims TypeInfo ownership when the declaration is
		// emitted (declaredThings), so a decl landing after its use site emits an
		// extern reference and links against nothing.
		const merged: Node[] = [];
		for (const d of ctx.pendingLocalTypeDecls) {
			merged.push(d);
		}
		for (const s of stmts.programStmts) {
			merged.push(s);
		}
		stmts.programStmts = merged;
		ctx.liftedLocalTypeDecls = ctx.pendingLocalTypeDecls;
		ctx.pendingLocalTypeDecls = [];
	}
}

let _needPath: HashMap<Node, int32> = new HashMap<Node, int32>();

export function checksInFlight(): int32 {
	return (_routinesInFlight.length + _methodsCheckedOnDemand.size + _bindingsCheckedOnDemand.size + _discardedInFlightCalls.length
		+ _selfReads.length + _fieldsCheckedOnDemand.size + _fieldsInFlight.length + _blocksInFlight.length + _forwardLocals.size
		+ _needPath.size) as int32;
}
const NO_CYCLE: int32 = 2147483647;

interface InferredNames {
	declared: HashMap<string, Node>;
	members: HashMap<string, Node[]>;
	ownerOf: HashMap<Node, Node>;
}

function collectInferredNeeds(ctx: CheckerContext, stmts: Node[]): void {
	ctx.inferredNeeds.clear();
	const names: InferredNames = { declared: new HashMap<string, Node>(), members: new HashMap<string, Node[]>(), ownerOf: new HashMap<Node, Node>() };
	let lastInferred = -1;
	for (let i = 0; i < stmts.length; i += 1) {
		const decl = declOfStatement(stmts[i]);
		let inferred = false;
		if (decl.resolvedSym != null && typedByItsDeclaration(ctx, decl.resolvedSym)) {
			names.declared.set(decl.resolvedSym.name, decl);
			if (decl.kind == NodeKind.FunctionDecl) addInferredMember(names, decl.resolvedSym.name, decl);
			inferred = true;
		}
		if (decl.kind == NodeKind.ClassDecl) {
			for (const raw of (decl.data as ClassDeclData).classBody) {
				const member = classMemberDecl(raw);
				const name = inferredMemberName(decl, member);
				if (name == "") continue;
				addInferredMember(names, name, member);
				names.ownerOf.set(member, decl);
				inferred = true;
			}
		}
		if (inferred) lastInferred = i;
	}
	ctx.inferredOwners = names.ownerOf;
	for (let i = 0; i <= lastInferred; i += 1) {
		const decl = declOfStatement(stmts[i]);
		if (decl.kind != NodeKind.ClassDecl) {
			noteNamesRead(ctx, names, decl, stmts[i]);
			continue;
		}
		const cd = decl.data as ClassDeclData;
		for (const raw of cd.classBody) noteNamesRead(ctx, names, classMemberDecl(raw), raw);
	}
}

function addInferredMember(names: InferredNames, name: string, decl: Node): void {
	const held = names.members.get(name);
	if (held == null) names.members.set(name, [decl]);
	else held.push(decl);
}

function noteNamesRead(ctx: CheckerContext, names: InferredNames, user: Node, root: Node): void {
	const scan = (node: Node): void => {
		if (node.kind == NodeKind.ExprStmt) {
			const call = discardedStatementCall((node.data as ExprStmtData).expr);
			if (call != null && callsADeclaredFunction(names, call)) {
				const callee = (call.data as CallExprData).callee;
				forEachChild(call, (child: Node): void => { if (child != callee) scan(child); });
				return;
			}
		}
		if (node.kind == NodeKind.Identifier) {
			const need = names.declared.get((node.data as IdentifierData).name);
			if (need != null && need != user) noteInferredNeed(ctx, user, need);
			return;
		}
		if (node.kind == NodeKind.MemberExpr) {
			const held = names.members.get((node.data as MemberExprData).property);
			if (held != null) {
				for (const need of held) {
					if (need != user) noteInferredNeed(ctx, user, need);
				}
			}
		}
		forEachChild(node, scan);
	};
	scan(root);
}

function discardedStatementCall(expr: Node): Node | null {
	const call = expr.kind == NodeKind.AwaitExpr ? (expr.data as AwaitExprData).awaitArg : expr;
	return call.kind == NodeKind.CallExpr && (call.data as CallExprData).callee.kind == NodeKind.Identifier ? call : null;
}

function callsADeclaredFunction(names: InferredNames, call: Node): boolean {
	const need = names.declared.get(((call.data as CallExprData).callee.data as IdentifierData).name);
	return need != null && need.kind == NodeKind.FunctionDecl;
}

function typedByItsDeclaration(ctx: CheckerContext, sym: Symbol): boolean {
	const decl = sym.declNode;
	if (decl == null || decl.resolvedSym != sym || sym.modulePath != ctx.modulePath) return false;
	if (sym.symbolKind == SymbolKind.Variable && decl.kind == NodeKind.VariableDecl) {
		const d = decl.data as VariableDeclData;
		return d.declType == "" && d.initializer != null;
	}
	return sym.symbolKind == SymbolKind.Function && decl.kind == NodeKind.FunctionDecl && sym.overloads.length == 0 && returnLeftToBody(sym);
}

function returnLeftToBody(sym: Symbol): boolean {
	return sym.symbolType != null && sym.symbolType.kind == TypeKind.Function && isUnresolvedType(sym.symbolType.typeReturn);
}

function inferredMemberName(classDecl: Node, member: Node): string {
	if (member.kind == NodeKind.PropertyDecl) {
		const pd = member.data as PropertyDeclData;
		return pd.propType == "" && pd.propInitializer != null && declGenericParams(classDecl) == "" ? pd.propName : "";
	}
	if (member.kind != NodeKind.MethodDecl || member.resolvedSym == null) return "";
	const md = member.data as MethodDeclData;
	return md.methodBody != null && !isGenericFn(md.methodFlags) && returnLeftToBody(member.resolvedSym) ? md.methodName : "";
}

function noteInferredNeed(ctx: CheckerContext, user: Node, need: Node): void {
	let needs = ctx.inferredNeeds.get(user);
	if (needs == null) {
		needs = [];
		ctx.inferredNeeds.set(user, needs);
	}
	if (needs.indexOf(need) < 0) needs.push(need);
}

function checkNeedsFirst(ctx: CheckerContext, decl: Node, depth: int32): int32 {
	const onPath = _needPath.get(decl);
	if (onPath != null) return onPath;
	const needs = ctx.inferredNeeds.get(decl);
	if (needs == null) return NO_CYCLE;
	_needPath.set(decl, depth);
	let low = NO_CYCLE;
	for (const need of needs) {
		const reached = checkNeedsFirst(ctx, need, depth + 1);
		if (reached <= depth) {
			low = Math.min(low, reached);
			continue;
		}
		checkDeclarationFirst(ctx, need);
	}
	_needPath.delete(decl);
	ctx.inferredNeeds.delete(decl);
	return low;
}

function checkDeclarationFirst(ctx: CheckerContext, decl: Node): void {
	const sym = decl.resolvedSym;
	match (decl.kind) {
		NodeKind.VariableDecl => {
			if (sym != null && sym.state != SymbolState.Checked && sym.state != SymbolState.Checking) checkBindingOnDemand(ctx, sym);
		},
		NodeKind.FunctionDecl => {
			if (sym != null && returnLeftToBody(sym)) demandFunctionBody(ctx, decl, sym);
		},
		NodeKind.MethodDecl => {
			if (sym != null && returnLeftToBody(sym)) demandMethodBody(ctx, decl, sym);
		},
		NodeKind.PropertyDecl => {
			const owner = ctx.inferredOwners.get(decl);
			if (owner != null && owner.resolvedSym != null && isUnresolvedFieldType(decl.nodeType) && !_fieldsCheckedOnDemand.has(decl)) {
				demandFieldBody(ctx, owner.resolvedSym, owner, decl);
			}
		},
		_ => {},
	};
}

// ===== Main Entry Point =====

// Run all 3 passes on a program node with an existing context
// PROFILE: cumulative per-pass timings inside runThreePasses, summed across
// every module of one compilation. Read by the orchestrator's -t summary.
let _tCollect: float64 = 0;
let _tResolve: float64 = 0;
let _tFlow: float64 = 0;
let _tBody: float64 = 0;
let _tUnused: float64 = 0;
export function threePassTimings(): float64[] {
	return [_tCollect, _tResolve, _tFlow, _tBody, _tUnused];
}

export function runThreePasses(ctx: CheckerContext, program: Node): void {
	checkBoundProgram(ctx, program, bindProgram(ctx, program));
}

function checkPreludeModule(ctx: CheckerContext, program: Node): void {
	const ownChecks = deferredEffectMark(ctx);
	runThreePasses(ctx, program);
	settleDeferredChecksSince(ctx, ownChecks);
}

export function enterComptimeOuter(ctx: CheckerContext, program: Node): void {
	setOuterProgramForComptime(program);
	if (ctx.exportRegistry != null && ctx.moduleGraph != null && ctx.currentModule != null && ctx.preludeCtx != null) {
		setOuterCheckContext(ctx.exportRegistry, ctx.moduleGraph, ctx.currentModule, ctx.preludeCtx);
	} else {
		clearOuterCheckContext();
	}
}

function bindProgram(ctx: CheckerContext, program: Node): Node[] {
	// Phase 8b: expose this module's outer state to the @comptime evaluator
	// so eager-fold (fired inside checkProgramBody) can resolve names and
	// inject cross-module decls into the synthetic Program. Orchestrator
	// Phase 2 enters here directly (not via checkProgramWithRegistry), so
	// this is the entry point that production compile actually hits when
	// processing module @comptime blocks.
	enterComptimeOuter(ctx, program);
	const _c0 = performance.now();
	collectTopLevel(ctx, program);
	ctx.decoratorsPending = true;
	expandModuleStmtMacros(ctx, program);
	callApplyDecorators(ctx, program);
	ctx.decoratorsPending = false;
	const _c1 = performance.now();
	resolveDeclarations(ctx, program);
	bindTemplateBodies(ctx, program);
	const _c2 = performance.now();
	ctx.outOfTree.push(program);
	bindFlowGraph(program, ctx.outOfTree, ctx.flowNodes);
	const moduleNames = bindModuleNames(ctx, program);
	const _c3 = performance.now();
	_tCollect = _tCollect + (_c1 - _c0);
	_tResolve = _tResolve + (_c2 - _c1);
	_tFlow = _tFlow + (_c3 - _c2);
	return moduleNames;
}

function bindTemplateBodies(ctx: CheckerContext, program: Node): void {
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = declOfStatement(stmt);
		if (decl.kind != NodeKind.FunctionDecl) continue;
		const fd = decl.data as FunctionDeclData;
		if (fd.fnBody != null && routineFlagSet(fd.fnFlags).has(RoutineFlag.Template)) bindTemplateBodyNames(ctx, fd.params, fd.fnBody);
	}
}

function checkBoundProgram(ctx: CheckerContext, program: Node, moduleNames: Node[]): void {
	enterComptimeOuter(ctx, program);
	const _c3 = performance.now();
	checkProgramBody(ctx, program);
	releaseNames(ctx, moduleNames);
	reportConverterCycles(ctx);
	const _c4 = performance.now();
	if (ctx.modulePath != "") reportUnusedSymbols(ctx, program);
	const _c5 = performance.now();
	_tBody = _tBody + (_c4 - _c3);
	_tUnused = _tUnused + (_c5 - _c4);
}

// Mark symbols referenced inside a macro body as used.
function checkMacroDecl(ctx: CheckerContext, node: Node): void {
	markMacroUsedSymbols(ctx, node);
}

function checkConverterOwner(ctx: CheckerContext, d: FunctionDeclData, fnType: Type | null): void {
	if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length != 1) return;
	if (declaredInThisModule(ctx, fnType.typeChildren[0]) || declaredInThisModule(ctx, fnType.typeReturn)) return;
	addError(ctx, "converter '" + d.fnName + "' must be declared in the module that declares '" + d.fnParamTypes[0] + "' or '" + d.fnReturnType + "'",
		d.nameLocation.line, d.nameLocation.column);
}

function declaredInThisModule(ctx: CheckerContext, t: Type | null): boolean {
	let cur = t;
	let depth = 0;
	while (cur != null && depth < PEEL_MAX_DEPTH) {
		depth = depth + 1;
		if (cur.kind == TypeKind.Alias) {
			cur = cur.typeReturn;
			continue;
		}
		const owner = cur.sym;
		if (owner != null) return owner.modulePath == ctx.modulePath;
		if (cur.kind == TypeKind.Ref || isMaybeType(cur)) {
			cur = cur.typeReturn;
		} else if (nonNullMemberOfNullable(cur) != null) {
			cur = nonNullMemberOfNullable(cur);
		} else {
			return false;
		}
	}
	return false;
}

// Macro bodies are not type-checked (they run in the Raiser VM), but their
// identifiers (e.g. NodeKind in `NodeKind.BinaryExpr`) come from imports that
// would otherwise be reported as unused.
function markMacroUsedSymbols(ctx: CheckerContext, node: Node): void {
	const d = node.data as MacroDeclData;
	markTypeNamesUsed(ctx, d.macroDeclReturnType);
	markTypeNamesUsed(ctx, d.macroDeclTypeParams);
	for (const paramType of d.macroDeclParamTypes) markTypeNamesUsed(ctx, paramType);
	markNamesUsed(ctx, d.macroDeclBody);
}

function callsMacro(ctx: CheckerContext, stmt: Node): boolean {
	if (stmt.kind != NodeKind.ExprStmt) return false;
	const call = (stmt.data as ExprStmtData).expr;
	if (call.kind != NodeKind.CallExpr) return false;
	const callee = (call.data as CallExprData).callee;
	return callee != null && callee.kind == NodeKind.Identifier && macroDeclOf(resolveCalleeIdent(ctx, callee)) != null;
}

function importedStmtMacro(ctx: CheckerContext, call: Node): Symbol | null {
	let name = "";
	let sym: Symbol | null = null;
	if (call.kind == NodeKind.CallExpr) {
		const callee = (call.data as CallExprData).callee;
		if (callee == null || callee.kind != NodeKind.Identifier) return null;
		name = (callee.data as IdentifierData).name;
		sym = resolveCalleeIdent(ctx, callee);
	} else if (call.kind == NodeKind.MacroInvocation) {
		name = (call.data as MacroInvocationData).macroName;
		sym = invokedMacroSym(ctx, call);
	} else {
		return null;
	}
	if (macroDeclOf(sym) == null) return null;
	const declModule = sym!.modulePath;
	if (declModule == "" || declModule == ctx.modulePath || lookupModuleCtx(instantiationOf(ctx), declModule) == null) return null;
	return sym;
}

function keepModuleStmt(ctx: CheckerContext, stmt: Node, out: Node[], emitted: boolean): void {
	if (emitted && stmt.kind != NodeKind.ImportDecl) collectTopLevelStmt(ctx, stmt);
	out.push(stmt);
}

function expandCollectStmt(ctx: CheckerContext, stmt: Node, out: Node[], emitted: boolean): void {
	if (stmt.kind != NodeKind.ExprStmt) {
		keepModuleStmt(ctx, stmt, out, emitted);
		return;
	}
	const call = (stmt.data as ExprStmtData).expr;
	const sym = call.flags.has(NodeFlag.Sem) ? null : importedStmtMacro(ctx, call);
	if (sym == null) {
		keepModuleStmt(ctx, stmt, out, emitted);
		return;
	}
	markUsedIn(ctx, sym);
	if (call.kind == NodeKind.CallExpr) {
		const callee = (call.data as CallExprData).callee;
		const calleeName = (callee.data as IdentifierData).name;
		sgRecordSym(ctx, callee.location.line, callee.location.column, callee.location.column + calleeName.length, sym, sym.symbolType, sym.symbolKind, calleeName, "", false);
		rewriteCallAsMacroInvocation(call, sym);
	}
	const md = call.data as MacroInvocationData;
	for (const arg of md.macroArgs) markNamesUsed(ctx, arg);
	foldComptimeNodeAliasArgs(ctx, md.macroArgs);
	if (macroDepthExceeded(ctx, md.macroName, call)) {
		call.flags = call.flags.incl(NodeFlag.Sem);
		out.push(stmt);
		return;
	}
	ctx.macroExpansionDepth = ctx.macroExpansionDepth + 1;
	const expanded = callExpandMacroInvocation(call, ctx, 0);
	if (expanded.kind == NodeKind.MacroInvocation) {
		call.nodeType = errorType();
		call.flags = call.flags.incl(NodeFlag.Sem);
		out.push(stmt);
	} else if (expanded.kind == NodeKind.SpliceMany) {
		const friends = expansionOf(ctx, stmt, sym.modulePath);
		const emittedStmts = (expanded.data as SpliceManyData).spliceNodes;
		const endsInValue = spliceEndsInValue(expanded);
		if (endsInValue) gensymSplicePrefix(ctx, expanded);
		for (let i = 0; i < emittedStmts.length; i += 1) {
			let emittedStmt = emittedStmts[i];
			stampCallSite(emittedStmt, stmt.location);
			if (endsInValue && i == emittedStmts.length - 1) {
				(stmt.data as ExprStmtData).expr = emittedStmt;
				emittedStmt = stmt;
			}
			markExpansion(ctx, emittedStmt, friends);
			expandCollectStmt(ctx, emittedStmt, out, true);
		}
	} else {
		markExpansion(ctx, stmt, expansionOf(ctx, stmt, sym.modulePath));
		adoptExpansionResult(call, expanded);
		expandCollectStmt(ctx, stmt, out, emitted);
	}
	ctx.macroExpansionDepth = ctx.macroExpansionDepth - 1;
}

function expandModuleStmtMacros(ctx: CheckerContext, program: Node): void {
	const pd = program.data as ProgramData;
	const out: Node[] = [];
	for (const stmt of pd.programStmts) expandCollectStmt(ctx, stmt, out, false);
	pd.programStmts = out;
}

// Two-phase unused detection (reference parity).
// Phase A: local symbols → Hint severity ("declared but not used") — uses sym.location
// Phase B: unused imports → Warning severity ("imported but not used") — uses ImportDecl.nameLocations
function reportUnusedSymbols(ctx: CheckerContext, program: Node): void {
	// Phase B: walk ImportDecl nodes for correct source positions
	reportUnusedImports(ctx, program);

	// Phase A: local symbols (non-imported)
	const scope = ctx.table.current;
	for (const sym of scope.symbols.values()) {
		if (hasFlag(sym, SymbolFlag.Used)) continue;
		if (hasFlag(sym, SymbolFlag.Exported)) continue;
		if (sym.name.length == 0) continue;
		if (sym.name.charAt(0) == "_") continue;
		if (sym.builtinKind != BuiltinKind.None) continue;
		// Reference parity skip list: for-vars, params, methods, enum fields, generic params
		if (sym.symbolKind == SymbolKind.Parameter) continue;
		if (sym.symbolKind == SymbolKind.Method) continue;
		if (sym.symbolKind == SymbolKind.Function) continue;
		// Skip enum members
		if (sym.symbolType != null && sym.symbolType.kind == TypeKind.Enum
			&& sym.symbolKind == SymbolKind.Variable) continue;
		// Skip imported symbols — handled by Phase B with correct positions
		if (sym.modulePath != "" && sym.modulePath != ctx.modulePath) continue;
		if (hasFlag(sym, SymbolFlag.ImportC)) continue;
		if (hasFlag(sym, SymbolFlag.Global)) continue;
		if (sym.location == null || sym.location.line <= 0) continue;
		const endCol = sym.location.column + sym.name.length;
		addHintRange(ctx, `'${sym.name}' is declared but never used`, sym.location.line, sym.location.column, endCol, 1);
	}
}

function usesImportedSet(ctx: CheckerContext, sym: Symbol): boolean {
	if (ctx.usedImports.has(sym)) return true;
	for (const member of sym.overloads) {
		if (ctx.usedImports.has(member)) return true;
	}
	return false;
}

// Phase B: report unused imports using ImportDecl.nameLocations for correct positions.
// sym.location points to the original declaration in the source module — wrong for diagnostics.
function reportUnusedImports(ctx: CheckerContext, program: Node): void {
	if (program == null || program.kind != NodeKind.Program) return;
	const pd = program.data as ProgramData;
	for (const stmt of pd.programStmts) {
		let importNode = stmt;
		// Unwrap ExportDecl (re-exports)
		if (importNode.kind == NodeKind.ExportDecl) {
			const ed = importNode.data as ExportDeclData;
			importNode = ed.exportedDecl;
		}
		if (importNode.kind != NodeKind.ImportDecl) continue;
		const imp = importNode.data as ImportDeclData;
		for (let ii = 0; ii < imp.importAliases.length; ii += 1) {
			const alias = imp.importAliases[ii];
			if (alias.length == 0) continue;
			if (alias.charAt(0) == "_") continue;
			const sym = lookupSymbol(ctx.table, alias);
			if (sym == null) continue;
			if (ctx.importSet.has(sym)) {
				if (usesImportedSet(ctx, sym) || isExportedBy(ctx, sym)) continue;
			} else if (hasFlag(sym, SymbolFlag.Used) || hasFlag(sym, SymbolFlag.Exported)) {
				continue;
			}
			if (ii >= imp.nameLocations.length) continue;
			const nameLoc = imp.nameLocations[ii];
			if (nameLoc == null || nameLoc.line <= 0) continue;
			const name = imp.importNames[ii];
			const endCol = nameLoc.column + name.length;
			addWarningRange(ctx, `'${alias}' is imported but never used`, nameLoc.line, nameLoc.column, endCol, 1);
		}
	}
}

// Resolve a directive arg node to its string value. Accepts:
//   - StringLiteral: direct value.
//   - Identifier referencing `const x = "..."` — including consts whose
//     initializer is a @comptime block that the checker has already folded
//     in-place to a StringLiteral (see checkExprPass.ms ComptimeBlock case).
// Returns the empty string when the arg can't be resolved. Callers treat
// an unresolvable Identifier as a silent skip (preserves pre-existing
// behavior, which early-returned on any non-StringLiteral first arg).
function resolveDirectiveString(ctx: CheckerContext, node: Node): string {
	if (node.kind == NodeKind.StringLiteral) {
		return (node.data as StringLiteralData).value;
	}
	if (node.kind == NodeKind.Identifier) {
		const id = node.data as IdentifierData;
		// Prefer the resolvedSym stamped during the check pass (line 293 of
		// checkExprPass.ms); fall back to table lookup when collectDirectives
		// runs against nodes the checker didn't visit.
		const sym = node.resolvedSym != null ? node.resolvedSym : lookupSymbol(ctx.table, id.name);
		if (sym != null && sym.declNode != null && sym.declNode.kind == NodeKind.VariableDecl) {
			const vd = sym.declNode.data as VariableDeclData;
			if (vd.initializer != null && vd.initializer.kind == NodeKind.StringLiteral) {
				return (vd.initializer.data as StringLiteralData).value;
			}
		}
	}
	return "";
}

// A `./`- or `../`-prefixed include dir is module-relative, the same rule
// @compile applies to its .c paths. Bare dirs stay CWD-then-include-search so
// std's `-Ivendor/...` keeps resolving through the compiler root.
function resolveModuleRelativeIncludes(flags: string, modDir: string): string {
	if (flags == "" || modDir == "") return flags;
	const parsed = splitCcFlags(flags);
	if (!parsed.ok) return flags;
	let result = "";
	for (const p of parsed.value) {
		let prefixLen = 0;
		if (p.length > 2 && p.slice(0, 2) == "-I") prefixLen = 2;
		else if (p.length > 7 && p.slice(0, 7) == "-iquote") prefixLen = 7;
		else if (p.length > 8 && p.slice(0, 8) == "-isystem") prefixLen = 8;
		let resolved = p;
		if (prefixLen > 0) {
			const dir = p.slice(prefixLen, p.length);
			if (dir.slice(0, 2) == "./" || dir.slice(0, 3) == "../") {
				resolved = p.slice(0, prefixLen) + modDir + "/" + dir;
			}
		}
		const encoded = quoteCcArg(resolved);
		result = result == "" ? encoded : `${result} ${encoded}`;
	}
	return result;
}

function moduleRelativeHeader(header: string, modDir: string): string {
	if (modDir == "" || isAbsolute(header)) return header;
	const beside = normalize(modDir + "/" + header);
	return isFile(beside) ? beside : header;
}

// Process a single MacroInvocation node as a directive (@include/@link/@passC/@passL).
export function collectOneDirective(ctx: CheckerContext, mi: Node): void {
	if (mi.kind != NodeKind.MacroInvocation) return;
	const md = mi.data as MacroInvocationData;
	if (md.macroArgs.length == 0) return;
	const arg0Kind = md.macroArgs[0].kind;
	// Accept StringLiteral directly or Identifier-to-const-string. Other
	// kinds (NumberLiteral, expression, etc.) are silently skipped — matches
	// the original early-return on `kind !== StringLiteral`.
	if (arg0Kind != NodeKind.StringLiteral && arg0Kind != NodeKind.Identifier) return;
	const arg0Str = resolveDirectiveString(ctx, md.macroArgs[0]);
	// Identifier that didn't resolve to a string const: skip (preserves
	// pre-fix behavior). Empty literal `@passC("")` still flows through —
	// downstream appendFlag handles empty as no-op.
	if (arg0Kind == NodeKind.Identifier && arg0Str == "") return;
	const name = md.macroName;
	if (name == "include") {
		const modDir = getModuleDir(ctx.modulePath);
		const header = moduleRelativeHeader(arg0Str, modDir);
		if (isBuiltinStubHeader(header)) return;
		if (ctx.includeDirectives != "") ctx.includeDirectives = ctx.includeDirectives + "\n";
		ctx.includeDirectives = ctx.includeDirectives + header;
		if (modDir != "") ctx.compilerFlags = appendFlag(ctx.compilerFlags, quoteCcArg("-iquote" + modDir));
	} else if (name == "compile") {
		if (ctx.compileDirectives != "") ctx.compileDirectives = ctx.compileDirectives + "\n";
		// Per-file custom flags: @compile("file.c", "-O3") → "file.c\t-O3" (tab-separated).
		// Second arg resolves through the same StringLiteral|Identifier path.
		let entry = arg0Str;
		if (md.macroArgs.length >= 2) {
			const arg1Kind = md.macroArgs[1].kind;
			if (arg1Kind == NodeKind.StringLiteral || arg1Kind == NodeKind.Identifier) {
				const arg1Str = resolveDirectiveString(ctx, md.macroArgs[1]);
				if (arg1Str != "") entry = entry + "\t" + arg1Str;
			}
		}
		ctx.compileDirectives = ctx.compileDirectives + entry;
	} else if (name == "passC") {
		ctx.compilerFlags = appendFlag(ctx.compilerFlags, resolveModuleRelativeIncludes(arg0Str, getModuleDir(ctx.modulePath)));
	} else if (name == "link") {
		// Resolve a relative @link path from the declaring module's directory (like @compile).
		// Prepend to link list (reference-aligned: linked first, like addExternalFileToLink).
		const modDir = getModuleDir(ctx.modulePath);
		const resolved = isAbsolute(arg0Str) || modDir == "" ? normalize(arg0Str) : normalize(modDir + "/" + arg0Str);
		linkObjects().add(resolved);
	} else if (name == "passL") {
		linkFlags().add(arg0Str);
	} else if (name == "import") {
		// @import("module", { name1, name2 }) — JS external module registry.
		// First arg is module path (string), second is ObjectLiteral with keys = import names.
		const names: string[] = [];
		if (md.macroArgs.length >= 2 && md.macroArgs[1].kind == NodeKind.ObjectLiteral) {
			const od = md.macroArgs[1].data as ObjectLiteralData;
			for (const k of od.keys) {
				names.push(k);
			}
		}
		const entry: JsImportEntry = { modulePath: arg0Str, names };
		ctx.jsImportRegistry.push(entry);
	}
}

// `@target` and `@platform` are RETIRED (2026-08-09). `@target` never gated
// anything — the name was whitelisted and the filter never written, so code
// relying on it was silently compiled for every backend. `@platform` did work,
// but only for directives; `when` subsumes it and gates arbitrary code too.
// Both are diagnosed rather than ignored: a silently-dropped directive block is
// the failure mode that made `@target` look supported for so long.
function retiredDirectiveName(node: Node): string {
	if (node.kind != NodeKind.MacroInvocation) return "";
	const name = (node.data as MacroInvocationData).macroName;
	if (name == "target" || name == "platform") return name;
	return "";
}

// Extract @include/@link/@passC/@passL directives from program AST into context.
// Handles three shapes:
//   1. Standalone directive:   `@name("x");`
//   2. Decorator on a decl:    `@name("x") function foo() { ... }`
//   3. Target-conditional directives are NOT handled here — `when (windows) { … }`
//      resolves at parse, so by the time this runs the surviving directives are
//      already plain top-level statements.
export function collectDirectives(ctx: CheckerContext, program: Node): void {
	if (program == null) return;
	if (program.kind != NodeKind.Program) return;
	const pd = program.data as ProgramData;
	for (const stmt of pd.programStmts) {
		if (stmt.kind == NodeKind.ExprStmt) {
			const d = stmt.data as ExprStmtData;
			if (isWasmPlacementStmt(stmt)) {
				addError(ctx, "@wasm marks a function, not a module: put `@wasm` on each exported function that runs in wasm, and the functions it calls follow it", d.expr.location.line, d.expr.location.column);
				continue;
			}
			collectOneDirective(ctx, d.expr);
		} else if (stmt.kind == NodeKind.DecoratedDecl) {
			const dd = stmt.data as DecoratedDeclData;
			if (dd.decorators.length == 1
			 && dd.decoratedNode != null
			 && dd.decoratedNode.kind == NodeKind.BlockStmt) {
				const retired = retiredDirectiveName(dd.decorators[0]);
				if (retired != "") {
					addError(ctx, "@" + retired + " is retired — use a conditional-compilation block instead: `when (macos) { … }` / `when (js) { … }`",
						dd.decorators[0].location.line, dd.decorators[0].location.column);
					continue;
				}
			}
			// Default: decorators on a declaration → each acts as its own directive.
			for (const dec of dd.decorators) {
				collectOneDirective(ctx, dec);
			}
		}
	}
	checkWasmFunctions(ctx, program);
}

// Stamp @include headers on all ImportC symbols in current scope.
// Called after collectDirectives so ctx.includeDirectives is populated.
export function stampHeaderPaths(ctx: CheckerContext): void {
	if (ctx.includeDirectives == "") return;
	const scope = ctx.table.current;
	for (const sym of scope.symbols.values()) {
		if (hasFlag(sym, SymbolFlag.ImportC) && sym.headerPath == "") {
			sym.headerPath = ctx.includeDirectives;
		}
	}
}

// Stamp @import JS module paths on ImportC symbols whose name matches a registry entry.
// Called after collectDirectives so ctx.jsImportRegistry is populated.
export function stampJsModulePaths(ctx: CheckerContext): void {
	if (ctx.jsImportRegistry.length == 0) return;
	const scope = ctx.table.current;
	for (const sym of scope.symbols.values()) {
		if (hasFlag(sym, SymbolFlag.ImportC) && sym.jsModulePath == "") {
			// Look up the extern's nativeName (or declared name) in the registry
			const lookupName = sym.nativeName != "" ? sym.nativeName : sym.name;
			for (const entry of ctx.jsImportRegistry) {
				for (const n of entry.names) {
					if (n == lookupName) {
						sym.jsModulePath = entry.modulePath;
						break;
					}
				}
				if (sym.jsModulePath != "") break;
			}
		}
	}
}

function defineBuiltinConstants(ctx: CheckerContext): void {
	const nanSym = makeSymbol("NaN", SymbolKind.Variable, float64Type(), false);
	nanSym.state = SymbolState.Checked;
	nanSym.builtinKind = BuiltinKind.NaN;
	defineSymbol(ctx.table, nanSym);
	const infSym = makeSymbol("Infinity", SymbolKind.Variable, float64Type(), false);
	infSym.state = SymbolState.Checked;
	infSym.builtinKind = BuiltinKind.Infinity;
	defineSymbol(ctx.table, infSym);
}

// ===== Unified Prelude Loading (reference parity: single pipeline) =====

// Resolution mirrors src/module/resolver.ms: backend-specific extension FIRST
// so per-target preludes (e.g., struct.jms for JS) win over the generic .ms.
function preludeSource(stdSpecifier: string, stdPath: string, backendExt: string): { path: string, source: string } {
	const base = stdPath + "/" + stdSpecifier.slice(4, stdSpecifier.length);
	let src = try readFile(base + backendExt) catch "";
	let resolvedPath = base + backendExt;
	if (src.length == 0) {
		src = try readFile(base + ".ms") catch "";
		resolvedPath = base + ".ms";
	}
	if (src.length == 0) {
		src = try readFile(base + "/index" + backendExt) catch "";
		resolvedPath = base + "/index" + backendExt;
	}
	// WASM fallback to .cms (WASM is still C backend, .wms overrides .cms).
	if (src.length == 0 && backendExt == ".wms") {
		src = try readFile(base + "/index.cms") catch "";
		resolvedPath = base + "/index.cms";
	}
	if (src.length == 0) {
		src = try readFile(base + "/index.ms") catch "";
		resolvedPath = base + "/index.ms";
	}
	return { path: resolvedPath, source: src };
}

function loadPreludeOne(ctx: CheckerContext, stdSpecifier: string, stdPath: string, backendExt: string): void {
	const found = preludeSource(stdSpecifier, stdPath, backendExt);
	const resolvedPath = found.path;
	const src = found.source;
	if (ctx.ownModules.has(resolvedPath)) return;
	if (src.length > 0) {
		const pr = parseSource(src, definesForBackend(ctx.defines, backendName(backendOfExtension(backendExt))));
		if (pr.ok) {
			ctx.outOfTree.push(pr.value);
			// modulePath must be set BEFORE sub-module loading so relative
			// imports inside this prelude resolve against the right directory.
			const savedPath = ctx.modulePath;
			ctx.modulePath = resolvedPath;
			ctx.ownModules.add(resolvedPath);
			// Dep-first: sub-modules compile first so their exports are in
			// ExportRegistry when this module's re-exports run.
			loadPreludeSubModules(ctx, pr.value, resolvedPath, stdPath, backendExt);
			ctx.interf = [];
			ctx.interfSet = new HashSet<Symbol>();
			openScope(ctx.table, ScopeKind.Module);
			checkPreludeModule(ctx, pr.value);
			ctx.preludeInterf.set(stdSpecifier, ctx.interf);
			for (const exported of ctx.interf) ctx.preludeExports.add(exported);
			const exports = collectExports(ctx, resolvedPath);
			registerModuleExports(ctx.exportRegistry, resolvedPath, exports);
			const bare = stripModuleExtension(resolvedPath);
			if (bare != resolvedPath) registerModuleExports(ctx.exportRegistry, bare, exports);
			ctx.modulePath = savedPath;
			collectDirectives(ctx, pr.value);
			stampHeaderPaths(ctx);
			stampJsModulePaths(ctx);
			const scope = ctx.table.current;
			for (const sym of scope.symbols.values()) {
				ensureShaped(sym, ctx);
				for (const ov of sym.overloads) {
					ensureShaped(ov, ctx);
				}
			}
			ctx.preludeModuleScopes.set(resolvedPath, moduleScopeSymbols(ctx.table));
			registerModuleCtx(instantiationOf(ctx), resolvedPath, preludeBodyCtx(ctx, resolvedPath));
			closeScope(ctx.table);
			publishPreludeModuleExports(ctx, scope);
		}
	}
}

function publishPreludeModuleExports(ctx: CheckerContext, moduleScope: Scope): void {
	const global = ctx.table.current;
	for (const [key, sym] of moduleScope.symbols.entries()) {
		if (!isExportedBy(ctx, sym)) continue;
		const existing = global.symbols.get(key);
		if (existing == null) {
			global.symbols.set(key, sym);
		} else if (existing != sym && existing.symbolKind == SymbolKind.Function && sym.symbolKind == SymbolKind.Function) {
			for (const ov of [sym, ...sym.overloads]) {
				if (ov != existing && !existing.overloads.includes(ov)) existing.overloads.push(ov);
			}
		} else if (existing != sym) {
			const at = sym.declNode != null ? sym.declNode.location : null;
			addError(ctx, `Duplicate symbol '${sym.name}' exported by two prelude modules`, at != null ? at.line : 0, at != null ? at.column : 0);
		}
	}
}

// Strip the trailing module extension to recover the bare path. The bare
// form is what `resolveImportSourcePath` and relative-import resolution
// produce, so the registry must accept both. Order matters: longer
// suffixes (`/index.ms`) must precede shorter ones (`.ms`) so the
// `/index` form isn't misread as a bare `.ms`.
function stripModuleExtension(path: string): string {
	for (const suffix of ["/index.ms", "/index.cms", "/index.jms", "/index.rms", ".ms", ".cms", ".jms", ".rms"]) {
		if (path.endsWith(suffix)) return path.slice(0, path.byteLength - suffix.byteLength);
	}
	return path;
}

// Resolve a sub-module specifier to (sourcePath, sourceText). Handles both
// relative (`./sub`, `../sub`) and absolute std paths (`std/serialize/json/decode`).
// Returns ("", "") if the file isn't readable. Centralized so both relative
// re-exports and absolute direct imports share the same resolution rules.
function resolvePreludeSubSource(specifier: string, indexDir: string, stdPath: string, backendExt: string): { path: string, source: string } {
	let basePath = "";
	if (specifier.length >= 2 && specifier.charAt(0) == ".") {
		// Relative: resolve against the index file's directory
		let rel = specifier;
		if (rel.length > 2 && rel.slice(0, 2) == "./") {
			rel = rel.slice(2, rel.length);
		}
		basePath = indexDir + "/" + rel;
	} else if (specifier.length > 4 && specifier.slice(0, 4) == "std/") {
		basePath = stdPath + "/" + specifier.slice(4, specifier.length);
	} else {
		return { path: "", source: "" };
	}

	// Collapse `..`/`.` so a prelude sub-module's identity is canonical — matches the
	// loader's module key, so the export-registry dedup (findModuleExports below)
	// recognizes an already-compiled module instead of re-checking it under a divergent
	// path whose symbols then mangle to undefined-symbol link errors.
	basePath = normalize(basePath);

	// Backend-specific first so per-target prelude wins over generic .ms / .cms.
	for (const ext of [backendExt, ".ms", ".cms", "/index" + backendExt, "/index.ms", "/index.cms"]) {
		const path = basePath + ext;
		const src = try readFile(path) catch "";
		if (src.length > 0) return { path, source: src };
	}
	return { path: "", source: "" };
}

// The global import whose source is `path`, or "" when `path` is no prelude module.
function preludeSpecifierOf(path: string, stdPath: string, backendExt: string): string {
	for (const specifier of defaultGlobalImports()) {
		if (!path.startsWith(normalize(stdPath + "/" + specifier.slice(4, specifier.length)))) continue;
		if (normalize(preludeSource(specifier, stdPath, backendExt).path) == path) return specifier;
	}
	return "";
}

// Load prelude sub-modules referenced by:
//   - relative re-exports: `export { X } from "./sub"`
//   - relative direct imports: `import { X } from "./sub"`
//   - absolute direct imports from std/: `import { X } from "std/serialize/json/decode"`
//
// Each sub-module is fully compiled (3 passes) before the parent runs its
// own checking. Exports are registered in ExportRegistry so the parent's
// collectImport resolves macro symbols (kind, body, params) instead of
// falling back to Variable. Reference-aligned: matches the dep-first
// ordering compile.ms's loadPreludeModules uses for the module graph.
//
// Cycle/dedup: skips if subResolved is already in ExportRegistry (compiled
// earlier) — preludes form a DAG, not a tree.
function loadPreludeSubModules(ctx: CheckerContext, program: Node, indexPath: string, stdPath: string, backendExt: string): void {
	if (program.kind != NodeKind.Program) return;
	const pd = program.data as ProgramData;
	const dir = getModuleDir(indexPath);
	if (dir == "") return;

	for (const stmt of pd.programStmts) {
		// Two shapes carry an import specifier we may need to pre-load:
		//   ExportDecl wrapping ImportDecl  →  re-export (`export { X } from`)
		//   ImportDecl directly             →  direct import (`import { X } from`)
		let importDeclNode: Node = null as unknown as Node;
		if (stmt.kind == NodeKind.ExportDecl) {
			const ed = stmt.data as ExportDeclData;
			if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.ImportDecl) {
				importDeclNode = ed.exportedDecl;
			}
		} else if (stmt.kind == NodeKind.ImportDecl) {
			importDeclNode = stmt;
		}
		if (importDeclNode == null) continue;

		const id = importDeclNode.data as ImportDeclData;
		const resolved = resolvePreludeSubSource(id.importSource, dir, stdPath, backendExt);
		const subResolved = resolved.path;
		const subSrc = resolved.source;
		if (subSrc.length == 0) continue;

		// Dedup: if already loaded into the shared registry, skip. Preludes
		// can reference the same module via different paths (e.g., one prelude
		// imports std/serialize/json/decode, another re-exports it relatively).
		if (findModuleExports(ctx.exportRegistry, subResolved) != null) continue;
		const preludeSpecifier = preludeSpecifierOf(subResolved, stdPath, backendExt);
		if (preludeSpecifier != "") {
			loadPreludeOne(ctx, preludeSpecifier, stdPath, backendExt);
			continue;
		}
		const subPr = parseSource(subSrc, definesForBackend(ctx.defines, backendName(backendOfExtension(backendExt))));
		if (!subPr.ok) continue;
		// Recurse: pre-load THIS sub-module's own prelude-resolvable imports
		// before running its 3 passes. Ensures e.g. std/serialize/json/decode's import
		// of std/meta is loaded before std/serialize/json/decode is checked, so its
		// macro body has the type-meta symbols resolved.
		loadPreludeSubModules(ctx, subPr.value, subResolved, stdPath, backendExt);

		// Compile sub-module in a temporary context (separate scope, shared cache)
		const subCtx = createContextWithCache(ctx.table.identCache, ctx.dispatchRegistry);
		subCtx.outOfTree = ctx.outOfTree;
		subCtx.flowNodes = ctx.flowNodes;
		subCtx.outOfTree.push(subPr.value);
		subCtx.extensionRegistry = createExtensionRegistry();
		subCtx.exportRegistry = ctx.exportRegistry;
		subCtx.compilerFuncs = ctx.compilerFuncs;
		// Inject prelude symbols so sub-module can reference them
		for (const sym of ctx.table.current.symbols.values()) {
			addSymbolToScope(subCtx.table.current, sym);
		}
		// Copy parent extensions so sub-module can use string/array methods
		if (ctx.extensionRegistry != null) {
			for (const ext of extensionsOf(ctx.extensionRegistry)) {
				registerExtension(subCtx.extensionRegistry, ext);
			}
		}
		openScope(subCtx.table, ScopeKind.Module);
		subCtx.modulePath = subResolved;
		checkPreludeModule(subCtx, subPr.value);
		ctx.preludeModuleScopes.set(subResolved, moduleScopeSymbols(subCtx.table));
		registerModuleCtx(instantiationOf(ctx), subResolved, preludeBodyCtx(ctx, subResolved));

		const subScope = subCtx.table.current;

		const subExports: ExportedSymInfo[] = [];
		for (const sym of subScope.symbols.values()) {
			if (isExportedBy(subCtx, sym)) {
				subExports.push(buildExportInfo(sym, subCtx.extensionRegistry, subResolved, subCtx));
			}
		}
		registerModuleExports(ctx.exportRegistry, subResolved, subExports);
		// Also register the bare path so collectImport's relative resolution
		// (which strips the extension) hits the same entry.
		const bare = stripModuleExtension(subResolved);
		if (bare != subResolved) {
			registerModuleExports(ctx.exportRegistry, bare, subExports);
		}

		// Also register sub-module extensions into parent context
		if (subCtx.extensionRegistry != null && ctx.extensionRegistry != null) {
			for (const ext of extensionsOf(subCtx.extensionRegistry)) {
				if (ext.sym != null && isExportedBy(subCtx, ext.sym)) {
					registerExtension(ctx.extensionRegistry, ext);
				}
			}
		}
		forgetInstances(subCtx);
	}
}

// Build a prelude context with the std global imports loaded.
// Used by both standalone checkProgram and orchestrator.
// Creates a shared IdentCache (one cache per compilation)
// that must be passed to all module contexts in the same compilation.
//
// BUILD-PERF Phase A1: a disk pack (checker/preludePack.ms) short-circuits the
// whole load on a warm stamp — see the pack module for the lazy AST rules.
export function buildPreludeContext(stdPath: string, defines: DefineTable, backendExt: string = ".cms", dispatchRegistry: DispatchRegistry = createDispatchRegistry()): CheckerContext {
	return asPreludeBuild(backendExt, defines, (parseTable: DefineTable) => buildPreludeUnderDefines(stdPath, backendExt, dispatchRegistry, parseTable)).ctx;
}

// A std module outside the prelude list joins a built prelude as the build loads a submodule: parsed
// for the prelude's backend, its generic instances checked in the prelude module declaring them.
// So a backend tier (the Raiser's .rms) can serve a routine its build checked from another tier.
export function loadPreludeStdModule(ctx: CheckerContext, specifier: string, stdPath: string, backendExt: string): void {
	if (stdPath == "") return;
	asPreludeBuild(backendExt, ctx.defines, (parseTable: DefineTable): void => {
		const pr = parseSource(`import "${specifier}";`, parseTable);
		if (!pr.ok) return;
		const current = ctx.table.current;
		ctx.table.current = globalScope(ctx.table);
		try {
			asPreludeUnit(ctx, (): void => loadPreludeSubModules(ctx, pr.value, stdPath + "/core/index" + backendExt, stdPath, backendExt));
		} finally {
			ctx.table.current = current;
		}
	});
}

export function checkPreludeFromSource(stdPath: string, backendExt: string, defines: DefineTable): CheckerContext {
	return asPreludeBuild(backendExt, defines, (parseTable: DefineTable) => checkPreludeSource(stdPath, backendExt, parseTable));
}

function asPreludeBuild<T>(backendExt: string, defines: DefineTable, check: (parseTable: DefineTable) => T): T {
	_preludeBuilds++;
	defer _preludeBuilds--;
	return check(definesForBackend(defines, backendName(backendOfExtension(backendExt))));
}

function buildPreludeUnderDefines(stdPath: string, backendExt: string, dispatchRegistry: DispatchRegistry, defines: DefineTable): SharedPrelude {
	const packKey = preludePackKey(stdPath, backendExt, defines);
	const packStamp = preludePackStamp(stdPath);
	const duMark = duVariantMark();
	const outerCtors = startCtorCapture();
	const outerDispatch = startDispatchCapture(dispatchRegistry);
	const tables: PreludeTables = {
		duVariants: [],
		ctorRoutines: [],
		dispatch: { classSyms: [], methodNames: [], methodSyms: [] },
	};
	let ctx: CheckerContext | null = null;
	let packed = false;
	try {
		const loaded = tryLoadPreludePack(packKey, packStamp, dispatchRegistry);
		packed = loaded != null;
		ctx = loaded ?? checkPreludeSource(stdPath, backendExt, defines, dispatchRegistry);
	} finally {
		tables.dispatch = endDispatchCapture(dispatchRegistry, outerDispatch);
		tables.ctorRoutines = endCtorCapture(outerCtors);
		tables.duVariants = duVariantsFrom(duMark);
	}
	if (ctx == null) throw new Error("internal: prelude build produced no context");
	ctx.defines = defines;
	// Always write (best-effort): the pack captures whatever scope the fresh
	// check produced — including its silently-ignored baseCtx errors (e.g. the
	// pre-existing `Map.set` unresolved-extension diagnostics); the key already
	// covers every input file, so a broken-environment pack can't go stale.
	if (!packed) writePreludePack(packKey, packStamp, ctx, tables);
	ctx.preludeDispatchRecords = tables.dispatch;
	return { ctx, tables, owned: null };
}

export function createGraphPreludeContext(dispatchRegistry: DispatchRegistry = createDispatchRegistry()): CheckerContext {
	const ctx = createContextWithCache(createIdentCache(), dispatchRegistry);
	ctx.extensionRegistry = createExtensionRegistry();
	return ctx;
}

function checkPreludeSource(stdPath: string, backendExt: string, defines: DefineTable, dispatchRegistry: DispatchRegistry = createDispatchRegistry()): CheckerContext {
	const imps = defaultGlobalImports();
	const ctx = createContextWithCache(createIdentCache(), dispatchRegistry);
	ctx.defines = defines;
	ctx.extensionRegistry = createExtensionRegistry();
	const stdRoot = stdPath != "" ? stdPath : join(cwd(), "std");
	ctx.stdRoot = stdRoot;
	defineBuiltinConstants(ctx);
	asPreludeUnit(ctx, (): void => {
		for (const imp of imps) loadPreludeOne(ctx, imp, stdRoot, backendExt);
	});
	forgetInstances(ctx);
	return ctx;
}

// Prelude modules are checked against each other only: a generic instance's body is checked in the
// prelude module declaring the generic, never in a build module of the same path, and quote names
// count from zero.
function asPreludeUnit(ctx: CheckerContext, load: () => void): void {
	const st = instantiationOf(ctx);
	const outerGensym = beginGensymUnit(st);
	const buildModules = st.modules;
	st.modules = createModuleCtxRegistry();
	for (const path of ctx.preludeModuleScopes.keys()) registerModuleCtx(st, path, preludeBodyCtx(ctx, path));
	try {
		load();
	} finally {
		st.modules = buildModules;
		rewindTemplateGensym(st, outerGensym);
	}
}

// Inject exported prelude symbols and converters into a module context.
function injectPreludeExports(ctx: CheckerContext, preludeCtx: CheckerContext): void {
	// With shared IdentCache, nameIds are already consistent across all contexts
	// in the same compilation. Map iteration preserves insertion order.
	for (const sym of globalScope(preludeCtx.table).symbols.values()) {
		if (isPreludeExport(preludeCtx, sym)) {
			addSymbolToScope(ctx.table.current, sym);
			if (hasFlag(sym, SymbolFlag.Converter)) addRuntimeConverter(ctx, sym);
			// Exported converters join the pair table at tier 2 so local decls and
			// explicit imports shadow them.
			const ctt = macroDeclOf(sym) != null ? preludeCtx.converterTargetTypes.get(sym) : null;
			if (ctt != null) {
				ctx.converterTargetTypes.set(sym, ctt);
				registerConverter(ctx, sym, 2, 0, 0);
			}
		}
	}
}

export function injectPrelude(ctx: CheckerContext, preludeCtx: CheckerContext): void {
	// A `@compilerFunc` routine is reachable by name from every module a
	// synthesized call lands in, whether or not the declaring module exported it —
	// so the table travels whole, like the reference keeps it on the module graph.
	ctx.compilerFuncs = preludeCtx.compilerFuncs;
	injectPreludeExports(ctx, preludeCtx);
	if (preludeCtx.includeDirectives != "") {
		if (ctx.includeDirectives != "") ctx.includeDirectives = ctx.includeDirectives + "\n";
		ctx.includeDirectives = ctx.includeDirectives + preludeCtx.includeDirectives;
	}
	// NOTE: compileDirectives are NOT merged per-module. They are processed once
	// from the prelude context in cmdBuildC. Module-level DCE filters dead modules'
	// @compile objects at the compile.ms level.
	if (preludeCtx.compilerFlags != "") {
		ctx.compilerFlags = appendFlag(ctx.compilerFlags, preludeCtx.compilerFlags);
	}
	// Build target inherited from prelude. Per-module ctx needs this so
	// target-conditional code (`when`) can be
	// evaluated against the correct target without threading opts through
	// the checker API.
	ctx.targetOs = preludeCtx.targetOs;
	ctx.targetInfo = preludeCtx.targetInfo;
	ctx.defines = preludeCtx.defines;
	ctx.appMode = preludeCtx.appMode;
	ctx.strictNullChecks = preludeCtx.strictNullChecks;
	// @passL/@link go directly to global linkState — no per-module merge needed
}

export function promoteModuleIntoPrelude(preludeCtx: CheckerContext, ctx: CheckerContext): void {
	if (isSharedPrelude(preludeCtx)) {
		addFatalError(ctx, `internal: ${ctx.modulePath} would be promoted into the prelude every build shares`, 0, 0);
		return;
	}
	for (const sym of ctx.table.current.symbols.values()) {
		if (!isExportedBy(ctx, sym)) continue;
		addSymbolToScope(preludeCtx.table.current, sym);
		preludeCtx.preludeExports.add(sym);
		if (macroDeclOf(sym) == null) continue;
		const ctt = ctx.converterTargetTypes.get(sym);
		if (ctt != null) preludeCtx.converterTargetTypes.set(sym, ctt);
	}
	if (ctx.extensionRegistry == null || preludeCtx.extensionRegistry == null) return;
	const exts = extensionsOf(ctx.extensionRegistry);
	let ei = 0;
	while (ei < exts.length) {
		const ext = exts[ei];
		if (ext.sym != null && isExportedBy(ctx, ext.sym)) {
			registerExtension(preludeCtx.extensionRegistry, ext);
		}
		ei = ei + 1;
	}
}

export function buildGlobalImportsLayer(identCache: IdentCache, checked: CheckerContext[]): CheckerContext {
	const layer = createContextWithCache(identCache,
		checked.length > 0 ? checked[0].dispatchRegistry : createDispatchRegistry());
	layer.extensionRegistry = createExtensionRegistry();
	for (const ctx of checked) promoteModuleIntoPrelude(layer, ctx);
	return layer;
}

export function bindModulePassesFrom(modulePath: string, ctx: CheckerContext): string[] {
	const refused: string[] = [];
	for (const pass of modulePasses()) {
		if (pass.modulePath != modulePath) continue;
		let found: Symbol | null = null;
		for (const e of collectExports(ctx, modulePath)) {
			if (e.name == pass.macro && e.sym.symbolKind == SymbolKind.Macro) found = e.sym;
		}
		pass.sym = found;
		pass.state = found != null ? ModulePassState.Bound : ModulePassState.Broken;
		if (found == null) refused.push(`globalImports names modulePass '${pass.macro}', but this module exports no macro '${pass.macro}'`);
	}
	return refused;
}

export function promoteStdModuleIntoPrelude(preludeCtx: CheckerContext, ctx: CheckerContext, specifier: string, injectedIncludes: string, injectedFlags: string): void {
	if (ctx.extensionRegistry != null && preludeCtx.extensionRegistry != null) {
		for (const ext of extensionsOf(ctx.extensionRegistry)) {
			if (ext.sym != null && hasFlag(ext.sym, SymbolFlag.Exported)) registerExtension(preludeCtx.extensionRegistry, ext);
		}
	}
	if (specifier == "") return;
	for (const sym of ctx.interf) {
		ensureShaped(sym, ctx);
		for (const ov of sym.overloads) ensureShaped(ov, ctx);
	}
	promoteModuleIntoPrelude(preludeCtx, ctx);
	preludeCtx.preludeInterf.set(specifier, ctx.interf);
	preludeCtx.includeDirectives = appendDirectiveLines(preludeCtx.includeDirectives, ownDirectives(ctx, ctx.includeDirectives, injectedIncludes));
	const ownFlags = ownDirectives(ctx, ctx.compilerFlags, injectedFlags);
	if (ownFlags != "") preludeCtx.compilerFlags = appendFlag(preludeCtx.compilerFlags, ownFlags);
	preludeCtx.compileDirectives = appendDirectiveLines(preludeCtx.compileDirectives, ctx.compileDirectives);
}

function ownDirectives(ctx: CheckerContext, full: string, injected: string): string {
	if (!full.startsWith(injected)) throw new Error(`internal: ${ctx.modulePath} lost the prelude directives injected into it`);
	return full.slice(injected.length, full.length).trimStart();
}

function appendDirectiveLines(lines: string, more: string): string {
	if (more == "") return lines;
	return lines == "" ? more : lines + "\n" + more;
}

let _pendingSeedSymbols: NamedSymbol[] = [];
let _pendingSeedExtensions: ExtensionMethod[] = [];

export function registerSeedSymbols(syms: NamedSymbol[], exts: ExtensionMethod[]): void {
	_pendingSeedSymbols = syms;
	_pendingSeedExtensions = exts;
}

export function clearSeedSymbols(): void {
	_pendingSeedSymbols = [];
	_pendingSeedExtensions = [];
}

function drainSeedSymbols(ctx: CheckerContext): void {
	const table = ctx.table;
	for (const seed of _pendingSeedSymbols) {
		const innerNameId = getIdentId(table.identCache, seed.name);
		if (!table.current.symbols.has(innerNameId)) {
			table.current.symbols.set(innerNameId, seed.sym);
		}
	}
	for (const ext of _pendingSeedExtensions) {
		registerExtension(ctx.extensionRegistry, reexportExt(ext, ext.methodName, ext.sourcePath, ext.sym!, 0));
	}
	_pendingSeedSymbols = [];
	_pendingSeedExtensions = [];
}

// Single internal entry point for all checkProgram variants.
function checkProgramCore(
	program: Node,
	preludeCtx: CheckerContext,
	registry: ExportRegistry | null,
	graph: ModuleGraph | null,
	mod: Module | null,
	cancelCtx: CancelCtx | null,
	cancelVersion: int32,
	adoptedDecls: HashMap<Node, Symbol> | null,
	applyModulePasses: boolean = false,
	dispatchRegistry: DispatchRegistry | null = null,
): CheckerContext {
	return finishModuleCheck(bindModuleForCheck(program, registry, graph, mod, preludeCtx, cancelCtx, cancelVersion, adoptedDecls, null, applyModulePasses, null, dispatchRegistry));
}

export interface BoundModule {
	ctx: CheckerContext;
	program: Node;
	moduleNames: Node[];
	gensymMark: int32;
}

// A module reads the exported prelude and globalImports extensions through their shared
// layers, as an importer reads a module's interface, instead of copying them per bind.
export function importedExtensionRegistry(preludeCtx: CheckerContext, globalImports: CheckerContext | null): ExtensionRegistry {
	let layer: ExtensionRegistry | null = preludeCtx.extensionRegistry != null ? exportedExtensionLayer(preludeCtx.extensionRegistry, null) : null;
	if (globalImports != null && globalImports.extensionRegistry != null) layer = exportedExtensionLayer(globalImports.extensionRegistry, layer);
	return layer != null ? createLayeredExtensionRegistry(layer) : createExtensionRegistry();
}

// Every context that resolves a module's declarations sees the names its check sees: a dependency's exports
// registered ahead of its check resolve the same annotations, or a class field typed by a prelude class is unknown.
export function openModuleScope(ctx: CheckerContext, preludeCtx: CheckerContext, globalImports: CheckerContext | null): void {
	ctx.extensionRegistry = importedExtensionRegistry(preludeCtx, globalImports);
	injectPrelude(ctx, preludeCtx);
	if (globalImports != null) injectPreludeExports(ctx, globalImports);
	ctx.preludeCtx = preludeCtx;  // friend modules — access private prelude symbols during instantiation
	ctx.globalImportsCtx = globalImports;
	const consoleClass = lookupSymbol(ctx.table, "console");
	if (consoleClass != null) {
		const consoleGlobal = makeSymbol("console", SymbolKind.Variable, consoleClass.symbolType, false);
		defineSymbol(ctx.table, consoleGlobal);
		consoleGlobal.state = SymbolState.Shaped;
	}
	const promiseClass = lookupSymbol(ctx.table, "Promise");
	if (promiseClass != null) {
		const promiseGlobal = makeSymbol("Promise", SymbolKind.Variable, promiseClass.symbolType, false);
		defineSymbol(ctx.table, promiseGlobal);
		promiseGlobal.state = SymbolState.Shaped;
	}
	defineBuiltinConstants(ctx);
	openScope(ctx.table, ScopeKind.Module);
}

export function bindModuleForCheck(
	program: Node,
	registry: ExportRegistry | null,
	graph: ModuleGraph | null,
	mod: Module | null,
	preludeCtx: CheckerContext,
	cancelCtx: CancelCtx | null,
	cancelVersion: int32,
	adoptedDecls: HashMap<Node, Symbol> | null,
	adoptStmt: ((stmt: Node) => void) | null,
	applyModulePasses: boolean,
	globalImports: CheckerContext | null = null,
	dispatchRegistry: DispatchRegistry | null = null,
	routines: HostRoutines | null = null,
): BoundModule {
	// Use shared IdentCache from prelude (one cache per compilation)
	const sharedCache = preludeCtx.table.identCache;
	const ctx = graph != null && mod != null
		? createModuleContextWithCache(graph, mod, sharedCache)
		: createContextWithCache(sharedCache, dispatchRegistry ?? copyDispatchRegistry(preludeCtx.dispatchRegistry));
	ctx.routines = routines;
	if (dispatchRegistry != null && ctx.dispatchRegistry != dispatchRegistry) throw new Error("internal: module graph and checker have different dispatch owners");
	if ((graph != null && mod != null) || dispatchRegistry != null) {
		const records = preludeCtx.preludeDispatchRecords;
		if (records != null) replayDispatchRecords(ctx.dispatchRegistry, records);
		else if (ctx.dispatchRegistry != preludeCtx.dispatchRegistry &&
			preludeCtx.dispatchRegistry.entries.length > 0) {
			throw new Error("internal: prelude dispatch has no compilation seed");
		}
	}
	if (registry != null) ctx.exportRegistry = registry;  // override empty default with caller's registry
	if (cancelCtx != null) { ctx.cancelCtx = cancelCtx; ctx.cancelVersion = cancelVersion; }
	if (adoptedDecls != null) ctx.adoptedDecls = adoptedDecls;
	ctx.adoptStmt = adoptStmt;
	openModuleScope(ctx, preludeCtx, globalImports);
	drainSeedSymbols(ctx);
	const st = instantiationOf(ctx);
	const outerGensym = beginGensymUnit(st);
	if (applyModulePasses) callApplyModulePasses(ctx, program);
	const moduleNames = bindProgram(ctx, program);
	const gensymMark = templateGensymMark(st);
	rewindTemplateGensym(st, outerGensym);
	return { ctx, program, moduleNames, gensymMark };
}

export function finishModuleCheck(bound: BoundModule): CheckerContext {
	const ctx = bound.ctx;
	const program = bound.program;
	const st = instantiationOf(ctx);
	const outerGensym = beginGensymUnit(st);
	rewindTemplateGensym(st, bound.gensymMark);
	const visibleInCheck = !isEngineCheckMode();
	if (visibleInCheck) enterModuleCheck(st, ctx.modulePath, ctx);
	try {
		checkBoundProgram(ctx, program, bound.moduleNames);
	} finally {
		if (visibleInCheck) leaveModuleCheck(st, ctx.modulePath);
	}
	settleCtorSunkParams();
	rewindTemplateGensym(st, outerGensym);
	collectDirectives(ctx, program);
	if (!isEngineCheckMode()) stampHeaderPaths(ctx);
	stampJsModulePaths(ctx);
	analyzeParamMutations(ctx, program);
	prepareResultReach(ctx);
	runDeferredEffectChecks(ctx, program);
	checkViewBorrows(ctx, program);
	checkMovesIn(ctx, program);
	listMovePaths(ctx, program);
	checkPointerEscapes(ctx, program);
	ctx.errors = inSourceOrder(ctx.errors);
	// Register this module's ctx so later cross-module generic instantiation can
	// re-check cloned bodies in THIS module's scope (resolving private consts,
	// helper functions, etc.).
	if (!isEngineCheckMode() && !sharedPreludeOwns(ctx.preludeCtx, ctx.modulePath) && !isCancelled(ctx.cancelCtx, ctx.cancelVersion)) registerModuleCtx(st, ctx.modulePath, ctx);
	return ctx;
}

function inSourceOrder(errors: CheckerError[]): CheckerError[] {
	let sorted = true;
	for (let i = 1; i < errors.length && sorted; i += 1) sorted = !positionBefore(errors[i], errors[i - 1]);
	if (sorted) return errors;
	const order: int32[] = [];
	for (let i = 0; i < errors.length; i += 1) order.push(i);
	order.sort((a: int32, b: int32): number => positionBefore(errors[a], errors[b]) ? -1 : positionBefore(errors[b], errors[a]) ? 1 : a - b);
	return order.map((i: int32): CheckerError => errors[i]);
}

function positionBefore(a: CheckerError, b: CheckerError): boolean {
	return a.line < b.line || (a.line == b.line && a.column < b.column);
}

// ===== Public API =====

interface SharedPrelude {
	ctx: CheckerContext;
	tables: PreludeTables;
	owned: HashSet<string> | null;
}

let _preludeCtxByKey: Map<string, SharedPrelude> = new Map<string, SharedPrelude>();
let _preludeBuilds = 0;
const _preludeKeysBuilding = new Set<string>();

export function preludeBuilding(): boolean {
	return _preludeBuilds > 0;
}

export function preludeContextFor(stdPath: string, backendExt: string, defines: DefineTable, dispatchRegistry: DispatchRegistry = createDispatchRegistry()): CheckerContext {
	const key = preludePackKey(stdPath, backendExt, defines);
	let shared = _preludeCtxByKey.get(key);
	if (shared == null) {
		if (_preludeKeysBuilding.has(key)) throw new Error(`internal: the ${backendExt} prelude of ${stdPath} was asked for while it was being built`);
		_preludeKeysBuilding.add(key);
		defer _preludeKeysBuilding.delete(key);
		const built = heldForProcess(() => asPreludeBuild(backendExt, defines, (parseTable: DefineTable) => buildPreludeUnderDefines(stdPath, backendExt, createDispatchRegistry(), parseTable)));
		_preludeCtxByKey.set(key, built);
		shared = built;
	}
	replayPreludeTables(shared.tables, dispatchRegistry);
	const view = packContentView(shared.ctx, dispatchRegistry);
	view.stdRoot = stdPath;
	view.defines = defines;
	return view;
}

// The modules the prelude every build shares loaded as default global imports, which a build
// never checks on its own. Such a module checked on its own keeps its diagnostics, while
// generics the prelude declares in it still instantiate against the prelude's copy. A module
// those import is checked and registered by a build that imports it, so it is not owned here.
export function sharedPreludeOwns(prelude: CheckerContext | null, modulePath: string): boolean {
	if (prelude == null) return false;
	for (const shared of _preludeCtxByKey.values()) {
		if (shared.ctx.table != prelude.table) continue;
		if (shared.owned == null) shared.owned = preludeModulePaths(shared.ctx);
		return shared.owned!.has(modulePath);
	}
	return false;
}

function preludeModulePaths(prelude: CheckerContext): HashSet<string> {
	const owned = new HashSet<string>();
	for (const specifier of defaultGlobalImports()) {
		const members = prelude.preludeInterf.get(specifier);
		if (members == null) continue;
		for (const sym of members) {
			if (sym.modulePath != "" && (prelude.ownModules.has(sym.modulePath) || !prelude.preludeModuleScopes.has(sym.modulePath))) owned.add(sym.modulePath);
		}
	}
	return owned;
}

export function isSharedPrelude(ctx: CheckerContext): boolean {
	for (const shared of _preludeCtxByKey.values()) {
		if (shared.ctx.table == ctx.table) return true;
	}
	return false;
}

function packContentView(shared: CheckerContext, dispatchRegistry: DispatchRegistry): CheckerContext {
	const view = createContextWithCache(shared.table.identCache, dispatchRegistry);
	view.preludeDispatchRecords = shared.preludeDispatchRecords;
	view.table = shared.table;
	view.outOfTree = shared.outOfTree;
	view.flowNodes = shared.flowNodes;
	view.extensionRegistry = shared.extensionRegistry;
	view.compilerFuncs = shared.compilerFuncs;
	view.includeDirectives = shared.includeDirectives;
	view.compileDirectives = shared.compileDirectives;
	view.compilerFlags = shared.compilerFlags;
	view.converterTargetTypes = shared.converterTargetTypes;
	view.preludeInterf = shared.preludeInterf;
	view.preludeExports = shared.preludeExports;
	view.preludeModuleScopes = shared.preludeModuleScopes;
	view.interf = shared.interf;
	view.interfSet = shared.interfSet;
	view.interfNames = shared.interfNames;
	view.importSet = shared.importSet;
	view.shadowedImports = shared.shadowedImports;
	return view;
}

// Discover the stdPath from the compiler's install location so prelude
// (console, print, Result, etc.) loads for `msc check` regardless of cwd.
export function standalonePreludeCtx(backendExt: string = ".cms"): CheckerContext {
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "";
	return preludeContextFor(stdPath, backendExt, createDefineTable());
}

// Convenience wrapper — creates empty registry. For inline tests and CLI tools
// that don't need cross-module resolution.
export function checkProgram(program: Node, dispatchRegistry: DispatchRegistry | null = null): CheckerContext {
	// Phase 8a POC: expose outer Program to @comptime evaluator so it can
	// see module-level FunctionDecls/ImportDecls beyond the @comptime body.
	setOuterProgramForComptime(program);
	return checkProgramCore(program, standalonePreludeCtx(), null, null, null, null, 0, null, false, dispatchRegistry);
}

export function checkProgramOnPrelude(program: Node, preludeCtx: CheckerContext, dispatchRegistry: DispatchRegistry | null = null): CheckerContext {
	setOuterProgramForComptime(program);
	return checkProgramCore(program, preludeCtx, null, null, null, null, 0, null, false, dispatchRegistry);
}

export function checkProgramJs(program: Node): CheckerContext {
	setOuterProgramForComptime(program);
	return checkProgramCore(program, standalonePreludeCtx(".jms"), null, null, null, null, 0, null);
}

export function checkProgramWithRegistry(program: Node, registry: ExportRegistry, graph: ModuleGraph, mod: Module, preludeCtx: CheckerContext): CheckerContext {
	setOuterProgramForComptime(program);
	// Spike 2: expose full multi-module context so @comptime evaluator's inner
	// check can resolve cross-module imports via the same registry/graph.
	setOuterCheckContext(registry, graph, mod, preludeCtx);
	return checkProgramCore(program, preludeCtx, registry, graph, mod, null, 0, null);
}

export function checkProgramWithRegistryCancellable(
	program: Node, registry: ExportRegistry,
	graph: ModuleGraph, mod: Module,
	preludeCtx: CheckerContext,
	cancelCtx: CancelCtx, cancelVersion: int32,
	adoptedDecls: HashMap<Node, Symbol> | null = null,
	applyModulePasses: boolean = false
): CheckerContext {
	return checkProgramCore(program, preludeCtx, registry, graph, mod, cancelCtx, cancelVersion, adoptedDecls, applyModulePasses);
}

// Register callbacks at module load time
registerCheckStmt((ctx: CheckerContext, node: Node): void => { checkStmt(ctx, node); });
registerCheckLocalInstance((ctx: CheckerContext, node: Node, declared: (sym: Symbol) => void): Symbol | null => { return checkLocalInstance(ctx, node, declared); });
registerCheckActorInstance((ctx: CheckerContext, node: Node, declared: (sym: Symbol) => void): Symbol => { return checkActorInstance(ctx, node, declared); });
registerCheckFunctionBody((ctx: CheckerContext, sym: Symbol, params: string[], body: Node, paramLocs: SourceLocation[] | null): Symbol[] => { return checkFunctionBody(ctx, sym, params, body, paramLocs); });
registerDemandReturn(demandReturnType);
registerDemandBinding(demandBindingType);
registerDemandField(demandFieldType);
registerSelfReadType(selfReadType);
registerUndefinedVariableMessage(undefinedVariableMessage);

// ===== Tests =====

export function checkSource(input: string): CheckerContext {
	const pr = parseSource(input, createDefineTable());
	if (!pr.ok) return createContext();
	return checkProgram(pr.value);
}

function checkOk(input: string): boolean {
	const ctx = checkSource(input);
	return !hasErrors(ctx);
}

function checkErrors(input: string): number {
	const ctx = checkSource(input);
	return errorCount(ctx);
}

test "a check outside a module graph hands compile-time evaluation no other compilation's modules" {
	for (const js of [false, true]) {
		setOuterCheckContext(createExportRegistry(), createModuleGraph(), createModule("/other/main.ms"), standalonePreludeCtx());
		const pr = parseSource("const x = 1;", createDefineTable());
		assert pr.ok;
		if (js) checkProgramJs(pr.value);
		else checkProgram(pr.value);
		const outer = getComptimeOuterCtx()!;
		assert outer.program == pr.value;
		assert outer.registry == null && outer.graph == null && outer.module == null && outer.preludeCtx == null;
	}
}

test "the shared prelude is kept per define set, as its pack is, and the same defines reuse it" {
	const std = resolveRuntimeDir() != "" ? join(resolveRuntimeDir(), "std") : "";
	const none = createDefineTable();
	const _first = preludeContextFor(std, ".cms", none);
	const kept = _preludeCtxByKey.size;
	const reused = _preludeCtxByKey.get(preludePackKey(std, ".cms", none));
	const _again = preludeContextFor(std, ".cms", createDefineTable());
	assert _preludeCtxByKey.size == kept;
	assert _preludeCtxByKey.get(preludePackKey(std, ".cms", none)) == reused;
	const solana = createDefineTable();
	defineBuildSymbol(solana, "solana", "true");
	const _other = preludeContextFor(std, ".cms", solana);
	assert _preludeCtxByKey.size == kept + 1;
}

test "variable decl" {
	assert checkOk("const x = 1;");
	assert checkOk("let y = 2;");
	assert checkOk("var z = 3;");
}

test "variable use" { assert checkOk("const x = 1; const y = x;"); }

test "undefined variable" {
	assert !checkOk("const x = y;");
	assert checkErrors("const x = y;") == 1;
}

test "pattern default is checked" {
	assert !checkOk("const p = { x: 1 }; const { x = zzz } = p;");
	assert !checkOk("const a = [1]; const [q = zzz] = a;");
}

test "function scope" { assert checkOk("function foo(a, b) { const x = a; }"); }

test "forward reference" { assert checkOk("const x = foo; function foo() { return 1; }"); }

test "block scope" { assert checkOk("const x = 1; if (true) { const y = x; }"); }

test "nested scope isolation" { assert !checkOk("if (true) { const y = 1; } const z = y;"); }

test "break in loop" { assert checkOk("while (true) { break; }"); }

test "break outside loop" { assert !checkOk("break;"); }

test "continue in loop" { assert checkOk("for (let i = 0; i < 10; i++) { continue; }"); }

test "continue outside loop" { assert !checkOk("continue;"); }

test "for-of binding" { assert checkOk("const items = [1, 2, 3]; for (const item of items) { const x = item; }"); }

test "return in function" { assert checkOk("function foo() { return 1; }"); }

test "return outside function" { assert !checkOk("return 1;"); }

test "class method scope" { assert checkOk("class Foo { bar(x) { return x; } }"); }

function declaredSymbolsNamed(ctx: CheckerContext, name: string): Symbol[] {
	const syms: Symbol[] = [];
	for (const rec of ctx.symRecords) {
		if (rec.isDecl && rec.name == name && rec.sym != null) syms.push(rec.sym!);
	}
	return syms;
}

test "a function declared in a module-level block is checked and callable in that block" {
	for (const open of ["if (true) {", "{", "while (false) {"]) {
		assert checkOk(open + "\n\tfunction g(): int32 { return 7; }\n\tconst r: int32 = g();\n}");
		assert checkErrors(open + "\n\tfunction g(): int32 { const s: string = 1; return 7; }\n}") == 1;
	}
}

test "a second class or actor of one name is checked with its own symbol" {
	for (const src of [
		"class A { x: int32 = 1; }\nclass A { y: string = \"s\"; }",
		"actor A { x: int32 = 1; }\nactor A { y: string = \"s\"; }",
	]) {
		const syms = declaredSymbolsNamed(checkSource(src), "A");
		assert syms.length == 2;
		assert syms[0] != syms[1];
	}
}

test "try-catch param" { assert checkOk("try { const x = 1; } catch (e) { const y = e; }"); }

test "owning self-ref field warns (not errors)" {
	const ctx = checkSource("interface Chain { value: number; next: Chain; }");
	assert errorCount(ctx) == 0;
	assert ctx.errors.length > 0;
}

test "Ptr self-ref field does not warn" {
	const ctx = checkSource("interface Chain2 { value: number; next: Ptr<Chain2>; }");
	assert errorCount(ctx) == 0;
	assert ctx.errors.length == 0;
}

test "arrow function" { assert checkOk("const f = (x) => x;"); }

test "number type" {
	const ctx = checkSource("const x = 42;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "string type" {
	const ctx = checkSource("const s = \"hello\";");
	const sym = lookupSymbol(ctx.table, "s");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.String;
}

test "boolean type" {
	const ctx = checkSource("const b = true;");
	const sym = lookupSymbol(ctx.table, "b");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Boolean;
}

test "null type" {
	const ctx = checkSource("const n = null;");
	const sym = lookupSymbol(ctx.table, "n");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Null;
}

test "arithmetic returns number" {
	const ctx = checkSource("const x = 1 + 2;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "string concat returns string" {
	const ctx = checkSource("const x = \"a\" + \"b\";");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.String;
}

test "comparison returns boolean" {
	const ctx = checkSource("const x = 1 < 2;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Boolean;
}

test "equality returns boolean" {
	const ctx = checkSource("const x = 1 === 2;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Boolean;
}

test "negation returns boolean" {
	const ctx = checkSource("const x = !true;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Boolean;
}

test "unary minus returns number" {
	const ctx = checkSource("const x = -5;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "function has Function type after resolve" {
	const ctx = checkSource("function foo(a, b) { return 1; }");
	const sym = lookupSymbol(ctx.table, "foo");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Function;
	assert sym.symbolType.typeChildren.length == 2;
	assert sym.symbolType.typeNames.length == 2;
}

test "call returns function return type" {
	const ctx = checkSource("function foo(a, b) { return 1; } const x = foo(1, 2);");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	// foo's return type inferred as int32 from body (integer literal → int32)
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "forward reference to function is callable" {
	const ctx = checkSource("const x = foo(1); function foo(a) { return 1; }");
	assert !hasErrors(ctx);
}

test "typed function params resolved" {
	const ctx = checkSource("function add(a: number, b: number): number { return a; }");
	const sym = lookupSymbol(ctx.table, "add");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Function;
	assert sym.symbolType.typeChildren[0].kind == TypeKind.Number;
	assert sym.symbolType.typeChildren[1].kind == TypeKind.Number;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.Number;
}

test "typed function call returns annotated type" {
	const ctx = checkSource("function greet(name: string): string { return name; } const x = greet(\"hi\");");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.String;
}

test "array literal infers element type" {
	const ctx = checkSource("const arr = [1, 2, 3];");
	const sym = lookupSymbol(ctx.table, "arr");
	assert sym != null;
	// Post-flip: a bare array literal infers the reference array T[] = Ref<Array<T>>.
	assert sym.symbolType.kind == TypeKind.Ref;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.Array;
	assert sym.symbolType.typeReturn.typeReturn != null && sym.symbolType.typeReturn.typeReturn.kind == TypeKind.Int32;
}

test "arrow function has Function type" {
	const ctx = checkSource("const f = (x) => x;");
	const sym = lookupSymbol(ctx.table, "f");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Function;
}

test "inferred return type from body" {
	const ctx = checkSource("function foo() { return 42; }");
	const sym = lookupSymbol(ctx.table, "foo");
	assert sym != null;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.Int32;
}

test "annotated return type preserved" {
	const ctx = checkSource("function bar(): string { return \"hi\"; }");
	const sym = lookupSymbol(ctx.table, "bar");
	assert sym != null;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.String;
}

test "arrow infers return type" {
	const ctx = checkSource("const f = (x) => 42;");
	const sym = lookupSymbol(ctx.table, "f");
	assert sym != null;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.Int32;
}

test "string return inferred" {
	const ctx = checkSource("function greet() { return \"hello\"; }");
	const sym = lookupSymbol(ctx.table, "greet");
	assert sym != null;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.String;
}

test "boolean return inferred" {
	const ctx = checkSource("function isOk() { return true; }");
	const sym = lookupSymbol(ctx.table, "isOk");
	assert sym != null;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.Boolean;
}

test "no return infers void" {
	const ctx = checkSource("function noop() { const x = 1; }");
	const sym = lookupSymbol(ctx.table, "noop");
	assert sym != null;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.Void;
}

test "return type mismatch detected" { assert !checkOk("function foo(): number { return \"hello\"; }"); }

test "return type match ok" { assert checkOk("function foo(): number { return 42; }"); }

test "return string match ok" { assert checkOk("function bar(): string { return \"hi\"; }"); }

test "arg type mismatch detected" { assert !checkOk("function add(a: number, b: number): number { return a; } const x = add(\"hi\", 2);"); }

test "arg type match ok" { assert checkOk("function add(a: number, b: number): number { return a; } const x = add(1, 2);"); }

test "numeric widening ok" { assert checkOk("function f(n: number): number { return n; } const x = f(42);"); }

test "two overloads no error" { assert checkOk("function add(a: number, b: number): number { return a; } function add(a: string, b: string): string { return a; }"); }

test "overload different arity no error" { assert checkOk("function f(a: number): number { return a; } function f(a: number, b: number): number { return a; }"); }

test "overload call resolves" {
	const ctx = checkSource("function f(a: number): number { return a; } function f(a: string): string { return a; } const x = f(1);");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Number;
}

test "overload call picks string version" {
	const ctx = checkSource("function f(a: number): number { return a; } function f(a: string): string { return a; } const y = f(\"hi\");");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "y");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.String;
}

test "no match reports error" {
	const ctx = checkSource("function add(a: number, b: number): number { return a; } function add(a: string, b: string): string { return a; } const x = add(true);");
	assert hasErrors(ctx);
}

test "ambiguous call reports error" {
	// Same param types, different return types → ambiguous
	const ctx = checkSource("function f(a: number): number { return a; } function f(a: number): string { return \"hi\"; } const x = f(1);");
	assert hasErrors(ctx);
}

test "arity-based overload resolution" {
	const ctx = checkSource("function f(a: number): number { return a; } function f(a: number, b: number): number { return a; } const x = f(1); const y = f(1, 2);");
	assert !hasErrors(ctx);
}

test "two extension overloads no error" { assert checkOk("function trim(this s: string): string { return s; } function trim(this s: string, ch: string): string { return s; }"); }

test "extension overload call resolves by arity" {
	const ctx = checkSource("function double(this n: number): number { return n; } function double(this n: number, scale: number): number { return n; } const x = double(1); const y = double(1, 2);");
	assert !hasErrors(ctx);
}

test "same-name extensions on different types filter by receiver" {
	// Bug repro: indexOf on string vs number[] — must resolve by receiver type, not pick first match
	const ctx = checkSource("function indexOf(this s: string, sub: string, start: number): number { return 0; } function indexOf(this arr: number[], value: number): number { return 0; } const msg: string = \"hello\"; const idx: number = msg.indexOf(\"world\", 0);");
	assert !hasErrors(ctx);
}

test "same-name extensions array receiver resolves correctly" {
	const ctx = checkSource("function indexOf(this s: string, sub: string, start: number): number { return 0; } function indexOf(this arr: number[], value: number): number { return 0; } const a: number[] = [1, 2, 3]; const idx: number = a.indexOf(42);");
	assert !hasErrors(ctx);
}

test "generic extension matches compatible array receiver" {
	// first<T>(this arr: T[]) called as a.first() — T unifies with number
	const ctx = checkSource("function first<T>(this arr: T[]): T { return arr[0]; } const a: number[] = [1, 2]; const x: number = a.first();");
	assert !hasErrors(ctx);
}

test "extension method registered" {
	const ctx = checkSource("function trim(this s: string): string { return s; }");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "trim");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Function;
}

test "extension method callable as function" {
	const ctx = checkSource("function double(this n: number): number { return n; } const x = double(1);");
	assert !hasErrors(ctx);
}

test "extension on builtin type no error" { assert checkOk("function len(this s: string): number { return 0; }"); }

test "generic function parses ok" { assert checkOk("function wrap<T>(x: T): T { return x; }"); }

test "generic param resolved as GenericParam" {
	const ctx = checkSource("function id<T>(x: T): T { return x; }");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "id");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Function;
	assert sym.symbolType.typeChildren[0].kind == TypeKind.GenericParam;
	assert sym.symbolType.typeReturn != null && sym.symbolType.typeReturn.kind == TypeKind.GenericParam;
}

test "generic call infers return type" {
	const ctx = checkSource("function id<T>(x: T): T { return x; } const n = id(42);");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "n");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "two generic params" {
	const ctx = checkSource("function first<T, U>(a: T, b: U): T { return a; } const x = first(1, \"hi\");");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "generic with annotated return" { assert checkOk("function identity<T>(x: T): T { return x; }"); }

test "wildcard always exhaustive" { assert checkOk("enum Color { Red, Green, Blue } function f(): number { const c = Color.Red; return match (c) { _ => 0 }; }"); }

test "all members covered" { assert checkOk("enum Color { Red, Green, Blue } function f(): number { const c = Color.Red; return match (c) { Color.Red => 1, Color.Green => 2, Color.Blue => 3 }; }"); }

test "missing member errors" { assert !checkOk("enum Color { Red, Green, Blue } function f(): number { const c = Color.Red; return match (c) { Color.Red => 1, Color.Green => 2 }; }"); }

test "binding acts as wildcard" { assert checkOk("enum Color { Red, Green } function f(): number { const c = Color.Red; return match (c) { Color.Red => 1, other => 0 }; }"); }

// ===== Tier 1: Enum Literal Types + Function Overload Signatures =====

test "enum literal type as param accepts match" {
	assert checkOk("enum K { A, B } function f(k: K.A): void {} f(K.A);");
}

test "enum literal type as param rejects other variant" {
	assert !checkOk("enum K { A, B } function f(k: K.A): void {} f(K.B);");
}

test "enum literal type as param accepts general enum arg via subtype" {
	// When the actual arg is a specific literal (K.A), it subtypes to K.A param.
	assert checkOk("enum K { A, B } function expectsA(k: K.A): void {} function g() { expectsA(K.A); }");
}

test "function overload signature with implementation parses" {
	assert checkOk("enum K { A, B } function f(k: K.A): number; function f(k: K.B): number; function f(k: K): number { return 0; } f(K.A); f(K.B);");
}

test "overload resolution prefers enum literal over enum" {
	// Both candidates match; enum literal overload is more specific (Exact vs Subtype).
	// We can't easily observe which won without return-type plumbing, but check doesn't error.
	assert checkOk("enum K { A, B } function f(k: K.A): string; function f(k: K): string { return \"default\"; } f(K.A);");
}

test "phase 5: overload with object literal — matching variant accepted" {
	// The object literal contextually types against the wide impl's union,
	// then scoring picks the specific overload whose param matches exactly.
	assert checkOk(
		"enum K { A, B }\n"
		+ "type Data = { kind: K.A, x: number } | { kind: K.B, y: string };\n"
		+ "function g(k: K.A, d: { x: number }): void;\n"
		+ "function g(k: K.B, d: { y: string }): void;\n"
		+ "function g(k: K, d: { x: number } | { y: string }): void { }\n"
		+ "g(K.A, { x: 42 });\n"
		+ "g(K.B, { y: \"hi\" });\n"
	);
}

test "phase 5: overload with object literal — dispatches to specific when matched" {
	// When the arg pair matches a specific overload, resolvedOverloadIdx
	// should point at that overload, not the wide impl. This is what
	// drives LSP hover / signature help narrowing. (Verification is via
	// successful type-check; the index is observable through LSP tests.)
	assert checkOk(
		"enum K { A, B }\n"
		+ "function g(k: K.A, d: { x: number }): number;\n"
		+ "function g(k: K.B, d: { y: string }): number;\n"
		+ "function g(k: K, d: { x: number } | { y: string }): number { return 0; }\n"
		+ "const r = g(K.A, { x: 42 });\n"
	);
}

test "phase 5: runtime kind falls through to wide impl" {
	// `createNodeAt(node.kind, node.data, loc)`-style callers pass a runtime
	// NodeKind and the wide union data. They should type-check against the
	// wide impl even when specific overloads exist. This is the scenario
	// that broke the previous session's 80-overload attempt.
	assert checkOk(
		"enum K { A, B }\n"
		+ "function g(k: K.A, d: { x: number }): number;\n"
		+ "function g(k: K.B, d: { y: string }): number;\n"
		+ "function g(k: K, d: { x: number } | { y: string }): number { return 0; }\n"
		+ "function caller(k: K, d: { x: number } | { y: string }): number { return g(k, d); }\n"
	);
}

test "overload with wrong enum literal errors" {
	// f is defined to accept only K.A via overload sig, impl takes K but arg K.B must match
	// some signature. Since K.B doesn't match the K.A sig literal, it falls through to K impl.
	assert checkOk("enum K { A, B } function f(k: K.A): string; function f(k: K): string { return \"default\"; } f(K.B);");
}

test "overload sigs without implementation errors" {
	// All-sig-no-impl should fail at the call site with a clear "no implementation" error.
	assert !checkOk("enum K { A, B } function f(k: K.A): string; function f(k: K.B): string; f(K.A);");
}

test "overload sigs with mismatched return types error" {
	// Tier 1 restriction: all sigs must share the impl's return type.
	assert !checkOk("enum K { A, B } function f(k: K.A): number; function f(k: K.B): string; function f(k: K): number { return 0; } f(K.A);");
}

test "overload sig with mismatched arity errors" {
	// Sig arity must match impl arity.
	assert !checkOk("enum K { A, B } function f(k: K.A): void; function f(k: K, extra: number): void { } f(K.A);");
}

test "overload sig with incompatible param type errors" {
	// Sig param type must be assignable to impl param type.
	assert !checkOk("enum K { A, B } function f(k: K.A): void; function f(k: string): void { } f(K.A);");
}

test "enum literal narrows in return position" {
	// Tier 1: function declared to return K.A — `return K.A` narrows to EnumLiteral via expectedType
	assert checkOk("enum K { A, B } function makeA(): K.A { return K.A; }");
}

// ===== Tier 2: String-literal discriminated union narrowing at call sites =====

test "string DU correct variant passes" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void {} f({ kind: \"a\", x: 1 });");
}

test "string DU wrong field for variant errors" {
	// kind="a" matches variant 0 which has field 'x', not 'y'
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void {} f({ kind: \"a\", y: \"wrong\" });");
}

test "string DU unknown discriminant value errors" {
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void {} f({ kind: \"c\", x: 1 });");
}

test "string DU missing discriminant errors" {
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void {} f({ x: 1 });");
}

test "string DU narrowing inside if still works" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { if (s.kind === \"a\") { return s.x; } return 0; }");
}

test "string DU if-narrowing rejects wrong variant field" {
	// Inside if (s.kind === "a"), s.y should error because "a" variant has no "y"
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { if (s.kind === \"a\") { const v = s.y; return 0; } return 0; }");
}

test "string DU if-narrowing allows correct variant field" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): string { if (s.kind === \"b\") { return s.y; } return \"\"; }");
}

test "a module binding read ahead of its statement keeps the narrowing of a call that never returns" {
	const head = "const r: string | null = \"x\" as string | null;\nfunction g(): int32 { return lines + 1; }\nfunction fail(): never { throw new Error(\"no\"); }\n";
	assert checkOk(head + "if (r == null) fail();\nconst lines = r.length;\nconsole.log(g());");
	assert checkOk(head + "if (r == null) { console.log(\"none\"); fail(); }\nconst lines = r.length;\nconsole.log(g());");
	assert !checkOk(head + "if (r == null) { function fail(): void {} fail(); }\nconst lines = r.length;\nconsole.log(g());");
	assert !checkOk(head + "if (r == null) { const fail = (): void => {}; fail(); }\nconst lines = r.length;\nconsole.log(g());");
}

test "string DU subset field outside if is rejected" {
	// Outside a narrowed block, s.x reads reinterpreted bytes when the "b"
	// variant is active — must error demanding discriminant narrowing.
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { return s.x; }");
}

test "string DU match narrows correct variant" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { return match (s.kind) { \"a\" => s.x, _ => 0 }; }");
}

test "string DU match rejects wrong variant field" {
	// Inside match arm "a", s.y should error because "a" variant has no "y"
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { return match (s.kind) { \"a\" => s.y, _ => 0 }; }");
}

test "string DU match stmt narrows" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void { match (s.kind) { \"a\" => { const v = s.x; }, _ => {} }; }");
}

test "string DU match stmt rejects wrong field" {
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void { match (s.kind) { \"a\" => { const v = s.y; }, _ => {} }; }");
}

// ===== Gap 3: Enum-based DU if-narrowing =====

test "enum DU if-narrowing allows correct field" {
	assert checkOk("enum K { A, B } type V = match (kind: K) { K.A => { x: number }, K.B => { y: string } }; function f(v: V): number { if (v.kind === K.A) { return v.x; } return 0; }");
}

test "enum DU if-narrowing rejects wrong field" {
	assert !checkOk("enum K { A, B } type V = match (kind: K) { K.A => { x: number }, K.B => { y: string } }; function f(v: V): number { if (v.kind === K.A) { const bad = v.y; return 0; } return 0; }");
}

// ===== Gap 2: String-literal DU match exhaustiveness =====

test "string DU match missing variant errors" {
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { return match (s.kind) { \"a\" => s.x }; }");
}

test "string DU match all variants exhaustive" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { return match (s.kind) { \"a\" => 1, \"b\" => 2 }; }");
}

test "string DU match wildcard exhaustive" {
	assert checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): number { return match (s.kind) { \"a\" => 1, _ => 0 }; }");
}

test "string DU match stmt missing variant errors" {
	assert !checkOk("type S = { kind: \"a\", x: number } | { kind: \"b\", y: string }; function f(s: S): void { match (s.kind) { \"a\" => {} }; }");
}

function firstAliasError(input: string): string {
	const ctx = checkSource(input);
	if (ctx.errors.length == 0) return "";
	return ctx.errors[0].message;
}

test "an alias that reaches itself through only structural types is refused at its declaration" {
	assert firstAliasError("type X = X;").indexOf("illegal recursion in type 'X'") >= 0;
	assert firstAliasError("type A = B; type B = A;").indexOf("illegal recursion") >= 0;
	assert firstAliasError("type L = L[];").indexOf("illegal recursion in type 'L'") >= 0;
	assert firstAliasError("type T = [number, T];").indexOf("illegal recursion in type 'T'") >= 0;
	assert firstAliasError("type T = [number, [string, T]];").indexOf("illegal recursion in type 'T'") >= 0;
	assert firstAliasError("type F = (x: number) => F;").indexOf("illegal recursion in type 'F'") >= 0;
	assert firstAliasError("type D = distinct D[];").indexOf("illegal recursion in type 'D'") >= 0;
	assert firstAliasError("type G<T> = [T, G<T>];").indexOf("illegal recursion in type 'G'") >= 0;
	assert firstAliasError("type A = [B]; type B = [A];").indexOf("illegal recursion") >= 0;
}

test "an alias that holds itself by value inside a union or tuple is refused as infinite size" {
	assert firstAliasError("type U = U | number;").indexOf("contains itself by value") >= 0;
	assert firstAliasError("type T = [number, T | null];").indexOf("contains itself by value") >= 0;
}

test "an alias that recurses through an object, interface, class or named union stays accepted" {
	assert checkOk("type Json = string | number | Json[];");
	assert checkOk("type Json = string | number | Json[] | null;");
	assert checkOk("type Tree = { v: number, kids: Tree[] };");
	assert checkOk("type Tree = { v: number, parent: Tree | null };");
	assert checkOk("type A = { b: B | null }; type B = { a: A[] };");
	assert checkOk("interface Node { kids: Node[] } type Pair = [number, Node]; type Fn = (n: Node) => Pair;");
	assert checkOk("class N { next: N | null = null; } type Link = [number, N];");
	assert checkOk("type Box<T> = { v: T, next: Box<T> | null };");
	assert checkOk("type F = F[] | number;");
}

// ===== Tier 3: Generic Type Aliases =====

test "declared struct answers generic queries from its members" {
	const ctx = checkSource("class Box<T> { value: T; constructor(v: T) { this.value = v; } } interface Holder<U> { item: U; } class Plain { n: number = 0; next: Plain | null = null; } class Tagged<T> { id: number = 0; } type Pair<V> = { a: V, b: Plain }; function usePlain(p: Plain, h: Holder<number>): void {} function useBox<W>(b: Box<W>): void {}");
	assert !hasErrors(ctx);
	assert hasGenericParams(lookupSymbol(ctx.table, "Box").symbolType);
	assert hasGenericParams(createArray(lookupSymbol(ctx.table, "Box").symbolType));
	assert hasGenericParams(lookupSymbol(ctx.table, "Holder").symbolType);
	assert hasGenericParams(lookupSymbol(ctx.table, "Pair").symbolType);
	assert hasGenericParams(lookupSymbol(ctx.table, "useBox").symbolType);
	assert !hasGenericParams(lookupSymbol(ctx.table, "Plain").symbolType);
	assert !hasGenericParams(lookupSymbol(ctx.table, "Tagged").symbolType);
	assert !hasGenericParams(lookupSymbol(ctx.table, "usePlain").symbolType);
}

test "substitution keeps a declared struct without generic params" {
	const ctx = checkSource("class Plain { n: number = 0; items: number[] = []; next: Plain | null = null; } class Box<T> { value: T; constructor(v: T) { this.value = v; } }");
	assert !hasErrors(ctx);
	const boxSym = lookupSymbol(ctx.table, "Box");
	const plain = unwrapRef(lookupSymbol(ctx.table, "Plain").symbolType);
	assert substituteParams(plain, boxSym.typeParams, [numberType()]) == plain;
	const box = unwrapRef(boxSym.symbolType);
	assert substituteParams(box, boxSym.typeParams, [numberType()]) != box;
}

test "generic type alias simple" {
	assert checkOk("type Box<T> = { value: T }; const b: Box<number> = { value: 42 };");
}

test "generic type alias two params" {
	assert checkOk("type Pair<A, B> = { first: A, second: B }; const p: Pair<number, string> = { first: 1, second: \"hi\" };");
}

test "generic type alias preserves field types" {
	// Verify Box<number> resolves and type-checks the value field
	assert checkOk("type Box<T> = { value: T }; const b: Box<number> = { value: 42 };");
}

test "generic type alias nested" {
	assert checkOk("type Box<T> = { value: T }; type DoubleBox<T> = { inner: Box<T>, extra: number }; const d: DoubleBox<string> = { inner: { value: \"hi\" }, extra: 1 };");
}

test "generic type alias array element" {
	assert checkOk("type Box<T> = { value: T }; const arr: Box<number>[] = [{ value: 1 }, { value: 2 }];");
}

test "non-generic type alias unchanged" {
	// Existing non-generic aliases still work
	assert checkOk("type Num = number; const x: Num = 42;");
}

// ===== Tier 3: Conditional Types =====

// Return-path verification (const-init is not type-checked): the negative
// assert errors only when the alias resolves to the named type.
test "conditional type true branch" {
	// IsNum<number> resolves to string
	assert checkOk("type IsNum<T> = T extends number ? string : boolean; function f(): IsNum<number> { return \"yes\"; }");
	assert !checkOk("type IsNum<T> = T extends number ? string : boolean; function f(): IsNum<number> { return 5; }");
}

test "conditional type false branch" {
	// IsNum<string> resolves to boolean
	assert checkOk("type IsNum<T> = T extends number ? string : boolean; function f(): IsNum<string> { return true; }");
	assert !checkOk("type IsNum<T> = T extends number ? string : boolean; function f(): IsNum<string> { return \"x\"; }");
}

test "conditional type nested" {
	// Check<string> resolves to number via the first branch
	assert checkOk("type Check<T> = T extends string ? number : T extends boolean ? string : void; function f(): Check<string> { return 42; }");
	assert !checkOk("type Check<T> = T extends string ? number : T extends boolean ? string : void; function f(): Check<string> { return \"x\"; }");
}

// ===== Gap 4: infer keyword =====

test "infer extracts array element type" {
	// Unwrap<number[]> resolves to number via Array<infer U>
	assert checkOk("type Unwrap<T> = T extends Array<infer U> ? U : T; function f(): Unwrap<number[]> { return 42; }");
	assert !checkOk("type Unwrap<T> = T extends Array<infer U> ? U : T; function f(): Unwrap<number[]> { return \"x\"; }");
}

test "infer fallback when no match" {
	// Unwrap<string> falls back to T = string
	assert checkOk("type Unwrap<T> = T extends Array<infer U> ? U : T; function f(): Unwrap<string> { return \"hi\"; }");
	assert !checkOk("type Unwrap<T> = T extends Array<infer U> ? U : T; function f(): Unwrap<string> { return 5; }");
}

test "infer with struct field" {
	// UnboxVal<Box<number>> extracts number from Box's value field
	assert checkOk("type Box<T> = { value: T }; type UnboxVal<T> = T extends Box<infer U> ? U : T; function f(): UnboxVal<Box<number>> { return 42; }");
	assert !checkOk("type Box<T> = { value: T }; type UnboxVal<T> = T extends Box<infer U> ? U : T; function f(): UnboxVal<Box<number>> { return \"x\"; }");
}

// ===== Gap 5: Generic constraint enforcement =====

test "generic constraint violated errors" {
	assert !checkOk("type Box<T extends number> = { value: T }; const b: Box<string> = { value: \"hi\" };");
}

test "generic constraint satisfied passes" {
	assert checkOk("type Box<T extends number> = { value: T }; const b: Box<int32> = { value: 42 };");
}

test "non-enum no exhaustiveness check" { assert checkOk("const x = match (42) { 1 => \"one\", _ => \"other\" };"); }

test "match expr returns arm type" {
	const ctx = checkSource("const x = match (1) { 1 => 42, _ => 0 };");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Int32;
}

test "basic not-null check" { assert checkOk("const x = 1; if (x !== null) { const y = x; }"); }

test "reversed null check" { assert checkOk("const x = 1; if (null !== x) { const y = x; }"); }

test "equals null narrows" { assert checkOk("const x = 1; if (x === null) { const y = x; }"); }

test "no narrowing without null check" { assert checkOk("const x = 1; if (x === x) { const y = x; }"); }

test "guard clause narrows after early return" {
	// if (x === null) return; → x should be non-null after
	assert checkOk("function f(x: string): string { if (x === null) return \"\"; const y = x; return y; }");
}

test "guard clause narrows after throw" { assert checkOk("function f(x: string): string { if (x === null) throw \"err\"; return x; }"); }

test "logical AND null check" {
	// x !== null && x > 0 → x is non-null in consequent
	assert checkOk("const x = 1; if (x !== null && x > 0) { const y = x; }");
}

test "type alias resolves to type" {
	const ctx = checkSource("type ID = number;");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "ID");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Number;
}

test "type alias Result resolved" {
	const ctx = checkSource("type MyResult = Result<number, string>;");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "MyResult");
	assert sym != null;
	assert isResult(sym.symbolType);
}

test "generic right-hand distinct creates Distinct wrapper" {
	const ctx = checkSource("type Bits<E> = distinct uint32;");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "Bits");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Distinct;
}

test "int32 into a generic distinct slot is rejected" {
	assert checkErrors("type Bits<E> = distinct uint32; enum F { A, B } function i(): int32 { return 1; } const b: Bits<F> = i();") == 1;
}

test "enum member into a generic distinct slot is rejected" {
	assert !checkOk("type Bits<E> = distinct uint32; enum F { A, B } const b: Bits<F> = F.A;");
}

test "generic distinct instances of different enums do not interconvert" {
	assert !checkOk("type Bits<E> = distinct uint32; enum F { A } enum G { X } function f(x: Bits<F>): void { const y: Bits<G> = x; }");
}

test "int32 into a distinct slot is rejected" {
	assert !checkOk("type M = distinct int32; function i(): int32 { return 1; } const m: M = i();");
}

test "distinct into its base slot is rejected" {
	assert !checkOk("type M = distinct int32; function f(m: M): void { const n: int32 = m; }");
}

test "distinct into a sibling distinct slot is rejected" {
	assert !checkOk("type M = distinct int32; type Ft = distinct int32; function f(m: M): void { const n: Ft = m; }");
}

test "enum member into another enum's slot is rejected" {
	assert !checkOk("enum F { A } enum G { X } const e: F = G.X;");
}

test "enum value into another enum's slot is rejected" {
	assert !checkOk("enum F { A } enum G { X } function f(g: G): void { const e: F = g; }");
}

test "assignment into a distinct slot is rejected" {
	assert !checkOk("type M = distinct int32; function f(m: M, i: int32): void { let n: M = m; n = i; }");
}

test "return into a distinct slot reports once" {
	assert checkErrors("type M = distinct int32; function r(i: int32): M { return i; }") == 1;
}

test "explicit distinct cast still flows into a distinct slot" {
	assert checkOk("type M = distinct int32; const m: M = 5 as M;");
}

test "enum member still flows into its own enum slot" {
	assert checkOk("enum F { A, B } const e: F = F.B;");
}

test "enum value still flows into an int32 slot" {
	assert checkOk("enum F { A, B } function f(x: F): void { const n: int32 = x; }");
}

test "right-hand distinct creates Distinct wrapper" {
	const ctx = checkSource("type UserId = distinct number;");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "UserId");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Distinct;
}

test "distinct rejected inside a generic argument" {
	const ctx = checkSource("type Rows = Array<distinct int32>;");
	assert hasErrors(ctx);
}

test "distinct rejected inside an object type" {
	const ctx = checkSource("type R = { id: distinct int32 };");
	assert hasErrors(ctx);
}

test "variable annotation overrides inference" {
	const ctx = checkSource("const x: string = \"hello\";");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.String;
}

test "class property type resolved" {
	const ctx = checkSource("class Point { x: number; y: string; getX() { return 1; } }");
	assert !hasErrors(ctx);
	const sym = lookupSymbol(ctx.table, "Point");
	assert sym != null;
	assert sym.symbolType.kind == TypeKind.Ref;
}

test "decl with default parses ok" { assert checkOk("function f1(x: number, y: number = 5) { return x; }"); }

test "call with all args" { assert checkOk("function f2(x: number, y: number = 5) { return x; } f2(1, 2);"); }

test "call with default fills missing arg" { assert checkOk("function f3(x: number, y: number = 5) { return x; } f3(1);"); }

test "multiple defaults partial fill" { assert checkOk("function f4(a: number, b: number = 1, c: number = 2) { return a; } f4(0);"); }

test "all defaults omitted" { assert checkOk("function f5(x: number = 10) { return x; } f5();"); }

test "string default" { assert checkOk("function f6(x: string = \"hi\") { return x; } f6();"); }

test "boolean default" { assert checkOk("function f7(x: boolean = true) { return x; } f7();"); }

// ===== Index Signature Tests =====
// `{ [key: K]: V }` is syntactic sugar for HashMap<K, V>. The checker should
// normalize both syntaxes to the same internal Type.

test "index signature declaration parses and checks" {
	assert checkOk("let m: { [key: string]: number };");
}

test "index signature with number key" {
	assert checkOk("let m: { [k: number]: string };");
}

test "index signature normalizes to Map type — structural equivalence" {
	// The core property: both syntaxes produce identical resolved types.
	// We don't assert specific TypeKind or typeName values (those can evolve);
	// we assert that `{ [k: K]: V }` and `HashMap<K, V>` produce structurally
	// identical symbol types. This is the whole point of the feature.
	const ctxA = checkSource("let a: { [key: string]: number };");
	const ctxB = checkSource("let b: HashMap<string, number>;");
	const symA = lookupSymbol(ctxA.table, "a");
	const symB = lookupSymbol(ctxB.table, "b");
	assert symA != null;
	assert symB != null;
	assert symA.symbolType.kind == symB.symbolType.kind;
	assert symA.symbolType.typeName == symB.symbolType.typeName;
	assert symA.symbolType.typeChildren.length == symB.symbolType.typeChildren.length;
}

test "index signature in function parameter" {
	assert checkOk("function f(m: { [key: string]: number }): void { }");
}

test "index signature as function return" {
	assert checkOk("function f(): { [key: string]: number } { return new Map<string, number>(); }");
}

test "index signature with trailing semicolon" {
	assert checkOk("let m: { [key: string]: number; };");
}

test "map literal via index signature target" {
	assert checkOk("const m: { [key: string]: number } = { \"foo\": 1, \"bar\": 2 };");
}

test "map literal via HashMap<K,V> target" {
	assert checkOk("const m: HashMap<string, number> = { \"foo\": 1, \"bar\": 2 };");
}

test "map literal rejects wrong value type" {
	assert !checkOk("const m: { [key: string]: number } = { \"foo\": \"wrong\" };");
}

test "empty map literal" {
	assert checkOk("const m: { [key: string]: number } = {};");
}


// --- Additional index signature edge case tests ---

test "map subscript with variable key" {
	assert checkOk("const m: HashMap<string, number> = new HashMap<string, number>(); m.set(\"a\", 1); const k = \"a\"; const v = m[k];");
}

test "map subscript write with variable key" {
	assert checkOk("const m: HashMap<string, number> = new HashMap<string, number>(); const k = \"a\"; m[k] = 42;");
}

test "index sig in function parameter" {
	assert checkOk("function f(deps: { [key: string]: string }): void { const v = deps[\"foo\"]; }");
}

// NOTE: compound assignment on Map subscript (m[k] += 1) is not supported in v1.
// The read mutation checks leftPartOfAsgn === 0 (skips LHS of assignment),
// and the write mutation only handles operator === "=".
// Users must write: m["k"] = m["k"] + 1; explicitly.
// This is documented, not a bug — compound assignment on Map is a v2 feature.

// ===== Phase 2 flow-graph integration tests =====
//
// Verify that getFlowTypeOfReference actually narrows types end-to-end.
// Parse → bind → check, then find a specific reference in the AST and call
// the flow query with the declared type. The returned type must match the
// narrowed variant (not the full declared union).
//
// These run AFTER the checker pass, so Identifier nodes have resolvedSym
// set. We walk the AST to locate a target reference by structural position
// (no name-based guessing), then query its flowNode.

// Walk function body's statements looking for the first Identifier matching
// `targetName` whose `flowNode` is non-null. Skips declaration sites.
function findFlowRef(root: Node | null, targetName: string): Node {
	if (root == null) return null as unknown as Node;
	// Quick structural check: is this the identifier we want?
	if (root.kind == NodeKind.Identifier) {
		const d = root.data as IdentifierData;
		if (d.name == targetName && root.flowNode != null) return root;
	}
	// Recurse into children per NodeKind. Only the shapes we use in tests.
	let hit: Node = null as unknown as Node;
	match (root.kind) {
		NodeKind.Program => {
			const d = root.data as ProgramData;
			for (const s of d.programStmts) {
				if (hit == null) hit = findFlowRef(s, targetName);
			}
		},
		NodeKind.BlockStmt => {
			const d = root.data as BlockStmtData;
			for (const s of d.statements) {
				if (hit == null) hit = findFlowRef(s, targetName);
			}
		},
		NodeKind.IfStmt => {
			const d = root.data as IfStmtData;
			if (hit == null) hit = findFlowRef(d.condition, targetName);
			if (hit == null) hit = findFlowRef(d.consequent, targetName);
			if (hit == null) hit = findFlowRef(d.alternate, targetName);
		},
		NodeKind.HiddenSubConv | NodeKind.HiddenStdConv => {
			const d = root.data as HiddenStdConvData;
			if (hit == null) hit = findFlowRef(d.convExpr, targetName);
		},
		NodeKind.ExprStmt | NodeKind.HiddenDeref => {
			const d = root.data as ExprStmtData;
			if (hit == null) hit = findFlowRef(d.expr, targetName);
		},
		NodeKind.ReturnStmt => {
			const d = root.data as ReturnStmtData;
			if (hit == null) hit = findFlowRef(d.argument, targetName);
		},
		NodeKind.MemberExpr => {
			const d = root.data as MemberExprData;
			if (hit == null) hit = findFlowRef(d.object, targetName);
		},
		NodeKind.BinaryExpr => {
			const d = root.data as BinaryExprData;
			if (hit == null) hit = findFlowRef(d.left, targetName);
			if (hit == null) hit = findFlowRef(d.right, targetName);
		},
		NodeKind.UnaryExpr => {
			const d = root.data as UnaryExprData;
			if (hit == null) hit = findFlowRef(d.operand, targetName);
		},
		NodeKind.CallExpr => {
			const d = root.data as CallExprData;
			if (hit == null) hit = findFlowRef(d.callee, targetName);
			for (const a of d.arguments) {
				if (hit == null) hit = findFlowRef(a, targetName);
			}
		},
		NodeKind.FunctionDecl => {
			const d = root.data as FunctionDeclData;
			if (hit == null) hit = findFlowRef(d.fnBody, targetName);
		},
		NodeKind.VariableDecl => {
			const d = root.data as VariableDeclData;
			if (hit == null) hit = findFlowRef(d.initializer, targetName);
		},
		NodeKind.WhileStmt => {
			const d = root.data as WhileStmtData;
			if (hit == null) hit = findFlowRef(d.whileCondition, targetName);
			if (hit == null) hit = findFlowRef(d.whileBody, targetName);
		},
		NodeKind.DoWhileStmt => {
			const d = root.data as DoWhileStmtData;
			if (hit == null) hit = findFlowRef(d.doBody, targetName);
			if (hit == null) hit = findFlowRef(d.doCondition, targetName);
		},
		NodeKind.ForStmt => {
			const d = root.data as ForStmtData;
			if (hit == null) hit = findFlowRef(d.forInit, targetName);
			if (hit == null) hit = findFlowRef(d.forCondition, targetName);
			if (hit == null) hit = findFlowRef(d.forUpdate, targetName);
			if (hit == null) hit = findFlowRef(d.forBody, targetName);
		},
		NodeKind.ForOfStmt => {
			const d = root.data as ForOfStmtData;
			if (hit == null) hit = findFlowRef(d.forOfIterable, targetName);
			if (hit == null) hit = findFlowRef(d.forOfBody, targetName);
		},
		NodeKind.ArrayAccess => {
			const d = root.data as ArrayAccessData;
			if (hit == null) hit = findFlowRef(d.array, targetName);
			if (hit == null) hit = findFlowRef(d.index, targetName);
		},
		_ => {},
	};
	return hit;
}

// Find a reference inside a specific consequent/alternate branch of an if.
function findFnBody(program: Node): Node {
	const pd = program.data as ProgramData;
	for (const s of pd.programStmts) {
		if (s.kind == NodeKind.FunctionDecl) {
			const fd = s.data as FunctionDeclData;
			return fd.fnBody;
		}
	}
	return null as unknown as Node;
}

function findIfConsequent(body: Node): Node {
	if (body == null || body.kind != NodeKind.BlockStmt) return null as unknown as Node;
	const bd = body.data as BlockStmtData;
	for (const s of bd.statements) {
		if (s.kind == NodeKind.IfStmt) {
			const ifd = s.data as IfStmtData;
			return ifd.consequent;
		}
	}
	return null as unknown as Node;
}

test "flow: string DU narrowing produces correct variant" {
	const src = "type Shape = { kind: \"circle\", radius: number } | { kind: \"square\", side: number };\n"
		+ "function f(s: Shape): number {\n"
		+ "  if (s.kind === \"circle\") { return s.radius; }\n"
		+ "  return 0;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	// checkProgram runs collect + resolve + bindFlowGraph + check
	checkProgram(program);
	// Locate the `s` reference inside `return s.radius;` (the if consequent)
	const fnBody = findFnBody(program);
	assert fnBody != null;
	const consequent = findIfConsequent(fnBody);
	assert consequent != null;
	const sRef = findFlowRef(consequent, "s");
	assert sRef != null;
	assert sRef.flowNode != null;
	// The checker set resolvedSym + nodeType; declared type = the union
	assert sRef.resolvedSym != null;
	const declared = sRef.resolvedSym.symbolType;
	assert declared != null;
	assert declared.kind == TypeKind.Union;
	// Query the flow — should narrow to the "circle" variant (a struct)
	const narrowed = getFlowTypeOfReference(new FlowMemos(), sRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
	// The "circle" variant has `kind` and `radius` fields
	assert narrowed.typeReturn!.typeNames != null;
	let hasRadius = false;
	for (const fn of narrowed.typeReturn!.typeNames) {
		if (fn == "radius") { hasRadius = true; break; }
	}
	assert hasRadius;
}

test "flow: string DU negative narrowing (else branch)" {
	const src = "type Shape = { kind: \"circle\", radius: number } | { kind: \"square\", side: number };\n"
		+ "function f(s: Shape): number {\n"
		+ "  if (s.kind === \"circle\") { return 1; }\n"
		+ "  return s.side;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	// Find the `s` inside `return s.side;` (after the if, post-else path)
	const fnBody = findFnBody(program);
	assert fnBody != null;
	// The `return s.side` is the second statement in the function body
	const bd = fnBody.data as BlockStmtData;
	assert bd.statements.length >= 2;
	const postReturn = bd.statements[1];
	assert postReturn.kind == NodeKind.ReturnStmt;
	const sRef = findFlowRef(postReturn, "s");
	assert sRef != null;
	assert sRef.flowNode != null;
	const declared = sRef.resolvedSym.symbolType;
	assert declared.kind == TypeKind.Union;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), sRef, declared);
	// After the if-then returns early, `s` is narrowed to NOT "circle" →
	// the "square" variant (only remaining).
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
	assert narrowed.typeReturn!.typeNames != null;
	let hasSide = false;
	for (const fn of narrowed.typeReturn!.typeNames) {
		if (fn == "side") { hasSide = true; break; }
	}
	assert hasSide;
}

test "flow: no narrowing returns declared type" {
	// A plain reference with no conditional context should get the declared type back.
	const src = "function f(x: number): number { return x; }\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	const xRef = findFlowRef(fnBody, "x");
	assert xRef != null;
	assert xRef.resolvedSym != null;
	const declared = xRef.resolvedSym.symbolType;
	assert declared != null;
	const result = getFlowTypeOfReference(new FlowMemos(), xRef, declared);
	assert result == declared;
}

test "flow: while loop preserves narrowing in body" {
	// Inside `while (x !== null) { body }`, references to x in the body
	// should be narrowed to non-null via the LoopLabel → TrueCondition edge.
	const src = "function f(x: string): string {\n"
		+ "  while (x.length > 0) { const y = x; return y; }\n"
		+ "  return \"\";\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	// Ensure the while body's `x` reference has a non-null flowNode — this
	// is the foundational invariant for loop narrowing (pre-loop edge is the
	// first antecedent of the LoopLabel).
	const fnBody = findFnBody(program);
	const bd = fnBody.data as BlockStmtData;
	const whileStmt = bd.statements[0];
	assert whileStmt.kind == NodeKind.WhileStmt;
	const wd = whileStmt.data as WhileStmtData;
	const xRef = findFlowRef(wd.whileBody, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
	// Narrowed type should be x's declared type (string) — no union narrowing
	// happens here, but the query must return successfully without infinite
	// recursion. This proves the loop fixed-point terminates.
	const declared = xRef.resolvedSym.symbolType;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), xRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.String;
}

test "flow: narrowing inside loop body via discriminant check" {
	const src = "type Shape = { kind: \"circle\", radius: number } | { kind: \"square\", side: number };\n"
		+ "function f(shapes: Shape[]): number {\n"
		+ "  let total: number = 0;\n"
		+ "  for (const s of shapes) {\n"
		+ "    if (s.kind === \"circle\") { total = total + s.radius; }\n"
		+ "  }\n"
		+ "  return total;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	// Walk into the for-of body's if-consequent
	const fnBody = findFnBody(program);
	const bd = fnBody.data as BlockStmtData;
	// Statements: [let total, for-of, return]
	const forOf = bd.statements[1];
	assert forOf.kind == NodeKind.ForOfStmt;
	const fd = forOf.data as ForOfStmtData;
	const consequent = findIfConsequent(fd.forOfBody);
	assert consequent != null;
	const sRef = findFlowRef(consequent, "s");
	assert sRef != null;
	const declared = sRef.resolvedSym.symbolType;
	assert declared.kind == TypeKind.Union;
	// Narrowing via condition inside loop body — the LoopLabel walk back
	// must traverse the TrueCondition(s.kind === "circle") correctly.
	const narrowed = getFlowTypeOfReference(new FlowMemos(), sRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
	let hasRadius = false;
	for (const fn of narrowed.typeReturn!.typeNames) {
		if (fn == "radius") { hasRadius = true; break; }
	}
	assert hasRadius;
}

test "flow: nested loops don't infinite-recurse" {
	// The fixed-point must terminate even when two LoopLabels point at each
	// other. This exercises the per-query flowLoopStack re-entry detection.
	const src = "function f(n: number): number {\n"
		+ "  let i: number = 0;\n"
		+ "  while (i < n) {\n"
		+ "    let j: number = 0;\n"
		+ "    while (j < n) { j = j + 1; }\n"
		+ "    i = i + 1;\n"
		+ "  }\n"
		+ "  return i;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	// Query the outer `i` inside the outer while body — must terminate.
	const iRef = findFlowRef(fnBody, "i");
	assert iRef != null;
	assert iRef.flowNode != null;
	const declared = iRef.resolvedSym.symbolType;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), iRef, declared);
	assert narrowed != null;  // must not hang
}

test "flow: do-while narrowing inside body" {
	const src = "type Shape = { kind: \"circle\", radius: number } | { kind: \"square\", side: number };\n"
		+ "function f(shapes: Shape[]): number {\n"
		+ "  let i: number = 0;\n"
		+ "  let total: number = 0;\n"
		+ "  do {\n"
		+ "    const s: Shape = shapes[i];\n"
		+ "    if (s.kind === \"circle\") { total = total + s.radius; }\n"
		+ "    i = i + 1;\n"
		+ "  } while (i < shapes.length);\n"
		+ "  return total;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	// Verify the fixed-point terminates and narrowing works inside do-while body.
	const fnBody = findFnBody(program);
	const bd = fnBody.data as BlockStmtData;
	// Statements: [let i, let total, do-while, return]
	const doW = bd.statements[2];
	assert doW.kind == NodeKind.DoWhileStmt;
	const dwd = doW.data as DoWhileStmtData;
	const consequent = findIfConsequent(dwd.doBody);
	assert consequent != null;
	const sRef = findFlowRef(consequent, "s");
	assert sRef != null;
	const declared = sRef.resolvedSym.symbolType;
	assert declared.kind == TypeKind.Union;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), sRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
}

test "flow: classic for loop narrowing inside body" {
	const src = "type Shape = { kind: \"circle\", radius: number } | { kind: \"square\", side: number };\n"
		+ "function f(shapes: Shape[]): number {\n"
		+ "  let total: number = 0;\n"
		+ "  for (let i: number = 0; i < shapes.length; i = i + 1) {\n"
		+ "    const s: Shape = shapes[i];\n"
		+ "    if (s.kind === \"square\") { total = total + s.side; }\n"
		+ "  }\n"
		+ "  return total;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	const bd = fnBody.data as BlockStmtData;
	// Statements: [let total, for, return]
	const forStmt = bd.statements[1];
	assert forStmt.kind == NodeKind.ForStmt;
	const fsd = forStmt.data as ForStmtData;
	const consequent = findIfConsequent(fsd.forBody);
	assert consequent != null;
	const sRef = findFlowRef(consequent, "s");
	assert sRef != null;
	const declared = sRef.resolvedSym.symbolType;
	assert declared.kind == TypeKind.Union;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), sRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
	// Narrowed to the "square" variant
	let hasSide = false;
	for (const fn of narrowed.typeReturn!.typeNames) {
		if (fn == "side") { hasSide = true; break; }
	}
	assert hasSide;
}

test "flow: narrowing survives across loop back-edge" {
	// x starts as string|number, narrowed in the loop body. The back-edge
	// join must include both the pre-loop type AND the body-narrowed type.
	// On the next iteration (or after the loop), the union should be the
	// declared type (because the back-edge can return any variant).
	const src = "function f(x: string | number): number {\n"
		+ "  let i: number = 0;\n"
		+ "  while (i < 10) {\n"
		+ "    if (typeof x === \"number\") { i = i + 1; }\n"
		+ "    i = i + 1;\n"
		+ "  }\n"
		+ "  return i;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	// Find the `x` reference inside the typeof condition — it should have a
	// flowNode pointing into the loop body. Query must terminate.
	const fnBody = findFnBody(program);
	const bd = fnBody.data as BlockStmtData;
	const whileStmt = bd.statements[1];
	assert whileStmt.kind == NodeKind.WhileStmt;
	const wd = whileStmt.data as WhileStmtData;
	const xRef = findFlowRef(wd.whileBody, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
	const declared = xRef.resolvedSym.symbolType;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), xRef, declared);
	// Must not hang; result should be the declared union (no narrowing from
	// a reference that appears BEFORE its narrowing check — fine for Phase 3).
	assert narrowed != null;
}

test "flow: break inside loop preserves post-loop flow" {
	// After `break`, control jumps to postLoop. The post-loop narrowing is
	// the union of pre-loop type (if loop never ran) and the break point's
	// type. Primarily a termination test.
	const src = "function f(xs: number[]): number {\n"
		+ "  let i: number = 0;\n"
		+ "  while (i < xs.length) {\n"
		+ "    if (xs[i] === 42) { break; }\n"
		+ "    i = i + 1;\n"
		+ "  }\n"
		+ "  return i;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	// Query i after the loop — must terminate, must return number.
	const fnBody = findFnBody(program);
	const iRef = findFlowRef(fnBody, "i");
	assert iRef != null;
	const declared = iRef.resolvedSym.symbolType;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), iRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Number;
}

test "flow: reassignment inside loop does not hang" {
	// Pathological: narrow x, reassign it, query x after reassignment. The
	// flow walker must not infinite-recurse even if the variable is
	// reassigned inside a loop.
	const src = "function f(x: string | number, n: number): number {\n"
		+ "  let i: number = 0;\n"
		+ "  while (i < n) {\n"
		+ "    if (typeof x === \"number\") { x = x + 1; }\n"
		+ "    i = i + 1;\n"
		+ "  }\n"
		+ "  return i;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	const iRef = findFlowRef(fnBody, "i");
	assert iRef != null;
	const declared = iRef.resolvedSym.symbolType;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), iRef, declared);
	assert narrowed != null;
}

test "flow: switch clause narrows DU" {
	const src = "type Shape = { kind: \"circle\", radius: number } | { kind: \"square\", side: number };\n"
		+ "function f(s: Shape): number {\n"
		+ "  switch (s.kind) {\n"
		+ "    case \"circle\": { return s.radius; }\n"
		+ "    default: { return 0; }\n"
		+ "  }\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	assert fnBody != null;
	// Walk into the switch's "circle" case body
	const bd = fnBody.data as BlockStmtData;
	assert bd.statements.length >= 1;
	const sw = bd.statements[0];
	assert sw.kind == NodeKind.SwitchStmt;
	const swData = sw.data as SwitchStmtData;
	assert swData.switchCases.length >= 1;
	const circleCase = swData.switchCases[0];
	const ccd = circleCase.data as SwitchCaseData;
	assert !ccd.isDefault;
	// Locate `s` inside `return s.radius;`
	const caseBody = ccd.caseStmts[0];
	const sRef = findFlowRef(caseBody, "s");
	assert sRef != null;
	assert sRef.flowNode != null;
	const declared = sRef.resolvedSym.symbolType;
	assert declared.kind == TypeKind.Union;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), sRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
	let hasRadius = false;
	for (const fn of narrowed.typeReturn!.typeNames) {
		if (fn == "radius") { hasRadius = true; break; }
	}
	assert hasRadius;
}

test "flow: typeof narrows union to primitive" {
	const src = "function f(x: string | number): number {\n"
		+ "  if (typeof x === \"number\") { return x; }\n"
		+ "  return 0;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	const consequent = findIfConsequent(fnBody);
	assert consequent != null;
	const xRef = findFlowRef(consequent, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
	const declared = xRef.resolvedSym.symbolType;
	assert declared.kind == TypeKind.Union;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), xRef, declared);
	assert narrowed != null;
	assert narrowed.kind == TypeKind.Number;
}

test "flow: typeof negation in else" {
	const src = "function f(x: string | number): string {\n"
		+ "  if (typeof x === \"number\") { return \"n\"; }\n"
		+ "  return x;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	const bd = fnBody.data as BlockStmtData;
	const postReturn = bd.statements[1];
	const xRef = findFlowRef(postReturn, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
	const declared = xRef.resolvedSym.symbolType;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), xRef, declared);
	// After `typeof x === "number"` returns, x is narrowed to string (union minus number).
	assert narrowed != null;
	assert narrowed.kind == TypeKind.String;
}

test "flow: enum DU narrowing via match-syntax discriminated union" {
	// Uses the checker-recognized discriminated-union syntax:
	//   type V = match (kind: K) { K.A => { x }, K.B => { y } }
	// This is the pattern the existing ctx.narrowedDiscriminants path supports
	// and is the shape findVariantByEnumMember reads.
	const src = "enum K { A, B }\n"
		+ "type V = match (kind: K) { K.A => { x: number }, K.B => { y: string } };\n"
		+ "function f(v: V): number {\n"
		+ "  if (v.kind === K.A) { return v.x; }\n"
		+ "  return 0;\n"
		+ "}\n";
	const pr = parseSource(src, createDefineTable());
	assert pr.ok;
	const program = pr.value;
	checkProgram(program);
	const fnBody = findFnBody(program);
	const consequent = findIfConsequent(fnBody);
	assert consequent != null;
	const vRef = findFlowRef(consequent, "v");
	assert vRef != null;
	assert vRef.flowNode != null;
	assert vRef.resolvedSym != null;
	const declared = vRef.resolvedSym.symbolType;
	assert declared != null;
	assert declared.kind == TypeKind.Union;
	const narrowed = getFlowTypeOfReference(new FlowMemos(), vRef, declared);
	assert narrowed != null;
	// Narrowed to the A-variant (has `x`), a reference to the object the arm writes
	assert narrowed.kind == TypeKind.Ref && narrowed.typeReturn != null && narrowed.typeReturn.kind == TypeKind.Struct;
	let hasX = false;
	for (const fn of narrowed.typeReturn.typeNames) {
		if (fn == "x") { hasX = true; break; }
	}
	assert hasX;
}

// ===== Phase 5: two-pass overload resolution =====

test "phase 5: overload with object literal picks specific variant" {
	// Specific overload with EnumLiteral arg[0] wins over wide impl. Object
	// literal arg[1] is context-sensitive — skipped in Pass 1, checked in
	// Pass 2 against the winner's param type (the specific struct).
	assert checkOk(
		"enum K { A, B }\n"
		+ "function g(k: K.A, d: { x: number }): number;\n"
		+ "function g(k: K.B, d: { y: string }): number;\n"
		+ "function g(k: K, d: { x: number } | { y: string }): number { return 0; }\n"
		+ "const r1 = g(K.A, { x: 42 });\n"
		+ "const r2 = g(K.B, { y: \"hi\" });\n"
	);
}

test "phase 5: runtime kind falls through to wide impl" {
	// createNodeAt(node.kind, node.data, loc)-style callers pass runtime kinds.
	// Specific overloads all fail the EnumLiteral-vs-Enum check; wide impl wins.
	assert checkOk(
		"enum K { A, B }\n"
		+ "function g(k: K.A, d: { x: number }): number;\n"
		+ "function g(k: K.B, d: { y: string }): number;\n"
		+ "function g(k: K, d: { x: number } | { y: string }): number { return 0; }\n"
		+ "function caller(k: K, d: { x: number } | { y: string }): number { return g(k, d); }\n"
	);
}

test "phase 5: nested overload calls compose" {
	// Bottom-up expression evaluation: the inner call's Pass 2 commit runs
	// before the outer call's Pass 1 sees the arg.
	assert checkOk(
		"enum K { A, B }\n"
		+ "function g(k: K.A, d: { x: number }): number;\n"
		+ "function g(k: K, d: { x: number }): number { return 0; }\n"
		+ "function h(v: number): number { return v; }\n"
		+ "const r = h(g(K.A, { x: 42 }));\n"
	);
}

// ===== Phase 6: Polish — aliased conditions =====

test "phase 6: aliased typeof narrows union" {
	// `const isStr = typeof val === "string"` should narrow `val` in both
	// branches when `isStr` is tested. Flow graph walks the identifier's
	// declNode and recurses narrowType on the stored initializer.
	assert checkOk(
		"function f(val: string | number): number {\n"
		+ "  const isStr = typeof val === \"string\";\n"
		+ "  if (isStr) { return val.length; }\n"
		+ "  return val;\n"
		+ "}\n"
	);
}

test "phase 6: aliased negation narrows union" {
	// `const notStr = typeof val !== "string"` — when true, `val` is number.
	assert checkOk(
		"function f(val: string | number): number {\n"
		+ "  const notStr = typeof val !== \"string\";\n"
		+ "  if (notStr) { return val; }\n"
		+ "  return val.length;\n"
		+ "}\n"
	);
}

test "phase 6: aliased null check narrows" {
	// Nullable narrowing via aliased const.
	assert checkOk(
		"function f(val: string): number {\n"
		+ "  const hasVal = val !== null;\n"
		+ "  if (hasVal) { return val.length; }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "phase 6: let does NOT alias (reassignable)" {
	// `let` bindings can be reassigned, so their stored initializer is not
	// guaranteed to reflect the current value. Must stay wide.
	assert !checkOk(
		"function f(val: string | number): number {\n"
		+ "  let isStr = typeof val === \"string\";\n"
		+ "  if (isStr) { return val.length; }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "phase 6: logical && narrows both operands" {
	// `if (a && b)` narrows by `a` then by `b`.
	assert checkOk(
		"function f(val: string | number | null): number {\n"
		+ "  if (val !== null && typeof val === \"string\") {\n"
		+ "    return val.length;\n"
		+ "  }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "phase 6: assignment narrows union to primitive variant" {
	// `let x: string | number; x = "hello"; x.length` — after the assignment,
	// x is narrowed to string.
	assert checkOk(
		"function f(): number {\n"
		+ "  let x: string | number = 1;\n"
		+ "  x = \"hello\";\n"
		+ "  return x.length;\n"
		+ "}\n"
	);
}

test "phase 6: assignment narrow respects declared upper bound" {
	// After reassigning x = 42, x is number. .length rejected.
	assert !checkOk(
		"function f(): number {\n"
		+ "  let x: string | number = \"hi\";\n"
		+ "  x = 42;\n"
		+ "  return x.length;\n"
		+ "}\n"
	);
}

test "flow: a read after a loop narrows though a read inside it came first" {
	assert checkOk("function f(): number { let x: number | string = 1; let i = 0; while (i < 3) { const y = x; x = 2; i = i + 1; } const z: number = x; return z; }");
}

test "flow: a narrowing before a loop holds after it" {
	assert checkOk("function f(x: number | null, n: number): number { if (x == null) return 0; let i = 0; while (i < n) { i = i + 1; } return x + i; }");
	assert checkOk("function f(x: number | string, n: number): number { let i: number = 0; if (typeof x === \"number\") { while (i < n) { let j = 0; while (j < n) { j = j + 1; } i = i + x; } return x; } return i; }");
}

test "flow: an assignment in a nested loop narrows after both loops" {
	assert checkOk("function f(): number { let x: number | string = 1; let i = 0; while (i < 3) { let j = 0; while (j < 3) { x = 2; j = j + 1; } i = i + 1; } const z: number = x; return z; }");
}

test "flow: a function, class or enum name reads as its declared type" {
	assert checkOk(
		"function g(v: number): number { return v + 1; }\n"
		+ "class Box { static n: number = 3; }\n"
		+ "enum Color { Red, Green }\n"
		+ "function f(): number {\n"
		+ "  const h: (v: number) => number = g;\n"
		+ "  if (Box.n > 0) { const c: Color = Color.Green; return h(Box.n); }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "flow: a condition on a function name does not narrow it" {
	assert !checkOk(
		"function g(v: number): number { return v + 1; }\n"
		+ "function f(): void {\n"
		+ "  if (typeof g === \"string\") { const s: boolean = g; }\n"
		+ "}\n"
	);
}

test "flow: a variable of function type still narrows" {
	assert checkOk("function f(cb: ((v: number) => number) | null): number { if (cb != null) return cb(1); return 0; }");
}

test "flow: a compound assignment keeps the type read before it" {
	assert checkOk("function f(): number { let x: number | string = 1; x += 1; const n: number = x; return n; }");
	assert checkOk("function f(): string { let s: number | string = \"a\"; s += \"b\"; const t: string = s; return t; }");
}

test "flow: a destructuring assignment widens to the declared type" {
	assert checkOk("function f(): number { let x: number | string = \"a\"; let y: number | string = 1; [x, y] = [y, x]; const u: number | string = x; return 0; }");
}

test "flow: an assignment in a loop joins with the type before the loop" {
	assert !checkOk("function f(): number { let x: number | string = \"a\"; let i = 0; while (i < 3) { x = 2; i = i + 1; } const z: number = x; return z; }");
	assert !checkOk("function f(): number { let x: number | string = 1; let i = 0; while (i < 3) { if (i == 1) { x = \"s\"; } i = i + 1; } const z: number = x; return 0; }");
}

test "phase 6: type predicate narrows in truthy branch" {
	// `isString(val)` true → val is string → return val is valid.
	assert checkOk(
		"function isString(x: string | number): x is string {\n"
		+ "  return typeof x === \"string\";\n"
		+ "}\n"
		+ "function f(val: string | number): string {\n"
		+ "  if (isString(val)) { return val; }\n"
		+ "  return \"\";\n"
		+ "}\n"
	);
}

test "phase 6: type predicate excludes variant in falsy branch" {
	// `isString(val)` false → val is number → return val is valid as number.
	assert checkOk(
		"function isString(x: string | number): x is string {\n"
		+ "  return typeof x === \"string\";\n"
		+ "}\n"
		+ "function f(val: string | number): number {\n"
		+ "  if (isString(val)) { return 0; }\n"
		+ "  return val;\n"
		+ "}\n"
	);
}

test "phase 6: non-predicate function does not narrow" {
	// A normal boolean-returning function doesn't narrow its argument.
	// val stays `string | number` after the check.
	assert !checkOk(
		"function isTruthy(x: string | number): boolean {\n"
		+ "  return true;\n"
		+ "}\n"
		+ "function f(val: string | number): string {\n"
		+ "  if (isTruthy(val)) { return val; }\n"
		+ "  return \"\";\n"
		+ "}\n"
	);
}

// ===== Truthiness narrowing =====

test "truthiness: if (x) removes null from string | null" {
	assert checkOk(
		"function f(val: string | null): number {\n"
		+ "  if (val) { return val.length; }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "truthiness: if (!x) narrows to null in falsy branch" {
	// When !x is true, x is falsy → null. The function returns "" (string)
	// from both branches, which is valid.
	assert checkOk(
		"function f(val: string | null): string {\n"
		+ "  if (!val) { return \"\"; }\n"
		+ "  return val;\n"
		+ "}\n"
	);
}

test "truthiness: guard clause pattern" {
	// `if (!val) return ""` → after the guard, val is string (null removed).
	assert checkOk(
		"function f(val: string | null): string {\n"
		+ "  if (!val) return \"\";\n"
		+ "  return val;\n"
		+ "}\n"
	);
}

test "truthiness: non-nullable is a no-op" {
	// `if (x)` where x: number → no narrowing, x stays number. Still valid.
	assert checkOk(
		"function f(val: number): number {\n"
		+ "  if (val) { return val; }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "truthiness: multi-variant removes only null" {
	// string | number | null → truthy branch: string | number (null removed).
	// .length doesn't exist on string | number → should fail.
	assert !checkOk(
		"function f(val: string | number | null): number {\n"
		+ "  if (val) { return val.length; }\n"
		+ "  return 0;\n"
		+ "}\n"
	);
}

test "truthiness: compound x && x.length works" {
	// First operand narrows x from string|null to string (truthiness),
	// then x.length is valid as the second operand.
	assert checkOk(
		"function f(val: string | null): boolean {\n"
		+ "  if (val && val.length > 0) { return true; }\n"
		+ "  return false;\n"
		+ "}\n"
	);
}

// ===== never as bottom type =====

test "never: exhaustive typeof chain returns never residual" {
	// After handling string and number, x is never. Returning never
	// satisfies any return type (bottom type).
	assert checkOk(
		"function f(x: string | number): string {\n"
		+ "  if (typeof x === \"string\") return x;\n"
		+ "  if (typeof x === \"number\") return x.toString();\n"
		+ "  return x;\n"
		+ "}\n"
	);
}

test "never: assignable to any type" {
	assert checkOk(
		"function f(x: string | number): number {\n"
		+ "  if (typeof x === \"string\") return 0;\n"
		+ "  if (typeof x === \"number\") return x;\n"
		+ "  return x;\n"
		+ "}\n"
	);
}

// ===== instanceof narrowing =====

test "instanceof: narrows to class type in truthy branch" {
	assert checkOk(
		"class Dog { breed: string; }\n"
		+ "class Cat { indoor: boolean; }\n"
		+ "function f(pet: Dog | Cat): string {\n"
		+ "  if (pet instanceof Dog) { return pet.breed; }\n"
		+ "  return \"\";\n"
		+ "}\n"
	);
}

test "instanceof: excludes class type in falsy branch" {
	assert checkOk(
		"class Dog { breed: string; }\n"
		+ "class Cat { indoor: boolean; }\n"
		+ "function f(pet: Dog | Cat): boolean {\n"
		+ "  if (pet instanceof Dog) { return true; }\n"
		+ "  return pet.indoor;\n"
		+ "}\n"
	);
}

test "instanceof: returns boolean type" {
	assert checkOk(
		"class Foo {}\n"
		+ "function f(x: Foo): boolean {\n"
		+ "  return x instanceof Foo;\n"
		+ "}\n"
	);
}

// ===== asserts x is T =====

test "asserts: narrows argument type after call" {
	assert checkOk(
		"function assertString(x: string | number): asserts x is string {\n"
		+ "  if (typeof x !== \"string\") { return; }\n"
		+ "}\n"
		+ "function f(val: string | number): string {\n"
		+ "  assertString(val);\n"
		+ "  return val;\n"
		+ "}\n"
	);
}

test "asserts: returns void" {
	assert checkOk(
		"function assertNum(x: string | number): asserts x is number {\n"
		+ "  if (typeof x !== \"number\") { return; }\n"
		+ "}\n"
		+ "function f(): void {\n"
		+ "  let v: string | number = 42;\n"
		+ "  assertNum(v);\n"
		+ "}\n"
	);
}

// ===== Directive collection =====

// Directive args may be Identifiers resolving to string consts. Required so
// `const x = @comptime { ... }; @passC(x);` works — without this, the
// hoisted form silently drops the flag while inline @passC(@comptime{...})
// works (because the checker mutates the comptime node in-place to a
// StringLiteral at the directive's arg position).
test "directive arg: Identifier referencing const string resolves through" {
	const ctx = checkSource(
		"const myFlag = \"-Dident_resolves_through\";\n"
		+ "@passC(myFlag);\n"
	);
	assert ctx.compilerFlags.indexOf("-Dident_resolves_through") >= 0;
}

test "directive arg: Identifier resolves through" {
	const ctx = checkSource(
		"const platFlag = \"-Dplat_ident_flag\";\n"
		+ "@passC(platFlag);\n"
	);
	assert ctx.compilerFlags.indexOf("-Dplat_ident_flag") >= 0;
}

test "directive arg: @compile second-arg Identifier resolves through" {
	const ctx = checkSource(
		"const cflags = \"-O2\";\n"
		+ "@compile(\"foo.c\", cflags);\n"
	);
	// Encoding is "file\tflags" (tab-separated).
	assert ctx.compileDirectives.indexOf("foo.c\t-O2") >= 0;
}

test "directive arg: undefined Identifier silently skipped (no crash)" {
	// `unresolvedConst` is undefined — the check pass surfaces an "Undefined
	// variable" error, but collectDirectives must not crash and must not
	// inject a bogus flag.
	const ctx = checkSource("@passC(unresolvedConst);\n");
	assert ctx.compilerFlags.indexOf("unresolvedConst") < 0;
}

function checkedStmts(input: string): Node[] {
	const pr = parseSource(input, createDefineTable());
	if (!pr.ok) return [];
	checkProgram(pr.value);
	return (pr.value.data as ProgramData).programStmts;
}

function firstIdentNamed(node: Node | null, name: string): Node | null {
	if (node == null) return null;
	if (node.kind == NodeKind.Identifier && (node.data as IdentifierData).name == name) return node;
	let found: Node | null = null;
	forEachChild(node, (child: Node): void => { if (found == null) found = firstIdentNamed(child, name); });
	return found;
}

test "a function declaration carries its parameter symbols and its body resolves to them" {
	const fn = checkedStmts("function f(a: int32, b: string): int32 { return a + b.length; }")[0];
	assert fn.paramSyms != null && fn.paramSyms.length == 2;
	const d = fn.data as FunctionDeclData;
	assert firstIdentNamed(d.fnBody, "a")!.resolvedSym == fn.paramSyms[0];
	assert firstIdentNamed(d.fnBody, "b")!.resolvedSym == fn.paramSyms[1];
}

test "an arrow carries its parameter symbols" {
	const decl = checkedStmts("const g = (x: int32): int32 => x + 1;")[0];
	const arrow = (decl.data as VariableDeclData).initializer;
	assert arrow.paramSyms != null && arrow.paramSyms.length == 1;
	assert firstIdentNamed((arrow.data as ArrowFunctionData).arrowBody, "x")!.resolvedSym == arrow.paramSyms[0];
}

test "a method and a constructor carry their parameter symbols with the receiver first" {
	const cls = checkedStmts("class C { v: int32; constructor(v: int32) { this.v = v; } get(k: int32): int32 { return this.v + k; } }")[0];
	let seen = 0;
	for (const m of (cls.data as ClassDeclData).classBody) {
		if (m.kind == NodeKind.ConstructorDecl) {
			assert m.paramSyms != null && m.paramSyms.length == 2;
			assert m.paramSyms[0].name == "this";
			assert firstIdentNamed((m.data as ConstructorDeclData).ctorBody, "v")!.resolvedSym == m.paramSyms[1];
			seen += 1;
		}
		if (m.kind == NodeKind.MethodDecl) {
			assert m.paramSyms != null && m.paramSyms.length == 2;
			assert m.paramSyms[0].name == "this";
			assert firstIdentNamed((m.data as MethodDeclData).methodBody, "k")!.resolvedSym == m.paramSyms[1];
			seen += 1;
		}
	}
	assert seen == 2;
}

function gensymLocals(node: Node | null, out: string[]): void {
	if (node == null) return;
	if (node.kind == NodeKind.VariableDecl) {
		const name = (node.data as VariableDeclData).declName;
		if (name.indexOf("$t", 0) >= 0) out.push(name);
	}
	forEachChild(node, (child: Node): void => { gensymLocals(child, out); });
}

function templateLocalsOfOneCheck(): string {
	const out: string[] = [];
	for (const stmt of checkedStmts("template logDoubled(x: int32): void {\n\tconst t = x + x;\n\tconsole.log(t);\n}\nfunction f(): void {\n\tlogDoubled(1);\n\tlogDoubled(2);\n}\n")) gensymLocals(stmt, out);
	return out.join(",");
}

test "a module numbers its template locals in its own context, whatever was checked before it" {
	const first = templateLocalsOfOneCheck();
	assert first != "";
	checkedStmts("template logBumped(x: int32): void {\n\tconst u = x + 1;\n\tconsole.log(u);\n}\nlogBumped(3);\n");
	assert templateLocalsOfOneCheck() == first;
}

interface FreshPrelude {
	ctx: CheckerContext;
	gensymLeft: int32;
}

const freshPreludes = new Map<string, FreshPrelude>();

function freshPreludeOf(stdPath: string, ext: string): FreshPrelude {
	const key = ext + "|" + stdPath;
	const known = freshPreludes.get(key);
	if (known != null) return known;
	env.set("MSC_NO_PRELUDE_PACK", "1");
	const registry = createDispatchRegistry();
	try {
		rewindTemplateGensym(registry.instantiation, 41);
		const ctx = buildPreludeContext(stdPath, createDefineTable(), ext, registry);
		const fresh: FreshPrelude = { ctx, gensymLeft: templateGensymMark(registry.instantiation) };
		freshPreludes.set(key, fresh);
		return fresh;
	} finally {
		env.delete("MSC_NO_PRELUDE_PACK");
	}
}

test "buildPreludeContext: a fresh prelude check leaves the gensym counter and the pending instances where a pack hit leaves them" {
	for (const ext of [".rms", ".cms"]) {
		const fresh = freshPreludeOf(join(resolveRuntimeDir(), "std"), ext);
		assert fresh.gensymLeft == 41;
		assert fresh.ctx.generatedInstances.length == 0;
		assert fresh.ctx.procInstCache.size == 0 && fresh.ctx.typeInstCache.size == 0;
	}
}

test "a prelude module's named import binds the exporting backend file's function on every backend" {
	for (const ext of [".cms", ".rms"]) {
		const prelude = freshPreludeOf(join(resolveRuntimeDir(), "std"), ext).ctx;
		let search: Symbol[] | null = null;
		for (const path of prelude.preludeModuleScopes.keys()) {
			if (path.endsWith("/string/search.ms")) search = prelude.preludeModuleScopes.get(path) ?? null;
		}
		assert search != null, ext;
		let bound = 0;
		for (const s of search!) {
			if (s.name != "byteIsAscii" && s.name != "byteEqAt") continue;
			assert s.declNode != null && s.declNode.kind != NodeKind.ImportDecl, `${ext} ${s.name}`;
			bound += 1;
		}
		assert bound == 2, `${ext} ${search!.map((s) => s.name).join(",")}`;
	}
}

test "a prelude checked from the relative std root names its modules as the absolute root does" {
	const relative = checkPreludeFromSource("", ".cms", createDefineTable());
	const absolute = freshPreludeOf(join(cwd(), "std"), ".cms").ctx;
	assert relative.ownModules.size > 0 && relative.ownModules.size == absolute.ownModules.size;
	for (const path of relative.ownModules) assert absolute.ownModules.has(path), path;
	assert relative.preludeModuleScopes.size > 0 && relative.preludeModuleScopes.size == absolute.preludeModuleScopes.size;
	for (const path of relative.preludeModuleScopes.keys()) assert absolute.preludeModuleScopes.has(path), path;
}

test "a prelude checked from source registers its module views in a registry of its own, so the build's module of the same path stays registered" {
	const std = join(resolveRuntimeDir(), "std");
	let structPath = "";
	for (const path of checkPreludeFromSource(std, ".rms", createDefineTable()).preludeModuleScopes.keys()) if (path.endsWith("core/struct.ms")) structPath = path;
	assert structPath != "";
	const decoy = createContext();
	decoy.modulePath = structPath;
	const registry = createDispatchRegistry();
	registerModuleCtx(registry.instantiation, structPath, decoy);
	const prelude = asPreludeBuild(".rms", createDefineTable(), (parseTable: DefineTable) => checkPreludeSource(std, ".rms", parseTable, registry));
	const after = lookupModuleCtx(registry.instantiation, structPath);
	assert after == decoy;
	assert !hasErrors(prelude);
}

function pendingCountOfCheck(prelude: CheckerContext, src: string): int32 {
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) return -1;
	const ctx = checkProgramWithRegistry(pr.value, null as unknown as ExportRegistry, null as unknown as ModuleGraph, null as unknown as Module, prelude);
	return hasErrors(ctx) ? -1 : ctx.generatedInstances.length;
}

test "an instance requested from inside a prelude generic body stays with the requesting module, so a second check against the same prelude queues it again" {
	const prelude = buildPreludeContext(join(resolveRuntimeDir(), "std"), createDefineTable());
	const scopeSize = prelude.table.current.symbols.size;
	for (const src of ["const m = new Map<string, int32>();\nm.set(\"k\", 1);\n", "const s = new HashSet<string>([\"a\"]);\nconsole.log(s.size);\n"]) {
		const first = pendingCountOfCheck(prelude, src);
		const second = pendingCountOfCheck(prelude, src);
		assert first > 0;
		assert second == first;
	}
	assert prelude.table.current.symbols.size == scopeSize;
}

test "promoting a module into the prelude every build shares is an internal error" {
	const ctx = createContext();
	promoteModuleIntoPrelude(preludeContextFor("", ".cms", createDefineTable()), ctx);
	assert hasErrors(ctx);
	assert ctx.errors[0].message.startsWith("internal:");
}

const preludeOrderRoot = "/tmp/msc-prelude-order-" + String(Math.floor(Math.random() * 1000000000));

function preludeOfModules(dir: string, sources: string[][]): CheckerContext {
	const std = `${preludeOrderRoot}/${dir}/std`;
	for (const s of sources) {
		ensureDir(`${std}/core/${s[0]}`);
		writeFile(`${std}/core/${s[0]}/index.cms`, s[1]);
	}
	const ctx = checkPreludeFromSource(std, ".cms", createDefineTable());
	removeAll(preludeOrderRoot);
	return ctx;
}

function preludeExports(ctx: CheckerContext, name: string): boolean {
	const sym = lookupSymbol(ctx.table, name);
	return sym != null && isPreludeExport(ctx, sym);
}

test "an in-process prelude is parsed as the build its extension names" {
	const std = `${preludeOrderRoot}/backend/std`;
	ensureDir(`${std}/core/date`);
	const source = "when (c) { export const viaC = 1; }\nwhen (js) { export const viaJs = 1; }\nwhen (raiser) { export const viaRaiser = 1; }\n";
	for (const build of [[".cms", "viaC"], [".jms", "viaJs"], [".rms", "viaRaiser"]]) {
		writeFile(`${std}/core/date/index${build[0]}`, source);
		for (const ctx of [buildPreludeContext(std, createDefineTable(), build[0]), checkPreludeFromSource(std, build[0], createDefineTable())]) {
			for (const name of ["viaC", "viaJs", "viaRaiser"]) {
				assert preludeExports(ctx, name) == (name == build[1]), `${build[0]} prelude: ${name}`;
			}
		}
	}
	removeAll(preludeOrderRoot);
}

const preludeMath = "export class Math {}\nexport extern function trunc(this typeof Math, x: float64): float64 from \"trunc\";\n";

test "a prelude module that imports a later prelude module leaves that module's exports in the prelude" {
	for (const date of [
		"import { Math, trunc } from \"../math\";\nexport function clip(t: number): number { return Math.trunc(t); }\n",
		"when (!bare) {\n\timport { Math } from \"../math\";\n\texport function clip(t: number): number { return Math.trunc(t); }\n}\n",
	]) {
		const ctx = preludeOfModules("later", [["date", date], ["math", preludeMath]]);
		assert ctx.errors.length == 0, ctx.errors.length > 0 ? ctx.errors[0].message : "";
		assert preludeExports(ctx, "Math") && preludeExports(ctx, "clip");
	}
}

test "a prelude import two prelude modules deep leaves both modules' exports in the prelude" {
	const ctx = preludeOfModules("deep", [
		["date", "import { Math } from \"../math\";\nexport function clip(t: number): number { return Math.trunc(t); }\n"],
		["math", "import { Number } from \"../number\";\n" + preludeMath + "export function nan(): number { return Number.NaN; }\n"],
		["number", "export class Number {\n\tstatic NaN: number = 0.0 / 0.0;\n}\n"],
	]);
	assert ctx.errors.length == 0, ctx.errors.length > 0 ? ctx.errors[0].message : "";
	assert preludeExports(ctx, "Math") && preludeExports(ctx, "Number");
}

test "a prelude module that imports an earlier prelude module checks it once" {
	const ctx = preludeOfModules("earlier", [
		["date", "export const DAY = 86400000.0;\n"],
		["math", "import { DAY } from \"../date\";\nexport class Math {}\nexport function days(t: number): number { return t / DAY; }\n"],
	]);
	assert ctx.errors.length == 0, ctx.errors.length > 0 ? ctx.errors[0].message : "";
	for (const path of ctx.preludeModuleScopes.keys()) assert ctx.ownModules.has(path), path;
	assert preludeExports(ctx, "DAY") && preludeExports(ctx, "days");
}

test "a prelude checked from source reports no errors" {
	const ctx = freshPreludeOf(join(resolveRuntimeDir(), "std"), ".cms").ctx;
	assert ctx.errors.length == 0, ctx.errors.length > 0 ? `${ctx.errors[0].line}:${ctx.errors[0].column} ${ctx.errors[0].message}` : "";
}

test "a prelude module's unexported declaration resolves only inside that module, whatever another prelude module declares under its name" {
	const ctx = preludeOfModules("private", [
		["date", "function pick(): string { return \"d\"; }\nextern function msPick(x: int32): int32;\nexport function fromDate(): string { return pick(); }\nexport function rawDate(): int32 { return msPick(1); }\n"],
		["math", "function pick(): number { return 1.0; }\nextern function msPick(x: int32): number;\nexport function fromMath(): number { return pick(); }\nexport function rawMath(): number { return msPick(1); }\n"],
		["number", "function pick(): boolean { return true; }\nexport function fromNumber(): boolean { return pick(); }\n"],
	]);
	assert ctx.errors.length == 0, ctx.errors.length > 0 ? ctx.errors[0].message : "";
	assert preludeExports(ctx, "fromDate") && preludeExports(ctx, "fromMath") && preludeExports(ctx, "fromNumber");
	assert lookupSymbol(ctx.table, "pick") == null && lookupSymbol(ctx.table, "msPick") == null;
	const outside = preludeOfModules("outside", [
		["date", "function pick(): string { return \"d\"; }\nexport function fromDate(): string { return pick(); }\n"],
		["math", "export function fromMath(): string { return pick(); }\n"],
	]);
	assert outside.errors.length == 1 && outside.errors[0].message.includes("pick"), outside.errors.length > 0 ? outside.errors[0].message : "";
}

function moduleScopeHolds(ctx: CheckerContext, pathEnd: string, sym: Symbol | null): boolean {
	for (const path of ctx.preludeModuleScopes.keys()) {
		if (path.endsWith(pathEnd)) return sym != null && ctx.preludeModuleScopes.get(path)!.includes(sym);
	}
	return false;
}

test "a module of the prelude build binds an aliased prelude import to that prelude module's export, nested and on every tier" {
	const std = `${preludeOrderRoot}/aliased/std`;
	ensureDir(`${std}/core/system`);
	ensureDir(`${std}/core/date`);
	writeFile(`${std}/core/system/index.ms`, "export function setTimeout(fn: () => void, ms: number): number { return ms; }\nexport const TICK: number = 4.0;\nexport interface Timer { id: number; }\n");
	writeFile(`${std}/core/date/index.ms`, "import { setTimeout as setTimer } from \"std/core/system\";\nexport { clip } from \"./clock\";\nexport function later(): number { return setTimer(() => {}, 7.0); }\n");
	writeFile(`${std}/core/date/clock.ms`, "import { setTimeout as setTimer, TICK as tick, Timer as Clock } from \"std/core/system\";\nexport function setTimeout(on: boolean): boolean { return on; }\nexport function clip(c: Clock): number { return c.id + tick + setTimer(() => {}, 1.0); }\n");
	for (const ext of [".cms", ".rms"]) {
		const ctx = checkPreludeFromSource(std, ext, createDefineTable());
		assert ctx.errors.length == 0, ctx.errors.length > 0 ? `${ext} ${ctx.errors[0].message}` : "";
		assert preludeExports(ctx, "later") && preludeExports(ctx, "clip"), ext;
		const timer = lookupSymbol(ctx.table, "setTimeout");
		assert timer != null && timer.modulePath.endsWith("core/system/index.ms"), ext;
		assert moduleScopeHolds(ctx, "core/date/index.ms", timer), ext;
		for (const name of ["setTimeout", "TICK", "Timer"]) assert moduleScopeHolds(ctx, "core/date/clock.ms", lookupSymbol(ctx.table, name)), `${ext} ${name}`;
	}
	removeAll(preludeOrderRoot);
}

test "a class field inferred through its own initializer is refused" {
	assert checkOk("class A { x = new B().y; } class B { y = 4; } const n: int32 = new A().x;");
	assert !checkOk("class A { x = new B().y; } class B { y = new A().x; } const n = new A().x;");
}
