// Flow graph construction pass. Runs after parsing (and declaration
// resolution) and before type checking. Attaches FlowNode references to
// each expression Node so getFlowTypeOfReference (src/checker/flow.ms) can
// compute narrowed types at each program point. The binder touches NO checker state.

import { parseSource } from "../parser/statements/validation";
import { isAssignOp, isLogicalAssignOp } from "../ast/operators";
import { createDefineTable } from "../compiler/defines";
import {
	Node, NodeKind, NodeFlag,
	FlowNode, FlowFlag, FlowList,
	FlowSwitchClauseData,
	// NodeData variants
	ProgramData, BlockStmtData, IfStmtData, WhileStmtData, DoWhileStmtData,
	ForStmtData, ForOfStmtData, ForInStmtData,
	SwitchStmtData, SwitchCaseData, MatchStmtData, MatchExprData, MatchCaseData,
	FunctionDeclData, ArrowFunctionData, FunctionExprData,
	ClassDeclData, ActorDeclData, MethodDeclData, ConstructorDeclData,
	VariableDeclData, ReturnStmtData, ThrowStmtData, ExprStmtData,
	TryCatchStmtData, DeferStmtData, AssertStmtData,
	BinaryExprData, UnaryExprData, UpdateExprData,
	CallExprData, MemberExprData, ArrayAccessData,
	ObjectLiteralData, ArrayLiteralData, ConditionalExprData,
	SpreadExprData, NewExprData, TryExprData,
	AwaitExprData, YieldExprData, MoveExprData, OutExprData,
	TypeAssertionData, DestructuringDeclData,
	ExportDeclData, DecoratedDeclData, TestDeclData,
	MacroInvocationData, SpliceManyData,
	HiddenDerefData, HiddenStdConvData,
	IdentifierData, BooleanLiteralData, BreakStmtData, ContinueStmtData,
	JSXElementData, JSXFragmentData, JSXExpressionContainerData, JSXAttributeData, JSXSpreadAttributeData, ComputedPropertyData, SatisfiesExprData,
} from "../ast/node";

// ===== FlowNode Constructors =====

function named(state: BinderState, node: Node): Node {
	state.named.push(node);
	return node;
}

function createFlowNode(state: BinderState, flag: FlowFlag): FlowNode {
	return heldFlowNode(state.flows, flag);
}

function heldFlowNode(flows: FlowNode[], flag: FlowFlag): FlowNode {
	const f = new FlowNode();
	flows.push(f);
	f.flags = (0 as BitSet<FlowFlag>).incl(flag);
	f.node = null;
	f.antecedent = null;
	f.antecedents = null;
	f.switchClauseData = null;
	f.reduceLabelData = null;
	return f;
}

function createUnreachableFlow(state: BinderState): FlowNode {
	return createFlowNode(state, FlowFlag.Unreachable);
}

function createStartFlow(state: BinderState, container: Node): FlowNode {
	const f = createFlowNode(state, FlowFlag.Start);
	f.node = named(state, container);
	return f;
}

function createBranchLabel(state: BinderState): FlowNode {
	return createFlowNode(state, FlowFlag.BranchLabel);
}

function createLoopLabel(state: BinderState): FlowNode {
	return createFlowNode(state, FlowFlag.LoopLabel);
}

function createFlowCondition(state: BinderState, flag: FlowFlag, antecedent: FlowNode, expr: Node): FlowNode {
	// flag must be TrueCondition or FalseCondition
	if (antecedent == null || antecedent.flags.has(FlowFlag.Unreachable)) {
		return antecedent;
	}
	if (expr.kind == NodeKind.BooleanLiteral && (expr.data as BooleanLiteralData).boolValue == (flag == FlowFlag.FalseCondition)) {
		return createUnreachableFlow(state);
	}
	const f = createFlowNode(state, flag);
	f.antecedent = antecedent;
	f.node = named(state, expr);
	setFlowNodeReferenced(antecedent);
	return f;
}

function createFlowMutation(state: BinderState, flag: FlowFlag, antecedent: FlowNode, node: Node): FlowNode {
	// flag = Assignment or ArrayMutation
	if (antecedent == null) return antecedent;
	// Short-circuit on unreachable — no point recording a mutation in dead code.
	if (antecedent.flags.has(FlowFlag.Unreachable)) return antecedent;
	const f = createFlowNode(state, flag);
	f.antecedent = antecedent;
	f.node = named(state, node);
	setFlowNodeReferenced(antecedent);
	addAntecedent(state.currentExceptionTarget, f);
	return f;
}

function createReduceLabel(state: BinderState, target: FlowNode, antecedents: FlowList, antecedent: FlowNode): FlowNode {
	const f = createFlowNode(state, FlowFlag.ReduceLabel);
	f.antecedent = antecedent;
	f.reduceLabelData = { target: target, antecedents: antecedents };
	return f;
}

function combineFlowLists(head: FlowList | null, tail: FlowList | null): FlowList | null {
	if (head == null) return tail;
	return { flow: head.flow, next: combineFlowLists(head.next, tail) };
}

function createFlowSwitchClause(state: BinderState, antecedent: FlowNode, switchStmt: Node, clauseStart: int32, clauseEnd: int32): FlowNode {
	if (antecedent == null) return antecedent;
	const f = createFlowNode(state, FlowFlag.SwitchClause);
	f.antecedent = antecedent;
	const data: FlowSwitchClauseData = { switchStatement: named(state, switchStmt), clauseStart, clauseEnd };
	f.switchClauseData = data;
	setFlowNodeReferenced(antecedent);
	return f;
}

function addAntecedent(label: FlowNode | null, ante: FlowNode | null): void {
	if (label == null) return;
	if (ante == null) return;
	if (ante.flags.has(FlowFlag.Unreachable)) return;
	// Dedup by pointer equality
	let cur = label.antecedents;
	while (cur != null) {
		if (cur.flow == ante) return;
		cur = cur.next;
	}
	const link: FlowList = { flow: ante, next: label.antecedents };
	label.antecedents = link;
	setFlowNodeReferenced(ante);
}

function finishFlowLabel(state: BinderState, label: FlowNode): FlowNode {
	if (label.antecedents == null) return createUnreachableFlow(state);
	if (label.antecedents.next == null) return label.antecedents.flow;
	return label;
}

function setFlowNodeReferenced(flow: FlowNode | null): void {
	if (flow == null) return;
	if (!flow.flags.has(FlowFlag.Referenced)) {
		flow.flags = flow.flags.incl(FlowFlag.Referenced);
	} else {
		flow.flags = flow.flags.incl(FlowFlag.Shared);
	}
}

