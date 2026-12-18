// src/compiler/meta/bridge.ms
//
// AST Node ↔ Raiser VM RaiserValue serialization bridge.
//
// Macros run in the Raiser VM, which only knows primitives, arrays, and heap
// objects — not Node structs. This module bridges the two worlds:
//
//   nodeToValue:  Node    → RaiserValue (heap Object with named fields)
//   valueToNode:  RaiserValue → Node    (deserialize back)
//
// Used by:
//   - src/compiler/comptime.ms — @comptime block evaluation
//   - src/compiler/meta/expand.ms — (future) macro expansion pass
//
// Macro authors never call these directly. The compiler invokes them at the
// VM boundary when serializing macro inputs and deserializing macro outputs.
//
// Why serialize at all? The Raiser VM is intentionally DRC-free with its own
// memory model. Adding a NodeRef variant to RaiserValue would force lifetime
// tracking through the VM heaps. Serialization keeps the VM pure.

import {
	Node, NodeKind, SourceLocation, makeLoc, createNode, createNodeAt, DeclKind, ExternKind,
	// Type system (for mapTypeToAst — Phase A1 SERIALIZE)
	Type, TypeKind, TypeFlag, CallingConvention,
	// Symbol — Day 9 SERIALIZE: surface name + kind to macro VM
	Symbol, SymbolKind, SymbolState, NodeFlag, noFieldDecorators,
	// Literals
	NumberLiteralData, StringLiteralData, BooleanLiteralData,
	BigIntLiteralData, RegexLiteralData,
	// Expressions
	IdentifierData, BinaryExprData, UnaryExprData, UpdateExprData,
	CallExprData, MemberExprData, ArrayAccessData,
	ObjectLiteralData, ArrayLiteralData,
	ArrowFunctionData, FunctionExprData, TypeAssertionData,
	ConditionalExprData, SpreadExprData, NewExprData,
	TryExprData, MatchExprData, MatchCaseData,
	AwaitExprData, YieldExprData, MoveExprData, OutExprData, SizeofExprData,
	HiddenDerefData, HiddenStdConvData, QuoteExprData, ComptimeBlockData,
	// Patterns
	ArrayPatternData, ObjectPatternData, ObjectPatternPropData, DestructuringDeclData,
	// Statements
	ExprStmtData, ReturnStmtData, ThrowStmtData, DeferStmtData,
	VariableDeclData, IfStmtData, WhileStmtData, DoWhileStmtData,
	ForStmtData, ForOfStmtData, ForInStmtData,
	BlockStmtData, FunctionDeclData,
	SwitchStmtData, SwitchCaseData, MatchStmtData,
	TryCatchStmtData, BreakStmtData, ContinueStmtData, UnreachableStmtData,
	TestDeclData, AssertStmtData,
	// Declarations
	ImportDeclData, ExportDeclData, TypeAliasDeclData, EnumDeclData,
	InterfaceDeclData, ClassDeclData, ActorDeclData, PropertyDeclData,
	MethodDeclData, ConstructorDeclData,
	ExternDeclData, MacroDeclData, DecoratedDeclData,
	MacroInvocationData, TypeAnnotationData,
	ProgramData,
	// Type AST data shapes — Day 8 nodeToValue dispatch for synthesized type nodes
	TypeObjectData, TypeArrayData, TypeUnionData, TypeIntersectionData, TypeGenericData, TypeFunctionData,
	// SERIALIZE A2 — macro multi-decl emission
	SpliceManyData,
	// JSX (compile-time only — needs round-trip through macro VM)
	JSXElementData, JSXFragmentData, JSXTextData, JSXExpressionContainerData, JSXAttributeData, JSXSpreadAttributeData, ComputedPropertyData, SatisfiesExprData, BuiltinKind, backEdges, strongNodes } from "../../ast/node";
import { Token, TokenKind, createToken } from "../../lexer/token";
import { holdType, actorHandleIndex, instantiateGenericBody, isMaybeType, genericParamsOf, nullType, voidType, unwrapRefBase, skipModifier, peelToRepr, unwrapMaybeType, isFloatType, numberLiteralBase, typedArrayElement, hasGenericParams, isUnresolvedType } from "../../checker/types";
import { isUnsignedIntegerType } from "../../checker/compat";
import { adaptedValueOf } from "../../checker/fit";
import { hasFlag, isTypeSymbol, SymbolFlag, overloadWinner, holdSymbol } from "../../checker/symbol";
import { monoConcreteTypeName } from "../../monomorphize/clone";
import { forEachChild } from "../../ast/visitor";
import { parseSource } from "../../parser/statements/validation";
import { FieldSink, nodeFields, nodeKindName } from "../../ast/fieldspec";
import { int64Bits } from "../../utils/stdBackport";
import { parseIntegerLiteral, parseNumberLiteral } from "../../utils/string";
import {
	RaiserValueKind, RaiserValue,
	RaiserObjectHeap, RaiserArrayHeap, handleIndex,
	heapArrayGet, heapArrayLen, raiserInt, raiserFloat, raiserBool, raiserNil, raiserObject, raiserArray,
	heapAllocObject, heapAllocArray, heapArrayPush, heapStringText, heapAllocStoredString, heapBigIntText,
	createStructHeap, createArrayHeap, heapObjectFieldNameAt, heapObjectFieldCount, heapObjectFieldValueAt
} from "../../raiser/value";
import { bigToString } from "../../raiser/bigint";
import { allocWireObject, wireGet, wireSet, WIRE_LOC, WIRE_SYMBOL } from "../../raiser/wire";
import { createDefineTable } from "../defines";
import { MetaHandles } from "../../checker/dispatchRegistry";
import { CheckerContext } from "../../checker/context";

// ===== Synthetic location/token helpers =====

export function synthToken(loc: SourceLocation): Token {
	return createToken(TokenKind.Ident, "", loc.line);
}

export function mkNumber(val: number, loc: SourceLocation): Node {
	return createNode(NodeKind.NumberLiteral, { value: val, isFloat: val % 1 != 0, intVal: val as int64 }, synthToken(loc));
}

function mkInt(val: int64, loc: SourceLocation): Node {
	return createNode(NodeKind.NumberLiteral, { value: val as number, isFloat: false, intVal: val }, synthToken(loc));
}

function mkUnsigned(bits: int64, loc: SourceLocation): Node {
	return createNode(NodeKind.NumberLiteral, { value: (bits as uint64) as number, isFloat: false, intVal: bits }, synthToken(loc));
}

function mkFloat(val: number, loc: SourceLocation): Node {
	return createNode(NodeKind.NumberLiteral, { value: val, isFloat: true, intVal: 0 }, synthToken(loc));
}

function materialType(t: Type | null): Type | null {
	const bare = skipModifier(t);
	if (bare == null) return null;
	return peelToRepr(unwrapRefBase(isMaybeType(bare) ? unwrapMaybeType(bare) : bare));
}

function intValueToNode(bits: int64, t: Type | null, loc: SourceLocation): Node {
	const slot = materialType(t);
	if (slot == null) return mkInt(bits, loc);
	if (isFloatType(slot) || slot.kind == TypeKind.Number) return mkFloat(bits as number, loc);
	return isUnsignedIntegerType(slot) ? mkUnsigned(bits, loc) : mkInt(bits, loc);
}

function elementTypeOf(t: Type | null): Type | null {
	const slot = materialType(t);
	return slot != null && (slot.kind == TypeKind.Array || slot.kind == TypeKind.SizedArray) ? slot.typeReturn : null;
}

export function mkString(val: string, loc: SourceLocation): Node {
	return createNode(NodeKind.StringLiteral, { value: val }, synthToken(loc));
}

function mkBigInt(text: string, loc: SourceLocation): Node {
	const negative = text.startsWith("-");
	const literal = createNode(NodeKind.BigIntLiteral, { bigintValue: (negative ? text.slice(1, text.length) : text) + "n" }, synthToken(loc));
	return negative ? createNode(NodeKind.UnaryExpr, { unaryOp: "-", operand: literal }, synthToken(loc)) : literal;
}

export function mkBool(val: boolean, loc: SourceLocation): Node {
	return createNode(NodeKind.BooleanLiteral, { boolValue: val }, synthToken(loc));
}

export function mkNull(loc: SourceLocation): Node {
	return createNode(NodeKind.NullLiteral, { nullPlaceholder: true }, synthToken(loc));
}

// ===== mapTypeToAst — Type → Node tree =====
//

// Map a primitive TypeKind to its source-spelling name. Returns "" for non-primitive.
function atomicTypeName(t: Type): string {
	return match (t.kind) {
		TypeKind.String  => "string",
		TypeKind.Number  => "number",
		TypeKind.Boolean => "boolean",
		TypeKind.Void    => "void",
		TypeKind.Char    => "char",
		TypeKind.Null    => "null",
		TypeKind.Never   => "never",
		TypeKind.Int8    => "int8",
		TypeKind.Int16   => "int16",
		TypeKind.Int32   => "int32",
		TypeKind.Int64   => "int64",
		TypeKind.Uint8   => "uint8",
		TypeKind.Uint16  => "uint16",
  		TypeKind.Uint32  => "uint32",
  		TypeKind.Uint64  => "uint64",
  		TypeKind.BigInt  => "bigint",
		TypeKind.Float32 => "float32",
		TypeKind.Float64 => "float64",
		TypeKind.CString => "cstring",
		TypeKind.Unknown => "unknown",
		TypeKind.NonPrimitive => "object",
		TypeKind.Error   => "<error>",
		_ => "",
	};
}

// Build an atomic type node (NodeKind.Identifier with name).
// Reuses Identifier for type leaf nodes — see node.ms:355 comment.
function atomicTypeNode(name: string, loc: SourceLocation): Node {
	return createNodeAt(NodeKind.Identifier, { name }, loc);
}

// Recurse mapTypeToAst across an array of Types. Single chokepoint for child-type
// expansion — threads the visited stack so cycles are detected uniformly.
function mapTypes(types: readonly Unowned<Type>[], loc: SourceLocation, visited: Type[], impl: boolean): Node[] {
	const out: Node[] = [];
	for (const t of types) {
		out.push(mapTypeToAstWith(t, loc, visited, impl, !impl));
	}
	return out;
}

// Pick t.typeName when set, else the kind-specific fallback sentinel.
function nameOrDefault(t: Type, fallback: string): string {
	return t.typeName != "" ? t.typeName : fallback;
}

// Cycle detection — linear scan over the visiting stack (typically <10 deep).
// Reference identity: same Type instance, not structural equality.
function isVisiting(visited: Type[], t: Type): boolean {
	for (const v of visited) {
		if (v == t) return true;
	}
	return false;
}

function cyclePlaceholderName(t: Type, impl: boolean): string {
	if (isMaybeType(t) || (impl && t.kind == TypeKind.Alias)) return "";
	return t.typeName;
}

function cycleBrokenByNamedType(visited: Type[], t: Type, impl: boolean): boolean {
	let inside = false;
	for (const v of visited) {
		if (v == t) inside = true;
		else if (inside && cyclePlaceholderName(v, impl) != "") return true;
	}
	return false;
}

function collectFieldDecorators(t: Type): Node[][] {
	const out: Node[][] = [];
	for (let i = 0; i < t.typeNames.length; i = i + 1) out.push([]);
	if (t.sym == null) return out;
	const decl = t.sym.declNode;
	if (decl != null && (decl.kind == NodeKind.StructDecl || decl.kind == NodeKind.InterfaceDecl)) {
		const d = decl.data as InterfaceDeclData;
		for (let j = 0; j < t.typeNames.length; j = j + 1) {
			for (let k = 0; k < d.interfaceFields.length; k = k + 1) {
				if (d.interfaceFields[k] == t.typeNames[j]) {
					out[j] = d.interfaceFieldDecorators[k];
					break;
				}
			}
		}
		return out;
	}
	for (let j = 0; j < t.typeNames.length; j = j + 1) {
		for (let k = 0; k < t.sym.fieldDecoratorNames.length; k = k + 1) {
			if (t.sym.fieldDecoratorNames[k] == t.typeNames[j]) {
				out[j] = strongNodes(t.sym.fieldDecorators[k]);
				break;
			}
		}
	}
	return out;
}

// Build a TypeObject node for a Struct (interface / class / struct) Type.
// Reads parallel arrays t.typeNames (field names) + t.typeChildren (field types).
// Decorators (V2): per-field decorator nodes come from the class Symbol;
// a type without one (interface, anon struct) gets empty arrays.
function structToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	if (t.sym != null && hasFlag(t.sym, SymbolFlag.Forward)) return atomicTypeNode(t.typeName, loc);
	const handle = actorHandleIndex(t);
	const node = createNodeAt(NodeKind.TypeObject, {
		typExprFieldNames: handle >= 0 ? [t.typeNames[handle]] : t.typeNames,
		typExprFieldTypes: mapTypes(handle >= 0 ? [t.typeChildren[handle]] : t.typeChildren, loc, visited, impl),
		typExprIndexKey: null as unknown as Node,
		typExprIndexValue: null as unknown as Node,
		typExprFieldDecorators: handle >= 0 ? noFieldDecorators(1) : collectFieldDecorators(t),
		typExprTypeName: t.typeName,
		typExprOptionalFields: handle >= 0 || t.optionalFields == null ? [] as string[] : t.optionalFields,
	}, loc);
	if (t.sym != null) {
		node.resolvedSym = t.sym;
		node.flags = node.flags.incl(NodeFlag.BoundSym);
	}
	return node;
}

// Build a TypeArray node for Array<T> / SizedArray<T,N> / Span<T>.
// Size encoding: SizedArray reads t.typeValue. Array and Span emit -1
// (unsized sentinel — see node.ms:357). Array vs Span distinction is
// intentionally lost in the AST per plan.
function arrayToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	const size: number = t.kind == TypeKind.SizedArray
		? t.typeValue as number
		: -1;
	return createNodeAt(NodeKind.TypeArray, {
		typExprElement: mapTypeToAstWith(t.typeReturn, loc, visited, impl, !impl),
		typExprSize: size,
	}, loc);
}

function functionToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	const names: string[] = [];
	for (const n of t.typeNames) names.push(n);
	return createNodeAt(NodeKind.TypeFunction, {
		typExprParams: mapTypes(t.typeChildren, loc, visited, impl),
		typExprReturn: t.typeReturn != null
			? mapTypeToAstWith(t.typeReturn, loc, visited, impl, !impl)
			: mapTypeToAstWith(voidType(), loc, visited, impl, !impl),
		typExprParamNames: names,
	}, loc);
}

function setToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	return createNodeAt(NodeKind.TypeGeneric, {
		typExprBase: atomicTypeNode("BitSet", loc),
		typExprArgs: [mapTypeToAstWith(t.typeReturn, loc, visited, impl, !impl)],
	}, loc);
}

function enumToAst(t: Type, loc: SourceLocation): Node {
	const enumValues: number[] = [];
	for (const member of t.typeChildren) enumValues.push(member.typeValue);
	return createNodeAt(NodeKind.EnumDecl, {
		enumName: t.typeName,
		enumMembers: t.typeNames,
		enumValues,
		nameLocation: loc,
		memberLocations: [], enumInits: [] as Node[],
	}, loc);
}

function enumLiteralToAst(t: Type, loc: SourceLocation): Node {
	const member = t.typeNames != null && t.typeNames.length > 0 ? t.typeNames[0] : "";
	return createNodeAt(NodeKind.MemberExpr, {
		object: atomicTypeNode(nameOrDefault(t, ""), loc),
		property: member,
		isOptional: false,
	}, loc);
}

function tupleToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	return createNodeAt(NodeKind.TypeGeneric, {
		typExprBase: atomicTypeNode("tuple", loc),
		typExprArgs: mapTypes(t.typeChildren, loc, visited, impl),
	}, loc);
}

function genericToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	return createNodeAt(NodeKind.TypeGeneric, {
		typExprBase: atomicTypeNode(nameOrDefault(t, "<anon-generic>"), loc),
		typExprArgs: mapTypes(t.typeChildren, loc, visited, impl),
	}, loc);
}

function genericInstanceToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	if (impl || (t.typeExtra != null && t.typeExtra.kind == TypeKind.Union)) {
		if (t.typeReturn == null) instantiateGenericBody(t, genericParamsOf(t));
		if (t.typeReturn != null) return mapTypeToAstWith(t.typeReturn, loc, visited, impl);
		if (impl) throw new Error(`getTypeImpl: no concrete generic body for '${t.typeName}'`);
	}
	return genericToAst(t, loc, visited, impl);
}

// Build a TypeUnion node for `A | B | C` types. typeChildren holds the variant
// types after the checker's flatten + dedup pass (see createUnion in types.ms).
//
// V3: surface discriminator metadata when checker pre-stored it
// in t.typeNames + t.typeExtra. Two populate paths:
//   1. match-type DUs (`type V = match (k: K) { ... }`) — populated by
//      resolveDiscriminatedUnion in resolvePass.ms
//   2. Result<T,E> / Option<T> — peeled by genericInstanceToAst (above) which
//      calls unionToAst on the substituted underlying Union
// TS-style DUs (`{kind:"a"} | {kind:"b"}`) have at most disc field name (no
// variant keys) — codecs walk variants directly to enumerate disc values.
// See checker/types.ms isDiscriminatedUnion.
// Maybe<T> is the checker's INTERNAL carrier for `T | null` — macros must see
// the surface union the user wrote, not {value, present}. Leaking the carrier
// made codec macros treat nullable fields as nested structs and emit garbage C.
// The literal is contextually typed by the formal, like unionToAst below.
function maybeToUnionAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	return createNodeAt(NodeKind.TypeUnion, {
		typExprMembers: [
			mapTypeToAstWith(t.typeReturn, loc, visited, impl, !impl),
			mapTypeToAstWith(nullType(), loc, visited, impl, !impl),
		],
		discFieldName: "",
		variantKeys: [],
		discKind: "",
	}, loc);
}

function unionToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	let discField: string = "";
	const variantKeys: string[] = [];
	let discKind: string = "";
	if (t.typeExtra != null && t.typeNames != null && t.typeNames.length > 0) {
		discField = t.typeNames[0];
		// typeNames[1+] hold the variant keys ("K.A","K.B" for enum disc;
		// "true","false" for boolean disc). Format kept verbatim — encode
		// macros decide how to render in target format.
		let i = 1;
		while (i < t.typeNames.length) {
			variantKeys.push(t.typeNames[i]);
			i = i + 1;
		}
		discKind = match (t.typeExtra.kind) {
			TypeKind.Boolean => "boolean",
			TypeKind.Enum => "enum",
			_ => "",
		};
	}
	return createNodeAt(NodeKind.TypeUnion, {
		typExprMembers: mapTypes(t.typeChildren, loc, visited, impl),
		discFieldName: discField,
		variantKeys,
		discKind,
	}, loc);
}

function numberLiteralTypeNode(t: Type, loc: SourceLocation): Node {
	const base = numberLiteralBase(t);
	if (isFloatType(base) || base.kind == TypeKind.Number) {
		const value = parseNumberLiteral(t.typeName);
		return createNodeAt(NodeKind.NumberLiteral, { value, isFloat: true, intVal: 0 }, loc);
	}
	const v = parseIntegerLiteral(t.typeName);
	return createNodeAt(NodeKind.NumberLiteral, { value: v as number, isFloat: false, intVal: v }, loc);
}

// Wrapper-style modifier name lookup: Ref<T>, Ptr<T>, Sink<T>, etc.
// All 7 modifier kinds store the inner type in t.typeReturn (uniform shape).
function modifierName(kind: TypeKind): string {
	return match (kind) {
		TypeKind.Ref      => "Ref",
		TypeKind.Ptr      => "Ptr",
		TypeKind.Borrow   => "Borrow",
		TypeKind.Sink     => "Sink",
		TypeKind.Lent     => "Lent",
		TypeKind.Var      => "Var",
		TypeKind.Distinct => "Distinct",
		_ => "<modifier>",
	};
}

// Build a TypeGeneric wrapper for ownership / pointer modifier types.
// Output shape: TypeGeneric(Identifier("Ref"), [innerType]). Codec macros can
// detect the modifier name via the base Identifier and walk the inner via args[0].
function modifierToAst(t: Type, loc: SourceLocation, visited: Type[], impl: boolean): Node {
	return createNodeAt(NodeKind.TypeGeneric, {
		typExprBase: atomicTypeNode(modifierName(t.kind), loc),
		typExprArgs: [mapTypeToAstWith(t.typeReturn, loc, visited, impl, !impl)],
	}, loc);
}

function fallbackTypeName(t: Type, loc: SourceLocation): Node {
	return atomicTypeNode(nameOrDefault(t, "<unmapped-type>"), loc);
}

function isNamedNominalStruct(t: Type): boolean {
	return t.kind == TypeKind.Struct && !isMaybeType(t) && t.sym != null && t.typeName != "";
}

function isAskedTypeBehindItsRef(visited: Type[], t: Type): boolean {
	return visited.length == 1 && visited[0].kind == TypeKind.Ref && visited[0].typeReturn == t;
}

// Internal dispatch — threads the `visited` stack for cycle detection.
// Aliases peel transparently. Already-visiting Types emit a name-only Identifier
// to break the cycle (e.g., `Tree { children: Tree[] }` → outer Tree expands,
// inner reference back to Tree hits the visited check and emits Identifier("Tree")).
function mapTypeToAstWith(t: Type | null, loc: SourceLocation, visited: Type[], impl: boolean, allowRecursion: boolean = true): Node {
	if (t == null) {
		if (impl) throw new Error(`getTypeImpl: missing child type at ${loc.line}:${loc.column}`);
		return atomicTypeNode("<null>", loc);
	}

	const atomicName = atomicTypeName(t);
	if (atomicName != "") {
		const result = atomicTypeNode(atomicName, loc);
		result.nodeType = t;
		return result;
	}

	// A shape unfolds only the type it was asked about: a named struct met inside
	// another shape is its name, and a macro asks getTypeImpl of that node to unfold it.
	if (visited.length > 0 && isNamedNominalStruct(t) && !isAskedTypeBehindItsRef(visited, t)) {
		const named = namedTypeNode(t.typeName, t.sym, loc);
		named.nodeType = t;
		return named;
	}

	// Cycle break — emit name placeholder and stop descending.
	// Pre-push check so Alias peel below also benefits (e.g., `type X = X`).
	if (isVisiting(visited, t)) {
		const placeholder = cyclePlaceholderName(t, impl);
		if (placeholder != "" || !cycleBrokenByNamedType(visited, t, impl)) {
			if (placeholder == "" && impl) throw new Error(`getTypeImpl: unnamed or alias type cycle (${t.kind.toString()})`);
			const result = namedTypeNode(placeholder != "" ? placeholder : "<cycle>", placeholder != "" ? t.sym : null, loc);
			result.nodeType = t;
			return result;
		}
	}

	visited.push(t);
	const result: Node = match (t.kind) {
		TypeKind.Alias => t.typeReturn != null
			? mapTypeToAstWith(t.typeReturn, loc, visited, impl, allowRecursion)
			: fallbackTypeName(t, loc),
		// Maybe<T> is the checker's INTERNAL carrier for `T | null` — macros
		// must see the surface union the user wrote, not {value, present}.
		// Leaking the carrier made codec macros treat nullable fields as
		// nested structs and emit garbage C (bug: JSON.parse<T> with a
		// `string | null` field).
		TypeKind.Struct when (isMaybeType(t) && t.typeReturn != null) => maybeToUnionAst(t, loc, visited, impl),
		TypeKind.Struct => structToAst(t, loc, visited, impl),
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Span => arrayToAst(t, loc, visited, impl),
		TypeKind.Set => setToAst(t, loc, visited, impl),
		TypeKind.Enum => enumToAst(t, loc),
		TypeKind.Tuple => tupleToAst(t, loc, visited, impl),
		TypeKind.GenericInstance when (impl && !allowRecursion) => genericToAst(t, loc, visited, impl),
		TypeKind.GenericInstance => genericInstanceToAst(t, loc, visited, impl),
		TypeKind.GenericParam => atomicTypeNode(nameOrDefault(t, "T"), loc),
		TypeKind.Union => unionToAst(t, loc, visited, impl),
		// Literal types — emit as their literal Node kind so consumers can
		// distinguish a literal value from a type-name Identifier. Without
		// this, `kind: "circle"` (StringLiteral type with typeName="circle")
		// became `Identifier(name="circle")`, indistinguishable from a user-
		// defined type alias named `circle`. Consumers like JSON encode then
		// fell through to the int-cast jsonInt branch, generating bad C
		// (cast msString → int64). See bug028 for the regression test.
		TypeKind.StringLiteral => createNodeAt(NodeKind.StringLiteral, { value: nameOrDefault(t, "") }, loc),
		TypeKind.BooleanLiteral => createNodeAt(NodeKind.BooleanLiteral, { boolValue: nameOrDefault(t, "") == "true" }, loc),
		TypeKind.NumberLiteral => numberLiteralTypeNode(t, loc),
		TypeKind.EnumLiteral => enumLiteralToAst(t, loc),
		TypeKind.Ref | TypeKind.Ptr | TypeKind.Borrow | TypeKind.Sink | TypeKind.Lent | TypeKind.Var | TypeKind.Distinct
			=> modifierToAst(t, loc, visited, impl),
		TypeKind.Function => functionToAst(t, loc, visited, impl),
		_ => fallbackTypeName(t, loc),
	};
	visited.pop();
	result.nodeType = t;
	return result;
}

// Public entry — Type → Node tree.
//
export function mapTypeToAst(t: Type | null, loc: SourceLocation, impl: boolean = false): Node {
	return mapTypeToAstWith(t, loc, [], impl);
}

function namedTypeNode(name: string, sym: Symbol | null, loc: SourceLocation): Node {
	const n = atomicTypeNode(name, loc);
	if (sym != null) {
		n.resolvedSym = sym;
		n.flags = n.flags.incl(NodeFlag.BoundSym);
	}
	return n;
}

function isClassLike(sym: Symbol | null): boolean {
	return sym != null && (sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Actor);
}

function isImplicitRef(inner: Type): boolean {
	if (inner.kind == TypeKind.Array || inner.kind == TypeKind.Span) return true;
	if (inner.kind == TypeKind.GenericInstance) return inner.typeExtra != null && isClassLike(unwrapRefBase(inner.typeExtra).sym);
	return isClassLike(inner.sym);
}

export function fieldTypeNode(t: Type | null, loc: SourceLocation): Node {
	if (t == null) return atomicTypeNode("<null>", loc);
	if (t.kind == TypeKind.Ref && t.typeReturn != null && isImplicitRef(t.typeReturn)) return fieldTypeNode(t.typeReturn, loc);
	const atomicName = atomicTypeName(t);
	let result: Node;
	if (atomicName != "") {
		result = atomicTypeNode(atomicName, loc);
	} else if (t.kind == TypeKind.Struct && isMaybeType(t) && t.typeReturn != null) {
		result = createNodeAt(NodeKind.TypeUnion, {
			typExprMembers: [fieldTypeNode(t.typeReturn, loc), atomicTypeNode("null", loc)],
			discFieldName: "",
			variantKeys: [],
			discKind: "",
		}, loc);
	} else if (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray || t.kind == TypeKind.Span) {
		result = createNodeAt(NodeKind.TypeArray, {
			typExprElement: fieldTypeNode(t.typeReturn, loc),
			typExprSize: t.kind == TypeKind.SizedArray ? t.typeValue as number : -1,
		}, loc);
	} else if (t.kind == TypeKind.GenericInstance) {
		const base = t.typeExtra != null ? unwrapRefBase(t.typeExtra) : null;
		const args: Node[] = [];
		for (const a of t.typeChildren) args.push(fieldTypeNode(a, loc));
		result = createNodeAt(NodeKind.TypeGeneric, {
			typExprBase: namedTypeNode(t.typeName, base != null ? base.sym : null, loc),
			typExprArgs: args,
		}, loc);
	} else if (t.sym != null && isTypeSymbol(t.sym)) {
		result = namedTypeNode(t.typeName != "" ? t.typeName : t.sym.name, t.sym, loc);
	} else if ((t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr || t.kind == TypeKind.Borrow || t.kind == TypeKind.Sink
			|| t.kind == TypeKind.Lent || t.kind == TypeKind.Var || t.kind == TypeKind.Distinct) && t.typeReturn != null) {
		result = createNodeAt(NodeKind.TypeGeneric, {
			typExprBase: atomicTypeNode(modifierName(t.kind), loc),
			typExprArgs: [fieldTypeNode(t.typeReturn, loc)],
		}, loc);
	} else if (t.kind == TypeKind.Union) {
		const members: Node[] = [];
		for (const m of t.typeChildren) members.push(fieldTypeNode(m, loc));
		result = createNodeAt(NodeKind.TypeUnion, { typExprMembers: members, discFieldName: "", variantKeys: [], discKind: "" }, loc);
	} else {
		return mapTypeToAst(t, loc);
	}
	result.nodeType = t;
	return result;
}

function fieldTypeIn(shape: Type, name: string): Type | null {
	for (let i = 0; i < shape.typeNames.length && i < shape.typeChildren.length; i = i + 1) {
		if (shape.typeNames[i] == name) return shape.typeChildren[i];
	}
	return null;
}

