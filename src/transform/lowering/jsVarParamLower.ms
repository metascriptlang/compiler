import {
	Node, NodeKind, NodeFlag, Type, TypeKind, Symbol, SymbolKind, SymbolFlag,
	CallExprData, MemberExprData, ArrayAccessData, BinaryExprData,
	OutExprData, HiddenDerefData, ReturnStmtData, VariableDeclData, FunctionDeclData, BlockStmtData, ProgramData, SwitchCaseData,
	ArrowFunctionData, FunctionExprData, MethodDeclData, ConstructorDeclData,
	DeclKind, createNodeAt,
} from "../../ast/node";
import { TransformContext, createTransformContextWithChecker, freshTempSym, reportTransformError } from "../context";
import { CheckerContext } from "../../checker/context";
import { mapChildren } from "../walker";
import { makeIdentResolved, makeVarDecl, makeNumber, makeString, makeArrayAccess, makeAssign, makeExprStmt, makeCall, compilerProcRef, makeBlock, makeReturn } from "../util";
import { isRoutineNode } from "../../ast/shape";
import { projectedPlace } from "../place";
import { indexedType } from "../coercion/accessJS";
import { isMaybeType, peelTransparentInstance, skipModifier, unwrapRefNullUnion, isClassOrArrayRef } from "../../checker/types";
import { nullAccessHead } from "../maybeCarrier";

interface Prologue {
	routine: Node;
	syms: Symbol[];
}

interface VarParamRun {
	ctx: TransformContext;
	sealed: boolean;
	routineStack: Node[];
	prologues: Prologue[];
}

function isBoxed(s: Symbol): boolean {
	return s.symFlags.has(SymbolFlag.JsCell);
}

function boxSym(s: Symbol, run: VarParamRun): void {
	if (isBoxed(s)) return;
	if (!run.sealed && !s.symFlags.has(SymbolFlag.Global)) return;
	if (run.sealed && s.symFlags.has(SymbolFlag.Exported)) {
		reportTransformError(run.ctx, `internal: the exported binding '${s.name}' is first taken by 'ref' after the module scan, so a module already emitted reads it unboxed`, s.location);
		return;
	}
	s.symFlags = s.symFlags.incl(SymbolFlag.JsCell);
}

export function isVarType(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Var;
}

// A Borrow of a class is the reference itself, as on C (`borrowIsPointer`), so it needs no cell on JS.
function borrowsClassReference(t: Type | null): boolean {
	if (t == null || t.kind != TypeKind.Borrow) return false;
	const held = skipModifier(t.typeReturn);
	const inner = held != null && held.kind == TypeKind.Union ? unwrapRefNullUnion(held) : held;
	return inner != null && inner.kind == TypeKind.Ref && isClassOrArrayRef(inner);
}

function isBorrowType(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Borrow && !borrowsClassReference(t);
}

function isHeapArray(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null && t.typeReturn.kind == TypeKind.Array;
}

export function calleeFormals(d: CallExprData): readonly Unowned<Type>[] | null {
	let t = d.callee.nodeType;
	if ((t == null || t.kind != TypeKind.Function)
		&& d.callee.resolvedSym != null) {
		t = d.callee.resolvedSym.symbolType;
	}
	if (t == null) return null;
	if (t.kind != TypeKind.Function) return null;
	return t.typeChildren;
}

function receiverFormal(node: Node): Type | null {
	if (!node.flags.has(NodeFlag.ExtCall) || node.flags.has(NodeFlag.ExtStatic)) return null;
	if ((node.data as CallExprData).callee.kind != NodeKind.MemberExpr) return null;
	const t = node.resolvedSym != null ? node.resolvedSym.symbolType : null;
	if (t == null || t.kind != TypeKind.Function || t.typeChildren.length == 0) return null;
	return t.typeChildren[0];
}
function noteBoxedArg(arg: Node, run: VarParamRun): void {
	const inner = unwrapAddr(arg);
	if (inner.kind == NodeKind.Identifier && inner.resolvedSym != null) {
		const s = inner.resolvedSym;
		if (!isVarType(s.symbolType) && !isBorrowType(s.symbolType)) {
			boxSym(s, run);
			if (s.symbolKind == SymbolKind.Parameter) recordParamPrologue(s, run);
		}
	}
}
function unwrapAddr(n: Node): Node {
	if (n == null) return n;
	if (n.kind == NodeKind.OutExpr) return unwrapAddr((n.data as OutExprData).outArg);
	if (n.kind == NodeKind.HiddenAddr) return unwrapAddr((n.data as HiddenDerefData).expr);
	const stored = projectedPlace(n);
	if (stored != null) return unwrapAddr(stored);
	if (isCarrierRead(n)) return unwrapAddr((n.data as MemberExprData).object);
	return n;
}

