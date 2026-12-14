// JSON Accessors — extension methods on JsonValue
//
// Convention-based protocol methods (compiler synthesizes implicit calls):
//   value.getDynamicField("key")                              — dynamic field (Phase 1 protocol)
// Direct call still works for explicit invocation.
// Other accessors:
//   value.at(idx), value.length

import { JsonKind, JsonValue, asString, asNumber, asBoolean, asInt64 } from "./types";
import { jsonNull, jsonObject, jsonString, jsonInt, jsonNumber, jsonBool } from "./builder";

export { asString, asNumber, asBoolean, asInt32, asInt64 } from "./types";

// ===== Collection Accessors =====

export function at(this v: JsonValue, idx: number): JsonValue {
	if (v != null && v.kind == JsonKind.Array && idx >= 0 && idx < v.items.length) {
		return v.items[idx];
	}
	return jsonNull();
}

export function length(this v: JsonValue): number {
	if (v == null) return 0;
	return match (v.kind) {
		JsonKind.Array  => v.items.length,
		JsonKind.Object => v.keys.length,
		_ => 0,
	};
}

// ===== Strict (req*) accessors — fail-loud typed decode =====
//
// Same coercion rules as as*, but a kind mismatch APPENDS an error naming
// the field instead of silently returning the default. jsonValueToStructE
// emits these; the facade turns a non-empty errs into Result.err. Missing
// field and JSON null are indistinguishable here (both arrive as the
// jsonNull sentinel) — the message says "got null" for both.

export function kindName(k: JsonKind): string {
	return match (k) {
		JsonKind.Null => "null",
		JsonKind.Bool => "boolean",
		JsonKind.Number => "number",
		JsonKind.String => "string",
		JsonKind.Array => "array",
		JsonKind.Object => "object",
		JsonKind.Int => "int",
		_ => "unknown",
	};
}

// An empty path is the top level of a typed parse: the value itself, not a field.
function pushExpected(errs: string[], path: string, expected: string, got: string): void {
	errs.push(path == ""
		? "expected " + expected + " at top level, got " + got
		: "field '" + path + "': expected " + expected + ", got " + got);
}

function pushKindErr(errs: string[], pfx: string, field: string, expected: string, v: JsonValue): void {
	pushExpected(errs, pfx + field, expected, v == null ? "null" : kindName(v.kind));
}

export function reqString(this v: JsonValue, pfx: string, field: string, errs: string[]): string {
	if (v != null && v.kind == JsonKind.String) return v.strVal;
	pushKindErr(errs, pfx, field, "string", v);
	return "";
}

export function reqBoolean(this v: JsonValue, pfx: string, field: string, errs: string[]): boolean {
	if (v != null && v.kind == JsonKind.Bool) return v.boolVal;
	pushKindErr(errs, pfx, field, "boolean", v);
	return false;
}

// JSON wire has one number type; a field typed number accepts either carrier.
export function reqNumber(this v: JsonValue, pfx: string, field: string, errs: string[]): number {
	if (v != null) {
		if (v.kind == JsonKind.Number) return v.numVal;
		if (v.kind == JsonKind.Int) return v.intVal as number;
	}
	pushKindErr(errs, pfx, field, "number", v);
	return 0;
}

// Int carrier only — a float literal for an int field is a contract breach
// (the classification is a pure function of the source text, so both
// backends reject identically).
export function reqInt64(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	if (v != null && v.kind == JsonKind.Int) return v.intVal;
	pushKindErr(errs, pfx, field, "int", v);
	return 0 as int64;
}

// A sized-int field takes only the Int carrier that fits its width. An
// out-of-range value is a failed decode, never a wrapped or aborting cast:
// the typed readers below return in-range int64 values, so the emitted
// `as <width>` cast that follows them cannot trap. uint64 stops at the
// int64 maximum because the Int carrier holds an int64.
function reqIntIn(v: JsonValue, pfx: string, field: string, errs: string[], lo: int64, hi: int64, typeName: string): int64 {
	const n = reqInt64(v, pfx, field, errs);
	if (n < lo || n > hi) {
		pushExpected(errs, pfx + field, typeName, n.toString());
		return 0 as int64;
	}
	return n;
}

