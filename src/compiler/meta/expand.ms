// src/compiler/meta/expand.ms
//
// Phase B v1 — Macro expansion pass.
//
// Walks the program AST, finds user-defined MacroInvocation nodes, runs the
// matching macro body in the Raiser VM, deserializes the result via valueToNode,
// and splices it back into the AST.
//
// What works in v1:
//   - Macros that return plain object literals matching the Node serialization
//     shape (e.g., `return { kind: 0, line: 1, column: 1, value: 42 };`)
//   - Macros with arguments — args are bound as wrapper-Program const decls
//   - Recursive expansion: macro outputs containing macros are re-walked
//   - Built-in directives (@emit, @include, @target, etc.) pass through unchanged
//
// What doesn't work in v1 (deferred to later phases):
//   - createNodeAt(...) calls inside macro body (Raiser doesn't import std/meta)
//   - quote { } / ${} interpolation
//   - Bare name(...) invocation without @ prefix

import {
	Node, NodeKind, SourceLocation, makeLoc, createNode, createNodeAt, DeclKind,
	BlockStmtData, ExprStmtData, ReturnStmtData, IfStmtData, WhileStmtData,
	VariableDeclData, FunctionDeclData, ExportDeclData, ProgramData,
	DecoratedDeclData, MacroInvocationData,
	ObjectLiteralData, ArrayLiteralData, IdentifierData, MemberExprData,
	NumberLiteralData, StringLiteralData, BooleanLiteralData,
	BinaryExprData, CallExprData,
	QuoteExprData,
	// Additional NodeKinds for full walker coverage
	UnaryExprData, ArrayAccessData, ConditionalExprData,
	ForStmtData, ForOfStmtData, ForInStmtData, DoWhileStmtData,
	SwitchStmtData, SwitchCaseData, TryCatchStmtData,
	MatchStmtData, MatchExprData, MatchCaseData,
	ArrowFunctionData, FunctionExprData,
	MethodDeclData, ConstructorDeclData, ClassDeclData, PropertyDeclData,
	ThrowStmtData, DeferStmtData,
	// Strip checker-inserted wrappers when serializing macro args
	HiddenDerefData, HiddenStdConvData,
	// Type AST — Step 3 SERIALIZE: emit nodeType + type-AST kind fields
	TypeObjectData, TypeArrayData, TypeUnionData, TypeIntersectionData, TypeGenericData, TypeFunctionData,
	// SERIALIZE A2 — macro multi-decl emission
	SpliceManyData,
	// JSX (compile-time only — addKindFields cases for quote {<...>})
	JSXElementData, JSXFragmentData, JSXTextData, JSXExpressionContainerData, JSXAttributeData, JSXSpreadAttributeData, ComputedPropertyData,
	// Full addKindFields parity with bridge.ms nodeToValue (macros read fields of any NodeKind)
	BigIntLiteralData, RegexLiteralData, UpdateExprData, TypeAssertionData, SatisfiesExprData, SpreadExprData,
	NewExprData, TryExprData, AwaitExprData, YieldExprData, MoveExprData, OutExprData, SizeofExprData,
	ComptimeBlockData, TypeAnnotationData, ArrayPatternData, ObjectPatternData, ObjectPatternPropData,
	DestructuringDeclData, BreakStmtData, ContinueStmtData, UnreachableStmtData, ImportDeclData,
	TypeAliasDeclData, EnumDeclData, InterfaceDeclData, ActorDeclData, ExternDeclData, MacroDeclData,
	TestDeclData, AssertStmtData,
	// SymbolKind for Case 2 enum-member rewrite (Bug B Layer 2)
	SymbolKind, NodeFlag, Symbol,
} from "../../ast/node";
import { BuiltinKind } from "../../ast/node";
import { CheckerContext, CheckerError, Severity, addError, addErrorFullRange, createContext, extractGenericNames, macroPreludeSym, instantiationOf } from "../../checker/context";
import { walkNode, mapChildren } from "../../transform/walker";
import { forEachChild } from "../../ast/visitor";
import { nextQuoteGensymSuffix } from "../../checker/template";
import { isUnresolvedType, genericParamNamesOf, int32Type } from "../../checker/types";
import { declaringModuleCtx } from "../../checker/instantiate";
import { lookupSymbol, lookupSymbolInDefiningScope, scopeDefining, hasFlag, SymbolFlag, isTypeSymbol } from "../../checker/symbol";
import { metaTaggedFor, registeredModuleSymbols, metaNodeType, metaNodeKindType, metaDeclKindType, metaExternKindType } from "./stdTags";
import { bindMetaBodyNames, metaIntrinsicOf } from "../../checker/bindNames";
import { anyArgIsParametric, rewriteCallAsMacroInvocation, invokedMacroSym, macroDeclOf, macroFormalTypes, isDirectiveInvocation } from "../../checker/callResolve";
import { macroParamNames } from "../../ast/macroParams";
import { stillDecoratedMessage, peelToImpl } from "./typeQuery";
import { callMacroEngineCompiler, EngineMacroResult, registerMacroBodyPreparer, registerComptimeHelperPreparer, registerHelperBindSymBaker, pushActiveMetaCtx, popActiveMetaCtx, engineCompiling, engineStdSymbol, engineHolds, recheckEpoch } from "./callbacks";
import { isBuiltinDirective } from "../../checker/decoratorHelpers";
import "./decorators";
import { cloneNodeForCheck, cloneNodeKeepSem } from "../../monomorphize/clone";
import { RaiserValue, raiserNil } from "../../raiser/value";
import { RaiserContext } from "../../raiser/context";
import { RaiserVM, vmReleaseHeaps } from "../../raiser/vm";
import { callWithComptimeHostPolicy } from "./hostPolicy";
import { bindExpandedSubtree } from "../../binder/binder";
import { takeWireRefusals, nodeToValue, builtNodeToValue, stripMacroArgWrappers, mkNumber, mkString, mkBool, mkNull, synthToken, mapTypeToAst, registerBakedSym, registerBakedType, valueToExpansion, boundMark, releaseBound, heapHandles, metaHandlesOf } from "./bridge";
import { MetaHandles } from "../../checker/dispatchRegistry";
import { symbolCarried } from "../../checker/symbol";
import { ensureShaped, resolveAnnotation, predicateTextOf } from "../../checker/resolvePass";
import { parseIntStr, splitTopLevel } from "../../utils/string";
import { ModuleGraph } from "../../module/graph";
import { addWarning } from "../../checker/context";


// ===== Quote lowering: quote { code } → ObjectLiteral AST =====
//
// Converts a QuoteExpr into an ObjectLiteral tree at preprocessing time
// (before Raiser execution). splice(expr) inside the quote body emits the
// arg expression directly — the Raiser evaluates it at runtime and inserts
// the resulting Node value. Everything else becomes literal ObjectLiteral
// data via nodeToASTLiteral.

// Flag: when true, nodeToASTLiteral checks for splice() calls and emits
// their argument expressions as-is instead of lowering to ObjectLiteral.
let _quoteSpliceActive = false;

let _metaScope: CheckerContext | null = null;
let _metaBound: Map<Node, Symbol | null> = new Map<Node, Symbol | null>();
let _metaQuoted: Map<Node, Symbol> = new Map<Node, Symbol>();
let _metaDefiner = "";

interface MetaScope { scope: CheckerContext | null; bound: Map<Node, Symbol | null>; quoted: Map<Node, Symbol>; definer: string; }

function enterMetaScope(scope: CheckerContext, definer: string, params: string[], body: Node): MetaScope {
	const outer: MetaScope = { scope: _metaScope, bound: _metaBound, quoted: _metaQuoted, definer: _metaDefiner };
	_metaScope = scope;
	_metaDefiner = definer;
	_metaQuoted = new Map<Node, Symbol>();
	_metaBound = bindMetaBodyNames(scope, definer, params, body, _metaQuoted);
	return outer;
}

function leaveMetaScope(outer: MetaScope): void {
	_metaScope = outer.scope;
	_metaBound = outer.bound;
	_metaQuoted = outer.quoted;
	_metaDefiner = outer.definer;
}

function metaKind(n: Node | null): BuiltinKind {
	if (n == null || _metaScope == null) return BuiltinKind.None;
	return metaIntrinsicOf(_metaScope!, _metaBound, n);
}

function macroScopeOf(ctx: CheckerContext, macroSym: Symbol): CheckerContext {
	if (macroSym.modulePath == "" || macroSym.modulePath == ctx.modulePath) return ctx;
	const declCtx = declaringModuleCtx(ctx, macroSym);
	return declCtx != null ? declCtx : ctx;
}

function isSpliceCall(node: Node | null): boolean {
	if (node == null || node.kind != NodeKind.CallExpr) return false;
	const cd = node.data as CallExprData;
	if (cd.arguments.length != 1) return false;
	return node.flags.has(NodeFlag.QuoteSplice) || metaKind(cd.callee) == BuiltinKind.MetaSplice;
}

let _quoteGensym: HashSet<Node> = new HashSet<Node>();
let _quoteTypeLocals: Map<Node, string[]> = new Map<Node, string[]>();

// The std/meta `msMetaBindSym` host while a typed getTypeImpl literal is built:
// a Symbol cannot be spelled as a literal, so nodeToASTLiteral reads it back from
// a bound handle the way a static bindSym does.
let _bindSymHost: Symbol | null = null;

function withNames(scope: string[], names: string[]): string[] {
	if (names.length == 0) return scope;
	const out: string[] = [];
	for (const s of scope) out.push(s);
	for (const nm of names) { if (nm != "") out.push(nm); }
	return out;
}

function withoutNames(scope: string[], names: string[]): string[] {
	if (names.length == 0) return scope;
	const out: string[] = [];
	for (const s of scope) { if (!names.includes(s)) out.push(s); }
	return out;
}

function patternNames(n: Node | null, out: string[]): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) { out.push((n.data as IdentifierData).name); return; }
	forEachChild(n, (c: Node): void => { patternNames(c, out); });
}

function markQuoteChildren(n: Node, scope: string[]): void {
	forEachChild(n, (c: Node): void => { markQuoteLocals(c, scope); });
}

function markQuoteLocals(n: Node | null, scope: string[]): void {
	if (n == null || isSpliceCall(n)) return;
	const k = n.kind;
	if (k == NodeKind.Identifier) {
		if (scope.includes((n.data as IdentifierData).name)) _quoteGensym.add(n);
	} else if (k == NodeKind.BlockStmt) {
		const declared: string[] = [];
		const destructured: string[] = [];
		for (const s of (n.data as BlockStmtData).statements) {
			if (s.kind == NodeKind.VariableDecl) declared.push((s.data as VariableDeclData).declName);
			else if (s.kind == NodeKind.DestructuringDecl) patternNames((s.data as DestructuringDeclData).destrPattern, destructured);
		}
		markQuoteChildren(n, withoutNames(withNames(scope, declared), destructured));
	} else if (k == NodeKind.VariableDecl) {
		_quoteGensym.add(n);
		markQuoteChildren(n, scope);
	} else if (k == NodeKind.ForStmt) {
		const init = (n.data as ForStmtData).forInit;
		const names: string[] = init != null && init.kind == NodeKind.VariableDecl ? [(init.data as VariableDeclData).declName] : [];
		markQuoteChildren(n, withNames(scope, names));
	} else if (k == NodeKind.ForOfStmt) {
		const d = n.data as ForOfStmtData;
		if (d.forOfPattern != null) {
			const bound: string[] = [];
			patternNames(d.forOfPattern, bound);
			markQuoteChildren(n, withoutNames(scope, bound));
		} else {
			_quoteGensym.add(n);
			markQuoteChildren(n, withNames(scope, [d.forOfBinding]));
		}
	} else if (k == NodeKind.ForInStmt) {
		_quoteGensym.add(n);
		markQuoteChildren(n, withNames(scope, [(n.data as ForInStmtData).forInBinding]));
	} else if (k == NodeKind.TryCatchStmt) {
		const d = n.data as TryCatchStmtData;
		if (d.catchName != "") _quoteGensym.add(n);
		markQuoteLocals(d.tryBody, scope);
		markQuoteLocals(d.catchBody, withNames(scope, [d.catchName]));
		markQuoteLocals(d.finallyBody, scope);
	} else if (k == NodeKind.ArrowFunction || k == NodeKind.FunctionExpr || k == NodeKind.FunctionDecl) {
		const params = k == NodeKind.ArrowFunction ? (n.data as ArrowFunctionData).arrowParams
			: k == NodeKind.FunctionExpr ? (n.data as FunctionExprData).funcExprParams
			: (n.data as FunctionDeclData).params;
		if (params.length > 0) _quoteGensym.add(n);
		markQuoteChildren(n, withNames(scope, params));
	} else if (k == NodeKind.MatchCase) {
		const bound: string[] = [];
		for (const p of (n.data as MatchCaseData).casePatterns) patternNames(p, bound);
		markQuoteChildren(n, withoutNames(scope, bound));
	} else {
		markQuoteChildren(n, scope);
	}
}

function lowerQuoteExpr(h: MetaHandles, node: Node): Node {
	const d = node.data as QuoteExprData;
	const body = d.quoteBody;
	if (body == null) return mkNull(node.location);
	const loc = node.location;

	_quoteGensym = new HashSet<Node>();
	markQuoteLocals(body, []);
	_quoteTypeLocals = new Map<Node, string[]>();
	scopeQuoteTypeLocals(body, []);
	// Enable splice detection in nodeToASTLiteral
	_quoteSpliceActive = true;

	let result: Node;
	const bd = body.data as BlockStmtData;
	// Single-expression shorthand: quote { expr } → lower the expr
	if (bd.statements.length == 1 && bd.statements[0].kind == NodeKind.ExprStmt) {
		const inner = (bd.statements[0].data as ExprStmtData).expr;
		// Top-level splice: quote { splice(x) } → just x
		if (isSpliceCall(inner)) {
			result = (inner.data as CallExprData).arguments[0];
		} else {
			result = nodeToASTLiteral(h, inner, loc);
		}
	} else {
		// Multi-statement or non-expression: lower the entire BlockStmt
		result = nodeToASTLiteral(h, body, loc);
	}

	_quoteSpliceActive = false;
	_quoteGensym = new HashSet<Node>();
	_quoteTypeLocals = new Map<Node, string[]>();
	return result;
}

function collectGenericNames(params: string, out: string[]): void {
	for (const name of splitTopLevel(genericParamNamesOf(params), ",")) { if (name != "") out.push(name); }
}

function declaredTypeName(n: Node): string {
	return match (n.kind) {
		NodeKind.ClassDecl => (n.data as ClassDeclData).className,
		NodeKind.ActorDecl => (n.data as ActorDeclData).actorName,
		NodeKind.InterfaceDecl | NodeKind.StructDecl => (n.data as InterfaceDeclData).interfaceName,
		NodeKind.EnumDecl => (n.data as EnumDeclData).enumName,
		NodeKind.TypeAliasDecl => (n.data as TypeAliasDeclData).aliasName,
		_ => "",
	};
}

function addOwnGenericNames(n: Node, out: string[]): void {
	match (n.kind) {
		NodeKind.ClassDecl | NodeKind.ActorDecl | NodeKind.InterfaceDecl | NodeKind.StructDecl => collectGenericNames(n.typeArg, out),
		NodeKind.TypeAliasDecl => collectGenericNames((n.data as TypeAliasDeclData).aliasGenericParams, out),
		NodeKind.FunctionDecl => { for (const g of extractGenericNames((n.data as FunctionDeclData).fnFlags)) out.push(g); },
		NodeKind.MethodDecl => { for (const g of extractGenericNames((n.data as MethodDeclData).methodFlags)) out.push(g); },
		NodeKind.ArrowFunction => { for (const g of extractGenericNames((n.data as ArrowFunctionData).arrowFlags)) out.push(g); },
		NodeKind.FunctionExpr => { for (const g of extractGenericNames((n.data as FunctionExprData).funcExprFlags)) out.push(g); },
		_ => {},
	};
}

function scopeQuoteTypeLocals(n: Node | null, outer: string[]): void {
	if (n == null) return;
	const visible = outer.slice(0);
	forEachChild(n, (c: Node): void => { const name = declaredTypeName(c); if (name != "") visible.push(name); });
	addOwnGenericNames(n, visible);
	_quoteTypeLocals.set(n, visible);
	if (n.genericDefaults != null) {
		for (const annotation of n.genericDefaults) scopeQuoteTypeLocals(annotation, visible);
	}
	forEachChild(n, (c: Node): void => { scopeQuoteTypeLocals(c, visible); });
}

