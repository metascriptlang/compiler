import { stmtsOf } from "./unitsInCheck";
import { ModuleGraph, ImportEntry } from "../module/graph";
import { Node, NodeKind, NodeFlag, Symbol, SymbolKind, ImportDeclData, ExportDeclData, Type, TypeKind } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { lookupModuleCtx, lookupModuleProgram, declaresInstanceHooks } from "./instantiate";
import { CheckerContext, findExportedSymbol } from "./context";
import { lookupSymbol } from "./symbol";
import { flowTally } from "../compiler/flows";
import { createStruct } from "./types";

interface RuntimeUse {
	syms: HashSet<Symbol>;
	modules: HashSet<string>;
}

export interface KeptRuntimeUse {
	program: Node;
	use: RuntimeUse;
}

// A module the build did not check again keeps its checked tree, so the use read from that tree stands.
function runtimeUseKept(program: Node, modulePath: string, kept: HashMap<string, KeptRuntimeUse> | null, rechecked: HashSet<string> | null): RuntimeUse {
	const held = kept != null ? kept.get(modulePath) : null;
	if (held != null && held.program == program && rechecked != null && !rechecked.has(modulePath)) return held.use;
	flowTally("typeOnly.walked", 1);
	const use = runtimeUseOf(program, modulePath);
	if (kept != null) kept.set(modulePath, { program, use });
	return use;
}

function runtimeUseOf(program: Node, modulePath: string): RuntimeUse {
	const use: RuntimeUse = { syms: new HashSet<Symbol>(), modules: new HashSet<string>() };
	const visit = (n: Node): void => {
		const sym = n.resolvedSym;
		if (sym != null) {
			use.syms.add(sym);
			if (sym.modulePath != "" && sym.modulePath != modulePath && runsCodeOf(sym)) use.modules.add(sym.modulePath);
		}
		forEachChild(n, visit);
	};
	visit(program);
	return use;
}

function runsCodeOf(sym: Symbol): boolean {
	return !namesOnlyAType(sym) && sym.symbolKind != SymbolKind.Property;
}

function namesOnlyAType(sym: Symbol): boolean {
	const k = sym.symbolKind;
	return k == SymbolKind.Interface || k == SymbolKind.TypeAlias || k == SymbolKind.Struct;
}

function elidableBinding(sym: Symbol | null, use: RuntimeUse, reexport: boolean, reach: HookReach): boolean {
	if (sym == null) return false;
	if (reexport) return namesOnlyAType(sym) && !reachesUserHook(sym.symbolType, reach);
	if (use.syms.has(sym)) return false;
	const k = sym.symbolKind;
	if (k == SymbolKind.Module) return true;
	return (namesOnlyAType(sym) || k == SymbolKind.Class) && !reachesUserHook(sym.symbolType, reach);
}

interface HookReach {
	known: HashMap<Type, boolean>;
	open: HashSet<Type>;
}

enum Reach { No, Yes, CutAtOpenType }

let _hookSearchVisits = 0;

function reachesUserHook(t: Type, reach: HookReach): boolean {
	const answer = reachFrom(t, reach) == Reach.Yes;
	reach.known.set(t, answer);
	return answer;
}

function reachFrom(t: Type | null, reach: HookReach): Reach {
	if (t == null || t.kind == TypeKind.Function || t.kind == TypeKind.Ptr) return Reach.No;
	const known = reach.known.get(t);
	if (known != null) return known ? Reach.Yes : Reach.No;
	if (reach.open.has(t)) return Reach.CutAtOpenType;
	_hookSearchVisits += 1;
	if (ownsUserHook(t)) {
		reach.known.set(t, true);
		return Reach.Yes;
	}
	reach.open.add(t);
	let result = Reach.No;
	const parts: (Type | null)[] = [t.typeReturn, t.typeExtra];
	for (const c of t.typeChildren) parts.push(c);
	for (const part of parts) {
		const r = reachFrom(part, reach);
		if (r == Reach.Yes) {
			result = Reach.Yes;
			break;
		}
		if (r == Reach.CutAtOpenType) result = Reach.CutAtOpenType;
	}
	reach.open.delete(t);
	if (result != Reach.CutAtOpenType) reach.known.set(t, result == Reach.Yes);
	return result;
}

function ownsUserHook(t: Type): boolean {
	for (const op of t.attachedOps) if (op != null) return true;
	return t.sym != null && declaresInstanceHooks(t.sym);
}

