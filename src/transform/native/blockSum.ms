// Block versioning of any checked integer reduction on C:
//
//   while (i < E [&& i < F]) { DECLS; if (C) unreachable; acc op= TERM; i += 1 }      in any order; op is += or -=,
//                                                                                    acc a signed local
//   → while (i < E [&& i < F]) {
//       const $end = msBlockEndOf(i, min(E, F), 1024);
//       DECLS and TERM over $j in [i, $end) with every raising operation sticky, the terms summed in $sum and
//       bounded by [-$hi - 1, $hi] from the OR of their x ^ (x >> sign) (constants when the term's range is known narrow);
//       if (!$bad && msBlockRangeFits(acc, $end - i, -$hi - 1, $hi)) { acc = acc + $sum, wrapped; i = $end; }
//       else while (i < $end) BODY
//     }
//
// DECLS and TERM are integer expressions of locals, element reads, conversions and checked add, subtract,
// multiply, negate and range checks, so the sticky block changes nothing but its own locals and the checked
// BODY re-runs a block it refuses and stops at the exact element. C reads nothing the block changes, so the
// block tests it once, as it tests that its reads stay inside their arrays.

import { Node, NodeKind, Symbol, SymbolFlag, Type, TypeKind, DeclKind, SourceLocation, BinaryExprData, UnaryExprData, UpdateExprData, CallExprData, IfStmtData, BooleanLiteralData, BreakStmtData, BlockStmtData, ExprStmtData, VariableDeclData, MemberExprData, ArrayAccessData, WhileStmtData, HiddenStdConvData, HiddenDerefData, NumberLiteralData, TypeAssertionData, ConditionalExprData, NodeFlag } from "../../ast/node";
import { peelToRepr, peelTransparentInstance, getSysType, booleanType, createSpan } from "../../checker/types";
import { arraySpanLiteral } from "../lowering/spanLower";
import { TransformContext, freshTempSym } from "../context";
import { makeCall, compilerProcRef, generatedProcRef, makeIdentResolved, cloneIdent, makeVarDecl, makeBlock, makeWhile, makeIf, makeBinary, makeUnary, makeAssign, makeExprStmt, makeHiddenDeref, makeHiddenStdConv, makeConditional, isRuntimeProcCall } from "../util";
import { makeIntNumber, makeBool } from "../../checker/literalNodes";
import { clonePlace } from "../place";
import { isSignedKind, bitsOfKind } from "../numKinds";
import { forEachChild } from "../../ast/visitor";
import { walkNodeChecked } from "../walker";
import { cloneFresh } from "../lowering/iterInline";
import { checkedAccumulation, CheckedAccumulation } from "./intCheckInject";
import { hasFlag } from "../../checker/symbol";
import { cloneNodeKeepSem } from "../../monomorphize/clone";

type SumLoop = { acc: Node, sub: boolean, index: Node, bounds: Node[], guard: Node[], decls: Node[], asserts: Node[], term: Node };
type Guard = { cond: Node, length: int32 };
type BlockSpan = { array: Symbol, source: Node, span: Symbol };
type Fast = { bad: Symbol, counters: HashSet<Symbol>, guarded: Node[], spans: BlockSpan[], ranges: HashMap<Symbol, Range>, counterChecks: Range[], products: Symbol[] | null, ctx: TransformContext, loc: SourceLocation };
type StoreLoop = { index: Node, bounds: Node[], guard: Node[], body: Node[], states: Symbol[], views: Symbol[], cursors: CursorBlock[] };
type CursorBlock = { stmt: Node, cond: Node, stores: Node[], cursor: Node };
type BoundedBody = { index: Node, bounds: Node[], guard: Node[], stmts: Node[] };
type Range = { lo: int64, hi: int64 };
type Wrapped = { op: string, a: Symbol, b: Symbol | null, overflow: Symbol | null, fixed: Range | null, fixedFirst: boolean, varyingNonNegative: boolean };

export function versionReductions(program: Node, ctx: TransformContext): Node {
	if (!ctx.rangeChecks || ctx.jsBackend || ctx.raiserBackend) return program;
	return walkNodeChecked(program, ctx, (n: Node): Node => n.kind == NodeKind.WhileStmt ? versionLoop(n, ctx) : n);
}

function versionLoop(loop: Node, ctx: TransformContext): Node {
	const sum = matchSumLoop(loop);
	if (sum != null) return sumLoop(sum, loop, ctx);
	const stored = ctx.fatalRecoverable ? null : matchStoreLoop(loop);
	return stored != null ? storeLoop(stored, loop, ctx) : loop;
}

function boundedBody(loop: Node): BoundedBody | null {
	const w = loop.data as WhileStmtData;
	if (w.whileLabel != "" || w.whileBody.kind != NodeKind.BlockStmt) return null;
	const bounds: Node[] = [];
	let stmts = flatStatements(w.whileBody);
	const guard = isTrue(w.whileCondition) ? loweredGuard(stmts) : null;
	const index = boundedIndex(guard != null ? guard.cond : w.whileCondition, bounds);
	if (index == null) return null;
	const guardStmts = guard != null ? stmts.slice(0, guard.length) : [];
	if (guard != null) stmts = stmts.slice(guard.length);
	for (const g of guardStmts) {
		if (g.kind != NodeKind.VariableDecl) continue;
		for (const rest of stmts) {
			if (reads(rest, g.resolvedSym!)) return null;
		}
	}
	return { index, bounds, guard: guardStmts, stmts };
}

function matchSumLoop(loop: Node): SumLoop | null {
	const b = boundedBody(loop);
	if (b == null) return null;
	const { index, bounds, stmts } = b;
	const stepAt = soleStepAt(stmts, index);
	if (stepAt < 0) return null;
	let step: CheckedAccumulation | null = null;
	const decls: Node[] = [];
	const asserts: Node[] = [];
	for (let k: int32 = 0; k < stmts.length; k++) {
		const st = stmts[k];
		if (k == stepAt) continue;
		const update = st.kind == NodeKind.ExprStmt ? checkedAccumulation((st.data as ExprStmtData).expr) : null;
		if (update != null) {
			if (step != null) return null;
			step = update;
		} else if (st.kind == NodeKind.VariableDecl) {
			decls.push(st);
		} else {
			const cond = raisedWhen(st);
			if (cond == null) return null;
			asserts.push(cond);
		}
	}
	if (step == null || !isSignedLocal(step.acc) || sameLocal(step.acc, index)) return null;
	const acc = step.acc;
	for (const d of decls) {
		if (d.resolvedSym == null || !isScalar(d.resolvedSym.symbolType)) return null;
		const init = (d.data as VariableDeclData).initializer;
		if (init == null || !isPure(init, acc)) return null;
	}
	if (!isPure(step.term, acc)) return null;
	const blockLocals = [acc.resolvedSym!, index.resolvedSym!];
	for (const d of decls) blockLocals.push(d.resolvedSym!);
	for (const c of asserts) {
		if (!isPure(c, acc)) return null;
		for (const sym of blockLocals) {
			if (reads(c, sym)) return null;
		}
	}
	for (const b of bounds) {
		if (reads(b, acc.resolvedSym!) || reads(b, index.resolvedSym!)) return null;
	}
	return { acc, sub: step.sub, index, bounds, guard: b.guard, decls, asserts, term: step.term };
}

function raisedWhen(st: Node): Node | null {
	if (st.kind != NodeKind.IfStmt) return null;
	const d = st.data as IfStmtData;
	if (!isBoolean(d.condition.nodeType) || d.consequent.kind != NodeKind.BlockStmt) return null;
	const stops = flatStatements(d.consequent);
	if (stops.length != 1 || stops[0].kind != NodeKind.UnreachableStmt) return null;
	if (d.alternate != null && (d.alternate.kind != NodeKind.BlockStmt || flatStatements(d.alternate).length != 0)) return null;
	return d.condition;
}

function isTrue(n: Node): boolean {
	return n.kind == NodeKind.BooleanLiteral && (n.data as BooleanLiteralData).boolValue;
}

function loweredGuard(stmts: Node[]): Guard | null {
	const values = new HashMap<Symbol, Node>();
	for (let k = 0; k < stmts.length; k++) {
		const s = stmts[k];
		if (s.kind == NodeKind.VariableDecl) {
			const init = (s.data as VariableDeclData).initializer;
			if (s.resolvedSym == null || !isBoolean(s.resolvedSym.symbolType) || init == null || !isPure(init, null)) return null;
			values.set(s.resolvedSym, readBack(init, values));
			continue;
		}
		if (s.kind != NodeKind.IfStmt) return null;
		const d = s.data as IfStmtData;
		if (d.alternate == null && isBreakBlock(d.consequent) && d.condition.kind == NodeKind.UnaryExpr && (d.condition.data as UnaryExprData).unaryOp == "!") {
			return { cond: readBack((d.condition.data as UnaryExprData).operand, values), length: (k + 1) as int32 };
		}
		const yes = d.alternate != null ? soleAssign(d.consequent) : null;
		const no = d.alternate != null ? soleAssign(d.alternate) : null;
		if (yes == null || no == null || yes.left.resolvedSym == null || yes.left.resolvedSym != no.left.resolvedSym || !values.has(yes.left.resolvedSym)) return null;
		if (!isPure(d.condition, null) || !isPure(yes.right, null) || !isPure(no.right, null)) return null;
		const test = readBack(d.condition, values);
		const then = readBack(yes.right, values);
		const other = readBack(no.right, values);
		const op = sameRead(other, test) ? "&&" : sameRead(then, test) ? "||" : "";
		if (op == "") return null;
		values.set(yes.left.resolvedSym, typed(makeBinary(test, op, op == "&&" ? then : other, s.location), booleanType()));
	}
	return null;
}

