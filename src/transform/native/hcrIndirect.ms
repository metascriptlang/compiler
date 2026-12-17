import { Node, NodeKind, NodeFlag, ProgramData, ExportDeclData, DecoratedDeclData, ClassDeclData, InterfaceDeclData, StructDeclData, FunctionDeclData, BlockStmtData, IdentifierData, MemberExprData, NewExprData, ObjectLiteralData, CallExprData, Symbol, createNode, SymbolKind, Type, TypeKind } from "../../ast/node";
import { exportedFunctionOf } from "../../checker/decoratorHelpers";
import { isNrvoReturnType, hasGenericParams, createPtr, createStruct, spelled, voidType } from "../../checker/types";
import { hasFlag, SymbolFlag, RoutineFlag, routineFlagSet } from "../../checker/symbol";
import { CheckerContext, isGenericFn } from "../../checker/context";
import { mangledFunctionName, mangledGlobalName, isModuleGlobalVar, referenceName, mangleModuleName, buildModuleNameRoots, overloadAt, staticFieldCName, paramCName } from "../../codegen/c/names";
import { opCName, callOverloadWinner, hasNoRuntimeRepr, isOpenArrayParam, openArrayDataName, openArrayLenName } from "../../codegen/c/types";
import { hcrSignatureKey, hcrVariableKey } from "../../compiler/hcrAbi";
import { walkNode } from "../walker";
import { forEachChild } from "../../ast/visitor";
import { syntheticToken, makeHiddenDeref, makeTypedIdent, makeMember, makeCall, makeTypedIdentResolved, compilerProc } from "../util";
import { AliveSet, CEmissionFacts } from "../../codegen/c/context";
import { functionDeclIsAlive } from "../../checker/reachability";
import { hcrStorageDecl, hcrThreadSlot, makeEmitStmt } from "./hcrLift";
import { ctorRoutineOf } from "../../checker/ctorRoutine";

export struct HcrTypeLayout {
	name: string;
	subject: Type;
	byValue: boolean;
}

// Each class, interface and struct a module declares at its top level, the types whose layout decides a restart.
export function declaredTypeLayouts(program: Node | null): HcrTypeLayout[] {
	const layouts: HcrTypeLayout[] = [];
	if (program == null) return layouts;
	for (const stmt of (program.data as ProgramData).programStmts) {
		const layout = declaredTypeLayout(stmt);
		if (layout != null) layouts.push(layout);
	}
	return layouts;
}

export function declaredTypeLayout(stmt: Node): HcrTypeLayout | null {
	let decl = stmt;
	if (decl.kind == NodeKind.ExportDecl) {
		const exported = decl.data as ExportDeclData;
		if (exported.exportedDecl != null) decl = exported.exportedDecl;
	}
	let name = "";
	if (decl.kind == NodeKind.ClassDecl) name = (decl.data as ClassDeclData).className;
	else if (decl.kind == NodeKind.InterfaceDecl) name = (decl.data as InterfaceDeclData).interfaceName;
	else if (decl.kind == NodeKind.StructDecl) name = (decl.data as StructDeclData).interfaceName;
	if (name == "" || decl.resolvedSym == null || hasFlag(decl.resolvedSym, SymbolFlag.Anon)) return null;
	return { name, subject: decl.resolvedSym.symbolType, byValue: decl.kind == NodeKind.StructDecl };
}

export struct HcrIndirectModule {
	moduleId: string;
	modulePath: string;
	typeInfos: string[];
	typeKeys: string[];
	typeLayouts: HcrTypeLayout[];
	typeCounts: string[];
	boundNames: string[];
	imports: string[];
	beforeReload: string[];
	afterReload: string[];
}

export struct HcrVariableStorage {
	value: Type;
	pointer: Type;
}

export struct HcrStorageTable {
	voidPointer: Type;
	byBinding: HashMap<string, HcrVariableStorage>;
}

export function createHcrStorageTable(): HcrStorageTable {
	return { voidPointer: createPtr(voidType()), byBinding: new HashMap<string, HcrVariableStorage>() };
}

