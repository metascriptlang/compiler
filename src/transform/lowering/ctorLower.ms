// Constructor lowering — materialize instance field initializers as
// assignments inside the constructor body.
//
// Canonical order: `super(args)` → own field initializers in declaration order
// → user constructor body. The C backend used to emit the defaults at the `new`
// site instead, which ran them BEFORE super() and never walked the parent
// chain; the JS backend dropped PropertyDecl entirely and ran them nowhere.
// Semantics are TS `[[Set]]` (assignment in the constructor), so one lowering
// serves both backends.

import {
	Node, NodeKind, ClassDeclData, PropertyDeclData, ConstructorDeclData,
	BlockStmtData, ProgramData, ExportDeclData, DecoratedDeclData,
	ExprStmtData, CallExprData, IdentifierData, FunctionDeclData, BinaryExprData, MemberExprData,
	createNodeAt, SymbolKind, Symbol, Type,
} from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { TransformContext, newLoweredSym, mintingChecker, pointDeclAt } from "../context";
import { makeAssign, makeMember, makeExprStmt, makeTypedIdent, makeTypedIdentResolved, makeBlock, makeCall, makeIdent } from "../util";
import { createFunction, voidType, classParentOf, getProperty, isUnresolvedType } from "../../checker/types";
import { parentClassSymOf, makeSymbol } from "../../checker/symbol";
import { ctorRoutineFor, ctorFormalTypes, isCtorSignature, ctorBodiesOnDemand } from "../../checker/ctorRoutine";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { instantiateParentClass } from "../../checker/instantiate";
import { lowerMethodToFunction } from "./methodToFunction";
import { parseInput, getStmts, checkedCtx } from "../testUtil";
import { checkProgram } from "../../checker/checkPass";

function rebindReceiver(node: Node, from: Symbol, to: Symbol): void {
	if (node.kind == NodeKind.Identifier && node.resolvedSym == from) node.resolvedSym = to;
	forEachChild(node, (child: Node): void => { rebindReceiver(child, from, to); });
}

export function fieldInitAssignment(member: Node, receiverType: Type | null, thisSym: Symbol | null, copy: boolean = false): Node {
	const pd = member.data as PropertyDeclData;
	if (copy) {
		const kept = pd.propInitializer;
		pd.propInitializer = cloneNodeKeepSem(kept);
		const stmt = fieldInitAssignment(member, receiverType, thisSym);
		pd.propInitializer = kept;
		return stmt;
	}
	// Untyped initializers (an empty array literal) codegen by their
	// declared field type, not by a guessed default.
	if (pd.propInitializer.nodeType == null && member.nodeType != null) {
		pd.propInitializer.nodeType = member.nodeType;
	}
	const receiver = thisSym != null
		? makeTypedIdentResolved(thisSym, receiverType, member.location)
		: makeTypedIdent("this", receiverType, member.location);
	if (thisSym != null && member.paramSyms != null) rebindReceiver(pd.propInitializer, member.paramSyms[0], thisSym);
	const target = makeMember(receiver, pd.propName, member.location);
	if (target.nodeType == null && member.nodeType != null) {
		target.nodeType = member.nodeType;
	}
	const assign = makeAssign(target, pd.propInitializer, member.location);
	// The initializer now lives in exactly one place. Leaving it on the
	// PropertyDecl too would hand later passes the same node twice.
	pd.propInitializer = null as unknown as Node;
	return makeExprStmt(assign, member.location);
}

// Every constructor but the last runs a copy of each initializer, so the node itself lives once.
function fieldInitStatements(classNode: Node, cd: ClassDeclData, thisSym: Symbol | null, copy: boolean = false): Node[] {
	const stmts: Node[] = [];
	for (const member of cd.classBody) {
		if (member.kind == NodeKind.PropertyDecl) {
			const pd = member.data as PropertyDeclData;
			if (!pd.propIsStatic && pd.propInitializer != null) {
				stmts.push(fieldInitAssignment(member, classNode.nodeType, thisSym, copy));
			}
		}
	}
	return stmts;
}

