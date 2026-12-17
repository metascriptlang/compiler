// Module Graph — core data structures for compilation

import { Node, Symbol } from "../ast/node";
import { DispatchRegistry, createDispatchRegistry } from "../checker/dispatchRegistry";
import { System } from "../utils/system";
import { addHeaderFacts } from "./cimport/emit";

// ===== Module State Machine =====

export enum ModuleState {
	Unloaded,   // not yet loaded
	Loading,    // in progress (for circular import detection)
	Parsed,     // AST available, imports not yet resolved
	Ready,      // fully loaded, imports resolved
}

// ===== Module Error (structured) =====
// Preserves line/col/severity from checker for rich error formatting.

export enum ErrorSeverity {
	Error,
	Warning,
}

export interface ModuleError {
	message: string;
	line: int32;        // 1-based, 0 = unknown
	column: int32;      // 0-based, 0 = unknown
	severity: ErrorSeverity;
}

export function createModuleError(message: string, line: int32, column: int32, severity: ErrorSeverity): ModuleError {
	return { message, line, column, severity };
}

// ===== Import Entry =====

export interface ImportEntry {
	names: string[];           // imported symbol names
	aliases: string[];         // local alias names (1:1 with names)
	sourcePath: string;        // resolved absolute path of source module
	sourceSpecifier: string;   // original import specifier (for diagnostics)
	dynamic: boolean;
	typeOnly: boolean;
}

// A module's parse: its tree and the imports the parser saw, unresolved (sourcePath ""). A check that
// takes the tree names itself in consumedBy; the imports stay readable after that.
export interface ParsedModule {
	program: Node;
	imports: ImportEntry[];
	consumedBy: string;
}

// ===== Module =====

export class Module {
	path: string;              // absolute file path (canonical key)
	rawSource: string;         // source text as read; a C header's is its translation
	source: string;            // source text the checker parses
	program: Node | null;      // the loader's parse of `source`, until the check adopts it
	parsedImports: ImportEntry[]; // the imports the parser saw in `program`, unresolved (sourcePath "")
	state: ModuleState;        // loading state machine
	exportNames: string[];     // names of exported symbols (for lookup)
	imports: ImportEntry[];    // resolved import dependencies
	runtimeDeps: string[];
	errors: ModuleError[];     // per-module errors (structured)
	stdPrelude: boolean;
	preludeSpecifier: string;
	extraPrelude: boolean;
}

// ===== Circular Dependency Info =====
// Reference parallel implementation: records cycle for warnings.

export class CircularDep {
	fromPath: string;    // module that triggered the circular import
	toPath: string;      // module being imported (already on import stack)
	cycle: string[];     // full cycle path (for diagnostics)
	importLine: int32;  // line of the import declaration (1-indexed, 0 if unknown)
	importNames: string[]; // names being imported
}

// ===== Module Graph =====

export class ModuleGraph {
	dispatchRegistry: DispatchRegistry;
	modules: Module[];         // all loaded modules
	modulePaths: string[];     // parallel: absolute paths (for lookup)
	moduleIndex: HashMap<string, int32>;
	loadOrder: string[];       // topological order for checking
	roots: string[];           // modules loaded from outside any import, in load order
	importStack: string[];     // current loading stack (cycle detection)
	errors: string[];          // graph-level errors
	circularDeps: CircularDep[];  // detected circular imports (for LSP warnings)
	headerShapes: HashMap<string, string>;  // C header path -> "<hash of its declarations>\t<header that read it first>"
	system: System | null;     // what the compile that loaded this graph reads through: an embedder's sandbox, or null for the machine
	wasmGlueModule: string;
	wasmHalfEntry: string;
	wasmHalfUninitialized: HashSet<Symbol>;
	cycles: HashMap<string, HashSet<string>>;  // module path -> the modules of its import cycle, as of `cyclesAt` modules
	cyclesAt: int32;
}

// ===== Constructors =====