struct HcrImportedVariable { targetId: string; symbol: string; key: string; }

export function isStaticField(sym: Readonly<Symbol>): boolean {
	return sym.symbolKind == SymbolKind.Variable && hasFlag(sym, SymbolFlag.Static);
}

function readsModuleState(n: Node, sym: Symbol): boolean {
	if (n.kind == NodeKind.MemberExpr && isStaticField(sym)) return true;
	if (!isModuleGlobalVar(sym)) return false;
	if (n.kind != NodeKind.MemberExpr) return true;
	const baseSym = (n.data as MemberExprData).object.resolvedSym;
	return baseSym != null && baseSym.symbolKind == SymbolKind.Module;
}

function importedVariable(n: Node, own: HcrIndirectModule, modules: HcrIndirectModule[]): HcrImportedVariable | null {
	if (n.kind != NodeKind.Identifier && n.kind != NodeKind.MemberExpr) return null;
	const sym = n.resolvedSym;
	if (sym == null || !readsModuleState(n, sym)) return null;
	const target = moduleForPath(modules, sym.modulePath);
	if (target == null || target.moduleId == own.moduleId) return null;
	const symbol = isStaticField(sym)
		? staticFieldCName(buildModuleNameRoots(), sym)
		: mangledGlobalName(buildModuleNameRoots(), sym, referenceName(sym, referenceText(n)));
	return { targetId: target.moduleId, symbol, key: hcrVariableKey(sym) };
}

function storageId(own: HcrIndirectModule, v: HcrImportedVariable): string {
	return own.modulePath + "\n" + v.targetId + "\n" + v.symbol + "\n" + v.key;
}

export struct HcrStorageEntry {
	id: string;
	storage: HcrVariableStorage;
}

export function buildHcrStorage(table: HcrStorageTable, program: Node, own: HcrIndirectModule, modules: HcrIndirectModule[]): HcrStorageEntry[] {
	const added: HcrStorageEntry[] = [];
	if (program == null || program.kind != NodeKind.Program) return added;
	let slot: int32 = 0;
	for (const stmt of (program.data as ProgramData).programStmts) {
		walkNode(stmt, (n: Node): Node => {
			const v = importedVariable(n, own, modules);
			if (v == null) return n;
			const id = storageId(own, v);
			if (table.byBinding.has(id)) return n;
			slot += 1;
			const value = spelled(createStruct(`_ms_hcr_import_value${slot}`, ["value"], [n.resolvedSym!.symbolType], true));
			const storage: HcrVariableStorage = { value, pointer: createPtr(value) };
			table.byBinding.set(id, storage);
			added.push({ id, storage });
			return n;
		});
	}
	return added;
}

// Per module, the foreign ops its lowering binds: the C name and signature of each, sorted.
export function hcrForeignOpsByModule(aliveSet: Readonly<AliveSet>): HashMap<string, string[]> {
	const byModule = new HashMap<string, string[]>();
	for (const entry of aliveSet.foreignOps.data) {
		if (entry.hcode == 0) continue;
		const row = `${opCName(entry.key)}=${hcrSignatureKey(entry.key.symbolType)}`;
		for (const user of entry.value) {
			const rows = byModule.get(user);
			if (rows == null) byModule.set(user, [row]);
			else rows.push(row);
		}
	}
	for (const rows of byModule.values()) rows.sort();
	return byModule;
}

export struct HcrFunction {
	symbol: string;
	key: string;
	sourcePath: string;
	forwards: boolean;
}

