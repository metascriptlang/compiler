// Raiser codegen — Top-level generator + tests
// AST Program → RaiserModule bytecode.


import {
	Node, NodeKind, NodeFlag, ProgramData, FunctionDeclData, Symbol, SymbolFlag, SymbolKind, DeclKind, VariableDeclData, Type, TypeKind,
	ExportDeclData, DecoratedDeclData, ExprStmtData,
	ClassDeclData, MethodDeclData, ConstructorDeclData, PropertyDeclData
} from "../../ast/node";
import { forEachChild, anyDescendant, Visit } from "../../ast/visitor";
import { isScopeBoundary } from "../../ast/shape";
import { parseSource } from "../../parser/statements/validation";
import { RaiserOpcode, RaiserInstruction, RaiserRegClass, raiserABC } from "../../raiser/bytecode";
import {
	RaiserValueKind, raiserNil, raiserInt, raiserConstString,
	heapObjectGetField, heapObjectGetString, heapObjectGetObjectHandle, heapStringText,
	heapArrayGet, heapArrayLen
} from "../../raiser/value";
import {
	RaiserModule, RaiserFunction, RaiserExport,
	createRaiserFunction, createRaiserModule
} from "../../raiser/module";
import { DynamicModulePlan, evaluationPositions } from "../../module/graph";
import { mangleModuleName, buildModuleNameRoots } from "../c/names";
import { RaiserContext, createContext, load, execute } from "../../raiser/context";
import { HostRoutines } from "../../raiser/hostRegistry";
import {
	RaiserFuncMap, RaiserGlobalMap, createFuncMap,
	createCompState, allocPackedBlock, allocReg, emitInst, emitLoadConst, emitRet, emitImplicitReturn, allocRef, allocDyn,
	addConst, declareLocal, declaredSymbol, constructorKey, resetTemps,
	registerRaiserFuncDemand, clearRaiserFuncDemand,
	setRaiserModulePath, getRaiserModulePath,
	RaiserCompState,
	isScalarClass, allocBool, emitBranchIfFalsy, emitJumpPlaceholder, patchJumpTo, codeLen, createCompiledFunction,
	resolveStaticInitGuard, queueRaiserDiagnostics,
} from "./context";
import { linkExternsToExports } from "./exportLink";
import { compileStmt, compileBodyReleasingOnRaise, threadConstantTests, dropDeadConstantLoads, swapLoopWrites, projectLoopWrites } from "./statements";
import { bodyIsErrorBlind } from "../../checker/raises";
import { compilePackedExpr, compileExpr, staticCalleeIndex, emitsRoutine, classTypeOperand, compileHostForward, runtimeHostName, noteHostSignature, wordAddressNode, isCountedInlineSlot, zeroInlineCountedSlot, isCountedInline } from "./expressions";
import { createLegacyEntry, locationResult } from "./packedCalls";
import { packedSlotShapeOf, countedSlotShapeOf } from "./valueCopy";
import { createVmLayouts } from "./layout";
import { RaiserSlotShape } from "../../raiser/bytecode";
import { HiddenDerefData, HiddenStdConvData, ArrayAccessData, ReturnStmtData, CallExprData, UnaryExprData, BinaryExprData, MemberExprData } from "../../ast/node";
import { skipModifier, TypeVisitSet, typeKey, isSinkTypeForParam } from "../../checker/types";
import { isFrameOwnershipCall, countedBlockHook } from "./drcLower";
import { raiserCountedBlockEligible } from "../../analyzer/classify";
import { emitZeroValue, allocFor, regClassOf, zeroScalar, fieldInst, layoutOf, slotKindsOf, addressedStructOf, addressedRefTo, isInlineSlot } from "./valueCopy";
import { registerCoreParsers } from "../../parser/statements/core";
import { checkProgram } from "../../checker/checkPass";
import { lowerStaticFieldReads } from "../../transform/lowering/staticLower";
import { lowerLentFirst, lentFirstLocation, lentFirstClass, lentFirstParam } from "./lentFirst";
import { ctorBodiesOnDemand, isCtorSignature } from "../../checker/ctorRoutine";
import { transformForRaiser } from "../../transform/raiserLowering";
import { CallInlining } from "../../transform/lowering/iterInline";
import { swapLiftedOps, LiftedOpsState } from "../../transform/lowering/destructorLifting";
import { enterCompilerFuncs, leaveCompilerFuncs } from "../../transform/util";
import { analyzeProgram } from "../../analyzer/index";
import { WriteSummaries, createRoutineDecls, createWriteSummaries } from "../../analyzer/writeEffects";
import { CheckerContext, GcMode, ExportedSymInfo, DispatchRegistry, createDispatchRegistry, dispatchEntryFor } from "../../checker/context";
import { unboxFloat } from "../../raiser/marshal";
import { createDefineTable } from "../../compiler/defines";

registerCoreParsers();

// --- Unwrap ExportDecl / DecoratedDecl to find inner declaration of a given kind ---

function unwrapToKind(node: Node, targetKind: NodeKind): Node | null {
	if (node.kind == targetKind) return node;
	return match (node.kind) {
		NodeKind.ExportDecl => {
			const d = node.data as ExportDeclData;
			return unwrapToKind(d.exportedDecl, targetKind);
		},
		NodeKind.DecoratedDecl => {
			const d = node.data as DecoratedDeclData;
			return unwrapToKind(d.decoratedNode, targetKind);
		},
		_ => null,
	};
}

export function unwrapToFuncDecl(node: Node): Node | null {
	return unwrapToKind(node, NodeKind.FunctionDecl);
}

export function unwrapToClassDecl(node: Node): Node | null {
	return unwrapToKind(node, NodeKind.ClassDecl);
}

// --- Top-level: AST → RaiserModule ---
// Two-phase compilation:
//   Phase 1: Collect FunctionDecl names → assign module indices
//   Phase 2: Compile each function body + top-level code

export function analyzeForRaiser(program: Node, ctx: CheckerContext, tables: WriteSummaries): Node {
	const outer = enterCompilerFuncs(ctx.compilerFuncs, ctx.table.identCache);
	try {
		ctx.gcMode = GcMode.Drc;
		return lowerLentFirst(lowerStaticFieldReads(analyzeProgram(program, ctx, tables, true)), ctx);
	} finally {
		leaveCompilerFuncs(outer);
	}
}

export function underLiftedOps<T>(lifted: LiftedOpsState | null, body: () => T): T {
	const outer = swapLiftedOps(lifted);
	try {
		return body();
	} finally {
		swapLiftedOps(outer);
	}
}

export function lowerForRaiser(program: Node, ctx: CheckerContext, lifted: LiftedOpsState | null = null, inlining: CallInlining = new CallInlining([], null)): Node {
	const lowered = underLiftedOps(lifted, (): Node => analyzeForRaiser(transformForRaiser(program, ctx, true, false, null, true, inlining), ctx, createWriteSummaries(createRoutineDecls(), [], ctx.dispatchRegistry)));
	keepLiftedOpBodies(lowered);
	return lowered;
}

function keepLiftedOpBodies(program: Node): void {
	for (const stmt of (program.data as ProgramData).programStmts) {
		const fnNode = unwrapToFuncDecl(stmt);
		const sym = fnNode != null ? fnNode.resolvedSym : null;
		if (sym != null && sym.symFlags.has(SymbolFlag.GeneratedOp)) sym.declNode = fnNode!;
	}
}

export function generateRaiser(program: Node, dispatchRegistry: DispatchRegistry, routines: HostRoutines | null): RaiserModule {
	const input: RaiserModuleInput = { modulePath: "main", program: program };
	const modules: RaiserModuleInput[] = [];
	modules.push(input);
	return generateRaiserProject(modules, dispatchRegistry, routines);
}

// --- Expression-body detection ---
// Returns true if the node is an expression (not a statement), used to detect
// arrow function expression bodies like `(x) => x * 2`.

function isExpressionBody(node: Node): boolean {
	const k = node.kind;
	return k != NodeKind.BlockStmt && k != NodeKind.ReturnStmt &&
		k != NodeKind.IfStmt && k != NodeKind.WhileStmt &&
		k != NodeKind.ForStmt && k != NodeKind.ForOfStmt &&
		k != NodeKind.ExprStmt && k != NodeKind.VariableDecl &&
		k != NodeKind.DoWhileStmt;
}


export function paramSymbolsOf(decl: Node, name: string): Symbol[] {
	if (decl.paramSyms == null) throw new Error(`internal: the Raiser routine '${name}' reached codegen without parameter symbols`);
	return decl.paramSyms!;
}

function ctorArity(ctorSyms: Symbol[]): int32 {
	return ctorSyms.length > 0 ? ctorSyms.length - 1 : 0;
}

// --- Compile a function body ---

export function runtimeParamSyms(decl: Node, name: string): Symbol[] {
	const params = paramSymbolsOf(decl, name);
	const fnType = decl.nodeType;
	if (fnType == null || fnType.kind != TypeKind.Function) return params;
	const kept: Symbol[] = [];
	for (let i = 0; i < params.length; i += 1) {
		const t = i < fnType.typeChildren.length ? fnType.typeChildren[i] : null;
		if (t != null && t.kind == TypeKind.Void) continue;
		kept.push(params[i]);
	}
	return kept;
}

// An address taken of a struct of scalars is the address of its frame block or of its cell, so the local stays a frame block; every other address needs the local to be a cell.
function markAddressTaken(s: RaiserCompState, taken: Node): void {
	if (wordAddressNode(s, taken)) return;
	markLegacyRoot(s, taken);
}

function markLegacyRoot(s: RaiserCompState, node: Node): void {
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null) s.legacyRoots.add(node.resolvedSym);
	forEachChild(node, (child: Node): void => markLegacyRoot(s, child));
}

export function collectLegacyRoots(s: RaiserCompState, node: Node, legacyParams: Symbol[] = []): void {
	collectLegacyRootsOf(s, [node], legacyParams);
}

function collectLegacyRootsOf(s: RaiserCompState, nodes: Node[], legacyParams: Symbol[] = []): void {
	const aliases: Symbol[] = [];
	for (const node of nodes) collectRootsIn(s, node, aliases);
	for (const param of legacyParams) if (s.legacyRoots.has(param) || aliases.includes(param)) s.legacyRoots.add(param);
	let grew = true;
	while (grew) {
		grew = false;
		for (let i = 0; i < aliases.length; i += 2) {
			const a = aliases[i];
			const b = aliases[i + 1];
			if (s.legacyRoots.has(a) != s.legacyRoots.has(b)) {
				s.legacyRoots.add(a);
				s.legacyRoots.add(b);
				grew = true;
			}
		}
	}
}

function collectRootsIn(s: RaiserCompState, node: Node, aliases: Symbol[]): void {
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		if (d.arguments.length > 0 && locationResult(s, node.nodeType, new TypeVisitSet())) markAddressTaken(s, d.arguments[0]);
		if (isFrameOwnershipCall(s.funcMap.instantiation, d)) {
			for (const arg of d.arguments) collectRootsIn(s, arg.kind == NodeKind.HiddenAddr ? (arg.data as HiddenDerefData).expr : arg, aliases);
			return;
		}
	}
	if (node.kind == NodeKind.HiddenAddr) markAddressTaken(s, node);
	if ((node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) && skipModifier(node.nodeType)?.kind == TypeKind.Span) markLegacyRoot(s, (node.data as HiddenStdConvData).convExpr);
	if (node.kind == NodeKind.UnaryExpr && (node.data as UnaryExprData).unaryOp == "&") markLegacyRoot(s, (node.data as UnaryExprData).operand);
	if (node.kind == NodeKind.ArrayAccess && (node.data as ArrayAccessData).index.kind != NodeKind.NumberLiteral) markLegacyRoot(s, (node.data as ArrayAccessData).array);
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator == "=" && d.left.kind == NodeKind.Identifier && d.right.kind == NodeKind.Identifier && d.left.resolvedSym != null && d.right.resolvedSym != null) { aliases.push(d.left.resolvedSym); aliases.push(d.right.resolvedSym); }
	}
	if (node.kind == NodeKind.VariableDecl) {
		const init = (node.data as VariableDeclData).initializer;
		if (node.resolvedSym != null && init != null && init.kind == NodeKind.Identifier && init.resolvedSym != null) { aliases.push(node.resolvedSym); aliases.push(init.resolvedSym); }
	}
	forEachChild(node, (child: Node): void => collectRootsIn(s, child, aliases));
}

interface CountedScan {
	s: RaiserCompState;
	candidates: HashSet<Symbol>;
	sunk: HashSet<Symbol>;
	selfIdx: int32;
	selfParams: Symbol[];
	resultCounted: boolean;
}

// A local or parameter whose every use is converted to a counted frame block: the declaration, an object literal assigned
// or sunk into it, a copy of it into another such local, a field read, its destroy and its wasMoved, and its pass as an
// argument to a routine whose parameter is a counted block, and, in a routine whose result is a counted block, its return. One
// use outside that list leaves it a cell. The answer is whether every return of such a routine hands on a counted value.
export function collectCountedLocals(s: RaiserCompState, body: Node, params: Symbol[] = [], selfIdx: int32 = -1, selfParams: Symbol[] = [], resultCounted: boolean = false): boolean {
	const scan: CountedScan = { s, candidates: new HashSet<Symbol>(), sunk: new HashSet<Symbol>(), selfIdx, selfParams, resultCounted };
	const found: Symbol[] = [];
	for (const param of params) {
		scan.candidates.add(param);
		found.push(param);
	}
	findCountedLocals(body, scan, found);
	if (found.length == 0) return !resultCounted || countedReturnsOk(s, body, scan);
	let before = -1;
	for (let count = found.length; count != before; ) {
		before = count;
		scan.sunk = new HashSet<Symbol>();
		scanCountedUses(body, [], false, scan);
		count = 0;
		for (const sym of found) if (scan.candidates.has(sym)) count += 1;
	}
	for (const sym of found) if (scan.candidates.has(sym) && !s.legacyRoots.has(sym)) s.countedLocals.add(sym);
	return !resultCounted || countedReturnsOk(s, body, scan);
}

