// Raiser codegen — Compiler state + emit helpers
// Register allocator, constant pool builder, instruction emitter.

import {
	RaiserOpcode, RaiserInstruction, RaiserRegClass, RaiserRole, RaiserConvClass, opRole, convOperand, roleNamesNextRegister, opHasSite, siteArgCount,
	raiserABC, raiserABx, raiserAx, getBx, getSignedAx, fitsImm, immField, isBranchI64, branchField, branchOffset,
	RaiserSlotShape, RaiserCallShape, slotPlace
} from "../../raiser/bytecode";
import { InstantiationState } from "../../checker/instantiationState";
import { MemKind } from "../../raiser/layout";
import { RaiserValue, RaiserValueKind, RaiserClassType, RaiserConst, createClassType, CLOSURE_LAYOUT, raiserInt, raiserFloat, raiserBool, raiserNil, constKindOf } from "../../raiser/value";
import { Node, Symbol, SymbolKind, SymbolFlag, Type, TypeKind, InlineFrame } from "../../ast/node";
import { RaiserCopyPlan } from "../../raiser/valueCopy";
import { RaiserInlineSite, RaiserFunction, createRaiserFunction, adoptClassTypes } from "../../raiser/module";
import { CHUNK_IMPORT_BASE, RaiserFunctionSource, classIdOf } from "../../raiser/chunk";
import { CheckerError, Severity, DispatchRegistry, createDispatchRegistry } from "../../checker/context";
import { HostRoutines } from "../../raiser/hostRegistry";
import { placedCtorBody, placedInstanceOf, placedInstances } from "../../checker/instantiate";
import { ctorBodyPosition } from "../../checker/ctorRoutine";
import { raiserRefusal, stdModuleName, tiersDeclaring } from "../../module/tiers";
import { NameSet, createNameSet } from "../../transform/context";
import { WriteEffects } from "../../analyzer/writeEffects";
import { VmLayouts, createVmLayouts, isScalarClass } from "./layout";
export { isScalarClass } from "./layout";

// --- Bytecode-compiler error queue ---
// The expression/statement compilers used to silently emit LoadConst nil
// for constructs they could not compile, hiding comptime failures until
// they misbehaved at macro-expansion time. The queue collects those; the
// macro engine drains it into EngineMacroResult.errors after each compile
// (eval.ms), where expand.ms renders them with span.

export function queueRaiserCompileError(funcMap: RaiserFuncMap, message: string, line: int32, column: int32, refusal: boolean = false): void {
	const fatal = refusal || (funcMap.stdDemandDepth == 0 && stdModuleName(funcMap.modulePath, funcMap.stdPath) == "");
	const tagged = funcMap.modulePath == "" ? message : `[${funcMap.modulePath}] ${message}`;
	if (fatal) {
		funcMap.refusalsQueued += 1;
		funcMap.lastRefusal = message;
	}
	funcMap.errors.push({
		message: tagged,
		line: line,
		column: column,
		endLine: 0,
		endColumn: 0,
		fatal: fatal,
		severity: Severity.Error,
		tags: 0,
	});
}

export function takeRaiserCompileErrors(funcMap: RaiserFuncMap): CheckerError[] {
	const out = funcMap.errors;
	funcMap.errors = [];
	return out;
}

export function queueRaiserDiagnostics(funcMap: RaiserFuncMap, errors: CheckerError[]): void {
	for (const e of errors) {
		if (e.fatal) {
			funcMap.refusalsQueued += 1;
			funcMap.lastRefusal = e.message;
		}
		funcMap.errors.push(e);
	}
}

// --- Locals ---

export interface RaiserLocal {
	sym: Symbol;
	reg: int32;
	isString: boolean;
	shape: RaiserSlotShape;
	heldThrough: int32;
}

export interface RaiserLocals {
	items: RaiserLocal[];
}

// --- Loop tracking ---

export interface RaiserBreakPatches {
	items: int32[];
}

export interface RaiserLoopInfo {
	startIp: int32;
	label: string;
	breakPatches: RaiserBreakPatches;
	// Each loop kind patches these to its own "re-enter" point: for-of/for-stmt
	// to the update step (NOT loop start — else continue skips the update and
	// the loop counter never advances), while to before the backjump, do-while
	// to before the bottom condition.
	continuePatches: RaiserBreakPatches;
	tryDepth: int32;
}

export interface RaiserLoopStack {
	items: RaiserLoopInfo[];
}

// --- Function map ---

export interface RaiserPackedRoutine {
	paramTypes: Type[];
	resultType: Type | null;
	shape: RaiserCallShape;
	sinkParams: boolean[];
	entryIdx: int32;
}

export interface RaiserFuncMap {
	dispatchRegistry: DispatchRegistry;
	instantiation: InstantiationState;
	symbolIndices: HashMap<Symbol, int32>;
	ctorIndices: HashMap<Symbol, int32>;
	initIndices: HashMap<Symbol, int32>;
	packed: HashMap<int32, RaiserPackedRoutine>;
	routines: HostRoutines | null;  // the host routine table the compiled code calls into
	modulePath: string;             // the module whose code is being compiled, "" outside one
	errors: CheckerError[];
	refusalsQueued: int32;
	lastRefusal: string;
	demandBody: ((idx: int32) => void) | null;         // compiles the body of a routine the image names
	compileMissing: ((sym: Symbol) => int32) | null;   // compiles a routine the image does not name yet
	callSite: Node | null;
	stdDemandDepth: int32;
	refusedSite: Node | null;
	refusal: string;
	links: RaiserChunkLinks | null;                    // set while the image is a chunk: how it names what other chunks hold
	sources: RaiserFunctionSource[] | null;            // collects each function before layout
	loopWrites: WriteEffects | null;                   // what each routine of the program writes, for the reads a loop hoists
	nativeDemands: Symbol[] | null;                    // the program's own C the image calls; null when the run builds no bridge to it
	cycles: RaiserCycleVerdicts;
	stdPath: string;
}

// Which types can form a cycle, judged once per compile: the chunks of one compile share it.
export class RaiserCycleVerdicts {
	cyclic: NameSet = createNameSet();
	acyclic: NameSet = createNameSet();
}

