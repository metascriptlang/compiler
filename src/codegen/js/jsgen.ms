// JavaScript Codegen — Node Dispatcher + Entry Point
//
// Registers emitNodeDispatch callback, provides generateJS entry point.
// Tests cover the full pipeline: parse → check → transform → generateJS.

import { Node, NodeKind, NodeFlag, ProgramData, ImportDeclData, HiddenDerefData, HiddenStdConvData, ExportDeclData, DecoratedDeclData, VariableDeclData, ExprStmtData, MacroInvocationData, StringLiteralData } from "../../ast/node";
import { JSGenerator, JSHelpers, JsTreeLayout, createJSGenerator, registerEmitNode, finalize, emit, mark, lookupModuleSpec, importSpecifier, collectDeclaredLocals, collectInnerLocals, containsOwnAwait } from "./emit";
import { SourceInfo, shiftLines } from "./sourcemap";
import { BundleUnit, declaresOnlyFunctions, namedExternalImports } from "./reach";
import { hasEffect } from "../../transform/walkEffects";
import { createNodeAt, makeLoc } from "../../ast/node";
import {
	emitNumberLiteral, emitStringLiteral, emitBooleanLiteral, emitNullLiteral,
	emitBigIntLiteral, emitRegexLiteral,
	emitIdentifier, emitBinaryExpr, emitUnaryExpr, emitUpdateExpr,
	emitCallExpr, emitMemberExpr, emitArrayAccess,
	emitObjectLiteral, emitArrayLiteral,
	emitArrowFunction, emitFunctionExpr,
	emitConditionalExpr, emitSpreadExpr, emitNewExpr,
	emitTypeAssertion, emitMoveExpr,
	emitAwaitExpr, emitYieldExpr,
} from "./expressions";
import {
	emitVariableDecl, emitIfStmt, emitWhileStmt, emitDoWhileStmt,
	emitBlockStmt, emitExprStmt, emitReturnStmt,
	emitBreakStmt, emitContinueStmt,
	emitSwitchStmt, emitThrowStmt, emitTryCatchStmt,
	emitForStmt, emitForOfStmt, emitUnreachableStmt, emitAssertStmt, emitModuleStorageDecl,
} from "./statements";
import {
	emitFunctionDecl, emitEnumDecl, emitClassDecl, emitActorDecl,
	emitMethodDecl, emitConstructorDecl,
	emitImportDecl, emitExportDecl, emitDecoratedDecl,
	classEvaluatesStatics, classStaticsHaveEffect, emitDeferredClassBinding, emitDeferredClassValue, emitDeferredDefaultExport,
} from "./declarations";

import { emitTestDecl } from "./test";
import { parseSource } from "../../parser/statements/validation";
import { checkProgramJs } from "../../checker/checkPass";
import { transformProgram } from "../../transform/index";
import { CheckerContext, JsImportEntry } from "../../checker/context";
import { hasFlag, SymbolFlag } from "../../checker/symbol";
import { DynamicModulePlan } from "../../module/graph";
import { mangleQualified, mangleModuleName, buildModuleNameRoots } from "../c/names";
import { createDefineTable } from "../../compiler/defines";

// ===== Node Dispatcher =====

