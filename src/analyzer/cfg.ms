// CFG-Based Last-Read Analysis — Mohnen Graph-Free Approach
//
// Matches the standard data flow implementation: linear instruction array with relative offsets.
// No graph data structure — control flow encoded via goto/fork/loop offsets.
//
// Used by DRC injection to determine if a variable use is the last read,
// enabling MOVE instead of COPY. Handles branches, loops, returns.

import { Node, NodeKind, ProgramData, Symbol, BinaryExprData, UnaryExprData, CallExprData, MemberExprData, ArrayAccessData, ObjectLiteralData, ArrayLiteralData, ConditionalExprData, SpreadExprData, NewExprData, UpdateExprData, TypeAssertionData, MoveExprData, HiddenDerefData, HiddenStdConvData, VariableDeclData, ExprStmtData, ReturnStmtData, IfStmtData, WhileStmtData, BlockStmtData, TryCatchStmtData, SwitchStmtData, SwitchCaseData, ThrowStmtData, DoWhileStmtData, ExportDeclData, ForStmtData, ForOfStmtData, BreakStmtData, ContinueStmtData } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { isEagerAssignOp } from "../ast/operators";
import { flowTally } from "../compiler/flows";
import { AliasKind, aliases, getRootSym, isUnionProjection } from "./alias";

import { makeIdentResolved } from "../transform/util";
import { getBody, makeTestSym, attachSymAll } from "./testSupport";

// ===== Data Structures =====

export enum CfgInstrKind {
	CfgGoto,   // unconditional jump (return, break, goto end)
	CfgLoop,   // backward jump (while loop back-edge)
	CfgFork,   // conditional branch (if-else, while condition)
	CfgDef,    // variable definition/assignment
	CfgUse,    // variable read
	CfgViewUse, // read of a view local whose storage includes the root
}

export interface CfgInstr {
	kind: CfgInstrKind;
	dest: int32;       // relative offset for goto/fork/loop
	n: Node;           // original AST node for alias-aware comparison (Phase B)
	root: Symbol | null;          // the variable a def or use belongs to; null on a jump
	hiddenFrom: Symbol[] | null;  // roots whose own read path holds this jump, so it is not on their paths
}

// One graph per function holds the defs and uses of every local, each tagged with its root.
// A query reads only its root's instructions and the jumps, so the graph is built once
// however many locals the function has.
export interface Cfg {
	instrs: CfgInstr[];
	useAt: HashMap<Node, int32>;           // the first use instruction of each read node
	stepsOf: HashMap<Symbol, int32[]>;     // each root's def and use instructions, in order
	nextJump: int32[];                     // the first jump at or after each instruction
	seen: int32[];                         // visit marks, valid when equal to `pass`
	pass: int32;
}

// ===== Builder State =====

interface LoopInfo {
	breakPatches: int32[];
	continuePatches: int32[];
	label: string;         // loop label — labeled break/continue resolve by it
}

interface TryInfo {
	raisePatches: int32[];
}

interface BuildCtx {
	cfg: CfgInstr[];
	viewSourcesOf: ((read: Node) => Node[]) | null;
	loops: LoopInfo[];
	tries: TryInfo[];
	claimed: Symbol[];     // roots whose read path encloses the walk: their own walk stops at that path
}

// ===== Instruction Emitters =====

const nullNode = null as unknown as Node;

function claims(ctx: BuildCtx, root: Symbol): boolean {
	for (const c of ctx.claimed) { if (c == root) return true; }
	return false;
}

function emitStep(ctx: BuildCtx, kind: CfgInstrKind, node: Node, root: Symbol | null): void {
	if (root == null || claims(ctx, root)) return;
	ctx.cfg.push({ kind, dest: 0, n: node, root, hiddenFrom: null });
}

function emitUse(ctx: BuildCtx, node: Node, root: Symbol | null): void {
	emitStep(ctx, CfgInstrKind.CfgUse, node, root);
}

function emitDef(ctx: BuildCtx, node: Node, root: Symbol | null): void {
	emitStep(ctx, CfgInstrKind.CfgDef, node, root);
}

function emitJump(ctx: BuildCtx, kind: CfgInstrKind, dest: int32): int32 {
	const idx = ctx.cfg.length;
	ctx.cfg.push({ kind, dest, n: nullNode, root: null, hiddenFrom: ctx.claimed.length > 0 ? ctx.claimed.slice(0) : null });
	return idx;
}

function emitGoto(ctx: BuildCtx): int32 {
	return emitJump(ctx, CfgInstrKind.CfgGoto, 0);
}

function emitFork(ctx: BuildCtx): int32 {
	return emitJump(ctx, CfgInstrKind.CfgFork, 0);
}

function emitLoop(ctx: BuildCtx, targetIdx: int32): void {
	emitJump(ctx, CfgInstrKind.CfgLoop, targetIdx - ctx.cfg.length);
}

function patchDest(ctx: BuildCtx, instrIdx: int32, targetIdx: int32): void {
	ctx.cfg[instrIdx].dest = targetIdx - instrIdx;
}

