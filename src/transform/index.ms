// Transform Pipeline Runner — applies all AST transforms in order
//
// Fixed order matches reference compiler dependency chain:
//  1. deferLower            — may create try/finally that later transforms see
//  2. constantFolding       — simplifies literal expressions for all later transforms
//  3. stringConcatFlatten   — flatten known-string + chains into concat call (after constFold)
//  4. optionalChain         — must run BEFORE nullishCoalesce
//  5. nullishCoalesce       — sees already-lowered optional chains
//  6. stringTruthiness      — normalize bare conditions after coercions
//  8. destructuringLower    — unpack array/object patterns before forOf/result
// 11. forLoopLower          — normalize for→while before forOf
// 12. forOfLower            — desugars for-of to while
// 13. resultDesugar         — 1:N expansion of try expressions
// 15. switchLower           — user switch → the match engine (ordinal discs pass through)
//     matchLower            — sees simplest AST
// 16. tailCallLower         — tail recursion → while + loop-carried shadow locals (both targets)
//     paramReassignLower    — assigned params → owned shadow locals (C only: DRC sink/destroy)
//     awaitSpill            — an await inside an expression → its own declaration, operands in order (C); on JS only the arguments of a deferred-splice extern pattern
// 17. asyncDesugar          — await → yield, async → generator (before generatorLower)
// 18. generatorLower        — function* → state machine returning iterator object
// 19. varHoist              — hoist var declarations to function scope top (JS semantics)
// 20. lambdaLifting         — closures with captures → lifted functions + env structs
// 21. rvalueLower           — f().method() → { const tmp = f(); tmp.method() } (evalOnce pattern)
// 22. extensionMethodLower  — obj.method(args) → method(obj, args) for UFCS extensions
// 23. conditionalExprLower  — ternary→if in statement position
// 24. updateExprLower       — x++/-- → assignment in statement position
// 25. dce                   — dead code elimination (2-tier: statement + symbol level)
// 26. destructorLifting     — generate per-type _destroy/_copy function bodies

