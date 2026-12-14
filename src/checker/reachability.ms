// Global Dead Code Elimination — Reachability Analysis
//
// Computes an AliveSet of symbols by walking ASTs from roots (top-level
// stmts, test decls, exported symbols).

import { Node, NodeKind, NodeFlag, TypeKind, DeclKind, ProgramData, FunctionDeclData, HiddenStdConvData,
	ExportDeclData, VariableDeclData, ObjectLiteralData, ArrayLiteralData, ClassDeclData, ActorDeclData,
	CallExprData, MemberExprData, NewExprData, BinaryExprData, DecoratedDeclData, ExternDeclData, IdentifierData, ExprStmtData, MacroInvocationData, BuiltinKind } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { readonlyDataTypeShape, readonlyDataInitializer } from "./constFold";
import { getDeclName } from "./collectPass";
import { isBuiltinDirective } from "./decoratorHelpers";
import { AliveSet, CTypeInfoDemand, TypeInfoKind, createAliveSet, aliveSetAddSym, aliveSetHasSym, aliveSetAddModule, aliveSetHasDecl, aliveSetHasModule, aliveSetModuleCount } from "../codegen/c/context";
import { ModuleGraph, findModule, createModuleGraph, createModule, addModule, createImportEntry } from "../module/graph";
import { isCHeaderPath } from "../module/loader";
import { opMergeWinner, refArrayCellKey, refArrayCellOp, getOpByKey, opKey, opKeyOfTypeKey, opKeyOfSym, opByKey, opRankText, opTableKeys, opSharedKeys, emitEverywhere, KeyedOp, typeInfoSubject, objectTypeInfoKey, arcCellKey, promiseAllShape, PromiseAllShape, valueCustodyOp } from "../codegen/c/types";
import { hasFlag, hasSymbolKey, SymbolFlag, makeSymbol } from "./symbol";
import { hasGenericParams, isIntegerType, isFloatType, isMaybeType, arrayElementNeedsCleanup, unwrapPointerLikeForVariant, unwrapRefNullUnion, awaitedType, createArray, createRef, peelTransparentInstance, classParentOf, runtimeClassSym, storesNothing, fieldTypeView, peelToStructOrUnion, isReadonlyView, declaredFieldType } from "./types";
import { SymbolKind, Symbol, Type, CallingConvention, AttachedOp } from "../ast/node";
import { ctorRoutineOf, isSecondaryCtorRoutine, ctorBodiesOf, ctorVariantsOf } from "./ctorRoutine";
import { DispatchRegistry, DispMethodEntry, dispatchEntryFor, dispatchOverridesFor } from "./context";
import { instanceArgsOf, sameInstanceArgs } from "./instantiate";
import { flowStart, flowStop } from "../compiler/flows";
import { lowerOracleOn, lowerRowsOn, lowerSymKeyOf, recordUnitFacts } from "../compiler/transam/lowerReads";
import { settleReachRows } from "./reachRows";
import { lateRowKey } from "./raises";
import { createDefineTable } from "../compiler/defines";

export function functionDeclIsAlive(aliveSet: Readonly<AliveSet>, modulePath: string, node: Readonly<Node>): boolean {
	if (!aliveSet.computed) return true;
	const name = (node.data as FunctionDeclData).fnName;
	const sym = node.resolvedSym;
	return aliveSetHasDecl(aliveSet, sym, name);
}
// ===== Declaration Index =====
// "modulePath:name" → its first top-level declaration; _declNext chains the
// overloads of one key in statement order. The first program of a path owns it.
let _declHead: HashMap<string, int32> = new HashMap<string, int32>();
let _declNodes: (Node | null)[] = [];
let _declSyms: (Symbol | null)[] = [];
let _declNext: int32[] = [];
let _declPaths: string[] = [];
let _declWalked: boolean[] = [];
let _declStmt: int32[] = [];
let _symDeclHead: HashMap<Symbol, int32> = new HashMap<Symbol, int32>();
let _symDeclNext: int32[] = [];
let _instDeclHead: HashMap<Symbol, int32> = new HashMap<Symbol, int32>();
let _instDeclNext: int32[] = [];

// A module whose analysed tree is not decoded enters by the declaration rows it stored: statement, name and symbol, in statement order.
function declIndexBuild(programs: Node[], paths: string[], held: HashMap<string, HeldDecls> | null = null): void {
	_declHead = new HashMap<string, int32>();
	_declNodes = [];
	_declSyms = [];
	_declNext = [];
	_declPaths = [];
	_declWalked = [];
	_declStmt = [];
	_symDeclHead = new HashMap<Symbol, int32>();
	_symDeclNext = [];
	_instDeclHead = new HashMap<Symbol, int32>();
	_instDeclNext = [];
	const indexed = new HashSet<string>();
	for (let m = 0; m < programs.length; m += 1) {
		const modPath = paths[m];
		if (indexed.has(modPath)) continue;
		indexed.add(modPath);
		const prog = programs[m];
		const rows = prog == null && held != null ? held.get(modPath) : null;
		if (prog == null && rows == null) continue;
		const count = prog != null ? (prog.data as ProgramData).programStmts.length : rows!.stmts.length;
		for (let at = count - 1; at >= 0; at -= 1) {
			const decl = prog != null ? topDecl((prog.data as ProgramData).programStmts[at]) : null;
			if (prog != null && decl == null) continue;
			const s = prog != null ? at : rows!.stmts[at];
			const key = modPath + ":" + (decl != null ? topDeclName(decl) : rows!.names[at]);
			const next = _declHead.get(key) ?? -1;
			const sym = decl != null ? decl.resolvedSym : rows!.syms[at];
			_declNodes.push(decl);
			_declSyms.push(sym);
			_declNext.push(next);
			_declPaths.push(modPath);
			_declWalked.push(false);
			_declStmt.push(s);
			const slot = _declNodes.length - 1;
			_declHead.set(key, slot);
			_symDeclNext.push(sym != null ? (_symDeclHead.get(sym) ?? -1) : -1);
			if (sym != null) _symDeclHead.set(sym, slot);
			const generic = sym != null ? sym.instantiatedFrom : null;
			_instDeclNext.push(generic != null ? (_instDeclHead.get(generic) ?? -1) : -1);
			if (generic != null) _instDeclHead.set(generic, slot);
		}
	}
}

// ===== Visited Set (Set-based for O(1) lookup) =====

let _visitedSet: HashSet<string> = new HashSet<string>();
let _visitedSyms: HashSet<Symbol> = new HashSet<Symbol>();
let _markedUnions: HashSet<Type> = new HashSet<Type>();
let _cellInfos: HashMap<string, CTypeInfoDemand> = new HashMap<string, CTypeInfoDemand>();
let _cellDemanders: HashMap<string, string[]> = new HashMap<string, string[]>();

function visitedHas(key: string): boolean {
	return _visitedSet.has(key);
}

function visitedAdd(key: string): void {
	_visitedSet.add(key);
}

// ===== Module-level state (avoids closure capture of value-type arrays/structs) =====

let _aliveSet: AliveSet = createAliveSet();
let _singleModule = "";
let _imageModules = new HashSet<string>();
let _sourceDependenciesOnly = false;
let _compileTimeModules = new HashSet<string>();
let _reachedCompileTime = new HashSet<Symbol>();
let _walkStack: string[] = [];
let _immortalizes = false;

// ===== Core Walker =====

// Walk a node recursively, marking any referenced declarations alive.
function walkBody(dispatchRegistry: DispatchRegistry, node: Node, modulePath: string): void {
	if (node == null) return;
	if (node.nodeType != null) {
		let ut = node.nodeType;
		if ((ut.kind == TypeKind.Ref || ut.kind == TypeKind.Ptr) && ut.typeReturn != null) ut = ut.typeReturn;
		if (ut.kind == TypeKind.Union) {
			markUnionHookEdges(dispatchRegistry, ut);
		}
	}
	const k = node.kind;

	// Identifier — mark its declaration alive
	if (k == NodeKind.Identifier) {
		const sym = node.resolvedSym;
		if (sym != null) markReferenced(dispatchRegistry, sym, modulePath);
		return;
	}

	// CallExpr — walk callee and arguments
	if (k == NodeKind.CallExpr) {
		const cd = node.data as CallExprData;
		const magic = cd.callee.resolvedSym != null ? cd.callee.resolvedSym.builtinKind : BuiltinKind.None;
		if (magic == BuiltinKind.BoxRefArray && cd.arguments.length > 0 && cd.arguments[0].nodeType != null) {
			markRefArrayCell(dispatchRegistry, cd.arguments[0].nodeType, modulePath);
		} else if (magic == BuiltinKind.BoxArc && cd.arguments.length > 0 && cd.arguments[0].nodeType != null) {
			markArcCell(dispatchRegistry, cd.arguments[0].nodeType, modulePath);
		} else if (magic == BuiltinKind.BoxLocked && node.nodeType != null && node.nodeType.typeReturn != null) {
			markArcCell(dispatchRegistry, node.nodeType.typeReturn, modulePath);
		} else if (magic == BuiltinKind.PromiseAllFor && node.nodeType != null) {
			markPromiseAllResult(dispatchRegistry, node.nodeType, modulePath);
		} else if (magic == BuiltinKind.OrcDisownValue && cd.arguments.length > 0) {
			const custody = valueCustodyOp(cd.arguments[0].nodeType);
			if (custody != null && _rowsOn) rowMergedReferenced(dispatchRegistry, custody, mergedKeyOf(custody), modulePath);
			else if (custody != null) markReferenced(dispatchRegistry, custody, modulePath);
		}
		walkBody(dispatchRegistry, cd.callee, modulePath);
		for (const arg of cd.arguments) {
			walkBody(dispatchRegistry, arg, modulePath);
		}
		return;
	}

	if (k == NodeKind.NewExpr) {
		const nd = node.data as NewExprData;
		walkBody(dispatchRegistry, nd.newCallee, modulePath);
		if (isSecondaryCtorRoutine(node.resolvedSym)) markSymAndWalk(dispatchRegistry, node.resolvedSym!, modulePath);
		for (const arg of nd.newArguments) {
			walkBody(dispatchRegistry, arg, modulePath);
		}
		markAllocationInfo(dispatchRegistry, node.nodeType, modulePath);
		return;
	}

	if (k == NodeKind.ObjectLiteral) {
		markAllocationInfo(dispatchRegistry, node.nodeType, modulePath);
		walkChildrenGeneric(dispatchRegistry, node, modulePath);
		return;
	}

	if (k == NodeKind.VariableDecl && node.nodeType != null && node.nodeType.kind == TypeKind.Ref
			&& node.nodeType.typeReturn != null && node.nodeType.typeReturn.kind == TypeKind.Array
			&& isBakeableAggregateConst(node)) {
		markRefArrayCell(dispatchRegistry, node.nodeType.typeReturn, modulePath);
	}
	if (k == NodeKind.VariableDecl && (node.data as VariableDeclData).initializer != null
			&& (node.data as VariableDeclData).initializer.kind == NodeKind.ObjectLiteral && bakesIntoStaticCell(node)) {
		markBakedArrayFields(dispatchRegistry, node, modulePath);
	}

	if (k == NodeKind.HiddenSubConv && node.variantSlot > 0) {
		markRematerializedMemberTypeInfo(dispatchRegistry, (node.data as HiddenStdConvData).convType, modulePath);
		walkChildrenGeneric(dispatchRegistry, node, modulePath);
		return;
	}
	if (k == NodeKind.TypeAssertion && node.flags.has(NodeFlag.ObjCheck)) {
		markObjectTypeInfo(dispatchRegistry, node.nodeType, modulePath);
		walkChildrenGeneric(dispatchRegistry, node, modulePath);
		return;
	}

	if (k == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "instanceof") {
		const rhs = (node.data as BinaryExprData).right;
		markObjectTypeInfo(dispatchRegistry, rhs.resolvedSym != null ? rhs.resolvedSym.symbolType : rhs.nodeType, modulePath);
		walkChildrenGeneric(dispatchRegistry, node, modulePath);
		return;
	}

	// MemberExpr — walk object + mark resolved extension/class method
	if (k == NodeKind.MemberExpr) {
		const md = node.data as MemberExprData;
		walkBody(dispatchRegistry, md.object, modulePath);
		if (node.resolvedSym != null) markReferenced(dispatchRegistry, node.resolvedSym, modulePath);
		return;
	}

	// For all other nodes: walk children generically via forEachChild
	// NOTE: forEachChild uses a callback — we pass module-level state
	// instead of closure-captured value-type arrays to avoid use-after-free
	walkChildrenGeneric(dispatchRegistry, node, modulePath);
}

function markBakedArrayFields(dispatchRegistry: DispatchRegistry, node: Node, modulePath: string): void {
	const owner = peelToStructOrUnion(node.nodeType);
	if (owner == null || owner.kind != TypeKind.Struct) return;
	const od = (node.data as VariableDeclData).initializer.data as ObjectLiteralData;
	for (let i = 0; i < od.properties.length; i += 1) {
		const fieldT = declaredFieldType(owner, od.keys[i]);
		const arrT = fieldT != null && bakedRefArrayType(fieldT) != null ? fieldT.typeReturn : null;
		if (arrT != null && bakedArrayCarrier(od.properties[i]) != null) markRefArrayCell(dispatchRegistry, arrT, modulePath);
	}
}

function moveTypeInfoOwnerIntoCore(dispatchRegistry: DispatchRegistry, key: string, demander: string): void {
	if (_imageModules.size == 0 || _imageModules.has(demander)) return;
	for (const demand of _aliveSet.typeInfos) {
		if (demand.key != key) continue;
		if (!_imageModules.has(demand.owner)) return;
		demand.owner = demander;
		aliveSetAddModule(_aliveSet, demander);
		if (demand.destroy != null) markReferenced(dispatchRegistry, demand.destroy, demander);
		if (demand.trace != null) markReferenced(dispatchRegistry, demand.trace, demander);
		if (demand.custody != null) markReferenced(dispatchRegistry, demand.custody, demander);
		if (demand.finalize != null) markReferenced(dispatchRegistry, demand.finalize, demander);
		if (demand.release != null) markReferenced(dispatchRegistry, demand.release, demander);
		return;
	}
}

