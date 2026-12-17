// Destructuring Lowering — transforms DestructuringDecl → temp var + field access

import {
	Node, NodeKind, NodeFlag, DeclKind, SourceLocation, Type, TypeKind, createNode,
	DestructuringDeclData, ArrayPatternData, ObjectPatternData, ObjectPatternPropData, IdentifierData, SpreadExprData, VariableDeclData,
	ArrayLiteralData, ObjectLiteralData, ExprStmtData, BinaryExprData,
} from "../../ast/node";
import { TransformContext, freshTempSym, freshOwnedSym, reportTransformError } from "../context";
import { noneType, int32Type, destrIterates, destrPositionalElemType, destrNamedFieldType, destrStoredFieldType, destrRestElemType, destrObjectRestType, destrObjectRestNames, destrHasRuntimeLength } from "../../checker/types";
import { walkExpandBlocks } from "../walker";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { cloneIfPure } from "../place";
import { sameType } from "../../checker/compat";
import { declaredNames } from "../../checker/bindNames";
import { forEachChild } from "../../ast/visitor";
import { nullishLowered } from "../coercion/nullishCoalesce";
import { retypeDeclSymbol } from "./voidBindLower";
import { boundPushStmt } from "./arraySpreadLower";
import { lowerIteratorPattern, defaultMayThrow, IteratorElement, IteratorRest } from "./iteratorPattern";
import { makeIdentResolved, makeVarDecl, makeNumber, makeArrayAccess, makeMember, makeCall, boolToDeclKind, makeWhile, makeBinary, makeAssign, makeExprStmt, makeBlock, makeTypedObjectLiteral, makeConditional, syntheticToken, counterType, makeCounterStep, takeOverDecl, makeNull } from "../util";
import { stmtCountAfter, firstStmtKindAfter, parseInput, makeCtx, getStmts } from "../testUtil";

const REST_NOT_LAST_REACHED = "internal: a rest element before the end of a destructuring pattern reached the lowering; the checker refuses it";

// ===== Main Entry Point =====

export function lowerDestructuring(program: Node, ctx: TransformContext): Node {
	walkExpandBlocks(program, expandDestructuring, ctx);
	return program;
}

// Carried onto the synthetic index access so a later capture (lambda lifting)
// types the env field concretely; without it a destructured closure element
// defaults to `double`/void* in the captured env.
function destrElemType(base: Node, i: int32): Type {
	const t = destrPositionalElemType(base.nodeType, i as int32);
	return t != null ? t : (null as unknown as Type);
}

function arrayRestValue(base: Node, from: int32, restType: Type | null, loc: SourceLocation, ctx: TransformContext, items: Node[]): Node | null {
	if (ctx.jsBackend) {
		const sliceCallee = makeMember(cloneNodeKeepSem(base), "slice", loc);
		const sliceCall = makeCall(sliceCallee, [makeNumber(from, loc), makeMember(cloneNodeKeepSem(base), "length", loc)], loc);
		if (restType != null) sliceCall.nodeType = restType;
		return sliceCall;
	}
	if (restType == null) return null;
	// C backend: slice is a std method the checker resolves at check time;
	// transform-built member calls bypass that, so mirror lowerArraySpread's
	// accumulator + push loop instead.
	const accSym = freshTempSym(ctx, "destr", restType);
	const emptyLit = createNode(NodeKind.ArrayLiteral, { elements: [] }, syntheticToken(loc));
	emptyLit.nodeType = restType;
	const accDecl = makeVarDecl(accSym.name, emptyLit, DeclKind.Let, loc);
	accDecl.resolvedSym = accSym;
	accDecl.nodeType = restType;
	items.push(accDecl);
	const indexType = counterType(ctx);
	const iSym = freshTempSym(ctx, "destri", indexType);
	const iDecl = makeVarDecl(iSym.name, makeNumber(from, loc), DeclKind.Let, loc);
	iDecl.resolvedSym = iSym;
	iDecl.nodeType = indexType;
	items.push(iDecl);
	const lenMember = makeMember(cloneNodeKeepSem(base), "length", loc);
	lenMember.nodeType = int32Type();
	const iv0 = makeIdentResolved(iSym, loc);
	iv0.nodeType = indexType;
	const cond = makeBinary(iv0, "<", lenMember, loc);
	const iv1 = makeIdentResolved(iSym, loc);
	iv1.nodeType = indexType;
	const refAcc = restType.kind == TypeKind.Ref && restType.typeReturn != null;
	const elemAccess = makeArrayAccess(cloneNodeKeepSem(base), iv1, loc);
	elemAccess.nodeType = refAcc ? restType.typeReturn.typeReturn : restType.typeReturn;
	const accRef = makeIdentResolved(accSym, loc);
	accRef.nodeType = restType;
	const pushStmt = boundPushStmt(accRef, elemAccess, ctx, loc);
	items.push(makeWhile(cond, makeBlock([pushStmt, makeCounterStep(iSym, indexType, loc)], loc), loc));
	const restRef = makeIdentResolved(accSym, loc);
	restRef.nodeType = restType;
	return restRef;
}

