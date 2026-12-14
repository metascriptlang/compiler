// JavaScript Codegen — value-type copy-on-assignment.
//
// The native pipeline gets copy semantics from analyzer-generated hooks; the JS
// pipeline skips that layer (it is DRC-bound), so the copy decision is remade
// here per emission site from the static type, the same way the reference's JS
// backend decides at assignment and object construction. Vec and T[] are both plain JS arrays at runtime, so
// a generic structural clone cannot exist — the walker must be per-type.

import { Node, NodeKind, NodeFlag, Type, TypeKind, TypeFlag } from "../../ast/node";
import {
	ArrayAccessData, BinaryExprData, CallExprData, ConditionalExprData, HiddenDerefData, MemberExprData, SpreadExprData, TypeAssertionData,
} from "../../ast/node";
import { isViewBinding } from "../../checker/symbol";
import { isRuntimeProcCall } from "../../transform/util";
import { findSharedUnitDiscriminant, isAllStringLiteralUnion, isNullableShape, isStructType, needsValueCopy, peelToStruct, setRepr, valueCopyRepr, isGeneratorResult, asyncIteratorYield } from "../../checker/types";
import { emit, emitNode, JSGenerator, jsTypedArrayName, jsPropertyKey, jsPropertyAccess, escapeJSString, identFromKey } from "./emit";

export function jsDefaultValue(t: Type | null): string {
	return defaultValueOf(t, []);
}

export function jsMovedValue(t: Type | null): string {
	if (t == null) return "";
	if (isNullableShape([t])) return "null";
	const repr = valueCopyRepr(t);
	if (repr == null) return "";
	if (repr.kind == TypeKind.Array) return "[]";
	if (repr.kind == TypeKind.Struct && isStructType(repr) && !repr.typeFlags.has(TypeFlag.IsMaybe)) return holdsOwnedParts(t, []) ? defaultValueOf(t, []) : "";
	return repr.kind == TypeKind.String ? "\"\"" : "";
}

function holdsOwnedParts(declared: Type | null, open: Type[]): boolean {
	if (declared != null && isNullableShape([declared])) return true;
	const t = valueCopyRepr(declared);
	if (t == null) return false;
	if (t.kind == TypeKind.Struct && isStructType(t) && !t.typeFlags.has(TypeFlag.IsMaybe)) {
		if (open.includes(t)) return false;
		open.push(t);
		let owned = false;
		for (const c of t.typeChildren) owned = owned || holdsOwnedParts(c, open);
		open.pop();
		return owned;
	}
	if (t.kind == TypeKind.SizedArray) return holdsOwnedParts(t.typeReturn, open);
	return !(t.kind == TypeKind.Number || t.kind == TypeKind.Float32 || t.kind == TypeKind.Float64
		|| t.kind == TypeKind.Int8 || t.kind == TypeKind.Int16 || t.kind == TypeKind.Int32
		|| t.kind == TypeKind.Uint8 || t.kind == TypeKind.Uint16 || t.kind == TypeKind.Uint32
		|| t.kind == TypeKind.Int64 || t.kind == TypeKind.Uint64 || t.kind == TypeKind.BigInt
		|| t.kind == TypeKind.Boolean || t.kind == TypeKind.Enum || t.kind == TypeKind.Char);
}