function isNameStart(ch: string): boolean {
	return (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || ch == "_" || ch == "$";
}

function isNamePart(ch: string): boolean {
	return isNameStart(ch) || (ch >= "0" && ch <= "9");
}

struct TypeTextName {
	name: string;
	namesValue: boolean;
}

// The names a type text refers to by itself, each marked when it names a value (the operand
// of `typeof`). A member name after `.` and the text of a string literal type name nothing.
function referencedTypeNames(text: string): TypeTextName[] {
	const out: TypeTextName[] = [];
	let i = 0;
	let afterDot = false;
	let afterTypeof = false;
	while (i < text.length) {
		const ch = text.charAt(i);
		if (ch == "\"" || ch == "'" || ch == "`") {
			let end = i + 1;
			while (end < text.length && text.charAt(end) != ch) end += text.charAt(end) == "\\" ? 2 : 1;
			i = end + 1;
			afterDot = false;
			afterTypeof = false;
			continue;
		}
		if (!isNameStart(ch)) {
			if (ch != " ") { afterDot = ch == "."; afterTypeof = false; }
			i += 1;
			continue;
		}
		let end = i + 1;
		while (end < text.length && isNamePart(text.charAt(end))) end += 1;
		const name = text.slice(i, end);
		if (name == "typeof") {
			afterTypeof = true;
		} else if (!afterDot) {
			const seen = out.findIndex((n: TypeTextName): boolean => n.name == name);
			if (seen < 0) out.push({ name, namesValue: afterTypeof });
			else if (afterTypeof) out[seen].namesValue = true;
		}
		if (name != "typeof") afterTypeof = false;
		afterDot = false;
		i = end;
	}
	return out;
}

function namesAnyOf(text: string, names: string[]): boolean {
	for (const n of referencedTypeNames(text)) { if (names.includes(n.name)) return true; }
	return false;
}

// A quote's type text binds where the quote is written. When the whole text resolves there,
// the operand carries its Type. When it also names the quote's own types, or a name only the
// expansion site declares, the operand carries each other name bound to the declaration it
// names where the quote is written, and the text resolves where the quote expands.
function quotedTypeOperand(text: string, locals: string[], loc: SourceLocation): Node | null {
	if (text == "" || _metaScope == null || _metaDefiner == "") return null;
	return typeOperandInScope(text, locals, _metaScope!, _metaDefiner, loc);
}

function typeOperandInScope(text: string, locals: string[], ctx: CheckerContext, definer: string, loc: SourceLocation): Node | null {
	const home = scopeDefining(ctx.table, definer, definer);
	if (home == null) return null;
	const here = ctx.table.current;
	ctx.table.current = home;
	const whole = text.indexOf("typeof") < 0 && !namesAnyOf(text, locals) ? wholeTypeOperand(text, ctx, loc) : null;
	const operand = whole ?? typeNameBindings(text, locals, ctx, loc);
	ctx.table.current = here;
	return operand;
}

export function bindGenericDefaultTypes(node: Node, ctx: CheckerContext, definer: string): void {
	if (node.genericDefaults == null) return;
	const locals: string[] = [];
	addOwnGenericNames(node, locals);
	const defaults: (Node | null)[] = [];
	for (const annotation of node.genericDefaults) {
		if (annotation == null) {
			defaults.push(null);
			continue;
		}
		const copied = cloneNodeKeepSem(annotation);
		copied.typeExpr = typeOperandInScope((copied.data as TypeAnnotationData).annotationType, locals, ctx, definer, copied.location);
		if (copied.typeExpr != null) copied.typeExpr.flags = copied.typeExpr.flags.incl(NodeFlag.BoundSym);
		defaults.push(copied);
	}
	node.genericDefaults = defaults;
}

function wholeTypeOperand(text: string, ctx: CheckerContext, loc: SourceLocation): Node | null {
	const mark = ctx.errors.length;
	const t = resolveAnnotation(text, ctx, loc.line, loc.column);
	const failed = ctx.errors.length > mark || isUnresolvedType(t);
	while (ctx.errors.length > mark) { ctx.errors.pop(); }
	if (failed) return null;
	const operand = createNodeAt(NodeKind.Identifier, { name: text } as IdentifierData, loc);
	operand.nodeType = t;
	return operand;
}

function typeNameBindings(text: string, locals: string[], ctx: CheckerContext, loc: SourceLocation): Node | null {
	const bindings: Node[] = [];
	for (const n of referencedTypeNames(text)) {
		const name = n.name;
		if (locals.includes(name)) continue;
		const sym = lookupSymbol(ctx.table, name);
		if (sym == null || !(n.namesValue || isTypeSymbol(sym) || sym.symbolKind == SymbolKind.Module)) continue;
		if (sym.symbolKind != SymbolKind.Macro) ensureShaped(sym, ctx);
		const binding = createNodeAt(NodeKind.Identifier, { name } as IdentifierData, loc);
		binding.resolvedSym = sym;
		binding.flags = binding.flags.incl(NodeFlag.BoundSym);
		bindings.push(binding);
	}
	if (bindings.length == 0) return null;
	const operand = createNodeAt(NodeKind.Identifier, { name: text } as IdentifierData, loc);
	operand.typeExprs = bindings;
	return operand;
}

function typeOperandLiteral(h: MetaHandles, operand: Node | null, loc: SourceLocation): Node {
	const literal = nodeToASTLiteral(h, operand, loc, false);
	if (operand == null || operand.typeExprs == null) return literal;
	const elements: Node[] = [];
	for (const binding of operand.typeExprs) elements.push(nodeToASTLiteral(h, binding, loc, false));
	const d = literal.data as ObjectLiteralData;
	d.keys.push("boundTypeNames");
	d.properties.push(createNodeAt(NodeKind.ArrayLiteral, { elements }, loc));
	return literal;
}

function addQuotedTypeOperand(h: MetaHandles, keys: string[], values: Node[], text: string, locals: string[], loc: SourceLocation): void {
	const operand = quotedTypeOperand(text, locals, loc);
	if (operand == null) return;
	keys.push("boundTypeExpr");
	values.push(typeOperandLiteral(h, operand, loc));
}

function addQuotedTypeOperands(h: MetaHandles, keys: string[], values: Node[], text: string, locals: string[], loc: SourceLocation): void {
	if (text == "") return;
	const elements: Node[] = [];
	for (const part of splitTopLevel(text, ",")) {
		const operand = quotedTypeOperand(part.trim(), locals, loc);
		if (operand == null) return;
		elements.push(typeOperandLiteral(h, operand, loc));
	}
	keys.push("boundTypeExprs");
	values.push(createNodeAt(NodeKind.ArrayLiteral, { elements }, loc));
}

function addQuotedSignature(h: MetaHandles, keys: string[], values: Node[], paramTypes: string[], returnType: string, locals: string[], loc: SourceLocation): void {
	const elements: Node[] = [];
	let anyBound = false;
	for (const text of paramTypes) {
		const operand = quotedTypeOperand(text.trim(), locals, loc);
		anyBound = anyBound || operand != null;
		elements.push(typeOperandLiteral(h, operand, loc));
	}
	if (anyBound) {
		keys.push("boundTypeExprs");
		values.push(createNodeAt(NodeKind.ArrayLiteral, { elements }, loc));
	}
	if (returnType == "void") return;
	const predicate = predicateTextOf(returnType);
	addQuotedTypeOperand(h, keys, values, predicate != null ? predicate.target : returnType, locals, loc);
}

function typeLocalsAt(node: Node): string[] {
	const locals = _quoteTypeLocals.get(node);
	if (locals == null) throw new Error("internal: a quoted node was not visited when the quote's type scopes were collected");
	return locals;
}

function addQuotedTypeSlots(h: MetaHandles, node: Node, keys: string[], values: Node[], loc: SourceLocation): void {
	match (node.kind) {
		NodeKind.FunctionDecl => { const d = node.data as FunctionDeclData; addQuotedSignature(h, keys, values, d.fnParamTypes, d.fnReturnType, typeLocalsAt(node), loc); },
		NodeKind.ArrowFunction => { const d = node.data as ArrowFunctionData; addQuotedSignature(h, keys, values, d.arrowParamTypes, d.arrowReturnType, typeLocalsAt(node), loc); },
		NodeKind.FunctionExpr => { const d = node.data as FunctionExprData; addQuotedSignature(h, keys, values, d.funcExprParamTypes, d.funcExprReturnType, typeLocalsAt(node), loc); },
		NodeKind.MethodDecl => { const d = node.data as MethodDeclData; addQuotedSignature(h, keys, values, d.methodParamTypes, d.methodReturnType, typeLocalsAt(node), loc); },
		NodeKind.ConstructorDecl => addQuotedSignature(h, keys, values, (node.data as ConstructorDeclData).ctorParamTypes, "", typeLocalsAt(node), loc),
		NodeKind.TypeAnnotation => addQuotedTypeOperand(h, keys, values, (node.data as TypeAnnotationData).annotationType, typeLocalsAt(node), loc),
		NodeKind.PropertyDecl => addQuotedTypeOperand(h, keys, values, (node.data as PropertyDeclData).propType, typeLocalsAt(node), loc),
		NodeKind.SizeofExpr => addQuotedTypeOperand(h, keys, values, (node.data as SizeofExprData).sizeofType, typeLocalsAt(node), loc),
		NodeKind.VariableDecl => addQuotedTypeOperand(h, keys, values, (node.data as VariableDeclData).declType, typeLocalsAt(node), loc),
		NodeKind.TypeAssertion => addQuotedTypeOperand(h, keys, values, (node.data as TypeAssertionData).asType, typeLocalsAt(node), loc),
		NodeKind.SatisfiesExpr => addQuotedTypeOperand(h, keys, values, (node.data as SatisfiesExprData).satisfiesType, typeLocalsAt(node), loc),
		NodeKind.CallExpr | NodeKind.NewExpr => addQuotedTypeOperands(h, keys, values, node.typeArg, typeLocalsAt(node), loc),
		_ => {},
	};
}

// ===== nodeToASTLiteral: Node → ObjectLiteral AST =====
//
// A free identifier of a quote carries the declaration it named where the quote was written.
function quotedSymbolOf(node: Node): Symbol | null {
	if (!_quoteSpliceActive || node.kind != NodeKind.Identifier || _quoteGensym.has(node)) return null;
	const sym = _metaQuoted.get(node);
	if (sym == null || _metaScope == null) return null;
	if (sym.symbolKind != SymbolKind.Macro) ensureShaped(sym, _metaScope!);
	return sym;
}

function bindSymHostOf(declCtx: CheckerContext): Symbol | null {
	const bindSym = metaTaggedFor(declCtx.moduleGraph, declCtx, [BuiltinKind.MetaBindSym])[0];
	if (bindSym == null) return null;
	for (const sym of registeredModuleSymbols(instantiationOf(declCtx), bindSym.modulePath, declCtx.preludeCtx ?? declCtx)) {
		if (sym.name == "msMetaBindSym") return sym;
	}
	return null;
}

function bindSymCall(h: MetaHandles, hostSym: Symbol, name: string, bound: Symbol, loc: SourceLocation): Node {
	const callee = createNodeAt(NodeKind.Identifier, { name: "msMetaBindSym" }, loc);
	callee.resolvedSym = hostSym;
	callee.flags = callee.flags.incl(NodeFlag.BoundSym);
	return createNodeAt(NodeKind.TypeAssertion, {
		asExpr: createNodeAt(NodeKind.CallExpr, {
			callee: callee,
			arguments: [mkString(name, loc), mkNumber(registerBakedSym(h, bound), loc)],
		}, loc),
		asType: metaNodeType,
	}, loc);
}

// Converts a Node into an AST ObjectLiteral that, when evaluated by Raiser,
// produces a heap object matching nodeToValue's output for the same Node.
// This lets us bind macro arguments via wrapper-Program const declarations.
//
// MAINTENANCE: this is a third mirror of nodeToValue's field layout. When you
// add a field to nodeToValue, also add it here. The fields written here MUST
// match the fields readable by valueToNode/readNodeFromObject.
//
// Implementation strategy: build an ObjectLiteralData with kind, line, column,
// + the kind-specific fields. Recursive for child Node fields.
function nodeToASTLiteral(h: MetaHandles, node: Node | null, loc: SourceLocation, includeTypeAst: boolean = true): Node {
	if (node == null) return mkNull(loc);
	node = stripMacroArgWrappers(node);
	if (node == null) return mkNull(loc);

	const keys: string[] = [];
	const values: Node[] = [];
	const kindNum = node.kind as number;

	keys.push("kind");
	values.push(enumOrdinalAs(metaNodeKindType, kindNum, loc));
	keys.push("line");
	values.push(mkNumber(node.location.line, loc));
	keys.push("column");
	values.push(mkNumber(node.location.column, loc));
	if (_quoteSpliceActive && _quoteGensym.has(node)) {
		keys.push("gensym");
		values.push(mkBool(true, loc));
	}
	keys.push("endLine");
	values.push(mkNumber(node.location.endLine, loc));
	keys.push("endColumn");
	values.push(mkNumber(node.location.endColumn, loc));

	if (node.genericDefaults != null) {
		const defaults: Node[] = [];
		for (const annotation of node.genericDefaults) {
			defaults.push(annotation != null ? annotation : null as unknown as Node);
		}
		addNodeArrayField(h, keys, values, "genericDefaults", defaults, loc, includeTypeAst);
	}
	if (declaredTypeName(node) != "") addStrField(keys, values, "typeArg", node.typeArg, loc);

	// Append kind-specific fields
	addKindFields(h, node, keys, values, loc);
	if (_quoteSpliceActive) addQuotedTypeSlots(h, node, keys, values, loc);

	if (node.nodeType != null) {
		keys.push("typeHandle");
		values.push(mkNumber(registerBakedType(h, node.nodeType), loc));
		if (includeTypeAst) {
			const typeAst = mapTypeToAst(node.nodeType, loc);
			keys.push("nodeType");
			values.push(nodeToASTLiteral(h, typeAst, loc, false));
		}
	} else if (includeTypeAst && node.nodeTypeAst != null) {
		keys.push("nodeType");
		values.push(nodeToASTLiteral(h, node.nodeTypeAst, loc, false));
	}

	// Symbol introspection: surface name + kind for nodes the checker bound
	// to a Symbol. Forward-only — macros read `value.resolvedSym.name`.
	// declNode skipped to avoid Symbol↔Node cycle (V2 if codecs need decl site).
	if (node.resolvedSym != null && _bindSymHost != null) {
		keys.push("resolvedSym");
		values.push(createNodeAt(NodeKind.MemberExpr, {
			object: bindSymCall(h, _bindSymHost, node.resolvedSym.name, node.resolvedSym, loc), property: "resolvedSym", isOptional: false,
		}, loc));
	} else if (node.resolvedSym != null) {
		const symKeys: string[] = ["name", "kind"];
		const symValues: Node[] = [
			mkString(node.resolvedSym.name, loc),
			mkNumber(node.resolvedSym.symbolKind as number, loc),
		];
		keys.push("resolvedSym");
		values.push(createNodeAt(NodeKind.ObjectLiteral, {
			properties: symValues, keys: symKeys, keyLocations: [],
		}, loc));
	}
	const carried = quotedSymbolOf(node) ?? symbolCarried(node);
	if (carried != null) {
		keys.push("symHandle");
		values.push(mkNumber(registerBakedSym(h, carried), loc));
	}

	return createNodeAt(NodeKind.ObjectLiteral, {
		properties: values, keys, keyLocations: [],
	}, loc);
}

import { isNodeWireMetaField } from "../../raiser/wire";

// A kind-data field named like a wire metadata key would be misread as
// metadata by the msNodeChildCount/At bridges (hostTable.ms) — fail loud
// at serialization instead of silently hiding a child.
function guardChildFieldName(name: string): void {
	if (isNodeWireMetaField(name)) {
		unreachable;
	}
}

function addStrField(keys: string[], values: Node[], name: string, val: string, loc: SourceLocation): void {
	guardChildFieldName(name);
	keys.push(name);
	values.push(mkString(val, loc));
}

function addNumField(keys: string[], values: Node[], name: string, val: number, loc: SourceLocation): void {
	guardChildFieldName(name);
	keys.push(name);
	values.push(mkNumber(val, loc));
}

function addEnumField(keys: string[], values: Node[], name: string, enumName: string, ord: number, loc: SourceLocation): void {
	guardChildFieldName(name);
	keys.push(name);
	values.push(enumOrdinalAs(enumName, ord, loc));
}

function addBoolField(keys: string[], values: Node[], name: string, val: boolean, loc: SourceLocation): void {
	guardChildFieldName(name);
	keys.push(name);
	values.push(mkBool(val, loc));
}

function addNodeField(h: MetaHandles, keys: string[], values: Node[], name: string, val: Node | null, loc: SourceLocation, includeTypeAst: boolean = true): void {
	guardChildFieldName(name);
	keys.push(name);
	// splice(expr) inside a quote body: emit the arg expression directly
	// (Raiser evaluates at runtime) instead of converting to ObjectLiteral.
	if (_quoteSpliceActive && isSpliceCall(val)) {
		values.push((val.data as CallExprData).arguments[0]);
	} else {
		values.push(nodeToASTLiteral(h, val, loc, includeTypeAst));
	}
}

function addNodeArrayField(h: MetaHandles, keys: string[], values: Node[], name: string, arr: Node[], loc: SourceLocation, includeTypeAst: boolean = true): void {
	guardChildFieldName(name);
	const elements: Node[] = [];
	for (const child of arr) {
		elements.push(nodeToASTLiteral(h, child, loc, includeTypeAst));
	}
	keys.push(name);
	values.push(createNodeAt(NodeKind.ArrayLiteral, { elements }, loc));
}

function addStrArrayField(keys: string[], values: Node[], name: string, arr: string[], loc: SourceLocation): void {
	guardChildFieldName(name);
	const elements: Node[] = [];
	for (const s of arr) {
		elements.push(mkString(s, loc));
	}
	keys.push(name);
	values.push(createNodeAt(NodeKind.ArrayLiteral, { elements }, loc));
}

// V2 — emit Node[][] as ArrayLiteral of ArrayLiteral of Node-AST-literals.
// Macro reads `arr[i][j]` to get the j-th decorator of the i-th field.
function addNodeArrayArrayField(h: MetaHandles, keys: string[], values: Node[], name: string, arr: Node[][], loc: SourceLocation): void {
	guardChildFieldName(name);
	const outerElements: Node[] = [];
	for (const inner of arr) {
		const innerElements: Node[] = [];
		for (const child of inner) {
			innerElements.push(nodeToASTLiteral(h, child, loc));
		}
		outerElements.push(createNodeAt(NodeKind.ArrayLiteral, { elements: innerElements }, loc));
	}
	keys.push(name);
	values.push(createNodeAt(NodeKind.ArrayLiteral, { elements: outerElements }, loc));
}

// Dispatcher for kind-specific fields. Source-form serialization for the
// macro arg-passing path — converts Node data into ObjectLiteral source code
// inlined into the wrapper Program. (Distinct from the heap-based serialization
// in bridge.ms `nodeToValue`; both must cover the same NodeKinds but produce
// different output shapes. Update BOTH when adding new NodeKinds, or macros
// will see undefined fields.)
//
// Full parity with bridge.ms nodeToValue: every NodeKind with data fields is
// covered (src/test/native/programs/macroNodeFields.ms locks this at runtime).
// Kinds reaching the fall-through have no fields, or are stripped earlier.
function addKindFields(h: MetaHandles, node: Node, keys: string[], values: Node[], loc: SourceLocation): void {
	const k = node.kind;
	if (k == NodeKind.NumberLiteral) {
		const d = node.data as NumberLiteralData;
		addNumField(keys, values, "value", d.value, loc);
		return;
	}
	if (k == NodeKind.StringLiteral) {
		const d = node.data as StringLiteralData;
		addStrField(keys, values, "value", d.value, loc);
		return;
	}
	if (k == NodeKind.BooleanLiteral) {
		const d = node.data as BooleanLiteralData;
		addBoolField(keys, values, "boolValue", d.boolValue, loc);
		return;
	}
	if (k == NodeKind.NullLiteral) {
		return;
	}
	if (k == NodeKind.Identifier) {
		const d = node.data as IdentifierData;
		addStrField(keys, values, "name", d.name, loc);
		return;
	}
	if (k == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		addStrField(keys, values, "operator", d.operator, loc);
		addNodeField(h, keys, values, "left", d.left, loc);
		addNodeField(h, keys, values, "right", d.right, loc);
		return;
	}
	if (k == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		addNodeField(h, keys, values, "callee", d.callee, loc);
		addNodeArrayField(h, keys, values, "arguments", d.arguments, loc);
		addStrField(keys, values, "typeArg", node.typeArg, loc);
		return;
	}
	if (k == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		addNodeField(h, keys, values, "object", d.object, loc);
		addStrField(keys, values, "property", d.property, loc);
		addBoolField(keys, values, "isOptional", d.isOptional, loc);
		return;
	}
	if (k == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		addNodeField(h, keys, values, "array", d.array, loc);
		addNodeField(h, keys, values, "index", d.index, loc);
		return;
	}
	if (k == NodeKind.ObjectLiteral) {
		const d = node.data as ObjectLiteralData;
		addNodeArrayField(h, keys, values, "properties", d.properties, loc);
		addStrArrayField(keys, values, "keys", d.keys, loc);
		return;
	}
	if (k == NodeKind.ArrayLiteral) {
		const d = node.data as ArrayLiteralData;
		addNodeArrayField(h, keys, values, "elements", d.elements, loc);
		return;
	}
	if (k == NodeKind.BlockStmt) {
		const d = node.data as BlockStmtData;
		addNodeArrayField(h, keys, values, "statements", d.statements, loc);
		return;
	}
	if (k == NodeKind.ExprStmt) {
		const d = node.data as ExprStmtData;
		addNodeField(h, keys, values, "expr", d.expr, loc);
		return;
	}
	if (k == NodeKind.ReturnStmt) {
		const d = node.data as ReturnStmtData;
		addNodeField(h, keys, values, "argument", d.argument, loc);
		return;
	}
	if (k == NodeKind.VariableDecl) {
		const d = node.data as VariableDeclData;
		addStrField(keys, values, "declName", d.declName, loc);
		addStrField(keys, values, "declType", d.declType, loc);
		addNodeField(h, keys, values, "initializer", d.initializer, loc);
		addEnumField(keys, values, "declKind", metaDeclKindType, d.declKind as number, loc);
		return;
	}
	if (k == NodeKind.UnaryExpr) {
		const d = node.data as UnaryExprData;
		addStrField(keys, values, "unaryOp", d.unaryOp, loc);
		addNodeField(h, keys, values, "operand", d.operand, loc);
		return;
	}
	if (k == NodeKind.ConditionalExpr) {
		const d = node.data as ConditionalExprData;
		addNodeField(h, keys, values, "ternaryCondition", d.ternaryCondition, loc);
		addNodeField(h, keys, values, "ternaryConsequent", d.ternaryConsequent, loc);
		addNodeField(h, keys, values, "ternaryAlternate", d.ternaryAlternate, loc);
		return;
	}
	if (k == NodeKind.IfStmt) {
		const d = node.data as IfStmtData;
		addNodeField(h, keys, values, "condition", d.condition, loc);
		addNodeField(h, keys, values, "consequent", d.consequent, loc);
		addNodeField(h, keys, values, "alternate", d.alternate, loc);
		return;
	}
	if (k == NodeKind.WhileStmt) {
		const d = node.data as WhileStmtData;
		addNodeField(h, keys, values, "whileCondition", d.whileCondition, loc);
		addNodeField(h, keys, values, "whileBody", d.whileBody, loc);
		return;
	}
	if (k == NodeKind.FunctionDecl) {
		const d = node.data as FunctionDeclData;
		addStrField(keys, values, "fnName", d.fnName, loc);
		addStrArrayField(keys, values, "params", d.params, loc);
		addStrArrayField(keys, values, "fnParamTypes", d.fnParamTypes, loc);
		addNodeField(h, keys, values, "fnBody", d.fnBody, loc);
		addStrField(keys, values, "fnFlags", d.fnFlags, loc);
		addStrField(keys, values, "fnReturnType", d.fnReturnType, loc);
		addNodeArrayField(h, keys, values, "fnDefaults", d.fnDefaults, loc);
		return;
	}
	if (k == NodeKind.ArrowFunction) {
		const d = node.data as ArrowFunctionData;
		addStrArrayField(keys, values, "arrowParams", d.arrowParams, loc);
		addStrArrayField(keys, values, "arrowParamTypes", d.arrowParamTypes, loc);
		addNodeField(h, keys, values, "arrowBody", d.arrowBody, loc);
		addStrField(keys, values, "arrowFlags", d.arrowFlags, loc);
		addStrField(keys, values, "arrowReturnType", d.arrowReturnType, loc);
		return;
	}

	// Type AST kinds — synthesized by mapTypeToAst when nodeType is emitted.
	// Macros walk these to introspect types (typExprFieldNames, typExprBase, etc.).
	if (k == NodeKind.TypeObject) {
		const d = node.data as TypeObjectData;
		addStrArrayField(keys, values, "typExprFieldNames", d.typExprFieldNames, loc);
		addNodeArrayField(h, keys, values, "typExprFieldTypes", d.typExprFieldTypes, loc, false);
		if (d.typExprIndexKey != null) addNodeField(h, keys, values, "typExprIndexKey", d.typExprIndexKey, loc, false);
		if (d.typExprIndexValue != null) addNodeField(h, keys, values, "typExprIndexValue", d.typExprIndexValue, loc, false);
		addNodeArrayArrayField(h, keys, values, "typExprFieldDecorators", d.typExprFieldDecorators, loc);
		addStrField(keys, values, "typExprTypeName", d.typExprTypeName, loc);
		addStrArrayField(keys, values, "typExprOptionalFields", d.typExprOptionalFields, loc);
		return;
	}
	if (k == NodeKind.TypeArray) {
		const d = node.data as TypeArrayData;
		addNodeField(h, keys, values, "typExprElement", d.typExprElement, loc, false);
		addNumField(keys, values, "typExprSize", d.typExprSize, loc);
		return;
	}
	if (k == NodeKind.TypeUnion) {
		const d = node.data as TypeUnionData;
		addNodeArrayField(h, keys, values, "typExprMembers", d.typExprMembers, loc, false);
		// V3 disc metadata — bridge populates for match-type DUs; empty for TS-style.
		addStrField(keys, values, "discFieldName", d.discFieldName, loc);
		addStrArrayField(keys, values, "variantKeys", d.variantKeys, loc);
		addStrField(keys, values, "discKind", d.discKind, loc);
		return;
	}
	if (k == NodeKind.TypeIntersection) {
		const d = node.data as TypeIntersectionData;
		addNodeArrayField(h, keys, values, "typExprMembers", d.typExprMembers, loc, false);
		return;
	}
	if (k == NodeKind.TypeGeneric) {
		const d = node.data as TypeGenericData;
		addNodeField(h, keys, values, "typExprBase", d.typExprBase, loc, false);
		addNodeArrayField(h, keys, values, "typExprArgs", d.typExprArgs, loc, false);
		return;
	}
	if (k == NodeKind.TypeFunction) {
		const d = node.data as TypeFunctionData;
		addNodeArrayField(h, keys, values, "typExprParams", d.typExprParams, loc, false);
		addNodeField(h, keys, values, "typExprReturn", d.typExprReturn, loc, false);
		addStrArrayField(keys, values, "typExprParamNames", d.typExprParamNames, loc);
		return;
	}
	// JSX (compile-time only — emitted by quote {<...>} bodies)
	if (k == NodeKind.JSXElement) {
		const d = node.data as JSXElementData;
		addStrField(keys, values, "jsxTag", d.jsxTag, loc);
		addNodeArrayField(h, keys, values, "jsxAttrs", d.jsxAttrs, loc);
		addNodeArrayField(h, keys, values, "jsxChildren", d.jsxChildren, loc);
		addBoolField(keys, values, "jsxSelfClosing", d.jsxSelfClosing, loc);
		return;
	}
	if (k == NodeKind.JSXFragment) {
		const d = node.data as JSXFragmentData;
		addNodeArrayField(h, keys, values, "jsxFragChildren", d.jsxFragChildren, loc);
		return;
	}
	if (k == NodeKind.JSXText) {
		const d = node.data as JSXTextData;
		addStrField(keys, values, "jsxText", d.jsxText, loc);
		return;
	}
	if (k == NodeKind.JSXExpressionContainer) {
		const d = node.data as JSXExpressionContainerData;
		addNodeField(h, keys, values, "jsxExpr", d.jsxExpr, loc);
		return;
	}
	if (k == NodeKind.JSXAttribute) {
		const d = node.data as JSXAttributeData;
		addStrField(keys, values, "jsxAttrName", d.jsxAttrName, loc);
		addNodeField(h, keys, values, "jsxAttrValue", d.jsxAttrValue, loc);
		return;
	}
	if (k == NodeKind.JSXSpreadAttribute) {
		const d = node.data as JSXSpreadAttributeData;
		addNodeField(h, keys, values, "jsxSpreadArg", d.jsxSpreadArg, loc);
		return;
	}
	if (k == NodeKind.ComputedProperty) {
		const d = node.data as ComputedPropertyData;
		addNodeField(h, keys, values, "computedKey", d.computedKey, loc);
		addNodeField(h, keys, values, "computedValue", d.computedValue, loc);
		return;
	}

	if (k == NodeKind.BigIntLiteral) {
		const d = node.data as BigIntLiteralData;
		addStrField(keys, values, "bigintValue", d.bigintValue, loc);
		return;
	}
	if (k == NodeKind.RegexLiteral) {
		const d = node.data as RegexLiteralData;
		addStrField(keys, values, "regexPattern", d.regexPattern, loc);
		return;
	}
	if (k == NodeKind.UpdateExpr) {
		const d = node.data as UpdateExprData;
		addStrField(keys, values, "updateOp", d.updateOp, loc);
		addNodeField(h, keys, values, "updateArg", d.updateArg, loc);
		addBoolField(keys, values, "isPrefix", d.isPrefix, loc);
		return;
	}
	if (k == NodeKind.TypeAssertion) {
		const d = node.data as TypeAssertionData;
		addNodeField(h, keys, values, "asExpr", d.asExpr, loc);
		addStrField(keys, values, "asType", d.asType, loc);
		return;
	}
	if (k == NodeKind.SatisfiesExpr) {
		const d = node.data as SatisfiesExprData;
		addNodeField(h, keys, values, "satisfiesExpr", d.satisfiesExpr, loc);
		addStrField(keys, values, "satisfiesType", d.satisfiesType, loc);
		return;
	}
	if (k == NodeKind.SpreadExpr) {
		const d = node.data as SpreadExprData;
		addNodeField(h, keys, values, "spreadArg", d.spreadArg, loc);
		return;
	}
	if (k == NodeKind.NewExpr) {
		const d = node.data as NewExprData;
		addNodeField(h, keys, values, "newCallee", d.newCallee, loc);
		addNodeArrayField(h, keys, values, "newArguments", d.newArguments, loc);
		addStrField(keys, values, "typeArg", node.typeArg, loc);
		return;
	}
	if (k == NodeKind.TryExpr) {
		const d = node.data as TryExprData;
		addNodeField(h, keys, values, "tryArg", d.tryArg, loc);
		addBoolField(keys, values, "hasCatch", d.hasCatch, loc);
		if (d.hasCatch) { addNodeField(h, keys, values, "catchVal", d.catchVal, loc); }
		return;
	}
	if (k == NodeKind.MatchExpr) {
		const d = node.data as MatchExprData;
		addNodeField(h, keys, values, "matchDisc", d.matchDisc, loc);
		addNodeArrayField(h, keys, values, "matchCases", d.matchCases, loc);
		return;
	}
	if (k == NodeKind.MatchCase) {
		const d = node.data as MatchCaseData;
		addNodeArrayField(h, keys, values, "casePatterns", d.casePatterns, loc);
		addNodeField(h, keys, values, "caseGuard", d.caseGuard, loc);
		addNodeField(h, keys, values, "caseBody", d.caseBody, loc);
		return;
	}
	if (k == NodeKind.AwaitExpr) {
		const d = node.data as AwaitExprData;
		addNodeField(h, keys, values, "awaitArg", d.awaitArg, loc);
		return;
	}
	if (k == NodeKind.YieldExpr) {
		const d = node.data as YieldExprData;
		addNodeField(h, keys, values, "yieldArg", d.yieldArg, loc);
		addBoolField(keys, values, "isDelegate", d.isDelegate, loc);
		return;
	}
	if (k == NodeKind.MoveExpr) {
		const d = node.data as MoveExprData;
		addNodeField(h, keys, values, "moveArg", d.moveArg, loc);
		return;
	}
	if (k == NodeKind.OutExpr) {
		const d = node.data as OutExprData;
		addNodeField(h, keys, values, "outArg", d.outArg, loc);
		return;
	}
	if (k == NodeKind.SizeofExpr) {
		const d = node.data as SizeofExprData;
		addStrField(keys, values, "sizeofType", d.sizeofType, loc);
		return;
	}
	if (k == NodeKind.QuoteExpr) {
		const d = node.data as QuoteExprData;
		addNodeField(h, keys, values, "quoteBody", d.quoteBody, loc);
		return;
	}
	if (k == NodeKind.ComptimeBlock) {
		const d = node.data as ComptimeBlockData;
		addNodeField(h, keys, values, "comptimeBody", d.comptimeBody, loc);
		return;
	}
	if (k == NodeKind.TypeAnnotation) {
		const d = node.data as TypeAnnotationData;
		addStrField(keys, values, "annotationType", d.annotationType, loc);
		return;
	}
	if (k == NodeKind.FunctionExpr) {
		const d = node.data as FunctionExprData;
		addStrArrayField(keys, values, "funcExprParams", d.funcExprParams, loc);
		addStrArrayField(keys, values, "funcExprParamTypes", d.funcExprParamTypes, loc);
		addNodeField(h, keys, values, "funcExprBody", d.funcExprBody, loc);
		addStrField(keys, values, "funcExprFlags", d.funcExprFlags, loc);
		addStrField(keys, values, "funcExprReturnType", d.funcExprReturnType, loc);
		return;
	}
	if (k == NodeKind.ArrayPattern) {
		const d = node.data as ArrayPatternData;
		addNodeArrayField(h, keys, values, "patternElements", d.patternElements, loc);
		addBoolField(keys, values, "hasRestElement", d.hasRestElement, loc);
		return;
	}
	if (k == NodeKind.ObjectPattern) {
		const d = node.data as ObjectPatternData;
		addNodeArrayField(h, keys, values, "patternProps", d.patternProps, loc);
		addBoolField(keys, values, "hasRestProp", d.hasRestProp, loc);
		return;
	}
	if (k == NodeKind.ObjectPatternProp) {
		const d = node.data as ObjectPatternPropData;
		addStrField(keys, values, "propKey", d.propKey, loc);
		addNodeField(h, keys, values, "propAlias", d.propAlias, loc);
		return;
	}
	if (k == NodeKind.DestructuringDecl) {
		const d = node.data as DestructuringDeclData;
		addNodeField(h, keys, values, "destrPattern", d.destrPattern, loc);
		addNodeField(h, keys, values, "destrInit", d.destrInit, loc);
		addBoolField(keys, values, "destrIsConst", d.destrIsConst, loc);
		addStrField(keys, values, "destrType", d.destrType, loc);
		return;
	}
	if (k == NodeKind.ThrowStmt) {
		const d = node.data as ThrowStmtData;
		addNodeField(h, keys, values, "throwArg", d.throwArg, loc);
		return;
	}
	if (k == NodeKind.DeferStmt) {
		const d = node.data as DeferStmtData;
		addNodeField(h, keys, values, "deferExpr", d.deferExpr, loc);
		return;
	}
	if (k == NodeKind.DoWhileStmt) {
		const d = node.data as DoWhileStmtData;
		addNodeField(h, keys, values, "doBody", d.doBody, loc);
		addNodeField(h, keys, values, "doCondition", d.doCondition, loc);
		return;
	}
	if (k == NodeKind.ForStmt) {
		const d = node.data as ForStmtData;
		addNodeField(h, keys, values, "forInit", d.forInit, loc);
		addNodeField(h, keys, values, "forCondition", d.forCondition, loc);
		addNodeField(h, keys, values, "forUpdate", d.forUpdate, loc);
		addNodeField(h, keys, values, "forBody", d.forBody, loc);
		return;
	}
	if (k == NodeKind.ForOfStmt) {
		const d = node.data as ForOfStmtData;
		addStrField(keys, values, "forOfBinding", d.forOfBinding, loc);
		addBoolField(keys, values, "forOfIsConst", d.forOfIsConst, loc);
		addBoolField(keys, values, "forOfAwait", d.forOfAwait, loc);
		addNodeField(h, keys, values, "forOfIterable", d.forOfIterable, loc);
		addNodeField(h, keys, values, "forOfBody", d.forOfBody, loc);
		return;
	}
	if (k == NodeKind.ForInStmt) {
		const d = node.data as ForInStmtData;
		addStrField(keys, values, "forInBinding", d.forInBinding, loc);
		addBoolField(keys, values, "forInIsConst", d.forInIsConst, loc);
		addNodeField(h, keys, values, "forInObject", d.forInObject, loc);
		addNodeField(h, keys, values, "forInBody", d.forInBody, loc);
		return;
	}
	if (k == NodeKind.BreakStmt) {
		const d = node.data as BreakStmtData;
		addStrField(keys, values, "breakLabel", d.breakLabel, loc);
		return;
	}
	if (k == NodeKind.ContinueStmt) {
		const d = node.data as ContinueStmtData;
		addStrField(keys, values, "continueLabel", d.continueLabel, loc);
		return;
	}
	if (k == NodeKind.UnreachableStmt) {
		const d = node.data as UnreachableStmtData;
		addStrField(keys, values, "unreachableMsg", d.unreachableMsg, loc);
		return;
	}
	if (k == NodeKind.SwitchStmt) {
		const d = node.data as SwitchStmtData;
		addNodeField(h, keys, values, "switchDisc", d.switchDisc, loc);
		addNodeArrayField(h, keys, values, "switchCases", d.switchCases, loc);
		return;
	}
	if (k == NodeKind.SwitchCase) {
		const d = node.data as SwitchCaseData;
		addNodeArrayField(h, keys, values, "caseTests", d.caseTests, loc);
		addNodeArrayField(h, keys, values, "caseStmts", d.caseStmts, loc);
		addBoolField(keys, values, "isDefault", d.isDefault, loc);
		return;
	}
	if (k == NodeKind.MatchStmt) {
		const d = node.data as MatchStmtData;
		addNodeField(h, keys, values, "matchStmtDisc", d.matchStmtDisc, loc);
		addNodeArrayField(h, keys, values, "matchStmtCases", d.matchStmtCases, loc);
		return;
	}
	if (k == NodeKind.TryCatchStmt) {
		const d = node.data as TryCatchStmtData;
		addNodeField(h, keys, values, "tryBody", d.tryBody, loc);
		addStrField(keys, values, "catchName", d.catchName, loc);
		addNodeField(h, keys, values, "catchBody", d.catchBody, loc);
		addNodeField(h, keys, values, "finallyBody", d.finallyBody, loc);
		return;
	}
	if (k == NodeKind.ImportDecl) {
		const d = node.data as ImportDeclData;
		addStrArrayField(keys, values, "importNames", d.importNames, loc);
		addStrArrayField(keys, values, "importAliases", d.importAliases, loc);
		addStrField(keys, values, "importSource", d.importSource, loc);
		addStrArrayField(keys, values, "importTypeNames", d.importTypeNames, loc);
		return;
	}
	if (k == NodeKind.ExportDecl) {
		const d = node.data as ExportDeclData;
		addNodeField(h, keys, values, "exportedDecl", d.exportedDecl, loc);
		return;
	}
	if (k == NodeKind.TypeAliasDecl) {
		const d = node.data as TypeAliasDeclData;
		addStrField(keys, values, "aliasName", d.aliasName, loc);
		addStrField(keys, values, "aliasType", d.aliasType, loc);
		addBoolField(keys, values, "aliasIsDistinct", d.aliasIsDistinct, loc);
		addStrField(keys, values, "aliasGenericParams", d.aliasGenericParams, loc);
		return;
	}
	if (k == NodeKind.EnumDecl) {
		const d = node.data as EnumDeclData;
		addStrField(keys, values, "enumName", d.enumName, loc);
		addStrArrayField(keys, values, "enumMembers", d.enumMembers, loc);
		return;
	}
	if (k == NodeKind.InterfaceDecl || k == NodeKind.StructDecl) {
		const d = node.data as InterfaceDeclData;
		addStrField(keys, values, "interfaceName", d.interfaceName, loc);
		addStrArrayField(keys, values, "interfaceFields", d.interfaceFields, loc);
		addStrArrayField(keys, values, "interfaceFieldTypes", d.interfaceFieldTypes, loc);
		addNodeArrayArrayField(h, keys, values, "interfaceFieldDecorators", d.interfaceFieldDecorators, loc);
		addStrArrayField(keys, values, "interfaceOptionalFields", d.interfaceOptionalFields, loc);
		addStrField(keys, values, "nativeName", d.nativeName, loc);
		return;
	}
	if (k == NodeKind.ClassDecl) {
		const d = node.data as ClassDeclData;
		addStrField(keys, values, "className", d.className, loc);
		addStrField(keys, values, "classExtends", d.classExtends, loc);
		addNodeArrayField(h, keys, values, "classBody", d.classBody, loc);
		return;
	}
	if (k == NodeKind.ActorDecl) {
		const d = node.data as ActorDeclData;
		addStrField(keys, values, "actorName", d.actorName, loc);
		addNodeArrayField(h, keys, values, "actorBody", d.actorBody, loc);
		return;
	}
	if (k == NodeKind.PropertyDecl) {
		const d = node.data as PropertyDeclData;
		addStrField(keys, values, "propName", d.propName, loc);
		addStrField(keys, values, "propType", d.propType, loc);
		addBoolField(keys, values, "propIsStatic", d.propIsStatic, loc);
		addBoolField(keys, values, "propIsReadonly", d.propIsReadonly, loc);
		addStrField(keys, values, "propVisibility", d.propVisibility, loc);
		addNodeField(h, keys, values, "propInitializer", d.propInitializer, loc);
		return;
	}
	if (k == NodeKind.MethodDecl) {
		const d = node.data as MethodDeclData;
		addStrField(keys, values, "methodName", d.methodName, loc);
		addStrArrayField(keys, values, "methodParams", d.methodParams, loc);
		addStrArrayField(keys, values, "methodParamTypes", d.methodParamTypes, loc);
		addNodeField(h, keys, values, "methodBody", d.methodBody, loc);
		addBoolField(keys, values, "methodIsStatic", d.methodIsStatic, loc);
		addStrField(keys, values, "methodFlags", d.methodFlags, loc);
		addStrField(keys, values, "methodReturnType", d.methodReturnType, loc);
		return;
	}
	if (k == NodeKind.ConstructorDecl) {
		const d = node.data as ConstructorDeclData;
		addStrArrayField(keys, values, "ctorParams", d.ctorParams, loc);
		addStrArrayField(keys, values, "ctorParamTypes", d.ctorParamTypes, loc);
		addNodeField(h, keys, values, "ctorBody", d.ctorBody, loc);
		return;
	}
	if (k == NodeKind.ExternDecl) {
		const d = node.data as ExternDeclData;
		addEnumField(keys, values, "externKind", metaExternKindType, d.externKind as number, loc);
		addStrField(keys, values, "externName", d.externName, loc);
		addStrField(keys, values, "nativeName", d.nativeName, loc);
		addStrField(keys, values, "externType", d.externType, loc);
		return;
	}
	if (k == NodeKind.MacroDecl) {
		const d = node.data as MacroDeclData;
		addStrField(keys, values, "macroDeclName", d.macroDeclName, loc);
		addStrArrayField(keys, values, "macroDeclParams", d.macroDeclParams, loc);
		addStrArrayField(keys, values, "macroDeclParamTypes", d.macroDeclParamTypes, loc);
		addStrField(keys, values, "macroDeclTypeParams", d.macroDeclTypeParams, loc);
		addStrField(keys, values, "macroDeclReturnType", d.macroDeclReturnType, loc);
		addNodeField(h, keys, values, "macroDeclBody", d.macroDeclBody, loc);
		return;
	}
	if (k == NodeKind.DecoratedDecl) {
		const d = node.data as DecoratedDeclData;
		addNodeArrayField(h, keys, values, "decorators", d.decorators, loc);
		addNodeField(h, keys, values, "decoratedNode", d.decoratedNode, loc);
		return;
	}
	if (k == NodeKind.MacroInvocation) {
		const d = node.data as MacroInvocationData;
		addStrField(keys, values, "macroName", d.macroName, loc);
		addNodeArrayField(h, keys, values, "macroArgs", d.macroArgs, loc);
		addBoolField(keys, values, "macroHasParens", d.macroHasParens, loc);
		return;
	}
	if (k == NodeKind.TestDecl) {
		const d = node.data as TestDeclData;
		addStrField(keys, values, "testName", d.testName, loc);
		addNodeField(h, keys, values, "testBody", d.testBody, loc);
		return;
	}
	if (k == NodeKind.AssertStmt) {
		const d = node.data as AssertStmtData;
		addNodeField(h, keys, values, "assertExpr", d.assertExpr, loc);
		addStrField(keys, values, "assertSource", d.assertSource, loc);
		addStrField(keys, values, "assertMessage", d.assertMessage, loc);
		addNodeField(h, keys, values, "assertMessageExpr", d.assertMessageExpr, loc);
		return;
	}
	if (k == NodeKind.Program) {
		const d = node.data as ProgramData;
		addNodeArrayField(h, keys, values, "programStmts", d.programStmts, loc);
		return;
	}
	if (k == NodeKind.SpliceMany) {
		const d = node.data as SpliceManyData;
		addNodeArrayField(h, keys, values, "spliceNodes", d.spliceNodes, loc);
		return;
	}

	// Every NodeKind is handled above or stripped before reaching here (Hidden*
	// wrappers, see nodeToASTLiteral L141-153) — full parity with bridge.ms nodeToValue.
	// A NodeKind reaching this point means addKindFields wasn't updated for a newly
	// added kind: fail loud. A silent fall-through would serialize kind/line/column
	// only, so a macro reading the missing field aborts cryptically downstream
	// ("array handle out of bounds") instead of pointing here.
	unreachable;
}

// ===== hasUserMacroInvocation: quick predicate =====

function hasAnyMacro(nodes: Node[], ctx: CheckerContext): boolean {
	for (const n of nodes) {
		if (hasUserMacroInvocation(n, ctx)) return true;
	}
	return false;
}

function hasUserMacroInvocation(node: Node | null, ctx: CheckerContext): boolean {
	if (node == null) return false;
	const k = node.kind;

	if (k == NodeKind.MacroInvocation) {
		return invokedMacroSym(ctx, node) != null;
	}

	// Statements
	if (k == NodeKind.VariableDecl) {
		return hasUserMacroInvocation((node.data as VariableDeclData).initializer, ctx);
	}
	if (k == NodeKind.ExprStmt) {
		return hasUserMacroInvocation((node.data as ExprStmtData).expr, ctx);
	}
	if (k == NodeKind.ReturnStmt) {
		return hasUserMacroInvocation((node.data as ReturnStmtData).argument, ctx);
	}
	if (k == NodeKind.ThrowStmt) {
		return hasUserMacroInvocation((node.data as ThrowStmtData).throwArg, ctx);
	}
	if (k == NodeKind.DeferStmt) {
		return hasUserMacroInvocation((node.data as DeferStmtData).deferExpr, ctx);
	}
	if (k == NodeKind.BlockStmt) {
		return hasAnyMacro((node.data as BlockStmtData).statements, ctx);
	}
	if (k == NodeKind.IfStmt) {
		const d = node.data as IfStmtData;
		return hasUserMacroInvocation(d.condition, ctx)
			|| hasUserMacroInvocation(d.consequent, ctx)
			|| hasUserMacroInvocation(d.alternate, ctx);
	}
	if (k == NodeKind.WhileStmt) {
		const d = node.data as WhileStmtData;
		return hasUserMacroInvocation(d.whileCondition, ctx)
			|| hasUserMacroInvocation(d.whileBody, ctx);
	}
	if (k == NodeKind.DoWhileStmt) {
		const d = node.data as DoWhileStmtData;
		return hasUserMacroInvocation(d.doBody, ctx)
			|| hasUserMacroInvocation(d.doCondition, ctx);
	}
	if (k == NodeKind.ForStmt) {
		const d = node.data as ForStmtData;
		return hasUserMacroInvocation(d.forInit, ctx)
			|| hasUserMacroInvocation(d.forCondition, ctx)
			|| hasUserMacroInvocation(d.forUpdate, ctx)
			|| hasUserMacroInvocation(d.forBody, ctx);
	}
	if (k == NodeKind.ForOfStmt) {
		const d = node.data as ForOfStmtData;
		return hasUserMacroInvocation(d.forOfIterable, ctx)
			|| hasUserMacroInvocation(d.forOfBody, ctx);
	}
	if (k == NodeKind.ForInStmt) {
		const d = node.data as ForInStmtData;
		return hasUserMacroInvocation(d.forInObject, ctx)
			|| hasUserMacroInvocation(d.forInBody, ctx);
	}
	if (k == NodeKind.SwitchStmt) {
		const d = node.data as SwitchStmtData;
		return hasUserMacroInvocation(d.switchDisc, ctx)
			|| hasAnyMacro(d.switchCases, ctx);
	}
	if (k == NodeKind.SwitchCase) {
		const d = node.data as SwitchCaseData;
		return hasAnyMacro(d.caseTests, ctx) || hasAnyMacro(d.caseStmts, ctx);
	}
	if (k == NodeKind.MatchStmt) {
		const d = node.data as MatchStmtData;
		return hasUserMacroInvocation(d.matchStmtDisc, ctx)
			|| hasAnyMacro(d.matchStmtCases, ctx);
	}
	if (k == NodeKind.MatchCase) {
		const d = node.data as MatchCaseData;
		return hasAnyMacro(d.casePatterns, ctx)
			|| hasUserMacroInvocation(d.caseGuard, ctx)
			|| hasUserMacroInvocation(d.caseBody, ctx);
	}
	if (k == NodeKind.TryCatchStmt) {
		const d = node.data as TryCatchStmtData;
		return hasUserMacroInvocation(d.tryBody, ctx)
			|| hasUserMacroInvocation(d.catchBody, ctx)
			|| hasUserMacroInvocation(d.finallyBody, ctx);
	}

	// Expressions
	if (k == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		return hasUserMacroInvocation(d.left, ctx) || hasUserMacroInvocation(d.right, ctx);
	}
	if (k == NodeKind.UnaryExpr) {
		return hasUserMacroInvocation((node.data as UnaryExprData).operand, ctx);
	}
	if (k == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		return hasUserMacroInvocation(d.callee, ctx) || hasAnyMacro(d.arguments, ctx);
	}
	if (k == NodeKind.MemberExpr) {
		return hasUserMacroInvocation((node.data as MemberExprData).object, ctx);
	}
	if (k == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		return hasUserMacroInvocation(d.array, ctx) || hasUserMacroInvocation(d.index, ctx);
	}
	if (k == NodeKind.ConditionalExpr) {
		const d = node.data as ConditionalExprData;
		return hasUserMacroInvocation(d.ternaryCondition, ctx)
			|| hasUserMacroInvocation(d.ternaryConsequent, ctx)
			|| hasUserMacroInvocation(d.ternaryAlternate, ctx);
	}
	if (k == NodeKind.ObjectLiteral) {
		return hasAnyMacro((node.data as ObjectLiteralData).properties, ctx);
	}
	if (k == NodeKind.ArrayLiteral) {
		return hasAnyMacro((node.data as ArrayLiteralData).elements, ctx);
	}
	if (k == NodeKind.ArrowFunction) {
		return hasUserMacroInvocation((node.data as ArrowFunctionData).arrowBody, ctx);
	}
	if (k == NodeKind.FunctionExpr) {
		return hasUserMacroInvocation((node.data as FunctionExprData).funcExprBody, ctx);
	}

	// Declarations
	if (k == NodeKind.FunctionDecl) {
		return hasUserMacroInvocation((node.data as FunctionDeclData).fnBody, ctx);
	}
	if (k == NodeKind.ExportDecl) {
		return hasUserMacroInvocation((node.data as ExportDeclData).exportedDecl, ctx);
	}
	if (k == NodeKind.ClassDecl) {
		return hasAnyMacro((node.data as ClassDeclData).classBody, ctx);
	}
	if (k == NodeKind.MethodDecl) {
		return hasUserMacroInvocation((node.data as MethodDeclData).methodBody, ctx);
	}
	if (k == NodeKind.ConstructorDecl) {
		return hasUserMacroInvocation((node.data as ConstructorDeclData).ctorBody, ctx);
	}
	if (k == NodeKind.PropertyDecl) {
		return hasUserMacroInvocation((node.data as PropertyDeclData).propInitializer, ctx);
	}
	if (k == NodeKind.DecoratedDecl) {
		const d = node.data as DecoratedDeclData;
		return hasAnyMacro(d.decorators, ctx) || hasUserMacroInvocation(d.decoratedNode, ctx);
	}
	if (k == NodeKind.Program) {
		return hasAnyMacro((node.data as ProgramData).programStmts, ctx);
	}

	return false;
}

// ===== Phase D: Macro-author sugar — preprocessMacroBody =====

function enumOrdinalAs(enumName: string, ord: number, loc: SourceLocation): Node {
	return createNode(NodeKind.TypeAssertion, { asExpr: mkNumber(ord, loc), asType: enumName }, synthToken(loc));
}

// Rewrite a `createNodeAt(K, D, L)` call into the equivalent ObjectLiteral.
// The result has fields: kind, line, column, + (D's keys/properties spread in).
// L can be either a Node (e.g., `x`) or `x.location` — we strip `.location` if present.
// Returns the new ObjectLiteral if matched, or the original node otherwise.
//
// Limitation: D must be an ObjectLiteral at the call site. A variable like
// `createNodeAt(K, dataVar, L)` can't be statically merged — left as-is.
function peelHiddenConv(n: Node): Node {
	let cur = n;
	while (cur != null) {
		if (cur.kind == NodeKind.HiddenStdConv || cur.kind == NodeKind.HiddenSubConv) {
			cur = (cur.data as HiddenStdConvData).convExpr;
			continue;
		}
		if (cur.kind == NodeKind.HiddenDeref) {
			cur = (cur.data as HiddenDerefData).expr;
			continue;
		}
		break;
	}
	return cur;
}

function tryRewriteCreateNodeAt(node: Node): Node {
	if (node == null || node.kind != NodeKind.CallExpr) return node;
	const c = node.data as CallExprData;
	if (c.callee == null) return node;
	const intrinsic = metaKind(c.callee);
	if (intrinsic != BuiltinKind.MetaCreateNodeAt && intrinsic != BuiltinKind.MetaCreateNode) return node;
	if (c.arguments.length != 3) return node;

	const kindArg = peelHiddenConv(c.arguments[0]);
	const dataArg = peelHiddenConv(c.arguments[1]);
	const locArg = peelHiddenConv(c.arguments[2]);

	// D must be an ObjectLiteral for v1 — otherwise we can't statically merge
	if (dataArg.kind != NodeKind.ObjectLiteral) return node;

	// Strip x.location → x (the serialized Node has flat line/column, no nested .location)
	let locSource = locArg;
	if (locArg.kind == NodeKind.MemberExpr) {
		const m = locArg.data as MemberExprData;
		if (m.property == "location") {
			locSource = m.object;
		}
	}

	// Build the new ObjectLiteral: { kind: K, line: locSource.line, column: locSource.column, ...D }
	const dataLit = dataArg.data as ObjectLiteralData;
	const newKeys: string[] = [];
	const newProps: Node[] = [];
	newKeys.push("kind");
	newProps.push(kindArg);
	newKeys.push("line");
	newProps.push(mkMemberOfOwnCopy(locSource, "line", node.location));
	newKeys.push("column");
	newProps.push(mkMemberOfOwnCopy(locSource, "column", node.location));
	for (const k of dataLit.keys) newKeys.push(k);
	for (const p of dataLit.properties) newProps.push(p);

	return createNodeAt(NodeKind.ObjectLiteral, {
		properties: newProps, keys: newKeys, keyLocations: [],
	}, node.location);
}

// Builds a MemberExpr: `obj.prop`
function mkMember(obj: Node, prop: string, loc: SourceLocation): Node {
	return createNodeAt(NodeKind.MemberExpr, { object: obj, property: prop, isOptional: false }, loc);
}

function mkMemberOfOwnCopy(obj: Node, prop: string, loc: SourceLocation): Node {
	return mkMember(cloneNodeKeepSem(obj), prop, loc);
}

// `console` as the std declaration the engine checks against, so a user binding of the name cannot capture the warning's log call.
function consoleIdent(loc: SourceLocation): Node {
	const id = createNodeAt(NodeKind.Identifier, { name: "console" }, loc);
	const sym = engineStdSymbol("console");
	if (sym == null) throw new Error("internal: warning() has no std console declaration to log through");
	id.resolvedSym = sym;
	id.flags = id.flags.incl(NodeFlag.BoundSym);
	return id;
}

let _raisingCalls: HashSet<Node> = new HashSet<Node>();

export function resetRaisingCalls(): void {
	_raisingCalls = new HashSet<Node>();
}

// `error(msg)` / `error(msg, node)` in any position becomes `error(payload)`, which the host bridge raises
// as the "__MACRO_ERROR__:msg[\tline\tcolumn\tendLine\tendColumn]" text the VM reads back as the diagnostic.
function tryRewriteMacroError(node: Node): Node {
	if (node.kind != NodeKind.CallExpr || _raisingCalls.has(node)) return node;
	const cd = node.data as CallExprData;
	if (cd.callee == null || metaKind(cd.callee) != BuiltinKind.MetaError) return node;
	if (cd.arguments.length < 1 || cd.arguments.length > 2) return node;
	const loc = node.location;
	let payload: Node = createNodeAt(NodeKind.BinaryExpr, {
		operator: "+", left: mkString("__MACRO_ERROR__:", loc), right: cd.arguments[0],
	}, loc);
	if (cd.arguments.length == 2) {
		const fields: string[] = ["line", "column", "endLine", "endColumn"];
		for (const f of fields) {
			payload = createNodeAt(NodeKind.BinaryExpr, {
				operator: "+", left: payload, right: mkString("\t", loc),
			}, loc);
			payload = createNodeAt(NodeKind.BinaryExpr, {
				operator: "+", left: payload, right: mkMemberOfOwnCopy(cd.arguments[1], f, loc),
			}, loc);
		}
	}
	if (cd.callee.kind == NodeKind.Identifier && !cd.callee.flags.has(NodeFlag.BoundSym)) {
		const sym = _metaBound.get(cd.callee) ?? macroPreludeSym(_metaScope!, (cd.callee.data as IdentifierData).name);
		if (sym == null) throw new Error("internal: error() has no std/meta declaration to raise through");
		cd.callee.resolvedSym = sym;
		cd.callee.flags = cd.callee.flags.incl(NodeFlag.BoundSym);
	}
	cd.arguments = [payload];
	_raisingCalls.add(node);
	return node;
}

function tryRewriteCompileWarning(node: Node): Node {
	if (node == null || node.kind != NodeKind.ExprStmt) return node;
	const ed = node.data as ExprStmtData;
	if (ed.expr == null || ed.expr.kind != NodeKind.CallExpr) return node;
	const cd = ed.expr.data as CallExprData;
	if (cd.callee == null || metaKind(cd.callee) != BuiltinKind.MetaWarning) return node;
	if (cd.arguments.length < 1 || cd.arguments.length > 2) return node;
	const loc = node.location;
	const msgArg = cd.arguments[0];
	const locNode = cd.arguments.length == 2 ? cd.arguments[1] : null;
	// warning("msg") / warning("msg", node) → console.log with encoded location.
	// Non-halting — macro continues after the warning.
	// Format: "__MACRO_WARN__:msg" or "__MACRO_WARN__:msg\tline\tcol"
	let warnPayload: Node = createNodeAt(NodeKind.BinaryExpr, {
		operator: "+", left: mkString("__MACRO_WARN__:", loc), right: msgArg,
	}, loc);
	if (locNode != null) {
		// Append "\t" + line + "\t" + column for location extraction
		warnPayload = createNodeAt(NodeKind.BinaryExpr, {
			operator: "+", left: warnPayload, right: mkString("\t", loc),
		}, loc);
		warnPayload = createNodeAt(NodeKind.BinaryExpr, {
			operator: "+", left: warnPayload, right: mkMemberOfOwnCopy(locNode, "line", loc),
		}, loc);
		warnPayload = createNodeAt(NodeKind.BinaryExpr, {
			operator: "+", left: warnPayload, right: mkString("\t", loc),
		}, loc);
		warnPayload = createNodeAt(NodeKind.BinaryExpr, {
			operator: "+", left: warnPayload, right: mkMemberOfOwnCopy(locNode, "column", loc),
		}, loc);
	}
	const logCallee = mkMember(
		consoleIdent(loc), "log", loc);
	const logCall = createNodeAt(NodeKind.CallExpr, {
		callee: logCallee, arguments: [warnPayload],
		isDirectCall: true, resolvedOverloadIdx: -1,
	}, loc);
	return createNodeAt(NodeKind.ExprStmt, { expr: logCall }, loc);
}

// Apply preprocess rewrites to a single node (post-order — assumes children
// already preprocessed). Pulls out the per-node post-rewrites previously inline
// in `preprocessNode`'s tail so the recursion can be delegated to walkNode.
function applyPreprocessRewrites(h: MetaHandles, node: Node): Node {
	if (node == null) return node;

	// Phase C: quote { } lowering — convert to ObjectLiteral tree
	if (node.kind == NodeKind.QuoteExpr) {
		return lowerQuoteExpr(h, node);
	}

	tryRewriteMacroError(node);
	const warningRewrite = tryRewriteCompileWarning(node);
	if (warningRewrite != node) return warningRewrite;

	const callRewrite = tryRewriteCreateNodeAt(node);
	if (callRewrite != node) return callRewrite;

	return node;
}

// Walk the macro body in place, rewriting recognized patterns.
// Order: recurse into children FIRST (via walkNode's post-order), then
// applyPreprocessRewrites at each node.
function preprocessNode(h: MetaHandles, node: Node): Node {
	return walkNode(node, (n: Node): Node => applyPreprocessRewrites(h, n));
}

// Public preprocessing entry: rewrite the macro body's recognized patterns
// in place. Idempotent.
function preprocessMacroBody(h: MetaHandles, body: Node, scope: CheckerContext, definer: string, params: string[]): void {
	if (body == null) return;
	const outer = enterMetaScope(scope, definer, params, body);
	preprocessNode(h, body);
	leaveMetaScope(outer);
}

function bakeMacroBody(body: Node, ctx: CheckerContext, macroSym: Symbol, macroName: string, hasTypeArg: boolean, params: string[], typeArgParams: string[] | null): Node {
	const outer = enterMetaScope(macroScopeOf(ctx, macroSym), macroSym.name, params, body);
	const baked = bakeTypeIntrinsics(body, ctx, macroSym, macroName, hasTypeArg, typeArgParams);
	leaveMetaScope(outer);
	return baked;
}

function bakeHelperBindSyms(decl: Node, helper: Symbol, site: CheckerContext): void {
	const home = macroScopeOf(site, helper);
	const outer = decl.nodeType == null ? enterMetaScope(home, helper.name, [], decl) : null;
	walkNode(decl, (node: Node): Node => {
		bakeHelperBindSym(node, helper, home, site);
		return node;
	});
	if (outer != null) leaveMetaScope(outer!);
}

function bakeHelperBindSym(node: Node, helper: Symbol, home: CheckerContext, site: CheckerContext): void {
	if (node.kind != NodeKind.CallExpr) return;
	const cd = node.data as CallExprData;
	if (cd.arguments.length != 1 || cd.arguments[0].kind != NodeKind.StringLiteral) return;
	const intrinsic = cd.callee.resolvedSym != null ? cd.callee.resolvedSym.builtinKind : metaKind(cd.callee);
	if (intrinsic != BuiltinKind.MetaBindSym) return;
	const symName = (cd.arguments[0].data as StringLiteralData).value;
	const boundSym = lookupSymbolInDefiningScope(home.table, helper.name, symName);
	if (boundSym == null) {
		addError(site, `'${helper.name}': bindSym cannot resolve '${symName}' in its module scope`, node.location.line, node.location.column);
		return;
	}
	if (boundSym.symbolKind != SymbolKind.Macro) ensureShaped(boundSym, home);
	const hostSym = bindSymHostOf(home);
	if (hostSym == null) {
		addError(site, `'${helper.name}': bindSym('${symName}') needs "std/meta" in the module graph`, node.location.line, node.location.column);
		return;
	}
	const baked = (bindSymCall(metaHandlesOf(site), hostSym, symName, boundSym, node.location).data as TypeAssertionData).asExpr;
	const bakedArgs = (baked.data as CallExprData).arguments;
	if (node.nodeType != null) {
		(baked.data as CallExprData).callee.nodeType = hostSym.symbolType;
		bakedArgs[0].nodeType = cd.arguments[0].nodeType;
		bakedArgs[1].nodeType = int32Type();
	}
	cd.callee = (baked.data as CallExprData).callee;
	cd.arguments = bakedArgs;
}

// ===== rewriteCallExprToMacroInvocation: post-expansion macro-call detection =====
//
// SERIALIZE Bug 6: when a deferred macro (held by A3 defer) expands post-mono,
// `valueToNode` reconstructs the AST as fresh nodes. Inner macro references
// in the result come back as `CallExpr(Identifier(macroName))` rather than
// `MacroInvocation`. The CallExpr→MacroInvocation rewrite normally lives in
// `checkExprPass.ms:1652` (checkCallExpr) which runs ONLY during eager
// expansion. Post-mono `expandMacros` skips the checker, so without this
// helper the inner macro reaches codegen as an undeclared function call.
//
// This walks the freshly-deserialized result and mutates any
// `CallExpr(Identifier(name))` whose callee resolves to a macro into
// `MacroInvocation`. The existing re-walk loop (depth < 16 + walkExpand)
// then handles the nested expansion.
function rewriteCallExprToMacroInvocation(node: Node, ctx: CheckerContext): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.CallExpr) {
		const cd = node.data as CallExprData;
		if (cd.callee.kind == NodeKind.Identifier) {
			const calleeBound = cd.callee.flags.has(NodeFlag.BoundSym) && cd.callee.resolvedSym != null;
			const macroSym = calleeBound
				? cd.callee.resolvedSym
				: lookupSymbol(ctx.table, (cd.callee.data as IdentifierData).name);
			if (macroDeclOf(macroSym) != null) {
				// Recurse into args first — nested macro calls inside args
				// also need the rewrite.
				let i = 0;
				while (i < cd.arguments.length) {
					cd.arguments[i] = rewriteCallExprToMacroInvocation(cd.arguments[i], ctx);
					i = i + 1;
				}
				rewriteCallAsMacroInvocation(node, macroSym!);
				return node;
			}
		}
	}
	mapChildren(node, (child: Node): Node => rewriteCallExprToMacroInvocation(child, ctx));
	return node;
}