function findCountedLocals(node: Node, scan: CountedScan, found: Symbol[]): void {
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null && raiserCountedBlockEligible(scan.s.funcMap.instantiation, node.nodeType)) {
		const init = (node.data as VariableDeclData).initializer;
		if (init == null || init.kind == NodeKind.NullLiteral || init.kind == NodeKind.ObjectLiteral || init.kind == NodeKind.Identifier || init.kind == NodeKind.CallExpr && callReturnsCountedBlock(scan, init.data as CallExprData)) {
			scan.candidates.add(node.resolvedSym);
			found.push(node.resolvedSym);
		}
	}
	forEachChild(node, (child: Node): void => findCountedLocals(child, scan, found));
}

function callReturnsCountedBlock(scan: CountedScan, call: CallExprData): boolean {
	const idx = staticCalleeIndex(scan.s, call);
	if (idx < 0) return false;
	const plan = scan.s.funcMap.packed.get(idx);
	if (plan != null) return plan.shape.result.block && plan.resultType != null && raiserCountedBlockEligible(scan.s.funcMap.instantiation, plan.resultType);
	return idx == scan.selfIdx && scan.resultCounted;
}

function scanCountedUses(node: Node, up: Node[], inFunction: boolean, scan: CountedScan): void {
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null && scan.candidates.has(node.resolvedSym)) {
		const init = (node.data as VariableDeclData).initializer;
		if (init != null && init.kind == NodeKind.Identifier && (init.resolvedSym == null || !scan.candidates.has(init.resolvedSym))) scan.candidates.delete(node.resolvedSym);
	}
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null && scan.candidates.has(node.resolvedSym) && (inFunction || !admitsCountedUse(node, up, scan))) {
		scan.candidates.delete(node.resolvedSym);
	}
	const nested = inFunction || isScopeBoundary(node);
	up.push(node);
	forEachChild(node, (child: Node): void => scanCountedUses(child, up, nested, scan));
	up.pop();
}

function passesToCountedBlock(scan: CountedScan, call: CallExprData, id: Node): boolean {
	if (id.nodeType == null || id.resolvedSym == null) return false;
	const idx = staticCalleeIndex(scan.s, call);
	if (idx < 0) return false;
	const plan = scan.s.funcMap.packed.get(idx);
	let slot: int32 = 0;
	let found = false;
	for (const arg of call.arguments) {
		if (arg.nodeType != null && arg.nodeType.kind == TypeKind.Void) continue;
		if (arg.kind == NodeKind.Identifier && arg.resolvedSym == id.resolvedSym) {
			found = true;
			const block = plan != null ? slot < plan.shape.params.length && plan.shape.params[slot].block && typeKey(plan.paramTypes[slot]) == typeKey(id.nodeType)
				: idx == scan.selfIdx && slot < scan.selfParams.length && scan.candidates.has(scan.selfParams[slot]) && typeKey(scan.selfParams[slot].symbolType!) == typeKey(id.nodeType);
			if (!block) return false;
		}
		slot += 1;
	}
	return found;
}

// The argument `arg` of the call sits in a by-address position of its callee: a `ref`, `out` or borrowed parameter of a struct the
// Raiser holds by its address, or the lent-first parameter, so the callee reads and writes the local's frame block through its address.
function passesByAddress(scan: CountedScan, call: CallExprData, arg: Node): boolean {
	const fnType = skipModifier(call.callee.nodeType);
	if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length != call.arguments.length) return false;
	const at = call.arguments.indexOf(arg);
	if (at < 0) return false;
	return addressedRefTo(scan.s, fnType.typeChildren[at]) != null || at == 0 && lentFirstLocation(scan.s, fnType) && lentFirstParam(fnType) != null && addressedStructOf(scan.s, lentFirstParam(fnType)) != null;
}

// The conversion `node` makes a `Ptr` of a struct the Raiser holds by its address, or a `Ptr<void>`, out of the address of a local.
function isAddressPointer(scan: CountedScan, node: Node): boolean {
	const t = skipModifier(node.nodeType);
	if (t == null || t.kind != TypeKind.Ptr || t.typeReturn == null) return false;
	const pointee = skipModifier(t.typeReturn);
	return pointee != null && (pointee.kind == TypeKind.Void || addressedStructOf(scan.s, pointee) != null);
}

function isParam(scan: CountedScan, id: Node): boolean {
	return id.resolvedSym != null && scan.selfParams.includes(id.resolvedSym);
}

function admitsCountedUse(id: Node, up: Node[], scan: CountedScan): boolean {
	const candidates = scan.candidates;
	const sunk = scan.sunk;
	const parent = up.length > 0 ? up[up.length - 1] : null;
	const grand = up.length > 1 ? up[up.length - 2] : null;
	if (parent == null) return false;
	if (parent.kind == NodeKind.CallExpr) {
		const call = parent.data as CallExprData;
		return call.callee != id && passesToCountedBlock(scan, call, id);
	}
	if (parent.kind == NodeKind.ReturnStmt) return scan.resultCounted && !isParam(scan, id);
	if (parent.kind == NodeKind.VariableDecl) return parent.resolvedSym != null && candidates.has(parent.resolvedSym);
	if (parent.kind == NodeKind.BinaryExpr) {
		const d = parent.data as BinaryExprData;
		if (d.operator == "=" && d.left.kind == NodeKind.Identifier && d.right.kind == NodeKind.Identifier && d.left.resolvedSym == d.right.resolvedSym) return grand != null && grand.kind == NodeKind.ExprStmt;
		return d.operator == "=" && d.left == id && !isParam(scan, id) && (d.right.kind == NodeKind.ObjectLiteral || d.right.kind == NodeKind.CallExpr && callReturnsCountedBlock(scan, d.right.data as CallExprData)) && grand != null && grand.kind == NodeKind.ExprStmt;
	}
	if (parent.kind == NodeKind.TypeAssertion) return isAddressPointer(scan, parent);
	if (parent.kind == NodeKind.HiddenAddr) {
		if (grand != null && grand.kind != NodeKind.CallExpr) return isAddressPointer(scan, grand);
		if (grand == null || grand.kind != NodeKind.CallExpr) return false;
		const call = grand.data as CallExprData;
		const hook = countedBlockHook(scan.s.funcMap.instantiation, call);
		if (hook == 0) return call.callee != parent && !isParam(scan, id) && passesByAddress(scan, call, parent);
		if (hook == 3) {
			if (call.arguments[0] == parent && isParam(scan, id)) return false;
			const other = unwrapAddr(call.arguments[call.arguments[0] == parent ? 1 : 0]);
			if (call.arguments[0] == parent && other.kind == NodeKind.MemberExpr && isCountedInline(scan.s, other)) return true;
			return other.kind == NodeKind.Identifier && other.resolvedSym != null && candidates.has(other.resolvedSym);
		}
		if (call.arguments[0] == parent) {
			if (hook == 1) return true;
			if (hook != 2 || isParam(scan, id)) return false;
			const source = unwrapAddr(call.arguments[1]);
			return source.kind == NodeKind.ObjectLiteral || source.kind == NodeKind.Identifier && source.resolvedSym != null && candidates.has(source.resolvedSym);
		}
		if (hook != 2 || call.arguments[1] != parent || id.resolvedSym == null || sunk.has(id.resolvedSym)) return false;
		const dest = unwrapAddr(call.arguments[0]);
		if (dest.kind != NodeKind.Identifier || dest.resolvedSym == null || !candidates.has(dest.resolvedSym)) return false;
		sunk.add(id.resolvedSym);
		return true;
	}
	if (parent.kind == NodeKind.MemberExpr && (parent.data as MemberExprData).object == id) {
		const at = id.nodeType != null ? countedFieldIndex(id.nodeType, (parent.data as MemberExprData).property) : -1;
		if (at < 0 || grand == null) return false;
		const field = countedFieldType(id.nodeType!, at);
		if (field.kind == TypeKind.String) return grand.kind == NodeKind.MemberExpr && (grand.data as MemberExprData).object == parent;
		if (grand.kind == NodeKind.BinaryExpr) return (grand.data as BinaryExprData).left != parent;
		return grand.kind != NodeKind.HiddenAddr && grand.kind != NodeKind.UnaryExpr && grand.kind != NodeKind.UpdateExpr;
	}
	return false;
}

function countedReturnsOk(s: RaiserCompState, node: Node, scan: CountedScan): boolean {
	if (isScopeBoundary(node)) return true;
	if (node.kind == NodeKind.ReturnStmt) {
		const arg = (node.data as ReturnStmtData).argument;
		if (arg == null) return true;
		if (arg.kind == NodeKind.ObjectLiteral) return true;
		if (arg.kind == NodeKind.CallExpr) return callReturnsCountedBlock(scan, arg.data as CallExprData);
		return arg.kind == NodeKind.Identifier && arg.resolvedSym != null && s.countedLocals.has(arg.resolvedSym) && !scan.selfParams.includes(arg.resolvedSym);
	}
	let ok = true;
	forEachChild(node, (child: Node): void => { if (ok && !countedReturnsOk(s, child, scan)) ok = false; });
	return ok;
}

function unwrapAddr(node: Node): Node {
	return node.kind == NodeKind.HiddenAddr ? (node.data as HiddenDerefData).expr : node;
}

function countedBody(t: Type): Type {
	let body = t;
	while ((body.kind == TypeKind.Alias || body.kind == TypeKind.GenericInstance) && body.typeReturn != null) body = body.typeReturn;
	return body;
}

function countedFieldIndex(t: Type, name: string): int32 {
	return countedBody(t).typeNames.indexOf(name) as int32;
}

function countedFieldType(t: Type, at: int32): Type {
	return countedBody(t).typeChildren[at];
}

export function planPackedRoutine(funcMap: RaiserFuncMap, idx: int32, params: Symbol[], body: Node, routine: Symbol | null, entryIdx: int32): boolean {
	if (routine == null || routine.symbolType == null || runtimeHostName(funcMap.routines, routine) != "" || routine.symFlags.has(SymbolFlag.GeneratedOp) || dispatchEntryFor(funcMap.dispatchRegistry, routine) != null) return false;
	const resultType = routine.symbolType.typeReturn;
	const s = createCompState(funcMap);
	if (locationResult(s, resultType, new TypeVisitSet())) return false;
	collectLegacyRoots(s, body);
	const countedCandidates = params.filter((param: Symbol): boolean => !s.legacyRoots.has(param) && raiserCountedBlockEligible(funcMap.instantiation, param.symbolType));
	let resultCounted = raiserCountedBlockEligible(funcMap.instantiation, resultType) && !isExpressionBody(body);
	if (countedCandidates.length > 0 || resultCounted) {
		if (!collectCountedLocals(s, body, countedCandidates, idx, params, resultCounted) && resultCounted) {
			resultCounted = false;
			s.countedLocals = new HashSet<Symbol>();
			collectCountedLocals(s, body, countedCandidates, idx, params, false);
		}
	}
	const layouts = createVmLayouts();
	const paramTypes: Type[] = [];
	const shapes: RaiserSlotShape[] = [];
	let block = false;
	for (const param of params) {
		paramTypes.push(param.symbolType!);
		const address = params.indexOf(param) == 0 && lentFirstLocation(s, routine.symbolType) && addressedStructOf(s, param.symbolType) != null;
		const packed = !address && !s.legacyRoots.has(param) ? packedSlotShapeOf(funcMap.instantiation, layouts, param.symbolType) ?? (s.countedLocals.has(param) ? countedSlotShapeOf(funcMap.instantiation, layouts, param.symbolType) : null) : null;
		const shape: RaiserSlotShape = packed ?? { words: 1, block: false };
		shapes.push(shape);
		if (shape.block) block = true;
	}
	const result: RaiserSlotShape = packedSlotShapeOf(funcMap.instantiation, layouts, resultType) ?? (resultCounted ? countedSlotShapeOf(funcMap.instantiation, layouts, resultType) : null) ?? { words: 1, block: false };
	if (!block && !result.block) return false;
	const sinkParams: boolean[] = [];
	for (const formal of routine.symbolType.typeChildren) if (formal.kind != TypeKind.Void) sinkParams.push(isSinkTypeForParam(formal));
	funcMap.packed.set(idx, { paramTypes, resultType, shape: { result, params: shapes }, sinkParams, entryIdx });
	return true;
}

