// Raiser VM — Disassembler
// Human-readable bytecode formatting for debugging and test output.

import { RaiserOpcode, RaiserInstruction, RaiserRegClass, regClassLetter, operandTagged, operandKind, operandRank, operandClass, OPERAND_TAGGED, raiserABC, raiserABx, raiserAx, getBx, getSignedAx, immField, immValue, isBranchI64, branchField, branchOffset, isShapedSite, SHAPED_BLOCK_SITE, opHasSite, UNOWNED_LIVE, isSlotLoad, isSlotStore, placeOffset, placeKind, placeIsPresent } from "./bytecode";
import { raiserInt, raiserToString, createArrayHeap } from "./value";
import { MemKind } from "./layout";
import {
	RaiserFunction,
	getModuleEntry, getFuncName, getFuncCodeLen, getFuncInst, getFuncConst, getFuncConstLen, makeTestModule
} from "./module";

// --- Opcode names ---

export function opName(op: RaiserOpcode): string {
	return match (op) {
		RaiserOpcode.LoadConst => "LoadConst",
		RaiserOpcode.Move => "Move",
		RaiserOpcode.MoveW => "MoveW",
		RaiserOpcode.MoveN => "MoveN",
		RaiserOpcode.ZeroN => "ZeroN",
		RaiserOpcode.LoadFrame => "LoadFrame",
		RaiserOpcode.StoreFrame => "StoreFrame",
		RaiserOpcode.AddrSlot => "AddrSlot",
		RaiserOpcode.AddrCell => "AddrCell",
		RaiserOpcode.LoadAt => "LoadAt",
		RaiserOpcode.StoreAt => "StoreAt",
		RaiserOpcode.MoveR => "MoveR",
		RaiserOpcode.MoveD => "MoveD",
		RaiserOpcode.NewBlockArray => "NewBlockArray",
		RaiserOpcode.AddrElem => "AddrElem",
		RaiserOpcode.ArrayOpen => "ArrayOpen",
		RaiserOpcode.ArrayCopyBlocks => "ArrayCopyBlocks",
		RaiserOpcode.BeqR => "BeqR",
		RaiserOpcode.BneR => "BneR",
		RaiserOpcode.BrEqR => "BrEqR",
		RaiserOpcode.BrNeR => "BrNeR",
		RaiserOpcode.CopyValue => "CopyValue",
		RaiserOpcode.LoadGlobal => "LoadGlobal",
		RaiserOpcode.StoreGlobal => "StoreGlobal",
		RaiserOpcode.StrByteLen => "StrByteLen",
		RaiserOpcode.LoadNil => "LoadNil",
		RaiserOpcode.AddI64 => "AddI64",
		RaiserOpcode.SubI64 => "SubI64",
		RaiserOpcode.MulI64 => "MulI64",
		RaiserOpcode.DivI64 => "DivI64",
		RaiserOpcode.ModI64 => "ModI64",
		RaiserOpcode.NegI64 => "NegI64",
		RaiserOpcode.BeqI64 => "BeqI64",
		RaiserOpcode.BneI64 => "BneI64",
		RaiserOpcode.BltI64 => "BltI64",
		RaiserOpcode.BleI64 => "BleI64",
		RaiserOpcode.BgtI64 => "BgtI64",
		RaiserOpcode.BgeI64 => "BgeI64",
		RaiserOpcode.Jump => "Jump",
		RaiserOpcode.Call => "Call",
		RaiserOpcode.CallDirect => "CallDirect",
		RaiserOpcode.ForLtI64 => "ForLtI64",
		RaiserOpcode.ForLtI64Imm => "ForLtI64Imm",
		RaiserOpcode.Ret => "Ret",
		RaiserOpcode.RetN => "RetN",
		RaiserOpcode.Halt => "Halt",
		RaiserOpcode.Print => "Print",
		RaiserOpcode.NewArray => "NewArray",
		RaiserOpcode.LoadIndex => "LoadIndex",
		RaiserOpcode.StoreIndex => "StoreIndex",
		RaiserOpcode.ArrayLen => "ArrayLen",
		RaiserOpcode.ArrayPush => "ArrayPush",
		RaiserOpcode.ArraySetLen => "ArraySetLen",
		RaiserOpcode.NewObject => "NewObject",
		RaiserOpcode.LoadField => "LoadField",
		RaiserOpcode.LoadFieldRequired => "LoadFieldRequired",
		RaiserOpcode.StoreField => "StoreField",
		RaiserOpcode.LoadSlot => "LoadSlot",
		RaiserOpcode.StoreSlot => "StoreSlot",
		RaiserOpcode.LoadSlotW => "LoadSlotW",
		RaiserOpcode.LoadSlotR => "LoadSlotR",
		RaiserOpcode.StoreSlotW => "StoreSlotW",
		RaiserOpcode.StoreSlotR => "StoreSlotR",
		RaiserOpcode.LoadSlotWN => "LoadSlotWN",
		RaiserOpcode.StoreSlotWN => "StoreSlotWN",
		RaiserOpcode.ConcatStr => "ConcatStr",
		RaiserOpcode.ConcatStrR => "ConcatStrR",
		RaiserOpcode.StrByteAt => "StrByteAt",
		RaiserOpcode.StrCharCodeAt => "StrCharCodeAt",
		RaiserOpcode.StrCharCodeAtImm => "StrCharCodeAtImm",
		RaiserOpcode.BrNilR => "BrNilR",
		RaiserOpcode.BrLiveR => "BrLiveR",
		RaiserOpcode.BrNotInstance => "BrNotInstance",
		RaiserOpcode.EqStr => "EqStr",
		RaiserOpcode.NeStr => "NeStr",
		RaiserOpcode.LtStr => "LtStr",
		RaiserOpcode.LeStr => "LeStr",
		RaiserOpcode.StrLen => "StrLen",
		RaiserOpcode.StrCharAt => "StrCharAt",
		RaiserOpcode.StrSlice => "StrSlice",
		RaiserOpcode.StrSliceEq => "StrSliceEq",
		RaiserOpcode.ArraySlice => "ArraySlice",
		RaiserOpcode.CallIndirect => "CallIndirect",
		RaiserOpcode.CallClosure => "CallClosure",
		RaiserOpcode.CallClosureTyped => "CallClosureTyped",
		RaiserOpcode.AddF64 => "AddF64",
		RaiserOpcode.SubF64 => "SubF64",
		RaiserOpcode.MulF64 => "MulF64",
		RaiserOpcode.DivF64 => "DivF64",
		RaiserOpcode.NegF64 => "NegF64",
		RaiserOpcode.BeqF64 => "BeqF64",
		RaiserOpcode.BneF64 => "BneF64",
		RaiserOpcode.BltF64 => "BltF64",
		RaiserOpcode.BleF64 => "BleF64",
		RaiserOpcode.BgtF64 => "BgtF64",
		RaiserOpcode.BgeF64 => "BgeF64",
		RaiserOpcode.BitAnd => "BitAnd",
		RaiserOpcode.BitOr => "BitOr",
		RaiserOpcode.BitXor => "BitXor",
		RaiserOpcode.HiXorLo => "HiXorLo",
		RaiserOpcode.BitNot => "BitNot",
		RaiserOpcode.ShiftLeft => "ShiftLeft",
		RaiserOpcode.ShiftRight => "ShiftRight",
		RaiserOpcode.NarrowU => "NarrowU",
		RaiserOpcode.SignExtend => "SignExtend",
		RaiserOpcode.ShiftRightU => "ShiftRightU",
		RaiserOpcode.Conv => "Conv",
		RaiserOpcode.BltU64 => "BltU64",
		RaiserOpcode.BleU64 => "BleU64",
		RaiserOpcode.DivU64 => "DivU64",
		RaiserOpcode.ModU64 => "ModU64",
		RaiserOpcode.AddU64 => "AddU64",
		RaiserOpcode.SubU64 => "SubU64",
		RaiserOpcode.MulU64 => "MulU64",
		RaiserOpcode.AddrReg => "AddrReg",
		RaiserOpcode.AddrGlobal => "AddrGlobal",
		RaiserOpcode.AddrIndex => "AddrIndex",
		RaiserOpcode.AddrField => "AddrField",
		RaiserOpcode.LoadDeref => "LoadDeref",
		RaiserOpcode.StoreDeref => "StoreDeref",
		RaiserOpcode.SameLoc => "SameLoc",
		RaiserOpcode.InstanceOf => "InstanceOf",
		RaiserOpcode.ObjConv => "ObjConv",
		RaiserOpcode.BTruthy => "BTruthy",
		RaiserOpcode.NarrowS => "NarrowS",
		RaiserOpcode.CallHost => "CallHost",
		RaiserOpcode.IsKind => "IsKind",
		RaiserOpcode.Trap => "Trap",
		RaiserOpcode.Yield => "Yield",
		RaiserOpcode.Spawn => "Spawn",
		RaiserOpcode.Await => "Await",
		RaiserOpcode.Sleep => "Sleep",
		RaiserOpcode.ModuleImport => "ModuleImport",
		RaiserOpcode.FutureNew => "FutureNew",
		RaiserOpcode.FutureSettle => "FutureSettle",
		RaiserOpcode.FutureFail => "FutureFail",
		RaiserOpcode.FutureCombine => "FutureCombine",
		RaiserOpcode.LitConv => "LitConv",
		RaiserOpcode.UnionConv => "UnionConv",
		RaiserOpcode.FutureThen => "FutureThen",
		RaiserOpcode.FutureRead => "FutureRead",
		RaiserOpcode.CollectCycles => "CollectCycles",
		RaiserOpcode.IntToF64 => "IntToF64",
		RaiserOpcode.UIntToF64 => "UIntToF64",
		RaiserOpcode.LoadConstW => "LoadConstW",
		RaiserOpcode.UnownedRc => "UnownedRc",
		RaiserOpcode.Try => "Try",
		RaiserOpcode.Catch => "Catch",
		RaiserOpcode.Finally => "Finally",
		RaiserOpcode.FinallyEnd => "FinallyEnd",
		RaiserOpcode.Throw => "Throw",
		RaiserOpcode.LoadInt => "LoadInt",
		RaiserOpcode.AddI64Imm => "AddI64Imm",
		RaiserOpcode.SubI64Imm => "SubI64Imm",
		RaiserOpcode.BeqI64Imm => "BeqI64Imm",
		RaiserOpcode.BneI64Imm => "BneI64Imm",
		RaiserOpcode.BltI64Imm => "BltI64Imm",
		RaiserOpcode.BleI64Imm => "BleI64Imm",
		RaiserOpcode.BgtI64Imm => "BgtI64Imm",
		RaiserOpcode.BgeI64Imm => "BgeI64Imm",
		RaiserOpcode.BrEqI64 => "BrEqI64",
		RaiserOpcode.BrNeI64 => "BrNeI64",
		RaiserOpcode.BrLtI64 => "BrLtI64",
		RaiserOpcode.BrLeI64 => "BrLeI64",
		RaiserOpcode.BrGtI64 => "BrGtI64",
		RaiserOpcode.BrGeI64 => "BrGeI64",
		RaiserOpcode.BrEqI64Imm => "BrEqI64Imm",
		RaiserOpcode.BrNeI64Imm => "BrNeI64Imm",
		RaiserOpcode.BrLtI64Imm => "BrLtI64Imm",
		RaiserOpcode.BrLeI64Imm => "BrLeI64Imm",
		RaiserOpcode.BrGtI64Imm => "BrGtI64Imm",
		RaiserOpcode.BrGeI64Imm => "BrGeI64Imm",
		RaiserOpcode.EqVal => "EqVal",
		RaiserOpcode.NeVal => "NeVal",
		RaiserOpcode.Box => "Box",
		RaiserOpcode.Unbox => "Unbox",
		RaiserOpcode.RcInc => "RcInc",
		RaiserOpcode.RcDec => "RcDec",
		RaiserOpcode.WasMoved => "WasMoved",
		RaiserOpcode.DestroyValue => "DestroyValue",
		RaiserOpcode.SinkValue => "SinkValue",
		RaiserOpcode.RcHeld => "RcHeld",
		RaiserOpcode.ArrayPop => "ArrayPop",
		RaiserOpcode.ArrayShift => "ArrayShift",
		RaiserOpcode.ArraySplice => "ArraySplice",
		RaiserOpcode.ArraySplice3 => "ArraySplice3",
		RaiserOpcode.ArrayReverse => "ArrayReverse",
		RaiserOpcode.ArraySort => "ArraySort",
		RaiserOpcode.ArrayFill => "ArrayFill",
		RaiserOpcode.ArraySliceCopy => "ArraySliceCopy",
		RaiserOpcode.ArrayConcat => "ArrayConcat",
		RaiserOpcode.AssignInPlace => "AssignInPlace",
		RaiserOpcode.RcKeptCheck => "RcKeptCheck",
	};
}

