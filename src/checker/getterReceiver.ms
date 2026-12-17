import { ArrayAccessData, ArrayLiteralData, BinaryExprData, CallExprData, ConditionalExprData, DestructuringDeclData, ForOfStmtData, FunctionDeclData, HiddenStdConvData, MemberExprData, MethodDeclData, MoveExprData, NewExprData, Node, NodeFlag, NodeKind, ObjectLiteralData, OutExprData, SpreadExprData, Symbol, SymbolKind, ThrowStmtData, TryExprData, Type, TypeAssertionData, TypeKind, UpdateExprData, VariableDeclData, YieldExprData } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { CheckerContext, DispatchRegistry, addError, dispatchEntryFor, dispatchOverridesFor } from "./context";
import { EffectCause, calledRoutine, calledRoutineType, cause, deferEffectCheck, isViewCall, receiverOf, routineBody, through, unpackDecl } from "./effects";
import { SymbolFlag, hasFlag } from "./symbol";
import { hasGenericParams, isReadonlyView, typeCarriesRef } from "./types";
import { recordBodyRead } from "./bodyReads";

export function isGetterRoutine(sym: Symbol | null): boolean {
	const origin = sym != null ? sym.instantiatedFrom ?? sym : null;
	const decl = origin != null ? unpackDecl(origin.declNode) : null;
	if (decl == null || !decl.flags.has(NodeFlag.Accessor)) return false;
	const name = decl.kind == NodeKind.MethodDecl ? (decl.data as MethodDeclData).methodName
		: decl.kind == NodeKind.FunctionDecl ? (decl.data as FunctionDeclData).fnName : "";
	return name.startsWith("get_");
}

// A getter has no receiver to declare (TS2784), so a read through a Readonly<C> view is
// legal when its checked body neither writes its receiver nor hands it to a writer.
export function deferGetterViewRead(ctx: CheckerContext, at: Node, property: string, viewName: string): void {
	deferEffectCheck(ctx, at, "getterViewRead", (ctx: CheckerContext): void => {
		const getter = at.resolvedSym;
		if (getter == null) throw new Error(`internal: the read of '${property}' through ${viewName} has no resolved getter`);
		const c = getterReceiverWrite(ctx.dispatchRegistry, getter);
		if (c != null) addError(ctx, `cannot read '${property}' through ${viewName}, a read-only view: its getter ${c.text} (PARALOCK E24)`, at.location.line, at.location.column);
	});
}

export function getterReceiverWrite(registry: DispatchRegistry, getter: Symbol): EffectCause | null {
	const own = bodyReceiverWrite(registry, getter);
	if (own != null) return own;
	const entry = dispatchEntryFor(registry, getter.instantiatedFrom ?? getter);
	if (entry == null || entry.overloaded) return null;
	for (const o of dispatchOverridesFor(registry, entry.classSym, entry.methodName)) {
		const c = bodyReceiverWrite(registry, o.sym);
		if (c != null) return { site: c.site, text: `as overridden in '${o.classSym.name}' ${c.text}` };
	}
	return null;
}

function bodyReceiverWrite(registry: DispatchRegistry, getter: Symbol): EffectCause | null {
	const open = registry.walk.gettersOpen;
	if (open.includes(getter)) return null;
	const decl = unpackDecl(getter.declNode);
	if (decl == null) throw new Error(`internal: getter '${getter.name}' has no declaration`);
	recordBodyRead(getter.modulePath);
	const body = routineBody(decl);
	if (body == null) return cause(decl, "is declared without a body");
	if (decl.paramSyms == null || decl.paramSyms.length == 0) throw new Error(`internal: getter '${getter.name}' has no checked receiver`);
	const roots: Symbol[] = [decl.paramSyms[0]];
	bindAliases(body, roots);
	open.push(getter);
	const c = firstWrite(registry, body, roots);
	open.pop();
	return c;
}

function bindAliases(body: Node, roots: Symbol[]): void {
	let before = -1;
	while (roots.length != before) {
		before = roots.length;
		aliasesIn(body, roots);
	}
}

function aliasesIn(node: Node, roots: Symbol[]): void {
	const bound: Symbol | null = match (node.kind) {
		NodeKind.VariableDecl => holdsRooted((node.data as VariableDeclData).initializer, roots) ? node.resolvedSym : null,
		NodeKind.ForOfStmt => holdsRooted((node.data as ForOfStmtData).forOfIterable, roots) ? node.resolvedSym : null,
		NodeKind.BinaryExpr => (node.data as BinaryExprData).operator == "=" && (node.data as BinaryExprData).left.kind == NodeKind.Identifier
			&& holdsRooted((node.data as BinaryExprData).right, roots) ? (node.data as BinaryExprData).left.resolvedSym : null,
		_ => null,
	};
	if (bound != null && !roots.includes(bound)) roots.push(bound);
	forEachChild(node, (c: Node): void => { aliasesIn(c, roots); });
}

