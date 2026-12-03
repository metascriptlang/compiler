// Raiser codegen — one chunk per module and the linker that builds a RaiserModule from them (docs/HCR.md keys).

import {
	Node, NodeKind, ProgramData, FunctionDeclData, ClassDeclData, MethodDeclData, ConstructorDeclData, VariableDeclData,
	Symbol, SymbolFlag, SymbolKind, Type, TypeKind, DeclKind,
} from "../../ast/node";
import { RaiserOpcode, RaiserInstruction, RaiserRegClass, raiserABC, raiserABx } from "../../raiser/bytecode";
import { RaiserValue, RaiserValueKind, RaiserClassType, createClassType, raiserInt, raiserNil, raiserConstString, constStringText } from "../../raiser/value";
import { RaiserFunction, RaiserModule, RaiserExport, createRaiserFunction, createRaiserModule } from "../../raiser/module";
import { RaiserCopyPlan } from "../../raiser/valueCopy";
import { DynamicModulePlan } from "../../module/graph";
import { stdModuleName } from "../../module/tiers";
import { ctorBodyPosition, isCtorSignature } from "../../checker/ctorRoutine";
import { CheckerError, Severity, DispatchRegistry, ExportedSymInfo, dispatchEntryFor, dispatchOverridesFor } from "../../checker/context";
import { mangleModuleName, buildModuleNameRoots, rootedModuleKey } from "../c/names";
import { hcrSignatureKey, hcrVariableKey, hcrLayoutKey } from "../../compiler/hcrAbi";
import { declaredTypeLayout } from "../../transform/native/hcrIndirect";
import { isLiteralAlias } from "../../transform/native/hcrLift";
import {
	RaiserFuncMap, RaiserGlobalMap, RaiserCompState, RaiserFunctionSource, RaiserChunkLinks, RaiserRoutineKind,
	CHUNK_IMPORT_BASE, createFuncMap, createCompState, setRaiserChunkLinks, captureFunctionSources, createCompiledFunction,
	takeRaiserCompileErrors, restoreRaiserCompileErrors, setRaiserModulePath, currentRaiserCallSite, compileInsideStd,
	stdCallRefusal, declaredSymbol, constructorKey, classSymOfType, raiserClassId,
	allocReg, allocBlock, allocBool, allocDyn, allocRef, emitInst, emitLoadConst, emitBranchIfFalsy, emitJumpPlaceholder,
	patchJumpTo, codeLen, emitTrap, emitReturnNothing,
} from "./context";
import {
	unwrapToFuncDecl, unwrapToClassDecl, paramSymbolsOf, runtimeParamSyms, planPackedRoutine, compileFuncBody,
	compileClassInit, compileClassConstructor, collectRaiserGlobals, hasTopLevelAwait, compileModuleBody,
	ACTOR_EXIT_STOP, ACTOR_RUNTIME_MODULE, RaiserModuleInput,
} from "./rgen";
import { emitsRoutine, classTargetKey, classTargetOperand } from "./expressions";
import { createLegacyEntry } from "./packedCalls";
import { regClassOf, zeroScalar } from "./valueCopy";
import { lentFirstLocation } from "./lentFirst";
import { isScalarClass } from "./context";
import { takeNativeDemands } from "./nativeBridge";
import {
	RaiserChunkRef, RaiserChunkImport, RaiserChunkExport, RaiserChunk, RaiserChunkGlobal, RaiserProgramRecord, RaiserChunkSet, RaiserChunkLink,
	LinkNode, linkChunks, resolveFunc, functionEdges, nodeName, chunkRefKey,
} from "../../raiser/chunk";



interface BuiltFunction {
	source: RaiserFunctionSource;
	copyKey: string;
	diagnostics: CheckerError[];   // what compiling it queued, reported only when the program reaches it
	stdCalls: RaiserStdCall[];
	nativeDemands: Symbol[];
	inStd: boolean;   // compiled as a std routine: a refusal in it is reported at the call that reached it
}

// What compiling a chunk function left for the compiler to report; a saved program carries none of it.
export interface RaiserFunctionNote {
	diagnostics: CheckerError[];
	stdCalls: RaiserStdCall[];
	nativeDemands: Symbol[];
	inStd: boolean;
}

export interface RaiserBuiltChunks {
	set: RaiserChunkSet;
	notes: RaiserFunctionNote[][];   // per chunk in set order, then the program chunk; per function
}

export interface RaiserStdCall {
	slot: int32;
	routine: Symbol;
	line: int32;
	column: int32;
}



enum ChunkDeclKind {
	Function,
	Method,
	Constructor,
	ClassInit,
}

interface ChunkDecl {
	kind: ChunkDeclKind;
	module: int32;
	sym: Symbol;
	fnName: string;
	paramSyms: Symbol[];
	body: Node;
	className: string;
	classBody: Node[];
	ctorBody: Node;
	routine: Symbol | null;
	classSym: Symbol | null;
	node: Node;
	symbol: string;
	key: string;
	copyKey: string;
}

interface ChunkDecls {
	modules: RaiserModuleInput[];
	moduleIds: string[];
	decls: ChunkDecl[];
	routines: HashMap<Symbol, int32>;
	ctors: HashMap<Symbol, int32>;
	inits: HashMap<Symbol, int32>;
	globals: HashMap<Symbol, int32>;        // a global some module owns → that module
	copyGlobals: HashMap<Symbol, int32>;    // a static of a carried declaration → that declaration
	copyStmts: HashSet<Node>;
	notes: RaiserFunctionNote[][];
	registry: DispatchRegistry;
}

function chunkModuleId(path: string): string {
	return rootedModuleKey(buildModuleNameRoots(), path);
}

function ownClassSym(classSym: Symbol): Symbol {
	const own = classSymOfType(classSym.symbolType);
	return own != null ? own : classSym;
}

function minted(sym: Symbol): boolean {
	return sym.symFlags.has(SymbolFlag.Anon) || sym.symFlags.has(SymbolFlag.GeneratedOp);
}

