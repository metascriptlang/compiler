import { Node, NodeKind, NodeFlag, SourceLocation, createNodeAt, makeLoc, ProgramData, FunctionDeclData, ClassDeclData, ActorDeclData, InterfaceDeclData, EnumDeclData, TypeAliasDeclData, ExternDeclData, ExternKind, MacroDeclData, ImportDeclData, ExportDeclData, VariableDeclData, DecoratedDeclData, PropertyDeclData, MethodDeclData, ConstructorDeclData, MacroInvocationData, StringLiteralData, BooleanLiteralData, DeclKind, Type, Symbol, SymbolKind, SymbolState, NumberLiteralData, UnaryExprData, BinaryExprData, MemberExprData, IdentifierData, TypeKind, AttachedOp, BuiltinKind, backEdges } from "../ast/node";
import { ITERATOR_HELPER_NEEDS_SOURCE } from "./iteratorHelperTexts";
import { wasmMisuse, extractDecoratorInfo, intrinsicBuiltinOf, hasIntrinsicDecorator, stripIntrinsicMemberWrappers, decoratorNamed, exportedFunctionOf, exportedStructOf, reloadHandlerDecorator, inlineMemberMisuse, expandDeclPattern } from "./decoratorHelpers";
import { expandAutoAccessors, isAutoAccessorField } from "./autoAccessor";
import { expandParamProperties, hasParamProperties, isParamProperty } from "./paramProperty";
import { isBuiltinStubHeader } from "../utils/path";
import { inferredType, noneType, freshPrimitive, freshRef, createModuleNamespace, createStruct, createEnum, createTypeRef, createFunction, assignType, int32Type, getSysType, stringType, createPrimitive } from "./types";
import { builtinKindName, builtinKindNamed, defineSymbol, defineSymbolAs, redefineSymbol, makeSymbol, makeSymbolState, initSymbol, lookupSymbol, lookupLocal, setFlag, hasFlag, SymbolFlag, openScope, closeScope, ScopeKind, RoutineFlag, routineFlagSet, isCTagSpelling } from "./symbol";
import { constantLiteralOf, integerValueFits, typedIntegerLiteral } from "./constFold";
import { makeIntNumber } from "./literalNodes";
import { mintingCtx, receiverBaseName, isEngineCheckMode, stdPathOf, CheckerContext, ExportedSymInfo, exportSym, exportSymAs, noteImported, buildExportInfo, addError, findExportedSymbol, findModuleExports, registerExtension, createExtMethod, isStaticExtensionFlag, isGenericFn, getExtTypeName, sgRecordSym, dispatchRecordMethod, nextDisamb, addRuntimeConverter, reportDuplicateConverter, stampOwner, stampItem, replicaOriginOf, isStaticExtensionSym, newSym, isExportedBy, isNativePattern, reexportExt, isOutsideResolvedStd, routineKindFlag } from "./context";
import { isGlobalImport } from "./prelude";
import { adoptCtorRoutines, ctorTablesOf } from "./ctorRoutine";
import { definedValue, hasSymbol, createDefineTable } from "../compiler/defines";
import { isCHeaderPath } from "../module/loader";
import { tiersDeclaring, raiserRefusal } from "../module/tiers";
import { getModuleDir, appendFlag, findChar, parseIntegerLiteral, integerLiteralFits, integerDefineText } from "../utils/string";
import { isDigit } from "../lexer/chars";
import { normalize } from "std/fs/path";
import { quoteCcArg } from "../utils/commandLine";
import { declGenericParams, shareHeldSymbol, shareHeldType } from "./types";
import { forEachChild } from "../ast/visitor";
import { isRoutineOrTestNode } from "../ast/shape";
import { callDecoratorDefers, callCheckExpr } from "./checkerCallbacks";
import { refuseComputedGotoDecorator } from "./computedGoto";
import { mangleModuleName, buildModuleNameRoots, mangleFieldName } from "../codegen/c/names";
import { setOpByKey, getOpByKey } from "../codegen/c/types";

// ===== Top-Level Collector =====

export function collectTopLevel(ctx: CheckerContext, program: Node): void {
	const stmts = program.data as ProgramData;
	for (const stmt of stmts.programStmts) noteExplicitExportNames(ctx, stmt);
	for (const stmt of stmts.programStmts) collectTopLevelStmt(ctx, stmt);
	refuseDeclaredNamesInWhen(ctx, program);
}

interface DeclaredName {
	where: string;
	line: int32;
	intDefine: boolean;
}

function isIntDefineStatement(stmt: Node): boolean {
	let node = stmt;
	while (node.kind == NodeKind.ExportDecl || node.kind == NodeKind.DecoratedDecl) {
		if (node.kind == NodeKind.ExportDecl) {
			node = (node.data as ExportDeclData).exportedDecl;
			continue;
		}
		const dd = node.data as DecoratedDeclData;
		if (decoratorNamed(dd.decorators, "intDefine") != null) return true;
		node = dd.decoratedNode;
	}
	return false;
}

function declaredNames(stmts: Node[]): Map<string, DeclaredName> {
	const names = new Map<string, DeclaredName>();
	for (const stmt of stmts) {
		const decl = declOfStatement(stmt);
		const line = decl.location.line;
		if (decl.kind == NodeKind.ImportDecl) {
			if (stmt.kind == NodeKind.ExportDecl) continue;
			for (const alias of (decl.data as ImportDeclData).importAliases) names.set(alias, { where: `imports ${alias} at line ${line}`, line, intDefine: false });
			continue;
		}
		const name = getDeclName(decl);
		if (name != "") names.set(name, { where: `declares ${name} at line ${line}`, line, intDefine: isIntDefineStatement(stmt) });
	}
	return names;
}

function refuseDeclaredNamesInWhen(ctx: CheckerContext, program: Node): void {
	const data = program.data as ProgramData;
	const reads = data.whenReadNames ?? [];
	if (reads.length == 0) return;
	const at = data.whenReadLocations ?? [];
	const declared = declaredNames(data.programStmts);
	for (let i = 0; i < reads.length; i += 1) {
		const name = reads[i];
		const found = declared.get(name);
		if (found == null) continue;
		if (found.intDefine && found.line < at[i].line) {
			addError(ctx, `a 'when' condition names '${name}', an @intDefine const whose initializer is not an integer literal (4 or -4), so the 'when' has no value to read: write an integer literal initializer`, at[i].line, at[i].column);
			continue;
		}
		addError(ctx, `a 'when' condition names '${name}', and this module ${found.where}; 'when' reads build flags, and a module name only when it is an @intDefine const declared above the 'when', so this would read the flag '${name}': write 'if (${name} == 4)', or declare it '@intDefine' above the 'when'`, at[i].line, at[i].column);
	}
}

function noteExplicitExportNames(ctx: CheckerContext, stmt: Node): void {
	let node = stmt;
	while (node.kind == NodeKind.DecoratedDecl) {
		node = (node.data as DecoratedDeclData).decoratedNode;
	}
	if (node.kind != NodeKind.ExportDecl) return;
	const decl = (node.data as ExportDeclData).exportedDecl;
	if (decl.kind == NodeKind.ImportDecl) {
		const imp = decl.data as ImportDeclData;
		if (imp.importNames.length == 1 && imp.importNames[0] == "*") return;
		const source = findModuleExports(ctx.exportRegistry, resolveImportSourcePath(ctx, imp.importSource));
		for (let i = 0; i < imp.importAliases.length; i++) {
			if (source != null) {
				let bindsName = false;
				for (const info of source.symbols) {
					if (info.name == imp.importNames[i] && !isStaticExtensionSym(info.sym)) bindsName = true;
				}
				if (!bindsName) continue;
			}
			ctx.explicitExportNames.add(imp.importAliases[i]);
		}
	} else {
		const local = declOfStatement(decl);
		if (local.kind == NodeKind.FunctionDecl
			&& isStaticExtensionFlag((local.data as FunctionDeclData).fnFlags)) return;
		const name = getDeclName(decl);
		if (name != "") ctx.explicitExportNames.add(name);
	}
}

export function collectTopLevelStmt(ctx: CheckerContext, stmt: Node): void {
	if (ctx.adoptStmt != null) ctx.adoptStmt(stmt);
	if (callDecoratorDefers(ctx, stmt)) {
		collectDeclMint(ctx, stmt);
		return;
	}
	collectDecl(ctx, stmt);
}

function collectDeclMint(ctx: CheckerContext, stmt: Node): void {
	let node = stmt;
	if (node.kind == NodeKind.DecoratedDecl) {
		const dd = node.data as DecoratedDeclData;
		if (dd.decoratedNode == null) return;
		node = dd.decoratedNode;
	}
	let exported = false;
	let decl = node;
	if (node.kind == NodeKind.ExportDecl) {
		const ed = node.data as ExportDeclData;
		if (ed.exportedDecl == null) return;
		exported = true;
		decl = ed.exportedDecl;
	}
	if (decl.kind == NodeKind.ClassDecl) {
		mintClass(ctx, decl);
	} else if (decl.kind == NodeKind.ActorDecl) {
		mintActor(ctx, decl);
	} else {
		return;
	}
	const sym = decl.resolvedSym;
	if (sym == null) return;
	if (sym.symbolKind != SymbolKind.Class && sym.symbolKind != SymbolKind.Actor) return;
	setFlag(sym, SymbolFlag.Forward);
	if (exported) exportSym(ctx, sym);
	if (stmt.kind == NodeKind.DecoratedDecl) applyDecoratedInfo(ctx, stmt);
}

export function collectOneStatement(ctx: CheckerContext, node: Node): void {
	if (ctx.adoptStmt != null) ctx.adoptStmt(node);
	collectDecl(ctx, node);
}

function collectDecl(ctx: CheckerContext, node: Node): void {
	match (node.kind) {
		NodeKind.FunctionDecl => collectFunction(ctx, node),
		NodeKind.ClassDecl => collectClass(ctx, node),
		NodeKind.ActorDecl => collectActor(ctx, node),
		NodeKind.InterfaceDecl => collectInterface(ctx, node),
		NodeKind.StructDecl => collectStruct(ctx, node),
		NodeKind.EnumDecl => collectEnumDecl(ctx, node),
		NodeKind.TypeAliasDecl => collectTypeAlias(ctx, node),
		NodeKind.ExternDecl => collectExtern(ctx, node),
		NodeKind.MacroDecl => collectMacro(ctx, node),
		NodeKind.ImportDecl => collectImport(ctx, node),
		NodeKind.ExportDecl => collectExport(ctx, node),
		NodeKind.DecoratedDecl => collectDecorated(ctx, node),
		NodeKind.VariableDecl => {
			collectVariable(ctx, node);
			// Reference parity: global flag on module-level variables
			const gSym = lookupLocal(ctx.table, (node.data as VariableDeclData).declName);
			if (gSym != null) setFlag(gSym, SymbolFlag.Global);
		},
		_ => {},
	};
}

// ===== Local-Only Collector (Phase 1 — skips imports) =====
// Registers module's own declarations without processing imports.
// Used by preRegisterStdModule for lightweight export pre-population.
// For full export registration (with field type resolution), use collectTopLevel instead.

export function collectTopLevelLocal(ctx: CheckerContext, program: Node): void {
	const stmts = program.data as ProgramData;
	for (const stmt of stmts.programStmts) {
		collectDeclLocal(ctx, stmt);
	}
}

function collectDeclLocal(ctx: CheckerContext, node: Node): void {
	match (node.kind) {
		NodeKind.FunctionDecl => collectFunction(ctx, node),
		NodeKind.ClassDecl => collectClass(ctx, node),
		NodeKind.ActorDecl => collectActor(ctx, node),
		NodeKind.InterfaceDecl => collectInterface(ctx, node),
		NodeKind.StructDecl => collectStruct(ctx, node),
		NodeKind.EnumDecl => collectEnumDecl(ctx, node),
		NodeKind.TypeAliasDecl => collectTypeAlias(ctx, node),
		NodeKind.ExternDecl => collectExtern(ctx, node),
		NodeKind.MacroDecl => collectMacro(ctx, node),
		NodeKind.ImportDecl => {},  // skip — caller handles imports separately or not at all
		NodeKind.ExportDecl => collectExportLocal(ctx, node),
		NodeKind.DecoratedDecl => {
			const dd = node.data as DecoratedDeclData;
			collectDeclLocal(ctx, dd.decoratedNode);
			const sym = declOfStatement(dd.decoratedNode).resolvedSym;
			if (sym != null) {
				const info = extractDecoratorInfo(ctx, node);
				if (info.nativeName != "" && sym.nativeName == "") sym.nativeName = formatExternName(ctx, "declaration", sym.name, info.nativeName, node.location);
				const kind = stdBuiltinKind(ctx, info.builtinName, node);
				if (kind != BuiltinKind.None) sym.builtinKind = kind;
			}
		},
		NodeKind.VariableDecl => {
			collectVariable(ctx, node);
			const gSym2 = lookupLocal(ctx.table, (node.data as VariableDeclData).declName);
			if (gSym2 != null) setFlag(gSym2, SymbolFlag.Global);
		},
		_ => {},
	};
}

export function markDeclMethodsExported(ctx: CheckerContext, decl: Node): void {
	if (decl.kind == NodeKind.ClassDecl) {
		markClassMethodsExported(ctx, decl);
		return;
	}
	if (decl.kind != NodeKind.ActorDecl) return;
	const ad = decl.data as ActorDeclData;
	for (let ai = 0; ai < ad.actorBody.length; ai += 1) {
		const mSym = ad.actorBody[ai].resolvedSym;
		if (mSym != null) {
			exportSym(ctx, mSym);
		}
	}
}

// Mark class method symbols as exported so they're injected cross-module via injectPrelude.
function markClassMethodsExported(ctx: CheckerContext, classNode: Node): void {
	const cd = classNode.data as ClassDeclData;
	for (let ci = 0; ci < cd.classBody.length; ci += 1) {
		// Use resolvedSym set by collectClassMethod — avoids overload ambiguity
		const methodSym = cd.classBody[ci].resolvedSym;
		if (methodSym != null) {
			exportSym(ctx, methodSym);
		}
	}
}

export function staticExtSymOf(decl: Node): Symbol | null {
	if (decl.kind != NodeKind.FunctionDecl) return null;
	const fd = decl.data as FunctionDeclData;
	if (!isStaticExtensionFlag(fd.fnFlags)) return null;
	return decl.resolvedSym;
}

function collectExportLocal(ctx: CheckerContext, node: Node): void {
	const d = node.data as ExportDeclData;
	// Re-export from import: skip in Phase 1 (registry not ready for cross-module)
	if (d.exportedDecl.kind == NodeKind.ImportDecl) return;
	// Regular export: collect the inner declaration and mark exported
	collectDeclLocal(ctx, d.exportedDecl);
	// A static member is not in scope, so the name lookup below would either miss
	// it or mark an unrelated same-named free function.
	const staticMemberSym = staticExtSymOf(d.exportedDecl);
	if (staticMemberSym != null) {
		exportSym(ctx, staticMemberSym);
		return;
	}
	const name = getDeclName(d.exportedDecl);
	if (name != "") {
		const sym = lookupSymbol(ctx.table, name);
		if (sym != null) {
			exportSym(ctx, sym);
			// For overloaded functions (e.g. asString on uint8[] and JsonValue),
			// the just-defined symbol may be in overloads[]. Mark the latest overload
			// as exported — it's the one that was just defined by collectDeclLocal above.
			if (sym.overloads.length > 0) {
				exportSym(ctx, sym.overloads[sym.overloads.length - 1]);
			}
		}
	}
	if (d.exportedDecl.kind == NodeKind.ClassDecl) {
		markClassMethodsExported(ctx, d.exportedDecl);
	}
	if (d.exportedDecl.kind == NodeKind.ActorDecl) {
		const ad = d.exportedDecl.data as ActorDeclData;
		for (let ai = 0; ai < ad.actorBody.length; ai += 1) {
			const methodSym = ad.actorBody[ai].resolvedSym;
			if (methodSym != null) {
				exportSym(ctx, methodSym);
			}
		}
	}
}

