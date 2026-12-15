import { Node, NodeFlag, NodeKind, Symbol, SymbolKind, Type, TypeKind, CallingConvention, ProgramData, ExportDeclData, DecoratedDeclData, FunctionDeclData, BinaryExprData, CallExprData, MemberExprData, ObjectLiteralData, ArrayLiteralData } from "../ast/node";
import { Visit, anyDescendant, forEachChild } from "../ast/visitor";
import { RoutineFlag, hasFlag, routineFlagSet, SymbolFlag } from "../checker/symbol";
import { DispatchRegistry, dispatchEntryFor, dispatchOverrideTable } from "../checker/context";
import { calledRoutine, calledRoutineType } from "../checker/effects";
import { forEachNodeRunBeforeAnyExit } from "../checker/everyExit";
import { callMayRaise, newMayRaise, scopedKey, unitRowKey, unitKeyed, freshUnitKeys } from "../checker/raises";
import { UnitKeys } from "../checker/raisesState";
import { boundElement, createSink, getElementType, isUncountedElement } from "../checker/types";
import { TransformContext } from "../transform/context";
import { classifyType } from "./classify";
import { enterLowerReads, lowerOracleOn, lowerRowsOn, lowerReadsOn, settleFromRows, lowerSymKey, recordLowerRead, recordUnitFacts, captureCalleeKeys, replayCalleeSinkFormals } from "../compiler/transam/lowerReads";
import { isGeneratorBody, isPtrField } from "./inject";
import { opKeysOfSyms } from "../codegen/c/types";
import { flowStart, flowStop } from "../compiler/flows";

class Routine {
	decl: Node | null;
	sym: Symbol;
	ctx: TransformContext;
	at: int32;
	open: boolean;
	heldByDispatch: boolean;
	inferred: boolean[];
}

class SinkRows {
	byType: HashMap<Type, Routine> = new HashMap<Type, Routine>();
	home: HashMap<Symbol, int32> = new HashMap<Symbol, int32>();
	sharedType: HashMap<string, string> = new HashMap<string, string>();
	unit: int32 = 0;
	edges: string[] = [];
	edgeHits: boolean[] = [];
}

// A unit whose tree this build holds unchanged, standing in the walk by the sink rows and sink reads its stored unit holds; `syms` are the symbols its rows can name.
export class StoodSinks {
	rows: string[] = [];
	reads: string[] = [];
	keys: UnitKeys = new UnitKeys();
}

// What a build that stands units by their rows changed, so the oracle can put the walk's starting state back: each formal made a sink.
export class SinkUndo {
	lists: Unowned<Type>[][] = [];
	at: int32[] = [];
	was: Unowned<Type>[] = [];
	products: string[] = [];
	stoodReads: string[] = [];
	routines: HashMap<string, Symbol> = new HashMap<string, Symbol>();
}

export function undoSinks(u: SinkUndo): void {
	for (let k = u.lists.length - 1; k >= 0; k -= 1) u.lists[k][u.at[k]] = u.was[k];
}


// A row names one of the unit's own routines, locals or instances, or a top-level routine of another unit, as that unit's tree declares it.
function stoodSym(u: UnitKeys, unit: int32, key: string): Symbol {
	const sym = unitKeyed(u, key);
	if (sym == null) throw new Error(`internal: the stored sink rows of unit ${unit} name '${key}', which its stage-T unit does not hold`);
	return sym;
}

function routineDecl(stmt: Node): Node | null {
	if (stmt.kind == NodeKind.ExportDecl) return routineDecl((stmt.data as ExportDeclData).exportedDecl);
	if (stmt.kind == NodeKind.DecoratedDecl) return routineDecl((stmt.data as DecoratedDeclData).decoratedNode);
	return stmt.kind == NodeKind.FunctionDecl ? stmt : null;
}

