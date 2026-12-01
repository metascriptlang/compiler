import {
	Node, NodeKind, NodeFlag, SourceLocation, DeclKind, SymbolKind, SymbolFlag, Symbol, Type, TypeKind, createNode,
	BinaryExprData, UnaryExprData, CallExprData, VariableDeclData, PropertyDeclData, TypeAssertionData, HiddenStdConvData,
	NumberLiteralData, StringLiteralData, BooleanLiteralData,
	MemberExprData, ArrayAccessData, ArrayLiteralData, ObjectLiteralData, ConditionalExprData, SpreadExprData, HiddenDerefData, BuiltinKind } from "../ast/node";
import { isIntegerType, isFloatType, isStringLike, createPrimitive, enumMemberValue, isPlainFunctionPointer } from "./types";
import { hasFlag } from "./symbol";
import { makeNumber, makeFloatNumber, makeIntNumber, makeString, makeBool, syntheticToken } from "./literalNodes";
import { int64Bits } from "../utils/stdBackport";

const CONSTANT_CHAIN_LIMIT: int32 = 64;

export function foldConstantExpression(node: Node): Node {
	const literal = constantLiteralOf(node, 0);
	return literal != null ? literal : node;
}

function isInlineConstantType(t: Type | null): boolean {
	if (t == null) return false;
	return isIntegerType(t) || isFloatType(t) || t.kind == TypeKind.Number || t.kind == TypeKind.Boolean;
}

function constDeclType(sym: Symbol | null): Type | null {
	if (sym == null || sym.declNode == null) return null;
	return sym.declNode.nodeType != null ? sym.declNode.nodeType : sym.symbolType;
}

export function constBindingInitializer(sym: Symbol | null): Node | null {
	if (sym == null || sym.symbolKind != SymbolKind.Variable) return null;
	if (sym.symFlags.has(SymbolFlag.Mutable)) return null;
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl) return null;
	const d = decl.data as VariableDeclData;
	if (d.declKind != DeclKind.Const) return null;
	return d.initializer;
}

function constInitializer(node: Node): Node {
	const none = null as unknown as Node;
	const sym = node.resolvedSym;
	if (sym == null || !isInlineConstantType(constDeclType(sym))) return none;
	const init = constBindingInitializer(sym);
	return init == null ? none : init;
}
function readonlyStaticInitializer(node: Node): Node {
	const none = null as unknown as Node;
	const sym = node.resolvedSym;
	if (sym == null || !sym.symFlags.has(SymbolFlag.Static) || sym.symFlags.has(SymbolFlag.Mutable)) return none;
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.PropertyDecl || !isInlineConstantType(decl.nodeType)) return none;
	const d = decl.data as PropertyDeclData;
	if (!d.propIsStatic || !d.propIsReadonly || d.propInitializer == null) return none;
	return d.propInitializer;
}


export function enumMemberLiteral(expr: Node): Node | null {
	if (expr == null || expr.kind != NodeKind.Identifier || expr.nodeType == null) return null;
	const sym = expr.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.EnumMember) return null;
	const t = expr.nodeType;
	const enumType = t.kind == TypeKind.Enum ? t : (t.kind == TypeKind.EnumLiteral ? t.typeReturn : null);
	if (enumType == null || enumType.kind != TypeKind.Enum) return null;
	const index: int32 = enumType.typeNames.indexOf(sym.name) as int32;
	return index < 0 ? null : makeTypedInteger(enumMemberValue(enumType, index) as int64, createPrimitive(TypeKind.Int32), expr.location);
}

export function literalTakesType(literal: Node, t: Type | null): boolean {
	if (literal.kind == NodeKind.BooleanLiteral) return t == null || t.kind == TypeKind.Boolean;
	if (literal.kind != NodeKind.NumberLiteral) return false;
	if (t == null) return true;
	if (isFloat32Type(literal.nodeType) && !isFloat32Type(t)) return false;
	return !isIntegerType(t) || !(literal.data as NumberLiteralData).isFloat;
}

function retypedLiteral(literal: Node, t: Type | null, loc: SourceLocation): Node {
	const none = null as unknown as Node;
	if (!literalTakesType(literal, t)) return none;
	if (literal.kind == NodeKind.BooleanLiteral) return makeBool((literal.data as BooleanLiteralData).boolValue, loc);
	const nd = literal.data as NumberLiteralData;
	if (t != null && isIntegerType(t)) return makeTypedInteger(wrapToWidth(nd.intVal as uint64, t), t, loc);
	const value = constHoldsFloat(literal) ? constFloatValue(literal) : isFloat32Type(t) ? integerAsFloat32(nd) : nd.value;
	const copy = createNode(NodeKind.NumberLiteral, { value: value, isFloat: nd.isFloat, intVal: nd.intVal, outOfRangeText: nd.outOfRangeText, isBitPattern: nd.isBitPattern }, syntheticToken(loc));
	copy.nodeType = t != null ? t : literal.nodeType;
	return copy;
}

function builtinFloatConstant(ident: Node): Node {
	const sym = ident.resolvedSym;
	if (sym == null || (sym.builtinKind != BuiltinKind.NaN && sym.builtinKind != BuiltinKind.Infinity)) return null as unknown as Node;
	const n = makeNumber(sym.builtinKind == BuiltinKind.NaN ? NaN : Infinity, ident.location);
	n.nodeType = createPrimitive(TypeKind.Float64);
	return n;
}

function integerAsFloat32(d: NumberLiteralData): number {
	const narrowed: float32 = d.intVal < 0 && d.value > 0 ? (d.intVal as uint64) as float32 : d.intVal as float32;
	return narrowed as float64;
}

function convertedLiteral(literal: Node, t: Type | null, loc: SourceLocation): Node {
	if (literal.kind == NodeKind.NumberLiteral && t != null && (isIntegerType(t) || t.kind == TypeKind.Char) && constHoldsFloat(literal)) return truncatedInteger(literal, t, loc);
	if (t != null && t.kind == TypeKind.Char) return byteLiteral(literal, t, loc);
	return retypedLiteral(literal, t, loc);
}

