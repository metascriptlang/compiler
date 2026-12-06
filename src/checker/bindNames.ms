import {
	Node, NodeKind, NodeFlag, Symbol, SymbolKind, SymbolState, Type,
	ProgramData, WhileStmtData, DoWhileStmtData, ForStmtData,
	ForOfStmtData, ForInStmtData, TryCatchStmtData, VariableDeclData, DestructuringDeclData,
	ArrayPatternData, ObjectPatternData, ObjectPatternPropData, SpreadExprData, MatchCaseData,
	IdentifierData, BlockStmtData, FunctionDeclData, ArrowFunctionData, FunctionExprData,
	EnumDeclData, ClassDeclData, MethodDeclData, ConstructorDeclData, TypeAliasDeclData, CallExprData, MemberExprData, BuiltinKind, SymbolFlag, TypeKind, DecoratedDeclData } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { inferredType } from "./types";
import { isMetaBuiltin, makeSymbol, initSymbol, lookupSymbol, lookupSymbolInDefiningScope, scopeDefining, isFrameValue, ScopeKind, hasFlag } from "./symbol";
import { CheckerContext, findExportedSymbol, macroPreludeSym, stampItem } from "./context";

class BindScope {
	names: Map<string, Symbol> = new Map<string, Symbol>();
	shadows: string[] = [];
}

export interface OutsideRead {
	node: Node;
	sym: Symbol;
}

class NameBinder {
	ctx: CheckerContext;
	scopes: BindScope[] = [];
	keys: Node[] = [];
	metaBound: Map<Node, Symbol | null> | null = null;
	metaDefiner: string = "";
	quoted: Map<Node, Symbol> | null = null;
	quoteDepth: int32 = 0;
	atDefinition: boolean = false;
	outsideReads: OutsideRead[] | null = null;

	constructor(ctx: CheckerContext) {
		this.ctx = ctx;
	}
}

function openBindScope(b: NameBinder): void {
	b.scopes.push(new BindScope());
}

function closeBindScope(b: NameBinder): void {
	b.scopes.pop();
}

function declareName(b: NameBinder, name: string, kind: SymbolKind, key: Node): Symbol | null {
	if (b.scopes.length == 0) return null;
	const scope = b.scopes[b.scopes.length - 1];
	if (scope.names.has(name)) return null;
	const sym = makeSymbol(name, kind, inferredType(), true);
	scope.names.set(name, sym);
	if (b.metaBound != null) return sym;
	b.ctx.adoptedDecls.set(key, sym);
	b.keys.push(key);
	return sym;
}

function lookupBound(b: NameBinder, name: string): Symbol | null {
	let i = b.scopes.length - 1;
	while (i >= 0) {
		const sym = b.scopes[i].names.get(name);
		if (sym != null) return sym;
		i -= 1;
	}
	return null;
}

function blockValueName(stmt: Node): string {
	return match (stmt.kind) {
		NodeKind.FunctionDecl => (stmt.data as FunctionDeclData).fnName,
		NodeKind.ClassDecl => (stmt.data as ClassDeclData).className,
		NodeKind.EnumDecl => (stmt.data as EnumDeclData).enumName,
		NodeKind.VariableDecl => (stmt.data as VariableDeclData).declName,
		NodeKind.DecoratedDecl => blockValueName((stmt.data as DecoratedDeclData).decoratedNode),
		_ => "",
	};
}

function shadowedHere(b: NameBinder, name: string): boolean {
	for (const scope of b.scopes) {
		if (scope.shadows.includes(name)) return true;
	}
	return false;
}

function returnsNever(sym: Symbol): boolean {
	const t = sym.symbolType;
	return hasFlag(sym, SymbolFlag.NoReturn) || (t != null && t.kind == TypeKind.Function && t.typeReturn != null && t.typeReturn.kind == TypeKind.Never);
}

// A binding checked ahead of its statement (`demandBindingType`) reads flow through calls not yet
// checked, so a call to a function that never returns is bound here, as a variable read is.
function bindNeverCallee(b: NameBinder, callee: Node | null): void {
	if (callee == null || callee.kind != NodeKind.Identifier || callee.flags.has(NodeFlag.BoundSym)) return;
	const name = (callee.data as IdentifierData).name;
	if (lookupBound(b, name) != null || shadowedHere(b, name)) return;
	const sym = lookupSymbol(b.ctx.table, name);
	if (sym == null || sym.symbolKind != SymbolKind.Function || sym.overloads.length > 0 || !returnsNever(sym)) return;
	callee.resolvedSym = sym;
	b.ctx.boundIdents.set(callee, sym);
	b.keys.push(callee);
}

