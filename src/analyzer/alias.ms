// Alias Analysis — reference-aligned path-level alias comparison
//
// Determines if two memory locations (AST node paths) can alias.
// Used by DRC injection to decide move vs copy and self-alias safety.
//
// Reference: alias analysis module (~129 lines)
//
// Core API:
//   aliases(obj, field): AliasKind     — path decomposition + comparison
//   isAnalysableFieldAccess(n)        — ownership gatekeeper
//   deepAliases(dest, ri): boolean     — recursive self-alias check
//   skipConvDfa(n): Node               — strip transparent wrappers
//   collectWrites(n, writes)          — roots a node may write, through casts and conversions
//   readsAnyOf(n, writes): boolean     — whether a node reads one of those roots

import { Node, NodeKind, Symbol, Type, TypeKind, IdentifierData, MemberExprData, ArrayAccessData, NumberLiteralData, HiddenDerefData, HiddenStdConvData, TypeAssertionData, CallExprData, ObjectLiteralData, ArrayLiteralData, NewExprData, SpreadExprData, BinaryExprData, UnaryExprData, ConditionalExprData, ExprStmtData, MoveExprData, OutExprData, UpdateExprData, SymbolKind } from "../ast/node";
import { forEachChild, isFuncBoundary } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { SymbolFlag, hasFlag, setFlag, isCursorSym, makeSymbol } from "../checker/symbol";
import { noneType, peelToStructOrUnion, isDiscriminatedUnion, getDiscriminantName, findSharedUnitDiscriminant, findSharedEnumDiscriminant, unwrapRefNullUnion, isMaybeType, unwrapMaybeType, isTagCarriedUnion, matchUnionBehindInstance, instantiatedUnionBehind, isCountedRef, isLiteralSet, createRef, createArray } from "../checker/types";
import { makeHiddenDeref } from "../transform/util";
import { getBody, makeTestSym, attachSymAll } from "./testSupport";
import { checkedScalarTarget } from "../transform/native/intCheckInject";

// ===== AliasKind =====

export enum AliasKind {
	Yes,    // definitely same or containing location (x contains x.f)
	No,     // definitely disjoint (x.f vs x.g)
	Maybe,  // cannot determine statically (runtime index: x[i] vs x[j])
}

// ===== skipConvDfa — strip transparent wrappers =====
// Reference: strip transparent wrappers (type conversions, hidden addr/deref) to reach the real node.

export function skipConvDfa(n: Node): Node {
	if (n == null) return n;
	return match (n.kind) {
		NodeKind.TypeAssertion => skipConvDfa((n.data as TypeAssertionData).asExpr),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => skipConvDfa((n.data as HiddenStdConvData).convExpr),
		_ => n,
	};
}

export function isUnionProjection(node: Node): boolean {
	if (node.kind != NodeKind.HiddenSubConv || node.variantSlot <= 0) return false;
	const target = (node.data as HiddenStdConvData).convType;
	if (target == null) return false;
	if (unwrapRefNullUnion(target) != null) return true;
	if (isMaybeType(target)) return !isTagCarriedUnion(unwrapMaybeType(target));
	return !isTagCarriedUnion(matchUnionBehindInstance(target));
}

export function isUnionSlotLocation(node: Node): boolean {
	if (!isUnionProjection(node)) return false;
	const d = node.data as HiddenStdConvData;
	const target = d.convType!;
	if (isMaybeType(target) || unwrapRefNullUnion(target) != null) return false;
	if (instantiatedUnionBehind(target).kind == TypeKind.Union && !isLiteralSet(target)) return false;
	const source = d.convExpr;
	return source.nodeType != null && !isMaybeType(source.nodeType) && isSlotLocation(source);
}

function isSlotLocation(n: Node): boolean {
	if (n.kind == NodeKind.Identifier) return true;
	if (n.kind == NodeKind.MemberExpr) return isSlotLocation((n.data as MemberExprData).object);
	if (n.kind == NodeKind.HiddenDeref) return isSlotLocation((n.data as HiddenDerefData).expr);
	if (n.kind == NodeKind.ArrayAccess) {
		const ad = n.data as ArrayAccessData;
		return isSlotLocation(ad.array) && (ad.index.kind == NodeKind.Identifier || ad.index.kind == NodeKind.NumberLiteral);
	}
	return false;
}

// ===== isAnalysableFieldAccess — ownership gatekeeper =====
// Reference: walk down path operations to root symbol. Check ownership constraints.
// Returns true if DRC can reason about this field/array access.