function patchAllHere(ctx: BuildCtx, instrIdxs: int32[]): void {
	for (const idx of instrIdxs) { patchDest(ctx, idx, ctx.cfg.length); }
}

function pushLoop(ctx: BuildCtx, label: string): LoopInfo {
	const loopInfo: LoopInfo = { breakPatches: [], continuePatches: [], label };
	ctx.loops.push(loopInfo);
	return loopInfo;
}

function emitRaise(ctx: BuildCtx): void {
	const gotoIdx = emitGoto(ctx);
	if (ctx.tries.length > 0) {
		ctx.tries[ctx.tries.length - 1].raisePatches.push(gotoIdx);
	} else {
		patchDest(ctx, gotoIdx, 99999);
	}
}

function emitCallRaiseEdge(ctx: BuildCtx): void {
	if (ctx.tries.length == 0) return;
	const forkIdx = emitFork(ctx);
	emitRaise(ctx);
	patchDest(ctx, forkIdx, ctx.cfg.length);
}

// A read of a view local is a read of each source's root.
function emitViewUses(ctx: BuildCtx, read: Node): void {
	if (ctx.viewSourcesOf == null) return;
	for (const source of ctx.viewSourcesOf(read)) {
		const root = getRootSym(source);
		if (root != read.resolvedSym) emitStep(ctx, CfgInstrKind.CfgViewUse, source, root);
	}
}

// Walks `node` for every root but `root`, whose own read path ends above it.
function walkClaimed(node: Node | null, root: Symbol | null, ctx: BuildCtx): void {
	if (root == null || claims(ctx, root)) {
		walkExpr(node, ctx);
		return;
	}
	ctx.claimed.push(root);
	walkExpr(node, ctx);
	ctx.claimed.pop();
}

// ===== Expression Walker =====

function walkExpr(node: Node | null, ctx: BuildCtx): void {
	if (node == null) return;

	match (node.kind) {
		NodeKind.Identifier => {
			emitUse(ctx, node, node.resolvedSym);
			emitViewUses(ctx, node);
		},
		// Don't enter inner functions
		NodeKind.FunctionDecl | NodeKind.ArrowFunction | NodeKind.FunctionExpr => {},
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			walkExpr(d.left, ctx);
			walkExpr(d.right, ctx);
		},
		NodeKind.UnaryExpr => {
			walkExpr((node.data as UnaryExprData).operand, ctx);
		},
		NodeKind.UpdateExpr => {
			walkExpr((node.data as UpdateExprData).updateArg, ctx);
		},
		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			walkExpr(d.callee, ctx);
			for (const arg of d.arguments) { walkExpr(arg, ctx); }
			emitCallRaiseEdge(ctx);
		},
		NodeKind.MemberExpr => {
			// Field-level: the root reads the full path and its walk stops here
			// (avoids double-counting bare x when we already recorded x.f)
			const root = getRootSym(node);
			emitUse(ctx, node, root);
			walkClaimed((node.data as MemberExprData).object, root, ctx);
		},
		NodeKind.ArrayAccess => {
			const d = node.data as ArrayAccessData;
			// Field-level: the root reads the full path, then its index (e.g. x[x] edge case)
			const root = getRootSym(node);
			emitUse(ctx, node, root);
			walkClaimed(d.array, root, ctx);
			walkExpr(d.index, ctx);
		},
		NodeKind.ObjectLiteral => {
			for (const p of (node.data as ObjectLiteralData).properties) { walkExpr(p, ctx); }
		},
		NodeKind.ArrayLiteral => {
			for (const e of (node.data as ArrayLiteralData).elements) { walkExpr(e, ctx); }
		},
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			walkExpr(d.ternaryCondition, ctx);
			walkExpr(d.ternaryConsequent, ctx);
			walkExpr(d.ternaryAlternate, ctx);
		},
		NodeKind.SpreadExpr => {
			walkExpr((node.data as SpreadExprData).spreadArg, ctx);
		},
		NodeKind.NewExpr => {
			const d = node.data as NewExprData;
			walkExpr(d.newCallee, ctx);
			for (const a of d.newArguments) { walkExpr(a, ctx); }
			emitCallRaiseEdge(ctx);
		},
		NodeKind.TypeAssertion => {
			walkExpr((node.data as TypeAssertionData).asExpr, ctx);
		},
		NodeKind.MoveExpr => {
			walkExpr((node.data as MoveExprData).moveArg, ctx);
		},
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => {
			// Field-level: the root reads the full path (reference: genUse stores orig node)
			const root = getRootSym(node);
			emitUse(ctx, node, root);
			walkClaimed((node.data as HiddenDerefData).expr, root, ctx);
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			const root = isUnionProjection(node) ? getRootSym(node) : null;
			emitUse(ctx, node, root);
			walkClaimed((node.data as HiddenStdConvData).convExpr, root, ctx);
		},
		// Default: descend via canonical walker so new expression kinds still
		// contribute def/use edges. Function bodies are explicitly skipped
		// above (higher precedence), so inner functions stay isolated.
		_ => { forEachChild(node, (child: Node): void => { walkExpr(child, ctx); }); },
	};
}

