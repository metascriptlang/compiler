// JavaScript Codegen — Expression Emitters

import {
	Node, NodeKind, NodeFlag, Type, TypeKind, Symbol, SymbolKind,
	NumberLiteralData, StringLiteralData, BooleanLiteralData,
	BigIntLiteralData, RegexLiteralData,
	IdentifierData, BinaryExprData, UnaryExprData, UpdateExprData,
	CallExprData, MemberExprData, ArrayAccessData,
	ObjectLiteralData, ArrayLiteralData,
	ArrowFunctionData, FunctionExprData, FunctionDeclData,
	TypeAssertionData, ConditionalExprData,
	SpreadExprData, NewExprData, MoveExprData,
	AwaitExprData, YieldExprData, HiddenDerefData, HiddenStdConvData, MethodDeclData, SourceLocation, createNodeAt, BuiltinKind } from "../../ast/node";
import { emit, emitNode, mark, markNamed, JSGenerator, escapeJSString, emitJoinedSafeStrings, emitJoinedNodes, jsTypedArrayName, recordNeededImport, recordNamespaceImport, moduleExportsName, needsAutoAsync, createJSGenerator, lookupModuleSpec, recordNamespaceExport, jsPropertyKey, jsPropertyAccess, fileDeclaring } from "./emit";
import { mangleProcName, mangledFunctionName, mangledGlobalName, isModuleGlobalVar, resolveOverloadWinner, referenceName, mangleQualified, mangleModuleName, overloadAt, buildModuleNameRoots } from "../c/names";
import { arrayOf, emitArrayElement, emitCopyOnRead, emitNativeArg, emitValueAssign, jsDefaultValue, jsMovedValue, nativeResultCopy } from "./valueCopy";
import { emitCollectionNew, emitCollectionFromPairs } from "./valueKey";
import { classDeclNodeOf, enumMemberName, hasFlag, isCursorSym, SymbolFlag } from "../../checker/symbol";
import { ctorBodyPosition } from "../../checker/ctorRoutine";
import { isExtensionRoutine, isNativePattern, routineKindFlag } from "../../checker/context";
import { int64ToDecimal } from "../../utils/string";
import { isRuntimeProcSym, compilerProc, makeTypedIdentResolved } from "../../transform/util";
import { spreadStructOf } from "../../transform/desugar/objectSpreadLower";
import { unwrapRefNullUnion, isMaybeType, isStringLike, numberLiteralSet, isAwaitable, isTagCarriedUnion, typeDisplayName, hasGenericParams, runtimeClassSym, unionMemberDisplay, classParentOf, peelToRepr, jsMemberKind, peelThrough, PEEL_ALL, unwrapRef, isAtomicRef, isLockedRef } from "../../checker/types";
import { isAssignOp, isLogicalAssignOp } from "../../ast/operators";
import { enumMemberLiteral } from "../../checker/constFold";
import { anyDescendant, Visit } from "../../ast/visitor";
import { isScopeBoundary } from "../../ast/shape";

// ===== Literal Emitters =====

export function emitNumberLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as NumberLiteralData;
	// Integers print from the exact int64. The engine still parses the result as
	// a double — exact int64 SEMANTICS on this backend need the BigInt mapping —
	// but emitting the digits the user wrote keeps the loss in one place instead
	// of baking a second, front-end rounding into the output.
	const floating = d.isFloat || (node.nodeType != null && (node.nodeType.kind == TypeKind.Number || node.nodeType.kind == TypeKind.Float32 || node.nodeType.kind == TypeKind.Float64));
	const negativeZero = floating && d.value == 0.0 && (1.0 / d.value) < 0.0;
	const text = negativeZero ? "-0.0" : floating ? "" + d.value : int64ToDecimal(d.intVal);
	if (text.byteLength > 0 && text.byteAt(0) == "-".code) {
		emit(gen, "(");
		emit(gen, text);
		emit(gen, ")");
	} else {
		emit(gen, text);
	}
}

export function emitStringLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as StringLiteralData;
	emit(gen, "\"");
	emit(gen, escapeJSString(d.value));
	emit(gen, "\"");
}

export function emitBooleanLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as BooleanLiteralData;
	if (d.boolValue) {
		emit(gen, "true");
	} else {
		emit(gen, "false");
	}
}

export function emitNullLiteral(gen: JSGenerator, node: Node): void {
	emit(gen, "null");
}

export function emitBigIntLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as BigIntLiteralData;
	if (d.bigintValue.byteLength > 0 && d.bigintValue.byteAt(0) == "-".code) {
		emit(gen, "(");
		emit(gen, d.bigintValue);
		emit(gen, ")");
	} else {
		emit(gen, d.bigintValue);
	}
}

export function emitRegexLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as RegexLiteralData;
	emit(gen, d.regexPattern);
}

// ===== Identifier =====

// JS reserved words — HashSet<string> for O(1) lookup.
const JS_RESERVED: HashSet<string> = new HashSet<string>([
	"abstract", "arguments", "await", "boolean", "break", "byte",
	"case", "catch", "char", "class", "const", "continue", "debugger",
	"default", "delete", "do", "double", "else", "enum", "eval", "export", "extends",
	"false", "final", "finally", "float", "for", "function", "goto", "if",
	"implements", "import", "in", "instanceof", "int", "interface", "let",
	"long", "native", "new", "null", "package", "private", "protected",
	"public", "return", "short", "static", "switch", "synchronized",
	"throw", "throws", "transient", "true", "try", "typeof", "var",
	"void", "volatile", "while", "with", "yield", "globalThis",
]);

function isJsWordByte(b: int32): boolean {
	return (b >= "a".code && b <= "z".code) || (b >= "A".code && b <= "Z".code) || (b >= "0".code && b <= "9".code) || b == "_".code;
}

export function safeJsName(name: string): string {
	if (JS_RESERVED.has(name)) return "$" + name;
	// Operator names (==, <, !=, etc.) — mangle to valid JS identifier
	if (name.length > 0 && name.byteAt(0) != "_".code
		&& name.byteAt(0) != "$".code
		&& !(name.byteAt(0) >= "a".code && name.byteAt(0) <= "z".code)
		&& !(name.byteAt(0) >= "A".code && name.byteAt(0) <= "Z".code)) {
		let mangled = "$op_";
		let i = 0;
		while (i < name.byteLength) {
			mangled = mangled + match (name.byteAt(i)) {
				"=".code => "eq",
				"!".code => "bang",
				"<".code => "lt",
				">".code => "gt",
				"+".code => "plus",
				"-".code => "minus",
				"*".code => "star",
				"/".code => "slash",
				"%".code => "pct",
				"[".code => "lbr",
				"]".code => "rbr",
				":".code => "colon",
				_ => isJsWordByte(name.byteAt(i)) ? name.charAt(i) : "",
			};
			i = i + 1;
		}
		return mangled;
	}
	return name;
}

// Decl and every reference derive the emitted name from the SAME symbol, so
// they agree by construction. Uniqueness is required within the EMITTED scope:
// the bundle is one flat scope (mangle everything), while non-bundle emits one
// ES module per file where the import/export pair binds public names.
export function jsSymbolName(gen: JSGenerator, sym: Symbol | null, name: string): string {
	return jsNameOf(gen, sym, name, name);
}

export function jsReferenceName(gen: JSGenerator, sym: Symbol | null, text: string): string {
	return jsNameOf(gen, sym, text, referenceName(sym, text));
}