function atCallSite(): SourceLocation {
	return makeLoc(0, 0);
}

// ===== getTypeImpl(TypeName): bake a named type's type-AST into the body =====
//
// Macro bodies can read the type of a VALUE they receive (`arg.nodeType`), but a
// macro that validates against a FIXED interface has no value to read it from —
// a bare object-literal argument carries no contextual type at expand time. This
// resolves `getTypeImpl(Style)` in the macro's DECLARING module scope (where the
// name is in scope, not the call site's) and splices the type-AST literal in.
//
// Safe to bake into the shared body: the compiled-macro cache is keyed by macro
// name, and a named type does not vary per call site. Mutation is idempotent —
// a second pass finds literals, not calls.
function bakeTypeIntrinsics(node: Node, ctx: CheckerContext, macroSym: Symbol, macroName: string, hasTypeArg: boolean, typeArgParams: string[] | null = null): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.CallExpr) {
		const cd = node.data as CallExprData;
		// bindSym("name") (NIM-REF CT-20): resolve the name in the macro's
		// DECLARING module scope at bake time, register the real Symbol, and
		// splice a host call that builds the bound Identifier from its handle, so
		// the macro body reads the same resolvedSym the computed form returns.
		// valueToNode rebinds the Symbol on the way out; the checker sees
		// NodeFlag.BoundSym and skips the user-scope lookup — no imports needed,
		// no user-local name capture.
		const intrinsic = metaKind(cd.callee);
		if (intrinsic == BuiltinKind.MetaBindSym && cd.arguments.length == 1 && cd.arguments[0].kind == NodeKind.StringLiteral) {
			const symName = (cd.arguments[0].data as StringLiteralData).value;
			let bindCtx = ctx;
			if (macroSym.modulePath != "" && macroSym.modulePath != ctx.modulePath) {
				const mc = declaringModuleCtx(ctx, macroSym);
				if (mc != null) bindCtx = mc;
			}
			const boundSym = lookupSymbolInDefiningScope(bindCtx.table, macroSym.name, symName);
			if (boundSym == null) {
				addError(ctx, `Macro '${macroName}': bindSym cannot resolve '${symName}' in the macro's module scope`, node.location.line, node.location.column);
				return node;
			}
			if (boundSym.symbolKind != SymbolKind.Macro) {
				ensureShaped(boundSym, bindCtx);
			}
			const hostSym = bindSymHostOf(bindCtx);
			if (hostSym == null) {
				addError(ctx, `Macro '${macroName}': bindSym('${symName}') needs "std/meta" in the module graph`, node.location.line, node.location.column);
				return node;
			}
			return bindSymCall(metaHandlesOf(ctx), hostSym, symName, boundSym, node.location);
		}
		if (intrinsic == BuiltinKind.MetaGetTypeImpl
				&& cd.arguments.length == 1
				&& cd.arguments[0].kind == NodeKind.Identifier) {
			const typeName = (cd.arguments[0].data as IdentifierData).name;
			let declCtx = ctx;
			if (macroSym.modulePath != "" && macroSym.modulePath != ctx.modulePath) {
				const mc = declaringModuleCtx(ctx, macroSym);
				if (mc != null) declCtx = mc;
			}
			const sym = lookupSymbolInDefiningScope(declCtx.table, macroSym.name, typeName);
			if (sym != null) {
				if (hasFlag(sym, SymbolFlag.Forward)) {
					addError(ctx, `Macro '${macroName}': ${stillDecoratedMessage(typeName)}`, node.location.line, node.location.column);
					return node;
				}
				if (sym.symbolKind != SymbolKind.Macro) ensureShaped(sym, declCtx);
				if (sym.symbolType == null) {
					addError(ctx, `Macro '${macroName}': getTypeImpl cannot resolve type '${typeName}' in the macro's module scope`, node.location.line, node.location.column);
					return node;
				}
				const t = peelToImpl(sym.symbolType, declCtx);
				if (t == null) return node;
				const implementation = mapTypeToAst(t, atCallSite(), true);
				implementation.nodeType = sym.symbolType;
				// Assert to Node so flat reads on the spliced literal resolve through the
				// NodeData unique-field-name rule; a bare literal would type as its own
				// anonymous struct and expose only the keys it happens to carry.
				_bindSymHost = bindSymHostOf(declCtx);
				const literal = nodeToASTLiteral(metaHandlesOf(ctx), implementation, node.location, false);
				_bindSymHost = null;
				return createNodeAt(NodeKind.TypeAssertion, { asExpr: literal, asType: metaNodeType }, node.location);
			}
		}
		// getTypeArg() reads the explicit <T> written at THIS call site from the VM
		// argument, so one compiled body serves every T; invokeMacro resolves T in
		// the CALL SITE scope per call, unlike getTypeImpl which resolves in the
		// macro's own module.
		if (intrinsic == BuiltinKind.MetaGetTypeArg && cd.arguments.length == 0) {
			if (!hasTypeArg) {
				addError(ctx, `Macro '${macroName}': getTypeArg() needs an explicit type argument at the call site — write ${macroName}<T>(...)`, node.location.line, node.location.column);
				return node;
			}
			_typeArgSite = node.location;
			if (typeArgParams != null) {
				const params: string[] = typeArgParams;
				if (!params.includes("$macro:typeArg")) params.push("$macro:typeArg");
			}
			return createNodeAt(NodeKind.Identifier, { name: "$macro:typeArg" }, node.location);
		}
	}
	mapChildren(node, (child: Node): Node => bakeTypeIntrinsics(child, ctx, macroSym, macroName, hasTypeArg, typeArgParams));
	return node;
}