function routineCopyKey(sym: Symbol, symbol: string, key: string): string {
	if (sym.symFlags.has(SymbolFlag.GeneratedOp)) return `op/${symbol}/${key}`;
	if (sym.instantiatedFrom != null || minted(sym)) return `${chunkModuleId(sym.modulePath)}/${symbol}/${key}`;
	return "";
}

function sigKey(t: Type | null): string {
	if (t == null) return "";
	return reachesItself(t, []) ? cyclicKey(t, []) : hcrSignatureKey(t);
}

function variableKey(sym: Symbol): string {
	const t = sym.symbolType;
	if (t == null || !reachesItself(t, [])) return hcrVariableKey(sym);
	return `v:${sym.symFlags.has(SymbolFlag.ThreadLocal) ? "@threadLocal " : ""}${cyclicKey(t, [])}`;
}

function namedStop(t: Type): boolean {
	return (t.kind == TypeKind.Struct || t.kind == TypeKind.Enum) && t.typeName != "";
}

// A nameless object type reached again through an alias has no finite HCR spelling; such a type is keyed by its structure with back references.
function reachesItself(t: Type | null, path: Type[], acyclic: HashSet<Type> = new HashSet<Type>()): boolean {
	if (t == null || namedStop(t) || acyclic.has(t)) return false;
	if (path.includes(t)) return true;
	path.push(t);
	let found = reachesItself(t.typeReturn, path, acyclic);
	for (const child of t.typeChildren) if (!found) found = reachesItself(child, path, acyclic);
	path.pop();
	if (!found) acyclic.add(t);
	return found;
}

function cyclicKey(t: Type | null, path: Type[]): string {
	if (t == null) return "null";
	if (namedStop(t)) return hcrSignatureKey(t);
	const at = path.indexOf(t);
	if (at >= 0) return `rec${path.length - at}`;
	path.push(t);
	let key = `k${t.kind as int32}${t.typeName}(${t.typeNames.join(",")}:${cyclicKey(t.typeReturn, path)}`;
	for (const child of t.typeChildren) key += `,${cyclicKey(child, path)}`;
	path.pop();
	return key + ")";
}

function addDecl(table: ChunkDecls, decl: ChunkDecl, byKind: HashMap<Symbol, int32>, keys: HashMap<string, int32>): int32 {
	const at = table.decls.length as int32;
	const named = decl.copyKey != "" ? `copy ${decl.copyKey}` : `${table.moduleIds[decl.module]} ${decl.symbol} ${decl.key}`;
	const seen = keys.get(named);
	if (seen != null && table.decls[seen].sym != decl.sym) {
		if (decl.copyKey == "") throw new Error(`internal: two Raiser routines share the chunk key '${named}'`);
		byKind.set(decl.sym, seen);
		return seen;
	}
	keys.set(named, at);
	table.decls.push(decl);
	byKind.set(decl.sym, at);
	return at;
}

function collectDecls(modules: RaiserModuleInput[], registry: DispatchRegistry): ChunkDecls {
	const table: ChunkDecls = { modules, moduleIds: [], decls: [], routines: new HashMap<Symbol, int32>(), ctors: new HashMap<Symbol, int32>(), inits: new HashMap<Symbol, int32>(), globals: new HashMap<Symbol, int32>(), copyGlobals: new HashMap<Symbol, int32>(), copyStmts: new HashSet<Node>(), notes: [], registry };
	for (const m of modules) table.moduleIds.push(chunkModuleId(m.modulePath));
	const keys = new HashMap<string, int32>();
	const noNodes: Node[] = [];
	const noSyms: Symbol[] = [];
	const nullNode = null as unknown as Node;
	for (let mi: int32 = 0; mi < modules.length; mi += 1) {
		const pd = modules[mi].program.data as ProgramData;
		for (const stmt of pd.programStmts) {
			const fnNode = unwrapToFuncDecl(stmt);
			if (fnNode != null && emitsRoutine(fnNode, (fnNode.data as FunctionDeclData).fnFlags)) {
				const fd = fnNode.data as FunctionDeclData;
				const sym = declaredSymbol(fnNode, fd.fnName);
				if (table.routines.has(sym)) continue;
				const symbol = `${fd.fnName}#${sym.disamb}`;
				const key = sigKey(sym.symbolType);
				const copyKey = routineCopyKey(sym, symbol, key);
				if (copyKey != "") table.copyStmts.add(stmt);
				addDecl(table, { kind: ChunkDeclKind.Function, module: mi, sym, fnName: fd.fnName, paramSyms: runtimeParamSyms(fnNode, fd.fnName), body: fd.fnBody, className: "", classBody: noNodes, ctorBody: nullNode, routine: fnNode.resolvedSym, classSym: null, node: fnNode, symbol, key, copyKey }, table.routines, keys);
			}
		}
	}
	for (let mi: int32 = 0; mi < modules.length; mi += 1) {
		const pd = modules[mi].program.data as ProgramData;
		for (const stmt of pd.programStmts) {
			const classNode = unwrapToClassDecl(stmt);
			if (classNode == null) continue;
			const cd = classNode.data as ClassDeclData;
			const classSym = declaredSymbol(classNode, cd.className);
			if (classDeclAt(table, classNode) >= 0) continue;
			const own = ownClassSym(classSym);
			const instance = own.instantiatedFrom != null;
			const home = chunkModuleId(own.modulePath);
			if (instance) table.copyStmts.add(stmt);
			const memberCopy = (symbol: string, key: string): string => instance ? `${home}/${symbol}/${key}` : "";
			for (const member of cd.classBody) {
				if (member.kind != NodeKind.MethodDecl || !emitsRoutine(member, (member.data as MethodDeclData).methodFlags)) continue;
				const md = member.data as MethodDeclData;
				const methodKey = `${cd.className}_${md.methodName}`;
				const sym = declaredSymbol(member, methodKey);
				const symbol = `${methodKey}#${sym.disamb}`;
				const key = sigKey(sym.symbolType);
				addDecl(table, { kind: ChunkDeclKind.Method, module: mi, sym, fnName: methodKey, paramSyms: paramSymbolsOf(member, methodKey), body: md.methodBody, className: "", classBody: noNodes, ctorBody: nullNode, routine: null, classSym: null, node: classNode, symbol, key, copyKey: memberCopy(symbol, key) }, table.routines, keys);
			}
			const classKey = sigKey(classSym.symbolType);
			let ctors: int32 = 0;
			let signatures: int32 = 0;
			for (const member of cd.classBody) {
				if (member.kind != NodeKind.ConstructorDecl) continue;
				const body = declaredSymbol(member, `${cd.className} constructor`);
				const nth = isCtorSignature(member) ? ctors : signatures + ctorBodyPosition(body);
				const suffix = nth == 0 ? "" : `$${nth}`;
				ctors += 1;
				if (isCtorSignature(member)) signatures += 1;
				const sym = constructorKey(classSym, body);
				const ctd = member.data as ConstructorDeclData;
				const ctorSyms = paramSymbolsOf(member, `${cd.className} constructor`);
				const newSymbol = `${cd.className}_new${suffix}#${classSym.disamb}`;
				const initSymbol = `${cd.className}_init${suffix}#${classSym.disamb}`;
				addDecl(table, { kind: ChunkDeclKind.Constructor, module: mi, sym, fnName: cd.className + "_new", paramSyms: ctorSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: ctd.ctorBody, routine: null, classSym, node: classNode, symbol: newSymbol, key: classKey, copyKey: memberCopy(newSymbol, classKey) }, table.ctors, keys);
				const initAt = addDecl(table, { kind: ChunkDeclKind.ClassInit, module: mi, sym, fnName: cd.className + "_init", paramSyms: ctorSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: ctd.ctorBody, routine: null, classSym, node: classNode, symbol: initSymbol, key: classKey, copyKey: memberCopy(initSymbol, classKey) }, table.inits, keys);
				table.routines.set(body, initAt);
			}
			if (ctors == 0) {
				const newSymbol = `${cd.className}_new#${classSym.disamb}`;
				const initSymbol = `${cd.className}_init#${classSym.disamb}`;
				addDecl(table, { kind: ChunkDeclKind.Constructor, module: mi, sym: classSym, fnName: cd.className + "_new", paramSyms: noSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: nullNode, routine: null, classSym, node: classNode, symbol: newSymbol, key: classKey, copyKey: memberCopy(newSymbol, classKey) }, table.ctors, keys);
				addDecl(table, { kind: ChunkDeclKind.ClassInit, module: mi, sym: classSym, fnName: cd.className + "_init", paramSyms: noSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: nullNode, routine: null, classSym, node: classNode, symbol: initSymbol, key: classKey, copyKey: memberCopy(initSymbol, classKey) }, table.inits, keys);
			}
		}
	}
	for (let mi: int32 = 0; mi < modules.length; mi += 1) {
		const pd = modules[mi].program.data as ProgramData;
		for (const stmt of pd.programStmts) {
			const found: RaiserGlobalMap = { items: [] };
			collectRaiserGlobals(stmt, found, 0);
			const carrier = copyDeclOf(table, stmt);
			for (const entry of found.items) {
				if (carrier >= 0) table.copyGlobals.set(entry.symbol, carrier);
				else if (!table.globals.has(entry.symbol)) table.globals.set(entry.symbol, mi);
			}
		}
	}
	return table;
}

