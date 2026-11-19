// Printer — transforms MetaScript AST → Doc IR

import { Node, NodeKind, NodeFlag, makeLoc } from "../../../ast/node";
import { lex } from "../../../lexer/lexer";
import { Comments, decorateComments, assertAllFormatted, assertNodeFormatted } from "../comments";
import { useComments, withComments, markWithin } from "./commentDocs";
import { FormatOptions } from "../options";
import { Doc, docNil, docText, docGroup } from "../doc";
import { formatDocAt } from "../layout";
import { registerNodePrinter, callPrintNode, keepsWrittenParens } from "./callbacks";
import {
	printJsxElement, printJsxFragment, printJsxText, printJsxExpressionContainer,
	printJsxAttribute, printJsxSpreadAttribute,
} from "./jsx";

import {
	indexSourceLines, rawThroughBlockAt, printNullLiteral, printNumberLiteral, printStringLiteral, printBooleanLiteral, printIdentifier,
	printBigIntLiteral, printRegexLiteral, printUnreachableStmt,
} from "./literals";
import {
	printBinaryExpr, printUnaryExpr, printUpdateExpr,
	printArrayAccess, printDerefExpr, printObjectLiteral, printArrayLiteral,
	printArrowFunction, printConditionalExpr, printSpreadExpr, printComputedProperty,
	printTypeAssertion, printSatisfiesExpr, printMatchExpr, printTryExpr, printMoveExpr,
	printOutExpr, printSizeofExpr, printArrayPattern, printObjectPattern,
	printObjectPatternProp, printMacroInvocation, printFunctionExpr,
	printAwaitExpr, printYieldExpr,
} from "./expressions";
import { printCallExpr, printNewExpr, printMemberExpr } from "./calls";
import {
	printProgram, printBlock, printExprStmt,
	printReturnStmt, printIfStmt, printWhileStmt, printForStmt,
	printForOfStmt, printForInStmt, printDoWhileStmt, printSwitchStmt, printMatchStmt,
	printFunctionDecl, printThrowStmt, printTryCatchStmt, printDeferStmt,
	printBreakStmt, printContinueStmt,
} from "./statements";
import {
	printImportDecl, printExportDecl, printTypeAliasDecl, printEnumDecl,
	printInterfaceDecl, printStructDecl, printClassDecl, printActorDecl, printExternDecl, printDecoratedDecl,
	printTestDecl, printAssertStmt, printPropertyDecl, printMethodDecl, printConstructorDecl,
	printMacroDecl, printVariableDecl, printDestructuringDecl,
} from "./declarations";

let unprintedKinds: string[] = [];

export function formatNode(node: Node, options: FormatOptions): Result<string, string> {
	const placed = try decorateSource(node, options.source);
	return formatNodeAt(node, options, "", placed);
}

export function decorateSource(root: Node, source: string): Result<Comments, string> {
	if (source == "") return Result.ok(new Comments());
	const lexed = lex(source);
	if (!lexed.ok) return Result.err("fmt cannot lex the source: " + lexed.error);
	return decorateComments(root, lexed.value);
}

export function formatNodeAt(node: Node, options: FormatOptions, baseIndent: string, placed: Comments): Result<string, string> {
	unprintedKinds = [];
	indexSourceLines(options.source);
	useComments(placed);
	const out = formatDocAt(callPrintNode(node, options), options, baseIndent);
	if (unprintedKinds.length > 0) {
		return Result.err("fmt has no printer for node kind " + unprintedKinds.join(", "));
	}
	if (node.kind == NodeKind.Program || node.location.endLine == 0) try placed.assertAllFormatted();
	else try placed.assertNodeFormatted(node);
	return Result.ok(out);
}

function printVerbatimBlock(node: Node, options: FormatOptions): Doc {
	const text = rawThroughBlockAt(options.source, node.location.line, node.location.column);
	if (text == "") {
		unprintedKinds.push(node.kind.toString());
		return docNil();
	}
	if (node.location.endLine > 0) markWithin(node.location, makeLoc(node.location.endLine, node.location.endColumn));
	return docText(text);
}

function printDeref(node: Node, options: FormatOptions): Doc {
	if (!node.flags.has(NodeFlag.ExplicitDeref)) {
		unprintedKinds.push(node.kind.toString());
		return docNil();
	}
	return printDerefExpr(node, options);
}

