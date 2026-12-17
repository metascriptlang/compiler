// Raiser VM — Bytecode format
// 32-bit instructions, Lua-style ABC/ABx/Ax encoding.
// Opcodes grow incrementally: i64 first, then i32/f32/f64.

import { MemKind } from "./layout";


// --- Opcodes ---
// Start with i64 + control. Add typed variants as layers.

export enum RaiserOpcode {
	// Memory (3)
	LoadConst,        // ABx: R[A] = constants[Bx]
	Move,             // ABC: R[A] = R[B]
	LoadNil,          // ABC: R[A] = nil

	// i64 Arithmetic (6)
	AddI64,           // ABC: R[A] = R[B] + R[C]
	SubI64,           // ABC: R[A] = R[B] - R[C]
	MulI64,           // ABC: R[A] = R[B] * R[C]
	DivI64,           // ABC: R[A] = R[B] / R[C]
	ModI64,           // ABC: R[A] = R[B] % R[C]
	NegI64,           // ABC: R[A] = -R[B]

	// i64 Compare-Branch (6)
	BeqI64,           // ABC: if R[A] == R[B] skip C instructions
	BneI64,           // ABC: if R[A] != R[B] skip C instructions
	BltI64,           // ABC: if R[A] <  R[B] skip C instructions
	BleI64,           // ABC: if R[A] <= R[B] skip C instructions
	BgtI64,           // ABC: if R[A] >  R[B] skip C instructions
	BgeI64,           // ABC: if R[A] >= R[B] skip C instructions

	// Control (5)
	Jump,             // Ax:  pc += signedAx
	Call,             // ABC: R[A] = call func[B](R[A+1]..R[A+C])
	Ret,              // ABC: return R[A]
	Halt,             // ABC: stop, exit value = R[A]
	Print,            // ABC: debug print R[A]

	// Array operations (5)
	NewArray,         // ABC: R[A] = new array from R[A+1..A+B], holding elements of the class the instruction's slot names (arrayClassSlot)
	LoadIndex,        // ABC: R[A] = R[B][R[C]]
	StoreIndex,       // ABC: R[A][R[B]] = R[C]
	ArrayLen,         // ABC: R[A] = len(R[B])
	ArrayPush,        // ABC: R[A].push(R[B])
	ArraySetLen,      // ABC: R[A].setLength(R[B]) — truncate or nil-extend; C = 1 only checks R[B] is a valid array count (0..2^32-1)

	// Object operations (3)
	NewObject,        // ABC: R[A] = new object; B > 0 gives it class type B - 1 of the function, whose fields it lays out
	LoadField,        // ABC: R[A] = R[B].field(constants[C].text)
	StoreField,       // ABC: R[A].field(constants[B].text) = R[C]

	// String operations (6)
	ConcatStr,        // ABC: R[A] = toString(R[B]) + toString(R[C])
	EqStr,            // ABC: if R[A].text == R[B].text skip C
	NeStr,            // ABC: if R[A].text != R[B].text skip C
	StrLen,           // ABC: R[A] = R[B].text.length
	StrCharAt,        // ABC: R[A] = R[B].text[R[C].intVal] (single char)
	StrSlice,         // ABC: R[A] = R[B].text.slice(R[C].intVal, R[C+1].intVal)

	// Indirect call (1)
	CallIndirect,     // ABC: R[A] = call func[R[B].intVal](R[A+1]..R[A+C])

	// f64 Arithmetic (5)
	AddF64,           // ABC: R[A] = R[B].floatVal + R[C].floatVal
	SubF64,           // ABC: R[A] = R[B].floatVal - R[C].floatVal
	MulF64,           // ABC: R[A] = R[B].floatVal * R[C].floatVal
	DivF64,           // ABC: R[A] = R[B].floatVal / R[C].floatVal
	NegF64,           // ABC: R[A] = -R[B].floatVal

	// f64 Compare-Branch (6)
	BeqF64,           // ABC: if R[A].floatVal == R[B].floatVal skip C
	BneF64,           // ABC: if R[A].floatVal != R[B].floatVal skip C
	BltF64,           // ABC: if R[A].floatVal <  R[B].floatVal skip C
	BleF64,           // ABC: if R[A].floatVal <= R[B].floatVal skip C
	BgtF64,           // ABC: if R[A].floatVal >  R[B].floatVal skip C
	BgeF64,           // ABC: if R[A].floatVal >= R[B].floatVal skip C

	// Bitwise operations (6)
	BitAnd,           // ABC: R[A] = R[B] & R[C]
	BitOr,            // ABC: R[A] = R[B] | R[C]
	BitXor,           // ABC: R[A] = R[B] ^ R[C]
	BitNot,           // ABC: R[A] = ~R[B]
	ShiftLeft,        // ABC: R[A] = R[B] << R[C]
	ShiftRight,       // ABC: R[A] = R[B] >> R[C]

	// Host call by name (1)
	// Generic native-call opcode. Name is looked up in the host registry at
	// dispatch time; arguments are marshalled per the registered signature.
	// New stdlib externs require zero VM/codegen edits — they self-register
	// through the host table (see src/raiser/hostTable.ms).
	CallHost,         // ABC: R[A] = hostFn[constants[B].text](R[A+1]..R[A+C])

	// Kind test (1)
	// Compares value KIND (not just intVal). Required because BneI64/BeqI64
	// only look at intVal — Array(handle=0) and Nil both have intVal=0 and
	// would compare equal under BneI64. Codegen emits it with C = Nil whenever
	// either side of === / !== is a NullLiteral, and per variant for `typeof`.
	IsKind,           // ABC: R[A] = (R[B].kind == C) as bool

	// String ordering (2)
	// String ordering is NEVER decided by integer comparison. Without these, codegen
	// fell through to BxxI64 and compared string HANDLES. `>`/`>=` need no
	// opcode: codegen derives them by swapping operands.
	// ⚠ Appended at the END on purpose — src/raiser/vm_dispatch.c hardcodes
	// opcode NUMBERS, so inserting mid-enum would silently desync it.
	LtStr,            // ABC: if R[A].text < R[B].text skip C
	LeStr,            // ABC: if R[A].text <= R[B].text skip C

	// Strand suspension (1)
	// Hands the turn to the scheduler; the strand resumes at the next
	// instruction. Same append-at-the-END rule as LtStr/LeStr above.
	Yield,            // ABC: suspend the current strand, stay Ready

	// Async surface (2)
	// The runtime pair behind `spawn` / `await`: Spawn starts a strand for a
	// closure pair and hands back the future it will complete; Await reads a
	// future, parking the strand until it is finished. A parked strand
	// re-executes its Await on resume, so no partial-instruction state
	// exists. Same append-at-the-END rule as Yield above.
	Spawn,            // ABC: R[A] = spawn closure R[B]  → future handle
	Await,            // ABC: R[A] = await R[B]          → park until finished

	// Exceptions (5)
	// `Try` pushes a safepoint pointing at the handler metadata; `Catch` is
	// never executed — it only tells the unwinder where the handler body
	// starts and where the guarded block ends. A single untyped catch clause
	// is all the surface has, so there is no chain of typed patterns to walk.
	// Same append-at-the-END rule as the opcodes above.
	Try,              // ABx: push a safepoint at ip + Bx (a Catch or a Finally)
	Catch,            // ABx: metadata — handler body follows, Bx = offset past the block
	Finally,          // ABC: pop the safepoint — reached only when nothing was raised; R[A], R[A+1] = how the finally body was entered
	FinallyEnd,       // ABC: resume what R[A], R[A+1] of its Finally hold: fall through, re-raise, or return; C = FINALLY_LEAVE drops it instead, for a jump out of the finally body
	Throw,            // ABC: raise R[A]