function classDeclAt(table: ChunkDecls, classNode: Node): int32 {
	const first = classNode.resolvedSym != null ? table.ctors.get(classNode.resolvedSym!) : null;
	if (first != null) return first;
	for (const member of (classNode.data as ClassDeclData).classBody) {
		const later = member.kind == NodeKind.ConstructorDecl && member.resolvedSym != null ? table.ctors.get(member.resolvedSym!) : null;
		if (later != null) return later;
	}
	return -1;
}

function copyDeclOf(table: ChunkDecls, stmt: Node): int32 {
	if (!table.copyStmts.has(stmt)) return -1;
	const fnNode = unwrapToFuncDecl(stmt);
	if (fnNode != null && fnNode.resolvedSym != null) return table.routines.get(fnNode.resolvedSym!) ?? -1;
	const classNode = unwrapToClassDecl(stmt);
	return classNode != null ? classDeclAt(table, classNode) : -1;
}

function globalSymbolName(sym: Symbol): string {
	if (sym.symFlags.has(SymbolFlag.StaticLocal)) return `static:${sym.name}#${sym.disamb}`;
	if (sym.staticOwner != null) return `${sym.staticOwner!.name}.${sym.name}#${sym.disamb}`;
	return `${sym.name}#${sym.disamb}`;
}


interface ChunkGlobalSlot {
	index: int32;
	initGuard: int32;
}

interface ChunkState {
	table: ChunkDecls;
	chunk: RaiserChunk;
	funcMap: RaiserFuncMap;
	slots: (BuiltFunction | null)[];
	inStd: boolean;
	own: HashMap<int32, int32>;
	imports: HashMap<string, int32>;
	globalSlots: HashMap<Symbol, ChunkGlobalSlot>;
	globalImports: HashMap<string, int32>;
	classes: HashMap<string, int32>;
	pending: int32[];
	compilingInStd: boolean;
	stdCalls: RaiserStdCall[];
	dispatchBases: HashMap<string, Symbol>;
	dispatchOrder: string[];
	laidOut: HashSet<Node>;
}

function refKey(kind: RaiserChunkRef, module: string, symbol: string, key: string): string {
	return chunkRefKey(kind, module, symbol, key);
}

function importSlot(st: ChunkState, kind: RaiserChunkRef, module: string, symbol: string, key: string): int32 {
	const named = refKey(kind, module, symbol, key);
	const known = st.imports.get(named);
	if (known != null) return CHUNK_IMPORT_BASE + known;
	const at = st.chunk.imports.length as int32;
	if (CHUNK_IMPORT_BASE + at > 65535) throw new Error(`internal: chunk ${st.chunk.id} imports more routines than an operand holds`);
	st.chunk.imports.push({ kind, module, symbol, key });
	st.imports.set(named, at);
	return CHUNK_IMPORT_BASE + at;
}