export function collectVariable(ctx: CheckerContext, node: Node): void {
	const d = node.data as VariableDeclData;
	const mutable = d.declKind != DeclKind.Const;
	const sym = declSymbol(ctx, node, d.declName, SymbolKind.Variable, freshPrimitive(TypeKind.Inferred), mutable);
	sym.symbolType.sym = sym;
	defineOrError(ctx, sym, node);
	// Reference parity: attach symbol to VarDecl node (like FunctionDecl).
	// DRC uses this for unique naming (s.loc.snippet equivalent).
	// Note: checkPass overwrites this with the type-inferred symbol for checker-visited VarDecls.
	node.resolvedSym = sym;
	if (isComptimeNodeAliasDecl(d)) {
		setFlag(sym, SymbolFlag.ComptimeNodeAlias);
		sym.declNode = d.initializer;
	}
}

export function isComptimeNodeAliasDecl(d: VariableDeclData): boolean {
	return d.declKind == DeclKind.Const && d.initializer != null && d.declType == ""
		&& (d.initializer.kind == NodeKind.JSXElement || d.initializer.kind == NodeKind.JSXFragment);
}

// ===== Decorator Handling =====

export function classMemberDecl(member: Node): Node {
	if (member.kind == NodeKind.DecoratedDecl) {
		const dd = member.data as DecoratedDeclData;
		if (dd.decoratedNode != null) return dd.decoratedNode;
	}
	return member;
}

export function collectDecorated(ctx: CheckerContext, node: Node): void {
	const dd = node.data as DecoratedDeclData;
	collectDecl(ctx, dd.decoratedNode);
	applyDecoratedInfo(ctx, node);
}

export function applyDecoratedInfo(ctx: CheckerContext, node: Node): void {
	const dd = node.data as DecoratedDeclData;
	const exportNameRejected = reportExportNameMisuse(ctx, dd);
	refuseComputedGotoDecorator(ctx, dd.decorators);
	turnChecksOff(ctx, dd);
	const declName = getDeclName(dd.decoratedNode);
	if (declName == "") return;
	const staticMember = staticExtSymOf(declOfStatement(dd.decoratedNode));
	const named = staticMember == null ? lookupSymbol(ctx.table, declName) : null;
	if (staticMember == null && named == null) return;
	const sym = staticMember ?? declaredSymbolOf(dd.decoratedNode, named!);
	declareHookError(ctx, dd, sym);
	const info = extractDecoratorInfo(ctx, node);
	const handlerName = reloadHandlerExportName(ctx, dd, sym, declName);
	const exportName = handlerName != "" ? handlerName : exportNameRejected ? "" : info.exportName;
	const kind = stdBuiltinKind(ctx, info.builtinName, node);
	if (kind != BuiltinKind.None) sym.builtinKind = kind;
	if (exportName != "") sym.exportName = exportName;
	const declPattern = acceptedCodegenDecl(ctx, dd);
	if (declPattern != "") sym.codegenDecl = declPattern;
	if (info.throws) setFlag(sym, SymbolFlag.Throws);
	if (info.compilerFunc) registerCompilerFunc(ctx, sym);
	if (info.borrow) markBorrow(ctx, dd, sym);
	if (info.compileTime && sym.symbolKind == SymbolKind.Function) setFlag(sym, SymbolFlag.CompileTime);
	if (acceptsInline(ctx, dd)) setFlag(sym, SymbolFlag.Inline);
	if (acceptsThreadLocal(ctx, dd)) setFlag(sym, SymbolFlag.ThreadLocal);
	applyIntDefine(ctx, dd);
	const noInitDec = decoratorNamed(dd.decorators, "noInit");
	if (noInitDec != null) addError(ctx, "@noInit applies to a local let", noInitDec.location.line, noInitDec.location.column);
	if (acceptsWasm(ctx, dd) && sym.symbolKind == SymbolKind.Function) setFlag(sym, SymbolFlag.Wasm);
	if (info.noInline) {
		if (sym.symbolKind != SymbolKind.Function) addError(ctx, `@noinline applies to a function, not to '${declName}'`, node.location.line, node.location.column);
		else if (hasFlag(sym, SymbolFlag.Inline)) addError(ctx, `'${declName}' cannot be both @inline and @noinline`, node.location.line, node.location.column);
		else setFlag(sym, SymbolFlag.NoInline);
	}
	if (info.jsHost) {
		if (sym.symbolKind != SymbolKind.Class) addError(ctx, `@jsHost applies to a class, not to '${declName}'`, node.location.line, node.location.column);
		else if (ctx.modulePath != "" && isOutsideResolvedStd(ctx, ctx.modulePath)) addError(ctx, `@jsHost is reserved for the standard library, and '${ctx.modulePath}' is not one of its modules`, node.location.line, node.location.column);
		else setFlag(sym, SymbolFlag.JsHost);
	}
	if (info.iteratorHelper) {
		const problem = iteratorHelperMisuse(ctx, dd);
		if (problem != "") addError(ctx, problem, node.location.line, node.location.column);
		else setFlag(sym, SymbolFlag.IteratorHelper);
	}
}

function iteratorHelperMisuse(ctx: CheckerContext, dd: DecoratedDeclData): string {
	const fn = exportedFunctionOf(dd.decoratedNode);
	if (fn == null) return "@iteratorHelper applies to a module-level generator function";
	const fd = fn.data as FunctionDeclData;
	const kind = routineKindFlag(fd.fnFlags);
	if (kind == "async_generator") return "@iteratorHelper does not apply to an async generator; it applies to a synchronous generator function";
	if (kind != "generator" || fd.fnBody == null) return "@iteratorHelper applies to a generator function with a body";
	if (fd.params.length == 0) return ITERATOR_HELPER_NEEDS_SOURCE;
	return "";
}

function acceptedCodegenDecl(ctx: CheckerContext, dd: DecoratedDeclData): string {
	const dec = decoratorNamed(dd.decorators, "codegenDecl");
	if (dec == null) return "";
	const md = dec.data as MacroInvocationData;
	const problem = codegenDeclMisuse(md, dd.decoratedNode);
	if (problem == "") return (md.macroArgs[0].data as StringLiteralData).value;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return "";
}

function codegenDeclMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length != 1 || md.macroArgs[0].kind != NodeKind.StringLiteral) {
		return "@codegenDecl takes one string literal: the C declaration, with $1 the type, $2 the name and $3 a function's parameters";
	}
	const pattern = (md.macroArgs[0].data as StringLiteralData).value;
	const fn = exportedFunctionOf(decorated);
	if (fn != null) {
		return declPatternMisuse(pattern, ["$1", "$2", "$3"]);
	}
	const decl = declOfStatement(decorated);
	if (decl.kind == NodeKind.ExternDecl) return "@codegenDecl writes the declaration this module emits, and an extern declaration is declared by its header";
	if (decl.kind != NodeKind.VariableDecl || (decl.data as VariableDeclData).declKind != DeclKind.Let) return "@codegenDecl applies to a module-level function or let";
	return declPatternMisuse(pattern, ["$1", "$2"]);
}

function declPatternMisuse(pattern: string, parts: string[]): string {
	const expanded = expandDeclPattern(pattern, parts);
	return expanded.ok ? "" : `@codegenDecl("${pattern}") ${expanded.error}`;
}

function stdBuiltinKind(ctx: CheckerContext, name: string, decl: Node): BuiltinKind {
	if (name == "") return BuiltinKind.None;
	if (ctx.modulePath != "" && isOutsideResolvedStd(ctx, ctx.modulePath)) {
		addError(ctx, `@builtin("${name}") is reserved for the standard library, and '${ctx.modulePath}' is not one of its modules`, decl.location.line, decl.location.column);
		return BuiltinKind.None;
	}
	const kind = builtinKindNamed(name);
	if (kind == null) addError(ctx, `@builtin("${name}") names no compiler builtin`, decl.location.line, decl.location.column);
	return kind ?? BuiltinKind.None;
}

function acceptsInline(ctx: CheckerContext, dd: DecoratedDeclData): boolean {
	const dec = decoratorNamed(dd.decorators, "inline");
	if (dec == null) return false;
	const problem = inlineMisuse(dec.data as MacroInvocationData, dd);
	if (problem == "") return true;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return false;
}

function acceptsWasm(ctx: CheckerContext, dd: DecoratedDeclData): boolean {
	const dec = decoratorNamed(dd.decorators, "wasm");
	if (dec == null) return false;
	const problem = wasmMisuse(dec.data as MacroInvocationData, dd.decoratedNode);
	if (problem == "") return true;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return false;
}

function acceptsThreadLocal(ctx: CheckerContext, dd: DecoratedDeclData): boolean {
	const dec = decoratorNamed(dd.decorators, "threadLocal");
	if (dec == null) return false;
	const problem = threadLocalMisuse(dec.data as MacroInvocationData, dd.decoratedNode);
	if (problem == "") return true;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return false;
}

function intDefineKind(typeName: string): TypeKind | null {
	return match (typeName) {
		"int8" => TypeKind.Int8, "int16" => TypeKind.Int16, "int32" => TypeKind.Int32, "int64" => TypeKind.Int64,
		"uint8" => TypeKind.Uint8, "uint16" => TypeKind.Uint16, "uint32" => TypeKind.Uint32, "uint64" => TypeKind.Uint64,
		_ => null,
	};
}

function intDefineMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length > 0) return "@intDefine takes no arguments: the define is named as the const is";
	const decl = declOfStatement(decorated);
	if (decl.kind != NodeKind.VariableDecl || (decl.data as VariableDeclData).declKind != DeclKind.Const) return "@intDefine applies to a module-level const";
	const d = decl.data as VariableDeclData;
	if (intDefineKind(d.declType.trim()) == null) return `@intDefine const '${d.declName}' takes an integer type (int8 to uint64), not '${d.declType}'`;
	const literal = d.initializer != null && d.initializer.kind == NodeKind.UnaryExpr && (d.initializer.data as UnaryExprData).unaryOp == "-" ? (d.initializer.data as UnaryExprData).operand : d.initializer;
	if (literal == null || literal.kind != NodeKind.NumberLiteral || (literal.data as NumberLiteralData).isFloat) return `@intDefine const '${d.declName}' takes an integer literal initializer (4 or -4), the value used when no define is given`;
	return "";
}

function applyIntDefine(ctx: CheckerContext, dd: DecoratedDeclData): void {
	const dec = decoratorNamed(dd.decorators, "intDefine");
	if (dec == null) return;
	const problem = intDefineMisuse(dec.data as MacroInvocationData, dd.decoratedNode);
	if (problem != "") {
		addError(ctx, problem, dec.location.line, dec.location.column);
		return;
	}
	const d = declOfStatement(dd.decoratedNode).data as VariableDeclData;
	const defines = ctx.defines;
	if (!hasSymbol(defines, d.declName)) return;
	const text = definedValue(defines, d.declName);
	const at = d.initializer.location;
	if (!integerDefineText(text)) {
		addError(ctx, `@intDefine const '${d.declName}' was set to an invalid integer: '${text}' (-d:${d.declName}=<decimal integer>)`, at.line, at.column);
		return;
	}
	const typeName = d.declType.trim();
	const type = createPrimitive(intDefineKind(typeName)!);
	const negative = text.startsWith("-");
	const digits = negative || text.startsWith("+") ? text.slice(1, text.length) : text;
	const value = parseIntegerLiteral(negative ? "-" + digits : digits);
	const inRange = integerLiteralFits(digits) && (typeName.startsWith("u")
		? (!negative || value == 0) && (typeName == "uint64" || integerValueFits(value, type))
		: (negative ? value <= 0 : value >= 0) && integerValueFits(value, type));
	if (!inRange) {
		addError(ctx, `@intDefine const '${d.declName}' was set to ${text}, outside ${typeName} (-d:${d.declName}=<value in range>)`, at.line, at.column);
		return;
	}
	d.initializer = typedIntegerLiteral(value, type, at);
}

function turnChecksOff(ctx: CheckerContext, dd: DecoratedDeclData): void {
	const dec = decoratorNamed(dd.decorators, "checks");
	if (dec == null) return;
	const problem = ctx.modulePath != "" && isOutsideResolvedStd(ctx, ctx.modulePath)
		? `@checks(false) is reserved for the standard library, and '${ctx.modulePath}' is not one of its modules`
		: checksOffMisuse(dec.data as MacroInvocationData, dd.decoratedNode);
	if (problem != "") {
		addError(ctx, problem, dec.location.line, dec.location.column);
		return;
	}
	const fd = exportedFunctionOf(dd.decoratedNode)!.data as FunctionDeclData;
	if (routineFlagSet(fd.fnFlags).has(RoutineFlag.ChecksOff)) return;
	fd.fnFlags = fd.fnFlags == "" ? "checksOff" : fd.fnFlags + "|checksOff";
	routineFlagSet(fd.fnFlags);
}

// `@error("reason")` on an onCopy marks the copy unavailable: the analyzer refuses each copy that needs it and prints the reason.
function declareHookError(ctx: CheckerContext, dd: DecoratedDeclData, sym: Symbol): void {
	const dec = decoratorNamed(dd.decorators, "error");
	if (dec == null) return;
	const problem = ctx.modulePath != "" && isOutsideResolvedStd(ctx, ctx.modulePath)
		? `@error is reserved for the standard library, and '${ctx.modulePath}' is not one of its modules`
		: errorHookMisuse(dec.data as MacroInvocationData, dd.decoratedNode);
	if (problem != "") {
		addError(ctx, problem, dec.location.line, dec.location.column);
		return;
	}
	sym.errorReason = ((dec.data as MacroInvocationData).macroArgs[0].data as StringLiteralData).value;
}

function errorHookMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length != 1 || md.macroArgs[0].kind != NodeKind.StringLiteral) return "@error takes one string literal: the reason a copy is refused";
	const fn = exportedFunctionOf(decorated);
	if (fn == null) return "@error applies to an onCopy extension";
	const fd = fn.data as FunctionDeclData;
	if (fd.fnName != "onCopy" || getExtTypeName(fd.fnFlags) == "" || isStaticExtensionFlag(fd.fnFlags)) return "@error applies to an onCopy extension";
	if (fd.fnBody == null) return "@error needs an onCopy with a body";
	return "";
}

function checksOffMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length != 1 || md.macroArgs[0].kind != NodeKind.BooleanLiteral || (md.macroArgs[0].data as BooleanLiteralData).boolValue) return "@checks takes one argument, false";
	const fn = exportedFunctionOf(decorated);
	if (fn == null) return "@checks(false) applies to a module-level function";
	const fd = fn.data as FunctionDeclData;
	const flags = routineFlagSet(fd.fnFlags);
	if (flags.has(RoutineFlag.Extern) || fd.fnBody == null) return "@checks(false) needs a function with a body";
	if (flags.has(RoutineFlag.Async) || flags.has(RoutineFlag.Generator)) return "@checks(false) applies to a function that is neither async nor a generator: its body is lowered into routines of its own";
	if (holdsRoutine(fd.fnBody)) return "@checks(false) applies to a function without nested functions or test blocks: each is lowered into a routine of its own";
	return "";
}

function holdsRoutine(node: Node): boolean {
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && child != null) found = isRoutineOrTestNode(child) || holdsRoutine(child);
	});
	return found;
}

function threadLocalMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length > 0) return "@threadLocal takes no arguments";
	const decl = declOfStatement(decorated);
	if (decl.kind == NodeKind.ExternDecl && (decl.data as ExternDeclData).externKind == ExternKind.Let) return "";
	if (decl.kind != NodeKind.VariableDecl) return "@threadLocal applies to a module-level let";
	const d = decl.data as VariableDeclData;
	if (d.declKind != DeclKind.Let) return "@threadLocal applies to a module-level let: every thread writes its own copy";
	if (d.initializer != null) return `a @threadLocal variable takes no initializer: it would run on the main thread only, and '${d.declName}' starts at zero on every thread`;
	return "";
}