function byteLiteral(literal: Node, t: Type, loc: SourceLocation): Node {
	if (literal.kind != NodeKind.NumberLiteral) return null as unknown as Node;
	const value = (literal.data as NumberLiteralData).intVal;
	const unsignedHigh = value < 0 && literal.nodeType != null && isUnsignedIntegerType(literal.nodeType);
	return !unsignedHigh && value >= 0 && value <= 255 ? makeTypedInteger(value, t, loc) : null as unknown as Node;
}

function truncatedInteger(literal: Node, t: Type, loc: SourceLocation): Node {
	const v = constFloatValue(literal);
	if (!floatTruncatesInto(v, t)) return null as unknown as Node;
	const value: int64 = v >= 9223372036854775808.0 ? int64Bits(v as uint64) : v as int64;
	return makeTypedInteger(value, t, loc);
}

export function floatTruncatesInto(v: number, t: Type): boolean {
	return match (t.kind) {
		TypeKind.Int8   => v > -129.0 && v < 128.0,
		TypeKind.Int16  => v > -32769.0 && v < 32768.0,
		TypeKind.Int32  => v > -2147483649.0 && v < 2147483648.0,
		TypeKind.Int64  => v >= -9223372036854775808.0 && v < 9223372036854775808.0,
		TypeKind.Uint8  => v > -1.0 && v < 256.0,
		TypeKind.Uint16 => v > -1.0 && v < 65536.0,
		TypeKind.Uint32 => v > -1.0 && v < 4294967296.0,
		TypeKind.Uint64 => v > -1.0 && v < 18446744073709551616.0,
		TypeKind.Char   => v > -1.0 && v < 256.0,
		_ => false,
	};
}

export function constHoldsFloat(folded: Node): boolean {
	const t = folded.nodeType;
	if (t != null && isIntegerType(t)) return false;
	if (t != null && (isFloatType(t) || t.kind == TypeKind.Number)) return true;
	return (folded.data as NumberLiteralData).isFloat;
}

export function constFloatValue(folded: Node): number {
	const v = (folded.data as NumberLiteralData).value;
	return isFloat32Type(folded.nodeType) ? roundedToFloat32(v) : v;
}

function roundedToFloat32(v: number): number {
	const narrowed = v as float32;
	return narrowed as float64;
}

export function isUntypedIntegerConstant(expr: Node, depth: int32): boolean {
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return false;
	if (expr.kind == NodeKind.NumberLiteral) return !(expr.data as NumberLiteralData).isFloat;
	if (expr.kind == NodeKind.Identifier) {
		const initializer = constInitializer(expr);
		if (initializer == null || (expr.resolvedSym.declNode.data as VariableDeclData).declType != "") return false;
		return isUntypedIntegerConstant(initializer, depth + 1);
	}
	if (expr.kind == NodeKind.MemberExpr) {
		const initializer = readonlyStaticInitializer(expr);
		if (initializer == null || (expr.resolvedSym.declNode.data as PropertyDeclData).propType != "") return false;
		return isUntypedIntegerConstant(initializer, depth + 1);
	}
	if (expr.kind == NodeKind.BinaryExpr) {
		const d = expr.data as BinaryExprData;
		return !expr.flags.has(NodeFlag.UserOp) && isUntypedIntegerConstant(d.left, depth + 1) && isUntypedIntegerConstant(d.right, depth + 1);
	}
	if (expr.kind == NodeKind.UnaryExpr) return !expr.flags.has(NodeFlag.UserOp) && isUntypedIntegerConstant((expr.data as UnaryExprData).operand, depth + 1);
	return false;
}

export function isUntypedConstant(expr: Node, depth: int32): boolean {
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return false;
	if (expr.kind == NodeKind.NumberLiteral) return true;
	if (expr.kind == NodeKind.Identifier) {
		if (builtinFloatConstant(expr) != null) return true;
		const initializer = constInitializer(expr);
		if (initializer == null || (expr.resolvedSym.declNode.data as VariableDeclData).declType != "") return false;
		return isUntypedConstant(initializer, depth + 1);
	}
	if (expr.kind == NodeKind.MemberExpr) {
		const initializer = readonlyStaticInitializer(expr);
		if (initializer == null || (expr.resolvedSym.declNode.data as PropertyDeclData).propType != "") return false;
		return isUntypedConstant(initializer, depth + 1);
	}
	if (expr.kind == NodeKind.BinaryExpr) {
		const d = expr.data as BinaryExprData;
		return !expr.flags.has(NodeFlag.UserOp) && isUntypedConstant(d.left, depth + 1) && isUntypedConstant(d.right, depth + 1);
	}
	if (expr.kind == NodeKind.UnaryExpr) return !expr.flags.has(NodeFlag.UserOp) && isUntypedConstant((expr.data as UnaryExprData).operand, depth + 1);
	return false;
}

export function isCompileTimeValue(expr: Node, depth: int32): boolean {
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return false;
	return match (expr.kind) {
		NodeKind.NumberLiteral => true,
		NodeKind.StringLiteral => true,
		NodeKind.BooleanLiteral => true,
		NodeKind.BigIntLiteral => true,
		NodeKind.NullLiteral => true,
		NodeKind.Identifier => isCompileTimeBinding(expr, depth),
		NodeKind.MemberExpr => readonlyStaticInitializer(expr) != null || isCompileTimeValue((expr.data as MemberExprData).object, depth),
		NodeKind.ArrayAccess => isCompileTimeValue((expr.data as ArrayAccessData).array, depth) && isCompileTimeValue((expr.data as ArrayAccessData).index, depth),
		NodeKind.ArrayLiteral => allCompileTimeValues((expr.data as ArrayLiteralData).elements, depth),
		NodeKind.ObjectLiteral => allCompileTimeValues((expr.data as ObjectLiteralData).properties, depth),
		NodeKind.SpreadExpr => isCompileTimeValue((expr.data as SpreadExprData).spreadArg, depth),
		NodeKind.BinaryExpr => !expr.flags.has(NodeFlag.UserOp) && isCompileTimeValue((expr.data as BinaryExprData).left, depth) && isCompileTimeValue((expr.data as BinaryExprData).right, depth),
		NodeKind.UnaryExpr => !expr.flags.has(NodeFlag.UserOp) && isCompileTimeValue((expr.data as UnaryExprData).operand, depth),
		NodeKind.ConditionalExpr => isCompileTimeValue((expr.data as ConditionalExprData).ternaryCondition, depth)
			&& isCompileTimeValue((expr.data as ConditionalExprData).ternaryConsequent, depth)
			&& isCompileTimeValue((expr.data as ConditionalExprData).ternaryAlternate, depth),
		NodeKind.TypeAssertion => isCompileTimeValue((expr.data as TypeAssertionData).asExpr, depth),
		NodeKind.HiddenStdConv => (expr.data as HiddenStdConvData).convType.kind != TypeKind.Borrow
			&& isCompileTimeValue((expr.data as HiddenStdConvData).convExpr, depth),
		NodeKind.HiddenSubConv => isCompileTimeValue((expr.data as HiddenStdConvData).convExpr, depth),
		NodeKind.HiddenDeref => isCompileTimeValue((expr.data as HiddenDerefData).expr, depth),
		_ => false,
	};
}

