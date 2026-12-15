import {
	Type,
	TypeKind,
	Symbol,
	SymbolKind,
	SymbolFlag,
	Node,
	NodeKind,
	NodeFlag,
	FunctionDeclData,
	SourceLocation,
	makeLoc,
	BuiltinKind,
} from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import {
	ExportedSymInfo,
	LIFECYCLE_HOOK_NAMES,
	isExtensionRoutine,
	isGenericFn,
	lifecycleHookOp,
} from "../../checker/context";
import { lookupInstanceHook } from "../../checker/instantiate";
import { firstPrivateField } from "../../checker/visibility";
import { callbackOnlyCalled } from "../../checker/sendable";
import { hasFlag } from "../../checker/symbol";
import {
	PEEL_ALIAS,
	awaitedType,
	classParentOf,
	getAttachedOp,
	getBuiltinKind,
	hasGenericParams,
	isAtomicRef,
	isAwaitable,
	isJsKeptFunction,
	isLockedRef,
	isMaybeType,
	isOutParam,
	isReadonlyView,
	isStdCollection,
	isStructType,
	enumOrdinalBounds,
	enumStorageKind,
	literalBase,
	peelThrough,
	runtimeClassSym,
	typeDisplayNameUnprofiled,
	typedArrayElement,
	unwrapMaybeType,
	unwrapRefNullUnion,
} from "../../checker/types";
import { dirname, relative } from "std/fs/path";
import { BoundaryKind, ScalarFacts, scalarFacts, signatureLetter } from "./boundaryKinds";

function storedInline(kind: BoundaryKind): boolean {
	return (kind as int32) <= (BoundaryKind.F64 as int32);
}

export interface BoundaryEnum {
	name: string;
	low: int32;
	high: int32;
}

export interface BoundaryLeaf {
	path: string[];
	kind: BoundaryKind;
	nullable: boolean;
	enumOf: BoundaryEnum | null;
	error?: boolean;
}

export interface BoundaryErrorClass {
	name: string;
	sym: Symbol;
	modulePath: string;
	leaves: BoundaryLeaf[];
	depth: int32;
	jsRef: string;
}

function stringLeaf(name: string): BoundaryLeaf {
	return { path: [name], kind: BoundaryKind.String, nullable: false, enumOf: null };
}

export const STD_ERROR_LEAVES: BoundaryLeaf[] = [stringLeaf("message"), stringLeaf("name")];

export enum BoundaryMode {
	Copied,
	Shared,
	Borrowed,
	Kept,
	Ref,
	Out,
}

export interface BoundaryCallback {
	params: BoundaryKind[];
	nullables: boolean[];
	elements: BoundaryKind[];
	modes: BoundaryMode[];
	enums: (BoundaryEnum | null)[];
	result: BoundaryKind;
	resultEnum: BoundaryEnum | null;
	resultNullable?: boolean;
	resultAwaited?: boolean;
	objects?: (string | null)[];
	resultObject?: string | null;
	closures?: (BoundaryCallback | null)[];
	keptClosures?: boolean[];
	closureNames?: string[];
	held?: HeldMember | null;
	signature: string;
}

export function closureKeyOf(cb: BoundaryCallback): string {
	let key = (cb.resultObject != null ? "Obj_" + cb.resultObject : BoundaryKind[cb.result]) + (cb.resultNullable == true ? "N" : "");
	for (let i = 0; i < cb.params.length; i += 1) {
		const held = cb.objects == null ? null : cb.objects![i];
		key += "_" + (cb.nullables[i] ? "N" : "") + (held != null ? "Obj_" + held : BoundaryKind[cb.params[i]]);
	}
	return key;
}

export function closureKept(cb: BoundaryCallback, i: int32): boolean {
	return cb.keptClosures != null && cb.keptClosures![i];
}

export function keptSymbolOf(n: int32, i: int32): string {
	return `msb_fnk_${n}_${i}`;
}

export function wireClosureOf(cb: BoundaryCallback): BoundaryCallback {
	return {
		params: cb.params,
		nullables: cb.nullables,
		elements: cb.elements,
		modes: cb.modes,
		enums: cb.enums.map((e) => null),
		result: cb.result,
		resultEnum: null,
		resultNullable: cb.resultNullable,
		objects: cb.objects,
		resultObject: cb.resultObject,
		signature: cb.signature,
	};
}

export function closureHasEnum(cb: BoundaryCallback): boolean {
	return cb.resultEnum != null || cb.enums.some((e) => e != null);
}

export enum HeldAccess {
	Call,
	Get,
	Set,
	New,
	Static,
	Kind,
}

export interface HeldMember {
	cls: string;
	access: HeldAccess;
	name: string;
}

export function holdsJsObject(cb: BoundaryCallback): boolean {
	if (cb.closures != null && cb.closures!.some((k) => k != null && holdsJsObject(k!))) return true;
	return cb.resultObject != null || (cb.objects != null && cb.objects!.some((o) => o != null));
}

export function crossesJsObject(f: BoundaryFunction): boolean {
	if (f.result == BoundaryKind.Object) return true;
	return f.params.some((p) => {
		return p.kind == BoundaryKind.Object
			|| (p.callback != null && holdsJsObject(p.callback!));
	});
}

export function waitKeyOf(cb: BoundaryCallback): string {
	const kind = cb.resultObject != null ? "Obj_" + cb.resultObject : BoundaryKind[cb.result];
	return kind + (cb.resultNullable == true ? "N" : "");
}

export interface BoundaryParam {
	name: string;
	kind: BoundaryKind;
	nullable: boolean;
	mode: BoundaryMode;
	callback: BoundaryCallback | null;
	leaves: BoundaryLeaf[];
	element: BoundaryKind;
	handle: string | null;
	enumOf: BoundaryEnum | null;
	keptLabel: string | null;
	structName: string | null;
	object: string | null;
}

export enum MemberAccess {
	Call,
	Get,
	Set,
	New,
}

export interface BoundaryMember {
	classKey: string;
	property: string;
	jsName: string;
	access: MemberAccess;
	accessor?: string | null;
}

export interface BoundaryFunction {
	modulePath: string;
	moduleKey: string;
	name: string;
	overloadIndex: int32;
	exportSymbol: string;
	params: BoundaryParam[];
	result: BoundaryKind;
	resultNullable: boolean;
	resultLeaves: BoundaryLeaf[];
	resultElement: BoundaryKind;
	resultHandle: string | null;
	resultLabel: string;
	resultClass: string;
	resultEnum: BoundaryEnum | null;
	member?: BoundaryMember | null;
	initializes?: boolean;
	awaits?: boolean;
	resultStruct?: string | null;
	closure?: string;
}

export interface BoundaryRefusal {
	file: string;
	code: string;
	message: string;
	line: int32;
	column: int32;
	endLine: int32;
	endColumn: int32;
}

export interface Manifest {
	functions: BoundaryFunction[];
	errors: BoundaryRefusal[];
	handles: Symbol[];
	errorClasses?: BoundaryErrorClass[];
}

interface Collector {
	instantiation: InstantiationState;
	errors: BoundaryRefusal[];
	fnName: string;
	modulePath: string;
	entryPath: string;
	at: SourceLocation;
	exports: ExportedSymInfo[];
	handles: Symbol[];
	jsObjectOf: JsObjectOf | null;
	stdError: Symbol | null;
}

export type JsObjectOf = (t: Type) => string | null;

export function writesBack(p: BoundaryParam): boolean {
	return p.mode == BoundaryMode.Ref || p.mode == BoundaryMode.Out;
}

export function leafLetters(leaves: BoundaryLeaf[]): string {
	let letters = "";
	for (const leaf of leaves) {
		letters += (leaf.nullable ? "i" : "") + signatureLetter(leaf.kind);
	}
	return letters;
}

export function isRows(kind: BoundaryKind, element: BoundaryKind): boolean {
	return kind == BoundaryKind.Vec
		&& (element == BoundaryKind.String || element == BoundaryKind.Struct);
}

export enum RowRole {
	Flag,
	Value,
	Ptr,
	Len,
}

export interface RowColumn {
	leaf: int32;
	role: RowRole;
	kind: BoundaryKind;
}

export function rowColumns(leaves: BoundaryLeaf[]): RowColumn[] {
	const columns: RowColumn[] = [];
	for (let j = 0; j < leaves.length; j += 1) {
		const leaf = leaves[j];
		if (leaf.nullable) columns.push({ leaf: j, role: RowRole.Flag, kind: BoundaryKind.U8 });
		if (leaf.kind == BoundaryKind.String) {
			columns.push({ leaf: j, role: RowRole.Ptr, kind: BoundaryKind.U32 });
			columns.push({ leaf: j, role: RowRole.Len, kind: BoundaryKind.I32 });
		} else {
			columns.push({ leaf: j, role: RowRole.Value, kind: leaf.kind });
		}
	}
	return columns;
}

export function rowLettersOf(leaves: BoundaryLeaf[]): string {
	return "p".repeat(rowColumns(leaves).length);
}

const SLOT_LETTERS = "ijfd";

export function structResultInSlots(f: BoundaryFunction): boolean {
	if (f.result != BoundaryKind.Struct) return false;
	const letters = leafLetters(f.resultLeaves);
	for (let i = 0; i < letters.length; i += 1) {
		if (!SLOT_LETTERS.includes(letters.slice(i, i + 1))) return false;
	}
	return true;
}

export function fieldInWasmMemory(f: BoundaryFunction): BoundaryKind {
	if (f.member == null) return BoundaryKind.Void;
	if (f.member!.access == MemberAccess.Get) {
		return storedInline(f.result) && !f.resultNullable ? f.result : BoundaryKind.Void;
	}
	if (f.member!.access != MemberAccess.Set || f.params.length != 2) return BoundaryKind.Void;
	const value = f.params[1];
	return storedInline(value.kind) && !value.nullable ? value.kind : BoundaryKind.Void;
}

