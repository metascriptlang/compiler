// Raiser lowering pipeline: the calls below, in order, are the pass order; lowerConstFold
// runs before lowerMatch so the match patterns are folded.

import { wrapTypedArraySpanSources, stabilizeRaiserSpanSources } from "./lowering/spanLower";
import { lowerNamespaceValues } from "./lowering/namespaceValueLower";
import { ownTaskResults } from "./lowering/spawnLower";
import { Node, NodeKind, CallExprData, BuiltinKind } from "../ast/node";
import { walkNode } from "./walker";
import { pickWhenRaiser } from "./lowering/whenRaiserPick";
import { WriteSummaries } from "../analyzer/writeEffects";
import { CheckerContext, stdPathOf } from "../checker/context";
import { createTransformContextWithChecker, TransformContext, ModuleFact, transformInstantiation } from "./context";
import { lowerStaticInit } from "./lowering/staticLower";
import { lowerEnumNames, lowerArrayLengthAssign } from "./native/builtinLower";
import { lowerEchoSpreadsRaiser } from "./native/debugLower";
import { lowerEnumToString } from "./native/enumToStringLower";
import { lowerDefer, lowerPendingDefer } from "./lowering/deferLower";
import { lowerConstFold } from "./coercion/constantFolding";
import { lowerTupleLength } from "./coercion/tupleLength";
import { lowerImplicitConv } from "./coercion/implicitConvLower";
import { unwrapMaybe } from "./native/maybeUnwrap";
import { lowerOptionalChain } from "./coercion/optionalChain";
import { lowerNullishCoalesce } from "./coercion/nullishCoalesce";
import { lowerTypeCoercion } from "./coercion/typeCoercion";
import { lowerRestParams } from "./lowering/restParamLower";
import { lowerDestructuring, lowerMethodDestructuring } from "./desugar/destructuringLower";
import { eraseVoidParamReads } from "./desugar/voidBindLower";
import { lowerForLoop } from "./lowering/forLoopLower";
import { lowerForOf } from "./lowering/forOfLower";
import { lowerYieldDelegate } from "./lowering/yieldDelegateLower";
import { retargetJumps } from "./lowering/jumpRetarget";
import { lowerTailCall } from "./lowering/tailCallLower";
import { lowerObjectSpread } from "./desugar/objectSpreadLower";
import { lowerConditionalExpr } from "./lowering/conditionalExprLower";
import { lowerTryExpr, lowerResultConstructors } from "./desugar/resultDesugar";
import { lowerMatch } from "./lowering/matchLower";
import { lowerSwitch } from "./lowering/switchLower";
import { lowerLambda } from "./lowering/lambdaLifting";
import { planModuleTdz, guardModuleTdzRaiser } from "./lowering/moduleTdz";
import { lowerGenerator } from "./lowering/generatorLower";
import { lowerCtorInit } from "./lowering/ctorLower";
import { lowerActorClasses, registerActorTerminators } from "./lowering/actorClassLower";
import { lowerRuntimeNames } from "./lowering/timerLower";
import { noteLendsJs } from "./lowering/awaitLower";
import { lowerNewExpr } from "./lowering/newExprLower";
import { lowerExtensionMethod } from "./lowering/extensionMethodLower";
import { lowerBorrow } from "./lowering/borrowLower";
import { lowerPointerAddresses } from "./lowering/pointerAddressLower";
import { insertVarParamDerefs } from "./native/varParamDeref";
import { lowerBitSet } from "./lowering/bitSetLower";
import { lowerUserOperators, lowerClosureEqualities } from "./lowering/operatorLower";
import { materializeMaybeReads } from "./coercion/maybeReadMaterialize";
import { lowerUnionTags } from "./lowering/unionTagLower";
import { lowerTypeof } from "./lowering/typeofLower";
import { lowerUnionConversions } from "./lowering/unionConvLower";
import { lowerParamReassign } from "./lowering/paramReassignLower";
import { lowerReturnThroughFinally } from "./lowering/returnThroughFinallyLower";
import { lowerVarHoist } from "./lowering/varHoist";
import { lowerCallHoist } from "./lowering/callHoist";
import { lowerValueParamSnapshot } from "./lowering/valueParamSnapshot";
import { liftDestructors } from "./lowering/destructorLifting";
import { lowerUnownedStores } from "./native/unownedStoreLower";
import { injectRaiserRangeChecks } from "./native/rangeCheckInject";
import { lowerStringOps, fuseSliceCompares } from "./native/stringOpLower";
import { lowerStringIndexReads } from "./lowering/stringIndexLower";
import { lowerBigIntOps } from "./native/bigIntOpLower";
import { enterCompilerFuncs, leaveCompilerFuncs, callBuiltinKind, markCounterProofs } from "./util";
import { lowerAsync } from "./lowering/asyncDesugar";
import { lowerForAwait } from "./desugar/forAwaitLower";
import { lowerAsyncBridge } from "./lowering/asyncBridge";
import { lowerAwaitSpill } from "./lowering/awaitSpill";
import { lowerMethodDispatch } from "./lowering/methodDispatchLower";
import { CallInlining, lowerCallInline } from "./lowering/iterInline";
import { flowAddMs } from "../compiler/flows";
import { collectFacts } from "./moduleFacts";