export function hcrFunctions(program: Node, aliveSet: Readonly<AliveSet>, modulePath: string, facts: Readonly<CEmissionFacts>): HcrFunction[] {
	const functions: HcrFunction[] = [];
	const seen = new HashSet<string>();
	for (const stmt of (program.data as ProgramData).programStmts) {
		const fn = exportedFunctionOf(stmt);
		if (fn == null || !functionDeclIsAlive(aliveSet, modulePath, fn)) continue;
		const d = fn.data as FunctionDeclData;
		const sym = fn.resolvedSym;
		if (d.fnBody == null || routineFlagSet(d.fnFlags).has(RoutineFlag.Extern) || fn.nodeType == null || hasGenericParams(fn.nodeType) || isGenericFn(d.fnFlags)) continue;
		if (sym != null && (hasFlag(sym, SymbolFlag.ImportC) || hasFlag(sym, SymbolFlag.OverloadSig) || hasFlag(sym, SymbolFlag.CompileTime))) continue;
		const symbol = mangledFunctionName(buildModuleNameRoots(), sym, d.fnName, sym != null ? sym.overloadIdx : 0);
		if (ownedElsewhere(facts, symbol, modulePath) || seen.has(symbol)) continue;
		seen.add(symbol);
		functions.push({
			symbol,
			key: "f:" + hcrSignatureKey(sym != null ? sym.symbolType : fn.nodeType),
			sourcePath: sym != null ? sym.modulePath : "",
			forwards: sym != null && !hasFlag(sym, SymbolFlag.Anon),
		});
	}
	for (const stmt of (program.data as ProgramData).programStmts) {
		const op = stmt.kind == NodeKind.FunctionDecl ? stmt.resolvedSym : null;
		if (op == null || !aliveSet.foreignOps.has(op)) continue;
		const symbol = opCName(op);
		if (seen.has(symbol) || ownedElsewhere(facts, symbol, modulePath)) continue;
		seen.add(symbol);
		functions.push({
			symbol,
			key: "f:" + hcrSignatureKey(op.symbolType != null ? op.symbolType : stmt.nodeType),
			sourcePath: modulePath,
			forwards: true,
		});
	}
	return functions;
}

function ownedElsewhere(facts: Readonly<CEmissionFacts>, symbol: string, modulePath: string): boolean {
	const owner = facts.genericOwners.readonlyGet(symbol);
	return owner != null && owner != modulePath;
}

function moduleForPath(modules: HcrIndirectModule[], path: string): HcrIndirectModule | null {
	for (const module of modules) if (module.modulePath == path) return module;
	return null;
}

struct HcrOverloadWinners {
	callees: HashMap<Node, Symbol>;
	idxs: HashMap<Node, number>;
}

function overloadWinners(stmt: Node): HcrOverloadWinners {
	const winners: HcrOverloadWinners = { callees: new HashMap<Node, Symbol>(), idxs: new HashMap<Node, number>() };
	walkNode(stmt, (n: Node): Node => {
		if (n.kind != NodeKind.CallExpr || n.resolvedSym == null) return n;
		const winnerIdx = callOverloadWinner(n);
		if (winnerIdx < 0) return n;
		const callee = (n.data as CallExprData).callee;
		winners.callees.set(callee, overloadAt(n.resolvedSym!, winnerIdx));
		winners.idxs.set(callee, winnerIdx);
		return n;
	});
	return winners;
}

struct HcrImageName {
	sym: Symbol;
	shown: string;
	targetId: string;
	symbol: string;
	key: string;
	variable: HcrImportedVariable | null;
}

function imageNameOf(n: Node, own: HcrIndirectModule, modules: HcrIndirectModule[], owners: HashMap<string, string>, ownFunctions: HashSet<string>, winners: HcrOverloadWinners): HcrImageName | null {
	if (n.kind != NodeKind.Identifier && n.kind != NodeKind.MemberExpr && n.kind != NodeKind.NewExpr) return null;
	const constructed = n.kind == NodeKind.NewExpr ? (n.data as NewExprData).newCallee.resolvedSym : null;
	const winner = winners.callees.get(n);
	const sym = winner != null ? winner : n.kind == NodeKind.NewExpr ? constructorRoutineOfNew(n, constructed) : n.resolvedSym;
	if (sym == null) return null;
	const isVariable = constructed == null && readsModuleState(n, sym);
	if (n.kind == NodeKind.MemberExpr && !isVariable) {
		const baseSym = (n.data as MemberExprData).object.resolvedSym;
		if (baseSym == null || baseSym.symbolKind != SymbolKind.Module) return null;
	}
	const shown = constructed != null ? constructed.name : sym.name;
	if (isVariable) {
		const v = importedVariable(n, own, modules);
		if (v == null) return null;
		return { sym, shown, targetId: v.targetId, symbol: v.symbol, key: v.key, variable: v };
	}
	const text = constructed != null ? sym.name : referenceText(n);
	const symbol = mangledFunctionName(buildModuleNameRoots(), sym, referenceName(sym, text), winner != null ? winners.idxs.get(n)! : sym.overloadIdx);
	if (sym.symbolKind != SymbolKind.Function || ownFunctions.has(symbol)) return null;
	const owner = owners.get(symbol);
	if (owner == null || owner == own.moduleId) return null;
	return { sym, shown, targetId: owner, symbol, key: "f:" + hcrSignatureKey(sym.symbolType), variable: null };
}

