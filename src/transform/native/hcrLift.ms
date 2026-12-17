import {
	Node, NodeKind, SourceLocation, createNode, DeclKind, SymbolKind, SymbolFlag,
	ProgramData, VariableDeclData, ExportDeclData, DecoratedDeclData, ExprStmtData, BinaryExprData,
	MacroInvocationData, Symbol, Type, TypeKind, noFieldDecorators, ClassDeclData, ActorDeclData, PropertyDeclData, BlockStmtData,
} from "../../ast/node";
import { spelled, createPtr, createStruct, booleanType, int32Type, voidType, isUnresolvedType } from "../../checker/types";
import { makeSymbol, setFlag, hasFlag } from "../../checker/symbol";
import { constantLiteralOf } from "../../checker/constFold";
import { skipConvDfa } from "../../analyzer/alias";
import { hcrVariableKey } from "../../compiler/hcrAbi";
import { mangledGlobalName, buildModuleNameRoots, staticFieldCName } from "../../codegen/c/names";
import { cStringLiteral } from "../../codegen/c/literals";
import { TransformContext, reportTransformError, stampLoweredSym, keepOutOfTree } from "../context";
import { CheckerContext } from "../../checker/context";
import { walkNode } from "../walker";
import {
	makeIdentResolved, makeTypedIdent, makeHiddenDeref, makeMember, makeBinary, makeUnary, makeExprStmt,
	makeVarDecl, makeIf, makeBlock, makeCall, makeTypedIdentResolved, compilerProc, syntheticToken,
} from "../util";

interface HcrGlobal {
	sym: Symbol;
	declType: Type;
	storageType: Type;
	initNode: Node;
	cName: string;
	sourceName: string;
	key: string;
	pointer: Symbol;
	fresh: Symbol;
	literalAlias: boolean;
	threadCell: string;
}

