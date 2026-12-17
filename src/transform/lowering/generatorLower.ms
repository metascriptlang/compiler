// Generator Lowering — transforms function* into state machines
//
// Converts yield-based generator functions into regular functions returning
// iterator objects with a next() method containing a state dispatch loop.
//
// function* counter(max) {       function counter(max) {
//     let i = 0;                     let $state = 0;
//     while (i < max) {              let i;
//         yield i;           →       return { next: function() {
//         i = i + 1;                     while (true) {
//     }                                      switch ($state) {
// }                                          case 0: i = 0; $state = 1; break;
//                                            case 1: ...
//                                            default: return { value: null, done: true };
//                                            }
//                                        }
//                                    }};
//                                }

import {
	Node, NodeKind, DeclKind, SourceLocation, createNode,
	ProgramData, BlockStmtData, FunctionDeclData, FunctionExprData,
	VariableDeclData, IfStmtData, WhileStmtData, DoWhileStmtData,
	SwitchStmtData, SwitchCaseData, BreakStmtData, ContinueStmtData,
	ExprStmtData, TryCatchStmtData, YieldExprData, BinaryExprData, ReturnStmtData,
	MethodDeclData, Type, TypeKind,
	IdentifierData, NumberLiteralData, Symbol, SymbolKind, HiddenDerefData, HiddenStdConvData, MemberExprData, ArrayAccessData, TypeAssertionData,
	isEmptyBlock, makeLoc,
} from "../../ast/node";
import { isScopeBoundary } from "../../ast/shape";
import { forEachChild, anyChild, anyDescendant, Visit } from "../../ast/visitor";
import { mapChildren } from "../walker";
import { setFlag, hasFlag, SymbolFlag, RoutineFlag, routineFlagSet } from "../../checker/symbol";
import { isIterator, getIteratorYieldType, generatorNextFnType, sendingIteratorSent, isGeneratorResult, hasGenericParams, createIteratorResult, getProperty, isMaybeType, isStepUnion, stepArmIndex, stepValueType, isSteppedIterator } from "../../checker/types";
import { wrapMaybeValue } from "../maybeCarrier";
import { TransformContext, SymSet, createSymSet, symSetAdd, symSetContains, reportTransformError, newLoweredSym, mintSym } from "../context";
import {
	makeIdentResolved, makeTypedIdentResolved, makeNull, makeNumber, makeBool,
	makeBlock, makeVarDecl, makeExprStmt, makeReturn,
	makeIf, makeWhile, makeBinary, makeAssign, makeContinue, makeCall,
	makeObjectLiteral, syntheticToken, extractBodyStmts,
	makeTryCatch, makeTryFinally, makeCatchSym, makeMoveExpr, makeString,
	makeSwitch, makeSwitchCase, makeDefaultValue, takeOverDecl,
} from "../util";
import { createClosureType, createRef, int32Type, booleanType, hasAsgnFlag, isCountedRef, peelTransparentInstance, skipModifier } from "../../checker/types";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { isGenericFn, stdSymbol } from "../../checker/context";
import { closeIterator } from "./forOfLower";
import { stmtCountAfter, firstStmtKindAfter, parseInput, makeCtx, checkedCtx, checkedStmtCount } from "../testUtil";
import { checkProgram } from "../../checker/checkPass";

// ===== Data Structures =====

export interface GenState {
	index: number;
	isYield: boolean;
	nextState: number;
	stmts: Node[];
	yieldVarSym: Symbol | null;  // binding assigned from yield (for async resume)
	yieldVarType: Type | null;     // type of the variable (for unboxing msFutureRead)
	excLanding: number;     // reference exceptionTable[i]: state to jump to if this state raises (-1 = not yet marked, RAISES_OUT = past every try)
}

// Active while-with-yield scope. break/continue inside the body must
// transition to these states; a bare C `break;`/`continue;` would exit the
// outer dispatcher while(1) and leave the future un-completed.
export interface LoopFrame {
	breakState: number;
	continueState: number;
	label: string;
	isLoop: boolean;
}

// Active finally scope (finallyPath port, reference closureiters): a
// yield-containing try with a yield-free finally inlines its finally body at
// every exit of the try. loopDepth = loopStack length when the try began; a
// break/continue only crosses the try — and so only runs the finally — when
// its target loop sits outside the try (frame.loopDepth > target loop index).
export interface FinallyFrame {
	stmts: Node[];
	loopDepth: number;
	landingDepth: number;
}

const RAISES_OUT: number = -2;

export interface StateCollector {
	items: GenState[];
	loopStack: LoopFrame[];
	excType: Type | null;   // std's Error, the type $curExc carries
	finallyStack: FinallyFrame[];
	landings: number[];
	stateSym: Symbol;
	curExcSym: Symbol;
	genReturns?: boolean;
	genResultType?: Type;
	closeOpSym?: Symbol;
	sentSym?: Symbol;
	absentYield?: boolean;
	returnedSym?: Symbol;
	ctx?: TransformContext;
}

interface SplitDiag {
	message: string;
	loc: SourceLocation;
}

let pendingSplitDiags: SplitDiag[] = [];

const YIELD_IN_EXPR = "a yield or await inside an expression is not supported on the C backend yet; bind it to a variable first (`const v = await p;`)";

function reportUnsplit(node: Node, message: string): void {
	pendingSplitDiags.push({ message, loc: node.location });
}



// ===== Helpers =====

// Reference parity (captureVar): env fields always carry their original type.
function collectDeclTypes(node: Node, syms: Symbol[], types: Type[]): void {
	if (node == null || isScopeBoundary(node)) return;
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) {
		const d = node.data as VariableDeclData;
		let t = node.nodeType;
		if (t == null && d.initializer != null) t = d.initializer.nodeType;
		if (t == null) t = node.resolvedSym.symbolType;
		if (t != null) {
			syms.push(node.resolvedSym);
			types.push(t);
		}
	}
	forEachChild(node, (child: Node): void => { collectDeclTypes(child, syms, types); });
}

// A local without its symbol cannot be told from another of its spelling.
export function collectStateLocals(node: Node | null, ctx: TransformContext, out: SymSet): void {
	if (node == null || isScopeBoundary(node)) return;
	if (node.kind == NodeKind.VariableDecl) {
		if (node.resolvedSym != null) {
			symSetAdd(out, node.resolvedSym);
		} else {
			reportTransformError(ctx, `internal: the local '${(node.data as VariableDeclData).declName}' reached the state machine without its symbol`, node.location);
		}
	}
	forEachChild(node, (child: Node): void => { collectStateLocals(child, ctx, out); });
}

function addressRoot(node: Node): Symbol | null {
	let path = node;
	while (path != null) {
		match (path.kind) {
			NodeKind.Identifier => { return path.resolvedSym; },
			NodeKind.MemberExpr => { path = (path.data as MemberExprData).object; },
			NodeKind.ArrayAccess => { path = (path.data as ArrayAccessData).array; },
			NodeKind.HiddenAddr | NodeKind.HiddenDeref => { path = (path.data as HiddenDerefData).expr; },
			NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => { path = (path.data as HiddenStdConvData).convExpr; },
			NodeKind.TypeAssertion => { path = (path.data as TypeAssertionData).asExpr; },
			_ => { return null; },
		};
	}
	return null;
}

export function outlivesSuspension(t: Type | null): boolean {
	if (t == null) return false;
	if (hasAsgnFlag(t) || isCountedRef(t)) return true;
	const base = peelTransparentInstance(t);
	return base != t && outlivesSuspension(base);
}

function extendStateLifetimes(node: Node | null, locals: SymSet, live: Symbol[], lifted: SymSet, ctx: TransformContext): void {
	if (node == null || isScopeBoundary(node)) return;
	if (node.kind == NodeKind.YieldExpr) {
		for (const sym of live) {
			if (outlivesSuspension(sym.symbolType)) symSetAdd(lifted, sym);
		}
	} else if (node.kind == NodeKind.HiddenAddr) {
		const sym = addressRoot(node);
		if (sym != null && symSetContains(locals, sym)) {
			const held = skipModifier(sym.symbolType);
			const bare = held != null ? peelTransparentInstance(held) : null;
			if (bare != null && (bare.kind == TypeKind.Span || bare.kind == TypeKind.Borrow)) {
				reportTransformError(ctx, "a borrowed view cannot be stored in a suspending function's frame", node.location);
			} else {
				symSetAdd(lifted, sym);
			}
		}
	} else if (node.kind == NodeKind.VariableDecl) {
		extendStateLifetimes((node.data as VariableDeclData).initializer, locals, live, lifted, ctx);
		if (symSetContains(locals, node.resolvedSym)) live.push(node.resolvedSym!);
		return;
	} else if (node.kind == NodeKind.IfStmt) {
		const d = node.data as IfStmtData;
		extendStateLifetimes(d.condition, locals, live, lifted, ctx);
		const depth = live.length;
		extendStateLifetimes(d.consequent, locals, live, lifted, ctx);
		live.shrink(depth);
		extendStateLifetimes(d.alternate, locals, live, lifted, ctx);
		live.shrink(depth);
		return;
	} else if (node.kind == NodeKind.WhileStmt) {
		const d = node.data as WhileStmtData;
		extendStateLifetimes(d.whileCondition, locals, live, lifted, ctx);
		const depth = live.length;
		extendStateLifetimes(d.whileBody, locals, live, lifted, ctx);
		live.shrink(depth);
		return;
	} else if (node.kind == NodeKind.DoWhileStmt) {
		const d = node.data as DoWhileStmtData;
		const depth = live.length;
		extendStateLifetimes(d.doBody, locals, live, lifted, ctx);
		live.shrink(depth);
		extendStateLifetimes(d.doCondition, locals, live, lifted, ctx);
		return;
	}
	const depth = live.length;
	forEachChild(node, (child: Node): void => { extendStateLifetimes(child, locals, live, lifted, ctx); });
	if (node.kind == NodeKind.BlockStmt || node.kind == NodeKind.SwitchCase) live.shrink(depth);
}

export function localsOutlivingSuspension(body: Node, locals: SymSet, ctx: TransformContext): SymSet {
	const lifted = createSymSet();
	const live: Symbol[] = [];
	extendStateLifetimes(body, locals, live, lifted, ctx);
	return lifted;
}

function cloneStmts(stmts: Node[]): Node[] {
	const out: Node[] = [];
	for (const s of stmts) out.push(cloneNodeKeepSem(s));
	return out;
}

function loopPrefix(frames: LoopFrame[], n: number): LoopFrame[] {
	const out: LoopFrame[] = [];
	for (let i = 0; i < n; i += 1) out.push(frames[i]);
	return out;
}