export function jsBundleReferenceName(sym: Symbol, text: string): string {
	const gen = createJSGenerator();
	gen.bundleMode = true;
	return jsReferenceName(gen, sym, text);
}

export function jsTreeFunctionName(sym: Symbol, text: string, modulePath: string, modExportKeys: string[], modExportVals: string[][], modFunctionOwnerNames: string[][]): string {
	const gen = createJSGenerator();
	gen.multiFile = true;
	gen.currentModulePath = modulePath;
	gen.currentFile = modulePath;
	gen.modExportKeys = modExportKeys;
	gen.modExportVals = modExportVals;
	gen.modFunctionOwnerNames = modFunctionOwnerNames;
	return jsExportedFunctionName(gen, sym, text);
}

function enumOfMember(sym: Symbol): Type | null {
	const t = sym.symbolType;
	if (t != null && t.kind == TypeKind.Enum) return t;
	return t != null && t.kind == TypeKind.EnumLiteral && t.typeReturn != null && t.typeReturn.kind == TypeKind.Enum ? t.typeReturn : null;
}

export function jsEnumMemberName(gen: JSGenerator, enumSym: Symbol | null, enumName: string, member: string): string {
	if (gen.bundleMode && enumSym != null && enumSym.modulePath != "" && !hasFlag(enumSym, SymbolFlag.ImportC)) return `${mangledGlobalName(buildModuleNameRoots(), enumSym, enumName)}_${member}`;
	if (gen.multiFile && (enumSym == null || !hasFlag(enumSym, SymbolFlag.ImportC))) {
		const home = enumSym != null && enumSym.modulePath != "" ? enumSym.modulePath : gen.currentModulePath;
		return `${mangleQualified(enumName, mangleModuleName(buildModuleNameRoots(), home))}_${member}`;
	}
	return enumMemberName(enumSym, safeJsName(enumName), member);
}

function jsNameOf(gen: JSGenerator, sym: Symbol | null, name: string, declared: string): string {
	if (sym == null) return safeJsName(name);
	if (sym.symbolKind == SymbolKind.Class && hasFlag(sym, SymbolFlag.JsHost)) return sym.name;
	if (sym.symbolKind == SymbolKind.Variable && sym.instantiatedFrom != null) return safeJsName(sym.name);
	if (gen.multiFile && sym.symbolKind == SymbolKind.Module && sym.modulePath != "" && sym.modulePath != gen.currentModulePath && !gen.ownNamespaceAliases.has(name)) {
		return recordNamespaceImport(gen, sym.modulePath, safeJsName(name));
	}
	if (gen.multiFile && sym.jsModulePath != "" && sym.modulePath != "" && sym.modulePath != gen.currentModulePath) {
		return recordNeededImport(gen, sym.modulePath, safeJsName(declared));
	}
	if (sym.nativeName != null && sym.nativeName != "") {
		return hasFlag(sym, SymbolFlag.ImportC) && !isNativePattern(sym.nativeName) ? sym.nativeName : safeJsName(name);
	}
	if (gen.multiFile) return jsMultiFileName(gen, sym, name, declared);
	if (sym.symbolKind == SymbolKind.EnumMember) {
		const owner = enumOfMember(sym);
		if (owner != null) return jsEnumMemberName(gen, owner.sym, owner.typeName, sym.name);
	}
	if (!gen.bundleMode && hasFlag(sym, SymbolFlag.Exported)) return safeJsName(name);
	if (sym.symbolKind == SymbolKind.Function && sym.modulePath != null && sym.modulePath != "") {
		return mangledFunctionName(buildModuleNameRoots(), sym, declared, sym.overloadIdx);
	}
	if ((sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Actor) && sym.modulePath != null && sym.modulePath != "") {
		return mangledGlobalName(buildModuleNameRoots(), sym, declared);
	}
	if (isModuleGlobalVar(sym)) return mangledGlobalName(buildModuleNameRoots(), sym, declared);
	return safeJsName(name);
}

// Multi-file naming derives from the module's export surface, NOT from
// Exported/Imported symbol flags: registry clones on the importing side can
// arrive with no flags at all, while the declaring side sees flagged symbols —
// flag-based branching makes the two sides disagree. mod.exportNames is the
// same list on both sides. Overload sets append the slot (`f_u0`/`f_u1`)
// because ES modules cannot export two bindings under one name; sole functions
// keep the source name. Non-exported module-level symbols keep the bundle
// mangling — generic instances share a post-mono name (`wrap__int32`) across
// owners, so the module qualifier is what keeps them unique.
// Binding names the emitted tree must never claim: a module that exports a
// class named after a JS global would shadow it file-wide in every importer
// (ESM imports hoist), breaking native extern patterns like `Math.floor(#)`.
const jsGlobalNames: string[] = [
	"Math", "JSON", "Date", "Number", "Boolean", "String", "Object", "Array",
	"Symbol", "Promise", "Map", "Set", "WeakMap", "WeakSet", "Error",
	"TypeError", "RangeError", "SyntaxError", "RegExp", "BigInt", "Proxy",
	"Reflect", "ArrayBuffer", "DataView", "Uint8Array", "Int32Array",
	"Float64Array", "Function", "globalThis", "console", "process", "Buffer",
	"fetch", "URL", "URLSearchParams", "TextEncoder", "TextDecoder", "crypto",
	"performance", "WebSocket", "Blob", "Headers", "Request", "Response",
	"AbortController", "Event", "EventTarget",
];

function isJsGlobalName(name: string): boolean {
	for (const g of jsGlobalNames) {
		if (g == name) return true;
	}
	return false;
}

export function exportedBindingName(baseName: string): string {
	return isJsGlobalName(baseName) ? `${safeJsName(baseName)}_u0` : safeJsName(baseName);
}

function jsMultiFileName(gen: JSGenerator, sym: Symbol, name: string, declared: string): string {
	const emitted = multiFileHomeName(gen, sym, name, declared);
	if (emitted == "") return safeJsName(name);
	const home = sym.modulePath != null && sym.modulePath != "" ? sym.modulePath : gen.currentModulePath;
	if (home == gen.currentModulePath && hasFlag(sym, SymbolFlag.ImportC)) return emitted;
	if (gen.ownFunctions.has(sym)) return ownBindingName(gen, sym, emitted);
	const file = fileDeclaring(gen, home, emitted);
	return file != gen.currentFile ? recordNeededImport(gen, file, emitted) : ownBindingName(gen, sym, emitted);
}

export function jsExportedFunctionName(gen: JSGenerator, sym: Symbol, name: string): string {
	const emitted = multiFileHomeName(gen, sym, name, name);
	return emitted == "" ? safeJsName(name) : emitted;
}

export function ownBindingName(gen: JSGenerator, sym: Symbol, emitted: string): string {
	if (sym.symbolKind != SymbolKind.Function || !gen.innerLocals.has(emitted)) return emitted;
	return mangleQualified(emitted, mangleModuleName(buildModuleNameRoots(), gen.currentModulePath));
}

