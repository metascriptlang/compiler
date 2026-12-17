import { Node, NodeKind, CallExprData, NumberLiteralData, MemberExprData, ArrayAccessData, HiddenDerefData, HiddenStdConvData, TypeAssertionData, MoveExprData, NodeFlag, SymbolFlag, AttachedOp, Symbol, Type, TypeKind, TypeFlag } from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { hasFlag } from "../../checker/symbol";
import { declaresUserHook } from "../../checker/instantiate";
import { peelToStructOrUnion, isMaybeType, isStructType, isIterator, isIteratorResult, needsValueCopy, isPlainDataType, valueCopyRepr, distinctBody, skipModifier, matchUnionBehindInstance, unwrapRefNullUnion, unwrapMaybeType } from "../../checker/types";
import { RaiserOpcode, RaiserRegClass, inRefFile, raiserABC } from "../../raiser/bytecode";
import { raiserConstString, raiserNil, raiserBool, RaiserValueKind } from "../../raiser/value";
import { RaiserCompState, emitInst, allocBlock, allocDyn, allocRef, allocWord, emitLoadConst, emitBranchIfFalsy, emitJumpPlaceholder, patchJumpTo, emitAbxPlaceholder, patchAbxTo, codeLen, allocBool, allocReg, classOfReg, resolveLocal, resolveGlobal, addConst } from "./context";
import { getOpByKey, requireOpByKey, sameOpSym } from "../c/types";
import { makeCall, makeTypedIdentResolved } from "../../transform/util";
import { raiserFlatCellUnion, raiserBareUnion, raiserStructSlotUnion, raiserPackedEligible } from "../../analyzer/classify";
import { isUnionSlotLocation } from "../../analyzer/alias";
import { userHookOf, maybePayloadRunsCopyHook, sinkRunsUserOnMove } from "../../transform/lowering/destructorLifting";
import { blockElementAccess, refuseUnboundIdentifier, storedFramePlace, copyPackedExpr, movePackedExpr, compileExpr, compileIndex, isAddressIdentifier, isAddressValue, storeStructAt, pointerDerefOf, compileAddressOperand, inlineFieldOffset, compileInlineAddress, compileFieldOwner, storeInlineField, releaseSunkCell, sunkCellRegister, emitIntConst, addressedMemberOf, storeInlinePart, isCountedInline, storeInlineCounted, countedStoreMode, zeroInlineCountedField, destroyInlineCounted, holdInlineCounted, inlineCountedToCell, storeCountedAt, zeroCountedAt, holdCountedAt, addressCountedToCell } from "./expressions";
import { allocPackedValue, emitPackedCopy, isCountedBlock, emitReleaseCounted, emitPackedToAddress, emitAddressToPacked, emitPackedToLegacy } from "./packedValues";
import { allocFor, fieldInst, aggregateAssignPlan, isUnionCell, emitValueCopy, emitZeroValue, nullIsZeroValue, emitCellSwap, isInPlaceCell, isNilBranch, emitZeroNilElements, addressedStructOf, slotUncountedOf, slotCyclicOf, isInlineSlot, regClassOf, countedStructOf } from "./valueCopy";
import {
	ROW_INCREF, ROW_DECREF, ROW_DECREF_CYCLIC, ROW_CLEAR, ROW_SINK, ROW_SHARE, ROW_KEPT, ROW_COPY_VALUE, ROW_STR_APPEND, ROW_STR_APPEND_CHAR, ROW_STR_APPEND_CODEPOINT, ROW_TRACE, ROW_SET_LEN, ROW_UNOWNED_INC, ROW_UNOWNED_DEC, ROW_UNOWNED_ASSIGN,
	ownershipName, ownershipRow,
} from "./drcRows";

function placeOf(arg: Node): Node {
	return arg.kind == NodeKind.HiddenAddr ? placeOf((arg.data as HiddenDerefData).expr) : arg;
}

function clearedPlaceOf(s: RaiserCompState, arg: Node): Node {
	const place = placeOf(arg);
	if (place.kind != NodeKind.HiddenSubConv || !isUnionSlotLocation(place)) return place;
	const union = (place.data as HiddenStdConvData).convExpr;
	if (!unionHoldsItsMember(union.nodeType)) throw new Error(`internal: a move out of a union arm at ${s.funcMap.modulePath}:${place.location.line}:${place.location.column} clears a union the Raiser does not hold as its member's own value`);
	return clearedPlaceOf(s, union);
}

function unionHoldsItsMember(type: Type | null): boolean {
	const t = skipModifier(type);
	if (t == null) return false;
	const u = matchUnionBehindInstance(t);
	return u.kind == TypeKind.Union && (raiserBareUnion(u) || raiserStructSlotUnion(u) || raiserFlatCellUnion(u));
}

function refRegister(s: RaiserCompState, name: string, arg: Node): int32 {
	const place = placeOf(arg);
	const reg = compileExpr(s, place);
	if (inRefFile(classOfReg(s, reg))) return reg;
	if (!holdsUnion(place.nodeType)) throw new Error(`internal: ${name} reached a ${classOfReg(s, reg).toString()} register at ${s.funcMap.modulePath}:${arg.location.line}:${arg.location.column}, and Raiser lowers it only on a register of the ref file or a union slot, nullable or not, holding a scalar`);
	const boxed = allocDyn(s);
	emitInst(s, raiserABC(RaiserOpcode.Move, boxed, reg, 0));
	return boxed;
}

function emitPlaceStore(s: RaiserCompState, name: string, place: Node, value: int32): void {
	if (place.kind == NodeKind.Identifier) {
		const global = resolveGlobal(s, place.resolvedSym);
		if (global >= 0) {
			emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, value, global, 0));
			return;
		}
		const local = resolveLocal(s, place.resolvedSym);
		if (local >= 0) {
			emitInst(s, raiserABC(RaiserOpcode.Move, local, value, 0));
			return;
		}
		refuseUnboundIdentifier(s, place);
		return;
	} else if (place.kind == NodeKind.MemberExpr) {
		if (storeInlinePart(s, place, value)) return;
		const d = place.data as MemberExprData;
		const objReg = compileFieldOwner(s, d.object);
		const nameIdx = addConst(s, raiserConstString(d.property));
		emitInst(s, fieldInst(s, d.object.nodeType, d.property, RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, objReg, nameIdx, value));
		return;
	} else if (place.kind == NodeKind.ArrayAccess) {
		const d = place.data as ArrayAccessData;
		const arrReg = compileExpr(s, d.array);
		emitInst(s, raiserABC(RaiserOpcode.StoreIndex, arrReg, compileIndex(s, d.index), value));
		return;
	}
	else if (place.kind == NodeKind.HiddenDeref) {
		const pointer = compileExpr(s, (place.data as HiddenDerefData).expr);
		if (classOfReg(s, pointer) == RaiserRegClass.Word && addressedStructOf(s, place.nodeType) != null) {
			throw new Error(`internal: ${name} stores a whole struct through its address, which no ownership row does`);
		}
		emitInst(s, raiserABC(RaiserOpcode.StoreDeref, pointer, 0, value));
		return;
	}
	throw new Error(`internal: ${name} stores into a ${place.kind.toString()}, which Raiser has no store for`);
}

function localOfPlace(s: RaiserCompState, place: Node): int32 {
	return place.kind == NodeKind.Identifier && resolveGlobal(s, place.resolvedSym) < 0 ? resolveLocal(s, place.resolvedSym) : -1;
}

function heldPastStore(s: RaiserCompState, dest: Node, held: int32): int32 {
	if (held != localOfPlace(s, placeOf(dest))) return held;
	const old = allocReg(s, classOfReg(s, held));
	emitInst(s, raiserABC(RaiserOpcode.Move, old, held, 0));
	return old;
}