function isNestedPattern(n: Node): boolean {
	return n.kind == NodeKind.ArrayPattern || n.kind == NodeKind.ObjectPattern;
}

function expandNested(pattern: Node, base: Node, declKind: DeclKind, loc: SourceLocation, ctx: TransformContext): Node[] {
	return pattern.kind == NodeKind.ArrayPattern
		? expandArrayRet(pattern, base, declKind, loc, ctx)
		: expandObjectRet(pattern, base, declKind, loc, ctx);
}

// Expand array pattern [a, b, ...rest] → indexed access
export function expandArrayRet(
	pattern: Node, base: Node, declKind: DeclKind,
	loc: SourceLocation, ctx: TransformContext
): Node[] {
	const apd = pattern.data as ArrayPatternData;
	const items: Node[] = [];
	if (destrIterates(base.nodeType)) {
		expandIteratorPattern(apd, base, declKind, loc, ctx, items);
		return items;
	}
	for (let i = 0; i < apd.patternElements.length; i += 1) {
		const elem = apd.patternElements[i];
		if (elem.kind == NodeKind.SpreadExpr && i != apd.patternElements.length - 1) throw new Error(REST_NOT_LAST_REACHED);

		// Rest element: last + hasRestElement
		if (apd.hasRestElement && i == apd.patternElements.length - 1) {
			let idNode: Node | null = null as unknown as Node;
			if (elem.kind == NodeKind.Identifier) idNode = elem;
			else if (elem.kind == NodeKind.SpreadExpr) idNode = (elem.data as SpreadExprData).spreadArg;
			if (idNode != null && idNode.kind == NodeKind.Identifier && (idNode.data as IdentifierData).name != "_") {
				const id = idNode.data as IdentifierData;
				const restType = destrRestElemType(base.nodeType);
				const restValue = arrayRestValue(base, i, restType, loc, ctx, items);
				if (restValue != null) {
					const restDecl = makeVarDecl(id.name, restValue, declKind, loc);
					if (!ctx.jsBackend) restDecl.nodeType = restType;
					restDecl.resolvedSym = idNode.resolvedSym;
					takeOverDecl(ctx, restDecl, idNode.resolvedSym);
					items.push(restDecl);
				}
			}
			continue;
		}

		if (isNestedPattern(elem)) {
			const access = makeArrayAccess(cloneNodeKeepSem(base), makeNumber(i, loc), loc);
			const elemType = destrElemType(base, i);
			if (elemType != null) access.nodeType = elemType;
			for (const inner of expandNested(elem, access, declKind, loc, ctx)) items.push(inner);
			continue;
		}

		// Simple identifier binding
		if (elem.kind == NodeKind.Identifier) {
			const id = elem.data as IdentifierData;
			if (id.name != "_") {
				const access = makeArrayAccess(cloneNodeKeepSem(base), makeNumber(i, loc), loc);
				const elemType = destrElemType(base, i);
				if (elemType != null) access.nodeType = elemType;
				let init = access;
				if (i < apd.patternDefaults.length && apd.patternDefaults[i] != null) {
					const def = apd.patternDefaults[i];
					init = nullishLowered(access, def, loc, elemType, ctx);
					if (destrHasRuntimeLength(base.nodeType)) {
						const lenMember = makeMember(cloneNodeKeepSem(base), "length", loc);
						lenMember.nodeType = int32Type();
						const idx = makeNumber(i, loc);
						idx.nodeType = int32Type();
						const guarded = makeConditional(makeBinary(idx, "<", lenMember, loc), init, def, loc);
						guarded.nodeType = init.nodeType;
						init = guarded;
					}
				}
				const elemDecl = makeVarDecl(id.name, init, declKind, loc);
				elemDecl.resolvedSym = elem.resolvedSym;
				bindVoidSlot(elemDecl);
				takeOverDecl(ctx, elemDecl, elem.resolvedSym);
				items.push(elemDecl);
			}
		}
	}
	return items;
}