function markCellDemander(dispatchRegistry: DispatchRegistry, demand: CTypeInfoDemand, modulePath: string): void {
	const demander = _singleModule != "" ? _singleModule : modulePath;
	const demanders = _cellDemanders.get(demand.key);
	if (demanders == null) _cellDemanders.set(demand.key, [demander]);
	else if (demanders.includes(demander)) return;
	else demanders.push(demander);
	aliveSetAddModule(_aliveSet, demander);
	if (demand.destroy != null) markReferenced(dispatchRegistry, demand.destroy, demander);
	if (demand.trace != null) markReferenced(dispatchRegistry, demand.trace, demander);
	if (demand.custody != null) markReferenced(dispatchRegistry, demand.custody, demander);
	if (demand.reach != null) markReferenced(dispatchRegistry, demand.reach, demander);
}

function markRefArrayCell(dispatchRegistry: DispatchRegistry, arrT: Type, modulePath: string): void {
	if (_sourceDependenciesOnly) return;
	if (_rowsOn) {
		rowRefArrayCell(dispatchRegistry, arrT, modulePath);
		return;
	}
	const key = refArrayCellKey(arrT);
	const known = _cellInfos.get(key);
	if (known != null) {
		markCellDemander(dispatchRegistry, known, modulePath);
		return;
	}
	const destroy = refArrayCellOp(arrT, AttachedOp.AttachedDestructor);
	if (destroy == null) throw new Error(`internal: ref-array cell ${key} is boxed in ${modulePath} before its destroy op was lifted`);
	const trace = refArrayCellOp(arrT, AttachedOp.AttachedTrace);
	const custody = refArrayCellOp(arrT, AttachedOp.AttachedCustody);
	const demand: CTypeInfoDemand = { kind: TypeInfoKind.RefArrayCell, subject: createRef(arrT), key, owner: "", cName: "", destroy, trace, baseKey: "", custody };
	addCellDemand(dispatchRegistry, demand, modulePath);
}

function markArcCell(dispatchRegistry: DispatchRegistry, pointee: Type, modulePath: string): void {
	if (_rowsOn) {
		rowArcCell(dispatchRegistry, pointee, modulePath);
		return;
	}
	const key = arcCellKey(pointee);
	const known = _cellInfos.get(key);
	if (known != null) {
		markCellDemander(dispatchRegistry, known, modulePath);
		return;
	}
	const destroy = arrayElementNeedsCleanup(pointee) ? getOpByKey(pointee, AttachedOp.AttachedDestructor) : null;
	const demand: CTypeInfoDemand = { kind: TypeInfoKind.ArcCell, subject: pointee, key, owner: "", cName: "", destroy, trace: null, baseKey: "" };
	addCellDemand(dispatchRegistry, demand, modulePath);
}

function addCellDemand(dispatchRegistry: DispatchRegistry, demand: CTypeInfoDemand, modulePath: string): void {
	if (_aliveSet.typeInfoKeys.has(demand.key)) throw new Error(`internal: cell TypeInfo key ${demand.key} is already demanded as another kind`);
	_aliveSet.typeInfoKeys.add(demand.key);
	_aliveSet.typeInfos.push(demand);
	_cellInfos.set(demand.key, demand);
	markCellDemander(dispatchRegistry, demand, modulePath);
}

function markPromiseAllResult(dispatchRegistry: DispatchRegistry, resultType: Type, modulePath: string): void {
	if (_sourceDependenciesOnly) return;
	let collected = awaitedType(resultType);
	if (collected != null && collected.kind == TypeKind.Ref && collected.typeReturn != null) collected = collected.typeReturn;
	if (collected == null || collected.kind != TypeKind.Array || collected.typeReturn == null) return;
	if (promiseAllShape(collected.typeReturn) == PromiseAllShape.None) return;
	markRefArrayCell(dispatchRegistry, createArray(collected.typeReturn), modulePath);
}

// Union narrow/project sites make codegen emit variant Copy/Destroy calls with no AST edge.
function markUnionHookEdges(dispatchRegistry: DispatchRegistry, t: Type): void {
	if (_sourceDependenciesOnly) return;
	if (!_rowsOn) {
		if (_markedUnions.has(t)) return;
		_markedUnions.add(t);
	}
	for (const vt of t.typeChildren) {
		if (vt == null) continue;
		let vbase = vt;
		if ((vt.kind == TypeKind.Ref || vt.kind == TypeKind.Ptr) && vt.typeReturn != null) vbase = vt.typeReturn;
		markOpEdge(dispatchRegistry, vbase, AttachedOp.AttachedAsgn);
		markOpEdge(dispatchRegistry, vbase, AttachedOp.AttachedDestructor);
		markOpEdge(dispatchRegistry, vbase, AttachedOp.AttachedTrace);
	}
	if (t.typeName.length > 0) {
		markOpEdge(dispatchRegistry, t, AttachedOp.AttachedAsgn);
		markOpEdge(dispatchRegistry, t, AttachedOp.AttachedSink);
		markOpEdge(dispatchRegistry, t, AttachedOp.AttachedWasMoved);
	}
}

function markOpEdge(dispatchRegistry: DispatchRegistry, t: Type, op: AttachedOp): void {
	const sym = getOpByKey(t, op);
	if (sym == null) return;
	if (_rowsOn) rowMergedSym(dispatchRegistry, sym, opKey(t, op), "");
	else markSymAndWalk(dispatchRegistry, sym, "");
}

function markRematerializedMemberTypeInfo(dispatchRegistry: DispatchRegistry, conv: Type | null, modulePath: string): void {
	if (conv == null || conv.kind == TypeKind.Union) return;
	const member = unwrapPointerLikeForVariant(conv);
	if (member != null && member != conv && member.kind == TypeKind.Struct) markObjectTypeInfo(dispatchRegistry, member, modulePath);
}

function opOwner(op: Symbol | null, fallback: string): string {
	if (op == null) return fallback;
	const home = opHome(op, fallback);
	return home != "" ? home : fallback;
}

function markAllocationInfo(dispatchRegistry: DispatchRegistry, allocated: Type | null, modulePath: string): void {
	if (allocated == null) return;
	let t = peelTransparentInstance(allocated);
	const nullableRef = unwrapRefNullUnion(t);
	if (nullableRef != null) t = nullableRef;
	if (t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr) markObjectTypeInfo(dispatchRegistry, t, modulePath);
}

function markObjectTypeInfo(dispatchRegistry: DispatchRegistry, type: Type | null, modulePath: string): void {
	if (_sourceDependenciesOnly) return;
	if (_rowsOn) {
		rowObject(dispatchRegistry, type, modulePath);
		return;
	}
	const subject = typeInfoSubject(type);
	if (subject == null) return;
	if (subject.sym != null && hasFlag(subject.sym, SymbolFlag.ImportC)) return;
	const key = objectTypeInfoKey(subject);
	if (_aliveSet.typeInfoKeys.has(key)) {
		moveTypeInfoOwnerIntoCore(dispatchRegistry, key, modulePath);
		return;
	}
	const destroy = getOpByKey(subject, AttachedOp.AttachedDestructor);
	const trace = getOpByKey(subject, AttachedOp.AttachedTrace);
	const custody = getOpByKey(subject, AttachedOp.AttachedCustody);
	const finalize = getOpByKey(subject, AttachedOp.AttachedFinalize);
	const release = getOpByKey(subject, AttachedOp.AttachedRelease);
	let owner = _singleModule != "" ? _singleModule : modulePath;
	if (_singleModule == "") {
		if (subject.sym != null && subject.sym.modulePath != "") owner = subject.sym.modulePath;
		else owner = opOwner(destroy, modulePath);
		if (_imageModules.size > 0 && !_imageModules.has(modulePath) && _imageModules.has(owner)) owner = modulePath;
	}
	_aliveSet.typeInfoKeys.add(key);
	let baseKey = "";
	const base = classBaseOf(subject);
	if (base != null) {
		markObjectTypeInfo(dispatchRegistry, base, modulePath);
		baseKey = objectTypeInfoKey(typeInfoSubject(base)!);
	}
	const demand: CTypeInfoDemand = { kind: TypeInfoKind.Object, subject, key, owner, cName: "", destroy, trace, baseKey, custody, finalize, release };
	_aliveSet.typeInfos.push(demand);
	aliveSetAddModule(_aliveSet, owner);
	if (destroy != null) markReferenced(dispatchRegistry, destroy, owner);
	if (trace != null) markReferenced(dispatchRegistry, trace, owner);
	if (custody != null) markReferenced(dispatchRegistry, custody, owner);
	if (finalize != null) markReferenced(dispatchRegistry, finalize, owner);
	if (release != null) markReferenced(dispatchRegistry, release, owner);
}

function classBaseOf(subject: Type): Type | null {
	let parent: Type | null = null;
	if (subject.kind == TypeKind.Struct) parent = subject.typeExtra;
	else if (subject.kind == TypeKind.GenericInstance && runtimeClassSym(subject) != null) parent = classParentOf(subject);
	if (parent == null) return null;
	const inner = parent.kind == TypeKind.Ref && parent.typeReturn != null ? parent.typeReturn : parent;
	if (inner.kind == TypeKind.GenericInstance) return inner;
	if (inner.kind != TypeKind.Struct || inner.typeName == "") return null;
	return inner;
}

// Walk all children of a node generically via shared forEachChild
function walkChildrenGeneric(dispatchRegistry: DispatchRegistry, node: Node, modulePath: string): void {
	forEachChild(node, (child: Node): void => {
		walkBody(dispatchRegistry, child, modulePath);
	});
}

function walkNamedDecls(dispatchRegistry: DispatchRegistry, modulePath: string, name: string): void {
	const key = modulePath + ":" + name;
	if (visitedHas(key)) return;
	visitedAdd(key);
	let di = _declHead.get(key) ?? -1;
	while (di >= 0) {
		walkDecl(dispatchRegistry, di);
		di = _declNext[di];
	}
}

// Dispatch bucket edge (NIM-REF CG-17: a reachable base method makes every
// override + its class TypeInfo reachable — the msDisp_* if-chain
// references them all regardless of static call sites).
function markDispatchOverrides(dispatchRegistry: DispatchRegistry, dde: DispMethodEntry | null): void {
	if (dde == null || dde.overloaded) return;
	for (const ov of dispatchOverridesFor(dispatchRegistry, dde.classSym, dde.methodName)) {
		markSymAndWalk(dispatchRegistry, ov.sym, ov.sym.modulePath);
		markObjectTypeInfo(dispatchRegistry, ov.classSym.symbolType, ov.classSym.modulePath);
	}
}

function opHome(sym: Symbol, user: string): string {
	if (sym.modulePath != "") return sym.modulePath;
	let home = "";
	let di = _symDeclHead.get(sym) ?? -1;
	while (di >= 0) {
		if (_declPaths[di] == user) return user;
		if (home == "") home = _declPaths[di];
		di = _symDeclNext[di];
	}
	return home;
}

function noteOpUse(sym: Symbol, user: string): void {
	if (!hasFlag(sym, SymbolFlag.GeneratedOp)) return;
	const home = opHome(sym, user);
	if (home == "" || home == user) return;
	const users = _aliveSet.foreignOps.get(sym);
	if (users == null) _aliveSet.foreignOps.set(sym, [user]);
	else if (!users.includes(user)) users.push(user);
}

function markReferenced(dispatchRegistry: DispatchRegistry, sym: Symbol, modulePath: string): void {
	if (_rowsOn) {
		rowReferenced(dispatchRegistry, sym, modulePath);
		return;
	}
	if (isCompileTimeExtern(sym)) {
		noteCompileTimeReach(sym);
		return;
	}
	noteOpUse(sym, modulePath);
	markSymAndWalk(dispatchRegistry, sym, modulePath);
	for (const overload of sym.overloads) markSymAndWalk(dispatchRegistry, overload, modulePath);
}

function markSymAndWalk(dispatchRegistry: DispatchRegistry, sym: Symbol, modulePath: string): void {
	if (_rowsOn) {
		rowSym(dispatchRegistry, sym, modulePath);
		return;
	}
	if (_visitedSyms.has(sym)) return;
	_visitedSyms.add(sym);
	const winner = opMergeWinner(sym);
	if (winner != sym) markSymAndWalk(dispatchRegistry, winner, modulePath);
	if (sym.name == "msImmortalize" || sym.name == "msImmortalEnd" || sym.name == "msImmortalizeClosure") _immortalizes = true;
	aliveSetAddSym(_aliveSet, sym);
	const home = sym.modulePath != "" ? sym.modulePath : modulePath;
	if (home != "") aliveSetAddModule(_aliveSet, home);
	markDispatchOverrides(dispatchRegistry, dispatchEntryFor(dispatchRegistry, sym));
	let di = _symDeclHead.get(sym) ?? -1;
	if (di < 0 && sym.instantiatedFrom != null) {
		markInstanceCopy(dispatchRegistry, sym);
		return;
	}
	while (di >= 0) {
		walkDecl(dispatchRegistry, di);
		di = _symDeclNext[di];
	}
}

function markInstanceCopy(dispatchRegistry: DispatchRegistry, sym: Symbol): void {
	const checked = instanceArgsOf(sym);
	let di = _instDeclHead.get(sym.instantiatedFrom!) ?? -1;
	while (di >= 0) {
		const copy = _declSyms[di]!;
		if (sameInstanceArgs(instanceArgsOf(copy), checked)) {
			aliveSetAddSym(_aliveSet, copy);
			walkDecl(dispatchRegistry, di);
		}
		di = _instDeclNext[di];
	}
}

function markClassInit(dispatchRegistry: DispatchRegistry, classDecl: Node, modulePath: string): void {
	const routine = classDecl.resolvedSym != null ? ctorRoutineOf(classDecl.resolvedSym) : null;
	if (routine != null) markSymAndWalk(dispatchRegistry, routine, modulePath);
}

function markRootDecl(dispatchRegistry: DispatchRegistry, decl: Node, modulePath: string): void {
	if (decl.resolvedSym == null) throw new Error(`internal: root declaration '${topDeclName(decl)}' of ${modulePath} has no symbol`);
	markSymAndWalk(dispatchRegistry, decl.resolvedSym, modulePath);
}