function globalImportSlot(st: ChunkState, module: string, symbol: string, key: string): int32 {
	const named = refKey(RaiserChunkRef.Global, module, symbol, key);
	const known = st.globalImports.get(named);
	if (known != null) return CHUNK_IMPORT_BASE + known;
	const at = st.chunk.globalImports.length as int32;
	st.chunk.globalImports.push({ kind: RaiserChunkRef.Global, module, symbol, key });
	st.globalImports.set(named, at);
	return CHUNK_IMPORT_BASE + at;
}

function reserveSlot(st: ChunkState): int32 {
	const at = st.slots.length as int32;
	if (at >= CHUNK_IMPORT_BASE) throw new Error(`internal: chunk ${st.chunk.id} holds more functions than its index space`);
	st.slots.push(null);
	return at;
}

// An owned global is named by its symbol and type key; a carried one by its copy key alone.
function pushGlobal(st: ChunkState, init: RaiserValue, copyKey: string, symbol: string, key: string): int32 {
	const at = st.chunk.globals.length as int32;
	if (at >= CHUNK_IMPORT_BASE) throw new Error(`internal: chunk ${st.chunk.id} holds more globals than its index space`);
	st.chunk.globals.push(copyKey != "" ? { init, copyKey, symbol: "", key: "" } : { init, copyKey, symbol, key });
	return at;
}

// A module variable or static field keeps its value across a reload, so its initializer runs only for new storage;
// a const whose initializer is a literal is re-assigned on every load (docs/HCR.md §Per-symbol registry).
function keptAcrossReloads(sym: Symbol): boolean {
	if (sym.symFlags.has(SymbolFlag.StaticLocal)) return false;
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl) return true;
	const d = decl.data as VariableDeclData;
	return !(d.declKind == DeclKind.Const && isLiteralAlias(d.initializer));
}

function addOwnGlobals(st: ChunkState, node: Node, copyKey: string): void {
	const found: RaiserGlobalMap = { items: [] };
	collectRaiserGlobals(node, found, 0);
	const zero = createCompState();
	for (const entry of found.items) {
		if (st.globalSlots.has(entry.symbol)) continue;
		const symbol = globalSymbolName(entry.symbol);
		const key = variableKey(entry.symbol);
		const keyed = copyKey != "" ? `${copyKey}/${symbol}/${key}` : "";
		const t = entry.symbol.symbolType;
		const index = pushGlobal(st, isScalarClass(regClassOf(zero, t)) ? zeroScalar(t) : raiserNil(), keyed, symbol, key);
		const guarded = entry.initGuard >= 0 || (copyKey == "" && keptAcrossReloads(entry.symbol));
		const initGuard = guarded ? pushGlobal(st, raiserNil(), keyed != "" ? keyed + "/guard" : "", symbol + "/guard", key) : -1;
		st.globalSlots.set(entry.symbol, { index, initGuard });
	}
}

function reserveDecl(st: ChunkState, at: int32): int32 {
	const decl = st.table.decls[at];
	const local = reserveSlot(st);
	st.own.set(at, local);
	if (decl.kind == ChunkDeclKind.Function || decl.kind == ChunkDeclKind.Method) st.funcMap.symbolIndices.set(decl.sym, local);
	if (decl.kind == ChunkDeclKind.Function && planPackedRoutine(st.funcMap, local, decl.paramSyms, decl.body, decl.routine, st.slots.length as int32)) reserveSlot(st);
	return local;
}

function addLayout(st: ChunkState, stmt: Node): void {
	const layout = declaredTypeLayout(stmt);
	if (layout == null || st.laidOut.has(stmt)) return;
	st.laidOut.add(stmt);
	st.chunk.layouts.push({ name: layout.name, key: hcrLayoutKey(layout.subject) });
}

function carry(st: ChunkState, at: int32): int32 {
	const decl = st.table.decls[at];
	const local = reserveDecl(st, at);
	addOwnGlobals(st, decl.node, decl.copyKey);
	addLayout(st, decl.node);
	st.pending.push(at);
	return local;
}

function stdHomed(table: ChunkDecls, decl: ChunkDecl): boolean {
	return stdModuleName(table.modules[decl.module].modulePath) != "";
}

function noteStdCall(st: ChunkState, decl: ChunkDecl, slot: int32): void {
	const site = currentRaiserCallSite();
	if (st.compilingInStd || site == null || !stdHomed(st.table, decl)) return;
	st.stdCalls.push({ slot, routine: decl.routine ?? decl.classSym ?? decl.sym, line: site.location.line, column: site.location.column });
}

function declRef(table: ChunkDecls, decl: ChunkDecl): RaiserChunkImport {
	if (decl.copyKey != "") return { kind: RaiserChunkRef.Routine, module: "", symbol: decl.copyKey, key: "" };
	return { kind: RaiserChunkRef.Routine, module: table.moduleIds[decl.module], symbol: decl.symbol, key: decl.key };
}

function chunkRoutine(st: ChunkState, kind: RaiserRoutineKind, sym: Symbol): int32 {
	const found = kind == RaiserRoutineKind.Routine ? st.table.routines.get(sym) : kind == RaiserRoutineKind.Constructor ? st.table.ctors.get(sym) : st.table.inits.get(sym);
	if (found == null) return -1;
	const at: int32 = found;
	const decl = st.table.decls[at];
	const known = st.own.get(at);
	if (known != null && decl.copyKey == "") return known;
	const ref = declRef(st.table, decl);
	const slot = known != null ? known : decl.copyKey != "" ? carry(st, at) : importSlot(st, RaiserChunkRef.Routine, ref.module, ref.symbol, ref.key);
	noteStdCall(st, decl, slot);
	return slot;
}

function chunkDispatch(st: ChunkState, sym: Symbol): int32 {
	const entry = dispatchEntryFor(st.table.registry, sym);
	if (entry == null || entry.overloaded) return -1;
	const found = st.table.routines.get(sym);
	if (found == null) return -1;
	const ref = declRef(st.table, st.table.decls[found]);
	const named = refKey(RaiserChunkRef.Dispatch, ref.module, ref.symbol, ref.key);
	if (!st.dispatchBases.has(named)) {
		st.dispatchBases.set(named, sym);
		st.dispatchOrder.push(named);
	}
	return importSlot(st, RaiserChunkRef.Dispatch, ref.module, ref.symbol, ref.key);
}