// A parameter property's field takes its constructor parameter's value before any field initializer runs.
function paramPropertyStatements(classNode: Node, cd: ClassDeclData, ctorNode: Node, thisSym: Symbol | null): Node[] {
	const stmts: Node[] = [];
	const ctorData = ctorNode.data as ConstructorDeclData;
	for (let i = 0; i < ctorData.ctorParamProps.length; i += 1) {
		const written = ctorData.ctorParamProps[i];
		if (written == null) continue;
		const name = ctorData.ctorParams[i];
		if (ctorNode.paramSyms == null || i + 1 >= ctorNode.paramSyms.length) {
			throw new Error(`internal: parameter property '${name}' of class '${cd.className}' has no constructor parameter symbol`);
		}
		const fieldType = getProperty(classNode.nodeType, name);
		if (isUnresolvedType(fieldType)) {
			throw new Error(`internal: parameter property '${name}' of class '${cd.className}' declared no field`);
		}
		const paramSym = ctorNode.paramSyms[i + 1];
		const receiver = thisSym != null
			? makeTypedIdentResolved(thisSym, classNode.nodeType, written.location)
			: makeTypedIdent("this", classNode.nodeType, written.location);
		const target = makeMember(receiver, name, written.location);
		target.nodeType = fieldType;
		stmts.push(makeExprStmt(makeAssign(target, makeTypedIdentResolved(paramSym, paramSym.symbolType, written.location), written.location), written.location));
	}
	return stmts;
}

function isSuperCallStmt(stmt: Node): boolean {
	if (stmt == null || stmt.kind != NodeKind.ExprStmt) return false;
	const ed = stmt.data as ExprStmtData;
	if (ed.expr == null || ed.expr.kind != NodeKind.CallExpr) return false;
	const call = ed.expr.data as CallExprData;
	if (call.callee == null || call.callee.kind != NodeKind.Identifier) return false;
	return (call.callee.data as IdentifierData).name == "super";
}

// What a constructor runs before its written body, after an explicit `super(...)`: parameter properties, then field initializers.
// A copy leaves the class's initializer nodes in place, for a reader that inlines the constructor.
export function ctorInitStatements(classNode: Node, ctorNode: Node, copy: boolean): Node[] {
	const cd = classNode.data as ClassDeclData;
	const thisSym = ctorNode.paramSyms != null && ctorNode.paramSyms.length > 0 ? ctorNode.paramSyms[0] : null;
	return paramPropertyStatements(classNode, cd, ctorNode, thisSym).concat(fieldInitStatements(classNode, cd, thisSym, copy));
}

function lowerCtorBody(classNode: Node, cd: ClassDeclData, ctorNode: Node, copy: boolean): void {
	const ctorData = ctorNode.data as ConstructorDeclData;
	if (ctorData.ctorBody == null || ctorData.ctorBody.kind != NodeKind.BlockStmt) return;
	const inits = ctorInitStatements(classNode, ctorNode, copy);
	if (inits.length == 0) return;
	const body = ctorData.ctorBody.data as BlockStmtData;
	let at = 0;
	if (body.statements.length > 0 && isSuperCallStmt(body.statements[0])) at = 1;
	const merged: Node[] = [];
	let i = 0;
	while (i < at) {
		merged.push(body.statements[i]);
		i += 1;
	}
	for (const s of inits) { merged.push(s); }
	while (i < body.statements.length) {
		merged.push(body.statements[i]);
		i += 1;
	}
	body.statements = merged;
}

// An implicit `super()` is only safe to synthesize when the parent constructor
// takes no arguments — there is nothing to forward otherwise. A `super`
// identifier with no resolvedSym is worse than none: both backends fall through
// to their generic call path and emit a call to an undefined symbol.
function implicitSuperStmt(classNode: Node, cd: ClassDeclData, ctx: TransformContext): Node {
	if (cd.classExtends == "") return null as unknown as Node;
	if (classNode.resolvedSym == null) return null as unknown as Node;
	const instance = ctx != null && ctx.checkerCtx != null ? instantiateParentClass(classParentOf(classNode.resolvedSym.symbolType), ctx.checkerCtx) : null;
	const parentSym = instance != null ? instance : parentClassSymOf(classNode.resolvedSym);
	if (parentSym == null) return null as unknown as Node;
	const parentCtor = ctorRoutineFor(mintingChecker(ctx, "<constructor>"), parentSym);
	if (parentCtor == null) return null as unknown as Node;
	const parentParams = ctorFormalTypes(parentCtor);
	if (parentParams != null && parentParams.length > 0) return null as unknown as Node;
	const loc = classNode.location;
	const callee = makeIdent("super", loc);
	callee.resolvedSym = parentCtor;
	const call = makeCall(callee, [], loc);
	call.nodeType = voidType();
	return makeExprStmt(call, loc);
}