function emitClear(s: RaiserCompState, name: string, arg: Node, leavesEmptyArray: boolean = true): void {
	const place = clearedPlaceOf(s, arg);
	const local = localOfPlace(s, place);
	if (local >= 0) {
		emitInst(s, raiserABC(RaiserOpcode.WasMoved, local, 0, 0));
		return;
	}
	if (leavesEmptyArray && isPlainDataType(place.nodeType, (owner: Type): boolean => declaresUserHook(s.funcMap.instantiation, owner))) {
		if (needsValueCopy(place.nodeType) && !movedIntoPackedStorage(s, place)) emitKeptCopy(s, name, place);
		return;
	}
	const nilIsZero = nullIsZeroValue(place.nodeType);
	if (needsValueCopy(place.nodeType) ? !(leavesEmptyArray && (isArrayType(place.nodeType) || nilIsZero)) : !leavesEmptyArray && nilIsZero) {
		const cleared = allocReg(s, RaiserRegClass.Ref);
		emitLoadConst(s, cleared, raiserNil());
		emitPlaceStore(s, name, place, cleared);
		return;
	}
	emitPlaceStore(s, name, place, emitZeroValue(s, place.nodeType));
}

function movedIntoPackedStorage(s: RaiserCompState, place: Node): boolean {
	const moved = s.packedMoveAt == codeLen(s) && s.packedMoveSource != null && samePlace(s.packedMoveSource, place);
	s.packedMoveAt = -1;
	return moved;
}

function emitKeptCopy(s: RaiserCompState, name: string, place: Node): void {
	const temp = moveTempOf(s, place);
	const source = temp >= 0 ? temp : refRegister(s, name, place);
	const copied = emitValueCopy(s, source, place.nodeType);
	if (copied == source) emitInst(s, raiserABC(RaiserOpcode.RcInc, source, 0, 0));
	else if (temp >= 0) emitInst(s, raiserABC(RaiserOpcode.Move, temp, copied, 0));
	else emitPlaceStore(s, name, place, copied);
}

function moveTempOf(s: RaiserCompState, place: Node): int32 {
	const bound = s.moveTempAt == codeLen(s) && s.moveTempSource != null && samePlace(s.moveTempSource, place);
	s.moveTempAt = -1;
	return bound ? s.moveTempReg : -1;
}

function samePlace(a: Node, b: Node): boolean {
	if (isHiddenConversion(a)) return samePlace((a.data as HiddenStdConvData).convExpr, b);
	if (isHiddenConversion(b)) return samePlace(a, (b.data as HiddenStdConvData).convExpr);
	if (a.kind != b.kind) return false;
	return match (a.kind) {
		NodeKind.Identifier => a.resolvedSym != null && a.resolvedSym === b.resolvedSym,
		NodeKind.MemberExpr => (a.data as MemberExprData).property == (b.data as MemberExprData).property && samePlace((a.data as MemberExprData).object, (b.data as MemberExprData).object),
		NodeKind.ArrayAccess => samePlace((a.data as ArrayAccessData).array, (b.data as ArrayAccessData).array) && sameIndex((a.data as ArrayAccessData).index, (b.data as ArrayAccessData).index),
		NodeKind.HiddenDeref | NodeKind.HiddenAddr => samePlace((a.data as HiddenDerefData).expr, (b.data as HiddenDerefData).expr),
		NodeKind.TypeAssertion => (a.data as TypeAssertionData).asType == (b.data as TypeAssertionData).asType && samePlace((a.data as TypeAssertionData).asExpr, (b.data as TypeAssertionData).asExpr),
		_ => false,
	};
}

function isHiddenConversion(n: Node): boolean {
	return n.kind == NodeKind.HiddenSubConv || n.kind == NodeKind.HiddenStdConv;
}

function sameIndex(a: Node, b: Node): boolean {
	if (a.kind == NodeKind.NumberLiteral && b.kind == NodeKind.NumberLiteral) return (a.data as NumberLiteralData).value == (b.data as NumberLiteralData).value;
	return samePlace(a, b);
}

function emitRebind(s: RaiserCompState, name: string, dest: Node, incoming: int32, oldSource: int32): void {
	const old = heldPastStore(s, dest, oldSource);
	emitPlaceStore(s, name, placeOf(dest), incoming);
	emitInst(s, raiserABC(RaiserOpcode.RcDec, old, 0, 0));
}

function emitAssignInPlace(s: RaiserCompState, name: string, dest: Node, incoming: int32, oldSource: int32, plan: int32): void {
	if (placeOf(dest).kind == NodeKind.HiddenDeref) {
		emitInst(s, raiserABC(RaiserOpcode.AssignInPlace, oldSource, incoming, plan));
		return;
	}
	const incomingHeld = isNilBranch(s, incoming);
	const rebindIncomingNil = emitJumpPlaceholder(s);
	patchJumpTo(s, incomingHeld, codeLen(s));
	const destinationHeld = isNilBranch(s, oldSource);
	patchJumpTo(s, rebindIncomingNil, codeLen(s));
	emitRebind(s, name, dest, incoming, oldSource);
	const toEnd = emitJumpPlaceholder(s);
	patchJumpTo(s, destinationHeld, codeLen(s));
	emitInst(s, raiserABC(RaiserOpcode.AssignInPlace, oldSource, incoming, plan));
	patchJumpTo(s, toEnd, codeLen(s));
}

// A union's arms are cells of different shapes, so a named place takes the incoming arm's cell; a place behind a
// pointer keeps the in-place write every holder of the pointer sees.
function unionRebindsAt(place: Node): boolean {
	const t = peelToStructOrUnion(valueCopyRepr(place.nodeType));
	return place.kind != NodeKind.HiddenDeref && t != null && t.kind == TypeKind.Union;
}

function emitStoreInto(s: RaiserCompState, name: string, dest: Node, incoming: int32, overZero: boolean = false): void {
	const oldSource = refRegister(s, name, dest);
	const plan = aggregateAssignPlan(s, placeOf(dest).nodeType);
	if (plan >= 0 && !unionRebindsAt(placeOf(dest))) {
		emitAssignInPlace(s, name, dest, incoming, oldSource, plan);
		return;
	}
	if (!isInPlaceCell(s, placeOf(dest).nodeType)) {
		emitRebind(s, name, dest, incoming, oldSource);
		return;
	}
	if (placeOf(dest).kind == NodeKind.HiddenDeref && !isMaybeHeld(placeOf(dest).nodeType)) {
		emitCellSwap(s, oldSource, incoming, placeOf(dest).nodeType);
		emitInst(s, raiserABC(RaiserOpcode.RcDec, incoming, 0, 0));
		return;
	}
	const incomingHeld = isNilBranch(s, incoming);
	const rebindIncomingNil = emitJumpPlaceholder(s);
	patchJumpTo(s, incomingHeld, codeLen(s));
	const destinationHeld = isNilBranch(s, oldSource);
	patchJumpTo(s, rebindIncomingNil, codeLen(s));
	emitRebind(s, name, dest, incoming, oldSource);
	const toEnd = emitJumpPlaceholder(s);
	patchJumpTo(s, destinationHeld, codeLen(s));
	emitCellSwap(s, oldSource, incoming, placeOf(dest).nodeType);
	if (overZero && runsUserDestroy(s.funcMap.instantiation, placeOf(dest).nodeType, []) && zeroCellFreesPartwise(s, placeOf(dest).nodeType)) freeZeroCell(s, incoming, placeOf(dest).nodeType);
	else emitInst(s, raiserABC(RaiserOpcode.RcDec, incoming, 0, 0));
	patchJumpTo(s, toEnd, codeLen(s));
}