// A name bound to a void slot or field holds no value, as a `const x = voidCall()` does after lowerVoidBind.
function bindVoidSlot(decl: Node): void {
	const d = decl.data as VariableDeclData;
	if (d.initializer == null || d.initializer.nodeType == null || d.initializer.nodeType.kind != TypeKind.Void) return;
	d.initializer = makeNull(decl.location);
	retypeDeclSymbol(decl);
}

function restIdentifier(apd: ArrayPatternData, i: int32): Node | null {
	if (!apd.hasRestElement || i != apd.patternElements.length - 1) return null;
	const elem = apd.patternElements[i];
	return elem.kind == NodeKind.SpreadExpr ? (elem.data as SpreadExprData).spreadArg : elem;
}

function declareBinding(target: Node, value: Node, declKind: DeclKind, loc: SourceLocation, ctx: TransformContext, out: Node[]): void {
	const decl = makeVarDecl((target.data as IdentifierData).name, value, declKind, loc);
	decl.resolvedSym = target.resolvedSym;
	bindVoidSlot(decl);
	takeOverDecl(ctx, decl, target.resolvedSym);
	out.push(decl);
}

function expandIteratorPattern(
	apd: ArrayPatternData, base: Node, declKind: DeclKind,
	loc: SourceLocation, ctx: TransformContext, items: Node[]
): void {
	const elements: IteratorElement[] = [];
	let rest: IteratorRest | null = null;
	for (let i = 0; i < apd.patternElements.length; i += 1) {
		const elem = apd.patternElements[i];
		if (elem.kind == NodeKind.SpreadExpr && i != apd.patternElements.length - 1) throw new Error(REST_NOT_LAST_REACHED);
		const restTarget = restIdentifier(apd, i);
		if (restTarget != null) {
			if (restTarget.kind != NodeKind.Identifier) throw new Error("internal: a rest element of an array pattern over an iterator is not a name");
			const named = (restTarget.data as IdentifierData).name != "_";
			rest = {
				bind: (value: Node, out: Node[]): void => {
					if (named) declareBinding(restTarget, value, declKind, loc, ctx, out);
				},
			};
			continue;
		}
		if (isNestedPattern(elem)) {
			elements.push({ bound: true, name: "a nested pattern", fallback: null, fallbackType: null, bindingMayThrow: true, bind: (value: Node, out: Node[]): void => {
				for (const inner of expandNested(elem, value, declKind, loc, ctx)) out.push(inner);
			} });
			continue;
		}
		if (elem.kind != NodeKind.Identifier) throw new Error("internal: an array pattern over an iterator has an element that is neither a name nor a pattern");
		const name = (elem.data as IdentifierData).name;
		if (name == "_") {
			elements.push({ bound: false, name, fallback: null, fallbackType: null, bindingMayThrow: false, bind: (value: Node, out: Node[]): void => {} });
			continue;
		}
		const fallback = i < apd.patternDefaults.length ? apd.patternDefaults[i] : null;
		elements.push({
			bound: true, name, fallback, bindingMayThrow: defaultMayThrow(fallback),
			fallbackType: fallback != null && elem.resolvedSym != null ? elem.resolvedSym.symbolType : null,
			bind: (value: Node, out: Node[]): void => declareBinding(elem, value, declKind, loc, ctx, out),
		});
	}
	lowerIteratorPattern(base, elements, rest, loc, ctx, items);
}