// A complete HCR core keeps what an image may demand on its first use: a class's TypeInfo and
// hooks otherwise appear only with an allocation site, and every member and constructor variant
// of an exported class, because a use by an image is recorded only in that image. Instance
// members come from the dispatch registry's entries of the class, constructors from its routine
// and their variants; static members are found by `staticOwner` in markCompleteStatics.
function markCompleteClass(dispatchRegistry: DispatchRegistry, decl: Node, modulePath: string, complete: HashSet<Symbol>): void {
	if (_sourceDependenciesOnly || decl.kind != NodeKind.ClassDecl || decl.resolvedSym == null) return;
	if (decl.nodeType != null && hasGenericParams(decl.nodeType)) return;
	const classSym = decl.resolvedSym;
	markObjectTypeInfo(dispatchRegistry, classSym.symbolType, modulePath);
	complete.add(classSym);
	for (const entry of dispatchRegistry.byClass.get(classSym) ?? []) {
		if (entry.sym.symbolKind != SymbolKind.Function) throw new Error(`internal: member '${entry.methodName}' of class '${classSym.name}' in ${modulePath} is a ${entry.sym.symbolKind}, not a function`);
		markReferenced(dispatchRegistry, entry.sym, modulePath);
	}
	const impl = ctorRoutineOf(classSym);
	if (impl == null) return;
	for (const body of ctorBodiesOf(classSym)) markSymAndWalk(dispatchRegistry, body, modulePath);
	for (const variant of ctorVariantsOf(impl)) markSymAndWalk(dispatchRegistry, variant, modulePath);
}

function markCompleteStatics(dispatchRegistry: DispatchRegistry, program: Node, modulePath: string, complete: HashSet<Symbol>): void {
	for (const stmt of (program.data as ProgramData).programStmts) {
		let bare = stmt;
		if (bare.kind == NodeKind.DecoratedDecl) {
			const inner = (bare.data as DecoratedDeclData).decoratedNode;
			if (inner != null) bare = inner;
		}
		if (bare.kind != NodeKind.FunctionDecl || bare.resolvedSym == null) continue;
		const owner = bare.resolvedSym.staticOwner;
		if (owner != null && complete.has(owner)) markRootDecl(dispatchRegistry, bare, modulePath);
	}
}

function walkDecl(dispatchRegistry: DispatchRegistry, di: int32): void {
	if (_declWalked[di]) return;
	_declWalked[di] = true;
	const held = _declNodes[di];
	if (held == null) throw new Error(`internal: the alive walk reaches the declaration at statement ${_declStmt[di]} of ${_declPaths[di]}, whose analysed tree was not decoded`);
	const found = held!;
	const modulePath = _declPaths[di];
	const name = topDeclName(found);
	if (found.resolvedSym != null) {
		aliveSetAddSym(_aliveSet, found.resolvedSym);
		markDispatchOverrides(dispatchRegistry, dispatchEntryFor(dispatchRegistry, found.resolvedSym));
	} else {
		throw new Error(`internal: declaration '${name}' of ${modulePath} reached reachability without a symbol`);
	}
	aliveSetAddModule(_aliveSet, modulePath);
	if (found.nodeType != null && hasGenericParams(found.nodeType)) return;
	_walkStack.push(name);
	walkBody(dispatchRegistry, found, modulePath);
	_walkStack.pop();
	// Codegen lowers `super(args)` to `<Parent>_init(this, args)` with no AST
	// edge, so a live class keeps its init alive, as `new C(...)` needs.
	if (found.kind == NodeKind.ClassDecl) markClassInit(dispatchRegistry, found, modulePath);
	// Actors: actorLower erased the NewExpr before this walk runs, so
	// no allocation-site edge fires — but a spawned actor's TypeInfo
	// is always demanded.
	const isActorOrigin = found.kind == NodeKind.ActorDecl
		|| (found.kind == NodeKind.ClassDecl && found.resolvedSym != null
			&& found.resolvedSym.symbolKind == SymbolKind.Actor);
	if (isActorOrigin) {
		markObjectTypeInfo(dispatchRegistry, found.resolvedSym.symbolType, modulePath);
	}
}

function isCompileTimeExtern(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Function && hasFlag(sym, SymbolFlag.ImportC) && _compileTimeModules.has(sym.modulePath);
}

function noteCompileTimeReach(sym: Symbol): void {
	if (_reachedCompileTime.has(sym)) return;
	_reachedCompileTime.add(sym);
	const chain = _walkStack.slice(0);
	chain.push(sym.name);
	_aliveSet.compileTimeReaches.push(chain.join(" -> "));
}

// The declaration a top-level statement introduces, unwrapped from
// ExportDecl/DecoratedDecl, or null when it declares nothing walkable.
function topDecl(node: Node | null): Node | null {
	if (node == null) return null;
	const k = node.kind;
	if (k == NodeKind.ExportDecl) return topDecl((node.data as ExportDeclData).exportedDecl);
	if (k == NodeKind.DecoratedDecl) return topDecl((node.data as DecoratedDeclData).decoratedNode);
	if (k == NodeKind.FunctionDecl || k == NodeKind.VariableDecl || k == NodeKind.ClassDecl
		|| k == NodeKind.ActorDecl || k == NodeKind.InterfaceDecl || k == NodeKind.StructDecl
		|| k == NodeKind.EnumDecl || k == NodeKind.TypeAliasDecl || k == NodeKind.ExternDecl) return node;
	return null;
}

function topDeclName(decl: Node): string {
	const k = decl.kind;
	if (k == NodeKind.FunctionDecl) return (decl.data as FunctionDeclData).fnName;
	if (k == NodeKind.VariableDecl) return (decl.data as VariableDeclData).declName;
	if (k == NodeKind.ClassDecl) return (decl.data as ClassDeclData).className;
	if (k == NodeKind.ActorDecl) return (decl.data as ActorDeclData).actorName;
	if (k == NodeKind.InterfaceDecl || k == NodeKind.StructDecl) {
		return (decl.data as { interfaceName: string, interfaceFields: string[], interfaceFieldTypes: string[] }).interfaceName;
	}
	if (k == NodeKind.EnumDecl) return (decl.data as { enumName: string, enumMembers: string[] }).enumName;
	if (k == NodeKind.TypeAliasDecl) return (decl.data as { aliasName: string, aliasType: string, aliasIsDistinct: boolean }).aliasName;
	return (decl.data as ExternDeclData).externName;
}

const ANY_EXPORT = "*";

function declaredNameAlive(modulePath: string, name: string): boolean {
	let di = _declHead.get(modulePath + ":" + name) ?? -1;
	while (di >= 0) {
		const sym = _declSyms[di];
		if (sym != null && aliveSetHasSym(_aliveSet, sym)) return true;
		di = _declNext[di];
	}
	return false;
}

function reachesAliveThroughReexports(graph: ModuleGraph, modulePath: string, name: string, memo: HashMap<string, boolean>): boolean {
	const anyName = name == ANY_EXPORT;
	if (anyName ? aliveSetHasModule(_aliveSet, modulePath) : declaredNameAlive(modulePath, name)) return true;
	const key = modulePath + ":" + name;
	const known = memo.get(key);
	if (known != null) return known;
	memo.set(key, false);
	const mod = findModule(graph, modulePath);
	if (mod == null) return false;
	let reached = false;
	for (const imp of mod.imports) {
		for (let i = 0; i < imp.names.length; i += 1) {
			const isStar = imp.names[i] == ANY_EXPORT;
			const isNamespaceImport = isStar && imp.aliases[i] != ANY_EXPORT;
			if (isNamespaceImport) continue;
			let sourceName = "";
			if (isStar) {
				sourceName = name;
			} else if (anyName || imp.aliases[i] == name) {
				sourceName = imp.names[i];
			}
			if (sourceName == "") continue;
			if (reachesAliveThroughReexports(graph, imp.sourcePath, sourceName, memo)) reached = true;
		}
	}
	if (reached) {
		memo.set(key, true);
		aliveSetAddModule(_aliveSet, modulePath);
	}
	return reached;
}

function markReexportConduitsAlive(graph: ModuleGraph): void {
	const memo = new HashMap<string, boolean>();
	for (const mod of graph.modules) {
		if (!aliveSetHasModule(_aliveSet, mod.path)) continue;
		for (const imp of mod.imports) {
			for (let i = 0; i < imp.names.length; i += 1) {
				const isStarExport = imp.names[i] == ANY_EXPORT && imp.aliases[i] == ANY_EXPORT;
				if (isStarExport) continue;
				reachesAliveThroughReexports(graph, imp.sourcePath, imp.names[i], memo);
			}
		}
	}
}

function markSideEffectImportsAlive(graph: ModuleGraph): void {
	const pending: string[] = [];
	for (const mod of graph.modules) {
		if (aliveSetHasModule(_aliveSet, mod.path)) pending.push(mod.path);
	}
	while (pending.length > 0) {
		const mod = findModule(graph, pending.pop());
		if (mod == null) continue;
		for (const imp of mod.imports) {
			if ((imp.names.length > 0 && !isCHeaderPath(imp.sourcePath)) || aliveSetHasModule(_aliveSet, imp.sourcePath)) continue;
			aliveSetAddModule(_aliveSet, imp.sourcePath);
			pending.push(imp.sourcePath);
		}
	}
}

function markImportedInitModulesAlive(graph: ModuleGraph, entryPath: string, initModules: HashSet<string>): void {
	const seen = new HashSet<string>();
	const pending: string[] = [entryPath];
	while (pending.length > 0) {
		const path = pending.pop();
		if (seen.has(path)) continue;
		seen.add(path);
		if (initModules.has(path)) aliveSetAddModule(_aliveSet, path);
		const mod = findModule(graph, path);
		if (mod == null) continue;
		for (const imp of mod.imports) pending.push(imp.sourcePath);
	}
}

function markImportedModulesAlive(graph: ModuleGraph): void {
	let known: int32 = -1;
	while (aliveSetModuleCount(_aliveSet) != known) {
		known = aliveSetModuleCount(_aliveSet);
		markSideEffectImportsAlive(graph);
		markReexportConduitsAlive(graph);
	}
}

// ===== Reach rows =====

// Under the reads oracle each unit's tree is walked once more with `_rowsOn`: every mark the walk would make is written as a row
// instead, in the order the walk makes it, and the alive set settled from the rows (reachRows.ms) must be the one the walk gave.
let _rowsOn = false;
let _rowSink: string[] = [];
let _rowSeen = new HashSet<string>();
let _sinkStack: string[][] = [];
let _seenStack: HashSet<string>[] = [];
let _nodeRows: string[] = [];
let _nodeDone = new HashSet<Symbol>();
let _rowKeys = new HashMap<Symbol, string>();
let _rootFunctions = new HashSet<Symbol>();
let _rowRank = new HashMap<Symbol, int32>();
let _sharedOpKeys = new HashSet<string>();
let _rowPath = "";
let _rowModulesExtracted = 0;
let _rowTypes = new HashMap<string, Type>();

export function reachRowModulesExtracted(): int32 {
	return _rowModulesExtracted;
}

function rowHome(sym: Symbol): string {
	const di = _symDeclHead.get(sym) ?? -1;
	return di >= 0 ? _declPaths[di] : sym.modulePath;
}

function rowKeyOf(sym: Symbol): string {
	const known = _rowKeys.get(sym);
	if (known != null) return known;
	const rank = _rowRank.get(sym);
	const key = `${lowerSymKeyOf(sym)}@${rowHome(sym)}${rank == null ? "?" : rank > 0 ? `#${rank}` : ""}`;
	_rowKeys.set(sym, key);
	return key;
}

// Declared symbols of one module that share a key are told apart by their order in the module, so a declaration moving in another module moves no row here.
function rowRanks(): void {
	_rowRank = new HashMap<Symbol, int32>();
	const counts = new HashMap<string, int32>();
	for (let di = _declNodes.length - 1; di >= 0; di -= 1) {
		const sym = _declSyms[di];
		if (sym == null || _rowRank.has(sym)) continue;
		const slot = `${_declPaths[di]}\u0000${lowerSymKeyOf(sym)}`;
		const n = counts.get(slot) ?? 0;
		counts.set(slot, n + 1);
		_rowRank.set(sym, n);
	}
}

function rowDeclId(di: int32): string {
	return `${_declPaths[di]}:${_declStmt[di]}`;
}

// A mark repeated inside one block does nothing the first did not, so the block keeps it once.
function rowPush(text: string): void {
	if (_rowSeen.has(text)) return;
	_rowSeen.add(text);
	_rowSink.push(text);
}

function rowOpen(): void {
	_sinkStack.push(_rowSink);
	_seenStack.push(_rowSeen);
	_rowSink = [];
	_rowSeen = new HashSet<string>();
}

function rowClose(): string[] {
	const inner = _rowSink;
	_rowSink = _sinkStack.pop()!;
	_rowSeen = _seenStack.pop()!;
	return inner;
}

function rowAppend(parts: string[][]): void {
	for (const part of parts) for (const row of part) _rowSink.push(row);
}

function rowNode(dispatchRegistry: DispatchRegistry, sym: Symbol): void {
	if (_nodeDone.has(sym)) return;
	_nodeDone.add(sym);
	const winner = opMergeWinner(sym);
	const anyKey = emitEverywhere() ? opKeyOfSym(sym) : null;
	const byKey = anyKey != null && !_sharedOpKeys.has(anyKey);
	if (!byKey && winner != sym) rowNode(dispatchRegistry, winner);
	let copies = "-";
	if ((_symDeclHead.get(sym) ?? -1) < 0 && sym.instantiatedFrom != null) {
		const checked = instanceArgsOf(sym);
		const ids: string[] = [];
		let di = _instDeclHead.get(sym.instantiatedFrom!) ?? -1;
		while (di >= 0) {
			if (sameInstanceArgs(instanceArgsOf(_declSyms[di]!), checked)) ids.push(rowDeclId(di));
			di = _instDeclNext[di];
		}
		if (ids.length > 0) copies = ids.join("\u001f");
	}
	rowOpen();
	markDispatchOverrides(dispatchRegistry, dispatchEntryFor(dispatchRegistry, sym));
	const pre = rowClose();
	const immortal = sym.name == "msImmortalize" || sym.name == "msImmortalEnd" || sym.name == "msImmortalizeClosure";
	_nodeRows.push(`N\t${pre.length}\t${rowKeyOf(sym)}\t${byKey ? `O:${anyKey}` : winner != sym ? rowKeyOf(winner) : "-"}\t${immortal ? 1 : 0}\t${sym.modulePath}\t${copies}`);
	for (const row of pre) _nodeRows.push(row);
}