function reqIntAt(v: JsonValue, arrPath: string, i: int32, errs: string[], lo: int64, hi: int64, typeName: string): int64 {
	if (v != null && v.kind == JsonKind.Int && v.intVal >= lo && v.intVal <= hi) return v.intVal;
	return reqIntIn(v, jsonElemPath(arrPath, i), "", errs, lo, hi, typeName);
}

export function reqInt8(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, -128 as int64, 127 as int64, "int8");
}

export function reqInt16(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, -32768 as int64, 32767 as int64, "int16");
}

export function reqInt32(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, -2147483648 as int64, 2147483647 as int64, "int32");
}

export function reqUint8(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, 0 as int64, 255 as int64, "uint8");
}

export function reqUint16(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, 0 as int64, 65535 as int64, "uint16");
}

export function reqUint32(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, 0 as int64, 4294967295 as int64, "uint32");
}

export function reqUint64(this v: JsonValue, pfx: string, field: string, errs: string[]): int64 {
	return reqIntIn(v, pfx, field, errs, 0 as int64, 9223372036854775807 as int64, "uint64");
}

export function reqArray(this v: JsonValue, pfx: string, field: string, errs: string[]): JsonValue {
	if (v != null && v.kind == JsonKind.Array) return v;
	pushKindErr(errs, pfx, field, "array", v);
	return jsonNull();
}

export function reqTuple(this v: JsonValue, path: string, minSize: int32, size: int32, errs: string[]): JsonValue {
	const label = path == "" ? "value" : "field '" + path + "'";
	if (v != null && v.kind == JsonKind.Array) {
		if (v.items.length >= minSize && v.items.length <= size) return v;
		const expected = minSize == size ? size.toString() : "between " + minSize.toString() + " and " + size.toString();
		errs.push(label + ": expected " + expected + " elements, got " + v.items.length.toString());
		return jsonNull();
	}
	pushKindErr(errs, path, "", "array", v);
	return jsonNull();
}

export function tupleAt(this v: JsonValue, idx: int32, path: string, minSize: int32, size: int32, errs: string[]): JsonValue {
	if (idx == 0) return v.reqTuple(path, minSize, size, errs).at(idx);
	if (v != null && v.kind == JsonKind.Array && v.items.length >= minSize && v.items.length <= size) return v.at(idx);
	return jsonNull();
}

export function reqObject(this v: JsonValue, pfx: string, field: string, errs: string[]): JsonValue {
	if (v != null && v.kind == JsonKind.Object) return v;
	pushKindErr(errs, pfx, field, "object", v);
	return jsonNull();
}

// DU discriminator gate. Runs BEFORE the variant match: an unrecognised
// disc records an error and is coerced to the first declared variant, so
// the match itself only ever sees a known value and needs no wildcard arm.
// (A wildcard arm would have to build an object whose disc field is a
// runtime string rather than the variant's literal type — that is a third,
// unrelated anonymous type, and the union assignment stops type-checking.)
// Unknown-disc input is rejected by the facade via errs; decoding it as
// variant 0 only keeps the expression total.
// Joins decode problems into one message, dropping repeats.
//
// A nested object's handle expression is inlined once PER INNER FIELD (the
// macro emits an expression, and an expression cannot bind a local), so a
// missing intermediate object reports itself once per field below it. The
// message carries the full field path, so identical text always means the
// same problem — dropping repeats loses nothing and keeps the output
// deterministic. Removing the repeats at the source needs statement-level
// binding in the expansion, which the macro surface cannot express today.
export function joinDecodeErrors(errs: string[]): string {
	const seen: string[] = [];
	for (const e of errs) {
		let dup = false;
		for (const s of seen) {
			if (s == e) { dup = true; }
		}
		if (!dup) seen.push(e);
	}
	return seen.join("; ");
}