// Expand object pattern {x, y: z} → member access
export function expandObjectRet(
	pattern: Node, base: Node, declKind: DeclKind,
	loc: SourceLocation, ctx: TransformContext
): Node[] {
	const opd = pattern.data as ObjectPatternData;
	const items: Node[] = [];
	const takenKeys: string[] = [];
	for (const prop of opd.patternProps) {
		if (prop.kind == NodeKind.ObjectPatternProp) takenKeys.push((prop.data as ObjectPatternPropData).propKey);
	}
	for (let i = 0; i < opd.patternProps.length; i += 1) {
		const prop = opd.patternProps[i];
		if (prop.kind == NodeKind.SpreadExpr && i != opd.patternProps.length - 1) throw new Error(REST_NOT_LAST_REACHED);
		if (prop.kind == NodeKind.SpreadExpr) {
			const inner = (prop.data as SpreadExprData).spreadArg;
			if (inner.kind != NodeKind.Identifier) continue;
			const restId = inner.data as IdentifierData;
			if (restId.name == "_") continue;
			const restType = destrObjectRestType(base.nodeType, takenKeys);
			if (restType == null) continue;
			const restNames = destrObjectRestNames(base.nodeType, takenKeys);
			const restValues: Node[] = [];
			for (const fieldName of restNames) {
				const fieldAccess = makeMember(cloneNodeKeepSem(base), fieldName, loc);
				const ft = destrStoredFieldType(base.nodeType, fieldName);
				if (ft != null) fieldAccess.nodeType = ft;
				restValues.push(fieldAccess);
			}
			const restDecl = makeVarDecl(restId.name, makeTypedObjectLiteral(restNames, restValues, restType, loc), declKind, loc);
			restDecl.nodeType = restType;
			restDecl.resolvedSym = inner.resolvedSym;
			takeOverDecl(ctx, restDecl, inner.resolvedSym);
			items.push(restDecl);
			continue;
		}
		if (prop.kind != NodeKind.ObjectPatternProp) continue;
		const p = prop.data as ObjectPatternPropData;
		if (isNestedPattern(p.propAlias)) {
			const memberAccess = makeMember(cloneNodeKeepSem(base), p.propKey, loc);
			const fieldType = destrNamedFieldType(base.nodeType, p.propKey);
			if (fieldType != null) memberAccess.nodeType = fieldType;
			for (const inner of expandNested(p.propAlias, memberAccess, declKind, loc, ctx)) items.push(inner);
			continue;
		}
		if (p.propAlias.kind == NodeKind.Identifier) {
			const id = p.propAlias.data as IdentifierData;
			const memberAccess = makeMember(cloneNodeKeepSem(base), p.propKey, loc);
			const fieldType = destrNamedFieldType(base.nodeType, p.propKey);
			if (fieldType != null) memberAccess.nodeType = fieldType;
			let init = memberAccess;
			if (p.propDefault != null) init = nullishLowered(memberAccess, p.propDefault, loc, fieldType, ctx);
			const propDecl = makeVarDecl(id.name, init, declKind, loc);
			propDecl.resolvedSym = p.propAlias.resolvedSym;
			bindVoidSlot(propDecl);
			takeOverDecl(ctx, propDecl, p.propAlias.resolvedSym);
			items.push(propDecl);
		}
	}
	return items;
}

