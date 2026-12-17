// Operand order — an expression kind that must become statements (an `await`, a `try`) is
// hoisted ahead of its statement, so every operand written to its left that the hoisted code
// could change is evaluated into a temp first, in order: the call operands before it into
// temps in order. A `Spiller` names the kind: `has` finds it in an operand and `lower` hoists
// it into `pre`.

import {
	Node, NodeKind, NodeFlag, DeclKind, SourceLocation, Symbol, SymbolKind, SymbolFlag, Type, TypeKind,
	CallExprData, BinaryExprData, MemberExprData, ArrayAccessData, UpdateExprData, MoveExprData,
	ArrayLiteralData, ObjectLiteralData, NewExprData, TypeAssertionData, HiddenStdConvData, HiddenDerefData, OutExprData,
} from "../../ast/node";
import { forEachChild, anyDescendant, Visit, isFuncBoundary } from "../../ast/visitor";
import { isFrameValue } from "../../checker/symbol";
import { isStructType } from "../../checker/types";
import { TransformContext, FrameReach, newLoweredSym, SymSet, createSymSet, symSetAdd, symSetContains } from "../context";
import { isAssignOp } from "../../ast/operators";
export { isAssignOp } from "../../ast/operators";
import { makeVarDecl, makeTypedIdentResolved, makeBinary, isValueLayoutType } from "../util";
import { cloneIfPure } from "../place";
import { calleeFormals } from "./jsVarParamLower";

export type Spiller = { ctx: TransformContext, has: (n: Node) => boolean, lower: (n: Node, pre: Node[]) => Node };

export function isVoidType(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Void;
}

export function isNeverType(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Never;
}

function isCallKind(e: Node): boolean {
	if (e.kind == NodeKind.CallExpr || e.kind == NodeKind.NewExpr
		|| e.kind == NodeKind.UnaryExpr || e.kind == NodeKind.UpdateExpr) return true;
	if (e.kind != NodeKind.BinaryExpr) return false;
	const op = (e.data as BinaryExprData).operator;
	return op != ".." && !isAssignOp(op);
}

export function bindTemp(sp: Spiller, init: Node, declKind: DeclKind, t: Type | null, pre: Node[], loc: SourceLocation): Symbol {
	const name = "__ord_" + sp.ctx.tempCounter.toString();
	sp.ctx.tempCounter += 1;
	const sym = newLoweredSym(sp.ctx, SymbolKind.Variable, name, t, declKind != DeclKind.Const);
	const decl = makeVarDecl(name, init, declKind, loc);
	decl.nodeType = t;
	decl.resolvedSym = sym;
	pre.push(decl);
	return sym;
}

export function tempRef(sym: Symbol, loc: SourceLocation): Node {
	return makeTypedIdentResolved(sym, sym.symbolType, loc);
}

// A value aggregate stays in place: a temp copy would take the writes a call
// or a store makes through it. JS reads before an await.
export function snapshotsLikeJs(t: Type | null): boolean {
	if (t == null) return false;
	const k = t.kind;
	if (k == TypeKind.Void || k == TypeKind.Array || k == TypeKind.SizedArray || k == TypeKind.Span
		|| k == TypeKind.Tuple || k == TypeKind.Var || k == TypeKind.Lent || k == TypeKind.Sink
		|| k == TypeKind.Borrow || k == TypeKind.Ptr || k == TypeKind.Varargs || k == TypeKind.CString
		|| k == TypeKind.Null || k == TypeKind.Unknown || k == TypeKind.None || k == TypeKind.Pending) return false;
	return !isStructType(t) && !isValueLayoutType(t);
}

function namesCallerSlot(s: Symbol): boolean {
	return s.symbolKind == SymbolKind.Parameter && s.symbolType != null && s.symbolType.kind == TypeKind.Var;
}

export function writtenLocalsOf(program: Node): SymSet {
	const written = createSymSet();
	collectRebound(program, written);
	return written;
}

function neverWritten(s: Symbol, written: SymSet | null): boolean {
	return written != null && !s.symFlags.has(SymbolFlag.Global) && !namesCallerSlot(s) && !symSetContains(written, s);
}

export function collectRebound(n: Node, out: SymSet): void {
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		if (isAssignOp(d.operator)) noteTargets(d.left, out);
	} else if (n.kind == NodeKind.UpdateExpr) {
		noteName((n.data as UpdateExprData).updateArg, out);
	} else if (n.kind == NodeKind.MoveExpr) {
		noteName((n.data as MoveExprData).moveArg, out);
	} else if (n.kind == NodeKind.CallExpr) {
		noteCallWrites(n, out);
	}
	const place = addressedPlace(n);
	if (place != null) {
		anyDescendant(place, (c: Node): Visit => {
			if (c.kind == NodeKind.Identifier && c.resolvedSym != null) symSetAdd(out, c.resolvedSym);
			return Visit.Descend;
		});
	}
	forEachChild(n, (c: Node): void => collectRebound(c, out));
}