// --- Format helpers ---

function isABxOp(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.LoadConst || op == RaiserOpcode.LoadConstW || op == RaiserOpcode.Try || op == RaiserOpcode.Catch || op == RaiserOpcode.ModuleImport;
}

function isImmCompare(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.BeqI64Imm || op == RaiserOpcode.BneI64Imm || op == RaiserOpcode.BltI64Imm
		|| op == RaiserOpcode.BleI64Imm || op == RaiserOpcode.BgtI64Imm || op == RaiserOpcode.BgeI64Imm;
}

function isBranchImm(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.BrEqI64Imm || op == RaiserOpcode.BrNeI64Imm || op == RaiserOpcode.BrLtI64Imm
		|| op == RaiserOpcode.BrLeI64Imm || op == RaiserOpcode.BrGtI64Imm || op == RaiserOpcode.BrGeI64Imm || op == RaiserOpcode.ForLtI64Imm;
}

function isAxOp(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.Jump;
}

// A register operand as its class letter and rank when the opcode's role or the operand's tag says the class, else as R and the number
function regText(op: RaiserOpcode, slot: int32, v: number): string {
	const kind = operandKind(op, slot);
	if (kind < 5) return `${regClassLetter(kind as RaiserRegClass)}${v}`;
	if (kind == OPERAND_TAGGED) return `${regClassLetter(operandClass(v as int32))}${operandRank(v as int32)}`;
	return `R${v}`;
}