function zeroCellFreesPartwise(s: RaiserCompState, type: Type | null): boolean {
	const t = skipModifier(type);
	if (t == null || !isStructType(t)) return false;
	const uncounted = slotUncountedOf(t);
	for (let i = 0; i < t.typeNames.length; i += 1) {
		const fieldType = skipModifier(t.typeChildren[i]);
		if (fieldType == null || uncounted[i] || isInlineSlot(s, t, i) || !inRefFile(regClassOf(s, fieldType))) continue;
		if (isInPlaceCell(s, fieldType)) {
			if (!zeroCellFreesPartwise(s, fieldType)) return false;
			continue;
		}
		const nullableClass = fieldType.kind == TypeKind.Union ? unwrapRefNullUnion(fieldType) : null;
		if (fieldType.kind != TypeKind.String && fieldType.kind != TypeKind.Array && fieldType.kind != TypeKind.Ref && nullableClass == null) return false;
	}
	return true;
}

function freeZeroCell(s: RaiserCompState, cell: int32, type: Type | null): void {
	emitReleaseCountedFields(s, cell, type);
	freeInPlaceFieldCells(s, cell, type);
	emitInst(s, raiserABC(RaiserOpcode.WasMoved, cell, 1, 0));
}

function holdsUnion(type: Type | null): boolean {
	const shown = skipModifier(type);
	const held = shown != null && isMaybeType(shown) && shown.typeReturn != null ? skipModifier(shown.typeReturn) : shown;
	return held != null && held.kind == TypeKind.Union;
}

function emitSink(s: RaiserCompState, name: string, dest: Node, src: Node, overZero: boolean = false): void {
	const place = placeOf(src);
	if (holdsUnion(placeOf(dest).nodeType) && !holdsUnion(place.nodeType)) {
		const reg = compileExpr(s, place);
		if (inRefFile(classOfReg(s, reg))) {
			emitStoreInto(s, name, dest, reg);
			return;
		}
		const boxed = allocDyn(s);
		emitInst(s, raiserABC(RaiserOpcode.Move, boxed, reg, 0));
		emitStoreInto(s, name, dest, boxed);
		return;
	}
	emitStoreInto(s, name, dest, refRegister(s, name, src), overZero);
}

function emitAppend(s: RaiserCompState, name: string, dest: Node, tail: int32): void {
	const held = refRegister(s, name, dest);
	const place = placeOf(dest);
	if (place.kind == NodeKind.Identifier && resolveLocal(s, place.resolvedSym) == held
		&& classOfReg(s, held) == RaiserRegClass.Ref && classOfReg(s, tail) == RaiserRegClass.Ref) {
		emitInst(s, raiserABC(RaiserOpcode.ConcatStrR, held, held, tail));
		return;
	}
	const joined = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.ConcatStr, joined, held, tail));
	emitRebind(s, name, dest, joined, held);
}

function emitAppendChar(s: RaiserCompState, name: string, dest: Node, code: Node): void {
	if (code.kind != NodeKind.NumberLiteral) throw new Error(`internal: Raiser has no lowering for ${name} of a code that is not a literal`);
	const tail = allocRef(s);
	emitLoadConst(s, tail, raiserConstString(String.fromCharCode((code.data as NumberLiteralData).value as int32)));
	emitAppend(s, name, dest, tail);
}

function emitAppendCodePoint(s: RaiserCompState, name: string, dest: Node, codePoint: Node): void {
	const point = compileExpr(s, codePoint);
	const block = allocBlock(s, [RaiserRegClass.Ref, classOfReg(s, point)]);
	emitInst(s, raiserABC(RaiserOpcode.Move, block + 1, point, 0));
	emitInst(s, raiserABC(RaiserOpcode.CallHost, block, addConst(s, raiserConstString("msStringFromCodePoint")), 1));
	emitAppend(s, name, dest, block);
	emitInst(s, raiserABC(RaiserOpcode.RcDec, block, 0, 0));
}

function emitShare(s: RaiserCompState, name: string, dest: Node, src: Node): void {
	const incoming = refRegister(s, name, src);
	emitInst(s, raiserABC(RaiserOpcode.RcInc, incoming, 0, 0));
	emitRebind(s, name, dest, incoming, refRegister(s, name, dest));
}

function emitCopyValue(s: RaiserCompState, name: string, dest: Node, src: Node): void {
	const source = refRegister(s, name, src);
	const copied = emitValueCopy(s, source, placeOf(src).nodeType);
	if (copied == source) emitInst(s, raiserABC(RaiserOpcode.RcInc, source, 0, 0));
	emitStoreInto(s, name, dest, copied);
}

function isMaybeHeld(type: Type | null): boolean {
	return isMaybeType(skipModifier(type));
}

function isCellType(type: Type | null): boolean {
	const t = valueCopyRepr(type);
	return isMaybeHeld(type) || isStructType(t) || isIterator(t) || isIteratorResult(t) || (t != null && isUnionCell(t));
}

function isCopiedAsValue(type: Type | null): boolean {
	const repr = valueCopyRepr(type);
	const t = repr != null && repr.kind == TypeKind.GenericInstance && repr.typeReturn != null && repr.typeReturn.kind == TypeKind.Union ? repr.typeReturn : repr;
	return isMaybeHeld(type) || (t != null && t.kind == TypeKind.Union && (t.typeFlags.has(TypeFlag.ValueUnion) || raiserFlatCellUnion(t)));
}

function copiesThroughArmHook(st: InstantiationState, type: Type | null): boolean {
	const held = skipModifier(type);
	return held != null && maybePayloadRunsCopyHook(st, held);
}

function isArrayType(type: Type | null): boolean {
	const t = valueCopyRepr(type);
	return t != null && t.kind == TypeKind.Array;
}

function isSizedArrayType(type: Type | null): boolean {
	const t = valueCopyRepr(type);
	return t != null && (t.kind == TypeKind.SizedArray || t.kind == TypeKind.Tuple);
}

function hasHookedDistinctLayer(st: InstantiationState, type: Type | null): boolean {
	for (let layer = skipModifier(type); layer != null && distinctBody(layer) != null; layer = skipModifier(distinctBody(layer))) {
		if (userHookOf(st, layer, AttachedOp.AttachedDestructor) != null || userHookOf(st, layer, AttachedOp.AttachedWasMoved) != null
			|| userHookOf(st, layer, AttachedOp.AttachedAsgn) != null || userHookOf(st, layer, AttachedOp.AttachedSink) != null
			|| userHookOf(st, layer, AttachedOp.AttachedDup) != null || userHookOf(st, layer, AttachedOp.AttachedTrace) != null) return true;
	}
	return false;
}

function hookOwnerOf(st: InstantiationState, type: Type): Type {
	let t = skipModifier(type) ?? type;
	if (hasHookedDistinctLayer(st, t)) return t;
	while (distinctBody(t) != null) t = skipModifier(distinctBody(t)) ?? t;
	return t;
}

function userHookAt(st: InstantiationState, type: Type, op: AttachedOp): Symbol | null {
	return userHookOf(st, hookOwnerOf(st, type), op);
}

function runsUserDestroy(st: InstantiationState, type: Type | null, open: Type[]): boolean {
	return runsUserHook(st, type, AttachedOp.AttachedDestructor, open);
}

function runsUserHook(st: InstantiationState, type: Type | null, op: AttachedOp, open: Type[]): boolean {
	const t = skipModifier(type);
	if (t == null || open.includes(t)) return false;
	if (userHookAt(st, t, op) != null) return true;
	open.push(t);
	const shape = valueCopyRepr(hookOwnerOf(st, t));
	if (shape != null && shape != t) return runsUserHook(st, shape, op, open);
	if (t.kind == TypeKind.SizedArray) return runsUserHook(st, t.typeReturn, op, open);
	if (!isStructType(t) && t.kind != TypeKind.Tuple && !(t.kind == TypeKind.Union && isUnionCell(t))) return false;
	for (const child of t.typeChildren) {
		if (runsUserHook(st, child, op, open)) return true;
	}
	return false;
}