function chunkGlobal(st: ChunkState, sym: Symbol): int32 {
	const own = st.globalSlots.get(sym);
	if (own != null) return own.index;
	const owner = st.table.globals.get(sym);
	if (owner != null) return globalImportSlot(st, st.table.moduleIds[owner], globalSymbolName(sym), variableKey(sym));
	const carrier = st.table.copyGlobals.get(sym);
	if (carrier == null) return -1;
	chunkRoutine(st, st.table.decls[carrier].kind == ChunkDeclKind.Function ? RaiserRoutineKind.Routine : RaiserRoutineKind.Constructor, st.table.decls[carrier].sym);
	const carried = st.globalSlots.get(sym);
	if (carried == null) throw new Error(`internal: chunk ${st.chunk.id} carries '${sym.name}' without its storage`);
	return carried.index;
}

function chunkInitGuard(st: ChunkState, sym: Symbol): int32 {
	if (chunkGlobal(st, sym) < 0) return -1;
	const own = st.globalSlots.get(sym);
	return own != null ? own.initGuard : -1;
}

function portableClassKey(key: string): string {
	const hash = key.lastIndexOf("#");
	const colon = hash > 0 ? key.lastIndexOf(":", hash) : -1;
	if (colon <= 0) return key;
	return chunkModuleId(key.slice(0, colon)) + key.slice(colon, key.length);
}

function chunkClassId(st: ChunkState, key: string): int64 {
	const portable = portableClassKey(key);
	const known = st.classes.get(portable);
	if (known != null) return known as int64;
	st.chunk.classes.push(portable);
	const id = st.chunk.classes.length as int32;
	st.classes.set(portable, id);
	return id as int64;
}

function linksOf(st: ChunkState): RaiserChunkLinks {
	return {
		routine: (kind: RaiserRoutineKind, sym: Symbol): int32 => chunkRoutine(st, kind, sym),
		dispatcher: (sym: Symbol): int32 => chunkDispatch(st, sym),
		global: (sym: Symbol): int32 => chunkGlobal(st, sym),
		initGuard: (sym: Symbol): int32 => chunkInitGuard(st, sym),
		classId: (key: string): int64 => chunkClassId(st, key),
	};
}

function failedSource(name: string, message: string): RaiserFunctionSource {
	const s = createCompState();
	emitTrap(s, message);
	emitReturnNothing(s);
	const sources: RaiserFunctionSource[] = [];
	const outer = captureFunctionSources(sources);
	try {
		createCompiledFunction(s, name, 0);
	} finally {
		captureFunctionSources(outer);
	}
	return sources[0];
}

function compileSources(st: ChunkState, local: int32, name: string, inStd: boolean, compile: () => void): RaiserFunctionSource[] {
	const queued = takeRaiserCompileErrors();
	const sources: RaiserFunctionSource[] = [];
	const outer = captureFunctionSources(sources);
	const calls = st.stdCalls;
	const outerInStd = st.compilingInStd;
	st.stdCalls = [];
	st.compilingInStd = inStd;
	let failed = "";
	try {
		if (inStd) compileInsideStd((): boolean => { compile(); return true; });
		else compile();
	} catch (e) {
		failed = (e as Error).message;
	} finally {
		captureFunctionSources(outer);
		st.compilingInStd = outerInStd;
	}
	const diagnostics = takeRaiserCompileErrors();
	restoreRaiserCompileErrors(queued);
	const stdCalls = st.stdCalls;
	st.stdCalls = calls;
	if (failed != "") {
		diagnostics.push({ message: `[${st.chunk.id}] ${name}: ${failed}`, line: 0, column: 0, endLine: 0, endColumn: 0, fatal: true, severity: Severity.Error, tags: 0 });
		const failedFn: BuiltFunction = { source: failedSource(name, failed), copyKey: "", diagnostics, stdCalls, nativeDemands: takeNativeDemands(), inStd };
		st.slots[local] = failedFn;
		return [];
	}
	if (sources.length == 0) throw new Error(`internal: compiling ${name} in chunk ${st.chunk.id} created no function`);
	st.slots[local] = { source: sources[0], copyKey: "", diagnostics, stdCalls, nativeDemands: takeNativeDemands(), inStd };
	return sources;
}

function compileDecl(st: ChunkState, at: int32): void {
	const decl = st.table.decls[at];
	const local = st.own.get(at)!;
	setRaiserModulePath(st.table.modules[decl.module].modulePath);
	let body: RaiserFunction | null = null;
	const inStd = stdHomed(st.table, decl);
	compileSources(st, local, decl.fnName, inStd, (): void => {
		if (decl.kind == ChunkDeclKind.ClassInit) body = compileClassInit(st.funcMap, decl.className, decl.classBody, decl.paramSyms, decl.ctorBody);
		else if (decl.kind == ChunkDeclKind.Constructor) body = compileClassConstructor(st.funcMap, decl.className, decl.classBody, decl.paramSyms, decl.ctorBody, null, decl.classSym);
		else body = compileFuncBody(st.funcMap, decl.fnName, decl.paramSyms, decl.body, null, decl.routine);
	});
	st.slots[local]!.copyKey = decl.copyKey;
	const packed = st.funcMap.packed.get(local);
	if (packed == null) return;
	const entry = packed.entryIdx;
	const compiled = body;
	if (compiled == null) {
		st.slots[entry] = { source: failedSource(decl.fnName + "_legacy", "the packed body did not compile"), copyKey: "", diagnostics: [], stdCalls: [], nativeDemands: [], inStd };
		return;
	}
	compileSources(st, entry, decl.fnName + "_legacy", inStd, (): void => {
		createLegacyEntry(local, compiled!, packed.paramTypes, packed.resultType, packed.sinkParams);
	});
	if (decl.copyKey != "") st.slots[entry]!.copyKey = decl.copyKey + "/legacy";
}