export function compileFuncBody(funcMap: RaiserFuncMap, fnName: string, paramSyms: Symbol[], body: Node, globals: RaiserGlobalMap | null = null, routine: Symbol | null = null): RaiserFunction {
	const s = createCompState(funcMap);
	if (globals != null) s.globals = globals;

	const idx = routine != null ? funcMap.symbolIndices.get(routine) : null;
	const packed = idx != null ? funcMap.packed.get(idx) : null;
	const legacyParams: Symbol[] = [];
	for (let i = 0; i < paramSyms.length; i += 1) if (packed == null || !packed.shape.params[i].block) legacyParams.push(paramSyms[i]);
	collectLegacyRoots(s, body, legacyParams);
	const countedParams: Symbol[] = [];
	for (let i = 0; i < paramSyms.length; i += 1) if (packed != null && packed.shape.params[i].block && raiserCountedBlockEligible(funcMap.instantiation, paramSyms[i].symbolType)) countedParams.push(paramSyms[i]);
	const resultCounted = packed != null && packed.shape.result.block && raiserCountedBlockEligible(funcMap.instantiation, packed.resultType);
	if (!collectCountedLocals(s, body, countedParams, idx != null ? idx : -1, paramSyms, resultCounted)) throw new Error(`internal: '${fnName}' is planned with a counted block result but a return in the body hands on another value`);
	for (const param of countedParams) if (!s.countedLocals.has(param)) throw new Error(`internal: parameter '${param.name}' is planned as a counted block but a use in the body keeps it a cell`);
	s.resultType = routine != null && routine.symbolType != null ? routine.symbolType.typeReturn : null;
	s.resultShape = packed != null ? packed.shape.result : null;
	for (let i = 0; i < paramSyms.length; i += 1) {
		const param = paramSyms[i];
		const shape = packed != null ? packed.shape.params[i] : null;
		if (i == 0 && routine != null && lentFirstLocation(s, routine.symbolType)) s.lentParam = param;
		const reg = shape != null && shape.block ? allocPackedBlock(s, shape) : param == s.lentParam ? allocReg(s, lentFirstClass(s, routine!.symbolType)) : allocFor(s, param.symbolType);
		declareLocal(s, param, reg, false, shape);
	}

	const hostName = routine != null ? runtimeHostName(s.funcMap.routines, routine) : "";
	if (hostName != "") {
		emitRet(s, compileHostForward(s, hostName, paramSyms, routine!.symbolType != null ? routine!.symbolType.typeReturn : null));
		noteHostSignature(s, routine!, hostName);
	} else if (isExpressionBody(body)) {
		if (s.resultShape != null && s.resultShape.block) emitRet(s, compilePackedExpr(s, body, s.resultType!).base, s.resultShape);
		else emitRet(s, compileExpr(s, body));
	} else {
		compileStmt(s, body);
	}

	emitImplicitReturn(s);
	threadConstantTests(s);
	dropDeadConstantLoads(s);

	return createCompiledFunction(s, fnName, paramSyms.length, packed != null ? packed.shape : null);
}

// --- Class constructor compilation ---
// Creates ClassName_new(params...): allocates object, sets property defaults,
// executes ctor body, returns this.



function storeZeroFields(s: RaiserCompState, thisReg: int32, thisType: Type | null, classBody: Node[], fresh: boolean): void {
	for (let ci = 0; ci < classBody.length; ci += 1) {
		if (classBody[ci].kind == NodeKind.PropertyDecl) {
			const pd = classBody[ci].data as PropertyDeclData;
			const slot = layoutOf(thisType).indexOf(pd.propName);
			if (!pd.propIsStatic && isCountedInlineSlot(s, thisType, slot)) zeroInlineCountedSlot(s, thisReg, thisType, slot);
			if (pd.propIsStatic || isInlineSlot(s, thisType, slot) || fresh && zeroedByNewObject(s, thisType, pd.propName, classBody[ci].nodeType)) continue;
			const fieldReg = emitZeroValue(s, classBody[ci].nodeType);
			const nameIdx = addConst(s, raiserConstString(pd.propName));
			emitInst(s, fieldInst(s, thisType, pd.propName, RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, thisReg, nameIdx, fieldReg));
		}
	}
}

// NewObject lays a cell out with every byte zero, which is already the zero of a word, float or bool slot.
function zeroedByNewObject(s: RaiserCompState, thisType: Type | null, name: string, fieldType: Type | null): boolean {
	const slot = layoutOf(thisType).indexOf(name);
	if (slot < 0) return false;
	const cls = slotKindsOf(s, thisType)[slot];
	if (cls != RaiserRegClass.Word && cls != RaiserRegClass.Float && cls != RaiserRegClass.Bool || regClassOf(s, fieldType) != cls) return false;
	const zero = zeroScalar(s, fieldType);
	return (zero.kind == RaiserValueKind.Int || zero.kind == RaiserValueKind.Bool) && zero.intVal == 0 || zero.kind == RaiserValueKind.Float && zero.floatVal == 0.0;
}

export function compileClassInit(
	funcMap: RaiserFuncMap,
	className: string, classBody: Node[],
	ctorSyms: Symbol[], ctorBody: Node | null, globals: RaiserGlobalMap | null = null
): RaiserFunction {
	const s = createCompState(funcMap);
	if (globals != null) s.globals = globals;
	const thisReg = allocRef(s);
	s.receiverReg = thisReg;
	if (ctorBody != null) collectLegacyRoots(s, ctorBody, ctorSyms);
	for (let i = 0; i < ctorSyms.length; i += 1) {
		declareLocal(s, ctorSyms[i], i == 0 ? thisReg : allocFor(s, ctorSyms[i].symbolType));
	}
	storeZeroFields(s, thisReg, ctorSyms.length > 0 ? ctorSyms[0].symbolType : null, classBody, false);
	if (ctorBody != null) {
		compileStmt(s, ctorBody);
	}
	emitImplicitReturn(s);
	return createCompiledFunction(s, className + "_init", ctorArity(ctorSyms) + 1);
}


export function compileClassConstructor(
	funcMap: RaiserFuncMap,
	className: string, classBody: Node[],
	ctorSyms: Symbol[], ctorBody: Node | null, globals: RaiserGlobalMap | null = null,
	classSym: Symbol | null = null
): RaiserFunction {
	const s = createCompState(funcMap);
	if (globals != null) s.globals = globals;

	if (ctorBody != null) collectLegacyRoots(s, ctorBody, ctorSyms);

	// Declare ctor params
	const arity = ctorArity(ctorSyms);
	for (let i = 1; i < ctorSyms.length; i += 1) {
		declareLocal(s, ctorSyms[i], allocFor(s, ctorSyms[i].symbolType));
	}

	// Create this object
	const thisReg = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.NewObject, thisReg, classTypeOperand(s, className, classSym), 0));
	s.receiverReg = thisReg;
	if (ctorSyms.length > 0) declareLocal(s, ctorSyms[0], thisReg);

	storeZeroFields(s, thisReg, ctorSyms.length > 0 ? ctorSyms[0].symbolType : null, classBody, true);

	// Execute constructor body
	if (ctorBody != null) {
		if (bodyIsErrorBlind(s.funcMap.dispatchRegistry, ctorBody)) compileStmt(s, ctorBody);
		else compileBodyReleasingOnRaise(s, ctorBody, thisReg);
	}

	// Always return this
	emitRet(s, thisReg);

	return createCompiledFunction(s, className + "_new", arity);
}

// --- Incremental append into a shared image (comptime engine) ---
// Compiles a program's functions and classes into an existing image + funcMap, assigning
// each an ABSOLUTE index (base + local position) so Call/closure funcIdx resolve
// image-wide with no relocation. Returns the
// absolute index assigned to `wantFn` (-1 if not present).
interface RaiserReservedSlot { idx: number; fnName: string; paramSyms: Symbol[]; body: Node; routine: Symbol | null; }
interface RaiserReservedCtor { idx: number; initIdx: number; className: string; classBody: Node[]; ctorSyms: Symbol[]; ctorBody: Node | null; classSym: Symbol | null; }

export function appendProgramToImage(image: RaiserModule, funcMap: RaiserFuncMap, program: Node, wantFn: string, wantSym: Symbol | null = null): int32 {
	const pd = program.data as ProgramData;
	let wantIdx = -1;

	const reserved: RaiserReservedSlot[] = [];
	const ctors: RaiserReservedCtor[] = [];

	for (let i = 0; i < pd.programStmts.length; i += 1) {
		const fnNode = unwrapToFuncDecl(pd.programStmts[i]);
		if (fnNode != null && emitsRoutine(fnNode, (fnNode.data as FunctionDeclData).fnFlags)) {
			const fd = fnNode.data as FunctionDeclData;
			const idx = image.functions.length;
			image.functions.push(raiserPlaceholderFunc());
			funcMap.symbolIndices.set(declaredSymbol(fnNode, fd.fnName), idx);
			if (fd.fnName == wantFn) {
				wantIdx = idx;
				if (wantSym != null) funcMap.symbolIndices.set(wantSym, idx);
			}
			reserved.push({ idx, fnName: fd.fnName, paramSyms: runtimeParamSyms(fnNode, fd.fnName), body: fd.fnBody, routine: fnNode.resolvedSym });
		}
		const classNode = unwrapToClassDecl(pd.programStmts[i]);
		if (classNode != null) {
			const cd = classNode.data as ClassDeclData;
			const classSym = declaredSymbol(classNode, cd.className);
			const wantsClass = cd.className + "_new" == wantFn;
			const bodies: (Node | null)[] = [];
			for (const member of cd.classBody) {
				if (member.kind == NodeKind.MethodDecl && emitsRoutine(member, (member.data as MethodDeclData).methodFlags)) {
					const md = member.data as MethodDeclData;
					const methodKey = `${cd.className}_${md.methodName}`;
					const idx = image.functions.length;
					image.functions.push(raiserPlaceholderFunc());
					funcMap.symbolIndices.set(declaredSymbol(member, methodKey), idx);
					reserved.push({ idx, fnName: methodKey, paramSyms: paramSymbolsOf(member, methodKey), body: md.methodBody, routine: null });
				} else if (member.kind == NodeKind.ConstructorDecl && !isCtorSignature(member)) {
					bodies.push(member);
				}
			}
			if (bodies.length == 0 && !ctorBodiesOnDemand(classSym)) bodies.push(null);
			for (const member of bodies) {
				const body = member != null ? declaredSymbol(member, `${cd.className} constructor`) : null;
				const ctorIdx = image.functions.length;
				image.functions.push(raiserPlaceholderFunc());
				const initIdx = image.functions.length;
				image.functions.push(raiserPlaceholderFunc());
				const key = constructorKey(classSym, body);
				funcMap.ctorIndices.set(key, ctorIdx);
				if (body != null) funcMap.symbolIndices.set(body, initIdx);
				if (key == classSym) {
					funcMap.initIndices.set(classSym, initIdx);
					if (wantsClass) wantIdx = ctorIdx;
					if (wantsClass && wantSym != null) {
						funcMap.ctorIndices.set(wantSym, ctorIdx);
						funcMap.initIndices.set(wantSym, initIdx);
					}
				}
				ctors.push({ idx: ctorIdx, initIdx, className: cd.className, classBody: cd.classBody, ctorSyms: member != null ? paramSymbolsOf(member, `${cd.className} constructor`) : [], ctorBody: member != null ? (member.data as ConstructorDeclData).ctorBody : null, classSym });
			}
		}
	}

	for (const r of reserved) {
		if (planPackedRoutine(funcMap, r.idx as int32, r.paramSyms, r.body, r.routine, image.functions.length as int32)) image.functions.push(raiserPlaceholderFunc());
	}
	for (let i = 0; i < reserved.length; i += 1) {
		const r = reserved[i];
		const func = compileFuncBody(funcMap, r.fnName, r.paramSyms, r.body, null, r.routine);
		image.functions[r.idx] = func;
		const packed = funcMap.packed.get(r.idx as int32);
		if (packed != null) image.functions[packed.entryIdx] = createLegacyEntry(funcMap, r.idx as int32, func, packed.paramTypes, packed.resultType, packed.sinkParams);
	}
	for (const c of ctors) {
		image.functions[c.idx] = compileClassConstructor(funcMap, c.className, c.classBody, c.ctorSyms, c.ctorBody, null, c.classSym);
		image.functions[c.initIdx] = compileClassInit(funcMap, c.className, c.classBody, c.ctorSyms, c.ctorBody);
	}
	return wantIdx;
}

function raiserPlaceholderFunc(): RaiserFunction {
	const code: RaiserInstruction[] = [raiserABC(RaiserOpcode.Halt, 0, 0, 0)];
	return createRaiserFunction("__placeholder", code, [], 0, 0, 1);
}

// --- Project-level compilation ---
// Unity build: flatten all modules' functions into a single RaiserModule.
// VM needs zero changes — Call opcode already indexes by position.

export interface RaiserModuleInput {
	modulePath: string;
	program: Node;
}

interface RaiserProjectDecl {
	modulePath: string;
	isCtor: boolean;
	isInit: boolean;
	classSym: Symbol | null;
	fnName: string;
	paramSyms: Symbol[];
	body: Node;
	className: string;
	classBody: Node[];
	ctorBody: Node;
	routine: Symbol | null;
}

function hasGlobal(globals: RaiserGlobalMap, symbol: Symbol): boolean {
	for (const entry of globals.items) {
		if (entry.symbol == symbol) return true;
	}
	return false;
}

export function collectRaiserGlobals(node: Node, globals: RaiserGlobalMap, nextSlot: int32): int32 {
	const isStaticField = node.kind == NodeKind.PropertyDecl && (node.data as PropertyDeclData).propIsStatic;
	if ((node.kind == NodeKind.VariableDecl || isStaticField) && node.resolvedSym != null
			&& (node.resolvedSym.symFlags.has(SymbolFlag.Global) || isStaticField) && !hasGlobal(globals, node.resolvedSym)) {
		const index = nextSlot;
		nextSlot += 1;
		let initGuard: int32 = -1;
		if (!isStaticField && node.resolvedSym.symFlags.has(SymbolFlag.StaticLocal)
			&& (node.data as VariableDeclData).declKind == DeclKind.Const && (node.data as VariableDeclData).initializer != null) {
			initGuard = nextSlot;
			nextSlot += 1;
		}
		globals.items.push({ symbol: node.resolvedSym, index, initGuard });
	}
	forEachChild(node, (child: Node): void => {
		nextSlot = collectRaiserGlobals(child, globals, nextSlot);
	});
	return nextSlot;
}

function topLevelAwaitVerdict(n: Node): Visit {
	return match (n.kind) {
		NodeKind.AwaitExpr => Visit.Hit,
		NodeKind.FunctionDecl | NodeKind.FunctionExpr | NodeKind.ArrowFunction => Visit.Skip,
		NodeKind.MethodDecl | NodeKind.ClassDecl => Visit.Skip,
		_ => Visit.Descend,
	};
}