export function attachFieldTypeNodes(impl: RaiserValue, decl: Node, shape: Type, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap): void {
	if (impl.kind != RaiserValueKind.Object) return;
	if (decl.kind == NodeKind.StructDecl || decl.kind == NodeKind.InterfaceDecl) {
		const nodes: Node[] = [];
		for (const name of (decl.data as InterfaceDeclData).interfaceFields) nodes.push(fieldTypeNode(fieldTypeIn(shape, name), decl.location));
		wireSet(arrHeap, objHeap, impl.intVal, "typeExprs", serializeNodes(nodes, objHeap, arrHeap, false));
		if (decl.baseExprs != null) {
			const bases: Node[] = [];
			for (const b of decl.baseExprs) bases.push(fieldTypeNode(b.nodeType, decl.location));
			wireSet(arrHeap, objHeap, impl.intVal, "baseExprs", serializeNodes(bases, objHeap, arrHeap, false));
		}
		return;
	}
	if (decl.kind != NodeKind.ClassDecl) return;
	const body = wireGet(arrHeap, objHeap, impl.intVal, "classBody");
	if (body.kind != RaiserValueKind.Array) return;
	for (let i = 0; i < heapArrayLen(arrHeap, body.intVal); i = i + 1) {
		const member = heapArrayGet(arrHeap, body.intVal, i);
		if (member.kind != RaiserValueKind.Object) continue;
		const kind = wireGet(arrHeap, objHeap, member.intVal, "kind");
		if (kind.kind != RaiserValueKind.Int || kind.intVal != NodeKind.PropertyDecl as int64) continue;
		const node = fieldTypeNode(fieldTypeIn(shape, readStr(objHeap, arrHeap, member.intVal, "propName")), decl.location);
		wireSet(arrHeap, objHeap, member.intVal, "typeExpr", builtNodeToValue(node, objHeap, arrHeap, false));
	}
}

// ===== Serialization helpers (write to RaiserValue) =====

function serializeNodes(nodes: Node[], objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, includeTypeAst: boolean = true): RaiserValue {
	const handle = heapAllocArray(arrHeap);
	for (const node of nodes) {
		const v = nodeToValue(node, objHeap, arrHeap, includeTypeAst);
		heapArrayPush(arrHeap, handle, v);
	}
	return raiserArray(handle);
}

function serializeStrings(strs: string[], arrHeap: RaiserArrayHeap): RaiserValue {
	const handle = heapAllocArray(arrHeap);
	for (const s of strs) {
		heapArrayPush(arrHeap, handle, heapAllocStoredString(arrHeap, s));
	}
	return raiserArray(handle);
}

function setNums(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, nums: number[]): void {
	const handle = heapAllocArray(arrHeap);
	for (const n of nums) heapArrayPush(arrHeap, handle, raiserFloat(n));
	wireSet(arrHeap, objHeap, h, name, raiserArray(handle));
}

function setStr(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, val: string): void {
	wireSet(arrHeap, objHeap, h, name, heapAllocStoredString(arrHeap, val));
}

function setBool(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, name: string, val: boolean): void {
	const v = raiserBool(val);
	wireSet(arrHeap, objHeap, h, name, v);
}

function setNode(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, child: Node | null, includeTypeAst: boolean = true): void {
	if (child == null) {
		// Represent null Node fields as RaiserValue.Nil — readNode handles this on the way back
		wireSet(arrHeap, objHeap, h, name, raiserNil());
		return;
	}
	const v = nodeToValue(child, objHeap, arrHeap, includeTypeAst);
	wireSet(arrHeap, objHeap, h, name, v);
}

function setNodes(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, children: Node[], includeTypeAst: boolean = true): void {
	const v = serializeNodes(children, objHeap, arrHeap, includeTypeAst);
	wireSet(arrHeap, objHeap, h, name, v);
}

// Parameter defaults are one slot per parameter, null where the parameter has none.
function setDefaults(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, defaults: Node[], includeTypeAst: boolean): void {
	const handle = heapAllocArray(arrHeap);
	for (const def of defaults) heapArrayPush(arrHeap, handle, def == null ? raiserNil() : nodeToValue(def, objHeap, arrHeap, includeTypeAst));
	wireSet(arrHeap, objHeap, h, name, raiserArray(handle));
}

function setStrs(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, strs: string[]): void {
	const v = serializeStrings(strs, arrHeap);
	wireSet(arrHeap, objHeap, h, name, v);
}

function locValue(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, l: SourceLocation | null): RaiserValue {
	if (l == null) return raiserNil();
	const lh = allocWireObject(objHeap, WIRE_LOC);
	wireSet(arrHeap, objHeap, lh, "line", raiserInt(l.line));
	wireSet(arrHeap, objHeap, lh, "column", raiserInt(l.column));
	wireSet(arrHeap, objHeap, lh, "endLine", raiserInt(l.endLine));
	wireSet(arrHeap, objHeap, lh, "endColumn", raiserInt(l.endColumn));
	return raiserObject(lh);
}

function setLoc(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, l: SourceLocation | null): void {
	if (l != null) wireSet(arrHeap, objHeap, h, name, locValue(objHeap, arrHeap, l));
}

function setLocs(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, locs: SourceLocation[] | null): void {
	if (locs == null) return;
	const outer = heapAllocArray(arrHeap);
	for (const l of locs) heapArrayPush(arrHeap, outer, locValue(objHeap, arrHeap, l));
	wireSet(arrHeap, objHeap, h, name, raiserArray(outer));
}

// V2 — serialize Node[][] as an array-of-arrays. Each inner array becomes a
// heap array containing serialized Node values; the outer array contains
// references to those inner arrays.
function setNodeArrays(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, arrays: Node[][]): void {
	const outerHandle = heapAllocArray(arrHeap);
	for (const inner of arrays) {
		const innerVal = serializeNodes(inner, objHeap, arrHeap);
		heapArrayPush(arrHeap, outerHandle, innerVal);
	}
	wireSet(arrHeap, objHeap, h, name, raiserArray(outerHandle));
}

// bindSym (NIM-REF CT-20): bake-time resolves a name in the macro's declaring module and registers the real
// Symbol in its compile's MetaHandles; the baked literal carries the index as `symHandle`, and valueToNode
// rebinds it through the table the VM's object heap holds. Baked handles count up from BAKED_HANDLE_BASE,
// so baking while an expansion runs (a getImpl reaching a body that calls another macro) is never cut by its release.
const BAKED_HANDLE_BASE: int32 = 1073741824;

// Keyed as the macro cache and the comptime engine key their compile: the graph's registry, else the context's own.
export function metaHandlesOf(ctx: CheckerContext): MetaHandles {
	return (ctx.moduleGraph != null ? ctx.moduleGraph.dispatchRegistry : ctx.dispatchRegistry).metaHandles;
}

// A heap no compile handed its table marshals into one of its own, which holds no baked handle.
export function heapHandles(objHeap: RaiserObjectHeap): MetaHandles {
	if (objHeap.host == null) objHeap.host = new MetaHandles();
	return objHeap.host as MetaHandles;
}

export function holdMetaHandles(objHeap: RaiserObjectHeap, handles: MetaHandles): void {
	objHeap.host = handles;
}

export function registerBoundSym(h: MetaHandles, sym: Symbol): number {
	h.boundSyms.push(sym);
	return h.boundSyms.length - 1;
}

export function registerBakedSym(h: MetaHandles, sym: Symbol): number {
	h.bakedSyms.push(sym);
	return BAKED_HANDLE_BASE + h.bakedSyms.length - 1;
}

export function boundSymAt(h: MetaHandles, index: int32): Symbol | null {
	if (index >= BAKED_HANDLE_BASE) {
		const baked = index - BAKED_HANDLE_BASE;
		if (baked >= h.bakedSyms.length) throw new Error(`internal: baked symbol handle ${baked} is not in this compile's bindSym table (${h.bakedSyms.length} baked): the macro was baked under another compile's registry`);
		return h.bakedSyms[baked];
	}
	if (index < 0 || index >= h.boundSyms.length) return null;
	return h.boundSyms[index];
}

export function registerBoundType(h: MetaHandles, t: Type): number {
	h.boundTypes.push(t);
	return h.boundTypes.length - 1;
}

export function registerBakedType(h: MetaHandles, t: Type): number {
	h.bakedTypes.push(t);
	return BAKED_HANDLE_BASE + h.bakedTypes.length - 1;
}

export interface BoundMark {
	syms: int32;
	types: int32;
}

export function boundMark(h: MetaHandles): BoundMark {
	return { syms: h.boundSyms.length, types: h.boundTypes.length };
}

export function releaseBound(h: MetaHandles, mark: BoundMark): void {
	h.boundSyms.shrink(mark.syms);
	h.boundTypes.shrink(mark.types);
}

export function boundHandleCount(h: MetaHandles): int32 {
	return h.boundSyms.length + h.boundTypes.length;
}

export function boundTypeAt(h: MetaHandles, index: int32): Type | null {
	if (index >= BAKED_HANDLE_BASE) {
		const baked = index - BAKED_HANDLE_BASE;
		if (baked >= h.bakedTypes.length) throw new Error(`internal: baked type handle ${baked} is not in this compile's bindSym table (${h.bakedTypes.length} baked): the macro was baked under another compile's registry`);
		return h.bakedTypes[baked];
	}
	if (index < 0 || index >= h.boundTypes.length) return null;
	return h.boundTypes[index];
}

export function boundSymOfObject(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): Symbol | null {
	const sh = wireGet(arrHeap, objHeap, handle, "symHandle");
	if (sh.kind == RaiserValueKind.Int) return boundSymAt(heapHandles(objHeap), sh.intVal as int32);
	if (sh.kind == RaiserValueKind.Float) return boundSymAt(heapHandles(objHeap), sh.floatVal as int32);
	return null;
}

export function boundTypeOfObject(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): Type | null {
	const th = wireGet(arrHeap, objHeap, handle, "typeHandle");
	if (th.kind == RaiserValueKind.Int) return boundTypeAt(heapHandles(objHeap), th.intVal as int32);
	if (th.kind == RaiserValueKind.Float) return boundTypeAt(heapHandles(objHeap), th.floatVal as int32);
	return null;
}

function calleeSymOf(call: Node, d: CallExprData): Symbol | null {
	if (call.resolvedSym == null) return null;
	const winner = overloadWinner(call.resolvedSym, d.resolvedOverloadIdx);
	if (stripMacroArgWrappers(d.callee).kind == NodeKind.MemberExpr) return winner.symbolKind == SymbolKind.Function ? winner : null;
	return winner != call.resolvedSym ? winner : null;
}

// `declNode` skipped to avoid Symbol↔Node cycle; reach it via getImpl.
function symbolToValue(sym: Symbol, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap): RaiserValue {
	const handle = allocWireObject(objHeap, WIRE_SYMBOL);
	setStr(objHeap, arrHeap, handle, "name", sym.name);
	wireSet(arrHeap, objHeap, handle, "symbolKind", raiserInt(sym.symbolKind as int64));
	setStr(objHeap, arrHeap, handle, "modulePath", sym.modulePath);
	wireSet(arrHeap, objHeap, handle, "builtinKind", raiserInt(sym.builtinKind as int64));
	wireSet(arrHeap, objHeap, handle, "itemModule", raiserInt(sym.itemModule as int64));
	wireSet(arrHeap, objHeap, handle, "item", raiserInt(sym.item as int64));
	if (sym.instantiatedFrom != null && sym.instantiatedFrom != sym) {
		wireSet(arrHeap, objHeap, handle, "instantiatedFrom", symbolToValue(sym.instantiatedFrom, objHeap, arrHeap));
	}
	return raiserObject(handle);
}

function setTypeFields(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, handle: int64, t: Type, loc: SourceLocation, includeTypeAst: boolean): void {
	wireSet(arrHeap, objHeap, handle, "typeHandle", raiserInt(registerBoundType(heapHandles(objHeap), t) as int64));
	if (includeTypeAst) {
		wireSet(arrHeap, objHeap, handle, "nodeType", builtNodeToValue(mapTypeToAst(t, loc), objHeap, arrHeap, false));
	}
}

// ===== nodeToValue: AST Node → RaiserValue =====
//
// MAINTENANCE: nodeToValue and readNodeFromObject (further down) are paired.
// Each NodeKind case here MUST have a matching case in readNodeFromObject that
// reads back the SAME field names. When adding/removing fields in NodeData,
// update BOTH dispatchers, or round-trip serialization will silently corrupt nodes.
//

// Strip checker-inserted wrappers (HiddenDeref/HiddenAddr/HiddenStdConv/
// HiddenSubConv, the arity adapter's thunk) so a macro sees the source-form AST,
// not the C-codegen details (auto-deref of class pointers, implicit numeric casts).
export function stripMacroArgWrappers(node: Node): Node {
	let n = node;
	while (n != null) {
		if ((n.kind == NodeKind.HiddenDeref && !n.flags.has(NodeFlag.ExplicitDeref)) || n.kind == NodeKind.HiddenAddr) {
			n = (n.data as HiddenDerefData).expr;
		} else if (adaptedValueOf(n) != null) {
			n = adaptedValueOf(n)!;
		} else if (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv) {
			n = (n.data as HiddenStdConvData).convExpr;
		} else {
			break;
		}
	}
	return n;
}

let _marshalsBuilt = false;

export function builtNodeToValue(node: Node, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, includeTypeAst: boolean = true): RaiserValue {
	const outer = _marshalsBuilt;
	_marshalsBuilt = true;
	const v = nodeToValue(node, objHeap, arrHeap, includeTypeAst);
	_marshalsBuilt = outer;
	return v;
}

function carriesWrittenTypeAst(node: Node): boolean {
	if (node.kind == NodeKind.JSXElement || node.kind == NodeKind.CallExpr || node.kind == NodeKind.NewExpr) return false;
	if (node.typeExpr != null && node.typeExpr.flags.has(NodeFlag.BoundSym)) return false;
	if (node.typeExprs != null) {
		for (const operand of node.typeExprs) {
			if (operand != null && operand.flags.has(NodeFlag.BoundSym)) return false;
		}
	}
	return true;
}