// The binding name the symbol's home module declares, or "" for a symbol no module
// declares at its top level.
function multiFileHomeName(gen: JSGenerator, sym: Symbol, name: string, declared: string): string {
	const baseName = declared;
	const hasModule = sym.modulePath != null && sym.modulePath != "";
	// The declaring side sees its own symbols without a modulePath while the
	// referencing side sees registry clones that carry one; naming must not
	// depend on which side asks, so empty resolves to the module being emitted.
	const effPath = hasModule ? sym.modulePath : gen.currentModulePath;
	if (sym.symbolKind == SymbolKind.EnumMember) {
		const owner = enumOfMember(sym);
		if (owner == null) throw new Error(`internal: enum member ${name} has no enum type`);
		return jsEnumMemberName(gen, owner.sym, owner.typeName, sym.name);
	}
	if (sym.symbolKind == SymbolKind.Function) {
		const decl = sym.declNode;
		const extension = decl != null && decl.kind == NodeKind.FunctionDecl &&
			isExtensionRoutine((decl.data as FunctionDeclData).fnFlags);
		if (extension) {
			if (hasModule || sym.exportName != "") {
				return mangledFunctionName(
					buildModuleNameRoots(), sym, declared, sym.overloadIdx,
				);
			}
			return mangleProcName(
				baseName, mangleModuleName(buildModuleNameRoots(), effPath), sym.disamb,
			);
		}
		if (moduleExportsName(gen, effPath, baseName)) {
			const inSet = sym.overloadIdx > 0 || (sym.overloads != null && sym.overloads.length > 0);
			return inSet ? `${safeJsName(baseName)}_u${sym.overloadIdx}` : exportedBindingName(baseName);
		}
		return hasModule ? mangledFunctionName(buildModuleNameRoots(), sym, declared, sym.overloadIdx) : "";
	}
	if (sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Actor) {
		if (moduleExportsName(gen, effPath, baseName)) return exportedBindingName(baseName);
		return hasModule ? mangledGlobalName(buildModuleNameRoots(), sym, declared) : "";
	}
	if (isModuleGlobalVar(sym)) {
		return moduleExportsName(gen, sym.modulePath, baseName) ? safeJsName(baseName) : mangledGlobalName(buildModuleNameRoots(), sym, declared);
	}
	return "";
}

function isForeignEnumMember(gen: JSGenerator, sym: Symbol | null): boolean {
	return sym != null && sym.symbolKind == SymbolKind.EnumMember && sym.jsModulePath == ""
		&& sym.modulePath != null && sym.modulePath != "" && sym.modulePath != gen.currentModulePath;
}

export function emitIdentifier(gen: JSGenerator, node: Node): void {
	const d = node.data as IdentifierData;
	if (d.name == "this") { emit(gen, gen.thisName); return; }
	if (gen.bundleMode && node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.Module) { emit(gen, "1"); return; }
	if (gen.multiFile && isForeignEnumMember(gen, node.resolvedSym)) {
		const value = enumMemberLiteral(node);
		if (value == null) throw new Error(`internal: enum member ${d.name} of ${node.resolvedSym!.modulePath} has no constant value`);
		emitNode(gen, value);
		return;
	}
	// The name recorded at a call site is what a debugger shows as the name of
	// the frame it enters, so a renamed callee has to carry its .ms name here.
	const emitted = jsReferenceName(gen, node.resolvedSym, d.name);
	if (emitted != d.name) markNamed(gen, node, d.name);
	emit(gen, emitted);
}

// ===== Binary Expression =====

function strictJsOperator(op: string): string {
	return match (op) {
		"==" => "===",
		"!=" => "!==",
		_ => op,
	};
}

export function emitBinaryExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as BinaryExprData;
	// Assignment doesn't need outer parens
	if (d.operator == "=") {
		if (d.left.kind == NodeKind.Identifier && isCursorSym(d.left.resolvedSym)) {
			emitNode(gen, d.left);
			emit(gen, " = ");
			emitNode(gen, d.right);
		} else if (!emitValueAssign(gen, d.left, d.right)) {
			emitNode(gen, d.left);
			emit(gen, " = ");
			emitCopyOnRead(gen, d.right);
		}
	} else if (isAssignOp(d.operator)) {
		emitNode(gen, d.left);
		emit(gen, " ");
		emit(gen, d.operator);
		emit(gen, " ");
		if (isLogicalAssignOp(d.operator)) emitCopyOnRead(gen, d.right);
		else emitNode(gen, d.right);
	} else {
		emit(gen, "(");
		emitOperand(gen, d.left);
		emit(gen, " ");
		emit(gen, strictJsOperator(d.operator));
		emit(gen, " ");
		emitOperand(gen, d.right);
		emit(gen, ")");
	}
}

// An assignment is emitted without parentheses, so as an operand it needs its own:
// `(x = 5) + 1` read as `x = 5 + 1` otherwise.
function emitOperand(gen: JSGenerator, node: Node): void {
	if (node.kind == NodeKind.BinaryExpr && isAssignOp((node.data as BinaryExprData).operator)) {
		emit(gen, "(");
		emitNode(gen, node);
		emit(gen, ")");
		return;
	}
	emitNode(gen, node);
}

// ===== Unary Expression =====

export function emitUnaryExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as UnaryExprData;
	if (d.unaryOp == "&") {
		// Address-of: no-op in JS (arrays/strings are already references)
		emitNode(gen, d.operand);
	} else if (d.unaryOp == "typeof") {
		emit(gen, "typeof ");
		emitNode(gen, d.operand);
	} else {
		emit(gen, d.unaryOp + "(");
		emitNode(gen, d.operand);
		emit(gen, ")");
	}
}

// ===== Update Expression =====

export function emitUpdateExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as UpdateExprData;
	if (d.isPrefix) {
		emit(gen, d.updateOp);
		emitNode(gen, d.updateArg);
	} else {
		emitNode(gen, d.updateArg);
		emit(gen, d.updateOp);
	}
}

// ===== Call Expression =====

// Native-binding pattern substitution, as the reference's importjs patterns.
// A symbol's `nativeName` is a JS template with placeholders:
//   #   consume next arg          @   splat remaining args
//   \x1f  literal '#'             \x1d  literal '@'
// Used by extern functions in .jms preludes (e.g.
// `extern function set<K,V>(this m, k, v) from "#.set(#, #)"`) to bind MS
// extension calls to native JS dispatch without wrapper functions or mangling.

function emittedNode(node: Node): Node {
	return match (node.kind) {
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => emittedNode((node.data as HiddenDerefData).expr),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => emittedNode((node.data as HiddenStdConvData).convExpr),
		NodeKind.TypeAssertion => emittedNode((node.data as TypeAssertionData).asExpr),
		NodeKind.MoveExpr => emittedNode((node.data as MoveExprData).moveArg),
		_ => node,
	};
}

function emitPostfixBase(gen: JSGenerator, node: Node, formal: Type | null = null): void {
	const base = emittedNode(node);
	const k = base.kind;
	const wrap = k == NodeKind.NumberLiteral || k == NodeKind.AwaitExpr || k == NodeKind.YieldExpr
		|| k == NodeKind.UnaryExpr || k == NodeKind.ArrowFunction || k == NodeKind.FunctionExpr
		|| (k == NodeKind.BinaryExpr && isAssignOp((base.data as BinaryExprData).operator));
	if (wrap) emit(gen, "(");
	emitNativeArg(gen, node, formal);
	if (wrap) emit(gen, ")");
}

