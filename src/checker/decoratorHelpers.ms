// Decorator accessor helpers — returns only primitives to avoid DRC cross-module Node lifecycle bugs.

import { Node, NodeKind, NodeFlag, Symbol, SymbolKind, DecoratedDeclData, ExprStmtData, MacroInvocationData, StringLiteralData, FunctionDeclData, InterfaceDeclData, VariableDeclData, ExternDeclData, MethodDeclData, ConstructorDeclData, ExportDeclData, PropertyDeclData, BuiltinKind, backEdges } from "../ast/node";
import { markUsedIn, CheckerContext, sgRecordSym, addError, findExportedSymbol } from "./context";
import { lookupSymbol, routineFlagSet, RoutineFlag } from "./symbol";
import { findChar } from "../utils/string";
import { isDigit } from "../lexer/chars";

export interface DecoratorInfo {
	builtinName: string;
	nativeName: string;
	exportName: string;
	compilerFunc: boolean;
	throws: boolean;
	borrow: boolean;
	compileTime: boolean;
	noInline: boolean;
	iteratorHelper: boolean;
	jsHost: boolean;
}

const passThroughDirectives: readonly string[] = [
	"emit", "include", "compile", "link", "passC", "passL", "import",
	"comptime", "builtin", "exportName", "beforeReload", "afterReload", "inline", "noinline", "computedGoto", "iteratorHelper", "wasm", "jsHost", "threadLocal", "intDefine", "codegenDecl", "checks", "noInit", "error",
];
export const intrinsicBuiltins: readonly BuiltinKind[] = [BuiltinKind.nonisolated, BuiltinKind.compilerFunc, BuiltinKind.throws, BuiltinKind.delegate];

export function isWasmPlacementStmt(stmt: Node): boolean {
	if (stmt.kind != NodeKind.ExprStmt) return false;
	const expr = (stmt.data as ExprStmtData).expr;
	return expr != null && expr.kind == NodeKind.MacroInvocation && (expr.data as MacroInvocationData).macroName == "wasm";
}

export function isBuiltinDirective(name: string): boolean {
	for (const n of passThroughDirectives) {
		if (n == name) return true;
	}
	return false;
}

export function intrinsicBuiltinOf(ctx: CheckerContext, name: string, at: Node | null = null): BuiltinKind {
	const sym = lookupSymbol(ctx.table, name);
	if (sym == null || sym.builtinKind == BuiltinKind.None) return BuiltinKind.None;
	for (const n of intrinsicBuiltins) {
		if (n != sym.builtinKind) continue;
		markUsedIn(ctx, sym);
		if (at != null) {
			at.resolvedSym = sym;
			const col = at.location.column + 1;
			sgRecordSym(ctx, at.location.line, col, col + name.length, sym, sym.symbolType, sym.symbolKind, name, "", false);
		}
		return sym.builtinKind;
	}
	return BuiltinKind.None;
}

export function isIntrinsicDecorator(ctx: CheckerContext, name: string, at: Node | null = null): boolean {
	if (isBuiltinDirective(name)) return true;
	return intrinsicBuiltinOf(ctx, name, at) != BuiltinKind.None;
}

export function intrinsicOnly(ctx: CheckerContext, decorators: Node[]): Node[] {
	const kept: Node[] = [];
	for (const d of decorators) {
		if (d.kind == NodeKind.MacroInvocation && !isIntrinsicDecorator(ctx, (d.data as MacroInvocationData).macroName)) continue;
		kept.push(d);
	}
	return kept;
}

function allIntrinsic(ctx: CheckerContext, decorators: Node[]): boolean {
	for (const d of decorators) {
		if (d.kind != NodeKind.MacroInvocation) return false;
		if (!isIntrinsicDecorator(ctx, (d.data as MacroInvocationData).macroName)) return false;
	}
	return true;
}

export function resolveDecoratorSymbol(ctx: CheckerContext, name: string): Symbol {
	const dot = findChar(name, ".");
	if (dot < 0) return lookupSymbol(ctx.table, name);
	const head = name.slice(0, dot);
	const rest = name.slice(dot + 1, name.length);
	const ns = lookupSymbol(ctx.table, head);
	if (ns == null || ns.symbolKind != SymbolKind.Module) return null as unknown as Symbol;
	markUsedIn(ctx, ns);
	const info = findExportedSymbol(ctx.exportRegistry, ns.modulePath, rest);
	if (info == null) return null as unknown as Symbol;
	return info.sym;
}