function acceptsInlineMember(ctx: CheckerContext, dd: DecoratedDeclData, ownerKind: SymbolKind): boolean {
	const dec = decoratorNamed(dd.decorators, "inline");
	if (dec == null || dd.decoratedNode == null) return false;
	let problem = inlineMemberMisuse(dec, dd.decoratedNode, ownerKind);
	if (problem == "" && dd.decoratedNode.kind == NodeKind.MethodDecl && isGenericFn((dd.decoratedNode.data as MethodDeclData).methodFlags)) problem = "@inline on a generic method is not supported: write it as a module-level @inline function";
	if (decoratorNamed(dd.decorators, "exportName") != null) problem = "@inline puts a copy in every module that calls it, so it has no single C symbol to export";
	if (problem == "" && decoratorNamed(dd.decorators, "noinline") != null) problem = `'${memberName(dd.decoratedNode)}' cannot be both @inline and @noinline`;
	if (problem == "") return true;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return false;
}

function keepsMemberOutOfLine(ctx: CheckerContext, dd: DecoratedDeclData, ownerKind: SymbolKind): boolean {
	const dec = decoratorNamed(dd.decorators, "noinline");
	if (dec == null || dd.decoratedNode == null || decoratorNamed(dd.decorators, "inline") != null) return false;
	const problem = inlineMemberMisuse(dec, dd.decoratedNode, ownerKind);
	if (problem == "") return true;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return false;
}

function memberName(member: Node): string {
	if (member.kind != NodeKind.MethodDecl) return "constructor";
	const name = (member.data as MethodDeclData).methodName;
	return member.flags.has(NodeFlag.Accessor) ? name.slice(0, 3) + " " + name.slice(4) : name;
}

function inlineMisuse(md: MacroInvocationData, dd: DecoratedDeclData): string {
	if (md.macroArgs.length > 0) return "@inline takes no arguments";
	const fn = exportedFunctionOf(dd.decoratedNode);
	if (fn == null) return "@inline applies to a module-level function";
	const fd = fn.data as FunctionDeclData;
	if (routineFlagSet(fd.fnFlags).has(RoutineFlag.Extern) || fd.fnBody == null) return "@inline needs a function with a body";
	if (decoratorNamed(dd.decorators, "exportName") != null || reloadHandlerDecorator(dd.decorators) != null) {
		return "@inline puts a copy in every module that calls it, so it has no single C symbol to export";
	}
	return "";
}

function declaredSymbolOf(decorated: Node, named: Symbol): Symbol {
	const decl = declOfStatement(decorated);
	if (decl.kind == NodeKind.FunctionDecl && decl.resolvedSym != null) return decl.resolvedSym;
	return named.overloads.length > 0 ? named.overloads[named.overloads.length - 1] : named;
}

function markBorrow(ctx: CheckerContext, dd: DecoratedDeclData, sym: Symbol): void {
	const problem = borrowMisuse(ctx, dd);
	if (problem != "") {
		const dec = borrowDecorator(ctx, dd.decorators);
		addError(ctx, problem, dec.location.line, dec.location.column);
		const decl = declOfStatement(dd.decoratedNode);
		decl.flags = decl.flags.incl(NodeFlag.DecoratorRefused);
		return;
	}
	setFlag(sym, SymbolFlag.Borrow);
	sym.symFlags = sym.symFlags.excl(SymbolFlag.OverloadSig);
}

function borrowDecorator(ctx: CheckerContext, decorators: Node[]): Node {
	for (const dec of decorators) {
		if (dec.kind == NodeKind.MacroInvocation && intrinsicBuiltinOf(ctx, (dec.data as MacroInvocationData).macroName) == BuiltinKind.delegate) return dec;
	}
	return decorators[0];
}

function borrowMisuse(ctx: CheckerContext, dd: DecoratedDeclData): string {
	if ((borrowDecorator(ctx, dd.decorators).data as MacroInvocationData).macroArgs.length > 0) return "@delegate takes no arguments";
	let decl = dd.decoratedNode;
	if (decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
	if (decl.kind == NodeKind.TypeAliasDecl) return "";
	if (decl.kind != NodeKind.FunctionDecl) return "@delegate applies to a function or a distinct type";
	const fd = decl.data as FunctionDeclData;
	if (routineFlagSet(fd.fnFlags).has(RoutineFlag.Extern)) return "@delegate cannot bind an extern function; it takes the implementation of its base function";
	if (!routineFlagSet(fd.fnFlags).has(RoutineFlag.Overload)) return `@delegate takes the body of the base function: declare '${fd.fnName}' without one`;
	return "";
}

// A `@compilerFunc` declaration is the one place a synthesized call can read its
// callee from: `runtimeProcSym` holds only the name it is about to emit.
function registerCompilerFunc(ctx: CheckerContext, sym: Symbol): void {
	const key = sym.nativeName != "" && !isNativePattern(sym.nativeName) ? sym.nativeName : sym.name;
	if (key == "") return;
	const existing = ctx.compilerFuncs.get(key);
	if (existing != null && existing != sym) {
		addError(ctx, `@compilerFunc '${key}' is declared twice: a synthesized call would read whichever declaration came last, flags included`, sym.location.line, sym.location.column);
		return;
	}
	setFlag(sym, SymbolFlag.CompilerProc);
	ctx.compilerFuncs.set(key, sym);
}

function reloadHandlerExportName(ctx: CheckerContext, dd: DecoratedDeclData, sym: Symbol, declName: string): string {
	const dec = reloadHandlerDecorator(dd.decorators);
	if (dec == null) return "";
	const md = dec.data as MacroInvocationData;
	const problem = reloadHandlerMisuse(md, dd, sym);
	if (problem != "") {
		addError(ctx, problem, dec.location.line, dec.location.column);
		return "";
	}
	const before = md.macroName == "beforeReload";
	setFlag(sym, before ? SymbolFlag.BeforeReload : SymbolFlag.AfterReload);
	return `${mangleModuleName(buildModuleNameRoots(), sym.modulePath)}__hcr${before ? "Before" : "After"}Reload__${declName}`;
}

function reloadHandlerMisuse(md: MacroInvocationData, dd: DecoratedDeclData, sym: Symbol): string {
	const name = `@${md.macroName}`;
	if (md.macroArgs.length > 0) return `${name} takes no arguments`;
	if (decoratorNamed(dd.decorators, "exportName") != null) return `${name} names the handler's C symbol itself; drop @exportName`;
	const fn = exportedFunctionOf(dd.decoratedNode);
	if (fn == null) return `${name} applies to a module-level function`;
	const fd = fn.data as FunctionDeclData;
	if (routineFlagSet(fd.fnFlags).has(RoutineFlag.Extern) || fd.fnBody == null) return `${name} needs a function with a body`;
	if (isGenericFn(fd.fnFlags)) return `${name} needs one C definition; a generic function has one per instantiation`;
	if (fd.params.length > 0) return `${name} handlers take no parameters`;
	if (fd.fnReturnType != "" && fd.fnReturnType != "void") return `${name} handlers return void`;
	if (sym.overloads.length > 0) return `${name} handlers cannot be overloaded`;
	return "";
}

function reportExportNameMisuse(ctx: CheckerContext, dd: DecoratedDeclData): boolean {
	const dec = decoratorNamed(dd.decorators, "exportName");
	if (dec == null) return false;
	const problem = exportNameMisuse(dec.data as MacroInvocationData, dd.decoratedNode);
	if (problem == "") return false;
	addError(ctx, problem, dec.location.line, dec.location.column);
	return true;
}

function exportNameMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length > 1 || (md.macroArgs.length == 1 && md.macroArgs[0].kind != NodeKind.StringLiteral)) {
		return "@exportName takes at most one string literal: the C symbol name";
	}
	const fn = exportedFunctionOf(decorated);
	if (fn == null) return exportedStructOf(decorated) != null ? exportNameStructMisuse(decorated) : exportNameVariableMisuse(md, declOfStatement(decorated));
	const fd = fn.data as FunctionDeclData;
	if (routineFlagSet(fd.fnFlags).has(RoutineFlag.Extern)) return "@exportName defines a C symbol; an extern function binds one, name the import with `from \"c_name\"`";
	if (isGenericFn(fd.fnFlags)) return "@exportName needs one C definition; a generic function has one per instantiation";
	if (fd.fnBody == null) return "@exportName needs a function body";
	return "";
}

function exportNameStructMisuse(decorated: Node): string {
	const decl = declOfStatement(decorated);
	const d = decl.data as InterfaceDeclData;
	if (declGenericParams(decl) != "") return `@exportName needs one C definition; '${d.interfaceName}' is generic and has one per instantiation`;
	if (decl.flags.has(NodeFlag.ExternC)) return "@exportName defines a C type; an extern struct binds one that a header defines";
	for (const field of d.interfaceFields) {
		if (mangleFieldName(field) != field) return `@exportName gives '${d.interfaceName}' a C layout read by name, and its field '${field}' would be renamed in C: rename the field`;
	}
	return "";
}

function exportNameVariableMisuse(md: MacroInvocationData, decl: Node): string {
	if (decl.kind == NodeKind.ExternDecl) {
		const kind = (decl.data as ExternDeclData).externKind;
		if (kind == ExternKind.Let || kind == ExternKind.Const) return "@exportName defines a C symbol; an extern variable binds one, name the import with `from \"c_name\"`";
	}
	if (decl.kind != NodeKind.VariableDecl) return "@exportName applies to a module-level function, let, const or struct";
	const d = decl.data as VariableDeclData;
	if (d.declKind != DeclKind.Let && d.declKind != DeclKind.Const) return "@exportName applies to a module-level function, let, const or struct";
	if (md.macroArgs.length == 1 && decl.flags.has(NodeFlag.ContinuesList)) return `@exportName names one C symbol, and this let declares '${d.declName}' beside another variable: give each its own declaration`;
	return "";
}

// ===== Define + Error Helper =====

export function declSymbol(ctx: CheckerContext, node: Node, name: string, kind: SymbolKind, symType: Type | null, mutable: boolean): Symbol {
	const sym = takeSymbol(ctx, node, name, kind, symType, mutable);
	stampItem(ctx, sym);
	return sym;
}

export function takeRetainedTypeParams(ctx: CheckerContext, sym: Symbol): Type[] | null {
	const retained = mintingCtx(ctx).dispatchRegistry.forward.retainedTypeParams;
	const kept = retained.get(sym);
	if (kept == null) return null;
	retained.delete(sym);
	return kept;
}

function takeSymbol(ctx: CheckerContext, node: Node, name: string, kind: SymbolKind, symType: Type | null, mutable: boolean): Symbol {
	const adopted = ctx.adoptedDecls.get(node);
	if (adopted == null) return makeSymbol(name, kind, symType, mutable);
	ctx.adoptedDecls.delete(node);
	if (adopted.declNode != null && adopted.symbolKind != kind) {
		throw new Error(`internal: adoption: '${adopted.name}' is a symbol of kind ${adopted.symbolKind as int32} and its declaration is now kind ${kind as int32}; a kind change is a new symbol`);
	}
	const keptTypeParams = adopted.typeParams;
	shareHeldSymbol(adopted);
	for (const t of keptTypeParams) shareHeldType(t);
	initSymbol(adopted, name, kind, symType, mutable, SymbolState.Hollow);
	if (keptTypeParams.length > 0) mintingCtx(ctx).dispatchRegistry.forward.retainedTypeParams.set(adopted, keptTypeParams);
	adopted.instanceArgs = null;
	adopted.instanceParams = null;
	adoptCtorRoutines(ctorTablesOf(ctx), adopted);
	adopted.ctorOwner = null;
	return adopted;
}

function resetViews(t: Type): void {
	t.readonlyView = null;
	t.mutableView = null;
}

function retainedType(ctx: CheckerContext, node: Node, fresh: Type): Type {
	const adopted = ctx.adoptedDecls.get(node);
	if (adopted == null) return fresh;
	const prior = adopted.symbolType;
	if (fresh.kind != TypeKind.Inferred && prior.kind != fresh.kind) return fresh;
	shareHeldType(prior);
	assignType(prior, fresh);
	resetViews(prior);
	return prior;
}

function retainedRef(ctx: CheckerContext, node: Node, inner: Type, ref: Type): Type {
	const adopted = ctx.adoptedDecls.get(node);
	if (adopted == null) return ref;
	const prior = adopted.symbolType;
	const priorInner = prior.typeReturn;
	if (prior.kind != TypeKind.Ref || priorInner == null || priorInner.kind != inner.kind) return ref;
	shareHeldType(prior);
	shareHeldType(priorInner);
	assignType(priorInner, inner);
	assignType(prior, ref);
	prior.typeReturn = priorInner;
	resetViews(prior);
	resetViews(priorInner);
	return prior;
}

export function stampDecl(ctx: CheckerContext, sym: Symbol, node: Node): void {
	// Only set location if not already preserved from defining module (import parity)
	if (sym.location == null || sym.location.line == 0) sym.location = node.location;
	sym.declNode = node; // Discovery Commitment: link symbol to its declaration node
	// Implementation parity: stamp module ownership — set once at creation
	const origin = sym.modulePath == "" ? replicaOriginOf(node) : null;
	if (origin != null) {
		sym.modulePath = origin.modulePath;
		sym.disamb = origin.disamb;
		stampItem(ctx, sym);
	} else if (sym.modulePath == "") {
		stampOwner(ctx, sym);
		const kind = sym.symbolKind;
		if (kind == SymbolKind.Variable || kind == SymbolKind.Class || kind == SymbolKind.Struct
			|| kind == SymbolKind.Interface || kind == SymbolKind.TypeAlias || kind == SymbolKind.Enum || kind == SymbolKind.Actor) {
			sym.disamb = nextDisamb(ctx, ctx.modulePath, sym.name);
		}
	}
}

export function defineOrError(ctx: CheckerContext, sym: Symbol, node: Node): void {
	stampDecl(ctx, sym, node);
	const existing = lookupLocal(ctx.table, sym.name);
	if (existing != null && existing != sym && ctx.importSet.has(existing)
			&& existing.symbolKind == SymbolKind.Function && sym.symbolKind == SymbolKind.Function) {
		ctx.shadowedImports.set(sym, existing);
		redefineSymbol(ctx.table, sym.name, sym);
		return;
	}
	const result = defineSymbol(ctx.table, sym);
	if (!result.ok) {
		addError(ctx, result.error, node.location.line, node.location.column);
	}
}

function formatExternName(ctx: CheckerContext, kind: string, name: string, raw: string, at: SourceLocation): string {
	if (findChar(raw, "$") < 0) return raw;
	let out = "";
	let i = 0;
	while (i < raw.length) {
		const ch = raw.charAt(i);
		const next = i + 1 < raw.length ? raw.charAt(i + 1) : "";
		const digitAfter = i + 2 < raw.length && isDigit(raw.charCodeAt(i + 2) as int32);
		if (ch != "$") {
			out += ch;
			i += 1;
		} else if (next == "$") {
			out += "$";
			i += 2;
		} else if (next == "1" && !digitAfter) {
			out += name;
			i += 2;
		} else {
			addError(ctx, `extern ${kind} '${name}': invalid from name "${raw}"; '$1' stands for the declared name and '$$' for a literal '$'`, at.line, at.column);
			return raw;
		}
	}
	return out;
}

function refuseJsPatternOffJs(ctx: CheckerContext, kind: string, name: string, native: string, at: SourceLocation): void {
	if (!isNativePattern(native) || definedValue(ctx.defines, "backend") != "c") return;
	addError(ctx,
		`extern ${kind} '${name}': "${native}" is a JS pattern and needs the JS target; declare it inside \`when (js) { … }\` or in a .jms file`,
		at.line, at.column);
}

function refusePlaceholderMismatch(ctx: CheckerContext, d: FunctionDeclData, pattern: string): void {
	if (!isNativePattern(pattern)) return;
	let placeholders = 0;
	for (let i = 0; i < pattern.length; i++) {
		if (pattern.charAt(i) == "#") placeholders += 1;
	}
	const splatAt = findChar(pattern, "@");
	if (splatAt >= 0 && findChar(pattern.slice(splatAt, pattern.length), "#") >= 0) {
		addError(ctx,
			`extern function '${d.fnName}': in the pattern "${pattern}" a '#' follows '@', which has already taken every remaining argument; move the '#' before the '@'`,
			d.nameLocation.line, d.nameLocation.column);
		return;
	}
	const params = d.params.length;
	if (placeholders == params || (splatAt >= 0 && placeholders < params)) return;
	const literalHint = placeholders > params ? "; write a literal '#' as '\\x1f', or as '\\\\x23' inside a JS string of the pattern" : "";
	addError(ctx,
		`extern function '${d.fnName}': the pattern "${pattern}" has ${placeholders} '#' placeholder(s) but the function takes ${params} parameter(s)${literalHint}`,
		d.nameLocation.line, d.nameLocation.column);
}