function finallyPrefix(frames: FinallyFrame[], n: number): FinallyFrame[] {
	const out: FinallyFrame[] = [];
	for (let i = 0; i < n; i += 1) out.push(frames[i]);
	return out;
}

function landingPrefix(landings: number[], n: number): number[] {
	const out: number[] = [];
	for (let i = 0; i < n; i += 1) out.push(landings[i]);
	return out;
}

function lookupDeclIdx(syms: Symbol[], sym: Symbol): int32 {
	let i = 0;
	while (i < syms.length) {
		if (syms[i] == sym) return i as int32;
		i = i + 1;
	}
	return -1 as int32;
}

// The value a resume is handed when nothing was sent: the type's zero, and a nullable type's own absent value.
export function sentDefault(t: Type, loc: SourceLocation): Node {
	const zero = makeDefaultValue(t, loc);
	return zero.kind == NodeKind.NullLiteral && isMaybeType(t) ? wrapMaybeValue(zero, t, loc) : zero;
}

function buildIterResultType(returnNodeType: Type | null): Type | null {
	if (returnNodeType == null || !isGeneratorResult(returnNodeType)) return null;
	if (!isIterator(returnNodeType)) {
		const step = generatorNextFnType(returnNodeType);
		return step != null ? step.typeReturn : null;
	}
	const yieldType = getIteratorYieldType(returnNodeType);
	if (yieldType == null) return null;
	return createIteratorResult(yieldType);
}

// A step result: the IteratorResult<T> literal, or the arm of `IteratorYieldResult<T> | IteratorReturnResult<R>`
// that `done` names, stamped with its slot as the checker stamps an object literal into a union.
function makeIterResult(value: Node, done: boolean, loc: SourceLocation, resultType: Type | null): Node {
	const obj = makeObjectLiteral(
		["value", "done"],
		[value, makeBool(done, loc)],
		loc,
	);
	if (resultType != null) obj.nodeType = resultType;
	const arm = stepArmIndex(resultType, done);
	if (arm >= 0) obj.variantSlot = arm + 1;
	return obj;
}

// The result a finished generator gives: the value of `return v` when it carries one, else the zero of what the
// result's value holds once done (R of a step union, T of an IteratorResult<T>).
function makeDoneResult(loc: SourceLocation, resultType: Type | null, value: Node | null = null): Node {
	if (value != null) return makeIterResult(value, true, loc, resultType);
	const held = resultType == null ? null : isStepUnion(resultType) ? stepValueType(resultType, true) : getProperty(resultType, "value");
	return makeIterResult(resultType != null ? makeDefaultValue(held, loc) : makeNull(loc), true, loc, resultType);
}

export function makeStateAssign(stateNum: number, loc: SourceLocation, stateSym: Symbol): Node {
	return makeExprStmt(
		makeAssign(makeIdentResolved(stateSym, loc), makeNumber(stateNum, loc), loc),
		loc,
	);
}

function findLabeledFrame(sc: StateCollector, label: string): number {
	for (let i = sc.loopStack.length - 1; i >= 0; i -= 1) {
		if (sc.loopStack[i].label == label) return i;
	}
	return -1;
}

function innermostLoopFrame(sc: StateCollector): number {
	for (let i = sc.loopStack.length - 1; i >= 0; i -= 1) {
		if (sc.loopStack[i].isLoop) return i;
	}
	return -1;
}

function jumpFrame(sc: StateCollector, node: Node, capBreak: boolean, capContinue: boolean): number {
	if (node.kind == NodeKind.BreakStmt) {
		const label = (node.data as BreakStmtData).breakLabel;
		if (label != "") return findLabeledFrame(sc, label);
		if (capBreak) return -1;
		return sc.loopStack.length - 1;
	}
	const label = (node.data as ContinueStmtData).continueLabel;
	if (label != "") return findLabeledFrame(sc, label);
	if (capContinue) return -1;
	return innermostLoopFrame(sc);
}

function isStateJump(stmt: Node, sc: StateCollector): boolean {
	if (stmt.kind == NodeKind.ReturnStmt) return sc.genReturns == true;
	if (stmt.kind == NodeKind.BreakStmt || stmt.kind == NodeKind.ContinueStmt) return jumpFrame(sc, stmt, false, false) >= 0;
	return false;
}

function jumpExit(stmt: Node, sc: StateCollector, frameIdx: number, loc: SourceLocation, returned: Node | null = null): Node[] {
	if (stmt.kind == NodeKind.ReturnStmt) {
		const value = returned != null ? returned : returnedValue(stmt, sc);
		return [makeStateAssign(-1, loc, sc.stateSym), makeReturn(makeDoneResult(loc, sc.genResultType, value), loc)];
	}
	const frame = sc.loopStack[frameIdx];
	if (stmt.kind == NodeKind.BreakStmt) return [makeStateAssign(frame.breakState, loc, sc.stateSym)];
	if (!frame.isLoop) reportUnsplit(stmt, "internal: a continue targets a switch that was split into states");
	return [makeStateAssign(frame.continueState, loc, sc.stateSym)];
}

function crossesFinally(sc: StateCollector, frameIdx: number): boolean {
	for (const f of sc.finallyStack) {
		if (f.loopDepth > frameIdx) return true;
	}
	return false;
}

// The emitted `continue` must reach the state dispatcher: a jump nested in a C
// loop of its own is split instead (hasEscapingJump).
function rewriteJumps(node: Node, sc: StateCollector, capBreak: boolean, capContinue: boolean, loc: SourceLocation): Node {
	if (node == null || isScopeBoundary(node)) return node;
	if (node.kind == NodeKind.ReturnStmt) {
		if (sc.genReturns != true) return node;
		return makeBlock(jumpExit(node, sc, -1, loc), loc);
	}
	if (node.kind == NodeKind.BreakStmt || node.kind == NodeKind.ContinueStmt) {
		const idx = jumpFrame(sc, node, capBreak, capContinue);
		if (idx < 0) return node;
		const out = jumpExit(node, sc, idx, loc);
		out.push(makeContinue(loc));
		return makeBlock(out, loc);
	}
	let cb = capBreak;
	let cc = capContinue;
	if (node.kind == NodeKind.WhileStmt || node.kind == NodeKind.ForStmt || node.kind == NodeKind.ForOfStmt || node.kind == NodeKind.ForInStmt) {
		cb = true;
		cc = true;
	} else if (node.kind == NodeKind.DoWhileStmt) {
		cb = true;
		if (!(node.data as DoWhileStmtData).dwSwitchWrapper) cc = true;
	} else if (node.kind == NodeKind.SwitchStmt) {
		cb = true;
	}
	mapChildren(node, (child: Node): Node => rewriteJumps(child, sc, cb, cc, loc));
	return node;
}

function hasEscapingJump(node: Node, sc: StateCollector, capBreak: boolean, capContinue: boolean, inCLoop: boolean, underFinally: boolean): boolean {
	if (node == null || isScopeBoundary(node)) return false;
	if (node.kind == NodeKind.ReturnStmt) return sc.genReturns == true && (underFinally || crossesFinally(sc, -1));
	if (node.kind == NodeKind.BreakStmt || node.kind == NodeKind.ContinueStmt) {
		const idx = jumpFrame(sc, node, capBreak, capContinue);
		return idx >= 0 && (inCLoop || underFinally || crossesFinally(sc, idx));
	}
	if (node.kind == NodeKind.TryCatchStmt) {
		const td = node.data as TryCatchStmtData;
		const runsFinally = td.finallyBody != null && !isEmptyBlock(td.finallyBody);
		return anyChild(node, (child: Node): boolean => hasEscapingJump(child, sc, capBreak, capContinue, inCLoop, underFinally || (runsFinally && child != td.finallyBody)));
	}
	let cb = capBreak;
	let cc = capContinue;
	let inLoop = inCLoop;
	if (node.kind == NodeKind.WhileStmt || node.kind == NodeKind.ForStmt || node.kind == NodeKind.ForOfStmt || node.kind == NodeKind.ForInStmt) {
		cb = true;
		cc = true;
		inLoop = true;
	} else if (node.kind == NodeKind.DoWhileStmt) {
		cb = true;
		inLoop = true;
		if (!(node.data as DoWhileStmtData).dwSwitchWrapper) cc = true;
	} else if (node.kind == NodeKind.SwitchStmt) {
		cb = true;
	}
	return anyChild(node, (child: Node): boolean => hasEscapingJump(child, sc, cb, cc, inLoop, underFinally));
}

function needsSplit(stmt: Node, sc: StateCollector): boolean {
	return containsYield(stmt) || hasEscapingJump(stmt, sc, false, false, false, false);
}

export function allocState(sc: StateCollector): number {
	const idx = sc.items.length;
	const st: GenState = { index: idx, isYield: false, nextState: -1, stmts: [], yieldVarSym: null, yieldVarType: null, excLanding: -1 };
	sc.items.push(st);
	return idx;
}

// ===== Yield Detection =====

export function containsYield(node: Node | null): boolean {
	return anyDescendant(node, (n: Node): Visit => {
		if (n.kind == NodeKind.YieldExpr) return Visit.Hit;
		return isScopeBoundary(n) ? Visit.Skip : Visit.Descend;
	});
}

function isDirectYield(expr: Node): boolean {
	return expr.kind == NodeKind.YieldExpr && !containsYield((expr.data as YieldExprData).yieldArg);
}

function assignedYield(stmt: Node): Node | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr || (e.data as BinaryExprData).operator != "=") return null;
	return isDirectYield((e.data as BinaryExprData).right) ? e : null;
}

const assignedYieldTemps: HashSet<Symbol> = new HashSet<Symbol>();

export function isAssignedYieldTemp(sym: Symbol): boolean {
	return assignedYieldTemps.has(sym);
}

function spillAssignedYieldsIn(stmts: Node[], ctx: TransformContext): Node[] {
	const out: Node[] = [];
	for (const stmt of stmts) {
		const assign = assignedYield(stmt);
		if (assign == null) {
			spillAssignedYields(stmt, ctx);
			out.push(stmt);
			continue;
		}
		const ad = assign.data as BinaryExprData;
		const t = ad.left.nodeType != null ? ad.left.nodeType : ad.right.nodeType;
		const tmp = newLoweredSym(ctx, SymbolKind.Variable, `$yv${ctx.tempCounter}`, t, false);
		ctx.tempCounter += 1;
		assignedYieldTemps.add(tmp);
		const decl = makeVarDecl(tmp.name, ad.right, DeclKind.Const, stmt.location);
		decl.resolvedSym = tmp;
		decl.nodeType = t;
		out.push(decl);
		ad.right = makeTypedIdentResolved(tmp, t, stmt.location);
		out.push(stmt);
	}
	return out;
}