export function liftHcrState(program: Node, ctx: TransformContext, moduleId: string): Node {
	if (program == null || program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const loc = program.location;
	const globals: HcrGlobal[] = [];
	const bySymbol = new HashMap<Symbol, HcrGlobal>();
	const first = makeHcrSymbol(ctx, "_ms_hcr_first", booleanType());
	const firstDecl = makeHcrVariableDecl(first, loc);
	const result: Node[] = [
		makeEmitStmt("/*INCLUDESECTION*/#include \"runtime/hcr.h\"", loc),
		firstDecl,
		makeEmitStmt(`/*DATINITSECTION*/  _ms_hcr_first = msHcrModuleBegin(${cStringLiteral(moduleId)});`, loc),
	];
	const kept: Node[] = [];
	const extracted: (HcrGlobal | null)[] = [];
	const statics: HcrGlobal[][] = [];
	for (const stmt of pd.programStmts) {
		const g = extractGlobal(stmt, ctx, globals.length as int32);
		extracted.push(g);
		if (g != null) {
			globals.push(g);
			bySymbol.set(g.sym, g);
		}
		const fields = g == null ? extractStaticFields(stmt, ctx, globals.length as int32) : [];
		statics.push(fields);
		for (const field of fields) {
			globals.push(field);
			bySymbol.set(field.sym, field);
		}
	}
	const flagged = flaggedBindings(globals, bySymbol, ctx);
	const pieces: HcrPiece[][] = [];
	for (let i = 0; i < pd.programStmts.length; i += 1) {
		const stmt = pd.programStmts[i];
		const g = extracted[i];
		const out: HcrPiece[] = [];
		pieces.push(out);
		if (g == null) {
			const set = initFlagSet(stmt);
			if (set != null) {
				const binding = flagged.get(set);
				out.push(binding == null || binding.literalAlias ? always(stmt) : guarded(stmt, [binding.fresh]));
				continue;
			}
			const field = staticFieldSet(stmt, bySymbol);
			if (field != null) {
				out.push(guarded(stmt, [field.fresh]));
				continue;
			}
			out.push(isDeclarationOrEmit(stmt) ? { node: stmt, guards: [], runs: false } : guarded(stmt, [first]));
			for (const field of statics[i]) {
				registerGlobal(result, field, moduleId, stmt.location);
				if (field.initNode != null) out.push(initGlobal(field, stmt.location));
			}
			continue;
		}
		registerGlobal(result, g, moduleId, stmt.location);
		const binding = flagged.get(g.sym);
		if (binding != null) {
			out.push(followCell(g, binding, stmt.location));
		} else if (g.initNode != null) {
			out.push(initGlobal(g, stmt.location));
		}
	}
	const lastRead = statementTempReads(pd.programStmts);
	for (let i = 0; i < pd.programStmts.length; i += 1) {
		if (statementTemp(pd.programStmts[i]) == null) {
			for (const piece of pieces[i]) kept.push(piece.node);
			continue;
		}
		const body: Node[] = [];
		const guards: Symbol[] = [];
		let unconditional = false;
		let end = i;
		let k = i;
		while (k <= end && k < pd.programStmts.length) {
			const temp = statementTemp(pd.programStmts[k]);
			if (temp != null) {
				const read = lastRead.get(temp);
				if (read != null && read > end) end = read;
				body.push(pd.programStmts[k]);
			} else {
				for (const piece of pieces[k]) {
					if (!piece.runs) {
						kept.push(piece.node);
						continue;
					}
					body.push(piece.node);
					if (piece.guards.length == 0) unconditional = true;
					for (const guard of piece.guards) if (!guards.includes(guard)) guards.push(guard);
				}
			}
			k += 1;
		}
		const loc = pd.programStmts[i].location;
		if (unconditional) {
			kept.push(makeBlock(body, loc));
		} else {
			if (guards.length == 0) guards.push(first);
			let cond = makeIdentResolved(guards[0], loc);
			for (let j = 1; j < guards.length; j += 1) cond = makeBinary(cond, "||", makeIdentResolved(guards[j], loc), loc);
			kept.push(makeIf(cond, makeBlock(body, loc), null, loc));
		}
		i = k - 1;
	}
	let entries = "";
	let names = "";
	for (const g of globals) {
		entries = entries + `${cStringLiteral(g.cName)}, ${cStringLiteral(g.key)}, `;
		names = names + `${cStringLiteral(g.cName)}, ${cStringLiteral(g.sourceName)}, `;
	}
	result.push(makeEmitStmt(
		`MS_HCR_EXPORT const char* const* HcrVariables000(void) { static const char* const variables[] = { ${entries}NULL }; return variables; }`,
		loc,
	));
	result.push(makeEmitStmt(
		`MS_HCR_EXPORT const char* const* HcrVariableNames000(void) { static const char* const names[] = { ${names}NULL }; return names; }`,
		loc,
	));
	const voidPointer = createPtr(voidType());
	for (const stmt of kept) result.push(rewriteGlobalRefs(stmt, bySymbol, voidPointer, ctx));
	pd.programStmts = result;
	return program;
}

function registerGlobal(result: Node[], g: HcrGlobal, moduleId: string, loc: SourceLocation): void {
	result.push(hcrStorageDecl(g.storageType, loc));
	if (g.threadCell != "") {
		result.push(makeEmitStmt(`/*VARSECTION*/static MsHcrCell* ${g.threadCell};`, loc));
		result.push(makeEmitStmt(
			`/*DATINITSECTION*/  ${g.threadCell} = msHcrBindThreadVariable(${cStringLiteral(moduleId)}, ${cStringLiteral(g.cName)}, ${cStringLiteral(g.key)});`,
			loc,
		));
		return;
	}
	result.push(makeHcrVariableDecl(g.pointer, loc));
	result.push(makeHcrVariableDecl(g.fresh, loc));
	result.push(makeEmitStmt(
		`/*DATINITSECTION*/  ${g.fresh.nativeName} = msHcrRegisterVariable(${cStringLiteral(moduleId)}, ${cStringLiteral(g.cName)}, ${cStringLiteral(g.key)}, sizeof(*${g.pointer.nativeName}), (void**)&${g.pointer.nativeName});`,
		loc,
	));
}

struct HcrPiece {
	node: Node;
	guards: Symbol[];
	runs: boolean;
}

function always(node: Node): HcrPiece {
	return { node, guards: [], runs: true };
}

function guarded(stmt: Node, guards: Symbol[]): HcrPiece {
	let cond = makeIdentResolved(guards[0], stmt.location);
	for (let i = 1; i < guards.length; i += 1) cond = makeBinary(cond, "||", makeIdentResolved(guards[i], stmt.location), stmt.location);
	return { node: makeIf(cond, makeBlock([stmt], stmt.location), null, stmt.location), guards, runs: true };
}

function initGlobal(g: HcrGlobal, loc: SourceLocation): HcrPiece {
	const lhs = makeIdentResolved(g.sym, loc);
	lhs.nodeType = g.declType;
	const assign = makeBinary(lhs, "=", g.initNode, loc);
	assign.nodeType = g.declType;
	const init = makeExprStmt(assign, loc);
	return g.literalAlias ? always(init) : guarded(init, [g.fresh]);
}

function statementTemp(stmt: Node): Symbol | null {
	if (stmt.kind != NodeKind.VariableDecl) return null;
	const sym = stmt.resolvedSym;
	if (sym == null || hasFlag(sym, SymbolFlag.Global)) return null;
	return sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Temp ? sym : null;
}

function statementTempReads(stmts: Node[]): HashMap<Symbol, int32> {
	const temps = new HashSet<Symbol>();
	for (const stmt of stmts) {
		const temp = statementTemp(stmt);
		if (temp != null) temps.add(temp);
	}
	const lastRead = new HashMap<Symbol, int32>();
	for (let i = 0; i < stmts.length; i += 1) {
		const at = i as int32;
		walkNode(stmts[i], (n: Node): Node => {
			if (n.kind == NodeKind.Identifier && n.resolvedSym != null && temps.has(n.resolvedSym)) lastRead.set(n.resolvedSym, at);
			return n;
		});
	}
	return lastRead;
}

function flaggedBindings(globals: HcrGlobal[], bySymbol: HashMap<Symbol, HcrGlobal>, ctx: TransformContext): HashMap<Symbol, HcrGlobal> {
	const flagged = new HashMap<Symbol, HcrGlobal>();
	for (const g of globals) {
		const flag = ctx.tdzFlags.get(g.sym);
		if (flag != null && bySymbol.has(flag)) flagged.set(flag, g);
	}
	return flagged;
}

function initFlagSet(stmt: Node): Symbol | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const expr = (stmt.data as ExprStmtData).expr;
	if (expr == null || expr.kind != NodeKind.BinaryExpr || (expr.data as BinaryExprData).operator != "=") return null;
	const target = (expr.data as BinaryExprData).left;
	if (target.kind != NodeKind.Identifier || target.resolvedSym == null) return null;
	return hasFlag(target.resolvedSym, SymbolFlag.InitFlag) ? target.resolvedSym : null;
}