export function createFuncMap(dispatchRegistry: DispatchRegistry, routines: HostRoutines | null, stdPath: string, cycles: RaiserCycleVerdicts = new RaiserCycleVerdicts()): RaiserFuncMap {
	return { dispatchRegistry, instantiation: dispatchRegistry.instantiation, symbolIndices: new HashMap<Symbol, int32>(), ctorIndices: new HashMap<Symbol, int32>(), initIndices: new HashMap<Symbol, int32>(), packed: new HashMap<int32, RaiserPackedRoutine>(), routines,
		modulePath: "", errors: [], refusalsQueued: 0, lastRefusal: "", demandBody: null, compileMissing: null, callSite: null, stdDemandDepth: 0, refusedSite: null, refusal: "", links: null, sources: null, loopWrites: null, nativeDemands: null, cycles, stdPath };
}

export interface RaiserGlobalEntry {
	symbol: Symbol;
	index: int32;
	initGuard: int32;
}

export interface RaiserGlobalMap {
	items: RaiserGlobalEntry[];
}

// --- Compiler state ---

export interface RaiserCompState {
	code: RaiserInstruction[];
	constants: RaiserConst[];
	nextReg: int32;
	regClasses: RaiserRegClass[];
	layouts: VmLayouts;
	legacyRoots: HashSet<Symbol>;
	countedLocals: HashSet<Symbol>;
	resultType: Type | null;
	resultShape: RaiserSlotShape | null;
	lentParam: Symbol | null;
	locals: RaiserLocals;
	loopStack: RaiserLoopStack;
	funcMap: RaiserFuncMap;
	copyTypes: Cursor<Readonly<Type>>[];
	copyPlans: RaiserCopyPlan[];
	classTypes: RaiserClassType[];
	globals: RaiserGlobalMap;
	receiverReg: int32;
	hookMovedAt: int32;    // codeLen right after a user move hook took a local, and that local: the user wasMoved hook statement that follows frees its cell
	hookMovedReg: int32;
	moveTempAt: int32;
	moveTempReg: int32;
	moveTempSource: Node | null;
	packedMoveAt: int32;
	packedMoveSource: Node | null;
	tries: RaiserTryInfo[];
	cellNodes: Node[];
	cellRegs: int32[];
	loopReadNodes: Node[];
	loopReadRegs: int32[];
	argSlices: Node[];   // the slice expressions that are direct arguments of the calls being compiled: the view each makes is released after its call
	argViews: int32[];
	site: int32;
	inlineSites: RaiserInlineSite[];
	siteIds: HashMap<InlineFrame, int32>;
	defaultResult: int32;   // a module init's register for its `export default` value, returned after the rest of the body; -1 outside one
	routineRefs: int32[];   // the constants that hold a function index, which a chunk linker relocates
	hostSignatures: string[];   // name, signature pairs of the embedder-supplied host routines this code calls
	refusalMark: int32;
	nilDyn: int32;
	nilRef: int32;
	effectAssign: Node | null;
	prepared: RaiserPreparedElement | null;
}

export interface RaiserPreparedElement {
	element: Node;
	arrayReg: int32;
	indexReg: int32;
}

export interface RaiserTryInfo {
	finallyBody: Node | null;
	routeReg: int32;
	inFinallyBody: boolean;
	returnTop: int32;
}

export function createCompState(funcMap: RaiserFuncMap = createFuncMap(createDispatchRegistry(), null, "")): RaiserCompState {
	const code: RaiserInstruction[] = [];
	const constants: RaiserConst[] = [];
	const localItems: RaiserLocal[] = [];
	const locals: RaiserLocals = { items: localItems };
	const loopItems: RaiserLoopInfo[] = [];
	const loopStack: RaiserLoopStack = { items: loopItems };
	return { code, constants, nextReg: 0, regClasses: [], layouts: createVmLayouts(), legacyRoots: new HashSet<Symbol>(), countedLocals: new HashSet<Symbol>(), resultType: null, resultShape: null, lentParam: null, locals, loopStack,
		funcMap, copyTypes: [], copyPlans: [], classTypes: [], globals: { items: [] }, receiverReg: -1, hookMovedAt: -1, hookMovedReg: -1, moveTempAt: -1, moveTempReg: -1, moveTempSource: null, packedMoveAt: -1, packedMoveSource: null, tries: [], cellNodes: [], cellRegs: [], loopReadNodes: [], loopReadRegs: [], argSlices: [], argViews: [], site: 0, inlineSites: [], siteIds: new HashMap<InlineFrame, int32>(), defaultResult: -1, routineRefs: [], hostSignatures: [], refusalMark: funcMap.refusalsQueued, nilDyn: -1, nilRef: -1, effectAssign: null, prepared: null };
}

export function enterSite(s: RaiserCompState, node: Node): void {
	if (node.inlineFrame != null) s.site = siteIndex(s, node.inlineFrame!);
}

function siteIndex(s: RaiserCompState, site: InlineFrame): int32 {
	const known = s.siteIds.get(site);
	if (known != null) return known;
	const parent = site.parent != null ? siteIndex(s, site.parent!) : 0;
	s.inlineSites.push({ name: site.name, parent, callLine: site.callLine });
	const id = s.inlineSites.length as int32;
	s.siteIds.set(site, id);
	return id;
}

function pushInst(s: RaiserCompState, inst: RaiserInstruction): void {
	inst.site = s.site;
	s.code.push(inst);
}

export function classSymOfType(t: Type | null): Symbol | null {
	let cur = t;
	if (cur != null && cur.kind == TypeKind.Ref && cur.typeReturn != null) cur = cur.typeReturn;
	if (cur == null || cur.sym == null) return null;
	return cur.sym;
}

// --- Chunk links ---

export { CHUNK_IMPORT_BASE, RaiserFunctionSource } from "../../raiser/chunk";

export enum RaiserRoutineKind {
	Routine,
	Constructor,
	ClassInit,
}

export interface RaiserChunkLinks {
	routine: (kind: RaiserRoutineKind, sym: Symbol) => int32;
	global: (sym: Symbol) => int32;
	initGuard: (sym: Symbol) => int32;
	classId: (key: string) => int64;
}

// A chunk keeps the code before layout, because layout's output (tagged operands, site indices) cannot be laid out again.
export function createCompiledFunction(s: RaiserCompState, name: string, arity: number, callShape: RaiserCallShape | null = null): RaiserFunction {
	if (s.funcMap.refusalsQueued > s.refusalMark) {
		s.code = [];
		s.inlineSites = [];
		emitTrap(s, s.funcMap.lastRefusal);
	}
	refuseWrittenNilRegister(s, name);
	const func = createRaiserFunction(name, s.code, s.constants, arity, 0, s.regClasses.length, s.regClasses, s.inlineSites, callShape);
	func.copyPlans = s.copyPlans;
	adoptClassTypes(func, s.classTypes);
	const sources = s.funcMap.sources;
	if (sources != null) {
		sources.push({ name, code: s.code, constants: s.constants, arity, regCount: s.regClasses.length as int32, classes: s.regClasses, inlineSites: s.inlineSites, callShape, copyPlans: s.copyPlans, classTypes: s.classTypes, routineRefs: s.routineRefs, hostSignatures: s.hostSignatures });
	}
	return func;
}