	// Compile-time-known-bad site: the bytecode compiler already reported it
	// (queueRaiserCompileError); executing it is fatal by design — vmError,
	// not a catchable raise, so guest code cannot swallow "the compiler could
	// not compile this". Same append-at-the-END rule as the opcodes above.
	Trap,             // ABx: fatal vmError with message K[Bx]
	NarrowU,          // AB: R[A] = R[A] & ((1 << B) - 1)
	SignExtend,       // AB: R[A] = sign-extend the low B bits of R[A]
	ShiftRightU,      // ABC: R[A] = R[B] >>> R[C]
	Conv,             // ABC: R[A] = R[B] converted to the numeric class RaiserConvClass C
	CopyValue,
	LoadGlobal,
	StoreGlobal,
	StrByteLen,
	Sleep,            // ABC: R[A] = a future settled R[B] ms from now; C = 1 instead starts the closure R[A] then, on a strand whose throw is unhandled; C = 2 cancels that start
	ArraySlice,       // ABC: R[A] = view of R[B] over [R[C], R[C+1]), bounds checked
	BltU64,           // ABC: if R[A] < R[B] as uint64, skip C
	BleU64,           // ABC: if R[A] <= R[B] as uint64, skip C
	DivU64,           // ABC: R[A] = R[B] / R[C] as uint64
	ModU64,           // ABC: R[A] = R[B] % R[C] as uint64
	AddU64,
	SubU64,
	MulU64,
	AddrReg,          // ABC: R[A] = address of R[B]
	AddrGlobal,       // ABx: R[A] = address of global Bx
	AddrIndex,        // ABC: R[A] = address of R[B][R[C]], bounds checked
	AddrField,        // ABC: R[A] = address of field K[C] of R[B]
	LoadDeref,        // ABC: R[A] = R[B][] — an object or array pointer reads as itself
	StoreDeref,       // ABC: R[A][] = R[C]
	SameLoc,          // ABC: R[A] = R[B] and R[C] are the same address (kind, handle, index, field)
	InstanceOf,       // ABC: R[A] = R[B] is an object whose class is the packed class id K[C] or derives from it
	ObjConv,          // ABC: fatal unless R[A] is nil or an instance of the packed class id K[B], named K[C]
	BTruthy,          // ABC: if R[A] is truthy (ToBoolean) skip C
	NarrowS,          // ABC: fatal unless R[A] fits a signed B-bit integer, or an unsigned one when C is 1
	ModuleImport,     // ABx: R[A] = future of import() of the module record named K[Bx]
	FutureNew,        // ABC: R[A] = a pending future
	FutureSettle,     // ABC: complete future R[A] with R[B] unless it is already settled; C=1 consumes the reference R[B] holds
	FutureFail,       // ABC: fail future R[A] with exception R[B] unless it is already settled
	LoadInt,          // ABC: R[A] = the immediate in B
	AddI64Imm,        // ABC: R[A] = R[B] + the immediate in C, stopping on overflow as AddI64 does
	SubI64Imm,        // ABC: R[A] = R[B] - the immediate in C, stopping on overflow as SubI64 does
	BeqI64Imm,        // ABC: if R[A] == the immediate in B skip C instructions
	BneI64Imm,        // ABC: if R[A] != the immediate in B skip C instructions
	BltI64Imm,        // ABC: if R[A] <  the immediate in B skip C instructions
	BleI64Imm,        // ABC: if R[A] <= the immediate in B skip C instructions
	BgtI64Imm,        // ABC: if R[A] >  the immediate in B skip C instructions
	BgeI64Imm,        // ABC: if R[A] >= the immediate in B skip C instructions
	BrEqI64,          // ABC: if R[A] == R[B] pc += branchOffset(C)
	BrNeI64,          // ABC: if R[A] != R[B] pc += branchOffset(C)
	BrLtI64,          // ABC: if R[A] <  R[B] pc += branchOffset(C)
	BrLeI64,          // ABC: if R[A] <= R[B] pc += branchOffset(C)
	BrGtI64,          // ABC: if R[A] >  R[B] pc += branchOffset(C)
	BrGeI64,          // ABC: if R[A] >= R[B] pc += branchOffset(C)
	BrEqI64Imm,       // ABC: if R[A] == the immediate in B pc += branchOffset(C)
	BrNeI64Imm,       // ABC: if R[A] != the immediate in B pc += branchOffset(C)
	BrLtI64Imm,       // ABC: if R[A] <  the immediate in B pc += branchOffset(C)
	BrLeI64Imm,       // ABC: if R[A] <= the immediate in B pc += branchOffset(C)
	BrGtI64Imm,       // ABC: if R[A] >  the immediate in B pc += branchOffset(C)
	BrGeI64Imm,       // ABC: if R[A] >= the immediate in B pc += branchOffset(C)
	EqVal,            // ABC: if raiserEqual(R[A], R[B]) skip C: kind and payload, a string by text
	NeVal,            // ABC: if !raiserEqual(R[A], R[B]) skip C
	FutureCombine,    // ABC: R[A] = a future settled from the futures in array R[A+1] by RaiserCombine B; Any fails with R[A+2]; C arguments
	Box,              // ABC: R[A] (a Dyn register) = a box holding R[B], or nil when R[B] is nil; a Ref R[A] holds the Word R[B] as an Address handle, which every other opcode copies as it copies a handle
	Unbox,            // ABC: R[A] = the value in the box R[B]; a nil box reads as nil, fatal into a Word register
	LoadSlot,         // ABC: LoadField; an object NewObject laid out holds the field at the instruction's slot
	StoreSlot,        // ABC: StoreField; an object NewObject laid out holds the field at the instruction's slot
	MoveW,            // ABC: words[A] = words[B]
	MoveR,            // ABC: refs[A] = refs[B] for a Ref pair, the handle alone
	BeqR,             // ABC: if refs[A] == refs[B] skip C instructions
	BneR,             // ABC: if refs[A] != refs[B] skip C instructions
	BrEqR,            // ABC: if refs[A] == refs[B] pc += branchOffset(C)
	BrNeR,            // ABC: if refs[A] != refs[B] pc += branchOffset(C)
	LitConv,          // ABC: fatal unless R[A] is nil or one of the literals listed in K[B] (`len:text` each), named K[C]
	CallDirect,       // ABC: Call whose target and signature createRaiserModule checked
	ForLtI64,         // ABC: R[A] += 1 (stops on overflow), one budgeted iteration, then if R[A] < R[B] pc += branchOffset(C)
	ForLtI64Imm,      // ABC: ForLtI64 against the immediate in B
	CallClosure,      // ABC: R[A] = call the closure pair R[B] with R[A+1]..R[A+n], its env as R[A+n] unless nil; the site counts the env
	LoadSlotW,        // ABC: LoadSlot into a Word register
	LoadSlotR,        // ABC: LoadSlot into a Ref register
	StoreSlotW,       // ABC: StoreSlot from a Word register
	StoreSlotR,       // ABC: StoreSlot from a Ref register
	CallClosureTyped, // ABC: CallClosure at a site whose callee has a declared function type, which the checker only lets hold a pair of that signature; a danger build trusts the pair and the signature
	ConcatStrR,       // ABC: refs[A] = refs[B] ++ refs[C], both statically strings
	StrByteAt,        // ABC: words[A] = byte R[C] of the string refs[B], -1 outside it
	StrCharCodeAt,    // ABC: words[A] = UTF-16 code unit R[C] of the string refs[B], -1 outside it
	RcInc,            // ABC: count +1 on the handle in refs[A]; nil and constant handles stay as they are
	RcDec,            // ABC: count -1 on refs[A]; the last reference destroys the cell by its dynamic type and nils refs[A]; B = 1 registers a surviving cell with the cycle collector
	WasMoved,         // ABC: R[A] = nil (Ref or Dyn) or 0 (Word, Float or Bool) without touching any count; B=1 after a user move hook: the sole-held cell R[A] stood on is freed without walking its slots
	DestroyValue,     // ABC: destroy the aggregate in refs[A] by copy plan C: release its ref slots, destroy its nested aggregates, free its cell, nil refs[A]
	SinkValue,        // ABC: DestroyValue the aggregate in refs[A] by copy plan C, then refs[A] = refs[B]; a destination that already holds B's handle stays
	RcHeld,           // ABC: words[B] = the count of the cell in refs[A], 0 for nil
	RcKeptCheck,      // ABC: fatal when the count of the cell in refs[A] exceeds words[B]: a destroy routine kept its own cell alive
	ArrayPop,         // ABC: R[A] = R[B].pop(); the element leaves the array with its count; an empty array is fatal like an index past its end
	ArrayShift,       // ABC: R[A] = R[B].shift(); an empty array gives the zero of its element class, and "" when C = 1 (a string array)
	ArraySplice,      // ABC: remove R[C+1] elements at R[C] from R[A]; a negative start counts from the end, the start clamps into 0..length, a count of 0 or less removes nothing
	ArraySplice3,     // ABC: ArraySplice, then insert R[B] where the removal began
	ArrayReverse,     // ABC: reverse R[A] in place
	ArraySort,        // ABC: sort R[A] in place, stable: numbers by value, strings by bytes
	ArrayFill,        // ABC: every element of R[A] becomes R[B], each evicted element released
	ArraySliceCopy,   // ABC: R[A] = a new array of R[B] over [R[C], R[C+1]); a negative bound counts from the end, both clamp
	ArrayConcat,      // ABC: R[A] = a new array of the elements of R[B] then those of R[C]
	AssignInPlace,    // ABC: the aggregate in refs[A] takes the contents of the one in refs[B] and keeps its own cell: its old contents are released by copy plan C, B's cell is emptied and freed, refs[B] = nil; a destination that is B's cell stays
	UnionConv,        // ABC: fatal unless the member of the union that R[A] holds is marked allowed in the plan K[B] (`+`/`-`, a kind token, `len:display` per member, in match order); the message is K[C] then the held member's display
	FutureThen,       // ABC: R[A] = a future settled by what R[A+2] (R[A+3] for a rejection) does with the value of the future R[A+1] after the code that registered it, as msFutureThen does; B = 1 makes R[A+2] the rejection handler and passes a fulfilled value through, as msFutureCatch does; C arguments
	FutureRead,       // ABC: B = 0 reads the settled future R[A+1] into R[A] (a failed one raises its error), 1 raises the error of the settled future R[A+1], 2 sets R[A] to whether R[A+1] is settled; a value that is not a future reads as itself; C arguments
	CollectCycles,    // ABC: run the cycle collector over the running heaps, then the destroys of the cells it condemned, before the next instruction
	IntToF64,         // ABC: floats[A] = words[B] read as a signed integer; the layout's form of a Conv to F64 from a Word register
	UIntToF64,        // ABC: floats[A] = words[B] read as an unsigned 64-bit integer; the layout's form of a Conv to F64 from U64
	LoadConstW,       // ABx: R[A] = the raw word of constant K[Bx], a Word, Bool or Float register; the layout's form of such a LoadConst
	UnownedRc,        // ABC: the count of Unowned<T> edges to the object in refs[A] goes up by one when B = 1, down by one when B = 0; B = UNOWNED_LIVE stops when the object was destroyed; nil stays as it is
	MoveN,
	ZeroN,
	LoadFrame,
	StoreFrame,
	RetN,
	LoadFieldRequired,
	HiXorLo,          // ABC: words[A] = high half XOR low half of the 128-bit product of words[B] and words[C], read unsigned (msHiXorLo)
	StrCharCodeAtImm, // ABC: words[A] = UTF-16 code unit at the immediate index in C of the string refs[B], -1 outside it
	BrNilR,           // ABC: if refs[A] is nil pc += branchOffset(C)
	BrLiveR,          // ABC: if refs[A] is not nil pc += branchOffset(C)
	StrSliceEq,       // ABC: bools[A] = refs[B].text.slice(words[C], words[C+1]) == refs[B+1].text
	LoadSlotWN,       // ABC: LoadSlotW of a field narrower than a word, read at the width and signedness its placement names
	StoreSlotWN,      // ABC: StoreSlotW of a field narrower than a word
	BrNotInstance,    // ABC: if refs[A] is nil, no object, or an object whose class is not the packed class id K[B] nor derives from it pc += branchOffset(C)
	AddrSlot,         // ABC: words[A] = the host address of frame word R[B] plus the byte offset C
	AddrCell,         // ABC: R[A] = the address the pointer R[B] names: the memory of the object cell it holds, or the address it already carries; null stays null in a Dyn R[A] and is 0 in a Word one; fatal for any other handle
	LoadAt,           // ABC: R[A] = the scalar of MemKind `slot` at the address in words[B] plus the byte offset C; fatal outside VM memory or through a freed cell
	StoreAt,          // ABC: the scalar R[C] of MemKind `slot` goes to the address in words[A] plus the byte offset B; fatal outside writable VM memory or through a freed cell
	MoveD,            // ABC: refs[A] = refs[B] for a Dyn pair, holding the box shell it takes and releasing the one it replaces
	NewBlockArray,    // ABC: refs[A] = a new empty array whose elements are B-byte blocks in the array's own memory (a block array), laid as class type C - 1 of the function says, which also names the string parts each element counts; read and written only through AddrElem and ArrayOpen addresses
	AddrElem,         // ABC: words[A] = the address of element words[C] of the block array refs[B]; fatal outside 0..length or for an array that is no block array
	ArrayOpen,        // ABC: words[B] = the address of a new zeroed element opened in the block array refs[A] at index words[C] (the length appends); the later elements move up one
	ArrayCopyBlocks,  // ABC: the block array refs[A] takes the length and the element bytes of the block array refs[B] of the same stride; both stay their own arrays
}