function readBack(n: Node, values: HashMap<Symbol, Node>): Node {
	if (n.kind == NodeKind.Identifier && n.resolvedSym != null && values.has(n.resolvedSym)) return values.get(n.resolvedSym)!;
	return n;
}

function sameRead(a: Node, b: Node): boolean {
	return a == b || (a.kind == NodeKind.Identifier && b.kind == NodeKind.Identifier && a.resolvedSym != null && a.resolvedSym == b.resolvedSym);
}

function soleAssign(block: Node): BinaryExprData | null {
	const stmts = block.kind == NodeKind.BlockStmt ? (block.data as BlockStmtData).statements : [block];
	if (stmts.length != 1 || stmts[0].kind != NodeKind.ExprStmt) return null;
	const e = (stmts[0].data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr || (e.data as BinaryExprData).operator != "=") return null;
	const b = e.data as BinaryExprData;
	return b.left.kind == NodeKind.Identifier ? b : null;
}

function isBreakBlock(block: Node): boolean {
	const stmts = block.kind == NodeKind.BlockStmt ? (block.data as BlockStmtData).statements : [block];
	return stmts.length == 1 && stmts[0].kind == NodeKind.BreakStmt && (stmts[0].data as BreakStmtData).breakLabel == "";
}

function boundedIndex(cond: Node, bounds: Node[]): Node | null {
	if (cond.kind != NodeKind.BinaryExpr) return null;
	const d = cond.data as BinaryExprData;
	if (d.operator == "&&") {
		const a = boundedIndex(d.left, bounds);
		const b = a != null ? boundedIndex(d.right, bounds) : null;
		return b != null && sameLocal(a!, b) ? a : null;
	}
	if (d.operator != "<" || !isSignedLocal(d.left) || !isIntegral(d.right.nodeType) || !isPure(d.right, null)) return null;
	bounds.push(d.right);
	return d.left;
}

function flatStatements(block: Node): Node[] {
	const out: Node[] = [];
	for (const s of (block.data as BlockStmtData).statements) {
		if (s.kind == NodeKind.BlockStmt) {
			for (const t of flatStatements(s)) out.push(t);
		} else out.push(s);
	}
	return out;
}

function isStep(stmt: Node, index: Node): boolean {
	if (stmt.kind != NodeKind.ExprStmt) return false;
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind == NodeKind.UpdateExpr) {
		const u = e.data as UpdateExprData;
		return u.updateOp == "++" && sameLocal(u.updateArg, index);
	}
	if (e.kind == NodeKind.BinaryExpr) {
		const d = e.data as BinaryExprData;
		if (!sameLocal(d.left, index)) return false;
		if (d.operator == "+=") return isUnit(d.right);
		if (d.operator != "=" || d.right.kind != NodeKind.BinaryExpr) return false;
		const sum = d.right.data as BinaryExprData;
		return sum.operator == "+" && sameLocal(sum.left, index) && isUnit(sum.right);
	}
	if (e.kind != NodeKind.CallExpr) return false;
	const args = (e.data as CallExprData).arguments;
	if (isRuntimeProcCall(e, "msPostInc")) return args.length == 1 && sameLocal(args[0], index);
	return isRuntimeProcCall(e, "msAddAssign") && args.length == 2 && sameLocal(args[0], index) && isUnit(args[1]);
}

function isUnit(n: Node): boolean {
	const one = n.kind == NodeKind.HiddenStdConv ? (n.data as HiddenStdConvData).convExpr : n;
	return one.kind == NodeKind.NumberLiteral && !(one.data as NumberLiteralData).isFloat && (one.data as NumberLiteralData).intVal == 1;
}

// ===== What the sticky block may run =====

function isPure(n: Node, acc: Node | null): boolean {
	if (n.kind == NodeKind.NumberLiteral) return !(n.data as NumberLiteralData).isFloat;
	if (n.kind == NodeKind.BooleanLiteral) return true;
	if (n.kind == NodeKind.Identifier) {
		return n.resolvedSym != null && (acc == null || n.resolvedSym != acc.resolvedSym) && (isIntegral(n.nodeType) || isBoolean(n.nodeType));
	}
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		if ((d.operator == "%" || d.operator == "/") && !dividesSafely(d.right)) return false;
		return (PURE_BINARY.has(d.operator) || d.operator == "%" || d.operator == "/") && (isIntegral(n.nodeType) || isBoolean(n.nodeType)) && isPure(d.left, acc) && isPure(d.right, acc);
	}
	if (n.kind == NodeKind.UnaryExpr) {
		const op = (n.data as UnaryExprData).unaryOp;
		return (op == "-" || op == "~" || op == "!") && isPure((n.data as UnaryExprData).operand, acc);
	}
	if (n.kind == NodeKind.TypeAssertion || n.kind == NodeKind.HiddenStdConv) {
		const inner = n.kind == NodeKind.TypeAssertion ? (n.data as TypeAssertionData).asExpr : (n.data as HiddenStdConvData).convExpr;
		if (inner.kind == NodeKind.MemberExpr) return isIntegral(n.nodeType) && isPure(inner, acc);
		return isScalar(n.nodeType) && (isIntegral(inner.nodeType) || isBoolean(inner.nodeType)) && isPure(inner, acc);
	}
	if (n.kind == NodeKind.ConditionalExpr) {
		const d = n.data as ConditionalExprData;
		return isPure(d.ternaryCondition, acc) && isPure(d.ternaryConsequent, acc) && isPure(d.ternaryAlternate, acc);
	}
	if (n.kind == NodeKind.MemberExpr) {
		const d = n.data as MemberExprData;
		return d.property == "length" && !d.isOptional && arrayRoot(d.object) != null;
	}
	if (n.kind == NodeKind.ArrayAccess) {
		const d = n.data as ArrayAccessData;
		return arrayRoot(d.array) != null && isIntegral(elementType(d.array)) && isIntegral(d.index.nodeType) && isPure(d.index, acc);
	}
	if (n.kind == NodeKind.CallExpr) {
		if (stickyName(n) == "") return false;
		for (const a of (n.data as CallExprData).arguments) {
			if (!isPure(a, acc)) return false;
		}
		return true;
	}
	return false;
}

// A divisor that can neither be zero nor turn the smallest value into an overflow.
function dividesSafely(divisor: Node): boolean {
	if (divisor.kind != NodeKind.NumberLiteral || (divisor.data as NumberLiteralData).isFloat) return false;
	const v = (divisor.data as NumberLiteralData).intVal;
	return v != 0 && v != -1;
}

const PURE_BINARY: HashSet<string> = pureBinary();

function pureBinary(): HashSet<string> {
	const ops = new HashSet<string>();
	for (const op of ["+", "-", "*", "&", "|", "^", "<<", ">>", ">>>", "==", "!=", "<", "<=", ">", ">=", "&&", "||"]) ops.add(op);
	return ops;
}

function calleeName(n: Node): string {
	const d = n.data as CallExprData;
	if (d.callee.kind != NodeKind.Identifier || d.callee.resolvedSym == null) return "";
	const sym = d.callee.resolvedSym!;
	return sym.nativeName != "" ? sym.nativeName : sym.name;
}

// The sticky twin of a call that raises, or "" for a call the sticky block may not run.
function stickyName(n: Node): string {
	const d = n.data as CallExprData;
	const name = calleeName(n);
	if (name == "") return "";
	if (n.flags.has(NodeFlag.IntCheck) && !n.flags.has(NodeFlag.WritesOperand)) {
		for (const op of ["Add", "Sub", "Mul", "Neg"]) {
			for (const w of ["I8", "I16", "I32", "I64"]) {
				if (name == `ms${op}${w}`) return `msSticky${op}${w}`;
			}
		}
		return "";
	}
	if (name == "msExactI64") return "msStickyExactI64";
	for (const w of ["I8", "U8", "I16", "U16", "I32", "U32"]) {
		if (name == `msCheckRangeInt${w}` || name == `msCheckRangeExact${w}`) return `msStickyRange${w}`;
	}
	return "";
}