// Inside a chunk a function value stays a constant, never an immediate, so its linker can relocate it.
export function emitLoadRoutine(s: RaiserCompState, reg: int32, funcIdx: int32): void {
	if (s.funcMap.links == null) {
		emitLoadConst(s, reg, raiserInt(funcIdx));
		return;
	}
	const ci = addConst(s, raiserInt(funcIdx));
	s.routineRefs.push(ci);
	emitInst(s, raiserABx(RaiserOpcode.LoadConst, reg, ci));
}

// A class key keeps one id for the life of the process, so a class compiled into a live image
// after its ancestors carries the ancestors' ids.
export function raiserClassId(s: RaiserCompState, key: string): int64 {
	const links = s.funcMap.links;
	return links != null ? links.classId(key) : classIdOf(key);
}

export function raiserClassKey(classSym: Symbol): string {
	const own = classSymOfType(classSym.symbolType);
	const sym = own != null ? own : classSym;
	if (sym.instantiatedFrom != null) return sym.name;
	return sym.modulePath + ":" + sym.name + "#" + sym.disamb;
}

export function resolveGlobal(s: RaiserCompState, sym: Symbol | null): int32 {
	if (sym == null || !(sym.symFlags.has(SymbolFlag.Global) || sym.symFlags.has(SymbolFlag.Static))) return -1;
	const links = s.funcMap.links;
	if (links != null) return links.global(sym);
	for (const entry of s.globals.items) {
		if (entry.symbol == sym) return entry.index;
	}
	return -1;
}

// The global that marks `sym` initialized: a static local's; in a chunk also a module variable's or a static field's,
// whose initializer a reload runs only for new storage.
export function resolveStaticInitGuard(s: RaiserCompState, sym: Symbol | null): int32 {
	if (sym == null) return -1;
	const links = s.funcMap.links;
	if (links != null) return links.initGuard(sym);
	if (!sym.symFlags.has(SymbolFlag.StaticLocal)) return -1;
	for (const entry of s.globals.items) {
		if (entry.symbol == sym) return entry.initGuard;
	}
	return -1;
}

// Opcodes whose A operand is the register they write, in the class their role names.
export function writesA(op: RaiserOpcode): boolean {
	return match (op) {
		RaiserOpcode.LoadInt | RaiserOpcode.AddI64 | RaiserOpcode.SubI64 | RaiserOpcode.MulI64 | RaiserOpcode.DivI64 | RaiserOpcode.ModI64 | RaiserOpcode.NegI64
			| RaiserOpcode.AddU64 | RaiserOpcode.SubU64 | RaiserOpcode.MulU64 | RaiserOpcode.DivU64 | RaiserOpcode.ModU64
			| RaiserOpcode.AddF64 | RaiserOpcode.SubF64 | RaiserOpcode.MulF64 | RaiserOpcode.DivF64 | RaiserOpcode.NegF64
			| RaiserOpcode.BitAnd | RaiserOpcode.BitOr | RaiserOpcode.BitXor | RaiserOpcode.BitNot | RaiserOpcode.HiXorLo
			| RaiserOpcode.ShiftLeft | RaiserOpcode.ShiftRight | RaiserOpcode.ShiftRightU | RaiserOpcode.AddI64Imm | RaiserOpcode.SubI64Imm
			| RaiserOpcode.Conv | RaiserOpcode.ArrayLen | RaiserOpcode.StrLen | RaiserOpcode.StrByteLen
			| RaiserOpcode.IsKind | RaiserOpcode.InstanceOf | RaiserOpcode.SameLoc
			| RaiserOpcode.ConcatStr | RaiserOpcode.ConcatStrR | RaiserOpcode.StrByteAt | RaiserOpcode.StrCharCodeAt | RaiserOpcode.StrCharCodeAtImm | RaiserOpcode.StrCharAt | RaiserOpcode.StrSlice | RaiserOpcode.StrSliceEq | RaiserOpcode.NewObject | RaiserOpcode.ArraySlice | RaiserOpcode.NewArray => true,
		_ => false,
	};
}

// The class a fixed operand role names; Dyn for a role that leaves the class open.
function roleClass(role: RaiserRole): RaiserRegClass {
	return match (role) {
		RaiserRole.Int | RaiserRole.IntLike => RaiserRegClass.Word,
		RaiserRole.Float => RaiserRegClass.Float,
		RaiserRole.Bool => RaiserRegClass.Bool,
		RaiserRole.Ref => RaiserRegClass.Ref,
		_ => RaiserRegClass.Dyn,
	};
}

export function convDestClass(convClass: number): RaiserRegClass {
	if (convClass == (RaiserConvClass.F64 as number) || convClass == (RaiserConvClass.F32 as number)) return RaiserRegClass.Float;
	return convClass == (RaiserConvClass.Str as number) ? RaiserRegClass.Ref : RaiserRegClass.Word;
}

// The integer compares read the payload of a Dyn operand whatever its kind, as a compare of two
// slots does: a union equality has a string, an object or nil on either side.
function comparesPayload(op: RaiserOpcode): boolean {
	return isBranchI64(op) || match (op) {
		RaiserOpcode.BeqI64 | RaiserOpcode.BneI64 | RaiserOpcode.BltI64 | RaiserOpcode.BleI64 | RaiserOpcode.BgtI64 | RaiserOpcode.BgeI64
			| RaiserOpcode.BeqI64Imm | RaiserOpcode.BneI64Imm | RaiserOpcode.BltI64Imm | RaiserOpcode.BleI64Imm | RaiserOpcode.BgtI64Imm | RaiserOpcode.BgeI64Imm => true,
		_ => false,
	};
}

const PAYLOAD_WORD = 1;

function unboxedAs(s: RaiserCompState, reg: number, cls: RaiserRegClass, how: number): number {
	if (classOfReg(s, reg as int32) != RaiserRegClass.Dyn) return reg;
	const plain = allocReg(s, cls);
	pushInst(s, raiserABC(RaiserOpcode.Unbox, plain, reg, how));
	return plain;
}

