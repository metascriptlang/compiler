// uint32 locals held as int32 bits (JS backend) — docs/LANG.md §Sized Integer Types.
//
// lowerIntArithJS trims every uint32 result with `>>> 0`, so the value is the unsigned one wherever it is read.
// A bitwise operator, a shift, `~`, Math.imul and a `+`/`-` chain under one of them read an operand modulo 2^32,
// so a routine whose uint32 locals are read only there gives every program the same result whether they hold the
// value or its int32 bits. Such a routine stores `| 0` where the trim was and takes `| 0` once on a value loaded
// from elsewhere, so the engine carries every one of them across its loop in a 32-bit register. One local read
// anywhere else (a comparison, an argument, a return, a capture) leaves the whole routine as it was, and so does a
// routine that stores none of them inside a loop, because a kernel holding only some locals that way, or
// straight-line code holding them, measured slower; the numbers are in the doc above.

import { Node, NodeKind, Symbol, TypeKind, BinaryExprData, UnaryExprData, CallExprData, MemberExprData, VariableDeclData, ForStmtData, NumberLiteralData } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { isRoutineNode } from "../../ast/shape";
import { isAssignOp } from "../../ast/operators";
import { peelToRepr } from "../../checker/types";
import { makeBinary, makeNumber } from "../util";

class Scan {
	locals: HashSet<Symbol>;
	decls: Node[];
	stores: Node[];
	readsModulo: boolean;
	storesInLoop: boolean;
}

const longestChain = 32;

export function holdUint32BitsJS(program: Node): Node {
	eachRoutine(program);
	return program;
}

function eachRoutine(node: Node): void {
	if (node == null) return;
	if (isRoutineNode(node)) holdInRoutine(node);
	forEachChild(node, (c: Node): void => eachRoutine(c));
}

function holdInRoutine(routine: Node): void {
	const scan: Scan = { locals: new HashSet<Symbol>(), decls: [], stores: [], readsModulo: true, storesInLoop: false };
	forEachChild(routine, (c: Node): void => collectLocals(c, scan));
	if (scan.decls.length == 0) return;
	const path: Node[] = [routine];
	forEachChild(routine, (c: Node): void => classify(c, path, false, scan));
	if (!scan.readsModulo || !scan.storesInLoop) return;
	for (const decl of scan.decls) {
		const v = decl.data as VariableDeclData;
		if (v.initializer != null) v.initializer = asInt32Bits(v.initializer, scan);
	}
	for (const assign of scan.stores) {
		const d = assign.data as BinaryExprData;
		d.right = asInt32Bits(d.right, scan);
	}
}

function isUint32(sym: Symbol): boolean {
	const t = peelToRepr(sym.symbolType);
	return t != null && t.kind == TypeKind.Uint32;
}

function isLocal(node: Node, scan: Scan): boolean {
	const sym = node.resolvedSym;
	return node.kind == NodeKind.Identifier && sym != null && scan.locals.has(sym);
}

function collectLocals(node: Node, scan: Scan): void {
	if (node == null || isRoutineNode(node)) return;
	const sym = node.resolvedSym;
	if (node.kind == NodeKind.VariableDecl && sym != null && isUint32(sym) && !scan.locals.has(sym)) {
		scan.locals.add(sym);
		scan.decls.push(node);
	}
	forEachChild(node, (c: Node): void => collectLocals(c, scan));
}

/** Clears `readsModulo` at the first read of a local that does not reduce modulo 2^32, and records each plain store. */
function classify(node: Node, path: Node[], nested: boolean, scan: Scan): void {
	if (node == null || !scan.readsModulo) return;
	if (isLocal(node, scan)) {
		if (nested || !readOrStore(node, path, scan)) scan.readsModulo = false;
		return;
	}
	path.push(node);
	const inner = nested || isRoutineNode(node);
	forEachChild(node, (c: Node): void => classify(c, path, inner, scan));
	path.pop();
}

