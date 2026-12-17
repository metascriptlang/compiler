// Raiser codegen — Expression compilation
// AST expression nodes → typed bytecode instructions.

import { ctorBodyPosition, ctorVariantIndex, isCtorSignature } from "../../checker/ctorRoutine";
import { isRuntimeProcSym, isRuntimeProcCall } from "../../transform/util";
import { forEachChild } from "../../ast/visitor";
import { isAssignOp, isEagerAssignOp } from "../../ast/operators";
import { resolveOverloadWinner, overloadAt } from "../c/names";
import { getOpByKey } from "../c/types";
import { refuseOwnershipCall, refuseUnknownRuntimeProc, ownershipRow, ROW_HELD, ROW_STR_CONCAT, ROW_STR_TEXT, ROW_UNOWNED_TAKE, ROW_UNOWNED_GIVE, ROW_UNOWNED_PEEK } from "./drcRows";
import { monoInstanceName } from "../../monomorphize/registry";
import {
	Node, NodeKind, NodeFlag, TypeKind, TypeFlag, Type, SymbolKind, Symbol, AttachedOp,
	NumberLiteralData, StringLiteralData, BooleanLiteralData,
	BinaryExprData, UnaryExprData,
	CallExprData, IdentifierData, MemberExprData,
	ConditionalExprData, TypeAssertionData, UpdateExprData,
	ArrayLiteralData, ArrayAccessData, ObjectLiteralData,
	MoveExprData, OutExprData, VariableDeclData, AwaitExprData, NewExprData,
	HiddenDerefData, HiddenStdConvData, BlockStmtData, ExprStmtData, PropertyDeclData, SpreadExprData, ClassDeclData,
	createNodeAt, BuiltinKind } from "../../ast/node";
import { RaiserOpcode, RaiserInstruction, RaiserSlotShape, ElemWidth, arrayClassSlot, RaiserConvClass, RaiserRegClass, RaiserCombine, raiserABC, raiserABx, raiserAx, convOperand, convClassBits, convClassSigned, fitsImm, immField, branchField, inRefFile, MAX_SLOT, MAX_PLACE_OFFSET, UNOWNED_LIVE, regClassLetter, slotPlace as partPlace, placeOffset } from "../../raiser/bytecode";
import { RaiserValueKind, createClassType, setClassPlacement, raiserInt, raiserFloat, raiserNil, raiserBool, raiserConstString } from "../../raiser/value";
import { HostRoutines, lookupHostIn } from "../../raiser/hostRegistry";
import { MAP_SET_KERNEL, MAP_HAS_KERNEL, MAP_GET_KERNEL } from "../../raiser/nativeMap";
import { declaringSymOf } from "../../checker/visibility";
import { opName } from "../../raiser/disasm";
import { raiserRefusal, stdModuleName, hostRoutineKey } from "../../module/tiers";
import { demandNativeBridge, isNativeExtern } from "./nativeBridge";
import { emitAggregateAssign, structShapeOperand, emitValueAssign, needsValueAssign, regClassOf, allocFor, joinClass, heldByLocation, layoutOf, slotKindsOf, slotPlacementOf, placedMaybeValues, slotPlaceOf, slotCyclicOf, slotUncountedOf, fieldInst, newArrayInst, blockElementStride, blockElementClassOperand, borrowHoldsReference, elemWidthOf, packedSlotShapeOf, placedUnionArm, addressedStructOf, addressedRefTo, addressedPtrTo, emitZeroFill, zeroArrayType, emitOmittedFieldZeros, emitTrapValue, nullIsZeroValue, emitZeroValue, isInlineSlot, inlineSlotOffset, emitCellAddress, emitAddressPlus, countedStructOf } from "./valueCopy";
import { placedInstanceOf, placedInstances } from "../../checker/instantiate";
import { nonNullMemberOfNullable } from "../../checker/compat";
import { typedArrayElement, declaredFieldType, createPrimitive, brandBase, isPlainFunctionPointer, runtimeClassSym, hasGenericParams, classParentOf, widenNumberLiteralType, typeDisplayName, unwrapRefNullUnion, getElementType, unwrapRef, typeofTagOf, isMaybeType, isTagCarriedUnion, distinctBody, nullType, peelTransparentInstance, setRepr, int32Type, createPrimitive, skipModifier, peelToStructOrUnion, numberLiteralSet, isStringLike, literalBase, fieldTypeView, declaredFieldType, isAtomicRef, isDiscriminatedUnion, getDiscriminantName, jsMemberKind, unionMemberDisplay, isAwaitable, storesNothing, typeKey, offsetOfField, isBuiltinKeyType, isReadonlyView, awaitedType } from "../../checker/types";
import { isSlotUnion, storesUnionTag, objectHolderSlots, objectPathHolders } from "../../checker/fit";
import { SymbolFlag, classDeclNodeOf, hasFlag, makeSymbol } from "../../checker/symbol";
import { byteViewRefusal, NO_BYTE_MEMORY, pointerOpRefusal, NO_ADDRESS_ARITHMETIC } from "../../checker/byteViews";
import { isGenericFn } from "../../checker/context";
import {
	RaiserCompState, RaiserFuncMap, RaiserPreparedElement, localSlotShape, legacyRoutineIndex, emitLoadRoutine, emitInst, allocReg, allocBlock, allocWord, allocFloat, allocBool, convDestClass, allocRef, allocDyn, classOfReg, addConst, emitLoadConst, resolveLocal,
	isLocalString, declareLocal, nilRegister,
	emitBranchIfFalsy, emitJumpPlaceholder, patchJumpTo, patchJumpsTo, codeLen,
	callRaiserOnDemand, queueRaiserCompileError, resolveRoutine, knownRoutineIndex, resolveConstructor, resolveClassInit, constructorKey, setRaiserCallSite, stdRoutineRefusal, refusalAt,
	enterSite, emitTrap, emitTrapNil, emitClosurePair, RAISER_KIND_CLOSURE, RAISER_KIND_PLAIN_OBJECT, slotInst, resolveGlobal, raiserClassKey, raiserClassId, classSymOfType, landResult, emitAbxPlaceholder, patchAbxTo,
} from "./context";
import { compileStmt } from "./statements";
import { emitBlockPushPacked } from "./packedValues";
import { RaiserFramePlace, allocPackedValue, packedFramePlace, packedField, packedIndex, emitPackedCopy, emitPackedLoad, emitPackedStore, emitLegacyToPacked, emitTypedCellToPacked, emitPackedToLegacy, bodyOf, literalValue, cellMaybeFieldOf, emitCellMaybeLoad, emitCellMaybeStore, isCountedString, isCountedBlock, emitReleaseCounted, emitCountedCopy, emitCountedCellPack, emitCountedBlockToCell, emitAddressOfBlock, emitAddressToPacked, emitPackedToAddress, emitCountedHold } from "./packedValues";
import { nullAccessHead } from "../../transform/maybeCarrier";
import { projectedPlace } from "../../transform/place";
import { readsMemberInPlace, ctorTakesArg } from "../../analyzer/inject";
import { ctorParamsKnown } from "../../checker/ctorSunkParams";
import { isViewCall } from "../../checker/effects";
import { lentFirstLocation, lentFirstClass } from "./lentFirst";
import { allocShapedCall, shapedArgumentBase, emitShapedCall } from "./packedCalls";
import { vmLayoutOf, memKindOf } from "./layout";
import { MemKind } from "../../raiser/layout";
import { raiserStructSlotUnion } from "../../analyzer/classify";
import { isMetaWireSym } from "../../compiler/meta/nodeSym";
import { isNamespaceRef } from "../../transform/lowering/namespaceValueLower";

// A CallHost the registry cannot serve would only fail at macro RUN time
// ("Unknown host function"). The host table is loaded before bytecodegen
// (transformForEngine), so resolve the bridge NOW and report a missing one
// at the call site with a span — the procIsCallback-resolved-at-codegen
// shape, one phase earlier than the reference needs it.
function checkHostBridgeCoverage(funcMap: RaiserFuncMap, sym: Symbol, callee: Node): string {
	if (lookupHostIn(funcMap.routines, sym.nativeName) != null) return "";
	const native = demandNativeBridge(funcMap, sym);
	if (native == "") return "";
	const reason = native ?? `no host bridge for '${sym.nativeName}'`;
	let msg = reason;
	if (funcMap.stdDemandDepth == 0) msg = stdModuleName(sym.modulePath) != "" ? stdRoutineRefusal(sym, reason) : raiserRefusal(`'${sym.name}'`, reason, []);
	queueRaiserCompileError(funcMap, msg, callee.location.line, callee.location.column, true);
	return msg;
}

export function hasHostCallback(routines: HostRoutines | null, sym: Symbol): boolean {
	const key = hostRoutineKey(sym);
	return key != "" && lookupHostIn(routines, key) != null;
}

function holdsValue(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Temp
		|| sym.symbolKind == SymbolKind.Parameter || sym.symbolKind == SymbolKind.Property;
}

export function compileHostForward(s: RaiserCompState, hostName: string, params: Symbol[], resultType: Type | null): int32 {
	const classes: RaiserRegClass[] = [regClassOf(s, resultType)];
	for (const p of params) classes.push(regClassOf(s, p.symbolType));
	const dest = allocBlock(s, classes);
	for (let i = 0; i < params.length; i += 1) emitInst(s, raiserABC(RaiserOpcode.Move, dest + 1 + i, resolveLocal(s, params[i]), 0));
	emitInst(s, raiserABC(RaiserOpcode.CallHost, dest, addConst(s, raiserConstString(hostName)), params.length));
	return dest;
}

// A routine an embedder supplies (not a runtime bridge, not the program's own C) is recorded with its type, which the loading host's registration must declare.
export function noteHostSignature(s: RaiserCompState, sym: Symbol, hostName: string): void {
	if (stdModuleName(sym.modulePath) != "" || sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return;
	if (isNativeExtern(sym)) return;
	const entry = lookupHostIn(s.funcMap.routines, hostName);
	if (entry != null && entry.runtime) return;
	const signature = hostSignatureText(sym.symbolType);
	if (entry != null && entry.declared && entry.signature != "" && entry.signature != signature) {
		const at = sym.declNode;
		queueRaiserCompileError(s.funcMap, `the program declares host routine '${hostName}' as ${signature}; the host declared it as ${entry.signature}`, at != null ? at.location.line : 0, at != null ? at.location.column : 0, true);
	}
	for (let i = 0; i < s.hostSignatures.length; i += 2) if (s.hostSignatures[i] == hostName) return;
	s.hostSignatures.push(hostName);
	s.hostSignatures.push(signature);
}

export function hostSignatureText(fnType: Type): string {
	const params: string[] = [];
	for (const p of fnType.typeChildren) params.push(typeDisplayName(p));
	return `(${params.join(", ")}) => ${typeDisplayName(fnType.typeReturn)}`;
}

export function runtimeHostName(routines: HostRoutines | null, sym: Symbol): string {
	if (holdsValue(sym)) return "";
	if (hasHostCallback(routines, sym)) return hostRoutineKey(sym);
	if (sym.nativeName != "") return sym.nativeName;
	if (sym.declNode != null || !sym.symFlags.has(SymbolFlag.ImportC)) return "";
	return lookupHostIn(routines, sym.name) != null ? sym.name : "";
}

// --- Operator → Opcode mapping ---

function arithmeticOpcode(op: string): RaiserOpcode {
	return match (op) {
		"+" => RaiserOpcode.AddI64,
		"-" => RaiserOpcode.SubI64,
		"*" => RaiserOpcode.MulI64,
		"/" => RaiserOpcode.DivI64,
		"%" => RaiserOpcode.ModI64,
		_ => RaiserOpcode.AddI64,
	};
}

function arithmeticOpcodeF64(op: string): RaiserOpcode {
	return match (op) {
		"+" => RaiserOpcode.AddF64,
		"-" => RaiserOpcode.SubF64,
		"*" => RaiserOpcode.MulF64,
		"/" => RaiserOpcode.DivF64,
		_ => RaiserOpcode.AddF64,
	};
}

function comparisonOpcodeF64(op: string): RaiserOpcode {
	return match (op) {
		"==" | "===" => RaiserOpcode.BeqF64,
		"!=" | "!==" => RaiserOpcode.BneF64,
		"<" => RaiserOpcode.BltF64,
		"<=" => RaiserOpcode.BleF64,
		">" => RaiserOpcode.BgtF64,
		">=" => RaiserOpcode.BgeF64,
		_ => RaiserOpcode.BeqF64,
	};
}

function comparisonOpcode(op: string): RaiserOpcode {
	return match (op) {
		"==" | "===" => RaiserOpcode.BeqI64,
		"!=" | "!==" => RaiserOpcode.BneI64,
		"<" => RaiserOpcode.BltI64,
		"<=" => RaiserOpcode.BleI64,
		">" => RaiserOpcode.BgtI64,
		">=" => RaiserOpcode.BgeI64,
		_ => RaiserOpcode.BeqI64,
	};
}

function isComparisonOp(op: string): boolean {
	return match (op) {
		"==" | "===" | "!=" | "!==" | "<" | "<=" | ">" | ">=" => true,
		_ => false,
	};
}

function comparisonOpcodeImm(op: string): RaiserOpcode {
	return match (op) {
		"==" | "===" => RaiserOpcode.BeqI64Imm,
		"!=" | "!==" => RaiserOpcode.BneI64Imm,
		"<" => RaiserOpcode.BltI64Imm,
		"<=" => RaiserOpcode.BleI64Imm,
		">" => RaiserOpcode.BgtI64Imm,
		">=" => RaiserOpcode.BgeI64Imm,
		_ => { throw new Error(`internal: '${op}' has no immediate compare-and-skip opcode`); },
	};
}

function isEqualityOp(op: string): boolean {
	return op == "==" || op == "===" || op == "!=" || op == "!==";
}

// A union keeps the member it holds beside its payload, so two of them compare by the value they hold.
function holdsUnion(node: Node): boolean {
	return node.nodeType != null && isSlotUnion(peelTransparentInstance(node.nodeType));
}

function immLiteral(node: Node): boolean {
	if (node.kind != NodeKind.NumberLiteral || isFloatExpr(node)) return false;
	const d = node.data as NumberLiteralData;
	return d.outOfRangeText == "" && fitsImm(d.intVal);
}

function immLiteralValue(node: Node): int64 {
	return (node.data as NumberLiteralData).intVal;
}

function isArithmeticOp(op: string): boolean {
	return match (op) {
		"+" | "-" | "*" | "/" | "%" => true,
		_ => false,
	};
}

function isLogicalOp(op: string): boolean {
	return match (op) {
		"&&" | "||" => true,
		_ => false,
	};
}

function isBitwiseOp(op: string): boolean {
	return match (op) {
		"&" | "|" | "^" | "<<" | ">>" | ">>>" => true,
		_ => false,
	};
}

function peelDistinct(t: Type): Type {
	const widened = widenNumberLiteralType(t);
	if (widened != t) return widened;
	return t.kind == TypeKind.Distinct && t.typeReturn != null ? peelDistinct(t.typeReturn) : t;
}

function isFloatType(t: Type | null): boolean {
	if (t == null) return false;
	return match (peelDistinct(t).kind) {
		TypeKind.Number | TypeKind.Float32 | TypeKind.Float64 => true,
		_ => false,
	};
}

// The checked type decides. Before the checker has run — the parse-only harness in
// rgen.ms — the parser's own `isFloat` flag on a literal is the remaining declaration.
function isFloatExpr(n: Node): boolean {
	if (n.nodeType != null) return isFloatType(n.nodeType);
	return match (n.kind) {
		NodeKind.NumberLiteral => (n.data as NumberLiteralData).isFloat,
		NodeKind.BinaryExpr => {
			const b = n.data as BinaryExprData;
			return isFloatExpr(b.left) || isFloatExpr(b.right);
		},
		NodeKind.UnaryExpr => isFloatExpr((n.data as UnaryExprData).operand),
		_ => false,
	};
}

function intBandBits(t: Type | null): int32 {
	if (t == null) return 0;
	return match (peelDistinct(t).kind) {
		TypeKind.Int8 | TypeKind.Uint8 => 8,
		TypeKind.Int16 | TypeKind.Uint16 => 16,
		TypeKind.Int32 | TypeKind.Uint32 => 32,
		_ => 0,
	};
}

function isUnsignedBand(t: Type | null): boolean {
	if (t == null) return false;
	return match (peelDistinct(t).kind) {
		TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64 => true,
		_ => false,
	};
}

function shiftCountBits(bits: int32): int32 {
	return match (bits) {
		8 => 3,
		16 => 4,
		_ => 5,
	};
}

function convClassOf(t: Type | null): int32 {
	if (t == null) return -1;
	return match (peelDistinct(t).kind) {
		TypeKind.Number | TypeKind.Float64 => RaiserConvClass.F64 as int32,
		TypeKind.Float32 => RaiserConvClass.F32 as int32,
		TypeKind.Int64 => RaiserConvClass.I64 as int32,
		TypeKind.Int32 => RaiserConvClass.I32 as int32,
		TypeKind.Int16 => RaiserConvClass.I16 as int32,
		TypeKind.Int8 => RaiserConvClass.I8 as int32,
		TypeKind.Uint64 => RaiserConvClass.U64 as int32,
		TypeKind.Uint32 => RaiserConvClass.U32 as int32,
		TypeKind.Uint16 => RaiserConvClass.U16 as int32,
		TypeKind.Uint8 => RaiserConvClass.U8 as int32,
		TypeKind.Char => RaiserConvClass.Char as int32,
		TypeKind.Enum => RaiserConvClass.I64 as int32,
		_ => -1,
	};
}

function emitAtWidth(s: RaiserCompState, reg: int32, t: Type | null): void {
	if (t != null && peelDistinct(t).kind == TypeKind.Float32) {
		emitInst(s, raiserABC(RaiserOpcode.Conv, reg, reg, RaiserConvClass.F32 as int32));
		return;
	}
	const bits = intBandBits(t);
	if (bits == 0) return;
	if (isUnsignedBand(t)) {
		emitInst(s, raiserABC(RaiserOpcode.NarrowU, reg, bits, 0));
	} else {
		emitInst(s, raiserABC(RaiserOpcode.NarrowS, reg, bits, 0));
	}
}

function emitConvTo(s: RaiserCompState, srcReg: int32, cls: int32, fromCls: int32): int32 {
	const dest = allocReg(s, convDestClass(cls));
	emitInst(s, raiserABC(RaiserOpcode.Conv, dest, srcReg, convOperand(cls as RaiserConvClass, fromCls)));
	return dest;
}

export function compileIndex(s: RaiserCompState, index: Node): int32 {
	const reg = compileExpr(s, index);
	if (!isFloatExpr(index)) return reg;
	return emitConvTo(s, reg, RaiserConvClass.I64 as int32, RaiserConvClass.F64 as int32);
}

function isIntegerConvClass(cls: int32): boolean {
	return cls >= (RaiserConvClass.I64 as int32) && cls <= (RaiserConvClass.U8 as int32);
}

// An integer register holds the value sign-extended (or zero-extended, for an unsigned class) into
// 64 bits, so a conversion to a class that holds every value of the source class changes no bit; a
// uint64 takes any integer's 64 bits as they are, as the Conv it would emit does.
function changesNoBit(fromCls: int32, toCls: int32): boolean {
	if (!isIntegerConvClass(fromCls) || !isIntegerConvClass(toCls)) return false;
	const from = fromCls as RaiserConvClass;
	const to = toCls as RaiserConvClass;
	const fromBits = convClassBits(from);
	const toBits = convClassBits(to);
	if (to == RaiserConvClass.U64) return true;
	if (convClassSigned(from)) return convClassSigned(to) && toBits >= fromBits;
	return convClassSigned(to) ? toBits > fromBits : toBits >= fromBits;
}

function emitNumericConv(s: RaiserCompState, reg: int32, from: Type | null, to: Type | null): int32 {
	const fromCls = convClassOf(from);
	const toCls = convClassOf(to);
	if (fromCls < 0 || toCls < 0 || fromCls == toCls || changesNoBit(fromCls, toCls)) return reg;
	return emitConvTo(s, reg, toCls, fromCls);
}

function isUint64Type(t: Type | null): boolean {
	return t != null && peelDistinct(t).kind == TypeKind.Uint64;
}

function stringPartIsChar(node: Node): boolean {
	return node.nodeType != null && peelDistinct(node.nodeType).kind == TypeKind.Char;
}

function compileStringPart(s: RaiserCompState, node: Node): int32 {
	const reg = compileExpr(s, node);
	if (stringPartIsChar(node)) return emitConvTo(s, reg, RaiserConvClass.Str as int32, RaiserConvClass.Char as int32);
	if (!isUint64Type(node.nodeType)) return reg;
	return emitConvTo(s, reg, RaiserConvClass.Str as int32, RaiserConvClass.U64 as int32);
}

// A char or uint64 part is converted to a fresh string that only its consumer holds.
function releaseStringPart(s: RaiserCompState, node: Node, reg: int32): void {
	if (stringPartIsChar(node) || isUint64Type(node.nodeType)) emitInst(s, raiserABC(RaiserOpcode.RcDec, reg, 0, 0));
}

function bitwiseOpcode(op: string): RaiserOpcode {
	return match (op) {
		"&" => RaiserOpcode.BitAnd,
		"|" => RaiserOpcode.BitOr,
		"^" => RaiserOpcode.BitXor,
		"<<" => RaiserOpcode.ShiftLeft,
		">>" => RaiserOpcode.ShiftRight,
		">>>" => RaiserOpcode.ShiftRightU,
		_ => RaiserOpcode.BitAnd,
	};
}

function isCompoundAssignOp(op: string): boolean {
	return op != "=" && isEagerAssignOp(op);
}

function emitBitwise(s: RaiserCompState, op: string, dest: int32, lReg: int32, rReg: int32, t: Type | null): void {
	const opc = bitwiseOpcode(op);
	if (opc != RaiserOpcode.ShiftLeft && opc != RaiserOpcode.ShiftRight && opc != RaiserOpcode.ShiftRightU) {
		emitInst(s, raiserABC(opc, dest, lReg, rReg));
		return;
	}
	const bits = intBandBits(t);
	const unsigned = isUnsignedBand(t);
	const count = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.Move, count, rReg, 0));
	if (bits > 0) emitInst(s, raiserABC(RaiserOpcode.NarrowU, count, shiftCountBits(bits), 0));
	let left = lReg;
	const shift = opc == RaiserOpcode.ShiftRight && unsigned ? RaiserOpcode.ShiftRightU : opc;
	if (shift == RaiserOpcode.ShiftRightU && bits > 0) {
		left = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.Move, left, lReg, 0));
		emitInst(s, raiserABC(RaiserOpcode.NarrowU, left, bits, 0));
	}
	emitInst(s, raiserABC(shift, dest, left, count));
	if (bits > 0 && (opc == RaiserOpcode.ShiftLeft || (opc == RaiserOpcode.ShiftRightU && !unsigned))) {
		emitInst(s, raiserABC(unsigned ? RaiserOpcode.NarrowU : RaiserOpcode.SignExtend, dest, bits, 0));
	}
}

function compileBitwiseOperand(s: RaiserCompState, operand: Node): int32 {
	if (operand.kind != NodeKind.HiddenStdConv) return compileExpr(s, operand);
	const hd = operand.data as HiddenStdConvData;
	const fromCls = convClassOf(hd.convExpr.nodeType);
	if (convClassOf(hd.convType) != (RaiserConvClass.I32 as int32)
		|| (fromCls != (RaiserConvClass.F64 as int32) && fromCls != (RaiserConvClass.F32 as int32))) {
		return compileExpr(s, operand);
	}
	return emitConvTo(s, compileExpr(s, hd.convExpr), RaiserConvClass.I32Wrap as int32, fromCls);
}

function compoundBaseOpcode(op: string): RaiserOpcode {
	return match (op) {
		"+=" => RaiserOpcode.AddI64,
		"-=" => RaiserOpcode.SubI64,
		"*=" => RaiserOpcode.MulI64,
		"/=" => RaiserOpcode.DivI64,
		"%=" => RaiserOpcode.ModI64,
		_ => RaiserOpcode.AddI64,
	};
}

function emitCompoundArith(s: RaiserCompState, op: string, dest: int32, lhs: int32, rhs: int32, target: Node): void {
	const base = op.slice(0, op.length - 1);
	if (isBitwiseOp(base) && convClassOf(target.nodeType) == (RaiserConvClass.F64 as int32)) {
		const asInt = emitConvTo(s, lhs, RaiserConvClass.I32Wrap as int32, RaiserConvClass.F64 as int32);
		const stored = base == ">>>" ? createPrimitive(TypeKind.Uint32) : int32Type();
		const bits = allocWord(s);
		emitBitwise(s, base, bits, asInt, rhs, stored);
		emitInst(s, raiserABC(RaiserOpcode.Move, dest, emitConvTo(s, bits, RaiserConvClass.F64 as int32, convClassOf(stored)), 0));
		return;
	}
	if (isBitwiseOp(base)) {
		emitBitwise(s, base, dest, lhs, rhs, target.nodeType);
		return;
	}
	if (base == "**" && intPowBridge(target.nodeType) != "") {
		emitInst(s, raiserABC(RaiserOpcode.Move, dest, emitIntPow(s, lhs, rhs, target.nodeType), 0));
		return;
	}
	if (base == "**") {
		const power = emitHostPair(s, "pow", lhs, rhs);
		const cls = convClassOf(target.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.Move, dest, cls >= 0 && cls != (RaiserConvClass.F64 as int32) ? emitConvTo(s, power, cls, RaiserConvClass.F64 as int32) : power, 0));
		return;
	}
	if (!isFloatExpr(target)) {
		emitInst(s, raiserABC(unsignedOpcode(compoundBaseOpcode(op), target.nodeType), dest, lhs, rhs));
		emitAtWidth(s, dest, target.nodeType);
		return;
	}
	if (base != "%") {
		emitInst(s, raiserABC(arithmeticOpcodeF64(base), dest, floatOperand(s, lhs), floatOperand(s, rhs)));
		emitAtWidth(s, dest, target.nodeType);
		return;
	}
	emitInst(s, raiserABC(RaiserOpcode.Move, dest, emitHostPair(s, "fmod", lhs, rhs), 0));
	emitAtWidth(s, dest, target.nodeType);
}

function allocFloatPairCall(s: RaiserCompState): int32 {
	return allocBlock(s, [RaiserRegClass.Float, RaiserRegClass.Float, RaiserRegClass.Float]);
}

// The host arithmetic functions take and return floats; an integer operand is converted first.
function floatOperand(s: RaiserCompState, reg: int32): int32 {
	if (classOfReg(s, reg) != RaiserRegClass.Word) return reg;
	return emitConvTo(s, reg, RaiserConvClass.F64 as int32, RaiserConvClass.I64 as int32);
}

function intPowBridge(t: Type | null): string {
	if (t == null) return "";
	return match (peelDistinct(t).kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 => "msPowI32",
		TypeKind.Int64 => "msPowI64",
		TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 => "msPowU32",
		TypeKind.Uint64 => "msPowU64",
		_ => "",
	};
}

function emitIntPow(s: RaiserCompState, lhs: int32, rhs: int32, t: Type | null): int32 {
	const out = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word, RaiserRegClass.Word]);
	emitInst(s, raiserABC(RaiserOpcode.Move, out + 1, lhs, 0));
	emitInst(s, raiserABC(RaiserOpcode.Move, out + 2, rhs, 0));
	emitInst(s, raiserABC(RaiserOpcode.CallHost, out, addConst(s, raiserConstString(intPowBridge(t))), 2));
	emitAtWidth(s, out, t);
	return out;
}

function emitHostPair(s: RaiserCompState, name: string, lhs: int32, rhs: int32): int32 {
	const out = allocFloatPairCall(s);
	const a1 = out + 1;
	const a2 = out + 2;
	emitInst(s, raiserABC(RaiserOpcode.Move, a1, floatOperand(s, lhs), 0));
	emitInst(s, raiserABC(RaiserOpcode.Move, a2, floatOperand(s, rhs), 0));
	emitInst(s, raiserABC(RaiserOpcode.CallHost, out, addConst(s, raiserConstString(name)), 2));
	return out;
}

function unsignedOpcode(opc: RaiserOpcode, t: Type | null): RaiserOpcode {
	if (!isUnsignedBand(t)) return opc;
	return match (opc) {
		RaiserOpcode.AddI64 => RaiserOpcode.AddU64,
		RaiserOpcode.SubI64 => RaiserOpcode.SubU64,
		RaiserOpcode.MulI64 => RaiserOpcode.MulU64,
		RaiserOpcode.DivI64 => isUint64Type(t) ? RaiserOpcode.DivU64 : opc,
		RaiserOpcode.ModI64 => isUint64Type(t) ? RaiserOpcode.ModU64 : opc,
		_ => opc,
	};
}

// --- String type inference (checker-resolved type first, AST as fallback) ---

export function exprIsString(s: RaiserCompState, node: Node): boolean {
	// Nim's vmgen dispatches string-vs-seq on the operand's SEMANTIC type
	// (`n[1].typ.skipTypes(...)`, vmgen.nim:1122) — never on a syntactic guess.
	// The checker-resolved type is therefore the authority here; the AST arms
	// below only cover nodes the Raiser's mini-pipeline left untyped. Asking the
	// AST first made a string-typed PARAMETER (an Identifier that `isLocalString`
	// cannot know) answer false, so `s.length` emitted ArrayLen against a string
	// handle and `s.charAt` missed its fast path entirely.
	if (node.nodeType != null) {
		if (literalBase(brandBase(node.nodeType) ?? node.nodeType).kind == TypeKind.String) return true;
	}
	const k = node.kind;
	if (k == NodeKind.StringLiteral) return true;
	if (k == NodeKind.Identifier) {
		const d = node.data as IdentifierData;
		return isLocalString(s, node.resolvedSym);
	}
	if (k == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (d.operator == "+") {
			return exprIsString(s, d.left) || exprIsString(s, d.right);
		}
		return false;
	}
	if (k == NodeKind.ConditionalExpr) {
		const d = node.data as ConditionalExprData;
		return exprIsString(s, d.ternaryConsequent) || exprIsString(s, d.ternaryAlternate);
	}
	return false;
}

// --- Expression compilation ---
// Returns the register holding the result.

function compileExprInto(s: RaiserCompState, node: Node, target: number): void {
	if (isBoolLogical(s, node) && classOfReg(s, target as int32) == RaiserRegClass.Bool) {
		const outer = s.site;
		enterSite(s, node);
		emitBoolByJumps(s, node, target as int32);
		s.site = outer;
		return;
	}
	const startPc = codeLen(s);
	const firstTemp = s.nextReg;
	landResult(s, target, startPc, firstTemp, compileExpr(s, node));
}

// A Dyn register holds a box, so an expression whose checked type has a plain class (a variable
// narrowed from a union) is read out of it into a register of that class.
export function compileExpr(s: RaiserCompState, node: Node): int32 {
	const outer = s.site;
	enterSite(s, node);
	const reg = compileTypedExpr(s, node);
	s.site = outer;
	return reg;
}

export function storedFramePlace(s: RaiserCompState, node: Node, checks: boolean = true): RaiserFramePlace | null {
	if (node.kind == NodeKind.Identifier && resolveGlobal(s, node.resolvedSym) < 0) {
		const shape = localSlotShape(s, node.resolvedSym);
		if (shape != null && shape.block) return packedFramePlace(s, s.layouts,
			resolveLocal(s, node.resolvedSym), node.resolvedSym!.symbolType!, shape);
	}
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		const owner = storedFramePlace(s, d.object, checks);
		if (owner != null) {
			if (checks && isMaybeType(peelTransparentInstance(owner.valueType)) && d.property == "value" && node.flags.has(NodeFlag.ConvCheck)) checkPackedPresent(s, owner);
			const body = bodyOf(owner.valueType);
			const at = body.typeNames.indexOf(d.property);
			if (at >= 0 && !storesNothing(body, body.typeChildren[at])) return packedField(s, s.layouts, owner, d.property);
		}
	}
	if (node.kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		const owner = storedFramePlace(s, d.array, checks);
		if (owner != null && d.index.kind == NodeKind.NumberLiteral) return packedIndex(s, s.layouts, owner, (d.index.data as NumberLiteralData).value);
	}
	if (node.kind == NodeKind.TypeAssertion) {
		const inner = (node.data as TypeAssertionData).asExpr;
		if (assertsInPlace(s, node, inner)) {
			const carrier = storedFramePlace(s, inner, checks);
			if (carrier != null) return assertedPlace(s, node, carrier, checks);
		}
	}
	return null;
}

function maybePayloadType(carrier: Type): Type | null {
	const body = peelTransparentInstance(carrier);
	if (!isMaybeType(body)) return null;
	const at = body.typeNames.indexOf("value");
	return at >= 0 ? body.typeChildren[at] : null;
}

function assertsInPlace(s: RaiserCompState, node: Node, inner: Node): boolean {
	if (node.nodeType == null || inner.nodeType == null || packedSlotShapeOf(s.funcMap.instantiation, s.layouts, inner.nodeType) == null || packedSlotShapeOf(s.funcMap.instantiation, s.layouts, node.nodeType) == null) return false;
	if (typeKey(inner.nodeType) == typeKey(node.nodeType)) return true;
	if (node.flags.has(NodeFlag.ObjCheck)) return false;
	if (!node.flags.has(NodeFlag.ConvCheck) && typeKey(peelDistinct(inner.nodeType)) == typeKey(peelDistinct(node.nodeType))) return true;
	const payload = maybePayloadType(inner.nodeType);
	return payload != null && !isMaybeType(peelTransparentInstance(node.nodeType)) && !storesNothing(peelTransparentInstance(inner.nodeType), payload) &&
		typeKey(payload) == typeKey(node.nodeType);
}

function assertedPlace(s: RaiserCompState, node: Node, carrier: RaiserFramePlace, checks: boolean): RaiserFramePlace {
	if (typeKey(carrier.valueType) == typeKey(node.nodeType!)) return carrier;
	if (maybePayloadType(carrier.valueType) == null || typeKey(peelDistinct(carrier.valueType)) == typeKey(peelDistinct(node.nodeType!))) {
		return { base: carrier.base, offset: carrier.offset, valueType: node.nodeType!, whole: carrier.whole, words: carrier.words };
	}
	if (checks) checkPackedPresent(s, carrier);
	return packedField(s, s.layouts, carrier, "value");
}