function defaultValueOf(declared: Type | null, open: Type[]): string {
	if (declared != null && isNullableShape([declared])) return "null";
	const t = valueCopyRepr(declared);
	if (t == null) return "";
	if (t.kind == TypeKind.Struct && !t.typeFlags.has(TypeFlag.IsMaybe)) {
		if (!isStructType(t)) return "null";
		if (open.includes(t)) return "";
		open.push(t);
		const fields: string[] = [];
		for (let i = 0; i < t.typeNames.length; i += 1) {
			const v = defaultValueOf(i < t.typeChildren.length ? t.typeChildren[i] : null, open);
			if (v != "") fields.push(`${jsPropertyKey(t.typeNames[i])}: ${v}`);
		}
		open.pop();
		return fields.length == 0 ? "{}" : `{ ${fields.join(", ")} }`;
	}
	if (t.kind == TypeKind.SizedArray) {
		const size = t.typeValue;
		const elemType = t.typeReturn;
		if (elemType != null) {
			const typedName = jsTypedArrayName(elemType.kind);
			if (typedName != "") return `new ${typedName}(${size})`;
			const elemInit = defaultValueOf(elemType, open);
			if (elemInit != "") return `globalThis.Array.from({ length: ${size} }, () => (${elemInit}))`;
		}
		return `new globalThis.Array(${size}).fill(null)`;
	}
	if (t.kind == TypeKind.Array) return "[]";
	if (t.kind == TypeKind.Number || t.kind == TypeKind.Float32 || t.kind == TypeKind.Float64
			|| t.kind == TypeKind.Int8 || t.kind == TypeKind.Int16 || t.kind == TypeKind.Int32
			|| t.kind == TypeKind.Uint8 || t.kind == TypeKind.Uint16 || t.kind == TypeKind.Uint32
			|| t.kind == TypeKind.Enum || t.kind == TypeKind.Char) return "0";
	if (t.kind == TypeKind.Int64 || t.kind == TypeKind.Uint64 || t.kind == TypeKind.BigInt) return "0n";
	if (t.kind == TypeKind.Boolean) return "false";
	if (t.kind == TypeKind.String) return "\"\"";
	if (t.kind == TypeKind.StringLiteral || isAllStringLiteralUnion(t)) return "\"\"";
	if (t.kind == TypeKind.NumberLiteral || (t.kind == TypeKind.Union && t.typeChildren.length > 0
			&& t.typeChildren.every((m: Type): boolean => m.kind == TypeKind.NumberLiteral))) return "0";
	if (t.kind == TypeKind.BooleanLiteral) return "false";
	if (t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr || t.kind == TypeKind.Borrow
			|| t.kind == TypeKind.Function || t.kind == TypeKind.CString || t.kind == TypeKind.Null) return "null";
	return "";
}

function typeKey(t: Type): string {
	return keyOf(t, []);
}

function keyOf(t: Type, open: Type[]): string {
	if (t.kind == TypeKind.GenericInstance && isStructType(t.typeReturn)) return keyOf(t.typeReturn as Type, open);
	if (t.kind == TypeKind.Struct || t.kind == TypeKind.Union) {
		const at = open.indexOf(t);
		if (at >= 0) return "R:" + (open.length - at).toString();
		open.push(t);
		let key = (t.kind == TypeKind.Struct ? "S:" : "U:") + t.typeName + "(";
		for (let i = 0; i < t.typeChildren.length; i += 1) {
			const fname = t.kind == TypeKind.Struct && i < t.typeNames.length ? t.typeNames[i] : "";
			key = key + fname + ":" + keyOf(t.typeChildren[i], open) + ",";
		}
		open.pop();
		return key + ")";
	}
	if (t.kind == TypeKind.Tuple) {
		let key = "T:(";
		for (const c of t.typeChildren) key = key + keyOf(c, open) + ",";
		return key + ")";
	}
	if (t.kind == TypeKind.Set) {
		const repr = setRepr(t);
		if (repr != null) return "K:" + keyOf(repr, open);
		if (t.typeValue > 0) return "K:" + t.typeValue.toString();
	}
	if (t.kind == TypeKind.Array && t.typeReturn != null) return "A:" + keyOf(t.typeReturn, open);
	if (t.kind == TypeKind.SizedArray && t.typeReturn != null) return "F:" + keyOf(t.typeReturn, open);
	return "p" + (t.kind as int32).toString();
}

function sharedDiscriminant(union: Type): string {
	return findSharedUnitDiscriminant(union);
}

// An ordinary `S | R` holds a value-struct arm by value, as on C, but carries no
// discriminant metadata: its arms are told apart by the literal field they share.
function isMixedUnion(t: Type | null): boolean {
	if (t == null || t.kind != TypeKind.Union || t.typeFlags.has(TypeFlag.ValueUnion)) return false;
	if (sharedDiscriminant(t) == "") return false;
	return t.typeChildren.some((c) => needsValueCopy(c));
}

// A generator's iterator, sync or async, is the host's generator object, which its next() needs as its receiver: it
// is held by reference, as Iterator<T> is.
function copies(t: Type | null): boolean {
	if (isGeneratorResult(t) || asyncIteratorYield(t) != null) return false;
	return needsValueCopy(t) || isMixedUnion(valueCopyRepr(t));
}

function copyExpr(gen: JSGenerator, t: Type | null, src: string): string {
	t = valueCopyRepr(t);
	if (!copies(t)) return src;
	return copyFnName(gen, t as Type) + "(" + src + ")";
}

