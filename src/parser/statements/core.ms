// Statement Parser Core - Dispatch, block/expr/program parsing
// Pattern: ~/projects/metascript/src/parser/parser.zig parseStatement()

import { TokenKind, Token } from "../../lexer/token";
import { Node, NodeKind, NodeFlag, ExportDeclData, FunctionDeclData, BlockStmtData, IfStmtData, BooleanLiteralData, ProgramData, DecoratedDeclData, MacroInvocationData, VariableDeclData, NumberLiteralData, UnaryExprData, DeclKind, makeLoc, createNode, WhileStmtData, DoWhileStmtData, ForStmtData, ForOfStmtData, ForInStmtData } from "../../ast/node";
import { ParserState, current, advance, peek, isAtEnd, consumeSemicolon, addError, synchronize, finishNode, finishOnce, finishAfter, finishToken, parenGroupThen, takeTrailingDecls, peekIndex, tokenAt, matchingParenIndex } from "../cursor";
import { captureGenericTypeArgs } from "../generics";
import { isGenericCallAhead } from "../typeAnnotation";
import { DefineTable, isDefined, definedValue, hasSymbol, createDefineTable } from "../../compiler/defines";
import { defineInteger, integerDefineText } from "../../utils/string";
import { parseExpressionFromState } from "../expressions/core";
import { parseIfStmt, parseWhileStmt, parseForStmt, parseBreakStmt, parseContinueStmt, parseReturnStmt, parseDoWhileStmt, parseSwitchStmt, parseDeferStmt, parseUnreachableStmt, parseTestDecl, parseAssertStmt } from "./control";
import { parseVariableDecl, parseStaticVariableDecl, parseFunctionDecl, parseImportDecl, parseExportDecl, parseTypeAliasDecl, parseEnumDecl, parseInterfaceDecl, parseStructDecl, parseClassDecl, parseActorDecl, parseMacroInvocation, parseExternDecl, parseMacroDecl, parseConverterDecl, distinctModifierRemoved } from "./declaration";
import { parseThrowStmt, parseTryCatchStmt } from "./errorHandling";
import { registerStmtBlockParser, registerStmtExprParser, registerStateProgramParser } from "./callbacks";
import { isIdentLike, continuesIdentifier } from "../util";


// Type aliases
type NodeResult = Result<Node, string>;
type NodesResult = Result<Node[], string>;

// ===== Statement Dispatch (match on TokenKind) =====
// syntax: stmt = varDecl | ifStmt | whileStmt | forStmt | returnStmt | breakStmt
//              | continueStmt | funcDecl | block | importDecl | exportDecl | typeAlias
//              | enumDecl | interfaceDecl | classDecl | throwStmt | tryCatch
//              | doWhile | switchStmt | deferStmt | unreachableStmt | matchStmt | exprStmt

function parseEmptyStmt(state: ParserState): NodeResult {
	const token = advance(state);
	return Result.ok(createNode(NodeKind.BlockStmt, { statements: [] }, token));
}

function isListedVariable(n: Node): boolean {
	const decl = n.kind == NodeKind.ExportDecl ? (n.data as ExportDeclData).exportedDecl : n;
	return decl != null && decl.kind == NodeKind.VariableDecl && decl.flags.has(NodeFlag.ContinuesList);
}