export function wholeTypedHeap(f: BoundaryFunction): ScalarFacts | null {
	if (f.result != BoundaryKind.Typed) return null;
	const facts = scalarFacts(f.resultElement, "typed array result");
	return facts.typedArray == f.resultClass ? facts : null;
}

export function allocatesInWasm(f: BoundaryFunction): boolean {
	return copiesArgsIn(f) || structResultInSlots(f);
}

export function copiesArgsIn(f: BoundaryFunction): boolean {
	for (const p of f.params) {
		if (crossesAsPointerAndLength(p.kind)) return true;
		if (p.kind == BoundaryKind.Struct) {
			for (const leaf of p.leaves) {
				if (leaf.kind == BoundaryKind.String) return true;
			}
		}
	}
	return false;
}

function hex2(b: int32): string {
	const digits = "0123456789abcdef";
	const high = b >> 4;
	const low = b & 15;
	return digits.slice(high, high + 1) + digits.slice(low, low + 1);
}

export function moduleKeyOf(modulePath: string, entryPath: string): string {
	const rel = relative(dirname(entryPath), modulePath);
	const dot = rel.lastIndexOf(".");
	const stem = dot > rel.lastIndexOf("/") ? rel.slice(0, dot) : rel;
	let key = "";
	for (let i = 0; i < stem.byteLength; i += 1) {
		const b = stem.byteAt(i);
		const alnum = (b >= 48 && b <= 57)
			|| (b >= 65 && b <= 90)
			|| (b >= 97 && b <= 122);
		if (alnum) key += stem.slice(i, i + 1);
		else if (b == 95) key += "__";
		else if (b == 47) key += "_s";
		else key += "_x" + hex2(b);
	}
	return key;
}

function scalarKind(t: Type): BoundaryKind | null {
	switch (t.kind) {
		case TypeKind.Boolean: return BoundaryKind.Bool;
		case TypeKind.Int8: return BoundaryKind.I8;
		case TypeKind.Int16: return BoundaryKind.I16;
		case TypeKind.Int32: return BoundaryKind.I32;
		case TypeKind.Int64: return BoundaryKind.I64;
		case TypeKind.Uint8: return BoundaryKind.U8;
		case TypeKind.Uint16: return BoundaryKind.U16;
		case TypeKind.Uint32: return BoundaryKind.U32;
		case TypeKind.Uint64: return BoundaryKind.U64;
		case TypeKind.Float32: return BoundaryKind.F32;
		case TypeKind.Float64:
		case TypeKind.Number:
			return BoundaryKind.F64;
		default: return null;
	}
}

function peeled(t: Type): Type {
	return peelThrough(t, PEEL_ALIAS) ?? t;
}

function payloadOf(t: Type): Type {
	return isMaybeType(t) ? peeled(unwrapMaybeType(t)) : t;
}

function describe(t: Type): string {
	if (isMaybeType(t)) {
		return typeDisplayNameUnprofiled(payloadOf(t)) + " | null";
	}
	return typeDisplayNameUnprofiled(t);
}

function isVoidType(t: Type | null): boolean {
	if (t == null) return true;
	const p = peeled(t);
	return p.kind == TypeKind.Void || p.kind == TypeKind.None;
}

function refuseAt(c: Collector, code: string, message: string): void {
	c.errors.push({
		file: c.modulePath,
		code,
		message,
		line: c.at.line,
		column: c.at.column,
		endLine: c.at.endLine,
		endColumn: c.at.endColumn,
	});
}

function cannotCross(c: Collector, code: string, detail: string): void {
	const subject = `'${c.fnName}' in '${c.modulePath}'`;
	refuseAt(c, code, `${subject} cannot cross the JS/wasm boundary: ${detail}`);
}

function refuse(
	c: Collector,
	code: string,
	what: string,
	t: Type,
	why: string,
): void {
	cannotCross(c, code, `${what} has type '${describe(t)}', ${why}`);
}

export function isHandleType(t: Type): boolean {
	return getBuiltinKind(t) == BuiltinKind.FfiHandle;
}

export function handleTarget(t: Type): Type | null {
	if (t.kind != TypeKind.GenericInstance || t.typeChildren.length != 1) {
		return null;
	}
	const arg = peeled(t.typeChildren[0]);
	return arg.kind == TypeKind.Ref && arg.typeReturn != null
		? peeled(arg.typeReturn!)
		: arg;
}

function isClassTarget(target: Type): boolean {
	return target.sym != null && target.sym!.symbolKind == SymbolKind.Class;
}

export function vecBoxElement(target: Type): BoundaryKind | null {
	if (getBuiltinKind(target) != BuiltinKind.FfiVecBox) return null;
	if (target.typeChildren.length != 1) return null;
	const k = scalarKind(peeled(target.typeChildren[0]));
	return k == BoundaryKind.Bool ? null : k;
}

function isVecBox(target: Type): boolean {
	return getBuiltinKind(target) == BuiltinKind.FfiVecBox;
}

function isExportedTarget(c: Collector, target: Type): boolean {
	if (target.sym == null) return false;
	for (const e of c.exports) {
		if (e.sym == target.sym) return true;
	}
	return false;
}

function handleRefusal(
	c: Collector,
	code: string,
	what: string,
	text: string,
): null {
	cannotCross(c, code, `${what}: ${text}`);
	return null;
}

function handleCallbackRefusal(c: Collector, what: string, t: Type): void {
	refuse(
		c,
		"handle-callback",
		what,
		t,
		"and Handle<T> as a callback parameter or result is not supported: "
			+ "pass the values it holds as parameters, or return them",
	);
}

export function isKeptType(t: Type): boolean {
	return isJsKeptFunction(payloadOf(peeled(t)));
}

const KEPT_EXPORT_WHY = "and a JsFunction is made by wasm code and handed to a JS function; "
	+ "it is not a parameter or result of an exported function: pass the function "
	+ "it wraps, borrowed for the call, or keep the owner in the wasm half";

function checkHandle(
	c: Collector,
	what: string,
	t: Type,
	nullable: boolean,
): string | null {
	if (nullable) {
		handleRefusal(c, "handle-null", what, "nullable Handle<T> is not supported");
		return null;
	}
	const target = handleTarget(t);
	const box = target != null && isVecBox(target);
	const usable = target != null
		&& (box ? vecBoxElement(target) != null : isClassTarget(target));
	if (target == null || !usable) {
		const shown = describe(t);
		const text = `${shown}: T must be an exported class, `
			+ "as in Handle<Counter>";
		handleRefusal(c, "handle-target", what, text);
		return null;
	}
	const name = describe(target);
	if (!box && !isExportedTarget(c, target)) {
		const text = `Handle<${name}>: ${name} must be exported to cross`;
		handleRefusal(c, "handle-unexported", what, text);
		return null;
	}
	const sym = box ? target.typeExtra!.sym! : target.sym!;
	if (!c.handles.includes(sym)) c.handles.push(sym);
	return name;
}

function handleElementOf(t: Type): BoundaryKind {
	return vecBoxElement(handleTarget(t)!) ?? BoundaryKind.Void;
}

function enumStorage(t: Type): BoundaryKind {
	return match (enumStorageKind(t)) {
		TypeKind.Uint8 => BoundaryKind.U8,
		TypeKind.Uint16 => BoundaryKind.U16,
		TypeKind.Int32 => BoundaryKind.I32,
		_ => {
			throw new Error(`internal: enum ${describe(t)} has no boundary storage kind`);
		},
	};
}

function enumOf(c: Collector, what: string, t: Type): BoundaryEnum | null {
	const name = describe(t);
	if (!isExportedTarget(c, t)) {
		cannotCross(
			c,
			"enum-unexported",
			`${what.endsWith(",") ? what.slice(0, what.length - 1) : what}: ${name} must be exported by this module to cross: export it, `
				+ `or re-export it with export { ${name} }`,
		);
		return null;
	}
	const bounds = enumOrdinalBounds(t);
	return { name, low: bounds[0], high: bounds[1] };
}

interface HeldObject {
	name: string;
	nullable: boolean;
}

function heldObjectOf(c: Collector, declared: Type): HeldObject | null {
	if (c.jsObjectOf == null) return null;
	const nullRef = declared.kind == TypeKind.Union
		? unwrapRefNullUnion(declared)
		: null;
	const name = c.jsObjectOf!(classTargetOf(nullRef ?? payloadOf(declared)));
	if (name == null) return null;
	return { name: name!, nullable: nullRef != null || isMaybeType(declared) };
}

function callbackValueKind(pt: Type): BoundaryKind | null {
	if (isMaybeType(pt)) return null;
	return pt.kind == TypeKind.String ? BoundaryKind.String : scalarKind(pt);
}

function callbackParamMode(k: BoundaryKind, pt: Type): BoundaryMode {
	if (k != BoundaryKind.Span) return BoundaryMode.Copied;
	return isReadonlyView(pt) ? BoundaryMode.Borrowed : BoundaryMode.Shared;
}

function arrayFix(pt: Type): string {
	if (pt.kind != TypeKind.Array) return "";
	return "; a Vec of strings or structs crosses only as a parameter or result "
		+ "of an exported function, so call the callback once per element";
}

