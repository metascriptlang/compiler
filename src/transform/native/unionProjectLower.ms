import { Node, NodeKind, NodeFlag, TypeKind, Type, SourceLocation, HiddenStdConvData, TypeAssertionData, MemberExprData, BinaryExprData, HiddenDerefData, ArrayAccessData } from "../../ast/node";
import { isSlotUnion, projectTagUnionMember, objectHolderSlots, declaredTagUnionOf } from "../../checker/fit";
import { isMaybeType, isTagCarriedUnion, peelTransparentInstance, instantiatedUnionBehind, unwrapRefNullUnion, typeDisplayName, unionMemberDisplay, isDiscriminatedUnion, getDiscriminantName, int32Type, booleanType, stringType, isLiteralSet } from "../../checker/types";
import { forEachChild } from "../../ast/visitor";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { TransformContext } from "../context";
import { brandErasedType, eraseBrandTypes } from "../coercion/brandErase";
import { checkedFnBodyStmts } from "../testUtil";
import { walkNode, uncheckedRoutine } from "../walker";
import { makeBinary, makeBool, makeCall, makeConditional, makeTypedIdentResolved, makeMember, makeNumber, makeString, compilerProcRef, generatedProcRef, enumToStringSym } from "../util";

export function projectNarrowedUnions(program: Node, ctx: TransformContext): Node {
	walkNode(program, projectNode);
	return program;
}

function projectNode(node: Node): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.Identifier || node.kind == NodeKind.MemberExpr) return projectNarrowedRead(node);
	if (node.kind == NodeKind.HiddenSubConv && node.variantSlot > 0) return unnestProjection(node);
	if (node.kind == NodeKind.HiddenAddr) return restoreAddressedUnion(node);
	if (node.kind == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "instanceof") return lowerUnionInstanceof(node);
	return node;
}

function projectNarrowedRead(node: Node): Node {
	if (node.nodeType == null || (node.nodeType.kind == TypeKind.Union && !isLiteralSet(node.nodeType))) return node;
	const read = instantiatedUnionBehind(peelTransparentInstance(node.nodeType));
	if (read.kind == TypeKind.Union && !isLiteralSet(read)) return node;
	const declared = declaredTagUnionOf(node);
	if (declared == null) return node;
	const projected = projectTagUnionMember(node, brandErasedType(declared), read);
	if (projected != null as unknown as Node) return projected;
	return node;
}

function restoreAddressedUnion(addr: Node): Node {
	const d = addr.data as HiddenDerefData;
	const held = addr.nodeType == null || addr.nodeType.typeReturn == null ? null : instantiatedUnionBehind(addr.nodeType.typeReturn);
	if (held == null || held.kind != TypeKind.Union || d.expr.kind != NodeKind.HiddenSubConv || d.expr.variantSlot <= 0) return addr;
	const source = (d.expr.data as HiddenStdConvData).convExpr;
	if (isLocation(source)) d.expr = source;
	return addr;
}

function unnestProjection(outer: Node): Node {
	const d = outer.data as HiddenStdConvData;
	if (instantiatedUnionBehind(d.convType).kind == TypeKind.Union) return outer;
	if (isMaybeType(d.convType) && d.convType.typeReturn != null && isTagCarriedUnion(d.convType.typeReturn)) return outer;
	let leaf: Node = d.convExpr;
	while (leaf != null && leaf.kind == NodeKind.TypeAssertion) leaf = (leaf.data as TypeAssertionData).asExpr;
	if (leaf == null || leaf.kind != NodeKind.HiddenSubConv || leaf.variantSlot != outer.variantSlot) return outer;
	if (leaf == d.convExpr) {
		d.convExpr = (leaf.data as HiddenStdConvData).convExpr;
		return outer;
	}
	return d.convExpr;
}

function isClassMember(m: Type): boolean {
	return m.kind == TypeKind.Ref && m.typeReturn != null && m.typeReturn.kind == TypeKind.Struct;
}