// ===== Statement Walker =====
// Walks statements, emitting CFG instructions for control flow + def/use.

function findLoopByLabel(ctx: BuildCtx, label: string): LoopInfo {
	if (label != "") {
		for (let i = ctx.loops.length - 1; i >= 0; i -= 1) {
			if (ctx.loops[i].label == label) return ctx.loops[i];
		}
	}
	return ctx.loops[ctx.loops.length - 1];
}

// The written place's root: the variable itself, or the root of a field or element path.
function writtenRoot(left: Node): Symbol | null {
	if (left.kind == NodeKind.Identifier) return left.resolvedSym;
	if (left.kind == NodeKind.MemberExpr || left.kind == NodeKind.ArrayAccess) return getRootSym(left);
	return null;
}

function walkStmt(node: Node, ctx: BuildCtx): void {
	if (node == null) return;

	match (node.kind) {
		// Don't enter inner functions
		NodeKind.FunctionDecl | NodeKind.ArrowFunction | NodeKind.FunctionExpr => {},
		NodeKind.Program => {
			const d = node.data as ProgramData;
			for (const s of d.programStmts) { walkStmt(s, ctx); }
		},
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			for (const s of d.statements) { walkStmt(s, ctx); }
		},
		NodeKind.ExprStmt => {
			const d = node.data as ExprStmtData;
			// Check for assignment: x = expr (def on LHS, use on RHS)
			if (d.expr != null && d.expr.kind == NodeKind.BinaryExpr) {
				const bd = d.expr.data as BinaryExprData;
				if (isEagerAssignOp(bd.operator)) {
					// RHS first (uses before def)
					walkExpr(bd.right, ctx);
					if (bd.left == null) return;
					// LHS: a def of the written variable or field path; a compound one reads it too
					const root = writtenRoot(bd.left);
					if (bd.operator != "=") emitUse(ctx, bd.left, root);
					emitDef(ctx, bd.left, root);
					// Every other root sees the LHS as reads
					walkClaimed(bd.left, root, ctx);
					return;
				}
			}
			walkExpr(d.expr, ctx);
		},
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			// Initializer first (RHS uses before def)
			walkExpr(d.initializer, ctx);
			if (node.resolvedSym != null) emitDef(ctx, makeIdentResolved(node.resolvedSym, node.location), node.resolvedSym);
		},
		NodeKind.ReturnStmt => {
			walkExpr((node.data as ReturnStmtData).argument, ctx);
			// goto end of CFG (patched to jump past all instructions)
			const gotoIdx = emitGoto(ctx);
			patchDest(ctx, gotoIdx, 99999);  // sentinel: end of CFG
		},
		NodeKind.ThrowStmt => {
			walkExpr((node.data as ThrowStmtData).throwArg, ctx);
			emitRaise(ctx);
		},
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			walkExpr(d.condition, ctx);
			const forkIdx = emitFork(ctx);
			walkStmt(d.consequent, ctx);
			if (d.alternate != null) {
				const gotoIdx = emitGoto(ctx);
				patchDest(ctx, forkIdx, ctx.cfg.length);
				walkStmt(d.alternate, ctx);
				patchDest(ctx, gotoIdx, ctx.cfg.length);
			} else {
				patchDest(ctx, forkIdx, ctx.cfg.length);
			}
		},
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			const condIdx = ctx.cfg.length;
			const loopInfo = pushLoop(ctx, d.whileLabel);
			walkExpr(d.whileCondition, ctx);
			const forkIdx = emitFork(ctx);
			walkStmt(d.whileBody, ctx);
			patchAllHere(ctx, loopInfo.continuePatches);
			emitLoop(ctx, condIdx);
			patchDest(ctx, forkIdx, ctx.cfg.length);
			patchAllHere(ctx, loopInfo.breakPatches);
			ctx.loops.pop();
		},
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			const loopStart = ctx.cfg.length;
			const loopInfo = pushLoop(ctx, d.dwLabel);
			walkStmt(d.doBody, ctx);
			patchAllHere(ctx, loopInfo.continuePatches);
			walkExpr(d.doCondition, ctx);
			const forkIdx = emitFork(ctx);
			patchDest(ctx, forkIdx, loopStart);
			patchAllHere(ctx, loopInfo.breakPatches);
			ctx.loops.pop();
		},
		NodeKind.BreakStmt => {
			if (ctx.loops.length > 0) {
				const gotoIdx = emitGoto(ctx);
				const loop = findLoopByLabel(ctx, (node.data as BreakStmtData).breakLabel);
				loop.breakPatches.push(gotoIdx);
			}
		},
		NodeKind.ContinueStmt => {
			if (ctx.loops.length > 0) {
				const loop = findLoopByLabel(ctx, (node.data as ContinueStmtData).continueLabel);
				loop.continuePatches.push(emitGoto(ctx));
			}
		},
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			const tryInfo: TryInfo = { raisePatches: [] };
			ctx.tries.push(tryInfo);
			walkStmt(d.tryBody, ctx);
			ctx.tries.pop();
			patchAllHere(ctx, tryInfo.raisePatches);
			if (d.catchBody != null) {
				const forkIdx = emitFork(ctx);
				if (node.resolvedSym != null) emitDef(ctx, makeIdentResolved(node.resolvedSym, node.location), node.resolvedSym);
				walkStmt(d.catchBody, ctx);
				patchDest(ctx, forkIdx, ctx.cfg.length);
			}
			walkStmt(d.finallyBody, ctx);
		},
		NodeKind.SwitchStmt => {
			const d = node.data as SwitchStmtData;
			walkExpr(d.switchDisc, ctx);
			for (const c of d.switchCases) {
				for (const t of (c.data as SwitchCaseData).caseTests) { walkExpr(t, ctx); }
			}
			const endings: int32[] = [];
			let defaultStmts: Node[] = [];
			for (const c of d.switchCases) {
				const cd = c.data as SwitchCaseData;
				if (cd.isDefault) {
					defaultStmts = cd.caseStmts;
					continue;
				}
				const forkIdx = emitFork(ctx);
				for (const s of cd.caseStmts) { walkStmt(s, ctx); }
				endings.push(emitGoto(ctx));
				patchDest(ctx, forkIdx, ctx.cfg.length);
			}
			for (const s of defaultStmts) { walkStmt(s, ctx); }
			patchAllHere(ctx, endings);
		},
		NodeKind.ExportDecl => {
			walkStmt((node.data as ExportDeclData).exportedDecl, ctx);
		},
		NodeKind.ForStmt => {
			const d = node.data as ForStmtData;
			walkStmt(d.forInit, ctx);
			const condIdx = ctx.cfg.length;
			const loopInfo = pushLoop(ctx, d.forLabel);
			walkExpr(d.forCondition, ctx);
			const forkIdx = emitFork(ctx);
			walkStmt(d.forBody, ctx);
			patchAllHere(ctx, loopInfo.continuePatches);
			walkStmt(d.forUpdate, ctx);
			emitLoop(ctx, condIdx);
			patchDest(ctx, forkIdx, ctx.cfg.length);
			patchAllHere(ctx, loopInfo.breakPatches);
			ctx.loops.pop();
		},
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			walkExpr(d.forOfIterable, ctx);
			const condIdx = ctx.cfg.length;
			const loopInfo = pushLoop(ctx, d.forOfLabel);
			const forkIdx = emitFork(ctx);
			walkStmt(d.forOfBody, ctx);
			patchAllHere(ctx, loopInfo.continuePatches);
			emitLoop(ctx, condIdx);
			patchDest(ctx, forkIdx, ctx.cfg.length);
			patchAllHere(ctx, loopInfo.breakPatches);
			ctx.loops.pop();
		},
		// Default: for any unknown statement kind, descend via the canonical
		// walker to harvest def/use edges from sub-expressions. CFG control-flow
		// edges (fork/goto/loop) are NOT synthesized for unknown kinds — that's
		// a known degradation, but use tracking remains sound. Post-transform,
		// all known control-flow kinds are listed explicitly above.
		_ => { forEachChild(node, (child: Node): void => { walkExpr(child, ctx); }); },
	};
}