export struct HcrCoreImageUse {
	name: string;
	imagePath: string;
	line: int32;
	column: int32;
}

struct HcrCoreScan {
	own: HcrIndirectModule;
	modules: HcrIndirectModule[];
	owners: HashMap<string, string>;
	aliveSet: Readonly<AliveSet>;
	winners: HcrOverloadWinners;
	noFunctions: HashSet<string>;
	seen: HashSet<string>;
	uses: HcrCoreImageUse[];
}

export function coreUsesOfImages(program: Node, modulePath: string, modules: HcrIndirectModule[], owners: HashMap<string, string>, aliveSet: Readonly<AliveSet>): HcrCoreImageUse[] {
	let scan: HcrCoreScan = {
		own: { moduleId: "", modulePath, typeInfos: [], typeKeys: [], typeLayouts: [], typeCounts: [], boundNames: [], imports: [], beforeReload: [], afterReload: [] },
		modules, owners, aliveSet,
		winners: { callees: new HashMap<Node, Symbol>(), idxs: new HashMap<Node, number>() },
		noFunctions: new HashSet<string>(),
		seen: new HashSet<string>(),
		uses: [],
	};
	for (const stmt of (program.data as ProgramData).programStmts) {
		const emitted = emittedDeclOf(stmt);
		if (emitted == null) continue;
		if (emitted.kind == NodeKind.FunctionDecl && !functionDeclIsAlive(aliveSet, modulePath, emitted)) continue;
		scan.winners = overloadWinners(stmt);
		scanCoreNode(scan, emitted);
	}
	return scan.uses;
}

function emittedDeclOf(stmt: Node): Node | null {
	let node: Node | null = stmt;
	while (node != null && (node.kind == NodeKind.ExportDecl || node.kind == NodeKind.DecoratedDecl)) {
		node = node.kind == NodeKind.ExportDecl ? (node.data as ExportDeclData).exportedDecl : (node.data as DecoratedDeclData).decoratedNode;
	}
	if (node == null) return null;
	match (node.kind) {
		NodeKind.ImportDecl | NodeKind.TypeAliasDecl | NodeKind.MacroDecl | NodeKind.TestDecl => { return null; },
		_ => { return node; },
	};
}

function namesImageRoutine(scan: HcrCoreScan, sym: Readonly<Symbol>): boolean {
	return !hasFlag(sym, SymbolFlag.GeneratedOp) && moduleForPath(scan.modules, sym.modulePath) != null;
}

function scanCoreNode(scan: HcrCoreScan, n: Node): void {
	forEachChild(n, (child: Node): void => { scanCoreNode(scan, child); });
	let name = "";
	let targetId = "";
	const closed = n.kind == NodeKind.ObjectLiteral ? closureFunction(n) : null;
	if (closed != null) {
		const sym = closed.resolvedSym;
		const owner = scan.owners.get(mangledFunctionName(buildModuleNameRoots(), sym, referenceName(sym, referenceText(closed)), sym.overloadIdx));
		if (owner != null && namesImageRoutine(scan, sym!)) {
			name = sym.name;
			targetId = owner;
		}
	} else {
		const named = imageNameOf(n, scan.own, scan.modules, scan.owners, scan.noFunctions, scan.winners);
		if (named != null && (named.variable != null || namesImageRoutine(scan, named.sym))) {
			name = named.shown;
			targetId = named.targetId;
		}
	}
	if (name == "") return;
	let imagePath = "";
	for (const module of scan.modules) if (module.moduleId == targetId) imagePath = module.modulePath;
	if (scan.seen.has(imagePath + "\n" + name)) return;
	scan.seen.add(imagePath + "\n" + name);
	scan.uses.push({ name, imagePath, line: n.location.line, column: n.location.column });
}

