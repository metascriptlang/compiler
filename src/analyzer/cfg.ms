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
}

export interface Cfg {
	instrs: CfgInstr[];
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
	rootSym: Symbol;
	viewSourcesOf: ((read: Node) => Node[]) | null;
	loops: LoopInfo[];
	tries: TryInfo[];
}

// ===== Instruction Emitters =====

const nullNode = null as unknown as Node;

function emitUse(ctx: BuildCtx, node: Node): void {
	const instr: CfgInstr = { kind: CfgInstrKind.CfgUse, dest: 0, n: node };
	ctx.cfg.push(instr);
}

function emitViewUse(ctx: BuildCtx, source: Node): void {
	ctx.cfg.push({ kind: CfgInstrKind.CfgViewUse, dest: 0, n: source });
}

function emitDef(ctx: BuildCtx, node: Node): void {
	const instr: CfgInstr = { kind: CfgInstrKind.CfgDef, dest: 0, n: node };
	ctx.cfg.push(instr);
}

function emitGoto(ctx: BuildCtx): int32 {
	const idx = ctx.cfg.length;
	const instr: CfgInstr = { kind: CfgInstrKind.CfgGoto, dest: 0, n: nullNode };
	ctx.cfg.push(instr);
	return idx;
}

function emitFork(ctx: BuildCtx): int32 {
	const idx = ctx.cfg.length;
	const instr: CfgInstr = { kind: CfgInstrKind.CfgFork, dest: 0, n: nullNode };
	ctx.cfg.push(instr);
	return idx;
}