function sticky(n: Node, f: Fast): Node {
	const loc = f.loc;
	if (n.kind == NodeKind.CallExpr) {
		const name = stickyName(n);
		const safe = cannotRaise(n, f);
		const args: Node[] = [];
		for (const a of (n.data as CallExprData).arguments) args.push(sticky(a, f));
		if (safe) return unchecked(n, args, loc);
		if (name == "msStickyMulI32" && f.products != null && !isConstant(args[0]) && !isConstant(args[1])) return magnitudeProduct(n, args, f);
		args.push(makeIdentResolved(f.bad, loc));
		const call = makeCall(compilerProcRef(f.ctx, name, loc), args, loc);
		call.nodeType = n.nodeType;
		return call;
	}
	if (n.kind == NodeKind.ArrayAccess) {
		const d = n.data as ArrayAccessData;
		const span = isSpan(d.array.nodeType);
		const array = span ? d.array : arrayValue(d.array, loc);
		const counter = counterOf(d.index, f.counters);
		if (counter != null) {
			const view = span ? null : blockSpanOf(array, n.nodeType, f);
			const source = view != null ? makeIdentResolved(view, loc) : array;
			f.guarded.push(source);
			const read = makeCall(generatedProcRef(f.ctx, span || view != null ? "msSpanAccessUnchecked" : "msArrayAccessUnchecked", loc), [clonePlace(source, loc), makeIdentResolved(counter, loc)], loc);
			read.nodeType = n.nodeType;
			return read;
		}
		const call = makeCall(compilerProcRef(f.ctx, span ? "msStickySpanAt" : "msStickyAt", loc), [array, sticky(d.index, f), makeIdentResolved(f.bad, loc)], loc);
		call.nodeType = n.nodeType;
		return call;
	}
	const kids: Node[] = [];
	forEachChild(n, (c: Node): void => { kids.push(c); });
	for (const k of kids) replaceChild(n, k, sticky(k, f));
	return n;
}

function magnitudeProduct(n: Node, args: Node[], f: Fast): Node {
	const u32 = getSysType(TypeKind.Uint32);
	const ma = freshTempSym(f.ctx, "ma", u32);
	const mb = freshTempSym(f.ctx, "mb", u32);
	f.products!.push(ma);
	f.products!.push(mb);
	const call = makeCall(compilerProcRef(f.ctx, "msStickyMulMagI32", f.loc), [args[0], args[1], makeIdentResolved(ma, f.loc), makeIdentResolved(mb, f.loc)], f.loc);
	call.nodeType = n.nodeType;
	return call;
}

function isConstant(n: Node): boolean {
	let e = n;
	while (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.TypeAssertion) {
		e = e.kind == NodeKind.HiddenStdConv ? (e.data as HiddenStdConvData).convExpr : (e.data as TypeAssertionData).asExpr;
	}
	return e.kind == NodeKind.NumberLiteral;
}

function counterOf(n: Node, counters: HashSet<Symbol>): Symbol | null {
	let e = n;
	while (true) {
		if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.TypeAssertion) {
			const inner = e.kind == NodeKind.HiddenStdConv ? (e.data as HiddenStdConvData).convExpr : (e.data as TypeAssertionData).asExpr;
			if (!widens(inner.nodeType, e.nodeType)) return null;
			e = inner;
		} else if (e.kind == NodeKind.CallExpr && isRuntimeProcCall(e, "msExactI64")) {
			e = (e.data as CallExprData).arguments[0];
		} else break;
	}
	return e.kind == NodeKind.Identifier && e.resolvedSym != null && counters.has(e.resolvedSym!) ? e.resolvedSym : null;
}

// ===== Ranges =====

const MAX_SAFE: int64 = 9007199254740991;
const REDUCE_BLOCK: int64 = 1024;

function cannotRaise(n: Node, f: Fast): boolean {
	const accepted = acceptedRange(n, f);
	if (accepted == null) return false;
	const args = (n.data as CallExprData).arguments;
	if (within(computedRange(n, f), accepted)) return true;
	if (n.flags.has(NodeFlag.IntCheck) || counterOf(args[0], f.counters) == null) return false;
	f.counterChecks.push(accepted);
	return true;
}

function unchecked(n: Node, args: Node[], loc: SourceLocation): Node {
	const name = calleeName(n);
	const op = arithOp(name);
	if (name.startsWith("msNeg")) return typed(makeUnary("-", args[0], loc), n.nodeType!);
	if (op != "") return typed(makeBinary(args[0], op, args[1], loc), n.nodeType!);
	return makeHiddenStdConv(args[0], n.nodeType!, loc);
}

function arithOp(name: string): string {
	if (name.startsWith("msAdd")) return "+";
	if (name.startsWith("msSub")) return "-";
	return name.startsWith("msMul") ? "*" : "";
}

function acceptedRange(n: Node, f: Fast): Range | null {
	const name = calleeName(n);
	const args = (n.data as CallExprData).arguments;
	if (name == "msExactI64") return { lo: -MAX_SAFE, hi: MAX_SAFE };
	if (n.flags.has(NodeFlag.IntCheck)) return typeRange(n.nodeType);
	const lo = rangeOf(args[1], f);
	const hi = rangeOf(args[2], f);
	return lo != null && hi != null ? { lo: lo.hi, hi: hi.lo } : null;
}

function computedRange(n: Node, f: Fast): Range | null {
	const name = calleeName(n);
	const args = (n.data as CallExprData).arguments;
	if (name.startsWith("msNeg")) return negate(rangeOf(args[0], f));
	const op = arithOp(name);
	return op != "" ? arith(op, rangeOf(args[0], f), rangeOf(args[1], f)) : rangeOf(args[0], f);
}

// A refused block still runs every operation proven unchecked, so a range holds in every block, never only in
// an accepted one: a sticky check lets a value its type holds through, not one its check accepts.
function rangeOf(n: Node, f: Fast): Range | null {
	if (n.kind == NodeKind.NumberLiteral) {
		const d = n.data as NumberLiteralData;
		return d.isFloat ? null : { lo: d.intVal, hi: d.intVal };
	}
	if (isBoolean(n.nodeType)) return { lo: 0, hi: 1 };
	if (n.kind == NodeKind.Identifier) {
		return n.resolvedSym != null && f.ranges.has(n.resolvedSym!) ? f.ranges.get(n.resolvedSym!)! : typeRange(n.nodeType);
	}
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		return wrap(binaryRange(d.operator, rangeOf(d.left, f), rangeOf(d.right, f)), n.nodeType);
	}
	if (n.kind == NodeKind.UnaryExpr) {
		const d = n.data as UnaryExprData;
		const a = rangeOf(d.operand, f);
		if (a == null) return typeRange(n.nodeType);
		return wrap(d.unaryOp == "-" ? negate(a) : { lo: ~a.hi, hi: ~a.lo }, n.nodeType);
	}
	if (n.kind == NodeKind.TypeAssertion) return wrap(rangeOf((n.data as TypeAssertionData).asExpr, f), n.nodeType);
	if (n.kind == NodeKind.HiddenStdConv) return wrap(rangeOf((n.data as HiddenStdConvData).convExpr, f), n.nodeType);
	if (n.kind == NodeKind.ConditionalExpr) {
		const d = n.data as ConditionalExprData;
		const a = rangeOf(d.ternaryConsequent, f);
		const b = rangeOf(d.ternaryAlternate, f);
		return wrap(a != null && b != null ? { lo: a.lo < b.lo ? a.lo : b.lo, hi: a.hi > b.hi ? a.hi : b.hi } : null, n.nodeType);
	}
	if (n.kind == NodeKind.CallExpr) return meet(computedRange(n, f), typeRange(n.nodeType));
	return typeRange(n.nodeType);
}

function binaryRange(op: string, a: Range | null, b: Range | null): Range | null {
	if (op == "&") {
		if (a != null && a.lo >= 0 && b != null && b.lo >= 0) return { lo: 0, hi: a.hi < b.hi ? a.hi : b.hi };
		if (a != null && a.lo >= 0) return { lo: 0, hi: a.hi };
		return b != null && b.lo >= 0 ? { lo: 0, hi: b.hi } : null;
	}
	if (a == null || b == null) return null;
	if (op == "|" || op == "^") return a.lo >= 0 && b.lo >= 0 ? { lo: 0, hi: ones(a.hi > b.hi ? a.hi : b.hi) } : null;
	const shift = b.lo == b.hi && b.lo >= 0 && b.lo < 31;
	if (shift && (op == ">>" || (op == ">>>" && a.lo >= 0))) return { lo: a.lo >> b.lo, hi: a.hi >> b.lo };
	return arith(op, a, b);
}