function isLocation(n: Node): boolean {
	if (n == null) return false;
	if (n.kind == NodeKind.Identifier) return true;
	if (n.kind == NodeKind.MemberExpr) return isLocation((n.data as MemberExprData).object);
	if (n.kind == NodeKind.HiddenDeref) return isLocation((n.data as HiddenDerefData).expr);
	if (n.kind == NodeKind.ArrayAccess) {
		const ad = n.data as ArrayAccessData;
		return isLocation(ad.array) && (ad.index.kind == NodeKind.Identifier || ad.index.kind == NodeKind.NumberLiteral);
	}
	return false;
}

function lowerUnionInstanceof(node: Node): Node {
	const d = node.data as BinaryExprData;
	if (d.left.nodeType == null || !isLocation(d.left)) return node;
	const held = instantiatedUnionBehind(d.left.nodeType);
	const loc = node.location;
	if (isSlotUnion(held)) return slotInstanceof(d.left, held, d.right, loc);
	if (!isMaybeType(held) || held.typeReturn == null || !isSlotUnion(instantiatedUnionBehind(held.typeReturn))) return node;
	const payload = makeMember(cloneNodeKeepSem(d.left), "value", loc);
	payload.nodeType = held.typeReturn;
	const present = makeMember(d.left, "present", loc);
	present.nodeType = booleanType();
	return makeBinary(present, "&&", slotInstanceof(payload, instantiatedUnionBehind(held.typeReturn), d.right, loc), loc);
}

function slotInstanceof(u: Node, ut: Type, cls: Node, loc: SourceLocation): Node {
	let anyMember: Node | null = null;
	for (let vi = 0; vi < ut.typeChildren.length; vi += 1) {
		const m = ut.typeChildren[vi];
		if (!isClassMember(m)) continue;
		const tag = makeMember(cloneNodeKeepSem(u), "_tag", loc);
		tag.nodeType = int32Type();
		const isSlot = makeBinary(tag, "==", makeNumber(vi, loc), loc);
		const inst = makeBinary(projectTagUnionMember(cloneNodeKeepSem(u), ut, m), "instanceof", cloneNodeKeepSem(cls), loc);
		inst.nodeType = booleanType();
		const term = makeBinary(isSlot, "&&", inst, loc);
		anyMember = anyMember == null ? term : makeBinary(anyMember, "||", term, loc);
	}
	return anyMember == null ? makeBool(false, loc) : anyMember;
}

function checkedProjectionSource(n: Node, anySource: boolean = false): Type | null {
	if (n == null || n.kind != NodeKind.HiddenSubConv || n.variantSlot <= 0) return null;
	const d = n.data as HiddenStdConvData;
	if ((instantiatedUnionBehind(d.convType).kind == TypeKind.Union && !isLiteralSet(d.convType)) || isMaybeType(d.convType)) return null;
	const ut = d.convExpr.nodeType;
	if (ut == null || isMaybeType(ut) || !isSlotUnion(ut) || (!anySource && !isLocation(d.convExpr))) return null;
	return ut;
}

export function memberLabels(ut: Type): string[] {
	const labels: string[] = [];
	const du = isDiscriminatedUnion(ut);
	for (let vi = 0; vi < ut.typeChildren.length; vi += 1) {
		if (du && vi + 1 < ut.typeNames.length) {
			const stored = ut.typeNames[vi + 1];
			const dot = stored.lastIndexOf(".");
			labels.push(getDiscriminantName(ut) + " = " + (dot >= 0 ? stored.slice(dot + 1, stored.length) : stored));
		} else {
			labels.push(unionMemberDisplay(ut.typeChildren[vi]));
		}
	}
	return labels;
}

function unionDisplay(ut: Type): string {
	if (ut.sym != null && ut.sym.name != "") return ut.sym.name;
	const names: string[] = [];
	for (const m of ut.typeChildren) names.push(unionMemberDisplay(m));
	return names.join(" | ");
}