function isCarrierRead(n: Node): boolean {
	if (n.kind != NodeKind.MemberExpr) return false;
	const d = n.data as MemberExprData;
	return d.property == "value" && d.object != null && d.object.nodeType != null && isMaybeType(peelTransparentInstance(d.object.nodeType));
}

function innermostOwner(s: Symbol, run: VarParamRun): Node | null {
	for (let i = run.routineStack.length - 1; i >= 0; i -= 1) {
		const routine = run.routineStack[i];
		if (routine.paramSyms != null && routine.paramSyms!.includes(s)) return routine;
	}
	return null;
}

function recordParamPrologue(s: Symbol, run: VarParamRun): void {
	const owner = innermostOwner(s, run);
	if (owner == null) {
		reportTransformError(run.ctx, `internal: no enclosing routine declares the boxed parameter '${s.name}'`, s.location);
		return;
	}
	const prologue = run.prologues.find((p: Prologue): boolean => p.routine == owner);
	if (prologue == null) {
		run.prologues.push({ routine: owner, syms: [s] });
	} else if (!prologue.syms.includes(s)) {
		prologue.syms.push(s);
	}
}

function sc(node: Node, run: VarParamRun): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.HiddenAddr && !borrowsClassReference(node.nodeType)) noteBoxedArg(node, run);
	if (isRoutineNode(node)) {
		run.routineStack.push(node);
		mapChildren(node, (child: Node): Node => sc(child, run));
		run.routineStack.pop();
		return node;
	}
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		const formals = calleeFormals(d);
		if (formals != null) {
			for (let i = 0; i < d.arguments.length && i < formals.length; i += 1) {
				if (isVarType(formals[i])) noteBoxedArg(d.arguments[i], run);
			}
		}
		if (isVarType(receiverFormal(node))) noteBoxedArg((d.callee.data as MemberExprData).object, run);
	}
	mapChildren(node, (child: Node): Node => sc(child, run));
	return node;
}

function pairLit(a: Node, b: Node, at: Node): Node {
	return createNodeAt(NodeKind.ArrayLiteral, { elements: [a, b] }, at.location);
}

function cellLit(init: Node, at: Node): Node {
	return createNodeAt(NodeKind.ArrayLiteral, { elements: [init] }, at.location);
}

function derefPair(s: Symbol, at: Node): Node {
	const ci = makeIdentResolved(s, at.location);
	ci.nodeType = null;
	const ki = makeIdentResolved(s, at.location);
	ki.nodeType = null;
	const c = makeArrayAccess(ci, makeNumber(0, at.location), at.location);
	const k = makeArrayAccess(ki, makeNumber(1, at.location), at.location);
	const acc = makeArrayAccess(c, k, at.location);
	if (s.symbolType != null && s.symbolType.typeReturn != null) acc.nodeType = s.symbolType.typeReturn;
	else acc.nodeType = at.nodeType;
	return acc;
}

function isRangeAccess(n: Node): boolean {
	if (n.kind != NodeKind.ArrayAccess) return false;
	const index = (n.data as ArrayAccessData).index;
	if (index.kind != NodeKind.BinaryExpr) return false;
	const op = (index.data as BinaryExprData).operator;
	return op == ".." || op == "...";
}

function checkedCarrierOf(n: Node): Type | null {
	if (n.kind == NodeKind.OutExpr) return checkedCarrierOf((n.data as OutExprData).outArg);
	if (n.kind == NodeKind.HiddenAddr) return checkedCarrierOf((n.data as HiddenDerefData).expr);
	if (!isCarrierRead(n) || !n.flags.has(NodeFlag.ConvCheck)) return null;
	return peelTransparentInstance((n.data as MemberExprData).object.nodeType!);
}

function pairize(arg: Node, run: VarParamRun): Node {
	if (arg == null) return arg;
	const carrier = checkedCarrierOf(arg);
	const cell = cellOfPlace(arg, run);
	if (carrier == null || cell == arg) return cell;
	return makeCall(compilerProcRef(run.ctx, "msMaybeCell", arg.location), [cell, makeString(nullAccessHead(carrier), arg.location), makeString("null", arg.location)], arg.location);
}