function isReachable(flow: FlowNode | null): boolean {
	if (flow == null) return false;
	return !flow.flags.has(FlowFlag.Unreachable);
}

// ===== Binder State =====
//
// The binder threads mutable state through every walk. Rather than plumb it
// through as a function arg to every bindXxx (which would be verbose), we use
// a single BinderState instance and mutate its fields in place. State is
// restored via save/set patterns at function-body and try-block boundaries.

export class BinderState {
	currentFlow: FlowNode;
	currentBreakTarget: FlowNode | null;     // break targets this label
	currentContinueTarget: FlowNode | null;  // continue targets this label
	currentReturnTarget: FlowNode | null;    // return targets this label (function-level)
	currentExceptionTarget: FlowNode | null; // throw adds antecedent to this
	activeLabels: ActiveLabel[];             // enclosing labelled loops, innermost last
	unreachableFlow: FlowNode;
	// A flow node names its AST node without owning it; the binding's caller keeps every named node for as long
	// as the graph lives, so a pass that later rewrites the tree leaves the graph pointing at a live node.
	named: Node[];
	// Every flow node a binding makes, kept by the caller's holder: a label's antecedent list and a reduce label's
	// target name their flow node Unowned, because a loop's back edge would otherwise make the graph a cycle.
	flows: FlowNode[];
}

class ActiveLabel {
	name: string;
	breakTarget: FlowNode;
	continueTarget: FlowNode;
}

function createBinderState(named: Node[], flows: FlowNode[]): BinderState {
	const unreachable = heldFlowNode(flows, FlowFlag.Unreachable);
	return {
		currentFlow: unreachable,
		currentBreakTarget: null,
		currentContinueTarget: null,
		currentReturnTarget: null,
		currentExceptionTarget: null,
		activeLabels: [],
		unreachableFlow: unreachable,
		named,
		flows,
	};
}

// ===== Entry Point =====

export function bindFlowGraph(program: Node, keep: Node[], flows: FlowNode[]): void {
	if (program == null) return;
	if (program.kind != NodeKind.Program) return;
	const state = createBinderState(keep, flows);
	state.currentFlow = createStartFlow(state, program);
	const d = program.data as ProgramData;
	for (const stmt of d.programStmts) {
		bindStatement(state, stmt);
	}
}

// Bind one function body in isolation. Monomorphized clones are created with
// flowNode=null everywhere (createNodeAt), so narrowing queries in the
// instantiation body re-check silently fall back to declared types unless the
// clone gets its own flow graph.
export function bindFunctionFlow(container: Node, body: Node, keep: Node[], flows: FlowNode[]): void {
	const state = createBinderState(keep, flows);
	bindContainer(state, container, body);
}

// Bind a freshly deserialized macro-expansion subtree from the invoking
// site's flow. valueToNode rebuilds nodes with flowNode=null — without this,
// narrowing (match arms, assert guards, &&) cannot apply to macro-emitted
// code even though the same code as source would narrow. bindStatement's
// `_ =>` fallback dispatches expressions, so one entry covers both shapes.
export function bindExpandedSubtree(subtree: Node | null, seed: FlowNode | null, keep: Node[], flows: FlowNode[]): void {
	if (subtree == null || seed == null) return;
	const state = createBinderState(keep, flows);
	state.currentFlow = seed;
	bindStatement(state, subtree);
}

// Bind a nested function body. Saves and restores binder state so nested
// control flow does not leak out of the function.
function bindContainer(state: BinderState, container: Node, body: Node): void {
	const savedFlow = state.currentFlow;
	const savedBreak = state.currentBreakTarget;
	const savedContinue = state.currentContinueTarget;
	const savedReturn = state.currentReturnTarget;
	const savedException = state.currentExceptionTarget;
	const savedLabels = state.activeLabels;

	state.currentFlow = createStartFlow(state, container);
	state.activeLabels = [];
	state.currentBreakTarget = null;
	state.currentContinueTarget = null;
	state.currentReturnTarget = createBranchLabel(state);
	state.currentExceptionTarget = null;

	if (body != null) bindStatement(state, body);
	if (body != null && body.kind == NodeKind.BlockStmt) body.flowNode = state.currentFlow;

	state.currentFlow = savedFlow;
	state.currentBreakTarget = savedBreak;
	state.currentContinueTarget = savedContinue;
	state.currentReturnTarget = savedReturn;
	state.currentExceptionTarget = savedException;
	state.activeLabels = savedLabels;
}

// ===== Statement Binder =====

function bindStatement(state: BinderState, node: Node): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.Program => bindProgram(state, node),
		NodeKind.BlockStmt => bindBlockStmt(state, node),
		NodeKind.IfStmt => bindIfStmt(state, node),
		NodeKind.WhileStmt => bindWhileStmt(state, node),
		NodeKind.DoWhileStmt => bindDoWhileStmt(state, node),
		NodeKind.ForStmt => bindForStmt(state, node),
		NodeKind.ForOfStmt => bindForOfStmt(state, node),
		NodeKind.ForInStmt => bindForInStmt(state, node),
		NodeKind.SwitchStmt => bindSwitchStmt(state, node),
		NodeKind.MatchStmt => bindMatchStmt(state, node),
		NodeKind.ReturnStmt => bindReturnStmt(state, node),
		NodeKind.ThrowStmt => bindThrowStmt(state, node),
		NodeKind.BreakStmt => bindBreakStmt(state, node),
		NodeKind.ContinueStmt => bindContinueStmt(state, node),
		NodeKind.TryCatchStmt => bindTryStmt(state, node),
		NodeKind.VariableDecl => bindVariableDecl(state, node),
		NodeKind.DestructuringDecl => bindDestructuringDecl(state, node),
		NodeKind.ExprStmt => bindExprStmt(state, node),
		NodeKind.FunctionDecl => bindFunctionDecl(state, node),
		NodeKind.ClassDecl => bindClassDecl(state, node),
		NodeKind.ActorDecl => bindActorDecl(state, node),
		NodeKind.InterfaceDecl => {},   // types only, no flow
		NodeKind.StructDecl => {},      // types only, no flow
		NodeKind.EnumDecl => {},        // types only, no flow
		NodeKind.TypeAliasDecl => {},   // types only, no flow
		NodeKind.ExternDecl => {},      // types only, no flow
		NodeKind.ImportDecl => {},      // types only, no flow
		NodeKind.ExportDecl => bindExportDecl(state, node),
		NodeKind.DecoratedDecl => bindDecoratedDecl(state, node),
		NodeKind.MacroDecl => {},       // macro bodies run in Raiser VM, not type-checked
		NodeKind.DeferStmt => bindDeferStmt(state, node),
		NodeKind.AssertStmt => bindAssertStmt(state, node),
		NodeKind.TestDecl => bindTestDecl(state, node),
		NodeKind.UnreachableStmt => {
			bindExpression(state, node);
			state.currentFlow = state.unreachableFlow;
		},
		NodeKind.SpliceMany => {
			for (const n of (node.data as SpliceManyData).spliceNodes) {
				bindStatement(state, n);
			}
		},
		_ => bindExpression(state, node),
	};
}

