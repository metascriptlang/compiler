// Type Annotation Parser - Consumes type annotations and builds positioned TypeExpr AST
//
// Dual mode:
// - skipTypeAnnotation: fast skip (existing behavior, no allocation)
// - parseTypeExpr: builds positioned AST (standard parity: Identifier, GenericType, FunctionType)
//
// The TypeExpr tree uses Identifier nodes for leaf type names (like standard Identifier),
// plus TypeGeneric, TypeArray, TypeUnion, TypeFunction, TypeObject for structural types.
// Every node carries .location from the token it was parsed from, enabling LSP symbol recording.

import { Token, TokenKind, isIdentLikeKind } from "../lexer/token";
import { Node, NodeKind, SourceLocation, createNode, createNodeAt, makeLoc, IdentifierData, TypeGenericData, TypeObjectData, TypeFunctionData, TypeArrayData } from "../ast/node";
import { ParserState, createState, current, advance, peek, tokenAt, skipComments, isAtEnd, skipBalanced, collectTokenText, addError, finishNode, finishToken, markState, restoreTokenCursor } from "./cursor";
import { skipGenericParams, splitAngleAssign, genericCallParenOffset } from "./generics";
import { lex } from "../lexer/lexer";
import { createDefineTable } from "../compiler/defines";

export function distinctMisplacedMessage(line: int32): string {
	return `'distinct' is only allowed at the start of a type alias right-hand side (type X = distinct Y) at line ${line}`;
}

// ===== Type Annotation Skipping =====

// Erasure-tier — accepted by parser, collapsed by resolver to first operand.
function skipIntersectionType(state: ParserState, leavesQuestion: boolean): void {
	if (leavesQuestion) skipTypeAtomNoOptional(state); else skipTypeAtom(state);
	while (!isAtEnd(state) && current(state).kind == TokenKind.Amp) {
		advance(state);
		if (leavesQuestion) skipTypeAtomNoOptional(state); else skipTypeAtom(state);
	}
}

function skipUnionType(state: ParserState, leavesQuestion: boolean): void {
	if (!isAtEnd(state) && current(state).kind == TokenKind.Pipe) {
		advance(state);
	}
	skipIntersectionType(state, leavesQuestion);
	while (!isAtEnd(state) && current(state).kind == TokenKind.Pipe) {
		advance(state);
		skipIntersectionType(state, leavesQuestion);
	}
}

// A function type returns a predicate as a declaration does: `x is T` or `asserts x is T`.
function skipReturnPredicateHead(state: ParserState): void {
	const asserts = current(state).kind == TokenKind.Asserts ? 1 : 0;
	if (isIdentLikeKind(peek(state, asserts).kind) && peek(state, asserts + 1).kind == TokenKind.Is) {
		for (let i = 0; i < asserts + 2; i += 1) advance(state);
	}
}

function isFunctionTypeParenAhead(state: ParserState): boolean {
	const first = peek(state, 1).kind;
	if (first == TokenKind.RParen || first == TokenKind.DotDotDot) return true;
	let i = 1;
	const isModifierKind = first == TokenKind.Out || first == TokenKind.Ref || first == TokenKind.Readonly || isIdentLikeKind(first);
	if (isModifierKind && isIdentLikeKind(peek(state, 2).kind)) i = 2;
	const head = peek(state, i).kind;
	if (head == TokenKind.LBrace || head == TokenKind.LBracket) {
		let depth = 0;
		while (true) {
			const kind = peek(state, i).kind;
			if (kind == TokenKind.Eof) return false;
			if (kind == TokenKind.LBrace || kind == TokenKind.LBracket) depth += 1;
			if (kind == TokenKind.RBrace || kind == TokenKind.RBracket) depth -= 1;
			i += 1;
			if (depth == 0) break;
		}
	} else if (isIdentLikeKind(head) || head == TokenKind.This) {
		i += 1;
	} else {
		return false;
	}
	const after = peek(state, i).kind;
	if (after == TokenKind.Colon || after == TokenKind.Comma || after == TokenKind.Question || after == TokenKind.Assign) return true;
	return after == TokenKind.RParen && peek(state, i + 1).kind == TokenKind.Arrow;
}

export function skipTypeAnnotation(state: ParserState, leavesQuestion: boolean = false): void {
	skipUnionType(state, leavesQuestion);
	if (!isAtEnd(state) && current(state).kind == TokenKind.Extends) {
		advance(state);
		skipUnionType(state, true);
		if (!isAtEnd(state) && current(state).kind == TokenKind.Question) {
			advance(state);
			skipTypeAnnotation(state);
			if (!isAtEnd(state) && current(state).kind == TokenKind.Colon) {
				advance(state);
				skipTypeAnnotation(state);
			}
		}
	}
}

export struct CapturedType {
	text: string;
	expr: Node;
}

// Scan one type annotation, then parse the same tokens again for the positioned tree; the cursor ends where the scan did.
export function captureType(state: ParserState, leavesQuestion: boolean = false): CapturedType {
	const start = state.position;
	skipTypeAnnotation(state, leavesQuestion);
	const end = state.position;
	const text = collectTokenText(state, start, end);
	const endMark = markState(state);
	state.position = start;
	const expr = parseTypeExpr(state, leavesQuestion);
	restoreTokenCursor(state, endMark);
	finishNode(state, expr);
	return { text, expr };
}

export function captureTypeText(state: ParserState): string {
	const start = state.position;
	skipTypeAnnotation(state);
	return collectTokenText(state, start, state.position);
}

// ===== Positioned Type Expression Parser =====
// Builds a TypeExpr AST tree with position info for every type identifier.
// Standard parity: semTypeNode dispatches on Identifier/GenericType etc.

// Given an already-parsed leading atom, fold any trailing `& T & U` into a
// TypeIntersection node. If no `&` follows, returns `first` unchanged.
// Reused by parseTypeExpr at the top level and within each union member.
function parseIntersectionTail(state: ParserState, first: Node, leavesQuestion: boolean = false): Node {
	if (!isAtEnd(state) && current(state).kind == TokenKind.Amp) {
		const members: Node[] = [];
		members.push(first);
		while (!isAtEnd(state) && current(state).kind == TokenKind.Amp) {
			advance(state);
			members.push(parseTypeAtom(state, leavesQuestion));
		}
		return finishNode(state, createNodeAt(NodeKind.TypeIntersection, { typExprMembers: members }, makeLoc(first.location.line, first.location.column)));
	}
	return first;
}