export function isUserOperatorConstant(expr: Node, depth: int32): boolean {
	return userOperatorIn(expr, depth) && overCompileTimeValues(expr, depth);
}

function userOperatorIn(expr: Node, depth: int32): boolean {
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return false;
	if (expr.flags.has(NodeFlag.UserOp)) return true;
	return match (expr.kind) {
		NodeKind.BinaryExpr => userOperatorIn((expr.data as BinaryExprData).left, depth + 1) || userOperatorIn((expr.data as BinaryExprData).right, depth + 1),
		NodeKind.UnaryExpr => userOperatorIn((expr.data as UnaryExprData).operand, depth + 1),
		NodeKind.TypeAssertion => userOperatorIn((expr.data as TypeAssertionData).asExpr, depth + 1),
		NodeKind.HiddenStdConv => userOperatorIn((expr.data as HiddenStdConvData).convExpr, depth + 1),
		_ => false,
	};
}

function overCompileTimeValues(expr: Node, depth: int32): boolean {
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return false;
	return match (expr.kind) {
		NodeKind.BinaryExpr => overCompileTimeValues((expr.data as BinaryExprData).left, depth + 1) && overCompileTimeValues((expr.data as BinaryExprData).right, depth + 1),
		NodeKind.UnaryExpr => overCompileTimeValues((expr.data as UnaryExprData).operand, depth + 1),
		NodeKind.TypeAssertion => overCompileTimeValues((expr.data as TypeAssertionData).asExpr, depth + 1),
		NodeKind.HiddenStdConv => overCompileTimeValues((expr.data as HiddenStdConvData).convExpr, depth + 1),
		_ => isCompileTimeValue(expr, depth),
	};
}

function allCompileTimeValues(nodes: Node[], depth: int32): boolean {
	for (const n of nodes) {
		if (!isCompileTimeValue(n, depth)) return false;
	}
	return true;
}

function isCompileTimeBinding(ident: Node, depth: int32): boolean {
	const sym = ident.resolvedSym;
	if (sym == null) return false;
	if (sym.symbolKind == SymbolKind.EnumMember) return true;
	if (sym.symbolKind != SymbolKind.Variable || sym.symFlags.has(SymbolFlag.Mutable)) return false;
	if (!sym.symFlags.has(SymbolFlag.Global) || sym.symFlags.has(SymbolFlag.StaticLocal)) return false;
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl) return false;
	const d = decl.data as VariableDeclData;
	return d.declKind == DeclKind.Const && isCompileTimeValue(d.initializer, depth + 1);
}

export function exactUntypedInteger(expr: Node, depth: int32): Node {
	const none = null as unknown as Node;
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return none;
	match (expr.kind) {
		NodeKind.NumberLiteral => {
			const d = expr.data as NumberLiteralData;
			if (d.isFloat || d.outOfRangeText != "" || (d.intVal < 0 && d.value > 0)) return none;
			return makeTypedInteger(d.intVal, createPrimitive(TypeKind.Int64), expr.location);
		},
		NodeKind.Identifier => {
			const initializer = constInitializer(expr);
			if (initializer == null || (expr.resolvedSym.declNode.data as VariableDeclData).declType != "") return none;
			return exactWithin(exactUntypedInteger(initializer, depth + 1), expr.resolvedSym.declNode.nodeType);
		},
		NodeKind.MemberExpr => {
			const initializer = readonlyStaticInitializer(expr);
			if (initializer == null || (expr.resolvedSym.declNode.data as PropertyDeclData).propType != "") return none;
			return exactWithin(exactUntypedInteger(initializer, depth + 1), expr.resolvedSym.declNode.nodeType);
		},
		NodeKind.BinaryExpr => {
			const d = expr.data as BinaryExprData;
			if (isComparisonOperator(d.operator) || expr.flags.has(NodeFlag.UserOp)) return none;
			const left = exactUntypedInteger(d.left, depth + 1);
			if (left == null) return none;
			const right = exactUntypedInteger(d.right, depth + 1);
			if (right == null) return none;
			return exactIntegerBinary(d.operator, integerValueOf(left), integerValueOf(right), expr.location);
		},
		NodeKind.UnaryExpr => {
			const d = expr.data as UnaryExprData;
			const operand = exactUntypedInteger(d.operand, depth + 1);
			if (operand == null || expr.flags.has(NodeFlag.UserOp) || (d.unaryOp != "-" && d.unaryOp != "+" && d.unaryOp != "~")) return none;
			const value = integerValueOf(operand);
			if (d.unaryOp == "-" && value == signedMinValue(createPrimitive(TypeKind.Int64))) return none;
			if (d.unaryOp == "~" && !integerValueFits(value, createPrimitive(TypeKind.Int32))) return none;
			const bits: uint64 = match (d.unaryOp) {
				"-" => 0 - (value as uint64),
				"~" => ~(value as uint64),
				_ => value as uint64,
			};
			return makeTypedInteger(int64Bits(bits), createPrimitive(TypeKind.Int64), expr.location);
		},
		_ => {},
	};
	return none;
}