function bindProgram(state: BinderState, node: Node): void {
	const d = node.data as ProgramData;
	for (const stmt of d.programStmts) {
		bindStatement(state, stmt);
	}
}

function bindBlockStmt(state: BinderState, node: Node): void {
	const d = node.data as BlockStmtData;
	for (const stmt of d.statements) {
		bindStatement(state, stmt);
	}
}

function bindIfStmt(state: BinderState, node: Node): void {
	const d = node.data as IfStmtData;
	const thenLabel = createBranchLabel(state);
	const elseLabel = createBranchLabel(state);
	const postLabel = createBranchLabel(state);
	if (node.flags.has(NodeFlag.WhenRaiser)) {
		addAntecedent(thenLabel, state.currentFlow);
		addAntecedent(elseLabel, state.currentFlow);
	} else {
		bindCondition(state, d.condition, thenLabel, elseLabel);
	}
	state.currentFlow = finishFlowLabel(state, thenLabel);
	bindStatement(state, d.consequent);
	addAntecedent(postLabel, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, elseLabel);
	if (d.alternate != null) bindStatement(state, d.alternate);
	addAntecedent(postLabel, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, postLabel);
}

function bindWhileStmt(state: BinderState, node: Node): void {
	const d = node.data as WhileStmtData;
	if (!isReachable(state.currentFlow)) {
		bindDeadLoop(state, [d.whileCondition, d.whileBody]);
		return;
	}
	const preLoop = createLoopLabel(state);
	const preBody = createBranchLabel(state);
	const postLoop = createBranchLabel(state);
	addAntecedent(preLoop, state.currentFlow);  // FIRST antecedent = pre-loop (invariant!)
	state.currentFlow = preLoop;
	bindCondition(state, d.whileCondition, preBody, postLoop);
	state.currentFlow = finishFlowLabel(state, preBody);
	bindLoopBody(state, d.whileLabel, d.whileBody, postLoop, preLoop);
	addAntecedent(preLoop, state.currentFlow);  // back-edge
	state.currentFlow = finishFlowLabel(state, postLoop);
}

function bindDoWhileStmt(state: BinderState, node: Node): void {
	const d = node.data as DoWhileStmtData;
	if (!isReachable(state.currentFlow)) {
		bindDeadLoop(state, [d.doBody, d.doCondition]);
		return;
	}
	const preLoop = createLoopLabel(state);
	const preCond = createBranchLabel(state);
	const postLoop = createBranchLabel(state);
	addAntecedent(preLoop, state.currentFlow);
	state.currentFlow = preLoop;
	bindLoopBody(state, d.dwLabel, d.doBody, postLoop, preCond);
	addAntecedent(preCond, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, preCond);
	bindCondition(state, d.doCondition, preLoop, postLoop);
	state.currentFlow = finishFlowLabel(state, postLoop);
}

function bindForStmt(state: BinderState, node: Node): void {
	const d = node.data as ForStmtData;
	if (d.forInit != null) bindStatement(state, d.forInit);
	if (!isReachable(state.currentFlow)) {
		bindDeadLoop(state, [d.forCondition, d.forBody, d.forUpdate]);
		return;
	}
	const preLoop = createLoopLabel(state);
	const preBody = createBranchLabel(state);
	const preIncr = createBranchLabel(state);
	const postLoop = createBranchLabel(state);
	addAntecedent(preLoop, state.currentFlow);
	state.currentFlow = preLoop;
	if (d.forCondition != null) {
		bindCondition(state, d.forCondition, preBody, postLoop);
	} else {
		addAntecedent(preBody, state.currentFlow);
	}
	state.currentFlow = finishFlowLabel(state, preBody);
	bindLoopBody(state, d.forLabel, d.forBody, postLoop, preIncr);
	addAntecedent(preIncr, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, preIncr);
	if (d.forUpdate != null) bindExpression(state, d.forUpdate);
	addAntecedent(preLoop, state.currentFlow);  // back-edge
	state.currentFlow = finishFlowLabel(state, postLoop);
}

function bindForOfStmt(state: BinderState, node: Node): void {
	const d = node.data as ForOfStmtData;
	bindExpression(state, d.forOfIterable);
	if (!isReachable(state.currentFlow)) {
		bindDeadLoop(state, [d.forOfBody]);
		return;
	}
	const preLoop = createLoopLabel(state);
	const postLoop = createBranchLabel(state);
	addAntecedent(preLoop, state.currentFlow);
	state.currentFlow = preLoop;
	// Loop var is implicitly assigned each iteration
	state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
	bindLoopBody(state, d.forOfLabel, d.forOfBody, postLoop, preLoop);
	addAntecedent(preLoop, state.currentFlow);
	addAntecedent(postLoop, preLoop);
	state.currentFlow = finishFlowLabel(state, postLoop);
}

function bindForInStmt(state: BinderState, node: Node): void {
	const d = node.data as ForInStmtData;
	bindExpression(state, d.forInObject);
	if (!isReachable(state.currentFlow)) {
		bindDeadLoop(state, [d.forInBody]);
		return;
	}
	const preLoop = createLoopLabel(state);
	const postLoop = createBranchLabel(state);
	addAntecedent(preLoop, state.currentFlow);
	state.currentFlow = preLoop;
	state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
	bindLoopBody(state, d.forInLabel, d.forInBody, postLoop, preLoop);
	addAntecedent(preLoop, state.currentFlow);
	addAntecedent(postLoop, preLoop);
	state.currentFlow = finishFlowLabel(state, postLoop);
}

function bindLoopBody(state: BinderState, label: string, body: Node | null, postLoop: FlowNode, continueTarget: FlowNode): void {
	const savedBreak = state.currentBreakTarget;
	const savedContinue = state.currentContinueTarget;
	state.currentBreakTarget = postLoop;
	state.currentContinueTarget = continueTarget;
	if (label != "") state.activeLabels.push({ name: label, breakTarget: postLoop, continueTarget });
	if (body != null) bindStatement(state, body);
	if (label != "") state.activeLabels.pop();
	state.currentBreakTarget = savedBreak;
	state.currentContinueTarget = savedContinue;
}