function packedRvalue(s: RaiserCompState, node: Node): boolean {
	return (node.kind == NodeKind.CallExpr || node.kind == NodeKind.ObjectLiteral || node.kind == NodeKind.ConditionalExpr) &&
		node.nodeType != null && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, node.nodeType) != null;
}

function storedField(object: Node, property: string): boolean {
	if (object.nodeType == null) return false;
	const body = bodyOf(object.nodeType);
	const at = body.kind == TypeKind.Struct ? body.typeNames.indexOf(property) : -1;
	return at >= 0 && !storesNothing(body, body.typeChildren[at]);
}

function rootsInPackedRvalue(s: RaiserCompState, node: Node): boolean {
	let inner: Node | null = null;
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		if (storedField(d.object, d.property)) inner = d.object;
	} else if (node.kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		if (d.index.kind == NodeKind.NumberLiteral && d.array.nodeType != null && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, d.array.nodeType) != null) inner = d.array;
	} else if (node.kind == NodeKind.TypeAssertion) {
		const d = node.data as TypeAssertionData;
		if (assertsInPlace(s, node, d.asExpr)) inner = d.asExpr;
	}
	return inner != null && (packedRvalue(s, inner) || rootsInPackedRvalue(s, inner));
}

// Read a path rooted in a cell (global, element, env field) in the cell: converting it to a
// packed copy and back makes a cell nobody owns (NIM-REF CT-47).
function packedPlaceOf(s: RaiserCompState, node: Node): RaiserFramePlace | null {
	const stored = storedFramePlace(s, node);
	if (stored != null) return stored;
	if (packedRvalue(s, node)) return compilePackedExpr(s, node, node.nodeType!);
	if (!rootsInPackedRvalue(s, node)) return null;
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		const owner = packedPlaceOf(s, d.object)!;
		if (isMaybeType(peelTransparentInstance(owner.valueType)) && d.property == "value" && node.flags.has(NodeFlag.ConvCheck)) checkPackedPresent(s, owner);
		return packedField(s, s.layouts, owner, d.property);
	}
	if (node.kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		return packedIndex(s, s.layouts, packedPlaceOf(s, d.array)!, (d.index.data as NumberLiteralData).value);
	}
	return assertedPlace(s, node, packedPlaceOf(s, (node.data as TypeAssertionData).asExpr)!, true);
}

function packedReadOwner(s: RaiserCompState, object: Node, property: string): RaiserFramePlace | null {
	const body = object.nodeType != null ? bodyOf(object.nodeType) : null;
	if (body == null || !(body.kind == TypeKind.Struct && body.typeNames.includes(property) || property == "length" && (body.kind == TypeKind.SizedArray || body.kind == TypeKind.Tuple))) return null;
	const viewed = viewedRecord(object, property);
	if (viewed != null) return packedReadOwner(s, viewed, property);
	return packedPlaceOf(s, object) ?? cellMaybeCarrier(s, object);
}

function viewedRecord(object: Node, property: string): Node | null {
	if (object.kind != NodeKind.TypeAssertion || object.flags.has(NodeFlag.ObjCheck) || object.nodeType == null) return null;
	const inner = (object.data as TypeAssertionData).asExpr;
	if (inner.nodeType == null || typeKey(inner.nodeType) == typeKey(object.nodeType)) return null;
	if (typeKey(peelDistinct(inner.nodeType)) == typeKey(peelDistinct(object.nodeType))) return null;
	const view = bodyOf(object.nodeType);
	const source = bodyOf(inner.nodeType);
	if (source.kind != TypeKind.Struct) return null;
	const from = source.typeNames.indexOf(property);
	const to = view.typeNames.indexOf(property);
	return from >= 0 && to >= 0 && typeKey(source.typeChildren[from]) == typeKey(view.typeChildren[to]) ? inner : null;
}

function checkPackedPresent(s: RaiserCompState, place: RaiserFramePlace): void {
	const present = emitPackedLoad(s, s.layouts, packedField(s, s.layouts, place, "present"));
	emitInst(s, raiserABC(RaiserOpcode.BTruthy, present, 0, 1));
	emitTrap(s, nullAccessHead(peelTransparentInstance(place.valueType)) + "null'");
}

export function copyPackedExpr(s: RaiserCompState, dest: RaiserFramePlace, node: Node): void {
	if (isCountedBlock(s.funcMap.instantiation, dest.valueType)) {
		const held = node.kind == NodeKind.Identifier ? storedFramePlace(s, node) : node.kind == NodeKind.MemberExpr && isCountedInline(s, node) ? emitAddressToPacked(s, s.layouts, compileInlineAddress(s, node, inlineFieldOffset(s, node)), node.nodeType!) : null;
		if (held == null || !isCountedBlock(s.funcMap.instantiation, held.valueType)) throw new Error("internal: a counted block is copied from a use the counted-local predicate did not admit");
		emitCountedCopy(s, s.layouts, dest, held);
		return;
	}
	if (isCountedString(dest.valueType)) {
		const value = compileExpr(s, node);
		if (classOfReg(s, value) != RaiserRegClass.Ref) throw new Error("internal: a counted string field takes a Ref register");
		emitPackedStore(s, s.layouts, dest, value);
		return;
	}
	if (vmLayoutOf(s.layouts, dest.valueType).kind == MemKind.Block) emitPackedCopy(s, s.layouts, dest, compilePackedExpr(s, node, dest.valueType));
	else {
		const value = compileExpr(s, node);
		const cls = regClassOf(s, dest.valueType);
		if (classOfReg(s, value) == cls) emitPackedStore(s, s.layouts, dest, value);
		else {
			const converted = allocReg(s, cls);
			emitInst(s, raiserABC(RaiserOpcode.Move, converted, value, 0));
			emitPackedStore(s, s.layouts, dest, converted);
		}
	}
}

function heldInCell(s: RaiserCompState, node: Node): boolean {
	if (node.kind != NodeKind.Identifier && node.kind != NodeKind.MemberExpr && node.kind != NodeKind.ArrayAccess) return false;
	return storedFramePlace(s, node, false) == null && !rootsInPackedRvalue(s, node);
}

function cellCarried(s: RaiserCompState, t: Type): boolean {
	const payload = maybePayloadType(t);
	return vmLayoutOf(s.layouts, payload ?? t).kind == MemKind.Block;
}

// A plain-data move leaves its source holding the value, and a packed destination shares no cell
// with it, so the wasMoved that follows the move keeps the source cell instead of copying it.
export function notePackedMove(s: RaiserCompState, dest: Type, node: Node): void {
	if (!cellCarried(s, dest) || !heldInCell(s, node)) return;
	s.packedMoveAt = codeLen(s);
	s.packedMoveSource = node;
}

export function movePackedExpr(s: RaiserCompState, dest: RaiserFramePlace, node: Node): void {
	if (isCountedBlock(s.funcMap.instantiation, dest.valueType)) {
		const held = node.kind == NodeKind.Identifier ? storedFramePlace(s, node) : null;
		if (node.kind != NodeKind.ObjectLiteral && node.kind != NodeKind.CallExpr && (held == null || !isCountedBlock(s.funcMap.instantiation, held.valueType))) throw new Error("internal: a counted block is replaced from a use the counted-local predicate did not admit");
		if (held != null && held.base == dest.base && held.offset == dest.offset) return;
		const source = held ?? compilePackedExpr(s, node, dest.valueType);
		emitReleaseCounted(s, s.layouts, dest);
		emitPackedCopy(s, s.layouts, dest, source);
		return;
	}
	copyPackedExpr(s, dest, node);
	notePackedMove(s, dest.valueType, node);
}

// A host call whose result is `int64 | null`, `uint64 | null` or `float64 | null` (payload bits, then the present flag, 16 bytes)
// keeps it in a two-word block the bridge fills in place, as a routine's shaped call window holds a block result.
function hostBlockShape(s: RaiserCompState, resultType: Type | null): RaiserSlotShape | null {
	if (resultType == null || !isMaybeType(peelTransparentInstance(resultType))) return null;
	const shape = packedSlotShapeOf(s.funcMap.instantiation, s.layouts, resultType);
	if (shape == null || shape.words != 2) return null;
	const slots = vmLayoutOf(s.layouts, resultType).slots;
	if (slots.length != 2 || slots[0].name != "value" || slots[0].offset != 0 || slots[1].name != "present" || slots[1].offset != 8) return null;
	const kind = slots[0].kind;
	return kind == MemKind.I64 || kind == MemKind.U64 || kind == MemKind.F64 ? shape : null;
}

// `params` are the declared parameter types of a call site that names them (a Map call), null when each argument keeps its own class.
interface HostCallSite { sym: Symbol; name: string; args: Node[]; callee: Node; params: readonly Unowned<Type>[] | null; }

// A call of the std Map's `set`, `has` or mutable `get` whose key and value are builtin scalars is the native kernel at the call site, chosen by
// the types alone, as the reference's builtin is chosen by the routine's name; the kernel does the whole operation and never hands back to the body.
interface MapKernelCall { name: string; params: readonly Unowned<Type>[]; }

function mapKernelCall(s: RaiserCompState, node: Node): MapKernelCall | null {
	if (node.kind != NodeKind.CallExpr) return null;
	const d = node.data as CallExprData;
	let sym = d.callee.resolvedSym;
	if (sym == null || (d.callee.kind != NodeKind.Identifier && d.callee.kind != NodeKind.MemberExpr)) return null;
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	if (origin.name != "set" && origin.name != "get" && origin.name != "has") return null;
	const key = hostRoutineKey(sym);
	const name = key == "std/core/struct.set" ? MAP_SET_KERNEL : key == "std/core/struct.has" ? MAP_HAS_KERNEL : key == "std/core/struct.get" ? MAP_GET_KERNEL : "";
	if (name == "") return null;
	if (sym.overloads.length > 0) sym = overloadAt(sym, resolveOverloadWinner(sym, d.resolvedOverloadIdx));
	const params = calleeParamTypes(s, sym);
	if (params == null || params.length != (name == MAP_SET_KERNEL ? 3 : 2)) return null;
	const owner = declaringSymOf(params[0]);
	if (owner == null || owner.name != "Map" || stdModuleName(owner.modulePath) != "std/core/struct") return null;
	if (name == MAP_GET_KERNEL && isReadonlyView(unwrapRef(params[0]))) return null;
	const map = unwrapRef(params[0]);
	if (map.kind != TypeKind.GenericInstance || map.typeChildren.length != 2 || !isBuiltinKeyType(map.typeChildren[0]) || !isBuiltinKeyType(map.typeChildren[1])) return null;
	return { name, params };
}

function hostCallSite(s: RaiserCompState, node: Node): HostCallSite | null {
	if (node.kind != NodeKind.CallExpr) return null;
	const d = node.data as CallExprData;
	const sym = d.callee.resolvedSym;
	if (sym == null || (d.callee.kind != NodeKind.Identifier && d.callee.kind != NodeKind.MemberExpr)) return null;
	const kernel = mapKernelCall(s, node);
	const name = kernel != null ? kernel.name : runtimeHostName(s.funcMap.routines, sym);
	if (name == "") return null;
	const all: Node[] = [];
	if (d.callee.kind == NodeKind.MemberExpr && !node.flags.has(NodeFlag.ExtStatic)) all.push((d.callee.data as MemberExprData).object);
	for (const a of d.arguments) all.push(a);
	return { sym, name, args: hostValues(all), callee: d.callee, params: kernel != null ? kernel.params : null };
}

function emitHostCall(s: RaiserCompState, node: Node, site: HostCallSite): int32 {
	if (site.name == site.sym.nativeName) checkHostBridgeCoverage(s.funcMap, site.sym, site.callee);
	const closures = reserveClosureArgs(s, node, site.args);
	const block = hostBlockShape(s, node.nodeType) != null;
	let dest = -1;
	if (block) {
		const classes: RaiserRegClass[] = [RaiserRegClass.Word, RaiserRegClass.Word];
		for (const a of site.args) classes.push(regClassOf(s, a.nodeType));
		dest = allocBlock(s, classes);
	} else if (site.params != null) {
		const classes: RaiserRegClass[] = [regClassOf(s, node.nodeType)];
		for (let i = 0; i < site.args.length; i += 1) classes.push(argumentClass(s, i < site.params.length ? site.params[i] : null, site.args[i]));
		dest = allocBlock(s, classes);
	} else {
		dest = callBlock(s, node.nodeType, site.args, null);
	}
	const first = dest + (block ? 2 : 1);
	for (let i = 0; i < site.args.length; i = i + 1) compileClosureArg(s, site.args[i], first + i, closures.held[i]);
	const call = raiserABC(RaiserOpcode.CallHost, dest, addConst(s, raiserConstString(site.name)), site.args.length);
	if (block) call.slot = 3;
	emitInst(s, call);
	releaseClosureArgs(s, closures);
	if (site.callee.kind == NodeKind.Identifier) noteHostSignature(s, site.sym, site.name);
	return dest;
}

function hostLegacyResult(s: RaiserCompState, node: Node, dest: int32): int32 {
	const shape = hostBlockShape(s, node.nodeType);
	return shape == null ? dest : emitPackedToLegacy(s, s.layouts, packedFramePlace(s, s.layouts, dest, node.nodeType!, shape)).reg;
}

function hostBlockCall(s: RaiserCompState, node: Node): int32 {
	const shape = hostBlockShape(s, node.nodeType);
	const site = shape != null ? hostCallSite(s, node) : null;
	if (shape == null || site == null) return -1;
	return emitHostCall(s, node, site);
}

export function staticCalleeIndex(s: RaiserCompState, d: CallExprData): int32 {
	if (d.callee.kind != NodeKind.Identifier || resolveLocal(s, d.callee.resolvedSym) >= 0 || resolveGlobal(s, d.callee.resolvedSym) >= 0) return -1;
	let sym = d.callee.resolvedSym;
	if (sym != null && sym.overloads.length > 0) sym = overloadAt(sym, resolveOverloadWinner(sym, d.resolvedOverloadIdx));
	if (sym == null || runtimeHostName(s.funcMap.routines, sym) != "") return -1;
	return knownRoutineIndex(s, sym);
}

export function movedCountedBlock(s: RaiserCompState, node: Node, valueType: Type): RaiserFramePlace {
	const held = node.kind == NodeKind.Identifier ? storedFramePlace(s, node) : null;
	if (held == null || !isCountedBlock(s.funcMap.instantiation, held.valueType)) throw new Error("internal: a counted block is handed on from a use the counted-local predicate did not admit");
	const result = allocPackedValue(s, s.layouts, valueType);
	emitPackedCopy(s, s.layouts, result, held);
	return result;
}

export function movedCellBlock(s: RaiserCompState, node: Node, valueType: Type): RaiserFramePlace {
	const reg = node.kind == NodeKind.Identifier ? resolveLocal(s, node.resolvedSym) : -1;
	const result = compilePackedExpr(s, node, valueType);
	if (reg >= 0 && storedFramePlace(s, node) == null && !isAddressIdentifier(s, node) && inRefFile(classOfReg(s, reg))) {
		emitInst(s, raiserABC(RaiserOpcode.RcDec, reg, 0, 0));
		emitInst(s, raiserABC(RaiserOpcode.WasMoved, reg, 0, 0));
	}
	return result;
}

function compileBlockArgument(s: RaiserCompState, arg: Node, valueType: Type, sink: boolean): RaiserFramePlace {
	if (!isCountedBlock(s.funcMap.instantiation, valueType)) return compilePackedExpr(s, arg, valueType);
	const held = arg.kind == NodeKind.Identifier ? storedFramePlace(s, arg) : null;
	if (held != null && isCountedBlock(s.funcMap.instantiation, held.valueType)) return held;
	const inner = sameTypeInner(arg, valueType);
	if (inner.kind == NodeKind.MemberExpr && isCountedInline(s, inner)) {
		const block = emitAddressToPacked(s, s.layouts, compileInlineAddress(s, inner, inlineFieldOffset(s, inner)), valueType);
		if (sink) emitCountedHold(s, s.layouts, block);
		return block;
	}
	if (holdsAddress(s, inner)) {
		const block = emitAddressToPacked(s, s.layouts, compileStructAddress(s, inner), valueType);
		if (sink) emitCountedHold(s, s.layouts, block);
		return block;
	}
	return emitCountedCellPack(s, s.layouts, { reg: compileExpr(s, arg), valueType, shape: { words: 1, block: false } }, sink);
}

function shapedSourceCall(s: RaiserCompState, node: Node): int32 {
	if (node.kind != NodeKind.CallExpr) return -1;
	const d = node.data as CallExprData;
	if (d.callee.kind != NodeKind.Identifier || resolveLocal(s, d.callee.resolvedSym) >= 0 || resolveGlobal(s, d.callee.resolvedSym) >= 0) return -1;
	let sym = d.callee.resolvedSym;
	if (sym != null && sym.overloads.length > 0) sym = overloadAt(sym, resolveOverloadWinner(sym, d.resolvedOverloadIdx));
	if (sym == null || runtimeHostName(s.funcMap.routines, sym) != "" || mapKernelCall(s, node) != null) return -1;
	const idx = routineIndex(s, sym);
	const packed = s.funcMap.packed.get(idx);
	if (packed == null) return -1;
	let argCount = 0;
	for (const arg of d.arguments) {
		if (arg.nodeType == null || arg.nodeType.kind != TypeKind.Void) argCount += 1;
	}
	if (argCount != packed.paramTypes.length) throw new Error("internal: packed source arity mismatch");
	const cells = reserveCells(s, d.arguments);
	const closures = reserveClosureArgs(s, node, d.arguments, -1, null, calleeParamTypes(s, sym));
	const dest = allocShapedCall(s, packed.paramTypes, packed.resultType, packed.shape);
	let lastRunner = -1;
	for (let i = 0; i < d.arguments.length; i += 1) if (runsCode(d.arguments[i])) lastRunner = i;
	const readAtCall: int32[] = [];
	const readAtCallSlot: int32[] = [];
	let slot = 0;
	for (let i = 0; i < d.arguments.length; i += 1) {
		const arg = d.arguments[i];
		if (arg.nodeType != null && arg.nodeType.kind == TypeKind.Void) {
			compileExprForEffect(s, arg);
			continue;
		}
		const at = shapedArgumentBase(dest, packed.shape, slot);
		const shape = packed.shape.params[slot];
		if (shape.block && i < lastRunner && !runsCode(arg)) {
			readAtCall.push(i);
			readAtCallSlot.push(slot);
		} else if (shape.block) emitPackedCopy(s, s.layouts, packedFramePlace(s, s.layouts, at, packed.paramTypes[slot], shape), compileBlockArgument(s, arg, packed.paramTypes[slot], packed.sinkParams[slot]));
		else compileClosureArg(s, arg, at, closures.held[i]);
		slot += 1;
	}
	for (let k = 0; k < readAtCall.length; k += 1) {
		const at = readAtCallSlot[k];
		emitPackedCopy(s, s.layouts, packedFramePlace(s, s.layouts, shapedArgumentBase(dest, packed.shape, at), packed.paramTypes[at], packed.shape.params[at]),
			compileBlockArgument(s, d.arguments[readAtCall[k]], packed.paramTypes[at], packed.sinkParams[at]));
	}
	emitShapedCall(s, dest, idx, packed.shape);
	releaseClosureArgs(s, closures);
	releaseCells(s, cells);
	return dest;
}

export function compilePackedExpr(s: RaiserCompState, node: Node, valueType: Type): RaiserFramePlace {
	const outer = s.site;
	enterSite(s, node);
	const place = compilePackedExprRaw(s, node, valueType);
	s.site = outer;
	return place;
}

function compilePackedExprRaw(s: RaiserCompState, node: Node, valueType: Type): RaiserFramePlace {
	const stored = storedFramePlace(s, node);
	if (stored != null && isCountedBlock(s.funcMap.instantiation, valueType)) throw new Error("internal: a counted block is read whole by a use the counted-local predicate did not admit");
	if (stored != null && typeKey(stored.valueType) == typeKey(valueType)) {
		const result = allocPackedValue(s, s.layouts, valueType);
		emitPackedCopy(s, s.layouts, result, stored);
		return result;
	}
	if (node.kind == NodeKind.MoveExpr) return compilePackedExpr(s, (node.data as MoveExprData).moveArg, valueType);
	if (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) {
		const inner = (node.data as HiddenStdConvData).convExpr;
		if (inner.nodeType != null && typeKey(inner.nodeType) == typeKey(valueType)) return compilePackedExpr(s, inner, valueType);
	}
	if (node.kind == NodeKind.TypeAssertion) {
		const inner = (node.data as TypeAssertionData).asExpr;
		if (inner.nodeType != null && typeKey(inner.nodeType) == typeKey(valueType)) return compilePackedExpr(s, inner, valueType);
		if (inner.nodeType != null && !node.flags.has(NodeFlag.ObjCheck) && !node.flags.has(NodeFlag.ConvCheck) &&
			typeKey(peelDistinct(inner.nodeType)) == typeKey(peelDistinct(valueType))) {
			const source = compilePackedExpr(s, inner, inner.nodeType);
			return { base: source.base, offset: source.offset, valueType,
				whole: source.whole, words: source.words };
		}
		const carrierType = inner.nodeType != null ? peelTransparentInstance(inner.nodeType) : null;
		if (isMaybeType(carrierType) &&
			!isMaybeType(peelTransparentInstance(valueType)) &&
			packedSlotShapeOf(s.funcMap.instantiation, s.layouts, inner.nodeType) != null) {
			const carrier = compilePackedExpr(s, inner, inner.nodeType!);
			checkPackedPresent(s, carrier);
			const payload = packedField(s, s.layouts, carrier, "value");
			if (typeKey(payload.valueType) == typeKey(valueType)) {
				const result = allocPackedValue(s, s.layouts, valueType);
				emitPackedCopy(s, s.layouts, result, payload);
				return result;
			}
			const aggregate = vmLayoutOf(s.layouts, payload.valueType).kind == MemKind.Block;
			const value = aggregate ? emitPackedToLegacy(s, s.layouts, payload).reg : emitPackedLoad(s, s.layouts, payload);
			const converted = convertProjectedValue(s, node, value, payload.valueType);
			const result = emitLegacyToPacked(s, s.layouts, {
				reg: converted, valueType, shape: { words: 1, block: false },
			});
			if (aggregate && inRefFile(classOfReg(s, value))) emitInst(s, raiserABC(RaiserOpcode.RcDec, value, 0, 0));
			return result;
		}
	}
	if (node.kind == NodeKind.BlockStmt) {
		const stmts = (node.data as BlockStmtData).statements;
		for (let i = 0; i < stmts.length - 1; i += 1) compileStmt(s, stmts[i]);
		if (stmts.length > 0 && stmts[stmts.length - 1].kind == NodeKind.ExprStmt) return compilePackedExpr(s, (stmts[stmts.length - 1].data as ExprStmtData).expr, valueType);
	}
	if (node.kind == NodeKind.CallExpr) {
		const outerSite = setRaiserCallSite(s, node);
		defer setRaiserCallSite(s, outerSite);
		const call = node.data as CallExprData;
		const namespace = namespaceMemberIdent(call.callee);
		if (namespace != null) {
			const original = call.callee;
			compileNamespaceObject(s, original);
			call.callee = namespace;
			const result = compilePackedExpr(s, node, valueType);
			call.callee = original;
			return result;
		}
		let sym = call.callee.resolvedSym;
		if (sym != null && sym.overloads.length > 0) sym = overloadAt(sym, resolveOverloadWinner(sym, call.resolvedOverloadIdx));
		const idx = call.callee.kind == NodeKind.Identifier && mapKernelCall(s, node) == null ? routineIndex(s, sym) : -1;
		const packed = s.funcMap.packed.get(idx);
		if (packed != null && packed.shape.result.block) {
			if (packed.resultType == null || typeKey(packed.resultType) != typeKey(valueType)) throw new Error("internal: packed source result schema mismatch");
			const result = shapedSourceCall(s, node);
			if (result >= 0) return packedFramePlace(s, s.layouts, result, packed.resultType, packed.shape.result);
		}
		const hosted = node.nodeType != null && typeKey(valueType) == typeKey(node.nodeType) ? hostBlockCall(s, node) : -1;
		if (hosted >= 0) return packedFramePlace(s, s.layouts, hosted, valueType, hostBlockShape(s, valueType)!);
		const legacy = compileCallExpr(s, node);
		const result = emitLegacyToPacked(s, s.layouts, { reg: legacy, valueType, shape: { words: 1, block: false } });
		if (!readsInPlace(node) && inRefFile(classOfReg(s, legacy))) emitInst(s, raiserABC(RaiserOpcode.RcDec, legacy, 0, 0));
		return result;
	}
	if (node.kind == NodeKind.ConditionalExpr) {
		const d = node.data as ConditionalExprData;
		const result = allocPackedValue(s, s.layouts, valueType);
		const alternate = condJumps(s, d.ternaryCondition, false);
		copyPackedExpr(s, result, d.ternaryConsequent);
		const end = emitJumpPlaceholder(s);
		patchJumpsTo(s, alternate, codeLen(s));
		copyPackedExpr(s, result, d.ternaryAlternate);
		patchJumpTo(s, end, codeLen(s));
		return result;
	}
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		const owner = packedReadOwner(s, d.object, d.property);
		if (owner != null) {
			if (isMaybeType(bodyOf(owner.valueType)) && d.property == "value" && node.flags.has(NodeFlag.ConvCheck)) checkPackedPresent(s, owner);
			const result = allocPackedValue(s, s.layouts, valueType);
			emitPackedCopy(s, s.layouts, result, packedField(s, s.layouts, owner, d.property));
			return result;
		}
		const cell = cellMaybeFieldOf(s, d.object.nodeType, d.property, valueType);
		if (cell != null) return emitCellMaybeLoad(s, s.layouts, compileExpr(s, d.object), cell, valueType);
		const inlineAt = inlineFieldOffset(s, node);
		if (inlineAt >= 0 && node.nodeType != null && typeKey(node.nodeType) == typeKey(valueType)) return emitAddressToPacked(s, s.layouts, compileInlineAddress(s, node, inlineAt), valueType);
	}
	if (node.kind == NodeKind.NullLiteral) return allocPackedValue(s, s.layouts, valueType);
	if (node.kind == NodeKind.ObjectLiteral) {
		const d = node.data as ObjectLiteralData;
		const result = allocPackedValue(s, s.layouts, valueType);
		const body = bodyOf(valueType);
		for (let i = 0; i < d.keys.length; i += 1) {
			const at = body.typeNames.indexOf(d.keys[i]);
			if (at >= 0 && storesNothing(body, body.typeChildren[at])) compileExprForEffect(s, d.properties[i]);
			else copyPackedExpr(s, packedField(s, s.layouts, result, d.keys[i]), d.properties[i]);
		}
		return result;
	}
	if (node.kind == NodeKind.ArrayLiteral) {
		const result = allocPackedValue(s, s.layouts, valueType);
		const values = (node.data as ArrayLiteralData).elements;
		for (let i = 0; i < values.length; i += 1) copyPackedExpr(s, packedIndex(s, s.layouts, result, i), values[i]);
		return result;
	}
	if (isAddressIdentifier(s, node) && addressedStructOf(s, node.nodeType) != null && typeKey(skipModifier(node.nodeType)!) == typeKey(valueType)) {
		return emitAddressToPacked(s, s.layouts, compileExpr(s, node), valueType);
	}
	const dereferenced = pointerDerefOf(s, node);
	if (dereferenced != null && typeKey(skipModifier(node.nodeType)!) == typeKey(valueType)) {
		return emitAddressToPacked(s, s.layouts, compileAddressOperand(s, dereferenced), valueType);
	}
	if (addressedMemberOf(s, node) >= 0 && typeKey(skipModifier(node.nodeType)!) == typeKey(valueType)) return emitAddressToPacked(s, s.layouts, compileFieldOwner(s, node), valueType);
	if (blockElementAccess(s, node) != null && typeKey(skipModifier(node.nodeType)!) == typeKey(valueType)) return emitAddressToPacked(s, s.layouts, compileBlockElementAddress(s, node), valueType);
	if (node.kind == NodeKind.HiddenDeref && addressedStructOf(s, node.nodeType) != null && typeKey(node.nodeType!) == typeKey(valueType)) {
		const inner = (node.data as HiddenDerefData).expr;
		if (isAddressValue(s, inner)) return emitAddressToPacked(s, s.layouts, compileExpr(s, inner), valueType);
	}
	const value = compileExprRaw(s, node);
	const result = emitTypedCellToPacked(s, s.layouts, { reg: value, valueType, shape: { words: 1, block: false } });
	if (makesFreshCell(s, node) && inRefFile(classOfReg(s, value))) emitInst(s, raiserABC(RaiserOpcode.RcDec, value, 0, 0));
	return result;
}

function literalArmOf(node: Node): Type | null {
	const union = node.kind == NodeKind.ObjectLiteral && node.variantSlot > 0 ? skipModifier(node.nodeType) : null;
	if (union == null || union.kind != TypeKind.Union || union.typeFlags.has(TypeFlag.ValueUnion)) return null;
	if (node.variantSlot > union.typeChildren.length) throw new Error(`internal: an object literal names arm ${node.variantSlot - 1} of ${typeDisplayName(union)}, which has ${union.typeChildren.length}`);
	return union.typeChildren[node.variantSlot - 1];
}

function compileTypedExpr(s: RaiserCompState, node: Node): int32 {
	const arm = literalArmOf(node);
	if (arm != null && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, arm) != null) return emitPackedToLegacy(s, s.layouts, compilePackedExpr(s, node, arm)).reg;
	if (packedSlotShapeOf(s.funcMap.instantiation, s.layouts, node.nodeType) != null &&
		(node.kind == NodeKind.ObjectLiteral || node.kind == NodeKind.ConditionalExpr)) return emitPackedToLegacy(s, s.layouts, compilePackedExpr(s, node, node.nodeType!)).reg;
	const reg = compileExprRaw(s, node);
	if (classOfReg(s, reg) != RaiserRegClass.Dyn || holdsLocation(node) || node.resolvedSym != null && node.resolvedSym == s.lentParam) return reg;
	const cls = regClassOf(s, node.nodeType);
	if (cls == RaiserRegClass.Dyn) return reg;
	const plain = allocReg(s, cls);
	emitInst(s, raiserABC(RaiserOpcode.Move, plain, reg, 0));
	return plain;
}

function holdsLocation(node: Node): boolean {
	if (node.kind == NodeKind.HiddenAddr) return true;
	const sym = node.resolvedSym;
	if (node.kind != NodeKind.Identifier || sym == null || sym.symbolType == null) return false;
	const held = sym.symbolType.kind;
	return held == TypeKind.Var || held == TypeKind.Borrow || held == TypeKind.Ref || held == TypeKind.Ptr;
}

function convertProjectedValue(
	s: RaiserCompState, node: Node, value: int32, sourceType: Type,
): int32 {
	if (node.flags.has(NodeFlag.ObjCheck)) return emitObjConv(s, node, value);
	if (node.flags.has(NodeFlag.ConvCheck)) {
		const viaObject = holdsTargetObject(sourceType, node.nodeType);
		emitUnionConv(s, value, sourceType, node.nodeType, viaObject);
		if (viaObject) emitObjConv(s, node, value);
		emitLitConv(s, node, value);
	}
	return emitNumericConv(s, value, sourceType, node.nodeType);
}

function cellMaybeCarrier(s: RaiserCompState, node: Node): RaiserFramePlace | null {
	if (node.kind != NodeKind.MemberExpr || node.nodeType == null) return null;
	const d = node.data as MemberExprData;
	const cell = cellMaybeFieldOf(s, d.object.nodeType, d.property, node.nodeType);
	return cell == null ? null : emitCellMaybeLoad(s, s.layouts, compileExpr(s, d.object), cell, node.nodeType);
}

interface InlineAt { name: string; slot: number; offset: number; }
interface InlineRoot extends InlineAt { owner: Node; }

function inlineRootOf(s: RaiserCompState, node: Node): InlineRoot | null {
	if (node.kind != NodeKind.MemberExpr || node.nodeType == null) return null;
	const d = node.data as MemberExprData;
	const owner = d.object.nodeType;
	if (owner == null) return null;
	const parent = memKindOf(node.nodeType) == MemKind.Block && !isCountedString(node.nodeType) ? inlineRootOf(s, d.object) : null;
	if (parent == null) {
		if (regClassOf(s, owner) != RaiserRegClass.Ref || !holdsCell(s, d.object)) return null;
		const at = inlineSlotOffset(s, owner, d.property);
		return at < 0 ? null : { owner: d.object, name: d.property, slot: layoutOf(owner).indexOf(d.property), offset: at };
	}
	const at = offsetOfField(s.layouts.target, bodyOf(skipModifier(owner)!), d.property);
	if (at < 0) throw new Error(`internal: struct ${typeDisplayName(owner)} has no field '${d.property}' to reach inside its owner's cell`);
	return { owner: parent.owner, name: parent.name, slot: parent.slot, offset: parent.offset + at };
}

// The byte offset in its owner's cell of the struct the member expression `node` names, -1 when it is no inline one: the struct sits
// in the cell itself, so its address is the cell's memory plus this offset.
export function inlineFieldOffset(s: RaiserCompState, node: Node): number {
	const root = inlineRootOf(s, node);
	return root == null ? -1 : root.offset;
}

interface InlinePart { owner: Node; name: string; slot: number; place: number; }

function inlinePartOf(s: RaiserCompState, member: Node): InlinePart | null {
	if (member.kind != NodeKind.MemberExpr || member.nodeType == null) return null;
	const text = isCountedString(member.nodeType);
	if (memKindOf(member.nodeType) == MemKind.Block && !text) return null;
	const d = member.data as MemberExprData;
	const root = inlineRootOf(s, d.object);
	if (root == null || d.object.nodeType == null) return null;
	const body = bodyOf(skipModifier(d.object.nodeType)!);
	const k = body.typeNames.indexOf(d.property);
	if (k < 0 || storesNothing(body, body.typeChildren[k])) return null;
	const mem = text ? MemKind.I64 : memKindOf(body.typeChildren[k]);
	const total = root.offset + offsetOfField(s.layouts.target, body, d.property);
	if (root.slot > MAX_SLOT || total > MAX_PLACE_OFFSET) return null;
	return { owner: root.owner, name: root.name, slot: root.slot, place: partPlace(total as int32, mem == MemKind.U64 || mem == MemKind.Ptr ? MemKind.I64 : mem) };
}

