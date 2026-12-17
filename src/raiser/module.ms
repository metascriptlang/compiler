// Raiser VM — Module and Function structures

import { RaiserInstruction, RaiserOpcode, RaiserRegClass, raiserABC, raiserABx, packInstruction, inRefFile, RaiserSlotShape, RaiserCallShape, isShapedSite, SHAPED_BLOCK_SITE } from "./bytecode";
import { RaiserValue, RaiserValueKind, RaiserClassType, RaiserConst, raiserInt, constKindOf, constTextHandle, placeClassType } from "./value";
import { VmMemory, createVmMemory } from "./memory";
import { RaiserCopyPlan } from "./valueCopy";
import { layoutRegisters } from "./regs";
import { HostEntry } from "./hostRegistry";

extern function msFloat64Bits(d: float64): int64;

// --- Function ---

export interface RaiserFunction {
	name: string;
	code: RaiserInstruction[];  // registers renumbered into ranks; disasm and tests read it, the VM reads `packed`
	packed: int64[];      // code, packed once by createRaiserFunction
	lines: int32[];       // source line per instruction, 0 = unknown
	inlined: int32[];     // inline site per instruction: 0 for the function's own code, k for inlineSites[k - 1]
	inlineSites: RaiserInlineSite[];
	fieldCache: int32[];  // LoadField/StoreField cached field index per instruction, -1 = miss
	constants: RaiserValue[];
	constWords: int64[];  // constants[i] as the word a Word, Bool or Float register holds (float bits), 0 for any other kind
	hostCache: (HostEntry | null)[];  // CallHost entry resolved once per constant index, null = not resolved yet
	hostCacheBy: int32[];
	unionPlans: (RaiserUnionPlan | null)[];  // UnionConv plan decoded once per constant index, null = not decoded yet
	nameIds: int64[];     // the interned handle of constants[i] when it is a string, -1 otherwise, so a cached field access compares integers
	names: string[];      // constants[i] read as text, "" for a non-string; a cache miss in LoadField and StoreField compares it
	arity: number;
	paramWords: int32;
	callShape: RaiserCallShape | null;
	localsCount: number;
	frameSize: int32;     // slots the frame holds: one per register, the parameters first
	ownRefs: int32[];     // the Ref and Dyn registers, parameters first: the frame holds what each one holds and releases it at exit
	firstLocalRef: int32; // the index in ownRefs of the first register that is not a parameter; those start at zero
	dynRefs: int32[];     // the Dyn registers, parameters first: the only places a box shell lives
	dynParams: int32;     // how many of dynRefs are parameters
	regClasses: RaiserRegClass[];   // class of each register
	regOps: int32[];      // the tagged operand of each register
	blocks: int64[];      // site table: the callee's first slot, argument count, class signature, then a tagged operand per argument
	sigs: int64[];        // sigs[n] is the class signature of the first n registers
	copyPlans: RaiserCopyPlan[];
	classTypes: RaiserClassType[];
	touched: boolean;     // entered since the module's touched list was last taken
	forward: int32;       // -1, or the index of the generation a call to this one runs instead (docs/HCR.md §Per-symbol registry)
}

export enum UnionMemberTest {
	Nil,
	Bool,
	Number,
	Text,
	BigInt,
	Array,
	Object,
	Discriminant,
	Class,
}

export interface RaiserUnionMember {
	allowed: boolean;
	test: UnionMemberTest;
	field: string;   // the discriminant field a Discriminant member reads, "" otherwise
	value: int64;    // the discriminant ordinal, or the packed class key of a Class member
	display: string;
}

export interface RaiserUnionPlan {
	members: RaiserUnionMember[];
}

export interface RaiserInlineSite {
	name: string;    // the inlined routine, as its own frame is named
	parent: int32;   // the site this one was inlined into, 0 for the function itself
	callLine: int32; // the line of the call this site replaced, in its parent
}

export function adoptClassTypes(func: RaiserFunction, types: RaiserClassType[]): void {
	func.classTypes = types;
}

export function assertPacked(func: RaiserFunction): void {
	if (func.packed.length != func.code.length) {
		throw new Error(`internal: function ${func.name} has ${func.code.length} instructions but ${func.packed.length} packed words; its code changed after createRaiserFunction`);
	}
}