function arith(op: string, a: Range | null, b: Range | null): Range | null {
	if (a == null || b == null) return null;
	if (op == "+" || op == "-") {
		if (!small(a, MAX_SAFE) || !small(b, MAX_SAFE)) return null;
		return op == "+" ? { lo: a.lo + b.lo, hi: a.hi + b.hi } : { lo: a.lo - b.hi, hi: a.hi - b.lo };
	}
	if (op != "*" || !small(a, 2147483648) || !small(b, 2147483648)) return null;
	let lo = a.lo * b.lo;
	let hi = lo;
	for (const p of [a.lo * b.hi, a.hi * b.lo, a.hi * b.hi]) {
		if (p < lo) lo = p;
		if (p > hi) hi = p;
	}
	return { lo, hi };
}

function negate(a: Range | null): Range | null {
	return a != null && small(a, MAX_SAFE) ? { lo: -a.hi, hi: -a.lo } : null;
}

function ones(x: int64): int64 {
	let m: int64 = 0;
	while (m < x) m = m * 2 + 1;
	return m;
}

function narrowRange(r: Range | null): boolean {
	return r != null && small(r, 2147483648) && r.lo * REDUCE_BLOCK > -2147483648 && r.hi * REDUCE_BLOCK < 2147483647;
}

function small(r: Range, limit: int64): boolean {
	return r.lo >= -limit && r.hi <= limit;
}

function within(r: Range | null, bounds: Range): boolean {
	return r != null && r.lo >= bounds.lo && r.hi <= bounds.hi;
}

function meet(a: Range | null, b: Range | null): Range | null {
	if (a == null || b == null) return a == null ? b : a;
	const lo = a.lo > b.lo ? a.lo : b.lo;
	const hi = a.hi < b.hi ? a.hi : b.hi;
	return lo <= hi ? { lo, hi } : b;
}

function wrap(r: Range | null, t: Type | null): Range | null {
	const own = typeRange(t);
	if (r == null) return own;
	if (own != null) return within(r, own) ? r : own;
	const k = peelToRepr(t);
	return k != null && k.kind == TypeKind.Int64 ? r : null;
}

function typeRange(t: Type | null): Range | null {
	if (isBoolean(t)) return { lo: 0, hi: 1 };
	const r = peelToRepr(t);
	const bits = r != null ? bitsOfKind(r.kind) : 0;
	if (bits == 0 || bits == 64) return null;
	const signed = isSignedKind(r!.kind);
	if (bits == 8) return signed ? { lo: -128, hi: 127 } : { lo: 0, hi: 255 };
	if (bits == 16) return signed ? { lo: -32768, hi: 32767 } : { lo: 0, hi: 65535 };
	return signed ? { lo: -2147483648, hi: 2147483647 } : { lo: 0, hi: 4294967295 };
}

const INT64_MIN: int64 = -9223372036854775808;
const INT64_MAX: int64 = 9223372036854775807;

function signedRange(t: Type): Range {
	const r = typeRange(t);
	return r != null ? r : { lo: INT64_MIN, hi: INT64_MAX };
}

function narrowIndexMax(index: Node, bounds: Node[]): int64 | null {
	const own = typeRange(index.nodeType);
	if (own == null) return null;
	for (const b of bounds) {
		const r = typeRange(b.nodeType);
		if (r != null && r.hi <= own.hi && !readsInt64Length(b)) return null;
	}
	return own.hi;
}

function readsInt64Length(n: Node): boolean {
	if (n.kind == NodeKind.MemberExpr && (n.data as MemberExprData).property == "length") return true;
	let found = false;
	forEachChild(n, (c: Node): void => {
		if (!found && readsInt64Length(c)) found = true;
	});
	return found;
}

function widens(from: Type | null, to: Type | null): boolean {
	const a = peelToRepr(from);
	const b = peelToRepr(to);
	if (a == null || b == null || !isIntegral(from) || !isIntegral(to)) return false;
	return isSignedKind(a.kind) == isSignedKind(b.kind) && bitsOfKind(a.kind) <= bitsOfKind(b.kind);
}

function replaceChild(n: Node, from: Node, to: Node): void {
	if (from == to) return;
	match (n.kind) {
		NodeKind.BinaryExpr => {
			const d = n.data as BinaryExprData;
			if (d.left == from) d.left = to; else d.right = to;
		},
		NodeKind.UnaryExpr => { (n.data as UnaryExprData).operand = to; },
		NodeKind.TypeAssertion => { (n.data as TypeAssertionData).asExpr = to; },
		NodeKind.HiddenStdConv => { (n.data as HiddenStdConvData).convExpr = to; },
		NodeKind.ConditionalExpr => {
			const d = n.data as ConditionalExprData;
			if (d.ternaryCondition == from) d.ternaryCondition = to;
			else if (d.ternaryConsequent == from) d.ternaryConsequent = to;
			else d.ternaryAlternate = to;
		},
		NodeKind.VariableDecl => { (n.data as VariableDeclData).initializer = to; },
		NodeKind.ArrayAccess => {
			const d = n.data as ArrayAccessData;
			if (d.index == from) d.index = to; else d.array = to;
		},
		NodeKind.MemberExpr => { (n.data as MemberExprData).object = to; },
		_ => { throw new Error(`internal: a sticky block cannot rewrite a child of node kind ${n.kind}`); },
	};
}

// ===== The versioned loop =====

