// Control Flow Statements - if, while, for, break, continue, return

import { TokenKind, Token } from "../../lexer/token";
import { Node, NodeKind, DeclKind, StringLiteralData, SwitchCaseData, SwitchStmtData, ForStmtData, createNode, makeLoc } from "../../ast/node";
import { ParserState, current, advance, peek, isAtEnd, consumeSemicolon, hasPrecedingLineBreak, finishNode, finishAfter, takeTrailingDecls } from "../cursor";
import { captureOptionalType, getLastTypeExpr, isIdentLike } from "../util";
import { parseBlockStmt, parseStatement } from "./core";
import { parseExpressionFromState } from "../expressions/core";
import { parseArrayPattern, parseObjectPattern } from "./declaration";
import { programOk, stmtKind, stmtAt } from "./validation";
import { createDefineTable } from "../../compiler/defines";


type NodeResult = Result<Node, string>;

// ===== Body: block or single statement =====
// if (x) doSomething(); — wraps single stmt in BlockStmt for uniform downstream handling

function parseBodyOrStmt(state: ParserState): NodeResult {
	if (current(state).kind == TokenKind.LBrace) {
		return parseBlockStmt(state);
	}
	const tok = current(state);
	const mark = state.trailingDecls.length;
	const stmts = [try parseStatement(state)];
	for (const t of takeTrailingDecls(state, mark)) stmts.push(t);
	return Result.ok(finishNode(state, createNode(NodeKind.BlockStmt, { statements: stmts }, tok)));
}

// ===== If Statement =====
// syntax: 'if' '(' expr ')' (block | stmt) ('else' (ifStmt | block | stmt))?

export function parseIfStmt(state: ParserState): NodeResult {
	const ifToken = current(state);
	advance(state);
	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'if' at line ${current(state).line}`);
	}

	advance(state);
	const condition = try parseExpressionFromState(state);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after if condition at line ${current(state).line}`);
	}

	advance(state);
	if (current(state).kind == TokenKind.Semicolon) {
		return Result.err(`The body of an 'if' cannot be an empty statement at line ${ifToken.line}`);
	}
	const consequent = try parseBodyOrStmt(state);
	// Handle else branch: early return avoids try-in-assignment
	if (!isAtEnd(state) && current(state).kind == TokenKind.Else) {
		advance(state);
		if (current(state).kind == TokenKind.If) {
			const elseIf = finishNode(state, try parseIfStmt(state));
			return Result.ok(createNode(NodeKind.IfStmt, {
				condition,
				consequent,
				alternate: elseIf,
			}, ifToken));
		}

		const elseBody = try parseBodyOrStmt(state);
		return Result.ok(createNode(NodeKind.IfStmt, {
			condition,
			consequent,
			alternate: elseBody,
		}, ifToken));
	}

	return Result.ok(createNode(NodeKind.IfStmt, {
		condition,
		consequent,
		alternate: createNode(NodeKind.BlockStmt, { statements: [] }, ifToken),
	}, ifToken));
}

// ===== While Statement =====
// syntax: 'while' '(' expr ')' block

export function parseWhileStmt(state: ParserState): NodeResult {
	const whileToken = current(state);
	advance(state);
	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'while' at line ${current(state).line}`);
	}

	advance(state);
	const condition = try parseExpressionFromState(state);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after while condition at line ${current(state).line}`);
	}

	advance(state);
	return Result.ok(createNode(NodeKind.WhileStmt, {
		whileCondition: condition,
		whileBody: try parseBodyOrStmt(state),
		whileLabel: "",
		unrollHint: false,
	}, whileToken));
}

// ===== For Statement =====
// syntax: for '(' (let|const) ID '=' expr ';' expr? ';' expr? ')' block
//       | for '(' expr? ';' expr? ';' expr? ')' block
//       | for '(' (let|const) ID 'of' expr ')' block
//       | for '(' (let|const) ID 'in' expr ')' block

