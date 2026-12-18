// MetaScript Compiler CLI — compile command

import { exit, exec, execFile, execFileCapture, execFileResult, findOnPath, argv, platform, cwd, env, pid, ProcessError } from "std/process";
import { decodeHexString } from "std/core/encoding";
import { InstantiationState } from "../checker/instantiationState";
import { watch, nextChanges, msIoRunOnce, writeSettled, writerCloseObservable, FsWatch, FsChanges } from "std/fs/watch";
import { exists, isDir, readDir, readFile, readFileBytes, writeFile, writeFileBytes, appendFile, remove, removeAll, rename } from "std/fs";
import { wellFormedString } from "std/core/string/bytes";
import { parseJson } from "std/serialize/json/parser";
import { getDynamicField, jsonToStringArray } from "std/serialize/json/accessors";
import { asString } from "std/serialize/json/types";
import { writeToolchainLine } from "./diagnosticSink";
import { writeStderr, writeStdout, readLine, stdinHasData, stdinDisableBuffering } from "std/io";
import { spawn as spawnChild, ChildProcess, ChildStream, ExitStatus } from "std/process/child";
import { ProcessErrorKind } from "std/process/errors";
import { isAlphanumeric, isDigit } from "../lexer/chars";
import { TestDeclData, NodeData, makeLoc, NodeFlag, BinaryExprData, CallExprData, NewExprData, ClassDeclData, DecoratedDeclData, EnumDeclData, ExportDeclData, IdentifierData, ImportDeclData, MacroInvocationData, FunctionDeclData, UpdateExprData, Node, NodeKind, ProgramData, Symbol, Type, SymbolKind, VariableDeclData, createNodeAt } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { exportedFunctionOf } from "../checker/decoratorHelpers";
import { duVariantMark, duVariantsFrom, replayDuVariants, heldNotesFrom, replayHeldNotes } from "../checker/types";
import { CheckerContext, CheckerError, stdSymbol, mintJournalOpen, mintJournalTake, replayMints, ExportedSymInfo, GcMode, dispatchOverridesFor, dispatchRegistryEntries, dispatchDeclaredEntry, installDispatchReadSink, DispatchRegistry, DispatchReadSink, DispMethodEntry, dispatchRegistryVersion, routineFlagTextMark, routineFlagTextKeysFrom, prewarmRoutineFlagTexts, hasErrors, hasFatalErrors, errorCount, findModuleExports, isGenericFn, isOutsideResolvedStd, isStaticExtensionSym, Severity, ExportRegistry, JsImportEntry, moduleItemPaths } from "../checker/context";
import { GeneratedProcs } from "../checker/dispatchRegistry";
import { checkModuleGraph, getPreludeContext, setGraphCheckTiming, loadStdGlobalImportModules, loadExtraGlobalImportModules, CheckSession, createCheckSession, stopIfRequested } from "../checker/orchestrator";
import { validateTypedAST } from "../checker/validate";
import { transformProgram, transformProgramHead, transformProgramTail, transformJsUnitBody, transformProgramMiddle, transformProgramFinish, TransformHead } from "../transform/index";
import { snapshotJsValueParams } from "../transform/lowering/valueParamSnapshot";
import { markJsProgramCursors } from "../transform/lowering/jsCursorMark";
import { snapshotJsViewArgs } from "../transform/lowering/jsViewArgSnapshot";
import { scanJsCells } from "../transform/lowering/jsVarParamLower";
import { declareProgramActorsJs, resetProgramActorsJs } from "../transform/lowering/awaitLower";
import { analyzeProgram, injectPrepared, prepareAnalysis, settleCallbackReaders } from "../analyzer/index";
import { enterLowerReads, leaveLowerReads, lowerDigest, lowerTreeDigest, lowerReadsOn, lowerOracleOn, lowerRowsOn, producedFactsOf, emitOracleOn, recordEmitOracle, lowerSymKey, beginTurnReads, endTurnReads, recordLowerTurns, noteMacroBodies, recordUnitFacts, recordLowerOracle, recordLowerRead, lowerSymKeyOf, loweredTreeText, ctorBoundText, lowerReadsOf, lowerReadsBOf, recordProducedReads, recordSeenReads, checkProducedReads, beginBodyDigests, endBodyDigests, noteBodiesBeforeAnalysis, publishedOf, armSettledReads, muteUnitFacts, captureSinkFormalsRows, lowerTypeKey } from "./transam/lowerReads";
import { loweredAMode, AProbe, probeLoweredA, standingFacts, loweredAProbeOn, loweredAProbeVerifyOn, loweredAReuseOn, probeLoweredALate, loadAnalysedAt, dropLoadedAnalysed, encodeAnalysedAt, applyAnalysedMoves, AReuse, AReuseIn, decideAnalysedReuse, reuseLine, noteAnalysedTree, finishAnalysedReuse, writeAnalysedUnions, greenCountBegin, greenCountOn, noteGreen, noteGreenTrees, greenCountsLine, LoweredAToWrite, LoweredALate, LATE_FACT_KINDS, CLAIMS_ALIVE, writeLoweredAUnits, writeLoweredALate } from "./transam/loweredA";
import { emittedMode, EmittedToWrite, writeEmittedRecords, emittedProbeOn, emittedReuseOn, buildEmitProbe, probeEmittedRecords, emittedTreeRow, emittedUnitTreeRow, standOnUnit, EmittedRecord, takeEmittedText, hitSourcesLine } from "./transam/emitted";
import { emitReadsOn } from "../codegen/c/context";
import { RwState, RwCapture, RwVerdict, rwOpen, unitKeyText, rwPlan, rwProbeAll, rwLoad, rwEncode, rwFlush, rwLine, rwCount, rwGuard, rwSensitive } from "./transam/loweredRw";
import { moduleFlagMark, moduleFlagsSince, replayModuleFlag } from "../transform/lowering/moduleTdz";
import { inferSinkParams, StoodSinks, SinkUndo, undoSinks } from "../analyzer/sinkInference";
import { LoweredHomes, LoweredGuard, LoweredPub, loweredSourceDigest, unitOwnSymbols, deferredTopSymbols, materializeStageT, homeCheckedModule, homeCheckerOps, stageTApply, loweredRoundTripOn, loweredRoundTripLine, stageLowered, readStagedLowered, loweredUnitsMode, loweredUnitsDir, loweredCensus, loweredCensusTables, loweredCtxTexts, loweredCtxAdded, applyLoweredCtxTexts, noteMinter, applyOpenUnit, materializeAnalysed, onNodeSectionMiss, nodesRestarted, OpenUnit, AnalysisDelta, markAnalysisStart, openAnalysisWindow, closeAnalysisWindow, movedRows, TAIL_COUNT, TAIL_OPS, TAIL_MINTS, TAIL_DU, TAIL_HELD, TAIL_TEXTS, TAIL_TEMP, TAIL_AN_OPS, TAIL_AN_MINTS, TAIL_AN_DU, TAIL_AN_HELD, TAIL_AN_TEXTS } from "./transam/lowered";
import { ContractClaim, routineOfKey, noteUnitDeclSymbols, noteUnitDeclNodes, StoodTypes, programFactKeys, WriteSummaries, contractClaims, createRoutineDecls, createWriteSummaries, noteProgramEdgeReads, noteProgramWrittenFields, noteUnitDecls, restoreContracts, restoreFacts, storedFactsDiffer, factClaims, unitGlobalsOf, unitGlobalFreesOf, reuseClones, settleUnitFacts, unitFactsText, WriteEffects, settledReadsOf, settledReadNow, SETTLED_READ_KINDS, TURN_READ_KINDS, turnReadHolds } from "../analyzer/writeEffects";
import { DrcContext } from "../analyzer/scope";
import { generateJSBundleModule, generateJSModule, hasTopLevelAwait, bundleModuleEvaluator, JsModuleResult } from "../codegen/js/jsgen";
import { SourceInfo, createSourceInfo, appendInfo, keepLines, toSourceMapJson, ignoredFileIndexes } from "../codegen/js/sourcemap";
import { BundleUnit, liveUnits, namedExternalImports } from "../codegen/js/reach";
import { stringify, jsonString } from "std/core/json";
import { createJSHelpers, escapeJSString, JsTreeLayout, createJsTreeLayout, relSpecBetween } from "../codegen/js/emit";
import { generateRaiserProject, analyzeForRaiser, RaiserModuleInput } from "../codegen/raiser/rgen";
import { projectLoopWrites } from "../codegen/raiser/statements";
import { RaiserBuiltChunks, ChunkReuse, HeldChunk, generateRaiserChunks, linkRaiserChunks, chunkReloadsApart } from "../codegen/raiser/chunks";
import { RaiserChunk } from "../raiser/chunk";
import { installCompileTimeReadSink } from "./meta/compileTimeReads";
import { installBodyReadSink, installDeclReadSink } from "../checker/bodyReads";
import { RaiserChunkSet, encodeRaiserChunk, encodeRaiserProgram } from "../raiser/chunk";
import { encodeRaiserArtifact, loadRaiserArtifact } from "../raiser/artifact";
import { RAISER_RUNTIME_FINGERPRINT } from "../raiser/fingerprint";
import { createFuncMap } from "../codegen/raiser/context";
import { takeNativeDemands, bridgeSource, isProgramModule } from "../codegen/raiser/nativeBridge";
import { loadBridgeLibrary } from "../raiser/nativeBridge";
import { registerNetworkHosts, runtimeHostRoutines, observeCompileTime } from "../raiser/hostTable";
import { HostRoutines, createHostRoutines } from "../raiser/hostRegistry";
import { createContext as createRaiserContext, load as raiserLoad, execute as raiserExecute, RaiserContext } from "../raiser/context";
import { RaiserModule } from "../raiser/module";
import { RaiserPrintSink } from "../raiser/marshal";
import { RaiserValueKind } from "../raiser/value";
import { factInlineDecls, factHeldInline, inlineFactRows, hcrBoundKey } from "../codegen/c/forward";
import { CModuleOutput, generatePreparedCModuleOutput, genHcrCoreDispatcher, genHcrImageDispatcher, genProjectDispatcher, prepareCModuleEmission, replayCModuleEmission, prepareTreeForEmission } from "../codegen/c/index";
import { isModuleGlobalVar, mangledFunctionName, mangledGlobalName, mangleModuleName, mangleProcName, safeName, setModuleNameRoots, moduleDisplayPath, buildModuleNameRoots, rootedModuleKey, registerModuleNames, registerItemPaths, overloadAt } from "../codegen/c/names";
import { aliveSetHasDecl, aliveSetHasSym, aliveSetHasModule, aliveSetImportsC, createAliveSet, AliveSet, CEmissionFacts, aliveSetFingerprint, factCoreUnit, sealEmissionTrace, TypeInfoKind } from "../codegen/c/context";
import { checkClaimRows } from "../codegen/c/claimRows";
import { genTestDispatcher } from "../codegen/c/test";
import { registerCoreParsers } from "../parser/statements/core";
import { computeAliveSet, reachRowModulesExtracted, StoredReach, HeldDecls, topDeclRows, topDeclSyms } from "../checker/reachability";
import { inferRaises, raiseRowUnitsCollected, captureStoodRaiseReads, raiseProducts, markStoodUnit, captureRaiseMarks, raiseMarks, keepRaiseRowsB, standingCallFlags, checkStoodTree, raiseUnitsLeftMarked, lateRowKey } from "../checker/raises";
import { KeptRaiseWalk, StoodRaises, UnitKeys } from "../checker/raisesState";
import { collectFreestandingAsync, collectWritableModuleBindings, emptyTopLevelMessage, freestandingAsyncLoc, refusesAsync, topLevelCallsAnything, writableModuleBindingMessage, FREESTANDING_ASYNC_MSG } from "../checker/freestanding";
import { refuseSyncAwaitOnJs } from "../checker/syncAwait";
import { refusePointerOpsOnJs } from "../checker/byteViews";
import { checkJsBundleExports, BundleExport } from "../checker/jsBundleExports";
import { jsBundleReferenceName, jsTreeFunctionName } from "../codegen/js/expressions";
import { jsEnumObject } from "../codegen/js/declarations";
import { KeyedOp, sealHookSyms, opMark, opsFrom, replayOps, opsReplayable, reuseOps, dropReusedOps, rankOpModules, setEmitEverywhere, seededNamesOf, replaySeededNames, sharedOpRead, opCanonRows, hookHomes, rebindOps, enterModuleOps, leaveModuleOps } from "../codegen/c/types";
import { declaredCompilerProc } from "../transform/util";
import { TargetInfo, hostTargetInfo, hasGenericParams, setConcurrentTypeQueries, typeNameOf } from "../checker/types";
import { sameType } from "../checker/compat";
import { SymbolFlag, hasFlag, isFlaggedImmutableModuleConst, moduleScopeSymbols, sealRoutineFlags, sealSymbols } from "../checker/symbol";
import { transformForNative } from "../transform/native/index";
import { transformForRaiser } from "../transform/raiserLowering";
import { CallInlining, PublishedOffers, publishedOffers, replayOffers } from "../transform/lowering/iterInline";
import { lowerNativeAccess } from "../transform/native/nativeLower";
import { liftHcrState } from "../transform/native/hcrLift";
import { HcrIndirectModule, HcrTypeLayout, HcrStorageTable, declaredTypeLayouts, hcrFunctions, lowerHcrIndirection, createHcrStorageTable, buildHcrStorage, coreUsesOfImages, hcrForeignOpsByModule } from "../transform/native/hcrIndirect";
import { hcrTypeCounts } from "./hcrCount";
import { lookupModuleCtx, lookupModuleProgram, registerModuleProgram, drainPendingInstances, distinctInstances, placeInstance, retainCheckedInstances, setInstanceHome, placedInstanceOf } from "../checker/instantiate";
import { setOuterProgramForComptime, setOuterCheckContext } from "./meta/callbacks";
import { markTypeOnlyImports } from "../checker/importElision";
import { TransformContext, createTransformContextWithChecker, swapCheckedDecls, restoreCheckedDecls, checkedDeclMark, pointedSince, pointDeclAt, CheckedWrite, logCheckedWrites, redoCheckedWrites } from "../transform/context";
import { resetLiftedOps, swapLiftedOps, copyLiftedOps } from "../transform/lowering/destructorLifting";
import { offerReadNow } from "../transform/lowering/iterInline";
import { ifaceDigest } from "./transam/digest";
import { createModuleGraph, findModule, addModule, ModuleGraph, Module, createModule, ModuleError, ErrorSeverity, planDynamicModules, evaluatedAlone, evaluationOrder, evaluationPositions, DynamicModulePlan } from "../module/graph";
import { canonicalModulePath, createFileSystemProvider, isCHeaderPath, loadModule, provideSource, SourceProvider, useImportRecords, importRecordReport } from "../module/loader";
import { registerStdUnitStamps } from "../checker/stdUnit";
import { registerPreludeStampFn, preludePackKey } from "../checker/preludePack";
import { modulePassIdentity } from "../checker/prelude";
import { ResolverConfig, createDefaultConfig, Backend } from "../module/resolver";
import { readLockfile, entryName, Lockfile } from "./package/lockfile";
import { wantersOf, PROJECT } from "./package/graph";
import { SourceKind } from "./package/version";
import { registrySrcPath, gitSrcPath, cacheRoot } from "./package/cache";
import { BuildSession, CompileArena, BuildStatus, DirectiveHit, LowerClaims, RaiserUnitMemo, DispatchFamilyRead, createBuildSession, startSessionBuild, startSessionlessBuild, enterNameRoot, instancesFingerprint, instanceIsKeyable, hcrTypeLayouts, sameClaims, beginLoweringGeneration, readsGeneration } from "./buildSession";
import { dbAnalyzeLowered, dbLower, dbStoreLowered } from "./transam/index";
import { logInferredCursors } from "../analyzer/cursors";
import { cloneNodeKeepSem, cloneNodeKeepSemInto } from "../monomorphize/clone";
import { DepsSection, defaultDepsSection, loadBuildConfig, targetMemoryMode } from "./buildConfig";
import { evaluateComptimeBlocks } from "./meta/comptime";
import { expandMacros } from "./meta/expand";
import { compileHostRoutines, loadCompileHosts, closeHostChildren, compileTimeObserver } from "./meta/hostTable";
import { CliOptions, BuildCacheState, DiagnosticSink, FileHashes, Target, CC_PREPARED, MODE_DANGER, MODE_RELEASE, MODE_DEBUG } from "./options";
import { emitDeclarations, DeclarationModule } from "./declarations";
import { callsWasmWrapper, wasmFunctionNames, wasmFunctionOf, withoutWasmFunctions } from "./wasmBoundary/placement";
import { InitUnit, ThunkLine, applyInitThunks, callInitThunks, decodeThunks, encodeThunks, getterName, keepLineOf, lineOf, movesToWasm, planInitThunks, thunkSource } from "./wasmBoundary/initOnce";
import { buildWasmHalf, jsCallsModulePath, wasmHalfDefines } from "./wasmBoundary/placementBuild";
import { installJsOnly, runsJs, moduleConstVerdicts } from "../checker/effects";
import { HeldUse, JsOnlyDecl, JsSideModule, WasmPlan, encodeAppends, encodeCreates, jsCallAppends, jsCallCreates, jsObjectFinder, jsOnlyDeclsNamedBy, noteJsOnlyDecls, objectViews, planJsCalls, planNamedJsCalls, splitPlan, wasmNamesOfModule, wasmPlaceOf } from "./wasmBoundary/jsCalls";
import { manifestFor, memberFunctions, initFunctions, BoundaryErrorClass, BoundaryFunction, BoundaryRefusal, InitCopy, JsObjectOf, MemberAccess, MemberUse } from "./wasmBoundary/manifest";
import { BoundaryKind } from "./wasmBoundary/boundaryKinds";
import { JS_CALLS_MODULE, wasmEntrySource } from "./wasmBoundary/wasmSide";
import { jsBindings, JsBindings } from "./wasmBoundary/jsSide";
import { placedModuleErrors, placedImportErrors, placedHeldUses, placedMemberUses, placedObjectUses, publicMemberUses } from "./wasmBoundary/refusals";
import { isWasmGlueModule, wasmReachedRoutines } from "../checker/sendable";
import { flowStart, flowStop, flowAddMs, flowTally, flowsEnabled, flowsWrite } from "./flows";
import {
	ListedTest, keepsFilteredTest, listedTestsReport, parseListedTests,
	skipsListedTest, testFilters, unmatchedTestFilters,
} from "./testSkip";
import { atomicWriteFile, writeOutput, printTiming, verboseLog, replaceExt, ensureDir, exeSuffix, soSuffix, outDirForMode, stopBuild, BUILD_STOPPED } from "./io";
import { compileC, compileCFile, trimRootList, withoutPreprocessorArgs, objectCompileArgs, compilePlanFor, useDriverPlans, driverPlansOn, NO_PLAN, CcPlan, includePrefix, buildPch, buildsPch, linkObjects, pdbLinkArg, dsymutilArgv, warmLinkPlan, archiveStatic, localiseStaticObjects, linkSolana, SBF_MAIN_NOINLINE_FLAG, reportsSbfFrameOverflow, appendFlag, foreignSourceFlags, cliCompileFlags, cliLinkFlags, resolveBpfClang, resolveSbfLinker, markCppCompile, isCppFile, getCompilerName, resolveLto, resolveSanitizerCC, toolchainHeaderRoot, resolveSbfObjcopy } from "./cc";
import { defineIdentity, definedValue, createDefineTable, initDefines, applyDefineSwitch, isDefined, isOptionDefine } from "./defines";
import { resolveCC, requirePreparedToolchain } from "./toolchain";
import { linkFlags as globalLinkFlags, linkObjects as globalLinkObjects } from "../utils/linkState";
import { initCache, registerLinkedFiles, buildStartMark, stableOFileFp, fullCompileCmd, isCompileCached, objectStoreKey, nativeStoreSource, moduleStoreSource, restoreNativeObject, restoreModuleObject, publishToStore, computeFingerprint, publishNativeObject, nativeDepFile, registerNativeDependencies, projectCacheChanged, projectRecordCurrent, writeProjectCache, emccSidecars, writeProjectDepFile, writeBuildDepFile, stableCFileFp, isCCodeCached, objectMissSummary, writeCSource, writeCompileFingerprintFp, moduleCompileFp, moduleCompileFpOf, moduleStoreSourceOf, moduleObjectFp, moduleDepFile, publishModuleObject, headerSearch, invalidateCompileCache, isLinkCached, writeLinkCache, linkStoreKey, restoreLinked, publishLinked, cacheDir, compileCacheDir, headerModuleKey, lookupHeaderModule, storeHeaderModule, toolchainStamp, compilerStamp, compilerStampOf, objectStamp, stdTreeStamp, writePchManifest, pchManifestCurrent, setToolchainHeaderRoot } from "./cache";
import { stampMemoRoot } from "../utils/cachePaths";
import { writeTmp } from "../utils/stampDirs";
import { hashContent } from "../utils/contentHash";
import { lineText } from "../utils/sourceLines";
import { splitCcFlags, quoteCcArg } from "../utils/commandLine";
import { error, success, bold, dim, green, red, yellow, cyan, blue } from "../utils/color";
import { resolveRuntimeDir, compilerExe, findProjectRoot } from "../utils/path";
import { System, exitCodeBits } from "../utils/system";
import { join, isAbsolute, dirname, basename, relative, normalize, extname } from "std/fs/path";
import { HcrAbiExport, HcrModuleAbi, HcrReloadDecision, HcrReloadKind, HcrReloadReason, buildHcrModuleAbi, classifyHcrReload, createHcrAbiExport, hcrAbiFingerprint, hcrLayoutKey, hcrReloadDiagnostic, hcrSignatureKey, parseHcrAbiBundle, serializeHcrAbiBundle } from "./hcrAbi";
import { VERSION } from "./usage";

registerPreludeStampFn((): string => compilerStampOf(new FileHashes()), (stdPath: string): string => stdTreeStamp(new FileHashes(), stdPath));
registerStdUnitStamps((): string => compilerStampOf(new FileHashes()));

// ===== Build Helpers =====

// Build ResolverConfig from CLI target + optional build.ms resolve section.

interface DepDeclaration {
	name: string;
	spec: string;
	root: string;
	declarer: string;
}

function addFileDepRoots(
	system: Readonly<System> | null,
	deps: DepsSection,
	baseDir: string,
	roots: DepsSection,
	depth: int32,
	manifests: string[] | null,
	declarer: string,
	declared: DepDeclaration[],
): void {
	if (depth > 20) return; // prevent runaway on deep non-cyclic trees
	let i = 0;
	while (i < deps.keys.length) {
		const name = deps.keys[i];
		const ver = deps.values[i];
		if (ver.length > 5 && ver.slice(0, 5) == "file:") {
			const relPath = ver.slice(5, ver.length);
			const absPath = isAbsolute(relPath) ? relPath : join(baseDir, relPath);
			declared.push({ name, spec: ver, root: absPath, declarer });
			let alreadyVisited = false;
			for (const v of roots.values) { if (v == absPath) alreadyVisited = true; }
			if (!alreadyVisited) {
				roots.keys.push(name);
				roots.values.push(absPath);
				// Recursively read this dep's own build.ms for transitive file: deps
				const depBuildMs = join(absPath, "build.ms");
				if (manifests != null) manifests.push(depBuildMs);
				if (exists(depBuildMs)) {
					const depCfg = loadBuildConfig(depBuildMs, false, system);
					if (depCfg.valid) {
						addFileDepRoots(system, depCfg.deps, absPath, roots, depth + 1, manifests, name, declared);
						addFileDepRoots(system, depCfg.devDeps, absPath, roots, depth + 1, manifests, name, declared);
					}
				}
			}
		}
		i = i + 1;
	}
}

function fileDepWalk(system: Readonly<System> | null, projectRoot: string, manifests: string[] | null, declared: DepDeclaration[]): DepsSection {
	const roots = defaultDepsSection();
	if (projectRoot != "") {
		const manifest = join(projectRoot, "build.ms");
		if (manifests != null) manifests.push(manifest);
		const cfg = loadBuildConfig(manifest, false, system);
		if (cfg.valid) {
			addFileDepRoots(system, cfg.deps, projectRoot, roots, 0, manifests, PROJECT, declared);
			addFileDepRoots(system, cfg.devDeps, projectRoot, roots, 0, manifests, PROJECT, declared);
		}
	}
	return roots;
}

export function fileDepRoots(system: Readonly<System> | null, projectRoot: string, manifests: string[] | null = null): DepsSection {
	return fileDepWalk(system, projectRoot, manifests, []);
}

function projectNamesLocked(system: Readonly<System> | null, projectRoot: string, name: string): boolean {
	const cfg = loadBuildConfig(join(projectRoot, "build.ms"), false, system);
	if (!cfg.valid) return false;
	for (const section of [cfg.deps, cfg.devDeps]) {
		const at = section.keys.indexOf(name);
		if (at >= 0 && !section.values[at].startsWith("file:")) return true;
	}
	return false;
}

function lockDeclarers(system: Readonly<System> | null, projectRoot: string, lock: Lockfile, name: string): string[] {
	const declarers: string[] = projectNamesLocked(system, projectRoot, name) ? [PROJECT] : [];
	for (const want of wantersOf(lock, [], name)) if (!declarers.includes(want.dependent)) declarers.push(want.dependent);
	return declarers;
}

function rootConflicts(system: Readonly<System> | null, declared: DepDeclaration[]): string[] {
	const problems: string[] = [];
	const reported: string[] = [];
	for (const first of declared) {
		if (reported.includes(first.name)) continue;
		const roots: string[] = [];
		const texts: string[] = [];
		const declarers: string[][] = [];
		for (const d of declared) {
			if (d.name != first.name) continue;
			const root = canonicalModulePath(system, d.root);
			const at = roots.indexOf(root);
			if (at < 0) {
				roots.push(root);
				texts.push(d.spec.startsWith("file:") ? `${d.spec} (${d.root})` : d.spec);
				declarers.push([d.declarer]);
			} else if (!declarers[at].includes(d.declarer)) {
				declarers[at].push(d.declarer);
			}
		}
		if (roots.length < 2) continue;
		reported.push(first.name);
		const wanted: string[] = [];
		for (let i = 0; i < texts.length; i++) wanted.push(`${texts[i]} wanted by ${declarers[i].join(", ")}`);
		problems.push(`${first.name} has two roots in the graph: ${wanted.join("; ")}. A package name resolves to one directory for the whole build, so the graph needs one root of ${first.name}`);
	}
	return problems;
}

export function depRoots(system: Readonly<System> | null, projectRoot: string, manifests: string[] | null = null, conflicts: string[] | null = null): DepsSection {
	const declared: DepDeclaration[] = [];
	const roots = fileDepWalk(system, projectRoot, manifests, declared);
	const lockPath = projectRoot != "" ? join(projectRoot, "msc.lock") : "msc.lock";
	if (manifests != null) manifests.push(lockPath);
	const lock = readLockfile(lockPath);
	if (lock.ok) {
		for (const entry of lock.value.entries) {
			const name = entryName(entry.key);
			let srcPath = "";
			let spec = "";
			if (entry.source == SourceKind.Git && entry.url != "" && entry.commit != "") {
				srcPath = gitSrcPath(entry.url, entry.commit);
				spec = `git:${entry.url}@${entry.commit}`;
			} else if (entry.version != "") {
				srcPath = registrySrcPath(name, entry.version);
				spec = `${name}@${entry.version}`;
			}
			if (srcPath != "") {
				roots.keys.push(name);
				roots.values.push(srcPath);
				if (conflicts != null && declared.some((d: DepDeclaration): boolean => d.name == name)) {
					for (const declarer of lockDeclarers(system, projectRoot, lock.value, name)) declared.push({ name, spec, root: srcPath, declarer });
				}
			}
		}
	}
	if (conflicts != null) for (const problem of rootConflicts(system, declared)) conflicts.push(problem);
	return roots;
}

function runtimeRootOf(opts: CliOptions): string {
	return opts.runtimeRoot != "" ? opts.runtimeRoot : resolveRuntimeDir();
}

function runtimeStdPath(opts: CliOptions): string {
	const root = runtimeRootOf(opts);
	return root != "" ? join(root, "std") : "std";
}

export function buildResolverConfig(
	target: Target,
	opts: CliOptions,
	manifests: string[] | null = null,
	conflicts: string[] | null = null,
): ResolverConfig {
	const resolve = opts.resolve;
	const backend = match (target) {
		Target.C => opts.targetOs == "wasm" || opts.targetOs == "emcc" ? Backend.Wasm : Backend.C,
		Target.JS => Backend.JS,
		Target.Raiser => Backend.Raiser,
	};
	const config = createDefaultConfig(backend, runtimeStdPath(opts));
	config.defines = opts.defines;
	// Override with build.ms settings if provided
	if (resolve.extensions.length > 0) {
		config.extensions = [...resolve.extensions];
	}
	if (resolve.searchPaths.length > 0) {
		config.searchPaths = [...resolve.searchPaths];
	}
	if (resolve.aliasKeys.length > 0) {
		config.aliasKeys = [...resolve.aliasKeys];
		config.aliasValues = [...resolve.aliasValues];
	}
	const found: string[] = [];
	const roots = depRoots(opts.system, opts.projectRoot, manifests, found);
	if (conflicts != null) {
		for (const problem of found) conflicts.push(problem);
	} else if (found.length > 0) {
		for (const problem of found) printError(opts, problem);
		stopBuild(opts);
	}
	let ri = 0;
	while (ri < roots.keys.length) {
		config.aliasKeys.push(roots.keys[ri]);
		config.aliasValues.push(roots.values[ri]);
		ri = ri + 1;
	}
	return config;
}

// Report graph-level errors (e.g., missing entry) and circular dep warnings.
function reportGraphErrors(opts: CliOptions, graph: ModuleGraph): void {
	const hook = opts.structuredErrorHook;
	for (const err of graph.errors) {
		if (hook != null) hook("", { message: err, line: 0, column: 0, severity: ErrorSeverity.Error });
		else {
			recordDiagnostic(opts.diagnostics, diagnosticJson("", 0, 0, "error", `graph error: ${err}`));
			printDiag(red("graph error: ") + err);
		}
	}
	for (const dep of graph.circularDeps) {
		let circMsg = `circular import: ${dep.fromPath} <-> ${dep.toPath}`;
		if (hook != null) {
			hook(dep.fromPath, { message: circMsg, line: dep.importLine as int32, column: 0, severity: ErrorSeverity.Warning });
			continue;
		}
		if (dep.importLine > 0) {
			circMsg = circMsg + ` (line ${dep.importLine})`;
		}
		recordDiagnostic(opts.diagnostics, diagnosticJson("", 0, 0, "warning", circMsg));
		printDiag(yellow("warning: ") + circMsg);
	}
}

// Get a specific line from source text (1-based line number)
function getSourceLine(source: string, lineNum: number): string {
	if (source.byteLength == 0 || lineNum <= 0) return "";
	return lineText(source, lineNum as int32);
}

function printDiag(line: string): void {
	writeToolchainLine(line);
}

function jsonText(s: string): string {
	return stringify(jsonString(s));
}

function jsonTexts(values: string[]): string {
	const items: string[] = [];
	for (const value of values) items.push(jsonText(value));
	return `[${items.join(",")}]`;
}

function diagnosticJson(file: string, line: int32, column: int32, severity: string, message: string): string {
	return `{"file":${jsonText(file)},"line":${line},"col":${column},"severity":"${severity}","message":${jsonText(message)}}`;
}

function appendEvent(path: string, name: string, commaFields: string): boolean {
	if (path == "") return true;
	const line = `{"v":1,"t":${Math.floor(Date.now()) as int64},"event":"${name}"${commaFields}}\n`;
	if (path == "-") {
		writeStdout(line);
		return true;
	}
	return appendFile(path, line).ok;
}

function emitEventTo(opts: CliOptions, path: string, name: string, commaFields: string): void {
	if (appendEvent(path, name, commaFields)) return;
	printError(opts, `cannot write the event to '${path}'`);
	exit(1);
}

function emitEvent(opts: CliOptions, name: string, commaFields: string): void {
	emitEventTo(opts, opts.diagnostics.eventsPath, name, commaFields);
}

function plainText(s: string): string {
	let out = "";
	let i: int32 = 0;
	while (i < s.byteLength) {
		if (s.byteAt(i) == 27 && i + 1 < s.byteLength && s.byteAt(i + 1) == "[".code) {
			i += 2;
			while (i < s.byteLength && s.byteAt(i) != "m".code) i += 1;
			i += 1;
		} else {
			out = out + s.byteSlice(i, i + 1);
			i += 1;
		}
	}
	return out;
}

function recordDiagnostic(sink: DiagnosticSink, json: string): void {
	if (sink.eventsPath != "") sink.eventDiagnostics.push(json);
	if (sink.verifyCollecting) sink.verifyDiagnostics.push(json);
	if (sink.verifyFile != "" && !appendFile(sink.verifyFile, `${json}\n`).ok) {
		printDiag(`error: incremental verify cannot write the diagnostic to '${sink.verifyFile}'`);
		exit(1);
	}
}

function recordError(opts: CliOptions, message: string): void {
	recordDiagnostic(opts.diagnostics, diagnosticJson("", 0, 0, "error", plainText(message)));
}

function printError(opts: CliOptions, message: string): void {
	recordError(opts, message);
	printDiag(`${error("error")}: ${message}`);
}

function printErrorOut(opts: CliOptions, message: string): void {
	recordError(opts, message);
	console.log(`${error("error")}: ${message}`);
}

// Render a single structured error in Rust-style format
function renderModuleError(opts: CliOptions, modPath: string, source: string, e: ModuleError): void {
	recordDiagnostic(opts.diagnostics, diagnosticJson(modPath, e.line, e.column, e.severity == ErrorSeverity.Warning ? "warning" : "error", e.message));
	const hook = opts.structuredErrorHook;
	if (hook != null) {
		hook(modPath, e);
		return;
	}
	// Header: "error: message" or "warning: message"
	const isWarn = e.severity == ErrorSeverity.Warning;
	const levelStr = match (isWarn) {
		true => bold(yellow("warning")),
		false => bold(red("error")),
	};
	printDiag(levelStr + ": " + bold(e.message));

	// Location: "  --> file:line:col"
	if (e.line > 0) {
		let locStr = `  ${bold(cyan("-->"))} ${modPath}:${e.line}`;
		if (e.column > 0) {
			locStr = `${locStr}:${e.column}`;
		}
		printDiag(locStr);

		// Source line + caret
		const srcLine = getSourceLine(source, e.line);
		if (srcLine.byteLength > 0) {
			const lineNumStr = e.line.toString();
			const pad = "   ";
			// Separator: "   |"
			printDiag(blue(pad + " |"));
			// Source:    "42 | source code here"
			printDiag(blue(lineNumStr + " | ") + srcLine);
			// Caret:    "   |     ^^^"
			if (e.column > 0) {
				let caretPad = "";
				let ci = 0;
				while (ci < e.column - 1 && ci < 4096) {
					caretPad = caretPad + " ";
					ci = ci + 1;
				}
				printDiag(blue(pad + " | ") + caretPad + green("^"));
			}
		}
	} else {
		// No line info — show file only
		printDiag(`  ${bold(cyan("-->"))} ${modPath}`);
	}
	printDiag("");
}

// Report per-module errors without exiting (for non-fatal type errors).
let _renderErrorMax: int32 = 0;

function overErrorMax(rendered: int32): boolean {
	return _renderErrorMax > 0 && rendered >= _renderErrorMax;
}

function reportModuleErrors(opts: CliOptions, graph: ModuleGraph, prefix: string): void {
	let rendered: int32 = 0;
	for (const mod of graph.modules) {
		if (mod.errors.length > 0) {
			for (const e of mod.errors) {
				if (overErrorMax(rendered)) return;
				renderModuleError(opts, mod.path, mod.rawSource, e);
				rendered = rendered + 1;
			}
		}
	}
}

// Abort build if checker found fatal errors (e.g. assert outside test block).
// Standard reference equivalent: globalError raises recoverable error.
function exitOnFatalCheckerErrors(opts: CliOptions, ctx: CheckerContext, modPath: string, source: string): void {
	if (!hasFatalErrors(ctx)) return;
	for (const e of ctx.errors) {
		if (e.fatal) {
			renderModuleError(opts, modPath, source, {
				message: e.message,
				line: e.line,
				column: e.column,
				severity: ErrorSeverity.Error,
			});
		}
	}
	stopBuild(opts);
}

// Macro-machinery diagnostics (body compile failures, evaluator unavailable) are
// severity-Error but never fatal — exitOnFatalCheckerErrors lets them through.
function exitOnCheckerErrors(opts: CliOptions, ctx: CheckerContext, modPath: string, source: string): void {
	if (!hasErrors(ctx)) return;
	for (const e of ctx.errors) {
		if (e.severity != Severity.Error) continue;
		renderModuleError(opts, modPath, source, {
			message: e.message,
			line: e.line,
			column: e.column,
			severity: ErrorSeverity.Error,
		});
	}
	stopBuild(opts);
}

// Report per-module ERRORS and exit if any found. Warning-severity entries
// (e.g. surfaced C-header diagnostics) are left for reportModuleErrors to
// render once — rendering them here too would double-print, and exiting on
// them would turn every warning fatal.
function exitOnModuleErrors(opts: CliOptions, graph: ModuleGraph, prefix: string): void {
	let hasErr = false;
	let rendered: int32 = 0;
	for (const mod of graph.modules) {
		for (const e of mod.errors) {
			if (e.severity != ErrorSeverity.Error) continue;
			hasErr = true;
			if (overErrorMax(rendered)) continue;
			renderModuleError(opts, mod.path, mod.rawSource, e);
			rendered = rendered + 1;
		}
	}
	if (hasErr) stopBuild(opts);
}

// Load module graph, validate, and cross-module type check. Exits on errors.
// Always config-aware — uses ResolverConfig for backend extensions, std/, search paths.
// What the graph check produced, read by the build loops after it.
interface CheckedGraph {
	graph: ModuleGraph;
	registry: ExportRegistry;
	preludeCtx: CheckerContext;
}

// Global set of compiled .o file paths — deduplicates @compile directives across modules.
// Reference parity: @compile directive processes each unique file path exactly once.
let _compiledOFiles: HashSet<string> = new HashSet<string>();
let _directiveMemos: HashMap<string, DirectiveHit[]> | null = null;

function resetCompiledOFiles(): void {
	_compiledOFiles = new HashSet<string>();
}

// Resolve the memory mode the build will actually run with, BEFORE the graph is
// checked — the checker needs it (freestanding async gate) and it must agree
// with what codegen/cc see later.
// Mutates opts so every later consumer reads one resolved value.
export function resolveTargetGcMode(opts: CliOptions): void {
	opts.gcMode = targetMemoryMode(opts.targetOs, opts.gcExplicit ? opts.gcMode : "");
}

// String memory mode → checker enum. Single spelling of the mapping that
// applyGcMode and the per-module stamping in cmdBuildC/cmdTest repeat.
export function gcModeOf(gc: string): GcMode {
	if (gc == "none") return GcMode.None;
	if (gc == "manual") return GcMode.Manual;
	return GcMode.Drc;
}

// Apply --mm flag: set GcMode on the shared prelude context so all modules inherit it.
// analyzeProgram checks ctx.gcMode and skips DRC injection for None/Manual.
export function applyGcMode(opts: CliOptions, preludeCtx: CheckerContext): void {
	if (preludeCtx == null) return;
	preludeCtx.gcMode = gcModeOf(opts.gcMode);
	preludeCtx.targetOs = opts.targetOs;
	preludeCtx.targetInfo = opts.targetInfo;
}

// Loader-half timing gate, twin of the orchestrator's setGraphCheckTiming —
// both fire under -t so one flag split stays observable in one place.
let graphLoadTiming: boolean = false;
export function setGraphLoadTiming(on: boolean): void {
	graphLoadTiming = on;
}

function moduleNameProjectRoot(system: Readonly<System> | null, entryPath: string, projectRoot: string): string {
	const entry = canonicalModulePath(system, entryPath);
	if (projectRoot != "" && exists(join(projectRoot, "build.ms"))) {
		const root = canonicalModulePath(system, projectRoot);
		if (entry.startsWith(`${root}/`)) return root;
	}
	return dirname(entry);
}

function readWasmPlan(opts: CliOptions): WasmPlan {
	if (opts.wasmInits == "") return { thunks: "", appends: [], creates: [] };
	const text = readFile(opts.wasmInits);
	if (!text.ok) {
		printError(opts, `internal: cannot read ${opts.wasmInits}: ${text.error.message}`);
		throw new Error(BUILD_STOPPED);
	}
	return splitPlan(text.value);
}

function readInitThunks(opts: CliOptions): ThunkLine[] {
	const lines = decodeThunks(readWasmPlan(opts).thunks);
	if (!lines.ok) {
		printError(opts, lines.error);
		throw new Error(BUILD_STOPPED);
	}
	return lines.value;
}

function appendToModule(opts: CliOptions, provider: SourceProvider, modulePath: string, text: string): void {
	const source = provideSource(provider, modulePath);
	if (!source.ok) {
		printError(opts, `internal: the wasm half cannot read '${modulePath}': ${source.error}`);
		throw new Error(BUILD_STOPPED);
	}
	provider.sources.set(modulePath, source.value + text);
}

function createWasmPlanModule(opts: CliOptions, provider: SourceProvider, modulePath: string): void {
	if (provideSource(provider, modulePath).ok) {
		printError(opts, `internal: the wasm half was told to create '${modulePath}', which already exists`);
		throw new Error(BUILD_STOPPED);
	}
	provider.sources.set(modulePath, "");
}

function appendWasmPlan(provider: SourceProvider, opts: CliOptions): void {
	for (const path of readWasmPlan(opts).creates) createWasmPlanModule(opts, provider, path);
	for (const line of readInitThunks(opts)) {
		if (!line.keep) appendToModule(opts, provider, line.modulePath, thunkSource(line));
	}
	for (const a of readWasmPlan(opts).appends) appendToModule(opts, provider, a.modulePath, `\n${a.source}\n`);
}

function testRunnerPath(system: Readonly<System> | null, stdPath: string): string {
	return canonicalModulePath(system, join(stdPath, "test/runner.cms"));
}

export function installModuleNameRoots(stdPath: string, project: string): void {
	const packages = cacheRoot();
	setModuleNameRoots({
		compiler: stdPath != "" ? dirname(stdPath) : "",
		packages: packages != "" ? `${packages}/extracted` : "",
		project,
		uniqueNames: new HashMap<string, string>(),
	});
}

function loadAndCheckGraph(entryPath: string, config: ResolverConfig, opts: CliOptions, session: CheckSession, targetInfo: TargetInfo, gcMode: GcMode = GcMode.Drc, testBuild: boolean = false, beforeCheck: ((graph: ModuleGraph) => void) | null = null): CheckedGraph {
	if (opts.verbose) verboseLog(`loading module graph from ${entryPath}`);
	session.routines.loopLimit = opts.vmIterations;
	installModuleNameRoots(config.stdPath, moduleNameProjectRoot(opts.system, entryPath, opts.projectRoot));
	const provider = createFileSystemProvider(opts.system);
	provider.headerStore = { dir: compileCacheDir(opts), stamp: toolchainStamp(opts.cacheState), key: headerModuleKey, lookup: lookupHeaderModule, store: storeHeaderModule };
	if (opts.wasmHalf) appendWasmPlan(provider, opts);

	// Load preludes FIRST so they end up at the start of graph.loadOrder.
	// loadOrder is the init order (see genProjectDispatcher in codegen/c/index.ms);
	// preludes are implicit deps of every user module, so their module-level
	// globals (e.g. INITIAL_CAPACITY in std/core/struct.ms) must be ready
	// before any user-module __Init000 touches them.
	const graph = createModuleGraph();
	graph.system = opts.system;
	graph.wasmGlueModule = opts.wasmHalf ? canonicalModulePath(opts.system, join(dirname(opts.wasmInits), `${JS_CALLS_MODULE}.ms`)) : "";
	graph.wasmHalfEntry = opts.wasmHalf ? canonicalModulePath(opts.system, entryPath) : "";
	// Split the "graph load+check" phase: this block is the LOADER half
	// (parse of every module in the closure — prelude tree included), the
	// orchestrator PROFILE line covers the check half. Build-perf §1.
	const backendExt = config.extensions.length > 0 ? config.extensions[0] : ".cms";
	const _gl0 = performance.now();
	const fLoad = flowStart();
	const keptParses = session.keep && !testBuild && config.stdPath != "";
	if (config.stdPath != "") {
		loadPreludeModules(graph, provider, config, keptParses);
		if (testBuild) loadModule(graph, testRunnerPath(opts.system, config.stdPath), provider, config, 1);
	}
	const _pl0 = performance.now();
	flowAddMs("graph.loadPrelude", _pl0 - _gl0);
	useImportRecords(provider, keptParses, config);
	try {
		const _r = loadModule(graph, entryPath, provider, config, 1);
		for (const path of opts.jsEntries) {
			loadModule(graph, canonicalModulePath(opts.system, path), provider, config, 1);
		}
	} finally {
		useImportRecords(provider, false, config);
	}
	registerModuleNames(buildModuleNameRoots(), graph.loadOrder);
	flowStop("graph.load", fLoad);
	if (graphLoadTiming) {
		const ht = provider.headers;
		console.log(`    graphLoad: preludeMods=${performance.now() - _gl0}ms entryTree=${performance.now() - _pl0}ms modules=${graph.loadOrder.length} imports=${importRecordReport(provider.importRecords)} headers=${ht.ms}ms/${ht.n} hits=${ht.hits}`);
	}

	const fLoadErrors = flowStart();
	reportGraphErrors(opts, graph);
	if (graph.errors.length > 0) stopBuild(opts);
	exitOnModuleErrors(opts, graph, "error");
	if (testBuild) dropUntestedTestDecls(graph, testedModules(graph.loadOrder, entryPath, config.stdPath, opts));
	if (testBuild && opts.testsSkipFrom != "") dropListedTestDecls(opts, graph, opts.testsSkipFrom);
	if (testBuild && opts.testsFilters.length > 0) dropUnfilteredTestDecls(graph, opts.testsFilters);

	flowStop("graph.errors", fLoadErrors);
	if (opts.verbose) verboseLog("cross-module type check");
	// Pass targetOs through so @platform("...") directives are filtered against
	// the build target during collectDirectives. Without this, modules check
	// with stale ctx.targetOs → mac directives leak into a cross-compile
	// windows build's linkFlags().
	if (beforeCheck != null) beforeCheck!(graph);
	const fCheck = flowStart();
	const registry = checkModuleGraph(graph, config.stdPath, backendExt, opts.targetOs, targetInfo, gcMode, config, session, opts.strictNullChecks, opts.appMode, opts.mode == MODE_DEBUG);
	flowStop("graph.check", fCheck);
	const checked: CheckedGraph = { graph, registry, preludeCtx: getPreludeContext() };
	if (session.preludeStale != "") return checked;
	const fErrors = flowStart();
	reportModuleErrors(opts, graph, "type error");
	// Standard reference parity (main.nim: `if conf.errorCounter > 0: return` before
	// cgenWriteModules): the gate lives in the shared funnel, so no command can reach
	// codegen with type errors. reportModuleErrors already rendered them — count only.
	let graphErrors = 0;
	for (const mod of graph.modules) {
		for (const e of mod.errors) {
			if (e.severity == ErrorSeverity.Error) graphErrors = graphErrors + 1;
		}
	}
	if (graphErrors > 0) {
		if (opts.structuredErrorHook == null) printError(opts, `${graphErrors} type error(s) found, stopping before codegen`);
		stopBuild(opts);
	}
	flowStop("graph.errors", fErrors);
	const fTypeOnly = flowStart();
	if (session.keep) markTypeOnlyImports(graph, config.stdPath, session.runtimeUses, session.rechecked);
	else markTypeOnlyImports(graph, config.stdPath);
	flowStop("graph.typeOnly", fTypeOnly);
	return checked;
}

// Load prelude modules (globalImports) into the module graph.
// Extension resolved by the resolver based on target backend.
//
// Each std module's imports come from its own import record when its source and the parse defines
// match one (module/loader.ms Import Records), so a warm build lexes and parses no std module;
// a miss parses the module and stores the record. Outside a kept session records serve the std closure only.
function loadPreludeModules(graph: ModuleGraph, provider: SourceProvider, config: ResolverConfig, keptParses: boolean): void {
	useImportRecords(provider, config.stdPath != "", config);
	try {
		loadStdGlobalImportModules(graph, provider, config);
	} finally {
		useImportRecords(provider, false, config);
	}
	useImportRecords(provider, keptParses, config);
	try {
		loadExtraGlobalImportModules(graph, provider, config);
	} finally {
		useImportRecords(provider, false, config);
	}
}

// Stored result of Phase A (transform all modules) for Phase B (DCE) and Phase C (codegen).
interface ProcessedModule {
	program: Node;
	ctx: CheckerContext;
	modPath: string;
}

interface FsAsyncHit {
	modPath: string;
	source: string;
	line: int32;
	column: int32;
}

interface A2Timers {
	mono: number;
	macro: number;
	xform: number;
	native: number;
	analyze: number;
	lower: number;
}

interface A2Job {
	modPath: string;
	source: string;
	opts: CliOptions;
	stdPath: string;
	hcrSlot: int32;
	hcrModules: HcrIndirectModule[];
	fsAsyncHits: FsAsyncHit[];
	timers: A2Timers;
	diagnostics: ModuleError[];
	instances: Node[];
	cloneInput: boolean;
	staleCursors: Symbol[];
	ran: boolean;
	claims: LowerClaims;
	asyncModuleBody: boolean;
	writeTables: WriteSummaries;
	liftTables: WriteSummaries;
	errBase: int32;
	nativeCtx: TransformContext | null;
	prepared: DrcContext | null;
	preparedContracts: ContractClaim[] | null;
	transformOps: KeyedOp[];
	opClosure: HashSet<string>;
	opView: HashSet<string>;
	opMarkAt: int32;
	opHeadEnd: int32;
	ctorBound: string;
	headOps: KeyedOp[];
	head: TransformHead | null;
	delta: AnalysisDelta;
}

function opsText(ops: KeyedOp[]): string[] {
	return ops.map((op: KeyedOp): string => `${op.key}=${op.sym.name}`);
}

function claimsChange(before: LowerClaims, after: LowerClaims): string {
	const was = opsText(before.ops);
	const now = opsText(after.ops);
	const gone = was.filter((t: string): boolean => !now.includes(t));
	const added = now.filter((t: string): boolean => !was.includes(t));
	if (gone.length > 0 || added.length > 0) return `ops no longer lifted: ${gone.join(", ")}; newly lifted: ${added.join(", ")}`;
	if (was.join("\n") != now.join("\n")) return `the same ops in another order`;
	if (before.contracts.length != after.contracts.length) return `contracts ${before.contracts.length} -> ${after.contracts.length}`;
	for (let i = 0; i < before.contracts.length; i += 1) {
		const change = contractChange(before.contracts[i], after.contracts[i]);
		if (change != "") return `contract ${i} of ${before.contracts[i].fn.name}: ${change}`;
	}
	return "no difference found";
}

function routineText(s: Symbol | null): string {
	return s == null ? "-" : `${s.modulePath}:${s.name}#${s.disamb}`;
}

function contractChange(a: ContractClaim, b: ContractClaim): string {
	if (routineText(a.fn) != routineText(b.fn)) return `routine ${routineText(a.fn)} -> ${routineText(b.fn)}`;
	if (routineText(a.clone) != routineText(b.clone)) return `clone ${routineText(a.clone)} -> ${routineText(b.clone)}`;
	if (a.params.join(",") != b.params.join(",")) return `params ${a.params.join(",")} -> ${b.params.join(",")}`;
	if (a.slots.join(",") != b.slots.join(",")) return `slots ${a.slots.join(",")} -> ${b.slots.join(",")}`;
	for (let i = 0; i < a.holders.length; i += 1) {
		const x = a.holders[i];
		const y = b.holders[i];
		if ((x == null) != (y == null)) return `holder of ${a.slots[i]} ${x == null ? "none" : typeNameOf(x)} -> ${y == null ? "none" : typeNameOf(y)}`;
		if (x != null && x !== y && !sameType(x!, y!)) return `holder of ${a.slots[i]} ${typeNameOf(x)} -> ${typeNameOf(y)}, another type`;
	}
	return "";
}

function hasErrorsFrom(ctx: CheckerContext, base: int32): boolean {
	for (let i = base; i < ctx.errors.length; i += 1) {
		if (ctx.errors[i].severity == Severity.Error) return true;
	}
	return false;
}

function truncateErrors(ctx: CheckerContext, base: int32): void {
	while (ctx.errors.length > base) ctx.errors.pop();
}

function exitOnCheckerErrorsFrom(opts: CliOptions, ctx: CheckerContext, base: int32, modPath: string, source: string): void {
	if (!hasErrorsFrom(ctx, base)) return;
	for (let i = base; i < ctx.errors.length; i += 1) {
		const e = ctx.errors[i];
		if (e.severity != Severity.Error) continue;
		renderModuleError(opts, modPath, source, { message: e.message, line: e.line, column: e.column, severity: ErrorSeverity.Error });
	}
	throw new Error(BUILD_STOPPED);
}

function coreBeforeImages(paths: string[], imagePaths: string[]): int32[] {
	const order: int32[] = [];
	for (let at: int32 = 0; at < paths.length; at += 1) if (!imagePaths.includes(paths[at])) order.push(at);
	for (let at: int32 = 0; at < paths.length; at += 1) if (imagePaths.includes(paths[at])) order.push(at);
	return order;
}

// Every module lifted the hooks it uses; the owner of each keeps its body and the others lose theirs, and the calls that named a
// lost routine name the owner's, so the passes after lowering walk each hook once and see the one routine they saw before.
// Trees come in the order modules lower, which is the order owners are ranked.
function generatedOpDecls(tree: Node): Symbol[] {
	const found: Symbol[] = [];
	for (const stmt of (tree.data as ProgramData).programStmts) {
		const sym = stmt.kind == NodeKind.FunctionDecl ? stmt.resolvedSym : null;
		if (sym != null && hasFlag(sym, SymbolFlag.GeneratedOp)) found.push(sym);
	}
	return found;
}

// The tree a module whose stage-T unit is read without its node rows holds until it is wanted: no pass, homing or reader of a module that stands by its stored rows walks it.
const treeNotDecoded: Node = createNodeAt(NodeKind.Program, { programStmts: [] } as NodeData, makeLoc(1, 1));

// Whether a module's stored analysed unit holds the rows every pass before analysis takes in place of its tree; its rows file is read once and kept for the decision.
function standsByRows(rw: RwState, path: string, rawSource: string, probes: HashMap<string, AProbe>): boolean {
	const guard = rwGuard(rw, path, rawSource);
	if (guard.key == "") return false;
	const probe = probeLoweredA(loweredUnitsDir(), path, guard, true);
	probes.set(path, probe);
	return probe.reason == "" && standingFacts(probe.facts) != null;
}

// A module whose stage-T unit loaded and whose stored analysed unit holds the rows of every pass that runs before analysis: the passes take those rows for it instead of walking its tree.
class StoodUnit {
	hooks: StoodHooks = new StoodHooks();
	raises: StoodRaises = new StoodRaises();
	sinks: StoodSinks = new StoodSinks();
	types: StoodTypes = new StoodTypes();
}

function standingUnits(on: boolean, paths: string[], loadedOf: (path: string) => RwVerdict | null, guardOf: (path: string) => LoweredGuard, probes: HashMap<string, AProbe>, others: (key: string) => Symbol | null): (StoodUnit | null)[] {
	let byKey: HashMap<string, Type> | null = null;
	const typesOf = (key: string): Type | null => {
		if (byKey == null) {
			const made = new HashMap<string, Type>();
			for (const path of paths) {
				const loaded = loadedOf(path);
				if (loaded == null) continue;
				for (const t of loaded.open!.u.objs.types) {
					const k = lowerTypeKey(t);
					if (!made.has(k)) made.set(k, t);
				}
			}
			byKey = made;
		}
		return byKey!.get(key) ?? null;
	};
	const out: (StoodUnit | null)[] = [];
	for (const path of paths) {
		const loaded = on ? loadedOf(path) : null;
		if (loaded == null) {
			out.push(null);
			continue;
		}
		const guard = guardOf(path);
		const held = probes.get(path);
		const probe = held != null ? held : guard.key == "" ? null : probeLoweredA(loweredUnitsDir(), path, guard, true);
		if (probe != null) probes.set(path, probe);
		const facts = probe != null && probe.reason == "" ? standingFacts(probe.facts) : null;
		if (facts == null) {
			out.push(null);
			continue;
		}
		const open = loaded.open!;
		const top = deferredTopSymbols(open);
		if (top == null) {
			out.push(null);
			continue;
		}
		const u = new StoodUnit();
		const keys = new UnitKeys();
		keys.own = top[0];
		keys.syms = open.u.objs.syms;
		keys.others = others;
		u.raises.keys = keys;
		u.sinks.keys = keys;
		u.hooks.rows = facts.get("hooks")!;
		u.hooks.declared = open.u.objs.syms.filter((sym: Symbol): boolean => hasFlag(sym, SymbolFlag.GeneratedOp));
		u.raises.rows = facts.get("raises")!;
		u.raises.reads = probe!.reads;
		u.sinks.rows = facts.get("sinks")!;
		u.sinks.reads = probe!.reads;
		u.types.edgeReads = facts.get("edgeReads")!;
		u.types.writtenFields = facts.get("writtenFields")!;
		u.types.types = open.u.objs.types;
		u.types.others = typesOf;
		out.push(u);
	}
	return out;
}

function sameStoodProducts(pass: string, fromRows: string[], walked: string[]): void {
	for (let i = 0; i < fromRows.length || i < walked.length; i += 1) {
		if (i < fromRows.length && i < walked.length && fromRows[i] == walked[i]) continue;
		throw new Error(`internal: the ${pass} pass settles from the stored rows '${i < fromRows.length ? fromRows[i] : "nothing more"}', from the walk of every tree '${i < walked.length ? walked[i] : "nothing more"}'`);
	}
}

// The reads of the given kinds each standing unit took from its rows are the reads the walk of its tree takes.
// The sink pass standing on rows takes every read of a callee's formals the walk of the trees takes, in the same module and with the same formals; a local's or a field's is answered without a fact.
function sameSinkFormalsReads(fromRows: string[], walked: string[]): void {
	const factual = (row: string): boolean => {
		const key = row.split("\t")[1];
		return !key.startsWith("L:") && !key.startsWith("field:");
	};
	const left = new HashSet<string>();
	for (const row of fromRows) if (factual(row)) left.add(row);
	const seen = new HashSet<string>();
	for (const row of walked) {
		if (!factual(row) || seen.has(row)) continue;
		seen.add(row);
		if (!left.has(row)) throw new Error(`internal: the sink pass: the walk reads the formals '${row.replace("\t", " ").replace("\t", " ")}', the pass standing on stored rows does not`);
		left.delete(row);
	}
	for (const row of left) throw new Error(`internal: the sink pass standing on stored rows reads the formals '${row.replace("\t", " ").replace("\t", " ")}', the walk does not`);
}

function sameStoodReads(pass: string, kinds: string[], fromRows: string[], stood: (StoodUnit | null)[], paths: string[]): void {
	const left = new HashSet<string>();
	for (const row of fromRows) left.add(row);
	for (let i = 0; i < paths.length; i += 1) {
		if (stood[i] == null) continue;
		for (const row of lowerReadsOf(paths[i])) {
			const kind = row.substring(0, row.indexOf("\t"));
			if (!kinds.includes(kind)) continue;
			const line = `${paths[i]}\t${row}`;
			if (!left.has(line)) throw new Error(`internal: the ${pass} pass: the walk of ${paths[i]} reads '${row}', its stored rows do not give that read`);
			left.delete(line);
		}
	}
	for (const line of left) throw new Error(`internal: the ${pass} pass: the stored rows give the read '${line}', the walk of its tree does not take it`);
}

// A unit's hook rows, `G name h|n` for each generated hook routine its tree declares, `h` when the unit is the hook's home.
// The owner of a name is the home when it declares the name, else the first declaring unit in lowering order; under the reads
// oracle the election `dropNonOwnedHooks` makes is checked against the owners these rows settle. Returns those owners, null off the oracle.
function noteHookDecls(trees: Node[], paths: string[], stood: (StoodHooks | null)[] = []): HashMap<string, string> | null {
	if (!lowerRowsOn()) return null;
	const homes = hookHomes();
	const lists: string[][] = [];
	for (let i = 0; i < trees.length; i += 1) {
		if (stood.length > 0 && stood[i] != null) {
			recordUnitFacts("hooks", paths[i], stood[i]!.rows);
			lists.push(stood[i]!.rows);
			continue;
		}
		const list: string[] = [];
		for (const sym of generatedOpDecls(trees[i])) list.push(`G\t${sym.name}\t${homes.get(sym.name) == paths[i] ? "h" : "n"}`);
		list.sort();
		let at = 0;
		for (let k = 0; k < list.length; k += 1) if (k == 0 || list[k] != list[k - 1]) list[at++] = list[k];
		list.length = at;
		recordUnitFacts("hooks", paths[i], list);
		lists.push(list);
	}
	if (!lowerOracleOn()) return null;
	const owners = new HashMap<string, string>();
	const atHome = new HashSet<string>();
	for (let i = 0; i < lists.length; i += 1) {
		for (const row of lists[i]) {
			const f = row.split("\t");
			if (atHome.has(f[1])) continue;
			if (f[2] == "h") {
				owners.set(f[1], paths[i]);
				atHome.add(f[1]);
			} else if (!owners.has(f[1])) owners.set(f[1], paths[i]);
		}
	}
	return owners;
}

// A unit whose tree this build holds unchanged, standing in the hook election by the hook rows its stored unit holds; `declared` are the generated routines its unit holds, the hooks its tree declares among them.
class StoodHooks {
	rows: string[] = [];
	declared: Symbol[] = [];
}

function stoodHookSym(s: StoodHooks, name: string, path: string): Symbol {
	for (const sym of s.declared) if (sym.name == name && hasFlag(sym, SymbolFlag.GeneratedOp)) return sym;
	throw new Error(`internal: the stored hook rows of ${path} declare '${name}', which its stage-T unit does not declare`);
}

function electHookOwners(trees: Node[], paths: string[], stood: (StoodHooks | null)[]): HashMap<string, int32> {
	const homes = hookHomes();
	const owner = new HashMap<string, int32>();
	const note = (name: string, i: int32): void => {
		const held = owner.get(name);
		if (held == null || (homes.get(name) == paths[i] && homes.get(name) != paths[held])) owner.set(name, i);
	};
	for (let i = 0; i < trees.length; i += 1) {
		if (stood.length > 0 && stood[i] != null) {
			for (const row of stood[i]!.rows) note(row.split("\t")[1], i as int32);
			continue;
		}
		for (const sym of generatedOpDecls(trees[i])) note(sym.name, i as int32);
	}
	return owner;
}

// The hooks a standing unit loses and the routines they are rebound to, applied to its tree if it is analysed after all.
let _stoodHookRebind: HashMap<Symbol, Symbol> | null = null;
let _stoodHookOwners: HashMap<string, int32> | null = null;

function dropStoodHooks(tree: Node, unit: int32): void {
	if (_stoodHookOwners == null || _stoodHookRebind == null) throw new Error(`internal: unit ${unit} stood in the hook election and is analysed, and no election is kept`);
	const data = tree.data as ProgramData;
	data.programStmts = data.programStmts.filter((stmt: Node): boolean => {
		const sym = stmt.kind == NodeKind.FunctionDecl ? stmt.resolvedSym : null;
		return sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || _stoodHookOwners!.get(sym.name) == unit;
	});
	const rebind = _stoodHookRebind!;
	if (rebind.size == 0) return;
	const rebound = (n: Node): void => {
		const sym = n.resolvedSym;
		if (sym != null) {
			const to = rebind.get(sym);
			if (to != null) n.resolvedSym = to;
		}
		forEachChild(n, rebound);
	};
	rebound(tree);
}

// The election the stored hook rows made is the one the walk of every tree makes; the trees hold their declarations as lowered, the non-owned hooks of the stood ones dropped.
function sameHookElection(trees: Node[], paths: string[]): void {
	const owner = _stoodHookOwners!;
	const walked = new HashMap<string, int32>();
	for (let i = 0; i < trees.length; i += 1) for (const sym of generatedOpDecls(trees[i])) if (!walked.has(sym.name)) walked.set(sym.name, i as int32);
	for (const name of walked.keys()) if (owner.get(name) != walked.get(name)) throw new Error(`internal: the stored hook rows elect '${paths[owner.get(name) ?? 0]}' to own '${name}', the walk of every tree finds it in '${paths[walked.get(name)!]}'`);
}

function dropNonOwnedHooks(trees: Node[], paths: string[], settled: HashMap<string, string> | null, stood: (StoodHooks | null)[] = []): void {
	const owner = electHookOwners(trees, paths, stood);
	const standing = (i: number): boolean => stood.length > 0 && stood[i] != null;

	if (settled != null) {
		if (settled.size != owner.size) throw new Error(`internal: hook rows settle ${settled.size} owners, its trees ${owner.size}`);
		for (const name of owner.keys()) {
			const expected = paths[owner.get(name)!];
			if (settled.get(name) != expected) throw new Error(`internal: hook rows settle '${name}' to '${settled.get(name) ?? "none"}', its trees to '${expected}'`);
		}
	}
	const ownerSym = new HashMap<string, Symbol>();
	for (let i = 0; i < trees.length; i += 1) {
		if (standing(i)) {
			for (const row of stood[i]!.rows) {
				const name = row.split("\t")[1];
				if (owner.get(name) == (i as int32) && !ownerSym.has(name)) ownerSym.set(name, stoodHookSym(stood[i]!, name, paths[i]));
			}
			continue;
		}
		for (const stmt of (trees[i].data as ProgramData).programStmts) {
			const sym = stmt.kind == NodeKind.FunctionDecl ? stmt.resolvedSym : null;
			if (sym != null && hasFlag(sym, SymbolFlag.GeneratedOp) && owner.get(sym.name) == (i as int32)) ownerSym.set(sym.name, sym);
		}
	}
	const rebind = new HashMap<Symbol, Symbol>();
	for (let i = 0; i < trees.length; i += 1) {
		if (standing(i)) {
			for (const row of stood[i]!.rows) {
				const name = row.split("\t")[1];
				if (owner.get(name) != (i as int32)) rebind.set(stoodHookSym(stood[i]!, name, paths[i]), ownerSym.get(name)!);
			}
			continue;
		}
		const data = trees[i].data as ProgramData;
		const kept: Node[] = [];
		for (const stmt of data.programStmts) {
			const sym = stmt.kind == NodeKind.FunctionDecl ? stmt.resolvedSym : null;
			if (sym != null && hasFlag(sym, SymbolFlag.GeneratedOp) && owner.get(sym.name) != (i as int32)) {
				rebind.set(sym, ownerSym.get(sym.name)!);
				continue;
			}
			kept.push(stmt);
		}
		data.programStmts = kept;
	}
	_stoodHookOwners = stood.length > 0 ? owner : null;
	_stoodHookRebind = stood.length > 0 ? rebind : null;
	if (rebind.size == 0) return;
	rebindOps(rebind);
	const rebound = (n: Node): void => {
		const sym = n.resolvedSym;
		if (sym != null) {
			const to = rebind.get(sym);
			if (to != null) n.resolvedSym = to;
		}
		forEachChild(n, rebound);
	};
	for (let i = 0; i < trees.length; i += 1) if (!standing(i)) rebound(trees[i]);
}

function importClosure(graph: ModuleGraph, modulePath: string): HashSet<string> {
	const seen = new HashSet<string>();
	const start = findModule(graph, modulePath);
	const pending: string[] = [];
	if (start != null && !start.stdPrelude && !start.extraPrelude) {
		for (const mod of graph.modules) if (mod.stdPrelude || mod.extraPrelude) pending.push(mod.path);
	}
	if (start != null) for (const entry of start.imports) pending.push(entry.sourcePath);
	while (pending.length > 0) {
		const path = pending.pop()!;
		if (path == modulePath || seen.has(path)) continue;
		seen.add(path);
		const mod = findModule(graph, path);
		if (mod != null) for (const entry of mod.imports) pending.push(entry.sourcePath);
	}
	return seen;
}

const _closureDigests = new HashMap<string, string>();

// The modules whose lifted ops a module reuses: its imports that do not import it back. Two modules of an import
// cycle each lift the ops they demand and the emitter keeps the smallest claimant's definition, so the C of a
// module never depends on which of the two was lowered first.
function opViewOf(modulePath: string, closure: HashSet<string>, closureOf: (path: string) => HashSet<string>): HashSet<string> {
	const view = new HashSet<string>();
	for (const path of closure) {
		if (!closureOf(path).has(modulePath)) view.add(path);
	}
	return view;
}

function closureSourceText(graph: ModuleGraph, closure: HashSet<string>): string {
	const paths: string[] = [];
	for (const path of closure) paths.push(path);
	paths.sort();
	const rows: string[] = [];
	for (const path of paths) {
		const held = _closureDigests.get(path);
		const mod = held == null ? findModule(graph, path) : null;
		const digest: string = held != null ? held : mod != null ? lowerDigest(mod.rawSource) : "?";
		_closureDigests.set(path, digest);
		rows.push(`${path}:${digest}`);
	}
	return rows.join("\n");
}

function unitBuildMode(keep: boolean, isHcr: boolean): boolean {
	return env.get("MSC_UNIT_BUILD") == "1" && !keep && !isHcr;
}

function oracleInstances(session: BuildSession, instances: Node[] | undefined | null): string {
	const routed = instances ?? null;
	if (routed == null || routed.every(instanceIsKeyable)) return instancesFingerprint(session, routed);
	return "unkeyed:" + routed.map(lowerTreeDigest).join(";");
}

function loweredConfigText(opts: CliOptions): string {
	return `${opts.target as number}|${opts.mode}|${opts.gcMode}|${opts.targetOs}|${opts.cpuTarget}|${opts.abi}|${opts.isHcr}|${opts.sanitize}|${defineIdentity(opts.defines, "projectDir")}`;
}

function programWithInstances(program: Node, instances: Node[] | null): Node {
	if (instances == null || instances.length == 0) return program;
	const stmts: Node[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) stmts.push(stmt);
	for (const inst of instances) stmts.push(inst);
	return createNodeAt(NodeKind.Program, { programStmts: stmts }, program.location);
}

function transformModuleA2(checked: Node, ctx: CheckerContext, job: A2Job): Node {
	transformHeadA2(checked, ctx, job);
	return transformTailA2(ctx, job);
}

function transformHeadA2(checked: Node, ctx: CheckerContext, job: A2Job): void {
	job.ran = true;
	for (const sym of job.staleCursors) sym.symFlags = sym.symFlags.excl(SymbolFlag.Cursor);
	const readsBefore = enterLowerReads(job.modPath);
	const turnBefore = beginTurnReads(job.modPath);
	if (lowerReadsOn()) noteMacroBodies(checked, "head");
	if (lowerReadsOn()) recordLowerRead("", "ctorBound", rootedModuleKey(buildModuleNameRoots(), job.modPath), job.ctorBound);
	enterModuleOps(job.modPath, job.opView);
	job.opMarkAt = opMark();
	const opts = job.opts;
	const modPath = job.modPath;
	let program = checked;
	if (job.cloneInput) {
		const clones = new Map<Node, Node>();
		program = cloneNodeKeepSemInto(checked, clones);
		for (const inst of job.instances) (program.data as ProgramData).programStmts.push(cloneNodeKeepSemInto(inst, clones));
		clones.forEach((copy: Node, original: Node): void => {
			const sym = original.resolvedSym;
			if (sym != null && sym.declNode === original) pointDeclAt(sym, copy);
		});
	}
	const errBase = ctx.errors.length;
	if (opts.verbose) verboseLog(`transforming ${modPath}`);
	const _tm0 = performance.now();
	const _fm0 = flowStart();
	validateTypedAST(ctx, program);
	job.timers.mono = job.timers.mono + (performance.now() - _tm0);
	flowStop("a2.mono", _fm0);
	if (hasErrorsFrom(ctx, errBase)) {
		for (let i = errBase; i < ctx.errors.length; i += 1) {
			const e = ctx.errors[i];
			const shown: ModuleError = { message: e.message, line: e.line, column: e.column, severity: ErrorSeverity.Warning };
			job.diagnostics.push(shown);
			renderModuleError(opts, modPath, job.source, shown);
		}
		truncateErrors(ctx, errBase);
	}

	const _tmc0 = performance.now();
	const _fmc0 = flowStart();
	const macroExpanded = expandMacros(program, ctx);
	exitOnCheckerErrorsFrom(opts, ctx, errBase, modPath, job.source);
	const comptimeResolved = evaluateComptimeBlocks(macroExpanded);
	job.timers.macro = job.timers.macro + (performance.now() - _tmc0);
	flowStop("a2.macro", _fmc0);
	if (refusesAsync(opts.targetOs) && !(job.stdPath != "" && modPath.startsWith(job.stdPath))) {
		for (const hitNode of collectFreestandingAsync(comptimeResolved)) {
			const hitLoc = freestandingAsyncLoc(hitNode);
			job.fsAsyncHits.push({ modPath, source: job.source, line: hitLoc.line, column: hitLoc.column });
		}
	}
	const hcrSlot = job.hcrSlot;
	const _tx0 = performance.now();
	const _fx0 = flowStart();
	const reloadable: string[] = [];
	if (hcrSlot >= 0) for (const module of job.hcrModules) reloadable.push(module.modulePath);
	job.head = transformProgramHead(comptimeResolved, ctx, false, reloadable, job.liftTables, true, job.opClosure);
	job.timers.xform = job.timers.xform + (performance.now() - _tx0);
	flowStop("a2.xform", _fx0);
	job.errBase = errBase;
	job.opHeadEnd = opMark();
	job.headOps = opsFrom(job.opMarkAt);
	endTurnReads(turnBefore);
	leaveLowerReads(readsBefore);
}

function transformTailA2(ctx: CheckerContext, job: A2Job): Node {
	const head = job.head;
	if (head == null) throw new Error(`internal: ${job.modPath} reached the second half of its transform before the first`);
	job.head = null;
	const readsBefore = enterLowerReads(job.modPath);
	const turnBefore = beginTurnReads(job.modPath);
	if (lowerReadsOn()) recordLowerRead("", "asyncBody", rootedModuleKey(buildModuleNameRoots(), job.modPath), job.asyncModuleBody ? "1" : "0");
	if (lowerReadsOn()) noteMacroBodies(head.program, "tail");
	enterModuleOps(job.modPath, job.opView);
	const opts = job.opts;
	const modPath = job.modPath;
	const errBase = job.errBase;
	const hcrSlot = job.hcrSlot;
	const _tx0 = performance.now();
	const _fx0 = flowStart();
	const transformed = transformProgramTail(head!, job.asyncModuleBody);
	job.timers.xform = job.timers.xform + (performance.now() - _tx0);
	flowStop("a2.xform", _fx0);
	exitOnCheckerErrorsFrom(opts, ctx, errBase, modPath, job.source);
	const nativeCtx = createTransformContextWithChecker(ctx);
	nativeCtx.rangeChecks = opts.mode != MODE_DANGER;
	nativeCtx.fatalRecoverable = opts.isHcr;
	nativeCtx.boundChecks = opts.mode != MODE_DANGER;
	nativeCtx.objChecks = opts.mode != MODE_DANGER;
	const _tn0 = performance.now();
	const _fn0 = flowStart();
	const nativeTransformed = transformForNative(transformed, nativeCtx);
	job.timers.native = job.timers.native + (performance.now() - _tn0);
	flowStop("a2.native", _fn0);
	const hcrLifted = hcrSlot >= 0 ? liftHcrState(nativeTransformed, nativeCtx, job.hcrModules[hcrSlot].moduleId) : nativeTransformed;
	exitOnCheckerErrorsFrom(opts, ctx, errBase, modPath, job.source);
	job.nativeCtx = nativeCtx;
	job.transformOps = opsFrom(job.opMarkAt);
	leaveModuleOps();
	endTurnReads(turnBefore);
	leaveLowerReads(readsBefore);
	return hcrLifted;
}

function stopOnAnalysisErrors(ctx: CheckerContext, job: A2Job, from: int32): void {
	if (ctx.errors.length <= from) return;
	for (let ei = from; ei < ctx.errors.length; ei += 1) {
		const e = ctx.errors[ei];
		renderModuleError(job.opts, job.modPath, job.source, { message: e.message, line: e.line, column: e.column, severity: ErrorSeverity.Error });
	}
	throw new Error(BUILD_STOPPED);
}

function tailMarksOf(pub: LoweredPub, temp: int32): int32[] {
	const marks: int32[] = [];
	for (let i = 0; i < TAIL_COUNT; i += 1) marks.push(0);
	marks[TAIL_OPS] = pub.ops.length as int32;
	marks[TAIL_MINTS] = pub.mints.length as int32;
	marks[TAIL_DU] = pub.duVariants.length as int32;
	marks[TAIL_HELD] = pub.heldNotes.length as int32;
	marks[TAIL_TEXTS] = pub.flagTexts.length as int32;
	marks[TAIL_TEMP] = temp;
	return marks;
}

// What a module's unit holds once it is analysed: what its head and tail published, taken from the capture or the unit it loaded, then what its preparation, settling and analysis added.
function analysedPub(base: LoweredPub, marks: int32[], job: A2Job, loaded: boolean, modPath: string, ctx: CheckerContext, ctxBefore: string[], asyncHits: FsAsyncHit[]): LoweredPub {
	const pub = new LoweredPub();
	pub.full = true;
	pub.tails = marks.slice();
	pub.tails[TAIL_AN_OPS] = job.delta.anOps;
	pub.tails[TAIL_AN_MINTS] = (base.mints.length + job.delta.anMints) as int32;
	pub.tails[TAIL_AN_DU] = (base.duVariants.length + job.delta.anDu) as int32;
	pub.tails[TAIL_AN_HELD] = (base.heldNotes.length + job.delta.anHeld) as int32;
	pub.tails[TAIL_AN_TEXTS] = (base.flagTexts.length + job.delta.anTexts) as int32;
	pub.anCtxTexts = loweredCtxAdded(job.delta.anCtx, ctx);
	pub.ops = job.claims.ops;
	pub.headOps = base.headOps;
	pub.diagnostics = loaded ? base.diagnostics.concat(job.diagnostics) : job.diagnostics;
	for (const h of asyncHits) if (h.modPath == modPath) {
		pub.asyncHits.push(h.line);
		pub.asyncHits.push(h.column);
	}
	pub.offers = publishedOffers(modPath);
	pub.ctxTexts = loweredCtxAdded(ctxBefore, ctx);
	pub.seededNames = seededNamesOf(modPath);
	pub.flagBindings = base.flagBindings;
	pub.flagSyms = base.flagSyms;
	pub.tempCounter = job.nativeCtx!.tempCounter as int32;
	pub.mints = base.mints.concat(job.delta.mints);
	pub.mintsHead = base.mintsHead;
	pub.duVariants = base.duVariants.concat(job.delta.duVariants);
	pub.duHead = base.duHead;
	pub.heldNotes = base.heldNotes.concat(job.delta.heldNotes);
	pub.heldHead = base.heldHead;
	pub.flagTexts = base.flagTexts.concat(job.delta.flagTexts);
	pub.textsHead = base.textsHead;
	pub.contracts = job.claims.contracts;
	if (job.writeTables.published.has(modPath)) {
		pub.facts = factClaims(job.writeTables, modPath);
		pub.factGlobals = unitGlobalsOf(job.writeTables, modPath);
		pub.factGlobalFrees = unitGlobalFreesOf(job.writeTables, modPath);
	}
	return pub;
}

function prepareModuleA2(lowered: Node, ctx: CheckerContext, job: A2Job): void {
	const readsBefore = enterLowerReads(job.modPath);
	enterModuleOps(job.modPath, job.opView);
	const keyedOpMark = opMark();
	ctx.gcMode = gcModeOf(job.opts.gcMode);
	ctx.targetOs = job.opts.targetOs;
	ctx.targetInfo = job.opts.targetInfo;
	const _ta0 = performance.now();
	const _fa0 = flowStart();
	const preAnErrors = ctx.errors.length;
	const window = openAnalysisWindow(job.delta, job.modPath, lowered);
	job.prepared = prepareAnalysis(lowered, ctx, job.writeTables);
	closeAnalysisWindow(job.delta, window);
	stopOnAnalysisErrors(ctx, job, preAnErrors);
	job.preparedContracts = [];
	job.timers.analyze = job.timers.analyze + (performance.now() - _ta0);
	flowStop("a2.prepare", _fa0);
	for (const op of opsFrom(keyedOpMark)) job.transformOps.push(op);
	leaveModuleOps();
	leaveLowerReads(readsBefore);
}

function settleContractsA2(job: A2Job): void {
	const prepared = job.prepared;
	if (prepared == null) return;
	const readsBefore = enterLowerReads(job.modPath);
	enterModuleOps(job.modPath, job.opView);
	const keyedOpMark = opMark();
	const _ta0 = performance.now();
	const _fa0 = flowStart();
	const window = openAnalysisWindow(job.delta, job.modPath, null);
	settleCallbackReaders(prepared.writes);
	job.preparedContracts = contractClaims(job.writeTables, prepared.writes.unit);
	closeAnalysisWindow(job.delta, window);
	job.timers.analyze = job.timers.analyze + (performance.now() - _ta0);
	flowStop("a2.contracts", _fa0);
	for (const op of opsFrom(keyedOpMark)) job.transformOps.push(op);
	leaveModuleOps();
	leaveLowerReads(readsBefore);
}

function settleModuleA2(ctx: CheckerContext, job: A2Job): void {
	const prepared = job.prepared;
	if (prepared == null) return;
	const readsBefore = enterLowerReads(job.modPath);
	enterModuleOps(job.modPath, job.opView);
	const keyedOpMark = opMark();
	const _ta0 = performance.now();
	const _fa0 = flowStart();
	const preAnErrors = ctx.errors.length;
	const window = openAnalysisWindow(job.delta, job.modPath, null);
	settleUnitFacts(prepared.writes);
	closeAnalysisWindow(job.delta, window);
	stopOnAnalysisErrors(ctx, job, preAnErrors);
	job.timers.analyze = job.timers.analyze + (performance.now() - _ta0);
	flowStop("a2.settle", _fa0);
	for (const op of opsFrom(keyedOpMark)) job.transformOps.push(op);
	leaveModuleOps();
	leaveLowerReads(readsBefore);
}

// The reach walk of a unit marks every override of each dispatched method the unit declares, and those overrides are other units' trees.
function noteDeclaredOverrides(registry: DispatchRegistry, modPath: string): void {
	for (const e of dispatchRegistryEntries(registry)) {
		if (!e.overloaded && e.sym.modulePath == modPath) dispatchOverridesFor(registry, e.classSym, e.methodName);
	}
}

function lowerKept(session: BuildSession, modPath: string, job: A2Job): Node | null {
	const writes: CheckedWrite[] = [];
	session.appliedWrites.push(writes);
	const outer = logCheckedWrites(writes);
	defer logCheckedWrites(outer);
	const tree = dbLower(session.check.db!, modPath, transformModuleA2, job);
	if (job.ran) session.loweredWrites.set(modPath, writes);
	else {
		const kept = session.loweredWrites.get(modPath) ?? [];
		redoCheckedWrites(kept);
		session.appliedWrites.push(kept);
	}
	return tree;
}

function analyzeKept(session: BuildSession, tables: WriteSummaries, modPath: string, analyze: () => Node): Node {
	const cursors: Symbol[] = [];
	const outer = logInferredCursors(tables, cursors);
	defer logInferredCursors(tables, outer);
	const analyzed = analyze();
	session.analysedCursors.set(modPath, cursors);
	return analyzed;
}

function analyzeModuleA2(hcrLifted: Node, ctx: CheckerContext, job: A2Job): Node {
	const readsBefore = enterLowerReads(job.modPath);
	if (lowerReadsOn()) noteDeclaredOverrides(ctx.dispatchRegistry, job.modPath);
	enterModuleOps(job.modPath, job.opView);
	const keyedOpMark = opMark();
	const opts = job.opts;
	const nativeCtx = job.nativeCtx!;
	ctx.gcMode = gcModeOf(opts.gcMode);
	ctx.targetOs = opts.targetOs;
	ctx.targetInfo = opts.targetInfo;
	const _ta0 = performance.now();
	const _fa0 = flowStart();
	const preAnErrors = ctx.errors.length;
	const prepared = job.prepared;
	const phased = job.preparedContracts;
	markAnalysisStart(job.delta, job.transformOps.length as int32, ctx);
	const window = openAnalysisWindow(job.delta, job.modPath, null);
	const analyzed = phased == null ? analyzeProgram(hcrLifted, ctx, job.writeTables) : prepared == null ? hcrLifted : injectPrepared(hcrLifted, prepared);
	job.prepared = null;
	stopOnAnalysisErrors(ctx, job, preAnErrors);
	job.timers.analyze = job.timers.analyze + (performance.now() - _ta0);
	flowStop("a2.analyze", _fa0);
	const _tl0 = performance.now();
	const _fl0 = flowStart();
	const nativeLowered = lowerNativeAccess(analyzed, nativeCtx);
	closeAnalysisWindow(job.delta, window);
	job.timers.lower = job.timers.lower + (performance.now() - _tl0);
	flowStop("a2.lower", _fl0);
	truncateErrors(ctx, job.errBase);
	const ops = job.transformOps;
	for (const op of opsFrom(keyedOpMark)) ops.push(op);
	leaveModuleOps();
	job.claims = { ops, contracts: phased ?? contractClaims(job.writeTables, ctx.modulePath) };
	leaveLowerReads(readsBefore);
	return nativeLowered;
}

interface ModuleEmissionJob {
	slot: int32;
	program: Node;
	ctx: CheckerContext;
	modPath: string;
	weight: int32;
}


class ModuleEmissionResult {
	slot: int32 = 0;
	output: CModuleOutput = new CModuleOutput();
	failure: string = "";
	completed: boolean = false;
	started: float64 = 0;
	finished: float64 = 0;
}

type ModuleEmitter = Sendable<(job: Readonly<ModuleEmissionJob>, aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>, isTestBuild: boolean, isHcr: boolean) => ModuleEmissionResult>;

function emitModuleJob(job: Readonly<ModuleEmissionJob>, aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>, isTestBuild: boolean, isHcr: boolean): ModuleEmissionResult {
	const result = new ModuleEmissionResult();
	result.slot = job.slot;
	result.started = performance.now();
	try {
		result.output = generatePreparedCModuleOutput(job.program, job.ctx, job.modPath, aliveSet, isTestBuild, isHcr, facts);
	} catch (e) {
		result.failure = e.message;
	}
	result.finished = performance.now();
	result.completed = true;
	return result;
}

function emissionOverlapped(results: ModuleEmissionResult[]): boolean {
	for (let i = 0; i < results.length; i += 1) {
		if (!results[i].completed) continue;
		for (let j = i + 1; j < results.length; j += 1) {
			if (!results[j].completed) continue;
			if (results[i].started < results[j].finished && results[j].started < results[i].finished) return true;
		}
	}
	return false;
}

function copyModuleOutput(output: Readonly<CModuleOutput>): CModuleOutput {
	const copy = new CModuleOutput();
	copy.code = output.code;
	copy.modulePath = output.modulePath;
	copy.hasDatInit = output.hasDatInit;
	copy.hasInit = output.hasInit;
	copy.hasDeinit = output.hasDeinit;
	copy.testsErrorFlag = output.testsErrorFlag;
	return copy;
}

function emitModulesBounded(jobs: ModuleEmissionJob[], aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>, generated: GeneratedProcs, workers: int32, isTestBuild: boolean, hcrEntry: string, emitter: ModuleEmitter = emitModuleJob): ModuleEmissionResult[] {
	const results: ModuleEmissionResult[] = [];
	for (let i = 0; i < jobs.length; i += 1) results.push(new ModuleEmissionResult());
	const order = emissionOrder(jobs);
	const pending: Promise<ModuleEmissionResult>[] = [];
	let next = 0;
	let head = 0;
	let failed = false;
	generated.sealed = true;
	sealHookSyms(true);
	sealRoutineFlags(true);
	sealSymbols(true);
	while (true) {
		while (!failed && next < order.length && next - head < workers) {
			const job = jobs[order[next]];
			pending.push(spawn(() => emitter(job, aliveSet, facts, isTestBuild, hcrEntry != "" && job.modPath == hcrEntry)));
			next += 1;
		}
		if (head == next) break;
		const result = await pending[head];
		head += 1;
		results[result.slot] = result;
		if (result.failure != "" || result.output.errors.length > 0) failed = true;
	}
	generated.sealed = false;
	sealHookSyms(false);
	sealRoutineFlags(false);
	sealSymbols(false);
	return results;
}

function emissionOrder(jobs: ModuleEmissionJob[]): int32[] {
	const order: int32[] = [];
	const weights: int32[] = [];
	for (let i = 0; i < jobs.length; i += 1) {
		const weight = jobs[i].weight;
		let at = order.length;
		order.push(i);
		weights.push(weight);
		while (at > 0 && weights[at - 1] < weight) {
			order[at] = order[at - 1];
			weights[at] = weights[at - 1];
			at -= 1;
		}
		order[at] = i;
		weights[at] = weight;
	}
	return order;
}

function probeModuleEmission(job: Readonly<ModuleEmissionJob>, aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>, isTestBuild: boolean, isHcr: boolean): ModuleEmissionResult {
	const result = new ModuleEmissionResult();
	result.slot = job.slot;
	result.output.modulePath = job.modPath;
	result.started = performance.now();
	while (performance.now() - result.started < 10) {}
	result.finished = performance.now();
	result.completed = true;
	return result;
}

function probeFailedModuleEmission(job: Readonly<ModuleEmissionJob>, aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>, isTestBuild: boolean, isHcr: boolean): ModuleEmissionResult {
	const result = probeModuleEmission(job, aliveSet, facts, isTestBuild, isHcr);
	if (job.slot == 2) result.failure = "injected";
	return result;
}

function probeDiagnosticModuleEmission(job: Readonly<ModuleEmissionJob>, aliveSet: Readonly<AliveSet>, facts: Readonly<CEmissionFacts>, isTestBuild: boolean, isHcr: boolean): ModuleEmissionResult {
	const result = probeModuleEmission(job, aliveSet, facts, isTestBuild, isHcr);
	if (job.slot == 2) result.output.errors.push({ message: "injected", line: 0, column: 0, endLine: 0, endColumn: 0, fatal: false, severity: Severity.Error, tags: 0 });
	return result;
}

test "bounded module emission preserves slots and joins before stopping" {
	const jobs: ModuleEmissionJob[] = [];
	for (let slot = 0; slot < 12; slot += 1) {
		jobs.push({ slot, program: null as unknown as Node, ctx: null as unknown as CheckerContext, modPath: slot.toString(), weight: 0 });
	}
	const aliveSet = createAliveSet();
	const facts = new CEmissionFacts();
	for (const workers of [1, 2, 4, 8]) {
		const complete = emitModulesBounded(jobs, aliveSet, facts, new GeneratedProcs(), workers, false, "", probeModuleEmission);
		assert complete.length == jobs.length;
		for (let slot = 0; slot < complete.length; slot += 1) {
			assert complete[slot].completed;
			assert complete[slot].slot == slot;
			assert complete[slot].output.modulePath == slot.toString();
		}
		if (workers > 1) assert emissionOverlapped(complete);
		const emitters: ModuleEmitter[] = [probeFailedModuleEmission, probeDiagnosticModuleEmission];
		for (const emitter of emitters) {
			const failed = emitModulesBounded(jobs, aliveSet, facts, new GeneratedProcs(), workers, false, "", emitter);
			let completed = 0;
			for (let slot = 0; slot < failed.length; slot += 1) {
				if (!failed[slot].completed) continue;
				assert failed[slot].slot == slot;
				assert failed[slot].output.modulePath == slot.toString();
				completed += 1;
			}
			assert completed <= 2 + workers;
		}
	}
}

// Build state for C compilation: flags + include path registry.
interface CBuildState {
	allFlags: string;
	includePaths: HashSet<string>;
}

function flagArgsOrExit(opts: CliOptions, flags: string): string[] {
	const parsed = splitCcFlags(flags);
	if (parsed.ok) return parsed.value;
	printError(opts, `${parsed.error}`);
	stopBuild(opts);
	return [];
}

// Dedupe on merge: many modules' @passC carry the same -I dirs (the crypto
// prelude chain repeats its 5 vendor dirs per importing module); appending
// them raw duplicated each dir hundreds of times until the cc command line
// crossed CreateProcessW's 32767-char ceiling — spawn then fails with a bare
// "fork/exec failed" (exit -1). Keep first occurrence, preserve order.
function mergeFlagsDeduped(opts: CliOptions, base: string, add: string): string {
	if (add == "") return base;
	const seen: HashSet<string> = new HashSet<string>();
	for (const tok of flagArgsOrExit(opts, base)) {
		if (tok != "") seen.add(tok);
	}
	let result = base;
	for (const tok of flagArgsOrExit(opts, add)) {
		if (tok == "") continue;
		if (seen.has(tok)) continue;
		seen.add(tok);
		result = appendFlag(result, quoteCcArg(tok));
	}
	return result;
}

function initCBuildState(opts: CliOptions): CBuildState {
	let allFlags = cliCompileFlags(opts);
	const includePaths: HashSet<string> = new HashSet<string>();
	// Always register compiler root (std lib @compile paths resolve here).
	// Stable across projects — stdlib/runtime .c files compiled with the same
	// command text everywhere, so ccache's global store can deduplicate them.
	const compilerRoot = resolveRuntimeDir();
	if (compilerRoot != "") {
		includePaths.add(compilerRoot);
		allFlags = appendFlag(allFlags, quoteCcArg(`-I${compilerRoot}`));
		if (opts.isHcr) {
			allFlags = appendFlag(allFlags, quoteCcArg(`-I${compilerRoot}/runtime/compress`));
		}
	}
	// Project root is NOT added to global flags — it varies per project and
	// would invalidate ccache deduplication for stdlib compiles. Instead it is
	// passed as a per-module flag only for user-code modules (which actually
	// reference project-root-relative paths like `#include "src/foo.h"`). See
	// userProjectFlag() below and call sites in processCompileDirectives +
	// per-module .ms → .c compile.
	// --os=bare/solana: force-include the runtime header every .c file allocates through:
	// manual.h without DRC, else the bare heap redirect that drc.h also includes
	if ((opts.targetOs == "bare" || opts.targetOs == "solana") && compilerRoot != "") {
		let defines = "-DMSOS_BARE";
		if (opts.targetOs == "solana") defines = "-DMSOS_SOLANA -DMSOS_BARE";
		allFlags = appendFlag(allFlags, defines);
		allFlags = appendFlag(allFlags, "-include");
		const forced = opts.gcMode == "drc" ? "bareHeap.h" : "manual.h";
		allFlags = appendFlag(allFlags, quoteCcArg(`${compilerRoot}/runtime/${forced}`));
	}
	// --os=wasm/emcc: define MSOS_WASM/MSOS_EMCC for runtime @compile files (disables threading)
	if (opts.targetOs == "wasm") {
		allFlags = appendFlag(allFlags, "-DMSOS_WASM");
	}
	if (opts.targetOs == "emcc") {
		allFlags = appendFlag(allFlags, "-DMSOS_EMCC");
		if (opts.wasmHalf) allFlags = appendFlag(allFlags, "-DMSOS_HOST_PUMPED");
	}
	return { allFlags, includePaths };
}

// Returns "-I<projectRoot>" for user-code paths, empty for stdlib paths.
// Stdlib/runtime .c and .ms are referenced by absolute paths under
// compilerRoot — those never include project-root headers, so we drop the
// project-specific flag to keep the compile command stable across projects
// (ccache can then dedupe globally). Anything NOT under compilerRoot is
// user code (path may be absolute under projectRoot, or relative to cwd),
// which needs -I<projectRoot> to resolve `import {...} from "./foo.h"`.
function isUnder(path: string, dir: string): boolean {
	if (dir == "" || path == "") return false;
	if (path == dir) return true;
	if (!path.startsWith(dir)) return false;
	// Require separator after prefix to avoid `/foo/bar` matching `/foo/barbaz`.
	const next = path.charAt(dir.length);
	return next == "/" || next == "\\";
}

function userProjectFlag(system: Readonly<System> | null, path: string, projectRoot: string, compilerRoot: string): string {
	if (projectRoot == "" || projectRoot == compilerRoot) return "";
	if (path == "" || path == ".") return "";
	if (isUnder(path, compilerRoot)) return "";
	const physical = canonicalModulePath(system, path);
	for (const home of physicalSupportHomes(system, compilerRoot)) {
		if (isUnder(physical, home)) return "";
	}
	return quoteCcArg(`-I${projectRoot}`);
}

let _supportHomesRoot = "";
let _supportHomes: string[] = [];

function physicalSupportHomes(system: Readonly<System> | null, compilerRoot: string): string[] {
	if (_supportHomesRoot == compilerRoot) return _supportHomes;
	const homes = [canonicalModulePath(system, compilerRoot)];
	for (const entry of readDir(compilerRoot)) {
		const at = join(compilerRoot, entry);
		if (!isDir(at)) continue;
		const home = canonicalModulePath(system, at);
		if (!homes.includes(home)) homes.push(home);
	}
	_supportHomesRoot = compilerRoot;
	_supportHomes = homes;
	return homes;
}

// The support tree's own C sources take the library's flags whichever module or header reached
// them, so a source reached twice compiles to one object; every other source keeps the foreign flags.
function supportTreeSource(system: Readonly<System> | null, path: string, compilerRoot: string): boolean {
	if (compilerRoot == "") return false;
	for (const tree of ["std", "runtime", "vendor"]) {
		if (isUnder(path, canonicalModulePath(system, join(compilerRoot, tree)))) return true;
	}
	return false;
}

function ownedBySupportRoot(dir: string, compilerRoot: string): boolean {
	return compilerRoot != "" && (dir == compilerRoot || isUnder(dir, `${compilerRoot}/std`));
}

// Resolve a relative directory path the way processCompileDirectives resolves
// a bare @compile path: the support tree for its own modules, else CWD, then
// the registered include paths (which contain compilerRoot).
function resolveIncludeDir(dir: string, includePaths: HashSet<string>, ownerDir: string, compilerRoot: string): string {
	if (dir == "" || isAbsolute(dir)) return dir;
	if (ownedBySupportRoot(ownerDir, compilerRoot)) return `${compilerRoot}/${dir}`;
	if (exists(dir)) return dir;
	for (const ip of includePaths) {
		const candidate = `${ip}/${dir}`;
		if (exists(candidate)) return candidate;
	}
	return dir;
}

// Resolve relative -I/-iquote/-isystem paths in a flags string using the
// same rule as @compile.
function resolveIncludeFlags(opts: CliOptions, flags: string, includePaths: HashSet<string>, ownerDir: string, compilerRoot: string): string {
	if (flags == "") return flags;
	let result = "";
	for (const p of flagArgsOrExit(opts, flags)) {
		let resolved = p;
		if (p.length > 2 && p.slice(0, 2) == "-I") {
			resolved = "-I" + resolveIncludeDir(p.slice(2, p.length), includePaths, ownerDir, compilerRoot);
		} else if (p.length > 7 && p.slice(0, 7) == "-iquote") {
			resolved = "-iquote" + resolveIncludeDir(p.slice(7, p.length), includePaths, ownerDir, compilerRoot);
		} else if (p.length > 8 && p.slice(0, 8) == "-isystem") {
			resolved = "-isystem" + resolveIncludeDir(p.slice(8, p.length), includePaths, ownerDir, compilerRoot);
		}
		result = appendFlag(result, quoteCcArg(resolved));
	}
	return result;
}

// Register -I/-iquote paths from a module's compiler flags into the include path set.
function registerIncludePaths(opts: CliOptions, flags: string, paths: HashSet<string>): void {
	if (flags == "") return;
	for (const p of flagArgsOrExit(opts, flags)) {
		if (p.length > 2 && p.slice(0, 2) == "-I") paths.add(p.slice(2, p.length));
		else if (p.length > 7 && p.slice(0, 7) == "-iquote") paths.add(p.slice(7, p.length));
	}
}

// One work item for the parallel compile phase. All fields captured by the
// spawn closure via per-closure env snapshot (lambda lifting allocates a fresh
// env per iteration inside a loop — see project_lambda_lifting_loop_escape).
interface CompileJob {
	fullPath: string;
	oFile: string;
	cPath: string;         // original spec, used for error reporting
	fileFlags: string;
	fp: string;            // precomputed fingerprint; written post-compile
	dependencyFile: string;
	storeKey: string;
	slot: number;
}

// Process @compile("foo.c") directives: compile each .c file to .o relative to module dir.
//
// Parallel architecture:
//   1. GATHER (serial) — parse directives, dedup via _compiledOFiles, filter
//      cache hits, precompute fingerprints.
//   2. DISPATCH (parallel) — spawn one worker per cache miss. Each worker calls
//      compileCFile() on its own thread — real thread-level parallelism.
//   3. COLLECT (serial, main thread) — waitFor each future in input order, check
//      exit codes, publish cache entries, fill each job's slot so oFiles keep
//      directive order whichever files hit the cache.
// --emit=c is emit-only: write generated C, compile/link nothing.
// Compiling @compile'd C here would (a) drop .o files beside the source, not in
// out/, and (b) fail for targets whose sysroot lives in the host build tool
// (e.g. --os=ios → Xcode owns the SDK). The host assembles those .c in its own
// project. Set by cmdBuildC.
let emitOnlyMode = false;

let icVerifyDump = "";
let icVerifyWarmDir = "";

function dumpForVerify(opts: CliOptions, name: string, text: string): void {
	if (icVerifyDump == "") return;
	ensureDir(icVerifyDump);
	writeOutput(opts, `${icVerifyDump}/${name}.c`, text);
}

function memoReplays(memo: DirectiveHit[]): boolean {
	for (const hit of memo) {
		if (hit.oFile == "" && !_compiledOFiles.has(hit.dependencyFile)) return false;
	}
	return true;
}

function resolveCompileSource(opts: CliOptions, cPath: string, moduleDir: string, includePaths: HashSet<string>, compilerRoot: string): string {
	let fullPath = cPath;
	if (cPath.slice(0, 2) == "./" || cPath.slice(0, 3) == "../") {
		fullPath = `${moduleDir}/${cPath}`;
	} else if (ownedBySupportRoot(moduleDir, compilerRoot)) {
		fullPath = `${compilerRoot}/${cPath}`;
	} else if (!exists(fullPath)) {
		for (const dir of includePaths) {
			const candidate = `${dir}/${cPath}`;
			if (exists(candidate)) { fullPath = candidate; break; }
		}
	}
	fullPath = normalize(fullPath);
	if (!exists(fullPath)) {
		printError(opts, `@compile cannot find: ${fullPath}`);
		stopBuild(opts);
	}
	return canonicalModulePath(opts.system, fullPath);
}

function processCompileDirectives(opts: CliOptions, directives: string, moduleDir: string, includePaths: HashSet<string>, allFlags: string, mode: number, ccOption: number, ccBinary: string, verbose: boolean, targetOs: string, projectRoot: string, compilerRoot: string): string[] {
	if (emitOnlyMode) return [];
	if (directives == "") return [];
	const memoKey = _directiveMemos != null && compilerRoot != "" && isUnder(moduleDir, join(compilerRoot, "std"))
		? `${directives}\n${moduleDir}\n${allFlags}\n${mode}\n${ccOption}\n${ccBinary}`
		: "";
	if (memoKey != "") {
		const memo = _directiveMemos!.get(memoKey);
		if (memo != null && memoReplays(memo)) {
			const replayed: string[] = [];
			for (const hit of memo) {
				markCppCompile(hit.source);
				if (_compiledOFiles.has(hit.dependencyFile)
					|| _compiledOFiles.has("hcr-native:" + canonicalModulePath(opts.system, hit.source))) continue;
				_compiledOFiles.add(hit.dependencyFile);
				replayed.push(hit.oFile);
			}
			return replayed;
		}
	}
	const memoHits: DirectiveHit[] = [];

	// === 1. GATHER ===
	const jobs: CompileJob[] = [];
	const oFiles: string[] = [];
	let start = 0;
	let idx = 0;
	while (idx <= directives.length) {
		let atEnd = idx == directives.length;
		let atNewline = false;
		if (!atEnd) {
			atNewline = directives.slice(idx, idx + 1) == "\n";
		}
		if (atEnd || atNewline) {
			if (idx > start) {
				const entry = directives.slice(start, idx);
				// Per-file custom flags: "file.c\t-O3" (tab-separated from collectOneDirective)
				let cPath = entry;
				let customFlags = "";
				const tabPos = entry.indexOf("\t");
				if (tabPos >= 0) {
					cPath = entry.slice(0, tabPos);
					customFlags = entry.slice(tabPos + 1, entry.length);
				}
				// ./ or ../ prefix: resolve relative to the declaring module's directory.
				// Bare paths: the support tree for its own modules, else CWD, then
				// the registered include paths.
				const fullPath = resolveCompileSource(opts, cPath, moduleDir, includePaths, compilerRoot);
				// Mark C++ at directive-resolution time (main thread, sequential)
				// so the flag is set regardless of cache-hit / dedup / fresh-compile.
				// See cc.ms `markCppCompile` for the why.
				markCppCompile(fullPath);
				let probeFlags = supportTreeSource(opts.system, fullPath, compilerRoot) ? allFlags : foreignSourceFlags(allFlags);
				const upFlag = userProjectFlag(opts.system, fullPath, projectRoot, compilerRoot);
				if (upFlag != "") probeFlags = appendFlag(probeFlags, upFlag);
				if (customFlags != "") probeFlags = appendFlag(probeFlags, customFlags);
				const probeKey = fullCompileCmd(ccOption, mode, probeFlags, ccBinary, isCppFile(fullPath));
				const dependencyFile = nativeDepFile(opts.cacheState, fullPath, probeKey);
				const probeFp = computeFingerprint(opts.cacheState, fullPath, probeKey);
				const probeOFile = stableOFileFp(opts.cacheState, fullPath, probeFp);
				if (!_compiledOFiles.has(dependencyFile)
					&& !_compiledOFiles.has("hcr-native:" + canonicalModulePath(opts.system, fullPath))) {
					_compiledOFiles.add(dependencyFile);
					const fileFlags = probeFlags;
					const fp = probeFp;
					const oFile = probeOFile;
					if (isCompileCached(opts.cacheState, oFile, fp)) {
						if (verbose) verboseLog(`  @compile ${fullPath} → ${oFile} ${dim("(cached)")}`);
						oFiles.push(oFile);
						memoHits.push({ source: fullPath, dependencyFile, oFile });
					} else {
						const storeKey = objectStoreKey(nativeStoreSource(opts.cacheState.fileHashes, fullPath), ccOption, ccBinary, isCppFile(fullPath), mode, fileFlags);
						const stored = storeKey == "" ? "" : restoreNativeObject(opts.cacheState, fullPath, probeKey, storeKey, headerSearch(opts.cacheState, ccOption, ccBinary, isCppFile(fullPath), mode, fileFlags));
						if (stored != "") {
							if (verbose) verboseLog(`  @compile ${fullPath} → ${stored} ${dim("(stored)")}`);
							oFiles.push(stored);
							memoHits.push({ source: fullPath, dependencyFile, oFile: stored });
						} else {
							jobs.push({ fullPath, oFile, cPath, fileFlags, fp, dependencyFile, storeKey, slot: oFiles.length });
							oFiles.push("");
						}
					}
				} else {
					memoHits.push({ source: fullPath, dependencyFile, oFile: "" });
				}
			}
			start = idx + 1;
		}
		idx = idx + 1;
	}

	if (memoKey != "" && jobs.length == 0) _directiveMemos!.set(memoKey, memoHits);

	// === 2. DISPATCH (parallel) ===
	if (verbose) {
		for (const j of jobs) {
			verboseLog(`  @compile ${j.fullPath} → ${j.oFile}`);
		}
	}
	// Parallel @compile path keeps a simple number future to avoid heavy generic
	// Result<void, ProcessError> wrapping across the spawn boundary. Stderr loss
	// at this boundary is acceptable: per-job stderr was already streamed to the
	// parent terminal by the spawn dispatcher in previous versions, and the
	// failure path here just stopBuild(opts)s after logging. Direct serial compile/link
	// paths (cmdBuildC body) preserve full Result + stderr display.
	const startMark = buildStartMark(cacheDir(opts.cacheState));
	const futures: Promise<number>[] = [];
	for (const j of jobs) {
		const parts = objectCompileArgs(ccOption, ccBinary, isCppFile(j.fullPath), mode, j.fileFlags);
		if (!parts.ok) {
			futures.push(spawn(() => unresolvedCompile(parts.error)));
			continue;
		}
		const args = parts.value;
		const shared = NO_PLAN;
		const plan: CcPlan = { exe: shared.exe, args: [...shared.args], input: shared.input, output: shared.output, outputStem: shared.outputStem, deps: shared.deps, implib: shared.implib, implibStub: shared.implibStub };
		futures.push(spawn(() => {
			let r = compileCFile(j.fullPath, j.oFile, j.dependencyFile, args, plan);
			if (!r.ok && r.error.exitCode == 0) {
				// exitCode 0 with !ok = the process never ran (posix_spawn failure,
				// e.g. transient EAGAIN under fork pressure from N parallel jobs).
				// One retry absorbs it; a real compile error has a nonzero exitCode
				// and is not retried.
				r = compileCFile(j.fullPath, j.oFile, j.dependencyFile, args, plan);
			}
			if (r.ok) return 0;
			// Surface the failure reason — the parallel path otherwise discards
			// stderr and the join loop only reports the exit code.
			printDiag(r.error.errorOutput != "" ? r.error.errorOutput : `${r.error.command}: ${r.error.message}`);
			return r.error.exitCode != 0 ? r.error.exitCode as number : -1;
		}));
	}
	const exitCodes: number[] = [];
	for (const f of futures) exitCodes.push(await f);

	// === 3. COLLECT (serial from main thread) ===
	let ci = 0;
	while (ci < jobs.length) {
		const j = jobs[ci];
		const code = exitCodes[ci];
		if (code != 0) {

			printError(opts, `@compile failed for ${j.fullPath} ${dim(`(exit ${code})`)}`);
			stopBuild(opts);
		}
		const compileCmd = fullCompileCmd(ccOption, mode, j.fileFlags, ccBinary, isCppFile(j.fullPath));
		registerNativeDependencies(opts.cacheState, j.fullPath, compileCmd);
		const dirs = headerSearch(opts.cacheState, ccOption, ccBinary, isCppFile(j.fullPath), mode, j.fileFlags);
		const published = publishNativeObject(opts.cacheState, j.fullPath, compileCmd, j.oFile, j.fp, startMark, dirs);
		if (published.ok) {
			publishToStore(opts.cacheState, j.storeKey, published.value, j.dependencyFile, j.fullPath, dirs, [dirname(j.fullPath)]);
			oFiles[j.slot] = published.value;
		} else {
			printError(opts, `@compile ${j.fullPath}: ${published.error}`);
			stopBuild(opts);
		}
		ci = ci + 1;
	}
	return oFiles;
}

// One work item for the parallel per-module compile phase (Phase C).
// Same closure-capture rules as CompileJob. modPath "" = dispatcher job
// (no fingerprint, failure is fatal at the call site).
interface ModuleCompileJob {
	cFile: string;
	oFile: string;
	modPath: string;
	flags: string;
	fp: string;
	baseFp: string;
	depFile: string;
	cacheKey: string;
	slot: number;
	storeKey: string;
}

// DISPATCH+JOIN for Phase C module compiles — same architecture as
// processCompileDirectives: one spawn per job, number-typed futures (stderr
// printed by the worker), join in input order on the main thread.
const PLANNED_COMPILE_JOBS = 4;

function pchFiles(state: BuildCacheState, cFile: string, flags: string, mode: number, ccOption: number, ccBinary: string): string[] {
	const text = readFile(cFile);
	if (!text.ok) return [];
	const prefix = includePrefix(text.value);
	if (prefix == "") return [];
	const key = hashContent(`${prefix}\n${fullCompileCmd(ccOption, mode, flags, ccBinary)}\n${objectStamp(state)}`);
	return [prefix, `${cacheDir(state)}/pch/${key}.h`, `${cacheDir(state)}/pch/${key}.pch`];
}

function currentPch(state: BuildCacheState, files: string[]): boolean {
	return files.length == 3 && exists(files[2]) && pchManifestCurrent(state.fileHashes, `${files[2]}.deps`);
}

function existingPch(state: BuildCacheState, cFile: string, flags: string, mode: number, ccOption: number, ccBinary: string): string {
	const files = pchFiles(state, cFile, flags, mode, ccOption, ccBinary);
	return currentPch(state, files) ? files[2] : "";
}

test "a prepared compile's precompiled header is keyed by its mode, its flags and its compiler, so none can load another's" {
	const dir = `${env.get("TEMP") != "" ? env.get("TEMP") : "/tmp"}/msc-pch-key-${performance.now()}`;
	ensureDir(dir);
	const source = `${dir}/mod.c`;
	assert writeFile(source, "#include <string.h>\nint size(void) { return 1; }\n").ok;
	const clang = "/prepared/bin/clang --no-default-config";
	const state = new BuildCacheState();
	state.cacheDir = dir;
	const base = pchFiles(state, source, "-DMSC_NATIVE_TOOLCHAIN_a=1", MODE_DEBUG, CC_PREPARED, clang);
	assert base.length == 3;
	assert pchFiles(state, source, "-DMSC_NATIVE_TOOLCHAIN_a=1", MODE_DEBUG, CC_PREPARED, clang)[2] == base[2];
	assert pchFiles(state, source, "-DMSC_NATIVE_TOOLCHAIN_a=1", MODE_RELEASE, CC_PREPARED, clang)[2] != base[2];
	assert pchFiles(state, source, "-DMSC_NATIVE_TOOLCHAIN_b=1", MODE_DEBUG, CC_PREPARED, clang)[2] != base[2];
	assert pchFiles(state, source, "-DMSC_NATIVE_TOOLCHAIN_a=1", MODE_DEBUG, CC_PREPARED, "/prepared/bin/clang --no-default-config --config=/prepared/x.cfg")[2] != base[2];
	assert writeFile(source, "#include <stdio.h>\nint size(void) { return 1; }\n").ok;
	assert pchFiles(state, source, "-DMSC_NATIVE_TOOLCHAIN_a=1", MODE_DEBUG, CC_PREPARED, clang)[2] != base[2];
	remove(source);
	remove(dir);
}

interface HcrWarmLink {
	image: string;
	flags: string;
}

let _hcrWarmJobs: ModuleCompileJob[] = [];
let _hcrWarmLinks: HcrWarmLink[] = [];

function warmHcrSession(opts: CliOptions): void {
	for (const j of _hcrWarmJobs) compilePlanFor(j.cFile, j.depFile != "", j.flags, opts.mode, opts.ccCompiler, opts.ccBinary);
	ensurePchs(opts.cacheState, _hcrWarmJobs, opts.mode, opts.ccCompiler, opts.ccBinary);
	for (const link of _hcrWarmLinks) warmLinkPlan(link.image, link.flags, opts.ccCompiler, opts.ccBinary, opts.targetOs);
	_hcrWarmJobs = [];
	_hcrWarmLinks = [];
}

function ensurePchs(state: BuildCacheState, jobs: ModuleCompileJob[], mode: number, ccOption: number, ccBinary: string): void {
	if (!buildsPch(ccOption, ccBinary, mode)) return;
	for (const j of jobs) {
		if (j.modPath == "") continue;
		const files = pchFiles(state, j.cFile, j.flags, mode, ccOption, ccBinary);
		if (files.length != 3 || currentPch(state, files)) continue;
		ensureDir(dirname(files[1]));
		if (!atomicWriteFile(files[1], files[0])) continue;
		const depFile = writeTmp(`${files[2]}.d`, "");
		if (depFile == "") continue;
		if (buildPch(files[1], files[2], depFile, j.flags, mode, ccOption, ccBinary)) writePchManifest(state.fileHashes, depFile, `${files[2]}.deps`);
		remove(depFile);
	}
}

function unresolvedCompile(e: Readonly<ProcessError>): number {
	printDiag(`${e.command}: ${e.message}`);
	return e.exitCode != 0 ? e.exitCode as number : -1;
}

function dispatchCompileJobs(state: BuildCacheState, jobs: ModuleCompileJob[], mode: number, ccOption: number, ccBinary: string, usePlans: boolean): number[] {
	const futures: Promise<number>[] = [];
	for (const j of jobs) {
		const parts = objectCompileArgs(ccOption, ccBinary, isCppFile(j.cFile), mode, j.flags);
		if (!parts.ok) {
			futures.push(spawn(() => unresolvedCompile(parts.error)));
			continue;
		}
		const args = parts.value;
		const shared = usePlans ? compilePlanFor(j.cFile, j.depFile != "", j.flags, mode, ccOption, ccBinary) : NO_PLAN;
		const plan: CcPlan = { exe: shared.exe, args: [...shared.args], input: shared.input, output: shared.output, outputStem: shared.outputStem, deps: shared.deps, implib: shared.implib, implibStub: shared.implibStub };
		const pch = usePlans && !isCppFile(j.cFile) ? existingPch(state, j.cFile, j.flags, mode, ccOption, ccBinary) : "";
		futures.push(spawn(() => {
			let r = compileCFile(j.cFile, j.oFile, j.depFile, args, plan, pch);
			if (!r.ok && r.error.exitCode == 0) {
				// exitCode 0 with !ok = the process never ran (posix_spawn EAGAIN
				// under fork pressure). One retry absorbs it; real compile errors
				// have a nonzero exitCode and are not retried.
				r = compileCFile(j.cFile, j.oFile, j.depFile, args, plan, pch);
			}
			if (r.ok) return 0;
			printDiag(r.error.errorOutput != "" ? r.error.errorOutput : `${r.error.command}: ${r.error.message}`);
			return r.error.exitCode != 0 ? r.error.exitCode as number : -1;
		}));
	}
	const codes: number[] = [];
	for (const f of futures) codes.push(await f);
	return codes;
}

// ===== Dependency File Output =====

function writeDepsFile(opts: CliOptions, graph: ModuleGraph, entryPath: string, outDir: string): void {
	let depsContent = "";
	for (const modPath of graph.loadOrder) {
		depsContent = depsContent + modPath + "\n";
	}
	const depsPath = `${outDir}/${replaceExt(basename(entryPath), ".deps")}`;
	writeOutput(opts, depsPath, depsContent);
	printDiag(dim(`  wrote deps → ${depsPath}`));
}

// ===== Change Detection =====

// ===== JS Build =====

// `relative` bails out to an absolute path unless both sides are absolute, so
// an `--output` spelled relative to the cwd has to be resolved first.
function mapDirOf(outPath: string): string {
	const d = dirname(outPath);
	return isAbsolute(d) ? d : join(cwd(), d);
}

function countNewlines(s: string): int32 {
	let n: int32 = 0;
	for (let i: int32 = 0; i < s.byteLength; i += 1) {
		if (s.byteAt(i) == "\n".code) n += 1;
	}
	return n;
}

function readSourceText(path: string): string {
	const r = readFile(path);
	if (!r.ok) return "";
	return r.value;
}

function unitProgramAt(paths: string[], programs: Node[], path: string): Node | null {
	for (let i = 0; i < paths.length; i += 1) {
		if (paths[i] == path) return programs[i];
	}
	return null;
}

function routeInstances(st: InstantiationState, order: Node[], programOf: (path: string) => Node | null, place: boolean, homes: HashMap<Node, string> | null, classesBesideGeneric: boolean = false): HashMap<string, Node[]> {
	const grouped = new HashMap<string, Node[]>();
	const homeOrder: string[] = [];
	for (const instNode of order) {
		const sym = instNode.resolvedSym;
		if (sym == null || sym.modulePath == "") throw new Error(`internal: a generic instance of this build has no owning module`);
		const home = (homes != null ? homes.get(instNode) : null) ?? sym.modulePath;
		let group = grouped.get(home);
		if (group == null) {
			group = [];
			grouped.set(home, group);
			homeOrder.push(home);
		}
		group.push(instNode);
	}
	const byHome = new HashMap<string, Node[]>();
	for (const home of homeOrder) {
		const program = programOf(home);
		if (program == null) throw new Error(`internal: generic instances are placed in ${home}, which is not a module of this build`);
		const placed = distinctInstances(st, grouped.get(home)!);
		for (const instNode of placed) {
			const sym = instNode.resolvedSym!;
			if (instNode.nodeType == null && sym.symbolType != null) instNode.nodeType = sym.symbolType;
			if (instNode.kind == NodeKind.FunctionDecl) sym.modulePath = home;
			if (instNode.kind == NodeKind.ClassDecl) setInstanceHome(st, sym, home);
			if (place) placeInstance((program.data as ProgramData).programStmts, instNode, classesBesideGeneric);
		}
		byHome.set(home, placed);
	}
	return byHome;
}

function placePendingInstances(st: InstantiationState, programOf: (path: string) => Node | null, moduleCtxs: CheckerContext[], classesBesideGeneric: boolean = false, ownHome: boolean = false): void {
	retainCheckedInstances(moduleCtxs);
	let homes: HashMap<Node, string> | null = null;
	if (ownHome) {
		homes = new HashMap<Node, string>();
		const seen = new HashSet<CheckerContext>();
		for (const moduleCtx of moduleCtxs) {
			if (seen.has(moduleCtx)) continue;
			seen.add(moduleCtx);
			for (const instNode of moduleCtx.generatedInstances) homes.set(instNode, moduleCtx.modulePath);
		}
	}
	const _placed = routeInstances(st, drainPendingInstances(moduleCtxs), programOf, true, homes, classesBesideGeneric);
}

function graphCheckedModule(checkedGraph: CheckedGraph, modPath: string, mod: Module, opts: CliOptions): { program: Node, ctx: CheckerContext } {
	const graph = checkedGraph.graph;
	const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, modPath);
	const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, modPath);
	if (program == null || ctx == null) throw new Error(`internal: module ${modPath} was not checked by the graph phase`);
	setOuterProgramForComptime(program);
	setOuterCheckContext(checkedGraph.registry, graph, mod, checkedGraph.preludeCtx);
	ctx.strictNullChecks = opts.strictNullChecks;
	exitOnFatalCheckerErrors(opts, ctx, modPath, mod.rawSource);
	return { program, ctx };
}

function checkedModCtxs(mods: { program: Node, ctx: CheckerContext, modPath: string, source: string }[]): CheckerContext[] {
	const ctxs: CheckerContext[] = [];
	for (const m of mods) ctxs.push(m.ctx);
	return ctxs;
}

function bundleExportLocal(r: BundleExport): string {
	return jsBundleReferenceName(r.sym, r.name);
}

function bundleExportList(names: string[], locals: string[], extra: BundleExport[]): string {
	const specifiers: string[] = [];
	let enumObjects = "";
	const madeObjects = new Set<string>();
	for (let i = 0; i < names.length; i += 1) specifiers.push(exportSpecifier(locals[i], names[i]));
	for (const r of extra) {
		if (r.sym.symbolKind != SymbolKind.Enum) {
			specifiers.push(exportSpecifier(bundleExportLocal(r), r.name));
			continue;
		}
		if (r.sym.declNode == null || r.sym.declNode.kind != NodeKind.EnumDecl) throw new Error(`internal: exported enum '${r.name}' has no declaration`);
		const local = mangledGlobalName(buildModuleNameRoots(), r.sym, r.sym.name);
		if (!madeObjects.has(local)) {
			madeObjects.add(local);
			enumObjects = enumObjects + jsEnumObject(local, r.sym.declNode.data as EnumDeclData);
		}
		specifiers.push(exportSpecifier(local, r.name));
	}
	return specifiers.length == 0 ? "" : `${enumObjects}export { ${specifiers.join(", ")} };\n`;
}

function exportSpecifier(local: string, name: string): string {
	const exported = isJsIdentifierName(name) ? name : `"${name}"`;
	return local == exported ? exported : `${local} as ${exported}`;
}

function isJsIdentifierName(name: string): boolean {
	if (name.length == 0 || isDigit(name.byteAt(0))) return false;
	for (let i = 0; i < name.length; i += 1) {
		const ch = name.byteAt(i);
		if (!isAlphanumeric(ch) && ch != "$".code) return false;
	}
	return true;
}

interface JsDeclarationOutput {
	sourcePath: string;
	outRel: string;
	text: string;
}

function declarationOutRel(jsPath: string): string {
	return jsPath.endsWith(".mjs")
		? jsPath.slice(0, jsPath.length - 4) + ".d.mts"
		: jsPath.slice(0, jsPath.length - 3) + ".d.ts";
}

function sourceDeclarationOutRel(sourcePath: string): string {
	const extension = sourcePath.endsWith(".jms") ? ".jms" : ".ms";
	return sourcePath.slice(0, sourcePath.length - extension.length) + ".d" + extension + ".ts";
}

function jsExplicitEntries(primary: string, opts: CliOptions): string[] {
	const entries = [canonicalModulePath(opts.system, primary)];
	for (const path of opts.jsEntries) {
		const canonical = canonicalModulePath(opts.system, path);
		if (!entries.includes(canonical)) entries.push(canonical);
	}
	return entries;
}

function checkedDeclarationSourceRoot(entries: string[], opts: CliOptions): string {
	if (opts.declarationSourceRoot == "") return "";
	const root = canonicalModulePath(opts.system, opts.declarationSourceRoot);
	if (!isDir(root)) {
		printError(opts, `--declaration-source-root must be an existing directory: ${root}`);
		stopBuild(opts);
	}
	for (const path of entries) {
		if (!path.startsWith(root.endsWith("/") ? root : `${root}/`)
			|| (!path.endsWith(".ms") && !path.endsWith(".jms"))) {
			printError(opts, `source declaration entry ${path} must be under ${root} and end in .ms or .jms`);
			stopBuild(opts);
		}
	}
	return root;
}

function reserveJsTreeOutput(opts: CliOptions, taken: HashMap<string, string>, path: string): void {
	const key = path.toLowerCase();
	const previous = taken.get(key) ?? taken.get(`${key}/`);
	if (previous != null) {
		printError(opts, `output collision: ${previous} and ${path}`);
		stopBuild(opts);
	}
	let parent = dirname(key);
	while (parent != "." && parent != "" && parent != "/") {
		const file = taken.get(parent);
		if (file != null) {
			printError(opts, `output collision: ${file} and ${path}`);
			stopBuild(opts);
		}
		taken.set(`${parent}/`, path);
		parent = dirname(parent);
	}
	taken.set(key, path);
}

function checkJsTreeOutputs(
	opts: CliOptions,
	layout: JsTreeLayout, declarations: JsDeclarationOutput[],
	sourceDeclarations: JsDeclarationOutput[], sourcePackage: string,
	sourcemap: boolean,
): void {
	const taken = new HashMap<string, string>();
	reserveJsTreeOutput(opts, taken, "_manifest.json");
	for (const path of layout.outRelOf.values()) {
		reserveJsTreeOutput(opts, taken, path);
		if (sourcemap) reserveJsTreeOutput(opts, taken, `${path}.map`);
	}
	for (const file of declarations) reserveJsTreeOutput(opts, taken, file.outRel);
	for (const file of sourceDeclarations) reserveJsTreeOutput(opts, taken, file.outRel);
	if (sourcePackage != "") reserveJsTreeOutput(opts, taken, sourcePackage);
}

function snapshotJsDeclarations(
	opts: CliOptions,
	graph: ModuleGraph, paths: string[], programs: Node[],
	ctxs: CheckerContext[], layout: JsTreeLayout, entryPaths: string[],
	sourceFamily: boolean = false,
): JsDeclarationOutput[] {
	const modules: DeclarationModule[] = [];
	for (let i = 0; i < paths.length; i += 1) {
		modules.push({ sourcePath: paths[i], program: programs[i], ctx: ctxs[i] });
	}
	const result = emitDeclarations(modules,
		(fromPath: string, toPath: string): string => {
			const from = layout.outRelOf.get(fromPath);
			const to = layout.outRelOf.get(toPath);
			return from != null && to != null ? relSpecBetween(from, to) : "";
		}, entryPaths);
	for (const diagnostic of result.diagnostics) {
		const mod = findModule(graph, diagnostic.sourcePath);
		renderModuleError(opts, diagnostic.sourcePath, mod != null ? mod.rawSource : "", {
			message: diagnostic.message, line: diagnostic.line,
			column: diagnostic.column, severity: ErrorSeverity.Error,
		});
	}
	if (result.diagnostics.length > 0) stopBuild(opts);
	const outputs: JsDeclarationOutput[] = [];
	for (const file of result.files) {
		outputs.push({ sourcePath: file.sourcePath,
			outRel: sourceFamily && entryPaths.includes(file.sourcePath)
				? sourceDeclarationOutRel(layout.outRelOf.get(file.sourcePath)!)
				: declarationOutRel(layout.outRelOf.get(file.sourcePath)!),
			text: file.text });
	}
	return outputs;
}

function publishJsDeclarations(opts: CliOptions, root: string, files: JsDeclarationOutput[]): void {
	for (const file of files) {
		const path = join(root, file.outRel);
		ensureDir(dirname(path));
		if (!atomicWriteFile(path, file.text)) {
			printError(opts, `cannot publish declaration ${path}`);
			stopBuild(opts);
		}
	}
}

function jsInputDependencies(graph: ModuleGraph, opts: CliOptions): string[] {
	const paths = new Set<string>();
	for (const mod of graph.modules) {
		if (exists(mod.path)) paths.add(canonicalModulePath(opts.system, mod.path));
	}
	const root = opts.projectRoot != "" ? opts.projectRoot : cwd();
	for (const name of ["build.ms", "msc.lock"]) {
		const path = join(root, name);
		if (exists(path)) paths.add(canonicalModulePath(opts.system, path));
	}
	for (const depRoot of fileDepRoots(opts.system, root).values) {
		const path = join(depRoot, "build.ms");
		if (exists(path)) paths.add(canonicalModulePath(opts.system, path));
	}
	const dependencies: string[] = [];
	for (const path of paths) dependencies.push(path);
	dependencies.sort();
	return dependencies;
}

function printBoundaryRefusal(opts: CliOptions, graph: ModuleGraph, r: BoundaryRefusal): void {
	const mod = findModule(graph, r.file);
	if (mod == null) throw new Error(`internal: wasm boundary refusal '${r.code}' names '${r.file}', which is not in the module graph`);
	renderModuleError(opts, r.file, mod.rawSource, { message: r.message, line: r.line, column: r.column, severity: ErrorSeverity.Error });
}

interface PlacedModules {
	paths: string[];
	names: string[][];
}

function notePlacedFunctions(
	placed: PlacedModules,
	modPath: string,
	program: Node,
	opts: CliOptions,
): void {
	const names = opts.wasmPlacement ? wasmFunctionNames(program) : [];
	if (names.length == 0) return;
	placed.paths.push(modPath);
	placed.names.push(names);
}

function wrapperPattern(f: BoundaryFunction): string {
	return f.member!.access == MemberAccess.New ? `${f.exportSymbol}(@).ptr` : `${f.exportSymbol}(@)`;
}

function wrapperArgs(u: MemberUse): Node[] {
	const site = u.site!;
	return match (u.access) {
		MemberAccess.New => (site.data as NewExprData).newArguments,
		MemberAccess.Call => [u.receiver!, ...(site.data as CallExprData).arguments],
		MemberAccess.Get => [u.receiver!],
		MemberAccess.Set => [u.receiver!, (site.data as BinaryExprData).right],
	};
}

function moveInitializersToWasm(
	st: InstantiationState,
	placed: PlacedModules,
	importerPaths: string[],
	handles: Symbol[],
	entryPath: string,
	errors: BoundaryRefusal[],
	functions: BoundaryFunction[],
	wrapperCalledIn: (file: string, wrapper: string) => void,
	reachedJsOnly: JsOnlyDecl[],
	jsOnly: HashMap<Node, JsOnlyDecl>,
	jsObjectOf: JsObjectOf,
): ThunkLine[] {
	const programs: Node[] = [];
	const paths: string[] = [];
	for (const path of importerPaths) {
		const program = lookupModuleProgram(st, path);
		const ctx = lookupModuleCtx(st, path);
		if (program == null || ctx == null || !isOutsideResolvedStd(ctx, path)) continue;
		programs.push(program);
		paths.push(path);
	}
	const roots: Node[] = [];
	for (const path of placed.paths) {
		const program = lookupModuleProgram(st, path);
		if (program == null) continue;
		for (const stmt of (program.data as ProgramData).programStmts) {
			const fn = wasmFunctionOf(stmt);
			if (fn != null) roots.push(fn);
		}
	}
	for (const cls of handles) {
		if (cls.declNode != null) roots.push(cls.declNode);
	}
	const kept: InitUnit[] = [];
	const thunks = planInitThunks(programs, paths, roots, (sym: Symbol): void => {
		const decl = sym.declNode;
		if (decl == null || !jsOnly.has(decl!)) return;
		const found = jsOnly.get(decl!)!;
		if (!reachedJsOnly.includes(found)) reachedJsOnly.push(found);
	}, kept);
	for (let i = 0; i < programs.length; i += 1) {
		const own = thunks.filter((t) => t.unit.modulePath == paths[i]);
		if (own.length == 0) continue;
		const copies: InitCopy[] = [];
		let movable = true;
		for (const t of own) {
			const u = t.unit;
			if (!movesToWasm(u)) {
				const at = u.decl.location;
				const names = u.syms.map((s) => s.name).join("', '");
				const message = `wasm-placed code reads '${names}', declared by destructuring whose `
					+ "initializer runs code, so the initializer runs once in wasm, where a default value "
					+ "or a rest property cannot be assigned: declare the value as one variable and read its parts";
				errors.push({ file: paths[i], code: "init-destructuring", message, line: at.line, column: at.column, endLine: at.endLine, endColumn: at.endColumn });
				movable = false;
				continue;
			}
			const targets = lineOf(t).targets;
			const copy = (name: string, at: int32, returns: boolean): InitCopy => ({
				name,
				target: targets[at],
				type: returns ? u.syms[at].symbolType : null,
				mutable: hasFlag(u.syms[at], SymbolFlag.Mutable),
				at: u.decl.location,
			});
			copies.push(copy(t.name, 0, t.returns));
			for (const g of t.getters) copies.push(copy(getterName(u, g), g, true));
		}
		const made = initFunctions(st, paths[i], entryPath, copies, jsObjectOf);
		for (const e of made.errors) errors.push(e);
		if (!movable || made.errors.length > 0) continue;
		for (const f of made.functions) {
			f.initializes = true;
			functions.push(f);
		}
		callInitThunks(programs[i], own, (site: Node, name: string): void => {
			const f = made.functions.find((m) => m.name == name)!;
			callsWasmWrapper(site, `${f.exportSymbol}(@)`, []);
			wrapperCalledIn(paths[i], f.exportSymbol);
		});
	}
	return [...thunks.map(lineOf), ...kept.map(keepLineOf)];
}

interface PlacedRoutines {
	path: string;
	inWasm: Node[];
}

interface PlacedImporter {
	path: string;
	program: Node;
	ctx: CheckerContext;
}

function importClosure(graph: ModuleGraph, roots: string[]): HashSet<string> {
	const seen = new HashSet<string>();
	const queue = [...roots];
	while (queue.length > 0) {
		const path = queue.pop()!;
		if (seen.has(path)) continue;
		seen.add(path);
		const mod = findModule(graph, path);
		if (mod == null) continue;
		for (const i of mod.imports) queue.push(i.sourcePath);
	}
	return seen;
}

function placeWasmModules(
	placed: PlacedModules,
	graph: ModuleGraph,
	registry: ExportRegistry,
	entryPath: string,
	dynamicPlan: DynamicModulePlan,
	importerPaths: string[],
	outStem: string,
	nameOf: (f: BoundaryFunction, sym: Symbol) => string,
	classNameOf: (cls: BoundaryErrorClass) => string,
	reachableFromForeignJs: (bundleName: string) => boolean,
	opts: CliOptions,
	wrapperCalledIn: (file: string, wrapper: string) => void = (file: string, wrapper: string): void => {},
): JsBindings {
	const errors = placedModuleErrors(placed.paths, dynamicPlan.lazy);
	const exportsOf = (path: string): ExportedSymInfo[] => {
		const found = findModuleExports(registry, path);
		return found == null ? [] : found.symbols;
	};
	for (const importer of importerPaths) {
		const mod = findModule(graph, importer);
		if (mod == null) continue;
		for (const e of placedImportErrors(importer, mod.imports, placed.paths)) errors.push(e);
	}
	const jsOnly = new HashMap<Node, JsOnlyDecl>();
	const importers: PlacedImporter[] = [];
	for (const path of importerPaths) {
		const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, path);
		const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, path);
		if (program == null || ctx == null || !isOutsideResolvedStd(ctx, path)) continue;
		importers.push({ path, program: program!, ctx: ctx! });
		noteJsOnlyDecls(program!, path, jsOnly);
	}
	const wasmDefines = wasmHalfDefines(opts);
	const wasmNames = new HashMap<string, Result<string[], string>>();
	const wasmNamesOf = (path: string): Result<string[], string> => {
		if (!wasmNames.has(path)) {
			const mod = findModule(graph, path);
			wasmNames.set(path, mod == null ? Result.err("it is not in the module graph") : wasmNamesOfModule(path, mod.rawSource, wasmDefines));
		}
		return wasmNames.get(path)!;
	};
	const jsObjects = jsObjectFinder(wasmNamesOf, (sym: Symbol, decl: Node): JsOnlyDecl | null => jsOnly.has(decl) ? jsOnly.get(decl)! : null);
	const functions: BoundaryFunction[] = [];
	const handles: Symbol[] = [];
	const errorClasses: BoundaryErrorClass[] = [];
	const heldUses: HeldUse[] = [];
	const reachedIn: PlacedRoutines[] = [];
	for (const m of importers) {
		const inWasm = wasmReachedRoutines(m.ctx, m.program);
		reachedIn.push({ path: m.path, inWasm });
		for (const e of placedHeldUses(jsObjects, m.path, inWasm, heldUses)) errors.push(e);
	}
	if (placed.paths.length > 0 && importers.length == 0) throw new Error("internal: placed modules with no checked importer to resolve std Error from");
	const stdError = importers.length > 0 ? stdSymbol(importers[0].ctx, "Error") : null;
	for (let i = 0; i < placed.paths.length; i += 1) {
		const manifest = manifestFor(
			graph.dispatchRegistry.instantiation,
			placed.paths[i],
			entryPath,
			exportsOf(placed.paths[i]),
			placed.names[i],
			jsObjects.classOf,
			stdError,
		);
		for (const e of manifest.errors) errors.push(e);
		for (const f of manifest.functions) functions.push(f);
		for (const h of manifest.handles) handles.push(h);
		for (const cls of manifest.errorClasses ?? []) errorClasses.push(cls);
	}
	const uses: MemberUse[] = [];
	for (let i = 0; i < importers.length; i += 1) {
		for (const e of placedMemberUses(handles, importers[i].path, importers[i].program, reachedIn[i].inWasm, uses)) {
			errors.push(e);
		}
	}
	for (const cls of handles) {
		const used = uses.filter((u) => u.classSym == cls);
		for (const path of placed.paths) {
			const exported = exportsOf(path).find((e) => e.sym == cls);
			if (exported == null) continue;
			const members = memberFunctions(graph.dispatchRegistry.instantiation, path, entryPath, exportsOf(path), exported!.name, used, jsObjects.classOf);
			for (const e of members.errors) errors.push(e);
			for (const f of members.functions) functions.push(f);
			const spare = publicMemberUses(cls, graph.dispatchRegistry, path, used);
			for (const f of memberFunctions(graph.dispatchRegistry.instantiation, path, entryPath, exportsOf(path), exported!.name, spare, jsObjects.classOf).functions) {
				if (!f.params.some((p) => p.kind == BoundaryKind.Callback)) functions.push(f);
			}
			for (const u of used) {
				if (u.site == null) continue;
				const f = members.functions.find((m) => m.member!.access == u.access && m.member!.jsName == u.jsName);
				if (f == null) continue;
				callsWasmWrapper(u.site!, wrapperPattern(f!), wrapperArgs(u));
				wrapperCalledIn(u.file, f!.exportSymbol);
			}
			break;
		}
	}
	const reachedJsOnly: JsOnlyDecl[] = [];
	const thunks = moveInitializersToWasm(graph.dispatchRegistry.instantiation, placed, importerPaths, handles, entryPath, errors, functions, wrapperCalledIn, reachedJsOnly, jsOnly, jsObjects.classOf);
	const jsCalls = planJsCalls(graph.dispatchRegistry.instantiation, reachedJsOnly, entryPath, wasmNamesOf, jsObjects.classOf, exportsOf, heldUses, jsObjects);
	for (const e of jsCalls.errors) errors.push(e);
	const loaded = importClosure(graph, placed.paths);
	const jsNamed = jsOnlyDeclsNamedBy(importers.map((m): JsSideModule => ({ path: m.path, program: m.program })));
	planNamedJsCalls(graph.dispatchRegistry.instantiation, jsCalls, jsOnly.values().filter((d) => loaded.has(d.modulePath)), entryPath, wasmNamesOf, exportsOf, jsObjects, (decl: Node): boolean => jsNamed.has(decl));
	const heldClasses = jsObjects.found.map((o) => o.sym);
	for (const r of reachedIn) {
		for (const e of placedObjectUses(heldClasses, r.path, r.inWasm)) errors.push(e);
	}
	if (errors.length > 0) {
		for (const e of errors) printBoundaryRefusal(opts, graph, e);
		stopBuild(opts);
	}
	if (opts.checkFull) return { prelude: "", modules: [] };
	const callsModule = jsCallsModulePath(outStem);
	const entry = wasmEntrySource(functions, (path: string): string => path.replaceAll("\\", "/"), jsCalls.calls.map((c) => c.callback), callsModule, jsCalls.calls.map((c) => wasmPlaceOf(c.modulePath).path), objectViews(jsObjects), errorClasses);
	const plan = encodeThunks(thunks) + encodeCreates(jsCallCreates(jsCalls.calls, jsObjects.found, jsCalls.stubs)) + encodeAppends(jsCallAppends(jsCalls.calls, callsModule, jsObjects.found, jsCalls.stubs));
	const built = buildWasmHalf(entry.source, entry.exportedFunctions, entry.runtimeMethods, entry.jsLibrary, plan, entry.jsCalls, outStem, opts);
	if (!built.ok) {
		printError(opts, built.error);
		stopBuild(opts);
	}
	const symOf = (f: BoundaryFunction): Symbol => {
		for (const e of exportsOf(f.modulePath)) {
			if (e.name == f.name) return overloadAt(e.sym, f.overloadIndex);
		}
		throw new Error(`internal: boundary function '${f.name}' has no export in '${f.modulePath}'`);
	};
	const reachesJs = (f: BoundaryFunction): boolean => {
		if (f.member != null || f.initializes == true) return true;
		const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, f.modulePath);
		return ctx == null || runsJs(ctx!, symOf(f)) != null;
	};
	installJsOnly(graph.dispatchRegistry, (decl: Node): boolean => jsOnly.has(decl));
	for (const cls of errorClasses) cls.jsRef = classNameOf(cls);
	const bindings = jsBindings({ functions, errors: [], handles: [], errorClasses }, `./${basename(outStem)}.wasm.mjs`, (f: BoundaryFunction): string => f.member != null || f.initializes == true ? f.exportSymbol : nameOf(f, symOf(f)), { checked: (bundleName: string): boolean => opts.mode != MODE_DANGER && reachableFromForeignJs(bundleName), dev: opts.mode == MODE_DEBUG, jsCalls: jsCalls.calls, jsCallsChecked: opts.mode != MODE_DANGER, reachesJs });
	installJsOnly(graph.dispatchRegistry, null);
	return bindings;
}

interface BundledModule {
	modulePath: string;
	moduleId: string;
	firstUnit: int32;
	unitCount: int32;
	bound: string;
	smap: SourceInfo;
}

function jsWriteSummaries(graph: ModuleGraph): WriteSummaries {
	const tables = createWriteSummaries(createRoutineDecls(), [], graph.dispatchRegistry);
	tables.unloweredWritesAnything = true;
	return tables;
}

export function lowerJsUnitsTogether(lowered: TransformHead[], graph: ModuleGraph): void {
	const writes = jsWriteSummaries(graph);
	snapshotJsValueParams(lowered, writes);
	snapshotJsViewArgs(lowered, jsWriteSummaries(graph));
	for (const u of lowered) u.program = transformProgramMiddle(u.program, u.ctx);
	markJsProgramCursors(lowered, writes);
}

export function cmdBuildJS(entryPath: string, outputDir: string, opts: CliOptions): void {
	setGraphCheckTiming(opts.showTime);
	setGraphLoadTiming(opts.showTime);
	// Split mode is what a bundler plugin consumes: one ES module per source
	// module, imports already relative inside the tree, nothing executed.
	if (opts.splitModules && !opts.checkFull) {
		const splitRoot = opts.outputPath != "" ? opts.outputPath : (outputDir != "" ? outputDir : "out/esm");
		const t0 = performance.now();
		const entryCanon = canonicalModulePath(opts.system, entryPath);
		const tree = emitJSModuleTree(entryCanon, opts, false, splitRoot);
		// The source→output mapping is the compiler's to state: a bundler
		// plugin that re-derives it has to replicate project-root discovery
		// exactly, and silently resolves nothing when the two disagree.
		let manifest = `{\n  "entry": "${escapeJSString(entryCanon)}",\n  "entries": [${tree.entries.map((path: string): string => "\"" + escapeJSString(path) + "\"").join(", ")}],\n  "modules": [\n`;

		for (let i = 0; i < tree.modulePaths.length; i += 1) {
			const sep = i + 1 < tree.modulePaths.length ? "," : "";
			manifest = `${manifest}    { "source": "${escapeJSString(tree.modulePaths[i])}", "out": "${escapeJSString(tree.moduleOutRels[i])}" }${sep}\n`;
		}
		manifest = `${manifest}  ],\n  "instances": [\n`;
		for (let i = 0; i < tree.instanceOutRels.length; i += 1) {
			const sep = i + 1 < tree.instanceOutRels.length ? "," : "";
			manifest = `${manifest}    { "source": "${escapeJSString(tree.instanceOwners[i])}", "out": "${escapeJSString(tree.instanceOutRels[i])}" }${sep}\n`;
		}
		manifest = `${manifest}  ],\n  "declarations": [\n`;
		for (let i = 0; i < tree.declarations.length; i += 1) {
			const file = tree.declarations[i];
			const sep = i + 1 < tree.declarations.length ? "," : "";
			manifest = `${manifest}    { "source": "${escapeJSString(file.sourcePath)}", "out": "${escapeJSString(file.outRel)}" }${sep}\n`;
		}
		if (tree.sourceDeclarationRoot != "") {
			manifest = `${manifest}  ],\n  "sourceDeclarationRoot": "${tree.sourceDeclarationRoot}",\n  "sourceDeclarationPackage": "${tree.sourceDeclarationPackage}",\n  "sourceDeclarations": [\n`;
			for (let i = 0; i < tree.sourceDeclarations.length; i += 1) {
				const file = tree.sourceDeclarations[i];
				const sep = i + 1 < tree.sourceDeclarations.length ? "," : "";
				manifest = `${manifest}    { "source": "${escapeJSString(file.sourcePath)}", "out": "${escapeJSString(file.outRel)}" }${sep}\n`;
			}
		}
		manifest = `${manifest}  ],\n  "dependencies": [${tree.dependencies.map((path: string): string => "\"" + escapeJSString(path) + "\"").join(", ")}]\n}\n`;
		publishJsDeclarations(opts, splitRoot, [{ sourcePath: "", outRel: "_manifest.json", text: manifest }]);
		if (opts.showTime) printTiming("emitted", t0);
		printDiag(success(`${tree.modulePaths.length} module(s) → ${bold(splitRoot)}`));
		return;
	}
	entryPath = canonicalModulePath(opts.system, entryPath);
	registerCoreParsers();
	const config = buildResolverConfig(Target.JS, opts);
	const check = createCheckSession(false, createHostRoutines(opts.system));
	const checkedGraph = loadAndCheckGraph(entryPath, config, opts, check, opts.targetInfo);
	const graph = checkedGraph.graph;
	const outDir = outputDir != "" ? outputDir : "out";
	const outPath = opts.outputPath != ""
		? opts.outputPath
		: `${outDir}/${replaceExt(basename(entryPath), ".js")}`;

	const extImports: JsImportEntry[] = [];

	// Single-file bundle: accumulate all module code
	let bundle = "";
	let compiled = 0;
	// Each module's map is recorded from its own line 0, so composing them into
	// one bundle map needs the line each module landed on.
	const moduleSmaps: SourceInfo[] = [];
	const moduleSmapLines: int32[] = [];
	let bundleLines: int32 = 0;

	// Phase 1 — check + expand + comptime for EVERY module before any backend
	// transform runs: transformProgram mutates the registered module AST in
	// place, and a later module's macro expansion compiles helpers from the
	// DECLARING module's AST — transforming first hands the macro engine a
	// backend-lowered body the raiser prelude cannot resolve (msStringConcat).
	const unitPaths: string[] = [];
	const unitPrograms: Node[] = [];
	const unitCtxs: CheckerContext[] = [];
	const placed: PlacedModules = { paths: [], names: [] };
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;

		const checked = graphCheckedModule(checkedGraph, modPath, mod, opts);
		const program = checked.program;
		const ctx = checked.ctx;
		ctx.errors = [];
		validateTypedAST(ctx, program);
		ctx.errors = [];
		notePlacedFunctions(placed, modPath, program, opts);

		for (const entry of ctx.jsImportRegistry) extImports.push(entry);

		const macroExpanded = expandMacros(program, ctx);
		exitOnCheckerErrors(opts, ctx, modPath, mod.rawSource);
		unitPaths.push(modPath);
		unitPrograms.push(evaluateComptimeBlocks(macroExpanded));
		unitCtxs.push(ctx);
	}

	let declarations: JsDeclarationOutput[] = [];
	if (opts.declaration) {
		const layout = createJsTreeLayout();
		const entryName = basename(outPath);
		const supportRoot = entryName.slice(0, entryName.lastIndexOf(".")) + ".types";
		for (const path of unitPaths) {
			layout.outRelOf.set(path, path == entryPath ? entryName
				: `${supportRoot}/${outRelForModule(path, moduleNameProjectRoot(opts.system, entryPath, opts.projectRoot), config.stdPath)}`);
		}
		declarations = snapshotJsDeclarations(opts, graph, unitPaths, unitPrograms,
			unitCtxs, layout, [entryPath]);
		const taken = new HashMap<string, string>();
		reserveJsTreeOutput(opts, taken, entryName);
		if (opts.sourcemap) reserveJsTreeOutput(opts, taken, `${entryName}.map`);
		for (const file of declarations) reserveJsTreeOutput(opts, taken, file.outRel);
	}
	placePendingInstances(graph.dispatchRegistry.instantiation, (path: string): Node | null => unitProgramAt(unitPaths, unitPrograms, path), unitCtxs, true);
	const dynamicPlan = planDynamicModules(graph, entryPath, unitPaths, config.stdPath);

	let wasmBindings: JsBindings = { prelude: "", modules: [] };
	let entryReexports: BundleExport[] | null = null;
	const reexportedLocals = new Set<string>();
	if (placed.paths.length > 0) {
		const entryAt = unitPaths.indexOf(entryPath);
		entryReexports = checkJsBundleExports(unitCtxs[entryAt], unitPrograms[entryAt]);
		for (const r of entryReexports) {
			if (r.sym.symbolKind != SymbolKind.Enum) reexportedLocals.add(bundleExportLocal(r));
		}
		const outStem = outPath.endsWith(".js")
			? outPath.slice(0, outPath.length - 3)
			: outPath;
		wasmBindings = placeWasmModules(
			placed,
			graph,
			checkedGraph.registry,
			entryPath,
			dynamicPlan,
			unitPaths,
			outStem,
			(f: BoundaryFunction, sym: Symbol): string =>
				jsBundleReferenceName(sym, f.name),
			(cls: BoundaryErrorClass): string => jsBundleReferenceName(cls.sym, cls.name),
			(bundleName: string): boolean => reexportedLocals.has(bundleName),
			opts,
		);
	}

	// Phase 2 — backend transform + codegen
	let anyTopLevelAwait = placed.paths.length > 0;
	let entryExports = "";
	const bundled: BundledModule[] = [];
	const units: BundleUnit[] = [];
	const helpers = createJSHelpers();
	graph.dispatchRegistry.jsProgramScope = true;
	declareProgramActorsJs(graph.dispatchRegistry, unitPrograms);
	for (let ui = 0; ui < unitPaths.length; ui += 1) scanJsCells(unitPrograms[ui], unitCtxs[ui]);
	const loweredAt: int32[] = [];
	const lowered: TransformHead[] = [];
	for (let ui = 0; ui < unitPaths.length; ui += 1) {
		const modPath = unitPaths[ui];
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		if (placed.paths.includes(modPath)) withoutWasmFunctions(unitPrograms[ui]);
		if (!(config.stdPath != "" && modPath.startsWith(config.stdPath))) {
			refuseSyncAwaitOnJs(unitCtxs[ui], unitPrograms[ui]);
			exitOnCheckerErrors(opts, unitCtxs[ui], modPath, mod.rawSource);
		}
		refusePointerOpsOnJs(unitCtxs[ui], unitPrograms[ui]);
		if (modPath == entryPath && entryReexports == null) entryReexports = checkJsBundleExports(unitCtxs[ui], unitPrograms[ui]);
		exitOnCheckerErrors(opts, unitCtxs[ui], modPath, mod.rawSource);
		const body = transformJsUnitBody(unitPrograms[ui], unitCtxs[ui], opts.mode != MODE_DANGER);
		exitOnCheckerErrors(opts, unitCtxs[ui], modPath, mod.rawSource);
		loweredAt.push(ui);
		lowered.push(body);
	}
	lowerJsUnitsTogether(lowered, graph);
	for (let li = 0; li < lowered.length; li += 1) {
		const modPath = unitPaths[loweredAt[li]];
		const transformed = transformProgramFinish(lowered[li].program, lowered[li].ctx);
		exitOnCheckerErrors(opts, unitCtxs[loweredAt[li]], modPath, findModule(graph, modPath)!.rawSource);
		if (opts.checkFull) continue;
		let bound = "";
		for (const m of wasmBindings.modules) {
			if (m.modulePath == modPath) bound = m.code;
		}
		const moduleId = replaceExt(moduleDisplayPath(modPath), "");
		const result = generateJSBundleModule(transformed, modPath, opts.sourcemap, helpers, dynamicPlan, unitCtxs[loweredAt[li]]);
		if (hasTopLevelAwait(transformed)) {
			anyTopLevelAwait = true;
			if (dynamicPlan.lazy.has(modPath)) dynamicPlan.topLevelAwait.add(modPath);
		}
		if (modPath == entryPath) entryExports = bundleExportList(result.exportedNames, result.exportedLocals, entryReexports!);

		bundled.push({ modulePath: modPath, moduleId, firstUnit: units.length as int32, unitCount: result.units.length as int32, bound, smap: result.smap });
		for (const unit of result.units) units.push(unit);
		compiled = compiled + 1;
	}

	graph.dispatchRegistry.jsProgramScope = false;
	resetProgramActorsJs(graph.dispatchRegistry);
	if (opts.checkFull) {
		printCheckedFull(graph);
		return;
	}

	const alwaysRead: string[] = [bundleModuleEvaluator(dynamicPlan), wasmBindings.prelude, entryExports];
	for (const part of bundled) alwaysRead.push(part.bound);
	const live = liveUnits(units, alwaysRead);
	const keptText: string[] = [];
	for (const text of alwaysRead) keptText.push(text);
	for (let u = 0; u < units.length; u += 1) {
		if (live[u]) keptText.push(units[u].code);
	}
	const extImportKeys: string[] = [];
	const extImportNames: string[][] = [];
	for (const entry of namedExternalImports(extImports, keptText)) {
		let at = extImportKeys.indexOf(entry.modulePath);
		if (at < 0) {
			at = extImportKeys.length as int32;
			extImportKeys.push(entry.modulePath);
			extImportNames.push([]);
		}
		for (const n of entry.names) {
			if (!extImportNames[at].includes(n)) extImportNames[at].push(n);
		}
	}
	for (const at of evaluationPositions(dynamicPlan, bundled.map((part: BundledModule): string => part.modulePath))) {
		const part = bundled[at];
		let code = "";
		const keptLines: boolean[] = [];
		for (let u = part.firstUnit; u < part.firstUnit + part.unitCount; u += 1) {
			if (live[u]) code = code + units[u].code;
			if (!opts.sourcemap) continue;
			for (let line: int32 = countNewlines(units[u].code); line > 0; line -= 1) keptLines.push(live[u]);
		}
		if (code == "" && part.bound == "") continue;
		const separator = `\n// --- Module: ${part.moduleId} ---\n`;
		bundle = bundle + separator;
		if (opts.sourcemap) {
			bundleLines += countNewlines(separator);
			moduleSmaps.push(keepLines(part.smap, keptLines));
			moduleSmapLines.push(bundleLines);
			bundleLines += countNewlines(code);
		}
		bundle = bundle + code + part.bound;
		if (opts.sourcemap) bundleLines += countNewlines(part.bound);
	}

	// Assemble final output: header + external imports + module registry + all modules
	let output = "// Generated by MetaScript Compiler (single-file bundle)\n";
	for (let ei = 0; ei < extImportKeys.length; ei += 1) {
		output = output + "import { ";
		for (let ni = 0; ni < extImportNames[ei].length; ni += 1) {
			if (ni > 0) output = output + ", ";
			output = output + extImportNames[ei][ni];
		}
		output = output + ` } from "${extImportKeys[ei]}";\n`;
	}
	// Same reason as generateJSModule: node must meet module syntax before a top-level await.
	if (extImportKeys.length == 0 && anyTopLevelAwait) output = output + "export {};\n";
	output = output + bundleModuleEvaluator(dynamicPlan) + wasmBindings.prelude;
	const headerLines = opts.sourcemap ? countNewlines(output) : 0 as int32;
	output = output + bundle + entryExports;

	// `--output` wins here exactly as it does for the C binary. Deriving the
	// name from the entry file alone collides for directory-style programs,
	// which are all spelled `main.ms`.
	ensureDir(dirname(outPath));
	// The link comment goes after the map is built; it sits past every mapped
	// line, so it shifts nothing.
	if (opts.sourcemap) {
		const mapName = `${basename(outPath)}.map`;
		const combined = createSourceInfo();
		for (let mi = 0; mi < moduleSmaps.length; mi += 1) {
			appendInfo(combined, moduleSmaps[mi], (headerLines + moduleSmapLines[mi]) as int32);
		}
		const stdRootForMap = config.stdPath;
		const stdIgnored = ignoredFileIndexes(combined, (p: string): boolean => stdRootForMap != "" && p.startsWith(stdRootForMap));
		writeOutput(opts, `${outPath}.map`, toSourceMapJson(combined, basename(outPath), mapDirOf(outPath), readSourceText, stdIgnored));
		output = `${output}\n//# sourceMappingURL=${mapName}\n`;
	}
	writeOutput(opts, outPath, output);
	publishJsDeclarations(opts, dirname(outPath), declarations);
	printDiag(success(`${compiled} module(s) bundled → ${bold(outPath)}`));
}

const HCR_CORE_STD_ROOTS: string[] = ["hcr/engine.cms", "io/engineUring.cms", "io/engineReadiness.cms", "io/engineIocp.cms"];

const HCR_SHARED_NATIVE_SOURCES: string[] = [
	"vendor/miniz/miniz.c",
	"vendor/miniz/miniz_tdef.c",
	"vendor/miniz/miniz_tinfl.c",
];

// Platform-specific runtime compile — dispatch + selectors + pool + fs.
function hcrSharedNativeDirectives(modules: ProcessedModule[], includePaths: HashSet<string>, opts: CliOptions): string {
	const flags: HashMap<string, string> = new HashMap<string, string>();
	const root = resolveRuntimeDir();
	for (const module of modules) {
		for (const entry of module.ctx.compileDirectives.split("\n")) {
			const tab = entry.indexOf("\t");
			if (tab < 0) continue;
			const dir = dirname(module.modPath);
			const source = canonicalModulePath(opts.system, resolveCompileSource(opts, entry.slice(0, tab), dir, includePaths, root));
			for (const shared of HCR_SHARED_NATIVE_SOURCES) {
				if (source != canonicalModulePath(opts.system, join(root, shared))) continue;
				const config = appendFlag(entry.slice(tab + 1, entry.length), userProjectFlag(opts.system, source, opts.projectRoot, root));
				const previous = flags.get(shared);
				if (previous != null && previous != config) {
					printError(opts, `HCR shared native source '${shared}' has conflicting @compile flags`);
					stopBuild(opts);
				}
				flags.set(shared, config);
			}
		}
	}
	let directives = "";
	for (const shared of HCR_SHARED_NATIVE_SOURCES) {
		if (directives != "") directives = directives + "\n";
		directives = directives + shared;
		const config = flags.get(shared);
		if (config != null) directives = directives + "\t" + config;
	}
	return directives;
}

function compilePlatformRuntime(includePaths: HashSet<string>, allFlags: string, opts: CliOptions, sharedDirectives: string = "", sourcesOnly: boolean = false): string[] {
	if (opts.targetOs == "bare" && opts.cpuTarget == "wasm32") {
		return processCompileDirectives(opts, 
			"runtime/freestanding/libc.c", resolveRuntimeDir(), includePaths, allFlags,
			opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose,
			opts.targetOs, opts.projectRoot, resolveRuntimeDir(),
		);
	}
	if (opts.targetOs == "solana") {
		return processCompileDirectives(opts, 
			"runtime/freestanding/musl/pow.c\nruntime/freestanding/musl/pow_data.c\nruntime/freestanding/musl/exp_data.c", resolveRuntimeDir(), includePaths, allFlags,
			opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose,
			opts.targetOs, opts.projectRoot, resolveRuntimeDir(),
		);
	}
	if (opts.targetOs == "bare") return [];

	let rtFiles = "";
	if (opts.targetOs == "emcc") {
		rtFiles = "runtime/promise/dispatchEmcc.c\nruntime/promise/pool.c\nruntime/promise/awaitGroup.c";
	} else if (opts.targetOs == "wasm") {
		rtFiles = "runtime/promise/pool.c\nruntime/promise/awaitGroup.c";
	} else {
		// Desktop: full dispatcher + thread pool + selectors
		rtFiles = "runtime/promise/dispatchFull.c";
		rtFiles = rtFiles + "\n" + "runtime/promise/pool.c";
		rtFiles = rtFiles + "\n" + "runtime/promise/awaitGroup.c";
		rtFiles = rtFiles + "\n" + "runtime/actor/actor.c";
	}

	if (opts.isHcr) {
		rtFiles = rtFiles + "\n" + "runtime/hcr.c";
		rtFiles = rtFiles + "\n" + sharedDirectives;
	}

	if (rtFiles == "") return [];
	if (sourcesOnly) return rtFiles.split("\n");
	const objects = processCompileDirectives(opts, rtFiles, resolveRuntimeDir(), includePaths, allFlags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose, opts.targetOs, opts.projectRoot, resolveRuntimeDir());
	if (opts.isHcr) {
		for (const source of HCR_SHARED_NATIVE_SOURCES) {
			_compiledOFiles.add("hcr-native:" + canonicalModulePath(opts.system, join(resolveRuntimeDir(), source)));
		}
	}
	return objects;
}

// ===== Check =====
// Stop-after-check variant of the build driver: same module graph, same
// resolver config, same cross-module check pass — it simply returns instead of
// continuing into transform/analyze/codegen. loadAndCheckGraph reports and
// exits on any module or type error.

export function cmdCheckC(entryPath: string, opts: CliOptions): void {
	if (opts.checkFull) {
		if (opts.target == Target.JS) cmdBuildJS(entryPath, "", opts);
		else cmdBuildC(entryPath, opts);
		return;
	}
	entryPath = canonicalModulePath(opts.system, entryPath);
	registerCoreParsers();
	_renderErrorMax = opts.errorMax;
	resolveTargetGcMode(opts);
	const config = buildResolverConfig(opts.target, opts);
	setGraphCheckTiming(opts.showTime);
	setGraphLoadTiming(opts.showTime);
	const check = createCheckSession(false, createHostRoutines(opts.system));
	const checkedGraph = loadAndCheckGraph(entryPath, config, opts, check, opts.targetInfo, gcModeOf(opts.gcMode));
	const graph = checkedGraph.graph;
	console.log(`${success("OK")} ${dim(`no type errors in ${graph.loadOrder.length} module(s)`)}`);
}

function printCheckedFull(graph: ModuleGraph): void {
	console.log(`${success("OK")} ${dim(`no errors in ${graph.loadOrder.length} module(s) up to codegen`)}`);
}

interface HcrBuildAbi {
	bundlePath: string;
	hadCurrent: boolean;
	current: HcrModuleAbi[];
	candidate: HcrModuleAbi[];
	modulePaths: string[];
}

function hcrBuildRoot(entryPath: string, projectRoot: string): string {
	let root = projectRoot != "" ? normalize(projectRoot) : dirname(entryPath);
	if (!isUnder(entryPath, root)) root = dirname(entryPath);
	return root;
}

function hcrModuleId(
	modPath: string,
	root: string,
	stdPath: string,
	deps: DepsSection,
	coreModules: string[],
): string {
	if (isCHeaderPath(modPath)) return "";
	if (stdPath != "" && isUnder(modPath, stdPath)) {
		if (coreModules.includes(modPath)) return "";
		for (const dir of RAISER_ONLY_STD_DIRS) {
			if (isUnder(modPath, join(stdPath, dir))) return "";
		}
		return `std/${replaceExt(relative(stdPath, modPath), "")}`;
	}
	if (isUnder(modPath, root)) return replaceExt(relative(root, modPath), "");
	for (let i = 0; i < deps.keys.length; i += 1) {
		if (isUnder(modPath, deps.values[i])) return `${deps.keys[i]}/${replaceExt(relative(deps.values[i], modPath), "")}`;
	}
	return "";
}

function hcrFunctionSymbol(fn: Symbol): string {
	if (fn.exportName != "") return fn.exportName;
	if (fn.nativeName != "") return fn.nativeName;
	if (hasFlag(fn, SymbolFlag.ImportC)) return safeName(fn.name);
	return mangleProcName(fn.name, mangleModuleName(buildModuleNameRoots(), fn.modulePath), fn.disamb);
}
function hcrFunctionSlot(fn: Symbol): string {
	if (fn.exportName != "") return fn.exportName;
	if (fn.nativeName != "") return fn.nativeName;
	if (hasFlag(fn, SymbolFlag.ImportC)) return safeName(fn.name);
	return `${fn.name}#${fn.disamb}`;
}


function appendHcrFunctionExport(exports: HcrAbiExport[], moduleId: string, info: ExportedSymInfo, fn: Symbol): Result<void, string> {
	if (hasFlag(fn, SymbolFlag.OverloadSig) || hasFlag(fn, SymbolFlag.Borrow)
		|| hasFlag(fn, SymbolFlag.ImportC)) return Result.ok(null);
	if (fn.declNode == null || fn.declNode.kind != NodeKind.FunctionDecl) return Result.ok(null);
	const decl = fn.declNode.data as FunctionDeclData;
	if (decl.fnBody == null || decl.fnFlags.includes("extern")) return Result.ok(null);
	if (hasGenericParams(fn.symbolType) || hasFlag(fn, SymbolFlag.CompileTime)) return Result.ok(null);
	if (fn.declNode != null && fn.declNode.kind == NodeKind.FunctionDecl && isGenericFn((fn.declNode.data as FunctionDeclData).fnFlags)) return Result.ok(null);
	exports.push(createHcrAbiExport(moduleId, hcrFunctionSymbol(fn), hcrSignatureKey(fn.symbolType), hcrFunctionSlot(fn)));
	return Result.ok(null);
}

function hcrModuleExports(registry: ExportRegistry, moduleId: string, modPath: string): Result<HcrAbiExport[], string> {
	const exports: HcrAbiExport[] = [];
	const moduleExports = findModuleExports(registry, modPath);
	if (moduleExports == null) return Result.ok(exports);
	for (const info of moduleExports.symbols) {
		if (info.sym.modulePath != modPath || info.sym.symbolKind != SymbolKind.Function) continue;
		const primary = appendHcrFunctionExport(exports, moduleId, info, info.sym);
		if (!primary.ok) return Result.err(primary.error);
		for (const ov of info.sym.overloads) {
			const overload = appendHcrFunctionExport(exports, moduleId, info, ov);
			if (!overload.ok) return Result.err(overload.error);
		}
	}
	return Result.ok(exports);
}

function prepareHcrBuildAbi(
	graph: ModuleGraph,
	registry: ExportRegistry,
	entryPath: string,
	outBinary: string,
	opts: CliOptions,
	compileFlags: string,
	stdPath: string,
	coreModules: string[],
): Result<HcrBuildAbi, string> {
	const bundlePath = outBinary + ".hcrabi";
	const hadCurrent = exists(bundlePath);
	let current: HcrModuleAbi[] = [];
	if (hadCurrent) {
		const content = try readFile(bundlePath) catch "";
		if (content == "") return Result.err(`cannot read current HCR ABI bundle '${bundlePath}'`);
		const parsed = parseHcrAbiBundle(content);
		if (!parsed.ok) return Result.err(`invalid current HCR ABI bundle '${bundlePath}': ${parsed.error}`);
		current = parsed.value;
	}
	const built = buildHcrCandidateAbi(graph, registry, entryPath, opts, compileFlags, stdPath, coreModules);
	if (!built.ok) return Result.err(built.error);
	return Result.ok({
		bundlePath,
		hadCurrent,
		current,
		candidate: built.value.candidate,
		modulePaths: built.value.modulePaths,
	});
}

interface HcrCandidateAbi {
	candidate: HcrModuleAbi[];
	modulePaths: string[];
}

function buildHcrCandidateAbi(
	graph: ModuleGraph,
	registry: ExportRegistry,
	entryPath: string,
	opts: CliOptions,
	compileFlags: string,
	stdPath: string,
	coreModules: string[],
): Result<HcrCandidateAbi, string> {
	const root = hcrBuildRoot(entryPath, opts.projectRoot);
	const deps = depRoots(opts.system, opts.projectRoot != "" ? opts.projectRoot : root);
	const cpu = opts.targetInfo.cpu != "" ? opts.targetInfo.cpu : "host";
	const targetKey = `${opts.targetOs}:${cpu}:${opts.targetInfo.ptrSize}:${opts.targetInfo.floatSize}`;
	const toolchainKey = `${VERSION}:${toolchainStamp(opts.cacheState)}:${getCompilerName(opts.ccCompiler, opts.ccBinary)}:${hashContent(compileFlags)}`;
	const candidate: HcrModuleAbi[] = [];
	const modulePaths: string[] = [];
	const imageOwners = new HashMap<string, string>();
	const globalImportIds: string[] = [];
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null || !mod.extraPrelude) continue;
		const moduleId = hcrModuleId(modPath, root, stdPath, deps, coreModules);
		if (moduleId != "") globalImportIds.push(moduleId);
	}
	for (const modPath of graph.loadOrder) {
		const moduleId = hcrModuleId(modPath, root, stdPath, deps, coreModules);
		if (moduleId == "") continue;
		const imageName = moduleId.replaceAll("/", ".");
		const owner = imageOwners.get(imageName);
		if (owner != null) {
			return Result.err(`HCR modules '${owner}' and '${modPath}' both build the image '${imageName}'; rename one of them`);
		}
		imageOwners.set(imageName, modPath);
		const mod = findModule(graph, modPath);
		if (mod == null) return Result.err(`HCR ABI module '${modPath}' is missing from the graph`);
		const dependencies: string[] = [];
		for (const imported of mod.imports) {
			const dependencyId = hcrModuleId(imported.sourcePath, root, stdPath, deps, coreModules);
			if (dependencyId == "") continue;
			dependencies.push(dependencyId);
		}
		for (const globalId of globalImportIds) {
			if (globalId != moduleId && !dependencies.includes(globalId)) dependencies.push(globalId);
		}
		const exports = hcrModuleExports(registry, moduleId, modPath);
		if (!exports.ok) return Result.err(exports.error);
		const manifest = buildHcrModuleAbi(
			moduleId,
			targetKey,
			opts.gcMode,
			toolchainKey,
			dependencies,
			exports.value,
		);
		if (!manifest.ok) return Result.err(manifest.error);
		candidate.push(manifest.value);
		modulePaths.push(modPath);
	}
	return Result.ok({ candidate, modulePaths });
}



function pushDispatcherJob(cJobs: ModuleCompileJob[], oSlots: string[][], key: string, source: string, flags: string, opts: CliOptions): void {
	dumpForVerify(opts, key, source);
	const fp = moduleCompileFp(opts.cacheState, source, fullCompileCmd(opts.ccCompiler, opts.mode, flags, opts.ccBinary));
	if (isCCodeCached(opts.cacheState, key, fp)) {
		oSlots.push([stableOFileFp(opts.cacheState, key, fp)]);
		return;
	}
	const sourceFp = moduleStoreSource(source);
	writeCSource(opts.cacheState, key, sourceFp, source);
	oSlots.push([]);
	cJobs.push({ cFile: stableCFileFp(opts.cacheState, key, sourceFp), oFile: stableOFileFp(opts.cacheState, key, fp), modPath: "", flags, fp: "", baseFp: fp, depFile: "", cacheKey: key, slot: oSlots.length - 1, storeKey: "" });
}

function moduleOutputFor(outputs: CModuleOutput[], modPath: string): CModuleOutput | null {
	for (const output of outputs) {
		if (output.modulePath == modPath) return output;
	}
	return null;
}

function hcrImageStem(outBinary: string): string {
	const slash = outBinary.lastIndexOf("/");
	const dot = outBinary.lastIndexOf(".");
	return dot > slash ? outBinary.substring(0, dot) : outBinary;
}

function hcrImageExt(outBinary: string): string {
	const slash = outBinary.lastIndexOf("/");
	const dot = outBinary.lastIndexOf(".");
	return dot > slash ? outBinary.substring(dot, outBinary.length) : "";
}

function hcrImagePath(outBinary: string, moduleId: string): string {
	return `${hcrImageStem(outBinary)}.${moduleId.replaceAll("/", ".")}${hcrImageExt(outBinary)}`;
}

function hcrCoreImagePath(outBinary: string, targetOs: string): string {
	const stem = `${hcrImageStem(outBinary)}.core`;
	if (targetOs == "windows") return `${stem}.dll`;
	if (targetOs == "linux" || targetOs == "android") return `${stem}.so`;
	if (targetOs == "darwin" || targetOs == "macos") return `${stem}.dylib`;
	return "";
}

test "HCR core image takes the target's shared-library extension, not the output's" {
	assert hcrCoreImagePath("out/module.hcr", "macos") == "out/module.core.dylib";
	assert hcrCoreImagePath("out/module.hcr", "darwin") == "out/module.core.dylib";
	assert hcrCoreImagePath("out/module.hcr", "linux") == "out/module.core.so";
	assert hcrCoreImagePath("out/module.hcr", "windows") == "out/module.core.dll";
	assert hcrCoreImagePath("out/module.dll", "windows") == "out/module.core.dll";
	assert hcrCoreImagePath("out/app", "linux") == "out/app.core.so";
	assert hcrCoreImagePath("out/libapp.so", "android") == "out/libapp.core.so";
}

function linkHcrImage(objects: string[], coreInput: string, externalInputs: string[], image: string, flags: string, opts: CliOptions): boolean {
	if (isLinkCached(opts.cacheState, objects, externalInputs, flags, image, opts.ccCompiler, opts.ccBinary, image)) {
		_hcrWarmLinks.push({ image, flags });
		return false;
	}
	const inputs: string[] = [];
	for (const oFile of objects) inputs.push(oFile);
	if (coreInput != "") {
		inputs.push(coreInput);
		for (const obj of externalInputs) inputs.push(obj);
	}
	const linked = linkObjects(inputs, image, flags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.targetOs);
	if (!linked.ok) {
		recordError(opts, `link failed for HCR image ${image} (exit ${linked.error.exitCode})`);
		console.log(`${error("error")}: link failed for HCR image ${image} ${dim(`(exit ${linked.error.exitCode})`)}`);
		if (linked.error.errorOutput != "") console.log(linked.error.errorOutput);
		throw new Error(BUILD_STOPPED);
	}
	writeLinkCache(opts.cacheState, objects, externalInputs, flags, image, opts.ccCompiler, opts.ccBinary, image);
	return true;
}

function namedSources(opts: CliOptions): string[] {
	return opts.compileEntries.map((entry: string): string => entry.split("\t")[0]);
}

function namedSourceIdentity(opts: CliOptions): string {
	if (opts.compileEntries.length == 0) return "";
	return ` compile=${opts.compileEntries.join(",").replaceAll("\t", ":")}`;
}

function compileNamedSources(opts: CliOptions, ownerDir: string, includePaths: HashSet<string>, flags: string): string[] {
	if (opts.compileEntries.length == 0) return [];
	return processCompileDirectives(opts, opts.compileEntries.join("\n"), ownerDir, includePaths, flags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose, opts.targetOs, opts.projectRoot, resolveRuntimeDir());
}

function linkInputs(opts: CliOptions): string[] {
	const inputs: string[] = [];
	for (const obj of globalLinkObjects()) inputs.push(obj);
	for (const obj of opts.link) {
		if (!inputs.includes(obj)) inputs.push(obj);
	}
	return inputs;
}

function linkHcrImages(
	oSlots: string[][],
	moduleSlots: int32[],
	jobPaths: string[],
	coreSlot: int32,
	imageSlots: int32[],
	hcrModulePaths: string[],
	hcrModules: HcrIndirectModule[],
	entryPath: string,
	outBinary: string,
	allFlags: string,
	coreBaseFlags: string,
	opts: CliOptions,
): string[] {
	const linkFlags = cliLinkFlags(withoutPreprocessorArgs(flagArgsOrExit(opts, allFlags)).join(" "), opts, false, [...globalLinkFlags()]);
	const externalInputs = linkInputs(opts);

	const core = hcrCoreImagePath(outBinary, opts.targetOs);
	let coreFlags = cliLinkFlags(coreBaseFlags, opts, false, [...globalLinkFlags()]);
	let imageFlags = linkFlags;
	let coreInput = core;
	if (opts.targetOs == "windows") {
		coreInput = `${hcrImageStem(outBinary)}.core.lib`;
		coreFlags = appendFlag(coreFlags, "-Wl,--export-all-symbols");
		coreFlags = appendFlag(coreFlags, quoteCcArg(`-Wl,--out-implib,${coreInput}`));
	} else if (opts.targetOs == "linux" || opts.targetOs == "android") {
		coreFlags = appendFlag(coreFlags, quoteCcArg(`-Wl,-soname,${basename(core)}`));
		imageFlags = appendFlag(imageFlags, "-Wl,-rpath,$ORIGIN");
	} else if (opts.targetOs == "darwin" || opts.targetOs == "macos") {
		coreFlags = appendFlag(coreFlags, quoteCcArg(`-Wl,-install_name,@rpath/${basename(core)}`));
		imageFlags = appendFlag(imageFlags, "-Wl,-rpath,@loader_path");
	} else {
		printErrorOut(opts, `--hcr has no per-module image adapter for target '${opts.targetOs}'`);
		throw new Error(BUILD_STOPPED);
	}

	const coreObjects: string[] = [];
	for (const oFile of oSlots[0]) coreObjects.push(oFile);
	for (let j = 0; j < jobPaths.length; j += 1) {
		if (hcrModulePaths.includes(jobPaths[j])) continue;
		for (const oFile of oSlots[moduleSlots[j]]) coreObjects.push(oFile);
		for (const oFile of oSlots[moduleSlots[j] + 1]) coreObjects.push(oFile);
	}
	for (const oFile of oSlots[coreSlot]) coreObjects.push(oFile);
	for (const obj of externalInputs) coreObjects.push(obj);
	linkHcrImage(coreObjects, "", externalInputs, core, coreFlags, opts);

	const relinked: string[] = [];
	for (let i = 0; i < hcrModulePaths.length; i += 1) {
		const moduleId = hcrModules[i].moduleId;
		if (moduleId == "core") {
			printErrorOut(opts, `HCR module id 'core' collides with the core image name; rename the module`);
			throw new Error(BUILD_STOPPED);
		}
		const j = jobPaths.indexOf(hcrModulePaths[i]);
		if (j < 0) {
			printErrorOut(opts, `internal: HCR module '${hcrModulePaths[i]}' was not emitted`);
			throw new Error(BUILD_STOPPED);
		}
		const objects: string[] = [];
		for (const oFile of oSlots[moduleSlots[j]]) objects.push(oFile);
		for (const oFile of oSlots[moduleSlots[j] + 1]) objects.push(oFile);
		for (const oFile of oSlots[imageSlots[i]]) objects.push(oFile);
		const image = hcrModulePaths[i] == entryPath ? outBinary : hcrImagePath(outBinary, moduleId);
		let flags = imageFlags;
		if (opts.targetOs == "windows") flags = appendFlag(flags, quoteCcArg(`-Wl,--out-implib,${cacheDir(opts.cacheState)}/hcr-${hashContent(image)}.lib`));
		if (linkHcrImage(objects, coreInput, externalInputs, image, flags, opts)) relinked.push(hcrModulePaths[i]);
	}
	return relinked;
}

function hcrTypeLayoutKeys(layouts: HcrTypeLayout[]): string[] {
	const pairs: string[] = [];
	for (const layout of layouts) {
		pairs.push(layout.name);
		pairs.push(hcrLayoutKey(layout.subject));
	}
	return pairs;
}

function hcrReloadHandlers(program: Node | null, flag: SymbolFlag): string[] {
	const names: string[] = [];
	if (program == null) return names;
	for (const stmt of (program.data as ProgramData).programStmts) {
		const fn = exportedFunctionOf(stmt);
		if (fn == null || fn.resolvedSym == null || !hasFlag(fn.resolvedSym, flag)) continue;
		names.push(fn.resolvedSym.exportName);
	}
	return names;
}

const RAISER_ONLY_STD_DIRS: readonly string[] = ["meta"];

function raiserOnlyStd(path: string, stdPath: string): boolean {
	for (const dir of RAISER_ONLY_STD_DIRS) {
		if (isUnder(path, join(stdPath, dir))) return true;
	}
	return false;
}

function compileTimeModules(paths: string[], stdPath: string): string[] {
	const modules: string[] = [];
	if (stdPath == "") return modules;
	for (const path of paths) {
		for (const dir of RAISER_ONLY_STD_DIRS) {
			if (isUnder(path, join(stdPath, dir)) && !modules.includes(path)) modules.push(path);
		}
	}
	return modules;
}

function refuseRuntimeCompileTimeReach(opts: CliOptions, aliveSet: Readonly<AliveSet>): void {
	if (aliveSet.compileTimeReaches.length == 0) return;
	for (const chain of aliveSet.compileTimeReaches) {
		printError(opts, `runtime code calls a function that exists only while macros expand: ${chain}; call it from a macro or a @comptime function`);
	}
	throw new Error(BUILD_STOPPED);
}

function collectCFunctionNames(node: Node, exports: HashMap<string, string>, externs: string[], compilerCalls: string[], path: string): void {
	const sym = node.resolvedSym;
	if (node.kind == NodeKind.FunctionDecl && sym != null) {
		if (hasFlag(sym, SymbolFlag.ImportC)) externs.push(sym.name);
		else if (sym.exportName != "") exports.set(sym.exportName, path);
		if (hasFlag(sym, SymbolFlag.ImportC) && hasFlag(sym, SymbolFlag.CompilerProc)) compilerCalls.push(sym.name);
	}
	if (node.kind == NodeKind.VariableDecl && sym != null && !hasFlag(sym, SymbolFlag.ImportC) && sym.exportName != "") exports.set(sym.exportName, path);
	forEachChild(node, (child: Node): void => { collectCFunctionNames(child, exports, externs, compilerCalls, path); });
}

function hcrReloadablePaths(graph: ModuleGraph, entryPath: string, opts: CliOptions, stdPath: string): string[] {
	const root = hcrBuildRoot(entryPath, opts.projectRoot);
	const deps = depRoots(opts.system, opts.projectRoot != "" ? opts.projectRoot : root);
	const paths: string[] = [];
	for (const path of graph.loadOrder) {
		if (hcrModuleId(path, root, stdPath, deps, []) != "") paths.push(path);
	}
	return paths;
}

function hcrCoreUserModules(graph: ModuleGraph, entryPath: string, opts: CliOptions, stdPath: string): string[] {
	const root = hcrBuildRoot(entryPath, opts.projectRoot);
	const deps = depRoots(opts.system, opts.projectRoot != "" ? opts.projectRoot : root);
	const users: string[] = [];
	for (const path of graph.loadOrder) {
		if (!isUnder(path, stdPath) && hcrModuleId(path, root, stdPath, deps, []) == "") users.push(path);
	}
	return users;
}

function isCIdentChar(c: number): boolean {
	return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
}

class CScan {
	names: HashSet<string> = new HashSet<string>();
	defs: HashMap<string, string[]> = new HashMap<string, string[]>();
	includes: string[] = [];
}

function addCDef(scan: CScan, def: string, word: string): void {
	if (def == word) return;
	const mentions = scan.defs.get(def);
	if (mentions == null) scan.defs.set(def, [word]);
	else if (!mentions.includes(word)) mentions.push(word);
}

function skipCLine(text: string, from: int32): int32 {
	let i = from;
	const n = text.length;
	while (i < n && text.charCodeAt(i) != 10) {
		if (text.charCodeAt(i) == 92 && i + 1 < n) i += 1;
		i += 1;
	}
	return i;
}

// What a C text mentions outside comments, strings and character literals: every name, the names each function body and each #define mentions under that definition's name, and its quoted includes.
function scanCText(text: string): CScan {
	const scan = new CScan();
	const n = text.length;
	let i = 0;
	let depth = 0;
	let paren = 0;
	let atLineStart = true;
	let candidate = "";
	let body = "";
	let macro = "";
	while (i < n) {
		const c = text.charCodeAt(i);
		const next = i + 1 < n ? text.charCodeAt(i + 1) : 0;
		if (c == 10) {
			if (macro != "" && !(i > 0 && text.charCodeAt(i - 1) == 92)) macro = "";
			atLineStart = true;
			i += 1;
		} else if (c == 32 || c == 9 || c == 13) {
			i += 1;
		} else if (c == 47 && next == 47) {
			i = skipCLine(text, i);
		} else if (c == 47 && next == 42) {
			i += 2;
			while (i + 1 < n && !(text.charCodeAt(i) == 42 && text.charCodeAt(i + 1) == 47)) i += 1;
			i += 2;
		} else if (c == 35 && atLineStart) {
			i += 1;
			while (i < n && (text.charCodeAt(i) == 32 || text.charCodeAt(i) == 9)) i += 1;
			let end = i;
			while (end < n && isCIdentChar(text.charCodeAt(end))) end += 1;
			const directive = text.slice(i, end);
			if (directive == "define") {
				i = end;
				while (i < n && (text.charCodeAt(i) == 32 || text.charCodeAt(i) == 9)) i += 1;
				let nameEnd = i;
				while (nameEnd < n && isCIdentChar(text.charCodeAt(nameEnd))) nameEnd += 1;
				macro = text.slice(i, nameEnd);
				i = nameEnd;
			} else {
				const lineEnd = skipCLine(text, end);
				if (directive == "include") {
					const line = text.slice(end, lineEnd);
					const open = line.indexOf("\"");
					const close = open < 0 ? -1 : line.indexOf("\"", open + 1);
					if (close > open) scan.includes.push(line.slice(open + 1, close));
				}
				i = lineEnd;
			}
			atLineStart = false;
		} else if (c == 34 || c == 39) {
			atLineStart = false;
			i += 1;
			while (i < n && text.charCodeAt(i) != c && text.charCodeAt(i) != 10) {
				if (text.charCodeAt(i) == 92) i += 1;
				i += 1;
			}
			i += 1;
		} else if (isCIdentChar(c)) {
			atLineStart = false;
			let end = i + 1;
			while (end < n && isCIdentChar(text.charCodeAt(end))) end += 1;
			const word = text.slice(i, end);
			scan.names.add(word);
			if (macro != "") addCDef(scan, macro, word);
			else if (depth > 0) {
				if (body != "") addCDef(scan, body, word);
			} else if (paren == 0) {
				let after = end;
				while (after < n && (text.charCodeAt(after) == 32 || text.charCodeAt(after) == 9)) after += 1;
				if (after < n && text.charCodeAt(after) == 40) candidate = word;
			}
			i = end;
		} else {
			atLineStart = false;
			if (c == 123) {
				if (depth == 0) body = candidate;
				depth += 1;
			} else if (c == 125) {
				if (depth > 0) depth -= 1;
				if (depth == 0) {
					body = "";
					candidate = "";
				}
			} else if (c == 40) paren += 1;
			else if (c == 41) {
				if (paren > 0) paren -= 1;
			} else if (c == 59 && depth == 0) {
				candidate = "";
			}
			i += 1;
		}
	}
	return scan;
}

// The C a core image keeps runs inside core: its own sources, and the static inline functions and macros of the headers they and every emitted unit include, once something uses them. Every std module whose @exportName symbol that C names has to be a core member.
class KeptCUse {
	exports: HashMap<string, string> = new HashMap<string, string>();
	stdPath: string = "";
	scans: HashMap<string, CScan> = new HashMap<string, CScan>();
	headers: HashSet<string> = new HashSet<string>();
	defs: HashMap<string, string[]> = new HashMap<string, string[]>();
	used: HashSet<string> = new HashSet<string>();
	owners: string[] = [];
	root: string = "";
}

function keptCScan(kept: KeptCUse, path: string): CScan {
	let scan = kept.scans.get(path);
	if (scan == null) {
		const raw = readFileBytes(path);
		if (!raw.ok) throw new Error(`internal: the kept C file '${path}' cannot be read: ${raw.error}`);
		const bytes = raw.value;
		for (let i = 0; i < bytes.length; i += 1) if (bytes[i] >= 128) bytes[i] = 32;
		scan = scanCText(wellFormedString(bytes));
		kept.scans.set(path, scan);
	}
	return scan;
}

function keptCUse(opts: CliOptions, kept: KeptCUse, name: string, strict: boolean): void {
	if (kept.used.has(name)) return;
	kept.used.add(name);
	const owner = kept.exports.get(name);
	if (owner != null) {
		if (raiserOnlyStd(owner, kept.stdPath)) {
			if (!strict) return;
			printError(opts, `${kept.root} is compiled into the --hcr core image and reaches '${name}', which ${owner} defines; that module only runs while macros expand and cannot be in the core image`);
			stopBuild(opts);
		}
		if (!kept.owners.includes(owner)) kept.owners.push(owner);
	}
	for (const word of kept.defs.get(name) ?? []) keptCUse(opts, kept, word, strict);
}

function keptCHeader(opts: CliOptions, kept: KeptCUse, header: string, includer: string): void {
	let path = join(dirname(includer), header);
	if (!exists(path)) path = join(resolveRuntimeDir(), header);
	if (!exists(path)) return;
	path = canonicalModulePath(opts.system, path);
	if (kept.headers.has(path)) return;
	kept.headers.add(path);
	const scan = keptCScan(kept, path);
	for (const [def, words] of scan.defs) {
		const known = kept.defs.get(def);
		if (known == null) kept.defs.set(def, words.slice());
		else for (const word of words) if (!known.includes(word)) known.push(word);
		if (kept.used.has(def)) for (const word of words) keptCUse(opts, kept, word, true);
	}
	for (const inner of scan.includes) keptCHeader(opts, kept, inner, path);
}

function keptCSource(opts: CliOptions, kept: KeptCUse, source: string): void {
	kept.root = source;
	const scan = keptCScan(kept, source);
	for (const header of scan.includes) keptCHeader(opts, kept, header, source);
	for (const name of scan.names) keptCUse(opts, kept, name, true);
}

// The C sources an --hcr core image compiles from `moduleDir`'s directives: one resolved path per `@compile` entry.
function hcrCoreCSources(opts: CliOptions, directives: string, moduleDir: string): string[] {
	const sources: string[] = [];
	for (const entry of directives.split("\n")) {
		if (entry == "") continue;
		const tab = entry.indexOf("\t");
		sources.push(resolveCompileSource(opts, tab < 0 ? entry : entry.slice(0, tab), moduleDir, new HashSet<string>(), resolveRuntimeDir()));
	}
	return sources;
}

function hcrCoreModules(
	graph: ModuleGraph,
	preludeCtx: CheckerContext,
	stdPath: string,
	session: BuildSession,
	coreUsers: string[],
	opts: CliOptions,
): string[] {
	if (session.hcrCoreModules.length > 0) {
		let changed = false;
		for (const path of session.check.rechecked) {
			if (isUnder(path, stdPath) || coreUsers.includes(path)) changed = true;
		}
		if (!changed) return session.hcrCoreModules;
	}
	const fPrograms = flowStart();
	const paths: string[] = [];
	const programs: Node[] = [];
	for (const path of graph.loadOrder) {
		if (!isUnder(path, stdPath)) continue;
		const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, path);
		if (program == null) {
			throw new Error(`internal: HCR standard module '${path}' was not checked`);
		}
		paths.push(path);
		programs.push(program);
	}
	for (const path of coreUsers) {
		const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, path);
		if (program == null) {
			throw new Error(`internal: HCR core module '${path}' was not checked`);
		}
		paths.push(path);
		programs.push(program);
	}
	const instancesByHome = new HashMap<string, Node[]>();
	for (const path of paths) {
		for (const instNode of session.check.instances.get(path) ?? []) {
			const home = instNode.resolvedSym!.modulePath;
			const placed = instancesByHome.get(home);
			if (placed == null) instancesByHome.set(home, [instNode]);
			else placed.push(instNode);
		}
	}
	for (let i = 0; i < paths.length; i += 1) programs[i] = programWithInstances(programs[i], instancesByHome.get(paths[i]) ?? null);
	const cExports = new HashMap<string, string>();
	const cExterns = new HashMap<string, string[]>();
	const compilerCalls: string[] = [];
	for (let i = 0; i < paths.length; i += 1) {
		if (!isUnder(paths[i], stdPath)) continue;
		const externs: string[] = [];
		collectCFunctionNames(programs[i], cExports, externs, compilerCalls, paths[i]);
		cExterns.set(paths[i], externs);
	}
	let group: string[] = [];
	for (const root of HCR_CORE_STD_ROOTS) {
		const path = canonicalModulePath(opts.system, join(stdPath, root));
		if (findModule(graph, path) != null) group.push(path);
	}
	for (const name of compilerCalls) {
		const owner = cExports.get(name);
		if (owner != null && !group.includes(owner) && !raiserOnlyStd(owner, stdPath)) group.push(owner);
	}
	if (group.length == 0 && coreUsers.length == 0) return [];
	group.sort();
	flowStop("hcrCore.programs", fPrograms);
	const kept = new KeptCUse();
	kept.exports = cExports;
	kept.stdPath = stdPath;
	keptCHeader(opts, kept, "runtime/core/system.h", resolveRuntimeDir());
	const baseSources = hcrCoreCSources(opts, preludeCtx != null ? preludeCtx.compileDirectives : "", resolveRuntimeDir());
	if (opts.targetOs != "bare" && opts.targetOs != "solana") {
		for (const entry of compilePlatformRuntime(new HashSet<string>(), "", opts, "", true)) {
			for (const source of hcrCoreCSources(opts, entry, resolveRuntimeDir())) baseSources.push(source);
		}
	}
	while (true) {
		const roots = coreUsers.concat(group);
		const fAlive = flowStart();
		const alive = computeAliveSet(programs, paths, roots[0], false, graph, roots,
			[], [], true, true);
		flowStop("hcrCore.alive", fAlive);
		const fScan = flowStart();
		const next: string[] = [];
		for (const path of paths) {
			if (isUnder(path, stdPath) && aliveSetHasModule(alive, path) && !raiserOnlyStd(path, stdPath)) next.push(path);
		}
		for (const source of baseSources) keptCSource(opts, kept, source);
		for (const path of coreUsers) {
			const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, path);
			if (ctx == null) continue;
			for (const source of hcrCoreCSources(opts, ctx.compileDirectives, dirname(path))) keptCSource(opts, kept, source);
		}
		for (let i = 0; i < next.length; i += 1) {
			for (const name of cExterns.get(next[i]) ?? []) {
				const owner = cExports.get(name);
				if (owner != null && !next.includes(owner) && !raiserOnlyStd(owner, stdPath)) next.push(owner);
				keptCUse(opts, kept, name, false);
			}
			const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, next[i]);
			if (ctx != null) {
				for (const source of hcrCoreCSources(opts, ctx.compileDirectives, dirname(next[i]))) keptCSource(opts, kept, source);
			}
			for (const owner of kept.owners) {
				if (!next.includes(owner)) next.push(owner);
			}
		}
		for (const owner of kept.owners) {
			if (!next.includes(owner)) next.push(owner);
		}
		next.sort();
		flowStop("hcrCore.cScan", fScan);
		if (next.join("\n") == group.join("\n")) break;
		group = next;
	}
	session.hcrCoreModules = group;
	return group;
}

function hcrRootFunctions(registry: ExportRegistry, modulePaths: string[], cc: CheckerContext): Symbol[] {
	const roots: Symbol[] = [];
	for (const modPath of modulePaths) {
		const moduleExports = findModuleExports(registry, modPath);
		if (moduleExports == null) continue;
		for (const info of moduleExports.symbols) {
			if (info.sym.modulePath != modPath || info.sym.symbolKind != SymbolKind.Function) continue;
			roots.push(info.sym);
		}
	}
	const uninitialized = declaredCompilerProc(cc, "msModuleBindingUninitialized");
	if (uninitialized != null) roots.push(uninitialized);
	return roots;
}

function refuseCoreCallsIntoImageOps(opts: CliOptions, unit: ProcessedModule, imagePaths: string[], aliveSet: Readonly<AliveSet>): void {
	for (const stmt of (unit.program.data as ProgramData).programStmts) {
		const op = stmt.kind == NodeKind.FunctionDecl ? stmt.resolvedSym : null;
		if (op == null) continue;
		const users = aliveSet.foreignOps.readonlyGet(op);
		if (users == null) continue;
		for (const user of users) {
			if (imagePaths.includes(user)) continue;
			printError(opts, `internal: HCR core module '${user}' calls '${op.name}', which module '${unit.modPath}' generates in its reloadable image`);
			throw new Error(BUILD_STOPPED);
		}
	}
}

function refuseCoreUsesOfImages(opts: CliOptions, graph: ModuleGraph, modules: HcrIndirectModule[], processed: ProcessedModule[], imagePaths: string[], owners: HashMap<string, string>, aliveSet: Readonly<AliveSet>, session: BuildSession, sharedKey: string): void {
	let refused = false;
	for (const unit of processed) {
		if (imagePaths.includes(unit.modPath) || !aliveSetHasModule(aliveSet, unit.modPath)) continue;
		const held = session.keep ? session.coreUseMemos.get(unit.modPath) : null;
		if (held != null && held.program == unit.program && held.key == sharedKey) continue;
		let usesImage = false;
		for (const use of coreUsesOfImages(unit.program, unit.modPath, modules, owners, aliveSet)) {
			const mod = findModule(graph, unit.modPath);
			renderModuleError(opts, unit.modPath, mod != null ? mod.rawSource : "", {
				message: `'${unit.modPath}' is outside the project, so --hcr builds it into the core image, which starts before every project module and cannot use '${use.name}' of '${use.imagePath}'; move '${unit.modPath}' into the project, or move '${use.name}' out of it`,
				line: use.line, column: use.column, severity: ErrorSeverity.Error,
			});
			refused = true;
			usesImage = true;
		}
		if (session.keep && !usesImage) session.coreUseMemos.set(unit.modPath, { program: unit.program, key: sharedKey });
	}
	if (refused) throw new Error(BUILD_STOPPED);
}

function bindHcrUnits(opts: CliOptions, graph: ModuleGraph, modules: HcrIndirectModule[], processed: ProcessedModule[], aliveSet: Readonly<AliveSet>, facts: CEmissionFacts, counted: boolean, storage: HcrStorageTable, session: BuildSession, aliveKey: string): void {
	const imagePaths: string[] = [];
	for (const module of modules) {
		imagePaths.push(module.modulePath);
		facts.hcrModules.set(module.modulePath, module.moduleId);
	}
	for (const info of facts.typeInfoOrder) {
		for (const module of modules) {
			if (info.kind == TypeInfoKind.Object && info.owner == module.modulePath && !module.typeInfos.includes(info.cName)) module.typeInfos.push(info.cName);
		}
	}
	for (const module of modules) {
		for (const name of module.typeInfos) {
			const claimed = facts.hcrTypeInfoOwners.readonlyGet(name);
			if (claimed != null && claimed != module.moduleId) {
				printError(opts, `internal: HCR TypeInfo '${name}' is owned by both '${claimed}' and '${module.moduleId}'`);
				throw new Error(BUILD_STOPPED);
			}
			facts.hcrTypeInfoOwners.set(name, module.moduleId);
		}
	}
	for (let i = 0; i < modules.length; i += 1) modules[i].typeCounts = hcrTypeCounts(modules[i], modules, facts, counted);
	const owners = new HashMap<string, string>();
	for (const module of modules) {
		for (const unit of processed) {
			if (unit.modPath != module.modulePath) continue;
			refuseCoreCallsIntoImageOps(opts, unit, imagePaths, aliveSet);
			for (const fn of hcrFunctions(unit.program, aliveSet, unit.modPath, facts)) {
				if (!owners.has(fn.symbol) || fn.sourcePath == unit.modPath) owners.set(fn.symbol, module.moduleId);
			}
		}
	}
	let sharedKey = "";
	let foreignOps = new HashMap<string, string[]>();
	if (session.keep) {
		const ownerRows: string[] = [];
		for (const [symbol, id] of owners) ownerRows.push(`${symbol}=${id}`);
		ownerRows.sort();
		const moduleRows = modules.map((module: HcrIndirectModule): string => `${module.modulePath}|${module.moduleId}|${module.imports.join(",")}|${module.typeKeys.join(",")}|${module.typeCounts.join(",")}|${module.beforeReload.join(",")}|${module.afterReload.join(",")}`);
		sharedKey = hashContent(`${aliveKey}\n${facts.trace}\n${ownerRows.join("\n")}\n${moduleRows.join("\n")}`);
		foreignOps = hcrForeignOpsByModule(aliveSet);
	}
	refuseCoreUsesOfImages(opts, graph, modules, processed, imagePaths, owners, aliveSet, session, sharedKey);
	for (const module of modules) {
		for (const unit of processed) {
			if (unit.modPath != module.modulePath) continue;
			const key = session.keep ? `${sharedKey}|${(foreignOps.get(module.modulePath) ?? []).join(",")}` : "";
			const held = session.keep ? session.bindMemos.get(unit.modPath) : null;
			if (held != null && held.program == unit.program && held.key == key) {
				module.imports.length = 0;
				for (const id of held.imports) module.imports.push(id);
				module.boundNames.length = 0;
				for (const name of held.boundNames) module.boundNames.push(name);
				unit.program = held.lowered;
				flowTally("hcr.bind.reused", 1);
			} else {
				const source = unit.program;
				unit.program = lowerHcrIndirection(cloneNodeKeepSem(source), module, modules, owners, aliveSet, facts, storage, unit.ctx);
				if (session.keep) session.bindMemos.set(unit.modPath, { program: source, key, lowered: unit.program, imports: module.imports.slice(), boundNames: module.boundNames.slice() });
				flowTally("hcr.bind.lowered", 1);
			}
			for (const name of module.boundNames) facts.hcrBoundNames.add(hcrBoundKey(module.modulePath, name));
		}
	}
}

function hcrIndirectModules(abi: HcrCandidateAbi): Result<HcrIndirectModule[], string> {
	const modules: HcrIndirectModule[] = [];
	for (let i = 0; i < abi.candidate.length; i += 1) {
		const manifest = abi.candidate[i];
		const imports: string[] = [];
		for (const dependency of manifest.dependencies) {
			const target = hcrManifestById(abi.candidate, dependency);
			if (target == null) return Result.err(`HCR module '${manifest.moduleId}' imports '${dependency}', which has no ABI manifest`);
			imports.push(dependency);
		}
		modules.push({
			moduleId: manifest.moduleId,
			modulePath: abi.modulePaths[i],
			typeInfos: [],
			typeKeys: [],
			typeLayouts: [],
			typeCounts: [],
			boundNames: [],
			imports,
			beforeReload: [],
			afterReload: [],
		});
	}
	return Result.ok(modules);
}

function hcrManifestById(manifests: HcrModuleAbi[], moduleId: string): HcrModuleAbi | null {
	for (const manifest of manifests) {
		if (manifest.moduleId == moduleId) return manifest;
	}
	return null;
}
function hcrBundlesMatch(current: HcrModuleAbi[], candidate: HcrModuleAbi[]): boolean {
	if (current.length != candidate.length) return false;
	for (const manifest of candidate) {
		const previous = hcrManifestById(current, manifest.moduleId);
		if (previous == null || hcrAbiFingerprint(previous) != hcrAbiFingerprint(manifest)) return false;
	}
	return true;
}


function hcrPathChanged(paths: string[], path: string): boolean {
	for (const changed of paths) {
		if (changed == path) return true;
	}
	return false;
}

let hcrRestartReason = "";
let hcrBundleLoaded = true;

function publishHcrBuildAbi(opts: CliOptions, state: HcrBuildAbi, changedPaths: string[]): void {
	const decisions: HcrReloadDecision[] = [];
	if (state.hadCurrent && hcrBundleLoaded) {
		for (const current of state.current) {
			if (hcrManifestById(state.candidate, current.moduleId) == null) {
				decisions.push({
					kind: HcrReloadKind.ReloadDependents,
					reason: HcrReloadReason.ModuleRemoved,
					subject: current.moduleId,
				});
			}
		}
		for (let i = 0; i < state.candidate.length; i += 1) {
			const candidate = state.candidate[i];
			const current = hcrManifestById(state.current, candidate.moduleId);
			if (current == null) {
				decisions.push({
					kind: HcrReloadKind.ReloadModule,
					reason: HcrReloadReason.ModuleAdded,
					subject: candidate.moduleId,
				});
			} else if (hcrAbiFingerprint(current) != hcrAbiFingerprint(candidate)) {
				decisions.push(classifyHcrReload(current, candidate));
			} else if (hcrPathChanged(changedPaths, state.modulePaths[i])) {
				decisions.push(classifyHcrReload(current, candidate));
			}
		}
	}

	const encoded = serializeHcrAbiBundle(state.candidate);
	if (!encoded.ok) {
		printError(opts, `cannot serialize HCR ABI bundle: ${encoded.error}`);
		throw new Error(BUILD_STOPPED);
	}
	if (!atomicWriteFile(state.bundlePath, encoded.value)) {
		printError(opts, `cannot publish HCR ABI bundle '${state.bundlePath}'`);
		throw new Error(BUILD_STOPPED);
	}
	for (const decision of decisions) {
		console.log(hcrReloadDiagnostic(decision));
		const kind = decision.kind == HcrReloadKind.RestartRequired ? "restartRequired" : "pending";
		emitEvent(opts, "reload", `,"source":"build","kind":"${kind}","modules":${jsonTexts([decision.subject])},"reason":${jsonText(hcrReloadDiagnostic(decision))}`);
		if (decision.kind == HcrReloadKind.RestartRequired) hcrRestartReason = hcrReloadDiagnostic(decision);
	}
	printDiag(`${green("  Wrote")} ${bold(state.bundlePath)}`);
}

// ===== C Build =====
// Loads module graph, two-pass separate compilation:
//   Pass 1: Collect exported prototypes from all modules
//   Pass 2: Full pipeline + codegen + per-module compile to .o
//   Link all .o files into final binary

export function targetBinarySuffix(targetOs: string, cpuTarget: string, dynLib: boolean): string {
	if (targetOs == "windows") return dynLib ? ".dll" : ".exe";
	if (targetOs == "macos" || targetOs == "darwin" || targetOs == "ios") return dynLib ? ".dylib" : "";
	if (targetOs == "linux" || targetOs == "freebsd" || targetOs == "android") return dynLib ? ".so" : "";
	if (targetOs == "solana") return ".so";
	if (targetOs == "wasm") return ".wasm";
	if (targetOs == "emcc") return ".js";
	if (targetOs == "bare") return cpuTarget == "wasm32" ? ".wasm" : dynLib ? soSuffix() : exeSuffix();
	throw new Error(`internal: no output suffix for target os "${targetOs}"`);
}

// A MinGW link (GCC 8+, clang's MinGW driver) writes an output named without an extension with `.exe` added, even
// for a DLL; give it the target's suffix so the file the build records is the file the linker writes.
export function windowsOutputPath(path: string, targetOs: string, cpuTarget: string, dynLib: boolean): string {
	if (targetOs != "windows" || extname(path) != "") return path;
	return path + targetBinarySuffix(targetOs, cpuTarget, dynLib);
}

test "an extensionless Windows output gets the target's suffix, and every other output keeps its name" {
	assert windowsOutputPath("out/probe", "windows", "", false) == "out/probe.exe";
	assert windowsOutputPath("out/probe", "windows", "", true) == "out/probe.dll";
	assert windowsOutputPath("out/probe.bin", "windows", "", false) == "out/probe.bin";
	assert windowsOutputPath("out/probe", "linux", "", false) == "out/probe";
}

test "a test binary's dotted or dotless shard name resolves to the one file the Windows link writes" {
	const dotless = windowsOutputPath("out/debug/_test_a_1c2d", "windows", "", false);
	assert dotless == "out/debug/_test_a_1c2d.exe";
	assert windowsOutputPath("out/debug/_test_a.test_1c2d_s1of2", "windows", "", false) == "out/debug/_test_a.test_1c2d_s1of2";
}

test "a cross build's output suffix comes from the target os, not the host" {
	assert targetBinarySuffix("linux", "", true) == ".so";
	assert targetBinarySuffix("linux", "", false) == "";
	assert targetBinarySuffix("macos", "", true) == ".dylib";
	assert targetBinarySuffix("ios", "", true) == ".dylib";
	assert targetBinarySuffix("windows", "", true) == ".dll";
	assert targetBinarySuffix("windows", "", false) == ".exe";
	assert targetBinarySuffix("solana", "", false) == ".so";
	assert targetBinarySuffix("wasm", "", false) == ".wasm";
	assert targetBinarySuffix("bare", "wasm32", false) == ".wasm";
	assert targetBinarySuffix("emcc", "", false) == ".js";
}

function watchSession(): BuildSession {
	const session = createBuildSession(true);
	session.check.rebuildsWhenStale = true;
	return session;
}

export function cmdBuildC(entryPath: string, opts: CliOptions): void {
	const session = createBuildSession(false);
	const verify = env.get("MSC_IC_VERIFY") == "1";
	const verifyRoot = `${outDirForMode(opts.mode)}/icverify`;
	const warmDir = `${verifyRoot}/oneshot-warm`;
	if (verify) {
		emptyDir(warmDir);
		icVerifyWarmDir = warmDir;
		opts.diagnostics.verifyDiagnostics = [];
		opts.diagnostics.verifyCollecting = true;
		opts.recoverable = true;
	}
	let status = BuildStatus.Built;
	let stopped = false;
	try {
		status = buildC(entryPath, opts, session);
	} catch (e) {
		if (e.message != BUILD_STOPPED) {
			printError(opts, `internal: the build threw '${e.message}'`);
			exit(1);
		}
		stopped = true;
	}
	icVerifyWarmDir = "";
	opts.diagnostics.verifyCollecting = false;
	opts.recoverable = false;
	if (!stopped && status == BuildStatus.Stale) {
		printError(opts, `internal: a fresh build session reported stale state (${session.staleReason})`);
		exit(1);
	}
	if (verify) verifyOneShot(opts, warmDir, stopped, status, verifyRoot);
	if (stopped) exit(1);
}

function verifyOneShot(opts: CliOptions, warmDir: string, stopped: boolean, status: BuildStatus, verifyRoot: string): void {
	if (!stopped && status == BuildStatus.UpToDate) {
		printError(opts, "incremental verify: the build was up to date, so it emitted nothing to compare with a cold build; rebuild with --force");
		exit(1);
	}
	const problems = verifyAgainstCold(warmDir, opts.diagnostics.verifyDiagnostics, stopped, `${verifyRoot}/oneshot-cold`, `${verifyRoot}/oneshot-cache`, opts.extraArgs.length as int32);
	if (problems.length > 0) {
		for (const problem of problems) printError(opts, `internal: incremental verify: ${problem}`);
		exit(1);
	}
	if (stopped) console.log(`verify: ${opts.diagnostics.verifyDiagnostics.length} diagnostics equal a failed cold build`);
	else console.log(`verify: ${readDir(warmDir).length} C units and ${opts.diagnostics.verifyDiagnostics.length} diagnostics equal a cold build`);
}

function emitDirOf(opts: CliOptions): string {
	const base = outDirForMode(opts.mode);
	return opts.emitSubdir != "" ? `${base}/${opts.emitSubdir}` : base;
}

interface WatchFeed {
	watchers: FsWatch[];
	armed: boolean[];
	prefixes: string[];
	projectRoot: string;
	outputRoot: string;
	batches: FsChanges[];
	batchWatchers: FsWatch[];
	changed: string[];
}

function addFeedWatch(feed: WatchFeed, dir: string, recursive: boolean, prefix: string): string {
	const watcher = watch(dir, recursive);
	if (!watcher.ok) return `--watch cannot watch ${dir}: ${watcher.error.message}`;
	feed.watchers.push(watcher.value);
	feed.armed.push(false);
	feed.prefixes.push(prefix);
	return "";
}

function isBuildOutputDir(feed: WatchFeed, dir: string): boolean {
	return canonicalModulePath(null, dir) == feed.outputRoot;
}

function watchProjectRoot(feed: WatchFeed, root: string, mode: number): string {
	feed.projectRoot = root;
	feed.outputRoot = canonicalModulePath(null, outDirForMode(mode).split("/")[0]);
	const failed = addFeedWatch(feed, root, false, "");
	if (failed != "") return failed;
	for (const entry of readDir(root)) {
		if (!entry.endsWith("/")) continue;
		const name = entry.slice(0, entry.length - 1);
		if (isBuildOutputDir(feed, join(root, name))) continue;
		const sub = addFeedWatch(feed, join(root, name), true, `${name}/`);
		if (sub != "") return sub;
	}
	return "";
}

function watchNewProjectDirs(feed: WatchFeed, changes: FsChanges): void {
	for (const path of changes.paths) {
		if (path.indexOf("/", 0) >= 0 || feed.prefixes.includes(`${path}/`)) continue;
		const dir = join(feed.projectRoot, path);
		if (!isDir(dir) || isBuildOutputDir(feed, dir)) continue;
		const failed = addFeedWatch(feed, dir, true, `${path}/`);
		if (failed != "") sayFlushed(`watch: ${failed}; its sources are not watched`);
	}
}

function pumpFeed(feed: WatchFeed, timeoutMs: int32): void {
	for (let i = 0; i < feed.watchers.length; i += 1) {
		if (feed.armed[i]) continue;
		feed.armed[i] = true;
		const target = feed;
		const watcher = feed.watchers[i];
		nextChanges(watcher).then((changes: FsChanges): void => {
			const slot = target.watchers.indexOf(watcher);
			if (slot < 0) return;
			target.armed[slot] = false;
			if (changes.ended && target.prefixes[slot] != "") {
				target.watchers.splice(slot, 1);
				target.armed.splice(slot, 1);
				target.prefixes.splice(slot, 1);
				return;
			}
			if (watcher.root == target.projectRoot) watchNewProjectDirs(target, changes);
			target.batches.push(changes);
			target.batchWatchers.push(watcher);
		});
	}
	msIoRunOnce(timeoutMs);
}

function isWatchedSource(path: string): boolean {
	const p = path.replaceAll("\\", "/");
	if (p.startsWith("out/") || p.indexOf("/out/", 0) >= 0 || p.startsWith(".hcr/") || p.indexOf("/.hcr/", 0) >= 0) return false;
	return p.endsWith(".ms") || p.endsWith(".cms") || p.endsWith(".h");
}

interface PendingWrites {
	shown: string[];
	open: string[];
	rescan: boolean;
	ended: boolean;
}

function absorbBatches(feed: WatchFeed, pending: PendingWrites): void {
	const queued = feed.batches;
	const watchers = feed.batchWatchers;
	feed.batches = [];
	feed.batchWatchers = [];
	for (let i = 0; i < queued.length; i += 1) {
		const changes = queued[i];
		const slot = feed.watchers.indexOf(watchers[i]);
		const prefix = slot >= 0 ? feed.prefixes[slot] : "";
		if (changes.ended) pending.ended = true;
		if (changes.rescan) pending.rescan = true;
		for (const raw of changes.paths) {
			const path = `${prefix}${raw}`;
			if (!isWatchedSource(path)) continue;
			if (!pending.shown.includes(path)) pending.shown.push(path);
			const full = join(watchers[i].root, raw);
			const at = pending.open.indexOf(full);
			if (changes.closed.includes(raw)) {
				if (at >= 0) pending.open.splice(at, 1);
			} else if (at < 0) {
				pending.open.push(full);
			}
		}
	}
}

function writesSettled(pending: PendingWrites): boolean {
	const stillOpen: string[] = [];
	for (const path of pending.open) {
		if (!writeSettled(path)) stillOpen.push(path);
	}
	pending.open = stillOpen;
	return stillOpen.length == 0;
}

const RESCAN_SETTLE_MS = 60;
const WRITES_QUIET_MS = 20;
const WRITER_WAIT_LIMIT_MS = 500;

function waitForSourceChange(feed: WatchFeed, stopped: () => boolean): boolean {
	while (true) {
		while (feed.batches.length == 0) {
			if (stopped()) return false;
			pumpFeed(feed, 50);
		}
		const pending: PendingWrites = { shown: [], open: [], rescan: false, ended: false };
		absorbBatches(feed, pending);
		if (pending.ended) return false;
		if (!pending.rescan && pending.shown.length == 0) continue;
		console.log(pending.rescan ? "watch: changed (rescan)" : `watch: changed ${pending.shown.join(" ")}`);
		const start = performance.now();
		let lastBatch = start;
		while (true) {
			const now = performance.now();
			const waited = now - start;
			const quiet = !writerCloseObservable && now - lastBatch >= WRITES_QUIET_MS;
			const settled = pending.rescan ? waited >= RESCAN_SETTLE_MS : quiet || writesSettled(pending);
			if (settled) {
				pumpFeed(feed, 0);
				if (feed.batches.length == 0) break;
			} else if (waited >= WRITER_WAIT_LIMIT_MS) {
				console.log(`watch: ${pending.open.join(" ")} still open for writing after ${WRITER_WAIT_LIMIT_MS} ms, building anyway`);
				break;
			} else {
				pumpFeed(feed, pending.rescan ? 20 : 2);
			}
			if (feed.batches.length > 0) lastBatch = performance.now();
			absorbBatches(feed, pending);
			if (pending.ended) return false;
		}
		feed.changed = pending.shown;
		return true;
	}
}

function readReplay(opts: CliOptions, path: string): string[][] {
	const text = readFile(path);
	if (!text.ok) {
		printError(opts, `cannot read --watch-replay file '${path}'`);
		exit(1);
	}
	const steps: string[][] = [];
	for (const raw of text.value.split("\n")) {
		const line = raw.trim();
		if (line == "") continue;
		const parts = line.split(" ").filter((part: string): boolean => part != "");
		if (parts.length % 2 != 0) {
			printError(opts, `--watch-replay line '${line}' must be '<source> <target>', 'env NAME=VALUE' or 'define NAME=VALUE' pairs`);
			exit(1);
		}
		steps.push(parts);
	}
	return steps;
}

function copyForReplay(opts: CliOptions, from: string, to: string): void {
	const text = readFile(from);
	if (!text.ok || !writeFile(to, text.value).ok) {
		printError(opts, `--watch-replay cannot copy '${from}' to '${to}'`);
		exit(1);
	}
}

/** Derives the command's options again from argv and the project's build.ms, as a cold build of the same files does. */
export type WatchOptions = () => Result<CliOptions, string>;

interface WatchRun {
	entryPath: string;
	opts: CliOptions;
	reload: WatchOptions;
	entryArg: string;
	manifests: string[];
	replayDefines: string[];
	session: BuildSession;
	feed: WatchFeed | null;
	replay: string[][];
	step: int32;
	changed: string[];
	verify: boolean;
	verifiedDir: string;
}

/** The project root an entry argument selects and the text of every build.ms the options read, to compare exactly at each build. */
function manifestState(entryArg: string): string[] {
	const root = findProjectRoot(entryArg);
	const paths: string[] = [];
	fileDepRoots(null, root, paths);
	const state: string[] = [root];
	for (const path of paths) {
		state.push(path);
		state.push(exists(path) ? `present\n${try readFile(path) catch ""}` : "absent");
	}
	return state;
}

function sameTexts(a: Readonly<string[]>, b: Readonly<string[]>): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

function watchedRoots(opts: Readonly<CliOptions>, entryPath: string): string[] {
	const root = opts.projectRoot != "" ? opts.projectRoot : dirname(canonicalModulePath(opts.system, entryPath));
	const roots: string[] = [root];
	for (const depRoot of fileDepRoots(opts.system, root).values) {
		if (!isUnder(depRoot, root)) roots.push(depRoot);
	}
	return roots;
}

// A changed build.ms gives the session new options and a cold start, as a changed config file
// rebuilds the program with its new options in the reference's watch loop.
function reloadChangedManifests(run: WatchRun): Result<boolean, string> {
	const now = manifestState(run.entryArg);
	if (sameTexts(now, run.manifests)) return Result.ok(false);
	const opts = try run.reload();
	if (opts.inputFile != run.opts.inputFile) {
		return Result.err(`build.ms now names the entry ${opts.inputFile} in place of ${run.opts.inputFile}; restart the watch to build it`);
	}
	run.manifests = now;
	for (const define of run.replayDefines) applyDefineSwitch(opts.defines, define);
	opts.recoverable = true;
	opts.diagnostics = run.opts.diagnostics;
	run.opts = opts;
	run.session = watchSession();
	const feed = run.feed;
	if (feed != null) {
		for (const dir of watchedRoots(opts, run.entryPath)) {
			let watched = false;
			for (const watcher of feed.watchers) if (watcher.root == dir) watched = true;
			if (watched) continue;
			const failed = addFeedWatch(feed, dir, true, "");
			console.log(failed != "" ? `watch: ${failed}; its sources are not watched` : `watch: watching ${dir}`);
		}
	}
	console.log("watch: rebuilding from scratch: build.ms changed");
	return Result.ok(true);
}

function openWatch(entryPath: string, opts: CliOptions, reload: WatchOptions, entryArg: string): WatchRun {
	if (!opts.isHcr) {
		printError(opts, `--watch needs --hcr: warm rebuilds are verified against cold builds only for HCR module images`);
		exit(1);
	}
	const replay: string[][] = opts.watchReplay != "" ? readReplay(opts, opts.watchReplay) : [];
	let feed: WatchFeed | null = null;
	if (opts.watchReplay == "") {
		const roots = watchedRoots(opts, entryPath);
		const root = roots[0];
		const opened: WatchFeed = { watchers: [], armed: [], prefixes: [], projectRoot: "", outputRoot: "", batches: [], batchWatchers: [], changed: [] };
		for (const dir of roots) {
			const failed = dir == root ? watchProjectRoot(opened, dir, opts.mode) : addFeedWatch(opened, dir, true, "");
			if (failed != "") {
				printError(opts, failed);
				exit(1);
			}
			console.log(`watch: watching ${dir}`);
		}
		feed = opened;
	}
	opts.recoverable = true;
	return { entryPath, opts, reload, entryArg, manifests: manifestState(entryArg), replayDefines: [], session: watchSession(), feed, replay, step: 0, changed: [], verify: env.get("MSC_IC_VERIFY") == "1", verifiedDir: "" };
}

function emptyDir(dir: string): void {
	ensureDir(dir);
	for (const name of readDir(dir)) remove(`${dir}/${name}`);
}

function withEnv(name: string, value: string | null): string {
	const prev = env.get(name);
	if (value == null) env.delete(name);
	else env.set(name, value);
	return prev;
}

function restoreEnv(name: string, prev: string): void {
	if (prev == "") env.delete(name);
	else env.set(name, prev);
}

// A module read from its stored unit and then found not to stand cannot be analysed any more, because the process tables hold what its unit replayed. The build runs again in a new process of this compiler with analysed reuse off, as `verifyAgainstCold` runs a cold one, and ends with that run's output and exit code. A kept session has no process to give up and stops by name.
function rebuildWithoutAnalysedReuse(opts: CliOptions, unstood: string[], kept: boolean): void {
	if (kept) throw new Error(`internal: ${unstood[0]} was read from its stored unit and then found not to stand; a kept session cannot rebuild without analysed reuse`);
	console.log(`analysed reuse: ${unstood.length} late misses after their stored unit was applied (${unstood[0]}); rebuilding without analysed reuse`);
	const prev = withEnv("MSC_LOWER_A_REUSE", "0");
	const prevProbe = withEnv("MSC_LOWER_A_PROBE_VERIFY", null);
	runAgainAndExit(opts, "rebuild without analysed reuse");
	restoreEnv("MSC_LOWER_A_REUSE", prev);
	restoreEnv("MSC_LOWER_A_PROBE_VERIFY", prevProbe);
}

function runAgainAndExit(opts: CliOptions, what: string): void {
	const again = execFileResult(compilerExe, argv.slice(1), cwd());
	if (!again.started || !again.pipeOk || again.signal != 0) {
		printError(opts, `the ${what} did not run to an exit (${compilerExe} ${argv.slice(1).join(" ")}):\n${again.output}${again.errorOutput}`);
		exit(1);
	}
	writeStdout(again.output);
	writeStderr(again.errorOutput);
	exit(again.exitCode as number);
}

// The node rows of a stored unit are read when a tree of the unit is decoded, and one that fails then cannot be a miss of that module any more, because the tables of this process hold what the units around it replayed. The build runs again, once, in a new process that reads every node file when it probes the unit: there the bad file is a counted miss of the module, the module is transformed or analysed again and its unit and node file are written again. A kept session cannot start again, and a build that is already reading node rows at plan time has no late miss to answer.
function rebuildWithEagerNodes(opts: CliOptions, modPath: string, why: string, kept: boolean): void {
	if (kept) throw new Error(`internal: the node rows of ${modPath} failed (${why}) when its tree was wanted; a kept session cannot start the build again`);
	if (nodesRestarted() == 1 || env.get("MSC_LOWER_NODES_EAGER") == "1") throw new Error(`internal: the node rows of ${modPath} failed (${why}) in a build that reads node rows at plan time`);
	console.log(`lowered units: the node rows of ${modPath} fail when its tree is wanted (${why}); building again with node rows read at plan time`);
	env.set("MSC_LOWER_NODES_EAGER", "1");
	env.set("MSC_LOWER_NODES_RESTARTED", "1");
	runAgainAndExit(opts, "build again with node rows read at plan time");
}

function verifyAgainstCold(warmDir: string, warmDiagnostics: string[], warmFailed: boolean, coldDir: string, cacheDir: string, extraArgCount: int32): string[] {
	emptyDir(coldDir);
	const coldDiagnosticsFile = `${coldDir}.diagnostics`;
	if (exists(coldDiagnosticsFile)) remove(coldDiagnosticsFile);
	const args: string[] = ["build", "--emit=c"];
	for (let i = 2; i < argv.length - extraArgCount; i += 1) {
		const arg = argv[i];
		if (arg == "--") break;
		if (arg == "--emit=c" || arg.startsWith("--watch") || arg.startsWith("--events")) continue;
		args.push(arg);
	}
	const prevVerify = withEnv("MSC_IC_VERIFY", null);
	const prevFlows = withEnv("MSC_FLOWS", null);
	const prevDump = withEnv("MSC_IC_VERIFY_DUMP", coldDir);
	const prevCache = withEnv("MSC_CACHE_DIR", cacheDir);
	const prevGlobal = withEnv("MSC_NO_GLOBAL_CACHE", "1");
	const prevDiagnostics = withEnv("MSC_IC_VERIFY_DIAGNOSTICS", coldDiagnosticsFile);
	const cold = execFileResult(compilerExe, args, cwd());
	restoreEnv("MSC_IC_VERIFY_DIAGNOSTICS", prevDiagnostics);
	restoreEnv("MSC_IC_VERIFY", prevVerify);
	restoreEnv("MSC_FLOWS", prevFlows);
	restoreEnv("MSC_IC_VERIFY_DUMP", prevDump);
	restoreEnv("MSC_CACHE_DIR", prevCache);
	restoreEnv("MSC_NO_GLOBAL_CACHE", prevGlobal);
	if (!cold.started || !cold.pipeOk || cold.signal != 0) {
		return [`a cold build of the same sources did not run to an exit (${compilerExe} ${args.join(" ")}):\n${cold.output}${cold.errorOutput}`];
	}
	if (!warmFailed && cold.exitCode != 0) {
		return [`the warm build succeeded and a cold build of the same sources failed (${compilerExe} ${args.join(" ")}):\n${cold.output}${cold.errorOutput}`];
	}
	if (warmFailed && cold.exitCode == 0) return [`the warm build failed and a cold build of the same sources succeeded (${compilerExe} ${args.join(" ")})`];
	const coldText = try readFile(coldDiagnosticsFile) catch "";
	const coldDiagnostics = coldText == "" ? [] as string[] : coldText.slice(0, coldText.length - 1).split("\n");
	const problems: string[] = [];
	if (warmDiagnostics.join("\n") != coldDiagnostics.join("\n")) {
		problems.push(`diagnostics differ from a cold build at entry ${firstDifferentLine(warmDiagnostics.join("\n"), coldDiagnostics.join("\n"))}:\nwarm:\n${warmDiagnostics.join("\n")}\ncold:\n${coldDiagnostics.join("\n")}`);
	}
	if (warmFailed) return problems;
	const warmUnits = readDir(warmDir).sort();
	const coldUnits = readDir(coldDir).sort();
	if (coldUnits.length == 0) problems.push(`a cold build wrote no C unit to ${coldDir}, so nothing was compared`);
	for (const unit of warmUnits) {
		if (!coldUnits.includes(unit)) problems.push(`${unit} was emitted warm and not by a cold build`);
	}
	for (const unit of coldUnits) {
		if (!warmUnits.includes(unit)) {
			problems.push(`${unit} was emitted by a cold build and not warm`);
			continue;
		}
		const warm = try readFile(`${warmDir}/${unit}`) catch "";
		const cold = try readFile(`${coldDir}/${unit}`) catch "";
		if (warm != cold) problems.push(`${unit} differs from a cold build at line ${firstDifferentLine(warm, cold)} (diff ${warmDir}/${unit} ${coldDir}/${unit})`);
	}
	return problems;
}

function firstDifferentLine(a: string, b: string): int32 {
	const left = a.split("\n");
	const right = b.split("\n");
	for (let i = 0; i < left.length && i < right.length; i += 1) {
		if (left[i] != right[i]) return i + 1;
	}
	return Math.min(left.length, right.length) + 1;
}

function watchBuild(run: WatchRun): boolean {
	const reloaded: Result<boolean, string> = run.step > 0 ? reloadChangedManifests(run) : Result.ok(false);
	const opts = run.opts;
	if (opts.emitC) opts.emitSubdir = `watch${run.step}`;
	const t0 = performance.now();
	const verifyRoot = `${outDirForMode(opts.mode)}/icverify`;
	const warmDir = `${verifyRoot}/warm${run.step}`;
	if (run.verify) {
		emptyDir(warmDir);
		icVerifyWarmDir = warmDir;
	}
	const sink = opts.diagnostics;
	sink.eventDiagnostics = [];
	sink.verifyDiagnostics = [];
	sink.verifyCollecting = run.verify;
	emitEvent(opts, "build.start", `,"build":${run.step},"changed":${jsonTexts(run.changed)}`);
	let status = BuildStatus.Built;
	let stopped = false;
	let internal = "";
	if (!reloaded.ok) {
		printError(opts, reloaded.error);
		stopped = true;
	} else {
		try {
			status = buildC(run.entryPath, opts, run.session);
		} catch (e) {
			if (e.message == BUILD_STOPPED) stopped = true;
			else internal = e.message;
		}
	}
	let label = reloaded.ok && reloaded.value ? "rebuilt" : status == BuildStatus.UpToDate ? "up-to-date" : "built";
	if (!stopped && internal == "" && status == BuildStatus.Stale) {
		console.log(`watch: rebuilding from scratch: ${run.session.staleReason}`);
		run.session = watchSession();
		if (run.verify) emptyDir(warmDir);
		sink.eventDiagnostics = [];
		sink.verifyDiagnostics = [];
		try {
			status = buildC(run.entryPath, opts, run.session);
		} catch (e) {
			if (e.message == BUILD_STOPPED) stopped = true;
			else internal = e.message;
		}
		label = "rebuilt";
	}
	if (stopped) label = "failed";
	icVerifyWarmDir = "";
	sink.verifyCollecting = false;
	if (internal != "") {
		printError(opts, `internal: the build threw '${internal}'`);
		run.session = watchSession();
		label = "failed";
	}
	const diagnostics = sink.eventDiagnostics.slice(0, sink.eventDiagnostics.length);
	if (run.verify && internal == "") {
		const verified = label == "up-to-date" ? run.verifiedDir : warmDir;
		const problems = verifyAgainstCold(verified, sink.verifyDiagnostics, stopped, `${verifyRoot}/cold${run.step}`, `${verifyRoot}/cache${run.step}`, opts.extraArgs.length as int32);
		if (problems.length > 0) {
			for (const problem of problems) {
				console.log(`watch: verify build ${run.step} differs: ${problem.split("\n")[0]}`);
				printError(opts, `internal: incremental verify, build ${run.step}: ${problem}`);
			}
			run.session = watchSession();
			label = "failed";
		} else if (stopped) {
			console.log(`watch: verify build ${run.step}: ${sink.verifyDiagnostics.length} diagnostics equal a failed cold build`);
		} else {
			run.verifiedDir = verified;
			console.log(`watch: verify build ${run.step}: ${readDir(verified).length} C units and ${sink.verifyDiagnostics.length} diagnostics equal a cold build`);
		}
	}
	const session = run.session;
	const elapsed = Math.round(performance.now() - t0);
	console.log(`watch: build ${run.step} ${label} in ${elapsed} ms (checked ${session.check.rechecked.size}/${session.moduleCount}, lowered ${session.loweredCount})`);
	if (label == "failed") emitEvent(opts, "build.failed", `,"build":${run.step},"ms":${elapsed},"diagnostics":[${sink.eventDiagnostics.join(",")}]`);
	else {
		const rechecked: string[] = [];
		for (const path of session.check.rechecked) rechecked.push(path);
		rechecked.sort();
		emitEvent(opts, "build.done", `,"build":${run.step},"ms":${elapsed},"checked":${session.check.rechecked.size},"lowered":${session.loweredCount},"rechecked":${jsonTexts(rechecked)},"diagnostics":[${diagnostics.join(",")}]`);
	}
	run.step = run.step + 1;
	return label != "failed";
}

function watchNext(run: WatchRun, stopped: () => boolean): boolean {
	if (run.feed == null) {
		if (run.step > run.replay.length) return false;
		const pairs = run.replay[run.step - 1];
		run.changed = [];
		for (let i = 0; i < pairs.length; i += 2) {
			if (pairs[i] == "env") {
				const at = pairs[i + 1].indexOf("=");
				if (at <= 0) {
					printError(run.opts, `--watch-replay pair 'env ${pairs[i + 1]}' must be 'env NAME=VALUE'`);
					exit(1);
				}
				env.set(pairs[i + 1].slice(0, at), pairs[i + 1].slice(at + 1, pairs[i + 1].length));
			} else if (pairs[i] == "define") {
				applyDefineSwitch(run.opts.defines, `--define=${pairs[i + 1]}`);
				run.replayDefines.push(`--define=${pairs[i + 1]}`);
			} else {
				copyForReplay(run.opts, pairs[i], pairs[i + 1]);
				run.changed.push(pairs[i + 1]);
			}
		}
		return true;
	}
	const changed = waitForSourceChange(run.feed!, stopped);
	if (changed) run.changed = run.feed!.changed;
	return changed;
}

function openEvents(opts: CliOptions): void {
	opts.diagnostics.eventsPath = opts.eventsPath;
	if (opts.eventsPath != "" && opts.eventsPath != "-" && !writeFile(opts.eventsPath, "").ok) {
		printError(opts, `cannot create the events file '${opts.eventsPath}'`);
		exit(1);
	}
}

export function cmdWatchC(entryPath: string, opts: CliOptions, reload: WatchOptions, entryArg: string): void {
	openEvents(opts);
	const run = openWatch(entryPath, opts, reload, entryArg);
	while (true) {
		watchBuild(run);
		if (run.step == 1) warmHcrSession(run.opts);
		if (!watchNext(run, (): boolean => false)) return;
	}
}

struct HostCtl {
	stop: boolean;
	done: boolean;
	code: int32;
}

function sayFlushed(line: string): void {
	writeStdout(`${line}\n`);
}

const HOST_DRAIN_MS = 50;

function hostStatusCode(status: ExitStatus): int32 {
	return status.signal != 0 ? 128 + status.signal : exitCodeBits(status.code);
}

function finishHost(ctl: Locked<HostCtl>, code: int32): int32 {
	lockedUpdate(ctl, (v: HostCtl): HostCtl => { return { stop: v.stop, done: true, code: code }; });
	return code;
}

// 0 data relayed, 1 stream ended, 2 nothing within the deadline.
function relayHostStream(child: ChildProcess, stream: ChildStream, timeoutMs: int32): int32 {
	const got = child.read(stream, timeoutMs);
	if (!got.ok) {
		if (got.error.kind == ProcessErrorKind.Timeout) return 2;
		sayFlushed(`watch: cannot read the program's output: ${got.error.message}`);
		return 1;
	}
	if (got.value.ended) return 1;
	if (stream == ChildStream.Stdout) writeStdout(got.value.data);
	else writeStderr(got.value.data);
	return 0;
}

interface VerdictTail {
	path: string;
	offset: int32;
	line: int32;
}

function relayVerdict(tail: VerdictTail, text: string, events: string, errorLabel: string): boolean {
	tail.line = tail.line + 1;
	const parsed = parseJson(text);
	if (!parsed.ok) {
		printDiag(`${errorLabel}: internal: ${tail.path} line ${tail.line} is not JSON: ${parsed.error}`);
		return false;
	}
	const kind = asString(getDynamicField(parsed.value, "kind"));
	const reason = asString(getDynamicField(parsed.value, "reason"));
	if (kind == "") {
		printDiag(`${errorLabel}: internal: ${tail.path} line ${tail.line} has no reload kind`);
		return false;
	}
	const modules = jsonToStringArray(getDynamicField(parsed.value, "modules"));
	if (!appendEvent(events, "reload", `,"source":"runtime","kind":${jsonText(kind)},"modules":${jsonTexts(modules)},"reason":${jsonText(reason)}`)) {
		printDiag(`${errorLabel}: cannot write the event to '${events}'`);
		return false;
	}
	if (kind == "restartRequired") sayFlushed(`watch: ${reason}; press R to restart`);
	return true;
}

function tailVerdicts(tail: VerdictTail, events: string, errorLabel: string): boolean {
	const read = readFile(tail.path);
	if (!read.ok) return true;
	const all = read.value;
	let start = tail.offset;
	for (let i = start; i < all.byteLength; i += 1) {
		if (all.byteAt(i) != 10) continue;
		if (!relayVerdict(tail, all.byteSlice(start, i), events, errorLabel)) return false;
		start = i + 1;
	}
	tail.offset = start;
	return true;
}

function runHost(host: string, dir: string, stem: string, ctl: Locked<HostCtl>, errorLabel: string): int32 {
	const started = spawnChild(host, [dir, stem]);
	if (!started.ok) {
		printDiag(`${errorLabel}: cannot start the HCR host ${host}: ${started.error.message}`);
		return finishHost(ctl, 1);
	}
	const child = started.value;
	let code: int32 = 1;
	while (true) {
		if (lockedRead(ctl, (v: HostCtl): boolean => v.stop)) {
			const killed = child.kill();
			if (killed.ok) code = hostStatusCode(killed.value);
			break;
		}
		const waited = child.wait(20);
		relayHostStream(child, ChildStream.Stdout, 0);
		relayHostStream(child, ChildStream.Stderr, 0);
		if (waited.ok) {
			code = hostStatusCode(waited.value);
			while (relayHostStream(child, ChildStream.Stdout, HOST_DRAIN_MS) == 0) {}
			while (relayHostStream(child, ChildStream.Stderr, HOST_DRAIN_MS) == 0) {}
			break;
		}
		if (waited.error.kind != ProcessErrorKind.Timeout) {
			printDiag(`${errorLabel}: waiting for the HCR host failed: ${waited.error.message}`);
			child.kill();
			break;
		}
	}
	child.close();
	return finishHost(ctl, code);
}

function buildHcrHost(opts: CliOptions, dir: string): string {
	const source = `${resolveRuntimeDir()}/std/hcr/host.cms`;
	const host = `${dir}/host${exeSuffix()}`;
	const built = execFileCapture(compilerExe, ["build", source, `--output=${host}`]);
	if (!built.ok) {
		printError(opts, `cannot build the HCR host from ${source}`);
		printDiag(built.error.errorOutput != "" ? built.error.errorOutput : built.error.message);
		exit(1);
	}
	return host;
}

function hcrHostMissesEngine(graph: ModuleGraph, stdPath: string): boolean {
	return findModule(graph, canonicalModulePath(graph.system, `${stdPath}/hcr/engine.cms`)) == null;
}

export function cmdRunHcr(entryPath: string, opts: CliOptions, reload: WatchOptions, entryArg: string): void {
	if (opts.watchReplay != "") {
		printError(opts, `msc run --hcr watches the sources itself; --watch-replay belongs to msc build`);
		exit(1);
	}
	const dir = "out/hcr";
	const stem = replaceExt(basename(entryPath), "");
	ensureDir(dir);
	opts.outputPath = `${dir}/${stem}${soSuffix()}`;
	opts.hcrHost = true;
	const host = buildHcrHost(opts, dir);
	openEvents(opts);
	const events = opts.eventsPath;
	const hcrReload = (): Result<CliOptions, string> => {
		const next = try reload();
		next.outputPath = opts.outputPath;
		next.hcrHost = true;
		return Result.ok(next);
	};
	const run = openWatch(entryPath, opts, hcrReload, entryArg);
	hcrBundleLoaded = false;
	while (!watchBuild(run)) {
		if (!watchNext(run, (): boolean => false)) {
			emitEvent(opts, "exit", `,"code":1`);
			exit(1);
		}
	}
	stdinDisableBuffering();
	const ctl: Locked<HostCtl> = new Locked({ stop: false, done: false, code: 0 });
	const errorLabel = error("error");
	const hostLabel = error("error");
	const tail: VerdictTail = { path: `${dir}/${stem}.reload.jsonl`, offset: 0, line: 0 };
	remove(tail.path);
	let running = spawn((): int32 => runHost(host, dir, stem, ctl, hostLabel));
	hcrBundleLoaded = true;
	warmHcrSession(run.opts);
	const keys: string[] = [""];
	const relayFailed = [false];
	const idle = (): boolean => {
		if (!tailVerdicts(tail, events, errorLabel)) {
			relayFailed[0] = true;
			return true;
		}
		if (lockedRead(ctl, (v: HostCtl): boolean => v.done)) return true;
		if (!stdinHasData()) return false;
		const key = readLine().trim();
		if (key == "R" || key == "r" || key == "q") {
			keys[0] = key;
			return true;
		}
		if (key != "") sayFlushed(`watch: unknown key '${key}': R restarts the program, r rebuilds, q quits`);
		return false;
	};
	const rebuild = (): void => {
		if (!tailVerdicts(tail, events, errorLabel)) relayFailed[0] = true;
		watchBuild(run);
		if (hcrRestartReason != "") sayFlushed(`watch: ${hcrRestartReason}; press R to restart`);
		hcrRestartReason = "";
	};
	while (true) {
		keys[0] = "";
		if (watchNext(run, idle)) {
			rebuild();
			continue;
		}
		if (relayFailed[0]) {
			lockedUpdate(ctl, (v: HostCtl): HostCtl => { return { stop: true, done: v.done, code: v.code }; });
			break;
		}
		if (lockedRead(ctl, (v: HostCtl): boolean => v.done)) break;
		if (keys[0] == "r") {
			rebuild();
			sayFlushed("watch: rebuilt on key r");
		} else if (keys[0] == "R") {
			lockedUpdate(ctl, (v: HostCtl): HostCtl => { return { stop: true, done: v.done, code: v.code }; });
			await running;
			if (!tailVerdicts(tail, events, errorLabel)) relayFailed[0] = true;
			sayFlushed("watch: restarting the program on the last build");
			lockedUpdate(ctl, (v: HostCtl): HostCtl => { return { stop: false, done: false, code: 0 }; });
			remove(tail.path);
			tail.offset = 0;
			tail.line = 0;
			running = spawn((): int32 => runHost(host, dir, stem, ctl, hostLabel));
		} else {
			if (keys[0] == "q") sayFlushed("watch: quit");
			lockedUpdate(ctl, (v: HostCtl): HostCtl => { return { stop: true, done: v.done, code: v.code }; });
			break;
		}
	}
	const hostCode = await running;
	const code: int32 = tailVerdicts(tail, events, errorLabel) && !relayFailed[0] ? hostCode : 1;
	emitEvent(opts, "exit", `,"code":${code}`);
	exit(code);
}

function frontendIdentity(entryPath: string, opts: CliOptions, config: ResolverConfig): string {
	const aliases: string[] = [];
	for (let i = 0; i < config.aliasKeys.length; i += 1) aliases.push(`${config.aliasKeys[i]}=${config.aliasValues[i]}`);
	return ` entry=${entryPath} app=${opts.appMode} strictNil=${opts.strictNullChecks} vmIterations=${opts.vmIterations}`
		+ ` std=${config.stdPath} ext=${config.extensions.join(",")} search=${config.searchPaths.join(",")} alias=${aliases.join(",")}`;
}

export function buildC(entryPath: string, opts: CliOptions, session: BuildSession): BuildStatus {
	const fTotal = flowStart();
	const status = buildCPhases(entryPath, opts, session);
	flowStop("total", fTotal);
	flowsWrite();
	return status;
}

function nativeCtxDirty(nc: TransformContext): string {
	if (nc.pendingTupleOps.length > 0) return "pending tuple operations";
	if (nc.pendingUnionEqs.length > 0) return "pending union comparisons";
	if (nc.liftCounter != 0 || nc.instanceLiftCounters.size > 0 || nc.liftedEnvNames.length > 0) return "lifted environments";
	if (nc.actorImpls.size > 0) return "actor handlers";
	if (nc.jsEnumToStrings.length > 0) return "enum text copies";
	if (nc.tdzFlags.size > 0) return "module flags";
	if (nc.frameReach != null) return "frame reach";
	if (nc.factsCollected) return "collected facts";
	return "";
}

function buildCPhases(entryPath: string, opts: CliOptions, session: BuildSession): BuildStatus {
	const fSetup = flowStart();
	enterNameRoot(session, moduleNameProjectRoot(opts.system, entryPath, opts.projectRoot));
	startSessionBuild(session);
	_hcrWarmJobs = [];
	_hcrWarmLinks = [];
	const lastBuilt = session.lastBuilt;
	session.lastBuilt = false;
	entryPath = canonicalModulePath(opts.system, entryPath);
	emitOnlyMode = opts.emitC;
	icVerifyDump = icVerifyWarmDir != "" ? icVerifyWarmDir : env.get("MSC_IC_VERIFY_DUMP");
	opts.diagnostics.verifyFile = session.keep ? "" : env.get("MSC_IC_VERIFY_DIAGNOSTICS");
	initCache(opts, trimRootList(opts));
	observeCompileTime(session.check.routines, compileTimeObserver(opts.cacheState));
	resetCompiledOFiles();
	_directiveMemos = session.keep && opts.isHcr ? session.directiveMemos : null;
	registerCoreParsers();
	flowStop("phase.setup", fSetup);
	const t0 = performance.now();
	const fGraph = flowStart();
	// Before ANY phase reads it: freestanding targets imply --mm=manual, and the
	// checker needs the resolved mode (freestanding async gate) — applyGcMode
	// below runs too late for that, it only re-stamps the prelude context.
	resolveTargetGcMode(opts);
	resolveCC(opts, stampMemoRoot());
	resolveSanitizerCC(opts);
	setToolchainHeaderRoot(toolchainHeaderRoot(opts.ccCompiler, opts.ccBinary));
	resolveLto(opts);
	useDriverPlans(session.keep && opts.isHcr);
	const config = buildResolverConfig(Target.C, opts);
	setGraphCheckTiming(opts.showTime);
	setGraphLoadTiming(opts.showTime);
	// Solana: resolve the SBF toolchain, force release mode. The gc force lives
	// in resolveTargetGcMode (it has to happen before the check pass).
	// Both halves come from Anza's platform-tools bundle - a stock LLVM will not
	// do, so the diagnostic points at the bundle rather than at a package manager.
	if (opts.targetOs == "solana" && opts.mode == 0) opts.mode = 1;
	if (opts.targetOs == "solana" && !opts.emitC) {
		if (opts.ccBinary == "") {
			const sbfClang = resolveBpfClang(opts);
			if (sbfClang == "") {
				printError(opts, `--os=solana requires a clang with the ${bold("sbf")} target registered`);
				console.log(`  System clang carries ${bold("bpf")}/${bold("bpfel")} (Linux kernel BPF) — a different ABI, not this.`);
				console.log(`  Install Anza platform-tools (${bold("cargo build-sbf")} fetches it to ~/.cache/solana),`);
				console.log(`  or point at one: ${bold("MSC_SBF_CLANG=/path/to/platform-tools/llvm/bin/clang")}`);
				throw new Error(BUILD_STOPPED);
			}
			opts.ccBinary = sbfClang;
		}
		if (resolveSbfLinker(opts) == "") {
			printError(opts, `--os=solana requires ${bold("ld.lld")} beside the SBF clang`);
			console.log(`  Expected it in the same platform-tools ${bold("llvm/bin")} directory.`);
			throw new Error(BUILD_STOPPED);
		}
		if (resolveSbfObjcopy(opts) == "") {
			printError(opts, `--os=solana requires ${bold("llvm-objcopy")} beside the SBF clang`);
			console.log(`  Expected it in the same platform-tools ${bold("llvm/bin")} directory.`);
			throw new Error(BUILD_STOPPED);
		}
	}

	// WASM: force release mode
	if (opts.targetOs == "wasm") {
		if (opts.mode == 0) opts.mode = 1;  // Release (smaller .wasm)
	}

	// Emscripten (browser WASM): use emcc, 32-bit pointers
	if (opts.targetOs == "emcc") {
		if (opts.mode == 0) opts.mode = 1;  // Release (smaller .wasm)
		opts.ccBinary = "emcc";  // emcc for compile + link
	}

	// Compute output binary path early for change detection
	let outBinary = opts.outputPath;
	if (outBinary == "") {
		const outDir = outDirForMode(opts.mode);
		ensureDir(outDir);
		const dynLib = opts.isHcr || opts.appMode == "lib";
		let suffix = targetBinarySuffix(opts.targetOs, opts.cpuTarget, dynLib);
		if (opts.appMode == "staticlib" && opts.targetOs != "solana" && opts.targetOs != "wasm" && opts.targetOs != "emcc") suffix = ".a";
		outBinary = outDir + "/" + replaceExt(basename(entryPath), "") + suffix;
	} else if (opts.appMode != "staticlib") {
		outBinary = windowsOutputPath(outBinary, opts.targetOs, opts.cpuTarget, opts.isHcr || opts.appMode == "lib");
	}
	outBinary = normalize(outBinary);

	const allFlags0 = cliCompileFlags(opts);
	const unitBuild = unitBuildMode(session.keep, opts.isHcr);
	const buildIdentityFlags = cliLinkFlags(allFlags0, opts) + defineIdentity(opts.defines) + modulePassIdentity() + frontendIdentity(entryPath, opts, config) + namedSourceIdentity(opts) + (unitBuild ? " unitBuild=1" : "");
	const recordDecides = !session.keep && !opts.emitC && !opts.checkFull && !opts.isHcr && !opts.hcrHost && !opts.genDeps;
	if (recordDecides && projectRecordCurrent(opts.cacheState, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags)) {
		printDiag(success("Up to date") + " " + bold(outBinary));
		if (opts.depFile != "") writeProjectDepFile(opts.cacheState, opts.depFile, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags);
		session.lastBuilt = true;
		return BuildStatus.UpToDate;
	}
	requirePreparedToolchain(opts);
	flowStop("graph.setup", fGraph);
	const fReset = flowStart();

// Before the graph check: enum toString ops register during checking, and this resets the op tables.
resetLiftedOps();
	// A kept session's registry outlives the build, and each C build takes declarations over afresh.
	if (session.check.db != null) session.check.db!.dispatchRegistry.takenOver = new HashMap<Symbol, Node>();
	setEmitEverywhere(loweredUnitsMode() == "rw");
	flowStop("graph.reset", fReset);
	const checkedGraph = loadAndCheckGraph(entryPath, config, opts, session.check, opts.targetInfo, gcModeOf(opts.gcMode));
	const graph = checkedGraph.graph;
	const fHcr = flowStart();
	if (session.check.preludeStale != "") {
		session.staleReason = `${session.check.preludeStale} of the prelude changed`;
		return BuildStatus.Stale;
	}
	applyGcMode(opts, checkedGraph.preludeCtx);
	session.moduleCount = graph.loadOrder.length as int32;
	if (opts.hcrHost && hcrHostMissesEngine(graph, config.stdPath)) {
		printError(opts, `${basename(entryPath)} never imports std/hcr, so nothing calls reload() and an edit would never reach the running program; import { reload } from "std/hcr" and call reload() once per pass of the main loop`);
		stopBuild(opts);
	}

	const projectDeps: string[] = [];
	for (const path of graph.loadOrder) projectDeps.push(path);
	for (const path of linkInputs(opts)) projectDeps.push(path);
	for (const path of namedSources(opts)) projectDeps.push(path);
	const hcrCore = opts.isHcr ? hcrCoreModules(graph, checkedGraph.preludeCtx, config.stdPath, session, hcrCoreUserModules(graph, entryPath, opts, config.stdPath), opts) : [] as string[];
	flowStop("graph.hcrCore", fHcr);
	const fAbi = flowStart();
	if (opts.verbose && opts.isHcr) {
		for (const path of hcrCore) verboseLog(`hcr-core ${relative(config.stdPath, path)}`);
	}
	const buildFile = opts.projectRoot != "" ? join(opts.projectRoot, "build.ms") : "";
	if (buildFile != "" && exists(buildFile)) projectDeps.push(buildFile);
	let hcrBuildAbi: HcrBuildAbi = null as unknown as HcrBuildAbi;
	if (opts.isHcr && !opts.emitC) {
		const prepared = prepareHcrBuildAbi(graph, checkedGraph.registry, entryPath, outBinary, opts, allFlags0, config.stdPath, hcrCore);
		if (!prepared.ok) {
			printError(opts, `${prepared.error}`);
			throw new Error(BUILD_STOPPED);
		}
		hcrBuildAbi = prepared.value;
	}
	let hcrModules: HcrIndirectModule[] = [];
	const hcrModulePaths: string[] = [];
	if (opts.isHcr) {
		const abi: Result<HcrCandidateAbi, string> = hcrBuildAbi != null
			? Result.ok({ candidate: hcrBuildAbi.candidate, modulePaths: hcrBuildAbi.modulePaths })
			: buildHcrCandidateAbi(graph, checkedGraph.registry, entryPath, opts, allFlags0, config.stdPath, hcrCore);
		if (!abi.ok) {
			printError(opts, `${abi.error}`);
			throw new Error(BUILD_STOPPED);
		}
		const indirect = hcrIndirectModules(abi.value);
		if (!indirect.ok) {
			printError(opts, `${indirect.error}`);
			throw new Error(BUILD_STOPPED);
		}
		hcrModules = indirect.value;
		for (const path of abi.value.modulePaths) hcrModulePaths.push(path);
	}
	flowStop("graph.hcrAbi", fAbi);
	const fTail = flowStart();
	const boundaryUnits: string[] = [];
	if (unitBuild) for (const mod of graph.modules) boundaryUnits.push(mod.path);
	const writeTables = createWriteSummaries(session.check.db != null ? session.check.db!.routineDecls : createRoutineDecls(), unitBuild ? boundaryUnits : hcrModulePaths, graph.dispatchRegistry);
	const liftTables = createWriteSummaries(createRoutineDecls(), unitBuild ? boundaryUnits : hcrModulePaths, graph.dispatchRegistry);
	liftTables.unloweredWritesAnything = true;
	const projectChanged = session.keep || projectCacheChanged(opts.cacheState, projectDeps, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags);
	const hcrBundleCurrent = hcrBuildAbi == null
		|| (hcrBuildAbi.hadCurrent && hcrBundlesMatch(hcrBuildAbi.current, hcrBuildAbi.candidate));
	// The project cache vouches for the binary only; a request for the C asks for outputs it never recorded.
	const upToDate = !opts.emitC && !opts.checkFull && (session.keep ? lastBuilt && session.check.rechecked.size == 0 && hcrBundleCurrent : !projectChanged && hcrBundleCurrent);
	if (upToDate) {
		printDiag(success("Up to date") + " " + bold(outBinary));
		if (opts.depFile != "") writeProjectDepFile(opts.cacheState, opts.depFile, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags);
		if (opts.genDeps) {
			const depsDir = outDirForMode(opts.mode);
			ensureDir(depsDir);
			writeDepsFile(opts, graph, entryPath, depsDir);
		}
		session.lastBuilt = true;
		return BuildStatus.UpToDate;
	}

	// Phase A: Parse → Check → Mono → Transform → Analyze all modules, store results
	if (opts.showTime) printTiming("graph load+check", t0);
	flowStop("graph.tail", fTail);
	flowStop("phase.graph", fGraph);
	const tA = performance.now();
	const fA = flowStart();
	const processed: ProcessedModule[] = [];
	let transformedPrograms: Node[] = [];
	let transformedPaths: string[] = [];
	const bs = initCBuildState(opts);
	let allFlags = bs.allFlags;
	let coreBaseFlags = bs.allFlags;
	const includePaths = bs.includePaths;
	let oFiles: string[] = [];
	let totalCheckerErrors = 0;
	// FREESTANDING E01 sites, collected pre-transform in A2, reported post-DCE.
	const fsAsyncHits: FsAsyncHit[] = [];
	const fsWritableHits: { modPath: string, source: string, name: string, sym: Symbol | null, line: int32, column: int32, message: string }[] = [];


	// PROFILE: sub-phase timings summed across all modules.
	const a2t: A2Timers = { mono: 0, macro: 0, xform: 0, native: 0, analyze: 0, lower: 0 };

	// Phase A1 — parse + check every module FIRST (no instance drain yet). A generic instance
	// is HOMED in the module that minted it, so it is appended to that module's own program
	// before the module's transform/lower runs, and no module's output depends on its importers.
	const checkedMods: { program: Node, ctx: CheckerContext, modPath: string, source: string }[] = [];
	const programByPath: HashMap<string, Node> = new HashMap<string, Node>();
	const fA1 = flowStart();
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) {
			printError(opts, `internal: module '${modPath}' is in loadOrder but missing from the graph — its code will be skipped`);
			continue;
		}
		// The graph-checker phase (loadAndCheckGraph → checkModuleGraph) already
		// ran the full 3 passes on every module and registered program+ctx
		// (registerModuleProgram/registerModuleCtx). Re-parsing + re-checking here
		// duplicated ~half the build time and re-populated the exact same
		// diagnostics. Reuse the checked pair — reference parity: Nim checks each
		// module exactly once (sem results cached on the module). LSP-only
		// finalization (sgSortRecords, stampJsModulePaths) is skipped on this path.
		const checked = graphCheckedModule(checkedGraph, modPath, mod, opts);
		if (hasErrors(checked.ctx)) {
			totalCheckerErrors = totalCheckerErrors + errorCount(checked.ctx);
		}
		checkedMods.push({ program: checked.program, ctx: checked.ctx, modPath, source: mod.rawSource });
		programByPath.set(modPath, checked.program);
	}
	const uninitialized: Symbol[] = [];
	if (opts.wasmHalf) {
		const lines = readInitThunks(opts);
		for (const cm of checkedMods) {
			if (cm.modPath == entryPath || isWasmGlueModule(graph, cm.modPath) || !isOutsideResolvedStd(cm.ctx, cm.modPath)) continue;
			const applied = applyInitThunks(cm.program, cm.modPath, lines);
			if (!applied.ok) {
				printError(opts, applied.error);
				throw new Error(BUILD_STOPPED);
			}
			for (const sym of applied.value) {
				uninitialized.push(sym);
				graph.wasmHalfUninitialized.add(sym);
			}
		}
	}

	const reloadable: string[] = opts.isHcr ? hcrModulePaths : [];
	const routeOrder: Node[] = [];
	const homes = new HashMap<Node, string>();
	for (const modPath of graph.loadOrder) {
		const created = session.check.instances.get(modPath);
		if (created == null) continue;
		for (const instNode of created) {
			routeOrder.push(instNode);
			if (!opts.isHcr || reloadable.includes(modPath)) homes.set(instNode, modPath);
		}
	}
	retainCheckedInstances(checkedModCtxs(checkedMods));
	const instancesByOwner = routeInstances(graph.dispatchRegistry.instantiation, routeOrder, (path: string): Node | null => programByPath.has(path) ? programByPath.get(path) : null, !session.keep, homes);
	flowStop("a1.route", fA1);

	// Phase A2 — validate → transform every module, then analyze → lower every module, so a callee is lowered before any caller is analyzed (instances now placed).
	for (let i = 0; i < hcrModulePaths.length; i += 1) {
		const path = hcrModulePaths[i];
		const checkedProgram = programByPath.has(path) ? programByPath.get(path) : null;
		const program = session.keep && checkedProgram != null ? programWithInstances(checkedProgram, instancesByOwner.get(path)) : checkedProgram;
		hcrModules[i].typeLayouts = declaredTypeLayouts(program);
		hcrModules[i].typeKeys = hcrTypeLayoutKeys(hcrModules[i].typeLayouts);
		hcrModules[i].beforeReload = hcrReloadHandlers(program, SymbolFlag.BeforeReload);
		hcrModules[i].afterReload = hcrReloadHandlers(program, SymbolFlag.AfterReload);
	}
	const checkedPaths: string[] = [];
	for (const cm of checkedMods) checkedPaths.push(cm.modPath);
	const lowerOrder = coreBeforeImages(checkedPaths, reloadable);
	rankOpModules(checkedPaths, reloadable);
	const lazyPlan = planDynamicModules(graph, entryPath, checkedPaths, config.stdPath);
	const asyncBodies = new HashSet<string>();
	for (const cm of checkedMods) if (lazyPlan.lazy.has(cm.modPath) && hasTopLevelAwait(cm.program)) asyncBodies.add(cm.modPath);
	const ownerFingerprints: HashMap<string, string> = new HashMap<string, string>();
	if (session.keep) {
		if (opts.isHcr) {
			const typesNow = hcrTypeLayouts(session, hcrModules);
			let greenHcrModule = false;
			for (const path of hcrModulePaths) {
				if (!session.check.rechecked.has(path)) greenHcrModule = true;
			}
			if (greenHcrModule) {
				for (const path of hcrModulePaths) {
					const before = session.hcrTypeLayouts.get(path);
					if (before == null || before == typesNow.get(path)) continue;
					session.staleReason = `the type layouts of ${path} changed`;
					return BuildStatus.Stale;
				}
			}
			session.hcrTypeLayouts = typesNow;
		}
		if (session.check.heldChanged != "") {
			session.staleReason = `the types accepted behind an interface or record by ${session.check.heldChanged} changed`;
			return BuildStatus.Stale;
		}
		for (const cm of checkedMods) {
			let fingerprint = instancesFingerprint(session, instancesByOwner.get(cm.modPath));
			if (asyncBodies.has(cm.modPath)) fingerprint = fingerprint + "#asyncBody";
			ownerFingerprints.set(cm.modPath, fingerprint);
			if (session.check.rechecked.has(cm.modPath) || !session.lowerFingerprints.has(cm.modPath)) continue;
			if (session.lowerFingerprints.get(cm.modPath) != fingerprint) {
				session.staleReason = `the generic instances emitted in ${cm.modPath} changed`;
				return BuildStatus.Stale;
			}
		}
	}
	const loweredByPath = new HashMap<string, Node>();
	const staged: { at: int32, job: A2Job, tree: Node }[] = [];
	const unitsMode = loweredUnitsMode();
	if (unitsMode != "" && (session.keep || opts.isHcr)) throw new Error("internal: MSC_LOWER_UNITS does not support --watch or --hcr");
	onNodeSectionMiss((modPath: string, why: string): void => rebuildWithEagerNodes(opts, modPath, why, session.keep || opts.isHcr));
	const aMode = session.keep || opts.isHcr ? "" : loweredAMode();
	recordProducedReads(aMode != "");
	recordSeenReads(loweredAProbeOn());
	const stageAWrites = aMode != "" && unitsMode == "rw";
	let rw: RwState | null = null;
	const rwCaptures = new HashMap<string, RwCapture>();
	const rwLoaded = new HashMap<string, RwVerdict>();
	const earlyProbes = new HashMap<string, AProbe>();
	const deferOn = unitBuild && unitsMode == "rw" && loweredAProbeOn() && loweredAReuseOn() && !session.keep && !opts.isHcr && gcModeOf(opts.gcMode) == GcMode.Drc;
	const rwClosures = new HashMap<string, HashSet<string>>();
	const rwClassByKey = new HashMap<string, Symbol>();
	const rwCtxOf = new HashMap<string, CheckerContext>();
	const rwCtorBound = new HashMap<string, string>();
	const rwNotLoaded = new HashMap<string, string>();
	const capturing = unitsMode == "rw" || stageAWrites;
	const tailMarks = new HashMap<string, int32[]>();
	let rwRegistryAt: int32 = -1;
	const rwOrder: string[] = [];
	const ctxBeforeHead = new HashMap<string, string[]>();
	const ownUnitFp = (cm: { program: Node, ctx: CheckerContext, modPath: string, source: string }): string => {
		const fInst = flowStart();
		const routed = instancesByOwner.get(cm.modPath);
		const inst = routed == null || routed.every(instanceIsKeyable) ? loweredSourceDigest(instancesFingerprint(session, routed)) : "unkeyed";
		flowStop("a.rw.plan.fp.instances", fInst);
		const fSource = flowStart();
		const source = loweredSourceDigest(cm.source);
		flowStop("a.rw.plan.fp.source", fSource);
		const fTree = flowStart();
		const tree = loweredSourceDigest(loweredTreeText(cm.program));
		flowStop("a.rw.plan.fp.tree", fTree);
		return `${source}|${tree}|${inst}|${asyncBodies.has(cm.modPath) ? "a" : "s"}`;
	};
	const unitKeyTextOf = (cm: { program: Node, ctx: CheckerContext, modPath: string, source: string }, closure: HashSet<string>, ifMemo: HashMap<string, string> | null = null, ownFp: string = ""): string => {
		const fps = new HashMap<string, string>();
		const ifs = new HashMap<string, string>();
		const order: string[] = [];
		for (const at of lowerOrder) {
			const other = checkedMods[at];
			order.push(other.modPath);
			if (other.modPath == cm.modPath) fps.set(other.modPath, ownFp != "" ? ownFp : ownUnitFp(other));
			else if (closure.has(other.modPath)) {
				if (ifMemo != null && ifMemo.has(other.modPath)) ifs.set(other.modPath, ifMemo.get(other.modPath)!);
				else {
					const digest = loweredSourceDigest(ifaceDigest(other.ctx));
					if (ifMemo != null) ifMemo.set(other.modPath, digest);
					ifs.set(other.modPath, digest);
				}
			}
		}
		return unitKeyText(cm.modPath, order, fps, ifs, closure);
	};
	const oracleUnitKey = (cm: { program: Node, ctx: CheckerContext, modPath: string, source: string }, closure: HashSet<string>): string => lowerDigest(unitKeyTextOf(cm, closure));
	if (unitsMode == "rw") {
		const fPlan = flowStart();
		rw = rwOpen(loweredUnitsDir(), loweredConfigText(opts), compilerStamp(opts.cacheState));
		recordLowerTurns(true);
		const fps = new HashMap<string, string>();
		const ifs = new HashMap<string, string>();
		const order: string[] = [];
		for (const at of lowerOrder) {
			const cm = checkedMods[at];
			fps.set(cm.modPath, ownUnitFp(cm));
			const fIface = flowStart();
			ifs.set(cm.modPath, loweredSourceDigest(ifaceDigest(cm.ctx)));
			flowStop("a.rw.plan.iface", fIface);
			const fClosure = flowStart();
			rwClosures.set(cm.modPath, importClosure(graph, cm.modPath));
			flowStop("a.rw.plan.closure", fClosure);
			order.push(cm.modPath);
		}
		const fKeys = flowStart();
		rwPlan(rw, order, fps, ifs, rwClosures);
		flowStop("a.rw.plan.keys", fKeys);
		for (const path of order) rwOrder.push(path);
		for (const cm of checkedMods) {
			const fHome = flowStart();
			homeCheckedModule(rw.reg, cm.modPath, cm.program);
			flowStop("a.rw.plan.home", fHome);
			rwCtxOf.set(cm.modPath, cm.ctx);
			const fCtor = flowStart();
			rwCtorBound.set(cm.modPath, ctorBoundText(cm.program));
			flowStop("a.rw.plan.ctorBound", fCtor);
		}
		const fOps = flowStart();
		const checkerOps = opCanonRows();
		const homedOps: Symbol[] = [];
		for (const sym of checkerOps.syms) if (rwCtxOf.has(sym.modulePath)) homedOps.push(sym);
		homeCheckerOps(rw.reg, homedOps);
		flowStop("a.rw.plan.ops", fOps);
		flowStop("a.rw.plan", fPlan);
	}
	const freshHomes = aMode == "check" && stageAWrites ? new LoweredHomes() : null;
	const overridesNow = (key: string): string | null => {
		const version = dispatchRegistryVersion(graph.dispatchRegistry);
		if (version != rwRegistryAt) {
			rwRegistryAt = version;
			rwClassByKey.clear();
			for (const e of graph.dispatchRegistry.entries) rwClassByKey.set(lowerSymKey(e.classSym), e.classSym);
		}
		const dot = key.lastIndexOf(".");
		const cls = rwClassByKey.get(key.substring(0, dot));
		if (cls == null) return null;
		const keys: string[] = [];
		for (const o of dispatchOverridesFor(graph.dispatchRegistry, cls, key.substring(dot + 1))) keys.push(lowerSymKey(o.sym));
		keys.sort();
		return keys.join(",");
	};
	let rwRegistryStart: int32 = -1;
	if (rw != null) {
		const fProbe = flowStart();
		const raws = new HashMap<string, string>();
		for (const cm of checkedMods) raws.set(cm.modPath, cm.source);
		const verdicts = new HashMap<string, string>();
		for (const cm of checkedMods) moduleConstVerdicts({ path: cm.modPath, program: cm.program, ctx: cm.ctx }, verdicts);
		for (const cm of checkedMods) for (const sym of moduleScopeSymbols(cm.ctx.table)) {
			if (sym.symbolKind != SymbolKind.Variable || sym.modulePath != cm.modPath) continue;
			const key = lowerSymKey(sym);
			if (!verdicts.has(key)) verdicts.set(key, isFlaggedImmutableModuleConst(sym) ? "1" : "0");
		}
		rwProbeAll(rw, rwOrder, raws, asyncBodies, rwClosures, overridesNow, rwCtorBound, verdicts, deferOn);
		rwRegistryStart = dispatchRegistryVersion(graph.dispatchRegistry);
		flowStop("a.rw.probe", fProbe);
	}
	const closures = new HashMap<string, HashSet<string>>();
	const opClosureOf = (path: string): HashSet<string> => {
		const held = closures.get(path) ?? (rwClosures.get(path) ?? null);
		if (held != null) return held;
		const made = importClosure(graph, path);
		closures.set(path, made);
		return made;
	};
	const runTail = (st: { at: int32, job: A2Job, tree: Node }): void => {
		const tailCm = checkedMods[st.at];
		const tailPath = tailCm.modPath;
		const loadedUnit = rwLoaded.get(tailPath);
		if (loadedUnit != null) {
			const pub = loadedUnit.pub!;
			stageTApply(loadedUnit.open!);
			const top = loadedUnit.open!.deferred ? deferredTopSymbols(loadedUnit.open!) : null;
			if (top == null && pub.tree == null) pub.tree = loadedUnit.open!.root!;
			if (top == null) registerModuleProgram(graph.dispatchRegistry.instantiation, tailPath, pub.tree);
			enterModuleOps(tailPath, st.job.opView);
			replayOps(pub.pub.ops.slice(pub.pub.headOps, pub.pub.ops.length));
			replaySeededNames(tailPath, pub.pub.seededNames);
			leaveModuleOps();
			const unminted = replayMints(pub.pub.mints.slice(pub.pub.mintsHead, pub.pub.mints.length), (path: string): CheckerContext | null => rwCtxOf.get(path) ?? null);
			if (unminted != "") throw new Error(`internal: lowered unit of ${tailPath} counts items of ${unminted}, which this build has no context for`);
			replayDuVariants(pub.pub.duVariants.slice(pub.pub.duHead, pub.pub.duVariants.length));
			replayHeldNotes(pub.pub.heldNotes.slice(pub.pub.heldHead, pub.pub.heldNotes.length));
			prewarmRoutineFlagTexts(pub.pub.flagTexts.slice(pub.pub.textsHead, pub.pub.flagTexts.length));
			applyLoweredCtxTexts(tailCm.ctx, pub.pub.ctxTexts);
			const nativeCtx = createTransformContextWithChecker(tailCm.ctx);
			nativeCtx.rangeChecks = opts.mode != MODE_DANGER;
			nativeCtx.fatalRecoverable = opts.isHcr;
			nativeCtx.boundChecks = opts.mode != MODE_DANGER;
			nativeCtx.objChecks = opts.mode != MODE_DANGER;
			nativeCtx.tempCounter = pub.pub.tempCounter;
			st.job.nativeCtx = nativeCtx;
			st.job.transformOps = pub.pub.ops;
			tailMarks.set(tailPath, tailMarksOf(pub.pub, nativeCtx.tempCounter as int32));
			if (top != null) {
				st.tree = treeNotDecoded;
				noteUnitDeclSymbols(liftTables, tailPath, top[0], top[1]);
				return;
			}
			st.tree = pub.tree;
			noteUnitDecls(liftTables, tailPath, st.tree);
			return;
		}
		const tailCap = rwCaptures.get(tailPath);
		const fTailCap = flowStart();
		if (tailCap != null) {
			tailCap.census = loweredCensus(graph.dispatchRegistry);
			tailCap.duMark = duVariantMark();
			tailCap.textMark = routineFlagTextMark();
		}
		if (tailCap != null) mintJournalOpen();
		flowStop("a.rw.capture", fTailCap);
		st.tree = transformTailA2(tailCm.ctx, st.job);
		const fTailDecls = flowStart();
		noteUnitDecls(liftTables, tailPath, st.tree);
		flowStop("a.unitDecls", fTailDecls);
		if (tailCap != null) {
			const fTailPub = flowStart();
			for (const row of mintJournalTake()) tailCap.pub.mints.push(row);
			const moved = tailCap.moved;
			for (const m of loweredCensusTables(tailCap.census, loweredCensus(graph.dispatchRegistry), true)) if (!moved.includes(m)) moved.push(m);
			for (const t of duVariantsFrom(tailCap.duMark)) tailCap.pub.duVariants.push(t);
			for (const n of heldNotesFrom(tailCap.census[0])) tailCap.pub.heldNotes.push(n);
			for (const k of routineFlagTextKeysFrom(tailCap.textMark)) tailCap.pub.flagTexts.push(k);
			tailCap.pub.ops = st.job.transformOps;
			tailCap.pub.seededNames = seededNamesOf(tailPath);
			tailCap.pub.ctxTexts = loweredCtxAdded(ctxBeforeHead.get(tailPath)!, tailCm.ctx);
			tailCap.pub.tempCounter = st.job.nativeCtx!.tempCounter as int32;
			tailMarks.set(tailPath, tailMarksOf(tailCap.pub, tailCap.pub.tempCounter));
			if (rw != null) {
				let refusal = tailCap.sensitive != "" ? `the module ${tailCap.sensitive}` : "";
				if (refusal == "" && moved.length > 0) refusal = `its transform moves ${moved.join(", ")}`;
				if (refusal == "") for (const row of tailCap.pub.mints) if (!rwCtxOf.has(row.split("\t")[1])) refusal = `it counts items of ${row.split("\t")[1]}, which is no module of this build`;
				const dirty = nativeCtxDirty(st.job.nativeCtx!);
				if (refusal == "" && dirty != "") refusal = `its native context holds ${dirty}`;
				for (const op of st.job.transformOps) noteMinter(rw.reg, op.sym, tailPath);
				flowStop("a.rw.capture", fTailPub);
				const fTEnc = flowStart();
				rwEncode(rw, tailPath, tailCm.source, st.tree, tailCm.ctx, tailCap.pub, refusal);
				flowStop("a.t.encode", fTEnc);
			} else flowStop("a.rw.capture", fTailPub);
		}
	};
	let tailCursor = 0;
	const headedMods = new HashSet<string>();
	const advanceTails = (): void => {
		if (rw == null) return;
		while (tailCursor < staged.length) {
			const st = staged[tailCursor];
			for (const c of rwClosures.get(checkedMods[st.at].modPath)!) if (!headedMods.has(c)) return;
			runTail(st);
			tailCursor += 1;
		}
	};
	for (const at of lowerOrder) {
		const cm = checkedMods[at];
		const program = cm.program;
		const ctx = cm.ctx;
		const modPath = cm.modPath;
		const routed = instancesByOwner.get(modPath);
		const job: A2Job = {
			modPath,
			source: cm.source,
			opts,
			stdPath: config.stdPath,
			hcrSlot: hcrModulePaths.indexOf(modPath) as int32,
			hcrModules,
			fsAsyncHits,
			timers: a2t,
			diagnostics: [],
			instances: routed != null ? routed : [],

			cloneInput: session.keep,
			staleCursors: session.analysedCursors.get(modPath) ?? [],
			ran: false,
			claims: { ops: [], contracts: [] },
			asyncModuleBody: asyncBodies.has(modPath),
			writeTables,
			liftTables,
			errBase: 0,
			nativeCtx: null,
			prepared: null,
			preparedContracts: null,
			transformOps: [],
			opClosure: opClosureOf(modPath),
			opView: opViewOf(modPath, opClosureOf(modPath), opClosureOf),
			opMarkAt: 0,
			opHeadEnd: 0,
			ctorBound: rwCtorBound.get(modPath) ?? "",
			headOps: [],
			head: null,
			delta: new AnalysisDelta(),
		};
		job.delta.on = capturing;
		liftTables.unitClosures.set(modPath, job.opClosure);
		if (session.keep) {
			enterModuleOps(modPath, job.opView);
			const earlier = session.lowerClaims.get(modPath);
			if (earlier != null) {
				reuseClones(writeTables, earlier.contracts);
				reuseOps(earlier.ops);
			}
			const tree = lowerKept(session, modPath, job);
			if (tree == null) throw new Error(`internal: ${modPath} has no lowered tree after its graph check`);
			if (job.ran) {
				staged.push({ at, job, tree });
				noteUnitDecls(liftTables, modPath, tree);
			} else {
				const claims = session.lowerClaims.get(modPath);
				if (claims != null) {
					replayOps(claims.ops);
					restoreContracts(writeTables, claims.contracts);
				}
				const replay = session.lowerDiagnostics.get(modPath);
				if (replay != null) for (const shown of replay) renderModuleError(opts, modPath, cm.source, shown);
				loweredByPath.set(modPath, tree);
				noteUnitDecls(liftTables, modPath, tree);
			}
			leaveModuleOps();
		} else {
			if (rw != null) {
				const fLoad = flowStart();
				const fStands = flowStart();
				const stands = deferOn && standsByRows(rw, modPath, findModule(graph, modPath)!.rawSource, earlyProbes);
				flowStop("a.rw.load.stands", fStands);
				const verdict = rwLoad(rw, modPath, ctx, (kind: string, key: string): string => kind == "hookOp" ? sharedOpRead(key) : offerReadNow(kind, key, modPath, job.opClosure), stands);
				if (verdict.loaded) {
					const fReplay = flowStart();
					const pub = verdict.pub!;
					if (stageAWrites) ctxBeforeHead.set(modPath, loweredCtxTexts(ctx));
					enterModuleOps(modPath, job.opView);
					replayOps(pub.pub.ops.slice(0, pub.pub.headOps));
					leaveModuleOps();
					replayOffers(modPath, pub.pub.offers);
					for (const shown of pub.pub.diagnostics) renderModuleError(opts, modPath, cm.source, shown);
					for (let h = 0; h + 1 < pub.pub.asyncHits.length; h += 2) fsAsyncHits.push({ modPath, source: cm.source, line: pub.pub.asyncHits[h], column: pub.pub.asyncHits[h + 1] });
					for (let f = 0; f < pub.pub.flagBindings.length; f += 1) replayModuleFlag(graph.dispatchRegistry, pub.pub.flagBindings[f], pub.pub.flagSyms[f]);
					const unminted = replayMints(pub.pub.mints.slice(0, pub.pub.mintsHead), (path: string): CheckerContext | null => rwCtxOf.get(path) ?? null);
					if (unminted != "") throw new Error(`internal: lowered unit of ${modPath} counts items of ${unminted}, which this build has no context for`);
					replayDuVariants(pub.pub.duVariants.slice(0, pub.pub.duHead));
					replayHeldNotes(pub.pub.heldNotes.slice(0, pub.pub.heldHead));
					prewarmRoutineFlagTexts(pub.pub.flagTexts.slice(0, pub.pub.textsHead));
					const readsBefore = enterLowerReads(modPath);
					for (const r of verdict.reads) recordLowerRead("", r[0], r[1], r[2]);
					leaveLowerReads(readsBefore);
					job.ran = true;
					job.errBase = ctx.errors.length;
					rw.loaded += 1;
					rw.listing.push(`lowered unit: loaded ${modPath}`);
					rwLoaded.set(modPath, verdict);
					staged.push({ at, job, tree: program });
					headedMods.add(modPath);
					flowStop("a.rw.load.replay", fReplay);
					flowStop("a.rw.load", fLoad);
					advanceTails();
					continue;
				}
				rwCount(rw, verdict.reason);
				rwNotLoaded.set(modPath, verdict.reason);
				rw.listing.push(`lowered unit: transformed ${modPath} (${verdict.reason}${verdict.detail != "" ? "; " + verdict.detail : ""})`);
				rw.transformed += 1;
				flowStop("a.rw.load", fLoad);
			}
			const fCap = flowStart();
			if (capturing) {
				const cap = new RwCapture();
				cap.sensitive = rwSensitive(program, ctx);
				cap.census = loweredCensus(graph.dispatchRegistry);
				cap.flagMark = moduleFlagMark(graph.dispatchRegistry);
				cap.duMark = duVariantMark();
				cap.textMark = routineFlagTextMark();
				cap.asyncAt = fsAsyncHits.length;
				rwCaptures.set(modPath, cap);
				mintJournalOpen();
			}
			if (capturing) ctxBeforeHead.set(modPath, loweredCtxTexts(ctx));
			flowStop("a.rw.capture", fCap);
			transformHeadA2(program, ctx, job);
			leaveModuleOps();
			const fCapHead = flowStart();
			if (capturing) {
				const cap = rwCaptures.get(modPath)!;
				cap.pub.mints = mintJournalTake();
				cap.pub.mintsHead = cap.pub.mints.length as int32;
				cap.moved = loweredCensusTables(cap.census, loweredCensus(graph.dispatchRegistry), true);
				cap.pub.headOps = job.opHeadEnd - job.opMarkAt;
				cap.pub.duVariants = duVariantsFrom(cap.duMark);
				cap.pub.duHead = cap.pub.duVariants.length as int32;
				cap.pub.heldNotes = heldNotesFrom(cap.census[0]);
				cap.pub.heldHead = cap.pub.heldNotes.length as int32;
				cap.pub.flagTexts = routineFlagTextKeysFrom(cap.textMark);
				cap.pub.textsHead = cap.pub.flagTexts.length as int32;
				cap.pub.offers = publishedOffers(modPath);
				for (const d of job.diagnostics) cap.pub.diagnostics.push(d);
				for (let h = cap.asyncAt; h < fsAsyncHits.length; h += 1) {
					cap.pub.asyncHits.push(fsAsyncHits[h].line);
					cap.pub.asyncHits.push(fsAsyncHits[h].column);
				}
				for (const pair of moduleFlagsSince(graph.dispatchRegistry, cap.flagMark)) {
					cap.pub.flagBindings.push(pair[0]);
					cap.pub.flagSyms.push(pair[1]);
					if (rw != null) rw.reg.mintedBy.set(pair[1], modPath);
				}
				if (rw != null) for (const op of job.headOps) noteMinter(rw.reg, op.sym, modPath);
			}
			flowStop("a.rw.capture", fCapHead);
			staged.push({ at, job, tree: program });
			headedMods.add(modPath);
			advanceTails();
		}
	}
	if (!session.keep) {
		for (let k = tailCursor; k < staged.length; k += 1) runTail(staged[k]);
		if (rw != null) {
			const byPath = new HashMap<string, string>();
			for (const cm of checkedMods) byPath.set(cm.modPath, cm.source);
			const fFlush = flowStart();
			rwFlush(rw, byPath);
			flowStop("a.rw.flush", fFlush);
			if (rw.loaded > 0 && dispatchRegistryVersion(graph.dispatchRegistry) != rwRegistryStart) throw new Error("internal: a module lowered in this build changed the dispatch registry after the loaded modules read it");
			if (opts.showTime) console.log(`    ${rwLine(rw)}`);
			if (env.get("MSC_LOWER_UNITS_LIST") == "1") for (const line of rw.listing) console.log(line);
		}
	}

	const fUnitDecls = flowStart();
	const decodeLoaded = (st: { at: int32, job: A2Job, tree: Node }, why: string, pastBarrier: boolean): void => {
		const loaded = rwLoaded.get(st.job.modPath);
		if (loaded == null || st.tree != treeNotDecoded) return;
		if (materializeStageT(loaded.open!)) loaded.open!.decodedFor = why;
		loaded.pub!.tree = loaded.open!.root;
		st.tree = loaded.open!.root;
		registerModuleProgram(graph.dispatchRegistry.instantiation, st.job.modPath, st.tree);
		noteUnitDeclNodes(liftTables, st.job.modPath, st.tree);
		if (pastBarrier && unitBuild) noteUnitDeclNodes(writeTables, st.job.modPath, st.tree);
	};
	if (unitBuild) for (const st of staged) {
		const loaded = rwLoaded.get(st.job.modPath);
		const top = loaded != null && st.tree == treeNotDecoded ? deferredTopSymbols(loaded.open!) : null;
		if (top != null) noteUnitDeclSymbols(writeTables, st.job.modPath, top[0], top[1]);
		else noteUnitDecls(writeTables, st.job.modPath, st.tree);
	}
	flowStop("a.unitDecls", fUnitDecls);
	writeTables.needsProgramFacts = unitBuild && gcModeOf(opts.gcMode) == GcMode.Drc;
	if (lowerReadsOn() && !session.keep) beginBodyDigests(aMode == "check");
	const passesWalked = !session.keep && !opts.isHcr && gcModeOf(opts.gcMode) == GcMode.Drc;
	const trees = staged.map((st: { at: int32, job: A2Job, tree: Node }): Node => st.tree);
	const unitPaths = staged.map((st: { at: int32, job: A2Job, tree: Node }): string => st.job.modPath);
	const fStood = flowStart();
	const stood = standingUnits(unitBuild && unitsMode == "rw" && passesWalked && rw != null && loweredAProbeOn() && loweredAReuseOn(), unitPaths, (path: string): RwVerdict | null => rwLoaded.get(path) ?? null, (path: string): LoweredGuard => rwGuard(rw!, path, findModule(graph, path)!.rawSource), earlyProbes, (key: string): Symbol | null => routineOfKey(writeTables, key));
	for (let i = 0; i < staged.length; i += 1) {
		if (stood[i] != null) continue;
		decodeLoaded(staged[i], "not standing", true);
		trees[i] = staged[i].tree;
	}
	const anyStood = stood.some((u: StoodUnit | null): boolean => u != null);
	const verifyStood = anyStood && loweredAProbeVerifyOn();
	flowStop("a.stood", fStood);
	let hooksWalked = false;
	const fHooks = flowStart();
	if (!session.keep) {
		hooksWalked = true;
		const stoodHooks: (StoodHooks | null)[] = anyStood ? stood.map((u: StoodUnit | null): StoodHooks | null => u == null ? null : u.hooks) : [];
		const hookOwners = noteHookDecls(trees, unitPaths, stoodHooks);
		if (unitsMode == "rw") dropNonOwnedHooks(trees, unitPaths, hookOwners, stoodHooks);
	}
	flowStop("a.hooks", fHooks);
	if (passesWalked) {
		const reloadable = unitBuild ? unitPaths.map((path: string): boolean => boundaryUnits.includes(path)) : [];
		const ctxs = staged.map((st: { at: int32, job: A2Job, tree: Node }): TransformContext => st.job.nativeCtx!);
		const fRaisesA = flowStart();
		const raisedReads: string[] = [];
		if (verifyStood) captureStoodRaiseReads(graph.dispatchRegistry, raisedReads);
		inferRaises(trees, graph.dispatchRegistry, false, reloadable, unitPaths, "raises", null, [], anyStood ? stood.map((u: StoodUnit | null): StoodRaises | null => u == null ? null : u.raises) : []);
		captureStoodRaiseReads(graph.dispatchRegistry, null);
		flowStop("a.raises", fRaisesA);
		const raisedFromRows = verifyStood ? raiseProducts(graph.dispatchRegistry) : [];
		const fSinks = flowStart();
		const sinkUndo = verifyStood ? new SinkUndo() : null;
		const formalsFromRows: string[] = [];
		if (verifyStood) captureSinkFormalsRows(formalsFromRows);
		inferSinkParams(trees, ctxs, anyStood ? stood.map((u: StoodUnit | null): StoodSinks | null => u == null ? null : u.sinks) : [], sinkUndo);
		captureSinkFormalsRows(null);
		flowStop("a.sinks", fSinks);
		const stoodTypes: (StoodTypes | null)[] = anyStood ? stood.map((u: StoodUnit | null): StoodTypes | null => u == null ? null : u.types) : [];
		const fEdges = flowStart();
		noteProgramEdgeReads(writeTables, trees, unitPaths, stoodTypes);
		flowStop("a.edgeReads", fEdges);
		const fWritten = flowStart();
		noteProgramWrittenFields(writeTables, trees, unitPaths, stoodTypes);
		flowStop("a.writtenFields", fWritten);
		if (verifyStood) {
			// The oracle reads the stood trees only after every stood pass ran on what a build without it holds.
			const factsFromRows = programFactKeys(writeTables);
			for (let i = 0; i < staged.length; i += 1) {
				if (stood[i] == null) continue;
				decodeLoaded(staged[i], "verify", true);
				trees[i] = staged[i].tree;
				dropStoodHooks(trees[i], i as int32);
			}
			sameHookElection(trees, unitPaths);
			muteUnitFacts(true);
			undoSinks(sinkUndo!);
			inferRaises(trees, graph.dispatchRegistry, false, reloadable, unitPaths);
			sameStoodProducts("raise", raisedFromRows, raiseProducts(graph.dispatchRegistry));
			sameStoodReads("raise", ["raises"], raisedReads, stood, unitPaths);
			const walked = new SinkUndo();
			const formalsWalked: string[] = [];
			captureSinkFormalsRows(formalsWalked);
			inferSinkParams(trees, ctxs, [], walked);
			captureSinkFormalsRows(null);
			sameSinkFormalsReads(formalsFromRows, formalsWalked);
			sameStoodProducts("sink", sinkUndo!.products.sort(), walked.products.sort());
			sinkUndo!.routines.forEach((sym: Symbol, key: string): void => {
				const tree = walked.routines.get(key);
				if (tree != null && tree != sym) throw new Error(`internal: the sink pass takes the routine ${key.replace("\t", " ")} from the stored rows as another symbol than the walk of its tree names${tree.symbolType != sym.symbolType ? ", of another type" : ""}`);
			});
			sameStoodReads("sink", ["sinkObserved", "sinkOverriding"], sinkUndo!.stoodReads, stood, unitPaths);
			noteProgramEdgeReads(writeTables, trees, unitPaths);
			noteProgramWrittenFields(writeTables, trees, unitPaths);
			muteUnitFacts(false);
			sameStoodProducts("edge-read and written-field", factsFromRows, programFactKeys(writeTables));
		}
	}
	if (passesWalked && !unitBuild) {
		const fDecls = flowStart();
		for (const st of staged) noteUnitDecls(writeTables, st.job.modPath, st.tree);
		flowStop("a.decls", fDecls);
		for (const st of staged) prepareModuleA2(st.tree, checkedMods[st.at].ctx, st.job);
		for (const st of staged) settleContractsA2(st.job);
		for (const st of staged) settleModuleA2(checkedMods[st.at].ctx, st.job);
	}
	let reuse: AReuse | null = null;
	if (loweredAProbeOn() && !session.keep && !opts.isHcr) {
		if (!stageAWrites || unitsMode != "rw") throw new Error("internal: MSC_LOWER_A_PROBE decides from the units of the rw flow, set MSC_LOWER_UNITS and MSC_LOWER_UNITS_MODE=rw");
		const fReuse = flowStart();
		const reuseIn: AReuseIn[] = [];
		for (const st of staged) {
			const modPath = st.job.modPath;
			const m = new AReuseIn();
			m.modPath = modPath;
			m.guard = rwGuard(rw!, modPath, findModule(graph, modPath)!.rawSource);
			if (m.guard.key == "") m.tRed = "unkeyed";
			else if (!rwLoaded.has(modPath)) m.tRed = rwNotLoaded.get(modPath) ?? "not loaded";
			reuseIn.push(m);
		}
		const settledReads = settledReadsOf(writeTables);
		const settledNow = (kind: string, key: string): string | null => settledReadNow(settledReads, kind, key);
		if (loweredAProbeVerifyOn()) armSettledReads(unitBuild ? (kind: string, key: string): string | null => TURN_READ_KINDS.includes(kind) ? null : settledNow(kind, key) : settledNow);
		reuse = decideAnalysedReuse(loweredUnitsDir(), reuseIn, overridesNow, settledNow, SETTLED_READ_KINDS, unitBuild ? TURN_READ_KINDS : [], earlyProbes);
		flowStop("a.reuse", fReuse);
		if (opts.showTime) console.log(`    analysed-reuse candidates: ${reuse.candidates.length} of ${staged.length}`);
		if (env.get("MSC_LOWER_UNITS_LIST") == "1") for (const line of reuse.listing) console.log(line);
	}
	greenCountBegin(reuse != null && loweredAReuseOn() && (flowsEnabled() || opts.showTime));
	const analysedDeferred = new HashMap<string, OpenUnit>();
	const lateRows = new HashMap<string, HashMap<string, string[]>>();
	const analysedDecodedFor = new HashMap<string, int32>();
	const processedAt = new HashMap<string, int32[]>();
	const stoodInB = new HashSet<string>();
	// A reused module's analysed tree, decoded the first time a reader wants it; each reader that wants one is counted by its reason.
	const analysedTreeOf = (path: string, why: string): Node => {
		const open = analysedDeferred.get(path);
		if (open == null) return loweredByPath.get(path)!;
		const fDecode = flowStart();
		materializeAnalysed(open, why);
		flowStop("a.reuse.decode", fDecode);
		analysedDeferred.delete(path);
		analysedDecodedFor.set(why, (analysedDecodedFor.get(why) ?? 0) + 1);
		if (env.get("MSC_LOWER_UNITS_LIST") == "1") console.log(`analysed reuse: tree decoded ${path} (${why})`);
		noteGreen("green.tree.decode", 1);
		if (reuse != null) reuse.loaded.get(path)!.tree = open.root;
		loweredByPath.set(path, open.root);
		const slots = processedAt.get(path) ?? [];
		if (stoodInB.has(path)) markStoodUnit(graph.dispatchRegistry, open.root, slots[0]);
		for (const at of slots) {
			processed[at].program = open.root;
			if (at < transformedPrograms.length && transformedPaths[at] == path) transformedPrograms[at] = open.root;
		}
		return open.root;
	};
	const unitSymsByName = new HashMap<string, HashMap<string, Symbol[]>>();
	// A symbol a stored row of a reused module names by its key, among the symbols its analysed unit holds; null when none of that name spells the key.
	const unitSymOf = (path: string, name: string, key: string, keyOf: (sym: Readonly<Symbol>) => string = lowerSymKeyOf): Symbol | null => {
		let byName = unitSymsByName.get(path);
		if (byName == null) {
			const made = new HashMap<string, Symbol[]>();
			for (const sym of reuse!.opened.get(path)!.u.objs.syms) {
				const held = made.get(sym.name);
				if (held == null) made.set(sym.name, [sym]);
				else held.push(sym);
			}
			unitSymsByName.set(path, made);
			byName = made;
		}
		for (const sym of byName!.get(name) ?? []) if (keyOf(sym) == key) return sym;
		return null;
	};
	// Under the oracle a reused module is walked, and the rows it stored for a reader that does not decode its tree must be what the walk gives.
	const sameStoredRows = (path: string, kind: string, now: string[]): void => {
		const held = lateRows.get(path);
		const stored = held != null ? held.get(kind) : null;
		if (stored == null) return;
		const a = [...stored!].sort();
		const b = [...now].sort();
		for (let i = 0; i < a.length || i < b.length; i += 1) {
			if (i < a.length && i < b.length && a[i] == b[i]) continue;
			throw new Error(`internal: ${path} stored the ${kind} row '${i < a.length ? a[i] : "nothing more"}', the walk of its tree gives '${i < b.length ? b[i] : "nothing more"}'`);
		}
	};
	const decodeEveryAnalysed = (why: string): void => {
		const paths: string[] = [];
		for (const path of analysedDeferred.keys()) paths.push(path);
		for (const path of paths) analysedTreeOf(path, why);
	};
	const loweredHomes = loweredRoundTripOn() ? new LoweredHomes() : null;
	const deferAnalysed = reuse != null && loweredAReuseOn() && unitBuild && emittedMode() != "" && !loweredAProbeVerifyOn() && !session.keep;
	for (const st of staged) {
		const cm = checkedMods[st.at];
		const modPath = cm.modPath;
		const job = st.job;
		const modT0 = performance.now();
		const preHash = lowerOracleOn() ? lowerDigest(loweredTreeText(st.tree)) : "";
		const reuseMode = reuse != null && loweredAReuseOn();
		const fRead = flowStart();
		if (reuseMode) reuse!.turnHolds = (kind: string, key: string, stored: string): boolean => turnReadHolds(writeTables, cm.ctx, kind, key, stored);
		const tUnit = reuseMode ? rwLoaded.get(modPath) : null;
		const readNow = reuseMode && loadAnalysedAt(reuse!, loweredUnitsDir(), modPath, st.tree, cm.ctx, rwGuard(rw!, modPath, cm.source), rw!.reg, tUnit != null && unitBuild ? unitOwnSymbols(tUnit.open!, modPath) : null, deferAnalysed);
		if (reuseMode) flowStop("a.reuse.read", fRead);
		const stored = readNow && !loweredAProbeVerifyOn() ? reuse!.loaded.get(modPath) : null;
		if (stored != null) {
			const fApply = flowStart();
			const sp = stored.pub;
			enterModuleOps(modPath, job.opView);
			replayOps(sp.ops.slice(sp.tails[TAIL_AN_OPS]));
			leaveModuleOps();
			const unminted = replayMints(sp.mints.slice(sp.tails[TAIL_AN_MINTS]), (path: string): CheckerContext | null => rwCtxOf.get(path) ?? null);
			if (unminted != "") throw new Error(`internal: the analysed unit of ${modPath} counts items of ${unminted}, which this build has no context for`);
			replayDuVariants(sp.duVariants.slice(sp.tails[TAIL_AN_DU]));
			replayHeldNotes(sp.heldNotes.slice(sp.tails[TAIL_AN_HELD]));
			prewarmRoutineFlagTexts(sp.flagTexts.slice(sp.tails[TAIL_AN_TEXTS]));
			applyLoweredCtxTexts(cm.ctx, sp.anCtxTexts);
			applyOpenUnit(reuse!.opened.get(modPath)!);
			applyAnalysedMoves(reuse!, modPath, rw!.reg);
			if (unitBuild) restoreFacts(writeTables, modPath, sp.facts, sp.contracts, sp.factGlobals, sp.factGlobalFrees);
			job.prepared = null;
			const opened = reuse!.opened.get(modPath)!;
			if (opened.deferred) analysedDeferred.set(modPath, opened);
			loweredByPath.set(modPath, opened.deferred ? null as unknown as Node : stored.tree);
			flowStop("a.reuse.apply", fApply);
			continue;
		}
		if (readNow) dropLoadedAnalysed(reuse!, modPath, rw!.reg);
		const stoodAt = anyStood ? unitPaths.indexOf(modPath) : -1;
		decodeLoaded(st, "analysed", true);
		if (stoodAt >= 0) trees[stoodAt] = st.tree;
		if (stoodAt >= 0 && stood[stoodAt] != null) {
			if (!verifyStood) dropStoodHooks(st.tree, stoodAt as int32);
			else if (rwLoaded.get(modPath)!.open!.decodedFor == "analysed") throw new Error(`internal: ${modPath} stood in the passes and was decoded after the oracle`);
			markStoodUnit(graph.dispatchRegistry, st.tree, stoodAt as int32, verifyStood);
			noteGreen("green.stood.analysed", 1);
		}
		noteBodiesBeforeAnalysis(modPath, st.tree);
		if (readNow) noteGreen("green.tree.bodyDigests", 1);
		if (unitBuild) writeTables.factViews.set(modPath, job.opView);
		const analyzedTree = session.keep ? dbAnalyzeLowered(session.check.db!, modPath, (): Node => analyzeKept(session, writeTables, modPath, (): Node => analyzeModuleA2(st.tree, cm.ctx, job))) : analyzeModuleA2(st.tree, cm.ctx, job);
		if (readNow && unitBuild && loweredAProbeVerifyOn()) {
			const held = reuse!.loaded.get(modPath)!.pub;
			const why = storedFactsDiffer(writeTables, modPath, held.facts, held.contracts);
			if (why != "") throw new Error(`internal: ${modPath} analyses to other facts than its stored unit holds: ${why}`);
		}
		const nativeLowered = analyzedTree;
		if (reuseMode) {
			const made = new LoweredAToWrite();
			made.modPath = modPath;
			made.tree = nativeLowered;
			made.ctx = cm.ctx;
			const heldUnit = rwLoaded.get(modPath);
			const base = heldUnit != null ? heldUnit.pub!.pub : rwCaptures.get(modPath)!.pub;
			const fPub = flowStart();
			made.pub = analysedPub(base, tailMarks.get(modPath)!, job, heldUnit != null, modPath, cm.ctx, ctxBeforeHead.get(modPath)!, fsAsyncHits);
			flowStop("a.reuse.pub", fPub);
			const fEnc = flowStart();
			encodeAnalysedAt(reuse!, made, rw!.reg);
			flowStop("a.reuse.encode", fEnc);
		}
		if (loweredHomes != null) stageLowered(modPath, analyzedTree, cm.ctx, loweredHomes);
		if (lowerOracleOn()) recordLowerOracle(modPath, cm.source, closureSourceText(graph, job.opClosure), loweredConfigText(opts), oracleInstances(session, instancesByOwner.get(modPath)), entryPath, nativeLowered, oracleUnitKey(cm, job.opClosure), preHash);
		if (session.keep) {
			dbStoreLowered(session.check.db!, modPath, nativeLowered);
			session.loweredCount = session.loweredCount + 1;
			const previous = session.lowerClaims.get(modPath);
			if (previous != null && !sameClaims(previous, job.claims)) {
				session.staleReason = `the operations lifted by ${modPath} changed (${claimsChange(previous, job.claims)})`;
				return BuildStatus.Stale;
			}
			session.lowerClaims.set(modPath, job.claims);
			session.lowerDiagnostics.set(modPath, job.diagnostics);
			session.lowerFingerprints.set(modPath, ownerFingerprints.get(modPath) ?? "");
		}
		const modT1 = performance.now();
		if (opts.showTime && (modT1 - modT0) > 50) {
			printTiming(modPath, modT0);
		}
		loweredByPath.set(modPath, nativeLowered);
	}
	endBodyDigests();
	const decodedT = staged.filter((st: { at: int32, job: A2Job, tree: Node }): boolean => rwLoaded.has(st.job.modPath) && !rwLoaded.get(st.job.modPath)!.open!.deferred);
	if (greenCountOn()) noteGreenTrees("tDecode", reuse!, decodedT.map((st: { at: int32, job: A2Job, tree: Node }): string => st.job.modPath));
	if (reuse != null && env.get("MSC_LOWER_UNITS_LIST") == "1") for (const st of decodedT) if (reuse!.loaded.has(st.job.modPath)) console.log(`analysed reuse: stage-T tree decoded ${st.job.modPath} (${rwLoaded.get(st.job.modPath)!.open!.decodedFor != "" ? rwLoaded.get(st.job.modPath)!.open!.decodedFor : "at load"})`);
	if (reuse != null && env.get("MSC_LOWER_UNITS_LIST") == "1") for (const path of writeTables.settledUnits) console.log(`analysed reuse: settled ${path}`);

	if (loweredHomes != null) readStagedLowered(loweredHomes, loweredByPath);
	for (const cm of checkedMods) {
		const ctx = cm.ctx;
		const modPath = cm.modPath;
		const nativeLowered = opts.targetOs == "solana" ? analysedTreeOf(modPath, "solana writable bindings") : loweredByPath.get(modPath)!;
		if (opts.targetOs == "solana") {
			for (const hitNode of collectWritableModuleBindings(nativeLowered)) {
				const d = hitNode.data as VariableDeclData;
				fsWritableHits.push({
					modPath,
					source: cm.source,
					name: d.declName,
					sym: hitNode.resolvedSym,
					line: d.nameLocation.line,
					column: d.nameLocation.column,
					message: writableModuleBindingMessage(hitNode),
				});
			}
		}
		const slots = processedAt.get(modPath);
		if (slots != null) slots.push(processed.length as int32);
		else processedAt.set(modPath, [processed.length as int32]);
		processed.push({ program: nativeLowered, ctx, modPath });
		transformedPrograms.push(nativeLowered);
		transformedPaths.push(modPath);

		// Accumulate compiler flags (@passC). Relative -I paths resolved using same
		// rule as @compile.
		const resolved = resolveIncludeFlags(opts, ctx.compilerFlags, includePaths, dirname(modPath), resolveRuntimeDir());
		allFlags = mergeFlagsDeduped(opts, allFlags, resolved);
		const sourceModule = findModule(graph, modPath);
		if (!isUnder(modPath, config.stdPath) || hcrCore.includes(modPath)
			|| (sourceModule != null && sourceModule.stdPrelude)) {
			coreBaseFlags = mergeFlagsDeduped(opts, coreBaseFlags, resolved);
		}
		// @passL/@link go directly to global linkState — no per-module merge
		registerIncludePaths(opts, resolved, includePaths);

	}

	if (opts.showTime && loweredHomes != null) console.log(`    ${loweredRoundTripLine(loweredHomes)}`);
	if (opts.showTime) printTiming("phase A (parse+check+transform)", tA);
	flowStop("phase.A", fA);
	if (opts.showTime) {
		console.log(`    mono=${a2t.mono}ms macro=${a2t.macro}ms xform=${a2t.xform}ms native=${a2t.native}ms analyze=${a2t.analyze}ms lower=${a2t.lower}ms`);
	}

	// Gate: stop before codegen if any type errors (standard compiler parity).
	// All three reference compilers NEVER proceed to codegen with type errors.
	if (totalCheckerErrors > 0) {
		printError(opts, `${totalCheckerErrors} type error(s) found, stopping before codegen`);
		throw new Error(BUILD_STOPPED);
	}
	if (opts.targetOs == "solana" && !isDefined(opts.defines, "testBuild")) {
		for (const m of checkedMods) {
			if (m.modPath != entryPath || topLevelCallsAnything(m.program)) continue;
			renderModuleError(opts, m.modPath, m.source, { message: emptyTopLevelMessage(basename(m.modPath)), line: 1, column: 1, severity: ErrorSeverity.Error });
			throw new Error(BUILD_STOPPED);
		}
	}


	const tB = performance.now();
	const fB = flowStart();

	// Phase B: Compute DCE alive set on post-transform ASTs (reference-aligned)
	if (opts.verbose) verboseLog("computing alive set (post-transform DCE)");
	const fRaises = flowStart();
	const unitRows = stageAWrites ? new HashSet<string>() : null;
	if (unitRows != null) for (const st of staged) if (!(reuse != null && loweredAReuseOn() && !loweredAProbeVerifyOn() && reuse.loaded.has(checkedMods[st.at].modPath))) unitRows.add(checkedMods[st.at].modPath);
	const unitTreesWanted = emittedMode() != "" && !session.keep && !opts.isHcr && unitsMode == "rw" && reuse != null;
	captureRaiseMarks(graph.dispatchRegistry, unitTreesWanted);
	const rowsOracle = loweredAProbeVerifyOn() && reuse != null && loweredAReuseOn() && unitBuild && emittedMode() != "" && !session.keep;
	if (deferAnalysed || rowsOracle) {
		const fLate = flowStart();
		for (const path of reuse!.loaded.keys()) {
			const key = rw!.keys.get(path) ?? "";
			if (key == "") continue;
			const facts: string[][] = [];
			if (probeLoweredALate(loweredUnitsDir(), path, key, facts, LATE_FACT_KINDS.join(",")) != "") continue;
			const byKind = new HashMap<string, string[]>();
			for (const list of facts) byKind.set(list[0], list.slice(1));
			lateRows.set(path, byKind);
		}
		flowStop("b.lateRows", fLate);
	}
	// A reused module stands in the pass after analysis by the raise rows its last walk stored; its own top-level routines are the routines its declaration rows name.
	const standB = (path: string): StoodRaises | null => {
		const held = lateRows.get(path);
		const rows = held != null ? held.get("raisesB") : null;
		const decls = held != null ? held.get("topDecls") : null;
		if (rows == null || decls == null || !reuse!.opened.has(path)) return null;
		const own: Symbol[] = [];
		for (const row of decls!) {
			const cols = row.split("\t");
			if (cols[2] == "-") continue;
			const sym = unitSymOf(path, cols[1], cols[2], lateRowKey);
			if (sym == null) return null;
			if (sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Method) own.push(sym!);
		}
		const keys = new UnitKeys();
		keys.own = own;
		keys.syms = reuse!.opened.get(path)!.u.objs.syms;
		keys.others = (key: string): Symbol | null => routineOfKey(writeTables, key);
		const stood = new StoodRaises();
		stood.rows = rows!;
		stood.keys = keys;
		return stood;
	};
	keepRaiseRowsB(graph.dispatchRegistry, unitTreesWanted);
	let stoodB: (StoodRaises | null)[] = [];
	if (!opts.isHcr && analysedDeferred.size > 0) {
		stoodB = transformedPaths.map((path: string): StoodRaises | null => analysedDeferred.has(path) ? standB(path) : null);
		for (let i = 0; i < transformedPaths.length; i += 1) if (analysedDeferred.has(transformedPaths[i]) && stoodB[i] == null) analysedTreeOf(transformedPaths[i], "raisesB: no stored rows");
		if (!stoodB.some((u: StoodRaises | null): boolean => u != null)) stoodB = [];
	}
	const reloadableB = unitBuild ? transformedPaths.map((path: string): boolean => boundaryUnits.includes(path)) : [];
	const viewsB = unitBuild ? transformedPaths.map((path: string): HashSet<string> => opViewOf(path, opClosureOf(path), opClosureOf)) : [];
	let oracleB: (StoodRaises | null)[] = [];
	if (rowsOracle && !opts.isHcr) oracleB = transformedPaths.map((path: string): StoodRaises | null => reuse!.loaded.has(path) ? standB(path) : null);
	if (oracleB.some((u: StoodRaises | null): boolean => u != null)) {
		// The oracle stands each reused module by its stored rows first, as a build that does not decode its tree, then walks every tree and holds the two against each other.
		muteUnitFacts(true);
		inferRaises(transformedPrograms, graph.dispatchRegistry, false, reloadableB, transformedPaths, "raisesB", unitRows, viewsB, oracleB);
		muteUnitFacts(false);
		const productsFromRows = raiseProducts(graph.dispatchRegistry);
		const marksFromRows = raiseMarks(graph.dispatchRegistry);
		const flagsFromRows = standingCallFlags(graph.dispatchRegistry);
		captureRaiseMarks(graph.dispatchRegistry, unitTreesWanted);
		inferRaises(transformedPrograms, graph.dispatchRegistry, false, reloadableB, transformedPaths, "raisesB", unitRows, viewsB);
		sameStoodProducts("raise (after analysis)", productsFromRows, raiseProducts(graph.dispatchRegistry));
		const marksWalked = raiseMarks(graph.dispatchRegistry);
		for (let i = 0; i < oracleB.length; i += 1) {
			if (oracleB[i] == null || i >= marksFromRows.length || i >= marksWalked.length) continue;
			const rows = marksFromRows[i].substring(0, marksFromRows[i].indexOf("|"));
			const walked = marksWalked[i].substring(0, marksWalked[i].indexOf("|"));
			if (rows != walked) throw new Error(`internal: the pass after analysis flags the calls of ${transformedPaths[i]} from its stored rows as '${rows.substring(0, 60)}', the walk of its tree as '${walked.substring(0, 60)}'`);
		}
		if (flagsFromRows == null) throw new Error(`internal: the pass after analysis stood reused modules by their rows and kept no call flags`);
		for (let i = 0; i < oracleB.length; i += 1) if (oracleB[i] != null && transformedPrograms[i] != null) checkStoodTree(graph.dispatchRegistry, transformedPrograms[i], i as int32, flagsFromRows);
	} else if (opts.isHcr) inferRaises(transformedPrograms, graph.dispatchRegistry, false, transformedPaths.map((path: string): boolean => (unitBuild ? boundaryUnits : hcrModulePaths).includes(path)), [], "raises", null, [], [], session.keep ? session.raiseWalks : null);
	else inferRaises(transformedPrograms, graph.dispatchRegistry, false, reloadableB, transformedPaths, "raisesB", unitRows, viewsB, stoodB, session.keep ? session.raiseWalks : null);
	keepRaiseRowsB(graph.dispatchRegistry, false);
	for (let i = 0; i < stoodB.length; i += 1) if (stoodB[i] != null) stoodInB.add(transformedPaths[i]);
	const unitTrees = new HashMap<string, string>();
	if (unitTreesWanted) {
		const marks = raiseMarks(graph.dispatchRegistry);
		if (marks.length != transformedPaths.length) throw new Error(`internal: the pass after analysis left raise marks for ${marks.length} of ${transformedPaths.length} modules`);
		for (let i = 0; i < transformedPaths.length; i += 1) {
			const path = transformedPaths[i];
			const made = reuse!.encoded.get(path);
			const unit = made != null ? made.treeDigest : reuse!.loaded.has(path) ? reuse!.green.get(path) : null;
			if (unit != null) unitTrees.set(path, `${unit}|${lowerDigest(marks[i].substring(0, marks[i].indexOf("|")))}`);
		}
	}
	captureRaiseMarks(graph.dispatchRegistry, false);
	if (greenCountOn()) {
		const stagedPaths = staged.map((st: { at: int32, job: A2Job, tree: Node }): string => st.job.modPath);
		const walkedPaths = stagedPaths.filter((path: string): boolean => !anyStood || stood[unitPaths.indexOf(path)] == null);
		if (passesWalked) noteGreenTrees("wholePrograms", reuse!, walkedPaths);
		if (hooksWalked) noteGreenTrees("hookDecls", reuse!, walkedPaths);
		if (!opts.isHcr) noteGreenTrees("raisesB", reuse!, transformedPaths.filter((path: string, at: number): boolean => transformedPrograms[at] != null));
	}

	flowStop("b.raises", fRaises);
	const emittedKeys = new HashMap<string, string>();
	const writeIfaceMemo = new HashMap<string, string>();
	const writeKeys = new HashMap<string, string>();
	const writeKeyOf = (cm: { program: Node, ctx: CheckerContext, modPath: string, source: string }, closure: HashSet<string>): string => {
		if (rw != null) return rw.keys.get(cm.modPath) ?? "";
		if (writeKeys.has(cm.modPath)) return writeKeys.get(cm.modPath)!;
		const fFp = flowStart();
		const fp = ownUnitFp(cm);
		flowStop("b.aUnits.keys.fp", fFp);
		if (fp.includes("unkeyed")) {
			writeKeys.set(cm.modPath, "");
			return "";
		}
		const fText = flowStart();
		const text = unitKeyTextOf(cm, closure, writeIfaceMemo, fp);
		flowStop("b.aUnits.keys.text", fText);
		const fDigest = flowStart();
		const key = loweredSourceDigest(text);
		flowStop("b.aUnits.keys.digest", fDigest);
		writeKeys.set(cm.modPath, key);
		return key;
	};
	if (emittedMode() != "" && !session.keep && !opts.isHcr && unitsMode == "rw") {
		for (const st of staged) {
			const cm = checkedMods[st.at];
			const key = writeKeyOf(cm, st.job.opClosure);
			if (key != "") emittedKeys.set(cm.modPath, key);
		}
	}
	if (aMode == "check") checkProducedReads(staged.map((st: { at: int32, job: A2Job, tree: Node }): string => st.job.modPath));
	const lateMods: LoweredALate[] = [];
	if (stageAWrites) {
		const aMods: LoweredAToWrite[] = [];
		const fAKeys = flowStart();
		for (const st of staged) {
			const cm = checkedMods[st.at];
			const key = writeKeyOf(cm, st.job.opClosure);
			if (key == "") continue;
			if (reuse != null && loweredAReuseOn() && !loweredAProbeVerifyOn() && reuse.loaded.has(cm.modPath)) continue;
			const m = new LoweredAToWrite();
			m.modPath = cm.modPath;
			m.key = key;
			m.tree = loweredByPath.get(cm.modPath)!;
			if (reuse != null && loweredAProbeVerifyOn()) noteAnalysedTree(reuse, cm.modPath, m.tree);
			m.ctx = cm.ctx;
			m.rawSource = findModule(graph, cm.modPath)!.rawSource;
			const heldUnit = rwLoaded.get(cm.modPath);
			const base = heldUnit != null ? heldUnit.pub!.pub : rwCaptures.get(cm.modPath)!.pub;
			const madeNow = reuse != null && loweredAReuseOn() ? reuse.encoded.get(cm.modPath) : null;
			m.pub = madeNow != null ? madeNow.pub : analysedPub(base, tailMarks.get(cm.modPath)!, st.job, heldUnit != null, cm.modPath, cm.ctx, ctxBeforeHead.get(cm.modPath)!, fsAsyncHits);
			m.published = publishedOf(cm.modPath);
			m.moves = rw == null ? st.job.delta.moves : movedRows(st.job.delta, rw.reg);
			m.reads = lowerReadsOf(cm.modPath);
			m.readsB = lowerReadsBOf(cm.modPath);
			m.facts = producedFactsOf(cm.modPath).filter((list: string[]): boolean => !LATE_FACT_KINDS.includes(list[0]));
			aMods.push(m);
			const late = new LoweredALate();
			late.modPath = cm.modPath;
			late.key = key;
			lateMods.push(late);
		}
		flowStop("b.aUnits.keys", fAKeys);
		const fAWrite = flowStart();
		if (reuse != null) writeAnalysedUnions(loweredUnitsDir(), reuse);
		const aLine = writeLoweredAUnits(loweredUnitsDir(), aMods, loweredConfigText(opts), compilerStamp(opts.cacheState), freshHomes, reuse, rw == null ? null : rw.reg, reuse != null && loweredAReuseOn());
		flowStop("b.aUnits.write", fAWrite);
		if (opts.showTime) console.log(`    ${aLine}`);
		if (reuse != null) {
			const unstood = finishAnalysedReuse(reuse, loweredAProbeVerifyOn(), loweredAReuseOn() && !loweredAProbeVerifyOn());
			if (unstood.length > 0) rebuildWithoutAnalysedReuse(opts, unstood, session.keep);
			if (opts.showTime) console.log(`    ${reuseLine(reuse, staged.length as int32)}`);
			if (loweredAReuseOn() && opts.showTime) console.log(`    analysed-reuse units read: ${reuse.loaded.size} of ${reuse.candidates.length} candidates, tree files read: ${reuse.treeFilesRead}, row files read: ${reuse.rowFilesRead}`);
			if (loweredAProbeVerifyOn() && opts.showTime) console.log(`    analysed-reused verified: ${reuse.verified} of ${reuse.green.size} green modules analysed to the tree their stored unit holds, ${reuse.readVerified} of them read from the unit as that same tree`);
			if (env.get("MSC_LOWER_UNITS_LIST") == "1") for (const line of reuse.finalListing) console.log(line);
		}
	}
	const fAlive = flowStart();
	const exportRootModules: string[] = [];
	for (const path of hcrModulePaths) exportRootModules.push(path);
	if (opts.isHcr) {
		for (const path of hcrCore) exportRootModules.push(path);
	}
	const rowModules = stageAWrites ? new HashSet<string>() : null;
	if (rowModules != null) for (const late of lateMods) rowModules.add(late.modPath);
	let storedReach: StoredReach | null = null;
	const reusedTreesHeld = analysedDeferred.size == 0 && !lowerOracleOn() && !loweredAProbeVerifyOn() && transformedPrograms.every((program: Node): boolean => program != null);
	if (reuse != null && loweredAReuseOn() && stageAWrites && !opts.isHcr && reuse.loaded.size > 0 && !reusedTreesHeld) {
		const fRows = flowStart();
		storedReach = new StoredReach();
		storedReach.walkToo = lowerOracleOn() || loweredAProbeVerifyOn();
		for (const st of staged) {
			const cm = checkedMods[st.at];
			if (!reuse.loaded.has(cm.modPath)) continue;
			const key = writeKeyOf(cm, st.job.opClosure);
			if (key == "") continue;
			const held = lateRows.get(cm.modPath);
			if (held != null) {
				const reach = held.get("reach");
				if (reach == null) continue;
				storedReach.rows.set(cm.modPath, reach);
			} else {
				const facts: string[][] = [];
				if (probeLoweredALate(loweredUnitsDir(), cm.modPath, key, facts, "reach") != "") continue;
				for (const list of facts) if (list[0] == "reach") storedReach.rows.set(cm.modPath, list.slice(1));
			}
			if (loweredAProbeVerifyOn()) continue;
			const open = reuse.opened.get(cm.modPath);
			if (open == null) throw new Error(`internal: ${cm.modPath} is read from its stored unit, yet no decoded unit of it is held`);
			storedReach.syms.set(cm.modPath, open.u.objs.syms);
			storedReach.types.set(cm.modPath, open.u.objs.types);
		}
		flowStop("b.alive.rowsRead", fRows);
	}
	if (rowsOracle) for (const path of reuse!.loaded.keys()) if (loweredByPath.has(path)) sameStoredRows(path, "topDecls", topDeclRows(loweredByPath.get(path)!));
	if (analysedDeferred.size > 0) {
		if (storedReach == null || storedReach.rows.size == 0 || !lowerRowsOn()) decodeEveryAnalysed("alive walk");
		else {
			const fDecls = flowStart();
			const deferredPaths: string[] = [];
			for (const path of analysedDeferred.keys()) deferredPaths.push(path);
			for (const path of deferredPaths) {
				const rows = lateRows.has(path) ? lateRows.get(path)!.get("topDecls") : null;
				if (!storedReach.rows.has(path) || rows == null) {
					analysedTreeOf(path, !storedReach.rows.has(path) ? "alive: no stored reach rows" : "alive: no stored declaration rows");
					continue;
				}
				const held = new HeldDecls();
				let unresolved = "";
				for (const row of rows!) {
					const cols = row.split("\t");
					const sym = cols[2] == "-" ? null : unitSymOf(path, cols[1], cols[2], lateRowKey);
					if (cols[2] != "-" && sym == null) {
						unresolved = cols[2];
						break;
					}
					held.stmts.push(parseInt(cols[0]) as int32);
					held.names.push(cols[1]);
					held.syms.push(sym);
				}
				if (unresolved != "") analysedTreeOf(path, "alive: a declaration row names no symbol of its unit");
				else storedReach.decls.set(path, held);
			}
			flowStop("b.alive.declRows", fDecls);
		}
	}
	const fAliveArgs = flowStart();
	const aliveRootFunctions = hcrRootFunctions(checkedGraph.registry, hcrModulePaths, checkedMods[0].ctx);
	const aliveCompileTime = compileTimeModules(transformedPaths, config.stdPath);
	flowStop("alive.args", fAliveArgs);
	const aliveSet = computeAliveSet(transformedPrograms, transformedPaths, entryPath, false, graph, exportRootModules, aliveRootFunctions, hcrModulePaths,
		false, false, aliveCompileTime, rowModules, storedReach, session.keep);
	flowStop("b.alive", fAlive);
	const fromRows = storedReach != null && storedReach.used;
	const aliveWalked = transformedPaths.filter((path: string, at: number): boolean => transformedPrograms[at] != null && !(fromRows && !storedReach!.walkToo && storedReach!.rows.has(path)));
	if (greenCountOn()) {
		noteGreenTrees("alive", reuse!, aliveWalked);
		if (fromRows) noteGreenTrees("aliveDecls", reuse!, transformedPaths.filter((path: string, at: number): boolean => transformedPrograms[at] != null));
		if (fromRows) noteGreen("green.aliveRows.unresolved", storedReach!.unresolved);
		if (rowModules != null) noteGreenTrees("reachRows", reuse!, transformedPaths.filter((path: string, at: number): boolean => transformedPrograms[at] != null && rowModules.has(path)));
	}
	if (fromRows && opts.showTime) {
		let walkedReused = 0;
		for (const path of aliveWalked) if (reuse!.loaded.has(path)) walkedReused += 1;
		console.log(`    analysed-reuse alive: settled from the stored reach rows of ${storedReach!.rows.size} of ${reuse!.loaded.size} reused modules, walked ${walkedReused} of their trees, ${storedReach!.unresolved} row keys with no symbol, ${storedReach!.ambiguous} with more than one`);
	}
	if (fromRows && env.get("MSC_LOWER_UNITS_LIST") == "1") for (const path of storedReach!.rows.keys()) console.log(`analysed reuse: alive from rows ${path}`);
	if (greenCountOn()) {
		for (const sym of aliveSet._syms) {
			if (!reuse!.loaded.has(sym.modulePath)) continue;
			const k = sym.symbolKind;
			noteGreen(k == SymbolKind.Function || k == SymbolKind.Method ? "green.alive.function"
				: k == SymbolKind.Class || k == SymbolKind.Struct || k == SymbolKind.Interface || k == SymbolKind.Enum || k == SymbolKind.Actor || k == SymbolKind.TypeAlias ? "green.alive.type"
				: k == SymbolKind.Variable ? "green.alive.variable" : "green.alive.other", 1);
		}
		for (const demand of aliveSet.typeInfos) if (reuse!.loaded.has(demand.owner)) noteGreen("green.alive.typeInfo", 1);
	}
	if (reuse != null && loweredAReuseOn() && opts.showTime) console.log(`    analysed-reuse reach rows: extracted for ${reachRowModulesExtracted()} of ${checkedMods.length} modules, raise rows collected for ${raiseRowUnitsCollected(graph.dispatchRegistry)}`);
	refuseRuntimeCompileTimeReach(opts, aliveSet);
	for (const sym of uninitialized) {
		if (!aliveSetHasDecl(aliveSet, sym, sym.name)) continue;
		printError(opts, `internal: the wasm half left module variable '${sym.name}' of ${sym.modulePath} uninitialized because no code it keeps names it, yet wasm-placed code reaches it`);
		throw new Error(BUILD_STOPPED);
	}
	// Release DCE input arrays - no longer needed after alive set computed.
	transformedPrograms = [];
	transformedPaths = [];

	// FREESTANDING E01 — report the async sites collected in A2, but only for
	// modules DCE kept: async in a module nothing reaches is never emitted, so
	// it is not an error. One diagnostic per site, then stop (matching the
	// type-error gate: never reach codegen with a known-unlinkable program).
	if (fsAsyncHits.length > 0) {
		let fsReported = 0;
		for (const h of fsAsyncHits) {
			if (!aliveSetHasModule(aliveSet, h.modPath)) continue;
			renderModuleError(opts, h.modPath, h.source, {
				message: FREESTANDING_ASYNC_MSG,
				line: h.line,
				column: h.column,
				severity: ErrorSeverity.Error,
			});
			fsReported = fsReported + 1;
		}
		if (fsReported > 0) throw new Error(BUILD_STOPPED);
	}
	if (fsWritableHits.length > 0) {
		let fsReported = 0;
		for (const h of fsWritableHits) {
			if (!aliveSetHasDecl(aliveSet, h.sym, h.name)) continue;
			renderModuleError(opts, h.modPath, h.source, {
				message: h.message,
				line: h.line,
				column: h.column,
				severity: ErrorSeverity.Error,
			});
			fsReported = fsReported + 1;
		}
		if (fsReported > 0) throw new Error(BUILD_STOPPED);
	}


	if (opts.showTime) printTiming("phase B (DCE)", tB);
	flowStop("phase.B", fB);
	if (opts.checkFull) {
		printCheckedFull(graph);
		return BuildStatus.Built;
	}
	const tC = performance.now();
	const fC = flowStart();
	const fRuntime = flowStart();

	// Compile prelude @compile directives — unconditional.
	// These are C runtime files, not application code. The linker strips unused sections.
	const hcrImages = opts.isHcr && !opts.emitC;
	const coreFlags = hcrImages ? appendFlag(coreBaseFlags, "-DMS_HCR_CORE") : allFlags;
	const imageFlags = hcrImages ? appendFlag(allFlags, "-DMS_HCR_MODULE") : allFlags;
	const sharedDirectives = hcrImages ? hcrSharedNativeDirectives(processed, includePaths, opts) : "";
	if (hcrImages) {
		const rtObjs = compilePlatformRuntime(includePaths, coreFlags, opts, sharedDirectives);
		for (const oFile of rtObjs) oFiles.push(oFile);
	}
	if (checkedGraph.preludeCtx != null && checkedGraph.preludeCtx.compileDirectives != "") {
		const preludeObjs = processCompileDirectives(opts, checkedGraph.preludeCtx.compileDirectives, resolveRuntimeDir(), includePaths, coreFlags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose, opts.targetOs, opts.projectRoot, resolveRuntimeDir());
		for (const oFile of preludeObjs) oFiles.push(oFile);
	}
	if (hcrImages && opts.compileEntries.length > 0) {
		printError(opts, "--compile= cannot place a C source in an --hcr image; name it with @compile in the module that calls it");
		throw new Error(BUILD_STOPPED);
	}
	for (const oFile of compileNamedSources(opts, dirname(entryPath), includePaths, allFlags)) oFiles.push(oFile);
	if (!hcrImages) {
		const rtObjs = compilePlatformRuntime(includePaths, coreFlags, opts);
		for (const oFile of rtObjs) oFiles.push(oFile);
	}

	flowStop("c.runtime", fRuntime);

	// Phase C: Codegen + compile each module
	const fStorage = flowStart();
	registerItemPaths(buildModuleNameRoots(), moduleItemPaths());
	const emissionFacts = new CEmissionFacts();
	emissionFacts.trimPaths = opts.trimpath;
	const fAliveKey = flowStart();
	const aliveKey = session.keep ? aliveSetFingerprint(aliveSet) : "";
	flowStop("c.aliveKey", fAliveKey);
	const hcrStorage = createHcrStorageTable();
	const hcrShapeKey = hcrModules.map((module: HcrIndirectModule): string => `${module.modulePath}=${module.moduleId}`).join("\n");
	if (opts.isHcr) {
		for (const module of hcrModules) {
			for (const p of processed) {
				if (p.modPath != module.modulePath) continue;
				const held = session.keep ? session.storageMemos.get(p.modPath) : null;
				if (held != null && held.program == p.program && held.key == hcrShapeKey) {
					for (const entry of held.entries) hcrStorage.byBinding.set(entry.id, entry.storage);
					continue;
				}
				const entries = buildHcrStorage(hcrStorage, p.program, module, hcrModules);
				if (session.keep) session.storageMemos.set(p.modPath, { program: p.program, key: hcrShapeKey, entries });
			}
		}
	}
	flowStop("c.storage", fStorage);
	const fInline = flowStart();
	const inlineHeldAt = new HashMap<Symbol, string>();
	const inlineRowsOf = new HashMap<string, string[]>();
	const preparedFromRows = new HashMap<string, string[]>();
	// A reused module's tree decoded in this phase gives its C facts as factInlineDecls would have taken them from it.
	const treeForC = (path: string, why: string): Node => {
		const wasDeferred = analysedDeferred.has(path);
		const tree = analysedTreeOf(path, why);
		if (wasDeferred) {
			factInlineDecls(emissionFacts, tree);
			prepareTreeForEmission(tree, processed[processedAt.get(path)![0]].ctx);
		}
		return tree;
	};
	for (const p of processed) {
		if (analysedDeferred.has(p.modPath)) {
			const rows = lateRows.has(p.modPath) ? lateRows.get(p.modPath)!.get("inline") : null;
			const held = rows == null ? null : factHeldInline(emissionFacts, rows!, (name: string, key: string): Symbol | null => unitSymOf(p.modPath, name, key));
			if (held != null) {
				for (const sym of held!) inlineHeldAt.set(sym, p.modPath);
				continue;
			}
			analysedTreeOf(p.modPath, rows == null ? "C facts: no stored rows" : "C facts: a row names no symbol of its unit");
		}
		const tree = loweredByPath.get(p.modPath)!;
		factInlineDecls(emissionFacts, tree);
		if (lateMods.length > 0 || rowsOracle) inlineRowsOf.set(p.modPath, inlineFactRows(tree));
		if (rowsOracle && reuse!.loaded.has(p.modPath)) sameStoredRows(p.modPath, "inline", inlineRowsOf.get(p.modPath)!);
	}
	if (greenCountOn()) noteGreenTrees("factInlineDecls", reuse!, processed.filter((p: ProcessedModule): boolean => p.program != null).map((p: ProcessedModule): string => p.modPath));
	if (opts.isHcr) {
		for (const p of processed) {
			if (aliveSetHasModule(aliveSet, p.modPath) && !hcrModulePaths.includes(p.modPath)) factCoreUnit(emissionFacts, p.modPath);
		}
	}
	flowStop("c.inline", fInline);
	const fPrepare = flowStart();
	setConcurrentTypeQueries(true);
	const claimPaths: string[] = [];
	const claimWrites: string[][] = [];
	const claimAlive: string[] = [];
	const declsAliveText = (syms: (Symbol | null)[]): string => lowerDigest(syms.map((sym: Symbol | null): string => sym == null ? "-" : aliveSetHasSym(aliveSet, sym) ? "1" : "0").join(""));
	const claimsHeldAlive = (modPath: string, now: string): boolean => {
		const held = lateRows.has(modPath) ? lateRows.get(modPath)!.get(CLAIMS_ALIVE) : null;
		return held != null && held.length == 1 && held[0] == now;
	};
	try {
		for (const p of processed) {
			if (!aliveSetHasModule(aliveSet, p.modPath)) continue;
			const prepared = session.keep ? session.prepareMemos.get(p.modPath) : null;
			let writes: string[];
			const heldDecls = storedReach != null && analysedDeferred.has(p.modPath) ? storedReach.decls.get(p.modPath) ?? null : null;
			let aliveNow = heldDecls != null ? declsAliveText(heldDecls.syms) : "";
			const heldClaims = heldDecls != null && lateRows.has(p.modPath) && claimsHeldAlive(p.modPath, aliveNow) ? lateRows.get(p.modPath)!.get("claims") : null;
			if (prepared != null && prepared.program == p.program && prepared.alive == aliveKey) {
				writes = prepared.writes;
				replayCModuleEmission(aliveSet, emissionFacts, writes, p.ctx);
			} else if (heldClaims != null) {
				writes = heldClaims!.filter((row: string): boolean => row.startsWith("q\t"));
				replayCModuleEmission(aliveSet, emissionFacts, writes, p.ctx);
				preparedFromRows.set(p.modPath, writes);
			} else {
				const program = treeForC(p.modPath, "prepare: no stored claim rows");
				emissionFacts.writes = [];
				if (greenCountOn() && reuse!.loaded.has(p.modPath)) noteGreen("green.tree.prepare", 1);
				prepareCModuleEmission(program, p.ctx, p.modPath, aliveSet, emissionFacts);
				if (lowerRowsOn()) aliveNow = declsAliveText(topDeclSyms(program));
				const recorded = emissionFacts.writes;
				writes = recorded != null ? recorded : [];
				emissionFacts.writes = null;
				if (rowsOracle && reuse!.loaded.has(p.modPath)) {
					const held = lateRows.has(p.modPath) && claimsHeldAlive(p.modPath, declsAliveText(topDeclSyms(program))) ? lateRows.get(p.modPath)!.get("claims") : null;
					if (held != null) {
						const stored = held!.filter((row: string): boolean => row.startsWith("q\t")).sort();
						const now = writes.filter((row: string): boolean => row.startsWith("q\t")).sort();
						if (stored.join("\n") != now.join("\n")) throw new Error(`internal: ${p.modPath} stored ${stored.length} claim rows, the walk of its tree prepares ${now.length}: first stored '${stored.length > 0 ? stored[0] : ""}', first walked '${now.length > 0 ? now[0] : ""}'`);
					}
				}
				if (session.keep) session.prepareMemos.set(p.modPath, { program: p.program, alive: aliveKey, writes });
			}
			if (lowerRowsOn()) {
				claimPaths.push(p.modPath);
				claimWrites.push(writes);
				claimAlive.push(aliveNow != "" ? aliveNow : p.program != null ? declsAliveText(topDeclSyms(p.program)) : "-");
			}
		}
		if (session.keep) sealEmissionTrace(emissionFacts);
		if (greenCountOn()) noteGreenTrees("claimRows", reuse!, claimPaths.filter((path: string): boolean => !preparedFromRows.has(path)));
		if (lowerRowsOn()) {
			const fClaims = flowStart();
			checkClaimRows(emissionFacts, claimPaths, claimWrites);
			for (let i = 0; i < claimPaths.length; i += 1) recordUnitFacts(CLAIMS_ALIVE, claimPaths[i], [claimAlive[i]]);
			flowStop("c.claimRows", fClaims);
		}
		if (lateMods.length > 0) {
			const fLate = flowStart();
			const rowsRecorded = new HashSet<string>();
			for (const late of lateMods) {
				if (!rowsRecorded.has(late.modPath)) {
					rowsRecorded.add(late.modPath);
					recordUnitFacts("topDecls", late.modPath, topDeclRows(loweredByPath.get(late.modPath)!));
					recordUnitFacts("inline", late.modPath, inlineRowsOf.get(late.modPath) ?? []);
				}
				late.facts = producedFactsOf(late.modPath).filter((list: string[]): boolean => LATE_FACT_KINDS.includes(list[0]));
			}
			const lateLine = writeLoweredALate(loweredUnitsDir(), lateMods, aMode == "check");
			flowStop("c.aUnits.late", fLate);
			if (opts.showTime) console.log(`    ${lateLine}`);
		}
		flowStop("c.prepare", fPrepare);
		const fBind = flowStart();
		if (opts.isHcr) bindHcrUnits(opts, graph, hcrModules, processed, aliveSet, emissionFacts, gcModeOf(opts.gcMode) == GcMode.Drc, hcrStorage, session, aliveKey);
		flowStop("c.bind", fBind);
	} catch (e) {
		setConcurrentTypeQueries(false);
		throw e;
	}
	const emissionJobs: ModuleEmissionJob[] = [];
	for (const p of processed) {
		if (!aliveSetHasModule(aliveSet, p.modPath)) continue;
		emissionJobs.push({ slot: emissionJobs.length, program: p.program, ctx: p.ctx, modPath: p.modPath, weight: p.program != null ? p.program.location.endLine : 0 });
	}
	const stored = new HashMap<string, EmittedRecord>();
	const cd = cacheDir(opts.cacheState);
	const sideFlagsOf = (modPath: string): string => !hcrImages ? allFlags : hcrModulePaths.includes(modPath) ? imageFlags : coreFlags;
	const moduleFlagsOf = (modPath: string, sideFlags: string): string => {
		let modFlags = appendFlag(sideFlags, quoteCcArg(`-iquote${dirname(modPath)}`));
		modFlags = appendFlag(modFlags, quoteCcArg(`-iquote${cd}`));
		// Per-module MS→.c: add -I<projectRoot> only for user modules (paths
		// under projectRoot, not under compilerRoot). Stdlib modules get
		// stable command text so ccache can dedupe across projects.
		const upFlag = userProjectFlag(opts.system, modPath, opts.projectRoot, resolveRuntimeDir());
		if (upFlag != "") modFlags = appendFlag(modFlags, upFlag);
		return modFlags;
	};
	const recordObjects = new HashMap<string, string>();
	const reuseEmits = unitsMode == "rw" && emittedReuseOn();
	const verifyTaken = loweredAProbeVerifyOn() || env.get("MSC_IC_VERIFY") == "1";
	if (emittedKeys.size > 0 && (emittedProbeOn() || reuseEmits)) {
		const fProbe = flowStart();
		const probePrograms: Node[] = [];
		const probePaths: string[] = [];
		const probeMods: EmittedToWrite[] = [];
		for (const job of emissionJobs) {
			const key = emittedKeys.get(job.modPath) ?? "";
			if (key == "") continue;
			probePrograms.push(job.program);
			probePaths.push(job.modPath);
			const m = new EmittedToWrite();
			m.modPath = job.modPath;
			m.key = key;
			m.rawSource = findModule(graph, job.modPath)!.rawSource;
			m.program = job.program;
			probeMods.push(m);
		}
		const fIndex = flowStart();
		const probe = buildEmitProbe(emissionFacts, aliveSet, probePrograms, probePaths, false, opts.isHcr);
		probe.verify = verifyTaken;
		for (const path of probePaths) {
			const unitTree = unitTrees.get(path);
			if (unitTree != null) probe.unitTrees.set(path, unitTree);
			if (reuse == null || !reuse.loaded.has(path)) continue;
			const open = reuse.opened.get(path);
			if (open == null) throw new Error(`internal: ${path} is read from its stored unit, yet no decoded unit of it is held for the emitted-record probe`);
			standOnUnit(probe, path, open.u.objs.syms, open.u.objs.types);
		}
		flowStop("emitted.probe.index", fIndex);
		const answers = probeEmittedRecords(loweredUnitsDir(), probeMods, probe, loweredConfigText(opts), compilerStamp(opts.cacheState), reuseEmits);
		if (greenCountOn()) noteGreenTrees("emittedProbe", reuse!, probe.treesWalked);
		if (emittedProbeOn()) for (const line of answers.lines) console.log(line);
		const fTake = flowStart();
		let textBytes = 0;
		for (const m of probeMods) {
			const record = answers.records.get(m.modPath);
			if (record == null) continue;
			if (!opts.emitC && icVerifyDump == "") {
				const modFlags = moduleFlagsOf(m.modPath, sideFlagsOf(m.modPath));
				const baseFp = moduleCompileFpOf(opts.cacheState, record.textHash, fullCompileCmd(opts.ccCompiler, opts.mode, modFlags, opts.ccBinary));
				const modFp = moduleObjectFp(opts.cacheState, m.modPath, baseFp);
				let object = isCCodeCached(opts.cacheState, m.modPath, modFp) ? stableOFileFp(opts.cacheState, m.modPath, modFp) : "";
				if (object == "") {
					const storeKey = objectStoreKey(moduleStoreSourceOf(record.textHash, record.textBytes), opts.ccCompiler, opts.ccBinary, false, opts.mode, modFlags);
					if (storeKey != "") object = restoreModuleObject(opts.cacheState, m.modPath, baseFp, storeKey, headerSearch(opts.cacheState, opts.ccCompiler, opts.ccBinary, false, opts.mode, modFlags));
				}
				if (object != "") {
					recordObjects.set(m.modPath, object);
					stored.set(m.modPath, record);
					continue;
				}
			}
			const why = takeEmittedText(loweredUnitsDir(), m, loweredConfigText(opts), compilerStamp(opts.cacheState), record);
			if (why != "") {
				answers.misses.set(why, (answers.misses.get(why) ?? 0) + 1);
				continue;
			}
			textBytes += record.code.byteLength;
			stored.set(m.modPath, record);
		}
		flowStop("emitted.take", fTake);
		flowTally("emitted.objects.byRecord", recordObjects.size);
		flowTally("emitted.text.bytes", textBytes);
		if (opts.showTime) {
			const why: string[] = [];
			for (const reason of answers.misses.keys()) why.push(`${reason} ${answers.misses.get(reason)}`);
			for (const modPath of stored.keys()) console.log(`emitted unit: reused ${modPath}`);
			for (const modPath of recordObjects.keys()) console.log(`emitted unit: object by record ${modPath}`);
			for (const modPath of probe.treeFree) if (stored.has(modPath)) console.log(`emitted unit: decided without its tree ${modPath}`);
			console.log(`    emitted reuse: ${stored.size} of ${probeMods.length} modules take their stored record, ${recordObjects.size} of them with their object and no read of their C text, ${stored.size - recordObjects.size} with ${textBytes} bytes of C text read${why.length > 0 ? `; refused: ${why.join(", ")}` : ""}`);
			console.log(`    ${hitSourcesLine(probe)}`);
		}
		flowStop("emitted.probe", fProbe);
	}
	const emitStart = performance.now();
	const emitWidth: int32 = opts.emitJobs < 1 ? emissionJobs.length : opts.emitJobs;
	const imagePaths: string[] = [];
	for (const module of hcrModules) imagePaths.push(module.modulePath);
	imagePaths.sort();
	const emitKey = `${aliveKey}|${emissionFacts.trace}|${imagePaths.join(",")}`;
	if (analysedDeferred.size > 0 || inlineHeldAt.size > 0) {
		const fWanted = flowStart();
		const scan: Node[] = [];
		for (let ji = 0; ji < emissionJobs.length; ji += 1) {
			const job = emissionJobs[ji];
			if (stored.has(job.modPath) && !verifyTaken) continue;
			if (analysedDeferred.has(job.modPath)) {
				const tree = treeForC(job.modPath, "emit: its stored C record is not taken");
				const replayed = preparedFromRows.get(job.modPath);
				if (replayed != null) {
					emissionFacts.writes = [];
					prepareCModuleEmission(tree, job.ctx, job.modPath, aliveSet, emissionFacts);
					const now = emissionFacts.writes!.filter((row: string): boolean => row.startsWith("q\t")).sort();
					emissionFacts.writes = null;
					const held = [...replayed!].sort();
					if (now.join("\n") != held.join("\n")) throw new Error(`internal: ${job.modPath} prepares to other claims than its stored claim rows: tree ${now.length} rows, stored ${held.length}`);
				}
				emissionJobs[ji] = { slot: job.slot, program: tree, ctx: job.ctx, modPath: job.modPath, weight: tree.location.endLine };
			}
			scan.push(emissionJobs[ji].program);
		}
		const placed = emissionFacts.placedInstances;
		const wantBody = (sym: Symbol | null): void => {
			if (sym == null) return;
			const bodies = [sym!, ...(placed != null ? [placedInstanceOf(placed!, sym!)] : [])];
			for (const s of bodies) {
				const home = inlineHeldAt.get(s);
				if (home == null) continue;
				inlineHeldAt.delete(s);
				treeForC(home!, "emit: an @inline body is copied");
				const decl = emissionFacts.inlineDecls.get(s);
				if (decl == null) throw new Error(`internal: ${home} stores the @inline routine '${s.name}', and its decoded tree declares no body of it`);
				scan.push(decl!);
			}
		};
		const visit = (node: Node): void => {
			const sym = node.resolvedSym;
			if (sym != null) {
				wantBody(sym);
				wantBody(sym.ctorRoutine);
			}
			forEachChild(node, visit);
		};
		while (scan.length > 0 && inlineHeldAt.size > 0) visit(scan.pop()!);
		flowStop("emitted.decode.wanted", fWanted);
	}
	const freshJobs: ModuleEmissionJob[] = [];
	const freshSlots: int32[] = [];
	const reusedEmits = new HashSet<string>();
	for (const job of emissionJobs) {
		const memo = session.keep && emissionFacts.hcrCoreUnits.has(job.modPath) ? session.emitMemos.get(job.modPath) : null;
		if ((stored.has(job.modPath) && !verifyTaken) || (memo != null && memo.program == job.program && memo.key == emitKey)) {
			freshSlots.push(-1);
			continue;
		}
		freshSlots.push(freshJobs.length as int32);
		freshJobs.push({ slot: freshJobs.length as int32, program: job.program, ctx: job.ctx, modPath: job.modPath, weight: job.weight });
	}
	if (greenCountOn()) noteGreenTrees("emit", reuse!, freshJobs.map((job: ModuleEmissionJob): string => job.modPath));
	flowTally("emit.modules", freshJobs.length);
	if (opts.isHcr) flowTally("emit.coreModules", freshJobs.filter((job: ModuleEmissionJob): boolean => emissionFacts.hcrCoreUnits.has(job.modPath)).length);
	let freshResults: ModuleEmissionResult[] = [];
	const fEmit = flowStart();
	try {
		freshResults = emitModulesBounded(freshJobs, aliveSet, emissionFacts, graph.dispatchRegistry.generatedProcs, emitWidth, false, opts.isHcr ? entryPath : "");
	} finally {
		setConcurrentTypeQueries(false);
	}
	flowStop("c.emit", fEmit);
	const emissionResults: ModuleEmissionResult[] = [];
	for (let ei = 0; ei < emissionJobs.length; ei += 1) {
		const job = emissionJobs[ei];
		if (freshSlots[ei] >= 0) {
			const fresh = freshResults[freshSlots[ei]];
			fresh.slot = ei as int32;
			const taken = stored.get(job.modPath);
			if (taken != null && fresh.completed && fresh.failure == "" && fresh.output.errors.length == 0 && (hashContent(fresh.output.code) != taken.textHash || `${fresh.output.code.byteLength}` != taken.textBytes || fresh.output.hasDatInit != taken.hasDatInit || fresh.output.hasInit != taken.hasInit || fresh.output.hasDeinit != taken.hasDeinit || fresh.output.immortalizes != taken.immortalizes || fresh.output.testsErrorFlag != taken.testsErrorFlag)) {
				throw new Error(`internal: ${job.modPath} took its stored C record, and emitting it gives other C (${hashContent(fresh.output.code)} ${fresh.output.code.byteLength} bytes, the record ${taken.textHash} ${taken.textBytes})`);
			}
			emissionResults.push(fresh);
			if (session.keep && emissionFacts.hcrCoreUnits.has(job.modPath) && fresh.completed && fresh.failure == "" && fresh.output.errors.length == 0) {
				session.emitMemos.set(job.modPath, { program: job.program, key: emitKey, output: copyModuleOutput(fresh.output), compileCmd: "", baseFp: "" });
			}
			continue;
		}
		const reused = new ModuleEmissionResult();
		reused.slot = ei as int32;
		const record = stored.get(job.modPath);
		if (record != null) {
			reused.output = new CModuleOutput();
			reused.output.code = record.code;
			reused.output.modulePath = job.modPath;
			reused.output.hasDatInit = record.hasDatInit;
			reused.output.hasInit = record.hasInit;
			reused.output.hasDeinit = record.hasDeinit;
			reused.output.immortalizes = record.immortalizes;
			reused.output.testsErrorFlag = record.testsErrorFlag;
		} else {
			reused.output = copyModuleOutput(session.emitMemos.get(job.modPath)!.output);
		}
		reused.completed = true;
		emissionResults.push(reused);
		reusedEmits.add(job.modPath);
	}
	if (emitOracleOn()) {
		for (let ei = 0; ei < emissionJobs.length; ei += 1) {
			const emitted = emissionResults[ei];
			if (emitted.completed && emitted.failure == "" && emitted.output.errors.length == 0 && !reusedEmits.has(emissionJobs[ei].modPath)) recordEmitOracle(emissionJobs[ei].modPath, emissionJobs[ei].program, emitted.output.code, emitted.output.reads);
		}
	}
	let codegenTime: float64 = performance.now() - emitStart;
	if (flowsEnabled()) {
		let emitWorkMs: float64 = 0;
		for (const emitted of emissionResults) emitWorkMs = emitWorkMs + (emitted.finished - emitted.started);
		flowAddMs("emit.module", emitWorkMs);
	}
	if (opts.showTime) {
		console.log(`    emit workers=${emitWidth} overlap=${emissionOverlapped(emissionResults)}`);
		let emitWork: float64 = 0;
		let emitLongest: float64 = 0;
		let emitLongestPath = "";
		for (let eti = 0; eti < emissionResults.length; eti += 1) {
			const spent = emissionResults[eti].finished - emissionResults[eti].started;
			emitWork = emitWork + spent;
			if (spent > emitLongest) {
				emitLongest = spent;
				emitLongestPath = emissionJobs[eti].modPath;
			}
		}
		console.log(`    emit work=${emitWork}ms longest=${emitLongest}ms ${emitLongestPath}`);
		if (greenCountOn()) console.log(`    ${greenCountsLine()}`);
	}
	if (deferAnalysed && (opts.showTime || env.get("MSC_LOWER_UNITS_LIST") == "1")) {
		const why: string[] = [];
		let n = 0;
		for (const [reason, count] of analysedDecodedFor) {
			why.push(`${reason} ${count}`);
			n += count;
		}
		why.sort();
		console.log(`    analysed trees of reused modules decoded: ${n} of ${reuse!.loaded.size}${n > 0 ? ` (${why.join(", ")})` : ""}`);
	}
	let emissionFailed = false;
	for (let eri = 0; eri < emissionResults.length; eri += 1) {
		const result = emissionResults[eri];
		if (!result.completed) continue;
		const modPath = emissionJobs[eri].modPath;
		if (result.failure != "") {
			printError(opts, `${modPath}: ${result.failure}`);
			emissionFailed = true;
		}
		for (const diagnostic of result.output.errors) {
			printError(opts, `${modPath}: ${diagnostic.message}`);
			emissionFailed = true;
		}
	}
	if (emissionFailed) throw new Error(BUILD_STOPPED);
	if (emittedKeys.size > 0) {
		const eMods: EmittedToWrite[] = [];
		for (let ei = 0; ei < emissionJobs.length; ei += 1) {
			const out = emissionResults[ei].output;
			const key = emittedKeys.get(emissionJobs[ei].modPath) ?? "";
			if (key == "" || !emissionResults[ei].completed || stored.has(emissionJobs[ei].modPath)) continue;
			const m = new EmittedToWrite();
			m.modPath = emissionJobs[ei].modPath;
			m.key = key;
			m.rawSource = findModule(graph, m.modPath)!.rawSource;
			m.code = out.code;
			m.hasDatInit = out.hasDatInit;
			m.hasInit = out.hasInit;
			m.hasDeinit = out.hasDeinit;
			m.immortalizes = out.immortalizes;
			m.testsErrorFlag = out.testsErrorFlag;
			m.reads = out.reads.slice();
			m.readsRecorded = emitReadsOn();
			if (m.readsRecorded) {
				m.reads.push(emittedTreeRow(emissionJobs[ei].program));
				const unitTree = unitTrees.get(m.modPath);
				if (unitTree != null) m.reads.push(emittedUnitTreeRow(unitTree));
			}
			eMods.push(m);
		}
		const fRecords = flowStart();
		const eLine = writeEmittedRecords(loweredUnitsDir(), eMods, loweredConfigText(opts), compilerStamp(opts.cacheState));
		flowStop("c.records", fRecords);
		if (opts.showTime) console.log(`    ${eLine}`);
	}
	for (const p of processed) {
		p.program = null as unknown as Node;
		p.ctx = null as unknown as CheckerContext;
	}
	let clangTime: float64 = 0;
	let compiled = 0;
	let modulesRecompiled = 0;
	const recompiledModulePaths: string[] = [];
	const moduleOutputs: CModuleOutput[] = [];
	const oSlots: string[][] = [];
	oSlots.push(oFiles);
	const cJobs: ModuleCompileJob[] = [];
	const moduleSlots: int32[] = [];
	for (let emitIndex = 0; emitIndex < emissionJobs.length; emitIndex += 1) {
		const p = emissionJobs[emitIndex];
		if (opts.verbose) verboseLog(`codegen ${p.modPath}`);

		const output = emissionResults[emitIndex].output;
		const cCode = output.code;
		output.code = "";
		moduleOutputs.push(output);
		dumpForVerify(opts, mangleModuleName(buildModuleNameRoots(), p.modPath), cCode);

		const sideFlags = sideFlagsOf(p.modPath);
		// Process @compile("foo.c") directives
		const nativeStd = hcrImages && isUnder(p.modPath, config.stdPath);
		const sourceModule = findModule(graph, p.modPath);
		const nativeCore = nativeStd && (hcrCore.includes(p.modPath)
			|| (sourceModule != null && sourceModule.stdPrelude));
		const nativeFlags = nativeCore ? coreFlags
			: nativeStd ? appendFlag(allFlags, "-DMS_HCR_CORE") : sideFlags;
		const fDirectives = flowStart();
		const compileObjs = processCompileDirectives(opts, p.ctx.compileDirectives, dirname(p.modPath), includePaths, nativeFlags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose, opts.targetOs, opts.projectRoot, resolveRuntimeDir());
		flowStop("c.directives", fDirectives);
		moduleSlots.push(oSlots.length);
		if (nativeCore) {
			for (const object of compileObjs) oSlots[0].push(object);
			oSlots.push([]);
		} else {
			oSlots.push(compileObjs);
		}

		const recordObject = recordObjects.get(p.modPath);
		const fUnit = flowStart();
		if (opts.emitC) {
			// Flat, mangled filename keeps every module's C inside out/ — a
			// path-relative name climbs `..` out of out/ for stdlib/runtime
			// modules and drops generated C beside the source tree. The C is
			// linked by symbol (dispatcher calls <mangled>__Init000), so the
			// filename is free to be flat.
			const emitDir = emitDirOf(opts);
			ensureDir(emitDir);
			const emitPath = `${emitDir}/${mangleModuleName(buildModuleNameRoots(), p.modPath)}.c`;
			writeOutput(opts, emitPath, cCode);
			printDiag(`${green("  Wrote")} ${bold(emitPath)}`);
		} else if (recordObject != null) {
			oSlots.push([recordObject]);
			if (opts.verbose) verboseLog(`  record ${p.modPath}`);
		} else {
			const modFlags = moduleFlagsOf(p.modPath, sideFlags);
			const compileCmd = fullCompileCmd(opts.ccCompiler, opts.mode, modFlags, opts.ccBinary);
			const emitMemo = session.keep ? session.emitMemos.get(p.modPath) : null;
			const reuseFp = emitMemo != null && reusedEmits.has(p.modPath) && emitMemo.compileCmd == compileCmd;
			const baseFp = reuseFp ? emitMemo!.baseFp : moduleCompileFp(opts.cacheState, cCode, compileCmd);
			if (emitMemo != null && !reuseFp && emitMemo.program == p.program) {
				emitMemo.compileCmd = compileCmd;
				emitMemo.baseFp = baseFp;
			}
			const modFp = moduleObjectFp(opts.cacheState, p.modPath, baseFp);
			const oFile = stableOFileFp(opts.cacheState, p.modPath, modFp);
			if (session.keep && opts.isHcr && hcrModulePaths.includes(p.modPath)) {
				_hcrWarmJobs.push({ cFile: stableCFileFp(opts.cacheState, p.modPath, moduleStoreSource(cCode)), oFile, modPath: p.modPath, flags: modFlags, fp: modFp, baseFp, depFile: moduleDepFile(opts.cacheState, p.modPath, baseFp), cacheKey: "", slot: -1 });
			}

			const cached = isCCodeCached(opts.cacheState, p.modPath, modFp);
			const storeKey = cached ? "" : objectStoreKey(moduleStoreSource(cCode), opts.ccCompiler, opts.ccBinary, false, opts.mode, modFlags);
			const stored = storeKey == "" ? "" : restoreModuleObject(opts.cacheState, p.modPath, baseFp, storeKey, headerSearch(opts.cacheState, opts.ccCompiler, opts.ccBinary, false, opts.mode, modFlags));
			if (cached) {
				oSlots.push([oFile]);
				if (opts.verbose) verboseLog(`  cached ${p.modPath}`);
			} else if (stored != "") {
				oSlots.push([stored]);
				if (opts.verbose) verboseLog(`  stored ${p.modPath}`);
			} else {
				// Write only .c source BEFORE compile (always — debuggable).
				// Defer fingerprint (.cfp) until after successful compile so a
				// failed zig cc doesn't leave a false cache hit for the next run.
				const sourceFp = moduleStoreSource(cCode);
				writeCSource(opts.cacheState, p.modPath, sourceFp, cCode);
				const cFile = stableCFileFp(opts.cacheState, p.modPath, sourceFp);
				if (opts.verbose) verboseLog(`  cc ${cFile} → ${oFile}`);
				oSlots.push([]);
				cJobs.push({ cFile, oFile, modPath: p.modPath, flags: modFlags, fp: modFp, baseFp, depFile: moduleDepFile(opts.cacheState, p.modPath, baseFp), cacheKey: "", slot: oSlots.length - 1, storeKey });
				modulesRecompiled = modulesRecompiled + 1;
				recompiledModulePaths.push(p.modPath);
			}
		}
		flowStop(opts.emitC ? "c.write" : "c.objects", fUnit);
		compiled = compiled + 1;
		// Release per-module AST + context after codegen so DRC can free memory.
		// Without this, all 250 module ASTs stay alive (~20GB for self-compile).
		p.program = null as unknown as Node;
		p.ctx = null as unknown as CheckerContext;
	}
	flowTally("cc.modules", modulesRecompiled);
	const fPlan = flowStart();

	// Filter load order to alive modules only (module-level DCE).
	// Dead modules have no codegen output — dispatcher must not call their init functions.
	let aliveModules: string[] = [];
	for (const mp of evaluationOrder(graph, graph.loadOrder)) {
		if (aliveSetHasModule(aliveSet, mp)) {
			aliveModules.push(mp);
		}
	}
	const dynamicPlan = planDynamicModules(graph, entryPath, aliveModules, config.stdPath);
	for (const mp of asyncBodies) dynamicPlan.topLevelAwait.add(mp);

	flowStop("c.plan", fPlan);
	// Skip link step if --emit=c (only writing C source files)
	if (opts.emitC) flowStop("phase.C", fC);
	if (opts.emitC && opts.isHcr) {
		const emitDir = emitDirOf(opts);
		const coreModules: string[] = [];
		for (const mp of aliveModules) {
			if (!hcrModulePaths.includes(mp)) coreModules.push(mp);
		}
		const coreSource = genHcrCoreDispatcher(coreModules, moduleOutputs, dynamicPlan);
		dumpForVerify(opts, "_hcrcore", coreSource);
		writeOutput(opts, `${emitDir}/_hcrcore.c`, coreSource);
		printDiag(`${green("  Wrote")} ${bold(`${emitDir}/_hcrcore.c`)}`);
		for (const mp of hcrModulePaths) {
			const output = moduleOutputFor(moduleOutputs, mp);
			if (output == null) continue;
			const imagePath = `${emitDir}/_hcrimage_${mangleModuleName(buildModuleNameRoots(), mp)}.c`;
			const imageSource = genHcrImageDispatcher(output, mp == entryPath, dynamicPlan);
			dumpForVerify(opts, `_hcrimage_${mangleModuleName(buildModuleNameRoots(), mp)}`, imageSource);
			writeOutput(opts, imagePath, imageSource);
			printDiag(`${green("  Wrote")} ${bold(imagePath)}`);
		}
		printDiag(success(`Emitted ${compiled + 1 + hcrModulePaths.length} C module(s)`));
		if (opts.showTime) printTiming("emitted", t0);
		session.lastBuilt = true;
		return BuildStatus.Built;
	}
	if (opts.emitC) {
		// Also emit dispatcher (MsMain + entry point)
		const dispatcher = genProjectDispatcher(
			aliveModules,
			entryPath,
			opts.targetOs,
			opts.appMode == "lib" || opts.appMode == "staticlib",
			moduleOutputs,
			dynamicPlan,
		);
		const emitDir = emitDirOf(opts);
		const dispPath = `${emitDir}/_dispatch.c`;
		dumpForVerify(opts, "_dispatch", dispatcher);
		writeOutput(opts, dispPath, dispatcher);
		printDiag(`${green("  Wrote")} ${bold(dispPath)}`);
		printDiag(success(`Emitted ${compiled + 1} C module(s)`));
		if (opts.genDeps) {
			const depsDir = outDirForMode(opts.mode);
			writeDepsFile(opts, graph, entryPath, depsDir);
		}
		if (opts.showTime) printTiming("emitted", t0);
		session.lastBuilt = true;
		return BuildStatus.Built;
	}

	// Its .o IS content-keyed though: two concurrent builds of different
	// configs (drc vs orc emit different teardown in the dispatcher TU) must
	// not rename over each other's object right before the other's link —
	// that linked an orc dispatcher into a drc build (undefined msOrcCollect).
	const fDispatch = flowStart();
	const hcrImageSlots: int32[] = [];
	let hcrCoreSlot: int32 = -1;
	let dispatcherSource = "";
	let dispatcherSlot: int32 = -1;
	if (hcrImages) {
		const coreModules: string[] = [];
		for (const mp of aliveModules) {
			if (!hcrModulePaths.includes(mp)) coreModules.push(mp);
		}
		pushDispatcherJob(cJobs, oSlots, "_hcrcore", genHcrCoreDispatcher(coreModules, moduleOutputs, dynamicPlan), coreFlags, opts);
		hcrCoreSlot = oSlots.length - 1;
		for (const mp of hcrModulePaths) {
			const output = moduleOutputFor(moduleOutputs, mp);
			if (output == null) {
				printErrorOut(opts, `internal: HCR module '${mp}' produced no C output`);
				throw new Error(BUILD_STOPPED);
			}
			pushDispatcherJob(cJobs, oSlots, `_hcrimage_${mangleModuleName(buildModuleNameRoots(), mp)}`, genHcrImageDispatcher(output, mp == entryPath, dynamicPlan), imageFlags, opts);
			hcrImageSlots.push(oSlots.length - 1);
		}
	} else {
		if (opts.verbose) verboseLog("generating dispatcher");
		dispatcherSource = genProjectDispatcher(
			aliveModules,
			entryPath,
			opts.targetOs,
			opts.appMode == "lib" || opts.appMode == "staticlib",
			moduleOutputs,
			dynamicPlan,
		);
		dispatcherSlot = oSlots.length;
		pushDispatcherJob(cJobs, oSlots, "_dispatch", dispatcherSource, allFlags, opts);
	}

	flowStop("c.dispatch", fDispatch);
	// DISPATCH + COLLECT — parallel cc over the runtime thread pool, publish
	// results in input order from the main thread. Dispatcher failure is fatal
	// (as before); module failures print and fall through to the linker so the
	// serial path's behavior is preserved.
	const tCl = performance.now();
	const cCodes = dispatchCompileJobs(opts.cacheState, cJobs, opts.mode, opts.ccCompiler, opts.ccBinary, cJobs.length <= PLANNED_COMPILE_JOBS);
	clangTime = performance.now() - tCl;
	flowAddMs("cc", clangTime);
	let moduleCompileFailed = false;
	let cji = 0;
	while (cji < cJobs.length) {
		const cj = cJobs[cji];
		const code = cCodes[cji];
		if (code == 0) {
			const dirs = headerSearch(opts.cacheState, opts.ccCompiler, opts.ccBinary, false, opts.mode, cj.flags);
			const published = cj.fp != "" ? publishModuleObject(opts.cacheState, cj.modPath, cj.baseFp, cj.cFile, cj.oFile, cj.fp, dirs) : cj.oFile;
			if (cj.cacheKey != "") writeCompileFingerprintFp(opts.cacheState, cj.cacheKey, cj.baseFp);
			if (cj.storeKey != "" && !driverPlansOn()) {
				publishToStore(opts.cacheState, cj.storeKey, published, cj.depFile, cj.cFile, dirs, []);
			}
			oSlots[cj.slot] = [published];
		} else if (cj.modPath == "") {
			printError(opts, `compile failed for dispatcher ${dim(`(exit ${code})`)}`);
			throw new Error(BUILD_STOPPED);
		} else {
			invalidateCompileCache(opts.cacheState, cj.modPath, cj.fp);
			printError(opts, `compile failed for ${cj.modPath} ${dim(`(exit ${code})`)}`);
			moduleCompileFailed = true;
		}
		cji = cji + 1;
	}
	if (moduleCompileFailed) throw new Error(BUILD_STOPPED);
	flowStop("phase.C", fC);
	if (opts.showTime) {
		printTiming("phase C (codegen+compile)", tC);
		console.log(`    codegen: ${codegenTime}ms  clang: ${clangTime}ms`);
		if (objectMissSummary() != "") console.log(`    objectCache:${objectMissSummary()}`);
	}
	if (hcrImages) {
		const jobPaths: string[] = [];
		for (const job of emissionJobs) jobPaths.push(job.modPath);
		const tLink = performance.now();
		const relinkedPaths = linkHcrImages(oSlots, moduleSlots, jobPaths, hcrCoreSlot, hcrImageSlots, hcrModulePaths, hcrModules, entryPath, outBinary, allFlags, coreBaseFlags, opts);
		if (hcrBuildAbi != null) publishHcrBuildAbi(opts, hcrBuildAbi, relinkedPaths);
		writeProjectCache(opts.cacheState, projectDeps, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags, outputSidecars(opts, outBinary));
		if (opts.depFile != "") writeProjectDepFile(opts.cacheState, opts.depFile, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags);
		if (session.keep && cJobs.length <= PLANNED_COMPILE_JOBS) ensurePchs(opts.cacheState, cJobs, opts.mode, opts.ccCompiler, opts.ccBinary);
		if (opts.showTime) printTiming("phase D (link images)", tLink);
		printDiag(success(`Built ${compiled} module(s) → ${bold(outBinary)}`) + dim(` (+${hcrModulePaths.length} HCR images)`));
		session.lastBuilt = true;
		return BuildStatus.Built;
	}
	oFiles = [];
	for (const slot of oSlots) {
		for (const oFile of slot) oFiles.push(oFile);
	}

	// Link all .o files into final binary (or shared library for HCR)
	// Build link flags from global linkState (Set = deduplicated)
	let linkFlags = cliLinkFlags(allFlags, opts, false, [...globalLinkFlags()]);
	const externalLinkInputs = linkInputs(opts);
	for (const obj of externalLinkInputs) oFiles.push(obj);
	const outsideLinkInputs = externalLinkInputs.concat(registerLinkedFiles(opts.cacheState, linkFlags, opts.targetOs));

	// Link cache: skip re-link if all modules hit .c cache and link flags unchanged
	if (modulesRecompiled == 0 && isLinkCached(opts.cacheState, oFiles, outsideLinkInputs, linkFlags, outBinary, opts.ccCompiler, opts.ccBinary)) {
		if (opts.genDeps) {
			const depsDir = outDirForMode(opts.mode);
			ensureDir(depsDir);
			writeDepsFile(opts, graph, entryPath, depsDir);
		}
		if (hcrBuildAbi != null) publishHcrBuildAbi(opts, hcrBuildAbi, recompiledModulePaths);
		writeProjectCache(opts.cacheState, projectDeps, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags, outputSidecars(opts, outBinary));
		if (opts.depFile != "") writeProjectDepFile(opts.cacheState, opts.depFile, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags);
		printDiag(success(`Built ${compiled} module(s) → ${bold(outBinary)}`) + dim(" (link cached)"));
		if (opts.showTime) printTiming("built", t0);
		session.lastBuilt = true;
		return BuildStatus.Built;
	}

	const tD = performance.now();
	const fD = flowStart();

	// Emscripten: a wait from sync code suspends the wasm stack only through a sleep, a pending
	// timer or an operation the browser still owes (spawn runs inline here), so JSPI is linked
	// exactly when one of those runtime entries is reachable; a JSPI build does not load where
	// the browser lacks JSPI.
	if (opts.targetOs == "emcc" && !opts.wasmHalf && aliveSet.computed) {
		let suspends = false;
		for (const entry of ["msSleepMs", "msSleepAsync", "msSetTimeout", "msSetInterval", "msIoOpsAdd"]) {
			if (aliveSetImportsC(aliveSet, entry)) suspends = true;
		}
		if (suspends) {
			linkFlags = appendFlag(linkFlags, "-sJSPI");
			if (opts.verbose) verboseLog("  sleep or timer reachable → enabling JSPI");
		}
	}

	if (opts.verbose) verboseLog("linking → " + outBinary);
	const linkedAs = opts.appMode == "staticlib" ? "staticlib-localised" : opts.appMode;
	const storeKey = linkStorable(opts, outBinary, hcrBuildAbi != null) ? linkStoreKey(opts.cacheState.fileHashes, oFiles, linkFlags, opts.ccCompiler, opts.ccBinary, opts.mode, opts.targetOs, linkedAs, outBinary) : "";
	const restored = storeKey != "" && restoreLinked(opts.cacheState, storeKey, outBinary);
	if (restored) {
		if (opts.verbose) verboseLog("  restored the linked image from the store");
	} else if (opts.appMode == "staticlib") {
		const stageDir = `${outBinary}.objects`;
		const tag = `MsL${opts.mainPrefix != "" ? opts.mainPrefix : mangleModuleName(buildModuleNameRoots(), entryPath)}_`;
		const localised = localiseStaticObjects(oFiles, stageDir, tag, opts.mainPrefix, opts.targetOs, opts.cpuTarget);
		if (!localised.ok) {
			printError(opts, localised.error);
			throw new Error(BUILD_STOPPED);
		}
		const arRes = archiveStatic(localised.value, outBinary, opts.ccCompiler, opts.ccBinary);
		if (localised.value != oFiles) removeAll(stageDir);
		if (!arRes.ok) {
			printError(opts, `ar failed ${dim(`(exit ${arRes.error.exitCode})`)}`);
			if (arRes.error.errorOutput != "") printDiag(arRes.error.errorOutput);
			throw new Error(BUILD_STOPPED);
		}
	} else if (opts.targetOs == "solana") {
		let linkRes = linkSolana(opts, oFiles, outBinary, opts.ccBinary, opts.lto, opts.mode, opts.strip);
		if (!linkRes.ok && dispatcherSlot >= 0 && reportsSbfFrameOverflow(linkRes.error)) {
			printDiag(`${yellow("note")}: the entry frame overflowed with MsMain inlined; rebuilding MsMain out of line`);
			const retryJobs: ModuleCompileJob[] = [];
			const retrySlots: string[][] = [];
			pushDispatcherJob(retryJobs, retrySlots, "_dispatch", dispatcherSource, appendFlag(allFlags, SBF_MAIN_NOINLINE_FLAG), opts);
			const retryCodes = dispatchCompileJobs(opts.cacheState, retryJobs, opts.mode, opts.ccCompiler, opts.ccBinary, true);
			for (const code of retryCodes) {
				if (code != 0) {
					printError(opts, `compile failed for dispatcher ${dim(`(exit ${code})`)}`);
					throw new Error(BUILD_STOPPED);
				}
			}
			const retried = retryJobs.length > 0 ? retryJobs[0].oFile : retrySlots[0][0];
			const stale = oSlots[dispatcherSlot][0];
			oFiles = oFiles.map((o: string): string => o == stale ? retried : o);
			linkRes = linkSolana(opts, oFiles, outBinary, opts.ccBinary, opts.lto, opts.mode, opts.strip);
		}
		if (!linkRes.ok) {
			printError(opts, `SBF link failed ${dim(`(exit ${linkRes.error.exitCode})`)}`);
			if (linkRes.error.errorOutput != "") printDiag(linkRes.error.errorOutput);
			throw new Error(BUILD_STOPPED);
		}
	} else {
		const linkRes = linkObjects(oFiles, outBinary, linkFlags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.targetOs);
		if (!linkRes.ok) {
			printError(opts, `link failed ${dim(`(exit ${linkRes.error.exitCode})`)}`);
			if (linkRes.error.errorOutput != "") printDiag(linkRes.error.errorOutput);
			throw new Error(BUILD_STOPPED);
		}
	}
	if (hcrBuildAbi != null) publishHcrBuildAbi(opts, hcrBuildAbi, recompiledModulePaths);
	if (storeKey != "" && !restored) publishLinked(storeKey, outBinary);

	// Persist link cache after successful link
	writeLinkCache(opts.cacheState, oFiles, outsideLinkInputs, linkFlags, outBinary, opts.ccCompiler, opts.ccBinary, "", outputSidecars(opts, outBinary));

	if (opts.genDeps) {
		const depsDir = outDirForMode(opts.mode);
		writeDepsFile(opts, graph, entryPath, depsDir);
	}

	// Reference-aligned: writeJsonBuildInstructions — persist project cache after successful build
	writeProjectCache(opts.cacheState, projectDeps, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags, outputSidecars(opts, outBinary));
	if (opts.depFile != "") writeProjectDepFile(opts.cacheState, opts.depFile, outBinary, opts.ccCompiler, opts.ccBinary, opts.mode, buildIdentityFlags);

	if (opts.showTime) printTiming("phase D (link)", tD);
	flowStop("phase.link", fD);
	printDiag(success(`Built ${compiled} module(s) → ${bold(outBinary)}`) + (restored ? dim(" (link restored)") : ""));
	if (opts.showTime) printTiming("total", t0);
	session.lastBuilt = true;
	return BuildStatus.Built;
}

// ===== Test (C backend) =====
// Compiles all modules, suppresses user's main(), executes test binary.

export function cmdTest(filePath: string, opts: CliOptions): void {
	filePath = canonicalModulePath(opts.system, filePath);
	initCache(opts, trimRootList(opts));
	resetCompiledOFiles();
	registerCoreParsers();
	const t0 = performance.now();
	const fTotal = flowStart();
	// Same compiler resolution as cmdBuildC: a test build emits and links C with
	// the same flags, so it needs the same --cc normalization and the same
	// LTO capability resolution once the compiler is known — and the same
	// target-implied gc resolution, so the checker sees the mode the test
	// binary will actually be built with.
	resolveTargetGcMode(opts);
	resolveCC(opts, stampMemoRoot());
	resolveSanitizerCC(opts);
	setToolchainHeaderRoot(toolchainHeaderRoot(opts.ccCompiler, opts.ccBinary));
	resolveLto(opts);
	requirePreparedToolchain(opts);
	const config = buildResolverConfig(Target.C, opts);
// Reference parity: global hook ownership registry shared across all modules.
// Before the graph check: enum toString ops register during checking, and this resets the op table.
resetLiftedOps();
	setEmitEverywhere(false);
	const fGraph = flowStart();
	const check = createCheckSession(false, createHostRoutines(opts.system));
	observeCompileTime(check.routines, compileTimeObserver(opts.cacheState));
	const checkedGraph = loadAndCheckGraph(filePath, config, opts, check, opts.targetInfo, gcModeOf(opts.gcMode), true);
	const graph = checkedGraph.graph;
	flowStop("phase.graph", fGraph);
	const fA = flowStart();

	// Phase A: Parse → Check → Mono → Transform → Analyze all modules
	const processed: ProcessedModule[] = [];
	const transformedPrograms: Node[] = [];
	const transformedPaths: string[] = [];
	const bs = initCBuildState(opts);
	let allFlags = bs.allFlags;
	const includePaths = bs.includePaths;
	let oFiles: string[] = [];



	// Phase A1 — parse + check every module FIRST (no instance drain yet), so a generic
	// instance created while checking a dependent is routed to its OWNER module's program
	// (still untransformed) and re-checking its body fires generic-method monomorphization.
	// Per-module draining transforms the owner body before the dependent instantiates it,
	// losing the mono trigger (e.g. Signal_get<int32> never emitted → Signal_get void*).
	const checkedMods: { program: Node, ctx: CheckerContext, modPath: string, source: string }[] = [];
	const programByPath: HashMap<string, Node> = new HashMap<string, Node>();
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		// Same reuse as cmdBuildC: the graph-checker phase already ran the full
		// 3 passes and registered program+ctx. Re-checking here not only doubled
		// the build time, it dropped cross-module generic instances — those are
		// created once (instantiation is memoized), attached to the graph-check
		// program, and the discarded re-check never recreates them, so the owner
		// module's TU emits none of them.
		const checked = graphCheckedModule(checkedGraph, modPath, mod, opts);
		checked.ctx.errors = [];
		checkedMods.push({ program: checked.program, ctx: checked.ctx, modPath, source: mod.rawSource });
		programByPath.set(modPath, checked.program);
	}

	// Single drain after A1 — each pending generic instance goes to the program of the module that minted it.
	placePendingInstances(graph.dispatchRegistry.instantiation, (path: string): Node | null => programByPath.has(path) ? programByPath.get(path) : null, checkedModCtxs(checkedMods), false, true);

	// Phase A2 — validate → transform every module, then analyze → lower every module, so a callee is lowered before any caller is analyzed (instances now placed).
	const writeTables = createWriteSummaries(createRoutineDecls(), opts.isHcr ? [filePath] : [], graph.dispatchRegistry);
	const liftTables = createWriteSummaries(createRoutineDecls(), opts.isHcr ? [filePath] : [], graph.dispatchRegistry);
	liftTables.unloweredWritesAnything = true;
	const stagedTests: { cm: { program: Node, ctx: CheckerContext, modPath: string, source: string }, nativeCtx: TransformContext, tree: Node }[] = [];
	for (const cm of checkedMods) {
		const program = cm.program;
		const ctx = cm.ctx;
		const modPath = cm.modPath;
		if (opts.verbose) verboseLog(`transforming ${modPath}`);

		validateTypedAST(ctx, program);
		ctx.errors = [];

		const macroExpanded = expandMacros(program, ctx);
		exitOnCheckerErrors(opts, ctx, modPath, cm.source);
		const comptimeResolved = evaluateComptimeBlocks(macroExpanded);
		const transformed = transformProgram(comptimeResolved, ctx, false, opts.isHcr && modPath == filePath ? [filePath] : [], false, liftTables);
		exitOnCheckerErrors(opts, ctx, modPath, cm.source);
		const nativeCtx = createTransformContextWithChecker(ctx);
		nativeCtx.rangeChecks = opts.mode != MODE_DANGER;
		nativeCtx.fatalRecoverable = opts.isHcr;
		nativeCtx.boundChecks = opts.mode != MODE_DANGER;
		nativeCtx.objChecks = opts.mode != MODE_DANGER;
		const nativeTransformed = transformForNative(transformed, nativeCtx);
		const hcrResult = opts.isHcr && modPath == filePath ? liftHcrState(nativeTransformed, nativeCtx, replaceExt(entryName(filePath), "")) : nativeTransformed;
		exitOnCheckerErrors(opts, ctx, modPath, cm.source);
		stagedTests.push({ cm, nativeCtx, tree: hcrResult });
		noteUnitDecls(liftTables, modPath, hcrResult);
	}
	if (!opts.isHcr) inferRaises(stagedTests.map((st: { cm: { program: Node, ctx: CheckerContext, modPath: string, source: string }, nativeCtx: TransformContext, tree: Node }): Node => st.tree), graph.dispatchRegistry);
	const phased = !opts.isHcr && gcModeOf(opts.gcMode) == GcMode.Drc;
	const prepared: (DrcContext | null)[] = [];
	const errorsBefore: int32[] = [];
	if (phased) {
		for (const st of stagedTests) noteUnitDecls(writeTables, st.cm.modPath, st.tree);
		for (const st of stagedTests) {
			const ctx = st.cm.ctx;
			ctx.gcMode = gcModeOf(opts.gcMode);
			ctx.targetOs = opts.targetOs;
			ctx.targetInfo = opts.targetInfo;
			errorsBefore.push(ctx.errors.length as int32);
			prepared.push(prepareAnalysis(st.tree, ctx, writeTables));
		}
		for (const each of prepared) if (each != null) settleCallbackReaders(each.writes);
		for (const each of prepared) if (each != null) settleUnitFacts(each.writes);
	}
	for (let at = 0; at < stagedTests.length; at += 1) {
		const st = stagedTests[at];
		const cm = st.cm;
		const ctx = cm.ctx;
		const modPath = cm.modPath;
		const nativeCtx = st.nativeCtx;
		const hcrResult = st.tree;
		ctx.gcMode = gcModeOf(opts.gcMode);
		ctx.targetOs = opts.targetOs;
		ctx.targetInfo = opts.targetInfo;

		const preAnErrors = phased ? errorsBefore[at] : ctx.errors.length;
		const analyzed = !phased ? analyzeProgram(hcrResult, ctx, writeTables) : prepared[at] == null ? hcrResult : injectPrepared(hcrResult, prepared[at]!);
		if (ctx.errors.length > preAnErrors) {
			for (let ei = preAnErrors; ei < ctx.errors.length; ei += 1) {
				const e = ctx.errors[ei];
				renderModuleError(opts, modPath, cm.source, { message: e.message, line: e.line, column: e.column, severity: ErrorSeverity.Error });
			}
			exit(1);
		}
		const nativeLowered = lowerNativeAccess(analyzed, nativeCtx);

		processed.push({ program: nativeLowered, ctx, modPath });
		transformedPrograms.push(nativeLowered);
		transformedPaths.push(modPath);

		const resolved = resolveIncludeFlags(opts, ctx.compilerFlags, includePaths, dirname(modPath), resolveRuntimeDir());
		allFlags = mergeFlagsDeduped(opts, allFlags, resolved);
		registerIncludePaths(opts, resolved, includePaths);
	}

	flowStop("phase.A", fA);
	const fB = flowStart();
	// Phase B: Compute DCE alive set on post-transform ASTs (reference-aligned)
	if (opts.verbose) verboseLog("computing alive set (post-transform DCE)");
	inferRaises(transformedPrograms, graph.dispatchRegistry);
	const aliveSet = computeAliveSet(transformedPrograms, transformedPaths, filePath, true, graph, [], [], [], false, false,
		compileTimeModules(transformedPaths, config.stdPath));
	refuseRuntimeCompileTimeReach(opts, aliveSet);

	// Compile prelude @compile directives — unconditional (reference-aligned: all @compile are always built)
	if (checkedGraph.preludeCtx != null && checkedGraph.preludeCtx.compileDirectives != "") {
		const preludeObjs = processCompileDirectives(opts, checkedGraph.preludeCtx.compileDirectives, resolveRuntimeDir(), includePaths, allFlags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose, opts.targetOs, opts.projectRoot, resolveRuntimeDir());
		for (const oFile of preludeObjs) oFiles.push(oFile);
	}
	for (const oFile of compileNamedSources(opts, dirname(filePath), includePaths, allFlags)) oFiles.push(oFile);

	const rtObjs = compilePlatformRuntime(includePaths, allFlags, opts);
	for (const oFile of rtObjs) oFiles.push(oFile);

	flowStop("phase.B", fB);
	const fC = flowStart();
	// Phase C: Codegen + compile each module (per-module .c cache)
	const emissionFacts = new CEmissionFacts();
	emissionFacts.trimPaths = opts.trimpath;
	const emissionJobs: ModuleEmissionJob[] = [];
	for (const p of processed) emissionJobs.push({ slot: emissionJobs.length, program: p.program, ctx: p.ctx, modPath: p.modPath, weight: p.program.location.endLine });
	const emitWidth: int32 = opts.emitJobs < 1 ? emissionJobs.length : opts.emitJobs;
	let emissionResults: ModuleEmissionResult[] = [];
	for (const p of processed) factInlineDecls(emissionFacts, p.program);
	setConcurrentTypeQueries(true);
	try {
		for (const p of processed) {
			prepareCModuleEmission(p.program, p.ctx, p.modPath, aliveSet, emissionFacts);
		}
		emissionResults = emitModulesBounded(emissionJobs, aliveSet, emissionFacts, graph.dispatchRegistry.generatedProcs, emitWidth, true, opts.isHcr ? filePath : "");
	} finally {
		setConcurrentTypeQueries(false);
	}
	if (opts.showTime) console.log(`    emit workers=${emitWidth} overlap=${emissionOverlapped(emissionResults)}`);
	let emissionFailed = false;
	for (let eri = 0; eri < emissionResults.length; eri += 1) {
		const result = emissionResults[eri];
		if (!result.completed) continue;
		const modPath = emissionJobs[eri].modPath;
		if (result.failure != "") {
			printError(opts, `${modPath}: ${result.failure}`);
			emissionFailed = true;
		}
		for (const diagnostic of result.output.errors) {
			printError(opts, `${modPath}: ${diagnostic.message}`);
			emissionFailed = true;
		}
	}
	if (emissionFailed) exit(1);
	for (const p of processed) {
		p.program = null as unknown as Node;
		p.ctx = null as unknown as CheckerContext;
	}
	let compiled = 0;
	const tcd = cacheDir(opts.cacheState);
	const oSlots: string[][] = [];
	oSlots.push(oFiles);
	const cJobs: ModuleCompileJob[] = [];
	for (let emitIndex = 0; emitIndex < emissionJobs.length; emitIndex += 1) {
		const p = emissionJobs[emitIndex];
		if (opts.verbose) verboseLog(`codegen ${p.modPath}`);

		const output = emissionResults[emitIndex].output;
		const cCode = output.code;
		output.code = "";

		const compileObjs = processCompileDirectives(opts, p.ctx.compileDirectives, dirname(p.modPath), includePaths, allFlags, opts.mode, opts.ccCompiler, opts.ccBinary, opts.verbose, opts.targetOs, opts.projectRoot, resolveRuntimeDir());
		oSlots.push(compileObjs);

		let testModFlags = appendFlag(allFlags, quoteCcArg(`-iquote${dirname(p.modPath)}`));
		testModFlags = appendFlag(testModFlags, quoteCcArg(`-iquote${tcd}`));
		const upFlag = userProjectFlag(opts.system, p.modPath, opts.projectRoot, resolveRuntimeDir());
		if (upFlag != "") testModFlags = appendFlag(testModFlags, upFlag);
		const compileCmd = fullCompileCmd(opts.ccCompiler, opts.mode, testModFlags, opts.ccBinary);
		const baseFp = moduleCompileFp(opts.cacheState, cCode, compileCmd);
		const modFp = moduleObjectFp(opts.cacheState, p.modPath, baseFp);
		const oFile = stableOFileFp(opts.cacheState, p.modPath, modFp);

		if (isCCodeCached(opts.cacheState, p.modPath, modFp)) {
			oSlots.push([oFile]);
			if (opts.verbose) verboseLog(`  cached ${p.modPath}`);
		} else {
			// Same as main path — defer fingerprint until success.
			const sourceFp = moduleStoreSource(cCode);
			writeCSource(opts.cacheState, p.modPath, sourceFp, cCode);
			const cFile = stableCFileFp(opts.cacheState, p.modPath, sourceFp);
			if (opts.verbose) verboseLog(`  cc ${cFile} → ${oFile}`);
			oSlots.push([]);
			cJobs.push({ cFile, oFile, modPath: p.modPath, flags: testModFlags, fp: modFp, baseFp, depFile: moduleDepFile(opts.cacheState, p.modPath, baseFp), cacheKey: "", slot: oSlots.length - 1, storeKey: "" });
		}
		compiled = compiled + 1;
		p.program = null as unknown as Node;
		p.ctx = null as unknown as CheckerContext;
	}

	// Generate test dispatcher (runs all module inits + test tables)
	if (opts.verbose) verboseLog("generating test dispatcher");
	const tested = testedModules(graph.loadOrder, filePath, config.stdPath, opts);
	const inits = evaluationOrder(graph, graph.loadOrder);
	const dispatcher = genTestDispatcher(
		inits,
		tested,
		filePath,
		opts.showTime,
		planDynamicModules(graph, filePath, inits, config.stdPath, tested),
		opts.testsIsolated ? evaluatedAlone(graph, filePath, inits, tested) : [],
	);
	pushDispatcherJob(cJobs, oSlots, "_test_dispatch", dispatcher, allFlags, opts);

	flowStop("phase.C", fC);
	const fCc = flowStart();
	const cCodes = dispatchCompileJobs(opts.cacheState, cJobs, opts.mode, opts.ccCompiler, opts.ccBinary, cJobs.length <= PLANNED_COMPILE_JOBS);
	let testFailed = false;
	let cji = 0;
	while (cji < cJobs.length) {
		const cj = cJobs[cji];
		const code = cCodes[cji];
		if (code == 0) {
			if (cj.cacheKey != "") writeCompileFingerprintFp(opts.cacheState, cj.cacheKey, cj.baseFp);
			oSlots[cj.slot] = [cj.fp != "" ? publishModuleObject(opts.cacheState, cj.modPath, cj.baseFp, cj.cFile, cj.oFile, cj.fp, headerSearch(opts.cacheState, opts.ccCompiler, opts.ccBinary, false, opts.mode, cj.flags)) : cj.oFile];
		} else if (cj.modPath == "") {
			printError(opts, `compile failed for test dispatcher ${dim(`(exit ${code})`)}`);
			testFailed = true;
		} else {
			invalidateCompileCache(opts.cacheState, cj.modPath, cj.fp);
			printError(opts, `compile failed for ${cj.modPath} ${dim(`(exit ${code})`)}`);
			testFailed = true;
		}
		cji = cji + 1;
	}
	flowStop("cc", fCc);
	if (testFailed) exit(1);
	oFiles = [];
	for (const slot of oSlots) {
		for (const oFile of slot) oFiles.push(oFile);
	}

	// Link and execute
	ensureDir("out/debug");
	const shardTag = opts.testsShards > 1 ? `_s${opts.testsShard}of${opts.testsShards}` : "";
	const testBin = opts.outputPath != "" ? opts.outputPath : windowsOutputPath(`out/debug/${testRootName(filePath)}${shardTag}`, opts.targetOs, opts.cpuTarget, false);
	// Same link flags as cmdBuildC. cmdTest used to assemble its own and so
	// silently dropped everything cliLinkFlags contributes: the per-target
	// system libraries and --passL. On Windows that is fatal — without
	// -lws2_32 / -lmswsock / -lbcrypt every Winsock and BCrypt symbol is
	// undefined at link, so `msc test` could not link any graph reaching
	// std/net. macOS only loses -Wl,-dead_strip there, which is why the gap
	// went unnoticed. forceExe keeps --app=lib / --hcr from turning the test
	// binary into a shared library: execFile below has to run it.
	const testLink = cliLinkFlags(allFlags, opts, true, [...globalLinkFlags()]);
	for (const obj of linkInputs(opts)) oFiles.push(obj);
	const fLink = flowStart();
	const linkRes = linkObjects(oFiles, testBin, testLink, opts.mode, opts.ccCompiler, opts.ccBinary, opts.targetOs);
	flowStop("phase.link", fLink);
	if (!linkRes.ok) {
		printError(opts, `link failed ${dim(`(exit ${linkRes.error.exitCode})`)}`);
		if (linkRes.error.errorOutput != "") printDiag(linkRes.error.errorOutput);
		exit(1);
	}

	if (opts.showTime) printTiming("compiled", t0);
	if (opts.depFile != "") {
		const sources = graph.loadOrder.concat(linkInputs(opts));
		const buildFile = opts.projectRoot != "" ? join(opts.projectRoot, "build.ms") : "";
		if (buildFile != "" && exists(buildFile)) sources.push(buildFile);
		const identity = `test ${testLink}`;
		writeProjectCache(opts.cacheState, sources, testBin, opts.ccCompiler, opts.ccBinary, opts.mode, identity);
		writeProjectDepFile(opts.cacheState, opts.depFile, testBin, opts.ccCompiler, opts.ccBinary, opts.mode, identity);
		if (!exists(opts.depFile)) writeBuildDepFile(opts.cacheState, opts.depFile, testBin, sources, opts.ccCompiler, opts.ccBinary);
	}
	if (!exists(testBin)) {
		printError(opts, `test binary not found at ${testBin}: the link reported success but wrote no such file`);
		exit(1);
	}
	if (opts.testsNoExec) {
		flowStop("total", fTotal);
		flowsWrite();
		exit(0);
	}
	if (opts.verbose) verboseLog("running tests");
	const fRun = flowStart();
	const runCode = opts.testsTimeoutSecs > 0 ? runWithDeadlines(opts, testBin, opts.testsTimeoutSecs) : opts.testsIsolated ? runEachModule(opts, testBin, tested) : execFile(testBin);
	flowStop("test.run", fRun);
	flowStop("total", fTotal);
	flowsWrite();
	if (runCode < 0) {
		printError(opts, `could not start test binary ${testBin}: the operating system refused to launch it`);
		exit(1);
	}
	if (platform == "windows" && runCode >= 0xC0000000) {
		printError(opts, `test binary terminated with status 0x${runCode.toString(16).toUpperCase()}`);
		exit(1);
	}
	if (runCode > 128) printError(opts, `test binary terminated by signal ${runCode - 128}`);
	exit(runCode);
}

function abnormalEnd(code: number): string | null {
	if (code < 0) return "could not be started: the operating system refused to launch it";
	if (platform == "windows" && code >= 0xC0000000) return `terminated with status 0x${code.toString(16).toUpperCase()}`;
	if (code > 128) return `terminated by signal ${code - 128}`;
	if (code > 1) return `exited with status ${code}`;
	return null;
}

function countLine(label: string, passed: int64, failed: int64): string {
	return `${label}  ${green(`${passed} passed`)}${failed > 0 ? ` | ${red(`${failed} failed`)}` : ""} (${passed + failed})`;
}

// One process of the linked binary per tested module: each module's tests run in a fresh process,
// so a module that crashes or leaves state behind fails alone, and only one link is paid.
function runEachModule(opts: CliOptions, testBin: string, tested: string[]): number {
	const countsFile = `${testBin}.counts`;
	const start = performance.now();
	let filesPassed = 0;
	let filesFailed = 0;
	let testsPassed: int64 = 0;
	let testsFailed: int64 = 0;
	for (const module of tested) {
		if (exists(countsFile)) remove(countsFile);
		const code = execFile(testBin, [`--module=${module}`, `--counts=${countsFile}`]);
		const read = exists(countsFile) ? readFile(countsFile) : null;
		const counts = read != null && read.ok ? read.value.trim().split(" ") : [];
		const ended = abnormalEnd(code) ?? (counts.length == 2 ? null : "wrote no counts");
		if (ended != null) {
			printError(opts, `${module}: its test process ${ended}`);
			filesFailed += 1;
			continue;
		}
		const passed = parseInt(counts[0]);
		const failed = parseInt(counts[1]);
		if (passed + failed == 0) continue;
		if (failed > 0) filesFailed += 1;
		else filesPassed += 1;
		testsPassed += passed;
		testsFailed += failed;
	}
	if (exists(countsFile)) remove(countsFile);
	console.log("");
	console.log(countLine(" Test Files", filesPassed, filesFailed));
	console.log(countLine("      Tests", testsPassed, testsFailed));
	console.log(`   Duration  ${cyan(`${Math.floor(performance.now() - start)}ms`)}`);
	console.log("");
	return filesFailed > 0 ? 1 : 0;
}

interface TestOutcome {
	file: string;
	name: string;
	ms: number;
	message: string;
	at: string;
}

interface ActiveTest {
	module: int32;
	entry: int32;
	file: string;
	name: string;
	since: number;
}

// --tests-timeout: the binary announces each test and `msc test` holds the deadline of the running one; a test past it, or one
// its process died in, fails by name and the binary starts again after it, so one hung test costs its deadline, not the run.
function runWithDeadlines(opts: CliOptions, testBin: string, timeoutSecs: number): number {
	const token = `MSTEST${pid}x${Math.floor(performance.now())}`;
	const start = performance.now();
	const files: string[] = [];
	const passedIn = new Map<string, int32>();
	const failedIn = new Map<string, int32>();
	const msIn = new Map<string, number>();
	const failures: TestOutcome[] = [];
	let shown = "";
	const finishModule = (file: string): void => {
		if (file == "" || file == shown) return;
		const failed = failedIn.get(file) ?? 0;
		const count = (passedIn.get(file) ?? 0) + failed;
		const paint = failed > 0 ? red : green;
		console.log(`${paint(failed > 0 ? "×" : "✓")} ${paint(file)} (${count}) ${cyan(`${Math.floor(msIn.get(file) ?? 0)}ms`)}`);
		shown = file;
	};
	const settle = (file: string, name: string, ms: number, failure: TestOutcome | null): void => {
		if (!files.includes(file)) files.push(file);
		msIn.set(file, (msIn.get(file) ?? 0) + ms);
		if (failure == null) passedIn.set(file, (passedIn.get(file) ?? 0) + 1);
		else {
			failedIn.set(file, (failedIn.get(file) ?? 0) + 1);
			failures.push(failure);
		}
	};
	let from = "0/0";
	let finished = false;
	let current = "";
	while (!finished) {
		const started = spawnChild(testBin, [`--announce=${token}`, `--from=${from}`], { mergeStderr: true });
		if (!started.ok) return -1;
		const child = started.value;
		let pending = "";
		let blank = false;
		let active: ActiveTest | null = null;
		let ended = false;
		let timedOut = false;
		const take = (line: string): void => {
			if (!line.startsWith(`${token} `)) {
				if (blank) console.log("");
				blank = line == "";
				if (!blank) console.log(line);
				return;
			}
			blank = false;
			const cells = line.split(" ");
			const kind = cells[1];
			if (kind == "begin") {
				const file = decodeHexString(cells[4]);
				if (file != current) finishModule(current);
				current = file;
				active = { module: parseInt(cells[2]) as int32, entry: parseInt(cells[3]) as int32, file, name: decodeHexString(cells[5]), since: performance.now() };
			} else if ((kind == "pass" || kind == "fail") && active != null) {
				const running = active!;
				const failure: TestOutcome | null = kind == "pass" ? null : {
					file: running.file, name: running.name, ms: parseFloat(cells[4]),
					message: decodeHexString(cells[5]), at: cells[6] == "" ? "" : `${decodeHexString(cells[6])}:${cells[7]}`,
				};
				settle(running.file, running.name, parseFloat(cells[4]), failure);
				active = null;
			} else if (kind == "done") finished = true;
		};
		while (!ended) {
			const running = active;
			if (running != null && performance.now() - running.since > timeoutSecs * 1000) {
				timedOut = true;
				break;
			}
			const got = child.read(ChildStream.Stdout, 200);
			if (!got.ok) continue;
			pending = `${pending}${got.value.data}`;
			if (got.value.ended) ended = true;
			let cut = pending.indexOf("\n");
			while (cut >= 0) {
				take(pending.substring(0, cut));
				pending = pending.substring(cut + 1);
				cut = pending.indexOf("\n");
			}
		}
		if (pending != "") take(pending);
		const stopped = active;
		if (timedOut) child.kill();
		const status = child.wait(10000);
		child.close();
		if (finished) break;
		if (stopped == null) {
			printError(opts, `test binary ${testBin} stopped before its last test: ${status.ok ? `exit status ${status.value.code}` : status.error.message}`);
			return 2;
		}
		const how = timedOut ? `timed out after ${timeoutSecs} s` : `the test process ${abnormalEnd(status.ok ? status.value.code as number : -1) ?? "ended"} while it ran`;
		const ms = performance.now() - stopped.since;
		settle(stopped.file, stopped.name, ms, { file: stopped.file, name: stopped.name, ms, message: how, at: "" });
		from = `${stopped.module}/${stopped.entry + 1}`;
	}
	finishModule(current);
	let filesPassed = 0;
	let filesFailed = 0;
	let testsPassed: int64 = 0;
	let testsFailed: int64 = 0;
	for (const file of files) {
		const failed = failedIn.get(file) ?? 0;
		if (failed > 0) filesFailed += 1;
		else filesPassed += 1;
		testsPassed += passedIn.get(file) ?? 0;
		testsFailed += failed;
	}
	let lastFile = "";
	for (const failure of failures) {
		if (failure.file != lastFile) {
			console.log("");
			console.log(` ${red("FAIL")}  ${failure.file}`);
			console.log("");
			lastFile = failure.file;
		}
		console.log(`  ${red(`× ${failure.name}`)}`);
		if (failure.message != "") console.log(`    AssertionError: ${failure.message}`);
		if (failure.at != "") {
			console.log("");
			console.log(`      ${dim(`at ${failure.at}`)}`);
		}
		console.log("");
	}
	console.log("");
	console.log(countLine(" Test Files", filesPassed, filesFailed));
	console.log(countLine("      Tests", testsPassed, testsFailed));
	console.log(`   Duration  ${cyan(`${Math.floor(performance.now() - start)}ms`)}`);
	console.log("");
	return testsFailed > 0 ? 1 : 0;
}

// ===== Run JS =====

// A project path whose first segment starts with `_` goes under `_prj/`, so it
// never lands in the trees the compiler owns (`_std`, `_ext`, `_inst`, `_test`);
// every output under `_prj/` comes from such a path, so the move is injective.
function outRelForModule(modPath: string, projectRoot: string, stdRoot: string): string {
	if (stdRoot != "" && modPath.startsWith(stdRoot)) {
		let rel = modPath.slice(stdRoot.length, modPath.length);
		if (rel.startsWith("/")) rel = rel.slice(1, rel.length);
		return replaceExt(`_std/${rel}`, ".js");
	}
	const rootPrefix = projectRoot.endsWith("/") ? projectRoot : `${projectRoot}/`;
	if (modPath.startsWith(rootPrefix)) {
		const rel = modPath.slice(rootPrefix.length, modPath.length);
		return replaceExt(rel.startsWith("_") ? `_prj/${rel}` : rel, ".js");
	}
	return `_ext/${mangleModuleName(buildModuleNameRoots(), modPath)}.js`;
}

test "a project folder spelled like a compiler tree gets its own output path" {
	assert outRelForModule("/p/_std/core/system/index.ms", "/p", "/s") == "_prj/_std/core/system/index.js";
	assert outRelForModule("/p/_prj/a.ms", "/p", "/s") == "_prj/_prj/a.js";
	assert outRelForModule("/p/a.ms", "/p", "/s") == "a.js";
	assert outRelForModule("/s/core/system/index.jms", "/p", "/s") == "_std/core/system/index.js";
}

interface JsInstanceFile {
	name: string;      // the binding every module emits for the instance
	declName: string;
	owner: string;     // the module that declares the generic
}

function jsInstanceBindingName(node: Node): string {
	const sym = node.resolvedSym;
	if (sym == null || sym.instantiatedFrom == null || sym.modulePath == "") return "";
	if (node.kind == NodeKind.FunctionDecl) {
		return mangledFunctionName(buildModuleNameRoots(), sym, (node.data as FunctionDeclData).fnName, sym.overloadIdx);
	}
	if (node.kind == NodeKind.ClassDecl) return mangledGlobalName(buildModuleNameRoots(), sym, (node.data as ClassDeclData).className);
	return "";
}

function namesModuleBinding(target: Node): boolean {
	if (target.kind == NodeKind.Identifier) return isModuleGlobalVar(target.resolvedSym);
	if (target.kind == NodeKind.MemberExpr || target.kind == NodeKind.ArrayAccess) return false;
	let found = false;
	forEachChild(target, (child: Node): void => {
		if (!found) found = namesModuleBinding(child);
	});
	return found;
}

// ECMA-262 makes an imported binding immutable in the importing module, so a
// body that assigns a module-level variable can only run in the file declaring it.
function assignsModuleBinding(node: Node): boolean {
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isAssignOp(d.operator) && namesModuleBinding(d.left)) return true;
	}
	if (node.kind == NodeKind.UpdateExpr && namesModuleBinding((node.data as UpdateExprData).updateArg)) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found) found = assignsModuleBinding(child);
	});
	return found;
}

function emitsRawText(node: Node): boolean {
	if (node.kind == NodeKind.MacroInvocation && (node.data as MacroInvocationData).macroName == "emit") return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found) found = emitsRawText(child);
	});
	return found;
}

// An instance the declaring module's own check asked for stays in that module:
// its code needs the instance while the module is still being evaluated.
function jsInstanceFiles(modulePaths: string[], moduleCtxs: CheckerContext[]): JsInstanceFile[] {
	const ctxOf = new HashMap<string, CheckerContext>();
	for (let i = 0; i < modulePaths.length; i += 1) ctxOf.set(modulePaths[i], moduleCtxs[i]);
	const kept = new HashSet<string>();
	const asked: Node[] = [];
	const hosts = new HashSet<CheckerContext>();
	for (const host of moduleCtxs) {
		if (hosts.has(host)) continue;
		hosts.add(host);
		for (const node of host.generatedInstances) {
			const name = jsInstanceBindingName(node);
			if (name == "") continue;
			if (ctxOf.get(node.resolvedSym!.modulePath) == host || assignsModuleBinding(node) || emitsRawText(node)) {
				kept.add(name);
			} else {
				asked.push(node);
			}
		}
	}
	const files: JsInstanceFile[] = [];
	const given = new HashSet<string>();
	for (const node of asked) {
		const name = jsInstanceBindingName(node);
		if (kept.has(name) || given.has(name)) continue;
		given.add(name);
		const declName = node.kind == NodeKind.ClassDecl ? (node.data as ClassDeclData).className : (node.data as FunctionDeclData).fnName;
		files.push({ name, declName, owner: node.resolvedSym!.modulePath });
	}
	return files;
}

function writtenFunction(stmt: Node): Node | null {
	let n = stmt;
	if (n.kind == NodeKind.ExportDecl) n = (n.data as ExportDeclData).exportedDecl;
	if (n != null && n.kind == NodeKind.DecoratedDecl) n = (n.data as DecoratedDeclData).decoratedNode;
	return n != null && n.kind == NodeKind.FunctionDecl ? n : null;
}

// A function the lowerings add at module scope on demand (a struct's
// equality, an enum's toString) is made once per module that calls it, so
// each file that calls it carries its own copy and none depends on another's.
function collectLoweringFunctions(node: Node, added: HashMap<string, Node>, seen: HashSet<string>, into: Node[]): void {
	if (node.kind == NodeKind.Identifier) {
		const name = (node.data as IdentifierData).name;
		const decl = added.get(name);
		if (decl != null && !seen.has(name)) {
			seen.add(name);
			into.push(decl);
			collectLoweringFunctions(decl, added, seen, into);
		}
	}
	forEachChild(node, (child: Node): void => { collectLoweringFunctions(child, added, seen, into); });
}

function isNamespaceImport(stmt: Node): boolean {
	if (stmt.kind != NodeKind.ImportDecl) return false;
	const names = (stmt.data as ImportDeclData).importNames;
	return names.length == 1 && names[0] == "*";
}

function importSpecsFrom(layout: JsTreeLayout, mod: Module | null, file: string): { keys: string[], vals: string[] } {
	const keys: string[] = [];
	const vals: string[] = [];
	const fromRel = layout.outRelOf.get(file) ?? "";
	if (mod == null) return { keys, vals };
	for (const imp of mod.imports) {
		const toRel = layout.outRelOf.get(imp.sourcePath);
		if (toRel == null) continue;
		keys.push(imp.sourceSpecifier);
		vals.push(relSpecBetween(fromRel, toRel));
	}
	return { keys, vals };
}

export interface JsTreeResult {
	outRoot: string;
	entries: string[];
	sourceDeclarations: JsDeclarationOutput[];
	sourceDeclarationRoot: string;
	sourceDeclarationPackage: string;
	modulePaths: string[];
	moduleOutRels: string[];
	instanceOwners: string[];
	instanceOutRels: string[];
	declarations: JsDeclarationOutput[];
	dependencies: string[];
	testNames: string[][];
	testFuncs: string[][];
}

function underEntryDir(modulePath: string, entryPath: string): boolean {
	return modulePath.startsWith(`${dirname(entryPath)}/`);
}

test "only a module under the entry's directory counts as under it" {
	assert underEntryDir("/w/probe/a.ms", "/w/probe/entry.ms");
	assert underEntryDir("/w/probe/sub/a.ms", "/w/probe/entry.ms");
	assert !underEntryDir("/w/probe2/a.ms", "/w/probe/entry.ms");
	assert !underEntryDir("/w/std/serialize/json/parser.ms", "/w/probe/entry.ms");
}

// The package `msc test <entry>` tests: the directory of the nearest build.ms above the entry, or
// the entry's own directory when none is. A module under another build.ms, under a file: dependency
// root, or in a std that is not this package's own `std/` belongs to another package, whose tests run
// from there.
interface TestPackage {
	root: string;
	manifestDir: string;
	foreignRoots: string[];
	manifestDirs: HashMap<string, string>;
}

function manifestDirAbove(dir: string, memo: HashMap<string, string>): string {
	const known = memo.get(dir);
	if (known != null) return known;
	const parent = dirname(dir);
	const found = exists(join(dir, "build.ms")) ? dir : parent == dir ? "" : manifestDirAbove(parent, memo);
	memo.set(dir, found);
	return found;
}

function withSlash(dir: string): string {
	return dir.endsWith("/") ? dir : `${dir}/`;
}

function entryPackage(system: Readonly<System> | null, entryPath: string, stdPath: string): TestPackage {
	const manifestDirs = new HashMap<string, string>();
	const manifestDir = manifestDirAbove(dirname(entryPath), manifestDirs);
	const root = manifestDir != "" ? manifestDir : dirname(entryPath);
	const foreignRoots: string[] = [];
	if (manifestDir != "") {
		for (const dep of fileDepRoots(system, manifestDir).values) foreignRoots.push(withSlash(canonicalModulePath(system, dep)));
	}
	const std = stdPath != "" ? canonicalModulePath(system, stdPath) : "";
	if (std != "" && dirname(std) != root) foreignRoots.push(withSlash(std));
	return { root: withSlash(root), manifestDir, foreignRoots, manifestDirs };
}

function inPackage(pkg: TestPackage, modulePath: string): boolean {
	if (!modulePath.startsWith(pkg.root)) return false;
	for (const foreign of pkg.foreignRoots) if (modulePath.startsWith(foreign)) return false;
	return manifestDirAbove(dirname(modulePath), pkg.manifestDirs) == pkg.manifestDir;
}

function testedModules(loadOrder: string[], entryPath: string, stdPath: string, opts: CliOptions): string[] {
	const pkg = entryPackage(opts.system, entryPath, stdPath);
	const tested: string[] = [];
	let candidates = 0;
	for (const p of loadOrder) {
		if (!inPackage(pkg, p) || opts.testsInDir && !underEntryDir(p, entryPath)) continue;
		if (candidates % opts.testsShards == opts.testsShard) tested.push(p);
		candidates += 1;
	}
	return tested;
}

// A module whose tests do not run is checked as a build imports it: its test blocks are
// dead, so they are never checked, transformed, analyzed or emitted. Prelude modules keep
// theirs, because their checked state is persisted in the prelude pack and shared by every
// later build.
function dropUntestedTestDecls(graph: ModuleGraph, tested: string[]): void {
	const keep = new HashSet<string>();
	for (const path of tested) keep.add(path);
	for (const mod of graph.modules) {
		if (mod.program == null || mod.stdPrelude || mod.extraPrelude || keep.has(mod.path)) continue;
		const d = mod.program.data as ProgramData;
		const stmts: Node[] = [];
		for (const stmt of d.programStmts) {
			if (stmt == null || stmt.kind != NodeKind.TestDecl) stmts.push(stmt);
		}
		d.programStmts = stmts;
	}
}

function listedTests(opts: CliOptions, file: string): ListedTest[] {
	const text = readFile(file);
	if (!text.ok) {
		printError(opts, `--tests-skip-from: cannot read ${file}: ${text.error.message}`);
		stopBuild(opts);
		return [];
	}
	const listed = parseListedTests(opts.system, text.value);
	if (!listed.ok) {
		printError(opts, `${file}: ${listed.error}`);
		stopBuild(opts);
		return [];
	}
	return listed.value;
}

function dropTestDecls(graph: ModuleGraph, drops: (path: string, name: string) => boolean): void {
	for (const mod of graph.modules) {
		if (mod.program == null || mod.stdPrelude || mod.extraPrelude) continue;
		const d = mod.program.data as ProgramData;
		const stmts: Node[] = [];
		for (const stmt of d.programStmts) {
			if (stmt != null && stmt.kind == NodeKind.TestDecl && drops(mod.path, (stmt.data as TestDeclData).testName)) continue;
			stmts.push(stmt);
		}
		d.programStmts = stmts;
	}
}

function dropListedTestDecls(opts: CliOptions, graph: ModuleGraph, file: string): void {
	const listed = listedTests(opts, file);
	dropTestDecls(graph, (path: string, name: string): boolean => skipsListedTest(listed, path, name));
	for (const line of listedTestsReport(listed, file)) console.log(line);
}

function dropUnfilteredTestDecls(graph: ModuleGraph, texts: string[]): void {
	const filters = testFilters(texts);
	dropTestDecls(graph, (path: string, name: string): boolean => !keepsFilteredTest(filters, path, name));
	for (const line of unmatchedTestFilters(filters)) console.log(line);
}

function entryRootName(kind: string, entryPath: string): string {
	const key = hashContent(entryPath);
	return `_${kind}_${replaceExt(basename(entryPath), "")}_${key.slice(0, key.indexOf("_"))}`;
}

function testRootName(entryPath: string): string {
	return entryRootName("test", entryPath);
}

function emitJSModuleTree(filePath: string, opts: CliOptions, isTestBuild: boolean, outRootOverride: string): JsTreeResult {
	registerCoreParsers();
	const config = buildResolverConfig(Target.JS, opts);
	const entries = jsExplicitEntries(filePath, opts);
	const sourceRoot = checkedDeclarationSourceRoot(entries, opts);
	const check = createCheckSession(false, createHostRoutines(opts.system));
	const checkedGraph = loadAndCheckGraph(filePath, config, opts, check, opts.targetInfo);
	const graph = checkedGraph.graph;

	// Self-contained out tree rooted at the PROJECT, not the CWD: user modules
	// mirror the source tree, std/runtime modules land under _std/, anything
	// outside both roots under _ext/. Every emitted import is relative inside
	// the tree, so plain node can execute the directory from anywhere.
	// findProjectRoot resolves through symlinks (/tmp → /private/tmp on macOS)
	// while graph module paths keep the spelling the entry was given, so the
	// configured root can fail to prefix its own entry. Anchor on the entry
	// when that happens, otherwise every module lands in the _ext fallback.
	let projectRoot = opts.projectRoot != "" ? opts.projectRoot : dirname(filePath);
	if (!filePath.startsWith(projectRoot.endsWith("/") ? projectRoot : `${projectRoot}/`)) {
		projectRoot = dirname(filePath);
	}
	const modeRoot = `${projectRoot}/${outDirForMode(opts.mode)}`;
	const outRoot = outRootOverride != "" ? outRootOverride : `${modeRoot}/${entryRootName(isTestBuild ? "test" : "run", filePath)}_js`;
	const stdRoot = config.stdPath;

	const layout = createJsTreeLayout();
	const modulePathOfOutRel = new HashMap<string, string>();
	for (const modPath of graph.loadOrder) {
		const outRel = outRelForModule(modPath, projectRoot, stdRoot);
		const taken = modulePathOfOutRel.get(outRel);
		if (taken != null) {
			printError(opts, `${taken} and ${modPath} would both be written to ${outRoot}/${outRel}`);
			exit(1);
		}
		modulePathOfOutRel.set(outRel, modPath);
		layout.outRelOf.set(modPath, outRel);
	}

	// Two phases for the same reason as cmdBuildJS: expand every module before
	// any backend transform mutates a declaring module's AST.
	const unitPaths: string[] = [];
	const unitPrograms: Node[] = [];
	const unitCtxs: CheckerContext[] = [];
	const placed: PlacedModules = { paths: [], names: [] };
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;

		if (opts.verbose) verboseLog("compiling " + modPath);

		const checked = graphCheckedModule(checkedGraph, modPath, mod, opts);
		const ctx = checked.ctx;
		ctx.errors = [];

		notePlacedFunctions(placed, modPath, checked.program, opts);
		const macroExpanded = expandMacros(checked.program, ctx);
		exitOnCheckerErrors(opts, ctx, modPath, mod.rawSource);

		unitPaths.push(modPath);
		unitPrograms.push(evaluateComptimeBlocks(macroExpanded));
		unitCtxs.push(ctx);
	}

	const declarations = opts.declaration
		? snapshotJsDeclarations(opts, graph, unitPaths, unitPrograms, unitCtxs,
			layout, entries) : [];
	const sourceLayout = createJsTreeLayout();
	if (sourceRoot != "") {
		for (const path of unitPaths) {
			sourceLayout.outRelOf.set(path, entries.includes(path)
				? `_source_declarations/${relative(sourceRoot, path)}`
				: `_source_declarations/_types/${layout.outRelOf.get(path)!}`);
		}
	}
	const sourceDeclarations = sourceRoot != ""
		? snapshotJsDeclarations(opts, graph, unitPaths, unitPrograms, unitCtxs,
			sourceLayout, entries, true) : [];
	const sourceDeclarationRoot = sourceRoot != "" ? "_source_declarations" : "";
	const sourceDeclarationPackage = sourceRoot != "" ? "_source_declarations/package.json" : "";
	const dependencies = jsInputDependencies(graph, opts);

	// A generic instance belongs to the module that DECLARED the generic, and
	// its emitted name says so: it is placed and transformed with that module,
	// same routing as the bundle path. Vite reloads the page when the file of a
	// module without an HMR boundary changes, so an instance only other modules
	// asked for is written to a file of its own instead of the declaring one.
	const instanceFiles = jsInstanceFiles(unitPaths, unitCtxs);
	placePendingInstances(graph.dispatchRegistry.instantiation, (path: string): Node | null => unitProgramAt(unitPaths, unitPrograms, path), unitCtxs, true);
	const instanceOutRelTaken = new HashSet<string>();
	for (const inst of instanceFiles) {
		const file = `${inst.owner}#${inst.name}`;
		const outRel = `_inst/${safeName(inst.declName).slice(0, 40)}.${hashContent(file)}.js`;
		if (instanceOutRelTaken.has(outRel)) throw new Error(`internal: two generic instances are written to ${outRel}`);
		instanceOutRelTaken.add(outRel);
		layout.instanceFileOf.set(inst.name, file);
		layout.outRelOf.set(file, outRel);
	}

	checkJsTreeOutputs(opts, layout, declarations, sourceDeclarations,
		sourceDeclarationPackage, opts.sourcemap);

	// Export-name surface per module — jsMultiFileName keys public naming off
	// this list on BOTH the declaring and the referencing side (symbol flags
	// don't survive the registry round-trip; mod.exportNames does).
	const modExportKeys: string[] = [];
	const modExportVals: string[][] = [];
	const modFunctionOwnerNames: string[][] = [];
	for (let ui = 0; ui < unitPaths.length; ui += 1) {
		const modPath = unitPaths[ui];
		const mod = findModule(graph, modPath);
		if (mod == null) continue;
		modExportKeys.push(modPath);
		modExportVals.push(mod.exportNames);
		const names: string[] = [];
		const exports = findModuleExports(unitCtxs[ui].exportRegistry, modPath);
		if (exports != null) {
			for (const info of exports.symbols) {
				if (info.sym.symbolKind == SymbolKind.Function && info.sym.modulePath == modPath && !isStaticExtensionSym(info.sym)) {
					names.push(info.name);
					for (const ov of info.sym.overloads) {
						if (ov.modulePath == modPath) names.push(info.name);
					}
				}
			}
		}
		modFunctionOwnerNames.push(names);
	}

	// Placed modules share one bound module: the prelude evaluates once there (the wasm half
	// is awaited at its top level), and a wrapper is declared beside the prelude's mutable
	// scratch cursor it writes. A placed module imports its wrappers under the name the
	// function had in its own file, so importers resolve it unchanged.
	const placedImports: string[][] = [];
	const placedTreeNames: string[][] = [];
	const boundNames: string[] = [];
	for (let i = 0; i < placed.paths.length; i += 1) {
		placedImports.push([]);
		placedTreeNames.push([]);
	}
	const placedBoundRel = "_wasm/placed.bound.mjs";
	let boundCode = "";
	const boundClassImports: string[][] = [];
	const wrapperImports = new HashMap<string, string[]>();
	if (placed.paths.length > 0) {
		const dynamicPlan = planDynamicModules(graph, filePath, unitPaths, stdRoot);
		const stem = `${outRoot}/_wasm/placed`;
		const bindings = placeWasmModules(placed, graph, checkedGraph.registry, filePath, dynamicPlan, unitPaths, stem, (f: BoundaryFunction, sym: Symbol): string => {
			const bundleName = jsBundleReferenceName(sym, f.name);
			const treeName = jsTreeFunctionName(sym, f.name, f.modulePath, modExportKeys, modExportVals, modFunctionOwnerNames);
			const at = placed.paths.indexOf(f.modulePath);
			placedImports[at].push(bundleName == treeName ? treeName : `${bundleName} as ${treeName}`);
			placedTreeNames[at].push(treeName);
			boundNames.push(bundleName);
			return bundleName;
		}, (cls: BoundaryErrorClass): string => {
			const bundleName = jsBundleReferenceName(cls.sym, cls.name);
			const treeName = jsTreeFunctionName(cls.sym, cls.name, cls.modulePath, modExportKeys, modExportVals, modFunctionOwnerNames);
			boundClassImports.push([cls.modulePath, treeName, bundleName]);
			return bundleName;
		}, (bundleName: string): boolean => true, opts, (file: string, wrapper: string): void => {
			const names = wrapperImports.get(file) ?? [];
			if (!names.includes(wrapper)) names.push(wrapper);
			wrapperImports.set(file, names);
			if (!boundNames.includes(wrapper)) boundNames.push(wrapper);
		});
		let bound = bindings.prelude;
		for (const m of bindings.modules) bound = bound + m.code;
		bound = `${bound}export { ${boundNames.join(", ")} };\n`;
		boundCode = bound;
		ensureDir(dirname(`${outRoot}/${placedBoundRel}`));
		writeOutput(opts, `${outRoot}/${placedBoundRel}`, bound);
	}

	const fileKeys: string[] = [];
	const fileIndexOf = new HashMap<string, int32>();
	const fileResults: JsModuleResult[] = [];
	const fileForced: string[][] = [];
	const instanceOwners: string[] = [];
	const instanceOutRels: string[] = [];
	declareProgramActorsJs(graph.dispatchRegistry, unitPrograms);
	for (let ui = 0; ui < unitPaths.length; ui += 1) scanJsCells(unitPrograms[ui], unitCtxs[ui]);
	const moduleTestNames: string[][] = [];
	const moduleTestFuncs: string[][] = [];
	const lowered: TransformHead[] = [];
	const writtenOf: HashSet<Symbol>[] = [];
	const writtenUnresolvedOf: HashSet<string>[] = [];
	for (let ui = 0; ui < unitPaths.length; ui += 1) {
		const modPath = unitPaths[ui];
		const ctx = unitCtxs[ui];
		const mod = findModule(graph, modPath);
		if (!(stdRoot != "" && modPath.startsWith(stdRoot))) {
			refuseSyncAwaitOnJs(ctx, unitPrograms[ui]);
			exitOnCheckerErrors(opts, ctx, modPath, mod != null ? mod.rawSource : "");
		}
		refusePointerOpsOnJs(ctx, unitPrograms[ui]);
		exitOnCheckerErrors(opts, ctx, modPath, mod != null ? mod.rawSource : "");
		if (placed.paths.includes(modPath)) withoutWasmFunctions(unitPrograms[ui]);
		const written = new HashSet<Symbol>();
		const writtenUnresolved = new HashSet<string>();
		for (const stmt of (unitPrograms[ui].data as ProgramData).programStmts) {
			const fn = writtenFunction(stmt);
			if (fn == null) continue;
			if (fn.resolvedSym != null) written.add(fn.resolvedSym);
			else writtenUnresolved.add((fn.data as FunctionDeclData).fnName);
		}
		lowered.push(transformJsUnitBody(unitPrograms[ui], ctx, opts.mode != MODE_DANGER));
		exitOnCheckerErrors(opts, ctx, modPath, mod != null ? mod.rawSource : "");
		writtenOf.push(written);
		writtenUnresolvedOf.push(writtenUnresolved);
	}
	lowerJsUnitsTogether(lowered, graph);
	for (let ui = 0; ui < unitPaths.length; ui += 1) {
		const modPath = unitPaths[ui];
		const ctx = unitCtxs[ui];
		const mod = findModule(graph, modPath);
		const transformed = transformProgramFinish(lowered[ui].program, lowered[ui].ctx);
		exitOnCheckerErrors(opts, ctx, modPath, mod != null ? mod.rawSource : "");
		const written = writtenOf[ui];
		const writtenUnresolved = writtenUnresolvedOf[ui];
		const own: Node[] = [];
		const namespaceImports: Node[] = [];
		const moved: Node[] = [];
		for (const stmt of (transformed.data as ProgramData).programStmts) {
			if (layout.instanceFileOf.has(jsInstanceBindingName(stmt))) {
				moved.push(stmt);
				continue;
			}
			own.push(stmt);
			if (isNamespaceImport(stmt)) namespaceImports.push(stmt);
		}
		const added = new HashMap<string, Node>();
		const addedDecls = new HashSet<Node>();
		if (moved.length > 0) {
			for (const stmt of own) {
				if (stmt.kind != NodeKind.FunctionDecl) continue;
				const fnName = (stmt.data as FunctionDeclData).fnName;
				if (stmt.resolvedSym != null ? written.has(stmt.resolvedSym) : writtenUnresolved.has(fnName)) continue;
				added.set(fnName, stmt);
				addedDecls.add(stmt);
			}
		}
		for (const stmt of moved) {
			const name = jsInstanceBindingName(stmt);
			const file = layout.instanceFileOf.get(name)!;
			if (fileIndexOf.has(file)) throw new Error(`internal: generic instance ${name} is declared twice in ${modPath}`);
			const scope: Node[] = [];
			for (const imp of namespaceImports) scope.push(imp);
			collectLoweringFunctions(stmt, added, new HashSet<string>(), scope);
			scope.push(stmt);
			const specs = importSpecsFrom(layout, mod, file);
			const program = createNodeAt(NodeKind.Program, { programStmts: scope }, transformed.location);
			fileIndexOf.set(file, fileKeys.length as int32);
			fileKeys.push(file);
			fileResults.push(generateJSModule(program, ctx.jsImportRegistry, modPath, file, layout, specs.keys, specs.vals, modExportKeys, modExportVals, modFunctionOwnerNames, isTestBuild, opts.sourcemap, ctx));
			fileForced.push([name]);
			instanceOwners.push(modPath);
			instanceOutRels.push(layout.outRelOf.get(file)!);
		}

		const kept: Node[] = [];
		if (moved.length > 0) {
			const called: Node[] = [];
			const seen = new HashSet<string>();
			for (const stmt of own) {
				if (!addedDecls.has(stmt)) collectLoweringFunctions(stmt, added, seen, called);
			}
			for (const stmt of own) {
				if (!addedDecls.has(stmt) || called.includes(stmt)) kept.push(stmt);
			}
		}
		const specs = importSpecsFrom(layout, mod, modPath);
		const program = moved.length == 0 ? transformed : createNodeAt(NodeKind.Program, { programStmts: kept }, transformed.location);
		const res = generateJSModule(program, ctx.jsImportRegistry, modPath, modPath, layout, specs.keys, specs.vals, modExportKeys, modExportVals, modFunctionOwnerNames, isTestBuild, opts.sourcemap, ctx);
		fileIndexOf.set(modPath, fileKeys.length as int32);
		fileKeys.push(modPath);
		fileResults.push(res);
		fileForced.push([]);
		moduleTestNames.push(res.testNames);
		moduleTestFuncs.push(res.testFuncs);
	}

	// Forced exports: every module-level binding a file declares without
	// exporting it, so its text does not depend on which of them a generic
	// body or a macro expansion in another module came to reference. A name
	// needed here but not defined here is a compiler bug — node fails loudly
	// at the gate, by design.
	for (let vi = 0; vi < fileKeys.length; vi += 1) {
		const needed = fileResults[vi];
		for (const n of needed.declaredNames) {
			if (!needed.exportedNames.includes(n) && !fileForced[vi].includes(n)) fileForced[vi].push(n);
		}
	}
	const fileReexports: string[][] = [];
	for (let vi = 0; vi < fileKeys.length; vi += 1) fileReexports.push([]);
	for (let vi = 0; vi < fileKeys.length; vi += 1) {
		const needed = fileResults[vi];
		for (let mi = 0; mi < needed.neededModules.length; mi += 1) {
			const target = needed.neededModules[mi];
			const ti = fileIndexOf.get(target);
			if (ti == null) {
				if (layout.outRelOf.has(target)) throw new Error(`internal: ${fileKeys[vi]} imports from ${target}, which was not emitted`);
				continue;
			}
			if (ti == vi) continue;
			for (const n of needed.neededNames[mi]) {
				if (!fileResults[ti].exportedNames.includes(n) && !fileForced[ti].includes(n)) fileForced[ti].push(n);
			}
		}
		for (let mi = 0; mi < needed.namespaceModules.length; mi += 1) {
			const ti = fileIndexOf.get(needed.namespaceModules[mi]);
			if (ti == null) continue;
			for (const n of needed.namespaceNames[mi]) {
				const instFile = layout.instanceFileOf.get(n);
				if (instFile != null && instFile != fileKeys[ti]) {
					const line = `export { ${n} } from "${relSpecBetween(layout.outRelOf.get(fileKeys[ti])!, layout.outRelOf.get(instFile)!)}";\n`;
					if (!fileReexports[ti].includes(line)) fileReexports[ti].push(line);
					continue;
				}
				if (!fileResults[ti].exportedNames.includes(n) && !fileForced[ti].includes(n)) fileForced[ti].push(n);
			}
		}
	}
	for (let fi = 0; fi < fileKeys.length; fi += 1) {
		let code = fileResults[fi].code;
		const forced = fileForced[fi];
		const placedAt = placed.paths.indexOf(fileKeys[fi]);
		const wrappers = wrapperImports.get(fileKeys[fi]);
		if (wrappers != null) {
			code = `${code}import { ${wrappers!.join(", ")} } from "${relSpecBetween(layout.outRelOf.get(fileKeys[fi])!, placedBoundRel)}";\n`;
		}
		if (placedAt >= 0) {
			code = `${code}import { ${placedImports[placedAt].join(", ")} } from "${relSpecBetween(layout.outRelOf.get(fileKeys[fi])!, placedBoundRel)}";\n`;
			for (const n of placedTreeNames[placedAt]) {
				if (!forced.includes(n)) forced.push(n);
			}
		}
		if (forced.length > 0) {
			forced.sort();
			code = `${code}export { ${forced.join(", ")} };\n`;
		}
		for (const line of fileReexports[fi]) code = `${code}${line}`;
		const outPath = `${outRoot}/${layout.outRelOf.get(fileKeys[fi])!}`;
		ensureDir(dirname(outPath));
		if (opts.sourcemap) {
			const mapName = `${basename(outPath)}.map`;
			const smap = fileResults[fi].smap;
			const stdIgnored = ignoredFileIndexes(smap, (p: string): boolean => stdRoot != "" && p.startsWith(stdRoot));
			writeOutput(opts, `${outPath}.map`, toSourceMapJson(smap, basename(outPath), mapDirOf(outPath), readSourceText, stdIgnored));
			code = `${code}\n//# sourceMappingURL=${mapName}\n`;
		}
		writeOutput(opts, outPath, code);
	}
	if (boundClassImports.length > 0) {
		let head = "";
		for (const c of boundClassImports) {
			head = `${head}import { ${c[1]} as ${c[2]} } from "${relSpecBetween(placedBoundRel, layout.outRelOf.get(c[0])!)}";\n`;
		}
		writeOutput(opts, `${outRoot}/${placedBoundRel}`, head + boundCode);
	}

	const outRels: string[] = [];
	for (const mp of unitPaths) { outRels.push(layout.outRelOf.get(mp) ?? ""); }
	publishJsDeclarations(opts, outRoot, declarations);
	publishJsDeclarations(opts, outRoot, sourceDeclarations);
	if (sourceDeclarationPackage != "") {
		publishJsDeclarations(opts, outRoot, [{ sourcePath: "", outRel: sourceDeclarationPackage, text: '{"type":"module"}\n' }]);
	}
	resetProgramActorsJs(graph.dispatchRegistry);
	return { outRoot, entries, sourceDeclarations, sourceDeclarationRoot, sourceDeclarationPackage, modulePaths: unitPaths, moduleOutRels: outRels, instanceOwners, instanceOutRels, declarations, dependencies, testNames: moduleTestNames, testFuncs: moduleTestFuncs };
}

export function cmdRunJS(filePath: string, opts: CliOptions): void {
	filePath = canonicalModulePath(opts.system, filePath);
	const t0 = performance.now();
	const tree = emitJSModuleTree(filePath, opts, false, "");

	if (opts.showTime) printTiming("compiled", t0);

	let entryRel = "";
	for (let i = 0; i < tree.modulePaths.length; i += 1) {
		if (tree.modulePaths[i] == filePath) entryRel = tree.moduleOutRels[i];
	}
	const entryJs = `${tree.outRoot}/${entryRel}`;
	if (opts.verbose) verboseLog(`exec node ${entryJs}`);
	const node = findOnPath("node");
	if (node == "") {
		console.log(`${error("error")}: msc run --target=js needs node on PATH`);
		exit(1);
	}
	const forwarded: string[] = [entryJs];
	for (const arg of opts.extraArgs) { forwarded.push(arg); }
	exit(execFile(node, forwarded));
}

// ===== Test (JS backend) =====
// Same module tree as cmdRunJS plus a generated harness. The harness owns the
// reporting format so `msc test` reads identically on both targets; the
// assertion shims are installed on globalThis before the test modules are
// dynamically imported, because the emitted power-assert calls are bare
// identifiers with no import to bind them.

function jsTestHarnessSource(): string {
	const lines: string[] = [
		"const RESET = \"\\u001b[0m\", GREEN = \"\\u001b[32m\", RED = \"\\u001b[31m\", CYAN = \"\\u001b[36m\", DIM = \"\\u001b[2m\";",
		"let paSource = \"\", paEntries = [], paPending = null;",
		"globalThis.__paBegin = (src) => { paSource = src; paEntries = []; paPending = null; };",
		"globalThis.__paValueStr = (col, label, val) => { paEntries.push({ col, label, val: JSON.stringify(val) }); };",
		"globalThis.__paValueNum = (col, label, val) => { paEntries.push({ col, label, val: String(val) }); };",
		"globalThis.__paValueInt = (col, label, val) => { paEntries.push({ col, label, val: String(val) }); };",
		"globalThis.__paValueBool = (col, label, val) => { paEntries.push({ col, label, val: val ? \"true\" : \"false\" }); };",
		"globalThis.__paEnd = () => {",
		"  const sorted = paEntries.slice().sort((a, b) => b.col - a.col);",
		"  const out = [paSource];",
		"  for (const e of sorted) out.push(\"  \" + e.label + \" => \" + e.val);",
		"  paPending = out;",
		"};",
		"globalThis.__msAssertFail = (msg, file, line) => {",
		"  const err = new Error(msg);",
		"  err.msAssert = true; err.msDefect = true; err.msFile = file; err.msLine = line; err.msDiag = paPending;",
		"  paPending = null;",
		"  throw err;",
		"};",
		"export async function run(modules) {",
		"  let filesPassed = 0, filesFailed = 0, testsPassed = 0, testsFailed = 0;",
		"  const failures = [];",
		"  const t0 = Date.now();",
		"  const namespaces = [];",
		"  for (const mod of modules) namespaces.push(await import(mod.spec));",
		"  for (let mi = 0; mi < modules.length; mi += 1) {",
		"    const mod = modules[mi], ns = namespaces[mi];",
		"    const started = Date.now();",
		"    let modFailed = 0;",
		"    for (let i = 0; i < mod.funcs.length; i += 1) {",
		"      try { await ns[mod.funcs[i]](); testsPassed += 1; }",
		"      catch (e) { testsFailed += 1; modFailed += 1; failures.push({ file: mod.path, name: mod.names[i], err: e }); }",
		"    }",
		"    const ms = Date.now() - started;",
		"    if (modFailed > 0) { filesFailed += 1; console.log(RED + \"\\u00d7\" + RESET + \" \" + mod.path + \" (\" + mod.funcs.length + \") \" + DIM + ms + \"ms\" + RESET); }",
		"    else { filesPassed += 1; console.log(GREEN + \"\\u2713\" + RESET + \" \" + mod.path + \" (\" + mod.funcs.length + \") \" + DIM + ms + \"ms\" + RESET); }",
		"  }",
		"  let lastFile = null;",
		"  for (const f of failures) {",
		"    if (f.file !== lastFile) { console.log(\"\\n \" + RED + \"FAIL\" + RESET + \"  \" + f.file + \"\\n\"); lastFile = f.file; }",
		"    console.log(\"  \" + RED + \"\\u00d7 \" + f.name + RESET);",
		"    if (f.err && f.err.msDiag) { console.log(\"    AssertionError:\"); for (const l of f.err.msDiag) console.log(\"    \" + l); }",
		"    else { console.log(\"    AssertionError: \" + (f.err && f.err.message ? f.err.message : String(f.err))); }",
		"    if (f.err && f.err.msFile) console.log(\"\\n      \" + DIM + \"at \" + f.err.msFile + \":\" + f.err.msLine + RESET);",
		"    console.log(\"\");",
		"  }",
		"  const total = testsPassed + testsFailed;",
		"  console.log(\"\");",
		"  let filesLine = \" Test Files  \" + GREEN + filesPassed + \" passed\" + RESET;",
		"  if (filesFailed > 0) filesLine += \" | \" + RED + filesFailed + \" failed\" + RESET;",
		"  console.log(filesLine + \" (\" + (filesPassed + filesFailed) + \")\");",
		"  let testsLine = \"      Tests  \" + GREEN + testsPassed + \" passed\" + RESET;",
		"  if (testsFailed > 0) testsLine += \" | \" + RED + testsFailed + \" failed\" + RESET;",
		"  console.log(testsLine + \" (\" + total + \")\");",
		"  console.log(\"   Duration  \" + CYAN + (Date.now() - t0) + \"ms\" + RESET);",
		"  console.log(\"\");",
		"  if (testsFailed > 0) process.exitCode = 1;",
		"}",
	];
	let src = "";
	for (const line of lines) { src = `${src}${line}\n`; }
	return src;
}

export function cmdTestJS(filePath: string, opts: CliOptions): void {
	if (opts.testsIsolated) {
		printError(opts, "--tests-isolated runs a C test binary once per module; the JS test flow has no such run");
		exit(1);
	}
	if (opts.testsNoExec) {
		printError(opts, "--tests-no-exec links a C test binary; the JS test flow links none");
		exit(1);
	}
	if (opts.testsTimeoutSecs > 0) {
		printError(opts, "--tests-timeout holds a deadline on each test of a C test binary; the JS test flow runs none");
		exit(1);
	}
	filePath = canonicalModulePath(opts.system, filePath);
	const t0 = performance.now();
	const tree = emitJSModuleTree(filePath, opts, true, "");

	const harnessRel = "_test/harness.js";
	ensureDir(`${tree.outRoot}/_test`);
	writeOutput(opts, `${tree.outRoot}/${harnessRel}`, jsTestHarnessSource());

	const listed = opts.testsSkipFrom != "" ? listedTests(opts, opts.testsSkipFrom) : [];
	const filters = testFilters(opts.testsFilters);
	const pkg = entryPackage(opts.system, filePath, runtimeStdPath(opts));
	let entries = "";
	for (let i = 0; i < tree.modulePaths.length; i += 1) {
		if (tree.testFuncs[i].length == 0) continue;
		if (!inPackage(pkg, tree.modulePaths[i]) || opts.testsInDir && !underEntryDir(tree.modulePaths[i], filePath)) continue;
		const spec = relSpecBetween(harnessRel, tree.moduleOutRels[i]);
		let funcs = "";
		let names = "";
		for (let ti = 0; ti < tree.testFuncs[i].length; ti += 1) {
			if (skipsListedTest(listed, tree.modulePaths[i], tree.testNames[i][ti])) continue;
			if (filters.length > 0 && !keepsFilteredTest(filters, tree.modulePaths[i], tree.testNames[i][ti])) continue;
			if (funcs != "") { funcs = `${funcs}, `; names = `${names}, `; }
			funcs = `${funcs}"${tree.testFuncs[i][ti]}"`;
			names = `${names}"${escapeJSString(tree.testNames[i][ti])}"`;
		}
		if (funcs == "") continue;
		entries = `${entries}  { path: "${escapeJSString(tree.modulePaths[i])}", spec: "${spec}", funcs: [${funcs}], names: [${names}] },\n`;
	}
	if (opts.testsSkipFrom != "") {
		for (const line of listedTestsReport(listed, opts.testsSkipFrom)) console.log(line);
	}
	for (const line of unmatchedTestFilters(filters)) console.log(line);
	const mainSrc = `import { run } from "./harness.js";\nawait run([\n${entries}]);\n`;
	writeOutput(opts, `${tree.outRoot}/_test/main.js`, mainSrc);

	if (opts.showTime) printTiming("compiled", t0);

	const mainJs = `${tree.outRoot}/_test/main.js`;
	if (opts.verbose) verboseLog(`exec node ${mainJs}`);
	const r = exec(`node ${mainJs}`);
	if (r.ok) {
		if (r.value != "") console.log(r.value);
		exit(0);
	}
	if (r.error.output != "") console.log(r.error.output);
	if (r.error.errorOutput != "") console.log(r.error.errorOutput);
	exit(r.error.exitCode != 0 ? exitCodeBits(r.error.exitCode) : 1);
}

// ===== Raiser (Bytecode VM) Run =====

function entryExports(unitCtxs: CheckerContext[], unitPaths: string[], entryPath: string): ExportedSymInfo[] {
	const at = unitPaths.indexOf(entryPath);
	if (at < 0) return [];
	const entry = findModuleExports(unitCtxs[at].exportRegistry, entryPath);
	return entry != null ? entry.symbols : [];
}

interface RaiserUnits {
	graph: ModuleGraph;
	modules: RaiserModuleInput[];
	unitPaths: string[];
	unitCtxs: CheckerContext[];
	plan: DynamicModulePlan;
	exported: ExportedSymInfo[];
	clonedFrom: HashMap<Symbol, Symbol>;
	reuse: RaiserReuse | null;
	routines: HostRoutines;   // the host routine table the lowered code calls
	restore: () => void;   // puts back the state the check left, which the lowering and codegen of these units wrote a copy of
}

// A kept session's next build lowers from what its check left, not from what this build's lowering adds: the lowering and
// codegen write copies of the lifted ops and of each unit's disambiguation table, and `restore` puts the check's back.
// The nodes a pass took out of a unit's tree go to the build's lowering generation, which its symbols belong to.
function lowerFromCheck(ctxs: CheckerContext[], kept: boolean, generation: CompileArena | null): () => void {
	if (!kept) return (): void => {};
	const tables: HashMap<string, int32>[] = [];
	const outOfTree: int32[] = [];
	for (const ctx of ctxs) {
		outOfTree.push(ctx.outOfTree.length as int32);
		tables.push(ctx.disambTable);
		const copy = new HashMap<string, int32>();
		for (const [name, count] of ctx.disambTable) copy.set(name, count);
		ctx.disambTable = copy;
	}
	const checked = swapLiftedOps(copyLiftedOps());
	const outerDecls = swapCheckedDecls([]);
	return (): void => {
		restoreCheckedDecls(swapCheckedDecls(outerDecls)!);
		swapLiftedOps(checked);
		for (let i = 0; i < ctxs.length; i += 1) {
			ctxs[i].disambTable = tables[i];
			const taken = ctxs[i].outOfTree;
			if (generation == null || taken.length <= outOfTree[i]) continue;
			for (let k = outOfTree[i] as int64; k < taken.length; k += 1) generation.nodes.push(taken[k]);
			taken.shrink(outOfTree[i]);
		}
	};
}

class RaiserReuse {
	session: BuildSession;
	paths: string[];
	shapes: string[] = [];
	memos: (RaiserUnitMemo | null)[] = [];
	clean: boolean[] = [];
	lowered: (RaiserUnitMemo | null)[] = [];
	families: HashMap<string, DispatchFamilyRead>[] = [];
	reads: HashSet<string>[] = [];
	declReads: HashSet<string>[] = [];
	at = new HashMap<string, int32>();
	planned: boolean[] = [];
	fits: (i: int32, memo: RaiserUnitMemo) => boolean = (i: int32, memo: RaiserUnitMemo): boolean => false;
	external: boolean[] = [];
	entry: string;
	constructor(session: BuildSession, paths: string[], entry: string) {
		this.session = session;
		this.paths = paths;
		this.entry = entry;
	}
}

function sameNodes(a: Node[], b: Node[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) if (a[i] !== b[i]) return false;
	return true;
}

function familyOverrides(registry: DispatchRegistry, owner: Symbol, method: string): string {
	const declared = dispatchDeclaredEntry(registry, owner, method);
	const overrides = dispatchOverridesFor(registry, owner, method).map((o: DispMethodEntry): string => lowerSymKey(o.sym));
	overrides.sort();
	return `${declared != null ? lowerSymKey(declared.sym) : "-"}:${overrides.join(",")}`;
}

function familiesMoved(registry: DispatchRegistry, reads: DispatchFamilyRead[]): boolean {
	for (const r of reads) if (familyOverrides(registry, r.owner, r.method) != r.overrides) return true;
	return false;
}

function planRaiserReuse(session: BuildSession, graph: ModuleGraph, paths: string[], ctxs: CheckerContext[], byOwner: HashMap<string, Node[]>, shapes: string[], entry: string): RaiserReuse {
	const reuse = new RaiserReuse(session, paths, entry);
	const everything = session.check.heldChanged != "";
	session.raiserBuilds += 1;
	reuse.fits = (i: int32, memo: RaiserUnitMemo): boolean => !everything && memo.ctx === ctxs[i] && memo.shape == shapes[i] && sameNodes(memo.instances, byOwner.get(paths[i]) ?? []) && !familiesMoved(graph.dispatchRegistry, memo.dispatch);
	for (let i = 0; i < paths.length; i += 1) {
		reuse.at.set(paths[i], i as int32);
		reuse.memos.push(entryReading(session, paths[i], entry) ?? session.raiserUnits.get(paths[i]) ?? null);
		reuse.shapes.push(shapes[i]);
		reuse.families.push(new HashMap<string, DispatchFamilyRead>());
		reuse.reads.push(new HashSet<string>());
		reuse.declReads.push(new HashSet<string>());
		reuse.external.push(false);
		reuse.lowered.push(null);
		reuse.clean.push(false);
		reuse.planned.push(false);
	}
	for (let i = 0; i < paths.length; i += 1) {
		const picked = pickMemo(reuse, i as int32, false);
		if (picked != null) reuse.memos[i] = picked;
		reuse.clean[i] = picked != null;
		reuse.planned[i] = true;
	}
	return reuse;
}

// A unit's memo is keyed by what its lowering read: its own check, routed instances, shape and dispatch families, and the
// lowered and analyzed output of every module whose bodies or lowered facts it read. A path keeps the memos of the
// readings its entries made (one per App and Pages program where a dispatch family or the owner of a lifted hook differs
// between them), and an entry built again tries the reading it last kept first, so it finds its own; a module lowered
// again to the same output leaves its readers as they are.
const RAISER_READINGS_KEPT = 3;

function pickMemo(reuse: RaiserReuse, i: int32, strict: boolean): RaiserUnitMemo | null {
	const held = reuse.session.raiserVariants.get(reuse.paths[i]) ?? [];
	for (const memo of held) if (memo.entries.includes(reuse.entry) && reuse.fits(i, memo) && readsHold(reuse, memo, strict)) return memo;
	for (const memo of held) if (!memo.entries.includes(reuse.entry) && reuse.fits(i, memo) && readsHold(reuse, memo, strict)) return memo;
	return null;
}

// Whether two readings of a module read the same output of the same modules: one that read another output stays a reading
// of its own even when it gave the same output, so the entry whose build made it finds it again.
function sameReadings(a: RaiserUnitMemo, b: RaiserUnitMemo): boolean {
	if (a.reads.length != b.reads.length) return false;
	for (let k = 0; k < a.reads.length; k += 1) if (a.reads[k] != b.reads[k] || a.readDecls[k] != b.readDecls[k] || a.readOutputs[k] != b.readOutputs[k] || a.readAnalyzed[k] != b.readAnalyzed[k]) return false;
	return true;
}

function entryReading(session: BuildSession, path: string, entry: string): RaiserUnitMemo | null {
	for (const memo of session.raiserVariants.get(path) ?? []) if (memo.entries.includes(entry)) return memo;
	return null;
}

// What a module's lowering gives its readers in this build: its lowered and analyzed output, "" while not yet known.
function outputNow(reuse: RaiserReuse, path: string): string[] | null {
	const i = reuse.at.get(path) ?? -1;
	if (i < 0 || !reuse.planned[i]) {
		const held = reuse.session.raiserUnits.get(path) ?? null;
		return held != null ? memoOutputs(held) : null;
	}
	if (reuse.clean[i]) return memoOutputs(reuse.memos[i]!);
	const fresh = reuse.lowered[i];
	return fresh != null ? memoOutputs(fresh) : ["", "", "", ""];
}

function memoOutputs(memo: RaiserUnitMemo): string[] {
	return [memo.output, memo.analyzedOutput, memo.settled, memo.analyzedSettled];
}

function readsHold(reuse: RaiserReuse, memo: RaiserUnitMemo, strict: boolean): boolean {
	for (let k = 0; k < memo.reads.length; k += 1) {
		const now = outputNow(reuse, memo.reads[k]);
		if (now == null) return false;
		const at = memo.readDecls[k] ? 2 : 0;
		if (strict && (now[at] == "" || now[at + 1] == "")) return false;
		if (now[at] != "" && now[at] != memo.readOutputs[k]) return false;
		if (now[at + 1] != "" && now[at + 1] != memo.readAnalyzed[k]) return false;
	}
	return true;
}

function loweredOutput(pristine: Node, ops: KeyedOp[], offers: PublishedOffers): string {
	const parts: string[] = [lowerTreeDigest(pristine)];
	for (const op of ops) parts.push(`${op.key}:${op.canon}`);
	for (let kind = 0; kind < 3; kind += 1) for (let k = 0; k < offers.keys[kind].length; k += 1) parts.push(`${offers.keys[kind][k]}:${lowerTreeDigest(offers.bodies[kind][k])}`);
	return parts.join("|");
}

function analyzedOutput(analyzed: Node, contracts: ContractClaim[]): string {
	return `${lowerTreeDigest(analyzed)}|${contractsText(contracts)}`;
}

function contractsText(contracts: ContractClaim[]): string {
	const parts: string[] = [];
	for (const c of contracts) parts.push(`${lowerSymKey(c.fn)}:${c.clone != null ? lowerSymKey(c.clone!) : "-"}:${c.params.join(",")}:${c.slots.join(",")}`);
	return parts.join("|");
}

function loweredFacts(writes: WriteEffects, path: string, memo: RaiserUnitMemo): string {
	return `${unitFactsText(writes, path)}|${memo.ops.map((op: KeyedOp): string => `${op.key}:${op.canon}`).join("|")}`;
}

function analyzedFacts(writes: WriteEffects, path: string, memo: RaiserUnitMemo): string {
	return `${unitFactsText(writes, path)}|${contractsText(memo.contracts)}`;
}

// A module about to be checked again settles the facts of its kept trees first, while the symbols they name still hold
// what they were lowered with.
function settleChangedUnits(session: BuildSession, graph: ModuleGraph, entry: string): void {
	const paths: string[] = [];
	const memos: RaiserUnitMemo[] = [];
	const changed: int32[] = [];
	for (const path of graph.loadOrder) {
		const memo = entryReading(session, path, entry) ?? session.raiserUnits.get(path) ?? null;
		const mod = findModule(graph, path);
		if (memo == null || mod == null) continue;
		if (memo.source != mod.rawSource) changed.push(memos.length as int32);
		paths.push(path);
		memos.push(memo);
	}
	if (changed.length == 0 || session.check.db == null) return;
	const registry = session.check.db!.dispatchRegistry;
	const fFacts = flowStart();
	const lowered = projectLoopWrites(paths, memos.map((m: RaiserUnitMemo): Node => m.unanalyzed), registry, []);
	const analyzed = projectLoopWrites(paths, memos.map((m: RaiserUnitMemo): Node => m.analyzed), registry, []);
	for (const i of changed) {
		if (memos[i].facts != "") continue;
		memos[i].facts = loweredFacts(lowered, paths[i], memos[i]);
		memos[i].analyzedFacts = analyzedFacts(analyzed, paths[i], memos[i]);
	}
	flowStop("r.facts.before", fFacts);
}

function readingFamilies<T>(registry: DispatchRegistry, into: HashMap<string, DispatchFamilyRead> | null, body: () => T): T {
	if (into == null) return body();
	let outer: DispatchReadSink | null = null;
	outer = installDispatchReadSink(registry, (owner: Symbol, method: string): void => {
		if (outer != null) outer(owner, method);
		const key = `${lowerSymKey(owner)}.${method}`;
		if (!into.has(key)) into.set(key, { owner, method, overrides: "" });
	});
	try {
		return body();
	} finally {
		installDispatchReadSink(registry, outer);
	}
}

// The modules other than `unit` whose bodies or lowered facts the work reads, as the check's body reads record them; in
// `decls`, those of which it read only what their routine declarations settle.
function readingBodies<T>(into: HashSet<string> | null, decls: HashSet<string> | null, unit: string, body: () => T): T {
	if (into == null || decls == null) return body();
	let outer: ((modulePath: string) => void) | null = null;
	outer = installBodyReadSink((modulePath: string): void => {
		if (outer != null) outer(modulePath);
		if (modulePath != unit) into.add(modulePath);
	});
	let outerDecls: ((modulePath: string) => void) | null = null;
	outerDecls = installDeclReadSink((modulePath: string): void => {
		if (outerDecls != null) outerDecls(modulePath);
		else if (outer != null) outer(modulePath);
		if (modulePath != unit) decls.add(modulePath);
	});
	try {
		return body();
	} finally {
		installDeclReadSink(outerDecls);
		installBodyReadSink(outer);
	}
}

function noticingCompileTimeReads<T>(into: string[] | null, body: () => T): T {
	if (into == null) return body();
	let outer: ((key: string, isValue: boolean) => void) | null = null;
	outer = installCompileTimeReadSink((key: string, isValue: boolean): void => {
		if (outer != null) outer(key, isValue);
		into.push(key);
	});
	try {
		return body();
	} finally {
		installCompileTimeReadSink(outer);
	}
}

function raiseCalls(tree: Node): Node[] {
	const calls: Node[] = [];
	const walk = (n: Node): void => {
		if (n.kind == NodeKind.CallExpr || n.kind == NodeKind.NewExpr) calls.push(n);
		forEachChild(n, walk);
	};
	walk(tree);
	return calls;
}

function raiseVerdicts(calls: Node[]): string {
	let text = "";
	for (const call of calls) text += call.flags.has(NodeFlag.RaisingCall) ? (call.flags.has(NodeFlag.NonRaisingCall) ? "b" : "r") : call.flags.has(NodeFlag.NonRaisingCall) ? "n" : "-";
	return text;
}

function clearRaiseVerdicts(calls: Node[]): void {
	for (const call of calls) call.flags = call.flags.excl(NodeFlag.RaisingCall).excl(NodeFlag.NonRaisingCall);
}

function raiserShape(opts: CliOptions, exportRoutines: boolean, reloadsApart: boolean): string {
	return `${loweredConfigText(opts)}|${exportRoutines}|${reloadsApart}`;
}

// A compile with no build session checks under a check session of its own, which owns no arena and carries the table its compile-time runs, lowering and run read.
function lowerRaiserUnits(filePath: string, opts: CliOptions, session: BuildSession | null, exportRoutines: boolean, loaded: string[] | null, given: HostRoutines | null): RaiserUnits {
	if (session != null) {
		enterNameRoot(session, moduleNameProjectRoot(opts.system, filePath, opts.projectRoot));
		startSessionBuild(session);
	} else startSessionlessBuild();
	const check = session != null ? session.check : createCheckSession(false, given != null ? given : compileHostRoutines(opts.system));
	const routines = check.routines;
	loadCompileHosts(routines);
	const config = buildResolverConfig(Target.Raiser, opts, loaded);
	const fCheck = flowStart();
	const checkedGraph = loadAndCheckGraph(filePath, config, opts, check, hostTargetInfo(), GcMode.Drc, false, session != null && session.keep && opts.viaChunks ? (loadedGraph: ModuleGraph): void => settleChangedUnits(session, loadedGraph, canonicalModulePath(opts.system, filePath)) : null);
	const graph = checkedGraph.graph;
	flowStop("r.check", fCheck);
	if (loaded != null) for (const modPath of graph.loadOrder) loaded.push(modPath);

	const entryCanonical = canonicalModulePath(opts.system, filePath);
	const unitPaths: string[] = [];
	const checkedPrograms: Node[] = [];
	const unitCtxs: CheckerContext[] = [];
	for (const modPath of graph.loadOrder) {
		const mod = findModule(graph, modPath);
		if (mod == null) continue;

		if (opts.verbose) verboseLog("compiling " + modPath);
		const checked = graphCheckedModule(checkedGraph, modPath, mod, opts);
		checked.ctx.errors = [];
		if (!(config.stdPath != "" && modPath.startsWith(config.stdPath))) {
			exitOnCheckerErrors(opts, checked.ctx, modPath, mod.rawSource);
		}
		unitPaths.push(modPath);
		checkedPrograms.push(checked.program);
		unitCtxs.push(checked.ctx);
	}
	const reloadable = opts.isHcr || opts.viaChunks ? hcrReloadablePaths(graph, entryCanonical, opts, config.stdPath) : [];
	const kept = session != null && session.keep ? session : null;
	if (kept != null && opts.viaChunks) beginLoweringGeneration(kept);
	let byOwner: HashMap<string, Node[]> | null = null;
	const fRoute = flowStart();
	if (kept != null) {
		const routeOrder: Node[] = [];
		const homes = new HashMap<Node, string>();
		for (const modPath of unitPaths) {
			const created = kept.check.instances.get(modPath);
			if (created == null) continue;
			for (const instNode of created) {
				routeOrder.push(instNode);
				homes.set(instNode, modPath);
			}
		}
		retainCheckedInstances(unitCtxs);
		byOwner = routeInstances(graph.dispatchRegistry.instantiation, routeOrder, (path: string): Node | null => unitProgramAt(unitPaths, checkedPrograms, path), false, homes);
	} else {
		placePendingInstances(graph.dispatchRegistry.instantiation, (path: string): Node | null => unitProgramAt(unitPaths, checkedPrograms, path), unitCtxs, false, true);
	}
	flowStop("r.route", fRoute);
	let reuse: RaiserReuse | null = null;
	const fPlan = flowStart();
	if (kept != null && opts.viaChunks) {
		const shapes = unitPaths.map((path: string): string => raiserShape(opts, exportRoutines, reloadable.includes(path) && chunkReloadsApart(path)));
		reuse = planRaiserReuse(kept, graph, unitPaths, unitCtxs, byOwner!, shapes, entryCanonical);
	} else if (kept != null) {
		kept.raiserUnits.clear();
		kept.raiserVariants.clear();
	}
	flowStop("r.plan", fPlan);
	const relowered = (i: int32): Node => {
		const program = cloneNodeKeepSem(checkedPrograms[i]);
		const routed = byOwner!.get(unitPaths[i]);
		if (routed != null) for (const inst of routed) (program.data as ProgramData).programStmts.push(cloneNodeKeepSem(inst));
		return program;
	};
	for (;;) {
		const unitPrograms: Node[] = [];
		for (let i = 0; i < unitPaths.length; i += 1) unitPrograms.push(kept == null || (reuse != null && reuse.clean[i]) ? checkedPrograms[i] : relowered(i as int32));
		const moved: string[] = [];
		const units = lowerRaiserUnitsOnce(graph, opts, exportRoutines, entryCanonical, config.stdPath, reloadable, unitPaths, unitPrograms, unitCtxs, kept != null, reuse, byOwner, moved, check, relowered, routines);
		if (moved.length == 0) return units;
		flowTally("r.moved", moved.length);
		units.restore();
		for (let i = 0; i < unitPaths.length; i += 1) if (moved.includes(unitPaths[i])) reuse!.clean[i] = false;
	}
}

function lowerRaiserUnitsOnce(graph: ModuleGraph, opts: CliOptions, exportRoutines: boolean, entryCanonical: string, stdPath: string, reloadable: string[], unitPaths: string[], unitPrograms: Node[], unitCtxs: CheckerContext[], kept: boolean, reuse: RaiserReuse | null, byOwner: HashMap<string, Node[]> | null, moved: string[], check: CheckSession | null, relowered: (i: int32) => Node, routines: HostRoutines): RaiserUnits {
	const restore = lowerFromCheck(unitCtxs, kept, reuse != null ? reuse.session.lowering : null);
	try {
		const writeTables = createWriteSummaries(createRoutineDecls(), [], graph.dispatchRegistry);
		const liftTables = createWriteSummaries(createRoutineDecls(), [], graph.dispatchRegistry);
		liftTables.unloweredWritesAnything = true;
		const inlining = new CallInlining(reloadable, routines);
		inlining.keepsCarriedBodies = opts.viaChunks;
		const lowered: Node[] = [];
		const fLower = flowStart();
		const relowering = (): RaiserUnits => ({ graph, modules: [], unitPaths, unitCtxs, plan: new DynamicModulePlan(), exported: [], clonedFrom: new HashMap<Symbol, Symbol>(), reuse, routines, restore });
		if (reuse != null) for (let i = 0; i < unitPaths.length; i += 1) if (!reuse.clean[i]) reuse.lowered[i] = null;
		for (let i = 0; i < unitPrograms.length; i += 1) {
			stopIfRequested(check);
			const modCtx = unitCtxs[i];
			const mod = findModule(graph, unitPaths[i]);
			if (reuse != null && reuse.clean[i] && !readsHold(reuse, reuse.memos[i]!, false)) {
				const other = pickMemo(reuse, i as int32, false);
				if (other != null) reuse.memos[i] = other;
				else {
					reuse.clean[i] = false;
					unitPrograms[i] = relowered(i as int32);
				}
			}
			const memo = reuse != null && reuse.clean[i] ? reuse.memos[i]! : null;
			if (memo != null) {
				readsGeneration(reuse!.session.lowering!, memo.arena);
				if (!opsReplayable(memo.ops)) {
					moved.push(unitPaths[i]);
					return relowering();
				}
				replayOps(memo.ops);
				replayOffers(unitPaths[i], memo.offers);
				for (let k = 0; k < memo.leafKeys.length; k += 1) inlining.leaves.set(memo.leafKeys[k], memo.leafBodies[k]);
				for (const pointed of memo.pointed) pointDeclAt(pointed.sym, pointed.decl, pointed.symType);
				modCtx.errors = memo.errors.slice(0);
				noteUnitDecls(liftTables, unitPaths[i], memo.unanalyzed);
				lowered.push(memo.unanalyzed);
				continue;
			}
			flowTally("r.relowered", 1);
			const opsAt = opMark();
			const declsAt = checkedDeclMark();
			const leavesBefore = new HashSet<string>();
			if (reuse != null) for (const key of inlining.leaves.keys()) leavesBefore.add(key);
			const externalReads: string[] = [];
			if (reuse != null) {
				reuse.reads[i].clear();
				reuse.declReads[i].clear();
				for (const sym of reuse.session.analysedCursors.get(unitPaths[i]) ?? []) sym.symFlags = sym.symFlags.excl(SymbolFlag.Cursor);
			}
			const earlier = reuse != null ? reuse.memos[i] : null;
			if (earlier != null) reuseOps(earlier.ops);
			const transformed = noticingCompileTimeReads(reuse != null ? externalReads : null, (): Node => readingBodies(reuse != null ? reuse.reads[i] : null, reuse != null ? reuse.declReads[i] : null, unitPaths[i], (): Node => {
				const macroExpanded = expandMacros(unitPrograms[i], modCtx);
				if (mod != null) exitOnCheckerErrors(opts, modCtx, unitPaths[i], mod.rawSource);
				const comptimeResolved = evaluateComptimeBlocks(macroExpanded);
				return readingFamilies(graph.dispatchRegistry, reuse != null ? reuse.families[i] : null, (): Node => transformForRaiser(comptimeResolved, modCtx, true, true, liftTables, opts.mode != MODE_DANGER, inlining));
			}));
			dropReusedOps();
			if (mod != null) exitOnCheckerErrors(opts, modCtx, unitPaths[i], mod.rawSource);
			noteUnitDecls(liftTables, unitPaths[i], transformed);
			lowered.push(transformed);
			if (reuse == null) continue;
			const pristine = cloneNodeKeepSem(transformed);
			const fresh = new RaiserUnitMemo(modCtx, reuse.shapes[i], pristine, transformed);
			fresh.arena = reuse.session.lowering;
			fresh.source = mod != null ? mod.rawSource : "";
			fresh.instances = byOwner!.get(unitPaths[i]) ?? [];
			fresh.ops = opsFrom(opsAt);
			if (earlier != null) for (const op of fresh.ops) if (earlier.ops.some((o: KeyedOp): boolean => o.sym === op.sym)) fresh.arena!.symbols.push(op.sym);
			fresh.offers = publishedOffers(unitPaths[i]);
			for (const [key, body] of inlining.leaves) {
				if (leavesBefore.has(key)) continue;
				fresh.leafKeys.push(key);
				fresh.leafBodies.push(body);
			}
			fresh.pointed = pointedSince(declsAt);
			fresh.calls = raiseCalls(pristine);
			fresh.output = loweredOutput(pristine, fresh.ops, fresh.offers);
			reuse.external[i] = externalReads.length > 0;
			if (earlier == null || earlier.facts == "") fresh.settled = fresh.output;
			reuse.lowered[i] = fresh;
			for (let k = 0; k < i; k += 1) {
				if (!reuse.clean[k]) continue;
				const at = reuse.memos[k]!.reads.indexOf(unitPaths[i]);
				if (at < 0) continue;
				const now = reuse.memos[k]!.readDecls[at] ? fresh.settled : fresh.output;
				if (now != "" && reuse.memos[k]!.readOutputs[at] != now) moved.push(unitPaths[k]);
			}
			if (moved.length > 0) return relowering();
		}
		flowStop("r.lower", fLower);
		if (reuse != null) {
			const fFacts = flowStart();
			let writes: WriteEffects | null = null;
			for (let i = 0; i < unitPaths.length; i += 1) {
				if (reuse.clean[i]) continue;
				const fresh = reuse.lowered[i]!;
				if (fresh.settled != "") continue;
				const earlier = reuse.memos[i]!;
				if (writes == null) writes = projectLoopWrites(unitPaths, lowered, graph.dispatchRegistry, []);
				fresh.facts = loweredFacts(writes!, unitPaths[i], fresh);
				fresh.settled = fresh.facts == earlier.facts ? earlier.settled : fresh.output;
			}
			flowStop("r.facts.lowered", fFacts);
			for (let i = 0; i < unitPaths.length; i += 1) if (reuse.clean[i] && !readsHold(reuse, reuse.memos[i]!, false)) moved.push(unitPaths[i]);
			if (moved.length > 0) return relowering();
		}
		const fRaises = flowStart();
		const walks = reuse != null ? new HashMap<Node, KeptRaiseWalk>() : null;
		if (reuse != null) {
			for (let i = 0; i < unitPaths.length; i += 1) {
				if (!reuse.clean[i]) continue;
				const memo = reuse.memos[i]!;
				if (memo.raiseWalk != null) walks!.set(memo.unanalyzed, memo.raiseWalk!);
				else clearRaiseVerdicts(memo.calls);
			}
		}
		if (opts.viaChunks) inferRaises(lowered, graph.dispatchRegistry, true, unitPaths.map((path: string): boolean => reloadable.includes(path) && chunkReloadsApart(path)), [], "raises", null, [], [], walks, true, reuse != null && reuse.session.checkSettledRaises);
		else if (!opts.isHcr) inferRaises(lowered, graph.dispatchRegistry, true, [], [], "raises", null, [], [], walks, true, reuse != null && reuse.session.checkSettledRaises);
		if (reuse != null) for (let i = 0; i < unitPaths.length; i += 1) if (reuse.clean[i]) reuse.memos[i]!.raiseWalk = walks!.get(reuse.memos[i]!.unanalyzed) ?? null;
		flowStop("r.raises", fRaises);
		if (reuse != null) {
			const leftMarked = raiseUnitsLeftMarked(graph.dispatchRegistry);
			for (let i = 0; i < unitPaths.length; i += 1) {
				if (reuse.clean[i]) {
					if (i < leftMarked.length && leftMarked[i]) continue;
					if (raiseVerdicts(reuse.memos[i]!.calls) != reuse.memos[i]!.raises) moved.push(unitPaths[i]);
				} else reuse.lowered[i]!.raises = raiseVerdicts(raiseCalls(lowered[i]));
			}
			if (moved.length > 0) return relowering();
		}
		if (!kept && !opts.isHcr && !opts.viaChunks) noteProgramEdgeReads(writeTables, lowered);
		const fAnalyze = flowStart();
		const modules: RaiserModuleInput[] = [];
		for (let i = 0; i < unitPrograms.length; i += 1) {
			stopIfRequested(check);
			const modCtx = unitCtxs[i];
			const mod = findModule(graph, unitPaths[i]);
			const memo = reuse != null && reuse.clean[i] ? reuse.memos[i]! : null;
			if (memo != null) {
				noteUnitDecls(writeTables, unitPaths[i], memo.unanalyzed);
				restoreContracts(writeTables, memo.contracts);
				modules.push({ modulePath: unitPaths[i], program: memo.analyzed });
				continue;
			}
			const analyze = (): Node => readingBodies(reuse != null ? reuse.reads[i] : null, reuse != null ? reuse.declReads[i] : null, unitPaths[i], (): Node => readingFamilies(graph.dispatchRegistry, reuse != null ? reuse.families[i] : null, (): Node => analyzeForRaiser(lowered[i], modCtx, writeTables)));
			const analyzed = reuse != null ? analyzeKept(reuse.session, writeTables, unitPaths[i], analyze) : analyze();
			if (mod != null) exitOnCheckerErrors(opts, modCtx, unitPaths[i], mod.rawSource);
			if (reuse != null) {
				const fresh = reuse.lowered[i]!;
				fresh.analyzed = analyzed;
				fresh.contracts = contractClaims(writeTables, unitPaths[i]);
				fresh.errors = modCtx.errors.slice(0);
				fresh.analyzedOutput = analyzedOutput(analyzed, fresh.contracts);
			}
			modules.push({ modulePath: unitPaths[i], program: analyzed });
		}

		flowStop("r.analyze", fAnalyze);
		if (reuse != null) {
			const fFacts = flowStart();
			let writes: WriteEffects | null = null;
			for (let i = 0; i < unitPaths.length; i += 1) {
				if (reuse.clean[i]) continue;
				const fresh = reuse.lowered[i]!;
				const earlier = reuse.memos[i];
				fresh.analyzedSettled = fresh.analyzedOutput;
				if (earlier == null || earlier.analyzedFacts == "") continue;
				if (writes == null) writes = projectLoopWrites(unitPaths, modules.map((m: RaiserModuleInput): Node => m.program), graph.dispatchRegistry, []);
				fresh.analyzedFacts = analyzedFacts(writes!, unitPaths[i], fresh);
				if (fresh.analyzedFacts == earlier.analyzedFacts) fresh.analyzedSettled = earlier.analyzedSettled;
			}
			flowStop("r.facts.analyzed", fFacts);
			for (let i = 0; i < unitPaths.length; i += 1) if (reuse.clean[i] && !readsHold(reuse, reuse.memos[i]!, true)) moved.push(unitPaths[i]);
			if (moved.length > 0) return relowering();
		}
		const clonedFrom = new HashMap<Symbol, Symbol>();
		for (const [clone, contract] of writeTables.cloneContracts) clonedFrom.set(clone, contract.fn);
		return { graph, modules, unitPaths, unitCtxs, plan: planDynamicModules(graph, entryCanonical, unitPaths, stdPath), exported: exportRoutines ? entryExports(unitCtxs, unitPaths, entryCanonical) : [], clonedFrom, reuse, routines, restore };
	} catch (e) {
		dropReusedOps();
		restore();
		throw e;
	}
}

function raiserChunkReuse(units: RaiserUnits): ChunkReuse | null {
	const reuse = units.reuse;
	if (reuse == null) return null;
	return {
		held: (mi: int32): HeldChunk | null => {
			const memo = reuse.clean[mi] ? reuse.memos[mi] : null;
			return memo != null && memo.chunk != null ? { chunk: memo.chunk!, notes: memo.notes, rows: memo.declRows } : null;
		},
		compiling: (mi: int32, compile: () => RaiserChunk): RaiserChunk => readingBodies(reuse.reads[mi], reuse.declReads[mi], reuse.paths[mi], (): RaiserChunk => readingFamilies(units.graph.dispatchRegistry, reuse.families[mi], compile)),
	};
}

function keepRaiserUnits(units: RaiserUnits, built: RaiserBuiltChunks): void {
	const reuse = units.reuse;
	if (reuse == null) return;
	const registry = units.graph.dispatchRegistry;
	const session = reuse.session;
	for (let i = 0; i < reuse.paths.length; i += 1) {
		const path = reuse.paths[i];
		let kept = reuse.memos[i];
		if (!reuse.clean[i]) {
			if (reuse.external[i]) {
				session.raiserUnits.delete(path);
				session.raiserVariants.delete(path);
				continue;
			}
			const fresh = reuse.lowered[i]!;
			for (const read of reuse.families[i].values()) fresh.dispatch.push({ owner: read.owner, method: read.method, overrides: familyOverrides(registry, read.owner, read.method) });
			fresh.chunk = built.set.chunks[i];
			fresh.notes = built.notes[i];
			fresh.declRows = built.rows[i];
			fresh.built = session.raiserBuilds;
			fresh.reads = [...reuse.reads[i]];
			for (const read of fresh.reads) fresh.readDecls.push(false);
			for (const read of reuse.declReads[i]) {
				if (reuse.reads[i].has(read)) continue;
				fresh.reads.push(read);
				fresh.readDecls.push(true);
			}
			for (let k = 0; k < fresh.reads.length; k += 1) {
				const now = outputNow(reuse, fresh.reads[k]) ?? ["", "", "", ""];
				const at = fresh.readDecls[k] ? 2 : 0;
				fresh.readOutputs.push(now[at]);
				fresh.readAnalyzed.push(now[at + 1]);
			}
			kept = fresh;
		}
		const held = session.raiserVariants.get(path) ?? [];
		const next: RaiserUnitMemo[] = [kept!];
		for (const memo of held) {
			if (memo === kept || memo.ctx !== kept!.ctx || next.length >= RAISER_READINGS_KEPT) continue;
			memo.entries = memo.entries.filter((e: string): boolean => e != reuse.entry);
			if (memo.output == kept!.output && memo.analyzedOutput == kept!.analyzedOutput && (memo.entries.length == 0 || sameReadings(memo, kept!))) continue;
			next.push(memo);
		}
		if (!kept!.entries.includes(reuse.entry)) kept!.entries.push(reuse.entry);
		session.raiserVariants.set(path, next);
		session.raiserUnits.set(path, kept!);
	}
	const chunks = new HashSet<RaiserChunk>();
	for (const held of session.raiserVariants.values()) for (const memo of held) if (memo.chunk != null) chunks.add(memo.chunk!);
	const bodies = session.raiserBodies;
	const unheld: RaiserChunk[] = [];
	for (const chunk of bodies.keys()) if (!chunks.has(chunk)) unheld.push(chunk);
	for (const chunk of unheld) bodies.delete(chunk);
}

export function compileRaiserChunks(filePath: string, opts: CliOptions, session: BuildSession | null = null, exportRoutines: boolean = false, loaded: string[] | null = null): RaiserBuiltChunks {
	opts.viaChunks = true;
	const units = lowerRaiserUnits(filePath, opts, session, exportRoutines, loaded, null);
	try {
		const built = generateRaiserChunks(units.modules, units.graph.dispatchRegistry, units.routines, runtimeStdPath(opts), units.clonedFrom, units.plan, units.exported, exportRoutines, raiserChunkReuse(units));
		const fKeep = flowStart();
		keepRaiserUnits(units, built);
		flowStop("r.keep", fKeep);
		return built;
	} finally {
		units.restore();
	}
}

export function compileRaiser(filePath: string, opts: CliOptions, session: BuildSession | null = null, exportRoutines: boolean = false, buildNative: boolean = false, loaded: string[] | null = null, routines: HostRoutines | null = null, savedArtifact: uint8[][] | null = null): RaiserModule {
	const units = lowerRaiserUnits(filePath, opts, session, exportRoutines, loaded, routines);
	const graph = units.graph;
	const modules = units.modules;
	const unitPaths = units.unitPaths;
	const unitCtxs = units.unitCtxs;
	if (opts.verbose) verboseLog(`generating bytecode (${modules.length} modules)`);
	const plan = units.plan;
	const exported = units.exported;
	let raiserMod: RaiserModule | null = null;
	let demands: Symbol[] = [];
	let queued: CheckerError[] = [];
	try {
		if (opts.viaChunks) {
			const built = generateRaiserChunks(modules, graph.dispatchRegistry, units.routines, runtimeStdPath(opts), units.clonedFrom, plan, exported, exportRoutines, raiserChunkReuse(units), buildNative);
			keepRaiserUnits(units, built);
			dumpRaiserChunks(built.set);
			const linked = linkRaiserChunks(built);
			raiserMod = linked.module;
			demands = linked.nativeDemands;
			queued = linked.diagnostics;
			if (opts.viaArtifact && !queued.some((e: CheckerError): boolean => e.fatal)) raiserMod = throughArtifact(built.set, opts, units.routines, demands.length == 0 ? savedArtifact : null);
		} else {
			const funcMap = createFuncMap(graph.dispatchRegistry, units.routines, runtimeStdPath(opts));
			if (buildNative) funcMap.nativeDemands = [];
			raiserMod = generateRaiserProject(modules, funcMap, plan, exported, exportRoutines);
			demands = takeNativeDemands(funcMap);
			queued = funcMap.errors;
		}
	} finally {
		units.restore();
	}
	// A site the Raiser cannot compile in the program's own code stops the build; one in a
	// std body stays a warning, because a demanded body can hold a site the run never reaches.
	const hook = opts.structuredErrorHook;
	let refused = 0;
	for (const e of queued) {
		if (e.fatal) refused += 1;
		const severity = e.fatal ? ErrorSeverity.Error : ErrorSeverity.Warning;
		if (hook != null) hook("", { message: e.message, line: e.line, column: e.column, severity });
		else printDiag(`${e.fatal ? red("raiser error") : yellow("raiser warning")}: ${e.message} at ${e.line}:${e.column}`);
	}
	if (refused > 0) stopBuild(opts);
	if (demands.length > 0) loadNativeBridges(demands, unitPaths, unitCtxs, opts, units.routines);
	return raiserMod!;
}

// --via-artifact: the module the run gets is the one the saved bytes load back as.
function throughArtifact(set: RaiserChunkSet, opts: CliOptions, routines: HostRoutines, savedArtifact: uint8[][] | null): RaiserModule {
	const os = definedValue(opts.defines, "os");
	const bytes = encodeRaiserArtifact(set, RAISER_RUNTIME_FINGERPRINT, os, defineIdentity(opts.defines));
	if (savedArtifact != null) savedArtifact.push(bytes);
	const dump = env.get("MSC_RAISER_ARTIFACT_DUMP");
	if (dump != "") {
		const written = writeFileBytes(dump, bytes);
		if (!written.ok) throw new Error(`cannot write the artifact to ${dump}: ${written.error.message}`);
	}
	const loaded = loadRaiserArtifact(bytes, RAISER_RUNTIME_FINGERPRINT, os, routines);
	if (!loaded.ok) throw new Error(`internal: the saved program does not load: ${loaded.error.message}`);
	return loaded.value;
}

function chunkFileName(id: string): string {
	let name = "";
	for (let i = 0; i < id.length; i += 1) {
		const c = id.charAt(i);
		name += (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || (c == "." && i > 0) || c == "-" ? c : "_";
	}
	return name + ".rck";
}

// MSC_RAISER_CHUNKS_DUMP=<dir> writes each chunk's canonical bytes, so a check can compare and measure them.
function dumpRaiserChunks(set: RaiserChunkSet): void {
	const dir = env.get("MSC_RAISER_CHUNKS_DUMP");
	if (dir == "") return;
	ensureDir(dir);
	for (const chunk of set.chunks) {
		const written = writeFileBytes(join(dir, chunkFileName(chunk.id)), encodeRaiserChunk(chunk));
		if (!written.ok) throw new Error(`cannot write the chunk of ${chunk.id} to ${dir}: ${written.error.message}`);
	}
	const program = writeFileBytes(join(dir, "program.rck"), encodeRaiserProgram(set));
	if (!program.ok) throw new Error(`cannot write the program chunk to ${dir}: ${program.error.message}`);
}

function includesHeader(including: string, header: string): boolean {
	const text = readFile(including);
	if (!text.ok) return false;
	const name = basename(header);
	for (const line of text.value.split("\n")) {
		const t = line.trim();
		if (t.startsWith("#") && t.includes("include") && (t.includes(`"${name}"`) || t.includes(`<${name}>`) || t.includes(`/${name}"`))) return true;
	}
	return false;
}

// A header another one includes is not included again, as the C backend emits its includes: a header
// without an include guard would define its inline functions twice.
function uncoveredHeaders(headers: string[]): string[] {
	const kept: string[] = [];
	for (const h of headers) {
		let covered = false;
		for (const other of headers) if (other != h && includesHeader(other, h) && !includesHeader(h, other)) covered = true;
		if (!covered) kept.push(h);
	}
	return kept;
}

function quotedFlag(flag: string): string {
	return `'${flag}'`;
}

function loadNativeBridges(demands: Symbol[], unitPaths: string[], unitCtxs: CheckerContext[], opts: CliOptions, routines: HostRoutines): void {
	resolveCC(opts, stampMemoRoot());
	requirePreparedToolchain(opts);
	const root = runtimeRootOf(opts);
	const includes: string[] = [];
	const sources: string[] = [];
	const flags: string[] = ["-shared", "-fPIC", quotedFlag(`-iquote${root}`)];
	const toolchain = `${opts.ccBinary} ${opts.passC} ${opts.passL}`;
	const modules: string[] = [];
	for (const sym of demands) if (!modules.includes(sym.modulePath)) modules.push(sym.modulePath);
	for (const modPath of unitPaths) if (isProgramModule(modPath, runtimeStdPath(opts)) && !modules.includes(modPath)) modules.push(modPath);
	for (const modPath of modules) {
		const at = unitPaths.indexOf(modPath);
		if (at < 0) throw new Error(`internal: the native extern module ${modPath} is not a unit of the Raiser build`);
		const ctx = unitCtxs[at];
		const dir = dirname(modPath);
		flags.push(quotedFlag(`-I${dir}`));
		const passC = resolveIncludeFlags(opts, ctx.compilerFlags, new HashSet<string>(), dir, root);
		if (passC != "" && !flags.includes(passC)) flags.push(passC);
		for (const header of ctx.includeDirectives.split("\n")) {
			if (header == "") continue;
			const path = header.startsWith("./") || header.startsWith("../") ? join(dir, header) : header;
			if (!includes.includes(path)) includes.push(path);
		}
		for (const entry of ctx.compileDirectives.split("\n")) {
			if (entry == "") continue;
			const tab = entry.indexOf("\t");
			const source = resolveCompileSource(opts, tab < 0 ? entry : entry.slice(0, tab), dir, new HashSet<string>(), root);
			if (sources.includes(source)) continue;
			sources.push(source);
			if (tab >= 0) flags.push(entry.slice(tab + 1));
		}
	}
	const bridges = bridgeSource(demands, uncoveredHeaders(includes));
	let inputs = bridges + flags.join(" ") + toolchain;
	for (const path of sources.concat(includes)) {
		const text = readFile(path);
		if (text.ok) inputs = inputs + "\n" + path + "\n" + text.value;
	}
	const dir = join(compileCacheDir(opts), "raiser-native");
	const key = hashContent(inputs);
	const lib = join(dir, `${key}${soSuffix()}`);
	if (!exists(lib)) {
		ensureDir(dir);
		const cFile = join(dir, `${key}.c`);
		atomicWriteFile(cFile, bridges);
		const staged = writeTmp(lib, "");
		if (staged == "") {
			printDiag(`${red("raiser error")}: cannot create a temp file beside ${lib}`);
			stopBuild(opts);
		}
		let ccFlags = `${flags.join(" ")} ${opts.passC} ${opts.passL}`;
		for (const source of sources) ccFlags = ccFlags + " " + quotedFlag(source);
		const built = compileC(cFile, staged, ccFlags, opts.mode == MODE_DANGER ? MODE_DANGER : MODE_RELEASE, opts.ccCompiler, opts.ccBinary, opts.targetOs);
		if (!built.ok) {
			printDiag(`${red("raiser error")}: cannot build the native bridges of ${demands.map((d) => `'${d.nativeName}'`).join(", ")}: ${built.error.message}\n${built.error.errorOutput}`);
			stopBuild(opts);
		}
		const moved = rename(staged, lib);
		if (!moved.ok && !exists(lib)) {
			printDiag(`${red("raiser error")}: cannot place the native bridge library at ${lib}: ${moved.error.message}`);
			stopBuild(opts);
		}
	}
	const refusal = loadBridgeLibrary(lib, routines);
	if (refusal != null) {
		printDiag(`${red("raiser error")}: ${refusal}`);
		stopBuild(opts);
	}
}

function outputSidecars(opts: CliOptions, outBinary: string): string[] {
	if (opts.targetOs == "emcc") return emccSidecars(outBinary);
	if (opts.targetOs == "solana" && !opts.strip) return [`${outBinary}.debug`];
	return [];
}

// Only a link that writes one file is stored: a debug map, a pdb, an HCR ABI or an emscripten
// bundle would leave its other outputs behind.
function linkStorable(opts: CliOptions, outBinary: string, hcr: boolean): boolean {
	if (hcr || opts.isHcr || opts.targetOs == "emcc" || opts.targetOs == "solana") return false;
	if (opts.appMode != "console" && opts.appMode != "staticlib") return false;
	return pdbLinkArg(opts.mode, opts.targetOs, opts.ccCompiler, outBinary) == "" && dsymutilArgv(opts.mode, opts.targetOs, opts.ccCompiler, "", outBinary).length == 0;
}

export function runRaiser(mod: RaiserModule, programArgv: string[], printSink: RaiserPrintSink, auditLedger: boolean = true, restrictedSource: string = "", hostTurns: boolean = false, selfCommand: string[] | null = null, sinkOnly: boolean = false, routines: HostRoutines = runtimeHostRoutines()): RaiserContext {
	const ctx = createRaiserContext(routines, false);
	ctx.sinkOnly = sinkOnly;
	ctx.auditLedger = auditLedger;
	ctx.hostTurns = hostTurns;
	ctx.restrictedSource = restrictedSource;
	ctx.programArgv = programArgv;
	ctx.selfCommand = selfCommand;
	ctx.printSink = printSink;
	raiserLoad(ctx, mod);
	raiserExecute(ctx);
	closeHostChildren(routines);
	return ctx;
}

// The command that starts the program of this run again: this msc, the run flags that shape how the
// program executes (never output, cache or print flags), then the script; `msc x` takes every word after `x` as the
// command's own, so there its flags come before `x`.
function raiserSelfCommand(opts: CliOptions, filePath: string, commandSpec: string): string[] {
	const flags: string[] = [];
	if (opts.mode == MODE_RELEASE) flags.push("--release");
	if (opts.mode == MODE_DANGER) flags.push("--danger");
	if (opts.viaArtifact) flags.push("--via-artifact");
	else if (opts.viaChunks) flags.push("--via-chunks");
	if (opts.vmIterations > 0) flags.push(`--max-vm-iterations=${opts.vmIterations}`);
	if (opts.gcExplicit) flags.push(`--mm=${opts.gcMode}`);
	if (opts.targetOs != platform) flags.push(`--os=${opts.targetOs}`);
	for (const name of opts.defines.names) {
		if (!isOptionDefine(opts.defines, name)) flags.push(`-d:${name}=${definedValue(opts.defines, name)}`);
	}
	if (commandSpec != "") return [compilerExe, ...flags, "x", commandSpec];
	return [compilerExe, "run", "--target=raiser", ...flags, isAbsolute(filePath) ? normalize(filePath) : normalize(join(cwd(), filePath))];
}

export function cmdRunRaiser(filePath: string, opts: CliOptions, argv0: string = "", commandSpec: string = ""): void {
	const t0 = performance.now();
	const routines = compileHostRoutines(opts.system);
	registerNetworkHosts(routines);
	const raiserMod = compileRaiser(filePath, opts, null, false, true, null, routines);
	if (opts.showTime) printTiming("compiled", t0);

	const programArgv: string[] = [argv0 != "" ? argv0 : filePath];
	for (const a of opts.extraArgs) programArgv.push(a);
	const ctx = runRaiser(raiserMod, programArgv, (text: string): void => { console.log(text); }, opts.mode != MODE_DANGER, "", false, raiserSelfCommand(opts, filePath, commandSpec), false, routines);

	if (ctx.lastError != "") {
		const vm = ctx.vm;
		if (vm == null) throw new Error("internal: a Raiser run reported an error without a VM");
		writeStderr(`Error: ${vm.error}\n`);
		exit(1);
	}

	// A spawned strand that threw with nobody awaiting it is an unhandled
	// rejection — same contract and exit code as msReportOrphanFailures on C.
	if (ctx.orphanFailures.length > 0) {
		for (const msg of ctx.orphanFailures) {
			writeStderr(`Error: unhandled rejection: ${msg}\n`);
		}
		exit(1);
	}

	if (ctx.vm != null && ctx.vm.unsettled) writeStderr("Warning: Detected unsettled await: no task, timer, message or I/O is left to settle it\n");

	// C-target parity: the program's exit code becomes msc's own.
	if (ctx.lastResult.kind == RaiserValueKind.Int) {
		exit(ctx.lastResult.intVal as int32);
	}
}

test "msc run --hcr needs the std/hcr engine in the program's graph" {
	const graph = createModuleGraph();
	assert hcrHostMissesEngine(graph, "/std");
	addModule(graph, createModule(canonicalModulePath(null, "/std/hcr/engine.cms")));
	assert !hcrHostMissesEngine(graph, "/std");
}

test "the prelude pack key names every define a std when-block can read" {
	const onChain = createDefineTable();
	initDefines(onChain, "c", "solana", "sbf", "manual", 0);
	const onHost = createDefineTable();
	initDefines(onHost, "c", "linux", "amd64", "drc", 0);
	const onHostFlagged = createDefineTable();
	initDefines(onHostFlagged, "c", "linux", "amd64", "drc", 0);
	applyDefineSwitch(onHostFlagged, "-d:probeFlag");
	const onBare = createDefineTable();
	initDefines(onBare, "c", "bare", "amd64", "manual", 0);

	const chainKey = preludePackKey("/key/std", ".rms", onChain);
	const hostKey = preludePackKey("/key/std", ".rms", onHost);
	const flaggedKey = preludePackKey("/key/std", ".rms", onHostFlagged);
	const bareKey = preludePackKey("/key/std", ".rms", onBare);
	assert preludePackKey("/key/std", ".rms", onChain) == chainKey;

	assert chainKey != hostKey;
	assert hostKey != flaggedKey;
	assert bareKey != hostKey;
	assert bareKey != chainKey;
}

test "a test run and a JS run each get an out root of their own per entry file" {
	assert testRootName("/p/src/a.test.ms") != testRootName("/p/src/b.test.ms");
	assert testRootName("/p/x/a.test.ms") != testRootName("/p/y/a.test.ms");
	assert testRootName("/p/src/a.test.ms") == testRootName("/p/src/a.test.ms");
	assert entryRootName("run", "/p/a/main.ms") != entryRootName("run", "/p/b/main.ms");
	assert entryRootName("run", "/p/a/main.ms") != entryRootName("test", "/p/a/main.ms");
}