export function addressedMemberOf(s: RaiserCompState, node: Node): number {
	if (node.kind != NodeKind.MemberExpr || node.nodeType == null || memKindOf(node.nodeType) != MemKind.Block) return -1;
	const d = node.data as MemberExprData;
	if (d.object.nodeType == null || addressedStructOf(s, node.nodeType) == null || addressedStructOf(s, d.object.nodeType) == null || !holdsAddress(s, d.object)) return -1;
	return offsetOfField(s.layouts.target, bodyOf(skipModifier(d.object.nodeType)!), d.property);
}

function holdsCell(s: RaiserCompState, node: Node): boolean {
	return storedFramePlace(s, node, false) == null && !holdsAddress(s, node) && !packedRvalue(s, node);
}

function holdsAddress(s: RaiserCompState, node: Node): boolean {
	if (pointerDerefOf(s, node) != null || isAddressIdentifier(s, node) || blockElementAccess(s, node) != null) return true;
	if (node.kind == NodeKind.HiddenDeref) {
		const inner = (node.data as HiddenDerefData).expr;
		return addressedStructOf(s, node.nodeType) != null && (isAddressValue(s, inner));
	}
	return addressedMemberOf(s, node) >= 0;
}

// The register a field access of `member` reads its owner from: the cell holding the inline field for a part of one, else the owner's value or address.
function memberOwner(s: RaiserCompState, member: Node, part: InlinePart | null): int32 {
	return compileFieldOwner(s, part != null ? part.owner : (member.data as MemberExprData).object);
}

export function storeInlinePart(s: RaiserCompState, place: Node, value: int32): boolean {
	const part = inlinePartOf(s, place);
	if (part == null) return false;
	const nameIdx = addConst(s, raiserConstString((place.data as MemberExprData).property));
	emitInst(s, memberInst(s, place, part, false, memberOwner(s, place, part), nameIdx, value));
	return true;
}

function memberInst(s: RaiserCompState, member: Node, part: InlinePart | null, load: boolean, a: number, b: number, c: number): RaiserInstruction {
	if (part != null) return slotInst(load ? RaiserOpcode.LoadSlot : RaiserOpcode.StoreSlot, a, load ? b : addConst(s, raiserConstString(part.name)), load ? addConst(s, raiserConstString(part.name)) : c, part.slot, part.place);
	const md = member.data as MemberExprData;
	return fieldInst(s, md.object.nodeType, md.property, load ? RaiserOpcode.LoadField : RaiserOpcode.StoreField, load ? RaiserOpcode.LoadSlot : RaiserOpcode.StoreSlot, a, b, c);
}

function inlineAddressAt(s: RaiserCompState, owner: int32, offset: number): int32 {
	const cls = classOfReg(s, owner);
	if (cls != RaiserRegClass.Ref && cls != RaiserRegClass.Dyn) throw new Error(`internal: the owner of an inline field reached the Raiser as a ${regClassLetter(cls)} register, which holds no cell`);
	return emitCellAddress(s, owner, offset);
}

export function compileInlineAddress(s: RaiserCompState, node: Node, offset: number): int32 {
	return inlineAddressAt(s, compileFieldOwner(s, inlineRootOf(s, node)!.owner), offset);
}

// `left = right` where left is an inline field: the owner is read first, then the value, then its parts are stored at the field's address.
export function storeInlineField(s: RaiserCompState, left: Node, right: Node): RaiserFramePlace | null {
	const at = inlineFieldOffset(s, left);
	if (at < 0) return null;
	const owner = keepAcross(s, compileFieldOwner(s, inlineRootOf(s, left)!.owner), writesLocals(right));
	const source = compilePackedExpr(s, right, left.nodeType!);
	emitPackedToAddress(s, s.layouts, inlineAddressAt(s, owner, at), source);
	return source;
}

interface CountedPart { name: string; at: int32; mem: MemKind; kind: MemKind; text: boolean; type: Type; }

export function isCountedInline(s: RaiserCompState, node: Node): boolean {
	return node.nodeType != null && countedStructOf(s, node.nodeType) != null && inlineFieldOffset(s, node) >= 0;
}

function countedPartsOf(s: RaiserCompState, t: Type): CountedPart[] {
	const body = bodyOf(skipModifier(t)!);
	const parts: CountedPart[] = [];
	for (let i = 0; i < body.typeNames.length; i += 1) {
		const child = body.typeChildren[i];
		if (storesNothing(body, child)) continue;
		const text = isCountedString(child);
		const mem = text ? MemKind.I64 : memKindOf(child);
		parts.push({ name: body.typeNames[i], at: offsetOfField(s.layouts.target, body, body.typeNames[i]), mem: mem == MemKind.U64 || mem == MemKind.Ptr ? MemKind.I64 : mem, kind: text ? MemKind.Ptr : memKindOf(child), text, type: child });
	}
	return parts;
}

// A part of a counted struct held in a cell field (`root`) or at the address `owner` holds (`root` null).
function emitCountedPartLoad(s: RaiserCompState, owner: int32, root: InlineAt | null, part: CountedPart): int32 {
	const dest = allocFor(s, part.type);
	if (root == null) {
		const load = raiserABC(RaiserOpcode.LoadAt, dest, owner, part.at);
		load.slot = part.kind as int32;
		emitInst(s, load);
		return dest;
	}
	emitInst(s, slotInst(RaiserOpcode.LoadSlot, dest, owner, addConst(s, raiserConstString(root.name)), root.slot, partPlace((root.offset + part.at) as int32, part.mem)));
	return dest;
}

function emitCountedPartStore(s: RaiserCompState, owner: int32, root: InlineAt | null, part: CountedPart, value: int32): void {
	if (root == null) {
		const store = raiserABC(RaiserOpcode.StoreAt, owner, part.at, value);
		store.slot = part.kind as int32;
		emitInst(s, store);
		return;
	}
	emitInst(s, slotInst(RaiserOpcode.StoreSlot, owner, addConst(s, raiserConstString(root.name)), value, root.slot, partPlace((root.offset + part.at) as int32, part.mem)));
}

function conformedTo(s: RaiserCompState, value: int32, type: Type): int32 {
	const cls = regClassOf(s, type);
	if (classOfReg(s, value) == cls) return value;
	const converted = allocReg(s, cls);
	emitInst(s, raiserABC(RaiserOpcode.Move, converted, value, 0));
	return converted;
}

function sameTypeInner(node: Node, type: Type): Node {
	let inner = node;
	while (true) {
		let next: Node | null = null;
		if (inner.kind == NodeKind.HiddenStdConv || inner.kind == NodeKind.HiddenSubConv) next = (inner.data as HiddenStdConvData).convExpr;
		else if (inner.kind == NodeKind.TypeAssertion) next = (inner.data as TypeAssertionData).asExpr;
		else if (inner.kind == NodeKind.MoveExpr) next = (inner.data as MoveExprData).moveArg;
		if (next == null || next.nodeType == null || typeKey(next.nodeType) != typeKey(type)) return inner;
		inner = next;
	}
}

interface CountedSource { regs: int32[]; owned: boolean; cell: int32; release: boolean; }

function compileCountedSource(s: RaiserCompState, node: Node, type: Type, parts: CountedPart[], sink: boolean): CountedSource {
	const inner = sameTypeInner(node, type);
	const body = bodyOf(skipModifier(type)!);
	if (inner.kind == NodeKind.ObjectLiteral) {
		const d = inner.data as ObjectLiteralData;
		if (d.keys.length == d.properties.length && d.keys.every((key: string): boolean => body.typeNames.indexOf(key) >= 0)) {
			const given: int32[] = [];
			for (let i = 0; i < d.keys.length; i += 1) {
				const k = body.typeNames.indexOf(d.keys[i]);
				if (storesNothing(body, body.typeChildren[k])) {
					compileExprForEffect(s, d.properties[i]);
					given.push(-1);
				} else {
					given.push(conformedTo(s, compileExpr(s, d.properties[i]), body.typeChildren[k]));
				}
			}
			const regs: int32[] = [];
			for (const part of parts) {
				const at = d.keys.indexOf(part.name);
				regs.push(at >= 0 ? given[at] : emitZeroValue(s, part.type));
			}
			return { regs, owned: true, cell: -1, release: false };
		}
	}
	const held = inner.kind == NodeKind.Identifier ? storedFramePlace(s, inner) : null;
	if (held != null && isCountedBlock(s.funcMap.instantiation, held.valueType)) {
		return { regs: parts.map((part: CountedPart): int32 => emitPackedLoad(s, s.layouts, packedField(s, s.layouts, held, part.name))), owned: sink, cell: -1, release: false };
	}
	if (inner.kind == NodeKind.MemberExpr && isCountedInline(s, inner)) {
		const root = inlineRootOf(s, inner)!;
		const owner = compileFieldOwner(s, root.owner);
		return { regs: parts.map((part: CountedPart): int32 => emitCountedPartLoad(s, owner, root, part)), owned: sink, cell: -1, release: false };
	}
	if (holdsAddress(s, inner)) {
		const address = compileStructAddress(s, inner);
		return { regs: parts.map((part: CountedPart): int32 => emitCountedPartLoad(s, address, null, part)), owned: sink, cell: -1, release: false };
	}
	const cell = compileExpr(s, inner);
	if (classOfReg(s, cell) != RaiserRegClass.Ref) throw new Error(`internal: a counted struct of ${typeDisplayName(type)} reached the Raiser as a ${regClassLetter(classOfReg(s, cell))} register, which holds no cell`);
	const regs: int32[] = [];
	for (const part of parts) {
		const value = allocFor(s, part.type);
		emitInst(s, fieldInst(s, inner.nodeType, part.name, RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, value, cell, addConst(s, raiserConstString(part.name))));
		regs.push(value);
	}
	return { regs, owned: false, cell, release: makesFreshCell(s, inner) || sink && heldInCell(s, inner) };
}

const COUNTED_RAW = 0;
const COUNTED_COPY = 1;
const COUNTED_SINK = 2;

// The old strings are released after the new parts are stored, so a source that names the old value is read before it is released.
function storeCountedParts(s: RaiserCompState, owner: int32, root: InlineAt | null, parts: CountedPart[], source: CountedSource, mode: int32): void {
	const counting = mode != COUNTED_RAW;
	const olds: int32[] = [];
	if (counting && !source.owned) {
		for (let i = 0; i < parts.length; i += 1) if (parts[i].text) emitInst(s, raiserABC(RaiserOpcode.RcInc, source.regs[i], 0, 0));
	}
	if (counting) {
		for (const part of parts) if (part.text) olds.push(emitCountedPartLoad(s, owner, root, part));
	}
	for (let i = 0; i < parts.length; i += 1) emitCountedPartStore(s, owner, root, parts[i], source.regs[i]);
	for (const old of olds) emitInst(s, raiserABC(RaiserOpcode.RcDec, old, 0, 0));
	if (source.release) emitInst(s, raiserABC(RaiserOpcode.RcDec, source.cell, 0, 0));
}

export function storeInlineCounted(s: RaiserCompState, left: Node, right: Node, mode: int32): void {
	const root = inlineRootOf(s, left)!;
	const owner = keepAcross(s, compileFieldOwner(s, root.owner), writesLocals(right));
	const parts = countedPartsOf(s, left.nodeType!);
	storeCountedParts(s, owner, root, parts, compileCountedSource(s, right, left.nodeType!, parts, mode == COUNTED_SINK), mode);
}

export function countedStoreMode(sink: boolean): int32 {
	return sink ? COUNTED_SINK : COUNTED_COPY;
}

export function zeroInlineCounted(s: RaiserCompState, owner: int32, root: InlineAt | null, type: Type, release: boolean): void {
	const parts = countedPartsOf(s, type);
	const regs: int32[] = [];
	for (const part of parts) regs.push(emitZeroValue(s, part.type));
	storeCountedParts(s, owner, root, parts, { regs, owned: true, cell: -1, release: false }, release ? COUNTED_COPY : COUNTED_RAW);
}

export function isCountedInlineSlot(s: RaiserCompState, t: Type | null, slot: number): boolean {
	if (!isInlineSlot(s, t, slot)) return false;
	const type = declaredFieldType(t!, layoutOf(t)[slot]);
	return type != null && countedStructOf(s, type) != null;
}

export function zeroInlineCountedSlot(s: RaiserCompState, cell: int32, t: Type | null, slot: number): void {
	const name = layoutOf(t)[slot];
	zeroInlineCounted(s, cell, { name, slot, offset: inlineSlotOffset(s, t, name) }, declaredFieldType(t!, name)!, false);
}

export function zeroInlineCountedField(s: RaiserCompState, place: Node, release: boolean): void {
	const root = inlineRootOf(s, place)!;
	zeroInlineCounted(s, compileFieldOwner(s, root.owner), root, place.nodeType!, release);
}

export function destroyInlineCounted(s: RaiserCompState, place: Node): void {
	zeroInlineCountedField(s, place, true);
}

export function holdInlineCounted(s: RaiserCompState, place: Node): void {
	const root = inlineRootOf(s, place)!;
	const owner = compileFieldOwner(s, root.owner);
	for (const part of countedPartsOf(s, place.nodeType!)) if (part.text) emitInst(s, raiserABC(RaiserOpcode.RcInc, emitCountedPartLoad(s, owner, root, part), 0, 0));
}

export function inlineCountedToCell(s: RaiserCompState, place: Node, transfer: boolean): int32 {
	const block = emitAddressToPacked(s, s.layouts, compileInlineAddress(s, place, inlineFieldOffset(s, place)), place.nodeType!);
	if (!transfer) emitCountedHold(s, s.layouts, block);
	return emitCountedBlockToCell(s, s.layouts, block);
}

// The counted struct at `address` takes the parts of `right`: a copy counts them, a sink takes them, and the old strings are released after the new parts are stored.
export function storeCountedAt(s: RaiserCompState, address: int32, type: Type, right: Node, mode: int32): void {
	const owner = keepAcross(s, address, writesLocals(right));
	const parts = countedPartsOf(s, type);
	storeCountedParts(s, owner, null, parts, compileCountedSource(s, right, type, parts, mode == COUNTED_SINK), mode);
}

export function zeroCountedAt(s: RaiserCompState, address: int32, type: Type, release: boolean): void {
	zeroInlineCounted(s, address, null, type, release);
}

export function holdCountedAt(s: RaiserCompState, address: int32, type: Type): void {
	for (const part of countedPartsOf(s, type)) if (part.text) emitInst(s, raiserABC(RaiserOpcode.RcInc, emitCountedPartLoad(s, address, null, part), 0, 0));
}

export function addressCountedToCell(s: RaiserCompState, address: int32, type: Type, transfer: boolean): int32 {
	const block = emitAddressToPacked(s, s.layouts, address, type);
	if (!transfer) emitCountedHold(s, s.layouts, block);
	return emitCountedBlockToCell(s, s.layouts, block);
}

// A sink into an inline field copies the source's parts out and consumes the source's cell, as a sink into a cell does.
export function releaseSunkCell(s: RaiserCompState, source: Node): void {
	const reg = sunkCellRegister(s, source);
	if (reg >= 0) emitInst(s, raiserABC(RaiserOpcode.RcDec, reg, 0, 0));
}

export function sunkCellRegister(s: RaiserCompState, source: Node): int32 {
	if (!heldInCell(s, source) || inlineFieldOffset(s, source) >= 0) return -1;
	const reg = compileExpr(s, source);
	return inRefFile(classOfReg(s, reg)) ? reg : -1;
}

function cellMaybeStore(s: RaiserCompState, left: Node, right: Node): RaiserFramePlace | null {
	if (left.kind != NodeKind.MemberExpr || left.nodeType == null) return null;
	const md = left.data as MemberExprData;
	const cell = cellMaybeFieldOf(s, md.object.nodeType, md.property, left.nodeType);
	if (cell == null) return null;
	const objReg = keepAcross(s, compileExpr(s, md.object), writesLocals(right));
	const source = compilePackedExpr(s, right, left.nodeType);
	emitCellMaybeStore(s, s.layouts, objReg, cell, source);
	return source;
}

function unwrapCellCarrier(s: RaiserCompState, node: Node, inner: Node): int32 {
	const carrier = compileExpr(s, inner);
	const nil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, nil, carrier, RaiserValueKind.Nil as int32));
	emitInst(s, raiserABC(RaiserOpcode.BTruthy, nil, 0, 1));
	const present = emitJumpPlaceholder(s);
	emitTrap(s, nullAccessHead(peelTransparentInstance(inner.nodeType!)) + "null'");
	patchJumpTo(s, present, codeLen(s));
	return convertProjectedValue(s, node, carrier, maybePayloadType(inner.nodeType!)!);
}

function compileExprRaw(s: RaiserCompState, node: Node): int32 {
	const frame = packedRvalue(s, node) ? null : packedPlaceOf(s, node);
	if (frame != null) return vmLayoutOf(s.layouts, frame.valueType).kind == MemKind.Block && !isCountedString(frame.valueType) ? emitPackedToLegacy(s, s.layouts, frame).reg : emitPackedLoad(s, s.layouts, frame);
	if (node.kind == NodeKind.TypeAssertion) {
		const inner = (node.data as TypeAssertionData).asExpr;
		if (inner.nodeType != null && isMaybeType(peelTransparentInstance(inner.nodeType)) && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, inner.nodeType) != null && !isMaybeType(peelTransparentInstance(node.nodeType!))) {
			const carrier = packedPlaceOf(s, inner) ?? cellMaybeCarrier(s, inner);
			if (carrier == null) return unwrapCellCarrier(s, node, inner);
			checkPackedPresent(s, carrier);
			const payload = packedField(s, s.layouts, carrier, "value");
			const value = vmLayoutOf(s.layouts, payload.valueType).kind == MemKind.Block ? emitPackedToLegacy(s, s.layouts, payload).reg : emitPackedLoad(s, s.layouts, payload);
			return convertProjectedValue(s, node, value, payload.valueType);
		}
	}
	if (node.kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		const owner = packedReadOwner(s, d.object, d.property);
		if (owner != null) {
			const body = bodyOf(owner.valueType);
			if (d.property == "length" && (body.kind == TypeKind.SizedArray || body.kind == TypeKind.Tuple)) {
				const length = allocWord(s);
				emitLoadConst(s, length, raiserInt((body.kind == TypeKind.SizedArray ? body.typeValue : body.typeChildren.length) as int64));
				return length;
			}
			const at = body.typeNames.indexOf(d.property);
			if (at >= 0 && storesNothing(body, body.typeChildren[at])) {
				return literalValue(s, body.typeChildren[at]);
			}
			if (isMaybeType(body) && d.property == "value" && node.flags.has(NodeFlag.ConvCheck)) checkPackedPresent(s, owner);
			const field = packedField(s, s.layouts, owner, d.property);
			return vmLayoutOf(s.layouts, field.valueType).kind == MemKind.Block && !isCountedString(field.valueType) ? emitPackedToLegacy(s, s.layouts, field).reg : emitPackedLoad(s, s.layouts, field);
		}
		const inlineAt = inlineFieldOffset(s, node);
		if (inlineAt >= 0 && isCountedInline(s, node)) throw new Error(`internal: the struct field '${d.property}' with string parts is read whole where its owner's cell holds it, by a use that gives it no copy: the analyzer leaves a cell value to its own temporary, at ${node.location.line}:${node.location.column}`);
		if (inlineAt >= 0) return emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, compileInlineAddress(s, node, inlineAt), node.nodeType!)).reg;
		if (addressedMemberOf(s, node) >= 0) return emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, compileFieldOwner(s, node), node.nodeType!)).reg;
		if (d.object.nodeType != null && isMaybeType(peelTransparentInstance(d.object.nodeType)) && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, d.object.nodeType) != null) {
			const carrier = compileExpr(s, d.object);
			if (d.property == "value") {
				if (node.flags.has(NodeFlag.ConvCheck)) {
					const nil = allocBool(s);
					emitInst(s, raiserABC(RaiserOpcode.IsKind, nil, carrier, RaiserValueKind.Nil as int32));
					emitInst(s, raiserABC(RaiserOpcode.BTruthy, nil, 0, 1));
					const done = emitJumpPlaceholder(s);
					emitTrap(s, nullAccessHead(peelTransparentInstance(d.object.nodeType)) + "null'");
					patchJumpTo(s, done, codeLen(s));
				}
				return carrier;
			}
			const nil = allocBool(s);
			emitInst(s, raiserABC(RaiserOpcode.IsKind, nil, carrier, RaiserValueKind.Nil as int32));
			const present = allocBool(s);
			emitLogicalNot(s, present, nil);
			return present;
		}
	}

	return match (node.kind) {
		NodeKind.NumberLiteral => {
			const d = node.data as NumberLiteralData;
			const reg = isFloatExpr(node) ? allocFloat(s) : allocWord(s);
			if (isFloatExpr(node)) {
				const narrow = node.nodeType != null && peelDistinct(node.nodeType).kind == TypeKind.Float32;
				emitLoadConst(s, reg, raiserFloat(narrow ? (d.value as float32) as float64 : d.value));
			} else {
				emitLoadConst(s, reg, raiserInt(d.intVal));
			}
			return reg;
		},
		NodeKind.StringLiteral => {
			const d = node.data as StringLiteralData;
			const reg = allocRef(s);
			emitLoadConst(s, reg, raiserConstString(d.value));
			return reg;
		},
		NodeKind.BooleanLiteral => {
			const d = node.data as BooleanLiteralData;
			const reg = allocBool(s);
			emitLoadConst(s, reg, raiserBool(d.boolValue));
			return reg;
		},
		NodeKind.NullLiteral => {
			const reg = allocRef(s);
			emitLoadConst(s, reg, raiserNil());
			return reg;
		},
		NodeKind.Identifier => {
			const global = resolveGlobal(s, node.resolvedSym);
			if (global >= 0) {
				const loaded = resolveLocal(s, node.resolvedSym);
				if (loaded >= 0) return loaded;
				const destination = allocFor(s, node.resolvedSym != null && node.resolvedSym!.symbolType != null ? node.resolvedSym!.symbolType : node.nodeType);
				emitInst(s, raiserABC(RaiserOpcode.LoadGlobal, destination, global, 0));
				return destination;
			}
			const reg = resolveLocal(s, node.resolvedSym);
			if (reg >= 0) return reg;
			if (node.resolvedSym != null && node.resolvedSym.builtinKind == BuiltinKind.NaN) {
				const nanReg = allocFloat(s);
				emitLoadConst(s, nanReg, raiserFloat(NaN));
				return nanReg;
			}
			if (node.resolvedSym != null && node.resolvedSym.builtinKind == BuiltinKind.Infinity) {
				const infinityReg = allocFloat(s);
				emitLoadConst(s, infinityReg, raiserFloat(Infinity));
				return infinityReg;
			}
			if (node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.EnumMember
				&& node.resolvedSym.symbolType != null) {
				return compileEnumOrdinal(s, node, node.resolvedSym);
			}
			const funcIdx = resolveRoutine(s, node.resolvedSym);
			if (funcIdx >= 0) {
				const missing = node.resolvedSym!.nativeName != "" ? checkHostBridgeCoverage(s.funcMap, node.resolvedSym!, node) : "";
				if (missing != "") return emitTrapValue(s, missing, node.nodeType);
				const r = allocWord(s);
				emitLoadRoutine(s, r, legacyRoutineIndex(s, funcIdx));
				return r;
			}
			// Module-level const — the reference inlines skConst through the
			// symbol's defining AST: compile the initializer at the use site.
			// Consts are immutable by construction, so the value at the
			// declaration is the value at every use; mutable module vars
			// keep falling through to the error below.
			if (node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.Variable
				&& node.resolvedSym.declNode != null
				&& node.resolvedSym.declNode.kind == NodeKind.VariableDecl
				&& !node.resolvedSym.symFlags.has(SymbolFlag.Mutable)) {
				const vd = node.resolvedSym.declNode.data as VariableDeclData;
				if (vd.initializer != null) {
					return compileExpr(s, vd.initializer);
				}
			}
			return refuseUnboundIdentifier(s, node);
		},
		NodeKind.BinaryExpr => { return compileBinaryExpr(s, node); },
		NodeKind.UnaryExpr => { return compileUnaryExpr(s, node); },
		NodeKind.CallExpr => { return compileCallExpr(s, node); },
		NodeKind.ConditionalExpr => { return compileConditionalExpr(s, node); },
		NodeKind.TypeAssertion => {
			const d = node.data as TypeAssertionData;
			const refused = refuseByteView(s, node, d.asExpr.nodeType, node.nodeType);
			if (refused >= 0) return refused;
			if (isVoidPointer(d.asExpr.nodeType) && addressedPtrTo(s, node.nodeType) != null) return compilePointerAddress(s, d.asExpr, node.nodeType);
			if (isVoidPointer(node.nodeType) && addressedPtrTo(s, d.asExpr.nodeType) != null) return emitVoidPointer(s, compileExpr(s, d.asExpr), node.nodeType);
			if (isVoidPointer(node.nodeType) && addressedStructOf(s, d.asExpr.nodeType) != null) return emitVoidPointer(s, compileStructAddress(s, d.asExpr), node.nodeType);
			if (isVoidPointer(node.nodeType) && skipModifier(d.asExpr.nodeType) != null && skipModifier(d.asExpr.nodeType)!.kind == TypeKind.Struct) {
				const msg = `cannot convert ${typeDisplayName(skipModifier(d.asExpr.nodeType)!)} to ${typeDisplayName(skipModifier(node.nodeType)!)} on the Raiser VM: only a struct of scalars has an address to give a Ptr<void>`;
				queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
				return emitTrapValue(s, msg, node.nodeType);
			}
			const reg = compileExpr(s, d.asExpr);
			if (node.flags.has(NodeFlag.ObjCheck)) return emitObjConv(s, node, reg);
			if (node.flags.has(NodeFlag.ConvCheck)) {
				if (d.asExpr.kind != NodeKind.HiddenSubConv) {
					const viaObject = holdsTargetObject(d.asExpr.nodeType, node.nodeType);
					emitUnionConv(s, reg, d.asExpr.nodeType, node.nodeType, viaObject);
					if (viaObject) emitObjConv(s, node, reg);
				}
				emitLitConv(s, node, reg);
			}
			return emitNumericConv(s, reg, d.asExpr.nodeType, node.nodeType);
		},
		NodeKind.UpdateExpr => { return compileUpdateExpr(s, node, false); },
		NodeKind.ArrayLiteral => { return compileArrayLiteral(s, node); },
		NodeKind.ArrayAccess => { return compileArrayAccess(s, node); },
		NodeKind.MemberExpr => { return compileMemberExpr(s, node); },
		NodeKind.ObjectLiteral => { return compileObjectLiteral(s, node); },
		NodeKind.NewExpr => { return compileNewExpr(s, node); },
		NodeKind.MoveExpr => {
			const d = node.data as MoveExprData;
			if (isCountedInline(s, d.moveArg)) return inlineCountedToCell(s, d.moveArg, true);
			return compileExpr(s, d.moveArg);
		},
		NodeKind.OutExpr => { return compileExpr(s, (node.data as OutExprData).outArg); },
		NodeKind.AwaitExpr => {
			const d = node.data as AwaitExprData;
			const futReg = compileExpr(s, d.awaitArg);
			const dest = allocFor(s, node.nodeType);
			emitInst(s, raiserABC(RaiserOpcode.Await, dest, futReg, 0));
			if (d.awaitArg.kind == NodeKind.CallExpr && isAwaitable(d.awaitArg.nodeType) && inRefFile(classOfReg(s, futReg))) emitInst(s, raiserABC(RaiserOpcode.RcDec, futReg, 0, 0));
			return dest;
		},
		// Hidden* nodes are checker-inserted markers (deref point for Ref<Struct>,
		// implicit type conversion). Raiser VM is dynamically typed and has no
		// pointer-vs-value distinction — passthrough compile the inner expr.
		// Mirrors C backend (expressions.ms:852,860,868) and JS backend
		// (jsgen.ms:81-82). Without these arms the chain `o.inner.msg` on a
		// Ref<Struct> field silently fell through to LoadConst nil, breaking
		// every @comptime access on cross-module Ref<Struct> types.
		NodeKind.HiddenDeref => {
			const hd = node.data as HiddenDerefData;
			const dereferenced = pointerDerefOf(s, node);
			if (dereferenced != null) return emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, compileAddressOperand(s, dereferenced), skipModifier(node.nodeType)!)).reg;
			const pointer = compileExpr(s, hd.expr);
			if (classOfReg(s, pointer) == RaiserRegClass.Word && addressedStructOf(s, node.nodeType) != null) return emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, pointer, skipModifier(node.nodeType)!)).reg;
			const viewType = hd.expr.kind == NodeKind.Identifier && hd.expr.resolvedSym != null ? hd.expr.resolvedSym.symbolType : hd.expr.nodeType;
			if (!heldByLocation(s, node.nodeType) || borrowHoldsReference(viewType)) return pointer;
			const dest = allocFor(s, node.nodeType);
			emitInst(s, raiserABC(RaiserOpcode.LoadDeref, dest, pointer, 0));
			return dest;
		},
		NodeKind.HiddenAddr => {
			const hd = node.data as HiddenDerefData;
			if (wordAddressNode(s, node)) return compileStructAddress(s, hd.expr);
			if (!heldByLocation(s, hd.expr.nodeType) || borrowHoldsReference(node.nodeType)) return compileExpr(s, hd.expr);
			const stored = projectedPlace(hd.expr);
			if (stored != null && isPlace(s, stored)) return compileAddress(s, stored);
			if (!isPlace(s, hd.expr)) return compileCellAddress(s, node, hd.expr);
			return compileAddress(s, hd.expr);
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			const hd = node.data as HiddenStdConvData;
			const refused = refuseByteView(s, node, hd.convExpr.nodeType, hd.convType);
			if (refused >= 0) return refused;
			if (isVoidPointer(hd.convExpr.nodeType) && addressedPtrTo(s, hd.convType) != null) return compilePointerAddress(s, hd.convExpr, hd.convType);
			if (isVoidPointer(hd.convType) && addressedPtrTo(s, hd.convExpr.nodeType) != null) return emitVoidPointer(s, compileExpr(s, hd.convExpr), hd.convType);
			if (isSpanType(hd.convType) && typedArrayElement(hd.convExpr.nodeType) != null) return compileTypedArraySpan(s, hd.convExpr);
			const reg = compileConvOperand(s, hd);
			if (node.variantSlot > 0 && node.flags.has(NodeFlag.ConvCheck)) emitUnionConv(s, reg, hd.convExpr.nodeType, hd.convType);
			if (isSpanType(hd.convType) && exprIsString(s, hd.convExpr)) return compileStringBytes(s, reg);
			return emitNumericConv(s, reg, hd.convExpr.nodeType, hd.convType);
		},
		// Statement-list-in-expression position: run n-1 statements, the last
		// ExprStmt is the value — the reference VM's stmt-list-expr shape.
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			const n = d.statements.length;
			if (n == 0) {
				const reg = allocRef(s);
				emitLoadConst(s, reg, raiserNil());
				return reg;
			}
			let i = 0;
			while (i < n - 1) {
				compileStmt(s, d.statements[i]);
				i = i + 1;
			}
			const last = d.statements[n - 1];
			if (last.kind == NodeKind.ExprStmt) {
				const ld = last.data as ExprStmtData;
				return compileExpr(s, ld.expr);
			}
			compileStmt(s, last);
			const reg = allocRef(s);
			emitLoadConst(s, reg, raiserNil());
			return reg;
		},
		_ => {
			// Unsupported node kind: report instead of silently splicing nil.
			const msg = `cannot compile node kind ${node.kind} at comptime: unsupported by the Raiser bytecode compiler`;
			queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
			return emitTrapValue(s, msg, node.nodeType);
		},
	};
}

function compileConvOperand(s: RaiserCompState, hd: HiddenStdConvData): int32 {
	const operand = hd.convExpr;
	const into = skipModifier(hd.convType);
	if (operand.kind == NodeKind.Identifier && into != null && into.kind == TypeKind.Union) {
		const funcIdx = resolveRoutine(s, operand.resolvedSym);
		if (funcIdx >= 0) return emitClosurePair(s, funcIdx, -1);
	}
	return compileExpr(s, operand);
}

// --- Binary ---

function isRefParamTarget(left: Node): boolean {
	const sym = left.resolvedSym;
	return left.kind == NodeKind.Identifier && sym != null && sym.symbolKind == SymbolKind.Parameter
		&& sym.symbolType != null && sym.symbolType.kind == TypeKind.Var;
}

function isFreshValue(node: Node): boolean {
	return node.kind == NodeKind.ArrayLiteral || node.kind == NodeKind.ObjectLiteral || node.kind == NodeKind.CallExpr;
}

function isAddressTarget(s: RaiserCompState, left: Node): boolean {
	if (isRefParamTarget(left)) return addressedRefTo(s, left.resolvedSym!.symbolType) != null;
	if (pointerDerefOf(s, left) != null || addressedMemberOf(s, left) >= 0) return true;
	if (left.kind != NodeKind.HiddenDeref || addressedStructOf(s, left.nodeType) == null) return false;
	const inner = (left.data as HiddenDerefData).expr;
	return isAddressValue(s, inner);
}

// A whole struct written through its address: the right side is built first, then stored part by part.
function assignThroughAddress(s: RaiserCompState, left: Node, right: Node): RaiserFramePlace {
	const refParam = isRefParamTarget(left);
	const pointee = refParam ? addressedRefTo(s, left.resolvedSym!.symbolType)! : skipModifier(left.nodeType)!;
	if (countedStructOf(s, pointee) != null) throw new Error(`internal: a struct with string parts is assigned through its address by a plain assignment at ${left.location.line}:${left.location.column}, which skips the sink or copy row that counts its strings`);
	const source = compilePackedExpr(s, right, pointee);
	const dereferenced = pointerDerefOf(s, left);
	const address = dereferenced != null ? compileAddressOperand(s, dereferenced) : addressedMemberOf(s, left) >= 0 ? compileFieldOwner(s, left) : compileExpr(s, refParam ? left : (left.data as HiddenDerefData).expr);
	emitPackedToAddress(s, s.layouts, address, source);
	return source;
}

// The struct `source` names stored part by part over the struct at `address`.
export function storeStructAt(s: RaiserCompState, address: int32, source: Node, type: Type): void {
	emitPackedToAddress(s, s.layouts, address, compilePackedExpr(s, source, type));
}