export function _jsonCheckDiscStr(v: string, allowed: string[], errs: string[], pfx: string, field: string): string {
	for (const a of allowed) {
		if (a == v) return v;
	}
	errs.push("field '" + pfx + field + "': unknown discriminator value '" + v + "'");
	return allowed[0];
}

export function _jsonEnumOrdE(v: JsonValue, ords: int32[], names: string[], enumName: string, errs: string[], pfx: string, field: string): int32 {
	if (v == null || v.kind != JsonKind.String) {
		pushKindErr(errs, pfx, field, enumName + " member name", v);
		return ords[0];
	}
	for (let i = 0; i < names.length; i++) {
		if (names[i] == v.strVal) return ords[i];
	}
	const path = pfx + field;
	errs.push((path == "" ? "top level: '" : "field '" + path + "': '") + v.strVal + "' is not a member of " + enumName);
	return ords[0];
}

export function _jsonSizedItemE(v: JsonValue, n: int32, i: int32, errs: string[], pfx: string, field: string): JsonValue {
	if (v == null || v.kind != JsonKind.Array) {
		if (i == 0) pushKindErr(errs, pfx, field, "array", v);
		return jsonNull();
	}
	if (v.items.length == n) return v.items[i];
	if (i == 0) pushExpected(errs, pfx + field, n.toString() + " elements", v.items.length.toString());
	return jsonNull();
}

export function _jsonSizedEmptyE(v: JsonValue, errs: string[], arrPath: string): boolean {
	if (v == null || v.kind != JsonKind.Array) pushKindErr(errs, arrPath, "", "array", v);
	else if (v.items.length != 0) pushExpected(errs, arrPath, "0 elements", v.items.length.toString());
	return true;
}

export function _jsonSizedErrs(v: JsonValue, n: int32, errs: string[]): string[] {
	return v != null && v.kind == JsonKind.Array && v.items.length == n ? errs : [];
}

export function _jsonSizedItem(v: JsonValue, n: int32, i: int32): JsonValue {
	return v != null && v.kind == JsonKind.Array && v.items.length == n ? v.items[i] : jsonNull();
}

export function _jsonEnumOrd(v: JsonValue, ords: int32[], names: string[]): int32 {
	if (v != null && v.kind == JsonKind.String) {
		for (let i = 0; i < names.length; i++) {
			if (names[i] == v.strVal) return ords[i];
		}
	}
	return ords[0];
}

test "_jsonEnumOrdE — a member name reads as that member's value" {
	const errs: string[] = [];
	assert _jsonEnumOrdE(jsonString("Blue"), [0, 5, 2], ["Red", "Blue", "Green"], "Color", errs, "", "c") == 5 && errs.length == 0;
}

test "_jsonEnumOrdE — a number where an enum is expected is an error naming the field" {
	const errs: string[] = [];
	_jsonEnumOrdE(jsonInt(1), [0, 1], ["Red", "Blue"], "Color", errs, "p.", "c");
	assert errs.length == 1 && errs[0] == "field 'p.c': expected Color member name, got int";
}

test "_jsonEnumOrdE — a name the enum does not declare is an error naming the field" {
	const errs: string[] = [];
	_jsonEnumOrdE(jsonString("red"), [0, 1], ["Red", "Blue"], "Color", errs, "", "c");
	assert errs.length == 1 && errs[0] == "field 'c': 'red' is not a member of Color";
}

// The distinct type binds from the slot the result lands in: `D | null` for a nullable
// field, whose slot would otherwise bind `D` to the nullable itself.
export function _jsonDistinct<D, B>(base: B): D {
	return base as D;
}

export function _jsonDistinctNull<D, B>(base: B): D | null {
	return base as D;
}

export function _jsonIsNull(v: JsonValue): boolean {
	return v == null || v.kind == JsonKind.Null;
}