// ===== Public API =====

function isJump(kind: CfgInstrKind): boolean {
	return kind == CfgInstrKind.CfgGoto || kind == CfgInstrKind.CfgLoop || kind == CfgInstrKind.CfgFork;
}

function finalizeCfg(ctx: BuildCtx): Cfg {
	const instrs = ctx.cfg;
	const len = instrs.length;
	const useAt = new HashMap<Node, int32>();
	const stepsOf = new HashMap<Symbol, int32[]>();
	for (let i = 0; i < len; i += 1) {
		const instr = instrs[i];
		// Patch sentinel gotos (99999) to actual end
		if (instr.kind == CfgInstrKind.CfgGoto && i + instr.dest >= 99999) patchDest(ctx, i, len);
		const root = instr.root;
		if (root == null) continue;
		if (instr.kind == CfgInstrKind.CfgUse && !useAt.has(instr.n)) useAt.set(instr.n, i);
		const steps = stepsOf.get(root);
		if (steps == null) stepsOf.set(root, [i]);
		else steps.push(i);
	}
	const nextJump: int32[] = new Array(len + 1);
	nextJump[len] = len;
	for (let i = len - 1; i >= 0; i -= 1) nextJump[i] = isJump(instrs[i].kind) ? i : nextJump[i + 1];
	return { instrs, useAt, stepsOf, nextJump, seen: new Array(len + 1), pass: 0 };
}

function buildCfg(body: Node, viewSourcesOf: ((read: Node) => Node[]) | null = null): Cfg {
	const ctx: BuildCtx = {
		cfg: [],
		viewSourcesOf,
		loops: [],
		tries: [],
		claimed: [],
	};
	walkStmt(body, ctx);
	return finalizeCfg(ctx);
}

// ===== Alias-Aware Last-Read Query (Phase B) =====
// Uses aliases() for field-level comparison.

