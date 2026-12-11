// JSON encode — macro version of JSON.stringify
//
// Two-macro design:
//   jsonValueOf(t)  — returns a JsonValue for any T (atomic or struct)
//   jsonStringify(t) — wraps stringify(jsonValueOf(t), false)
//
// Nested struct support: jsonValueOf recurses by emitting `jsonValueOf(t.field)`
// for non-atomic field types — the outer macro's return AST contains an inner
// macro call which walkExpand re-expands at the appropriate recursion depth.
//
import { Node, NodeKind, IdentifierData, TypeGenericData, TypeUnionData, declaredCallType, getType, TypeKind, typeKind } from "std/meta";
import {
	detectUnionDisc,
	namesStruct,
	parseDiscKey,
	unwrapType,
	implementationOf,
	bitSetMember,
	distinctBase,
	literalCarrier,
	literalMembers,
} from "../discDetect";

function namesJsonValue(type: Node | null): boolean {
	if (type == null) return false;
	let shape: Node = type;
	if (shape.kind == NodeKind.TypeGeneric) {
		const g = shape as TypeGenericData;
		if (g.typExprBase.kind != NodeKind.Identifier || (g.typExprBase as IdentifierData).name != "Ref" || g.typExprArgs.length != 1) return false;
		shape = g.typExprArgs[0];
	}
	if (shape.kind != NodeKind.TypeUnion) return false;
	const members = (shape as TypeUnionData).typExprMembers;
	if (members.length == 0) return false;
	for (const m of members) {
		if (m.kind != NodeKind.Identifier || !(m as IdentifierData).name.startsWith("JsonValueData.")) return false;
	}
	return true;
}

function isOptionalField(name: string, optionalFields: string[]): boolean {
	for (const f of optionalFields) {
		if (f == name) return true;
	}
	return false;
}