export function createModuleGraph(dispatchRegistry: DispatchRegistry = createDispatchRegistry()): ModuleGraph {
	return {
		dispatchRegistry,
		modules: [],
		modulePaths: [],
		moduleIndex: new HashMap<string, int32>(),
		loadOrder: [],
		roots: [],
		importStack: [],
		errors: [],
		circularDeps: [],
		headerShapes: new HashMap<string, string>(),
		system: null,
		wasmGlueModule: "",
		wasmHalfEntry: "",
		wasmHalfUninitialized: new HashSet<Symbol>(),
		cycles: new HashMap<string, HashSet<string>>(),
		cyclesAt: 0,
	};
}

export function createModule(path: string): Module {
	return {
		path,
		rawSource: "",
		source: "",
		program: null,
		parsedImports: [],
		state: ModuleState.Unloaded,
		exportNames: [],
		imports: [],
		runtimeDeps: [],
		errors: [],
		stdPrelude: false,
		preludeSpecifier: "",
		extraPrelude: false,
	};
}

export function createImportEntry(names: string[], aliases: string[], sourcePath: string, sourceSpecifier: string, dynamic: boolean = false): ImportEntry {
	return { names, aliases, sourcePath, sourceSpecifier, dynamic, typeOnly: false };
}

// A check's registry takes over from the graph's own, with what loading the graph's headers put there.
export function setDispatchRegistry(graph: ModuleGraph, registry: DispatchRegistry): void {
	if (graph.dispatchRegistry != registry) addHeaderFacts(registry.headers, graph.dispatchRegistry.headers);
	graph.dispatchRegistry = registry;
}

// ===== Module Lookup =====

export function findModule(graph: ModuleGraph, path: string): Module {
	const idx = findModuleIndex(graph, path);
	if (idx >= 0) return graph.modules[idx];
	return null as unknown as Module;
}

export function findModuleIndex(graph: ModuleGraph, path: string): int32 {
	if (graph.moduleIndex.size != graph.modulePaths.length) {
		const held = graph.moduleIndex.size;
		const count = graph.modulePaths.length;
		throw new Error(`internal: module index holds ${held} paths for ${count} modules; append through addModule`);
	}
	const at = graph.moduleIndex.get(path);
	return at != null ? at : -1;
}

export function moduleCycleOf(graph: ModuleGraph | null, modulePath: string): HashSet<string> {
	if (graph == null) return new HashSet<string>();
	if (graph.cyclesAt != graph.modules.length) {
		graph.cyclesAt = graph.modules.length as int32;
		const walk: SccWalk = { graph, index: new HashMap<string, int32>(), low: new HashMap<string, int32>(), onStack: new HashSet<string>(), stack: [], counter: 0, cycles: new HashMap<string, HashSet<string>>() };
		for (const path of graph.modulePaths) {
			if (!walk.index.has(path)) visitScc(walk, path);
		}
		graph.cycles = walk.cycles;
	}
	return graph.cycles.get(modulePath) ?? new HashSet<string>();
}

interface SccWalk {
	graph: ModuleGraph;
	index: HashMap<string, int32>;
	low: HashMap<string, int32>;
	onStack: HashSet<string>;
	stack: string[];
	counter: int32;
	cycles: HashMap<string, HashSet<string>>;
}

function visitScc(w: SccWalk, path: string): void {
	const own = w.counter;
	w.index.set(path, own);
	w.counter += 1;
	w.stack.push(path);
	w.onStack.add(path);
	let low = own;
	const at = findModuleIndex(w.graph, path);
	for (const entry of w.graph.modules[at].imports) {
		const next = entry.sourcePath;
		if (findModuleIndex(w.graph, next) < 0) continue;
		if (!w.index.has(next)) {
			visitScc(w, next);
			const nextLow = w.low.get(next)!;
			if (nextLow < low) low = nextLow;
		} else if (w.onStack.has(next)) {
			const nextIndex = w.index.get(next)!;
			if (nextIndex < low) low = nextIndex;
		}
	}
	w.low.set(path, low);
	if (low != own) return;
	const members: string[] = [];
	while (true) {
		const top = w.stack.pop()!;
		w.onStack.delete(top);
		members.push(top);
		if (top == path) break;
	}
	if (members.length < 2) return;
	const set = new HashSet<string>();
	for (const m of members) set.add(m);
	for (const m of members) w.cycles.set(m, set);
}