// ===== Individual Collectors =====

export function collectFunction(ctx: CheckerContext, node: Node): void {
	const d = node.data as FunctionDeclData;
	if (d.params.length > 0 && d.params[0] == "this" && !node.flags.has(NodeFlag.Accessor) && !isEngineCheckMode()) {
		addError(ctx, "a 'this' parameter is only valid as the receiver of a class method — an extension names its receiver: function " + d.fnName + "(this x: T)", node.location.line, node.location.column);
	}
	// 3-pass idempotency contract — Pass 1 (collect) parity with Pass 2/3.
	// If this FunctionDecl was already collected in another context (macro
	// helper injection — RAISER-CALLHOST.md Phase 8a caveat #2), reuse the
	// existing Symbol instead of minting a new one. Mints would orphan the
	// original Sym, leaving subsequent macro invocations to read a polluted
	// resolvedSym.modulePath and fail transitive helper lookup (Bug B).
	// Matches Pass 2 `ensureShaped` state guard + Pass 3 `resolvedSym !== null`
	// preservation. Modeled on the reference's "transform exactly once" cache check.
	const extTypeName = getExtTypeName(d.fnFlags);
	const isStaticMember = extTypeName != "" && isStaticExtensionFlag(d.fnFlags);
	if (node.resolvedSym != null && node.resolvedSym.modulePath != "") {
		if (!isStaticMember) defineSymbol(ctx.table, node.resolvedSym);
		if (hasFlag(node.resolvedSym, SymbolFlag.Converter)) addRuntimeConverter(ctx, node.resolvedSym);
		return;
	}
	// Define symbol first — needed so extension can link to it
	const sym = declSymbol(ctx, node, d.fnName, SymbolKind.Function, freshPrimitive(TypeKind.Inferred), false);
	sym.symbolType.sym = sym;
	// Tier 1: overload signature (body-less) — typecheck-only, codegen skips emission
	if (routineFlagSet(d.fnFlags).has(RoutineFlag.Overload)) {
		setFlag(sym, SymbolFlag.OverloadSig);
	}
	if (node.flags.has(NodeFlag.Converter)) {
		setFlag(sym, SymbolFlag.Converter);
		addRuntimeConverter(ctx, sym);
	}
	// Extern functions: mark as C import (export requires explicit `export` keyword)
	if (routineFlagSet(d.fnFlags).has(RoutineFlag.Extern)) {
		setFlag(sym, SymbolFlag.ImportC);
		// Wire nativeName from AST 'from "c_name"' clause
		if (d.nativeName != null && d.nativeName != "") {
			sym.nativeName = formatExternName(ctx, "function", d.fnName, d.nativeName, d.nameLocation);
			refuseJsPatternOffJs(ctx, "function", d.fnName, sym.nativeName, d.nameLocation);
			refusePlaceholderMismatch(ctx, d, sym.nativeName);
		} else {
			// extern without 'from' — function name IS the C name (no module mangling)
			sym.nativeName = d.fnName;
		}
	}
	// A static member's name belongs to its receiver type, not to the module
	// scope — otherwise `Number.parseFloat` and `parseFloat(this s: string)`
	// become indistinguishable free functions (the receiver is not a parameter).
	if (isStaticMember) {
		stampDecl(ctx, sym, node);
	} else {
		defineOrError(ctx, sym, node);
	}
	// Reference parity: attach symbol to declaration node.
	// DRC uses this to get param types and check sfGeneratedOp without lookupSymbol.
	node.resolvedSym = sym;
	// Register extension (instance or static) with direct sym link
	if (extTypeName != "" && ctx.extensionRegistry != null) {
		registerExtension(ctx.extensionRegistry, createExtMethod(d.fnName, "", isStaticExtensionFlag(d.fnFlags), sym, 1));
	}
}

export function collectClass(ctx: CheckerContext, node: Node): void {
	mintClass(ctx, node);
	fillClass(ctx, node);
}

export function mintClass(ctx: CheckerContext, node: Node): void {
	const d = node.data as ClassDeclData;
	// Callable-namespace statics attachment (Number.MAX_SAFE_INTEGER): a
	// statics-only class sharing a prelude module (.cms/.jms/.rms) with a
	// same-named Function symbol merges its constants onto that symbol —
	// the name must stay callable AND carry statics. User modules keep the
	// duplicate-symbol error so a JS name collision stays loud.
	let allStatic = true;
	for (const raw of d.classBody) {
		const member = classMemberDecl(raw);
		if (member.kind != NodeKind.PropertyDecl || !(member.data as PropertyDeclData).propIsStatic) {
			allStatic = false;
			break;
		}
	}
	if (allStatic) {
		const existing = lookupSymbol(ctx.table, d.className);
		// The CLASS itself must live in a prelude module (.cms/.jms/.rms) — the
		// existing symbol's modulePath is always prelude, so checking it
		// would let any user file silently extend a global name.
		if (existing != null && existing.symbolKind == SymbolKind.Function
				&& (ctx.modulePath.endsWith(".cms") || ctx.modulePath.endsWith(".jms") || ctx.modulePath.endsWith(".rms"))) {
			for (const raw of d.classBody) {
				const member = classMemberDecl(raw);
				const pdm = member.data as PropertyDeclData;
				const staticSym = takeSymbol(ctx, member, d.className + "." + pdm.propName, SymbolKind.Variable, inferredType(), !pdm.propIsReadonly);
				setFlag(staticSym, SymbolFlag.Static);
				stampDecl(ctx, staticSym, member);
				member.resolvedSym = staticSym;
				existing.staticFields.push(staticSym);
			}
			node.resolvedSym = existing;
			return;
		}
	}
	// Reference parity: struct contains DATA fields only, never methods.
	// Methods are standalone procs resolved via extension registry.
	const memberNames: string[] = [];
	const memberTypes: Unowned<Type>[] = [];
	for (let i = 0; i < d.classBody.length; i += 1) {
		const member = d.classBody[i];
		if (member.kind == NodeKind.PropertyDecl) {
			const pd = member.data as PropertyDeclData;
			if (!pd.propIsStatic) {
				memberNames.push(pd.propName);
				memberTypes.push(inferredType());
			}
		}
	}
	const freshInner = createStruct(d.className, memberNames, memberTypes, true);
	if (d.classExtends != "") {
		freshInner.typeExtra = createTypeRef(d.classExtends);
	}
	const classType = retainedRef(ctx, node, freshInner, freshRef(freshInner));
	const innerType = classType.typeReturn!;
	const sym = declSymbol(ctx, node, d.className, SymbolKind.Class, classType, false);
	classType.sym = sym;
	innerType.sym = sym;
	if (node.flags.has(NodeFlag.ExternC)) {
		setFlag(sym, SymbolFlag.ImportC);
		sym.nativeName = d.className;
	}
	defineOrError(ctx, sym, node);
	node.resolvedSym = sym;
}

function refuseDuplicateMembers(ctx: CheckerContext, owner: string, body: Node[]): void {
	const first = new Map<string, Node>();
	for (const raw of body) {
		const member = classMemberDecl(raw);
		const name = memberSlotName(member);
		if (name == "") continue;
		const key = (memberIsStatic(member) ? "static " : "") + name;
		const prior = first.get(key);
		if (prior == null) {
			first.set(key, member);
			continue;
		}
		if (!membersShareSlot(prior, member)) continue;
		const at = memberNameLocation(member);
		addError(ctx, `Duplicate identifier '${name}': ${owner} already declares ${memberKindName(prior)} '${name}' at line ${memberNameLocation(prior).line}`, at.line, at.column);
	}
}

function memberSlotName(member: Node): string {
	if (member.kind == NodeKind.PropertyDecl) return (member.data as PropertyDeclData).propName;
	if (member.kind != NodeKind.MethodDecl) return "";
	const name = (member.data as MethodDeclData).methodName;
	return member.flags.has(NodeFlag.Accessor) ? name.slice(4, name.length) : name;
}

function memberIsStatic(member: Node): boolean {
	return member.kind == NodeKind.PropertyDecl ? (member.data as PropertyDeclData).propIsStatic : (member.data as MethodDeclData).methodIsStatic;
}

function memberNameLocation(member: Node): SourceLocation {
	return member.kind == NodeKind.MethodDecl ? (member.data as MethodDeclData).nameLocation : member.location;
}

function memberKindName(member: Node): string {
	const kind = member.kind == NodeKind.PropertyDecl ? "field" : member.flags.has(NodeFlag.Accessor) ? "accessor" : "method";
	return memberIsStatic(member) ? "static " + kind : kind;
}

// Two methods are an overload set (overloadDeclConflict), two accessors a pair (redefinition), and a
// field beside an accessor is refused by refuseAccessorOverField; every other pair shares one slot.
function membersShareSlot(prior: Node, member: Node): boolean {
	const priorField = prior.kind == NodeKind.PropertyDecl;
	const field = member.kind == NodeKind.PropertyDecl;
	const priorAccessor = prior.flags.has(NodeFlag.Accessor);
	const accessor = member.flags.has(NodeFlag.Accessor);
	if (priorField && field) return !isParamProperty(prior) && !isParamProperty(member);
	if (priorField || field) return !priorAccessor && !accessor;
	return priorAccessor != accessor;
}

export function fillClass(ctx: CheckerContext, node: Node): void {
	const d = node.data as ClassDeclData;
	const sym = node.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Class) return;
	d.classBody = expandParamProperties(expandAutoAccessors(d.classBody));
	for (const member of d.classBody) {
		if (!isParamProperty(member)) continue;
		const name = (member.data as PropertyDeclData).propName;
		for (const other of d.classBody) {
			if (other.kind != NodeKind.PropertyDecl || isParamProperty(other) || (other.data as PropertyDeclData).propName != name) continue;
			addError(ctx, `Duplicate identifier '${name}': the constructor parameter that declares field '${name}' (line ${member.location.line}) and this member name the same field; keep one`, other.location.line, other.location.column);
		}
	}
	refuseDuplicateMembers(ctx, `class '${d.className}'`, d.classBody);
	for (const member of d.classBody) {
		if (member.kind != NodeKind.DecoratedDecl || !isAutoAccessorField((member.data as DecoratedDeclData).decoratedNode)) continue;
		const field = (member.data as DecoratedDeclData).decoratedNode;
		addError(ctx, `Accessor field '${(field.data as PropertyDeclData).propName}': a compiler intrinsic decorator does not apply to an accessor field`, field.location.line, field.location.column);
	}
	for (const member of d.classBody) {
		if (classMemberDecl(member).kind == NodeKind.ConstructorDecl) {
			setFlag(sym, SymbolFlag.HasConstructor);
		}
	}
	for (const raw of d.classBody) {
		const member = classMemberDecl(raw);
		if (member.kind == NodeKind.PropertyDecl) {
			const pd = member.data as PropertyDeclData;
			if (pd.propIsStatic) {
				const staticSym = takeSymbol(ctx, member, d.className + "." + pd.propName, SymbolKind.Variable, inferredType(), !pd.propIsReadonly);
				setFlag(staticSym, SymbolFlag.Static);
				stampDecl(ctx, staticSym, member);
				member.resolvedSym = staticSym;
				sym.staticFields.push(staticSym);
			}
		}
	}
	// Register methods as extensions — reference parity: procedures are separate from object types.
	// Static → static extension (typeof ClassName). Instance → instance extension.
	if (ctx.extensionRegistry != null) {
		const classGenerics = declGenericParams(node);
		const isExternClass = node.flags.has(NodeFlag.ExternC);
		for (let si = 0; si < d.classBody.length; si += 1) {
			collectClassMethod(ctx, sym, d.className, classGenerics, d.classBody, si, isExternClass);
		}
	}
	stripIntrinsicMemberWrappers(ctx, sym, d.classBody);
}

export function collectActor(ctx: CheckerContext, node: Node): void {
	mintActor(ctx, node);
	fillActor(ctx, node);
}

export function mintActor(ctx: CheckerContext, node: Node): void {
	const d = node.data as ActorDeclData;
	const memberNames: string[] = [];
	const memberTypes: Unowned<Type>[] = [];
	const nonisolatedFields: string[] = [];
	for (const raw of d.actorBody) {
		let member = raw;
		let nonisolated = false;
		if (member.kind == NodeKind.DecoratedDecl) {
			const dd = member.data as DecoratedDeclData;
			nonisolated = hasIntrinsicDecorator(ctx, dd.decorators, BuiltinKind.nonisolated);
			if (dd.decoratedNode != null) member = dd.decoratedNode;
		}
		if (member.kind == NodeKind.PropertyDecl) {
			const pd = member.data as PropertyDeclData;
			if (!pd.propIsStatic) {
				memberNames.push(pd.propName);
				memberTypes.push(inferredType());
				if (nonisolated) nonisolatedFields.push(pd.propName);
			}
		}
	}
	const freshInner = createStruct(d.actorName, memberNames, memberTypes, true);
	const actorType = retainedRef(ctx, node, freshInner, freshRef(freshInner));
	const innerType = actorType.typeReturn!;
	const sym = declSymbol(ctx, node, d.actorName, SymbolKind.Actor, actorType, false);
	sym.nonisolatedFields = nonisolatedFields;
	actorType.sym = sym;
	innerType.sym = sym;
	defineOrError(ctx, sym, node);
	node.resolvedSym = sym;
}

export function fillActor(ctx: CheckerContext, node: Node): void {
	const d = node.data as ActorDeclData;
	const sym = node.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Actor) return;
	refuseDuplicateMembers(ctx, `actor '${d.actorName}'`, d.actorBody);
	for (const member of d.actorBody) {
		if (member.kind == NodeKind.ConstructorDecl && hasParamProperties(member)) {
			addError(ctx, `Actor '${d.actorName}': a constructor parameter written public, private, protected or readonly declares a field, which an actor constructor does not do; declare the field in the actor and assign it`, member.location.line, member.location.column);
		}
		if (classMemberDecl(member).kind == NodeKind.ConstructorDecl) {
			setFlag(sym, SymbolFlag.HasConstructor);
		}
	}
	for (const raw of d.actorBody) {
		const member = classMemberDecl(raw);
		if (member.kind == NodeKind.PropertyDecl) {
			const pd = member.data as PropertyDeclData;
			if (pd.propIsStatic) {
				const staticSym = takeSymbol(ctx, member, d.actorName + "." + pd.propName, SymbolKind.Variable, inferredType(), !pd.propIsReadonly);
				setFlag(staticSym, SymbolFlag.Static);
				stampDecl(ctx, staticSym, member);
				member.resolvedSym = staticSym;
				sym.staticFields.push(staticSym);
			}
		}
	}
	// Register methods as extensions (reuse collectClassMethod)
	if (ctx.extensionRegistry != null) {
		const actorGenerics = declGenericParams(node);
		for (let mi = 0; mi < d.actorBody.length; mi += 1) {
			collectClassMethod(ctx, sym, d.actorName, actorGenerics, d.actorBody, mi, false);
		}
	}
	stripIntrinsicMemberWrappers(ctx, sym, d.actorBody);
}

function methodDeclOfMember(member: Node): Node | null {
	if (member.kind == NodeKind.MethodDecl) return member;
	if (member.kind == NodeKind.DecoratedDecl) {
		const dd = member.data as DecoratedDeclData;
		if (dd.decoratedNode != null && dd.decoratedNode.kind == NodeKind.MethodDecl) return dd.decoratedNode;
	}
	return null;
}

// An abstract or extern member has no body to run; an empty body written `{}` is one.
function methodDefinesRoutine(method: Node, md: MethodDeclData, inExternClass: boolean): boolean {
	if (md.methodBody == null || inExternClass || method.flags.has(NodeFlag.Abstract)) return false;
	const routine = routineFlagSet(md.methodFlags);
	if (routine.has(RoutineFlag.Overload) || routine.has(RoutineFlag.Extern)) return false;
	return md.nativeName == null || md.nativeName == "";
}