function isBitwiseOperator(op: string): boolean {
	return op == "&" || op == "|" || op == "^" || op == "<<" || op == ">>";
}

function exactIntegerBinary(op: string, left: int64, right: int64, loc: SourceLocation): Node {
	const none = null as unknown as Node;
	const wide = createPrimitive(TypeKind.Int64);
	if (!isBitwiseOperator(op)) return foldIntegerArithmetic(op, left, right, wide, loc, none);
	const narrow = createPrimitive(TypeKind.Int32);
	if (!integerValueFits(left, narrow) || !integerValueFits(right, narrow)) return none;
	const folded = foldIntegerArithmetic(op, left, right, narrow, loc, none);
	return folded == null ? none : makeTypedInteger(integerValueOf(folded), wide, loc);
}

export function integerValueOf(literal: Node): int64 {
	return (literal.data as NumberLiteralData).intVal;
}

export function integerValueFits(value: int64, t: Type): boolean {
	if (!isIntegerType(t)) return false;
	if (isUnsignedIntegerType(t) && value < 0) return false;
	return integerBitWidth(t) == 64 || wrapToWidth(value as uint64, t) == value;
}

export function typedIntegerLiteral(value: int64, t: Type, loc: SourceLocation): Node {
	return makeTypedInteger(value, t, loc);
}

function exactWithin(literal: Node, t: Type | null): Node {
	if (literal == null || t == null || !integerValueFits(integerValueOf(literal), t)) return null as unknown as Node;
	return literal;
}

function foldedOperand(expr: Node, depth: int32): Node {
	if (expr != null && (expr.kind == NodeKind.NumberLiteral || expr.kind == NodeKind.BooleanLiteral)) return expr;
	return constantLiteralOf(expr, depth);
}

export function constantLiteralOf(expr: Node, depth: int32): Node {
	const none = null as unknown as Node;
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return none;
	match (expr.kind) {
		NodeKind.NumberLiteral => { return retypedLiteral(expr, expr.nodeType, expr.location); },
		NodeKind.BooleanLiteral => { return retypedLiteral(expr, expr.nodeType, expr.location); },
		NodeKind.Identifier => {
			const builtin = builtinFloatConstant(expr);
			if (builtin != null) return builtin;
			const initializer = constInitializer(expr);
			if (initializer == null) return none;
			const value = constantLiteralOf(initializer, depth + 1);
			if (value == null) return none;
			return retypedLiteral(value, constDeclType(expr.resolvedSym), expr.location);
		},
		NodeKind.MemberExpr => {
			const initializer = readonlyStaticInitializer(expr);
			if (initializer == null) return none;
			const value = constantLiteralOf(initializer, depth + 1);
			if (value == null) return none;
			return retypedLiteral(value, expr.resolvedSym.declNode.nodeType, expr.location);
		},
		NodeKind.BinaryExpr => {
			const d = expr.data as BinaryExprData;
			const left = foldedOperand(d.left, depth + 1);
			if (left == null) return none;
			const right = foldedOperand(d.right, depth + 1);
			if (right == null) return none;
			const folded = foldBinaryLiterals(d.operator, left, right, expr);
			return folded != expr ? folded : none;
		},
		NodeKind.UnaryExpr => {
			const d = expr.data as UnaryExprData;
			const operand = foldedOperand(d.operand, depth + 1);
			if (operand == null) return none;
			const folded = foldUnaryLiteral(d.unaryOp, operand, expr);
			return folded != expr ? folded : none;
		},
		NodeKind.TypeAssertion => {
			const target = expr.nodeType;
			if (target == null || !(isIntegerType(target) || isFloatType(target) || target.kind == TypeKind.Number || target.kind == TypeKind.Char)) return none;
			const asserted = (expr.data as TypeAssertionData).asExpr;
			const ordinal = isIntegerType(target) ? enumMemberLiteral(asserted) : null;
			const inner = ordinal != null ? ordinal : constantLiteralOf(asserted, depth + 1);
			if (inner == null) return none;
			return convertedLiteral(inner, target, expr.location);
		},
		NodeKind.HiddenStdConv => {
			const inner = constantLiteralOf((expr.data as HiddenStdConvData).convExpr, depth + 1);
			if (inner == null || !isIntegerType(expr.nodeType)) return none;
			return retypedLiteral(inner, expr.nodeType, expr.location);
		},
		_ => {},
	};
	return none;
}

function constBindingInitializer(ident: Node): Node {
	const none = null as unknown as Node;
	const sym = ident.resolvedSym;
	if (sym == null || sym.symbolKind != SymbolKind.Variable || sym.symFlags.has(SymbolFlag.Mutable)) return none;
	const decl = sym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl) return none;
	const d = decl.data as VariableDeclData;
	return d.declKind == DeclKind.Const && readonlyDataTypeShape(decl.nodeType, 0) ? d.initializer : none;
}

function isScalarLiteral(node: Node): boolean {
	return node != null && (node.kind == NodeKind.NumberLiteral || node.kind == NodeKind.BooleanLiteral);
}

function scalarTreeOf(expr: Node, depth: int32): Node {
	const tree = constantTreeOf(expr, depth);
	return isScalarLiteral(tree) ? tree : null as unknown as Node;
}