export function spillAssignedYields(node: Node | null, ctx: TransformContext): void {
	if (node == null || isScopeBoundary(node)) return;
	if (node.kind == NodeKind.BlockStmt) {
		const bd = node.data as BlockStmtData;
		bd.statements = spillAssignedYieldsIn(bd.statements, ctx);
	} else if (node.kind == NodeKind.SwitchCase) {
		const cd = node.data as SwitchCaseData;
		cd.caseStmts = spillAssignedYieldsIn(cd.caseStmts, ctx);
	} else {
		forEachChild(node, (child: Node): void => { spillAssignedYields(child, ctx); });
	}
}

function closureEnvParam(node: Node): Symbol | null {
	if (node.kind != NodeKind.TypeAssertion) return null;
	const inner = (node.data as TypeAssertionData).asExpr;
	const sym = inner.kind == NodeKind.Identifier ? inner.resolvedSym : null;
	if (sym == null || sym.symbolKind != SymbolKind.Parameter) return null;
	const env = node.nodeType != null && node.nodeType.kind == TypeKind.Ptr ? node.nodeType.typeReturn : null;
	return env != null && env.sym != null && hasFlag(env.sym, SymbolFlag.ClosureEnv) ? sym : null;
}

function findClosureEnv(node: Node | null, found: Node[]): void {
	if (node == null || isScopeBoundary(node)) return;
	if (closureEnvParam(node) != null) {
		if (found.length == 0) found.push(node);
		return;
	}
	forEachChild(node, (child: Node): void => { findClosureEnv(child, found); });
}

function retargetIdent(node: Node | null, from: Symbol, to: Symbol, t: Type): void {
	if (node == null || isScopeBoundary(node)) return;
	if (node.kind == NodeKind.Identifier && node.resolvedSym == from) {
		node.resolvedSym = to;
		(node.data as IdentifierData).name = to.name;
		node.nodeType = t;
		return;
	}
	forEachChild(node, (child: Node): void => { retargetIdent(child, from, to, t); });
}

export function refuseUnliftedClosure(body: Node, ctx: TransformContext): void {
	forEachChild(body, (child: Node): void => {
		anyDescendant(child, (n: Node): Visit => {
			if (n.kind != NodeKind.ArrowFunction && n.kind != NodeKind.FunctionExpr && n.kind != NodeKind.FunctionDecl) return Visit.Descend;
			reportTransformError(ctx, "internal: a routine reached the state split before lambda lifting lifted it", n.location);
			return Visit.Hit;
		});
	});
}

export function holdClosureEnv(body: Node, ctx: TransformContext): void {
	const decl = heldClosureEnvDecl(body, ctx);
	if (decl == null) return;
	const bd = body.data as BlockStmtData;
	bd.statements = [decl!, ...bd.statements];
}

function heldClosureEnvDecl(body: Node, ctx: TransformContext): Node | null {
	const found: Node[] = [];
	findClosureEnv(body, found);
	if (found.length == 0 || body.kind != NodeKind.BlockStmt) return null;
	const param = closureEnvParam(found[0])!;
	const held = createRef(found[0].nodeType!.typeReturn!);
	const local = newLoweredSym(ctx, SymbolKind.Variable, `$heldEnv${ctx.tempCounter}`, held, false);
	ctx.tempCounter += 1;
	retargetIdent(body, param, local, held);
	const init = makeTypedIdentResolved(param, param.symbolType, body.location);
	const decl = makeVarDecl(local.name, init, DeclKind.Const, body.location);
	decl.resolvedSym = local;
	decl.nodeType = held;
	return decl;
}

// Emit yield: transition to next state + return IteratorResult.
function emitYield(sc: StateCollector, currentState: number, nextSt: number, yieldArg: Node, loc: SourceLocation, resultType: Type | null): void {
	sc.items[currentState].stmts.push(makeStateAssign(nextSt, loc, sc.stateSym));
	sc.items[currentState].stmts.push(makeReturn(makeIterResult(yieldArg, false, loc, resultType), loc));
	sc.items[currentState].isYield = true;
	sc.items[currentState].nextState = nextSt;
}

// ===== State Splitting =====
// Split a linear sequence of statements at yield points.

function emitInline(stmts: Node[], sc: StateCollector, from: number, loc: SourceLocation, resultType: Type | null): number {
	let split = false;
	for (const s of stmts) {
		if (isStateJump(s, sc) || needsSplit(s, sc)) split = true;
	}
	if (!split) {
		for (const s of stmts) sc.items[from].stmts.push(rewriteJumps(s, sc, false, false, loc));
		return from;
	}
	const next = allocState(sc);
	splitStmts(stmts, sc, from, next, loc, resultType);
	return next;
}

function splitJump(stmt: Node, sc: StateCollector, currentState: number, loc: SourceLocation, resultType: Type | null): void {
	const frameIdx = stmt.kind == NodeKind.ReturnStmt ? -1 : jumpFrame(sc, stmt, false, false);
	const loops = sc.loopStack;
	const fins = sc.finallyStack;
	const landings = sc.landings;
	let cur = currentState;
	const kept = stmt.kind == NodeKind.ReturnStmt && crossesFinally(sc, frameIdx) ? keepReturnedValue(stmt, sc, cur, loc) : null;
	const exits = jumpExit(stmt, sc, frameIdx, loc, kept);
	for (let f = fins.length - 1; f >= 0; f -= 1) {
		if (fins[f].loopDepth > frameIdx) {
			sc.loopStack = loopPrefix(loops, fins[f].loopDepth);
			sc.finallyStack = finallyPrefix(fins, f);
			sc.landings = landingPrefix(landings, fins[f].landingDepth);
			const finSt = allocState(sc);
			sc.items[cur].stmts.push(makeStateAssign(finSt, loc, sc.stateSym));
			cur = emitInline(cloneStmts(fins[f].stmts), sc, finSt, loc, resultType);
			const outside = fins[f].landingDepth > 0 ? landings[fins[f].landingDepth - 1] : RAISES_OUT;
			for (let s = finSt; s < sc.items.length; s += 1) {
				if (sc.items[s].excLanding == -1) sc.items[s].excLanding = outside;
			}
		}
	}
	sc.loopStack = loops;
	sc.finallyStack = fins;
	sc.landings = landings;
	for (const s of exits) sc.items[cur].stmts.push(s);
}

// The value a `return v` gives the finished result: only a result that finishes with a value carries it.
function returnedValue(stmt: Node, sc: StateCollector): Node | null {
	return sc.genResultType != null && isStepUnion(sc.genResultType) ? (stmt.data as ReturnStmtData).argument : null;
}

// A `return v` that runs a finally first evaluates v before it, as TS does, into a frame slot the finished
// result reads after the finally ran.
function keepReturnedValue(stmt: Node, sc: StateCollector, state: number, loc: SourceLocation): Node | null {
	const value = returnedValue(stmt, sc);
	if (value == null || value.nodeType == null) return null;
	if (sc.returnedSym == null) {
		const held = sc.genResultType != null ? stepValueType(sc.genResultType, true) : null;
		if (held == null) throw new Error("internal: a generator's return value reached the state split without a type that finishes with one");
		sc.returnedSym = newLoweredSym(sc.ctx!, SymbolKind.Variable, "$returned", held, true);
	}
	const slot = sc.returnedSym!;
	sc.items[state].stmts.push(makeExprStmt(makeAssign(makeTypedIdentResolved(slot, slot.symbolType, loc), value, loc), loc));
	return makeTypedIdentResolved(slot, slot.symbolType, loc);
}

const CLOSE_OP: int32 = 2;

function isYieldStmt(stmt: Node): boolean {
	if (stmt.kind == NodeKind.ExprStmt) return isDirectYield((stmt.data as ExprStmtData).expr);
	if (stmt.kind != NodeKind.VariableDecl) return false;
	const init = (stmt.data as VariableDeclData).initializer;
	return init != null && isDirectYield(init);
}

function isCloseCheck(stmt: Node, opSym: Symbol): boolean {
	if (stmt.kind != NodeKind.IfStmt) return false;
	const cond = (stmt.data as IfStmtData).condition;
	return cond.kind == NodeKind.BinaryExpr && (cond.data as BinaryExprData).left.resolvedSym == opSym;
}

function makeCloseCheck(opSym: Symbol, loc: SourceLocation): Node {
	return makeCloseCheckThen(opSym, [], loc);
}

function makeCloseCheckThen(opSym: Symbol, before: Node[], loc: SourceLocation): Node {
	const closing = makeBinary(makeTypedIdentResolved(opSym, int32Type(), loc), "===", makeNumber(CLOSE_OP, loc), loc);
	const consume = makeExprStmt(makeAssign(makeTypedIdentResolved(opSym, int32Type(), loc), makeNumber(0, loc), loc), loc);
	return makeIf(closing, makeBlock([consume, ...before, makeReturn(null, loc)], loc), null, loc);
}

function helperSource(node: Node, fnType: Type | null): Symbol | null {
	const sym = node.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.IteratorHelper)) return null;
	const params = node.paramSyms;
	const source = params != null && params.length > 0 ? params[0] : null;
	if (source == null || source.symbolType == null || !isSteppedIterator(peelTransparentInstance(source.symbolType))) {
		throw new Error(`internal: iterator helper '${sym.name}' has no iterator as its first parameter`);
	}
	if (fnType == null || fnType.typeReturn == null || !isIterator(fnType.typeReturn)) {
		throw new Error(`internal: iterator helper '${sym.name}' does not return an iterator`);
	}
	return source;
}

const RUNNING_MESSAGE = "Generator is already running";

function makeRunningCheck(runSym: Symbol, loc: SourceLocation): Node {
	const raise = createNode(NodeKind.ThrowStmt, { throwArg: makeString(RUNNING_MESSAGE, loc) }, syntheticToken(loc));
	return makeIf(makeTypedIdentResolved(runSym, booleanType(), loc), makeBlock([raise], loc), null, loc);
}

function makeRunningAssign(runSym: Symbol, value: boolean, loc: SourceLocation): Node {
	return makeExprStmt(makeAssign(makeTypedIdentResolved(runSym, booleanType(), loc), makeBool(value, loc), loc), loc);
}

function withCloseChecks(stmts: Node[], opSym: Symbol, loc: SourceLocation): Node[] {
	const out: Node[] = [];
	for (let i = 0; i < stmts.length; i += 1) {
		out.push(stmts[i]);
		const checked = i + 1 < stmts.length && isCloseCheck(stmts[i + 1], opSym);
		if (isYieldStmt(stmts[i]) && !checked) out.push(makeCloseCheck(opSym, loc));
	}
	return out;
}