export function hasTopLevelAwait(node: Node): boolean {
	return anyDescendant(node, topLevelAwaitVerdict);
}

export interface RaiserModuleBody {
	init: RaiserFunction;
	deinit: RaiserFunction | null;
}

// What a top-level statement is to a reload (docs/HCR.md §Per-symbol registry, "Init runs on every load").
enum ReloadPiece {
	Declaration,   // emits no code
	Global,        // a module variable: its initializer runs when its storage is new
	StaticSet,     // a static field's initializer, likewise
	Temp,          // a statement temporary: runs with the statements that read it
	Statement,     // runs on the module's first load only
}

function declarationOf(stmt: Node): Node {
	let decl = stmt;
	if (decl.kind == NodeKind.ExportDecl && (decl.data as ExportDeclData).exportedDecl.kind != NodeKind.ExprStmt) decl = (decl.data as ExportDeclData).exportedDecl;
	if (decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
	return decl;
}

function staticSetGuard(s: RaiserCompState, stmt: Node): int32 {
	if (stmt.kind != NodeKind.ExprStmt) return -1;
	const expr = (stmt.data as ExprStmtData).expr;
	if (expr == null || expr.kind != NodeKind.BinaryExpr || (expr.data as BinaryExprData).operator != "=") return -1;
	const target = (expr.data as BinaryExprData).left;
	if (target.kind != NodeKind.MemberExpr || target.resolvedSym == null || !target.resolvedSym.symFlags.has(SymbolFlag.Static)) return -1;
	return resolveStaticInitGuard(s, target.resolvedSym);
}

function reloadPieceOf(s: RaiserCompState, stmt: Node): ReloadPiece {
	const decl = declarationOf(stmt);
	return match (decl.kind) {
		NodeKind.FunctionDecl | NodeKind.ImportDecl | NodeKind.ClassDecl | NodeKind.EnumDecl | NodeKind.InterfaceDecl | NodeKind.StructDecl | NodeKind.TypeAliasDecl => ReloadPiece.Declaration,
		NodeKind.VariableDecl => decl.resolvedSym != null && decl.resolvedSym.symFlags.has(SymbolFlag.Global) ? ReloadPiece.Global : ReloadPiece.Temp,
		_ => staticSetGuard(s, decl) >= 0 ? ReloadPiece.StaticSet : ReloadPiece.Statement,
	};
}

function readsSymbol(stmt: Node, sym: Symbol): boolean {
	return anyDescendant(stmt, (n: Node): Visit => n.kind == NodeKind.Identifier && n.resolvedSym == sym ? Visit.Hit : Visit.Descend);
}

// Jumps past what follows unless one of `guards` (global slots, read as "not yet set") is unset.
function emitUnlessAnyUnset(s: RaiserCompState, guards: int32[]): int32 {
	const run: int32[] = [];
	for (const guard of guards) {
		const held = allocDyn(s);
		emitInst(s, raiserABC(RaiserOpcode.LoadGlobal, held, guard, 0));
		run.push(emitBranchIfFalsy(s, held));
	}
	const past = emitJumpPlaceholder(s);
	for (const at of run) patchJumpTo(s, at, codeLen(s));
	return past;
}

function compileReloadPiece(s: RaiserCompState, stmt: Node, piece: ReloadPiece, firstLoad: int32): void {
	if (piece == ReloadPiece.Statement || piece == ReloadPiece.StaticSet) {
		const guard = piece == ReloadPiece.Statement ? firstLoad : staticSetGuard(s, declarationOf(stmt));
		const past = emitUnlessAnyUnset(s, [guard]);
		if (piece == ReloadPiece.StaticSet) {
			const set = allocDyn(s);
			emitLoadConst(s, set, raiserInt(1));
			emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, set, guard, 0));
		}
		compileStmt(s, stmt);
		patchJumpTo(s, past, codeLen(s));
		return;
	}
	compileStmt(s, stmt);
}

// A chunk's top-level code under reload: each piece keeps its own guard, and a statement temporary runs with every
// statement up to its last reader when one of their guards is unset (the module's first load, or a new variable).
// A statement inside such a group runs with it, unguarded: it is the temporary's own move, clear or destroy, which
// must run whenever the temporary is made. Consecutive statements share one guard, because the move-out peepholes
// (moveTempOf, movedIntoPackedStorage) fuse a statement with the one emitted right before it.
function compileReloadableBody(s: RaiserCompState, stmts: Node[], firstLoad: int32, kept: int32): void {
	const pieces: ReloadPiece[] = [];
	for (const stmt of stmts) pieces.push(reloadPieceOf(s, stmt));
	let i = 0;
	while (i < stmts.length) {
		if (pieces[i] == ReloadPiece.Statement) {
			const past = emitUnlessAnyUnset(s, [firstLoad]);
			while (i < stmts.length && pieces[i] == ReloadPiece.Statement) {
				compileStmt(s, stmts[i]);
				resetTemps(s, kept);
				i += 1;
			}
			patchJumpTo(s, past, codeLen(s));
			continue;
		}
		if (pieces[i] != ReloadPiece.Temp) {
			compileReloadPiece(s, stmts[i], pieces[i], firstLoad);
			resetTemps(s, kept);
			i += 1;
			continue;
		}
		let end = i;
		for (let k = i; k <= end; k += 1) {
			if (pieces[k] != ReloadPiece.Temp) continue;
			const temp = declarationOf(stmts[k]).resolvedSym;
			if (temp == null) continue;
			for (let j = stmts.length - 1; j > end; j -= 1) {
				if (readsSymbol(stmts[j], temp!)) {
					end = j;
					break;
				}
			}
		}
		const guards: int32[] = [];
		let unconditional = false;
		for (let k = i; k <= end; k += 1) {
			let guard: int32 = -1;
			if (pieces[k] == ReloadPiece.Statement) guard = firstLoad;
			else if (pieces[k] == ReloadPiece.StaticSet) guard = staticSetGuard(s, declarationOf(stmts[k]));
			else if (pieces[k] == ReloadPiece.Global) {
				guard = resolveStaticInitGuard(s, declarationOf(stmts[k]).resolvedSym);
				if (guard < 0) unconditional = true;
			}
			if (guard >= 0 && !guards.includes(guard)) guards.push(guard);
		}
		if (guards.length == 0) guards.push(firstLoad);
		const past = unconditional ? -1 : emitUnlessAnyUnset(s, guards);
		for (let k = i; k <= end; k += 1) {
			if (pieces[k] == ReloadPiece.Statement) compileStmt(s, stmts[k]);
			else compileReloadPiece(s, stmts[k], pieces[k], firstLoad);
		}
		if (past >= 0) patchJumpTo(s, past, codeLen(s));
		resetTemps(s, kept);
		i = end + 1;
	}
}

// A module's top-level code as its `__init<suffix>`, and the destruction of its globals as its `__deinit<suffix>`.
// `firstLoad` >= 0 is a chunk's global marking that its init has run once, so a reload runs the init again without
// repeating first-load work.
export function compileModuleBody(program: Node, funcMap: RaiserFuncMap, globals: RaiserGlobalMap, suffix: string, hostKeepsGlobals: boolean, firstLoad: int32 = -1, carried: HashSet<Node> | null = null): RaiserModuleBody {
	const stmts: Node[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) if (carried == null || !carried.has(stmt)) stmts.push(stmt);
	const s = createCompState(funcMap);
	s.globals = globals;
	collectLegacyRootsOf(s, stmts);
	s.defaultResult = allocDyn(s);
	emitLoadConst(s, s.defaultResult, raiserNil());
	const deinit = createCompState(funcMap);
	deinit.globals = globals;

	const body: Node[] = [];
	for (const stmt of stmts) {
		if (stmt.flags.has(NodeFlag.GlobalDestroys)) {
			compileStmt(deinit, stmt);
			resetTemps(deinit);
		} else if (firstLoad >= 0) {
			body.push(stmt);
		} else {
			compileStmt(s, stmt);
			resetTemps(s, s.defaultResult + 1);
		}
	}
	if (firstLoad >= 0) {
		compileReloadableBody(s, body, firstLoad, s.defaultResult + 1);
		const done = allocDyn(s);
		emitLoadConst(s, done, raiserInt(1));
		emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, done, firstLoad, 0));
	}
	let deinitFunc: RaiserFunction | null = null;
	if (deinit.code.length > 0 && !hostKeepsGlobals) {
		const deinitNil = allocDyn(deinit);
		emitLoadConst(deinit, deinitNil, raiserNil());
		emitRet(deinit, deinitNil);
		deinitFunc = createCompiledFunction(deinit, "__deinit" + suffix, 0);
	}

	// Post-process: convert Halt → Ret (init functions return to caller)
	for (let j = 0; j < s.code.length; j += 1) {
		if (s.code[j].op == RaiserOpcode.Halt && s.code[j].b != 1) {
			s.code[j] = raiserABC(RaiserOpcode.Ret, s.code[j].a, 0, 0);
		}
	}

	emitRet(s, s.defaultResult);
	return { init: createCompiledFunction(s, "__init" + suffix, 0), deinit: deinitFunc };
}

export function generateRaiserProject(modules: RaiserModuleInput[], dispatchRegistry: DispatchRegistry, routines: HostRoutines | null, plan: DynamicModulePlan = new DynamicModulePlan(), exported: ExportedSymInfo[] = [], keepGlobals: boolean = false): RaiserModule {
	const outer = swapLoopWrites(projectLoopWrites(modules.map((m: RaiserModuleInput): string => m.modulePath), modules.map((m: RaiserModuleInput): Node => m.program), dispatchRegistry, []));
	try {
		return generateProjectCode(modules, dispatchRegistry, routines, plan, exported, keepGlobals);
	} finally {
		swapLoopWrites(outer);
	}
}