// ===== expandMacroInvocation: run a single macro =====

// Exported for eager inline expansion from checkExprPass.ms
// (called when checkCallExpr detects a Macro symbol — see "Phase B+ eager")
interface CompiledMacro {
	vm: RaiserVM;
	funcIdx: number;
	typeArgInput: boolean;
	typeArgSite: SourceLocation;
}

let _typeArgSite: SourceLocation = makeLoc(0, 0);

// A null `compiled` marks a macro whose body or helpers failed to check: it is
// never executed, since its bytecode is garbage and running it turns one precise
// diagnostic into a VM panic or a wrong AST. Its errors are reported once per checking
// context, then the macro is refused silently for that context's later call sites.
interface MacroBuild {
	hasTypeArg: boolean;
	compiled: CompiledMacro | null;
	errors: CheckerError[];
	reportedIn: CheckerContext | null;
	epoch: int32;
}

function failedBuild(hasTypeArg: boolean, ctx: CheckerContext, mark: int32): MacroBuild {
	const errors: CheckerError[] = [];
	for (let i = mark; i < ctx.errors.length; i += 1) errors.push(ctx.errors[i]);
	return { hasTypeArg, compiled: null, errors, reportedIn: ctx, epoch: recheckEpoch() };
}

function stillHeld(build: MacroBuild): boolean {
	return build.compiled != null ? engineHolds(build.compiled!.vm, build.compiled!.funcIdx) : build.epoch == recheckEpoch();
}