function nativeFormals(sym: Symbol | null): readonly Unowned<Type>[] | null {
	if (sym == null || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return null;
	return sym.symbolType.typeChildren;
}

function nativeFormal(formals: readonly Unowned<Type>[] | null, idx: int32): Type | null {
	if (formals == null || idx >= formals.length) return null;
	return formals[idx];
}

function emitNativePattern(gen: JSGenerator, pattern: string, args: Node[], formals: readonly Unowned<Type>[] | null = null, resultType: Type | null = null): void {
	const outCopy = nativeResultCopy(gen, resultType);
	if (outCopy != "") emit(gen, outCopy + "(");
	let argIdx = 0;
	let i = 0;
	while (i < pattern.length) {
		const ch = pattern.charAt(i);
		if (ch == "#") {
			if (argIdx < args.length) {
				const next = i + 1 < pattern.length ? pattern.charAt(i + 1) : "";
				if (next == "." || next == "[" || next == "(") {
					emitPostfixBase(gen, args[argIdx], nativeFormal(formals, argIdx));
				} else {
					emitNativeArg(gen, args[argIdx], nativeFormal(formals, argIdx));
				}
				argIdx = argIdx + 1;
			}
			i = i + 1;
		} else if (ch == "@") {
			let first = true;
			while (argIdx < args.length) {
				if (!first) emit(gen, ", ");
				emitNativeArg(gen, args[argIdx], nativeFormal(formals, argIdx));
				argIdx = argIdx + 1;
				first = false;
			}
			i = i + 1;
		} else if (ch == "\x1f") {
			emit(gen, "#");
			i = i + 1;
		} else if (ch == "\x1d") {
			emit(gen, "@");
			i = i + 1;
		} else {
			emit(gen, ch);
			i = i + 1;
		}
	}
	if (outCopy != "") emit(gen, ")");
}

// A MemberExpr's own location is its dot; the callee's first token lives on
// the leftmost object, which is where a debugger expects the call to start.
function calleeOriginNode(callee: Node): Node {
	let origin = callee;
	while (origin.kind == NodeKind.MemberExpr) {
		origin = (origin.data as MemberExprData).object;
	}
	return origin;
}

export function emitCallExpr(gen: JSGenerator, node: Node): void {
	if (emitCollectionFromPairs(gen, node)) return;
	const d = node.data as CallExprData;

	if (d.callee.kind == NodeKind.Identifier
			&& (d.callee.data as IdentifierData).name == "super"
			&& d.callee.resolvedSym != null) {
		mark(gen, d.callee);
		emit(gen, "super(");
		emitCtorArguments(gen, d.callee.resolvedSym, d.arguments);
		emit(gen, ")");
		return;
	}

	if (d.callee.resolvedSym != null && d.callee.resolvedSym.builtinKind == BuiltinKind.DynamicImport) {
		emitDynamicImport(gen, d.callee.resolvedSym.modulePath);
		return;
	}

	// Native pattern dispatch — runs before name-based emit so the callee's
	// mangled / Identifier name is replaced by the JS template. For MemberExpr
	// callees (extern class methods where extensionMethodLower skipped), the
	// receiver is prepended to match the post-lower arg shape used by free
	// extension functions.
	const sym = d.callee.resolvedSym;
	if (sym != null && sym.nativeName != "" && isNativePattern(sym.nativeName)) {
		let patternArgs = d.arguments;
		if (d.callee.kind == NodeKind.MemberExpr) {
			patternArgs = [(d.callee.data as MemberExprData).object];
			for (const a of d.arguments) patternArgs.push(a);
		}
		markNamed(gen, calleeOriginNode(d.callee), sym.name);
		emitNativePattern(gen, sym.nativeName, patternArgs, nativeFormals(sym), node.nodeType);
		return;
	}

	// console.log (Echo builtin) and its lowered msPrintln → console.log (strings are native)
	const isMsPrintln = isRuntimeProcSym(sym, "msPrintln");
	const isMsWarnln = isRuntimeProcSym(sym, "msWarnln");
	const isMsEprintln = isRuntimeProcSym(sym, "msEprintln");
	if (isMsPrintln || isMsWarnln || isMsEprintln) {
		const method = isMsWarnln ? "warn" : isMsEprintln ? "error" : "log";
		markNamed(gen, calleeOriginNode(d.callee), isMsWarnln ? "msWarnln" : isMsEprintln ? "msEprintln" : "msPrintln");
		emit(gen, `globalThis.console.${method}(`);
		emitJoinedNodes(gen, d.arguments, ", ");
		emit(gen, ")");
		return;
	}
	if (sym != null && sym.builtinKind == BuiltinKind.Echo) {
		const method = sym.name;
		markNamed(gen, calleeOriginNode(d.callee), `console.${method}`);
		emit(gen, `globalThis.console.${method}(`);
		emitJoinedNodes(gen, d.arguments, ", ");
		emit(gen, ")");
		return;
	}

	// Overloaded call — bind the check-time winner; the callee's own
	// resolvedSym is always the primary.
	const qualified = d.callee.kind == NodeKind.MemberExpr ? d.callee.data as MemberExprData : null;
	const viaNamespace = qualified != null && qualified.object.resolvedSym != null && qualified.object.resolvedSym.symbolKind == SymbolKind.Module;
	if ((d.callee.kind == NodeKind.Identifier || viaNamespace) && sym != null
			&& sym.overloads != null && sym.overloads.length > 0) {
		const ws = overloadAt(sym, resolveOverloadWinner(sym, d.resolvedOverloadIdx));
		const written = viaNamespace ? qualified!.property : (d.callee.data as IdentifierData).name;
		if (ws != null && ws.nativeName != "" && isNativePattern(ws.nativeName)) {
			markNamed(gen, d.callee, ws.name);
			emitNativePattern(gen, ws.nativeName, d.arguments, nativeFormals(ws), node.nodeType);
			return;
		}
		markNamed(gen, d.callee, written);
		emit(gen, jsReferenceName(gen, ws, written));
		emit(gen, "(");
		emitJoinedNodes(gen, d.arguments, ", ");
		emit(gen, ")");
		return;
	}

	const memberOverloadSym = node.resolvedSym;
	if (d.callee.kind == NodeKind.MemberExpr && !node.flags.has(NodeFlag.ActorSelfCall) && node.nodeType != null && isAwaitable(node.nodeType)
			&& memberOverloadSym != null && memberOverloadSym.declNode != null && memberOverloadSym.declNode.kind == NodeKind.MethodDecl
			&& isVoidMessage(memberOverloadSym.declNode.data as MethodDeclData)) {
		const mem = d.callee.data as MemberExprData;
		emitPostfixBase(gen, mem.object);
		emit(gen, mem.isOptional ? "?." : ".");
		emit(gen, JS_ACTOR_CALL_PREFIX + jsMethodMemberName(mem.property, memberOverloadSym));
		emit(gen, "(");
		emitJoinedNodes(gen, d.arguments, ", ");
		emit(gen, ")");
		return;
	}
	if (d.callee.kind == NodeKind.MemberExpr && memberOverloadSym != null
			&& (memberOverloadSym.overloadIdx > 0 || node.flags.has(NodeFlag.ActorSelfCall))
			&& memberOverloadSym.declNode != null
			&& memberOverloadSym.declNode.kind == NodeKind.MethodDecl) {
		const mem = d.callee.data as MemberExprData;
		emitPostfixBase(gen, mem.object);
		emit(gen, mem.isOptional ? "?." : ".");
		emit(gen, (node.flags.has(NodeFlag.ActorSelfCall) ? "$impl_" : "") + jsMethodMemberName(mem.property, memberOverloadSym));
		emit(gen, "(");
		emitJoinedNodes(gen, d.arguments, ", ");
		emit(gen, ")");
		return;
	}

	emitPostfixBase(gen, d.callee);
	emit(gen, "(");
	emitJoinedNodes(gen, d.arguments, ", ");
	emit(gen, ")");
}

function emitDynamicImport(gen: JSGenerator, modulePath: string): void {
	if (gen.bundleMode) {
		const at = gen.dynamicPlan.records.indexOf(modulePath);
		if (at < 0) throw new Error(`internal: import() of ${modulePath}, which has no module record in the bundle`);
		emit(gen, `msModuleImport(${at})`);
		return;
	}
	const spec = gen.multiFile ? lookupModuleSpec(gen, modulePath) : "";
	if (spec == "") throw new Error(`internal: import() of ${modulePath} has no output specifier in this JS emit mode`);
	emit(gen, `import("${escapeJSString(spec)}")`);
}

// ===== Member Expression =====

export const JS_ACTOR_CALL_PREFIX = "$call_";

export function isVoidMessage(d: MethodDeclData): boolean {
	return d.methodReturnType == "" || d.methodReturnType == "void";
}

export function jsMethodMemberName(methodName: string, sym: Symbol | null): string {
	if (sym == null || sym.overloadIdx <= 0) return methodName;
	return `${methodName}_u${sym.overloadIdx}`;
}

export function emitMemberExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as MemberExprData;
	const ns = d.object.resolvedSym;
	if (ns != null && ns.symbolKind == SymbolKind.Module && node.resolvedSym != null
			&& (gen.bundleMode || node.resolvedSym.instantiatedFrom != null)) {
		emit(gen, jsReferenceName(gen, node.resolvedSym, d.property));
		return;
	}
	if (gen.bundleMode && node.resolvedSym != null && d.object.nodeType != null && d.object.nodeType.kind == TypeKind.Module) {
		emit(gen, "(");
		emitNode(gen, d.object);
		emit(gen, ", ");
		emit(gen, jsReferenceName(gen, node.resolvedSym, d.property));
		emit(gen, ")");
		return;
	}
	if (gen.multiFile && node.resolvedSym != null && d.object.nodeType != null && d.object.nodeType.kind == TypeKind.Module) {
		emitPostfixBase(gen, d.object);
		emit(gen, d.isOptional ? "?." : ".");
		emit(gen, namespaceMemberName(gen, node.resolvedSym, d.property));
		return;
	}
	emitPostfixBase(gen, d.object);
	emit(gen, jsPropertyAccess(d.property, d.isOptional));
}