export function isAnalysableFieldAccess(orig: Node): boolean {
	let n = skipConvDfa(orig);
	if (n == null) return false;

	while (n != null) {
		match (n.kind) {
			NodeKind.MemberExpr => {
				const md = n.data as MemberExprData;
				if (readsUnionDiscriminant(md) || readsThroughReference(md.object)) return false;
				n = skipConvDfa(md.object);
			},
			NodeKind.ArrayAccess => {
				const array = (n.data as ArrayAccessData).array;
				if (readsThroughReference(array)) return false;
				n = skipConvDfa(array);
			},
			NodeKind.HiddenDeref => { return false; },
			NodeKind.HiddenAddr => {
				n = skipConvDfa((n.data as HiddenDerefData).expr);
			},
			NodeKind.Identifier => {
				const sym = n.resolvedSym;
				if (sym == null) return false;
				if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Temp && sym.symbolKind != SymbolKind.Parameter) return false;
				if (hasFlag(sym, SymbolFlag.Global)) return false;
				if (isCursorSym(sym)) return false;
				return true;
			},
			_ => { return false; },
		};
	}
	return false;
}

function readsThroughReference(objNode: Node): boolean {
	const t: Type | null = objNode.nodeType != null ? objNode.nodeType
		: (objNode.resolvedSym != null ? objNode.resolvedSym.symbolType : null);
	if (t == null) return true;
	return isCountedRef(t) || unwrapRefNullUnion(t) != null || t.kind == TypeKind.Ptr || t.kind == TypeKind.Borrow;
}

function readsUnionDiscriminant(md: MemberExprData): boolean {
	const objNode = md.object;
	const declared: Type | null = objNode.nodeType != null ? objNode.nodeType
		: (objNode.resolvedSym != null ? objNode.resolvedSym.symbolType : null);
	const u = peelToStructOrUnion(declared);
	if (u == null || u.kind != TypeKind.Union) return false;
	const p = md.property;
	return (isDiscriminatedUnion(u) && getDiscriminantName(u) == p)
		|| findSharedUnitDiscriminant(u) == p
		|| findSharedEnumDiscriminant(u) == p;
}

// ===== getRootSym — extract root symbol from a path expression =====
// Walks MemberExpr/ArrayAccess/HiddenDeref chains to the Identifier root.
// Returns the resolvedSym of the root, or null if not found.

export function getRootSym(node: Node): Symbol | null {
	let n = skipConvDfa(node);
	while (n != null) {
		match (n.kind) {
			NodeKind.Identifier => { return n.resolvedSym; },
			NodeKind.MemberExpr => { n = skipConvDfa((n.data as MemberExprData).object); },
			NodeKind.ArrayAccess => { n = skipConvDfa((n.data as ArrayAccessData).array); },
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { n = skipConvDfa((n.data as HiddenDerefData).expr); },
			_ => { return null; },
		};
	}
	return null;
}

function isWasMovedCall(n: Node): boolean {
	if (n.kind != NodeKind.CallExpr) return false;
	const cd = n.data as CallExprData;
	return cd.arguments.length == 1 && cd.callee != null && cd.callee.resolvedSym != null
		&& hasFlag(cd.callee.resolvedSym, SymbolFlag.WasMovedOp);
}

function writtenPlace(n: Node): Node | null {
	if (n.kind == NodeKind.BinaryExpr && isAssignOp((n.data as BinaryExprData).operator)) return (n.data as BinaryExprData).left;
	if (n.kind == NodeKind.UpdateExpr) return (n.data as UpdateExprData).updateArg;
	if (n.kind == NodeKind.OutExpr) return (n.data as OutExprData).outArg;
	if (n.kind == NodeKind.HiddenAddr) return (n.data as HiddenDerefData).expr;
	const checkedTarget = checkedScalarTarget(n);
	if (checkedTarget != null) return checkedTarget;
	return isWasMovedCall(n) ? (n.data as CallExprData).arguments[0] : null;
}

export function collectWrites(n: Node | null, writes: Symbol[]): void {
	if (n == null || isFuncBoundary(n)) return;
	const place = writtenPlace(n);
	const root = place != null ? getRootSym(place) : null;
	if (root != null && !writes.includes(root)) writes.push(root);
	forEachChild(n, (c: Node): void => { collectWrites(c, writes); });
}