function runsHookOnZeros(s: RaiserCompState, arg: Node): boolean {
	const place = placeOf(arg);
	return localOfPlace(s, place) >= 0 && nullIsZeroValue(place.nodeType) && runsUserDestroy(s.funcMap.instantiation, place.nodeType, []);
}

function isOpOf(st: InstantiationState, type: Type, op: AttachedOp, sym: Symbol): boolean {
	return sameOpSym(getOpByKey(type, op), sym) || sameOpSym(getOpByKey(hookOwnerOf(st, type), op), sym);
}

function runsDistinctHook(st: InstantiationState, call: CallExprData, type: Type | null): boolean {
	const own = skipModifier(type);
	if (own == null || distinctBody(own) == null || !hasHookedDistinctLayer(st, own)) return false;
	const sym = call.callee.resolvedSym;
	return sameOpSym(getOpByKey(own, AttachedOp.AttachedDestructor), sym) || sameOpSym(getOpByKey(own, AttachedOp.AttachedWasMoved), sym)
		|| sameOpSym(getOpByKey(own, AttachedOp.AttachedAsgn), sym) || sameOpSym(getOpByKey(own, AttachedOp.AttachedSink), sym);
}

function isCellHook(st: InstantiationState, call: CallExprData, flag: SymbolFlag): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || !hasFlag(sym, flag) || call.arguments.length != 1) return false;
	const type = placeOf(call.arguments[0]).nodeType;
	if (runsDistinctHook(st, call, type)) return false;
	return isCellType(type) || isSizedArrayType(type) || ((flag == SymbolFlag.WasMovedOp || flag == SymbolFlag.DestroyOp) && isArrayType(type));
}

function isLiftedCellOp(st: InstantiationState, call: CallExprData, op: AttachedOp): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || call.arguments.length != 2) return false;
	const type = placeOf(call.arguments[0]).nodeType;
	return type != null && isCellType(type) && !runsDistinctHook(st, call, type) && isOpOf(st, type, op, sym);
}

function isPackedValueOp(st: InstantiationState, call: CallExprData, op: AttachedOp): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || call.arguments.length == 0) return false;
	const type = placeOf(call.arguments[0]).nodeType;
	return type != null && raiserPackedEligible(st, type) && !runsDistinctHook(st, call, type) && isOpOf(st, type, op, sym);
}

function isSizedArrayCopy(st: InstantiationState, call: CallExprData): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || call.arguments.length != 2) return false;
	const type = placeOf(call.arguments[0]).nodeType;
	return type != null && isSizedArrayType(type) && isOpOf(st, type, AttachedOp.AttachedAsgn, sym);
}

function isArraySink(st: InstantiationState, call: CallExprData): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || call.arguments.length != 2) return false;
	const type = placeOf(call.arguments[0]).nodeType;
	return type != null && (isSizedArrayType(type) || isArrayType(type)) && !runsDistinctHook(st, call, type) && isOpOf(st, type, AttachedOp.AttachedSink, sym);
}

function isDistinctSink(st: InstantiationState, call: CallExprData): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || call.arguments.length != 2) return false;
	const type = skipModifier(placeOf(call.arguments[0]).nodeType);
	return type != null && isCellType(type) && runsDistinctHook(st, call, type) && getOpByKey(type, AttachedOp.AttachedSink) == sym;
}

function isHookedDistinctSink(st: InstantiationState, call: CallExprData): boolean {
	return isDistinctSink(st, call) && userHookAt(st, placeOf(call.arguments[0]).nodeType!, AttachedOp.AttachedSink) == null;
}

function isUserSinkOfDistinct(st: InstantiationState, call: CallExprData): boolean {
	return isDistinctSink(st, call) && userHookAt(st, placeOf(call.arguments[0]).nodeType!, AttachedOp.AttachedSink) != null;
}

// The reference's sink of a type with its own destroy is `=destroy(dest)` then the store of the source's bits; the held cell is
// destroyed whole before the source's cell takes its place, so the hook sees the value the slot held.
function emitHookedDistinctSink(s: RaiserCompState, call: Node, d: CallExprData): void {
	const name = d.callee.resolvedSym!.name;
	const dest = d.arguments[0];
	emitMaterialize(s, name, dest);
	const held = refRegister(s, name, dest);
	const incoming = refRegister(s, name, d.arguments[1]);
	emitInst(s, raiserABC(RaiserOpcode.BneR, held, incoming, 1));
	const toEnd = emitJumpPlaceholder(s);
	const destroy = makeCall(makeTypedIdentResolved(requireOpByKey(skipModifier(placeOf(dest).nodeType)!, AttachedOp.AttachedDestructor), null, call.location), [dest], call.location);
	compileExpr(s, destroy);
	emitPlaceStore(s, name, placeOf(dest), incoming);
	patchJumpTo(s, toEnd, codeLen(s));
}

function isCopyIntoAggregate(call: CallExprData): boolean {
	const sym = call.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp) || call.arguments.length != 2) return false;
	const type = placeOf(call.arguments[0]).nodeType;
	if (type == null) return false;
	const body = distinctBody(type) != null ? valueCopyRepr(type) : null;
	if (!sameOpSym(getOpByKey(type, AttachedOp.AttachedAsgn), sym) && (body == null || !sameOpSym(getOpByKey(body, AttachedOp.AttachedAsgn), sym))) return false;
	return isCellType(type) || isArrayType(type);
}

// A user onMove copies out of its source and the sink then releases the source's counted fields (NIM-REF AN-46), so a move
// temp's cell holds nothing once the sink returns; the temp has no destroy, and its cell is freed where C's temp leaves the stack.
function isHookedSinkFromMoveTemp(st: InstantiationState, call: CallExprData): boolean {
	if (!isLiftedCellOp(st, call, AttachedOp.AttachedSink) || !sinkRunsOnMoveHook(st, placeOf(call.arguments[0]).nodeType)) return false;
	const source = movedTempOf(call.arguments[1]);
	return source.kind == NodeKind.Identifier && source.resolvedSym != null && hasFlag(source.resolvedSym, SymbolFlag.SinkTemp);
}

// C's temp leaves the stack with no destroy, so the temp's cell and the in-place cells under it are freed without walking their slots,
// which would run the onDestroy of a field C never destroys (the hook already copied what it keeps out of them).
function freeMovedTempCell(s: RaiserCompState, source: Node): void {
	const reg = sunkCellRegister(s, source);
	if (reg < 0) return;
	freeInPlaceFieldCells(s, reg, placeOf(source).nodeType);
	emitInst(s, raiserABC(RaiserOpcode.WasMoved, reg, 1, 0));
}

function freeInPlaceFieldCells(s: RaiserCompState, cell: int32, type: Type | null): void {
	const t = skipModifier(type);
	if (t == null) return;
	if (isStructType(t)) {
		for (let i = 0; i < t.typeNames.length; i += 1) {
			const fieldType = skipModifier(t.typeChildren[i]);
			if (fieldType == null || !isValueCellType(s, fieldType)) continue;
			const held = allocFor(s, fieldType);
			emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, held, cell, addConst(s, raiserConstString(t.typeNames[i]))));
			freeInPlaceFieldCells(s, held, fieldType);
			emitInst(s, raiserABC(RaiserOpcode.WasMoved, held, 1, 0));
		}
		return;
	}
	const count = t.kind == TypeKind.Tuple ? t.typeChildren.length : t.kind == TypeKind.SizedArray ? t.typeValue : 0;
	for (let i = 0; i < count; i += 1) {
		const elementType = skipModifier(t.kind == TypeKind.Tuple ? t.typeChildren[i] : t.typeReturn);
		if (elementType == null || !isValueCellType(s, elementType)) continue;
		const held = allocFor(s, elementType);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, held, cell, emitIntConst(s, i as int64)));
		freeInPlaceFieldCells(s, held, elementType);
		emitInst(s, raiserABC(RaiserOpcode.WasMoved, held, 1, 0));
	}
}