function newChunkState(table: ChunkDecls, id: string, inStd: boolean, library: boolean, dispatchBases: HashMap<string, Symbol>, dispatchOrder: string[]): ChunkState {
	const chunk: RaiserChunk = { id, library, functions: [], imports: [], globals: [], globalImports: [], classes: [], exports: [], init: -1, deinit: -1, layouts: [], beforeReload: [], afterReload: [] };
	return { table, chunk, funcMap: createFuncMap(table.registry), slots: [], inStd, own: new HashMap<int32, int32>(), imports: new HashMap<string, int32>(), globalSlots: new HashMap<Symbol, ChunkGlobalSlot>(), globalImports: new HashMap<string, int32>(), classes: new HashMap<string, int32>(), pending: [], compilingInStd: false, stdCalls: [], dispatchBases, dispatchOrder, laidOut: new HashSet<Node>() };
}

function drainCarried(st: ChunkState): void {
	while (st.pending.length > 0) {
		const at = st.pending.shift()!;
		compileDecl(st, at);
	}
}

function finishChunk(st: ChunkState): void {
	const notes: RaiserFunctionNote[] = [];
	for (let i = 0; i < st.slots.length; i += 1) {
		const slot = st.slots[i];
		if (slot == null) throw new Error(`internal: function ${i} of chunk ${st.chunk.id} was reserved but never compiled`);
		st.chunk.functions.push({ source: slot!.source, copyKey: slot!.copyKey });
		notes.push({ diagnostics: slot!.diagnostics, stdCalls: slot!.stdCalls, nativeDemands: slot!.nativeDemands, inStd: slot!.inStd });
	}
	st.table.notes.push(notes);
}

function isLibraryModule(id: string): boolean {
	return id.startsWith("//") || id.startsWith("../") || id.startsWith("/");
}

function compileModuleChunk(table: ChunkDecls, mi: int32, hostKeepsGlobals: boolean, dispatchBases: HashMap<string, Symbol>, dispatchOrder: string[]): RaiserChunk {
	const input = table.modules[mi];
	const id = table.moduleIds[mi];
	const st = newChunkState(table, id, stdModuleName(input.modulePath) != "", isLibraryModule(id), dispatchBases, dispatchOrder);
	const outer = setRaiserChunkLinks(linksOf(st));
	try {
		const pd = input.program.data as ProgramData;
		for (const stmt of pd.programStmts) {
			if (!table.copyStmts.has(stmt)) addOwnGlobals(st, stmt, "");
		}
		const owned: int32[] = [];
		for (let at: int32 = 0; at < table.decls.length; at += 1) {
			if (table.decls[at].module == mi && table.decls[at].copyKey == "") {
				reserveDecl(st, at);
				owned.push(at);
			}
		}
		for (const at of owned) compileDecl(st, at);
		setRaiserModulePath(input.modulePath);
		const initAt = reserveSlot(st);
		const globals: RaiserGlobalMap = { items: [] };
		let deinitSource: RaiserFunctionSource | null = null;
		const firstLoad = pushGlobal(st, raiserNil(), "", "__loaded", "");
		const sources = compileSources(st, initAt, "__init", false, (): void => {
			compileModuleBody(input.program, st.funcMap, globals, "", hostKeepsGlobals, firstLoad, table.copyStmts);
		});
		if (sources.length == 2) {
			deinitSource = sources[0];
			st.slots[initAt]!.source = sources[1];
		}
		st.chunk.init = initAt;
		if (deinitSource != null) {
			const deinitAt = reserveSlot(st);
			st.slots[deinitAt] = { source: deinitSource!, copyKey: "", diagnostics: [], stdCalls: [], nativeDemands: [], inStd: false };
			st.chunk.deinit = deinitAt;
		}
		drainCarried(st);
		finishChunk(st);
		for (const at of owned) {
			const decl = table.decls[at];
			const local = st.own.get(at)!;
			const packed = st.funcMap.packed.get(local);
			const entry = packed != null ? packed.entryIdx : local;
			st.chunk.exports.push({ kind: RaiserChunkRef.Routine, module: "", symbol: decl.symbol, key: decl.key, local: entry });
			if (decl.kind != ChunkDeclKind.Function) continue;
			if (decl.sym.symFlags.has(SymbolFlag.BeforeReload)) st.chunk.beforeReload.push(entry);
			if (decl.sym.symFlags.has(SymbolFlag.AfterReload)) st.chunk.afterReload.push(entry);
		}
		for (const stmt of pd.programStmts) if (!table.copyStmts.has(stmt)) addLayout(st, stmt);
		const exported = new HashSet<Symbol>();
		for (const stmt of pd.programStmts) {
			if (table.copyStmts.has(stmt)) continue;
			const found: RaiserGlobalMap = { items: [] };
			collectRaiserGlobals(stmt, found, 0);
			for (const entry of found.items) {
				if (entry.symbol.symFlags.has(SymbolFlag.StaticLocal) || exported.has(entry.symbol)) continue;
				exported.add(entry.symbol);
				const slot = st.globalSlots.get(entry.symbol);
				if (slot != null) st.chunk.exports.push({ kind: RaiserChunkRef.Global, module: "", symbol: globalSymbolName(entry.symbol), key: variableKey(entry.symbol), local: slot.index });
			}
		}
		st.chunk.exports.push({ kind: RaiserChunkRef.Init, module: "", symbol: "__init", key: "", local: st.chunk.init });
		if (st.chunk.deinit >= 0) st.chunk.exports.push({ kind: RaiserChunkRef.Deinit, module: "", symbol: "__deinit", key: "", local: st.chunk.deinit });
		return st.chunk;
	} finally {
		setRaiserChunkLinks(outer);
		setRaiserModulePath("");
	}
}