function runsImplicitCode(program: Node): boolean {
	for (const stmt of stmtsOf(program)) {
		let decl = stmt;
		if (decl != null && decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
		if (decl == null) continue;
		if (decl.kind == NodeKind.MacroDecl && decl.flags.has(NodeFlag.Converter)) return true;
	}
	return false;
}

interface ImportSite {
	decl: Node;
	reexport: boolean;
}

function importsOf(program: Node): ImportSite[] {
	const decls: ImportSite[] = [];
	for (const stmt of stmtsOf(program)) {
		if (stmt == null) continue;
		if (stmt.kind == NodeKind.ImportDecl) decls.push({ decl: stmt, reexport: false });
		if (stmt.kind == NodeKind.ExportDecl) {
			const inner = (stmt.data as ExportDeclData).exportedDecl;
			if (inner != null && inner.kind == NodeKind.ImportDecl) decls.push({ decl: inner, reexport: true });
		}
	}
	return decls;
}

function sameBindings(entry: ImportEntry, d: ImportDeclData): boolean {
	return entry.sourceSpecifier == d.importSource && entry.names.join(",") == d.importNames.join(",") && entry.aliases.join(",") == d.importAliases.join(",");
}

function typeOnlyEntry(entry: ImportEntry, reexport: boolean, ctx: CheckerContext, use: RuntimeUse, stdPath: string, implicit: HashMap<string, boolean>, reach: HookReach): boolean {
	if (entry.dynamic || entry.names.length == 0) return false;
	if (entry.aliases.length == 1 && entry.aliases[0] == "*") return false;
	if (stdPath != "" && entry.sourcePath.startsWith(stdPath)) return false;
	const target = lookupModuleProgram(entry.sourcePath);
	if (target == null) return false;
	if (!implicit.has(entry.sourcePath)) implicit.set(entry.sourcePath, runsImplicitCode(target));
	if (implicit.get(entry.sourcePath)) return false;
	for (let i = 0; i < entry.names.length; i += 1) {
		const bound = entry.names[i] == "*" ? lookupSymbol(ctx.table, entry.aliases[i]) : null;
		const exported = findExportedSymbol(ctx.exportRegistry, entry.sourcePath, entry.names[i]);
		const sym = bound ?? (exported != null ? exported.sym : null);
		if (!elidableBinding(sym, use, reexport, reach)) return false;
	}
	return true;
}

export function markTypeOnlyImports(graph: ModuleGraph, stdPath: string, kept: HashMap<string, KeptRuntimeUse> | null = null, rechecked: HashSet<string> | null = null): void {
	const implicit = new HashMap<string, boolean>();
	const reach: HookReach = { known: new HashMap<Type, boolean>(), open: new HashSet<Type>() };
	for (const mod of graph.modules) {
		mod.runtimeDeps = [];
		for (let i = 0; i < mod.imports.length; i += 1) mod.imports[i].typeOnly = false;
		if (stdPath != "" && mod.path.startsWith(stdPath)) continue;
		const program = lookupModuleProgram(mod.path);
		const ctx = lookupModuleCtx(mod.path);
		if (program == null || ctx == null) continue;
		const use = runtimeUseKept(program, mod.path, kept, rechecked);
		const dynamicTargets: string[] = [];
		for (const entry of mod.imports) if (entry.dynamic) dynamicTargets.push(entry.sourcePath);
		for (const path of use.modules) if (!dynamicTargets.includes(path)) mod.runtimeDeps.push(path);
		const decls = importsOf(program);
		for (let i = 0; i < mod.imports.length; i += 1) {
			const entry = mod.imports[i];
			const sites: Node[] = [];
			let reexport = false;
			for (const site of decls) {
				if (!sameBindings(entry, site.decl.data as ImportDeclData)) continue;
				sites.push(site.decl);
				if (site.reexport) reexport = true;
			}
			if (!typeOnlyEntry(entry, reexport, ctx, use, stdPath, implicit, reach)) continue;
			mod.imports[i].typeOnly = true;
			for (const decl of sites) decl.flags = decl.flags.incl(NodeFlag.TypeOnlyImport);
		}
	}
	flowTally("typeOnly.reachVisits", _hookSearchVisits);
	_hookSearchVisits = 0;
}

test "a hook search visits each type a value holds once, however densely the types hold each other" {
	const n = 8;
	const types: Type[] = [];
	for (let i = 0; i < n; i += 1) types.push(createStruct(`T${i}`, [], [], false));
	for (const t of types) for (const u of types) t.typeChildren.push(u);
	const reach: HookReach = { known: new HashMap<Type, boolean>(), open: new HashSet<Type>() };
	_hookSearchVisits = 0;
	assert !reachesUserHook(types[0], reach);
	assert _hookSearchVisits <= n, `${_hookSearchVisits} visits of ${n} types`;
	_hookSearchVisits = 0;
	for (const t of types) assert !reachesUserHook(t, reach);
	assert _hookSearchVisits == 0, `${_hookSearchVisits} visits after every type was searched`;
	_hookSearchVisits = 0;
}