export const LAST_RAISER_OPCODE: RaiserOpcode = RaiserOpcode.ArrayCopyBlocks;

export const FINALLY_LEAVE: int32 = 1;

// How FutureCombine settles its result from its inputs (Promise.all, race, any, allSettled).
export enum RaiserCombine {
	All,
	Race,
	Any,
	AllSettled,
}

// A register holds one class for the whole function and is one slot of its frame: Word, Float and Bool hold a word,
// Ref and Dyn a heap handle. The numbers are the 3-bit class tag of a tagged operand.
export enum RaiserRegClass {
	Word,
	Ref,
	Dyn,
	Float,
	Bool,
}

export function regClassLetter(cls: RaiserRegClass): string {
	return match (cls) {
		RaiserRegClass.Word => "W",
		RaiserRegClass.Ref => "R",
		RaiserRegClass.Dyn => "D",
		RaiserRegClass.Float => "F",
		RaiserRegClass.Bool => "B",
	};
}

export function inRefFile(cls: RaiserRegClass): boolean {
	return cls == RaiserRegClass.Ref || cls == RaiserRegClass.Dyn;
}

export function operandTagged(rank: int32, cls: RaiserRegClass): int32 {
	return (rank << 3) | (cls as int32);
}

export function operandRank(tagged: int32): int32 {
	return tagged >> 3;
}

export function operandClass(tagged: int32): RaiserRegClass {
	return (tagged & 7) as RaiserRegClass;
}

// What an instruction operand is. A fixed role names the class the opcode needs, so the operand
// holds the bare rank in that class's file; Any holds a tagged operand (rank << 3 | class).
// Code reaches createRaiserFunction with one number per register and leaves it renumbered.
export enum RaiserRole {
	None,     // an immediate, a constant index, a count or a site
	Int,      // a Word register
	IntLike,  // a Word or Bool register read for its integer payload
	Float,
	Bool,
	Word,     // any Word, Float or Bool register, class equal to the other operand
	Ref,
	Dyn,
	Slot,     // any Ref or Dyn register, class equal to the other operand
	Any,      // a register of any class, tagged
	IntPair,  // a Word register followed by the next Word register
	RefPair,  // a Ref register followed by the next Ref register
	Route,    // a Word register followed by a Dyn register, the second named by B
}

function roleOf(letter: string): RaiserRole {
	return match (letter) {
		"-" => RaiserRole.None,
		"i" => RaiserRole.Int,
		"l" => RaiserRole.IntLike,
		"f" => RaiserRole.Float,
		"b" => RaiserRole.Bool,
		"w" => RaiserRole.Word,
		"r" => RaiserRole.Ref,
		"d" => RaiserRole.Dyn,
		"y" => RaiserRole.Slot,
		"x" => RaiserRole.Any,
		"p" => RaiserRole.IntPair,
		"q" => RaiserRole.RefPair,
		"e" => RaiserRole.Route,
		_ => { throw new Error(`internal: role letter '${letter}' is not defined`); },
	};
}