function isGrowableArray(t: Type | null): boolean {
	if (t == null) return false;
	if (t.kind == TypeKind.Ref && t.typeReturn != null) return t.typeReturn.kind == TypeKind.Array;
	return t.kind == TypeKind.Array;
}

function isPattern(n: Node): boolean {
	return n.kind == NodeKind.ArrayLiteral || n.kind == NodeKind.ObjectLiteral;
}

function tempOf(value: Node, loc: SourceLocation, ctx: TransformContext, items: Node[]): Node {
	const sym = freshOwnedSym(ctx, "destr", value.nodeType != null ? value.nodeType : noneType());
	const decl = makeVarDecl(sym.name, value, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	items.push(decl);
	return makeIdentResolved(sym, loc);
}

function assignTarget(target: Node, value: Node, loc: SourceLocation, ctx: TransformContext, items: Node[]): void {
	if (isPattern(target)) {
		assignPattern(target, tempOf(value, loc, ctx, items), loc, ctx, items);
		return;
	}
	if (target.kind != NodeKind.Identifier && target.kind != NodeKind.MemberExpr && target.kind != NodeKind.ArrayAccess) {
		reportTransformError(ctx, "a destructuring assignment target must be a variable, a field or an element", target.location);
		return;
	}
	items.push(makeExprStmt(makeAssign(target, value, loc), loc));
}

function assignIteratorPattern(elements: Node[], base: Node, loc: SourceLocation, ctx: TransformContext, items: Node[]): void {
	const bound: IteratorElement[] = [];
	let rest: IteratorRest | null = null;
	for (let i = 0; i < elements.length; i += 1) {
		const target = elements[i];
		if (target.kind == NodeKind.SpreadExpr) {
			if (i != elements.length - 1) throw new Error(REST_NOT_LAST_REACHED);
			const restTarget = (target.data as SpreadExprData).spreadArg;
			rest = { bind: (value: Node, out: Node[]): void => assignTarget(restTarget, value, loc, ctx, out) };
			continue;
		}
		const name = target.kind == NodeKind.Identifier ? (target.data as IdentifierData).name : "an assignment target";
		bound.push({ bound: true, name, fallback: null, fallbackType: null, bindingMayThrow: target.kind != NodeKind.Identifier, bind: (value: Node, out: Node[]): void => assignTarget(target, value, loc, ctx, out) });
	}
	lowerIteratorPattern(base, bound, rest, loc, ctx, items);
}

function assignPattern(pattern: Node, base: Node, loc: SourceLocation, ctx: TransformContext, items: Node[]): void {
	if (pattern.kind == NodeKind.ArrayLiteral) {
		const elements = (pattern.data as ArrayLiteralData).elements;
		if (destrIterates(base.nodeType)) {
			assignIteratorPattern(elements, base, loc, ctx, items);
			return;
		}
		for (let i = 0; i < elements.length; i += 1) {
			const target = elements[i];
			if (target.kind == NodeKind.SpreadExpr) {
				if (i != elements.length - 1) throw new Error(REST_NOT_LAST_REACHED);
				const restTarget = (target.data as SpreadExprData).spreadArg;
				const restType = isGrowableArray(restTarget.nodeType) ? restTarget.nodeType : destrRestElemType(base.nodeType);
				const rest = arrayRestValue(base, i, restType, loc, ctx, items);
				if (rest == null) {
					reportTransformError(ctx, "a rest element in a destructuring assignment needs an array on the right side", target.location);
					continue;
				}
				assignTarget((target.data as SpreadExprData).spreadArg, rest, loc, ctx, items);
				continue;
			}
			const access = makeArrayAccess(cloneNodeKeepSem(base), makeNumber(i, loc), loc);
			const elemType = destrElemType(base, i);
			if (elemType != null) access.nodeType = elemType;
			assignTarget(target, access, loc, ctx, items);
		}
		return;
	}
	const od = pattern.data as ObjectLiteralData;
	for (let i = 0; i < od.properties.length; i += 1) {
		const target = od.properties[i];
		if (target.kind == NodeKind.SpreadExpr) {
			reportTransformError(ctx, "a rest property in a destructuring assignment is not supported; destructure into a declaration", target.location);
			continue;
		}
		const access = makeMember(cloneNodeKeepSem(base), od.keys[i], loc);
		const fieldType = destrNamedFieldType(base.nodeType, od.keys[i]);
		if (fieldType != null) access.nodeType = fieldType;
		assignTarget(target, access, loc, ctx, items);
	}
}

function expandPatternAssign(stmt: Node, ctx: TransformContext): Node[] {
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr) return [stmt];
	const bd = e.data as BinaryExprData;
	if (bd.operator != "=" || !isPattern(bd.left)) return [stmt];
	const items: Node[] = [];
	const source = destrIterates(bd.right.nodeType) ? bd.right : tempOf(bd.right, stmt.location, ctx, items);
	assignPattern(bd.left, source, stmt.location, ctx, items);
	return items;
}