function callbackOf(
	c: Collector,
	what: string,
	t: Type,
	role: string = "a callback crossing the boundary",
	awaitable: boolean = false,
	closuresLent: boolean = false,
	isLent: boolean = false,
	kept: boolean = false,
): BoundaryCallback | null {
	let ok = true;
	const closures: (BoundaryCallback | null)[] = [];
	const keptClosures: boolean[] = [];
	const closureNames: string[] = [];
	const params: BoundaryKind[] = [];
	const nullables: boolean[] = [];
	const elements: BoundaryKind[] = [];
	const modes: BoundaryMode[] = [];
	const enums: (BoundaryEnum | null)[] = [];
	const objects: (string | null)[] = [];
	const objectAt = (t: Type): string | null => c.jsObjectOf == null ? null : c.jsObjectOf!(classTargetOf(t));
	const nullRefOf = (t: Type): Type | null => t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
	const orObject = c.jsObjectOf == null ? "" : ", or an extern class declared for JS only";
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		const declared = peeled(t.typeChildren[i]);
		if (isModeWrapper(declared)) {
			const mode = modeWord(declared);
			const shown = describe(peeled(declared.typeReturn!));
			const why = mode == "sink"
				? `and ${role} takes its parameters as `
					+ "copies, so it has nothing to take ownership of: drop 'sink'"
				: `and ${role} cannot write a variable of its `
					+ `wasm caller: drop '${mode}' and return the value from the callback`;
			cannotCross(c, "callback-param-mode", `parameter ${i + 1} of ${what} is '${mode} ${shown}', ${why}`);
			ok = false;
			continue;
		}
		const nullable = isMaybeType(declared);
		const pt = payloadOf(declared);
		const nullRef = nullRefOf(declared);
		const held = objectAt(nullRef ?? pt);
		if (isJsKeptFunction(pt)) {
			const own = `closure parameter ${i + 1} of ${what}`;
			if (!closuresLent) {
				refuse(c, "jsfunction-callback-param", `parameter ${i + 1} of ${what}`, declared, `and ${role} cannot take a JsFunction, which only a JS function receives as a parameter of its own: declare the extern function with the JsFunction parameter and pass the owner there`);
				ok = false;
				continue;
			}
			if (nullable) {
				refuse(c, "jsfunction-null", `parameter ${i + 1} of ${what}`, declared, "and a function wasm owns for JS cannot be null: pass the owner, or declare a second extern function without it");
				ok = false;
				continue;
			}
			if (hasGenericParams(pt)) {
				refuse(c, "closure-generic", `parameter ${i + 1} of ${what}`, declared, "and a function a JS function keeps has one signature: drop the type parameters");
				ok = false;
				continue;
			}
			const inner = callbackOf(c, own, pt, "a function a JS function keeps", false, false, true, true);
			if (inner == null) {
				ok = false;
				continue;
			}
			params.push(BoundaryKind.I32);
			nullables.push(false);
			elements.push(BoundaryKind.Void);
			modes.push(BoundaryMode.Copied);
			enums.push(null);
			objects.push(null);
			closures.push(inner);
			keptClosures.push(true);
			closureNames.push(t.typeNames.length > i && t.typeNames[i] != "" ? t.typeNames[i] : `closure ${i + 1}`);
			continue;
		}
		if (closuresLent && pt.kind == TypeKind.Function) {
			const own = `closure parameter ${i + 1} of ${what}`;
			if (nullable) {
				refuse(c, "closure-null", `parameter ${i + 1} of ${what}`, declared, "and a closure lent to a JS function cannot be null: pass a function");
				ok = false;
				continue;
			}
			if (hasGenericParams(pt)) {
				refuse(c, "closure-generic", `parameter ${i + 1} of ${what}`, declared, "and a closure lent to a JS function has one signature: drop the type parameters");
				ok = false;
				continue;
			}
			const inner = callbackOf(c, own, pt, "a closure lent to a JS function", false, false, true);
			if (inner == null) {
				ok = false;
				continue;
			}
			params.push(BoundaryKind.I32);
			nullables.push(false);
			elements.push(BoundaryKind.Void);
			modes.push(BoundaryMode.Copied);
			enums.push(null);
			objects.push(null);
			closures.push(inner);
			keptClosures.push(false);
			closureNames.push(t.typeNames.length > i && t.typeNames[i] != "" ? t.typeNames[i] : `closure ${i + 1}`);
			continue;
		}
		if (held != null) {
			params.push(BoundaryKind.I32);
			nullables.push(nullRef != null);
			elements.push(BoundaryKind.Void);
			modes.push(BoundaryMode.Copied);
			enums.push(null);
			objects.push(held);
			closures.push(null);
			keptClosures.push(false);
			closureNames.push("");
			continue;
		}
		if (pt.kind == TypeKind.Enum) {
			const e = enumOf(c, `parameter ${i + 1} of ${what}`, pt);
			if (e == null) {
				ok = false;
				continue;
			}
			params.push(enumStorage(pt));
			nullables.push(nullable);
			elements.push(BoundaryKind.Void);
			modes.push(BoundaryMode.Copied);
			enums.push(e);
			objects.push(null);
			closures.push(null);
			keptClosures.push(false);
			closureNames.push("");
			continue;
		}
		let k = callbackValueKind(pt);
		let element = BoundaryKind.Void;
		if (!isLent && !nullable && pt.kind == TypeKind.Span && pt.typeReturn != null) {
			const et = peeled(pt.typeReturn!);
			const ek = isMaybeType(et) ? null : scalarKind(et);
			if (ek != null) {
				k = BoundaryKind.Span;
				element = ek;
			}
		}
		if (k == null && isHandleType(pt)) {
			handleCallbackRefusal(c, `parameter ${i + 1} of ${what}`, pt);
			ok = false;
		} else if (k == null) {
			refuse(
				c,
				"callback-param",
				`parameter ${i + 1} of ${what}`,
				declared,
				`and ${role} takes only bool, integer, `
					+ "float and string parameters, each also nullable"
					+ (isLent ? orObject : ", and Span-of-number parameters" + orObject + arrayFix(pt)),
			);
			ok = false;
		} else {
			params.push(k);
			nullables.push(nullable);
			elements.push(element);
			modes.push(callbackParamMode(k, pt));
			enums.push(null);
			objects.push(null);
			closures.push(null);
			keptClosures.push(false);
			closureNames.push("");
		}
	}
	let result = BoundaryKind.Void;
	let resultEnum: BoundaryEnum | null = null;
	let resultNullable = false;
	let resultObject: string | null = null;
	if (isLent && isAwaitable(t.typeReturn)) {
		const who = kept ? "a function a JS function keeps" : "a closure lent to a JS function";
		const why = kept
			? "the owner returns before the Promise settles: return void, bool, integer, float or string, each but void also nullable"
			: "the call has ended when a Promise settles";
		cannotCross(c, "closure-async", `${what} is async, and ${who} returns void, bool, integer, float or string, each but void also nullable: ${why}`);
		return null;
	}
	const resultAwaited = awaitable && isAwaitable(t.typeReturn);
	const settled = resultAwaited ? awaitedType(t.typeReturn) : t.typeReturn;
	if (!isVoidType(settled)) {
		const returned = peeled(settled!);
		resultNullable = isMaybeType(returned);
		const rt = payloadOf(returned);
		const k = callbackValueKind(rt);
		const nullRef = nullRefOf(returned);
		resultObject = objectAt(nullRef ?? rt);
		if (isJsKeptFunction(rt)) {
			refuse(c, "jsfunction-result", `the result of ${what}`, returned, "and a JsFunction is handed to a JS function and never comes back: JS owns the functions it makes, so take the function as a parameter, or return a value it computes");
			ok = false;
		} else if (resultObject != null) {
			result = BoundaryKind.I32;
			resultNullable = nullRef != null;
		} else if (rt.kind == TypeKind.Enum) {
			resultEnum = enumOf(c, `the result of ${what}`, rt);
			if (resultEnum == null) ok = false;
			else result = enumStorage(rt);
		} else if (k == null && isHandleType(rt)) {
			handleCallbackRefusal(c, `the result of ${what}`, rt);
			ok = false;
		} else if (k == null) {
			refuse(
				c,
				"callback-result",
				`the result of ${what}`,
				returned,
				`and ${role} returns only void, bool, `
					+ "integer, float and string, each but void also nullable" + orObject,
			);
			ok = false;
		} else {
			result = k;
		}
	}
	if (!ok) return null;
	let letters = "";
	for (let i = 0; i < params.length; i += 1) {
		letters += (nullables[i] ? "i" : "") + signatureLetter(params[i]);
	}
	const lead = resultAwaited || resultNullable ? "i" : "";
	const signature = (resultAwaited ? "v" : signatureLetter(result)) + "_" + lead + letters;
	const made: BoundaryCallback = { params, nullables, elements, modes, enums, result, resultEnum, resultNullable, resultAwaited, signature };
	if (resultObject != null || objects.some((o) => o != null)) {
		made.objects = objects;
		made.resultObject = resultObject;
	}
	if (closures.some((k) => k != null)) {
		if (resultAwaited && closures.some((k, i) => k != null && !keptClosures[i])) {
			cannotCross(c, "closure-async", `${what} returns a Promise, and a JS function that returns a Promise takes no closure parameter: a closure is lent for the call only, and the call has not ended when the Promise is returned`);
			return null;
		}
		made.closures = closures;
		made.keptClosures = keptClosures;
		made.closureNames = closureNames;
	}
	return made;
}

export function leafLiteral(
	leaves: BoundaryLeaf[],
	values: string[],
	depth: int32,
): string {
	const parts: string[] = [];
	let i = 0;
	while (i < leaves.length) {
		const key = leaves[i].path[depth];
		let j = i;
		while (j < leaves.length && leaves[j].path[depth] == key) j += 1;
		const leaf = leaves[i].path.length == depth + 1;
		const value = leaf
			? values[i]
			: leafLiteral(leaves.slice(i, j), values.slice(i, j), depth + 1);
		parts.push(`${key}: ${value}`);
		i = j;
	}
	return parts.length == 0 ? "{}" : `{ ${parts.join(", ")} }`;
}