export function parseStatement(state: ParserState): NodeResult {
	const token = current(state);

	// Async function declaration — before match to avoid try-in-match-arm limitation
	if (token.kind == TokenKind.Async) {
		if (peek(state, 1).kind == TokenKind.Function) {
			const asyncFn = try parseFunctionDecl(state);
			finishNode(state, asyncFn);
			return Result.ok(asyncFn);
		}
		const asyncExpr = try parseExprStmt(state);
		finishNode(state, asyncExpr);
		return Result.ok(asyncExpr);
	}

	// @comptime { ... } — intercept before decorator loop
	if (token.kind == TokenKind.At) {
		if (peek(state, 1).value == "comptime" &&
			peek(state, 2).kind == TokenKind.LBrace) {
			advance(state); // consume '@'
			advance(state); // consume 'comptime'
			const comptimeBody = try parseBlockStmt(state);
			const node = createNode(NodeKind.ComptimeBlock, { comptimeBody }, token);
			finishNode(state, node);
			return Result.ok(node);
		}
	}

	// Template declaration — `template name<T>(...): T { ... }`
	// Parsed like a function but without the `function` keyword.
	if (token.kind == TokenKind.Template && isIdentLike(peek(state, 1))) {
		const fn = try parseFunctionDecl(state);
		const fd = fn.data as FunctionDeclData;
		fd.fnFlags = fd.fnFlags == "" ? "template" : fd.fnFlags + "|template";
		finishNode(state, fn);
		return Result.ok(fn);
	}

	// Decorator / directive handling — before match to avoid try-in-match-arm limitation
	if (token.kind == TokenKind.At) {
		const decoratorsAt = state.position;
		const decorators: Node[] = [];
		while (!isAtEnd(state) && current(state).kind == TokenKind.At) {
			const dec = try parseMacroInvocation(state);
			decorators.push(dec);
		}
		// Standalone directive: @name(args); — semicolon means no inner declaration
		if (decorators.length == 1 && !isAtEnd(state) && current(state).kind == TokenKind.Semicolon) {
			consumeSemicolon(state);
			const node = createNode(NodeKind.ExprStmt, { expr: decorators[0] }, token);
			finishNode(state, node);
			return Result.ok(node);
		}
		const mark = state.trailingDecls.length;
		const decl = try parseStatement(state);
		const node = createNode(NodeKind.DecoratedDecl, {
			decorators,
			decoratedNode: decl,
		}, token);
		finishNode(state, node);
		for (let i = mark; i < state.trailingDecls.length; i += 1) {
			if (!isListedVariable(state.trailingDecls[i])) continue;
			const resume = state.position;
			state.position = decoratorsAt;
			const again: Node[] = [];
			while (current(state).kind == TokenKind.At) again.push(try parseMacroInvocation(state));
			state.position = resume;
			const follower = createNode(NodeKind.DecoratedDecl, { decorators: again, decoratedNode: state.trailingDecls[i] }, token);
			follower.location = { ...state.trailingDecls[i].location };
			state.trailingDecls[i] = follower;
		}
		return Result.ok(node);
	}

	if (isIdentLike(token) && peek(state, 1).kind == TokenKind.Colon) return parseLabelledLoop(state);

	const res = match (token.kind) {
		TokenKind.Const | TokenKind.Let | TokenKind.Var => parseVariableDecl(state),
		TokenKind.Static => parseStaticVariableDecl(state),
		TokenKind.If => parseIfStmt(state),
		TokenKind.While => parseWhileStmt(state),
		TokenKind.For => parseForStmt(state),
		TokenKind.Return => parseReturnStmt(state),
		TokenKind.Break => parseBreakStmt(state),
		TokenKind.Continue => parseContinueStmt(state),
		TokenKind.Function => parseFunctionDecl(state),
		TokenKind.LBrace => parseBlockStmt(state),
		TokenKind.Semicolon => parseEmptyStmt(state),
		TokenKind.Import when peek(state, 1).kind != TokenKind.LParen => parseImportDecl(state),
		TokenKind.Export => parseExportDecl(state),
		TokenKind.Type when isIdentLike(peek(state, 1)) && peek(state, 1).line == token.line => parseTypeAliasDecl(state),
		TokenKind.Enum => parseEnumDecl(state),
		TokenKind.Interface => parseInterfaceDecl(state),
		TokenKind.Struct when isIdentLike(peek(state, 1)) => parseStructDecl(state),
		TokenKind.Throw => parseThrowStmt(state),
		TokenKind.Try when peek(state, 1).kind == TokenKind.LBrace => parseTryCatchStmt(state),
		TokenKind.Do => parseDoWhileStmt(state),
		TokenKind.Switch => parseSwitchStmt(state),
		TokenKind.Class => parseClassDecl(state),
		TokenKind.Abstract when peek(state, 1).kind == TokenKind.Class => parseClassDecl(state),
		TokenKind.Actor when isIdentLike(peek(state, 1)) => parseActorDecl(state),
		TokenKind.Defer when !continuesIdentifier(peek(state, 1)) => parseDeferStmt(state),
		TokenKind.Unreachable when unreachableStarts(state) => parseUnreachableStmt(state),
		TokenKind.Extern when peek(state, 1).kind != TokenKind.LParen && !continuesIdentifier(peek(state, 1)) => parseExternDecl(state),
		TokenKind.Distinct when peek(state, 1).kind == TokenKind.Type => distinctModifierRemoved(state),
		TokenKind.Macro when isIdentLike(peek(state, 1)) => parseMacroDecl(state),
		TokenKind.Converter when isIdentLike(peek(state, 1)) => parseConverterDecl(state),
		TokenKind.Test when peek(state, 1).kind == TokenKind.String || peek(state, 1).kind == TokenKind.LBrace => parseTestDecl(state),
		TokenKind.Assert when !continuesIdentifier(peek(state, 1)) => parseAssertStmt(state),
		_ => parseExprStmt(state),
	};

	if (!res.ok) return res;
	finishOnce(state, res.value);
	return Result.ok(res.value);
}