function reboundHookKey(sym: Symbol): string | null {
	if (!emitEverywhere() || !hasFlag(sym, SymbolFlag.GeneratedOp) || rowHome(sym) == _rowPath) return null;
	const key = opKeyOfSym(sym);
	return key == null || _sharedOpKeys.has(key) ? null : mergedKeyOf(sym);
}

function onlyMarksItsModule(dispatchRegistry: DispatchRegistry, sym: Symbol): boolean {
	if (sym.symbolKind != SymbolKind.Property && (hasSymbolKey(sym) || hasFlag(sym, SymbolFlag.StaticLocal) || hasFlag(sym, SymbolFlag.Global))) return false;
	if (hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.ImportC)) return false;
	if (sym.instantiatedFrom != null || sym.overloads.length > 0 || (_symDeclHead.get(sym) ?? -1) >= 0) return false;
	if (sym.name == "msImmortalize" || sym.name == "msImmortalEnd" || sym.name == "msImmortalizeClosure") return false;
	return opMergeWinner(sym) == sym && dispatchEntryFor(dispatchRegistry, sym) == null;
}

function rowSym(dispatchRegistry: DispatchRegistry, sym: Symbol, user: string): void {
	const rebound = reboundHookKey(sym);
	if (rebound != null) {
		rowPush(`S\t0\tO:${rebound}\t${user}`);
		return;
	}
	if (onlyMarksItsModule(dispatchRegistry, sym)) {
		const home = sym.modulePath != "" ? sym.modulePath : user;
		if (home.startsWith("=O:")) throw new Error(`internal: '${sym.name}' is marked for the home of a hook, ${home}, where a module belongs`);
		if (home != "") rowPush(`M\t0\t${home}`);
		return;
	}
	rowNode(dispatchRegistry, sym);
	rowPush(`S\t0\t${rowKeyOf(sym)}\t${user}`);
}

function rowReferenced(dispatchRegistry: DispatchRegistry, sym: Symbol, user: string): void {
	if (isCompileTimeExtern(sym)) {
		rowPush(`X\t0\t${rowKeyOf(sym)}\t${sym.name}`);
		return;
	}
	const rebound = reboundHookKey(sym);
	if (rebound != null) {
		rowMergedReferenced(dispatchRegistry, sym, rebound, user);
		return;
	}
	if (hasFlag(sym, SymbolFlag.GeneratedOp)) {
		const home = opHome(sym, user);
		if (home != "" && home != user) rowPush(`G\t0\t${rowKeyOf(sym)}\t${user}`);
	}
	rowSym(dispatchRegistry, sym, user);
	for (const overload of sym.overloads) rowSym(dispatchRegistry, overload, user);
}

function rowOpToken(sym: Symbol | null, key: string): string {
	if (sym == null) return "-";
	return _sharedOpKeys.has(key) ? rowKeyOf(sym) : `O:${key}`;
}

function rowOpOwner(sym: Symbol | null, key: string, fallback: string): string {
	if (sym == null) return fallback;
	return _sharedOpKeys.has(key) ? opOwner(sym, fallback) : `=O:${key}\u001f${fallback}`;
}

function mergedKeyOf(sym: Symbol): string {
	const key = opKeyOfSym(sym);
	if (key == null || opByKey(key) != sym) throw new Error(`internal: reach rows meet '${sym.name}' through the merged op tables, yet it is not the routine the merge keeps for its key ${key ?? "-"}`);
	return key;
}

function rowMergedSym(dispatchRegistry: DispatchRegistry, sym: Symbol, key: string, user: string): void {
	if (_sharedOpKeys.has(key)) rowSym(dispatchRegistry, sym, user);
	else rowPush(`S\t0\tO:${key}\t${user}`);
}

function rowMergedReferenced(dispatchRegistry: DispatchRegistry, sym: Symbol, key: string, user: string): void {
	if (_sharedOpKeys.has(key)) {
		rowReferenced(dispatchRegistry, sym, user);
		return;
	}
	if (isCompileTimeExtern(sym) || sym.overloads.length > 0) throw new Error(`internal: reach rows name the hook ${key} by its key, yet '${sym.name}' is a compile-time or overloaded routine`);
	rowPush(`G\t0\tO:${key}\t${user}`);
	rowPush(`S\t0\tO:${key}\t${user}`);
}

function rowMergedAll(dispatchRegistry: DispatchRegistry, ops: (Symbol | null)[], keys: string[], user: string): string[] {
	rowOpen();
	for (let i = 0; i < ops.length; i += 1) {
		const op = ops[i];
		if (op != null) rowMergedReferenced(dispatchRegistry, op, keys[i], user);
	}
	return rowClose();
}

function rowObject(dispatchRegistry: DispatchRegistry, type: Type | null, modulePath: string): void {
	const subject = typeInfoSubject(type);
	if (subject == null) return;
	if (subject.sym != null && hasFlag(subject.sym, SymbolFlag.ImportC)) return;
	const key = objectTypeInfoKey(subject);
	if (!_rowTypes.has(`I:${key}`)) _rowTypes.set(`I:${key}`, subject);
	if (_rowSeen.has(`I:${key}`)) return;
	_rowSeen.add(`I:${key}`);
	const kinds = [AttachedOp.AttachedDestructor, AttachedOp.AttachedTrace, AttachedOp.AttachedCustody, AttachedOp.AttachedFinalize, AttachedOp.AttachedRelease];
	const keys = kinds.map((op: AttachedOp): string => opKey(subject, op));
	const ops = kinds.map((op: AttachedOp): Symbol | null => getOpByKey(subject, op));
	const reachKey = opKey(subject, AttachedOp.AttachedReach);
	const reach = getOpByKey(subject, AttachedOp.AttachedReach);
	const owner = subject.sym != null && subject.sym.modulePath != "" ? subject.sym.modulePath : rowOpOwner(ops[0], keys[0], modulePath);
	let baseKey = "-";
	rowOpen();
	const base = classBaseOf(subject);
	if (base != null) {
		rowObject(dispatchRegistry, base, modulePath);
		baseKey = objectTypeInfoKey(typeInfoSubject(base)!);
	}
	const baseRows = rowClose();
	const opRows = rowMergedAll(dispatchRegistry, ops, keys, owner);
	const reachRows = rowMergedAll(dispatchRegistry, [reach], [reachKey], owner != "" ? owner : reach != null ? reach.modulePath : "");
	const tokens = ops.map((op: Symbol | null, i: number): string => rowOpToken(op, keys[i]));
	_rowSink.push(`I\t${baseRows.length + opRows.length + reachRows.length}\t${key}\t${owner}\t${baseKey}\t${tokens.join("\t")}\t${rowOpToken(reach, reachKey)}\t${baseRows.length}\t${opRows.length}`);
	rowAppend([baseRows, opRows, reachRows]);
}

function rowCell(dispatchRegistry: DispatchRegistry, key: string, kind: int32, user: string, ops: (Symbol | null)[], keys: string[]): void {
	if (_rowSeen.has(`K:${key}`)) return;
	_rowSeen.add(`K:${key}`);
	const opRows = rowMergedAll(dispatchRegistry, ops.slice(0, 3), keys.slice(0, 3), user);
	const reachRows = rowMergedAll(dispatchRegistry, [ops[3]], [keys[3]], user);
	const tokens = ops.map((op: Symbol | null, i: number): string => rowOpToken(op, keys[i]));
	_rowSink.push(`K\t${opRows.length + reachRows.length}\t${key}\t${kind}\t${user}\t${tokens[0]}\t${tokens[1]}\t${tokens[2]}\t${opRows.length}\t${tokens[3]}`);
	rowAppend([opRows, reachRows]);
}

function rowRefArrayCell(dispatchRegistry: DispatchRegistry, arrT: Type, modulePath: string): void {
	const key = refArrayCellKey(arrT);
	const kinds = [AttachedOp.AttachedDestructor, AttachedOp.AttachedTrace, AttachedOp.AttachedCustody, AttachedOp.AttachedReach];
	const ops = kinds.map((op: AttachedOp): Symbol | null => refArrayCellOp(arrT, op));
	if (ops[0] == null) throw new Error(`internal: ref-array cell ${key} is boxed in ${modulePath} before its destroy op was lifted`);
	if (!_rowTypes.has(`K:${key}`)) _rowTypes.set(`K:${key}`, createRef(arrT));
	rowCell(dispatchRegistry, key, 0, modulePath, ops, kinds.map((op: AttachedOp): string => opKeyOfTypeKey(key, op)));
}

function rowArcCell(dispatchRegistry: DispatchRegistry, pointee: Type, modulePath: string): void {
	const destroy = arrayElementNeedsCleanup(pointee) ? getOpByKey(pointee, AttachedOp.AttachedDestructor) : null;
	if (!_rowTypes.has(`K:${arcCellKey(pointee)}`)) _rowTypes.set(`K:${arcCellKey(pointee)}`, pointee);
	rowCell(dispatchRegistry, arcCellKey(pointee), 2, modulePath, [destroy, null, null, null], [opKey(pointee, AttachedOp.AttachedDestructor), "", "", ""]);
}

function rowBlock(head: string, rows: string[], out: string[]): void {
	out.push(`${head.replace("\t#", `\t${rows.length}`)}`);
	for (const row of rows) out.push(row);
}

function rowUnit(dispatchRegistry: DispatchRegistry, graph: ModuleGraph, program: Node, path: string, first: boolean, entryPath: string, isTest: boolean): string[] {
	_rowPath = path;
	_nodeRows = [];
	_nodeDone = new HashSet<Symbol>();
	const imports: string[] = [];
	const decls: string[] = [];
	const roots: string[] = [];
	const stmts = (program.data as ProgramData).programStmts;
	if (first) {
		const mod = findModule(graph, path);
		if (mod != null) for (const imp of mod.imports) imports.push(`P\t0\t${imp.sourcePath}\t${imp.names.join("\u001f")}\t${imp.aliases.join("\u001f")}`);
		const held = opTableKeys(path).filter((op: KeyedOp): boolean => !_sharedOpKeys.has(op.key));
		held.sort((x: KeyedOp, y: KeyedOp): number => x.key < y.key ? -1 : x.key > y.key ? 1 : 0);
		const rank = held.length > 0 ? opRankText(path).replaceAll("\t", "\u001f") : "";
		for (const op of held) {
			const rebound = reboundHookKey(op.sym) != null;
			if (!rebound) rowNode(dispatchRegistry, op.sym);
			imports.push(`H\t0\t${op.key}\t${op.seeded == true ? 1 : 0}\t${rank}\t${rebound ? "#" : rowKeyOf(op.sym)}\t${hasFlag(op.sym, SymbolFlag.GeneratedOp) ? 1 : 0}\t${lowerSymKeyOf(op.sym)}`);
		}
		for (let s = 0; s < stmts.length; s += 1) {
			const decl = topDecl(stmts[s]);
			if (decl == null) continue;
			const sym = decl.resolvedSym;
			if (sym != null) rowNode(dispatchRegistry, sym);
			const generic = decl.nodeType != null && hasGenericParams(decl.nodeType);
			rowOpen();
			if (!generic) walkBody(dispatchRegistry, decl, path);
			const body = rowClose();
			rowOpen();
			if (!generic) {
				if (decl.kind == NodeKind.ClassDecl) markClassInit(dispatchRegistry, decl, path);
				const isActorOrigin = decl.kind == NodeKind.ActorDecl || (sym != null && decl.kind == NodeKind.ClassDecl && sym.symbolKind == SymbolKind.Actor);
				if (isActorOrigin) markObjectTypeInfo(dispatchRegistry, sym!.symbolType, path);
			}
			const post = rowClose();
			decls.push(`D\t${body.length + post.length}\t${path}:${s}\t${path}\t${sym != null ? rowKeyOf(sym) : "-"}\t${topDeclName(decl)}\t${generic ? 1 : 0}\t${body.length}`);
			for (const row of body) decls.push(row);
			for (const row of post) decls.push(row);
		}
	}
	for (const stmt of stmts) {
		if (stmt == null) continue;
		let bare = stmt;
		if (bare.kind == NodeKind.DecoratedDecl) {
			const ddw = bare.data as DecoratedDeclData;
			if (ddw.decoratedNode != null) bare = ddw.decoratedNode;
		}
		if (bare.kind == NodeKind.FunctionDecl && bare.resolvedSym != null && _rootFunctions.has(bare.resolvedSym)) {
			if (!hasFlag(bare.resolvedSym, SymbolFlag.CompileTime)) {
				rowOpen();
				markSymAndWalk(dispatchRegistry, bare.resolvedSym, path);
				for (const row of rowClose()) roots.push(row);
			}
			continue;
		}
		if (bare.kind == NodeKind.TestDecl && (isTest || path == entryPath)) {
			rowOpen();
			walkBody(dispatchRegistry, bare, path);
			rowBlock("Rt\t#", rowClose(), roots);
			continue;
		}
		let initStmt = bare;
		if (bare.kind == NodeKind.ExportDecl) {
			const ed = bare.data as ExportDeclData;
			if (ed.exportedDecl != null) initStmt = ed.exportedDecl;
		}
		if (bare.kind == NodeKind.BlockStmt && bare.flags.has(NodeFlag.GlobalDestroys)) {
			rowOpen();
			walkBody(dispatchRegistry, bare, path);
			rowBlock("Rg\t#", rowClose(), roots);
			continue;
		}
		if (isTopLevelStatement(initStmt)) {
			rowOpen();
			walkBody(dispatchRegistry, bare, path);
			rowBlock(`Ri\t#\t${isBuiltinDirectiveStmt(initStmt) ? 0 : 1}`, rowClose(), roots);
			continue;
		}
		if (exportsCSymbol(bare)) {
			rowOpen();
			markRootDecl(dispatchRegistry, topDecl(bare)!, path);
			for (const row of rowClose()) roots.push(row);
			continue;
		}
		if (path == entryPath && isExportedDecl(bare)) {
			const decl = topDecl(bare);
			if (decl != null && decl.resolvedSym != null && hasFlag(decl.resolvedSym, SymbolFlag.CompileTime)) continue;
			if (decl != null) {
				rowOpen();
				markRootDecl(dispatchRegistry, decl, path);
				for (const row of rowClose()) roots.push(row);
			} else {
				const name = getDeclName(bare);
				if (name != "") roots.push(`Ry\t0\t${name}`);
			}
		}
	}
	const rows: string[] = [];
	for (const row of imports) rows.push(row);
	for (const row of _nodeRows) rows.push(row);
	for (const row of decls) rows.push(row);
	for (const row of roots) rows.push(row);
	return rows;
}