// A Dyn register holds a box or nil and every other class holds the plain value, so a Move
// between the two sides is the Box or Unbox that crosses them, and an opcode whose operand role
// names a class reads a register of that class: a Dyn operand is unboxed into one first, and a
// Dyn destination is written through one and boxed after. A Move of an integer into a number register
// is the widening Conv, as TypeScript reads an integer where a number is wanted.
export function emitInst(s: RaiserCompState, inst: RaiserInstruction): void {
	if (inst.op == RaiserOpcode.Move) {
		const toDyn = classOfReg(s, inst.a as int32) == RaiserRegClass.Dyn;
		if (toDyn != (classOfReg(s, inst.b as int32) == RaiserRegClass.Dyn)) inst.op = toDyn ? RaiserOpcode.Box : RaiserOpcode.Unbox;
		else if (classOfReg(s, inst.a as int32) == RaiserRegClass.Float && classOfReg(s, inst.b as int32) == RaiserRegClass.Word) {
			inst.op = RaiserOpcode.Conv;
			inst.c = convOperand(RaiserConvClass.F64, RaiserConvClass.I64 as int32);
		}
	}
	const op = inst.op;
	const how = comparesPayload(op) ? PAYLOAD_WORD : 0;
	const dest = writesA(op);
	for (let slot = dest ? 1 : 0; slot < 3; slot += 1) {
		const cls = roleClass(opRole(op, slot));
		if (cls == RaiserRegClass.Dyn) continue;
		if (slot == 0) inst.a = unboxedAs(s, inst.a, cls, how);
		else if (slot == 1) inst.b = unboxedAs(s, inst.b, cls, how);
		else inst.c = unboxedAs(s, inst.c, cls, how);
	}
	if (dest) {
		const produced = op == RaiserOpcode.Conv ? convDestClass(inst.c) : roleClass(opRole(op, 0));
		if (classOfReg(s, inst.a as int32) == RaiserRegClass.Dyn) {
			const held = inst.a;
			inst.a = allocReg(s, produced);
			pushInst(s, inst);
			pushInst(s, raiserABC(RaiserOpcode.Box, held, inst.a, 0));
			return;
		}
	}
	pushInst(s, inst);
}

export function addConst(s: RaiserCompState, val: RaiserConst): int32 {
	const idx = s.constants.length;
	s.constants.push(val);
	return idx;
}

export function allocReg(s: RaiserCompState, cls: RaiserRegClass): int32 {
	let r = s.nextReg;
	while (r < s.regClasses.length && (s.regClasses[r] != cls || isNilRegister(s, r))) r = r + 1;
	if (r == s.regClasses.length) s.regClasses.push(cls);
	s.nextReg = r + 1;
	return r;
}

export function allocBlock(s: RaiserCompState, classes: RaiserRegClass[]): int32 {
	let start = s.nextReg;
	while (!blockFits(s, start, classes)) start = start + 1;
	for (let i = 0; i < classes.length; i = i + 1) {
		if (start + i == s.regClasses.length) s.regClasses.push(classes[i]);
	}
	s.nextReg = start + classes.length;
	return start;
}

function blockFits(s: RaiserCompState, start: int32, classes: RaiserRegClass[]): boolean {
	for (let i = 0; i < classes.length; i = i + 1) {
		if (isNilRegister(s, start + i)) return false;
		if (start + i < s.regClasses.length && s.regClasses[start + i] != classes[i]) return false;
	}
	return true;
}

export function allocPackedBlock(s: RaiserCompState, shape: RaiserSlotShape): int32 {
	const words = shapeWords(shape);
	if (!shape.block) throw new Error("internal: packed allocation needs a block shape");
	const classes: RaiserRegClass[] = [];
	for (let i = 0; i < words; i += 1) classes.push(RaiserRegClass.Word);
	return allocBlock(s, classes);
}

function shapeWords(shape: RaiserSlotShape): int32 {
	if (shape.words != shape.words || shape.words < 1 || shape.words > 65535 ||
		shape.words != ((shape.words as int32) as number) ||
		!shape.block && shape.words != 1) {
		throw new Error("internal: invalid Raiser storage shape");
	}
	return shape.words as int32;
}

// A Ref or Dyn register past every other one that no instruction writes: the frame starts it at zero and it stays nil.
export function nilRegister(s: RaiserCompState, cls: RaiserRegClass): int32 {
	if (cls != RaiserRegClass.Dyn && cls != RaiserRegClass.Ref) throw new Error(`internal: a nil register is a Ref or Dyn register, not ${cls.toString()}`);
	const known = cls == RaiserRegClass.Dyn ? s.nilDyn : s.nilRef;
	if (known >= 0) return known;
	const r = s.regClasses.length;
	s.regClasses.push(cls);
	if (cls == RaiserRegClass.Dyn) s.nilDyn = r;
	else s.nilRef = r;
	return r;
}

export function isNilRegister(s: RaiserCompState, r: int32): boolean {
	return r == s.nilDyn || r == s.nilRef;
}

function refuseWrittenNilRegister(s: RaiserCompState, name: string): void {
	if (s.nilDyn < 0 && s.nilRef < 0) return;
	for (let pc = 0; pc < s.code.length; pc += 1) {
		const inst = s.code[pc];
		const fields = [inst.a as int32, inst.b as int32, inst.c as int32];
		for (let slot: int32 = 0; slot < 3; slot += 1) {
			const role = opRole(inst.op, slot);
			if (role == RaiserRole.None) continue;
			const r = fields[slot];
			if (!isNilRegister(s, r) && !(roleNamesNextRegister(role) && isNilRegister(s, r + 1))) continue;
			const returned = slot == 0 && inst.op == RaiserOpcode.Ret && r == s.nilDyn;
			const stored = slot == 2 && (inst.op == RaiserOpcode.StoreSlot || inst.op == RaiserOpcode.StoreField) && r == s.nilRef;
			if (!returned && !stored) throw new Error(`internal: instruction ${pc} (opcode ${inst.op}) of ${name} names the nil register R${r}, which only a Ret or a field store reads`);
		}
		if (!opHasSite(inst.op)) continue;
		const last = (inst.a as int32) + (siteArgCount(inst) as int32);
		for (const r of [s.nilDyn, s.nilRef]) {
			if (r > (inst.a as int32) && r <= last) throw new Error(`internal: the call at instruction ${pc} of ${name} passes the nil register R${r}, which only a Ret or a field store reads`);
		}
	}
}