import { Node, NodeKind, NodeFlag, ProgramData, Symbol, SymbolKind, FunctionDeclData, ClassDeclData, PropertyDeclData, ExportDeclData, ImportDeclData, SourceLocation } from "../ast/node";
import { CheckerContext, findExportedSymbol, isExtensionRoutine, isGenericFn } from "../checker/context";
import { hasFlag, setFlag, SymbolFlag, RoutineFlag, routineFlagSet } from "../checker/symbol";
import { hasGenericParams } from "../checker/types";
import { resolveImportSourcePath } from "../checker/collectPass";
import { createTransformContextWithChecker, TransformContext, ModuleFact } from "./context";
import { WriteSummaries, noteUnitDecls } from "../analyzer/writeEffects";
import { bindCompilerFuncs, takeValueShareFns, addGeneratedFn, generatedFnCount, markCounterProofs } from "./util";
import { skipsModule } from "./moduleFacts";
import { flowLap, flowMark, flowTally } from "../compiler/flows";
import { lowerDefer, lowerPendingDefer } from "./lowering/deferLower";
import { lowerBitSet } from "./lowering/bitSetLower";
import { lowerConstFold } from "./coercion/constantFolding";
import { lowerTupleLength } from "./coercion/tupleLength";
import { lowerVoidBind } from "./desugar/voidBindLower";
import { lowerStringLengthJS } from "./coercion/stringLengthJS";
import { lowerIntConvJS, injectRangeChecksJS } from "./coercion/intConvJS";
import { lowerNumberBitwiseOperands } from "./native/intCheckInject";
import { lowerIntArithJS } from "./coercion/intArithJS";
import { lowerAccessJS } from "./coercion/accessJS";
import { holdUint32BitsJS } from "./coercion/uint32BitsJS";
import { lowerFloat32JS } from "./coercion/float32JS";
import { lowerBigIntJS } from "./coercion/bigIntJS";
import { refuseUnfoldedSizeofJS } from "./coercion/sizeofJS";
import { lowerStringConcatFlatten, lowerEnumOperandText } from "./coercion/stringConcatFlatten";
import { lowerOptionalChain } from "./coercion/optionalChain";
import { lowerNullishCoalesce } from "./coercion/nullishCoalesce";
import { materializeMaybeReads } from "./coercion/maybeReadMaterialize";
import { lowerStringTruthiness, instanceFieldInitializers, lowerMovedFieldInitTruthiness } from "./coercion/stringTruthiness";
import { eraseBrandTypes } from "./coercion/brandErase";
import { lowerImplicitConv } from "./coercion/implicitConvLower";
import { lowerDestructuring, lowerMethodDestructuring } from "./desugar/destructuringLower";
import { lowerForAwait } from "./desugar/forAwaitLower";
import { lowerObjectSpread } from "./desugar/objectSpreadLower";
import { lowerArraySpread } from "./desugar/arraySpreadLower";
import { lowerForLoop } from "./lowering/forLoopLower";
import { lowerForOf } from "./lowering/forOfLower";
import { lowerYieldDelegate } from "./lowering/yieldDelegateLower";
import { lowerIterInline, offerIterBodies, lowerLambdaLeafCalls } from "./lowering/iterInline";
import { lowerTryExpr, lowerResultConstructors } from "./desugar/resultDesugar";
import { lowerMatch } from "./lowering/matchLower";
import { lowerSwitch } from "./lowering/switchLower";
import { lowerDiscriminantTags } from "./native/discriminantTagLower";
import { lowerTailCall } from "./lowering/tailCallLower";
import { retargetJumps } from "./lowering/jumpRetarget";
import { lowerParamReassign } from "./lowering/paramReassignLower";
import { lowerReturnThroughFinally } from "./lowering/returnThroughFinallyLower";
import { lowerJsVarParam } from "./lowering/jsVarParamLower";
import { lowerValueParamSnapshot } from "./lowering/valueParamSnapshot";
import { lowerJsPointers } from "./lowering/jsPointerLower";
import { markJsCursors } from "./lowering/jsCursorMark";
import { lowerPointerAddresses } from "./lowering/pointerAddressLower";
import { lowerAwaitSpill } from "./lowering/awaitSpill";
import { lowerAsyncModuleBody } from "./lowering/asyncModuleBody";
import { lowerNamespaceValues } from "./lowering/namespaceValueLower";
import { lowerAsync } from "./lowering/asyncDesugar";
import { lowerIteratorHelpersJs } from "./lowering/iteratorHelperJs";
import { lowerGenerator } from "./lowering/generatorLower";
import { lowerAsyncBridge } from "./lowering/asyncBridge";
import { lowerSpawn } from "./lowering/spawnLower";
import { lowerSpawnGroup } from "./lowering/spawnGroupLower";
import { lowerAwait, lowerHeldSpawns } from "./lowering/awaitLower";
import { lowerVarHoist } from "./lowering/varHoist";
import { lowerLambda } from "./lowering/lambdaLifting";
import { lowerCallHoist } from "./lowering/callHoist";
import { lowerRvalueBridge } from "./lowering/rvalueLower";
import { lowerExtensionMethod } from "./lowering/extensionMethodLower";
import { lowerJsHostMembers } from "./lowering/jsHostLower";
import { lowerBorrow } from "./lowering/borrowLower";
import { lowerMethodToFunction } from "./lowering/methodToFunction";
import { lowerMethodDispatch } from "./lowering/methodDispatchLower";
import { lowerCtorInit } from "./lowering/ctorLower";
import { dropCtorSignatures } from "./lowering/ctorSignatureDrop";
import { lowerStaticInit } from "./lowering/staticLower";
import { lowerNewExpr } from "./lowering/newExprLower";
import { lowerBuiltins } from "./native/builtinLower";
import { lowerCStringConv } from "./native/cstringConvLower";
import { lowerOperators, lowerUserOperators, lowerClosureEqualities, bindCollectionKeyOps } from "./lowering/operatorLower";
import { lowerBigIntOps } from "./native/bigIntOpLower";
import { lowerStringOps, fuseSliceCompares } from "./native/stringOpLower";
import { lowerConditionalExpr } from "./lowering/conditionalExprLower";
import { planModuleTdz } from "./lowering/moduleTdz";
import { lowerUpdateExpr } from "./lowering/updateExprLower";
import { spanLower } from "./lowering/spanLower";
import { spanParamExpand } from "./native/spanParamExpand";
import { lowerNullable } from "./native/nullableLower";
import { projectNarrowedUnions, checkVariantReads } from "./native/unionProjectLower";
import { lowerUnionTags } from "./lowering/unionTagLower";
import { lowerTypeof } from "./lowering/typeofLower";
import { lowerUnionConversions } from "./lowering/unionConvLower";
import { unwrapMaybe } from "./native/maybeUnwrap";
import { lowerDCE } from "./analysis/dce";
import { pickWhenRaiser } from "./lowering/whenRaiserPick";
import { liftDestructors } from "./lowering/destructorLifting";
import { lowerPowerAssert } from "./powerAssert";
import { lowerAssert } from "./native/assertLower";
import { lowerRestParams } from "./lowering/restParamLower";
import { lowerActorPre, lowerActor, lowerActorHandles } from "./lowering/actorLower";
import { lowerEnumToString } from "./native/enumToStringLower";
import { reportShareIfRequested } from "./shareCount";