export function nodeToValue(nodeIn: Node, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, includeTypeAst: boolean = true): RaiserValue {
	const node = stripMacroArgWrappers(nodeIn);
	const handle = heapAllocObject(objHeap);
	// Common fields: kind, line, column, endLine, endColumn
	const kindVal = raiserInt(node.kind as int64);
	wireSet(arrHeap, objHeap, handle, "kind", kindVal);
	const lineVal = raiserInt(node.location.line);
	wireSet(arrHeap, objHeap, handle, "line", lineVal);
	const colVal = raiserInt(node.location.column);
	wireSet(arrHeap, objHeap, handle, "column", colVal);
	wireSet(arrHeap, objHeap, handle, "endLine", raiserInt(node.location.endLine));
	wireSet(arrHeap, objHeap, handle, "endColumn", raiserInt(node.location.endColumn));
	if (!_marshalsBuilt && !node.flags.has(NodeFlag.FromTemplate)) wireSet(arrHeap, objHeap, handle, "argOrigin", raiserInt(1));
	const syntaxFlags = node.flags.intersection(PARSER_NODE_FLAGS);
	if (!syntaxFlags.isEmpty()) wireSet(arrHeap, objHeap, handle, "flags", raiserInt((syntaxFlags as uint64) as int64));
	if (node.flags.has(NodeFlag.WhenRaiser)) setBool(arrHeap, objHeap, handle, "whenRaiser", true);
	if (node.resolvedSym != null && declaresLocal(node)) {
		wireSet(arrHeap, objHeap, handle, "declSymHandle", raiserInt(registerBoundSym(heapHandles(objHeap), node.resolvedSym) as int64));
	}
	if (node.genericDefaults != null) {
		const defaults: Node[] = [];
		for (const annotation of node.genericDefaults) {
			defaults.push(annotation != null ? annotation : null as unknown as Node);
		}
		setDefaults(objHeap, arrHeap, handle, "genericDefaults", defaults, includeTypeAst);
	}
	if (node.paramSyms != null) {
		const ph = heapAllocArray(arrHeap);
		for (const p of node.paramSyms) heapArrayPush(arrHeap, ph, raiserInt(registerBoundSym(heapHandles(objHeap), p) as int64));
		wireSet(arrHeap, objHeap, handle, "paramSymHandles", raiserArray(ph));
	}
	setLocs(objHeap, arrHeap, handle, "paramLocations", node.paramLocations);
	if (carriesWrittenTypeAst(node)) {
		if (node.typeExpr != null) setNode(objHeap, arrHeap, handle, "typeAst", node.typeExpr, false);
		if (node.typeExprs != null) setDefaults(objHeap, arrHeap, handle, "typeAsts", node.typeExprs, false);
	}

	match (node.kind) {
		// === Literals ===
		NodeKind.NumberLiteral => {
			const d = node.data as NumberLiteralData;
			if (d.isFloat) {
				wireSet(arrHeap, objHeap, handle, "value", raiserFloat(d.value));
			} else {
				const bits = literalBits(d);
				const magnitudePast2p63 = bits < 0 && d.value > 0;
				wireSet(arrHeap, objHeap, handle, "value", magnitudePast2p63 ? raiserFloat(d.value) : raiserInt(bits));
				if (magnitudePast2p63) setBool(arrHeap, objHeap, handle, "isFloat", false);
				wireSet(arrHeap, objHeap, handle, "intVal", raiserInt(bits));
			}
			setBool(arrHeap, objHeap, handle, "isBitPattern", d.isBitPattern);
			setStr(objHeap, arrHeap, handle, "outOfRangeText", d.outOfRangeText);
		},
		NodeKind.StringLiteral => {
			const d = node.data as StringLiteralData;
			setStr(objHeap, arrHeap, handle, "value", d.value);
		},
		NodeKind.BooleanLiteral => {
			const d = node.data as BooleanLiteralData;
			setBool(arrHeap, objHeap, handle, "boolValue", d.boolValue);
		},
		NodeKind.NullLiteral => {},
		NodeKind.BigIntLiteral => {
			const d = node.data as BigIntLiteralData;
			setStr(objHeap, arrHeap, handle, "bigintValue", d.bigintValue);
		},
		NodeKind.RegexLiteral => {
			const d = node.data as RegexLiteralData;
			setStr(objHeap, arrHeap, handle, "regexPattern", d.regexPattern);
		},

		// === Identifier ===
		NodeKind.Identifier => {
			const d = node.data as IdentifierData;
			setStr(objHeap, arrHeap, handle, "name", d.name);
			if (node.resolvedSym != null) {
				wireSet(arrHeap, objHeap, handle, "symHandle", raiserInt(registerBoundSym(heapHandles(objHeap), node.resolvedSym) as int64));
			}
		},

		// === Binary/Unary/Update ===
		NodeKind.BinaryExpr => {
			const d = node.data as BinaryExprData;
			setStr(objHeap, arrHeap, handle, "operator", d.operator);
			setNode(objHeap, arrHeap, handle, "left", d.left);
			setNode(objHeap, arrHeap, handle, "right", d.right);
		},
		NodeKind.UnaryExpr => {
			const d = node.data as UnaryExprData;
			setStr(objHeap, arrHeap, handle, "unaryOp", d.unaryOp);
			setNode(objHeap, arrHeap, handle, "operand", d.operand);
		},
		NodeKind.UpdateExpr => {
			const d = node.data as UpdateExprData;
			setStr(objHeap, arrHeap, handle, "updateOp", d.updateOp);
			setNode(objHeap, arrHeap, handle, "updateArg", d.updateArg);
			setBool(arrHeap, objHeap, handle, "isPrefix", d.isPrefix);
		},

		// === Call/Member/Access ===
		NodeKind.CallExpr => {
			const d = node.data as CallExprData;
			setNode(objHeap, arrHeap, handle, "callee", d.callee);
			const winner = calleeSymOf(node, d);
			const calleeVal = wireGet(arrHeap, objHeap, handle, "callee");
			if (winner != null && calleeVal.kind == RaiserValueKind.Object) {
				if (winner != node.resolvedSym && winner.symbolType != null) {
					setTypeFields(objHeap, arrHeap, calleeVal.intVal, winner.symbolType, d.callee.location, includeTypeAst);
					wireSet(arrHeap, objHeap, calleeVal.intVal, "resolvedSym", symbolToValue(winner, objHeap, arrHeap));
				}
				wireSet(arrHeap, objHeap, calleeVal.intVal, "symHandle", raiserInt(registerBoundSym(heapHandles(objHeap), winner) as int64));
			}
			setNodes(objHeap, arrHeap, handle, "arguments", d.arguments);
			setStr(objHeap, arrHeap, handle, "typeArg", node.typeArg);
		},
		NodeKind.MemberExpr => {
			const d = node.data as MemberExprData;
			setNode(objHeap, arrHeap, handle, "object", d.object);
			setStr(objHeap, arrHeap, handle, "property", d.property);
			setBool(arrHeap, objHeap, handle, "isOptional", d.isOptional);
		},
		NodeKind.ArrayAccess => {
			const d = node.data as ArrayAccessData;
			setNode(objHeap, arrHeap, handle, "array", d.array);
			setNode(objHeap, arrHeap, handle, "index", d.index);
		},

		// === Collection literals ===
		NodeKind.ObjectLiteral => {
			const d = node.data as ObjectLiteralData;
			setNodes(objHeap, arrHeap, handle, "properties", d.properties);
			setStrs(objHeap, arrHeap, handle, "keys", d.keys);
			if (d.keyLocations != null) {
				setLocs(objHeap, arrHeap, handle, "keyLocations", d.keyLocations);
			}
		},
		NodeKind.ArrayLiteral => {
			const d = node.data as ArrayLiteralData;
			setNodes(objHeap, arrHeap, handle, "elements", d.elements);
		},

		// === Function expressions ===
		NodeKind.ArrowFunction => {
			const d = node.data as ArrowFunctionData;
			setStrs(objHeap, arrHeap, handle, "arrowParams", d.arrowParams);
			setStrs(objHeap, arrHeap, handle, "arrowParamTypes", d.arrowParamTypes);
			setNode(objHeap, arrHeap, handle, "arrowBody", d.arrowBody);
			setStr(objHeap, arrHeap, handle, "arrowFlags", d.arrowFlags);
			setStr(objHeap, arrHeap, handle, "arrowReturnType", d.arrowReturnType);
			setDefaults(objHeap, arrHeap, handle, "arrowDefaults", d.arrowDefaults, includeTypeAst);
		},
		NodeKind.FunctionExpr => {
			const d = node.data as FunctionExprData;
			setStrs(objHeap, arrHeap, handle, "funcExprParams", d.funcExprParams);
			setStrs(objHeap, arrHeap, handle, "funcExprParamTypes", d.funcExprParamTypes);
			setNode(objHeap, arrHeap, handle, "funcExprBody", d.funcExprBody);
			setStr(objHeap, arrHeap, handle, "funcExprFlags", d.funcExprFlags);
			setStr(objHeap, arrHeap, handle, "funcExprReturnType", d.funcExprReturnType);
			setDefaults(objHeap, arrHeap, handle, "funcExprDefaults", d.funcExprDefaults, includeTypeAst);
		},

		// === Other expressions ===
		NodeKind.TypeAssertion => {
			const d = node.data as TypeAssertionData;
			setNode(objHeap, arrHeap, handle, "asExpr", d.asExpr);
			setStr(objHeap, arrHeap, handle, "asType", d.asType);
		},
		NodeKind.ConditionalExpr => {
			const d = node.data as ConditionalExprData;
			setNode(objHeap, arrHeap, handle, "ternaryCondition", d.ternaryCondition);
			setNode(objHeap, arrHeap, handle, "ternaryConsequent", d.ternaryConsequent);
			setNode(objHeap, arrHeap, handle, "ternaryAlternate", d.ternaryAlternate);
		},
		NodeKind.SpreadExpr => {
			const d = node.data as SpreadExprData;
			setNode(objHeap, arrHeap, handle, "spreadArg", d.spreadArg);
		},
		NodeKind.NewExpr => {
			const d = node.data as NewExprData;
			setNode(objHeap, arrHeap, handle, "newCallee", d.newCallee);
			setNodes(objHeap, arrHeap, handle, "newArguments", d.newArguments);
			setStr(objHeap, arrHeap, handle, "typeArg", node.typeArg);
		},
		NodeKind.TryExpr => {
			const d = node.data as TryExprData;
			setNode(objHeap, arrHeap, handle, "tryArg", d.tryArg);
			setBool(arrHeap, objHeap, handle, "hasCatch", d.hasCatch);
			if (d.hasCatch) { setNode(objHeap, arrHeap, handle, "catchVal", d.catchVal); }
		},
		NodeKind.MatchExpr => {
			const d = node.data as MatchExprData;
			setNode(objHeap, arrHeap, handle, "matchDisc", d.matchDisc);
			setNodes(objHeap, arrHeap, handle, "matchCases", d.matchCases);
		},
		NodeKind.MatchCase => {
			const d = node.data as MatchCaseData;
			setNodes(objHeap, arrHeap, handle, "casePatterns", d.casePatterns);
			setNode(objHeap, arrHeap, handle, "caseGuard", d.caseGuard);
			setNode(objHeap, arrHeap, handle, "caseBody", d.caseBody);
		},
		NodeKind.AwaitExpr => {
			const d = node.data as AwaitExprData;
			setNode(objHeap, arrHeap, handle, "awaitArg", d.awaitArg);
		},
		NodeKind.YieldExpr => {
			const d = node.data as YieldExprData;
			setNode(objHeap, arrHeap, handle, "yieldArg", d.yieldArg);
			setBool(arrHeap, objHeap, handle, "isDelegate", d.isDelegate);
		},
		NodeKind.MoveExpr => {
			const d = node.data as MoveExprData;
			setNode(objHeap, arrHeap, handle, "moveArg", d.moveArg);
		},
		NodeKind.OutExpr => {
			const d = node.data as OutExprData;
			setNode(objHeap, arrHeap, handle, "outArg", d.outArg);
		},
		NodeKind.SizeofExpr => {
			const d = node.data as SizeofExprData;
			setStr(objHeap, arrHeap, handle, "sizeofType", d.sizeofType);
		},
		NodeKind.HiddenDeref => {
			const d = node.data as HiddenDerefData;
			setNode(objHeap, arrHeap, handle, "expr", d.expr);
		},
		NodeKind.QuoteExpr => {
			const d = node.data as QuoteExprData;
			setNode(objHeap, arrHeap, handle, "quoteBody", d.quoteBody);
		},
		NodeKind.ComptimeBlock => {
			const d = node.data as ComptimeBlockData;
			setNode(objHeap, arrHeap, handle, "comptimeBody", d.comptimeBody);
		},
		NodeKind.TypeAnnotation => {
			const d = node.data as TypeAnnotationData;
			setStr(objHeap, arrHeap, handle, "annotationType", d.annotationType);
			const operand = node.typeExpr;
			if (operand != null && operand.flags.has(NodeFlag.BoundSym)) {
				const value = nodeToValue(operand, objHeap, arrHeap, false);
				if (operand.typeExprs != null) setNodes(objHeap, arrHeap, value.intVal, "boundTypeNames", operand.typeExprs, false);
				wireSet(arrHeap, objHeap, handle, "boundTypeExpr", value);
			}
		},

		// === Patterns ===
		NodeKind.ArrayPattern => {
			const d = node.data as ArrayPatternData;
			setNodes(objHeap, arrHeap, handle, "patternElements", d.patternElements);
			setBool(arrHeap, objHeap, handle, "hasRestElement", d.hasRestElement);
			setDefaults(objHeap, arrHeap, handle, "patternDefaults", d.patternDefaults, includeTypeAst);
		},
		NodeKind.ObjectPattern => {
			const d = node.data as ObjectPatternData;
			setNodes(objHeap, arrHeap, handle, "patternProps", d.patternProps);
			setBool(arrHeap, objHeap, handle, "hasRestProp", d.hasRestProp);
		},
		NodeKind.ObjectPatternProp => {
			const d = node.data as ObjectPatternPropData;
			setStr(objHeap, arrHeap, handle, "propKey", d.propKey);
			setNode(objHeap, arrHeap, handle, "propAlias", d.propAlias);
			setNode(objHeap, arrHeap, handle, "propDefault", d.propDefault);
		},
		NodeKind.DestructuringDecl => {
			const d = node.data as DestructuringDeclData;
			setNode(objHeap, arrHeap, handle, "destrPattern", d.destrPattern);
			setNode(objHeap, arrHeap, handle, "destrInit", d.destrInit);
			setBool(arrHeap, objHeap, handle, "destrIsConst", d.destrIsConst);
			setStr(objHeap, arrHeap, handle, "destrType", d.destrType);
		},

		// === Statements ===
		NodeKind.ExprStmt => {
			const d = node.data as ExprStmtData;
			setNode(objHeap, arrHeap, handle, "expr", d.expr);
		},
		NodeKind.ReturnStmt => {
			const d = node.data as ReturnStmtData;
			setNode(objHeap, arrHeap, handle, "argument", d.argument);
		},
		NodeKind.ThrowStmt => {
			const d = node.data as ThrowStmtData;
			setNode(objHeap, arrHeap, handle, "throwArg", d.throwArg);
		},
		NodeKind.DeferStmt => {
			const d = node.data as DeferStmtData;
			setNode(objHeap, arrHeap, handle, "deferExpr", d.deferExpr);
		},
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			setNodes(objHeap, arrHeap, handle, "statements", d.statements);
		},
		NodeKind.VariableDecl => {
			const d = node.data as VariableDeclData;
			setStr(objHeap, arrHeap, handle, "declName", d.declName);
			setStr(objHeap, arrHeap, handle, "declType", d.declType);
			setNode(objHeap, arrHeap, handle, "initializer", d.initializer);
			const dk = raiserInt(d.declKind as int64);
			wireSet(arrHeap, objHeap, handle, "declKind", dk);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.IfStmt => {
			const d = node.data as IfStmtData;
			setNode(objHeap, arrHeap, handle, "condition", d.condition);
			setNode(objHeap, arrHeap, handle, "consequent", d.consequent);
			setNode(objHeap, arrHeap, handle, "alternate", d.alternate);
		},
		NodeKind.WhileStmt => {
			const d = node.data as WhileStmtData;
			setNode(objHeap, arrHeap, handle, "whileCondition", d.whileCondition);
			setNode(objHeap, arrHeap, handle, "whileBody", d.whileBody);
			setStr(objHeap, arrHeap, handle, "whileLabel", d.whileLabel);
		},
		NodeKind.DoWhileStmt => {
			const d = node.data as DoWhileStmtData;
			setNode(objHeap, arrHeap, handle, "doBody", d.doBody);
			setNode(objHeap, arrHeap, handle, "doCondition", d.doCondition);
			setStr(objHeap, arrHeap, handle, "dwLabel", d.dwLabel);
		},
		NodeKind.ForStmt => {
			const d = node.data as ForStmtData;
			setNode(objHeap, arrHeap, handle, "forInit", d.forInit);
			setNode(objHeap, arrHeap, handle, "forCondition", d.forCondition);
			setNode(objHeap, arrHeap, handle, "forUpdate", d.forUpdate);
			setNode(objHeap, arrHeap, handle, "forBody", d.forBody);
			setStr(objHeap, arrHeap, handle, "forLabel", d.forLabel);
		},
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			setStr(objHeap, arrHeap, handle, "forOfBinding", d.forOfBinding);
			setBool(arrHeap, objHeap, handle, "forOfIsConst", d.forOfIsConst);
			setNode(objHeap, arrHeap, handle, "forOfIterable", d.forOfIterable);
			setNode(objHeap, arrHeap, handle, "forOfBody", d.forOfBody);
			setNode(objHeap, arrHeap, handle, "forOfPattern", d.forOfPattern);
			setStr(objHeap, arrHeap, handle, "forOfLabel", d.forOfLabel);
			setBool(arrHeap, objHeap, handle, "forOfAwait", d.forOfAwait);
			setLoc(objHeap, arrHeap, handle, "bindingLocation", d.bindingLocation);
		},
		NodeKind.ForInStmt => {
			const d = node.data as ForInStmtData;
			setStr(objHeap, arrHeap, handle, "forInBinding", d.forInBinding);
			setBool(arrHeap, objHeap, handle, "forInIsConst", d.forInIsConst);
			setNode(objHeap, arrHeap, handle, "forInObject", d.forInObject);
			setNode(objHeap, arrHeap, handle, "forInBody", d.forInBody);
			setStr(objHeap, arrHeap, handle, "forInLabel", d.forInLabel);
		},
		NodeKind.BreakStmt => {
			const d = node.data as BreakStmtData;
			setStr(objHeap, arrHeap, handle, "breakLabel", d.breakLabel);
		},
		NodeKind.ContinueStmt => {
			const d = node.data as ContinueStmtData;
			setStr(objHeap, arrHeap, handle, "continueLabel", d.continueLabel);
		},
		NodeKind.UnreachableStmt => {
			const d = node.data as UnreachableStmtData;
			setStr(objHeap, arrHeap, handle, "unreachableMsg", d.unreachableMsg);
		},
		NodeKind.SwitchStmt => {
			const d = node.data as SwitchStmtData;
			setNode(objHeap, arrHeap, handle, "switchDisc", d.switchDisc);
			setNodes(objHeap, arrHeap, handle, "switchCases", d.switchCases);
		},
		NodeKind.SwitchCase => {
			const d = node.data as SwitchCaseData;
			setNodes(objHeap, arrHeap, handle, "caseTests", d.caseTests);
			setNodes(objHeap, arrHeap, handle, "caseStmts", d.caseStmts);
			setBool(arrHeap, objHeap, handle, "isDefault", d.isDefault);
		},
		NodeKind.MatchStmt => {
			const d = node.data as MatchStmtData;
			setNode(objHeap, arrHeap, handle, "matchStmtDisc", d.matchStmtDisc);
			setNodes(objHeap, arrHeap, handle, "matchStmtCases", d.matchStmtCases);
		},
		NodeKind.TryCatchStmt => {
			const d = node.data as TryCatchStmtData;
			setNode(objHeap, arrHeap, handle, "tryBody", d.tryBody);
			setStr(objHeap, arrHeap, handle, "catchName", d.catchName);
			setNode(objHeap, arrHeap, handle, "catchBody", d.catchBody);
			setNode(objHeap, arrHeap, handle, "finallyBody", d.finallyBody);
			setBool(arrHeap, objHeap, handle, "hasCatchClause", d.hasCatchClause);
			setLoc(objHeap, arrHeap, handle, "catchBindingLocation", d.catchBindingLocation);
		},

		// === Declarations ===
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			setStr(objHeap, arrHeap, handle, "fnName", d.fnName);
			setStrs(objHeap, arrHeap, handle, "params", d.params);
			setStrs(objHeap, arrHeap, handle, "fnParamTypes", d.fnParamTypes);
			setNode(objHeap, arrHeap, handle, "fnBody", d.fnBody);
			setStr(objHeap, arrHeap, handle, "fnFlags", d.fnFlags);
			setStr(objHeap, arrHeap, handle, "fnReturnType", d.fnReturnType);
			setDefaults(objHeap, arrHeap, handle, "fnDefaults", d.fnDefaults, includeTypeAst);
			setStr(objHeap, arrHeap, handle, "nativeName", d.nativeName);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.ImportDecl => {
			const d = node.data as ImportDeclData;
			setStrs(objHeap, arrHeap, handle, "importNames", d.importNames);
			setStrs(objHeap, arrHeap, handle, "importAliases", d.importAliases);
			setStr(objHeap, arrHeap, handle, "importSource", d.importSource);
			setStrs(objHeap, arrHeap, handle, "importTypeNames", d.importTypeNames);
			setLocs(objHeap, arrHeap, handle, "nameLocations", d.nameLocations);
			setLocs(objHeap, arrHeap, handle, "aliasLocations", d.aliasLocations);
		},
		NodeKind.ExportDecl => {
			const d = node.data as ExportDeclData;
			setNode(objHeap, arrHeap, handle, "exportedDecl", d.exportedDecl);
		},
		NodeKind.TypeAliasDecl => {
			const d = node.data as TypeAliasDeclData;
			setStr(objHeap, arrHeap, handle, "aliasName", d.aliasName);
			setStr(objHeap, arrHeap, handle, "aliasType", d.aliasType);
			setBool(arrHeap, objHeap, handle, "aliasIsDistinct", d.aliasIsDistinct);
			setStr(objHeap, arrHeap, handle, "aliasGenericParams", d.aliasGenericParams);
			setStr(objHeap, arrHeap, handle, "discriminantName", d.discriminantName);
			setStr(objHeap, arrHeap, handle, "discriminantType", d.discriminantType);
			setStrs(objHeap, arrHeap, handle, "variantKeys", d.variantKeys);
			setStrs(objHeap, arrHeap, handle, "variantTypes", d.variantTypes);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.EnumDecl => {
			const d = node.data as EnumDeclData;
			setStr(objHeap, arrHeap, handle, "enumName", d.enumName);
			setStrs(objHeap, arrHeap, handle, "enumMembers", d.enumMembers);
			setNums(objHeap, arrHeap, handle, "enumValues", d.enumValues != null ? d.enumValues : []);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
			setLocs(objHeap, arrHeap, handle, "memberLocations", d.memberLocations);
		},
		NodeKind.InterfaceDecl | NodeKind.StructDecl => {
			const d = node.data as InterfaceDeclData;
			setStr(objHeap, arrHeap, handle, "interfaceName", d.interfaceName);
			setStrs(objHeap, arrHeap, handle, "interfaceFields", d.interfaceFields);
			setStrs(objHeap, arrHeap, handle, "interfaceFieldTypes", d.interfaceFieldTypes);
			setStrs(objHeap, arrHeap, handle, "interfaceExtends", d.interfaceExtends);
			setStrs(objHeap, arrHeap, handle, "interfaceFieldVisibility", d.interfaceFieldVisibility != null ? d.interfaceFieldVisibility : []);
			setNodeArrays(objHeap, arrHeap, handle, "interfaceFieldDecorators", d.interfaceFieldDecorators);
			setStrs(objHeap, arrHeap, handle, "interfaceOptionalFields", d.interfaceOptionalFields);
			setStr(objHeap, arrHeap, handle, "nativeName", d.nativeName);
			setStr(objHeap, arrHeap, handle, "typeArg", node.typeArg);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.ClassDecl => {
			const d = node.data as ClassDeclData;
			setStr(objHeap, arrHeap, handle, "className", d.className);
			setStr(objHeap, arrHeap, handle, "classExtends", d.classExtends);
			setNodes(objHeap, arrHeap, handle, "classBody", d.classBody);
			setStrs(objHeap, arrHeap, handle, "classImplements", d.classImplements);
			setStr(objHeap, arrHeap, handle, "typeArg", node.typeArg);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.ActorDecl => {
			const d = node.data as ActorDeclData;
			setStr(objHeap, arrHeap, handle, "actorName", d.actorName);
			setNodes(objHeap, arrHeap, handle, "actorBody", d.actorBody);
			setStr(objHeap, arrHeap, handle, "typeArg", node.typeArg);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.PropertyDecl => {
			const d = node.data as PropertyDeclData;
			setStr(objHeap, arrHeap, handle, "propName", d.propName);
			setStr(objHeap, arrHeap, handle, "propType", d.propType);
			setBool(arrHeap, objHeap, handle, "propIsStatic", d.propIsStatic);
			setBool(arrHeap, objHeap, handle, "propIsReadonly", d.propIsReadonly);
			setStr(objHeap, arrHeap, handle, "propVisibility", d.propVisibility);
			setNode(objHeap, arrHeap, handle, "propInitializer", d.propInitializer);
		},
		NodeKind.MethodDecl => {
			const d = node.data as MethodDeclData;
			setStr(objHeap, arrHeap, handle, "methodName", d.methodName);
			setStrs(objHeap, arrHeap, handle, "methodParams", d.methodParams);
			setStrs(objHeap, arrHeap, handle, "methodParamTypes", d.methodParamTypes);
			setNode(objHeap, arrHeap, handle, "methodBody", d.methodBody);
			setBool(arrHeap, objHeap, handle, "methodIsStatic", d.methodIsStatic);
			setStr(objHeap, arrHeap, handle, "methodFlags", d.methodFlags);
			setStr(objHeap, arrHeap, handle, "methodReturnType", d.methodReturnType);
			setDefaults(objHeap, arrHeap, handle, "methodDefaults", d.methodDefaults, includeTypeAst);
			setStr(objHeap, arrHeap, handle, "nativeName", d.nativeName);
			setLoc(objHeap, arrHeap, handle, "nameLocation", d.nameLocation);
		},
		NodeKind.ConstructorDecl => {
			const d = node.data as ConstructorDeclData;
			setStrs(objHeap, arrHeap, handle, "ctorParams", d.ctorParams);
			setStrs(objHeap, arrHeap, handle, "ctorParamTypes", d.ctorParamTypes);
			setNode(objHeap, arrHeap, handle, "ctorBody", d.ctorBody);
			setDefaults(objHeap, arrHeap, handle, "ctorDefaults", d.ctorDefaults, includeTypeAst);
			setStr(objHeap, arrHeap, handle, "ctorVisibility", d.ctorVisibility);
			setDefaults(objHeap, arrHeap, handle, "ctorParamProps", d.ctorParamProps, includeTypeAst);
			setStr(objHeap, arrHeap, handle, "ctorFlags", d.ctorFlags);
		},
		NodeKind.ExternDecl => {
			const d = node.data as ExternDeclData;
			wireSet(arrHeap, objHeap, handle, "externKind", raiserInt(d.externKind as int64));
			setStr(objHeap, arrHeap, handle, "externName", d.externName);
			setStr(objHeap, arrHeap, handle, "nativeName", d.nativeName);
			setStr(objHeap, arrHeap, handle, "externType", d.externType);
		},
		NodeKind.MacroDecl => {
			const d = node.data as MacroDeclData;
			setStr(objHeap, arrHeap, handle, "macroDeclName", d.macroDeclName);
			setStrs(objHeap, arrHeap, handle, "macroDeclParams", d.macroDeclParams);
			setStrs(objHeap, arrHeap, handle, "macroDeclParamTypes", d.macroDeclParamTypes);
			setStr(objHeap, arrHeap, handle, "macroDeclTypeParams", d.macroDeclTypeParams);
			setStr(objHeap, arrHeap, handle, "macroDeclReturnType", d.macroDeclReturnType);
			setNode(objHeap, arrHeap, handle, "macroDeclBody", d.macroDeclBody);
		},
		NodeKind.DecoratedDecl => {
			const d = node.data as DecoratedDeclData;
			setNodes(objHeap, arrHeap, handle, "decorators", d.decorators);
			setNode(objHeap, arrHeap, handle, "decoratedNode", d.decoratedNode);
		},
		NodeKind.MacroInvocation => {
			const d = node.data as MacroInvocationData;
			setStr(objHeap, arrHeap, handle, "macroName", d.macroName);
			setNodes(objHeap, arrHeap, handle, "macroArgs", d.macroArgs);
			setBool(arrHeap, objHeap, handle, "macroHasParens", d.macroHasParens);
		},

		// === Testing ===
		NodeKind.TestDecl => {
			const d = node.data as TestDeclData;
			setStr(objHeap, arrHeap, handle, "testName", d.testName);
			setNode(objHeap, arrHeap, handle, "testBody", d.testBody);
		},
		NodeKind.AssertStmt => {
			const d = node.data as AssertStmtData;
			setNode(objHeap, arrHeap, handle, "assertExpr", d.assertExpr);
			setStr(objHeap, arrHeap, handle, "assertSource", d.assertSource);
			setStr(objHeap, arrHeap, handle, "assertMessage", d.assertMessage);
			setNode(objHeap, arrHeap, handle, "assertMessageExpr", d.assertMessageExpr);
		},

		// === Program ===
		NodeKind.Program => {
			const d = node.data as ProgramData;
			setNodes(objHeap, arrHeap, handle, "programStmts", d.programStmts);
		},

		// === SpliceMany — A2 macro multi-decl emission ===
		NodeKind.SpliceMany => {
			const d = node.data as SpliceManyData;
			setNodes(objHeap, arrHeap, handle, "spliceNodes", d.spliceNodes);
		},

		// === Type AST nodes (synthesized by mapTypeToAst, Day 8) ===
		NodeKind.TypeObject => {
			const d = node.data as TypeObjectData;
			setStrs(objHeap, arrHeap, handle, "typExprFieldNames", d.typExprFieldNames);
			setNodes(objHeap, arrHeap, handle, "typExprFieldTypes", d.typExprFieldTypes, false);
			setNode(objHeap, arrHeap, handle, "typExprIndexKey", d.typExprIndexKey, false);
			setNode(objHeap, arrHeap, handle, "typExprIndexValue", d.typExprIndexValue, false);
			setNodeArrays(objHeap, arrHeap, handle, "typExprFieldDecorators", d.typExprFieldDecorators);
			setStr(objHeap, arrHeap, handle, "typExprTypeName", d.typExprTypeName);
			setStrs(objHeap, arrHeap, handle, "typExprOptionalFields", d.typExprOptionalFields);
		},
		NodeKind.TypeArray => {
			const d = node.data as TypeArrayData;
			setNode(objHeap, arrHeap, handle, "typExprElement", d.typExprElement, false);
			wireSet(arrHeap, objHeap, handle, "typExprSize", raiserInt(d.typExprSize as int64));
		},
		NodeKind.TypeUnion => {
			// V3 disc fields — symmetric with deserialize in this file
			// + macro VM access path in src/compiler/meta/expand.ms.
			// Update all 3 sites together when adding fields.
			const d = node.data as TypeUnionData;
			setNodes(objHeap, arrHeap, handle, "typExprMembers", d.typExprMembers, false);
			setStr(objHeap, arrHeap, handle, "discFieldName", d.discFieldName);
			setStrs(objHeap, arrHeap, handle, "variantKeys", d.variantKeys);
			setStr(objHeap, arrHeap, handle, "discKind", d.discKind);
		},
		NodeKind.TypeIntersection => {
			const d = node.data as TypeIntersectionData;
			setNodes(objHeap, arrHeap, handle, "typExprMembers", d.typExprMembers, false);
		},
		NodeKind.TypeGeneric => {

			const d = node.data as TypeGenericData;
			setNode(objHeap, arrHeap, handle, "typExprBase", d.typExprBase, false);
			setNodes(objHeap, arrHeap, handle, "typExprArgs", d.typExprArgs, false);
		},
		NodeKind.TypeFunction => {
			const d = node.data as TypeFunctionData;
			setNodes(objHeap, arrHeap, handle, "typExprParams", d.typExprParams, false);
			setNode(objHeap, arrHeap, handle, "typExprReturn", d.typExprReturn, false);
			setStrs(objHeap, arrHeap, handle, "typExprParamNames", d.typExprParamNames);
		},

		// === JSX (compile-time only — serialized for macro VM round-trip) ===
		NodeKind.JSXElement => {
			const d = node.data as JSXElementData;
			setStr(objHeap, arrHeap, handle, "jsxTag", d.jsxTag);
			setNode(objHeap, arrHeap, handle, "typeExpr", node.typeExpr, false);
			setNodes(objHeap, arrHeap, handle, "jsxAttrs", d.jsxAttrs);
			setNodes(objHeap, arrHeap, handle, "jsxChildren", d.jsxChildren);
			setBool(arrHeap, objHeap, handle, "jsxSelfClosing", d.jsxSelfClosing);
		},
		NodeKind.JSXFragment => {
			const d = node.data as JSXFragmentData;
			setNodes(objHeap, arrHeap, handle, "jsxFragChildren", d.jsxFragChildren);
		},
		NodeKind.JSXText => {
			const d = node.data as JSXTextData;
			setStr(objHeap, arrHeap, handle, "jsxText", d.jsxText);
		},
		NodeKind.JSXExpressionContainer => {
			const d = node.data as JSXExpressionContainerData;
			setNode(objHeap, arrHeap, handle, "jsxExpr", d.jsxExpr);
		},
		NodeKind.JSXAttribute => {
			const d = node.data as JSXAttributeData;
			setStr(objHeap, arrHeap, handle, "jsxAttrName", d.jsxAttrName);
			setNode(objHeap, arrHeap, handle, "jsxAttrValue", d.jsxAttrValue);
		},
		NodeKind.JSXSpreadAttribute => {
			const d = node.data as JSXSpreadAttributeData;
			setNode(objHeap, arrHeap, handle, "jsxSpreadArg", d.jsxSpreadArg);
		},
		NodeKind.ComputedProperty => {
			const d = node.data as ComputedPropertyData;
			setNode(objHeap, arrHeap, handle, "computedKey", d.computedKey);
			setNode(objHeap, arrHeap, handle, "computedValue", d.computedValue);
		},
		NodeKind.SatisfiesExpr => {
			const d = node.data as SatisfiesExprData;
			setNode(objHeap, arrHeap, handle, "satisfiesExpr", d.satisfiesExpr);
			setStr(objHeap, arrHeap, handle, "satisfiesType", d.satisfiesType);
		},

		// Any unrecognized kind: kind/line/column only
		_ => {},
	};

	if (node.nodeType != null) {
		setTypeFields(objHeap, arrHeap, handle, node.nodeType, node.location, includeTypeAst);
		if (node.flags.has(NodeFlag.Folded)) setBool(arrHeap, objHeap, handle, "folded", true);
	} else if (includeTypeAst && node.nodeTypeAst != null) {
		wireSet(arrHeap, objHeap, handle, "nodeType", builtNodeToValue(node.nodeTypeAst, objHeap, arrHeap, false));
	}

	// Day 9: emit `resolvedSym` for nodes the checker bound to a Symbol.
	// Surfaces { name, kind } only — `declNode` is intentionally skipped to avoid
	// Symbol ↔ Node cycle (declNode is a Node whose resolvedSym points back).
	// V2 can lift this if codecs need the declaration site; for now, macros that
	// need it can re-resolve via the parent module.
	//
	// Forward-only like nodeType. valueToNode ignores `resolvedSym`.
	if (node.resolvedSym != null) {
		wireSet(arrHeap, objHeap, handle, "resolvedSym", symbolToValue(node.resolvedSym, objHeap, arrHeap));
	}

	return raiserObject(handle);
}

// ===== Deserialization helpers (read from RaiserValue) =====

function readStr(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string): string {
	const v = wireGet(arrHeap, objHeap, h, name);
	if (v.kind == RaiserValueKind.String) return heapStringText(arrHeap, v);
	return "";
}

function readInt(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, name: string): number {
	const v = wireGet(arrHeap, objHeap, h, name);
	return match (v.kind) {
		RaiserValueKind.Int | RaiserValueKind.Bool => v.intVal as number,
		RaiserValueKind.Float => v.floatVal,
		_ => 0,
	};
}

function readFloat(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, name: string): number {
	const v = wireGet(arrHeap, objHeap, h, name);
	if (v.kind == RaiserValueKind.Float) return v.floatVal;
	if (v.kind == RaiserValueKind.Int) return v.intVal as float64;
	return 0.0;
}

function readBool(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, name: string): boolean {
	// Accept both Bool kind and Int kind (0/1) as boolean — aligns with
	// the project convention used by unboxBool (raiser/marshal.ms:50),
	// truthiness check (raiser/value.ms:80), and readInt (this file:1023+).
	// Comparison codegen currently emits raiserInt(0/1) for boolean results,
	// so without this leniency, BooleanLiteral fields stored from comparison
	// expressions silently default to false. See bug026.
	const v = wireGet(arrHeap, objHeap, h, name);
	if (v.kind == RaiserValueKind.Bool || v.kind == RaiserValueKind.Int) return v.intVal != 0;
	return false;
}

function readNode(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, fallbackLoc: SourceLocation): Node {
	const v = wireGet(arrHeap, objHeap, h, name);
	if (v.kind == RaiserValueKind.Nil) return null as unknown as Node;
	return valueToNode(v, objHeap, arrHeap, fallbackLoc);
}

function readDefaults(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, fallbackLoc: SourceLocation): Node[] {
	const v = wireGet(arrHeap, objHeap, h, name);
	const result: Node[] = [];
	if (v.kind != RaiserValueKind.Array) return result;
	for (let i = 0; i < heapArrayLen(arrHeap, v.intVal); i += 1) {
		const def = heapArrayGet(arrHeap, v.intVal, i);
		result.push(def.kind == RaiserValueKind.Nil ? null as unknown as Node : valueToNode(def, objHeap, arrHeap, fallbackLoc));
	}
	return result;
}

function readNodes(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, fallbackLoc: SourceLocation): Node[] {
	const v = wireGet(arrHeap, objHeap, h, name);
	const result: Node[] = [];
	if (v.kind != RaiserValueKind.Array) return result;
	const handle = v.intVal;
	const len = heapArrayLen(arrHeap, handle);
	let i = 0;
	while (i < len) {
		const elem = heapArrayGet(arrHeap, handle, i);
		result.push(valueToNode(elem, objHeap, arrHeap, fallbackLoc));
		i = i + 1;
	}
	return result;
}

function isExpressionKind(kind: NodeKind): boolean {
	return match (kind) {
		NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral | NodeKind.NullLiteral
			| NodeKind.BigIntLiteral | NodeKind.RegexLiteral | NodeKind.Identifier
			| NodeKind.BinaryExpr | NodeKind.UnaryExpr | NodeKind.UpdateExpr | NodeKind.CallExpr | NodeKind.MemberExpr
			| NodeKind.ArrayAccess | NodeKind.ObjectLiteral | NodeKind.ArrayLiteral | NodeKind.ArrowFunction
			| NodeKind.FunctionExpr | NodeKind.TypeAssertion | NodeKind.SatisfiesExpr | NodeKind.ConditionalExpr | NodeKind.NewExpr
			| NodeKind.TryExpr | NodeKind.MatchExpr | NodeKind.AwaitExpr | NodeKind.YieldExpr | NodeKind.MoveExpr
			| NodeKind.OutExpr | NodeKind.SizeofExpr | NodeKind.MacroInvocation => true,
		_ => false,
	};
}

function readStatements(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, fallbackLoc: SourceLocation): Node[] {
	const nodes = readNodes(objHeap, arrHeap, h, name, fallbackLoc);
	for (let i = 0; i < nodes.length; i += 1) {
		if (isExpressionKind(nodes[i].kind)) nodes[i] = createNodeAt(NodeKind.ExprStmt, { expr: nodes[i] }, nodes[i].location);
	}
	return nodes;
}

function readNums(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string): number[] {
	const v = wireGet(arrHeap, objHeap, h, name);
	const result: number[] = [];
	if (v.kind != RaiserValueKind.Array) return result;
	const len = heapArrayLen(arrHeap, v.intVal);
	for (let i = 0; i < len; i++) {
		const elem = heapArrayGet(arrHeap, v.intVal, i);
		result.push(elem.kind == RaiserValueKind.Float ? elem.floatVal : (elem.kind == RaiserValueKind.Int ? elem.intVal as float64 : 0.0));
	}
	return result;
}

function readStrs(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string): string[] {
	const v = wireGet(arrHeap, objHeap, h, name);
	const result: string[] = [];
	if (v.kind != RaiserValueKind.Array) return result;
	const handle = v.intVal;
	const len = heapArrayLen(arrHeap, handle);
	let i = 0;
	while (i < len) {
		const elem = heapArrayGet(arrHeap, handle, i);
		if (elem.kind == RaiserValueKind.String) {
			result.push(heapStringText(arrHeap, elem));
		} else {
			result.push("");
		}
		i = i + 1;
	}
	return result;
}

function readLocs(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string): SourceLocation[] {
	const v = wireGet(arrHeap, objHeap, h, name);
	const result: SourceLocation[] = [];
	if (v.kind != RaiserValueKind.Array) return result;
	const handle = v.intVal;
	const len = heapArrayLen(arrHeap, handle);
	let i = 0;
	while (i < len) {
		const elem = heapArrayGet(arrHeap, handle, i);
		if (elem.kind == RaiserValueKind.Object) {
			result.push(readLoc(arrHeap, objHeap, elem.intVal));
		} else if (elem.kind == RaiserValueKind.Nil) {
			result.push(null as unknown as SourceLocation);
		}
		i = i + 1;
	}
	return result;
}

function readLocOr(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, absent: SourceLocation): SourceLocation {
	const v = wireGet(arrHeap, objHeap, h, name);
	return v.kind == RaiserValueKind.Object ? readLoc(arrHeap, objHeap, v.intVal) : absent;
}

function readLoc(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): SourceLocation {
	const loc = makeLoc(readInt(arrHeap, objHeap, h, "line") as int32, readInt(arrHeap, objHeap, h, "column") as int32);
	const el = readInt(arrHeap, objHeap, h, "endLine");
	if (el > 0) {
		loc.endLine = el as int32;
		loc.endColumn = readInt(arrHeap, objHeap, h, "endColumn") as int32;
	}
	return loc;
}

// ===== valueToNode: RaiserValue → AST Node =====

function readNodeArrays(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, name: string, fallbackLoc: SourceLocation): Node[][] {
	const v = wireGet(arrHeap, objHeap, h, name);
	const result: Node[][] = [];
	if (v.kind != RaiserValueKind.Array) return result;
	const handle = v.intVal;
	const len = heapArrayLen(arrHeap, handle);
	let i = 0;
	while (i < len) {
		const elem = heapArrayGet(arrHeap, handle, i);
		const inner: Node[] = [];
		if (elem.kind == RaiserValueKind.Array) {
			const ih = elem.intVal;
			const ilen = heapArrayLen(arrHeap, ih);
			let j = 0;
			while (j < ilen) {
				inner.push(valueToNode(heapArrayGet(arrHeap, ih, j), objHeap, arrHeap, fallbackLoc));
				j = j + 1;
			}
		}
		result.push(inner);
		i = i + 1;
	}
	return result;
}

function readFieldDecorators(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64, fieldCount: int32, fallbackLoc: SourceLocation): Node[][] {
	const rows = readNodeArrays(objHeap, arrHeap, h, "interfaceFieldDecorators", fallbackLoc);
	while (rows.length < fieldCount) rows.push([]);
	return rows;
}

function declaresLocal(node: Node): boolean {
	return node.kind == NodeKind.VariableDecl || node.kind == NodeKind.ForOfStmt || node.kind == NodeKind.TryCatchStmt;
}

let _wireDeclared: Map<Node, Symbol> = new Map<Node, Symbol>();

export function resetWireDeclared(): void {
	_wireDeclared = new Map<Node, Symbol>();
}

export class WireDeclaredState {
	declared: Map<Node, Symbol>;
}

export function swapWireDeclared(next: WireDeclaredState | null): WireDeclaredState {
	const prev: WireDeclaredState = { declared: _wireDeclared };
	resetWireDeclared();
	if (next != null) {
		_wireDeclared = next.declared;
	}
	return prev;
}

function wireParamSyms(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, h: int64): Symbol[] {
	const out: Symbol[] = [];
	const ph = wireGet(arrHeap, objHeap, h, "paramSymHandles");
	if (ph.kind != RaiserValueKind.Array) return out;
	for (let i = 0; i < heapArrayLen(arrHeap, ph.intVal); i += 1) {
		const s = boundSymAt(heapHandles(objHeap), heapArrayGet(arrHeap, ph.intVal, i).intVal as int32);
		if (s != null) out.push(s);
	}
	return out;
}

function annotateUnwrittenParams(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, paramTypes: string[]): void {
	const fnType = boundTypeOfObject(arrHeap, objHeap, h);
	if (fnType == null || fnType.kind != TypeKind.Function || fnType.typeChildren.length != paramTypes.length) return;
	for (let i = 0; i < paramTypes.length; i += 1) {
		const t = fnType.typeChildren[i];
		if (paramTypes[i] == "" && !isUnresolvedType(t) && !hasGenericParams(t)) paramTypes[i] = monoConcreteTypeName(t);
	}
}

function rebindRedeclaredLocals(params: Symbol[], body: Node): void {
	if (body == null) return;
	const declared: Symbol[] = [];
	for (const p of params) declared.push(p);
	collectWireDeclared(body, declared);
	unbindDeclared(body, declared);
}

function collectWireDeclared(node: Node, into: Symbol[]): void {
	const sym = _wireDeclared.get(node);
	if (sym != null) into.push(sym);
	if (node.kind == NodeKind.ArrayPattern || node.kind == NodeKind.ObjectPattern) collectPatternBindings(node, into);
	forEachChild(node, (child: Node): void => { if (child != null) collectWireDeclared(child, into); });
}

function collectPatternBindings(pattern: Node, into: Symbol[]): void {
	const names: Node[] = [];
	if (pattern.kind == NodeKind.ArrayPattern) {
		for (const elem of (pattern.data as ArrayPatternData).patternElements) {
			if (elem != null) names.push(elem.kind == NodeKind.SpreadExpr ? (elem.data as SpreadExprData).spreadArg : elem);
		}
	} else {
		for (const prop of (pattern.data as ObjectPatternData).patternProps) {
			if (prop == null) continue;
			names.push(prop.kind == NodeKind.SpreadExpr ? (prop.data as SpreadExprData).spreadArg
				: prop.kind == NodeKind.ObjectPatternProp ? (prop.data as ObjectPatternPropData).propAlias : prop);
		}
	}
	for (const n of names) {
		if (n != null && n.kind == NodeKind.Identifier && n.resolvedSym != null) into.push(n.resolvedSym);
	}
}

function unbindDeclared(body: Node, declared: Symbol[]): void {
	if (body == null || declared.length == 0) return;
	if (body.kind == NodeKind.Identifier && body.flags.has(NodeFlag.BoundSym) && body.resolvedSym != null
		&& declared.includes(body.resolvedSym!)) {
		body.resolvedSym = null;
		body.flags = body.flags.excl(NodeFlag.BoundSym);
	}
	forEachChild(body, (child: Node): void => { unbindDeclared(child, declared); });
}

let _gensymSuffix = "";

export function valueToExpansion(val: RaiserValue, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, fallbackLoc: SourceLocation, gensymSuffix: string): Node {
	const outer = _gensymSuffix;
	_gensymSuffix = gensymSuffix;
	const node = valueToNode(val, objHeap, arrHeap, fallbackLoc);
	_gensymSuffix = outer;
	return node;
}

function gensymName(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, name: string): string {
	return name != "" && readBool(arrHeap, objHeap, h, "gensym") ? name + _gensymSuffix : name;
}

function gensymNames(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, names: string[]): string[] {
	if (!readBool(arrHeap, objHeap, h, "gensym")) return names;
	const out: string[] = [];
	for (const nm of names) out.push(nm + _gensymSuffix);
	return out;
}

export function valueToNode(val: RaiserValue, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, fallbackLoc: SourceLocation): Node {
	return valueToTypedNode(val, null, objHeap, arrHeap, fallbackLoc);
}

function readTypeOperand(val: RaiserValue, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, loc: SourceLocation): Node {
	const operand = valueToNode(val, objHeap, arrHeap, loc);
	operand.flags = operand.flags.incl(NodeFlag.BoundSym);
	if (operand.nodeType != null) return operand;
	const names = wireGet(arrHeap, objHeap, val.intVal, "boundTypeNames");
	if (names.kind != RaiserValueKind.Array) throw new Error("internal: a quote's type operand reached the wire without its Type or its bound names");
	const bindings: Node[] = [];
	for (let i = 0; i < heapArrayLen(arrHeap, names.intVal); i += 1) {
		const binding = valueToNode(heapArrayGet(arrHeap, names.intVal, i), objHeap, arrHeap, loc);
		if (binding.resolvedSym == null) throw new Error("internal: a bound name of a quote's type text reached the wire without its symbol");
		bindings.push(binding);
	}
	operand.typeExprs = bindings;
	return operand;
}

function readQuotedTypeOperands(out: Node, handle: int64, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, loc: SourceLocation): void {
	const carriesTypeText = out.kind == NodeKind.VariableDecl || out.kind == NodeKind.TypeAssertion || out.kind == NodeKind.SatisfiesExpr || out.kind == NodeKind.CallExpr || out.kind == NodeKind.NewExpr
		|| out.kind == NodeKind.FunctionDecl || out.kind == NodeKind.ArrowFunction || out.kind == NodeKind.FunctionExpr
		|| out.kind == NodeKind.MethodDecl || out.kind == NodeKind.ConstructorDecl || out.kind == NodeKind.PropertyDecl || out.kind == NodeKind.SizeofExpr
		|| out.kind == NodeKind.TypeAnnotation;
	if (!carriesTypeText) return;
	const single = wireGet(arrHeap, objHeap, handle, "boundTypeExpr");
	if (single.kind == RaiserValueKind.Object) out.typeExpr = readTypeOperand(single, objHeap, arrHeap, loc);
	const many = wireGet(arrHeap, objHeap, handle, "boundTypeExprs");
	if (many.kind != RaiserValueKind.Array) return;
	const operands: Node[] = [];
	for (let i = 0; i < heapArrayLen(arrHeap, many.intVal); i += 1) {
		const element = heapArrayGet(arrHeap, many.intVal, i);
		operands.push(element.kind == RaiserValueKind.Nil ? null as unknown as Node : readTypeOperand(element, objHeap, arrHeap, loc));
	}
	out.typeExprs = operands;
}

export function valueToTypedNode(val: RaiserValue, t: Type | null, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, fallbackLoc: SourceLocation): Node {
	return match (val.kind) {
		RaiserValueKind.Int => fromTemplate(intValueToNode(val.intVal, t, fallbackLoc)),
		RaiserValueKind.Float => fromTemplate(mkFloat(val.floatVal, fallbackLoc)),
		RaiserValueKind.Bool => fromTemplate(mkBool(val.intVal != 0, fallbackLoc)),
		RaiserValueKind.String => fromTemplate(mkString(heapStringText(arrHeap, val), fallbackLoc)),
		RaiserValueKind.BigInt => fromTemplate(mkBigInt(bigToString(heapBigIntText(arrHeap, val), 10), fallbackLoc)),
		RaiserValueKind.Nil => fromTemplate(mkNull(fallbackLoc)),
		RaiserValueKind.Array => {
			const handle = val.intVal;
			const len = heapArrayLen(arrHeap, handle);
			const elements: Node[] = [];
			let i = 0;
			while (i < len) {
				const elem = heapArrayGet(arrHeap, handle, i);
				elements.push(valueToTypedNode(elem, elementTypeOf(t), objHeap, arrHeap, fallbackLoc));
				i = i + 1;
			}
			return fromTemplate(createNodeAt(NodeKind.ArrayLiteral, { elements }, fallbackLoc));
		},
		RaiserValueKind.Object => {
			const handle = val.intVal;
			const unionTag = wireGet(arrHeap, objHeap, handle, "$tag");
			if (unionTag.kind == RaiserValueKind.Int) return valueToNode(wireGet(arrHeap, objHeap, handle, "$v"), objHeap, arrHeap, fallbackLoc);
			// Check for "kind" field — if present, this is a serialized Node
			const kindField = wireGet(arrHeap, objHeap, handle, "kind");
			if (kindField.kind == RaiserValueKind.Int) {
				const out = readNodeFromObject(handle, kindField.intVal as NodeKind, objHeap, arrHeap, fallbackLoc);
				// The argument's type survives the wire twice: the Type through its
				// bound-type handle, the type-AST Node form in nodeTypeAst.
				if (out != null) {
					if (wireGet(arrHeap, objHeap, handle, "argOrigin").kind != RaiserValueKind.Int) fromTemplate(out);
					const typeHandle = wireGet(arrHeap, objHeap, handle, "typeHandle");
					if (typeHandle.kind == RaiserValueKind.Int) out.nodeType = boundTypeAt(heapHandles(objHeap), typeHandle.intVal as int32);
					else if (typeHandle.kind == RaiserValueKind.Float) out.nodeType = boundTypeAt(heapHandles(objHeap), typeHandle.floatVal as int32);
					const ntField = wireGet(arrHeap, objHeap, handle, "nodeType");
					if (ntField.kind == RaiserValueKind.Object) {
						out.nodeTypeAst = valueToNode(ntField, objHeap, arrHeap, fallbackLoc);
						if (out.nodeType == null && out.nodeTypeAst.nodeType != null) out.nodeType = out.nodeTypeAst.nodeType;
					}
					if (wireGet(arrHeap, objHeap, handle, "genericDefaults").kind == RaiserValueKind.Array) {
						const defaults: (Node | null)[] = [];
						for (const annotation of readDefaults(objHeap, arrHeap, handle, "genericDefaults", fallbackLoc)) {
							defaults.push(annotation == null ? null : annotation);
						}
						out.genericDefaults = defaults;
					}
					if (wireGet(arrHeap, objHeap, handle, "paramLocations").kind == RaiserValueKind.Array) out.paramLocations = readLocs(objHeap, arrHeap, handle, "paramLocations");
					if (wireGet(arrHeap, objHeap, handle, "typeAst").kind == RaiserValueKind.Object) out.typeExpr = readNode(objHeap, arrHeap, handle, "typeAst", fallbackLoc);
					if (wireGet(arrHeap, objHeap, handle, "typeAsts").kind == RaiserValueKind.Array) out.typeExprs = readDefaults(objHeap, arrHeap, handle, "typeAsts", fallbackLoc);
					readQuotedTypeOperands(out, handle, objHeap, arrHeap, fallbackLoc);
					const typed = boundTypeOfObject(arrHeap, objHeap, handle);
					if (typed != null) out.nodeType = typed;
					const flagsValue = readInt(arrHeap, objHeap, handle, "flags");
					const flagsFit = flagsValue >= 0 && flagsValue <= 9007199254740991 && Math.floor(flagsValue) == flagsValue;
					if (!flagsFit) {
						_wireRefusals.push({ message: `flags must be a NodeFlag set, an integer in 0 .. 2^53 - 1, not ${flagsValue}; build the set with (0 as BitSet<NodeFlag>).incl(NodeFlag.X)`, location: out.location });
					}
					const rawFlags = ((flagsFit ? flagsValue : 0) as uint64) as BitSet<NodeFlag>;
					const pipeline = rawFlags.difference(PARSER_NODE_FLAGS);
					if (!pipeline.isEmpty()) {
						_wireRefusals.push({ message: `flags may hold only what the parser writes (${PARSER_NODE_FLAGS.toString()}), not ${pipeline.toString()}; build the set with (0 as BitSet<NodeFlag>).incl(NodeFlag.X)`, location: out.location });
					}
					out.flags = out.flags.union(rawFlags.intersection(PARSER_NODE_FLAGS));
					if (readBool(arrHeap, objHeap, handle, "whenRaiser")) out.flags = out.flags.incl(NodeFlag.WhenRaiser);
					if (typed != null && readBool(arrHeap, objHeap, handle, "folded")) out.flags = out.flags.incl(NodeFlag.Folded);
					const declHandle = wireGet(arrHeap, objHeap, handle, "declSymHandle");
					if (declHandle.kind == RaiserValueKind.Int && declaresLocal(out)) {
						const declSym = boundSymAt(heapHandles(objHeap), declHandle.intVal as int32);
						if (declSym != null) _wireDeclared.set(out, declSym);
					}
				}
				return out;
			}
			if (typedArrayElement(t) != null && holdsOnlyTypedArrayFields(handle, objHeap)) return typedArrayConstruction(handle, t!, objHeap, arrHeap, fallbackLoc);
			// No "kind" field — fall back to ObjectLiteral
			return deserializeObjectLiteral(handle, t, objHeap, arrHeap, fallbackLoc);
		},
		_ => fromTemplate(mkNull(fallbackLoc)),
	};
}

const TYPED_ARRAY_FIELDS: readonly string[] = ["storage", "byteStart", "count", "data"];

function holdsOnlyTypedArrayFields(handle: int64, objHeap: RaiserObjectHeap): boolean {
	const count = heapObjectFieldCount(objHeap, handle);
	for (let i = 0; i < count; i += 1) {
		if (!TYPED_ARRAY_FIELDS.includes(heapObjectFieldNameAt(objHeap, handle, i as int64))) return false;
	}
	return true;
}

// A typed array has no literal form, because its constructor sets the address it reads its bytes through:
// it comes back as `new C(Uint8Array.from([bytes]).buffer, byteStart, count)` over a copy of the bytes it views.
function typedArrayConstruction(handle: int64, t: Type, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, loc: SourceLocation): Node {
	const storage = wireGet(arrHeap, objHeap, handle, "storage");
	if (storage.kind != RaiserValueKind.Object) throw new Error(`internal: a typed array value at ${loc.line}:${loc.column} has no storage`);
	const store = wireGet(arrHeap, objHeap, storage.intVal, "store");
	const bytes = store.kind == RaiserValueKind.Object
		? wireGet(arrHeap, objHeap, wireGet(arrHeap, objHeap, store.intVal, "payload").intVal, "bytes")
		: wireGet(arrHeap, objHeap, storage.intVal, "own");
	if (bytes.kind != RaiserValueKind.Array) throw new Error(`internal: a typed array value at ${loc.line}:${loc.column} has no byte array`);
	const elements: Node[] = [];
	for (let i = 0; i < heapArrayLen(arrHeap, bytes.intVal); i += 1) elements.push(mkInt(heapArrayGet(arrHeap, bytes.intVal, i).intVal, loc));
	const from = createNodeAt(NodeKind.MemberExpr, { object: createNodeAt(NodeKind.Identifier, { name: "Uint8Array" }, loc), property: "from", isOptional: false }, loc);
	const raw = createNodeAt(NodeKind.CallExpr, { callee: from, arguments: [createNodeAt(NodeKind.ArrayLiteral, { elements }, loc)], isDirectCall: true, resolvedOverloadIdx: -1 }, loc);
	const buffer = createNodeAt(NodeKind.MemberExpr, { object: raw, property: "buffer", isOptional: false }, loc);
	const target = t.kind == TypeKind.Ref && t.typeReturn != null ? t.typeReturn : t;
	if (target.sym == null) throw new Error(`internal: a typed array value at ${loc.line}:${loc.column} has a type with no class symbol`);
	const cls = createNodeAt(NodeKind.Identifier, { name: target.sym.name }, loc);
	cls.resolvedSym = target.sym;
	cls.flags = cls.flags.incl(NodeFlag.BoundSym);
	const at = [buffer, mkInt(wireGet(arrHeap, objHeap, handle, "byteStart").intVal, loc), mkInt(wireGet(arrHeap, objHeap, handle, "count").intVal, loc)];
	return fromTemplate(createNodeAt(NodeKind.NewExpr, { newCallee: cls, newArguments: at, allocOnly: false }, loc));
}

function fromTemplate(n: Node): Node {
	n.flags = n.flags.incl(NodeFlag.FromTemplate);
	return n;
}

function deserializeObjectLiteral(handle: int64, shape: Type | null, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, loc: SourceLocation): Node {
	const record = materialType(shape);
	const keys: string[] = [];
	const values: Node[] = [];
	const count = heapObjectFieldCount(objHeap, handle);
	for (let i = 0; i < count; i += 1) {
		const name = heapObjectFieldNameAt(objHeap, handle, i as int64);
		keys.push(name);
		values.push(valueToTypedNode(heapObjectFieldValueAt(arrHeap, objHeap, handle, i as int64), record != null && record.kind == TypeKind.Struct ? fieldTypeIn(record, name) : null, objHeap, arrHeap, loc));
	}
	return fromTemplate(createNodeAt(NodeKind.ObjectLiteral, { properties: values, keys, keyLocations: [] }, loc));
}

const PARSER_NODE_FLAGS: BitSet<NodeFlag> = NodeFlag.QuoteSplice | NodeFlag.ExportDefault | NodeFlag.ExternC | NodeFlag.Converter | NodeFlag.StaticStorage | NodeFlag.Parenthesized | NodeFlag.WhenPicked | NodeFlag.ExplicitDeref | NodeFlag.CommaWritten | NodeFlag.Accessor | NodeFlag.AutoAccessor | NodeFlag.ContinuesList | NodeFlag.ValueUnion | NodeFlag.WhenDeferred | NodeFlag.OptionalChainEnd | NodeFlag.TypeModifier | NodeFlag.Optional | NodeFlag.OptionalLink | NodeFlag.Abstract | NodeFlag.TemplateStep;

export interface WireRefusal {
	message: string;
	location: SourceLocation;
}

let _wireRefusals: WireRefusal[] = [];

export function takeWireRefusals(): WireRefusal[] {
	const taken = _wireRefusals;
	_wireRefusals = [];
	return taken;
}

const WIRE_INT_FLOOR: number = -9223372036854775808.0;
const WIRE_UINT_CEILING: number = 18446744073709551616.0;
const WIRE_INT_CEILING: number = 9223372036854775808.0;

function contradictoryNumber(isFloat: boolean, raw: RaiserValue, exact: RaiserValue, value: number): string {
	if (isFloat) {
		return exact.kind == RaiserValueKind.Int ? "a NumberLiteral declares isFloat: true and intVal " + exact.intVal + ", and a float literal has no integer value — drop intVal, or set isFloat: false" : "";
	}
	if (raw.kind == RaiserValueKind.Float && (Math.floor(value) != value || value == Infinity || value == -Infinity)) {
		return "a NumberLiteral declares isFloat: false, and its value " + value + " is not an integer — set isFloat: true, or give an integer value";
	}
	if (raw.kind == RaiserValueKind.Float && exact.kind != RaiserValueKind.Int && (value < WIRE_INT_FLOOR || value >= WIRE_UINT_CEILING)) {
		return "a NumberLiteral declares isFloat: false, and its value " + value + " is outside the 64-bit integer range — set isFloat: true, or give intVal";
	}
	if (raw.kind != RaiserValueKind.Nil && exact.kind == RaiserValueKind.Int && (exact.intVal as float64) != value && ((exact.intVal as uint64) as float64) != value) {
		return "a NumberLiteral declares intVal " + exact.intVal + " and value " + value + " — give both the same integer";
	}
	return "";
}

export function wireLiteralIsFloat(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): boolean {
	const declared = wireGet(arrHeap, objHeap, h, "isFloat");
	return declared.kind == RaiserValueKind.Nil ? wireGet(arrHeap, objHeap, h, "value").kind == RaiserValueKind.Float : readBool(arrHeap, objHeap, h, "isFloat");
}

export function wireLiteralIntegerRefusal(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): string {
	return contradictoryNumber(wireLiteralIsFloat(arrHeap, objHeap, h), wireGet(arrHeap, objHeap, h, "value"), wireGet(arrHeap, objHeap, h, "intVal"), readFloat(arrHeap, objHeap, h, "value"));
}

export function wireLiteralFloat(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): number {
	return readFloat(arrHeap, objHeap, h, "value");
}

export function wireLiteralInteger(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): int64 {
	return wireInteger(wireGet(arrHeap, objHeap, h, "value"), wireGet(arrHeap, objHeap, h, "intVal"), readFloat(arrHeap, objHeap, h, "value"));
}

function wireInteger(raw: RaiserValue, exact: RaiserValue, value: number): int64 {
	if (exact.kind == RaiserValueKind.Int) return exact.intVal;
	if (raw.kind == RaiserValueKind.Int) return raw.intVal;
	return value >= WIRE_INT_CEILING ? int64Bits(value as uint64) : value as int64;
}

function literalBits(d: NumberLiteralData): int64 {
	if ((d.intVal as float64) == d.value || (d.intVal < 0 && d.value > 0)) return d.intVal;
	return d.value as int64;
}

// Reconstruct a Node from a serialized heap object.
// MAINTENANCE: This is the exact mirror of nodeToValue above. Field names MUST match.
// When you add a field to nodeToValue, add the corresponding read here.
function readNodeFromObject(h: int64, kind: NodeKind, objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, fallbackLoc: SourceLocation): Node {
	const loc = readLoc(arrHeap, objHeap, h);
	return match (kind) {
		// === Literals ===
		NodeKind.NumberLiteral => {
			const raw = wireGet(arrHeap, objHeap, h, "value");
			const value = readFloat(arrHeap, objHeap, h, "value");
			const isFloat = wireLiteralIsFloat(arrHeap, objHeap, h);
			const exact = wireGet(arrHeap, objHeap, h, "intVal");
			const contradiction = contradictoryNumber(isFloat, raw, exact, value);
			if (contradiction != "") _wireRefusals.push({ message: contradiction, location: loc });
			const intVal = isFloat || contradiction != "" ? 0 as int64 : wireInteger(raw, exact, value);
			return createNodeAt(NodeKind.NumberLiteral, { value, isFloat, intVal, isBitPattern: readBool(arrHeap, objHeap, h, "isBitPattern"), outOfRangeText: readStr(objHeap, arrHeap, h, "outOfRangeText") }, loc);
		},
		NodeKind.StringLiteral => {
			return createNodeAt(NodeKind.StringLiteral, { value: readStr(objHeap, arrHeap, h, "value") }, loc);
		},
		NodeKind.BooleanLiteral => {
			return createNodeAt(NodeKind.BooleanLiteral, { boolValue: readBool(arrHeap, objHeap, h, "boolValue") }, loc);
		},
		NodeKind.NullLiteral => {
			return createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, loc);
		},
		NodeKind.BigIntLiteral => {
			return createNodeAt(NodeKind.BigIntLiteral, { bigintValue: readStr(objHeap, arrHeap, h, "bigintValue") }, loc);
		},
		NodeKind.RegexLiteral => {
			return createNodeAt(NodeKind.RegexLiteral, { regexPattern: readStr(objHeap, arrHeap, h, "regexPattern") }, loc);
		},

		// === Identifier ===
		NodeKind.Identifier => {
			const n = createNodeAt(NodeKind.Identifier, { name: gensymName(arrHeap, objHeap, h, readStr(objHeap, arrHeap, h, "name")) }, loc);
			const hv = wireGet(arrHeap, objHeap, h, "symHandle");
			const bound = hv.kind == RaiserValueKind.Int ? boundSymAt(heapHandles(objHeap), hv.intVal as int32) : null;
			if (bound != null) {
				n.resolvedSym = bound;
				n.flags = n.flags.incl(NodeFlag.BoundSym);
			}
			return n;
		},

		// === Binary/Unary/Update ===
		NodeKind.BinaryExpr => {
			const operator = readStr(objHeap, arrHeap, h, "operator");
			const left = readNode(objHeap, arrHeap, h, "left", loc);
			const right = readNode(objHeap, arrHeap, h, "right", loc);
			return createNodeAt(NodeKind.BinaryExpr, { operator, left, right }, loc);
		},
		NodeKind.UnaryExpr => {
			const unaryOp = readStr(objHeap, arrHeap, h, "unaryOp");
			const operand = readNode(objHeap, arrHeap, h, "operand", loc);
			return createNodeAt(NodeKind.UnaryExpr, { unaryOp, operand }, loc);
		},
		NodeKind.UpdateExpr => {
			const updateOp = readStr(objHeap, arrHeap, h, "updateOp");
			const updateArg = readNode(objHeap, arrHeap, h, "updateArg", loc);
			const isPrefix = readBool(arrHeap, objHeap, h, "isPrefix");
			return createNodeAt(NodeKind.UpdateExpr, { updateOp, updateArg, isPrefix }, loc);
		},

		// === Call/Member/Access ===
		NodeKind.CallExpr => {
			const callee = readNode(objHeap, arrHeap, h, "callee", loc);
			const args = readNodes(objHeap, arrHeap, h, "arguments", loc);
			const call = createNodeAt(NodeKind.CallExpr, {
				callee, arguments: args, isDirectCall: true, resolvedOverloadIdx: 0,
			}, loc);
			call.typeArg = readStr(objHeap, arrHeap, h, "typeArg");
			if (call.typeArg != "" && callee.kind == NodeKind.Identifier && callee.resolvedSym != null
					&& callee.resolvedSym.instantiatedFrom != null) {
				callee.resolvedSym = callee.resolvedSym.instantiatedFrom;
			}
			return call;
		},
		NodeKind.MemberExpr => {
			const object = readNode(objHeap, arrHeap, h, "object", loc);
			const property = readStr(objHeap, arrHeap, h, "property");
			const isOptional = readBool(arrHeap, objHeap, h, "isOptional");
			return createNodeAt(NodeKind.MemberExpr, { object, property, isOptional }, loc);
		},
		NodeKind.ArrayAccess => {
			const array = readNode(objHeap, arrHeap, h, "array", loc);
			const index = readNode(objHeap, arrHeap, h, "index", loc);
			return createNodeAt(NodeKind.ArrayAccess, { array, index }, loc);
		},

		// === Collection literals ===
		NodeKind.ObjectLiteral => {
			const properties = readNodes(objHeap, arrHeap, h, "properties", loc);
			const keys = readStrs(objHeap, arrHeap, h, "keys");
			const keyLocations = readLocs(objHeap, arrHeap, h, "keyLocations");
			return createNodeAt(NodeKind.ObjectLiteral, { properties, keys, keyLocations }, loc);
		},
		NodeKind.ArrayLiteral => {
			const elements = readNodes(objHeap, arrHeap, h, "elements", loc);
			return createNodeAt(NodeKind.ArrayLiteral, { elements }, loc);
		},

		// === Function expressions ===
		NodeKind.ArrowFunction => {
			const arrowParams = gensymNames(arrHeap, objHeap, h, readStrs(objHeap, arrHeap, h, "arrowParams"));
			const arrowParamTypes = readStrs(objHeap, arrHeap, h, "arrowParamTypes");
			annotateUnwrittenParams(arrHeap, objHeap, h, arrowParamTypes);
			const arrowBody = readNode(objHeap, arrHeap, h, "arrowBody", loc);
			const arrowFlags = readStr(objHeap, arrHeap, h, "arrowFlags");
			const arrowReturnType = readStr(objHeap, arrHeap, h, "arrowReturnType");
			// A macro that builds an arrow may leave arrowDefaults short; the missing defaults are none.
			const arrowDefaults = readDefaults(objHeap, arrHeap, h, "arrowDefaults", loc);
			while (arrowDefaults.length < arrowParams.length) arrowDefaults.push(null as unknown as Node);
			rebindRedeclaredLocals(wireParamSyms(objHeap, arrHeap, h), arrowBody);
			return createNodeAt(NodeKind.ArrowFunction, {
				arrowParams, arrowParamTypes, arrowBody, arrowFlags, arrowReturnType,
				arrowDefaults,
			}, loc);
		},
		NodeKind.FunctionExpr => {
			const funcExprParams = gensymNames(arrHeap, objHeap, h, readStrs(objHeap, arrHeap, h, "funcExprParams"));
			const funcExprParamTypes = readStrs(objHeap, arrHeap, h, "funcExprParamTypes");
			annotateUnwrittenParams(arrHeap, objHeap, h, funcExprParamTypes);
			const funcExprBody = readNode(objHeap, arrHeap, h, "funcExprBody", loc);
			const funcExprFlags = readStr(objHeap, arrHeap, h, "funcExprFlags");
			const funcExprReturnType = readStr(objHeap, arrHeap, h, "funcExprReturnType");
			const funcExprDefaults = readDefaults(objHeap, arrHeap, h, "funcExprDefaults", loc);
			while (funcExprDefaults.length < funcExprParams.length) funcExprDefaults.push(null as unknown as Node);
			rebindRedeclaredLocals(wireParamSyms(objHeap, arrHeap, h), funcExprBody);
			return createNodeAt(NodeKind.FunctionExpr, {
				funcExprParams, funcExprParamTypes, funcExprBody, funcExprFlags, funcExprReturnType, funcExprDefaults,
			}, loc);
		},

		// === Other expressions ===
		NodeKind.TypeAssertion => {
			const asExpr = readNode(objHeap, arrHeap, h, "asExpr", loc);
			const asType = readStr(objHeap, arrHeap, h, "asType");
			return createNodeAt(NodeKind.TypeAssertion, { asExpr, asType }, loc);
		},
		NodeKind.ConditionalExpr => {
			const ternaryCondition = readNode(objHeap, arrHeap, h, "ternaryCondition", loc);
			const ternaryConsequent = readNode(objHeap, arrHeap, h, "ternaryConsequent", loc);
			const ternaryAlternate = readNode(objHeap, arrHeap, h, "ternaryAlternate", loc);
			return createNodeAt(NodeKind.ConditionalExpr, {
				ternaryCondition, ternaryConsequent, ternaryAlternate,
			}, loc);
		},
		NodeKind.SpreadExpr => {
			const spreadArg = readNode(objHeap, arrHeap, h, "spreadArg", loc);
			return createNodeAt(NodeKind.SpreadExpr, { spreadArg }, loc);
		},
		NodeKind.NewExpr => {
			const newCallee = readNode(objHeap, arrHeap, h, "newCallee", loc);
			const newArguments = readNodes(objHeap, arrHeap, h, "newArguments", loc);
			const created = createNodeAt(NodeKind.NewExpr, { newCallee, newArguments, allocOnly: false }, loc);
			created.typeArg = readStr(objHeap, arrHeap, h, "typeArg");
			return created;
		},
		NodeKind.TryExpr => {
			const tryArg = readNode(objHeap, arrHeap, h, "tryArg", loc);
			const hasCatch = readBool(arrHeap, objHeap, h, "hasCatch");
			const catchVal = hasCatch ? readNode(objHeap, arrHeap, h, "catchVal", loc) : (null as unknown as Node);
			return createNodeAt(NodeKind.TryExpr, { tryArg, hasCatch, catchVal }, loc);
		},
		NodeKind.MatchExpr => {
			const matchDisc = readNode(objHeap, arrHeap, h, "matchDisc", loc);
			const matchCases = readNodes(objHeap, arrHeap, h, "matchCases", loc);
			return createNodeAt(NodeKind.MatchExpr, { matchDisc, matchCases }, loc);
		},
		NodeKind.MatchCase => {
			const casePatterns = readNodes(objHeap, arrHeap, h, "casePatterns", loc);
			const caseGuard = readNode(objHeap, arrHeap, h, "caseGuard", loc);
			const caseBody = readNode(objHeap, arrHeap, h, "caseBody", loc);
			return createNodeAt(NodeKind.MatchCase, {
				casePatterns, caseGuard, caseBody,
			}, loc);
		},
		NodeKind.AwaitExpr => {
			const awaitArg = readNode(objHeap, arrHeap, h, "awaitArg", loc);
			return createNodeAt(NodeKind.AwaitExpr, { awaitArg }, loc);
		},
		NodeKind.YieldExpr => {
			const yieldArg = readNode(objHeap, arrHeap, h, "yieldArg", loc);
			const isDelegate = readBool(arrHeap, objHeap, h, "isDelegate");
			return createNodeAt(NodeKind.YieldExpr, { yieldArg, isDelegate }, loc);
		},
		NodeKind.MoveExpr => {
			const moveArg = readNode(objHeap, arrHeap, h, "moveArg", loc);
			return createNodeAt(NodeKind.MoveExpr, { moveArg }, loc);
		},
		NodeKind.OutExpr => {
			const outArg = readNode(objHeap, arrHeap, h, "outArg", loc);
			return createNodeAt(NodeKind.OutExpr, { outArg }, loc);
		},
		NodeKind.SizeofExpr => {
			return createNodeAt(NodeKind.SizeofExpr, { sizeofType: readStr(objHeap, arrHeap, h, "sizeofType") }, loc);
		},
		NodeKind.HiddenDeref => {
			const expr = readNode(objHeap, arrHeap, h, "expr", loc);
			return createNodeAt(NodeKind.HiddenDeref, { expr }, loc);
		},
		NodeKind.QuoteExpr => {
			const quoteBody = readNode(objHeap, arrHeap, h, "quoteBody", loc);
			return createNodeAt(NodeKind.QuoteExpr, { quoteBody }, loc);
		},
		NodeKind.ComptimeBlock => {
			const comptimeBody = readNode(objHeap, arrHeap, h, "comptimeBody", loc);
			return createNodeAt(NodeKind.ComptimeBlock, { comptimeBody }, loc);
		},
		NodeKind.TypeAnnotation => {
			return createNodeAt(NodeKind.TypeAnnotation, { annotationType: readStr(objHeap, arrHeap, h, "annotationType") }, loc);
		},

		// === Patterns ===
		NodeKind.ArrayPattern => {
			const patternElements = readNodes(objHeap, arrHeap, h, "patternElements", loc);
			const hasRestElement = readBool(arrHeap, objHeap, h, "hasRestElement");
			const patternDefaults = readDefaults(objHeap, arrHeap, h, "patternDefaults", loc);
			return createNodeAt(NodeKind.ArrayPattern, { patternElements, hasRestElement, patternDefaults }, loc);
		},
		NodeKind.ObjectPattern => {
			const patternProps = readNodes(objHeap, arrHeap, h, "patternProps", loc);
			const hasRestProp = readBool(arrHeap, objHeap, h, "hasRestProp");
			return createNodeAt(NodeKind.ObjectPattern, { patternProps, hasRestProp }, loc);
		},
		NodeKind.ObjectPatternProp => {
			const propKey = readStr(objHeap, arrHeap, h, "propKey");
			const propAlias = readNode(objHeap, arrHeap, h, "propAlias", loc);
			const propDefault = readNode(objHeap, arrHeap, h, "propDefault", loc);
			return createNodeAt(NodeKind.ObjectPatternProp, { propKey, propAlias, propDefault }, loc);
		},
		NodeKind.DestructuringDecl => {
			const destrPattern = readNode(objHeap, arrHeap, h, "destrPattern", loc);
			const destrInit = readNode(objHeap, arrHeap, h, "destrInit", loc);
			const destrIsConst = readBool(arrHeap, objHeap, h, "destrIsConst");
			const destrType = readStr(objHeap, arrHeap, h, "destrType");
			return createNodeAt(NodeKind.DestructuringDecl, { destrPattern, destrInit, destrIsConst, destrType }, loc);
		},

		// === Statements ===
		NodeKind.ExprStmt => {
			const expr = readNode(objHeap, arrHeap, h, "expr", loc);
			return createNodeAt(NodeKind.ExprStmt, { expr }, loc);
		},
		NodeKind.ReturnStmt => {
			const argument = readNode(objHeap, arrHeap, h, "argument", loc);
			return createNodeAt(NodeKind.ReturnStmt, { argument }, loc);
		},
		NodeKind.ThrowStmt => {
			const throwArg = readNode(objHeap, arrHeap, h, "throwArg", loc);
			return createNodeAt(NodeKind.ThrowStmt, { throwArg }, loc);
		},
		NodeKind.DeferStmt => {
			const deferExpr = readNode(objHeap, arrHeap, h, "deferExpr", loc);
			return createNodeAt(NodeKind.DeferStmt, { deferExpr }, loc);
		},
		NodeKind.BlockStmt => {
			const statements = readStatements(objHeap, arrHeap, h, "statements", loc);
			return createNodeAt(NodeKind.BlockStmt, { statements }, loc);
		},
		NodeKind.VariableDecl => {
			const declName = gensymName(arrHeap, objHeap, h, readStr(objHeap, arrHeap, h, "declName"));
			const declType = readStr(objHeap, arrHeap, h, "declType");
			const initializer = readNode(objHeap, arrHeap, h, "initializer", loc);
			const declKind = readInt(arrHeap, objHeap, h, "declKind") as DeclKind;
			return createNodeAt(NodeKind.VariableDecl, {
				declName, declType, initializer, declKind, nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc),
			}, loc);
		},
		NodeKind.IfStmt => {
			const condition = readNode(objHeap, arrHeap, h, "condition", loc);
			const consequent = readNode(objHeap, arrHeap, h, "consequent", loc);
			// The parser gives an else-less `if` an EMPTY block, never null, and
			// every later pass walks `alternate` on that invariant.
			let alternate = readNode(objHeap, arrHeap, h, "alternate", loc);
			if (alternate == null) alternate = createNodeAt(NodeKind.BlockStmt, { statements: [] }, loc);
			return createNodeAt(NodeKind.IfStmt, { condition, consequent, alternate }, loc);
		},
		NodeKind.WhileStmt => {
			const whileCondition = readNode(objHeap, arrHeap, h, "whileCondition", loc);
			const whileBody = readNode(objHeap, arrHeap, h, "whileBody", loc);
			return createNodeAt(NodeKind.WhileStmt, { whileCondition, whileBody, whileLabel: readStr(objHeap, arrHeap, h, "whileLabel"), unrollHint: false }, loc);
		},
		NodeKind.DoWhileStmt => {
			const doBody = readNode(objHeap, arrHeap, h, "doBody", loc);
			const doCondition = readNode(objHeap, arrHeap, h, "doCondition", loc);
			return createNodeAt(NodeKind.DoWhileStmt, { doBody, doCondition, dwLabel: readStr(objHeap, arrHeap, h, "dwLabel"), dwSwitchWrapper: false }, loc);
		},
		NodeKind.ForStmt => {
			const forInit = readNode(objHeap, arrHeap, h, "forInit", loc);
			const forCondition = readNode(objHeap, arrHeap, h, "forCondition", loc);
			const forUpdate = readNode(objHeap, arrHeap, h, "forUpdate", loc);
			const forBody = readNode(objHeap, arrHeap, h, "forBody", loc);
			return createNodeAt(NodeKind.ForStmt, { forInit, forCondition, forUpdate, forBody, forLabel: readStr(objHeap, arrHeap, h, "forLabel"), unrollHint: false }, loc);
		},
		NodeKind.ForOfStmt => {
			const forOfBinding = gensymName(arrHeap, objHeap, h, readStr(objHeap, arrHeap, h, "forOfBinding"));
			const forOfIsConst = readBool(arrHeap, objHeap, h, "forOfIsConst");
			const forOfIterable = readNode(objHeap, arrHeap, h, "forOfIterable", loc);
			const forOfBody = readNode(objHeap, arrHeap, h, "forOfBody", loc);
			const forOfPattern = readNode(objHeap, arrHeap, h, "forOfPattern", loc);
			return createNodeAt(NodeKind.ForOfStmt, {
				forOfBinding, forOfIsConst, forOfIterable, forOfBody,
				forOfPattern, bindingLocation: readLocOr(objHeap, arrHeap, h, "bindingLocation", loc), forOfLabel: readStr(objHeap, arrHeap, h, "forOfLabel"), forOfAwait: readBool(arrHeap, objHeap, h, "forOfAwait"), unrollHint: false,
			}, loc);
		},
		NodeKind.ForInStmt => {
			const forInBinding = gensymName(arrHeap, objHeap, h, readStr(objHeap, arrHeap, h, "forInBinding"));
			const forInIsConst = readBool(arrHeap, objHeap, h, "forInIsConst");
			const forInObject = readNode(objHeap, arrHeap, h, "forInObject", loc);
			const forInBody = readNode(objHeap, arrHeap, h, "forInBody", loc);
			return createNodeAt(NodeKind.ForInStmt, { forInBinding, forInIsConst, forInObject, forInBody, forInLabel: readStr(objHeap, arrHeap, h, "forInLabel") }, loc);
		},
		NodeKind.BreakStmt => {
			return createNodeAt(NodeKind.BreakStmt, { breakLabel: readStr(objHeap, arrHeap, h, "breakLabel") }, loc);
		},
		NodeKind.ContinueStmt => {
			return createNodeAt(NodeKind.ContinueStmt, { continueLabel: readStr(objHeap, arrHeap, h, "continueLabel") }, loc);
		},
		NodeKind.UnreachableStmt => {
			return createNodeAt(NodeKind.UnreachableStmt, { unreachableMsg: readStr(objHeap, arrHeap, h, "unreachableMsg") }, loc);
		},
		NodeKind.SwitchStmt => {
			const switchDisc = readNode(objHeap, arrHeap, h, "switchDisc", loc);
			const switchCases = readNodes(objHeap, arrHeap, h, "switchCases", loc);
			return createNodeAt(NodeKind.SwitchStmt, { switchDisc, switchCases, switchLowered: false }, loc);
		},
		NodeKind.SwitchCase => {
			const caseTests = readNodes(objHeap, arrHeap, h, "caseTests", loc);
			const caseStmts = readStatements(objHeap, arrHeap, h, "caseStmts", loc);
			const isDefault = readBool(arrHeap, objHeap, h, "isDefault");
			return createNodeAt(NodeKind.SwitchCase, { caseTests, caseStmts, isDefault }, loc);
		},
		NodeKind.MatchStmt => {
			const matchStmtDisc = readNode(objHeap, arrHeap, h, "matchStmtDisc", loc);
			const matchStmtCases = readNodes(objHeap, arrHeap, h, "matchStmtCases", loc);
			return createNodeAt(NodeKind.MatchStmt, { matchStmtDisc, matchStmtCases }, loc);
		},
		NodeKind.TryCatchStmt => {
			const tryBody = readNode(objHeap, arrHeap, h, "tryBody", loc);
			const catchName = gensymName(arrHeap, objHeap, h, readStr(objHeap, arrHeap, h, "catchName"));
			const catchBody = readNode(objHeap, arrHeap, h, "catchBody", loc);
			const finallyBody = readNode(objHeap, arrHeap, h, "finallyBody", loc);
			return createNodeAt(NodeKind.TryCatchStmt, {
				tryBody, catchName, catchBody, finallyBody,
				hasCatchClause: readBool(arrHeap, objHeap, h, "hasCatchClause"),
				catchBindingLocation: readLocOr(objHeap, arrHeap, h, "catchBindingLocation", loc),
			}, loc);
		},

		// === Declarations ===
		NodeKind.FunctionDecl => {
			const fnName = readStr(objHeap, arrHeap, h, "fnName");
			const params = gensymNames(arrHeap, objHeap, h, readStrs(objHeap, arrHeap, h, "params"));
			const fnParamTypes = readStrs(objHeap, arrHeap, h, "fnParamTypes");
			const fnBody = readNode(objHeap, arrHeap, h, "fnBody", loc);
			const fnFlags = readStr(objHeap, arrHeap, h, "fnFlags");
			const fnReturnType = readStr(objHeap, arrHeap, h, "fnReturnType");
			rebindRedeclaredLocals(wireParamSyms(objHeap, arrHeap, h), fnBody);
			const fnDefaults = readDefaults(objHeap, arrHeap, h, "fnDefaults", loc);
			return createNodeAt(NodeKind.FunctionDecl, {
				fnName, params, fnParamTypes, fnBody, fnFlags, fnReturnType,
				fnDefaults, nativeName: readStr(objHeap, arrHeap, h, "nativeName"), nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc),
			}, loc);
		},
		NodeKind.ImportDecl => {
			const importNames = readStrs(objHeap, arrHeap, h, "importNames");
			const importAliases = readStrs(objHeap, arrHeap, h, "importAliases");
			const importSource = readStr(objHeap, arrHeap, h, "importSource");
			const importTypeNames = readStrs(objHeap, arrHeap, h, "importTypeNames");
			return createNodeAt(NodeKind.ImportDecl, {
				importNames, importAliases, importSource, importTypeNames,
				nameLocations: readLocs(objHeap, arrHeap, h, "nameLocations"), aliasLocations: readLocs(objHeap, arrHeap, h, "aliasLocations"),
			}, loc);
		},
		NodeKind.ExportDecl => {
			const exportedDecl = readNode(objHeap, arrHeap, h, "exportedDecl", loc);
			return createNodeAt(NodeKind.ExportDecl, { exportedDecl }, loc);
		},
		NodeKind.TypeAliasDecl => {
			const aliasName = readStr(objHeap, arrHeap, h, "aliasName");
			const aliasType = readStr(objHeap, arrHeap, h, "aliasType");
			const aliasIsDistinct = readBool(arrHeap, objHeap, h, "aliasIsDistinct");
			return createNodeAt(NodeKind.TypeAliasDecl, {
				aliasName, aliasType, aliasIsDistinct,
				aliasGenericParams: readStr(objHeap, arrHeap, h, "aliasGenericParams"),
				discriminantName: readStr(objHeap, arrHeap, h, "discriminantName"),
				discriminantType: readStr(objHeap, arrHeap, h, "discriminantType"),
				variantKeys: readStrs(objHeap, arrHeap, h, "variantKeys"),
				variantTypes: readStrs(objHeap, arrHeap, h, "variantTypes"),
				nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc),
			}, loc);
		},
		NodeKind.EnumDecl => {
			const enumName = readStr(objHeap, arrHeap, h, "enumName");
			const enumMembers = readStrs(objHeap, arrHeap, h, "enumMembers");
			return createNodeAt(NodeKind.EnumDecl, {
				enumName, enumMembers, enumValues: readNums(objHeap, arrHeap, h, "enumValues"),
				nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc), memberLocations: readLocs(objHeap, arrHeap, h, "memberLocations"), enumInits: [] as Node[],
			}, loc);
		},
		NodeKind.InterfaceDecl => {
			const interfaceName = readStr(objHeap, arrHeap, h, "interfaceName");
			const interfaceFields = readStrs(objHeap, arrHeap, h, "interfaceFields");
			const interfaceFieldTypes = readStrs(objHeap, arrHeap, h, "interfaceFieldTypes");
			const decl = createNodeAt(NodeKind.InterfaceDecl, {
				interfaceName, interfaceFields, interfaceFieldTypes,
				interfaceExtends: readStrs(objHeap, arrHeap, h, "interfaceExtends"),
				nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc),
				interfaceFieldVisibility: readStrs(objHeap, arrHeap, h, "interfaceFieldVisibility"),
				interfaceFieldDecorators: readFieldDecorators(objHeap, arrHeap, h, interfaceFields.length, loc),
				interfaceOptionalFields: readStrs(objHeap, arrHeap, h, "interfaceOptionalFields"),
				nativeName: readStr(objHeap, arrHeap, h, "nativeName"),
			}, loc);
			decl.typeArg = readStr(objHeap, arrHeap, h, "typeArg");
			return decl;
		},
		NodeKind.StructDecl => {
			const interfaceName = readStr(objHeap, arrHeap, h, "interfaceName");
			const interfaceFields = readStrs(objHeap, arrHeap, h, "interfaceFields");
			const interfaceFieldTypes = readStrs(objHeap, arrHeap, h, "interfaceFieldTypes");
			const decl = createNodeAt(NodeKind.StructDecl, {
				interfaceName, interfaceFields, interfaceFieldTypes,
				interfaceExtends: readStrs(objHeap, arrHeap, h, "interfaceExtends"),
				nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc),
				interfaceFieldVisibility: readStrs(objHeap, arrHeap, h, "interfaceFieldVisibility"),
				interfaceFieldDecorators: readFieldDecorators(objHeap, arrHeap, h, interfaceFields.length, loc),
				interfaceOptionalFields: readStrs(objHeap, arrHeap, h, "interfaceOptionalFields"),
				nativeName: readStr(objHeap, arrHeap, h, "nativeName"),
			}, loc);
			decl.typeArg = readStr(objHeap, arrHeap, h, "typeArg");
			return decl;
		},
		NodeKind.ClassDecl => {
			const className = readStr(objHeap, arrHeap, h, "className");
			const classExtends = readStr(objHeap, arrHeap, h, "classExtends");
			const classBody = readNodes(objHeap, arrHeap, h, "classBody", loc);
			const classImplements = readStrs(objHeap, arrHeap, h, "classImplements");
			const decl = createNodeAt(NodeKind.ClassDecl, {
				className, classExtends, classBody, nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc), classImplements,
			}, loc);
			decl.typeArg = readStr(objHeap, arrHeap, h, "typeArg");
			return decl;
		},
		NodeKind.ActorDecl => {
			const actorName = readStr(objHeap, arrHeap, h, "actorName");
			const actorBody = readNodes(objHeap, arrHeap, h, "actorBody", loc);
			const decl = createNodeAt(NodeKind.ActorDecl, { actorName, actorBody, nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc) }, loc);
			decl.typeArg = readStr(objHeap, arrHeap, h, "typeArg");
			return decl;
		},
		NodeKind.PropertyDecl => {
			const propName = readStr(objHeap, arrHeap, h, "propName");
			const propType = readStr(objHeap, arrHeap, h, "propType");
			const propIsStatic = readBool(arrHeap, objHeap, h, "propIsStatic");
			const propIsReadonly = readBool(arrHeap, objHeap, h, "propIsReadonly");
			const propVisibility = readStr(objHeap, arrHeap, h, "propVisibility");
			const propInitializer = readNode(objHeap, arrHeap, h, "propInitializer", loc);
			return createNodeAt(NodeKind.PropertyDecl, {
				propName, propType, propIsStatic, propIsReadonly, propVisibility, propInitializer,
			}, loc);
		},
		NodeKind.MethodDecl => {
			const methodName = readStr(objHeap, arrHeap, h, "methodName");
			const methodParams = readStrs(objHeap, arrHeap, h, "methodParams");
			const methodParamTypes = readStrs(objHeap, arrHeap, h, "methodParamTypes");
			const methodBody = readNode(objHeap, arrHeap, h, "methodBody", loc);
			const methodIsStatic = readBool(arrHeap, objHeap, h, "methodIsStatic");
			const methodFlags = readStr(objHeap, arrHeap, h, "methodFlags");
			const methodVisibility = readStr(objHeap, arrHeap, h, "methodVisibility");
			const methodReturnType = readStr(objHeap, arrHeap, h, "methodReturnType");
			return createNodeAt(NodeKind.MethodDecl, {
				methodName, methodParams, methodParamTypes, methodBody,
				methodIsStatic, methodFlags, methodVisibility, methodReturnType,
				methodDefaults: readDefaults(objHeap, arrHeap, h, "methodDefaults", loc), nativeName: readStr(objHeap, arrHeap, h, "nativeName"), nameLocation: readLocOr(objHeap, arrHeap, h, "nameLocation", loc),
			}, loc);
		},
		NodeKind.ConstructorDecl => {
			const ctorParams = readStrs(objHeap, arrHeap, h, "ctorParams");
			const ctorParamTypes = readStrs(objHeap, arrHeap, h, "ctorParamTypes");
			const ctorBody = readNode(objHeap, arrHeap, h, "ctorBody", loc);
			return createNodeAt(NodeKind.ConstructorDecl, {
				ctorParams, ctorParamTypes, ctorBody, ctorDefaults: readDefaults(objHeap, arrHeap, h, "ctorDefaults", loc),
				ctorVisibility: readStr(objHeap, arrHeap, h, "ctorVisibility"),
				ctorParamProps: readDefaults(objHeap, arrHeap, h, "ctorParamProps", loc),
				ctorFlags: readStr(objHeap, arrHeap, h, "ctorFlags"),
			}, loc);
		},
		NodeKind.ExternDecl => {
			const externKind = readInt(arrHeap, objHeap, h, "externKind") as ExternKind;
			const externName = readStr(objHeap, arrHeap, h, "externName");
			const nativeName = readStr(objHeap, arrHeap, h, "nativeName");
			const externType = readStr(objHeap, arrHeap, h, "externType");
			return createNodeAt(NodeKind.ExternDecl, { externKind, externName, nativeName, externType }, loc);
		},
		NodeKind.MacroDecl => {
			const macroDeclName = readStr(objHeap, arrHeap, h, "macroDeclName");
			const macroDeclParams = readStrs(objHeap, arrHeap, h, "macroDeclParams");
			const macroDeclParamTypes = readStrs(objHeap, arrHeap, h, "macroDeclParamTypes");
			const macroDeclTypeParams = readStr(objHeap, arrHeap, h, "macroDeclTypeParams");
			const macroDeclReturnType = readStr(objHeap, arrHeap, h, "macroDeclReturnType");
			const macroDeclBody = readNode(objHeap, arrHeap, h, "macroDeclBody", loc);
			return createNodeAt(NodeKind.MacroDecl, { macroDeclName, macroDeclParams, macroDeclParamTypes, macroDeclTypeParams, macroDeclReturnType, macroDeclBody }, loc);
		},
		NodeKind.DecoratedDecl => {
			const decorators = readNodes(objHeap, arrHeap, h, "decorators", loc);
			const decoratedNode = readNode(objHeap, arrHeap, h, "decoratedNode", loc);
			return createNodeAt(NodeKind.DecoratedDecl, { decorators, decoratedNode }, loc);
		},
		NodeKind.MacroInvocation => {
			const macroName = readStr(objHeap, arrHeap, h, "macroName");
			const macroArgs = readNodes(objHeap, arrHeap, h, "macroArgs", loc);
			const macroHasParens = readBool(arrHeap, objHeap, h, "macroHasParens");
			return createNodeAt(NodeKind.MacroInvocation, { macroName, macroArgs, macroHasParens }, loc);
		},

		// === Testing ===
		NodeKind.TestDecl => {
			const testName = readStr(objHeap, arrHeap, h, "testName");
			const testBody = readNode(objHeap, arrHeap, h, "testBody", loc);
			return createNodeAt(NodeKind.TestDecl, { testName, testBody }, loc);
		},
		NodeKind.AssertStmt => {
			const assertExpr = readNode(objHeap, arrHeap, h, "assertExpr", loc);
			const assertSource = readStr(objHeap, arrHeap, h, "assertSource");
			const assertMessage = readStr(objHeap, arrHeap, h, "assertMessage");
			const assertMessageExpr = readNode(objHeap, arrHeap, h, "assertMessageExpr", loc);
			return createNodeAt(NodeKind.AssertStmt, { assertExpr, assertSource, assertMessage, assertMessageExpr }, loc);
		},

		// === Program ===
		NodeKind.Program => {
			const programStmts = readStatements(objHeap, arrHeap, h, "programStmts", loc);
			return createNodeAt(NodeKind.Program, { programStmts }, loc);
		},

		// === SpliceMany — A2 macro multi-decl emission ===
		NodeKind.SpliceMany => {
			const spliceNodes = readNodes(objHeap, arrHeap, h, "spliceNodes", loc);
			return createNodeAt(NodeKind.SpliceMany, { spliceNodes }, loc);
		},

		// === Type-AST kinds — V3: needed for nested-macro round-trip of type info ===
		// Symmetric with nodeToValue's type-AST cases + addKindFields in expand.ms.
		NodeKind.TypeObject => {
			const typExprFieldNames = readStrs(objHeap, arrHeap, h, "typExprFieldNames");
			const typExprFieldTypes = readNodes(objHeap, arrHeap, h, "typExprFieldTypes", loc);
			const typExprIndexKey = readNode(objHeap, arrHeap, h, "typExprIndexKey", loc);
			const typExprIndexValue = readNode(objHeap, arrHeap, h, "typExprIndexValue", loc);
			const typExprFieldDecorators = readNodeArrays(objHeap, arrHeap, h, "typExprFieldDecorators", loc);
			const typExprTypeName = readStr(objHeap, arrHeap, h, "typExprTypeName");
			return createNodeAt(NodeKind.TypeObject, {
				typExprFieldNames, typExprFieldTypes, typExprIndexKey, typExprIndexValue,
				typExprFieldDecorators, typExprTypeName,
				typExprOptionalFields: readStrs(objHeap, arrHeap, h, "typExprOptionalFields"),
			}, loc);
		},
		NodeKind.TypeArray => {
			const typExprElement = readNode(objHeap, arrHeap, h, "typExprElement", loc);
			const typExprSize = readInt(arrHeap, objHeap, h, "typExprSize");
			return createNodeAt(NodeKind.TypeArray, { typExprElement, typExprSize }, loc);
		},
		NodeKind.TypeGeneric => {
			const typExprBase = readNode(objHeap, arrHeap, h, "typExprBase", loc);
			const typExprArgs = readNodes(objHeap, arrHeap, h, "typExprArgs", loc);
			return createNodeAt(NodeKind.TypeGeneric, { typExprBase, typExprArgs }, loc);
		},
		NodeKind.TypeFunction => {
			const typExprParams = readNodes(objHeap, arrHeap, h, "typExprParams", loc);
			const typExprReturn = readNode(objHeap, arrHeap, h, "typExprReturn", loc);
			const typExprParamNames = readStrs(objHeap, arrHeap, h, "typExprParamNames");
			return createNodeAt(NodeKind.TypeFunction, { typExprParams, typExprReturn, typExprParamNames }, loc);
		},
		NodeKind.TypeUnion => {
			const typExprMembers = readNodes(objHeap, arrHeap, h, "typExprMembers", loc);
			const discFieldName = readStr(objHeap, arrHeap, h, "discFieldName");
			const variantKeys = readStrs(objHeap, arrHeap, h, "variantKeys");
			const discKind = readStr(objHeap, arrHeap, h, "discKind");
			return createNodeAt(NodeKind.TypeUnion, {
				typExprMembers, discFieldName, variantKeys, discKind,
			}, loc);
		},
		NodeKind.TypeIntersection => {
			const typExprMembers = readNodes(objHeap, arrHeap, h, "typExprMembers", loc);
			return createNodeAt(NodeKind.TypeIntersection, { typExprMembers }, loc);
		},

		// === JSX (compile-time only — reverse of nodeToValue JSX cases) ===
		NodeKind.JSXElement => {
			const jsxTag = readStr(objHeap, arrHeap, h, "jsxTag");
			const jsxAttrs = readNodes(objHeap, arrHeap, h, "jsxAttrs", loc);
			const jsxChildren = readNodes(objHeap, arrHeap, h, "jsxChildren", loc);
			const jsxSelfClosing = readBool(arrHeap, objHeap, h, "jsxSelfClosing");
			const element = createNodeAt(NodeKind.JSXElement, { jsxTag, jsxAttrs, jsxChildren, jsxSelfClosing }, loc);
			element.typeExpr = readNode(objHeap, arrHeap, h, "typeExpr", loc);
			return element;
		},
		NodeKind.JSXFragment => {
			const jsxFragChildren = readNodes(objHeap, arrHeap, h, "jsxFragChildren", loc);
			return createNodeAt(NodeKind.JSXFragment, { jsxFragChildren }, loc);
		},
		NodeKind.JSXText => {
			const jsxText = readStr(objHeap, arrHeap, h, "jsxText");
			return createNodeAt(NodeKind.JSXText, { jsxText }, loc);
		},
		NodeKind.JSXExpressionContainer => {
			const jsxExpr = readNode(objHeap, arrHeap, h, "jsxExpr", loc);
			return createNodeAt(NodeKind.JSXExpressionContainer, { jsxExpr }, loc);
		},
		NodeKind.JSXAttribute => {
			const jsxAttrName = readStr(objHeap, arrHeap, h, "jsxAttrName");
			const jsxAttrValue = readNode(objHeap, arrHeap, h, "jsxAttrValue", loc);
			return createNodeAt(NodeKind.JSXAttribute, { jsxAttrName, jsxAttrValue }, loc);
		},
		NodeKind.JSXSpreadAttribute => {
			const jsxSpreadArg = readNode(objHeap, arrHeap, h, "jsxSpreadArg", loc);
			return createNodeAt(NodeKind.JSXSpreadAttribute, { jsxSpreadArg }, loc);
		},
		NodeKind.ComputedProperty => {
			const computedKey = readNode(objHeap, arrHeap, h, "computedKey", loc);
			const computedValue = readNode(objHeap, arrHeap, h, "computedValue", loc);
			return createNodeAt(NodeKind.ComputedProperty, { computedKey, computedValue }, loc);
		},
		NodeKind.SatisfiesExpr => {
			const satisfiesExpr = readNode(objHeap, arrHeap, h, "satisfiesExpr", loc);
			const satisfiesType = readStr(objHeap, arrHeap, h, "satisfiesType");
			return createNodeAt(NodeKind.SatisfiesExpr, { satisfiesExpr, satisfiesType }, loc);
		},

		// Unknown kind — return a NullLiteral as safe fallback
		_ => createNodeAt(NodeKind.NullLiteral, { nullPlaceholder: true }, loc),
	};
}