export function parseTypeExpr(state: ParserState, leavesQuestion: boolean = false): Node {
	// Leading pipe for discriminated union types: | { ... } | { ... }
	if (!isAtEnd(state) && current(state).kind == TokenKind.Pipe) {
		advance(state);
	}
	const first = parseIntersectionTail(state, parseTypeAtom(state, leavesQuestion), leavesQuestion);

	// Union types: T | U | V → TypeUnion. Each union member may itself be an intersection.
	if (!isAtEnd(state) && current(state).kind == TokenKind.Pipe) {
		const members: Node[] = [];
		members.push(first);
		while (!isAtEnd(state) && current(state).kind == TokenKind.Pipe) {
			advance(state);
			members.push(parseIntersectionTail(state, parseTypeAtom(state, leavesQuestion), leavesQuestion));
		}
		return finishNode(state, createNodeAt(NodeKind.TypeUnion, {
			typExprMembers: members,
			discFieldName: "",
			variantKeys: [],
			discKind: "",
		}, makeLoc(first.location.line, first.location.column)));
	}

	return first;
}

function isNegativeNumberAhead(state: ParserState): boolean {
	return current(state).kind == TokenKind.Minus && peek(state, 1).kind == TokenKind.Number;
}

function parseTypeAtom(state: ParserState, leavesQuestion: boolean = false): Node {
	const token = current(state);

	if (token.kind == TokenKind.Distinct || token.kind == TokenKind.Keyof ||
		token.kind == TokenKind.Readonly) {
		advance(state);
		return parseTypeAtom(state, leavesQuestion);
	}

	if (token.kind == TokenKind.Typeof) return parseTypeQuery(state);

	// Function type: (a: T, b: U) => R
	if (token.kind == TokenKind.LParen) {
		return applyArraySuffix(state, parseTypeFunctionOrParen(state, leavesQuestion));
	}

	// Object type: { x: T; y: U } — with array suffix: { ... }[]
	if (token.kind == TokenKind.LBrace) {
		return applyArraySuffix(state, parseTypeObjectLiteral(state));
	}

	if (token.kind == TokenKind.LBracket || isNegativeNumberAhead(state) || !isIdentLikeKind(token.kind)) return applyTypeSuffixes(state, parseTypeLeaf(state), leavesQuestion);

	let result = parseTypeName(state);

	// Generic type args: Type<A, B>
	if (!isAtEnd(state) && current(state).kind == TokenKind.Lt) {
		const args = parseGenericTypeArgs(state);
		if (args.length > 0) {
			result = finishNode(state, createNode(NodeKind.TypeGeneric, { typExprBase: result, typExprArgs: args }, token));
		}
	}

	return applyTypeSuffixes(state, result, leavesQuestion);
}

function parseTypeQuery(state: ParserState): Node {
	advance(state);
	const operandAt = state.position;
	skipTypeQueryOperand(state);
	const operandText = collectTokenText(state, operandAt, state.position);
	return finishNode(state, createNode(NodeKind.Identifier, { name: operandText }, tokenAt(state, skipComments(state, operandAt))));
}

function parseTypeLeaf(state: ParserState): Node {
	const token = current(state);

	// Tuple type: [T, U, ...] — bracket at start of type position (not array suffix).
	// The string form (resolveAnnotation) is the source of truth for the type;
	// we balance-skip and emit a placeholder Identifier so parser state is preserved.
	// (Positioned tuple AST as a dedicated NodeKind is a future enhancement.)
	if (token.kind == TokenKind.LBracket) {
		skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		return applyArraySuffix(state, finishNode(state, createNode(NodeKind.Identifier, { name: "[tuple]" }, token)));
	}

	if (isNegativeNumberAhead(state)) {
		advance(state);
		const digits = current(state);
		advance(state);
		return finishToken(createNode(NodeKind.Identifier, { name: "-" + digits.value }, token), digits);
	}

	advance(state);
	return finishToken(createNode(NodeKind.Identifier, { name: token.value }, token), token);
}

function parseTypeName(state: ParserState): Node {
	const token = current(state);
	advance(state);
	let result = finishToken(createNode(NodeKind.Identifier, { name: token.value }, token), token);

	// Enum literal type: K.A — consume "." Ident chain and produce a MemberExpr-shaped node
	// in type position. The checker's resolveAnnotation handles the string path ("K.A") via
	// splitting on ".", and resolveTypeExpr can walk the MemberExpr for LSP recording.
	while (!isAtEnd(state) && current(state).kind == TokenKind.Dot) {
		advance(state); // consume .
		if (isAtEnd(state) || !isIdentLikeKind(current(state).kind)) break;
		const memberToken = current(state);
		advance(state);
		result = finishToken(createNode(NodeKind.MemberExpr, { object: result, property: memberToken.value, isOptional: false }, token), memberToken);
	}
	return result;
}

function applyTypeSuffixes(state: ParserState, base: Node, leavesQuestion: boolean = false): Node {
	// Array type suffix: T[] or T[N] or T[][]
	const result = applyArraySuffix(state, base);

	// Optional marker: T? — treat as union with null (skip but preserve base)
	if (!leavesQuestion && !isAtEnd(state) && current(state).kind == TokenKind.Question) {
		advance(state);
		finishNode(state, result);
	}

	return result;
}

function applyArraySuffix(state: ParserState, result: Node): Node {
	while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
		const brackToken = current(state);
		const literalSize = peek(state, 1).kind == TokenKind.Number && peek(state, 2).kind == TokenKind.RBracket;
		const size = literalSize ? parseFloat(peek(state, 1).value) as int32 : -1;
		skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		result = finishNode(state, createNode(NodeKind.TypeArray, { typExprElement: result, typExprSize: size }, brackToken));
	}
	return result;
}