function labelledTarget(state: BinderState, label: string): ActiveLabel | null {
	let i = state.activeLabels.length - 1;
	while (i >= 0) {
		if (state.activeLabels[i].name == label) return state.activeLabels[i];
		i -= 1;
	}
	return null;
}

function bindDeadLoop(state: BinderState, parts: Node[]): void {
	const savedBreak = state.currentBreakTarget;
	const savedContinue = state.currentContinueTarget;
	state.currentBreakTarget = null;
	state.currentContinueTarget = null;
	for (const part of parts) bindStatement(state, part);
	state.currentBreakTarget = savedBreak;
	state.currentContinueTarget = savedContinue;
}

function bindSwitchStmt(state: BinderState, node: Node): void {
	const d = node.data as SwitchStmtData;
	bindExpression(state, d.switchDisc);
	const preSwitch = state.currentFlow;
	const postLabel = createBranchLabel(state);
	const savedBreak = state.currentBreakTarget;
	state.currentBreakTarget = postLabel;
	let hasDefault = false;
	let i = 0;
	while (i < d.switchCases.length) {
		const caseNode = d.switchCases[i];
		const caseData = caseNode.data as SwitchCaseData;
		// Each case body inherits from preSwitch. Phase 1: treat each case
		// independently (no fallthrough flow merge — refine in Phase 6).
		state.currentFlow = createFlowSwitchClause(state, preSwitch, node, i, i + 1);
		let ti = 0;
		while (ti < caseData.caseTests.length) {
			bindExpression(state, caseData.caseTests[ti]);
			ti = ti + 1;
		}
		let si = 0;
		while (si < caseData.caseStmts.length) {
			bindStatement(state, caseData.caseStmts[si]);
			si = si + 1;
		}
		caseNode.flowNode = state.currentFlow;
		addAntecedent(postLabel, state.currentFlow);
		if (caseData.isDefault) hasDefault = true;
		i = i + 1;
	}
	state.currentBreakTarget = savedBreak;
	if (!hasDefault) {
		// Implicit fall-through: no case matched
		addAntecedent(postLabel, createFlowSwitchClause(state, preSwitch, node, 0, 0));
	}
	state.currentFlow = finishFlowLabel(state, postLabel);
}

function bindMatchStmt(state: BinderState, node: Node): void {
	const d = node.data as MatchStmtData;
	bindExpression(state, d.matchStmtDisc);
	const preMatch = state.currentFlow;
	const postLabel = createBranchLabel(state);
	let i = 0;
	while (i < d.matchStmtCases.length) {
		const caseNode = d.matchStmtCases[i];
		state.currentFlow = matchArmFlow(state, preMatch, node, d.matchStmtDisc, i);
		bindMatchCase(state, caseNode);
		addAntecedent(postLabel, state.currentFlow);
		i = i + 1;
	}
	// Match must be exhaustive; no implicit fallthrough
	state.currentFlow = finishFlowLabel(state, postLabel);
}

function bindMatchCase(state: BinderState, caseNode: Node): void {
	const d = caseNode.data as MatchCaseData;
	for (const pat of d.casePatterns) {
		bindExpression(state, pat);
	}
	if (d.caseBody != null) bindStatement(state, d.caseBody);
}

// An arm whose patterns are all values holds when the discriminant equals one of them: a true condition
// over the arm, read by the narrowing through the match and the arm's index, as a switch clause is.
function matchArmFlow(state: BinderState, preMatch: FlowNode, match: Node, disc: Node | null, arm: int32): FlowNode {
	if (disc == null || preMatch == null || preMatch.flags.has(FlowFlag.Unreachable)) return preMatch;
	const cases = match.kind == NodeKind.MatchStmt ? (match.data as MatchStmtData).matchStmtCases : (match.data as MatchExprData).matchCases;
	const caseNode = cases[arm];
	const cd = caseNode.data as MatchCaseData;
	if (cd.caseGuard != null || cd.casePatterns.length == 0) return preMatch;
	for (const pat of cd.casePatterns) {
		if (pat == null || pat.kind == NodeKind.Identifier) return preMatch;
	}
	const f = createFlowNode(state, FlowFlag.TrueCondition);
	f.antecedent = preMatch;
	f.node = named(state, caseNode);
	const data: FlowSwitchClauseData = { switchStatement: named(state, match), clauseStart: arm, clauseEnd: arm + 1 };
	f.switchClauseData = data;
	setFlowNodeReferenced(preMatch);
	return f;
}

function bindReturnStmt(state: BinderState, node: Node): void {
	const d = node.data as ReturnStmtData;
	if (d.argument != null) bindExpression(state, d.argument);
	if (state.currentReturnTarget != null) {
		addAntecedent(state.currentReturnTarget, state.currentFlow);
	}
	state.currentFlow = state.unreachableFlow;
}

function bindThrowStmt(state: BinderState, node: Node): void {
	const d = node.data as ThrowStmtData;
	if (d.throwArg != null) bindExpression(state, d.throwArg);
	addAntecedent(state.currentExceptionTarget, state.currentFlow);
	state.currentFlow = state.unreachableFlow;
}

function bindBreakStmt(state: BinderState, node: Node): void {
	const label = (node.data as BreakStmtData).breakLabel;
	const target = label != "" ? labelledTarget(state, label) : null;
	if (target != null) {
		addAntecedent(target.breakTarget, state.currentFlow);
	} else if (label == "" && state.currentBreakTarget != null) {
		addAntecedent(state.currentBreakTarget, state.currentFlow);
	}
	state.currentFlow = state.unreachableFlow;
}

function bindContinueStmt(state: BinderState, node: Node): void {
	const label = (node.data as ContinueStmtData).continueLabel;
	const target = label != "" ? labelledTarget(state, label) : null;
	if (target != null) {
		addAntecedent(target.continueTarget, state.currentFlow);
	} else if (label == "" && state.currentContinueTarget != null) {
		addAntecedent(state.currentContinueTarget, state.currentFlow);
	}
	state.currentFlow = state.unreachableFlow;
}