function namespaceMemberName(gen: JSGenerator, sym: Symbol, text: string): string {
	if (sym.jsModulePath != "" || (sym.nativeName != null && sym.nativeName != "") || sym.modulePath == null || sym.modulePath == "") return text;
	const emitted = multiFileHomeName(gen, sym, text, referenceName(sym, text));
	if (emitted == "") return text;
	recordNamespaceExport(gen, sym.modulePath, emitted);
	return emitted;
}

// ===== Array Access =====

export function emitArrayAccess(gen: JSGenerator, node: Node): void {
	const d = node.data as ArrayAccessData;
	emitPostfixBase(gen, d.array);
	emit(gen, "[");
	emitNode(gen, d.index);
	emit(gen, "]");
}

// ===== Object Literal =====

export function emitObjectLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as ObjectLiteralData;
	if (node.flags.has(NodeFlag.Closure)) {
		for (let i = 0; i < d.keys.length; i += 1) {
			if (d.keys[i] == "fn" && i < d.properties.length) {
				emitNode(gen, d.properties[i]);
				return;
			}
		}
	}
	const cls = node.nodeType != null && jsMemberKind(node.nodeType) == "class" && node.nodeType.typeReturn.kind != TypeKind.GenericInstance ? runtimeClassSym(node.nodeType.typeReturn) : null;
	if (cls != null && storesFieldByField(d)) {
		const self = literalSelfName(d);
		emit(gen, `((${self}) => (`);
		for (let i = 0; i < d.keys.length; i += 1) {
			emit(gen, `${self}${jsPropertyAccess(d.keys[i])} = `);
			emitCopyOnRead(gen, d.properties[i]);
			emit(gen, ", ");
		}
		for (const field of omittedFields(node, d)) emit(gen, `${self}${jsPropertyAccess(field.name)} = ${field.zero}, `);
		emit(gen, `${self}))(globalThis.Object.create(`);
		emitNode(gen, classReference(cls, node.location));
		emit(gen, ".prototype))");
		return;
	}
	if (cls != null) {
		emit(gen, "globalThis.Object.assign(globalThis.Object.create(");
		emitNode(gen, classReference(cls, node.location));
		emit(gen, ".prototype), ");
		emitPlainObjectLiteral(gen, node, d);
		emit(gen, ")");
		return;
	}
	emitPlainObjectLiteral(gen, node, d);
}

/**
 * Whether a class-typed literal can be built by storing each field into the new instance inside an arrow:
 * no spread, no `__proto__` key, and no `await` or `yield` of the enclosing routine, which an arrow cannot hold.
 */
function storesFieldByField(d: ObjectLiteralData): boolean {
	if (d.keys.length != d.properties.length) return false;
	for (let i = 0; i < d.keys.length; i += 1) {
		if (d.keys[i] == "..." || d.keys[i] == "__proto__") return false;
		const suspends = anyDescendant(d.properties[i], (n: Node): Visit => {
			if (n.kind == NodeKind.AwaitExpr || n.kind == NodeKind.YieldExpr) return Visit.Hit;
			return isScopeBoundary(n) ? Visit.Skip : Visit.Descend;
		});
		if (suspends) return false;
	}
	return true;
}

/** A parameter name for the instance that no identifier inside the literal's values spells. */
function literalSelfName(d: ObjectLiteralData): string {
	let name = "$o";
	let n = 0;
	while (d.properties.some((p: Node): boolean => anyDescendant(p, (x: Node): Visit => x.kind == NodeKind.Identifier && (x.data as IdentifierData).name == name ? Visit.Hit : Visit.Descend))) {
		n += 1;
		name = `$o${n}`;
	}
	return name;
}

function emitPlainObjectLiteral(gen: JSGenerator, node: Node, d: ObjectLiteralData): void {
	const omitted = omittedFieldZeros(node, d);
	if (d.keys.length == 0 && omitted.length == 0) {
		emit(gen, "{}");
		return;
	}
	emit(gen, "{ ");
	for (let i = 0; i < d.keys.length; i += 1) {
		if (i > 0) emit(gen, ", ");
		if (d.keys[i] == "..." && i < d.properties.length && d.properties[i].kind == NodeKind.SpreadExpr) {
			emit(gen, "...");
			emitCopyOnRead(gen, (d.properties[i].data as SpreadExprData).spreadArg);
			continue;
		}
		emit(gen, jsPropertyKey(d.keys[i]));
		emit(gen, ": ");
		if (i < d.properties.length) {
			emitCopyOnRead(gen, d.properties[i]);
		}
	}
	for (let i = 0; i < omitted.length; i += 1) {
		if (d.keys.length > 0 || i > 0) emit(gen, ", ");
		emit(gen, omitted[i]);
	}
	emit(gen, " }");
}

function omittedFieldZeros(node: Node, d: ObjectLiteralData): string[] {
	return omittedFields(node, d).map((f: OmittedField): string => `${jsPropertyKey(f.name)}: ${f.zero}`);
}

type OmittedField = { name: string, zero: string };