// `name: loop`. The label rides on the loop node, where every backend reads it.
function parseLabelledLoop(state: ParserState): NodeResult {
	const labelToken = current(state);
	advance(state);
	advance(state);
	const loop = try parseStatement(state);
	const kind = loop.kind;
	if (kind == NodeKind.WhileStmt) {
		const d = loop.data as WhileStmtData;
		if (d.whileLabel != "") return Result.err(labelNesting(labelToken));
		d.whileLabel = labelToken.value;
	} else if (kind == NodeKind.DoWhileStmt) {
		const d = loop.data as DoWhileStmtData;
		if (d.dwLabel != "") return Result.err(labelNesting(labelToken));
		d.dwLabel = labelToken.value;
	} else if (kind == NodeKind.ForStmt) {
		const d = loop.data as ForStmtData;
		if (d.forLabel != "") return Result.err(labelNesting(labelToken));
		d.forLabel = labelToken.value;
	} else if (kind == NodeKind.ForOfStmt) {
		const d = loop.data as ForOfStmtData;
		if (d.forOfLabel != "") return Result.err(labelNesting(labelToken));
		d.forOfLabel = labelToken.value;
	} else if (kind == NodeKind.ForInStmt) {
		const d = loop.data as ForInStmtData;
		if (d.forInLabel != "") return Result.err(labelNesting(labelToken));
		d.forInLabel = labelToken.value;
	} else {
		return Result.err(`label '${labelToken.value}' at line ${labelToken.line} must label a loop: a labelled block or other statement is not supported`);
	}
	return Result.ok(loop);
}

function labelNesting(labelToken: Token): string {
	return `label '${labelToken.value}' at line ${labelToken.line} labels a statement that already has a label: a loop takes one label`;
}

// `unreachable;` and `unreachable("why")` are the statement; any other
// continuation reads `unreachable` as a name.
function unreachableStarts(state: ParserState): boolean {
	const next = peek(state, 1);
	if (next.kind == TokenKind.LParen) {
		const arg = peek(state, 2).kind;
		return arg == TokenKind.RParen || (arg == TokenKind.String && peek(state, 3).kind == TokenKind.RParen);
	}
	if (next.kind == TokenKind.Semicolon || next.kind == TokenKind.RBrace || next.kind == TokenKind.Eof) return true;
	return !continuesIdentifier(next);
}

function startsWhen(state: ParserState): boolean {
	return current(state).kind == TokenKind.When && parenGroupThen(state, 1, TokenKind.LBrace);
}

// ===== Conditional Compilation =====
// `when (flag) { … } else when (…) { … } else { … }`.
//
// The reference's `when` takes the first true branch and returns
// immediately, so the other branches are never semantically checked. Flag
// conditions resolve HERE, at parse, because collectTopLevel runs before any check
// and would otherwise register declarations belonging to a dead branch — Haxe cuts
// at the same place ("discarded while parsing … not type-checked").
//
// The winning branch's statements are returned for splicing into the enclosing
// statement list: the reference splices a statement list, never a scope-bearing block, so a
// `when` must not introduce a scope of its own.

function cmpStr(a: string, b: string): int32 {
	const n = a.length < b.length ? a.length : b.length;
	for (let i = 0; i < n; i += 1) {
		const ca = a.byteAt(i);
		const cb = b.byteAt(i);
		if (ca != cb) return ca < cb ? -1 : 1;
	}
	if (a.length == b.length) return 0;
	return a.length < b.length ? -1 : 1;
}

function defineOrder(defines: DefineTable, name: string, rhs: string, rhsIsNumber: boolean, line: int32): Result<int32, string> {
	const lhs = definedValue(defines, name);
	const a = defineInteger(lhs);
	const b = defineInteger(rhs);
	if (a != null && b != null) return Result.ok(a == b ? 0 : (a < b ? -1 : 1));
	if (rhsIsNumber && b == null) return Result.err(`A 'when' condition compares a define with a decimal integer, not '${rhs}', at line ${line}`);
	if (!rhsIsNumber || !hasSymbol(defines, name)) return Result.ok(cmpStr(lhs, rhs));
	return Result.err(`A 'when' condition compares the define '${name}' with ${rhs} as a number, but its value '${lhs}' is not a decimal integer in int64, at line ${line}`);
}

function intDefineOrder(lhs: string, rhs: string, rhsIsNumber: boolean, line: int32): Result<int32, string> {
	const a = plainIntegerText(lhs);
	const b = plainIntegerText(rhs);
	if (a != "" && b != "") return Result.ok(cmpIntText(a, b));
	if (rhsIsNumber && b == "") return Result.err(`A 'when' condition compares a define with a decimal integer, not '${rhs}', at line ${line}`);
	return Result.ok(cmpStr(lhs, rhs));
}

function plainIntegerText(text: string): string {
	if (!integerDefineText(text)) return "";
	return (text.startsWith("+") ? text.slice(1) : text).replaceAll("_", "");
}