function readOrStore(ident: Node, path: Node[], scan: Scan): boolean {
	const parent = path[path.length - 1];
	if (parent.kind == NodeKind.BinaryExpr) {
		const d = parent.data as BinaryExprData;
		if (isAssignOp(d.operator) && d.left == ident) {
			if (d.operator != "=" || !isStatementValue(parent, path[path.length - 2])) return false;
			scan.stores.push(parent);
			if (path.some((n: Node): boolean => isLoop(n))) scan.storesInLoop = true;
			return true;
		}
		if (d.operator == "=" && d.right == ident) return isLocal(d.left, scan) && isStatementValue(parent, path[path.length - 2]);
	}
	if (parent.kind == NodeKind.VariableDecl && (parent.data as VariableDeclData).initializer == ident) {
		const target = parent.resolvedSym;
		return target != null && scan.locals.has(target);
	}
	return readsModulo32(path, path.length - 1);
}

function isLoop(node: Node): boolean {
	return node.kind == NodeKind.ForStmt || node.kind == NodeKind.WhileStmt || node.kind == NodeKind.DoWhileStmt || node.kind == NodeKind.ForOfStmt;
}

/** An assignment whose value nothing reads: an expression statement or a for loop's update. */
function isStatementValue(assign: Node, parent: Node): boolean {
	if (parent.kind == NodeKind.ExprStmt) return true;
	return parent.kind == NodeKind.ForStmt && (parent.data as ForStmtData).forUpdate == assign;
}

/** Whether the operator at `path[at]` reduces the operand below it modulo 2^32, through a uint32 `+`/`-` chain. */
function readsModulo32(path: Node[], at: int32): boolean {
	let i = at;
	while (i > 0 && at - i < longestChain && isUint32Sum(path[i])) i -= 1;
	return isModuloReader(path[i]);
}

function isUint32Sum(node: Node): boolean {
	if (node.kind != NodeKind.BinaryExpr) return false;
	const op = (node.data as BinaryExprData).operator;
	if (op != "+" && op != "-") return false;
	const t = peelToRepr(node.nodeType);
	return t != null && t.kind == TypeKind.Uint32;
}

function isModuloReader(node: Node): boolean {
	if (node.kind == NodeKind.UnaryExpr) return (node.data as UnaryExprData).unaryOp == "~";
	if (node.kind == NodeKind.CallExpr) return isImul(node);
	if (node.kind != NodeKind.BinaryExpr) return false;
	return match ((node.data as BinaryExprData).operator) {
		"&" | "|" | "^" | "<<" | ">>" | ">>>" => true,
		_ => false,
	};
}

function isImul(call: Node): boolean {
	const callee = (call.data as CallExprData).callee;
	return callee.kind == NodeKind.MemberExpr && (callee.data as MemberExprData).property == "imul";
}

/**
 * The value as int32 bits: the uint32 trim becomes `| 0`; a bitwise result, a small literal and another held local
 * already are; anything else takes `| 0`.
 */
function asInt32Bits(value: Node, scan: Scan): Node {
	if (value.kind == NodeKind.BinaryExpr) {
		const d = value.data as BinaryExprData;
		if (d.operator == ">>>" && isLiteralCount(d.right, 0)) {
			d.operator = "|";
			return value;
		}
		if (d.operator == "&" || d.operator == "|" || d.operator == "^" || d.operator == "<<" || d.operator == ">>") return value;
	}
	if (value.kind == NodeKind.UnaryExpr && (value.data as UnaryExprData).unaryOp == "~") return value;
	if (value.kind == NodeKind.CallExpr && isImul(value)) return value;
	if (value.kind == NodeKind.NumberLiteral && (value.data as NumberLiteralData).value < 2147483648) return value;
	if (isLocal(value, scan)) return value;
	const bits = makeBinary(value, "|", makeNumber(0, value.location), value.location);
	bits.nodeType = value.nodeType;
	return bits;
}

function isLiteralCount(node: Node, count: number): boolean {
	return node.kind == NodeKind.NumberLiteral && (node.data as NumberLiteralData).value == count;
}