export function accessHead(field: string, projection: Node, ut: Type): string {
	const target = (projection.data as HiddenStdConvData).convType;
	const member = isMaybeType(target) && target.typeReturn != null ? target.typeReturn : target;
	const what = field != "" ? `field '${field}'` : `member '${unionMemberDisplay(member)}'`;
	return `${what} is not accessible for type '${unionDisplay(ut)}' using '`;
}

export function checkVariantReads(program: Node, ctx: TransformContext, jsBackend: boolean): Node {
	if (!jsBackend && !ctx.rangeChecks) return program;
	guardVariantReads(program, ctx, jsBackend);
	return program;
}

function guardVariantReads(node: Node, ctx: TransformContext, jsBackend: boolean): void {
	if (node == null || (!jsBackend && uncheckedRoutine(node))) return;
	if (!jsBackend && node.kind == NodeKind.HiddenSubConv && node.flags.has(NodeFlag.ObjectSlot)) {
		guardObjectSlot(node, ctx);
		forEachChild(node, (c: Node): void => guardVariantReads(c, ctx, jsBackend));
		return;
	}
	if (!jsBackend && node.kind == NodeKind.TypeAssertion && !node.flags.has(NodeFlag.ConvCheck)) {
		const cast = (node.data as TypeAssertionData).asExpr;
		if (cast != null && cast.kind == NodeKind.HiddenSubConv && !cast.flags.has(NodeFlag.ConvCheck)) {
			forEachChild(cast, (c: Node): void => guardVariantReads(c, ctx, jsBackend));
			return;
		}
	}
	if (node.kind == NodeKind.MemberExpr) {
		const md = node.data as MemberExprData;
		const deref = md.object.kind == NodeKind.HiddenDeref ? md.object.data as HiddenDerefData : null;
		if (deref != null) {
			if (jsBackend && deref.expr.kind == NodeKind.Identifier) deref.expr = projectNarrowedRead(deref.expr);
			guardProjection(deref.expr, md.property, ctx, jsBackend, false);
		} else {
			if (jsBackend && md.object.kind == NodeKind.Identifier) md.object = projectNarrowedRead(md.object);
			guardProjection(md.object, md.property, ctx, jsBackend, false);
		}
	}
	if (!jsBackend) guardProjection(node, "", ctx, jsBackend, node.flags.has(NodeFlag.ConvCheck));
	forEachChild(node, (c: Node): void => guardVariantReads(c, ctx, jsBackend));
}

function guardProjection(p: Node, field: string, ctx: TransformContext, jsBackend: boolean, anySource: boolean): void {
	if (!jsBackend && p != null && p.flags.has(NodeFlag.ObjectSlot)) return;
	const ut = checkedProjectionSource(p, anySource);
	if (ut == null) return;
	const d = p.data as HiddenStdConvData;
	const loc = p.location;
	if (jsBackend) {
		guardProjectionJS(p, field, ctx, ut, d, loc);
		return;
	}
	const u = d.convExpr;
	const labels = memberLabels(ut).join("|");
	const check = isLocation(u) ? "msVariantAccess" : "msVariantAccessVal";
	const access = makeCall(generatedProcRef(ctx, check, loc), [u, makeNumber(p.variantSlot - 1, loc), makeString(accessHead(field, p, ut), loc), makeString(labels, loc)], loc);
	access.nodeType = ut;
	d.convExpr = access;
}