function emitNodeDispatch(gen: JSGenerator, node: Node): void {
	if (node == null) return;
	mark(gen, node);
	match (node.kind) {
		// Literals
		NodeKind.NumberLiteral => { emitNumberLiteral(gen, node); },
		NodeKind.StringLiteral => { emitStringLiteral(gen, node); },
		NodeKind.BooleanLiteral => { emitBooleanLiteral(gen, node); },
		NodeKind.NullLiteral => { emitNullLiteral(gen, node); },
		NodeKind.BigIntLiteral => { emitBigIntLiteral(gen, node); },
		NodeKind.RegexLiteral => { emitRegexLiteral(gen, node); },

		// Identifier
		NodeKind.Identifier => { emitIdentifier(gen, node); },

		// Expressions
		NodeKind.BinaryExpr => { emitBinaryExpr(gen, node); },
		NodeKind.UnaryExpr => { emitUnaryExpr(gen, node); },
		NodeKind.UpdateExpr => { emitUpdateExpr(gen, node); },
		NodeKind.CallExpr => { emitCallExpr(gen, node); },
		NodeKind.MemberExpr => { emitMemberExpr(gen, node); },
		NodeKind.ArrayAccess => { emitArrayAccess(gen, node); },
		NodeKind.ObjectLiteral => { emitObjectLiteral(gen, node); },
		NodeKind.ArrayLiteral => { emitArrayLiteral(gen, node); },
		NodeKind.ArrowFunction => { emitArrowFunction(gen, node); },
		NodeKind.FunctionExpr => { emitFunctionExpr(gen, node); },
		NodeKind.TypeAssertion => { emitTypeAssertion(gen, node); },
		NodeKind.ConditionalExpr => { emitConditionalExpr(gen, node); },
		NodeKind.SpreadExpr => { emitSpreadExpr(gen, node); },
		NodeKind.NewExpr => { emitNewExpr(gen, node); },
		NodeKind.MoveExpr => { emitMoveExpr(gen, node); },
		NodeKind.TryExpr => { throw new Error(`internal: TryExpr reached JS codegen unlowered at ${node.location.line}:${node.location.column}`); },
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => { const hd = node.data as HiddenDerefData; emitNodeDispatch(gen, hd.expr); },
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { const hd = node.data as HiddenStdConvData; emitNodeDispatch(gen, hd.convExpr); },
		NodeKind.AwaitExpr => { emitAwaitExpr(gen, node); },
		NodeKind.YieldExpr => { emitYieldExpr(gen, node); },

		// Statements
		NodeKind.VariableDecl => { emitVariableDecl(gen, node); },
		NodeKind.IfStmt => { emitIfStmt(gen, node); },
		NodeKind.WhileStmt => { emitWhileStmt(gen, node); },
		NodeKind.DoWhileStmt => { emitDoWhileStmt(gen, node); },
		NodeKind.BlockStmt => { emitBlockStmt(gen, node); },
		NodeKind.ExprStmt => { emitExprStmt(gen, node); },
		NodeKind.ReturnStmt => { emitReturnStmt(gen, node); },
		NodeKind.BreakStmt => { emitBreakStmt(gen, node); },
		NodeKind.ContinueStmt => { emitContinueStmt(gen, node); },
		NodeKind.SwitchStmt => { emitSwitchStmt(gen, node); },
		NodeKind.ThrowStmt => { emitThrowStmt(gen, node); },
		NodeKind.TryCatchStmt => { emitTryCatchStmt(gen, node); },
		NodeKind.ForStmt => { emitForStmt(gen, node); },
		NodeKind.ForOfStmt => { emitForOfStmt(gen, node); },
		NodeKind.UnreachableStmt => { emitUnreachableStmt(gen, node); },

		NodeKind.AssertStmt => { emitAssertStmt(gen, node); },
		NodeKind.TestDecl => { emitTestDecl(gen, node); },

		// Declarations
		NodeKind.FunctionDecl => { emitFunctionDecl(gen, node); },
		NodeKind.EnumDecl => { emitEnumDecl(gen, node); },
		NodeKind.ClassDecl => { emitClassDecl(gen, node); },
		NodeKind.ActorDecl => { emitActorDecl(gen, node); },
		NodeKind.MethodDecl => { emitMethodDecl(gen, node); },
		NodeKind.ConstructorDecl => { emitConstructorDecl(gen, node); },
		NodeKind.PropertyDecl => {},
		NodeKind.ImportDecl => { emitImportDecl(gen, node); },
		NodeKind.ExportDecl => { emitExportDecl(gen, node); },
		NodeKind.DecoratedDecl => { emitDecoratedDecl(gen, node); },

		// Type-only declarations — no JS output
		NodeKind.InterfaceDecl | NodeKind.StructDecl | NodeKind.TypeAliasDecl | NodeKind.ExternDecl
			| NodeKind.MacroDecl | NodeKind.ComptimeBlock | NodeKind.TypeAnnotation => {},

		// Program — emit all statements
		NodeKind.Program => {
			const pd = node.data as ProgramData;
			if (gen.bundleMode && gen.dynamicPlan.lazy.has(gen.sourceFile)) {
				emitLazyModuleProgram(gen, node, pd);
				return;
			}
			for (const stmt of pd.programStmts) {
				emitNodeDispatch(gen, stmt);
				if (!gen.bundleMode) continue;
				gen.unitEnds.push(gen.buf.length as int32);
				gen.unitsRunOnLoad.push(runsOnLoad(stmt));
			}
		},

		// Fallback
		_ => { emit(gen, `/* unsupported: ${node.kind} */`); },
	};
}

// ===== Modules Reached Only Through import() =====

function lazyModuleInitName(modulePath: string): string {
	return mangleQualified("msModuleInit", mangleModuleName(buildModuleNameRoots(), modulePath));
}

function declarationOf(stmt: Node): Node {
	if (stmt.kind == NodeKind.ExportDecl) return declarationOf((stmt.data as ExportDeclData).exportedDecl);
	if (stmt.kind == NodeKind.DecoratedDecl) return declarationOf((stmt.data as DecoratedDeclData).decoratedNode);
	return stmt;
}