function inferableAlone(decl: Node): boolean {
	const d = decl.data as FunctionDeclData;
	const sym = decl.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Function || d.fnBody == null || d.fnBody.kind != NodeKind.BlockStmt) return false;
	const flags = routineFlagSet(d.fnFlags);
	if (flags.has(RoutineFlag.Generic) || flags.has(RoutineFlag.Extern)) return false;
	if (sym.overloads.length > 0 || sym.overloadIdx != 0 || sym.exportName != "" || sym.nativeName != "") return false;
	if (hasFlag(sym, SymbolFlag.ImportC) || hasFlag(sym, SymbolFlag.GeneratedOp) || hasFlag(sym, SymbolFlag.OverloadSig) || hasFlag(sym, SymbolFlag.Borrow) || hasFlag(sym, SymbolFlag.CompileTime)) return false;
	if (sym.instantiatedFrom != null) return false;
	if (hasFlag(sym, SymbolFlag.Forward) || hasFlag(sym, SymbolFlag.WasForwarded) || hasFlag(sym, SymbolFlag.Async)) return false;
	const t = sym.symbolType;
	if (t == null || t.kind != TypeKind.Function || t.callConv == CallingConvention.CcInline || isGeneratorBody(d.fnBody)) return false;
	return decl.paramSyms != null && decl.paramSyms.length == t.typeChildren.length;
}

function dispatchHolds(sym: Symbol, overriding: HashSet<Symbol>, ctx: TransformContext): boolean {
	if (overriding.has(sym)) return true;
	const entry = dispatchEntryFor(ctx.checkerCtx.dispatchRegistry, sym);
	return entry != null && entry.overloaded;
}

function noteObserved(n: Node, candidates: HashSet<Symbol> | null, observed: HashSet<Symbol>): void {
	if (n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.ExportDecl || n.kind == NodeKind.DecoratedDecl) {
		forEachChild(n, (c: Node): void => noteObserved(c, candidates, observed));
		return;
	}
	if (n.kind == NodeKind.CallExpr) {
		const d = n.data as CallExprData;
		const callee = d.callee;
		if (callee.kind == NodeKind.MemberExpr) noteObserved((callee.data as MemberExprData).object, candidates, observed);
		else if (callee.kind != NodeKind.Identifier) noteObserved(callee, candidates, observed);
		for (const a of d.arguments) noteObserved(a, candidates, observed);
		return;
	}
	if (n.resolvedSym != null && (candidates == null ? n.resolvedSym.symbolKind == SymbolKind.Function : candidates.has(n.resolvedSym))) observed.add(n.resolvedSym);
	forEachChild(n, (c: Node): void => noteObserved(c, candidates, observed));
}

function paramIndex(arg: Node, params: Symbol[]): int32 {
	if (arg == null || arg.kind != NodeKind.Identifier || arg.resolvedSym == null) return -1;
	return params.indexOf(arg.resolvedSym) as int32;
}

function isLocalOfFrame(target: Node): boolean {
	const sym = target.resolvedSym;
	if (target.kind != NodeKind.Identifier || sym == null) return false;
	if (sym.symbolKind == SymbolKind.Parameter) return true;
	return (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Temp)
		&& !hasFlag(sym, SymbolFlag.Global) && !hasFlag(sym, SymbolFlag.StaticLocal);
}

function countedSlot(t: Type | null, ctx: TransformContext): boolean {
	return t != null && classifyType(t, ctx).needsCleanup;
}

function noteSinkEdge(rows: SinkRows, call: Node, called: Type, i: int32, at: int32, hits: boolean[]): void {
	const d = call.data as CallExprData;
	const formals = called.typeChildren;
	const sinkNow = formals[i].kind == TypeKind.Sink;
	if (sinkNow && isUncountedElement(boundElement(formals, i, d.arguments, null, d.callee))) return;
	const sym = calledRoutine(call) ?? call.resolvedSym;
	const callee = rows.byType.get(called);
	if (callee != null && sym == null) throw new Error(`internal: sink rows: a function value called in unit ${rows.unit} has the type of '${callee.sym.name}'`);
	if (sinkNow && (callee == null || !callee.inferred[i])) {
		hits[at] = true;
		return;
	}
	if (sinkNow) rows.edgeHits[at] = true;
	if (sym == null || formals[i].kind == TypeKind.GenericParam) return;
	const key = unitRowKey(sym, rows.unit, rows.home.get(sym) ?? -1, "sink");
	if (callee != null && callee.sym != sym) rows.sharedType.set(scopedKey(key, rows.unit), routineKey(rows, callee));
	rows.edges.push(`P\t${at}\t${key}\t${i}`);
}