function followCell(flag: HcrGlobal, binding: HcrGlobal, loc: SourceLocation): HcrPiece {
	const lhs = makeIdentResolved(flag.sym, loc);
	lhs.nodeType = flag.declType;
	const assign = makeBinary(lhs, "=", makeUnary("!", makeIdentResolved(binding.fresh, loc), loc), loc);
	assign.nodeType = flag.declType;
	return guarded(makeExprStmt(assign, loc), [flag.fresh, binding.fresh]);
}

function unwrapDeclaration(node: Node): Node {
	let n = node;
	while (n != null) {
		if (n.kind == NodeKind.ExportDecl) {
			n = (n.data as ExportDeclData).exportedDecl;
		} else if (n.kind == NodeKind.DecoratedDecl) {
			n = (n.data as DecoratedDeclData).decoratedNode;
		} else {
			return n;
		}
	}
	return null as unknown as Node;
}

function extractGlobal(stmt: Node, ctx: TransformContext, index: int32): HcrGlobal {
	const node = unwrapDeclaration(stmt);
	if (node == null || node.kind != NodeKind.VariableDecl || statementTemp(stmt) != null) return null as unknown as HcrGlobal;
	const d = node.data as VariableDeclData;

	const sym = node.resolvedSym;
	if (sym == null) {
		reportTransformError(ctx, `internal: HCR state lifting met module variable '${d.declName}' without a symbol`, node.location);
		return null as unknown as HcrGlobal;
	}
	const t = node.nodeType != null ? node.nodeType : sym.symbolType;
	if (t == null || t.kind == TypeKind.None || isUnresolvedType(t)
			|| sym.symbolType == null || sym.symbolType.kind == TypeKind.None || isUnresolvedType(sym.symbolType)) {
		reportTransformError(ctx, `internal: HCR state lifting met module variable '${d.declName}' without a resolved type`, node.location);
		return null as unknown as HcrGlobal;
	}
	return makeHcrGlobal(ctx, index, sym, t, d.initializer, mangledGlobalName(buildModuleNameRoots(), sym, d.declName), d.declName,
		d.declKind == DeclKind.Const && isLiteralAlias(d.initializer));
}