function cmpIntText(a: string, b: string): int32 {
	let digitsA = a.startsWith("-") ? a.slice(1) : a;
	let digitsB = b.startsWith("-") ? b.slice(1) : b;
	while (digitsA.length > 1 && digitsA.startsWith("0")) digitsA = digitsA.slice(1);
	while (digitsB.length > 1 && digitsB.startsWith("0")) digitsB = digitsB.slice(1);
	const negA = a.startsWith("-") && digitsA != "0";
	const negB = b.startsWith("-") && digitsB != "0";
	if (negA != negB) return negA ? -1 : 1;
	const magnitude = digitsA.length != digitsB.length ? (digitsA.length < digitsB.length ? -1 : 1) : cmpStr(digitsA, digitsB);
	return negA ? -magnitude : magnitude;
}

function applyCmp(c: int32, op: TokenKind): boolean {
	if (op == TokenKind.EqEq || op == TokenKind.EqEqEq) return c == 0;
	if (op == TokenKind.BangEq || op == TokenKind.BangEqEq) return c != 0;
	if (op == TokenKind.Lt) return c < 0;
	if (op == TokenKind.LtEq) return c <= 0;
	if (op == TokenKind.Gt) return c > 0;
	return c >= 0;
}

function isCmpOp(k: TokenKind): boolean {
	return k == TokenKind.EqEq || k == TokenKind.EqEqEq
		|| k == TokenKind.BangEq || k == TokenKind.BangEqEq
		|| k == TokenKind.Lt || k == TokenKind.LtEq
		|| k == TokenKind.Gt || k == TokenKind.GtEq;
}

// The condition grammar is CLOSED — flag names, literals, !, &&, ||, comparisons,
// parentheses and a type trait `name<T>()`. Flags resolve here, with no symbol table;
// a trait needs the instance's types, so it stays an expression for the checker.
function whenFlag(value: boolean, at: Token): Node {
	return createNode(NodeKind.BooleanLiteral, { boolValue: value }, at);
}

function isWhenFlag(n: Node): boolean {
	return n.kind == NodeKind.BooleanLiteral;
}

function whenFlagValue(n: Node): boolean {
	return (n.data as BooleanLiteralData).boolValue;
}

function parseWhenTrait(state: ParserState, nameTok: Token): NodeResult {
	const typeArg = captureGenericTypeArgs(state);
	advance(state);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`A type trait in a 'when' condition takes only its type argument: write '${nameTok.value}<${typeArg}>()' at line ${current(state).line}`);
	}
	advance(state);
	const callee = finishToken(createNode(NodeKind.Identifier, { name: nameTok.value }, nameTok), nameTok);
	const call = finishNode(state, createNode(NodeKind.CallExpr, { callee, arguments: [], isDirectCall: true, resolvedOverloadIdx: -1 }, nameTok));
	call.typeArg = typeArg;
	return Result.ok(call);
}

function parseWhenPrimary(state: ParserState): NodeResult {
	const tok = current(state);
	if (tok.kind == TokenKind.True || tok.kind == TokenKind.False) {
		advance(state);
		return Result.ok(whenFlag(tok.kind == TokenKind.True, tok));
	}
	if (tok.kind == TokenKind.LParen) {
		advance(state);
		const inner = try parseWhenOr(state);
		if (current(state).kind != TokenKind.RParen) {
			return Result.err(`Expected ')' in 'when' condition at line ${current(state).line}`);
		}
		advance(state);
		return Result.ok(inner);
	}
	if (tok.kind == TokenKind.Bang) {
		advance(state);
		const v = try parseWhenPrimary(state);
		if (isWhenFlag(v)) return Result.ok(whenFlag(!whenFlagValue(v), tok));
		return Result.ok(finishAfter(createNode(NodeKind.UnaryExpr, { unaryOp: "!", operand: v }, tok), v));
	}
	if (tok.kind == TokenKind.Ident) {
		const name = tok.value;
		advance(state);
		if (isGenericCallAhead(state)) return parseWhenTrait(state, tok);
		const initializer = state.intDefineConstTexts.get(name);
		if (initializer != null) {
			if (!isCmpOp(current(state).kind)) return Result.ok(whenFlag(isDefined(state.defines, name), tok));
			const text = hasSymbol(state.defines, name) ? definedValue(state.defines, name) : initializer;
			return parseWhenComparison(state, name, text, tok);
		}
		state.whenReadNames.push(name);
		state.whenReadLocations.push(makeLoc(tok.line, tok.column));
		if (isCmpOp(current(state).kind)) {
			return parseWhenComparison(state, name, null, tok);
		}
		return Result.ok(whenFlag(isDefined(state.defines, name), tok));
	}
	return Result.err(`Unsupported expression in 'when' condition at line ${tok.line} — only flag names, literals, !, &&, ||, comparisons and type traits (name<T>()) are allowed`);
}