function emitLoop(ctx: BuildCtx, targetIdx: int32): void {
	const idx = ctx.cfg.length;
	const offset = targetIdx - idx;
	const instr: CfgInstr = { kind: CfgInstrKind.CfgLoop, dest: offset, n: nullNode };
	ctx.cfg.push(instr);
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

// ===== Root matching helper =====

function matchesRoot(node: Node, ctx: BuildCtx): boolean {
	const root = getRootSym(node);
	return root != null && root == ctx.rootSym;
}

function isTrackedIdent(node: Node, ctx: BuildCtx): boolean {
	return node.kind == NodeKind.Identifier && node.resolvedSym == ctx.rootSym;
}

// ===== Expression Walker =====

function walkExpr(node: Node | null, ctx: BuildCtx): void {
	if (node == null) return;

	match (node.kind) {
		NodeKind.Identifier => {
			if (isTrackedIdent(node, ctx)) {
				emitUse(ctx, node);
			} else if (ctx.viewSourcesOf != null) {
				for (const source of ctx.viewSourcesOf(node)) {
					if (matchesRoot(source, ctx)) emitViewUse(ctx, source);
				}
			}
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
			// Field-level: if root matches, emit use for full path and don't descend
			// (avoids double-counting bare x when we already recorded x.f)
			if (matchesRoot(node, ctx)) {
				emitUse(ctx, node);
			} else {
				walkExpr((node.data as MemberExprData).object, ctx);
			}
		},
		NodeKind.ArrayAccess => {
			const d = node.data as ArrayAccessData;
			// Field-level: if root matches, emit use for full path
			if (matchesRoot(node, ctx)) {
				emitUse(ctx, node);
				// Still walk index for sub-expression uses (e.g. x[x] edge case)
				walkExpr(d.index, ctx);
			} else {
				walkExpr(d.array, ctx);
				walkExpr(d.index, ctx);
			}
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
			// Field-level: if root matches, emit use for full path (reference: genUse stores orig node)
			if (matchesRoot(node, ctx)) {
				emitUse(ctx, node);
			} else {
				walkExpr((node.data as HiddenDerefData).expr, ctx);
			}
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			if (isUnionProjection(node) && matchesRoot(node, ctx)) {
				emitUse(ctx, node);
			} else {
				walkExpr((node.data as HiddenStdConvData).convExpr, ctx);
			}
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
					// LHS: check if it's a direct identifier or field path to our var
					if (bd.left != null && bd.left.kind == NodeKind.Identifier) {
						if (isTrackedIdent(bd.left, ctx)) {
							if (bd.operator == "=") {
								emitDef(ctx, bd.left);
							} else {
								// Compound: read + write
								emitUse(ctx, bd.left);
								emitDef(ctx, bd.left);
							}
							return;
						}
					} else if (bd.left != null &&
							(bd.left.kind == NodeKind.MemberExpr || bd.left.kind == NodeKind.ArrayAccess)) {
						// Field-level: x.f = expr or x[i] = expr → def on the field path
						if (matchesRoot(bd.left, ctx)) {
							if (bd.operator == "=") {
								emitDef(ctx, bd.left);
							} else {
								emitUse(ctx, bd.left);
								emitDef(ctx, bd.left);
							}
							return;
						}
					}
					// LHS is not our var — walk both sides for uses
					walkExpr(bd.left, ctx);
					return;
				}
			}
			walkExpr(d.expr, ctx);
		},
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			// Initializer first (RHS uses before def)
			walkExpr(d.initializer, ctx);
			if (node.resolvedSym == ctx.rootSym) {
				emitDef(ctx, makeIdentResolved(ctx.rootSym, node.location));
			}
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
				if (node.resolvedSym == ctx.rootSym) emitDef(ctx, makeIdentResolved(ctx.rootSym, node.location));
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

function finalizeCfg(ctx: BuildCtx): Cfg {
	// Patch sentinel gotos (99999) to actual end
	const endIdx = ctx.cfg.length;
	for (let i = 0; i < ctx.cfg.length; i += 1) {
		if (ctx.cfg[i].kind == CfgInstrKind.CfgGoto) {
			const target = i + ctx.cfg[i].dest;
			if (target >= 99999) {
				patchDest(ctx, i, endIdx);
			}
		}
	}
	return { instrs: ctx.cfg };
}

function buildCfgForSym(body: Node, rootSym: Symbol, viewSourcesOf: ((read: Node) => Node[]) | null = null): Cfg {
	const ctx: BuildCtx = {
		cfg: [],
		rootSym,
		viewSourcesOf,
		loops: [],
		tries: [],
	};
	walkStmt(body, ctx);
	return finalizeCfg(ctx);
}

// ===== Alias-Aware Last-Read Query (Phase B) =====
// Uses aliases() for field-level comparison.

function isLastReadCfgNode(cfg: Cfg, queryNode: Node, countViews: boolean = true): boolean {
	if (queryNode == null) return false;
	const instrs = cfg.instrs;
	const len = instrs.length;

	// Find the use instruction matching this exact node (by identity)
	let j = 0;
	while (j < len) {
		const instr = instrs[j];
		if (instr.kind == CfgInstrKind.CfgUse && instr.n == queryNode) break;
		j = j + 1;
	}
	if (j >= len) return false;  // use not found — conservative

	// BFS from j+1: explore all forward paths
	const pcs: int32[] = [];
	pcs.push(j + 1);
	const visited: int32[] = new Array(len + 1);

	while (pcs.length > 0) {
		let pc = pcs.pop();

		while (pc >= 0 && pc < len) {
			if (visited[pc] == 1) break;
			visited[pc] = 1;

			const instr = instrs[pc];

			if (instr.kind == CfgInstrKind.CfgLoop) {
				const target = pc + instr.dest;
				if (target >= 0 && target < len && visited[target] == 0) {
					pc = target;
				} else {
					break;
				}
			} else if (instr.kind == CfgInstrKind.CfgGoto) {
				pc = pc + instr.dest;
			} else if (instr.kind == CfgInstrKind.CfgFork) {
				const fallthrough = pc + 1;
				if (fallthrough < len && visited[fallthrough] == 0) {
					pcs.push(fallthrough);
				}
				pc = pc + instr.dest;
			} else if (instr.kind == CfgInstrKind.CfgUse || (countViews && instr.kind == CfgInstrKind.CfgViewUse)) {
				// Bidirectional alias check: does this other use alias our query?
				if (instr.n != null) {
					if (aliases(instr.n, queryNode) != AliasKind.No || aliases(queryNode, instr.n) != AliasKind.No) {
						return false;  // another aliasing use reachable
					}
				}
				// Non-aliasing use (different field) → safe, continue
				pc = pc + 1;
			} else if (instr.kind == CfgInstrKind.CfgDef) {
				// Check if this def fully overwrites our query location
				if (instr.n != null) {
					if (aliases(instr.n, queryNode) == AliasKind.Yes) {
						break;  // full overwrite → path safe
					} else if (aliases(queryNode, instr.n) != AliasKind.No) {
						return false;  // partial write reads from variable → not safe
					}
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

export interface CfgCacheEntry {
	sym: Symbol;
	cfg: Cfg;
}

export interface CfgCache {
	entries: CfgCacheEntry[];
}

export function createCfgCache(): CfgCache {
	return { entries: [] };
}

export function clearCfgCache(cache: CfgCache): void {
	while (cache.entries.length > 0) {
		cache.entries.pop();
	}
}


function getCachedCfg(cache: CfgCache, rootSym: Symbol): Cfg {
	let scanned = 0;
	for (const entry of cache.entries) {
		scanned += 1;
		if (entry.sym == rootSym) {
			flowTally("cfg.cacheScan", scanned);
			return entry.cfg;
		}
	}
	flowTally("cfg.cacheScan", scanned);
	return null as unknown as Cfg;
}

export function isLastReadCfgNodeCached(rootSym: Symbol, queryNode: Node, funcBody: Node, cache: CfgCache, viewSourcesOf: ((read: Node) => Node[]) | null = null, countViews: boolean = false): boolean {
	if (rootSym == null || queryNode == null || funcBody == null) return false;
	let cfg = getCachedCfg(cache, rootSym);
	flowTally("cfg.query", 1);
	if (cfg == null) {
		cfg = buildCfgForSym(funcBody, rootSym, viewSourcesOf);
		flowTally("cfg.build", 1);
		flowTally("cfg.buildInstrs", cfg.instrs.length);
		const entry: CfgCacheEntry = { sym: rootSym, cfg };
		cache.entries.push(entry);
	}
	return isLastReadCfgNode(cfg, queryNode, countViews);
}

// ===== Test Helpers =====

function buildCfgForName(body: Node, name: string): Cfg {
	const sym = makeTestSym(name);
	attachSymAll(body, name, sym);
	return buildCfgForSym(body, sym);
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
	const cfg = buildCfgForSym(body, symX);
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
	const cfg = buildCfgForSym(body, symX);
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
	const cfg = buildCfgForSym(body, symX);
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
	const cfg = buildCfgForSym(body, symX);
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
	const cfg = buildCfgForSym(body, symX);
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
	const cfg = buildCfgForSym(body, symNames, viewSourcesOf);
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