// `f<A, B>(…)` is a generic call only when the tokens between the angles parse
// as types and end at the closing angle, as the reference's
// parseTypeArgumentsInExpression decides; otherwise the parser rewinds and
// `b < x && a > (y)` stays two comparisons.
export function isGenericCallAhead(state: ParserState): boolean {
	const parenAt = genericCallParenOffset(state);
	if (parenAt < 0) return false;
	const paren = peek(state, parenAt);
	const saved = state.position;
	const errorCount = state.errors.length;
	const panic = state.panicMode;
	advance(state); // consume <
	while (!isAtEnd(state)) {
		const before = state.position;
		parseTypeExpr(state);
		if (state.position == before) break;
		if (current(state).kind != TokenKind.Comma) break;
		advance(state);
	}
	if (current(state).kind == TokenKind.Gt) advance(state);
	const landed = current(state);
	const ok = landed.line == paren.line && landed.column == paren.column;
	state.position = saved;
	while (state.errors.length > errorCount) state.errors.pop();
	state.panicMode = panic;
	return ok;
}

function parseGenericTypeArgs(state: ParserState): Node[] {
	const args: Node[] = [];
	if (isAtEnd(state) || current(state).kind != TokenKind.Lt) return args;
	advance(state); // consume <
	let depth = 1;
	while (!isAtEnd(state) && depth > 0) {
		const arg = parseTypeExpr(state);
		args.push(arg);
		// Comma separator
		if (!isAtEnd(state) && current(state).kind == TokenKind.Comma && depth == 1) {
			advance(state);
			continue;
		}
		// Closing >
		if (!isAtEnd(state)) splitAngleAssign(state);
		if (!isAtEnd(state) && current(state).kind == TokenKind.Gt) {
			depth -= 1;
			advance(state);
		} else if (!isAtEnd(state) && current(state).kind == TokenKind.GtGt) {
			depth -= 2;
			advance(state);
		} else if (!isAtEnd(state) && current(state).kind == TokenKind.GtGtGt) {
			depth -= 3;
			advance(state);
		} else {
			break;
		}
	}
	return args;
}

export function parseMethodSignatureType(state: ParserState): Node {
	return parseTypeFunctionOrParen(state, false, true);
}

function parseTypeFunctionOrParen(state: ParserState, leavesQuestion: boolean = false, methodSignature: boolean = false): Node {
	const parenToken = current(state);
	const startsFunctionType = isFunctionTypeParenAhead(state);
	advance(state); // consume (

	// Collect params: name: Type pairs
	const paramNames: string[] = [];
	const paramTypes: Node[] = [];
	let seenOptional = false;

	while (!isAtEnd(state) && current(state).kind != TokenKind.RParen) {
		// Param name (optional — could be just types)
		if (isIdentLikeKind(current(state).kind)) {
			const nameToken = current(state);
			const nextKind = peek(state, 1).kind;
			// `name?: Type` is an optional parameter; the type text keeps its `?`
			const optionalMark = nextKind == TokenKind.Question && peek(state, 2).kind == TokenKind.Colon;
			// If followed by ':', it's "name: Type"
			if (nextKind == TokenKind.Colon || optionalMark) {
				paramNames.push(nameToken.value);
				advance(state); // consume name
				if (optionalMark) {
					advance(state); // consume ?
					seenOptional = true;
				} else if (seenOptional) {
					reportRequiredAfterOptional(state, nameToken);
				}
				advance(state); // consume :
				paramTypes.push(parseTypeExpr(state));
			} else {
				// Just a type (no name)
				paramNames.push("");
				paramTypes.push(parseTypeExpr(state));
			}
		} else {
			paramNames.push("");
			paramTypes.push(parseTypeExpr(state));
		}
		if (!isAtEnd(state) && current(state).kind == TokenKind.Comma) {
			advance(state);
		}
	}
	if (!isAtEnd(state) && current(state).kind == TokenKind.RParen) {
		advance(state);
	}
	if (methodSignature) {
		if (isAtEnd(state) || current(state).kind != TokenKind.Colon) {
			addError(state, `A method signature needs a return type: write '): void' for none (line ${parenToken.line})`);
		} else {
			advance(state);
		}
		return createNode(NodeKind.TypeFunction, {
			typExprParams: paramTypes,
			typExprReturn: parseTypeExpr(state),
			typExprParamNames: paramNames,
		}, parenToken);
	}
	return finishFunctionOrParenType(state, parenToken, paramNames, paramTypes, startsFunctionType, leavesQuestion);
}

function reportRequiredAfterOptional(state: ParserState, nameToken: Token): void {
	addError(state, `A required parameter cannot follow an optional parameter ('${nameToken.value}' at line ${nameToken.line})`);
}

function finishFunctionOrParenType(state: ParserState, parenToken: Token, paramNames: string[], paramTypes: Node[], startsFunctionType: boolean, leavesQuestion: boolean = false): Node {
	// Arrow => return type
	if (startsFunctionType && !isAtEnd(state) && current(state).kind == TokenKind.Arrow) {
		advance(state);
		skipReturnPredicateHead(state);
		const returnType = parseTypeAtom(state, leavesQuestion);
		return finishNode(state, createNode(NodeKind.TypeFunction, {
			typExprParams: paramTypes,
			typExprReturn: returnType,
			typExprParamNames: paramNames,
		}, parenToken));
	}

	// Parenthesized type: (T) → unwrap to inner type
	if (paramTypes.length == 1 && paramNames[0] == "") {
		return paramTypes[0];
	}

	// Fallback: treat as function type with void return
	const voidNode = createNode(NodeKind.Identifier, { name: "void" }, parenToken);
	return finishNode(state, createNode(NodeKind.TypeFunction, {
		typExprParams: paramTypes,
		typExprReturn: voidNode,
		typExprParamNames: paramNames,
	}, parenToken));
}