function parseWhenComparison(state: ParserState, name: string, intDefineText: string | null, at: Token): NodeResult {
	const op = current(state).kind;
	advance(state);
	const negative = current(state).kind == TokenKind.Minus && peek(state, 1).kind == TokenKind.Number;
	if (negative) advance(state);
	const rhsTok = current(state);
	if (rhsTok.kind != TokenKind.String && rhsTok.kind != TokenKind.Number && rhsTok.kind != TokenKind.Ident) {
		return Result.err(`Expected a literal after the comparison in 'when' condition at line ${rhsTok.line}`);
	}
	advance(state);
	const rhs = negative ? "-" + rhsTok.value : rhsTok.value;
	const rhsIsNumber = rhsTok.kind == TokenKind.Number;
	const order = try (intDefineText != null ? intDefineOrder(intDefineText, rhs, rhsIsNumber, rhsTok.line) : defineOrder(state.defines, name, rhs, rhsIsNumber, rhsTok.line));
	return Result.ok(whenFlag(applyCmp(order, op), at));
}

function whenJoin(left: Node, right: Node, op: string, at: Token): Node {
	if (isWhenFlag(left) && isWhenFlag(right)) {
		const a = whenFlagValue(left);
		const b = whenFlagValue(right);
		return whenFlag(op == "&&" ? a && b : a || b, at);
	}
	return finishAfter(createNode(NodeKind.BinaryExpr, { operator: op, left, right }, at), right);
}

function parseWhenAnd(state: ParserState): NodeResult {
	let left = try parseWhenPrimary(state);
	while (current(state).kind == TokenKind.AmpAmp) {
		const op = current(state);
		advance(state);
		const right = try parseWhenPrimary(state);
		left = whenJoin(left, right, "&&", op);
	}
	return Result.ok(left);
}

function parseWhenOr(state: ParserState): NodeResult {
	let left = try parseWhenAnd(state);
	while (current(state).kind == TokenKind.PipePipe) {
		const op = current(state);
		advance(state);
		const right = try parseWhenAnd(state);
		left = whenJoin(left, right, "||", op);
	}
	return Result.ok(left);
}

function parseWhenHead(state: ParserState): NodeResult {
	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'when' at line ${current(state).line}`);
	}
	advance(state);
	const v = try parseWhenOr(state);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after 'when' condition at line ${current(state).line}`);
	}
	advance(state);
	return Result.ok(v);
}

function blockStatements(node: Node): Node[] {
	if (node.kind != NodeKind.BlockStmt) return [];
	return (node.data as BlockStmtData).statements;
}

function deferWhen(conds: Node[], blocks: Node[], elseBlock: Node | null, from: int32, at: Token): Node {
	let alternate: Node | null = elseBlock;
	for (let i = conds.length - 1; i >= from; i -= 1) {
		if (isWhenFlag(conds[i])) {
			if (whenFlagValue(conds[i])) alternate = blocks[i];
			continue;
		}
		const node = createNode(NodeKind.IfStmt, { condition: conds[i], consequent: blocks[i], alternate: alternate as unknown as Node }, at);
		finishAfter(node, alternate != null ? alternate : blocks[i]);
		node.flags = node.flags.incl(NodeFlag.WhenDeferred);
		alternate = node;
	}
	return alternate as Node;
}

function pickWhenBranch(conds: Node[], blocks: Node[], elseBlock: Node | null, at: Token): Node[] {
	for (let i = 0; i < conds.length; i += 1) {
		if (!isWhenFlag(conds[i])) return [deferWhen(conds, blocks, elseBlock, i, at)];
		if (whenFlagValue(conds[i])) return blockStatements(blocks[i]);
	}
	return elseBlock != null ? blockStatements(elseBlock) : [];
}

function isRaiserHead(state: ParserState): boolean {
	const name = peek(state, 2);
	return peek(state, 1).kind == TokenKind.LParen && name.kind == TokenKind.Ident && name.value == "raiser" && peek(state, 3).kind == TokenKind.RParen;
}

function headNamesRaiser(state: ParserState): boolean {
	const open = peekIndex(state, 1);
	const close = matchingParenIndex(state, open);
	for (let i = open + 1; i < close; i += 1) {
		const t = tokenAt(state, i);
		if (t.kind == TokenKind.Ident && t.value == "raiser") return true;
	}
	return false;
}

function parseWhenRaiser(state: ParserState): NodesResult {
	const whenToken = current(state);
	advance(state);
	try parseWhenHead(state);
	const vmBlock = try parseBlockStmt(state);
	if (current(state).kind != TokenKind.Else || peek(state, 1).kind == TokenKind.When) {
		return Result.err(`'when (raiser)' takes exactly one else block and no 'else when' at line ${current(state).line}: the else is what every other backend runs`);
	}
	advance(state);
	const otherBlock = try parseBlockStmt(state);
	if (isDefined(state.defines, "raiser")) {
		const picked = blockStatements(vmBlock);
		for (const s of picked) s.flags = s.flags.incl(NodeFlag.WhenPicked);
		return Result.ok(picked);
	}
	const node = createNode(NodeKind.IfStmt, { condition: whenFlag(true, whenToken), consequent: vmBlock, alternate: otherBlock }, whenToken);
	finishAfter(node, otherBlock);
	node.flags = node.flags.incl(NodeFlag.WhenRaiser).incl(NodeFlag.WhenPicked);
	return Result.ok([node]);
}