function joinsOverloadSet(method: Node, md: MethodDeclData, inExternClass: boolean): boolean {
	return methodDefinesRoutine(method, md, inExternClass) || routineFlagSet(md.methodFlags).has(RoutineFlag.Overload);
}

function methodOverloadPrimary(body: Node[], upTo: int32, methodName: string, inExternClass: boolean): Symbol | null {
	for (let i = 0; i < upTo; i += 1) {
		const priorNode = methodDeclOfMember(body[i]);
		if (priorNode == null) continue;
		const pd = priorNode.data as MethodDeclData;
		if (pd.methodName != methodName) continue;
		if (!joinsOverloadSet(priorNode, pd, inExternClass)) continue;
		if (priorNode.resolvedSym != null) return priorNode.resolvedSym;
	}
	return null;
}

import { genericParamNamesOf } from "./types";

function typeNamesAny(t: Node | null, names: string[]): boolean {
	if (t == null) return false;
	if (t.kind == NodeKind.Identifier && names.indexOf((t.data as IdentifierData).name) >= 0) return true;
	let hit = false;
	forEachChild(t, (c: Node): void => { if (!hit && typeNamesAny(c, names)) hit = true; });
	return hit;
}

function signatureNamesAny(routine: Node, names: string): boolean {
	const wanted = names.split(",");
	if (typeNamesAny(routine.typeExpr, wanted)) return true;
	if (routine.typeExprs == null) return false;
	for (const t of routine.typeExprs) {
		if (typeNamesAny(t, wanted)) return true;
	}
	return false;
}

function collectClassMethod(ctx: CheckerContext, classSym: Symbol, className: string, classGenerics: string, body: Node[], memberIdx: int32, isExternClass: boolean): void {
	const member = body[memberIdx];
	let builtinKind = BuiltinKind.None;
	let throws = false;
	let methodNode: Node | null = null;
	let inlined = false;
	let keptOutOfLine = false;
	if (member.kind == NodeKind.DecoratedDecl) {
		inlined = acceptsInlineMember(ctx, member.data as DecoratedDeclData, classSym.symbolKind);
		keptOutOfLine = keepsMemberOutOfLine(ctx, member.data as DecoratedDeclData, classSym.symbolKind);
	}
	if ((inlined || keptOutOfLine) && classMemberDecl(member).kind == NodeKind.ConstructorDecl) {
		const cd = classMemberDecl(member).data as ConstructorDeclData;
		const flag = inlined ? "inline" : "noinline";
		cd.ctorFlags = cd.ctorFlags == "" ? flag : cd.ctorFlags + "|" + flag;
	}
	if (member.kind == NodeKind.MethodDecl) {
		methodNode = member;
	} else if (member.kind == NodeKind.DecoratedDecl) {
		const dd = member.data as DecoratedDeclData;
		if (dd.decoratedNode != null && dd.decoratedNode.kind == NodeKind.MethodDecl) {
			methodNode = dd.decoratedNode;
			const info = extractDecoratorInfo(ctx, member);
			builtinKind = stdBuiltinKind(ctx, info.builtinName, member);
			throws = info.throws;
			reportExportNameMisuse(ctx, dd);
			const wasmDec = decoratorNamed(dd.decorators, "wasm");
			if (wasmDec != null) addError(ctx, "@wasm applies to an exported module-level function: a class method cannot be placed in wasm yet, so place a function that takes the values it needs", wasmDec.location.line, wasmDec.location.column);
		}
	}
	if (methodNode == null) return;
	const md = methodNode.data as MethodDeclData;
	// Instance methods: prepend receiver as first param — same as standalone extensions.
	// For generic classes (e.g. Promise<T>), the receiver carries the generic params so
	// resolution creates GenericParam("T") and unification at the call site substitutes concrete types.
	const writesThis = md.methodParams.length > 0 && md.methodParams[0] == "this";
	const thisLoc = methodNode.paramLocations != null && methodNode.paramLocations.length > 0 && methodNode.paramLocations[0] != null ? methodNode.paramLocations[0] : methodNode.location;
	if (md.methodIsStatic && writesThis) {
		addError(ctx, "static method '" + className + "." + md.methodName + "' has no receiver — remove the 'this' parameter", thisLoc.line, thisLoc.column);
	}
	if (!md.methodIsStatic && writesThis) {
		const receiverType = classGenerics != "" ? className + "<" + genericParamNamesOf(classGenerics) + ">" : className;
		const written = md.methodParamTypes[0];
		if (written == "") md.methodParamTypes[0] = receiverType;
		else if (receiverBaseName(written) != className) {
			addError(ctx, "the receiver of '" + className + "." + md.methodName + "' is typed '" + written + "' — a method's 'this' must be " + className + " or Readonly<" + className + ">", thisLoc.line, thisLoc.column);
		}
	} else if (!md.methodIsStatic) {
		const receiverType = classGenerics != "" ? className + "<" + genericParamNamesOf(classGenerics) + ">" : className;
		const newParams: string[] = ["this"];
		const newTypes: string[] = [receiverType];
		for (let pi = 0; pi < md.methodParams.length; pi += 1) {
			newParams.push(md.methodParams[pi]);
		}
		for (let pi = 0; pi < md.methodParamTypes.length; pi += 1) {
			newTypes.push(md.methodParamTypes[pi]);
		}
		md.methodParams = newParams;
		md.methodParamTypes = newTypes;
		// Shift paramLocations to match — prepend null for synthetic "this" receiver.
		// Without this, checkFunctionBody's param→location indexing is off-by-one
		// and LSP reports "Undefined variable" for method parameters.
		if (methodNode.paramLocations != null) {
			const newLocs: SourceLocation[] = [null as unknown as SourceLocation];
			for (const loc of methodNode.paramLocations) { newLocs.push(loc); }
			methodNode.paramLocations = newLocs;
		}
		if (methodNode.typeExprs != null) {
			const newTypeExprs: Node[] = [null as unknown as Node];
			for (const t of methodNode.typeExprs) { newTypeExprs.push(t); }
			methodNode.typeExprs = newTypeExprs;
		}
		// Align methodDefaults with the prepended receiver. fillDefaultArgsForNode
		// uses defaultOffset=1 for non-static methods, expecting defaults[0] to be
		// the (always-null) receiver slot. Without this shift, non-static class
		// methods with default params can't be called with fewer args.
		if (md.methodDefaults != null) {
			const newDefaults: Node[] = [null as unknown as Node];
			for (const d of md.methodDefaults) { newDefaults.push(d); }
			md.methodDefaults = newDefaults;
		}
	}
	if (md.methodIsStatic && classGenerics != "" && !isGenericFn(md.methodFlags) && signatureNamesAny(methodNode, genericParamNamesOf(classGenerics))) {
		md.methodFlags = md.methodFlags == "" ? `gen:${classGenerics}` : `${md.methodFlags}|gen:${classGenerics}`;
	}
	const fnType = createFunction([], [], inferredType());
	const methodNative = md.nativeName != null && md.nativeName != "" ? formatExternName(ctx, "method", md.methodName, md.nativeName, md.nameLocation) : "";
	if (methodNative != "") {
		fnType.typeName = methodNative;
	}
	if (builtinKind != BuiltinKind.None) {
		fnType.typeName = builtinKindName(builtinKind);
	}
	const mangledName = className + "_" + md.methodName;
	const methodSym = declSymbol(ctx, member, mangledName, SymbolKind.Function, fnType, false);
	fnType.sym = methodSym;
	if (routineFlagSet(md.methodFlags).has(RoutineFlag.Extern)) setFlag(methodSym, SymbolFlag.ImportC);
	if (routineFlagSet(md.methodFlags).has(RoutineFlag.Overload)) setFlag(methodSym, SymbolFlag.OverloadSig);
	if (methodNative != "") {
		methodSym.nativeName = methodNative;
		refuseJsPatternOffJs(ctx, "method", md.methodName, methodNative, md.nameLocation);
	}
	if (builtinKind != BuiltinKind.None) {
		methodSym.builtinKind = builtinKind;
	}
	if (throws) setFlag(methodSym, SymbolFlag.Throws);
	if (inlined) setFlag(methodSym, SymbolFlag.Inline);
	if (keptOutOfLine) setFlag(methodSym, SymbolFlag.NoInline);
	// Extern class methods → NativeMethod flag (don't set ExtCall, keep as native member call)
	if (isExternClass) {
		setFlag(methodSym, SymbolFlag.NativeMethod);
	}
	// Link node → symbol for resolvePass + LSP go-to-definition
	methodSym.location = member.location;
	methodSym.modulePath = ctx.modulePath;
	methodSym.disamb = nextDisamb(ctx, ctx.modulePath, mangledName);
	stampItem(ctx, methodSym);
	methodSym.declNode = methodNode;
	member.resolvedSym = methodSym;
	methodNode.resolvedSym = methodSym;
	if (joinsOverloadSet(methodNode, md, isExternClass)) {
		const primarySym = methodOverloadPrimary(body, memberIdx, md.methodName, isExternClass);
		if (primarySym != null) {
			primarySym.overloads.push(methodSym);
			methodSym.overloadIdx = primarySym.overloads.length;
		}
	}
	// Copy method defaults onto the symbol so call-site default-fill can find them.
	// resolvePass populates this for FunctionDecl via d.fnDefaults, but never visits
	// the MethodDecl branch, so the method symbol's defaultParams stays empty unless
	// we set it here. (Pairs with the methodDefaults shift above for non-static methods.)
	if (md.methodDefaults != null && md.methodDefaults.length > 0) {
		methodSym.defaultParams = backEdges(md.methodDefaults);
	}
	if (md.methodIsStatic) methodSym.staticOwner = classSym;
	registerExtension(ctx.extensionRegistry, createExtMethod(md.methodName, "", md.methodIsStatic, methodSym, 1));
	if (!md.methodIsStatic && !isExternClass && builtinKind == BuiltinKind.None) {
		dispatchRecordMethod(ctx.dispatchRegistry, classSym, md.methodName, methodSym);
	}
}

function collectStructLike(ctx: CheckerContext, node: Node, kind: SymbolKind, isRef: boolean): void {
	const d = node.data as InterfaceDeclData;
	const isExtern = node.flags.has(NodeFlag.ExternC);
	const freshInner = createStruct(d.interfaceName, [], [], true);
	// Extern interfaces stay as value types (C header defines the struct layout)
	const wrapped = isRef && !isExtern;
	const symType = wrapped ? retainedRef(ctx, node, freshInner, freshRef(freshInner)) : retainedType(ctx, node, freshInner);
	const innerType = wrapped ? symType.typeReturn! : symType;
	const sym = declSymbol(ctx, node, d.interfaceName, kind, symType, false);
	symType.sym = sym;
	innerType.sym = sym;
	if (isExtern) {
		setFlag(sym, SymbolFlag.ImportC);
		sym.nativeName = d.nativeName != "" ? formatExternName(ctx, "declaration", d.interfaceName, d.nativeName, node.location) : d.interfaceName;
	}
	defineOrError(ctx, sym, node);
	node.resolvedSym = sym;
}

export function collectInterface(ctx: CheckerContext, node: Node): void {
	collectStructLike(ctx, node, SymbolKind.Interface, true);
}

export function collectStruct(ctx: CheckerContext, node: Node): void {
	collectStructLike(ctx, node, SymbolKind.Struct, false);
}

export function collectEnumDecl(ctx: CheckerContext, node: Node): void {
	const d = node.data as EnumDeclData;
	const enumValues = foldEnumValues(ctx, node);
	const enumType = retainedType(ctx, node, createEnum(d.enumName, d.enumMembers, enumValues));
	const enumSym = declSymbol(ctx, node, d.enumName, SymbolKind.Enum, enumType, false);
	enumType.sym = enumSym;
	node.resolvedSym = enumSym;
	if (node.flags.has(NodeFlag.ExternC)) {
		setFlag(enumSym, SymbolFlag.ImportC);
		enumSym.nativeName = d.enumName;
	}
	defineOrError(ctx, enumSym, node);
	if (getOpByKey(enumType, AttachedOp.AttachedToString) == null) {
		const toStringSym = newSym(ctx, SymbolKind.Function, d.enumName + "_toString", createFunction([enumType], ["v"], stringType()));
		toStringSym.state = SymbolState.Checked;
		setOpByKey(enumType, AttachedOp.AttachedToString, toStringSym);
	}
	// Record enum type DEF for symbol graph
	sgRecordSym(ctx, d.nameLocation.line, d.nameLocation.column, d.nameLocation.column + d.enumName.length, enumSym, enumType, SymbolKind.Enum, d.enumName, "", true);
	// Record each enum member for the symbol graph (DEF records for go-to-definition).
	// Enum member mangled names (Color_Red) are NOT registered in scope — they are
	// resolved at use site in checkMemberExpr via synthetic symbols.
	let mi = 0;
	while (mi < d.enumMembers.length) {
		const memberLoc = mi < d.memberLocations.length ? d.memberLocations[mi] : node.location;
		const memberSym = makeSymbol(d.enumMembers[mi], SymbolKind.EnumMember, enumType, false);
		memberSym.location = memberLoc;
		sgRecordSym(ctx, memberLoc.line, memberLoc.column, memberLoc.column + d.enumMembers[mi].length, memberSym, enumType, SymbolKind.EnumMember, d.enumMembers[mi], d.enumName, true);
		mi = mi + 1;
	}
	node.nodeType = enumType;
}

const ENUM_INIT_NOT_CONSTANT = "needs a constant integer initializer: integer literals, earlier members and + - * / % << >> & | ^ ~";

function foldEnumValues(ctx: CheckerContext, node: Node): number[] {
	const d = node.data as EnumDeclData;
	if (d.enumInits == null || d.enumInits.length == 0) return d.enumValues != null ? d.enumValues : [] as number[];
	const values: number[] = [];
	const slotType = node.flags.has(NodeFlag.ExternC) ? getSysType(TypeKind.Int64) : int32Type();
	let counter: int64 = 0;
	openScope(ctx.table, ScopeKind.Block);
	for (let i = 0; i < d.enumMembers.length; i += 1) {
		const init = i < d.enumInits.length ? d.enumInits[i] : null as unknown as Node;
		if (init != null) {
			const folded = foldEnumInitializer(ctx, node, i, init, slotType);
			if (folded.ok) {
				counter = folded.value;
				d.enumInits[i] = makeIntNumber(counter, init.location);
				d.enumInits[i].nodeType = slotType;
			} else {
				addError(ctx, folded.error, init.location.line, init.location.column);
			}
		}
		values.push(counter as number);
		defineEnumMemberConst(ctx, d.enumMembers[i], counter, slotType, init != null ? init.location : node.location);
		counter = counter + 1;
	}
	closeScope(ctx.table);
	d.enumValues = values;
	return values;
}

function foldEnumInitializer(ctx: CheckerContext, node: Node, index: int32, init: Node, slotType: Type): Result<int64, string> {
	const d = node.data as EnumDeclData;
	const shape = enumInitShapeError(d, index, init);
	if (shape != "") return Result.err(`Enum member '${d.enumMembers[index]}' ${shape}`);
	callCheckExpr(ctx, init, slotType);
	const literal = constantLiteralOf(init, 0);
	if (literal == null || literal.kind != NodeKind.NumberLiteral || (literal.data as NumberLiteralData).isFloat) {
		return Result.err(`Enum member '${d.enumMembers[index]}' initializer does not fold to an integer constant`);
	}
	return Result.ok((literal.data as NumberLiteralData).intVal);
}