function replayBuildErrors(build: MacroBuild, ctx: CheckerContext): void {
	if (build.compiled != null || build.reportedIn == ctx) return;
	for (const e of build.errors) ctx.errors.push(e);
	build.reportedIn = ctx;
}

// One cache per compilation, as the reference keeps a macro's code on the module graph's VM: the dispatch
// registry every graph of one check database shares names the compilation, a context outside any graph names itself.
let _macroBuilds: HashMap<Node, MacroBuild[]> = new HashMap<Node, MacroBuild[]>();
let _macroBuildsGraph: ModuleGraph = null as unknown as ModuleGraph;
let _macroBuildsCtx: CheckerContext = null as unknown as CheckerContext;
let _macroCompiles: int32 = 0;
let _macroPreprocesses: int32 = 0;
// A declared macro body mapped to the copy its expansions preprocess and bake, so an importer's expansion never writes the declaring module's tree.
let _preparedMacros: HashMap<Node, Node> = new HashMap<Node, Node>();

export function macroPreprocessCount(): int32 {
	return _macroPreprocesses;
}

export function macroCompileCount(): int32 {
	return _macroCompiles;
}

function inMacroBuildsCompilation(ctx: CheckerContext): boolean {
	if (engineCompiling()) return true;
	if (ctx.moduleGraph != null) return _macroBuildsGraph != null && ctx.moduleGraph.dispatchRegistry == _macroBuildsGraph.dispatchRegistry;
	return _macroBuildsGraph == null && ctx == _macroBuildsCtx;
}