// An instance field initializer is evaluated by the constructor, so its tuple `.length`, `?.`,
// `??` and truthiness tests bind their temps there, after lowerCtorInit has moved it; on C the moved
// expression also spills what a folded null comparison would drop.
function lowerFieldInitializers(program: Node, ctx: TransformContext): Node {
	const inits: Node[] = ctx.jsBackend ? [] : instanceFieldInitializers(program);
	let result = lowerMovedFieldInitTruthiness(lowerCtorInit(program, ctx), ctx, inits);
	if (runs(result, ctx, fact(ModuleFact.TupleLength), "pass.lowerFieldInitializers.lowerTupleLength")) result = lowerTupleLength(result, ctx);
	if (runs(result, ctx, fact(ModuleFact.OptionalChain), "pass.lowerFieldInitializers.lowerOptionalChain")) result = lowerOptionalChain(result, ctx);
	if (runs(result, ctx, fact(ModuleFact.Nullish), "pass.lowerFieldInitializers.lowerNullishCoalesce")) result = lowerNullishCoalesce(result, ctx);
	return ctx.jsBackend ? result : lowerAwaitSpill(result, ctx);
}

function fact(f: ModuleFact): BitSet<ModuleFact> {
	return (0 as BitSet<ModuleFact>).incl(f);
}

function runs(program: Node, ctx: TransformContext, need: BitSet<ModuleFact>, pass: string): boolean {
	if (!skipsModule(program, ctx, need, pass)) return true;
	flowTally(`skip.${pass}`, 1);
	return false;
}

function hasJsSourceBinding(sym: Symbol): boolean {
	const kind = sym.symbolKind;
	if (kind == SymbolKind.Interface || kind == SymbolKind.TypeAlias || kind == SymbolKind.Struct
		|| hasFlag(sym, SymbolFlag.CompileTime) || hasFlag(sym, SymbolFlag.ImportC)
		|| (kind == SymbolKind.Class && hasFlag(sym, SymbolFlag.JsHost))) return false;
	const decl = sym.declNode;
	if (decl == null) return true;
	if (decl.kind == NodeKind.MacroDecl || decl.kind == NodeKind.ExternDecl || decl.flags.has(NodeFlag.ExternC)) return false;
	if (kind == SymbolKind.Function && decl.kind == NodeKind.FunctionDecl) {
		const flags = (decl.data as FunctionDeclData).fnFlags;
		return !isExtensionRoutine(flags) && !isGenericFn(flags) && !hasGenericParams(sym.symbolType)
			&& !routineFlagSet(flags).has(RoutineFlag.Extern)
			&& sym.overloadIdx == 0 && sym.overloads.length == 0;
	}
	if (kind == SymbolKind.Class && decl.kind == NodeKind.ClassDecl && hasGenericParams(sym.symbolType)) {
		for (const member of (decl.data as ClassDeclData).classBody) {
			if (member.kind == NodeKind.BlockStmt || (member.kind == NodeKind.PropertyDecl && (member.data as PropertyDeclData).propIsStatic)) return true;
		}
		return false;
	}
	return true;
}