function parseForClause(state: ParserState, terminator: TokenKind): NodeResult {
	if (current(state).kind == terminator) return Result.ok(null as unknown as Node);
	return parseExpressionFromState(state);
}

export function parseForStmt(state: ParserState): NodeResult {
	const awaits = peek(state, 1).kind == TokenKind.Await;
	const loop = try parseFor(state, awaits);
	if (awaits && loop.kind != NodeKind.ForOfStmt) return Result.err(`'for await' takes a for-of loop at line ${loop.location.line}`);
	return Result.ok(loop);
}

function parseFor(state: ParserState, awaits: boolean): NodeResult {
	const forToken = current(state);
	advance(state);
	if (awaits) advance(state);
	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'for' at line ${current(state).line}`);
	}

	advance(state);
	// Check for for-of: for (const/let x of expr) or for (const/let { } of expr)
	const bindingToken = current(state);
	if (bindingToken.kind == TokenKind.Const || bindingToken.kind == TokenKind.Let || bindingToken.kind == TokenKind.Var) {
		const forIsConst = bindingToken.kind == TokenKind.Const;
		advance(state);

		// Destructured for-of: for (const [a, b] of items) or for (const { a, b } of items)
		if (current(state).kind == TokenKind.LBracket || current(state).kind == TokenKind.LBrace) {
			let pattern: Node = null as unknown as Node;
			if (current(state).kind == TokenKind.LBracket) {
				pattern = try parseArrayPattern(state);
			} else {
				pattern = try parseObjectPattern(state);
			}
			// Now expect 'of' or 'in'
			if (!isAtEnd(state) && current(state).kind == TokenKind.Of) {
				advance(state); // consume 'of'
				const iterable = try parseExpressionFromState(state);
				if (current(state).kind != TokenKind.RParen) {
					return Result.err(`Expected ')' after for-of iterable at line ${current(state).line}`);
				}
				advance(state);
				return Result.ok(createNode(NodeKind.ForOfStmt, {
					forOfBinding: "_destructure",
					forOfIsConst: forIsConst,
					forOfIterable: iterable,
					forOfBody: try parseBodyOrStmt(state),
					forOfPattern: pattern,
					bindingLocation: makeLoc(forToken.line, forToken.column),
					forOfLabel: "",
					forOfAwait: awaits, unrollHint: false,
				}, forToken));
			}
			if (!isAtEnd(state) && current(state).kind == TokenKind.In) {
				advance(state); // consume 'in'
				const obj = try parseExpressionFromState(state);
				if (current(state).kind != TokenKind.RParen) {
					return Result.err(`Expected ')' after for-in object at line ${current(state).line}`);
				}
				advance(state);
				return Result.ok(createNode(NodeKind.ForInStmt, {
					forInBinding: "_destructure",
					forInIsConst: forIsConst,
					forInObject: obj,
					forInBody: try parseBodyOrStmt(state),
					forInLabel: "",
				}, forToken));
			}
			return Result.err(`Expected 'of' or 'in' after destructuring pattern at line ${current(state).line}`);
		}

		const nameToken = current(state);
		if (isIdentLike(nameToken)) {
			// Peek ahead: is this "name of" (for-of), "name in" (for-in), or "name =" (C-style for)?
			const afterName = peek(state, 1).kind;
			if (afterName == TokenKind.Of) {
				// for-of loop
				advance(state); // consume name
				advance(state); // consume 'of'
				const iterable = try parseExpressionFromState(state);
				if (current(state).kind != TokenKind.RParen) {
					return Result.err(`Expected ')' after for-of iterable at line ${current(state).line}`);
				}

				advance(state);
				return Result.ok(createNode(NodeKind.ForOfStmt, {
					forOfBinding: nameToken.value,
					forOfIsConst: forIsConst,
					forOfIterable: iterable,
					forOfBody: try parseBodyOrStmt(state),
					forOfPattern: null as unknown as Node,
					bindingLocation: makeLoc(nameToken.line, nameToken.column),
					forOfLabel: "",
					forOfAwait: awaits, unrollHint: false,
				}, forToken));
			}
			if (afterName == TokenKind.In) {
				// for-in loop
				advance(state); // consume name
				advance(state); // consume 'in'
				const obj = try parseExpressionFromState(state);
				if (current(state).kind != TokenKind.RParen) {
					return Result.err(`Expected ')' after for-in object at line ${current(state).line}`);
				}

				advance(state);
				return Result.ok(createNode(NodeKind.ForInStmt, {
					forInBinding: nameToken.value,
					forInIsConst: forIsConst,
					forInObject: obj,
					forInBody: try parseBodyOrStmt(state),
					forInLabel: "",
				}, forToken));
			}
		}

		// C-style for with variable declaration: for (let i = 0; ...)
		const varName = current(state);
		if (!isIdentLike(varName)) {
			return Result.err(`Expected variable name in for init at line ${varName.line}`);
		}

		advance(state);
		const declType = captureOptionalType(state);
		const declTypeExpr = getLastTypeExpr();

		if (current(state).kind != TokenKind.Assign) {
			return Result.err(`Expected '=' in for init at line ${current(state).line}`);
		}

		advance(state);
		const initNode = createNode(NodeKind.VariableDecl, {
			declName: varName.value,
			declType,
			initializer: try parseExpressionFromState(state),
			declKind: match (bindingToken.kind) { TokenKind.Const => DeclKind.Const, TokenKind.Var => DeclKind.Var, _ => DeclKind.Let },
			nameLocation: makeLoc(varName.line, varName.column),
		}, bindingToken);
		initNode.typeExpr = declTypeExpr;
		finishNode(state, initNode);
		if (current(state).kind != TokenKind.Semicolon) {
			return Result.err(`Expected ';' after for init at line ${current(state).line}`);
		}

		advance(state);
		const cond = try parseForClause(state, TokenKind.Semicolon);
		if (current(state).kind != TokenKind.Semicolon) {
			return Result.err(`Expected ';' after for condition at line ${current(state).line}`);
		}

		advance(state);
		const update = try parseForClause(state, TokenKind.RParen);
		if (current(state).kind != TokenKind.RParen) {
			return Result.err(`Expected ')' after for clauses at line ${current(state).line}`);
		}

		advance(state);
		return Result.ok(createNode(NodeKind.ForStmt, {
			forInit: initNode,
			forCondition: cond,
			forUpdate: update,
			forBody: try parseBodyOrStmt(state),
			forLabel: "",
			unrollHint: false,
		}, forToken));
	}

	// C-style for with expression init: for (i = 0; ...), each clause optional
	let exprInitNode: Node = null as unknown as Node;
	if (current(state).kind != TokenKind.Semicolon) {
		const exprInitToken = current(state);
		const exprInit = try parseExpressionFromState(state);
		exprInitNode = createNode(NodeKind.ExprStmt, { expr: exprInit }, exprInitToken);
		finishNode(state, exprInitNode);
	}
	if (current(state).kind != TokenKind.Semicolon) {
		return Result.err(`Expected ';' after for init at line ${current(state).line}`);
	}

	advance(state);
	const exprCond = try parseForClause(state, TokenKind.Semicolon);
	if (current(state).kind != TokenKind.Semicolon) {
		return Result.err(`Expected ';' after for condition at line ${current(state).line}`);
	}

	advance(state);
	const exprUpdate = try parseForClause(state, TokenKind.RParen);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after for clauses at line ${current(state).line}`);
	}

	advance(state);
	return Result.ok(createNode(NodeKind.ForStmt, {
		forInit: exprInitNode,
		forCondition: exprCond,
		forUpdate: exprUpdate,
		forBody: try parseBodyOrStmt(state),
		forLabel: "",
		unrollHint: false,
	}, forToken));
}

