// CBOR decode — macro version of typed CBOR parsing.
//
// Two-piece design (mirrors std/serialize/json/decode.ms):
//   cborValueToStruct(cv, witness)  — macro: emits inline struct construction
//                                      `{ field: getDynamicField(cv, "field").<accessor>, ... }`
//   parseAs<T>(input)               — generic function: parses + checks Result + wraps
//
// Witness pattern: caller passes `null as T | null`. Macro peels the union
// to extract T, then emits an ObjectLiteral constructing T from per-field
// accessor calls on getDynamicField(cv, "field").
//
// V1 supported field types — atomic + nested named struct/interface. Arrays /
// unions / anonymous structs / function fields rejected at expansion. Recursive
// types hit the Raiser VM instruction budget at expansion (V1 doesn't pre-
// detect cycles).
//
// IMPLEMENTATION NOTE: macros cannot call sibling helper functions defined
// in the same file (Raiser VM constraint, see project_macro_preprocess_walker
// memory). The macro body stays monolithic; AST construction is inlined.

import { Node, NodeKind, TypeKind, typeKind } from "std/meta";
import { detectUnionDisc, namesStruct, parseDiscKey, pickAtomicAccessor, unwrapType, implementationOf, bitSetMember } from "../discDetect";
import { _cborEnumOrd, getDynamicField, asString, asBoolean, asNumber, asInt64,
	cborToStringArray, cborToBooleanArray, cborToNumberArray, cborToFloat32Array,
	cborToInt8Array, cborToInt16Array, cborToInt32Array, cborToInt64Array,
	cborToUint8Array, cborToUint16Array, cborToUint32Array } from "./accessors";
import { CborKind, CborValue } from "./types";
import { cborNull } from "./builder";

export function _cborToEnumArray<T>(cv: CborValue, witness: T | null, ords: int32[], names: string[]): T[] {
	const out: T[] = [];
	if (cv == null || cv.kind != CborKind.Array) return out;
	let i = 0;
	while (i < cv.items.length) {
		out.push(_cborEnumOrd(cv.items[i], ords, names) as T);
		i = i + 1;
	}
	return out;
}

export function _cborToBitSet<E>(cv: CborValue, witness: E | null, ords: int32[], names: string[]): BitSet<E> {
	let out = 0 as BitSet<E>;
	for (const m of _cborToEnumArray(cv, witness, ords, names)) out = out.incl(m);
	return out;
}

export function _cborSizedElem<T>(cv: CborValue, witness: T | null, n: int32, i: int32): T {
	const item = cv != null && cv.kind == CborKind.Array && cv.items.length == n ? cv.items[i] : cborNull();
	return cborValueToStruct(item, witness);
}

export function _cborToIntArray<T>(cv: CborValue, witness: T | null): T[] {
	const out: T[] = [];
	if (cv == null || cv.kind != CborKind.Array) return out;
	let i = 0;
	while (i < cv.items.length) {
		out.push(asInt64(cv.items[i]) as T);
		i = i + 1;
	}
	return out;
}

export function _cborToStructArray<T>(cv: CborValue, witness: T | null): T[] {
	const out: T[] = [];
	if (cv == null || cv.kind != CborKind.Array) return out;
	let i = 0;
	while (i < cv.items.length) {
		out.push(cborValueToStruct(cv.items[i], witness));
		i = i + 1;
	}
	return out;
}

export function _cborToVecOfValues<T>(cv: CborValue, witness: T | null): Vec<T> {
	let out: Vec<T> = [];
	if (cv == null || cv.kind != CborKind.Array) return out;
	let i = 0;
	while (i < cv.items.length) {
		out.push(cborValueToStruct(cv.items[i], witness));
		i = i + 1;
	}
	return out;
}