// Every branch is PARSED (a dead branch must still be syntactically valid — Haxe says
// the same) but only the first true one is selected; later conditions are parsed for
// their tokens and not consulted, mirroring semWhen's early return.
export function parseWhenChain(state: ParserState, inBody: boolean): NodesResult {
	if (inBody && isRaiserHead(state)) return parseWhenRaiser(state);
	if (inBody && headNamesRaiser(state)) {
		return Result.err(`In a function body 'raiser' stands alone in its 'when': write 'when (raiser) { … } else { … }' at line ${current(state).line}, because the body is checked once and the Raiser picks its branch when it runs the body, as every other backend picks the else`);
	}
	const whenToken = current(state);
	advance(state); // consume 'when'
	const conds: Node[] = [try parseWhenHead(state)];
	const blocks: Node[] = [try parseBlockStmt(state)];
	let elseBlock: Node | null = null;

	while (current(state).kind == TokenKind.Else) {
		advance(state);
		if (current(state).kind == TokenKind.When) {
			advance(state);
			conds.push(try parseWhenHead(state));
			blocks.push(try parseBlockStmt(state));
		} else {
			elseBlock = try parseBlockStmt(state);
			break;
		}
	}
	const chosen = pickWhenBranch(conds, blocks, elseBlock, whenToken);
	for (const s of chosen) s.flags = s.flags.incl(NodeFlag.WhenPicked);
	return Result.ok(chosen);
}

// ===== Block Parser =====
// syntax: block = '{' stmt* '}'

export function parseBlockStmt(state: ParserState): NodeResult {
	const token = current(state);
	if (token.kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' at line ${token.line}`);
	}
	advance(state); // consume '{'

	const stmts: Node[] = [];
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		if (startsWhen(state)) {
			const picked = try parseWhenChain(state, true);
			for (const w of picked) { stmts.push(w); }
			continue;
		}
		const mark = state.trailingDecls.length;
		const s = try parseStatement(state);
		stmts.push(s);
		for (const t of takeTrailingDecls(state, mark)) stmts.push(t);
	}

	const closeToken = current(state);
	if (closeToken.kind != TokenKind.RBrace) {
		return Result.err(`Expected '}' at line ${closeToken.line}`);
	}
	advance(state); // consume '}'

	const block = createNode(NodeKind.BlockStmt, { statements: stmts }, token);
	finishNode(state, block);
	return Result.ok(block);
}

// ===== Expression Statement Parser =====
// syntax: exprStmt = expr ';'

export function parseExprStmt(state: ParserState): NodeResult {
	const token = current(state);
	const expr = try parseExpressionFromState(state);
	if (expr.kind != NodeKind.MatchExpr) consumeSemicolon(state);
	else if (!isAtEnd(state) && current(state).kind == TokenKind.Semicolon) advance(state);
	return Result.ok(createNode(NodeKind.ExprStmt, { expr }, token));
}

// ===== Program Parser =====
// Main entry point for parsing a full file.

function noteIntDefineConst(state: ParserState, stmt: Node): void {
	let node = stmt;
	let intDefine = false;
	while (true) {
		if (node.kind == NodeKind.DecoratedDecl) {
			const dd = node.data as DecoratedDeclData;
			for (const dec of dd.decorators) {
				if (dec.kind == NodeKind.MacroInvocation && (dec.data as MacroInvocationData).macroName == "intDefine") intDefine = true;
			}
			node = dd.decoratedNode;
		} else if (node.kind == NodeKind.ExportDecl) {
			node = (node.data as ExportDeclData).exportedDecl;
		} else {
			break;
		}
	}
	if (!intDefine || node.kind != NodeKind.VariableDecl) return;
	const d = node.data as VariableDeclData;
	if (d.declKind != DeclKind.Const || d.initializer == null) return;
	const negated = d.initializer.kind == NodeKind.UnaryExpr && (d.initializer.data as UnaryExprData).unaryOp == "-";
	const literal = negated ? (d.initializer.data as UnaryExprData).operand : d.initializer;
	if (literal.kind != NodeKind.NumberLiteral) return;
	const n = literal.data as NumberLiteralData;
	if (n.isFloat) return;
	const magnitude = n.outOfRangeText != "" ? n.outOfRangeText : n.intVal < 0 ? `${n.intVal as uint64}` : `${n.intVal}`;
	const text = negated ? `-${magnitude}` : magnitude;
	state.intDefineConstTexts.set(d.declName, text);
}