function errorsSince(ctx: CheckerContext, mark: int32): boolean {
	for (let i = mark; i < ctx.errors.length; i += 1) {
		if (ctx.errors[i].severity == Severity.Error) return true;
	}
	return false;
}

export class ExpansionState {
	raisingCalls: HashSet<Node>;
	builds: HashMap<Node, MacroBuild[]>;
	buildsGraph: ModuleGraph;
	buildsCtx: CheckerContext;
	prepared: HashMap<Node, Node>;
}

export function swapExpansionState(next: ExpansionState | null): ExpansionState {
	const prev: ExpansionState = { raisingCalls: _raisingCalls, builds: _macroBuilds, buildsGraph: _macroBuildsGraph, buildsCtx: _macroBuildsCtx, prepared: _preparedMacros };
	_raisingCalls = next != null ? next.raisingCalls : new HashSet<Node>();
	_macroBuilds = next != null ? next.builds : new HashMap<Node, MacroBuild[]>();
	_macroBuildsGraph = next != null ? next.buildsGraph : null as unknown as ModuleGraph;
	_macroBuildsCtx = next != null ? next.buildsCtx : null as unknown as CheckerContext;
	_preparedMacros = next != null ? next.prepared : new HashMap<Node, Node>();
	return prev;
}

function enterMacroBuildsCompilation(ctx: CheckerContext): void {
	if (inMacroBuildsCompilation(ctx)) return;
	_macroBuilds = new HashMap<Node, MacroBuild[]>();
	_preparedMacros = new HashMap<Node, Node>();
	_macroBuildsGraph = ctx.moduleGraph;
	_macroBuildsCtx = ctx;
}

// The compiled body takes <T> as an argument, so each call site checks its own T.
function getOrCompileMacro(ctx: CheckerContext, regCtx: CheckerContext, macroSym: Symbol, macroName: string, decl: MacroDeclData, typeArg: string): CompiledMacro | null {
	const cm = getOrCompileMacroBody(ctx, regCtx, macroSym, macroName, decl, typeArg != "");
	if (cm == null || !cm.typeArgInput) return cm;
	const at = cm.typeArgSite;
	if (typeArg.indexOf(",", 0) >= 0) {
		addError(ctx, `Macro '${macroName}': getTypeArg() supports a single type argument, got '${typeArg}'`, at.line, at.column);
		return null;
	}
	const argType = resolveAnnotation(typeArg, ctx, 0, 0);
	if (argType == null || isUnresolvedType(argType)) {
		addError(ctx, `Macro '${macroName}': getTypeArg() cannot resolve type '${typeArg}' at the call site`, at.line, at.column);
		return null;
	}
	return cm;
}

function getOrCompileMacroBody(ctx: CheckerContext, regCtx: CheckerContext, macroSym: Symbol, macroName: string, decl: MacroDeclData, hasTypeArg: boolean): CompiledMacro | null {
	recordBodyRead(macroSym.modulePath);
	enterMacroBuildsCompilation(ctx);
	const builds: MacroBuild[] = (_macroBuilds.get(decl.macroDeclBody) ?? []).filter(stillHeld);
	_macroBuilds.set(decl.macroDeclBody, builds);
	for (let bi = 0; bi < builds.length; bi += 1) {
		if (builds[bi].hasTypeArg != hasTypeArg) continue;
		replayBuildErrors(builds[bi], ctx);
		return builds[bi].compiled;
	}
	let body = _preparedMacros.get(decl.macroDeclBody);
	if (body == null) throw new Error(`internal: macro '${macroName}' is compiled before its body was prepared`);
	const declNames = macroParamNames(decl);
	let params = declNames;
	if (hasTypeArg) {
		params = [];
		for (const param of declNames) params.push(param);
	}

	// Bake into a CLONE when the call site supplies a type argument: the prepared
	// body is shared by every call site, and getTypeArg() resolves per site.
	let workBody = body;
	if (hasTypeArg) workBody = cloneNodeForCheck(body);
	const bakeMark = ctx.errors.length;
	_typeArgSite = atCallSite();
	bakeMacroBody(workBody, ctx, macroSym, macroName, hasTypeArg, declNames, params);
	if (errorsSince(ctx, bakeMark)) {
		builds.push(failedBuild(hasTypeArg, ctx, bakeMark));
		return null;
	}
	body = workBody;
	const typeArgSite = _typeArgSite;

	const loc = body.location;
	const wrapperStmts: Node[] = [];

	const fnBodyStmts: Node[] = [];
	const bodyData = body.data as BlockStmtData;
	let si = 0;
	while (si < bodyData.statements.length) {
		const stmt = bodyData.statements[si];
		if (si == bodyData.statements.length - 1 && stmt.kind == NodeKind.ExprStmt) {
			const ed = stmt.data as ExprStmtData;
			fnBodyStmts.push(createNode(NodeKind.ReturnStmt, { argument: cloneNodeForCheck(ed.expr) }, synthToken(loc)));
		} else {
			fnBodyStmts.push(cloneNodeForCheck(stmt));
		}
		si = si + 1;
	}
	const fnBody = createNode(NodeKind.BlockStmt, { statements: fnBodyStmts }, synthToken(loc));
	const declParamTypes = decl.macroDeclParamTypes;
	const contracts = macroFormalTypes(regCtx, macroSym, decl, null);
	const paramTypes: string[] = [];
	let pti = 0;
	while (pti < decl.macroDeclParams.length) {
		const declared = pti < declParamTypes.length ? declParamTypes[pti] : "";
		paramTypes.push(pti < contracts.length && contracts[pti] != null ? metaNodeType : declared);
		pti = pti + 1;
	}
	if (params.length > decl.macroDeclParams.length) paramTypes.push(metaNodeType);
	const emptyDefaults: Node[] = [];
	const macroFn = createNode(NodeKind.FunctionDecl, {
		fnName: "$macro:body",
		params: params,
		fnParamTypes: paramTypes,
		fnBody: fnBody,
		fnFlags: "",
		fnReturnType: metaNodeType,
		fnDefaults: emptyDefaults,
		nameLocation: loc,
	}, synthToken(loc));
	wrapperStmts.push(macroFn);

	const program = createNode(NodeKind.Program, { programStmts: wrapperStmts }, synthToken(loc));

	_macroCompiles += 1;
	const result = callMacroEngineCompiler(program, ctx, "$macro:body", regCtx);
	if (result == null as unknown as EngineMacroResult) return null;
	let broken = false;
	if (result.errors != null && result.errors.length > 0) {
		for (const e of result.errors) {
			if (e.severity != Severity.Error) continue;
			addError(ctx, `Macro '${macroName}' body: ${e.message}`, e.line, e.column);
			broken = true;
		}
	}
	if (broken) {
		builds.push(failedBuild(hasTypeArg, ctx, bakeMark));
		return null;
	}
	if (result.funcIdx < 0) return null;

	const cm: CompiledMacro = { vm: result.vm, funcIdx: result.funcIdx, typeArgInput: params.length > declNames.length, typeArgSite };
	builds.push({ hasTypeArg, compiled: cm, errors: [], reportedIn: null, epoch: recheckEpoch() });
	return cm;
}

export function invokeMacro(node: Node, ctx: CheckerContext): Node {
	try {
		return invokeMacroOrThrow(node, ctx);
	} catch (e) {
		const name = (node.data as MacroInvocationData).macroName;
		addError(ctx, `Macro '${name}' stopped the compiler: ${(e as Error).message}`, node.location.line, node.location.column);
		return node;
	}
}