export function splitStmts(given: Node[], sc: StateCollector, startState: number, exitState: number, loc: SourceLocation, resultType: Type | null): void {
	const stmts = sc.closeOpSym != null ? withCloseChecks(given, sc.closeOpSym, loc) : given;
	let currentState = startState;
	let i = 0;
	while (i < stmts.length) {
		const stmt = stmts[i];
		if (isStateJump(stmt, sc)) {
			splitJump(stmt, sc, currentState, loc, resultType);
			return;
		} else if (!needsSplit(stmt, sc)) {
			sc.items[currentState].stmts.push(rewriteJumps(stmt, sc, false, false, loc));
			i += 1;
		} else if (stmt.kind == NodeKind.ExprStmt) {
			const ed = stmt.data as ExprStmtData;
			if (isDirectYield(ed.expr)) {
				// yield expr; → emit return { value: expr, done: false }, transition
				const yd = ed.expr.data as YieldExprData;
				const nextSt = allocState(sc);
				emitYield(sc, currentState, nextSt, yd.yieldArg, loc, resultType);
				currentState = nextSt;
				i += 1;
			} else {
				reportUnsplit(stmt, YIELD_IN_EXPR);
				sc.items[currentState].stmts.push(stmt);
				i += 1;
			}
		} else if (stmt.kind == NodeKind.VariableDecl) {
			const vd = stmt.data as VariableDeclData;
			if (vd.initializer != null && isDirectYield(vd.initializer)) {
				// const x = yield expr; → yield, then assign on resume
				const yd = vd.initializer.data as YieldExprData;
				const nextSt = allocState(sc);
				emitYield(sc, currentState, nextSt, yd.yieldArg, loc, resultType);
				if (stmt.resolvedSym == null) reportUnsplit(stmt, `internal: the binding '${vd.declName}' of a yield or await reached the state machine without its symbol`);
				sc.items[currentState].yieldVarSym = stmt.resolvedSym;
				sc.items[currentState].yieldVarType = stmt.nodeType;
				if (sc.sentSym != null) {
					vd.initializer = makeTypedIdentResolved(sc.sentSym, sc.sentSym.symbolType, loc);
					sc.items[nextSt].stmts.push(stmt);
				} else if (sc.absentYield == true) {
					vd.initializer = makeNull(loc);
					sc.items[nextSt].stmts.push(stmt);
				}
				// On resume: convert decl to assignment (var is lifted)
				currentState = nextSt;
				i += 1;
			} else {
				reportUnsplit(stmt, YIELD_IN_EXPR);
				sc.items[currentState].stmts.push(stmt);
				i += 1;
			}
		} else if (stmt.kind == NodeKind.WhileStmt) {
			// Flush current state to a new condition state so pre-loop stmts
			// don't re-execute on back-edge. Same pattern as reference closureiters.
			const condState = allocState(sc);
			sc.items[currentState].stmts.push(makeStateAssign(condState, loc, sc.stateSym));
			const afterSt = (i + 1 < stmts.length) ? allocState(sc) : exitState;
			splitWhile(stmt, sc, condState, afterSt, loc, resultType);
			currentState = afterSt;
			i += 1;
		} else if (stmt.kind == NodeKind.DoWhileStmt) {
			const afterSt = (i + 1 < stmts.length) ? allocState(sc) : exitState;
			splitDoWhile(stmt, sc, currentState, afterSt, loc, resultType);
			currentState = afterSt;
			i += 1;
		} else if (stmt.kind == NodeKind.IfStmt) {
			const afterSt = (i + 1 < stmts.length) ? allocState(sc) : exitState;
			splitIf(stmt, sc, currentState, afterSt, loc, resultType);
			currentState = afterSt;
			i += 1;
		} else if (stmt.kind == NodeKind.SwitchStmt) {
			const afterSt = (i + 1 < stmts.length) ? allocState(sc) : exitState;
			splitSwitch(stmt, sc, currentState, afterSt, loc, resultType);
			currentState = afterSt;
			i += 1;
		} else if (stmt.kind == NodeKind.BlockStmt) {
			// Unwrap block: forOfLower wraps lowered while loops in BlockStmt.
			const bd = stmt.data as BlockStmtData;
			const merged: Node[] = [];
			for (const bs of bd.statements) { merged.push(bs); }
			let ri = i + 1;
			while (ri < stmts.length) { merged.push(stmts[ri]); ri = ri + 1; }
			splitStmts(merged, sc, currentState, exitState, loc, resultType);
			return;
		} else if (stmt.kind == NodeKind.TryCatchStmt) {
			const td = stmt.data as TryCatchStmtData;
			const hasFinally = td.finallyBody != null && !isEmptyBlock(td.finallyBody);
			if (hasFinally) {
				const afterSt = (i + 1 < stmts.length) ? allocState(sc) : exitState;
				splitTryFinally(stmt, sc, currentState, afterSt, loc, resultType);
				currentState = afterSt;
				i += 1;
			} else if (!td.hasCatchClause) {
				const merged: Node[] = extractBodyStmts(td.tryBody);
				for (let ri = i + 1; ri < stmts.length; ri += 1) merged.push(stmts[ri]);
				splitStmts(merged, sc, currentState, exitState, loc, resultType);
				return;
			} else {
				const afterSt = (i + 1 < stmts.length) ? allocState(sc) : exitState;
				splitTryCatch(stmt, sc, currentState, afterSt, loc, resultType);
				currentState = afterSt;
				i += 1;
			}
		} else {
			reportUnsplit(stmt, `internal: a ${stmt.kind.toString()} statement that contains a yield or await cannot be split into states`);
			sc.items[currentState].stmts.push(stmt);
			i += 1;
		}
	}
	// Final state transitions to exit
	if (currentState != exitState) {
		sc.items[currentState].stmts.push(makeStateAssign(exitState, loc, sc.stateSym));
	}
}

// Split while loop containing yield into states:
// condState: if (cond) { $state = bodyStart } else { $state = exitState }
// bodyStates: ... (recursive split, last transitions back to condState)
function splitWhile(node: Node, sc: StateCollector, currentState: number, exitState: number, loc: SourceLocation, resultType: Type | null): void {
	const wd = node.data as WhileStmtData;
	if (containsYield(wd.whileCondition)) reportUnsplit(node, YIELD_IN_EXPR);

	// Condition state = currentState (reuse, already allocated)
	const condState = currentState;

	// Allocate body start (exit comes from caller — same pattern as splitIf)
	const bodyStart = allocState(sc);

	// Condition: if (cond) { $state = bodyStart } else { $state = exitState }
	sc.items[condState].stmts.push(
		makeIf(
			wd.whileCondition,
			makeBlock([makeStateAssign(bodyStart, loc, sc.stateSym)], loc),
			makeBlock([makeStateAssign(exitState, loc, sc.stateSym)], loc),
			loc,
		),
	);

	const bodyStmts = extractBodyStmts(wd.whileBody);
	sc.loopStack.push({ breakState: exitState, continueState: condState, label: wd.whileLabel, isLoop: true });
	splitStmts(bodyStmts, sc, bodyStart, condState, loc, resultType);
	sc.loopStack.pop();
}

function splitDoWhile(node: Node, sc: StateCollector, currentState: number, exitState: number, loc: SourceLocation, resultType: Type | null): void {
	const dd = node.data as DoWhileStmtData;
	if (containsYield(dd.doCondition)) reportUnsplit(node, YIELD_IN_EXPR);
	const bodyStart = allocState(sc);
	const condState = allocState(sc);
	sc.items[currentState].stmts.push(makeStateAssign(bodyStart, loc, sc.stateSym));
	sc.loopStack.push({ breakState: exitState, continueState: condState, label: dd.dwLabel, isLoop: !dd.dwSwitchWrapper });
	const bodyStmts = extractBodyStmts(dd.doBody);
	splitStmts(bodyStmts, sc, bodyStart, condState, loc, resultType);
	sc.loopStack.pop();
	sc.items[condState].stmts.push(
		makeIf(
			dd.doCondition,
			makeBlock([makeStateAssign(bodyStart, loc, sc.stateSym)], loc),
			makeBlock([makeStateAssign(exitState, loc, sc.stateSym)], loc),
			loc,
		),
	);
}

function splitSwitch(node: Node, sc: StateCollector, currentState: number, exitState: number, loc: SourceLocation, resultType: Type | null): void {
	const sd = node.data as SwitchStmtData;
	if (containsYield(sd.switchDisc)) reportUnsplit(node, YIELD_IN_EXPR);
	const starts: number[] = [];
	for (const c of sd.switchCases) starts.push(allocState(sc));
	const dispatch: Node[] = [];
	let hasDefault = false;
	for (let k = 0; k < sd.switchCases.length; k += 1) {
		const cd = sd.switchCases[k].data as SwitchCaseData;
		if (cd.isDefault) hasDefault = true;
		dispatch.push(makeSwitchCase(cd.caseTests, [makeStateAssign(starts[k], loc, sc.stateSym)], cd.isDefault, loc));
	}
	if (!hasDefault) dispatch.push(makeSwitchCase([], [makeStateAssign(exitState, loc, sc.stateSym)], true, loc));
	sc.items[currentState].stmts.push(makeSwitch(sd.switchDisc, dispatch, loc));
	sc.loopStack.push({ breakState: exitState, continueState: -1, label: "", isLoop: false });
	for (let k = 0; k < sd.switchCases.length; k += 1) {
		const cd = sd.switchCases[k].data as SwitchCaseData;
		splitStmts(cd.caseStmts, sc, starts[k], exitState, loc, resultType);
	}
	sc.loopStack.pop();
}

