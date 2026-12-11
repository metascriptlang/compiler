// JSON Prelude — auto-loaded ECMAScript-style facade.
// All codec infrastructure lives in std/serialize/json/. This file is the
// user-facing surface (re-exports + JSON class) so existing JSON.parse<T> /
// JSON.stringify<T> patterns work without explicit imports.

export { JsonKind, JsonValue, JsonValueData, jsonToString, jsonToNumber, jsonToBoolean, jsonToInt32, jsonToInt64 } from "std/serialize/json/types";
export {
	jsonNull, jsonBool, jsonNumber, jsonString, jsonArray, jsonObject, _jsonObjectOmitAbsent, jsonInt, _jsonEnumName, _jsonCopy,
	jsonArrayOfStrings, jsonArrayOfBooleans, jsonArrayOfNumbers, jsonArrayOfFloat32,
	jsonArrayOfInt8, jsonArrayOfInt16, jsonArrayOfInt32, jsonArrayOfInt64,
	jsonArrayOfUint8, jsonArrayOfUint16, jsonArrayOfUint32,
} from "std/serialize/json/builder";
export { stringify, stringifyPretty } from "std/serialize/json/stringify";
export { parseJson } from "std/serialize/json/parser";
export {
	asString, asNumber, asBoolean, asInt32, asInt64, at, length, getDynamicField, setDynamicField,
	jsonToStringArray, jsonToBooleanArray, jsonToNumberArray, jsonToFloat32Array,
	jsonToInt8Array, jsonToInt16Array, jsonToInt32Array, jsonToInt64Array,
	jsonToUint8Array, jsonToUint16Array, jsonToUint32Array,
	jsonToStringArrayE, jsonToBooleanArrayE, jsonToNumberArrayE, jsonToFloat32ArrayE,
	jsonToInt8ArrayE, jsonToInt16ArrayE, jsonToInt32ArrayE, jsonToInt64ArrayE,
	jsonToUint8ArrayE, jsonToUint16ArrayE, jsonToUint32ArrayE,
	kindName, reqString, reqBoolean, reqNumber, reqInt64, reqInt8, reqInt16, reqInt32, reqUint8, reqUint16, reqUint32, reqUint64, reqArray, reqObject, joinDecodeErrors,
	_jsonCheckDiscStr, _jsonIsNull, _jsonDistinct, _jsonDistinctNull, _jsonEnumOrd, _jsonEnumOrdE, _jsonLiteralMatches,
	_jsonSizedItem, _jsonSizedItemE, _jsonSizedErrs, _jsonSizedEmptyE,
} from "std/serialize/json/accessors";

// Macro system constraint: when macro X's expansion result contains a call
// to macro Y, the importing module must also have Y in its macroBodyRegistry
// — recursive expansion looks up each name in the LOCAL registry, not the
// defining module's. Here `jsonStringify` body emits `jsonValueOf(...)`
// calls, so we must import `jsonValueOf` even though we never call it
// directly. Same for the other two macros.
import { jsonStringify, jsonValueOf, jsonValueToStruct, jsonValueToStructE, jsonReadsObject } from "std/serialize/json";
import { Map } from "std/core/struct";

function _jsonStringifyTyped<T>(value: T): string {
	return jsonStringify(value);
}

// Strict contract: the MS type is the contract. Syntax errors, a top level
// of the wrong kind, missing fields, and kind mismatches ALL surface as
// Result.err — never as fabricated defaults. Optional fields are spelled
// `T | null` in the interface, not by tolerating absence. A struct, tagged
// struct or Map needs an object at the top level; an array or atomic T is
// read whole and reports its own kind.
function _jsonParseTyped<T>(input: string): Result<T, string> {
	const pr = parseJson(input);
	if (!pr.ok) return Result.err(pr.error);
	const root: JsonValue = pr.value;
	const errs: string[] = [];
	if (jsonReadsObject(null as T | null)) {
		root.reqObject("", "", errs);
		if (errs.length > 0) return Result.err(errs[0]);
	}
	const v: T = jsonValueToStructE(root, null as T | null, errs, "");
	if (errs.length > 0) return Result.err(joinDecodeErrors(errs));
	return Result.ok(v);
}

