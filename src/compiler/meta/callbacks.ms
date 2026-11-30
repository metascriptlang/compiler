// Meta Callbacks — breaks circular dependency between expand.ms and eval.ms.
// Same pattern as checker/checkerCallbacks.ms.

import { Node, Symbol } from "../../ast/node";
import { RaiserContext } from "../../raiser/context";
import { RaiserModule } from "../../raiser/module";
import { RaiserVM } from "../../raiser/vm";
import { CheckerContext, CheckerError, ExportRegistry } from "../../checker/context";
import { Module, ModuleGraph } from "../../module/graph";

type MacroEvaluatorFn = (program: Node) => RaiserContext | null;

let macroEvaluatorFn: MacroEvaluatorFn = (program: Node): RaiserContext | null => {
	return null;
};

export function callMacroEvaluator(program: Node): RaiserContext | null {
	return macroEvaluatorFn(program);
}

export function registerMacroEvaluator(fn: MacroEvaluatorFn): void {
	macroEvaluatorFn = fn;
}

type MacroCompilerFn = (program: Node) => RaiserModule | null;

let macroCompilerFn: MacroCompilerFn = (program: Node): RaiserModule | null => {
	return null;
};

export function callMacroCompiler(program: Node): RaiserModule | null {
	return macroCompilerFn(program);
}

export function registerMacroCompiler(fn: MacroCompilerFn): void {
	macroCompilerFn = fn;
}

// Comptime engine: compile a macro wrapper into the ONE shared project-wide image
// and return the persistent VM plus the absolute
// funcIdx of `macroFnName`. `token` scopes the engine to one compilation.
export interface EngineMacroResult {
	vm: RaiserVM;
	funcIdx: number;
	errors: CheckerError[];
}

type MacroEngineCompilerFn = (program: Node, token: CheckerContext, macroFnName: string, declCtx: CheckerContext) => EngineMacroResult | null;

let macroEngineCompilerFn: MacroEngineCompilerFn = (program: Node, token: CheckerContext, macroFnName: string, declCtx: CheckerContext): EngineMacroResult | null => {
	return null;
};

export function callMacroEngineCompiler(program: Node, token: CheckerContext, macroFnName: string, declCtx: CheckerContext): EngineMacroResult | null {
	return macroEngineCompilerFn(program, token, macroFnName, declCtx);
}

export function registerMacroEngineCompiler(fn: MacroEngineCompilerFn): void {
	macroEngineCompilerFn = fn;
}

type EngineStdSymbolFn = (name: string) => Symbol | null;
let engineStdSymbolFn: EngineStdSymbolFn = (name: string): Symbol | null => null;
// The std declaration the engine checks a macro program against, which is not the prelude of the module the macro was written in.
export function engineStdSymbol(name: string): Symbol | null {
	return engineStdSymbolFn(name);
}
export function registerEngineStdSymbol(fn: EngineStdSymbolFn): void {
	engineStdSymbolFn = fn;
}

let _engineCompileDepth: int32 = 0;

export function enterEngineCompile(): void {
	_engineCompileDepth += 1;
}

export function leaveEngineCompile(): void {
	_engineCompileDepth -= 1;
}

export function engineCompiling(): boolean {
	return _engineCompileDepth > 0;
}

type MacroBodyPreparerFn = (body: Node, ctx: CheckerContext, macroSym: Symbol, macroName: string) => Node;
let macroBodyPreparerFn: MacroBodyPreparerFn = (body: Node, ctx: CheckerContext, macroSym: Symbol, macroName: string): Node => {
	return body;
};
export function callMacroBodyPreparer(body: Node, ctx: CheckerContext, macroSym: Symbol, macroName: string): Node {
	return macroBodyPreparerFn(body, ctx, macroSym, macroName);
}
export function registerMacroBodyPreparer(fn: MacroBodyPreparerFn): void {
	macroBodyPreparerFn = fn;
}

type ComptimeHelperPreparerFn = (decl: Node, scope: CheckerContext) => void;
let comptimeHelperPreparerFn: ComptimeHelperPreparerFn = (decl: Node, scope: CheckerContext): void => {};
export function callComptimeHelperPreparer(decl: Node, scope: CheckerContext): void {
	comptimeHelperPreparerFn(decl, scope);
}
export function registerComptimeHelperPreparer(fn: ComptimeHelperPreparerFn): void {
	comptimeHelperPreparerFn = fn;
}

type HelperBindSymBakerFn = (decl: Node, helper: Symbol, site: CheckerContext) => void;
let helperBindSymBakerFn: HelperBindSymBakerFn = (decl: Node, helper: Symbol, site: CheckerContext): void => {};
export function callHelperBindSymBaker(decl: Node, helper: Symbol, site: CheckerContext): void {
	helperBindSymBakerFn(decl, helper, site);
}
export function registerHelperBindSymBaker(fn: HelperBindSymBakerFn): void {
	helperBindSymBakerFn = fn;
}

interface ActiveMetaFrame {
	ctx: CheckerContext;
	line: int32;
	column: int32;
	macroScope: CheckerContext | null;
	definer: string;
}

let _activeMetaFrames: ActiveMetaFrame[] = [];