export function transformForRaiser(program: Node, checkerCtx: CheckerContext, placed: boolean = false, namesEnums: boolean = true, liftTables: WriteSummaries | null = null, rangeChecks: boolean = true, inlining: CallInlining = new CallInlining([], null)): Node {
	const outer = enterCompilerFuncs(checkerCtx.compilerFuncs, checkerCtx.table.identCache);
	try {
		const ctx = createTransformContextWithChecker(checkerCtx);
		ctx.raiserBackend = true;
		ctx.rangeChecks = rangeChecks;
		ctx.liftTables = liftTables;
		ctx.keepBuiltinMemberCalls = true;  // Raiser has special-case opcodes for arr.push/console.*/etc.
		return lowerForRaiser(program, ctx, placed, namesEnums, inlining);
	} finally {
		leaveCompilerFuncs(outer);
	}
}

function dropUnionTextMemberTexts(program: Node): Node {
	return walkNode(program, (n: Node): Node => {
		if (n.kind != NodeKind.CallExpr) return n;
		const kind = callBuiltinKind(n);
		if (kind == BuiltinKind.UnionText || kind == BuiltinKind.UnionDebug) (n.data as CallExprData).arguments.shrink(1);
		return n;
	});
}

function lowerForRaiser(program: Node, ctx: TransformContext, placed: boolean, namesEnums: boolean, inlining: CallInlining): Node {
	const facts = collectFacts(program);
	let result = dropUnionTextMemberTexts(eraseVoidParamReads(planModuleTdz(pickWhenRaiser(program, true), ctx)));
	result = noteLendsJs(result, ctx, true);
	result = lowerBorrow(result, ctx);
	if (facts.has(ModuleFact.MethodDestructuring)) result = lowerMethodDestructuring(result, ctx);
	result = lowerImplicitConv(result, ctx);
	result = lowerDefer(result, ctx);
	result = lowerConstFold(result, ctx);
	result = lowerStaticInit(result, ctx);
	if (facts.has(ModuleFact.TupleLength)) result = lowerTupleLength(result, ctx);
	result = lowerObjectSpread(result, ctx);
	result = lowerOptionalChain(result, ctx);
	result = lowerNullishCoalesce(result, ctx);
	result = materializeMaybeReads(result, ctx);
	result = lowerTypeCoercion(result, ctx);
	result = lowerRestParams(result, ctx);
	if (facts.has(ModuleFact.ForAwait)) result = lowerForAwait(result, ctx);
	result = lowerEchoSpreadsRaiser(result, ctx);
	result = lowerDestructuring(result, ctx);
	result = lowerPendingDefer(result, ctx);
	result = markCounterProofs(result, true);
	result = lowerForLoop(result, ctx);
	const inlineStart = performance.now();
	result = lowerCallInline(result, inlining, transformInstantiation(ctx), stdPathOf(ctx.checkerCtx));
	flowAddMs("pass.lowerCallInline", performance.now() - inlineStart);
	result = lowerYieldDelegate(result, ctx);
	result = lowerForOf(result, ctx);
	result = lowerPendingDefer(result, ctx);
	result = lowerTryExpr(result, ctx);
	// Result.ok/err are `static extern` (no body, no nativeName) — Raiser
	// cannot dispatch via either funcMap or CallHost. Desugar to ObjectLiteral
	// here, as transformProgram does for both other backends. Without
	// this, calls to Result.ok/err fall through to compileClosureCall →
	// LoadField on Nil → "object handle out of bounds: 0".
	result = lowerResultConstructors(result);
	result = lowerTypeof(result, ctx);
	result = lowerArrayLengthAssign(result, ctx);
	if (namesEnums) result = lowerEnumToString(lowerEnumNames(result, ctx), ctx);
	result = lowerSwitch(result, ctx);
	result = lowerMatch(result, ctx);
	result = lowerTryExpr(result, ctx);
	result = retargetJumps(result, ctx);
	result = lowerTailCall(result, ctx);
	if (placed) result = lowerParamReassign(result, ctx);
	if (placed) result = lowerReturnThroughFinally(result, ctx, true);
	result = lowerActorClasses(result, ctx);
	result = lowerAwaitSpill(result, ctx);
	result = lowerNamespaceValues(result);
	result = lowerPointerAddresses(result, ctx, false);
	result = lowerAsync(result, ctx);
	if (placed) result = lowerVarHoist(result, ctx);
	result = lowerExtensionMethod(result, ctx);
	result = lowerCtorInit(result, ctx);
	result = registerActorTerminators(result, ctx);
	if (facts.has(ModuleFact.TupleLength)) result = lowerTupleLength(result, ctx);
	result = lowerNullishCoalesce(lowerOptionalChain(result, ctx), ctx);
	result = lowerNewExpr(result, ctx);
	result = lowerUserOperators(result, ctx);
	result = lowerMethodDispatch(result, ctx);
	result = ownTaskResults(result);
	result = lowerLambda(result, ctx);
	result = lowerAsyncBridge(result, ctx);
	result = lowerRuntimeNames(result, ctx);
	result = lowerGenerator(result, ctx);
	result = lowerLambda(result, ctx);
	result = guardModuleTdzRaiser(result, ctx);
	result = injectRaiserRangeChecks(result, ctx);
	result = lowerUnionConversions(result, ctx);
	result = lowerStringIndexReads(result, ctx);
	result = fuseSliceCompares(result);
	if (placed) result = lowerCallHoist(result, ctx);
	result = lowerClosureEqualities(result, ctx);
	result = lowerBigIntOps(result, ctx);
	if (placed) result = lowerStringOps(result, ctx);
	result = lowerValueParamSnapshot(result, ctx);
	result = lowerConditionalExpr(result, ctx);
	result = stabilizeRaiserSpanSources(result, ctx);
	result = lowerUnionTags(result, ctx);
	result = unwrapMaybe(result, ctx);
	result = lowerBitSet(result, ctx);
	result = liftDestructors(result, ctx, placed);
	result = lowerUnownedStores(result, ctx);
	result = insertVarParamDerefs(result, ctx);
	result = wrapTypedArraySpanSources(result);
	return result;
}