function boundUnlessLeftToPreludes(b: NameBinder, name: string): Symbol | null {
	const scope = scopeDefining(b.ctx.table, b.metaDefiner, name);
	if (scope == null) return null;
	const sym = lookupSymbolInDefiningScope(b.ctx.table, b.metaDefiner, name);
	return scope.scopeKind == ScopeKind.Global && !isMetaBuiltin(sym.builtinKind) ? null : sym;
}

function writtenSymbol(b: NameBinder, name: string): Symbol | null {
	const sym = lookupSymbolInDefiningScope(b.ctx.table, b.metaDefiner, name);
	return sym == null || isMetaBuiltin(sym.builtinKind) || isFrameValue(sym) ? null : sym;
}

function bindIdentifier(b: NameBinder, node: Node): void {
	if (node.flags.has(NodeFlag.BoundSym)) {
		if (b.metaBound != null) b.metaBound.set(node, node.resolvedSym);
		return;
	}
	if (node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.EnumMember) return;
	const name = (node.data as IdentifierData).name;
	const local = lookupBound(b, name);
	if (b.atDefinition) {
		const sym = local != null ? null : lookupSymbol(b.ctx.table, name);
		if (sym != null && !isFrameValue(sym)) {
			node.resolvedSym = sym;
			node.flags = node.flags.incl(NodeFlag.BoundSym);
		}
		return;
	}
	if (b.metaBound != null) {
		const outer = local != null ? local : boundUnlessLeftToPreludes(b, name);
		b.metaBound.set(node, outer);
		if (local == null) noteOutsideRead(b, node, name);
		if (local == null && b.quoted != null && b.quoteDepth > 0) {
			const written = writtenSymbol(b, name);
			if (written != null) b.quoted.set(node, written);
		}
		return;
	}
	if (local != null) {
		node.resolvedSym = local;
		b.ctx.boundIdents.set(node, local);
		b.keys.push(node);
		return;
	}
	const outer = lookupSymbol(b.ctx.table, name);
	if (outer != null && (outer.symbolKind == SymbolKind.Variable || outer.symbolKind == SymbolKind.Parameter)) {
		node.resolvedSym = outer;
	} else if (node.resolvedSym != null
			&& (node.resolvedSym.symbolKind == SymbolKind.Variable || node.resolvedSym.symbolKind == SymbolKind.Parameter)) {
		node.resolvedSym = null;
	}
}

function bindPatternElement(b: NameBinder, elem: Node, skipUnderscore: boolean): void {
	if (elem.kind == NodeKind.ArrayPattern || elem.kind == NodeKind.ObjectPattern) {
		bindPattern(b, elem);
		return;
	}
	if (elem.kind != NodeKind.Identifier) return;
	const name = (elem.data as IdentifierData).name;
	if (skipUnderscore && name == "_") return;
	declareName(b, name, SymbolKind.Variable, elem);
}

function bindPattern(b: NameBinder, pattern: Node): void {
	if (pattern.kind == NodeKind.ArrayPattern) {
		const apd = pattern.data as ArrayPatternData;
		let i = 0;
		while (i < apd.patternElements.length) {
			const elem = apd.patternElements[i];
			if (i < apd.patternDefaults.length && apd.patternDefaults[i] != null) bindNode(b, apd.patternDefaults[i]);
			if (elem.kind == NodeKind.SpreadExpr) {
				bindPatternElement(b, (elem.data as SpreadExprData).spreadArg, true);
			} else {
				bindPatternElement(b, elem, true);
			}
			i += 1;
		}
	} else if (pattern.kind == NodeKind.ObjectPattern) {
		const opd = pattern.data as ObjectPatternData;
		for (const prop of opd.patternProps) {
			if (prop.kind == NodeKind.SpreadExpr) {
				bindPatternElement(b, (prop.data as SpreadExprData).spreadArg, true);
			} else if (prop.kind == NodeKind.ObjectPatternProp) {
				const p = prop.data as ObjectPatternPropData;
				if (p.propDefault != null) bindNode(b, p.propDefault);
				if (p.propAlias != null) bindPatternElement(b, p.propAlias, false);
			}
		}
	}
}