function constantTreeOf(expr: Node, depth: int32): Node {
	const none = null as unknown as Node;
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return none;
	const scalar = constantLiteralOf(expr, depth);
	if (scalar != null) return scalar;
	match (expr.kind) {
		NodeKind.Identifier => {
			const initializer = constBindingInitializer(expr);
			return initializer != null ? constantTreeOf(initializer, depth + 1) : none;
		},
		NodeKind.ArrayLiteral => {
			if (!readonlyDataTypeShape(expr.nodeType, 0)) return none;
			const elements: Node[] = [];
			for (const e of (expr.data as ArrayLiteralData).elements) {
				const folded = constantTreeOf(e, depth + 1);
				if (folded == null) return none;
				elements.push(folded);
			}
			const copy = createNode(NodeKind.ArrayLiteral, { elements: elements }, syntheticToken(expr.location));
			copy.nodeType = expr.nodeType;
			return copy;
		},
		NodeKind.ObjectLiteral => {
			if (!readonlyDataTypeShape(expr.nodeType, 0)) return none;
			const od = expr.data as ObjectLiteralData;
			const properties: Node[] = [];
			for (const p of od.properties) {
				const folded = constantTreeOf(p, depth + 1);
				if (folded == null) return none;
				properties.push(folded);
			}
			const copy = createNode(NodeKind.ObjectLiteral, { properties: properties, keys: od.keys.slice(0), keyLocations: od.keyLocations.slice(0) }, syntheticToken(expr.location));
			copy.nodeType = expr.nodeType;
			return copy;
		},
		NodeKind.ArrayAccess => {
			const d = expr.data as ArrayAccessData;
			const array = constantTreeOf(d.array, depth + 1);
			const index = scalarTreeOf(d.index, depth + 1);
			if (array == null || array.kind != NodeKind.ArrayLiteral || index == null || index.kind != NodeKind.NumberLiteral) return none;
			const nd = index.data as NumberLiteralData;
			const elements = (array.data as ArrayLiteralData).elements;
			if (nd.isFloat || nd.intVal < 0 || nd.intVal >= (elements.length as int64)) return none;
			return elements[nd.intVal as int32];
		},
		NodeKind.MemberExpr => {
			const d = expr.data as MemberExprData;
			const object = constantTreeOf(d.object, depth + 1);
			if (object == null || object.kind != NodeKind.ObjectLiteral) return none;
			const od = object.data as ObjectLiteralData;
			const at = od.keys.indexOf(d.property);
			return at >= 0 ? od.properties[at] : none;
		},
		NodeKind.HiddenStdConv => {
			const inner = scalarTreeOf((expr.data as HiddenStdConvData).convExpr, depth + 1);
			return inner != null ? retypedLiteral(inner, expr.nodeType, expr.location) : none;
		},
		NodeKind.TypeAssertion => {
			const inner = scalarTreeOf((expr.data as TypeAssertionData).asExpr, depth + 1);
			return inner != null ? convertedLiteral(inner, expr.nodeType, expr.location) : none;
		},
		NodeKind.BinaryExpr => {
			const d = expr.data as BinaryExprData;
			const left = scalarTreeOf(d.left, depth + 1);
			const right = left != null ? scalarTreeOf(d.right, depth + 1) : none;
			if (right == null) return none;
			const folded = foldBinaryLiterals(d.operator, left, right, expr);
			return folded != expr ? folded : none;
		},
		NodeKind.UnaryExpr => {
			const d = expr.data as UnaryExprData;
			const operand = scalarTreeOf(d.operand, depth + 1);
			if (operand == null) return none;
			const folded = foldUnaryLiteral(d.unaryOp, operand, expr);
			return folded != expr ? folded : none;
		},
		_ => {},
	};
	return none;
}

function holdsHookedValue(t: Type | null, declaresHook: (owner: Type) => boolean, depth: int32): boolean {
	if (t == null || depth > READONLY_DATA_DEPTH_LIMIT) return false;
	if (t.kind == TypeKind.SizedArray) return holdsHookedValue(t.typeReturn, declaresHook, depth + 1);
	if (t.kind != TypeKind.Struct) return false;
	if (declaresHook(t)) return true;
	for (const f of t.typeChildren) {
		if (holdsHookedValue(f, declaresHook, depth + 1)) return true;
	}
	return false;
}

export function foldConstInitializer(binding: Node, declaresHook: (owner: Type) => boolean): void {
	const d = binding.data as VariableDeclData;
	if (d.declKind != DeclKind.Const || d.initializer == null || !readonlyDataTypeShape(binding.nodeType, 0)) return;
	if (holdsHookedValue(binding.nodeType, declaresHook, 0)) return;
	if (isScalarLiteral(d.initializer) || readonlyDataInitializer(d.initializer, 0)) return;
	const folded = constantTreeOf(d.initializer, 0);
	if (folded == null) return;
	if (isScalarLiteral(folded)) {
		const typed = retypedLiteral(folded, binding.nodeType, d.initializer.location);
		if (typed != null) d.initializer = typed;
		return;
	}
	if (binding.nodeType != null) folded.nodeType = binding.nodeType;
	d.initializer = folded;
}

export function foldConstAggregateLeaves(binding: Node, declaresHook: (owner: Type) => boolean): void {
	const d = binding.data as VariableDeclData;
	if (d.declKind != DeclKind.Const || d.initializer == null) return;
	const init = d.initializer;
	if (init.kind == NodeKind.ArrayLiteral) {
		const elements = (init.data as ArrayLiteralData).elements;
		for (let i = 0; i < elements.length; i += 1) elements[i] = foldedLeaf(elements[i], declaresHook);
	} else if (init.kind == NodeKind.ObjectLiteral && !init.flags.has(NodeFlag.Closure)) {
		const properties = (init.data as ObjectLiteralData).properties;
		for (let i = 0; i < properties.length; i += 1) properties[i] = foldedLeaf(properties[i], declaresHook);
	}
}

function foldedLeaf(leaf: Node, declaresHook: (owner: Type) => boolean): Node {
	if (leaf == null || leaf.kind != NodeKind.Identifier) return leaf;
	const t = leaf.nodeType;
	if (t != null && t.kind == TypeKind.String) {
		const text = constStringLiteral(leaf, 0);
		if (text == null) return leaf;
		const copy = createNode(NodeKind.StringLiteral, { value: (text.data as StringLiteralData).value }, syntheticToken(leaf.location));
		copy.nodeType = t;
		return copy;
	}
	if (!readonlyDataTypeShape(t, 0) || holdsHookedValue(t, declaresHook, 0)) return leaf;
	const folded = constantTreeOf(leaf, 0);
	if (folded == null) return leaf;
	if (isScalarLiteral(folded)) {
		const typed = retypedLiteral(folded, t, leaf.location);
		return typed != null ? typed : leaf;
	}
	folded.nodeType = t;
	return folded;
}