export function hasModule(graph: ModuleGraph, path: string): boolean {
	return findModuleIndex(graph, path) >= 0;
}

export function addModule(graph: ModuleGraph, mod: Module): void {
	if (graph.moduleIndex.has(mod.path)) throw new Error(`internal: module '${mod.path}' added twice`);
	graph.moduleIndex.set(mod.path, graph.modules.length as int32);
	graph.modules.push(mod);
	graph.modulePaths.push(mod.path);
}

// ===== Import Stack (cycle detection) =====

export function isInImportStack(graph: ModuleGraph, path: string): boolean {
	for (const p of graph.importStack) {
		if (p == path) return true;
	}
	return false;
}

export function pushImportStack(graph: ModuleGraph, path: string): void {
	graph.importStack.push(path);
}

export function popImportStack(graph: ModuleGraph): void {
	if (graph.importStack.length > 0) {
		graph.importStack.pop();
	}
}

// ===== Export Name Lookup =====

export function hasExportName(mod: Module, name: string): boolean {
	for (const n of mod.exportNames) {
		if (n == name) return true;
	}
	return false;
}

// ===== Dynamic Module Plan =====
// Std modules stay eager: the prelude makes them implicit dependencies of every module,
// and the import edges do not record that.

export class DynamicModulePlan {
	evaluation: string[] = [];
	records: string[] = [];
	lazy: HashSet<string> = new HashSet<string>();
	requested: int32[][] = [];
	topLevelAwait: HashSet<string> = new HashSet<string>();
}

function evaluates(imp: ImportEntry): boolean {
	return !imp.dynamic && !imp.typeOnly;
}

// An import() target keeps the place the loader gave it, before its importer, because a JS bundle
// declares a lazy module's bindings there. A type-only import orders nothing, but a module whose code
// the importer runs (runtimeDeps) still comes first.
export function evaluationOrder(graph: ModuleGraph, modules: string[]): string[] {
	const listed = new HashSet<string>();
	for (const path of modules) listed.add(path);
	const visited = new HashSet<string>();
	const order: string[] = [];
	const visit = (path: string): void => {
		if (visited.has(path)) return;
		visited.add(path);
		const mod = findModule(graph, path);
		if (mod != null) {
			for (const imp of mod.imports) if (!imp.typeOnly) visit(imp.sourcePath);
			for (const dep of mod.runtimeDeps) visit(dep);
		}
		if (listed.has(path)) order.push(path);
	};
	for (const root of graph.roots) visit(root);
	for (const path of graph.loadOrder) visit(path);
	for (const path of modules) visit(path);
	return order;
}

// A plan built without a graph orders nothing, and `paths` run as given.
export function evaluationPositions(plan: DynamicModulePlan, paths: string[]): int32[] {
	const order: int32[] = [];
	if (plan.evaluation.length == 0) {
		for (let i = 0; i < paths.length; i += 1) order.push(i as int32);
		return order;
	}
	const at = new HashMap<string, int32>();
	for (let i = 0; i < paths.length; i += 1) at.set(paths[i], i as int32);
	for (const path of plan.evaluation) {
		const i = at.get(path);
		if (i != null) order.push(i);
	}
	if (order.length != paths.length) throw new Error(`internal: the evaluation plan orders ${order.length} of ${paths.length} modules`);
	return order;
}

function evaluationClosure(graph: ModuleGraph, roots: string[]): HashSet<string> {
	const closed = new HashSet<string>();
	const pending: string[] = [];
	for (const root of roots) pending.push(root);
	while (pending.length > 0) {
		const path = pending.pop();
		if (closed.has(path)) continue;
		closed.add(path);
		const mod = findModule(graph, path);
		if (mod == null) continue;
		for (const imp of mod.imports) if (evaluates(imp)) pending.push(imp.sourcePath);
		for (const dep of mod.runtimeDeps) pending.push(dep);
	}
	return closed;
}

