// CBOR encode — macro version of typed encoding.
//
// Two-macro design (mirrors std/serialize/json/encode.ms):
//   cborValueOf(t)  — returns a CborValue for any T (atomic or struct)
//   cborEncode(t)   — wraps encode(cborValueOf(t)) → Buffer
//
// Nested struct support: cborValueOf recurses by emitting `cborValueOf(t.field)`
// for non-atomic field types — the outer macro's return AST contains an inner
// macro call which walkExpand re-expands at the appropriate recursion depth.
//
//
// V1 supported field types — atomic (string, boolean, number, float*, intN,
// uintN, enum, type alias) + nested named struct/interface. Arrays / unions /
// anonymous structs / function fields rejected at expansion. Recursive types
// (`class Node { next: Node }`) hit the Raiser VM instruction budget at
// expansion — V1 doesn't pre-detect cycles.
//
// IMPLEMENTATION NOTE: macros cannot call sibling helper functions defined
// in the same file (Raiser VM constraint, see project_macro_preprocess_walker
// memory). Cross-file imports DO work though — detectUnionDisc lives in
// std/serialize/discDetect.ms and is shared with JSON encode.

import { Node, NodeKind } from "std/meta";
import {
	detectUnionDisc,
	namesStruct,
	parseDiscKey,
	unwrapType,
	implementationOf,
	bitSetMember,
	literalCarrier,
	literalMembers,
} from "../discDetect";
// bindSym targets — the macros bind every emitted name in THIS module's scope,
// so the user imports nothing but the entry macro. encode lives in encoder.ms
// (not the index hub) precisely so binding it cannot cycle. See SERIALIZE.md §11.
import { cborBool, cborText, cborTextMap, cborInt, cborFloat, cborArray, _cborEnumName,
	cborArrayOfStrings, cborArrayOfBooleans, cborArrayOfNumbers, cborArrayOfFloat32,
	cborArrayOfInt8, cborArrayOfInt16, cborArrayOfInt32, cborArrayOfInt64,
	cborArrayOfUint8, cborArrayOfUint16, cborArrayOfUint32 } from "./builder";
import { encode } from "./encoder";
import { CborValue } from "./types";

export function _cborArrayOfInts<T>(arr: Readonly<Span<T>>): CborValue {
	const items: CborValue[] = [];
	let i = 0;
	while (i < arr.length) {
		items.push(cborInt(arr[i] as int64));
		i = i + 1;
	}
	return cborArray(items);
}

export function _cborArrayOfEnums<T>(arr: Readonly<Span<T>>, ords: int32[], names: string[]): CborValue {
	const items: CborValue[] = [];
	let i = 0;
	while (i < arr.length) {
		items.push(_cborEnumName(arr[i] as int32, ords, names));
		i = i + 1;
	}
	return cborArray(items);
}

export function _cborArrayOfStructs<T>(arr: Readonly<Span<T>>): CborValue {
	const items: CborValue[] = [];
	let i = 0;
	while (i < arr.length) {
		items.push(cborValueOf(arr[i]));
		i = i + 1;
	}
	return cborArray(items);
}

