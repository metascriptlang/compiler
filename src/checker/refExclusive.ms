import {
	Node, NodeKind, NodeFlag, Symbol, SymbolKind, Type, TypeKind,
	MemberExprData, CallExprData, NewExprData, MoveExprData, BinaryExprData, ConditionalExprData, ObjectLiteralData, HiddenStdConvData,
} from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { isAssignOp } from "../ast/operators";
import { CheckerContext, addOnce } from "./context";
import { receiverOf, calledRoutineType, routineBody, viewCallSources } from "./effects";
import { recordBodyRead } from "./bodyReads";
import { hasFlag, SymbolFlag } from "./symbol";
import { skipModifier, valueCopyRepr, isReadonlyView, isViewType, declaredFieldType } from "./types";
import { carriesPointer, formalAt, calleeMayResize, resizesReceiver, calleeMayMoveLent, calleeMayWrite, lendPlace, partitionsWalk } from "./varPartitions";
import {
	Place, PlaceScope, RootKind, Overlap, BufferSlot, PlaceStep, StepKind, IndexKind,
	placeOf, placesOf, sourcesOf, structuralOverlap, bufferOf, pathText, pathBase, arrayPlacesUnder,
} from "./places";

export interface Passed {
	node: Node;
	formal: Type | null;
}

export function isRefFormal(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Var;
}

function isValueArray(t: Type | null): boolean {
	const repr = valueCopyRepr(skipModifier(t));
	return repr != null && repr.kind == TypeKind.Array;
}

function isViewFormal(t: Type | null): boolean {
	const f = skipModifier(t);
	return f != null && f.kind == TypeKind.Span;
}

function isBorrowFormal(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Borrow;
}

function unconverted(n: Node | null): Node | null {
	let at = n;
	while (at != null && (at.kind == NodeKind.HiddenStdConv || at.kind == NodeKind.HiddenSubConv)) at = (at.data as HiddenStdConvData).convExpr;
	return at;
}

function holdsViewInStruct(t: Type | null): boolean {
	const at = skipModifier(t);
	return at != null && (at.kind == TypeKind.Struct || at.kind == TypeKind.GenericInstance || at.kind == TypeKind.Tuple) && isViewType(at);
}

// A value built or returned at the argument itself: a named one is a view local, which the borrow check follows.
function isUnnamedViewHolder(arg: Node | null): boolean {
	const at = unconverted(arg);
	return at != null && (at.kind == NodeKind.CallExpr || at.kind == NodeKind.ObjectLiteral || at.kind == NodeKind.ConditionalExpr) && holdsViewInStruct(at.nodeType);
}

export function needsExclusivityCheck(call: Node): boolean {
	const args = call.kind == NodeKind.NewExpr ? (call.data as NewExprData).newArguments : (call.data as CallExprData).arguments;
	if (args.some(isUnnamedViewHolder)) return true;
	const fnType = call.kind == NodeKind.NewExpr ? constructorType(call) : calledRoutineType(call);
	if (fnType == null) return false;
	for (const formal of fnType.typeChildren) {
		if (call.kind == NodeKind.NewExpr ? isViewFormal(formal) : isRefFormal(formal) || isViewFormal(formal) || isBorrowFormal(formal)) return true;
	}
	return false;
}

function constructorType(made: Node): Type | null {
	const init = made.resolvedSym;
	return init != null && init.declNode != null && init.declNode.kind == NodeKind.ConstructorDecl && init.symbolType != null && init.symbolType.kind == TypeKind.Function ? init.symbolType : null;
}

export function passedOf(call: Node): Passed[] {
	if (call.kind == NodeKind.NewExpr) {
		const made: Passed[] = [];
		const args = (call.data as NewExprData).newArguments;
		for (let i = 0; i < args.length; i += 1) made.push({ node: args[i], formal: formalAt(constructorType(call), (i as int32) + 1) });
		return made;
	}
	const fnType = calledRoutineType(call);
	const recv = receiverOf(call);
	const out: Passed[] = [];
	let offset: int32 = 0;
	if (recv != null) {
		const ext = call.flags.has(NodeFlag.ExtCall);
		out.push({ node: recv, formal: ext ? formalAt(fnType, 0) : null });
		offset = ext ? 1 : 0;
	}
	const args = (call.data as CallExprData).arguments;
	for (let i = 0; i < args.length; i += 1) {
		out.push({ node: args[i], formal: formalAt(fnType, (i as int32) + offset) });
	}
	return out;
}