// One letter for each of A, B and C. A call-like opcode's last operand is a site: its arguments are the registers after A.
export function opRoleLetters(op: RaiserOpcode): string {
	return match (op) {
		RaiserOpcode.LoadConst | RaiserOpcode.LoadNil | RaiserOpcode.LoadGlobal | RaiserOpcode.StoreGlobal | RaiserOpcode.Halt | RaiserOpcode.Print
			| RaiserOpcode.Ret | RaiserOpcode.Throw | RaiserOpcode.FutureNew | RaiserOpcode.ModuleImport | RaiserOpcode.Catch | RaiserOpcode.ObjConv | RaiserOpcode.LitConv | RaiserOpcode.UnionConv => "x--",
		RaiserOpcode.Move => "xx-",
		RaiserOpcode.MoveW => "ww-",
		RaiserOpcode.MoveN => "ii-",
		RaiserOpcode.ZeroN => "i--",
		RaiserOpcode.LoadFrame => "xi-",
		RaiserOpcode.StoreFrame => "i-x",
		RaiserOpcode.AddrSlot => "ii-",
		RaiserOpcode.AddrCell => "xx-",
		RaiserOpcode.LoadAt => "xi-",
		RaiserOpcode.StoreAt => "i-x",
		RaiserOpcode.RetN => "i--",
		RaiserOpcode.MoveR => "rr-",
		RaiserOpcode.MoveD => "dd-",
		RaiserOpcode.NewBlockArray => "r--",
		RaiserOpcode.ArrayCopyBlocks => "rr-",
		RaiserOpcode.AddrElem => "iri",
		RaiserOpcode.ArrayOpen => "rii",
		RaiserOpcode.AddI64 | RaiserOpcode.SubI64 | RaiserOpcode.MulI64 | RaiserOpcode.DivI64 | RaiserOpcode.ModI64
			| RaiserOpcode.AddU64 | RaiserOpcode.SubU64 | RaiserOpcode.MulU64 | RaiserOpcode.DivU64 | RaiserOpcode.ModU64
			| RaiserOpcode.BitAnd | RaiserOpcode.BitOr | RaiserOpcode.BitXor | RaiserOpcode.HiXorLo
			| RaiserOpcode.ShiftLeft | RaiserOpcode.ShiftRight | RaiserOpcode.ShiftRightU => "iii",
		RaiserOpcode.NegI64 | RaiserOpcode.BitNot => "ii-",
		RaiserOpcode.AddI64Imm | RaiserOpcode.SubI64Imm => "ii-",
		RaiserOpcode.LoadInt | RaiserOpcode.NarrowU | RaiserOpcode.NarrowS | RaiserOpcode.SignExtend => "i--",
		RaiserOpcode.BeqI64 | RaiserOpcode.BneI64 | RaiserOpcode.BltI64 | RaiserOpcode.BleI64 | RaiserOpcode.BgtI64 | RaiserOpcode.BgeI64
			| RaiserOpcode.BrEqI64 | RaiserOpcode.BrNeI64 | RaiserOpcode.BrLtI64 | RaiserOpcode.BrLeI64 | RaiserOpcode.BrGtI64 | RaiserOpcode.BrGeI64 => "ll-",
		RaiserOpcode.BltU64 | RaiserOpcode.BleU64 => "ii-",
		RaiserOpcode.BeqI64Imm | RaiserOpcode.BneI64Imm | RaiserOpcode.BltI64Imm | RaiserOpcode.BleI64Imm | RaiserOpcode.BgtI64Imm | RaiserOpcode.BgeI64Imm
			| RaiserOpcode.BrEqI64Imm | RaiserOpcode.BrNeI64Imm | RaiserOpcode.BrLtI64Imm | RaiserOpcode.BrLeI64Imm | RaiserOpcode.BrGtI64Imm | RaiserOpcode.BrGeI64Imm => "l--",
		RaiserOpcode.BeqR | RaiserOpcode.BneR | RaiserOpcode.BrEqR | RaiserOpcode.BrNeR => "rr-",
		RaiserOpcode.ForLtI64 => "il-",
		RaiserOpcode.ForLtI64Imm => "i--",
		RaiserOpcode.AddF64 | RaiserOpcode.SubF64 | RaiserOpcode.MulF64 | RaiserOpcode.DivF64 => "fff",
		RaiserOpcode.NegF64 => "ff-",
		RaiserOpcode.BeqF64 | RaiserOpcode.BneF64 | RaiserOpcode.BltF64 | RaiserOpcode.BleF64 | RaiserOpcode.BgtF64 | RaiserOpcode.BgeF64 => "ff-",
		RaiserOpcode.BTruthy => "x--",
		RaiserOpcode.IsKind | RaiserOpcode.InstanceOf => "bx-",
		RaiserOpcode.SameLoc => "bxx",
		RaiserOpcode.EqVal | RaiserOpcode.NeVal => "xx-",
		RaiserOpcode.Conv => "xx-",
		RaiserOpcode.IntToF64 | RaiserOpcode.UIntToF64 => "fi-",
		RaiserOpcode.LoadConstW => "w--",
		RaiserOpcode.CopyValue => "xx-",
		RaiserOpcode.Box => "xx-",
		RaiserOpcode.Unbox => "xd-",
		RaiserOpcode.NewArray | RaiserOpcode.NewObject => "r--",
		RaiserOpcode.LoadIndex => "xri",
		RaiserOpcode.StoreIndex => "rix",
		RaiserOpcode.ArrayLen => "ir-",
		RaiserOpcode.ArrayPush => "rx-",
		RaiserOpcode.ArraySetLen => "ri-",
		RaiserOpcode.ArraySlice => "rrp",
		RaiserOpcode.ArrayPop | RaiserOpcode.ArrayShift => "xr-",
		RaiserOpcode.ArraySplice => "r-p",
		RaiserOpcode.ArraySplice3 => "rxp",
		RaiserOpcode.ArrayReverse | RaiserOpcode.ArraySort => "r--",
		RaiserOpcode.ArrayFill => "rx-",
		RaiserOpcode.ArraySliceCopy => "rrp",
		RaiserOpcode.ArrayConcat => "rrr",
		RaiserOpcode.LoadField | RaiserOpcode.LoadFieldRequired |
			RaiserOpcode.LoadSlot => "xr-",
		RaiserOpcode.StoreField | RaiserOpcode.StoreSlot => "r-x",
		RaiserOpcode.LoadSlotW | RaiserOpcode.LoadSlotWN => "ir-",
		RaiserOpcode.LoadSlotR => "rr-",
		RaiserOpcode.StoreSlotW | RaiserOpcode.StoreSlotWN => "r-i",
		RaiserOpcode.StoreSlotR => "r-r",
		RaiserOpcode.ConcatStr => "rxx",
		RaiserOpcode.ConcatStrR => "rrr",
		RaiserOpcode.StrByteAt | RaiserOpcode.StrCharCodeAt => "iri",
		RaiserOpcode.StrCharCodeAtImm => "ir-",
		RaiserOpcode.BrNilR | RaiserOpcode.BrLiveR | RaiserOpcode.BrNotInstance => "r--",
		RaiserOpcode.RcInc | RaiserOpcode.RcDec | RaiserOpcode.DestroyValue | RaiserOpcode.UnownedRc => "y--",
		RaiserOpcode.WasMoved => "x--",
		RaiserOpcode.SinkValue => "yy-",
		RaiserOpcode.AssignInPlace => "yy-",
		RaiserOpcode.RcHeld | RaiserOpcode.RcKeptCheck => "yi-",
		RaiserOpcode.EqStr | RaiserOpcode.NeStr | RaiserOpcode.LtStr | RaiserOpcode.LeStr => "rr-",
		RaiserOpcode.StrLen | RaiserOpcode.StrByteLen => "ir-",
		RaiserOpcode.StrCharAt => "rri",
		RaiserOpcode.StrSlice => "rrp",
		RaiserOpcode.StrSliceEq => "bqp",
		RaiserOpcode.AddrReg => "dx-",
		RaiserOpcode.AddrGlobal => "d--",
		RaiserOpcode.AddrIndex => "dri",
		RaiserOpcode.AddrField => "dr-",
		RaiserOpcode.LoadDeref => "xx-",
		RaiserOpcode.StoreDeref => "x-x",
		RaiserOpcode.Call | RaiserOpcode.CallDirect | RaiserOpcode.CallHost | RaiserOpcode.FutureCombine | RaiserOpcode.FutureThen | RaiserOpcode.FutureRead => "x--",
		RaiserOpcode.CallIndirect => "xi-",
		RaiserOpcode.CallClosure | RaiserOpcode.CallClosureTyped => "xr-",
		RaiserOpcode.Spawn | RaiserOpcode.Await | RaiserOpcode.FutureSettle | RaiserOpcode.FutureFail => "xx-",
		RaiserOpcode.Sleep => "xx-",
		RaiserOpcode.Finally | RaiserOpcode.FinallyEnd => "e--",
		RaiserOpcode.Jump | RaiserOpcode.Try | RaiserOpcode.Yield | RaiserOpcode.Trap | RaiserOpcode.CollectCycles => "---",
	};
}

