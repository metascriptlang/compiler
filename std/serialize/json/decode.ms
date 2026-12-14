// JSON decode — macro version of typed JSON parsing.
//
// Two-piece design:
//   jsonValueToStruct(jv, witness) — macro: emits inline struct construction
//                                     `{ field: getDynamicField(jv, "field").<accessor>, ... }`
//   parseAs<T>(input)              — generic function: parses + checks Result + wraps
//
// IIFE was the original plan but that path tripped over a chain of compiler
// bugs (see docs/IIFE-BUGS.md). The two-piece design avoids inline IIFE — the
// macro only emits a single ObjectLiteral expression, control flow lives in
// the regular function which MS handles correctly out of the box.
//
// Day 5 scope: all atomic field types (string/boolean/number/float*/int*/uint*).
// Nested struct fields deferred until typeName is surfaced on TypeObjectData
// (needed to construct the inner-type witness for recursive macro call).
import { Node, NodeKind, TypeKind, typeKind, getTypeImpl, TypeGenericData, TypeUnionData, IdentifierData, TypeObjectData } from "std/meta";
import {
	detectUnionDisc,
	namesStruct,
	isTupleType,
	parseDiscKey,
	pickAtomicAccessor,
	reqIntName,
	unwrapType,
	implementationOf,
	bitSetMember,
	distinctBase,
	literalMembers,
} from "../discDetect";

// An array, enum or atomic target is one read of the value itself, which checks its own
// kind; anything else reads its fields out of an object.
function readsWhole(tt: Node): boolean {
	return tt.kind == NodeKind.TypeArray || isTupleType(tt) || tt.kind == NodeKind.EnumDecl || bitSetMember(tt) != null || (tt.kind == NodeKind.Identifier && !namesStruct(tt));
}

// Whether `jsonValueToStructE` reads the witness type out of an object (a struct, a
// tagged struct or a Map) rather than reading the value whole: the typed parse entry
// asks this to require an object at the top level only for a type read out of one.
// Peels the same nullable and distinct wrappers as the strict macro.
function readsObject(t: Node): boolean {
	let tt = implementationOf(t);
	if (tt.kind == NodeKind.TypeUnion) {
		const nonNull: Node[] = [];
		for (const m of (tt as TypeUnionData).typExprMembers) {
			if (m.kind == NodeKind.Identifier && (m as IdentifierData).name == "null") continue;
			nonNull.push(m);
		}
		if (nonNull.length == 1) {
			if (mapFieldDecode(nonNull[0], "(top level)").helper != "") return true;
			tt = implementationOf(nonNull[0]);
		}
	}
	const base = distinctBase(tt);
	if (base != null) return readsObject(base);
	tt = unwrapType(tt);
	if (tt.kind == NodeKind.TypeGeneric) tt = unwrapType(tt);
	return !readsWhole(tt);
}

export macro jsonReadsObject(witness: Node): Node {
	return { kind: NodeKind.BooleanLiteral, line: witness.line, column: witness.column, boolValue: readsObject(witness) };
}

// Macro: jv must be a JsonValue. Witness expression must be typed `T | null`
// (e.g., user passes `null as Person | null`). Honest nullable typing — null
// is a real member of T | null, not a deceptive `null as unknown as T` lie.
// The macro peels the Union to extract T, then emits an ObjectLiteral
// constructing T from per-field accessor calls.
interface MapFieldRead { helper: string; problem: string; }

function isRefGeneric(t: Node): boolean {
	if (t.kind != NodeKind.TypeGeneric) return false;
	const g = t as TypeGenericData;
	return g.typExprArgs.length == 1 && g.typExprBase.kind == NodeKind.Identifier && (g.typExprBase as IdentifierData).name == "Ref";
}

function mapFieldDecode(raw: Node, fname: string): MapFieldRead {
	const none: MapFieldRead = { helper: "", problem: "" };
	let t: Node = raw;
	if (isRefGeneric(t)) t = (t as TypeGenericData).typExprArgs[0];
	if (t.kind != NodeKind.TypeGeneric) return none;
	const generic = t as TypeGenericData;
	if (generic.typExprBase.kind != NodeKind.Identifier || generic.typExprArgs.length != 2) return none;
	const base: string = (generic.typExprBase as IdentifierData).name;
	if (base != "Map" && base != "HashMap") return none;
	if (base == "HashMap") return { helper: "", problem: "JSON decode: field '" + fname + "' is a HashMap; declare it Map<string, V> or Record<string, V>" };
	const key: Node = implementationOf(generic.typExprArgs[0]);
	if (key.kind != NodeKind.Identifier || (key as IdentifierData).name != "string") return { helper: "", problem: "JSON decode: field '" + fname + "' is a Map whose key is not string; a JSON object's keys are strings" };
	let value: Node = implementationOf(generic.typExprArgs[1]);
	if (isRefGeneric(value)) value = (value as TypeGenericData).typExprArgs[0];
	if (value.kind == NodeKind.TypeGeneric) value = unwrapType(value);
	let helper: string = "";
	if (value.kind == NodeKind.Identifier && !namesStruct(value)) {
		const vn: string = (value as IdentifierData).name;
		if (vn == "string") helper = "_jsonToStringMap";
		else if (vn == "boolean") helper = "_jsonToBooleanMap";
		else if (vn == "number" || vn == "float32" || vn == "float64") helper = "_jsonToNumberMap";
		else if (vn == "int8" || vn == "int16" || vn == "int32" || vn == "int64" || vn == "uint8" || vn == "uint16" || vn == "uint32") helper = "_jsonToIntMap";
	} else if (namesStruct(value) || (value.kind == NodeKind.TypeObject && (value as TypeObjectData).typExprTypeName != "")) {
		helper = "_jsonToStructMap";
	}
	if (helper == "") return { helper: "", problem: "JSON decode: field '" + fname + "' is a Map whose values are neither a string, a boolean, a number nor a named struct" };
	return { helper, problem: "" };
}