// --- Module ---

export interface RaiserModuleRecord {
	name: string;
	init: number;   // function index of the module body; -1 for a module initialized at startup
	requested: int32[];
	hasTLA: boolean;   // a lazy module whose body has a top-level await
}

export interface RaiserExport {
	name: string;
	funcIdx: int32;
	arity: int32;
	sinks: boolean[];
	global: int32;   // the global slot of an exported value; -1 for a function
}

export interface RaiserModule {
	name: string;
	functions: RaiserFunction[];
	entry: number;
	globalCount: int32;
	globalInit: RaiserValue[];
	records: RaiserModuleRecord[];
	exports: RaiserExport[];
	touched: int32[];     // the functions entered since the last takeTouched, each once
	constIndex: Map<string, int64>;
	constMemory: VmMemory;
	classTypes: RaiserClassType[];   // a cell's header names its class by its entry here
	classIds: Map<string, int64>;
}

// --- Constructors ---

export function createRaiserFunction(name: string, code: RaiserInstruction[], constants: RaiserConst[], arity: number, localsCount: number, regCount: number, classes: RaiserRegClass[] | null = null, inlineSites: RaiserInlineSite[] = [], callShape: RaiserCallShape | null = null): RaiserFunction {
	validateCount(name, arity, 65535);
	validateCount(name, regCount, 65535);
	const paramWords = validateCallShape(name, callShape, arity, regCount);
	for (const inst of code) {
		if (inst.op != RaiserOpcode.LoadFieldRequired) continue;
		const index = inst.c;
		if (index != index || index < 0 || index >= constants.length ||
			index != ((index as int32) as number) ||
			constKindOf(constants[index as int32]) != RaiserValueKind.String) {
			throw new Error(`internal: invalid required field name in ${name}`);
		}
	}
	const layout = layoutRegisters(name, code, constants, regCount as int32, classes);
	const packed: int64[] = [];
	const lines: int32[] = [];
	const inlined: int32[] = [];
	const fieldCache: int32[] = [];
	for (const inst of layout.code) {
		packed.push(packInstruction(inst));
		lines.push(inst.line as int32);
		inlined.push(inst.site as int32);
		fieldCache.push(-1);
	}
	const names: string[] = [];
	const hostCache: (HostEntry | null)[] = [];
	const hostCacheBy: int32[] = [];
	const unionPlans: (RaiserUnionPlan | null)[] = [];
	const nameIds: int64[] = [];
	const constWords: int64[] = [];
	const values: RaiserValue[] = [];
	for (const c of constants) {
		if (typeof c == "string") {
			values.push({ kind: RaiserValueKind.String, intVal: 0, floatVal: 0.0 });
			names.push(c);
			nameIds.push(0);
		} else {
			if (c.kind == RaiserValueKind.String) throw new Error(`internal: function ${name} holds a placed string as a constant; a constant stays text until its function is placed in an image`);
			values.push(c);
			names.push("");
			nameIds.push(-1);
		}
		const v = values[values.length - 1];
		constWords.push(v.kind == RaiserValueKind.Float ? msFloat64Bits(v.floatVal) : v.kind == RaiserValueKind.Int || v.kind == RaiserValueKind.Bool ? v.intVal : 0);
		hostCache.push(null);
		hostCacheBy.push(0);
		unionPlans.push(null);
	}
	const ownRefs: int32[] = [];
	const dynRefs: int32[] = [];
	let firstLocalRef: int32 = 0;
	let dynParams: int32 = 0;
	for (let r: int32 = 0; r < regCount; r += 1) {
		if (!inRefFile(layout.regClasses[r])) continue;
		ownRefs.push(r);
		if (r < paramWords) firstLocalRef += 1;
		if (layout.regClasses[r] != RaiserRegClass.Dyn) continue;
		dynRefs.push(r);
		if (r < paramWords) dynParams += 1;
	}
	const func: RaiserFunction = { name, code: layout.code, packed, lines, inlined, inlineSites, fieldCache, constants: values, constWords, hostCache, hostCacheBy, unionPlans, nameIds, names, arity, paramWords, callShape, localsCount, frameSize: regCount as int32, ownRefs, firstLocalRef, dynRefs, dynParams, regClasses: layout.regClasses, regOps: layout.regOps, blocks: layout.blocks, sigs: callShape == null ? layout.sigs : [], copyPlans: [], classTypes: [], touched: false, forward: -1 };
	validateShapeClasses(func);
	bindReturns(func);
	return func;
}