function elideJsReexportBindings(program: Node, ctx: CheckerContext): void {
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (stmt.kind != NodeKind.ExportDecl) continue;
		const decl = (stmt.data as ExportDeclData).exportedDecl;
		if (decl.kind != NodeKind.ImportDecl || decl.flags.has(NodeFlag.TypeOnlyImport)) continue;
		const d = decl.data as ImportDeclData;
		if (d.importNames.length == 0 || d.importNames[0] == "*") continue;
		const source = resolveImportSourcePath(ctx, d.importSource);
		let preservesEvaluation = false;
		const names: string[] = [];
		const aliases: string[] = [];
		const locations: SourceLocation[] = [];
		const aliasLocations: SourceLocation[] = [];
		for (let i = 0; i < d.importNames.length; i += 1) {
			const name = d.importNames[i];
			const exported = findExportedSymbol(ctx.exportRegistry, source, name);
			if (d.importTypeNames.includes(name)) continue;
			if (exported != null && !hasJsSourceBinding(exported.sym)) {
				const kind = exported.sym.symbolKind;
				if (kind != SymbolKind.Interface && kind != SymbolKind.TypeAlias && kind != SymbolKind.Struct) preservesEvaluation = true;
				continue;
			}
			names.push(name);
			aliases.push(d.importAliases[i]);
			if (i < d.nameLocations.length) locations.push(d.nameLocations[i]);
			if (i < d.aliasLocations.length) aliasLocations.push(d.aliasLocations[i]);
		}
		d.importNames = names;
		d.importAliases = aliases;
		d.nameLocations = locations;
		d.aliasLocations = aliasLocations;
		if (names.length == 0 && !preservesEvaluation) decl.flags = decl.flags.incl(NodeFlag.TypeOnlyImport);
	}
}

export function transformProgram(program: Node, checkerCtx: CheckerContext, jsBackend: boolean, reloadableModules: string[] = [], asyncModuleBody: boolean = false, liftTables: WriteSummaries | null = null, jsOverflowChecks: boolean = true): Node {
	return transformProgramTail(transformProgramHead(program, checkerCtx, jsBackend, reloadableModules, liftTables, jsOverflowChecks, null), asyncModuleBody);
}

export interface TransformHead {
	program: Node;
	ctx: TransformContext;
	generatedFns: Node[];
}

// Every module's head runs before any module's tail, so the iterator bodies a module offers at the
// split are in place whichever module of an import cycle is lowered first.
export function transformProgramHead(program: Node, checkerCtx: CheckerContext, jsBackend: boolean, reloadableModules: string[], liftTables: WriteSummaries | null, jsOverflowChecks: boolean, importClosure: HashSet<string> | null): TransformHead {
	const ctx = createTransformContextWithChecker(checkerCtx);
	ctx.jsBackend = jsBackend;
	ctx.jsOverflowChecks = jsOverflowChecks;
	ctx.liftTables = liftTables;
	ctx.reloadableModules = reloadableModules;
	ctx.importClosure = importClosure;
	bindCompilerFuncs(checkerCtx.compilerFuncs, checkerCtx.table.identCache);
	flowMark();
	if (jsBackend) elideJsReexportBindings(program, checkerCtx);
	let result = dropCtorSignatures(program, ctx);
	flowLap("pass.dropCtorSignatures");
	if (jsBackend) { result = lowerJsHostMembers(result, ctx); flowLap("pass.lowerJsHostMembers"); }
	result = eraseBrandTypes(result, ctx);
	flowLap("pass.eraseBrandTypes");
	if (runs(result, ctx, fact(ModuleFact.WhenRaiser), "pass.pickWhenRaiser")) result = pickWhenRaiser(result, false);
	flowLap("pass.pickWhenRaiser");
	if (!jsBackend) { result = lowerActorHandles(result, ctx); flowLap("pass.lowerActorHandles"); }
	if (!jsBackend) { result = planModuleTdz(result, ctx); flowLap("pass.planModuleTdz"); }
	result = lowerBorrow(result, ctx);
	flowLap("pass.lowerBorrow");
	if (runs(result, ctx, fact(ModuleFact.MethodDestructuring), "pass.lowerMethodDestructuring")) result = lowerMethodDestructuring(result, ctx);
	flowLap("pass.lowerMethodDestructuring");
	result = lowerImplicitConv(result, ctx);
	flowLap("pass.lowerImplicitConv");
	result = jsBackend ? lowerPowerAssert(result, ctx) : lowerAssert(result, ctx);
	flowLap(jsBackend ? "pass.lowerPowerAssert" : "pass.lowerAssert");
	if (runs(result, ctx, fact(ModuleFact.Defer), "pass.lowerDefer")) result = lowerDefer(result, ctx);
	flowLap("pass.lowerDefer");
	result = lowerConstFold(result, ctx);
	flowLap("pass.lowerConstFold");
	if (runs(result, ctx, fact(ModuleFact.TupleLength), "pass.lowerTupleLength")) result = lowerTupleLength(result, ctx);
	flowLap("pass.lowerTupleLength");
	if (!jsBackend) { result = lowerStaticInit(result, ctx); flowLap("pass.lowerStaticInit"); }
	result = lowerVoidBind(result, ctx);
	flowLap("pass.lowerVoidBind");
	if (runs(result, ctx, fact(ModuleFact.Spread), "pass.lowerObjectSpread")) result = lowerObjectSpread(result, ctx);
	flowLap("pass.lowerObjectSpread");
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Spread), "pass.lowerArraySpread")) result = lowerArraySpread(result, ctx);
		flowLap("pass.lowerArraySpread");
	}
	if (!jsBackend) { result = lowerStringConcatFlatten(result, ctx); flowLap("pass.lowerStringConcatFlatten"); }
	result = lowerEnumOperandText(result, ctx);
	flowLap("pass.lowerEnumOperandText");
	if (runs(result, ctx, fact(ModuleFact.OptionalChain), "pass.lowerOptionalChain")) result = lowerOptionalChain(result, ctx);
	flowLap("pass.lowerOptionalChain");
	if (runs(result, ctx, fact(ModuleFact.Nullish), "pass.lowerNullishCoalesce")) result = lowerNullishCoalesce(result, ctx);
	flowLap("pass.lowerNullishCoalesce");
	result = materializeMaybeReads(result, ctx);
	flowLap("pass.materializeMaybeReads");
	result = lowerStringTruthiness(result, ctx);
	flowLap("pass.lowerStringTruthiness");
	result = lowerRestParams(result, ctx);
	flowLap("pass.lowerRestParams");
	if (runs(result, ctx, fact(ModuleFact.ForAwait), "pass.lowerForAwait")) result = lowerForAwait(result, ctx);
	flowLap("pass.lowerForAwait");
	result = lowerDestructuring(result, ctx);
	flowLap("pass.lowerDestructuring");
	result = lowerPendingDefer(result, ctx);
	result = markCounterProofs(result, !jsBackend);
	flowLap("pass.markCounterProofs");
	if (!jsBackend) { result = lowerForLoop(result, ctx); flowLap("pass.lowerForLoop"); }
	offerIterBodies(result, ctx);
	return { program: result, ctx, generatedFns: takeValueShareFns() };
}