export function allocWord(s: RaiserCompState): int32 {
	return allocReg(s, RaiserRegClass.Word);
}

export function allocRef(s: RaiserCompState): int32 {
	return allocReg(s, RaiserRegClass.Ref);
}

export function allocFloat(s: RaiserCompState): int32 {
	return allocReg(s, RaiserRegClass.Float);
}

export function allocBool(s: RaiserCompState): int32 {
	return allocReg(s, RaiserRegClass.Bool);
}

export function allocDyn(s: RaiserCompState): int32 {
	return allocReg(s, RaiserRegClass.Dyn);
}

export function classOfReg(s: RaiserCompState, reg: int32): RaiserRegClass {
	if (reg < 0 || reg >= s.regClasses.length) throw new Error(`internal: register R${reg} was never allocated`);
	return s.regClasses[reg];
}

// Reset temporary registers after each statement.
// Locals are preserved (their registers remain bound); temps above the
// highest live local register are reclaimed for reuse on the next statement.
//
// IMPORTANT: locals are NOT guaranteed to occupy contiguous registers
// R[0..localsCount-1]. A `const k = t.nodeType.kind;` chained MemberExpr
// allocates an intermediate temp at R1 (for the inner LoadField result)
// before declaring `k` at R2 — leaving R1 as a live-but-anonymous slot.
// Using `locals.items.length` would set nextReg=2 and clobber R2 (`k`)
// on the next statement. Compute max(local.reg)+1 instead.
export function resetTemps(s: RaiserCompState, enclosingRegs: int32 = 0): void {
	let maxReg = enclosingRegs - 1;
	for (const local of s.locals.items) {
		const end = local.reg + (local.shape.words as int32) - 1;
		if (end > maxReg) maxReg = end;
		if (local.heldThrough > maxReg) maxReg = local.heldThrough;
	}
	s.nextReg = maxReg + 1;
}

// --- Typed emit helpers ---


export function classOfConstant(val: RaiserConst): RaiserRegClass {
	return match (constKindOf(val)) {
		RaiserValueKind.Int => RaiserRegClass.Word,
		RaiserValueKind.Float => RaiserRegClass.Float,
		RaiserValueKind.Bool => RaiserRegClass.Bool,
		_ => RaiserRegClass.Ref,
	};
}

// A constant of the kind the register's class holds; an integer constant for a number or boolean register reads as that.
function constantFor(cls: RaiserRegClass, val: RaiserConst): RaiserConst {
	if (typeof val == "string") return val;
	if (cls == RaiserRegClass.Float && val.kind == RaiserValueKind.Int) return raiserFloat(val.intVal as number);
	if (cls == RaiserRegClass.Bool && val.kind == RaiserValueKind.Int) return raiserBool(val.intVal != 0);
	return val;
}

export function emitLoadConst(s: RaiserCompState, reg: int32, value: RaiserConst): void {
	const dest = classOfReg(s, reg);
	if (constKindOf(value) != RaiserValueKind.Nil && dest == RaiserRegClass.Dyn) {
		const plain = allocReg(s, classOfConstant(value));
		emitLoadConst(s, plain, value);
		emitInst(s, raiserABC(RaiserOpcode.Move, reg, plain, 0));
		return;
	}
	const val = constantFor(dest, value);
	if (typeof val != "string" && val.kind == RaiserValueKind.Int && fitsImm(val.intVal)) {
		emitInst(s, raiserABC(RaiserOpcode.LoadInt, reg, immField(val.intVal), 0));
		return;
	}
	const ci = addConst(s, val);
	const inst = raiserABx(RaiserOpcode.LoadConst, reg, ci);
	emitInst(s, inst);
}

// A return inside a guarded region reads its storage again after the finally.
export function emitRet(
	s: RaiserCompState,
	reg: int32,
	shape: RaiserSlotShape | null = null,
): void {
	const words = shape != null ? shapeWords(shape) : 1;
	const top = reg + words - 1;
	for (const guarded of s.tries) {
		if (top > guarded.returnTop) guarded.returnTop = top;
	}
	emitInst(s, shape != null && shape.block
		? raiserABC(RaiserOpcode.RetN, reg, words, 0)
		: raiserABC(RaiserOpcode.Ret, reg, 0, 0));
}

// --- Locals helpers ---

export function declareLocal(
	s: RaiserCompState,
	sym: Symbol,
	reg: int32,
	isString: boolean = false,
	shape: RaiserSlotShape | null = null,
): void {
	const storage: RaiserSlotShape = shape != null
		? { words: shapeWords(shape), block: shape.block }
		: { words: 1, block: false };
	const local: RaiserLocal = {
		sym, reg, isString, shape: storage,
		heldThrough: reg + (storage.words as int32) - 1,
	};
	s.locals.items.push(local);
}

export function localSlotShape(
	s: RaiserCompState,
	sym: Symbol | null,
): RaiserSlotShape | null {
	for (let i = s.locals.items.length - 1; i >= 0; i -= 1) {
		if (s.locals.items[i].sym == sym) return s.locals.items[i].shape;
	}
	return null;
}

export function declaredSymbol(node: Node, name: string): Symbol {
	if (node.resolvedSym == null) throw new Error(`internal: '${name}' reached Raiser codegen without a symbol`);
	return node.resolvedSym!;
}

export function isLocalString(s: RaiserCompState, sym: Symbol | null): boolean {
	for (let i = s.locals.items.length - 1; i >= 0; i = i - 1) {
		if (s.locals.items[i].sym == sym) {
			return s.locals.items[i].isString;
		}
	}
	return false;
}

export function resolveLocal(s: RaiserCompState, sym: Symbol | null): int32 {
	for (let i = s.locals.items.length - 1; i >= 0; i = i - 1) {
		if (s.locals.items[i].sym == sym) {
			return s.locals.items[i].reg;
		}
	}
	return -1;
}

export function regIsFixedLocal(s: RaiserCompState, reg: int32): boolean {
	for (const local of s.locals.items) {
		if (reg >= local.reg && reg < local.reg + local.shape.words) return true;
	}
	return false;
}

// --- Condition helpers ---

export function emitBranchIfFalsy(s: RaiserCompState, condReg: int32): int32 {
	emitInst(s, raiserABC(RaiserOpcode.BTruthy, condReg, 0, 1));
	return emitJumpPlaceholder(s);
}

// --- Jump patching ---