function holdsRooted(value: Node | null, roots: Symbol[]): boolean {
	return value != null && typeCarriesRef(value.nodeType) && !isReadonlyView(value.nodeType) && reachedFrom(value, roots);
}

function reachedFrom(n: Node | null, roots: Symbol[]): boolean {
	if (n == null) return false;
	return match (n.kind) {
		NodeKind.Identifier => n.resolvedSym != null && roots.includes(n.resolvedSym),
		NodeKind.MemberExpr => reachedFrom((n.data as MemberExprData).object, roots),
		NodeKind.ArrayAccess => reachedFrom((n.data as ArrayAccessData).array, roots),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => reachedFrom((n.data as { expr: Node }).expr, roots),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => reachedFrom((n.data as HiddenStdConvData).convExpr, roots),
		NodeKind.TypeAssertion => reachedFrom((n.data as TypeAssertionData).asExpr, roots),
		NodeKind.TryExpr => reachedFrom((n.data as TryExprData).tryArg, roots),
		NodeKind.MoveExpr => reachedFrom((n.data as MoveExprData).moveArg, roots),
		NodeKind.ConditionalExpr => reachedFrom((n.data as ConditionalExprData).ternaryConsequent, roots) || reachedFrom((n.data as ConditionalExprData).ternaryAlternate, roots),
		NodeKind.BinaryExpr => logicalReach(n.data as BinaryExprData, roots),
		NodeKind.CallExpr => callResultAliases(n, roots),
		_ => false,
	};
}

function logicalReach(d: BinaryExprData, roots: Symbol[]): boolean {
	if (d.operator == "??" || d.operator == "||" || d.operator == "&&") return reachedFrom(d.left, roots) || reachedFrom(d.right, roots);
	return d.operator == "=" && reachedFrom(d.right, roots);
}

function callResultAliases(call: Node, roots: Symbol[]): boolean {
	if (!typeCarriesRef(call.nodeType) || isReadonlyView(call.nodeType)) return false;
	const recv = methodReceiver(call);
	const fromRoot = (recv != null && reachedFrom(recv, roots)) || (call.data as CallExprData).arguments.some((a: Node): boolean => reachedFrom(a, roots));
	if (!fromRoot) return false;
	const t = calledRoutineType(call);
	return isGetterRoutine(calledRoutine(call)) || isViewCall(call) || t == null || hasGenericParams(t.typeReturn);
}

function firstWrite(registry: DispatchRegistry, node: Node, roots: Symbol[]): EffectCause | null {
	const here = writeAt(registry, node, roots);
	if (here != null) return here;
	let found: EffectCause | null = null;
	forEachChild(node, (c: Node): void => { if (found == null) found = firstWrite(registry, c, roots); });
	return found;
}

function writeAt(registry: DispatchRegistry, n: Node, roots: Symbol[]): EffectCause | null {
	return match (n.kind) {
		NodeKind.BinaryExpr => assignWrite(n, roots),
		NodeKind.UpdateExpr => placeWrite((n.data as UpdateExprData).updateArg, roots),
		NodeKind.HiddenAddr => placeWrite((n.data as { expr: Node }).expr, roots),
		NodeKind.OutExpr => placeWrite((n.data as OutExprData).outArg, roots),
		NodeKind.CallExpr => callWrite(registry, n, roots),
		NodeKind.NewExpr => firstEscape((n.data as NewExprData).newArguments, roots, "passes", "to 'new'"),
		NodeKind.ArrayLiteral => firstEscape((n.data as ArrayLiteralData).elements, roots, "stores", "into an array literal"),
		NodeKind.ObjectLiteral => firstEscape((n.data as ObjectLiteralData).properties, roots, "stores", "into an object literal"),
		NodeKind.SpreadExpr => escapeOf((n.data as SpreadExprData).spreadArg, roots, "spreads", ""),
		NodeKind.ThrowStmt => escapeOf((n.data as ThrowStmtData).throwArg, roots, "throws", ""),
		NodeKind.YieldExpr => escapeOf((n.data as YieldExprData).yieldArg, roots, "yields", ""),
		NodeKind.DestructuringDecl => escapeOf((n.data as DestructuringDeclData).destrInit, roots, "destructures", ""),
		NodeKind.ForOfStmt => (n.data as ForOfStmtData).forOfPattern != null ? escapeOf((n.data as ForOfStmtData).forOfIterable, roots, "destructures the elements of", "") : null,
		_ => null,
	};
}

function assignWrite(n: Node, roots: Symbol[]): EffectCause | null {
	const d = n.data as BinaryExprData;
	if (!isAssignOp(d.operator)) return null;
	if (d.left.kind != NodeKind.Identifier) {
		const written = placeWrite(d.left, roots);
		if (written != null) return written;
	}
	return isLocal(d.left) ? null : escapeOf(d.right, roots, "stores", "into " + placeText(d.left));
}