// ===== V2 — generic helpers for non-atomic-builtin element arrays =====
//
// While-loop deliberate: for..of in macro-target prelude helpers triggers a
// DCE bug (helpers get pruned from link). See memory
// project_serialize_v15_array_support.
//
// `_jsonToIntArray<T>` / `_jsonToArrayOfValues<T>` are the decode-side mirrors
// (used by jsonValueToStruct macro).

export function _jsonArrayOfInts<T>(arr: Readonly<Span<T>>): JsonValue {
	const items: JsonValue[] = [];
	let i = 0;
	while (i < arr.length) {
		items.push(jsonInt(arr[i] as int64));
		i = i + 1;
	}
	return jsonArray(items);
}

export function _jsonArrayOfValues<T>(arr: Readonly<Span<T>>): JsonValue {
	const items: JsonValue[] = [];
	let i = 0;
	while (i < arr.length) {
		items.push(jsonValueOf(arr[i]));
		i = i + 1;
	}
	return jsonArray(items);
}

export function _jsonObjectOfValues<V>(m: Readonly<Map<string, V>>): JsonValue {
	const names: string[] = [];
	const items: JsonValue[] = [];
	const ks = m.keys();
	const vs = m.values();
	let i = 0;
	while (i < ks.length) {
		names.push(ks[i]);
		items.push(jsonValueOf(vs[i]));
		i = i + 1;
	}
	return jsonObject(names, items);
}

export function _jsonHooked<T>(v: T): T {
	return v;
}

export function _jsonNullable<T>(v: Readonly<T | null>): JsonValue {
	if (v == null) return jsonNull();
	return jsonValueOf(v);
}

export function _jsonLiteralE<T>(
	v: JsonValue,
	members: T[],
	errs: string[],
	pfx: string,
	field: string,
): T {
	const texts: string[] = [];
	for (let i = 0; i < members.length; i++) {
		const member = jsonValueOf(members[i]);
		if (_jsonLiteralMatches(v, member)) return members[i];
		texts.push(stringify(member, false));
	}
	const got = v == null ? "null" : stringify(v, false);
	errs.push("field '" + pfx + field + "': expected " + texts.join(" | ") + ", got " + got);
	return members[0];
}

export function _jsonArrayOfEnums<T>(arr: Readonly<Span<T>>, ords: int32[], names: string[]): JsonValue {
	const items: JsonValue[] = [];
	let i = 0;
	while (i < arr.length) {
		items.push(_jsonEnumName(arr[i] as int32, ords, names));
		i = i + 1;
	}
	return jsonArray(items);
}

export function _jsonToEnumArray<T>(jv: JsonValue, witness: T | null, ords: int32[], names: string[]): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(_jsonEnumOrd(jv.items[i], ords, names) as T);
		i = i + 1;
	}
	return out;
}

export function _jsonToEnumArrayE<T>(jv: JsonValue, witness: T | null, ords: int32[], names: string[], enumName: string, errs: string[], arrPath: string): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(_jsonEnumOrdE(jv.items[i], ords, names, enumName, errs, arrPath + "[" + i.toString() + "]", "") as T);
		i = i + 1;
	}
	return out;
}

export function _jsonToBitSet<E>(jv: JsonValue, witness: E | null, ords: int32[], names: string[]): BitSet<E> {
	let out = 0 as BitSet<E>;
	for (const m of _jsonToEnumArray(jv, witness, ords, names)) out = out.incl(m);
	return out;
}

export function _jsonToBitSetE<E>(jv: JsonValue, witness: E | null, ords: int32[], names: string[], enumName: string, errs: string[], arrPath: string): BitSet<E> {
	let out = 0 as BitSet<E>;
	for (const m of _jsonToEnumArrayE(jv, witness, ords, names, enumName, errs, arrPath)) out = out.incl(m);
	return out;
}

export function _jsonToIntArray<T>(jv: JsonValue, witness: T | null): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(asInt64(jv.items[i]) as T);
		i = i + 1;
	}
	return out;
}