export macro cborValueToStruct(cv: Node, witness: Node): Node {
	let tt = implementationOf(witness);
	// Peel `T | null` Union → T (single non-null variant). For multi-variant
	// unions (DU), keep tt as TypeUnion and fall through to the DU branch
	// below. Mirrors JSON decode B-2.3 shape.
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
	// Peel Ref<Struct> wrapper (interface/class types are reference-typed).
	tt = unwrapType(tt);
	if (tt.kind == NodeKind.TypeGeneric) tt = unwrapType(tt);

	// V3 — Tagged union (DU) decoding. Mirror JSON decode B-2.3:
	// dispatch on disc field accessor, emit per-variant ObjectLiteral
	// { disc: discLit, ...payload }.
	if (tt.kind == NodeKind.TypeUnion) {
		const info = detectUnionDisc(tt);
		const discField: string = info.discField;
		const discKind: string = info.discKind;
		const variants = info.variants;

		if (discField == "" || variants.length == 0) {
			error("cborValueToStruct: cannot determine discriminator for union type — variants must share a literal-typed disc field", witness);
		}
		// matchDisc: cv.getDynamicField(discField).asBoolean() | .asString()
		const matchDisc: Node = {
			kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
			callee: discKind == "boolean" ? bindSym("asBoolean") : bindSym("asString"),
			arguments: [{
				kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
				callee: bindSym("getDynamicField"),
				arguments: [
					cv,
					{ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: discField },
				],
			}],
		};

		const matchCases: Node[] = [];
		for (const variant of variants) {
			const variantKey: string = variant.key;
			const v: Node = variant.member;
			if (v.kind != NodeKind.TypeObject) {
				error("cborValueToStruct: union variants must be struct types (got kind=" + v.kind + ")", witness);
			}

			// Pattern + disc literal (mirror encode shape).
			let pattern: Node;
			let discLiteral: Node;
			if (discKind == "boolean") {
				const bv: boolean = variantKey == "true";
				pattern = { kind: NodeKind.BooleanLiteral, line: cv.line, column: cv.column, boolValue: bv };
				discLiteral = { kind: NodeKind.BooleanLiteral, line: cv.line, column: cv.column, boolValue: bv };
			} else if (discKind == "enum") {
				const dp = parseDiscKey(discKind, variantKey);
				pattern = { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: dp.memberName };
				discLiteral = {
					kind: NodeKind.MemberExpr, line: cv.line, column: cv.column,
					object: { kind: NodeKind.Identifier, line: cv.line, column: cv.column, name: dp.enumName },
					property: dp.memberName,
					isOptional: false,
				};
			} else {
				pattern = { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: variantKey };
				discLiteral = { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: variantKey };
			}

			// Build per-variant ObjectLiteral: disc field first, then payload.
			const vKeyNodes: string[] = [discField];
			const vValueNodes: Node[] = [discLiteral];
			for (let fi = 0; fi < v.typExprFieldNames.length; fi = fi + 1) {
				const fname: string = v.typExprFieldNames[fi];
				const ftype: Node = v.typExprFieldTypes[fi];
				if (fname == discField) continue;

				if (ftype.kind == NodeKind.EnumDecl) {
					const ords: Node[] = [];
					const names: Node[] = [];
					for (let mi = 0; mi < ftype.enumMembers.length; mi = mi + 1) {
						const ov: number = ftype.enumValues.length == ftype.enumMembers.length ? ftype.enumValues[mi] : mi;
						ords.push({ kind: NodeKind.NumberLiteral, line: cv.line, column: cv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
						names.push({ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: ftype.enumMembers[mi] });
					}
					vKeyNodes.push(fname);
					vValueNodes.push({
						kind: NodeKind.TypeAssertion, line: cv.line, column: cv.column, asType: ftype.enumName,
						asExpr: {
							kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
							callee: bindSym("_cborEnumOrd"),
							arguments: [
								{ kind: NodeKind.CallExpr, line: cv.line, column: cv.column, callee: bindSym("getDynamicField"), arguments: [cv, { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: fname }] },
								{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: ords },
								{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: names },
							],
						},
					});
					continue;
				}
				if (ftype.kind != NodeKind.Identifier) {
					error("cborValueToStruct: DU variant payload field '" + fname + "' must be atomic; nested struct + array deferred", witness);
				}
				const a = pickAtomicAccessor(ftype.name);
				const fieldAccess: Node = {
					kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
					callee: a.methodName == "asString" ? bindSym("asString")
						: (a.methodName == "asBoolean" ? bindSym("asBoolean")
						: (a.methodName == "asNumber" ? bindSym("asNumber") : bindSym("asInt64"))),
					arguments: [{
						kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
						callee: bindSym("getDynamicField"),
						arguments: [
							cv,
							{ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: fname },
						],
					}],
				};
				const finalAccess: Node = a.needsCast
					? { kind: NodeKind.TypeAssertion, line: cv.line, column: cv.column, asExpr: fieldAccess, asType: a.castType }
					: fieldAccess;
				vKeyNodes.push(fname);
				vValueNodes.push(finalAccess);
			}

			matchCases.push({
				kind: NodeKind.MatchCase, line: cv.line, column: cv.column,
				casePatterns: [pattern],
				caseGuard: null as unknown as Node,
				caseBody: {
					kind: NodeKind.ObjectLiteral, line: cv.line, column: cv.column,
					keys: vKeyNodes,
					properties: vValueNodes,
					keyLocations: [],
				},
			});
		}

		return {
			kind: NodeKind.MatchExpr, line: cv.line, column: cv.column,
			matchDisc,
			matchCases,
		};
	}

	// An array or atomic target is one read of `cv` itself: the array helpers
	// (`_cborToStructArray<T>`, `_cborToVecOfValues<T>`) re-enter here per element.
	const rootValue: boolean = tt.kind == NodeKind.TypeArray || tt.kind == NodeKind.EnumDecl || bitSetMember(tt) != null || (tt.kind == NodeKind.Identifier && !namesStruct(tt));
	if (!rootValue && tt.kind != NodeKind.TypeObject) {
		error("cborValueToStruct: target type must be a struct/interface; atomic types not supported", witness);
	}

	const fields: string[] = rootValue ? [""] : tt.typExprFieldNames;
	const fieldTypes: Node[] = rootValue ? [tt] : tt.typExprFieldTypes;
	const keyNodes: string[] = [];
	const valueNodes: Node[] = [];
	let i = 0;
	while (i < fields.length) {
		const fname: string = fields[i];
		const ftype: Node = implementationOf(fieldTypes[i]);
		const setMember = bitSetMember(ftype);
		if (setMember != null) {
			const ords: Node[] = [];
			const names: Node[] = [];
			for (let mi = 0; mi < setMember.enumMembers.length; mi = mi + 1) {
				ords.push({ kind: NodeKind.NumberLiteral, line: cv.line, column: cv.column, value: mi as int64, isFloat: false, intVal: mi as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: setMember.enumMembers[mi] });
			}
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
				callee: bindSym("_cborToBitSet"),
				arguments: [
					rootValue ? cv : {
						kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
						callee: bindSym("getDynamicField"),
						arguments: [cv, { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: fname }],
					},
					{ kind: NodeKind.NullLiteral, line: cv.line, column: cv.column, nullPlaceholder: true },
					{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: ords },
					{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: names },
				],
			});
			i = i + 1;
			continue;
		}

		// Nested struct field: peel Ref<Struct> → TypeObject, then emit a
		// recursive cborValueToStruct call with the witness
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
				error("cborValueToStruct: anonymous nested struct fields unsupported (field '" + fname + "'); name the inner struct via interface/class", witness);
			}
			// cborValueToStruct(getDynamicField(cv, "f"), witness.f)
			const recursiveCall: Node = {
				kind: NodeKind.CallExpr,
				line: cv.line,
				column: cv.column,
				callee: {
					kind: NodeKind.Identifier,
					line: cv.line,
					column: cv.column,
					name: "cborValueToStruct",
				},
				arguments: [
					{
						kind: NodeKind.CallExpr,
						line: cv.line,
						column: cv.column,
						callee: bindSym("getDynamicField"),
						arguments: [
							cv,
							{
								kind: NodeKind.StringLiteral,
								line: cv.line,
								column: cv.column,
								value: fname,
							},
						],
					},
					{ kind: NodeKind.MemberExpr, line: cv.line, column: cv.column, object: witness, property: fname, nodeType: ftype, isOptional: false },
				],
			};
			keyNodes.push(fname);
			valueNodes.push(recursiveCall);
			i = i + 1;
			continue;
		}

		// Array field — V2: atomic-builtin + enum/alias + struct/interface + array elements.
		// Builtin → per-type fast helper (cborToXArray).
		// Struct/interface or array → `_cborToStructArray<T>` generic.
		// Bare `null` witness — T binds via Pass 3 contextual return-type
		// binding. See bug024 + std/serialize/json/decode.ms array branch for rationale.
		let arrCore: Node = ftype;
		if (arrCore.kind == NodeKind.TypeGeneric && arrCore.typExprArgs.length == 1 && arrCore.typExprArgs[0].kind == NodeKind.TypeArray) {
			arrCore = arrCore.typExprArgs[0];
		}
		if (arrCore.kind == NodeKind.TypeArray) {
			const elemType: Node = implementationOf(arrCore.typExprElement);
			let en: string = "";
			let elemIsStruct: boolean = false;
			const elemArrayOrSet: boolean = elemType.kind == NodeKind.TypeArray || bitSetMember(elemType) != null;
			const toVec: boolean = typeKind(fieldTypes[i]) == TypeKind.Array;
			const getCall: Node = rootValue ? cv : {
				kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
				callee: bindSym("getDynamicField"),
				arguments: [cv, { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: fname }],
			};
			if (arrCore.typExprSize >= 0) {
				const items: Node[] = [];
				for (let si = 0; si < arrCore.typExprSize; si = si + 1) {
					items.push({
						kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
						callee: bindSym("_cborSizedElem"),
						arguments: [getCall, { kind: NodeKind.NullLiteral, line: cv.line, column: cv.column, nullPlaceholder: true },
							{ kind: NodeKind.NumberLiteral, line: cv.line, column: cv.column, value: arrCore.typExprSize as int64, isFloat: false, intVal: arrCore.typExprSize as int64, outOfRangeText: "", isBitPattern: false },
							{ kind: NodeKind.NumberLiteral, line: cv.line, column: cv.column, value: si as int64, isFloat: false, intVal: si as int64, outOfRangeText: "", isBitPattern: false }],
					});
				}
				keyNodes.push(fname);
				valueNodes.push({ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: items });
				i = i + 1;
				continue;
			}
			if (elemType.kind == NodeKind.EnumDecl) {
				if (toVec) error("cborValueToStruct: field '" + fname + "' is a Vec of the enum " + elemType.enumName + "; declare it " + elemType.enumName + "[]", witness);
				const ords: Node[] = [];
				const names: Node[] = [];
				for (let mi = 0; mi < elemType.enumMembers.length; mi = mi + 1) {
					const ov: number = elemType.enumValues.length == elemType.enumMembers.length ? elemType.enumValues[mi] : mi;
					ords.push({ kind: NodeKind.NumberLiteral, line: cv.line, column: cv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
					names.push({ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: elemType.enumMembers[mi] });
				}
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
					callee: bindSym("_cborToEnumArray"),
					arguments: [
						getCall,
						{ kind: NodeKind.NullLiteral, line: cv.line, column: cv.column, nullPlaceholder: true },
						{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: ords },
						{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: names },
					],
				});
				i = i + 1;
				continue;
			}
			if (elemArrayOrSet) {
			} else if (elemType.kind == NodeKind.Identifier) {
				en = elemType.name;
				elemIsStruct = namesStruct(elemType);
			} else if (elemType.kind == NodeKind.TypeObject) {
				elemIsStruct = true;
				en = elemType.typExprTypeName;
				if (en == "") {
					error("cborValueToStruct: anonymous struct element arrays unsupported (field '" + fname + "')", witness);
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
						error("cborValueToStruct: anonymous struct element arrays unsupported (field '" + fname + "')", witness);
					}
				} else {
					error("cborValueToStruct: unsupported array element kind=TypeGeneric (field '" + fname + "')", witness);
				}
			} else {
				error("cborValueToStruct: unsupported array element kind=" + elemType.kind + " (field '" + fname + "')", witness);
			}
			const isBuiltin: boolean = en == "string" || en == "boolean"
				|| en == "number" || en == "float32" || en == "float64"
				|| en == "int8" || en == "int16" || en == "int32" || en == "int64"
				|| en == "uint8" || en == "uint16" || en == "uint32";

			// A Vec destination takes a Vec<T>: its elements re-enter this macro.
			if (toVec) {
				if (!elemArrayOrSet && !elemIsStruct && !isBuiltin) {
					error("cborValueToStruct: field '" + fname + "' is a Vec of " + en + "; a Vec element is a string, boolean, number, sized integer, struct or array", witness);
				}
				keyNodes.push(fname);
				valueNodes.push({
					kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
					callee: bindSym("_cborToVecOfValues"),
					arguments: [getCall, { kind: NodeKind.NullLiteral, line: cv.line, column: cv.column, nullPlaceholder: true }],
				});
				i = i + 1;
				continue;
			}
			// struct/interface or array → _cborToStructArray<T>. Witness is bare
			// `null` — Pass 3 contextual binding + post-mono reconciliation
			// (bug024) bind T from caller-side `: Color[]` / `: Item[]` ctx.
			if (elemArrayOrSet || elemIsStruct || !isBuiltin) {
				const witnessNode: Node = {
					kind: NodeKind.NullLiteral,
					line: cv.line,
					column: cv.column,
					nullPlaceholder: true,
				};
				const arrCall: Node = {
					kind: NodeKind.CallExpr,
					line: cv.line,
					column: cv.column,
					callee: elemArrayOrSet || elemIsStruct ? bindSym("_cborToStructArray") : bindSym("_cborToIntArray"),
					arguments: [getCall, witnessNode],
				};
				keyNodes.push(fname);
				valueNodes.push(arrCall);
				i = i + 1;
				continue;
			}

			// IF-ELSE not match (Raiser VM string-match bug, see memory).
			let arrHelper: Node = bindSym("cborToInt64Array");
			if (en == "string") arrHelper = bindSym("cborToStringArray");
			else if (en == "boolean") arrHelper = bindSym("cborToBooleanArray");
			else if (en == "number" || en == "float64") arrHelper = bindSym("cborToNumberArray");
			else if (en == "float32") arrHelper = bindSym("cborToFloat32Array");
			else if (en == "int8") arrHelper = bindSym("cborToInt8Array");
			else if (en == "int16") arrHelper = bindSym("cborToInt16Array");
			else if (en == "int32") arrHelper = bindSym("cborToInt32Array");
			else if (en == "uint8") arrHelper = bindSym("cborToUint8Array");
			else if (en == "uint16") arrHelper = bindSym("cborToUint16Array");
			else if (en == "uint32") arrHelper = bindSym("cborToUint32Array");
			const arrFieldAccess: Node = {
				kind: NodeKind.CallExpr,
				line: cv.line,
				column: cv.column,
				callee: arrHelper,
				arguments: [getCall],
			};
			keyNodes.push(fname);
			valueNodes.push(arrFieldAccess);
			i = i + 1;
			continue;
		}

		// Literal-typed field (e.g. `kind: "circle"`, `ok: true`). Bridge
		// emits StringLiteral/BooleanLiteral nodes for these. Decoded value
		// MUST equal the literal — emit the literal directly, ignore cv.
		// Mirrors JSON decode Bug A fix.
		if (ftype.kind == NodeKind.StringLiteral) {
			keyNodes.push(fname);
			valueNodes.push(ftype);
			i = i + 1;
			continue;
		}
		if (ftype.kind == NodeKind.BooleanLiteral) {
			keyNodes.push(fname);
			valueNodes.push({ kind: NodeKind.BooleanLiteral, line: cv.line, column: cv.column, boolValue: ftype.boolValue });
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
				ords.push({ kind: NodeKind.NumberLiteral, line: cv.line, column: cv.column, value: ov as int64, isFloat: false, intVal: ov as int64, outOfRangeText: "", isBitPattern: false });
				names.push({ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: ftype.enumMembers[mi] });
			}
			keyNodes.push(fname);
			valueNodes.push({
				kind: NodeKind.TypeAssertion, line: cv.line, column: cv.column, asType: ftype.enumName,
				asExpr: {
					kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
					callee: bindSym("_cborEnumOrd"),
					arguments: [
						rootValue ? cv : { kind: NodeKind.CallExpr, line: cv.line, column: cv.column, callee: bindSym("getDynamicField"), arguments: [cv, { kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: fname }] },
						{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: ords },
						{ kind: NodeKind.ArrayLiteral, line: cv.line, column: cv.column, elements: names },
					],
				},
			});
			i = i + 1;
			continue;
		}
		// Atomic field — Identifier with `.name` from mapTypeToAst's
		// atomicTypeName. Anything else is rejected.
		if (ftype.kind != NodeKind.Identifier) {
			error("cborValueToStruct: union fields not supported in V1; field '" + fname + "'", witness);
		}
		const a = pickAtomicAccessor(ftype.name);
		const fieldAccess: Node = {
			kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
			callee: a.methodName == "asString" ? bindSym("asString")
				: (a.methodName == "asBoolean" ? bindSym("asBoolean")
				: (a.methodName == "asNumber" ? bindSym("asNumber") : bindSym("asInt64"))),
			arguments: [rootValue ? cv : {
				kind: NodeKind.CallExpr, line: cv.line, column: cv.column,
				callee: bindSym("getDynamicField"),
				arguments: [
					cv,
					{ kind: NodeKind.StringLiteral, line: cv.line, column: cv.column, value: fname },
				],
			}],
		};
		const finalAccess: Node = a.needsCast
			? { kind: NodeKind.TypeAssertion, line: cv.line, column: cv.column, asExpr: fieldAccess, asType: a.castType }
			: fieldAccess;
		keyNodes.push(fname);
		valueNodes.push(finalAccess);
		i = i + 1;
	}

	if (rootValue) return valueNodes[0];
	return {
		kind: NodeKind.ObjectLiteral,
		line: cv.line,
		column: cv.column,
		keys: keyNodes,
		properties: valueNodes,
		keyLocations: [],
	};
}