// The first of `steps` at or after `pc`, or `len`.
function nextStep(steps: int32[], pc: int32, len: int32): int32 {
	let lo = 0;
	let hi = steps.length;
	while (lo < hi) {
		const mid = (lo + hi) >> 1;
		if (steps[mid] < pc) lo = mid + 1;
		else hi = mid;
	}
	return lo < steps.length ? steps[lo] : len;
}

function hidesFrom(instr: CfgInstr, root: Symbol): boolean {
	if (instr.hiddenFrom == null) return false;
	for (const s of instr.hiddenFrom!) { if (s == root) return true; }
	return false;
}

function isLastReadCfgNode(cfg: Cfg, queryNode: Node, countViews: boolean = true): boolean {
	if (queryNode == null) return false;
	const instrs = cfg.instrs;
	const len = instrs.length;

	// Find the use instruction matching this exact node (by identity)
	const j = cfg.useAt.get(queryNode);
	if (j == null) return false;  // use not found — conservative
	const root = instrs[j].root!;
	const steps = cfg.stepsOf.get(root)!;

	// BFS from j+1: explore all forward paths, stopping only at the root's own
	// instructions and at jumps; everything between them belongs to other roots
	const pcs: int32[] = [];
	pcs.push(j + 1);
	cfg.pass += 1;
	const pass = cfg.pass;
	const seen = cfg.seen;

	while (pcs.length > 0) {
		let pc = pcs.pop();

		while (pc >= 0 && pc < len) {
			pc = Math.min(cfg.nextJump[pc], nextStep(steps, pc, len));
			if (pc >= len || seen[pc] == pass) break;
			seen[pc] = pass;

			const instr = instrs[pc];

			if (isJump(instr.kind) && hidesFrom(instr, root)) {
				pc = pc + 1;
			} else if (instr.kind == CfgInstrKind.CfgLoop || instr.kind == CfgInstrKind.CfgGoto) {
				pc = pc + instr.dest;
			} else if (instr.kind == CfgInstrKind.CfgFork) {
				pcs.push(pc + 1);
				pc = pc + instr.dest;
			} else if (instr.kind == CfgInstrKind.CfgUse || (countViews && instr.kind == CfgInstrKind.CfgViewUse)) {
				// Bidirectional alias check: does this other use alias our query?
				if (aliases(instr.n, queryNode) != AliasKind.No || aliases(queryNode, instr.n) != AliasKind.No) {
					return false;  // another aliasing use reachable
				}
				// Non-aliasing use (different field) → safe, continue
				pc = pc + 1;
			} else if (instr.kind == CfgInstrKind.CfgDef) {
				// Check if this def fully overwrites our query location
				if (aliases(instr.n, queryNode) == AliasKind.Yes) {
					break;  // full overwrite → path safe
				} else if (aliases(queryNode, instr.n) != AliasKind.No) {
					return false;  // partial write reads from variable → not safe
				}
				// Def on unrelated path → continue
				pc = pc + 1;
			} else {
				pc = pc + 1;
			}
		}
	}

	return true;
}

// ===== CFG Cache =====

// The graph of the function being processed, built at its first last-read query.
export interface CfgCache {
	cfg: Cfg | null;
	// The graph each root's first query read. A root whose first read is a node the
	// injector rewrote after the newest graph was built gets a graph of the body as it is.
	boundTo: HashMap<Symbol, Cfg>;
	builds: int32;
}

export function createCfgCache(): CfgCache {
	return { cfg: null, boundTo: new HashMap<Symbol, Cfg>(), builds: 0 };
}

export function clearCfgCache(cache: CfgCache): void {
	cache.cfg = null;
	cache.boundTo = new HashMap<Symbol, Cfg>();
}

function readsAt(cfg: Cfg, root: Symbol, queryNode: Node): boolean {
	const j = cfg.useAt.get(queryNode);
	return j != null && cfg.instrs[j].root == root;
}

function graphOf(rootSym: Symbol, queryNode: Node, funcBody: Node, cache: CfgCache, viewSourcesOf: ((read: Node) => Node[]) | null): Cfg {
	const bound = cache.boundTo.get(rootSym);
	if (bound != null) return bound;
	if (cache.cfg == null || !readsAt(cache.cfg!, rootSym, queryNode)) {
		cache.cfg = buildCfg(funcBody, viewSourcesOf);
		cache.builds += 1;
		flowTally("cfg.build", 1);
		flowTally("cfg.buildInstrs", cache.cfg!.instrs.length);
	}
	cache.boundTo.set(rootSym, cache.cfg!);
	return cache.cfg!;
}

export function isLastReadCfgNodeCached(rootSym: Symbol, queryNode: Node, funcBody: Node, cache: CfgCache, viewSourcesOf: ((read: Node) => Node[]) | null = null, countViews: boolean = false): boolean {
	if (rootSym == null || queryNode == null || funcBody == null) return false;
	flowTally("cfg.query", 1);
	const cfg = graphOf(rootSym, queryNode, funcBody, cache, viewSourcesOf);
	if (!readsAt(cfg, rootSym, queryNode)) {
		flowTally("cfg.miss", 1);
		return false;
	}
	return isLastReadCfgNode(cfg, queryNode, countViews);
}