function rowUnits(graph: ModuleGraph, programs: Node[], paths: string[], entryPath: string, isTest: boolean, wanted: HashSet<string> | null, stored: HashMap<string, string[]> | null = null, keyedFromTree: HashSet<string> | null = null): string[][] {
	_rowsOn = true;
	_rowModulesExtracted = 0;
	_rowSink = [];
	_rowSeen = new HashSet<string>();
	const units: string[][] = [];
	const indexed = new HashSet<string>();
	for (let m = 0; m < programs.length; m += 1) {
		const first = !indexed.has(paths[m]);
		indexed.add(paths[m]);
		const held = stored != null ? stored.get(paths[m]) : null;
		if (held != null) {
			if (keyedFromTree != null && keyedFromTree.has(paths[m]) && programs[m] != null) rowUnit(graph.dispatchRegistry, graph, programs[m], paths[m], first, entryPath, isTest);
			units.push(first ? held : []);
			continue;
		}
		if (programs[m] == null || (wanted != null && !wanted.has(paths[m]))) {
			units.push([]);
			continue;
		}
		_rowModulesExtracted += 1;
		units.push(rowUnit(graph.dispatchRegistry, graph, programs[m], paths[m], first, entryPath, isTest));
	}
	_rowsOn = false;
	return units;
}

function checkReachRows(graph: ModuleGraph, programs: Node[], paths: string[], entryPath: string, isTest: boolean, wanted: HashSet<string> | null): void {
	_rowKeys = new HashMap<Symbol, string>();
	_sharedOpKeys = opSharedKeys();
	rowRanks();
	const fExtract = flowStart();
	const rows = rowUnits(graph, programs, paths, entryPath, isTest, wanted);
	flowStop("b.reachRows.extract", fExtract);
	for (let m = 0; m < rows.length; m += 1) if (wanted == null || wanted.has(paths[m])) recordUnitFacts("reach", paths[m], rows[m]);
	if (!lowerOracleOn()) {
		_rowKeys = new HashMap<Symbol, string>();
		return;
	}
	const fSettle = flowStart();
	const settled = settleReachRows(rows, paths, entryPath);
	flowStop("b.reachRows.settle", fSettle);
	const syms = new HashSet<string>();
	const declared = new HashSet<string>();
	for (const sym of _aliveSet._syms) {
		if (onlyMarksItsModule(graph.dispatchRegistry, sym)) continue;
		const key = rowKeyOf(sym);
		const hasDecl = (_symDeclHead.get(sym) ?? -1) >= 0;
		if (syms.has(key) && (hasDecl || declared.has(key))) throw new Error(`internal: reach rows settle: two alive symbols, one declared, share the row key '${key}'`);
		syms.add(key);
		if (hasDecl) declared.add(key);
	}
	for (const key of syms) {
		if (!settled.syms.has(key)) throw new Error(`internal: reach rows settle '${key}' as dead, its trees as alive`);
	}
	for (const key of settled.syms) {
		if (!syms.has(key)) throw new Error(`internal: reach rows settle '${key}' as alive, its trees as dead`);
	}
	for (const path of _aliveSet._modules) {
		if (!settled.modules.has(path)) throw new Error(`internal: reach rows settle module '${path}' as dead, its trees as alive`);
	}
	for (const path of settled.modules) {
		if (!_aliveSet._modules.has(path)) throw new Error(`internal: reach rows settle module '${path}' as alive, its trees as dead`);
	}
	const walked: string[] = [];
	for (const info of _aliveSet.typeInfos) {
		const none = (op: Symbol | null): string => op == null ? "" : rowKeyOf(op);
		walked.push(`t\t${info.key}\t${info.owner}\t${none(info.destroy)}\t${none(info.trace)}\t${info.baseKey}\t${none(info.custody)}\t${none(info.finalize)}\t${none(info.release)}\t${none(info.reach)}`);
	}
	if (walked.length != settled.typeInfos.length) throw new Error(`internal: reach rows settle ${settled.typeInfos.length} TypeInfo demands, its trees ${walked.length}`);
	for (let i = 0; i < walked.length; i += 1) {
		if (walked[i] != settled.typeInfos[i]) throw new Error(`internal: reach rows settle TypeInfo demand ${i} as '${settled.typeInfos[i]}', its trees as '${walked[i]}'`);
	}
	const foreign: string[] = [];
	for (const [sym, users] of _aliveSet.foreignOps) foreign.push(`${rowKeyOf(sym)}\t${users.join(",")}`);
	const settledForeign: string[] = [];
	for (const [key, users] of settled.foreignOps) settledForeign.push(`${key}\t${users.join(",")}`);
	foreign.sort();
	settledForeign.sort();
	if (foreign.join("\n") != settledForeign.join("\n")) throw new Error(`internal: reach rows settle ${settledForeign.length} generated hooks used from another module, its trees ${foreign.length}`);
	if (_aliveSet.compileTimeReaches.join("\n") != settled.compileTimeReaches.join("\n")) throw new Error(`internal: reach rows settle the compile-time reaches '${settled.compileTimeReaches.join("|")}', its trees '${_aliveSet.compileTimeReaches.join("|")}'`);
	_rowKeys = new HashMap<Symbol, string>();
}

export class StoredReach {
	rows: HashMap<string, string[]> = new HashMap<string, string[]>();
	syms: HashMap<string, Symbol[]> = new HashMap<string, Symbol[]>();
	types: HashMap<string, Type[]> = new HashMap<string, Type[]>();
	walkToo: boolean = false;
	used: boolean = false;
	unresolved: int32 = 0;
	unresolvedKeys: string[] = [];
	ambiguous: int32 = 0;
	keyOf: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	declared: HashSet<Symbol> = new HashSet<Symbol>();
	decls: HashMap<string, HeldDecls> = new HashMap<string, HeldDecls>();
}

export class HeldDecls {
	stmts: int32[] = [];
	names: string[] = [];
	syms: (Symbol | null)[] = [];
}

// The declaration rows a module stores for the alive set to read when its analysed tree is not decoded: statement, name and symbol key, in statement order.
export function topDeclRows(program: Node): string[] {
	const rows: string[] = [];
	const stmts = (program.data as ProgramData).programStmts;
	for (let s = 0; s < stmts.length; s += 1) {
		const decl = topDecl(stmts[s]);
		if (decl == null) continue;
		rows.push(`${s}\t${topDeclName(decl)}\t${decl.resolvedSym != null ? lateRowKey(decl.resolvedSym!) : "-"}`);
	}
	return rows;
}

// A module's top-level declarations' symbols in statement order, the order its declaration rows hold them.
export function topDeclSyms(program: Node): (Symbol | null)[] {
	const syms: (Symbol | null)[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = topDecl(stmt);
		if (decl != null) syms.push(decl.resolvedSym);
	}
	return syms;
}

let _keySyms = new HashMap<string, Symbol[]>();
let _keyTypes = new HashMap<string, Type>();
let _typeHomesDone = new HashSet<string>();

function noteKeySym(sym: Symbol, keys: HashMap<Symbol, string>): void {
	if (keys.has(sym)) return;
	const key = rowKeyOf(sym);
	keys.set(sym, key);
	const held = _keySyms.get(key);
	if (held == null) _keySyms.set(key, [sym]);
	else held.push(sym);
	for (const overload of sym.overloads) noteKeySym(overload, keys);
}

function treeSyms(node: Node, out: Symbol[]): void {
	if (node == null) return;
	if (node.resolvedSym != null) out.push(node.resolvedSym);
	forEachChild(node, (child: Node): void => {
		treeSyms(child, out);
	});
}

function indexRowKeys(dispatchRegistry: DispatchRegistry, programs: Node[], paths: string[], stored: StoredReach): void {
	for (const sym of _declSyms) {
		if (sym == null) continue;
		stored.declared.add(sym);
		noteKeySym(sym, stored.keyOf);
	}
	const extracted: Symbol[] = [];
	for (const sym of _rowKeys.keys()) extracted.push(sym);
	for (const sym of extracted) noteKeySym(sym, stored.keyOf);
	const note = (sym: Symbol): void => {
		if (!stored.keyOf.has(sym) && !onlyMarksItsModule(dispatchRegistry, sym)) noteKeySym(sym, stored.keyOf);
	};
	for (let m = 0; m < programs.length; m += 1) {
		const held = stored.syms.get(paths[m]);
		if (held != null) {
			for (const sym of held) note(sym);
			continue;
		}
		if (programs[m] == null) continue;
		const found: Symbol[] = [];
		treeSyms(programs[m], found);
		for (const sym of found) note(sym);
	}
}

function resolveKey(key: string, stored: StoredReach, kind: string): Symbol[] {
	const syms = _keySyms.get(key);
	if (syms == null) {
		stored.unresolved += 1;
		if (stored.unresolvedKeys.length < 8) stored.unresolvedKeys.push(`${kind} ${key}`);
		return [];
	}
	if (syms.length > 1) stored.ambiguous += 1;
	return syms;
}

function resolveOp(key: string, stored: StoredReach): Symbol | null {
	if (key == "") return null;
	const syms = resolveKey(key, stored, "op");
	if (syms.length > 1) throw new Error(`internal: the hook or op '${key}' of the stored reach rows names ${syms.length} symbols this build holds`);
	return syms.length > 0 ? syms[0] : null;
}

function indexHomeTypes(home: string, stored: StoredReach): void {
	if (_typeHomesDone.has(home)) return;
	_typeHomesDone.add(home);
	const held = stored.types.get(home);
	if (held == null) return;
	const note = (slot: string, t: Type): void => {
		const had = _keyTypes.get(slot);
		if (had == null || (had.kind != TypeKind.GenericInstance && t.kind == TypeKind.GenericInstance)) _keyTypes.set(slot, t);
	};
	for (const t of held) {
		const subject = typeInfoSubject(t);
		if (subject != null) note(`I:${objectTypeInfoKey(subject)}`, subject);
		if (t.kind == TypeKind.Array) note(`K:${refArrayCellKey(t)}`, createRef(t));
		note(`K:${arcCellKey(t)}`, t);
	}
}

function resolveSubject(slot: string, homes: string[], stored: StoredReach): Type | null {
	const fresh = _rowTypes.get(slot);
	if (fresh != null) return fresh;
	for (const home of homes) {
		indexHomeTypes(home, stored);
		const found = _keyTypes.get(slot);
		if (found != null) return found;
	}
	for (const home of stored.types.keys()) indexHomeTypes(home, stored);
	const any = _keyTypes.get(slot);
	if (any != null) return any;
	stored.unresolved += 1;
	if (stored.unresolvedKeys.length < 8) stored.unresolvedKeys.push(`typeInfo ${slot}`);
	return null;
}

function aliveFromRows(graph: ModuleGraph, programs: Node[], paths: string[], entryPath: string, isTest: boolean, rowModules: HashSet<string> | null, stored: StoredReach): AliveSet {
	_aliveSet = createAliveSet();
	_rowKeys = new HashMap<Symbol, string>();
	_rowTypes = new HashMap<string, Type>();
	_keySyms = new HashMap<string, Symbol[]>();
	_keyTypes = new HashMap<string, Type>();
	_typeHomesDone = new HashSet<string>();
	_sharedOpKeys = opSharedKeys();
	rowRanks();
	const analysedAgain = new HashSet<string>();
	for (const path of stored.rows.keys()) if (!stored.syms.has(path)) analysedAgain.add(path);
	if (analysedAgain.size > 0 && !stored.walkToo) throw new Error(`internal: ${analysedAgain.size} modules give the alive set their stored reach rows with no decoded unit to resolve them, outside the oracle`);
	const fExtract = flowStart();
	const rows = rowUnits(graph, programs, paths, entryPath, isTest, null, stored.rows, analysedAgain);
	flowStop("b.reachRows.extract", fExtract);
	if (!stored.walkToo) {
		for (let m = 0; m < rows.length; m += 1) if (!stored.rows.has(paths[m]) && (rowModules == null || rowModules.has(paths[m]))) recordUnitFacts("reach", paths[m], rows[m]);
	}
	const fSettle = flowStart();
	const settled = settleReachRows(rows, paths, entryPath);
	flowStop("b.reachRows.settle", fSettle);
	const fResolve = flowStart();
	indexRowKeys(graph.dispatchRegistry, programs, paths, stored);
	const alive = createAliveSet();
	alive.computed = true;
	for (const path of settled.modules) aliveSetAddModule(alive, path);
	for (const key of settled.syms) for (const sym of resolveKey(key, stored, "symbol")) aliveSetAddSym(alive, sym);
	for (const d of settled.demands) {
		const slot = d.cell < 0 ? `I:${d.key}` : `K:${d.key}`;
		const subject = resolveSubject(slot, [d.user, d.owner], stored);
		if (subject == null) continue;
		const op = (i: int32): Symbol | null => resolveOp(d.ops[i], stored);
		const kind = d.cell < 0 ? TypeInfoKind.Object : d.cell == 0 ? TypeInfoKind.RefArrayCell : d.cell == 2 ? TypeInfoKind.ArcCell : null;
		if (kind == null) throw new Error(`internal: reach rows settle the cell TypeInfo ${d.key} of kind ${d.cell}, which no cell kind spells`);
		const demand: CTypeInfoDemand = { kind, subject, key: d.key, owner: d.owner, cName: "", destroy: op(0), trace: op(1), baseKey: d.baseKey, custody: op(2), finalize: op(3), release: op(4), reach: op(5) };
		alive.typeInfos.push(demand);
		alive.typeInfoKeys.add(d.key);
	}
	for (const [key, users] of settled.foreignOps) {
		const sym = resolveOp(key, stored);
		if (sym != null) alive.foreignOps.set(sym, users);
	}
	for (const reach of settled.compileTimeReaches) alive.compileTimeReaches.push(reach);
	flowStop("b.alive.resolve", fResolve);
	stored.used = true;
	if (!stored.walkToo) {
		stored.keyOf = new HashMap<Symbol, string>();
		stored.declared = new HashSet<Symbol>();
	}
	_rowKeys = new HashMap<Symbol, string>();
	_rowTypes = new HashMap<string, Type>();
	_keySyms = new HashMap<string, Symbol[]>();
	_keyTypes = new HashMap<string, Type>();
	_aliveSet = createAliveSet();
	return alive;
}