// ===== Break / Continue =====
// syntax: 'break' ';' | 'continue' ';'

export function parseBreakStmt(state: ParserState): NodeResult {
	const token = current(state);
	advance(state);
	const label = takeJumpLabel(state, token);
	consumeSemicolon(state);
	return Result.ok(createNode(NodeKind.BreakStmt, { breakLabel: label }, token));
}

export function parseContinueStmt(state: ParserState): NodeResult {
	const token = current(state);
	advance(state);
	const label = takeJumpLabel(state, token);
	consumeSemicolon(state);
	return Result.ok(createNode(NodeKind.ContinueStmt, { continueLabel: label }, token));
}

// `break label;` — a name on the keyword's own line, because a line end after `break` ends the statement.
function takeJumpLabel(state: ParserState, keyword: Token): string {
	const next = current(state);
	if (!isIdentLike(next) || next.line != keyword.line) return "";
	advance(state);
	return next.value;
}

// ===== Return Statement =====
// syntax: 'return' expr? ';'

export function parseReturnStmt(state: ParserState): NodeResult {
	const retToken = current(state);
	advance(state);
	if (isAtEnd(state) || current(state).kind == TokenKind.Semicolon ||
		current(state).kind == TokenKind.RBrace || hasPrecedingLineBreak(state)) {
		consumeSemicolon(state);
		return Result.ok(createNode(NodeKind.ReturnStmt, { argument: null as unknown as Node }, retToken));
	}
	const value = try parseExpressionFromState(state);
	consumeSemicolon(state);
	return Result.ok(createNode(NodeKind.ReturnStmt, { argument: value }, retToken));
}