function validateCount(name: string, value: number, limit: number): void {
	if (value != value || value < 0 || value > limit ||
		value != ((value as int32) as number)) {
		throw new Error(`internal: invalid span ABI count ${value} in ${name}`);
	}
}

function validateSlotShape(name: string, shape: RaiserSlotShape): void {
	validateCount(name, shape.words, 65535);
	if (shape.words < 1 || !shape.block && shape.words != 1) {
		throw new Error(`internal: invalid span ABI slot shape in ${name}`);
	}
}

function validateCallShape(name: string, shape: RaiserCallShape | null,
	arity: number, regCount: number): int32 {
	if (shape == null) {
		if (arity > regCount) throw new Error(`internal: parameter prefix exceeds frame in ${name}`);
		return arity as int32;
	}
	if (shape.params.length != arity) {
		throw new Error(`internal: span ABI logical arity mismatch in ${name}`);
	}
	validateSlotShape(name, shape.result);
	if (shape.result.words > regCount) throw new Error(`internal: span ABI result exceeds frame in ${name}`);
	let words: int32 = 0;
	for (const param of shape.params) {
		validateSlotShape(name, param);
		words += param.words as int32;
		if (words > regCount) throw new Error(`internal: span ABI parameter prefix exceeds frame in ${name}`);
	}
	return words;
}

function validateShapeClasses(func: RaiserFunction): void {
	const shape = func.callShape;
	if (shape == null) {
		for (const inst of func.code) {
			if (inst.op == RaiserOpcode.RetN) throw new Error(`internal: RetN requires span ABI shape in ${func.name}`);
		}
		return;
	}
	let first: int32 = 0;
	for (const param of shape.params) {
		for (let i = 0; i < param.words; i += 1) {
			if (param.block && func.regClasses[first + i] != RaiserRegClass.Word) {
				throw new Error(`internal: span ABI block parameter needs Word storage in ${func.name}`);
			}
		}
		first += param.words as int32;
	}
	for (const inst of func.code) {
		if (inst.op == RaiserOpcode.Ret && shape.result.block ||
			inst.op == RaiserOpcode.RetN && (!shape.result.block || inst.b != shape.result.words)) {
			throw new Error(`internal: span ABI return shape mismatch in ${func.name}`);
		}
	}
}

export function callSiteMatches(caller: RaiserFunction, dest: int32,
	site: int32, callee: RaiserFunction): boolean {
	const signature = caller.blocks[site + 2];
	if (!isShapedSite(signature)) return callee.callShape == null;
	const shape = callee.callShape;
	if (shape == null || (signature == SHAPED_BLOCK_SITE) != shape.result.block ||
		caller.blocks[site] - (dest >> 3) != (shape.result.words as int64) ||
		caller.blocks[site + 1] != (callee.paramWords as int64)) return false;
	for (let i = 0; i < callee.paramWords; i += 1) {
		if (((caller.blocks[site + 3 + i] as int32) & 7) != (callee.regOps[i] & 7)) return false;
	}
	return true;
}

export function createRaiserModule(name: string, functions: RaiserFunction[], entry: number, classIds: Map<string, int64> = new Map<string, int64>()): RaiserModule {
	const mod: RaiserModule = { name, functions, entry, globalCount: 0, globalInit: [], records: [], exports: [], touched: [], constIndex: new Map<string, int64>(), constMemory: createVmMemory(), classTypes: [], classIds };
	for (const func of functions) {
		assertPacked(func);
		placeFunction(mod, func);
		bindDirectCalls(func, functions);
	}
	return mod;
}

// Adds the functions a reload links after the ones the module holds, binding each call they make against the whole table.
export function appendFunctions(mod: RaiserModule, added: RaiserFunction[]): void {
	for (const func of added) {
		assertPacked(func);
		placeFunction(mod, func);
		mod.functions.push(func);
	}
	for (const func of added) bindDirectCalls(func, mod.functions);
}