function importedFrom(graph: ModuleGraph, entryPath: string): HashSet<string> {
	const reached = new HashSet<string>();
	const pending: string[] = [entryPath];
	while (pending.length > 0) {
		const path = pending.pop();
		if (reached.has(path)) continue;
		reached.add(path);
		const mod = findModule(graph, path);
		if (mod != null) for (const imp of mod.imports) pending.push(imp.sourcePath);
	}
	return reached;
}

export function evaluatedAlone(graph: ModuleGraph, entryPath: string, order: string[], modules: string[]): HashSet<string>[] {
	const imported = importedFrom(graph, entryPath);
	const implicit = order.filter((path: string): boolean => !imported.has(path));
	return modules.map((module: string): HashSet<string> => evaluationClosure(graph, [module].concat(implicit)));
}

export function planDynamicModules(graph: ModuleGraph, entryPath: string, order: string[], stdPath: string, eagerRoots: string[] = []): DynamicModulePlan {
	const plan = new DynamicModulePlan();
	plan.evaluation = evaluationOrder(graph, order);
	const targets: string[] = [];
	let typeOnlyEdges = false;
	for (const mod of graph.modules) {
		for (const imp of mod.imports) {
			if (imp.dynamic && !targets.includes(imp.sourcePath)) targets.push(imp.sourcePath);
			if (imp.typeOnly) typeOnlyEdges = true;
		}
	}
	if (targets.length == 0 && !typeOnlyEdges) return plan;
	const reached = importedFrom(graph, entryPath);
	const roots: string[] = [entryPath];
	for (const path of eagerRoots) roots.push(path);
	for (const path of order) {
		if (!reached.has(path) || (stdPath != "" && path.startsWith(stdPath))) roots.push(path);
	}
	const eager = evaluationClosure(graph, roots);
	const importable = evaluationClosure(graph, targets);
	const recordAt = new HashMap<string, int32>();
	for (const path of order) {
		if (eager.has(path)) continue;
		plan.lazy.add(path);
	}
	for (const path of order) {
		if (targets.includes(path) || (!eager.has(path) && importable.has(path))) {
			recordAt.set(path, plan.records.length);
			plan.records.push(path);
		}
	}
	for (const path of plan.records) {
		const requested: int32[] = [];
		const mod = findModule(graph, path);
		if (plan.lazy.has(path) && mod != null) {
			const deps: string[] = [];
			for (const imp of mod.imports) if (evaluates(imp)) deps.push(imp.sourcePath);
			for (const dep of mod.runtimeDeps) deps.push(dep);
			for (const dep of deps) {
				const at = recordAt.get(dep);
				if (at == null || !plan.lazy.has(dep) || requested.includes(at)) continue;
				requested.push(at);
			}
		}
		plan.requested.push(requested);
	}
	return plan;
}

// ===== Tests =====
test "create empty graph" {
	const g = createModuleGraph();
	assert g.modules.length == 0;
	assert g.modulePaths.length == 0;
	assert g.loadOrder.length == 0;
	assert g.importStack.length == 0;
}

test "create module" {
	const m = createModule("/a/b.ms");
	assert m.path == "/a/b.ms";
	assert m.state == ModuleState.Unloaded;
	assert m.exportNames.length == 0;
	assert m.imports.length == 0;
}

test "add and find module" {
	const g = createModuleGraph();
	const m = createModule("/a/b.ms");
	addModule(g, m);
	assert g.modules.length == 1;
	const found = findModule(g, "/a/b.ms");
	assert found != null;
	assert found.path == "/a/b.ms";
}

test "find returns null for missing" {
	const g = createModuleGraph();
	const found = findModule(g, "/nope.ms");
	assert found == null;
}

test "findModuleIndex" {
	const g = createModuleGraph();
	addModule(g, createModule("/a.ms"));
	addModule(g, createModule("/b.ms"));
	assert findModuleIndex(g, "/a.ms") == 0;
	assert findModuleIndex(g, "/b.ms") == 1;
	assert findModuleIndex(g, "/c.ms") == -1;
}

test "hasModule" {
	const g = createModuleGraph();
	const m = createModule("/x.ms");
	addModule(g, m);
	assert hasModule(g, "/x.ms");
	assert !hasModule(g, "/y.ms");
}