function invokeMacroOrThrow(node: Node, ctx: CheckerContext): Node {
	const d = node.data as MacroInvocationData;

	if (isDirectiveInvocation(node)) return node;

	// Not a known user macro — leave it alone (could be parsed but undefined)
	const macroSym = invokedMacroSym(ctx, node);
	const decl = macroDeclOf(macroSym);
	if (macroSym == null || decl == null) {
		if (node.flags.has(NodeFlag.BoundSym) && node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.Macro) {
			addError(ctx, "bound macro '" + d.macroName + "' has no declaration", node.location.line, node.location.column);
		}
		return node;
	}
	let regCtx = ctx;
	if (macroSym.modulePath != "" && macroSym.modulePath != ctx.modulePath) {
		const bmc = declaringModuleCtx(ctx, macroSym);
		if (bmc == null) {
			addError(ctx, `macro '${d.macroName}' has no checked declaring scope '${macroSym.modulePath}'`, node.location.line, node.location.column);
			return node;
		}
		regCtx = bmc;
	}
	const params = macroParamNames(decl);

	enterMacroBuildsCompilation(ctx);
	if (!_preparedMacros.has(decl.macroDeclBody)) {
		_macroPreprocesses += 1;
		const prepared = cloneNodeForCheck(decl.macroDeclBody);
		preprocessMacroBody(metaHandlesOf(ctx), prepared, regCtx, macroSym.name, params);
		_preparedMacros.set(decl.macroDeclBody, prepared);
	}

	// Validate arity
	if (d.macroArgs.length != params.length) {
		addError(ctx, "Macro '" + d.macroName + "' expects " + params.length.toString()
			+ " args, got " + d.macroArgs.length.toString(),
			node.location.line, node.location.column);
		return node;
	}

	// SERIALIZE A3 defer check — the predicate the checker asks. If any
	// arg's type still depends on a GenericParam, the surrounding function isn't
	// monomorphized yet (we're inside a generic body that wasn't instantiated).
	// Don't expand — let monomorphize generate concrete instances; a later
	// expandMacros pass post-mono will fire on those with concrete types.
	// Without this, expanding here would feed Identifier("T") (the generic
	// param's type-AST name) to the macro, which would mis-classify T as an
	// atomic type and emit garbage.
	if (anyArgIsParametric(d.macroArgs)) return node;

	if (node.typeArg != "") resolveAnnotation(node.typeArg, ctx, node.location.line, node.location.column);
	const compileMark = ctx.errors.length;
	const cm = getOrCompileMacro(ctx, regCtx, macroSym, d.macroName, decl, node.typeArg);
	if (cm == null) {
		if (!errorsSince(ctx, compileMark)) addError(ctx, `Macro '${d.macroName}' evaluator unavailable`, node.location.line, node.location.column);
		return node;
	}
	const vm = cm.vm;
	const handles = heapHandles(vm.objectHeap);
	const mark = boundMark(handles);
	defer releaseBound(handles, mark);
	const marshalArgs: RaiserValue[] = [];
	for (const arg of d.macroArgs) {
		const av = nodeToValue(stripMacroArgWrappers(arg), vm.objectHeap, vm.arrayHeap);
		marshalArgs.push(av);
	}
	if (cm.typeArgInput) {
		const argType = resolveAnnotation(node.typeArg, ctx, 0, 0);
		if (argType == null || isUnresolvedType(argType)) return node;
		const at = peelToImpl(argType, ctx);
		if (at == null) return node;
		const implementation = mapTypeToAst(at, node.location, true);
		implementation.nodeType = argType;
		marshalArgs.push(builtNodeToValue(implementation, vm.objectHeap, vm.arrayHeap));
	}
	const macroSourcePath = macroSym.modulePath != "" ? macroSym.modulePath : regCtx.modulePath;
	let resultVal = raiserNil();
	{
		pushActiveMetaCtx(ctx, node.location.line, node.location.column, regCtx, macroSym.name);
		defer popActiveMetaCtx();
		resultVal = callWithComptimeHostPolicy(vm, cm.funcIdx, marshalArgs, macroSourcePath);
	}

	if (vm.diagMessage != "") {
		const diagMsg = vm.diagMessage;
		const diagLine = vm.diagLine > 0 ? vm.diagLine as int32 : node.location.line;
		const diagCol = vm.diagColumn > 0 ? vm.diagColumn as int32 : node.location.column;
		vm.diagMessage = "";
		if (vm.diagEndLine > 0 || vm.diagEndColumn > 0) {
			const diagEndLine = vm.diagEndLine > 0 ? vm.diagEndLine as int32 : diagLine;
			const diagEndCol = vm.diagEndColumn > 0 ? vm.diagEndColumn as int32 : diagCol + 1;
			addErrorFullRange(ctx, `Macro '${d.macroName}': ${diagMsg}`, diagLine, diagCol, diagEndLine, diagEndCol);
		} else {
			addError(ctx, `Macro '${d.macroName}': ${diagMsg}`, diagLine, diagCol);
		}
		vmReleaseHeaps(vm);
		return node;
	}

	let vmCtx: RaiserContext | null = {
		mod: vm.mod,
		hasModule: true,
		lastResult: resultVal,
		lastOutput: vm.output,
		arrayHeap: vm.arrayHeap,
		objectHeap: vm.objectHeap,
		lastError: vm.error,
		comptime: vm.comptime,
		orphanFailures: [],
	};

	// Check for VM-level errors (instruction budget, division by zero, etc.)
	if (vmCtx.lastError != "") {
		addError(ctx, `Macro '${d.macroName}' failed: ${vmCtx.lastError}`,
			node.location.line, node.location.column);
		vmReleaseHeaps(vm);
		return node;
	}

	// Check for compile-time warnings in Raiser output.
	// warning("msg") → "__MACRO_WARN__:msg"
	// warning("msg", node) → "__MACRO_WARN__:msg\tline\tcol"
	if (vmCtx.lastOutput != "") {
		let warnStart = vmCtx.lastOutput.indexOf("__MACRO_WARN__:", 0);
		while (warnStart >= 0) {
			let warnEnd = vmCtx.lastOutput.indexOf("\n", warnStart);
			if (warnEnd < 0) warnEnd = vmCtx.lastOutput.length;
			const warnPayload = vmCtx.lastOutput.slice(warnStart + 15, warnEnd);
			// Check for tab-separated location: "msg\tline\tcol"
			const tabIdx = warnPayload.indexOf("\t", 0);
			let warnMsg = warnPayload;
			let warnLine = node.location.line;
			let warnCol = node.location.column;
			if (tabIdx >= 0) {
				warnMsg = warnPayload.slice(0, tabIdx);
				const locPart = warnPayload.slice(tabIdx + 1, warnPayload.length);
				const tab2 = locPart.indexOf("\t", 0);
				if (tab2 >= 0) {
					warnLine = parseIntStr(locPart.slice(0, tab2)) as int32;
					warnCol = parseIntStr(locPart.slice(tab2 + 1, locPart.length)) as int32;
					if (warnLine <= 0) warnLine = node.location.line;
					if (warnCol <= 0) warnCol = node.location.column;
				}
			}
			addWarning(ctx, `Macro '${d.macroName}': ${warnMsg}`, warnLine, warnCol);
			warnStart = vmCtx.lastOutput.indexOf("__MACRO_WARN__:", warnEnd);
		}
	}

	// Deserialize result
	const result = valueToExpansion(vmCtx.lastResult, vmCtx.objectHeap, vmCtx.arrayHeap, node.location, nextQuoteGensymSuffix(ctx));
	for (const refusal of takeWireRefusals()) {
		const at = refusal.location.line > 0 ? refusal.location : node.location;
		addError(ctx, `Macro '${d.macroName}': ${refusal.message}`, at.line, at.column);
	}

	// Reclaim VM heaps
	vmReleaseHeaps(vm);
	vmCtx = null;
	return result;
}

export function expandMacroInvocation(node: Node, ctx: CheckerContext, depth: int32): Node {
	let result = invokeMacro(node, ctx);
	if (result == node) return node;

	// Deserialized result has fresh CallExpr nodes for any nested
	// macro references — the checker's CallExpr→MacroInvocation rewrite at
	// checkExprPass.ms:1652 only ran on the original AST, not on this freshly
	// reconstructed tree. Walk the result and rewrite so the re-walk loop
	// below picks them up.
	//
	// Only apply in POST-MONO context. ctx.macroExpansionDepth > 0 indicates
	// we're inside the checker's eager-expansion path (incremented in
	// checkExprPass before calling us). In eager path, the checker's
	// re-check already re-traverses the result and converts
	// CallExpr-of-macro to MacroInvocation via its normal flow — applying
	// the rewrite here too would double-expand nested macros.
	if (ctx.macroExpansionDepth == 0) {
		result = rewriteCallExprToMacroInvocation(result, ctx);
	}

	// Re-expand if result contains more macros (depth-limited)
	if (depth < 16 && hasUserMacroInvocation(result, ctx)) {
		result = walkExpand(result, ctx, depth + 1);
	}

	// The deserialized expansion is fresh AST with no flow bindings — the
	// binder ran before this expansion existed. Re-bind the subtree from the
	// invocation's program point (stamped by bindExpression's MacroInvocation
	// case / carried through mono's bindFunctionFlow) so narrowing applies to
	// the emitted code exactly as if it were source at that site: match arms
	// the macro emitted get their own arm flows, guards narrow, and reads
	// inside the arms resolve against the narrowed variant.
	bindExpandedSubtree(result, node.flowNode, ctx.outOfTree, ctx.flowNodes);

	return result;
}

// ===== walkExpand: recursive AST walker =====

function walkExpandExprArray(arr: Node[], ctx: CheckerContext, depth: int32): void {
	for (let i = 0; i < arr.length; i += 1) arr[i] = walkExpand(arr[i], ctx, depth);
}

// Walks an array of nodes, replacing each with its expansion in place.
function walkExpandArray(arr: Node[], ctx: CheckerContext, depth: int32): void {
	// SERIALIZE A2: macros may return NodeKind.SpliceMany to emit multiple
	// statements at the parent position. We splice spliceNodes into the array
	// (replacing the SpliceMany element). Other returns replace 1:1 as before.
	//
	// Strategy: 2-pass — walk + tag positions on first pass; rebuild flat
	// array on second pass only if any SpliceMany seen. No-splice case stays
	// O(n) with no extra allocation.
	//
	// V1 limit: ONE-LEVEL flatten. If a spliceNode is itself SpliceMany,
	// it stays as-is (codegen will likely crash). Macro authors must emit
	// flat SpliceMany. V2 may add recursive flatten.
	let needsRebuild = false;
	let i = 0;
	while (i < arr.length) {
		const expanded = walkExpand(arr[i], ctx, depth);
		if (expanded.kind == NodeKind.SpliceMany) {
			needsRebuild = true;
		}
		arr[i] = expanded;
		i = i + 1;
	}
	if (!needsRebuild) return;
	// Rebuild flat array — flatten any SpliceMany entries.
	const flat: Node[] = [];
	for (const item of arr) {
		if (item.kind == NodeKind.SpliceMany) {
			const sd = item.data as SpliceManyData;
			for (const child of sd.spliceNodes) flat.push(child);
		} else {
			flat.push(item);
		}
	}
	arr.length = 0;
	for (const n of flat) arr.push(n);
}

// In-place mutation strategy: for non-MacroInvocation nodes, recursively expand
// children by mutating the node.data fields directly. This is safe because the
// macro expansion pass owns the AST at this point — earlier passes have already
// produced it, and later passes consume it. Avoids the field-name explosion of
// rebuilding via createNode for every NodeKind.
function walkExpand(node: Node | null, ctx: CheckerContext, depth: int32): Node {
	if (node == null) return null as unknown as Node;

	return match (node.kind) {
		NodeKind.MacroInvocation => expandMacroInvocation(node, ctx, depth),

		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			d.initializer = walkExpand(d.initializer, ctx, depth);
			return node;
		},
		NodeKind.ExprStmt => {
			const d = node.data as ExprStmtData;
			d.expr = walkExpand(d.expr, ctx, depth);
			return node;
		},
		NodeKind.ReturnStmt => {
			const d = node.data as ReturnStmtData;
			d.argument = walkExpand(d.argument, ctx, depth);
			return node;
		},
		NodeKind.ThrowStmt => {
			const d = node.data as ThrowStmtData;
			d.throwArg = walkExpand(d.throwArg, ctx, depth);
			return node;
		},
		NodeKind.DeferStmt => {
			const d = node.data as DeferStmtData;
			d.deferExpr = walkExpand(d.deferExpr, ctx, depth);
			return node;
		},
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			walkExpandArray(d.statements, ctx, depth);
			return node;
		},
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			d.condition = walkExpand(d.condition, ctx, depth);
			d.consequent = walkExpand(d.consequent, ctx, depth);
			d.alternate = walkExpand(d.alternate, ctx, depth);
			return node;
		},
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			d.whileCondition = walkExpand(d.whileCondition, ctx, depth);
			d.whileBody = walkExpand(d.whileBody, ctx, depth);
			return node;
		},
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			d.doBody = walkExpand(d.doBody, ctx, depth);
			d.doCondition = walkExpand(d.doCondition, ctx, depth);
			return node;
		},
		NodeKind.ForStmt => {
			const d = node.data as ForStmtData;
			d.forInit = walkExpand(d.forInit, ctx, depth);
			d.forCondition = walkExpand(d.forCondition, ctx, depth);
			d.forUpdate = walkExpand(d.forUpdate, ctx, depth);
			d.forBody = walkExpand(d.forBody, ctx, depth);
			return node;
		},
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			d.forOfIterable = walkExpand(d.forOfIterable, ctx, depth);
			d.forOfBody = walkExpand(d.forOfBody, ctx, depth);
			return node;
		},
		NodeKind.ForInStmt => {
			const d = node.data as ForInStmtData;
			d.forInObject = walkExpand(d.forInObject, ctx, depth);
			d.forInBody = walkExpand(d.forInBody, ctx, depth);
			return node;
		},
		NodeKind.SwitchStmt => {
			const d = node.data as SwitchStmtData;
			d.switchDisc = walkExpand(d.switchDisc, ctx, depth);
			walkExpandArray(d.switchCases, ctx, depth);
			return node;
		},
		NodeKind.SwitchCase => {
			const d = node.data as SwitchCaseData;
			walkExpandExprArray(d.caseTests, ctx, depth);
			walkExpandArray(d.caseStmts, ctx, depth);
			return node;
		},
		NodeKind.MatchStmt => {
			const d = node.data as MatchStmtData;
			d.matchStmtDisc = walkExpand(d.matchStmtDisc, ctx, depth);
			walkExpandArray(d.matchStmtCases, ctx, depth);
			return node;
		},
		NodeKind.MatchExpr => {
			const d = node.data as MatchExprData;
			d.matchDisc = walkExpand(d.matchDisc, ctx, depth);
			walkExpandArray(d.matchCases, ctx, depth);
			return node;
		},
		NodeKind.MatchCase => {
			const d = node.data as MatchCaseData;
			walkExpandExprArray(d.casePatterns, ctx, depth);
			d.caseGuard = walkExpand(d.caseGuard, ctx, depth);
			d.caseBody = walkExpand(d.caseBody, ctx, depth);
			return node;
		},
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			d.tryBody = walkExpand(d.tryBody, ctx, depth);
			d.catchBody = walkExpand(d.catchBody, ctx, depth);
			d.finallyBody = walkExpand(d.finallyBody, ctx, depth);
			return node;
		},

		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			d.left = walkExpand(d.left, ctx, depth);
			d.right = walkExpand(d.right, ctx, depth);
			return node;
		},
		NodeKind.UnaryExpr => {
			const d = node.data as UnaryExprData;
			d.operand = walkExpand(d.operand, ctx, depth);
			return node;
		},
		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			d.callee = walkExpand(d.callee, ctx, depth);
			walkExpandExprArray(d.arguments, ctx, depth);
			return node;
		},
		NodeKind.MemberExpr => {
			const d = node.data as MemberExprData;
			d.object = walkExpand(d.object, ctx, depth);
			return node;
		},
		NodeKind.ArrayAccess => {
			const d = node.data as ArrayAccessData;
			d.array = walkExpand(d.array, ctx, depth);
			d.index = walkExpand(d.index, ctx, depth);
			return node;
		},
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			d.ternaryCondition = walkExpand(d.ternaryCondition, ctx, depth);
			d.ternaryConsequent = walkExpand(d.ternaryConsequent, ctx, depth);
			d.ternaryAlternate = walkExpand(d.ternaryAlternate, ctx, depth);
			return node;
		},
		NodeKind.ObjectLiteral => {
			const d = node.data as ObjectLiteralData;
			walkExpandExprArray(d.properties, ctx, depth);
			return node;
		},
		NodeKind.ArrayLiteral => {
			const d = node.data as ArrayLiteralData;
			walkExpandExprArray(d.elements, ctx, depth);
			return node;
		},
		NodeKind.ArrowFunction => {
			const d = node.data as ArrowFunctionData;
			d.arrowBody = walkExpand(d.arrowBody, ctx, depth);
			return node;
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			d.funcExprBody = walkExpand(d.funcExprBody, ctx, depth);
			return node;
		},

		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			d.fnBody = walkExpand(d.fnBody, ctx, depth);
			return node;
		},
		NodeKind.ExportDecl => {
			const d = node.data as ExportDeclData;
			d.exportedDecl = walkExpand(d.exportedDecl, ctx, depth);
			return node;
		},
		NodeKind.ClassDecl => {
			const d = node.data as ClassDeclData;
			walkExpandArray(d.classBody, ctx, depth);
			return node;
		},
		NodeKind.MethodDecl => {
			const d = node.data as MethodDeclData;
			d.methodBody = walkExpand(d.methodBody, ctx, depth);
			return node;
		},
		NodeKind.ConstructorDecl => {
			const d = node.data as ConstructorDeclData;
			d.ctorBody = walkExpand(d.ctorBody, ctx, depth);
			return node;
		},
		NodeKind.PropertyDecl => {
			const d = node.data as PropertyDeclData;
			d.propInitializer = walkExpand(d.propInitializer, ctx, depth);
			return node;
		},
		NodeKind.DecoratedDecl => {
			const d = node.data as DecoratedDeclData;
			walkExpandArray(d.decorators, ctx, depth);
			d.decoratedNode = walkExpand(d.decoratedNode, ctx, depth);
			return node;
		},
		NodeKind.Program => {
			const d = node.data as ProgramData;
			walkExpandArray(d.programStmts, ctx, depth);
			return node;
		},

		_ => node,
	};
}

// ===== Public API =====

export function expandMacros(program: Node, ctx: CheckerContext): Node {
	if (!hasUserMacroInvocation(program, ctx)) return program;
	return walkExpand(program, ctx, 0);
}

// Register expandMacroInvocation as a callback so checkExprPass can invoke it
// without importing this module directly (breaks the checker ↔ compiler/meta cycle).
import { registerExpandMacroInvocation } from "../../checker/checkerCallbacks";
registerExpandMacroInvocation(expandMacroInvocation);
registerMacroBodyPreparer((body: Node, ctx: CheckerContext, macroSym: Symbol, macroName: string): Node => {
	const decl = macroDeclOf(macroSym);
	const params: string[] = decl != null ? macroParamNames(decl) : [];
	preprocessMacroBody(metaHandlesOf(ctx), body, macroScopeOf(ctx, macroSym), macroSym.name, params);
	return bakeMacroBody(body, ctx, macroSym, macroName, false, params, null);
});
registerComptimeHelperPreparer((decl: Node, scope: CheckerContext, handles: MetaHandles): void => {
	preprocessMacroBody(handles, decl, scope, "", []);
});
registerHelperBindSymBaker(bakeHelperBindSyms);

// ===== Tests =====

import { makeSymbol, defineSymbol } from "../../checker/symbol";
import { noneType } from "../../checker/types";
import { recordBodyRead } from "../../checker/bodyReads";

function metaTestScope(createNodeAtKind: BuiltinKind = BuiltinKind.MetaCreateNodeAt): CheckerContext {
	const ctx = createContext();
	const nodeKind = makeSymbol("NodeKind", SymbolKind.Enum, noneType(), false);
	nodeKind.builtinKind = BuiltinKind.MetaNodeKind;
	defineSymbol(ctx.table, nodeKind);
	const create = makeSymbol("createNodeAt", SymbolKind.Function, noneType(), false);
	create.builtinKind = createNodeAtKind;
	defineSymbol(ctx.table, create);
	return ctx;
}