// ===== Do-While Statement =====
// do { body } while (condition);

export function parseDoWhileStmt(state: ParserState): NodeResult {
	const doToken = current(state);
	advance(state); // consume 'do'
	const body = try parseBodyOrStmt(state);

	if (isAtEnd(state) || current(state).kind != TokenKind.While) {
		return Result.err(`Expected 'while' after 'do' body at line ${doToken.line}`);
	}

	advance(state); // consume 'while'
	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'while' in do-while at line ${current(state).line}`);
	}

	advance(state);
	const condition = try parseExpressionFromState(state);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after do-while condition at line ${current(state).line}`);
	}

	advance(state);
	if (!isAtEnd(state) && current(state).kind == TokenKind.Semicolon) advance(state);

	return Result.ok(createNode(NodeKind.DoWhileStmt, {
		doBody: body,
		doCondition: condition,
		dwLabel: "",
		dwSwitchWrapper: false,
	}, doToken));
}

// ===== Switch Statement =====
// switch (expr) { case val: stmts... [break;] default: stmts... }

export function parseSwitchStmt(state: ParserState): NodeResult {
	const switchToken = current(state);
	advance(state); // consume 'switch'

	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'switch' at line ${current(state).line}`);
	}

	advance(state);
	const disc = try parseExpressionFromState(state);
	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after switch discriminant at line ${current(state).line}`);
	}

	advance(state);
	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' to start switch body at line ${current(state).line}`);
	}

	advance(state);
	const cases: Node[] = [];
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		const caseNode = try parseSwitchCase(state);
		const prev = cases.length > 0 ? cases[cases.length - 1].data as SwitchCaseData : null;
		if (prev != null && prev.caseStmts.length == 0) {
			stackLabels(prev, caseNode.data as SwitchCaseData);
			finishAfter(cases[cases.length - 1], caseNode);
		} else {
			cases.push(caseNode);
		}
	}

	if (current(state).kind == TokenKind.RBrace) {
		advance(state);
	}

	return Result.ok(createNode(NodeKind.SwitchStmt, {
		switchDisc: disc,
		switchCases: cases,
		switchLowered: false,
	}, switchToken));
}

function stackLabels(into: SwitchCaseData, next: SwitchCaseData): void {
	for (const t of next.caseTests) into.caseTests.push(t);
	into.isDefault = into.isDefault || next.isDefault;
	into.caseStmts = next.caseStmts;
}