function makeHcrGlobal(ctx: TransformContext, index: int32, sym: Symbol, t: Type, initNode: Node, cName: string, sourceName: string, literalAlias: boolean): HcrGlobal {
	const storageType = spelled(createStruct(`_ms_hcr_value${index}`, ["value"], [t], true));
	const pointer = makeHcrSymbol(ctx, `_ms_hcr_v${index}`, createPtr(storageType));
	setFlag(pointer, SymbolFlag.HcrCell);
	const fresh = makeHcrSymbol(ctx, `_ms_hcr_new${index}`, booleanType());
	const threadCell = hasFlag(sym, SymbolFlag.ThreadLocal) ? `_ms_hcr_t${index}` : "";
	return { sym, declType: t, storageType, initNode, cName, sourceName, key: hcrVariableKey(sym), pointer, fresh, literalAlias, threadCell };
}

function extractStaticFields(stmt: Node, ctx: TransformContext, index: int32): HcrGlobal[] {
	const fields: HcrGlobal[] = [];
	const node = unwrapDeclaration(stmt);
	if (node == null) return fields;
	let body: Node[] = [];
	if (node.kind == NodeKind.ClassDecl) {
		body = (node.data as ClassDeclData).classBody;
	} else if (node.kind == NodeKind.ActorDecl) {
		body = (node.data as ActorDeclData).actorBody;
	} else {
		return fields;
	}
	let write: int32 = 0;
	for (let read: int32 = 0; read < body.length; read += 1) {
		const member = unwrapDeclaration(body[read]);
		if (member == null || member.kind != NodeKind.PropertyDecl || !(member.data as PropertyDeclData).propIsStatic) {
			body[write] = body[read];
			write += 1;
			continue;
		}
		const d = member.data as PropertyDeclData;
		const sym = member.resolvedSym;
		const t = member.nodeType != null ? member.nodeType : sym != null ? sym.symbolType : null;
		if (sym == null || t == null || t.kind == TypeKind.None || isUnresolvedType(t)) {
			reportTransformError(ctx, `internal: HCR state lifting met static field '${d.propName}' without a symbol or a resolved type`, member.location);
			continue;
		}
		const literalAlias = d.propIsReadonly && isLiteralAlias(d.propInitializer);
		fields.push(makeHcrGlobal(ctx, index + fields.length, sym, t, d.propInitializer, staticFieldCName(buildModuleNameRoots(), sym), sym.name, literalAlias));
		keepOutOfTree(ctx, body[read]);
	}
	body.shrink(write);
	return fields;
}

function staticFieldSet(stmt: Node, globals: HashMap<Symbol, HcrGlobal>): HcrGlobal | null {
	let s = stmt;
	if (s.kind == NodeKind.BlockStmt) {
		const inner = (s.data as BlockStmtData).statements;
		if (inner.length != 1) return null;
		s = inner[0];
	}
	if (s.kind != NodeKind.ExprStmt) return null;
	const expr = (s.data as ExprStmtData).expr;
	if (expr == null || expr.kind != NodeKind.BinaryExpr || (expr.data as BinaryExprData).operator != "=") return null;
	const target = (expr.data as BinaryExprData).left;
	if (target.kind != NodeKind.MemberExpr || target.resolvedSym == null || !hasFlag(target.resolvedSym, SymbolFlag.Static)) return null;
	const g = globals.get(target.resolvedSym);
	return g != null ? g : null;
}

export function isLiteralAlias(initializer: Node): boolean {
	return initializer != null && (constantLiteralOf(initializer, 0) != null || isStringLiteralAlias(initializer, 0));
}

function isStringLiteralAlias(initializer: Node, depth: int32): boolean {
	if (initializer == null || depth > 64) return false;
	const literal = skipConvDfa(initializer);
	if (literal.kind == NodeKind.StringLiteral || literal.kind == NodeKind.NullLiteral) return true;
	if (literal.kind != NodeKind.Identifier || literal.resolvedSym == null) return false;
	const sym = literal.resolvedSym;
	if (sym.symbolKind != SymbolKind.Variable || sym.symFlags.has(SymbolFlag.Mutable)) return false;
	const decl = unwrapDeclaration(sym.declNode);
	if (decl == null || decl.kind != NodeKind.VariableDecl) return false;
	const d = decl.data as VariableDeclData;
	return d.declKind == DeclKind.Const && isStringLiteralAlias(d.initializer, depth + 1);
}