function calleeName(call: Node): string {
	if (call.kind == NodeKind.NewExpr) {
		const made = (call.data as NewExprData).newCallee;
		return made != null && made.kind == NodeKind.Identifier ? `'new ${(made.data as { name: string }).name}'` : "the constructor";
	}
	const callee = (call.data as CallExprData).callee;
	if (callee == null) return "the callee";
	if (callee.kind == NodeKind.Identifier) return `'${(callee.data as { name: string }).name}'`;
	if (callee.kind == NodeKind.MemberExpr) return `'${(callee.data as MemberExprData).property}'`;
	return "the callee";
}

function nestedRoutine(node: Node): boolean {
	return node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.MethodDecl || node.kind == NodeKind.ConstructorDecl
		|| node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr || node.kind == NodeKind.ClassDecl;
}

function mentions(node: Node | null, sym: Symbol): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.Identifier) return node.resolvedSym == sym;
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = mentions(child, sym); });
	return found;
}

function capturedByClosure(node: Node | null, sym: Symbol): boolean {
	if (node == null) return false;
	if (nestedRoutine(node)) return mentions(node, sym);
	let found = false;
	forEachChild(node, (child: Node): void => { if (!found) found = capturedByClosure(child, sym); });
	return found;
}

function touches(scope: PlaceScope, rp: Place, node: Node | null): Place | null {
	const p = placeOf(scope, node);
	return p != null && structuralOverlap(rp, p, false) != Overlap.Disjoint ? p : null;
}

function handedToCall(scope: PlaceScope, rp: Place, passed: Passed[], ri: int32): boolean {
	for (let ai = 0; ai < passed.length; ai += 1) {
		const a = passed[ai];
		if (ai == ri) continue;
		if (isRefFormal(a.formal)) {
			if (touches(scope, rp, a.node) != null) return true;
			continue;
		}
		const closure = a.node.kind == NodeKind.ArrowFunction || a.node.kind == NodeKind.FunctionExpr;
		if (placeOf(scope, a.node) != null || (!closure && !carriesPointer(a.node.nodeType))) continue;
		for (const s of sourcesOf(scope, a.node)) {
			if (structuralOverlap(rp, s, false) != Overlap.Disjoint) return true;
		}
	}
	return false;
}

function othersResize(scope: PlaceScope, rp: Place, b: BufferSlot, passed: Passed[], ri: int32): boolean {
	if (b.shared || handedToCall(scope, rp, passed, ri)) return true;
	if (rp.root == null || rp.rootKind != RootKind.Local || !hasFlag(rp.root, SymbolFlag.Mutable) || scope.routine == null) return false;
	return capturedByClosure(routineBody(scope.routine), rp.root);
}

function laterResize(ctx: CheckerContext, scope: PlaceScope, rp: Place, b: BufferSlot, node: Node, heldByCaller: boolean = false): string {
	let found = "";
	const visit = (n: Node): void => {
		if (found != "" || nestedRoutine(n)) return;
		match (n.kind) {
			NodeKind.MoveExpr => {
				const p = touches(scope, rp, (n.data as MoveExprData).moveArg);
				if (p != null) found = `moves '${pathText(p.written)}'`;
			},
			NodeKind.BinaryExpr => {
				const d = n.data as BinaryExprData;
				const p = isAssignOp(d.operator) ? touches(scope, rp, d.left) : null;
				if (p != null) found = `assigns '${pathText(p.written)}'`;
			},
			NodeKind.CallExpr => {
				const recv = receiverOf(n);
				const grown = recv != null && resizesReceiver(n, recv) ? touches(scope, rp, recv) : null;
				if (grown != null) found = `resizes '${pathText(grown.written)}'`;
				if (found == "" && !heldByCaller && calleeMayResize(partitionsWalk(ctx), n, b.elem) && othersResize(scope, rp, b, passedOf(n), -1)) {
					found = `calls ${calleeName(n)}, which may resize the array it is in`;
				}
			},
			_ => {},
		};
		if (found == "") forEachChild(n, visit);
	};
	visit(node);
	return found;
}