// Split try/catch (no finally) containing a yield into states.
// Reference closureiters model: the try body's states form the exceptionTable
// entries (they land on the catch state); the catch body is its own state
// sequence; both rejoin at afterSt. The runtime routing (exceptionTable lookup
// on raise) is emitted by buildExcRouting as the wrapping catch.
function splitTryCatch(node: Node, sc: StateCollector, currentState: number, afterSt: number, loc: SourceLocation, resultType: Type | null): void {
	const td = node.data as TryCatchStmtData;
	const catchSt = allocState(sc);
	const tryStart = allocState(sc);
	// tryExit sits inside the excLanding range below so a trailing await's resume
	// (the re-raising read) routes to the catch, not the shared post-try state.
	const tryExit = allocState(sc);
	sc.items[currentState].stmts.push(makeStateAssign(tryStart, loc, sc.stateSym));

	sc.landings.push(catchSt);
	splitStmts(extractBodyStmts(td.tryBody), sc, tryStart, tryExit, loc, resultType);
	sc.landings.pop();
	// exceptionTable: every state produced for the try body lands on the catch.
	// Guard `excLanding == -1` so a nested inner try keeps its own (already-set) catch.
	for (let s = tryStart; s < sc.items.length; s += 1) {
		if (sc.items[s].excLanding == -1) sc.items[s].excLanding = catchSt;
	}
	sc.items[tryExit].stmts.push(makeStateAssign(afterSt, loc, sc.stateSym));

	bindCatchToCurExc(node, sc);
	splitStmts(extractBodyStmts(td.catchBody), sc, catchSt, afterSt, loc, resultType);
}

// Rewrite the catch variable to read the env-carried current exception
// ($curExc, reference :curExc) directly. buildExcRouting stores $excCaught into
// $curExc on the raise path, which survives the await→raise→catch state
// boundary that the runtime global msCurrException does not. Reading the env
// field (not a per-state local) keeps the value in scope across every split
// state and lets the env's DRC hooks own its lifetime — a local would be
// cleaned up per-state and dangle on the try-body unwind paths.
// $curExc carries the caught exception; its type must be the exception type
// (DRC-owned) even when the handler never reads the catch var — otherwise the
// env field falls back to void* and the exception leaks (no destructor hook).
// Shared by the catch-only and catch+finally splits: the reference binds an
// except branch the same way whether or not a finally follows it.
function bindCatchToCurExc(node: Node, sc: StateCollector): void {
	if (node.resolvedSym != null) {
		renameIdentInSubtree((node.data as TryCatchStmtData).catchBody, node.resolvedSym, "$curExc", node.nodeType, sc.curExcSym);
	}
}

// finallyPath helpers: the normal exit routes through a dedicated landing-free
// finally state (an exception raised BY the finally body propagates directly
// instead of re-entering a landing that would run the finally a second time);
// the exception path runs the finally then re-raises $curExc from its own
// state, so the routing lands it on an enclosing try's landing or, with none,
// out of the machine (reference closureiters end-finally raise branch). Returns the
// finally state index so later excLanding mark-loops can skip it.
function appendNormalFinally(sc: StateCollector, exitStateIdx: number, frame: FinallyFrame, afterSt: number, loc: SourceLocation, resultType: Type | null): number {
	const finNormal = allocState(sc);
	sc.items[exitStateIdx].stmts.push(makeStateAssign(finNormal, loc, sc.stateSym));
	const end = emitInline(cloneStmts(frame.stmts), sc, finNormal, loc, resultType);
	sc.items[end].stmts.push(makeStateAssign(afterSt, loc, sc.stateSym));
	return finNormal;
}

function appendReraiseFinally(sc: StateCollector, finReraiseIdx: number, frame: FinallyFrame, loc: SourceLocation, resultType: Type | null): void {
	const end = emitInline(cloneStmts(frame.stmts), sc, finReraiseIdx, loc, resultType);
	const curExcRef = makeTypedIdentResolved(sc.curExcSym, null, loc);
	if (sc.excType != null) curExcRef.nodeType = sc.excType;
	sc.items[end].stmts.push(createNode(NodeKind.ThrowStmt, { throwArg: curExcRef }, syntheticToken(loc)));
}

// Split a try that has a finally and contains a yield (in any of its bodies),
// with or without a catch. finallyPath port (reference closureiters): the
// reference routes finally exits through a runtime :finallyPath env array;
// here each exit runs its own copy of the finally body (split into states when
// the finally yields), which is equivalent because the exits are mutually
// exclusive (the reference itself inlines single-entry states). Exits covered:
//   normal try completion   → finNormal  [fin..., goto afterSt]
//   normal catch completion → finNormal2 [fin..., goto afterSt]  (catch case)
//   raise in try body       → catchSt (catch case) / finReraise
//   raise in catch body     → finReraise [fin..., rethrow $curExc]
//   break/continue/return crossing the try → splitStmts via sc.finallyStack
// tryExit/catchExit keep an excLanding on purpose: a
// trailing await's resume read (the re-raising read) executes at their entry.
// Known divergence from the reference's runtime routing: a finally body that
// itself raises can run twice on the resume-read boundary path (the reference
// runs it once) — a corner documented at corpus 420.
function splitTryFinally(node: Node, sc: StateCollector, currentState: number, afterSt: number, loc: SourceLocation, resultType: Type | null): void {
	const td = node.data as TryCatchStmtData;
	const tryStart = allocState(sc);
	const tryExit = allocState(sc);
	sc.items[currentState].stmts.push(makeStateAssign(tryStart, loc, sc.stateSym));
	const frame: FinallyFrame = { stmts: extractBodyStmts(td.finallyBody), loopDepth: sc.loopStack.length, landingDepth: sc.landings.length };
	sc.finallyStack.push(frame);

	if (!td.hasCatchClause) {
		const finReraise = allocState(sc);
		sc.landings.push(finReraise);
		splitStmts(extractBodyStmts(td.tryBody), sc, tryStart, tryExit, loc, resultType);
		sc.landings.pop();
		for (let s = tryStart; s < sc.items.length; s += 1) {
			if (s != finReraise && sc.items[s].excLanding == -1) sc.items[s].excLanding = finReraise;
		}
		sc.finallyStack.pop();
		appendReraiseFinally(sc, finReraise, frame, loc, resultType);
		appendNormalFinally(sc, tryExit, frame, afterSt, loc, resultType);
	} else {
		// tryStart/tryExit are pre-allocated above, so catchSt's index sits
		// INSIDE the try-body mark range — the `s !== catchSt` guard keeps the
		// catch from landing on itself (splitTryCatch avoids this by allocating
		// catchSt first; here the two mark loops below cover both orders).
		const catchSt = allocState(sc);
		sc.landings.push(catchSt);
		splitStmts(extractBodyStmts(td.tryBody), sc, tryStart, tryExit, loc, resultType);
		sc.landings.pop();
		for (let s = tryStart; s < sc.items.length; s += 1) {
			if (s != catchSt && sc.items[s].excLanding == -1) sc.items[s].excLanding = catchSt;
		}
		sc.finallyStack.pop();
		const finNormalStart = sc.items.length;
		appendNormalFinally(sc, tryExit, frame, afterSt, loc, resultType);
		const finNormalEnd = sc.items.length;
		sc.finallyStack.push(frame);
		const catchExit = allocState(sc);
		const finReraise = allocState(sc);
		bindCatchToCurExc(node, sc);
		sc.landings.push(finReraise);
		splitStmts(extractBodyStmts(td.catchBody), sc, catchSt, catchExit, loc, resultType);
		sc.landings.pop();
		// The normal-exit finally states stay landing-free (single finally run);
		// everything else in the catch range — catchSt itself, catchExit's entry
		// read included — runs the finally then re-raises.
		for (let s = catchSt; s < sc.items.length; s += 1) {
			const inFinNormal = s >= finNormalStart && s < finNormalEnd;
			if (s != finReraise && !inFinNormal && sc.items[s].excLanding == -1) sc.items[s].excLanding = finReraise;
		}
		sc.finallyStack.pop();
		appendReraiseFinally(sc, finReraise, frame, loc, resultType);
		appendNormalFinally(sc, catchExit, frame, afterSt, loc, resultType);
	}
}

// Rewrite every Identifier named `oldName` in `node`'s subtree to `newName`,
// stamping `typ` so member access (e.g. `$curExc.message`) resolves post-check.
function renameIdentInSubtree(node: Node, oldSym: Symbol, newName: string, typ: Type | null, newSym: Symbol): void {
	if (node == null) return;
	if (node.kind == NodeKind.Identifier) {
		if (node.resolvedSym == oldSym) {
			(node.data as IdentifierData).name = newName;
			if (typ != null) node.nodeType = typ;
			node.resolvedSym = newSym;
		}
		return;
	}
	forEachChild(node, (child: Node): void => { renameIdentInSubtree(child, oldSym, newName, typ, newSym); });
}

// Wrapping-catch body: capture the exception into $exc, then map the raising
// state to its landing (reference exceptionTable[:state]) as an if-chain; a state
// with no landing propagates out (go terminal + re-raise).
export function buildExcRouting(sc: StateCollector, caughtSym: Symbol, loc: SourceLocation): Node {
	const stmts: Node[] = [];
	// Carry the caught exception across the state boundary (reference :curExc) so
	// the catch state can bind its variable from $curExc after control resumes.
	// MOVE (reference nkFastAsgn — no incref): $curExc becomes the exception's sole
	// owner and the env's DRC hooks free it once. A copy here over-owns (the sole
	// currException ref is dropped by the clear without decref) → leak on every catch.
	stmts.push(makeExprStmt(makeAssign(makeTypedIdentResolved(sc.curExcSym, null, loc), makeMoveExpr(makeTypedIdentResolved(caughtSym, null, loc), loc), loc), loc));
	// Terminal re-raises $curExc — the slot the store above just filled — never
	// $excCaught, which the store's move already nulled (reference closureiters
	// wrapIntoTryExcept re-raises :curExc). Typed so the raise-arg sink fires.
	const curExcRef = makeTypedIdentResolved(sc.curExcSym, null, loc);
	if (sc.excType != null) curExcRef.nodeType = sc.excType;
	const rethrow = createNode(NodeKind.ThrowStmt, { throwArg: curExcRef }, syntheticToken(loc));
	let chain: Node = makeBlock([makeStateAssign(-1, loc, sc.stateSym), rethrow], loc);
	for (let i = sc.items.length - 1; i >= 0; i -= 1) {
		if (sc.items[i].excLanding >= 0) {
			const cond = makeBinary(makeTypedIdentResolved(sc.stateSym, null, loc), "===", makeNumber(i, loc), loc);
			const then = makeBlock([makeStateAssign(sc.items[i].excLanding, loc, sc.stateSym)], loc);
			chain = makeIf(cond, then, chain, loc);
		}
	}
	stmts.push(chain);
	return makeBlock(stmts, loc);
}

export function hasExcLanding(sc: StateCollector): boolean {
	for (const st of sc.items) { if (st.excLanding >= 0) return true; }
	return false;
}

export function wrapExcRouting(dispatch: Node, sc: StateCollector, ctx: TransformContext, loc: SourceLocation): Node {
	if (!hasExcLanding(sc)) return dispatch;
	const caughtSym = makeCatchSym(ctx, "$excCaught");
	const excType = sc.excType;
	if (excType != null) caughtSym.symbolType = excType;
	const routing = makeTryCatch(dispatch, caughtSym, buildExcRouting(sc, caughtSym, loc), null as unknown as Node, loc);
	routing.nodeType = sc.excType;
	return routing;
}