export function pushActiveMetaCtx(ctx: CheckerContext, line: int32, column: int32, macroScope: CheckerContext | null = null, definer: string = ""): void {
	_activeMetaFrames.push({ ctx, line, column, macroScope, definer });
}

export function popActiveMetaCtx(): void {
	if (_activeMetaFrames.length > 0) _activeMetaFrames.pop();
}

export function activeMetaCtx(): CheckerContext | null {
	if (_activeMetaFrames.length == 0) return null;
	return _activeMetaFrames[_activeMetaFrames.length - 1].ctx;
}

export function activeMacroScope(): CheckerContext | null {
	if (_activeMetaFrames.length == 0) return null;
	return _activeMetaFrames[_activeMetaFrames.length - 1].macroScope;
}

export function activeMacroDefiner(): string {
	if (_activeMetaFrames.length == 0) return "";
	return _activeMetaFrames[_activeMetaFrames.length - 1].definer;
}

export function activeMetaLine(): int32 {
	if (_activeMetaFrames.length == 0) return 0;
	return _activeMetaFrames[_activeMetaFrames.length - 1].line;
}

export function activeMetaColumn(): int32 {
	if (_activeMetaFrames.length == 0) return 0;
	return _activeMetaFrames[_activeMetaFrames.length - 1].column;
}

// ===== Comptime outer context =====
// When the checker enters a module, it captures references to the outer
// compile state (the surrounding Program AST plus, in multi-module mode,
// the ExportRegistry/ModuleGraph/Module/PreludeCtx) and exposes them here
// for `evalComptimeBlock` and `evalASTFull` to consume. This is what makes
// cross-scope @comptime evaluation possible — without it, the synthetic
// Program built around the @comptime body would be evaluated in isolation
// with no access to outer functions or imports.
//
// FRAGILE — module-level state. The checker overwrites these per entry,
// so in normal compilation the slot is always fresh. If `evalComptimeBlock`
// is invoked WITHOUT first going through the checker (e.g., a test calling
// it directly), `outer` is whatever the previous run left behind, and
// `_resetComptimeOuterCtxForTests` should be used to clear it.
//
// Single struct (was 5 separate `let` vars in Phase 8a/Spike 2 — consolidated
// here for one source of truth). Threading the struct as a function parameter
// through `evalASTFull → evalComptimeBlock` would be cleaner, but the types
// transitively reach checker types which would create a circular import
// (checker → comptime → eval → checker). The slot pattern is the
// established workaround in this codebase (mirrors `registerMacroEvaluator`).

export interface ComptimeOuterCtx {
	program: Node | null;             // surrounding Program AST (single-file mode minimum)
	registry: ExportRegistry;         // null in single-file mode
	graph: ModuleGraph;               // null in single-file mode
	module: Module;                   // null in single-file mode
	preludeCtx: CheckerContext;       // null in single-file mode
}

let _comptimeOuter: ComptimeOuterCtx | null = null;

export function getComptimeOuterCtx(): ComptimeOuterCtx | null {
	return _comptimeOuter;
}

export function keepingComptimeOuter<T>(run: () => T): T {
	const outer = _comptimeOuter;
	_comptimeOuter = outer != null
		? { program: outer.program, registry: outer.registry, graph: outer.graph, module: outer.module, preludeCtx: outer.preludeCtx }
		: null;
	defer { _comptimeOuter = outer; }
	return run();
}

// Production sets all 5 fields together; this helper avoids the two-call
// pattern (setOuterProgramForComptime + setOuterCheckContext) that crept in
// across Phase 8a/Spike 2.
// Callers read via `getComptimeOuterCtx()` and check `.program/.registry/...`
// fields directly — no per-field getters needed.

export function setOuterProgramForComptime(program: Node): void {
	if (_comptimeOuter == null) {
		_comptimeOuter = {
			program,
			registry: null as unknown as ExportRegistry,
			graph: null as unknown as ModuleGraph,
			module: null as unknown as Module,
			preludeCtx: null as unknown as CheckerContext,
		};
		return;
	}
	_comptimeOuter.program = program;
}

export function setOuterCheckContext(
	registry: ExportRegistry,
	graph: ModuleGraph,
	mod: Module,
	preludeCtx: CheckerContext,
): void {
	if (_comptimeOuter == null) {
		_comptimeOuter = {
			program: null,
			registry,
			graph,
			module: mod,
			preludeCtx,
		};
		return;
	}
	_comptimeOuter.registry = registry;
	_comptimeOuter.graph = graph;
	_comptimeOuter.module = mod;
	_comptimeOuter.preludeCtx = preludeCtx;
}

export function clearOuterCheckContext(): void {
	if (_comptimeOuter == null) return;
	_comptimeOuter.registry = null as unknown as ExportRegistry;
	_comptimeOuter.graph = null as unknown as ModuleGraph;
	_comptimeOuter.module = null as unknown as Module;
	_comptimeOuter.preludeCtx = null as unknown as CheckerContext;
}

// Test-only resets.
export function _resetComptimeOuterCtxForTests(): void {
	_comptimeOuter = null;
}

export function _resetOuterProgramForComptimeForTests(): void {
	_resetComptimeOuterCtxForTests();
}

export function _resetOuterCheckContextForTests(): void {
	_resetComptimeOuterCtxForTests();
}