function enumInitShapeError(d: EnumDeclData, index: int32, expr: Node): string {
	match (expr.kind) {
		NodeKind.NumberLiteral => { return ""; },
		NodeKind.Identifier => { return enumMemberRefError(d, index, (expr.data as IdentifierData).name); },
		NodeKind.MemberExpr => {
			const m = expr.data as MemberExprData;
			if (m.object.kind != NodeKind.Identifier || (m.object.data as IdentifierData).name != d.enumName) return ENUM_INIT_NOT_CONSTANT;
			const refError = enumMemberRefError(d, index, m.property);
			if (refError != "") return refError;
			expr.kind = NodeKind.Identifier;
			expr.data = { name: m.property };
			return "";
		},
		NodeKind.UnaryExpr => {
			const u = expr.data as UnaryExprData;
			if (u.unaryOp != "-" && u.unaryOp != "+" && u.unaryOp != "~") return ENUM_INIT_NOT_CONSTANT;
			return enumInitShapeError(d, index, u.operand);
		},
		NodeKind.BinaryExpr => {
			const b = expr.data as BinaryExprData;
			if (!isEnumInitOperator(b.operator)) return ENUM_INIT_NOT_CONSTANT;
			const leftError = enumInitShapeError(d, index, b.left);
			if (leftError != "") return leftError;
			return enumInitShapeError(d, index, b.right);
		},
		_ => {},
	};
	return ENUM_INIT_NOT_CONSTANT;
}

function isEnumInitOperator(op: string): boolean {
	return op == "+" || op == "-" || op == "*" || op == "/" || op == "%" || op == "<<" || op == ">>" || op == "&" || op == "|" || op == "^";
}

function enumMemberRefError(d: EnumDeclData, index: int32, name: string): string {
	for (let j = 0; j < d.enumMembers.length; j += 1) {
		if (d.enumMembers[j] == name) return j < index ? "" : `uses '${name}' before it is declared`;
	}
	return ENUM_INIT_NOT_CONSTANT;
}

function defineEnumMemberConst(ctx: CheckerContext, name: string, value: int64, slotType: Type, loc: SourceLocation): void {
	const literal = makeIntNumber(value, loc);
	literal.nodeType = slotType;
	const decl = createNodeAt(NodeKind.VariableDecl, { declName: name, declType: "", initializer: literal, declKind: DeclKind.Const, nameLocation: loc }, loc);
	decl.nodeType = slotType;
	const sym = makeSymbolState(name, SymbolKind.Variable, slotType, false, SymbolState.Checked);
	setFlag(sym, SymbolFlag.Global);
	ctx.outOfTree.push(decl);
	sym.declNode = decl;
	sym.location = loc;
	defineSymbol(ctx.table, sym);
}

export function collectTypeAlias(ctx: CheckerContext, node: Node): void {
	const d = node.data as TypeAliasDeclData;
	const aliasType = retainedType(ctx, node, freshPrimitive(TypeKind.Inferred));
	const sym = declSymbol(ctx, node, d.aliasName, SymbolKind.TypeAlias, aliasType, false);
	aliasType.sym = sym;
	defineOrError(ctx, sym, node);
	node.resolvedSym = sym;
}

export function collectExtern(ctx: CheckerContext, node: Node): void {
	const d = node.data as ExternDeclData;
	const kind = match (d.externKind) {
		ExternKind.Function => SymbolKind.Function,
		ExternKind.Class => SymbolKind.Class,
		ExternKind.Interface => SymbolKind.Interface,
		ExternKind.Struct => SymbolKind.Struct,
		ExternKind.Enum => SymbolKind.Enum,
		ExternKind.Type => SymbolKind.TypeAlias,
		_ => SymbolKind.Variable,
	};
	const cTag = d.externKind == ExternKind.Struct && ctx.exportRegistry != null && isCTagSpelling(d.nativeName) ? d.nativeName : "";
	const shared = cTag != "" ? ctx.exportRegistry.cTags.get(cTag) : null;
	if (shared != null && shared.name == d.externName) {
		const result = defineSymbol(ctx.table, shared);
		if (!result.ok) addError(ctx, result.error, node.location.line, node.location.column);
		node.resolvedSym = shared;
		return;
	}
	const symType = d.externKind == ExternKind.Struct ? retainedType(ctx, node, createStruct(d.externName, [], [], true)) : freshPrimitive(TypeKind.Inferred);
	const mutable = d.externKind == ExternKind.Var || d.externKind == ExternKind.Let;
	const sym = declSymbol(ctx, node, d.externName, kind, symType, mutable);
	sym.symbolType.sym = sym;
	setFlag(sym, SymbolFlag.ImportC);
	if (kind == SymbolKind.Variable && ctx.currentFunction == null) setFlag(sym, SymbolFlag.Global);
	// Wire nativeName from AST 'from "c_name"' clause
	if (d.nativeName != null && d.nativeName != "") {
		sym.nativeName = formatExternName(ctx, "declaration", d.externName, d.nativeName, node.location);
		refuseJsPatternOffJs(ctx, "declaration", d.externName, sym.nativeName, node.location);
	} else {
		sym.nativeName = d.externName;
	}
	defineOrError(ctx, sym, node);
	node.resolvedSym = sym;
	if (cTag != "") ctx.exportRegistry.cTags.set(cTag, sym);
}

export function collectMacro(ctx: CheckerContext, node: Node): void {
	const d = node.data as MacroDeclData;
	// Phase B+: Use SymbolKind.Macro so checkCallExpr can detect macro calls
	// and rewrite them to MacroInvocation (enables bare-call invocation: foo(args)
	// instead of @foo(args)).
	const sym = declSymbol(ctx, node, d.macroDeclName, SymbolKind.Macro, freshPrimitive(TypeKind.None), false);
	sym.symbolType.sym = sym;
	defineOrError(ctx, sym, node);
	node.resolvedSym = sym;
	if (node.flags.has(NodeFlag.Converter)) {
		registerConverter(ctx, sym, 0, node.location.line, node.location.column);
	}
}

export function registerConverter(ctx: CheckerContext, sym: Symbol, tier: int32, line: int32, column: int32): void {
	for (let i = 0; i < ctx.macroConverters.length; i += 1) {
		if (ctx.macroConverters[i].sym == sym) return;
	}
	ctx.macroConverters.push({ sym, tier });
	reportDuplicateConverter(ctx, sym, line, column);
}

// Look up resolved source path for an import specifier from the module's import entries
export function resolveImportSourcePath(ctx: CheckerContext, specifier: string): string {
	if (ctx.currentModule != null) {
		for (const imp of ctx.currentModule.imports) {
			if (imp.sourceSpecifier == specifier) return imp.sourcePath;
		}
	}
	// Prelude context (no currentModule): derive paths from modulePath.
	// Prelude files have modulePath like `/path/to/std/core/json/index.cms`.
	if (ctx.modulePath != "") {
		// Relative specifier (`./sub`, `../sub`) → resolve against index dir
		if (specifier.length >= 2 && specifier.charAt(0) == ".") {
			const dir = getModuleDir(ctx.modulePath);
			if (dir != "") {
				let rel = specifier;
				if (rel.length > 2 && rel.slice(0, 2) == "./") {
					rel = rel.slice(2, rel.length);
				}
				// Collapse `..`/`.` so a re-exported symbol's defining module matches its
				// canonical identity (the loader's). Un-normalized here (`crypto/tls/../index`)
				// would mangle a divergent symbol name → undefined-symbol link error.
				return normalize(dir + "/" + rel);
			}
		}
		// Absolute std path (`std/serialize/json/decode`) → derive std root from modulePath
		// and rebase. Required for prelude .cms files to import from sibling std
		// modules (e.g., std/core/json/index.cms importing std/serialize/json/decode for
		// macro-based codecs). Without this, sourcePath is "" and the import
		// falls back to creating a Variable symbol.
		if (specifier.length > 4 && specifier.slice(0, 4) == "std/") {
			if (ctx.modulePath.startsWith("std/")) return specifier;
			const stdMarker = "/std/";
			const idx = ctx.modulePath.indexOf(stdMarker, 0);
			if (idx >= 0) {
				const stdRoot = ctx.modulePath.slice(0, idx + stdMarker.byteLength);
				return stdRoot + specifier.slice(4, specifier.byteLength);
			}
		}
	}
	return "";
}

// Binds `alias` in this module's scope to the defining module's own symbol (reference:
// rawImportSymbol records the symbol in the importer's importSet; nothing is copied).
export function importSymFromRegistry(
	ctx: CheckerContext, alias: string, importName: string,
	exportInfo: ExportedSymInfo, sourcePath: string,
	nameLoc: SourceLocation, aliasLoc: SourceLocation, defNode: Node
): Symbol {
	const sym = exportInfo.sym;
	if (sym == null) {
		addError(ctx, `internal: export '${importName}' of '${sourcePath}' carries no symbol`, nameLoc.line, nameLoc.column);
		const hole = makeSymbol(alias, SymbolKind.Variable, inferredType(), false);
		defineOrError(ctx, hole, defNode);
		return hole;
	}
	if (!isStaticExtensionSym(sym)) {
		const r = defineSymbolAs(ctx.table, alias, sym);
		if (!r.ok) addError(ctx, r.error, nameLoc.line, nameLoc.column);
	}
	noteImported(ctx, sym);
	if (hasFlag(sym, SymbolFlag.Converter)) addRuntimeConverter(ctx, sym);
	sgRecordSym(ctx, aliasLoc.line, aliasLoc.column, aliasLoc.column + alias.length, sym, sym.symbolType, sym.symbolKind, alias, "", false);
	if (alias != importName) sgRecordSym(ctx, nameLoc.line, nameLoc.column, nameLoc.column + importName.length, sym, sym.symbolType, sym.symbolKind, importName, "", false);
	return sym;
}

// Propagate extension-method dispatch entries from an imported/re-exported
// symbol's exportInfo into the current module's extensionRegistry. Single
// path used by:
//   - collectImport's named-import primary registration (line ~715)
//   - collectExport's named re-export (`export { x } from "./y"`)
//   - collectExport's star re-export (`export * from "./y"`)
//
// Skips silently when:
//   - extension registry not initialized (LSP minimal context)
//   - primary symbol is null (e.g., circular import deferred resolution)
//     — without this guard, registerExtension's sym-identity dedup misses
//     the null case and would produce duplicate entries.
//
// Idempotent via registerExtension's sym dedup. Safe to call multiple times
// for the same (alias, expInfo) pair across re-export chains.
function propagateImportedExtensions(
	ctx: CheckerContext, alias: string, expInfo: ExportedSymInfo,
	sourcePath: string, primary: Symbol,
): void {
	if (ctx.extensionRegistry == null) return;
	if (primary == null) return;

	for (let ovIdx = 0; ovIdx < expInfo.overloadExts.length && ovIdx < primary.overloads.length; ovIdx += 1) {
		const ovExt = expInfo.overloadExts[ovIdx];
		if (ovExt != null) {
			registerExtension(ctx.extensionRegistry, reexportExt(ovExt, alias, sourcePath, primary.overloads[ovIdx], 1));
		}
	}

	if (expInfo.ext != null) {
		registerExtension(ctx.extensionRegistry, reexportExt(expInfo.ext, alias, sourcePath, primary, 1));
	}
}

function sharedPreludeSym(ctx: CheckerContext, alias: string, importName: string, exportInfo: ExportedSymInfo): Symbol | null {
	if (alias != importName || exportInfo.sym.modulePath == "") return null;
	const sym = lookupSymbol(ctx.table, importName);
	if (sym == null || sym.modulePath != exportInfo.sym.modulePath) return null;
	return hasFlag(sym, SymbolFlag.Exported) ? sym : null;
}

// The symbol `import { importName as alias } from sourcePath` binds.
function importTargetOf(ctx: CheckerContext, alias: string, importName: string, sourcePath: string): Symbol | null {
	if (sourcePath == "") return null;
	const info = findExportedSymbol(ctx.exportRegistry, sourcePath, importName);
	if (info == null || info.sym == null) return null;
	return sharedPreludeSym(ctx, alias, importName, info) ?? info.sym;
}

function exportPreludeModule(ctx: CheckerContext, specifier: string): void {
	if (ctx.preludeCtx == null) return;
	const table = ctx.preludeCtx.preludeInterf.get(specifier);
	if (table == null) return;
	for (const member of table) {
		const sym = lookupLocal(ctx.preludeCtx.table, member.name);
		if (sym != null) exportSym(ctx, sym);
	}
}

function preludeBuildExportOf(ctx: CheckerContext, specifier: string, name: string): ExportedSymInfo | null {
	return findExportedSymbol(ctx.exportRegistry, resolveImportSourcePath(ctx, specifier), name);
}

function preludeExportOf(ctx: CheckerContext, specifier: string, name: string): Symbol | null {
	if (ctx.preludeCtx == null) {
		const info = preludeBuildExportOf(ctx, specifier, name);
		return info != null ? info.sym : null;
	}
	const table = ctx.preludeCtx.preludeInterf.get(specifier);
	if (table == null) return null;
	for (const member of table) {
		if (member.name == name) return lookupLocal(ctx.preludeCtx.table, name);
	}
	return null;
}

function importAliasedPreludeSym(ctx: CheckerContext, alias: string, name: string, specifier: string, sym: Symbol, nameLoc: SourceLocation, aliasLoc: SourceLocation, defNode: Node): Symbol {
	const pre = ctx.preludeCtx;
	const info = pre != null ? buildExportInfo(sym, pre.extensionRegistry, sym.modulePath, pre) : preludeBuildExportOf(ctx, specifier, name)!;
	const primary = importSymFromRegistry(ctx, alias, name, info, sym.modulePath, nameLoc, aliasLoc, defNode);
	propagateImportedExtensions(ctx, alias, info, sym.modulePath, primary);
	return primary;
}

function collectPreludeNames(ctx: CheckerContext, imp: ImportDeclData, node: Node, reexport: boolean): void {
	for (let i = 0; i < imp.importNames.length; i += 1) {
		const name = imp.importNames[i];
		const alias = imp.importAliases[i];
		const loc = i < imp.nameLocations.length ? imp.nameLocations[i] : node.location;
		const aliasLoc = i < imp.aliasLocations.length ? imp.aliasLocations[i] : node.location;
		const local = lookupLocal(ctx.table, alias);
		const sym = preludeExportOf(ctx, imp.importSource, name);
		if (local != null) {
			if (reexport) exportSymAs(ctx, ctx.preludeCtx != null && sym != null ? sym : local, alias);
			continue;
		}
		if (sym == null) {
			if (ctx.preludeCtx != null) {
				addError(ctx, "Module '" + imp.importSource + "' has no export '" + name + "'", loc.line, loc.column);
			}
			continue;
		}
		if (alias == name) {
			defineSymbol(ctx.table, sym);
			if (reexport) exportSym(ctx, sym);
			continue;
		}
		const aliased = importAliasedPreludeSym(ctx, alias, name, imp.importSource, sym, loc, aliasLoc, node);
		if (reexport) exportSymAs(ctx, aliased, alias);
	}
}

// Importing a C header includes it in the importer's C, as `@include` does, so a C declaration
// the importer writes itself (an `extern function`) sees the header's types and prototypes.
function includeHeader(ctx: CheckerContext, path: string): void {
	if (isBuiltinStubHeader(path)) return;
	if (ctx.includeDirectives.split("\n").includes(path)) return;
	ctx.includeDirectives = ctx.includeDirectives == "" ? path : `${ctx.includeDirectives}\n${path}`;
}