export function raiserConstString(mod: RaiserModule, text: string): RaiserValue {
	return { kind: RaiserValueKind.String, intVal: constTextHandle(mod.constIndex, mod.constMemory, text), floatVal: 0.0 };
}

// A function's text constants and the field names of the class types it lays out become the image's constant strings.
export function placeFunction(mod: RaiserModule, func: RaiserFunction): void {
	for (let i = 0; i < func.constants.length; i += 1) {
		if (func.constants[i].kind != RaiserValueKind.String) continue;
		const handle = constTextHandle(mod.constIndex, mod.constMemory, func.names[i]);
		if (func.nameIds[i] != 0 && func.nameIds[i] != handle) throw new Error(`internal: function ${func.name} is placed in a second image`);
		func.constants[i] = { kind: RaiserValueKind.String, intVal: handle, floatVal: 0.0 };
		func.nameIds[i] = handle;
	}
	for (const t of func.classTypes) {
		for (let i = 0; i < t.fields.length; i += 1) {
			const handle = constTextHandle(mod.constIndex, mod.constMemory, t.fields[i]);
			if (t.fieldIds[i] != 0 && t.fieldIds[i] != handle) throw new Error(`internal: class type ${t.name} is placed in a second image`);
			t.fieldIds[i] = handle;
		}
		placeClassType(mod.classTypes, t);
	}
}

// The index a call to `funcIdx` runs: a replaced generation forwards to the current one.
export function currentBody(mod: RaiserModule, funcIdx: number): number {
	const forward = mod.functions[funcIdx].forward;
	return forward >= 0 ? forward : funcIdx;
}

export function touchFunction(mod: RaiserModule, func: RaiserFunction, funcIdx: int32): void {
	func.touched = true;
	mod.touched.push(funcIdx);
}

// The functions entered since the previous call, so a caller that takes the list before and after a run
// learns every routine the run executed.
export function takeTouched(mod: RaiserModule): int32[] {
	const taken = mod.touched;
	for (const idx of taken) {
		if (idx < mod.functions.length) mod.functions[idx].touched = false;
	}
	mod.touched = [];
	return taken;
}

export function retouch(mod: RaiserModule, funcIdxs: int32[]): void {
	for (const idx of funcIdxs) {
		if (idx < mod.functions.length && !mod.functions[idx].touched) touchFunction(mod, mod.functions[idx], idx);
	}
}

function bindDirectCalls(func: RaiserFunction, functions: RaiserFunction[]): void {
	for (let pc = 0; pc < func.code.length; pc += 1) {
		const inst = func.code[pc];
		if (inst.op != RaiserOpcode.Call && inst.op != RaiserOpcode.CallDirect) continue;
		if (inst.op == RaiserOpcode.CallDirect) {
			inst.op = RaiserOpcode.Call;
			func.packed[pc] = packInstruction(inst);
		}
		if (inst.b < 0 || inst.b >= functions.length) continue;
		const callee = functions[inst.b];
		const site = inst.c as int32;
		const argc = func.blocks[site + 1];
		if (!callSiteMatches(func, inst.a as int32, site, callee)) continue;
		if (!isShapedSite(func.blocks[site + 2]) && (argc >= callee.sigs.length || callee.sigs[argc as int32] != func.blocks[site + 2])) continue;
		inst.op = RaiserOpcode.CallDirect;
		func.packed[pc] = packInstruction(inst);
	}
}

// A packed Ret carries what its frame releases: C the owned ref count times two, plus one when the function opens a handler
// and the Ret must check for one still open.
function bindReturns(func: RaiserFunction): void {
	let opensHandler: int32 = 0;
	for (const inst of func.code) {
		if (inst.op == RaiserOpcode.Try) opensHandler = 1;
	}
	const owned = func.ownRefs.length as int32;
	for (let pc = 0; pc < func.code.length; pc += 1) {
		const inst = func.code[pc];
		if (inst.op != RaiserOpcode.Ret) continue;
		func.packed[pc] = packInstruction(raiserABC(RaiserOpcode.Ret, inst.a, 0, owned * 2 + opensHandler));
	}
}