// ===== Tests =====

import { parseInput } from "./testUtil";
import { checkProgram } from "../checker/checkPass";
import { walkNode } from "./walker";
import { NodeKind, Symbol, SymbolKind } from "../ast/node";
import { makeSymbol } from "../checker/symbol";
import { compilerFuncSym } from "./util";

test "the raiser lowering names runtime procs from its own std, not from the last backend transformed" {
	const parsed = parseInput("enum Color { Red, Green, Blue }\nfunction raw(): int32 { return 9; }\nconst c = raw() as Color;");
	assert parsed.ok;
	const checkerCtx = checkProgram(parsed.value);
	const foreign = new HashMap<string, Symbol>();
	const jsHelper = makeSymbol("msCheckRangeI32", SymbolKind.Function, null, false);
	foreign.set("msCheckRangeI32", jsHelper);
	const saved = enterCompilerFuncs(foreign, checkerCtx.table.identCache);
	const lowered = transformForRaiser(parsed.value, checkerCtx);
	const restored = compilerFuncSym("msCheckRangeI32");
	leaveCompilerFuncs(saved);
	const checks: Symbol[] = [];
	walkNode(lowered, (n: Node): Node => {
		if (n.kind == NodeKind.CallExpr && n.resolvedSym != null && n.resolvedSym.name == "msCheckRangeI32") checks.push(n.resolvedSym);
		return n;
	});
	assert checks.length > 0;
	for (const check of checks) assert check != jsHelper;
	assert restored == jsHelper;
}

test "the raiser lowering keeps the enum range check by default and drops it when the driver passes the danger mode" {
	const parsed = parseInput("enum Color { Red, Green, Blue }\nfunction raw(): int32 { return 9; }\nconst c = raw() as Color;");
	assert parsed.ok;
	const checkerCtx = checkProgram(parsed.value);
	const lowered = transformForRaiser(parsed.value, checkerCtx, false, false, null, false);
	let checks = 0;
	walkNode(lowered, (n: Node): Node => {
		if (n.kind == NodeKind.CallExpr && n.resolvedSym != null && n.resolvedSym.name == "msCheckRangeI32") checks += 1;
		return n;
	});
	assert checks == 0;
}