interface ValueShape {
	kind: BoundaryKind;
	nullable: boolean;
	leaves: BoundaryLeaf[];
	element: BoundaryKind;
	handle: string | null;
	className: string;
	enumOf: BoundaryEnum | null;
}

function declaresHook(c: Collector, t: Type): boolean {
	for (const name of LIFECYCLE_HOOK_NAMES) {
		const op = lifecycleHookOp(name);
		if (getAttachedOp(t, op) != null || lookupInstanceHook(c.instantiation, t, op) != null) {
			return true;
		}
	}
	return false;
}

function structLeaves(
	c: Collector,
	what: string,
	t: Type,
	path: string[],
	out: BoundaryLeaf[],
	errors: boolean = false,
): boolean {
	if (declaresHook(c, t)) {
		refuse(
			c,
			"struct-hook",
			what,
			t,
			"which declares a lifecycle hook, and a copy made field by field "
				+ `would skip it; ${describe(t)} has no JS/wasm boundary form: `
				+ `it crosses as Handle<${describe(t)}>`,
		);
		return false;
	}
	let ok = true;
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		const fieldPath = path.concat([t.typeNames[i]]);
		const declared = peeled(t.typeChildren[i]);
		const nullable = isMaybeType(declared);
		const ft = payloadOf(declared);
		const fieldWhat = `field '${fieldPath.join(".")}' of ${what}`;
		const scalar = isMaybeType(ft) ? null : scalarKind(ft);
		if (scalar != null) {
			out.push({ path: fieldPath, kind: scalar, nullable, enumOf: null });
		} else if (ft.kind == TypeKind.String) {
			out.push({ path: fieldPath, kind: BoundaryKind.String, nullable, enumOf: null });
		} else if (ft.kind == TypeKind.Enum && errors) {
			refuse(
				c,
				"error-enum",
				fieldWhat,
				declared,
				"and an error class carries no enum field across yet: store its "
					+ "integer value in an int32 field",
			);
			ok = false;
		} else if (ft.kind == TypeKind.Enum) {
			const e = enumOf(c, fieldWhat, ft);
			if (e == null) ok = false;
			else out.push({ path: fieldPath, kind: enumStorage(ft), nullable, enumOf: e });
		} else if (errors && isStdErrorSym(c, classSymOf(declared))) {
			const absent = nullable || peeled(declared).kind == TypeKind.Union;
			out.push({ path: fieldPath, kind: BoundaryKind.Void, nullable: absent, enumOf: null, error: true });
		} else if (!nullable && isStructType(ft) && !isMaybeType(ft)) {
			ok = structLeaves(c, fieldWhat, ft, fieldPath, out, errors) && ok;
		} else if (isJsKeptFunction(ft)) {
			refuse(c, "jsfunction-export", fieldWhat, declared, KEPT_EXPORT_WHY);
			ok = false;
		} else {
			const why = errors && isClassTarget(classTargetOf(ft))
				? "and an error class carries a field of class type only as a std "
					+ "Error: declare the field as Error, or copy the values it holds "
					+ "into fields of the error class"
				: heldObjectOf(c, declared) != null
				? "and a struct crosses the boundary as a copy of its values, which a "
					+ "JS object is not: pass it as a separate parameter"
				: structFieldWhy(ft, nullable);
			refuse(c, "struct-field", fieldWhat, declared, why);
			ok = false;
		}
	}
	return ok;
}

function structFieldWhy(ft: Type, nullable: boolean): string {
	if (nullable && isStructType(ft)) {
		return "and a nullable struct field is not supported: give the nested "
			+ "struct's own fields a null each";
	}
	return noFormWhy(ft, NoFormAt.Field)
		?? "and a struct crosses the boundary as a copy of its bool, integer, "
			+ "float and string fields, each also nullable, and of its struct fields";
}

enum NoFormAt {
	Param,
	Result,
	Field,
}

function byPosition(
	at: NoFormAt,
	param: string,
	result: string,
	field: string,
): string {
	if (at == NoFormAt.Param) return param;
	return at == NoFormAt.Result ? result : field;
}

function isClassRef(t: Type): boolean {
	if (isAtomicRef(t) || isLockedRef(t)) return false;
	const target = t.kind == TypeKind.Ref && t.typeReturn != null
		? peeled(t.typeReturn!)
		: t;
	return runtimeClassSym(target) != null;
}

function classTargetOf(t: Type): Type {
	return t.kind == TypeKind.Ref && t.typeReturn != null
		? peeled(t.typeReturn!)
		: t;
}

export function classSymOf(t: Type): Symbol | null {
	const whole = peeled(t);
	const held = whole.kind == TypeKind.Union ? unwrapRefNullUnion(whole) : null;
	const target = classTargetOf(held ?? payloadOf(whole));
	return isClassTarget(target) ? target.sym : null;
}

const TYPED_ARRAY_CLASSES = [
	"Int8Array",
	"Uint8Array",
	"Uint8ClampedArray",
	"Int16Array",
	"Uint16Array",
	"Int32Array",
	"Uint32Array",
	"Float32Array",
	"Float64Array",
];

function typedArrayClassOf(t: Type): string | null {
	const target = classTargetOf(t);
	const parent = classParentOf(target);
	if (parent == null || getBuiltinKind(parent) != BuiltinKind.TypedArray) {
		return null;
	}
	const name = target.sym != null ? target.sym!.name : "";
	return TYPED_ARRAY_CLASSES.includes(name) ? name : null;
}

function typedArrayWhy(t: Type, at: NoFormAt): string {
	const element = describe(peeled(typedArrayElement(classTargetOf(t))!));
	return byPosition(
		at,
		"and a typed array parameter does not cross, because the callee would "
			+ "write a copy: take a Span<" + element + ">, lent for the call and "
			+ "written back, or a Readonly<Span<" + element + ">>; a typed array "
			+ "passes to either",
		"and only the TS typed array classes cross as a result, not a class that "
			+ "extends one: return a copy made with the class it extends, as in "
			+ "Float32Array.from(x)",
		"and a struct field cannot hold a typed array: return it from its own "
			+ "@wasm function",
	);
}

function classWhy(at: NoFormAt, nullable: boolean, t: Type): string {
	const identity = `and a ${nullable ? "nullable " : ""}class instance has an `
		+ "identity on one heap and does not cross as a copy: ";
	const later = `; ${describe(classTargetOf(t))} has no JS/wasm boundary form: `
		+ `it crosses as Handle<${describe(classTargetOf(t))}>`;
	return identity + byPosition(
		at,
		"pass the values it holds as parameters or as a struct, which crosses "
			+ "as a copy",
		"return the values it holds as a struct, which crosses as a copy",
		"copy the values it holds into fields of the struct",
	) + later;
}

function functionWhy(at: NoFormAt): string | null {
	const only = "and a function crosses the boundary only as a parameter, "
		+ "borrowed for the call, so it cannot be ";
	if (at == NoFormAt.Result) {
		return only + "a result: return the value it computes";
	}
	if (at == NoFormAt.Field) {
		return only + "a struct field: pass it as a separate parameter";
	}
	return null;
}

function enumMemberWhy(t: Type): string {
	const base = describe(literalBase(t));
	return "and an enum member has no boundary form of its own: "
		+ `declare it as ${base}`;
}

function unionWhy(t: Type, at: NoFormAt): string | null {
	const held = unwrapRefNullUnion(t);
	if (held != null && typedArrayElement(classTargetOf(held)) != null) {
		return typedArrayWhy(held, at);
	}
	if (held != null) return isClassRef(held) ? classWhy(at, true, held) : null;
	const variants = "and a union has no single boundary form: ";
	return variants + byPosition(
		at,
		"pass a tag integer and the payload as separate parameters, or give "
			+ "each variant its own @wasm function",
		"return a struct with a tag integer and one field per variant, or give "
			+ "each variant its own @wasm function",
		"flatten it into a tag integer field and one field per variant",
	);
}

function collectionWhy(at: NoFormAt): string {
	const table = "and a Map or Set is a hash table that lives on one heap and ";
	const noStringKeys = "(string keys have no Vec form yet)";
	return table + byPosition(
		at,
		"does not cross: pass its keys and values as separate Vec parameters of "
			+ `numbers and rebuild it on the other side ${noStringKeys}`,
		"does not cross: return a Vec of numbers and rebuild it on the other "
			+ "side, a Map's keys from one @wasm function and its values from "
			+ `another ${noStringKeys}`,
		"cannot be a struct field: pass its keys and values as separate Vec "
			+ `parameters of numbers instead ${noStringKeys}`,
	);
}

function arrayWhy(at: NoFormAt): string {
	const array = "and an array reference lives on one heap and does not cross";
	return byPosition(
		at,
		`${array}: use a Vec of bool, integer or float elements, which crosses `
			+ "as a copy",
		`${array}: return a Vec of bool, integer or float elements, which `
			+ "crosses as a copy",
		`${array}, and a struct holds no Vec: pass the elements as a separate `
			+ "Vec parameter",
	);
}