function bindTryStmt(state: BinderState, node: Node): void {
	const d = node.data as TryCatchStmtData;
	const savedReturn = state.currentReturnTarget;
	const savedException = state.currentExceptionTarget;
	const normalExitLabel = createBranchLabel(state);
	const returnLabel = createBranchLabel(state);
	let exceptionLabel = createBranchLabel(state);
	const hasFinally = d.finallyBody != null && (!d.hasCatchClause || d.finallyBody.kind != NodeKind.BlockStmt || (d.finallyBody.data as BlockStmtData).statements.length > 0);
	if (hasFinally) state.currentReturnTarget = returnLabel;
	addAntecedent(exceptionLabel, state.currentFlow);
	state.currentExceptionTarget = exceptionLabel;
	if (d.tryBody != null) bindStatement(state, d.tryBody);
	addAntecedent(normalExitLabel, state.currentFlow);
	if (d.hasCatchClause) {
		state.currentFlow = finishFlowLabel(state, exceptionLabel);
		exceptionLabel = createBranchLabel(state);
		addAntecedent(exceptionLabel, state.currentFlow);
		state.currentExceptionTarget = exceptionLabel;
		if (d.catchName != "") state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
		bindStatement(state, d.catchBody);
		addAntecedent(normalExitLabel, state.currentFlow);
	}
	state.currentReturnTarget = savedReturn;
	state.currentExceptionTarget = savedException;
	if (!hasFinally) {
		state.currentFlow = finishFlowLabel(state, normalExitLabel);
		return;
	}
	const finallyLabel = createBranchLabel(state);
	finallyLabel.antecedents = combineFlowLists(normalExitLabel.antecedents,
		combineFlowLists(exceptionLabel.antecedents, returnLabel.antecedents));
	state.currentFlow = finallyLabel.antecedents == null ? state.unreachableFlow : finallyLabel;
	bindStatement(state, d.finallyBody);
	if (!isReachable(state.currentFlow)) {
		state.currentFlow = state.unreachableFlow;
		return;
	}
	if (state.currentReturnTarget != null && returnLabel.antecedents != null) {
		addAntecedent(state.currentReturnTarget, createReduceLabel(state, finallyLabel, returnLabel.antecedents, state.currentFlow));
	}
	if (state.currentExceptionTarget != null && exceptionLabel.antecedents != null) {
		addAntecedent(state.currentExceptionTarget, createReduceLabel(state, finallyLabel, exceptionLabel.antecedents, state.currentFlow));
	}
	state.currentFlow = normalExitLabel.antecedents == null ? state.unreachableFlow
		: createReduceLabel(state, finallyLabel, normalExitLabel.antecedents, state.currentFlow);
}

function bindVariableDecl(state: BinderState, node: Node): void {
	const d = node.data as VariableDeclData;
	if (d.initializer != null) bindExpression(state, d.initializer);
	state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
}

function bindDestructuringDecl(state: BinderState, node: Node): void {
	const d = node.data as DestructuringDeclData;
	if (d.destrInit != null) bindExpression(state, d.destrInit);
	state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
}

function bindExprStmt(state: BinderState, node: Node): void {
	const d = node.data as ExprStmtData;
	bindExpression(state, d.expr);
}

function bindFunctionDecl(state: BinderState, node: Node): void {
	const d = node.data as FunctionDeclData;
	bindContainer(state, node, d.fnBody);
	const declaredInsideARoutine = state.currentReturnTarget != null;
	if (declaredInsideARoutine) state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
}

function bindClassDecl(state: BinderState, node: Node): void {
	const d = node.data as ClassDeclData;
	for (const member of d.classBody) {
		if (member == null) continue;
		match (member.kind) {
			NodeKind.MethodDecl => {
				const md = member.data as MethodDeclData;
				bindContainer(state, member, md.methodBody);
			},
			NodeKind.ConstructorDecl => {
				const cd = member.data as ConstructorDeclData;
				bindContainer(state, member, cd.ctorBody);
			},
			NodeKind.PropertyDecl => {},
			_ => {},
		};
	}
}

function bindActorDecl(state: BinderState, node: Node): void {
	const d = node.data as ActorDeclData;
	for (const member of d.actorBody) {
		if (member == null) continue;
		match (member.kind) {
			NodeKind.MethodDecl => {
				const md = member.data as MethodDeclData;
				bindContainer(state, member, md.methodBody);
			},
			NodeKind.ConstructorDecl => {
				const cd = member.data as ConstructorDeclData;
				bindContainer(state, member, cd.ctorBody);
			},
			_ => {},
		};
	}
}

function bindExportDecl(state: BinderState, node: Node): void {
	const d = node.data as ExportDeclData;
	if (d.exportedDecl != null) bindStatement(state, d.exportedDecl);
}

function bindDecoratedDecl(state: BinderState, node: Node): void {
	const d = node.data as DecoratedDeclData;
	for (const dec of d.decorators) {
		bindExpression(state, dec);
	}
	if (d.decoratedNode != null) bindStatement(state, d.decoratedNode);
}

function bindDeferStmt(state: BinderState, node: Node): void {
	const d = node.data as DeferStmtData;
	node.flowNode = state.currentFlow;
	bindContainer(state, node, d.deferExpr);
}

function bindAssertStmt(state: BinderState, node: Node): void {
	const d = node.data as AssertStmtData;
	if (d.assertExpr != null) {
		// `assert e;` aborts on the false side, so flow continues only through
		// the TrueCondition edge — subsequent statements narrow on e exactly
		// like an `if (e) { ... }` body. The abort label gets the FalseCondition
		// edge and is dropped unfinished: nothing flows from it.
		const thenLabel = createBranchLabel(state);
		const abortLabel = createBranchLabel(state);
		bindCondition(state, d.assertExpr, thenLabel, abortLabel);
		state.currentFlow = finishFlowLabel(state, thenLabel);
		if (d.assertMessageExpr != null) {
			// The message only evaluates when the condition FAILED — bind it
			// under the false edge so references inside narrow on !e
			// (`assert r.ok, "..." + (r.ok ? "" : r.error)` reads a narrowed
			// r.error). Continuation flow is untouched.
			const continueAt = state.currentFlow;
			state.currentFlow = finishFlowLabel(state, abortLabel);
			bindExpression(state, d.assertMessageExpr);
			state.currentFlow = continueAt;
		}
	}
}

function bindTestDecl(state: BinderState, node: Node): void {
	const d = node.data as TestDeclData;
	bindContainer(state, node, d.testBody);
}

// ===== Expression Binder =====
//
// Expressions don't create control-flow splits (except &&, ||, ?:), but
// Identifier and MemberExpr references need a flowNode attached so the
// checker can query narrowed types at use sites.