function sumLoop(s: SumLoop, loop: Node, ctx: TransformContext): Node {
	const w = loop.data as WhileStmtData;
	const loc = loop.location;
	const i64 = getSysType(TypeKind.Int64);
	const indexType = s.index.nodeType!;
	const head: Node[] = [];
	let bound = wide(cloneNodeKeepSem(s.bounds[0]), loc);
	for (let k = 1; k < s.bounds.length; k++) {
		const next = wide(cloneNodeKeepSem(s.bounds[k]), loc);
		const less = typed(makeBinary(bound, "<", next, loc), booleanType());
		bound = typed(makeConditional(less, cloneNodeKeepSem(bound), cloneNodeKeepSem(next), loc), i64);
	}
	const endCall = typed(makeCall(compilerProcRef(ctx, "msBlockEndOf", loc), [wide(cloneIdent(s.index, loc), loc), bound, int64(REDUCE_BLOCK, loc)], loc), i64);
	const end = declareLocal(head, ctx, "end", i64, endCall, DeclKind.Const, loc);
	const bad = declareLocal(head, ctx, "bad", stickyWordType(), zero(stickyWordType(), loc), DeclKind.Let, loc);
	const j = declareLocal(head, ctx, "j", indexType, cloneIdent(s.index, loc), DeclKind.Let, loc);

	const renames = new HashMap<Symbol, Symbol>();
	renames.set(s.index.resolvedSym!, j);
	const f: Fast = { bad, counters: new HashSet<Symbol>(), guarded: [], spans: [], ranges: new HashMap<Symbol, Range>(), counterChecks: [], products: [], ctx, loc };
	f.counters.add(j);
	const fast: Node[] = [];
	for (const d of s.decls) {
		const copy = cloneFresh(d, renames, ctx, true);
		const init = (copy.data as VariableDeclData).initializer;
		if (copy.resolvedSym != null && init != null && isIntegral(copy.resolvedSym!.symbolType) && counterOf(init, f.counters) != null) f.counters.add(copy.resolvedSym!);
		const r = copy.resolvedSym != null && init != null ? wrap(rangeOf(init, f), copy.resolvedSym!.symbolType) : null;
		fast.push(sticky(copy, f));
		if (r != null) f.ranges.set(copy.resolvedSym!, r);
	}
	const termCopy = cloneFresh(s.term, renames, ctx, true);
	const termRange = rangeOf(termCopy, f);
	const narrowTerm = narrowRange(termRange);
	const pre: Node[] = [];
	if (narrowTerm) {
		const accBounds = signedRange(s.acc.nodeType!);
		const span = typed(makeBinary(cloneNodeKeepSem(bound), "-", wide(cloneIdent(s.index, loc), loc), loc), i64);
		const sizeCall = typed(makeCall(compilerProcRef(ctx, "msBlockSizeOf", loc), [cloneIdent(s.acc, loc), span, int64(termRange!.lo, loc), int64(termRange!.hi, loc), makeBool(s.sub, loc), int64(accBounds.lo, loc), int64(accBounds.hi, loc), int64(REDUCE_BLOCK, loc)], loc), i64);
		const size = declareLocal(pre, ctx, "size", i64, sizeCall, DeclKind.Const, loc);
		(endCall.data as CallExprData).arguments[2] = makeIdentResolved(size, loc);
	}
	const folded = narrowTerm ? null : foldedCheck(termCopy, f);
	const valueRange = folded != null ? computedRange(termCopy, f) : termRange;
	const nonNegative = valueRange != null && valueRange.lo >= 0;
	const i32 = getSysType(TypeKind.Int32);
	const wrapped = folded != null ? wrappedOperands(termCopy, f, head, fast, ctx, loc) : null;
	const value = narrowTerm ? convert(sticky(termCopy, f), i32, loc) : wrapped != null ? wrappedValue(wrapped, loc) : folded != null ? wideValue(termCopy, f, loc) : sticky(termCopy, f);
	const termType = value.nodeType!;
	const sumType = narrowTerm ? i32 : wrappingSumType(bitsOfKind(peelToRepr(s.acc.nodeType)!.kind) == 64 ? s.acc.nodeType! : termType);
	const sum = declareLocal(head, ctx, "sum", sumType, zero(sumType, loc), DeclKind.Let, loc);
	const termSym = freshTempSym(ctx, "t", termType);
	const termDecl = makeVarDecl(termSym.name, value, DeclKind.Const, loc);
	termDecl.resolvedSym = termSym;
	termDecl.nodeType = termType;
	fast.push(termDecl);
	if (wrapped != null && wrapped.overflow != null) fast.push(assignTo(wrapped.overflow!, typed(makeBinary(makeIdentResolved(wrapped.overflow!, loc), "|", overflowBits(wrapped, termSym, loc), loc), i32), loc));
	fast.push(assignTo(sum, typed(makeBinary(makeIdentResolved(sum, loc), "+", convert(makeIdentResolved(termSym, loc), sumType, loc), loc), sumType), loc));
	const magType = wrappingSumType(termType);
	const magnitude = narrowTerm ? null : declareLocal(head, ctx, "mag", magType, zero(magType, loc), DeclKind.Let, loc);
	const varying = wrapped != null && wrapped.fixed != null ? (wrapped.fixedFirst ? wrapped.b! : wrapped.a) : null;
	const bits = varying != null ? magnitudeBits(varying, wrapped!.varyingNonNegative, loc, ctx) : magnitudeBits(termSym, nonNegative, loc, ctx);
	if (magnitude != null) fast.push(assignTo(magnitude, typed(makeBinary(makeIdentResolved(magnitude, loc), "|", convert(bits, magType, loc), loc), magType), loc));
	const one = makeIntNumber(1, loc);
	one.nodeType = indexType;
	fast.push(makeExprStmt(makeAssign(makeIdentResolved(j, loc), typed(makeBinary(makeIdentResolved(j, loc), "+", one, loc), indexType), loc), loc));
	declareBlockSpans(head, f, loc);
	for (const a of f.guarded) {
		const within = typed(makeCall(compilerProcRef(ctx, isSpan(a.nodeType) ? "msBlockWithinSpan" : "msBlockWithin", loc), [a, wide(cloneIdent(s.index, loc), loc), makeIdentResolved(end, loc)], loc), booleanType());
		head.push(markBad(bad, typed(makeUnaryNot(within, loc), booleanType()), loc));
	}
	for (const r of f.counterChecks) {
		const below = typed(makeBinary(wide(cloneIdent(s.index, loc), loc), "<", int64(r.lo, loc), loc), booleanType());
		const above = typed(makeBinary(makeIdentResolved(end, loc), ">", int64(r.hi + 1, loc), loc), booleanType());
		head.push(markBad(bad, typed(makeBinary(below, "||", above, loc), booleanType()), loc));
	}
	for (const c of s.asserts) head.push(markBad(bad, cloneNodeKeepSem(c), loc));
	const indexMax = narrowIndexMax(s.index, s.bounds);
	if (indexMax != null) head.push(markBad(bad, typed(makeBinary(makeIdentResolved(end, loc), ">", int64(indexMax, loc), loc), booleanType()), loc));
	const fastLoop = makeWhile(typed(makeBinary(wide(makeIdentResolved(j, loc), loc), "<", makeIdentResolved(end, loc), loc), booleanType()), makeBlock(fast, loc), loc);
	const u32 = getSysType(TypeKind.Uint32);
	for (const m of f.products!) {
		const decl = makeVarDecl(m.name, zero(u32, loc), DeclKind.Let, loc);
		decl.resolvedSym = m;
		decl.nodeType = u32;
		head.push(decl);
	}
	head.push(makeIf(typed(makeUnaryNot(makeIdentResolved(bad, loc), loc), booleanType()), makeBlock([fastLoop], loc), null, loc));
	for (let k = 0; k + 1 < f.products!.length; k += 2) {
		const fits = typed(makeCall(compilerProcRef(ctx, "msBlockProductFits", loc), [makeIdentResolved(f.products![k], loc), makeIdentResolved(f.products![k + 1], loc)], loc), booleanType());
		head.push(markBad(bad, typed(makeUnaryNot(fits, loc), booleanType()), loc));
	}
	const hi = magnitude == null ? null : declareLocal(head, ctx, "hi", i64, typed(makeCall(compilerProcRef(ctx, "msBlockMagnitude", loc), [makeIdentResolved(magnitude, loc)], loc), i64), DeclKind.Const, loc);
	let low = blockLow(hi, nonNegative, termRange, loc);
	let high = blockHigh(hi, termRange, loc);
	if (varying != null) {
		const range = typeRange(termType)!;
		const lowSym = declareLocal(head, ctx, "lo", i64, operandBound(wrapped!, hi!, false, loc), DeclKind.Const, loc);
		const highSym = declareLocal(head, ctx, "hi", i64, operandBound(wrapped!, hi!, true, loc), DeclKind.Const, loc);
		const below = typed(makeBinary(makeIdentResolved(lowSym, loc), "<", int64(range.lo, loc), loc), booleanType());
		const above = typed(makeBinary(makeIdentResolved(highSym, loc), ">", int64(range.hi, loc), loc), booleanType());
		head.push(markBad(bad, typed(makeBinary(below, "||", above, loc), booleanType()), loc));
		low = makeIdentResolved(lowSym, loc);
		high = makeIdentResolved(highSym, loc);
	} else if (wrapped != null) {
		head.push(markBad(bad, typed(makeBinary(makeIdentResolved(wrapped.overflow!, loc), "<", zero(i32, loc), loc), booleanType()), loc));
	} else if (folded != null) {
		const below = typed(makeBinary(blockLow(hi, nonNegative, termRange, loc), "<", int64(folded.lo, loc), loc), booleanType());
		const above = typed(makeBinary(blockHigh(hi, termRange, loc), ">", int64(folded.hi, loc), loc), booleanType());
		head.push(markBad(bad, typed(makeBinary(below, "||", above, loc), booleanType()), loc));
	}

	const guard = s.guard.length > 0 ? (cloneFresh(makeBlock(s.guard, loc), new HashMap<Symbol, Symbol>(), ctx, true).data as BlockStmtData).statements : [];
	const accType = s.acc.nodeType!;
	const accRange = signedRange(accType);
	const count = typed(makeBinary(makeIdentResolved(end, loc), "-", wide(cloneIdent(s.index, loc), loc), loc), i64);
	const fitsCall = typed(makeCall(compilerProcRef(ctx, "msBlockRangeFits", loc), [cloneIdent(s.acc, loc), count, low, high, makeBool(s.sub, loc), int64(accRange.lo, loc), int64(accRange.hi, loc)], loc), booleanType());
	const clean = typed(makeUnaryNot(makeIdentResolved(bad, loc), loc), booleanType());
	const fits = typed(makeBinary(clean, "&&", fitsCall, loc), booleanType());
	const total = narrowTerm
		? typed(makeCall(compilerProcRef(ctx, "msBlockSumOf", loc), [cloneIdent(s.acc, loc), makeIdentResolved(sum, loc), makeBool(s.sub, loc)], loc), i64)
		: typed(makeBinary(makeHiddenStdConv(cloneIdent(s.acc, loc), sumType, loc), s.sub ? "-" : "+", makeIdentResolved(sum, loc), loc), sumType);
	const take = makeBlock([
		makeExprStmt(makeAssign(cloneIdent(s.acc, loc), makeHiddenStdConv(total, accType, loc), loc), loc),
		makeExprStmt(makeAssign(cloneIdent(s.index, loc), narrow(makeIdentResolved(end, loc), indexType, loc), loc), loc),
	], loc);
	const inBlock = typed(makeBinary(wide(cloneIdent(s.index, loc), loc), "<", makeIdentResolved(end, loc), loc), booleanType());
	const checked = makeBlock([makeWhile(inBlock, w.whileBody, loc)], loc);
	head.push(makeIf(fits, take, checked, loc));
	const outer = makeWhile(w.whileCondition, makeBlock(guard.concat(head), loc), loc);
	return pre.length == 0 ? outer : makeBlock(pre.concat([outer]), loc);
}