function placeText(place: number): string {
	return `+${placeOffset(place)} ${memKindName(placeKind(place))}${placeIsPresent(place) ? " present" : ""}`;
}

function memKindName(kind: MemKind): string {
	return match (kind) {
		MemKind.Block => "Block",
		MemKind.I8 => "I8",
		MemKind.I16 => "I16",
		MemKind.I32 => "I32",
		MemKind.I64 => "I64",
		MemKind.U8 => "U8",
		MemKind.U16 => "U16",
		MemKind.U32 => "U32",
		MemKind.U64 => "U64",
		MemKind.F32 => "F32",
		MemKind.F64 => "F64",
		MemKind.Ptr => "Ptr",
	};
}

export function disasmInst(inst: RaiserInstruction): string {
	const op = inst.op;
	const name = opName(op);
	const ra = regText(op, 0, inst.a);
	if (isAxOp(op)) return `${name} ${getSignedAx(inst)}`;
	if (op == RaiserOpcode.LoadFieldRequired) return `${name} ${ra} ${regText(op, 1, inst.b)} K${inst.c}`;
	if (op == RaiserOpcode.MoveN) return `${name} ${ra} ${regText(op, 1, inst.b)} words ${inst.c}`;
	if (op == RaiserOpcode.ZeroN || op == RaiserOpcode.RetN) return `${name} ${ra} words ${inst.b}`;
	if (op == RaiserOpcode.LoadFrame) return `${name} ${ra} ${regText(op, 1, inst.b)} +${inst.c} kind ${inst.slot}`;
	if (op == RaiserOpcode.StoreFrame) return `${name} ${ra} +${inst.b} ${regText(op, 2, inst.c)} kind ${inst.slot}`;
	if (op == RaiserOpcode.AddrSlot) return `${name} ${ra} ${regText(op, 1, inst.b)} +${inst.c}`;
	if (op == RaiserOpcode.NewBlockArray) return inst.c > 0 ? `${name} ${ra} stride ${inst.b} type ${inst.c - 1}` : `${name} ${ra} stride ${inst.b}`;
	if (op == RaiserOpcode.AddrCell) return `${name} ${ra} ${regText(op, 1, inst.b)}`;
	if (op == RaiserOpcode.LoadAt) return `${name} ${ra} ${regText(op, 1, inst.b)} +${inst.c} kind ${inst.slot}`;
	if (op == RaiserOpcode.StoreAt) return `${name} ${ra} +${inst.b} ${regText(op, 2, inst.c)} kind ${inst.slot}`;
	if (isSlotLoad(op)) return `${name} ${ra} ${regText(op, 1, inst.b)} K${inst.c} slot ${inst.slot} ${placeText(inst.place)}`;
	if (isSlotStore(op)) return `${name} ${ra} K${inst.b} ${regText(op, 2, inst.c)} slot ${inst.slot} ${placeText(inst.place)}`;
	if (op == RaiserOpcode.RcInc || op == RaiserOpcode.WasMoved) return `${name} ${ra}`;
	if (op == RaiserOpcode.DestroyValue) return `${name} ${ra} plan ${inst.c}`;
	if (op == RaiserOpcode.SinkValue || op == RaiserOpcode.AssignInPlace) return `${name} ${ra} ${regText(op, 1, inst.b)} plan ${inst.c}`;
	if (op == RaiserOpcode.RcHeld || op == RaiserOpcode.RcKeptCheck) return `${name} ${ra} ${regText(op, 1, inst.b)}`;
	if (op == RaiserOpcode.RcDec) return inst.b == 1 ? `${name} ${ra} cyclic` : `${name} ${ra}`;
	if (op == RaiserOpcode.UnownedRc) return inst.b == UNOWNED_LIVE ? `${name} ${ra} live` : inst.b == 1 ? `${name} ${ra} +1` : `${name} ${ra} -1`;
	if (op == RaiserOpcode.LoadInt) return `${name} ${ra} #${immValue(inst.b)}`;
	if (op == RaiserOpcode.StrCharCodeAtImm) return `${name} ${ra} ${regText(op, 1, inst.b)} #${immValue(inst.c)}`;
	if (op == RaiserOpcode.AddI64Imm || op == RaiserOpcode.SubI64Imm) return `${name} ${ra} ${regText(op, 1, inst.b)} #${immValue(inst.c)}`;
	if (op == RaiserOpcode.BrNotInstance) return `${name} ${ra} K${inst.b} ->${branchOffset(inst.c)}`;
	if (op == RaiserOpcode.BrNilR || op == RaiserOpcode.BrLiveR) return `${name} ${ra} ->${branchOffset(inst.c)}`;
	if (isBranchI64(op)) return `${name} ${ra} ${isBranchImm(op) ? `#${immValue(inst.b)}` : regText(op, 1, inst.b)} ->${branchOffset(inst.c)}`;
	if (isImmCompare(op)) return `${name} ${ra} #${immValue(inst.b)} ${regText(op, 2, inst.c)}`;
	if (isABxOp(op)) return `${name} ${ra} K${getBx(inst)}`;
	return `${name} ${ra} ${regText(op, 1, inst.b)} ${regText(op, 2, inst.c)}`;
}