test "import stack push/pop" {
	const g = createModuleGraph();
	assert !isInImportStack(g, "/a.ms");
	pushImportStack(g, "/a.ms");
	assert isInImportStack(g, "/a.ms");
	assert !isInImportStack(g, "/b.ms");
	pushImportStack(g, "/b.ms");
	assert isInImportStack(g, "/b.ms");
	popImportStack(g);
	assert !isInImportStack(g, "/b.ms");
	assert isInImportStack(g, "/a.ms");
	popImportStack(g);
	assert !isInImportStack(g, "/a.ms");
}

test "multiple modules" {
	const g = createModuleGraph();
	const m1 = createModule("/a.ms");
	const m2 = createModule("/b.ms");
	const m3 = createModule("/c.ms");
	addModule(g, m1);
	addModule(g, m2);
	addModule(g, m3);
	assert g.modules.length == 3;
	assert findModule(g, "/b.ms") != null;
	assert findModule(g, "/d.ms") == null;
}

test "module state transitions" {
	const m = createModule("/x.ms");
	assert m.state == ModuleState.Unloaded;
	m.state = ModuleState.Loading;
	assert m.state == ModuleState.Loading;
	m.state = ModuleState.Parsed;
	assert m.state == ModuleState.Parsed;
	m.state = ModuleState.Ready;
	assert m.state == ModuleState.Ready;
}

test "hasExportName" {
	const m = createModule("/x.ms");
	m.exportNames.push("foo");
	m.exportNames.push("bar");
	assert hasExportName(m, "foo");
	assert hasExportName(m, "bar");
	assert !hasExportName(m, "baz");
}

test "planDynamicModules defers what only import() reaches" {
	const g = createModuleGraph();
	const paths = ["/std/core.ms", "/a.ms", "/lazy.ms", "/dep.ms", "/main.ms"];
	for (const p of paths) addModule(g, createModule(p));
	findModule(g, "/main.ms").imports.push(createImportEntry(["x"], ["x"], "/a.ms", "./a"));
	findModule(g, "/main.ms").imports.push(createImportEntry([], [], "/lazy.ms", "./lazy", true));
	findModule(g, "/main.ms").imports.push(createImportEntry([], [], "/a.ms", "./a", true));
	findModule(g, "/lazy.ms").imports.push(createImportEntry(["y"], ["y"], "/dep.ms", "./dep"));
	findModule(g, "/lazy.ms").imports.push(createImportEntry(["x"], ["x"], "/a.ms", "./a"));
	findModule(g, "/lazy.ms").imports.push(createImportEntry(["s"], ["s"], "/std/core.ms", "std/core"));
	findModule(g, "/dep.ms").imports.push(createImportEntry(["z"], ["z"], "/lazy.ms", "./lazy"));
	const plan = planDynamicModules(g, "/main.ms", paths, "/std");
	assert plan.records.join(",") == "/a.ms,/lazy.ms,/dep.ms";
	assert plan.lazy.has("/lazy.ms") && plan.lazy.has("/dep.ms") && plan.lazy.size == 2;
	assert plan.requested[0].length == 0;
	assert plan.requested[1].length == 1 && plan.requested[1][0] == 2;
	assert plan.requested[2].length == 1 && plan.requested[2][0] == 1;
}

test "planDynamicModules evaluates an eager root and what it imports, keeping its record" {
	const g = createModuleGraph();
	const paths = ["/lazy.ms", "/dep.ms", "/main.ms"];
	for (const p of paths) addModule(g, createModule(p));
	findModule(g, "/main.ms").imports.push(createImportEntry([], [], "/lazy.ms", "./lazy", true));
	findModule(g, "/lazy.ms").imports.push(createImportEntry(["y"], ["y"], "/dep.ms", "./dep"));
	assert planDynamicModules(g, "/main.ms", paths, "").lazy.size == 2;
	const plan = planDynamicModules(g, "/main.ms", paths, "", ["/lazy.ms"]);
	assert plan.records.join(",") == "/lazy.ms";
	assert plan.lazy.size == 0;
}

test "planDynamicModules is empty without import()" {
	const g = createModuleGraph();
	addModule(g, createModule("/main.ms"));
	assert planDynamicModules(g, "/main.ms", ["/main.ms"], "").records.length == 0;
}