function constStringLiteral(expr: Node, depth: int32): Node {
	const none = null as unknown as Node;
	if (expr == null || depth > CONSTANT_CHAIN_LIMIT) return none;
	if (expr.kind == NodeKind.StringLiteral) return expr;
	if (expr.kind != NodeKind.Identifier) return none;
	const init = constBindingInitializer(expr.resolvedSym);
	return init != null ? constStringLiteral(init, depth + 1) : none;
}

function integerBitWidth(t: Type): int32 {
	return match (t.kind) {
		TypeKind.Int8 => 8,
		TypeKind.Uint8 => 8,
		TypeKind.Int16 => 16,
		TypeKind.Uint16 => 16,
		TypeKind.Int32 => 32,
		TypeKind.Uint32 => 32,
		_ => 64,
	};
}

function isUnsignedIntegerType(t: Type): boolean {
	return t.kind == TypeKind.Uint8 || t.kind == TypeKind.Uint16 || t.kind == TypeKind.Uint32 || t.kind == TypeKind.Uint64;
}

function wrapToWidth(bits: uint64, t: Type): int64 {
	const width = integerBitWidth(t);
	if (width == 64) return int64Bits(bits);
	const modulus: int64 = (1 as int64) << (width as int64);
	const low: int64 = int64Bits(bits) & (modulus - 1);
	if (isUnsignedIntegerType(t)) return low;
	return low >= modulus / 2 ? low - modulus : low;
}

function literalFitsWidth(d: NumberLiteralData, t: Type): boolean {
	if (t.kind == TypeKind.Uint64) return true;
	if (d.outOfRangeText != "") return false;
	if (d.intVal < 0 && d.value > 0) return false;
	if (t.kind == TypeKind.Int64) return true;
	return wrapToWidth(d.intVal as uint64, t) == d.intVal;
}

function makeTypedInteger(value: int64, t: Type, loc: SourceLocation): Node {
	const magnitude: number = isUnsignedIntegerType(t) ? (value as uint64) as number : value as number;
	const n = createNode(NodeKind.NumberLiteral, { value: magnitude, isFloat: false, intVal: value, outOfRangeText: "", isBitPattern: false }, syntheticToken(loc));
	n.nodeType = t;
	return n;
}

function signedMagnitude(value: int64): uint64 {
	return value < 0 ? 0 - (value as uint64) : value as uint64;
}

function signedMagnitudeLimit(negative: boolean, t: Type): uint64 {
	const signBit = (1 as uint64) << ((integerBitWidth(t) - 1) as uint64);
	return negative ? signBit : signBit - 1;
}

function signedMinValue(t: Type): int64 {
	const signBit = (1 as uint64) << ((integerBitWidth(t) - 1) as uint64);
	return wrapToWidth(signBit, t);
}

function signedResultIsExact(op: string, left: int64, right: int64, t: Type): boolean {
	if (op == "*") {
		const leftMagnitude = signedMagnitude(left);
		const rightMagnitude = signedMagnitude(right);
		const negative = (left < 0) != (right < 0);
		const limit = signedMagnitudeLimit(negative, t);
		return rightMagnitude == 0 || leftMagnitude <= limit / rightMagnitude;
	}
	const bits: uint64 = op == "+" ? (left as uint64) + (right as uint64) : (left as uint64) - (right as uint64);
	const result = int64Bits(bits);
	if (op == "+") {
		if (left >= 0 && right >= 0 && result < 0) return false;
		if (left < 0 && right < 0 && result >= 0) return false;
	} else {
		if (left >= 0 && right < 0 && result < 0) return false;
		if (left < 0 && right >= 0 && result >= 0) return false;
	}
	return wrapToWidth(bits, t) == result;
}

function foldIntegerArithmetic(op: string, leftValue: int64, rightValue: int64, t: Type, loc: SourceLocation, fallback: Node): Node {
	const width = integerBitWidth(t);
	const unsigned = isUnsignedIntegerType(t);
	const left = wrapToWidth(leftValue as uint64, t);
	const right = wrapToWidth(rightValue as uint64, t);
	const leftBits = left as uint64;
	const rightBits = right as uint64;
	if (op == "+" || op == "-" || op == "*") {
		if (!unsigned && !signedResultIsExact(op, left, right, t)) return fallback;
		const bits: uint64 = match (op) {
			"+" => leftBits + rightBits,
			"-" => leftBits - rightBits,
			_ => leftBits * rightBits,
		};
		return makeTypedInteger(wrapToWidth(bits, t), t, loc);
	}
	if (op == "/" || op == "%") {
		if (right == 0) return fallback;
		if (unsigned) {
			const bits: uint64 = op == "/" ? leftBits / rightBits : leftBits % rightBits;
			return makeTypedInteger(wrapToWidth(bits, t), t, loc);
		}
		if (left == signedMinValue(t) && right == -1) return fallback;
		const quotient: int64 = op == "/" ? left / right : left % right;
		return makeTypedInteger(quotient, t, loc);
	}
	if (op == "&" || op == "|" || op == "^") {
		const bits: uint64 = match (op) {
			"&" => leftBits & rightBits,
			"|" => leftBits | rightBits,
			_ => leftBits ^ rightBits,
		};
		return makeTypedInteger(wrapToWidth(bits, t), t, loc);
	}
	if (op == "<<" || op == ">>") {
		if (right < 0 || right >= (width as int64)) return fallback;
		if (op == "<<") return makeTypedInteger(wrapToWidth(leftBits << rightBits, t), t, loc);
		if (unsigned) return makeTypedInteger(wrapToWidth(leftBits >> rightBits, t), t, loc);
		return makeTypedInteger(left >> right, t, loc);
	}
	return fallback;
}

function foldIntegerComparison(op: string, leftValue: int64, rightValue: int64, t: Type, loc: SourceLocation, fallback: Node): Node {
	const left = wrapToWidth(leftValue as uint64, t);
	const right = wrapToWidth(rightValue as uint64, t);
	if (op == "===" || op == "==") return makeBool(left == right, loc);
	if (op == "!==" || op == "!=") return makeBool(left != right, loc);
	const unsigned = isUnsignedIntegerType(t);
	const leftBits = left as uint64;
	const rightBits = right as uint64;
	return match (op) {
		"<" => makeBool(unsigned ? leftBits < rightBits : left < right, loc),
		"<=" => makeBool(unsigned ? leftBits <= rightBits : left <= right, loc),
		">" => makeBool(unsigned ? leftBits > rightBits : left > right, loc),
		">=" => makeBool(unsigned ? leftBits >= rightBits : left >= right, loc),
		_ => fallback,
	};
}