test "expand pass is no-op when no user macros" {
	// Build a tiny Program manually to avoid the parseSource → check round trip
	const loc = makeLoc(1, 0);
	const decl = createNode(NodeKind.VariableDecl, {
		declName: "x", declType: "", initializer: mkNumber(1, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const prog = createNode(NodeKind.Program, { programStmts: [decl] }, synthToken(loc));
	const ctx = createContext();
	const result = expandMacros(prog, ctx);
	assert result == prog;
}

test "expand pass is no-op when only built-in directives present" {
	const loc = makeLoc(1, 0);
	const inc = createNode(NodeKind.MacroInvocation, {
		macroName: "include", macroArgs: [mkString("foo.h", loc)], macroHasParens: true,
	}, synthToken(loc));
	const stmt = createNode(NodeKind.ExprStmt, { expr: inc }, synthToken(loc));
	const prog = createNode(NodeKind.Program, { programStmts: [stmt] }, synthToken(loc));
	const ctx = createContext();
	const result = expandMacros(prog, ctx);
	// Built-in directive isn't in registry, so hasUserMacroInvocation returns false
	assert result == prog;
}

test "isBuiltinDirective recognizes well-known names" {
	assert isBuiltinDirective("emit");
	assert isBuiltinDirective("include");
	assert !isBuiltinDirective("target");
	assert isBuiltinDirective("comptime");
	assert !isBuiltinDirective("answer");
}

// Phase D regression tests — createNodeAt preprocessing

test "preprocessMacroBody leaves a NodeKind member access for its resolved symbol" {
	const loc = makeLoc(1, 0);
	const obj = createNode(NodeKind.Identifier, { name: "NodeKind" }, synthToken(loc));
	const member = createNode(NodeKind.MemberExpr, {
		object: obj, property: "ComputedProperty", isOptional: false,
	}, synthToken(loc));
	const ret = createNode(NodeKind.ReturnStmt, { argument: member }, synthToken(loc));
	const body = createNode(NodeKind.BlockStmt, { statements: [ret] }, synthToken(loc));
	preprocessMacroBody(new MetaHandles(), body, metaTestScope(), "", []);
	const retData = (body.data as BlockStmtData).statements[0].data as ReturnStmtData;
	assert retData.argument == member;
}

test "tryRewriteCreateNodeAt converts call to ObjectLiteral" {
	const loc = makeLoc(1, 0);
	// Build: createNodeAt(NodeKind.NumberLiteral, { value: 42, isFloat: false }, x)
	const kindArg = mkNumber(NodeKind.NumberLiteral as number, loc);
	// Data: { value: 42, isFloat: false }
	const dataLit = createNode(NodeKind.ObjectLiteral, {
		properties: [mkNumber(42, loc), mkBool(false, loc)],
		keys: ["value", "isFloat"],
		keyLocations: [],
	}, synthToken(loc));
	// Loc: x (an identifier)
	const locArg = createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc));
	// The call
	const call = createNode(NodeKind.CallExpr, {
		callee: createNode(NodeKind.Identifier, { name: "createNodeAt" }, synthToken(loc)),
		arguments: [kindArg, dataLit, locArg],
		isDirectCall: true,
		resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const outer = enterMetaScope(metaTestScope(), "", [], call);
	const result = tryRewriteCreateNodeAt(call);
	leaveMetaScope(outer);
	assert result.kind == NodeKind.ObjectLiteral;
	const od = result.data as ObjectLiteralData;
	// Should have: kind, line, column, value, isFloat
	assert od.keys.length == 5;
	assert od.keys[0] == "kind";
	assert od.keys[1] == "line";
	assert od.keys[2] == "column";
	assert od.keys[3] == "value";
	assert od.keys[4] == "isFloat";
}

test "tryRewriteCreateNodeAt strips x.location to x" {
	const loc = makeLoc(1, 0);
	// createNodeAt(0, {}, x.location)
	const kindArg = mkNumber(0, loc);
	const dataLit = createNode(NodeKind.ObjectLiteral, {
		properties: [], keys: [], keyLocations: [],
	}, synthToken(loc));
	const xIdent = createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc));
	const xDotLoc = createNode(NodeKind.MemberExpr, {
		object: xIdent, property: "location", isOptional: false,
	}, synthToken(loc));
	const call = createNode(NodeKind.CallExpr, {
		callee: createNode(NodeKind.Identifier, { name: "createNodeAt" }, synthToken(loc)),
		arguments: [kindArg, dataLit, xDotLoc],
		isDirectCall: true,
		resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const outer = enterMetaScope(metaTestScope(), "", [], call);
	const result = tryRewriteCreateNodeAt(call);
	leaveMetaScope(outer);
	assert result.kind == NodeKind.ObjectLiteral;
	const od = result.data as ObjectLiteralData;
	// line field should be MemberExpr accessing `x.line` (not `x.location.line`)
	const lineField = od.properties[1];
	assert lineField.kind == NodeKind.MemberExpr;
	const lineMember = lineField.data as MemberExprData;
	assert lineMember.property == "line";
	assert lineMember.object.kind == NodeKind.Identifier;
	assert (lineMember.object.data as IdentifierData).name == "x";
}

test "tryRewriteCreateNodeAt gives the line and the column read each its own location operand" {
	const loc = makeLoc(1, 0);
	const xIdent = createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc));
	const xDotLoc = createNode(NodeKind.MemberExpr, {
		object: xIdent, property: "location", isOptional: false,
	}, synthToken(loc));
	const call = createNode(NodeKind.CallExpr, {
		callee: createNode(NodeKind.Identifier, { name: "createNodeAt" }, synthToken(loc)),
		arguments: [mkNumber(0, loc), createNode(NodeKind.ObjectLiteral, { properties: [], keys: [], keyLocations: [] }, synthToken(loc)), xDotLoc],
		isDirectCall: true,
		resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const outer = enterMetaScope(metaTestScope(), "", [], call);
	const result = tryRewriteCreateNodeAt(call);
	leaveMetaScope(outer);
	const od = result.data as ObjectLiteralData;
	const lineRoot = (od.properties[1].data as MemberExprData).object;
	const columnRoot = (od.properties[2].data as MemberExprData).object;
	assert lineRoot !== columnRoot;
	assert (lineRoot.data as IdentifierData).name == "x";
	assert (columnRoot.data as IdentifierData).name == "x";
}

test "tryRewriteCreateNodeAt leaves call alone when D is not ObjectLiteral" {
	const loc = makeLoc(1, 0);
	// createNodeAt(0, dataVar, x) — data is a variable, can't statically merge
	const kindArg = mkNumber(0, loc);
	const dataVar = createNode(NodeKind.Identifier, { name: "dataVar" }, synthToken(loc));
	const xIdent = createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc));
	const call = createNode(NodeKind.CallExpr, {
		callee: createNode(NodeKind.Identifier, { name: "createNodeAt" }, synthToken(loc)),
		arguments: [kindArg, dataVar, xIdent],
		isDirectCall: true,
		resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const outer = enterMetaScope(metaTestScope(), "", [], call);
	const result = tryRewriteCreateNodeAt(call);
	leaveMetaScope(outer);
	// Should be unchanged
	assert result == call;
	assert result.kind == NodeKind.CallExpr;
}

test "tryRewriteCreateNodeAt leaves a call to a user function named createNodeAt alone" {
	const loc = makeLoc(1, 0);
	const dataLit = createNode(NodeKind.ObjectLiteral, { properties: [], keys: [], keyLocations: [] }, synthToken(loc));
	const call = createNode(NodeKind.CallExpr, {
		callee: createNode(NodeKind.Identifier, { name: "createNodeAt" }, synthToken(loc)),
		arguments: [mkNumber(0, loc), dataLit, createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc))],
		isDirectCall: true,
		resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const outer = enterMetaScope(metaTestScope(BuiltinKind.None), "", [], call);
	const result = tryRewriteCreateNodeAt(call);
	leaveMetaScope(outer);
	assert result == call;
}

test "nodeToASTLiteral builds ObjectLiteral for NumberLiteral" {
	const loc = makeLoc(2, 5);
	const numNode = mkNumber(42, loc);
	const literal = nodeToASTLiteral(new MetaHandles(), numNode, loc);
	assert literal.kind == NodeKind.ObjectLiteral;
	const d = literal.data as ObjectLiteralData;
	assert d.keys.join(",") == "kind,line,column,endLine,endColumn,value";
	const valueNode = d.properties[5];
	assert valueNode.kind == NodeKind.NumberLiteral;
	assert (valueNode.data as NumberLiteralData).value == 42;
}

test "nodeToASTLiteral builds ObjectLiteral for Identifier" {
	const loc = makeLoc(1, 0);
	const idNode = createNode(NodeKind.Identifier, { name: "foo" }, synthToken(loc));
	const literal = nodeToASTLiteral(new MetaHandles(), idNode, loc);
	assert literal.kind == NodeKind.ObjectLiteral;
	const d = literal.data as ObjectLiteralData;
	assert d.keys.join(",") == "kind,line,column,endLine,endColumn,name";
}

test "nodeToASTLiteral writes the explicit type arguments of a call" {
	const loc = makeLoc(1, 0);
	const callee = createNode(NodeKind.Identifier, { name: "make" }, synthToken(loc));
	const call = createNode(NodeKind.CallExpr, {
		callee, arguments: [], isDirectCall: true, resolvedOverloadIdx: 0,
	}, synthToken(loc));
	call.typeArg = "int32";
	const d = nodeToASTLiteral(new MetaHandles(), call, loc).data as ObjectLiteralData;
	let found = "";
	for (let i = 0; i < d.keys.length; i += 1) {
		if (d.keys[i] == "typeArg") found = (d.properties[i].data as StringLiteralData).value;
	}
	assert found == "int32";
}

// Audit-fix regression tests — verify hasUserMacroInvocation detects macros
// in places that v1 originally missed (if condition, while body, for body, etc).

function defineTestMacro(ctx: CheckerContext, name: string, loc: SourceLocation): void {
	const decl = createNode(NodeKind.MacroDecl, {
		macroDeclName: name, macroDeclParams: [], macroDeclParamTypes: [], macroDeclTypeParams: "", macroDeclReturnType: "",
		macroDeclBody: createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc)),
	}, synthToken(loc));
	const sym = makeSymbol(name, SymbolKind.Macro, noneType(), false);
	ctx.outOfTree.push(decl);
	sym.declNode = decl;
	defineSymbol(ctx.table, sym);
}

test "hasUserMacroInvocation detects macro in IfStmt condition" {
	const loc = makeLoc(1, 0);
	const ctx = createContext();
	defineTestMacro(ctx, "foo", loc);
	const inv = createNode(NodeKind.MacroInvocation, { macroName: "foo", macroArgs: [], macroHasParens: false }, synthToken(loc));
	const ifNode = createNode(NodeKind.IfStmt, {
		condition: inv,
		consequent: createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc)),
		alternate: null as unknown as Node,
	}, synthToken(loc));
	assert hasUserMacroInvocation(ifNode, ctx);
}

test "hasUserMacroInvocation detects macro in WhileStmt condition" {
	const loc = makeLoc(1, 0);
	const ctx = createContext();
	defineTestMacro(ctx, "foo", loc);
	const inv = createNode(NodeKind.MacroInvocation, { macroName: "foo", macroArgs: [], macroHasParens: false }, synthToken(loc));
	const whileNode = createNode(NodeKind.WhileStmt, {
		whileCondition: inv,
		whileBody: createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc)),
		whileLabel: "",
		unrollHint: false,
	}, synthToken(loc));
	assert hasUserMacroInvocation(whileNode, ctx);
}

test "hasUserMacroInvocation detects macro in ForStmt body" {
	const loc = makeLoc(1, 0);
	const ctx = createContext();
	defineTestMacro(ctx, "foo", loc);
	const inv = createNode(NodeKind.MacroInvocation, { macroName: "foo", macroArgs: [], macroHasParens: false }, synthToken(loc));
	const stmt = createNode(NodeKind.ExprStmt, { expr: inv }, synthToken(loc));
	const body = createNode(NodeKind.BlockStmt, { statements: [stmt] }, synthToken(loc));
	const forNode = createNode(NodeKind.ForStmt, {
		forInit: null as unknown as Node,
		forCondition: null as unknown as Node,
		forUpdate: null as unknown as Node,
		forBody: body,
		forLabel: "",
		unrollHint: false,
	}, synthToken(loc));
	assert hasUserMacroInvocation(forNode, ctx);
}

test "hasUserMacroInvocation detects macro in ClassDecl body" {
	const loc = makeLoc(1, 0);
	const ctx = createContext();
	defineTestMacro(ctx, "foo", loc);
	const inv = createNode(NodeKind.MacroInvocation, { macroName: "foo", macroArgs: [], macroHasParens: false }, synthToken(loc));
	const stmt = createNode(NodeKind.ExprStmt, { expr: inv }, synthToken(loc));
	const method = createNode(NodeKind.MethodDecl, {
		methodName: "m", methodParams: [], methodParamTypes: [],
		methodBody: createNode(NodeKind.BlockStmt, { statements: [stmt] }, synthToken(loc)),
		methodIsStatic: false, methodFlags: "", methodVisibility: "", methodReturnType: "",
		methodDefaults: [], nativeName: "", nameLocation: loc,
	}, synthToken(loc));
	const cls = createNode(NodeKind.ClassDecl, {
		className: "C", classDisplayName: "C", classExtends: "", classBody: [method], nameLocation: loc, classImplements: [],
	}, synthToken(loc));
	assert hasUserMacroInvocation(cls, ctx);
}

test "hasUserMacroInvocation detects macro in DecoratedDecl decorators" {
	const loc = makeLoc(1, 0);
	const ctx = createContext();
	defineTestMacro(ctx, "myDeco", loc);
	const inv = createNode(NodeKind.MacroInvocation, { macroName: "myDeco", macroArgs: [], macroHasParens: false }, synthToken(loc));
	const inner = createNode(NodeKind.InterfaceDecl, {
		interfaceName: "X", interfaceFields: [], interfaceFieldTypes: [], interfaceExtends: [] as string[], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const dec = createNode(NodeKind.DecoratedDecl, {
		decorators: [inv], decoratedNode: inner,
	}, synthToken(loc));
	assert hasUserMacroInvocation(dec, ctx);
}

// ===== A2 — walkExpandArray SpliceMany splice mechanics =====

test "walkExpandArray flattens SpliceMany returned at array position" {
	const loc = makeLoc(1, 0);
	// Build: [VarDecl, SpliceMany([VarDecl_a, VarDecl_b]), ReturnStmt]
	// After walk: [VarDecl, VarDecl_a, VarDecl_b, ReturnStmt]
	const v0 = createNode(NodeKind.VariableDecl, {
		declName: "v0", declType: "", initializer: mkNumber(0, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const va = createNode(NodeKind.VariableDecl, {
		declName: "va", declType: "", initializer: mkNumber(1, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const vb = createNode(NodeKind.VariableDecl, {
		declName: "vb", declType: "", initializer: mkNumber(2, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const splice = createNodeAt(NodeKind.SpliceMany, { spliceNodes: [va, vb] }, loc);
	const ret = createNode(NodeKind.ReturnStmt, { argument: mkNumber(0, loc) }, synthToken(loc));
	const arr: Node[] = [v0, splice, ret];
	const ctx = createContext();
	walkExpandArray(arr, ctx, 0);
	assert arr.length == 4;
	assert (arr[0].data as VariableDeclData).declName == "v0";
	assert (arr[1].data as VariableDeclData).declName == "va";
	assert (arr[2].data as VariableDeclData).declName == "vb";
	assert arr[3].kind == NodeKind.ReturnStmt;
}

test "walkExpandArray flattens empty SpliceMany (removes the slot)" {
	const loc = makeLoc(1, 0);
	const v0 = createNode(NodeKind.VariableDecl, {
		declName: "v0", declType: "", initializer: mkNumber(0, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const splice = createNodeAt(NodeKind.SpliceMany, { spliceNodes: [] }, loc);
	const v1 = createNode(NodeKind.VariableDecl, {
		declName: "v1", declType: "", initializer: mkNumber(1, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const arr: Node[] = [v0, splice, v1];
	const ctx = createContext();
	walkExpandArray(arr, ctx, 0);
	assert arr.length == 2;
	assert (arr[0].data as VariableDeclData).declName == "v0";
	assert (arr[1].data as VariableDeclData).declName == "v1";
}

test "walkExpandArray no-op when no SpliceMany present" {
	const loc = makeLoc(1, 0);
	const v0 = createNode(NodeKind.VariableDecl, {
		declName: "v0", declType: "", initializer: mkNumber(0, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const v1 = createNode(NodeKind.VariableDecl, {
		declName: "v1", declType: "", initializer: mkNumber(1, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const arr: Node[] = [v0, v1];
	const ctx = createContext();
	walkExpandArray(arr, ctx, 0);
	assert arr.length == 2;
	assert (arr[0].data as VariableDeclData).declName == "v0";
	assert (arr[1].data as VariableDeclData).declName == "v1";
}