function copyFnName(gen: JSGenerator, t: Type): string {
	const h = gen.helpers;
	const key = typeKey(t);
	let i = 0;
	while (i < h.copyKeys.length) {
		if (h.copyKeys[i] == key) return h.copyNames[i];
		i += 1;
	}
	const name = "msValCopy_" + identFromKey(key);
	h.copyKeys.push(key);
	h.copyNames.push(name);
	gen.staticSlots.push(buildCopyFn(gen, t, name));
	return name;
}

function buildCopyFn(gen: JSGenerator, t: Type, name: string): string {
	let body = "";
	if (t.kind == TypeKind.Struct) {
		body = "return { ";
		let i = 0;
		while (i < t.typeNames.length) {
			if (i > 0) body = body + ", ";
			const fname = t.typeNames[i];
			const ft = i < t.typeChildren.length ? t.typeChildren[i] : null;
			body = body + jsPropertyKey(fname) + ": " + copyExpr(gen, ft, "v" + jsPropertyAccess(fname));
			i += 1;
		}
		body = body + " };";
	} else if (t.kind == TypeKind.Tuple) {
		body = "return [";
		let i = 0;
		while (i < t.typeChildren.length) {
			if (i > 0) body = body + ", ";
			body = body + copyExpr(gen, t.typeChildren[i], "v[" + i.toString() + "]");
			i += 1;
		}
		body = body + "];";
	} else if (t.kind == TypeKind.Union) {
		body = t.typeFlags.has(TypeFlag.ValueUnion) ? unionCopyBody(gen, t) : mixedUnionCopyBody(gen, t);
	} else {
		const elem = valueCopyRepr(t.typeReturn);
		const typedName = t.kind == TypeKind.SizedArray && elem != null
			? jsTypedArrayName(elem.kind) : "";
		if (copies(elem)) {
			body = "return v.map(" + copyFnName(gen, elem as Type) + ");";
		} else if (typedName != "" ) {
			body = "return v.slice();";
		} else {
			body = "return v.slice();";
		}
	}
	return "function " + name + "(v) { if (v === null || v === void 0) return v; " + body + " }\n";
}

function armDiscriminant(union: Type, key: string): string {
	const disc = union.typeExtra as Type;
	if (disc.kind != TypeKind.Enum) return key;
	const parts = key.split(".");
	const member = parts[parts.length - 1];
	const at = disc.typeNames.indexOf(member);
	return (at < disc.typeChildren.length && disc.typeChildren[at] != null ? disc.typeChildren[at].typeValue : at).toString();
}

function unionCopyBody(gen: JSGenerator, union: Type): string {
	let body = "switch (v." + union.typeNames[0] + ") { ";
	for (let i = 0; i < union.typeChildren.length; i += 1) {
		body = body + "case " + armDiscriminant(union, union.typeNames[i + 1]) + ": return " + copyFnName(gen, valueCopyRepr(union.typeChildren[i]) as Type) + "(v); ";
	}
	return body + "default: throw new globalThis.Error(\"copy of a union whose discriminant matches no arm\"); }";
}

function mixedUnionCopyBody(gen: JSGenerator, union: Type): string {
	const field = sharedDiscriminant(union);
	let body = "switch (v" + jsPropertyAccess(field) + ") { ";
	for (const arm of union.typeChildren) {
		if (!needsValueCopy(arm)) continue;
		const struct = peelToStruct(arm) as Type;
		const lit = struct.typeChildren[struct.typeNames.indexOf(field)];
		const key = lit.kind == TypeKind.StringLiteral ? "\"" + escapeJSString(lit.typeName) + "\"" : lit.typeName;
		body = body + "case " + key + ": return " + copyFnName(gen, valueCopyRepr(arm) as Type) + "(v); ";
	}
	return body + "default: return v; }";
}

function isElementRead(n: Node): boolean {
	const sym = n.resolvedSym;
	return sym != null && (sym.name == "msArrayAt" || sym.name == "msSpanAt");
}

function isFreshRvalue(n: Node): boolean {
	match (n.kind) {
		NodeKind.NumberLiteral => { return true; },
		NodeKind.StringLiteral => { return true; },
		NodeKind.BooleanLiteral => { return true; },
		NodeKind.ArrayLiteral => { return true; },
		NodeKind.ObjectLiteral => { return true; },
		NodeKind.CallExpr => { return isRuntimeProcCall(n, "msScopeIn") ? isFreshRvalue((n.data as CallExprData).arguments[1]) : !isElementRead(n); },
		NodeKind.NewExpr => { return true; },
		NodeKind.MoveExpr => { return true; },
		NodeKind.ArrowFunction => { return true; },
		NodeKind.FunctionExpr => { return true; },
		NodeKind.BinaryExpr => {
			const d = n.data as BinaryExprData;
			return d.operator != "=";
		},
		NodeKind.ConditionalExpr => {
			const d = n.data as ConditionalExprData;
			return isFreshRvalue(d.ternaryConsequent) && isFreshRvalue(d.ternaryAlternate);
		},
		NodeKind.TypeAssertion => {
			const d = n.data as TypeAssertionData;
			return isFreshRvalue(d.asExpr);
		},
		_ => { return false; },
	};
}