function matchStoreLoop(loop: Node): StoreLoop | null {
	const b = boundedBody(loop);
	if (b == null) return null;
	const { index, bounds, stmts } = b;
	const stepAt = soleStepAt(stmts, index);
	if (stmts.length < 2 || stepAt < 0) return null;
	const body = stmts.slice(0, stepAt).concat(stmts.slice(stepAt + 1));
	const states: Symbol[] = [];
	const cursors: CursorBlock[] = [];
	let stores = 0;
	for (const st of body) {
		if (st.kind == NodeKind.VariableDecl) {
			const init = (st.data as VariableDeclData).initializer;
			if (st.resolvedSym == null || !isScalar(st.resolvedSym.symbolType) || init == null || !isPure(init, null)) return null;
		} else if (storedView(st, index) != null) {
			stores += 1;
		} else {
			const block = cursorBlock(st, index);
			if (block != null) {
				cursors.push(block);
				stores += 1;
				continue;
			}
			const state = steppedState(st, index);
			if (state == null) return null;
			states.push(state);
		}
	}
	if (stores == 0) return null;
	for (const c of cursors) {
		if (!cursorStandsAlone(c, body, bounds, index)) return null;
	}
	for (const v of states) {
		let readsIt = 0;
		for (const st of body) {
			if (reads(st, v)) readsIt += 1;
		}
		for (const b of bounds) {
			if (reads(b, v)) return null;
		}
		if (readsIt != 1) return null;
	}
	const views: Symbol[] = [];
	for (const st of body) {
		if (!collectViews(st, views)) return null;
	}
	for (const st of body) {
		for (const target of views) {
			const own = storedView(st, index) == target;
			const read = own ? reads(((st.data as ExprStmtData).expr.data as BinaryExprData).right, target) : reads(st, target);
			if (read && storesInto(body, target, index)) return null;
		}
	}
	for (const b of bounds) {
		if (reads(b, index.resolvedSym!) && !sameLocal(b, index)) return null;
	}
	return { index, bounds, guard: b.guard, body, states, views, cursors };
}

// The one step of the index, with no read of the index after it, so the body runs as if the step came last.
function soleStepAt(stmts: Node[], index: Node): int32 {
	let at: int32 = -1;
	for (let k: int32 = 0; k < stmts.length; k++) {
		if (isStep(stmts[k], index)) {
			if (at >= 0) return -1;
			at = k;
		} else if (at >= 0 && reads(stmts[k], index.resolvedSym!)) return -1;
	}
	return at;
}

// `if (C) { view[k] = e; ...; k = k + 1 }`: stores at a cursor that a step may skip.
function cursorBlock(st: Node, index: Node): CursorBlock | null {
	if (st.kind != NodeKind.IfStmt) return null;
	const d = st.data as IfStmtData;
	if (d.alternate != null && (d.alternate.kind != NodeKind.BlockStmt || flatStatements(d.alternate).length != 0)) return null;
	if (d.consequent.kind != NodeKind.BlockStmt || !isBoolean(d.condition.nodeType) || !isPure(d.condition, null)) return null;
	const inner = flatStatements(d.consequent);
	if (inner.length < 2 || inner[0].kind != NodeKind.ExprStmt) return null;
	const first = (inner[0].data as ExprStmtData).expr;
	if (first.kind != NodeKind.BinaryExpr || (first.data as BinaryExprData).left.kind != NodeKind.ArrayAccess) return null;
	const cursor = ((first.data as BinaryExprData).left.data as ArrayAccessData).index;
	if (!isSignedLocal(cursor) || sameLocal(cursor, index)) return null;
	const last = inner[inner.length - 1];
	if (!isStep(last, cursor)) return null;
	const stores = inner.slice(0, inner.length - 1);
	for (const s of stores) {
		if (storedView(s, cursor) == null) return null;
	}
	return { stmt: st, cond: d.condition, stores, cursor };
}

function storedValue(store: Node): Node {
	return ((store.data as ExprStmtData).expr.data as BinaryExprData).right;
}

// Nothing but the block itself reads its cursor or the views it stores into, and no store of it reads either.
function cursorStandsAlone(c: CursorBlock, body: Node[], bounds: Node[], index: Node): boolean {
	const owned: Symbol[] = [c.cursor.resolvedSym!];
	for (const s of c.stores) {
		const view = storedView(s, c.cursor)!;
		if (storesInto(body, view, index)) return false;
		if (!owned.includes(view)) owned.push(view);
	}
	for (const sym of owned) {
		if (reads(c.cond, sym)) return false;
		for (const s of c.stores) {
			if (reads(storedValue(s), sym)) return false;
		}
		for (const st of body) {
			if (st != c.stmt && reads(st, sym)) return false;
		}
		for (const b of bounds) {
			if (reads(b, sym)) return false;
		}
	}
	return true;
}

function storedView(stmt: Node, index: Node): Symbol | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr || (e.data as BinaryExprData).operator != "=") return null;
	const d = e.data as BinaryExprData;
	if (d.left.kind != NodeKind.ArrayAccess) return null;
	const slot = d.left.data as ArrayAccessData;
	if (slot.array.kind != NodeKind.Identifier || !isWholeArrayView(slot.array) || !sameLocal(slot.index, index)) return null;
	if (!isIntegral(elementType(slot.array)) || !isIntegral(d.right.nodeType) || !isPure(d.right, null)) return null;
	return slot.array.resolvedSym;
}

function storesInto(body: Node[], view: Symbol, index: Node): boolean {
	for (const st of body) {
		if (storedView(st, index) == view) return true;
	}
	return false;
}

function steppedState(stmt: Node, index: Node): Symbol | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr) return null;
	const d = e.data as BinaryExprData;
	if ((d.operator != "+=" && d.operator != "-=") || d.left.kind != NodeKind.Identifier || d.left.resolvedSym == null || sameLocal(d.left, index)) return null;
	const r = peelToRepr(d.left.nodeType);
	const float = r != null && (r.kind == TypeKind.Number || r.kind == TypeKind.Float64);
	return float && d.right.kind == NodeKind.NumberLiteral ? d.left.resolvedSym : null;
}

function collectViews(n: Node, views: Symbol[]): boolean {
	if (n.kind == NodeKind.ArrayAccess || n.kind == NodeKind.MemberExpr) {
		const a = n.kind == NodeKind.ArrayAccess ? (n.data as ArrayAccessData).array : (n.data as MemberExprData).object;
		if (elementType(a) != null) {
			if (a.kind != NodeKind.Identifier || !isWholeArrayView(a)) return false;
			if (!views.includes(a.resolvedSym!)) views.push(a.resolvedSym!);
		}
	}
	let ok = true;
	forEachChild(n, (c: Node): void => {
		if (ok && !collectViews(c, views)) ok = false;
	});
	return ok;
}

function isWholeArrayView(a: Node): boolean {
	return a.resolvedSym != null && isSpan(a.nodeType) && hasFlag(a.resolvedSym!, SymbolFlag.WholeArrayView);
}