// ===== Tests =====

test "NumberLiteral serialization" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(5, 10);
	const node = mkNumber(42, loc);
	const val = nodeToValue(node, objHeap, arrHeap);
	assert val.kind == RaiserValueKind.Object;
	const kindVal = wireGet(arrHeap, objHeap, val.intVal, "kind");
	assert kindVal.intVal == (NodeKind.NumberLiteral as int64);
	const numVal = wireGet(arrHeap, objHeap, val.intVal, "value");
	assert numVal.kind == RaiserValueKind.Int;
	assert numVal.intVal == 42;
	const exact = wireGet(arrHeap, objHeap, val.intVal, "intVal");
	assert exact.kind == RaiserValueKind.Int;
	assert exact.intVal == 42;
	const lineVal = wireGet(arrHeap, objHeap, val.intVal, "line");
	assert lineVal.intVal == 5;
}

test "NumberLiteral serialization — a float literal carries no intVal" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const node = createNode(NodeKind.NumberLiteral, { value: 3.5, isFloat: true, intVal: 0 as int64 }, synthToken(makeLoc(1, 0)));
	const val = nodeToValue(node, objHeap, arrHeap);
	assert wireGet(arrHeap, objHeap, val.intVal, "intVal").kind == RaiserValueKind.Nil;
}