function omittedFields(node: Node, d: ObjectLiteralData): OmittedField[] {
	const out: OmittedField[] = [];
	if (node.nodeType == null || d.keys.length != d.properties.length) return out;
	const peeled = peelThrough(unwrapRef(node.nodeType), PEEL_ALL);
	const base = peeled == null ? unwrapRef(node.nodeType) : peeled;
	const t = spreadStructOf(base.kind == TypeKind.GenericInstance && base.typeReturn != null ? base.typeReturn : base);
	if (t == null) return out;
	for (let i = 0; i < t.typeNames.length && i < t.typeChildren.length; i += 1) {
		const name = t.typeNames[i];
		if (d.keys.includes(name) || spreadMayProvide(d, name)) continue;
		const zero = jsDefaultValue(t.typeChildren[i]);
		if (zero != "") out.push({ name, zero });
	}
	return out;
}

function spreadMayProvide(d: ObjectLiteralData, name: string): boolean {
	for (let i = 0; i < d.keys.length; i += 1) {
		if (d.keys[i] != "..." || d.properties[i].kind != NodeKind.SpreadExpr) continue;
		const src = spreadStructOf((d.properties[i].data as SpreadExprData).spreadArg.nodeType);
		if (src == null || src.typeNames.includes(name)) return true;
	}
	return false;
}

// ===== Array Literal =====

export function emitArrayLiteral(gen: JSGenerator, node: Node): void {
	const d = node.data as ArrayLiteralData;
	const t = node.nodeType;
	const sized = t != null && t.kind == TypeKind.SizedArray && t.typeReturn != null;
	if (sized && d.elements.length == 0) {
		emit(gen, jsDefaultValue(t));
		return;
	}
	let typedName = "";
	if (sized) {
		typedName = jsTypedArrayName(t.typeReturn.kind);
	}
	if (typedName != "" && d.elements.every((e: Node): boolean => e.kind == NodeKind.NumberLiteral && (e.data as NumberLiteralData).value == 0)) {
		emit(gen, `new ${typedName}(${t.typeValue as int32})`);
		return;
	}
	if (typedName != "") emit(gen, "new " + typedName + "(");
	emit(gen, "[");
	let needComma = false;
	for (let i = 0; i < d.elements.length; i += 1) {
		if (needComma) emit(gen, ", ");
		emitArrayElement(gen, d.elements[i]);
		needComma = true;
	}
	if (sized) {
		const elemDefault = jsDefaultValue(t.typeReturn);
		const fill = elemDefault != "" ? elemDefault : (typedName != "" ? "0" : "null");
		let extra = (t.typeValue as int32) - d.elements.length;
		while (extra > 0) {
			if (needComma) emit(gen, ", ");
			emit(gen, fill);
			needComma = true;
			extra = extra - 1;
		}
	}
	emit(gen, "]");
	if (typedName != "") emit(gen, ")");
}

// ===== Arrow Function =====

export function emitArrowFunction(gen: JSGenerator, node: Node): void {
	const d = node.data as ArrowFunctionData;
	const arrowKind = routineKindFlag(d.arrowFlags);
	const isAsync = arrowKind == "async" || arrowKind == "async_generator" || needsAutoAsync(d.arrowFlags, d.arrowBody);
	if (isAsync) { emit(gen, "async "); }
	if (d.arrowParams.length == 1 && !isAsync) {
		emit(gen, safeJsName(d.arrowParams[0]));
	} else {
		emit(gen, "(");
		emitJoinedSafeStrings(gen, d.arrowParams, ", ", safeJsName);
		emit(gen, ")");
	}
	emit(gen, " => ");
	const expressionBody = d.arrowBody.kind != NodeKind.BlockStmt;
	if (expressionBody) emit(gen, "(");
	emitCopyOnRead(gen, d.arrowBody);
	if (expressionBody) emit(gen, ")");
}

// ===== Function Expression =====

export function emitFunctionExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as FunctionExprData;
	const autoAsync = needsAutoAsync(d.funcExprFlags, d.funcExprBody);
	match (routineKindFlag(d.funcExprFlags)) {
		"async" => { emit(gen, "async function("); },
		"generator" => { emit(gen, autoAsync ? "async function*(" : "function*("); },
		"async_generator" => { emit(gen, "async function*("); },
		_ => { emit(gen, autoAsync ? "async function(" : "function("); },
	};
	emitJoinedSafeStrings(gen, d.funcExprParams, ", ", safeJsName);
	emit(gen, ") ");
	emitNode(gen, d.funcExprBody);
}

// ===== Conditional Expression =====

export function emitConditionalExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as ConditionalExprData;
	emit(gen, "(");
	emitNode(gen, d.ternaryCondition);
	emit(gen, " ? ");
	emitNode(gen, d.ternaryConsequent);
	emit(gen, " : ");
	emitNode(gen, d.ternaryAlternate);
	emit(gen, ")");
}

// ===== Spread Expression =====

export function emitSpreadExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as SpreadExprData;
	emit(gen, "...");
	emitNode(gen, d.spreadArg);
}

// ===== New Expression =====

export function emitNewExpr(gen: JSGenerator, node: Node): void {
	if (emitCollectionNew(gen, node)) return;
	const d = node.data as NewExprData;
	if (isAtomicRef(node.nodeType) && d.newArguments.length == 1) {
		if (!isLockedRef(node.nodeType)) {
			emit(gen, "(");
			emitNode(gen, d.newArguments[0]);
			emit(gen, ")");
			return;
		}
		if (!gen.helpers.lockedRuntime) {
			gen.helpers.lockedRuntime = true;
			gen.staticSlots.push("class msLocked { constructor(value) { this.value = value; this.held = false; } }\n");
		}
		emit(gen, "new msLocked(");
		emitNode(gen, d.newArguments[0]);
		emit(gen, ")");
		return;
	}
	const arrayType = arrayOf(node.nodeType);
	if (arrayType != null && d.newArguments.length == 1) {
		const zero = jsDefaultValue(arrayType.typeReturn);
		if (zero == "0" || zero == "0n" || zero == "false" || zero == "\"\"" || zero == "null") {
			emit(gen, "new globalThis.Array(");
			emitNode(gen, d.newArguments[0]);
			emit(gen, ").fill(" + zero + ")");
			return;
		}
		if (zero != "") {
			emit(gen, "globalThis.Array.from({ length: ");
			emitNode(gen, d.newArguments[0]);
			emit(gen, " }, () => (" + zero + "))");
			return;
		}
	}
	emit(gen, "new ");
	emitNode(gen, d.newCallee);
	emit(gen, "(");
	emitCtorArguments(gen, node.resolvedSym, d.newArguments);
	emit(gen, ")");
}

// A class declaration that produces no JS at all: an `extern class` binds a
// native global, a `@jsHost` class is the host's class of its name, and a class merged onto a callable namespace resolves to the
// prelude function of the same name. Both emitters must agree — the ES-module
// path writes `export ` before it dispatches, so it has to decide first or it
// leaves a dangling keyword behind.
export function classEmitsNoJs(node: Node): boolean {
	if (node.flags.has(NodeFlag.ExternC)) return true;
	return node.resolvedSym != null && (node.resolvedSym.symbolKind == SymbolKind.Function || hasFlag(node.resolvedSym, SymbolFlag.JsHost));
}