function generateProjectCode(modules: RaiserModuleInput[], dispatchRegistry: DispatchRegistry, routines: HostRoutines | null, plan: DynamicModulePlan, exported: ExportedSymInfo[], keepGlobals: boolean): RaiserModule {
	queueRaiserDiagnostics(linkExternsToExports(modules.map((m: RaiserModuleInput): Node => m.program)));
	const functions: RaiserFunction[] = [];
	const globals: RaiserGlobalMap = { items: [] };
	let globalCount: int32 = 0;
	for (const moduleInput of modules) {
		globalCount = collectRaiserGlobals(moduleInput.program, globals, globalCount);
	}

	// --- Pass 1: Global declaration collection ---
	const globalFuncMap = createFuncMap(dispatchRegistry, routines);
	let funcIdx = 0;
	const projectDecls: RaiserProjectDecl[] = [];
	const exports: RaiserExport[] = [];
	const noNodes: Node[] = [];
	const noSyms: Symbol[] = [];
	const nullNode = null as unknown as Node;
	let actorExitStop = -1;

	// Pass 1a: Collect functions + enums (must match Phase 2 compilation order)
	for (let mi = 0; mi < modules.length; mi += 1) {
		const pd = modules[mi].program.data as ProgramData;
		for (let i = 0; i < pd.programStmts.length; i += 1) {
			const fnNode = unwrapToFuncDecl(pd.programStmts[i]);
			if (fnNode != null && emitsRoutine(fnNode, (fnNode.data as FunctionDeclData).fnFlags)) {
				const fd = fnNode.data as FunctionDeclData;
				globalFuncMap.symbolIndices.set(declaredSymbol(fnNode, fd.fnName), funcIdx);
				const paramSyms = runtimeParamSyms(fnNode, fd.fnName);
				projectDecls.push({ modulePath: modules[mi].modulePath, isInit: false, classSym: null, isCtor: false, fnName: fd.fnName, paramSyms, body: fd.fnBody, className: "", classBody: noNodes, ctorBody: nullNode, routine: fnNode.resolvedSym });
				if (fd.fnName == ACTOR_EXIT_STOP && modules[mi].modulePath.endsWith(ACTOR_RUNTIME_MODULE)) actorExitStop = funcIdx;
				funcIdx += 1;
			}
		}
	}

	for (const info of exported) {
		if (info.sym.symbolKind == SymbolKind.Variable) {
			for (const entry of globals.items) {
				if (entry.symbol == info.sym) exports.push({ name: info.name, funcIdx: -1, arity: 0, sinks: [], global: entry.index });
			}
			continue;
		}
		if (info.sym.symbolKind != SymbolKind.Function) continue;
		const declared = [info.sym];
		for (const ov of info.sym.overloads) declared.push(ov);
		for (const sym of declared) {
			const idx = globalFuncMap.symbolIndices.get(sym);
			if (idx == null) continue;
			const arity = projectDecls[idx].paramSyms.length;
			const sinks: boolean[] = [];
			for (let i = 0; i < arity; i += 1) sinks.push(i < sym.symbolType.typeChildren.length && sym.symbolType.typeChildren[i].kind == TypeKind.Sink);
			exports.push({ name: info.name, funcIdx: idx, arity: arity as int32, sinks, global: -1 });
		}
	}

	// Pass 1b: Collect classes (methods + constructors, must match Phase 2b order)
	for (let mi = 0; mi < modules.length; mi += 1) {
		const pd = modules[mi].program.data as ProgramData;
		for (let i = 0; i < pd.programStmts.length; i += 1) {
			const classNode = unwrapToClassDecl(pd.programStmts[i]);
			if (classNode != null) {
				const cd = classNode.data as ClassDeclData;
				const classSym = declaredSymbol(classNode, cd.className);
				let hasCtor = false;
				// Methods first (must match Phase 2b compilation order)
				for (let ci = 0; ci < cd.classBody.length; ci += 1) {
					if (cd.classBody[ci].kind == NodeKind.MethodDecl && emitsRoutine(cd.classBody[ci], (cd.classBody[ci].data as MethodDeclData).methodFlags)) {
						const md = cd.classBody[ci].data as MethodDeclData;
						const methodKey = `${cd.className}_${md.methodName}`;
						globalFuncMap.symbolIndices.set(declaredSymbol(cd.classBody[ci], methodKey), funcIdx);
						projectDecls.push({ modulePath: modules[mi].modulePath, isInit: false, classSym: null, isCtor: false, fnName: methodKey, paramSyms: paramSymbolsOf(cd.classBody[ci], methodKey), body: md.methodBody, className: "", classBody: noNodes, ctorBody: nullNode, routine: null });
						funcIdx += 1;
					}
				}
				// Constructor second
				for (let ci = 0; ci < cd.classBody.length; ci += 1) {
					if (cd.classBody[ci].kind == NodeKind.ConstructorDecl) {
						hasCtor = true;
						const ctorKey = cd.className + "_new";
						const body = declaredSymbol(cd.classBody[ci], `${cd.className} constructor`);
						const key = constructorKey(classSym, body);
						globalFuncMap.ctorIndices.set(key, funcIdx);
						const ctd = cd.classBody[ci].data as ConstructorDeclData;
						const ctorSyms = paramSymbolsOf(cd.classBody[ci], `${cd.className} constructor`);
						projectDecls.push({ modulePath: modules[mi].modulePath, isInit: false, classSym, isCtor: true, fnName: ctorKey, paramSyms: ctorSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: ctd.ctorBody, routine: null });
						funcIdx += 1;
						if (key == classSym) globalFuncMap.initIndices.set(classSym, funcIdx);
						globalFuncMap.symbolIndices.set(body, funcIdx);
						projectDecls.push({ modulePath: modules[mi].modulePath, isInit: true, classSym, isCtor: false, fnName: cd.className + "_init", paramSyms: ctorSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: ctd.ctorBody, routine: null });
						funcIdx += 1;
					}
				}
				if (!hasCtor) {
					const ctorKey = cd.className + "_new";
					globalFuncMap.ctorIndices.set(classSym, funcIdx);
					projectDecls.push({ modulePath: modules[mi].modulePath, isInit: false, classSym, isCtor: true, fnName: ctorKey, paramSyms: noSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: nullNode, routine: null });
					funcIdx += 1;
					globalFuncMap.initIndices.set(classSym, funcIdx);
					projectDecls.push({ modulePath: modules[mi].modulePath, isInit: true, classSym, isCtor: false, fnName: cd.className + "_init", paramSyms: noSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: nullNode, routine: null });
					funcIdx += 1;
				}
			}
		}
	}

	// --- Pass 2: Reserve slots; bodies compile on demand (roots = init functions) ---
	for (const _dcl of projectDecls) {
		functions.push(raiserPlaceholderFunc());
	}
	for (let i = 0; i < projectDecls.length; i += 1) {
		const dcl = projectDecls[i];
		if (!dcl.isCtor && !dcl.isInit && planPackedRoutine(globalFuncMap, i, dcl.paramSyms, dcl.body, dcl.routine, functions.length as int32)) functions.push(raiserPlaceholderFunc());
	}
	const compiledFlags: boolean[] = [];
	for (const _dcl of projectDecls) {
		compiledFlags.push(false);
	}
	const demandBody = (idx: int32): void => {
		if (idx < 0 || idx >= projectDecls.length) return;
		if (compiledFlags[idx]) return;
		compiledFlags[idx] = true;
		const dcl = projectDecls[idx];
		const prevModule = getRaiserModulePath();
		setRaiserModulePath(dcl.modulePath);
		if (dcl.isInit) {
			functions[idx] = compileClassInit(globalFuncMap, dcl.className, dcl.classBody, dcl.paramSyms, dcl.ctorBody, globals);
		} else if (dcl.isCtor) {
			functions[idx] = compileClassConstructor(globalFuncMap, dcl.className, dcl.classBody, dcl.paramSyms, dcl.ctorBody, globals, dcl.classSym);
		} else {
			functions[idx] = compileFuncBody(globalFuncMap, dcl.fnName, dcl.paramSyms, dcl.body, globals, dcl.routine);
		}
		const packed = globalFuncMap.packed.get(idx);
		if (packed != null) functions[packed.entryIdx] = createLegacyEntry(globalFuncMap, idx, functions[idx], packed.paramTypes, packed.resultType, packed.sinkParams);
		setRaiserModulePath(prevModule);
	};
	registerRaiserFuncDemand(demandBody);
	defer clearRaiserFuncDemand();
	defer setRaiserModulePath("");

	// --- Pass 3: Compile init functions for each module ---
	const hostKeepsGlobals = keepGlobals || exports.length > 0;
	const initIndices: number[] = [];
	const deinitIndices: number[] = [];
	let deinits = 0;
	for (let mi = 0; mi < modules.length; mi += 1) {
		const path = modules[mi].modulePath;
		if (plan.lazy.has(path) && !plan.records.includes(path)) {
			initIndices.push(-1);
			deinitIndices.push(-1);
			continue;
		}
		setRaiserModulePath(path);
		const body = compileModuleBody(modules[mi].program, globalFuncMap, globals, `_${mi}`, hostKeepsGlobals);
		if (body.deinit != null) {
			functions.push(body.deinit!);
			deinits += 1;
		}
		deinitIndices.push(body.deinit != null ? functions.length - 1 : -1);
		functions.push(body.init);
		initIndices.push(functions.length - 1);
	}
	const runs = evaluationPositions(plan, modules.map((m: RaiserModuleInput): string => m.modulePath));
	for (const exported of exports) {
		if (exported.global >= 0) continue;
		demandBody(exported.funcIdx);
		const packed = globalFuncMap.packed.get(exported.funcIdx);
		if (packed != null) exported.funcIdx = packed.entryIdx;
	}

	// --- Create synthetic entry function ---
	// Calls all init functions in order, halts with last result
	const entryS = createCompState(globalFuncMap);
	let lastResultReg = 0;
	for (const ii of runs) {
		if (plan.lazy.has(modules[ii].modulePath)) continue;
		const destReg = allocDyn(entryS);
		emitInst(entryS, raiserABC(RaiserOpcode.Call, destReg, initIndices[ii], 0));
		lastResultReg = destReg;
	}
	if (initIndices.length == 0) {
		emitLoadConst(entryS, allocRef(entryS), raiserNil());
	}
	if (deinits > 0 || actorExitStop >= 0) emitInst(entryS, raiserABC(RaiserOpcode.Halt, lastResultReg, 2, 0));
	if (actorExitStop >= 0) {
		demandBody(actorExitStop);
		const round = codeLen(entryS);
		const stopped = allocBool(entryS);
		emitInst(entryS, raiserABC(RaiserOpcode.Call, stopped, actorExitStop, 0));
		emitInst(entryS, raiserABC(RaiserOpcode.Halt, lastResultReg, 2, 0));
		const done = emitBranchIfFalsy(entryS, stopped);
		patchJumpTo(entryS, emitJumpPlaceholder(entryS), round);
		patchJumpTo(entryS, done, codeLen(entryS));
	}
	for (let ri = runs.length - 1; ri >= 0; ri -= 1) {
		if (deinitIndices[runs[ri]] >= 0) emitInst(entryS, raiserABC(RaiserOpcode.Call, allocDyn(entryS), deinitIndices[runs[ri]], 0));
	}
	emitInst(entryS, raiserABC(RaiserOpcode.Halt, lastResultReg, 0, 0));
	functions.push(createCompiledFunction(entryS, "__entry", 0));

	const compiled = createRaiserModule("project", functions, functions.length - 1);
	compiled.globalCount = globalCount;
	compiled.exports = exports;
	const zeroState = createCompState(globalFuncMap);
	for (let gi = 0; gi < globalCount; gi += 1) compiled.globalInit.push(raiserNil());
	for (const entry of globals.items) {
		if (isScalarClass(regClassOf(zeroState, entry.symbol.symbolType))) compiled.globalInit[entry.index] = zeroScalar(zeroState, entry.symbol.symbolType);
	}
	for (let ri = 0; ri < plan.records.length; ri += 1) {
		const path = plan.records[ri];
		let init: number = -1;
		let hasTLA = false;
		if (plan.lazy.has(path)) {
			for (let mi = 0; mi < modules.length; mi += 1) {
				if (modules[mi].modulePath != path) continue;
				init = initIndices[mi];
				hasTLA = hasTopLevelAwait(modules[mi].program);
			}
			if (init < 0) throw new Error(`internal: module ${path}, reached only through import(), has no Raiser init function`);
		}
		compiled.records.push({ name: mangleModuleName(buildModuleNameRoots(), path), init, requested: plan.requested[ri], hasTLA });
	}
	return compiled;
}

export const ACTOR_EXIT_STOP = "msActorStopLive";
export const ACTOR_RUNTIME_MODULE = "std/core/promise/index.rms";

function runProgram(program: Node, dispatchRegistry: DispatchRegistry): RaiserContext {
	const mod = generateRaiser(program, dispatchRegistry, null);
	const ctx = createContext(null);
	load(ctx, mod);
	execute(ctx);
	return ctx;
}

// --- Test helper ---

function evalRaiser(code: string): RaiserContext {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) {
		unreachable;
		return createContext(null);
	}
	const checkerCtx = checkProgram(parseResult.value);
	return runProgram(lowerForRaiser(parseResult.value, checkerCtx), checkerCtx.dispatchRegistry);
}

function evalLowered(code: string): RaiserContext {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) {
		unreachable;
		return createContext(null);
	}
	const program = parseResult.value;
	const checkerCtx = checkProgram(program);
	return runProgram(lowerForRaiser(program, checkerCtx), checkerCtx.dispatchRegistry);
}

// --- Tests ---
test "return number" {
	const ctx = evalRaiser("return 42;");
	assert ctx.lastResult.intVal == 42;
}

test "return addition" {
	const ctx = evalRaiser("return 2 + 3;");
	assert ctx.lastResult.intVal == 5;
}

test "return complex: 10 - 3 * 2 + 1" {
	const ctx = evalRaiser("return 10 - 3 * 2 + 1;");
	assert ctx.lastResult.intVal == 5;
}

test "return negation" {
	const ctx = evalRaiser("return -7;");
	assert ctx.lastResult.intVal == -7;
}

test "console.log captures output" {
	const ctx = evalRaiser("console.log(42);");
	assert ctx.lastOutput == "42\n";
}

test "console.log expression" {
	const ctx = evalRaiser("console.log(2 + 3);");
	assert ctx.lastOutput == "5\n";
}

test "(2 + 3) * 4 = 20" {
	const ctx = evalRaiser("return (2 + 3) * 4;");
	assert ctx.lastResult.intVal == 20;
}

test "84 / 2 = 42" {
	const ctx = evalRaiser("return 84 / 2;");
	assert ctx.lastResult.intVal == 42;
}

test "17 % 5 = 2" {
	const ctx = evalRaiser("return 17 % 5;");
	assert ctx.lastResult.intVal == 2;
}

test "const declaration and reference" {
	const ctx = evalRaiser("const x = 42; return x;");
	assert ctx.lastResult.intVal == 42;
}

test "variable arithmetic" {
	const ctx = evalRaiser("const a = 10; const b = 20; return a + b;");
	assert ctx.lastResult.intVal == 30;
}

test "let assignment" {
	const ctx = evalRaiser("let x = 1; x = 42; return x;");
	assert ctx.lastResult.intVal == 42;
}

test "chained variable ops" {
	const ctx = evalRaiser("const a = 5; const b = a * 2; const c = b + a; return c;");
	assert ctx.lastResult.intVal == 15;
}

test "greater than true" {
	const ctx = evalRaiser("return 5 > 3;");
	assert ctx.lastResult.intVal == 1;
}

test "greater than false" {
	const ctx = evalRaiser("return 3 > 5;");
	assert ctx.lastResult.intVal == 0;
}

test "equal true" {
	const ctx = evalRaiser("return 7 == 7;");
	assert ctx.lastResult.intVal == 1;
}

test "not equal" {
	const ctx = evalRaiser("return 5 != 3;");
	assert ctx.lastResult.intVal == 1;
}

test "less than or equal" {
	const ctx = evalRaiser("return 3 <= 3;");
	assert ctx.lastResult.intVal == 1;
}

test "if true branch" {
	const ctx = evalRaiser("if (5 > 3) { return 1; } else { return 0; }");
	assert ctx.lastResult.intVal == 1;
}

test "if false branch" {
	const ctx = evalRaiser("if (3 > 5) { return 1; } else { return 0; }");
	assert ctx.lastResult.intVal == 0;
}

test "if without else" {
	const ctx = evalRaiser("const x = 5; if (x > 10) { return 0; } return x;");
	assert ctx.lastResult.intVal == 5;
}

test "if with variable" {
	const ctx = evalRaiser("let r = 0; if (1 > 0) { r = 42; } return r;");
	assert ctx.lastResult.intVal == 42;
}

test "sum 1..5 = 15" {
	const ctx = evalRaiser("let sum = 0; let i = 1; while (i <= 5) { sum = sum + i; i = i + 1; } return sum;");
	assert ctx.lastResult.intVal == 15;
}

test "countdown" {
	const ctx = evalRaiser("let n = 10; while (n > 0) { n = n - 1; } return n;");
	assert ctx.lastResult.intVal == 0;
}

test "break exits loop" {
	const ctx = evalRaiser("let i = 0; while (i < 100) { if (i == 5) { break; } i = i + 1; } return i;");
	assert ctx.lastResult.intVal == 5;
}

test "continue skips iteration" {
	const ctx = evalRaiser("let sum = 0; let i = 0; while (i < 5) { i = i + 1; if (i == 3) { continue; } sum = sum + i; } return sum;");
	assert ctx.lastResult.intVal == 12;
}

test "simple function call" {
	const ctx = evalRaiser("function add(a, b) { return a + b; } return add(3, 4);");
	assert ctx.lastResult.intVal == 7;
}