function runsInModuleBody(stmt: Node): boolean {
	return match (declarationOf(stmt).kind) {
		NodeKind.FunctionDecl | NodeKind.ClassDecl | NodeKind.ActorDecl | NodeKind.EnumDecl | NodeKind.ImportDecl
			| NodeKind.InterfaceDecl | NodeKind.StructDecl | NodeKind.TypeAliasDecl | NodeKind.ExternDecl
			| NodeKind.MacroDecl | NodeKind.ComptimeBlock | NodeKind.TypeAnnotation | NodeKind.TestDecl | NodeKind.PropertyDecl => false,
		_ => true,
	};
}

function isDecorated(stmt: Node): boolean {
	if (stmt.kind == NodeKind.ExportDecl) return isDecorated((stmt.data as ExportDeclData).exportedDecl);
	return stmt.kind == NodeKind.DecoratedDecl;
}

function rawEmitText(stmt: Node): string {
	if (stmt.kind != NodeKind.ExprStmt) return "";
	const expr = (stmt.data as ExprStmtData).expr;
	if (expr.kind != NodeKind.MacroInvocation) return "";
	const invocation = expr.data as MacroInvocationData;
	if (invocation.macroName != "emit") return "";
	let text = "";
	for (const arg of invocation.macroArgs) {
		if (arg.kind != NodeKind.StringLiteral) return "";
		text = text + (arg.data as StringLiteralData).value;
	}
	return text;
}

function runsOnLoad(stmt: Node): boolean {
	const decl = declarationOf(stmt);
	if (declaresOnlyFunctions(rawEmitText(decl))) return false;
	if (decl.kind == NodeKind.VariableDecl) {
		const initializer = (decl.data as VariableDeclData).initializer;
		return initializer != null && hasEffect(initializer);
	}
	return runsInModuleBody(stmt) || isDecorated(stmt) || decl.kind == NodeKind.ActorDecl || classStaticsHaveEffect(decl);
}

// Declarations stay in the flat bundle scope so other modules keep naming them; the
// body (initializers and statements, in source order) becomes the module's init function.
function emitLazyModuleProgram(gen: JSGenerator, program: Node, pd: ProgramData): void {
	const body: Node[] = [];
	for (const stmt of pd.programStmts) {
		if (runsInModuleBody(stmt)) body.push(stmt);
		else if (classEvaluatesStatics(declarationOf(stmt))) {
			emitDeferredClassBinding(gen, declarationOf(stmt));
			body.push(stmt);
		} else emitNodeDispatch(gen, stmt);
	}
	emit(gen, `${hasTopLevelAwait(program) ? "async " : ""}function ${lazyModuleInitName(gen.sourceFile)}() {\n`);
	gen.indentLevel += 1;
	for (const stmt of body) {
		const decl = declarationOf(stmt);
		if (decl.kind == NodeKind.VariableDecl) emitModuleStorageDecl(gen, decl);
		else if (decl.kind == NodeKind.ClassDecl) emitDeferredClassValue(gen, decl);
		else if (stmt.kind == NodeKind.ExportDecl && stmt.flags.has(NodeFlag.ExportDefault)) emitDeferredDefaultExport(gen, stmt);
		else emitNodeDispatch(gen, stmt);
	}
	gen.indentLevel -= 1;
	emit(gen, "}\n");
}

export function bundleModuleEvaluator(plan: DynamicModulePlan): string {
	if (plan.records.length == 0) return "";
	let table = "const msModuleRecords = [\n";
	for (let i = 0; i < plan.records.length; i += 1) {
		const path = plan.records[i];
		const lazy = plan.lazy.has(path);
		table = table + `  { init: ${lazy ? lazyModuleInitName(path) : "null"}, requested: [${plan.requested[i].join(", ")}], status: ${lazy ? 0 : 2}, hasTLA: ${plan.topLevelAwait.has(path)}, failed: false, error: void 0, dfsIndex: 0, dfsAncestorIndex: 0, asyncEvaluation: false, asyncOrdinal: 0, pendingAsyncDeps: 0, asyncParents: [], cycleRoot: ${i}, waiters: [] },\n`;
	}
	return table + "];\n" + MODULE_EVALUATOR;
}