// Simple RHS (identifier/member/access) → skip temp
function destructuringBase(d: DestructuringDeclData, loc: SourceLocation, ctx: TransformContext, result: Node[]): Node {
	const initKind = d.destrInit.kind;
	if ((initKind == NodeKind.Identifier || initKind == NodeKind.MemberExpr || initKind == NodeKind.ArrayAccess) && cloneIfPure(d.destrInit) != null) return d.destrInit;
	const sym = freshTempSym(ctx, "destr", d.destrInit.nodeType != null ? d.destrInit.nodeType : noneType());
	const tempDecl = makeVarDecl(sym.name, d.destrInit, DeclKind.Const, loc);
	tempDecl.resolvedSym = sym;
	// Propagate type so nativeLower can rewrite tuple access (t[0] → t._0)
	if (d.destrInit.nodeType != null) {
		tempDecl.nodeType = d.destrInit.nodeType;
	}
	result.push(tempDecl);
	return makeIdentResolved(sym, loc);
}

// A pattern key that names a method binds the method value; it runs ahead of
// lowerImplicitConv, which turns the conversion into a closure pair.
export function lowerMethodDestructuring(program: Node, ctx: TransformContext): Node {
	walkExpandBlocks(program, expandMethodDestructuring, ctx);
	return program;
}

function expandMethodDestructuring(stmt: Node, ctx: TransformContext): Node[] {
	if (stmt.kind != NodeKind.DestructuringDecl) return [stmt];
	const d = stmt.data as DestructuringDeclData;
	if (d.destrPattern.kind != NodeKind.ObjectPattern) return [stmt];
	const pattern = d.destrPattern.data as ObjectPatternData;
	const methods: Node[] = [];
	const rest: Node[] = [];
	for (const prop of pattern.patternProps) {
		if (prop.kind == NodeKind.ObjectPatternProp && prop.resolvedSym != null) methods.push(prop);
		else rest.push(prop);
	}
	if (methods.length == 0) return [stmt];
	const loc = stmt.location;
	const result: Node[] = [];
	const base = destructuringBase(d, loc, ctx, result);
	const declKind = boolToDeclKind(d.destrIsConst);
	for (const prop of methods) {
		const p = prop.data as ObjectPatternPropData;
		if (p.propAlias.kind != NodeKind.Identifier) throw new Error("internal: destructured method '" + p.propKey + "' has no identifier binding");
		const read = makeMember(base, p.propKey, loc);
		read.resolvedSym = prop.resolvedSym;
		read.nodeType = prop.resolvedSym!.symbolType;
		const conv = createNode(NodeKind.HiddenStdConv, { convExpr: read, convType: prop.nodeType! }, syntheticToken(loc));
		conv.nodeType = prop.nodeType;
		conv.flags = conv.flags.incl(NodeFlag.Sem);
		const decl = makeVarDecl((p.propAlias.data as IdentifierData).name, conv, declKind, loc);
		decl.resolvedSym = p.propAlias.resolvedSym;
		result.push(decl);
	}
	if (rest.length > 0) {
		pattern.patternProps = rest;
		d.destrInit = base;
		result.push(stmt);
	}
	return result;
}