function bindExpression(state: BinderState, node: Node): void {
	if (node == null) return;
	match (node.kind) {
		NodeKind.Identifier => bindIdentifier(state, node),
		NodeKind.BinaryExpr => bindBinaryExpr(state, node),
		NodeKind.UnaryExpr => {
			const d = node.data as UnaryExprData;
			if (d.operand != null) bindExpression(state, d.operand);
		},
		NodeKind.UpdateExpr => {
			const d = node.data as UpdateExprData;
			if (d.updateArg != null) bindExpression(state, d.updateArg);
			// x++ and --x are assignments to x
			state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
		},
		NodeKind.CallExpr => bindCallExpr(state, node),
		NodeKind.NewExpr => bindNewExpr(state, node),
		NodeKind.MemberExpr => bindMemberExpr(state, node),
		NodeKind.ArrayAccess => bindArrayAccess(state, node),
		NodeKind.ObjectLiteral => bindObjectLiteral(state, node),
		NodeKind.ArrayLiteral => bindArrayLiteral(state, node),
		NodeKind.ConditionalExpr => bindConditionalExpr(state, node),
		NodeKind.SpreadExpr => {
			const d = node.data as SpreadExprData;
			if (d.spreadArg != null) bindExpression(state, d.spreadArg);
		},
		NodeKind.AwaitExpr => {
			const d = node.data as AwaitExprData;
			if (d.awaitArg != null) bindExpression(state, d.awaitArg);
		},
		NodeKind.YieldExpr => {
			const d = node.data as YieldExprData;
			if (d.yieldArg != null) bindExpression(state, d.yieldArg);
		},
		NodeKind.MoveExpr => {
			const d = node.data as MoveExprData;
			if (d.moveArg != null) bindExpression(state, d.moveArg);
		},
		NodeKind.OutExpr => {
			const d = node.data as OutExprData;
			if (d.outArg != null) bindExpression(state, d.outArg);
		},
		NodeKind.TypeAssertion => {
			const d = node.data as TypeAssertionData;
			if (d.asExpr != null) bindExpression(state, d.asExpr);
		},
		NodeKind.SatisfiesExpr => bindExpression(state, (node.data as SatisfiesExprData).satisfiesExpr),
		NodeKind.TryExpr => {
			const d = node.data as TryExprData;
			if (d.tryArg != null) bindExpression(state, d.tryArg);
			if (d.hasCatch && d.catchVal != null) bindExpression(state, d.catchVal);
		},
		NodeKind.MatchExpr => bindMatchExpr(state, node),
		NodeKind.ArrowFunction => {
			const d = node.data as ArrowFunctionData;
			node.flowNode = state.currentFlow;
			bindContainer(state, node, d.arrowBody);
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			node.flowNode = state.currentFlow;
			bindContainer(state, node, d.funcExprBody);
		},
		NodeKind.HiddenDeref => {
			const d = node.data as HiddenDerefData;
			if (d.expr != null) bindExpression(state, d.expr);
		},
		NodeKind.HiddenStdConv => {
			const d = node.data as HiddenStdConvData;
			if (d.convExpr != null) bindExpression(state, d.convExpr);
		},
		NodeKind.MacroInvocation => {
			const d = node.data as MacroInvocationData;
			for (const arg of d.macroArgs) {
				bindExpression(state, arg);
			}
			// Stamp the invocation's program point — when the checker expands
			// this macro, bindExpandedSubtree re-binds the deserialized result
			// from this flow so emitted code narrows like source at this site.
			node.flowNode = state.currentFlow;
		},
		NodeKind.JSXElement => {
			const d = node.data as JSXElementData;
			for (const attr of d.jsxAttrs) { bindExpression(state, attr); }
			for (const child of d.jsxChildren) { bindExpression(state, child); }
			node.flowNode = state.currentFlow;
		},
		NodeKind.JSXFragment => {
			const d = node.data as JSXFragmentData;
			for (const child of d.jsxFragChildren) { bindExpression(state, child); }
			node.flowNode = state.currentFlow;
		},
		NodeKind.JSXExpressionContainer => {
			const d = node.data as JSXExpressionContainerData;
			if (d.jsxExpr != null) bindExpression(state, d.jsxExpr);
		},
		NodeKind.JSXAttribute => {
			const d = node.data as JSXAttributeData;
			if (d.jsxAttrValue != null) bindExpression(state, d.jsxAttrValue);
		},
		NodeKind.JSXSpreadAttribute => {
			const d = node.data as JSXSpreadAttributeData;
			if (d.jsxSpreadArg != null) bindExpression(state, d.jsxSpreadArg);
		},
		NodeKind.ComputedProperty => {
			const d = node.data as ComputedPropertyData;
			bindExpression(state, d.computedKey);
			bindExpression(state, d.computedValue);
		},
		NodeKind.QuoteExpr => {
			node.flowNode = state.currentFlow;
		},
		// Leaf literals — nothing to bind
		NodeKind.NumberLiteral => {},
		NodeKind.StringLiteral => {},
		NodeKind.BooleanLiteral => {},
		NodeKind.NullLiteral => {},
		NodeKind.BigIntLiteral => {},
		NodeKind.RegexLiteral => {},
		_ => {},
	};
}

function bindIdentifier(state: BinderState, node: Node): void {
	// Attach current flow to this reference — this is the key binder output.
	node.flowNode = state.currentFlow;
}

function bindBinaryExpr(state: BinderState, node: Node): void {
	const d = node.data as BinaryExprData;
	// Logical operators create short-circuit flow
	if (d.operator == "&&" || d.operator == "||") {
		bindLogicalExpr(state, node);
		return;
	}
	if (isLogicalAssignOp(d.operator)) {
		bindLogicalAssign(state, node);
		return;
	}
	// Assignment operators mutate their LHS
	if (isAssignOp(d.operator)) {
		if (d.left != null) bindExpression(state, d.left);
		if (d.right != null) bindExpression(state, d.right);
		state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
		return;
	}
	// Default: walk both sides
	if (d.left != null) bindExpression(state, d.left);
	if (d.right != null) bindExpression(state, d.right);
}

// Logical operators with short-circuit:
//   a && b: if a is false, b is not evaluated
//   a || b: if a is true,  b is not evaluated
// The binder emits FlowCondition nodes so the checker can narrow the right
// operand based on the left operand's truthiness.
function bindLogicalExpr(state: BinderState, node: Node): void {
	const d = node.data as BinaryExprData;
	const postLabel = createBranchLabel(state);
	const rightLabel = createBranchLabel(state);
	if (d.operator == "&&") {
		bindCondition(state, d.left, rightLabel, postLabel);
	} else {
		// ||
		bindCondition(state, d.left, postLabel, rightLabel);
	}
	state.currentFlow = finishFlowLabel(state, rightLabel);
	if (d.right != null) bindExpression(state, d.right);
	addAntecedent(postLabel, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, postLabel);
}