function parseTypeObjectLiteral(state: ParserState): Node {
	const braceToken = current(state);
	advance(state); // consume {

	const fieldNames: string[] = [];
	const fieldLocations: SourceLocation[] = [];
	const optionalFields: string[] = [];
	const fieldTypes: Node[] = [];
	let indexKey: Node = null as unknown as Node;
	let indexValue: Node = null as unknown as Node;

	let hasIndexSig = false;

	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		// Index signature: [name: K]: V
		// This is syntactic sugar for HashMap<K, V> — the checker normalizes both to the
		// same internal Type. See docs/PACKAGE.md (open design) and the impl plan.
		if (current(state).kind == TokenKind.LBracket) {
			if (hasIndexSig) {
				// Second index signature in the same object type — skip silently.
				// Only the first is kept. This is invalid TypeScript but we don't
				// crash; we just ignore the duplicate.
				advance(state);
				continue;
			}
			if (fieldNames.length > 0) {
				// Mixed named fields + index signature is not supported in v1.
				// Skip the index signature and keep the named fields.
				advance(state);
				continue;
			}
			advance(state); // consume [
			// Consume the binding name (we only care about the key TYPE, not the name)
			if (!isAtEnd(state) && isIdentLikeKind(current(state).kind)) {
				advance(state); // consume key binding name
			}
			if (!isAtEnd(state) && current(state).kind == TokenKind.Colon) {
				advance(state); // consume :
			}
			const keyType = parseTypeExpr(state);
			if (!isAtEnd(state) && current(state).kind == TokenKind.RBracket) {
				advance(state); // consume ]
			}
			if (!isAtEnd(state) && current(state).kind == TokenKind.Colon) {
				advance(state); // consume :
			}
			const valueType = parseTypeExpr(state);
			indexKey = keyType;
			indexValue = valueType;
			hasIndexSig = true;
			// Consume optional separator
			if (!isAtEnd(state) && (current(state).kind == TokenKind.Semicolon || current(state).kind == TokenKind.Comma)) {
				advance(state);
			}
			continue;
		}

		if ((isIdentLikeKind(current(state).kind) || current(state).kind == TokenKind.String) && !hasIndexSig) {
			const fieldName = current(state).value;
			fieldNames.push(fieldName);
			fieldLocations.push(makeLoc(current(state).line, current(state).column));
			advance(state); // consume field name
			if (!isAtEnd(state) && current(state).kind == TokenKind.Question) {
				optionalFields.push(fieldName);
				advance(state);
			}
			if (!isAtEnd(state) && current(state).kind == TokenKind.Colon) {
				advance(state);
				fieldTypes.push(parseTypeExpr(state));
			} else {
				fieldTypes.push(createNode(NodeKind.Identifier, { name: "unknown" }, braceToken));
			}
		} else {
			advance(state);
		}
		if (!isAtEnd(state) && (current(state).kind == TokenKind.Semicolon || current(state).kind == TokenKind.Comma)) {
			advance(state);
		}
	}
	if (!isAtEnd(state) && current(state).kind == TokenKind.RBrace) {
		advance(state);
	}

	// Anonymous object types in source can't carry decorators on fields —
	// parser only accepts `name: Type;` syntax. Per-field decorators are
	// only sourced from `class` declarations (see bridge.ms collectFieldDecorators).
	const emptyDecorators: Node[][] = [];
	for (let i = 0; i < fieldNames.length; i = i + 1) emptyDecorators.push([]);
	const objectNode = createNode(NodeKind.TypeObject, {
		typExprFieldNames: fieldNames,
		typExprFieldTypes: fieldTypes,
		typExprIndexKey: indexKey,
		typExprIndexValue: indexValue,
		typExprFieldDecorators: emptyDecorators,
		typExprTypeName: "",
		typExprOptionalFields: optionalFields,
	}, braceToken);
	objectNode.paramLocations = fieldLocations;
	return finishNode(state, objectNode);
}

// Tier 3: skip a type atom WITHOUT consuming the trailing '?' (needed for conditional types
// where '?' is the ternary operator, not the optional marker).
function skipTypeAtomNoOptional(state: ParserState): void {
	const token = current(state);
	if (token.kind == TokenKind.Distinct) {
		addError(state, distinctMisplacedMessage(token.line));
		advance(state);
		skipTypeAtomNoOptional(state);
		return;
	}
	if (token.kind == TokenKind.Keyof || token.kind == TokenKind.Readonly) {
		advance(state);
		skipTypeAtomNoOptional(state);
		return;
	}
	// Tier 3: infer X — consume keyword + identifier name
	if (token.kind == TokenKind.Infer) {
		advance(state); // consume 'infer'
		if (!isAtEnd(state) && isIdentLikeKind(current(state).kind)) {
			advance(state); // consume the inferred type name
		}
		return;
	}
	if (token.kind == TokenKind.Typeof) {
		advance(state);
		skipTypeQueryOperand(state);
		return;
	}
	if (token.kind == TokenKind.LParen) {
		const startsFunctionType = isFunctionTypeParenAhead(state);
		skipBalanced(state, TokenKind.LParen, TokenKind.RParen);
		if (startsFunctionType && !isAtEnd(state) && current(state).kind == TokenKind.Arrow) {
			advance(state);
			skipReturnPredicateHead(state);
			skipTypeAtomNoOptional(state);
		}
		// Array type suffix: ((T) => U)[] or (T)[]
		while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
			skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		}
		return;
	}
	if (token.kind == TokenKind.LBrace) {
		skipBalanced(state, TokenKind.LBrace, TokenKind.RBrace);
		while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
			skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		}
		return;
	}
	// Tuple type: [T, U, ...] — bracket at start of type position (not array suffix)
	if (token.kind == TokenKind.LBracket) {
		skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
			skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		}
		return;
	}
	if (isNegativeNumberAhead(state)) advance(state);
	advance(state);
	while (!isAtEnd(state) && current(state).kind == TokenKind.Dot) {
		advance(state);
		if (isAtEnd(state) || !isIdentLikeKind(current(state).kind)) break;
		advance(state);
	}
	skipGenericParams(state);
	while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
		skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
	}
	// No '?' consumption — that's the whole point
}

function skipTypeQueryOperand(state: ParserState): void {
	if (isAtEnd(state) || !isIdentLikeKind(current(state).kind)) return;
	advance(state);
	while (!isAtEnd(state) && current(state).kind == TokenKind.Dot) {
		advance(state);
		if (isAtEnd(state) || !isIdentLikeKind(current(state).kind)) return;
		advance(state);
	}
}