function buildRoleTable(): RaiserRole[] {
	const table: RaiserRole[] = [];
	for (let op = 0; op <= (LAST_RAISER_OPCODE as int32); op += 1) {
		const letters = opRoleLetters(op as RaiserOpcode);
		for (let slot = 0; slot < 3; slot += 1) table.push(roleOf(letters.charAt(slot)));
	}
	return table;
}

const ROLE_TABLE: readonly RaiserRole[] = buildRoleTable();

export function opRole(op: RaiserOpcode, slot: int32): RaiserRole {
	return ROLE_TABLE[(op as int32) * 3 + slot];
}

export function roleNamesNextRegister(role: RaiserRole): boolean {
	return role == RaiserRole.IntPair || role == RaiserRole.RefPair || role == RaiserRole.Route;
}

// What a generic handler finds in an operand once it is retagged: 0..4 is the class a fixed role names,
// OPERAND_TAGGED an operand that already carries its class, OPERAND_RAW one that is no register, and
// OPERAND_BARE a bare rank whose class the role leaves open (only the typed handlers read those).
export const OPERAND_TAGGED: int32 = 5;
export const OPERAND_RAW: int32 = 6;
export const OPERAND_BARE: int32 = 7;

function roleOperandKind(role: RaiserRole): int32 {
	return match (role) {
		RaiserRole.None => OPERAND_RAW,
		RaiserRole.Int | RaiserRole.IntPair | RaiserRole.Route => RaiserRegClass.Word as int32,
		RaiserRole.Float => RaiserRegClass.Float as int32,
		RaiserRole.Bool => RaiserRegClass.Bool as int32,
		RaiserRole.Ref | RaiserRole.RefPair => RaiserRegClass.Ref as int32,
		RaiserRole.Dyn => RaiserRegClass.Dyn as int32,
		RaiserRole.Any => OPERAND_TAGGED,
		_ => OPERAND_BARE,
	};
}

function buildOperandKinds(): int32[] {
	const kinds: int32[] = [];
	for (const role of buildRoleTable()) kinds.push(roleOperandKind(role));
	return kinds;
}

export const OPERAND_KINDS: readonly int32[] = buildOperandKinds();

export function operandKind(op: RaiserOpcode, slot: int32): int32 {
	return OPERAND_KINDS[(op as int32) * 3 + slot];
}

export interface RaiserSlotShape {
	words: number;
	block: boolean;
}

export interface RaiserCallShape {
	params: RaiserSlotShape[];
	result: RaiserSlotShape;
}

export const SHAPED_SCALAR_SITE: int64 = -2;
export const SHAPED_BLOCK_SITE: int64 = -3;

export function isShapedSite(signature: int64): boolean {
	return signature == SHAPED_SCALAR_SITE || signature == SHAPED_BLOCK_SITE;
}

export function opHasSite(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.Call || op == RaiserOpcode.CallDirect || op == RaiserOpcode.CallIndirect || op == RaiserOpcode.CallClosure || op == RaiserOpcode.CallClosureTyped || op == RaiserOpcode.CallHost || op == RaiserOpcode.FutureCombine || op == RaiserOpcode.FutureThen || op == RaiserOpcode.FutureRead || op == RaiserOpcode.NewArray;
}

// How many registers follow A as the arguments of a site opcode: the count sits in C, or in B for NewArray.
export function siteArgCount(inst: RaiserInstruction): number {
	return inst.op == RaiserOpcode.NewArray ? inst.b : inst.c;
}

export enum RaiserConvClass {
	F64,
	I64,
	I32,
	I16,
	I8,
	U64,
	U32,
	U16,
	U8,
	F32,
	Str,
	F64Bits,
	HandleBits,
	I32Wrap,
	Char,
}

export function convOperand(to: RaiserConvClass, from: int32): int32 {
	return (to as int32) | ((from + 1) << 4);
}

export function convTarget(c: number): RaiserConvClass {
	return ((c as int32) & 15) as RaiserConvClass;
}

export function convSource(c: number): int32 {
	return ((c as int32) >> 4) - 1;
}

export function convClassBits(cls: RaiserConvClass): int32 {
	return match (cls) {
		RaiserConvClass.I32 | RaiserConvClass.U32 => 32,
		RaiserConvClass.I16 | RaiserConvClass.U16 => 16,
		RaiserConvClass.I8 | RaiserConvClass.U8 => 8,
		_ => 64,
	};
}

export function convClassSigned(cls: RaiserConvClass): boolean {
	return match (cls) {
		RaiserConvClass.I64 | RaiserConvClass.I32 | RaiserConvClass.I16 | RaiserConvClass.I8 => true,
		_ => false,
	};
}

// --- Instruction ---
// The record codegen builds and the disassembler reads. The VM runs the packed
// form of it (packInstruction).

export interface RaiserInstruction {
	op: RaiserOpcode;
	a: number;
	b: number;
	c: number;
	line: number;       // Source line number for diagnostics (0 = unknown)
	slot: number;       // LoadSlot/StoreSlot: the field's slot in the receiver type's layout, packed in bits 44-51
	place: number;      // LoadSlot/StoreSlot: where the field sits in a cell (slotPlace), packed in the operand the name leaves; 0 for any other opcode
	site: number;       // 0 for the function's own code, k for code inlined from the function's inline site k
}

// --- Constructors ---

export function raiserABC(op: RaiserOpcode, a: number, b: number, c: number): RaiserInstruction {
	return { op, a, b, c, line: 0, slot: 0, place: 0, site: 0 };
}

export function raiserABx(op: RaiserOpcode, a: number, bx: number): RaiserInstruction {
	const bHigh: int32 = (bx as int32 / 256) | 0;
	const bLow = bx - (bHigh as number) * 256;
	return { op, a, b: bHigh as number, c: bLow, line: 0, slot: 0, place: 0, site: 0 };
}

export function raiserAx(op: RaiserOpcode, ax: number): RaiserInstruction {
	// 24-bit signed → split into a(high8), b(mid8), c(low8)
	// For negative values, add 2^24 to get unsigned representation
	let raw = ax;
	if (raw < 0) { raw = raw + 16777216; }
	const aHigh: int32 = (raw as int32 / 65536) | 0;
	const rem = raw - (aHigh as number) * 65536;
	const bMid: int32 = (rem as int32 / 256) | 0;
	const cLow = rem - (bMid as number) * 256;
	return { op, a: aHigh as number, b: bMid as number, c: cLow, line: 0, slot: 0, place: 0, site: 0 };
}

// --- Decoders ---

export function getBx(inst: RaiserInstruction): number {
	return inst.b * 256 + inst.c;
}

export function getSignedBx(inst: RaiserInstruction): number {
	const raw = inst.b * 256 + inst.c;
	if (raw >= 32768) return raw - 65536;
	return raw;
}