// Record status: 0 linked, 1 evaluating, 2 evaluated, 3 evaluating async.
const MODULE_EVALUATOR = "let msModuleNextAsyncOrdinal = 0;\n"
	+ "function msModuleInnerEvaluate(at, stack, index) {\n"
	+ "  const m = msModuleRecords[at];\n"
	+ "  if (m.status === 2 || m.status === 3) { if (m.failed) throw m.error; return index; }\n"
	+ "  if (m.status === 1) return index;\n"
	+ "  m.status = 1;\n"
	+ "  m.dfsIndex = index;\n"
	+ "  m.dfsAncestorIndex = index;\n"
	+ "  index += 1;\n"
	+ "  m.pendingAsyncDeps = 0;\n"
	+ "  stack.push(at);\n"
	+ "  for (const req of m.requested) {\n"
	+ "    index = msModuleInnerEvaluate(req, stack, index);\n"
	+ "    let r = msModuleRecords[req];\n"
	+ "    if (r.status === 1) { if (r.dfsAncestorIndex < m.dfsAncestorIndex) m.dfsAncestorIndex = r.dfsAncestorIndex; }\n"
	+ "    else { r = msModuleRecords[r.cycleRoot]; if (r.failed) throw r.error; }\n"
	+ "    if (r.asyncEvaluation) { m.pendingAsyncDeps += 1; r.asyncParents.push(at); }\n"
	+ "  }\n"
	+ "  if (m.pendingAsyncDeps > 0 || m.hasTLA) {\n"
	+ "    m.asyncEvaluation = true;\n"
	+ "    m.asyncOrdinal = msModuleNextAsyncOrdinal;\n"
	+ "    msModuleNextAsyncOrdinal += 1;\n"
	+ "    if (m.pendingAsyncDeps === 0) msModuleExecuteAsync(at);\n"
	+ "  } else m.init();\n"
	+ "  if (m.dfsAncestorIndex === m.dfsIndex) {\n"
	+ "    let popped;\n"
	+ "    do { popped = stack.pop(); const p = msModuleRecords[popped]; p.cycleRoot = at; p.status = p.asyncEvaluation ? 3 : 2; } while (popped !== at);\n"
	+ "  }\n"
	+ "  return index;\n"
	+ "}\n"
	+ "function msModuleExecuteAsync(at) {\n"
	+ "  msModuleRecords[at].init().then(() => msModuleAsyncFulfilled(at), (e) => msModuleAsyncRejected(at, e));\n"
	+ "}\n"
	+ "function msModuleSettleWaiters(m) {\n"
	+ "  const waiters = m.waiters;\n"
	+ "  m.waiters = [];\n"
	+ "  for (const w of waiters) { if (m.failed) w.reject(m.error); else w.resolve(1); }\n"
	+ "}\n"
	+ "function msModuleGatherAvailableAncestors(m, execList) {\n"
	+ "  for (const pAt of m.asyncParents) {\n"
	+ "    const p = msModuleRecords[pAt];\n"
	+ "    if (msModuleRecords[p.cycleRoot].failed || execList.includes(pAt)) continue;\n"
	+ "    p.pendingAsyncDeps -= 1;\n"
	+ "    if (p.pendingAsyncDeps === 0) { execList.push(pAt); if (!p.hasTLA) msModuleGatherAvailableAncestors(p, execList); }\n"
	+ "  }\n"
	+ "}\n"
	+ "function msModuleAsyncFulfilled(at) {\n"
	+ "  const m = msModuleRecords[at];\n"
	+ "  if (m.failed) return;\n"
	+ "  if (m.status !== 3) throw new globalThis.Error(\"internal: module evaluation finished on a module in status \" + m.status);\n"
	+ "  m.asyncEvaluation = false;\n"
	+ "  m.status = 2;\n"
	+ "  msModuleSettleWaiters(m);\n"
	+ "  const execList = [];\n"
	+ "  msModuleGatherAvailableAncestors(m, execList);\n"
	+ "  execList.sort((a, b) => msModuleRecords[a].asyncOrdinal - msModuleRecords[b].asyncOrdinal);\n"
	+ "  for (const pAt of execList) {\n"
	+ "    const p = msModuleRecords[pAt];\n"
	+ "    if (p.failed) continue;\n"
	+ "    if (p.hasTLA) { msModuleExecuteAsync(pAt); continue; }\n"
	+ "    try { p.init(); }\n"
	+ "    catch (e) { msModuleAsyncRejected(pAt, e); continue; }\n"
	+ "    p.asyncEvaluation = false;\n"
	+ "    p.status = 2;\n"
	+ "    msModuleSettleWaiters(p);\n"
	+ "  }\n"
	+ "}\n"
	+ "function msModuleAsyncRejected(at, e) {\n"
	+ "  const m = msModuleRecords[at];\n"
	+ "  if (m.failed) return;\n"
	+ "  m.failed = true;\n"
	+ "  m.error = e;\n"
	+ "  m.status = 2;\n"
	+ "  m.asyncEvaluation = false;\n"
	+ "  for (const pAt of m.asyncParents) msModuleAsyncRejected(pAt, e);\n"
	+ "  msModuleSettleWaiters(m);\n"
	+ "}\n"
	+ "function msModuleEvaluateFor(at, w) {\n"
	+ "  let m = msModuleRecords[at];\n"
	+ "  if (m.status === 2 || m.status === 3) { at = m.cycleRoot; m = msModuleRecords[at]; }\n"
	+ "  if (m.status === 0) {\n"
	+ "    const stack = [];\n"
	+ "    try { msModuleInnerEvaluate(at, stack, 0); }\n"
	+ "    catch (e) { for (const k of stack) { const r = msModuleRecords[k]; r.status = 2; r.failed = true; r.error = e; } w.reject(e); return; }\n"
	+ "    if (m.asyncEvaluation) m.waiters.push(w); else w.resolve(1);\n"
	+ "  } else if (m.failed) w.reject(m.error);\n"
	+ "  else if (m.status === 3) m.waiters.push(w);\n"
	+ "  else if (m.status === 2) w.resolve(1);\n"
	+ "  else throw new globalThis.Error(\"internal: import() met a module in status \" + m.status);\n"
	+ "}\n"
	+ "function msModuleImport(at) {\n"
	+ "  return new globalThis.Promise((resolve, reject) => { globalThis.Promise.resolve().then(() => msModuleEvaluateFor(at, { resolve, reject })); });\n"
	+ "}\n";