export function parseProgram(state: ParserState): NodeResult {
	const token = current(state);
	const stmts: Node[] = [];
	while (!isAtEnd(state)) {
		if (startsWhen(state)) {
			const chain = parseWhenChain(state, false);
			if (chain.ok) {
				for (const w of chain.value) {
					if (w.flags.has(NodeFlag.WhenDeferred)) {
						addError(state, `A 'when' that asks a type trait is decided per generic instance and belongs in a function body (line ${w.location.line}); at module level 'when' selects on build flags only`);
						continue;
					}
					stmts.push(w);
					noteIntDefineConst(state, w);
				}
			} else {
				addError(state, chain.error);
				synchronize(state);
			}
			continue;
		}
		const mark = state.trailingDecls.length;
		const result = parseStatement(state);
		const trailing = takeTrailingDecls(state, mark);
		if (result.ok) {
			stmts.push(result.value);
			noteIntDefineConst(state, result.value);
			for (const t of trailing) stmts.push(t);
		} else {
			addError(state, result.error);
			synchronize(state);
		}
	}
	const node = finishToken(createNode(NodeKind.Program, { programStmts: stmts, whenReadNames: state.whenReadNames, whenReadLocations: state.whenReadLocations }, token), current(state));
		return Result.ok(node);
}

// Register real implementations for callbacks
export function registerCoreParsers(): void {
	registerStmtBlockParser(parseBlockStmt);
	registerStmtExprParser(parseExpressionFromState);
	registerStateProgramParser(parseProgram);
}

// Auto-register at module load so parser tests work without explicit init
registerCoreParsers();

import { parseSource } from "./validation";

function firstStmtEnd(src: string): string {
	const res = parseSource(src, createDefineTable());
	if (!res.ok) return "parse error";
	const loc = (res.value.data as ProgramData).programStmts[0].location;
	return `${loc.endLine}:${loc.endColumn}`;
}

test "statement end covers a closing string's quotes and raw escapes" {
	assert firstStmtEnd("let s = \"a\\tb\"") == "1:15";
	assert firstStmtEnd("let s = 'ab'") == "1:13";
}

test "empty statements normalize to empty blocks without consuming their neighbours" {
	const pr = parseSource(";; { next(); }", createDefineTable());
	assert pr.ok;
	const statements = (pr.value.data as ProgramData).programStmts;
	assert statements.length == 3;
	for (let index = 0; index < 2; index += 1) {
		assert statements[index].kind == NodeKind.BlockStmt;
		assert (statements[index].data as BlockStmtData).statements.length == 0;
	}
	assert firstStmtEnd(";") == "1:2";
}

test "an empty loop body does not absorb the following block" {
	const pr = parseSource("while (ready); { next(); }", createDefineTable());
	assert pr.ok;
	const statements = (pr.value.data as ProgramData).programStmts;
	assert statements.length == 2;
	assert statements[0].kind == NodeKind.WhileStmt;
	assert statements[1].kind == NodeKind.BlockStmt;
}

test "statement end after a semicolon is the semicolon's column plus one" {
	assert firstStmtEnd("let x = 1;") == "1:11";
	assert firstStmtEnd("let s = \"a\\tb\";") == "1:16";
}

test "a block ends after its closing brace, a function body and a nested block alike" {
	const res = parseSource("function f(): void {\n\tif (true) {\n\t}\n}", createDefineTable());
	assert res.ok;
	const fn = (res.value.data as ProgramData).programStmts[0];
	const body = (fn.data as FunctionDeclData).fnBody;
	assert `${body.location.endLine}:${body.location.endColumn}` == "4:2";
	const inner = ((body.data as BlockStmtData).statements[0].data as IfStmtData).consequent;
	assert `${inner.location.endLine}:${inner.location.endColumn}` == "3:3";
}

// A parse error answers Program, which no first statement can be.
function firstStmtKind(src: string): NodeKind {
	const res = parseSource(src, createDefineTable());
	if (!res.ok) return NodeKind.Program;
	return (res.value.data as ProgramData).programStmts[0].kind;
}

test "test, assert, defer and unreachable keep their statement forms" {
	assert firstStmtKind("test \"t\" { }") == NodeKind.TestDecl;
	assert firstStmtKind("assert (1 == 1);") == NodeKind.AssertStmt;
	assert firstStmtKind("assert !done;") == NodeKind.AssertStmt;
	assert firstStmtKind("assert -1 < 0;") == NodeKind.AssertStmt;
	assert firstStmtKind("defer { }") == NodeKind.DeferStmt;
	assert firstStmtKind("defer close(f);") == NodeKind.DeferStmt;
	assert firstStmtKind("unreachable;") == NodeKind.UnreachableStmt;
	assert firstStmtKind("unreachable(\"why\");") == NodeKind.UnreachableStmt;
}