export function getSignedAx(inst: RaiserInstruction): number {
	const raw = inst.a * 65536 + inst.b * 256 + inst.c;
	if (raw >= 8388608) return raw - 16777216;
	return raw;
}

const IMM_EXCESS = 32768;

export function fitsImm(v: int64): boolean {
	return v >= -IMM_EXCESS && v < IMM_EXCESS;
}

export function immField(v: int64): number {
	if (!fitsImm(v)) throw new Error(`internal: immediate ${v} does not fit the 16-bit operand field`);
	return (v + IMM_EXCESS) as number;
}

export function immValue(field: number): int64 {
	return (field as int64) - IMM_EXCESS;
}

const BRANCH_EXCESS = 8388608;

export function isBranchI64(op: RaiserOpcode): boolean {
	return match (op) {
		RaiserOpcode.BrEqI64 | RaiserOpcode.BrNeI64 | RaiserOpcode.BrLtI64 | RaiserOpcode.BrLeI64 | RaiserOpcode.BrGtI64 | RaiserOpcode.BrGeI64
			| RaiserOpcode.BrEqI64Imm | RaiserOpcode.BrNeI64Imm | RaiserOpcode.BrLtI64Imm | RaiserOpcode.BrLeI64Imm
			| RaiserOpcode.BrGtI64Imm | RaiserOpcode.BrGeI64Imm | RaiserOpcode.BrEqR | RaiserOpcode.BrNeR | RaiserOpcode.BrNilR | RaiserOpcode.BrLiveR | RaiserOpcode.BrNotInstance
			| RaiserOpcode.ForLtI64 | RaiserOpcode.ForLtI64Imm => true,
		_ => false,
	};
}

export function branchField(offset: int64): number {
	if (offset < -BRANCH_EXCESS || offset >= BRANCH_EXCESS) throw new Error(`internal: branch offset ${offset} does not fit the 24-bit branch field`);
	return (offset + BRANCH_EXCESS) as number;
}

export function branchOffset(field: number): int64 {
	return (field as int64) - BRANCH_EXCESS;
}

// A NewArray's slot is 0 for an array of tagged values; otherwise bits 0-2 hold the element class plus one and
// bits 3-5 the element's storage width (ELEM_*), so an instruction built without a slot makes the array that
// holds anything and one built without a width holds 8-byte elements.
// A cyclic element (its type can reach itself again, the checker's isCyclic) adds ARRAY_CYCLIC_SLOT.
// An uncounted element (a cursor or a pointer to an uncounted type, the checker's isUncountedElement) adds
// ARRAY_UNCOUNTED_SLOT: the array borrows its elements, so its destroy and copy never count them.
export const UNOWNED_LIVE: int32 = 2;

// Element class code ARRAY_UNOWNED_CLASS is a Ref element held on its Unowned<T> count: the array counts that
// count where a counted array counts the strong one, and is uncounted otherwise.
export const ARRAY_CYCLIC_SLOT = 64;
export const ARRAY_UNCOUNTED_SLOT = 128;
const ARRAY_UNOWNED_CLASS = 7;
const ARRAY_WIDTH_SHIFT = 3;

// How a Word, Float or Bool element sits in memory: a Word element is a signed or unsigned integer of the
// width named, a Float element a 64-bit or (F32) 32-bit float, any other element 8 bytes.
export enum ElemWidth { Wide, I32, I16, I8, U32, U16, U8, F32 }

export function arrayClassSlot(cls: RaiserRegClass, cyclic: boolean = false, uncounted: boolean = false, width: ElemWidth = ElemWidth.Wide, unowned: boolean = false): number {
	if (unowned) return ARRAY_UNOWNED_CLASS + ARRAY_UNCOUNTED_SLOT;
	return (cls == RaiserRegClass.Dyn ? 0 : (cls as number) + 1) + ((width as number) << ARRAY_WIDTH_SHIFT) + (cyclic ? ARRAY_CYCLIC_SLOT : 0) + (uncounted ? ARRAY_UNCOUNTED_SLOT : 0);
}

export function slotArrayUnowned(slot: number): boolean {
	return (slot & 7) == ARRAY_UNOWNED_CLASS;
}

export function slotArrayCyclic(slot: number): boolean {
	return (slot & ARRAY_CYCLIC_SLOT) != 0;
}

export function slotArrayUncounted(slot: number): boolean {
	return (slot & ARRAY_UNCOUNTED_SLOT) != 0;
}

export function slotArrayClass(slot: number): RaiserRegClass {
	const base = slot & 7;
	if (base == ARRAY_UNOWNED_CLASS) return RaiserRegClass.Ref;
	if (base < 0 || base > 5) throw new Error(`internal: NewArray slot ${slot} names no element class`);
	return base == 0 ? RaiserRegClass.Dyn : (base - 1) as RaiserRegClass;
}

export function slotArrayWidth(slot: number): ElemWidth {
	return ((slot >> ARRAY_WIDTH_SHIFT) & 7) as ElemWidth;
}

export function carriesSlot(op: RaiserOpcode): boolean {
	return match (op) {
		RaiserOpcode.NewArray | RaiserOpcode.ArraySlice | RaiserOpcode.LoadFrame | RaiserOpcode.StoreFrame | RaiserOpcode.LoadAt | RaiserOpcode.StoreAt => true,
		RaiserOpcode.LoadSlot | RaiserOpcode.StoreSlot | RaiserOpcode.LoadSlotW | RaiserOpcode.LoadSlotR | RaiserOpcode.StoreSlotW | RaiserOpcode.StoreSlotR | RaiserOpcode.LoadSlotWN | RaiserOpcode.StoreSlotWN => true,
		_ => false,
	};
}

export function isSlotLoad(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.LoadSlot || op == RaiserOpcode.LoadSlotW || op == RaiserOpcode.LoadSlotR || op == RaiserOpcode.LoadSlotWN;
}

export function isSlotStore(op: RaiserOpcode): boolean {
	return op == RaiserOpcode.StoreSlot || op == RaiserOpcode.StoreSlotW || op == RaiserOpcode.StoreSlotR || op == RaiserOpcode.StoreSlotWN;
}

// Where a field sits in its cell, as a slot opcode carries it: the byte offset from the cell address times 16, plus the
// kind it is read and written in. A 64-bit kind is always I64, so the common load is one case; 0 is no placement.
export const MAX_PLACE_OFFSET = 2047;

export function slotPlace(offset: int32, kind: MemKind): number {
	if (offset < 0 || offset > MAX_PLACE_OFFSET) throw new Error(`internal: field offset ${offset} does not fit a slot opcode's placement`);
	const k = kind == MemKind.U64 || kind == MemKind.F64 || kind == MemKind.Ptr ? MemKind.I64 : kind;
	if (k == MemKind.Block) throw new Error("internal: a slot opcode names no field kind");
	return (offset as number) * 16 + (k as number);
}

// The place of a Maybe field's present byte carries this bit beside its offset and U8 kind, so an object read by name,
// which lays no present byte, answers the part the opcode means: whether the field holds a value.
export const PLACE_PRESENT = 32768;

export function presentPlace(offset: int32): number {
	return slotPlace(offset, MemKind.U8) + PLACE_PRESENT;
}

export function placeIsPresent(place: number): boolean {
	return ((place as int32) & (PLACE_PRESENT as int32)) != 0;
}

export function packedPlaceIsPresent(word: int64): boolean {
	return ((word >> 63) & 1) != 0;
}

export function packedSlotIndex(word: int64): int64 {
	return (word >> 44) & 255;
}

export function packedPlaceOffset(word: int64): int64 {
	return (word >> 52) & 2047;
}

export function packedPlaceKind(word: int64): int64 {
	return (word >> 40) & 15;
}

export function packedPlace(word: int64): int32 {
	return ((((word >> 52) & 4095) << 4) | ((word >> 40) & 15)) as int32;
}

export function placeOffset(place: number): int64 {
	return (((place as int32) >> 4) & 2047) as int64;
}

export function placeKind(place: number): MemKind {
	return ((place as int32) & 15) as MemKind;
}