export function readsAnyOf(n: Node | null, writes: Symbol[]): boolean {
	if (n == null || writes.length == 0 || isFuncBoundary(n)) return false;
	if (n.kind == NodeKind.Identifier) return n.resolvedSym != null && writes.includes(n.resolvedSym!);
	let found = false;
	forEachChild(n, (c: Node): void => {
		if (!found && readsAnyOf(c, writes)) found = true;
	});
	return found;
}

// ===== Path Decomposition =====
// Walk from a node to its root, collecting path components.
// Result: path[0] = leaf (deepest access), path[len-1] = root (Identifier).

function readsElementStorage(md: MemberExprData): boolean {
	let t: Type | null = md.object.nodeType != null ? md.object.nodeType : (md.object.resolvedSym != null ? md.object.resolvedSym.symbolType : null);
	while (t != null && (t.kind == TypeKind.Var || t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr) && t.typeReturn != null) t = t.typeReturn;
	if (t == null) return false;
	return (t.kind == TypeKind.Array && md.property == "p") || ((t.kind == TypeKind.Span || t.kind == TypeKind.SizedArray) && md.property == "data");
}

function decomposePath(n: Node): Node[] {
	const path: Node[] = [];
	let cur = skipConvDfa(n);
	while (cur != null) {
		match (cur.kind) {
			NodeKind.Identifier => {
				path.push(cur);
				return path;
			},
			NodeKind.MemberExpr => {
				if (!readsElementStorage(cur.data as MemberExprData)) path.push(cur);
				cur = skipConvDfa((cur.data as MemberExprData).object);
			},
			NodeKind.ArrayAccess => {
				path.push(cur);
				cur = skipConvDfa((cur.data as ArrayAccessData).array);
			},
			NodeKind.HiddenDeref => {
				path.push(cur);
				cur = skipConvDfa((cur.data as HiddenDerefData).expr);
			},
			NodeKind.HiddenAddr => {
				// Skip addr — transparent for aliasing
				cur = skipConvDfa((cur.data as HiddenDerefData).expr);
			},
			_ => {
				// Unknown node at path root — push and stop
				path.push(cur);
				return path;
			},
		};
	}
	return path;
}

// ===== aliases — path-level alias comparison =====
// Reference: path-level alias comparison
//
// Truth table:
//   x     -> x      = Yes
//   x     -> x.f    = Yes   (x contains x.f)
//   x.f   -> x      = No    (x.f does NOT contain x)
//   x.f   -> x.f    = Yes
//   x.f   -> x.g    = No    (different fields)
//   x[0]  -> x[1]   = No    (different constant indices)
//   x[i]  -> x[j]   = Maybe (runtime indices)
//   x     -> x[i]   = Yes   (x contains x[i])
//   x[i]  -> x      = No    (x[i] does NOT contain x)

export function aliases(obj: Node, field: Node): AliasKind {
	if (obj == null || field == null) return AliasKind.No;

	// Decompose both nodes into path components
	// path[0] = leaf (deepest), path[len-1] = root (Identifier)
	const objPath = decomposePath(obj);
	const fieldPath = decomposePath(field);

	const objLen = objPath.length;
	const fieldLen = fieldPath.length;

	// If field path is shorter than obj path, field cannot contain obj
	// (e.g. x.f -> x: field is shallower, return No)
	if (fieldLen < objLen) return AliasKind.No;

	// Compare from root outward (root is at end of array)
	let result = AliasKind.Yes;
	let i = 0;
	while (i < objLen) {
		const objNode = objPath[objLen - 1 - i];
		const fieldNode = fieldPath[fieldLen - 1 - i];

		if (objNode.kind != fieldNode.kind) return AliasKind.No;

		match (objNode.kind) {
			NodeKind.Identifier => {
				// Compare by symbol identity
				const objSym = objNode.resolvedSym;
				const fieldSym = fieldNode.resolvedSym;
				if (objSym == null || fieldSym == null) {
					throw new Error(`internal: alias analysis reached '${(objNode.data as IdentifierData).name}' without its symbol`);
				}
				if (objSym != fieldSym) return AliasKind.No;
			},
			NodeKind.MemberExpr => {
				// Compare field names
				const objProp = (objNode.data as MemberExprData).property;
				const fieldProp = (fieldNode.data as MemberExprData).property;
				if (objProp != fieldProp) return AliasKind.No;
			},
			NodeKind.ArrayAccess => {
				// Compare indices
				const objIdx = (objNode.data as ArrayAccessData).index;
				const fieldIdx = (fieldNode.data as ArrayAccessData).index;
				if (objIdx.kind == NodeKind.NumberLiteral && fieldIdx.kind == NodeKind.NumberLiteral) {
					const objVal = (objIdx.data as NumberLiteralData).value;
					const fieldVal = (fieldIdx.data as NumberLiteralData).value;
					if (objVal != fieldVal) return AliasKind.No;
				} else {
					// At least one runtime index — downgrade to Maybe
					result = AliasKind.Maybe;
				}
			},
			NodeKind.HiddenDeref => {
				// Derefs are always compatible — no distinction possible
			},
			_ => { return AliasKind.No; },
		};

		i = i + 1;
	}

	return result;
}