export function makeCurExcDecl(sc: StateCollector, loc: SourceLocation): Node {
	const curExcDecl = makeVarDecl("$curExc", makeNull(loc), DeclKind.Let, loc);
	curExcDecl.resolvedSym = sc.curExcSym;
	if (sc.excType == null) throw new Error("internal: a resumable try carries its exception with no std Error type in scope");
	curExcDecl.nodeType = sc.excType;
	return curExcDecl;
}

export function stdErrorType(ctx: TransformContext): Type | null {
	const errSym = ctx.checkerCtx != null ? stdSymbol(ctx.checkerCtx, "Error") : null;
	return errSym != null ? errSym.symbolType : null;
}

// Split if-else containing yield:
// currentState: if (cond) { $state = thenStart } else { $state = elseStart }
// thenStates: ... → joinState
// elseStates: ... → joinState
function splitIf(node: Node, sc: StateCollector, currentState: number, joinState: number, loc: SourceLocation, resultType: Type | null): void {
	const id = node.data as IfStmtData;
	if (containsYield(id.condition)) reportUnsplit(node, YIELD_IN_EXPR);

	const thenStart = allocState(sc);
	const hasElse = id.alternate != null && (id.alternate.kind != NodeKind.NullLiteral && id.alternate.kind != NodeKind.BlockStmt || (id.alternate.kind == NodeKind.BlockStmt && (id.alternate.data as BlockStmtData).statements.length > 0));

	if (hasElse && needsSplit(id.alternate, sc)) {
		const elseStart = allocState(sc);
		sc.items[currentState].stmts.push(
			makeIf(
				id.condition,
				makeBlock([makeStateAssign(thenStart, loc, sc.stateSym)], loc),
				makeBlock([makeStateAssign(elseStart, loc, sc.stateSym)], loc),
				loc,
			),
		);
		const thenStmts = extractBodyStmts(id.consequent);
		splitStmts(thenStmts, sc, thenStart, joinState, loc, resultType);
		const elseStmts = extractBodyStmts(id.alternate);
		splitStmts(elseStmts, sc, elseStart, joinState, loc, resultType);
	} else {
		// Only then branch has yield (or no else). Since else has no await,
		// inline its body inside the if-else's else branch (executed
		// conditionally when cond=false), followed by transition to joinState.
		// Earlier this incorrectly pushed else body into joinState's stmts,
		// which leaked the else body into the parent context (e.g. an
		// enclosing while-condition state ran the else body unconditionally).
		const elseBlockStmts: Node[] = [];
		if (hasElse) {
			const elseStmts = extractBodyStmts(id.alternate);
			for (const s of elseStmts) elseBlockStmts.push(rewriteJumps(s, sc, false, false, loc));
		}
		elseBlockStmts.push(makeStateAssign(joinState, loc, sc.stateSym));

		sc.items[currentState].stmts.push(
			makeIf(
				id.condition,
				makeBlock([makeStateAssign(thenStart, loc, sc.stateSym)], loc),
				makeBlock(elseBlockStmts, loc),
				loc,
			),
		);
		const thenStmts = extractBodyStmts(id.consequent);
		splitStmts(thenStmts, sc, thenStart, joinState, loc, resultType);
	}
}

function touchLocals(n: Node | null, locals: SymSet, touched: SymSet, declared: Symbol[]): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) {
		if (symSetContains(locals, n.resolvedSym)) symSetAdd(touched, n.resolvedSym!);
		return;
	}
	if (n.kind == NodeKind.VariableDecl && symSetContains(locals, n.resolvedSym)) {
		symSetAdd(touched, n.resolvedSym!);
		declared.push(n.resolvedSym!);
	}
	forEachChild(n, (c: Node): void => { touchLocals(c, locals, touched, declared); });
}

export function localsSpanningStates(sc: StateCollector, locals: SymSet, resumeDeclaresYieldVar: boolean): SymSet {
	const touched: SymSet[] = [];
	const declared: Symbol[] = [];
	for (const st of sc.items) {
		const t = createSymSet();
		for (const s of st.stmts) touchLocals(s, locals, t, declared);
		touched.push(t);
	}
	for (const st of sc.items) {
		if (st.isYield && st.yieldVarSym != null && st.nextState >= 0 && st.nextState < touched.length) {
			symSetAdd(touched[st.nextState], st.yieldVarSym);
			if (resumeDeclaresYieldVar) declared.push(st.yieldVarSym);
		}
	}
	const lifted = createSymSet();
	for (const sym of locals.items) {
		let states = 0;
		for (const t of touched) {
			if (symSetContains(t, sym)) states += 1;
		}
		let decls = 0;
		for (const d of declared) {
			if (d == sym) decls += 1;
		}
		if (states != 1 || decls != 1) symSetAdd(lifted, sym);
	}
	return lifted;
}

// ===== Variable Declaration → Assignment =====
// Convert lifted variable declarations to assignments in state bodies.
// Variables are hoisted to function scope, so decls become assignments.

export function convertDeclsToAssigns(stmts: Node[], lifted: SymSet, loc: SourceLocation): void {
	for (let i = 0; i < stmts.length; i += 1) {
		const stmt = stmts[i];
		if (stmt.kind == NodeKind.VariableDecl && symSetContains(lifted, stmt.resolvedSym)) {
			// Convert: const/let x = init → x = init (assignment)
			const lhs = makeIdentResolved(stmt.resolvedSym!, loc);
			let init = (stmt.data as VariableDeclData).initializer;
			if (init == null) {
				const declared = stmt.nodeType != null ? stmt.nodeType : stmt.resolvedSym!.symbolType;
				init = makeDefaultValue(declared, loc);
				if (init.kind == NodeKind.NullLiteral) init.nodeType = stmt.nodeType;
			}
			stmts[i] = makeExprStmt(makeAssign(lhs, init, loc), loc);
		} else {
			convertNestedDeclsToAssigns(stmt, lifted, loc);
		}
	}
}

function convertNestedDeclsToAssigns(node: Node, lifted: SymSet, loc: SourceLocation): void {
	if (node == null || isScopeBoundary(node)) return;
	match (node.kind) {
		NodeKind.BlockStmt => {
			convertDeclsToAssigns((node.data as BlockStmtData).statements, lifted, loc);
		},
		NodeKind.SwitchCase => {
			convertDeclsToAssigns((node.data as SwitchCaseData).caseStmts, lifted, loc);
		},
		_ => {
			forEachChild(node, (c: Node): void => { convertNestedDeclsToAssigns(c, lifted, loc); });
		},
	}
}

type StateAssignVisitor = (lit: Node, beforeReturn: boolean) => void;

function stateAssignLit(stmt: Node, stateSym: Symbol): Node | null {
	if (stmt.kind != NodeKind.ExprStmt) return null;
	const e = (stmt.data as ExprStmtData).expr;
	if (e.kind != NodeKind.BinaryExpr) return null;
	const bd = e.data as BinaryExprData;
	if (bd.operator != "=" || bd.left.resolvedSym != stateSym) return null;
	if (bd.right.kind != NodeKind.NumberLiteral) return null;
	return bd.right;
}

function litState(lit: Node): number {
	return (lit.data as NumberLiteralData).value;
}

function setLitState(lit: Node, state: number): void {
	const d = lit.data as NumberLiteralData;
	d.value = state;
	d.intVal = state as int64;
}

function eachStateAssign(list: Node[], stateSym: Symbol, f: StateAssignVisitor): void {
	for (let i = 0; i < list.length; i += 1) {
		const lit = stateAssignLit(list[i], stateSym);
		if (lit != null) {
			f(lit, i + 1 < list.length && list[i + 1].kind == NodeKind.ReturnStmt);
		} else {
			eachNestedStateAssign(list[i], stateSym, f);
		}
	}
}

function eachNestedStateAssign(node: Node, stateSym: Symbol, f: StateAssignVisitor): void {
	if (node == null || isScopeBoundary(node)) return;
	match (node.kind) {
		NodeKind.BlockStmt => {
			eachStateAssign((node.data as BlockStmtData).statements, stateSym, f);
		},
		NodeKind.SwitchCase => {
			eachStateAssign((node.data as SwitchCaseData).caseStmts, stateSym, f);
		},
		_ => {
			if (stateAssignLit(node, stateSym) != null) {
				throw new Error("internal: a state assignment outside a statement list");
			}
			forEachChild(node, (c: Node): void => { eachNestedStateAssign(c, stateSym, f); });
		},
	}
}

function skipTarget(sc: StateCollector, state: number): number {
	let to = state;
	for (let steps = 0; steps < sc.items.length; steps += 1) {
		if (to <= 0) return to;
		const body = sc.items[to].stmts;
		const lit = body.length == 1 ? stateAssignLit(body[0], sc.stateSym) : null;
		if (lit == null) return to;
		to = litState(lit);
	}
	return state;
}

function remapStates(sc: StateCollector, map: (state: number) => number): void {
	for (const st of sc.items) {
		eachStateAssign(st.stmts, sc.stateSym, (lit: Node, beforeReturn: boolean): void => {
			if (litState(lit) >= 0) setLitState(lit, map(litState(lit)));
		});
		if (st.excLanding >= 0) st.excLanding = map(st.excLanding);
		if (st.nextState >= 0) st.nextState = map(st.nextState);
	}
}

function inlineStates(list: Node[], sc: StateCollector, inline: boolean[]): Node[] {
	const out: Node[] = [];
	for (const stmt of list) {
		const lit = stateAssignLit(stmt, sc.stateSym);
		if (lit != null && litState(lit) >= 0 && inline[litState(lit)]) {
			for (const s of inlineStates(sc.items[litState(lit)].stmts, sc, inline)) out.push(s);
		} else {
			if (lit == null) inlineNestedStates(stmt, sc, inline);
			out.push(stmt);
		}
	}
	return out;
}

function inlineNestedStates(node: Node, sc: StateCollector, inline: boolean[]): void {
	if (node == null || isScopeBoundary(node)) return;
	match (node.kind) {
		NodeKind.BlockStmt => {
			const bd = node.data as BlockStmtData;
			bd.statements = inlineStates(bd.statements, sc, inline);
		},
		NodeKind.SwitchCase => {
			const cd = node.data as SwitchCaseData;
			cd.caseStmts = inlineStates(cd.caseStmts, sc, inline);
		},
		_ => { forEachChild(node, (c: Node): void => { inlineNestedStates(c, sc, inline); }); },
	}
}