function patternNames(pattern: Node, out: string[]): void {
	if (pattern.kind == NodeKind.ArrayPattern) {
		for (const elem of (pattern.data as ArrayPatternData).patternElements) {
			const target = elem.kind == NodeKind.SpreadExpr ? (elem.data as SpreadExprData).spreadArg : elem;
			if (target.kind == NodeKind.Identifier && (target.data as IdentifierData).name != "_") out.push((target.data as IdentifierData).name);
			else if (target.kind == NodeKind.ArrayPattern || target.kind == NodeKind.ObjectPattern) patternNames(target, out);
		}
	} else if (pattern.kind == NodeKind.ObjectPattern) {
		for (const prop of (pattern.data as ObjectPatternData).patternProps) {
			if (prop.kind == NodeKind.SpreadExpr) {
				const arg = (prop.data as SpreadExprData).spreadArg;
				if (arg.kind == NodeKind.Identifier) out.push((arg.data as IdentifierData).name);
			} else if (prop.kind == NodeKind.ObjectPatternProp) {
				const alias = (prop.data as ObjectPatternPropData).propAlias;
				if (alias != null && alias.kind == NodeKind.Identifier) out.push((alias.data as IdentifierData).name);
				else if (alias != null && (alias.kind == NodeKind.ArrayPattern || alias.kind == NodeKind.ObjectPattern)) patternNames(alias, out);
			}
		}
	}
}

export function declaredNames(node: Node | null, out: string[]): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.VariableDecl => out.push((node.data as VariableDeclData).declName),
		NodeKind.DestructuringDecl => patternNames((node.data as DestructuringDeclData).destrPattern, out),
		NodeKind.FunctionDecl => out.push((node.data as FunctionDeclData).fnName),
		NodeKind.ClassDecl => out.push((node.data as ClassDeclData).className),
		NodeKind.EnumDecl => out.push((node.data as EnumDeclData).enumName),
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			if (d.forOfPattern != null) patternNames(d.forOfPattern, out);
			else out.push(d.forOfBinding);
		},
		NodeKind.ForInStmt => out.push((node.data as ForInStmtData).forInBinding),
		NodeKind.ForStmt => declaredNames((node.data as ForStmtData).forInit, out),
		_ => {},
	};
}

function bindBlockLike(b: NameBinder, node: Node): void {
	openBindScope(b);
	if (b.metaBound == null && node.kind == NodeKind.BlockStmt) {
		const scope = b.scopes[b.scopes.length - 1];
		for (const stmt of (node.data as BlockStmtData).statements) {
			const name = blockValueName(stmt);
			if (name != "") scope.shadows.push(name);
		}
	}
	if (b.metaBound != null && node.kind == NodeKind.BlockStmt) {
		for (const stmt of (node.data as BlockStmtData).statements) {
			match (stmt.kind) {
				NodeKind.FunctionDecl => declareName(b, (stmt.data as FunctionDeclData).fnName, SymbolKind.Function, stmt),
				NodeKind.EnumDecl => declareName(b, (stmt.data as EnumDeclData).enumName, SymbolKind.Enum, stmt),
				NodeKind.ClassDecl => declareName(b, (stmt.data as ClassDeclData).className, SymbolKind.Class, stmt),
				NodeKind.TypeAliasDecl => declareName(b, (stmt.data as TypeAliasDeclData).aliasName, SymbolKind.TypeAlias, stmt),
				_ => {},
			};
		}
	}
	forEachChild(node, (child: Node): void => { bindNode(b, child); });
	closeBindScope(b);
}