export function lowerHcrIndirection(
	program: Node,
	own: HcrIndirectModule,
	modules: HcrIndirectModule[],
	owners: HashMap<string, string>,
	aliveSet: Readonly<AliveSet>,
	facts: Readonly<CEmissionFacts>,
	storageTable: HcrStorageTable,
	cc: CheckerContext,
): Node {
	if (program == null || program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const loc = program.location;
	const functions = hcrFunctions(program, aliveSet, own.modulePath, facts);
	const ownFunctions = new HashSet<string>();
	for (const fn of functions) ownFunctions.add(fn.symbol);
	const emitted: Node[] = [makeEmitStmt("/*INCLUDESECTION*/#include \"runtime/hcr.h\"", loc)];
	const registrations: Node[] = [];
	const selfCells = new HashMap<string, string>();
	const entries = new HashMap<string, string>();
	let selfSlot: int32 = 0;
	let published = "";
	for (const fn of functions) {
		published = published + `${cString(fn.symbol)}, ${cString(fn.key)}, `;
		const register = `msHcrRegisterFunction(${cString(own.moduleId)}, ${cString(fn.symbol)}, ${cString(fn.key)}, (void*)&${fn.symbol}, ${fn.forwards ? 1 : 0})`;
		if (!fn.forwards) {
			registrations.push(makeEmitStmt(`/*DATINITSECTION*/  ${register};`, loc));
			continue;
		}
		const cell = `_ms_hcr_self_${mangleModuleName(buildModuleNameRoots(), own.modulePath)}_${selfSlot}`;
		selfSlot += 1;
		selfCells.set(fn.symbol, cell);
		emitted.push(makeEmitStmt(`/*VARSECTION*/static MsHcrCell* ${cell};`, loc));
		registrations.push(makeEmitStmt(`/*DATINITSECTION*/  ${cell} = ${register};`, loc));
	}
	emitted.push(makeEmitStmt(`MS_HCR_EXPORT const char* HcrModuleId000(void) { return ${cString(own.moduleId)}; }`, loc));
	emitted.push(makeEmitStmt(`MS_HCR_EXPORT const char* const* HcrFunctions000(void) { static const char* const symbols[] = { ${published}NULL }; return symbols; }`, loc));
	emitted.push(makeEmitStmt(typeKeysFunction(own), loc));
	if (own.beforeReload.length > 0) emitted.push(makeEmitStmt(handlerFunction("HcrBeforeReload000", own.beforeReload), loc));
	if (own.afterReload.length > 0) emitted.push(makeEmitStmt(handlerFunction("HcrAfterReload000", own.afterReload), loc));

	const bound = new HashMap<string, string>();
	const storageTypes = new HashMap<string, HcrVariableStorage>();
	let bindings = "";
	let bindSlot: int32 = 0;
	const foreignOps: string[] = [];
	const foreignOpKeys = new HashMap<string, string>();
	const foreignOpSymbols = new HashMap<string, Readonly<Symbol>>();
	for (const entry of aliveSet.foreignOps.data) {
		if (entry.hcode == 0 || !entry.value.includes(own.modulePath)) continue;
		const op = entry.key;
		const symbol = opCName(op);
		if (ownFunctions.has(symbol) || foreignOpKeys.has(symbol)) continue;
		foreignOps.push(symbol);
		foreignOpKeys.set(symbol, "f:" + hcrSignatureKey(op.symbolType));
		foreignOpSymbols.set(symbol, op);
	}
	foreignOps.sort();
	for (const symbol of foreignOps) {
		const owner = owners.get(symbol);
		if (owner == null || owner == own.moduleId) continue;
		if (!own.imports.includes(owner)) own.imports.push(owner);
		const key = foreignOpKeys.get(symbol)!;
		const id = owner + "\n" + symbol + "\n" + key;
		if (bound.has(id)) continue;
		const pointer = `_ms_hcr_bind_${mangleModuleName(buildModuleNameRoots(), own.modulePath)}_${bindSlot}`;
		bindSlot += 1;
		bound.set(id, pointer);
		bindings = bindings + `${cString(owner)}, ${cString(symbol)}, ${cString(key)}, `;
		emitted.push(makeEmitStmt(`/*VARSECTION*/static MsHcrCell* ${pointer};`, loc));
		emitted.push(makeEmitStmt(
			`/*DATINITSECTION*/  ${pointer} = msHcrBind(${cString(owner)}, ${cString(symbol)}, ${cString(key)});`,
			loc,
		));
		const op = foreignOpSymbols.get(symbol)!;
		const fnType = op.symbolType;
		const arity = fnType.typeChildren != null ? fnType.typeChildren.length : 0;
		if (fnType.typeReturn != null && fnType.typeReturn.kind == TypeKind.Void && (arity == 1 || arity == 2)) {
			const wrapper = `${pointer}_entry`;
			const params = arity == 1 ? "void* self" : "void* self, void* other";
			const args = arity == 1 ? "self" : "self, other";
			const proc = arity == 1 ? "void(*)(void*)" : "void(*)(void*, void*)";
			emitted.push(makeEmitStmt(`/*VARSECTION*/static void ${wrapper}(${params}) { ((${proc})${pointer}->current)(${args}); }`, loc));
			emitted.push(makeEmitStmt(`/*VARSECTION*/#define ${symbol} ${wrapper}`, loc));
		} else {
			emitted.push(makeEmitStmt(`/*VARSECTION*/#define ${symbol} ((__typeof__(&${symbol}))${pointer}->current)`, loc));
		}
	}
	for (let i = 0; i < pd.programStmts.length; i += 1) {
		const fn = exportedFunctionOf(pd.programStmts[i]);
		if (fn != null) {
			const sym = fn.resolvedSym;
			const data = fn.data as FunctionDeclData;
			const symbol = mangledFunctionName(buildModuleNameRoots(), sym, data.fnName, sym != null ? sym.overloadIdx : 0);
			if (!ownFunctions.has(symbol)) continue;
			const cell = selfCells.get(symbol);
			if (cell != null) forwardToCurrent(fn, symbol, cell);
		}
		const winners = overloadWinners(pd.programStmts[i]);
		pd.programStmts[i] = walkNode(pd.programStmts[i], (n: Node): Node => {
			if (n.kind == NodeKind.ObjectLiteral) {
				const target = closureFunction(n);
				if (target == null) return n;
				const sym = target.resolvedSym;
				const symbol = mangledFunctionName(buildModuleNameRoots(), sym, referenceName(sym, referenceText(target)), sym.overloadIdx);
				let cell = selfCells.get(symbol);
				if (cell == null) {
					const owner = owners.get(symbol);
					if (owner == null || owner == own.moduleId) return n;
					cell = bound.get(owner + "\n" + symbol + "\nf:" + hcrSignatureKey(sym.symbolType));
					if (cell == null) throw new Error(`internal: '${owner}::${symbol}' taken as a value without an HCR binding`);
				}
				const value = `${cell}_value`;
				if (!entries.has(cell)) {
					entries.set(cell, value);
					emitted.push(makeEmitStmt(`/*VARSECTION*/#define ${value} (msHcrFunctionValue(${cell}))`, loc));
				}
				(n.data as ObjectLiteralData).properties[0] = makeTypedIdent(value, target.nodeType, target.location);
				return n;
			}
			const named = imageNameOf(n, own, modules, owners, ownFunctions, winners);
			if (named == null) return n;
			const sym = named.sym;
			const isVariable = named.variable != null;
			const targetId = named.targetId;
			const symbol = named.symbol;
			const key = named.key;
			const variableStorageId = isVariable ? storageId(own, named.variable!) : "";
			if (!own.imports.includes(targetId)) own.imports.push(targetId);
			const id = targetId + "\n" + symbol + "\n" + key;
			const cachedPointer = bound.get(id);
			const pointer = cachedPointer != null ? cachedPointer : `_ms_hcr_bind_${mangleModuleName(buildModuleNameRoots(), own.modulePath)}_${bindSlot}`;
			if (cachedPointer == null) {
				bindSlot += 1;
				bound.set(id, pointer);
				bindings = bindings + `${cString(targetId)}, ${cString(symbol)}, ${cString(key)}, `;
				if (isVariable) {
					const storage = storageTable.byBinding.get(variableStorageId);
					if (storage == null) throw new Error(`internal: HCR bind slot ${bindSlot} for '${targetId}::${symbol}' has no storage type built before emission`);
					storageTypes.set(id, storage);
					const bind = hasFlag(sym, SymbolFlag.ThreadLocal) ? "msHcrBindThreadVariable" : "msHcrBind";
					emitted.push(hcrStorageDecl(storage.value, loc));
					emitted.push(makeEmitStmt(`/*VARSECTION*/static MsHcrCell* ${pointer};`, loc));
					emitted.push(makeEmitStmt(
						`/*DATINITSECTION*/  ${pointer} = ${bind}(${cString(targetId)}, ${cString(symbol)}, ${cString(key)});`,
						loc,
					));
				} else {
					emitted.push(makeEmitStmt(`/*VARSECTION*/static MsHcrCell* ${pointer};`, loc));
					emitted.push(makeEmitStmt(
						`/*DATINITSECTION*/  ${pointer} = msHcrBind(${cString(targetId)}, ${cString(symbol)}, ${cString(key)});`,
						loc,
					));
					emitted.push(makeEmitStmt(`/*VARSECTION*/#define ${symbol} ((__typeof__(&${symbol}))${pointer}->current)`, loc));
					own.boundNames.push(symbol);
				}
			}
			if (!isVariable) return n;
			const storage = storageTypes.get(id);
			if (storage == null) throw new Error(`internal: missing HCR storage type for '${targetId}::${symbol}'`);
			let cast: Node;
			if (hasFlag(sym, SymbolFlag.ThreadLocal)) {
				cast = hcrThreadSlot(pointer, storage.value, storage.pointer, storageTable.voidPointer, n.location, cc);
			} else {
				const raw = makeCall(makeTypedIdentResolved(compilerProc(cc, "msHcrVariableStorage"), null, n.location), [makeTypedIdent(pointer, storageTable.voidPointer, n.location)], n.location);
				raw.nodeType = storageTable.voidPointer;
				cast = createNode(NodeKind.TypeAssertion, { asExpr: raw, asType: storage.value.typeName }, syntheticToken(n.location));
				cast.nodeType = storage.pointer;
			}
			const value = makeMember(makeHiddenDeref(cast, n.location), "value", n.location);
			value.nodeType = n.nodeType != null ? n.nodeType : sym.symbolType;
			return value;
		});
	}
	let imports = "";
	for (const id of own.imports) imports = imports + cString(id) + ", ";
	emitted.push(makeEmitStmt(`MS_HCR_EXPORT const char* const* HcrImports000(void) { static const char* const imports[] = { ${imports}NULL }; return imports; }`, loc));
	emitted.push(makeEmitStmt(`MS_HCR_EXPORT const char* const* HcrBindings000(void) { static const char* const bindings[] = { ${bindings}NULL }; return bindings; }`, loc));
	for (const stmt of pd.programStmts) emitted.push(stmt);
	for (const stmt of registrations) emitted.push(stmt);
	pd.programStmts = emitted;
	return program;
}

// Codegen calls the routine the checker picked for the `new` (a constructor variant has its own
// C name); only a `new` the checker left without one runs the class's implementation.
function constructorRoutineOfNew(n: Node, classSym: Symbol | null): Symbol | null {
	const picked = n.resolvedSym;
	if (picked == null) return constructorInitOf(classSym);
	if (picked.symbolKind != SymbolKind.Function) throw new Error(`internal: the 'new' at ${n.location.line}:${n.location.column} resolved to a ${picked.symbolKind}, not a constructor routine`);
	return picked;
}

function constructorInitOf(classSym: Symbol | null): Symbol | null {
	if (classSym == null) return null;
	return ctorRoutineOf(classSym);
}

function referenceText(n: Node): string {
	return n.kind == NodeKind.Identifier ? (n.data as IdentifierData).name : (n.data as MemberExprData).property;
}

export function closureFunction(n: Node): Node | null {
	if (!n.flags.has(NodeFlag.Closure)) return null;
	const values = (n.data as ObjectLiteralData).properties;
	if (values.length != 2 || values[1].kind != NodeKind.NullLiteral) return null;
	const target = values[0];
	const sym = target.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Function) return null;
	if (target.kind == NodeKind.Identifier) return target;
	if (target.kind != NodeKind.MemberExpr) return null;
	const baseSym = (target.data as MemberExprData).object.resolvedSym;
	return baseSym != null && baseSym.symbolKind == SymbolKind.Module ? target : null;
}