// --- Test Helper ---
// Build a single-function module from raw instructions + constants.
// Used by every ops test file to avoid boilerplate.

export function makeTestModule(code: RaiserInstruction[], constants: RaiserConst[]): RaiserModule {
	const func = createRaiserFunction("test", code, constants, 0, 0, 16);
	const funcs: RaiserFunction[] = [func];
	return createRaiserModule("test", funcs, 0);
}

// --- Accessors ---
// Helper functions to access module/function internals safely.
// Function params generate pointer access (DRC workaround).

export function getFuncName(func: RaiserFunction): string {
	return func.name;
}

export function getFuncCodeLen(func: RaiserFunction): number {
	return func.code.length;
}

export function getFuncConstLen(func: RaiserFunction): number {
	return func.constants.length;
}

export function getFuncInst(func: RaiserFunction, idx: number): RaiserInstruction {
	return func.code[idx];
}

export function getFuncConst(func: RaiserFunction, idx: number): RaiserValue {
	return func.constants[idx];
}

export function getModuleFunc(mod: RaiserModule, idx: number): RaiserFunction {
	return mod.functions[idx];
}

export function getModuleEntry(mod: RaiserModule): RaiserFunction {
	const idx = mod.entry;
	return mod.functions[idx];
}

// --- Tests ---
test "span ABI shape keeps logical arity and physical prefix separate" {
	const shape: RaiserCallShape = {
		params: [{ words: 1, block: false }, { words: 3, block: true }],
		result: { words: 2, block: true },
	};
	const func = createRaiserFunction("span", [
		raiserABC(RaiserOpcode.RetN, 1, 2, 0),
	], [], 2, 0, 5, [RaiserRegClass.Word, RaiserRegClass.Word,
		RaiserRegClass.Word, RaiserRegClass.Word, RaiserRegClass.Ref],
		[], shape);
	assert func.arity == 2 && func.paramWords == 4;
	assert func.ownRefs.length == 1 && func.ownRefs[0] == 4;
}

function spanShapeRefusal(shape: RaiserCallShape, arity: number,
	classes: RaiserRegClass[]): string {
	try {
		createRaiserFunction("badSpan", [], [], arity, 0,
			classes.length, classes, [], shape);
	} catch (e) { return e.message; }
	return "";
}

test "span ABI validates shape counts before narrowing in every mode" {
	for (const words of [0, -1, 1.5, NaN, Infinity, -Infinity, 65536]) {
		const error = spanShapeRefusal({
			params: [{ words, block: true }],
			result: { words: 1, block: true },
		}, 1, [RaiserRegClass.Word]);
		assert error.includes("span ABI"), `${words}: ${error}`;
	}
}

test "span ABI rejects arity scalar extent block class and frame overflow" {
	const block: RaiserSlotShape = { words: 2, block: true };
	const scalar: RaiserSlotShape = { words: 1, block: false };
	assert spanShapeRefusal({ params: [block], result: scalar }, 2,
		[RaiserRegClass.Word, RaiserRegClass.Word]).includes("arity");
	assert spanShapeRefusal({ params: [{ words: 2, block: false }], result: scalar },
		1, [RaiserRegClass.Word, RaiserRegClass.Word]).includes("slot shape");
	assert spanShapeRefusal({ params: [block], result: scalar }, 1,
		[RaiserRegClass.Word]).includes("prefix");
	assert spanShapeRefusal({ params: [scalar], result: block }, 1,
		[RaiserRegClass.Word]).includes("result exceeds");
	assert spanShapeRefusal({ params: [block], result: scalar }, 1,
		[RaiserRegClass.Word, RaiserRegClass.Ref]).includes("Word storage");
}