function parseSwitchCase(state: ParserState): NodeResult {
	const caseToken = current(state);

	if (caseToken.kind == TokenKind.Default) {
		advance(state); // consume 'default'
		if (current(state).kind == TokenKind.Colon) {
			advance(state);
		}
		const stmts = try parseCaseBody(state);
		return Result.ok(finishNode(state, createNode(NodeKind.SwitchCase, {
			caseTests: [],
			caseStmts: stmts,
			isDefault: true,
		}, caseToken)));
	}

	if (caseToken.kind != TokenKind.Case) {
		return Result.err(`Expected 'case' or 'default' in switch at line ${caseToken.line}`);
	}

	advance(state); // consume 'case'
	const tests: Node[] = [];
	const firstTest = try parseExpressionFromState(state);
	tests.push(firstTest);
	if (current(state).kind == TokenKind.Colon) {
		advance(state);
	}

	const stmts = try parseCaseBody(state);
	return Result.ok(finishNode(state, createNode(NodeKind.SwitchCase, {
		caseTests: tests,
		caseStmts: stmts,
		isDefault: false,
	}, caseToken)));
}

type NodesResult = Result<Node[], string>;

function parseCaseBody(state: ParserState): NodesResult {
	const stmts: Node[] = [];
	while (!isAtEnd(state) &&
		current(state).kind != TokenKind.Case &&
		current(state).kind != TokenKind.Default &&
		current(state).kind != TokenKind.RBrace) {
		if (current(state).kind == TokenKind.Semicolon) {
			advance(state);
			continue;
		}
		const mark = state.trailingDecls.length;
		const stmt = try parseStatement(state);
		stmts.push(stmt);
		for (const t of takeTrailingDecls(state, mark)) stmts.push(t);
	}
	return Result.ok(stmts);
}

// ===== Defer Statement =====
// defer expr; or defer { block }

export function parseDeferStmt(state: ParserState): NodeResult {
	const deferToken = current(state);
	advance(state);
	if (!isAtEnd(state) && current(state).kind == TokenKind.LBrace) {
		const body = try parseBlockStmt(state);
		return Result.ok(createNode(NodeKind.DeferStmt, { deferExpr: body }, deferToken));
	}
	const deferVal = try parseExpressionFromState(state);
	consumeSemicolon(state);
	return Result.ok(createNode(NodeKind.DeferStmt, { deferExpr: deferVal }, deferToken));
}

// ===== Unreachable Statement =====
// unreachable; or unreachable("message");

export function parseUnreachableStmt(state: ParserState): NodeResult {
	const unreachableToken = current(state);
	advance(state);
	let msg = "";
	if (!isAtEnd(state) && current(state).kind == TokenKind.LParen) {
		advance(state);
		if (!isAtEnd(state) && current(state).kind == TokenKind.String) {
			msg = current(state).value;
			advance(state);
		}
		if (!isAtEnd(state) && current(state).kind == TokenKind.RParen) {
			advance(state);
		}
	}
	consumeSemicolon(state);
	return Result.ok(createNode(NodeKind.UnreachableStmt, { unreachableMsg: msg }, unreachableToken));
}

// ===== Test Declaration =====
// syntax: 'test' StringLiteral Block

export function parseTestDecl(state: ParserState): NodeResult {
	const testToken = current(state);
	advance(state); // consume 'test'

	if (isAtEnd(state) || current(state).kind != TokenKind.String) {
		return Result.err(`Expected string literal after 'test' at line ${testToken.line}`);
	}
	const name = current(state).value;
	advance(state); // consume string

	const body = try parseBlockStmt(state);
	return Result.ok(createNode(NodeKind.TestDecl, { testName: name, testBody: body }, testToken));
}

// ===== Assert Statement =====
// syntax: 'assert' expr ';'
//       | 'assert' expr ':' stringLiteral ';'
// Captures source text of the expression for power assert output.
// Optional `: "message"` provides a custom failure message.