function emitTailCall(s: RaiserCompState, funcIdx: int32, paramClasses: RaiserRegClass[], resultClass: RaiserRegClass): void {
	const classes: RaiserRegClass[] = [resultClass];
	for (const c of paramClasses) classes.push(c);
	const block = allocBlock(s, classes);
	for (let i: int32 = 0; i < paramClasses.length; i += 1) emitInst(s, raiserABC(RaiserOpcode.Move, block + 1 + i, i, 0));
	emitInst(s, raiserABC(RaiserOpcode.Call, block, funcIdx, paramClasses.length));
	emitInst(s, raiserABC(RaiserOpcode.Ret, block, 0, 0));
}

function compileDispatcher(st: ChunkState, base: Symbol): RaiserFunctionSource | null {
	const entry = dispatchEntryFor(st.table.registry, base);
	if (entry == null) throw new Error(`internal: '${base.name}' has no dispatch entry for its dispatcher`);
	const overrides = dispatchOverridesFor(st.table.registry, entry.classSym, entry.methodName);
	if (overrides.length == 0) return null;
	const fnType = base.symbolType;
	if (fnType == null || fnType.kind != TypeKind.Function) throw new Error(`internal: the dispatched method '${base.name}' has no function type`);
	const s = createCompState();
	s.funcMap = st.funcMap;
	const paramClasses: RaiserRegClass[] = [];
	for (const p of fnType.typeChildren) {
		if (p.kind == TypeKind.Void) continue;
		const cls = paramClasses.length == 0 && lentFirstLocation(s, fnType) ? RaiserRegClass.Dyn : regClassOf(s, p);
		paramClasses.push(cls);
		allocReg(s, cls);
	}
	const resultClass = regClassOf(s, fnType.typeReturn);
	for (const ov of overrides) {
		const ovType = ov.sym.symbolType;
		const receiver = ovType != null && ovType.typeChildren.length > 0 ? ovType.typeChildren[0] : null;
		const key = classTargetKey(receiver);
		const funcIdx = chunkRoutine(st, RaiserRoutineKind.Routine, ov.sym);
		if (key == "" || funcIdx < 0) throw new Error(`internal: the override '${ov.sym.name}' has no ${key == "" ? "receiver class" : "Raiser routine"}`);
		const isOv = allocBool(s);
		emitInst(s, raiserABC(RaiserOpcode.InstanceOf, isOv, 0, classTargetOperand(s, receiver, key)));
		const next = emitBranchIfFalsy(s, isOv);
		emitTailCall(s, funcIdx, paramClasses, resultClass);
		patchJumpTo(s, next, codeLen(s));
	}
	emitTailCall(s, chunkRoutine(st, RaiserRoutineKind.Routine, base), paramClasses, resultClass);
	const sources: RaiserFunctionSource[] = [];
	const outer = captureFunctionSources(sources);
	try {
		createCompiledFunction(s, "msDisp_" + base.name, paramClasses.length);
	} finally {
		captureFunctionSources(outer);
	}
	return sources[0];
}

function compileProgramChunk(table: ChunkDecls, chunks: RaiserChunk[], plan: DynamicModulePlan, exported: ExportedSymInfo[], dispatchBases: HashMap<string, Symbol>, dispatchOrder: string[]): RaiserChunkSet {
	const st = newChunkState(table, "", false, false, dispatchBases, dispatchOrder);
	const outer = setRaiserChunkLinks(linksOf(st));
	try {
		const entryS = createCompState();
		entryS.funcMap = st.funcMap;
		let lastResultReg = 0;
		for (let mi = 0; mi < chunks.length; mi += 1) {
			if (plan.lazy.has(table.modules[mi].modulePath)) continue;
			const destReg = allocDyn(entryS);
			emitInst(entryS, raiserABC(RaiserOpcode.Call, destReg, importSlot(st, RaiserChunkRef.Init, chunks[mi].id, "__init", ""), 0));
			lastResultReg = destReg;
		}
		if (chunks.length == 0) emitLoadConst(entryS, allocRef(entryS), raiserNil());
		let actorExitStop = -1;
		for (const decl of table.decls) {
			if (decl.kind == ChunkDeclKind.Function && decl.fnName == ACTOR_EXIT_STOP && table.modules[decl.module].modulePath.endsWith(ACTOR_RUNTIME_MODULE)) actorExitStop = chunkRoutine(st, RaiserRoutineKind.Routine, decl.sym);
		}
		let deinits = 0;
		for (const c of chunks) if (c.deinit >= 0) deinits += 1;
		if (deinits > 0 || actorExitStop >= 0) emitInst(entryS, raiserABC(RaiserOpcode.Halt, lastResultReg, 2, 0));
		if (actorExitStop >= 0) {
			const round = codeLen(entryS);
			const stopped = allocBool(entryS);
			emitInst(entryS, raiserABC(RaiserOpcode.Call, stopped, actorExitStop, 0));
			emitInst(entryS, raiserABC(RaiserOpcode.Halt, lastResultReg, 2, 0));
			const done = emitBranchIfFalsy(entryS, stopped);
			patchJumpTo(entryS, emitJumpPlaceholder(entryS), round);
			patchJumpTo(entryS, done, codeLen(entryS));
		}
		for (let mi = chunks.length - 1; mi >= 0; mi -= 1) {
			if (chunks[mi].deinit < 0) continue;
			emitInst(entryS, raiserABC(RaiserOpcode.Call, allocDyn(entryS), importSlot(st, RaiserChunkRef.Deinit, chunks[mi].id, "__deinit", ""), 0));
		}
		emitInst(entryS, raiserABC(RaiserOpcode.Halt, lastResultReg, 0, 0));
		const entry = reserveSlot(st);
		const entrySources: RaiserFunctionSource[] = [];
		const capturing = captureFunctionSources(entrySources);
		try {
			createCompiledFunction(entryS, "__entry", 0);
		} finally {
			captureFunctionSources(capturing);
		}
		st.slots[entry] = { source: entrySources[0], copyKey: "", diagnostics: [], stdCalls: [], nativeDemands: [], inStd: false };
		st.chunk.init = entry;

		for (let i = 0; i < dispatchOrder.length; i += 1) {
			const named = dispatchOrder[i];
			const base = dispatchBases.get(named)!;
			const found = table.routines.get(base)!;
			const ref = declRef(table, table.decls[found]);
			let local: int32 = -1;
			const dispatcherAt = reserveSlot(st);
			const source = compileDispatcher(st, base);
			if (source == null) {
				st.slots.pop();
				local = chunkRoutine(st, RaiserRoutineKind.Routine, base);
			} else {
				st.slots[dispatcherAt] = { source: source!, copyKey: "", diagnostics: [], stdCalls: [], nativeDemands: [], inStd: false };
				local = dispatcherAt;
			}
			st.chunk.exports.push({ kind: RaiserChunkRef.Dispatch, module: ref.module, symbol: ref.symbol, key: ref.key, local });
		}

		const records: RaiserProgramRecord[] = [];
		for (let ri = 0; ri < plan.records.length; ri += 1) {
			const path = plan.records[ri];
			let init: int32 = -1;
			let hasTLA = false;
			if (plan.lazy.has(path)) {
				for (let mi = 0; mi < chunks.length; mi += 1) {
					if (table.modules[mi].modulePath != path) continue;
					init = importSlot(st, RaiserChunkRef.Init, chunks[mi].id, "__init", "");
					hasTLA = hasTopLevelAwait(table.modules[mi].program);
				}
				if (init < 0) throw new Error(`internal: module ${path}, reached only through import(), has no Raiser init function`);
			}
			records.push({ name: mangleModuleName(buildModuleNameRoots(), path), init, requested: plan.requested[ri], hasTLA });
		}

		const exports: RaiserExport[] = [];
		for (const info of exported) {
			if (info.sym.symbolKind == SymbolKind.Variable) {
				const global = chunkGlobal(st, info.sym);
				if (global >= 0) exports.push({ name: info.name, funcIdx: -1, arity: 0, sinks: [], global });
				continue;
			}
			if (info.sym.symbolKind != SymbolKind.Function) continue;
			const declared = [info.sym];
			for (const ov of info.sym.overloads) declared.push(ov);
			for (const sym of declared) {
				const found = table.routines.get(sym);
				if (found == null) continue;
				const decl = table.decls[found];
				const ref = declRef(table, decl);
				const funcIdx = decl.copyKey != "" ? chunkRoutine(st, RaiserRoutineKind.Routine, sym) : importSlot(st, RaiserChunkRef.Routine, ref.module, ref.symbol, ref.key);
				const arity = decl.paramSyms.length;
				const sinks: boolean[] = [];
				for (let i = 0; i < arity; i += 1) sinks.push(i < sym.symbolType.typeChildren.length && sym.symbolType.typeChildren[i].kind == TypeKind.Sink);
				exports.push({ name: info.name, funcIdx, arity: arity as int32, sinks, global: -1 });
			}
		}
		drainCarried(st);
		finishChunk(st);
		return { chunks, program: st.chunk, entry, records, exports };
	} finally {
		setRaiserChunkLinks(outer);
	}
}