function isLocal(target: Node): boolean {
	const sym = target.kind == NodeKind.Identifier ? target.resolvedSym : null;
	return sym != null && (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter) && !hasFlag(sym, SymbolFlag.Global);
}

function placeWrite(place: Node, roots: Symbol[]): EffectCause | null {
	return reachedFrom(place, roots) ? cause(place, "writes " + placeText(place)) : null;
}

function escapeOf(value: Node | null, roots: Symbol[], verb: string, where: string): EffectCause | null {
	if (!holdsRooted(value, roots)) return null;
	return cause(value!, verb + " " + placeText(value!) + (where != "" ? " " + where : ""));
}

function firstEscape(values: Node[], roots: Symbol[], verb: string, where: string): EffectCause | null {
	for (const v of values) {
		const c = escapeOf(v, roots, verb, where);
		if (c != null) return c;
	}
	return null;
}

function callWrite(registry: DispatchRegistry, call: Node, roots: Symbol[]): EffectCause | null {
	const d = call.data as CallExprData;
	const recv = methodReceiver(call);
	const callee = calledRoutine(call);
	const name = d.callee.kind == NodeKind.MemberExpr ? (d.callee.data as MemberExprData).property : callee != null ? callee.name : placeText(d.callee);
	const t = calledRoutineType(call);
	if (recv == null && reachedFrom(d.callee, roots)) return cause(call, "calls the function value " + placeText(d.callee));
	if (recv != null && reachedFrom(recv, roots)) {
		if (isGetterRoutine(callee)) return through(call, "reads '" + name.substring(4) + "'", getterReceiverWrite(registry, callee!));
		const formal = t != null && t.typeChildren.length > 0 ? t.typeChildren[0] : null;
		if (typeCarriesRef(recv.nodeType) && !receiverOnlyReads(formal)) return cause(call, "calls '" + name + "', whose receiver is not read-only");
	}
	const shift = recv != null ? 1 : 0;
	for (let i = 0; i < d.arguments.length; i += 1) {
		const a = d.arguments[i];
		if (!holdsRooted(a, roots)) continue;
		const formal = t != null && i + shift < t.typeChildren.length ? t.typeChildren[i + shift] : null;
		if (!readsOnly(formal)) return cause(a, "passes " + placeText(a) + " to '" + name + "'");
	}
	return null;
}

function methodReceiver(call: Node): Node | null {
	const callee = (call.data as CallExprData).callee;
	if (callee == null || callee.kind != NodeKind.MemberExpr || call.flags.has(NodeFlag.ExtStatic)) return null;
	const t = calledRoutineType(call);
	const takesThis = call.flags.has(NodeFlag.ExtCall) || (t != null && t.typeNames.length > 0 && t.typeNames[0] == "this");
	return takesThis ? (callee.data as MemberExprData).object : receiverOf(call);
}

function readsOnly(formal: Type | null): boolean {
	const t = formal != null && formal.kind == TypeKind.Sink ? formal.typeReturn : formal;
	return t != null && isReadonlyView(t);
}

function receiverOnlyReads(formal: Type | null): boolean {
	const t = formal != null && formal.kind == TypeKind.Sink ? formal.typeReturn : formal;
	return t != null && (isReadonlyView(t) || t.kind == TypeKind.Array);
}

function placeText(n: Node): string {
	return match (n.kind) {
		NodeKind.Identifier => "'" + n.resolvedSym?.name + "'",
		NodeKind.MemberExpr => quotedPath(n),
		NodeKind.ArrayAccess => quotedPath(n),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => placeText((n.data as { expr: Node }).expr),
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => placeText((n.data as HiddenStdConvData).convExpr),
		NodeKind.TypeAssertion => placeText((n.data as TypeAssertionData).asExpr),
		_ => "a value read from 'this'",
	};
}

function quotedPath(n: Node): string {
	let path = "";
	let cur: Node | null = n;
	while (cur != null) {
		match (cur.kind) {
			NodeKind.MemberExpr => {
				path = "." + (cur.data as MemberExprData).property + path;
				cur = (cur.data as MemberExprData).object;
			},
			NodeKind.ArrayAccess => {
				path = "[…]" + path;
				cur = (cur.data as ArrayAccessData).array;
			},
			NodeKind.HiddenDeref | NodeKind.HiddenAddr => { cur = (cur.data as { expr: Node }).expr; },
			NodeKind.Identifier => { return "'" + (cur.resolvedSym != null ? cur.resolvedSym.name : "") + path + "'"; },
			_ => { return "a value read from 'this'"; },
		};
	}
	return "a value read from 'this'";
}