function storeLoop(s: StoreLoop, loop: Node, ctx: TransformContext): Node {
	const w = loop.data as WhileStmtData;
	const loc = loop.location;
	const i64 = getSysType(TypeKind.Int64);
	const indexType = s.index.nodeType!;
	const head: Node[] = [];
	const end = declareLocal(head, ctx, "end", i64, blockEnd(s.index, s.bounds, loc, ctx), DeclKind.Const, loc);
	const bad = declareLocal(head, ctx, "bad", stickyWordType(), zero(stickyWordType(), loc), DeclKind.Let, loc);
	const j = declareLocal(head, ctx, "j", indexType, cloneIdent(s.index, loc), DeclKind.Let, loc);
	const renames = new HashMap<Symbol, Symbol>();
	renames.set(s.index.resolvedSym!, j);
	const copies: Symbol[] = [];
	for (const v of s.states) {
		const copy = declareLocal(head, ctx, "state", v.symbolType!, makeIdentResolved(v, loc), DeclKind.Let, loc);
		renames.set(v, copy);
		copies.push(copy);
	}
	const f: Fast = { bad, counters: new HashSet<Symbol>(), guarded: [], spans: [], ranges: new HashMap<Symbol, Range>(), counterChecks: [], products: null, ctx, loc };
	f.counters.add(j);
	const fast: Node[] = [];
	const stored: Symbol[] = [];
	const taken: Node[] = [];
	for (const st of s.body) {
		const block = cursorBlockOf(s, st);
		if (block != null) {
			const cursor = block.cursor.resolvedSym!;
			const room = typed(makeBinary(makeIdentResolved(end, loc), "-", wide(cloneIdent(s.index, loc), loc), loc), i64);
			const copy = declareLocal(head, ctx, "cursor", cursor.symbolType!, cloneIdent(block.cursor, loc), DeclKind.Let, loc);
			renames.set(cursor, copy);
			const kept: Node[] = [];
			for (const store of block.stores) {
				const target = storedView(store, block.cursor)!;
				const slot = makeCall(generatedProcRef(ctx, "msSpanAccessUnchecked", loc), [makeIdentResolved(target, loc), makeIdentResolved(copy, loc)], loc);
				slot.nodeType = ((store.data as ExprStmtData).expr.data as BinaryExprData).left.nodeType;
				kept.push(makeExprStmt(makeAssign(slot, sticky(cloneFresh(storedValue(store), renames, ctx, true), f), loc), loc));
				if (!stored.includes(target)) {
					stored.push(target);
					const fits = typed(makeCall(compilerProcRef(ctx, "msBlockRoomSpan", loc), [makeIdentResolved(target, loc), wide(cloneIdent(block.cursor, loc), loc), cloneNodeKeepSem(room)], loc), booleanType());
					head.push(markBad(bad, typed(makeUnaryNot(fits, loc), booleanType()), loc));
				}
			}
			const next = makeIntNumber(1, loc);
			next.nodeType = cursor.symbolType!;
			kept.push(makeExprStmt(makeAssign(makeIdentResolved(copy, loc), typed(makeBinary(makeIdentResolved(copy, loc), "+", next, loc), cursor.symbolType!), loc), loc));
			fast.push(makeIf(sticky(cloneFresh(block.cond, renames, ctx, true), f), makeBlock(kept, loc), null, loc));
			taken.push(assignTo(cursor, makeIdentResolved(copy, loc), loc));
			continue;
		}
		const view = storedView(st, s.index);
		if (view != null) {
			const d = (st.data as ExprStmtData).expr.data as BinaryExprData;
			const value = sticky(cloneFresh(d.right, renames, ctx, true), f);
			const slot = makeCall(generatedProcRef(ctx, "msSpanAccessUnchecked", loc), [makeIdentResolved(view, loc), makeIdentResolved(j, loc)], loc);
			slot.nodeType = d.left.nodeType;
			fast.push(makeExprStmt(makeAssign(slot, value, loc), loc));
			f.guarded.push(makeIdentResolved(view, loc));
			if (!stored.includes(view)) stored.push(view);
			continue;
		}
		const copy = cloneFresh(st, renames, ctx, true);
		if (st.kind == NodeKind.VariableDecl) {
			const init = (copy.data as VariableDeclData).initializer;
			if (copy.resolvedSym != null && init != null && isIntegral(copy.resolvedSym!.symbolType) && counterOf(init, f.counters) != null) f.counters.add(copy.resolvedSym!);
			const r = copy.resolvedSym != null && init != null ? wrap(rangeOf(init, f), copy.resolvedSym!.symbolType) : null;
			fast.push(sticky(copy, f));
			if (r != null) f.ranges.set(copy.resolvedSym!, r);
		} else fast.push(copy);
	}
	const one = makeIntNumber(1, loc);
	one.nodeType = indexType;
	fast.push(makeExprStmt(makeAssign(makeIdentResolved(j, loc), typed(makeBinary(makeIdentResolved(j, loc), "+", one, loc), indexType), loc), loc));
	declareBlockSpans(head, f, loc);
	for (const a of f.guarded) {
		const within = typed(makeCall(compilerProcRef(ctx, isSpan(a.nodeType) ? "msBlockWithinSpan" : "msBlockWithin", loc), [a, wide(cloneIdent(s.index, loc), loc), makeIdentResolved(end, loc)], loc), booleanType());
		head.push(markBad(bad, typed(makeUnaryNot(within, loc), booleanType()), loc));
	}
	for (const r of f.counterChecks) {
		const below = typed(makeBinary(wide(cloneIdent(s.index, loc), loc), "<", int64(r.lo, loc), loc), booleanType());
		const above = typed(makeBinary(makeIdentResolved(end, loc), ">", int64(r.hi + 1, loc), loc), booleanType());
		head.push(markBad(bad, typed(makeBinary(below, "||", above, loc), booleanType()), loc));
	}
	for (const target of stored) {
		for (const v of s.views) {
			if (v == target) continue;
			const same = typed(makeCall(compilerProcRef(ctx, "msBlockSameData", loc), [makeIdentResolved(target, loc), makeIdentResolved(v, loc)], loc), booleanType());
			head.push(markBad(bad, same, loc));
		}
	}
	const fastLoop = makeWhile(typed(makeBinary(wide(makeIdentResolved(j, loc), loc), "<", makeIdentResolved(end, loc), loc), booleanType()), makeBlock(fast, loc), loc);
	head.push(makeIf(typed(makeUnaryNot(makeIdentResolved(bad, loc), loc), booleanType()), makeBlock([fastLoop], loc), null, loc));
	const take: Node[] = [];
	for (let k = 0; k < s.states.length; k++) take.push(assignTo(s.states[k], makeIdentResolved(copies[k], loc), loc));
	for (const t of taken) take.push(t);
	take.push(makeExprStmt(makeAssign(cloneIdent(s.index, loc), narrow(makeIdentResolved(end, loc), indexType, loc), loc), loc));
	const inBlock = typed(makeBinary(wide(cloneIdent(s.index, loc), loc), "<", makeIdentResolved(end, loc), loc), booleanType());
	const checked = makeBlock([makeWhile(inBlock, w.whileBody, loc)], loc);
	head.push(makeIf(typed(makeUnaryNot(makeIdentResolved(bad, loc), loc), booleanType()), makeBlock(take, loc), checked, loc));
	const guard = s.guard.length > 0 ? (cloneFresh(makeBlock(s.guard, loc), new HashMap<Symbol, Symbol>(), ctx, true).data as BlockStmtData).statements : [];
	return makeWhile(w.whileCondition, makeBlock(guard.concat(head), loc), loc);
}

function cursorBlockOf(s: StoreLoop, st: Node): CursorBlock | null {
	for (const c of s.cursors) {
		if (c.stmt == st) return c;
	}
	return null;
}

function blockEnd(index: Node, bounds: Node[], loc: SourceLocation, ctx: TransformContext): Node {
	const i64 = getSysType(TypeKind.Int64);
	let bound = wide(cloneNodeKeepSem(bounds[0]), loc);
	for (let k = 1; k < bounds.length; k++) {
		const next = wide(cloneNodeKeepSem(bounds[k]), loc);
		const less = typed(makeBinary(bound, "<", next, loc), booleanType());
		bound = typed(makeConditional(less, cloneNodeKeepSem(bound), cloneNodeKeepSem(next), loc), i64);
	}
	return typed(makeCall(compilerProcRef(ctx, "msBlockEndOf", loc), [wide(cloneIdent(index, loc), loc), bound, int64(REDUCE_BLOCK, loc)], loc), i64);
}

// The block's magnitude bound always holds -1 and 0, so only a check that lets both through can be tested on it.
function foldedCheck(term: Node, f: Fast): Range | null {
	if (term.kind != NodeKind.CallExpr || stickyName(term) == "") return null;
	if (term.flags.has(NodeFlag.IntCheck) && typeRange(term.nodeType) == null) return null;
	const r = acceptedRange(term, f);
	return r != null && r.lo < 0 && r.hi >= 0 ? r : null;
}

function wrappedOperands(term: Node, f: Fast, head: Node[], out: Node[], ctx: TransformContext, loc: SourceLocation): Wrapped | null {
	const k = peelToRepr(term.nodeType);
	if (!term.flags.has(NodeFlag.IntCheck) || k == null || k.kind != TypeKind.Int32) return null;
	const name = calleeName(term);
	const op = name.startsWith("msNeg") ? "neg" : arithOp(name);
	if (op != "+" && op != "-" && op != "neg") return null;
	const args = (term.data as CallExprData).arguments;
	for (const a of args) {
		if (!within(rangeOf(a, f), typeRange(term.nodeType)!)) return null;
	}
	const first = rangeOf(args[0], f);
	const second = op == "neg" ? null : rangeOf(args[1], f);
	const fixedFirst = narrowRange(first) && !narrowRange(second);
	const fixed = fixedFirst ? first : narrowRange(second) && !narrowRange(first) ? second : null;
	const varyingRange = fixedFirst ? second : first;
	const i32 = term.nodeType!;
	const overflow = fixed != null ? null : declareLocal(head, ctx, "ovf", i32, zero(i32, loc), DeclKind.Let, loc);
	const a = declareLocal(out, ctx, "a", i32, convert(sticky(args[0], f), i32, loc), DeclKind.Const, loc);
	const b = op == "neg" ? null : declareLocal(out, ctx, "b", i32, convert(sticky(args[1], f), i32, loc), DeclKind.Const, loc);
	return { op, a, b, overflow, fixed, fixedFirst, varyingNonNegative: varyingRange != null && varyingRange.lo >= 0 };
}

function operandBound(w: Wrapped, mag: Symbol, upper: boolean, loc: SourceLocation): Node {
	const i64 = getSysType(TypeKind.Int64);
	const r = w.fixed!;
	const vlo = w.varyingNonNegative ? int64(0, loc) : typed(makeBinary(int64(-1, loc), "-", makeIdentResolved(mag, loc), loc), i64);
	const vhi = makeIdentResolved(mag, loc);
	if (w.op == "+") return typed(makeBinary(upper ? vhi : vlo, "+", int64(upper ? r.hi : r.lo, loc), loc), i64);
	if (!w.fixedFirst) return typed(makeBinary(upper ? vhi : vlo, "-", int64(upper ? r.lo : r.hi, loc), loc), i64);
	return typed(makeBinary(int64(upper ? r.hi : r.lo, loc), "-", upper ? vlo : vhi, loc), i64);
}