function readInPlaceBeside(scope: PlaceScope, passed: Passed[], ri: int32): Node | null {
	const taken = placesOf(scope, passed[ri].node);
	for (let ai = 0; ai < passed.length; ai += 1) {
		const a = passed[ai];
		if (ai == ri || a.formal == null || isRefFormal(a.formal) || a.formal.kind == TypeKind.Sink || !isValueArray(a.node.nodeType)) continue;
		for (const ap of placesOf(scope, a.node)) {
			if (taken.some((rp: Place): boolean => structuralOverlap(rp, ap, false) != Overlap.Disjoint)) return a.node;
		}
	}
	return null;
}

function checkRef(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32): void {
	const r = passed[ri];
	const inPlace = readInPlaceBeside(scope, passed, ri);
	if (inPlace != null) {
		addOnce(ctx, `cannot pass '${pathText(inPlace)}' by value beside '${pathText(r.node)}', which ${calleeName(call)} takes by 'ref': the array is read in place, so ${calleeName(call)} would read through it what it writes through the 'ref' — copy it into a local before the call`, inPlace);
		return;
	}
	const rp = placeOf(scope, r.node);
	const b = rp != null && rp.root != null ? bufferOf(rp) : null;
	if (b == null) return;
	const g = calleeName(call);
	for (let ai = ri + 1; ai < passed.length; ai += 1) {
		const change = laterResize(ctx, scope, rp!, b, passed[ai].node);
		if (change == "") continue;
		addOnce(ctx, `cannot pass '${pathText(r.node)}' by 'ref' to ${g}: a later argument ${change}, which moves the element — do that before the call, into a local`, r.node);
		return;
	}
	if (calleeMayResize(partitionsWalk(ctx), call, b.elem) && othersResize(scope, rp!, b, passed, ri)) {
		addOnce(ctx, `cannot pass '${pathText(r.node)}' by 'ref' to ${g}: it is an element of an array ${g} can reach another way and may resize or replace, which moves or frees the element — copy it into a local, call, then write it back`, r.node);
	}
}

function elementOfView(scope: PlaceScope, r: Passed): Place | null {
	const p = placeOf(scope, r.node);
	if (p == null || p.root == null) return null;
	const steps: PlaceStep[] = p.steps.slice();
	if (steps.length > 0 && steps[steps.length - 1].kind == StepKind.Slice) steps.pop();
	steps.push({ kind: StepKind.Index, field: "", index: IndexKind.Unknown, constant: 0, indexSym: null, checked: false, inUnion: false, type: skipModifier(r.formal)!.typeReturn });
	return { root: p.root, rootKind: p.rootKind, steps, aliasSteps: p.aliasSteps, written: p.written };
}

function checkView(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32): void {
	const rp = elementOfView(scope, passed[ri]);
	const b = rp != null ? bufferOf(rp) : null;
	if (b == null) return;
	const heldByCaller = b.view && (rp!.rootKind == RootKind.PlainParam || rp!.rootKind == RootKind.ReadonlyParam)
		&& !rp!.steps.some((s: PlaceStep): boolean => s.kind == StepKind.Deref && !isViewFormal(s.type));
	for (let ai = ri + 1; ai < passed.length; ai += 1) {
		const change = laterResize(ctx, scope, rp!, b, passed[ai].node, heldByCaller);
		if (change == "") continue;
		const kind = isReadonlyView(skipModifier(passed[ri].formal)) ? "Readonly<Span>" : "writable Span";
		addOnce(ctx, `cannot pass '${pathText(passed[ri].node)}' as a ${kind} to ${calleeName(call)}: a later argument ${change}, which moves the array the view reads — do that before the call, into a local`, passed[ri].node);
		return;
	}
	if (!isReadonlyView(skipModifier(passed[ri].formal))) checkWritableLend(ctx, scope, call, passed, ri, rp!, b, passed[ri].node);
}

function writtenBesideByAddress(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32, rp: Place): boolean {
	for (let ai = 0; ai < passed.length; ai += 1) {
		if (ai == ri || !isRefFormal(passed[ai].formal)) continue;
		const lent = touches(scope, rp, passed[ai].node);
		if (lent != null && !leavesFieldAlone(call, ai, rp, lent)) return calleeMayWrite(partitionsWalk(ctx), call);
	}
	return false;
}