export function printNode(node: Node, options: FormatOptions): Doc {
	if (node == null) throw new Error("internal: fmt asked to print a null node");

	const innerDoc = match (node.kind) {
		// ===== Literals =====
		NodeKind.NumberLiteral => printNumberLiteral(node, options),
		NodeKind.StringLiteral => printStringLiteral(node, options),
		NodeKind.BooleanLiteral => printBooleanLiteral(node),
		NodeKind.NullLiteral => printNullLiteral(node, options),
		NodeKind.BigIntLiteral => printBigIntLiteral(node),
		NodeKind.RegexLiteral => printRegexLiteral(node),
		NodeKind.Identifier => printIdentifier(node),

		// ===== Expressions =====
		NodeKind.BinaryExpr => printBinaryExpr(node, options),
		NodeKind.UnaryExpr => printUnaryExpr(node, options),
		NodeKind.UpdateExpr => printUpdateExpr(node, options),
		NodeKind.CallExpr => printCallExpr(node, options),
		NodeKind.MemberExpr => printMemberExpr(node, options),
		NodeKind.ArrayAccess => printArrayAccess(node, options),
		NodeKind.HiddenDeref => printDeref(node, options),
		NodeKind.ObjectLiteral => printObjectLiteral(node, options),
		NodeKind.ArrayLiteral => printArrayLiteral(node, options),
		NodeKind.ArrowFunction => printArrowFunction(node, options),
		NodeKind.ConditionalExpr => printConditionalExpr(node, options),
		NodeKind.SpreadExpr => printSpreadExpr(node, options),
		NodeKind.ComputedProperty => printComputedProperty(node, options),
		NodeKind.NewExpr => printNewExpr(node, options),
		NodeKind.TypeAssertion => printTypeAssertion(node, options),
		NodeKind.SatisfiesExpr => printSatisfiesExpr(node, options),
		NodeKind.MatchExpr => printMatchExpr(node, options),
		NodeKind.TryExpr => printTryExpr(node, options),
		NodeKind.MoveExpr => printMoveExpr(node, options),
		NodeKind.OutExpr => printOutExpr(node, options),
		NodeKind.SizeofExpr => printSizeofExpr(node),
		NodeKind.FunctionExpr => printFunctionExpr(node, options),
		NodeKind.MacroInvocation => printMacroInvocation(node, options),
		NodeKind.AwaitExpr => printAwaitExpr(node, options),
		NodeKind.YieldExpr => printYieldExpr(node, options),

		// ===== Statements =====
		NodeKind.Program => printProgram(node, options),
		NodeKind.BlockStmt => printBlock(node, options),
		NodeKind.VariableDecl => printVariableDecl(node, options),
		NodeKind.ExprStmt => printExprStmt(node, options),
		NodeKind.ReturnStmt => printReturnStmt(node, options),
		NodeKind.IfStmt => printIfStmt(node, options),
		NodeKind.WhileStmt => printWhileStmt(node, options),
		NodeKind.ForStmt => printForStmt(node, options),
		NodeKind.ForOfStmt => printForOfStmt(node, options),
		NodeKind.ForInStmt => printForInStmt(node, options),
		NodeKind.DoWhileStmt => printDoWhileStmt(node, options),
		NodeKind.SwitchStmt => printSwitchStmt(node, options),
		NodeKind.MatchStmt => printMatchStmt(node, options),
		NodeKind.FunctionDecl => printFunctionDecl(node, options),
		NodeKind.ThrowStmt => printThrowStmt(node, options),
		NodeKind.TryCatchStmt => printTryCatchStmt(node, options),
		NodeKind.DeferStmt => printDeferStmt(node, options),
		NodeKind.BreakStmt => printBreakStmt(node),
		NodeKind.ContinueStmt => printContinueStmt(node),
		NodeKind.UnreachableStmt => printUnreachableStmt(node, options),

		// ===== Declarations =====
		NodeKind.ImportDecl => printImportDecl(node, options),
		NodeKind.ExportDecl => printExportDecl(node, options),
		NodeKind.TypeAliasDecl => printTypeAliasDecl(node, options),
		NodeKind.EnumDecl => printEnumDecl(node, options),
		NodeKind.InterfaceDecl => printInterfaceDecl(node, options),
		NodeKind.StructDecl => printStructDecl(node, options),
		NodeKind.ClassDecl => printClassDecl(node, options),
		NodeKind.ActorDecl => printActorDecl(node, options),
		NodeKind.ExternDecl => printExternDecl(node, options),
		NodeKind.DecoratedDecl => printDecoratedDecl(node, options),
		NodeKind.TestDecl => printTestDecl(node, options),
		NodeKind.AssertStmt => printAssertStmt(node, options),
		NodeKind.PropertyDecl => printPropertyDecl(node, options),
		NodeKind.MethodDecl => printMethodDecl(node, options),
		NodeKind.ConstructorDecl => printConstructorDecl(node, options),
		NodeKind.MacroDecl => printMacroDecl(node, options),
		NodeKind.ArrayPattern => printArrayPattern(node, options),
		NodeKind.ObjectPattern => printObjectPattern(node, options),
		NodeKind.ObjectPatternProp => printObjectPatternProp(node, options),
		NodeKind.DestructuringDecl => printDestructuringDecl(node, options),

		// ===== Compile-time blocks, printed as written =====
		NodeKind.QuoteExpr | NodeKind.ComptimeBlock => printVerbatimBlock(node, options),

		// ===== JSX =====
		NodeKind.JSXElement => printJsxElement(node, options),
		NodeKind.JSXFragment => printJsxFragment(node, options),
		NodeKind.JSXText => printJsxText(node),
		NodeKind.JSXExpressionContainer => printJsxExpressionContainer(node, options),
		NodeKind.JSXAttribute => printJsxAttribute(node, options),
		NodeKind.JSXSpreadAttribute => printJsxSpreadAttribute(node, options),

		_ => {
			unprintedKinds.push(node.kind.toString());
			docNil()
		},
	};

	const groupDoc = keepsWrittenParens(node) ? docGroup([docText("("), innerDoc, docText(")")]) : innerDoc;
	const declDoc = node.flags.has(NodeFlag.ExternC) ? docGroup([docText("extern "), groupDoc]) : groupDoc;
	return withComments(node, declDoc);
}

// Automatically register on module load
registerNodePrinter(printNode);