function compileValueAssign(s: RaiserCompState, left: Node, right: Node): int32 {
	if (isAddressTarget(s, left)) return emitPackedToLegacy(s, s.layouts, assignThroughAddress(s, left, right)).reg;
	if (isRefParamTarget(left)) {
		const pointeeType = left.resolvedSym!.symbolType.typeReturn;
		const paramReg = resolveLocal(s, left.resolvedSym);
		if (paramReg < 0 || heldByLocation(s, pointeeType)) return -1;
		const srcReg = compileExpr(s, right);
		const written = emitAggregateAssign(s, paramReg, srcReg, pointeeType, isFreshValue(right));
		if (written >= 0) return written;
		return emitValueAssign(s, paramReg, srcReg, pointeeType);
	}
	if (!needsValueAssign(s, left.nodeType)) return -1;
	if (left.kind == NodeKind.HiddenDeref) {
		const srcReg = compileExpr(s, right);
		const pointee = compileExpr(s, (left.data as HiddenDerefData).expr);
		if (!heldByLocation(s, left.nodeType)) {
			const written = emitAggregateAssign(s, pointee, srcReg, left.nodeType, isFreshValue(right));
			if (written >= 0) return written;
			return emitValueAssign(s, pointee, srcReg, left.nodeType);
		}
		const held = allocFor(s, left.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadDeref, held, pointee, 0));
		const result = emitValueAssign(s, held, srcReg, left.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.StoreDeref, pointee, 0, result));
		return result;
	}
	return -1;
}

function holdsClassInstance(node: Node): boolean {
	let t = skipModifier(node.nodeType);
	const nonNull = t != null ? nonNullMemberOfNullable(t) : null;
	if (nonNull != null) t = nonNull;
	return t != null && t.kind == TypeKind.Ref && t.sym != null && t.sym.symbolKind == SymbolKind.Class;
}

function isPointerTyped(node: Node): boolean {
	let t = skipModifier(node.nodeType);
	const nonNull = t != null ? nonNullMemberOfNullable(t) : null;
	if (nonNull != null) t = nonNull;
	return t != null && t.kind == TypeKind.Ptr;
}

function derefTarget(s: RaiserCompState, target: Node): Node | null {
	if (target.kind == NodeKind.HiddenDeref) {
		if (!heldByLocation(s, target.nodeType)) return null;
		return (target.data as HiddenDerefData).expr;
	}
	if (target.kind == NodeKind.ArrayAccess) {
		const d = target.data as ArrayAccessData;
		const held = skipModifier(d.array.nodeType);
		if (held != null && held.kind == TypeKind.Ptr && heldByLocation(s, target.nodeType)) return d.array;
	}
	return null;
}

function reservedCell(s: RaiserCompState, hidden: Node): int32 {
	const at = s.cellNodes.indexOf(hidden);
	return at < 0 ? -1 : s.cellRegs[at];
}

function reserveCells(s: RaiserCompState, args: Node[]): int32[] {
	const regs: int32[] = [];
	for (const a of args) {
		if (a.kind != NodeKind.HiddenAddr || isStatementBorrow(a)) continue;
		const inner = (a.data as HiddenDerefData).expr;
		if (!heldByLocation(s, inner.nodeType) || isPlace(s, inner) || (inRefFile(regClassOf(s, inner.nodeType)) && !(inner.nodeType != null && raiserStructSlotUnion(unwrapRef(inner.nodeType))))) continue;
		const stored = projectedPlace(inner);
		if (stored != null && isPlace(s, stored)) continue;
		const reg = allocRef(s);
		s.cellNodes.push(a);
		s.cellRegs.push(reg);
		regs.push(reg);
	}
	return regs;
}

function releaseCells(s: RaiserCompState, regs: int32[]): void {
	for (const reg of regs) {
		emitInst(s, raiserABC(RaiserOpcode.RcDec, reg, 0, 0));
		const at = s.cellRegs.indexOf(reg);
		s.cellNodes.splice(at, 1);
		s.cellRegs.splice(at, 1);
	}
}

// The expression holds an address: a by-address parameter or local, a value of a by-address type, or a call whose routine returns one.
export function isAddressValue(s: RaiserCompState, node: Node): boolean {
	if (isAddressIdentifier(s, node) || addressedRefTo(s, node.nodeType) != null) return true;
	if (node.kind != NodeKind.CallExpr) return false;
	const fn = skipModifier((node.data as CallExprData).callee.nodeType);
	return fn != null && fn.kind == TypeKind.Function && addressedRefTo(s, fn.typeReturn) != null;
}

export function isAddressIdentifier(s: RaiserCompState, node: Node): boolean {
	const sym = node.kind == NodeKind.Identifier ? node.resolvedSym : null;
	if (sym == null) return false;
	return addressedRefTo(s, sym.symbolType) != null || sym == s.lentParam && addressedStructOf(s, sym.symbolType) != null;
}

// The address of a struct of scalars that `place` names, as the Word register a by-address position holds: an address
// passed on as it is, the slot of the frame block that holds the value, the memory of the cell that holds it, or a frame
// block built for a value that is no place.
function compileStructAddress(s: RaiserCompState, place: Node): int32 {
	if (place.kind == NodeKind.OutExpr) return compileStructAddress(s, (place.data as OutExprData).outArg);
	const dereferenced = pointerDerefOf(s, place);
	if (dereferenced != null) return compileAddressOperand(s, dereferenced);
	if (isAddressIdentifier(s, place)) return compileExpr(s, place);
	if (blockElementAccess(s, place) != null) return compileBlockElementAddress(s, place);
	if (addressedMemberOf(s, place) >= 0) return compileFieldOwner(s, place);
	if (place.kind == NodeKind.HiddenDeref) {
		const inner = (place.data as HiddenDerefData).expr;
		if (isAddressValue(s, inner)) return compileExpr(s, inner);
	}
	if (addressedRefTo(s, place.nodeType) != null) return compileExpr(s, place);
	const frame = storedFramePlace(s, place);
	if (frame != null) return emitAddressOfBlock(s, s.layouts, frame);
	if (packedRvalue(s, place)) return emitAddressOfBlock(s, s.layouts, compilePackedExpr(s, place, place.nodeType!));
	const inlineAt = inlineFieldOffset(s, place);
	if (inlineAt >= 0) return compileInlineAddress(s, place, inlineAt);
	const handle = compileExpr(s, place);
	if (classOfReg(s, handle) != RaiserRegClass.Ref) throw new Error(`internal: the address of a ${place.kind.toString()} of ${place.nodeType == null ? "no type" : typeDisplayName(place.nodeType)} reached the Raiser as a ${regClassLetter(classOfReg(s, handle))} register, which is neither a frame block nor a cell`);
	const dest = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.AddrCell, dest, handle, 0));
	return dest;
}

// The pointer `node` dereferences when it is `p[]` (a HiddenDeref) or `p[0]` of a `Ptr` of a struct of scalars: the pointer is the struct's address.
export function pointerDerefOf(s: RaiserCompState, node: Node): Node | null {
	if (node.kind != NodeKind.ArrayAccess && node.kind != NodeKind.HiddenDeref) return null;
	const pointer = node.kind == NodeKind.ArrayAccess ? (node.data as ArrayAccessData).array : (node.data as HiddenDerefData).expr;
	return addressedPtrTo(s, pointer.nodeType) != null && addressedStructOf(s, node.nodeType) != null ? pointer : null;
}

function isVoidPointer(t: Type | null): boolean {
	let bare = skipModifier(t);
	if (bare == null) return false;
	const nonNull = nonNullMemberOfNullable(bare);
	if (nonNull != null) bare = skipModifier(nonNull);
	return bare != null && bare.kind == TypeKind.Ptr && bare.typeReturn != null && skipModifier(bare.typeReturn)!.kind == TypeKind.Void;
}

// A Ptr<void> holds an object's handle or the address a struct pointer was cast from, and the struct pointer cast from it is that address, or the address of the object cell's memory.
function compilePointerAddress(s: RaiserCompState, source: Node, target: Type | null): int32 {
	const held = compileExpr(s, source);
	const dest = regClassOf(s, target) == RaiserRegClass.Word ? allocWord(s) : allocDyn(s);
	emitInst(s, raiserABC(RaiserOpcode.AddrCell, dest, held, 0));
	return dest;
}

// A struct address cast to Ptr<void> stays that address, which the Ref register of the Ptr<void> holds as an Address handle.
function emitVoidPointer(s: RaiserCompState, address: int32, target: Type | null): int32 {
	const dest = allocFor(s, target);
	emitInst(s, raiserABC(RaiserOpcode.Box, dest, address, 0));
	return dest;
}

// The Word register that holds the address `pointer` names; a nullable pointer's register is unboxed, which stops the VM when it holds null.
export function compileAddressOperand(s: RaiserCompState, pointer: Node): int32 {
	if (blockElementAccess(s, pointer) != null) return compileBlockElementAddress(s, pointer);
	const inlineAt = inlineFieldOffset(s, pointer);
	if (inlineAt >= 0) return compileInlineAddress(s, pointer, inlineAt);
	if (addressedMemberOf(s, pointer) >= 0) return compileFieldOwner(s, pointer);
	const reg = compileExpr(s, pointer);
	const cls = classOfReg(s, reg);
	if (cls == RaiserRegClass.Word) return reg;
	if (cls != RaiserRegClass.Dyn) throw new Error(`internal: a pointer of ${pointer.nodeType == null ? "no type" : typeDisplayName(pointer.nodeType)} reached the Raiser as a ${regClassLetter(cls)} register, which is neither a Word nor a nullable pointer`);
	const word = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.Move, word, reg, 0));
	return word;
}

// The owner register of a field access: the address a by-address owner holds, else the value.
export function compileFieldOwner(s: RaiserCompState, object: Node): int32 {
	const inlineAt = inlineFieldOffset(s, object);
	if (inlineAt >= 0) return compileInlineAddress(s, object, inlineAt);
	const partAt = addressedMemberOf(s, object);
	if (partAt >= 0) return emitAddressPlus(s, compileFieldOwner(s, (object.data as MemberExprData).object), partAt);
	const dereferenced = pointerDerefOf(s, object);
	if (dereferenced != null) return compileAddressOperand(s, dereferenced);
	if (blockElementAccess(s, object) != null) return compileBlockElementAddress(s, object);
	if (object.kind == NodeKind.HiddenDeref && addressedStructOf(s, object.nodeType) != null) {
		const inner = (object.data as HiddenDerefData).expr;
		if (isAddressValue(s, inner)) return compileExpr(s, inner);
	}
	const viewed = addressedAssertionInner(s, object);
	if (viewed != null) return compileFieldOwner(s, viewed);
	return compileExpr(s, object);
}

function addressedAssertionInner(s: RaiserCompState, node: Node): Node | null {
	if (node.kind != NodeKind.TypeAssertion || node.flags.has(NodeFlag.ObjCheck) || node.flags.has(NodeFlag.ConvCheck)) return null;
	const inner = (node.data as TypeAssertionData).asExpr;
	const from = addressedStructOf(s, inner.nodeType);
	const to = addressedStructOf(s, node.nodeType);
	return from != null && to != null && typeKey(from) == typeKey(to) && holdsAddress(s, inner) ? inner : null;
}

function compileCellAddress(s: RaiserCompState, hidden: Node, value: Node): int32 {
	const held = reservedCell(s, hidden);
	if (held < 0) return compileFrameTempAddress(s, value, regClassOf(s, value.nodeType));
	const cell = allocBlock(s, [RaiserRegClass.Ref, regClassOf(s, value.nodeType)]);
	const slot = cell + 1;
	const reg = compileExpr(s, value);
	if (reg != slot) emitInst(s, raiserABC(RaiserOpcode.Move, slot, reg, 0));
	emitInst(s, raiserABC(RaiserOpcode.NewArray, cell, 1, 0));
	emitInst(s, raiserABC(RaiserOpcode.Move, held, cell, 0));
	const zero = allocWord(s);
	emitLoadConst(s, zero, raiserInt(0));
	const dest = allocDyn(s);
	emitInst(s, raiserABC(RaiserOpcode.AddrIndex, dest, cell, zero));
	return dest;
}

function isStatementBorrow(hidden: Node): boolean {
	return skipModifier(hidden.nodeType)?.kind == TypeKind.Borrow;
}

function compileFrameTempAddress(s: RaiserCompState, value: Node, valueClass: RaiserRegClass): int32 {
	const reg = compileExpr(s, value);
	const slot = allocReg(s, valueClass);
	emitInst(s, raiserABC(RaiserOpcode.Move, slot, reg, 0));
	declareLocal(s, makeSymbol(":addressed", SymbolKind.Temp, value.nodeType, false), slot);
	const dest = allocDyn(s);
	emitInst(s, raiserABC(RaiserOpcode.AddrReg, dest, slot, 0));
	return dest;
}

function isPlace(s: RaiserCompState, node: Node): boolean {
	if (node.kind == NodeKind.Identifier) {
		return resolveGlobal(s, node.resolvedSym) >= 0 || resolveLocal(s, node.resolvedSym) >= 0;
	}
	return node.kind == NodeKind.ArrayAccess || node.kind == NodeKind.MemberExpr || node.kind == NodeKind.HiddenDeref;
}

function compileAddress(s: RaiserCompState, place: Node): int32 {
	const dest = allocDyn(s);
	if (place.kind == NodeKind.Identifier) {
		const global = resolveGlobal(s, place.resolvedSym);
		if (global >= 0) {
			emitInst(s, raiserABx(RaiserOpcode.AddrGlobal, dest, global));
			return dest;
		}
		const local = resolveLocal(s, place.resolvedSym);
		if (local >= 0) {
			emitInst(s, raiserABC(RaiserOpcode.AddrReg, dest, local, 0));
			return dest;
		}
	} else if (place.kind == NodeKind.ArrayAccess) {
		const d = place.data as ArrayAccessData;
		const held = skipModifier(d.array.nodeType);
		if (held != null && held.kind == TypeKind.Ptr) return compileExpr(s, d.array);
		const arrReg = compileExpr(s, d.array);
		const idxReg = compileIndex(s, d.index);
		emitInst(s, raiserABC(RaiserOpcode.AddrIndex, dest, arrReg, idxReg));
		if (d.array.kind == NodeKind.ArrayAccess && (d.array.data as ArrayAccessData).index.kind == NodeKind.BinaryExpr) emitInst(s, raiserABC(RaiserOpcode.RcDec, arrReg, 0, 0));
		return dest;
	} else if (place.kind == NodeKind.MemberExpr) {
		const d = place.data as MemberExprData;
		const part = inlinePartOf(s, place);
		if (part != null) {
			const address = inlineAddressAt(s, compileFieldOwner(s, part.owner), placeOffset(part.place) as number);
			emitInst(s, raiserABC(RaiserOpcode.Box, dest, address, (place.nodeType != null && isCountedString(place.nodeType) ? MemKind.Ptr as int32 : part.place & 15) + 1));
			return dest;
		}
		const body = d.object.nodeType != null && holdsAddress(s, d.object) ? addressedStructOf(s, d.object.nodeType) : null;
		if (body != null) {
			const k = body.typeNames.indexOf(d.property);
			const offset = offsetOfField(s.layouts.target, body, d.property);
			if (k < 0 || offset < 0) throw new Error(`internal: struct ${typeDisplayName(body)} has no field '${d.property}' to take the address of`);
			const mem = body.typeChildren[k].kind == TypeKind.String ? MemKind.Ptr : memKindOf(body.typeChildren[k]);
			if (mem == MemKind.Block) throw new Error(`internal: field '${d.property}' of ${typeDisplayName(body)} is a struct held in place, whose address is its owner's plus its offset, not a typed scalar address`);
			emitInst(s, raiserABC(RaiserOpcode.Box, dest, emitAddressPlus(s, compileFieldOwner(s, d.object), offset), (mem as int32) + 1));
			return dest;
		}
		const objReg = compileExpr(s, d.object);
		emitInst(s, raiserABC(RaiserOpcode.AddrField, dest, objReg, addConst(s, raiserConstString(d.property))));
		return dest;
	} else if (place.kind == NodeKind.HiddenDeref) {
		return compileExpr(s, (place.data as HiddenDerefData).expr);
	}
	const msg = `internal: the Raiser VM has no address for a ${place.kind.toString()}`;
	queueRaiserCompileError(s.funcMap, msg, place.location.line, place.location.column);
	return emitTrapNil(s, msg);
}

// A name no local, global slot, routine or constant binds: a module `let` read or written by code that runs at comptime,
// whose state the VM does not hold. Refused at the site instead of reading nil or dropping the store.
export function refuseUnboundIdentifier(s: RaiserCompState, node: Node): int32 {
	const name = (node.data as IdentifierData).name;
	const sym = node.resolvedSym;
	if (sym != null && sym.symbolKind == SymbolKind.Variable && sym.symFlags.has(SymbolFlag.ImportC)) {
		const externMsg = `cannot read extern '${name}' in the Raiser VM: an extern let or const has no host value`;
		queueRaiserCompileError(s.funcMap, externMsg, node.location.line, node.location.column);
		return emitTrapValue(s, externMsg, node.nodeType);
	}
	let why = "no local, function, enum constant, or builtin binding reached the bytecode compiler";
	if (sym == null) why = "symbol did not resolve";
	else if (sym.symbolKind != SymbolKind.Variable) why = `symbol kind is ${sym.symbolKind}`;
	else if (sym.declNode == null) why = "symbol has no declaration node";
	else if (sym.declNode.kind != NodeKind.VariableDecl) why = `declaration node is ${sym.declNode.kind}`;
	else if (sym.symFlags.has(SymbolFlag.Mutable)) why = "symbol is mutable";
	else if ((sym.declNode.data as VariableDeclData).initializer == null) why = "declaration has no initializer";
	const msg = `cannot evaluate '${name}' at comptime: ${why}`;
	queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
	return emitTrapValue(s, msg, node.nodeType);
}

function refuseByteView(s: RaiserCompState, node: Node, source: Type | null, target: Type | null): int32 {
	const refusal = byteViewRefusal(source, target, true);
	if (refusal == null) return -1;
	const msg = refusal + " on the Raiser VM" + NO_BYTE_MEMORY;
	queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
	return emitTrapValue(s, msg, node.nodeType);
}

function refusePointerOp(s: RaiserCompState, node: Node): int32 {
	const refusal = pointerOpRefusal(node);
	if (refusal == null) return -1;
	const msg = refusal + " on the Raiser VM" + NO_ADDRESS_ARITHMETIC;
	queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
	return emitTrapValue(s, msg, node.nodeType);
}

export function classTargetKey(t: Type | null): string {
	let bare = t != null && t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	if (bare != null && bare.kind == TypeKind.Ref && bare.typeReturn != null) bare = bare.typeReturn;
	if (bare != null && bare.kind == TypeKind.GenericInstance) return monoInstanceName(bare);
	const sym = classSymOfType(bare);
	return sym != null && sym.symbolKind == SymbolKind.Class ? raiserClassKey(sym) : "";
}

function classDisplayName(key: string): string {
	const hash = key.lastIndexOf("#");
	const colon = key.lastIndexOf(":", hash);
	return hash < 0 ? key : key.slice(colon + 1, hash);
}

function classTargetDisplay(t: Type | null, key: string): string {
	let bare = t != null && t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t;
	if (bare != null && bare.kind == TypeKind.Ref && bare.typeReturn != null) bare = bare.typeReturn;
	return bare != null && bare.kind == TypeKind.GenericInstance ? typeDisplayName(bare) : classDisplayName(key);
}

function emitObjConv(s: RaiserCompState, node: Node, reg: int32): int32 {
	const key = classTargetKey(node.nodeType);
	if (key == "") {
		const msg = "internal: a checked object conversion has no class target";
		queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
		return emitTrapValue(s, msg, node.nodeType);
	}
	emitInst(s, raiserABC(RaiserOpcode.ObjConv, reg, classTargetOperand(s, node.nodeType, key), addConst(s, raiserConstString(classTargetDisplay(node.nodeType, key)))));
	return reg;
}

function unionMemberToken(s: RaiserCompState, m: Type): string {
	const kind = jsMemberKind(m);
	if (kind == "class") return "c" + classPackedKey(s, m, classTargetKey(m)).toString();
	if (kind == "null") return "n";
	if (kind == "boolean") return "b";
	if (kind == "number") return "u";
	if (kind == "string") return "s";
	if (kind == "bigint") return "g";
	if (kind == "array") return "a";
	return "o";
}

function classDepthOf(t: Type): int32 {
	let depth = 0;
	let up = classParentOf(t);
	while (up != null) {
		depth += 1;
		up = classParentOf(up);
	}
	return depth;
}

// A checked `as` out of a union whose members the VM tells apart by the held value, as C tells them
// apart by the stored tag: the members the target does not keep refuse the conversion.
function targetPayload(target: Type): Type | null {
	if (isMaybeType(target)) return target.typeReturn;
	return target.kind == TypeKind.Union ? unwrapRefNullUnion(target) : target;
}

function holdsTargetObject(source: Type | null, target: Type | null): boolean {
	if (source == null || target == null) return false;
	const union = peelTransparentInstance(isMaybeType(source) && source.typeReturn != null ? source.typeReturn : source);
	const payload = targetPayload(target);
	return union.kind == TypeKind.Union && !storesUnionTag(union) && payload != null && classTargetKey(target) != "" && objectPathHolders(union, payload).length > 0;
}

function emitUnionConv(s: RaiserCompState, reg: int32, source: Type | null, target: Type | null, keepsObjectHolders: boolean = false): void {
	if (source == null || target == null) return;
	const nullable = isMaybeType(source) && source.typeReturn != null;
	const union = peelTransparentInstance(nullable ? source.typeReturn! : source);
	if (union.kind != TypeKind.Union || storesUnionTag(union)) return;
	const members = union.typeChildren.slice(0);
	if (nullable) members.push(nullType());
	const kept: string[] = [];
	const aimed = isMaybeType(target) && target.typeReturn != null ? target.typeReturn : target;
	for (const m of aimed.kind == TypeKind.Union ? aimed.typeChildren : [aimed]) kept.push(unionMemberToken(s, m));
	if (isMaybeType(target)) kept.push("n");
	if (keepsObjectHolders) {
		for (const h of objectHolderSlots(union, targetPayload(target)!)) kept.push(unionMemberToken(s, union.typeChildren[h]));
	}
	const classes: Type[] = [];
	const rest: Type[] = [];
	for (const m of members) {
		if (jsMemberKind(m) == "class") classes.push(m); else rest.push(m);
	}
	let deepest = 0;
	for (const m of classes) {
		if (classDepthOf(m) > deepest) deepest = classDepthOf(m);
	}
	const ordered: Type[] = [];
	for (let depth = deepest; depth >= 0; depth -= 1) {
		for (const m of classes) {
			if (classDepthOf(m) == depth) ordered.push(m);
		}
	}
	for (const m of rest) ordered.push(m);
	let plan = "";
	let refuses = false;
	for (const m of ordered) {
		const token = unionMemberToken(s, m);
		const allowed = kept.includes(token);
		if (!allowed) refuses = true;
		const shown = unionMemberDisplay(m);
		plan += (allowed ? "+" : "-") + token + ";" + shown.length.toString() + ":" + shown;
	}
	if (!refuses) return;
	const names: string[] = [];
	for (const m of union.typeChildren) names.push(unionMemberDisplay(m));
	const unionShown = union.sym != null && union.sym.name != "" ? union.sym.name : names.join(" | ");
	const aimedNames: string[] = [];
	for (const m of aimed.kind == TypeKind.Union ? aimed.typeChildren : [aimed]) {
		if (m.kind != TypeKind.Null) aimedNames.push(unionMemberDisplay(m));
	}
	const aimedShown = aimedNames.join(" | ");
	const head = "member '" + aimedShown + "' is not accessible for type '" + unionShown + "' using '";
	emitInst(s, raiserABC(RaiserOpcode.UnionConv, reg, addConst(s, raiserConstString(plan)), addConst(s, raiserConstString(head))));
}

// A field read through a narrowed member of an enum-discriminated union, which C guards with the
// stored discriminant: the object the VM holds says its own, so a read of another member's field refuses.
function emitVariantRead(s: RaiserCompState, reg: int32, object: Node, field: string): void {
	const projection = object.kind == NodeKind.HiddenDeref ? (object.data as HiddenDerefData).expr : object;
	if (projection.kind != NodeKind.HiddenSubConv || projection.variantSlot <= 0) return;
	const hd = projection.data as HiddenStdConvData;
	const source = hd.convExpr.nodeType;
	if (source == null || isMaybeType(source) || isMaybeType(hd.convType)) return;
	const union = peelTransparentInstance(source);
	if (!isDiscriminatedUnion(union) || union.typeExtra == null || union.typeExtra.kind != TypeKind.Enum) return;
	const disc = getDiscriminantName(union);
	const members = union.typeExtra;
	let plan = "";
	for (let vi = 0; vi < union.typeChildren.length && vi + 1 < union.typeNames.length; vi += 1) {
		const stored = union.typeNames[vi + 1];
		const dot = stored.lastIndexOf(".");
		const bare = dot >= 0 ? stored.slice(dot + 1, stored.length) : stored;
		let ordinal = -1;
		for (let i = 0; i < members.typeNames.length; i += 1) {
			if (members.typeNames[i] == bare) ordinal = i < members.typeChildren.length ? members.typeChildren[i].typeValue : i;
		}
		if (ordinal < 0) return;
		const label = disc + " = " + bare;
		plan += (vi == projection.variantSlot - 1 ? "+" : "-") + "d" + disc + "=" + ordinal.toString() + ";" + label.length.toString() + ":" + label;
	}
	const shown = union.sym != null && union.sym.name != "" ? union.sym.name : typeDisplayName(union);
	const head = "field '" + field + "' is not accessible for type '" + shown + "' using '";
	emitInst(s, raiserABC(RaiserOpcode.UnionConv, reg, addConst(s, raiserConstString(plan)), addConst(s, raiserConstString(head))));
}

function emitLitConv(s: RaiserCompState, node: Node, reg: int32): void {
	const t = node.nodeType;
	if (t == null) return;
	const payload = isMaybeType(t) && t.typeReturn != null ? t.typeReturn : t;
	const literals: Type[] | null = payload.kind != TypeKind.String && isStringLike(payload)
		? (payload.kind == TypeKind.StringLiteral ? [payload] : payload.typeChildren)
		: numberLiteralSet(payload);
	if (literals == null) return;
	let list = "";
	for (const lit of literals) list += `${lit.typeName.length}:${lit.typeName}`;
	const name = payload.sym != null && payload.sym.name != "" ? payload.sym.name : typeDisplayName(payload);
	emitInst(s, raiserABC(RaiserOpcode.LitConv, reg, addConst(s, raiserConstString(list)), addConst(s, raiserConstString(name))));
}

function compileInstanceOf(s: RaiserCompState, node: Node, d: BinaryExprData): int32 {
	const named = d.right.resolvedSym;
	const target = named != null && named.symbolKind == SymbolKind.Class ? named.symbolType : d.right.nodeType;
	const key = named != null && named.symbolKind == SymbolKind.Class ? raiserClassKey(named) : classTargetKey(d.right.nodeType);
	if (key == "") {
		const msg = "internal: the right side of instanceof did not resolve to a class";
		queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
		return emitTrapValue(s, msg, node.nodeType);
	}
	const held = compileExpr(s, d.left);
	const dest = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.InstanceOf, dest, held, classTargetOperand(s, target, key)));
	return dest;
}

function condInstanceOf(s: RaiserCompState, d: BinaryExprData, whenTrue: boolean): int32[] | null {
	const named = d.right.resolvedSym;
	const isClass = named != null && named.symbolKind == SymbolKind.Class;
	const key = isClass ? raiserClassKey(named) : classTargetKey(d.right.nodeType);
	if (key == "") return null;
	const held = compileExpr(s, d.left);
	const operand = classTargetOperand(s, isClass ? named.symbolType : d.right.nodeType, key);
	if (classOfReg(s, held) != RaiserRegClass.Ref) {
		const dest = allocBool(s);
		emitInst(s, raiserABC(RaiserOpcode.InstanceOf, dest, held, operand));
		return jumpIfValue(s, dest, whenTrue);
	}
	emitInst(s, raiserABC(RaiserOpcode.BrNotInstance, held, operand, branchField(whenTrue ? 1 : 0)));
	return whenTrue ? [emitJumpPlaceholder(s)] : [codeLen(s) - 1];
}

// Operands are compiled; the returned instruction skips the next one when the
// comparison holds. A value wraps it as `true; skip; false`, a condition as
// `skip; Jump`. Null and pointer equality are value ops, handled before it.
function compileCompareTest(s: RaiserCompState, node: Node): RaiserInstruction | null {
	const d = node.data as BinaryExprData;
	const op = d.operator;
	if (!isComparisonOp(op)) return null;
	const lReg = compileExpr(s, d.left);
	const valueOpcode = op == "==" || op == "===" ? RaiserOpcode.EqVal : RaiserOpcode.NeVal;
	if (isEqualityOp(op) && (holdsUnion(d.left) || holdsUnion(d.right))) {
		const heldReg = compileExpr(s, d.right);
		return raiserABC(valueOpcode, lReg, heldReg, 1);
	}
	const integerCompare = !inRefFile(classOfReg(s, lReg)) && !exprIsString(s, d.left) && !exprIsString(s, d.right) && !isFloatExpr(d.left) && !isFloatExpr(d.right)
		&& !((isUint64Type(d.left.nodeType) || isUint64Type(d.right.nodeType)) && !isEqualityOp(op));
	if (integerCompare && immLiteral(d.right)) {
		return raiserABC(comparisonOpcodeImm(op), lReg, immField(immLiteralValue(d.right)), 1);
	}
	const rReg = compileExpr(s, d.right);
	if (exprIsString(s, d.left) || exprIsString(s, d.right)) {
		if (op == "==" || op == "===") return raiserABC(RaiserOpcode.EqStr, lReg, rReg, 1);
		if (op == "!=" || op == "!==") return raiserABC(RaiserOpcode.NeStr, lReg, rReg, 1);
		// `>` and `>=` swap their operands onto `<` and `<=`, so two opcodes cover four operators
		const swapped = op == ">" || op == ">=";
		const strict = op == "<" || op == ">";
		return raiserABC(strict ? RaiserOpcode.LtStr : RaiserOpcode.LeStr, swapped ? rReg : lReg, swapped ? lReg : rReg, 1);
	}
	if (isEqualityOp(op) && classOfReg(s, lReg) == RaiserRegClass.Ref && classOfReg(s, rReg) == RaiserRegClass.Ref && holdsClassInstance(d.left) && holdsClassInstance(d.right)) {
		return raiserABC(comparisonOpcode(op), lReg, rReg, 1);
	}
	if (isEqualityOp(op) && (inRefFile(classOfReg(s, lReg)) || inRefFile(classOfReg(s, rReg)))) return raiserABC(valueOpcode, lReg, rReg, 1);
	if (isFloatExpr(d.left) || isFloatExpr(d.right)) return raiserABC(comparisonOpcodeF64(op), floatOperand(s, lReg), floatOperand(s, rReg), 1);
	if ((isUint64Type(d.left.nodeType) || isUint64Type(d.right.nodeType)) && op != "==" && op != "===" && op != "!=" && op != "!==") {
		const swapped = op == ">" || op == ">=";
		const strict = op == "<" || op == ">";
		return raiserABC(strict ? RaiserOpcode.BltU64 : RaiserOpcode.BleU64, swapped ? rReg : lReg, swapped ? lReg : rReg, 1);
	}
	return raiserABC(comparisonOpcode(op), lReg, rReg, 1);
}

// --- Conditions ---
// `condJumps` compiles a condition for control flow. It falls through when the
// condition's truth differs from `whenTrue` and returns the jumps taken when it
// matches; the caller patches them. A comparison is one compare-and-skip plus
// the jump, `!` flips the sense, `&&` and `||` chain jumps and materialise no bool.

// After a skip opcode that fires on true: the jump taken when the test is false, or, for
// `whenTrue`, a jump the skip hops over so that false routes past the taken one.
function jumpAfterSkip(s: RaiserCompState, whenTrue: boolean): int32[] {
	if (!whenTrue) return [emitJumpPlaceholder(s)];
	const over = emitJumpPlaceholder(s);
	const taken = emitJumpPlaceholder(s);
	patchJumpTo(s, over, codeLen(s));
	return [taken];
}

// An integer compare-and-skip as one branch taken when the comparison equals `whenTrue`; any other opcode comes back unchanged.
function branchOpcode(test: RaiserOpcode, whenTrue: boolean): RaiserOpcode {
	return match (test) {
		RaiserOpcode.BeqI64 => whenTrue ? RaiserOpcode.BrEqI64 : RaiserOpcode.BrNeI64,
		RaiserOpcode.BneI64 => whenTrue ? RaiserOpcode.BrNeI64 : RaiserOpcode.BrEqI64,
		RaiserOpcode.BltI64 => whenTrue ? RaiserOpcode.BrLtI64 : RaiserOpcode.BrGeI64,
		RaiserOpcode.BleI64 => whenTrue ? RaiserOpcode.BrLeI64 : RaiserOpcode.BrGtI64,
		RaiserOpcode.BgtI64 => whenTrue ? RaiserOpcode.BrGtI64 : RaiserOpcode.BrLeI64,
		RaiserOpcode.BgeI64 => whenTrue ? RaiserOpcode.BrGeI64 : RaiserOpcode.BrLtI64,
		RaiserOpcode.BeqI64Imm => whenTrue ? RaiserOpcode.BrEqI64Imm : RaiserOpcode.BrNeI64Imm,
		RaiserOpcode.BneI64Imm => whenTrue ? RaiserOpcode.BrNeI64Imm : RaiserOpcode.BrEqI64Imm,
		RaiserOpcode.BltI64Imm => whenTrue ? RaiserOpcode.BrLtI64Imm : RaiserOpcode.BrGeI64Imm,
		RaiserOpcode.BleI64Imm => whenTrue ? RaiserOpcode.BrLeI64Imm : RaiserOpcode.BrGtI64Imm,
		RaiserOpcode.BgtI64Imm => whenTrue ? RaiserOpcode.BrGtI64Imm : RaiserOpcode.BrLeI64Imm,
		RaiserOpcode.BgeI64Imm => whenTrue ? RaiserOpcode.BrGeI64Imm : RaiserOpcode.BrLtI64Imm,
		_ => test,
	};
}