function isValueCellType(s: RaiserCompState, type: Type): boolean {
	return isInPlaceCell(s, type) || type.kind == TypeKind.Tuple || type.kind == TypeKind.SizedArray;
}

function sinkRunsOnMoveHook(st: InstantiationState, type: Type | null): boolean {
	return sinkRunsUserOnMove(st, skipModifier(type));
}

function hookedMaybeSinkPayload(st: InstantiationState, call: CallExprData): Type | null {
	if (!isLiftedCellOp(st, call, AttachedOp.AttachedSink)) return null;
	const held = skipModifier(placeOf(call.arguments[0]).nodeType);
	if (held == null || !isMaybeType(held)) return null;
	const payload = skipModifier(unwrapMaybeType(held));
	return payload != null && payload.kind == TypeKind.Struct && sinkRunsUserOnMove(st, payload) ? payload : null;
}

function emitHookedMaybeSink(s: RaiserCompState, d: CallExprData, payload: Type): void {
	const name = d.callee.resolvedSym!.name;
	const dest = d.arguments[0];
	const incoming = refRegister(s, name, d.arguments[1]);
	const sourceNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, sourceNil, incoming, RaiserValueKind.Nil as number));
	const sourceHeld = emitBranchIfFalsy(s, sourceNil);
	const old = refRegister(s, name, dest);
	const oldNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, oldNil, old, RaiserValueKind.Nil as number));
	const oldHeld = emitBranchIfFalsy(s, oldNil);
	const emptyDone = emitJumpPlaceholder(s);
	patchJumpTo(s, oldHeld, codeLen(s));
	const cleared = allocReg(s, RaiserRegClass.Ref);
	emitLoadConst(s, cleared, raiserNil());
	emitPlaceStore(s, name, placeOf(dest), cleared);
	emitInst(s, raiserABC(RaiserOpcode.RcDec, old, 0, 0));
	const clearedDone = emitJumpPlaceholder(s);
	patchJumpTo(s, sourceHeld, codeLen(s));
	const target = refRegister(s, name, dest);
	const targetNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, targetNil, target, RaiserValueKind.Nil as number));
	const targetHeld = emitBranchIfFalsy(s, targetNil);
	const copied = emitValueCopy(s, incoming, payload);
	if (copied == incoming) emitInst(s, raiserABC(RaiserOpcode.RcInc, incoming, 0, 0));
	emitStoreInto(s, name, dest, copied);
	const copiedDone = emitJumpPlaceholder(s);
	patchJumpTo(s, targetHeld, codeLen(s));
	compileExpr(s, makeCall(makeTypedIdentResolved(requireOpByKey(payload, AttachedOp.AttachedSink), null, d.callee.location), [placeOf(dest), placeOf(d.arguments[1])], d.callee.location));
	patchJumpTo(s, emptyDone, codeLen(s));
	patchJumpTo(s, clearedDone, codeLen(s));
	patchJumpTo(s, copiedDone, codeLen(s));
}

function beginReleaseGuard(s: RaiserCompState, call: Node): int32[] {
	if (call.flags.has(NodeFlag.NonRaisingCall)) return [-1, -1];
	const route = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Dyn]);
	const tryAt = emitAbxPlaceholder(s, RaiserOpcode.Try);
	s.tries.push({ finallyBody: null, routeReg: route, inFinallyBody: false, returnTop: -1 });
	return [route, tryAt];
}

function endReleaseGuardBody(s: RaiserCompState, guard: int32[]): void {
	if (guard[0] < 0) return;
	s.tries.pop();
	const fin = codeLen(s);
	emitInst(s, raiserABC(RaiserOpcode.Finally, guard[0], 0, 0));
	patchAbxTo(s, guard[1], RaiserOpcode.Try, 0, fin);
}

function endReleaseGuard(s: RaiserCompState, guard: int32[]): void {
	if (guard[0] >= 0) emitInst(s, raiserABC(RaiserOpcode.FinallyEnd, guard[0], 0, 0));
}

function movedTempOf(arg: Node): Node {
	const source = placeOf(arg);
	return source.kind == NodeKind.MoveExpr ? placeOf((source.data as MoveExprData).moveArg) : source;
}

function isLiftedCellSink(st: InstantiationState, call: CallExprData): boolean {
	if (isArraySink(st, call)) return true;
	return isLiftedCellOp(st, call, AttachedOp.AttachedSink) && !sinkRunsOnMoveHook(st, placeOf(call.arguments[0]).nodeType);
}

function emitMaterialize(s: RaiserCompState, name: string, dest: Node): void {
	const place = placeOf(dest);
	const present = isNilBranch(s, refRegister(s, name, dest));
	emitPlaceStore(s, name, place, emitZeroValue(s, place.nodeType));
	patchJumpTo(s, present, codeLen(s));
}

// The old target is read out before the store, so a local slot that the store rebinds still names it.
function emitUnownedAssign(s: RaiserCompState, name: string, dest: Node, src: Node): void {
	const incoming = compileExpr(s, src);
	emitInst(s, raiserABC(RaiserOpcode.UnownedRc, incoming, 1, 0));
	const old = heldPastStore(s, dest, refRegister(s, name, dest));
	emitPlaceStore(s, name, placeOf(dest), incoming);
	emitInst(s, raiserABC(RaiserOpcode.UnownedRc, old, 0, 0));
}

// A move temp bound to a local of a type with a user move hook: the hook runs on the source's own cell, so the temp takes a copy of it first.
export function movesFromHookedLocal(st: InstantiationState, node: Node, initializer: Node): boolean {
	const sym = node.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.SinkTemp) || initializer.kind != NodeKind.Identifier || node.nodeType == null) return false;
	return runsUserHook(st, node.nodeType, AttachedOp.AttachedWasMoved, []);
}

// The copy a move temp took counted what the source's cell still holds, and the lifted wasMoved empties that cell without
// releasing it. Every counted slot the copy reached is released here; a nested struct cell is walked, because the copy made
// its own and the source's cell stays where the source's destroy frees it.
function emitReleaseCountedFields(s: RaiserCompState, cell: int32, type: Type | null): void {
	const t = skipModifier(type);
	if (t == null || !isStructType(t)) return;
	const uncounted = slotUncountedOf(t);
	const cyclic = slotCyclicOf(s, t);
	for (let i = 0; i < t.typeNames.length; i += 1) {
		const fieldType = skipModifier(t.typeChildren[i]);
		if (fieldType == null || uncounted[i] || isInlineSlot(s, t, i) || !inRefFile(regClassOf(s, fieldType))) continue;
		const name = addConst(s, raiserConstString(t.typeNames[i]));
		const held = allocFor(s, fieldType);
		emitInst(s, fieldInst(s, t, t.typeNames[i], RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, held, cell, name));
		if (isInPlaceCell(s, fieldType)) {
			emitReleaseCountedFields(s, held, fieldType);
			continue;
		}
		const nullableClass = fieldType.kind == TypeKind.Union ? unwrapRefNullUnion(fieldType) : null;
		if (fieldType.kind != TypeKind.String && fieldType.kind != TypeKind.Array && fieldType.kind != TypeKind.Ref && nullableClass == null) {
			throw new Error(`internal: a move of a struct with a user onMoved cannot release its field '${t.typeNames[i]}' of kind ${fieldType.kind} on the Raiser`);
		}
		emitInst(s, raiserABC(RaiserOpcode.RcDec, held, cyclic[i] ? 1 : 0, 0));
	}
}