test "function no args" {
	const ctx = evalRaiser("function five() { return 5; } return five();");
	assert ctx.lastResult.intVal == 5;
}

test "nested calls: f(g(2))" {
	const ctx = evalRaiser("function triple(x: number): number { return x * 3; } function inc(x: number): number { return x + 1; } return inc(triple(2));");
	assert unboxFloat(ctx.lastResult) == 7;
}

test "nested calls: same function f(f(x))" {
	const ctx = evalRaiser("function dbl(x: number): number { return x * 2; } return dbl(dbl(3));");
	assert unboxFloat(ctx.lastResult) == 12;
}

test "function with local variable" {
	const ctx = evalRaiser("function square(n: number): number { const r = n * n; return r; } return square(6);");
	assert unboxFloat(ctx.lastResult) == 36;
}

test "recursive factorial" {
	const ctx = evalRaiser("function fact(n: number): number { if (n <= 1) { return 1; } return n * fact(n - 1); } return fact(5);");
	assert unboxFloat(ctx.lastResult) == 120;
}

test "multiple function calls" {
	const ctx = evalRaiser("function add(a, b) { return a + b; } const x = add(10, 20); const y = add(x, 5); return y;");
	assert ctx.lastResult.intVal == 35;
}

test "string literal return" {
	const ctx = evalRaiser("return \"hello\";");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "hello";
}

test "console.log string" {
	const ctx = evalRaiser("console.log(\"world\");");
	assert ctx.lastOutput == "world\n";
}

test "number toString" {
	const ctx = evalRaiser("const x = 42; return x.toString();");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "42";
}

test "bool toString" {
	const ctx = evalRaiser("const b = true; return b.toString();");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "true";
}

test "toString in concat" {
	const ctx = evalRaiser("const x = 7; return \"n=\" + x.toString();");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "n=7";
}

test "true && value" {
	const ctx = evalRaiser("return 1 && 42;");
	assert ctx.lastResult.intVal == 42;
}

test "false && value" {
	const ctx = evalRaiser("return 0 && 42;");
	assert ctx.lastResult.intVal == 0;
}

test "false || value" {
	const ctx = evalRaiser("return 0 || 7;");
	assert ctx.lastResult.intVal == 7;
}

test "true || value" {
	const ctx = evalRaiser("return 1 || 99;");
	assert ctx.lastResult.intVal == 1;
}

test "logical in if condition" {
	const ctx = evalRaiser("const a = 1; const b = 2; if (a > 0 && b > 0) { return 1; } return 0;");
	assert ctx.lastResult.intVal == 1;
}

test "recursive fibonacci" {
	const ctx = evalRaiser("function fib(n) { if (n <= 1) { return n; } return fib(n - 1) + fib(n - 2); } return fib(10);");
	assert ctx.lastResult.intVal == 55;
}

test "iterative fibonacci" {
	const ctx = evalRaiser("let a = 0; let b = 1; let i = 0; while (i < 10) { let tmp = a + b; a = b; b = tmp; i = i + 1; } return a;");
	assert ctx.lastResult.intVal == 55;
}

test "mutual recursion: isEven/isOdd" {
	const ctx = evalRaiser("function isEven(n) { if (n == 0) { return 1; } return isOdd(n - 1); } function isOdd(n) { if (n == 0) { return 0; } return isEven(n - 1); } return isEven(10);");
	assert ctx.lastResult.intVal == 1;
}

test "GCD" {
	const ctx = evalRaiser("function gcd(a: int32, b: int32): int32 { if (b == 0) { return a; } return gcd(b, a % b); } return gcd(48, 18);");
	assert ctx.lastResult.intVal == 6;
}

test "nested loops: multiplication table sum" {
	const ctx = evalRaiser("let sum = 0; let i = 1; while (i <= 5) { let j = 1; while (j <= 5) { sum = sum + i * j; j = j + 1; } i = i + 1; } return sum;");
	assert ctx.lastResult.intVal == 225;
}

test "fibonacci with console.log" {
	const ctx = evalRaiser("function fib(n) { if (n <= 1) { return n; } return fib(n - 1) + fib(n - 2); } let i = 0; while (i <= 6) { console.log(fib(i)); i = i + 1; }");
	assert ctx.lastOutput == "0\n1\n1\n2\n3\n5\n8\n";
}

test "true branch" {
	const ctx = evalRaiser("return 1 > 0 ? 42 : 99;");
	assert ctx.lastResult.intVal == 42;
}

test "false branch" {
	const ctx = evalRaiser("return 0 > 1 ? 42 : 99;");
	assert ctx.lastResult.intVal == 99;
}

test "nested ternary" {
	const ctx = evalRaiser("const x = 5; return x > 10 ? 1 : x > 3 ? 2 : 3;");
	assert ctx.lastResult.intVal == 2;
}

test "ternary in expression" {
	const ctx = evalRaiser("const a = 10; const b = 20; return (a > b ? a : b) + 1;");
	assert ctx.lastResult.intVal == 21;
}

test "postfix increment" {
	const ctx = evalRaiser("let x = 5; x++; return x;");
	assert ctx.lastResult.intVal == 6;
}

test "prefix increment" {
	const ctx = evalRaiser("let x = 5; ++x; return x;");
	assert ctx.lastResult.intVal == 6;
}

test "postfix returns old value" {
	const ctx = evalRaiser("let x = 5; let y = x++; return y;");
	assert ctx.lastResult.intVal == 5;
}

test "prefix returns new value" {
	const ctx = evalRaiser("let x = 5; let y = ++x; return y;");
	assert ctx.lastResult.intVal == 6;
}

test "decrement" {
	const ctx = evalRaiser("let x = 10; x--; x--; return x;");
	assert ctx.lastResult.intVal == 8;
}

test "increment in loop" {
	const ctx = evalRaiser("let sum = 0; let i = 0; while (i < 5) { sum = sum + i; i++; } return sum;");
	assert ctx.lastResult.intVal == 10;
}

test "executes at least once" {
	const ctx = evalRaiser("let x = 0; do { x = 42; } while (0 > 1); return x;");
	assert ctx.lastResult.intVal == 42;
}

test "loops until false" {
	const ctx = evalRaiser("let i = 0; do { i = i + 1; } while (i < 5); return i;");
	assert ctx.lastResult.intVal == 5;
}

test "break in do-while" {
	const ctx = evalRaiser("let i = 0; do { if (i == 3) { break; } i = i + 1; } while (i < 100); return i;");
	assert ctx.lastResult.intVal == 3;
}

test "export function with return" {
	const ctx = evalRaiser("export function triple(n: number): number { return n * 3; } return triple(5);");
	assert unboxFloat(ctx.lastResult) == 15;
}

test "export function in expression" {
	const ctx = evalRaiser("export function add(a, b) { return a + b; } return add(10, add(3, 4));");
	assert ctx.lastResult.intVal == 17;
}

test "array literal and index access" {
	const ctx = evalRaiser("const arr = [10, 20, 30]; return arr[1];");
	assert ctx.lastResult.intVal == 20;
}

test "array length" {
	const ctx = evalRaiser("const arr = [1, 2, 3, 4, 5]; return arr.length;");
	assert ctx.lastResult.intVal == 5;
}

test "array push and length" {
	const ctx = evalRaiser("const arr = [1, 2]; arr.push(3); return arr.length;");
	assert ctx.lastResult.intVal == 3;
}

test "array push and access" {
	const ctx = evalRaiser("const arr = []; arr.push(42); return arr[0];");
	assert ctx.lastResult.intVal == 42;
}

test "array index assignment" {
	const ctx = evalRaiser("const arr = [0, 0, 0]; arr[1] = 99; return arr[1];");
	assert ctx.lastResult.intVal == 99;
}

test "array iteration with while loop" {
	const ctx = evalRaiser("const arr = [10, 20, 30]; let sum = 0; let i = 0; while (i < arr.length) { sum = sum + arr[i]; i = i + 1; } return sum;");
	assert ctx.lastResult.intVal == 60;
}

test "array as function argument" {
	const ctx = evalRaiser("function sum(arr) { let s = 0; let i = 0; while (i < arr.length) { s = s + arr[i]; i = i + 1; } return s; } return sum([1, 2, 3, 4]);");
	assert ctx.lastResult.intVal == 10;
}

test "build array with push in loop" {
	const ctx = evalRaiser("const arr = []; let i = 0; while (i < 5) { arr.push(i * i); i = i + 1; } return arr[3];");
	assert ctx.lastResult.intVal == 9;
}

test "nested array access in expression" {
	const ctx = evalRaiser("const arr = [2, 3, 5]; return arr[0] * arr[1] + arr[2];");
	assert ctx.lastResult.intVal == 11;
}

test "object literal and field access" {
	const ctx = evalRaiser("const obj = { x: 10, y: 20 }; return obj.x;");
	assert ctx.lastResult.intVal == 10;
}

test "object field access second field" {
	const ctx = evalRaiser("const obj = { x: 10, y: 20 }; return obj.y;");
	assert ctx.lastResult.intVal == 20;
}

test "object field mutation" {
	const ctx = evalRaiser("const obj = { x: 1 }; obj.x = 99; return obj.x;");
	assert ctx.lastResult.intVal == 99;
}

test "object as function argument" {
	const ctx = evalRaiser("function sum(o) { return o.a + o.b; } return sum({ a: 3, b: 7 });");
	assert ctx.lastResult.intVal == 10;
}

test "object with computed values" {
	const ctx = evalRaiser("const a = 5; const b = 10; const obj = { sum: a + b }; return obj.sum;");
	assert ctx.lastResult.intVal == 15;
}

test "object in array" {
	const ctx = evalRaiser("const arr = [{ val: 1 }, { val: 2 }]; const item = arr[1]; return item.val;");
	assert ctx.lastResult.intVal == 2;
}

test "array in object" {
	const ctx = evalRaiser("const obj = { items: [1, 2, 3] }; return obj.items.length;");
	assert ctx.lastResult.intVal == 3;
}

test "string concat" {
	const ctx = evalRaiser("return \"hello\" + \" world\";");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "hello world";
}

test "string concat with variable" {
	const ctx = evalRaiser("const s = \"hi\"; return s + \"!\";");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "hi!";
}

test "string equality true" {
	const ctx = evalRaiser("return \"abc\" == \"abc\";");
	assert ctx.lastResult.intVal == 1;
}

test "string equality false" {
	const ctx = evalRaiser("return \"abc\" == \"def\";");
	assert ctx.lastResult.intVal == 0;
}

test "string inequality" {
	const ctx = evalRaiser("return \"abc\" != \"def\";");
	assert ctx.lastResult.intVal == 1;
}

test "string + number coercion" {
	const ctx = evalRaiser("return \"value: \" + 42;");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "value: 42";
}

test "function returning string" {
	const ctx = evalRaiser("function greet(name) { return \"Hello, \" + name; } return greet(\"world\");");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "Hello, world";
}

test "multi-concat chain" {
	const ctx = evalRaiser("return \"a\" + \"b\" + \"c\";");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "abc";
}

test "console.log string concat" {
	const ctx = evalRaiser("console.log(\"sum: \" + (2 + 3));");
	assert ctx.lastOutput == "sum: 5\n";
}

test "C-style for: sum 0..4" {
	const ctx = evalRaiser("let sum = 0; for (let i = 0; i < 5; i++) { sum = sum + i; } return sum;");
	assert ctx.lastResult.intVal == 10;
}

test "C-style for: factorial" {
	const ctx = evalRaiser("let result = 1; for (let i = 1; i <= 5; i++) { result = result * i; } return result;");
	assert ctx.lastResult.intVal == 120;
}

test "C-style for: break" {
	const ctx = evalRaiser("let i = 0; for (i = 0; i < 100; i++) { if (i == 7) { break; } } return i;");
	assert ctx.lastResult.intVal == 7;
}

test "for-of: sum array elements" {
	const ctx = evalRaiser("const arr = [10, 20, 30]; let sum = 0; for (const x of arr) { sum = sum + x; } return sum;");
	assert ctx.lastResult.intVal == 60;
}

test "for-of: count elements" {
	const ctx = evalRaiser("const arr = [1, 2, 3, 4, 5]; let count = 0; for (const x of arr) { count = count + 1; } return count;");
	assert ctx.lastResult.intVal == 5;
}

test "for-of: break early" {
	const ctx = evalRaiser("const arr = [1, 2, 3, 4, 5]; let sum = 0; for (const x of arr) { if (x > 3) { break; } sum = sum + x; } return sum;");
	assert ctx.lastResult.intVal == 6;
}

test "+=" {
	const ctx = evalRaiser("let x = 10; x += 5; return x;");
	assert ctx.lastResult.intVal == 15;
}

test "-=" {
	const ctx = evalRaiser("let x = 10; x -= 3; return x;");
	assert ctx.lastResult.intVal == 7;
}

test "*=" {
	const ctx = evalRaiser("let x = 4; x *= 3; return x;");
	assert ctx.lastResult.intVal == 12;
}

test "/=" {
	const ctx = evalRaiser("let x = 20; x /= 4; return x;");
	assert ctx.lastResult.intVal == 5;
}

test "%=" {
	const ctx = evalRaiser("let x = 17; x %= 5; return x;");
	assert ctx.lastResult.intVal == 2;
}

test "|=" {
	const ctx = evalRaiser("let x = 12; x |= 3; return x;");
	assert ctx.lastResult.intVal == 15;
}

test "&=" {
	const ctx = evalRaiser("let x = 12; x &= 6; return x;");
	assert ctx.lastResult.intVal == 4;
}

test "^=" {
	const ctx = evalRaiser("let x = 12; x ^= 6; return x;");
	assert ctx.lastResult.intVal == 10;
}

test "<<=" {
	const ctx = evalRaiser("let x = 3; x <<= 4; return x;");
	assert ctx.lastResult.intVal == 48;
}