export function checkFieldDecoratorNames(ctx: CheckerContext, rows: Node[][]): void {
	for (const row of rows) {
		for (const dec of row) {
			const name = (dec.data as MacroInvocationData).macroName;
			const sym = resolveDecoratorSymbol(ctx, name);
			if (sym == null) {
				addError(ctx, `Cannot find name '${name}'`, dec.location.line, dec.location.column);
				continue;
			}
			if (sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Macro) {
				addError(ctx, `'${name}' is not callable as a decorator`, dec.location.line, dec.location.column);
				continue;
			}
			markUsedIn(ctx, sym);
		}
	}
}

export function recordFieldDecorators(ctx: CheckerContext, sym: Symbol, dd: DecoratedDeclData): void {
	const inner = dd.decoratedNode;
	if (sym == null || inner == null || inner.kind != NodeKind.PropertyDecl) return;
	const pd = inner.data as PropertyDeclData;
	if (pd.propIsStatic) return;
	for (const recorded of sym.fieldDecoratorNames) {
		if (recorded == pd.propName) return;
	}
	sym.fieldDecoratorNames.push(pd.propName);
	for (const dec of dd.decorators) ctx.outOfTree.push(dec);
	sym.fieldDecorators.push(backEdges(dd.decorators));
}

export function stripIntrinsicMemberWrappers(ctx: CheckerContext, sym: Symbol, body: Node[]): void {
	for (let i = 0; i < body.length; i += 1) {
		const member = body[i];
		if (member.kind != NodeKind.DecoratedDecl) continue;
		const dd = member.data as DecoratedDeclData;
		const declDec = decoratorNamed(dd.decorators, "codegenDecl");
		if (declDec != null) addError(ctx, "@codegenDecl applies to a module-level function or let", declDec.location.line, declDec.location.column);
		const checks = decoratorNamed(dd.decorators, "checks");
		if (checks != null) addError(ctx, "@checks(false) applies to a module-level function", checks.location.line, checks.location.column);
		const errorDec = decoratorNamed(dd.decorators, "error");
		if (errorDec != null) addError(ctx, "@error applies to a module-level onCopy extension", errorDec.location.line, errorDec.location.column);
		if (dd.decoratedNode == null || !allIntrinsic(ctx, dd.decorators)) continue;
		recordFieldDecorators(ctx, sym, dd);
		body[i] = dd.decoratedNode;
	}
}

export function hasIntrinsicDecorator(ctx: CheckerContext, decorators: Node[], kind: BuiltinKind): boolean {
	for (const dec of decorators) {
		if (dec.kind != NodeKind.MacroInvocation) continue;
		if (intrinsicBuiltinOf(ctx, (dec.data as MacroInvocationData).macroName) == kind) return true;
	}
	return false;
}

export function decoratorNamed(decorators: Node[], name: string): Node | null {
	for (const dec of decorators) {
		if (dec.kind != NodeKind.MacroInvocation) continue;
		if ((dec.data as MacroInvocationData).macroName == name) return dec;
	}
	return null;
}

export function inlineMemberMisuse(dec: Node, member: Node, ownerKind: SymbolKind): string {
	const md = dec.data as MacroInvocationData;
	const mark = "@" + md.macroName;
	if (md.macroArgs.length > 0) return mark + " takes no arguments";
	const ctor = member.kind == NodeKind.ConstructorDecl;
	if ((!ctor && member.kind != NodeKind.MethodDecl) || ownerKind != SymbolKind.Class) return mark + " applies to a module-level function, or a method, accessor or constructor of a class";
	if (ctor) {
		const cd = member.data as ConstructorDeclData;
		if (cd.ctorBody == null || routineFlagSet(cd.ctorFlags).has(RoutineFlag.Overload)) return mark + " goes on the constructor implementation, the one with a body";
	} else {
		const method = member.data as MethodDeclData;
		const flags = routineFlagSet(method.methodFlags);
		if (flags.has(RoutineFlag.Overload)) return mark + " goes on the method implementation, the one with a body";
		if (method.methodBody == null || member.flags.has(NodeFlag.Abstract) || flags.has(RoutineFlag.Extern) || (method.nativeName != null && method.nativeName != "")) return mark + " needs a function with a body";
	}
	return "";
}