function jumpIfValue(s: RaiserCompState, reg: int32, whenTrue: boolean): int32[] {
	const cls = classOfReg(s, reg);
	if (cls == RaiserRegClass.Bool || cls == RaiserRegClass.Word) {
		emitInst(s, raiserABC(whenTrue ? RaiserOpcode.BrNeI64Imm : RaiserOpcode.BrEqI64Imm, reg, immField(0), branchField(0)));
		return [codeLen(s) - 1];
	}
	emitInst(s, raiserABC(RaiserOpcode.BTruthy, reg, 0, 1));
	return jumpAfterSkip(s, whenTrue);
}

export function condJumps(s: RaiserCompState, node: Node, whenTrue: boolean): int32[] {
	if (node.kind == NodeKind.BooleanLiteral) return (node.data as BooleanLiteralData).boolValue == whenTrue ? [emitJumpPlaceholder(s)] : [];
	if (node.kind == NodeKind.UnaryExpr && (node.data as UnaryExprData).unaryOp == "!") {
		return condJumps(s, (node.data as UnaryExprData).operand, !whenTrue);
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		if (isLogicalOp(d.operator)) {
			// the operand that decides the whole condition by itself jumps for `decisive`
			const decisive = d.operator == "||";
			if (whenTrue == decisive) {
				const taken = condJumps(s, d.left, whenTrue);
				for (const j of condJumps(s, d.right, whenTrue)) taken.push(j);
				return taken;
			}
			const past = condJumps(s, d.left, !whenTrue);
			const taken = condJumps(s, d.right, whenTrue);
			patchJumpsTo(s, past, codeLen(s));
			return taken;
		}
		if (d.operator == "instanceof") {
			const refusedTest = refusePointerOp(s, node);
			if (refusedTest >= 0) return jumpIfValue(s, refusedTest, whenTrue);
			const fused = condInstanceOf(s, d, whenTrue);
			if (fused != null) return fused;
		}
		if (isComparisonOp(d.operator)) {
			const refused = refusePointerOp(s, node);
			if (refused >= 0) return jumpIfValue(s, refused, whenTrue);
			const isEqOp = d.operator == "===" || d.operator == "==" || d.operator == "!==" || d.operator == "!=";
			const negated = d.operator == "!==" || d.operator == "!=";
			if (isEqOp && (d.left.kind == NodeKind.NullLiteral || d.right.kind == NodeKind.NullLiteral)) {
				const otherSide: Node = d.left.kind == NodeKind.NullLiteral ? d.right : d.left;
				if (otherSide.nodeType != null && isMaybeType(peelTransparentInstance(otherSide.nodeType)) && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, otherSide.nodeType) != null) {
					const carrier = compilePackedExpr(s, otherSide, otherSide.nodeType);
					return jumpIfValue(s, emitPackedLoad(s, s.layouts, packedField(s, s.layouts, carrier, "present")), negated ? whenTrue : !whenTrue);
				}
				if (neverNullPacked(s, otherSide)) return jumpIfValue(s, compareNeverNull(s, otherSide, negated), whenTrue);
				const valReg = compileExpr(s, otherSide);
				const jumpWhenNil = negated ? !whenTrue : whenTrue;
				if (classOfReg(s, valReg) == RaiserRegClass.Ref) {
					emitInst(s, raiserABC(jumpWhenNil ? RaiserOpcode.BrNilR : RaiserOpcode.BrLiveR, valReg, 0, branchField(0)));
					return [codeLen(s) - 1];
				}
				const isNil = allocBool(s);
				emitInst(s, raiserABC(RaiserOpcode.IsKind, isNil, valReg, RaiserValueKind.Nil as number));
				return jumpIfValue(s, isNil, jumpWhenNil);
			}
			if (isEqOp && (isPointerTyped(d.left) || isPointerTyped(d.right)) && addressedPtrTo(s, d.left.nodeType) == null && addressedPtrTo(s, d.right.nodeType) == null) {
				const lReg = compileExpr(s, d.left);
				const rReg = compileExpr(s, d.right);
				const same = allocBool(s);
				emitInst(s, raiserABC(RaiserOpcode.SameLoc, same, lReg, rReg));
				return jumpIfValue(s, same, negated ? !whenTrue : whenTrue);
			}
			const test = compileCompareTest(s, node);
			if (test == null) throw new Error("internal: a comparison operator without a compare-and-skip opcode");
			const branch = branchOpcode(test.op, whenTrue);
			if (branch != test.op) {
				emitInst(s, raiserABC(branch, test.a, test.b, branchField(0)));
				return [codeLen(s) - 1];
			}
			emitInst(s, test);
			return jumpAfterSkip(s, whenTrue);
		}
	}
	if (node.nodeType != null && isMaybeType(peelTransparentInstance(node.nodeType)) && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, node.nodeType) != null) {
		const carrier = compilePackedExpr(s, node, node.nodeType);
		const present = emitPackedLoad(s, s.layouts, packedField(s, s.layouts, carrier, "present"));
		const payload = packedField(s, s.layouts, carrier, "value");
		if (vmLayoutOf(s.layouts, payload.valueType).kind == MemKind.Block) return jumpIfValue(s, present, whenTrue);
		const truthy = allocBool(s);
		emitLoadConst(s, truthy, raiserBool(false));
		const absent = emitBranchIfFalsy(s, present);
		const falsy = emitBranchIfFalsy(s, emitPackedLoad(s, s.layouts, payload));
		emitLoadConst(s, truthy, raiserBool(true));
		patchJumpTo(s, absent, codeLen(s));
		patchJumpTo(s, falsy, codeLen(s));
		return jumpIfValue(s, truthy, whenTrue);
	}
	return jumpIfValue(s, compileExpr(s, node), whenTrue);
}

function writesLocals(node: Node): boolean {
	if (node.kind == NodeKind.UpdateExpr || node.kind == NodeKind.OutExpr || node.kind == NodeKind.HiddenAddr || node.kind == NodeKind.BlockStmt) return true;
	if (node.kind == NodeKind.BinaryExpr) {
		const op = (node.data as BinaryExprData).operator;
		if (isAssignOp(op)) return true;
	}
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found) found = writesLocals(child);
	});
	return found;
}

function keepAcross(s: RaiserCompState, reg: int32, writes: boolean): int32 {
	if (!writes) return reg;
	const copy = allocReg(s, classOfReg(s, reg));
	emitInst(s, raiserABC(RaiserOpcode.Move, copy, reg, 0));
	return copy;
}

function compileBinaryExpr(s: RaiserCompState, node: Node): int32 {
	const refusedOp = refusePointerOp(s, node);
	if (refusedOp >= 0) return refusedOp;
	const d = node.data as BinaryExprData;
	const op = d.operator;
	if (op == "instanceof") return compileInstanceOf(s, node, d);
	if (op == ",") {
		compileExpr(s, d.left);
		return compileExpr(s, d.right);
	}

	// Assignment: x = expr  or  arr[i] = expr
	if (op == "=") {
		const forEffect = s.effectAssign == node;
		s.effectAssign = null;
		const refusedTarget = refusePointerOp(s, d.left);
		if (refusedTarget >= 0) return refusedTarget;
		const frameDest = storedFramePlace(s, d.left);
		if (frameDest != null) {
			movePackedExpr(s, frameDest, d.right);
			return vmLayoutOf(s.layouts, frameDest.valueType).kind == MemKind.Block ? emitPackedToLegacy(s, s.layouts, frameDest).reg : emitPackedLoad(s, s.layouts, frameDest);
		}
		const stored = cellMaybeStore(s, d.left, d.right);
		if (stored != null) return emitPackedToLegacy(s, s.layouts, stored).reg;
		if (isCountedInline(s, d.left)) {
			if (!forEffect) throw new Error(`internal: the value of an assignment to the struct field '${(d.left.data as MemberExprData).property}' held in its owner's cell with string parts is read, which the Raiser keeps no cell for`);
			storeInlineCounted(s, d.left, d.right, COUNTED_RAW);
			return nilRegister(s, RaiserRegClass.Ref);
		}
		const inlined = storeInlineField(s, d.left, d.right);
		if (inlined != null) return emitPackedToLegacy(s, s.layouts, inlined).reg;
		const assigned = compileValueAssign(s, d.left, d.right);
		if (assigned >= 0) return assigned;
		const through = derefTarget(s, d.left);
		if (through != null) {
			const srcReg = compileExpr(s, d.right);
			emitInst(s, raiserABC(RaiserOpcode.StoreDeref, compileExpr(s, through), 0, srcReg));
			return srcReg;
		}
		if (isRefParamTarget(d.left)) {
			const msg = "internal: a ref parameter reached the Raiser assignment without its deref";
			queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
			return emitTrapNil(s, msg);
		}
		if (d.left.kind == NodeKind.ArrayAccess) {
			const ad = d.left.data as ArrayAccessData;
			const writes = writesLocals(d.right);
			const arrReg = keepAcross(s, compileExpr(s, ad.array), writes);
			const idxReg = keepAcross(s, compileIndex(s, ad.index), writes);
			if (blockElementAccess(s, d.left) != null && countedStructOf(s, d.left.nodeType) != null) {
				const parts = countedPartsOf(s, d.left.nodeType!);
				const source = compileCountedSource(s, d.right, d.left.nodeType!, parts, false);
				const at = allocWord(s);
				emitInst(s, raiserABC(RaiserOpcode.AddrElem, at, arrReg, idxReg));
				storeCountedParts(s, at, null, parts, source, COUNTED_COPY);
				return forEffect ? arrReg : addressCountedToCell(s, at, d.left.nodeType!, false);
			}
			if (blockElementAccess(s, d.left) != null) {
				const source = compilePackedExpr(s, d.right, d.left.nodeType!);
				const at = allocWord(s);
				emitInst(s, raiserABC(RaiserOpcode.AddrElem, at, arrReg, idxReg));
				emitPackedToAddress(s, s.layouts, at, source);
				return forEffect ? arrReg : emitPackedToLegacy(s, s.layouts, source).reg;
			}
			const srcReg = compileExpr(s, d.right);
			emitInst(s, raiserABC(RaiserOpcode.StoreIndex, arrReg, idxReg, srcReg));
			return srcReg;
		}
		if (d.left.kind == NodeKind.MemberExpr) {
			const md = d.left.data as MemberExprData;
			const part = inlinePartOf(s, d.left);
			const root = part == null ? blockRootOf(s, d.left) : null;
			if (root != null) {
				const prepared = prepareBlockRoot(s, root, writesLocals(d.right));
				const srcReg = compileExpr(s, d.right);
				s.prepared = prepared;
				const objReg = memberOwner(s, d.left, null);
				s.prepared = null;
				emitInst(s, memberInst(s, d.left, null, false, objReg, addConst(s, raiserConstString(md.property)), srcReg));
				return srcReg;
			}
			const objReg = keepAcross(s, memberOwner(s, d.left, part), writesLocals(d.right));
			const nameIdx = addConst(s, raiserConstString(md.property));
			const srcReg = forEffect && d.right.kind == NodeKind.NullLiteral ? nilRegister(s, RaiserRegClass.Ref) : compileExpr(s, d.right);
			emitInst(s, memberInst(s, d.left, part, false, objReg, nameIdx, srcReg));
			return srcReg;
		}
		const startPc = codeLen(s);
		const firstTemp = s.nextReg;
		const srcReg = compileExpr(s, d.right);
		if (d.left.kind == NodeKind.Identifier) {
			const global = resolveGlobal(s, d.left.resolvedSym);
			if (global >= 0) {
				emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, srcReg, global, 0));
				return srcReg;
			}
			const targetReg = resolveLocal(s, d.left.resolvedSym);
			if (targetReg >= 0) {
				landResult(s, targetReg, startPc, firstTemp, srcReg);
				return targetReg;
			}
			refuseUnboundIdentifier(s, d.left);
		}
		return srcReg;
	}

	// Compound assignment: x += expr → x = x + expr
	if (isCompoundAssignOp(op)) {
		return compileCompoundAssign(s, node);
	}

	// Logical operators: short-circuit evaluation
	if (isLogicalOp(op)) {
		return compileLogicalExpr(s, node);
	}

	// String concat: "+" where either operand is a string
	if (op == "+" && (exprIsString(s, d.left) || exprIsString(s, d.right))) {
		const lReg = compileStringPart(s, d.left);
		const rReg = compileStringPart(s, d.right);
		const dest = allocRef(s);
		const typed = hasStringType(d.left) && hasStringType(d.right)
			&& classOfReg(s, lReg) == RaiserRegClass.Ref && classOfReg(s, rReg) == RaiserRegClass.Ref;
		emitInst(s, raiserABC(typed ? RaiserOpcode.ConcatStrR : RaiserOpcode.ConcatStr, dest, lReg, rReg));
		releaseStringPart(s, d.left, lReg);
		releaseStringPart(s, d.right, rReg);
		return dest;
	}

	const isEqOp = op == "===" || op == "==" || op == "!==" || op == "!=";
	const hasNullLit = d.left.kind == NodeKind.NullLiteral || d.right.kind == NodeKind.NullLiteral;
	if (isEqOp && hasNullLit) {
		const otherSide: Node = d.left.kind == NodeKind.NullLiteral ? d.right : d.left;
		if (otherSide.nodeType != null && isMaybeType(peelTransparentInstance(otherSide.nodeType)) && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, otherSide.nodeType) != null) {
			const carrier = compilePackedExpr(s, otherSide, otherSide.nodeType);
			const present = emitPackedLoad(s, s.layouts, packedField(s, s.layouts, carrier, "present"));
			if (op == "!==" || op == "!=") return present;
			const absent = allocBool(s);
			emitLogicalNot(s, absent, present);
			return absent;
		}
		if (neverNullPacked(s, otherSide)) return compareNeverNull(s, otherSide, op == "!==" || op == "!=");
		const valReg = compileExpr(s, otherSide);
		const dest = allocBool(s);
		emitInst(s, raiserABC(RaiserOpcode.IsKind, dest, valReg, RaiserValueKind.Nil as number));
		if (op == "===" || op == "==") return dest;
		const negated = allocBool(s);
		emitLogicalNot(s, negated, dest);
		return negated;
	}

	if (isEqOp && (isPointerTyped(d.left) || isPointerTyped(d.right)) && addressedPtrTo(s, d.left.nodeType) == null && addressedPtrTo(s, d.right.nodeType) == null) {
		const lReg = compileExpr(s, d.left);
		const rReg = compileExpr(s, d.right);
		const dest = allocBool(s);
		emitInst(s, raiserABC(RaiserOpcode.SameLoc, dest, lReg, rReg));
		if (op == "===" || op == "==") return dest;
		const negated = allocBool(s);
		emitLogicalNot(s, negated, dest);
		return negated;
	}

	const test = compileCompareTest(s, node);
	if (test != null) {
		const dest = allocBool(s);
		emitLoadConst(s, dest, raiserBool(true));
		emitInst(s, test);
		emitLoadConst(s, dest, raiserBool(false));
		return dest;
	}

	if ((op == "+" || op == "-") && immLiteral(d.right) && !isFloatExpr(node) && !isUnsignedBand(node.nodeType)) {
		const lhs = compileExpr(s, d.left);
		const result = allocWord(s);
		emitInst(s, raiserABC(op == "+" ? RaiserOpcode.AddI64Imm : RaiserOpcode.SubI64Imm, result, lhs, immField(immLiteralValue(d.right))));
		if (!node.flags.has(NodeFlag.NoOverflowCheck)) emitAtWidth(s, result, node.nodeType);
		return result;
	}

	const bitwise = isBitwiseOp(op);
	const lReg = bitwise ? compileBitwiseOperand(s, d.left) : compileExpr(s, d.left);
	const rReg = bitwise ? compileBitwiseOperand(s, d.right) : compileExpr(s, d.right);
	const useFloat = isArithmeticOp(op)
		? isFloatExpr(node)
		: (isFloatExpr(d.left) || isFloatExpr(d.right));
	const intPow = !bitwise && op == "**" && intPowBridge(node.nodeType) != "";
	if (intPow) return emitIntPow(s, lReg, rReg, node.nodeType);
	const hostCall = !bitwise && (op == "**" || (op == "%" && useFloat));
	const dest = hostCall ? allocFloatPairCall(s) : useFloat && isArithmeticOp(op) ? allocFloat(s) : allocWord(s);

	// Bitwise operators
	if (bitwise) {
		emitBitwise(s, op, dest, lReg, rReg, node.nodeType);
		return dest;
	}

	if (hostCall) {
		const a1 = dest + 1;
		const a2 = dest + 2;
		emitInst(s, raiserABC(RaiserOpcode.Move, a1, floatOperand(s, lReg), 0));
		emitInst(s, raiserABC(RaiserOpcode.Move, a2, floatOperand(s, rReg), 0));
		const nameIdx = addConst(s, raiserConstString(op == "**" ? "pow" : "fmod"));
		emitInst(s, raiserABC(RaiserOpcode.CallHost, dest, nameIdx, 2));
		const resultCls = convClassOf(node.nodeType);
		if (resultCls >= 0 && resultCls != (RaiserConvClass.F64 as int32)) return emitConvTo(s, dest, resultCls, RaiserConvClass.F64 as int32);
		return dest;
	}

	// Arithmetic
	if (isArithmeticOp(op)) {
		if (useFloat) {
			emitInst(s, raiserABC(arithmeticOpcodeF64(op), dest, floatOperand(s, lReg), floatOperand(s, rReg)));
		} else {
			emitInst(s, raiserABC(unsignedOpcode(arithmeticOpcode(op), node.nodeType), dest, lReg, rReg));
		}
		if (!node.flags.has(NodeFlag.NoOverflowCheck)) emitAtWidth(s, dest, node.nodeType);
		return dest;
	}

	const msg = `cannot evaluate operator '${op}' at comptime`;
	queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
	return emitTrapValue(s, msg, node.nodeType);
}

// --- Unary ---

function emitLogicalNot(s: RaiserCompState, dest: int32, srcReg: int32): void {
	emitLoadConst(s, dest, raiserBool(false));
	emitInst(s, raiserABC(RaiserOpcode.BTruthy, srcReg, 0, 1));
	emitLoadConst(s, dest, raiserBool(true));
}

function typeofVariants(t: Type | null): Unowned<Type>[] {
	if (t == null) return [];
	if (isMaybeType(t) && t.typeReturn != null) {
		const variants = typeofVariants(t.typeReturn);
		variants.push(nullType());
		return variants;
	}
	if (isTagCarriedUnion(t)) return t.typeChildren.slice(0);
	return [t];
}

function typeofValueKinds(variant: Type, tag: string): int32[] {
	if (variant.kind == TypeKind.Null) return [RaiserValueKind.Nil as int32];
	return match (tag) {
		"number" => [RaiserValueKind.Int as int32, RaiserValueKind.Float as int32],
		"string" => [RaiserValueKind.String as int32],
		"bigint" => [RaiserValueKind.BigInt as int32],
		"boolean" => [RaiserValueKind.Bool as int32],
		"function" => [RAISER_KIND_CLOSURE],
		"object" => [RAISER_KIND_PLAIN_OBJECT, RaiserValueKind.Array as int32, RaiserValueKind.Future as int32],
		_ => [],
	};
}

function compileTypeof(s: RaiserCompState, operand: Node): int32 {
	const valReg = compileExpr(s, operand);
	const opType = operand.nodeType != null ? peelTransparentInstance(operand.nodeType) : null;
	const variants = typeofVariants(opType);
	const kinds: int32[] = [];
	const tags: string[] = [];
	for (const variant of variants) {
		const tag = typeofTagOf(variant);
		const variantKinds = typeofValueKinds(variant, tag);
		if (variantKinds.length == 0 && variants.length > 1) {
			const msg = `cannot evaluate typeof over a union with a '${tag}' variant at comptime: no Raiser value kind carries it`;
			queueRaiserCompileError(s.funcMap, msg, operand.location.line, operand.location.column);
			return emitTrapNil(s, msg);
		}
		for (const kind of variantKinds) {
			const at = kinds.indexOf(kind);
			if (at < 0) {
				kinds.push(kind);
				tags.push(tag);
			} else if (tags[at] != tag) {
				const msg = `cannot evaluate typeof at comptime: '${tags[at]}' and '${tag}' variants share Raiser value kind ${kind}`;
				queueRaiserCompileError(s.funcMap, msg, operand.location.line, operand.location.column);
				return emitTrapNil(s, msg);
			}
		}
	}
	const dest = allocRef(s);
	const fallback = tags.length > 0 ? tags[tags.length - 1] : typeofTagOf(opType);
	emitLoadConst(s, dest, raiserConstString(fallback));
	const zeroReg = allocWord(s);
	const isKind = allocBool(s);
	emitLoadConst(s, zeroReg, raiserInt(0));
	for (let i = 0; i < kinds.length; i += 1) {
		if (tags[i] == fallback) continue;
		emitInst(s, raiserABC(RaiserOpcode.IsKind, isKind, valReg, kinds[i]));
		emitInst(s, raiserABC(RaiserOpcode.BeqI64, isKind, zeroReg, 1));
		emitLoadConst(s, dest, raiserConstString(tags[i]));
	}
	return dest;
}

function compileUnaryExpr(s: RaiserCompState, node: Node): int32 {
	const d = node.data as UnaryExprData;
	if (d.unaryOp == "typeof") return compileTypeof(s, d.operand);
	if (isBoolLogical(s, node)) {
		const result = allocBool(s);
		emitBoolByJumps(s, node, result);
		return result;
	}
	const srcReg = d.unaryOp == "~" ? compileBitwiseOperand(s, d.operand) : compileExpr(s, d.operand);
	const dest = allocFor(s, node.nodeType);

	if (d.unaryOp == "-") {
		if (isFloatExpr(node)) {
			emitInst(s, raiserABC(RaiserOpcode.NegF64, dest, srcReg, 0));
		} else {
			emitInst(s, raiserABC(RaiserOpcode.NegI64, dest, srcReg, 0));
			emitAtWidth(s, dest, node.nodeType);
		}
	} else if (d.unaryOp == "~") {
		emitInst(s, raiserABC(RaiserOpcode.BitNot, dest, srcReg, 0));
		const bits = intBandBits(node.nodeType);
		if (bits > 0 && isUnsignedBand(node.nodeType)) emitInst(s, raiserABC(RaiserOpcode.NarrowU, dest, bits, 0));
	} else if (d.unaryOp == "!") {
		emitLogicalNot(s, dest, srcReg);
	} else {
		emitInst(s, raiserABC(RaiserOpcode.Move, dest, srcReg, 0));
	}
	return dest;
}

// --- Logical (short-circuit) ---

function isBoolLogical(s: RaiserCompState, node: Node): boolean {
	if (node.kind == NodeKind.UnaryExpr && (node.data as UnaryExprData).unaryOp == "!") {
		const operand = (node.data as UnaryExprData).operand;
		return operand.kind == NodeKind.BinaryExpr && (isBoolLogical(s, operand) || isComparisonOp((operand.data as BinaryExprData).operator));
	}
	if (node.kind != NodeKind.BinaryExpr) return false;
	const d = node.data as BinaryExprData;
	return isLogicalOp(d.operator) && regClassOf(s, d.left.nodeType) == RaiserRegClass.Bool && regClassOf(s, d.right.nodeType) == RaiserRegClass.Bool;
}

// The operands are read before `dest` is written, so `dest` may be a local the operands read.
function emitBoolByJumps(s: RaiserCompState, node: Node, dest: int32): void {
	const taken = condJumps(s, node, true);
	emitLoadConst(s, dest, raiserBool(false));
	const past = emitJumpPlaceholder(s);
	patchJumpsTo(s, taken, codeLen(s));
	emitLoadConst(s, dest, raiserBool(true));
	patchJumpTo(s, past, codeLen(s));
}

function compileLogicalExpr(s: RaiserCompState, node: Node): int32 {
	const d = node.data as BinaryExprData;
	if (isBoolLogical(s, node)) {
		const result = allocBool(s);
		emitBoolByJumps(s, node, result);
		return result;
	}
	const dest = allocReg(s, joinClass(regClassOf(s, d.left.nodeType), regClassOf(s, d.right.nodeType)));

	// Compile left operand
	compileExprInto(s, d.left, dest);

	const cls = classOfReg(s, dest);
	if (cls == RaiserRegClass.Bool || cls == RaiserRegClass.Word) {
		const past = jumpIfValue(s, dest, d.operator == "||");
		compileExprInto(s, d.right, dest);
		patchJumpsTo(s, past, codeLen(s));
		return dest;
	}

	if (d.operator == "&&") {
		// a && b: if a is falsy, skip b (result = a)
		const jumpPastB = emitBranchIfFalsy(s, dest);
		compileExprInto(s, d.right, dest);
		patchJumpTo(s, jumpPastB, codeLen(s));
	} else {
		// a || b: if a is falsy, evaluate b. If truthy, skip b.
		const jumpToB = emitBranchIfFalsy(s, dest);
		const jumpPastB = emitJumpPlaceholder(s);
		patchJumpTo(s, jumpToB, codeLen(s));
		compileExprInto(s, d.right, dest);
		patchJumpTo(s, jumpPastB, codeLen(s));
	}

	return dest;
}

// --- Compound assignment ---

function compileCompoundOperand(s: RaiserCompState, op: string, right: Node): int32 {
	return isBitwiseOp(op.slice(0, op.length - 1)) ? compileBitwiseOperand(s, right) : compileExpr(s, right);
}

function compoundImmStep(s: RaiserCompState, op: string, d: BinaryExprData): boolean {
	return (op == "+=" || op == "-=") && immLiteral(d.right) && !isFloatExpr(d.left) && !isUnsignedBand(d.left.nodeType) && !exprIsString(s, d.left);
}

function emitCompoundImm(s: RaiserCompState, node: Node, op: string, reg: int32, d: BinaryExprData): void {
	emitInst(s, raiserABC(op == "+=" ? RaiserOpcode.AddI64Imm : RaiserOpcode.SubI64Imm, reg, reg, immField(immLiteralValue(d.right))));
	if (!node.flags.has(NodeFlag.NoOverflowCheck)) emitAtWidth(s, reg, d.left.nodeType);
}

function compileCompoundAssign(s: RaiserCompState, node: Node): int32 {
	const d = node.data as BinaryExprData;
	const op = d.operator;
	const frame = storedFramePlace(s, d.left);
	if (frame != null) {
		const old = emitPackedLoad(s, s.layouts, frame);
		const rhs = compileCompoundOperand(s, op, d.right);
		emitCompoundArith(s, op, old, old, rhs, d.left);
		emitPackedStore(s, s.layouts, frame, old);
		return old;
	}


	const refusedTarget = refusePointerOp(s, d.left);
	if (refusedTarget >= 0) return refusedTarget;
	const through = derefTarget(s, d.left);
	if (through != null) {
		const ptrReg = compileExpr(s, through);
		const tmpReg = allocFor(s, d.left.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadDeref, tmpReg, ptrReg, 0));
		const strConcat = op == "+=" && (exprIsString(s, d.left) || exprIsString(s, d.right));
		const rhsReg = strConcat ? compileStringPart(s, d.right) : compileExpr(s, d.right);
		if (strConcat) {
			emitInst(s, raiserABC(RaiserOpcode.ConcatStr, tmpReg, tmpReg, rhsReg));
			releaseStringPart(s, d.right, rhsReg);
		} else {
			emitCompoundArith(s, op, tmpReg, tmpReg, rhsReg, d.left);
		}
		emitInst(s, raiserABC(RaiserOpcode.StoreDeref, ptrReg, 0, tmpReg));
		return tmpReg;
	}

	if (d.left.kind == NodeKind.Identifier) {
		const global = resolveGlobal(s, d.left.resolvedSym);
		const targetReg = global >= 0 ? compileExpr(s, d.left) : resolveLocal(s, d.left.resolvedSym);
		if (targetReg >= 0 && compoundImmStep(s, op, d)) {
			emitCompoundImm(s, node, op, targetReg, d);
			if (global >= 0) emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, targetReg, global, 0));
			return targetReg;
		}
		if (targetReg >= 0) {
			const strConcat = op == "+=" && (exprIsString(s, d.left) || exprIsString(s, d.right));
			const rhsReg = strConcat ? compileStringPart(s, d.right) : compileCompoundOperand(s, op, d.right);
			// String concat: += on string variable
			if (strConcat) {
				emitInst(s, raiserABC(RaiserOpcode.ConcatStr, targetReg, targetReg, rhsReg));
				releaseStringPart(s, d.right, rhsReg);
			} else {
				emitCompoundArith(s, op, targetReg, targetReg, rhsReg, d.left);
			}
			if (global >= 0) emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, targetReg, global, 0));
			return targetReg;
		}
	}

	// Compound assign on member: obj.field += val → LoadField + op + StoreField
	if (d.left.kind == NodeKind.MemberExpr) {
		const md = d.left.data as MemberExprData;
		const part = inlinePartOf(s, d.left);
		const root = part == null ? blockRootOf(s, d.left) : null;
		const prepared = root != null ? prepareBlockRoot(s, root, writesLocals(d.right)) : null;
		s.prepared = prepared;
		let objReg = memberOwner(s, d.left, part);
		const nameIdx = addConst(s, raiserConstString(md.property));
		const tmpReg = allocFor(s, d.left.nodeType);
		emitInst(s, memberInst(s, d.left, part, true, tmpReg, objReg, nameIdx));
		if (root != null && !compoundImmStep(s, op, d)) {
			const strConcat = op == "+=" && (exprIsString(s, d.left) || exprIsString(s, d.right));
			const rhsReg = strConcat ? compileStringPart(s, d.right) : compileCompoundOperand(s, op, d.right);
			if (strConcat) {
				emitInst(s, raiserABC(RaiserOpcode.ConcatStr, tmpReg, tmpReg, rhsReg));
				releaseStringPart(s, d.right, rhsReg);
			} else {
				emitCompoundArith(s, op, tmpReg, tmpReg, rhsReg, d.left);
			}
			s.prepared = prepared;
			objReg = memberOwner(s, d.left, part);
			s.prepared = null;
			emitInst(s, memberInst(s, d.left, part, false, objReg, nameIdx, tmpReg));
			return tmpReg;
		}
		s.prepared = null;
		if (compoundImmStep(s, op, d)) {
			emitCompoundImm(s, node, op, tmpReg, d);
			emitInst(s, memberInst(s, d.left, part, false, objReg, nameIdx, tmpReg));
			return tmpReg;
		}
		const strConcat = op == "+=" && (exprIsString(s, d.left) || exprIsString(s, d.right));
		const rhsReg = strConcat ? compileStringPart(s, d.right) : compileCompoundOperand(s, op, d.right);
		if (strConcat) {
			emitInst(s, raiserABC(RaiserOpcode.ConcatStr, tmpReg, tmpReg, rhsReg));
			releaseStringPart(s, d.right, rhsReg);
		} else {
			emitCompoundArith(s, op, tmpReg, tmpReg, rhsReg, d.left);
		}
		emitInst(s, memberInst(s, d.left, part, false, objReg, nameIdx, tmpReg));
		return tmpReg;
	}

	// Compound assign on array: arr[i] += val → LoadIndex + op + StoreIndex
	if (d.left.kind == NodeKind.ArrayAccess) {
		const ad = d.left.data as ArrayAccessData;
		const arrReg = compileExpr(s, ad.array);
		const idxReg = compileIndex(s, ad.index);
		const tmpReg = allocFor(s, d.left.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, tmpReg, arrReg, idxReg));
		const rhsReg = compileCompoundOperand(s, op, d.right);
		emitCompoundArith(s, op, tmpReg, tmpReg, rhsReg, d.left);
		emitInst(s, raiserABC(RaiserOpcode.StoreIndex, arrReg, idxReg, tmpReg));
		return tmpReg;
	}

	// Fallback: unsupported compound assign target
	const caMsg = "cannot compile compound assignment target: unsupported by the Raiser bytecode compiler";
	queueRaiserCompileError(s.funcMap, caMsg, node.location.line, node.location.column);
	return emitTrapNil(s, caMsg);
}

// --- Call ---

// Allocate `args.length` slots after `dest`, compile each arg, and emit Move
// instructions to land each result in its expected callee slot. Shared by
// CallHost (extern) and direct user-function-call paths since both follow
// the same calling convention (args sit at dest+1 .. dest+argCount).
function hostValues(args: Node[]): Node[] {
	const values: Node[] = [];
	for (const a of args) values.push(a.kind == NodeKind.HiddenAddr ? (a.data as HiddenDerefData).expr : a);
	return values;
}

// The register class of an argument slot: the callee's declared parameter says, and an address passed where no parameter is known says Word.
// An address taken of a struct of scalars, for a by-address position or a `Ptr` cast alike.
export function wordAddressNode(s: RaiserCompState, node: Node): boolean {
	return node.kind == NodeKind.HiddenAddr && addressedStructOf(s, (node.data as HiddenDerefData).expr.nodeType) != null;
}

// An address taken of a struct held as a cell names the struct's address only for a by-address parameter; a parameter that is a plain `Ref` takes the cell the place holds.
function cellArgument(s: RaiserCompState, arg: Node, declared: Type | null): Node {
	if (declared == null || declared.kind != TypeKind.Ref || !wordAddressNode(s, arg)) return arg;
	const place = (arg.data as HiddenDerefData).expr;
	return holdsAddress(s, place) || storedFramePlace(s, place) != null ? arg : place;
}

function argumentClass(s: RaiserCompState, declared: Type | null, arg: Node): RaiserRegClass {
	if (declared != null) return regClassOf(s, declared);
	return wordAddressNode(s, arg) ? RaiserRegClass.Word : regClassOf(s, arg.nodeType);
}

function callBlock(s: RaiserCompState, resultType: Type | null, args: Node[], params: readonly Unowned<Type>[] | null, fnType: Type | null = null): int32 {
	const classes: RaiserRegClass[] = [regClassOf(s, resultType)];
	for (let i = 0; i < args.length; i = i + 1) {
		const declared = params != null && i < params.length ? params[i] : null;
		classes.push(i == 0 && lentFirstLocation(s, fnType) ? lentFirstClass(s, fnType) : argumentClass(s, declared, args[i]));
	}
	return allocBlock(s, classes);
}