export function ctorBodyMark(gen: JSGenerator, position: int32): string {
	while (gen.helpers.ctorBodyMarks < position) {
		gen.helpers.ctorBodyMarks += 1;
		const n = gen.helpers.ctorBodyMarks;
		gen.staticSlots.push(`const msCtorBody${n} = globalThis.Symbol.for("metascript.constructor.${n}");\n`);
	}
	return `msCtorBody${position}`;
}

function emitCtorArguments(gen: JSGenerator, body: Symbol | null, args: Node[]): void {
	const position = ctorBodyPosition(body);
	const owner = position > 0 ? classDeclNodeOf((body!.instantiatedFrom ?? body!).ctorOwner!) : null;
	if (position > 0 && (owner == null || !classEmitsNoJs(owner))) emit(gen, args.length > 0 ? ctorBodyMark(gen, position) + ", " : ctorBodyMark(gen, position));
	emitJoinedNodes(gen, args, ", ");
}

// ===== Type Assertion (no-op in JS) =====

export function emitTypeAssertion(gen: JSGenerator, node: Node): void {
	const d = node.data as TypeAssertionData;
	if (node.flags.has(NodeFlag.ConvCheck) && emitCheckedNarrowing(gen, node, d)) return;
	const target = checkedConversionTarget(node);
	if (target == null) {
		emitNode(gen, d.asExpr);
		return;
	}
	emit(gen, "((v) => (v == null || v instanceof ");
	emitNode(gen, classReference(target, node.location));
	const shown = target.instantiatedFrom != null ? namedTypeDisplay(checkedConversionBody(node)!) : target.name;
	emit(gen, ") ? v : ");
	emitDefectCall(gen, "\"invalid object conversion: \" + " + classDisplayName(gen) + " + \" is not " + escapeJSString(shown) + "\"", node.location);
	emit(gen, ")(");
	emitNode(gen, d.asExpr);
	emit(gen, ")");
}

function namedTypeDisplay(t: Type): string {
	if (t.sym != null && t.sym.name != "") return t.sym.name;
	if (t.kind != TypeKind.Union) return typeDisplayName(t);
	const names: string[] = [];
	for (const m of t.typeChildren) names.push(unionMemberDisplay(m));
	return names.join(" | ");
}

function assertedUnion(d: TypeAssertionData): Type | null {
	let from = d.asExpr;
	if (from.kind == NodeKind.HiddenSubConv) from = (from.data as HiddenStdConvData).convExpr;
	const fromType = from.nodeType;
	if (fromType == null) return null;
	const union = isMaybeType(fromType) && fromType.typeReturn != null ? fromType.typeReturn : fromType;
	return isTagCarriedUnion(union) ? union : null;
}

function openTagTest(gen: JSGenerator, member: Type, union: Type, pass: string, location: SourceLocation): void {
	openMemberTest(gen, member, union, pass + "typeof v === \"" + heldKindOf(member) + "\"", [], location);
}

function openMemberTest(gen: JSGenerator, member: Type, union: Type, check: string, excluded: Symbol[], location: SourceLocation): void {
	emit(gen, "((v) => (" + check);
	for (const cls of excluded) {
		emit(gen, " && !(v instanceof ");
		emitNode(gen, classReference(cls, location));
		emit(gen, ")");
	}
	emit(gen, ") ? v : ");
	emitNode(gen, defectRef(gen, location));
	emit(gen, "(\"member '" + escapeJSString(unionMemberDisplay(member)) + "' is not accessible for type '" + escapeJSString(namedTypeDisplay(union)) + "' using '\" + ");
	emitHeldMember(gen, union, location);
	emit(gen, " + \"'\"))(");
}

function classDepth(t: Type): int32 {
	let depth = 0;
	let parent = classParentOf(t);
	while (parent != null) {
		depth += 1;
		parent = classParentOf(parent);
	}
	return depth;
}

function emitHeldMember(gen: JSGenerator, union: Type, location: SourceLocation): void {
	const classes: Type[] = [];
	let deepest = 0;
	const kinds: string[] = [];
	const names: string[] = [];
	for (const m of union.typeChildren) {
		if (m == null) continue;
		const kind = heldKindOf(m);
		if (kind == "class") {
			classes.push(m);
			if (classDepth(m) > deepest) deepest = classDepth(m);
			continue;
		}
		const at = kinds.indexOf(kind);
		if (at < 0) {
			kinds.push(kind);
			names.push(unionMemberDisplay(m));
		} else {
			names[at] = names[at] + " | " + unionMemberDisplay(m);
		}
	}
	emit(gen, "(");
	for (let depth = deepest; depth >= 0; depth -= 1) {
		for (const m of classes) {
			if (classDepth(m) != depth) continue;
			emit(gen, "v instanceof ");
			emitNode(gen, classReference(runtimeClassSym(m.typeReturn)!, location));
			emit(gen, " ? \"" + escapeJSString(unionMemberDisplay(m)) + "\" : ");
		}
	}
	for (let i = 0; i < kinds.length; i += 1) {
		emit(gen, heldKindTest(kinds[i]) + " ? \"" + escapeJSString(names[i]) + "\" : ");
	}
	emit(gen, "typeof v)");
}

function heldKindOf(m: Type): string {
	const repr = peelToRepr(m);
	if (repr != null && (repr.kind == TypeKind.Int64 || repr.kind == TypeKind.Uint64)) return "bigint";
	return jsMemberKind(m);
}

function heldKindTest(kind: string): string {
	if (kind == "null") return "v == null";
	if (kind == "array") return "globalThis.Array.isArray(v)";
	if (kind == "object") return "(v !== null && typeof v === \"object\" && !globalThis.Array.isArray(v))";
	return "typeof v === \"" + kind + "\"";
}

function soleMemberOfKind(union: Type, kind: string): boolean {
	let n = 0;
	for (const m of union.typeChildren) {
		if (m != null && jsMemberKind(m) == kind) n += 1;
	}
	return n == 1;
}

function classMembers(union: Type): Symbol[] | null {
	const classes: Symbol[] = [];
	for (const m of union.typeChildren) {
		if (m == null || jsMemberKind(m) != "class") continue;
		const body = m.typeReturn;
		if (body == null || body.kind == TypeKind.GenericInstance) return null;
		classes.push(runtimeClassSym(body)!);
	}
	return classes;
}

export function defectRef(gen: JSGenerator, location: SourceLocation): Node {
	if (gen.checker == null) throw new Error("internal: a JS generator with no checker context emits a defect call");
	return makeTypedIdentResolved(compilerProc(gen.checker!, "msDefect"), null, location);
}

function emitDefectCall(gen: JSGenerator, message: string, location: SourceLocation): void {
	emitNode(gen, defectRef(gen, location));
	emit(gen, "(" + message + ")");
}

function classDisplayName(gen: JSGenerator): string {
	if (!gen.helpers.classNameRuntime) {
		gen.helpers.classNameRuntime = true;
		gen.staticSlots.push("function msClassDisplayName(v) { const c = v.constructor; const k = \"metascript.typeDisplayName\"; return globalThis.Object.prototype.hasOwnProperty.call(c, k) ? c[k] : c.name; }\n");
	}
	return "msClassDisplayName(v)";
}

function classReference(sym: Symbol, location: SourceLocation): Node {
	const classRef = createNodeAt(NodeKind.Identifier, { name: sym.name } as IdentifierData, location);
	classRef.resolvedSym = sym;
	classRef.nodeType = sym.symbolType;
	return classRef;
}