function noFormWhy(t: Type, at: NoFormAt): string | null {
	if (isMaybeType(t)) return null;
	if (isJsKeptFunction(t)) return KEPT_EXPORT_WHY;
	if (t.kind == TypeKind.Function) return functionWhy(at);
	if (t.kind == TypeKind.EnumLiteral) return enumMemberWhy(t);
	if (t.kind == TypeKind.Union) return unionWhy(t, at);
	if (isStdCollection(t)) return collectionWhy(at);
	if (
		t.kind == TypeKind.Ref
		&& t.typeReturn != null
		&& peeled(t.typeReturn!).kind == TypeKind.Array
	) {
		return arrayWhy(at);
	}
	if (isClassRef(t) && typedArrayElement(classTargetOf(t)) != null) {
		return typedArrayWhy(t, at);
	}
	return isClassRef(t) ? classWhy(at, false, t) : null;
}

function valueShape(
	c: Collector,
	what: string,
	t: Type,
	nullable: boolean,
): ValueShape | null {
	if (isMaybeType(t)) {
		refuse(
			c,
			"nullable-nested",
			what,
			t,
			"and a nullable of a nullable has no boundary form: write one | null",
		);
		return null;
	}
	if (isStructType(t)) {
		const leaves: BoundaryLeaf[] = [];
		if (!structLeaves(c, what, t, [], leaves)) return null;
		const element = BoundaryKind.Void;
		const handle = null;
		const kind = BoundaryKind.Struct;
		return { kind, nullable, leaves, element, handle, className: "", enumOf: null };
	}
	if (t.kind == TypeKind.Array && t.typeReturn != null) {
		const et = peeled(t.typeReturn!);
		const element = isMaybeType(et) ? null : scalarKind(et);
		const handle = null;
		const kind = BoundaryKind.Vec;
		if (element != null) {
			return { kind, nullable, leaves: [], element, handle, className: "", enumOf: null };
		}
		if (!isMaybeType(et) && et.kind == TypeKind.String) {
			const leaf: BoundaryLeaf = { path: [], kind: BoundaryKind.String, nullable: false, enumOf: null };
			return { kind, nullable, leaves: [leaf], element: BoundaryKind.String, handle, className: "", enumOf: null };
		}
		if (!isMaybeType(et) && isStructType(et)) {
			return rowsOfStruct(c, what, t, et, nullable);
		}
		refuse(
			c,
			"vec-element",
			what,
			t,
			"and a Vec crosses the boundary as a copy of bool, integer or float "
				+ "elements, of strings, or of structs the module exports; for "
				+ "anything else pass the elements as separate Vec parameters of "
				+ "numbers",
		);
		return null;
	}
	return null;
}

function rowsOfStruct(
	c: Collector,
	what: string,
	vec: Type,
	et: Type,
	nullable: boolean,
): ValueShape | null {
	if (!isExportedTarget(c, et)) {
		const shown = describe(et);
		refuse(
			c,
			"vec-struct-unexported",
			what,
			vec,
			`and ${shown} must be exported by this module for a Vec of it to cross: `
				+ `export it, or re-export it with export { ${shown} }`,
		);
		return null;
	}
	const leaves: BoundaryLeaf[] = [];
	if (!structLeaves(c, what, et, [], leaves)) return null;
	if (leaves.length == 0) {
		refuse(
			c,
			"vec-struct-empty",
			what,
			vec,
			`and ${describe(et)} has no fields, so a Vec of it has no values to copy: `
				+ "pass its length as an int32",
		);
		return null;
	}
	const kind = BoundaryKind.Vec;
	const element = BoundaryKind.Struct;
	return { kind, nullable, leaves, element, handle: null, className: et.sym!.name, enumOf: null };
}

function keepsCallback(decl: Node | null, at: int32): boolean {
	if (decl == null || decl.paramSyms == null || at >= decl.paramSyms!.length) return true;
	return !callbackOnlyCalled(decl, decl.paramSyms![at]);
}

function keptLabel(c: Collector, param: string, fn: string, at: SourceLocation): string {
	const file = relative(dirname(c.entryPath), c.modulePath);
	return `callback '${param}' kept by ${fn} at ${file}:${at.line}`;
}

function handleLabel(c: Collector, target: string, at: SourceLocation): string {
	const file = relative(dirname(c.entryPath), c.modulePath);
	return `Handle<${target}> created at ${file}:${at.line}`;
}

function plainParam(
	name: string,
	kind: BoundaryKind,
	nullable: boolean,
	mode: BoundaryMode,
): BoundaryParam {
	const element = BoundaryKind.Void;
	return {
		name,
		kind,
		nullable,
		mode,
		callback: null,
		leaves: [],
		element,
		handle: null,
		enumOf: null,
		keptLabel: null,
		structName: null,
		object: null,
	};
}

function isModeWrapper(t: Type): boolean {
	return t.kind == TypeKind.Var || t.kind == TypeKind.Sink;
}

function modeWord(t: Type): string {
	if (t.kind == TypeKind.Sink) return "sink";
	return isOutParam(t) ? "out" : "ref";
}

function modeWhy(mode: string, kind: BoundaryKind): string | null {
	const drop = `drop '${mode}'`;
	return match (kind) {
		BoundaryKind.Callback => "and a callback crosses the boundary only as a plain "
			+ `parameter, borrowed for the call: ${drop}`,
		BoundaryKind.Span => "and a Span is lent for the call, a writable one "
			+ `written back after it: ${drop}`,
		BoundaryKind.Handle => "and a Handle crosses only lent for the call, while "
			+ `the wasm side keeps the object: ${drop}`,
		BoundaryKind.Vec => mode == "sink"
			? null
			: "and a Vec crosses the boundary only as a copy for the call: take a "
				+ "Span to write its elements in place, or return the new Vec",
		BoundaryKind.Object => mode == "sink"
			? null
			: "and a JS object crosses as itself, so the callee cannot put another "
				+ `one in the caller's variable: ${drop} and return the object`,
		_ => null,
	};
}

function modeParamOf(
	c: Collector,
	name: string,
	wrapper: Type,
): BoundaryParam | null {
	const mode = modeWord(wrapper);
	const inner = peeled(wrapper.typeReturn!);
	const p = paramOf(c, name, inner);
	if (p == null) return null;
	const why = modeWhy(mode, p.kind);
	if (why != null) {
		cannotCross(c, "param-mode", `parameter '${name}' is '${mode} ${describe(inner)}', ${why}`);
		return null;
	}
	if (mode == "sink") return p;
	if (p.kind == BoundaryKind.Struct) {
		const t = payloadOf(inner);
		if (!isExportedTarget(c, t)) {
			const shown = describe(t);
			cannotCross(
				c,
				"struct-unexported",
				`parameter '${name}' is '${mode} ${describe(inner)}': ${shown} must be `
					+ `exported by this module to be written back across the boundary: `
					+ `export it, or re-export it with export { ${shown} }`,
			);
			return null;
		}
		p.structName = t.sym!.name;
	}
	p.mode = mode == "out" ? BoundaryMode.Out : BoundaryMode.Ref;
	return p;
}

export function closureSymbolOf(cb: BoundaryCallback): string {
	return "msb_fn_" + closureKeyOf(cb);
}

export function closureFunctionOf(cb: BoundaryCallback, name: string, label: string | null, wire: boolean = false, exportSymbol: string | null = null): BoundaryFunction {
	const shape = wire ? wireClosureOf(cb) : cb;
	const params: BoundaryParam[] = [plainParam("id", BoundaryKind.I32, false, BoundaryMode.Copied)];
	for (let i = 0; i < shape.params.length; i += 1) {
		const held = shape.objects == null ? null : shape.objects![i];
		const kind = held != null ? BoundaryKind.Object : shape.params[i];
		const p = plainParam(label == null ? `a${i}` : `argument ${i + 1} of closure '${label}'`, kind, shape.nullables[i], BoundaryMode.Copied);
		p.object = held;
		p.enumOf = shape.enums[i];
		params.push(p);
	}
	const object = shape.resultObject ?? null;
	return {
		modulePath: "",
		moduleKey: "",
		name,
		overloadIndex: 0,
		exportSymbol: exportSymbol ?? closureSymbolOf(cb),
		params,
		result: object != null ? BoundaryKind.Object : shape.result,
		resultNullable: shape.resultNullable == true,
		resultLeaves: [],
		resultElement: BoundaryKind.Void,
		resultHandle: null,
		resultLabel: "",
		resultClass: object ?? "",
		resultEnum: shape.resultEnum,
		closure: closureKeyOf(cb),
	};
}