test "_jsonIsNull — null sentinel and absent field are null, values are not" {
	const obj = jsonObject(["a"], [jsonString("x")]);
	assert _jsonIsNull(obj.getDynamicField("missing"));
	assert _jsonIsNull(jsonNull());
	assert !_jsonIsNull(obj.getDynamicField("a"));
}

export function _jsonLiteralMatches(input: JsonValue, member: JsonValue): boolean {
	if (input == null || member == null) return false;
	if (member.kind == JsonKind.String) {
		return input.kind == JsonKind.String && input.strVal == member.strVal;
	}
	if (member.kind == JsonKind.Bool) {
		return input.kind == JsonKind.Bool && input.boolVal == member.boolVal;
	}
	if (member.kind == JsonKind.Int) {
		return input.kind == JsonKind.Int && input.intVal == member.intVal;
	}
	if (member.kind != JsonKind.Number) return false;
	if (input.kind == JsonKind.Int) return (input.intVal as number) == member.numVal;
	return input.kind == JsonKind.Number && input.numVal == member.numVal;
}

test "_jsonLiteralMatches — a literal matches only its own carrier and value" {
	assert _jsonLiteralMatches(jsonString("alt"), jsonString("alt"));
	assert !_jsonLiteralMatches(jsonString("Alt"), jsonString("alt"));
	assert !_jsonLiteralMatches(jsonInt(1), jsonString("1"));
	assert _jsonLiteralMatches(jsonBool(true), jsonBool(true));
	assert !_jsonLiteralMatches(jsonNull(), jsonBool(false));
	assert _jsonLiteralMatches(jsonInt(2), jsonInt(2));
	assert !_jsonLiteralMatches(jsonNumber(2.0), jsonInt(2));
}

test "_jsonLiteralMatches — a fractional literal accepts either number carrier" {
	assert _jsonLiteralMatches(jsonNumber(1.5), jsonNumber(1.5));
	assert _jsonLiteralMatches(jsonInt(2), jsonNumber(2.0));
	assert !_jsonLiteralMatches(jsonNumber(2.5), jsonNumber(1.5));
}

// ===== Dynamic Field Access (protocol — `getDynamicField`) =====

export function getDynamicField(this v: JsonValue, key: string): JsonValue {
	if (v != null && v.kind == JsonKind.Object) {
		let i = 0;
		while (i < v.keys.length) {
			if (v.keys[i] == key) return v.values[i];
			i = i + 1;
		}
	}
	return jsonNull();
}

// ===== Dynamic Field Write (protocol — `setDynamicField`) =====
//
// Compiler synthesizes `j.foo = v` → `j.setDynamicField("foo", v)`.
// Replace-or-append into the parallel keys[]/values[] arrays. Non-Object kinds
// are no-op rather than throwing — common for view types like JsonValue where
// the caller often does not control kind statically. To grow an empty/null
// value into an object, use builder helpers first.
export function setDynamicField(this v: JsonValue, key: string, value: JsonValue): void {
	if (v == null || v.kind != JsonKind.Object) return;
	let i = 0;
	while (i < v.keys.length) {
		if (v.keys[i] == key) {
			v.values[i] = value;
			return;
		}
		i = i + 1;
	}
	v.keys.push(key);
	v.values.push(value);
}

// ===== Array-extraction helpers =====
//
// Used by typed decode macro (jsonValueToStruct) for array fields. Per-
// element-type variants — symmetric with builder's jsonArrayOfX. Reads
// JsonValue.items (only when kind === Array; otherwise returns empty array).

export function jsonToStringArray(this v: JsonValue): string[] {
	const out: string[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asString(item));
	return out;
}

export function jsonToBooleanArray(this v: JsonValue): boolean[] {
	const out: boolean[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asBoolean(item));
	return out;
}

export function jsonToNumberArray(this v: JsonValue): number[] {
	const out: number[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asNumber(item));
	return out;
}

export function jsonToInt8Array(this v: JsonValue): int8[] {
	const out: int8[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item) as int8);
	return out;
}

export function jsonToInt16Array(this v: JsonValue): int16[] {
	const out: int16[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item) as int16);
	return out;
}