function skipTypeAtom(state: ParserState): void {
	const token = current(state);

	if (token.kind == TokenKind.Distinct) {
		addError(state, distinctMisplacedMessage(token.line));
		advance(state);
		skipTypeAtom(state);
		return;
	}
	if (token.kind == TokenKind.Keyof || token.kind == TokenKind.Readonly) {
		advance(state);
		skipTypeAtom(state);
		return;
	}

	if (token.kind == TokenKind.Typeof) {
		advance(state);
		skipTypeQueryOperand(state);
		return;
	}

	// Tier 3: infer X — consume keyword + identifier name
	if (token.kind == TokenKind.Infer) {
		advance(state);
		if (!isAtEnd(state) && isIdentLikeKind(current(state).kind)) {
			advance(state);
		}
		return;
	}

	// Parenthesized type or function type: (a: T) => R
	if (token.kind == TokenKind.LParen) {
		const startsFunctionType = isFunctionTypeParenAhead(state);
		skipBalanced(state, TokenKind.LParen, TokenKind.RParen);
		// Arrow function type: (...) => R
		if (startsFunctionType && !isAtEnd(state) && current(state).kind == TokenKind.Arrow) {
			advance(state);
			skipReturnPredicateHead(state);
			skipTypeAtom(state);
		}
		// Array type suffix on parenthesized/function type: ((n) => T)[] or (T)[]
		while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
			skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		}
		return;
	}

	// Object type: { x: T; y: U } — with array suffix: { ... }[]
	if (token.kind == TokenKind.LBrace) {
		skipBalanced(state, TokenKind.LBrace, TokenKind.RBrace);
		while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
			skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		}
		return;
	}

	// Tuple type: [T, U, ...] — bracket at start of type position (not array suffix)
	if (token.kind == TokenKind.LBracket) {
		skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
			skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
		}
		// Optional marker: [T, U]?
		if (!isAtEnd(state) && current(state).kind == TokenKind.Question) {
			advance(state);
		}
		return;
	}

	if (isNegativeNumberAhead(state)) advance(state);
	// Named type (identifier or keyword type)
	advance(state);
	// Qualified/enum-literal type: K.A — consume .Ident chain greedily
	while (!isAtEnd(state) && current(state).kind == TokenKind.Dot) {
		advance(state); // consume .
		if (isAtEnd(state) || !isIdentLikeKind(current(state).kind)) break;
		advance(state); // consume member name
	}
	// Generic type arguments: Type<A, B> — handles >> and >>> for nested generics
	skipGenericParams(state);

	// Array type suffix: T[] or T[N] or T[][]
	while (!isAtEnd(state) && current(state).kind == TokenKind.LBracket) {
		skipBalanced(state, TokenKind.LBracket, TokenKind.RBracket);
	}

	// Optional marker: T?
	if (!isAtEnd(state) && current(state).kind == TokenKind.Question) {
		advance(state);
	}
}

// ===== Tests =====
// Strategy: lex "TYPE = x", skip the type, verify we land on "="

function skipsTo(input: string, expectedKind: TokenKind): boolean {
	const lr = lex(input);
	if (!lr.ok) return false;
	const state = createState(lr.value, createDefineTable());
	skipTypeAnnotation(state);
	return current(state).kind == expectedKind;
}

function skipsType(typeStr: string): boolean {
	return skipsTo(typeStr + " = x", TokenKind.Assign);
}

test "identifier type" { assert skipsType("number"); }

test "custom type" { assert skipsType("Foo"); }

test "string keyword" { assert skipsType("string"); }

test "boolean keyword" { assert skipsType("boolean"); }

test "void keyword" { assert skipsType("void"); }

test "single generic" { assert skipsType("Array<number>"); }

test "two generics" { assert skipsType("HashMap<string, number>"); }

test "nested generics" { assert skipsType("Result<Array<number>, string>"); }

test "nested generics no space" { assert skipsType("Result<Array<number>>"); }

test "triple nested generics" { assert skipsType("HashMap<string, Result<Array<number>>>"); }

test "a closer joined to = leaves the =" {
	assert skipsTo("Array<number>= x", TokenKind.Assign);
	assert skipsTo("Result<Array<number>>= x", TokenKind.Assign);
	assert skipsTo("A<B<Array<number>>>= x", TokenKind.Assign);
}

function unclosedTypeArgsStopAt(input: string, stopKind: TokenKind): boolean {
	const lr = lex(input);
	if (!lr.ok) return false;
	const state = createState(lr.value, createDefineTable());
	skipTypeAnnotation(state);
	return current(state).kind == stopKind && state.errors.length == 1 && state.errors[0].includes("Expected '>' to close the type arguments");
}

test "unclosed type arguments end at the statement or the enclosing bracket with an error" {
	assert unclosedTypeArgsStopAt("int32 < b; console.log(r);", TokenKind.Semicolon);
	assert unclosedTypeArgsStopAt("T < b) { f(); }", TokenKind.RParen);
	assert unclosedTypeArgsStopAt("Box<Box<int32> < b];", TokenKind.RBracket);
	assert unclosedTypeArgsStopAt("Map<string, (x: int32) => void", TokenKind.Eof);
	assert skipsType("Map<string, { a: int32; b: (x: int32) => void }>");
}

test "array in generic arg" { assert skipsType("Result<Node[], string>"); }

test "array in both generic args" { assert skipsType("HashMap<string[], number[]>"); }

test "single array" { assert skipsType("number[]"); }

test "readonly type operator retains array suffixes" {
	assert skipsType("readonly string[]");
	assert skipsType("readonly string[][]");
}

test "conditional extends consumes readonly without consuming its question mark" {
	assert skipsType("V extends readonly string[] ? 1 : 2");
}

test "fixed array" { assert skipsType("number[4]"); }

test "fixed array multi-dimensional" { assert skipsType("number[4][2]"); }

test "double array" { assert skipsType("number[][]"); }

test "tuple atoms retain their array suffixes" {
	assert skipsType("[string, number][]");
	assert skipsType("[string, number][][]");
	assert skipsType("[string, number][]?");
}

test "conditional extends retains tuple array suffixes" {
	assert skipsType("V extends [string, number][] ? 1 : 2");
	assert skipsType("V extends [string, number][][] ? 1 : 2");
}

test "conditional extends retains object array suffixes" {
	assert skipsType("V extends { value: number }[] ? 1 : 2");
	assert skipsType("V extends { value: number }[][] ? 1 : 2");
}

test "generic array" { assert skipsType("Array<string>[]"); }

test "two types" { assert skipsType("string | number"); }

test "three types" { assert skipsType("string | number | boolean"); }