function cellOfPlace(arg: Node, run: VarParamRun): Node {
	const inner = unwrapAddr(arg);
	if (inner.kind == NodeKind.Identifier) {
		const s = inner.resolvedSym;
		if (s == null) return arg;
		if (isVarType(s.symbolType) || isBorrowType(s.symbolType)) return inner;
		if (isBoxed(s)) {
			const cont = makeIdentResolved(s, inner.location);
			cont.nodeType = null;
			return pairLit(cont, makeNumber(0, inner.location), inner);
		}
		return arg;
	}
	if (inner.kind == NodeKind.MemberExpr) {
		const md = inner.data as MemberExprData;
		const cont = rw(unwrapAddr(md.object), run);
		cont.nodeType = null;
		return pairLit(cont, makeString(md.property, inner.location), inner);
	}
	if (inner.kind == NodeKind.ArrayAccess) {
		const ad = inner.data as ArrayAccessData;
		const indexed = indexedType(ad.array);
		const cont = rw(unwrapAddr(ad.array), run);
		if (!isRangeAccess(cont)) cont.nodeType = null;
		if (indexed == null) return pairLit(cont, rw(ad.index, run), inner);
		const cellOf = indexed.kind == TypeKind.Span ? "msSpanCell" : "msArrayCell";
		return makeCall(compilerProcRef(run.ctx, cellOf, inner.location), [cont, rw(ad.index, run)], inner.location);
	}
	if (inner.kind == NodeKind.HiddenDeref) {
		const cell = cellLit(rw((inner.data as HiddenDerefData).expr, run), inner);
		cell.nodeType = null;
		return pairLit(cell, makeNumber(0, inner.location), inner);
	}
	if ((arg.kind == NodeKind.HiddenAddr && isBorrowType(arg.nodeType)) || isHeapArray(inner.nodeType)) {
		const temp = cellLit(rw(inner, run), inner);
		temp.nodeType = null;
		return pairLit(temp, makeNumber(0, inner.location), inner);
	}
	return arg;
}

function declaredType(decl: Node): Type | null {
	if (decl.nodeType != null) return decl.nodeType;
	return decl.resolvedSym != null ? decl.resolvedSym.symbolType : null;
}

function fillBoxes(stmts: Node[], run: VarParamRun): Node[] {
	const result: Node[] = [];
	for (const stmt of stmts) {
		if (stmt.kind == NodeKind.VariableDecl && stmt.resolvedSym != null && isBoxed(stmt.resolvedSym)
			&& (stmt.data as VariableDeclData).initializer == null) {
			const t = declaredType(stmt);
			const sym = freshTempSym(run.ctx, "boxInit", t);
			const fill = makeVarDecl(sym.name, null as unknown as Node, DeclKind.Let, stmt.location);
			fill.resolvedSym = sym;
			fill.nodeType = t;
			result.push(fill);
			const read = makeIdentResolved(sym, stmt.location);
			read.nodeType = t;
			(stmt.data as VariableDeclData).initializer = read;
		}
		result.push(stmt);
	}
	return result;
}

function isNamespaceMember(node: Node): boolean {
	const object = (node.data as MemberExprData).object;
	return object.resolvedSym != null && object.resolvedSym!.symbolKind == SymbolKind.Module;
}