function forwardToCurrent(fn: Node, symbol: string, cell: string): void {
	const d = fn.data as FunctionDeclData;
	const fnType = fn.nodeType;
	if (d.fnBody == null || d.fnBody.kind != NodeKind.BlockStmt || fnType == null || fnType.kind != TypeKind.Function) {
		throw new Error(`internal: HCR function '${symbol}' has no body or function type to forward from`);
	}
	const nrvo = isNrvoReturnType(fnType.typeReturn, fnType);
	const args: string[] = nrvo ? ["__result"] : [];
	for (let i = 0; i < d.params.length; i += 1) {
		const paramType = i < fnType.typeChildren.length ? fnType.typeChildren[i] : null;
		if (hasNoRuntimeRepr(paramType)) continue;
		const name = paramCName(d.params[i], i);
		if (isOpenArrayParam(paramType)) {
			args.push(openArrayDataName(name));
			args.push(openArrayLenName(name));
		} else {
			args.push(name);
		}
	}
	const call = `((__typeof__(&${symbol}))${cell}->current)(${args.join(", ")})`;
	const returnsValue = !nrvo && fnType.typeReturn != null && fnType.typeReturn.kind != TypeKind.Void;
	const forward = returnsValue ? `return ${call};` : `{ ${call}; return; }`;
	const block = d.fnBody.data as BlockStmtData;
	const statements: Node[] = [makeEmitStmt(`if (msHcrMoved(${cell}, (void*)&${symbol})) ${forward}`, fn.location)];
	for (const stmt of block.statements) statements.push(stmt);
	block.statements = statements;
}