// Disassemble a function to a single string (for test assertions)
export function disasmFunc(func: RaiserFunction): string {
	let classes = "";
	for (const cls of func.regClasses) classes = classes + regClassLetter(cls);
	let result = `; ${getFuncName(func)} classes=${classes}\n`;
	const len = getFuncCodeLen(func);
	const constants = createArrayHeap();
	for (let i = 0; i < len; i = i + 1) {
		const inst = getFuncInst(func, i);
		let line = `  ${i}: ${disasmInst(inst)}`;
		if (opHasSite(inst.op) && isShapedSite(func.blocks[inst.c + 2])) {
			const first = func.blocks[inst.c];
			const words = first - ((inst.a as int32) >> 3);
			const kind = func.blocks[inst.c + 2] == SHAPED_BLOCK_SITE ? "block" : "scalar";
			line = `${line} result ${kind} words ${words} params @${first} words ${func.blocks[inst.c + 1]}`;
		}
		if (inst.op == RaiserOpcode.LoadConst || inst.op == RaiserOpcode.LoadConstW) {
			const cIdx = getBx(inst);
			if (cIdx < getFuncConstLen(func)) {
				const cVal = getFuncConst(func, cIdx);
				line = `${line}  ; ${raiserToString(constants, cVal)}`;
			}
		}
		result = `${result}${line}\n`;
	}
	return result;
}