// `a ||= b` and `a ??= b` run the write only when `a` is falsy (nullish), `a &&= b` only when it is
// truthy: the write sits on one branch of the test of `a`, and the other branch skips it.
function bindLogicalAssign(state: BinderState, node: Node): void {
	const d = node.data as BinaryExprData;
	const postLabel = createBranchLabel(state);
	const writeLabel = createBranchLabel(state);
	if (d.operator == "&&=") {
		bindCondition(state, d.left, writeLabel, postLabel);
	} else {
		bindCondition(state, d.left, postLabel, writeLabel);
	}
	state.currentFlow = finishFlowLabel(state, writeLabel);
	bindExpression(state, d.right);
	state.currentFlow = createFlowMutation(state, FlowFlag.Assignment, state.currentFlow, node);
	addAntecedent(postLabel, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, postLabel);
}

function bindCallExpr(state: BinderState, node: Node): void {
	const d = node.data as CallExprData;
	if (d.callee != null) bindExpression(state, d.callee);
	for (const arg of d.arguments) {
		bindExpression(state, arg);
	}
	// Every macro invocation is a bare call, rewritten IN PLACE to
	// MacroInvocation by the checker after this pass — stamp the program point
	// here so bindExpandedSubtree has a seed (same point as that arm below).
	node.flowNode = state.currentFlow;
	if (d.arguments.length > 0 || (d.callee != null && (d.callee.kind == NodeKind.MemberExpr || d.callee.kind == NodeKind.Identifier))) {
		state.currentFlow = createFlowMutation(state, FlowFlag.Call, state.currentFlow, node);
	}
}

function bindNewExpr(state: BinderState, node: Node): void {
	const d = node.data as NewExprData;
	if (d.newCallee != null) bindExpression(state, d.newCallee);
	for (const arg of d.newArguments) {
		bindExpression(state, arg);
	}
	if (d.newArguments.length > 0) {
		state.currentFlow = createFlowMutation(state, FlowFlag.Call, state.currentFlow, node);
	}
}

function bindMemberExpr(state: BinderState, node: Node): void {
	const d = node.data as MemberExprData;
	if (d.object != null) bindExpression(state, d.object);
	// Attach flow to the member expression itself — it's a reference.
	node.flowNode = state.currentFlow;
}

function bindArrayAccess(state: BinderState, node: Node): void {
	const d = node.data as ArrayAccessData;
	if (d.array != null) bindExpression(state, d.array);
	if (d.index != null) bindExpression(state, d.index);
	node.flowNode = state.currentFlow;
}

function bindObjectLiteral(state: BinderState, node: Node): void {
	const d = node.data as ObjectLiteralData;
	for (const prop of d.properties) {
		bindExpression(state, prop);
	}
}

function bindArrayLiteral(state: BinderState, node: Node): void {
	const d = node.data as ArrayLiteralData;
	for (const elem of d.elements) {
		bindExpression(state, elem);
	}
}

function bindConditionalExpr(state: BinderState, node: Node): void {
	const d = node.data as ConditionalExprData;
	const trueLabel = createBranchLabel(state);
	const falseLabel = createBranchLabel(state);
	const postLabel = createBranchLabel(state);
	bindCondition(state, d.ternaryCondition, trueLabel, falseLabel);
	state.currentFlow = finishFlowLabel(state, trueLabel);
	if (d.ternaryConsequent != null) bindExpression(state, d.ternaryConsequent);
	addAntecedent(postLabel, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, falseLabel);
	if (d.ternaryAlternate != null) bindExpression(state, d.ternaryAlternate);
	addAntecedent(postLabel, state.currentFlow);
	state.currentFlow = finishFlowLabel(state, postLabel);
}

function bindMatchExpr(state: BinderState, node: Node): void {
	const d = node.data as MatchExprData;
	bindExpression(state, d.matchDisc);
	const preMatch = state.currentFlow;
	const postLabel = createBranchLabel(state);
	let i = 0;
	while (i < d.matchCases.length) {
		const caseNode = d.matchCases[i];
		const cd = caseNode.data as MatchCaseData;
		state.currentFlow = matchArmFlow(state, preMatch, node, d.matchDisc, i);
		let pi = 0;
		while (pi < cd.casePatterns.length) {
			bindExpression(state, cd.casePatterns[pi]);
			pi = pi + 1;
		}
		if (cd.caseBody != null) bindStatement(state, cd.caseBody);
		addAntecedent(postLabel, state.currentFlow);
		i = i + 1;
	}
	state.currentFlow = finishFlowLabel(state, postLabel);
}

// ===== Condition Binder =====
//
// bindCondition takes a predicate expression plus two target labels, one for
// the "true" branch and one for the "false" branch. It splits control flow
// along TrueCondition / FalseCondition FlowNodes so the checker can narrow
// types differently in each branch.

function bindCondition(state: BinderState, expr: Node, trueTarget: FlowNode, falseTarget: FlowNode): void {
	if (expr == null) {
		addAntecedent(trueTarget, state.currentFlow);
		return;
	}
	// Recursive breakdown of && and || into individual conditions so each
	// sub-expression gets its own TrueCondition/FalseCondition edges.
	if (expr.kind == NodeKind.BinaryExpr) {
		const d = expr.data as BinaryExprData;
		if (d.operator == "&&") {
			const preRight = createBranchLabel(state);
			bindCondition(state, d.left, preRight, falseTarget);
			state.currentFlow = finishFlowLabel(state, preRight);
			bindCondition(state, d.right, trueTarget, falseTarget);
			return;
		}
		if (d.operator == "||") {
			const preRight = createBranchLabel(state);
			bindCondition(state, d.left, trueTarget, preRight);
			state.currentFlow = finishFlowLabel(state, preRight);
			bindCondition(state, d.right, trueTarget, falseTarget);
			return;
		}
	}
	// !x: swap branches
	if (expr.kind == NodeKind.UnaryExpr) {
		const d = expr.data as UnaryExprData;
		if (d.unaryOp == "!") {
			bindCondition(state, d.operand, falseTarget, trueTarget);
			return;
		}
	}
	// Leaf condition: bind the expression, then split on True/False edges
	bindExpression(state, expr);
	addAntecedent(trueTarget, createFlowCondition(state, FlowFlag.TrueCondition, state.currentFlow, expr));
	addAntecedent(falseTarget, createFlowCondition(state, FlowFlag.FalseCondition, state.currentFlow, expr));
}

// ===== Tests =====