function transformProgramBody(head: TransformHead, asyncModuleBody: boolean): Node {
	const ctx = head.ctx;
	const checkerCtx = ctx.checkerCtx;
	const jsBackend = ctx.jsBackend;
	const liftTables = ctx.liftTables;
	if (generatedFnCount() != 0) throw new Error(`internal: ${checkerCtx.modulePath} starts its transform tail while another module's generated routines wait to be placed`);
	for (const decl of head.generatedFns) addGeneratedFn(decl);
	bindCompilerFuncs(checkerCtx.compilerFuncs, checkerCtx.table.identCache);
	flowMark();
	let result = head.program;
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Generator), "pass.lowerYieldDelegate")) result = lowerYieldDelegate(result, ctx);
		flowLap("pass.lowerYieldDelegate");
	}
	result = lowerIterInline(result, ctx);
	flowLap("pass.lowerIterInline");
	if (!jsBackend) { result = lowerLambdaLeafCalls(result); flowLap("pass.lowerLambdaLeafCalls"); }
	result = lowerForOf(result, ctx);
	flowLap("pass.lowerForOf");
	result = lowerPendingDefer(result, ctx);
	if (jsBackend) { result = lowerIteratorHelpersJs(result, ctx); flowLap("pass.lowerIteratorHelpersJs"); }
	result = lowerTryExpr(result, ctx);
	flowLap("pass.lowerTryExpr");
	result = lowerResultConstructors(result);
	flowLap("pass.lowerResultConstructors");
	result = lowerTypeof(result, ctx);
	flowLap("pass.lowerTypeof");
	if (!jsBackend) { result = lowerDiscriminantTags(result, ctx); flowLap("pass.lowerDiscriminantTags"); }
	if (runs(result, ctx, fact(ModuleFact.Switch), "pass.lowerSwitch")) result = lowerSwitch(result, ctx);
	flowLap("pass.lowerSwitch");
	result = lowerMatch(result, ctx);
	flowLap("pass.lowerMatch");
	// A `try` in a match expression arm became a statement only now.
	result = lowerTryExpr(result, ctx);
	flowLap("pass.lowerTryExpr#2");
	result = retargetJumps(result, ctx);
	flowLap("pass.retargetJumps");
	result = lowerTailCall(result, ctx);
	flowLap("pass.lowerTailCall");
	if (!jsBackend) { result = lowerParamReassign(result, ctx); flowLap("pass.lowerParamReassign"); }
	if (!jsBackend) { result = lowerReturnThroughFinally(result, ctx); flowLap("pass.lowerReturnThroughFinally"); }
	if (asyncModuleBody) { result = lowerAsyncModuleBody(result, ctx); flowLap("pass.lowerAsyncModuleBody"); }
	result = lowerAwaitSpill(result, ctx);
	flowLap("pass.lowerAwaitSpill");
	if (!jsBackend) { result = lowerNamespaceValues(result); flowLap("pass.lowerNamespaceValues"); }
	if (!jsBackend) { result = lowerActorPre(result, ctx); flowLap("pass.lowerActorPre"); }
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Await), "pass.lowerSpawnGroup")) result = lowerSpawnGroup(result, ctx);
		flowLap("pass.lowerSpawnGroup");
	}
	result = lowerHeldSpawns(result, ctx);
	flowLap("pass.lowerHeldSpawns");
	result = lowerPointerAddresses(result, ctx, !jsBackend);
	flowLap("pass.lowerPointerAddresses");
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Async), "pass.lowerAsync")) result = lowerAsync(result, ctx);
		flowLap("pass.lowerAsync");
	}
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Spawn), "pass.lowerSpawn")) result = lowerSpawn(result, ctx);
		flowLap("pass.lowerSpawn");
	}
	// lowerSpawn boxes a thunk's return value around its await; spill that before lowerAwait.
	if (!jsBackend) { result = lowerAwaitSpill(result, ctx); flowLap("pass.lowerAwaitSpill#2"); }
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Await).incl(ModuleFact.Spawn), "pass.lowerAwait")) result = lowerAwait(result, ctx);
		flowLap("pass.lowerAwait");
	}
	if (!jsBackend) { result = lowerFieldInitializers(result, ctx); flowLap("pass.lowerFieldInitializers"); }
	if (!jsBackend) { result = lowerActor(result, ctx); flowLap("pass.lowerActor"); }
	if (!jsBackend) { result = lowerVarHoist(result, ctx); flowLap("pass.lowerVarHoist"); }
	if (!jsBackend) { result = lowerRvalueBridge(result, ctx); flowLap("pass.lowerRvalueBridge"); }
	result = lowerExtensionMethod(result, ctx);
	flowLap("pass.lowerExtensionMethod");
	// Field initializers become assignments inside the constructor, so both
	// backends run them in one place and the parent chain reaches them.
	result = jsBackend ? lowerFieldInitializers(result, ctx) : lowerCtorInit(result, ctx);
	flowLap(jsBackend ? "pass.lowerFieldInitializers" : "pass.lowerCtorInit");
	result = lowerNewExpr(result, ctx);
	flowLap("pass.lowerNewExpr");
	// Lift class/actor methods → top-level FunctionDecl. C + Raiser want one
	// uniform shape for codegen; JS keeps `class Foo {}` native (its semantics
	// already match what we want at the source level).
	if (!jsBackend) { result = lowerMethodToFunction(result, ctx); flowLap("pass.lowerMethodToFunction"); }
	if (!jsBackend) { result = lowerUserOperators(result, ctx); flowLap("pass.lowerUserOperators"); }
	if (!jsBackend) { result = lowerMethodDispatch(result, ctx); flowLap("pass.lowerMethodDispatch"); }
	if (!jsBackend && liftTables != null) noteUnitDecls(liftTables!, checkerCtx.modulePath, result);
	if (!jsBackend) { result = lowerLambda(result, ctx); flowLap("pass.lowerLambda"); }
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Async), "pass.lowerAsyncBridge")) result = lowerAsyncBridge(result, ctx);
		flowLap("pass.lowerAsyncBridge");
	}
	// lowerAsyncBridge leaves its split diagnostics for lowerGenerator to report.
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Generator).incl(ModuleFact.Async), "pass.lowerGenerator")) result = lowerGenerator(result, ctx);
		flowLap("pass.lowerGenerator");
	}
	if (!jsBackend) {
		if (runs(result, ctx, fact(ModuleFact.Generator).incl(ModuleFact.Async), "pass.lowerLambda#2")) result = lowerLambda(result, ctx);
		flowLap("pass.lowerLambda#2");
	}
	// Hoist fresh RC-returning calls out of non-RC bindings so the analyzer cleans
	// them (fixes `const has = provide(path).ok` leaking the Result). C/DRC only.
	result = lowerUnionConversions(result, ctx);
	flowLap("pass.lowerUnionConversions");
	if (!jsBackend) { result = fuseSliceCompares(result); flowLap("pass.fuseSliceCompares"); }
	if (!jsBackend) { result = lowerCallHoist(result, ctx); flowLap("pass.lowerCallHoist"); }
	result = lowerBuiltins(result, ctx);
	flowLap("pass.lowerBuiltins");
	if (jsBackend) { result = lowerStringLengthJS(result, ctx); flowLap("pass.lowerStringLengthJS"); }
	result = lowerCStringConv(result, ctx);
	flowLap("pass.lowerCStringConv");
	result = lowerClosureEqualities(result, ctx);
	flowLap("pass.lowerClosureEqualities");
	result = lowerOperators(result, ctx);
	flowLap("pass.lowerOperators");
	if (jsBackend) { result = bindCollectionKeyOps(result, ctx); flowLap("pass.bindCollectionKeyOps"); }
	if (!jsBackend) { result = lowerBigIntOps(result, ctx); flowLap("pass.lowerBigIntOps"); }
	if (!jsBackend) { result = lowerStringOps(result, ctx); flowLap("pass.lowerStringOps"); }
	if (jsBackend) { result = lowerJsPointers(result, ctx); flowLap("pass.lowerJsPointers"); }
	if (jsBackend) { result = lowerJsVarParam(result, ctx); flowLap("pass.lowerJsVarParam"); }
	return result;
}