export function reloadHandlerDecorator(decorators: Node[]): Node | null {
	for (const dec of decorators) {
		if (dec.kind != NodeKind.MacroInvocation) continue;
		const name = (dec.data as MacroInvocationData).macroName;
		if (name == "beforeReload" || name == "afterReload") return dec;
	}
	return null;
}

export function exportedFunctionOf(decorated: Node): Node | null {
	let decl = decorated;
	if (decl != null && decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
	if (decl == null || decl.kind != NodeKind.FunctionDecl) return null;
	return decl;
}

export function wasmMisuse(md: MacroInvocationData, decorated: Node): string {
	if (md.macroArgs.length > 0) return "@wasm takes no arguments";
	const fn = decorated.kind == NodeKind.ExportDecl ? exportedFunctionOf(decorated) : null;
	if (fn == null || (fn.data as FunctionDeclData).fnBody == null) {
		return "@wasm applies to an exported module-level function with a body: the JS side calls it through its export";
	}
	return "";
}

function exportNameOf(dec: Node, decorated: Node): string {
	const md = dec.data as MacroInvocationData;
	if (md.macroArgs.length == 1 && md.macroArgs[0].kind == NodeKind.StringLiteral) {
		return (md.macroArgs[0].data as StringLiteralData).value;
	}
	if (md.macroArgs.length > 0) return "";
	const fn = exportedFunctionOf(decorated);
	if (fn != null) return (fn.data as FunctionDeclData).fnName;
	const structDecl = exportedStructOf(decorated);
	if (structDecl != null) return (structDecl.data as InterfaceDeclData).interfaceName;
	const variable = exportedVariableOf(decorated);
	return variable != null ? (variable.data as VariableDeclData).declName : "";
}

export function exportedStructOf(decorated: Node): Node | null {
	let decl = decorated;
	if (decl != null && decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
	if (decl == null || decl.kind != NodeKind.StructDecl) return null;
	return decl;
}

function exportedVariableOf(decorated: Node): Node | null {
	let decl = decorated;
	if (decl != null && decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
	if (decl == null || decl.kind != NodeKind.VariableDecl) return null;
	return decl;
}

// Extract all decorator metadata from a DecoratedDecl node as primitives.
export function extractDecoratorInfo(ctx: CheckerContext, node: Node): DecoratorInfo {
	const dd = node.data as DecoratedDeclData;
	let builtinName = "";
	for (let i = 0; i < dd.decorators.length; i += 1) {
		const dec = dd.decorators[i];
		if (dec.kind == NodeKind.MacroInvocation) {
			const md = dec.data as MacroInvocationData;
			if (md.macroName == "builtin" && md.macroArgs.length > 0) {
				const arg = md.macroArgs[0];
				if (arg.kind == NodeKind.StringLiteral) {
					builtinName = (arg.data as StringLiteralData).value;
				}
			}
		}
	}
	let isCompilerFunc = false;
	let canThrow = false;
	let borrows = false;
	let atCompileTime = false;
	let keptOutOfLine = false;
	let closesSource = false;
	let hostOnJs = false;
	for (let i = 0; i < dd.decorators.length; i += 1) {
		const dec = dd.decorators[i];
		if (dec.kind != NodeKind.MacroInvocation) continue;
		const name = (dec.data as MacroInvocationData).macroName;
		const tag = intrinsicBuiltinOf(ctx, name);
		if (tag == BuiltinKind.compilerFunc) isCompilerFunc = true;
		if (tag == BuiltinKind.throws) canThrow = true;
		if (tag == BuiltinKind.delegate) borrows = true;
		if (name == "comptime") atCompileTime = true;
		if (name == "noinline") keptOutOfLine = true;
		if (name == "iteratorHelper") closesSource = true;
		if (name == "jsHost") hostOnJs = true;
	}
	const exportDec = decoratorNamed(dd.decorators, "exportName");
	const exportName = exportDec != null ? exportNameOf(exportDec, dd.decoratedNode) : "";
	// Extract nativeName from inner decorated node (from "c_name" clause)
	const inner = dd.decoratedNode;
	let natName = match (inner.kind) {
		NodeKind.FunctionDecl => (inner.data as FunctionDeclData).nativeName,
		NodeKind.ExternDecl => (inner.data as ExternDeclData).nativeName,
		NodeKind.MethodDecl => (inner.data as MethodDeclData).nativeName,
		_ => "",
	};
	if (natName == null) natName = "";
	return {
		builtinName: builtinName,
		nativeName: natName,
		exportName: exportName,
		compilerFunc: isCompilerFunc,
		throws: canThrow,
		borrow: borrows,
		compileTime: atCompileTime,
		noInline: keptOutOfLine,
		jsHost: hostOnJs,
		iteratorHelper: closesSource,
	};
}

export struct DeclPatternPiece {
	text: string;
	part: int32;
}

export function expandDeclPattern(pattern: string, parts: readonly string[]): Result<string, string> {
	const pieces = try declPatternPieces(pattern, parts.length as int32);
	let out = "";
	for (const piece of pieces) out += piece.part < 0 ? piece.text : parts[piece.part];
	return Result.ok(out);
}

export function declPatternPieces(pattern: string, partCount: int32): Result<DeclPatternPiece[], string> {
	const pieces: DeclPatternPiece[] = [];
	let text = "";
	let next: int32 = 0;
	let i = 0;
	while (i < pattern.length) {
		const ch = pattern.charAt(i);
		i += 1;
		if (ch != "$") {
			text += ch;
			continue;
		}
		if (i >= pattern.length) return Result.err("ends in a lone '$'");
		const mark = pattern.charAt(i);
		if (mark == "$" || mark == "n" || mark == "N") {
			text += mark == "$" ? "$" : "\n";
			i += 1;
			continue;
		}
		let slot = next;
		if (mark == "#") {
			i += 1;
		} else {
			const braced = mark == "{";
			if (braced) i += 1;
			let digits = 0;
			let n: int32 = 0;
			while (i < pattern.length && isDigit(pattern.charCodeAt(i) as int32)) {
				n = n * 10 + (pattern.charCodeAt(i) as int32 - 48);
				digits += 1;
				i += 1;
			}
			if (digits == 0) return Result.err("'$" + mark + "' is no placeholder: write $#, $1 to $" + String(partCount) + ", $$ or $n");
			if (braced) {
				if (i >= pattern.length || pattern.charAt(i) != "}") return Result.err("'${" + String(n) + "' has no closing '}'");
				i += 1;
			}
			slot = n - 1;
		}
		if (slot < 0 || slot >= partCount) return Result.err("names part " + String(slot + 1) + ", and the declaration has parts 1 to " + String(partCount));
		if (text != "") pieces.push({ text, part: -1 });
		text = "";
		pieces.push({ text: "", part: slot });
		next = slot + 1;
	}
	if (text != "") pieces.push({ text, part: -1 });
	return Result.ok(pieces);
}

test "a declaration pattern places its parts by order and by number" {
	const parts = ["void", "f", "(int x)"];
	const inOrder = expandDeclPattern("__attribute__((cold)) $# $#$#", parts);
	assert inOrder.ok && inOrder.value == "__attribute__((cold)) void f(int x)";
	const numbered = expandDeclPattern("$1 ${2}$3 /* $$ */$n", parts);
	assert numbered.ok && numbered.value == "void f(int x) /* $ */\n";
	const resumed = expandDeclPattern("$2 $#", parts);
	assert resumed.ok && resumed.value == "f (int x)";
}

test "a declaration pattern naming a part it lacks is refused" {
	assert !expandDeclPattern("$# $# $# $#", ["int", "x", "()"]).ok;
	assert !expandDeclPattern("$3 $2", ["int", "x"]).ok;
	assert !expandDeclPattern("$0", ["int", "x"]).ok;
	assert !expandDeclPattern("$x", ["int", "x"]).ok;
	assert !expandDeclPattern("${1", ["int", "x"]).ok;
	assert !expandDeclPattern("int x$", ["int", "x"]).ok;
}