export macro jsonValueToStruct(jv: Node, witness: Node): Node {
	const baseRead = (jv: Node, witness: Node, base: Node): Node => ({
		kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
		callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStruct" },
		arguments: [jv, { kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: "base", nodeType: base, isOptional: false }],
	});
	let tt = implementationOf(witness);
	// Peel `T | null` Union → T (single non-null variant). For multi-variant
	// unions (DU), keep tt as TypeUnion and fall through to the DU branch
	// below. Pre-V3 code peeled to first non-null variant unconditionally —
	// that silently dropped variant 2+ for `A | B | null` cases.
	if (tt.kind == NodeKind.TypeUnion) {
		let nonNullCount: int32 = 0;
		let firstNonNull: Node | null = null;
		for (const m of tt.typExprMembers) {
			if (m.kind == NodeKind.Identifier && m.name == "null") continue;
			if (firstNonNull == null) firstNonNull = m;
			nonNullCount = nonNullCount + 1;
		}
		if (nonNullCount == 1 && firstNonNull != null) {
			tt = implementationOf(firstNonNull);
		}
		// nonNullCount >= 2: leave tt as TypeUnion → DU branch below
	}
	const rootBase = distinctBase(tt);
	if (rootBase != null) {
		return {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonDistinct" },
			arguments: [baseRead(jv, witness, rootBase)],
		};
	}
	// Peel Ref<Struct> wrapper (interface/class types are reference-typed).
	tt = unwrapType(tt);
	if (tt.kind == NodeKind.TypeGeneric) tt = unwrapType(tt);

	if (tt.kind == NodeKind.TypeUnion) {
		const info = detectUnionDisc(tt);
		const discField: string = info.discField;
		const discKind: string = info.discKind;
		const variants = info.variants;

		if (discField == "" || variants.length == 0) {
			error("jsonValueToStruct: cannot determine discriminator for union type — variants must share a literal-typed disc field", witness);
		}

		// matchDisc: jv.getDynamicField(discField).asBoolean() | .asString()
		const discAccessorName: string = discKind == "boolean" ? "asBoolean" : "asString";
		const matchDisc: Node = {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: {
				kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
				object: {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
					arguments: [
						jv,
						{ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: discField },
					],
				},
				property: discAccessorName,
			},
			arguments: [],
		};

		const matchCases: Node[] = [];
		for (const variant of variants) {
			const variantKey: string = variant.key;
			const v: Node = variant.member;
			if (v.kind != NodeKind.TypeObject) {
				error("jsonValueToStruct: union variants must be struct types (got kind=" + v.kind + ")", witness);
			}

			let pattern: Node;
			if (discKind == "boolean") {
				pattern = { kind: NodeKind.BooleanLiteral, line: jv.line, column: jv.column, boolValue: variantKey == "true" };
			} else if (discKind == "enum") {
				const dp = parseDiscKey(discKind, variantKey);
				pattern = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: dp.memberName };
			} else {
				pattern = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: variantKey };
			}

			matchCases.push({
				kind: NodeKind.MatchCase, line: jv.line, column: jv.column,
				casePatterns: [pattern],
				caseGuard: null as unknown as Node,
				caseBody: {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStruct" },
					arguments: [jv, { kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: variantKey, nodeType: v, isOptional: false }],
				},
			});
		}

		return {
			kind: NodeKind.MatchExpr, line: jv.line, column: jv.column,
			matchDisc,
			matchCases,
		};
	}

	// An array or atomic target is one read of `jv` itself: the array helpers
	// (`_jsonToArrayOfValues<T>`, `_jsonToVecOfValues<T>`) re-enter here per element.
	const rootValue: boolean = readsWhole(tt);
	if (!rootValue && tt.kind != NodeKind.TypeObject) {
		error("jsonValueToStruct: a type of kind=" + tt.kind + " has no JSON decode; declare a struct, a tagged struct, a Map<string, V>, an array, an enum, a string, a boolean, a number or a sized integer", witness);
	}

	const fields: string[] = rootValue ? [""] : tt.typExprFieldNames;
	const fieldTypes: Node[] = rootValue ? [tt] : tt.typExprFieldTypes;
	const keyNodes: string[] = [];
	const valueNodes: Node[] = [];
	let i = 0;
	while (i < fields.length) {
		const fname: string = fields[i];
		const mapRead = mapFieldDecode(fieldTypes[i], fname);
		if (mapRead.problem != "") error(mapRead.problem, witness);
		if (mapRead.helper != "") {
			const mapArgs: Node[] = [{ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }] }];
			mapArgs.push({ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true });
			keyNodes.push(fname);
			valueNodes.push({ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: mapRead.helper }, arguments: mapArgs });
			i = i + 1;
			continue;
		}
		const ftype: Node = implementationOf(fieldTypes[i]);
		const fieldRead: Node = {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
			arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }],
		};
		const fieldBase = rootValue ? null : distinctBase(ftype);
		if (fieldBase != null) {
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonDistinct" },
				arguments: [baseRead(fieldRead, witness, fieldBase)],
			});
			i = i + 1;
			continue;
		}
		const setMember = bitSetMember(ftype);
		if (setMember != null) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < setMember.enumMembers.length; mi = mi + 1) {
				ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: mi as int64, isFloat: false, intVal: mi as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: setMember.enumMembers[mi] });
			}
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToBitSet" },
				arguments: [rootValue ? jv : fieldRead, { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true }, { kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names }],
			});
			i = i + 1;
			continue;
		}

		// Nested struct field: peel Ref<Struct> → TypeObject, then emit a
		// recursive jsonValueToStruct call with the witness
		// `MemberExpr(witness, field)`, which carries the field's type in nodeType.
		let innerStruct: Node | null = null;
		if (ftype.kind == NodeKind.TypeGeneric) {
			let peeled = unwrapType(ftype);
			if (peeled.kind == NodeKind.TypeGeneric) peeled = unwrapType(peeled);
			if (peeled.kind == NodeKind.TypeObject) innerStruct = peeled;
		} else if (ftype.kind == NodeKind.TypeObject) {
			innerStruct = ftype;
		}
		if (innerStruct != null) {
			const innerName: string = innerStruct.typExprTypeName;
			if (innerName == "") {
				error("jsonValueToStruct: anonymous nested struct fields unsupported (field '" + fname + "'); name the inner struct via interface/class", witness);
			}
			// jsonValueToStruct(getDynamicField(jv, "f"), witness.f)
			const recursiveCall: Node = {
				kind: NodeKind.CallExpr,
				line: jv.line,
				column: jv.column,
				callee: {
					kind: NodeKind.Identifier,
					line: jv.line,
					column: jv.column,
					name: "jsonValueToStruct",
				},
				arguments: [
					{
						kind: NodeKind.CallExpr,
						line: jv.line,
						column: jv.column,
						callee: {
							kind: NodeKind.Identifier,
							line: jv.line,
							column: jv.column,
							name: "getDynamicField",
						},
						arguments: [
							jv,
							{
								kind: NodeKind.StringLiteral,
								line: jv.line,
								column: jv.column,
								value: fname,
							},
						],
					},
					{ kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: fname, nodeType: ftype, isOptional: false },
				],
			};
			keyNodes.push(fname);
			valueNodes.push(recursiveCall);
			i = i + 1;
			continue;
		}

		// Nullable field — `X | null`, atomic, struct or array X (mirrors the strict
		// macro; lenient contract: null/missing → null, present → as* read).
		let arrayType: Node = ftype;
		let arrayDecl: Node = fieldTypes[i];
		let nullableArray: boolean = false;
		if (ftype.kind == NodeKind.TypeUnion) {
			let optCount: int32 = 0;
			let optMember: Node | null = null;
			let optSawNull: boolean = false;
			for (const m of ftype.typExprMembers) {
				if (m.kind == NodeKind.Identifier && m.name == "null") { optSawNull = true; continue; }
				if (optMember == null) optMember = m;
				optCount = optCount + 1;
			}
			const optImpl: Node | null = optSawNull && optCount == 1 && optMember != null ? getTypeImpl(optMember) : null;
			if (optImpl != null && optImpl.kind == NodeKind.TypeObject) {
				const optField: Node = {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
					arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }],
				};
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [optField],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStruct" },
						arguments: [
							optField,
							{ kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: fname, nodeType: ftype, isOptional: false },
						],
					},
				});
				i = i + 1;
				continue;
			}
			const optBase: Node | null = optSawNull && optCount == 1 && optMember != null ? distinctBase(optMember) : null;
			if (optBase != null) {
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [fieldRead],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonDistinctNull" },
						arguments: [baseRead(fieldRead, witness, optBase)],
					},
				});
				i = i + 1;
				continue;
			}
			if (optSawNull && optCount == 1 && optMember != null && optMember.kind == NodeKind.Identifier) {
				const a = pickAtomicAccessor(optMember.name);
				const optFnameLit: Node = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname };
				const optIsNull: Node = {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
					arguments: [{
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
						arguments: [jv, optFnameLit],
					}],
				};
				const optAs: Node = {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: {
						kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
						object: {
							kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
							callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
							arguments: [jv, optFnameLit],
						},
						property: a.methodName,
					},
					arguments: [],
				};
				const optVal: Node = a.needsCast
					? { kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asExpr: optAs, asType: a.castType }
					: optAs;
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: optIsNull,
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: optVal,
				});
				i = i + 1;
				continue;
			}
			if (optSawNull && optCount == 1 && optMember != null && implementationOf(optMember).kind == NodeKind.TypeArray) {
				arrayType = implementationOf(optMember);
				arrayDecl = optMember;
				nullableArray = true;
			} else {
				error("jsonValueToStruct: nullable field '" + fname + "' — only an atomic, struct or array `X | null` is supported", witness);
			}
		}

		// Array field — V2: builtin atomic + enum/alias + struct/interface + array elements.
		// Builtin → per-type fast helper (jsonToXArray).
		// Struct/interface or array → `_jsonToArrayOfValues<T>` generic.
		// Generic-helper paths emit a bare `null` witness — T binds via Pass 3
		// contextual return-type binding (Nim parity inheritBindings,
		// semcall.nim:777-859). See bug024 for the compiler mechanism.
		if (arrayType.kind == NodeKind.TypeArray) {
			const pushField = (v: Node): void => {
				valueNodes.push(!nullableArray ? v : {
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [{ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }] }],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: v,
				});
			};
			const elemType: Node = implementationOf(arrayType.typExprElement);
			let en: string = "";
			let elemIsStruct: boolean = false;
			const elemIsArray: boolean = elemType.kind == NodeKind.TypeArray;
			const elemDistinctOrSet: boolean = distinctBase(elemType) != null || bitSetMember(elemType) != null;
			const toVec: boolean = typeKind(arrayDecl) == TypeKind.Array;
			const getCall: Node = rootValue ? jv : {
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
				arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }],
			};
			if (arrayType.typExprSize >= 0) {
				const items: Node[] = [];
				for (let si = 0; si < arrayType.typExprSize; si = si + 1) {
					items.push({
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonSizedElem" },
						arguments: [getCall, { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
							{ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: arrayType.typExprSize as int64, isFloat: false, intVal: arrayType.typExprSize as int64, outOfRangeText: "", isBitPattern: false },
							{ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: si as int64, isFloat: false, intVal: si as int64, outOfRangeText: "", isBitPattern: false }],
					});
				}
				keyNodes.push(fname);
				pushField({ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: items });
				i = i + 1;
				continue;
			}
			if (elemType.kind == NodeKind.EnumDecl) {
				if (toVec) error("jsonValueToStruct: field '" + fname + "' is a Vec of the enum " + elemType.enumName + "; declare it " + elemType.enumName + "[]", witness);
				const ords: Node[] = [];
				const names: Node[] = [];
				for (let mi = 0; mi < elemType.enumMembers.length; mi = mi + 1) {
					const ov: number = elemType.enumValues.length == elemType.enumMembers.length ? elemType.enumValues[mi] : mi;
					ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
					names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: elemType.enumMembers[mi] });
				}
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToEnumArray" },
					arguments: [
						getCall,
						{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names },
					],
				});
				i = i + 1;
				continue;
			}
			if (elemIsArray || elemDistinctOrSet) {
			} else if (elemType.kind == NodeKind.Identifier) {
				en = elemType.name;
				elemIsStruct = namesStruct(elemType);
			} else if (elemType.kind == NodeKind.TypeObject) {
				elemIsStruct = true;
				en = elemType.typExprTypeName;
				if (en == "") {
					error("jsonValueToStruct: anonymous struct element arrays unsupported (field '" + fname + "')", witness);
				}
			} else if (elemType.kind == NodeKind.TypeGeneric) {
				let peeled: Node = unwrapType(elemType);
				if (peeled.kind == NodeKind.TypeGeneric) peeled = unwrapType(peeled);
				if (namesStruct(peeled)) {
					elemIsStruct = true;
					en = peeled.name;
				} else if (peeled.kind == NodeKind.TypeObject) {
					elemIsStruct = true;
					en = peeled.typExprTypeName;
					if (en == "") {
						error("jsonValueToStruct: anonymous struct element arrays unsupported (field '" + fname + "')", witness);
					}
				} else {
					error("jsonValueToStruct: unsupported array element kind=TypeGeneric (field '" + fname + "')", witness);
				}
			} else {
				error("jsonValueToStruct: unsupported array element kind=" + elemType.kind + " (field '" + fname + "')", witness);
			}
			const isBuiltin: boolean = en == "string" || en == "boolean"
				|| en == "number" || en == "float32" || en == "float64"
				|| en == "int8" || en == "int16" || en == "int32" || en == "int64"
				|| en == "uint8" || en == "uint16" || en == "uint32";

			// A Vec destination takes a Vec<T>: its elements re-enter this macro.
			if (toVec) {
				if (!elemIsArray && !elemDistinctOrSet && !elemIsStruct && !isBuiltin) {
					error("jsonValueToStruct: field '" + fname + "' is a Vec of " + en + "; a Vec element is a string, boolean, number, sized integer, struct or array", witness);
				}
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToVecOfValues" },
					arguments: [getCall, { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true }],
				});
				i = i + 1;
				continue;
			}
			// struct/interface or array → _jsonToArrayOfValues<T>. Witness is bare
			// `null` — T binds via Pass 3 contextual return-type binding
			// (Nim parity inheritBindings, semcall.nim:777-859). The
			// surrounding ObjectLiteral assignment context (`colors: ...
			// : Color[]`) flows expected return type `Color[]` to the call,
			// Pass 3 unifies `Array<T>` formal vs `Array<Color>` expected
			// → T=Color. Post-mono arg reconciliation in
			// tryInstantiateGenericCallee then wraps the bare null literal
			// into Maybe<Color> for value-type T at codegen. No
			// `as <Elem> | null` annotation needed — that path required
			// scope to see `Elem` (failed for user-file types referenced
			// from prelude macro expansion). See bug024 for full rationale.
			if (elemIsArray || elemDistinctOrSet || elemIsStruct || !isBuiltin) {
				const witnessNode: Node = {
					kind: NodeKind.NullLiteral,
					line: jv.line,
					column: jv.column,
					nullPlaceholder: true,
				};
				const helperName: string = elemIsArray || elemDistinctOrSet || elemIsStruct ? "_jsonToArrayOfValues" : "_jsonToIntArray";
				const arrFieldAccess: Node = {
					kind: NodeKind.CallExpr,
					line: jv.line,
					column: jv.column,
					callee: {
						kind: NodeKind.Identifier,
						line: jv.line,
						column: jv.column,
						name: helperName,
					},
					arguments: [getCall, witnessNode],
				};
				keyNodes.push(fname);
				pushField(arrFieldAccess);
				i = i + 1;
				continue;
			}

			// Builtin atomic element → fast per-type helper.
			// IF-ELSE not match (Raiser VM string-match bug, see memory).
			let arrHelper: string = "jsonToInt64Array";
			if (en == "string") arrHelper = "jsonToStringArray";
			else if (en == "boolean") arrHelper = "jsonToBooleanArray";
			else if (en == "number") arrHelper = "jsonToNumberArray";
			else if (en == "float64") arrHelper = "jsonToNumberArray";
			else if (en == "float32") arrHelper = "jsonToFloat32Array";
			else if (en == "int8") arrHelper = "jsonToInt8Array";
			else if (en == "int16") arrHelper = "jsonToInt16Array";
			else if (en == "int32") arrHelper = "jsonToInt32Array";
			else if (en == "int64") arrHelper = "jsonToInt64Array";
			else if (en == "uint8") arrHelper = "jsonToUint8Array";
			else if (en == "uint16") arrHelper = "jsonToUint16Array";
			else if (en == "uint32") arrHelper = "jsonToUint32Array";
			const arrFieldAccess: Node = {
				kind: NodeKind.CallExpr,
				line: jv.line,
				column: jv.column,
				callee: {
					kind: NodeKind.Identifier,
					line: jv.line,
					column: jv.column,
					name: arrHelper,
				},
				arguments: [getCall],
			};
			keyNodes.push(fname);
			pushField(arrFieldAccess);
			i = i + 1;
			continue;
		}

		// Literal-typed field (e.g. `kind: "circle"`, `ok: true`). Bridge
		// emits StringLiteral/BooleanLiteral nodes for these. Decoded value
		// MUST equal the literal — emit the literal directly, ignore jv.
		// Pre-Bug-A bridge made these Identifier(name=value), which fell
		// through to the Identifier branch below and got mis-typed.
		if (ftype.kind == NodeKind.StringLiteral) {
			keyNodes.push(fname);
			valueNodes.push(ftype);
			i = i + 1;
			continue;
		}
		if (ftype.kind == NodeKind.BooleanLiteral) {
			keyNodes.push(fname);
			valueNodes.push({ kind: NodeKind.BooleanLiteral, line: jv.line, column: jv.column, boolValue: ftype.boolValue });
			i = i + 1;
			continue;
		}
		if (ftype.kind == NodeKind.MemberExpr) {
			keyNodes.push(fname);
			valueNodes.push(ftype);
			i = i + 1;
			continue;
		}
		if (ftype.kind == NodeKind.EnumDecl) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < ftype.enumMembers.length; mi = mi + 1) {
				const ov: number = ftype.enumValues.length == ftype.enumMembers.length ? ftype.enumValues[mi] : mi;
				ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: ftype.enumMembers[mi] });
			}
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asType: ftype.enumName,
				asExpr: {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonEnumOrd" },
					arguments: [
						rootValue ? jv : { kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }] },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names },
					],
				},
			});
			i = i + 1;
			continue;
		}
		// Atomic field — Identifier with `.name` from mapTypeToAst's
		// atomicTypeName. Anything else is rejected.
		if (ftype.kind != NodeKind.Identifier) {
			error("jsonValueToStruct: union fields not supported in V1; field '" + fname + "'", witness);
		}
		const a = pickAtomicAccessor(ftype.name);
		// getDynamicField(jv, "fname").<accessor>() — MemberExpr-callee style
		// so the extension dispatcher resolves the accessor.
		const fieldAccess: Node = {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: {
				kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
				object: rootValue ? jv : {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
					arguments: [
						jv,
						{ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname },
					],
				},
				property: a.methodName,
			},
			arguments: [],
		};
		const finalAccess: Node = a.needsCast
			? { kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asExpr: fieldAccess, asType: a.castType }
			: fieldAccess;
		keyNodes.push(fname);
		valueNodes.push(finalAccess);
		i = i + 1;
	}

	if (rootValue) return valueNodes[0];
	return {
		kind: NodeKind.ObjectLiteral,
		line: jv.line,
		column: jv.column,
		keys: keyNodes,
		properties: valueNodes,
		keyLocations: [],
	};
}