// A nullable union of classes with its own onDestroy has no cell class to carry the hook: a held value runs the union's lifted destroy, which calls the hook and releases, and a null value runs none.
function hookedBareUnionOfMaybe(st: InstantiationState, type: Type | null): Type | null {
	const held = skipModifier(type);
	const payload = held != null && isMaybeType(held) ? skipModifier(held.typeReturn) : null;
	return payload != null && payload.kind == TypeKind.Union && raiserBareUnion(payload) && userHookAt(st, payload, AttachedOp.AttachedDestructor) != null ? payload : null;
}

function emitHookedUnionDestroy(s: RaiserCompState, call: Node, d: CallExprData, union: Type): void {
	const held = refRegister(s, d.callee.resolvedSym!.name, d.arguments[0]);
	const isNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, isNil, held, RaiserValueKind.Nil as number));
	const run = emitBranchIfFalsy(s, isNil);
	const toEnd = emitJumpPlaceholder(s);
	patchJumpTo(s, run, codeLen(s));
	compileExpr(s, makeCall(makeTypedIdentResolved(requireOpByKey(union, AttachedOp.AttachedDestructor), null, call.location), [d.arguments[0]], call.location));
	patchJumpTo(s, toEnd, codeLen(s));
	emitClear(s, d.callee.resolvedSym!.name, d.arguments[0], false);
}

function isHooklessCellWasMoved(st: InstantiationState, call: CallExprData): boolean {
	const type = call.arguments.length == 1 ? placeOf(call.arguments[0]).nodeType : null;
	return isCellHook(st, call, SymbolFlag.WasMovedOp) && type != null && !runsUserHook(st, type, AttachedOp.AttachedWasMoved, []);
}

// The lifted hooks a counted frame block admits: destroy and wasMoved of one local (1), a sink of one local (2), a copy of
// one local into another (3).
export function countedBlockHook(st: InstantiationState, d: CallExprData): int32 {
	const sym = d.callee.resolvedSym;
	if (sym == null || !hasFlag(sym, SymbolFlag.GeneratedOp)) return 0;
	if (d.arguments.length == 1) return isCellHook(st, d, SymbolFlag.WasMovedOp) || isCellHook(st, d, SymbolFlag.DestroyOp) ? 1 : 0;
	if (d.arguments.length != 2) return 0;
	if (isLiftedCellSink(st, d)) return 2;
	return isLiftedCellOp(st, d, AttachedOp.AttachedAsgn) ? 3 : 0;
}

export function isFrameOwnershipCall(st: InstantiationState, d: CallExprData): boolean {
	const row = ownershipRow(d.callee.resolvedSym);
	if (row == ROW_INCREF || row == ROW_DECREF || row == ROW_DECREF_CYCLIC || row == ROW_CLEAR || row == ROW_TRACE || row == ROW_SINK || row == ROW_COPY_VALUE) return true;
	return isHooklessCellWasMoved(st, d) || isCellHook(st, d, SymbolFlag.DestroyOp) || isLiftedCellSink(st, d) || isLiftedCellOp(st, d, AttachedOp.AttachedAsgn) || isSizedArrayCopy(st, d) ||
		isPackedValueOp(st, d, AttachedOp.AttachedAsgn) || isPackedValueOp(st, d, AttachedOp.AttachedSink) || isPackedValueOp(st, d, AttachedOp.AttachedWasMoved) || isPackedValueOp(st, d, AttachedOp.AttachedDestructor);
}

// The node whose value is the address of the struct of scalars `arg` names, when it is a by-address parameter, Borrow or lent-first parameter.
function addressOperand(s: RaiserCompState, arg: Node): Node | null {
	const place = placeOf(arg);
	if (addressedStructOf(s, place.nodeType) == null) return null;
	if (addressedMemberOf(s, place) >= 0 || blockElementAccess(s, place) != null) return place;
	const dereferenced = pointerDerefOf(s, place);
	if (dereferenced != null) return dereferenced;
	if (place.kind == NodeKind.HiddenDeref) {
		const inner = (place.data as HiddenDerefData).expr;
		return isAddressValue(s, inner) ? inner : null;
	}
	return isAddressIdentifier(s, place) ? place : null;
}

function isPairRow(s: RaiserCompState, d: CallExprData, row: number): boolean {
	return d.arguments.length == 2 && (row == ROW_SINK || row == ROW_COPY_VALUE || isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) || isLiftedCellSink(s.funcMap.instantiation, d)
		|| isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedSink));
}

function isClearRow(st: InstantiationState, d: CallExprData, row: number): boolean {
	return d.arguments.length == 1 && (row == ROW_CLEAR || isCellHook(st, d, SymbolFlag.WasMovedOp) || isCellHook(st, d, SymbolFlag.DestroyOp)
		|| isPackedValueOp(st, d, AttachedOp.AttachedWasMoved) || isPackedValueOp(st, d, AttachedOp.AttachedDestructor));
}

// An ownership call on a struct of scalars, or of scalars and strings, that a by-address parameter holds: its parts are copied over or zeroed at the
// address (a string part counts the new and releases the old), and a source held by address is copied into a new cell for a destination that is a cell.
function compileAddressOwnership(s: RaiserCompState, d: CallExprData, row: number): boolean {
	const target = addressOperand(s, d.arguments[0]);
	const source = d.arguments.length == 2 ? addressOperand(s, d.arguments[1]) : null;
	const name = d.callee.resolvedSym != null ? d.callee.resolvedSym.name : "";
	if (target != null) {
		const type = skipModifier(placeOf(d.arguments[0]).nodeType)!;
		const counted = countedStructOf(s, type) != null;
		if (isPairRow(s, d, row)) {
			if (counted) storeCountedAt(s, compileAddressOperand(s, target), type, placeOf(d.arguments[1]), countedStoreMode(isSinkRow(s.funcMap.instantiation, d, row)));
			else storeStructAt(s, compileAddressOperand(s, target), placeOf(d.arguments[1]), type);
			return true;
		}
		if (isClearRow(s.funcMap.instantiation, d, row)) {
			if (counted) zeroCountedAt(s, compileAddressOperand(s, target), type, isCellHook(s.funcMap.instantiation, d, SymbolFlag.DestroyOp) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedDestructor));
			else emitPackedToAddress(s, s.layouts, compileAddressOperand(s, target), allocPackedValue(s, s.layouts, type));
			return true;
		}
		if (counted && row == ROW_COPY_VALUE && d.arguments.length == 1) {
			holdCountedAt(s, compileAddressOperand(s, target), type);
			return true;
		}
		return row == ROW_INCREF || row == ROW_DECREF || row == ROW_DECREF_CYCLIC || row == ROW_TRACE || row == ROW_COPY_VALUE && d.arguments.length == 1;
	}
	if (source != null && isPairRow(s, d, row) && storedFramePlace(s, placeOf(d.arguments[0])) == null && inlineFieldOffset(s, placeOf(d.arguments[0])) < 0) {
		const type = skipModifier(placeOf(d.arguments[1]).nodeType)!;
		const address = compileAddressOperand(s, source);
		const fresh = countedStructOf(s, type) != null ? addressCountedToCell(s, address, type, isSinkRow(s.funcMap.instantiation, d, row)) : emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, address, type)).reg;
		emitStoreInto(s, name, d.arguments[0], fresh);
		return true;
	}
	return false;
}

// An ownership call on a struct of scalars that sits in a class cell: its parts are stored at the field's address, a move or destroy
// leaves the value as a plain-data struct stays, and a source held there is copied into a new cell for a destination that is a cell.
function isSinkRow(st: InstantiationState, d: CallExprData, row: number): boolean {
	return row == ROW_SINK || isLiftedCellSink(st, d) || isPackedValueOp(st, d, AttachedOp.AttachedSink);
}