function routineKey(rows: SinkRows, r: Routine): string {
	return scopedKey(unitRowKey(r.sym, r.at, rows.home.get(r.sym)!, "sink"), r.at);
}

function noteSinkSite(n: Node, params: Symbol[], hits: boolean[], ctx: TransformContext, rows: SinkRows | null): void {
	if (n.kind == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		const at = paramIndex(d.right, params);
		if (d.operator == "=" && at >= 0 && !isLocalOfFrame(d.left) && countedSlot(d.left.nodeType, ctx)) hits[at] = true;
	} else if (n.kind == NodeKind.CallExpr) {
		const d = n.data as CallExprData;
		const called = calledRoutineType(n);
		const formals = called?.typeChildren ?? null;
		if (formals != null) {
			for (let i = 0; i < d.arguments.length && i < formals.length; i += 1) {
				const at = paramIndex(d.arguments[i], params);
				if (at < 0) continue;
				if (rows != null) noteSinkEdge(rows, n, called!, i as int32, at, hits);
				else if (formals[i].kind == TypeKind.Sink && !isUncountedElement(boundElement(formals, i, d.arguments, null, d.callee))) hits[at] = true;
			}
		}
	} else if (n.kind == NodeKind.ObjectLiteral) {
		const od = n.data as ObjectLiteralData;
		for (let i = 0; i < od.properties.length; i += 1) {
			const at = paramIndex(od.properties[i], params);
			if (at >= 0 && !(i < od.keys.length && isPtrField(n.nodeType, od.keys[i]))) hits[at] = true;
		}
	} else if (n.kind == NodeKind.ArrayLiteral) {
		const counted = n.nodeType != null && !isUncountedElement(getElementType(n.nodeType));
		for (const e of (n.data as ArrayLiteralData).elements) {
			const at = paramIndex(e, params);
			if (at >= 0 && counted) hits[at] = true;
		}
	}
}

function loweredCallMayRaise(registry: DispatchRegistry, call: Node): boolean {
	if (call.kind == NodeKind.NewExpr) return newMayRaise(registry, call);
	return !call.flags.has(NodeFlag.IntCheck) && callMayRaise(registry, call);
}

function movable(t: Type, ctx: TransformContext): boolean {
	if (t.kind == TypeKind.Sink || t.kind == TypeKind.Var || t.kind == TypeKind.Lent || t.kind == TypeKind.Borrow || t.kind == TypeKind.Cursor || t.kind == TypeKind.Varargs) return false;
	return classifyType(t, ctx).needsCleanup;
}

function mask(bits: boolean[]): string {
	return bits.map((b: boolean): string => b ? "1" : "0").join("");
}

function settleSinkRows(rows: string[][], heldByDispatch: HashSet<string>, sharedType: HashMap<string, string>): HashMap<string, string> {
	const shut = new HashSet<string>();
	for (let unit: int32 = 0; unit < rows.length; unit += 1) {
		for (const row of rows[unit]) {
			const f = row.split("\t");
			if (f[0] == "O" || f[0] == "A") shut.add(scopedKey(f[1], unit));
		}
	}
	const settled = new HashMap<string, string>();
	for (let unit: int32 = 0; unit < rows.length; unit += 1) {
		const list = rows[unit];
		let k = 0;
		while (k < list.length) {
			const f = list[k].split("\t");
			k += 1;
			if (f[0] != "R") continue;
			const owner = scopedKey(f[1], unit);
			const state = sharedType.get(owner) ?? owner;
			const copy = settled.get(state);
			const live = !shut.has(owner) && !heldByDispatch.has(owner);
			const hits: boolean[] = [];
			for (let i = 0; i < f[3].length; i += 1) hits.push(live && f[3].charAt(i) == "1");
			while (k < list.length && list[k].startsWith("P\t")) {
				const p = list[k].split("\t");
				k += 1;
				const named = scopedKey(p[2], unit);
				const callee = settled.get(sharedType.get(named) ?? named);
				if (live && callee != null && callee.charAt(parseInt(p[3]) as int32) == "1") hits[parseInt(p[1]) as int32] = true;
			}
			for (let i = 0; i < hits.length; i += 1) hits[i] = (hits[i] && f[2].charAt(i) == "1") || (copy != null && copy.charAt(i) == "1");
			settled.set(state, mask(hits));
		}
	}
	return settled;
}