function guardObjectSlot(p: Node, ctx: TransformContext): void {
	const d = p.data as HiddenStdConvData;
	const source = d.convExpr.nodeType;
	const carried = source != null && isMaybeType(source);
	const ut = carried ? source!.typeReturn : source;
	const member = d.convType.kind == TypeKind.Union ? unwrapRefNullUnion(d.convType) : d.convType;
	if (ut == null || member == null || !isSlotUnion(ut)) throw new Error(`internal: an object-slot projection to ${typeDisplayName(d.convType)} reads no tagged union`);
	const holders = objectHolderSlots(ut, member);
	if (holders.length == 0) throw new Error(`internal: '${unionDisplay(ut)}' has no slot holding ${typeDisplayName(member)}`);
	let mask = 0;
	for (const h of holders) {
		if (h > 52) throw new Error(`internal: '${unionDisplay(ut)}' holds an object in slot ${h}, past the 53 slots a conversion check can name`);
		let bit = 1;
		for (let i = 0; i < h; i += 1) bit = bit * 2;
		mask += bit;
	}
	const loc = p.location;
	const u = d.convExpr;
	const check = carried ? "msMaybeVariantObject" : isLocation(u) ? "msVariantObject" : "msVariantObjectVal";
	const access = makeCall(generatedProcRef(ctx, check, loc), [u, makeNumber(mask, loc), makeString(accessHead("", p, ut), loc), makeString(memberLabels(ut).join("|"), loc)], loc);
	access.nodeType = source;
	d.convExpr = access;
	if (carried) p.flags = p.flags.incl(NodeFlag.NoFieldCheck);
}

export function discriminantValue(ut: Type, slot: int32, loc: SourceLocation): Node | null {
	const en = ut.typeExtra;
	if (en == null || en.kind != TypeKind.Enum || slot + 1 >= ut.typeNames.length) return null;
	const stored = ut.typeNames[slot + 1];
	const dot = stored.lastIndexOf(".");
	const bare = dot >= 0 ? stored.slice(dot + 1, stored.length) : stored;
	for (let i = 0; i < en.typeNames.length; i += 1) {
		if (en.typeNames[i] != bare) continue;
		const v = i < en.typeChildren.length ? en.typeChildren[i].typeValue : i;
		return makeNumber(v, loc);
	}
	return null;
}

function guardProjectionJS(p: Node, field: string, ctx: TransformContext, ut: Type, d: HiddenStdConvData, loc: SourceLocation): void {
	if (!isDiscriminatedUnion(ut)) return;
	const u = d.convExpr;
	const want = discriminantValue(ut, p.variantSlot - 1, loc);
	if (want == null) return;
	const disc = getDiscriminantName(ut);
	const same = makeBinary(makeMember(cloneNodeKeepSem(u), disc, loc), "==", want, loc);
	const en = ut.typeExtra;
	if (en == null) return;
	const actual = makeCall(makeTypedIdentResolved(enumToStringSym(ctx, en), null, loc), [makeMember(cloneNodeKeepSem(u), disc, loc)], loc);
	actual.nodeType = stringType();
	const fail = makeCall(compilerProcRef(ctx, "msFieldError", loc), [makeString(accessHead(field, p, ut) + disc + " = ", loc), actual], loc);
	const guarded = makeConditional(same, u, fail, loc);
	guarded.nodeType = ut;
	d.convExpr = guarded;
}

function slotReads(n: Node, found: Node[]): void {
	if (n.kind == NodeKind.HiddenSubConv && n.variantSlot > 0) found.push(n);
	forEachChild(n, (c: Node): void => slotReads(c, found));
}

test "a read narrowed to a brand's base is projected from the declared union's brand slot" {
	const body = checkedFnBodyStmts(`function holds(h: Holds): int32 {
		if (typeof h == "string") return 1;
		return h.length as int32;
	}
	type Bytes = uint8[] & { __brand: "Bytes" };
	type Holds = string | Bytes;`, (p: Node, ctx: TransformContext): Node => projectNarrowedUnions(eraseBrandTypes(p, ctx), ctx));
	assert body != null && body.length == 2;
	const found: Node[] = [];
	slotReads(body[1], found);
	assert found.length == 1, `slot reads: ${found.length}`;
	const read = (found[0].data as HiddenStdConvData).convExpr;
	const slot = found[0].variantSlot - 1;
	const declared = read.resolvedSym!.symbolType!.typeChildren[slot];
	assert declared.kind == TypeKind.Distinct, `slot ${slot} holds ${declared.kind}`;
	assert found[0].nodeType == declared.typeReturn && read.nodeType!.typeChildren[slot] == declared.typeReturn;
}