export function emitJumpPlaceholder(s: RaiserCompState): int32 {
	const idx = s.code.length;
	emitInst(s, raiserAx(RaiserOpcode.Jump, 0));
	return idx;
}

export function patchJumpTo(s: RaiserCompState, idx: int32, target: int32): void {
	const offset = target - idx - 1;
	const placed = s.code[idx];
	if (isBranchI64(placed.op)) {
		placed.c = branchField(offset);
		return;
	}
	s.code[idx] = raiserAx(RaiserOpcode.Jump, offset);
}

export function patchJumpsTo(s: RaiserCompState, jumps: int32[], target: int32): void {
	for (const j of jumps) patchJumpTo(s, j, target);
}

export function codeLen(s: RaiserCompState): int32 {
	return s.code.length;
}

// Try/Catch carry their target as a FORWARD offset from their own slot, so
// both are emitted blank and patched once the handler layout is known.
export function emitAbxPlaceholder(s: RaiserCompState, op: RaiserOpcode): int32 {
	const idx = s.code.length;
	emitInst(s, raiserABx(op, 0, 0));
	return idx;
}

export function patchAbxTo(s: RaiserCompState, idx: int32, op: RaiserOpcode, a: int32, target: int32): void {
	s.code[idx] = raiserABx(op, a, target - idx);
}

// --- Loop helpers ---

export function pushLoop(s: RaiserCompState, startIp: int32, label: string): void {
	const info: RaiserLoopInfo = {
		startIp,
		label,
		breakPatches: { items: [] },
		continuePatches: { items: [] },
		tryDepth: s.tries.length,
	};
	s.loopStack.items.push(info);
}

export function popLoop(s: RaiserCompState): RaiserLoopInfo {
	const len = s.loopStack.items.length;
	const info = s.loopStack.items[len - 1];
	s.loopStack.items.shrink(len - 1);
	return info;
}

export function currentLoop(s: RaiserCompState): RaiserLoopInfo {
	const len = s.loopStack.items.length;
	return s.loopStack.items[len - 1];
}

export function jumpTarget(s: RaiserCompState, label: string): RaiserLoopInfo | null {
	for (let i = s.loopStack.items.length - 1; i >= 0; i = i - 1) {
		const loop = s.loopStack.items[i];
		if (label == "" || loop.label == label) return loop;
	}
	return null;
}

// --- Function map helpers ---

function demandIndex(funcMap: RaiserFuncMap, index: int32 | null): int32 {
	if (index == null) return -1;
	if (funcMap.demandBody != null) funcMap.demandBody!(index);
	return index;
}

export function refusalAt(s: RaiserCompState, site: Node): string {
	return s.funcMap.refusedSite == site ? s.funcMap.refusal : "";
}

export function setRaiserCallSite(s: RaiserCompState, site: Node | null): Node | null {
	const outer = s.funcMap.callSite;
	s.funcMap.callSite = site;
	return outer;
}

export function compileInsideStd<T>(funcMap: RaiserFuncMap, body: () => T): T {
	funcMap.stdDemandDepth += 1;
	defer { funcMap.stdDemandDepth -= 1; }
	return body();
}

function untagged(message: string): string {
	const close = message.startsWith("[") ? message.indexOf("] ") : -1;
	return close > 0 ? message.slice(close + 2) : message;
}

export function stdRoutineRefusal(sym: Symbol, reason: string, stdPath: string): string {
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	return raiserRefusal(`'${origin.name}' from '${stdModuleName(origin.modulePath, stdPath)}'`, reason, tiersDeclaring(null, origin.modulePath, origin.name, stdPath));
}

export function stdCallRefusal(sym: Symbol, reasons: CheckerError[], stdPath: string): string {
	const fatal = reasons.find((e: CheckerError): boolean => e.fatal);
	if (fatal == null) return "";
	const more = reasons.length > 1 ? ` (and ${reasons.length - 1} more)` : "";
	return stdRoutineRefusal(sym, untagged(fatal.message) + more, stdPath);
}

function demandStd(funcMap: RaiserFuncMap, sym: Symbol, demand: () => int32): int32 {
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	if (stdModuleName(origin.modulePath, funcMap.stdPath) == "") return demand();
	const mark = funcMap.errors.length;
	const idx = compileInsideStd(funcMap, demand);
	const site = funcMap.callSite;
	if (funcMap.stdDemandDepth > 0 || site == null || mark >= funcMap.errors.length) return idx;
	const refusal = stdCallRefusal(sym, funcMap.errors.slice(mark), funcMap.stdPath);
	if (refusal == "") return idx;
	funcMap.errors = funcMap.errors.slice(0, mark);
	funcMap.refusal = refusal;
	funcMap.refusedSite = site;
	queueRaiserCompileError(funcMap, refusal, site.location.line, site.location.column, true);
	return idx;
}

function emitted(s: RaiserCompState, sym: Symbol): Symbol {
	const st = s.funcMap.instantiation;
	return placedCtorBody(st, placedInstanceOf(placedInstances(st), sym));
}

export function knownRoutineIndex(s: RaiserCompState, sym: Symbol | null): int32 {
	if (sym == null || !isRoutineSym(sym)) return -1;
	const at = s.funcMap.symbolIndices.get(emitted(s, sym));
	return at == null ? -1 : at;
}

export function resolveRoutine(s: RaiserCompState, sym: Symbol | null): int32 {
	if (sym == null || !isRoutineSym(sym)) return -1;
	const routine: Symbol = sym;
	const links = s.funcMap.links;
	if (links != null) return links.routine(RaiserRoutineKind.Routine, emitted(s, routine));
	return demandStd(s.funcMap, routine, (): int32 => demandIndex(s.funcMap, s.funcMap.symbolIndices.get(emitted(s, routine))));
}

export function legacyRoutineIndex(s: RaiserCompState, bodyIdx: int32): int32 {
	const packed = s.funcMap.packed.get(bodyIdx);
	return packed != null ? packed.entryIdx : bodyIdx;
}

export function constructorKey(classSym: Symbol, body: Symbol | null): Symbol {
	return ctorBodyPosition(body) > 0 ? body! : classSym;
}

export function resolveConstructor(s: RaiserCompState, key: Symbol): int32 {
	const links = s.funcMap.links;
	if (links != null) return links.routine(RaiserRoutineKind.Constructor, emitted(s, key));
	return demandStd(s.funcMap, key.ctorOwner ?? key, (): int32 => demandIndex(s.funcMap, s.funcMap.ctorIndices.get(emitted(s, key))));
}