function rw(node: Node, run: VarParamRun): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.OutExpr) return rw((node.data as OutExprData).outArg, run);
	if (node.kind == NodeKind.Program) {
		const pd = node.data as ProgramData;
		pd.programStmts = fillBoxes(pd.programStmts, run);
	}
	if (node.kind == NodeKind.BlockStmt) {
		const bd = node.data as BlockStmtData;
		bd.statements = fillBoxes(bd.statements, run);
	}
	if (node.kind == NodeKind.SwitchCase) {
		const cd = node.data as SwitchCaseData;
		cd.caseStmts = fillBoxes(cd.caseStmts, run);
	}
	if (node.kind == NodeKind.ReturnStmt) {
		const rd = node.data as ReturnStmtData;
		if (rd.argument != null && rd.argument.kind == NodeKind.HiddenAddr && isBorrowType(rd.argument.nodeType)) {
			rd.argument = (rd.argument.data as HiddenDerefData).expr;
		}
	}
	if (node.kind == NodeKind.HiddenAddr && borrowsClassReference(node.nodeType)) return rw((node.data as HiddenDerefData).expr, run);
	if (node.kind == NodeKind.HiddenAddr) {
		const result = pairize(node, run);
		result.nodeType = node.nodeType;
		return result;
	}
	if (node.kind == NodeKind.CallExpr) {
		const d = node.data as CallExprData;
		const formals = calleeFormals(d);
		if (isVarType(receiverFormal(node))) {
			const md = d.callee.data as MemberExprData;
			md.object = pairize(md.object, run);
		} else {
			d.callee = rw(d.callee, run);
		}
		for (let i = 0; i < d.arguments.length; i += 1) {
			let formal: Type | null = null;
			if (formals != null && i < formals.length) formal = formals[i];
			if (isVarType(formal)) d.arguments[i] = pairize(d.arguments[i], run);
			else d.arguments[i] = rw(d.arguments[i], run);
		}
		return node;
	}
	if (node.kind == NodeKind.Identifier) {
		const s = node.resolvedSym;
		if (s != null && ((isVarType(s.symbolType) && s.symbolKind == SymbolKind.Parameter) || isBorrowType(s.symbolType))) {
			return derefPair(s, node);
		}
		if (s != null && isBoxed(s)) {
			const cont = makeIdentResolved(s, node.location);
			cont.nodeType = null;
			const cell = makeArrayAccess(cont, makeNumber(0, node.location), node.location);
			cell.nodeType = node.nodeType;
			return cell;
		}
		return node;
	}
	if (node.kind == NodeKind.MemberExpr && isNamespaceMember(node) && node.resolvedSym != null && isBoxed(node.resolvedSym!)) {
		const cell = makeArrayAccess(node, makeNumber(0, node.location), node.location);
		cell.nodeType = node.nodeType;
		node.nodeType = null;
		return cell;
	}
	if (node.kind == NodeKind.VariableDecl) {
		mapChildren(node, (child: Node): Node => rw(child, run));
		const s = node.resolvedSym;
		const d = node.data as VariableDeclData;
		if (s != null && isBoxed(s) && d.initializer != null) {
			d.initializer = cellLit(d.initializer, node);
		}
		if (s != null && isBoxed(s) && d.initializer == null) {
			reportTransformError(run.ctx, "internal: a local whose address is taken is declared where the JS box cannot be filled", node.location);
		}
		return node;
	}
	mapChildren(node, (child: Node): Node => rw(child, run));
	return node;
}

function arrowBodyBlock(d: ArrowFunctionData): Node {
	if (d.arrowBody.kind != NodeKind.BlockStmt) {
		const at = d.arrowBody.location;
		d.arrowBody = makeBlock([makeReturn(d.arrowBody, at)], at);
	}
	return d.arrowBody;
}

export function routineBodyBlock(routine: Node): Node | null {
	return match (routine.kind) {
		NodeKind.FunctionDecl => (routine.data as FunctionDeclData).fnBody,
		NodeKind.FunctionExpr => (routine.data as FunctionExprData).funcExprBody,
		NodeKind.ArrowFunction => arrowBodyBlock(routine.data as ArrowFunctionData),
		NodeKind.MethodDecl => (routine.data as MethodDeclData).methodBody,
		NodeKind.ConstructorDecl => (routine.data as ConstructorDeclData).ctorBody,
		_ => null,
	};
}

export function scanJsCells(program: Node, cc: CheckerContext): void {
	sc(program, { ctx: createTransformContextWithChecker(cc), sealed: false, routineStack: [], prologues: [] });
}

export function lowerJsVarParam(program: Node, ctx: TransformContext): Node {
	const run: VarParamRun = { ctx, sealed: true, routineStack: [], prologues: [] };
	sc(program, run);
	rw(program, run);
	for (const prologue of run.prologues) {
		const body = routineBodyBlock(prologue.routine);
		if (body == null) continue;
		const bs = body.data as BlockStmtData;
		const at = prologue.routine;
		const pro: Node[] = [];
		for (const s of prologue.syms) {
			pro.push(makeExprStmt(makeAssign(makeIdentResolved(s, at.location), cellLit(makeIdentResolved(s, at.location), at), at.location), at.location));
		}
		for (const st of bs.statements) { pro.push(st); }
		bs.statements = pro;
	}
	return program;
}