function paramOf(
	c: Collector,
	name: string,
	type: Type,
): BoundaryParam | null {
	if (isModeWrapper(peeled(type))) return modeParamOf(c, name, peeled(type));
	const declared = peeled(type);
	const nullable = isMaybeType(declared);
	const t = payloadOf(declared);
	const what = `parameter '${name}'`;
	if (isJsKeptFunction(t)) {
		refuse(c, "jsfunction-export", what, declared, KEPT_EXPORT_WHY);
		return null;
	}
	const held = heldObjectOf(c, declared);
	if (held != null) {
		const param = plainParam(
			name,
			BoundaryKind.Object,
			held.nullable,
			BoundaryMode.Copied,
		);
		param.object = held.name;
		return param;
	}
	const scalar = scalarKind(t);
	if (scalar != null) {
		return plainParam(name, scalar, nullable, BoundaryMode.Copied);
	}
	if (t.kind == TypeKind.String) {
		return plainParam(name, BoundaryKind.String, nullable, BoundaryMode.Copied);
	}
	if (t.kind == TypeKind.Enum) {
		const e = enumOf(c, what, t);
		if (e == null) return null;
		const param = plainParam(name, enumStorage(t), nullable, BoundaryMode.Copied);
		param.enumOf = e;
		return param;
	}
	if (t.kind == TypeKind.Function) {
		if (nullable) {
			refuse(
				c,
				"callback-null",
				what,
				declared,
				"and a callback crossing the boundary cannot be null: pass a function",
			);
			return null;
		}
		const cb = callbackOf(c, what, t, "a callback crossing the boundary", true);
		if (cb == null) return null;
		const param = plainParam(
			name,
			BoundaryKind.Callback,
			false,
			BoundaryMode.Borrowed,
		);
		param.callback = cb;
		return param;
	}
	if (t.kind == TypeKind.Span && t.typeReturn != null) {
		if (nullable) {
			refuse(
				c,
				"span-null",
				what,
				declared,
				"and a Span crosses the boundary only as a plain parameter, so pass "
					+ "a Span or a Vec",
			);
			return null;
		}
		const et = peeled(t.typeReturn!);
		const element = isMaybeType(et) ? null : scalarKind(et);
		if (element == null) {
			refuse(
				c,
				"span-element",
				what,
				t,
				"and a Span crosses the boundary for the call over bool, integer or "
					+ "float elements",
			);
			return null;
		}
		const mode = isReadonlyView(t)
			? BoundaryMode.Borrowed
			: BoundaryMode.Shared;
		const param = plainParam(name, BoundaryKind.Span, false, mode);
		param.element = element;
		return param;
	}
	if (isHandleType(t)) {
		const target = checkHandle(c, what, t, nullable);
		if (target == null) return null;
		const kind = BoundaryKind.Handle;
		const param = plainParam(name, kind, false, BoundaryMode.Borrowed);
		param.handle = target;
		param.element = handleElementOf(t);
		return param;
	}
	const errorsBefore = c.errors.length;
	const shape = valueShape(c, what, t, nullable);
	if (shape != null) {
		const param = plainParam(name, shape.kind, nullable, BoundaryMode.Copied);
		param.leaves = shape.leaves;
		param.element = shape.element;
		if (isRows(shape.kind, shape.element) && shape.className != "") param.structName = shape.className;
		return param;
	}
	if (c.errors.length == errorsBefore) {
		const why = noFormWhy(t, NoFormAt.Param)
			?? "which has no JS/wasm boundary form: use bool, integers, floats, "
				+ "string, a struct of those, a Vec of numbers (each also nullable), "
				+ "a Span of numbers or a callback";
		refuse(c, "no-form", what, declared, why);
	}
	return null;
}

function plainShape(kind: BoundaryKind, nullable: boolean): ValueShape {
	const element = BoundaryKind.Void;
	return { kind, nullable, leaves: [], element, handle: null, className: "", enumOf: null };
}

function resultOf(
	c: Collector,
	type: Type | null,
	what: string = "the result",
): ValueShape | null {
	if (isVoidType(type)) return plainShape(BoundaryKind.Void, false);
	const declared = peeled(type!);
	const nullable = isMaybeType(declared);
	const t = payloadOf(declared);
	if (isJsKeptFunction(t)) {
		refuse(c, "jsfunction-export", what, declared, KEPT_EXPORT_WHY);
		return null;
	}
	const held = heldObjectOf(c, declared);
	if (held != null) {
		const shape = plainShape(BoundaryKind.Object, held.nullable);
		shape.className = held.name;
		return shape;
	}
	const scalar = scalarKind(t);
	if (scalar != null) return plainShape(scalar, nullable);
	if (t.kind == TypeKind.String) {
		return plainShape(BoundaryKind.String, nullable);
	}
	if (t.kind == TypeKind.Enum) {
		const e = enumOf(c, what, t);
		if (e == null) return null;
		const shape = plainShape(enumStorage(t), nullable);
		shape.enumOf = e;
		return shape;
	}
	if (t.kind == TypeKind.Span) {
		refuse(
			c,
			"span-result",
			what,
			declared,
			"and a Span borrows its memory only for the call, so it cannot outlive "
				+ "it: return a Vec",
		);
		return null;
	}
	if (isHandleType(t)) {
		const target = checkHandle(c, what, t, nullable);
		if (target == null) return null;
		const shape = plainShape(BoundaryKind.Handle, false);
		shape.handle = target;
		shape.element = handleElementOf(t);
		const owner = handleTarget(t)!;
		if (!isVecBox(owner)) shape.className = classKeyOf(owner.sym!, c.entryPath);
		return shape;
	}
	const heldTyped = t.kind == TypeKind.Union ? unwrapRefNullUnion(t) : null;
	const typed = typedArrayClassOf(heldTyped ?? t);
	if (typed != null) {
		const shape = plainShape(BoundaryKind.Typed, nullable || heldTyped != null);
		const viewed = typedArrayElement(classTargetOf(heldTyped ?? t))!;
		shape.element = scalarKind(peeled(viewed))!;
		shape.className = typed;
		return shape;
	}
	const errorsBefore = c.errors.length;
	const shape = valueShape(c, what, t, nullable);
	if (shape != null) return shape;
	if (c.errors.length == errorsBefore) {
		const why = noFormWhy(t, NoFormAt.Result)
			?? "which has no JS/wasm boundary form: return void, bool, an integer, "
				+ "a float, a string, a struct of those, a Vec of numbers or a TS "
				+ "typed array, each also nullable";
		refuse(c, "no-form", what, declared, why);
	}
	return null;
}

function crossesAsPointerAndLength(kind: BoundaryKind): boolean {
	return kind == BoundaryKind.String
		|| kind == BoundaryKind.Vec
		|| kind == BoundaryKind.Span;
}

function wireNamesOf(p: BoundaryParam): string[] {
	const names: string[] = [];
	if (p.nullable) names.push(p.name + "Some");
	if (isRows(p.kind, p.element)) {
		const columns = rowColumns(p.leaves);
		for (let k = 0; k < columns.length; k += 1) {
			names.push(`${p.name}_${k}Ptr`);
			names.push(`${p.name}_${k}Len`);
		}
	} else if (crossesAsPointerAndLength(p.kind)) {
		names.push(p.name + "Ptr");
		names.push(p.name + "Len");
	} else if (p.kind == BoundaryKind.Struct) {
		for (let j = 0; j < p.leaves.length; j += 1) {
			const leaf = `${p.name}_${j}`;
			if (p.leaves[j].nullable) names.push(leaf + "Some");
			if (p.leaves[j].kind == BoundaryKind.String) {
				names.push(leaf + "Ptr");
				names.push(leaf + "Len");
			} else {
				names.push(leaf);
			}
		}
	} else {
		names.push(p.name);
	}
	return names;
}

function fnDeclOf(sym: Symbol): Node | null {
	const decl = sym.declNode;
	return decl != null && decl.kind == NodeKind.FunctionDecl ? decl : null;
}

function fnFlagsOf(sym: Symbol): string {
	const decl = fnDeclOf(sym);
	return decl != null ? (decl.data as FunctionDeclData).fnFlags : "";
}

function nameAtOf(sym: Symbol): SourceLocation {
	const decl = fnDeclOf(sym);
	return decl != null
		? (decl.data as FunctionDeclData).nameLocation
		: sym.location;
}

function wireNameClash(params: BoundaryParam[]): string | null {
	const wires: string[] = [];
	for (const p of params) {
		for (const w of wireNamesOf(p)) {
			if (wires.includes(w)) return w;
			wires.push(w);
		}
	}
	return null;
}

function hasKind(params: BoundaryParam[], kind: BoundaryKind): boolean {
	for (const p of params) {
		if (p.kind == kind) return true;
	}
	return false;
}

function boundaryFunction(
	c: Collector,
	key: string,
	name: string,
	sym: Symbol,
	overloadIndex: int32,
	inSet: boolean,
): BoundaryFunction | null {
	c.fnName = name;
	const decl = fnDeclOf(sym);
	const nameAt = nameAtOf(sym);
	c.at = nameAt;
	const flags = fnFlagsOf(sym);
	if (isGenericFn(flags) || hasGenericParams(sym.symbolType)) {
		cannotCross(
			c,
			"generic",
			"it is generic, and a boundary function has one concrete signature; "
				+ "export a non-generic wrapper",
		);
		return null;
	}
	if (isExtensionRoutine(flags)) {
		cannotCross(
			c,
			"extension-routine",
			"it is an extension routine; export a plain function that takes the "
				+ "receiver as a parameter",
		);
		return null;
	}
	const ft = peeled(sym.symbolType);
	const typeExprs = decl != null ? decl.typeExprs : null;
	if (typeExprs != null && typeExprs.length != ft.typeChildren.length) {
		throw new Error(
			`internal: '${name}' in '${c.modulePath}' has `
				+ `${ft.typeChildren.length} parameter types but `
				+ `${typeExprs.length} parameter annotations`,
		);
	}
	const params: BoundaryParam[] = [];
	let ok = true;
	const fnDecl = fnDeclOf(sym);
	const awaits = isAwaitable(ft.typeReturn);
	for (let i = 0; i < ft.typeChildren.length; i += 1) {
		const typeExpr = typeExprs != null ? typeExprs[i] : null;
		c.at = typeExpr != null ? typeExpr.location : nameAt;
		const p = paramOf(c, ft.typeNames[i], ft.typeChildren[i]);
		if (p == null) {
			ok = false;
		} else {
			if (p.kind == BoundaryKind.Callback && (awaits || keepsCallback(fnDecl, i))) {
				p.mode = BoundaryMode.Kept;
				p.keptLabel = keptLabel(c, p.name, name, nameAt);
			}
			params.push(p);
		}
	}
	const resultExpr = decl != null ? decl.typeExpr : null;
	c.at = resultExpr != null ? resultExpr.location : nameAt;
	const settled = awaits ? awaitedType(ft.typeReturn) : ft.typeReturn;
	const result = resultOf(c, settled);
	if (!ok || result == null) return null;
	if (awaits && isRows(result!.kind, result!.element)) {
		cannotCross(
			c,
			"vec-rows-promise",
			"it returns a Promise of a Vec of strings or structs, which has no "
				+ "boundary form yet: return the Vec from a function that is not async",
		);
		return null;
	}
	const settledStruct = awaits && result!.kind == BoundaryKind.Struct ? payloadOf(peeled(settled!)) : null;
	if (settledStruct != null && !isExportedTarget(c, settledStruct!)) {
		const shown = describe(settledStruct!);
		cannotCross(
			c,
			"struct-unexported",
			`it returns a Promise of ${shown}, which must be exported by this module `
				+ `for the value to wait in wasm until JS takes it: export it, or `
				+ `re-export it with export { ${shown} }`,
		);
		return null;
	}
	const exportSymbol = inSet
		? `msb_${key}_${name}_u${overloadIndex}`
		: `msb_${key}_${name}`;
	const f = assembled(c, key, name, overloadIndex, exportSymbol, params, result!, nameAt);
	if (f != null && awaits) {
		f.awaits = true;
		f.resultStruct = settledStruct != null ? settledStruct!.sym!.name : null;
	}
	return f;
}