test "evaluationOrder runs a module after the module it registers into, whatever imports the latter's types" {
	const g = createModuleGraph();
	for (const p of ["/session.ms", "/registry.ms", "/main.ms"]) addModule(g, createModule(p));
	g.roots.push("/main.ms");
	g.loadOrder = ["/session.ms", "/registry.ms", "/main.ms"];
	const sessionType = createImportEntry(["Session"], ["Session"], "/session.ms", "./session");
	sessionType.typeOnly = true;
	findModule(g, "/registry.ms").imports.push(sessionType);
	findModule(g, "/session.ms").imports.push(createImportEntry(["register"], ["register"], "/registry.ms", "./registry"));
	findModule(g, "/main.ms").imports.push(createImportEntry(["call"], ["call"], "/registry.ms", "./registry"));
	findModule(g, "/main.ms").imports.push(createImportEntry([], [], "/session.ms", "./session"));
	assert evaluationOrder(g, g.loadOrder).join(",") == "/registry.ms,/session.ms,/main.ms";
	assert evaluationOrder(g, ["/main.ms", "/session.ms"]).join(",") == "/session.ms,/main.ms";
	sessionType.typeOnly = false;
	assert evaluationOrder(g, g.loadOrder).join(",") == "/session.ms,/registry.ms,/main.ms";
}

test "evaluationOrder runs a module whose code a module runs before it, though the import naming it was elided" {
	const g = createModuleGraph();
	for (const p of ["/tally.ms", "/a.ms", "/main.ms"]) addModule(g, createModule(p));
	g.roots.push("/main.ms");
	g.loadOrder = ["/tally.ms", "/a.ms", "/main.ms"];
	const tallyType = createImportEntry(["Tally"], ["Tally"], "/tally.ms", "./tally");
	tallyType.typeOnly = true;
	findModule(g, "/a.ms").imports.push(tallyType);
	findModule(g, "/main.ms").imports.push(createImportEntry(["first"], ["first"], "/a.ms", "./a"));
	assert evaluationOrder(g, g.loadOrder).join(",") == "/a.ms,/main.ms,/tally.ms";
	findModule(g, "/a.ms").runtimeDeps.push("/tally.ms");
	assert evaluationOrder(g, g.loadOrder).join(",") == "/tally.ms,/a.ms,/main.ms";
}

test "evaluationOrder runs a module only a type-only import reaches after every root" {
	const g = createModuleGraph();
	for (const p of ["/types.ms", "/main.ms", "/tail.ms"]) addModule(g, createModule(p));
	g.roots = ["/main.ms", "/tail.ms"];
	g.loadOrder = ["/types.ms", "/main.ms", "/tail.ms"];
	const typeOnly = createImportEntry(["T"], ["T"], "/types.ms", "./types");
	typeOnly.typeOnly = true;
	findModule(g, "/main.ms").imports.push(typeOnly);
	assert evaluationOrder(g, g.loadOrder).join(",") == "/main.ms,/tail.ms,/types.ms";
}

test "planDynamicModules leaves a module reached only through type-only imports unevaluated" {
	const g = createModuleGraph();
	const paths = ["/gpu.ms", "/types.ms", "/main.ms"];
	for (const p of paths) addModule(g, createModule(p));
	const typeOnly = createImportEntry(["Rgba"], ["Rgba"], "/types.ms", "./types");
	typeOnly.typeOnly = true;
	findModule(g, "/main.ms").imports.push(typeOnly);
	findModule(g, "/types.ms").imports.push(createImportEntry(["slots"], ["slots"], "/gpu.ms", "./gpu"));
	const plan = planDynamicModules(g, "/main.ms", paths, "");
	assert plan.lazy.has("/types.ms") && plan.lazy.has("/gpu.ms") && plan.lazy.size == 2;
	assert plan.records.length == 0;
	findModule(g, "/main.ms").runtimeDeps.push("/gpu.ms");
	const reached = planDynamicModules(g, "/main.ms", paths, "");
	assert reached.lazy.has("/types.ms") && reached.lazy.size == 1;
}