export function generateRaiserChunks(modules: RaiserModuleInput[], dispatchRegistry: DispatchRegistry, plan: DynamicModulePlan = new DynamicModulePlan(), exported: ExportedSymInfo[] = [], keepGlobals: boolean = false): RaiserBuiltChunks {
	const table = collectDecls(modules, dispatchRegistry);
	const hostKeepsGlobals = keepGlobals || exported.length > 0;
	const dispatchBases = new HashMap<string, Symbol>();
	const dispatchOrder: string[] = [];
	const chunks: RaiserChunk[] = [];
	for (let mi: int32 = 0; mi < modules.length; mi += 1) chunks.push(compileModuleChunk(table, mi, hostKeepsGlobals, dispatchBases, dispatchOrder));
	const set = compileProgramChunk(table, chunks, plan, exported, dispatchBases, dispatchOrder);
	return { set, notes: table.notes };
}


export interface RaiserLinked {
	module: RaiserModule;
	diagnostics: CheckerError[];
	nativeDemands: Symbol[];
}

function reportStdCalls(ls: RaiserChunkLink, notes: RaiserFunctionNote[][], out: CheckerError[]): HashSet<string> {
	const refused = new HashSet<string>();
	const covered = new HashSet<string>();
	for (const n of ls.order) {
		for (const call of notes[n.chunk][n.local].stdCalls) {
			const target = resolveFunc(ls, n.chunk, call.slot);
			if (refused.has(nodeName(target))) continue;
			const reasons: CheckerError[] = [];
			const seen = new HashSet<string>();
			const stack: LinkNode[] = [target];
			while (stack.length > 0) {
				const at = stack.pop()!;
				if (seen.has(nodeName(at)) || !notes[at.chunk][at.local].inStd) continue;
				seen.add(nodeName(at));
				covered.add(nodeName(at));
				for (const d of notes[at.chunk][at.local].diagnostics) reasons.push(d);
				for (const next of functionEdges(ls, at)) stack.push(next);
			}
			const refusal = stdCallRefusal(call.routine, reasons);
			if (refusal == "") continue;
			refused.add(nodeName(target));
			out.push({ message: refusal, line: call.line, column: call.column, endLine: 0, endColumn: 0, fatal: true, severity: Severity.Error, tags: 0 });
		}
	}
	return covered;
}

export function linkRaiserChunks(built: RaiserBuiltChunks): RaiserLinked {
	const ls = linkChunks(built.set);
	const diagnostics: CheckerError[] = [];
	const nativeDemands: Symbol[] = [];
	for (const n of ls.order) {
		const fn = built.notes[n.chunk][n.local];
		for (const d of fn.diagnostics) if (!fn.inStd || !d.fatal) diagnostics.push(d);
		for (const sym of fn.nativeDemands) if (!nativeDemands.includes(sym)) nativeDemands.push(sym);
	}
	const covered = reportStdCalls(ls, built.notes, diagnostics);
	for (const n of ls.order) {
		const fn = built.notes[n.chunk][n.local];
		if (fn.inStd && !covered.has(nodeName(n))) for (const d of fn.diagnostics) if (d.fatal) diagnostics.push(d);
	}
	return { module: ls.module, diagnostics, nativeDemands };
}