// ===== Test Helpers =====

function buildCfgForName(body: Node, name: string): Cfg {
	const sym = makeTestSym(name);
	attachSymAll(body, name, sym);
	return buildCfg(body);
}

function countKind(code: string, vn: string, kind: CfgInstrKind): int32 {
	const body = getBody(code);
	if (body == null) return 0;
	const cfg = buildCfgForName(body, vn);
	let count = 0;
	for (const instr of cfg.instrs) {
		if (instr.kind == kind) count = count + 1;
	}
	return count;
}

function findFirstUse(cfg: Cfg): CfgInstr {
	for (const instr of cfg.instrs) {
		if (instr.kind == CfgInstrKind.CfgUse) return instr;
	}
	return null as unknown as CfgInstr;
}

function findLastUse(cfg: Cfg): CfgInstr {
	let last: CfgInstr = null as unknown as CfgInstr;
	for (const instr of cfg.instrs) {
		if (instr.kind == CfgInstrKind.CfgUse) last = instr;
	}
	return last;
}

// ===== Tests =====
test "simple use" {
	const vn = "a";
	const ts = "const a = 1; foo(a);";
	assert countKind(ts, vn, CfgInstrKind.CfgUse) == 1;
	assert countKind(ts, vn, CfgInstrKind.CfgDef) == 1;
}

test "multiple uses" {
	const vn = "a";
	const ts = "const a = 1; foo(a); bar(a);";
	assert countKind(ts, vn, CfgInstrKind.CfgUse) == 2;
}

test "assignment is def" {
	const vn = "a";
	const ts = "let a = 1; a = 2;";
	assert countKind(ts, vn, CfgInstrKind.CfgDef) == 2;
}

test "if-else has fork" {
	const vn = "x";
	const ts = "if (c) { foo(x); } else { bar(x); }";
	assert countKind(ts, vn, CfgInstrKind.CfgFork) == 1;
}

test "while has fork and loop" {
	const vn = "x";
	const ts = "while (c) { foo(x); }";
	assert countKind(ts, vn, CfgInstrKind.CfgFork) == 1;
	assert countKind(ts, vn, CfgInstrKind.CfgLoop) == 1;
}

test "return has goto" {
	const vn = "x";
	const ts = "foo(x); return x;";
	assert countKind(ts, vn, CfgInstrKind.CfgGoto) == 1;
}

test "function boundary stops" {
	const vn = "x";
	const ts = "const x = 1; function f() { return x; }";
	assert countKind(ts, vn, CfgInstrKind.CfgUse) == 0;
	assert countKind(ts, vn, CfgInstrKind.CfgDef) == 1;
}

test "last stmt is last read" {
	const ts = "const a = 1; const b = a;";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "a");
	const use = findLastUse(cfg);
	assert isLastReadCfgNode(cfg, use.n);
}

test "not last when used after" {
	const ts = "const a = 1; const b = a; const c = a;";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "a");
	const use = findFirstUse(cfg);
	assert !isLastReadCfgNode(cfg, use.n);
}

test "branch merge: both branches consume" {
	// KEY TEST: x used in both branches, not after → last read before if
	const ts = "const x = getValue(); if (c) { use(x); } else { other(x); }";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "x");
	assert countKind(ts, "x", CfgInstrKind.CfgUse) == 2;
	const use = findFirstUse(cfg);
	assert isLastReadCfgNode(cfg, use.n);
}

test "branch merge: used after if is not last read" {
	const ts = "const x = getValue(); if (c) { use(x); } else { other(x); } final(x);";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "x");
	const use = findFirstUse(cfg);
	assert !isLastReadCfgNode(cfg, use.n);
}

test "def in one branch makes other last-read" {
	// x is used in if-branch, then reassigned in else-branch
	const ts = "let x = 1; if (c) { use(x); } else { x = 2; } foo(x);";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "x");
	// The use in use(x) in the if-branch: foo(x) follows on that path → not last read
	const use = findFirstUse(cfg);
	assert !isLastReadCfgNode(cfg, use.n);
}

function firstUseIsLastRead(code: string, name: string): boolean {
	const body = getBody(code);
	if (body == null) throw new Error(`parse failed: ${code}`);
	const cfg = buildCfgForName(body, name);
	return isLastReadCfgNode(cfg, findFirstUse(cfg).n);
}

test "a def in one switch case does not end the path through a later case" {
	assert !firstUseIsLastRead("let x = 1; const y = x; switch (k) { case 1: x = 2; case 2: use(x); }", "x");
	assert !firstUseIsLastRead("let x = 1; const y = x; switch (k) { case 1: x = 2; default: use(x); }", "x");
	assert !firstUseIsLastRead("let x = 1; const y = x; switch (k) { default: use(x); case 1: x = 2; }", "x");
	assert firstUseIsLastRead("let x = 1; const y = x; switch (k) { case 1: x = 2; default: x = 3; }", "x");
}

