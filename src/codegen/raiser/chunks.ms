// Raiser codegen — one chunk per module and the linker that builds a RaiserModule from them (docs/HCR.md keys).

import {
	Node, NodeKind, ProgramData, FunctionDeclData, ClassDeclData, MethodDeclData, ConstructorDeclData,
	Symbol, SymbolFlag, SymbolKind, Type, TypeKind,
} from "../../ast/node";
import { RaiserOpcode, RaiserInstruction, RaiserRegClass, raiserABC, raiserABx } from "../../raiser/bytecode";
import { RaiserValue, RaiserValueKind, RaiserClassType, createClassType, raiserInt, raiserNil, raiserConstString, constStringText } from "../../raiser/value";
import { RaiserFunction, RaiserModule, RaiserExport, createRaiserFunction, createRaiserModule } from "../../raiser/module";
import { RaiserCopyPlan } from "../../raiser/valueCopy";
import { DynamicModulePlan } from "../../module/graph";
import { stdModuleName } from "../../module/tiers";
import { CheckerError, Severity, DispatchRegistry, ExportedSymInfo, dispatchEntryFor, dispatchOverridesFor } from "../../checker/context";
import { mangleModuleName, buildModuleNameRoots, rootedModuleKey } from "../c/names";
import { hcrSignatureKey, hcrVariableKey } from "../../compiler/hcrAbi";
import {
	RaiserFuncMap, RaiserGlobalMap, RaiserCompState, RaiserFunctionSource, RaiserChunkLinks, RaiserRoutineKind,
	CHUNK_IMPORT_BASE, createFuncMap, createCompState, setRaiserChunkLinks, captureFunctionSources, createCompiledFunction,
	takeRaiserCompileErrors, restoreRaiserCompileErrors, setRaiserModulePath, currentRaiserCallSite, compileInsideStd,
	stdCallRefusal, declaredSymbol, classSymOfType, raiserClassId,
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

extern function msFloat64Bits(d: float64): int64;


export enum RaiserChunkRef {
	Routine,
	Global,
	Init,
	Deinit,
	Dispatch,
}

export interface RaiserChunkImport {
	kind: RaiserChunkRef;
	module: string;   // the owning chunk; "" for a dispatcher or a carried copy, which the program or the chunk itself holds
	symbol: string;
	key: string;
}

export interface RaiserChunkExport {
	kind: RaiserChunkRef;
	module: string;   // "" for the exporting chunk; a dispatcher names the base routine's chunk
	symbol: string;
	key: string;
	local: int32;     // a function or global slot of this chunk; an import slot makes the export an alias
}

export interface RaiserChunkFunction {
	source: RaiserFunctionSource;
	copyKey: string;   // "" for a routine this chunk owns; otherwise every chunk that needs it carries one
	diagnostics: CheckerError[];   // what compiling it queued, reported only when the program reaches it
	stdCalls: RaiserStdCall[];
	nativeDemands: Symbol[];
	inStd: boolean;   // compiled as a std routine: a refusal in it is reported at the call that reached it
}

export interface RaiserStdCall {
	slot: int32;
	routine: Symbol;
	line: int32;
	column: int32;
}

export interface RaiserChunkGlobal {
	init: RaiserValue;
	copyKey: string;  // "" for a global this chunk owns; a carried copy's state is one global per key
}

export interface RaiserChunk {
	id: string;
	library: boolean;
	functions: RaiserChunkFunction[];
	imports: RaiserChunkImport[];        // function slot CHUNK_IMPORT_BASE + i
	globals: RaiserChunkGlobal[];
	globalImports: RaiserChunkImport[];  // global slot CHUNK_IMPORT_BASE + i
	classes: string[];                   // class id i + 1
	exports: RaiserChunkExport[];
	init: int32;
	deinit: int32;
	inStd: boolean;
}

export interface RaiserProgramRecord {
	name: string;
	init: int32;   // a function slot of the program chunk; -1 for a module initialized at startup
	requested: int32[];
	hasTLA: boolean;
}

export interface RaiserChunkSet {
	chunks: RaiserChunk[];   // one per module, in load order
	program: RaiserChunk;
	entry: int32;
	records: RaiserProgramRecord[];
	exports: RaiserExport[];   // funcIdx and global are slots of the program chunk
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
	const table: ChunkDecls = { modules, moduleIds: [], decls: [], routines: new HashMap<Symbol, int32>(), ctors: new HashMap<Symbol, int32>(), inits: new HashMap<Symbol, int32>(), globals: new HashMap<Symbol, int32>(), copyGlobals: new HashMap<Symbol, int32>(), copyStmts: new HashSet<Node>(), registry };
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
			if (table.ctors.has(classSym)) continue;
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
			for (const member of cd.classBody) {
				if (member.kind != NodeKind.ConstructorDecl) continue;
				const suffix = ctors == 0 ? "" : `$${ctors}`;
				ctors += 1;
				const ctd = member.data as ConstructorDeclData;
				const ctorSyms = paramSymbolsOf(member, `${cd.className} constructor`);
				const newSymbol = `${cd.className}_new${suffix}#${classSym.disamb}`;
				const initSymbol = `${cd.className}_init${suffix}#${classSym.disamb}`;
				addDecl(table, { kind: ChunkDeclKind.Constructor, module: mi, sym: classSym, fnName: cd.className + "_new", paramSyms: ctorSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: ctd.ctorBody, routine: null, classSym, node: classNode, symbol: newSymbol, key: classKey, copyKey: memberCopy(newSymbol, classKey) }, table.ctors, keys);
				const initAt = addDecl(table, { kind: ChunkDeclKind.ClassInit, module: mi, sym: classSym, fnName: cd.className + "_init", paramSyms: ctorSyms, body: nullNode, className: cd.className, classBody: cd.classBody, ctorBody: ctd.ctorBody, routine: null, classSym, node: classNode, symbol: initSymbol, key: classKey, copyKey: memberCopy(initSymbol, classKey) }, table.inits, keys);
				table.routines.set(declaredSymbol(member, `${cd.className} constructor`), initAt);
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

function copyDeclOf(table: ChunkDecls, stmt: Node): int32 {
	if (!table.copyStmts.has(stmt)) return -1;
	const fnNode = unwrapToFuncDecl(stmt);
	if (fnNode != null && fnNode.resolvedSym != null) return table.routines.get(fnNode.resolvedSym!) ?? -1;
	const classNode = unwrapToClassDecl(stmt);
	if (classNode != null && classNode.resolvedSym != null) return table.ctors.get(classNode.resolvedSym!) ?? -1;
	return -1;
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
	slots: (RaiserChunkFunction | null)[];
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
}

function refKey(kind: RaiserChunkRef, module: string, symbol: string, key: string): string {
	return `${kind as int32}|${module}|${symbol}|${key}`;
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

function pushGlobal(st: ChunkState, init: RaiserValue, copyKey: string): int32 {
	const at = st.chunk.globals.length as int32;
	if (at >= CHUNK_IMPORT_BASE) throw new Error(`internal: chunk ${st.chunk.id} holds more globals than its index space`);
	st.chunk.globals.push({ init, copyKey });
	return at;
}

function addOwnGlobals(st: ChunkState, node: Node, copyKey: string): void {
	const found: RaiserGlobalMap = { items: [] };
	collectRaiserGlobals(node, found, 0);
	const zero = createCompState();
	for (const entry of found.items) {
		if (st.globalSlots.has(entry.symbol)) continue;
		const keyed = copyKey != "" ? `${copyKey}/${globalSymbolName(entry.symbol)}/${variableKey(entry.symbol)}` : "";
		const t = entry.symbol.symbolType;
		const index = pushGlobal(st, isScalarClass(regClassOf(zero, t)) ? zeroScalar(t) : raiserNil(), keyed);
		const initGuard = entry.initGuard >= 0 ? pushGlobal(st, raiserNil(), keyed != "" ? keyed + "/guard" : "") : -1;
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

function carry(st: ChunkState, at: int32): int32 {
	const decl = st.table.decls[at];
	const local = reserveDecl(st, at);
	addOwnGlobals(st, decl.node, decl.copyKey);
	st.pending.push(at);
	return local;
}

function stdHomed(table: ChunkDecls, decl: ChunkDecl): boolean {
	return stdModuleName(table.modules[decl.module].modulePath) != "";
}

function noteStdCall(st: ChunkState, decl: ChunkDecl, slot: int32): void {
	const site = currentRaiserCallSite();
	if (st.compilingInStd || site == null || !stdHomed(st.table, decl)) return;
	st.stdCalls.push({ slot, routine: decl.routine != null ? decl.routine! : decl.sym, line: site.location.line, column: site.location.column });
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
		const failedFn: RaiserChunkFunction = { source: failedSource(name, failed), copyKey: "", diagnostics, stdCalls, nativeDemands: takeNativeDemands(), inStd };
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
		createLegacyEntry(local, compiled!, packed.paramTypes, packed.resultType);
	});
	if (decl.copyKey != "") st.slots[entry]!.copyKey = decl.copyKey + "/legacy";
}

function newChunkState(table: ChunkDecls, id: string, inStd: boolean, library: boolean, dispatchBases: HashMap<string, Symbol>, dispatchOrder: string[]): ChunkState {
	const chunk: RaiserChunk = { id, library, functions: [], imports: [], globals: [], globalImports: [], classes: [], exports: [], init: -1, deinit: -1, inStd };
	return { table, chunk, funcMap: createFuncMap(table.registry), slots: [], own: new HashMap<int32, int32>(), imports: new HashMap<string, int32>(), globalSlots: new HashMap<Symbol, ChunkGlobalSlot>(), globalImports: new HashMap<string, int32>(), classes: new HashMap<string, int32>(), pending: [], compilingInStd: false, stdCalls: [], dispatchBases, dispatchOrder };
}

function drainCarried(st: ChunkState): void {
	while (st.pending.length > 0) {
		const at = st.pending.shift()!;
		compileDecl(st, at);
	}
}

function finishChunk(st: ChunkState): void {
	for (let i = 0; i < st.slots.length; i += 1) {
		const slot = st.slots[i];
		if (slot == null) throw new Error(`internal: function ${i} of chunk ${st.chunk.id} was reserved but never compiled`);
		st.chunk.functions.push(slot!);
	}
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
		const sources = compileSources(st, initAt, "__init", false, (): void => {
			compileModuleBody(input.program, st.funcMap, globals, "", hostKeepsGlobals);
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
			st.chunk.exports.push({ kind: RaiserChunkRef.Routine, module: "", symbol: decl.symbol, key: decl.key, local: packed != null ? packed.entryIdx : local });
		}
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

export function generateRaiserChunks(modules: RaiserModuleInput[], dispatchRegistry: DispatchRegistry, plan: DynamicModulePlan = new DynamicModulePlan(), exported: ExportedSymInfo[] = [], keepGlobals: boolean = false): RaiserChunkSet {
	const table = collectDecls(modules, dispatchRegistry);
	const hostKeepsGlobals = keepGlobals || exported.length > 0;
	const dispatchBases = new HashMap<string, Symbol>();
	const dispatchOrder: string[] = [];
	const chunks: RaiserChunk[] = [];
	for (let mi: int32 = 0; mi < modules.length; mi += 1) chunks.push(compileModuleChunk(table, mi, hostKeepsGlobals, dispatchBases, dispatchOrder));
	return compileProgramChunk(table, chunks, plan, exported, dispatchBases, dispatchOrder);
}


export interface RaiserLinked {
	module: RaiserModule;
	diagnostics: CheckerError[];
	nativeDemands: Symbol[];
}

interface LinkNode {
	chunk: int32;
	local: int32;
}

interface LinkState {
	set: RaiserChunkSet;
	all: RaiserChunk[];
	exports: HashMap<string, LinkNode>;
	copies: HashMap<string, LinkNode>;
	globalBase: int32[];
	globalCopies: HashMap<string, int32>;
	globalSlots: int32[][];
	funcIndex: HashMap<string, int32>;
}

function nodeName(n: LinkNode): string {
	return `${n.chunk}:${n.local}`;
}

function exportKeyOf(kind: RaiserChunkRef, module: string, symbol: string, key: string): string {
	return refKey(kind, module, symbol, key);
}

function indexExports(ls: LinkState): void {
	for (let ci: int32 = 0; ci < ls.all.length; ci += 1) {
		const c = ls.all[ci];
		for (const e of c.exports) {
			const named = exportKeyOf(e.kind, e.module != "" ? e.module : c.id, e.symbol, e.key);
			if (ls.exports.has(named)) throw new Error(`internal: two chunks export ${named}`);
			ls.exports.set(named, { chunk: ci, local: e.local });
		}
		for (let fi: int32 = 0; fi < c.functions.length; fi += 1) {
			const key = c.functions[fi].copyKey;
			if (key != "" && !ls.copies.has(key)) ls.copies.set(key, { chunk: ci, local: fi });
		}
	}
}

function resolveFunc(ls: LinkState, chunk: int32, operand: int32, depth: int32 = 0): LinkNode {
	if (depth > 8) throw new Error(`internal: chunk exports alias each other in a loop at ${ls.all[chunk].id}:${operand}`);
	const c = ls.all[chunk];
	if (operand < CHUNK_IMPORT_BASE) {
		if (operand < 0 || operand >= c.functions.length) throw new Error(`internal: chunk ${c.id} names function ${operand} of ${c.functions.length}`);
		const key = c.functions[operand].copyKey;
		if (key != "") return ls.copies.get(key)!;
		return { chunk, local: operand };
	}
	const imp = c.imports[operand - CHUNK_IMPORT_BASE];
	if (imp.module == "" && imp.kind == RaiserChunkRef.Routine) {
		const copy = ls.copies.get(imp.symbol);
		if (copy == null) throw new Error(`internal: no chunk carries ${imp.symbol}`);
		return copy!;
	}
	const target = ls.exports.get(exportKeyOf(imp.kind, imp.module, imp.symbol, imp.key));
	if (target == null) throw new Error(`internal: chunk ${c.id} imports ${imp.module}::${imp.symbol} (${imp.key}), which no chunk exports`);
	return resolveFunc(ls, target.chunk, target.local, depth + 1);
}

function resolveGlobalSlot(ls: LinkState, chunk: int32, operand: int32): int32 {
	const c = ls.all[chunk];
	if (operand < CHUNK_IMPORT_BASE) return ls.globalSlots[chunk][operand];
	const imp = c.globalImports[operand - CHUNK_IMPORT_BASE];
	const target = ls.exports.get(exportKeyOf(RaiserChunkRef.Global, imp.module, imp.symbol, imp.key));
	if (target == null) throw new Error(`internal: chunk ${c.id} imports global ${imp.module}::${imp.symbol} (${imp.key}), which no chunk exports`);
	return resolveGlobalSlot(ls, target.chunk, target.local);
}

function relocatedClassId(ls: LinkState, chunk: int32, local: int64): int64 {
	const classes = ls.all[chunk].classes;
	if (local < 1 || local > classes.length) throw new Error(`internal: chunk ${ls.all[chunk].id} names class ${local} of ${classes.length}`);
	return raiserClassId(classes[(local - 1) as int32]);
}

function relocatedPackedKey(ls: LinkState, chunk: int32, packed: int64): int64 {
	return relocatedClassId(ls, chunk, packed >> 6) * 64 + (packed & 63);
}

// A union conversion plan names each class member as `c<packed key>` between `+`/`-` and `;`.
function relocatedPlan(ls: LinkState, chunk: int32, plan: string): string {
	let out = "";
	let at = 0;
	while (at < plan.length) {
		const sign = plan.charAt(at);
		const semi = plan.indexOf(";", at);
		const colon = plan.indexOf(":", semi);
		const len = plan.slice(semi + 1, colon).parseInt() as int32;
		const token = plan.slice(at + 1, semi);
		const shown = plan.slice(colon + 1, colon + 1 + len);
		const moved = token.startsWith("c") ? "c" + relocatedPackedKey(ls, chunk, token.slice(1, token.length).parseInt() as int64).toString() : token;
		out += sign + moved + ";" + shown.length.toString() + ":" + shown;
		at = colon + 1 + len;
	}
	return out;
}

function functionEdges(ls: LinkState, n: LinkNode): LinkNode[] {
	const f = ls.all[n.chunk].functions[n.local].source;
	const out: LinkNode[] = [];
	for (const inst of f.code) {
		if (inst.op == RaiserOpcode.Call || inst.op == RaiserOpcode.CallDirect) out.push(resolveFunc(ls, n.chunk, inst.b as int32));
	}
	for (const ci of f.routineRefs) out.push(resolveFunc(ls, n.chunk, f.constants[ci].intVal as int32));
	for (const t of f.classTypes) {
		if (t.destroyFn >= 0) out.push(resolveFunc(ls, n.chunk, t.destroyFn));
	}
	return out;
}

function relocatedClassType(ls: LinkState, chunk: int32, t: RaiserClassType): RaiserClassType {
	const display: int64[] = [];
	for (const id of t.display) display.push(relocatedClassId(ls, chunk, id));
	const moved = createClassType(t.name, t.depth, display, t.fields, t.kinds);
	for (let i = 0; i < t.cyclic.length && i < moved.cyclic.length; i += 1) moved.cyclic[i] = t.cyclic[i];
	for (let i = 0; i < t.uncounted.length && i < moved.uncounted.length; i += 1) moved.uncounted[i] = t.uncounted[i];
	moved.destroyFn = t.destroyFn >= 0 ? ls.funcIndex.get(nodeName(resolveFunc(ls, chunk, t.destroyFn)))! : -1;
	moved.ownedCycle = t.ownedCycle;
	return moved;
}

function linkFunction(ls: LinkState, n: LinkNode, name: string): RaiserFunction {
	const f = ls.all[n.chunk].functions[n.local].source;
	const constants: RaiserValue[] = f.constants.slice(0);
	const classKeys: int32[] = [];
	const plans: int32[] = [];
	const code: RaiserInstruction[] = [];
	for (const inst of f.code) {
		const moved = raiserABC(inst.op, inst.a, inst.b, inst.c);
		moved.line = inst.line;
		moved.slot = inst.slot;
		moved.site = inst.site;
		if (inst.op == RaiserOpcode.Call || inst.op == RaiserOpcode.CallDirect) {
			moved.b = ls.funcIndex.get(nodeName(resolveFunc(ls, n.chunk, inst.b as int32)))!;
		} else if (inst.op == RaiserOpcode.LoadGlobal || inst.op == RaiserOpcode.StoreGlobal) {
			moved.b = resolveGlobalSlot(ls, n.chunk, inst.b as int32);
		} else if (inst.op == RaiserOpcode.AddrGlobal) {
			const slot = resolveGlobalSlot(ls, n.chunk, (inst.b * 256 + inst.c) as int32);
			const abx = raiserABx(inst.op, inst.a, slot);
			moved.b = abx.b;
			moved.c = abx.c;
		} else if (inst.op == RaiserOpcode.InstanceOf) {
			if (!classKeys.includes(inst.c as int32)) classKeys.push(inst.c as int32);
		} else if (inst.op == RaiserOpcode.ObjConv) {
			if (!classKeys.includes(inst.b as int32)) classKeys.push(inst.b as int32);
		} else if (inst.op == RaiserOpcode.UnionConv) {
			if (!plans.includes(inst.b as int32)) plans.push(inst.b as int32);
		}
		code.push(moved);
	}
	for (const ci of classKeys) constants[ci] = raiserInt(relocatedPackedKey(ls, n.chunk, f.constants[ci].intVal));
	for (const ci of plans) constants[ci] = raiserConstString(relocatedPlan(ls, n.chunk, constStringText(f.constants[ci])));
	for (const ci of f.routineRefs) constants[ci] = raiserInt(ls.funcIndex.get(nodeName(resolveFunc(ls, n.chunk, f.constants[ci].intVal as int32)))! as int64);
	const linked = createRaiserFunction(name, code, constants, f.arity, 0, f.regCount, f.classes, f.inlineSites, f.callShape);
	linked.copyPlans = f.copyPlans;
	const types: RaiserClassType[] = [];
	for (const t of f.classTypes) types.push(relocatedClassType(ls, n.chunk, t));
	linked.classTypes = types;
	return linked;
}

function reportStdCalls(ls: LinkState, order: LinkNode[], out: CheckerError[]): HashSet<string> {
	const refused = new HashSet<string>();
	const covered = new HashSet<string>();
	for (const n of order) {
		const c = ls.all[n.chunk];
		for (const call of c.functions[n.local].stdCalls) {
			const target = resolveFunc(ls, n.chunk, call.slot);
			if (refused.has(nodeName(target))) continue;
			const reasons: CheckerError[] = [];
			const seen = new HashSet<string>();
			const stack: LinkNode[] = [target];
			while (stack.length > 0) {
				const at = stack.pop()!;
				if (seen.has(nodeName(at)) || !ls.all[at.chunk].functions[at.local].inStd) continue;
				seen.add(nodeName(at));
				covered.add(nodeName(at));
				for (const d of ls.all[at.chunk].functions[at.local].diagnostics) reasons.push(d);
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

function functionName(ls: LinkState, n: LinkNode): string {
	const c = ls.all[n.chunk];
	const ordinal = n.chunk;
	if (n.chunk < ls.set.chunks.length) {
		if (n.local == c.init) return `__init_${ordinal}`;
		if (n.local == c.deinit) return `__deinit_${ordinal}`;
	}
	return c.functions[n.local].source.name;
}

export function linkRaiserChunks(set: RaiserChunkSet): RaiserLinked {
	const all: RaiserChunk[] = set.chunks.slice(0);
	all.push(set.program);
	const programAt = (all.length - 1) as int32;
	const ls: LinkState = { set, all, exports: new HashMap<string, LinkNode>(), copies: new HashMap<string, LinkNode>(), globalBase: [], globalCopies: new HashMap<string, int32>(), globalSlots: [], funcIndex: new HashMap<string, int32>() };
	indexExports(ls);

	const globalInit: RaiserValue[] = [];
	for (const c of all) {
		const slots: int32[] = [];
		for (const g of c.globals) {
			if (g.copyKey != "") {
				const known = ls.globalCopies.get(g.copyKey);
				if (known != null) {
					slots.push(known);
					continue;
				}
				ls.globalCopies.set(g.copyKey, globalInit.length as int32);
			}
			slots.push(globalInit.length as int32);
			globalInit.push(g.init);
		}
		ls.globalSlots.push(slots);
	}

	const roots: LinkNode[] = [{ chunk: programAt, local: set.entry }];
	for (const r of set.records) if (r.init >= 0) roots.push(resolveFunc(ls, programAt, r.init));
	for (const e of set.exports) if (e.funcIdx >= 0) roots.push(resolveFunc(ls, programAt, e.funcIdx));
	const reached = new HashSet<string>();
	const order: LinkNode[] = [];
	const stack: LinkNode[] = [];
	for (let i = roots.length - 1; i >= 0; i -= 1) stack.push(roots[i]);
	while (stack.length > 0) {
		const n = stack.pop()!;
		if (reached.has(nodeName(n))) continue;
		reached.add(nodeName(n));
		order.push(n);
		const edges = functionEdges(ls, n);
		for (let i = edges.length - 1; i >= 0; i -= 1) stack.push(edges[i]);
	}

	const kept: LinkNode[] = [];
	for (let ci: int32 = 0; ci < all.length; ci += 1) {
		for (let fi: int32 = 0; fi < all[ci].functions.length; fi += 1) {
			const n: LinkNode = { chunk: ci, local: fi };
			if (!reached.has(nodeName(n))) continue;
			ls.funcIndex.set(nodeName(n), kept.length as int32);
			kept.push(n);
		}
	}
	const functions: RaiserFunction[] = [];
	for (const n of kept) functions.push(linkFunction(ls, n, functionName(ls, n)));

	const diagnostics: CheckerError[] = [];
	const nativeDemands: Symbol[] = [];
	for (const n of order) {
		const fn = all[n.chunk].functions[n.local];
		for (const d of fn.diagnostics) if (!fn.inStd || !d.fatal) diagnostics.push(d);
		for (const sym of fn.nativeDemands) if (!nativeDemands.includes(sym)) nativeDemands.push(sym);
	}
	const covered = reportStdCalls(ls, order, diagnostics);
	for (const n of order) {
		const fn = all[n.chunk].functions[n.local];
		if (fn.inStd && !covered.has(nodeName(n))) for (const d of fn.diagnostics) if (d.fatal) diagnostics.push(d);
	}

	const linked = createRaiserModule("project", functions, ls.funcIndex.get(nodeName({ chunk: programAt, local: set.entry }))!);
	linked.globalCount = globalInit.length as int32;
	linked.globalInit = globalInit;
	for (const r of set.records) {
		linked.records.push({ name: r.name, init: r.init >= 0 ? ls.funcIndex.get(nodeName(resolveFunc(ls, programAt, r.init)))! : -1, requested: r.requested, hasTLA: r.hasTLA });
	}
	for (const e of set.exports) {
		linked.exports.push({ name: e.name, funcIdx: e.funcIdx >= 0 ? ls.funcIndex.get(nodeName(resolveFunc(ls, programAt, e.funcIdx)))! : -1, arity: e.arity, sinks: e.sinks, global: e.global >= 0 ? resolveGlobalSlot(ls, programAt, e.global) : -1 });
	}
	return { module: linked, diagnostics, nativeDemands };
}


class ChunkWriter {
	bytes: uint8[] = [];
}

function putByte(w: ChunkWriter, b: int32): void {
	w.bytes.push((b & 255) as uint8);
}

function putVar(w: ChunkWriter, value: int64): void {
	let v: uint64 = ((value << 1) ^ (value >> 63)) as uint64;
	while (v >= 128) {
		putByte(w, ((v & 127) | 128) as int32);
		v = v >> 7;
	}
	putByte(w, v as int32);
}

function putText(w: ChunkWriter, text: string): void {
	putVar(w, text.byteLength as int64);
	for (let i = 0; i < text.byteLength; i += 1) putByte(w, text.byteAt(i) as int32);
}

function putBool(w: ChunkWriter, b: boolean): void {
	putByte(w, b ? 1 : 0);
}

function putValue(w: ChunkWriter, v: RaiserValue): void {
	putByte(w, v.kind as int32);
	match (v.kind) {
		RaiserValueKind.Nil => {},
		RaiserValueKind.Int | RaiserValueKind.Bool => putVar(w, v.intVal),
		RaiserValueKind.Float => putVar(w, msFloat64Bits(v.floatVal)),
		RaiserValueKind.String => putText(w, constStringText(v)),
		_ => { throw new Error(`internal: a chunk constant of value kind ${v.kind as int32}`); },
	};
}

function putRef(w: ChunkWriter, r: RaiserChunkImport): void {
	putByte(w, r.kind as int32);
	putText(w, r.module);
	putText(w, r.symbol);
	putText(w, r.key);
}

function putCopyPlan(w: ChunkWriter, p: RaiserCopyPlan): void {
	putByte(w, p.kind as int32);
	putVar(w, p.names.length as int64);
	for (const n of p.names) putText(w, n);
	putVar(w, p.children.length as int64);
	for (const c of p.children) putVar(w, c as int64);
	putVar(w, p.discriminants.length as int64);
	for (const d of p.discriminants) putVar(w, d);
}

function putClassType(w: ChunkWriter, t: RaiserClassType): void {
	putText(w, t.name);
	putVar(w, t.depth as int64);
	putVar(w, t.display.length as int64);
	for (const id of t.display) putVar(w, id);
	putVar(w, t.fields.length as int64);
	for (let i = 0; i < t.fields.length; i += 1) {
		putText(w, t.fields[i]);
		putByte(w, t.kinds[i] as int32);
		putBool(w, i < t.cyclic.length && t.cyclic[i]);
		putBool(w, i < t.uncounted.length && t.uncounted[i]);
	}
	putVar(w, t.destroyFn as int64);
	putBool(w, t.ownedCycle);
}

function putFunction(w: ChunkWriter, fn: RaiserChunkFunction): void {
	const f = fn.source;
	putText(w, f.name);
	putText(w, fn.copyKey);
	putVar(w, f.arity as int64);
	putVar(w, f.regCount as int64);
	for (const c of f.classes) putByte(w, c as int32);
	const shape = f.callShape;
	putBool(w, shape != null);
	if (shape != null) {
		putVar(w, shape!.params.length as int64);
		for (const p of shape!.params) {
			putVar(w, p.words as int64);
			putBool(w, p.block);
		}
		putVar(w, shape!.result.words as int64);
		putBool(w, shape!.result.block);
	}
	putVar(w, f.inlineSites.length as int64);
	for (const site of f.inlineSites) {
		putText(w, site.name);
		putVar(w, site.parent as int64);
		putVar(w, site.callLine as int64);
	}
	putVar(w, f.code.length as int64);
	for (const inst of f.code) {
		putByte(w, inst.op as int32);
		putVar(w, inst.a as int64);
		putVar(w, inst.b as int64);
		putVar(w, inst.c as int64);
		putVar(w, inst.line as int64);
		putVar(w, inst.slot as int64);
		putVar(w, inst.site as int64);
	}
	putVar(w, f.constants.length as int64);
	for (const c of f.constants) putValue(w, c);
	putVar(w, f.routineRefs.length as int64);
	for (const r of f.routineRefs) putVar(w, r as int64);
	putVar(w, f.copyPlans.length as int64);
	for (const p of f.copyPlans) putCopyPlan(w, p);
	putVar(w, f.classTypes.length as int64);
	for (const t of f.classTypes) putClassType(w, t);
}

export function encodeRaiserChunk(chunk: RaiserChunk): uint8[] {
	const w = new ChunkWriter();
	putText(w, "RCK1");
	putText(w, chunk.id);
	putBool(w, chunk.library);
	putVar(w, chunk.init as int64);
	putVar(w, chunk.deinit as int64);
	putVar(w, chunk.classes.length as int64);
	for (const k of chunk.classes) putText(w, k);
	putVar(w, chunk.imports.length as int64);
	for (const r of chunk.imports) putRef(w, r);
	putVar(w, chunk.globalImports.length as int64);
	for (const r of chunk.globalImports) putRef(w, r);
	putVar(w, chunk.globals.length as int64);
	for (const g of chunk.globals) {
		putValue(w, g.init);
		putText(w, g.copyKey);
	}
	putVar(w, chunk.exports.length as int64);
	for (const e of chunk.exports) {
		putByte(w, e.kind as int32);
		putText(w, e.module);
		putText(w, e.symbol);
		putText(w, e.key);
		putVar(w, e.local as int64);
	}
	putVar(w, chunk.functions.length as int64);
	for (const fn of chunk.functions) putFunction(w, fn);
	return w.bytes;
}

export function encodeRaiserProgram(set: RaiserChunkSet): uint8[] {
	const w = new ChunkWriter();
	for (const b of encodeRaiserChunk(set.program)) w.bytes.push(b);
	putVar(w, set.entry as int64);
	putVar(w, set.records.length as int64);
	for (const r of set.records) {
		putText(w, r.name);
		putVar(w, r.init as int64);
		putVar(w, r.requested.length as int64);
		for (const q of r.requested) putVar(w, q as int64);
		putBool(w, r.hasTLA);
	}
	putVar(w, set.exports.length as int64);
	for (const e of set.exports) {
		putText(w, e.name);
		putVar(w, e.funcIdx as int64);
		putVar(w, e.arity as int64);
		putVar(w, e.sinks.length as int64);
		for (const s of e.sinks) putBool(w, s);
		putVar(w, e.global as int64);
	}
	return w.bytes;
}