export function emitCopyOnRead(gen: JSGenerator, node: Node): void {
	const t = valueCopyRepr(node.nodeType);
	if (!copies(t) || isFreshRvalue(node)) {
		emitNode(gen, node);
		return;
	}
	emit(gen, copyFnName(gen, t as Type) + "(");
	emitNode(gen, node);
	emit(gen, ")");
}

export function valueCopyFnName(gen: JSGenerator, t: Type | null): string {
	const repr = valueCopyRepr(t);
	if (!copies(repr)) return "";
	return copyFnName(gen, repr as Type);
}

// Assignment into a location that already holds a value copies in place:
// every other pointer to that location keeps seeing it, as on C.
function assignFnName(gen: JSGenerator, t: Type): string {
	const h = gen.helpers;
	const key = typeKey(t);
	let i = 0;
	while (i < h.assignKeys.length) {
		if (h.assignKeys[i] == key) return h.assignNames[i];
		i += 1;
	}
	const name = "msValAssign_" + identFromKey(key);
	h.assignKeys.push(key);
	h.assignNames.push(name);
	gen.staticSlots.push(buildAssignFn(gen, t, name));
	return name;
}

function assignExpr(gen: JSGenerator, t: Type | null, dst: string, src: string): string {
	t = valueCopyRepr(t);
	if (!needsValueCopy(t)) return copyExpr(gen, t, src);
	return assignFnName(gen, t as Type) + "(" + dst + ", " + src + ")";
}

function buildAssignFn(gen: JSGenerator, t: Type, name: string): string {
	const copy = copyFnName(gen, t);
	let body = "";
	if (t.kind == TypeKind.Struct) {
		let i = 0;
		while (i < t.typeNames.length) {
			const f = t.typeNames[i];
			const ft = i < t.typeChildren.length ? t.typeChildren[i] : null;
			const at = jsPropertyAccess(f);
			body = body + "d" + at + " = " + assignExpr(gen, ft, "d" + at, "v" + at) + "; ";
			i += 1;
		}
	} else if (t.kind == TypeKind.Union) {
		body = "const c = " + copy + "(v); for (const k of globalThis.Object.keys(d)) delete d[k]; globalThis.Object.assign(d, c); ";
	} else if (t.kind == TypeKind.Tuple) {
		let i = 0;
		while (i < t.typeChildren.length) {
			const at = "[" + i.toString() + "]";
			body = body + "d" + at + " = " + assignExpr(gen, t.typeChildren[i], "d" + at, "v" + at) + "; ";
			i += 1;
		}
	} else {
		body = "if (globalThis.ArrayBuffer.isView(d)) { if (d.length !== v.length) return " + copy + "(v); d.set(v); return d; } "
			+ "d.length = v.length; "
			+ "for (let i = 0; i < v.length; i++) d[i] = " + assignExpr(gen, t.typeReturn, "d[i]", "v[i]") + "; ";
	}
	return "function " + name + "(d, v) { if (v === null || v === void 0) return v; "
		+ "if (d === null || d === void 0) return " + copy + "(v); " + body + "return d; }\n";
}

function isSimpleLvalue(n: Node): boolean {
	match (n.kind) {
		NodeKind.Identifier => { return true; },
		NodeKind.NumberLiteral => { return true; },
		NodeKind.StringLiteral => { return true; },
		NodeKind.MemberExpr => {
			const d = n.data as MemberExprData;
			return !d.isOptional && isSimpleLvalue(d.object);
		},
		NodeKind.ArrayAccess => {
			const d = n.data as ArrayAccessData;
			return isSimpleLvalue(d.array) && isSimpleLvalue(d.index);
		},
		NodeKind.HiddenDeref => { return isSimpleLvalue((n.data as HiddenDerefData).expr); },
		_ => { return false; },
	};
}