// ===== deepAliases — recursive self-alias check =====
// Reference: recursive self-alias check for compound expressions (calls, constructors).
// For compound expressions (calls, constructors), recurse into children.
// For leaf expressions, delegate to aliases().

export function deepAliases(dest: Node, ri: Node): boolean {
	if (ri == null || dest == null) return false;

	return match (ri.kind) {
		NodeKind.CallExpr => {
			const d = ri.data as CallExprData;
			// Check callee (might be a method on dest)
			if (deepAliases(dest, d.callee)) return true;
			for (const arg of d.arguments) {
				if (deepAliases(dest, arg)) return true;
			}
			return false;
		},
		NodeKind.ObjectLiteral => {
			for (const prop of (ri.data as ObjectLiteralData).properties) {
				if (deepAliases(dest, prop)) return true;
			}
			return false;
		},
		NodeKind.ArrayLiteral => {
			for (const elem of (ri.data as ArrayLiteralData).elements) {
				if (deepAliases(dest, elem)) return true;
			}
			return false;
		},
		NodeKind.NewExpr => {
			// The callee names a type, which aliases nothing (a type node is never a location).
			const d = ri.data as NewExprData;
			for (const arg of d.newArguments) {
				if (deepAliases(dest, arg)) return true;
			}
			return false;
		},
		NodeKind.BinaryExpr => {
			const d = ri.data as BinaryExprData;
			return deepAliases(dest, d.left) || deepAliases(dest, d.right);
		},
		NodeKind.UnaryExpr => deepAliases(dest, (ri.data as UnaryExprData).operand),
		NodeKind.ConditionalExpr => {
			const d = ri.data as ConditionalExprData;
			return deepAliases(dest, d.ternaryCondition)
				|| deepAliases(dest, d.ternaryConsequent)
				|| deepAliases(dest, d.ternaryAlternate);
		},
		NodeKind.SpreadExpr => deepAliases(dest, (ri.data as SpreadExprData).spreadArg),
		NodeKind.TypeAssertion => deepAliases(dest, (ri.data as TypeAssertionData).asExpr),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => deepAliases(dest, (ri.data as HiddenStdConvData).convExpr),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => deepAliases(dest, (ri.data as HiddenDerefData).expr),
		NodeKind.MoveExpr => deepAliases(dest, (ri.data as MoveExprData).moveArg),
		NodeKind.OutExpr => deepAliases(dest, (ri.data as OutExprData).outArg),
		_ => aliases(dest, ri) != AliasKind.No,
	};
}

// ===== Test Helpers =====

function getExpr(input: string): Node {
	const prog = getBody(input);
	if (prog == null) return null as unknown as Node;
	const d = prog.data as { programStmts: Node[] };
	if (d.programStmts.length == 0) return null as unknown as Node;
	const stmt = d.programStmts[0];
	if (stmt.kind != NodeKind.ExprStmt) return null as unknown as Node;
	return (stmt.data as ExprStmtData).expr;
}

test "isAnalysableFieldAccess: field of a local = true" {
	const n = getExpr("x.f;");
	attachSymAll(n, "x", makeTestSym("x"));
	assert isAnalysableFieldAccess(n);
}

test "isAnalysableFieldAccess: field of a parameter = true, its ownership is the injector's to decide" {
	const n = getExpr("x.f;");
	attachSymAll(n, "x", makeSymbol("x", SymbolKind.Parameter, noneType(), false));
	assert isAnalysableFieldAccess(n);
}

test "isAnalysableFieldAccess: static field of a class or module = false" {
	const n = getExpr("x.f;");
	attachSymAll(n, "x", makeSymbol("x", SymbolKind.Class, noneType(), false));
	assert !isAnalysableFieldAccess(n);
	const m = getExpr("x.f;");
	attachSymAll(m, "x", makeSymbol("x", SymbolKind.Module, noneType(), false));
	assert !isAnalysableFieldAccess(m);
}