function openClassTest(gen: JSGenerator, cls: Symbol, member: Type, union: Type, pass: string, location: SourceLocation): void {
	const shown = escapeJSString(typeDisplayName(member));
	emit(gen, "((v) => (" + pass + "v instanceof ");
	emitNode(gen, classReference(cls, location));
	emit(gen, ") ? v : ");
	emitNode(gen, defectRef(gen, location));
	emit(gen, "(v !== null && typeof v === \"object\" && !globalThis.Array.isArray(v) && v.constructor !== globalThis.Object ? \"invalid object conversion: \" + " + classDisplayName(gen) + " + \" is not " + shown + "\" : \"member '" + shown + "' is not accessible for type '" + escapeJSString(namedTypeDisplay(union)) + "' using '\" + ");
	emitHeldMember(gen, union, location);
	emit(gen, " + \"'\"))(");
}

function classTarget(node: Node, payload: Type): Symbol | null {
	const body = payload.kind == TypeKind.Ref ? payload.typeReturn : null;
	const cls = runtimeClassSym(body);
	if (cls == null || body == null || body.kind != TypeKind.GenericInstance) return cls;
	const instance = node.typeExpr != null ? node.typeExpr.resolvedSym : null;
	if (instance == null) throw new Error(`internal: the union conversion to ${typeDisplayName(body)} has no instance class`);
	return instance;
}

function emitCheckedNarrowing(gen: JSGenerator, node: Node, d: TypeAssertionData): boolean {
	const t = node.nodeType;
	if (t == null) return false;
	const refMember = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
	const nullable = isMaybeType(t) || refMember != null;
	const payload = isMaybeType(t) && t.typeReturn != null ? t.typeReturn : refMember != null ? refMember : t;
	const pass = nullable ? "v == null || " : "";
	const union = assertedUnion(d);
	if (payload.kind != TypeKind.String && isStringLike(payload)) {
		const literals: Type[] = payload.kind == TypeKind.StringLiteral ? [payload] : payload.typeChildren;
		const tests: string[] = [];
		for (const lit of literals) tests.push("v === \"" + escapeJSString(lit.typeName) + "\"");
		emit(gen, "((v) => (" + pass + tests.join(" || ") + ") ? v : ");
		emitDefectCall(gen, "\"invalid union conversion: \" + globalThis.JSON.stringify(v) + \" is not " + escapeJSString(namedTypeDisplay(payload)) + "\"", node.location);
		emit(gen, ")(");
		let stringSlot: Type | null = null;
		if (union != null) {
			for (const m of union.typeChildren) if (m.kind == TypeKind.String) stringSlot = m;
		}
		if (union != null && stringSlot != null) openTagTest(gen, stringSlot, union, pass, node.location);
		emitNode(gen, d.asExpr);
		emit(gen, union != null && stringSlot != null ? "))" : ")");
		return true;
	}
	const numbers = numberLiteralSet(payload);
	if (numbers != null) {
		const tests: string[] = [];
		for (const lit of numbers) tests.push("v == " + lit.typeName);
		emit(gen, "((v) => (" + pass + tests.join(" || ") + ") ? v : ");
		emitDefectCall(gen, "\"invalid union conversion: \" + globalThis.String(v) + \" is not " + escapeJSString(namedTypeDisplay(payload)) + "\"", node.location);
		emit(gen, ")(");
		emitNode(gen, d.asExpr);
		emit(gen, ")");
		return true;
	}
	if (union == null) return false;
	const cls = classTarget(node, payload);
	if (cls != null) {
		openClassTest(gen, cls, payload, union, pass, node.location);
		emitNode(gen, d.asExpr);
		emit(gen, ")");
		return true;
	}
	const kind = jsMemberKind(payload);
	if (kind == "null" || kind == "class") return false;
	if (kind == "array") {
		if (!soleMemberOfKind(union, kind)) return false;
		openMemberTest(gen, payload, union, pass + "globalThis.Array.isArray(v)", [], node.location);
	} else if (kind == "object") {
		const classes = classMembers(union);
		if (!soleMemberOfKind(union, kind) || classes == null) return false;
		openMemberTest(gen, payload, union, pass + "v !== null && typeof v === \"object\" && !globalThis.Array.isArray(v)", classes, node.location);
	} else {
		openTagTest(gen, payload, union, pass, node.location);
	}
	emitNode(gen, d.asExpr);
	emit(gen, ")");
	return true;
}

function checkedConversionBody(node: Node): Type | null {
	if (!node.flags.has(NodeFlag.ObjCheck) || node.nodeType == null) return null;
	const t = node.nodeType.kind == TypeKind.Union ? unwrapRefNullUnion(node.nodeType) : node.nodeType;
	return t != null && t.kind == TypeKind.Ref ? t.typeReturn : null;
}

function checkedConversionTarget(node: Node): Symbol | null {
	const body = checkedConversionBody(node);
	if (body == null) return null;
	if (body.kind != TypeKind.GenericInstance) return body.sym;
	if (hasGenericParams(body)) return null;
	const instance = node.typeExpr != null ? node.typeExpr.resolvedSym : null;
	if (instance == null || instance.instantiatedFrom == null) throw new Error(`internal: the checked conversion to ${typeDisplayName(body)} has no instance class`);
	return instance;
}

// ===== Move Expression =====

// The slot's declared type, not the read's: an assignment narrows `h.n` to its non-null member, and the slot still empties to null.
function movedSlotType(source: Node): Type | null {
	if (source.kind != NodeKind.MemberExpr) return source.nodeType;
	const md = source.data as MemberExprData;
	const shape = spreadStructOf(md.object.nodeType);
	if (shape == null) return source.nodeType;
	const at = shape.typeNames.indexOf(md.property);
	return at >= 0 && at < shape.typeChildren.length && !hasGenericParams(shape.typeChildren[at]) ? shape.typeChildren[at] : source.nodeType;
}

export function emitMoveExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as MoveExprData;
	const source = emittedNode(d.moveArg);
	const emptied = jsMovedValue(movedSlotType(source));
	if (emptied != "" && source.kind == NodeKind.MemberExpr && !(source.data as MemberExprData).isOptional
			&& (source.data as MemberExprData).object.nodeType != null && (source.data as MemberExprData).object.nodeType!.kind != TypeKind.Module) {
		const md = source.data as MemberExprData;
		const field = "m$o" + jsPropertyAccess(md.property);
		emit(gen, `((m$o) => { const m$v = ${field}; ${field} = ${emptied}; return m$v; })(`);
		emitNode(gen, md.object);
		emit(gen, ")");
		return;
	}
	if (emptied != "" && source.kind == NodeKind.ArrayAccess) {
		const ad = source.data as ArrayAccessData;
		emit(gen, `((m$a, m$i) => { const m$v = m$a[m$i]; m$a[m$i] = ${emptied}; return m$v; })(`);
		emitNode(gen, ad.array);
		emit(gen, ", ");
		emitNode(gen, ad.index);
		emit(gen, ")");
		return;
	}
	emitNode(gen, d.moveArg);
}

// ===== Await Expression (fallback if not lowered) =====

export function emitAwaitExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as AwaitExprData;
	emit(gen, "await ");
	emitNode(gen, d.awaitArg);
}

// ===== Yield Expression (fallback if not lowered) =====

export function emitYieldExpr(gen: JSGenerator, node: Node): void {
	const d = node.data as YieldExprData;
	if (d.isDelegate) {
		emit(gen, "yield* ");
	} else {
		emit(gen, "yield ");
	}
	emitNode(gen, d.yieldArg);
}