export function jsonToInt32Array(this v: JsonValue): int32[] {
	const out: int32[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item) as int32);
	return out;
}

export function jsonToInt64Array(this v: JsonValue): int64[] {
	const out: int64[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item));
	return out;
}

export function jsonToUint8Array(this v: JsonValue): uint8[] {
	const out: uint8[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item) as uint8);
	return out;
}

export function jsonToUint16Array(this v: JsonValue): uint16[] {
	const out: uint16[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item) as uint16);
	return out;
}

export function jsonToUint32Array(this v: JsonValue): uint32[] {
	const out: uint32[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asInt64(item) as uint32);
	return out;
}

export function jsonToFloat32Array(this v: JsonValue): float32[] {
	const out: float32[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (const item of v.items) out.push(asNumber(item) as float32);
	return out;
}

// ===== Tests =====

test "reqString: ok path adds no error" {
	const errs: string[] = [];
	const v: JsonValue = { kind: JsonKind.String, strVal: "hi" };
	assert reqString(v, "", "name", errs) == "hi";
	assert errs.length == 0;
}

test "reqString: wrong kind pushes named error" {
	const errs: string[] = [];
	const v: JsonValue = { kind: JsonKind.Int, intVal: 7 as int64 };
	assert reqString(v, "", "name", errs) == "";
	assert errs.length == 1;
	assert errs[0] == "field 'name': expected string, got int";
}

test "reqString: prefix lands in the message" {
	const errs: string[] = [];
	const v: JsonValue = { kind: JsonKind.Null };
	reqString(v, "addr.", "city", errs);
	assert errs[0] == "field 'addr.city': expected string, got null";
}

test "reqNumber: accepts both carriers" {
	const errs: string[] = [];
	const i: JsonValue = { kind: JsonKind.Int, intVal: 30 as int64 };
	const f: JsonValue = { kind: JsonKind.Number, numVal: 0.5 };
	assert reqNumber(i, "", "a", errs) == 30;
	assert reqNumber(f, "", "b", errs) == 0.5;
	assert errs.length == 0;
}

test "reqInt64: rejects float carrier" {
	const errs: string[] = [];
	const f: JsonValue = { kind: JsonKind.Number, numVal: 1.5 };
	reqInt64(f, "", "age", errs);
	assert errs.length == 1;
	assert errs[0] == "field 'age': expected int, got number";
}

test "reqArray/reqObject: mismatch pushes, sentinel returned" {
	const errs: string[] = [];
	const n: JsonValue = { kind: JsonKind.Int, intVal: 3 as int64 };
	const a = reqArray(n, "", "tags", errs);
	const o = reqObject(n, "", "addr", errs);
	assert a.kind == JsonKind.Null;
	assert o.kind == JsonKind.Null;
	assert errs.length == 2;
	assert errs[0] == "field 'tags': expected array, got int";
	assert errs[1] == "field 'addr': expected object, got int";
}

test "req*: an empty path names the top level instead of a field" {
	const errs: string[] = [];
	const o: JsonValue = { kind: JsonKind.Object };
	const wide: JsonValue = { kind: JsonKind.Int, intVal: 300 as int64 };
	reqArray(o, "", "", errs);
	reqInt8(wide, "", "", errs);
	_jsonEnumOrdE(jsonString("red"), [0, 1], ["Red", "Blue"], "Color", errs, "", "");
	assert errs.length == 3;
	assert errs[0] == "expected array at top level, got object";
	assert errs[1] == "expected int8 at top level, got 300";
	assert errs[2] == "top level: 'red' is not a member of Color";
}

// ===== Strict array-extraction helpers =====
//
// Mirrors of the jsonToXArray family that report a per-element failure instead
// of coercing it to a default. `arrPath` is the path of the ARRAY field, so an
// element reads `field 'xs[1]': expected string, got int` — the same shape a
// struct element produces.

function jsonElemPath(arrPath: string, i: int32): string {
	return arrPath + "[" + i.toString() + "]";
}

function reqStringAt(v: JsonValue, arrPath: string, i: int32, errs: string[]): string {
	if (v != null && v.kind == JsonKind.String) return v.strVal;
	return reqString(v, jsonElemPath(arrPath, i), "", errs);
}

function reqBooleanAt(v: JsonValue, arrPath: string, i: int32, errs: string[]): boolean {
	if (v != null && v.kind == JsonKind.Bool) return v.boolVal;
	return reqBoolean(v, jsonElemPath(arrPath, i), "", errs);
}

function reqNumberAt(v: JsonValue, arrPath: string, i: int32, errs: string[]): number {
	if (v != null && v.kind == JsonKind.Number) return v.numVal;
	if (v != null && v.kind == JsonKind.Int) return v.intVal as number;
	return reqNumber(v, jsonElemPath(arrPath, i), "", errs);
}

function reqInt64At(v: JsonValue, arrPath: string, i: int32, errs: string[]): int64 {
	if (v != null && v.kind == JsonKind.Int) return v.intVal;
	return reqInt64(v, jsonElemPath(arrPath, i), "", errs);
}

export function jsonToStringArrayE(this v: JsonValue, errs: string[], arrPath: string): string[] {
	const out: string[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqStringAt(v.items[i], arrPath, i, errs));
	}
	return out;
}