function bindsEachLiteralElement(pattern: Node, init: Node): boolean {
	if (pattern.kind != NodeKind.ArrayPattern || init.kind != NodeKind.ArrayLiteral) return false;
	const apd = pattern.data as ArrayPatternData;
	const elements = (init.data as ArrayLiteralData).elements;
	if (apd.hasRestElement || apd.patternElements.length != elements.length) return false;
	for (const fallback of apd.patternDefaults) {
		if (fallback != null) return false;
	}
	for (let i = 0; i < elements.length; i += 1) {
		const target = apd.patternElements[i];
		const element = elements[i];
		if (element.kind == NodeKind.SpreadExpr) return false;
		if (isNestedPattern(target)) {
			if (!bindsEachLiteralElement(target, element)) return false;
			continue;
		}
		if (target.kind != NodeKind.Identifier) return false;
		const bound = target.resolvedSym != null ? target.resolvedSym.symbolType : null;
		if (bound != null && element.nodeType != null && !sameType(bound, element.nodeType)) return false;
	}
	return true;
}

function namesAnyOf(n: Node | null, names: string[]): boolean {
	if (n == null) return false;
	if (n.kind == NodeKind.Identifier) return names.includes((n.data as IdentifierData).name);
	let found = false;
	forEachChild(n, (child: Node): void => {
		if (!found && namesAnyOf(child, names)) found = true;
	});
	return found;
}

function initNamesABinding(decl: Node): boolean {
	const bound: string[] = [];
	declaredNames(decl, bound);
	return namesAnyOf((decl.data as DestructuringDeclData).destrInit, bound);
}

function bindLiteralElements(pattern: Node, init: Node, declKind: DeclKind, loc: SourceLocation, ctx: TransformContext, items: Node[]): void {
	const targets = (pattern.data as ArrayPatternData).patternElements;
	const elements = (init.data as ArrayLiteralData).elements;
	for (let i = 0; i < elements.length; i += 1) {
		const target = targets[i];
		if (isNestedPattern(target)) {
			bindLiteralElements(target, elements[i], declKind, loc, ctx, items);
			continue;
		}
		const name = (target.data as IdentifierData).name;
		if (name == "_") {
			if (cloneIfPure(elements[i]) == null) tempOf(elements[i], loc, ctx, items);
			continue;
		}
		const decl = makeVarDecl(name, elements[i], declKind, loc);
		decl.resolvedSym = target.resolvedSym;
		takeOverDecl(ctx, decl, target.resolvedSym);
		items.push(decl);
	}
}

function expandDestructuring(stmt: Node, ctx: TransformContext): Node[] {
	if (stmt.kind == NodeKind.ExprStmt) return expandPatternAssign(stmt, ctx);
	if (stmt.kind != NodeKind.DestructuringDecl) return [stmt];
	const d = stmt.data as DestructuringDeclData;
	const loc = stmt.location;
	const result: Node[] = [];
	if (bindsEachLiteralElement(d.destrPattern, d.destrInit) && !initNamesABinding(stmt)) {
		bindLiteralElements(d.destrPattern, d.destrInit, boolToDeclKind(d.destrIsConst), loc, ctx, result);
		return result;
	}

	const baseExpr = d.destrPattern.kind == NodeKind.ArrayPattern && destrIterates(d.destrInit.nodeType) ? d.destrInit : destructuringBase(d, loc, ctx, result);

	const dk = boolToDeclKind(d.destrIsConst);
	if (d.destrPattern.kind == NodeKind.ArrayPattern) {
		const expanded = expandArrayRet(d.destrPattern, baseExpr, dk, loc, ctx);
		for (const node of expanded) {
			result.push(node);
		}
	}
	if (d.destrPattern.kind == NodeKind.ObjectPattern) {
		const expanded = expandObjectRet(d.destrPattern, baseExpr, dk, loc, ctx);
		for (const node of expanded) {
			result.push(node);
		}
	}

	return result;
}