function symNames(syms: Symbol[]): string {
	return syms.slice(0, 5).map((sym: Symbol): string => `${sym.name}@${sym.modulePath}`).join(", ");
}

function opText(op: Symbol | null): string {
	return op == null ? "-" : `${op.name}@${op.modulePath}`;
}

function demandText(d: CTypeInfoDemand): string {
	return `${d.kind as number} ${d.key} ${d.owner} ${d.baseKey} ${opText(d.destroy)} ${opText(d.trace)} ${opText(d.custody)} ${opText(d.finalize)} ${opText(d.release)} ${opText(d.reach)}`;
}

function sameAlive(rows: AliveSet, walked: AliveSet, stored: StoredReach, dispatchRegistry: DispatchRegistry): void {
	const problems: string[] = [];
	const onlyWalk: Symbol[] = [];
	const walkedKeys = new HashSet<string>();
	for (const sym of walked._syms) {
		if (onlyMarksItsModule(dispatchRegistry, sym)) continue;
		if (!rows._syms.has(sym)) onlyWalk.push(sym);
		else walkedKeys.add(stored.keyOf.get(sym)!);
	}
	const declaredExtra: Symbol[] = [];
	const deadKey: Symbol[] = [];
	for (const sym of rows._syms) {
		if (walked._syms.has(sym)) continue;
		if (stored.declared.has(sym)) declaredExtra.push(sym);
		else if (!walkedKeys.has(stored.keyOf.get(sym)!)) deadKey.push(sym);
	}
	if (onlyWalk.length > 0) problems.push(`${onlyWalk.length} symbols alive by the walk only (${symNames(onlyWalk)})`);
	if (declaredExtra.length > 0) problems.push(`${declaredExtra.length} declared symbols alive by the rows only (${symNames(declaredExtra)})`);
	if (deadKey.length > 0) problems.push(`${deadKey.length} symbols alive by the rows only under a key no symbol the walk keeps has (${symNames(deadKey)})`);
	const modulesRows: string[] = [];
	const modulesWalk: string[] = [];
	for (const path of rows._modules) if (!walked._modules.has(path)) modulesRows.push(path);
	for (const path of walked._modules) if (!rows._modules.has(path)) modulesWalk.push(path);
	if (modulesRows.length + modulesWalk.length > 0) problems.push(`modules alive by the rows only [${modulesRows.slice(0, 5).join(", ")}], by the walk only [${modulesWalk.slice(0, 5).join(", ")}]`);
	if (rows.typeInfos.length != walked.typeInfos.length) problems.push(`${rows.typeInfos.length} TypeInfo demands by the rows, ${walked.typeInfos.length} by the walk`);
	else {
		for (let i = 0; i < rows.typeInfos.length; i += 1) {
			const a = demandText(rows.typeInfos[i]);
			const b = demandText(walked.typeInfos[i]);
			if (a != b) {
				problems.push(`TypeInfo demand ${i} is '${a}' by the rows, '${b}' by the walk`);
				break;
			}
		}
	}
	const foreignRows: string[] = [];
	const foreignWalk: string[] = [];
	for (const [sym, users] of rows.foreignOps) foreignRows.push(`${opText(sym)} ${users.join(",")}`);
	for (const [sym, users] of walked.foreignOps) foreignWalk.push(`${opText(sym)} ${users.join(",")}`);
	foreignRows.sort();
	foreignWalk.sort();
	if (foreignRows.join("\n") != foreignWalk.join("\n")) problems.push(`${foreignRows.length} generated hooks used from another module by the rows, ${foreignWalk.length} by the walk`);
	if (rows.compileTimeReaches.join("\n") != walked.compileTimeReaches.join("\n")) problems.push(`compile-time reaches '${rows.compileTimeReaches.join("|")}' by the rows, '${walked.compileTimeReaches.join("|")}' by the walk`);
	if (stored.unresolved > 0) problems.push(`${stored.unresolved} row keys resolve to nothing this build holds (${stored.unresolvedKeys.join("; ")})`);
	if (problems.length > 0) throw new Error(`internal: the alive set from the stored reach rows of ${stored.rows.size} modules differs from the walk of every tree: ${problems.join("; ")}`);
}

// ===== Public API =====

export function computeAliveSet(
	programs: Node[],
	paths: string[],
	entryPath: string,
	isTest: boolean,
	graph: ModuleGraph,
	exportRootModules: string[] = [],
	exportRootFunctions: Symbol[] = [],
	imageModules: string[] = [],
	rootModulesOnly: boolean = false,
	sourceDependenciesOnly: boolean = false,
	compileTimeModules: string[] = [],
	rowModules: HashSet<string> | null = null,
	stored: StoredReach | null = null,
	listKeyedSyms: boolean = false,
): AliveSet {
	_sourceDependenciesOnly = sourceDependenciesOnly;
	_compileTimeModules = new HashSet<string>();
	for (const path of compileTimeModules) _compileTimeModules.add(path);
	_reachedCompileTime = new HashSet<Symbol>();
	_walkStack = [];
	const rootFunctions = new HashSet<Symbol>();
	for (const sym of exportRootFunctions) {
		rootFunctions.add(sym);
		for (const overload of sym.overloads) rootFunctions.add(overload);
	}
	_rootFunctions = rootFunctions;
	let fromRows: AliveSet | null = null;
	if (stored != null && stored.rows.size > 0 && lowerRowsOn() && !sourceDependenciesOnly && !rootModulesOnly && exportRootModules.length == 0 && imageModules.length == 0) {
		declIndexBuild(programs, paths, stored.decls);
		fromRows = aliveFromRows(graph, programs, paths, entryPath, isTest, rowModules, stored);
		if (!stored.walkToo) {
			if (stored.unresolved > 0) throw new Error(`internal: ${stored.unresolved} keys of the stored reach rows resolve to nothing this build holds (${stored.unresolvedKeys.join("; ")})`);
			takeReachability();
			return fromRows;
		}
	}
	_aliveSet = createAliveSet();
	_aliveSet.computed = true;
	_imageModules = new HashSet<string>();
	for (const path of imageModules) {
		_imageModules.add(path);
		aliveSetAddModule(_aliveSet, path);
	}
	_visitedSet = new HashSet<string>();
	_visitedSyms = new HashSet<Symbol>();
	_markedUnions = new HashSet<Type>();
	_cellInfos = new HashMap<string, CTypeInfoDemand>();
	_cellDemanders = new HashMap<string, string[]>();
	const fIndex = flowStart();
	declIndexBuild(programs, paths);
	flowStop("alive.declIndex", fIndex);
	aliveSetAddModule(_aliveSet, entryPath);
	for (const path of imageModules) aliveSetAddModule(_aliveSet, path);
	const globalDestroys: GlobalDestroysBlock[] = [];
	const initModules = new HashSet<string>();

	const fRoots = flowStart();
	// For each module, find roots and mark them alive
	for (let m = 0; m < programs.length; m += 1) {
		const modulePath = paths[m];
		const program = programs[m];
		if (program == null) continue;
		if (rootModulesOnly && modulePath != entryPath && !exportRootModules.includes(modulePath)) {
			continue;
		}
		const d = program.data as ProgramData;

		const completeClasses = new HashSet<Symbol>();
		for (const stmt of d.programStmts) {
			if (stmt == null) continue;

			// Unwrap DecoratedDecl (module-level @passC/@passL/... wrap the next
			// decl) so the kind roots below see the real decl.
			let bare = stmt;
			if (bare.kind == NodeKind.DecoratedDecl) {
				const ddw = bare.data as DecoratedDeclData;
				if (ddw.decoratedNode != null) bare = ddw.decoratedNode;
			}


			if (bare.kind == NodeKind.FunctionDecl) {
				if (bare.resolvedSym != null && rootFunctions.has(bare.resolvedSym)) {
					if (!hasFlag(bare.resolvedSym, SymbolFlag.CompileTime)) markSymAndWalk(graph.dispatchRegistry, bare.resolvedSym, modulePath);
					continue;
				}
			}

			// Root 3: TestDecl nodes — in test mode (all modules) or entry module (build mode).
			// Entry module test blocks are wrapped in main() by codegen, so they're always roots.
			if (bare.kind == NodeKind.TestDecl && (isTest || modulePath == entryPath)) {
				walkBody(graph.dispatchRegistry, bare, modulePath);
				continue;
			}

			// Root 4: Top-level statements (side-effecting init code in Init000).
			// Unwrap ExportDecl — `export const argv = buildArgv()` is an ExportDecl
			// wrapping a VariableDecl. The inner VariableDecl is side-effecting (init code).
			let initStmt = bare;
			if (bare.kind == NodeKind.ExportDecl) {
				const ed = bare.data as ExportDeclData;
				if (ed.exportedDecl != null) initStmt = ed.exportedDecl;
			}
			if (bare.kind == NodeKind.BlockStmt && bare.flags.has(NodeFlag.GlobalDestroys)) {
				globalDestroys.push({ modulePath, block: bare, walked: false });
				continue;
			}
			if (isTopLevelStatement(initStmt)) {
				walkBody(graph.dispatchRegistry, bare, modulePath);
				if (!isBuiltinDirectiveStmt(initStmt)) initModules.add(modulePath);
				continue;
			}

			if (exportsCSymbol(bare)) {
				markRootDecl(graph.dispatchRegistry, topDecl(bare)!, modulePath);
				continue;
			}

			if ((modulePath == entryPath || exportRootModules.includes(modulePath)) && isExportedDecl(bare)) {
				const decl = topDecl(bare);
				if (decl != null && decl.resolvedSym != null && hasFlag(decl.resolvedSym, SymbolFlag.CompileTime)) continue;
				if (decl != null) {
					markRootDecl(graph.dispatchRegistry, decl, modulePath);
					if (modulePath != entryPath && !_imageModules.has(modulePath)) markCompleteClass(graph.dispatchRegistry, decl, modulePath, completeClasses);
				} else {
					const name = getDeclName(bare);
					if (name != "") walkNamedDecls(graph.dispatchRegistry, modulePath, name);
				}
			}
		}
		if (completeClasses.size > 0) markCompleteStatics(graph.dispatchRegistry, program, modulePath, completeClasses);
	}

	flowStop("alive.roots", fRoots);
	const fImported = flowStart();
	markImportedInitModulesAlive(graph, entryPath, initModules);
	markImportedModulesAlive(graph);
	while (markAliveGlobalDestroys(graph.dispatchRegistry, globalDestroys)) markImportedModulesAlive(graph);
	flowStop("alive.imported", fImported);
	const fReach = flowStart();
	if (_immortalizes || _imageModules.size > 0) markReachWalks(graph.dispatchRegistry);
	flowStop("alive.reachWalks", fReach);
	if (lowerRowsOn() && !_sourceDependenciesOnly && !rootModulesOnly && exportRootModules.length == 0 && imageModules.length == 0) {
		checkReachRows(graph, programs, paths, entryPath, isTest, lowerOracleOn() ? null : rowModules);
	}
	if (fromRows != null) sameAlive(fromRows, _aliveSet, stored!, graph.dispatchRegistry);
	if (listKeyedSyms) {
		const fKeyed = flowStart();
		const keyed: Symbol[] = [];
		for (const sym of _aliveSet._syms) if (!onlyMarksItsModule(graph.dispatchRegistry, sym)) keyed.push(sym);
		_aliveSet.keyedSyms = keyed;
		flowStop("b.alive.keyed", fKeyed);
	}
	const walked = takeReachability();
	return fromRows ?? walked;
}

interface GlobalDestroysBlock {
	modulePath: string;
	block: Node;
	walked: boolean;
}

// A module's global destroys are no root: they run only in a module that is alive for another
// reason, so a module holding nothing but globals stays dead.
function markAliveGlobalDestroys(dispatchRegistry: DispatchRegistry, pending: GlobalDestroysBlock[]): boolean {
	let walked = false;
	for (const entry of pending) {
		if (entry.walked || !aliveSetHasModule(_aliveSet, entry.modulePath)) continue;
		entry.walked = true;
		walkBody(dispatchRegistry, entry.block, entry.modulePath);
		walked = true;
	}
	return walked;
}

function markReachWalks(dispatchRegistry: DispatchRegistry): void {
	for (let i = 0; i < _aliveSet.typeInfos.length; i += 1) {
		const demand = _aliveSet.typeInfos[i];
		const reach = demand.kind == TypeInfoKind.Object ? getOpByKey(demand.subject, AttachedOp.AttachedReach)
			: demand.kind == TypeInfoKind.RefArrayCell && demand.subject.typeReturn != null ? refArrayCellOp(demand.subject.typeReturn, AttachedOp.AttachedReach)
			: null;
		if (reach == null) continue;
		demand.reach = reach;
		if (demand.kind == TypeInfoKind.Object) {
			markReferenced(dispatchRegistry, reach, demand.owner != "" ? demand.owner : reach.modulePath);
			continue;
		}
		for (const demander of _cellDemanders.get(demand.key) ?? []) markReferenced(dispatchRegistry, reach, demander);
	}
}