test "NumberLiteral serialization — float stays float-boxed" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(1, 0);
	const node = createNode(NodeKind.NumberLiteral, { value: 3.5, isFloat: true, intVal: 0 as int64 }, synthToken(loc));
	const val = nodeToValue(node, objHeap, arrHeap);
	const numVal = wireGet(arrHeap, objHeap, val.intVal, "value");
	assert numVal.kind == RaiserValueKind.Float;
	assert numVal.floatVal == 3.5;
}

test "StringLiteral serialization" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(1, 0);
	const node = mkString("hello", loc);
	const val = nodeToValue(node, objHeap, arrHeap);
	assert val.kind == RaiserValueKind.Object;
	const kindVal = wireGet(arrHeap, objHeap, val.intVal, "kind");
	assert kindVal.intVal == (NodeKind.StringLiteral as int64);
	const strVal = wireGet(arrHeap, objHeap, val.intVal, "value");
	assert heapStringText(arrHeap, strVal) == "hello";
}

test "BooleanLiteral serialization" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(1, 0);
	const node = mkBool(true, loc);
	const val = nodeToValue(node, objHeap, arrHeap);
	assert val.kind == RaiserValueKind.Object;
	const kindVal = wireGet(arrHeap, objHeap, val.intVal, "kind");
	assert kindVal.intVal == (NodeKind.BooleanLiteral as int64);
	const bVal = wireGet(arrHeap, objHeap, val.intVal, "boolValue");
	assert bVal.intVal == 1;
}