function compileCountedInlineOwnership(s: RaiserCompState, d: CallExprData, row: number, target: Node): boolean {
	if (!isFrameOwnershipCall(s.funcMap.instantiation, d)) return false;
	if (isPairRow(s, d, row)) {
		storeInlineCounted(s, target, placeOf(d.arguments[1]), countedStoreMode(isSinkRow(s.funcMap.instantiation, d, row)));
		return true;
	}
	if (isClearRow(s.funcMap.instantiation, d, row)) {
		if (isCellHook(s.funcMap.instantiation, d, SymbolFlag.DestroyOp) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedDestructor)) destroyInlineCounted(s, target);
		else zeroInlineCountedField(s, target, false);
		return true;
	}
	if (row == ROW_COPY_VALUE && d.arguments.length == 1) {
		holdInlineCounted(s, target);
		return true;
	}
	if (row == ROW_TRACE) return true;
	throw new Error(`internal: the ownership call '${d.callee.resolvedSym != null ? d.callee.resolvedSym.name : ""}' reached a struct with string parts held in its owner's cell, which admits its sink, copy, destroy, wasMoved and count`);
}

function compileInlineFieldOwnership(s: RaiserCompState, d: CallExprData, row: number): boolean {
	const target = placeOf(d.arguments[0]);
	if (inlineFieldOffset(s, target) >= 0) {
		if (isCountedInline(s, target)) return compileCountedInlineOwnership(s, d, row, target);
		if (isPairRow(s, d, row)) {
			const value = placeOf(d.arguments[1]);
			storeInlineField(s, target, value);
			if (row == ROW_SINK || isLiftedCellSink(s.funcMap.instantiation, d) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedSink)) releaseSunkCell(s, value);
			return true;
		}
		if (isClearRow(s.funcMap.instantiation, d, row)) return true;
		return row == ROW_INCREF || row == ROW_DECREF || row == ROW_DECREF_CYCLIC || row == ROW_TRACE || row == ROW_COPY_VALUE && d.arguments.length == 1;
	}
	if (d.arguments.length != 2 || !isPairRow(s, d, row) || storedFramePlace(s, target) != null) return false;
	const source = placeOf(d.arguments[1]);
	const at = inlineFieldOffset(s, source);
	if (at < 0) return false;
	const fresh = isCountedInline(s, source) ? inlineCountedToCell(s, source, isSinkRow(s.funcMap.instantiation, d, row)) : emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, compileInlineAddress(s, source, at), skipModifier(source.nodeType)!)).reg;
	emitStoreInto(s, d.callee.resolvedSym != null ? d.callee.resolvedSym.name : "", d.arguments[0], fresh);
	return true;
}