export function parseAssertStmt(state: ParserState): NodeResult {
	const assertToken = current(state);
	advance(state); // consume 'assert'

	// Record token range to reconstruct source text
	const startPos = state.position;
	const assertExpr = try parseExpressionFromState(state);
	const endPos = state.position;

	// Reconstruct source text from tokens
	let source = "";
	for (let i = startPos; i < endPos; i += 1) {
		if (state.tokens[i].kind == TokenKind.Comment) continue;
		if (source != "") source = source + " ";
		source = source + state.tokens[i].value;
	}

	// Optional message: assert expr, <message expression>;
	// A string literal takes the static fast path; any other expression is evaluated at runtime.
	let message = "";
	let messageExpr: Node | null = null;
	if (!isAtEnd(state) && current(state).kind == TokenKind.Comma) {
		advance(state); // consume ','
		const msgNode = try parseExpressionFromState(state);
		if (msgNode.kind == NodeKind.StringLiteral) {
			message = (msgNode.data as StringLiteralData).value;
		} else {
			messageExpr = msgNode;
		}
	}

	consumeSemicolon(state);
	return Result.ok(createNode(NodeKind.AssertStmt, { assertExpr, assertSource: source, assertMessage: message, assertMessageExpr: messageExpr }, assertToken));
}

// ===== Tests =====

import { ProgramData, AssertStmtData, ReturnStmtData, FunctionDeclData, WhileStmtData, ForOfStmtData, BreakStmtData, BlockStmtData } from "../../ast/node";
import { parseSource } from "./validation";

// If — distinct paths: simple, else, else-if chain
test "simple if" { assert programOk("if (x) { y; }"); }

test "if-else" { assert programOk("if (x) { a; } else { b; }"); }

test "if-else-if-else" { assert programOk("if (a) { x; } else if (b) { y; } else { z; }"); }
// Braceless bodies
test "if braceless" { assert programOk("if (x) y;"); }

test "if-else braceless" { assert programOk("if (x) a; else b;"); }

test "while braceless" { assert programOk("while (x) y;"); }

test "while accepts an empty statement body" {
	assert programOk("while (x);");
}

test "for accepts an empty statement body" {
	assert programOk("for (let i = 0; i < 3; i += 1);");
}

test "do accepts an empty statement body" {
	assert programOk("do; while (x);");
}

test "else accepts an empty statement body" {
	assert programOk("if (x) {} else;");
}

test "do wraps a nonempty unbraced statement body" {
	assert programOk("do value += 1; while (value < 3);");
}

test "an if consequent needs a statement other than a bare semicolon" {
	assert !programOk("if (x);");
	assert !programOk("if (x) /* comment */ ;");
	assert programOk("if (x) {}");
}
// While
test "while" { assert programOk("while (x) { y; }"); }
test "return expr" { assert programOk("function f(x) { return x + 1; }"); }

test "a line terminator after return leaves its argument empty" {
	for (const separator of ["\n", "\r\n", "\r", "\u2028", "\u2029", "// comment\n", "/* comment\n */", "// comment\u2028", "/* comment\u2029 */"]) {
		const pr = parseSource(`return ${separator}next();`, createDefineTable());
		assert pr.ok;
		const statements = (pr.value.data as ProgramData).programStmts;
		assert statements.length == 2;
		assert statements[0].kind == NodeKind.ReturnStmt;
		assert (statements[0].data as ReturnStmtData).argument == null;
	}
}

test "return keeps a same-line expression or opening parenthesis" {
	for (const source of ["return value;", "return /* comment */ value;", "return (\nvalue\n);"]) {
		const pr = parseSource(source, createDefineTable());
		assert pr.ok;
		const statement = (pr.value.data as ProgramData).programStmts[0];
		assert statement.kind == NodeKind.ReturnStmt;
		assert (statement.data as ReturnStmtData).argument != null;
	}
}

test "a newline inside a literal does not invent trivia after its closing quote" {
	for (const separator of ["\u2028", "\u2029"]) {
		assert !programOk("const value = 'a" + separator + "b' const other = 1;");
		assert programOk("const value = 'a" + separator + "b'; const other = 1;");
	}
}