test "Identifier serialization" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(1, 0);
	const node = createNode(NodeKind.Identifier, { name: "foo" }, synthToken(loc));
	const val = nodeToValue(node, objHeap, arrHeap);
	assert val.kind == RaiserValueKind.Object;
	const kindVal = wireGet(arrHeap, objHeap, val.intVal, "kind");
	assert kindVal.intVal == (NodeKind.Identifier as int64);
	const nameVal = wireGet(arrHeap, objHeap, val.intVal, "name");
	assert heapStringText(arrHeap, nameVal) == "foo";
}

test "BinaryExpr serialization" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(1, 0);
	const left = mkNumber(2, loc);
	const right = mkNumber(3, loc);
	const binNode = createNode(NodeKind.BinaryExpr, {
		operator: "+", left, right,
	}, synthToken(loc));
	const val = nodeToValue(binNode, objHeap, arrHeap);
	assert val.kind == RaiserValueKind.Object;
	const opVal = wireGet(arrHeap, objHeap, val.intVal, "operator");
	assert heapStringText(arrHeap, opVal) == "+";
	const leftVal = wireGet(arrHeap, objHeap, val.intVal, "left");
	assert leftVal.kind == RaiserValueKind.Object;
	const leftKind = wireGet(arrHeap, objHeap, leftVal.intVal, "kind");
	assert leftKind.intVal == (NodeKind.NumberLiteral as int64);
	const rightVal = wireGet(arrHeap, objHeap, val.intVal, "right");
	assert rightVal.kind == RaiserValueKind.Object;
	const rightKind = wireGet(arrHeap, objHeap, rightVal.intVal, "kind");
	assert rightKind.intVal == (NodeKind.NumberLiteral as int64);
}

// ===== Round-trip tests (Phase A3) =====

test "round-trip NumberLiteral" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = mkNumber(42, makeLoc(1, 0));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, orig.location);
	assert back.kind == NodeKind.NumberLiteral;
	const d = back.data as NumberLiteralData;
	assert d.value == 42;
}

test "round-trip NumberLiteral keeps an integer past 2^53 exact" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = createNode(NodeKind.NumberLiteral, { value: 9007199254740993 as number, isFloat: false, intVal: 9007199254740993 as int64 }, synthToken(makeLoc(1, 0)));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, orig.location);
	const d = back.data as NumberLiteralData;
	assert !d.isFloat;
	assert d.intVal == 9007199254740993;
}

test "round-trip NumberLiteral keeps an unsigned integer past 2^63 positive" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	for (const bits of [-9223372036854775807 - 1, -1] as int64[]) {
		const orig = createNode(NodeKind.NumberLiteral, { value: (bits as uint64) as number, isFloat: false, intVal: bits }, synthToken(makeLoc(1, 0)));
		const d = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, orig.location).data as NumberLiteralData;
		assert !d.isFloat;
		assert d.value > 0 && d.intVal == bits, `${d.value} ${d.intVal}`;
	}
	assert takeWireRefusals().length == 0;
}

test "round-trip NumberLiteral keeps an integral float a float" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = createNode(NodeKind.NumberLiteral, { value: 8.0, isFloat: true, intVal: 0 as int64 }, synthToken(makeLoc(1, 0)));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, orig.location);
	assert (back.data as NumberLiteralData).isFloat;
}

test "a NumberLiteral object that declares an integer is read as that integer" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const val = nodeToValue(mkNumber(0, makeLoc(1, 0)), objH, arrH);
	wireSet(arrH, objH, val.intVal, "value", raiserFloat(9007199254740992.0));
	wireSet(arrH, objH, val.intVal, "isFloat", raiserBool(false));
	wireSet(arrH, objH, val.intVal, "intVal", raiserInt(9007199254740993));
	const d = valueToNode(val, objH, arrH, makeLoc(1, 0)).data as NumberLiteralData;
	assert !d.isFloat;
	assert d.intVal == 9007199254740993;
	assert takeWireRefusals().length == 0;
}

function numberObject(objH: RaiserObjectHeap, arrH: RaiserArrayHeap, value: RaiserValue, isFloat: RaiserValue, intVal: RaiserValue): RaiserValue {
	const val = nodeToValue(mkNumber(0, makeLoc(1, 0)), objH, arrH);
	wireSet(arrH, objH, val.intVal, "value", value);
	wireSet(arrH, objH, val.intVal, "isFloat", isFloat);
	wireSet(arrH, objH, val.intVal, "intVal", intVal);
	return val;
}

test "a NumberLiteral object that contradicts itself is refused on the wire" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const cases = [
		{ obj: numberObject(objH, arrH, raiserFloat(3.5), raiserBool(false), raiserNil()), says: "declares isFloat: false, and its value 3.5 is not an integer" },
		{ obj: numberObject(objH, arrH, raiserFloat(2.5), raiserBool(true), raiserInt(7)), says: "declares isFloat: true and intVal 7" },
		{ obj: numberObject(objH, arrH, raiserInt(5), raiserBool(false), raiserInt(7)), says: "declares intVal 7 and value 5" },
		{ obj: numberObject(objH, arrH, raiserFloat(1.0 / 0.0), raiserBool(false), raiserNil()), says: "is not an integer" },
		{ obj: numberObject(objH, arrH, raiserFloat(1e30), raiserBool(false), raiserNil()), says: "is outside the 64-bit integer range" },
	];
	for (const c of cases) {
		valueToNode(c.obj, objH, arrH, makeLoc(1, 0));
		const refused = takeWireRefusals();
		assert refused.length == 1;
		assert refused[0].message.contains(c.says), refused[0].message;
	}
}

test "a NumberLiteral object whose fields agree crosses the wire unrefused" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const agreeing = [
		numberObject(objH, arrH, raiserFloat(18446744073709551615.0), raiserBool(false), raiserInt(-1)),
		numberObject(objH, arrH, raiserFloat(5.0), raiserBool(false), raiserNil()),
		numberObject(objH, arrH, raiserFloat(2.5), raiserBool(true), raiserNil()),
		numberObject(objH, arrH, raiserInt(7), raiserBool(false), raiserInt(7)),
		numberObject(objH, arrH, raiserFloat(1e300), raiserBool(true), raiserNil()),
	];
	for (const obj of agreeing) valueToNode(obj, objH, arrH, makeLoc(1, 0));
	assert takeWireRefusals().length == 0;
	const high = valueToNode(numberObject(objH, arrH, raiserFloat(18446744073709549568.0), raiserBool(false), raiserNil()), objH, arrH, makeLoc(1, 0)).data as NumberLiteralData;
	assert (high.intVal as uint64) == 18446744073709549568;
}

test "round-trip NumberLiteral keeps a float past int64 a float with no integer value" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = createNode(NodeKind.NumberLiteral, { value: 1e300, isFloat: true, intVal: 0 as int64 }, synthToken(makeLoc(1, 0)));
	const d = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, orig.location).data as NumberLiteralData;
	assert d.isFloat;
	assert d.value == 1e300;
	assert d.intVal == 0;
	assert takeWireRefusals().length == 0;
}

test "round-trip StringLiteral" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = mkString("hello", makeLoc(1, 0));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, orig.location);
	assert back.kind == NodeKind.StringLiteral;
	const d = back.data as StringLiteralData;
	assert d.value == "hello";
}

test "round-trip BooleanLiteral" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = mkBool(true, makeLoc(1, 0));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, orig.location);
	assert back.kind == NodeKind.BooleanLiteral;
	const d = back.data as BooleanLiteralData;
	assert d.boolValue == true;
}

test "round-trip Identifier" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(2, 5);
	const orig = createNode(NodeKind.Identifier, { name: "myVar" }, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.Identifier;
	const d = back.data as IdentifierData;
	assert d.name == "myVar";
}

function jsxElementAt(tag: string, loc: SourceLocation, children: Node[]): Node {
	const element = createNodeAt(NodeKind.JSXElement, { jsxTag: tag, jsxAttrs: [] as Node[], jsxChildren: children, jsxSelfClosing: children.length == 0 }, loc);
	element.typeExpr = createNodeAt(NodeKind.Identifier, { name: tag }, makeLoc(loc.line, loc.column + 1));
	return element;
}

test "round-trip JSXElement keeps its positioned tag identifier, nested ones too" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = jsxElementAt("div", makeLoc(3, 8), [jsxElementAt("span", makeLoc(4, 3), [] as Node[])]);
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, orig.location);
	assert back.typeExpr != null && (back.typeExpr.data as IdentifierData).name == "div";
	assert back.typeExpr.location.line == 3 && back.typeExpr.location.column == 9;
	const inner = (back.data as JSXElementData).jsxChildren[0];
	assert inner.typeExpr != null && inner.typeExpr.location.line == 4 && inner.typeExpr.location.column == 4;
}

function jsxElementsIn(node: Node, out: Node[]): void {
	if (node.kind == NodeKind.JSXElement) out.push(node);
	forEachChild(node, (child: Node): void => jsxElementsIn(child, out));
}

function locsText(locs: SourceLocation[] | null): string {
	if (locs == null) return "none";
	return locs.map((at): string => at == null ? "null" : `${at.line}:${at.column}-${at.endLine}:${at.endColumn}`).join(",");
}

test "round-trip JSXElement keeps every segment position of a plain and a dotted tag" {
	const parsed = parseSource("const v = <View/>;\nconst w = <N.View/>;\n", createDefineTable());
	assert parsed.ok;
	const elements: Node[] = [];
	jsxElementsIn(parsed.value, elements);
	assert elements.length == 2;
	assert locsText(elements[0].typeExpr!.paramLocations).startsWith("1:12-");
	assert elements[1].typeExpr!.paramLocations!.length == 2;
	assert elements[1].typeExpr!.paramLocations![0].line == 2 && elements[1].typeExpr!.paramLocations![0].column == 12;
	assert elements[1].typeExpr!.paramLocations![1].line == 2 && elements[1].typeExpr!.paramLocations![1].column == 14;
	for (const element of elements) {
		const objH = createStructHeap();
		const arrH = createArrayHeap();
		const back = valueToNode(nodeToValue(element, objH, arrH), objH, arrH, element.location);
		const before = locsText(element.typeExpr!.paramLocations);
		const after = back.typeExpr != null ? locsText(back.typeExpr.paramLocations) : "no tag";
		assert after == before, `${before} became ${after}`;
	}
}

function locText(l: SourceLocation | null): string {
	return l == null ? "null" : `${l.line}:${l.column}-${l.endLine}:${l.endColumn}`;
}

function writtenPositions(node: Node | null, out: string[]): void {
	if (node == null) return;
	let row = `${nodeKindName(node.kind)} ${locText(node.location)} params=${locsText(node.paramLocations)}`;
	if (node.typeExpr != null) row = row + ` type=${locText(node.typeExpr.location)}`;
	const sink: FieldSink = {
		node: (name: string, n: Node | null): void => {},
		nodes: (name: string, a: Node[] | null): void => {},
		nodesNested: (name: string, a: Node[][] | null): void => {},
		typ: (name: string, t: Type | null): void => {},
		str: (name: string, v: string): void => {},
		strArr: (name: string, a: string[] | null): void => {},
		integer: (name: string, v: int64): void => {},
		float: (name: string, v: float64): void => {},
		bool: (name: string, v: boolean): void => {},
		loc: (name: string, l: SourceLocation | null): void => { row = row + ` ${name}=${locText(l)}`; },
		locs: (name: string, a: SourceLocation[] | null): void => { row = row + ` ${name}=${locsText(a)}`; },
		floats: (name: string, a: number[] | null): void => {},
	};
	nodeFields(node, sink);
	out.push(row);
	writtenPositions(node.typeExpr, out);
	if (node.typeExprs != null) for (const operand of node.typeExprs) writtenPositions(operand, out);
	forEachChild(node, (child: Node): void => writtenPositions(child, out));
}

test "round-trip keeps every position the parser wrote on declarations, parameters, imports and type annotations" {
	const parsed = parseSource([
		"import { helper as h, other } from \"./helper\";",
		"interface Point { x: number; y: Map<string, number>; }",
		"enum Color { Red, Green }",
		"class Box {",
		"\tsize: number = 1;",
		"\tgrow(by: number): number { return this.size + by; }",
		"}",
		"type Pair = { left: number, right: number };",
		"function sum(first: Point, second?: number): number { return first.x + (second ?? 0); }",
		"const p: Point = { x: 1, y: new Map<string, number>() };",
		"for (const item of [1, 2]) { console.log(item.toString()); }",
		"try { h(); } catch (e) { other(); }",
		"const f = (z: number): number => z + 1;",
	].join("\n") + "\n", createDefineTable());
	assert parsed.ok;
	const before: string[] = [];
	writtenPositions(parsed.value, before);
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const after: string[] = [];
	writtenPositions(valueToNode(nodeToValue(parsed.value, objH, arrH), objH, arrH, parsed.value.location), after);
	const lost = before.filter((row): boolean => !after.includes(row));
	assert lost.length == 0 && after.length == before.length, `lost:\n${lost.join("\n")}\ngot:\n${after.filter((row): boolean => !before.includes(row)).join("\n")}`;
}

test "round-trip JSXElement a macro built without a tag identifier has none" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const orig = createNodeAt(NodeKind.JSXElement, { jsxTag: "p", jsxAttrs: [] as Node[], jsxChildren: [] as Node[], jsxSelfClosing: true }, makeLoc(1, 1));
	assert valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, orig.location).typeExpr == null;
}

test "round-trip BinaryExpr" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const left = mkNumber(1, loc);
	const right = mkNumber(2, loc);
	const orig = createNode(NodeKind.BinaryExpr, { operator: "+", left, right }, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.BinaryExpr;
	const d = back.data as BinaryExprData;
	assert d.operator == "+";
	assert d.left.kind == NodeKind.NumberLiteral;
	assert d.right.kind == NodeKind.NumberLiteral;
	assert (d.left.data as NumberLiteralData).value == 1;
	assert (d.right.data as NumberLiteralData).value == 2;
}

test "round-trip CallExpr with arguments" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const callee = createNode(NodeKind.Identifier, { name: "log" }, synthToken(loc));
	const args = [mkString("hello", loc), mkNumber(42, loc)];
	const orig = createNode(NodeKind.CallExpr, {
		callee, arguments: args, isDirectCall: true, resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.CallExpr;
	const d = back.data as CallExprData;
	assert d.callee.kind == NodeKind.Identifier;
	assert d.arguments.length == 2;
	assert d.arguments[0].kind == NodeKind.StringLiteral;
	assert d.arguments[1].kind == NodeKind.NumberLiteral;
}

test "round-trip CallExpr keeps its explicit type arguments" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const callee = createNode(NodeKind.Identifier, { name: "make" }, synthToken(loc));
	const orig = createNode(NodeKind.CallExpr, {
		callee, arguments: [mkNumber(4, loc)], isDirectCall: true, resolvedOverloadIdx: 0,
	}, synthToken(loc));
	orig.typeArg = "int32,string";
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert back.kind == NodeKind.CallExpr;
	assert back.typeArg == "int32,string";
}

test "round-trip CallExpr without explicit type arguments keeps none" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const callee = createNode(NodeKind.Identifier, { name: "make" }, synthToken(loc));
	const orig = createNode(NodeKind.CallExpr, {
		callee, arguments: [], isDirectCall: true, resolvedOverloadIdx: 0,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert back.typeArg == "";
}

test "round-trip NewExpr keeps its explicit type arguments" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const callee = createNode(NodeKind.Identifier, { name: "Cell" }, synthToken(loc));
	const orig = createNode(NodeKind.NewExpr, { newCallee: callee, newArguments: [], allocOnly: false }, synthToken(loc));
	orig.typeArg = "int32";
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert back.kind == NodeKind.NewExpr;
	assert back.typeArg == "int32";
}

test "round-trip MemberExpr" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const obj = createNode(NodeKind.Identifier, { name: "foo" }, synthToken(loc));
	const orig = createNode(NodeKind.MemberExpr, {
		object: obj, property: "bar", isOptional: false,
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.MemberExpr;
	const d = back.data as MemberExprData;
	assert d.property == "bar";
	assert d.object.kind == NodeKind.Identifier;
}

test "round-trip BlockStmt with statements" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ret = createNode(NodeKind.ReturnStmt, { argument: mkNumber(7, loc) }, synthToken(loc));
	const orig = createNode(NodeKind.BlockStmt, { statements: [ret] }, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.BlockStmt;
	const d = back.data as BlockStmtData;
	assert d.statements.length == 1;
	assert d.statements[0].kind == NodeKind.ReturnStmt;
}

test "round-trip IfStmt" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const cond = mkBool(true, loc);
	const cons = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const alt = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const orig = createNode(NodeKind.IfStmt, { condition: cond, consequent: cons, alternate: alt }, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.IfStmt;
	const d = back.data as IfStmtData;
	assert d.condition.kind == NodeKind.BooleanLiteral;
	assert d.consequent.kind == NodeKind.BlockStmt;
	assert d.alternate.kind == NodeKind.BlockStmt;
}

test "round-trip VariableDecl" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const init = mkNumber(100, loc);
	const orig = createNode(NodeKind.VariableDecl, {
		declName: "x", declType: "number", initializer: init,
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.VariableDecl;
	const d = back.data as VariableDeclData;
	assert d.declName == "x";
	assert d.declType == "number";
	assert d.declKind == DeclKind.Const;
	assert d.initializer.kind == NodeKind.NumberLiteral;
}

test "round-trip keeps every flag the parser writes" {
	const loc = makeLoc(3, 0);
	const syntax: NodeFlag[] = [NodeFlag.ExportDefault, NodeFlag.ExternC, NodeFlag.Converter, NodeFlag.StaticStorage, NodeFlag.Parenthesized, NodeFlag.WhenPicked, NodeFlag.ExplicitDeref, NodeFlag.CommaWritten];
	for (const f of syntax) {
		const objH = createStructHeap();
		const arrH = createArrayHeap();
		const orig = mkNumber(1, loc);
		orig.flags = orig.flags.incl(f);
		const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
		assert back.flags == orig.flags;
	}
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const all = mkNumber(1, loc);
	for (const f of syntax) all.flags = all.flags.incl(f);
	assert valueToNode(nodeToValue(all, objH, arrH), objH, arrH, loc).flags == all.flags;
}

test "a written p[] crosses the wire as written; a checker-inserted deref is peeled" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const written = createNode(NodeKind.HiddenDeref, { expr: createNode(NodeKind.Identifier, { name: "p" }, synthToken(loc)) }, synthToken(loc));
	written.flags = written.flags.incl(NodeFlag.ExplicitDeref);
	const back = valueToNode(nodeToValue(written, objH, arrH), objH, arrH, loc);
	assert back.kind == NodeKind.HiddenDeref;
	assert back.flags.has(NodeFlag.ExplicitDeref);
	const inserted = createNode(NodeKind.HiddenDeref, { expr: createNode(NodeKind.Identifier, { name: "p" }, synthToken(loc)) }, synthToken(loc));
	assert valueToNode(nodeToValue(inserted, objH, arrH), objH, arrH, loc).kind == NodeKind.Identifier;
}

test "round-trip drops pipeline flags and keeps the syntax beside them" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const orig = mkNumber(1, loc);
	orig.flags = orig.flags.incl(NodeFlag.Sem).incl(NodeFlag.FirstWrite).incl(NodeFlag.ConstData).incl(NodeFlag.Parenthesized);
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert back.flags == (0 as BitSet<NodeFlag>).incl(NodeFlag.Parenthesized);
}

test "a body's when (raiser) keeps both blocks through a macro round trip" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const orig = mkNumber(1, loc);
	orig.flags = orig.flags.incl(NodeFlag.WhenRaiser).incl(NodeFlag.WhenPicked);
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert back.flags == orig.flags;
	assert takeWireRefusals().length == 0;
}

test "a pipeline flag forged by a macro is refused and does not reach the node" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const val = nodeToValue(mkNumber(1, loc), objH, arrH);
	const forged = (0 as BitSet<NodeFlag>).incl(NodeFlag.Sem).incl(NodeFlag.FirstWrite).incl(NodeFlag.StaticStorage);
	wireSet(arrH, objH, val.intVal, "flags", raiserInt((forged as uint32) as int64));
	const back = valueToNode(val, objH, arrH, loc);
	assert back.flags == (0 as BitSet<NodeFlag>).incl(NodeFlag.StaticStorage);
	const refused = takeWireRefusals();
	assert refused.length == 1;
	assert refused[0].message.contains("Sem");
}

test "an enum ordinal written as flags is refused, not read as a set" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const val = nodeToValue(mkNumber(1, loc), objH, arrH);
	wireSet(arrH, objH, val.intVal, "flags", raiserInt(NodeFlag.StaticStorage as int64));
	const back = valueToNode(val, objH, arrH, loc);
	assert !back.flags.has(NodeFlag.StaticStorage);
	assert takeWireRefusals().length == 1;
}

test "flags that are no NodeFlag set are refused, not converted" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const forged: RaiserValue[] = [raiserInt(9007199254740992), raiserInt(-1), raiserFloat(1.5), raiserFloat(0.0 / 0.0), raiserFloat(1.0 / 0.0)];
	for (const flags of forged) {
		const val = nodeToValue(mkNumber(1, loc), objH, arrH);
		wireSet(arrH, objH, val.intVal, "flags", flags);
		const back = valueToNode(val, objH, arrH, loc);
		assert back.flags == (0 as BitSet<NodeFlag>);
		const refused = takeWireRefusals();
		assert refused.length == 1, `${refused.length}`;
		assert refused[0].message.contains("an integer in 0 .. 2^53 - 1"), refused[0].message;
	}
}

test "a node that crossed the wire with only parser flags is not refused" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const orig = mkNumber(1, loc);
	orig.flags = orig.flags.incl(NodeFlag.StaticStorage).incl(NodeFlag.Parenthesized);
	valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert takeWireRefusals().length == 0;
}

test "a parser flag past bit 31 crosses the wire" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 0);
	const orig = mkNumber(1, loc);
	orig.flags = orig.flags.incl(NodeFlag.Accessor).incl(NodeFlag.AutoAccessor);
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	assert back.flags == orig.flags;
	assert takeWireRefusals().length == 0;
}

test "round-trip FunctionDecl" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const body = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const orig = createNode(NodeKind.FunctionDecl, {
		fnName: "add", params: ["a", "b"], fnParamTypes: ["number", "number"],
		fnBody: body, fnFlags: "", fnReturnType: "number",
		fnDefaults: [], nativeName: "", nameLocation: loc,
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.FunctionDecl;
	const d = back.data as FunctionDeclData;
	assert d.fnName == "add";
	assert d.params.length == 2;
	assert d.params[0] == "a";
	assert d.params[1] == "b";
	assert d.fnReturnType == "number";
}

test "round-trip keeps the from template of an extern function and an extern method" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const body = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const fn = createNode(NodeKind.FunctionDecl, {
		fnName: "bump", params: ["n"], fnParamTypes: ["number"],
		fnBody: body, fnFlags: "", fnReturnType: "number",
		fnDefaults: [], nativeName: "(n => n + 1)(#)", nameLocation: loc,
	}, synthToken(loc));
	const fnBack = valueToNode(nodeToValue(fn, objH, arrH), objH, arrH, loc).data as FunctionDeclData;
	assert fnBack.nativeName == "(n => n + 1)(#)";
	const method = createNode(NodeKind.MethodDecl, {
		methodName: "size", methodParams: [], methodParamTypes: [], methodBody: body,
		methodIsStatic: false, methodFlags: "", methodVisibility: "", methodReturnType: "number",
		methodDefaults: [], nativeName: "#.length", nameLocation: loc,
	}, synthToken(loc));
	const methodBack = valueToNode(nodeToValue(method, objH, arrH), objH, arrH, loc).data as MethodDeclData;
	assert methodBack.nativeName == "#.length";
}

test "round-trip ImportDecl" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.ImportDecl, {
		importNames: ["X", "Y"], importAliases: ["X", "Z"],
		importSource: "./mod", nameLocations: [], aliasLocations: [], importTypeNames: ["Y"],
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.ImportDecl;
	const d = back.data as ImportDeclData;
	assert d.importNames.length == 2;
	assert d.importNames[0] == "X";
	assert d.importAliases[1] == "Z";
	assert d.importTypeNames.join(",") == "Y";
	assert d.importSource == "./mod";
}

test "round-trip Program with multiple statements" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const decl = createNode(NodeKind.VariableDecl, {
		declName: "x", declType: "", initializer: mkNumber(1, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const ret = createNode(NodeKind.ReturnStmt, { argument: createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc)) }, synthToken(loc));
	const orig = createNode(NodeKind.Program, { programStmts: [decl, ret] }, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.Program;
	const d = back.data as ProgramData;
	assert d.programStmts.length == 2;
	assert d.programStmts[0].kind == NodeKind.VariableDecl;
	assert d.programStmts[1].kind == NodeKind.ReturnStmt;
}

// ===== A2 Day 1 — SpliceMany schema round-trip =====

test "round-trip SpliceMany with multiple decls" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const a = createNode(NodeKind.VariableDecl, {
		declName: "a", declType: "", initializer: mkNumber(1, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const b = createNode(NodeKind.VariableDecl, {
		declName: "b", declType: "", initializer: mkNumber(2, loc),
		declKind: DeclKind.Const, nameLocation: loc,
	}, synthToken(loc));
	const orig = createNodeAt(NodeKind.SpliceMany, { spliceNodes: [a, b] }, loc);
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.SpliceMany;
	const d = back.data as SpliceManyData;
	assert d.spliceNodes.length == 2;
	assert d.spliceNodes[0].kind == NodeKind.VariableDecl;
	assert (d.spliceNodes[0].data as VariableDeclData).declName == "a";
	assert d.spliceNodes[1].kind == NodeKind.VariableDecl;
	assert (d.spliceNodes[1].data as VariableDeclData).declName == "b";
}

test "round-trip empty SpliceMany" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNodeAt(NodeKind.SpliceMany, { spliceNodes: [] }, loc);
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.SpliceMany;
	assert (back.data as SpliceManyData).spliceNodes.length == 0;
}

test "round-trip nested expressions" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	// (1 + 2) * 3
	const inner = createNode(NodeKind.BinaryExpr, {
		operator: "+", left: mkNumber(1, loc), right: mkNumber(2, loc),
	}, synthToken(loc));
	const orig = createNode(NodeKind.BinaryExpr, {
		operator: "*", left: inner, right: mkNumber(3, loc),
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.BinaryExpr;
	const outer = back.data as BinaryExprData;
	assert outer.operator == "*";
	assert outer.left.kind == NodeKind.BinaryExpr;
	const innerBack = outer.left.data as BinaryExprData;
	assert innerBack.operator == "+";
	assert (innerBack.left.data as NumberLiteralData).value == 1;
	assert (innerBack.right.data as NumberLiteralData).value == 2;
	assert (outer.right.data as NumberLiteralData).value == 3;
}

test "round-trip MatchCase with guard" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const pat = mkNumber(1, loc);
	// guard: x > 0  (a BinaryExpr standing in for a real guard)
	const guard = createNode(NodeKind.BinaryExpr, {
		operator: ">",
		left: createNode(NodeKind.Identifier, { name: "x" }, synthToken(loc)),
		right: mkNumber(0, loc),
	}, synthToken(loc));
	const body = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const orig = createNode(NodeKind.MatchCase, {
		casePatterns: [pat], caseGuard: guard, caseBody: body,
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.MatchCase;
	const d = back.data as MatchCaseData;
	assert d.casePatterns.length == 1;
	assert d.caseGuard != null;
	assert d.caseGuard.kind == NodeKind.BinaryExpr;
	assert (d.caseGuard.data as BinaryExprData).operator == ">";
}

test "round-trip MatchCase without guard (null)" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const pat = mkNumber(1, loc);
	const body = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const orig = createNode(NodeKind.MatchCase, {
		casePatterns: [pat], caseGuard: null as unknown as Node, caseBody: body,
	}, synthToken(loc));
	const val = nodeToValue(orig, objH, arrH);
	const back = valueToNode(val, objH, arrH, loc);
	assert back.kind == NodeKind.MatchCase;
	const d = back.data as MatchCaseData;
	assert d.caseGuard == null;
}

test "round-trip ForOfStmt keeps a nested pattern and its defaults" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = (name: string): Node => createNode(NodeKind.Identifier, { name }, synthToken(loc));
	const inner = createNode(NodeKind.ObjectPattern, {
		patternProps: [createNode(NodeKind.ObjectPatternProp, { propKey: "a", propAlias: ident("a"), propDefault: mkNumber(4, loc) }, synthToken(loc))],
		hasRestProp: false,
	}, synthToken(loc));
	const pattern = createNode(NodeKind.ArrayPattern, {
		patternElements: [ident("k"), inner, ident("v")],
		hasRestElement: false,
		patternDefaults: [null as unknown as Node, null as unknown as Node, mkNumber(9, loc)],
	}, synthToken(loc));
	const orig = createNode(NodeKind.ForOfStmt, {
		forOfBinding: "_destructure", forOfIsConst: true, forOfIterable: ident("rows"),
		forOfBody: createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc)),
		forOfPattern: pattern, bindingLocation: loc, forOfLabel: "", forOfAwait: false, unrollHint: false,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const p = (back.data as ForOfStmtData).forOfPattern;
	assert p != null && p.kind == NodeKind.ArrayPattern;
	const pd = p.data as ArrayPatternData;
	assert pd.patternElements.length == 3;
	assert pd.patternElements[1].kind == NodeKind.ObjectPattern;
	assert ((pd.patternElements[1].data as ObjectPatternData).patternProps[0].data as ObjectPatternPropData).propDefault != null;
	assert pd.patternDefaults.length == 3;
	assert pd.patternDefaults[0] == null && pd.patternDefaults[1] == null;
	assert pd.patternDefaults[2].kind == NodeKind.NumberLiteral;
}

test "round-trip ForOfStmt over a single name keeps no pattern" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.ForOfStmt, {
		forOfBinding: "x", forOfIsConst: true,
		forOfIterable: createNode(NodeKind.Identifier, { name: "rows" }, synthToken(loc)),
		forOfBody: createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc)),
		forOfPattern: null as unknown as Node, bindingLocation: loc, forOfLabel: "", forOfAwait: false, unrollHint: false,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as ForOfStmtData;
	assert d.forOfBinding == "x";
	assert d.forOfPattern == null;
}