test "union with array" { assert skipsType("string[] | number"); }

test "intersection two types" { assert skipsType("A & B"); }

test "intersection three types" { assert skipsType("A & B & C"); }

test "intersection with generics" { assert skipsType("Result<A, B> & Error"); }

test "intersection branded primitive" { assert skipsType("string & { __brand: \"X\" }"); }

test "intersection mixed with union" { assert skipsType("A | B & C"); }

test "simple optional" { assert skipsType("string?"); }

test "generic optional" { assert skipsType("Array<number>?"); }

test "array optional" { assert skipsType("string[]?"); }

test "no params" { assert skipsType("() => void"); }

test "one param" { assert skipsType("(a: string) => number"); }

test "two params" { assert skipsType("(a: string, b: number) => boolean"); }

test "single field" { assert skipsType("{ x: number }"); }

test "two fields" { assert skipsType("{ x: number; y: string }"); }

test "nested object" { assert skipsType("{ a: { b: number } }"); }

test "generic with array suffix" { assert skipsType("Result<Node, string>[]"); }

test "union of generics" { assert skipsType("Result<A, B> | Error"); }

test "optional generic array" { assert skipsType("HashMap<string, number>[]?"); }

test "a conditional type's check and extends types are unions" {
	assert skipsType("V extends string | number ? \"leaf\" : \"node\"");
	assert skipsType("V extends string | number | boolean ? 1 : 2");
	assert skipsType("V extends (string | number) ? 1 : 2");
	assert skipsType("V extends A & B | C[] ? 1 : V extends D ? 2 : 3");
	assert skipsType("V | null extends string ? 1 : 2");
}

// ===== Type Annotation Text Tests =====

function annotationText(typeStr: string): string {
	const lr = lex(typeStr + " = x");
	if (!lr.ok) return "";
	const state = createState(lr.value, createDefineTable());
	return captureTypeText(state);
}

test "simple type text" { assert annotationText("number") == "number"; }

test "readonly annotation text preserves the operator and bracketed operand space" {
	assert annotationText("readonly string[]") == "readonly string[]";
	assert annotationText("readonly (string | null)[]") == "readonly (string | null)[]";
	assert annotationText("readonly string[] | null") == "readonly string[] | null";
}

test "generic type text" { assert annotationText("Result<Node, string>") != ""; }

test "union type text" { assert annotationText("string | number") != ""; }

test "tuple array annotation text retains every suffix" {
	assert annotationText("[string, number][][]").endsWith("[][]");
}

test "a type operator keeps its space before a bracketed operand" {
	assert annotationText("T extends (infer E)[] ? E : never").startsWith("T extends (infer E)[] ?");
	assert annotationText("T extends [int32, string] ? 1 : 2").startsWith("T extends [int32, string] ?");
	assert annotationText("keyof (Pair)") == "keyof (Pair)";
	assert annotationText("Array<T>[]") == "Array<T>[]";
}

// ===== TypeExpr AST Tests =====

function typeExprKind(typeStr: string): NodeKind {
	const lr = lex(typeStr + " = x");
	if (!lr.ok) return NodeKind.Program;
	const state = createState(lr.value, createDefineTable());
	const node = parseTypeExpr(state);
	return node.kind;
}

function typeExprName(typeStr: string): string {
	const lr = lex(typeStr + " = x");
	if (!lr.ok) return "";
	const state = createState(lr.value, createDefineTable());
	const node = parseTypeExpr(state);
	if (node.kind != NodeKind.Identifier) return "";
	return (node.data as IdentifierData).name;
}

test "typeExpr simple ident" {
	assert typeExprKind("number") == NodeKind.Identifier;
	assert typeExprName("number") == "number";
}

test "typeExpr custom type" {
	assert typeExprKind("Person") == NodeKind.Identifier;
	assert typeExprName("Person") == "Person";
}

test "typeExpr generic" {
	assert typeExprKind("Result<Node, string>") == NodeKind.TypeGeneric;
}

test "typeExpr array" {
	assert typeExprKind("number[]") == NodeKind.TypeArray;
}

test "readonly type operator preserves the positioned array element" {
	const lr = lex("readonly Item[]");
	assert lr.ok;
	if (!lr.ok) return;
	const state = createState(lr.value, createDefineTable());
	const node = parseTypeExpr(state);
	assert node.kind == NodeKind.TypeArray;
	const element = (node.data as TypeArrayData).typExprElement;
	assert element.location.column == 10;
	assert (element.data as IdentifierData).name == "Item";
}

test "typeExpr parenthesized atoms retain array suffixes" {
	assert typeExprKind("(int32)[]") == NodeKind.TypeArray;
	assert typeExprKind("(() => void)[]") == NodeKind.TypeArray;
	assert typeExprKind("((() => int32)[])[]") == NodeKind.TypeArray;
}

test "generic call lookahead consumes tuple array type arguments" {
	const lr = lex("<[int32, string][]>(values)");
	assert lr.ok;
	if (!lr.ok) return;
	const state = createState(lr.value, createDefineTable());
	assert isGenericCallAhead(state);
	assert state.position == 0;
}

function genericCallAhead(typeArgsThenCall: string): boolean {
	const lr = lex("f" + typeArgsThenCall);
	if (!lr.ok) return false;
	const state = createState(lr.value, createDefineTable());
	advance(state);
	const ahead = isGenericCallAhead(state);
	return ahead && state.position == 1;
}

test "generic call lookahead consumes an indexed access type argument" {
	assert genericCallAhead("<T[K]>(t)");
	assert genericCallAhead("<Box<T[K]>>(t)");
	assert genericCallAhead("<T[\"a\" | \"b\"], int32[N + 1]>(t)");
	assert !genericCallAhead("< b[k] && a > (y)");
}

test "typeExpr union" {
	assert typeExprKind("string | number") == NodeKind.TypeUnion;
}

test "typeExpr intersection" {
	assert typeExprKind("A & B") == NodeKind.TypeIntersection;
}

test "typeExpr branded primitive" {
	// Branded type pattern: `string & { __brand: "X" }` parses as TypeIntersection.
	// Resolver collapses to `string` at type-check time (erasure tier).
	assert typeExprKind("string & { __brand: \"X\" }") == NodeKind.TypeIntersection;
}