test ">>=" {
	const ctx = evalRaiser("let x = 48; x >>= 4; return x;");
	assert ctx.lastResult.intVal == 3;
}

test "+= in loop" {
	const ctx = evalRaiser("let sum = 0; for (let i = 1; i <= 5; i++) { sum += i; } return sum;");
	assert ctx.lastResult.intVal == 15;
}

test "+= string concat" {
	const ctx = evalRaiser("let s = \"hello\"; s += \" world\"; return s;");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "hello world";
}

test "enum member access" {
	const ctx = evalRaiser("enum Color { Red, Green, Blue } return Color.Green;");
	assert ctx.lastResult.intVal == 1;
}

test "enum first member is 0" {
	const ctx = evalRaiser("enum Dir { Up, Down, Left, Right } return Dir.Up;");
	assert ctx.lastResult.intVal == 0;
}

test "enum last member" {
	const ctx = evalRaiser("enum Dir { Up, Down, Left, Right } return Dir.Right;");
	assert ctx.lastResult.intVal == 3;
}

test "enum in comparison" {
	const ctx = evalRaiser("enum Color { Red, Green, Blue } const c = Color.Blue; return c == 2;");
	assert ctx.lastResult.intVal == 1;
}

test "enum in if condition" {
	const ctx = evalRaiser("enum State { Off, On } const s = State.On; if (s == State.On) { return 42; } return 0;");
	assert ctx.lastResult.intVal == 42;
}

test "enum in function" {
	const ctx = evalRaiser("enum Color { Red, Green, Blue } function isBlue(c) { if (c == Color.Blue) { return 1; } return 0; } return isBlue(Color.Blue);");
	assert ctx.lastResult.intVal == 1;
}

test "enum arithmetic" {
	const ctx = evalRaiser("enum Op { Add, Sub, Mul } return Op.Mul * 10;");
	assert unboxFloat(ctx.lastResult) == 20;
}

test "string .length literal" {
	const ctx = evalRaiser("return \"hello\".length;");
	assert ctx.lastResult.intVal == 5;
}

test "string .length variable" {
	const ctx = evalRaiser("const s = \"abc\"; return s.length;");
	assert ctx.lastResult.intVal == 3;
}

test "empty string .length" {
	const ctx = evalRaiser("return \"\".length;");
	assert ctx.lastResult.intVal == 0;
}

test "charAt" {
	const ctx = evalRaiser("return \"hello\".charAt(1);");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "e";
}

test "charAt variable" {
	const ctx = evalRaiser("const s = \"world\"; return s.charAt(0);");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "w";
}

test "slice" {
	const ctx = evalRaiser("return \"hello world\".slice(0, 5);");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "hello";
}

test "slice variable" {
	const ctx = evalRaiser("const s = \"abcdef\"; return s.slice(2, 4);");
	assert heapStringText(ctx.arrayHeap, ctx.lastResult) == "cd";
}

test "string length in condition" {
	const ctx = evalRaiser("const s = \"abc\"; if (s.length > 2) { return 1; } return 0;");
	assert ctx.lastResult.intVal == 1;
}

test "a catch binding ends with its clause" {
	const ctx = evalRaiser("class E { n: number; constructor(n: number) { this.n = n; } } let r = 0; try { throw new E(1); } catch (e) { try { throw new E(2); } catch (e) { r = r + (e as E).n; } r = r * 10 + (e as E).n; } return r;");
	assert unboxFloat(ctx.lastResult) == 21;
}

test "non-capturing closure" {
	const ctx = evalRaiser("function lifted(_e: { k: number }) { return 42; } const f = { fn: lifted as unknown, env: { k: 0 } }; return f();");
	assert ctx.lastResult.intVal == 42;
}

// Reference parity: environment parameter is LAST
test "closure with capture" {
	const ctx = evalRaiser("function lifted(y, _e: { x: int32 }) { return _e.x + y; } const e = { x: 5 }; const f = { fn: lifted as unknown, env: e }; return f(3);");
	assert ctx.lastResult.intVal == 8;
}

test "higher-order: makeAdder" {
	const ctx = evalRaiser("function liftedAdd(x, _e: { n: int32 }) { return _e.n + x; } function makeAdder(n) { return { fn: liftedAdd as unknown, env: { n: n } }; } const add5 = makeAdder(5); return add5(3);");
	assert ctx.lastResult.intVal == 8;
}

test "multiple captures" {
	const ctx = evalRaiser("function lifted(_e: { a: number; b: number }) { return _e.a + _e.b; } const f = { fn: lifted as unknown, env: { a: 3, b: 7 } }; return f();");
	assert unboxFloat(ctx.lastResult) == 10;
}

test "chained call: makeAdder(5)(3)" {
	const ctx = evalRaiser("function liftedAdd(x, _e: { n: int32 }) { return _e.n + x; } function makeAdder(n) { return { fn: liftedAdd as unknown, env: { n: n } }; } return makeAdder(5)(3);");
	assert ctx.lastResult.intVal == 8;
}

test "closure in loop" {
	const ctx = evalRaiser("function lifted(_e: { i: int32 }) { return _e.i; } let sum = 0; let i = 0; while (i < 5) { const f = { fn: lifted as unknown, env: { i: i } }; sum = sum + f(); i = i + 1; } return sum;");
	assert ctx.lastResult.intVal == 10;
}

test "closure returning closure" {
	const ctx = evalRaiser("function inner(_e2) { return _e2.x + _e2.y; } function outer(_e1) { return { fn: inner as unknown, env: { x: _e1.a, y: _e1.b } }; } const f = { fn: outer as unknown, env: { a: 3, b: 7 } }; const g = f(); return g();");
	assert ctx.lastResult.intVal == 10;
}

test "lambda-lifted capture pattern" {
	const ctx = evalRaiser("function lifted1(_envP: { x: int32 }) { return _envP.x; } const x = 99; const f = { fn: lifted1 as unknown, env: { x: x } }; return f();");
	assert ctx.lastResult.intVal == 99;
}

test "lambda-lifted capture with args" {
	const ctx = evalRaiser("function lifted1(y, _envP: { x: int32 }) { return _envP.x + y; } const x = 10; const f = { fn: lifted1 as unknown, env: { x: x } }; return f(32);");
	assert ctx.lastResult.intVal == 42;
}

test "lambda-lifted capture inside function" {
	const ctx = evalRaiser("function lifted1(_envP: { x: int32 }) { return _envP.x; } function make() { const x = 42; const f = { fn: lifted1 as unknown, env: { x: x } }; return f(); } return make();");
	assert ctx.lastResult.intVal == 42;
}

test "lambda-lifted multiple captures" {
	const ctx = evalRaiser("function lifted1(_envP: { a: int32; b: int32; c: int32 }): int32 { return _envP.a * _envP.b + _envP.c; } const a: int32 = 3; const b: int32 = 4; const c: int32 = 5; const f = { fn: lifted1 as unknown, env: { a: a, b: b, c: c } }; return f();");
	assert ctx.lastResult.intVal == 17;
}

test "non-capturing closure pair with a nil env" {
	const ctx = evalRaiser("function add(a, b) { return a + b; } const f = { fn: add as unknown, env: null }; return f(10, 20);");
	assert ctx.lastResult.intVal == 30;
}

test "object as return value" {
	const ctx = evalRaiser("return { root: \"src/main.ms\", target: \"native\" };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "src/main.ms";
	const target = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "target");
	assert target == "native";
}

test "nested object config" {
	const ctx = evalRaiser("return { build: { target: \"native\", outDir: \"out\" } };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const buildHandle = heapObjectGetObjectHandle(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "build");
	assert buildHandle >= 0;
	const target = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "target");
	assert target == "native";
	const outDir = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "outDir");
	assert outDir == "out";
}

test "config with array of objects" {
	const ctx = evalRaiser("return { transforms: [{ name: \"var_hoist\" }] };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const arrField = heapObjectGetField(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "transforms");
	assert arrField.kind == RaiserValueKind.Array;
	assert heapArrayLen(ctx.arrayHeap, arrField.intVal) == 1;
	const elem = heapArrayGet(ctx.arrayHeap, arrField.intVal, 0);
	assert elem.kind == RaiserValueKind.Object;
	const name = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, elem.intVal, "name");
	assert name == "var_hoist";
}

test "nested config object" {
	const ctx = evalRaiser("return { root: \"src/main.ms\", build: { target: \"native\" } };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "src/main.ms";
	const buildHandle = heapObjectGetObjectHandle(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "build");
	assert buildHandle >= 0;
	const target = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "target");
	assert target == "native";
}

test "export default object" {
	const ctx = evalRaiser("export default { root: \"src/main.ms\" };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "src/main.ms";
}

test "the statements after export default run, and the module still yields the default" {
	const ctx = evalRaiser("class Config { root: string = \"src/main.ms\"; }\nconst config = new Config();\nexport default config;\nconfig.root = \"src/app.ms\";");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	assert heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root") == "src/app.ms";
}

test "export default nested object" {
	const ctx = evalRaiser("export default { root: \"app.ms\", build: { target: \"native\", outDir: \"out\" } };");
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "app.ms";
	const buildHandle = heapObjectGetObjectHandle(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "build");
	assert buildHandle >= 0;
	const outDir = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "outDir");
	assert outDir == "out";
}

test "real: neon/build.ms" {
	const src = "export default {\n\troot: \"src/index.ms\",\n\tformat: {\n\t\ttabWidth: 4,\n\t\tuseTabs: true,\n\t\tsemi: true,\n\t},\n\tbuild: {\n\t\ttargets: [\n\t\t\t{ target: \"native\", outDir: \"build/c\" },\n\t\t\t{ target: \"js\", outDir: \"build/js\" },\n\t\t],\n\t},\n};";
	const ctx = evalRaiser(src);
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	// root
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "src/index.ms";
	// format.tabWidth
	const fmtHandle = heapObjectGetObjectHandle(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "format");
	assert fmtHandle >= 0;
	const tabWidth = heapObjectGetField(ctx.arrayHeap, ctx.objectHeap, fmtHandle, "tabWidth");
	assert tabWidth.intVal == 4;
	// build.targets array
	const buildHandle = heapObjectGetObjectHandle(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "build");
	assert buildHandle >= 0;
	const targets = heapObjectGetField(ctx.arrayHeap, ctx.objectHeap, buildHandle, "targets");
	assert targets.kind == RaiserValueKind.Array;
	assert heapArrayLen(ctx.arrayHeap, targets.intVal) == 2;
	// targets[0].target === "native"
	const t0 = heapArrayGet(ctx.arrayHeap, targets.intVal, 0);
	assert heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, t0.intVal, "target") == "native";
	assert heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, t0.intVal, "outDir") == "build/c";
	// targets[1].target === "js"
	const t1 = heapArrayGet(ctx.arrayHeap, targets.intVal, 1);
	assert heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, t1.intVal, "target") == "js";
	assert heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, t1.intVal, "outDir") == "build/js";
}

test "float arithmetic: add" {
	const ctx = evalRaiser("return 3.14 + 2.0;");
	assert ctx.lastResult.kind == RaiserValueKind.Float;
	assert ctx.lastResult.floatVal > 5.13;
	assert ctx.lastResult.floatVal < 5.15;
}

test "float arithmetic: mul" {
	const ctx = evalRaiser("return 1.5 * 4.0;");
	assert ctx.lastResult.kind == RaiserValueKind.Float;
	assert ctx.lastResult.floatVal == 6.0;
}

test "float arithmetic: sub" {
	const ctx = evalRaiser("return 10.5 - 3.5;");
	assert ctx.lastResult.kind == RaiserValueKind.Float;
	assert ctx.lastResult.floatVal == 7.0;
}

test "float arithmetic: div" {
	const ctx = evalRaiser("return 7.5 / 2.5;");
	assert ctx.lastResult.kind == RaiserValueKind.Float;
	assert ctx.lastResult.floatVal == 3.0;
}

test "float arithmetic: neg" {
	const ctx = evalRaiser("return -3.14;");
	assert ctx.lastResult.kind == RaiserValueKind.Float;
	assert ctx.lastResult.floatVal < -3.13;
	assert ctx.lastResult.floatVal > -3.15;
}

test "float comparison: less than" {
	const ctx = evalRaiser("if (1.5 < 2.5) { return 1; } return 0;");
	assert ctx.lastResult.intVal == 1;
}

test "float comparison: greater than" {
	const ctx = evalRaiser("if (3.14 > 2.71) { return 1; } return 0;");
	assert ctx.lastResult.intVal == 1;
}

test "real: void/build.ms" {
	const src = "export default {\n\troot: \"src/index.ms\",\n\tbuild: {\n\t\ttarget: \"native\",\n\t\toutDir: \"out\",\n\t\toutFile: \"void\",\n\t\toptimize: \"debug\",\n\t},\n};";
	const ctx = evalRaiser(src);
	assert ctx.lastResult.kind == RaiserValueKind.Object;
	// root
	const root = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "root");
	assert root == "src/index.ms";
	// build.target
	const buildHandle = heapObjectGetObjectHandle(ctx.arrayHeap, ctx.objectHeap, ctx.lastResult.intVal, "build");
	assert buildHandle >= 0;
	const target = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "target");
	assert target == "native";
	// build.outDir
	const outDir = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "outDir");
	assert outDir == "out";
	// build.outFile
	const outFile = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "outFile");
	assert outFile == "void";
	// build.optimize
	const optimize = heapObjectGetString(ctx.arrayHeap, ctx.objectHeap, buildHandle, "optimize");
	assert optimize == "debug";
}

test "bitwise AND" {
	const ctx = evalRaiser("return 5 & 3;");
	assert ctx.lastResult.intVal == 1;
}

test "bitwise OR" {
	const ctx = evalRaiser("return 5 | 3;");
	assert ctx.lastResult.intVal == 7;
}