export function optimizeStates(sc: StateCollector): void {
	const n = sc.items.length;
	const skipped: boolean[] = [];
	for (let i = 0; i < n; i += 1) skipped.push(i != 0 && skipTarget(sc, i) != i);
	remapStates(sc, (state: number): number => skipTarget(sc, state));
	const pinned: boolean[] = [];
	const refs: int32[] = [];
	const host: number[] = [];
	for (let i = 0; i < n; i += 1) {
		pinned.push(i == 0);
		refs.push(0);
		host.push(-1);
	}
	for (const st of sc.items) {
		if (skipped[st.index]) continue;
		if (st.excLanding >= 0) pinned[st.excLanding] = true;
		if (st.nextState >= 0) pinned[st.nextState] = true;
		eachStateAssign(st.stmts, sc.stateSym, (lit: Node, beforeReturn: boolean): void => {
			const to = litState(lit);
			if (to < 0) return;
			if (beforeReturn) pinned[to] = true;
			refs[to] += 1;
			host[to] = st.index;
		});
	}
	const inline: boolean[] = [];
	for (let i = 0; i < n; i += 1) {
		const once = !pinned[i] && refs[i] == 1 && host[i] != i;
		inline.push(once && sc.items[host[i]].excLanding == sc.items[i].excLanding);
	}
	for (let i = 0; i < n; i += 1) {
		let h = host[i];
		for (let steps = 0; inline[i] && h >= 0 && steps < n; steps += 1) {
			if (h == i) inline[i] = false;
			h = inline[h] ? host[h] : -1;
		}
	}
	for (let i = 0; i < n; i += 1) {
		if (!inline[i]) sc.items[i].stmts = inlineStates(sc.items[i].stmts, sc, inline);
	}
	const live: boolean[] = [];
	for (let i = 0; i < n; i += 1) live.push(i == 0);
	for (const st of sc.items) {
		eachStateAssign(st.stmts, sc.stateSym, (lit: Node, beforeReturn: boolean): void => {
			if (litState(lit) >= 0) live[litState(lit)] = true;
		});
		if (st.excLanding >= 0) live[st.excLanding] = true;
	}
	const renumber: number[] = [];
	const kept: GenState[] = [];
	for (let i = 0; i < n; i += 1) {
		const keep = live[i] && !inline[i];
		renumber.push(keep ? kept.length : -1);
		if (keep) kept.push(sc.items[i]);
	}
	sc.items = kept;
	remapStates(sc, (state: number): number => {
		if (renumber[state] < 0) {
			throw new Error(`internal: state ${state} is still reached after it was removed`);
		}
		return renumber[state];
	});
	for (let i = 0; i < kept.length; i += 1) kept[i].index = i;
}

// ===== State Machine Builder =====

function buildStateDispatch(sc: StateCollector, loc: SourceLocation, resultType: Type | null): Node {
	const cases: Node[] = [];
	for (const st of sc.items) cases.push(makeSwitchCase([makeNumber(st.index, loc)], st.stmts, false, loc));
	cases.push(makeSwitchCase([], [makeReturn(makeDoneResult(loc, resultType), loc)], true, loc));
	return makeSwitch(makeTypedIdentResolved(sc.stateSym, int32Type(), loc), cases, loc);
}

// ===== Generator Function Transform =====

function makeResultFn(body: Node, fnType: Type | null, loc: SourceLocation, param: Symbol | null = null): Node {
	const fn = createNode(NodeKind.FunctionExpr, {
		funcExprParams: param != null ? [param.name] : [],
		funcExprParamTypes: param != null ? [""] : [],
		funcExprBody: body,
		funcExprFlags: "",
		funcExprReturnType: "",
		funcExprDefaults: [] as Node[],
	}, syntheticToken(loc));
	if (fnType != null) fn.nodeType = fnType;
	fn.paramSyms = param != null ? [param] : [];
	return fn;
}

function transformGeneratorFn(params: string[], paramTypes: string[], body: Node, flags: string, returnType: string, returnNodeType: Type | null, ctx: TransformContext, loc: SourceLocation, source: Symbol | null = null): Node {
	refuseUnliftedClosure(body, ctx);
	spillAssignedYields(body, ctx);
	const heldEnvDecl = heldClosureEnvDecl(body, ctx);
	// 1. Collect all locals and their types
	const locals = createSymSet();
	collectStateLocals(body, ctx, locals);
	const dtSyms: Symbol[] = [];
	const dtTypes: Type[] = [];
	collectDeclTypes(body, dtSyms, dtTypes);
	const lifetimeLifted = localsOutlivingSuspension(body, locals, ctx);

	// 2. Extract body statements
	const bodyStmts = extractBodyStmts(body);

	// Build IteratorResult<T> type for stamping yield/return literals
	const iterResultType = buildIterResultType(returnNodeType);
	const stateSym = newLoweredSym(ctx, SymbolKind.Variable, "$state", int32Type(), true);
	setFlag(stateSym, SymbolFlag.StateMachine);
	const curExcSym = newLoweredSym(ctx, SymbolKind.Variable, "$curExc", null as unknown as Type, true);

	const closable = returnNodeType != null && isGeneratorResult(returnNodeType);
	const sentType = sendingIteratorSent(returnNodeType);
	const sentSym = sentType != null ? newLoweredSym(ctx, SymbolKind.Variable, "$sent", sentType, true) : null;
	const resumeArgSym = sentType != null ? mintSym(ctx, SymbolKind.Parameter, "$next", sentType) : null;
	const opSym = newLoweredSym(ctx, SymbolKind.Variable, "$op", int32Type(), true);

	// 4. Split at yield points
	const sc: StateCollector = { items: [], loopStack: [], excType: stdErrorType(ctx), finallyStack: [], landings: [], stateSym, curExcSym, genReturns: true, genResultType: iterResultType, absentYield: sentType == null, ctx };
	if (closable) sc.closeOpSym = opSym;
	if (sentSym != null) sc.sentSym = sentSym;
	const entryState = allocState(sc);
	const initState = closable ? allocState(sc) : entryState;
	if (closable) {
		const atStart = source != null ? [makeStateAssign(-1, loc, stateSym), closeIterator(source, loc)] : [];
		sc.items[entryState].stmts.push(rewriteJumps(makeCloseCheckThen(opSym, atStart, loc), sc, false, false, loc));
		sc.items[entryState].stmts.push(makeStateAssign(initState, loc, stateSym));
	}
	const doneState = -1;  // terminal

	splitStmts(bodyStmts, sc, initState, doneState, loc, iterResultType);
	optimizeStates(sc);

	// 5. Convert the declarations of the locals that outlive a state to assignments
	const spanning = localsSpanningStates(sc, locals, false);
	for (const sym of lifetimeLifted.items) symSetAdd(spanning, sym);
	const lifted = spanning;
	for (const st of sc.items) {
		convertDeclsToAssigns(st.stmts, lifted, loc);
	}

	// 6. Build the state dispatch (a switch on $state)
	const dispatch = buildStateDispatch(sc, loc, iterResultType);

	// 6b. If any state has an exception landing (a try with a yield inside),
	// wrap the dispatch in a try/catch that routes a raised state to its
	// landing (reference closureiters exceptionTable + the wrapping except).
	const hasExc = hasExcLanding(sc);
	const dispatchBody = wrapExcRouting(dispatch, sc, ctx, loc);

	// 7. Wrap in while(true) { dispatch }
	const loop = makeWhile(makeBool(true, loc), dispatchBody, loc);

	// 8. Build the resume body
	const runSym = newLoweredSym(ctx, SymbolKind.Variable, "$running", booleanType(), true);
	const guarded = makeTryFinally(makeBlock([loop], loc), makeBlock([makeRunningAssign(runSym, false, loc)], loc), loc);
	const takeSent: Node[] = sentSym != null && resumeArgSym != null
		? [makeExprStmt(makeAssign(makeTypedIdentResolved(sentSym, sentType, loc), makeTypedIdentResolved(resumeArgSym, sentType, loc), loc), loc)]
		: [];
	const resumeBody = makeBlock([makeRunningCheck(runSym, loc), makeRunningAssign(runSym, true, loc), ...takeSent, guarded], loc);

	// 9. Create the FunctionExprs with proper return type (IteratorResult<T>)
	// Lambda lifting uses nodeType to determine the lifted function's return type.
	const nextFnType = generatorNextFnType(returnNodeType);
	const resumeFn = makeResultFn(resumeBody, nextFnType, loc, resumeArgSym);
	const resumeSym = newLoweredSym(ctx, SymbolKind.Variable, "$resume", nextFnType, false);
	setFlag(resumeSym, SymbolFlag.StateMachine);
	const resumeDecl = makeVarDecl(resumeSym.name, resumeFn, DeclKind.Const, loc);
	resumeDecl.resolvedSym = resumeSym;
	if (nextFnType != null) resumeDecl.nodeType = nextFnType;
	const setOp = makeExprStmt(makeAssign(makeTypedIdentResolved(opSym, int32Type(), loc), makeNumber(CLOSE_OP, loc), loc), loc);
	const resumeCall = makeCall(makeTypedIdentResolved(resumeSym, nextFnType, loc), sentType != null ? [sentDefault(sentType!, loc)] : [], loc);
	resumeCall.nodeType = iterResultType;
	const closeFnType = sentType != null && iterResultType != null ? createClosureType([], [], iterResultType) : nextFnType;
	const closeFn = makeResultFn(makeBlock([makeRunningCheck(runSym, loc), setOp, makeReturn(resumeCall, loc)], loc), closeFnType, loc);

	// 10. Build iterator object: { next, return } over the one resume routine
	// Set nodeType to Iterator so C codegen emits the named struct, not anonymous.
	const iterObj = closable
		? makeObjectLiteral(["next", "return"], [makeTypedIdentResolved(resumeSym, nextFnType, loc), wrapMaybeValue(closeFn, getProperty(returnNodeType!, "return"), loc)], loc)
		: makeObjectLiteral(["next"], [resumeFn], loc);
	if (closable) iterObj.nodeType = returnNodeType;

	// 11. Build new function body:
	//   let $state = 0;
	//   let local1; let local2; ...
	//   return { next: function() { while(true) { switch dispatch } } };
	const newBodyStmts: Node[] = [];
	if (heldEnvDecl != null) newBodyStmts.push(heldEnvDecl!);
	const stateDecl = makeVarDecl("$state", makeNumber(0, loc), DeclKind.Let, loc);
	stateDecl.resolvedSym = stateSym;
	newBodyStmts.push(stateDecl);
	if (closable) {
		const opDecl = makeVarDecl(opSym.name, makeNumber(0, loc), DeclKind.Let, loc);
		opDecl.resolvedSym = opSym;
		newBodyStmts.push(opDecl);
	}
	if (sentSym != null) {
		const sentDecl = makeVarDecl(sentSym.name, sentDefault(sentType!, loc), DeclKind.Let, loc);
		sentDecl.resolvedSym = sentSym;
		sentDecl.nodeType = sentType;
		newBodyStmts.push(sentDecl);
	}
	const runDecl = makeVarDecl(runSym.name, makeBool(false, loc), DeclKind.Let, loc);
	runDecl.resolvedSym = runSym;
	newBodyStmts.push(runDecl);
	if (hasExc) newBodyStmts.push(makeCurExcDecl(sc, loc));
	if (sc.returnedSym != null) {
		const held = sc.returnedSym!.symbolType;
		const keptDecl = makeVarDecl(sc.returnedSym!.name, makeDefaultValue(held, loc), DeclKind.Let, loc);
		keptDecl.resolvedSym = sc.returnedSym!;
		keptDecl.nodeType = held;
		newBodyStmts.push(keptDecl);
	}
	for (const sym of lifted.items) {
		// Stamp original nodeType so lambda lifting creates correctly-typed env fields.
		// Reference parity: captureVar always adds field with original type.
		const dtIdx = lookupDeclIdx(dtSyms, sym);
		const decl = makeVarDecl(sym.name, dtIdx >= 0 ? makeDefaultValue(dtTypes[dtIdx], loc) : makeNull(loc), DeclKind.Let, loc);
		decl.resolvedSym = sym;
		takeOverDecl(decl, sym);
		if (dtIdx >= 0) decl.nodeType = dtTypes[dtIdx];
		newBodyStmts.push(decl);
	}
	if (closable) newBodyStmts.push(resumeDecl);
	newBodyStmts.push(makeReturn(iterObj, loc));

	return makeBlock(newBodyStmts, loc);
}