test "typeExpr function type" {
	assert typeExprKind("(a: string) => number") == NodeKind.TypeFunction;
}

test "typeExpr object type" {
	assert typeExprKind("{ x: number }") == NodeKind.TypeObject;
}

test "typeExpr generic has positioned base" {
	const lr = lex("Result<Node, string> = x");
	if (!lr.ok) { assert false; return; }
	const state = createState(lr.value, createDefineTable());
	const node = parseTypeExpr(state);
	assert node.kind == NodeKind.TypeGeneric;
	const d = node.data as TypeGenericData;
	assert d.typExprBase.kind == NodeKind.Identifier;
	assert (d.typExprBase.data as IdentifierData).name == "Result";
	assert d.typExprBase.location.line == 1;
	assert d.typExprBase.location.column == 1;
	assert d.typExprArgs.length == 2;
	assert (d.typExprArgs[0].data as IdentifierData).name == "Node";
	assert (d.typExprArgs[1].data as IdentifierData).name == "string";
}

// ===== Index Signature Tests =====
// `{ [key: K]: V }` is syntactic sugar for `HashMap<K, V>`. The parser captures
// the key/value types on the TypeObject node; the checker normalizes to HashMap<K,V>.

test "index signature basic" {
	assert skipsType("{ [key: string]: number }");
}

test "index signature with number key" {
	assert skipsType("{ [k: number]: string }");
}

test "index signature with complex value" {
	assert skipsType("{ [key: string]: number[] }");
}

test "index signature nested" {
	assert skipsType("{ [key: string]: { [k: string]: number } }");
}

test "index signature with trailing semicolon" {
	assert skipsType("{ [key: string]: number; }");
}

test "index signature in generic arg" {
	assert skipsType("Result<{ [key: string]: string }, string>");
}

// Parse tests — verify the AST carries the index signature fields
function parseIndexSig(typeStr: string): Node {
	const lr = lex(typeStr + " = x");
	if (!lr.ok) return null as unknown as Node;
	const state = createState(lr.value, createDefineTable());
	return parseTypeExpr(state);
}

test "a quoted member of an object type is a field named by its value" {
	const d = parseIndexSig("{ \"data-id\": string; \"a\"?: number }").data as TypeObjectData;
	assert d.typExprFieldNames.length == 2;
	assert d.typExprFieldNames[0] == "data-id";
	assert d.typExprFieldNames[1] == "a";
	assert d.typExprOptionalFields.length == 1;
}

test "index signature produces TypeObject" {
	const node = parseIndexSig("{ [key: string]: number }");
	assert node != null;
	assert node.kind == NodeKind.TypeObject;
}

test "index signature has index fields" {
	const node = parseIndexSig("{ [key: string]: number }");
	const d = node.data as TypeObjectData;
	assert d.typExprFieldNames.length == 0;
	assert d.typExprIndexKey != null;
	assert d.typExprIndexValue != null;
	assert (d.typExprIndexKey.data as IdentifierData).name == "string";
	assert (d.typExprIndexValue.data as IdentifierData).name == "number";
}

test "non-index-sig object type has null index fields" {
	const node = parseIndexSig("{ x: number, y: string }");
	const d = node.data as TypeObjectData;
	assert d.typExprFieldNames.length == 2;
	assert d.typExprIndexKey == null;
	assert d.typExprIndexValue == null;
}

function typeExprErrors(typeStr: string): string[] {
	const lr = lex(typeStr);
	if (!lr.ok) return ["lex"];
	const state = createState(lr.value, createDefineTable());
	parseTypeExpr(state);
	return state.errors;
}

test "a function type with an optional parameter parses without error" {
	assert typeExprKind("(a: int32, b?: string) => void") == NodeKind.TypeFunction;
	assert typeExprErrors("(a: int32, b?: string) => void").length == 0;
}

test "a function type refuses a required parameter after an optional one" {
	const errs = typeExprErrors("(a?: int32, b: int32) => int32");
	assert errs.length == 1;
	assert errs[0].indexOf("A required parameter cannot follow an optional parameter") >= 0;
}

function functionTypeParamNames(typeStr: string): string {
	const lr = lex(typeStr + " = x");
	if (!lr.ok) return "";
	const state = createState(lr.value, createDefineTable());
	const node = parseTypeExpr(state);
	if (node.kind != NodeKind.TypeFunction) return "";
	return (node.data as TypeFunctionData).typExprParamNames.join("|");
}

test "function type parameter names survive a block comment before the colon or question mark" {
	assert functionTypeParamNames("(a /* c */ : int32, b /* c */ ? /* c */ : int32) => int32") == "a|b";
}

test "function type parameter names survive a line comment before the colon or question mark" {
	assert functionTypeParamNames("(a // c\n: int32, b ? // c\n: int32) => int32") == "a|b";
}

test "a negative literal type survives a comment between the sign and the digits" {
	assert typeExprName("-1") == "-1";
	assert typeExprName("- /* c */ 1") == "-1";
	assert typeExprName("- // c\n 1") == "-1";
}

test "a typeof operand is located at its own token, not at a comment before it" {
	const lr = lex("typeof /* c */ x = y");
	assert lr.ok;
	if (!lr.ok) return;
	const node = parseTypeExpr(createState(lr.value, createDefineTable()));
	assert node.kind == NodeKind.Identifier;
	assert (node.data as IdentifierData).name == "x";
	assert node.location.column == lr.value[2].column;
}

test "positioned capture ends at the same conditional boundary as its scanner" {
	const lr = lex("List<int32> ? one : two");
	assert lr.ok;
	const state = createState(lr.value, createDefineTable());
	const captured = captureType(state, true);
	assert captured.text == "List<int32>";
	assert current(state).kind == TokenKind.Question;
	assert captured.expr.kind == NodeKind.TypeGeneric;
	assert captured.expr.location.endColumn == 12;
	const argument = (captured.expr.data as TypeGenericData).typExprArgs[0];
	assert (argument.data as IdentifierData).name == "int32";
	assert argument.location.column == 6;
}