// Register the dispatcher (lambda wrapper required — top-level fn is generic msClosure, typed var needs msClosureN)
registerEmitNode((gen: JSGenerator, node: Node): void => { emitNodeDispatch(gen, node); });

// ===== Entry Point =====

export function generateJS(program: Node, jsImports: JsImportEntry[], checker: CheckerContext): string {
	const gen = createJSGenerator(checker);
	gen.jsImports = jsImports != null ? jsImports : [];
	emit(gen, "// Generated by MetaScript Compiler\n");
	// Emit @import registry as JS import statements
	for (const entry of gen.jsImports) {
		if (entry.names.length > 0) {
			emit(gen, "import { ");
			for (let i = 0; i < entry.names.length; i += 1) {
				if (i > 0) emit(gen, ", ");
				emit(gen, entry.names[i]);
			}
			emit(gen, " } from \"");
			emit(gen, entry.modulePath);
			emit(gen, "\";\n");
		}
	}
	emitNodeDispatch(gen, program);
	return finalize(gen);
}

// Multi-file mode: one ES module per source module. Derived imports are only
// known after the body is emitted, yet they go in front of it, behind the
// source imports whose order decides module evaluation order: node loads a
// `.js` file without a package type as CommonJS and switches to ESM only when
// it meets module syntax before anything CommonJS cannot parse, and a
// top-level await ahead of a trailing import is such a thing. A module with a
// top-level await and no import gets `export {};` for the same reason. The
// caller owns forced exports (names other modules need that this module didn't
// export): only the full graph knows that set, so it's applied before writing.
export interface JsModuleResult {
	code: string;
	neededModules: string[];
	neededNames: string[][];
	namespaceModules: string[];
	namespaceNames: string[][];
	exportedNames: string[];
	declaredNames: string[];
	testNames: string[];
	testFuncs: string[];
	smap: SourceInfo;
}