// The callee names its `ref` parameter only to reach fields other than the one on the way to `rp`.
function leavesFieldAlone(call: Node, at: int32, rp: Place, lent: Place): boolean {
	const callee = call.resolvedSym;
	if (callee == null || callee.symbolKind != SymbolKind.Function || callee.declNode == null || call.kind != NodeKind.CallExpr) return false;
	const params = callee.declNode.paramSyms;
	const body = routineBody(callee.declNode);
	const next = rp.steps.length > lent.steps.length ? rp.steps[lent.steps.length] : null;
	if (params == null || body == null || at >= params.length || next == null || next.kind != StepKind.Field) return false;
	recordBodyRead(callee.modulePath);
	const param = params[at];
	let alone = true;
	const visit = (n: Node): void => {
		if (!alone) return;
		if (n.kind == NodeKind.Identifier && n.resolvedSym == param) {
			alone = false;
			return;
		}
		const object = n.kind == NodeKind.MemberExpr ? unaddressed((n.data as MemberExprData).object) : null;
		if (object != null && object.kind == NodeKind.Identifier && object.resolvedSym == param && (n.data as MemberExprData).property != next!.field) return;
		forEachChild(n, visit);
	};
	visit(body);
	return alone;
}

function unaddressed(n: Node): Node {
	let at = n;
	while (at.kind == NodeKind.HiddenDeref || at.kind == NodeKind.HiddenAddr) at = (at.data as { expr: Node }).expr;
	return at;
}

function viewedText(arg: Node): string {
	let at: Node = arg;
	while (true) {
		const base = at.kind == NodeKind.ArrayAccess ? (isViewFormal(at.nodeType) ? pathBase(at) : null)
			: at.kind == NodeKind.Identifier || at.kind == NodeKind.MemberExpr ? null : pathBase(at);
		if (base == null) return pathText(at);
		at = base;
	}
	return pathText(at);
}

// NIM-REF CK-140, applied to the unnamed view: a call that may move the buffer a writable view argument reads would
// leave the stores made through the view in the buffer it left, where C keeps them in a copy and JS in the live array.
function checkWritableLend(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32, rp: Place, b: BufferSlot, lent: Node): void {
	if (!mayMoveLentBuffer(ctx, scope, call, passed, ri, rp, b)) return;
	const g = calleeName(call);
	addOnce(ctx, `cannot pass '${viewedText(lent)}' as a writable Span to ${g}: ${g} may resize or replace the array it views another way, which would lose the writes made through it — take the array by 'ref', or declare the parameter Readonly<Span> if ${g} only reads it`, lent);
}

function mayMoveLentBuffer(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32, rp: Place, b: BufferSlot): boolean {
	if (b.view || (!b.cell && !othersResize(scope, rp, b, passed, ri))) return false;
	const place = b.cell ? "" : lendPlace(b.atRoot ? rp.root : null, b.field);
	return calleeMayMoveLent(partitionsWalk(ctx), call, b.elem, b.cell, place) || (!b.cell && writtenBesideByAddress(ctx, scope, call, passed, ri, rp));
}

function viewedElements(t: Type | null, seen: Type[], out: Type[]): void {
	const at = skipModifier(t);
	if (at == null || seen.includes(at)) return;
	seen.push(at);
	if (at.kind == TypeKind.Span) {
		if (at.typeReturn != null) out.push(at.typeReturn);
		return;
	}
	if (at.kind == TypeKind.GenericInstance) viewedElements(at.typeReturn ?? at.typeExtra, seen, out);
	for (const member of at.typeChildren) viewedElements(member, seen, out);
}