// Packed word: opcode in bits 0-7, then a, b and c in 16 bits each, a register operand as its frame slot (an operand
// whose class the role leaves open gets it from the function's regOps); a branch's offset and a jump's take the 24 bits
// from bit 40 up as a signed field, and a slot opcode keeps a and its one other register in bits 8-39, its kind in 40-43, its slot in 44-51, its byte offset in 52-62 and the present-byte bit in 63.
const PACKED_FIELD_LIMIT = 65536;
export const MAX_SLOT = 255;
export const TYPED_SLOTS = 64;   // a typed slot opcode names a slot below this, one bit of an object's slot masks
const PACKED_BRANCH_LIMIT = 16777216;

function packedField(inst: RaiserInstruction, v: number, name: string, limit: int64, bits: int32): int64 {
	const whole = v as int64;
	if ((whole as number) != v || whole < 0 || whole >= limit) {
		throw new Error(`internal: operand ${name} = ${v} of opcode ${inst.op} does not fit the packed ${bits}-bit field`);
	}
	return whole;
}

function packedOperand(inst: RaiserInstruction, slot: int32, v: number, name: string): int64 {
	if (opRole(inst.op, slot) != RaiserRole.Any) return packedField(inst, v, name, PACKED_FIELD_LIMIT, 16);
	return operandRank(packedField(inst, v, `${name} (tagged)`, PACKED_FIELD_LIMIT << 3, 16) as int32) as int64;
}

export function packedOp(word: int64): RaiserOpcode {
	return (word & 255) as RaiserOpcode;
}

export function packedA(word: int64): number {
	return ((word >> 8) & 65535) as number;
}

export function packedB(word: int64): number {
	return ((word >> 24) & 65535) as number;
}

export function packedBx(word: int64): number {
	return (((word >> 24) & 65535) * 256 + ((word >> 40) & 65535)) as number;
}

export function packedBranch(word: int64): int32 {
	return (word >> 40) as int32;
}

export function packInstruction(inst: RaiserInstruction): int64 {
	const op = inst.op as int64;
	if (op < 0 || op > 255) throw new Error(`internal: opcode ${inst.op} does not fit the packed 8-bit field`);
	if (inst.op == RaiserOpcode.Jump) {
		const offset = getSignedAx(inst) as int64;
		if (inst.a >= 256 || offset < -BRANCH_EXCESS || offset >= BRANCH_EXCESS) throw new Error(`internal: jump offset ${offset} does not fit the packed 24-bit field`);
		return op | (offset << 40);
	}
	if (isSlotLoad(inst.op) || isSlotStore(inst.op)) {
		if (inst.place == 0) throw new Error(`internal: slot opcode ${inst.op} was built without a placement`);
		const slot = packedField(inst, inst.slot, "slot", MAX_SLOT + 1, 8) << 44;
		const place = packedField(inst, inst.place, "place", PLACE_PRESENT * 2, 16);
		const tail = ((place >> 4) << 52) | slot | ((place & 15) << 40);
		const other = (isSlotLoad(inst.op) ? packedOperand(inst, 1, inst.b, "operand") : packedOperand(inst, 2, inst.c, "operand")) << 24;
		return op | (packedOperand(inst, 0, inst.a, "a") << 8) | other | tail;
	}
	const c = isBranchI64(inst.op) ? branchOffset(packedField(inst, inst.c, "c", PACKED_BRANCH_LIMIT, 24) as number) << 40 : packedOperand(inst, 2, inst.c, "c") << 40;
	const slot = carriesSlot(inst.op) ? packedField(inst, inst.slot, "slot", MAX_SLOT + 1, 8) << 56 : 0;
	return op | (packedOperand(inst, 0, inst.a, "a") << 8) | (packedOperand(inst, 1, inst.b, "b") << 24) | c | slot;
}

// --- Tests ---
test "ABC round-trip" {
	const inst = raiserABC(RaiserOpcode.AddI64, 2, 0, 1);
	assert inst.op == RaiserOpcode.AddI64;
	assert inst.a == 2;
	assert inst.b == 0;
	assert inst.c == 1;
}

test "ABx round-trip small" {
	const inst = raiserABx(RaiserOpcode.LoadConst, 3, 42);
	assert inst.op == RaiserOpcode.LoadConst;
	assert inst.a == 3;
	assert getBx(inst) == 42;
}

test "ABx round-trip large" {
	const inst = raiserABx(RaiserOpcode.LoadConst, 0, 1000);
	assert getBx(inst) == 1000;
}

test "ABx max value" {
	const inst = raiserABx(RaiserOpcode.LoadConst, 0, 65535);
	assert getBx(inst) == 65535;
}

test "Ax positive jump" {
	const inst = raiserAx(RaiserOpcode.Jump, 10);
	assert inst.op == RaiserOpcode.Jump;
	assert getSignedAx(inst) == 10;
}

test "Ax negative jump" {
	const inst = raiserAx(RaiserOpcode.Jump, -5);
	assert getSignedAx(inst) == -5;
}

test "Ax zero" {
	const inst = raiserAx(RaiserOpcode.Jump, 0);
	assert getSignedAx(inst) == 0;
}

test "signed Bx negative" {
	const inst = raiserABx(RaiserOpcode.LoadConst, 0, 65535);
	assert getSignedBx(inst) == -1;
}

test "signed Bx positive" {
	const inst = raiserABx(RaiserOpcode.LoadConst, 0, 100);
	assert getSignedBx(inst) == 100;
}

test "first opcode is LoadConst" {
	const inst = raiserABC(RaiserOpcode.LoadConst, 0, 0, 0);
	assert inst.op == RaiserOpcode.LoadConst;
}

test "opcodes are distinct" {
	assert RaiserOpcode.AddI64 != RaiserOpcode.SubI64;
	assert RaiserOpcode.Jump != RaiserOpcode.Call;
	assert RaiserOpcode.Halt != RaiserOpcode.Ret;
}

test "CallHost ABC round-trip" {
	// A = dst register, B = name constant index, C = argc
	const inst = raiserABC(RaiserOpcode.CallHost, 3, 7, 2);
	assert inst.op == RaiserOpcode.CallHost;
	assert inst.a == 3;
	assert inst.b == 7;
	assert inst.c == 2;
}

test "CallHost zero args" {
	// Edge case: void-arg native (e.g., msFsLastErrno)
	const inst = raiserABC(RaiserOpcode.CallHost, 0, 0, 0);
	assert inst.op == RaiserOpcode.CallHost;
	assert inst.c == 0;
}

test "packed word holds op, a, b and c" {
	const w = packInstruction(raiserABC(RaiserOpcode.AddI64, 65535, 1000, 7));
	assert (w & 255) == (RaiserOpcode.AddI64 as int64);
	assert ((w >> 8) & 65535) == 65535;
	assert ((w >> 24) & 65535) == 1000;
	assert ((w >> 40) & 65535) == 7;
}

test "packed word keeps a jump's signed offset in one field" {
	for (const offset of [0, 1, -1, -5, 32768, -32769, 8388607, -8388608]) {
		const w = packInstruction(raiserAx(RaiserOpcode.Jump, offset));
		assert packedOp(w) == RaiserOpcode.Jump && packedBranch(w) == offset;
	}
}