function isComparisonOperator(op: string): boolean {
	return op == "<" || op == "<=" || op == ">" || op == ">=" || op == "===" || op == "!==" || op == "==" || op == "!=";
}

export function foldBinaryLiterals(op: string, left: Node, right: Node, node: Node): Node {
	const loc = node.location;
	if (left.kind != right.kind || node.flags.has(NodeFlag.UserOp)) return node;

	const result = match (left.kind) {
		NodeKind.NumberLiteral => {
			const ld = left.data as NumberLiteralData;
			const rd = right.data as NumberLiteralData;
			const ints = !ld.isFloat && !rd.isFloat;
			if (ints && isComparisonOperator(op) && left.nodeType != null && isIntegerType(left.nodeType)
					&& literalFitsWidth(ld, left.nodeType) && literalFitsWidth(rd, left.nodeType)) {
				foldIntegerComparison(op, ld.intVal, rd.intVal, left.nodeType, loc, node)
			} else if (ints && !isComparisonOperator(op) && node.nodeType != null && isIntegerType(node.nodeType)
					&& literalFitsWidth(ld, node.nodeType) && literalFitsWidth(rd, node.nodeType)) {
				foldIntegerArithmetic(op, ld.intVal, rd.intVal, node.nodeType, loc, node)
			} else if (!fitsDouble(ld) || !fitsDouble(rd) || involvesFloat32(left, right, node)) {
				node
			} else {
				foldNumberBinary(op, ld.value, rd.value, loc, node)
			}
		},
		NodeKind.StringLiteral => {
			const ls = (left.data as StringLiteralData).value;
			const rs = (right.data as StringLiteralData).value;
			foldStringBinary(op, ls, rs, loc, node)
		},
		NodeKind.BooleanLiteral => {
			const lb = (left.data as BooleanLiteralData).boolValue;
			const rb = (right.data as BooleanLiteralData).boolValue;
			foldBoolBinary(op, lb, rb, loc, node)
		},
		_ => node,
	};
	if (result != node && node.nodeType != null) {
		result.nodeType = node.nodeType;
	}
	return result;
}

// True when the literal's exact value survives a round trip through a double.
function fitsDouble(d: NumberLiteralData): boolean {
	if (d.isFloat) return true;
	return ((d.intVal as number) as int64) == d.intVal;
}

function isFloat32Type(t: Type | null): boolean {
	return t != null && t.kind == TypeKind.Float32;
}

function involvesFloat32(left: Node, right: Node, node: Node): boolean {
	return isFloat32Type(left.nodeType) || isFloat32Type(right.nodeType) || isFloat32Type(node.nodeType);
}

function foldNumberBinary(op: string, lv: number, rv: number, loc: SourceLocation, fallback: Node): Node {
	// Guard: division by zero — leave as runtime
	if (rv == 0 && (op == "/" || op == "%")) return fallback;

	return match (op) {
		"+" => makeNumber(lv + rv, loc),
		"-" => makeNumber(lv - rv, loc),
		"*" => makeNumber(lv * rv, loc),
		"/" => makeNumber(lv / rv, loc),
		"%" => makeNumber(lv % rv, loc),
		"<" => makeBool(lv < rv, loc),
		"<=" => makeBool(lv <= rv, loc),
		">" => makeBool(lv > rv, loc),
		">=" => makeBool(lv >= rv, loc),
		"===" => makeBool(lv == rv, loc),
		"!==" => makeBool(lv != rv, loc),
		_ => fallback,
	};
}

function foldStringBinary(op: string, lv: string, rv: string, loc: SourceLocation, fallback: Node): Node {
	return match (op) {
		"+" => makeString(lv + rv, loc),
		"===" => makeBool(lv == rv, loc),
		"!==" => makeBool(lv != rv, loc),
		_ => fallback,
	};
}

function foldBoolBinary(op: string, lb: boolean, rb: boolean, loc: SourceLocation, fallback: Node): Node {
	return match (op) {
		"===" => makeBool(lb == rb, loc),
		"!==" => makeBool(lb != rb, loc),
		"&&" => makeBool(lb && rb, loc),
		"||" => makeBool(lb || rb, loc),
		_ => fallback,
	};
}

export function foldUnaryLiteral(op: string, operand: Node, node: Node): Node {
	const loc = node.location;
	if (node.flags.has(NodeFlag.UserOp)) return node;

	match (operand.kind) {
		NodeKind.BooleanLiteral => {
			if (op == "!") {
				const bv = (operand.data as BooleanLiteralData).boolValue;
				return makeBool(!bv, loc);
			}
		},
		NodeKind.NumberLiteral => {
			const od = operand.data as NumberLiteralData;
			const nv = od.value;
			if (!od.isFloat && node.nodeType != null && isIntegerType(node.nodeType) && literalFitsWidth(od, node.nodeType) && (op == "-" || op == "+" || op == "~")) {
				if (op == "-" && !isUnsignedIntegerType(node.nodeType) && od.intVal == signedMinValue(node.nodeType)) return node;
				const bits: uint64 = match (op) {
					"-" => 0 - (od.intVal as uint64),
					"~" => ~(od.intVal as uint64),
					_ => od.intVal as uint64,
				};
				return makeTypedInteger(wrapToWidth(bits, node.nodeType), node.nodeType, loc);
			}
			const floating = od.isFloat || (node.nodeType != null && (isFloatType(node.nodeType) || node.nodeType.kind == TypeKind.Number));
			const result = match (op) {
				"-" => od.isFloat ? makeFloatNumber(-nv, loc) : floating ? makeNumber(-nv, loc) : makeIntNumber(int64Bits(0 - (od.intVal as uint64)), loc),
				"+" => od.isFloat ? makeFloatNumber(nv, loc) : floating ? makeNumber(nv, loc) : makeIntNumber(od.intVal, loc),
				_ => node,
			};
			if (result != node && node.nodeType != null) {
				result.nodeType = node.nodeType;
			}
			return result;
		},
		_ => {},
	};

	return node;
}