function calleeParamTypes(s: RaiserCompState, sym: Symbol | null): readonly Unowned<Type>[] | null {
	if (sym == null) return null;
	const declared = placedInstanceOf(placedInstances(s.funcMap.instantiation), sym).symbolType;
	return declared != null && declared.kind == TypeKind.Function ? declared.typeChildren : null;
}

function constructorParamTypes(s: RaiserCompState, classSym: Symbol, position: int32): Type[] | null {
	const decl = classDeclNodeOf(placedInstanceOf(placedInstances(s.funcMap.instantiation), classSym));
	if (decl == null || decl.kind != NodeKind.ClassDecl) return null;
	for (const member of (decl.data as ClassDeclData).classBody) {
		if (member.kind != NodeKind.ConstructorDecl || isCtorSignature(member) || ctorBodyPosition(member.resolvedSym) != position) continue;
		const params = member.paramSyms;
		if (params == null) throw new Error(`internal: the constructor of '${classSym.name}' reached codegen without parameter symbols`);
		const types: Type[] = [];
		for (let i = 1; i < params.length; i += 1) types.push(params[i].symbolType!);
		return types;
	}
	return null;
}

// The arguments the analyzer sinks into a constructor: those its body keeps or declares `sink`; the others are lent.
// A compile with no analyzer (the comptime engine) settles no constructor, so its arguments sink as a call's do: by the declared `sink`.
function constructorOwnedArgs(ctor: Symbol | null, params: readonly Unowned<Type>[] | null, count: int32): boolean[] {
	const isCtor = ctor != null && (hasFlag(ctor, SymbolFlag.ClassInit) || ctor.declNode != null && ctor.declNode.kind == NodeKind.ConstructorDecl);
	const settled = isCtor && ctorParamsKnown(ctor!);
	const owned: boolean[] = [];
	for (let i = 0; i < count; i += 1) owned.push(settled ? ctorTakesArg(ctor!, i, count) : params != null && i < params.length && params[i].kind == TypeKind.Sink);
	return owned;
}

function emitCallArgs(s: RaiserCompState, dest: number, args: Node[]): void {
	for (let i = 0; i < args.length; i = i + 1) {
		compileExprInto(s, args[i], dest + 1 + i);
	}
}

function pairCarrier(target: Type | null): Type | null {
	const bare = skipModifier(target);
	if (bare == null) return null;
	const body = distinctBody(bare);
	if (body != null) return pairCarrier(body);
	const shown = peelTransparentInstance(bare);
	return shown != bare ? pairCarrier(shown) : bare;
}

function holdsPairAsIs(target: Type | null): boolean {
	const t = pairCarrier(target);
	if (t == null) return false;
	if (isMaybeType(t)) return holdsPairAsIs(t.typeReturn);
	if (t.kind == TypeKind.Union) return isSlotUnion(t) && !storesUnionTag(t);
	return t.kind == TypeKind.Function;
}

function closureLiteralOf(node: Node): Node | null {
	if (node.kind == NodeKind.HiddenSubConv || node.kind == NodeKind.HiddenStdConv) {
		const hd = node.data as HiddenStdConvData;
		return holdsPairAsIs(hd.convType) ? closureLiteralOf(hd.convExpr) : null;
	}
	if (node.kind == NodeKind.TypeAssertion) {
		if (node.flags.has(NodeFlag.ObjCheck) || node.flags.has(NodeFlag.ConvCheck) || !holdsPairAsIs(node.nodeType)) return null;
		return closureLiteralOf((node.data as TypeAssertionData).asExpr);
	}
	const bare = skipModifier(node.nodeType);
	return node.kind == NodeKind.ObjectLiteral && bare != null && bare.kind == TypeKind.Function ? node : null;
}

function isClosureLiteral(node: Node): boolean {
	return closureLiteralOf(node) != null;
}

interface ClosureArgs { held: int32[]; callee: int32; route: int32; tryAt: int32; }

function mayRaiseAcross(call: Node, args: Node[]): boolean {
	if (!call.flags.has(NodeFlag.NonRaisingCall)) return true;
	for (const a of args) if (runsCode(a)) return true;
	return false;
}

function readsInPlace(call: Node): boolean {
	return isViewCall(call) || readsMemberInPlace(call);
}

function neverNullPacked(s: RaiserCompState, node: Node): boolean {
	return node.nodeType != null && packedSlotShapeOf(s.funcMap.instantiation, s.layouts, node.nodeType) != null && maybePayloadType(node.nodeType) == null;
}

function compareNeverNull(s: RaiserCompState, node: Node, negated: boolean): int32 {
	compileExprForEffect(s, node);
	const result = allocBool(s);
	emitLoadConst(s, result, raiserBool(negated));
	return result;
}

function convertedFrom(node: Node): Node {
	let inner = node;
	while (true) {
		if (inner.kind == NodeKind.TypeAssertion) inner = (inner.data as TypeAssertionData).asExpr;
		else if (inner.kind == NodeKind.HiddenStdConv || inner.kind == NodeKind.HiddenSubConv) inner = (inner.data as HiddenStdConvData).convExpr;
		else return inner;
	}
}

function materializesFramePlace(s: RaiserCompState, node: Node): boolean {
	if (node.nodeType == null || !inRefFile(regClassOf(s, node.nodeType))) return false;
	const inner = convertedFrom(node);
	const frame = storedFramePlace(s, inner, false);
	if (frame != null) return vmLayoutOf(s.layouts, frame.valueType).kind == MemKind.Block;
	if (inlineFieldOffset(s, inner) >= 0 || blockElementAccess(s, inner) != null) return true;
	return rootsInPackedRvalue(s, inner) && vmLayoutOf(s.layouts, inner.nodeType!).kind == MemKind.Block;
}

function makesFreshCell(s: RaiserCompState, node: Node): boolean {
	const inner = convertedFrom(node);
	if (inner.kind == NodeKind.CallExpr) return !readsInPlace(inner);
	if (inner.kind == NodeKind.NewExpr || inner.kind == NodeKind.AwaitExpr || inner.kind == NodeKind.ObjectLiteral || inner.kind == NodeKind.ArrayLiteral) return true;
	return materializesFramePlace(s, inner) || packedRvalue(s, inner) && vmLayoutOf(s.layouts, inner.nodeType!).kind == MemKind.Block;
}

// A closure literal passed for a parameter not declared `sink` is a temporary pair the call borrows, and so is the object a
// packed frame value is materialized into for a declared non-sink parameter of a call that takes
// objects. Its env is counted
// once for the pair, so the pair is released after the call, as a stored copy of it would be;
// when the call or a later argument raises, the Finally the raise passes through releases it,
// as a scope's final destroys a temporary on every exit. The callee's registers overlap the
// registers allocated after the call block, so the registers that keep the pairs across the
// call are reserved before the block.
function reserveClosureArgs(s: RaiserCompState, call: Node, args: Node[], callee: int32 = -1, params: readonly Unowned<Type>[] | null = null, sinkParams: readonly Unowned<Type>[] | null = null, ownedArgs: boolean[] | null = null): ClosureArgs {
	const held: int32[] = [];
	let any = callee >= 0;
	const declared = sinkParams ?? params;
	for (let i = 0; i < args.length; i += 1) {
		const a = args[i];
		const sunk = ownedArgs != null ? ownedArgs[i] : declared != null && i < declared.length && declared[i].kind == TypeKind.Sink;
		const borrowed = params != null && i < params.length && (ownedArgs != null ? !sunk : params[i].kind != TypeKind.Sink);
		const reg = !sunk && isClosureLiteral(a) ? allocRef(s) : borrowed && materializesFramePlace(s, a) ? allocReg(s, regClassOf(s, a.nodeType)) : -1;
		held.push(reg);
		if (reg >= 0) {
			emitLoadConst(s, reg, raiserNil());
			any = true;
		}
	}
	if (!any || !mayRaiseAcross(call, args)) return { held, callee, route: -1, tryAt: -1 };
	const route = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Dyn]);
	const tryAt = emitAbxPlaceholder(s, RaiserOpcode.Try);
	s.tries.push({ finallyBody: null, routeReg: route, inFinallyBody: false, returnTop: -1 });
	return { held, callee, route, tryAt };
}

function compileClosureArg(s: RaiserCompState, arg: Node, slot: int32, held: int32): void {
	if (held < 0) {
		compileExprInto(s, arg, slot);
		return;
	}
	if (!isClosureLiteral(arg)) {
		compileExprInto(s, arg, slot);
		emitInst(s, raiserABC(RaiserOpcode.Move, held, slot, 0));
		return;
	}
	const pair = compileExpr(s, arg);
	const env = allocRef(s);
	emitInst(s, fieldInst(s, closureLiteralOf(arg)!.nodeType, "env", RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, env, pair, addConst(s, raiserConstString("env"))));
	emitInst(s, raiserABC(RaiserOpcode.RcInc, env, 0, 0));
	emitInst(s, raiserABC(RaiserOpcode.Move, held, pair, 0));
	emitInst(s, raiserABC(RaiserOpcode.Move, slot, pair, 0));
}

function countLiteralEnv(s: RaiserCompState, literal: Node | null, pair: int32): void {
	if (literal == null) return;
	const env = allocRef(s);
	emitInst(s, fieldInst(s, literal.nodeType, "env", RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, env, pair, addConst(s, raiserConstString("env"))));
	emitInst(s, raiserABC(RaiserOpcode.RcInc, env, 0, 0));
}

function releaseClosureArgs(s: RaiserCompState, c: ClosureArgs): void {
	if (c.route >= 0) {
		s.tries.pop();
		const fin = codeLen(s);
		emitInst(s, raiserABC(RaiserOpcode.Finally, c.route, 0, 0));
		patchAbxTo(s, c.tryAt, RaiserOpcode.Try, 0, fin);
	}
	for (const pair of c.held) if (pair >= 0) emitInst(s, raiserABC(RaiserOpcode.RcDec, pair, 0, 0));
	if (c.callee >= 0) emitInst(s, raiserABC(RaiserOpcode.RcDec, c.callee, 0, 0));
	if (c.route >= 0) emitInst(s, raiserABC(RaiserOpcode.FinallyEnd, c.route, 0, 0));
}

export function emitIntConst(s: RaiserCompState, value: int64): int32 {
	const reg = allocWord(s);
	emitLoadConst(s, reg, raiserInt(value));
	return reg;
}

function emitIntBinary(s: RaiserCompState, op: RaiserOpcode, left: int32, right: int32): int32 {
	const reg = allocWord(s);
	emitInst(s, raiserABC(op, reg, left, right));
	return reg;
}

function emitNarrowU32(s: RaiserCompState, value: int32): int32 {
	const reg = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.Move, reg, value, 0));
	emitInst(s, raiserABC(RaiserOpcode.NarrowU, reg, 32, 0));
	return reg;
}

function emitSetCard32(s: RaiserCompState, value: int32): int32 {
	const one = emitIntConst(s, 1);
	const two = emitIntConst(s, 2);
	const four = emitIntConst(s, 4);
	const twentyFour = emitIntConst(s, 24);
	const mask1 = emitIntConst(s, 0x55555555);
	const mask2 = emitIntConst(s, 0x33333333);
	const mask4 = emitIntConst(s, 0x0F0F0F0F);
	const multiplier = emitIntConst(s, 0x01010101);
	const shifted1 = emitIntBinary(s, RaiserOpcode.ShiftRightU, value, one);
	const paired = emitIntBinary(s, RaiserOpcode.BitAnd, shifted1, mask1);
	let word = emitNarrowU32(s, emitIntBinary(s, RaiserOpcode.SubI64, value, paired));
	const lowPairs = emitIntBinary(s, RaiserOpcode.BitAnd, word, mask2);
	const shifted2 = emitIntBinary(s, RaiserOpcode.ShiftRightU, word, two);
	const highPairs = emitIntBinary(s, RaiserOpcode.BitAnd, shifted2, mask2);
	word = emitNarrowU32(s, emitIntBinary(s, RaiserOpcode.AddI64, lowPairs, highPairs));
	const shifted4 = emitIntBinary(s, RaiserOpcode.ShiftRightU, word, four);
	word = emitIntBinary(s, RaiserOpcode.BitAnd, emitIntBinary(s, RaiserOpcode.AddI64, word, shifted4), mask4);
	word = emitNarrowU32(s, emitIntBinary(s, RaiserOpcode.MulI64, word, multiplier));
	return emitIntBinary(s, RaiserOpcode.ShiftRightU, word, twentyFour);
}

function compileSetSizeCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const value = compileExpr(s, d.arguments[0]);
	const repr = setRepr(d.arguments[0].nodeType);
	if (repr != null && repr.kind == TypeKind.SizedArray) {
		let total = emitIntConst(s, 0);
		for (let i = 0; i < repr.typeValue; i += 1) {
			const word = allocWord(s);
			emitInst(s, raiserABC(RaiserOpcode.LoadIndex, word, value, emitIntConst(s, i)));
			total = emitIntBinary(s, RaiserOpcode.AddI64, total, emitSetCard32(s, word));
		}
		return total;
	}
	const low = emitSetCard32(s, value);
	if (repr == null || repr.kind != TypeKind.Uint64) return low;
	const high = emitIntBinary(s, RaiserOpcode.ShiftRightU, value, emitIntConst(s, 32));
	return emitIntBinary(s, RaiserOpcode.AddI64, low, emitSetCard32(s, high));
}

function compileHiXorLoCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const a = compileExpr(s, d.arguments[0]);
	const b = compileExpr(s, d.arguments[1]);
	return emitIntBinary(s, RaiserOpcode.HiXorLo, a, b);
}

function compileLoadLECall(s: RaiserCompState, node: Node, width: int32): int32 {
	const d = node.data as CallExprData;
	const bytes = compileExpr(s, d.arguments[0]);
	const offset = compileExpr(s, d.arguments[1]);
	let value = emitIntConst(s, 0);
	for (let i = 0; i < width; i += 1) {
		const index = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.AddI64Imm, index, offset, immField(i)));
		const byte = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, byte, bytes, index));
		const shifted = emitIntBinary(s, RaiserOpcode.ShiftLeft, byte, emitIntConst(s, i * 8));
		value = emitIntBinary(s, RaiserOpcode.BitOr, value, shifted);
	}
	return value;
}

function namespaceMemberIdent(node: Node): Node | null {
	if (node.kind != NodeKind.MemberExpr || node.resolvedSym == null) return null;
	const d = node.data as MemberExprData;
	const ns = d.object.resolvedSym;
	const nsIdent = ns != null && ns.symbolKind == SymbolKind.Module;
	if (!nsIdent && (d.object.nodeType == null || d.object.nodeType.kind != TypeKind.Module)) return null;
	const ident = createNodeAt(NodeKind.Identifier, { name: `${nsIdent ? ns.name : "$ns"}.${d.property}` }, node.location);
	ident.resolvedSym = node.resolvedSym;
	ident.nodeType = node.nodeType;
	ident.flags = node.flags;
	return ident;
}

function compileNamespaceObject(s: RaiserCompState, member: Node): void {
	const object = (member.data as MemberExprData).object;
	if (object.kind != NodeKind.Identifier && !isNamespaceRef(object)) compileExpr(s, object);
}

// A checked read of `T | null` is a nil test and the unbox its destination takes; the message the host
// bridge would raise is a trap on the path that finds nil.
function compileMaybeGetCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const held = compileExpr(s, d.arguments[0]);
	const isNil = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.IsKind, isNil, held, RaiserValueKind.Nil as number));
	const present = jumpIfValue(s, isNil, false);
	emitTrap(s, (d.arguments[1].data as StringLiteralData).value + (d.arguments[2].data as StringLiteralData).value + "'");
	patchJumpsTo(s, present, codeLen(s));
	const dest = allocFor(s, node.nodeType);
	emitInst(s, raiserABC(RaiserOpcode.Move, dest, held, 0));
	return dest;
}

function compileCallExpr(s: RaiserCompState, node: Node): int32 {
	const outerSite = setRaiserCallSite(s, node);
	defer setRaiserCallSite(s, outerSite);
	const d = node.data as CallExprData;
	const sliceMark = s.argSlices.length;
	const viewMark = s.argViews.length;
	for (const a of d.arguments) {
		let peeled = a;
		while (peeled.kind == NodeKind.HiddenStdConv || peeled.kind == NodeKind.HiddenSubConv) peeled = (peeled.data as HiddenStdConvData).convExpr;
		if (peeled.kind == NodeKind.ArrayAccess && (peeled.data as ArrayAccessData).index.kind == NodeKind.BinaryExpr) s.argSlices.push(peeled);
	}
	const result = compileCallExprBody(s, node);
	while (s.argViews.length > viewMark) emitInst(s, raiserABC(RaiserOpcode.RcDec, s.argViews.pop(), 0, 0));
	s.argSlices.shrink(sliceMark);
	return result;
}

function compileCallExprBody(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	if (ownershipRow(d.callee.resolvedSym) == ROW_HELD) {
		const held = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.RcHeld, compileExpr(s, d.arguments[0]), held, 0));
		return held;
	}
	if (ownershipRow(d.callee.resolvedSym) == ROW_STR_CONCAT) {
		const lReg = compileExpr(s, d.arguments[0]);
		const rReg = compileExpr(s, d.arguments[1]);
		const dest = allocRef(s);
		const typed = hasStringType(d.arguments[0]) && hasStringType(d.arguments[1])
			&& classOfReg(s, lReg) == RaiserRegClass.Ref && classOfReg(s, rReg) == RaiserRegClass.Ref;
		emitInst(s, raiserABC(typed ? RaiserOpcode.ConcatStrR : RaiserOpcode.ConcatStr, dest, lReg, rReg));
		return dest;
	}
	if (ownershipRow(d.callee.resolvedSym) == ROW_STR_TEXT) return compileTextOf(s, d.arguments[0]);
	if (ownershipRow(d.callee.resolvedSym) == ROW_UNOWNED_TAKE) {
		const taken = compileExpr(s, d.arguments[0]);
		emitInst(s, raiserABC(RaiserOpcode.UnownedRc, taken, 1, 0));
		return taken;
	}
	if (ownershipRow(d.callee.resolvedSym) == ROW_UNOWNED_PEEK) {
		const peeked = compileExpr(s, d.arguments[0]);
		emitInst(s, raiserABC(RaiserOpcode.UnownedRc, peeked, UNOWNED_LIVE, 0));
		return peeked;
	}
	if (ownershipRow(d.callee.resolvedSym) == ROW_UNOWNED_GIVE) {
		const given = compileExpr(s, d.arguments[0]);
		emitInst(s, raiserABC(RaiserOpcode.UnownedRc, given, UNOWNED_LIVE, 0));
		emitInst(s, raiserABC(RaiserOpcode.RcInc, given, 0, 0));
		emitInst(s, raiserABC(RaiserOpcode.UnownedRc, given, 0, 0));
		return given;
	}
	refuseOwnershipCall(node);
	const nsCallee = namespaceMemberIdent(d.callee);
	if (nsCallee != null) {
		compileNamespaceObject(s, d.callee);
		const written = d.callee;
		d.callee = nsCallee;
		const result = compileCallExprBody(s, node);
		d.callee = written;
		return result;
	}

	// arr.push(val)
	if (isArrayPush(node)) {
		return compileArrayPushCall(s, node);
	}

	// arr.setLength(n) — arrays only; strings fall through (their setLength
	// is a C-backend in-place mutation with no comptime meaning).
	if (isArraySetLengthCall(node) && d.arguments.length == 1) {
		return compileArraySetLenCall(s, node);
	}
	if (isArrayKernelCall(node)) {
		return compileArrayKernelCall(s, node);
	}

	// x.toString()
	if (isToStringCall(node) && d.arguments.length == 0) {
		return compileToStringCall(s, node);
	}

	const builtinKind = callBuiltinKind(node);
	// exit(code) / process.exit(code) is a Tier-0 concern: halt the VM with the code.
	if (builtinKind == BuiltinKind.Exit && d.arguments.length <= 1) {
		return compileExitCall(s, node);
	}
	if ((builtinKind == BuiltinKind.UnionText || builtinKind == BuiltinKind.UnionDebug) && d.arguments.length >= 1) {
		return compileTextOf(s, d.arguments[0]);
	}
	if (builtinKind == BuiltinKind.MapFatal && d.arguments.length == 1) {
		return compileMapFatalCall(s, node);
	}
	if (builtinKind == BuiltinKind.SetSize && d.arguments.length == 1) {
		return compileSetSizeCall(s, node);
	}
	if (builtinKind == BuiltinKind.HiXorLo && d.arguments.length == 2) {
		return compileHiXorLoCall(s, node);
	}
	if (d.arguments.length == 1 && d.callee.resolvedSym != null && hostRoutineKey(d.callee.resolvedSym) == "std/core/struct.int64Bits") {
		const bits = compileExpr(s, d.arguments[0]);
		if (classOfReg(s, bits) == RaiserRegClass.Word) return bits;
		const dest = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.Move, dest, bits, 0));
		return dest;
	}
	if (isRuntimeProcCall(node, "msStringSliceEquals") && d.arguments.length == 4) return compileStrSliceEq(s, d.arguments);
	if (isRuntimeProcCall(node, "msMaybeGet") && d.arguments.length == 3
		&& d.arguments[1].kind == NodeKind.StringLiteral && d.arguments[2].kind == NodeKind.StringLiteral) {
		return compileMaybeGetCall(s, node);
	}
	if ((builtinKind == BuiltinKind.LoadLE64 || builtinKind == BuiltinKind.LoadLE32) && d.arguments.length == 2) {
		return compileLoadLECall(s, node, builtinKind == BuiltinKind.LoadLE64 ? 8 : 4);
	}
	if (builtinKind == BuiltinKind.Float64Bits && d.arguments.length == 1) {
		const value = compileExpr(s, d.arguments[0]);
		return emitConvTo(s, value, RaiserConvClass.F64Bits as int32, RaiserConvClass.F64 as int32);
	}
	if (builtinKind == BuiltinKind.Float64FromBits && d.arguments.length == 1) {
		return emitConvTo(s, compileExpr(s, d.arguments[0]), RaiserConvClass.F64 as int32, RaiserConvClass.F64Bits as int32);
	}
	if (builtinKind == BuiltinKind.PtrBits && d.arguments.length == 1) {
		return emitConvTo(s, compileExpr(s, d.arguments[0]), RaiserConvClass.HandleBits as int32, -1);
	}
	if (builtinKind == BuiltinKind.CollectCycles && d.arguments.length == 0) {
		emitInst(s, raiserABC(RaiserOpcode.CollectCycles, 0, 0, 0));
		return allocFor(s, node.nodeType);
	}

	// spawn(fn) / sleepAsync(ms) / waitFor(h) / Promise.resolve(v) and the
	// Promise.all / race / any combinators — the async surface the VM owns as
	// opcodes. Keyed on builtinKind (set from the @builtin decorator in
	// std/core/promise), never on the name.
	const asyncKind = builtinKind;
	if (asyncKind == BuiltinKind.PromiseSpawn && d.arguments.length == 1) {
		const closureReg = compileExpr(s, d.arguments[0]);
		const literal = closureLiteralOf(d.arguments[0]);
		countLiteralEnv(s, literal, closureReg);
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.Spawn, dest, closureReg, 0));
		if (literal != null) emitInst(s, raiserABC(RaiserOpcode.RcDec, closureReg, 0, 0));
		return dest;
	}
	if (asyncKind == BuiltinKind.PromiseThen) {
		const handlers = d.arguments.length - (d.callee.kind == NodeKind.MemberExpr ? 0 : 1);
		if (handlers == 1 || handlers == 2) return compileFutureThen(s, node, false);
	}
	if (asyncKind == BuiltinKind.PromiseCatch) {
		const handlers = d.arguments.length - (d.callee.kind == NodeKind.MemberExpr ? 0 : 1);
		if (handlers == 1) return compileFutureThen(s, node, true);
	}
	if (asyncKind == BuiltinKind.SleepAsync && d.arguments.length == 1) {
		const delayReg = compileExpr(s, d.arguments[0]);
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.Sleep, dest, delayReg, 0));
		return dest;
	}
	if (asyncKind == BuiltinKind.SleepTask && d.arguments.length == 2) {
		const delayReg = compileExpr(s, d.arguments[0]);
		const closureReg = compileExpr(s, d.arguments[1]);
		const literal = closureLiteralOf(d.arguments[1]);
		countLiteralEnv(s, literal, closureReg);
		emitInst(s, raiserABC(RaiserOpcode.Sleep, closureReg, delayReg, 1));
		if (literal != null) emitInst(s, raiserABC(RaiserOpcode.RcDec, closureReg, 0, 0));
		return closureReg;
	}
	if (asyncKind == BuiltinKind.SleepCancel && d.arguments.length == 1) {
		const closureReg = compileExpr(s, d.arguments[0]);
		emitInst(s, raiserABC(RaiserOpcode.Sleep, closureReg, closureReg, 2));
		return closureReg;
	}
	if (builtinKind == BuiltinKind.ModuleImport && d.arguments.length == 1 && d.arguments[0].kind == NodeKind.StringLiteral) {
		const dest = allocFor(s, node.nodeType);
		const name = addConst(s, raiserConstString((d.arguments[0].data as StringLiteralData).value));
		emitInst(s, raiserABx(RaiserOpcode.ModuleImport, dest, name));
		return dest;
	}
	const mode = futureReadMode(node);
	if (mode >= 0) {
		const dest = callBlock(s, node.nodeType, d.arguments, null);
		emitCallArgs(s, dest, d.arguments);
		emitInst(s, raiserABC(RaiserOpcode.FutureRead, dest, mode, d.arguments.length));
		return dest;
	}
	if (asyncKind == BuiltinKind.PromisePending) {
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.FutureNew, dest, 0, 0));
		return dest;
	}
	if (asyncKind == BuiltinKind.PromiseReject && d.arguments.length == 1) {
		const errorReg = compileExpr(s, d.arguments[0]);
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.FutureNew, dest, 0, 0));
		emitInst(s, raiserABC(RaiserOpcode.FutureFail, dest, errorReg, 0));
		const reason = d.arguments[0].kind == NodeKind.HiddenSubConv ? (d.arguments[0].data as HiddenStdConvData).convExpr : d.arguments[0];
		if (isFreshValue(reason) || reason.kind == NodeKind.NewExpr) emitInst(s, raiserABC(RaiserOpcode.RcDec, errorReg, 0, 0));
		return dest;
	}
	if ((asyncKind == BuiltinKind.PromiseSettle || asyncKind == BuiltinKind.PromiseFail) && d.arguments.length >= 1) {
		const futReg = compileExpr(s, d.arguments[0]);
		let valueReg = 0;
		if (d.arguments.length > 1 && (d.arguments[1].nodeType == null || d.arguments[1].nodeType!.kind != TypeKind.Void)) {
			valueReg = compileExpr(s, d.arguments[1]);
		} else {
			valueReg = allocRef(s);
			emitLoadConst(s, valueReg, raiserNil());
		}
		const consumes = failTakesTheReason(d.callee.resolvedSym, asyncKind) || settleValueIsSunk(d.callee.resolvedSym) ? 1 : 0;
		emitInst(s, raiserABC(asyncKind == BuiltinKind.PromiseSettle ? RaiserOpcode.FutureSettle : RaiserOpcode.FutureFail, futReg, valueReg, consumes));
		return futReg;
	}
	const combine = combineOf(asyncKind);
	const combineArity = combine == (RaiserCombine.Any as int32) ? 2 : 1;
	if (combine >= 0 && d.arguments.length == combineArity) {
		const listed = d.arguments[0];
		const plainTuple = listed.nodeType?.kind == TypeKind.Tuple && vmLayoutOf(s.layouts, listed.nodeType!).kind == MemKind.Block && makesFreshCell(s, listed);
		const borrowed = plainTuple ? allocRef(s) : -1;
		const dest = callBlock(s, node.nodeType, d.arguments, null);
		emitCallArgs(s, dest, d.arguments);
		if (plainTuple) emitInst(s, raiserABC(RaiserOpcode.Move, borrowed, dest + 1, 0));
		const gathered = combine == (RaiserCombine.All as int32) && node.nodeType != null ? awaitedType(node.nodeType) : null;
		const gatheredArray = gathered != null ? peelTransparentInstance(unwrapRef(gathered)) : null;
		const elementClass = gatheredArray != null && gatheredArray.kind == TypeKind.Array ? blockElementClassOperand(s, getElementType(gatheredArray)) : 0;
		emitInst(s, raiserABC(RaiserOpcode.FutureCombine, dest, combine | (elementClass << 8), d.arguments.length));
		if (plainTuple) emitInst(s, raiserABC(RaiserOpcode.RcDec, borrowed, 0, 0));
		return dest;
	}
	if (asyncKind == BuiltinKind.PromiseResolve && d.arguments.length == 1) {
		// Await reads a finished future as its value, so a future that starts
		// finished is indistinguishable from the value itself.
		const value = compileExpr(s, d.arguments[0]);
		const cls = classOfReg(s, value);
		if (!inRefFile(cls)) return value;
		const promise = allocReg(s, cls);
		emitInst(s, raiserABC(RaiserOpcode.Move, promise, value, 0));
		emitInst(s, raiserABC(RaiserOpcode.RcInc, promise, 0, 0));
		return promise;
	}

	// str.charAt(i)
	if (isStringMethod(s, node, "msStringCharAt") && d.arguments.length == 1) {
		return compileStrCharAt(s, node);
	}

	// str.slice(start, end)
	if (isStringMethod(s, node, "msStringSlice") && d.arguments.length == 2) {
		return compileStrSlice(s, node);
	}

	if (echoNative(node) == "msPrintln") {
		if (d.arguments.length <= 1) {
			let lastReg = 0;
			for (let i = 0; i < d.arguments.length; i = i + 1) {
				lastReg = compileStringPart(s, d.arguments[i]);
				emitInst(s, raiserABC(RaiserOpcode.Print, lastReg, 0, 0));
				releaseStringPart(s, d.arguments[i], lastReg);
			}
			return lastReg;
		}
		const acc = compileEchoLine(s, d.arguments);
		emitInst(s, raiserABC(RaiserOpcode.Print, acc, 0, 0));
		emitInst(s, raiserABC(RaiserOpcode.RcDec, acc, 0, 0));
		return acc;
	}

	if ((echoNative(node) == "msWarnln" || echoNative(node) == "msEprintln")) {
		const dest = allocBlock(s, [RaiserRegClass.Ref, RaiserRegClass.Ref]);
		const lineReg = dest + 1;
		const line = compileEchoLine(s, d.arguments);
		if (line != lineReg) emitInst(s, raiserABC(RaiserOpcode.Move, lineReg, line, 0));
		const nameIdx = addConst(s, raiserConstString("msEprintln"));
		emitInst(s, raiserABC(RaiserOpcode.CallHost, dest, nameIdx, 1));
		emitInst(s, raiserABC(RaiserOpcode.RcDec, line, 0, 0));
		return dest;
	}

	if (mapKernelCall(s, node) != null) return hostLegacyResult(s, node, emitHostCall(s, node, hostCallSite(s, node)!));

	// Generic native call: any callee resolved to a Symbol with nativeName
	// (extern decl) becomes a CallHost lookup at the registered name. New
	// stdlib externs need zero codegen edits — they self-register through
	// hostTable.ms which feeds the registry consulted at dispatch time.
	// An extern nobody registered would only die at runtime ("Unknown host
	// function") — catch it here, at the call site, with a span.
	if (d.callee.kind == NodeKind.Identifier && d.callee.resolvedSym != null) {
		const sym = d.callee.resolvedSym;
		const hostName = runtimeHostName(s.funcMap.routines, sym);
		if (hostName != "") {
			return hostLegacyResult(s, node, emitHostCall(s, node, hostCallSite(s, node)!));
		}
		refuseUnknownRuntimeProc(sym);
	}

	// Extension method native call: `obj.method(args)` where the checker
	// resolved `.method` to an extern with nativeName. Mirrors the dispatch
	// in transform/lowering/extensionMethodLower.ms — instance form prepends
	// the receiver as first arg (UCS); static form (NodeFlag.ExtStatic) does
	// not, since the object is a class identifier rather than a receiver
	// value. Hardcoded special-cases above (charAt/slice/push) match first
	// as the inline-opcode shortcut for hot methods.
	if (d.callee.kind == NodeKind.MemberExpr && d.callee.resolvedSym != null) {
		const sym = d.callee.resolvedSym;
		if (isStrIndexReadCall(node)) {
			return compileStrIndexRead(s, node, sym.nativeName == "msStringByteAt" ? RaiserOpcode.StrByteAt : RaiserOpcode.StrCharCodeAt);
		}
		const hostName = runtimeHostName(s.funcMap.routines, sym);
		if (hostName != "") {
			return hostLegacyResult(s, node, emitHostCall(s, node, hostCallSite(s, node)!));
		}
	}

	// User function call: callee must be Identifier
	if (d.callee.kind == NodeKind.Identifier) {
		const calleeId = d.callee.data as IdentifierData;
		if (calleeId.name == "super" && d.callee.resolvedSym != null
				&& (d.callee.resolvedSym.symbolKind == SymbolKind.Class || d.callee.resolvedSym.symbolKind == SymbolKind.Function)) {
			return compileSuperCall(s, node, d.callee.resolvedSym);
		}
		if (resolveGlobal(s, d.callee.resolvedSym) >= 0 || resolveLocal(s, d.callee.resolvedSym) >= 0) return compileClosureCall(s, node);
		let calleeSym = d.callee.resolvedSym;
		if (calleeSym != null && calleeSym.overloads != null && calleeSym.overloads.length > 0) {
			calleeSym = overloadAt(calleeSym, resolveOverloadWinner(calleeSym, d.resolvedOverloadIdx));
		}
		const funcIdx = routineIndex(s, calleeSym);
		const refusal = funcIdx < 0 ? refusalAt(s, node) : "";
		if (refusal != "") return emitTrapValue(s, refusal, node.nodeType);
		if (funcIdx >= 0) {
			const packed = s.funcMap.packed.get(funcIdx);
			if (packed != null) {
				const result = shapedSourceCall(s, node);
				if (!packed.shape.result.block) return result;
				const place = packedFramePlace(s, s.layouts, result, packed.resultType!, packed.shape.result);
				return isCountedBlock(s.funcMap.instantiation, packed.resultType!) ? emitCountedBlockToCell(s, s.layouts, place) : emitPackedToLegacy(s, s.layouts, place).reg;
			}
			const declaredParams = calleeParamTypes(s, calleeSym);
			const runtimeArgs: Node[] = [];
			const runtimeParams: Unowned<Type>[] = [];
			for (let i = 0; i < d.arguments.length; i = i + 1) {
				const arg = cellArgument(s, d.arguments[i], declaredParams != null && i < declaredParams.length ? declaredParams[i] : null);
				const slotType = declaredParams != null && i < declaredParams.length ? declaredParams[i] : arg.nodeType;
				if (slotType != null && slotType.kind == TypeKind.Void) {
					if (arg.kind != NodeKind.Identifier) compileExpr(s, arg);
					continue;
				}
				runtimeArgs.push(arg);
				if (declaredParams != null && i < declaredParams.length) runtimeParams.push(declaredParams[i]);
			}
			const cells = reserveCells(s, runtimeArgs);
			const closures = reserveClosureArgs(s, node, runtimeArgs, -1, declaredParams != null ? runtimeParams : null);
			const dest = callBlock(s, node.nodeType, runtimeArgs, declaredParams != null ? runtimeParams : null, calleeSym != null ? placedInstanceOf(placedInstances(s.funcMap.instantiation), calleeSym).symbolType : null);
			for (let i = 0; i < runtimeArgs.length; i = i + 1) compileClosureArg(s, runtimeArgs[i], dest + 1 + i, closures.held[i]);
			emitInst(s, raiserABC(RaiserOpcode.Call, dest, funcIdx, runtimeArgs.length));
			releaseClosureArgs(s, closures);
			releaseCells(s, cells);
			return dest;
		}
	}

	// Closure / indirect call: callee is a variable holding {fn, env} pair
	return compileClosureCall(s, node);
}