function noteTargets(target: Node, out: SymSet): void {
	const t = stripToPlace(target);
	const k = t.kind;
	if (k == NodeKind.ArrayLiteral || k == NodeKind.ObjectLiteral || k == NodeKind.SpreadExpr
		|| k == NodeKind.ArrayPattern || k == NodeKind.ObjectPattern || k == NodeKind.ObjectPatternProp) {
		forEachChild(t, (part: Node): void => noteTargets(part, out));
	} else {
		noteName(t, out);
	}
}

function noteCallWrites(call: Node, out: SymSet): void {
	const d = call.data as CallExprData;
	const formals = calleeFormals(d);
	const ext = call.flags.has(NodeFlag.ExtCall) && !call.flags.has(NodeFlag.ExtStatic);
	if (ext && d.callee.kind == NodeKind.MemberExpr && receiverIsPlace(call)) noteName((d.callee.data as MemberExprData).object, out);
	for (let i = 0; i < d.arguments.length; i += 1) {
		if (formals == null || bindsCallerSlot(formals, i) || (ext && bindsCallerSlot(formals, i + 1))) noteName(d.arguments[i], out);
	}
}

function bindsCallerSlot(formals: readonly Unowned<Type>[], i: int32): boolean {
	return i < formals.length && formals[i] != null && formals[i].kind == TypeKind.Var;
}

function noteName(e: Node, out: SymSet): void {
	const n = stripToPlace(e);
	if (n.kind == NodeKind.Identifier && n.resolvedSym != null) symSetAdd(out, n.resolvedSym);
}

function stripToPlace(e: Node): Node {
	let n = e;
	while (true) {
		if (n.kind == NodeKind.HiddenDeref || n.kind == NodeKind.HiddenAddr) n = (n.data as HiddenDerefData).expr;
		else if (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv) n = (n.data as HiddenStdConvData).convExpr;
		else if (n.kind == NodeKind.TypeAssertion) n = (n.data as TypeAssertionData).asExpr;
		else return n;
	}
}

export function isStorageRead(e: Node, written: SymSet | null): boolean {
	if (e.kind == NodeKind.Identifier) {
		const s = e.resolvedSym;
		if (s == null || !(s.symFlags.has(SymbolFlag.Mutable) || namesCallerSlot(s)) || neverWritten(s, written)) return false;
		return s.symbolKind == SymbolKind.Variable || s.symbolKind == SymbolKind.Parameter;
	}
	if (e.kind == NodeKind.MemberExpr) {
		const s = e.resolvedSym;
		return s == null || s.symbolKind == SymbolKind.Variable || s.symbolKind == SymbolKind.Property;
	}
	return e.kind == NodeKind.ArrayAccess;
}

export function readsBeforeHoist(e: Node, written: SymSet | null): boolean {
	if (e.kind == NodeKind.TypeAssertion) return readsBeforeHoist((e.data as TypeAssertionData).asExpr, written);
	if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) return readsBeforeHoist((e.data as HiddenStdConvData).convExpr, written);
	return (isStorageRead(e, written) || e.kind == NodeKind.ConditionalExpr) && snapshotsLikeJs(e.nodeType);
}

// An array reached through a handle: a temp keeps the object this read named, as JS does. The
// handle sits under the deref the array operand reads through; a Vec is a value with no handle.
export function arrayHandleRead(e: Node, written: SymSet | null): Node | null {
	if (e.kind != NodeKind.HiddenDeref) return null;
	const place = (e.data as HiddenDerefData).expr;
	return e.nodeType != null && e.nodeType.kind == TypeKind.Array && isStorageRead(place, written) ? place : null;
}

function runsEarly(e: Node): boolean {
	if (e.kind == NodeKind.TypeAssertion) return runsEarly((e.data as TypeAssertionData).asExpr);
	if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) return runsEarly((e.data as HiddenStdConvData).convExpr);
	return isCallKind(e) && !isVoidType(e.nodeType);
}

function bindIfEarly(sp: Spiller, e: Node, pre: Node[]): Node {
	if (!readsBeforeHoist(e, null) && !runsEarly(e)) return e;
	return tempRef(bindTemp(sp, e, DeclKind.Const, e.nodeType, pre, e.location), e.location);
}

// A deref wrapper holds the operand's value: the call or read inside it is what runs early.
function bindOperand(sp: Spiller, e: Node, snapshot: boolean, pre: Node[]): Node {
	if (e.kind == NodeKind.HiddenDeref) {
		const hd = e.data as HiddenDerefData;
		hd.expr = bindOperand(sp, hd.expr, snapshot, pre);
		return e;
	}
	if ((snapshot && readsBeforeHoist(e, null)) || runsEarly(e)) {
		return tempRef(bindTemp(sp, e, DeclKind.Const, e.nodeType, pre, e.location), e.location);
	}
	return e;
}