// ===== mapTypeToAst tests — Day 1 (atomic types) =====

// Local helper: construct a primitive Type without depending on checker/types.ms.
// Mirrors the shape returned by emptyType() + a kind override.
function makePrimType(k: TypeKind): Type {
	return holdType({
		kind: k,
		typeName: "",
		typeNames: [],
		typeChildren: [],
		typeReturn: null,
		typeExtra: null,
		typeFlags: 0 as BitSet<TypeFlag>,
		callConv: CallingConvention.CcDefault,
		attachedOps: [],
		sym: null,
	});
}

test "mapTypeToAst — number primitive emits Identifier(\"number\")" {
	const out = mapTypeToAst(makePrimType(TypeKind.Number), makeLoc(1, 0));
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "number";
}

test "mapTypeToAst — string primitive emits Identifier(\"string\")" {
	const out = mapTypeToAst(makePrimType(TypeKind.String), makeLoc(1, 0));
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "string";
}

test "mapTypeToAst — boolean primitive emits Identifier(\"boolean\")" {
	const out = mapTypeToAst(makePrimType(TypeKind.Boolean), makeLoc(1, 0));
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "boolean";
}

test "mapTypeToAst — int32 primitive emits Identifier(\"int32\")" {
	const out = mapTypeToAst(makePrimType(TypeKind.Int32), makeLoc(1, 0));
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "int32";
}

test "mapTypeToAst — float64 primitive emits Identifier(\"float64\")" {
	const out = mapTypeToAst(makePrimType(TypeKind.Float64), makeLoc(1, 0));
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "float64";
}

test "mapTypeToAst — null type emits Identifier(\"<null>\") sentinel" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(null, loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "<null>";
}

test "mapTypeToAst — not-yet-handled kind falls back to typeName when set" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Varargs);
	t.typeName = "Rest";
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "Rest";
}

test "mapTypeToAst — not-yet-handled kind with no typeName emits the unmapped sentinel" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makePrimType(TypeKind.Varargs), loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "<unmapped-type>";
}

test "mapTypeToAst — Enum renders as EnumDecl carrying members and values" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Enum);
	t.typeName = "Color";
	t.typeNames = ["Red", "Green"];
	const red = makePrimType(TypeKind.Number);
	red.typeValue = 0;
	const green = makePrimType(TypeKind.Number);
	green.typeValue = 5;
	t.typeChildren = [red, green];
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.EnumDecl;
	const d = out.data as EnumDeclData;
	assert d.enumName == "Color";
	assert d.enumMembers.length == 2;
	assert d.enumMembers[1] == "Green";
	assert d.enumValues.length == 2;
	assert d.enumValues[1] == 5;
}

test "mapTypeToAst — EnumLiteral renders as the member it admits, not as the enum's name" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.EnumLiteral);
	t.typeName = "EvKind";
	t.typeNames = ["Click"];
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.MemberExpr;
	const d = out.data as MemberExprData;
	assert d.property == "Click";
	assert d.object.kind == NodeKind.Identifier;
	assert (d.object.data as IdentifierData).name == "EvKind";
}

test "mapTypeToAst — Enum without explicit values renders an empty value list" {
	const t = makePrimType(TypeKind.Enum);
	t.typeName = "Flag";
	t.typeNames = ["A"];
	const out = mapTypeToAst(t, makeLoc(1, 0));
	assert out.kind == NodeKind.EnumDecl;
	assert (out.data as EnumDeclData).enumValues.length == 0;
}

test "round-trip EnumDecl keeps the member values a macro reads" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(2, 1);
	const orig = createNode(NodeKind.EnumDecl, {
		enumName: "Status", enumMembers: ["Active", "Inactive"], enumValues: [5, 2],
		nameLocation: loc, memberLocations: [], enumInits: [] as Node[],
	}, synthToken(loc));
	const d = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc).data as EnumDeclData;
	assert d.enumValues.length == 2 && d.enumValues[0] == 5 && d.enumValues[1] == 2;
}

test "mapTypeToAst — Tuple renders as TypeGeneric tuple<...> over the element types" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Tuple);
	t.typeChildren = [makePrimType(TypeKind.Int32), makePrimType(TypeKind.String)];
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "tuple";
	assert d.typExprArgs.length == 2;
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
	assert (d.typExprArgs[1].data as IdentifierData).name == "string";
}

test "mapTypeToAst — Tuple element that is a struct expands through the same chokepoint" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Tuple);
	t.typeChildren = [makeStructType("P", ["x"], [makePrimType(TypeKind.Int32)])];
	const out = mapTypeToAst(t, loc);
	const d = out.data as TypeGenericData;
	assert d.typExprArgs.length == 1;
	assert d.typExprArgs[0].kind == NodeKind.TypeObject;
}

// ===== mapTypeToAst tests — Day 2 (Struct → TypeObject) =====

function makeStructType(name: string, fieldNames: string[], fieldTypes: Unowned<Type>[]): Type {
	const t = makePrimType(TypeKind.Struct);
	t.typeName = name;
	t.typeNames = fieldNames;
	t.typeChildren = fieldTypes;
	return t;
}

test "mapTypeToAst — Struct emits TypeObject with field names + types" {
	const loc = makeLoc(1, 0);
	const t = makeStructType("User", ["name", "age"], [makePrimType(TypeKind.String), makePrimType(TypeKind.Int32)]);
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldNames.length == 2;
	assert d.typExprFieldNames[0] == "name";
	assert d.typExprFieldNames[1] == "age";
	assert d.typExprFieldTypes.length == 2;
	assert d.typExprFieldTypes[0].kind == NodeKind.Identifier;
	assert (d.typExprFieldTypes[0].data as IdentifierData).name == "string";
	assert (d.typExprFieldTypes[1].data as IdentifierData).name == "int32";
	assert d.typExprIndexKey == null;
	assert d.typExprIndexValue == null;
}

test "mapTypeToAst — a Struct's optional fields surface on its TypeObject" {
	const t = makeStructType("User", ["name", "nick"], [makePrimType(TypeKind.String), makePrimType(TypeKind.String)]);
	t.optionalFields = ["nick"];
	const d = mapTypeToAst(t, makeLoc(1, 0)).data as TypeObjectData;
	assert d.typExprOptionalFields.length == 1 && d.typExprOptionalFields[0] == "nick";
	const plain = mapTypeToAst(makeStructType("Plain", ["name"], [makePrimType(TypeKind.String)]), makeLoc(1, 0)).data as TypeObjectData;
	assert plain.typExprOptionalFields.length == 0;
}

test "mapTypeToAst — empty Struct emits TypeObject with empty arrays" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeStructType("Empty", [], []), loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldNames.length == 0;
	assert d.typExprFieldTypes.length == 0;
}

test "mapTypeToAst — nested Struct recurses into TypeObject field types" {
	const loc = makeLoc(1, 0);
	const inner = makeStructType("Inner", ["x"], [makePrimType(TypeKind.Int32)]);
	const outer = makeStructType("Outer", ["payload"], [inner]);
	const out = mapTypeToAst(outer, loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldTypes.length == 1;
	assert d.typExprFieldTypes[0].kind == NodeKind.TypeObject;
	const innerData = d.typExprFieldTypes[0].data as TypeObjectData;
	assert innerData.typExprFieldNames[0] == "x";
	assert (innerData.typExprFieldTypes[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — anonymous Struct (empty typeName) still emits TypeObject" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeStructType("", ["v"], [makePrimType(TypeKind.Boolean)]), loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldNames[0] == "v";
	assert (d.typExprFieldTypes[0].data as IdentifierData).name == "boolean";
	// V2: decorators array initialized empty for non-class types
	assert d.typExprFieldDecorators.length == 1;
	assert d.typExprFieldDecorators[0].length == 0;
}

// ===== mapTypeToAst tests — V2 (decorators on class fields) =====

function makeClassWithDecoratedFields(name: string, fieldNames: string[], fieldDecorators: Node[][]): Type {
	const t = makePrimType(TypeKind.Struct);
	t.typeName = name;
	t.typeNames = fieldNames;
	const fieldTypes: Unowned<Type>[] = [];
	for (let i = 0; i < fieldNames.length; i = i + 1) fieldTypes.push(makePrimType(TypeKind.String));
	t.typeChildren = fieldTypes;
	t.sym = makeSymbol(name, SymbolKind.Class);
	t.sym.fieldDecoratorNames = fieldNames;
	t.sym.fieldDecorators = fieldDecorators.map((row: Node[]): Unowned<Node>[] => backEdges(row));
	return t;
}

test "mapTypeToAst — class field with @rename decorator surfaces in typExprFieldDecorators" {
	const loc = makeLoc(1, 0);
	const renameDecorator = createNodeAt(NodeKind.CallExpr, {
		callee: createNodeAt(NodeKind.Identifier, { name: "rename" }, loc),
		arguments: [createNodeAt(NodeKind.StringLiteral, { value: "_id" }, loc)],
	}, loc);
	const t = makeClassWithDecoratedFields("Doc", ["id", "name"], [[renameDecorator], []]);
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldDecorators.length == 2;
	// Field 0 (id) has the rename decorator
	assert d.typExprFieldDecorators[0].length == 1;
	assert d.typExprFieldDecorators[0][0].kind == NodeKind.CallExpr;
	// Field 1 (name) has none
	assert d.typExprFieldDecorators[1].length == 0;
}

test "mapTypeToAst — class with multiple decorators on one field preserves order" {
	const loc = makeLoc(1, 0);
	const dec1 = createNodeAt(NodeKind.Identifier, { name: "skip" }, loc);
	const dec2 = createNodeAt(NodeKind.Identifier, { name: "validate" }, loc);
	const t = makeClassWithDecoratedFields("Item", ["v"], [[dec1, dec2]]);
	const out = mapTypeToAst(t, loc);
	const d = out.data as TypeObjectData;
	assert d.typExprFieldDecorators[0].length == 2;
	assert (d.typExprFieldDecorators[0][0].data as IdentifierData).name == "skip";
	assert (d.typExprFieldDecorators[0][1].data as IdentifierData).name == "validate";
}

test "mapTypeToAst — non-class Struct (interface-style, no declNode) gets empty decorators" {
	const loc = makeLoc(1, 0);
	const t = makeStructType("Iface", ["a", "b"], [makePrimType(TypeKind.Int32), makePrimType(TypeKind.String)]);
	// No sym/declNode set
	const out = mapTypeToAst(t, loc);
	const d = out.data as TypeObjectData;
	assert d.typExprFieldDecorators.length == 2;
	assert d.typExprFieldDecorators[0].length == 0;
	assert d.typExprFieldDecorators[1].length == 0;
}

// ===== mapTypeToAst tests — Day 3 (Array / SizedArray / Span → TypeArray) =====

function makeArrayType(kind: TypeKind, element: Type, size: int32): Type {
	const t = makePrimType(kind);
	t.typeReturn = element;
	t.typeValue = size;
	return t;
}

test "mapTypeToAst — Array<T> emits TypeArray with size=-1" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeArrayType(TypeKind.Array, makePrimType(TypeKind.Int32), 0), loc);
	assert out.kind == NodeKind.TypeArray;
	const d = out.data as TypeArrayData;
	assert d.typExprSize == -1;
	assert d.typExprElement.kind == NodeKind.Identifier;
	assert (d.typExprElement.data as IdentifierData).name == "int32";
}

test "mapTypeToAst — SizedArray<T, N> emits TypeArray with size=N" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeArrayType(TypeKind.SizedArray, makePrimType(TypeKind.Float64), 16), loc);
	assert out.kind == NodeKind.TypeArray;
	const d = out.data as TypeArrayData;
	assert d.typExprSize == 16;
	assert (d.typExprElement.data as IdentifierData).name == "float64";
}

test "mapTypeToAst — Span<T> emits TypeArray with size=-1" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeArrayType(TypeKind.Span, makePrimType(TypeKind.String), 0), loc);
	assert out.kind == NodeKind.TypeArray;
	const d = out.data as TypeArrayData;
	assert d.typExprSize == -1;
	assert (d.typExprElement.data as IdentifierData).name == "string";
}

test "mapTypeToAst — Array<Array<T>> emits nested TypeArray" {
	const loc = makeLoc(1, 0);
	const inner = makeArrayType(TypeKind.Array, makePrimType(TypeKind.Int32), 0);
	const outer = makeArrayType(TypeKind.Array, inner, 0);
	const out = mapTypeToAst(outer, loc);
	assert out.kind == NodeKind.TypeArray;
	const d = out.data as TypeArrayData;
	assert d.typExprElement.kind == NodeKind.TypeArray;
	const innerData = d.typExprElement.data as TypeArrayData;
	assert (innerData.typExprElement.data as IdentifierData).name == "int32";
}

test "mapTypeToAst — SizedArray size is independent of its type flags" {
	const loc = makeLoc(1, 0);
	const t = makeArrayType(TypeKind.SizedArray, makePrimType(TypeKind.Int32), 8);
	t.typeFlags = (0 as BitSet<TypeFlag>).incl(TypeFlag.HasAsgn);
	const out = mapTypeToAst(t, loc);
	const d = out.data as TypeArrayData;
	assert d.typExprSize == 8;
}

test "mapTypeToAst — Array<Struct> embeds TypeObject as element" {
	const loc = makeLoc(1, 0);
	const struct = makeStructType("Item", ["id"], [makePrimType(TypeKind.Int32)]);
	const arr = makeArrayType(TypeKind.Array, struct, 0);
	const out = mapTypeToAst(arr, loc);
	assert out.kind == NodeKind.TypeArray;
	const d = out.data as TypeArrayData;
	assert d.typExprElement.kind == NodeKind.TypeObject;
	const elemData = d.typExprElement.data as TypeObjectData;
	assert elemData.typExprFieldNames[0] == "id";
}

// ===== mapTypeToAst tests — Day 4 (GenericInstance / GenericParam) =====

function makeGenericInstance(name: string, args: Unowned<Type>[]): Type {
	const t = makePrimType(TypeKind.GenericInstance);
	t.typeName = name;
	t.typeChildren = args;
	return t;
}

function makeGenericParam(name: string): Type {
	const t = makePrimType(TypeKind.GenericParam);
	t.typeName = name;
	return t;
}

test "mapTypeToAst — GenericInstance Container<int32> emits TypeGeneric" {
	const loc = makeLoc(1, 0);
	const t = makeGenericInstance("Container", [makePrimType(TypeKind.Int32)]);
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert d.typExprBase.kind == NodeKind.Identifier;
	assert (d.typExprBase.data as IdentifierData).name == "Container";
	assert d.typExprArgs.length == 1;
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — GenericInstance Map<string, int32> emits two-arg TypeGeneric" {
	const loc = makeLoc(1, 0);
	const t = makeGenericInstance("Map", [makePrimType(TypeKind.String), makePrimType(TypeKind.Int32)]);
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Map";
	assert d.typExprArgs.length == 2;
	assert (d.typExprArgs[0].data as IdentifierData).name == "string";
	assert (d.typExprArgs[1].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — GenericInstance with no args emits TypeGeneric with empty args" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeGenericInstance("Bare", []), loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Bare";
	assert d.typExprArgs.length == 0;
}

test "mapTypeToAst — GenericInstance with anonymous base falls back to <anon-generic>" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeGenericInstance("", [makePrimType(TypeKind.Boolean)]), loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "<anon-generic>";
}

test "mapTypeToAst — nested GenericInstance Result<Container<int32>, string>" {
	const loc = makeLoc(1, 0);
	const inner = makeGenericInstance("Container", [makePrimType(TypeKind.Int32)]);
	const outer = makeGenericInstance("Result", [inner, makePrimType(TypeKind.String)]);
	const out = mapTypeToAst(outer, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Result";
	assert d.typExprArgs.length == 2;
	assert d.typExprArgs[0].kind == NodeKind.TypeGeneric;
	const innerData = d.typExprArgs[0].data as TypeGenericData;
	assert (innerData.typExprBase.data as IdentifierData).name == "Container";
	assert (innerData.typExprArgs[0].data as IdentifierData).name == "int32";
	assert (d.typExprArgs[1].data as IdentifierData).name == "string";
}

test "mapTypeToAst — GenericParam T emits Identifier(\"T\")" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeGenericParam("T"), loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "T";
}

test "mapTypeToAst — anonymous GenericParam falls back to Identifier(\"T\")" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeGenericParam(""), loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "T";
}

test "mapTypeToAst — GenericInstance carrying GenericParam (uninstantiated) preserves param name" {
	const loc = makeLoc(1, 0);
	const t = makeGenericInstance("Container", [makeGenericParam("U")]);
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert d.typExprArgs.length == 1;
	assert d.typExprArgs[0].kind == NodeKind.Identifier;
	assert (d.typExprArgs[0].data as IdentifierData).name == "U";
}

// ===== mapTypeToAst tests — Day 5 (Alias peel + cycle handling) =====

function makeAliasType(name: string, inner: Type): Type {
	const t = makePrimType(TypeKind.Alias);
	t.typeName = name;
	t.typeReturn = inner;
	return t;
}

test "mapTypeToAst — Alias peels transparently to inner primitive" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeAliasType("MyInt", makePrimType(TypeKind.Int32)), loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Alias peels through to inner Struct" {
	const loc = makeLoc(1, 0);
	const inner = makeStructType("User", ["id"], [makePrimType(TypeKind.Int32)]);
	const out = mapTypeToAst(makeAliasType("UserAlias", inner), loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldNames[0] == "id";
}

test "mapTypeToAst — Alias with null typeReturn falls through to fallback" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Alias);
	t.typeName = "Bare";
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "Bare";
}

test "mapTypeToAst — self-aliased Type (`type X = X`) terminates via cycle break" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Alias);
	t.typeName = "Loop";
	t.typeReturn = t;  // self-alias — would stack-overflow without visited gate
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "Loop";
}

test "mapTypeToAst — a self-aliased Type stops getTypeImpl with an internal error" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Alias);
	t.typeName = "Loop";
	t.typeReturn = t;
	let threw = false;
	try { mapTypeToAst(t, loc, true); } catch (e) { threw = true; }
	assert threw;
}

test "mapTypeToAst — chained alias (A → B → int32) peels through both layers" {
	const loc = makeLoc(1, 0);
	const aliasB = makeAliasType("B", makePrimType(TypeKind.Int32));
	const aliasA = makeAliasType("A", aliasB);
	const out = mapTypeToAst(aliasA, loc);
	assert out.kind == NodeKind.Identifier;
	assert (out.data as IdentifierData).name == "int32";
}

test "mapTypeToAst — self-referential Struct (Tree<children: Tree[]>) terminates via cycle break" {
	const loc = makeLoc(1, 0);
	const tree = makePrimType(TypeKind.Struct);
	tree.typeName = "Tree";
	tree.typeNames = ["children"];
	tree.typeChildren = [makeArrayType(TypeKind.Array, tree, 0)];  // Tree[] containing Tree itself
	const out = mapTypeToAst(tree, loc);
	assert out.kind == NodeKind.TypeObject;
	const d = out.data as TypeObjectData;
	assert d.typExprFieldNames[0] == "children";
	// Tree[] field: TypeArray with element being the cycle-break Identifier
	assert d.typExprFieldTypes[0].kind == NodeKind.TypeArray;
	const arrData = d.typExprFieldTypes[0].data as TypeArrayData;
	assert arrData.typExprElement.kind == NodeKind.Identifier;
	assert (arrData.typExprElement.data as IdentifierData).name == "Tree";
}

test "mapTypeToAst — a cycle re-entered at an unnamed Ref names the recursion at the struct inside it" {
	const loc = makeLoc(1, 0);
	const rule = makeStructType("Rule", ["blocks"], []);
	const ruleRef = makeModifierType(TypeKind.Ref, rule);
	rule.typeChildren = [makeArrayType(TypeKind.Array, ruleRef, 0)];
	const box = makeStructType("Box", ["rule"], [ruleRef]);
	for (const impl of [true, false]) {
		const out = mapTypeToAst(box, loc, impl);
		const ruleShape = ((out.data as TypeObjectData).typExprFieldTypes[0].data as TypeGenericData).typExprArgs[0];
		assert ruleShape.kind == NodeKind.TypeObject;
		const blocks = (ruleShape.data as TypeObjectData).typExprFieldTypes[0].data as TypeArrayData;
		const inner = (blocks.typExprElement.data as TypeGenericData).typExprArgs[0];
		assert inner.kind == NodeKind.Identifier && (inner.data as IdentifierData).name == "Rule" && inner.nodeType == rule;
	}
}

test "mapTypeToAst — an unnamed struct cycle with no named type in it stops getTypeImpl with an internal error" {
	const loc = makeLoc(1, 0);
	const anon = makeStructType("", ["next"], []);
	const anonRef = makeModifierType(TypeKind.Ref, anon);
	anon.typeChildren = [anonRef];
	let threw = false;
	try { mapTypeToAst(anonRef, loc, true); } catch (e) { threw = true; }
	assert threw;
}

test "mapTypeToAst — mutually-recursive Structs (A.b: B, B.a: A) terminate" {
	const loc = makeLoc(1, 0);
	const a = makePrimType(TypeKind.Struct);
	const b = makePrimType(TypeKind.Struct);
	a.typeName = "A";
	a.typeNames = ["b"];
	a.typeChildren = [b];
	b.typeName = "B";
	b.typeNames = ["a"];
	b.typeChildren = [a];
	const out = mapTypeToAst(a, loc);
	assert out.kind == NodeKind.TypeObject;
	const aData = out.data as TypeObjectData;
	assert aData.typExprFieldTypes[0].kind == NodeKind.TypeObject;
	const bData = aData.typExprFieldTypes[0].data as TypeObjectData;
	// B.a: should be cycle-broken to Identifier("A")
	assert bData.typExprFieldTypes[0].kind == NodeKind.Identifier;
	assert (bData.typExprFieldTypes[0].data as IdentifierData).name == "A";
}

test "mapTypeToAst — sibling references to same Struct expand independently (not a cycle)" {
	const loc = makeLoc(1, 0);
	const shared = makeStructType("Shared", ["v"], [makePrimType(TypeKind.Int32)]);
	// outer { left: Shared, right: Shared } — siblings, not ancestors
	const outer = makeStructType("Outer", ["left", "right"], [shared, shared]);
	const out = mapTypeToAst(outer, loc);
	const d = out.data as TypeObjectData;
	assert d.typExprFieldTypes[0].kind == NodeKind.TypeObject;
	assert d.typExprFieldTypes[1].kind == NodeKind.TypeObject;  // both fully expanded
}

// ===== mapTypeToAst tests — Day 6 (Union → TypeUnion) =====

function makeUnionType(variants: Unowned<Type>[]): Type {
	const t = makePrimType(TypeKind.Union);
	t.typeChildren = variants;
	return t;
}

test "mapTypeToAst — Union of primitives emits TypeUnion with all members" {
	const loc = makeLoc(1, 0);
	const t = makeUnionType([makePrimType(TypeKind.String), makePrimType(TypeKind.Int32)]);
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeUnion;
	const d = out.data as TypeUnionData;
	assert d.typExprMembers.length == 2;
	assert (d.typExprMembers[0].data as IdentifierData).name == "string";
	assert (d.typExprMembers[1].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Union with Struct member recurses into TypeObject" {
	const loc = makeLoc(1, 0);
	const struct = makeStructType("User", ["id"], [makePrimType(TypeKind.Int32)]);
	const t = makeUnionType([makePrimType(TypeKind.Null), struct]);
	const out = mapTypeToAst(t, loc);
	const d = out.data as TypeUnionData;
	assert d.typExprMembers.length == 2;
	assert (d.typExprMembers[0].data as IdentifierData).name == "null";
	assert d.typExprMembers[1].kind == NodeKind.TypeObject;
}

test "mapTypeToAst — single-variant Union emits TypeUnion with one member" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeUnionType([makePrimType(TypeKind.Boolean)]), loc);
	assert out.kind == NodeKind.TypeUnion;
	const d = out.data as TypeUnionData;
	assert d.typExprMembers.length == 1;
	assert (d.typExprMembers[0].data as IdentifierData).name == "boolean";
}

test "mapTypeToAst — empty Union (degenerate) emits TypeUnion with empty members" {
	const loc = makeLoc(1, 0);
	const out = mapTypeToAst(makeUnionType([]), loc);
	assert out.kind == NodeKind.TypeUnion;
	const d = out.data as TypeUnionData;
	assert d.typExprMembers.length == 0;
}

test "mapTypeToAst — nested Union<Union<...>, T> recurses correctly" {
	const loc = makeLoc(1, 0);
	const inner = makeUnionType([makePrimType(TypeKind.String), makePrimType(TypeKind.Int32)]);
	const outer = makeUnionType([inner, makePrimType(TypeKind.Null)]);
	const out = mapTypeToAst(outer, loc);
	const d = out.data as TypeUnionData;
	assert d.typExprMembers.length == 2;
	assert d.typExprMembers[0].kind == NodeKind.TypeUnion;
	const innerData = d.typExprMembers[0].data as TypeUnionData;
	assert innerData.typExprMembers.length == 2;
	assert (d.typExprMembers[1].data as IdentifierData).name == "null";
}

// ===== mapTypeToAst tests — Day 7 (Ref/Ptr/Borrow/Sink/Lent/Var/Distinct → TypeGeneric) =====

function makeModifierType(kind: TypeKind, inner: Type): Type {
	const t = makePrimType(kind);
	t.typeReturn = inner;
	return t;
}