export macro cborValueOf(t: Node): Node {
	// Resolve underlying type-AST node (peel Ref<Struct> wrapper).
	let tt = implementationOf(t);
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
			callee: bindSym("_cborArrayOfEnums"),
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
	if (tt.kind == NodeKind.TypeGeneric) tt = unwrapType(tt);

	// Array field — emit a call to a per-element-type runtime helper.
	// V2: atomic-builtin, enum/alias, struct/interface elements.
	// Mirror of std/serialize/json/encode.ms array branch.
	// Builtin elements → per-type fast helpers (cborArrayOfX).
	// TypeObject element (struct/interface) → `_cborArrayOfStructs<T>` generic.
	if (tt.kind == NodeKind.TypeArray) {
		const elemType: Node = implementationOf(tt.typExprElement);
		let en: string = "";
		let elemIsStruct: boolean = false;
		const elemArrayOrSet: boolean = elemType.kind == NodeKind.TypeArray || bitSetMember(elemType) != null;
		if (elemType.kind == NodeKind.EnumDecl) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < elemType.enumMembers.length; mi = mi + 1) {
				const ov: number = elemType.enumValues.length == elemType.enumMembers.length ? elemType.enumValues[mi] : mi;
				ords.push({ kind: NodeKind.NumberLiteral, line: t.line, column: t.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: elemType.enumMembers[mi] });
			}
			return {
				kind: NodeKind.CallExpr, line: t.line, column: t.column,
				callee: bindSym("_cborArrayOfEnums"),
				arguments: [t,
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: names }],
			};
		}
		if (elemType.kind == NodeKind.MemberExpr) {
			error("cborValueOf: an array of the enum-literal type " + elemType.object.name + "." + elemType.property + " is unsupported; type the array by its enum", t);
		}
		if (elemArrayOrSet) {
		} else if (elemType.kind == NodeKind.Identifier) {
			en = elemType.name;
			elemIsStruct = namesStruct(elemType);
		} else if (elemType.kind == NodeKind.TypeObject) {
			elemIsStruct = true;
			en = elemType.typExprTypeName;
			if (en == "") {
				error("cborValueOf: anonymous struct element arrays unsupported (must name struct via interface/class)", t);
			}
		} else if (elemType.kind == NodeKind.TypeGeneric) {
			// Ref<Struct> wrapper around struct element.
			let peeled: Node = unwrapType(elemType);
			if (peeled.kind == NodeKind.TypeGeneric) peeled = unwrapType(peeled);
			if (namesStruct(peeled)) {
				elemIsStruct = true;
				en = peeled.name;
			} else if (peeled.kind == NodeKind.TypeObject) {
				elemIsStruct = true;
				en = peeled.typExprTypeName;
				if (en == "") {
					error("cborValueOf: anonymous struct element arrays unsupported", t);
				}
			} else {
				error("cborValueOf: unsupported array element kind (TypeGeneric inner kind=" + peeled.kind + ")", t);
			}
		} else {
			error("cborValueOf: unsupported array element kind=" + elemType.kind + " (only Identifier or TypeObject supported)", t);
		}
		const isBuiltin: boolean = en == "string" || en == "boolean"
			|| en == "number" || en == "float32" || en == "float64"
			|| en == "int8" || en == "int16" || en == "int32" || en == "int64"
			|| en == "uint8" || en == "uint16" || en == "uint32";

		// Struct/interface or array element → generic helper (recursive macro re-expansion at mono-time).
		if (elemArrayOrSet || elemIsStruct) {
			return {
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: bindSym("_cborArrayOfStructs"),
				arguments: [t],
			};
		}
		if (!isBuiltin) {
			return {
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: bindSym("_cborArrayOfInts"),
				arguments: [t],
			};
		}
		// Builtin atomic element → per-element-type fast helper.
		// IF-ELSE not match: macro VM string-match dispatch always picks `_`.
		let helper: Node = bindSym("cborArrayOfInt64");
		if (en == "string") helper = bindSym("cborArrayOfStrings");
		else if (en == "boolean") helper = bindSym("cborArrayOfBooleans");
		else if (en == "number" || en == "float64") helper = bindSym("cborArrayOfNumbers");
		else if (en == "float32") helper = bindSym("cborArrayOfFloat32");
		else if (en == "int8") helper = bindSym("cborArrayOfInt8");
		else if (en == "int16") helper = bindSym("cborArrayOfInt16");
		else if (en == "int32") helper = bindSym("cborArrayOfInt32");
		else if (en == "uint8") helper = bindSym("cborArrayOfUint8");
		else if (en == "uint16") helper = bindSym("cborArrayOfUint16");
		else if (en == "uint32") helper = bindSym("cborArrayOfUint32");
		return {
			kind: NodeKind.CallExpr,
			line: t.line,
			column: t.column,
			callee: helper,
			arguments: [t],
		};
	}

	const literals = literalMembers(tt);
	if (literals.length > 0) {
		const carrier = literalCarrier(literals[0]);
		let literalCallee: Node = bindSym("cborInt");
		if (carrier == "string") { literalCallee = bindSym("cborText"); }
		else if (carrier == "boolean") { literalCallee = bindSym("cborBool"); }
		else if (carrier == "float") { literalCallee = bindSym("cborFloat"); }
		const literalArg: Node = carrier == "int"
			? { kind: NodeKind.TypeAssertion, line: t.line, column: t.column, asExpr: t, asType: "int64" }
			: t;
		return {
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: literalCallee,
			arguments: [literalArg],
		};
	}

	// V3 — Tagged union (DU) encoding. Mirror JSON encode B-1 shape:
	// MatchExpr dispatching on disc field, per-variant cborTextMap with
	// disc literal + payload values via recursive cborValueOf(t.field).
	// Pattern type by discKind:
	//   "boolean" → BooleanLiteral pattern, cborBool disc value
	//   "enum"    → MemberExpr(EnumName, MemberName) pattern, cborText member name
	//   default   → StringLiteral pattern, cborText variantKey value
	if (tt.kind == NodeKind.TypeUnion) {
		const info = detectUnionDisc(tt);
		const discField: string = info.discField;
		const discKind: string = info.discKind;
		const variants = info.variants;

		if (discField == "" || variants.length == 0) {
			error("cborValueOf: cannot determine discriminator for union type — variants must share a literal-typed disc field", t);
		}

		const matchCases: Node[] = [];
		for (const variant of variants) {
			const variantKey: string = variant.key;
			const v: Node = variant.member;
			if (v.kind != NodeKind.TypeObject) {
				error("cborValueOf: union variants must be struct types (got kind=" + v.kind + ")", t);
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
					callee: bindSym("cborBool"),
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
					callee: bindSym("cborText"),
					arguments: [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: dp.memberName }],
				};
			} else {
				pattern = { kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: variantKey };
				discValueNode = {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: bindSym("cborText"),
					arguments: [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: variantKey }],
				};
			}

			// Build keys + values for cborTextMap — disc field first, then payload.
			const vKeyNodes: Node[] = [{ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: discField }];
			const vValueNodes: Node[] = [discValueNode];
			for (let fi = 0; fi < v.typExprFieldNames.length; fi = fi + 1) {
				const fname: string = v.typExprFieldNames[fi];
				const ft: Node = v.typExprFieldTypes[fi];
				if (fname == discField) continue;
				vKeyNodes.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: fname });
				const memberExpr: Node = {
					kind: NodeKind.MemberExpr, line: t.line, column: t.column,
					object: t, property: fname, nodeType: ft, isOptional: false,
				};
				vValueNodes.push({
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: bindSym("cborValueOf"),
					arguments: [memberExpr],
				});
			}

			matchCases.push({
				kind: NodeKind.MatchCase, line: t.line, column: t.column,
				casePatterns: [pattern],
				caseGuard: null as unknown as Node,
				caseBody: {
					kind: NodeKind.CallExpr, line: t.line, column: t.column,
					callee: bindSym("cborTextMap"),
					arguments: [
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
				callee: bindSym("cborText"),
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
				callee: bindSym("_cborEnumName"),
				arguments: [
					{ kind: NodeKind.TypeAssertion, line: t.line, column: t.column, asExpr: t, asType: "int32" },
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: t.line, column: t.column, elements: names },
				],
			};
		}
		// V1 supports atomic types and atomic-element arrays. Unions /
		// Functions land as TypeUnion / TypeFunction kinds (not Identifier).
		if (tt.kind != NodeKind.Identifier) {
			error("cborValueOf: unsupported field type — only atomic types, atomic arrays, and structs are supported in V1", t);
		}
		const tn: string = tt.name;
		const builderName: string = match (tn) {
			"string" => "cborText",
			"boolean" => "cborBool",
			"number" | "float32" | "float64" => "cborFloat",
			_ => "cborInt",
		};
		const castType: string = match (builderName) {
			"cborInt" => "int64",
			"cborFloat" when (tn == "float32") => "float64",
			_ => "",
		};
		const argNode: Node = castType == ""
			? t
			: {
				kind: NodeKind.TypeAssertion,
				line: t.line,
				column: t.column,
				asExpr: t,
				asType: castType,
			};
		// bindSym is bake-time static — select the pre-bound callee in static
		// branches rather than emitting the computed name unqualified.
		let builderCallee: Node = bindSym("cborInt");
		if (builderName == "cborText") { builderCallee = bindSym("cborText"); }
		else if (builderName == "cborBool") { builderCallee = bindSym("cborBool"); }
		else if (builderName == "cborFloat") { builderCallee = bindSym("cborFloat"); }
		return {
			kind: NodeKind.CallExpr,
			line: t.line,
			column: t.column,
			callee: builderCallee,
			arguments: [argNode],
		};
	}

	// Struct type — iterate fields, recurse via cborValueOf(t.field).
	const fields: string[] = tt.typExprFieldNames;
	const fieldTypes: Node[] = tt.typExprFieldTypes;
	const valueNodes: Node[] = [];
	const keyNodes: Node[] = [];
	for (let fi = 0; fi < fields.length; fi = fi + 1) {
		const f: string = fields[fi];
		const ft: Node = fieldTypes[fi];
		// Emit MemberExpr with nodeType set to the field's type-AST. This
		// propagates type info through valueToNode's nodeTypeAst preservation
		// so the recursive cborValueOf macro call can read the field's actual
		// type at expansion time. Without this, the recursive macro sees a
		// nodeType-less MemberExpr and errors "unsupported field type".
		const memberExpr: Node = {
			kind: NodeKind.MemberExpr, line: t.line, column: t.column,
			object: t, property: f, nodeType: ft,
		};
		// Recursive call — walkExpand expands cborValueOf(t.f) per-field
		// based on f's actual type (atomic or struct).
		valueNodes.push({
			kind: NodeKind.CallExpr, line: t.line, column: t.column,
			callee: bindSym("cborValueOf"),
			arguments: [memberExpr],
		});
		// Map keys are text (CBOR allows any-typed keys per RFC 8949 §3.1
		// but text is the standard convention for struct field encoding).
		keyNodes.push({ kind: NodeKind.StringLiteral, line: t.line, column: t.column, value: f });
	}

	return {
		kind: NodeKind.CallExpr,
		line: t.line,
		column: t.column,
		callee: bindSym("cborTextMap"),
		arguments: [
			{
				kind: NodeKind.ArrayLiteral,
				line: t.line,
				column: t.column,
				elements: keyNodes,
			},
			{
				kind: NodeKind.ArrayLiteral,
				line: t.line,
				column: t.column,
				elements: valueNodes,
			},
		],
	};
}

export macro cborEncode(t: Node): Node {
	// encode(cborValueOf(t))
	return {
		kind: NodeKind.CallExpr,
		line: t.line,
		column: t.column,
		callee: bindSym("encode"),
		arguments: [
			{
				kind: NodeKind.CallExpr,
				line: t.line,
				column: t.column,
				callee: bindSym("cborValueOf"),
				arguments: [t],
			},
		],
	};
}