test "a function lists its Dyn registers, parameters first, apart from its Ref ones" {
	const halt: RaiserInstruction[] = [raiserABC(RaiserOpcode.Halt, 0, 0, 0)];
	const plain = createRaiserFunction("plain", halt, [], 0, 0, 3, [RaiserRegClass.Word, RaiserRegClass.Ref, RaiserRegClass.Float]);
	assert plain.dynRefs.length == 0 && plain.dynParams == 0 && plain.ownRefs.length == 1;
	const dyn = createRaiserFunction("dyn", halt, [], 3, 0, 5, [RaiserRegClass.Ref, RaiserRegClass.Dyn, RaiserRegClass.Word, RaiserRegClass.Dyn, RaiserRegClass.Ref]);
	assert dyn.ownRefs.length == 4 && dyn.firstLocalRef == 2;
	assert dyn.dynRefs.length == 2 && dyn.dynRefs[0] == 1 && dyn.dynRefs[1] == 3 && dyn.dynParams == 1;
}

test "create function" {
	const code: RaiserInstruction[] = [
		raiserABC(RaiserOpcode.Halt, 0, 0, 0),
	];
	const consts: RaiserConst[] = [];
	const func = createRaiserFunction("main", code, consts, 0, 0, 4);
	assert getFuncName(func) == "main";
	assert getFuncCodeLen(func) == 1;
	assert getFuncConstLen(func) == 0;
	assert func.arity == 0;
	assert func.frameSize == 4;
}

test "function with constants" {
	const code: RaiserInstruction[] = [
		raiserABx(RaiserOpcode.LoadConst, 0, 0),
		raiserABC(RaiserOpcode.Halt, 0, 0, 0),
	];
	const consts: RaiserConst[] = [raiserInt(42)];
	const func = createRaiserFunction("f", code, consts, 0, 1, 4);
	assert getFuncCodeLen(func) == 2;
	assert getFuncConstLen(func) == 1;
	const c0 = getFuncConst(func, 0);
	assert c0.intVal == 42;
}

test "create module" {
	const mod = makeTestModule(
		[raiserABC(RaiserOpcode.Halt, 0, 0, 0)],
		[]
	);
	assert mod.name == "test";
	assert mod.functions.length == 1;
	assert mod.entry == 0;
}

test "module entry function" {
	const mod = makeTestModule(
		[
			raiserABx(RaiserOpcode.LoadConst, 0, 0),
			raiserABC(RaiserOpcode.Halt, 0, 0, 0),
		],
		[raiserInt(99)]
	);
	const entry = getModuleEntry(mod);
	assert getFuncName(entry) == "test";
	assert getFuncCodeLen(entry) == 2;
	const inst0 = getFuncInst(entry, 0);
	assert inst0.op == RaiserOpcode.LoadConstW;
}

function loadsText(text: string): RaiserFunction {
	return createRaiserFunction("f", [raiserABx(RaiserOpcode.LoadConst, 0, 0), raiserABC(RaiserOpcode.Halt, 0, 0, 0)], [text], 0, 0, 1, [RaiserRegClass.Ref]);
}

test "a text constant is interned in the image its function is placed in, so two images share no constant" {
	const a = createRaiserModule("a", [loadsText("shared text")], 0);
	const b = createRaiserModule("b", [loadsText("shared text")], 0);
	const inA = getFuncConst(a.functions[0], 0);
	const inB = getFuncConst(b.functions[0], 0);
	assert inA.kind == RaiserValueKind.String && inB.kind == RaiserValueKind.String;
	assert inA.intVal != inB.intVal && a.functions[0].nameIds[0] == inA.intVal && b.functions[0].nameIds[0] == inB.intVal;
	assert raiserConstString(a, "shared text").intVal == inA.intVal && raiserConstString(b, "shared text").intVal == inB.intVal;
	assert a.constIndex.size == 1 && b.constIndex.size == 1;
	appendFunctions(a, [loadsText("added later"), loadsText("shared text")]);
	assert getFuncConst(a.functions[2], 0).intVal == inA.intVal && a.constIndex.size == 2 && b.constIndex.size == 1;
	assert raiserConstString(a, "").intVal == raiserConstString(b, "").intVal && raiserConstString(a, "x").intVal == raiserConstString(b, "x").intVal;
}

test "a function placed in a second image is refused by name" {
	const f = loadsText("once");
	const first = createRaiserModule("first", [f], 0);
	let refused = "";
	try { createRaiserModule("second", [f], 0); } catch (e) { refused = e.message; }
	assert refused.includes("function f is placed in a second image") && first.constIndex.size == 1, refused;
}