function collectImport(ctx: CheckerContext, node: Node): void {
	const d = node.data as ImportDeclData;

	// std/core is the prelude — symbols already in Global scope via injectPrelude.
	// But explicit imports promote them to Module scope (e.g., making extension methods
	// available as standalone functions in completion).
	if (isGlobalImport(d.importSource)) {
		collectPreludeNames(ctx, d, node, false);
		return;
	}

	// Resolve types from ExportRegistry
	const sourcePath = resolveImportSourcePath(ctx, d.importSource);
	if (isCHeaderPath(sourcePath)) includeHeader(ctx, sourcePath);

	// Namespace import: import * as ns from "path"
	// Create a Module symbol only. Individual exports are resolved on demand
	// in checkMemberExpr via ExportRegistry (qualified lookup).
	// No symbols imported into scope — avoids name clashes entirely.
	if (d.importNames.length == 1 && d.importNames[0] == "*") {
		const nsAlias = d.importAliases[0];
		if (lookupLocal(ctx.table, nsAlias) != null) return;
		const nsSym = makeSymbol(nsAlias, SymbolKind.Module, sourcePath != "" ? createModuleNamespace(sourcePath) : noneType(), false);
		nsSym.modulePath = sourcePath;
		nsSym.location = node.location;
		defineSymbol(ctx.table, nsSym);
		autoPropagateModuleExtensions(ctx, sourcePath, false);
		return;
	}

	for (let i = 0; i < d.importNames.length; i += 1) {
		const importName = d.importNames[i];
		const localAlias = d.importAliases[i];

		const bound = lookupLocal(ctx.table, localAlias);
		if (bound != null) {
			const target = importTargetOf(ctx, localAlias, importName, sourcePath);
			if (target != null && target != bound && ctx.importSet.has(bound)) {
				const at = i < d.nameLocations.length ? d.nameLocations[i] : node.location;
				addError(ctx, `Duplicate identifier '${localAlias}': it already names an import of another declaration`, at.line, at.column);
			}
			continue;
		}

		if (sourcePath != "") {
			const exportInfo = findExportedSymbol(ctx.exportRegistry, sourcePath, importName);
			const preludeSym = exportInfo != null ? sharedPreludeSym(ctx, localAlias, importName, exportInfo) : null;
			if (preludeSym != null) {
				defineSymbol(ctx.table, preludeSym);
			} else if (exportInfo != null) {
				const nameLoc = i < d.nameLocations.length ? d.nameLocations[i] : node.location;
				const aliasLoc = i < d.aliasLocations.length ? d.aliasLocations[i] : node.location;
				const primarySym = importSymFromRegistry(ctx, localAlias, importName, exportInfo, sourcePath, nameLoc, aliasLoc, node);
				if (primarySym.symbolKind == SymbolKind.Macro && exportInfo.converterTargetType != null) {
					ctx.converterTargetTypes.set(primarySym, exportInfo.converterTargetType);
					registerConverter(ctx, primarySym, 1, nameLoc.line, nameLoc.column);
				}
				// Propagate -iquote for header search path
				if (primarySym.headerPath != "" && primarySym.modulePath != "" && !isBuiltinStubHeader(primarySym.modulePath)) {
					const searchDir = getModuleDir(primarySym.modulePath);
					if (searchDir != "") ctx.compilerFlags = appendFlag(ctx.compilerFlags, quoteCcArg("-iquote" + searchDir));
				}
				propagateImportedExtensions(ctx, localAlias, exportInfo, sourcePath, primarySym);
			} else {
				const tiers = sourcePath.endsWith(".rms") ? tiersDeclaring(ctx.moduleGraph != null ? ctx.moduleGraph.system : null, sourcePath, importName, stdPathOf(ctx)) : [];
				if (tiers.length > 0) {
					const at = i < d.nameLocations.length ? d.nameLocations[i] : node.location;
					addError(ctx, raiserRefusal(`'${importName}' from '${d.importSource}'`, "its Raiser tier does not declare it", tiers), at.line, at.column);
				} else {
					addError(ctx, "Module '" + d.importSource + "' has no export '" + importName + "'", node.location.line, node.location.column);
				}
				defineOrError(ctx, makeSymbol(localAlias, SymbolKind.Variable, inferredType(), false), node);
			}
		} else {
			// Crash-fast: source module couldn't be resolved. Silent fallback to
			// Variable<Unknown> previously caused Unknown to leak into generic
			// instantiations like Result<MyNode, X>, surfacing later as misleading
			// "Property does not exist" errors. Fail loud at the import site.
			addError(ctx, "Cannot resolve module '" + d.importSource + "'", node.location.line, node.location.column);
			defineOrError(ctx, makeSymbol(localAlias, SymbolKind.Variable, inferredType(), false), node);
		}
	}

	// Auto-propagate exported extension methods from imported module.
	autoPropagateModuleExtensions(ctx, sourcePath, false);
}

// Auto-propagate exported extension methods from a sibling module's exports
// into the current ctx's extension registry. Fires from two entry points:
//   - collectImport (`import { X } from "./y"`)  — long-standing behavior
//   - collectExport (`export { X } from "./y"`)   — bug #73 (class re-export)
//
// `markExported` controls whether the propagated method syms are marked
// `Exported` on the way through:
//   - false (collectImport): methods are visible to this module only
//   - true  (collectExport): methods flow downstream to consumers of THIS
//     module too, mandatory for hub re-export of classes whose static
//     methods would otherwise be invisible past the hub
//
// Without the `markExported=true` path, a hub doing `export { ClassName }
// from "./inner"` would re-export the class symbol cleanly but consumers
// would see `Property '<method>' does not exist on type 'ClassName'` because
// the per-method extension entries never reach the consumer's registry.
export function autoPropagateModuleExtensions(ctx: CheckerContext, sourcePath: string, markExported: boolean): void {
	if (ctx.extensionRegistry == null || sourcePath == "") return;
	const modExports = findModuleExports(ctx.exportRegistry, sourcePath);
	if (modExports == null) return;
	for (const expInfo of modExports.symbols) {
		const ext = expInfo.ext;
		const methSym = expInfo.sym;
		const methName = extensionNameOf(expInfo);
		if (ext != null) {
			noteImported(ctx, methSym);
			if (markExported) exportSymAs(ctx, methSym, expInfo.name);
			registerExtension(ctx.extensionRegistry, reexportExt(ext, methName, sourcePath, methSym, 0));
		}
		for (let ovi = 0; ovi < expInfo.overloadExts.length && ovi < methSym.overloads.length; ovi += 1) {
			const ovExt = expInfo.overloadExts[ovi];
			if (ovExt == null) continue;
			noteImported(ctx, methSym);
			const ovSym = methSym.overloads[ovi];
			if (markExported) exportSymAs(ctx, ovSym, expInfo.name);
			registerExtension(ctx.extensionRegistry, reexportExt(ovExt, methName, sourcePath, ovSym, 0));
		}
	}
}

function extensionNameOf(expInfo: ExportedSymInfo): string {
	const ext = expInfo.ext;
	return ext != null && ext.sym != null && ext.sym.name == expInfo.name ? ext.methodName : expInfo.name;
}

function reexportPastBinding(ctx: CheckerContext, bound: Symbol, expInfo: ExportedSymInfo, sourcePath: string, specifier: string, node: Node): void {
	const sym = expInfo.sym;
	if (sym == null) return;
	const routines = sym.symbolKind == SymbolKind.Function && bound.symbolKind == SymbolKind.Function;
	if (sym != bound && !routines && isExportedBy(ctx, bound)) {
		if (ctx.importSet.has(bound)) {
			addError(ctx, `export * from '${specifier}': '${expInfo.name}' is already exported from another module; re-export one of them by name`, node.location.line, node.location.column);
		}
		return;
	}
	if (sym != bound) noteImported(ctx, sym);
	exportSymAs(ctx, sym, expInfo.name);
	propagateImportedExtensions(ctx, extensionNameOf(expInfo), expInfo, sourcePath, sym);
}

export function collectExport(ctx: CheckerContext, node: Node): void {
	noteExplicitExportNames(ctx, node);
	const d = node.data as ExportDeclData;

	// Re-export case: export { X, Y } from "./mod" — exportedDecl is an ImportDecl
	// When a hub module both imports and re-exports the same symbol, the direct import
	// already defined it. Skip re-import for existing symbols (dedup — same approach
	// as reference compilers using idempotent set-add for import deduplication).
	if (d.exportedDecl.kind == NodeKind.ImportDecl) {
		const imp = d.exportedDecl.data as ImportDeclData;

		if (!isGlobalImport(imp.importSource)) {
			if (imp.importNames.length == 1 && imp.importNames[0] == "*" && imp.importAliases[0] != "*") {
				const nsPath = resolveImportSourcePath(ctx, imp.importSource);
				const nsSym = makeSymbol(imp.importAliases[0], SymbolKind.Module, nsPath != "" ? createModuleNamespace(nsPath) : noneType(), false);
				nsSym.modulePath = nsPath;
				nsSym.location = node.location;
				exportSymAs(ctx, nsSym, imp.importAliases[0]);
				return;
			}
			// Star re-export: export * from "path" — re-export all symbols from source
			if (imp.importNames.length == 1 && imp.importNames[0] == "*") {
				const sourcePath = resolveImportSourcePath(ctx, imp.importSource);
				if (sourcePath != "") {
					const modExports = findModuleExports(ctx.exportRegistry, sourcePath);
					if (modExports != null) {
						for (let si = 0; si < modExports.symbols.length; si += 1) {
							const expInfo = modExports.symbols[si];
							if (ctx.explicitExportNames.has(expInfo.name)
								&& !isStaticExtensionSym(expInfo.sym)) continue;
							const bound = lookupLocal(ctx.table, expInfo.name);
							if (bound != null) {
								reexportPastBinding(ctx, bound, expInfo, sourcePath, imp.importSource, node);
								continue;
							}
							const preludeStarSym = sharedPreludeSym(ctx, expInfo.name, expInfo.name, expInfo);
							if (preludeStarSym != null) {
								defineSymbol(ctx.table, preludeStarSym);
								exportSym(ctx, preludeStarSym);
								continue;
							}
							const sym = importSymFromRegistry(ctx, expInfo.name, expInfo.name, expInfo, sourcePath, node.location, node.location, node);
							exportSymAs(ctx, sym, expInfo.name);
							propagateImportedExtensions(ctx, extensionNameOf(expInfo), expInfo, sourcePath, sym);
						}
					} else {
						addError(ctx, `No exports found in '${imp.importSource}' for export *`, node.location.line, node.location.column);
					}
				}
				return;
			}
			// Import only symbols not already in scope
			for (let i = 0; i < imp.importAliases.length; i += 1) {
				const alias = imp.importAliases[i];
				if (lookupLocal(ctx.table, alias) == null) {
					// Not yet in scope — define it
					const sourcePath = resolveImportSourcePath(ctx, imp.importSource);
					const importName = imp.importNames[i];
					if (sourcePath != "") {
						const exportInfo = findExportedSymbol(ctx.exportRegistry, sourcePath, importName);
						const preludeReSym = exportInfo != null ? sharedPreludeSym(ctx, alias, importName, exportInfo) : null;
						if (preludeReSym != null) {
							defineSymbol(ctx.table, preludeReSym);
						} else if (exportInfo != null) {
							const reNameLoc = i < imp.nameLocations.length ? imp.nameLocations[i] : d.exportedDecl.location;
							const reAliasLoc = i < imp.aliasLocations.length ? imp.aliasLocations[i] : d.exportedDecl.location;
							const primaryNamed = importSymFromRegistry(ctx, alias, importName, exportInfo, sourcePath, reNameLoc, reAliasLoc, node);
							// Re-export parity: propagate extension-method dispatch via
							// shared helper. Same path used by collectImport's primary
							// reg, named re-export, and star re-export.
							propagateImportedExtensions(ctx, alias, exportInfo, sourcePath, primaryNamed);
						} else {
							addError(ctx, "Module '" + imp.importSource + "' has no export '" + importName + "'", node.location.line, node.location.column);
							defineOrError(ctx, makeSymbol(alias, SymbolKind.Variable, inferredType(), false), node);
						}
					} else {
						defineOrError(ctx, makeSymbol(alias, SymbolKind.Variable, inferredType(), false), node);
					}
				}
			}
			// When `export { X } from "./y"` brings a class through,
			// the class's per-method extension registrations live in ./y's ext
			// registry, not the hub's. Without this auto-propagation, downstream
			// consumers (`import { X } from "./hub"`) would see the class symbol
			// but lose access to all `X.methodName()` calls — extension lookup
			// against the hub's registry finds no matching `methodName` ext.
			// Mirrors the same auto-propagation in `collectImport` (single
			// helper `autoPropagateModuleExtensions`).
			const reExportSourcePath = resolveImportSourcePath(ctx, imp.importSource);
			autoPropagateModuleExtensions(ctx, reExportSourcePath, true);
		} else if (imp.importNames.length == 1 && imp.importNames[0] == "*") {
			exportPreludeModule(ctx, imp.importSource);
			return;
		} else {
			collectPreludeNames(ctx, imp, d.exportedDecl, true);
			return;
		}

		// Export what the source module exports under each name, not a local binding that shares it.
		const reexportPath = resolveImportSourcePath(ctx, imp.importSource);
		for (let i = 0; i < imp.importAliases.length; i += 1) {
			const alias = imp.importAliases[i];
			const target = importTargetOf(ctx, alias, imp.importNames[i], reexportPath);
			const sym = target ?? lookupSymbol(ctx.table, alias);
			if (sym != null) {
				exportSymAs(ctx, sym, alias);
			}
		}
		return;
	}

	// Regular export: single declaration
	collectDecl(ctx, d.exportedDecl);
	// A static member is not in scope, so the name lookup below would either miss
	// it or mark an unrelated same-named free function.
	const staticMemberSym = staticExtSymOf(d.exportedDecl);
	if (staticMemberSym != null) {
		exportSym(ctx, staticMemberSym);
		return;
	}
	const name = getDeclName(d.exportedDecl);
	if (name != "") {
		const sym = lookupSymbol(ctx.table, name);
		if (sym != null) {
			if (!ctx.importSet.has(sym)) exportSym(ctx, sym);
			const declared = declaredSymbolOf(d.exportedDecl, sym);
			if (declared != sym) exportSym(ctx, declared);
		}
	}
	if (d.exportedDecl.kind == NodeKind.ClassDecl) {
		markClassMethodsExported(ctx, d.exportedDecl);
	}
	if (d.exportedDecl.kind == NodeKind.ActorDecl) {
		const ad2 = d.exportedDecl.data as ActorDeclData;
		for (let ai2 = 0; ai2 < ad2.actorBody.length; ai2 += 1) {
			const mSym = ad2.actorBody[ai2].resolvedSym;
			if (mSym != null) {
				exportSym(ctx, mSym);
			}
		}
	}
}

// Extract the name from any declaration node
export function declOfStatement(node: Node): Node {
	if (node.kind == NodeKind.DecoratedDecl) return declOfStatement((node.data as DecoratedDeclData).decoratedNode);
	if (node.kind == NodeKind.ExportDecl) return declOfStatement((node.data as ExportDeclData).exportedDecl);
	return node;
}

export function getDeclName(node: Node): string {
	if (node == null) return "";
	if (node.kind == NodeKind.DecoratedDecl) {
		const dd = node.data as DecoratedDeclData;
		return getDeclName(dd.decoratedNode);
	}
	if (node.kind == NodeKind.ExportDecl) {
		const d = node.data as ExportDeclData;
		return getDeclName(d.exportedDecl);
	}
	return match (node.kind) {
		NodeKind.FunctionDecl => { const d = node.data as FunctionDeclData; return d.fnName; },
		NodeKind.ClassDecl => { const d = node.data as ClassDeclData; return d.className; },
		NodeKind.ActorDecl => { const d = node.data as ActorDeclData; return d.actorName; },
		NodeKind.InterfaceDecl => { const d = node.data as InterfaceDeclData; return d.interfaceName; },
		NodeKind.StructDecl => { const d = node.data as InterfaceDeclData; return d.interfaceName; },
		NodeKind.EnumDecl => { const d = node.data as EnumDeclData; return d.enumName; },
		NodeKind.TypeAliasDecl => { const d = node.data as TypeAliasDeclData; return d.aliasName; },
		NodeKind.ExternDecl => { const d = node.data as ExternDeclData; return d.externName; },
		NodeKind.MacroDecl => { const d = node.data as MacroDeclData; return d.macroDeclName; },
		NodeKind.VariableDecl => { const d = node.data as VariableDeclData; return d.declName; },
		_ => "",
	};
}

// ===== Directive Extraction =====

// ===== Tests =====

import { parseSource } from "../parser/statements/validation";
import "../parser/statements/core"; // registers parser callback
import { lookupSymbol } from "./symbol";
import { createContext, findAllExtensionsByName, registerModuleExports } from "./context";

function collectFromSource(input: string): CheckerContext {
	const ctx = createContext();
	const pr = parseSource(input, createDefineTable());
	if (!pr.ok) return ctx;
	collectTopLevel(ctx, pr.value);
	return ctx;
}

function hasSymbol(input: string, name: string): boolean {
	const ctx = collectFromSource(input);
	return lookupSymbol(ctx.table, name) != null;
}