export function compileOwnershipStmt(s: RaiserCompState, call: Node): boolean {
	if (call.kind != NodeKind.CallExpr) return false;
	const d = call.data as CallExprData;
	const row = ownershipRow(d.callee.resolvedSym);
	const sym = d.callee.resolvedSym;
	if (d.arguments.length > 0 && compileAddressOwnership(s, d, row)) return true;
	if (d.arguments.length > 0 && compileInlineFieldOwnership(s, d, row)) return true;
	if (d.arguments.length > 0) {
		const frame = storedFramePlace(s, placeOf(d.arguments[0]));
		if (frame != null) {
			const generated = sym != null && sym.symFlags.has(SymbolFlag.GeneratedOp);
			const packedSink = d.arguments.length == 2 && isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedSink);
			if (row == ROW_SINK || row == ROW_COPY_VALUE && d.arguments.length == 2 || generated && (isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) || isLiftedCellSink(s.funcMap.instantiation, d) || isSizedArrayCopy(s.funcMap.instantiation, d)) ||
				packedSink || d.arguments.length == 2 && isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn)) {
				if (row == ROW_SINK || isLiftedCellSink(s.funcMap.instantiation, d) || packedSink) movePackedExpr(s, frame, placeOf(d.arguments[1]));
				else copyPackedExpr(s, frame, placeOf(d.arguments[1]));
				return true;
			}
			if (row == ROW_CLEAR || generated && (isCellHook(s.funcMap.instantiation, d, SymbolFlag.WasMovedOp) || isCellHook(s.funcMap.instantiation, d, SymbolFlag.DestroyOp)) ||
				d.arguments.length == 1 && (isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedWasMoved) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedDestructor))) {
				if (isCountedBlock(s.funcMap.instantiation, frame.valueType)) {
					if (!generated || !(isCellHook(s.funcMap.instantiation, d, SymbolFlag.WasMovedOp) || isCellHook(s.funcMap.instantiation, d, SymbolFlag.DestroyOp))) throw new Error(`internal: the ownership call '${sym != null ? sym.name : ""}' reached a counted frame block, which admits only its destroy, wasMoved and sink`);
					if (isCellHook(s.funcMap.instantiation, d, SymbolFlag.DestroyOp)) emitReleaseCounted(s, s.layouts, frame);
				}
				emitPackedCopy(s, s.layouts, frame, allocPackedValue(s, s.layouts, frame.valueType));
				return true;
			}
			if (row == ROW_INCREF || row == ROW_DECREF || row == ROW_DECREF_CYCLIC || row == ROW_TRACE || row == ROW_COPY_VALUE && d.arguments.length == 1) return true;
		}
	}
	if (d.arguments.length == 2 && (row == ROW_COPY_VALUE ||
		isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) || isPackedValueOp(s.funcMap.instantiation, d, AttachedOp.AttachedSink))) {
		const source = storedFramePlace(s, placeOf(d.arguments[1]));
		if (source != null) {
			const ownedSource = refRegister(s, d.callee.resolvedSym!.name,
				d.arguments[1]);
			emitStoreInto(s, d.callee.resolvedSym!.name, d.arguments[0], ownedSource);
			return true;
		}
	}
	if (isHooklessCellWasMoved(s.funcMap.instantiation, d)) {
		emitClear(s, d.callee.resolvedSym!.name, d.arguments[0]);
		return true;
	}
	if (isCellHook(s.funcMap.instantiation, d, SymbolFlag.WasMovedOp)) {
		const movedByHook = s.hookMovedAt == codeLen(s) && s.hookMovedReg == localOfPlace(s, placeOf(d.arguments[0]));
		const moveTemp = moveTempOf(s, placeOf(d.arguments[0]));
		const held = refRegister(s, d.callee.resolvedSym!.name, d.arguments[0]);
		const isNil = allocBool(s);
		emitInst(s, raiserABC(RaiserOpcode.IsKind, isNil, held, RaiserValueKind.Nil as number));
		const callHook = emitBranchIfFalsy(s, isNil);
		const toEnd = emitJumpPlaceholder(s);
		patchJumpTo(s, callHook, codeLen(s));
		let guard = -1;
		let guardTry = -1;
		let raising = -1;
		if (moveTemp >= 0) {
			const copied = emitValueCopy(s, held, placeOf(d.arguments[0]).nodeType);
			if (copied != held) {
				emitInst(s, raiserABC(RaiserOpcode.Move, moveTemp, copied, 0));
				emitReleaseCountedFields(s, held, placeOf(d.arguments[0]).nodeType);
				if (!call.flags.has(NodeFlag.NonRaisingCall)) {
					raising = allocBool(s);
					emitLoadConst(s, raising, raiserBool(true));
					guard = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Dyn]);
					guardTry = emitAbxPlaceholder(s, RaiserOpcode.Try);
					s.tries.push({ finallyBody: null, routeReg: guard, inFinallyBody: false, returnTop: -1 });
				}
			}
		}
		compileExpr(s, call);
		if (guard >= 0) {
			emitLoadConst(s, raising, raiserBool(false));
			s.tries.pop();
			const fin = codeLen(s);
			emitInst(s, raiserABC(RaiserOpcode.Finally, guard, 0, 0));
			patchAbxTo(s, guardTry, RaiserOpcode.Try, 0, fin);
			const settled = emitBranchIfFalsy(s, raising);
			emitReleaseCountedFields(s, moveTemp, placeOf(d.arguments[0]).nodeType);
			emitInst(s, raiserABC(RaiserOpcode.WasMoved, moveTemp, 1, 0));
			patchJumpTo(s, settled, codeLen(s));
			emitInst(s, raiserABC(RaiserOpcode.FinallyEnd, guard, 0, 0));
		}
		if (movedByHook) emitInst(s, raiserABC(RaiserOpcode.WasMoved, held, 1, 0));
		patchJumpTo(s, toEnd, codeLen(s));
		return true;
	}
	if (isHookedDistinctSink(s.funcMap.instantiation, d)) {
		emitHookedDistinctSink(s, call, d);
		return true;
	}
	const maybePayload = hookedMaybeSinkPayload(s.funcMap.instantiation, d);
	if (maybePayload != null) {
		const moved = movedTempOf(d.arguments[1]);
		const releases = moved.kind == NodeKind.Identifier && moved.resolvedSym != null && hasFlag(moved.resolvedSym, SymbolFlag.SinkTemp);
		const guard = releases ? beginReleaseGuard(s, call) : null;
		emitHookedMaybeSink(s, d, maybePayload);
		if (guard != null) endReleaseGuardBody(s, guard);
		if (releases) releaseSunkCell(s, moved);
		if (guard != null) endReleaseGuard(s, guard);
		return true;
	}
	if (isLiftedCellSink(s.funcMap.instantiation, d)) {
		emitSink(s, d.callee.resolvedSym!.name, d.arguments[0], d.arguments[1], call.flags.has(NodeFlag.FirstWrite));
		return true;
	}
	if (isHookedSinkFromMoveTemp(s.funcMap.instantiation, d)) {
		const guard = beginReleaseGuard(s, call);
		compileExpr(s, call);
		endReleaseGuardBody(s, guard);
		freeMovedTempCell(s, movedTempOf(d.arguments[1]));
		endReleaseGuard(s, guard);
		return true;
	}
	if (isCellHook(s.funcMap.instantiation, d, SymbolFlag.DestroyOp)) {
		const hookName = d.callee.resolvedSym!.name;
		const hookedUnion = hookedBareUnionOfMaybe(s.funcMap.instantiation, placeOf(d.arguments[0]).nodeType);
		if (hookedUnion != null) {
			emitHookedUnionDestroy(s, call, d, hookedUnion);
			return true;
		}
		if (runsHookOnZeros(s, d.arguments[0])) emitMaterialize(s, hookName, d.arguments[0]);
		emitInst(s, raiserABC(RaiserOpcode.RcDec, refRegister(s, hookName, d.arguments[0]), 0, 0));
		emitClear(s, hookName, d.arguments[0], false);
		return true;
	}
	if (isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) && isCopiedAsValue(placeOf(d.arguments[0]).nodeType) && !copiesThroughArmHook(s.funcMap.instantiation, placeOf(d.arguments[0]).nodeType) && userHookAt(s.funcMap.instantiation, placeOf(d.arguments[0]).nodeType!, AttachedOp.AttachedAsgn) == null) {
		emitCopyValue(s, d.callee.resolvedSym!.name, d.arguments[0], d.arguments[1]);
		return true;
	}
	const userSinkOfDistinct = isUserSinkOfDistinct(s.funcMap.instantiation, d);
	if (isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedAsgn) || isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedSink) || userSinkOfDistinct || isSizedArrayCopy(s.funcMap.instantiation, d) || isCopyIntoAggregate(d)) emitMaterialize(s, d.callee.resolvedSym!.name, d.arguments[0]);
	if (isLiftedCellOp(s.funcMap.instantiation, d, AttachedOp.AttachedSink) || userSinkOfDistinct) {
		compileExpr(s, call);
		const source = localOfPlace(s, placeOf(d.arguments[1]));
		if (source >= 0) {
			if (userHookAt(s.funcMap.instantiation, placeOf(d.arguments[1]).nodeType!, AttachedOp.AttachedWasMoved) == null) emitInst(s, raiserABC(RaiserOpcode.WasMoved, source, 1, 0));
			else {
				s.hookMovedAt = codeLen(s);
				s.hookMovedReg = source;
			}
		}
		return true;
	}
	if (row == 0) return false;
	const name = ownershipName(d.callee.resolvedSym);
	if (row == ROW_COPY_VALUE && d.arguments.length == 1) {
		const source = refRegister(s, name, d.arguments[0]);
		const copied = emitValueCopy(s, source, placeOf(d.arguments[0]).nodeType);
		if (copied == source) emitInst(s, raiserABC(RaiserOpcode.RcInc, source, 0, 0));
		else if (localOfPlace(s, placeOf(d.arguments[0])) >= 0) emitInst(s, raiserABC(RaiserOpcode.Move, source, copied, 0));
		else emitPlaceStore(s, name, placeOf(d.arguments[0]), copied);
		return true;
	}
	if (row == ROW_COPY_VALUE && d.arguments.length != 2) throw new Error(`internal: Raiser has no lowering for ${name} with ${d.arguments.length} argument(s) in statement position`);
	if (row == ROW_INCREF) emitInst(s, raiserABC(RaiserOpcode.RcInc, refRegister(s, name, d.arguments[0]), 0, 0));
	else if (row == ROW_DECREF || row == ROW_DECREF_CYCLIC) {
		emitInst(s, raiserABC(RaiserOpcode.RcDec, refRegister(s, name, d.arguments[0]), row == ROW_DECREF_CYCLIC ? 1 : 0, 0));
		if (localOfPlace(s, placeOf(d.arguments[0])) < 0) emitClear(s, name, d.arguments[0], false);
	}
	else if (row == ROW_CLEAR) emitClear(s, name, d.arguments[0], name != "msPtrWasMoved");
	else if (row == ROW_SINK) emitSink(s, name, d.arguments[0], d.arguments[1]);
	else if (row == ROW_KEPT) emitInst(s, raiserABC(RaiserOpcode.RcKeptCheck, refRegister(s, name, d.arguments[0]), compileExpr(s, d.arguments[1]), 0));
	else if (row == ROW_COPY_VALUE) emitCopyValue(s, name, d.arguments[0], d.arguments[1]);
	else if (row == ROW_SHARE) emitShare(s, name, d.arguments[0], d.arguments[1]);
	else if (row == ROW_STR_APPEND) emitAppend(s, name, d.arguments[0], compileExpr(s, d.arguments[1]));
	else if (row == ROW_STR_APPEND_CHAR) emitAppendChar(s, name, d.arguments[0], d.arguments[1]);
	else if (row == ROW_STR_APPEND_CODEPOINT) emitAppendCodePoint(s, name, d.arguments[0], d.arguments[1]);
	else if (row == ROW_SET_LEN) {
		const len = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.ArrayLen, len, refRegister(s, name, d.arguments[1]), 0));
		const target = refRegister(s, name, d.arguments[0]);
		emitInst(s, raiserABC(RaiserOpcode.ArraySetLen, target, len, 0));
		emitZeroNilElements(s, target, placeOf(d.arguments[0]).nodeType);
	}
	else if (row == ROW_UNOWNED_INC) emitInst(s, raiserABC(RaiserOpcode.UnownedRc, refRegister(s, name, d.arguments[0]), 1, 0));
	else if (row == ROW_UNOWNED_DEC) {
		emitInst(s, raiserABC(RaiserOpcode.UnownedRc, refRegister(s, name, d.arguments[0]), 0, 0));
		if (localOfPlace(s, placeOf(d.arguments[0])) < 0) emitClear(s, name, d.arguments[0], false);
	}
	else if (row == ROW_UNOWNED_ASSIGN) emitUnownedAssign(s, name, d.arguments[0], d.arguments[1]);
	else if (row != ROW_TRACE) throw new Error(`internal: ownership row ${row} of ${name} has no emitter`);
	return true;
}