export function _jsonToIntArrayE<T>(jv: JsonValue, witness: T | null, errs: string[], arrPath: string): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		const item = jv.items[i];
		const value = item != null && item.kind == JsonKind.Int
			? item.intVal
			: reqInt64(item, elementPath(arrPath, i), "", errs);
		out.push(value as T);
		i = i + 1;
	}
	return out;
}

// Witness via T[] — needed for value-type T (enum, primitive alias) where
// `T | null` would canonicalize to Maybe<T> and fail to match the helper's
// `T | null` arg type. Caller passes `[] as <Elem>[]` and T binds from
// the element type.
export function _jsonToIntArrayWitness<T>(jv: JsonValue, witness: T[]): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(asInt64(jv.items[i]) as T);
		i = i + 1;
	}
	return out;
}

export function _jsonToArrayOfValues<T>(jv: JsonValue, witness: T | null): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(jsonValueToStruct(jv.items[i], witness));
		i = i + 1;
	}
	return out;
}

export function _jsonToVecOfValues<T>(jv: JsonValue, witness: T | null): Vec<T> {
	let out: Vec<T> = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(jsonValueToStruct(jv.items[i], witness));
		i = i + 1;
	}
	return out;
}

// Strict mirrors. `arrPath` is the dotted path of the ARRAY itself, so
// element messages read `field 'items[0].qty': ...` and a non-object element
// reads `field 'items[0]': expected object, got int`.
function _jsonStructElementE<T>(item: JsonValue, witness: T | null, errs: string[], path: string): T {
	const el: JsonValue = item != null && item.kind == JsonKind.Object
		? item
		: reqObject(item, path, "", errs);
	const firstElementError = errs.length;
	const value: T = jsonValueToStructE(el, witness, errs, "");
	if (errs.length > firstElementError) {
		prefixFieldErrors(errs, firstElementError, path + ".");
	}
	return value;
}

export function _jsonToStructArrayE<T>(jv: JsonValue, witness: T | null, errs: string[], arrPath: string): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(_jsonStructElementE(jv.items[i], witness, errs, elementPath(arrPath, i)));
		i = i + 1;
	}
	return out;
}

export function _jsonToStructVecE<T>(jv: JsonValue, witness: T | null, errs: string[], arrPath: string): Vec<T> {
	let out: Vec<T> = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(_jsonStructElementE(jv.items[i], witness, errs, elementPath(arrPath, i)));
		i = i + 1;
	}
	return out;
}

export function _jsonSizedElemE<T>(v: JsonValue, witness: T | null, n: int32, i: int32, errs: string[], arrPath: string): T {
	const item = _jsonSizedItemE(v, n, i, errs, arrPath, "");
	const sink = _jsonSizedErrs(v, n, errs);
	if (jsonReadsObject(null as T | null)) return _jsonStructElementE(item, witness, sink, elementPath(arrPath, i));
	return jsonValueToStructE(item, witness, sink, elementPath(arrPath, i));
}

export function _jsonSizedElem<T>(v: JsonValue, witness: T | null, n: int32, i: int32): T {
	return jsonValueToStruct(_jsonSizedItem(v, n, i), witness);
}

// An array or atomic element: jsonValueToStructE reads it whole and reports
// under `arrPath[i]`.
export function _jsonToValueArrayE<T>(jv: JsonValue, witness: T | null, errs: string[], arrPath: string): T[] {
	const out: T[] = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(jsonValueToStructE(jv.items[i], witness, errs, elementPath(arrPath, i)));
		i = i + 1;
	}
	return out;
}

export function _jsonToValueVecE<T>(jv: JsonValue, witness: T | null, errs: string[], arrPath: string): Vec<T> {
	let out: Vec<T> = [];
	if (jv == null || jv.kind != JsonKind.Array) return out;
	let i = 0;
	while (i < jv.items.length) {
		out.push(jsonValueToStructE(jv.items[i], witness, errs, elementPath(arrPath, i)));
		i = i + 1;
	}
	return out;
}

function elementPath(arrPath: string, i: int32): string {
	return arrPath + "[" + i.toString() + "]";
}