export function transformProgramTail(head: TransformHead, asyncModuleBody: boolean): Node {
	let result = transformProgramBody(head, asyncModuleBody);
	if (head.ctx.jsBackend) { result = lowerValueParamSnapshot(result, head.ctx); flowLap("pass.lowerValueParamSnapshot"); }
	return transformProgramEnd(result, head.ctx);
}

// A JS build of several units lowers every unit to here, decides the struct parameter copies over all of
// them (snapshotJsValueParams), then ends each unit.
export function transformJsUnitBody(program: Node, checkerCtx: CheckerContext, jsOverflowChecks: boolean): TransformHead {
	const head = transformProgramHead(program, checkerCtx, true, [], null, jsOverflowChecks, null);
	return { program: transformProgramBody(head, false), ctx: head.ctx, generatedFns: [] };
}

export function transformProgramEnd(program: Node, ctx: TransformContext): Node {
	const middle = transformProgramMiddle(program, ctx);
	if (ctx.jsBackend) { flowMark(); markJsCursors(middle, ctx, null); flowLap("pass.markJsCursors"); }
	return transformProgramFinish(middle, ctx);
}

// A JS build of several units brings every unit to here before any marks its cursors, so no summary
// reads a callee body at a later stage than its caller's (NIM-REF AN-36 phase order).
export function transformProgramMiddle(program: Node, ctx: TransformContext): Node {
	const checkerCtx = ctx.checkerCtx;
	const jsBackend = ctx.jsBackend;
	bindCompilerFuncs(checkerCtx.compilerFuncs, checkerCtx.table.identCache);
	flowMark();
	let result = spanLower(program, ctx, false);
	flowLap("pass.spanLower");
	result = lowerConditionalExpr(result, ctx);
	flowLap("pass.lowerConditionalExpr");
	// Conditionally-evaluated positions are statements now: the span sources the
	// first run had to leave there are evaluated once ahead of them and split.
	result = spanLower(result, ctx, true);
	flowLap("pass.spanLower#2");
	if (!jsBackend) { result = spanParamExpand(result, ctx); flowLap("pass.spanParamExpand"); }
	// Conditionally-evaluated positions (ternary arm, `&&`/`||` RHS, while-cond)
	// are statements now, so the positional-new hoist that skipped them above can
	// reach them. The pass empties `newArguments` when it lowers, so this second
	// run only sees what the first one refused.
	result = lowerNewExpr(result, ctx);
	flowLap("pass.lowerNewExpr#2");
	if (!jsBackend) { result = lowerUpdateExpr(result, ctx); flowLap("pass.lowerUpdateExpr"); }
	if (!jsBackend) { result = lowerNullable(result, ctx); flowLap("pass.lowerNullable"); }
	if (!jsBackend) { result = projectNarrowedUnions(result, ctx); flowLap("pass.projectNarrowedUnions"); }
	if (jsBackend) { result = lowerUnionTags(result, ctx); flowLap("pass.lowerUnionTags"); }
	if (jsBackend) { result = checkVariantReads(result, ctx, true); flowLap("pass.checkVariantReads"); }
	// C materializes the Maybe struct (above); JS de-materializes it — the two
	// backends are inverse directions of the same T|null lowering. Keeps JS on
	// native null (platform interop) and codegen dumb.
	if (jsBackend) { result = unwrapMaybe(result, ctx); flowLap("pass.unwrapMaybe"); }
	// Enum operands of a BitSet expression still carry their ordinal; turn each
	// into its bit before any backend sees the operator.
	result = lowerBitSet(result, ctx);
	flowLap("pass.lowerBitSet");
	result = lowerDCE(result, ctx);
	flowLap("pass.lowerDCE");
	return result;
}