function nullableAtomic(n: Node): Node | null {
	if (n.kind == NodeKind.TypeUnion) {
		let member: Node | null = null;
		for (const m of (n as TypeUnionData).typExprMembers) {
			if (m.kind == NodeKind.Identifier && (m as IdentifierData).name == "null") continue;
			if (member != null) return null;
			member = implementationOf(m);
		}
		if (member != null && member.kind == NodeKind.Identifier) return member;
	}
	return null;
}

// ===== Strict variant — jsonValueToStructE(jv, witness, errs, pfx) =====
//
// Same expansion shape as jsonValueToStruct, but every field read goes
// through a req* accessor that appends into `errs` (a string[] expression)
// when the input does not satisfy the declared type. `pfx` is a string
// EXPRESSION carrying the dotted path for messages — "" at the top level,
// pfx + "field." one level down.
//
// Three deliberate deviations from the lenient macro, all facade-motivated:
//
// - The nested-struct witness is `MemberExpr(witness, field)` carrying the
//   field's type-AST in `nodeType`, the same carrier encode.ms uses for its
//   recursion. It is consumed by the re-expansion and never reaches codegen,
//   so the null witness is not dereferenced. The lenient macro instead emits
//   `null as "<Name> | null"`, whose asType STRING must resolve in the
//   expanding module's scope — which is the prelude facade for
//   JSON.parse<T>, where user type names do not exist. That is why nested
//   structs only ever worked when the macro was called directly from the
//   user's own module.
//
// - Reference-typed fields are peeled before classification: an array or
//   interface field arrives as TypeGeneric("Ref", [inner]).
//
// - Array fields are matched as TypeArray OR TypeGeneric("Array", [T]).
//
// Element-level strictness for atomic-element arrays is deferred: the array
// itself is kind-checked via reqArray, elements convert leniently.
export macro jsonValueToStructE(jv: Node, witness: Node, errs: Node, pfx: Node): Node {
	const baseRead = (jv: Node, witness: Node, base: Node, errs: Node, pfx: Node): Node => ({
		kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
		callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStructE" },
		arguments: [jv, { kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: "base", nodeType: base, isOptional: false }, errs, pfx],
	});
	const unionHoldsNull = (u: Node): boolean => {
		for (const m of u.typExprMembers) {
			if (m.kind == NodeKind.Identifier && m.name == "null") return true;
		}
		return false;
	};
	const allObjects = (members: Node[]): boolean => {
		for (const m of members) {
			const impl = getTypeImpl(m);
			if (m.kind != NodeKind.TypeObject && (impl == null || impl.kind != NodeKind.TypeObject)) return false;
		}
		return true;
	};
	const isTaggedStruct = (u: Node): boolean => u.kind == NodeKind.TypeUnion && !unionHoldsNull(u) && allObjects(u.typExprMembers);
	let tt = implementationOf(witness);
	if (tt.kind == NodeKind.TypeUnion) {
		let nonNullCount: int32 = 0;
		let firstNonNull: Node | null = null;
		for (const m of tt.typExprMembers) {
			if (m.kind == NodeKind.Identifier && m.name == "null") continue;
			if (firstNonNull == null) firstNonNull = m;
			nonNullCount = nonNullCount + 1;
		}
		if (nonNullCount == 1 && firstNonNull != null) {
			const rootMap = mapFieldDecode(firstNonNull, "(top level)");
			if (rootMap.problem != "") error(rootMap.problem, witness);
			if (rootMap.helper != "") {
				const rootArgs: Node[] = [jv];
				rootArgs.push({ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true });
				rootArgs.push(errs);
				rootArgs.push(pfx);
				return { kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: rootMap.helper + "E" }, arguments: rootArgs };
			}
			tt = implementationOf(firstNonNull);
		}
	}
	const rootBase = distinctBase(tt);
	if (rootBase != null) {
		return {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonDistinct" },
			arguments: [baseRead(jv, witness, rootBase, errs, pfx)],
		};
	}
	if (isTupleType(tt)) {
		const line = jv.line;
		const column = jv.column;
		const elementTypes: Node[] = tt.typExprArgs;
		const ident = (name: string): Node => ({ kind: NodeKind.Identifier, line, column, name });
		const number = (n: int32): Node => ({ kind: NodeKind.NumberLiteral, line, column, value: n as int64, isFloat: false, intVal: n as int64, outOfRangeText: "", isBitPattern: false });
		let minSize = elementTypes.length;
		while (minSize > 0 && nullableAtomic(implementationOf(elementTypes[minSize - 1])) != null) minSize = minSize - 1;
		const items: Node[] = [];
		for (let i = 0; i < elementTypes.length; i = i + 1) {
			const elementJv: Node = {
				kind: NodeKind.CallExpr, line, column,
				callee: { kind: NodeKind.MemberExpr, line, column, object: jv, property: "tupleAt", isOptional: false },
				arguments: [number(i), pfx, number(minSize), number(elementTypes.length), errs],
			};
			const elementPath: Node = { kind: NodeKind.BinaryExpr, line, column, operator: "+", left: pfx, right: { kind: NodeKind.StringLiteral, line, column, value: "[" + i.toString() + "]" } };
			let core: Node = implementationOf(elementTypes[i]);
			while (core.kind == NodeKind.TypeGeneric && !isTupleType(core)) core = unwrapType(core);
			const elementWitness: Node = { kind: NodeKind.ArrayAccess, line, column, array: witness, index: number(i), nodeType: elementTypes[i] };
			if (isTupleType(core) || core.kind == NodeKind.TypeObject || namesStruct(core)) {
				const isObject = !isTupleType(core);
				const source: Node = isObject
					? { kind: NodeKind.CallExpr, line, column, callee: { kind: NodeKind.MemberExpr, line, column, object: elementJv, property: "reqObject", isOptional: false }, arguments: [elementPath, { kind: NodeKind.StringLiteral, line, column, value: "" }, errs] }
					: elementJv;
				const childPath: Node = isObject
					? { kind: NodeKind.BinaryExpr, line, column, operator: "+", left: elementPath, right: { kind: NodeKind.StringLiteral, line, column, value: "." } }
					: elementPath;
				items.push({ kind: NodeKind.CallExpr, line, column, callee: ident("jsonValueToStructE"), arguments: [source, elementWitness, errs, childPath] });
				continue;
			}
			const nullable = nullableAtomic(core);
			if (nullable != null) core = nullable;
			if (core.kind != NodeKind.Identifier) {
				error("jsonValueToStructE: unsupported tuple element kind=" + core.kind + " (element " + i.toString() + ")", witness);
			}
			const a = pickAtomicAccessor(core.name);
			let reqName: string = "reqInt64";
			if (a.methodName == "asString") reqName = "reqString";
			else if (a.methodName == "asBoolean") reqName = "reqBoolean";
			else if (a.methodName == "asNumber") reqName = "reqNumber";
			const read: Node = {
				kind: NodeKind.CallExpr, line, column,
				callee: { kind: NodeKind.MemberExpr, line, column, object: elementJv, property: reqName, isOptional: false },
				arguments: [elementPath, { kind: NodeKind.StringLiteral, line, column, value: "" }, errs],
			};
			const value: Node = a.needsCast ? { kind: NodeKind.TypeAssertion, line, column, asExpr: read, asType: a.castType } : read;
			items.push(nullable == null ? value : {
				kind: NodeKind.ConditionalExpr, line, column,
				ternaryCondition: { kind: NodeKind.CallExpr, line, column, callee: ident("_jsonIsNull"), arguments: [elementJv] },
				ternaryConsequent: { kind: NodeKind.NullLiteral, line, column, nullPlaceholder: true },
				ternaryAlternate: value,
			});
		}

		return { kind: NodeKind.ArrayLiteral, line, column, elements: items };
	}
	tt = unwrapType(tt);
	if (tt.kind == NodeKind.TypeGeneric) tt = unwrapType(tt);

	// Tagged-union decode, strict: the disc is read through req*, and a
	// wildcard arm records an unknown-disc error while still producing
	// variant 0 so the emitted match stays a total expression. Without that
	// arm an unrecognised disc silently decoded as the LAST variant.
	// Payload fields inside the wildcard arm use the lenient accessors
	// deliberately — the parse is already rejected by the disc error, and
	// per-field noise would bury it.
	if (tt.kind == NodeKind.TypeUnion) {
		const info = detectUnionDisc(tt);
		const discField: string = info.discField;
		const discKind: string = info.discKind;
		const variants = info.variants;

		if (discField == "" || variants.length == 0) {
			error("jsonValueToStructE: cannot determine discriminator for union type — variants must share a literal-typed disc field", witness);
		}

		const discReqName: string = discKind == "boolean" ? "reqBoolean" : "reqString";
		const discFieldLit: Node = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: discField };
		const discRead: Node = {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: {
				kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
				object: {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
					arguments: [jv, discFieldLit],
				},
				property: discReqName,
			},
			arguments: [pfx, discFieldLit, errs],
		};
		// String disc: gate the value against the declared variant keys, so
		// an unrecognised disc is an ERROR rather than a silent decode as
		// whichever arm happens to be last. A boolean disc covering both
		// values needs no gate.
		let matchDisc: Node = discRead;
		if (discKind != "boolean") {
			const allowedNodes: Node[] = [];
			for (const variant of variants) {
				const adp = parseDiscKey(discKind, variant.key);
				allowedNodes.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: adp.memberName });
			}
			matchDisc = {
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonCheckDiscStr" },
				arguments: [discRead,
					{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: allowedNodes },
					errs, pfx, discFieldLit],
			};
		}

		const matchCases: Node[] = [];
		for (const variant of variants) {
			const variantKey: string = variant.key;
			const v: Node = variant.member;
			if (v.kind != NodeKind.TypeObject) {
				error("jsonValueToStructE: union variants must be struct types (got kind=" + v.kind + ")", witness);
			}

			let pattern: Node;
			if (discKind == "boolean") {
				pattern = { kind: NodeKind.BooleanLiteral, line: jv.line, column: jv.column, boolValue: variantKey == "true" };
			} else if (discKind == "enum") {
				const dp = parseDiscKey(discKind, variantKey);
				pattern = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: dp.memberName };
			} else {
				pattern = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: variantKey };
			}

			matchCases.push({
				kind: NodeKind.MatchCase, line: jv.line, column: jv.column,
				casePatterns: [pattern],
				caseGuard: null as unknown as Node,
				caseBody: {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStructE" },
					arguments: [jv, { kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: variantKey, nodeType: v, isOptional: false }, errs, pfx],
				},
			});
		}


		return {
			kind: NodeKind.MatchExpr, line: jv.line, column: jv.column,
			matchDisc,
			matchCases,
		};
	}

	// An array or atomic target is one read of `jv` itself, reported under `pfx`
	// as a whole path: the array helpers (`_jsonToValueArrayE<T>`, `_jsonToValueVecE<T>`)
	// re-enter here per element.
	const rootValue: boolean = readsWhole(tt);
	if (!rootValue && tt.kind != NodeKind.TypeObject) {
		error("jsonValueToStructE: a type of kind=" + tt.kind + " has no JSON decode; declare a struct, a tagged struct, a Map<string, V>, an array, an enum, a string, a boolean, a number or a sized integer", witness);
	}

	const literalRead = (members: Node[], fnameLit: Node): Node => ({
		kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
		callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonLiteralE" },
		arguments: [
			{
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
				arguments: [jv, fnameLit],
			},
			{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: members },
			errs,
			pfx,
			fnameLit,
		],
	});

	const fields: string[] = rootValue ? [""] : tt.typExprFieldNames;
	const fieldTypes: Node[] = rootValue ? [tt] : tt.typExprFieldTypes;
	const keyNodes: string[] = [];
	const valueNodes: Node[] = [];
	let i = 0;
	while (i < fields.length) {
		const fname: string = fields[i];
		const mapRead = mapFieldDecode(fieldTypes[i], fname);
		if (mapRead.problem != "") error(mapRead.problem, witness);
		if (mapRead.helper != "") {
			const mapKey: Node = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname };
			const mapArgs: Node[] = [{
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: { kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, mapKey] }, property: "reqObject" },
				arguments: [pfx, mapKey, errs],
			}];
			mapArgs.push({ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true });
			mapArgs.push(errs);
			mapArgs.push({ kind: NodeKind.BinaryExpr, line: jv.line, column: jv.column, operator: "+", left: pfx, right: mapKey });
			keyNodes.push(fname);
			valueNodes.push({ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: mapRead.helper + "E" }, arguments: mapArgs });
			i = i + 1;
			continue;
		}
		const ftype: Node = implementationOf(fieldTypes[i]);
		const fnameLit: Node = { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname };
		const fieldRead: Node = {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
			arguments: [jv, fnameLit],
		};
		const fieldPath: Node = { kind: NodeKind.BinaryExpr, line: jv.line, column: jv.column, operator: "+", left: pfx, right: fnameLit };

		const fieldBase = rootValue ? null : distinctBase(ftype);
		if (fieldBase != null) {
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonDistinct" },
				arguments: [baseRead(fieldRead, witness, fieldBase, errs, fieldPath)],
			});
			i = i + 1;
			continue;
		}

		// Peel ownership wrappers: reference-typed fields (arrays,
		// interfaces) arrive as TypeGeneric("Ref", [inner]).
		let fcore: Node = ftype;
		let arrayDecl: Node = fieldTypes[i];
		let nullableArray: boolean = false;
		let peeling: boolean = true;
		while (peeling) {
			peeling = false;
			if (fcore.kind == NodeKind.TypeGeneric) {
				const b: Node = fcore.typExprBase;
				if (b.kind == NodeKind.Identifier) {
					const bn: string = b.name;
					if (bn == "Ref" || bn == "Ptr" || bn == "Sink" || bn == "Lent" || bn == "Var" || bn == "Borrow") {
						fcore = fcore.typExprArgs[0];
						peeling = true;
					} else if (bn != "Array" && typeKind(fcore) == TypeKind.GenericInstance) {
						fcore = unwrapType(fcore);
						peeling = true;
					}
				}
			}
		}

		if (isTupleType(fcore)) {
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStructE" },
				arguments: [
					{ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, fnameLit] },
					{ kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: fname, nodeType: ftype, isOptional: false },
					errs,
					{ kind: NodeKind.BinaryExpr, line: jv.line, column: jv.column, operator: "+", left: pfx, right: fnameLit },
				],
			});
			i = i + 1;
			continue;
		}

		const setMember = bitSetMember(fcore);
		if (setMember != null) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < setMember.enumMembers.length; mi = mi + 1) {
				ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: mi as int64, isFloat: false, intVal: mi as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: setMember.enumMembers[mi] });
			}
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToBitSetE" },
				arguments: [
					{
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: rootValue ? jv : fieldRead, property: "reqArray" },
						arguments: [pfx, fnameLit, errs],
					},
					{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names },
					{ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: setMember.enumName },
					errs,
					rootValue ? pfx : fieldPath,
				],
			});
			i = i + 1;
			continue;
		}

		const literals = literalMembers(fcore);
		if (literals.length > 0
			&& (fcore.kind == NodeKind.TypeUnion || fcore.kind == NodeKind.NumberLiteral)) {
			keyNodes.push(fname);
			valueNodes.push(literalRead(literals, fnameLit));
			i = i + 1;
			continue;
		}

		// Nullable field — `X | null` (the bridge maps the Maybe carrier back
		// to the surface union). Missing/null decodes to null; a present
		// value takes the strict X read, so a wrong kind is still an error.
		// X is atomic, a struct or an array; an array X takes the required-array read.
		if (fcore.kind == NodeKind.TypeUnion && unionHoldsNull(fcore)) {
			let optCount: int32 = 0;
			let optMember: Node | null = null;
			let optSawNull: boolean = false;
			for (const m of fcore.typExprMembers) {
				if (m.kind == NodeKind.Identifier && m.name == "null") { optSawNull = true; continue; }
				if (optMember == null) optMember = m;
				optCount = optCount + 1;
			}
			const optBase: Node | null = optSawNull && optCount == 1 && optMember != null ? distinctBase(optMember) : null;
			if (optBase != null) {
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [fieldRead],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonDistinctNull" },
						arguments: [baseRead(fieldRead, witness, optBase, errs, fieldPath)],
					},
				});
				i = i + 1;
				continue;
			}
			const optImpl: Node | null = optSawNull && optCount == 1 && optMember != null ? getTypeImpl(optMember) : null;
			const optVariants: Node[] = [];
			if (optSawNull && optCount > 1) {
				for (const m of fcore.typExprMembers) {
					if (m.kind == NodeKind.Identifier && m.name == "null") continue;
					optVariants.push(m);
				}
			}
			const flatVariants: boolean = optVariants.length > 1 && allObjects(optVariants);
			if (flatVariants || (optImpl != null && (optImpl.kind == NodeKind.TypeObject || isTaggedStruct(optImpl)))) {
				const optObj: Node = {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: {
						kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
						object: {
							kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
							callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
							arguments: [jv, fnameLit],
						},
						property: "reqObject",
					},
					arguments: [pfx, fnameLit, errs],
				};
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [{
							kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
							callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
							arguments: [jv, fnameLit],
						}],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStructE" },
						arguments: [
							optObj,
							{ kind: NodeKind.MemberExpr, line: jv.line, column: jv.column, object: witness, property: fname, nodeType: flatVariants ? { kind: NodeKind.TypeUnion, line: jv.line, column: jv.column, typExprMembers: optVariants } : ftype, isOptional: false },
							errs,
							{ kind: NodeKind.BinaryExpr, line: jv.line, column: jv.column, operator: "+", left: pfx, right: { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname + "." } },
						],
					},
				});
				i = i + 1;
				continue;
			}
			if (optSawNull && optCount == 1 && optMember != null && optMember.kind == NodeKind.Identifier) {
				const a = pickAtomicAccessor(optMember.name);
				let reqName: string = reqIntName(a);
				if (a.methodName == "asString") reqName = "reqString";
				else if (a.methodName == "asBoolean") reqName = "reqBoolean";
				else if (a.methodName == "asNumber") reqName = "reqNumber";
				const optIsNull: Node = {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
					arguments: [{
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
						arguments: [jv, fnameLit],
					}],
				};
				const optReq: Node = {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: {
						kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
						object: {
							kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
							callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
							arguments: [jv, fnameLit],
						},
						property: reqName,
					},
					arguments: [pfx, fnameLit, errs],
				};
				const optVal: Node = a.needsCast
					? { kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asExpr: optReq, asType: a.castType }
					: optReq;
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: optIsNull,
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: optVal,
				});
				i = i + 1;
				continue;
			}
			if (optSawNull && optCount == 1 && optMember != null && optMember.kind == NodeKind.EnumDecl) {
				const ords: Node[] = [];
				const names: Node[] = [];
				for (let mi = 0; mi < optMember.enumMembers.length; mi = mi + 1) {
					const ov: number = optMember.enumValues.length == optMember.enumMembers.length ? optMember.enumValues[mi] : mi;
					ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
					names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: optMember.enumMembers[mi] });
				}
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [{ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, fnameLit] }],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: {
						kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asType: optMember.enumName,
						asExpr: {
							kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
							callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonEnumOrdE" },
							arguments: [
								{ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, fnameLit] },
								{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
								{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names },
								{ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: optMember.enumName },
								errs, pfx, fnameLit,
							],
						},
					},
				});
				i = i + 1;
				continue;
			}
			const optLiterals: Node[] = optSawNull && optCount == 1 && optMember != null
				? literalMembers(optMember)
				: [];
			if (optLiterals.length > 0) {
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [{
							kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
							callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
							arguments: [jv, fnameLit],
						}],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: literalRead(optLiterals, fnameLit),
				});
				i = i + 1;
				continue;
			}
			const optArray: Node | null = optSawNull && optCount == 1 && optMember != null ? implementationOf(optMember) : null;
			if (optArray != null && (optArray.kind == NodeKind.TypeArray || (optArray.kind == NodeKind.TypeGeneric && optArray.typExprBase.kind == NodeKind.Identifier && optArray.typExprBase.name == "Array"))) {
				fcore = optArray;
				arrayDecl = optMember!;
				nullableArray = true;
			} else {
				error("jsonValueToStructE: nullable field '" + fname + "' — only an atomic, struct or array `X | null` is supported", witness);
			}
		}

		// Array detection FIRST — the struct branch would otherwise swallow
		// a TypeGeneric("Array", [Elem]).
		let elemType: Node | null = null;
		if (fcore.kind == NodeKind.TypeArray) {
			elemType = fcore.typExprElement;
		} else if (fcore.kind == NodeKind.TypeGeneric) {
			const base: Node = fcore.typExprBase;
			if (base.kind == NodeKind.Identifier && base.name == "Array") {
				elemType = fcore.typExprArgs[0];
			}
		}

		if (elemType != null) {
			const pushField = (v: Node): void => {
				valueNodes.push(!nullableArray ? v : {
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonIsNull" },
						arguments: [{ kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname }] }],
					},
					ternaryConsequent: { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
					ternaryAlternate: v,
				});
			};
			if (fcore.kind == NodeKind.TypeArray && fcore.typExprSize >= 0) {
				const source: Node = rootValue ? jv : fieldRead;
				const sizeLit: Node = { kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: fcore.typExprSize as int64, isFloat: false, intVal: fcore.typExprSize as int64, outOfRangeText: "", isBitPattern: false };
				const items: Node[] = [];
				for (let si = 0; si < fcore.typExprSize; si = si + 1) {
					items.push({
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonSizedElemE" },
						arguments: [source, { kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true }, sizeLit,
							{ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: si as int64, isFloat: false, intVal: si as int64, outOfRangeText: "", isBitPattern: false },
							errs, rootValue ? pfx : fieldPath],
					});
				}
				const literal: Node = { kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: items };
				keyNodes.push(fname);
				pushField(fcore.typExprSize > 0 ? literal : {
					kind: NodeKind.ConditionalExpr, line: jv.line, column: jv.column,
					ternaryCondition: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonSizedEmptyE" },
						arguments: [source, errs, rootValue ? pfx : fieldPath],
					},
					ternaryConsequent: literal,
					ternaryAlternate: { kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: [] },
				});
				i = i + 1;
				continue;
			}
			let ec: Node = implementationOf(elemType);
			let epeeling: boolean = true;
			while (epeeling) {
				epeeling = false;
				if (ec.kind == NodeKind.TypeGeneric) {
					const eb: Node = ec.typExprBase;
					if (eb.kind == NodeKind.Identifier) {
						const ebn: string = eb.name;
						if (ebn == "Ref" || ebn == "Ptr" || ebn == "Sink" || ebn == "Lent" || ebn == "Var" || ebn == "Borrow") {
							ec = ec.typExprArgs[0];
							epeeling = true;
						} else if (ebn != "Array" && typeKind(ec) == TypeKind.GenericInstance) {
							ec = unwrapType(ec);
							epeeling = true;
						}
					}
				}
			}
			let en: string = "";
			let elemIsStruct: boolean = false;
			let elemIsEnum: boolean = false;
			let elemDistinctOrSet: boolean = false;
			const elemIsArray: boolean = ec.kind == NodeKind.TypeArray
				|| (ec.kind == NodeKind.TypeGeneric && ec.typExprBase.kind == NodeKind.Identifier && ec.typExprBase.name == "Array");
			if (elemIsArray) {
			} else if (ec.kind == NodeKind.EnumDecl) {
				elemIsEnum = true;
			} else if (ec.kind == NodeKind.Identifier) {
				en = ec.name;
				elemIsStruct = namesStruct(ec);
			} else if (ec.kind == NodeKind.TypeObject || (isTaggedStruct(ec))) {
				elemIsStruct = true;
			} else if (distinctBase(ec) != null || bitSetMember(ec) != null) {
				elemDistinctOrSet = true;
			} else {
				error("jsonValueToStructE: unsupported array element kind=" + ec.kind + " (field '" + fname + "')", witness);
			}
			const isBuiltin: boolean = en == "string" || en == "boolean"
				|| en == "number" || en == "float32" || en == "float64"
				|| en == "int8" || en == "int16" || en == "int32" || en == "int64"
				|| en == "uint8" || en == "uint16" || en == "uint32";

			const reqArrayCall: Node = {
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: {
					kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
					object: rootValue ? jv : {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
						arguments: [jv, fnameLit],
					},
					property: "reqArray",
				},
				arguments: [pfx, fnameLit, errs],
			};
			// The array's own path; its elements append "[i]".
			const arrPath: Node = rootValue ? pfx : {
				kind: NodeKind.BinaryExpr, line: jv.line, column: jv.column,
				operator: "+",
				left: pfx,
				right: fnameLit,
			};
			// A Vec destination takes a Vec<T>: its elements re-enter this macro.
			if (typeKind(arrayDecl) == TypeKind.Array) {
				if (elemIsEnum) error("jsonValueToStructE: field '" + fname + "' is a Vec of the enum " + ec.enumName + "; declare it " + ec.enumName + "[]", witness);
				if (!elemIsArray && !elemDistinctOrSet && !elemIsStruct && !isBuiltin) {
					error("jsonValueToStructE: field '" + fname + "' is a Vec of " + en + "; a Vec element is a string, boolean, number, sized integer, struct or array", witness);
				}
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: elemIsStruct ? "_jsonToStructVecE" : "_jsonToValueVecE" },
					arguments: [reqArrayCall,
						{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
						errs, arrPath],
				});
				i = i + 1;
				continue;
			}
			if (elemIsArray || elemDistinctOrSet) {
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToValueArrayE" },
					arguments: [reqArrayCall,
						{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
						errs, arrPath],
				});
				i = i + 1;
				continue;
			}

			if (elemIsEnum) {
				const ords: Node[] = [];
				const names: Node[] = [];
				for (let mi = 0; mi < ec.enumMembers.length; mi = mi + 1) {
					const ov: number = ec.enumValues.length == ec.enumMembers.length ? ec.enumValues[mi] : mi;
					ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
					names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: ec.enumMembers[mi] });
				}
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToEnumArrayE" },
					arguments: [
						reqArrayCall,
						{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names },
						{ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: ec.enumName },
						errs,
						arrPath,
					],
				});
				i = i + 1;
				continue;
			}
			if (elemIsStruct) {
				// Element decode needs a runtime loop, so it goes through the
				// array-of-structs helper, which re-enters this macro per
				// element once T is concrete. T binds from the contextual
				// return type (`T[]`), so the witness stays a bare null — no
				// user type name has to resolve in the expanding module.
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToStructArrayE" },
					arguments: [reqArrayCall,
						{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
						errs, arrPath],
				});
				i = i + 1;
				continue;
			}
			if (!isBuiltin) {
				keyNodes.push(fname);
				pushField({
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonToIntArrayE" },
					arguments: [reqArrayCall,
						{ kind: NodeKind.NullLiteral, line: jv.line, column: jv.column, nullPlaceholder: true },
						errs, arrPath],
				});
				i = i + 1;
				continue;
			}
			let arrHelper: string = "jsonToInt64ArrayE";
			if (en == "string") arrHelper = "jsonToStringArrayE";
			else if (en == "boolean") arrHelper = "jsonToBooleanArrayE";
			else if (en == "number") arrHelper = "jsonToNumberArrayE";
			else if (en == "float64") arrHelper = "jsonToNumberArrayE";
			else if (en == "float32") arrHelper = "jsonToFloat32ArrayE";
			else if (en == "int8") arrHelper = "jsonToInt8ArrayE";
			else if (en == "int16") arrHelper = "jsonToInt16ArrayE";
			else if (en == "int32") arrHelper = "jsonToInt32ArrayE";
			else if (en == "int64") arrHelper = "jsonToInt64ArrayE";
			else if (en == "uint8") arrHelper = "jsonToUint8ArrayE";
			else if (en == "uint16") arrHelper = "jsonToUint16ArrayE";
			else if (en == "uint32") arrHelper = "jsonToUint32ArrayE";
			keyNodes.push(fname);
			pushField({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: arrHelper },
				arguments: [reqArrayCall, errs, arrPath],
			});
			i = i + 1;
			continue;
		}

		// Nested struct — recurse through the macro itself. The witness is a
		// MemberExpr carrying the field's type-AST; it is consumed by the
		// re-expansion and never evaluated at runtime.
		if (fcore.kind == NodeKind.TypeObject || isTaggedStruct(fcore)) {
			const reqObjCall: Node = {
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: {
					kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
					object: {
						kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
						callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
						arguments: [jv, fnameLit],
					},
					property: "reqObject",
				},
				arguments: [pfx, fnameLit, errs],
			};
			const childPfx: Node = {
				kind: NodeKind.BinaryExpr, line: jv.line, column: jv.column,
				operator: "+",
				left: pfx,
				right: { kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fname + "." },
			};
			const innerWitness: Node = {
				kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
				object: witness, property: fname, nodeType: ftype, isOptional: false,
			};
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
				callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "jsonValueToStructE" },
				arguments: [reqObjCall, innerWitness, errs, childPfx],
			});
			i = i + 1;
			continue;
		}

		// Literal-typed field — emitted directly. A flat struct's literal
		// field is a declared constant; DU discs are validated by the union
		// branch above.
		if (fcore.kind == NodeKind.StringLiteral) {
			keyNodes.push(fname);
			valueNodes.push(fcore);
			i = i + 1;
			continue;
		}
		if (fcore.kind == NodeKind.BooleanLiteral) {
			keyNodes.push(fname);
			valueNodes.push({ kind: NodeKind.BooleanLiteral, line: jv.line, column: jv.column, boolValue: fcore.boolValue });
			i = i + 1;
			continue;
		}
		if (fcore.kind == NodeKind.MemberExpr) {
			keyNodes.push(fname);
			valueNodes.push(fcore);
			i = i + 1;
			continue;
		}

		if (fcore.kind == NodeKind.EnumDecl) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < fcore.enumMembers.length; mi = mi + 1) {
				const ov: number = fcore.enumValues.length == fcore.enumMembers.length ? fcore.enumValues[mi] : mi;
				ords.push({ kind: NodeKind.NumberLiteral, line: jv.line, column: jv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fcore.enumMembers[mi] });
			}
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asType: fcore.enumName,
				asExpr: {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "_jsonEnumOrdE" },
					arguments: [
						rootValue ? jv : { kind: NodeKind.CallExpr, line: jv.line, column: jv.column, callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" }, arguments: [jv, fnameLit] },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: ords },
						{ kind: NodeKind.ArrayLiteral, line: jv.line, column: jv.column, elements: names },
						{ kind: NodeKind.StringLiteral, line: jv.line, column: jv.column, value: fcore.enumName },
						errs, pfx, fnameLit,
					],
				},
			});
			i = i + 1;
			continue;
		}
		if (fcore.kind != NodeKind.Identifier) {
			let extra: string = "";
			if (fcore.kind == NodeKind.TypeUnion) {
				extra = " (a union that is not a tagged struct of struct variants)";
			} else if (fcore.kind == NodeKind.TypeGeneric) {
				const b: Node = fcore.typExprBase;
				extra = b.kind == NodeKind.Identifier
					? " (generic base '" + b.name + "', argc=" + fcore.typExprArgs.length + ")"
					: " (generic base kind=" + b.kind + ")";
			}
			error("jsonValueToStructE: unsupported field type kind=" + fcore.kind + extra + "; field '" + fname + "'", witness);
		}
		const a = pickAtomicAccessor(fcore.name);
		let reqName: string = reqIntName(a);
		if (a.methodName == "asString") reqName = "reqString";
		else if (a.methodName == "asBoolean") reqName = "reqBoolean";
		else if (a.methodName == "asNumber") reqName = "reqNumber";
		const fieldAccess: Node = {
			kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
			callee: {
				kind: NodeKind.MemberExpr, line: jv.line, column: jv.column,
				object: rootValue ? jv : {
					kind: NodeKind.CallExpr, line: jv.line, column: jv.column,
					callee: { kind: NodeKind.Identifier, line: jv.line, column: jv.column, name: "getDynamicField" },
					arguments: [jv, fnameLit],
				},
				property: reqName,
			},
			arguments: [pfx, fnameLit, errs],
		};
		const finalAccess: Node = a.needsCast
			? { kind: NodeKind.TypeAssertion, line: jv.line, column: jv.column, asExpr: fieldAccess, asType: a.castType }
			: fieldAccess;
		keyNodes.push(fname);
		valueNodes.push(finalAccess);
		i = i + 1;
	}

	if (rootValue) return valueNodes[0];
	return {
		kind: NodeKind.ObjectLiteral,
		line: jv.line,
		column: jv.column,
		keys: keyNodes,
		properties: valueNodes,
		keyLocations: [],
	};
}