test "a throw inside try reaches the catch" {
	assert !firstUseIsLastRead("let x = 1; try { const y = x; throw e; } catch (e) { use(x); }", "x");
	assert !firstUseIsLastRead("let x = 1; try { try { const y = x; throw e; } finally { } } catch (e) { use(x); }", "x");
	assert firstUseIsLastRead("let x = 1; try { const y = x; throw e; } catch (e) { x = 2; }", "x");
}

test "a call inside try forks to the catch before a later def" {
	assert !firstUseIsLastRead("let x = 1; try { const y = x; boom(); x = 2; } catch (e) { use(x); }", "x");
	assert !firstUseIsLastRead("let x = 1; try { const y = x; const z = new Box(); x = 2; } catch (e) { use(x); }", "x");
	assert firstUseIsLastRead("let x = 1; const y = x; boom(); x = 2; try { } catch (e) { use(x); }", "x");
}

test "continue goes through the loop condition or update" {
	assert !firstUseIsLastRead("let x = 1; do { x = 2; const y = x; if (c) { continue; } x = 3; } while (x > 0);", "x");
	assert !firstUseIsLastRead("let x = 1; for (let i = 0; i < n; i = x) { x = 2; const y = x; if (c) { continue; } x = 3; }", "x");
}

test "return terminates path" {
	// After return, outer scope is unreachable on this path
	const ts = "const x = 1; if (c) { return x; } foo(x);";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "x");
	// The first use (return x) is last read on its path because return terminates
	const use = findFirstUse(cfg);
	assert isLastReadCfgNode(cfg, use.n);
}

test "loop use is not last read" {
	// x used in loop body — loop repeats → not last read
	const ts = "const x = 1; while (c) { use(x); }";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const cfg = buildCfgForName(body, "x");
	const use = findFirstUse(cfg);
	assert !isLastReadCfgNode(cfg, use.n);
}

test "a catch binding is defined afresh each time its handler runs" {
	assert firstUseIsLastRead("while (c) { try { boom(); } catch (e) { use(e); } }", "e");
	assert firstUseIsLastRead("for (const k of ks) { try { boom(); } catch (e) { use(e); } }", "e");
	assert !firstUseIsLastRead("while (c) { try { boom(); } catch (e) { use(e); use(e); } }", "e");
}

// ===== Field-Level Tests (Phase B: alias-aware BFS) =====