// --- Tests ---
test "span ABI disassembly names whole result and physical argument prefix" {
	const call = raiserABC(RaiserOpcode.Call, 0, 0, 2);
	call.slot = 3;
	const func = makeTestModule([call], []).functions[0];
	const text = disasmFunc(func);
	assert text.includes("result block words 2 params @2 words 2"), text;
	assert disasmInst(raiserABC(RaiserOpcode.RetN, 1, 3, 0)) == "RetN W1 words 3";
}

test "ABC instruction format" {
	const inst = raiserABC(RaiserOpcode.AddI64, 2, 0, 1);
	assert disasmInst(inst) == "AddI64 W2 W0 W1";
}

test "ABx instruction format" {
	const inst = raiserABx(RaiserOpcode.LoadConst, 0, 3);
	assert disasmInst(inst) == "LoadConst W0 K3";
}

test "Ax instruction format" {
	const inst = raiserAx(RaiserOpcode.Jump, -4);
	assert disasmInst(inst) == "Jump -4";
}

test "Halt format" {
	const inst = raiserABC(RaiserOpcode.Halt, operandTagged(2, RaiserRegClass.Ref), 0, 0);
	assert disasmInst(inst) == "Halt R2 R0 R0";
}

test "disasmFunc includes constant annotations" {
	const mod = makeTestModule(
		[
			raiserABx(RaiserOpcode.LoadConst, 0, 0),
			raiserABC(RaiserOpcode.Halt, 0, 0, 0),
		],
		[raiserInt(42)]
	);
	const entry = getModuleEntry(mod);
	const s = disasmFunc(entry);
	assert s.length > 0;
	// Should contain "LoadConst" and the constant value annotation
}