export function resolveClassInit(s: RaiserCompState, classSym: Symbol): int32 {
	const links = s.funcMap.links;
	if (links != null) return links.routine(RaiserRoutineKind.ClassInit, placedInstanceOf(placedInstances(s.funcMap.instantiation), classSym));
	return demandStd(s.funcMap, classSym, (): int32 => demandIndex(s.funcMap, s.funcMap.initIndices.get(placedInstanceOf(placedInstances(s.funcMap.instantiation), classSym))));
}

// --- Builtin helpers ---

// --- Closure pair helpers ---
// The NewObject operand of a typed object that has no class: its layout alone.
export function layoutOperand(s: RaiserCompState, fields: string[], kinds: RaiserRegClass[], name: string = ""): int32 {
	if (fields.length == 0) return 0;
	s.classTypes.push(createClassType(name, -1, [], fields, kinds));
	return s.classTypes.length;
}

export const RAISER_KIND_CLOSURE: int32 = 64;
export const RAISER_KIND_PLAIN_OBJECT: int32 = 65;

export function closurePairFields(): string[] {
	return ["fn", "env"];
}

export function closurePairKinds(): RaiserRegClass[] {
	return [RaiserRegClass.Word, RaiserRegClass.Ref];
}

export function slotInst(op: RaiserOpcode, a: number, b: number, c: number, slot: number, place: number = 0): RaiserInstruction {
	const inst = raiserABC(op, a, b, c);
	inst.slot = slot;
	inst.place = place;
	return inst;
}

// Emit a closure pair object { fn: funcIdx, env: envReg | nil } into destReg.
// A negative envReg means non-capturing (a nil env), otherwise envReg is the register holding the env.

export function emitClosurePair(s: RaiserCompState, funcIdx: int32, envReg: int32): int32 {
	const pairReg = allocRef(s);
	emitInst(s, raiserABC(RaiserOpcode.NewObject, pairReg, layoutOperand(s, closurePairFields(), closurePairKinds(), CLOSURE_LAYOUT), 0));
	const fnReg = allocWord(s);
	emitLoadRoutine(s, fnReg, legacyRoutineIndex(s, funcIdx));
	const fnConst = addConst(s, "fn");
	emitInst(s, slotInst(RaiserOpcode.StoreSlot, pairReg, fnConst, fnReg, 0, slotPlace(0, MemKind.I64)));
	const envConst = addConst(s, "env");
	if (envReg < 0) {
		const nilReg = allocRef(s);
		emitLoadConst(s, nilReg, raiserNil());
		emitInst(s, slotInst(RaiserOpcode.StoreSlot, pairReg, envConst, nilReg, 1, slotPlace(8, MemKind.I64)));
	} else {
		// Capturing: store actual env register
		emitInst(s, slotInst(RaiserOpcode.StoreSlot, pairReg, envConst, envReg, 1, slotPlace(8, MemKind.I64)));
	}
	return pairReg;
}

// --- Loop break-patch helper ---
// Patches all break-jump placeholders to the current code position, then pops the loop.

export function patchLoopBreaks(s: RaiserCompState): void {
	const loop = popLoop(s);
	const target = codeLen(s);
	for (const patchIdx of loop.breakPatches.items) {
		patchJumpTo(s, patchIdx, target);
	}
}

// Patch all `continue` placeholders to land at the current code position.
// Each loop kind calls this at its own re-enter point — see RaiserLoopInfo.
export function patchLoopContinues(s: RaiserCompState): void {
	const loop = currentLoop(s);
	const target = codeLen(s);
	for (const patchIdx of loop.continuePatches.items) {
		patchJumpTo(s, patchIdx, target);
	}
}

export function isRoutineSym(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Function
		|| sym.symbolKind == SymbolKind.Method
		|| sym.symbolKind == SymbolKind.Macro;
}

export function callRaiserOnDemand(s: RaiserCompState, sym: Symbol): int32 {
	if (!isRoutineSym(sym) && sym.symbolKind != SymbolKind.Class) return -1;
	return demandStd(s.funcMap, sym.ctorOwner ?? sym, (): int32 => s.funcMap.compileMissing != null ? s.funcMap.compileMissing!(sym) : -1);
}

export function emitTrap(s: RaiserCompState, message: string): void {
	emitInst(s, raiserABx(RaiserOpcode.Trap, 0, addConst(s, message)));
}

export function emitTrapNil(s: RaiserCompState, message: string): int32 {
	emitTrap(s, message);
	const reg = allocRef(s);
	emitLoadConst(s, reg, raiserNil());
	return reg;
}

// --- Destinations ---

function writesResultAfterReading(op: RaiserOpcode): boolean {
	return match (op) {
		RaiserOpcode.LoadConst | RaiserOpcode.LoadInt | RaiserOpcode.AddI64Imm | RaiserOpcode.SubI64Imm | RaiserOpcode.LoadGlobal | RaiserOpcode.LoadField | RaiserOpcode.LoadSlot | RaiserOpcode.LoadIndex
			| RaiserOpcode.AddI64 | RaiserOpcode.SubI64 | RaiserOpcode.MulI64 | RaiserOpcode.DivI64
			| RaiserOpcode.ModI64 | RaiserOpcode.NegI64
			| RaiserOpcode.AddU64 | RaiserOpcode.SubU64 | RaiserOpcode.MulU64 | RaiserOpcode.DivU64 | RaiserOpcode.ModU64
			| RaiserOpcode.AddF64 | RaiserOpcode.SubF64 | RaiserOpcode.MulF64 | RaiserOpcode.DivF64 | RaiserOpcode.NegF64
			| RaiserOpcode.BitAnd | RaiserOpcode.BitOr | RaiserOpcode.BitXor | RaiserOpcode.BitNot | RaiserOpcode.HiXorLo
			| RaiserOpcode.ShiftLeft | RaiserOpcode.ShiftRight | RaiserOpcode.ShiftRightU
			| RaiserOpcode.Conv | RaiserOpcode.ArrayLen | RaiserOpcode.StrLen | RaiserOpcode.StrCharAt | RaiserOpcode.StrSliceEq | RaiserOpcode.ConcatStr | RaiserOpcode.ConcatStrR | RaiserOpcode.StrByteAt
			| RaiserOpcode.IsKind => true,
		_ => false,
	};
}