// A place operand (bound to a ref or out formal) stays the place it names: what locates it is settled.
function lowerOperands(sp: Spiller, ops: Node[], pre: Node[], receivers: int32, places: boolean[] | null = null): void {
	let last = -1;
	for (let i = 0; i < ops.length; i += 1) {
		if (sp.has(ops[i])) last = i;
	}
	if (last < 0) return;
	for (let i = 0; i < ops.length; i += 1) {
		if (ops[i] == null) continue;
		if (places != null && places[i]) {
			ops[i] = settleTarget(sp, ops[i], ops.slice(i + 1, last + 1), pre);
			continue;
		}
		const lowered = sp.lower(ops[i], pre);
		const snapshot = i < last && i >= receivers && !unchangedByHoist(sp, lowered, ops.slice(i + 1, last + 1));
		ops[i] = bindOperand(sp, lowered, snapshot, pre);
	}
}

// The kinds whose operands evaluate left to right; false for any other kind.
export function lowerOperandList(sp: Spiller, e: Node, pre: Node[]): boolean {
	const k = e.kind;
	if (k == NodeKind.BinaryExpr) {
		const d = e.data as BinaryExprData;
		const ops = [d.left, d.right];
		lowerOperands(sp, ops, pre, 0);
		d.left = ops[0];
		d.right = ops[1];
	} else if (k == NodeKind.CallExpr) {
		const d = e.data as CallExprData;
		const viaMember = d.callee.kind == NodeKind.MemberExpr;
		const ops: Node[] = [viaMember ? (d.callee.data as MemberExprData).object : d.callee];
		const formals = calleeFormals(d);
		const places: boolean[] = [false];
		for (let i = 0; i < d.arguments.length; i += 1) {
			ops.push(d.arguments[i]);
			places.push(formals != null && i < formals.length && formals[i] != null && formals[i].kind == TypeKind.Var);
		}
		lowerOperands(sp, ops, pre, viaMember && receiverIsPlace(e) ? 1 : 0, places);
		if (viaMember) (d.callee.data as MemberExprData).object = ops[0];
		else d.callee = ops[0];
		for (let i = 0; i < d.arguments.length; i += 1) d.arguments[i] = ops[i + 1];
	} else if (k == NodeKind.NewExpr) {
		lowerOperands(sp, (e.data as NewExprData).newArguments, pre, 0);
	} else if (k == NodeKind.ArrayAccess) {
		const d = e.data as ArrayAccessData;
		const ops = [d.array, d.index];
		lowerOperands(sp, ops, pre, 0);
		d.array = ops[0];
		d.index = ops[1];
	} else if (k == NodeKind.ArrayLiteral) {
		lowerOperands(sp, (e.data as ArrayLiteralData).elements, pre, 0);
	} else if (k == NodeKind.ObjectLiteral) {
		lowerOperands(sp, (e.data as ObjectLiteralData).properties, pre, 0);
	} else {
		return false;
	}
	return true;
}

export function receiverIsPlace(call: Node): boolean {
	if (!call.flags.has(NodeFlag.ExtCall) || call.flags.has(NodeFlag.ExtStatic)) return false;
	const t = call.resolvedSym != null ? call.resolvedSym.symbolType : null;
	if (t == null || t.kind != TypeKind.Function || t.typeChildren.length == 0) return true;
	const formal = t.typeChildren[0];
	return formal == null || formal.kind == TypeKind.Var;
}

function settleTarget(sp: Spiller, e: Node, later: Node[], pre: Node[]): Node {
	if (e.kind == NodeKind.HiddenDeref) {
		const hd = e.data as HiddenDerefData;
		const handle = arrayHandleRead(e, null);
		if (handle == null || unchangedByHoist(sp, handle, later)) {
			hd.expr = settleTarget(sp, hd.expr, later, pre);
		} else {
			const read = sp.lower(handle, pre);
			hd.expr = tempRef(bindTemp(sp, read, DeclKind.Const, read.nodeType, pre, read.location), read.location);
		}
	} else if (e.kind == NodeKind.ArrayAccess) {
		const d = e.data as ArrayAccessData;
		d.array = settleTarget(sp, d.array, later, pre);
		d.index = bindIfEarly(sp, sp.lower(d.index, pre), pre);
	} else if (e.kind == NodeKind.MemberExpr) {
		const d = e.data as MemberExprData;
		d.object = settleObject(sp, sp.lower(d.object, pre), later, pre);
	}
	return e;
}