test "isAnalysableFieldAccess: field of a global = false" {
	const n = getExpr("x.f;");
	const sym = makeTestSym("x");
	setFlag(sym, SymbolFlag.Global);
	attachSymAll(n, "x", sym);
	assert !isAnalysableFieldAccess(n);
}

test "isAnalysableFieldAccess: static of a class or member of a namespace = false" {
	for (const kind of [SymbolKind.Class, SymbolKind.Module]) {
		const n = getExpr("x.f;");
		attachSymAll(n, "x", makeSymbol("x", kind, noneType(), false));
		assert !isAnalysableFieldAccess(n);
	}
}

test "isAnalysableFieldAccess: field of a cursor = false" {
	const n = getExpr("x.f;");
	const sym = makeTestSym("x");
	setFlag(sym, SymbolFlag.Cursor);
	attachSymAll(n, "x", sym);
	assert !isAnalysableFieldAccess(n);
}

test "isAnalysableFieldAccess: field behind a deref = false" {
	const n = getExpr("x.f;");
	attachSymAll(n, "x", makeTestSym("x"));
	const md = n.data as MemberExprData;
	md.object = makeHiddenDeref(md.object, n.location);
	assert !isAnalysableFieldAccess(n);
}

test "isAnalysableFieldAccess: element of a local reference array = false, of a local value array = true" {
	const shared = getExpr("x[i];");
	attachSymAll(shared, "x", makeSymbol("x", SymbolKind.Variable, createRef(createArray(noneType())), false));
	assert !isAnalysableFieldAccess(shared);
	const inline = getExpr("x[i];");
	attachSymAll(inline, "x", makeSymbol("x", SymbolKind.Variable, createArray(noneType()), false));
	assert isAnalysableFieldAccess(inline);
}

test "isAnalysableFieldAccess: unresolved root = false" {
	assert !isAnalysableFieldAccess(getExpr("x.f;"));
}

// ===== Tests: skipConvDfa =====

test "skipConvDfa passes through identifier" {
	const expr = getExpr("x;");
	const result = skipConvDfa(expr);
	assert result != null;
	assert result.kind == NodeKind.Identifier;
}

test "skipConvDfa null safety" {
	const result = skipConvDfa(null as unknown as Node);
	assert result == null;
}

// ===== Tests: aliases =====

test "aliases: x -> x = Yes" {
	const expr = getExpr("x;");
	const symX = makeTestSym("x");
	attachSymAll(expr, "x", symX);
	assert aliases(expr, expr) == AliasKind.Yes;
}

test "aliases: x -> x.f = Yes (x contains x.f)" {
	const obj = getExpr("x;");
	const field = getExpr("x.f;");
	const symX = makeTestSym("x");
	attachSymAll(obj, "x", symX);
	attachSymAll(field, "x", symX);
	assert aliases(obj, field) == AliasKind.Yes;
}

test "aliases: x.f -> x = No (field doesn't contain parent)" {
	const obj = getExpr("x.f;");
	const field = getExpr("x;");
	const symX = makeTestSym("x");
	attachSymAll(obj, "x", symX);
	attachSymAll(field, "x", symX);
	assert aliases(obj, field) == AliasKind.No;
}

test "aliases: x.f -> x.f = Yes" {
	const a = getExpr("x.f;");
	const b = getExpr("x.f;");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.Yes;
}

test "aliases: x.f -> x.g = No (different fields)" {
	const a = getExpr("x.f;");
	const b = getExpr("x.g;");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.No;
}

test "aliases: x[0] -> x[0] = Yes" {
	const a = getExpr("x[0];");
	const b = getExpr("x[0];");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.Yes;
}

test "aliases: x[0] -> x[1] = No (different literal indices)" {
	const a = getExpr("x[0];");
	const b = getExpr("x[1];");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.No;
}

test "aliases: x -> x[i] = Yes (x contains x[i])" {
	const obj = getExpr("x;");
	const field = getExpr("x[i];");
	const symX = makeTestSym("x");
	attachSymAll(obj, "x", symX);
	attachSymAll(field, "x", symX);
	assert aliases(obj, field) == AliasKind.Yes;
}

test "aliases: x[i] -> x = No (element doesn't contain parent)" {
	const obj = getExpr("x[i];");
	const field = getExpr("x;");
	const symX = makeTestSym("x");
	attachSymAll(obj, "x", symX);
	attachSymAll(field, "x", symX);
	assert aliases(obj, field) == AliasKind.No;
}