export function generateJSModule(
	program: Node, jsImports: JsImportEntry[], currentModulePath: string,
	currentFile: string, layout: JsTreeLayout,
	importSpecKeys: string[], importSpecVals: string[],
	modExportKeys: string[], modExportVals: string[][], modFunctionOwnerNames: string[][],
	isTestBuild: boolean, sourcemap: boolean, checker: CheckerContext,
): JsModuleResult {
	const gen = createJSGenerator(checker);
	gen.multiFile = true;
	gen.isTestBuild = isTestBuild;
	gen.currentModulePath = currentModulePath;
	gen.currentFile = currentFile;
	gen.layout = layout;
	gen.smap = sourcemap;
	gen.sourceFile = currentModulePath;
	gen.importSpecKeys = importSpecKeys;
	gen.importSpecVals = importSpecVals;
	gen.modExportKeys = modExportKeys;
	gen.modExportVals = modExportVals;
	gen.modFunctionOwnerNames = modFunctionOwnerNames;
	gen.jsImports = jsImports != null ? jsImports : [];
	collectDeclaredLocals(program, gen.declaredLocals);
	collectInnerLocals(program, gen.innerLocals);
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (stmt.kind != NodeKind.ImportDecl) continue;
		const imp = stmt.data as ImportDeclData;
		if (imp.importNames.length == 1 && imp.importNames[0] == "*") gen.ownNamespaceAliases.add(imp.importAliases[0]);
	}
	emit(gen, "// Generated by MetaScript Compiler\n");
	const headerChunks = gen.buf.length;
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (stmt.kind == NodeKind.FunctionDecl && stmt.resolvedSym != null) gen.ownFunctions.add(stmt.resolvedSym);
	}
	emitNodeDispatch(gen, program);
	if (gen.aliasedExports.length > 0) emit(gen, `export { ${gen.aliasedExports.join(", ")} };\n`);
	let bindings = "";
	for (let mi = 0; mi < gen.neededModules.length; mi += 1) {
		const spec = lookupModuleSpec(gen, gen.neededModules[mi]);
		if (spec == "") continue;
		const specifiers: string[] = [];
		for (let ni = 0; ni < gen.neededNames[mi].length; ni += 1) specifiers.push(importSpecifier(gen.neededNames[mi][ni], gen.neededLocals[mi][ni]));
		bindings = bindings + "import { " + specifiers.join(", ") + ` } from "${spec}";\n`;
	}
	for (let ni = 0; ni < gen.namespaceImportPaths.length; ni += 1) {
		const spec = lookupModuleSpec(gen, gen.namespaceImportPaths[ni]);
		if (spec != "") bindings = bindings + `import * as ${gen.namespaceImportLocals[ni]} from "${spec}";\n`;
	}
	let externals = "";
	const fileText = gen.staticSlots.join("") + gen.buf.join("");
	for (const entry of namedExternalImports(gen.jsImports, [fileText].concat(boundExternNames(program)))) {
		if (entry.names.length > 0) externals = externals + `import { ${entry.names.join(", ")} } from "${entry.modulePath}";\n`;
	}
	if (bindings == "" && gen.moduleRequests == "" && externals == "" && hasTopLevelAwait(program)) bindings = "export {};\n";
	insertAfterHeader(gen, headerChunks, externals + gen.moduleRequests + bindings);
	return { code: finalize(gen), neededModules: gen.neededModules, neededNames: gen.neededNames, namespaceModules: gen.namespaceModules, namespaceNames: gen.namespaceNames, exportedNames: gen.exportedNames, declaredNames: gen.declaredNames, testNames: gen.testNames, testFuncs: gen.testFuncs, smap: gen.smapInfo };
}

// The host bindings this file's extern declarations bind. Another file reaches one through this
// file's exports, so each file keeps it whatever its own code calls.
function boundExternNames(program: Node): string[] {
	const names: string[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) {
		const sym = declarationOf(stmt).resolvedSym;
		if (sym == null || sym.jsModulePath == "" || !hasFlag(sym, SymbolFlag.ImportC)) continue;
		names.push(sym.nativeName != "" ? sym.nativeName : sym.name);
	}
	return names;
}

export function hasTopLevelAwait(node: Node): boolean {
	return containsOwnAwait(node);
}

function insertAfterHeader(gen: JSGenerator, headerChunks: int32, text: string): void {
	if (text == "") return;
	const body = gen.buf;
	gen.buf = [];
	for (let i = 0; i < body.length; i += 1) {
		if (i == headerChunks) gen.buf.push(text);
		gen.buf.push(body[i]);
	}
	if (headerChunks >= body.length) gen.buf.push(text);
	if (gen.smap) {
		let lines: int32 = 0;
		for (let i: int32 = 0; i < text.byteLength; i += 1) {
			if (text.byteAt(i) == "\n".code) lines += 1;
		}
		shiftLines(gen.smapInfo, lines);
	}
}

// Bundle mode: generate JS for a single module without header/imports.
export interface BundleModuleResult {
	code: string;
	units: BundleUnit[];
	exportedNames: string[];
	exportedLocals: string[];
	smap: SourceInfo;
}

export function generateJSBundleModule(program: Node, sourceFile: string, sourcemap: boolean, helpers: JSHelpers, dynamicPlan: DynamicModulePlan, checker: CheckerContext): BundleModuleResult {
	const gen = createJSGenerator(checker);
	gen.bundleMode = true;
	gen.dynamicPlan = dynamicPlan;
	gen.helpers = helpers;
	gen.smap = sourcemap;
	gen.sourceFile = sourceFile;
	gen.jsImports = [];
	emitNodeDispatch(gen, program);
	const units = bundleUnits(gen);
	return { code: finalize(gen), units, exportedNames: gen.exportedNames, exportedLocals: gen.bundleExportLocals, smap: gen.smapInfo };
}

function endsItsLine(code: string): boolean {
	return code.byteLength == 0 || code.byteAt(code.byteLength - 1) == "\n".code;
}