test "an operand outside 16 bits stops the pack" {
	let message = "";
	try {
		packInstruction(raiserABC(RaiserOpcode.AddI64, 65536, 0, 0));
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("does not fit the packed 16-bit field");
	message = "";
	try {
		packInstruction(raiserABC(RaiserOpcode.Move, operandTagged(65536, RaiserRegClass.Word), 0, 0));
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("does not fit the packed 16-bit field");
}

test "a register operand whose class the role leaves open packs its frame slot past 8191" {
	const w = packInstruction(raiserABC(RaiserOpcode.Move, operandTagged(65535, RaiserRegClass.Dyn), operandTagged(8192, RaiserRegClass.Ref), 0));
	assert packedA(w) == 65535 && packedB(w) == 8192;
}

test "an immediate keeps its value across the field and stops one past each end" {
	assert immValue(immField(-32768)) == -32768;
	assert immValue(immField(32767)) == 32767;
	assert immValue(immField(0)) == 0;
	assert immField(-32768) == 0 && immField(32767) == 65535;
	assert fitsImm(32767) && fitsImm(-32768) && !fitsImm(32768) && !fitsImm(-32769);
	let message = "";
	try {
		immField(32768);
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("does not fit the 16-bit operand field");
}

test "a branch offset keeps its sign across the 24-bit packed field and stops one past each end" {
	for (const offset of [0, 1, -1, 32768, -32769, 8388607, -8388608]) {
		const inst = raiserABC(RaiserOpcode.BrLtI64, 3, 4, branchField(offset));
		assert packedBranch(packInstruction(inst)) == offset;
		assert packedA(packInstruction(inst)) == 3;
	}
	let message = "";
	try {
		branchField(8388608);
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("does not fit the 24-bit branch field");
	let wide = "";
	try {
		packInstruction(raiserABC(RaiserOpcode.BltI64, 0, 0, 65536));
	} catch (e) {
		wide = (e as Error).message;
	}
	assert wide.includes("does not fit the packed 16-bit field");
}

test "the role table agrees with the role letters of every opcode" {
	for (let op = 0; op <= (LAST_RAISER_OPCODE as int32); op += 1) {
		const letters = opRoleLetters(op as RaiserOpcode);
		for (let slot = 0; slot < 3; slot += 1) assert opRole(op as RaiserOpcode, slot as int32) == roleOf(letters.charAt(slot));
	}
}

test "the last opcodes have their roles in the table" {
	assert opRole(RaiserOpcode.StrCharCodeAt, 0) == RaiserRole.Int;
	assert opRole(RaiserOpcode.StrCharCodeAt, 1) == RaiserRole.Ref;
	assert opRole(RaiserOpcode.StrCharCodeAt, 2) == RaiserRole.Int;
	assert opRole(RaiserOpcode.DestroyValue, 0) == RaiserRole.Slot;
	assert opRole(RaiserOpcode.DestroyValue, 2) == RaiserRole.None;
	assert opRole(RaiserOpcode.WasMoved, 0) == RaiserRole.Any;
	assert opRole(RaiserOpcode.SinkValue, 1) == RaiserRole.Slot;
	assert opRole(RaiserOpcode.RcKeptCheck, 0) == RaiserRole.Slot;
	assert opRole(RaiserOpcode.RcKeptCheck, 1) == RaiserRole.Int;
	assert opRole(RaiserOpcode.ArrayPop, 0) == RaiserRole.Any && opRole(RaiserOpcode.ArrayPop, 1) == RaiserRole.Ref;
	assert opRole(RaiserOpcode.ArraySplice3, 1) == RaiserRole.Any && opRole(RaiserOpcode.ArraySplice3, 2) == RaiserRole.IntPair;
	assert opRole(RaiserOpcode.ArrayConcat, 2) == RaiserRole.Ref;
	assert opRole(RaiserOpcode.AssignInPlace, 0) == RaiserRole.Slot && opRole(RaiserOpcode.AssignInPlace, 1) == RaiserRole.Slot && opRole(RaiserOpcode.AssignInPlace, 2) == RaiserRole.None;
	assert opRole(RaiserOpcode.FutureRead, 0) == RaiserRole.Any && opRole(RaiserOpcode.FutureRead, 1) == RaiserRole.None;
	assert opRole(RaiserOpcode.IntToF64, 0) == RaiserRole.Float && opRole(RaiserOpcode.UIntToF64, 1) == RaiserRole.Int;
	assert opRole(RaiserOpcode.LoadConstW, 0) == RaiserRole.Word && opRole(RaiserOpcode.LoadConstW, 1) == RaiserRole.None;
	assert opRole(RaiserOpcode.UnownedRc, 0) == RaiserRole.Slot && opRole(RaiserOpcode.UnownedRc, 1) == RaiserRole.None;
	assert opRole(RaiserOpcode.RetN, 0) == RaiserRole.Int;
	assert opRole(RaiserOpcode.RetN, 2) == RaiserRole.None;
	assert opRole(RaiserOpcode.LoadFieldRequired, 0) == RaiserRole.Any;
	assert opRole(RaiserOpcode.LoadFieldRequired, 1) == RaiserRole.Ref;
	assert opRole(RaiserOpcode.LoadFieldRequired, 2) == RaiserRole.None;
	assert opRole(RaiserOpcode.HiXorLo, 0) == RaiserRole.Int && opRole(RaiserOpcode.HiXorLo, 1) == RaiserRole.Int && opRole(RaiserOpcode.HiXorLo, 2) == RaiserRole.Int;
	assert LAST_RAISER_OPCODE == RaiserOpcode.ArrayCopyBlocks && (RaiserOpcode.MoveD as int32) == (RaiserOpcode.StoreAt as int32) + 1;
	assert opRoleLetters(RaiserOpcode.NewBlockArray) == "r--" && opRoleLetters(RaiserOpcode.AddrElem) == "iri" && opRoleLetters(RaiserOpcode.ArrayOpen) == "rii" && opRoleLetters(RaiserOpcode.ArrayCopyBlocks) == "rr-";
	assert opRoleLetters(RaiserOpcode.MoveR) == "rr-" && opRoleLetters(RaiserOpcode.MoveD) == "dd-";
	assert (RaiserOpcode.AddrSlot as int32) == (RaiserOpcode.BrNotInstance as int32) + 1;
	assert opRoleLetters(RaiserOpcode.AddrSlot) == "ii-" && opRoleLetters(RaiserOpcode.AddrCell) == "xx-";
	assert opRoleLetters(RaiserOpcode.LoadAt) == "xi-" && opRoleLetters(RaiserOpcode.StoreAt) == "i-x";
	assert opRole(RaiserOpcode.StrSliceEq, 0) == RaiserRole.Bool && opRole(RaiserOpcode.StrSliceEq, 1) == RaiserRole.RefPair && opRole(RaiserOpcode.StrSliceEq, 2) == RaiserRole.IntPair;
	assert opRole(RaiserOpcode.BrNilR, 0) == RaiserRole.Ref && opRole(RaiserOpcode.BrNilR, 1) == RaiserRole.None && isBranchI64(RaiserOpcode.BrLiveR);
	assert opRole(RaiserOpcode.StrCharCodeAtImm, 0) == RaiserRole.Int && opRole(RaiserOpcode.StrCharCodeAtImm, 1) == RaiserRole.Ref && opRole(RaiserOpcode.StrCharCodeAtImm, 2) == RaiserRole.None;
}

test "frame data opcodes append to the numeric ABI and pack scalar MemKind in slot" {
	assert (RaiserOpcode.MoveN as int32) == (RaiserOpcode.UnownedRc as int32) + 1;
	assert (RaiserOpcode.RetN as int32) == (RaiserOpcode.StoreFrame as int32) + 1;
	assert (RaiserOpcode.LoadFieldRequired as int32) == (RaiserOpcode.RetN as int32) + 1;
	assert opRoleLetters(RaiserOpcode.MoveN) == "ii-";
	assert opRoleLetters(RaiserOpcode.ZeroN) == "i--";
	assert opRoleLetters(RaiserOpcode.LoadFrame) == "xi-";
	assert opRoleLetters(RaiserOpcode.StoreFrame) == "i-x";
	for (const op of [RaiserOpcode.LoadFrame, RaiserOpcode.StoreFrame, RaiserOpcode.LoadAt, RaiserOpcode.StoreAt]) {
		const inst = raiserABC(op, opRole(op, 0) == RaiserRole.Any ? operandTagged(17, RaiserRegClass.Word) : 17, 8, opRole(op, 2) == RaiserRole.Any ? operandTagged(23, RaiserRegClass.Word) : 23);
		inst.slot = 9;
		const packed = packInstruction(inst);
		assert packedOp(packed) == op && packedA(packed) == 17 && packedB(packed) == 8;
		assert ((packed >> 40) & 65535) == 23 && ((packed >> 56) & 255) == 9;
	}
}