// NIM-REF CK-140, applied to the unnamed value that holds a view: a literal's readonly views are cut again from the
// copy the call keeps, but a view inside what a call returned stays in the buffer it was cut from.
function checkHeldViews(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32, holder: Node | null): void {
	const at = unconverted(holder);
	if (at == null || !holdsViewInStruct(at.nodeType)) return;
	match (at.kind) {
		NodeKind.ConditionalExpr => {
			checkHeldViews(ctx, scope, call, passed, ri, (at.data as ConditionalExprData).ternaryConsequent);
			checkHeldViews(ctx, scope, call, passed, ri, (at.data as ConditionalExprData).ternaryAlternate);
		},
		NodeKind.ObjectLiteral => {
			const d = at.data as ObjectLiteralData;
			for (let i = 0; i < d.properties.length; i += 1) {
				const field = declaredFieldType(at.nodeType, d.keys[i]);
				if (!isViewFormal(field)) checkHeldViews(ctx, scope, call, passed, ri, d.properties[i]);
				else if (!isReadonlyView(skipModifier(field))) {
					const rp = elementOfView(scope, { node: d.properties[i], formal: field });
					const b = rp != null ? bufferOf(rp) : null;
					if (b != null) checkWritableLend(ctx, scope, call, passed, ri, rp!, b, d.properties[i]);
				}
			}
		},
		NodeKind.CallExpr => {
			const elements: Type[] = [];
			viewedElements(at.nodeType, [], elements);
			const sources: Node[] = [];
			viewCallSources(at, sources);
			for (const source of sources) {
				const p = placeOf(scope, source);
				if (p == null || p.root == null) {
					checkHeldViews(ctx, scope, call, passed, ri, source);
					continue;
				}
				for (const elem of elements) {
					for (const rp of arrayPlacesUnder(p, source.nodeType, elem)) {
						const b = bufferOf(rp);
						if (b == null || !mayMoveLentBuffer(ctx, scope, call, passed, ri, rp, b)) continue;
						const g = calleeName(call);
						addOnce(ctx, `cannot pass what ${calleeName(at)} returns to ${g}: it holds a view of an array of '${pathText(source)}', which ${g} may resize or replace while the view reads it — take the view after the change, or copy what it reads`, at);
						return;
					}
				}
			}
		},
		_ => {},
	};
}

function elementOf(p: Place, elem: Type | null): Place {
	const steps: PlaceStep[] = p.steps.slice();
	steps.push({ kind: StepKind.Index, field: "", index: IndexKind.Unknown, constant: 0, indexSym: null, checked: false, inUnion: false, type: elem });
	return { root: p.root, rootKind: p.rootKind, steps, aliasSteps: p.aliasSteps, written: p.written };
}

function borrowedPlaces(scope: PlaceScope, r: Passed): Place[] {
	const own = placeOf(scope, r.node);
	if (own != null) return own.root != null ? [own] : [];
	const elem = skipModifier(r.formal)!.typeReturn;
	return sourcesOf(scope, r.node).filter((p: Place): boolean => p.root != null).map((p: Place): Place => elementOf(p, elem));
}

function checkBorrow(ctx: CheckerContext, scope: PlaceScope, call: Node, passed: Passed[], ri: int32): void {
	const r = passed[ri];
	const g = calleeName(call);
	for (const rp of borrowedPlaces(scope, r)) {
		const b = bufferOf(rp);
		if (b == null) continue;
		for (let ai = ri + 1; ai < passed.length; ai += 1) {
			const change = laterResize(ctx, scope, rp, b, passed[ai].node);
			if (change == "") continue;
			addOnce(ctx, `cannot pass '${pathText(r.node)}' as a Borrow to ${g}: a later argument ${change}, which moves the element — do that before the call, into a local`, r.node);
			return;
		}
		if (calleeMayResize(partitionsWalk(ctx), call, b.elem) && othersResize(scope, rp, b, passed, ri)) {
			addOnce(ctx, `cannot pass '${pathText(r.node)}' as a Borrow to ${g}: it is an element of an array ${g} can reach another way and may resize or replace, which moves or frees the element — pass a copy, or read it before the call`, r.node);
			return;
		}
	}
}

export function checkCallExclusivity(ctx: CheckerContext, scope: PlaceScope, call: Node): void {
	const passed = passedOf(call);
	for (let i = 0; i < passed.length; i += 1) {
		checkHeldViews(ctx, scope, call, passed, i, passed[i].node);
		if (call.kind == NodeKind.NewExpr) {
			if (isViewFormal(passed[i].formal)) checkView(ctx, scope, call, passed, i);
			continue;
		}
		if (isRefFormal(passed[i].formal)) checkRef(ctx, scope, call, passed, i);
		else if (isViewFormal(passed[i].formal)) checkView(ctx, scope, call, passed, i);
		else if (isBorrowFormal(passed[i].formal)) checkBorrow(ctx, scope, call, passed, i);
	}
}