test "bitwise XOR" {
	const ctx = evalRaiser("return 5 ^ 3;");
	assert ctx.lastResult.intVal == 6;
}

test "bitwise NOT" {
	const ctx = evalRaiser("return ~0;");
	assert ctx.lastResult.intVal == -1;
}

test "shift left" {
	const ctx = evalRaiser("return 1 << 3;");
	assert ctx.lastResult.intVal == 8;
}

test "shift right" {
	const ctx = evalRaiser("return 8 >> 2;");
	assert ctx.lastResult.intVal == 2;
}

test "complex bitwise" {
	const ctx = evalRaiser("return (0xFF & 0x0F) | 0x30;");
	assert ctx.lastResult.intVal == 63;
}

test "obj.field += value" {
	const ctx = evalRaiser("let obj = { x: 10 }; obj.x += 5; return obj.x;");
	assert ctx.lastResult.intVal == 15;
}

test "obj.field -= value" {
	const ctx = evalRaiser("let obj = { x: 10 }; obj.x -= 3; return obj.x;");
	assert ctx.lastResult.intVal == 7;
}

test "arr[i] += value" {
	const ctx = evalRaiser("let arr = [10, 20, 30]; arr[1] += 5; return arr[1];");
	assert ctx.lastResult.intVal == 25;
}

test "arr[i] *= value" {
	const ctx = evalRaiser("let arr = [1, 2, 3]; arr[0] *= 10; return arr[0];");
	assert ctx.lastResult.intVal == 10;
}

test "new with constructor sets fields" {
	const ctx = evalRaiser("class Point { x: int32; y: int32; constructor(x: int32, y: int32) { this.x = x; this.y = y; } } const p = new Point(3, 4); return p.x;");
	assert ctx.lastResult.intVal == 3;
}

test "new carries every positional argument" {
	const ctx = evalRaiser("class Point { x: int32; y: int32; constructor(x: int32, y: int32) { this.x = x; this.y = y; } } const p = new Point(3, 4); return p.y;");
	assert ctx.lastResult.intVal == 4;
}

test "new with no arguments reaches methods" {
	const ctx = evalLowered("class Box { answer(): int32 { return 42; } } const b = new Box(); return b.answer();");
	assert ctx.lastResult.intVal == 42;
}

test "new binds this for later method calls" {
	const ctx = evalLowered("class Box { val: int32; constructor(v: int32) { this.val = v; } getVal(): int32 { return this.val; } } const b = new Box(42); return b.getVal();");
	assert ctx.lastResult.intVal == 42;
}

test "new nested inside a call argument" {
	const ctx = evalRaiser("class Box { v: int32; constructor(v: int32) { this.v = v; } } function take(b: Box): int32 { return b.v; } const r = take(new Box(7)); return r;");
	assert ctx.lastResult.intVal == 7;
}

test "two news are independent objects" {
	const ctx = evalRaiser("class Box { v: int32; constructor(v: int32) { this.v = v; } } const a = new Box(1); const b = new Box(2); return a.v + b.v;");
	assert ctx.lastResult.intVal == 3;
}

test "method accessing this field" {
	const ctx = evalLowered("class Box { val: int32 = 42; getVal(): int32 { return this.val; } } const b = new Box(); return b.getVal();");
	assert ctx.lastResult.intVal == 42;
}

test "method with params" {
	const ctx = evalLowered("class Calc { base: int32; constructor(base: int32) { this.base = base; } add(n: int32): int32 { return this.base + n; } } const c = new Calc(10); return c.add(5);");
	assert ctx.lastResult.intVal == 15;
}

test "closure env mutation" {
	const ctx = evalRaiser("function inc(_e: { n: int32 }) { _e.n = _e.n + 1; } const obj = { n: 0 }; const f = { fn: inc as unknown, env: obj }; f(); return obj.n;");
	assert ctx.lastResult.intVal == 1;
}

test "method mutation single call" {
	const ctx = evalLowered("class Counter { n: int32; constructor(n: int32) { this.n = n; } inc(): int32 { this.n = this.n + 1; return this.n; } } const c = new Counter(0); return c.inc();");
	assert ctx.lastResult.intVal == 1;
}

test "method mutation two calls" {
	const ctx = evalLowered("class Counter { n: int32; constructor(n: int32) { this.n = n; } inc(): int32 { this.n = this.n + 1; return this.n; } } const c = new Counter(0); c.inc(); return c.inc();");
	assert ctx.lastResult.intVal == 2;
}

test "two objects in function" {
	const ctx = evalRaiser("function mk(n) { const self = {}; const other = {}; self.n = n; return self; } const c = mk(5); return c.n;");
	assert ctx.lastResult.intVal == 5;
}

test "two fields on one object in function" {
	const ctx = evalRaiser("function mk(n) { const self = {}; self.x = 1; self.n = n; return self; } const c = mk(5); return c.n;");
	assert ctx.lastResult.intVal == 5;
}

test "one-way link only" {
	const ctx = evalRaiser("function mk(n) { const self = {}; const cl = {}; self.other = cl; self.n = n; return self; } const c = mk(5); return c.n;");
	assert ctx.lastResult.intVal == 5;
}

test "reverse link only" {
	const ctx = evalRaiser("class N { n: int32 = 0; ref: N | null = null; } function mk(n: int32): N { const self = new N(); const cl = new N(); cl.ref = self; self.n = n; return self; } const c = mk(5); return c.n;");
	assert ctx.lastResult.intVal == 5;
}

test "forward obj link then read" {
	const ctx = evalRaiser("function mk(n) { const self = {}; const cl = {}; self.other = cl; self.n = n; return self; } const c = mk(5); return c.n;");
	assert ctx.lastResult.intVal == 5;
}

test "forward obj link return const" {
	const ctx = evalRaiser("function mk() { const self = {}; const cl = {}; self.other = cl; self.n = 42; return self.n; }  return mk();");
	assert ctx.lastResult.intVal == 42;
}

test "field name get on single obj" {
	const ctx = evalRaiser("function mk() { const a = {}; a.get = 42; return a.get; } return mk();");
	assert ctx.lastResult.intVal == 42;
}

test "field name get store obj no bidir" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; a.get = b; a.n = 42; return 99; } return mk();");
	assert ctx.lastResult.intVal == 99;
}

test "field name get store obj bidir" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.get = b; a.n = 42; return 99; } return mk();");
	assert ctx.lastResult.intVal == 99;
}

test "field name gett bidir" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.gett = b; a.n = 42; return 99; } return mk();");
	assert ctx.lastResult.intVal == 99;
}

test "field name ge bidir" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.ge = b; a.n = 42; return 99; } return mk();");
	assert ctx.lastResult.intVal == 99;
}

test "field name set bidir" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.set = b; a.n = 42; return 99; } return mk();");
	assert ctx.lastResult.intVal == 99;
}

test "bidir link print each step" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; a.n = 10; console.log(a.n); b.ref = a; console.log(a.n); a.other = b; console.log(a.n); return a.n; } return mk();");
	assert ctx.lastOutput == "10\n10\n10\n";
}

test "set n before bidir then return n" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; a.n = 42; b.ref = a; a.other = b; return a.n; } return mk();");
	assert ctx.lastResult.intVal == 42;
}

test "set n after bidir then return n" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.other = b; a.n = 42; return a.n; } return mk();");
	assert ctx.lastResult.intVal == 42;
}

test "bidir then return 1 no field" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.other = b; return 1; } return mk();");
	assert ctx.lastResult.intVal == 1;
}

test "set n after bidir return const" {
	const ctx = evalRaiser("function mk() { const a = {}; const b = {}; b.ref = a; a.other = b; a.n = 42; return 99; } return mk();");
	assert ctx.lastResult.intVal == 99;
}

test "bidir top level" {
	const ctx = evalRaiser("const self = {}; const cl = {}; cl.ref = self; self.get = cl; self.n = 5; return self.n;");
	assert ctx.lastResult.intVal == 5;
}

test "two objects linked" {
	const ctx = evalRaiser("class N { n: int32 = 0; ref: N | null = null; get: N | null = null; } function mk(n: int32): N { const self = new N(); const cl = new N(); cl.ref = self; self.get = cl; self.n = n; return self; } const c = mk(5); return c.n;");
	assert ctx.lastResult.intVal == 5;
}

test "method calling another method" {
	const ctx = evalLowered("class Scaler { dbl(x: int32): int32 { return x * 2; } quad(x: int32): int32 { return this.dbl(this.dbl(x)); } } const m = new Scaler(); return m.quad(3);");
	assert ctx.lastResult.intVal == 12;
}

test "class instance as value" {
	const ctx = evalLowered("class Pair { a: int32; b: int32; constructor(a: int32, b: int32) { this.a = a; this.b = b; } sum(): int32 { return this.a + this.b; } } const p = new Pair(3, 7); const result = p.sum(); return result;");
	assert ctx.lastResult.intVal == 10;
}

// --- Trap: compile-time-known-bad sites fail loud when executed ---

test "method reads its own instance, not heap object 0" {
	const ctx = evalLowered("class Box { v: int32; constructor(v: int32) { this.v = v; } get(): int32 { return this.v; } } const a = new Box(1); const b = new Box(2); return b.get();");
	assert ctx.lastError == "";
	assert ctx.lastResult.intVal == 2;
}

test "trap: unresolved identifier errors at runtime" {
	const ctx = evalRaiser("return mysteryVar;");
	assert ctx.lastError.indexOf("cannot evaluate 'mysteryVar'") >= 0;
}

test "an extern let or const is refused by its name in a bitwise, arithmetic or comparison operand of any width" {
	const uses = [
		"extern const K: uint32; function f(m: uint32): boolean { return (m & K) == 0; } return f(5);",
		"extern const K: int32; function f(m: int32): int32 { return m + K; } return f(5);",
		"extern const K: float64; function f(m: float64): boolean { return m < K; } return f(5.0);",
		"extern let K: int32; function f(): int32 { let e: int32 = 0; e = K != 0 ? K : 1; return e; } return f();",
		"extern const K: uint32; function f(m: uint32): uint32 { return m + K; } return f(5);",
		"extern const K: float64; function f(m: float64): float64 { return m * K; } return f(5.0);",
	];
	for (const use of uses) {
		const ctx = evalLowered(use);
		assert ctx.lastError.indexOf("cannot read extern 'K'") >= 0, `${use}: ${ctx.lastError}`;
	}
}

test "a match expression is lowered before the bytecode compiler sees it" {
	const ctx = evalRaiser("return match (1) { _ => 2 };");
	assert ctx.lastError == "", ctx.lastError;
	assert ctx.lastResult.intVal == 2;
}

test "update on an index target: postfix yields the old value and stores the new one" {
	const ctx = evalRaiser("const a = [4, 7]; const old = a[1]++; return old * 10 + a[1];");
	assert ctx.lastError == "";
	assert ctx.lastResult.intVal == 78;
}

test "update on an index target: prefix yields the stored value" {
	const ctx = evalRaiser("const a = [4, 7]; const v = --a[0]; return v * 10 + a[0];");
	assert ctx.lastError == "";
	assert ctx.lastResult.intVal == 33;
}

test "update on a member target stores through the object" {
	const ctx = evalRaiser("interface C { n: int32; } const o: C = { n: 4 }; o.n++; ++o.n; return o.n;");
	assert ctx.lastError == "";
	assert ctx.lastResult.intVal == 6;
}

test "trap: new without constructor errors at runtime" {
	const ctx = evalRaiser("return new Mystery(1);");
	assert ctx.lastError.indexOf("no matching constructor") >= 0;
}

function directCallReturnMismatches(code: string): int32 {
	const parseResult = parseSource(code, createDefineTable());
	if (!parseResult.ok) {
		unreachable;
		return -1;
	}
	const checkerCtx = checkProgram(parseResult.value);
	const mod = generateRaiser(parseResult.value, checkerCtx.dispatchRegistry, null);
	let mismatches: int32 = 0;
	for (const func of mod.functions) {
		for (const call of func.code) {
			if ((call.op != RaiserOpcode.Call && call.op != RaiserOpcode.CallDirect) || call.b < 0 || call.b >= mod.functions.length) continue;
			for (const ret of mod.functions[call.b].code) {
				if (ret.op == RaiserOpcode.Ret && ((ret.a as int32) & 7) != ((call.a as int32) & 7)) mismatches += 1;
			}
		}
	}
	return mismatches;
}

test "every Ret of a direct callee returns the class its call site allocates" {
	assert directCallReturnMismatches("let n = 0; function bump(): void { n = n + 1; } function early(x: number): void { if (x > 0) return; n = 2; } bump(); early(1); console.log(n);") == 0;
	assert directCallReturnMismatches("class A { x: number; constructor(x: number) { this.x = x; } } class B extends A { constructor() { super(3); } } console.log(new B().x);") == 0;
	assert directCallReturnMismatches("class A { x: number = 0; constructor(x: number) { if (x < 0) return; this.x = x; } } class B extends A { constructor() { super(3); } } console.log(new B().x);") == 0;
	assert directCallReturnMismatches("function n(x: number): number { return x + 1; } function s(): string { return 'a'; } console.log(n(1) + s().length);") == 0;
}

test "a function holding more than 8191 call results at once runs, each in its own register" {
	let items = "";
	for (let k = 0; k < 9000; k += 1) items += `${k == 0 ? "" : ", "}cell(${k})`;
	const ctx = evalRaiser(`@noinline function cell(k: number): number { return k * 0.5; }\nfunction build(): number[] { return [${items}]; }\nconst r = build();\nlet sum: number = 0;\nfor (const v of r) sum += v;\nreturn sum;`);
	assert ctx.lastError == "" && ctx.lastResult.floatVal == 20247750.0, `${ctx.lastError} ${ctx.lastResult.floatVal}`;
}