export function transformProgramFinish(program: Node, ctx: TransformContext): Node {
	const checkerCtx = ctx.checkerCtx;
	const jsBackend = ctx.jsBackend;
	bindCompilerFuncs(checkerCtx.compilerFuncs, checkerCtx.table.identCache);
	flowMark();
	let result = program;
	// The 64-bit pass runs first so the width passes below never see the nodes
	// it consumed.
	if (jsBackend) { result = refuseUnfoldedSizeofJS(result, ctx); flowLap("pass.refuseUnfoldedSizeofJS"); }
	if (jsBackend) { result = lowerNumberBitwiseOperands(result, ctx); flowLap("pass.lowerNumberBitwiseOperands"); }
	if (jsBackend) { result = injectRangeChecksJS(result, ctx); flowLap("pass.injectRangeChecksJS"); }
	if (jsBackend) { result = lowerBigIntJS(result, ctx); flowLap("pass.lowerBigIntJS"); }
	if (jsBackend) { result = lowerFloat32JS(result, ctx); flowLap("pass.lowerFloat32JS"); }
	if (jsBackend) { result = lowerIntArithJS(result, ctx); flowLap("pass.lowerIntArithJS"); }
	if (jsBackend) { result = lowerIntConvJS(result, ctx); flowLap("pass.lowerIntConvJS"); }
	if (jsBackend) { result = lowerAccessJS(result, ctx); flowLap("pass.lowerAccessJS"); }
	if (jsBackend) { result = holdUint32BitsJS(result); flowLap("pass.holdUint32BitsJS"); }
	// Definitions for the `EnumName_toString` calls the lowerings above emit
	// (enum reverse index + `.toString()`). C injects the same functions at the
	// tail of its native pipeline (transform/native/index.ms); JS has no native
	// pipeline, so its injection lands here — last for the same reason: every
	// pass that can request an enum has already run, and DCE cannot sweep a
	// definition whose only reference is a call the lowerings just created.
	if (jsBackend) { result = lowerEnumToString(result, ctx); flowLap("pass.lowerEnumToString"); }
	result = liftDestructors(result, ctx, !jsBackend);
	flowLap("pass.liftDestructors");
	if (jsBackend) { result = dropLocalTypeLift(result, checkerCtx); flowLap("pass.dropLocalTypeLift"); }
	if (jsBackend) { result = ownModuleScopeTemps(result, checkerCtx); flowLap("pass.ownModuleScopeTemps"); }
	reportShareIfRequested(result, "xform");
	return result;
}

// A binding the lowerings declare at module scope belongs to the module, as one
// the author wrote does. C keeps such a slot apart with static linkage per
// translation unit; a JS bundle is one flat scope, so the slot takes the module
// qualifier every module-level variable carries.
function ownModuleScopeTemps(program: Node, checkerCtx: CheckerContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	for (const s of pd.programStmts) {
		if (s.kind != NodeKind.VariableDecl) continue;
		const sym = s.resolvedSym;
		if (sym == null || hasFlag(sym, SymbolFlag.Global)) continue;
		if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Temp) continue;
		if (sym.modulePath == "") sym.modulePath = checkerCtx.modulePath;
		setFlag(sym, SymbolFlag.Global);
	}
	return program;
}

function dropLocalTypeLift(program: Node, checkerCtx: CheckerContext): Node {
	if (checkerCtx == null || checkerCtx.liftedLocalTypeDecls.length == 0 || program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const kept: Node[] = [];
	for (const s of pd.programStmts) {
		let lifted = false;
		for (const d of checkerCtx.liftedLocalTypeDecls) {
			if (d == s) lifted = true;
		}
		if (!lifted) kept.push(s);
	}
	pd.programStmts = kept;
	return program;
}