function settleRoutineRows(unitRows: string[][], routines: Routine[], rows: SinkRows): HashMap<string, string> {
	const heldByDispatch = new HashSet<string>();
	for (const r of routines) {
		if (r.heldByDispatch) heldByDispatch.add(routineKey(rows, r));
	}
	return settleSinkRows(unitRows, heldByDispatch, rows.sharedType);
}

// The formals a settled mask names become sinks, once for the formals a shared function type holds.
function applySettledSinks(settled: HashMap<string, string>, routines: Routine[], rows: SinkRows): void {
	for (const r of routines) {
		const key = routineKey(rows, r);
		const taken = settled.get(rows.sharedType.get(key) ?? key);
		if (taken == null) continue;
		const formals = r.sym.symbolType.typeChildren;
		for (let i = 0; i < formals.length; i += 1) {
			if (taken.charAt(i) != "1" || formals[i].kind == TypeKind.Sink) continue;
			if (formals[i].kind == TypeKind.GenericParam) throw new Error(`internal: sink rows: '${r.sym.name}' takes a parameter of a generic parameter's type`);
			formals[i] = createSink(formals[i]);
		}
	}
}

function checkSinkRows(unitRows: string[][], routines: Routine[], rows: SinkRows): void {
	const settled = settleRoutineRows(unitRows, routines, rows);
	for (const r of routines) {
		const key = routineKey(rows, r);
		const fromRows = settled.get(rows.sharedType.get(key) ?? key) ?? mask(r.inferred.map((b: boolean): boolean => false));
		if (fromRows != mask(r.inferred)) throw new Error(`internal: sink rows settle '${key}' as ${fromRows}, its trees as ${mask(r.inferred)}`);
	}
}