test "return needs no argument before a semicolon closing brace or end of input" {
	assert programOk("return;");
	assert programOk("{ return }");
	assert programOk("return");
}
// Do-while
function bodyLen(src: string): int32 {
	const fd = stmtAt(src, 0).data as FunctionDeclData;
	return (fd.fnBody.data as BlockStmtData).statements.length;
}

test "a line break after return ends the statement before the next line" {
	assert bodyLen("function f() { return\nside() }") == 2;
	assert bodyLen("function f() { return\nx }") == 2;
	assert bodyLen("function f() { if (x) return\nside() }") == 2;
}

test "a block comment that spans a line break ends the return like a line break does" {
	assert bodyLen("function f() { return /*\n*/ side() }") == 2;
	assert bodyLen("function f() { return /* a */ x }") == 1;
	assert bodyLen("function f() { return /* a */ /*\n*/ x }") == 2;
}

test "return keeps a value that starts on its own line and a bare return before a semicolon or brace" {
	assert bodyLen("function f() { return x\n }") == 1;
	assert bodyLen("function f() { return (\nx) }") == 1;
	assert bodyLen("function f() { return; side() }") == 2;
	assert bodyLen("function f() { return }") == 1;
}

test "do-while" { assert programOk("do { x; } while (y);"); }

test "do-while no semi" { assert programOk("do { x; } while (y)"); }
// Switch — distinct paths: case, default, multi-case, return-in-case
test "switch case+default" { assert programOk("switch (x) { case 1: a; break; default: b; }"); }

test "switch multi case" { assert programOk("switch (x) { case 1: a; break; case 2: b; break; }"); }

test "an empty case stacks its labels onto the next case" {
	const sw = stmtAt("switch (x) { case 1: case 2: a; break; case 3: default: b; case 4: }", 0).data as SwitchStmtData;
	assert sw.switchCases.length == 3;
	const both = sw.switchCases[0].data as SwitchCaseData;
	assert both.caseTests.length == 2 && both.caseStmts.length == 2 && !both.isDefault;
	const intoDefault = sw.switchCases[1].data as SwitchCaseData;
	assert intoDefault.caseTests.length == 1 && intoDefault.isDefault && intoDefault.caseStmts.length == 1;
	assert (sw.switchCases[2].data as SwitchCaseData).caseStmts.length == 0;
}

test "switch return" { assert programOk("function f(x) { switch (x) { case 1: return \"one\"; default: return \"other\"; } }"); }
// For-in
test "an empty for initializer leaves forInit null" {
	const f = stmtAt("for (; i < 3; i += 1) {}", 0).data as ForStmtData;
	assert f.forInit == null && f.forCondition != null && f.forUpdate != null;
}

test "an empty for condition and update leave both null after a declaration" {
	const f = stmtAt("for (let c = 0; ; ) {}", 0).data as ForStmtData;
	assert f.forInit != null && f.forCondition == null && f.forUpdate == null;
}

test "for with every clause empty parses" { assert stmtKind("for (;;) {}") == NodeKind.ForStmt; }

test "for-in const" { assert stmtKind("for (const key in obj) {}") == NodeKind.ForInStmt; }

test "for-in let" { assert programOk("for (let k in obj) { console.log(k); }"); }

test "for-in body" { assert programOk("for (const key in obj) { obj[key]; }"); }
// For-of with destructuring
test "for-of destr obj" { assert programOk("for (const {key, value} of entries) { key; }"); }

test "for-of destr arr" { assert programOk("for (const [k, v] of entries) { k; }"); }
// Defer — expression vs block body
test "defer call" { assert programOk("function f() { defer cleanup(); }"); }

test "defer block" { assert programOk("function f() { defer { close(fd); } }"); }
// Unreachable
test "unreachable bare" { assert programOk("unreachable;"); }

test "unreachable msg" { assert programOk("unreachable(\"should not reach\");"); }