function compileSuperCall(s: RaiserCompState, node: Node, superSym: Symbol): int32 {
	const d = node.data as CallExprData;
	let initName = superSym.name;
	let funcIdx = -1;
	let parent: Symbol | null = null;
	if (superSym.symbolKind == SymbolKind.Function) {
		if (ctorVariantIndex(superSym) >= 0) superSym = superSym.ctorOwner!.ctorRoutine!;
		funcIdx = resolveRoutine(s, superSym);
		const fnType = superSym.symbolType;
		const self = fnType != null && fnType.typeChildren.length > 0 ? unwrapRef(fnType.typeChildren[0]) : null;
		parent = self != null && self.sym != null ? self.sym : superSym.ctorOwner;
	} else {
		const body = superSym.symbolType != null ? unwrapRef(superSym.symbolType) : null;
		parent = body != null && body.sym != null ? body.sym : superSym;
		initName = parent.name + "_init";
		funcIdx = resolveClassInit(s, parent);
	}
	if (funcIdx < 0 && parent != null) {
		const key = constructorKey(parent, superSym);
		if (callRaiserOnDemand(s, key) >= 0) funcIdx = key == parent ? resolveClassInit(s, parent) : resolveRoutine(s, superSym);
	}
	const thisReg = s.receiverReg;
	if (funcIdx < 0 || thisReg < 0) {
		const msg = `cannot compile 'super(...)': no '${initName}' in the Raiser function table`;
		queueRaiserCompileError(s.funcMap, msg, node.location.line, node.location.column);
		return emitTrapNil(s, msg);
	}
	const superClasses: RaiserRegClass[] = [RaiserRegClass.Ref, RaiserRegClass.Ref];
	for (const a of d.arguments) superClasses.push(regClassOf(s, a.nodeType));
	const dest = allocBlock(s, superClasses);
	emitInst(s, raiserABC(RaiserOpcode.Move, dest + 1, thisReg, 0));
	for (let i = 0; i < d.arguments.length; i += 1) compileExprInto(s, d.arguments[i], dest + 2 + i);
	emitInst(s, raiserABC(RaiserOpcode.Call, dest, funcIdx, d.arguments.length + 1));
	return dest;
}

function routineIndex(s: RaiserCompState, sym: Symbol | null): int32 {
	const funcIdx = resolveRoutine(s, sym);
	return funcIdx < 0 && sym != null ? callRaiserOnDemand(s, sym) : funcIdx;
}

function compileFutureThen(s: RaiserCompState, node: Node, rejectionOnly: boolean): int32 {
	const d = node.data as CallExprData;
	const all: Node[] = d.callee.kind == NodeKind.MemberExpr ? [(d.callee.data as MemberExprData).object] : [];
	for (const a of d.arguments) all.push(a);
	const closures = reserveClosureArgs(s, node, all);
	const dest = callBlock(s, node.nodeType, all, null);
	for (let i = 0; i < all.length; i = i + 1) {
		const funcIdx = all[i].kind == NodeKind.Identifier ? resolveRoutine(s, all[i].resolvedSym) : -1;
		if (funcIdx >= 0) emitInst(s, raiserABC(RaiserOpcode.Move, dest + 1 + i, emitClosurePair(s, funcIdx, -1), 0));
		else compileClosureArg(s, all[i], dest + 1 + i, closures.held[i]);
	}
	emitInst(s, raiserABC(RaiserOpcode.FutureThen, dest, rejectionOnly ? 1 : 0, all.length));
	releaseClosureArgs(s, closures);
	return dest;
}

function runsCode(n: Node): boolean {
	const k = n.kind;
	if (k == NodeKind.CallExpr || k == NodeKind.NewExpr || k == NodeKind.UpdateExpr) return true;
	if (k == NodeKind.BinaryExpr) {
		const d = n.data as BinaryExprData;
		return isAssignOp(d.operator) || runsCode(d.left) || runsCode(d.right);
	}
	if (k == NodeKind.UnaryExpr) return runsCode((n.data as UnaryExprData).operand);
	if (k == NodeKind.TypeAssertion) return runsCode((n.data as TypeAssertionData).asExpr);
	if (k == NodeKind.HiddenStdConv) return runsCode((n.data as HiddenStdConvData).convExpr);
	if (k == NodeKind.MemberExpr) return runsCode((n.data as MemberExprData).object);
	if (k == NodeKind.ArrayAccess) return runsCode((n.data as ArrayAccessData).array) || runsCode((n.data as ArrayAccessData).index);
	return false;
}

function compileClosureCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const calleeLiteral = closureLiteralOf(d.callee);
	const calleeType = skipModifier(d.callee.nodeType);
	const plain = calleeType != null && isPlainFunctionPointer(calleeType);
	let argRunsCode = false;
	for (const a of d.arguments) {
		if (runsCode(a)) argRunsCode = true;
	}
	const calleeHeld = calleeLiteral != null || argRunsCode && !plain ? allocRef(s) : -1;
	const pointerHeld = argRunsCode && plain ? allocWord(s) : -1;
	let closureReg = compileExpr(s, d.callee);
	if (calleeLiteral != null) {
		const env = allocRef(s);
		emitInst(s, fieldInst(s, calleeLiteral.nodeType, "env", RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, env, closureReg, addConst(s, raiserConstString("env"))));
		emitInst(s, raiserABC(RaiserOpcode.RcInc, env, 0, 0));
		emitInst(s, raiserABC(RaiserOpcode.Move, calleeHeld, closureReg, 0));
	} else if (pointerHeld >= 0) {
		emitInst(s, raiserABC(RaiserOpcode.Move, pointerHeld, closureReg, 0));
		closureReg = pointerHeld;
	} else if (argRunsCode) {
		emitInst(s, raiserABC(RaiserOpcode.Move, calleeHeld, closureReg, 0));
		emitInst(s, raiserABC(RaiserOpcode.RcInc, calleeHeld, 0, 0));
		closureReg = calleeHeld;
	}

	let argCount = 0;
	for (const a of d.arguments) {
		if (a.nodeType == null || a.nodeType.kind != TypeKind.Void) argCount = argCount + 1;
	}
	const declaredParams = calleeType != null && calleeType.kind == TypeKind.Function ? calleeType.typeChildren : null;
	const closureClasses: RaiserRegClass[] = [regClassOf(s, node.nodeType)];
	for (let i = 0; i < d.arguments.length; i = i + 1) {
		if (d.arguments[i].nodeType != null && d.arguments[i].nodeType!.kind == TypeKind.Void) continue;
		const declared = declaredParams != null && i < declaredParams.length ? declaredParams[i] : null;
		closureClasses.push(i == 0 && lentFirstLocation(s, calleeType) ? lentFirstClass(s, calleeType) : argumentClass(s, declared, d.arguments[i]));
	}
	if (!plain) closureClasses.push(RaiserRegClass.Ref);
	const closures = reserveClosureArgs(s, node, d.arguments, calleeHeld, declaredParams);
	const dest = allocBlock(s, closureClasses);
	let slot = 0;
	for (let i = 0; i < d.arguments.length; i = i + 1) {
		if (d.arguments[i].nodeType != null && d.arguments[i].nodeType!.kind == TypeKind.Void) {
			if (d.arguments[i].kind != NodeKind.Identifier) compileExpr(s, d.arguments[i]);
			continue;
		}
		compileClosureArg(s, d.arguments[i], dest + 1 + slot, closures.held[i]);
		slot = slot + 1;
	}
	if (plain) {
		emitInst(s, raiserABC(RaiserOpcode.CallIndirect, dest, closureReg, argCount));
		releaseClosureArgs(s, closures);
		return dest;
	}
	emitInst(s, raiserABC(declaredParams != null ? RaiserOpcode.CallClosureTyped : RaiserOpcode.CallClosure, dest, closureReg, argCount + 1));
	releaseClosureArgs(s, closures);
	return dest;
}

// --- Conditional (ternary) ---

function compileConditionalExpr(s: RaiserCompState, node: Node): int32 {
	const d = node.data as ConditionalExprData;
	const dest = allocReg(s, joinClass(regClassOf(s, d.ternaryConsequent.nodeType), regClassOf(s, d.ternaryAlternate.nodeType)));

	const toAlt = condJumps(s, d.ternaryCondition, false);

	// Consequent
	compileExprInto(s, d.ternaryConsequent, dest);
	const jumpPastAlt = emitJumpPlaceholder(s);

	// Alternate
	patchJumpsTo(s, toAlt, codeLen(s));
	compileExprInto(s, d.ternaryAlternate, dest);

	patchJumpTo(s, jumpPastAlt, codeLen(s));
	return dest;
}

// --- Update (i++, ++i, i--, --i) ---

function emitStep(s: RaiserCompState, dest: int32, fromReg: int32, updateOp: string, target: Node, inRange: boolean): void {
	if (!isFloatExpr(target) && !isUnsignedBand(target.nodeType)) {
		emitInst(s, raiserABC(updateOp == "++" ? RaiserOpcode.AddI64Imm : RaiserOpcode.SubI64Imm, dest, fromReg, immField(1)));
		if (!inRange) emitAtWidth(s, dest, target.nodeType);
	} else {
		const oneReg = isFloatExpr(target) ? allocFloat(s) : allocWord(s);
		emitLoadConst(s, oneReg, isFloatExpr(target) ? raiserFloat(1.0) : raiserInt(1));
		emitCompoundArith(s, updateOp == "++" ? "+=" : "-=", dest, fromReg, oneReg, target);
	}
	if (target.nodeType != null && peelDistinct(target.nodeType).kind == TypeKind.Char) emitInst(s, raiserABC(RaiserOpcode.NarrowS, dest, 8, 1));
}

function emitStepped(s: RaiserCompState, fromReg: int32, updateOp: string, target: Node, inRange: boolean): int32 {
	const outReg = isFloatExpr(target) ? allocFloat(s) : allocWord(s);
	emitStep(s, outReg, fromReg, updateOp, target, inRange);
	return outReg;
}

// A result nobody reads makes `i++` the same step as `++i`: no old value is kept.
export function compileExprForEffect(s: RaiserCompState, node: Node): void {
	if (node.kind == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "=") {
		const d = node.data as BinaryExprData;
		const dest = storedFramePlace(s, d.left);
		if (dest != null) {
			movePackedExpr(s, dest, d.right);
			return;
		}
	}
	if (node.kind == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "=") {
		const d = node.data as BinaryExprData;
		if (isAddressTarget(s, d.left)) {
			assignThroughAddress(s, d.left, d.right);
			return;
		}
		if (cellMaybeStore(s, d.left, d.right) != null) return;
		if (isCountedInline(s, d.left)) {
			storeInlineCounted(s, d.left, d.right, COUNTED_RAW);
			return;
		}
		if (storeInlineField(s, d.left, d.right) != null) return;
	}
	if (packedSlotShapeOf(s.funcMap.instantiation, s.layouts, node.nodeType) != null) { compilePackedExpr(s, node, node.nodeType!); return; }

	if (node.kind == NodeKind.UpdateExpr) compileUpdateExpr(s, node, true);
	else if (node.kind == NodeKind.ConditionalExpr) compileConditionalForEffect(s, node);
	else {
		if (node.kind == NodeKind.BinaryExpr) s.effectAssign = node;
		compileExpr(s, node);
		s.effectAssign = null;
	}
}

function compileConditionalForEffect(s: RaiserCompState, node: Node): void {
	const d = node.data as ConditionalExprData;
	const toAlt = condJumps(s, d.ternaryCondition, false);
	compileExprForEffect(s, d.ternaryConsequent);
	const jumpPastAlt = emitJumpPlaceholder(s);
	patchJumpsTo(s, toAlt, codeLen(s));
	compileExprForEffect(s, d.ternaryAlternate);
	patchJumpTo(s, jumpPastAlt, codeLen(s));
}

function compileUpdateExpr(s: RaiserCompState, node: Node, resultUnused: boolean): int32 {
	const refusedOp = refusePointerOp(s, node);
	if (refusedOp >= 0) return refusedOp;
	const d = node.data as UpdateExprData;
	const inRange = node.flags.has(NodeFlag.NoOverflowCheck);
	const frame = storedFramePlace(s, d.updateArg);
	if (frame != null) {
		const old = emitPackedLoad(s, s.layouts, frame);
		const updated = emitStepped(s, old, d.updateOp, d.updateArg, inRange);
		emitPackedStore(s, s.layouts, frame, updated);
		return d.isPrefix ? updated : old;
	}

	const refusedTarget = refusePointerOp(s, d.updateArg);
	if (refusedTarget >= 0) return refusedTarget;
	const through = derefTarget(s, d.updateArg);
	if (through != null) {
		const ptrReg = compileExpr(s, through);
		const oldReg = allocFor(s, d.updateArg.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadDeref, oldReg, ptrReg, 0));
		const newReg = emitStepped(s, oldReg, d.updateOp, d.updateArg, inRange);
		emitInst(s, raiserABC(RaiserOpcode.StoreDeref, ptrReg, 0, newReg));
		return d.isPrefix ? newReg : oldReg;
	}

	if (d.updateArg.kind == NodeKind.Identifier) {
		const global = resolveGlobal(s, d.updateArg.resolvedSym);
		const varReg = global >= 0 ? compileExpr(s, d.updateArg) : resolveLocal(s, d.updateArg.resolvedSym);
		if (varReg >= 0) {
			if (d.isPrefix || resultUnused) {
				// ++i / --i: modify first, return modified
				emitStep(s, varReg, varReg, d.updateOp, d.updateArg, inRange);
				if (global >= 0) emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, varReg, global, 0));
				return varReg;
			} else {
				// i++ / i--: save old value, then modify
				const oldReg = allocReg(s, classOfReg(s, varReg));
				emitInst(s, raiserABC(RaiserOpcode.Move, oldReg, varReg, 0));
				emitStep(s, varReg, varReg, d.updateOp, d.updateArg, inRange);
				if (global >= 0) emitInst(s, raiserABC(RaiserOpcode.StoreGlobal, varReg, global, 0));
				return oldReg;
			}
		}
	}

	if (d.updateArg.kind == NodeKind.MemberExpr) {
		const md = d.updateArg.data as MemberExprData;
		const part = inlinePartOf(s, d.updateArg);
		const objReg = memberOwner(s, d.updateArg, part);
		const nameIdx = addConst(s, raiserConstString(md.property));
		const oldReg = allocFor(s, d.updateArg.nodeType);
		emitInst(s, memberInst(s, d.updateArg, part, true, oldReg, objReg, nameIdx));
		const newReg = emitStepped(s, oldReg, d.updateOp, d.updateArg, inRange);
		emitInst(s, memberInst(s, d.updateArg, part, false, objReg, nameIdx, newReg));
		return d.isPrefix ? newReg : oldReg;
	}

	if (d.updateArg.kind == NodeKind.ArrayAccess) {
		const ad = d.updateArg.data as ArrayAccessData;
		const arrReg = compileExpr(s, ad.array);
		const idxReg = compileIndex(s, ad.index);
		const oldReg = allocFor(s, d.updateArg.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, oldReg, arrReg, idxReg));
		const newReg = emitStepped(s, oldReg, d.updateOp, d.updateArg, inRange);
		emitInst(s, raiserABC(RaiserOpcode.StoreIndex, arrReg, idxReg, newReg));
		return d.isPrefix ? newReg : oldReg;
	}

	// Fallback: unsupported update target
	const upMsg = "cannot compile update target: unsupported by the Raiser bytecode compiler";
	queueRaiserCompileError(s.funcMap, upMsg, node.location.line, node.location.column);
	return emitTrapNil(s, upMsg);
}

// --- Object ---

function compileObjectLiteral(s: RaiserCompState, node: Node): int32 {
	const d = node.data as ObjectLiteralData;
	if (d.properties.length == 0 && isMaybeType(skipModifier(node.nodeType))) {
		const none = allocRef(s);
		emitLoadConst(s, none, raiserNil());
		return none;
	}
	const dest = allocRef(s);
	const valueTypes: Type[] = [];
	for (const property of d.properties) if (property.nodeType != null) valueTypes.push(property.nodeType);
	const literalType = valueTypes.length == d.properties.length ? placedUnionArm(s, node.nodeType, d.keys, valueTypes) ?? node.nodeType : node.nodeType;

	emitObjectShell(s, dest, literalType);

	// Set each field
	for (let i = 0; i < d.keys.length; i = i + 1) {
		const fieldType = literalType != null
			? fieldTypeView(literalType, d.keys[i]) : d.properties[i].nodeType;
		const inlineAt = inlineSlotOffset(s, literalType, d.keys[i]);
		if (inlineAt >= 0) {
			const laid = declaredFieldType(literalType, d.keys[i]);
			if (laid == null) throw new Error(`internal: inline field '${d.keys[i]}' of ${typeDisplayName(literalType!)} has no declared type`);
			if (countedStructOf(s, laid) != null) {
				const parts = countedPartsOf(s, laid);
				const given = compileCountedSource(s, d.properties[i], laid, parts, true);
				storeCountedParts(s, dest, { name: d.keys[i], slot: layoutOf(literalType).indexOf(d.keys[i]), offset: inlineAt }, parts, given, given.owned ? COUNTED_RAW : COUNTED_SINK);
				continue;
			}
			const source = compilePackedExpr(s, d.properties[i], laid);
			emitPackedToAddress(s, s.layouts, emitCellAddress(s, dest, inlineAt), source);
			continue;
		}
		const nullField = d.properties[i].kind == NodeKind.NullLiteral && literalType != null ? declaredFieldType(literalType, d.keys[i]) : null;
		const valReg = nullIsZeroValue(nullField) ? emitZeroValue(s, nullField) : compileExpr(s, d.properties[i]);
		const nameIdx = addConst(s, raiserConstString(d.keys[i]));
		emitInst(s, fieldInst(s, literalType, d.keys[i], RaiserOpcode.StoreField, RaiserOpcode.StoreSlot, dest, nameIdx, valReg));
	}
	if (d.keys.length == d.properties.length) {
		emitOmittedFieldZeros(s, dest, literalType, d.keys);
		const names = layoutOf(literalType);
		for (let i = 0; i < names.length; i += 1) if (!d.keys.includes(names[i]) && isCountedInlineSlot(s, literalType, i)) zeroInlineCountedSlot(s, dest, literalType, i);
	}

	return dest;
}

// --- New ---

function compileNewArray(s: RaiserCompState, node: Node, arrayType: Type): int32 {
	const d = node.data as NewExprData;
	const array = allocRef(s);
	emitInst(s, newArrayInst(s, array, 0, arrayType.typeReturn));
	if (d.newArguments.length == 1) {
		const count = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.Conv, count, compileExpr(s, d.newArguments[0]), RaiserConvClass.I64));
		emitInst(s, raiserABC(RaiserOpcode.ArraySetLen, array, count, 1));
		emitZeroFill(s, array, count, arrayType.typeReturn);
	}
	return array;
}

function sharedNewKind(t: Type | null, sym: Symbol | null): string {
	if (t != null && isAtomicRef(t)) return "Arc and Locked cells";
	return "";
}

function compileNewExpr(s: RaiserCompState, node: Node): int32 {
	const outerSite = setRaiserCallSite(s, node);
	defer setRaiserCallSite(s, outerSite);
	const d = node.data as NewExprData;

	const arrayType = zeroArrayType(node.nodeType);
	if (arrayType != null && d.newArguments.length <= 1) return compileNewArray(s, node, arrayType);

	const nsCallee = namespaceMemberIdent(d.newCallee);
	const newCallee = nsCallee != null ? nsCallee : d.newCallee;
	if (newCallee.kind == NodeKind.Identifier) {
		const classId = newCallee.data as IdentifierData;
		const sym = newCallee.resolvedSym;
		const key = sym != null ? constructorKey(sym, node.resolvedSym) : null;
		let funcIdx = key != null ? resolveConstructor(s, key) : -1;
		if (funcIdx < 0 && key != null) funcIdx = callRaiserOnDemand(s, key);
		if (funcIdx >= 0) {
			const knownCtorless = sym != null && !sym.symFlags.has(SymbolFlag.HasConstructor);
			let callArgs: Node[] = d.newArguments;
			if (knownCtorless && d.newArguments.length > 0) {
				queueRaiserCompileError(s.funcMap, 
					`new ${classId.name}: positional arguments on a class without a constructor reached codegen unlowered — they would be dropped`,
					node.location.line, node.location.column);
				callArgs = [];
			}
			const params = sym != null ? constructorParamTypes(s, sym, ctorBodyPosition(node.resolvedSym)) : null;
			const closures = reserveClosureArgs(s, node, callArgs, -1, params, null, constructorOwnedArgs(node.resolvedSym, params, callArgs.length));
			const dest = callBlock(s, node.nodeType, callArgs, params);
			for (let i = 0; i < callArgs.length; i = i + 1) compileClosureArg(s, callArgs[i], dest + 1 + i, closures.held[i]);
			emitInst(s, raiserABC(RaiserOpcode.Call, dest, funcIdx, callArgs.length));
			releaseClosureArgs(s, closures);
			return dest;
		}
	}

	const sharedKind = sharedNewKind(node.nodeType, newCallee.resolvedSym);
	const newMsg = sharedKind != ""
		? `cannot compile 'new' here: ${sharedKind} are not built on the Raiser VM yet (a strand heap is copied at spawn, so a shared cell needs the custody design)`
		: "cannot compile 'new' here: no matching constructor in the Raiser function table";
	queueRaiserCompileError(s.funcMap, newMsg, node.location.line, node.location.column);
	return emitTrapValue(s, newMsg, node.nodeType);
}

// --- Array ---

function compileArrayLiteral(s: RaiserCompState, node: Node): int32 {
	const d = node.data as ArrayLiteralData;
	for (const e of d.elements) {
		if (e.kind == NodeKind.SpreadExpr) return compileSpreadArrayLiteral(s, node);
	}
	const elemCount = d.elements.length;
	const literalElement = node.nodeType != null ? getElementType(unwrapRef(node.nodeType)) : null;
	if (node.nodeType != null && blockStrideOfArray(s, node.nodeType) > 0) {
		const array = allocRef(s);
		emitInst(s, newArrayInst(s, array, 0, literalElement));
		for (const e of d.elements) pushBlockElement(s, array, e, literalElement!);
		const sized = unwrapRef(node.nodeType);
		if (sized.kind == TypeKind.SizedArray && sized.typeValue > elemCount) {
			const total = allocWord(s);
			emitLoadConst(s, total, raiserInt(sized.typeValue as int64));
			emitInst(s, raiserABC(RaiserOpcode.ArraySetLen, array, total, 0));
		}
		return array;
	}

	// Reserve dest + N element slots upfront
	const elementClasses: RaiserRegClass[] = [RaiserRegClass.Ref];
	for (let slotIdx = 0; slotIdx < elemCount; slotIdx = slotIdx + 1) {
		const held = node.nodeType != null ? getElementType(unwrapRef(node.nodeType)) : d.elements[slotIdx].nodeType;
		elementClasses.push(regClassOf(s, held));
	}
	const dest = allocBlock(s, elementClasses);

	// Compile each element, move result to its slot
	for (let i = 0; i < elemCount; i = i + 1) {
		const elementType = node.nodeType != null
			? getElementType(unwrapRef(node.nodeType)) : d.elements[i].nodeType;
		const elemReg = compileExpr(s, d.elements[i]);
		const targetReg = dest + 1 + i;
		if (elemReg != targetReg) {
			emitInst(s, raiserABC(RaiserOpcode.Move, targetReg, elemReg, 0));
		}
	}

	emitInst(s, newArrayInst(s, dest, elemCount, node.nodeType != null ? getElementType(unwrapRef(node.nodeType)) : null));
	const sized = node.nodeType != null ? unwrapRef(node.nodeType) : null;
	if (sized != null && sized.kind == TypeKind.SizedArray && sized.typeValue > elemCount) {
		const tail = allocWord(s);
		emitLoadConst(s, tail, raiserInt((sized.typeValue - elemCount) as int64));
		emitZeroFill(s, dest, tail, sized.typeReturn);
	}
	return dest;
}

function compileSpreadArrayLiteral(s: RaiserCompState, node: Node): int32 {
	const d = node.data as ArrayLiteralData;
	const elementType = node.nodeType != null ? getElementType(unwrapRef(node.nodeType)) : null;
	const dest = allocRef(s);
	emitInst(s, newArrayInst(s, dest, 0, elementType));
	for (const e of d.elements) {
		if (e.kind == NodeKind.SpreadExpr) {
			appendSpreadSource(s, dest, (e.data as SpreadExprData).spreadArg, elementType);
			continue;
		}
		if (blockElementStride(s, elementType) > 0) {
			pushBlockElement(s, dest, e, elementType!);
			continue;
		}
		const item = compileExpr(s, e);
		emitInst(s, raiserABC(RaiserOpcode.ArrayPush, dest, item, 0));
	}
	return dest;
}

function isIndexedSpreadSource(t: Type | null): boolean {
	if (t == null) return false;
	const bare = unwrapRef(peelTransparentInstance(unwrapRef(t)));
	return bare.kind == TypeKind.Array || bare.kind == TypeKind.SizedArray || bare.kind == TypeKind.Span || bare.kind == TypeKind.Tuple;
}

function appendSpreadSource(s: RaiserCompState, dest: int32, source: Node, elementType: Type | null): void {
	if (!isIndexedSpreadSource(source.nodeType)) {
		const msg = `a spread of '${typeDisplayName(source.nodeType)}' is unsupported by the Raiser bytecode compiler`;
		queueRaiserCompileError(s.funcMap, msg, source.location.line, source.location.column);
		emitTrapNil(s, msg);
		return;
	}
	const sourceReg = compileExpr(s, source);
	const idx = allocWord(s);
	emitLoadConst(s, idx, raiserInt(0));
	const len = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.ArrayLen, len, sourceReg, 0));
	const blocks = blockElementStride(s, elementType) > 0;
	const item = blocks ? -1 : allocFor(s, elementType);
	const loopStart = codeLen(s);
	emitInst(s, raiserABC(RaiserOpcode.BltI64, idx, len, 1));
	const exit = emitJumpPlaceholder(s);
	if (blocks) {
		const from = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.AddrElem, from, sourceReg, idx));
		emitBlockPushPacked(s, s.layouts, dest, emitAddressToPacked(s, s.layouts, from, elementType!), true);
	} else {
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, item, sourceReg, idx));
		emitInst(s, raiserABC(RaiserOpcode.ArrayPush, dest, item, 0));
	}
	emitInst(s, raiserABC(RaiserOpcode.AddI64Imm, idx, idx, immField(1)));
	emitInst(s, raiserAx(RaiserOpcode.Jump, loopStart - codeLen(s) - 1));
	patchJumpTo(s, exit, codeLen(s));
}

function isSpanType(t: Type | null): boolean {
	if (t == null) return false;
	if ((t.kind == TypeKind.Var || t.kind == TypeKind.Sink || t.kind == TypeKind.Lent) && t.typeReturn != null) return t.typeReturn.kind == TypeKind.Span;
	return t.kind == TypeKind.Span;
}

// A typed array as a Span: a view of its buffer's bytes from byteStart for count elements.
function compileTypedArraySpan(s: RaiserCompState, view: Node): int32 {
	const viewReg = compileExpr(s, view);
	const bytesReg = typedArrayPayload(s, viewReg, view.nodeType);
	const offsetReg = loadFieldOf(s, viewReg, view.nodeType, "byteStart");
	const elem = typedArrayElement(view.nodeType);
	const cls = regClassOf(s, elem);
	const width = elemWidthOf(cls, elem);
	const size = width == ElemWidth.U8 || width == ElemWidth.I8 ? 1 : width == ElemWidth.U16 || width == ElemWidth.I16 ? 2 : width == ElemWidth.Wide ? 8 : 4;
	const slotStart = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word]);
	emitInst(s, raiserABC(RaiserOpcode.Move, slotStart, offsetReg, 0));
	let count = loadFieldOf(s, viewReg, view.nodeType, "count");
	if (size > 1) {
		const scaled = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.MulI64, scaled, count, emitIntConst(s, size)));
		count = scaled;
	}
	emitInst(s, raiserABC(RaiserOpcode.AddI64, slotStart + 1, slotStart, count));
	const dest = allocRef(s);
	emitInst(s, width == ElemWidth.U8 ? raiserABC(RaiserOpcode.ArraySlice, dest, bytesReg, slotStart) : slotInst(RaiserOpcode.ArraySlice, dest, bytesReg, slotStart, arrayClassSlot(cls, false, false, width)));
	return dest;
}

// The bytes a view reads: its own until it is shared, then its buffer's.
function typedArrayPayload(s: RaiserCompState, viewReg: int32, viewType: Type | null): int32 {
	const storageType = declaredFieldType(viewType, "storage");
	const storageReg = loadFieldOf(s, viewReg, viewType, "storage");
	const bytesReg = allocRef(s);
	const storeReg = loadFieldOf(s, storageReg, storageType, "store");
	const unshared = emitBranchIfFalsy(s, storeReg);
	const storeType = nonNullMemberOfNullable(declaredFieldType(storageType, "store"));
	const payloadReg = loadFieldOf(s, storeReg, storeType, "payload");
	emitInst(s, raiserABC(RaiserOpcode.Move, bytesReg, loadFieldOf(s, payloadReg, declaredFieldType(storeType, "payload"), "bytes"), 0));
	const done = emitJumpPlaceholder(s);
	patchJumpTo(s, unshared, codeLen(s));
	emitInst(s, raiserABC(RaiserOpcode.Move, bytesReg, loadFieldOf(s, storageReg, storageType, "own"), 0));
	patchJumpTo(s, done, codeLen(s));
	return bytesReg;
}

function loadFieldOf(s: RaiserCompState, objReg: int32, objType: Type | null, name: string): int32 {
	const reg = allocFor(s, declaredFieldType(objType, name));
	emitInst(s, fieldInst(s, objType, name, RaiserOpcode.LoadField, RaiserOpcode.LoadSlot, reg, objReg, addConst(s, raiserConstString(name))));
	return reg;
}

function compileStringBytes(s: RaiserCompState, strReg: int32): int32 {
	const dest = allocBlock(s, [RaiserRegClass.Ref, RaiserRegClass.Ref]);
	const arg = dest + 1;
	emitInst(s, raiserABC(RaiserOpcode.Move, arg, strReg, 0));
	const nameIdx = addConst(s, raiserConstString("msAsBytes"));
	emitInst(s, raiserABC(RaiserOpcode.CallHost, dest, nameIdx, 1));
	return dest;
}

function compileArraySlice(s: RaiserCompState, node: Node, d: ArrayAccessData, bd: BinaryExprData): int32 {
	let srcReg = compileExpr(s, d.array);
	if (exprIsString(s, d.array)) srcReg = compileStringBytes(s, srcReg);
	const startReg = compileExpr(s, bd.left);
	const endReg = compileExpr(s, bd.right);
	const slotStart = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word]);
	const slotEnd = slotStart + 1;
	emitInst(s, raiserABC(RaiserOpcode.Move, slotStart, startReg, 0));
	if (bd.operator == "...") {
		const one = allocWord(s);
		emitLoadConst(s, one, raiserInt(1));
		emitInst(s, raiserABC(RaiserOpcode.AddI64, slotEnd, endReg, one));
	} else {
		emitInst(s, raiserABC(RaiserOpcode.Move, slotEnd, endReg, 0));
	}
	const dest = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.ArraySlice, dest, srcReg, slotStart));
	if (s.argSlices.includes(node)) s.argViews.push(dest);
	return dest;
}

// The bytes an element takes when the array type holds its scalar structs in its own memory, else 0.
function blockStrideOfArray(s: RaiserCompState, arrayType: Type | null): number {
	if (arrayType == null) return 0;
	const held = skipModifier(arrayType);
	if (held == null) return 0;
	const bare = peelTransparentInstance(unwrapRef(held));
	if (bare.kind != TypeKind.Array && bare.kind != TypeKind.SizedArray && bare.kind != TypeKind.Span) return 0;
	return blockElementStride(s, getElementType(bare));
}

// `value` appended to the block array `array`: a struct with strings takes the parts of its source as a sink does, a scalar struct is copied.
function pushBlockElement(s: RaiserCompState, array: int32, value: Node, element: Type): void {
	if (countedStructOf(s, element) == null) {
		emitBlockPushPacked(s, s.layouts, array, compilePackedExpr(s, value, element));
		return;
	}
	const parts = countedPartsOf(s, element);
	const source = compileCountedSource(s, value, element, parts, true);
	const len = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.ArrayLen, len, array, 0));
	const at = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.ArrayOpen, array, at, len));
	storeCountedParts(s, at, null, parts, source, COUNTED_SINK);
}