const READONLY_DATA_DEPTH_LIMIT: int32 = 32;

// A `const` of sized-array or struct type whose leaves are all
// scalar literals is read-only data: nothing can write it (a `const` binding is
// deep — element and field writes are checker errors), so the SBF link may keep
// it in .rodata instead of writable static storage.
export function readonlyDataInitializer(init: Readonly<Node> | null, depth: int32, strings: boolean = false, cdata: boolean = false): boolean {
	if (init == null || depth > READONLY_DATA_DEPTH_LIMIT) return false;
	match (init.kind) {
		NodeKind.NumberLiteral | NodeKind.BooleanLiteral => { return true; },
		NodeKind.UnaryExpr => { return isSignedLiteral(init, depth); },
		NodeKind.StringLiteral => { return strings; },
		NodeKind.CallExpr => { return cdata && cstringLiteralOf(init) != null; },
		NodeKind.NullLiteral => { return cdata; },
		NodeKind.Identifier => {
			if (!cdata || init.resolvedSym == null) return false;
			return init.resolvedSym.symbolKind == SymbolKind.Function || isCConstant(init.resolvedSym);
		},
		NodeKind.BinaryExpr => {
			if (!cdata || init.flags.has(NodeFlag.UserOp)) return false;
			const bd = init.data as BinaryExprData;
			return bd.operator == "|" && readonlyDataInitializer(bd.left, depth + 1, false, cdata) && readonlyDataInitializer(bd.right, depth + 1, false, cdata);
		},
		NodeKind.HiddenStdConv => {
			const conv = init.data as HiddenStdConvData;
			if (cdata && conv.convType != null && conv.convType.kind == TypeKind.CString && conv.convExpr.kind == NodeKind.StringLiteral) return true;
			return readonlyDataInitializer(conv.convExpr, depth + 1, false, cdata);
		},
		NodeKind.ArrayLiteral => {
			const ad = init.data as ArrayLiteralData;
			for (const e of ad.elements) {
				if (!readonlyDataInitializer(e, depth + 1, strings, cdata)) return false;
			}
			return true;
		},
		NodeKind.ObjectLiteral => {
			const od = init.data as ObjectLiteralData;
			if (od.properties.length == 0) return false;
			for (const p of od.properties) {
				if (!readonlyDataInitializer(p, depth + 1, false, cdata)) return false;
			}
			return true;
		},
		_ => { return false; },
	};
}

function isSignedLiteral(node: Readonly<Node> | null, depth: int32): boolean {
	if (node == null || depth > READONLY_DATA_DEPTH_LIMIT) return false;
	if (node.kind == NodeKind.NumberLiteral) return true;
	if (node.kind != NodeKind.UnaryExpr || node.flags.has(NodeFlag.UserOp)) return false;
	const d = node.data as UnaryExprData;
	return (d.unaryOp == "-" || d.unaryOp == "+" || d.unaryOp == "~") && isSignedLiteral(d.operand, depth + 1);
}

// The string literal a cstring initializer is once the transform has lowered the string-to-cstring conversion
// (`msStringToCString("text")`), or null for any other call. Before the lowering the same initializer is a
// HiddenStdConv of the literal, and readonlyDataInitializer accepts both: a symbol's declaration node is the
// unlowered one when a build keeps the checked program apart from the lowered copy (--hcr).
export function cstringLiteralOf(init: Readonly<Node>): Readonly<Node> | null {
	const cd = init.data as CallExprData;
	const callee = cd.callee.resolvedSym;
	if (callee == null || callee.name != "msStringToCString" || cd.arguments.length != 1) return null;
	return cd.arguments[0].kind == NodeKind.StringLiteral ? cd.arguments[0] : null;
}

// An `extern const` with no definition: a header's macro or enum constant, which a C initializer names.
export function isCConstant(sym: Readonly<Symbol>): boolean {
	return sym.symbolKind == SymbolKind.Variable && hasFlag(sym, SymbolFlag.ImportC) && !hasFlag(sym, SymbolFlag.Mutable);
}

function isNullablePlainFunctionPointer(t: Readonly<Type>): boolean {
	if (t.kind != TypeKind.Union) return false;
	let fns = 0;
	for (const m of t.typeChildren) {
		if (m.kind == TypeKind.Null) continue;
		if (!isPlainFunctionPointer(m)) return false;
		fns += 1;
	}
	return fns == 1;
}

export function readonlyDataTypeShape(t: Readonly<Type | null>, depth: int32, strings: boolean = false, cdata: boolean = false): boolean {
	if (t == null || depth > READONLY_DATA_DEPTH_LIMIT) return false;
	if (cdata && (t.kind == TypeKind.CString || isPlainFunctionPointer(t) || isNullablePlainFunctionPointer(t))) return true;
	if (isIntegerType(t) || isFloatType(t) || t.kind == TypeKind.Number || t.kind == TypeKind.Boolean) return true;
	if (strings && isStringLike(t)) return true;
	if (t.kind == TypeKind.SizedArray) return readonlyDataTypeShape(t.typeReturn, depth + 1, strings, cdata);
	if (t.kind == TypeKind.Struct) {
		for (const f of t.typeChildren) {
			if (!readonlyDataTypeShape(f, depth + 1, false, cdata)) return false;
		}
		return true;
	}
	return false;
}

export function readonlyDataConstBinding(binding: Readonly<Node>): boolean {
	return readonlyDataTypeShape(binding.nodeType, 0)
		&& readonlyDataInitializer((binding.data as VariableDeclData).initializer, 0);
}

export function staticDataConstBinding(binding: Readonly<Node>, cdata: boolean = false): boolean {
	const d = binding.data as VariableDeclData;
	return d.declKind == DeclKind.Const
		&& readonlyDataTypeShape(binding.nodeType, 0, true, cdata)
		&& readonlyDataInitializer(d.initializer, 0, true, cdata);
}