export function awaitedTakeOf(f: BoundaryFunction): BoundaryFunction {
	return {
		modulePath: f.modulePath,
		moduleKey: f.moduleKey,
		name: f.name,
		overloadIndex: f.overloadIndex,
		exportSymbol: f.exportSymbol + "_take",
		params: [plainParam("msbSlot", BoundaryKind.I32, false, BoundaryMode.Copied)],
		result: f.result,
		resultNullable: f.resultNullable,
		resultLeaves: f.resultLeaves,
		resultElement: f.resultElement,
		resultHandle: f.resultHandle,
		resultLabel: f.resultLabel,
		resultClass: f.resultClass,
		resultEnum: f.resultEnum,
	};
}

export function awaitedStartOf(f: BoundaryFunction): BoundaryFunction {
	return {
		modulePath: f.modulePath,
		moduleKey: f.moduleKey,
		name: f.name,
		overloadIndex: f.overloadIndex,
		exportSymbol: f.exportSymbol,
		params: [plainParam("msbSlot", BoundaryKind.I32, false, BoundaryMode.Copied), ...f.params],
		result: BoundaryKind.Void,
		resultNullable: false,
		resultLeaves: [],
		resultElement: BoundaryKind.Void,
		resultHandle: null,
		resultLabel: "",
		resultClass: "",
		resultEnum: null,
	};
}

function assembled(
	c: Collector,
	key: string,
	name: string,
	overloadIndex: int32,
	exportSymbol: string,
	params: BoundaryParam[],
	result: ValueShape,
	nameAt: SourceLocation,
): BoundaryFunction | null {
	const clash = wireNameClash(params);
	if (clash != null) {
		c.at = nameAt;
		cannotCross(
			c,
			"wire-name-clash",
			`two parameters would become the wasm parameter '${clash}' (a string, `
				+ "Vec or Span adds Ptr and Len, a nullable adds Some); rename one of "
				+ "them",
		);
		return null;
	}
	if (hasKind(params, BoundaryKind.Span) && hasKind(params, BoundaryKind.Callback)) {
		c.at = nameAt;
		cannotCross(
			c,
			"span-and-callback",
			"it takes both a Span and a callback, and the callback runs JS while "
				+ "the Span's copy is live, so a write on either side would be lost; "
				+ "pass a Vec, which is copied for the call, or take the callback in "
				+ "a second function",
		);
		return null;
	}
	const cell = params.find(writesBack);
	if (cell != null && hasKind(params, BoundaryKind.Callback)) {
		const mode = cell.mode == BoundaryMode.Out ? "out" : "ref";
		c.at = nameAt;
		cannotCross(
			c,
			"ref-and-callback",
			`it takes the ${mode} parameter '${cell.name}' and a callback, and the `
				+ `callback runs JS while wasm holds the copy of '${cell.name}', so JS `
				+ "would see the variable as it was before the call and a write to it "
				+ "would be lost; return the value instead, or take the callback in a "
				+ "second function",
		);
		return null;
	}
	return {
		modulePath: c.modulePath,
		moduleKey: key,
		name,
		overloadIndex,
		exportSymbol,
		params,
		result: result.kind,
		resultNullable: result.nullable,
		resultLeaves: result.leaves,
		resultElement: result.element,
		resultHandle: result.handle,
		resultLabel: result.handle == null
			? ""
			: handleLabel(c, result.handle!, nameAt),
		resultClass: result.className,
		resultEnum: result.enumOf,
	};
}

function kindList(kinds: BoundaryKind[]): string {
	let s = "";
	for (const k of kinds) s += k.toString() + ",";
	return s;
}

function paramShape(p: BoundaryParam): string {
	const nullable = p.nullable ? "?" : "";
	let s = `${p.kind.toString()}${nullable}/${p.element.toString()}`;
	for (const leaf of p.leaves) {
		const leafNullable = leaf.nullable ? "?" : "";
		s += `/${leaf.path.join(".")}:${leaf.kind.toString()}${leafNullable}`;
	}
	if (p.callback != null) {
		const cb = p.callback!;
		s += `/(${kindList(cb.params)})(${kindList(cb.elements)})`
			+ cb.result.toString() + (cb.resultNullable == true ? "?" : "");
	}
	return s;
}

function callShape(f: BoundaryFunction): string {
	const parts: string[] = [];
	for (const p of f.params) parts.push(paramShape(p));
	return parts.join(";");
}

function setFunctions(
	c: Collector,
	key: string,
	name: string,
	sym: Symbol,
	locs: SourceLocation[],
): BoundaryFunction[] {
	c.fnName = name;
	const set: Symbol[] = [sym];
	for (const o of sym.overloads) set.push(o);
	let wasm = 0;
	for (const m of set) {
		if (hasFlag(m, SymbolFlag.OverloadSig)) {
			c.at = nameAtOf(m);
			cannotCross(
				c,
				"overload-signature",
				"it has overload signatures, which name no function of their own; "
					+ "export the implementation under its own name",
			);
			return [];
		}
		if (hasFlag(m, SymbolFlag.Wasm)) wasm += 1;
	}
	if (set.length > 1 && wasm != 0 && wasm != set.length) {
		c.at = nameAtOf(set[0]);
		cannotCross(
			c,
			"overload-partial",
			`@wasm is on ${wasm} of its ${set.length} overloads; place every `
				+ "overload in wasm or none, because the wasm side imports the whole "
				+ "set and picks by argument types",
		);
		return [];
	}
	const out: BoundaryFunction[] = [];
	const outAt: SourceLocation[] = [];
	for (let overloadIndex = 0; overloadIndex < set.length; overloadIndex += 1) {
		const overload = set[overloadIndex];
		const inSet = set.length > 1;
		const f = boundaryFunction(c, key, name, overload, overloadIndex, inSet);
		if (f == null) continue;
		out.push(f);
		outAt.push(nameAtOf(overload));
	}
	const shapes = out.map((f) => callShape(f));
	for (let i = 0; i < out.length; i += 1) {
		for (let j = 0; j < i; j += 1) {
			if (shapes[i] != shapes[j]) continue;
			c.at = outAt[i];
			cannotCross(
				c,
				"overload-same-shape",
				`overloads ${out[j].overloadIndex} and ${out[i].overloadIndex} take `
					+ "the same boundary types, so the wasm side cannot tell which one "
					+ "to call; make their parameters differ in count, scalar kind, "
					+ "element kind or struct fields",
			);
		}
	}
	for (const at of outAt) locs.push(at);
	return out;
}

function isStdErrorSym(c: Collector, sym: Symbol | null): boolean {
	return sym != null && sym == c.stdError;
}

function errorDepthOf(c: Collector, t: Type): int32 {
	let depth: int32 = 0;
	let at: Type | null = t;
	while (at != null && depth < 64) {
		const target = classTargetOf(at!);
		if (isStdErrorSym(c, runtimeClassSym(target) ?? target.sym)) return depth;
		at = classParentOf(target);
		depth += 1;
	}
	return -1;
}

function errorClassOf(c: Collector, e: ExportedSymInfo): BoundaryErrorClass | null {
	if (e.sym.symbolKind != SymbolKind.Class || e.sym.symbolType == null) return null;
	const t = classTargetOf(peeled(e.sym.symbolType!));
	const depth = errorDepthOf(c, t);
	if (depth <= 0) return null;
	c.fnName = e.name;
	c.at = e.sym.location;
	const what = `error class '${e.name}'`;
	if (declaresHook(c, t)) {
		cannotCross(
			c,
			"error-hook",
			`${what} declares a lifecycle hook, and an error crosses as a copy `
				+ "made field by field that would skip it: move the work out of the "
				+ "hook",
		);
		return null;
	}
	const hidden = firstPrivateField(e.sym, t.typeNames);
	if (hidden != "") {
		cannotCross(
			c,
			"error-private-field",
			`field '${hidden}' of ${what} is not public, and an error crosses as a `
				+ "copy of its public fields: make it public",
		);
		return null;
	}
	const leaves: BoundaryLeaf[] = [];
	if (!structLeaves(c, what, t, [], leaves, true)) return null;
	return { name: e.name, sym: e.sym, modulePath: c.modulePath, leaves, depth, jsRef: "" };
}