function settleObject(sp: Spiller, obj: Node, later: Node[], pre: Node[]): Node {
	if (obj.kind == NodeKind.HiddenDeref) {
		const hd = obj.data as HiddenDerefData;
		hd.expr = settleObject(sp, hd.expr, later, pre);
		return obj;
	}
	const bound = bindIfEarly(sp, obj, pre);
	return bound == obj ? settleTarget(sp, obj, later, pre) : bound;
}

export function settleAssignTarget(sp: Spiller, e: Node, pre: Node[]): void {
	const d = e.data as BinaryExprData;
	d.left = settleTarget(sp, d.left, [d.right], pre);
}

// An assignment target evaluates before its value: what the target reads is settled first.
export function lowerAssign(sp: Spiller, e: Node, pre: Node[]): Node {
	const d = e.data as BinaryExprData;
	if (!sp.has(d.right)) {
		d.left = sp.lower(d.left, pre);
		return e;
	}
	d.left = settleTarget(sp, d.left, [d.right], pre);
	const readBack = d.operator == "=" || unchangedByHoist(sp, d.left, [d.right]) ? null : cloneIfPure(d.left);
	if (readBack == null) {
		const value = sp.lower(d.right, pre);
		d.right = d.left.kind == NodeKind.Identifier ? value : bindIfEarly(sp, value, pre);
		return e;
	}
	const before = tempRef(bindTemp(sp, readBack, DeclKind.Const, d.left.nodeType, pre, e.location), e.location);
	const value = sp.lower(d.right, pre);
	d.right = makeBinary(before, d.operator.slice(0, d.operator.length - 1), value, e.location);
	d.operator = "=";
	return e;
}

// A frame value named by one routine only, whose address is never taken: no call and no
// suspension can change it, so only the code of its own statement can. Its names all lie in
// the top-level statement that declares it, so a statement with nothing to hoist is skipped.
export function frameReach(program: Node, hoisted: NodeKind): FrameReach {
	const fr: FrameReach = { home: new HashMap<Symbol, Node>(), reached: new HashSet<Symbol>() };
	forEachChild(program, (stmt: Node): void => {
		if (anyDescendant(stmt, (c: Node): Visit => c.kind == hoisted ? Visit.Hit : Visit.Descend)) noteReach(stmt, program, fr);
	});
	return fr;
}

function isRoutine(n: Node): boolean {
	return isFuncBoundary(n) || n.kind == NodeKind.MethodDecl || n.kind == NodeKind.ConstructorDecl
		|| n.kind == NodeKind.ClassDecl || n.kind == NodeKind.ActorDecl || n.kind == NodeKind.TestDecl;
}

function aliasesStorage(t: Type | null): boolean {
	if (t == null) return false;
	const k = t.kind;
	return k == TypeKind.Ptr || k == TypeKind.Span || k == TypeKind.Var || k == TypeKind.Lent
		|| k == TypeKind.Borrow || k == TypeKind.CString;
}

function addressedPlace(n: Node): Node | null {
	if (n.kind == NodeKind.HiddenAddr) return (n.data as HiddenDerefData).expr;
	if (n.kind == NodeKind.OutExpr) return (n.data as OutExprData).outArg;
	if (n.kind == NodeKind.TypeAssertion && aliasesStorage(n.nodeType)) return (n.data as TypeAssertionData).asExpr;
	return null;
}

function noteReach(n: Node | null, routine: Node, fr: FrameReach): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) {
		const sym = n.resolvedSym;
		if (sym == null || !isFrameValue(sym)) return;
		if (!fr.home.has(sym)) fr.home.set(sym, routine);
		else if (fr.home.get(sym) != routine) fr.reached.add(sym);
		return;
	}
	const place = addressedPlace(n);
	if (place != null) {
		anyDescendant(place, (c: Node): Visit => {
			if (c.kind == NodeKind.Identifier && c.resolvedSym != null) fr.reached.add(c.resolvedSym);
			return Visit.Descend;
		});
	}
	const inner = isRoutine(n) ? n : routine;
	forEachChild(n, (c: Node): void => noteReach(c, inner, fr));
}

function unchangedByHoist(sp: Spiller, e: Node, later: Node[]): boolean {
	const fr = sp.ctx.frameReach;
	if (fr == null || e.kind != NodeKind.Identifier) return false;
	const sym = e.resolvedSym;
	if (sym == null || !fr.home.has(sym) || fr.reached.has(sym)) return false;
	for (const op of later) {
		if (op != null && namesSym(op, sym)) return false;
	}
	return true;
}

function namesSym(n: Node, sym: Symbol): boolean {
	return anyDescendant(n, (c: Node): Visit => c.kind == NodeKind.Identifier && c.resolvedSym == sym ? Visit.Hit : Visit.Descend);
}