function takeReachability(): AliveSet {
	const result = _aliveSet;
	_immortalizes = false;
	_aliveSet = createAliveSet();
	_singleModule = "";
	_imageModules = new HashSet<string>();
	_sourceDependenciesOnly = false;
	_visitedSet = new HashSet<string>();
	_visitedSyms = new HashSet<Symbol>();
	_markedUnions = new HashSet<Type>();
	_cellInfos = new HashMap<string, CTypeInfoDemand>();
	_cellDemanders = new HashMap<string, string[]>();
	_declHead = new HashMap<string, int32>();
	_declNodes = [];
	_declSyms = [];
	_declNext = [];
	_declPaths = [];
	_declWalked = [];
	_declStmt = [];
	_symDeclHead = new HashMap<Symbol, int32>();
	_symDeclNext = [];
	_instDeclHead = new HashMap<Symbol, int32>();
	_instDeclNext = [];
	return result;
}

export function collectModuleTypeInfoDemands(dispatchRegistry: DispatchRegistry, program: Node, modulePath: string): AliveSet {
	_sourceDependenciesOnly = false;
	_aliveSet = createAliveSet();
	_visitedSet = new HashSet<string>();
	_visitedSyms = new HashSet<Symbol>();
	_markedUnions = new HashSet<Type>();
	_cellInfos = new HashMap<string, CTypeInfoDemand>();
	_cellDemanders = new HashMap<string, string[]>();
	_singleModule = modulePath;
	declIndexBuild([program], [modulePath]);
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = topDecl(stmt);
		if (decl != null && decl.nodeType != null && hasGenericParams(decl.nodeType)) continue;
		walkBody(dispatchRegistry, stmt, modulePath);
	}
	const walked = takeReachability();
	const demands = createAliveSet();
	demands.typeInfos = walked.typeInfos;
	demands.typeInfoKeys = walked.typeInfoKeys;
	return demands;
}

// Check if a statement is a side-effecting top-level statement (not a declaration)
function isTopLevelStatement(node: Node): boolean {
	return match (node.kind) {
		NodeKind.ExprStmt | NodeKind.IfStmt | NodeKind.WhileStmt | NodeKind.DoWhileStmt | NodeKind.ForStmt
			| NodeKind.ForOfStmt | NodeKind.ForInStmt | NodeKind.SwitchStmt | NodeKind.MatchStmt | NodeKind.TryCatchStmt
			| NodeKind.ThrowStmt | NodeKind.BlockStmt | NodeKind.AssertStmt | NodeKind.DeferStmt => true,
		NodeKind.VariableDecl => varDeclNeedsRuntimeInit(node),
		_ => false,
	};
}

function isBuiltinDirectiveStmt(node: Node): boolean {
	if (node.kind != NodeKind.ExprStmt) return false;
	const expr = (node.data as ExprStmtData).expr;
	return expr.kind == NodeKind.MacroInvocation && isBuiltinDirective((expr.data as MacroInvocationData).macroName);
}

function varDeclNeedsRuntimeInit(node: Node): boolean {
	const d = node.data as VariableDeclData;
	if (d.initializer == null) return false;
	const k = d.initializer.kind;
	if (k == NodeKind.NumberLiteral) return false;
	if (k == NodeKind.BooleanLiteral) return false;
	if (k == NodeKind.StringLiteral) {
		return !(node.nodeType != null && node.nodeType.kind == TypeKind.String);
	}
	if (k == NodeKind.NullLiteral) return false;
	if (k == NodeKind.ObjectLiteral) return !isBakeableAggregateConst(node);
	if (k == NodeKind.ArrayLiteral || k == NodeKind.CallExpr) return !isBakeableAggregateConst(node);
	return true;
}

// Empty array, or a non-empty one whose leaves are literals: its payload is
// static data carrying the literal flag, so growth copies it and destroy never
// frees it (msArrayPrepareAdd, msArrayPayloadFree). nativeLower wraps top-level
// array initializers in msBoxRefArray(lit), and a string[] literal in
// msStringArrayFromArr(count, ...), before computeAliveSet runs.
export function bakedArrayCarrier(init: Readonly<Node>): Readonly<Node> | null {
	if (init.kind == NodeKind.ArrayLiteral) return init;
	if (init.kind != NodeKind.CallExpr || init.resolvedSym == null) return null;
	const cd = init.data as CallExprData;
	if (init.resolvedSym.builtinKind == BuiltinKind.BoxRefArray) {
		return cd.arguments.length == 1 ? bakedArrayCarrier(cd.arguments[0]) : null;
	}
	return init.resolvedSym.builtinKind == BuiltinKind.StringArrayFromArr && cd.arguments.length >= 1 ? init : null;
}

export function bakedArrayCount(carrier: Readonly<Node>): int32 {
	if (carrier.kind == NodeKind.ArrayLiteral) return (carrier.data as ArrayLiteralData).elements.length;
	return (carrier.data as CallExprData).arguments.length - 1;
}

export function bakedArrayAt(carrier: Readonly<Node>, i: int32): Readonly<Node> {
	if (carrier.kind == NodeKind.ArrayLiteral) return (carrier.data as ArrayLiteralData).elements[i];
	return (carrier.data as CallExprData).arguments[i + 1];
}

export function bakedLeaf(e: Readonly<Node>): Readonly<Node> {
	return e.kind == NodeKind.HiddenStdConv ? (e.data as HiddenStdConvData).convExpr : e;
}

function bakeableLeaf(e: Readonly<Node>, elemT: Readonly<Type>): boolean {
	const leaf = bakedLeaf(e);
	if (elemT.kind == TypeKind.String) return e.kind == NodeKind.StringLiteral;
	if (elemT.kind == TypeKind.Boolean) return leaf.kind == NodeKind.BooleanLiteral;
	if (isIntegerType(elemT) || isFloatType(elemT) || elemT.kind == TypeKind.Number) return leaf.kind == NodeKind.NumberLiteral;
	if (elemT.kind == TypeKind.SizedArray || elemT.kind == TypeKind.Struct) {
		return readonlyDataTypeShape(elemT, 1) && readonlyDataInitializer(leaf, 1);
	}
	return false;
}

function bakeableLiteralArray(node: Readonly<Node>, init: Readonly<Node>): boolean {
	return bakeableArrayOf(node.nodeType, init);
}

export function bakedRefArrayType(t: Readonly<Type | null>): Readonly<Type> | null {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array ? t.typeReturn : null;
}

function bakeableArrayOf(t: Readonly<Type | null>, init: Readonly<Node>): boolean {
	const arrT = bakedRefArrayType(t);
	if (arrT == null) return false;
	const elemT = arrT.typeReturn;
	const carrier = bakedArrayCarrier(init);
	if (elemT == null || carrier == null) return false;
	for (let i: int32 = 0; i < bakedArrayCount(carrier); i += 1) {
		if (!bakeableLeaf(bakedArrayAt(carrier, i), elemT)) return false;
	}
	return true;
}

export function isClosureThunkConv(node: Readonly<Node>): boolean {
	if (node.kind != NodeKind.HiddenStdConv) return false;
	const cv = node.data as HiddenStdConvData;
	return cv.convType.kind == TypeKind.Function && cv.convType.callConv == CallingConvention.CcClosure
		&& cv.convExpr.nodeType != null && cv.convExpr.nodeType.kind == TypeKind.Function
		&& cv.convExpr.nodeType.callConv != CallingConvention.CcClosure;
}

export function isBakeableAggregateConst(node: Readonly<Node>): boolean {
	const d = node.data as VariableDeclData;
	if (d.declKind != DeclKind.Const) return false;
	if (d.initializer == null) return false;
	const init = d.initializer;
	if (init.kind == NodeKind.ArrayLiteral || init.kind == NodeKind.CallExpr) {
		return bakeableLiteralArray(node, init);
	}
	if (init.kind == NodeKind.HiddenStdConv) {
		const cv = init.data as HiddenStdConvData;
		if (!isMaybeType(cv.convType)) return false;
		return match (cv.convExpr.kind) {
			NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral => true,
			NodeKind.HiddenStdConv => isClosureThunkConv(cv.convExpr),
			_ => false,
		};
	}
	if (init.kind != NodeKind.ObjectLiteral) return false;
	if (init.flags.has(NodeFlag.Closure)) return false;
	const od = init.data as ObjectLiteralData;
	if (od.properties.length == 0) return false;
	const owner = peelToStructOrUnion(node.nodeType);
	const readonly = isReadonlyBinding(node);
	for (let i = 0; i < od.properties.length; i += 1) {
		const prop = od.properties[i];
		if (prop == null) return false;
		if (owner != null && owner.kind == TypeKind.Struct && storesNothing(owner, fieldTypeView(owner, od.keys[i]))) {
			if (prop.kind != NodeKind.BooleanLiteral) return false;
			continue;
		}
		if (!bakeableField(prop, owner != null && owner.kind == TypeKind.Struct ? fieldTypeView(owner, od.keys[i]) : null, readonly)) return false;
	}
	return true;
}

export function bakedFieldIsData(prop: Readonly<Node>, fieldT: Readonly<Type | null>): boolean {
	return !prop.flags.has(NodeFlag.Closure) && (prop.kind == NodeKind.ObjectLiteral || prop.kind == NodeKind.ArrayLiteral)
		&& readonlyDataTypeShape(fieldT, 1, true) && readonlyDataInitializer(prop, 1, true);
}

export function isReadonlyBinding(decl: Readonly<Node>): boolean {
	const t = decl.nodeType;
	return isReadonlyView(t) || (t != null && isReadonlyView(t.typeReturn));
}

function bakeableField(prop: Readonly<Node>, fieldT: Readonly<Type | null>, readonly: boolean): boolean {
	return match (prop.kind) {
		NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral => true,
		NodeKind.ObjectLiteral => prop.flags.has(NodeFlag.Closure) ? closureWithoutEnv(prop) : bakedFieldIsData(prop, fieldT),
		NodeKind.ArrayLiteral | NodeKind.CallExpr => bakedFieldIsData(prop, fieldT) || (readonly && bakeableArrayOf(fieldT, prop)),
		_ => false,
	};
}

function closureWithoutEnv(pair: Readonly<Node>): boolean {
	const pd = pair.data as ObjectLiteralData;
	const env = pd.keys.indexOf("env");
	const fn = pd.keys.indexOf("fn");
	if (env < 0 || fn < 0 || pd.properties[env].kind != NodeKind.NullLiteral) return false;
	const routine = pd.properties[fn].resolvedSym;
	return pd.properties[fn].kind == NodeKind.Identifier && routine != null
		&& (routine.symbolKind == SymbolKind.Function || routine.symbolKind == SymbolKind.Method);
}

export function bakesIntoStaticCell(node: Readonly<Node>): boolean {
	const t = node.nodeType;
	if (t == null || t.kind != TypeKind.Ref || !isBakeableAggregateConst(node)) return false;
	const k = (node.data as VariableDeclData).initializer.kind;
	return k == NodeKind.ObjectLiteral || k == NodeKind.ArrayLiteral || k == NodeKind.CallExpr;
}

function isExportedDecl(node: Node): boolean {
	if (node.kind == NodeKind.ExportDecl) return true;
	// DecoratedDecl wrapping an ExportDecl
	if (node.kind == NodeKind.DecoratedDecl) {
		const d = node.data as DecoratedDeclData;
		return isExportedDecl(d.decoratedNode);
	}
	return false;
}

function exportsCSymbol(node: Node): boolean {
	let decl = node;
	if (decl.kind == NodeKind.ExportDecl) {
		const ed = decl.data as ExportDeclData;
		if (ed.exportedDecl == null) return false;
		decl = ed.exportedDecl;
	}
	if (decl.kind != NodeKind.FunctionDecl) return false;
	const sym = decl.resolvedSym;
	return sym != null && sym.exportName != "" && !hasFlag(sym, SymbolFlag.ClassInit);
}

// getDeclName imported from collectPass (single canonical copy)

// ===== Tests =====

test "endsWith helper" {
	assert "foo/bar.ms".endsWith("bar.ms");
	assert "foo/bar.ms".endsWith("foo/bar.ms");
	assert !"foo/bar.ms".endsWith("baz.ms");
}

test "empty programs produce empty alive set" {
	const aliveSet = computeAliveSet([], [], "/entry.ms", false, createModuleGraph());
	assert aliveSet.computed;
	assert aliveSet.typeInfos.length == 0;
}

test "a computed alive set that marked no name still drops a module nothing reaches" {
	const aliveSet = computeAliveSet([], [], "/entry.ms", false, createModuleGraph());
	assert aliveSet.computed;
	assert aliveSetHasModule(aliveSet, "/entry.ms");
	assert !aliveSetHasModule(aliveSet, "/other.ms");
}

test "an alive set nobody computed keeps every module" {
	assert aliveSetHasModule(createAliveSet(), "/other.ms");
}

test "a computed alive set keeps the side-effect imports of the entry and their chain" {
	const graph = importGraph([["/entry.ms", "/direct.ms"], ["/entry.ms", "/chain.ms"], ["/chain.ms", "/chained.ms"]]);
	const aliveSet = computeAliveSet([], [], "/entry.ms", false, graph);
	assert aliveSetHasModule(aliveSet, "/direct.ms");
	assert aliveSetHasModule(aliveSet, "/chained.ms");
	assert !aliveSetHasModule(aliveSet, "/other.ms");
}

import { parseSource } from "../parser/statements/validation";
import "../parser/statements/core";
import { createStruct, createRef, createUnion, nullType, stringType } from "./types";
import { liftedOp, resetHookSyms, objectTypeInfoKey } from "../codegen/c/types";
import { makeSymbol, setFlag } from "./symbol";

function allocationOf(source: string): Node {
	const parsed = parseSource(source, createDefineTable());
	if (!parsed.ok) throw new Error(parsed.error);
	return parsed.value;
}

function declaredClass(name: string, modulePath: string, fields: string[], base: Type | null): Type {
	const body = createStruct(name, fields, [stringType()], true);
	body.sym = makeSymbol(name, SymbolKind.Interface, body, false);
	body.sym.modulePath = modulePath;
	if (base != null) body.typeExtra = createRef(base);
	return body;
}

test "nullable reference allocation demands its concrete TypeInfo from the declaring module" {
	const program = allocationOf("let value = { label: \"held\" };");
	const allocation = ((program.data as ProgramData).programStmts[0].data as VariableDeclData).initializer;
	const body = declaredClass("Holder", "owner.ms", ["label"], null);
	allocation.nodeType = createUnion([createRef(body), nullType()]);
	const alive = computeAliveSet([program], ["user.ms"], "user.ms", false, createModuleGraph());
	assert alive.typeInfos.length == 1;
	assert alive.typeInfos[0].key == objectTypeInfoKey(body);
	assert alive.typeInfos[0].owner == "owner.ms";
}