test "a literal type keeps its array suffix in the positioned tree, as a name does" {
	for (const written of ["\"a\"[]", "1[]", "-1[]"]) {
		const lr = lex(written + " = value");
		assert lr.ok;
		if (!lr.ok) return;
		const captured = captureType(createState(lr.value, createDefineTable()));
		assert captured.expr.kind == NodeKind.TypeArray;
		const leaf = (captured.expr.data as TypeArrayData).typExprElement;
		assert leaf.kind == NodeKind.Identifier;
		assert leaf.location.endColumn == written.length - 1;
	}
	const nested = lex("\"a\"[][] = value");
	assert nested.ok;
	if (!nested.ok) return;
	const outer = captureType(createState(nested.value, createDefineTable())).expr;
	assert outer.kind == NodeKind.TypeArray;
	assert (outer.data as TypeArrayData).typExprElement.kind == NodeKind.TypeArray;
}

test "ordinary capture retains optional markers and unnamed function parameters" {
	const optional = lex("int32? = value");
	assert optional.ok;
	const optionalState = createState(optional.value, createDefineTable());
	assert captureType(optionalState).text == "int32?";
	assert current(optionalState).kind == TokenKind.Assign;
	const routine = lex("(f: (x: int32) => int32) => int32 = value");
	assert routine.ok;
	const routineState = createState(routine.value, createDefineTable());
	const captured = captureType(routineState);
	assert captured.expr.kind == NodeKind.TypeFunction;
	assert (captured.expr.data as TypeFunctionData).typExprParams[0].kind == NodeKind.TypeFunction;
	assert current(routineState).kind == TokenKind.Assign;
}

test "conditional-delimited capture reports its original type errors" {
	const lr = lex("(first?: int32, second: int32) => int32 = value");
	assert lr.ok;
	const state = createState(lr.value, createDefineTable());
	captureType(state, true);
	assert state.errors.length == 1;
	assert state.errors[0].indexOf("A required parameter cannot follow an optional parameter") >= 0;
	assert current(state).kind == TokenKind.Assign;
}

test "a parenthesized function type before => is a type, the arrow is the caller's" {
	assert skipsTo("((x: number) => number) => x", TokenKind.Arrow);
	assert skipsTo("(() => number) => x", TokenKind.Arrow);
	assert skipsTo("(A | B) => x", TokenKind.Arrow);
}

test "a function type still takes its own => after a name, a rest or an empty list" {
	assert skipsType("(x: number) => number");
	assert skipsType("(number) => number");
	assert skipsType("(...xs: number[]) => number");
	assert skipsType("() => number");
	assert skipsType("({ a }: Foo) => number");
	assert skipsType("(sink v: string) => number");
}

test "a tuple type takes an array suffix" {
	assert skipsType("[string, string][]");
	assert skipsType("[string, string | null][]");
	assert skipsType("readonly [string, string][]");
	assert skipsType("([string, number] | null)[]");
}


test "positioned capture restores nested callback endpoints and spans" {
	for (const annotation of [
		"(value: Array<Array<int32>>) => void",
		"(value: Array<Array<Array<int32>>>) => void",
	]) {
		const tokens = lex(annotation + " = value");
		assert tokens.ok;
		const state = createState(tokens.value, createDefineTable());
		const captured = captureType(state);
		assert captured.text == annotation;
		assert current(state).kind == TokenKind.Assign;
		assert state.errors.length == 0;
		assert captured.expr.kind == NodeKind.TypeFunction;
		assert captured.expr.location.column == 1;
		assert captured.expr.location.endColumn == annotation.byteLength + 1;
		const parameter = (captured.expr.data as TypeFunctionData).typExprParams[0];
		assert parameter.kind == NodeKind.TypeGeneric;
		assert parameter.location.column == 9;
		assert parameter.location.endColumn == annotation.indexOf(")") + 1;
	}
}

test "positioned capture restores parenthesized array endpoints and spans" {
	for (const annotation of [
		"(Box<Box<string>>)[]",
		"(Box<Box<Box<string>>>)[]",
	]) {
		const tokens = lex(annotation + "; const after = 1;");
		assert tokens.ok;
		const state = createState(tokens.value, createDefineTable());
		const captured = captureType(state);
		assert current(state).kind == TokenKind.Semicolon;
		assert state.errors.length == 0;
		assert captured.expr.kind == NodeKind.TypeArray;
		assert captured.expr.location.endColumn == annotation.byteLength + 1;
		const element = (captured.expr.data as TypeArrayData).typExprElement;
		assert element.kind == NodeKind.TypeGeneric;
		assert element.location.column == 2;
		assert element.location.endColumn == annotation.indexOf(")") + 1;
		advance(state);
		assert current(state).kind == TokenKind.Const;
	}
}

test "positioned capture preserves splits made by its first scan" {
	const source = "Pair<Array<int32>, (x: Box<Box<int32>>) => void> = value";
	const scannedTokens = lex(source);
	const capturedTokens = lex(source);
	assert scannedTokens.ok && capturedTokens.ok;
	const scanned = createState(scannedTokens.value, createDefineTable());
	skipTypeAnnotation(scanned);
	assert scanned.splits.length > 0;
	const state = createState(capturedTokens.value, createDefineTable());
	captureType(state);
	assert current(state).kind == TokenKind.Assign;
	assert state.splits.length == scanned.splits.length;
	assert state.tokens.length == scanned.tokens.length;
	for (let i = 0; i < state.tokens.length; i += 1) {
		assert state.tokens[i].kind == scanned.tokens[i].kind;
		assert state.tokens[i].value == scanned.tokens[i].value;
		assert state.tokens[i].column == scanned.tokens[i].column;
	}
}

test "positioned capture retains committed diagnostics and recovery state" {
	const source = "(first?: Box<Box<int32>>, second: int32) => void = value";
	for (const leavesQuestion of [false, true]) {
		const directTokens = lex(source);
		const capturedTokens = lex(source);
		assert directTokens.ok && capturedTokens.ok;
		const direct = createState(directTokens.value, createDefineTable());
		parseTypeExpr(direct, leavesQuestion);
		assert direct.errors.length == 1;
		assert direct.panicMode;
		const state = createState(capturedTokens.value, createDefineTable());
		captureType(state, leavesQuestion);
		assert state.errors.length == direct.errors.length;
		assert state.errors[0] == direct.errors[0];
		assert state.panicMode == direct.panicMode;
		assert current(state).kind == TokenKind.Assign;
	}
}