export function manifestFor(
	instantiation: InstantiationState,
	modulePath: string,
	entryPath: string,
	exports: ExportedSymInfo[],
	placed: string[],
	jsObjectOf: JsObjectOf | null = null,
	stdError: Symbol | null = null,
): Manifest {
	const key = moduleKeyOf(modulePath, entryPath);
	const at = makeLoc(0, 0);
	const c: Collector = {
		instantiation,
		errors: [],
		fnName: "",
		modulePath,
		entryPath,
		at,
		exports,
		handles: [],
		jsObjectOf,
		stdError,
	};
	const functions: BoundaryFunction[] = [];
	const locs: SourceLocation[] = [];
	const seen: string[] = [];
	for (const name of placed) {
		if (seen.includes(name)) continue;
		seen.push(name);
		let found = false;
		for (const e of exports) {
			if (e.name != name || e.sym.symbolKind != SymbolKind.Function) continue;
			found = true;
			for (const f of setFunctions(c, key, e.name, e.sym, locs)) {
				functions.push(f);
			}
		}
		if (!found) {
			throw new Error(
				`internal: wasm-placed function '${name}' has no export in `
					+ `'${modulePath}'`,
			);
		}
	}
	for (let i = 0; i < functions.length; i += 1) {
		for (let j = 0; j < i; j += 1) {
			if (functions[i].exportSymbol != functions[j].exportSymbol) continue;
			c.at = locs[i];
			refuseAt(
				c,
				"export-collision",
				`'${functions[i].name}' and '${functions[j].name}' in `
					+ `'${modulePath}' would both export the wasm symbol `
					+ `'${functions[i].exportSymbol}': rename one of them`,
			);
		}
	}
	const errorClasses: BoundaryErrorClass[] = [];
	if (functions.length > 0) {
		for (const e of exports) {
			const cls = errorClassOf(c, e);
			if (cls != null) errorClasses.push(cls!);
		}
	}
	return { functions, errors: c.errors, handles: c.handles, errorClasses };
}

export interface MemberUse {
	classSym: Symbol;
	property: string;
	jsName: string;
	access: MemberAccess;
	method: Symbol | null;
	valueType: Type | null;
	file: string;
	at: SourceLocation;
	site: Node | null;
	receiver: Node | null;
}

export function classKeyOf(cls: Symbol, entryPath: string): string {
	return `${moduleKeyOf(cls.modulePath, entryPath)}$${cls.name}`;
}

function receiverParam(className: string): BoundaryParam {
	const param = plainParam("msbSelf", BoundaryKind.Handle, false, BoundaryMode.Borrowed);
	param.handle = className;
	return param;
}

function memberSignature(
	c: Collector,
	use: MemberUse,
	className: string,
	params: BoundaryParam[],
): ValueShape | null {
	if (use.access == MemberAccess.Get) return resultOf(c, use.valueType);
	if (use.access == MemberAccess.Set) {
		const p = paramOf(c, "value", use.valueType!);
		if (p == null) return null;
		params.push(p);
		return plainShape(BoundaryKind.Void, false);
	}
	const method = use.method!;
	if (use.access == MemberAccess.New) {
		const ft = peeled(method.symbolType);
		for (let i = 1; i < ft.typeChildren.length; i += 1) {
			const p = paramOf(c, ft.typeNames[i], ft.typeChildren[i]);
			if (p == null) return null;
			if (p.kind == BoundaryKind.Callback) {
				p.mode = BoundaryMode.Kept;
				p.keptLabel = keptLabel(c, p.name, c.fnName, use.at);
			}
			params.push(p);
		}
		const shape = plainShape(BoundaryKind.Handle, false);
		shape.handle = className;
		shape.className = classKeyOf(use.classSym, c.entryPath);
		return shape;
	}
	if (isGenericFn(fnFlagsOf(method)) || hasGenericParams(method.symbolType)) {
		cannotCross(
			c,
			"generic",
			"it is generic, and a boundary function has one concrete signature; "
				+ "call it from a @wasm function",
		);
		return null;
	}
	const ft = peeled(method.symbolType);
	let ok = true;
	for (let i = 0; i < ft.typeChildren.length; i += 1) {
		if (ft.typeNames[i] == "this") continue;
		const p = paramOf(c, ft.typeNames[i], ft.typeChildren[i]);
		if (p == null) {
			ok = false;
		} else {
			if (p.kind == BoundaryKind.Callback) {
				p.mode = BoundaryMode.Kept;
				p.keptLabel = keptLabel(c, p.name, c.fnName, use.at);
			}
			params.push(p);
		}
	}
	const result = resultOf(c, ft.typeReturn);
	return ok ? result : null;
}

function accessTag(access: MemberAccess): string {
	return match (access) {
		MemberAccess.Call => "m",
		MemberAccess.Get => "g",
		MemberAccess.Set => "s",
		MemberAccess.New => "n",
	};
}

function accessorOf(use: MemberUse): string | null {
	if (use.access != MemberAccess.Call || use.method == null) return null;
	const decl = use.method!.declNode;
	const flagged = decl != null && (decl.kind == NodeKind.DecoratedDecl ? false : decl.flags.has(NodeFlag.Accessor));
	return flagged ? use.property.substring(4) : null;
}

export function memberFunctions(
	instantiation: InstantiationState,
	modulePath: string,
	entryPath: string,
	exports: ExportedSymInfo[],
	className: string,
	uses: MemberUse[],
	jsObjectOf: JsObjectOf | null = null,
): Manifest {
	const key = moduleKeyOf(modulePath, entryPath);
	const c: Collector = {
		instantiation,
		errors: [],
		fnName: "",
		modulePath,
		entryPath,
		at: makeLoc(0, 0),
		exports,
		handles: [],
		jsObjectOf,
		stdError: null,
	};
	const functions: BoundaryFunction[] = [];
	for (const use of uses) {
		const tag = accessTag(use.access);
		const exportSymbol = `msb_${key}_${className}_${tag}_${use.jsName}`;
		if (functions.some((f) => f.exportSymbol == exportSymbol)) continue;
		const accessor = accessorOf(use);
		c.fnName = `${className}.${accessor ?? use.property}`;
		c.modulePath = use.file;
		c.at = use.at;
		const params = use.access == MemberAccess.New ? [] : [receiverParam(className)];
		const result = memberSignature(c, use, className, params);
		if (result == null) continue;
		const f = assembled(c, key, c.fnName, 0, exportSymbol, params, result!, use.at);
		if (f == null) continue;
		f.modulePath = modulePath;
		f.member = {
			classKey: classKeyOf(use.classSym, entryPath),
			property: use.property,
			jsName: use.jsName,
			access: use.access,
			accessor,
		};
		functions.push(f);
	}
	return { functions, errors: c.errors, handles: c.handles };
}

export interface InitCopy {
	name: string;
	target: string;
	type: Type | null;
	mutable: boolean;
	at: SourceLocation;
}

export function initFunctions(
	instantiation: InstantiationState,
	modulePath: string,
	entryPath: string,
	copies: InitCopy[],
	jsObjectOf: JsObjectOf | null = null,
): Manifest {
	const key = moduleKeyOf(modulePath, entryPath);
	const c: Collector = {
		instantiation,
		errors: [],
		fnName: "",
		modulePath,
		entryPath,
		at: makeLoc(0, 0),
		exports: [],
		handles: [],
		jsObjectOf,
		stdError: null,
	};
	const what = "its value, which JS-side code reads while wasm-placed code "
		+ "reads it too, so its initializer runs once in wasm and JS gets a copy,";
	const functions: BoundaryFunction[] = [];
	for (const copy of copies) {
		c.fnName = copy.target;
		c.at = copy.at;
		if (copy.type != null && copy.mutable) {
			cannotCross(
				c,
				"mutable-copy",
				`${what} is mutable, so JS and wasm would each keep their own `
					+ "copy and neither would see the other's changes; reach it only "
					+ "through @wasm functions, or make it a const",
			);
			continue;
		}
		const result = copy.type == null
			? plainShape(BoundaryKind.Void, false)
			: resultOf(c, copy.type, what);
		if (result == null) continue;
		const exportSymbol = `msb_${key}_${copy.name}`;
		const f = assembled(c, key, copy.name, 0, exportSymbol, [], result!, copy.at);
		if (f != null) functions.push(f!);
	}
	return { functions, errors: c.errors, handles: c.handles };
}

export interface JsCallShape {
	callback: BoundaryCallback | null;
	errors: BoundaryRefusal[];
}

export function jsCallShape(
	instantiation: InstantiationState,
	modulePath: string,
	entryPath: string,
	sym: Symbol,
	at: SourceLocation,
	jsObjectOf: JsObjectOf | null = null,
	exports: ExportedSymInfo[] = [],
): JsCallShape {
	return jsCallShapeOf(instantiation, modulePath, entryPath, sym.name, sym.symbolType, sym.overloads.length > 0, at, jsObjectOf, exports);
}

export function jsCallShapeOf(
	instantiation: InstantiationState,
	modulePath: string,
	entryPath: string,
	name: string,
	t: Type | null,
	overloaded: boolean,
	at: SourceLocation,
	jsObjectOf: JsObjectOf | null = null,
	exports: ExportedSymInfo[] = [],
	closuresLent: boolean = true,
): JsCallShape {
	const c: Collector = {
		instantiation,
		errors: [],
		fnName: name,
		modulePath,
		entryPath,
		at,
		exports,
		handles: [],
		jsObjectOf,
		stdError: null,
	};
	if (t == null || t!.kind != TypeKind.Function || hasGenericParams(t!) || overloaded) {
		cannotCross(
			c,
			"js-call-shape",
			"wasm-placed code calls it, it is declared for JS only, and a generic "
				+ "or overloaded JS function has no single boundary form: declare one "
				+ "extern function per signature",
		);
		return { callback: null, errors: c.errors };
	}
	const callback = callbackOf(
		c,
		"this JS function, which wasm-placed code calls,",
		t!,
		"a JS function called from wasm",
		true,
		closuresLent,
	);
	return { callback, errors: c.errors };
}