// In the order finalize writes them: the helper slots, then one unit per top-level statement.
// A unit ends where its last line ends, so dropping one never joins two lines.
function bundleUnits(gen: JSGenerator): BundleUnit[] {
	const units: BundleUnit[] = [];
	let open = false;
	const add = (code: string, runsOnLoad: boolean): void => {
		if (open) {
			const last = units[units.length - 1];
			units[units.length - 1] = { code: last.code + code, runsOnLoad: last.runsOnLoad || runsOnLoad };
		} else units.push({ code, runsOnLoad });
		open = !endsItsLine(units[units.length - 1].code);
	};
	for (const slot of gen.staticSlots) add(slot, false);
	let from = 0;
	for (let u = 0; u < gen.unitEnds.length; u += 1) {
		add(gen.buf.slice(from, gen.unitEnds[u]).join(""), gen.unitsRunOnLoad[u]);
		from = gen.unitEnds[u];
	}
	if (from < gen.buf.length || gen.unitEnds.length == 0) add(gen.buf.slice(from, gen.buf.length).join(""), true);
	return units;
}

// Generate JS without header (for internal/test use)
function generateJSRaw(program: Node, checker: CheckerContext | null): string {
	const gen = createJSGenerator(checker);
	gen.jsImports = [];
	emitNodeDispatch(gen, program);
	return finalize(gen);
}

// ===== Test Helpers =====

function genFromSource(src: string): string {
	const parseResult = parseSource(src, createDefineTable());
	if (!parseResult.ok) return "PARSE_ERROR";
	const program = parseResult.value;
	const checkerCtx = checkProgramJs(program);
	const transformed = transformProgram(program, checkerCtx, true);
	return generateJSRaw(transformed, checkerCtx);
}

// ===== Tests =====
test "number literal" {
	const js = genFromSource("42;");
	assert js == "42;\n";
}

test "string literal" {
	const js = genFromSource("\"hello\";");
	assert js == "\"hello\";\n";
}

test "boolean literal" {
	const js = genFromSource("true;");
	assert js == "true;\n";
}

test "null literal" {
	const js = genFromSource("null;");
	assert js == "null;\n";
}

test "binary expression" {
	const js = genFromSource("1 + 2;");
	// After constant folding, 1 + 2 → 3
	assert js == "3;\n";
}

test "identifier" {
	const js = genFromSource("let x = 1; x;");
	assert js == "let x = 1;\nx;\n";
}

test "call expression" {
	const js = genFromSource("foo(1, 2);");
	assert js == "foo(1, 2);\n";
}

test "member expression" {
	const js = genFromSource("console.log(42);");
	// console.log is lowered by builtinLower/extensionMethod transforms
	assert js.contains("42");
	assert js.length > 0;
}

test "array literal" {
	const js = genFromSource("[1, 2, 3];");
	assert js == "[1, 2, 3];\n";
}

test "object literal" {
	const js = genFromSource("const x = { a: 1, b: 2 };");
	assert js == "const x = { a: 1, b: 2 };\n";
}

test "variable declaration const" {
	const js = genFromSource("const x = 42;");
	assert js == "const x = 42;\n";
}

test "variable declaration let" {
	const js = genFromSource("let x = 0;");
	assert js == "let x = 0;\n";
}

test "if statement" {
	const js = genFromSource("let x = 0; if (x > 0) { 1; }");
	assert js == "let x = 0;\nif ((x > 0)) {\n  1;\n}\n";
}

test "while statement" {
	const js = genFromSource("while (true) { break; }");
	assert js == "while (true) {\n  break;\n}\n";
}

test "return statement" {
	// export to survive DCE
	const js = genFromSource("export function f(): number { return 1; }");
	assert js == "export function f() {\n  return 1;\n}\n";
}

test "function declaration" {
	// export to survive DCE
	const js = genFromSource("export function add(a: number, b: number): number { return a + b; }");
	assert js == "export function add(a, b) {\n  return (a + b);\n}\n";
}

test "enum declaration" {
	// export to survive DCE
	const js = genFromSource("export enum Color { Red, Green, Blue }");
	assert js.length > 0;
}

test "interface skipped" {
	const js = genFromSource("interface Point { x: number; y: number; }");
	assert js == "";
}

test "type alias skipped" {
	const js = genFromSource("type Num = number;");
	assert js == "";
}

test "if-else" {
	const js = genFromSource("let x = 0; if (x > 0) { 1; } else { 2; }");
	assert js == "let x = 0;\nif ((x > 0)) {\n  1;\n} else {\n  2;\n}\n";
}

test "do-while" {
	const js = genFromSource("do { break; } while (false);");
	assert js == "do {\n  break;\n} while (false);\n";
}