test "field-level: x.b last-read when only x.a used later" {
	const ts = "foo(x.b); bar(x.a);";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const symX = makeTestSym("x");
	attachSymAll(body, "x", symX);
	const cfg = buildCfg(body);
	// Find the x.b use node (first arg of first call)
	const d = (body.data as ProgramData).programStmts;
	const firstArg = ((d[0].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	assert isLastReadCfgNode(cfg, firstArg);  // x.b IS last-read (x.a is different field)
}

test "field-level: x.f last-read when x is redeclared each loop iteration" {
	const ts = "while (c) { const x = mk(); foo(x.f); }";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const symX = makeTestSym("x");
	attachSymAll(body, "x", symX);
	const cfg = buildCfg(body);
	const d = (body.data as ProgramData).programStmts;
	const loopBody = (d[0].data as WhileStmtData).whileBody;
	const stmts = (loopBody.data as BlockStmtData).statements;
	const arg = ((stmts[1].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	assert isLastReadCfgNode(cfg, arg);
}

test "field-level: x.a not last-read when x.a used again" {
	const ts = "foo(x.a); bar(x.a);";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const symX = makeTestSym("x");
	attachSymAll(body, "x", symX);
	const cfg = buildCfg(body);
	const d = (body.data as ProgramData).programStmts;
	const firstArg = ((d[0].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	assert !isLastReadCfgNode(cfg, firstArg);  // x.a NOT last-read (used again)
}

test "field-level: x.a not last-read when whole x used later" {
	const ts = "foo(x.a); bar(x);";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const symX = makeTestSym("x");
	attachSymAll(body, "x", symX);
	const cfg = buildCfg(body);
	const d = (body.data as ProgramData).programStmts;
	const firstArg = ((d[0].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	assert !isLastReadCfgNode(cfg, firstArg);  // x.a NOT last-read (x contains x.a)
}

test "field-level: x.f last-read when x.g assigned later" {
	const ts = "foo(x.f); x.g = 1;";
	const body = getBody(ts);
	if (body == null) { assert false; return; }
	const symX = makeTestSym("x");
	attachSymAll(body, "x", symX);
	const cfg = buildCfg(body);
	const d = (body.data as ProgramData).programStmts;
	const firstArg = ((d[0].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	assert isLastReadCfgNode(cfg, firstArg);  // x.f IS last-read (x.g def doesn't alias x.f)
}

test "two variables spelled alike each get their own cached CFG" {
	const body = getBody("{ const x = mk(); foo(x); } { const x = mk(); bar(x); }");
	if (body == null) { assert false; return; }
	const stmts = (body.data as ProgramData).programStmts;
	const symA = makeTestSym("x");
	const symB = makeTestSym("x");
	attachSymAll(stmts[0], "x", symA);
	attachSymAll(stmts[1], "x", symB);
	const argA = (((stmts[0].data as BlockStmtData).statements[1].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	const argB = (((stmts[1].data as BlockStmtData).statements[1].data as ExprStmtData).expr.data as CallExprData).arguments[0];
	const cache = createCfgCache();
	assert isLastReadCfgNodeCached(symA, argA, body, cache);
	assert isLastReadCfgNodeCached(symB, argB, body, cache);
}

function firstMatching(n: Node, test: (n: Node) => boolean): Node | null {
	if (test(n)) return n;
	let found: Node | null = null;
	forEachChild(n, (c: Node): void => { if (found == null) found = firstMatching(c, test); });
	return found;
}

function movesLastWithView(code: string, countViews: boolean): boolean {
	const body = getBody(code);
	if (body == null) throw new Error("test input does not parse: " + code);
	const symNames = makeTestSym("names");
	const symView = makeTestSym("s");
	attachSymAll(body, "names", symNames);
	attachSymAll(body, "s", symView);
	const source = firstMatching(body, (n: Node): boolean => n.kind == NodeKind.Identifier && n.resolvedSym === symNames)!;
	const query = firstMatching(body, (n: Node): boolean => n.kind == NodeKind.ArrayAccess)!;
	const viewSourcesOf = (read: Node): Node[] => read.resolvedSym === symView ? [source] : [];
	const cfg = buildCfg(body, viewSourcesOf);
	return isLastReadCfgNode(cfg, query, countViews);
}

test "a view read after the move blocks it, a view read before does not" {
	assert !movesLastWithView("const t = names; keep(names[0]); use(s);", true);
	assert movesLastWithView("const t = names; keep(names[0]); use(s);", false);
	assert movesLastWithView("const t = names; use(s); keep(names[0]);", true);
}

test "a view read in only one branch after the move blocks it" {
	assert !movesLastWithView("const t = names; keep(names[0]); if (c) { use(s); }", true);
}

test "a view read in the other branch of the move does not block it" {
	assert movesLastWithView("const t = names; if (c) { keep(names[0]); } else { use(s); }", true);
}

test "a view read before the move in a loop that redeclares the root does not block it" {
	assert movesLastWithView("while (c) { const names = mk(); const t = names; use(s); keep(names[0]); }", true);
}

function cfgBuilds(cache: CfgCache): int32 {
	return cache.builds;
}

function useOf(stmt: Node): Node {
	return ((stmt.data as ExprStmtData).expr.data as CallExprData).arguments[0];
}

test "one graph answers the last read of every local of a function" {
	const body = getBody("const a = mk(); const b = mk(); const c = mk(); use(a); use(b); use(c);");
	if (body == null) { assert false; return; }
	const stmts = (body.data as ProgramData).programStmts;
	const cache = createCfgCache();
	const names = ["a", "b", "c"];
	const syms: Symbol[] = [];
	for (const name of names) {
		syms.push(makeTestSym(name));
		attachSymAll(body, name, syms[syms.length - 1]);
	}
	for (let i = 0; i < names.length; i += 1) {
		assert isLastReadCfgNodeCached(syms[i], useOf(stmts[3 + i]), body, cache);
	}
	assert cfgBuilds(cache) == 1;
}

test "a field path is one read of its root and leaves its index reads to their own roots" {
	const body = getBody("keep(x.a[i].b); keep(x.c); use(i);");
	if (body == null) { assert false; return; }
	const symX = makeTestSym("x");
	const symI = makeTestSym("i");
	attachSymAll(body, "x", symX);
	attachSymAll(body, "i", symI);
	const path = firstMatching(body, (n: Node): boolean => n.kind == NodeKind.MemberExpr)!;
	const index = firstMatching(body, (n: Node): boolean => n.kind == NodeKind.Identifier && n.resolvedSym === symI)!;
	const cache = createCfgCache();
	assert isLastReadCfgNodeCached(symX, path, body, cache);
	assert !isLastReadCfgNodeCached(symI, index, body, cache);
	assert !isLastReadCfgNodeCached(symI, path, body, cache);
	assert cfgBuilds(cache) == 1;
}

test "a read the injector adds after the graph was built gets a graph of the body as it is" {
	const body = getBody("const a = mk(); use(a); use(b);");
	if (body == null) { assert false; return; }
	const stmts = (body.data as ProgramData).programStmts;
	const symA = makeTestSym("a");
	attachSymAll(body, "a", symA);
	const cache = createCfgCache();
	assert isLastReadCfgNodeCached(symA, useOf(stmts[1]), body, cache);
	const symB = makeTestSym("b");
	attachSymAll(body, "b", symB);
	assert isLastReadCfgNodeCached(symB, useOf(stmts[2]), body, cache);
	assert isLastReadCfgNodeCached(symA, useOf(stmts[1]), body, cache);
	assert cfgBuilds(cache) == 2;
}