// ===== Tests =====
test "array 2 elements" { assert stmtCountAfter("const [a, b] = f();", lowerDestructuring) == 3; }

test "first stmt is temp VarDecl" { assert firstStmtKindAfter("const [a, b] = f();", lowerDestructuring) == NodeKind.VariableDecl; }

test "object destructuring" { assert stmtCountAfter("const { x, y } = f();", lowerDestructuring) == 3; }

test "simple RHS skips temp" { assert stmtCountAfter("const [a, b] = myVar;", lowerDestructuring) == 2; }

test "non-destructuring passthrough" { assert stmtCountAfter("const x = 1;", lowerDestructuring) == 1; }

test "preserves surrounding stmts" { assert stmtCountAfter("let z = 0; const [a, b] = f(); let w = 1;", lowerDestructuring) == 5; }

function lastInitKind(input: string): NodeKind {
	const parsed = parseInput(input);
	if (!parsed.ok) return NodeKind.Program;
	const stmts = getStmts(lowerDestructuring(parsed.value, makeCtx()));
	if (stmts.length == 0) return NodeKind.Program;
	const last = stmts[stmts.length - 1];
	if (last.kind != NodeKind.VariableDecl) return last.kind;
	return (last.data as VariableDeclData).initializer.kind;
}

test "object default lowers to a conditional init" { assert lastInitKind("const { x = 1 } = f();") == NodeKind.ConditionalExpr; }

test "array default lowers to a conditional init" { assert lastInitKind("const [a = 1] = f();") == NodeKind.ConditionalExpr; }

test "no default keeps a bare access" { assert lastInitKind("const { x } = f();") == NodeKind.MemberExpr; }

test "a pattern assignment evaluates its right side once into a temp" { assert stmtCountAfter("[a, b] = [b, a];", lowerDestructuring) == 3; }

test "a nested pattern assignment takes one temp per level" { assert stmtCountAfter("[a, [b, c]] = f();", lowerDestructuring) == 5; }

test "an assignment to a plain target passes through" { assert stmtCountAfter("a = [b];", lowerDestructuring) == 1; }

test "a literal initializer becomes one declaration per binding, with no temp" {
	assert stmtCountAfter("const [a, b] = [f(), g()];", lowerDestructuring) == 2;
	assert lastInitKind("const [a, b] = [f(), g()];") == NodeKind.CallExpr;
}

test "a nested literal initializer becomes one declaration per binding" { assert stmtCountAfter("const [[a, b], c] = [[f(), g()], h()];", lowerDestructuring) == 3; }

test "an elided element of a literal initializer is still evaluated" { assert stmtCountAfter("const [, b] = [f(), g()];", lowerDestructuring) == 2; }

test "a literal initializer keeps its temp beside a default, a spread or another length" {
	assert stmtCountAfter("const [a = 1, b] = [f(), g()];", lowerDestructuring) == 3;
	assert stmtCountAfter("const [a, b] = [...xs, g()];", lowerDestructuring) == 3;
	assert stmtCountAfter("const [a, b] = [f()];", lowerDestructuring) == 3;
	assert stmtCountAfter("const [[a, b], c] = [h(), g()];", lowerDestructuring) == 4;
}

test "a literal initializer that names one of its bindings keeps its temp" { assert stmtCountAfter("const [a, b] = [f(), a];", lowerDestructuring) == 3; }