function synthesizeCtor(classNode: Node, cd: ClassDeclData, ctx: TransformContext): void {
	const loc = classNode.location;
	const stmts: Node[] = [];
	const thisSym = newLoweredSym(ctx, SymbolKind.Parameter, "this", classNode.nodeType);
	const superStmt = implicitSuperStmt(classNode, cd, ctx);
	if (superStmt != null) stmts.push(superStmt);
	for (const s of fieldInitStatements(classNode, cd, thisSym)) { stmts.push(s); }
	const ctorNode = createNodeAt(NodeKind.ConstructorDecl, {
		ctorParams: [],
		ctorParamTypes: [],
		ctorBody: makeBlock(stmts, loc),
		ctorDefaults: [],
		ctorVisibility: "",
		ctorParamProps: [],
		ctorFlags: "",
	}, loc);
	// methodToFunction widens typeChildren with the receiver only when a Function
	// type is already present; without it `this` lifts as void*.
	ctorNode.nodeType = createFunction([], [], voidType());
	ctorNode.paramSyms = [thisSym];
	const classSym = classNode.resolvedSym;
	const routine = classSym != null ? ctorRoutineFor(mintingChecker(ctx, "<constructor>"), classSym) : null;
	if (routine == null) throw new Error(`internal: class '${(classNode.data as ClassDeclData).className}' reached constructor synthesis without a routine symbol`);
	pointDeclAt(routine, ctorNode);
	routine.location = ctorNode.location;
	ctorNode.resolvedSym = routine;
	cd.classBody.push(ctorNode);
}

function ensureImplicitSuper(classNode: Node, cd: ClassDeclData, ctorNode: Node, ctx: TransformContext): void {
	const ctorData = ctorNode.data as ConstructorDeclData;
	if (ctorData.ctorBody == null || ctorData.ctorBody.kind != NodeKind.BlockStmt) return;
	const body = ctorData.ctorBody.data as BlockStmtData;
	if (body.statements.length > 0 && isSuperCallStmt(body.statements[0])) return;
	const superStmt = implicitSuperStmt(classNode, cd, ctx);
	if (superStmt == null) return;
	const merged: Node[] = [superStmt];
	for (const s of body.statements) { merged.push(s); }
	body.statements = merged;
}

function lowerClassNode(classNode: Node, ctx: TransformContext): void {
	const cd = classNode.data as ClassDeclData;
	const ctorNodes: Node[] = [];
	for (const member of cd.classBody) {
		const ctor = member.kind == NodeKind.DecoratedDecl ? (member.data as DecoratedDeclData).decoratedNode : member;
		if (ctor != null && ctor.kind == NodeKind.ConstructorDecl && !isCtorSignature(ctor)) ctorNodes.push(ctor);
	}
	if (ctorNodes.length == 0) {
		if (ctorBodiesOnDemand(classNode.resolvedSym)) return;
		synthesizeCtor(classNode, cd, ctx);
		return;
	}
	for (let i = 0; i < ctorNodes.length; i += 1) {
		ensureImplicitSuper(classNode, cd, ctorNodes[i], ctx);
		lowerCtorBody(classNode, cd, ctorNodes[i], i + 1 < ctorNodes.length);
	}
}

export function lowerCtorInit(program: Node, ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	for (const stmt of pd.programStmts) {
		let target = stmt;
		if (target.kind == NodeKind.ExportDecl) {
			target = (target.data as ExportDeclData).exportedDecl;
		}
		if (target != null && target.kind == NodeKind.ClassDecl) {
			// Callable-namespace attachment (Number.MAX_SAFE_INTEGER): the
			// name resolves to a Function, not a type — there is no instance
			// to construct, so synthesizing/lifting a ctor would emit a
			// bogus <Name>_init with unresolved receiver types.
			if (target.resolvedSym != null && target.resolvedSym.symbolKind == SymbolKind.Function) {
				continue;
			}
			lowerClassNode(target, ctx);
		}
	}
	return program;
}