export function inferSinkParams(trees: Node[], ctxs: TransformContext[], stood: (StoodSinks | null)[] = [], undo: SinkUndo | null = null): void {
	if (trees.length != ctxs.length) throw new Error("internal: sink inference tree/context count mismatch");
	if (stood.length > 0 && stood.length != trees.length) throw new Error(`internal: sink inference given ${stood.length} standing units for ${trees.length} units`);
	if (ctxs.length == 0) return;
	const registry = ctxs[0].checkerCtx.dispatchRegistry;
	for (const ctx of ctxs) {
		if (ctx.checkerCtx.dispatchRegistry != registry) throw new Error("internal: sink inference mixes compilation owners");
	}
	const overriding = new HashSet<Symbol>();
	dispatchOverrideTable(registry).forEach((overrides: Symbol[], base: Symbol): void => {
		overriding.add(base);
		for (const o of overrides) overriding.add(o);
	});
	const actorImpls = new HashSet<Symbol>();
	for (const ctx of ctxs) ctx.actorImpls.forEach((impl: Symbol): void => { actorImpls.add(impl); });
	const fromRows = settleFromRows();
	const rows = lowerRowsOn() || fromRows ? new SinkRows() : null;
	const routines: Routine[] = [];
	const candidates = new HashSet<Symbol>();
	const rowsOf = new HashMap<Routine, string[]>();
	let opKeys: HashMap<Symbol, string> | null = null;
	if (stood.length > 0 && rows == null) throw new Error("internal: sink inference stands units by their rows with the rows off");
	for (let i = 0; i < trees.length; i += 1) {
		const standing = stood.length > 0 ? stood[i] : null;
		if (standing != null) {
			if (opKeys == null) opKeys = opKeysOfSyms();
			freshUnitKeys(standing.keys, opKeys!);
			const keyed = standing.keys;
			const before = enterLowerReads(ctxs[i].checkerCtx.modulePath);
			for (const row of standing.reads) {
				if (!row.startsWith("sinkOverriding\t")) continue;
				const f = row.split("\t");
				const now = `sinkOverriding\t${f[1]}\t${overriding.has(stoodSym(keyed, i as int32, f[1])) ? "1" : "0"}`;
				if (undo != null) undo.stoodReads.push(`${ctxs[i].checkerCtx.modulePath}\t${now}`);
				else if (lowerReadsOn()) recordLowerRead("", "sinkOverriding", f[1], overriding.has(stoodSym(keyed, i as int32, f[1])) ? "1" : "0");
			}
			if (lowerReadsOn()) enterLowerReads(before);
			const list = standing.rows;
			let k = 0;
			while (k < list.length) {
				const f = list[k].split("\t");
				k += 1;
				if (f[0] != "R") continue;
				const own: string[] = [list[k - 1]];
				while (k < list.length && list[k].startsWith("P\t")) {
					stoodSym(keyed, i as int32, list[k].split("\t")[2]);
					own.push(list[k++]);
				}
				while (k < list.length && list[k].startsWith("K\t")) {
					stoodSym(keyed, i as int32, list[k].substring(2));
					own.push(list[k++]);
				}
				const sym = stoodSym(keyed, i as int32, f[1]);
				if (!rows!.home.has(sym)) rows!.home.set(sym, i as int32);
				const held = dispatchHolds(sym, overriding, ctxs[i]);
				const open = !held && !actorImpls.has(sym);
				const r: Routine = { decl: null, sym, ctx: ctxs[i], at: i as int32, open, heldByDispatch: held, inferred: sym.symbolType.typeChildren.map((t: Type): boolean => false) };
				routines.push(r);
				rowsOf.set(r, own);
				if (open) candidates.add(sym);
				const first = rows!.byType.get(sym.symbolType);
				if (first == null) rows!.byType.set(sym.symbolType, r);
				else {
					r.inferred = first.inferred;
					if (first.sym != sym) rows!.sharedType.set(routineKey(rows!, r), routineKey(rows!, first));
				}
			}
			continue;
		}
		if (lowerReadsOn()) enterLowerReads(ctxs[i].checkerCtx.modulePath);
		for (const stmt of (trees[i].data as ProgramData).programStmts) {
			const decl = routineDecl(stmt);
			if (decl != null && decl.resolvedSym != null && lowerReadsOn()) recordLowerRead("", "sinkOverriding", lowerSymKey(decl.resolvedSym), overriding.has(decl.resolvedSym!) ? "1" : "0");
			if (decl == null) continue;
			if (rows != null && decl.resolvedSym != null && !rows.home.has(decl.resolvedSym!)) rows.home.set(decl.resolvedSym!, i as int32);
			if (!inferableAlone(decl)) continue;
			const sym = decl.resolvedSym!;
			const held = dispatchHolds(sym, overriding, ctxs[i]);
			const open = !held && !actorImpls.has(sym);
			if (!open && rows == null) continue;
			const r: Routine = { decl, sym, ctx: ctxs[i], at: i as int32, open, heldByDispatch: held, inferred: rows == null ? [] : sym.symbolType.typeChildren.map((t: Type): boolean => false) };
			routines.push(r);
			if (open) candidates.add(sym);
			if (rows != null) {
				const first = rows.byType.get(sym.symbolType);
				if (first == null) rows.byType.set(sym.symbolType, r);
				else {
					r.inferred = first.inferred;
					if (first.sym != sym) rows.sharedType.set(routineKey(rows, r), routineKey(rows, first));
				}
			}
		}
	}
	const observed = new HashSet<Symbol>();
	const observedIn: HashSet<Symbol>[] = [];
	for (let i = 0; i < trees.length; i += 1) {
		const standing = stood.length > 0 ? stood[i] : null;
		if (standing != null) {
			const seen = new HashSet<Symbol>();
			for (const row of standing.rows) if (row.startsWith("O\t")) seen.add(stoodSym(standing.keys, i as int32, row.substring(2)));
			seen.forEach((sym: Symbol): void => { if (candidates.has(sym)) observed.add(sym); });
			observedIn.push(seen);
			continue;
		}
		noteObserved(trees[i], candidates, observed);
		if (lowerReadsOn() || rows != null) {
			const seen = new HashSet<Symbol>();
			noteObserved(trees[i], rows == null ? candidates : null, seen);
			observedIn.push(seen);
		} else observedIn.push(new HashSet<Symbol>());
	}
	const ordered: string[][] = [];
	if (rows != null) for (const tree of trees) ordered.push([]);
	for (const r of routines) {
		if (r.open && lowerReadsOn()) {
			enterLowerReads(r.ctx.checkerCtx.modulePath);
			let outside = false;
			for (let j = 0; j < observedIn.length; j += 1) if (j != r.at && observedIn[j].has(r.sym)) outside = true;
			if (undo != null && rowsOf.has(r)) undo.stoodReads.push(`${r.ctx.checkerCtx.modulePath}\tsinkObserved\t${lowerSymKey(r.sym)}\t${outside ? "1" : "0"}`);
			else recordLowerRead("", "sinkObserved", lowerSymKey(r.sym), outside ? "1" : "0");
		}
		const skipped = !r.open || observed.has(r.sym);
		if (skipped && rows == null) continue;
		const formals = r.sym.symbolType.typeChildren;
		const own = rowsOf.get(r);
		if (own != null) {
			const f = own[0].split("\t");
			const hits: boolean[] = [];
			for (let i = 0; i < f[3].length; i += 1) hits.push(f[3].charAt(i) == "1");
			for (let k = 1; k < own.length; k += 1) {
				if (own[k].startsWith("K\t")) {
					replayCalleeSinkFormals(stoodSym(stood[r.at]!.keys, r.at, own[k].substring(2)));
					continue;
				}
				const p = own[k].split("\t");
				const at = parseInt(p[3]) as int32;
				const callee = stoodSym(stood[r.at]!.keys, r.at, p[2]);
				const known = rows!.byType.get(callee.symbolType);
				const t = callee.symbolType.typeChildren;
				if (at < t.length && t[at].kind == TypeKind.Sink && known != null && known.inferred[at]) hits[parseInt(p[1]) as int32] = true;
			}
			if (skipped || fromRows) continue;
			for (let i = 0; i < formals.length; i += 1) {
				if (!hits[i] || f[2].charAt(i) != "1") continue;
				if (formals[i].kind == TypeKind.GenericParam) throw new Error(`internal: sink rows: '${r.sym.name}' takes a parameter of a generic parameter's type`);
				r.inferred[i] = true;
				if (undo != null) {
					undo.lists.push(formals);
					undo.at.push(i as int32);
					undo.was.push(formals[i]);
				}
				formals[i] = createSink(formals[i]);
			}
			continue;
		}
		const params = r.decl!.paramSyms!;
		const body = (r.decl!.data as FunctionDeclData).fnBody;
		if (anyDescendant(body, (n: Node): Visit => n.flags.has(NodeFlag.Closure) ? Visit.Hit : Visit.Descend)) continue;
		const hits: boolean[] = [];
		for (let i = 0; i < params.length; i += 1) hits.push(false);
		if (rows != null) {
			rows.unit = r.at;
			rows.edges = [];
			rows.edgeHits = hits.map((h: boolean): boolean => false);
		}
		const calleeKeys: string[] = [];
		if (rows != null) captureCalleeKeys(calleeKeys);
		forEachNodeRunBeforeAnyExit([body], (call: Node): boolean => loweredCallMayRaise(r.ctx.checkerCtx.dispatchRegistry, call), (n: Node): void => noteSinkSite(n, params, hits, r.ctx, rows));
		captureCalleeKeys(null);
		const takes: boolean[] = [];
		for (let i = 0; i < formals.length; i += 1) {
			const byAddress = i < 31 && (r.sym.mutatedParams & (1 << (i as int32))) != 0;
			takes.push(!byAddress && r.sym.symbolType.typeNames[i] != "this" && movable(formals[i], r.ctx));
		}
		if (rows != null) {
			ordered[r.at].push(`R\t${unitRowKey(r.sym, r.at, rows.home.get(r.sym)!, "sink")}\t${mask(takes)}\t${mask(hits)}`);
			for (const edge of rows.edges) ordered[r.at].push(edge);
			const keyed = new HashSet<string>();
			for (const key of calleeKeys) {
				if (keyed.has(key)) continue;
				keyed.add(key);
				ordered[r.at].push(`K\t${key}`);
			}
			for (let i = 0; i < hits.length; i += 1) hits[i] = hits[i] || rows.edgeHits[i];
		}
		if (skipped || fromRows) continue;
		for (let i = 0; i < formals.length; i += 1) {
			if (!hits[i] || !takes[i]) continue;
			if (rows != null) {
				if (formals[i].kind == TypeKind.GenericParam) throw new Error(`internal: sink rows: '${r.sym.name}' takes a parameter of a generic parameter's type`);
				r.inferred[i] = true;
			}
			if (undo != null) {
				undo.lists.push(formals);
				undo.at.push(i as int32);
				undo.was.push(formals[i]);
			}
			formals[i] = createSink(formals[i]);
		}
	}
	for (let i = 0; i < trees.length && lowerReadsOn(); i += 1) {
		const standing = stood.length > 0 ? stood[i] : null;
		if (standing == null) continue;
		const covered = new HashSet<string>();
		for (const r of routines) if (r.at == i && r.open) covered.add(lowerSymKey(r.sym));
		enterLowerReads(ctxs[i].checkerCtx.modulePath);
		for (const row of standing.reads) {
			if (!row.startsWith("sinkObserved\t")) continue;
			const f = row.split("\t");
			if (covered.has(f[1])) continue;
			const sym = stoodSym(standing.keys, i as int32, f[1]);
			let outside = false;
			for (let j = 0; j < observedIn.length; j += 1) if (j != i && observedIn[j].has(sym)) outside = true;
			if (undo != null) undo.stoodReads.push(`${ctxs[i].checkerCtx.modulePath}\tsinkObserved\t${f[1]}\t${outside ? "1" : "0"}`);
			else recordLowerRead("", "sinkObserved", f[1], outside ? "1" : "0");
		}
	}
	if (rows != null) {
		const unitRows: string[][] = [];
		for (let unit: int32 = 0; unit < trees.length; unit += 1) {
			if (stood.length > 0 && stood[unit] != null) {
				unitRows.push(stood[unit]!.rows);
				continue;
			}
			const sets: string[] = [];
			ctxs[unit].actorImpls.forEach((impl: Symbol): void => { sets.push(`A\t${unitRowKey(impl, unit, rows.home.get(impl) ?? -1, "sink")}`); });
			observedIn[unit].forEach((sym: Symbol): void => { sets.push(`O\t${unitRowKey(sym, unit, rows.home.get(sym) ?? -1, "sink")}`); });
			sets.sort();
			unitRows.push(sets.concat(ordered[unit]));
		}
		const fSettle = flowStart();
		if (fromRows) applySettledSinks(settleRoutineRows(unitRows, routines, rows), routines, rows);
		else if (lowerOracleOn()) checkSinkRows(unitRows, routines, rows);
		flowStop("a.sinkRows.settle", fSettle);
		for (let unit = 0; unit < unitRows.length; unit += 1) recordUnitFacts("sinks", ctxs[unit].checkerCtx.modulePath, unitRows[unit]);
	}
	if (undo != null) for (const r of routines) undo.routines.set(`${r.ctx.checkerCtx.modulePath}\t${lowerSymKey(r.sym)}`, r.sym);
	if (undo != null) for (const r of routines) if (r.sym.symbolType.typeChildren.some((t: Type): boolean => t.kind == TypeKind.Sink)) undo.products.push(`${r.ctx.checkerCtx.modulePath}\t${lowerSymKey(r.sym)}\t${mask(r.sym.symbolType.typeChildren.map((t: Type): boolean => t.kind == TypeKind.Sink))}`);
	if (lowerReadsOn()) enterLowerReads("");
}