// ===== Main Walk =====

function walkGenerators(node: Node, ctx: TransformContext): void {
	match (node.kind) {
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			if (isGenericFn(d.fnFlags)) return;
			walkGenerators(d.fnBody, ctx);
			if (routineFlagSet(d.fnFlags).has(RoutineFlag.Generator)) {
				// Skip generic templates — only monomorphized instances should be lowered.
				// Generic templates have unresolved type params that produce void in C.
				const fnType = node.resolvedSym != null ? node.resolvedSym.symbolType : null;
				if (fnType != null && hasGenericParams(fnType)) {
					// Keep generator flag so monomorphized instances still get lowered
				} else {
					const retType = fnType != null ? fnType.typeReturn : null;
					d.fnBody = transformGeneratorFn(
						d.params, d.fnParamTypes, d.fnBody,
						d.fnFlags, d.fnReturnType, retType, ctx, node.location, helperSource(node, fnType),
					);
					d.fnFlags = "";
				}
			}
		},
		NodeKind.MethodDecl => {
			const d = node.data as MethodDeclData;
			if (isGenericFn(d.methodFlags)) return;
			walkGenerators(d.methodBody, ctx);
			const fnType = node.resolvedSym != null ? node.resolvedSym.symbolType : null;
			if (d.methodBody != null && routineFlagSet(d.methodFlags).has(RoutineFlag.Generator) && (fnType == null || !hasGenericParams(fnType))) {
				d.methodBody = transformGeneratorFn(
					d.methodParams, d.methodParamTypes, d.methodBody,
					d.methodFlags, d.methodReturnType, fnType != null ? fnType.typeReturn : null, ctx, node.location,
				);
				d.methodFlags = "";
			}
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			walkGenerators(d.funcExprBody, ctx);
			if (routineFlagSet(d.funcExprFlags).has(RoutineFlag.Generator)) {
				d.funcExprBody = transformGeneratorFn(
					d.funcExprParams, d.funcExprParamTypes, d.funcExprBody,
					d.funcExprFlags, d.funcExprReturnType, node.nodeType != null ? node.nodeType.typeReturn : null, ctx, node.location,
				);
				d.funcExprFlags = "";
			}
		},
		_ => { forEachChild(node, (child: Node): void => { walkGenerators(child, ctx); }); },
	};
}

// ===== Main Entry Point =====

export function lowerGenerator(program: Node, ctx: TransformContext): Node {
	walkGenerators(program, ctx);
	for (const d of pendingSplitDiags) {
		reportTransformError(ctx, d.message, d.loc);
	}
	pendingSplitDiags = [];
	return program;
}

// ===== Tests =====
test "non-generator passthrough" { assert firstStmtKindAfter("function foo() { return 1; }", lowerGenerator) == NodeKind.FunctionDecl; }

test "stmt count passthrough" { assert stmtCountAfter("const x = 1;", lowerGenerator) == 1; }

test "generator still one stmt" {
	// function* gen() { yield 1; } → function gen() { ... } — still 1 top-level stmt
	assert stmtCountAfter("function* gen() { yield 1; }", lowerGenerator) == 1;
}

test "generator flag removed" { assert firstStmtKindAfter("function* gen() { yield 1; }", lowerGenerator) == NodeKind.FunctionDecl; }

test "try finally with yield splits" { assert checkedStmtCount("let x: int32 = 0; function* gen(): Iterator<int32> { try { yield 1; } finally { x = 2; } }", lowerGenerator) == 2; }

test "try catch finally with yield splits" { assert checkedStmtCount("let x: int32 = 0; function* gen(): Iterator<int32> { try { yield 1; } catch (e) { x = 3; } finally { x = 2; } }", lowerGenerator) == 2; }

test "yield in finally splits" { assert checkedStmtCount("let x: int32 = 0; function* gen(): Iterator<int32> { try { x = 1; } finally { yield 2; } }", lowerGenerator) == 2; }

test "two yields" { assert stmtCountAfter("function* gen() { yield 1; yield 2; }", lowerGenerator) == 1; }

test "yield with locals" { assert stmtCountAfter("function* gen() { let x = 1; yield x; }", lowerGenerator) == 1; }

test "while yield loop" { assert stmtCountAfter("function* gen() { let i = 0; while (i < 3) { yield i; i = i + 1; } }", lowerGenerator) == 1; }

test "regular function unchanged" { assert stmtCountAfter("function f() { while (true) {} }", lowerGenerator) == 1; }

function splitErrorsFor(src: string): int32 {
	const parsed = parseInput(src);
	if (!parsed.ok) return -1 as int32;
	checkProgram(parsed.value);
	const ctx = makeCtx();
	lowerGenerator(parsed.value, ctx);
	return ctx.checkerCtx.errors.length as int32;
}

test "a yield inside an expression is reported, not passed through" { assert splitErrorsFor("function* gen() { const v = (yield 1) + 1; }") == 1; }

test "a statement kind the splitter cannot split is reported" { assert splitErrorsFor("function* gen() { throw (yield 1); }") == 1; }

test "a splittable body reports nothing" { assert splitErrorsFor("function* gen() { do { yield 1; } while (false); switch (1) { case 1: yield 2; } }") == 0; }

test "a hoisted local without its symbol is refused, not rebuilt by name" {
	const loc = makeLoc(1, 1);
	const body = makeBlock([makeVarDecl("x", makeNumber(1, loc), DeclKind.Let, loc)], loc);
	const locals = createSymSet();
	const ctx = makeCtx();
	collectStateLocals(body, ctx, locals);
	assert ctx.checkerCtx.errors.length == 1;
	assert locals.items.length == 0;
}

function hoistedDeclsOf(src: string, name: string = "x"): Node[] {
	const parsed = parseInput(src);
	if (!parsed.ok) return [];
	lowerGenerator(parsed.value, checkedCtx(checkProgram(parsed.value)));
	const fd = (parsed.value.data as ProgramData).programStmts[0].data as FunctionDeclData;
	const out: Node[] = [];
	for (const s of (fd.fnBody.data as BlockStmtData).statements) {
		if (s.kind == NodeKind.VariableDecl && s.resolvedSym != null && s.resolvedSym.name == name) out.push(s);
	}
	return out;
}

test "two same-named locals of a generator are hoisted one slot each" {
	const decls = hoistedDeclsOf("function* gen(f: boolean): Iterator<string> { if (f) { const x: string = \"s\"; yield x; yield x; } else { const x: int32 = 4; yield x.toString(); yield x.toString(); } }");
	assert decls.length == 2;
	assert decls[0].resolvedSym != decls[1].resolvedSym;
}

test "a generator's state and current-exception variables are minted with their module's identity" {
	const src = "function* gen(): Iterator<number> { try { yield 1; } catch (e) { yield 2; } }";
	const states = hoistedDeclsOf(src, "$state");
	const excs = hoistedDeclsOf(src, "$curExc");
	assert states.length == 1 && excs.length == 1;
	assert states[0].resolvedSym.item > 0 && excs[0].resolvedSym.item > 0;
}

function stateCases(node: Node): int32 {
	if (node.kind == NodeKind.SwitchStmt) {
		const sd = node.data as SwitchStmtData;
		if (sd.switchDisc.resolvedSym != null && sd.switchDisc.resolvedSym.name == "$state") return (sd.switchCases.length - 1) as int32;
	}
	let found: int32 = -1;
	forEachChild(node, (c: Node): void => {
		if (found < 0) found = stateCases(c);
	});
	return found;
}

function stateCasesOf(src: string): int32 {
	const parsed = parseInput(src);
	if (!parsed.ok) return -1 as int32;
	lowerGenerator(parsed.value, checkedCtx(checkProgram(parsed.value)));
	return stateCases(parsed.value);
}

function declsNamed(node: Node, name: string): int32 {
	let count: int32 = node.kind == NodeKind.VariableDecl && node.resolvedSym != null && node.resolvedSym.name == name ? 1 : 0;
	forEachChild(node, (c: Node): void => { count += declsNamed(c, name); });
	return count;
}

test "a local declared in a state run in place of its jump is still hoisted once" {
	const parsed = parseInput("function* g(n: int32): Iterator<int32> { let i: int32 = 0; while (i < n) { const x: int32 = i * 2; yield x; yield x; i += 1; } }");
	assert parsed.ok;
	lowerGenerator(parsed.value, checkedCtx(checkProgram(parsed.value)));
	assert declsNamed(parsed.value, "x") == 1;
}

test "a state reached by one jump runs in place of the jump" {
	assert stateCasesOf("function* g(n: int32): Iterator<int32> { let i: int32 = 0; while (i < n) { yield i; i += 1; } }") == 3;
}