function entryPath(mapPath: string, key: string): string {
	return mapPath == "" ? key : mapPath + "." + key;
}

const fieldErrorLead = "field '";

function prefixFieldErrors(errs: string[], from: int32, pfx: string): void {
	const leadWidth = fieldErrorLead.byteLength;
	for (let k = from; k < errs.length; k = k + 1) {
		const e = errs[k];
		if (e.byteSlice(0, leadWidth) != fieldErrorLead) {
			throw new Error("decode error without a field lead: " + e);
		}
		errs[k] = fieldErrorLead + pfx + e.byteSlice(leadWidth, e.byteLength);
	}
}


export function _jsonToStringMap<V>(jv: JsonValue, witness: V | null): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], asString(jv.values[i]) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToBooleanMap<V>(jv: JsonValue, witness: V | null): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], asBoolean(jv.values[i]) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToNumberMap<V>(jv: JsonValue, witness: V | null): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], asNumber(jv.values[i]) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToIntMap<V>(jv: JsonValue, witness: V | null): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], asInt64(jv.values[i]) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToStructMap<V>(jv: JsonValue, witness: V | null): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], jsonValueToStruct(jv.values[i], witness));
		i = i + 1;
	}
	return out;
}

export function _jsonToStringMapE<V>(jv: JsonValue, witness: V | null, errs: string[], mapPath: string): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	const entryPfx = mapPath == "" ? "" : mapPath + ".";
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], reqString(jv.values[i], entryPfx, jv.keys[i], errs) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToBooleanMapE<V>(jv: JsonValue, witness: V | null, errs: string[], mapPath: string): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	const entryPfx = mapPath == "" ? "" : mapPath + ".";
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], reqBoolean(jv.values[i], entryPfx, jv.keys[i], errs) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToNumberMapE<V>(jv: JsonValue, witness: V | null, errs: string[], mapPath: string): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	const entryPfx = mapPath == "" ? "" : mapPath + ".";
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], reqNumber(jv.values[i], entryPfx, jv.keys[i], errs) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToIntMapE<V>(jv: JsonValue, witness: V | null, errs: string[], mapPath: string): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	const entryPfx = mapPath == "" ? "" : mapPath + ".";
	let i = 0;
	while (i < jv.keys.length) {
		out.set(jv.keys[i], reqInt64(jv.values[i], entryPfx, jv.keys[i], errs) as V);
		i = i + 1;
	}
	return out;
}

export function _jsonToStructMapE<V>(jv: JsonValue, witness: V | null, errs: string[], mapPath: string): Map<string, V> {
	const out = new Map<string, V>();
	if (jv == null || jv.kind != JsonKind.Object) return out;
	let i = 0;
	while (i < jv.keys.length) {
		const value = jv.values[i];
		const el: JsonValue = value != null && value.kind == JsonKind.Object
			? value
			: reqObject(value, entryPath(mapPath, jv.keys[i]), "", errs);
		const firstEntryError = errs.length;
		out.set(jv.keys[i], jsonValueToStructE(el, witness, errs, ""));
		if (errs.length > firstEntryError) {
			prefixFieldErrors(errs, firstEntryError, entryPath(mapPath, jv.keys[i]) + ".");
		}
		i = i + 1;
	}
	return out;
}


export class JSON {
	static stringify<T>(value: T): string {
		return _jsonStringifyTyped<T>(value);
	}

	// Typed parse — `JSON.parse<Person>(s)` returns Result<Person, string>.
	// Macro-driven decode via `_jsonParseTyped`. T must be specified.
	static parse<T>(input: string): Result<T, string> {
		return _jsonParseTyped<T>(input);
	}

	// Untyped parse — `JSON.parseValue(s)` returns Result<JsonValue, string>.
	// Implementation of the SERIALIZE UntypedTree<JsonValue> capability
	// (see std/serialize/contracts.ms). Use when JSON shape is unknown
	// (e.g., third-party API responses); access fields via getDynamicField
	// protocol: `r.value.user.name.asString()`.
	static parseValue(input: string): Result<JsonValue, string> {
		return parseJson(input);
	}
}