function bindNode(b: NameBinder, node: Node): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.Identifier => bindIdentifier(b, node),
		NodeKind.MemberExpr => {
			const d = node.data as MemberExprData;
			bindNode(b, d.object);
			if (b.metaBound != null) {
				const owner = b.metaBound.get(d.object);
				const exported = owner != null && owner.symbolKind == SymbolKind.Module ? findExportedSymbol(b.ctx.exportRegistry, owner.modulePath, d.property) : null;
				b.metaBound.set(node, exported != null ? exported.sym : null);
			}
		},
		NodeKind.BlockStmt => bindBlockLike(b, node),
		NodeKind.CallExpr => {
			if (b.metaBound == null && !b.atDefinition) bindNeverCallee(b, (node.data as CallExprData).callee);
			forEachChild(node, (child: Node): void => { bindNode(b, child); });
		},
		NodeKind.FunctionDecl | NodeKind.ArrowFunction | NodeKind.FunctionExpr => {
			if (b.metaBound != null) bindNestedMetaBody(b, node);
		},
		NodeKind.QuoteExpr => {
			if (b.metaBound != null) {
				b.quoteDepth += 1;
				forEachChild(node, (child: Node): void => { bindNode(b, child); });
				b.quoteDepth -= 1;
			}
		},
		NodeKind.ClassDecl | NodeKind.ActorDecl => {
			if (b.quoteDepth > 0) forEachChild(node, (child: Node): void => { bindNode(b, child); });
		},
		NodeKind.MethodDecl | NodeKind.ConstructorDecl => {
			if (b.quoteDepth > 0) bindNestedMetaBody(b, node);
		},
		NodeKind.MacroDecl | NodeKind.ComptimeBlock => {},
		NodeKind.JSXElement => {
			if (node.typeExpr != null && lookupBound(b, (node.typeExpr.data as IdentifierData).name) == null) noteOutsideRead(b, node, (node.typeExpr.data as IdentifierData).name);
			forEachChild(node, (child: Node): void => { bindNode(b, child); });
		},
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			bindNode(b, d.initializer);
			if (b.scopes.length > 0) declareName(b, d.declName, SymbolKind.Variable, node);
		},
		NodeKind.DestructuringDecl => {
			const d = node.data as DestructuringDeclData;
			bindNode(b, d.destrInit);
			bindPattern(b, d.destrPattern);
		},
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			bindNode(b, d.forOfIterable);
			openBindScope(b);
			if (d.forOfPattern != null) {
				bindPattern(b, d.forOfPattern);
			} else {
				declareName(b, d.forOfBinding, SymbolKind.Variable, node);
			}
			bindNode(b, d.forOfBody);
			closeBindScope(b);
		},
		NodeKind.ForInStmt => {
			const d = node.data as ForInStmtData;
			bindNode(b, d.forInObject);
			openBindScope(b);
			declareName(b, d.forInBinding, SymbolKind.Variable, node);
			bindNode(b, d.forInBody);
			closeBindScope(b);
		},
		NodeKind.ForStmt | NodeKind.WhileStmt | NodeKind.DoWhileStmt => bindLoop(b, node),
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			bindNode(b, d.tryBody);
			if (d.catchBody != null) {
				openBindScope(b);
				if (d.catchName != "") declareName(b, d.catchName, SymbolKind.Variable, node);
				bindNode(b, d.catchBody);
				closeBindScope(b);
			}
			bindNode(b, d.finallyBody);
		},
		NodeKind.MatchCase => {
			const d = node.data as MatchCaseData;
			for (const p of d.casePatterns) {
				if (p.kind != NodeKind.Identifier) bindNode(b, p);
			}
			if (d.caseGuard != null) bindNode(b, d.caseGuard);
			bindNode(b, d.caseBody);
		},
		_ => forEachChild(node, (child: Node): void => { bindNode(b, child); }),
	};
}

function bindLoop(b: NameBinder, node: Node): void {
	if (node.kind == NodeKind.WhileStmt) {
		const d = node.data as WhileStmtData;
		bindNode(b, d.whileCondition);
		openBindScope(b);
		bindNode(b, d.whileBody);
		closeBindScope(b);
	} else if (node.kind == NodeKind.DoWhileStmt) {
		const d = node.data as DoWhileStmtData;
		openBindScope(b);
		bindNode(b, d.doBody);
		closeBindScope(b);
		bindNode(b, d.doCondition);
	} else {
		const d = node.data as ForStmtData;
		openBindScope(b);
		bindNode(b, d.forInit);
		bindNode(b, d.forCondition);
		bindNode(b, d.forUpdate);
		bindNode(b, d.forBody);
		closeBindScope(b);
	}
}