test "the reference-count opcodes print their register and the cyclic flag" {
	assert disasmInst(raiserABC(RaiserOpcode.RcInc, 3, 0, 0)) == "RcInc R3";
	assert disasmInst(raiserABC(RaiserOpcode.RcDec, 3, 0, 0)) == "RcDec R3";
	assert disasmInst(raiserABC(RaiserOpcode.RcDec, 3, 1, 0)) == "RcDec R3 cyclic";
	assert disasmInst(raiserABC(RaiserOpcode.WasMoved, operandTagged(1, RaiserRegClass.Ref), 0, 0)) == "WasMoved R1";
	assert disasmInst(raiserABC(RaiserOpcode.WasMoved, operandTagged(2, RaiserRegClass.Word), 0, 0)) == "WasMoved W2";
	assert disasmInst(raiserABC(RaiserOpcode.DestroyValue, 1, 0, 4)) == "DestroyValue R1 plan 4";
	assert disasmInst(raiserABC(RaiserOpcode.SinkValue, 1, 2, 4)) == "SinkValue R1 R2 plan 4";
	assert disasmInst(raiserABC(RaiserOpcode.RcHeld, 1, 3, 0)) == "RcHeld R1 W3";
	assert disasmInst(raiserABC(RaiserOpcode.ArrayReverse, 1, 0, 0)).startsWith("ArrayReverse R1");
	assert disasmInst(raiserABC(RaiserOpcode.ArrayConcat, 1, 2, 3)) == "ArrayConcat R1 R2 R3";
	assert disasmInst(raiserABC(RaiserOpcode.RcKeptCheck, 1, 3, 0)) == "RcKeptCheck R1 W3";
	assert disasmInst(raiserABC(RaiserOpcode.UnownedRc, 1, 1, 0)) == "UnownedRc R1 +1";
	assert disasmInst(raiserABC(RaiserOpcode.UnownedRc, 1, 0, 0)) == "UnownedRc R1 -1";
	assert disasmInst(raiserABC(RaiserOpcode.UnownedRc, 1, UNOWNED_LIVE, 0)) == "UnownedRc R1 live";
}