// ===== Test Helpers =====

function ctorStmtKinds(input: string): string {
	const result = parseInput(input);
	if (!result.ok) return "PARSE_ERROR";
	const prog = lowerCtorInit(result.value, checkedCtx(checkProgram(result.value)));
	const stmts = getStmts(prog);
	if (stmts.length == 0) return "NO_STMTS";
	const cd = stmts[0].data as ClassDeclData;
	for (const member of cd.classBody) {
		if (member.kind == NodeKind.ConstructorDecl) {
			const body = (member.data as ConstructorDeclData).ctorBody.data as BlockStmtData;
			let out = "";
			for (const s of body.statements) {
				out = out + (isSuperCallStmt(s) ? "super," : "stmt,");
			}
			return out;
		}
	}
	return "NO_CTOR";
}

function liftedInitNames(input: string): string {
	const result = parseInput(input);
	if (!result.ok) return "PARSE_ERROR";
	const ctx = checkedCtx(checkProgram(result.value));
	let prog = lowerCtorInit(result.value, ctx);
	prog = lowerMethodToFunction(prog, ctx);
	let out = "";
	for (const stmt of getStmts(prog)) {
		if (stmt.kind == NodeKind.FunctionDecl) {
			out = out + (stmt.data as FunctionDeclData).fnName + ",";
		}
	}
	return out;
}

function remainingInitializers(input: string): number {
	const result = parseInput(input);
	if (!result.ok) return -1;
	const prog = lowerCtorInit(result.value, checkedCtx(checkProgram(result.value)));
	const stmts = getStmts(prog);
	const cd = stmts[0].data as ClassDeclData;
	let n = 0;
	for (const member of cd.classBody) {
		if (member.kind == NodeKind.PropertyDecl && (member.data as PropertyDeclData).propInitializer != null) {
			n += 1;
		}
	}
	return n;
}

function synthesizedReceiverIsItsParam(input: string): boolean {
	const result = parseInput(input);
	if (!result.ok) return false;
	const prog = lowerCtorInit(result.value, checkedCtx(checkProgram(result.value)));
	const cd = getStmts(prog)[0].data as ClassDeclData;
	for (const member of cd.classBody) {
		if (member.kind != NodeKind.ConstructorDecl) continue;
		if (member.paramSyms == null || member.paramSyms.length != 1) return false;
		const init = ((member.data as ConstructorDeclData).ctorBody.data as BlockStmtData).statements[0];
		const assign = (init.data as ExprStmtData).expr.data as BinaryExprData;
		return (assign.left.data as MemberExprData).object.resolvedSym == member.paramSyms[0];
	}
	return false;
}

// ===== Tests =====

test "field initializers move into the constructor" {
	assert ctorStmtKinds("class A { x: number = 1; constructor() { foo(); } }") == "stmt,stmt,";
}

test "field initializers land after an explicit super call" {
	assert ctorStmtKinds("class A extends B { x: number = 1; constructor() { super(); foo(); } }") == "super,stmt,stmt,";
}

test "the initializer is left in exactly one place" {
	assert remainingInitializers("class A { x: number = 1; constructor() {} }") == 0;
}

test "a static field is not moved into the constructor" {
	assert remainingInitializers("class A { static x: number = 1; constructor() {} }") == 1;
}

test "a class without a constructor gets one" {
	assert ctorStmtKinds("class A { x: number = 1; }") == "stmt,";
}

test "the synthesized constructor takes the initializer with it" {
	assert remainingInitializers("class A { x: number = 1; }") == 0;
}

test "a synthesized constructor's receiver is its one parameter symbol" {
	assert synthesizedReceiverIsItsParam("class A { x: number = 1; }");
}

test "a class with no initializers keeps its body" {
	assert ctorStmtKinds("class A { x: number; constructor() { foo(); } }") == "stmt,";
}

test "a synthesized constructor lifts to <Class>_init" {
	assert liftedInitNames("class A { x: number = 1; }") == "A_init,";
}

test "every class in a chain gets an _init to call" {
	assert liftedInitNames("class A { x: number = 1; } class B extends A { y: number = 2; }") == "A_init,B_init,";
}