// A declared `toJSON` is called once and its result serialized without a second
// hook lookup on the result itself, as SerializeJSONProperty does: the expansion
// re-emits `jsonValueOf` on `_jsonHooked(x.toJSON())`, a prelude identity the next
// expansion strips, as the other helpers it emits are prelude functions.
export macro jsonValueOf(arg: Node): Node {
	const wrapped = arg.kind == NodeKind.CallExpr && arg.callee.kind == NodeKind.Identifier
		&& arg.callee.name == "_jsonHooked";
	const t: Node = wrapped ? arg.arguments[0] : arg;
	const hooked = wrapped ? null : declaredCallType(t, "toJSON");
	if (hooked != null) {
		return {
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonValueOf" },
			arguments: [{
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonHooked" },
				arguments: [{
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.MemberExpr, line: t.line, column: t.column, object: t, property: "toJSON", isOptional: false },
					arguments: [], isDirectCall: true, resolvedOverloadIdx: -1,
					nodeType: hooked,
				}],
			}],
		};
	}
	if (namesJsonValue(getType(t))) {
		return {
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonCopy" },
			arguments: [t],
		};
	}
	const declared = getType(t);
	if (declared != null) {
		let mapType: Node = declared;
		if (mapType.kind == NodeKind.TypeGeneric && mapType.typExprBase.kind == NodeKind.Identifier && mapType.typExprBase.name == "Ref" && mapType.typExprArgs.length == 1) mapType = mapType.typExprArgs[0];
		if (mapType.kind == NodeKind.TypeGeneric && mapType.typExprBase.kind == NodeKind.Identifier && mapType.typExprArgs.length == 2
				&& (mapType.typExprBase.name == "Map" || mapType.typExprBase.name == "HashMap")) {
			const keyType: Node = implementationOf(mapType.typExprArgs[0]);
			if (mapType.typExprBase.name == "HashMap" || keyType.kind != NodeKind.Identifier || keyType.name != "string") {
				error("jsonValueOf: only a Map<string, V> or Record<string, V> serializes to a JSON object", t);
			}
			return {
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonObjectOfValues" },
				arguments: [t],
			};
		}
	}
	let tt = implementationOf(t);

	// Tuple — a JSON array of its elements, each re-expanded by type like a struct field.
	if (tt.kind == NodeKind.TypeGeneric && typeKind(tt) == TypeKind.Tuple) {
		const elementTypes: Node[] = tt.typExprArgs;
		const items: Node[] = [];
		for (let i = 0; i < elementTypes.length; i = i + 1) {
			items.push({
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonValueOf" },
				arguments: [{
					kind: NodeKind.ArrayAccess,
					line: t.line,
					column: t.column,
					array: t,
					index: { kind: NodeKind.NumberLiteral, line: t.line, column: t.column, value: i as int64, isFloat: false, intVal: i as int64, outOfRangeText: "", isBitPattern: false },
					nodeType: elementTypes[i],
				}],
			});
		}
		let slots: Node = { kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: items };
		if (elementTypes.length > 0 && elementTypes[elementTypes.length - 1].kind == NodeKind.TypeUnion) {
			slots = {
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: { kind: NodeKind.MemberExpr, line: t.line, column: t.column, object: slots, property: "slice", isOptional: false },
				arguments: [
					{ kind: NodeKind.NumberLiteral, line: t.line, column: t.column, value: 0, isFloat: false, intVal: 0, outOfRangeText: "", isBitPattern: false },
					{ kind: NodeKind.MemberExpr, line: t.line, column: t.column, object: t, property: "length", isOptional: false },
				],
			};
		}
		return {
			kind: NodeKind.CallExpr,
			line: t.line,
			column: t.column,
			callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonArray" },
			arguments: [slots],
		};
	}
	const setMember = bitSetMember(tt);
	if (setMember != null) {
		const ords: Node[] = [];
		const names: Node[] = [];
		for (let mi = 0; mi < setMember.enumMembers.length; mi = mi + 1) {
			ords.push({ kind: NodeKind.NumberLiteral, line: t.line, column: t.column, value: mi as int64, isFloat: false, intVal: mi as int64, outOfRangeText: "", isBitPattern: false });
			names.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: setMember.enumMembers[mi] });
		}
		return {
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonArrayOfEnums" },
			arguments: [
				{
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.MemberExpr, line: t.line, column: t.column, object: t, property: "toItems", isOptional: false },
					arguments: [],
				},
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: ords },
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: names },
			],
		};
	}
	const isDistinct = distinctBase(tt) != null;
	while (tt.kind == NodeKind.TypeGeneric) tt = unwrapType(tt);

	// Array field — emit a call to a per-element-type runtime helper.
	// V2: atomic-builtin, enum/alias, struct/interface elements.
	// Builtin elements → per-type fast helpers (jsonArrayOfX).
	// Struct/interface, union or array element → `_jsonArrayOfValues<T>`, which re-expands jsonValueOf per element.
	// IIFE-closure / function element types remain rejected.
	if (tt.kind == NodeKind.TypeArray) {
		const elemType: Node = implementationOf(tt.typExprElement);
		// Identifier element name — empty if elem is TypeObject (struct).
		let en: string = "";
		let elemByValueOf: boolean = false;
		if (elemType.kind == NodeKind.EnumDecl) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < elemType.enumMembers.length; mi = mi + 1) {
				const ov: number = elemType.enumValues.length == elemType.enumMembers.length ? elemType.enumValues[mi] : mi;
				ords.push({ kind: NodeKind.NumberLiteral, line: t.line, column: t.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: elemType.enumMembers[mi] });
			}
			return {
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonArrayOfEnums" },
				arguments: [t,
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: names }],
			};
		}
		if (elemType.kind == NodeKind.MemberExpr) {
			error("jsonValueOf: an array of the enum-literal type " + elemType.object.name + "." + elemType.property + " is unsupported; type the array by its enum", t);
		}
		if (elemType.kind == NodeKind.Identifier) {
			en = elemType.name;
			elemByValueOf = namesStruct(elemType);
		} else if (elemType.kind == NodeKind.TypeUnion || elemType.kind == NodeKind.TypeArray) {
			elemByValueOf = true;
		} else if (elemType.kind == NodeKind.TypeObject) {
			elemByValueOf = true;
			en = elemType.typExprTypeName;
			if (en == "") {
				error("jsonValueOf: anonymous struct element arrays unsupported (must name struct via interface/class)", t);
			}
		} else if (bitSetMember(elemType) != null) {
			elemByValueOf = true;
		} else if (elemType.kind == NodeKind.TypeGeneric) {
			// Ref<Struct> wrapper around struct element
			let peeled: Node = unwrapType(elemType);
			if (peeled.kind == NodeKind.TypeGeneric) peeled = unwrapType(peeled);
			if (namesStruct(peeled)) {
				elemByValueOf = true;
				en = peeled.name;
			} else if (peeled.kind == NodeKind.TypeObject) {
				elemByValueOf = true;
				en = peeled.typExprTypeName;
				if (en == "") {
					error("jsonValueOf: anonymous struct element arrays unsupported", t);
				}
			} else if (elemType.typExprBase.kind == NodeKind.Identifier && elemType.typExprBase.name == "Distinct") {
				elemByValueOf = true;
			} else {
				error("jsonValueOf: unsupported array element kind (TypeGeneric inner kind=" + peeled.kind + ")", t);
			}
		} else {
			error("jsonValueOf: unsupported array element kind=" + elemType.kind + " (only Identifier or TypeObject supported)", t);
		}
		const isBuiltin: boolean = en == "string" || en == "boolean"
			|| en == "number" || en == "float32" || en == "float64"
			|| en == "int8" || en == "int16" || en == "int32" || en == "int64"
			|| en == "uint8" || en == "uint16" || en == "uint32";
		if (en == "bigint") {
			error("jsonValueOf: bigint arrays are not JSON-serializable — convert elements with .toString() first", t);
		}

		// Struct/interface element → generic struct helper (recursive macro re-expansion at mono-time).
		if (elemByValueOf) {
			return {
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: {
					kind: NodeKind.Identifier,
					line: t.line,
					column: t.column,
					name: "_jsonArrayOfValues",
				},
				arguments: [t],
			};
		}
		if (!isBuiltin) {
			return {
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: {
					kind: NodeKind.Identifier,
					line: t.line,
					column: t.column,
					name: "_jsonArrayOfInts",
				},
				arguments: [t],
			};
		}
		// Builtin atomic element → per-element-type fast helper.
		// IF-ELSE not match: macro VM string-match dispatch always picks `_`.
		let helperName: string = "jsonArrayOfInt64";
		if (en == "string") helperName = "jsonArrayOfStrings";
		else if (en == "boolean") helperName = "jsonArrayOfBooleans";
		else if (en == "number") helperName = "jsonArrayOfNumbers";
		else if (en == "float64") helperName = "jsonArrayOfNumbers";
		else if (en == "float32") helperName = "jsonArrayOfFloat32";
		else if (en == "int8") helperName = "jsonArrayOfInt8";
		else if (en == "int16") helperName = "jsonArrayOfInt16";
		else if (en == "int32") helperName = "jsonArrayOfInt32";
		else if (en == "int64") helperName = "jsonArrayOfInt64";
		else if (en == "uint8") helperName = "jsonArrayOfUint8";
		else if (en == "uint16") helperName = "jsonArrayOfUint16";
		else if (en == "uint32") helperName = "jsonArrayOfUint32";
		return {
			kind: NodeKind.CallExpr,
			line: t.line,
			column: t.column,
			callee: {
				kind: NodeKind.Identifier,
				line: t.line,
				column: t.column,
				name: helperName,
			},
			arguments: [t],
		};
	}

	const literals = literalMembers(tt);
	if (literals.length > 0) {
		const carrier = literalCarrier(literals[0]);
		const builderName: string = match (carrier) {
			"string" => "jsonString",
			"boolean" => "jsonBool",
			"float" => "jsonNumber",
			_ => "jsonInt",
		};
		const literalArg: Node = carrier == "int"
			? { kind: NodeKind.TypeAssertion, line: t.line, column: t.column, asExpr: t, asType: "int64" }
			: t;
		return {
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: builderName },
			arguments: [literalArg],
		};
	}

	// V3 — Tagged-union (discriminated union) field. Emit runtime match on
	// the disc field that dispatches to per-variant jsonObject construction.
	// Step 2: bridge-populated path only (match-type DUs + Result/Option peeled).
	// TS-style auto-detect deferred to step 4.
	//
	// Per-variant code structure:
	//   <pattern> => jsonObject(["disc", payload-keys...], [discValueLit, jsonValueOf(t.field)...])
	//
	// Pattern type by discKind:
	//   "boolean" → BooleanLiteral pattern, jsonBool disc value
	//   "enum"    → MemberExpr(EnumName, MemberName) pattern, jsonString member name
	//   default   → StringLiteral pattern, jsonString variantKey value
	if (tt.kind == NodeKind.TypeUnion) {
		for (const m of tt.typExprMembers) {
			if (m.kind == NodeKind.Identifier && m.name == "null") {
				return {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonNullable" },
					arguments: [t],
				};
			}
		}
		// V3 — Tagged union (DU) encoding. Auto-detect disc info via shared
		// helper (combines bridge-populated fields + TS-style fallback).
		// info.variants pairs each disc key with its peeled variant struct
		// — no parallel-list indexing fragility.
		const info = detectUnionDisc(tt);
		const discField: string = info.discField;
		const discKind: string = info.discKind;
		const variants = info.variants;

		if (discField == "" || variants.length == 0) {
			error("jsonValueOf: cannot determine discriminator for union type — variants must share a literal-typed disc field", t);
		}

		const matchCases: Node[] = [];
		for (const variant of variants) {
			const variantKey: string = variant.key;
			const v: Node = variant.member;
			if (v.kind != NodeKind.TypeObject) {
				error("jsonValueOf: union variants must be struct types (got kind=" + v.kind + ")", t);
			}

			// Build pattern + disc value Node based on discKind.
			// parseDiscKey splits "K.A" enum keys into enumName + memberName.
			const dp = parseDiscKey(discKind, variantKey);
			let pattern: Node;
			let discValueNode: Node;
			if (discKind == "boolean") {
				pattern = { kind: NodeKind.BooleanLiteral, line: t.line, column: t.column, boolValue: dp.boolValue };
				discValueNode = {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonBool" },
					arguments: [{ kind: NodeKind.BooleanLiteral, line: t.line, column: t.column, boolValue: dp.boolValue }],
				};
			} else if (discKind == "enum") {
				pattern = {
					kind: NodeKind.MemberExpr, line: t.line, column: t.column,
					object: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: dp.enumName },
					property: dp.memberName,
					isOptional: false,
				};
				discValueNode = {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonString" },
					arguments: [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: dp.memberName }],
				};
			} else {
				// String disc (TS-style) — pattern + value both StringLiteral.
				pattern = { kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: variantKey };
				discValueNode = {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonString" },
					arguments: [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: variantKey }],
				};
			}

			// Build key/value arrays for jsonObject — disc first, then payload.
			const vKeyNodes: Node[] = [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: discField }];
			const vValueNodes: Node[] = [discValueNode];
			const vOptional: string[] = v.typExprOptionalFields;
			const vOptionalFlags: Node[] = [{ kind: NodeKind.BooleanLiteral, line: t.line, column: t.column, boolValue: false }];
			let fi = 0;
			while (fi < v.typExprFieldNames.length) {
				const fname: string = v.typExprFieldNames[fi];
				const ft: Node = v.typExprFieldTypes[fi];
				if (fname != discField) {
					vKeyNodes.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: fname });
					vOptionalFlags.push({ kind: NodeKind.BooleanLiteral, line: t.line, column: t.column, boolValue: isOptionalField(fname, vOptional) });
					const memberExpr: Node = {
						kind: NodeKind.MemberExpr, line: t.line, column: t.column,
						object: t, property: fname, nodeType: ft, isOptional: false,
					};
					vValueNodes.push({
						kind: NodeKind.CallExpr, line: t.line, column: t.column,
						callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonValueOf" },
						arguments: [memberExpr],
					});
				}
				fi = fi + 1;
			}

			// Build match case in 1 expression — avoid `let pattern` capture-by-ref bug
			// (MS macro VM appears to share let-var refs across loop iterations,
			// causing all matchCases to see the LAST iteration's pattern).
			matchCases.push({
				kind: NodeKind.MatchCase, line: t.line, column: t.column,
				casePatterns: [pattern],
				caseGuard: null as unknown as Node,
				caseBody: {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: vOptional.length > 0 ? "_jsonObjectOmitAbsent" : "jsonObject" },
					arguments: vOptional.length > 0
						? [
							{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: vKeyNodes },
							{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: vValueNodes },
							{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: vOptionalFlags },
						]
						: [
							{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: vKeyNodes },
							{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: vValueNodes },
						],
				},
			});
		}

		return {
			kind: NodeKind.MatchExpr, line: t.line, column: t.column,
			matchDisc: {
				kind: NodeKind.MemberExpr, line: t.line, column: t.column,
				object: t, property: discField, isOptional: false,
			},
			matchCases,
		};
	}

	// Non-struct (atomic) types — emit a direct builder call on `t`.
	if (tt.kind != NodeKind.TypeObject) {
		if (tt.kind == NodeKind.MemberExpr) {
			return {
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonString" },
				arguments: [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: tt.property }],
			};
		}
		if (tt.kind == NodeKind.EnumDecl) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < tt.enumMembers.length; mi = mi + 1) {
				const ov: number = tt.enumValues.length == tt.enumMembers.length ? tt.enumValues[mi] : mi;
				ords.push({ kind: NodeKind.NumberLiteral, line: t.line, column: t.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: tt.enumMembers[mi] });
			}
			return {
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "_jsonEnumName" },
				arguments: [
					{ kind: NodeKind.TypeAssertion, line: t.line, column: t.column, asExpr: t, asType: "int32" },
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: names },
				],
			};
		}
		// V1 supports atomic types and arrays-of-atomic. Unions / Functions
		// land as TypeUnion / TypeFunction kinds (not Identifier) → reject.
		if (tt.kind != NodeKind.Identifier) {
			error("jsonValueOf: unsupported field type (kind=" + tt.kind + ")", t);
		}
		const tn: string = tt.name;
		if (tn == "null") {
			return {
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "jsonNull" },
				arguments: [],
			};
		}
		// bigint has no JSON representation — silently wrapping through the
		// jsonInt int64 carrier corrupts values >= 2^63. JSON.stringify(1n)
		// throws in Node; the macro knows the static type, so refuse here at
		// compile time. Escape hatch: .toString().
		if (tn == "bigint") {
			error("jsonValueOf: bigint is not JSON-serializable — convert with .toString() first (JSON.stringify throws on BigInt in Node too)", t);
		}
		const builderName: string = match (tn) {
			"string" => "jsonString",
			"boolean" => "jsonBool",
			"number" | "float32" | "float64" => "jsonNumber",
			_ => "jsonInt",
		};
		const argNode: Node = builderName == "jsonInt" || isDistinct
			? {
				kind: NodeKind.TypeAssertion,
				line: t.line,
				column: t.column,
				asExpr: t,
				asType: builderName == "jsonInt" ? "int64" : tn,
			}
			: t;
		return {
			kind: NodeKind.CallExpr,
			line: t.line,
			column: t.column,
			callee: {
				kind: NodeKind.Identifier,
				line: t.line,
				column: t.column,
				name: builderName,
			},
			arguments: [argNode],
		};
	}

	// Struct type — iterate fields, recurse via jsonValueOf(t.field).
	const fields: string[] = tt.typExprFieldNames;
	const fieldTypes: Node[] = tt.typExprFieldTypes;
	const valueNodes: Node[] = [];
	const keyNodes: Node[] = [];
	const optionalFields: string[] = tt.typExprOptionalFields;
	const optionalFlags: Node[] = [];
	let fi = 0;
	while (fi < fields.length) {
		const f: string = fields[fi];
		const ft: Node = fieldTypes[fi];
		// Emit MemberExpr with nodeType set to the field's type-AST. This
		// propagates type info through valueToNode's nodeTypeAst preservation
		// so the recursive jsonValueOf macro call can read the field's actual
		// type at expansion time. Without this, the recursive macro sees a
		// nodeType-less MemberExpr and errors "unsupported field type".
		const memberExpr: Node = {
			kind: NodeKind.MemberExpr,
			line: t.line,
			column: t.column,
			object: t,
			property: f,
			nodeType: ft,
		};
		// Recursive call — walkExpand will expand jsonValueOf(t.f) per-field
		// based on f's actual type (atomic or struct).
		const recursive: Node = {
			kind: NodeKind.CallExpr,
			line: t.line,
			column: t.column,
			callee: {
				kind: NodeKind.Identifier,
				line: t.line,
				column: t.column,
				name: "jsonValueOf",
			},
			arguments: [memberExpr],
		};
		valueNodes.push(recursive);

		const keyLit: Node = {
			kind: NodeKind.StringLiteral,
			line: t.line,
			column: t.column,
			value: f,
		};
		keyNodes.push(keyLit);
		optionalFlags.push({ kind: NodeKind.BooleanLiteral, line: t.line, column: t.column, boolValue: isOptionalField(f, optionalFields) });
		fi = fi + 1;
	}

	return {
		kind: NodeKind.CallExpr,
		line: t.line,
		column: t.column,
		callee: {
			kind: NodeKind.Identifier,
			line: t.line,
			column: t.column,
			name: optionalFields.length > 0 ? "_jsonObjectOmitAbsent" : "jsonObject",
		},
		arguments: optionalFields.length > 0
			? [
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: keyNodes },
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: valueNodes },
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: optionalFlags },
			]
			: [
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: keyNodes },
				{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: valueNodes },
			],
	};
}

export macro jsonStringify(t: Node): Node {
	if (namesJsonValue(getType(t))) {
		return {
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: { kind: NodeKind.Identifier, line: t.line, column: t.column, name: "stringify" },
			arguments: [t, { kind: NodeKind.BooleanLiteral, line: t.line, column: t.column, boolValue: false }],
		};
	}
	// stringify(jsonValueOf(t), false)
	return {
		kind: NodeKind.CallExpr,
		line: t.line,
		column: t.column,
		callee: {
			kind: NodeKind.Identifier,
			line: t.line,
			column: t.column,
			name: "stringify",
		},
		arguments: [
			{
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: {
					kind: NodeKind.Identifier,
					line: t.line,
					column: t.column,
					name: "jsonValueOf",
				},
				arguments: [t],
			},
			{
				kind: NodeKind.BooleanLiteral,
				line: t.line,
				column: t.column,
				boolValue: false,
			},
		],
	};
}