function makeHcrSymbol(ctx: TransformContext, name: string, t: Type): Symbol {
	const sym = stampLoweredSym(ctx, makeSymbol(name, SymbolKind.Variable, t, true));
	sym.nativeName = name;
	setFlag(sym, SymbolFlag.Global);
	setFlag(sym, SymbolFlag.Used);
	setFlag(sym, SymbolFlag.Cursor);
	return sym;
}


function makeHcrVariableDecl(sym: Symbol, loc: SourceLocation): Node {
	const decl = makeVarDecl(sym.name, null as unknown as Node, DeclKind.Let, loc);
	decl.resolvedSym = sym;
	decl.nodeType = sym.symbolType;
	return decl;
}

function rewriteGlobalRefs(node: Node, globals: HashMap<Symbol, HcrGlobal>, voidPointer: Type, ctx: TransformContext): Node {
	return walkNode(node, (n: Node): Node => {
		if ((n.kind != NodeKind.Identifier && n.kind != NodeKind.MemberExpr) || n.resolvedSym == null) return n;
		const g = globals.get(n.resolvedSym);
		if (g == null) return n;
		const storage = g.threadCell != ""
			? hcrThreadSlot(g.threadCell, g.storageType, g.pointer.symbolType!, voidPointer, n.location, ctx.checkerCtx)
			: makeIdentResolved(g.pointer, n.location);
		const value = makeMember(makeHiddenDeref(storage, n.location), "value", n.location);
		value.nodeType = n.nodeType != null ? n.nodeType : g.declType;
		return value;
	});
}

export function hcrThreadSlot(cell: string, storage: Type, storagePointer: Type, voidPointer: Type, loc: SourceLocation, cc: CheckerContext): Node {
	const size = createNode(NodeKind.SizeofExpr, { sizeofType: storage.typeName, sizeofResolved: storage }, syntheticToken(loc));
	size.nodeType = int32Type();
	const raw = makeCall(makeTypedIdentResolved(compilerProc(cc, "msHcrThreadVariable"), null, loc), [makeTypedIdent(cell, voidPointer, loc), size], loc);
	raw.nodeType = voidPointer;
	const cast = createNode(NodeKind.TypeAssertion, { asExpr: raw, asType: storage.typeName }, syntheticToken(loc));
	cast.nodeType = storagePointer;
	return cast;
}

export function hcrStorageDecl(t: Type, loc: SourceLocation): Node {
	const decl = createNode(NodeKind.StructDecl, {
		interfaceName: t.typeName, interfaceFields: ["value"], interfaceFieldTypes: [],
		interfaceExtends: [], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: noFieldDecorators(1),
		interfaceOptionalFields: [] as string[],
		nativeName: "",
	}, syntheticToken(loc));
	decl.nodeType = t;
	return decl;
}

function isDeclarationOrEmit(stmt: Node): boolean {
	const node = unwrapDeclaration(stmt);
	if (node == null) return true;
	match (node.kind) {
		NodeKind.VariableDecl | NodeKind.FunctionDecl | NodeKind.ImportDecl | NodeKind.TypeAliasDecl
			| NodeKind.EnumDecl | NodeKind.InterfaceDecl | NodeKind.StructDecl | NodeKind.ClassDecl
			| NodeKind.PropertyDecl | NodeKind.MethodDecl | NodeKind.ConstructorDecl | NodeKind.ActorDecl
			| NodeKind.ExternDecl | NodeKind.MacroDecl | NodeKind.TestDecl | NodeKind.ComptimeBlock => { return true; },
		NodeKind.ExprStmt => {
			const expr = (node.data as ExprStmtData).expr;
			return expr != null && expr.kind == NodeKind.MacroInvocation && (expr.data as MacroInvocationData).macroName == "emit";
		},
		NodeKind.MacroInvocation => { return (node.data as MacroInvocationData).macroName == "emit"; },
		_ => { return false; },
	};
}

export function makeEmitStmt(code: string, loc: SourceLocation): Node {
	const strNode = createNode(NodeKind.StringLiteral, { value: code }, syntheticToken(loc));
	const macroNode = createNode(NodeKind.MacroInvocation, { macroName: "emit", macroArgs: [strNode], macroHasParens: true }, syntheticToken(loc));
	return createNode(NodeKind.ExprStmt, { expr: macroNode }, syntheticToken(loc));
}