function skipsInstructions(op: RaiserOpcode): boolean {
	return match (op) {
		RaiserOpcode.BeqI64 | RaiserOpcode.BneI64 | RaiserOpcode.BltI64 | RaiserOpcode.BleI64
			| RaiserOpcode.BgtI64 | RaiserOpcode.BgeI64
			| RaiserOpcode.BeqI64Imm | RaiserOpcode.BneI64Imm | RaiserOpcode.BltI64Imm | RaiserOpcode.BleI64Imm
			| RaiserOpcode.BgtI64Imm | RaiserOpcode.BgeI64Imm
			| RaiserOpcode.BeqF64 | RaiserOpcode.BneF64 | RaiserOpcode.BltF64 | RaiserOpcode.BleF64
			| RaiserOpcode.BgtF64 | RaiserOpcode.BgeF64
			| RaiserOpcode.EqVal | RaiserOpcode.NeVal | RaiserOpcode.EqStr | RaiserOpcode.NeStr | RaiserOpcode.LtStr | RaiserOpcode.LeStr
			| RaiserOpcode.BltU64 | RaiserOpcode.BleU64 | RaiserOpcode.BTruthy => true,
		_ => false,
	};
}

export function landsPast(inst: RaiserInstruction, at: int32, limit: int32): boolean {
	if (inst.op == RaiserOpcode.Jump) return at + 1 + getSignedAx(inst) >= limit;
	if (isBranchI64(inst.op)) return at + 1 + (branchOffset(inst.c) as int32) >= limit;
	return skipsInstructions(inst.op) && at + 1 + inst.c >= limit;
}

// A width check that rewrites `reg` where it stands: the range stop of a narrow integer, or the
// float32 rounding of an arithmetic result.
function isInPlaceWidth(inst: RaiserInstruction, reg: int32): boolean {
	if (inst.a != reg) return false;
	return inst.op == RaiserOpcode.NarrowS || inst.op == RaiserOpcode.NarrowU
		|| (inst.op == RaiserOpcode.Conv && inst.b == reg);
}

function writesRegAfterReading(inst: RaiserInstruction, reg: int32): boolean {
	return inst.a == reg && writesResultAfterReading(inst.op);
}

// The code from `startPc` computed `reg` and nothing else is read of it afterwards, so the
// instruction that wrote it can write `target` instead when it is the last one (or the last but the
// width check that follows it), reads its operands before writing, and no jump of the expression lands
// past it (a merge of branches has several writers). Returns how many trailing instructions move, 0 for none.
function lastWriteTail(s: RaiserCompState, startPc: int32, reg: int32): int32 {
	const end = s.code.length;
	if (end <= startPc) return 0;
	let tail: int32 = 1;
	if (end - 1 > startPc && isInPlaceWidth(s.code[end - 1], reg) && writesRegAfterReading(s.code[end - 2], reg)) tail = 2;
	else if (!writesRegAfterReading(s.code[end - 1], reg)) return 0;
	const pastWriter = end - tail + 1;
	for (let i = startPc; i < end - tail; i = i + 1) {
		const inst = s.code[i];
		if (landsPast(inst, i, pastWriter)) return 0;
	}
	return tail;
}

// `reg` is where an expression compiled from `startPc` left its value, `firstTemp` the first register
// that expression could allocate: the value is moved to `target` unless its writer can aim there.
export function landResult(
	s: RaiserCompState,
	target: number,
	startPc: int32,
	firstTemp: int32,
	reg: int32,
	shape: RaiserSlotShape | null = null,
): void {
	const words = shape != null ? shapeWords(shape) : 1;
	if (reg == target) return;
	if (shape != null && shape.block) {
		emitInst(s, raiserABC(RaiserOpcode.MoveN, target, reg, words));
		return;
	}
	const reusesShell = classOfReg(s, reg) == RaiserRegClass.Dyn && s.code.length > startPc && s.code[s.code.length - 1].op == RaiserOpcode.LoadSlot;
	const tail = reg >= firstTemp && !reusesShell && classOfReg(s, reg) == classOfReg(s, target as int32) ? lastWriteTail(s, startPc, reg) : 0;
	if (tail > 0) {
		const end = s.code.length;
		s.code[end - tail].a = target;
		if (tail == 2) {
			s.code[end - 1].a = target;
			if (s.code[end - 1].op == RaiserOpcode.Conv) s.code[end - 1].b = target;
		}
		return;
	}
	emitInst(s, raiserABC(RaiserOpcode.Move, target, reg, 0));
}

// A body that cannot fall off its end returns nil only where the code says so: its last instruction
// is a Ret, and no jump, skip or handler lands past it.
function endIsUnreachable(s: RaiserCompState): boolean {
	const end = s.code.length;
	if (end == 0) return false;
	const last = s.code[end - 1].op;
	if (last != RaiserOpcode.Ret && last != RaiserOpcode.RetN) return false;
	for (let i = 0; i < end; i = i + 1) {
		const inst = s.code[i];
		if (landsPast(inst, i, end)) return false;
		if ((inst.op == RaiserOpcode.Try || inst.op == RaiserOpcode.Catch) && i + getBx(inst) + 1 >= end) return false;
	}
	return true;
}

export function emitImplicitReturn(s: RaiserCompState): void {
	if (endIsUnreachable(s)) return;
	emitReturnNothing(s);
}

// A void call's destination is Dyn, and a class initializer's is its receiver's Ref.
export function emitReturnNothing(s: RaiserCompState): void {
	if (s.receiverReg >= 0) {
		emitRet(s, s.receiverReg);
		return;
	}
	if (s.resultShape != null && s.resultShape.block) {
		const zero = allocPackedBlock(s, s.resultShape);
		emitInst(s, raiserABC(RaiserOpcode.ZeroN, zero, s.resultShape.words, 0));
		emitRet(s, zero, s.resultShape);
		return;
	}
	emitInst(s, raiserABC(RaiserOpcode.Ret, nilRegister(s, RaiserRegClass.Dyn), 0, 0));
}

test "a body whose compile queued a fatal refusal is laid out as a trap carrying the refusal, not as the code that refusal left broken" {
	const s = createCompState();
	const word = allocWord(s);
	const ref = allocRef(s);
	queueRaiserCompileError(s.funcMap, "the Raiser tier of std/probe declares 'f' otherwise", 1, 1, true);
	emitInst(s, raiserABC(RaiserOpcode.Move, ref, word, 0));
	const func = createCompiledFunction(s, "probe", 0);
	assert func.code.length == 1 && func.code[0].op == RaiserOpcode.Trap, `${func.code.length} instructions`;
	assert s.funcMap.errors.length == 1, "the refusal is no longer queued for its call site";
}