test "aliases: x[i] -> x[j] = Maybe (runtime indices)" {
	const a = getExpr("x[i];");
	const b = getExpr("x[j];");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.Maybe;
}

test "aliases: different variables = No" {
	const a = getExpr("x;");
	const b = getExpr("y;");
	const symX = makeTestSym("x");
	const symY = makeTestSym("y");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "y", symY);
	assert aliases(a, b) == AliasKind.No;
}

test "aliases: null = No" {
	assert aliases(null as unknown as Node, null as unknown as Node) == AliasKind.No;
}

test "aliases: x.f.g -> x.f.g = Yes (deep match)" {
	const a = getExpr("x.f.g;");
	const b = getExpr("x.f.g;");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.Yes;
}

test "aliases: x.f.g -> x.f.h = No (deep diverge at leaf)" {
	const a = getExpr("x.f.g;");
	const b = getExpr("x.f.h;");
	const symX = makeTestSym("x");
	attachSymAll(a, "x", symX);
	attachSymAll(b, "x", symX);
	assert aliases(a, b) == AliasKind.No;
}

test "aliases: x.f -> x.f.g = Yes (containment at depth 2)" {
	const obj = getExpr("x.f;");
	const field = getExpr("x.f.g;");
	const symX = makeTestSym("x");
	attachSymAll(obj, "x", symX);
	attachSymAll(field, "x", symX);
	assert aliases(obj, field) == AliasKind.Yes;
}

test "aliases: x.f.g -> x.f = No (deeper doesn't contain shallower)" {
	const obj = getExpr("x.f.g;");
	const field = getExpr("x.f;");
	const symX = makeTestSym("x");
	attachSymAll(obj, "x", symX);
	attachSymAll(field, "x", symX);
	assert aliases(obj, field) == AliasKind.No;
}

// ===== Tests: deepAliases =====

test "deepAliases: x in f(x) = true" {
	const dest = getExpr("x;");
	const call = getExpr("f(x);");
	const symX = makeTestSym("x");
	attachSymAll(dest, "x", symX);
	attachSymAll(call, "x", symX);
	attachSymAll(call, "f", makeTestSym("f"));
	assert deepAliases(dest, call);
}

test "deepAliases: x not in f(y) = false" {
	const dest = getExpr("x;");
	const call = getExpr("f(y);");
	const symX = makeTestSym("x");
	const symY = makeTestSym("y");
	attachSymAll(dest, "x", symX);
	attachSymAll(call, "y", symY);
	attachSymAll(call, "f", makeTestSym("f"));
	assert !deepAliases(dest, call);
}

test "deepAliases: x.f vs g(x.g) = false (different fields)" {
	const dest = getExpr("x.f;");
	const call = getExpr("g(x.g);");
	const symX = makeTestSym("x");
	attachSymAll(dest, "x", symX);
	attachSymAll(call, "x", symX);
	// x.f aliases with x.g? No (different fields) — so deepAliases returns false
	assert !deepAliases(dest, call);
}

test "deepAliases: x in [x, 1] = true" {
	const dest = getExpr("x;");
	const arr = getExpr("[x, 1];");
	const symX = makeTestSym("x");
	attachSymAll(dest, "x", symX);
	attachSymAll(arr, "x", symX);
	assert deepAliases(dest, arr);
}

test "deepAliases: x behind a move or out argument = true" {
	const symX = makeTestSym("x");
	const symF = makeTestSym("f");
	const symG = makeTestSym("g");
	const dest = getExpr("x;");
	attachSymAll(dest, "x", symX);
	for (const src of ["f(move x);", "f(g(move x));", "f(out x);"]) {
		const call = getExpr(src);
		attachSymAll(call, "x", symX);
		attachSymAll(call, "f", symF);
		attachSymAll(call, "g", symG);
		assert deepAliases(dest, call), src;
	}
	const other = getExpr("f(move y);");
	attachSymAll(other, "y", makeTestSym("y"));
	attachSymAll(other, "f", symF);
	assert !deepAliases(dest, other);
}

test "deepAliases: null = false" {
	assert !deepAliases(null as unknown as Node, null as unknown as Node);
}

test "collectWrites: a write through a cast is a write of the cast's root" {
	const symX = makeTestSym("x");
	for (const src of ["x.f++;", "(x as T).f++;", "(x as T)[0]++;"]) {
		const n = getExpr(src);
		attachSymAll(n, "x", symX);
		const writes: Symbol[] = [];
		collectWrites(n, writes);
		assert writes.length == 1 && writes[0] == symX, src;
	}
}