function handlerFunction(entry: string, handlers: string[]): string {
	let prototypes = "";
	let calls = "";
	for (const handler of handlers) {
		prototypes = prototypes + `MS_HCR_EXPORT void ${handler}(void); `;
		calls = calls + `${handler}(); if (msErrTake()) return 1; `;
	}
	return `${prototypes}MS_HCR_EXPORT int32_t ${entry}(void) { ${calls}return 0; }`;
}

function typeKeysFunction(own: HcrIndirectModule): string {
	let entries = "";
	for (const entry of own.typeKeys) entries = entries + `${cString(entry)}, `;
	let counts = "";
	for (const entry of own.typeCounts) counts = counts + `${cString(entry)}, `;
	return `MS_HCR_EXPORT const char* const* HcrTypeKeys000(void) { static const char* const keys[] = { ${entries}NULL }; return keys; } `
		+ `MS_HCR_EXPORT const char* const* HcrTypeCounts000(void) { static const char* const counts[] = { ${counts}NULL }; return counts; }`;
}

function cString(value: string): string {
	let out = "\"";
	for (let i = 0; i < value.length; i += 1) {
		const ch = value.charAt(i);
		if (ch == "\\" || ch == "\"") out = out + "\\";
		out = out + ch;
	}
	return out + "\"";
}