test "test, assert, defer and unreachable read as names before an operand continuation" {
	assert firstStmtKind("test = \"a\";") == NodeKind.ExprStmt;
	assert firstStmtKind("test(1);") == NodeKind.ExprStmt;
	assert firstStmtKind("assert = 1;") == NodeKind.ExprStmt;
	assert firstStmtKind("defer.x;") == NodeKind.ExprStmt;
	assert firstStmtKind("unreachable[0];") == NodeKind.ExprStmt;
	assert firstStmtKind("unreachable(1);") == NodeKind.ExprStmt;
}

test "declaration keywords declare only when a name follows" {
	assert firstStmtKind("type A = int32;") == NodeKind.TypeAliasDecl;
	assert firstStmtKind("struct P { x: int32; }") == NodeKind.StructDecl;
	assert firstStmtKind("abstract class C { }") == NodeKind.ClassDecl;
	assert firstStmtKind("macro m() { }") == NodeKind.MacroDecl;
	const ext = firstStmtKind("extern function f(): void;");
	assert ext != NodeKind.ExprStmt && ext != NodeKind.Program;
}

test "declaration keywords read as names when no name follows" {
	assert firstStmtKind("type = 1;") == NodeKind.ExprStmt;
	assert firstStmtKind("struct.x;") == NodeKind.ExprStmt;
	assert firstStmtKind("abstract += 1;") == NodeKind.ExprStmt;
	assert firstStmtKind("actor[0];") == NodeKind.ExprStmt;
	assert firstStmtKind("macro;") == NodeKind.ExprStmt;
	assert firstStmtKind("converter(1);") == NodeKind.ExprStmt;
	assert firstStmtKind("template = 1;") == NodeKind.ExprStmt;
	assert firstStmtKind("extern(1);") == NodeKind.ExprStmt;
	assert firstStmtKind("distinct = 1;") == NodeKind.ExprStmt;
	assert firstStmtKind("when = 1;") == NodeKind.ExprStmt;
}

test "type on its own line before a name is an expression statement" {
	assert firstStmtKind("type\nA = 1;") == NodeKind.ExprStmt;
}

function firstParseError(src: string): string {
	const res = parseSource(src, createDefineTable());
	return res.ok ? "" : res.error;
}

test "an unclosed bracket is an error naming its opener, before the next statement and at EOF" {
	const missingParen = "Expected ')' to close the '(' opened at line 1, column ";
	const missingBracket = "Expected ']' to close the '[' opened at line 1, column ";
	const missingBrace = "Expected '}' to close the '{' opened at line 1, column ";
	const shapes = [
		["log(\"a \" + xs.join(\",\";\nlog(\"b\");", missingParen + "19"],
		["f(g(1);\nf(2);", missingParen + "2"],
		["new C(1;\nf(2);", missingParen + "6"],
		["const r = [1, 2;\nf(2);", missingBracket + "11"],
		["const r = (1 + 2;\nf(2);", missingParen + "11"],
		["const r = a[0;\nf(2);", missingBracket + "12"],
		["const r = { a: 1, b: 2;\nf(2);", missingBrace + "11"],
		["const r = { [k: 1 };", missingBracket + "13"],
		["log(\"a\"\n", missingParen + "4"],
		["f(g(1)", missingParen + "2"],
		["new C(1", missingParen + "6"],
		["const r = [1, 2\n", missingBracket + "11"],
		["const r = (1 + 2", missingParen + "11"],
		["const r = a[0", missingBracket + "12"],
		["const r = { a: 1", missingBrace + "11"],
	];
	for (const shape of shapes) assert firstParseError(shape[0]) == shape[1], shape[0] + " -> " + firstParseError(shape[0]);
}

test "closed brackets of every shape still parse" {
	assert firstParseError("log(\"a \" + xs.join(\",\"));\nf(g(1));\nnew C(1);\nconst r = [1, 2];\nconst p = (1 + 2);\nconst q = a[0];\nconst o = { a: 1, [k]: 2 };\nconst s = a[1..2];\nconst e = [];\nf();") == "";
}

test "boolean when literals select the first branch without adding a scope" {
	assert firstStmtKind("when (true) { const value = 1; } else { function other() {} }") == NodeKind.VariableDecl;
	assert firstStmtKind("when (false) { function other() {} } else { const value = 1; }") == NodeKind.VariableDecl;
	assert firstStmtKind("when (!(true && false) && (true || false)) { const value = 1; }") == NodeKind.VariableDecl;
}

test "boolean when admission does not add literal truthiness or arbitrary calls" {
	assert !parseSource("when (1) { const value = 1; }", createDefineTable()).ok;
	assert !parseSource("when (\"text\") { const value = 1; }", createDefineTable()).ok;
	assert !parseSource("when (test()) { const value = 1; }", createDefineTable()).ok;
}