function bindNestedMetaBody(b: NameBinder, node: Node): void {
	let params: string[] = [];
	let body: Node | null = null;
	match (node.kind) {
		NodeKind.FunctionDecl => {
			params = (node.data as FunctionDeclData).params;
			body = (node.data as FunctionDeclData).fnBody;
		},
		NodeKind.ArrowFunction => {
			params = (node.data as ArrowFunctionData).arrowParams;
			body = (node.data as ArrowFunctionData).arrowBody;
		},
		NodeKind.FunctionExpr => {
			params = (node.data as FunctionExprData).funcExprParams;
			body = (node.data as FunctionExprData).funcExprBody;
		},
		NodeKind.MethodDecl => {
			params = (node.data as MethodDeclData).methodParams;
			body = (node.data as MethodDeclData).methodBody;
		},
		NodeKind.ConstructorDecl => {
			params = (node.data as ConstructorDeclData).ctorParams;
			body = (node.data as ConstructorDeclData).ctorBody;
		},
		_ => {},
	};
	openBindScope(b);
	for (const p of params) declareName(b, p, SymbolKind.Parameter, node);
	if (body != null) bindNode(b, body);
	closeBindScope(b);
}

function newBinder(ctx: CheckerContext): NameBinder {
	return new NameBinder(ctx);
}

export function bindContainerNames(ctx: CheckerContext, params: string[], body: Node): Node[] {
	const b = newBinder(ctx);
	openBindScope(b);
	const paramSyms: Symbol[] = [];
	for (const p of params) {
		const sym = makeSymbol(p, SymbolKind.Parameter, inferredType(), false);
		if (!b.scopes[0].names.has(p)) b.scopes[0].names.set(p, sym);
		paramSyms.push(sym);
	}
	ctx.adoptedParams.set(body, paramSyms);
	b.keys.push(body);
	bindNode(b, body);
	return b.keys;
}

export function metaIntrinsicOf(ctx: CheckerContext, bound: Map<Node, Symbol | null>, callee: Node): BuiltinKind {
	const sym = bound.get(callee);
	if (sym != null) return sym.builtinKind;
	if (callee.kind != NodeKind.Identifier) return BuiltinKind.None;
	return macroPreludeSym(ctx, (callee.data as IdentifierData).name)?.builtinKind ?? BuiltinKind.None;
}

export function bindMetaBodyNames(ctx: CheckerContext, definer: string, params: string[], body: Node, quoted: Map<Node, Symbol>): Map<Node, Symbol | null> {
	const b = newBinder(ctx);
	const bound = new Map<Node, Symbol | null>();
	b.metaBound = bound;
	b.quoted = quoted;
	b.metaDefiner = definer;
	openBindScope(b);
	for (const p of params) declareName(b, p, SymbolKind.Parameter, body);
	bindNode(b, body);
	return bound;
}

export function bindTemplateBodyNames(ctx: CheckerContext, params: string[], body: Node): void {
	const b = newBinder(ctx);
	b.metaBound = new Map<Node, Symbol | null>();
	b.atDefinition = true;
	openBindScope(b);
	for (const p of params) declareName(b, p, SymbolKind.Parameter, body);
	bindNode(b, body);
}

export function genericBodyOutsideReads(ctx: CheckerContext, params: string[], body: Node): OutsideRead[] {
	const b = newBinder(ctx);
	b.metaBound = new Map<Node, Symbol | null>();
	b.outsideReads = [];
	openBindScope(b);
	for (const p of params) declareName(b, p, SymbolKind.Parameter, body);
	bindNode(b, body);
	return b.outsideReads;
}

function noteOutsideRead(b: NameBinder, node: Node, name: string): void {
	if (b.outsideReads == null) return;
	const sym = lookupSymbol(b.ctx.table, name);
	if (sym != null) b.outsideReads.push({ node, sym });
}

export function bindModuleNames(ctx: CheckerContext, program: Node): Node[] {
	const b = newBinder(ctx);
	const d = program.data as ProgramData;
	for (const stmt of d.programStmts) bindNode(b, stmt);
	return b.keys;
}

export function releaseNames(ctx: CheckerContext, keys: Node[]): void {
	for (const key of keys) {
		ctx.adoptedDecls.delete(key);
		ctx.adoptedParams.delete(key);
		ctx.boundIdents.delete(key);
	}
}

export function paramSymbol(ctx: CheckerContext, body: Node, index: int32, name: string, kind: SymbolKind, symType: Type | null): Symbol {
	const bound = ctx.adoptedParams.get(body);
	const sym = bound != null && index < bound.length ? bound[index] : makeSymbol(name, kind, symType, false);
	if (bound != null && index < bound.length) initSymbol(sym, name, kind, symType, false, SymbolState.Hollow);
	stampItem(ctx, sym);
	return sym;
}