test "an allocation demands its base class TypeInfo and names it" {
	const program = allocationOf("let value = { label: \"held\" };");
	const allocation = ((program.data as ProgramData).programStmts[0].data as VariableDeclData).initializer;
	const parent = declaredClass("Parent", "parent.ms", ["label"], null);
	const child = declaredClass("Child", "child.ms", ["label"], parent);
	allocation.nodeType = createRef(child);
	const alive = computeAliveSet([program], ["user.ms"], "user.ms", false, createModuleGraph());
	assert alive.typeInfos.length == 2;
	let childInfo: CTypeInfoDemand | null = null;
	for (const info of alive.typeInfos) {
		if (info.owner == "child.ms") childInfo = info;
	}
	assert childInfo != null;
	assert childInfo!.baseKey == objectTypeInfoKey(parent);
}

test "a lifted environment's TypeInfo has one key and is owned by its declaring module" {
	const program = allocationOf("let value = { label: \"held\" };");
	const allocation = ((program.data as ProgramData).programStmts[0].data as VariableDeclData).initializer;
	const env = declaredClass("$Env_run_shared", "owner.ms", ["label"], null);
	allocation.nodeType = createRef(env);
	const alive = computeAliveSet([program], ["user.ms"], "user.ms", false, createModuleGraph());
	assert alive.typeInfos.length == 1;
	assert alive.typeInfos[0].owner == "owner.ms";
	assert alive.typeInfos[0].key == objectTypeInfoKey(env);
}

function bindIdentifiers(node: Node, name: string, sym: Symbol): void {
	if (node.kind == NodeKind.Identifier && (node.data as IdentifierData).name == name) node.resolvedSym = sym;
	forEachChild(node, (child: Node): void => {
		bindIdentifiers(child, name, sym);
	});
}

test "a generated op is alive through the symbol that references it" {
	const parsed = parseSource("hookDestroy(); function hookDestroy(): void {} function deadDestroy(): void {}", createDefineTable());
	assert parsed.ok;
	if (!parsed.ok) return;
	resetHookSyms();
	const liveBody = createStruct("HookLive", ["v"], [stringType()], true);
	liveBody.sym = makeSymbol("HookLive", SymbolKind.Interface, liveBody, false);
	const deadBody = createStruct("HookDead", ["v"], [stringType()], true);
	deadBody.sym = makeSymbol("HookDead", SymbolKind.Interface, deadBody, false);
	const live = liftedOp(liveBody, AttachedOp.AttachedDestructor, "hookDestroy", null);
	const dead = liftedOp(deadBody, AttachedOp.AttachedDestructor, "deadDestroy", null);
	const stmts = (parsed.value.data as ProgramData).programStmts;
	stmts[1].resolvedSym = live;
	stmts[2].resolvedSym = dead;
	bindIdentifiers(stmts[0], "hookDestroy", live);
	const alive = computeAliveSet([parsed.value], ["owner.ms"], "owner.ms", false, createModuleGraph());
	assert aliveSetHasSym(alive, live);
	assert !aliveSetHasSym(alive, dead);
}

test "a function named main is alive only through a reference" {
	const parsed = parseSource("function main(): void {} function used(): void {} used();", createDefineTable());
	assert parsed.ok;
	if (!parsed.ok) return;
	const stmts = (parsed.value.data as ProgramData).programStmts;
	const main = makeSymbol("main", SymbolKind.Function, null, false);
	const used = makeSymbol("used", SymbolKind.Function, null, false);
	stmts[0].resolvedSym = main;
	stmts[1].resolvedSym = used;
	bindIdentifiers(stmts[2], "used", used);
	const alive = computeAliveSet([parsed.value], ["entry.ms"], "entry.ms", false, createModuleGraph());
	assert aliveSetHasSym(alive, used);
	assert !aliveSetHasSym(alive, main);
}

function generatedHookProgram(source: string, hookName: string): Node | null {
	const parsed = parseSource(source, createDefineTable());
	if (!parsed.ok) return null;
	const hook = makeSymbol(hookName, SymbolKind.Function, null, false);
	setFlag(hook, SymbolFlag.GeneratedOp);
	for (const stmt of (parsed.value.data as ProgramData).programStmts) {
		if (stmt.kind == NodeKind.FunctionDecl) stmt.resolvedSym = hook;
		else ((stmt.data as ExprStmtData).expr.data as CallExprData).callee.resolvedSym = hook;
	}
	return parsed.value;
}

test "a frame hook nothing calls stays dead" {
	const program = generatedHookProgram("function $Env_deadSharedDestroy(): void {}", "$Env_deadSharedDestroy");
	assert program != null;
	if (program == null) return;
	const alive = computeAliveSet([program], ["owner.ms"], "owner.ms", false, createModuleGraph());
	assert !functionDeclIsAlive(alive, "owner.ms", (program.data as ProgramData).programStmts[0]);
}

test "a frame hook a live statement calls stays alive" {
	const program = generatedHookProgram("function $Env_liveSharedDestroy(): void {}\n$Env_liveSharedDestroy();", "$Env_liveSharedDestroy");
	assert program != null;
	if (program == null) return;
	const alive = computeAliveSet([program], ["owner.ms"], "owner.ms", false, createModuleGraph());
	assert functionDeclIsAlive(alive, "owner.ms", (program.data as ProgramData).programStmts[0]);
}

test "restricted roots exclude unrelated init but keep complete-module init" {
	const program = generatedHookProgram(
		"function $Env_otherDestroy(): void {}\n$Env_otherDestroy();",
		"$Env_otherDestroy",
	);
	assert program != null;
	if (program == null) return;
	const graph = createModuleGraph();
	const restricted = computeAliveSet([program], ["other.ms"], "engine.ms", false,
		graph, [], [], [], true);
	assert !aliveSetHasModule(restricted, "other.ms");
	const complete = computeAliveSet([program], ["other.ms"], "engine.ms", false,
		graph, ["other.ms"], [], [], true);
	assert functionDeclIsAlive(complete, "other.ms", (program.data as ProgramData).programStmts[0]);
	const ordinary = computeAliveSet([program], ["other.ms"], "engine.ms", false, graph);
	assert functionDeclIsAlive(ordinary, "other.ms", (program.data as ProgramData).programStmts[0]);
}

test "source dependencies keep callees without demanding unlifted runtime ops" {
	const parsed = parseSource("box(values);", createDefineTable());
	assert parsed.ok;
	if (!parsed.ok) return;
	const stmt = (parsed.value.data as ProgramData).programStmts[0];
	const call = (stmt.data as ExprStmtData).expr.data as CallExprData;
	const callee = makeSymbol("box", SymbolKind.Function, null, false);
	callee.modulePath = "native.ms";
	callee.builtinKind = BuiltinKind.BoxRefArray;
	call.callee.resolvedSym = callee;
	const element = createStruct("SourceDependencyElement", ["label"], [stringType()], true);
	element.sym = makeSymbol("SourceDependencyElement", SymbolKind.Interface, element, false);
	call.arguments[0].nodeType = createArray(element);
	const graph = createModuleGraph();
	const source = computeAliveSet([parsed.value], ["engine.ms"], "engine.ms", false,
		graph, [], [], [], true, true);
	assert aliveSetHasModule(source, "native.ms");
	assert source.typeInfos.length == 0;
	let refused = false;
	try {
		computeAliveSet([parsed.value], ["engine.ms"], "engine.ms", false, graph);
	} catch (e) {
		refused = e.message.contains("before its destroy op was lifted");
	}
	assert refused;
}

function importGraph(edges: string[][]): ModuleGraph {
	const graph = createModuleGraph();
	for (const e of edges) {
		let mod = findModule(graph, e[0]);
		if (mod == null) {
			mod = createModule(e[0]);
			addModule(graph, mod);
		}
		if (e.length == 2) mod.imports.push(createImportEntry([], [], e[1], e[1]));
		if (e.length == 4) mod.imports.push(createImportEntry([e[1]], [e[2]], e[3], e[3]));
	}
	return graph;
}

function moduleAlive(graph: ModuleGraph, modulePath: string): boolean {
	const impl = allocationOf("function add(): void {}");
	const add = (impl.data as ProgramData).programStmts[0];
	add.resolvedSym = makeSymbol("add", SymbolKind.Function, null, false);
	_aliveSet = createAliveSet();
	_aliveSet.computed = true;
	declIndexBuild([impl], ["/impl.ms"]);
	aliveSetAddModule(_aliveSet, "/main.ms");
	aliveSetAddModule(_aliveSet, "/impl.ms");
	aliveSetAddSym(_aliveSet, add.resolvedSym);
	markImportedModulesAlive(graph);
	const alive = aliveSetHasModule(_aliveSet, modulePath);
	_aliveSet = createAliveSet();
	declIndexBuild([], []);
	return alive;
}

test "named re-export on the path to an alive symbol keeps its module alive" {
	const graph = importGraph([["/main.ms", "add", "add", "/hub.ms"], ["/hub.ms", "add", "add", "/impl.ms"], ["/impl.ms"]]);
	assert moduleAlive(graph, "/hub.ms");
}

test "aliased re-export resolves the source name" {
	const graph = importGraph([["/main.ms", "plus", "plus", "/hub.ms"], ["/hub.ms", "add", "plus", "/impl.ms"], ["/impl.ms"]]);
	assert moduleAlive(graph, "/hub.ms");
}

test "star re-export on the path to an alive symbol keeps its module alive" {
	const graph = importGraph([["/main.ms", "add", "add", "/hub.ms"], ["/hub.ms", "*", "*", "/impl.ms"], ["/impl.ms"]]);
	assert moduleAlive(graph, "/hub.ms");
}

test "every module of a re-export chain stays alive" {
	const graph = importGraph([["/main.ms", "add", "add", "/outer.ms"], ["/outer.ms", "add", "add", "/inner.ms"], ["/inner.ms", "*", "*", "/impl.ms"], ["/impl.ms"]]);
	assert moduleAlive(graph, "/outer.ms");
	assert moduleAlive(graph, "/inner.ms");
}

test "two hubs sharing one inner hub both stay alive" {
	const graph = importGraph([["/main.ms", "add", "add", "/hubA.ms"], ["/main.ms", "add", "add2", "/hubB.ms"],
		["/hubA.ms", "add", "add", "/inner.ms"], ["/hubB.ms", "add", "add", "/inner.ms"], ["/inner.ms", "add", "add", "/impl.ms"], ["/impl.ms"]]);
	assert moduleAlive(graph, "/hubA.ms");
	assert moduleAlive(graph, "/hubB.ms");
}

test "namespace import of a re-export module keeps it alive" {
	const graph = importGraph([["/main.ms", "*", "lib", "/hub.ms"], ["/hub.ms", "add", "add", "/impl.ms"], ["/impl.ms"]]);
	assert moduleAlive(graph, "/hub.ms");
}

test "module imported for a dead name stays dead" {
	const graph = importGraph([["/main.ms", "unused", "unused", "/hub.ms"], ["/hub.ms", "add", "add", "/impl.ms"], ["/impl.ms"]]);
	assert !moduleAlive(graph, "/hub.ms");
}

test "re-export cycle terminates" {
	const graph = importGraph([["/main.ms", "ghost", "ghost", "/a.ms"], ["/a.ms", "*", "*", "/b.ms"], ["/b.ms", "*", "*", "/a.ms"]]);
	assert !moduleAlive(graph, "/a.ms");
}

test "side-effect import from a live module keeps its target alive" {
	const graph = importGraph([["/main.ms", "/side.ms"], ["/side.ms"]]);
	assert moduleAlive(graph, "/side.ms");
}

test "side-effect imports keep every module of their chain alive" {
	const graph = importGraph([["/main.ms", "/mid.ms"], ["/mid.ms", "/side.ms"], ["/side.ms"]]);
	assert moduleAlive(graph, "/mid.ms");
	assert moduleAlive(graph, "/side.ms");
}

test "side-effect import from a dead module keeps nothing" {
	const graph = importGraph([
		["/main.ms", "unused", "unused", "/dead.ms"],
		["/dead.ms", "/side.ms"],
		["/side.ms"],
	]);
	assert !moduleAlive(graph, "/dead.ms");
	assert !moduleAlive(graph, "/side.ms");
}

test "side-effect import of a re-export hub keeps its target alive" {
	const graph = importGraph([
		["/main.ms", "add", "add", "/hub.ms"],
		["/hub.ms", "add", "add", "/impl.ms"],
		["/hub.ms", "/native.ms"],
		["/native.ms"],
		["/impl.ms"],
	]);
	assert moduleAlive(graph, "/native.ms");
}

test "side-effect import cycle terminates" {
	const graph = importGraph([["/main.ms", "/a.ms"], ["/a.ms", "/b.ms"], ["/b.ms", "/a.ms"]]);
	assert moduleAlive(graph, "/a.ms");
	assert moduleAlive(graph, "/b.ms");
}

function closureFieldConst(source: string, routineKind: SymbolKind): Node {
	const decl = (allocationOf(source).data as ProgramData).programStmts[0];
	decl.nodeType = createRef(createStruct("Cfg", ["name", "on"], [stringType(), stringType()], true));
	const pair = ((decl.data as VariableDeclData).initializer.data as ObjectLiteralData).properties[1];
	pair.flags = pair.flags.incl(NodeFlag.Closure);
	const fn = (pair.data as ObjectLiteralData).properties[0];
	fn.resolvedSym = makeSymbol((fn.data as IdentifierData).name, routineKind, stringType(), false);
	return decl;
}

test "a module constant bakes a closure field only when it names a routine and carries no environment" {
	assert bakesIntoStaticCell(closureFieldConst("const cfg = { name: \"a\", on: { fn: zero, env: null } };", SymbolKind.Function));
	assert !bakesIntoStaticCell(closureFieldConst("const cfg = { name: \"a\", on: { fn: zero, env: held } };", SymbolKind.Function));
	assert !bakesIntoStaticCell(closureFieldConst("const cfg = { name: \"a\", on: { fn: pick, env: null } };", SymbolKind.Variable));
}