test "a statement followed on its line by another expression is refused" { assert !programOk("unreachable \"why\";"); assert !programOk("const x = 1 x;"); }

test "a line break, a closing brace or a do-while ends a statement" { assert programOk("unreachable\n\"why\";"); assert programOk("{ unreachable }"); assert programOk("do { } while (x) y;"); assert programOk("match (b) { true => { y(); }, } z;"); }
// Test declaration
test "test decl basic" { assert programOk("test \"basic\" { const x = 1; }"); }

test "test decl with assert" { assert programOk("test \"math\" { assert 1 === 1; }"); }

test "test is TestDecl" { assert stmtKind("test \"x\" { }") == NodeKind.TestDecl; }

test "test no string rejects" { assert !programOk("test { }"); }

test "test with code body" { assert programOk("test \"loops\" { let x = 0; while (x < 3) { x = x + 1; } }"); }

test "assert unary" { assert programOk("assert !done;"); }

test "assert binary" { assert programOk("assert a > b;"); }

// Assert keyword
test "assert stmt basic" { assert programOk("assert x;"); }

test "assert stmt binary" { assert programOk("assert a === b;"); }

test "assert stmt kind" { assert stmtKind("assert x;") == NodeKind.AssertStmt; }

test "assert stmt member" { assert programOk("assert obj.prop;"); }

test "assert stmt call" { assert programOk("assert isValid(x);"); }

test "assert stmt with message" { assert programOk("assert x > 0, \"x must be positive\";"); }

test "assert stmt message parsed" {
	const pr = parseSource("assert x, \"hello\";", createDefineTable());
	assert pr.ok;
	const pd = pr.value.data as ProgramData;
	const d = pd.programStmts[0].data as AssertStmtData;
	assert d.assertMessage == "hello";
}

test "assert stmt no message" {
	const pr = parseSource("assert x;", createDefineTable());
	assert pr.ok;
	const pd = pr.value.data as ProgramData;
	const d = pd.programStmts[0].data as AssertStmtData;
	assert d.assertMessage == "";
}

test "a comment between a for binding and of leaves a for-of" {
	assert stmtKind("for (const x /* c */ of xs) { }") == NodeKind.ForOfStmt;
	assert stmtKind("for (const x // c\nof xs) { }") == NodeKind.ForOfStmt;
}

test "a comment between a for binding and in leaves a for-in" {
	assert stmtKind("for (const k /* c */ in o) { }") == NodeKind.ForInStmt;
	assert stmtKind("for (const k // c\nin o) { }") == NodeKind.ForInStmt;
}

test "assert source text leaves out the comments inside the asserted expression" {
	const pr = parseSource("assert /* c */ a /* c */ > // c\nb;", createDefineTable());
	assert pr.ok;
	const pd = pr.value.data as ProgramData;
	const d = pd.programStmts[0].data as AssertStmtData;
	assert d.assertSource == "a > b";
}

test "a label lands on the loop it names" {
	const pr = parseSource("out: while (x) { break out; }", createDefineTable());
	assert pr.ok;
	const loop = (pr.value.data as ProgramData).programStmts[0];
	assert loop.kind == NodeKind.WhileStmt;
	const wd = loop.data as WhileStmtData;
	assert wd.whileLabel == "out";
	const brk = (wd.whileBody.data as BlockStmtData).statements[0];
	assert (brk.data as BreakStmtData).breakLabel == "out";
}

test "a label names a for-of" {
	const pr = parseSource("out: for (const a of b) { }", createDefineTable());
	assert pr.ok;
	assert ((pr.value.data as ProgramData).programStmts[0].data as ForOfStmtData).forOfLabel == "out";
}

test "a label on a block is refused" { assert !parseSource("out: { x; }", createDefineTable()).ok; }

test "a loop takes one label" { assert !parseSource("a: b: while (x) { }", createDefineTable()).ok; }

test "an identifier on the next line is not the label of break" {
	const pr = parseSource("while (x) { break\nfoo; }", createDefineTable());
	assert pr.ok;
}