function wrappedValue(w: Wrapped, loc: SourceLocation): Node {
	const u32 = getSysType(TypeKind.Uint32);
	const left = w.op == "neg" ? zero(u32, loc) : makeHiddenStdConv(makeIdentResolved(w.a, loc), u32, loc);
	const right = makeHiddenStdConv(makeIdentResolved(w.b != null ? w.b! : w.a, loc), u32, loc);
	return makeHiddenStdConv(typed(makeBinary(left, w.op == "neg" ? "-" : w.op, right, loc), u32), w.a.symbolType!, loc);
}

function overflowBits(w: Wrapped, t: Symbol, loc: SourceLocation): Node {
	const i32 = w.a.symbolType!;
	const x = (l: Symbol, r: Symbol): Node => typed(makeBinary(makeIdentResolved(l, loc), "^", makeIdentResolved(r, loc), loc), i32);
	if (w.op == "neg") return typed(makeBinary(makeIdentResolved(w.a, loc), "&", makeIdentResolved(t, loc), loc), i32);
	const first = w.op == "+" ? x(w.a, t) : x(w.a, w.b!);
	const second = w.op == "+" ? x(w.b!, t) : x(w.a, t);
	return typed(makeBinary(first, "&", second, loc), i32);
}

function wideValue(n: Node, f: Fast, loc: SourceLocation): Node {
	const i64 = getSysType(TypeKind.Int64);
	const name = calleeName(n);
	const args: Node[] = [];
	for (const a of (n.data as CallExprData).arguments) args.push(sticky(a, f));
	if (!n.flags.has(NodeFlag.IntCheck)) return wide(args[0], loc);
	if (name.startsWith("msNeg")) return typed(makeBinary(int64(0, loc), "-", wide(args[0], loc), loc), i64);
	return typed(makeBinary(wide(args[0], loc), arithOp(name), wide(args[1], loc), loc), i64);
}

function wrappingSumType(t: Type): Type {
	const r = peelToRepr(t);
	return getSysType(r != null && bitsOfKind(r.kind) == 64 ? TypeKind.Uint64 : TypeKind.Uint32);
}

function magnitudeBits(term: Symbol, nonNegative: boolean, loc: SourceLocation, ctx: TransformContext): Node {
	const t = term.symbolType!;
	const k = peelToRepr(t)!.kind;
	if (nonNegative || !isSignedKind(k)) return makeIdentResolved(term, loc);
	const u = wrappingSumType(t);
	const name = bitsOfKind(k) == 64 ? "msTermMagnitudeU64" : "msTermMagnitudeU32";
	return typed(makeCall(compilerProcRef(ctx, name, loc), [makeIdentResolved(term, loc)], loc), u);
}

function blockLow(hi: Symbol | null, nonNegative: boolean, r: Range | null, loc: SourceLocation): Node {
	if (hi == null) return int64(r!.lo, loc);
	return nonNegative ? int64(0, loc) : typed(makeBinary(int64(-1, loc), "-", makeIdentResolved(hi, loc), loc), getSysType(TypeKind.Int64));
}

function blockHigh(hi: Symbol | null, r: Range | null, loc: SourceLocation): Node {
	return hi == null ? int64(r!.hi, loc) : makeIdentResolved(hi, loc);
}

function assignTo(sym: Symbol, value: Node, loc: SourceLocation): Node {
	return makeExprStmt(makeAssign(makeIdentResolved(sym, loc), value, loc), loc);
}

// ===== Helpers =====

function stickyWordType(): Type {
	return getSysType(TypeKind.Uint32);
}

function markBad(bad: Symbol, outside: Node, loc: SourceLocation): Node {
	const word = stickyWordType();
	return makeExprStmt(makeAssign(makeIdentResolved(bad, loc), typed(makeBinary(makeIdentResolved(bad, loc), "|", convert(outside, word, loc), loc), word), loc), loc);
}

function declareLocal(out: Node[], ctx: TransformContext, name: string, t: Type, init: Node, kind: DeclKind, loc: SourceLocation): Symbol {
	const sym = freshTempSym(ctx, name, t);
	const decl = makeVarDecl(sym.name, init, kind, loc);
	decl.resolvedSym = sym;
	decl.nodeType = t;
	out.push(decl);
	return sym;
}

function typed(n: Node, t: Type): Node {
	n.nodeType = t;
	return n;
}

function int64(v: int64, loc: SourceLocation): Node {
	const n = makeIntNumber(v, loc);
	n.nodeType = getSysType(TypeKind.Int64);
	return n;
}

function makeUnaryNot(operand: Node, loc: SourceLocation): Node {
	return makeBinary(operand, "==", makeBool(false, loc), loc);
}

function wide(n: Node, loc: SourceLocation): Node {
	return convert(n, getSysType(TypeKind.Int64), loc);
}

function convert(n: Node, t: Type, loc: SourceLocation): Node {
	const r = peelToRepr(n.nodeType);
	return r != null && r.kind == peelToRepr(t)!.kind ? n : makeHiddenStdConv(n, t, loc);
}

function zero(t: Type, loc: SourceLocation): Node {
	const n = makeIntNumber(0, loc);
	n.nodeType = t;
	return n;
}

function narrow(n: Node, t: Type, loc: SourceLocation): Node {
	const r = peelToRepr(t);
	return r != null && r.kind == TypeKind.Int64 ? n : makeHiddenStdConv(n, t, loc);
}

function reads(n: Node, sym: Symbol): boolean {
	if (n.kind == NodeKind.Identifier && n.resolvedSym == sym) return true;
	let found = false;
	forEachChild(n, (c: Node): void => {
		if (!found && reads(c, sym)) found = true;
	});
	return found;
}

function isIntegral(t: Type | null): boolean {
	const r = peelToRepr(t);
	if (r == null) return false;
	return match (r.kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64 => true,
		TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64 | TypeKind.Char => true,
		_ => false,
	};
}

function isScalar(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && (isIntegral(t) || isBoolean(t) || r.kind == TypeKind.Number || r.kind == TypeKind.Float64 || r.kind == TypeKind.Float32);
}

function isUint64(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && r.kind == TypeKind.Uint64;
}

function isBoolean(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && (r.kind == TypeKind.Boolean || r.kind == TypeKind.BooleanLiteral);
}

function signedKindOf(t: Type | null): TypeKind | null {
	const r = peelToRepr(t);
	return r != null && isSignedKind(r.kind) ? r.kind : null;
}

function isSignedLocal(n: Node): boolean {
	return n.kind == NodeKind.Identifier && n.resolvedSym != null && signedKindOf(n.nodeType) != null;
}

function sameLocal(n: Node, local: Node): boolean {
	return n.kind == NodeKind.Identifier && n.resolvedSym != null && n.resolvedSym == local.resolvedSym;
}

function arrayRoot(a: Node): Symbol | null {
	const id = a.kind == NodeKind.HiddenDeref ? (a.data as HiddenDerefData).expr : a;
	if (id.kind != NodeKind.Identifier || id.resolvedSym == null) return null;
	return elementType(a) != null ? id.resolvedSym : null;
}

function elementType(a: Node): Type | null {
	let t = a.nodeType != null ? peelTransparentInstance(a.nodeType) : null;
	if (t != null && t.kind == TypeKind.Ref && t.typeReturn != null) t = peelTransparentInstance(t.typeReturn);
	return t != null && (t.kind == TypeKind.Array || t.kind == TypeKind.Span) ? t.typeReturn : null;
}

function isSpan(t: Type | null): boolean {
	return t != null && peelTransparentInstance(t).kind == TypeKind.Span;
}

// Read an array through a Span bound once per block: through its heap cell a keys() sum of 65536 int32
// measured 1.15 us against 1.01 (rtx, clang 21 -O2 -march=native, 2026-11-19).
function blockSpanOf(array: Node, elem: Type | null, f: Fast): Symbol | null {
	const root = array.kind == NodeKind.HiddenDeref ? (array.data as HiddenDerefData).expr : array;
	if (root.kind != NodeKind.Identifier || root.resolvedSym == null || elem == null) return null;
	for (const b of f.spans) {
		if (b.array == root.resolvedSym) return b.span;
	}
	const span = freshTempSym(f.ctx, "span", createSpan(elem));
	f.spans.push({ array: root.resolvedSym!, source: array, span });
	return span;
}

function declareBlockSpans(head: Node[], f: Fast, loc: SourceLocation): void {
	for (const b of f.spans) {
		const spanType = b.span.symbolType!;
		const decl = makeVarDecl(b.span.name, arraySpanLiteral(clonePlace(b.source, loc), spanType.typeReturn, spanType, loc, f.ctx), DeclKind.Const, loc);
		decl.resolvedSym = b.span;
		decl.nodeType = spanType;
		head.push(decl);
	}
}

function arrayValue(a: Node, loc: SourceLocation): Node {
	const c = clonePlace(a, loc);
	if (c.nodeType != null && c.nodeType.kind == TypeKind.Ref) return makeHiddenDeref(c, loc);
	return c;
}