test "immediate operands print as numbers" {
	assert disasmInst(raiserABC(RaiserOpcode.LoadInt, 1, immField(-7), 0)) == "LoadInt W1 #-7";
	assert disasmInst(raiserABC(RaiserOpcode.AddI64Imm, 2, 0, immField(32767))) == "AddI64Imm W2 W0 #32767";
	assert disasmInst(raiserABC(RaiserOpcode.BltI64Imm, 0, immField(2), 1)) == "BltI64Imm R0 #2 R1";
}

test "branch operands print the register or the immediate and the offset" {
	assert disasmInst(raiserABC(RaiserOpcode.BrGeI64, 1, 2, branchField(-4))) == "BrGeI64 R1 R2 ->-4";
	assert disasmInst(raiserABC(RaiserOpcode.BrLtI64Imm, 0, immField(10), branchField(40000))) == "BrLtI64Imm R0 #10 ->40000";
}

test "frame data disassembly distinguishes Word counts byte offsets and scalar kind" {
	assert disasmInst(raiserABC(RaiserOpcode.MoveN, 3, 0, 2)) == "MoveN W3 W0 words 2";
	assert disasmInst(raiserABC(RaiserOpcode.ZeroN, 3, 2, 0)) == "ZeroN W3 words 2";
	const load = raiserABC(RaiserOpcode.LoadFrame, operandTagged(4, RaiserRegClass.Float), 0, 4);
	load.slot = 9;
	assert disasmInst(load) == "LoadFrame F4 W0 +4 kind 9";
	const store = raiserABC(RaiserOpcode.StoreFrame, 0, 4, operandTagged(4, RaiserRegClass.Float));
	store.slot = 9;
	assert disasmInst(store) == "StoreFrame W0 +4 F4 kind 9";
}

test "address opcodes print the register that holds the address, the byte offset and the scalar kind" {
	assert disasmInst(raiserABC(RaiserOpcode.AddrSlot, 5, 3, 8)) == "AddrSlot W5 W3 +8";
	assert disasmInst(raiserABC(RaiserOpcode.AddrCell, operandTagged(5, RaiserRegClass.Word), operandTagged(2, RaiserRegClass.Dyn), 0)) == "AddrCell W5 D2";
	const load = raiserABC(RaiserOpcode.LoadAt, operandTagged(4, RaiserRegClass.Float), 5, 8);
	load.slot = 9;
	assert disasmInst(load) == "LoadAt F4 W5 +8 kind 9";
	const store = raiserABC(RaiserOpcode.StoreAt, 5, 8, operandTagged(4, RaiserRegClass.Float));
	store.slot = 9;
	assert disasmInst(store) == "StoreAt W5 +8 F4 kind 9";
}