test "mapTypeToAst — Ref<T> emits TypeGeneric(\"Ref\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Ref, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Ref";
	assert d.typExprArgs.length == 1;
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Ptr<T> emits TypeGeneric(\"Ptr\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Ptr, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Ptr";
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Borrow<T> emits TypeGeneric(\"Borrow\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Borrow, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Borrow";
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Sink<T> emits TypeGeneric(\"Sink\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Sink, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Sink";
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Lent<T> emits TypeGeneric(\"Lent\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Lent, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Lent";
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Var<T> emits TypeGeneric(\"Var\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Var, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Var";
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Distinct<T> emits TypeGeneric(\"Distinct\", [T])" {
	const out = mapTypeToAst(makeModifierType(TypeKind.Distinct, makePrimType(TypeKind.Int32)), makeLoc(1, 0));
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Distinct";
	assert (d.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — nested modifier Ref<Ptr<T>> recurses through both layers" {
	const loc = makeLoc(1, 0);
	const inner = makeModifierType(TypeKind.Ptr, makePrimType(TypeKind.Int32));
	const outer = makeModifierType(TypeKind.Ref, inner);
	const out = mapTypeToAst(outer, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Ref";
	assert d.typExprArgs[0].kind == NodeKind.TypeGeneric;
	const innerData = d.typExprArgs[0].data as TypeGenericData;
	assert (innerData.typExprBase.data as IdentifierData).name == "Ptr";
	assert (innerData.typExprArgs[0].data as IdentifierData).name == "int32";
}

test "mapTypeToAst — Ref<Struct> wraps TypeObject inside TypeGeneric" {
	const loc = makeLoc(1, 0);
	const struct = makeStructType("User", ["id"], [makePrimType(TypeKind.Int32)]);
	const out = mapTypeToAst(makeModifierType(TypeKind.Ref, struct), loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Ref";
	assert d.typExprArgs[0].kind == NodeKind.TypeObject;
}

test "mapTypeToAst — a class reaching itself through its own Ref gives getTypeImpl Ref<Holder> inside" {
	const loc = makeLoc(1, 0);
	const holder = makeStructType("Holder", ["next"], []);
	const ref = makeModifierType(TypeKind.Ref, holder);
	holder.typeChildren = [ref];
	const out = mapTypeToAst(ref, loc, true);
	const d = out.data as TypeGenericData;
	assert d.typExprArgs[0].kind == NodeKind.TypeObject;
	const next = (d.typExprArgs[0].data as TypeObjectData).typExprFieldTypes[0];
	assert next.kind == NodeKind.TypeGeneric;
	const nextData = next.data as TypeGenericData;
	assert (nextData.typExprBase.data as IdentifierData).name == "Ref";
	assert (nextData.typExprArgs[0].data as IdentifierData).name == "Holder";
}

test "mapTypeToAst — an unnamed struct reaching itself through its Ref still stops getTypeImpl" {
	const loc = makeLoc(1, 0);
	const anon = makeStructType("", ["next"], []);
	const ref = makeModifierType(TypeKind.Ref, anon);
	anon.typeChildren = [ref];
	let threw = false;
	try { mapTypeToAst(ref, loc, true); } catch (e) { threw = true; }
	assert threw;
}

test "mapTypeToAst — modifier with null inner falls through to <null> sentinel" {
	const loc = makeLoc(1, 0);
	const t = makePrimType(TypeKind.Ref);
	// typeReturn left null
	const out = mapTypeToAst(t, loc);
	assert out.kind == NodeKind.TypeGeneric;
	const d = out.data as TypeGenericData;
	assert (d.typExprBase.data as IdentifierData).name == "Ref";
	assert (d.typExprArgs[0].data as IdentifierData).name == "<null>";
}

// ===== Day 8 tests — nodeToValue emits `nodeType` field for typed Nodes =====

test "nodeToValue — Node with primitive nodeType emits Identifier under \"nodeType\" field" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	ident.nodeType = makePrimType(TypeKind.Int32);
	const v = nodeToValue(ident, objH, arrH);
	assert v.kind == RaiserValueKind.Object;
	const typeFieldVal = wireGet(arrH, objH, v.intVal, "nodeType");
	assert typeFieldVal.kind == RaiserValueKind.Object;
	// The serialized type-AST is an Identifier — read its "name" field.
	const nameVal = wireGet(arrH, objH, typeFieldVal.intVal, "name");
	assert nameVal.kind == RaiserValueKind.String;
	assert heapStringText(arrH, nameVal) == "int32";
	// And its kind is NodeKind.Identifier.
	const kindVal = wireGet(arrH, objH, typeFieldVal.intVal, "kind");
	assert kindVal.kind == RaiserValueKind.Int;
	assert kindVal.intVal == NodeKind.Identifier as int64;
}

test "nodeToValue — Node with null nodeType skips emitting the field" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	// nodeType left null
	const v = nodeToValue(ident, objH, arrH);
	assert v.kind == RaiserValueKind.Object;
	const typeFieldVal = wireGet(arrH, objH, v.intVal, "nodeType");
	// Field absent → heap returns Nil
	assert typeFieldVal.kind == RaiserValueKind.Nil;
}

test "nodeToValue — Node with Struct nodeType emits TypeObject with field info" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const struct = makeStructType("User", ["id", "name"], [makePrimType(TypeKind.Int32), makePrimType(TypeKind.String)]);
	const ident = createNodeAt(NodeKind.Identifier, { name: "u" }, loc);
	ident.nodeType = struct;
	const v = nodeToValue(ident, objH, arrH);
	const typeFieldVal = wireGet(arrH, objH, v.intVal, "nodeType");
	assert typeFieldVal.kind == RaiserValueKind.Object;
	const kindVal = wireGet(arrH, objH, typeFieldVal.intVal, "kind");
	assert kindVal.intVal == NodeKind.TypeObject as int64;
}

test "nodeToValue — TypeObject heap dispatch emits typExprFieldDecorators array (V2)" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const renameDec = createNodeAt(NodeKind.CallExpr, {
		callee: createNodeAt(NodeKind.Identifier, { name: "rename" }, loc),
		arguments: [createNodeAt(NodeKind.StringLiteral, { value: "_id" }, loc)],
	}, loc);
	const t = makeClassWithDecoratedFields("Doc", ["id", "name"], [[renameDec], []]);
	const ident = createNodeAt(NodeKind.Identifier, { name: "d" }, loc);
	ident.nodeType = t;
	const v = nodeToValue(ident, objH, arrH);
	const typeVal = wireGet(arrH, objH, v.intVal, "nodeType");
	assert typeVal.kind == RaiserValueKind.Object;
	const decorsVal = wireGet(arrH, objH, typeVal.intVal, "typExprFieldDecorators");
	// Outer array — 2 entries (one per field)
	assert decorsVal.kind == RaiserValueKind.Array;
	assert heapArrayLen(arrH, decorsVal.intVal) == 2;
	// First inner array — 1 decorator (rename CallExpr)
	const firstInner = heapArrayGet(arrH, decorsVal.intVal, 0);
	assert firstInner.kind == RaiserValueKind.Array;
	assert heapArrayLen(arrH, firstInner.intVal) == 1;
	// Second inner array — empty (name has no decorators)
	const secondInner = heapArrayGet(arrH, decorsVal.intVal, 1);
	assert heapArrayLen(arrH, secondInner.intVal) == 0;
}

test "nodeToValue — synthesized type-AST node has no nested nodeType (recursion terminates)" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	ident.nodeType = makePrimType(TypeKind.Int32);
	const v = nodeToValue(ident, objH, arrH);
	const typeFieldVal = wireGet(arrH, objH, v.intVal, "nodeType");
	// The synthesized Identifier (the type AST) should NOT have its own "nodeType" field.
	const innerTypeField = wireGet(arrH, objH, typeFieldVal.intVal, "nodeType");
	assert innerTypeField.kind == RaiserValueKind.Nil;
}

test "nodeToValue — self-referential nodeType (Tree) terminates via cycle break" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const tree = makePrimType(TypeKind.Struct);
	tree.typeName = "Tree";
	tree.typeNames = ["children"];
	tree.typeChildren = [makeArrayType(TypeKind.Array, tree, 0)];
	const ident = createNodeAt(NodeKind.Identifier, { name: "root" }, loc);
	ident.nodeType = tree;
	// Must not stack-overflow — Day 5 visited barrier breaks the cycle inside mapTypeToAst.
	const v = nodeToValue(ident, objH, arrH);
	const typeFieldVal = wireGet(arrH, objH, v.intVal, "nodeType");
	assert typeFieldVal.kind == RaiserValueKind.Object;
	const kindVal = wireGet(arrH, objH, typeFieldVal.intVal, "kind");
	assert kindVal.intVal == NodeKind.TypeObject as int64;
}

test "nested macro type queries keep the originating nominal field after two expansions" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const child = makeStructType("Payload", ["count"], [makePrimType(TypeKind.Int32)]);
	const childSym = makeSymbol("Payload", SymbolKind.Struct);
	childSym.symbolType = child;
	child.sym = childSym;
	const other = makeStructType("Payload", ["label"], [makePrimType(TypeKind.String)]);
	const otherSym = makeSymbol("Payload", SymbolKind.Struct);
	otherSym.symbolType = other;
	other.sym = otherSym;
	const outer = makeStructType("Container", ["field"], [child]);
	const value = createNodeAt(NodeKind.Identifier, { name: "container" }, loc);
	value.nodeType = outer;
	const first = valueToNode(nodeToValue(value, objH, arrH), objH, arrH, loc);
	const shallow = mapTypeToAst(first.nodeType, loc);
	const fieldType = (shallow.data as TypeObjectData).typExprFieldTypes[0];
	assert fieldType.kind == NodeKind.Identifier;
	const field = createNodeAt(NodeKind.MemberExpr, { object: first, property: "field", isOptional: false }, loc);
	field.nodeTypeAst = fieldType;
	const forwarded = valueToNode(nodeToValue(field, objH, arrH), objH, arrH, loc);
	const repeated = valueToNode(nodeToValue(forwarded, objH, arrH), objH, arrH, loc);
	assert repeated.nodeType == child && repeated.nodeType != other;
	const impl = mapTypeToAst(repeated.nodeType, loc, true);
	assert impl.kind == NodeKind.TypeObject;
	assert (impl.data as TypeObjectData).typExprFieldNames[0] == "count";
}

test "valueToNode — restores nodeType from its bound-type handle" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	const written = makePrimType(TypeKind.Int32);
	ident.nodeType = written;
	const v = nodeToValue(ident, objH, arrH);
	const back = valueToNode(v, objH, arrH, loc);
	assert back.kind == NodeKind.Identifier;
	assert (back.data as IdentifierData).name == "x";
	assert back.nodeType == written;
}

test "valueToNode — a node that never had a type comes back without one" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	const v = nodeToValue(ident, objH, arrH);
	const back = valueToNode(v, objH, arrH, loc);
	assert back.nodeType == null;
}

test "nodeToValue — child Nodes' nodeType cascades through dispatch" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const left = createNodeAt(NodeKind.Identifier, { name: "a" }, loc);
	left.nodeType = makePrimType(TypeKind.Int32);
	const right = createNodeAt(NodeKind.NumberLiteral, { value: 1, isFloat: false, intVal: 1 as int64 }, loc);
	right.nodeType = makePrimType(TypeKind.Int32);
	const expr = createNodeAt(NodeKind.BinaryExpr, { operator: "+", left, right }, loc);
	expr.nodeType = makePrimType(TypeKind.Int32);
	const v = nodeToValue(expr, objH, arrH);
	// Outer BinaryExpr has nodeType
	const outerType = wireGet(arrH, objH, v.intVal, "nodeType");
	assert outerType.kind == RaiserValueKind.Object;
	// Left child has its own nodeType
	const leftVal = wireGet(arrH, objH, v.intVal, "left");
	assert leftVal.kind == RaiserValueKind.Object;
	const leftType = wireGet(arrH, objH, leftVal.intVal, "nodeType");
	assert leftType.kind == RaiserValueKind.Object;
	// Right child likewise
	const rightVal = wireGet(arrH, objH, v.intVal, "right");
	const rightType = wireGet(arrH, objH, rightVal.intVal, "nodeType");
	assert rightType.kind == RaiserValueKind.Object;
}

// ===== Day 9 tests — nodeToValue emits `resolvedSym` for bound Nodes =====

function makeSymbol(name: string, kind: SymbolKind): Symbol {
	return holdSymbol({
		name,
		nameId: 0 as int32,
		symbolKind: kind,
		symbolType: makePrimType(TypeKind.None),
		state: SymbolState.Checked,
		location: makeLoc(1, 0),
		declNode: null as unknown as Node,
		overloads: [],
		nativeName: "",
		exportName: "",
		codegenDecl: "",
		errorReason: "",
		builtinKind: BuiltinKind.None,
		symFlags: 0 as BitSet<SymbolFlag>,
		defaultParams: [],
		modulePath: "",
		headerPath: "",
		jsModulePath: "",
		overloadIdx: 0 as int32,
		disamb: 0 as int32,
		mutatedParams: 0 as int32,
		sunkParams: 0 as int32,
		staticFields: [],
		fieldDecoratorNames: [],
		fieldDecorators: [],
		metaKeys: [],
		metaValues: [],
		nonisolatedFields: [],
		duVariantSlot: 0 as int32,
		itemModule: -1 as int32,
		item: 0 as int32,
		instantiatedFrom: null,
		instanceArgs: null,
		instanceParams: null,
		ctorRoutine: null,
		borrowedFrom: null,
		staticOwner: null,
		typeParamOwner: null,
		typeParams: [],
	});
}

test "nodeToValue — Node with resolvedSym emits { name, symbolKind } object" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "myVar" }, loc);
	ident.resolvedSym = makeSymbol("myVar", SymbolKind.Variable);
	const v = nodeToValue(ident, objH, arrH);
	const symVal = wireGet(arrH, objH, v.intVal, "resolvedSym");
	assert symVal.kind == RaiserValueKind.Object;
	const nameVal = wireGet(arrH, objH, symVal.intVal, "name");
	assert nameVal.kind == RaiserValueKind.String;
	assert heapStringText(arrH, nameVal) == "myVar";
	const kindVal = wireGet(arrH, objH, symVal.intVal, "symbolKind");
	assert kindVal.kind == RaiserValueKind.Int;
	assert kindVal.intVal == SymbolKind.Variable as int64;
}

test "nodeToValue — Node without resolvedSym skips emitting the field" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	// resolvedSym left as null cast
	const v = nodeToValue(ident, objH, arrH);
	const symVal = wireGet(arrH, objH, v.intVal, "resolvedSym");
	assert symVal.kind == RaiserValueKind.Nil;
}

test "nodeToValue — different SymbolKinds preserved correctly" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "fn" }, loc);
	ident.resolvedSym = makeSymbol("fn", SymbolKind.Function);
	const v = nodeToValue(ident, objH, arrH);
	const symVal = wireGet(arrH, objH, v.intVal, "resolvedSym");
	const kindVal = wireGet(arrH, objH, symVal.intVal, "symbolKind");
	assert kindVal.intVal == SymbolKind.Function as int64;
}

function makeOverloadedCall(winnerIdx: number): Node[] {
	const loc = makeLoc(1, 0);
	const first = makeSymbol("f", SymbolKind.Function);
	first.symbolType = makePrimType(TypeKind.Function);
	first.symbolType.typeChildren = [makePrimType(TypeKind.Int32)];
	const second = makeSymbol("f", SymbolKind.Function);
	second.modulePath = "other";
	second.symbolType = makePrimType(TypeKind.Function);
	second.symbolType.typeChildren = [makePrimType(TypeKind.Int32), makePrimType(TypeKind.String)];
	first.overloads = [second];
	const callee = createNodeAt(NodeKind.Identifier, { name: "f" }, loc);
	callee.resolvedSym = first;
	callee.nodeType = first.symbolType;
	const call = createNodeAt(NodeKind.CallExpr, {
		callee, arguments: [], isDirectCall: true, resolvedOverloadIdx: winnerIdx,
	}, loc);
	call.resolvedSym = first;
	return [call, callee];
}

test "nodeToValue — a call's callee shows the overload the call resolved to" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const parts = makeOverloadedCall(1);
	const v = nodeToValue(parts[0], objH, arrH);
	const calleeVal = wireGet(arrH, objH, v.intVal, "callee");
	const params = wireGet(arrH, objH, wireGet(arrH, objH, calleeVal.intVal, "nodeType").intVal, "typExprParams");
	assert heapArrayLen(arrH, params.intVal) == 2;
	assert boundTypeOfObject(arrH, objH, calleeVal.intVal) == parts[0].resolvedSym.overloads[0].symbolType;
	const symVal = wireGet(arrH, objH, calleeVal.intVal, "resolvedSym");
	assert heapStringText(arrH, wireGet(arrH, objH, symVal.intVal, "modulePath")) == "other";
}

test "nodeToValue — a call that resolved to the first overload keeps its callee" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const parts = makeOverloadedCall(0);
	const v = nodeToValue(parts[0], objH, arrH);
	const calleeVal = wireGet(arrH, objH, v.intVal, "callee");
	const params = wireGet(arrH, objH, wireGet(arrH, objH, calleeVal.intVal, "nodeType").intVal, "typExprParams");
	assert heapArrayLen(arrH, params.intVal) == 1;
	assert boundTypeOfObject(arrH, objH, calleeVal.intVal) == parts[1].nodeType;
}

test "valueToNode — a resolved identifier comes back bound to its symbol" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "x" }, loc);
	const sym = makeSymbol("x", SymbolKind.Variable);
	ident.resolvedSym = sym;
	const v = nodeToValue(ident, objH, arrH);
	const back = valueToNode(v, objH, arrH, loc);
	assert back.kind == NodeKind.Identifier;
	assert (back.data as IdentifierData).name == "x";
	assert back.resolvedSym == sym;
	assert back.flags.has(NodeFlag.BoundSym);
}

test "nodeToValue — Symbol with empty name still emits object with empty string" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const ident = createNodeAt(NodeKind.Identifier, { name: "anon" }, loc);
	ident.resolvedSym = makeSymbol("", SymbolKind.Parameter);
	const v = nodeToValue(ident, objH, arrH);
	const symVal = wireGet(arrH, objH, v.intVal, "resolvedSym");
	const nameVal = wireGet(arrH, objH, symVal.intVal, "name");
	assert heapStringText(arrH, nameVal) == "";
}

test "nodeToValue — a resolvedSym carries its item identity and its generic origin" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const origin = makeSymbol("where", SymbolKind.Function);
	origin.itemModule = 3;
	origin.item = 7;
	const instance = makeSymbol("where", SymbolKind.Function);
	instance.itemModule = 3;
	instance.item = 9;
	instance.instantiatedFrom = origin;
	const ident = createNodeAt(NodeKind.Identifier, { name: "where" }, loc);
	ident.resolvedSym = instance;
	const v = nodeToValue(ident, objH, arrH);
	const symVal = wireGet(arrH, objH, v.intVal, "resolvedSym");
	assert wireGet(arrH, objH, symVal.intVal, "item").intVal == 9;
	const from = wireGet(arrH, objH, symVal.intVal, "instantiatedFrom");
	assert from.kind == RaiserValueKind.Object;
	assert wireGet(arrH, objH, from.intVal, "itemModule").intVal == 3;
	assert wireGet(arrH, objH, from.intVal, "item").intVal == 7;
}

test "nodeToValue — child Nodes' resolvedSym cascades through dispatch" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const left = createNodeAt(NodeKind.Identifier, { name: "a" }, loc);
	left.resolvedSym = makeSymbol("a", SymbolKind.Variable);
	const right = createNodeAt(NodeKind.Identifier, { name: "b" }, loc);
	right.resolvedSym = makeSymbol("b", SymbolKind.Function);
	const expr = createNodeAt(NodeKind.BinaryExpr, { operator: "+", left, right }, loc);
	const v = nodeToValue(expr, objH, arrH);
	const leftVal = wireGet(arrH, objH, v.intVal, "left");
	const leftSym = wireGet(arrH, objH, leftVal.intVal, "resolvedSym");
	assert leftSym.kind == RaiserValueKind.Object;
	const leftKind = wireGet(arrH, objH, leftSym.intVal, "symbolKind");
	assert leftKind.intVal == SymbolKind.Variable as int64;
	const rightVal = wireGet(arrH, objH, v.intVal, "right");
	const rightSym = wireGet(arrH, objH, rightVal.intVal, "resolvedSym");
	const rightKind = wireGet(arrH, objH, rightSym.intVal, "symbolKind");
	assert rightKind.intVal == SymbolKind.Function as int64;
}

test "ObjectLiteral keyLocations survive the node→value→node round-trip" {
	const objHeap = createStructHeap();
	const arrHeap = createArrayHeap();
	const loc = makeLoc(3, 1);
	const node = createNodeAt(NodeKind.ObjectLiteral, {
		properties: [mkNumber(1, makeLoc(4, 9)), mkNumber(2, makeLoc(5, 9))],
		keys: ["width", "height"],
		keyLocations: [makeLoc(4, 2), makeLoc(5, 2)],
	}, loc);
	const val = nodeToValue(node, objHeap, arrHeap);
	const back = valueToNode(val, objHeap, arrHeap, loc);
	assert back.kind == NodeKind.ObjectLiteral;
	const d = back.data as ObjectLiteralData;
	assert d.keys.length == 2;
	assert d.keyLocations.length == 2;
	assert d.keyLocations[0].line == 4;
	assert d.keyLocations[0].column == 2;
	assert d.keyLocations[1].line == 5;
	assert d.keyLocations[1].column == 2;
}

test "round-trip InterfaceDecl keeps interfaceExtends" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const orig = createNode(NodeKind.InterfaceDecl, {
		interfaceName: "Child", interfaceFields: ["x"], interfaceFieldTypes: ["number"],
		interfaceExtends: ["Base"], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [[]], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as InterfaceDeclData;
	assert d.interfaceExtends.length == 1, "a dropped extends list is a null array the resolver walks";
	assert d.interfaceExtends[0] == "Base";
}

test "round-trip ClassDecl keeps classImplements" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const orig = createNode(NodeKind.ClassDecl, {
		className: "Pet", classDisplayName: "Pet", classExtends: "Animal", classBody: [] as Node[], nameLocation: loc,
		classImplements: ["Named", "Box<T>"],
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as ClassDeclData;
	assert d.classImplements.length == 2;
	assert d.classImplements[1] == "Box<T>";
}

test "round-trip StructDecl keeps interfaceExtends" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const orig = createNode(NodeKind.StructDecl, {
		interfaceName: "S", interfaceFields: [], interfaceFieldTypes: [],
		interfaceExtends: ["Base"], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as InterfaceDeclData;
	assert d.interfaceExtends.length == 1;
}

test "round-trip StructDecl keeps each field's decorators with their arguments" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const arg = createNode(NodeKind.StringLiteral, { value: "config" }, synthToken(loc));
	const dec = createNode(NodeKind.MacroInvocation, { macroName: "seeds", macroArgs: [arg], macroHasParens: true }, synthToken(loc));
	const orig = createNode(NodeKind.StructDecl, {
		interfaceName: "S", interfaceFields: ["a", "b"], interfaceFieldTypes: ["int32", "int32"],
		interfaceExtends: [] as string[], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [[dec], []], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as InterfaceDeclData;
	assert d.interfaceFieldDecorators.length == 2;
	assert d.interfaceFieldDecorators[0].length == 1 && d.interfaceFieldDecorators[1].length == 0;
	const md = d.interfaceFieldDecorators[0][0].data as MacroInvocationData;
	assert md.macroName == "seeds" && md.macroArgs.length == 1 && md.macroHasParens;
	assert md.macroArgs[0].kind == NodeKind.StringLiteral;
}

test "round-trip pads a declaration built without decorators to one empty row per field" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const orig = createNode(NodeKind.InterfaceDecl, {
		interfaceName: "I", interfaceFields: ["a", "b", "c"], interfaceFieldTypes: ["int32", "int32", "int32"],
		interfaceExtends: [] as string[], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as InterfaceDeclData;
	assert d.interfaceFieldDecorators.length == 3 && d.interfaceFieldDecorators[2].length == 0;
}

test "round-trip keeps the generic params of an interface, a struct, a class and an actor" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const iface = createNode(NodeKind.InterfaceDecl, {
		interfaceName: "Box", interfaceFields: ["v"], interfaceFieldTypes: ["T"],
		interfaceExtends: [] as string[], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [[]], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	iface.typeArg = "T";
	const strukt = createNode(NodeKind.StructDecl, {
		interfaceName: "Cell", interfaceFields: ["v"], interfaceFieldTypes: ["T"],
		interfaceExtends: [] as string[], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [[]], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	strukt.typeArg = "T:number";
	const cls = createNode(NodeKind.ClassDecl, { className: "Pair", classDisplayName: "Pair", classExtends: "", classBody: [] as Node[], nameLocation: loc, classImplements: [] as string[] }, synthToken(loc));
	cls.typeArg = "A,B:number";
	const act = createNode(NodeKind.ActorDecl, { actorName: "Worker", actorBody: [] as Node[], nameLocation: loc }, synthToken(loc));
	act.typeArg = "M";
	assert valueToNode(nodeToValue(iface, objH, arrH), objH, arrH, loc).typeArg == "T";
	assert valueToNode(nodeToValue(strukt, objH, arrH), objH, arrH, loc).typeArg == "T:number";
	assert valueToNode(nodeToValue(cls, objH, arrH), objH, arrH, loc).typeArg == "A,B:number";
	assert valueToNode(nodeToValue(act, objH, arrH), objH, arrH, loc).typeArg == "M";
}

test "round-trip TypeAliasDecl keeps aliasGenericParams" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.TypeAliasDecl, {
		aliasName: "Box", aliasType: "T", aliasIsDistinct: false,
		aliasGenericParams: "T", discriminantName: "", discriminantType: "",
		variantKeys: [], variantTypes: [], nameLocation: loc,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as TypeAliasDeclData;
	assert d.aliasGenericParams == "T";
}

test "round-trip of a match alias keeps its discriminant, its variants and the struct form" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.TypeAliasDecl, {
		aliasName: "Shape", aliasType: "| {} | { size: int32 }", aliasIsDistinct: false,
		aliasGenericParams: "", discriminantName: "kind", discriminantType: "Kind",
		variantKeys: ["Kind.A", "Kind.B"], variantTypes: ["{}", "{ size: int32 }"], nameLocation: loc,
	}, synthToken(loc));
	orig.flags = orig.flags.incl(NodeFlag.ValueUnion);
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as TypeAliasDeclData;
	assert d.discriminantName == "kind" && d.discriminantType == "Kind";
	assert d.variantKeys.join(",") == "Kind.A,Kind.B" && d.variantTypes.join(",") == "{},{ size: int32 }";
	assert back.flags.has(NodeFlag.ValueUnion);
}

test "round-trip WhileStmt keeps whileLabel" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const body = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const orig = createNode(NodeKind.WhileStmt, {
		whileCondition: mkNumber(1, loc), whileBody: body, whileLabel: "outer", unrollHint: false,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as WhileStmtData;
	assert d.whileLabel == "outer";
}

test "round-trip NumberLiteral keeps isBitPattern and outOfRangeText" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.NumberLiteral, {
		value: 7, isFloat: false, intVal: 7 as int64,
		isBitPattern: true, outOfRangeText: "0xFF",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as NumberLiteralData;
	assert d.isBitPattern, "bit-pattern-ness is not recomputable from the value";
	assert d.outOfRangeText == "0xFF";
}

test "round-trip InterfaceDecl keeps interfaceExtends" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const orig = createNode(NodeKind.InterfaceDecl, {
		interfaceName: "Child", interfaceFields: ["x"], interfaceFieldTypes: ["number"],
		interfaceExtends: ["Base"], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [[]], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as InterfaceDeclData;
	assert d.interfaceExtends.length === 1, "a dropped extends list is a null array the resolver walks";
	assert d.interfaceExtends[0] === "Base";
}

test "round-trip StructDecl keeps interfaceExtends" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(3, 1);
	const orig = createNode(NodeKind.StructDecl, {
		interfaceName: "S", interfaceFields: [], interfaceFieldTypes: [],
		interfaceExtends: ["Base"], nameLocation: loc, interfaceFieldVisibility: [] as string[], interfaceFieldDecorators: [], interfaceOptionalFields: [] as string[], nativeName: "",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as InterfaceDeclData;
	assert d.interfaceExtends.length === 1;
}

test "round-trip TypeAliasDecl keeps aliasGenericParams" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.TypeAliasDecl, {
		aliasName: "Box", aliasType: "T", aliasIsDistinct: false,
		aliasGenericParams: "T", discriminantName: "", discriminantType: "",
		variantKeys: [], variantTypes: [], nameLocation: loc,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as TypeAliasDeclData;
	assert d.aliasGenericParams === "T";
}

test "round-trip WhileStmt keeps whileLabel" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const body = createNode(NodeKind.BlockStmt, { statements: [] }, synthToken(loc));
	const orig = createNode(NodeKind.WhileStmt, {
		whileCondition: mkNumber(1, loc), whileBody: body, whileLabel: "outer", unrollHint: false,
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as WhileStmtData;
	assert d.whileLabel === "outer";
}

test "round-trip NumberLiteral keeps isBitPattern and outOfRangeText" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const orig = createNode(NodeKind.NumberLiteral, {
		value: 7, isFloat: false, intVal: 7 as int64,
		isBitPattern: true, outOfRangeText: "0xFF",
	}, synthToken(loc));
	const back = valueToNode(nodeToValue(orig, objH, arrH), objH, arrH, loc);
	const d = back.data as NumberLiteralData;
	assert d.isBitPattern, "bit-pattern-ness is not recomputable from the value";
	assert d.outOfRangeText === "0xFF";
}

test "the node wire lays out its symbols and locations by class and leaves each node to be read by name" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(2, 1);
	const callee = createNodeAt(NodeKind.Identifier, { name: "f" }, loc);
	callee.resolvedSym = makeSymbol("f", SymbolKind.Function);
	const arg = createNodeAt(NodeKind.ObjectLiteral, { properties: [mkNumber(1, loc)], keys: ["a"], keyLocations: [makeLoc(2, 4)] }, loc);
	const call = createNodeAt(NodeKind.CallExpr, { callee, arguments: [arg], isDirectCall: true, resolvedOverloadIdx: 0 }, loc);
	nodeToValue(call, objH, arrH);
	assert objH.objects.length == 6;
	let laid = 0;
	for (const obj of objH.objects) {
		if (obj.classType.fields.length == 0) {
			assert obj.slots.length == 0 && obj.added[0] == "kind";
			continue;
		}
		assert obj.added.length == 0, `wire field '${obj.added.length > 0 ? obj.added[0] : ""}' sits past the layout`;
		assert obj.slots.length == obj.classType.fields.length;
		laid += 1;
	}
	assert laid == 2;
}

test "a wire node whose kind a macro rewrote is read by name" {
	const objH = createStructHeap();
	const arrH = createArrayHeap();
	const loc = makeLoc(1, 0);
	const v = nodeToValue(createNodeAt(NodeKind.Identifier, { name: "x" }, loc), objH, arrH);
	wireSet(arrH, objH, v.intVal, "kind", raiserInt(NodeKind.StringLiteral as int64));
	wireSet(arrH, objH, v.intVal, "value", heapAllocStoredString(arrH, "s"));
	assert objH.objects[handleIndex(v.intVal)].slots.length == 0;
	const back = valueToNode(v, objH, arrH, loc);
	assert back.kind == NodeKind.StringLiteral;
	assert (back.data as StringLiteralData).value == "s";
}