function symbolKindOf(input: string, name: string): SymbolKind {
	const ctx = collectFromSource(input);
	const sym = lookupSymbol(ctx.table, name);
	if (sym == null) return SymbolKind.Variable;
	return sym.symbolKind;
}

test "collect function" {
	assert hasSymbol("function foo() { return 1; }", "foo");
	assert symbolKindOf("function foo() { return 1; }", "foo") == SymbolKind.Function;
}

test "the actor fill records a nonisolated field on the symbol and leaves a plain field behind" {
	const ctx = createContext();
	const pr = parseSource("@builtin(\"nonisolated\") extern function nonisolated(): void;\nactor Srv {\n\t@nonisolated name: string = \"srv\";\n\tplain: string = \"plain\";\n}\n", createDefineTable());
	assert pr.ok;
	collectTopLevel(ctx, pr.value);
	const sym = lookupSymbol(ctx.table, "Srv");
	assert sym != null;
	assert sym.nonisolatedFields.length == 1;
	assert sym.nonisolatedFields[0] == "name";
	const body = ((pr.value.data as ProgramData).programStmts[1].data as ActorDeclData).actorBody;
	assert body[0].kind == NodeKind.PropertyDecl;
	assert (body[0].data as PropertyDeclData).propInitializer != null;
	assert body[1].kind == NodeKind.PropertyDecl;
}

test "static member is reachable through its receiver, not as a free name" {
	const src = "class K {} function m(this typeof K, x: int32): int32 { return x; }";
	const ctx = collectFromSource(src);
	assert lookupSymbol(ctx.table, "m") == null;
	const exts = findAllExtensionsByName(ctx.extensionRegistry, "m");
	assert exts.length == 1 && exts[0].isStatic;
}

test "instance extension stays a free name" {
	const src = "function m(this s: string): int32 { return 1; }";
	const ctx = collectFromSource(src);
	assert lookupSymbol(ctx.table, "m") != null;
	const exts = findAllExtensionsByName(ctx.extensionRegistry, "m");
	assert exts.length == 1 && !exts[0].isStatic;
}

test "a static and an instance extension sharing a name in one module coexist" {
	const src = "class K {} function p(this typeof K, s: string): int32 { return 1; }"
		+ " function p(this s: string): int32 { return 2; }";
	const ctx = collectFromSource(src);
	const free = lookupSymbol(ctx.table, "p");
	assert free != null;
	assert free.overloads.length == 0;
	const exts = findAllExtensionsByName(ctx.extensionRegistry, "p");
	assert exts.length == 2;
	assert exts[0].isStatic != exts[1].isStatic;
	assert ctx.errors.length == 0;
}

test "a static member and a same-module free function get distinct emitted names" {
	const src = "class K {} function m(this typeof K, x: int32): int32 { return x; }"
		+ " function m(s: string): string { return s; }";
	const ctx = collectFromSource(src);
	assert ctx.errors.length == 0;
	const free = lookupSymbol(ctx.table, "m");
	const exts = findAllExtensionsByName(ctx.extensionRegistry, "m");
	assert exts.length == 1;
	const ext = exts[0];
	assert free != null && ext.isStatic && ext.sym != null;
	assert free.disamb != ext.sym.disamb;
}

test "two same-named static members in one module get distinct emitted names" {
	const src = "class A {} class B {} function f(this typeof A, x: int32): int32 { return x; }"
		+ " function f(this typeof B, x: int32): int32 { return x; }";
	const ctx = collectFromSource(src);
	assert ctx.errors.length == 0;
	const fs = findAllExtensionsByName(ctx.extensionRegistry, "f");
	assert fs.length == 2;
	const fa = fs[0];
	const fb = fs[1];
	assert fa.sym != null && fb.sym != null;
	assert fa.sym.disamb != fb.sym.disamb;
}

test "a class static method does not collide with a same-named function" {
	const src = "class H { static create(): int32 { return 1; } }"
		+ " function create(s: string): string { return s; }";
	const ctx = collectFromSource(src);
	assert ctx.errors.length == 0;
}

test "collect class" {
	assert hasSymbol("class Foo {}", "Foo");
	assert symbolKindOf("class Foo {}", "Foo") == SymbolKind.Class;
}

test "collect interface" {
	assert hasSymbol("interface Bar {}", "Bar");
	assert symbolKindOf("interface Bar {}", "Bar") == SymbolKind.Interface;
}

test "collect enum" {
	assert hasSymbol("enum Color { Red, Green }", "Color");
	assert symbolKindOf("enum Color { Red, Green }", "Color") == SymbolKind.Enum;
}

test "an enum collected again in a second checker context keeps its first toString op" {
	const src = "enum ToStringOnceProbe { A, B }";
	const first = collectFromSource(src);
	const firstType = lookupSymbol(first.table, "ToStringOnceProbe")!.symbolType;
	const op = getOpByKey(firstType, AttachedOp.AttachedToString);
	assert op != null;
	const second = collectFromSource(src);
	const secondType = lookupSymbol(second.table, "ToStringOnceProbe")!.symbolType;
	assert getOpByKey(secondType, AttachedOp.AttachedToString) == op;
}

test "collect enum type (members resolved at use site)" {
	assert hasSymbol("enum Color { Red, Green, Blue }", "Color");
	// Mangled members (Color_Red) no longer in scope — resolved in checkMemberExpr
}

test "collect type alias" {
	assert hasSymbol("type Id = number;", "Id");
	assert symbolKindOf("type Id = number;", "Id") == SymbolKind.TypeAlias;
}

test "collect extern" {
	assert hasSymbol("extern function printf(): void;", "printf");
	assert symbolKindOf("extern function printf(): void;", "printf") == SymbolKind.Function;
}

test "collect import" {
	const ctx = collectFromSource("import { foo, bar } from \"mod\";");
	assert lookupSymbol(ctx.table, "foo") != null;
	assert lookupSymbol(ctx.table, "bar") != null;
}

test "collect export" {
	assert hasSymbol("export function baz() { return 1; }", "baz");
	assert symbolKindOf("export function baz() { return 1; }", "baz") == SymbolKind.Function;
}

test "export marks isExported" {
	const ctx = collectFromSource("export function foo() { return 1; }");
	const sym = lookupSymbol(ctx.table, "foo");
	assert sym != null;
	assert hasFlag(sym, SymbolFlag.Exported);
}

test "non-export not marked" {
	const ctx = collectFromSource("function bar() { return 1; }");
	const sym = lookupSymbol(ctx.table, "bar");
	assert sym != null;
	assert !hasFlag(sym, SymbolFlag.Exported);
}

test "getDeclName function" {
	const zl = makeLoc(0, 0);
	assert getDeclName(createNodeAt(NodeKind.FunctionDecl, { fnName: "test", params: [], fnParamTypes: [], fnBody: createNodeAt(NodeKind.BlockStmt, { statements: [] }, zl), fnFlags: "", fnReturnType: "", fnDefaults: [], nameLocation: zl }, zl)) == "test";
}

test "collect variables in pass 1" {
	assert hasSymbol("const x = 1;", "x");
	assert hasSymbol("let y = 2;", "y");
}

test "multiple decls" {
	const ctx = collectFromSource("function a() { return 1; } class B {} enum C { X }");
	assert lookupSymbol(ctx.table, "a") != null;
	assert lookupSymbol(ctx.table, "B") != null;
	assert lookupSymbol(ctx.table, "C") != null;
}

test "re-export marks isExported" {
	const ctx = collectFromSource("export { foo, bar } from \"./other\";");
	const fooSym = lookupSymbol(ctx.table, "foo");
	if (fooSym != null) {
		assert hasFlag(fooSym, SymbolFlag.Exported);
	} else {
		assert false; // foo should exist
	}
	const barSym = lookupSymbol(ctx.table, "bar");
	if (barSym != null) {
		assert hasFlag(barSym, SymbolFlag.Exported);
	} else {
		assert false; // bar should exist
	}
}

test "collect extension method" {
	const ctx = collectFromSource("function trim(this s: string) { return s; }");
	// Should be registered as both a symbol and an extension
	assert lookupSymbol(ctx.table, "trim") != null;
	const exts = findAllExtensionsByName(ctx.extensionRegistry, "trim");
	assert exts.length == 1;
	assert exts[0].methodName == "trim";
	assert !exts[0].isStatic;
}

test "non-extension not registered" {
	const ctx = collectFromSource("function foo() { return 1; }");
	assert findAllExtensionsByName(ctx.extensionRegistry, "foo").length == 0;
}

test "re-export with alias marks alias exported" {
	const ctx = collectFromSource("export { foo as bar } from \"./other\";");
	const sym = lookupSymbol(ctx.table, "bar");
	if (sym != null) {
		assert hasFlag(sym, SymbolFlag.Exported);
	} else {
		assert false; // bar should exist
	}
}

test "extern function from sets nativeName" {
	const ctx = collectFromSource("extern function floor(x: number): number from \"msFloor\";");
	const sym = lookupSymbol(ctx.table, "floor");
	assert sym != null;
	if (sym != null) {
		assert sym.nativeName == "msFloor";
		assert hasFlag(sym, SymbolFlag.ImportC);
	}
}

test "decorator @builtin sets builtinKind" {
	const ctx = collectFromSource("@builtin(\"Echo\") function len(s: string): number { return 0; }");
	const sym = lookupSymbol(ctx.table, "len");
	assert sym != null;
	if (sym != null) {
		assert sym.builtinKind == BuiltinKind.Echo;
	}
}

test "a @builtin name no member of BuiltinKind carries is an error at the decorator, on a function and on a method" {
	const fn = collectFromSource("@builtin(\"NoSuchBuiltin\") function f(): int32 { return 0; }");
	const method = collectFromSource("class C {\n\t@builtin(\"Nonexistent\") m(): int32 { return 1; }\n}");
	for (const ctx of [fn, method]) {
		let named = 0;
		for (const e of ctx.errors) if (e.message.indexOf("names no compiler builtin") >= 0) named += 1;
		assert named == 1;
	}
	assert lookupSymbol(fn.table, "f")!.builtinKind == BuiltinKind.None;
}

test "every BuiltinKind member parses back from its own name, and None is not a name" {
	for (let k = (BuiltinKind.None as int32) + 1; k <= (BuiltinKind.WaitForStruct as int32); k += 1) {
		assert builtinKindNamed(builtinKindName(k as BuiltinKind)) == k as BuiltinKind;
	}
	assert builtinKindNamed("None") == null && builtinKindNamed("") == null;
}

test "overloaded @builtin routes to correct overload" {
	const ctx = collectFromSource("function len(s: string): number { return 0; }\n@builtin(\"IsArray\") function len(arr: number[]): number { return 0; }");
	const sym = lookupSymbol(ctx.table, "len");
	assert sym != null;
	if (sym != null) {
		// Primary (first len) should NOT have builtinKind
		assert sym.builtinKind == BuiltinKind.None;
		// Overload (second len) should have builtinKind
		assert sym.overloads.length == 1;
		if (sym.overloads.length > 0) {
			assert sym.overloads[0].builtinKind == BuiltinKind.IsArray;
		}
	}
}

test "the local collect tags the decorated overload, not the same-named primary" {
	const ctx = createContext();
	const pr = parseSource("function len(s: string): number { return 0; }\n@builtin(\"IsArray\") function len(arr: number[]): number { return 0; }", createDefineTable());
	assert pr.ok;
	if (!pr.ok) return;
	collectTopLevelLocal(ctx, pr.value);
	const sym = lookupSymbol(ctx.table, "len");
	assert sym != null;
	if (sym != null) {
		assert sym.builtinKind == BuiltinKind.None;
		assert sym.overloads.length == 1;
		if (sym.overloads.length > 0) {
			assert sym.overloads[0].builtinKind == BuiltinKind.IsArray;
		}
	}
}

test "@builtin on extern function sets both builtinKind and nativeName" {
	const ctx = collectFromSource("@builtin(\"ResultOk\") extern function ok(val: number): number from \"msResultOk\";");
	const sym = lookupSymbol(ctx.table, "ok");
	assert sym != null;
	if (sym != null) {
		assert sym.builtinKind == BuiltinKind.ResultOk;
		assert sym.nativeName == "msResultOk";
		assert hasFlag(sym, SymbolFlag.ImportC);
	}
}

test "@builtin on generic extern function" {
	const ctx = collectFromSource("@builtin(\"ResultOk\") extern function ok<T>(val: T): T;");
	const sym = lookupSymbol(ctx.table, "ok");
	assert sym != null;
	if (sym != null) {
		assert sym.builtinKind == BuiltinKind.ResultOk;
		assert hasFlag(sym, SymbolFlag.ImportC);
	}
}

test "generic extern function with from clause" {
	const ctx = collectFromSource("extern function sort<T>(arr: T[]): T[] from \"msSort\";");
	const sym = lookupSymbol(ctx.table, "sort");
	assert sym != null;
	if (sym != null) {
		assert sym.nativeName == "msSort";
		assert hasFlag(sym, SymbolFlag.ImportC);
	}
}

test "no decorator leaves fields empty" {
	const ctx = collectFromSource("function foo() { return 1; }");
	const sym = lookupSymbol(ctx.table, "foo");
	assert sym != null;
	if (sym != null) {
		assert sym.nativeName == "";
		assert sym.builtinKind == BuiltinKind.None;
	}
}

test "decorated export parses" {
	// Full collect crashes (DRC heap-use-after-free on nested DecoratedDecl+ExportDecl)
	// Parse-level validation only for now
	const r = parseSource("@builtin(\"LenStr\") export function f(): number { return 0; }", createDefineTable());
	assert r.ok;
}

test "standalone directive parses" {
	const r = parseSource("@emit(\"#include <stdio.h>\");", createDefineTable());
	assert r.ok;
}

test "import + re-export dedup does not error" {
	// import { X } from "./mod" + export { X } from "./mod" should not produce
	// duplicate error. With crash-fast import resolution, single-file tests get
	// "Cannot resolve module" errors for missing sources — assert no DUPLICATE
	// definition error (the dedup-specific check) instead.
	const ctx = collectFromSource("import { foo } from \"./other\";\nexport { foo } from \"./other\";");
	let dupErrCount = 0;
	for (const e of ctx.errors) {
		if (e.message.indexOf("already defined") >= 0 || e.message.indexOf("duplicate") >= 0) dupErrCount = dupErrCount + 1;
	}
	assert dupErrCount == 0;
	const sym = lookupSymbol(ctx.table, "foo");
	assert sym != null;
	if (sym != null) {
		assert hasFlag(sym, SymbolFlag.Exported);
	}
}

test "VariableDecl collected in pass 1" {
	const ctx = collectFromSource("export const x = 42;");
	const sym = lookupSymbol(ctx.table, "x");
	assert sym != null;
	if (sym != null) {
		assert hasFlag(sym, SymbolFlag.Exported);
	}
}

test "re-export preserves original location and records sgSymRecord" {
	// Set up: register a fake source module with an exported symbol
	const ctx = createContext();
	ctx.modulePath = "/test/hub/index.ms";
	const origLoc = makeLoc(51, 17);
	const defining = makeSymbol("get", SymbolKind.Function, noneType(), false);
	defining.modulePath = "/test/hub/accessors";
	defining.location = origLoc;
	const fakeExport: ExportedSymInfo = {
		name: "get", sym: defining, ext: null, overloadExts: [], keep: [],
	};
	registerModuleExports(ctx.exportRegistry, "/test/hub/accessors", [fakeExport]);

	const pr = parseSource("export { get } from \"./accessors\";", createDefineTable());
	assert pr.ok;
	collectTopLevel(ctx, pr.value);

	// Verify symbol has correct modulePath and preserved location
	const sym = lookupSymbol(ctx.table, "get");
	assert sym == defining;
	if (sym != null) {
		assert hasFlag(sym, SymbolFlag.Exported);
		assert sym.modulePath == "/test/hub/accessors";
		assert sym.location.line == 51;
		assert sym.location.column == 17;
	}

	// Verify sgSymRecord was created for the re-export name
	assert ctx.symRecords.length > 0;
	let found = false;
	for (const rec of ctx.symRecords) {
		if (rec.name == "get") { found = true; }
	}
	assert found;
}