const testKept: Node[] = [];
const testFlows: FlowNode[] = [];

function bindSource(input: string): Node {
	const pr = parseSource(input, createDefineTable());
	if (!pr.ok) return null as unknown as Node;
	const program = pr.value;
	bindFlowGraph(program, testKept, testFlows);
	return program;
}

// Walk AST and return the first Identifier with the given name, or null.
function findIdent(node: Node | null, name: string): Node | null {
	if (node == null) return null;
	if (node.kind == NodeKind.Identifier) {
		const d = node.data as IdentifierData;
		if (d.name == name) return node;
	}
	let found: Node | null = null;
	match (node.kind) {
		NodeKind.Program => {
			const d = node.data as ProgramData;
			for (const s of d.programStmts) {
				if (found == null) found = findIdent(s, name);
			}
		},
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			for (const s of d.statements) {
				if (found == null) found = findIdent(s, name);
			}
		},
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			if (found == null) found = findIdent(d.condition, name);
			if (found == null) found = findIdent(d.consequent, name);
			if (found == null) found = findIdent(d.alternate, name);
		},
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			if (found == null) found = findIdent(d.whileCondition, name);
			if (found == null) found = findIdent(d.whileBody, name);
		},
		NodeKind.DoWhileStmt => { found = findIdent((node.data as DoWhileStmtData).doBody, name); },
		NodeKind.ForStmt => { found = findIdent((node.data as ForStmtData).forBody, name); },
		NodeKind.ForOfStmt => { found = findIdent((node.data as ForOfStmtData).forOfBody, name); },
		NodeKind.ForInStmt => { found = findIdent((node.data as ForInStmtData).forInBody, name); },
		NodeKind.ExprStmt => {
			const d = node.data as ExprStmtData;
			if (found == null) found = findIdent(d.expr, name);
		},
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			if (found == null) found = findIdent(d.initializer, name);
		},
		NodeKind.ReturnStmt => {
			const d = node.data as ReturnStmtData;
			if (found == null) found = findIdent(d.argument, name);
		},
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			if (found == null) found = findIdent(d.left, name);
			if (found == null) found = findIdent(d.right, name);
		},
		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			if (found == null) found = findIdent(d.callee, name);
			for (const a of d.arguments) {
				if (found == null) found = findIdent(a, name);
			}
		},
		NodeKind.MemberExpr => {
			const d = node.data as MemberExprData;
			if (found == null) found = findIdent(d.object, name);
		},
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			if (found == null) found = findIdent(d.fnBody, name);
		},
		_ => {},
	};
	return found;
}

test "binder attaches flowNode to identifier references" {
	// Each use of `x` should get a flow node pointing to the surrounding flow.
	const program = bindSource("function f(x: number): number { return x; }");
	// Dive into the function body and locate the `x` in `return x;`
	const pd = program.data as ProgramData;
	assert pd.programStmts.length == 1;
	const fn = pd.programStmts[0];
	assert fn.kind == NodeKind.FunctionDecl;
	const fnData = fn.data as FunctionDeclData;
	const xRef = findIdent(fnData.fnBody, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
}

test "binder attaches flowNode inside if condition" {
	// Reference `x` in `if (x > 0) { return x; }` — both uses must have flowNodes.
	const program = bindSource("function f(x: number): number { if (x > 0) { return x; } return 0; }");
	const pd = program.data as ProgramData;
	const fn = pd.programStmts[0];
	const fnData = fn.data as FunctionDeclData;
	const xRef = findIdent(fnData.fnBody, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
}

test "binder marks code after return as unreachable" {
	// After `return`, currentFlow becomes unreachableFlow. A reference in
	// dead code still gets a flowNode, but it points to the unreachable flow.
	const program = bindSource("function f(x: number): number { return x; const y = x; return y; }");
	const pd = program.data as ProgramData;
	const fn = pd.programStmts[0];
	const fnData = fn.data as FunctionDeclData;
	const yRef = findIdent(fnData.fnBody, "y");
	// `y` is referenced in the unreachable `return y`; its flowNode should be
	// the unreachable flow (non-null, Unreachable flag set).
	assert yRef != null;
	assert yRef.flowNode != null;
	assert yRef.flowNode.flags.has(FlowFlag.Unreachable);
}

test "binder binds every loop kind in dead code to the unreachable flow" {
	const loops = [
		"while (n > 0) { g(x); }",
		"do { g(x); } while (n > 0);",
		"for (let i = 0; i < n; i += 1) { g(x); }",
		"for (const k of ks) { g(x); }",
		"for (const k in ks) { g(x); }",
	];
	for (const loop of loops) {
		const program = bindSource("function f(x: number, n: number, ks: number[]): void { return; " + loop + " }");
		const fnData = (program.data as ProgramData).programStmts[0].data as FunctionDeclData;
		const xRef = findIdent(fnData.fnBody, "x");
		assert xRef != null && xRef.flowNode != null;
		assert xRef.flowNode.flags.has(FlowFlag.Unreachable);
	}
}

test "binder splits flow on if condition" {
	// `if (c) a else b`: the `a` reference should be reachable via a
	// TrueCondition flow edge; `b` via FalseCondition.
	const program = bindSource(
		"function f(c: boolean, a: number, b: number): number { if (c) { return a; } return b; }");
	const pd = program.data as ProgramData;
	const fn = pd.programStmts[0];
	const fnData = fn.data as FunctionDeclData;
	const aRef = findIdent(fnData.fnBody, "a");
	const bRef = findIdent(fnData.fnBody, "b");
	assert aRef != null && aRef.flowNode != null;
	assert bRef != null && bRef.flowNode != null;
	// The two references must have distinct flow nodes (one through TrueCondition,
	// one through a BranchLabel joining the post-if paths).
	assert aRef.flowNode != bRef.flowNode;
}

test "binder handles while loop back-edge" {
	// The while body is reachable via a LoopLabel. The loop label's first
	// antecedent must be the pre-loop flow (invariant — critical
	// for Phase 3 fixed-point correctness).
	const program = bindSource(
		"function f(x: number): void { while (x > 0) { const y = x; } }");
	const pd = program.data as ProgramData;
	const fn = pd.programStmts[0];
	const fnData = fn.data as FunctionDeclData;
	// `x` appears three times: in the condition `x > 0`, and in the initializer
	// `const y = x`. The ones inside the loop body must have flow nodes that
	// differ from the pre-loop flow (they go through the LoopLabel + TrueCondition).
	const xRef = findIdent(fnData.fnBody, "x");
	assert xRef != null;
	assert xRef.flowNode != null;
}