// `a[i]` where `a` holds its scalar structs in its own memory: the element is the struct itself, at an address.
export function blockElementAccess(s: RaiserCompState, node: Node): ArrayAccessData | null {
	if (node.kind != NodeKind.ArrayAccess || node.nodeType == null) return null;
	const d = node.data as ArrayAccessData;
	if (d.index.kind == NodeKind.BinaryExpr) {
		const op = (d.index.data as BinaryExprData).operator;
		if (op == ".." || op == "...") return null;
	}
	if (blockStrideOfArray(s, d.array.nodeType) == 0) return null;
	return heldInCell(s, node) ? d : null;
}

// The element of a block array a member expression's owner chain starts at, `a[i]` of `a[i].p.x`, else null.
function blockRootOf(s: RaiserCompState, member: Node): Node | null {
	let cur = (member.data as MemberExprData).object;
	while (cur.kind == NodeKind.MemberExpr) cur = (cur.data as MemberExprData).object;
	return blockElementAccess(s, cur) != null ? cur : null;
}

// An element address is only good until the array next grows, so a write through one reads its array and index first, evaluates the
// value, and forms the address after: the store sets `s.prepared` again once its value is compiled, because the value may hold a store of its own.
function prepareBlockRoot(s: RaiserCompState, root: Node, writes: boolean): RaiserPreparedElement {
	const ad = root.data as ArrayAccessData;
	const arrayReg = keepAcross(s, compileExpr(s, ad.array), writes);
	const indexReg = keepAcross(s, compileIndex(s, ad.index), writes);
	return { element: root, arrayReg, indexReg };
}

// The Word register that holds the address of element `a[i]` of a block array, bounds checked.
function compileBlockElementAddress(s: RaiserCompState, node: Node): int32 {
	const d = node.data as ArrayAccessData;
	const prepared = s.prepared != null && s.prepared!.element == node ? s.prepared : null;
	const arrReg = prepared != null ? prepared.arrayReg : compileExpr(s, d.array);
	const idxReg = prepared != null ? prepared.indexReg : compileIndex(s, d.index);
	const dest = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.AddrElem, dest, arrReg, idxReg));
	return dest;
}

function compileArrayAccess(s: RaiserCompState, node: Node): int32 {
	const refusedOp = refusePointerOp(s, node);
	if (refusedOp >= 0) return refusedOp;
	const d = node.data as ArrayAccessData;
	const held = skipModifier(d.array.nodeType);
	if (held != null && held.kind == TypeKind.Ptr) {
		if (pointerDerefOf(s, node) != null) return emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, compileAddressOperand(s, d.array), skipModifier(node.nodeType)!)).reg;
		const pointer = compileExpr(s, d.array);
		if (!heldByLocation(s, node.nodeType)) return pointer;
		const dest = allocFor(s, node.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadDeref, dest, pointer, 0));
		return dest;
	}
	if (d.index.kind == NodeKind.BinaryExpr) {
		const bd = d.index.data as BinaryExprData;
		if (bd.operator == ".." || bd.operator == "...") return compileArraySlice(s, node, d, bd);
	}
	if (blockElementAccess(s, node) != null) {
		const address = compileBlockElementAddress(s, node);
		const elementType = skipModifier(node.nodeType)!;
		return countedStructOf(s, elementType) != null ? addressCountedToCell(s, address, elementType, false) : emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, address, elementType)).reg;
	}
	const arrReg = compileExpr(s, d.array);
	const idxReg = compileIndex(s, d.index);
	if (exprIsString(s, d.array)) {
		const text = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.StrCharAt, text, arrReg, idxReg));
		return text;
	}
	const dest = allocFor(s, node.nodeType);
	emitInst(s, raiserABC(RaiserOpcode.LoadIndex, dest, arrReg, idxReg));
	return dest;
}

function compileEnumOrdinal(s: RaiserCompState, node: Node, member: Symbol): int32 {
	const enumTy = member.symbolType.kind == TypeKind.EnumLiteral ? member.symbolType.typeReturn : member.symbolType;
	const r = allocWord(s);
	if (enumTy != null && enumTy.kind == TypeKind.Enum) {
		for (let ei = 0; ei < enumTy.typeNames.length; ei += 1) {
			if (enumTy.typeNames[ei] != member.name) continue;
			const ord = enumTy.typeChildren != null && ei < enumTy.typeChildren.length ? enumTy.typeChildren[ei].typeValue : ei;
			emitLoadConst(s, r, raiserInt(ord));
			return r;
		}
	}
	queueRaiserCompileError(s.funcMap, `internal: enum member '${member.name}' has no ordinal in its enum type`, node.location.line, node.location.column);
	return r;
}

function compileMemberExpr(s: RaiserCompState, node: Node): int32 {
	const loaded = s.loopReadNodes.indexOf(node);
	if (loaded >= 0) return s.loopReadRegs[loaded];
	const d = node.data as MemberExprData;
	const nsMember = namespaceMemberIdent(node);
	if (nsMember != null) {
		compileNamespaceObject(s, node);
		return compileExpr(s, nsMember);
	}

	const sym = node.resolvedSym;
	if (sym != null && sym.symFlags.has(SymbolFlag.Static) && !sym.symFlags.has(SymbolFlag.Mutable)
		&& sym.declNode != null && sym.declNode.kind == NodeKind.PropertyDecl) {
		const pd = sym.declNode.data as PropertyDeclData;
		if (pd.propInitializer != null) return compileExpr(s, pd.propInitializer);
	}

	if (sym != null && sym.symbolKind == SymbolKind.EnumMember && sym.symbolType != null) {
		return compileEnumOrdinal(s, node, sym);
	}

	if (d.property == "byteLength" && exprIsString(s, d.object)) {
		const source = compileExpr(s, d.object);
		const destination = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.StrByteLen, destination, source, 0));
		return destination;
	}

	if (d.property == "byteLength" && d.object.nodeType != null && unwrapRef(peelTransparentInstance(unwrapRef(d.object.nodeType))).kind == TypeKind.Array) {
		const source = compileExpr(s, d.object);
		const destination = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.ArrayLen, destination, source, 0));
		return destination;
	}

	// .length — string vs array
	if (d.property == "length" && !isRecordOperand(d.object)) {
		const objReg = compileExpr(s, d.object);
		const dest = allocWord(s);
		if (exprIsString(s, d.object)) {
			emitInst(s, raiserABC(RaiserOpcode.StrLen, dest, objReg, 0));
		} else {
			emitInst(s, raiserABC(RaiserOpcode.ArrayLen, dest, objReg, 0));
		}
		return dest;
	}

	// General field access on objects
	const part = inlinePartOf(s, node);
	const objReg = memberOwner(s, node, part);
	if (part == null) emitVariantRead(s, objReg, d.object, d.property);
	const nameIdx = addConst(s, raiserConstString(d.property));
	const dest = allocFor(s, node.nodeType);
	emitInst(s, memberInst(s, node, part, true, dest, objReg, nameIdx));
	return dest;
}

function isRecordOperand(node: Node): boolean {
	const t = peelToStructOrUnion(node.nodeType);
	return t != null && t.kind == TypeKind.Struct;
}

function memberCallSym(call: Node): Symbol | null {
	const callee = (call.data as CallExprData).callee;
	if (callee.kind != NodeKind.MemberExpr) return null;
	return call.resolvedSym != null ? call.resolvedSym : callee.resolvedSym;
}

function isArrayPush(call: Node): boolean {
	const sym = memberCallSym(call);
	return sym != null && match (sym.nativeName) {
		"&msGenericArrayPush" | "&msNumberArrayPush" | "&msStringArrayPush" | "&msUint8ArrayPush" => true,
		_ => false,
	};
}

function isArraySetLengthCall(call: Node): boolean {
	const sym = memberCallSym(call);
	return sym != null && match (sym.nativeName) {
		"&msGenericArraySetLen" | "&msGenericArraySetLenUninit" | "&msNumberArraySetLen" | "&msStringArraySetLen" => true,
		_ => false,
	};
}

enum ArrayKernel {
	None,
	Pop,
	Take,
	Shift,
	Splice,
	Splice3,
	Reverse,
	Sort,
	Fill,
	Slice,
	Concat,
}

function arrayKernelOf(native: string): ArrayKernel {
	return match (native) {
		"&msGenericArrayPop" | "&msNumberArrayPop" | "&msStringArrayPop" => ArrayKernel.Pop,
		"&msGenericArrayTake" => ArrayKernel.Take,
		"&msNumberArrayShift" | "&msStringArrayShift" | "&msGenericArrayShift" => ArrayKernel.Shift,
		"&msNumberArraySplice" | "&msStringArraySplice" | "&msGenericArraySplice" => ArrayKernel.Splice,
		"&msNumberArraySplice3" | "&msStringArraySplice3" | "&msUint8ArraySplice3" | "&msGenericArraySplice3" => ArrayKernel.Splice3,
		"&msNumberArrayReverse" | "&msStringArrayReverse" | "&msGenericArrayReverse" => ArrayKernel.Reverse,
		"&msNumberArraySort" | "&msStringArraySort" => ArrayKernel.Sort,
		"&msNumberArrayFill" | "&msStringArrayFill" => ArrayKernel.Fill,
		"&msNumberArraySlice" | "&msStringArraySlice" => ArrayKernel.Slice,
		"&msNumberArrayConcat" | "&msStringArrayConcat" => ArrayKernel.Concat,
		_ => ArrayKernel.None,
	};
}

function arrayKernelArity(kernel: ArrayKernel): int32 {
	return match (kernel) {
		ArrayKernel.Pop | ArrayKernel.Shift | ArrayKernel.Reverse | ArrayKernel.Sort => 0,
		ArrayKernel.Fill | ArrayKernel.Concat | ArrayKernel.Take => 1,
		ArrayKernel.Splice | ArrayKernel.Slice => 2,
		ArrayKernel.Splice3 => 3,
		ArrayKernel.None => -1,
	};
}

function isArrayKernelCall(call: Node): boolean {
	const sym = memberCallSym(call);
	return sym != null && arrayKernelArity(arrayKernelOf(sym.nativeName)) == (call.data as CallExprData).arguments.length;
}

function compileWordPair(s: RaiserCompState, first: Node, second: Node): int32 {
	const block = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word]);
	emitInst(s, raiserABC(RaiserOpcode.Conv, block, compileExpr(s, first), RaiserConvClass.I64));
	emitInst(s, raiserABC(RaiserOpcode.Conv, block + 1, compileExpr(s, second), RaiserConvClass.I64));
	return block;
}

// pop, shift, take, fill and splice of an array that holds its scalar structs in its own memory: an element is read at its address into a block before the array moves.
function compileBlockKernelCall(s: RaiserCompState, node: Node, native: string, arrReg: int32): int32 {
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	const element = getElementType(peelTransparentInstance(unwrapRef(md.object.nodeType!)));
	const kernel = arrayKernelOf(native);
	if (kernel == ArrayKernel.Pop || kernel == ArrayKernel.Shift) {
		const dest = allocFor(s, node.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadNil, dest, 0, 0));
		const len = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.ArrayLen, len, arrReg, 0));
		const toEnd = codeLen(s);
		emitInst(s, raiserABC(RaiserOpcode.BrEqI64Imm, len, immField(0), 0));
		const range = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word]);
		if (kernel == ArrayKernel.Pop) emitInst(s, raiserABC(RaiserOpcode.AddI64Imm, range, len, immField(-1)));
		else emitLoadConst(s, range, raiserInt(0));
		emitLoadConst(s, range + 1, raiserInt(1));
		const at = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.AddrElem, at, arrReg, range));
		const counted = countedStructOf(s, element) != null;
		const out = counted ? addressCountedToCell(s, at, element!, false) : emitPackedToLegacy(s, s.layouts, emitAddressToPacked(s, s.layouts, at, element!)).reg;
		emitInst(s, raiserABC(RaiserOpcode.ArraySplice, arrReg, 0, range));
		emitInst(s, raiserABC(RaiserOpcode.Move, dest, out, 0));
		patchJumpTo(s, toEnd, codeLen(s));
		return dest;
	}
	if (kernel == ArrayKernel.Take) {
		const at = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.Conv, at, compileExpr(s, d.arguments[0]), RaiserConvClass.I64));
		const address = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.AddrElem, address, arrReg, at));
		const taken = emitAddressToPacked(s, s.layouts, address, element);
		emitPackedToAddress(s, s.layouts, address, allocPackedValue(s, s.layouts, element), true);
		return isCountedBlock(s.funcMap.instantiation, taken.valueType) ? emitCountedBlockToCell(s, s.layouts, taken) : emitPackedToLegacy(s, s.layouts, taken).reg;
	}
	if (kernel == ArrayKernel.Fill) {
		const source = compileBlockArgument(s, d.arguments[0], element, false);
		emitInst(s, raiserABC(RaiserOpcode.ArrayFill, arrReg, emitAddressOfBlock(s, s.layouts, source), 0));
		return arrReg;
	}
	if (kernel == ArrayKernel.Reverse) {
		emitInst(s, raiserABC(RaiserOpcode.ArrayReverse, arrReg, 0, 0));
		return arrReg;
	}
	if (kernel == ArrayKernel.Concat) {
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.ArrayConcat, dest, arrReg, compileExpr(s, d.arguments[0])));
		return dest;
	}
	if (kernel == ArrayKernel.Slice) {
		const range = compileWordPair(s, d.arguments[0], d.arguments[1]);
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.ArraySliceCopy, dest, arrReg, range));
		return dest;
	}
	if (kernel == ArrayKernel.Splice) {
		emitInst(s, raiserABC(RaiserOpcode.ArraySplice, arrReg, 0, compileWordPair(s, d.arguments[0], d.arguments[1])));
		return arrReg;
	}
	if (kernel == ArrayKernel.Splice3) {
		const item = emitAddressOfBlock(s, s.layouts, compileBlockArgument(s, d.arguments[2], element, false));
		emitInst(s, raiserABC(RaiserOpcode.ArraySplice3, arrReg, item, compileWordPair(s, d.arguments[0], d.arguments[1])));
		return arrReg;
	}
	queueRaiserCompileError(s.funcMap, `'${native}' of an array of scalar structs is not supported by the Raiser bytecode compiler`, node.location.line, node.location.column);
	return emitTrapNil(s, `unsupported array operation ${native} on an array of scalar structs`);
}

function compileArrayKernelCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const native = memberCallSym(node)!.nativeName;
	const arrReg = compileExpr(s, (d.callee.data as MemberExprData).object);
	if (blockStrideOfArray(s, (d.callee.data as MemberExprData).object.nodeType) > 0) return compileBlockKernelCall(s, node, native, arrReg);
	const kernel = arrayKernelOf(native);
	if (kernel == ArrayKernel.Pop || kernel == ArrayKernel.Shift) {
		const dest = allocFor(s, node.nodeType);
		if (kernel == ArrayKernel.Pop) emitInst(s, raiserABC(RaiserOpcode.ArrayPop, dest, arrReg, 0));
		else emitInst(s, raiserABC(RaiserOpcode.ArrayShift, dest, arrReg, native == "&msStringArrayShift" ? 1 : 0));
		return dest;
	}
	if (kernel == ArrayKernel.Take) {
		const at = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.Conv, at, compileExpr(s, d.arguments[0]), RaiserConvClass.I64));
		const dest = allocFor(s, node.nodeType);
		emitInst(s, raiserABC(RaiserOpcode.LoadIndex, dest, arrReg, at));
		emitInst(s, raiserABC(RaiserOpcode.StoreIndex, arrReg, at, emitZeroValue(s, node.nodeType)));
		return dest;
	}
	if (kernel == ArrayKernel.Reverse) {
		emitInst(s, raiserABC(RaiserOpcode.ArrayReverse, arrReg, 0, 0));
		return arrReg;
	}
	if (kernel == ArrayKernel.Sort) {
		emitInst(s, raiserABC(RaiserOpcode.ArraySort, arrReg, 0, 0));
		return arrReg;
	}
	if (kernel == ArrayKernel.Fill) {
		emitInst(s, raiserABC(RaiserOpcode.ArrayFill, arrReg, compileExpr(s, d.arguments[0]), 0));
		return arrReg;
	}
	if (kernel == ArrayKernel.Concat) {
		const other = compileExpr(s, d.arguments[0]);
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.ArrayConcat, dest, arrReg, other));
		return dest;
	}
	if (kernel == ArrayKernel.Slice) {
		const range = compileWordPair(s, d.arguments[0], d.arguments[1]);
		const dest = allocRef(s);
		emitInst(s, raiserABC(RaiserOpcode.ArraySliceCopy, dest, arrReg, range));
		return dest;
	}
	if (kernel == ArrayKernel.Splice) {
		emitInst(s, raiserABC(RaiserOpcode.ArraySplice, arrReg, 0, compileWordPair(s, d.arguments[0], d.arguments[1])));
		return arrReg;
	}
	const item = compileExpr(s, d.arguments[2]);
	emitInst(s, raiserABC(RaiserOpcode.ArraySplice3, arrReg, item, compileWordPair(s, d.arguments[0], d.arguments[1])));
	return arrReg;
}

// A lowering that turns a value into text writes `.toString()` with no symbol; a checked call
// carries the one it resolved to, and only the universal builtin is the text of the receiver.
function isToStringCall(call: Node): boolean {
	const sym = memberCallSym(call);
	if (sym != null) return sym.builtinKind == BuiltinKind.ToStringMethod;
	const callee = (call.data as CallExprData).callee;
	return callee.kind == NodeKind.MemberExpr && (callee.data as MemberExprData).property == "toString";
}

export function isStrIndexReadCall(node: Node): boolean {
	const d = node.data as CallExprData;
	if (d.callee.kind != NodeKind.MemberExpr || d.callee.resolvedSym == null) return false;
	const nativeName = d.callee.resolvedSym.nativeName;
	return (nativeName == "msStringByteAt" || nativeName == "msStringCharCodeAt") && !node.flags.has(NodeFlag.ExtStatic) && d.arguments.length == 1
		&& hasStringType((d.callee.data as MemberExprData).object);
}

function isInterceptedCall(s: RaiserCompState, node: Node): boolean {
	const d = node.data as CallExprData;
	return isArrayPush(node)
		|| (isArraySetLengthCall(node) && d.arguments.length == 1)
		|| isArrayKernelCall(node)
		|| (isToStringCall(node) && d.arguments.length == 0)
		|| (isStringMethod(s, node, "msStringCharAt") && d.arguments.length == 1)
		|| (isStringMethod(s, node, "msStringSlice") && d.arguments.length == 2)
		|| isStrIndexReadCall(node);
}

export function unservedCallReason(s: RaiserCompState, node: Node): string {
	const d = node.data as CallExprData;
	if (isInterceptedCall(s, node)) return "";
	if (isToStringCall(node)) return "toString with an argument";
	if (callBuiltinKind(node) != BuiltinKind.None) return "";
	const sym = d.callee.resolvedSym;
	if (sym == null || (d.callee.kind != NodeKind.Identifier && d.callee.kind != NodeKind.MemberExpr)) return "";
	if (ownershipRow(sym) != 0) return "";
	const hostName = runtimeHostName(s.funcMap.routines, sym);
	if (hostName != "" && hostName == sym.nativeName && lookupHostIn(s.funcMap.routines, sym.nativeName) == null) return `extern ${sym.nativeName}`;
	return "";
}

function compileToStringCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	return compileTextOf(s, md.object);
}

function compileTextOf(s: RaiserCompState, obj: Node): int32 {
	const objReg = compileStringPart(s, obj);
	const emptyReg = allocRef(s);
	emitLoadConst(s, emptyReg, raiserConstString(""));
	const dest = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.ConcatStr, dest, objReg, emptyReg));
	releaseStringPart(s, obj, objReg);
	return dest;
}

function compileArrayPushCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	const arrReg = compileExpr(s, md.object);
	const pushed = blockStrideOfArray(s, md.object.nodeType) > 0 ? getElementType(peelTransparentInstance(unwrapRef(md.object.nodeType!))) : null;
	for (let i = 0; i < d.arguments.length; i = i + 1) {
		if (pushed != null) {
			pushBlockElement(s, arrReg, d.arguments[i], pushed);
			continue;
		}
		const valReg = compileExpr(s, d.arguments[i]);
		emitInst(s, raiserABC(RaiserOpcode.ArrayPush, arrReg, valReg, 0));
	}
	return arrReg;
}

function compileArraySetLenCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	const arrReg = compileExpr(s, md.object);
	const count = allocWord(s);
	emitInst(s, raiserABC(RaiserOpcode.Conv, count, compileExpr(s, d.arguments[0]), RaiserConvClass.I64));
	emitInst(s, raiserABC(RaiserOpcode.ArraySetLen, arrReg, count, 0));
	return arrReg;
}

function compileExitCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const codeReg = allocWord(s);
	if (d.arguments.length == 0) {
		emitLoadConst(s, codeReg, raiserInt(0));
	} else {
		emitInst(s, raiserABC(RaiserOpcode.Conv, codeReg, compileExpr(s, d.arguments[0]), RaiserConvClass.I32));
	}
	// b=1 marks the halt abrupt: it skips the strand drain, the way
	// process.exit bypasses msDrainUntilIdle on C.
	emitInst(s, raiserABC(RaiserOpcode.Halt, codeReg, 1, 0));
	return codeReg;
}

function compileMapFatalCall(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const head = allocRef(s);
	emitLoadConst(s, head, raiserConstString("fatal error: "));
	const text = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.ConcatStr, text, head, compileExpr(s, d.arguments[0])));
	const newline = allocRef(s);
	emitLoadConst(s, newline, raiserConstString("\n"));
	emitInst(s, raiserABC(RaiserOpcode.ConcatStr, text, text, newline));
	const written = allocBlock(s, [RaiserRegClass.Ref, RaiserRegClass.Ref]);
	const arg = written + 1;
	emitInst(s, raiserABC(RaiserOpcode.Move, arg, text, 0));
	emitInst(s, raiserABC(RaiserOpcode.CallHost, written, addConst(s, raiserConstString("msWriteStderr")), 1));
	const code = allocWord(s);
	emitLoadConst(s, code, raiserInt(2));
	emitInst(s, raiserABC(RaiserOpcode.Halt, code, 1, 0));
	return code;
}

// spawn/waitFor/Promise.resolve carry @builtin on the extern; the kind lands
// on the CallExpr for free functions and on the callee for the static method.
function combineOf(builtinKind: BuiltinKind): int32 {
	return match (builtinKind) {
		BuiltinKind.PromiseAll => RaiserCombine.All as int32,
		BuiltinKind.PromiseRace => RaiserCombine.Race as int32,
		BuiltinKind.PromiseAny => RaiserCombine.Any as int32,
		BuiltinKind.PromiseAllSettled => RaiserCombine.AllSettled as int32,
		_ => -1,
	};
}

function failTakesTheReason(callee: Symbol | null, asyncKind: BuiltinKind): boolean {
	return asyncKind == BuiltinKind.PromiseFail && (callee == null || callee.builtinKind != BuiltinKind.PromiseFail);
}

function settleValueIsSunk(callee: Symbol | null): boolean {
	if (callee == null || callee.symbolType == null || callee.symbolType.typeChildren.length < 2) return false;
	return callee.symbolType.typeChildren[1].kind == TypeKind.Sink;
}

function runtimeBuiltinKind(n: string): BuiltinKind {
	if (n == "msFutureCreate") return BuiltinKind.PromisePending;
	if (n == "msFutureComplete" || n == "msFutureCompleteT" || n == "msFutureCompleteVoid") return BuiltinKind.PromiseSettle;
	if (n == "msFutureFail") return BuiltinKind.PromiseFail;
	if (n == "msOrcCollect") return BuiltinKind.CollectCycles;
	return BuiltinKind.None;
}

function futureReadMode(node: Node): int32 {
	const callee = (node.data as CallExprData).callee.resolvedSym;
	if (callee == null || callee.builtinKind != BuiltinKind.None || (node.resolvedSym != null && node.resolvedSym.builtinKind != BuiltinKind.None)) return -1;
	const n = callee.nativeName;
	if (n.startsWith("msFutureRead")) return 0;
	if (n == "msFutureCheckErr") return 1;
	if (n == "msFutureFinished") return 2;
	if (n == "msFutureTakeRaw") return 3;
	return -1;
}

function callBuiltinKind(node: Node): BuiltinKind {
	if (node.resolvedSym != null && node.resolvedSym.builtinKind != BuiltinKind.None) return node.resolvedSym.builtinKind;
	const callee = (node.data as CallExprData).callee.resolvedSym;
	if (callee == null) return BuiltinKind.None;
	return callee.builtinKind != BuiltinKind.None ? callee.builtinKind : runtimeBuiltinKind(callee.nativeName);
}

// --- String method detection + compilation ---

function isStringMethod(s: RaiserCompState, call: Node, nativeName: string): boolean {
	const sym = memberCallSym(call);
	return sym != null && (sym.nativeName == nativeName || isRuntimeProcSym(sym, nativeName)) && exprIsString(s, ((call.data as CallExprData).callee.data as MemberExprData).object);
}

function hasStringType(node: Node): boolean {
	return node.nodeType != null && literalBase(brandBase(node.nodeType) ?? node.nodeType).kind == TypeKind.String;
}

function compileStrIndexRead(s: RaiserCompState, node: Node, op: RaiserOpcode): int32 {
	const loaded = s.loopReadNodes.indexOf(node);
	if (loaded >= 0) return s.loopReadRegs[loaded];
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	const strReg = compileExpr(s, md.object);
	if (op == RaiserOpcode.StrCharCodeAt && immLiteral(d.arguments[0]) && classOfReg(s, strReg) == RaiserRegClass.Ref) {
		const at = allocWord(s);
		emitInst(s, raiserABC(RaiserOpcode.StrCharCodeAtImm, at, strReg, immField(immLiteralValue(d.arguments[0]))));
		return at;
	}
	const idxReg = compileExpr(s, d.arguments[0]);
	if (classOfReg(s, strReg) != RaiserRegClass.Ref || classOfReg(s, idxReg) != RaiserRegClass.Word) {
		throw new Error(`internal: ${opName(op)} reads a ${classOfReg(s, strReg)} receiver and a ${classOfReg(s, idxReg)} index, not a Ref string and a Word index`);
	}
	const dest = allocWord(s);
	emitInst(s, raiserABC(op, dest, strReg, idxReg));
	return dest;
}

function compileStrCharAt(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	const strReg = compileExpr(s, md.object);
	const idxReg = compileExpr(s, d.arguments[0]);
	const dest = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.StrCharAt, dest, strReg, idxReg));
	return dest;
}

function compileStrSlice(s: RaiserCompState, node: Node): int32 {
	const d = node.data as CallExprData;
	const md = d.callee.data as MemberExprData;
	const strReg = compileExpr(s, md.object);
	// Start and end must be contiguous: C and C+1
	const startReg = compileExpr(s, d.arguments[0]);
	const endReg = compileExpr(s, d.arguments[1]);
	// Ensure contiguous layout: move to adjacent registers if needed
	const slotStart = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word]);
	const slotEnd = slotStart + 1;
	if (startReg != slotStart) {
		emitInst(s, raiserABC(RaiserOpcode.Move, slotStart, startReg, 0));
	}
	if (endReg != slotEnd) {
		emitInst(s, raiserABC(RaiserOpcode.Move, slotEnd, endReg, 0));
	}
	const dest = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.StrSlice, dest, strReg, slotStart));
	return dest;
}

function compileStrSliceEq(s: RaiserCompState, args: Node[]): int32 {
	const text = compileExpr(s, args[0]);
	const start = compileExpr(s, args[1]);
	const end = compileExpr(s, args[2]);
	const other = compileExpr(s, args[3]);
	const texts = allocBlock(s, [RaiserRegClass.Ref, RaiserRegClass.Ref]);
	const range = allocBlock(s, [RaiserRegClass.Word, RaiserRegClass.Word]);
	const from: int32[] = [text, other, start, end];
	const into: int32[] = [texts, texts + 1, range, range + 1];
	for (let i = 0; i < 4; i += 1) {
		if (from[i] != into[i]) emitInst(s, raiserABC(RaiserOpcode.Move, into[i], from[i], 0));
	}
	const dest = allocBool(s);
	emitInst(s, raiserABC(RaiserOpcode.StrSliceEq, dest, texts, range));
	return dest;
}

// Coerce each argument (ConcatStr with "") and space-join them into one line (C/JS parity).
function compileEchoLine(s: RaiserCompState, args: Node[]): int32 {
	const spaceReg = allocRef(s);
	emitLoadConst(s, spaceReg, raiserConstString(" "));
	const emptyReg = allocRef(s);
	emitLoadConst(s, emptyReg, raiserConstString(""));
	const acc = allocRef(s);
	if (args.length == 0) {
		emitInst(s, raiserABC(RaiserOpcode.Move, acc, emptyReg, 0));
		return acc;
	}
	const firstReg = compileStringPart(s, args[0]);
	emitInst(s, raiserABC(RaiserOpcode.ConcatStr, acc, firstReg, emptyReg));
	releaseStringPart(s, args[0], firstReg);
	for (let i = 1; i < args.length; i = i + 1) {
		emitInst(s, raiserABC(RaiserOpcode.ConcatStr, acc, acc, spaceReg));
		const argReg = compileStringPart(s, args[i]);
		emitInst(s, raiserABC(RaiserOpcode.ConcatStr, acc, acc, argReg));
		releaseStringPart(s, args[i], argReg);
	}
	return acc;
}

function echoNative(call: Node): string {
	const sym = memberCallSym(call);
	return sym != null && sym.builtinKind == BuiltinKind.Echo ? sym.nativeName : "";
}

// --- Class instances ---

export function emitsRoutine(decl: Node, flags: string): boolean {
	const sym = decl.resolvedSym;
	if (sym != null && (hasFlag(sym, SymbolFlag.OverloadSig) || hasFlag(sym, SymbolFlag.Borrow))) return false;
	return !isGenericFn(flags) && (decl.nodeType == null || !hasGenericParams(decl.nodeType));
}

export function classTypeOperand(s: RaiserCompState, className: string, classSym: Symbol | null): int32 {
	if (classSym == null) return 0;
	const chain: string[] = [raiserClassKey(classSym)];
	let up = classParentOf(classSym.symbolType);
	while (up != null && classTargetKey(up) != "") {
		if (chain.length == 64) throw new Error(`internal: the class chain of '${className}' is deeper than 64`);
		chain.push(classTargetKey(up));
		up = classParentOf(up);
	}
	const display: int64[] = [];
	for (let i = chain.length - 1; i >= 0; i -= 1) display.push(raiserClassId(s, chain[i]));
	const decl = classDeclNodeOf(classSym);
	const shown = decl != null && decl.kind == NodeKind.ClassDecl && (decl.data as ClassDeclData).classDisplayName != "" ? (decl.data as ClassDeclData).classDisplayName : typeDisplayName(unwrapRef(classSym.symbolType));
	const slotKinds = slotKindsOf(s, classSym.symbolType);
	const classType = createClassType(shown, chain.length - 1, display, layoutOf(classSym.symbolType), slotKinds);
	const placement = slotPlacementOf(s, classSym.symbolType, slotKinds);
	if (placement != null) setClassPlacement(classType, placement, placedMaybeValues(s, classSym.symbolType, placement));
	let ancestor = classParentOf(classSym.symbolType);
	while (ancestor != null && classTargetKey(ancestor) != "") {
		const inherited = layoutOf(ancestor);
		const own = layoutOf(classSym.symbolType);
		for (let i = 0; i < inherited.length; i += 1) {
			if (own[i] != inherited[i] || slotPlaceOf(s, ancestor, i) != slotPlaceOf(s, classSym.symbolType, i) || isInlineSlot(s, ancestor, i) != isInlineSlot(s, classSym.symbolType, i)) throw new Error(`internal: class '${shown}' holds '${inherited[i]}' at a different slot or placement than its base, which a field read through the base type relies on`);
		}
		ancestor = classParentOf(ancestor);
	}
	const cyclic = slotCyclicOf(s, classSym.symbolType);
	for (let i = 0; i < cyclic.length && i < classType.cyclic.length; i += 1) classType.cyclic[i] = cyclic[i];
	const uncounted = slotUncountedOf(classSym.symbolType);
	for (let i = 0; i < uncounted.length && i < classType.uncounted.length; i += 1) classType.uncounted[i] = uncounted[i];
	const destroyOp = getOpByKey(unwrapRef(classSym.symbolType), AttachedOp.AttachedDestructor);
	if (destroyOp != null && !isMetaWireSym(classSym)) classType.destroyFn = resolveRoutine(s, destroyOp);
	const traceOp = getOpByKey(unwrapRef(classSym.symbolType), AttachedOp.AttachedTrace);
	classType.ownedCycle = traceOp != null && hasFlag(traceOp, SymbolFlag.OwnedCycle);
	s.classTypes.push(classType);
	return s.classTypes.length;
}

function classPackedKey(s: RaiserCompState, t: Type | null, key: string): int64 {
	let up = classParentOf(t != null && t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : t);
	let depth = 0;
	while (up != null && classTargetKey(up) != "") {
		depth += 1;
		if (depth == 64) throw new Error(`internal: the class chain of '${key}' is deeper than 64`);
		up = classParentOf(up);
	}
	return raiserClassId(s, key) * 64 + depth;
}

// The operand InstanceOf and ObjConv carry: the id of the class `t` names and its depth, packed.
export function classTargetOperand(s: RaiserCompState, t: Type | null, key: string): int32 {
	return addConst(s, raiserInt(classPackedKey(s, t, key)));
}

function literalObjectType(t: Type | null): Type | null {
	return t != null && t.kind == TypeKind.Ref ? t.typeReturn : t;
}

function literalClass(s: RaiserCompState, t: Type | null): Symbol | null {
	const bare = literalObjectType(t);
	if (runtimeClassSym(bare) == null) return null;
	const sym = classSymOfType(bare);
	return sym != null ? placedInstanceOf(placedInstances(s.funcMap.instantiation), sym) : null;
}

function emitObjectShell(s: RaiserCompState, dest: int32, t: Type | null): void {
	const classSym = literalClass(s, t);
	const decl = classSym != null ? classDeclNodeOf(classSym) : null;
	const className = decl != null && decl.kind == NodeKind.ClassDecl ? (decl.data as ClassDeclData).className : "";
	const shape = classSym != null ? classTypeOperand(s, className != "" ? className : classSym.name, classSym) : structShapeOperand(s, t, t, layoutOf(t), slotKindsOf(s, t));
	emitInst(s, raiserABC(RaiserOpcode.NewObject, dest, shape, 0));
}