export function jsonToBooleanArrayE(this v: JsonValue, errs: string[], arrPath: string): boolean[] {
	const out: boolean[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqBooleanAt(v.items[i], arrPath, i, errs));
	}
	return out;
}

export function jsonToNumberArrayE(this v: JsonValue, errs: string[], arrPath: string): number[] {
	const out: number[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqNumberAt(v.items[i], arrPath, i, errs));
	}
	return out;
}

export function jsonToFloat32ArrayE(this v: JsonValue, errs: string[], arrPath: string): float32[] {
	const out: float32[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqNumberAt(v.items[i], arrPath, i, errs) as float32);
	}
	return out;
}

export function jsonToInt8ArrayE(this v: JsonValue, errs: string[], arrPath: string): int8[] {
	const out: int8[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqIntAt(v.items[i], arrPath, i, errs, -128 as int64, 127 as int64, "int8") as int8);
	}
	return out;
}

export function jsonToInt16ArrayE(this v: JsonValue, errs: string[], arrPath: string): int16[] {
	const out: int16[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqIntAt(v.items[i], arrPath, i, errs, -32768 as int64, 32767 as int64, "int16") as int16);
	}
	return out;
}

export function jsonToInt32ArrayE(this v: JsonValue, errs: string[], arrPath: string): int32[] {
	const out: int32[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqIntAt(v.items[i], arrPath, i, errs, -2147483648 as int64, 2147483647 as int64, "int32") as int32);
	}
	return out;
}

export function jsonToInt64ArrayE(this v: JsonValue, errs: string[], arrPath: string): int64[] {
	const out: int64[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqInt64At(v.items[i], arrPath, i, errs));
	}
	return out;
}

export function jsonToUint8ArrayE(this v: JsonValue, errs: string[], arrPath: string): uint8[] {
	const out: uint8[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqIntAt(v.items[i], arrPath, i, errs, 0 as int64, 255 as int64, "uint8") as uint8);
	}
	return out;
}

export function jsonToUint16ArrayE(this v: JsonValue, errs: string[], arrPath: string): uint16[] {
	const out: uint16[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqIntAt(v.items[i], arrPath, i, errs, 0 as int64, 65535 as int64, "uint16") as uint16);
	}
	return out;
}

export function jsonToUint32ArrayE(this v: JsonValue, errs: string[], arrPath: string): uint32[] {
	const out: uint32[] = [];
	if (v == null || v.kind != JsonKind.Array) return out;
	for (let i = 0; i < v.items.length; i = i + 1) {
		out.push(reqIntAt(v.items[i], arrPath, i, errs, 0 as int64, 4294967295 as int64, "uint32") as uint32);
	}
	return out;
}