// A value parameter or a for-of binding is a view of the caller's value: an
// assignment to it rebinds to its own copy (C gives it an owned shadow,
// CK-18/CK-30), it never writes through into the value it views.
function storeFnName(gen: JSGenerator, t: Type): string {
	const h = gen.helpers;
	const key = "store:" + typeKey(t);
	let i = 0;
	while (i < h.assignKeys.length) {
		if (h.assignKeys[i] == key) return h.assignNames[i];
		i += 1;
	}
	const name = "msValStore_" + identFromKey(typeKey(t));
	h.assignKeys.push(key);
	h.assignNames.push(name);
	gen.staticSlots.push("function " + name + "(o, k, v) { return o[k] = " + assignFnName(gen, t) + "(o[k], v); }\n");
	return name;
}

// Assignment of a value struct into a location that already holds one writes
// into that location's object: every Ptr to the location keeps seeing it,
// as on C. `x[] = v` writes through the pointer. A view binding rebinds (the
// caller emits `x = copy(v)`); so does a location that cannot be named twice
// without evaluating its parts twice, through `msValStore_` (object, key).
export function emitValueAssign(gen: JSGenerator, left: Node, right: Node): boolean {
	const t = valueCopyRepr(left.nodeType);
	if (!needsValueCopy(t)) return false;
	if (left.kind == NodeKind.HiddenDeref && left.flags.has(NodeFlag.ExplicitDeref)) {
		emit(gen, assignFnName(gen, t as Type) + "(");
		emitNode(gen, left);
		emit(gen, ", ");
		emitNode(gen, right);
		emit(gen, ")");
		return true;
	}
	if (left.kind == NodeKind.Identifier && isViewBinding(left.resolvedSym)) return false;
	const assign = assignFnName(gen, t as Type);
	if (isSimpleLvalue(left)) {
		emitNode(gen, left);
		emit(gen, " = " + assign + "(");
		emitNode(gen, left);
		emit(gen, ", ");
		emitNode(gen, right);
		emit(gen, ")");
		return true;
	}
	if (left.kind == NodeKind.ArrayAccess) {
		const d = left.data as ArrayAccessData;
		emit(gen, storeFnName(gen, t as Type) + "(");
		emitNode(gen, d.array);
		emit(gen, ", ");
		emitNode(gen, d.index);
		emit(gen, ", ");
		emitNode(gen, right);
		emit(gen, ")");
		return true;
	}
	if (left.kind == NodeKind.MemberExpr && !(left.data as MemberExprData).isOptional) {
		const d = left.data as MemberExprData;
		emit(gen, storeFnName(gen, t as Type) + "(");
		emitNode(gen, d.object);
		emit(gen, ", \"" + escapeJSString(d.property) + "\", ");
		emitNode(gen, right);
		emit(gen, ")");
		return true;
	}
	return false;
}

// The element type an array value of static type `t` holds, through a
// `T[]` (Ref<Array>) envelope; null when `t` is not an array.
export function arrayOf(t: Type | null): Type | null {
	t = valueCopyRepr(t);
	if (t != null && t.kind == TypeKind.Ref && t.typeReturn != null) t = t.typeReturn;
	if (t != null && (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray)) return t;
	return null;
}

// Native code knows no value semantics. A value that crosses into it through a
// `sink` parameter is stored there, so it is copied in; a value that comes back out
// shares the native store's object, so it is copied out — for an array result
// of value structs, element by element.
export function emitNativeArg(gen: JSGenerator, arg: Node, formal: Type | null): void {
	if (formal != null && formal.kind == TypeKind.Sink) {
		emitCopyOnRead(gen, arg);
		return;
	}
	emitNode(gen, arg);
}

export function nativeResultCopy(gen: JSGenerator, t: Type | null): string {
	const r = valueCopyRepr(t);
	if (copies(r)) return copyFnName(gen, r as Type);
	const arr = arrayOf(t);
	if (arr != null && copies(arr.typeReturn)) return copyFnName(gen, arr);
	return "";
}

// `[...xs]`: a spread copies each value-struct element, as an array literal
// copies each listed element.
export function emitArrayElement(gen: JSGenerator, el: Node): void {
	if (el.kind != NodeKind.SpreadExpr) {
		emitCopyOnRead(gen, el);
		return;
	}
	const arg = (el.data as SpreadExprData).spreadArg;
	const arr = arrayOf(arg.nodeType);
	emit(gen, "...");
	if (arr != null && copies(arr.typeReturn) && !isFreshRvalue(arg)) {
		emit(gen, copyFnName(gen, arr) + "(");
		emitNode(gen, arg);
		emit(gen, ")");
		return;
	}
	emitNode(gen, arg);
}