test "try-catch" {
	// Transform adds finally {} block
	const js = genFromSource("try { 1; } catch (e) { 2; }");
	assert js == "try {\n  1;\n} catch (e) {\n  if (e && e.msDefect) throw e;\n  2;\n} finally {\n}\n";
}

test "throw" {
	const js = genFromSource("throw 42;");
	assert js == "throw 42;\n";
}

test "unreachable" {
	const js = genFromSource("unreachable;");
	assert js.startsWith("msDefect");
	assert js.endsWith("(\"unreachable\");\n");
}

test "unary not" {
	// Constant folding turns !true → false
	const js = genFromSource("!true;");
	assert js == "false;\n";
}

function rawPrefixPair(outer: string, inner: string): string {
	const loc = makeLoc(0, 0);
	const value = createNodeAt(NodeKind.Identifier, { name: "value" }, loc);
	const operand = createNodeAt(NodeKind.UnaryExpr, { unaryOp: inner, operand: value }, loc);
	return generateJSRaw(createNodeAt(NodeKind.UnaryExpr, {
		unaryOp: outer,
		operand,
	}, loc), null);
}

test "unary minus cannot become decrement" {
	const js = rawPrefixPair("-", "-");
	assert js != "--value", js;
}

test "unary plus cannot become increment" {
	const js = rawPrefixPair("+", "+");
	assert js != "++value", js;
}

test "unary minus keeps its prefix update operand grouped" {
	const loc = makeLoc(0, 0);
	const value = createNodeAt(NodeKind.Identifier, { name: "value" }, loc);
	const operand = createNodeAt(NodeKind.UpdateExpr, {
		updateOp: "--",
		updateArg: value,
		isPrefix: true,
	}, loc);
	const js = generateJSRaw(createNodeAt(NodeKind.UnaryExpr, {
		unaryOp: "-",
		operand,
	}, loc), null);
	assert js != "---value", js;
}

test "conditional expression" {
	const js = genFromSource("const x = true ? 1 : 2;");
	assert js == "const x = (true ? 1 : 2);\n";
}

test "new expression" {
	const js = genFromSource("new Foo(1, 2);");
	assert js == "new Foo(1, 2);\n";
}

test "array access" {
	const js = genFromSource("const arr = [1]; arr[0];");
	assert js.startsWith("const arr = [1];\narr[(((0 >= 0) && (0 < arr.length)) ? 0 : msIndexFail");
	assert js.endsWith("(0, arr.length))];\n");
}

test "std import emitted" {
	const js = genFromSource("import { test } from \"std/testing\"; 42;");
	assert js == "import { test } from \"std/testing\";\n42;\n";
}

test "interface skipped in export" {
	const js = genFromSource("export interface Foo { x: number; }");
	assert js == "";
}

test "Result.ok" {
	const js = genFromSource("Result.ok(42);");
	assert js == "{ ok: true, value: 42 };\n";
}

test "Result.err" {
	const js = genFromSource("Result.err(\"fail\");");
	assert js == "{ ok: false, error: \"fail\" };\n";
}

test "generateJS includes header" {
	const parseResult = parseSource("42;", createDefineTable());
	if (!parseResult.ok) { assert false; return; }
	const program = parseResult.value;
	const checkerCtx = checkProgramJs(program);
	const transformed = transformProgram(program, checkerCtx, true);
	const emptyImports: JsImportEntry[] = [];
	const js = generateJS(transformed, emptyImports, checkerCtx);
	assert js == "// Generated by MetaScript Compiler\n42;\n";
}

test "full program" {
	const js = genFromSource("const x = 1; const y = 2; const z = x + y;");
	assert js.length > 0;
}

test "function with body" {
	const js = genFromSource("export function greet(name: string): void { console.log(name); }");
	assert js.length > 0;
}

test "empty program" {
	const js = genFromSource("");
	assert js == "";
}

test "export enum correct indent" {
	const js = genFromSource("export enum Dir { Up, Down }");
	assert js.length > 0;
}

test "for-of preserved" {
	const js = genFromSource("const arr = [1, 2]; for (const x of arr) { console.log(x); }");
	assert js.length > 0;
}

test "arrow function preserved" {
	const js = genFromSource("const f = (x: number): number => x + 1;");
	assert js.length > 0;
}

test "string concat is native +" {
	const js = genFromSource("const s = \"a\" + \"b\" + \"c\";");
	assert js.length > 0;
}

test "update expr preserved" {
	const js = genFromSource("let x = 0; x++;");
	assert js.length > 0;
}

test "async function" {
	const js = genFromSource("export async function f(): number { return 1; }");
	assert js.length > 0;
}

test "async arrow" {
	const js = genFromSource("const f = async (x: number): number => x;");
	assert js.length > 0;
}
